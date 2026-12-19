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

/// A one-shot rendezvous. Fake late replies intentionally survive cancellation, but
/// a missing event must fail the test and release the held task, never hang the suite.
@MainActor
private final class TestSignal {
    private var waiter: CheckedContinuation<Void, Never>?
    private var finished = false

    func finish() {
        finished = true
        let waiting = waiter
        waiter = nil
        waiting?.resume()
    }

    func wait(at location: SourceLocation = #_sourceLocation) async {
        guard !finished else { return }
        guard waiter == nil else { Issue.record("duplicate waiter", sourceLocation: location); return }
        let deadline = Task { @MainActor in
            try await Task.sleep(for: .seconds(5))
            guard !finished else { return }
            Issue.record("timed out waiting for tile event", sourceLocation: location)
            finish()
        }
        defer { deadline.cancel() }
        await withCheckedContinuation { waiter = $0 }
    }
}

@MainActor
private final class FakeTransport: WebTileTransport {
    var status: () -> WebTilesState = { .offline }
    var suspendStatus: (@MainActor () async -> Void)?
    var didClose: ((String) -> Void)?
    let packageStarted = TestSignal()

    func waitForCloses(_ count: Int, at location: SourceLocation = #_sourceLocation) async {
        guard closed.count < count else { return }
        let done = TestSignal()
        didClose = { [weak self] _ in
            if self?.closed.count == count { done.finish() }
        }
        defer { didClose = nil }
        await done.wait(at: location)
    }

