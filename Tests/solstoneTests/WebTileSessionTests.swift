// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import Testing
import TileHostKit
@testable import solstone

// The tile view's journal side, the same in both Apple apps. Every fixture here is made up:
// invented tile ids, session ids and bytes, no journal content.

private let tileA = "tl_0123456789abcdef01234567"
private let tileB = "tl_89abcdef0123456789abcdef"
private let html = Data("<!doctype html><title>probe</title>".utf8)
private let manifestOne = Data("manifest one".utf8)
private let manifestTwo = Data("manifest two".utf8)

private func cid(_ bytes: Data, _ codec: UInt8) -> String {
    WebTileCID.encode(TilePackage.cidV1(bytes, codec: codec))
}

private func json(_ object: Any) -> Data {
    try! JSONSerialization.data(withJSONObject: object)
}

private func object(_ data: Data) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
}

private func descriptor(_ tileId: String = tileA, manifest: Data = manifestOne, extra: [String: Any] = [:]) -> WebTileHTTPReply {
    var body: [String: Any] = [
        "tile_id": tileId,
        "manifest_cid": cid(manifest, WebTileCID.dagCBOR),
        "name": "Probe",
        "resources": [[
            "path": "/", "cid": cid(html, WebTileCID.raw), "size": html.count, "content_type": "text/html",
            "headers": ["content-security-policy": "img-src 'none'", "x-journal-other": "1"],
        ]],
    ]
    body.merge(extra) { $1 }
    return WebTileHTTPReply(status: 200, body: json(body))
}

private func opened(_ sessionId: String, tileId: String = tileA, manifest: Data = manifestOne) -> WebTileHTTPReply {
    WebTileHTTPReply(status: 200, body: json([
        "session_id": sessionId, "tile_id": tileId, "manifest_cid": cid(manifest, WebTileCID.dagCBOR),
        "ready": ["proto": "solstone.journal.tile", "v": 1, "kind": "ready"],
    ]))
}

private func journalError(_ status: Int, _ reason: String) -> WebTileHTTPReply {
    WebTileHTTPReply(status: status, body: json(["error": "made-up", "reason_code": reason, "detail": "made-up"]))
}

private var request: [String: Any] { ["proto": "solstone.journal.tile", "v": 1, "id": "r1", "op": "store.get", "key": "k"] }

/// Lets the best-effort `/close` tasks run.
@MainActor
private func settle() async {
    for _ in 0..<20 { await Task.yield() }
}

@MainActor
private final class FakeTransport: WebTileTransport {
    var descriptors: [WebTileHTTPReply] = [descriptor()]
    var packageCalls = 0
    var packageGate: (() -> Void)?
    var blobs: [String: Data] = [cid(html, WebTileCID.raw): html]
    var blobCalls = 0
    var opens: [WebTileHTTPReply] = [opened("ts_one")]
    var openCalls = 0
    var openGate: (() -> Void)?
    var dataReplies: [WebTileHTTPReply?] = []
    var dataSessions: [String] = []
    var closed: [String] = []
    var offline = false
    var packageHangs = false

    func package(tileId: String) async throws -> WebTileHTTPReply {
        packageCalls += 1
        if offline { throw URLError(.cannotConnectToHost) }
        if packageHangs { try await Task.sleep(for: .seconds(30)) }
        packageGate?()
        return descriptors.count > 1 ? descriptors.removeFirst() : descriptors[0]
    }

    func blob(cid: String) async throws -> Data {
        blobCalls += 1
        guard let bytes = blobs[cid] else { throw URLError(.fileDoesNotExist) }
        return bytes
    }

    func openSession(tileId: String) async throws -> WebTileHTTPReply {
        openCalls += 1
        let reply = opens.count > 1 ? opens.removeFirst() : opens[0]
        openGate?()
        return reply
    }

    func data(sessionId: String, body: Data) async throws -> WebTileHTTPReply {
        dataSessions.append(sessionId)
        guard !dataReplies.isEmpty, let reply = dataReplies.removeFirst() else { throw URLError(.networkConnectionLost) }
        return reply
    }

    func closeSession(sessionId: String) async {
        closed.append(sessionId)
    }
}

