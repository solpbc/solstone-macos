// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

#if SOLSTONE_BROWSER_INTAKE_PREVIEW

import Foundation
import MacTestSupport
import Testing
@testable import solstone

/// One answer from a journal, as it arrives.
struct BrowserJournalAnswer: Sendable, CustomTestStringConvertible {
    let status: Int
    let body: String
    var error: URLError?

    init(_ status: Int, reason: String? = nil, body: String = "") {
        self.status = status
        self.body = reason.map { #"{"error":"Ingest request failed","reason_code":"\#($0)","detail":"test"}"# } ?? body
    }

    static let noAnswer: Self = {
        var answer = Self(0)
        answer.error = URLError(.networkConnectionLost)
        return answer
    }()

    var testDescription: String { error == nil ? "\(status) \(body)" : "no answer" }

    /// The only answers that say a batch can't go in because of what it contains.
    static let refusals = [
        Self(413), Self(413, reason: "multipart_part_too_large"),
        Self(400, reason: "browser_record_invalid"), Self(400, reason: "multipart_part_too_large"),
    ]

    static let waiting = [
        Self(400), Self(400, reason: "envelope_invalid"), Self(400, reason: "multipart_malformed"),
        Self(400, reason: "protocol_version_required"), Self(400, body: "browser_record_invalid"),
        Self(401, reason: "auth_required"), Self(403, reason: "linked_device_required"), Self(403, reason: "pl_revoked"),
        Self(404), Self(408), Self(426, reason: "protocol_version_legacy"), Self(429, reason: "service_busy"),
        Self(409, reason: "content_conflict"), Self(409, reason: "pairing_identity_unavailable"),
        Self(409, reason: "foreign_stream_binding"), Self(409, reason: "malformed_evidence_row"),
        Self(422, reason: "browser_record_invalid"),
        Self(500), Self(500, reason: "journal_write_failed"), Self(500, reason: "browser_record_invalid"),
        Self(503), Self(503, reason: "feature_unavailable"),
        Self(200), Self(200, body: completeUploadResponseJSON(segment: "000000_1")), .noAnswer,
    ]
}

/// Settings may offer to delete only the browser pages a journal refused for what they contain.
/// Every answer here is a status and a body read by the real upload client.
@Suite("BrowserRefusedPages")
struct BrowserRefusedPagesTests {
    private final class Spool {
        let root = URL(fileURLWithPath: "/private/var/tmp/solstone-refused-pages-\(UUID().uuidString)", isDirectory: true)
        let injector = BrowserIntakeIOInjector()
        let clock = BrowserTestClock(Date(timeIntervalSince1970: 1_700_000_000))
        let routes = BrowserIntakeRouteState()
        let journal = ObserverURLProtocolStore()
        let store: BrowserIntakeStore
        let authority: BrowserIntakeAuthority
        let planner: BrowserUploadPlanner

        init() throws {
            let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let projection = try BrowserContractProjection(rootURL: repository.appendingPathComponent("vendor"))
            let wall = clock
            store = try BrowserIntakeStore(rootURL: root, projection: projection, ioInjector: injector)
            authority = BrowserIntakeAuthority(store: store, projection: projection, wallClock: { wall.now }, timeZone: TimeZone(secondsFromGMT: 0)!)
            planner = BrowserUploadPlanner(store: store, gate: BrowserUploadGate(store: store),
                client: UploadClient(sessionConfiguration: observerURLProtocolConfiguration(store: journal)),
                journalFingerprint: { nil }, reportProvenDelivery: { _ in }, routeState: routes)
            try pair("journal-a")
        }

        func remove() { try? FileManager.default.removeItem(at: root) }

        func pair(_ identity: String) throws {
            _ = try authority.testConnectionGeneration(identityToken: identity)
            try connect(1)
        }

        func connect(_ incarnation: UInt64) throws {
            routes.update(BrowserIntakeRouteCapability(serverURL: "http://127.0.0.1",
                identityDigest: try #require(store.getActiveIdentityToken()), pairingGeneration: 1,
                transportIncarnation: incarnation, credentialIsCurrent: { true }))
        }

        /// One page in a batch of its own, closed and waiting.
        func waitingPage(_ number: Int) throws -> String {
            let id = try openPage(number)
            clock.advance(by: 1)
            try store.finalizePeriod(periodId: id, reason: "test", civilDate: clock.now, timeZone: TimeZone(secondsFromGMT: 0)!)
            return id
        }

