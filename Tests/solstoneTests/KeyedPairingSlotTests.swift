// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CryptoKit
import Darwin
import Foundation
import LocalAuthentication
import Security
import Testing
import os
@testable import solstone
@testable import SolstoneSPL

private final class TestItem: KeyedItem {
    struct State: Sendable {
        var bytes: Data?
        var locked = false
        var rejectWrite = false
        var ignoreWrite = false
        var failAfterWrite = false
    }
    let state = OSAllocatedUnfairLock(initialState: State())

    func read() throws -> Data? {
        try state.withLock {
            guard !$0.locked else { throw KeyedStorageError.unavailable }
            return $0.bytes
        }
    }

    func write(_ bytes: Data, creating: Bool) throws {
        try state.withLock {
            guard !$0.rejectWrite, creating == ($0.bytes == nil) else { throw KeyedStorageError.unavailable }
            if !$0.ignoreWrite { $0.bytes = bytes }
            if $0.failAfterWrite { throw KeyedStorageError.unavailable }
        }
    }
}

@Suite struct KeyedPairingSlotTests {
    private let item = TestItem()
    private let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var slot: KeyedPairingSlot { KeyedPairingSlot(item: item, lockURL: url) }
    private func cleanup() {
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: url.appendingPathExtension("setup"))
    }

    private func device(path: KeyedPath = .direct(["127.0.0.1"], 21000), bundle: Data? = nil) -> KeyedDevice {
        let leaf = Data([1, 2, 3])
        let binding = KeyedBinding(jid: UUID().uuidString.lowercased(), handle: Data(repeating: 1, count: 16),
                                   cid: Data(SHA256.hash(data: leaf)), ca: Data([4]), path: path)
        return KeyedDevice(binding: binding, leaf: leaf, spki: Data([5]), privateKey: Data([6]),
                           deviceKey: Data(repeating: 7, count: 32), relayBundle: bundle)
    }

    @Test func privateNonSyncingItem() throws {
        let target = PrivateKeyedItem()
        let query = target.query
        #expect(query[kSecAttrAccessGroup as String] as? String == SPLPairingKeychain.accessGroup)
        #expect(query[kSecAttrService as String] as? String == "app.solstone.observer.spl2")
        #expect(query[kSecAttrSynchronizable as String] as? Bool == false)
        #expect(query[kSecUseDataProtectionKeychain as String] as? Bool == true)
        #expect((query[kSecUseAuthenticationContext as String] as? LAContext)?.interactionNotAllowed == true)
        var row: [String: Any] = [
            kSecAttrAccessGroup as String: SPLPairingKeychain.accessGroup,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: Data([7]),
        ]
        #expect(try target.checked(row) == Data([7]))
        row[kSecAttrAccessGroup as String] = "other"
        #expect(throws: KeyedStorageError.self) { try target.checked(row) }
        row[kSecAttrAccessGroup as String] = SPLPairingKeychain.accessGroup
        row[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        #expect(throws: KeyedStorageError.self) { try target.checked(row) }
    }

    @Test func reopenAndBindEveryAnswer() throws {
        defer { cleanup() }
        let initial = try slot.current()
        let first = try slot.stage(device(), replacing: initial)
        #expect(throws: KeyedStorageError.self) { try slot.proof(first) }
        #expect(throws: KeyedStorageError.self) { try slot.change(first, .trafficOK) }
        let empty = try slot.change(first, .mismatch)
        #expect(throws: KeyedStorageError.self) { try slot.stage(device(), replacing: initial) }
        let record = device(path: .relay("https://relay.example"), bundle: Data([8]))
        #expect(Mirror(reflecting: record).children.isEmpty)
        let next = try slot.stage(record, replacing: empty)
        #expect(next.jid == record.binding.jid)
        #expect(next.cid == record.binding.cid)
        #expect(next.ca == record.binding.ca)
        #expect(Mirror(reflecting: next).children.isEmpty)
        #expect(!String(reflecting: next).contains(record.binding.jid))
        #expect(!String(reflecting: next).contains("relay.example"))
        #expect(throws: KeyedStorageError.self) { try slot.change(first, .approve) }
        #expect(throws: KeyedStorageError.self) { try slot.change(first, .mismatch) }
        let yes = try slot.change(next, .approve)
        #expect(throws: KeyedStorageError.self) { try slot.change(yes, .mismatch) }
        #expect(try slot.proof(yes).binding == record.binding)
        let live = try slot.change(yes, .trafficOK)
        #expect(throws: KeyedStorageError.self) { try slot.proof(yes) }
        #expect(try slot.current().phase == .confirmed)
        #expect(try slot.proof(live).binding == record.binding)
        let vacant = try slot.change(live, .revoked)
        let replacement = try slot.stage(device(), replacing: vacant)
        #expect(throws: KeyedStorageError.self) { try slot.change(live, .revoked) }
        #expect(try slot.current().jid == replacement.jid)
        let approved = try slot.change(replacement, .approve)
        #expect(try slot.change(approved, .abandon).phase == .vacant)
    }

    @Test func failedRemovalFencesEarlierGeneration() throws {
        defer { cleanup() }
        let pending = try slot.stage(device(), replacing: slot.current())
        let yes = try slot.change(pending, .approve)
        item.state.withLock { $0.rejectWrite = true }
        #expect(throws: KeyedStorageError.self) { try slot.change(yes, .revoked) }
        item.state.withLock { $0.rejectWrite = false }
        #expect(throws: KeyedStorageError.self) { try slot.proof(yes) }
        #expect(throws: KeyedStorageError.self) { try slot.change(yes, .trafficOK) }
        item.state.withLock { $0.failAfterWrite = true }
        #expect(throws: KeyedStorageError.self) { try slot.change(yes, .revoked) }
        item.state.withLock { $0.failAfterWrite = false }
        let vacancy = try slot.current()
        #expect(vacancy.phase == .vacant)
        #expect(throws: KeyedStorageError.self) { try slot.proof(yes) }
        let newDevice = device()
        let replacement = try slot.stage(newDevice, replacing: vacancy)
        let approved = try slot.change(replacement, .approve)
        #expect(throws: KeyedStorageError.self) { try slot.change(yes, .revoked) }
        #expect(try slot.proof(approved).binding == newDevice.binding)
    }

    @Test func unreadableOrMixedRecordsNeverBecomeVacant() throws {
        defer { cleanup() }
        let initial = try slot.current()
        #expect(throws: KeyedStorageError.self) { try slot.stage(device(bundle: Data([1])), replacing: initial) }
        let relay = device(path: .relay("https://relay.example"))
        #expect(throws: KeyedStorageError.self) { try slot.stage(relay, replacing: initial) }
        item.state.withLock { $0.ignoreWrite = true }
        #expect(throws: KeyedStorageError.self) { try slot.stage(device(), replacing: initial) }
        item.state.withLock { $0.ignoreWrite = false }
        _ = try slot.stage(device(), replacing: initial)
        item.state.withLock { $0.locked = true }
        #expect(throws: KeyedStorageError.self) { try slot.current() }
        item.state.withLock {
            $0.locked = false
            $0.bytes = Data([1])
        }
        #expect(throws: KeyedStorageError.self) { try slot.current() }
        #expect(try item.read() == Data([1]))
    }

    @Test func competingInstancesHaveOneWinner() async throws {
        defer { cleanup() }
        let initial = try slot.current()
        guard case .acquired(let descriptor) = AppInstanceLock.acquire(at: url) else {
            Issue.record("Could not set up contention")
            return
        }
        #expect(throws: KeyedStorageError.self) { try slot.stage(device(), replacing: initial) }
        close(descriptor)
        let wins = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<8 {
                let contender = slot
                let proposal = device()
                group.addTask { (try? contender.stage(proposal, replacing: initial)) != nil }
            }
            var count = 0
            for await success in group where success { count += 1 }
            return count
        }
        #expect(wins == 1)
        #expect(try slot.current().phase == .unconfirmed)
    }

    @Test func enrollmentReservesAcrossCommitAndReturnsOnlyTheSavedRevision() throws {
        defer { cleanup() }
        let vacancy = try slot.current()
        let peer = device()
        let record = try slot.issue(replacing: vacancy, cancelled: { false }) { save in
            #expect(save(peer))
            #expect(!save(peer))
            #expect(throws: KeyedStorageError.self) { try slot.current() }
            return .uncertain
        }
        #expect(try slot.current() == record)
        #expect(record.phase == .unconfirmed)
        #expect(throws: KeyedStorageError.self) { try slot.proof(record) }
        let approved = try slot.change(record, .approve)
        let lost = try KeyedAdmission(slot: slot, expected: approved)
        lost.cancel()
        #expect(!lost.admitted())
        #expect(lost.read() == nil)
        #expect(lost.confirmed() == nil)
        #expect(try slot.current() == approved)
        let retry = try KeyedAdmission(slot: slot, expected: approved)
        #expect(retry.admitted())
        let active = try slot.current()
        #expect(active != approved)
        #expect(retry.confirmed() == active)
        lost.revoked()
        #expect(try slot.current() == active)
        retry.cancel()
        retry.revoked()
        #expect(retry.removed())
        #expect(try slot.current().phase == .vacant)
    }

    @Test func cancellingOpenRefusesLateAdmissionButKeepsVerifiedRemoval() async throws {
        defer { cleanup() }
        let approved = try slot.change(slot.stage(device(), replacing: slot.current()), .approve)
        let guardState = try KeyedAdmission(slot: slot, expected: approved)
        let (events, started) = AsyncStream.makeStream(of: Bool.self)
        let resume = DispatchSemaphore(value: 0)
        let task = Task {
            defer { started.finish() }
            return try await KeyedConnection.open(guardState) {
                started.yield(true)
                let ready = resume.wait(timeout: .now() + 5)
                #expect(ready == .success)
                #expect(!guardState.admitted())
                return 0
            }
        }
        var iterator = events.makeAsyncIterator()
        let didStart = await iterator.next()
        task.cancel()
        resume.signal()
        #expect(didStart == true)
        let result = try? await task.value
        #expect(result == nil)
        #expect(try slot.current() == approved)
        guardState.revoked()
        #expect(guardState.removed())
    }

    @Test func interruptedSaveIsDiscardedBeforeAnotherAttempt() throws {
        defer { cleanup() }
        let vacancy = try slot.current()
        #expect(throws: KeyedStorageError.self) {
            try slot.issue(replacing: vacancy, cancelled: { false }) { save in
                item.state.withLock { $0.failAfterWrite = true }
                #expect(!save(device()))
                item.state.withLock { $0.failAfterWrite = false }
                return .notAttempted
            }
        }
        let cleared = try slot.current()
        #expect(cleared.phase == .vacant)
        #expect(cleared != vacancy)
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        #expect(throws: KeyedStorageError.self) {
            try slot.issue(replacing: cleared, cancelled: { cancelled.withLock { $0 } }) { save in
                cancelled.withLock { $0 = true }
                #expect(!save(device()))
                return .notAttempted
            }
        }
        #expect(try slot.current() == cleared)
    }

    @Test func staleHandleCannotAuthorizeOrRetireAnotherBinding() throws {
        defer { cleanup() }
        let staged = try slot.stage(device(), replacing: slot.current())
        var bytes = try #require(try item.read())
        var row = try #require(try PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any])
        var stored = try #require(row["device"] as? [String: Any])
        var binding = try #require(stored["binding"] as? [String: Any])
        binding["handle"] = Data(repeating: 3, count: 16)
        stored["binding"] = binding
        row["device"] = stored
        bytes = try PropertyListSerialization.data(fromPropertyList: row, format: .binary, options: 0)
        try item.write(bytes, creating: false)
        #expect(throws: KeyedStorageError.self) { try slot.change(staged, .approve) }
        #expect(throws: KeyedStorageError.self) { try slot.change(staged, .mismatch) }
        #expect(throws: KeyedStorageError.self) { try slot.current() }
    }

    @Test func invalidAccessBlocksProofButNotVerifiedRemoval() throws {
        defer { cleanup() }
        let vacant = try slot.current()
        let broken = device(path: .relay("https://relay.example"), bundle: Data([1]))
        let pending = try slot.stage(broken, replacing: vacant)
        let approved = try slot.change(pending, .approve)
        let owner = try KeyedAdmission(slot: slot, expected: approved)
        #expect(owner.read() == nil)
        #expect(!owner.admitted())
        owner.revoked()
        #expect(owner.removed())
    }

    @Test func guardedReplyRequiresBoundedUnambiguousLength() throws {
        #expect(try KeyedConnection.responseLength(200, [["Content-Length", "65536"]]) == 65536)
        #expect(try KeyedConnection.responseLength(204, []) == 0)
        for headers in [[], [["Content-Length", "65537"]], [["Content-Length","-1"]],
                        [["Content-Length", "0"], ["content-length", "0"]],
                        [["Content-Length", "0"], ["Transfer-Encoding", "chunked"]]] {
            #expect(throws: URLError.self) { try KeyedConnection.responseLength(200, headers) }
        }
    }
}