@MainActor
private final class FakeEnvironment: WebTileOpenEnvironment {
    let fake = FakeTransport()
    var state: WebTilesState = .on(lockRevision: "off")
    var admission: WebTileAdmission = .admitted
    var admits: [(entry: WebTileEntry, lockOn: Bool)] = []
    var presented: [WebTileSession] = []
    var notices: [WebTileNotice] = []
    var dismissed = 0
    var records: [WebTileRecordPath] = []
    var openChanges: [Bool] = []
    /// What a fresh status read finds, when it differs from what the tiles client held.
    var freshState: WebTilesState?
    var refreshes = 0

    func transport() -> (any WebTileTransport)? { fake }
    func refreshStatus() async {
        refreshes += 1
        if let freshState { state = freshState }
    }
    func pairingIdentity() -> String? { "pairing-made-up" }
    func tilesState(entry: WebTileEntry) async -> WebTilesState { state }
    func admit(entry: WebTileEntry, journalLockOn: Bool) async -> WebTileAdmission {
        admits.append((entry, journalLockOn))
        return admission
    }
    func origin(tileId: String, descriptor: Data) -> String? { nil }
    func present(_ session: WebTileSession) { presented.append(session) }
    func present(notice: WebTileNotice, tileId: String, title: String) { notices.append(notice) }
    func dismissTile() { dismissed += 1 }
    func openRecord(_ record: WebTileRecordPath) { records.append(record) }
    func tileOpenChanged(_ open: Bool) { openChanges.append(open) }
}

@MainActor
private func flow(_ environment: FakeEnvironment) -> WebTileOpenFlow {
    WebTileOpenFlow(environment: environment, cache: nil)
}

@Suite("Web Tile: links, CIDs, record paths, relay")
struct WebTileCoreTests {
    @Test func tileLinksAreExactlyTheJournalTileId() {
        #expect(WebTileLink.tileID(from: "solstone://tile/\(tileA)") == tileA)
        for bad in [
            "solstone://tile/tl_0123456789ABCDEF01234567",
            "solstone://tile/tl_0123456789abcdef0123456",
            "solstone://tile/\(tileA)?x=1",
            "solstone://tile/\(tileA)#x",
            "solstone://tile/\(tileA)/",
            "solstone://user@tile/\(tileA)",
            "solstone://tile:80/\(tileA)",
            "solstone://journal/\(tileA)",
            "https://tile/\(tileA)",
            "solstone://tile/",
        ] {
            #expect(WebTileLink.tileID(from: bad) == nil, "\(bad)")
        }
    }

    @Test func cidsDecodeOnlyVersionOneSha256OfTheAskedCodec() {
        let raw = TilePackage.cidV1(html, codec: WebTileCID.raw)
        let text = WebTileCID.encode(raw)
        #expect(text.hasPrefix("b"))
        #expect(WebTileCID.decode(text, codec: WebTileCID.raw) == raw)
        #expect(WebTileCID.decode(text, codec: WebTileCID.dagCBOR) == nil)
        #expect(WebTileCID.decode("B" + text.dropFirst(), codec: WebTileCID.raw) == nil)
        #expect(WebTileCID.decode(String(text.dropLast()), codec: WebTileCID.raw) == nil)
        #expect(WebTileCID.decode(text.replacingOccurrences(of: "a", with: "1"), codec: WebTileCID.raw) == nil)
        #expect(WebTileCID.blobCID(of: html) == raw)
    }

    @Test func recordPathsStayInsideTheJournalApp() throws {
        let record = try #require(WebTileRecordPath("/app/transcripts/2026/12/07?stream=made-up#t=12"))
        #expect(record.path == "/app/transcripts/2026/12/07")
        #expect(record.query == "stream=made-up")
        #expect(record.fragment == "t=12")
        for bad in [
            "/app//x", "/app/../settings", "/app/%2e%2e/x", "/app/%2E%2E/x", "/app/a%2Fb", "/app/a%2fb",
            "/app/a%5Cb", "/app/a\\b", "javascript:alert(1)", "https://example.com/app/x", "/apps/x",
            "/app/a b", "/app/a\u{0}b", "/app/a\nb", "/app/x#a#b", "/app/x?", "/app/x#", "/a",
            "/app/x?a=%0d%0a", "/app/x?a=%0D", "/app/x#%1b", "/app/x?a=%7F",
        ] {
            #expect(WebTileRecordPath(bad) == nil, "\(bad)")
        }
        #expect(WebTileRecordPath("/app/x?q=%20made-up") != nil)
    }

