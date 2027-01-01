// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

#if SOLSTONE_BROWSER_INTAKE_PREVIEW
import Foundation
import SQLite3
import Testing
@testable import solstone

/// Receipts answer a page offered twice. These tests hold the table to a bound without losing an
/// answer a browser could still need. Bulk rows go in through a second connection, shaped like the
/// store's own: nearly all of them name periods that were delivered and deleted long ago.
@Suite("BrowserReceiptBound")
struct BrowserReceiptBoundTests {
    private static let browser = "0199aaaa-0000-7000-8000-000000000001"
    private static let otherBrowser = "0199bbbb-0000-7000-8000-000000000002"
    private static let start = Date(timeIntervalSince1970: 1_800_000_000)
    private static let startMs: UInt64 = 1_800_000_000_000
    private static let day: UInt64 = 86_400_000

    private func projection() throws -> BrowserContractProjection {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try BrowserContractProjection(rootURL: repo.appendingPathComponent("vendor"))
    }

    private func newRoot() -> URL {
        URL(fileURLWithPath: "/private/var/tmp", isDirectory: true).appendingPathComponent("solstone-receipt-test-\(UUID().uuidString)")
    }

    private func openStore(_ root: URL, injector: BrowserIntakeIOInjector = BrowserIntakeIOInjector()) throws -> BrowserIntakeStore {
        try BrowserIntakeStore(rootURL: root, projection: projection(), ioInjector: injector)
    }

    private func pair(_ store: BrowserIntakeStore, at date: Date = Self.start, pairing: String = "pairing-a") throws -> (BrowserIntakeAuthority, String) {
        let authority = BrowserIntakeAuthority(store: store, projection: try projection(), wallClock: { date }, timeZone: TimeZone(identifier: "UTC")!)
        return (authority, try authority.testConnectionGeneration(identityToken: pairing))
    }

    private func offer(_ id: Int, to authority: BrowserIntakeAuthority, generation: String, inst: String = Self.browser, at ms: UInt64 = Self.startMs) throws -> String? {
        let bytes = try JSONSerialization.data(withJSONObject: [
            "type": "batch", "destination_generation": generation, "inst": inst,
            "batch_id": String(format: "%032x", id), "queued_at_ms": ms,
            "records": [["t": "segment_start", "ts": ms, "ctx": "ctx-\(id)", "blocks": [["id": "b", "text": "synthetic page \(id)"]]]]
        ])
        return try authority.accept(bytes: bytes, direction: "extension_to_host")["result"] as? String
    }

    /// Closes the open period. Its pages wait until they are delivered.
    private func finalize(_ store: BrowserIntakeStore) throws -> String {
        let period = try #require(store.getOpenPeriodId())
        try store.finalizePeriod(periodId: period, reason: "test", civilDate: Self.start, timeZone: TimeZone(identifier: "UTC")!, openReplacement: false)
        return period
    }

    private func deliver(_ id: String, _ store: BrowserIntakeStore, generation: String) throws {
        let period = try #require(store.getPeriod(periodId: id))
        let ack = BrowserIngestAck(generation: generation, periodId: id,
            sha256: try #require(period.fileSha256), size: UInt64(period.committedLength), metadata: nil,
            requestedDay: try #require(period.requestedDay), requestedSegment: try #require(period.requestedSegment),
            canonicalKey: period.requestedSegment, status: .ok)
        try store.publishDeliveryAck(ack)
        try store.releaseProven(periodId: id, binding: ack, nowMs: store.getFloorMs())
    }

    // MARK: a second connection

    private func database<T>(_ root: URL, readOnly: Bool = false, _ body: (OpaquePointer) throws -> T) throws -> T {
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        let flags = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE
        guard sqlite3_open_v2(root.appendingPathComponent("intake.sqlite").path, &handle, flags, nil) == SQLITE_OK, let handle else {
            throw BrowserIntakeStoreError.localIO
        }
        return try body(handle)
    }

