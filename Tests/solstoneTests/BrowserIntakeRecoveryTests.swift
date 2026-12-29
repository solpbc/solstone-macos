// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

#if SOLSTONE_BROWSER_INTAKE_PREVIEW

import Darwin
import Foundation
import Testing
@testable import solstone

private final class Recorded<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// One browser spool in a scratch folder, with made-up pages.
private final class Intake {
    static let utc = TimeZone(secondsFromGMT: 0)!
    let root: URL
    let projection: BrowserContractProjection
    let injector = BrowserIntakeIOInjector()
    let clock: BrowserTestClock
    let store: BrowserIntakeStore
    let authority: BrowserIntakeAuthority

    init(at existing: URL? = nil, now: Date = Date(timeIntervalSince1970: 1_700_000_000),
         onOpen: (@Sendable (BrowserIntakeIOPoint) throws -> Void)? = nil) throws {
        root = existing ?? URL(fileURLWithPath: "/private/var/tmp/solstone-intake-recovery-\(UUID().uuidString)", isDirectory: true)
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        projection = try BrowserContractProjection(rootURL: repository.appendingPathComponent("vendor"))
        let clock = BrowserTestClock(now)
        self.clock = clock
        injector.setFailure(onOpen)
        store = try BrowserIntakeStore(rootURL: root, projection: projection, ioInjector: injector)
        injector.setFailure(nil)
        authority = BrowserIntakeAuthority(store: store, projection: projection, wallClock: { clock.now }, timeZone: Self.utc)
        if !store.storeIsFailed() {
            try authority.reconcileIdentity("recovery", mode: .reload)
            authority.reopenAdmission()
        }
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    /// Page `number`, whose stored line grows with `length`. The same number is the same page.
    func accept(_ number: Int, length: Int = 40) throws -> [String: Any] {
        let now = store.getFloorMs()
        let generation = try #require(store.getDestinationGeneration())
        let bytes = try JSONSerialization.data(withJSONObject: [
            "type": "batch", "destination_generation": generation,
            "inst": "recovery", "batch_id": String(format: "%032x", number), "queued_at_ms": now,
            "records": [["t": "segment_start", "ts": now, "ctx": "ctx-\(number)",
                         "blocks": [["id": "b", "text": String(repeating: "\(number % 10)", count: length)]]]]
        ])
        return try authority.accept(bytes: bytes, direction: "extension_to_host")
    }

    func openPage(_ number: Int, length: Int = 40) throws -> String {
        let reply = try accept(number, length: length)
        try #require(reply["result"] as? String == "accepted")
        return try #require(reply["period_id"] as? String)
    }

    func finalize(_ id: String, openReplacement: Bool = true) throws {
        try store.finalizePeriod(periodId: id, reason: "test", civilDate: clock.now, timeZone: Self.utc, openReplacement: openReplacement)
    }

    func finalizedPage(_ number: Int, length: Int = 40, openReplacement: Bool = true) throws -> String {
        let id = try openPage(number, length: length)
        clock.advance(by: 1)
        try finalize(id, openReplacement: openReplacement)
        return id
    }

    func ack(for id: String) throws -> BrowserIngestAck {
        let period = try #require(store.getPeriod(periodId: id))
        return BrowserIngestAck(generation: try #require(store.getDestinationGeneration()), periodId: id,
            sha256: try #require(period.fileSha256), size: UInt64(period.committedLength), metadata: nil,
            requestedDay: try #require(period.requestedDay), requestedSegment: try #require(period.requestedSegment),
            canonicalKey: period.requestedSegment, status: .ok)
    }

    func file(_ id: String) -> URL { store.periodFileURL(for: id) }
    func directory(_ id: String) -> URL { file(id).deletingLastPathComponent() }
}

private func exists(_ url: URL) -> Bool {
    var info = stat()
    return lstat(url.path, &info) == 0
}

private func names(in directory: URL) -> Set<String> {
    Set((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
}

private func ackTemporary(in directory: URL, id: String = UUID().uuidString) -> URL {
    directory.appendingPathComponent(".browser_ingest_ack.json.\(id).tmp")
}

/// What browser intake keeps, and what it lets go of, when something stops part way.
@Suite("BrowserIntakeRecovery")
struct BrowserIntakeRecoveryTests {
    // MARK: Acknowledgment writes

    @Test func interruptedAckWriteLeavesNothingAfterCollection() throws {
        let intake = try Intake()
        defer { intake.remove() }
        let id = try intake.finalizedPage(1)
        let directory = intake.directory(id)
        let ack = try intake.ack(for: id)

        // Stop the writer just before its rename and put back the file it had made.
        let left = Recorded<(url: URL, bytes: Data)?>(nil)
        intake.injector.setFailure { point in
            guard point == .read, let name = names(in: directory).first(where: { $0.hasSuffix(".tmp") }) else { return }
            let url = directory.appendingPathComponent(name)
            left.value = (url, try Data(contentsOf: url))
            throw BrowserIntakeStoreError.localIO
        }
        #expect(throws: (any Error).self) { try intake.store.publishDeliveryAck(ack) }
        intake.injector.setFailure(nil)
        let temporary = try #require(left.value)
        try temporary.bytes.write(to: temporary.url)

        try intake.store.publishDeliveryAck(ack)
        try intake.store.releaseProven(periodId: id, binding: ack, nowMs: intake.store.getFloorMs())
        #expect(exists(temporary.url))
        intake.store.garbageCollectSettledPeriods()
        #expect(intake.store.getPeriod(periodId: id) == nil)
        #expect(!exists(directory))

        for number in 2...3 {
            let reopened = try Intake(at: intake.root)
            #expect(!reopened.store.storeIsFailed())
            _ = try reopened.openPage(number)
        }
    }

    @Test func strandedAckTemporaryFromAnEarlierVersionIsCleared() throws {
        let intake = try Intake()
        defer { intake.remove() }
        let directory = intake.directory(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try Data().write(to: ackTemporary(in: directory))
        try Data(#"{"canonicalKey":"2213"#.utf8).write(to: ackTemporary(in: directory))

        let reopened = try Intake(at: intake.root)
        #expect(!reopened.store.storeIsFailed())
        #expect(!exists(directory))
        _ = try reopened.openPage(1)
    }

    enum OtherContents: CaseIterable, Sendable { case unknown, finishedAck, link, otherSpelling, oversized }

    @Test(arguments: OtherContents.allCases)
    func onlyExactAckTemporariesAreCleared(other: OtherContents) throws {
        let intake = try Intake()
        defer { intake.remove() }
        let directory = intake.directory(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let temporary = ackTemporary(in: directory)
        try Data("{}".utf8).write(to: temporary)
        let beside: URL
        switch other {
        case .unknown:
            beside = directory.appendingPathComponent("notes.txt")
            try Data("{}".utf8).write(to: beside)
        case .finishedAck:
            beside = BrowserIngestAckStore.ackURL(periodDirectory: directory)
            try Data("{}".utf8).write(to: beside)
        case .link:
            beside = ackTemporary(in: directory)
            try FileManager.default.createSymbolicLink(at: beside, withDestinationURL: temporary)
        case .otherSpelling:
            beside = ackTemporary(in: directory, id: UUID().uuidString.lowercased())
            try Data("{}".utf8).write(to: beside)
        case .oversized:
            beside = ackTemporary(in: directory)
            try Data(repeating: 32, count: BrowserIngestAckStore.maximumBytes + 1).write(to: beside)
        }
        let before = names(in: directory)
        intake.store.garbageCollectSettledPeriods()
        #expect(names(in: directory) == before)

        try FileManager.default.removeItem(at: beside)
        intake.store.garbageCollectSettledPeriods()
        #expect(!exists(directory))
    }

    @Test func ackTemporaryBesideAWaitingPeriodIsLeftUntilRelease() throws {
        let intake = try Intake()
        defer { intake.remove() }
        let id = try intake.finalizedPage(1)
        let ack = try intake.ack(for: id)
        try intake.store.publishDeliveryAck(ack)
        try Data().write(to: ackTemporary(in: intake.directory(id)))
        let before = names(in: intake.directory(id))
        #expect(before.count == 3)

        intake.store.garbageCollectSettledPeriods()
        #expect(names(in: intake.directory(id)) == before)
        let reopened = try Intake(at: intake.root)
        #expect(!reopened.store.storeIsFailed())
        #expect(names(in: intake.directory(id)) == before)

        try reopened.store.releaseProven(periodId: id, binding: ack, nowMs: reopened.store.getFloorMs())
        reopened.store.garbageCollectSettledPeriods()
        #expect(!exists(intake.directory(id)))
        #expect(!reopened.store.storeIsFailed())
    }
}

#endif