    @Test func theBarShowsOneCleanLineOfTheAuthorsName() {
        #expect(WebTileBarText.line("Made\u{202E}up\nProbe") == "Madeup Probe")
        #expect(WebTileBarText.line("  \u{2066}x\u{2069}  ") == "x")
        #expect(WebTileBarText.line("\u{1F468}\u{200D}\u{1F469}") == "\u{1F468}\u{200D}\u{1F469}")
        let long = WebTileBarText.line(String(repeating: "a", count: 300))
        #expect(long.count == WebTileBarText.maxCharacters)
        #expect(long.hasSuffix("\u{2026}"))
    }

    @Test func aReplyReachesTheTileWithoutItsSideAction() throws {
        let reply = WebTileHTTPReply(status: 200, body: json([
            "tile_reply": ["proto": "solstone.journal.tile", "v": 1, "id": "r1", "ok": true, "value": "x"],
            "host_action": ["kind": "open_record", "target_kind": "transcript", "dashboard_path": "/app/transcripts/1?stream=s"],
        ]))
        guard case .reply(let split) = try WebTileRelay.outcome(for: reply, request: request) else {
            Issue.record("expected a reply")
            return
        }
        #expect(split.tileReply["host_action"] == nil)
        #expect(split.tileReply["value"] as? String == "x")
        #expect(split.record?.path == "/app/transcripts/1")

        let unsafe = WebTileHTTPReply(status: 200, body: json([
            "tile_reply": ["id": "r1", "ok": true],
            "host_action": ["kind": "open_record", "dashboard_path": "/app/../settings"],
        ]))
        guard case .reply(let refused) = try WebTileRelay.outcome(for: unsafe, request: request) else {
            Issue.record("expected a reply")
            return
        }
        #expect(refused.record == nil)
    }

    @Test func journalErrorsReachTheTileTyped() throws {
        func code(_ reply: WebTileHTTPReply?) throws -> String? {
            guard case .reply(let split) = try WebTileRelay.outcome(for: reply, request: request) else { return nil }
            #expect(split.tileReply["id"] as? String == "r1")
            #expect(split.tileReply["ok"] as? Bool == false)
            return (split.tileReply["error"] as? [String: Any])?["code"] as? String
        }
        #expect(try code(journalError(503, "store_unavailable")) == "temporary_failure")
        #expect(try code(journalError(413, "payload_too_large")) == "invalid")
        #expect(try code(nil) == "temporary_failure")
        #expect(try code(WebTileHTTPReply(status: 200, body: json(["tile_reply": "not an object"]))) == "temporary_failure")
        guard case .sessionGone = try WebTileRelay.outcome(for: journalError(404, "session_not_found"), request: request) else {
            Issue.record("session_not_found must end the session")
            return
        }
        #expect(throws: (any Error).self) { try WebTileRelay.error(for: ["id": true], code: "invalid") }
    }

    @Test func failuresMapToOneResultAndOneLine() {
        #expect(WebTileFailure.from(status: 403, body: Data()) == .refused)
        #expect(WebTileFailure.from(status: 404, body: journalError(404, "tile_not_found").body) == .notAvailable)
        #expect(WebTileFailure.from(status: 429, body: journalError(429, "session_limit").body) == .busy)
        #expect(WebTileFailure.from(status: 409, body: journalError(409, "invalid_state").body) == .broken)
        #expect(WebTileFailure.from(transport: WebTileTimeout()) == .timedOut)
        #expect(WebTileFailure.from(transport: URLError(.timedOut)) == .timedOut)
        #expect(WebTileFailure.timedOut.result == .unavailable(reason: "busy"))
        #expect(WebTileFailure.timedOut.notice == .cantOpen)
        #expect(WebTileFailure.busy.notice == .busy)
        #expect(WebTileFailure.from(transport: URLError(.cannotConnectToHost)) == .offline)
        #expect(WebTileFailure.refused.result == .unavailable(reason: "not_available"))
        #expect(WebTileFailure.busy.result == .unavailable(reason: "busy"))
        #expect(WebTileFailure.offline.result == .unavailable(reason: "journal_offline"))
        #expect(WebTileFailure.notAvailable.notice == .closed)
        #expect(WebTileFailure.sessionGone.notice == .closed)
        #expect(WebTileFailure.broken.notice == .cantOpen)
        #expect(WebTileFailure.refused.notice == .cantOpen)
        #expect(WebTileFailure.offline.notice == .offline)
    }