    private func run(_ db: OpaquePointer, _ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw BrowserIntakeStoreError.localIO }
    }

    private func number(_ db: OpaquePointer, _ sql: String) throws -> Int {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, sqlite3_step(stmt) == SQLITE_ROW else {
            throw BrowserIntakeStoreError.localIO
        }
        return Int(sqlite3_column_int64(stmt, 0))
    }

    private func count(_ root: URL, _ condition: String = "1") throws -> Int {
        try database(root) { try number($0, "SELECT COUNT(*) FROM receipts WHERE \(condition)") }
    }

    /// Adds receipts for finished periods, about 25 to a period, taking the installs in turn, until
    /// `count` rows or `untilPages` database pages.
    private func add(_ count: Int, inst: String..., acceptedMs: UInt64, untilPages: Int = .max, _ db: OpaquePointer) throws {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, """
            INSERT INTO receipts (generation, inst, batch_id, result, period_id, queued_at_ms, accepted_at_ms, size_bytes)
            VALUES (?1, ?2, lower(hex(randomblob(16))), 'accepted', ?3, ?4, ?4, 4000)
            """, -1, &stmt, nil) == SQLITE_OK else { throw BrowserIntakeStoreError.localIO }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        let generation = UUID().uuidString, installs = inst.isEmpty ? [Self.browser] : inst
        var period = UUID().uuidString
        for index in 0..<count {
            if index % 25 == 0 { period = UUID().uuidString }
            if index % 250 == 0, untilPages != .max, try number(db, "PRAGMA page_count") >= untilPages { return }
            sqlite3_reset(stmt)
            sqlite3_bind_text(stmt, 1, generation, -1, transient)
            sqlite3_bind_text(stmt, 2, installs[index % installs.count], -1, transient)
            sqlite3_bind_text(stmt, 3, period, -1, transient)
            sqlite3_bind_int64(stmt, 4, Int64(acceptedMs))
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw BrowserIntakeStoreError.localIO }
        }
    }

    /// A store that ran for months: pages 1 to 3 were delivered and their period is gone, page 4
    /// still waits, and older receipts fill the rest until new pages are refused.
    private func fullStore() throws -> (root: URL, waiting: String) {
        let root = newRoot()
        let waiting: String
        do {
            let store = try openStore(root)
            let (authority, generation) = try pair(store)
            for id in 1...3 { #expect(try offer(id, to: authority, generation: generation) == "accepted") }
            let delivered = try finalize(store)
            try deliver(delivered, store, generation: generation)
            store.garbageCollectSettledPeriods()
            #expect(store.getPeriod(periodId: delivered) == nil)
            #expect(try offer(4, to: authority, generation: generation) == "accepted")
            waiting = try finalize(store)
        }
        try database(root) { db in
            try run(db, "BEGIN; CREATE TEMP TABLE newest AS SELECT * FROM receipts ORDER BY rowid; DELETE FROM receipts")
            // 4,096 pages less the store's reserve: 128, 64 each for the waiting and the next period, and 4.
            try add(100_000, inst: Self.browser, Self.otherBrowser, acceptedMs: Self.startMs - 30 * Self.day, untilPages: 3_836, db)
            try run(db, "INSERT INTO receipts SELECT * FROM newest ORDER BY rowid; COMMIT; DROP TABLE newest")
            #expect(try number(db, "PRAGMA page_count") >= 3_836)
            #expect(try number(db, "SELECT COUNT(*) FROM receipts") > 50_000)
            #expect(try number(db, "SELECT COUNT(*) FROM receipts r JOIN periods p ON p.period_id = r.period_id") == 1)
        }
        return (root, waiting)
    }

    @Test func aStoreFullOfReceiptsTakesPagesAgainOnceTheAppOpensIt() throws {
        let (root, waiting) = try fullStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try openStore(root)
        let held = try Data(contentsOf: store.periodFileURL(for: waiting))
        #expect(!held.isEmpty)
        let (first, generation) = try pair(store)
        #expect(first.status()["capture"] as? String == "permitted")
        #expect(try offer(5, to: first, generation: generation) == "accepted")
        #expect(try count(root) == 2 * 2_048 + 1)
        let next = try #require(store.getOpenPeriodId())

        // Nine days later, under a new pairing, the browser offers its last pages again.
        let later = Self.start.addingTimeInterval(9 * 86_400), laterMs = Self.startMs + 9 * Self.day
        _ = try store.updateFloorMs(wallNowMs: laterMs)
        let reopened = try openStore(root)
        #expect(try count(root) == 2 * 2_048)
        let (second, nextGeneration) = try pair(reopened, at: later, pairing: "pairing-b")
        let openPeriod = try #require(reopened.getOpenPeriodId())
        let openBytes = try reopened.periodFileByteCount(periodId: openPeriod)
        for id in 1...5 {
            #expect(try offer(id, to: second, generation: nextGeneration, at: laterMs) == "duplicate")
        }
        #expect(try reopened.periodFileByteCount(periodId: openPeriod) == openBytes)
        #expect(reopened.getAllFinalizedPeriods().map(\.periodId) == [waiting, next])
        #expect(try Data(contentsOf: reopened.periodFileURL(for: waiting)) == held)
        #expect(!reopened.storeIsFailed())
    }

    @Test func aClearCutOffPartWayStillOpensAndFinishes() throws {
        let (root, _) = try fullStore()
        let cut = newRoot()
        defer { for url in [root, cut] { try? FileManager.default.removeItem(at: url) } }
        // With so little cache SQLite writes changed pages before the commit, so the copy is what a
        // power cut leaves: a half-changed database beside the journal that restores it.
        try database(root) { db in
            try run(db, "PRAGMA cache_size = 10; PRAGMA cache_spill = 10; BEGIN IMMEDIATE; DELETE FROM receipts WHERE rowid < 40000")
            try FileManager.default.copyItem(at: root, to: cut)
            try run(db, "ROLLBACK")
        }
        #expect(throws: BrowserIntakeStoreError.self) { try database(cut, readOnly: true) { try number($0, "PRAGMA user_version") } }

        let store = try openStore(cut)
        let (authority, generation) = try pair(store)
        for id in 1...4 { #expect(try offer(id, to: authority, generation: generation) == "duplicate") }
        #expect(try offer(5, to: authority, generation: generation) == "accepted")
        #expect(try count(cut) == 2 * 2_048 + 1)
        #expect(!store.storeIsFailed())
    }

    @Test func aClearThatCannotCommitLeavesTheStoreOpenForTheNextTry() throws {
        let root = newRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        do { _ = try pair(openStore(root)) }
        try database(root) { try run($0, "BEGIN"); try add(3_000, acceptedMs: Self.startMs - Self.day, $0); try run($0, "COMMIT") }
        let injector = BrowserIntakeIOInjector()
        injector.setFailure { if $0 == .commit { throw BrowserIntakeStoreError.localIO } }
        do {
            let store = try openStore(root, injector: injector)
            #expect(!store.storeIsFailed())
            #expect(try count(root) == 3_000)
            // The failed clear left no transaction behind, so pages still go in.
            injector.setFailure(nil)
            let (authority, generation) = try pair(store)
            #expect(try offer(1, to: authority, generation: generation) == "accepted")
            #expect(!store.storeIsFailed())
        }
        let store = try openStore(root)
        #expect(try count(root) == 2_048)
        #expect(!store.storeIsFailed())
    }

    @Test func receiptsARepeatOrAWaitingPageNeedsAreKept() throws {
        let root = newRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let waiting: String, discarded: String, open: String
        do {
            let store = try openStore(root)
            let (authority, generation) = try pair(store, at: Self.start.addingTimeInterval(-86_400))
            #expect(try offer(1, to: authority, generation: generation, at: Self.startMs - Self.day) == "accepted")
            discarded = try finalize(store)
            store.markRefused([discarded])
            #expect(store.discardOffered() == .removed)
            #expect(try offer(2, to: authority, generation: generation, at: Self.startMs - Self.day) == "accepted")
            waiting = try finalize(store)
            #expect(try offer(3, to: authority, generation: generation, at: Self.startMs - Self.day) == "accepted")
            open = try #require(store.getOpenPeriodId())
            _ = try store.updateFloorMs(wallNowMs: Self.startMs)
        }
        try database(root) { db in
            try run(db, "BEGIN")
            try add(3_000, acceptedMs: Self.startMs - Self.day, db)
            try add(5, inst: "quiet", acceptedMs: Self.startMs - 200 * Self.day, db)
            try add(3_000, inst: "fast", acceptedMs: Self.startMs - 600_000, db)
            try run(db, "COMMIT")
        }
        let store = try openStore(root)
        #expect(!store.storeIsFailed())
        // Page 1 was discarded and 3,000 newer ones followed it. Pages 2 and 3 are as old, but one
        // still waits and the other's period is still open.
        #expect(try count(root, "period_id = '\(discarded)'") == 0)
        #expect(try count(root, "period_id = '\(waiting)'") == 1)
        #expect(store.getOpenPeriodId() == open)
        #expect(try count(root, "period_id = '\(open)'") == 1)
        #expect(try count(root, "inst = '\(Self.browser)'") == 2_050)
        #expect(try count(root, "inst = 'quiet'") == 5)
        #expect(try count(root, "inst = 'fast'") == 3_000)
    }

    @Test func manyInstallsShareOneBoundAndEachKeepsItsNewest() throws {
        let root = newRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        do { _ = try pair(openStore(root)) }
        let share = 81
        try database(root) { db in
            try run(db, "BEGIN")
            for install in 0..<100 {
                try add(200 - share, inst: "install-\(install)", acceptedMs: Self.startMs - 40 * Self.day, db)
                try add(share, inst: "install-\(install)", acceptedMs: Self.startMs - 20 * Self.day, db)
            }
            try run(db, "COMMIT")
        }
        let store = try openStore(root)
        #expect(!store.storeIsFailed())
        #expect(try count(root) == share * 100)
        #expect(try count(root, "accepted_at_ms = \(Self.startMs - 20 * Self.day)") == share * 100)
    }

    @Test func aDeliveredPeriodClearsReceiptsWithNoRestart() throws {
        let root = newRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try openStore(root)
        let (authority, generation) = try pair(store)
        #expect(try offer(1, to: authority, generation: generation) == "accepted")
        let period = try finalize(store)
        try database(root) { try run($0, "BEGIN"); try add(3_000, acceptedMs: Self.startMs - Self.day, $0); try run($0, "COMMIT") }
        try deliver(period, store, generation: generation)
        authority.poll(now: Self.start.addingTimeInterval(1_260))
        #expect(store.getPeriod(periodId: period) == nil)
        // Page 1 came first and is over twenty minutes old. The newest 2,048 are what is left.
        #expect(try count(root) == 2_048)
        #expect(try database(root) { try number($0, "SELECT MIN(rowid) FROM receipts") } == 3_001 - 2_048 + 1)
        #expect(!store.storeIsFailed())
    }

    @Test func aPeriodAnEarlierVersionEmptiedLetsItsReceiptsAndItsRowGo() throws {
        let root = newRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try openStore(root)
        let (authority, generation) = try pair(store)
        #expect(try offer(1, to: authority, generation: generation) == "accepted")
        let open = try #require(store.getOpenPeriodId())
        try Data().write(to: store.periodFileURL(for: open))
        try database(root) { try run($0, """
            BEGIN;
            UPDATE periods SET committed_length = 0, size = 0, file_sha256 = NULL WHERE period_id = '\(open)';
            UPDATE receipts SET size_bytes = 0 WHERE period_id = '\(open)';
            DELETE FROM period_contexts WHERE period_id = '\(open)';
            COMMIT;
            """) }
        let emptied = try finalize(store)
        #expect(store.getPeriod(periodId: emptied)?.state == "discarded")
        #expect(try offer(1, to: authority, generation: generation) == "duplicate")

        try database(root) { try run($0, "BEGIN"); try add(3_000, acceptedMs: Self.startMs - Self.day, $0); try run($0, "COMMIT") }
        _ = try store.updateFloorMs(wallNowMs: Self.startMs + 1_260_000)
        let reopened = try openStore(root)
        #expect(try count(root, "period_id = '\(emptied)'") == 0)
        #expect(try count(root) == 2_048)
        reopened.garbageCollectSettledPeriods()
        #expect(reopened.getPeriod(periodId: emptied) == nil)
        #expect(!reopened.storeIsFailed())
    }
}
#endif