    var didRead: (() -> Void)?
    func freshState() async -> WebTilesState {
        let result = status()
        await suspendStatus?()
        return result
    }
    var suspendPackage: (@MainActor () async -> Void)?
    var suspendBlob: (@MainActor () async -> Void)?
    var suspendData: (@MainActor () async -> Void)?
    var suspendedOpen: (@MainActor (WebTileHTTPReply) async -> WebTileHTTPReply)?
    var descriptors: [WebTileHTTPReply] = [descriptor()]
    var packageCalls = 0
    var lastPackageCancelled = false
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
        packageStarted.finish()
        let isOffline = offline
        let shouldHang = packageHangs
        let reply = descriptors.count > 1 ? descriptors.removeFirst() : descriptors[0]
        await suspendPackage?()
        lastPackageCancelled = Task.isCancelled
        if isOffline { throw URLError(.cannotConnectToHost) }
        if shouldHang { try await Task.sleep(for: .seconds(30)) }
        packageGate?()
        return reply
    }

    func blob(cid: String) async throws -> Data {
        blobCalls += 1
        await suspendBlob?()
        guard let bytes = blobs[cid] else { throw URLError(.fileDoesNotExist) }
        return bytes
    }

    func openSession(tileId: String) async throws -> WebTileHTTPReply {
        openCalls += 1
        let reply = opens.count > 1 ? opens.removeFirst() : opens[0]
        openGate?()
        if let suspendedOpen { return await suspendedOpen(reply) }
        return reply
    }

    func data(sessionId: String, body: Data) async throws -> WebTileHTTPReply {
        dataSessions.append(sessionId)
        didRead?()
        await suspendData?()
        guard !dataReplies.isEmpty, let reply = dataReplies.removeFirst() else { throw URLError(.networkConnectionLost) }
        return reply
    }

    func closeSession(sessionId: String) async {
        #expect(!Task.isCancelled)
        closed.append(sessionId)
        didClose?(sessionId)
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
    var refreshGate: (@MainActor () async -> Void)?

    var owner: String? = "pairing-made-up"
    var admitGate: (() -> Void)?
    var suspendAdmission: (@MainActor () async -> Void)?
    init() {
        fake.status = { [weak self] in self?.freshState ?? self?.state ?? .offline }
    }
    func transport() -> (any WebTileTransport)? { fake }
    func refreshStatus() async {
        refreshes += 1
        await refreshGate?()
        if let freshState { state = freshState }
    }
    func pairingIdentity() -> String? { owner }
    func tilesState(entry: WebTileEntry) async -> WebTilesState { state }
    func admit(entry: WebTileEntry, journalLockOn: Bool) async -> WebTileAdmission {
        admitGate?()
        await suspendAdmission?()
        admits.append((entry, journalLockOn))
        return admission
    }
    var originGate: (() -> Void)?
    func origin(tileId: String, descriptor: Data) -> String? {
        originGate?()
        return nil
    }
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

/// Hold the first package read after the device challenge, before any window or
/// cover can forward lifecycle events. Even a late successful session must retire.
@MainActor
func exerciseDelayedTile(_ admission: WebTileAdmission, shouldOpen: Bool, duringLoad: () -> Void) async {
    let environment = FakeEnvironment()
    environment.admission = admission
    let flow = flow(environment)
    let started = TestSignal()
    let resume = TestSignal()
    let closed = TestSignal()
    defer { resume.finish() }
    environment.fake.suspendBlob = { started.finish(); await resume.wait() }
    environment.fake.didClose = { _ in closed.finish() }
    let opening = Task { await flow.open(tileId: tileA, title: "Probe", entry: .card) }
    await started.wait()
    #expect(environment.presented.isEmpty)
    duringLoad()
    resume.finish()
    let result = await opening.value
    #expect((result == .opened) == shouldOpen)
    #expect(environment.presented.count == (shouldOpen ? 1 : 0))
    #expect(environment.notices.isEmpty)
    if !shouldOpen {
        await closed.wait()
        #expect(environment.fake.closed == ["ts_one"])
    }
}

/// Run the app's status poll while an older successful final read is held.
/// The stores use different test frameworks, so return observations to each.
enum TileStatusWindow: CaseIterable {
    case opening, link, dashboard, replacement, refresh, renewal, active
    var renewing: Bool { self == .renewal || self == .refresh }
    var openingTile: Bool { !renewing && self != .active }
    var hasPriorTile: Bool { self == .replacement || !openingTile }
    var mintsLateID: Bool { self != .active && self != .refresh && self != .replacement }
    var entry: WebTileEntry { self == .dashboard ? .dashboard : self == .link ? .link : .card }
}

@MainActor
func exerciseStatusPoll(_ window: TileStatusWindow, poll: (WebTileOpenFlow) async -> Void) async
    -> (visible: Bool, presentations: Int, reads: Int, releases: Int, result: WebTileOpenResult?, notices: [WebTileNotice]) {
    let environment = FakeEnvironment()
    let flow = flow(environment)
    let fake = environment.fake
    var result: WebTileOpenResult?
    if window.hasPriorTile {
        _ = await flow.open(tileId: tileA, title: "", entry: .card)
    }
    if window == .active {
        await poll(flow)
    } else {
        let started = TestSignal()
        let resume = TestSignal()
        defer { resume.finish() }
        fake.dataReplies = [journalError(404, "session_not_found")]
        fake.opens = [opened("ts_late")]
        let hold: @MainActor () async -> Void = { started.finish(); await resume.wait() }
        if window == .replacement { environment.suspendAdmission = hold }
        else if window == .refresh { environment.refreshGate = hold }
        else { fake.suspendStatus = hold }
        let pending = Task { @MainActor () -> WebTileOpenResult? in
            if window.renewing {
                _ = try? await flow.current?.relay(request)
                return nil
            }
            return await flow.open(tileId: tileA, title: "", entry: window.entry)
        }
        await started.wait()
        if window == .replacement { #expect(flow.current?.sessionId == "ts_one") }
        await poll(flow)
        resume.finish()
        result = await pending.value
        await fake.waitForCloses(window == .renewal ? 2 : 1)
        if window == .replacement { #expect(fake.closed == ["ts_one"]) }
    }
    return (flow.current != nil, environment.presented.count, fake.dataSessions.count,
            fake.closed.filter { $0 == "ts_late" }.count, result, environment.notices)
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
    @Test func anInterruptedPackageDoesNotPopulateTheCache() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = WebTileBlobCache(directory: directory)
        let transport = FakeTransport()
        let second = Data("made up".utf8)
        transport.descriptors = [descriptor(extra: ["resources": [
            ["path": "/", "cid": cid(html, WebTileCID.raw), "size": html.count, "content_type": "text/html"],
            ["path": "/two", "cid": cid(second, WebTileCID.raw), "size": second.count, "content_type": "text/plain"],
        ]])]
        await #expect(throws: WebTileFailure.self) {
            _ = try await WebTilePackageLoader.load(tileId: tileA, transport: transport, cache: cache)
        }
        #expect(transport.blobCalls == 2)
        #expect(cache.read(WebTileCID.blobCID(of: html)) == nil)
        transport.blobs[cid(second, WebTileCID.raw)] = second
        _ = try await WebTilePackageLoader.load(tileId: tileA, transport: transport, cache: cache)
        #expect(cache.read(WebTileCID.blobCID(of: html)) == html)
    }

    @Test func aForgottenLoadCannotRepopulateOrEvictANewPairing() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let a = WebTileBlobCache(directory: directory)
        let b = WebTileBlobCache(directory: directory)
        let old = FakeTransport(), new = FakeTransport()
        let other = Data("<title>new</title>".utf8)
        new.descriptors = [descriptor(tileB, extra: ["resources": [
            ["path": "/", "cid": cid(other, WebTileCID.raw), "size": other.count, "content_type": "text/html"],
        ]])]
        new.blobs = [cid(other, WebTileCID.raw): other]
        let started = TestSignal()
        let resume = TestSignal()
        defer { resume.finish() }
        old.suspendBlob = { started.finish(); await resume.wait() }
        let late = Task { try await WebTilePackageLoader.load(tileId: tileA, transport: old, cache: a) }
        await started.wait()
        b.forgetJournal()
        _ = try await WebTilePackageLoader.load(tileId: tileB, transport: new, cache: b)
        resume.finish()
        _ = try await late.value
        #expect(a.read(WebTileCID.blobCID(of: html)) == nil)
        #expect(b.read(WebTileCID.blobCID(of: other)) == other)
        _ = try await WebTilePackageLoader.load(tileId: tileB, transport: new, cache: b)
        #expect(new.blobCalls == 1)
    }

    @Test func cancellationAtLastBlobCannotSkipEviction() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = WebTileBlobCache(directory: directory, budget: html.count)
        let id = WebTileCID.blobCID(of: manifestOne)
        cache.write(manifestOne, cid: id)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: directory.appendingPathComponent(WebTileCID.encode(id)).path)
        let transport = FakeTransport()
        transport.suspendBlob = { withUnsafeCurrentTask { $0?.cancel() } }
        _ = try await Task { try await WebTilePackageLoader.load(tileId: tileA, transport: transport, cache: cache) }.value
        #expect(cache.read(id) == nil)
        #expect(cache.read(WebTileCID.blobCID(of: html)) == html)
        _ = try await WebTilePackageLoader.load(tileId: tileA, transport: transport, cache: cache)
        #expect(transport.blobCalls == 1)
    }

    @Test func aTileOpensBehindTheJournalLockState() async {
        let environment = FakeEnvironment()
        let flow = flow(environment)
        #expect(await flow.open(tileId: tileA, title: "Probe", entry: .card) == .opened)
        #expect(environment.presented.count == 1)
        #expect(environment.openChanges == [true])
        #expect(environment.admits.map(\.lockOn) == [false])

        environment.state = .on(lockRevision: nil)
        _ = await flow.open(tileId: tileA, title: "Probe", entry: .card)
        #expect(environment.admits.count == 1)
        #expect(flow.current == nil)
        #expect(environment.fake.openCalls == 1)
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
        await environment.fake.waitForCloses(1)
        #expect(environment.fake.closed == ["ts_one"])

        let again = FakeEnvironment()
        again.fake.opens = [opened("ts_one", manifest: manifestTwo), opened("ts_two", manifest: manifestTwo)]
        #expect(await WebTileOpenFlow(environment: again, cache: nil).open(tileId: tileA, title: "", entry: .card) == .unavailable(reason: "not_available"))
        await again.fake.waitForCloses(2)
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
        await environment.fake.waitForCloses(1)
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
        await environment.fake.packageStarted.wait()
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

        // A card still checks the final status independently before presenting.
        let cards = FakeEnvironment()
        cards.freshState = .off
        #expect(await WebTileOpenFlow(environment: cards, cache: nil).open(tileId: tileA, title: "", entry: .card) == .unavailable(reason: "not_available"))
        #expect(cards.refreshes == 0)
    }

    @Test func admissionBelongsToOnePairingAndOneOpening() async {
        for revoke in [false, true] {
            let environment = FakeEnvironment()
            let flow = flow(environment)
            var committed = false
            environment.admission = .confirm { committed = true; return true }
            environment.admitGate = { [weak environment] in
                if revoke { flow.lockFired() } else { environment?.owner = "other" }
            }
            _ = await flow.open(tileId: tileA, title: "", entry: .card)
            #expect(!committed)
            #expect(environment.fake.packageCalls == 0)
            #expect(environment.presented.isEmpty)
        }
    }

    @Test func aLateSessionCannotReplaceTheNextOpeningOfTheSameTile() async {
        let environment = FakeEnvironment()
        let flow = flow(environment)
        environment.fake.opens = [opened("ts_one"), opened("ts_two")]
        let resume = TestSignal()
        defer { resume.finish() }
        let started = TestSignal()
        environment.fake.suspendedOpen = { reply in
            started.finish()
            await resume.wait()
            return reply
        }
        let first = Task { await flow.open(tileId: tileA, title: "", entry: .dashboard) }
        await started.wait()
        environment.fake.suspendedOpen = nil
        flow.close(.owner)
        #expect(await flow.open(tileId: tileA, title: "", entry: .card) == .opened)
        resume.finish()
        _ = await first.value
        await environment.fake.waitForCloses(1)
        #expect(environment.fake.closed == ["ts_one"])
        #expect(environment.presented.count == 1)
        #expect(flow.current?.sessionId == "ts_two")
        #expect(environment.dismissed == 0)
    }

    @Test func aLateChangeWhileLoadingNeverShowsTheRetiredTile() async {
        for entry in [WebTileEntry.card, .link, .dashboard] {
            for early in [true, false] {
                for event in 0...5 {
                    let environment = FakeEnvironment()
                    let flow = flow(environment)
                    var committed = false
                    environment.admission = .confirm { committed = true; return true }
                    let gate = {
                        switch event {
                        case 0: flow.lockRevisionChanged(to: "new")
                        case 1: flow.lockRevisionChanged(to: nil)
                        case 2: flow.close(.owner)
                        case 3: flow.tilesOff()
                        case 4: flow.lockFired()
                        default: flow.lockRevisionChanged(to: "off")
                        }
                    }
                    if early { environment.fake.packageGate = gate } else { environment.fake.openGate = gate }
                    _ = await flow.open(tileId: tileA, title: "", entry: entry)
                    if !early && event != 5 { await environment.fake.waitForCloses(1) }
                    #expect(committed == (event == 5))
                    #expect(environment.presented.count == (event == 5 ? 1 : 0))
                    #expect(environment.fake.closed == (early || event == 5 ? [] : ["ts_one"]))
                    #expect(environment.notices.isEmpty)
                    #expect(environment.records.isEmpty)
                    #expect(environment.fake.dataSessions.isEmpty)
                }
            }
        }
    }

    @Test func cancellationDuringHostSetupCannotCommitAColdUnlock() async {
        for cancel in [true, false] {
            let environment = FakeEnvironment()
            let flow = flow(environment)
            let closed = TestSignal()
            var challenges = 0
            var admitted = false
            environment.admitGate = { [weak environment] in
                guard !admitted else { environment?.admission = .admitted; return }
                challenges += 1
                environment?.admission = .confirm { admitted = true; return true }
            }
            environment.fake.opens = [opened("ts_one"), opened("ts_two")]
            environment.fake.didClose = { if $0 == "ts_one" { closed.finish() } }
            environment.originGate = {
                if cancel { withUnsafeCurrentTask { $0?.cancel() } }
                else { flow.close(.owner) }
            }
            _ = await flow.open(tileId: tileA, title: "", entry: .card)
            await closed.wait()
            #expect(!admitted)
            #expect(flow.current == nil)
            #expect(environment.presented.isEmpty)
            #expect(environment.notices.isEmpty)
            environment.originGate = nil
            #expect(await flow.open(tileId: tileA, title: "", entry: .card) == .opened)
            #expect(challenges == 2)
            #expect(admitted)
            #expect(flow.current?.sessionId == "ts_two")
            #expect(environment.fake.closed == ["ts_one"])
        }
    }

    @Test func statusPredatingTheNewSessionIsInsufficient() async {
        for latest in [WebTilesState.on(lockRevision: "v2"), .on(lockRevision: nil), .off, .offline] {
            let environment = FakeEnvironment()
            let flow = flow(environment)
            var committed = false
            environment.admission = .confirm { committed = true; return true }
            environment.fake.status = { [weak environment] in
                #expect(environment?.fake.openCalls == 1)
                return latest
            }
            _ = await flow.open(tileId: tileA, title: "", entry: .dashboard)
            await environment.fake.waitForCloses(1)
            #expect(!committed)
            #expect(environment.presented.isEmpty)
            #expect(environment.fake.closed == ["ts_one"])
        }
    }

    @Test func aQueuedReloadBelongsToItsOriginalPresentation() async {
        for replace in [true, false] {
            let environment = FakeEnvironment()
            let flow = flow(environment)
            environment.fake.opens = [opened("ts_one"), opened("ts_two")]
            _ = await flow.open(tileId: tileA, title: "", entry: .card)
            let queued = flow.queueReload(tileId: tileA, title: "")
            if replace {
                _ = await flow.open(tileId: tileA, title: "", entry: .card)
            } else {
                flow.close(.owner)
            }
            await queued.value
            #expect(environment.fake.openCalls == (replace ? 2 : 1))
            #expect(flow.current?.sessionId == (replace ? "ts_two" : nil))
        }
    }

    @Test func aReplacementOwnsRetirementUntilDismissalOrPresentation() async {
        for successor in 0...4 {
            let environment = FakeEnvironment()
            let flow = flow(environment)
            let fake = environment.fake
            fake.opens = [opened("ts_one"), opened("ts_two"), opened("ts_three")]
            _ = await flow.open(tileId: tileA, title: "", entry: .card)
            let started = TestSignal()
            let released = TestSignal()
            let resume = TestSignal()
            defer { resume.finish() }
            fake.suspendStatus = { started.finish(); await resume.wait() }
            fake.didClose = { if $0 == "ts_two" { released.finish() } }
            let reload = flow.queueReload(tileId: tileA, title: "")
            await started.wait()
            #expect(flow.current == nil)
            fake.suspendStatus = nil
            switch successor {
            case 0: environment.admission = .refused
            case 1: environment.state = .off
            case 2: environment.admitGate = { withUnsafeCurrentTask { $0?.cancel() } }
            case 3: environment.admitGate = { flow.lockFired() }
            default: break
            }
            _ = await flow.open(tileId: tileA, title: "", entry: .card)
            resume.finish()
            await reload.value
            await released.wait()
            #expect(environment.dismissed == (successor == 4 ? 0 : 1))
            #expect(flow.current?.sessionId == (successor == 4 ? "ts_three" : nil))
            #expect(environment.notices.isEmpty)
            #expect(fake.closed.filter { $0 == "ts_two" }.count == 1)
        }
    }

    @Test func replacementAdmissionReportsOfflineOnlyWhileItOwnsTheView() async {
        let failed = await exerciseStatusPoll(.replacement) { $0.statusUnavailable() }
        #expect(failed.result == .unavailable(reason: "journal_offline"))
        #expect(failed.notices == [.offline])
        #expect(!failed.visible)
        let successful = await exerciseStatusPoll(.replacement) { _ in }
        #expect(successful.result == .opened)
        #expect(successful.presentations == 2)
        #expect(successful.visible)
        #expect(successful.notices.isEmpty)
    }

    @Test func dismissalOrLockSupersedesAPendingOfflineNotice() async {
        for window in [TileStatusWindow.opening, .link, .dashboard, .replacement, .renewal, .refresh] {
            for lock in [true, false] {
                let result = await exerciseStatusPoll(window) { flow in
                    flow.statusUnavailable()
                    if lock { flow.lockFired() } else { flow.close(.owner) }
                }
                #expect(result.notices.isEmpty)
                #expect(!result.visible)
                #expect(result.releases == (window.mintsLateID ? 1 : 0))
            }
        }
    }

    @Test func accessLossWhileTheFinalStatusIsInFlightDiscardsEvenASuccess() async {
        for renew in [true, false] {
            let environment = FakeEnvironment()
            let flow = flow(environment)
            let fake = environment.fake
            if renew {
                _ = await flow.open(tileId: tileA, title: "", entry: .card)
                fake.dataReplies = [journalError(404, "session_not_found")]
            }
            fake.opens = [opened("ts_late")]
            let started = TestSignal()
            let released = TestSignal()
            let resume = TestSignal()
            defer { resume.finish() }
            fake.suspendStatus = { started.finish(); await resume.wait() }
            fake.didClose = { if $0 == "ts_late" { released.finish() } }
            let pending = Task {
                if renew { _ = try? await flow.current?.relay(request) }
                else { _ = await flow.open(tileId: tileA, title: "", entry: .card) }
            }
            await started.wait()
            flow.tilesOff()
            resume.finish()
            await pending.value
            await released.wait()
            #expect(flow.current == nil)
            #expect(fake.closed.filter { $0 == "ts_late" }.count == 1)
            #expect(environment.presented.count == (renew ? 1 : 0))
            #expect(fake.dataSessions.count == (renew ? 1 : 0))
            #expect(environment.records.isEmpty)
        }
    }

    @Test func closingAPinOnlyJournalCancelsEvenAColdOpen() async {
        for device in [false, true] {
            let environment = FakeEnvironment()
            let flow = flow(environment)
            let lock = DashboardDeviceLock(enabled: device, save: { _ in }, capability: { (true, false) }, verify: { _, _ in true })
            lock.journalWindowOpened()
            lock.journalClosed = { [weak lock] in
                guard let lock else { return }
                WebTileOpener.journalWindowClosed(flow: flow, lock: lock)
            }
            environment.state = .on(lockRevision: "pin")
            environment.fake.openGate = {
                #expect(flow.current == nil)
                lock.journalWindowClosed()
            }
            _ = await flow.open(tileId: tileA, title: "", entry: .dashboard)
            #expect(environment.presented.count == (device ? 1 : 0))
        }
    }

    @Test func oneTileAtATime() async throws {
        let environment = FakeEnvironment()
        environment.fake.opens = [opened("ts_one"), opened("ts_two", tileId: tileB)]
        environment.fake.descriptors = [descriptor(), descriptor(tileB)]
        let flow = flow(environment)
        _ = await flow.open(tileId: tileA, title: "", entry: .card)
        let first = try #require(environment.presented.first)
        _ = await flow.open(tileId: tileB, title: "", entry: .card)
        await environment.fake.waitForCloses(1)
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

    @Test func aRenewalRechecksAfterTheReplacementId() async throws {
        for latest in [WebTilesState.on(lockRevision: "rev-2"), .offline] {
            let environment = FakeEnvironment()
            let (flow, session) = try await open(environment)
            defer { withExtendedLifetime(flow) {} }
            environment.fake.opens = [opened("ts_two")]
            environment.fake.dataReplies = [journalError(404, "session_not_found")]
            environment.fake.status = { [weak environment] in
                #expect(environment?.fake.openCalls == 2)
                return latest
            }
            await #expect(throws: TileHostError.sessionNotFound) { _ = try await session.relay(request) }
            await environment.fake.waitForCloses(2)
            #expect(environment.fake.dataSessions == ["ts_one"])
            #expect(environment.fake.closed.sorted() == ["ts_one", "ts_two"])
            #expect(environment.records.isEmpty)
            #expect(!session.isOpen)
        }
    }

    @Test func twoReadersShareARenewalAndOnlyLiveReadersRetry() async throws {
        for closeAll in [false, true] {
            let environment = FakeEnvironment()
            let (flow, session) = try await open(environment)
            defer { withExtendedLifetime(flow) {} }
            let gone = journalError(404, "session_not_found")
            environment.fake.dataReplies = [gone, gone, WebTileHTTPReply(status: 200, body: json(["tile_reply": ["id": "r1", "ok": true]]))]
            let resume = TestSignal()
            defer { resume.finish() }
            let started = TestSignal()
            environment.fake.suspendedOpen = { _ in
                started.finish()
                await resume.wait()
                return opened("ts_two")
            }
            let first = Task { (try? await session.relay(request)) != nil }
            await started.wait()
            let reading = TestSignal()
            environment.fake.didRead = { reading.finish() }
            let second = Task { (try? await session.relay(request)) != nil }
            await reading.wait()
            #expect(environment.fake.dataSessions == ["ts_one", "ts_one"])
            first.cancel()
            if closeAll { flow.lockFired() }
            resume.finish()
            #expect(await first.value == false)
            #expect(await second.value == !closeAll)
            if closeAll { await environment.fake.waitForCloses(2) }
            #expect(environment.fake.openCalls == 2)
            #expect(environment.fake.closed.sorted() == (closeAll ? ["ts_one", "ts_two"] : []))
            #expect(environment.fake.dataSessions.count == (closeAll ? 2 : 3))
        }
    }

    @Test func aFailedPollDuringRenewalStopsEvenEarlierRecordReplies() async throws {
        let environment = FakeEnvironment()
        let (flow, session) = try await open(environment)
        let fake = environment.fake
        fake.opens = [opened("ts_two")]
        fake.dataReplies = [journalError(404, "session_not_found"), WebTileHTTPReply(status: 200, body: json([
            "tile_reply": ["id": "r1", "ok": true],
            "host_action": ["kind": "open_record", "target_kind": "transcript", "dashboard_path": "/app/transcripts/1"],
        ]))]
        let reading = TestSignal()
        let checking = TestSignal()
        let resumeData = TestSignal()
        let resumeStatus = TestSignal()
        defer { resumeData.finish(); resumeStatus.finish() }
        fake.suspendData = { reading.finish(); await resumeData.wait() }
        let late = Task { (try? await session.relay(request)) != nil }
        await reading.wait()
        fake.suspendData = nil
        fake.suspendStatus = { checking.finish(); await resumeStatus.wait() }
        let renewal = Task { (try? await session.relay(request)) != nil }
        await checking.wait()
        flow.statusUnavailable()
        resumeData.finish()
        #expect(await late.value == false)
        #expect(environment.records.isEmpty)
        #expect(environment.notices.isEmpty)
        resumeStatus.finish()
        #expect(await renewal.value == false)
        #expect(environment.notices == [.offline])
        await fake.waitForCloses(2)
        #expect(fake.closed.sorted() == ["ts_one", "ts_two"])
    }

    @Test func aRecordFromARetiredSessionCannotNavigate() async throws {
        let environment = FakeEnvironment()
        let (flow, session) = try await open(environment)
        defer { withExtendedLifetime(flow) {} }
        let action = WebTileHTTPReply(status: 200, body: json([
            "tile_reply": ["id": "r1", "ok": true],
            "host_action": ["kind": "open_record", "target_kind": "transcript", "dashboard_path": "/app/transcripts/1"],
        ]))
        environment.fake.opens = [opened("ts_two")]
        environment.fake.dataReplies = [journalError(404, "session_not_found"), action, action]
        let resume = TestSignal()
        defer { resume.finish() }
        let started = TestSignal()
        environment.fake.suspendData = { started.finish(); await resume.wait() }
        let late = Task { (try? await session.relay(request)) != nil }
        await started.wait()
        environment.fake.suspendData = nil
        _ = try await session.relay(request)
        #expect(environment.records.count == 1)
        resume.finish()
        #expect(await late.value == false)
        #expect(environment.records.count == 1)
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
        for (revision, next) in [("rev-1", WebTilesState.on(lockRevision: "rev-2")), ("rev-1", .on(lockRevision: nil)), ("rev-1", .off)] {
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
        await environment.fake.waitForCloses(1)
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

    @Test func verifyOpenTileClosesOnRemovalInvalidStateOrManifestChange() async throws {
        for next in [
            journalError(404, "tile_not_found"),
            journalError(409, "invalid_state"),
            descriptor(manifest: manifestTwo),
        ] {
            let environment = FakeEnvironment()
            let (flow, session) = try await open(environment)
            defer { withExtendedLifetime(flow) {} }
            environment.fake.descriptors = [next]
            flow.verifyOpenTile()
            await flow.waitForVerifyForTesting()
            #expect(session.closeReason == .changed)
            #expect(environment.notices == [.closed])
        }
    }

    @Test func verifyOpenTileClosesSilentlyOn403() async throws {
        let environment = FakeEnvironment()
        let (flow, session) = try await open(environment)
        defer { withExtendedLifetime(flow) {} }
        environment.fake.descriptors = [WebTileHTTPReply(status: 403, body: Data())]
        flow.verifyOpenTile()
        await flow.waitForVerifyForTesting()
        #expect(session.closeReason == .lock)
        #expect(environment.dismissed == 1)
        #expect(environment.notices.isEmpty)
    }

    @Test func verifyOpenTileKeepsOpenOnMatchOrTransientOrMalformedReplies() async throws {
        let environment = FakeEnvironment()
        let (flow, session) = try await open(environment)
        defer { withExtendedLifetime(flow) {} }
        let benign: [WebTileHTTPReply] = [
            descriptor(manifest: manifestOne),
            WebTileHTTPReply(status: 503, body: Data()),
            WebTileHTTPReply(status: 429, body: Data()),
            WebTileHTTPReply(status: 404, body: Data("not json".utf8)),
            WebTileHTTPReply(status: 404, body: Data("{}".utf8)),
            journalError(404, "invalid_state"),
            journalError(409, "tile_not_found"),
            journalError(409, "duplicate_tile"),
            WebTileHTTPReply(status: 200, body: Data("not json".utf8)),
            WebTileHTTPReply(status: 200, body: json(["tile_id": tileA, "manifest_cid": ""])),
            descriptor(tileB, manifest: manifestTwo),
        ]
        var expectedCalls = environment.fake.packageCalls
        for reply in benign {
            environment.fake.descriptors = [reply]
            flow.verifyOpenTile()
            await flow.waitForVerifyForTesting()
            expectedCalls += 1
            #expect(environment.fake.packageCalls == expectedCalls)
            #expect(session.isOpen)
            #expect(environment.notices.isEmpty)
        }
        environment.fake.offline = true
        flow.verifyOpenTile()
        await flow.waitForVerifyForTesting()
        #expect(environment.fake.packageCalls == expectedCalls + 1)
        #expect(session.isOpen)
    }

    @Test func verifyOpenTileDeduplicatesAndIgnoresStale403AfterReplace() async throws {
        let environment = FakeEnvironment()
        let (flow, session) = try await open(environment)
        defer { withExtendedLifetime(flow) {} }
        let started = TestSignal()
        let release = TestSignal()
        let firstFinished = TestSignal()
        defer { release.finish() }
        let callsBefore = environment.fake.packageCalls
        environment.fake.descriptors = [WebTileHTTPReply(status: 403, body: Data())]
        var firstCall = true
        environment.fake.suspendPackage = {
            guard firstCall else { return }
            firstCall = false
            started.finish()
            await release.wait()
            firstFinished.finish()
        }
        flow.verifyOpenTile()
        await started.wait()
        flow.verifyOpenTile()
        await Task.yield()
        #expect(environment.fake.packageCalls == callsBefore + 1)

        environment.fake.descriptors = [descriptor(tileB, manifest: manifestTwo)]
        environment.fake.opens = [opened("ts_two", tileId: tileB, manifest: manifestTwo)]
        let result = await flow.open(tileId: tileB, title: "Two", entry: .card)
        #expect(result == .opened)
        #expect(environment.fake.packageCalls == callsBefore + 2)
        release.finish()
        await firstFinished.wait()
        await Task.yield()
        await Task.yield()
        #expect(environment.fake.lastPackageCancelled)
        #expect(!session.isOpen)
        #expect(flow.current?.tileId == tileB)
        #expect(flow.current?.isOpen == true)
        #expect(environment.notices.isEmpty)
    }

    @Test func verifyOpenTileSkipsWhileOpeningAndIsCancelledByRenewal() async throws {
        let environment = FakeEnvironment()
        let (flow, _) = try await open(environment)
        defer { withExtendedLifetime(flow) {} }
        let blobStarted = TestSignal()
        let blobRelease = TestSignal()
        defer { blobRelease.finish() }
        environment.fake.descriptors = [descriptor(tileB, manifest: manifestTwo)]
        environment.fake.opens = [opened("ts_two", tileId: tileB, manifest: manifestTwo)]
        environment.fake.suspendBlob = {
            blobStarted.finish()
            await blobRelease.wait()
        }
        let openTask = Task { @MainActor in await flow.open(tileId: tileB, title: "Two", entry: .card) }
        await blobStarted.wait()
        let callsDuringOpen = environment.fake.packageCalls
        flow.verifyOpenTile()
        await Task.yield()
        #expect(environment.fake.packageCalls == callsDuringOpen)
        blobRelease.finish()
        _ = await openTask.value

        let env2 = FakeEnvironment()
        let (flow2, session2) = try await open(env2)
        defer { withExtendedLifetime(flow2) {} }
        let verifyStarted = TestSignal()
        let verifyRelease = TestSignal()
        let verifyDone = TestSignal()
        defer { verifyRelease.finish() }
        env2.fake.descriptors = [WebTileHTTPReply(status: 403, body: Data())]
        var interceptVerify = true
        env2.fake.suspendPackage = {
            guard interceptVerify else { return }
            interceptVerify = false
            verifyStarted.finish()
            await verifyRelease.wait()
            verifyDone.finish()
        }
        flow2.verifyOpenTile()
        await verifyStarted.wait()

        env2.fake.descriptors = [descriptor(manifest: manifestOne)]
        env2.fake.opens = [opened("ts_two", manifest: manifestOne)]
        env2.fake.dataReplies = [
            journalError(404, "session_not_found"),
            WebTileHTTPReply(status: 200, body: json(["tile_reply": ["id": "r1", "ok": true]])),
        ]
        _ = try await session2.relay(request)
        #expect(session2.isOpen)
        #expect(session2.sessionId == "ts_two")
        verifyRelease.finish()
        await verifyDone.wait()
        await Task.yield()
        await Task.yield()
        #expect(env2.fake.lastPackageCancelled)
        #expect(session2.isOpen)
        #expect(env2.dismissed == 0)

        let env3 = FakeEnvironment()
        let (flow3, _) = try await open(env3)
        defer { withExtendedLifetime(flow3) {} }
        let v3Started = TestSignal()
        let v3Release = TestSignal()
        let v3Done = TestSignal()
        defer { v3Release.finish() }
        env3.fake.descriptors = [WebTileHTTPReply(status: 403, body: Data())]
        var intercept3 = true
        env3.fake.suspendPackage = {
            guard intercept3 else { return }
            intercept3 = false
            v3Started.finish()
            await v3Release.wait()
            v3Done.finish()
        }
        flow3.verifyOpenTile()
        await v3Started.wait()
        flow3.lockFired()
        env3.fake.descriptors = [descriptor(manifest: manifestOne)]
        env3.fake.opens = [opened("ts_reopened", manifest: manifestOne)]
        #expect(await flow3.open(tileId: tileA, title: "Probe", entry: .card) == .opened)
        v3Release.finish()
        await v3Done.wait()
        await Task.yield()
        await Task.yield()
        #expect(env3.fake.lastPackageCancelled)
        #expect(flow3.current?.isOpen == true)
    }

    @Test func appStateApplyTilesStatusWiresVerifyAndSkipsUnreadable() async throws {
        let environment = FakeEnvironment()
        let (flow, session) = try await open(environment, revision: "off")
        defer { withExtendedLifetime(flow) {} }
        let callsAfterOpen = environment.fake.packageCalls

        // .unreadable skips /package and keeps tile open when lock matches.
        AppState.applyTilesStatus(.unreadable, lockRevision: "off", to: flow)
        await flow.waitForVerifyForTesting()
        #expect(environment.fake.packageCalls == callsAfterOpen)
        #expect(session.isOpen)

        // .on with matching lock triggers /package and closes with notice on tile_not_found.
        environment.fake.descriptors = [journalError(404, "tile_not_found")]
        AppState.applyTilesStatus(.on("rev-1"), lockRevision: "off", to: flow)
        await flow.waitForVerifyForTesting()
        #expect(environment.fake.packageCalls == callsAfterOpen + 1)
        #expect(session.closeReason == .changed)
        #expect(environment.notices == [.closed])

        // .on with changed lock closes silently without calling /package.
        let envLock = FakeEnvironment()
        let (flowLock, sessionLock) = try await open(envLock, revision: "off")
        defer { withExtendedLifetime(flowLock) {} }
        let lockCalls = envLock.fake.packageCalls
        AppState.applyTilesStatus(.on("rev-1"), lockRevision: "rev-2", to: flowLock)
        await flowLock.waitForVerifyForTesting()
        #expect(envLock.fake.packageCalls == lockCalls)
        #expect(sessionLock.closeReason == .lock)

        // .off and .unavailable close silently without calling /package.
        for avail in [TilesAvailability.off, .unavailable] {
            let envOff = FakeEnvironment()
            let (flowOff, sessionOff) = try await open(envOff, revision: "off")
            defer { withExtendedLifetime(flowOff) {} }
            let offCalls = envOff.fake.packageCalls
            AppState.applyTilesStatus(avail, lockRevision: "off", to: flowOff)
            await flowOff.waitForVerifyForTesting()
            #expect(envOff.fake.packageCalls == offCalls)
            #expect(sessionOff.closeReason == .lock)
        }
    }

    @Test func verifyOpenTileSkipsWhileRenewing() async throws {
        let environment = FakeEnvironment()
        let (flow, session) = try await open(environment)
        defer { withExtendedLifetime(flow) {} }
        let renewStarted = TestSignal()
        let renewRelease = TestSignal()
        defer { renewRelease.finish() }
        environment.fake.dataReplies = [
            journalError(404, "session_not_found"),
            WebTileHTTPReply(status: 200, body: json(["tile_reply": ["id": "r1", "ok": true]])),
        ]
        environment.fake.descriptors = [descriptor(manifest: manifestOne)]
        environment.fake.opens = [opened("ts_two", manifest: manifestOne)]
        environment.fake.suspendStatus = {
            renewStarted.finish()
            await renewRelease.wait()
        }
        let callsBefore = environment.fake.packageCalls
        let relayTask = Task { @MainActor in _ = try await session.relay(request) }
        await renewStarted.wait()
        #expect(session.isRenewing)
        let callsWhileRenewing = environment.fake.packageCalls
        #expect(callsWhileRenewing == callsBefore + 1)
        flow.verifyOpenTile()
        await flow.waitForVerifyForTesting()
        #expect(environment.fake.packageCalls == callsWhileRenewing)
        renewRelease.finish()
        try await relayTask.value
        #expect(session.isOpen)
    }
}