    @Test func descriptorsCarryOnlyTheirOwnCSPAndStayInBounds() throws {
        let decoded = try JSONDecoder().decode(WebTileDescriptor.self, from: descriptor().body)
        let entries = try decoded.entries()
        #expect(entries.count == 1)
        #expect(entries[0].contentSecurityPolicy == "img-src 'none'")
        let many = (0...256).map { ["path": "/\($0)", "cid": cid(html, WebTileCID.raw), "size": 1, "content_type": "text/plain"] }
        let tooMany = try JSONDecoder().decode(WebTileDescriptor.self, from: descriptor(extra: ["resources": many]).body)
        #expect(throws: WebTileFailure.broken) { try tooMany.entries() }
        let big = [["path": "/", "cid": cid(html, WebTileCID.raw), "size": 8 * 1024 * 1024 + 1, "content_type": "text/html"]]
        let tooBig = try JSONDecoder().decode(WebTileDescriptor.self, from: descriptor(extra: ["resources": big]).body)
        #expect(throws: WebTileFailure.broken) { try tooBig.entries() }
    }

    @Test func aCorruptCachedBlobIsAMissAndIsReplaced() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("web-tiles-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = WebTileBlobCache(directory: directory)
        let id = TilePackage.cidV1(html, codec: WebTileCID.raw)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("tampered".utf8).write(to: directory.appendingPathComponent(WebTileCID.encode(id)))
        #expect(cache.read(id) == nil)
        cache.write(Data("not the blob".utf8), cid: id)
        #expect(cache.read(id) == nil)
        cache.write(html, cid: id)
        #expect(cache.read(id) == html)
        cache.trim(maxBytes: 0)
        #expect(cache.read(id) == nil)
        cache.write(html, cid: id)
        cache.wipe()
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }
}

@Suite("Web Tile: the open flow")
@MainActor
struct WebTileOpenFlowTests {
    @Test func aTileOpensBehindTheJournalLockState() async {
        let environment = FakeEnvironment()
        let flow = flow(environment)
        #expect(await flow.open(tileId: tileA, title: "Probe", entry: .card) == .opened)
        #expect(environment.presented.count == 1)
        #expect(environment.openChanges == [true])
        #expect(environment.admits.map(\.lockOn) == [false])

        environment.state = .on(lockRevision: nil)
        _ = await flow.open(tileId: tileA, title: "Probe", entry: .card)
        #expect(environment.admits.last?.lockOn == true, "a null or absent lock revision reads as locked")
    }

    @Test func offAndInvalidIdsOpenNothingAndSayNothing() async {
        let environment = FakeEnvironment()
        environment.state = .off
        let flow = flow(environment)
        #expect(await flow.open(tileId: tileA, title: "", entry: .link) == .unsupported(reason: "not_available"))
        #expect(await flow.open(tileId: "tl_nothex", title: "", entry: .dashboard) == .unavailable(reason: "not_available"))
        #expect(environment.fake.packageCalls == 0)
        #expect(environment.notices.isEmpty)
    }

    @Test func everyCardAndLinkOutcomeShowsALine() async {
        let environment = FakeEnvironment()
        let flow = flow(environment)
        environment.state = .offline
        #expect(await flow.open(tileId: tileA, title: "", entry: .link) == .unavailable(reason: "journal_offline"))
        environment.state = .refused
        #expect(await flow.open(tileId: tileA, title: "", entry: .card) == .unavailable(reason: "not_available"))
        environment.state = .on(lockRevision: "off")
        environment.fake.descriptors = [journalError(404, "tile_not_found")]
        #expect(await flow.open(tileId: tileA, title: "", entry: .card) == .unavailable(reason: "not_available"))
        environment.fake.descriptors = [descriptor()]
        environment.fake.opens = [journalError(429, "session_limit")]
        #expect(await flow.open(tileId: tileA, title: "", entry: .card) == .unavailable(reason: "busy"))
        environment.fake.descriptors = [WebTileHTTPReply(status: 403, body: Data())]
        #expect(await flow.open(tileId: tileA, title: "", entry: .card) == .unavailable(reason: "not_available"))
        #expect(environment.notices == [.offline, .cantOpen, .closed, .busy, .cantOpen])

        // The dashboard shows its own outcome.
        _ = await flow.open(tileId: tileA, title: "", entry: .dashboard)
        #expect(environment.notices.count == 5)
    }