        func openPage(_ number: Int) throws -> String {
            let now = store.getFloorMs()
            let reply = try authority.accept(bytes: JSONSerialization.data(withJSONObject: [
                "type": "batch", "destination_generation": try #require(store.getDestinationGeneration()),
                "inst": "refused", "batch_id": String(format: "%032x", number), "queued_at_ms": now,
                "records": [["t": "segment_start", "ts": now, "ctx": "ctx-\(number)",
                             "blocks": [["id": "b", "text": "page-\(number)-text"]]]]
            ] as [String: Any]), direction: "extension_to_host")
            return try #require(reply["period_id"] as? String)
        }

        func accepts(_ id: String) throws -> BrowserJournalAnswer {
            let period = try #require(store.getPeriod(periodId: id))
            return BrowserJournalAnswer(200, body: completeUploadResponseJSON(segment: try #require(period.requestedSegment),
                descriptors: [("browser_pages.jsonl", "browser_pages.jsonl", UInt64(period.committedLength), try #require(period.fileSha256), "written")]))
        }

        /// Runs one delivery pass, in which the journal gives each page its own answer.
        func deliver(_ answers: [Int: BrowserJournalAnswer], beforeReply: (@Sendable () -> Void)? = nil) async {
            journal.reset()
            for (number, answer) in answers {
                journal.registerBodyRoute(path: IngestProtocolV3.uploadPath, bodyContains: "page-\(number)-text",
                    statusCode: answer.status, body: answer.body, error: answer.error, beforeReply: beforeReply)
            }
            await planner.planAndUpload()
        }

        var sent: Int { journal.snapshotRequests().count }
        func bytes(_ id: String) -> Data? { try? Data(contentsOf: store.periodFileURL(for: id)) }
        func state(_ id: String) -> String? { store.getPeriod(periodId: id)?.state }
        func failure() -> String? { store.currentStatus(nowMs: store.getFloorMs(), monotonicFreshnessMs: 0)["failure"] as? String }

        func token(_ ids: [String]) throws -> BrowserPendingDiscardToken {
            guard case .present(let token) = store.pendingDiscardInventory(), token.finalizedPeriodIds == ids else {
                throw BrowserIntakeStoreError.localIO
            }
            return token
        }
    }

    private final class Seen<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Value?
        var value: Value? {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    @Test(arguments: BrowserJournalAnswer.refusals)
    func onlyTheRefusedBatchIsOfferedAndRemoved(refusal: BrowserJournalAnswer) async throws {
        let spool = try Spool()
        defer { spool.remove() }
        let refused = try spool.waitingPage(1), other = try spool.waitingPage(2), open = try spool.openPage(3)
        let otherBytes = spool.bytes(other), openBytes = spool.bytes(open)
        #expect(spool.store.offeredForDiscard() == [])

        await spool.deliver([1: refusal, 2: BrowserJournalAnswer(503)])
        #expect(spool.sent == 2)
        #expect(spool.store.offeredForDiscard() == [refused])
        #expect(spool.store.discardOffered() == .removed)
        #expect(spool.bytes(refused) == nil)
        #expect(spool.state(refused) == "discarded")
        #expect(spool.store.offeredForDiscard() == [])
        #expect(spool.bytes(other) == otherBytes && spool.state(other) == "finalized")
        #expect(spool.bytes(open) == openBytes && spool.state(open) == "open")

        await spool.deliver([2: try spool.accepts(other)])
        #expect(spool.sent == 1)
        #expect(spool.state(other) == "delivered")
        #expect(!spool.store.storeIsFailed())
    }

    @Test(arguments: BrowserJournalAnswer.waiting)
    func anyOtherAnswerLeavesEveryBatchWaiting(answer: BrowserJournalAnswer) async throws {
        let spool = try Spool()
        defer { spool.remove() }
        let ids = try (1...2).map { try spool.waitingPage($0) }
        let bytes = ids.map { spool.bytes($0) }
        #expect(!bytes.contains(nil))

        // Asked for anyway, as if they had been offered a moment earlier.
        await spool.deliver([1: BrowserJournalAnswer.refusals[2], 2: BrowserJournalAnswer.refusals[2]])
        let token = try spool.token(ids)
        #expect(spool.store.finalizedWaitingCount() == 0)
        await spool.deliver([1: answer, 2: answer])
        #expect(spool.sent == 2)
        #expect(spool.store.finalizedWaitingCount() == 2)
        #expect(!spool.store.hasRefusedPeriods())
        #expect(spool.store.pendingDiscardInventory() == .empty)
        #expect(spool.store.discardPendingPages(token).result == .nothingToRemove)
        #expect(ids.map { spool.bytes($0) } == bytes)
        #expect(ids.map { spool.state($0) } == ["finalized", "finalized"])
        #expect(!spool.store.storeIsFailed())
    }

    @Test(arguments: [false, true])
    func aBatchWhoseUploadNeverStartedIsWaiting(refusedBefore: Bool) async throws {
        let spool = try Spool()
        defer { spool.remove() }
        let id = try spool.waitingPage(1)
        let bytes = spool.bytes(id)
        if refusedBefore {
            await spool.deliver([1: BrowserJournalAnswer.refusals[2]])
            #expect(spool.store.offeredForDiscard() == [id])
        }

        // No room is left to make the upload's own copy.
        spool.injector.setSizeOverride { url, actual in url.lastPathComponent == "intake.sqlite" ? 1 << 40 : actual }
        await spool.deliver([1: BrowserJournalAnswer.refusals[2]])
        #expect(spool.sent == 0)
        #expect(spool.failure() == "resource_exhausted")
        #expect(spool.store.offeredForDiscard() == [])
        #expect(spool.bytes(id) == bytes && spool.state(id) == "finalized")
    }

    @Test func aBatchDeliveredBeforeItsDiscardIsNotReportedAsDiscarded() async throws {
        let spool = try Spool()
        defer { spool.remove() }
        let id = try spool.waitingPage(1)
        await spool.deliver([1: BrowserJournalAnswer.refusals[2]])
        let token = try spool.token([id])
        await spool.deliver([1: try spool.accepts(id)])

        #expect(spool.store.offeredForDiscard() == [])
        #expect(spool.store.discardPendingPages(token).result == .nothingToRemove)
        #expect(spool.state(id) == "delivered")
    }

    @Test func aBatchThatStoppedBeingRefusedIsKeptWhenTheOtherIsDiscarded() async throws {
        let spool = try Spool()
        defer { spool.remove() }
        let refused = try spool.waitingPage(1), waiting = try spool.waitingPage(2)
        let bytes = spool.bytes(waiting)
        await spool.deliver([1: BrowserJournalAnswer.refusals[2], 2: BrowserJournalAnswer.refusals[2]])
        let token = try spool.token([refused, waiting])
        await spool.deliver([1: BrowserJournalAnswer.refusals[2], 2: BrowserJournalAnswer(503)])

        #expect(spool.store.discardPendingPages(token).result == .removed)
        #expect(spool.bytes(refused) == nil && spool.state(refused) == "discarded")
        #expect(spool.bytes(waiting) == bytes && spool.state(waiting) == "finalized")
        #expect(spool.store.offeredForDiscard() == [])
        #expect(spool.store.finalizedWaitingCount() == 1)
    }

    @Test func aBatchBeingSentAgainStaysOfferedAndIsNotRemoved() async throws {
        let spool = try Spool()
        defer { spool.remove() }
        let id = try spool.waitingPage(1)
        let bytes = spool.bytes(id)
        await spool.deliver([1: BrowserJournalAnswer.refusals[2]])

        let store = spool.store
        let offered = Seen<[String]>(), result = Seen<BrowserPendingDiscardResult>()
        await spool.deliver([1: BrowserJournalAnswer.refusals[2]]) {
            offered.value = store.offeredForDiscard()
            result.value = store.discardOffered()
        }
        #expect(offered.value == [id])
        #expect(result.value == .notFinished)
        #expect(spool.bytes(id) == bytes && spool.state(id) == "finalized")
        #expect(spool.store.offeredForDiscard() == [id])
        #expect(spool.store.discardOffered() == .removed)
    }

    @Test(arguments: ["journal-a", "journal-b", nil])
    func aChangedJournalForgetsWhatTheLastOneRefused(next: String?) async throws {
        let spool = try Spool()
        defer { spool.remove() }
        let id = try spool.waitingPage(1)
        let bytes = spool.bytes(id)
        await spool.deliver([1: BrowserJournalAnswer.refusals[2]])
        try spool.authority.reconcileIdentity("journal-a", mode: .reload)
        let token = try spool.token([id])

        if let next { try spool.pair(next) } else { try spool.authority.reconcileIdentity(nil, mode: .replace) }
        #expect(spool.store.offeredForDiscard() == [])
        #expect(spool.store.discardPendingPages(token).result == .nothingToRemove)
        #expect(spool.bytes(id) == bytes && spool.state(id) == "finalized")
    }

    enum Replaced: CaseIterable, Sendable { case journal, reloadedJournal, connection }

    @Test(arguments: Replaced.allCases)
    func aLateRefusalIsNotRemembered(replaced: Replaced) async throws {
        let spool = try Spool()
        defer { spool.remove() }
        let id = try spool.waitingPage(1)
        let generation = spool.store.getDestinationGeneration()
        let identity = try #require(spool.store.getActiveIdentityToken())
        let swapped = Seen<Bool>()
        nonisolated(unsafe) let current = spool
        await spool.deliver([1: BrowserJournalAnswer.refusals[2]]) {
            do {
                switch replaced {
                case .journal: try current.pair("journal-b")
                case .reloadedJournal:
                    try current.authority.reconcileIdentity("journal-b", mode: .reload)
                    try current.connect(1)
                case .connection: try current.connect(2)
                }
                swapped.value = true
            } catch { swapped.value = false }
        }
        #expect(swapped.value == true)
        #expect(spool.sent == 1)
        #expect(spool.store.offeredForDiscard() == [])

        // The store holds the same line by itself, for a journal that changes just after the check.
        if replaced != .connection {
            #expect((spool.store.getDestinationGeneration() == generation) == (replaced == .reloadedJournal))
            spool.store.finishDeliveryAttempt(periodId: id, refused: true, identity: identity, generation: generation)
            #expect(spool.store.offeredForDiscard() == [])
        }
        #expect(spool.state(id) == "finalized")
    }

    @Test func nothingIsOfferedWhileNoJournalCanAnswer() async throws {
        let spool = try Spool()
        defer { spool.remove() }
        let id = try spool.waitingPage(1)
        await spool.deliver([1: BrowserJournalAnswer.refusals[2]])
        #expect(spool.store.offeredForDiscard() == [id])

        spool.routes.update(nil)
        // The pass reports a change once, so what settings shows follows it.
        #expect(await spool.planner.planAndUploadDidWork())
        #expect(spool.store.offeredForDiscard() == [])
        #expect(await !spool.planner.planAndUploadDidWork())
        #expect(spool.state(id) == "finalized")
    }

    @Test func removingTheLastRefusedBatchClearsTheRejection() async throws {
        let spool = try Spool()
        defer { spool.remove() }
        let first = try spool.waitingPage(1), second = try spool.waitingPage(2)
        await spool.deliver([1: BrowserJournalAnswer.refusals[2]])
        let token = try spool.token([first])
        _ = try spool.waitingPage(3)
        // The last answer of the pass is about the journal, and leaves the same failure word.
        await spool.deliver([1: BrowserJournalAnswer.refusals[2], 2: BrowserJournalAnswer.refusals[2], 3: BrowserJournalAnswer(503, reason: "feature_unavailable")])
        #expect(spool.failure() == "journal_rejected")
        #expect(spool.store.finalizedWaitingCount() == 1)

        #expect(spool.store.discardPendingPages(token).result == .removed)
        #expect(spool.store.offeredForDiscard() == [second])
        #expect(spool.failure() == "journal_rejected")
        #expect(spool.store.discardOffered() == .removed)
        #expect(spool.failure() == nil)
        #expect(!spool.store.hasRefusedPeriods())
        #expect(spool.store.finalizedWaitingCount() == 1)
    }

    @Test @MainActor func aRefusedBatchStillCountsAfterAnotherIsDelivered() async throws {
        let spool = try Spool()
        defer { spool.remove() }
        let refused = try spool.waitingPage(1), delivered = try spool.waitingPage(2)
        await spool.deliver([1: BrowserJournalAnswer.refusals[2], 2: try spool.accepts(delivered)])
        #expect(spool.state(delivered) == "delivered")
        #expect(spool.failure() == nil)
        #expect(spool.store.offeredForDiscard() == [refused])
        #expect(spool.store.hasRefusedPeriods())
        #expect(spool.store.finalizedWaitingCount() == 0)

        let app = QuietConnectedStatusTests().makeDeliveredAppState().appState
        #expect(!app.showsNothingWaiting)
        app.browserHostSnapshot.publish(BrowserHostSnapshotValue(
            finalizedWaitingCount: spool.store.finalizedWaitingCount(), hasRefusedPeriods: spool.store.hasRefusedPeriods()))
        #expect(app.waitingCountsBySource[.browsers] == nil)
        #expect(app.showsNothingWaiting)

        #expect(spool.store.discardOffered() == .removed)
        #expect(!spool.store.hasRefusedPeriods())
    }

    @Test func aBatchThatCannotBeReadIsNeitherRemovedNorReportedAsGone() async throws {
        let spool = try Spool()
        defer { spool.remove() }
        let id = try spool.waitingPage(1)
        let bytes = spool.bytes(id)
        await spool.deliver([1: BrowserJournalAnswer.refusals[2]])
        let token = try spool.token([id])

        spool.injector.setFailure { point in
            if point == .step { throw BrowserIntakeStoreError.localIO }
        }
        let observation = spool.store.discardPendingPages(token)
        spool.injector.setFailure(nil)
        #expect(observation.result == .notFinished)
        #expect(observation.inventory == .unavailable)
        #expect(spool.bytes(id) == bytes)
        #expect(spool.store.pendingDiscardInventory() == .unavailable)
        #expect(spool.store.discardPendingPages(token).result == .notFinished)
        #expect(spool.bytes(id) == bytes)
    }
}

#endif
