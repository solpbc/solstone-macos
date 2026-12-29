// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

#if SOLSTONE_BROWSER_INTAKE_PREVIEW

import CryptoKit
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
    func copy(_ id: String) -> URL { directory(id).appendingPathComponent(".browser_pages.jsonl.discard-backup") }
    func bytes(_ id: String) -> Data? { try? Data(contentsOf: file(id)) }

    func discardEverythingWaiting() -> Bool {
        guard case .present(let token) = store.pendingDiscardInventory() else { return false }
        return store.discardPendingPages(token).durablyCompleted
    }

    /// Discards the open page, then fails the write that would clear the discard's copy.
    func discardOpenPageLeavingCopy(_ id: String) throws {
        let writes = Recorded(0)
        injector.setFailure { point in
            guard point == .write else { return }
            writes.value += 1
            if writes.value == 4 { throw BrowserIntakeStoreError.localIO }
        }
        let completed = discardEverythingWaiting()
        injector.setFailure(nil)
        try #require(completed && exists(copy(id)) && bytes(id) == Data())
    }

    /// Fails a discard as soon as its copy is made, with the copy impossible to clear. The copy is
    /// then the same file as the page.
    func failDiscardKeepingLinkedCopy(_ id: String) throws {
        let page = file(id)
        let stopped = Recorded(false)
        injector.setFailure { point in
            guard point == .sync, !stopped.value else { return }
            stopped.value = true
            setImmutable(page, true)
            throw BrowserIntakeStoreError.localIO
        }
        let completed = discardEverythingWaiting()
        injector.setFailure(nil)
        setImmutable(page, false)
        try #require(!completed && exists(copy(id)) && !store.storeIsFailed())
    }
}