    @Test func aRefusedUnlockFetchesNothing() async {
        let environment = FakeEnvironment()
        environment.admission = .refused
        #expect(await flow(environment).open(tileId: tileA, title: "", entry: .card) == .unavailable(reason: "not_available"))
        environment.admission = .handedToJournal
        #expect(await flow(environment).open(tileId: tileA, title: "", entry: .link) == .unavailable(reason: "not_available"))
        #expect(environment.fake.packageCalls == 0)
        #expect(environment.fake.openCalls == 0)
    }

    @Test func aTileUpdatedWhileOpeningIsReadAgainOnce() async {
        let environment = FakeEnvironment()
        environment.fake.opens = [opened("ts_one", manifest: manifestTwo), opened("ts_two")]
        let flow = flow(environment)
        #expect(await flow.open(tileId: tileA, title: "", entry: .card) == .opened)
        #expect(environment.fake.packageCalls == 2)
        await settle()
        #expect(environment.fake.closed == ["ts_one"])

        let again = FakeEnvironment()
        again.fake.opens = [opened("ts_one", manifest: manifestTwo), opened("ts_two", manifest: manifestTwo)]
        #expect(await WebTileOpenFlow(environment: again, cache: nil).open(tileId: tileA, title: "", entry: .card) == .unavailable(reason: "not_available"))
        await settle()
        #expect(Set(again.fake.closed) == ["ts_one", "ts_two"])
        #expect(again.presented.isEmpty)
        #expect(again.notices == [.cantOpen])
    }

    @Test func aLockDuringAnOpenShowsNothingAndClosesWhatItOpened() async {
        let environment = FakeEnvironment()
        let flow = flow(environment)
        environment.fake.packageGate = { flow.lockFired() }
        _ = await flow.open(tileId: tileA, title: "", entry: .card)
        #expect(environment.presented.isEmpty)
        #expect(environment.fake.openCalls == 0)

        environment.fake.packageGate = nil
        environment.fake.openGate = { flow.lockFired() }
        _ = await flow.open(tileId: tileA, title: "", entry: .card)
        await settle()
        #expect(environment.presented.isEmpty)
        #expect(environment.fake.closed == ["ts_one"])
        #expect(environment.notices.isEmpty)

        // Positive control: the same open without the lock shows the tile.
        environment.fake.openGate = nil
        #expect(await flow.open(tileId: tileA, title: "", entry: .card) == .opened)
    }

    @Test func withEitherLockOnAnIdleTileTimesOutAsTheDashboardWould() {
        var clock = Date(timeIntervalSince1970: 1_000_000)
        let watch = WebTileIdleWatch(now: { clock })
        // No policy seen yet, or a zero timeout: 60 seconds, as `timeout_seconds || 60`.
        clock += 59
        #expect(!watch.expired(lockRevision: "rev-1", deviceLockOn: false, policySeconds: nil))
        clock += 1
        #expect(watch.expired(lockRevision: "rev-1", deviceLockOn: false, policySeconds: nil))
        #expect(watch.expired(lockRevision: "rev-1", deviceLockOn: false, policySeconds: 0))
        #expect(watch.expired(lockRevision: nil, deviceLockOn: false, policySeconds: nil), "a locked journal with no revision counts as on")
        // The device's own unlock alone arms it too.
        #expect(watch.expired(lockRevision: "off", deviceLockOn: true, policySeconds: nil))
        // Input in the tile starts the timeout again.
        watch.input()
        clock += 299
        #expect(!watch.expired(lockRevision: "rev-1", deviceLockOn: true, policySeconds: 300))
        clock += 1
        #expect(watch.expired(lockRevision: "rev-1", deviceLockOn: true, policySeconds: 300))
        // Positive control: with neither lock on, idle never closes the tile.
        clock += 10_000
        #expect(!watch.expired(lockRevision: "off", deviceLockOn: false, policySeconds: 60))
    }

