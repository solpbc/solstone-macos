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
    private func cleanup() { try? FileManager.default.removeItem(at: url) }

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
}