private func setImmutable(_ url: URL, _ immutable: Bool) {
    _ = chflags(url.path, immutable ? UInt32(UF_IMMUTABLE) : 0)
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

    // MARK: Delivery passes

    private func acceptingTransport() -> ScriptedBrowserTransport {
        let transport = ScriptedBrowserTransport()
        transport.succeed = true
        transport.successStatus = .ok
        return transport
    }

    private func planner(_ intake: Intake, _ transport: ScriptedBrowserTransport) throws -> BrowserUploadPlanner {
        let route = BrowserIntakeRouteState()
        _ = route.update(BrowserIntakeRouteCapability(
            serverURL: "http://127.0.0.1", identityDigest: try #require(intake.store.getActiveIdentityToken()),
            pairingGeneration: 1, transportIncarnation: 1, credentialIsCurrent: { true }))
        return BrowserUploadPlanner(store: intake.store, gate: BrowserUploadGate(store: intake.store), client: transport,
            journalFingerprint: { nil }, reportProvenDelivery: { _ in }, routeState: route)
    }

    private func status(_ intake: Intake) -> [String: Any] {
        intake.store.currentStatus(nowMs: intake.store.getFloorMs(), monotonicFreshnessMs: 0)
    }

    enum Discarding: CaseIterable, Sendable { case one, everythingWaiting }

    @Test(arguments: Discarding.allCases)
    func periodDiscardedDuringAnotherUploadIsSkipped(discarding: Discarding) async throws {
        let intake = try Intake()
        defer { intake.remove() }
        let ids = try (1...3).map { try intake.finalizedPage($0) }
        let transport = acceptingTransport()
        let uploads = Recorded(0)
        let discarded = Recorded(false)
        let store = intake.store
        transport.onUpload = {
            uploads.value += 1
            guard uploads.value == 1, case .present(let token) = store.pendingDiscardInventory() else { return }
            let chosen = discarding == .everythingWaiting ? token : BrowserPendingDiscardToken(
                storeIncarnation: token.storeIncarnation, openPeriodId: nil, finalizedPeriodIds: [ids[1]])
            discarded.value = store.discardPendingPages(chosen).durablyCompleted
        }
        let pass = try planner(intake, transport)
        await pass.planAndUpload()

        #expect(discarded.value)
        let states = ids.map { store.getPeriod(periodId: $0)?.state ?? "none" }
        #expect(states == ["delivered", "discarded", discarding == .one ? "delivered" : "discarded"])
        #expect(uploads.value == (discarding == .one ? 2 : 1))
        #expect(!store.storeIsFailed())
        #expect(status(intake)["capture"] as? String == "permitted")
        #expect(status(intake)["failure"] == nil)
    }

    @Test(arguments: [false, true])
    func periodReleasedAfterListingIsSkipped(collected: Bool) throws {
        let intake = try Intake()
        defer { intake.remove() }
        let id = try intake.finalizedPage(1)
        let listed = try #require(intake.store.getAllFinalizedPeriods().first)
        let ack = try intake.ack(for: id)
        try intake.store.publishDeliveryAck(ack)
        try intake.store.releaseProven(periodId: id, binding: ack, nowMs: intake.store.getFloorMs())
        if collected { intake.store.garbageCollectSettledPeriods() }
        #expect((intake.store.getPeriod(periodId: id) == nil) == collected)

        #expect(throws: Never.self) { try intake.store.validateFinalizedPayload(listed) }
        #expect(!intake.store.storeIsFailed())
    }

    @Test(arguments: [false, true])
    func damagedWaitingPeriodStillStopsDelivery(fileMissing: Bool) async throws {
        let intake = try Intake()
        defer { intake.remove() }
        let ids = try (1...3).map { try intake.finalizedPage($0) }
        let transport = acceptingTransport()
        let uploads = Recorded(0)
        let file = intake.file(ids[1])
        let length = try Data(contentsOf: file).count
        transport.onUpload = {
            uploads.value += 1
            guard uploads.value == 1 else { return }
            if fileMissing { try? FileManager.default.removeItem(at: file) }
            else { try? Data(repeating: 120, count: length).write(to: file) }
        }
        let pass = try planner(intake, transport)
        await pass.planAndUpload()

        #expect(uploads.value == 1)
        #expect(intake.store.storeIsFailed())
        #expect(intake.store.getPeriod(periodId: ids[1])?.state == "finalized")
    }

    @Test func periodDiscardedBeforeItsUploadIsReservedIsNotSent() async throws {
        let intake = try Intake()
        defer { intake.remove() }
        let id = try intake.finalizedPage(1)
        let store = intake.store
        let file = intake.file(id)
        let bytes = try Data(contentsOf: file)
        let transport = acceptingTransport()
        let uploads = Recorded(0)
        transport.onUpload = { uploads.value += 1 }
        let sizeChecks = Recorded(0)
        intake.injector.setFailure { point in
            guard point == .size else { return }
            sizeChecks.value += 1
            // The second size check is the planner measuring the file it just validated. The bytes go
            // back for that measurement, so the discard lands between it and the reservation.
            guard sizeChecks.value == 2, case .present(let token) = store.pendingDiscardInventory() else { return }
            guard store.discardPendingPages(token).durablyCompleted else { return }
            try bytes.write(to: file)
        }
        let pass = try planner(intake, transport)
        await pass.planAndUpload()
        intake.injector.setFailure(nil)

        #expect(store.getPeriod(periodId: id)?.state == "discarded")
        #expect(uploads.value == 0)
        #expect(names(in: store.stagingRootURL()).isEmpty)
        #expect(!store.storeIsFailed())
        #expect(status(intake)["delivery"] as? String != "failed")
        #expect(status(intake)["failure"] == nil)
    }

    // MARK: Discards

    /// Opens a copy of the spool. From the moment that opening first changes the period's files, it
    /// also opens what a stop at each write and sync would leave. Returns how many such stops.
    private func afterEveryOpening(of root: URL, period id: String, _ check: (Intake) throws -> Void) throws -> Int {
        let copies = root.appendingPathExtension("openings")
        defer { try? FileManager.default.removeItem(at: copies) }
        try FileManager.default.createDirectory(at: copies, withIntermediateDirectories: false)
        let first = copies.appendingPathComponent("0")
        try FileManager.default.copyItem(at: root, to: first)
        let directory = first.appendingPathComponent("periods/\(id)", isDirectory: true)
        let before = names(in: directory)
        let stops = Recorded(0)
        let opened = try Intake(at: first) { point in
            guard point == .write || point == .sync, stops.value > 0 || names(in: directory) != before else { return }
            stops.value += 1
            try FileManager.default.copyItem(at: first, to: copies.appendingPathComponent("\(stops.value)"))
        }
        try check(opened)
        for stop in 0..<stops.value { try check(Intake(at: copies.appendingPathComponent("\(stop + 1)"))) }
        return stops.value
    }

    @Test(arguments: [20, 100, 300], [false, true])
    func acceptedPageSurvivesAnEarlierDiscardCopy(length: Int, finalized: Bool) throws {
        let intake = try Intake()
        defer { intake.remove() }
        let id = try intake.openPage(1, length: 100)
        try intake.discardOpenPageLeavingCopy(id)
        #expect(try intake.openPage(2, length: length) == id)
        #expect(!exists(intake.copy(id)))
        let page = try #require(intake.bytes(id))
        if finalized { try intake.finalize(id, openReplacement: false) }

        let reopened = try Intake(at: intake.root)
        #expect(!reopened.store.storeIsFailed())
        #expect(reopened.bytes(id) == page)
        #expect(reopened.store.getPeriod(periodId: id)?.state == (finalized ? "finalized" : "open"))
        #expect(try reopened.accept(1, length: 100)["result"] as? String == "duplicate")
        #expect(try reopened.accept(2, length: length)["result"] as? String == "duplicate")
        #expect(reopened.bytes(id) == page)
    }

    enum DiscardFault: CaseIterable, Sendable { case none, clearing, committing }

    @Test(arguments: [false, true], DiscardFault.allCases)
    func everyInterruptionAroundADiscardKeepsOneSide(finalized: Bool, fault: DiscardFault) throws {
        let intake = try Intake()
        let copies = intake.root.appendingPathExtension("stops")
        defer { intake.remove(); try? FileManager.default.removeItem(at: copies) }
        try FileManager.default.createDirectory(at: copies, withIntermediateDirectories: false)
        let id = try intake.openPage(1, length: 100)
        if finalized { try intake.finalize(id, openReplacement: false) }
        let old = try #require(intake.bytes(id))

        // Copy the spool at every step that is about to change the disk.
        let root = intake.root
        let clearingWrite = finalized ? 3 : 4
        let stops = Recorded<[BrowserIntakeIOPoint]>([])
        intake.injector.setFailure { point in
            guard [.write, .sync, .begin, .commit].contains(point) else { return }
            stops.value.append(point)
            try FileManager.default.copyItem(at: root, to: copies.appendingPathComponent("\(stops.value.count)"))
            let seen = stops.value.filter { $0 == point }.count
            if fault == .committing, point == .commit, seen == 1 { throw BrowserIntakeStoreError.localIO }
            if fault == .clearing, point == .write, seen == clearingWrite { throw BrowserIntakeStoreError.localIO }
        }
        #expect(intake.discardEverythingWaiting() == (fault != .committing))
        let commit = try #require(stops.value.firstIndex(of: .commit)) + 1
        let takesAnotherPage = !finalized && fault != .committing
        if takesAnotherPage { _ = try intake.openPage(2, length: 60) }
        intake.injector.setFailure(nil)
        // The page is there only once the commit that accepts it is done.
        let lastCommit = try #require(stops.value.lastIndex(of: .commit)) + 1
        let last = stops.value.count + 1
        try FileManager.default.copyItem(at: root, to: copies.appendingPathComponent("\(last)"))
        let new = intake.bytes(id) ?? Data()
        #expect(!takesAnotherPage || !new.isEmpty)
        #expect(!intake.store.storeIsFailed())

        var interruptedOpenings = 0
        for stop in 1...last {
            interruptedOpenings += try afterEveryOpening(of: copies.appendingPathComponent("\(stop)"), period: id) { opened in
                #expect(!opened.store.storeIsFailed(), "stop \(stop)")
                if fault == .committing || stop <= commit {
                    #expect(opened.bytes(id) == old, "stop \(stop)")
                } else if finalized {
                    #expect(opened.bytes(id) == nil, "stop \(stop)")
                    #expect(opened.store.getPeriod(periodId: id)?.state == "discarded", "stop \(stop)")
                } else {
                    #expect(opened.bytes(id) == (stop > lastCommit ? new : Data()), "stop \(stop)")
                }
                #expect(!exists(opened.copy(id)), "stop \(stop)")
            }
        }
        #expect(interruptedOpenings > 0)
    }

    enum HeldState: String, CaseIterable, Sendable { case open, finalizing, finalized, delivered, removed }

    /// Accepts page 2 and brings its period to `state` with a different file as its discard copy,
    /// which is how an earlier version could leave a spool.
    private func periodBesideAnUnrelatedCopy(_ intake: Intake, _ state: HeldState, copyLength: (Int) -> Int) throws -> (id: String, page: Data, copy: Data) {
        let id = try intake.openPage(2, length: 100)
        let page = try #require(intake.bytes(id))
        let copy = Data(repeating: UInt8(ascii: "x"), count: copyLength(page.count))
        if state == .finalizing {
            intake.store.crashPoint = .afterFinalizeSync
            #expect(throws: BrowserIntakeStoreError.localIO) { try intake.finalize(id, openReplacement: false) }
        } else if state != .open {
            try intake.finalize(id, openReplacement: false)
        }
        try copy.write(to: intake.copy(id))
        if state == .delivered || state == .removed {
            let ack = try intake.ack(for: id)
            let now = intake.store.getFloorMs()
            // The copy keeps the release from finishing its cleanup.
            if state == .removed {
                #expect(throws: BrowserIntakeStoreError.localIO) {
                    try intake.store.removeProvenSegment(periodId: id, binding: ack, nowMs: now)
                }
            } else {
                try intake.store.publishDeliveryAck(ack)
                #expect(throws: BrowserIntakeStoreError.localIO) {
                    try intake.store.releaseProven(periodId: id, binding: ack, nowMs: now)
                }
            }
        }
        let row = try #require(intake.store.getPeriod(periodId: id))
        try #require(row.state == state.rawValue && !row.cleanupDurable && intake.bytes(id) == page)
        return (id, page, copy)
    }

    @Test(arguments: HeldState.allCases, [-30, 0, 30])
    func pageStandsBesideACopyFromAnEarlierVersion(state: HeldState, longer: Int) throws {
        let intake = try Intake()
        defer { intake.remove() }
        let neighbour = try intake.finalizedPage(1)
        let neighbourPage = try #require(intake.bytes(neighbour))
        let (id, page, _) = try periodBesideAnUnrelatedCopy(intake, state) { $0 + longer }
        let digest = SHA256.hash(data: page).map { String(format: "%02x", $0) }.joined()

        let interruptedOpenings = try afterEveryOpening(of: intake.root, period: id) { opened in
            #expect(!opened.store.storeIsFailed())
            #expect(!exists(opened.copy(id)))
            #expect(opened.bytes(neighbour) == neighbourPage)
            let row = try #require(opened.store.getPeriod(periodId: id))
            switch state {
            case .open:
                #expect(row.state == "open")
                #expect(opened.bytes(id) == page)
            case .finalizing, .finalized:
                #expect(row.state == "finalized")
                #expect(opened.bytes(id) == page)
                #expect(row.committedLength == page.count)
                #expect(row.fileSha256 == digest)
            case .delivered, .removed:
                #expect(row.state == state.rawValue && row.cleanupDurable)
                #expect(opened.bytes(id) == nil)
                opened.store.garbageCollectSettledPeriods()
                #expect(!exists(opened.directory(id)))
            }
            #expect(try opened.accept(2, length: 100)["result"] as? String == "duplicate")
        }
        #expect(interruptedOpenings > 0)
    }

    @Test(arguments: [HeldState.delivered, .removed])
    func finishedPeriodWithoutItsFileCleansUpBesideAnUnrelatedCopy(state: HeldState) throws {
        let intake = try Intake()
        defer { intake.remove() }
        let (id, _, _) = try periodBesideAnUnrelatedCopy(intake, state) { $0 }
        try FileManager.default.removeItem(at: intake.file(id))

        let reopened = try Intake(at: intake.root)
        #expect(!reopened.store.storeIsFailed())
        #expect(reopened.bytes(id) == nil)
        #expect(reopened.store.getPeriod(periodId: id)?.cleanupDurable == true)
        reopened.store.garbageCollectSettledPeriods()
        #expect(reopened.store.getPeriod(periodId: id) == nil)
        #expect(!exists(intake.directory(id)))
    }

    enum Unmatched: CaseIterable, Sendable { case shortFile, emptyFile, missingFile, shortFinalizingFile, emptyFinalizingFile, damagedFinalizedFile, noRow }

    @Test(arguments: Unmatched.allCases)
    func copyAndFileThatMatchNothingBothStay(shape: Unmatched) throws {
        let intake = try Intake()
        defer { intake.remove() }
        let state: HeldState
        switch shape {
        case .shortFinalizingFile, .emptyFinalizingFile: state = .finalizing
        case .damagedFinalizedFile: state = .finalized
        case .shortFile, .emptyFile, .missingFile, .noRow: state = .open
        }
        // An empty or missing open file beside a copy of the right length is an interrupted discard,
        // so those copies are longer. The others have the length their row names.
        let extra = shape == .emptyFile || shape == .missingFile || shape == .damagedFinalizedFile ? 30 : 0
        let made = try periodBesideAnUnrelatedCopy(intake, state) { $0 + extra }
        var id = made.id
        switch shape {
        case .shortFile, .shortFinalizingFile: try made.page.prefix(40).write(to: intake.file(id))
        case .emptyFile, .emptyFinalizingFile: try Data().write(to: intake.file(id))
        case .missingFile: try FileManager.default.removeItem(at: intake.file(id))
        case .damagedFinalizedFile: try Data(repeating: UInt8(ascii: "y"), count: made.page.count).write(to: intake.file(id))
        case .noRow:
            id = UUID().uuidString
            try FileManager.default.createDirectory(at: intake.directory(id), withIntermediateDirectories: false)
            try FileManager.default.moveItem(at: intake.copy(made.id), to: intake.copy(id))
        }
        let file = intake.bytes(id)

        let reopened = try BrowserIntakeStore(rootURL: intake.root, projection: intake.projection)
        #expect(reopened.storeIsFailed())
        #expect(intake.bytes(id) == file)
        #expect(try Data(contentsOf: intake.copy(id)) == made.copy)
    }

    @Test(arguments: [false, true])
    func pageWaitsWhileAnEarlierCopyCannotBeCleared(untilTheNextPeriod: Bool) throws {
        let intake = try Intake()
        let id = try intake.openPage(1)
        try intake.discardOpenPageLeavingCopy(id)
        let copy = intake.copy(id)
        setImmutable(copy, true)
        defer { setImmutable(copy, false); intake.remove() }

        let refused = try intake.accept(2)
        #expect(refused["result"] as? String == "rejected")
        #expect(refused["class"] as? String == "retryable")
        #expect(intake.bytes(id) == Data())
        #expect(intake.store.getPeriod(periodId: id)?.committedLength == 0)
        #expect(!intake.store.storeIsFailed())

        if untilTheNextPeriod {
            intake.clock.advance(by: BrowserIntakeStore.periodWindowSeconds)
            intake.authority.poll(now: intake.clock.now)
            #expect(try intake.openPage(2) != id)
        } else {
            setImmutable(copy, false)
            #expect(try intake.openPage(2) == id)
            #expect(!exists(copy))
        }
        #expect(!intake.store.storeIsFailed())
    }

    @Test func pageIsKeptWhenOpeningCannotClearAnEarlierCopy() throws {
        let intake = try Intake()
        let (id, page, _) = try periodBesideAnUnrelatedCopy(intake, .open) { $0 }
        let copy = intake.copy(id)
        setImmutable(copy, true)
        defer { setImmutable(copy, false); intake.remove() }
        #expect(throws: (any Error).self) { try Intake(at: intake.root) }
        #expect(intake.bytes(id) == page)

        setImmutable(copy, false)
        let reopened = try Intake(at: intake.root)
        #expect(!reopened.store.storeIsFailed())
        #expect(reopened.bytes(id) == page)
    }

    enum EarlierCopy: CaseIterable, Sendable { case besideAnEmptyPeriod, beforeAnotherPage, sameFileOpen, sameFileFinalized }

    @Test(arguments: EarlierCopy.allCases)
    func discardAfterAnEarlierCopyLeavesNothingWaiting(earlier: EarlierCopy) throws {
        let intake = try Intake()
        defer { intake.remove() }
        var ids: [String] = []
        switch earlier {
        case .besideAnEmptyPeriod:
            let uploading = try intake.finalizedPage(1)
            let reservation = intake.store.stagingRootURL().appendingPathComponent("browser-upload-\(UUID().uuidString)")
            try intake.store.registerStagingDirectory(reservation, reservedBytes: 0, periodId: uploading)
            let open = try intake.openPage(2)
            try intake.discardOpenPageLeavingCopy(open)
            try intake.store.releaseStagingDirectory(reservation)
            ids = [uploading, open]
        case .beforeAnotherPage:
            ids = [try intake.openPage(1)]
            try intake.discardOpenPageLeavingCopy(ids[0])
            _ = try intake.openPage(2)
        case .sameFileOpen:
            ids = [try intake.openPage(1)]
            try intake.failDiscardKeepingLinkedCopy(ids[0])
        case .sameFileFinalized:
            ids = [try intake.finalizedPage(1, openReplacement: false)]
            try intake.failDiscardKeepingLinkedCopy(ids[0])
        }

        #expect(intake.discardEverythingWaiting())
        #expect(intake.store.pendingDiscardInventory() == .empty)
        for id in ids {
            #expect((intake.bytes(id) ?? Data()).isEmpty)
            #expect(!exists(intake.copy(id)))
        }
        #expect(!intake.store.storeIsFailed())
    }

    @Test(arguments: [false, true])
    func pageAfterAnEarlierCopyIsDeliveredOnce(sameFile: Bool) async throws {
        let intake = try Intake()
        defer { intake.remove() }
        let id: String
        if sameFile {
            id = try intake.finalizedPage(1, openReplacement: false)
            try intake.failDiscardKeepingLinkedCopy(id)
        } else {
            id = try intake.openPage(1)
            try intake.discardOpenPageLeavingCopy(id)
            _ = try intake.openPage(2)
            try intake.finalize(id, openReplacement: false)
        }
        let transport = acceptingTransport()
        let uploads = Recorded(0)
        transport.onUpload = { uploads.value += 1 }
        let passes = try planner(intake, transport)
        await passes.planAndUpload()
        await passes.planAndUpload()

        #expect(uploads.value == 1)
        #expect(intake.store.getPeriod(periodId: id)?.state == "delivered")
        #expect(intake.store.getPeriod(periodId: id)?.cleanupDurable == true)
        #expect(status(intake)["failure"] == nil)
        let reopened = try Intake(at: intake.root)
        #expect(!reopened.store.storeIsFailed())
    }
}

#endif