    @Test func aLockCancelsTheRequestsOfAnOpenInProgress() async {
        let environment = FakeEnvironment()
        let flow = flow(environment)
        environment.fake.packageHangs = true
        let started = ContinuousClock.now
        let opening = Task { await flow.open(tileId: tileA, title: "", entry: .card) }
        await settle()
        #expect(environment.fake.packageCalls == 1)
        flow.lockFired()
        #expect(await opening.value == .unavailable(reason: "busy"))
        #expect(ContinuousClock.now - started < .seconds(10), "the hung read was cancelled, not waited out")
        #expect(environment.presented.isEmpty)
        #expect(environment.notices.isEmpty)
    }

    @Test func aLinkReadsTheStatusAgainBeforeTrustingIt() async {
        let environment = FakeEnvironment()
        let flow = flow(environment)
        environment.freshState = .off
        #expect(await flow.open(tileId: tileA, title: "", entry: .link) == .unsupported(reason: "not_available"))
        #expect(environment.refreshes == 1)
        #expect(environment.fake.packageCalls == 0)

        // A card trusts the tiles client's last answer.
        let cards = FakeEnvironment()
        cards.freshState = .off
        #expect(await WebTileOpenFlow(environment: cards, cache: nil).open(tileId: tileA, title: "", entry: .card) == .opened)
        #expect(cards.refreshes == 0)
    }

    @Test func oneTileAtATime() async throws {
        let environment = FakeEnvironment()
        environment.fake.opens = [opened("ts_one"), opened("ts_two", tileId: tileB)]
        environment.fake.descriptors = [descriptor(), descriptor(tileB)]
        let flow = flow(environment)
        _ = await flow.open(tileId: tileA, title: "", entry: .card)
        let first = try #require(environment.presented.first)
        _ = await flow.open(tileId: tileB, title: "", entry: .card)
        await settle()
        #expect(first.closeReason == .owner)
        #expect(environment.fake.closed == ["ts_one"])
        #expect(flow.current?.tileId == tileB)
    }
}

@Suite("Web Tile: an open session")
@MainActor
struct WebTileSessionTests {
    private func open(_ environment: FakeEnvironment, revision: String? = "rev-1") async throws -> (WebTileOpenFlow, WebTileSession) {
        environment.state = .on(lockRevision: revision)
        let flow = WebTileOpenFlow(environment: environment, cache: nil)
        #expect(await flow.open(tileId: tileA, title: "", entry: .card) == .opened)
        return (flow, try #require(environment.presented.last))
    }

    @Test func aRecordTheTileAsksForOpensNatively() async throws {
        let environment = FakeEnvironment()
        let (flow, session) = try await open(environment)
        defer { withExtendedLifetime(flow) {} }
        environment.fake.dataReplies = [WebTileHTTPReply(status: 200, body: json([
            "tile_reply": ["id": "r1", "ok": true],
            "host_action": ["kind": "open_record", "target_kind": "transcript", "dashboard_path": "/app/transcripts/1#t=3"],
        ]))]
        let reply = try await session.relay(request)
        #expect(reply["host_action"] == nil)
        #expect(environment.records.map(\.path) == ["/app/transcripts/1"])

        // A reply too large for the host to deliver opens nothing.
        environment.fake.dataReplies = [WebTileHTTPReply(status: 200, body: json([
            "tile_reply": ["id": "r1", "ok": true, "value": String(repeating: "x", count: SolstoneTileHost.maxMessageBytes)],
            "host_action": ["kind": "open_record", "target_kind": "transcript", "dashboard_path": "/app/transcripts/2"],
        ]))]
        _ = try await session.relay(request)
        #expect(environment.records.map(\.path) == ["/app/transcripts/1"])
    }

    @Test func aRenewalReadsTheStatusFreshSoALockChangeClosesTheTile() async throws {
        let environment = FakeEnvironment()
        let (flow, session) = try await open(environment)
        defer { withExtendedLifetime(flow) {} }
        // The tiles client still holds rev-1; the journal has moved to rev-2.
        environment.freshState = .on(lockRevision: "rev-2")
        environment.fake.dataReplies = [journalError(404, "session_not_found")]
        await #expect(throws: TileHostError.sessionNotFound) { _ = try await session.relay(request) }
        #expect(environment.refreshes == 1)
        #expect(session.closeReason == .lock)
        #expect(environment.fake.openCalls == 1)
    }

    @Test func aStoreOutageAnswersTheTileAndKeepsItOpen() async throws {
        let environment = FakeEnvironment()
        let (flow, session) = try await open(environment)
        defer { withExtendedLifetime(flow) {} }
        environment.fake.dataReplies = [journalError(503, "store_unavailable")]
        let reply = try await session.relay(request)
        #expect(reply["ok"] as? Bool == false)
        #expect(session.isOpen)
    }

    @Test func anExpiredSessionIsRenewedAndTheReadRetriedOnce() async throws {
        let environment = FakeEnvironment()
        let (flow, session) = try await open(environment)
        environment.fake.opens = [opened("ts_two")]
        environment.fake.dataReplies = [journalError(404, "session_not_found"), WebTileHTTPReply(status: 200, body: json(["tile_reply": ["id": "r1", "ok": true]]))]
        let reply = try await session.relay(request)
        #expect(reply["ok"] as? Bool == true)
        #expect(environment.fake.dataSessions == ["ts_one", "ts_two"])
        #expect(session.sessionId == "ts_two")
        #expect(session.isOpen)
        #expect(flow.current === session)
    }

    @Test func aSecondDropClosesTheTileWithItsLine() async throws {
        let environment = FakeEnvironment()
        let (flow, session) = try await open(environment)
        environment.fake.opens = [opened("ts_two")]
        environment.fake.dataReplies = [journalError(404, "session_not_found"), journalError(404, "session_not_found")]
        await #expect(throws: TileHostError.sessionNotFound) { _ = try await session.relay(request) }
        #expect(session.closeReason == .failed(.sessionGone))
        #expect(environment.notices == [.closed])
        #expect(environment.openChanges == [true, false])
        #expect(flow.current == nil)
    }

    @Test func aDroppedSessionUnderANewLockClosesSilently() async throws {
        for (revision, next) in [("rev-1", WebTilesState.on(lockRevision: "rev-2")), (nil, .on(lockRevision: nil)), ("rev-1", .off)] {
            let environment = FakeEnvironment()
            let (flow, session) = try await open(environment, revision: revision)
            defer { withExtendedLifetime(flow) {} }
            environment.state = next
            environment.fake.dataReplies = [journalError(404, "session_not_found")]
            await #expect(throws: TileHostError.sessionNotFound) { _ = try await session.relay(request) }
            #expect(session.closeReason == .lock)
            #expect(environment.dismissed == 1)
            #expect(environment.notices.isEmpty)
            #expect(environment.fake.openCalls == 1)
        }
    }

    @Test func aDroppedSessionForAnUpdatedOrRemovedTileSaysSo() async throws {
        for next in [descriptor(manifest: manifestTwo), journalError(404, "tile_not_found")] {
            let environment = FakeEnvironment()
            let (flow, session) = try await open(environment)
            defer { withExtendedLifetime(flow) {} }
            environment.fake.descriptors = [next]
            environment.fake.dataReplies = [journalError(404, "session_not_found")]
            await #expect(throws: TileHostError.sessionNotFound) { _ = try await session.relay(request) }
            #expect(session.closeReason == .changed)
            #expect(environment.notices == [.closed])
        }
    }

    @Test func aLockEndsReadsAndCloses() async throws {
        let environment = FakeEnvironment()
        let (flow, session) = try await open(environment)
        environment.fake.dataReplies = [WebTileHTTPReply(status: 200, body: json(["tile_reply": ["id": "r1", "ok": true]]))]
        _ = try await session.relay(request)
        flow.lockFired()
        await settle()
        #expect(session.closeReason == .lock)
        #expect(environment.dismissed == 1)
        #expect(environment.fake.closed == ["ts_one"])
        await #expect(throws: TileHostError.unauthorized) { _ = try await session.relay(request) }
        #expect(environment.fake.dataSessions.count == 1)
    }

    @Test func aLockRevisionChangeOrTilesOffCloses() async throws {
        let environment = FakeEnvironment()
        let (flow, session) = try await open(environment)
        flow.lockRevisionChanged(to: "rev-1")
        #expect(session.isOpen)
        flow.lockRevisionChanged(to: nil)
        #expect(session.closeReason == .lock)

        let other = FakeEnvironment()
        let (otherFlow, otherSession) = try await open(other)
        otherFlow.tilesOff()
        #expect(otherSession.closeReason == .lock)
    }
}
