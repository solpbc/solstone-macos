// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Darwin
import Foundation
import os
import SolstoneSPL
import Testing
@testable import UpdateKit
import UserNotifications
@testable import solstone

private let scopeA = String(repeating: "a", count: 64)
private let scopeB = String(repeating: "b", count: 64)
private let acceptedID1 = String(repeating: "1", count: 32)
private let acceptedID2 = String(repeating: "2", count: 32)
private let acceptedID3 = String(repeating: "3", count: 32)

private actor DeviceHistoryTestNotifier: UserNotifying {
    private(set) var posts: [(identifier: String, title: String, body: String, sound: Bool)] = []

    func currentAuthorizationStatus() async -> UNAuthorizationStatus { .authorized }
    func requestAuthorization(options: UNAuthorizationOptions) async -> Bool { true }
    func post(identifier: String, title: String, body: String, sound: Bool) async {
        posts.append((identifier, title, body, sound))
    }

    func waitForPosts(_ expected: Int) async -> [(identifier: String, title: String, body: String, sound: Bool)] {
        for _ in 0..<40 {
            if posts.count >= expected { return posts }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return posts
    }
}

@MainActor
private final class DeviceHistoryScriptedTransport: NoticeTransport {
    var getRoutes: [String: NoticeHTTPResult] = [:]
    var postQueue: [NoticeHTTPResult] = []
    var defaultPostResult = NoticeHTTPResult(
        status: 200,
        body: Data(#"{"id":"\#(acceptedID1)"}"#.utf8),
        failed: false
    )
    private(set) var getPaths: [String] = []
    private(set) var posts: [URLRequest] = []
    var suspendNextPost = false
    private(set) var postContinuation: CheckedContinuation<Void, Never>?
    var onPostStart: (@MainActor (URLRequest) -> Void)?

    func get(_ request: URLRequest) async -> NoticeHTTPResult {
        let path = request.url?.path ?? ""
        getPaths.append(path)
        return getRoutes[path] ?? NoticeHTTPResult(status: 404, body: Data(), failed: false)
    }

    func post(_ request: URLRequest) async -> NoticeHTTPResult {
        posts.append(request)
        onPostStart?(request)
        if suspendNextPost {
            suspendNextPost = false
            await withCheckedContinuation { continuation in
                postContinuation = continuation
            }
        }
        if !postQueue.isEmpty {
            return postQueue.removeFirst()
        }
        return defaultPostResult
    }

    func releaseSuspendedPost() {
        let pending = postContinuation
        postContinuation = nil
        pending?.resume()
    }
}

private final class DeviceHistoryRedirectURLProtocol: URLProtocol, @unchecked Sendable {
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var requests: [URLRequest] = []
        var statusCode = 302
        var location = "https://off-channel.example/steal"
    }

    private static let state = State()

    static var requests: [URLRequest] { state.lock.withLock { state.requests } }

    static func configure(statusCode: Int, location: String) {
        state.lock.withLock {
            state.requests = []
            state.statusCode = statusCode
            state.location = location
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let (status, location) = Self.state.lock.withLock { () -> (Int, String) in
            Self.state.requests.append(request)
            return (Self.state.statusCode, Self.state.location)
        }
        guard let url = request.url,
              let response = HTTPURLResponse(
                  url: url,
                  statusCode: status,
                  httpVersion: "HTTP/1.1",
                  headerFields: ["Location": location]
              )
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: location)!), redirectResponse: response)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private func currentThreadIsMain() -> Bool {
    Thread.isMainThread
}

private struct DeviceHistorySaveFailure: Error {}

private actor SuspendingNoticeDeviceHistoryStore: NoticeDeviceHistoryStoring {
    var snapshot: NoticeDeviceHistorySnapshot
    var failSavesWith: (any Error)?
    var suspendLoad = false
    var suspendNextSave = false
    private(set) var loadWasOffMainThread = false
    private(set) var allSavesOffMainThread = true
    private(set) var savedSnapshots: [NoticeDeviceHistorySnapshot] = []
    private var loadContinuation: CheckedContinuation<Void, Never>?
    private var saveContinuation: CheckedContinuation<Void, Never>?

    init(snapshot: NoticeDeviceHistorySnapshot = NoticeDeviceHistorySnapshot()) {
        self.snapshot = snapshot
    }

    func setFailSaves(_ error: (any Error)?) {
        failSavesWith = error
    }

    func armSuspendNextSave() {
        suspendNextSave = true
    }

    func armSuspendLoad() {
        suspendLoad = true
    }

    func releaseLoad() {
        let pending = loadContinuation
        loadContinuation = nil
        pending?.resume()
    }

    func releaseSave() {
        let pending = saveContinuation
        saveContinuation = nil
        pending?.resume()
    }

    func hasSuspendedLoad() -> Bool { loadContinuation != nil }
    func hasSuspendedSave() -> Bool { saveContinuation != nil }

    func load() async -> NoticeDeviceHistorySnapshot {
        loadWasOffMainThread = !currentThreadIsMain()
        if suspendLoad {
            suspendLoad = false
            await withCheckedContinuation { continuation in
                loadContinuation = continuation
            }
        }
        return snapshot
    }

    func save(_ next: NoticeDeviceHistorySnapshot) async throws {
        if currentThreadIsMain() {
            allSavesOffMainThread = false
        }
        if suspendNextSave {
            suspendNextSave = false
            await withCheckedContinuation { continuation in
                saveContinuation = continuation
            }
        }
        if let error = failSavesWith {
            throw error
        }
        snapshot = next
        savedSnapshots.append(next)
    }
}

private func makeTempDirectory() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("solstone-device-history-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func makeIsolatedDefaults() -> (defaults: UserDefaults, clear: () -> Void) {
    let suite = "app.solstone.test.device-history.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return (defaults, { defaults.removePersistentDomain(forName: suite) })
}

@MainActor
private func makeConfirmedAppState(
    stored: StoredPairing,
    store: any NoticeDeviceHistoryStoring = InMemoryNoticeDeviceHistoryStore(),
    notifier: any UserNotifying = NoopUserNotifier()
) -> AppState {
    let markStore = InMemoryJournalMarkConfirmationStore(
        confirmedJournal: journalMarkConfirmationIdentity(for: stored),
        settled: true
    )
    return AppState.forSnapshot(
        notificationStatus: .authorized,
        notifier: notifier,
        initialTunnelPairing: stored,
        journalMarkConfirmationStore: markStore,
        noticeDeviceHistoryStore: store
    )
}

@MainActor
private func makeTestNoticePresenter() -> NoticePresenter {
    NoticePresenter(
        add: { _, _, _ in true },
        removePending: { _ in },
        removeDelivered: { _ in },
        ownIdentifiers: { [] }
    )
}

private func parseJSONObject(_ data: Data?) throws -> [String: Any] {
    let body = try #require(data)
    return try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
}

@Suite("Notice device history", .serialized)
@MainActor
struct NoticeDeviceHistoryTests {
    @Test func offMainActorConcurrencyPreLoadDrainSameIDMarkReadAndFailClosedSaves() async throws {
        let fixedDate = Date(timeIntervalSince1970: 1_765_001_000)
        let preExisting = PendingDeviceNotice(
            eventID: acceptedID1,
            kind: PendingDeviceNotice.macUpdateKind,
            at: PendingDeviceNotice.formatUTC(fixedDate),
            read: false,
            version: "1.0.0",
            pairingScope: scopeA
        )

        // (a) recoverInterruptedAnnouncement serializes after initialLoad without duplicating handled version.
        let storeA = SuspendingNoticeDeviceHistoryStore(snapshot: NoticeDeviceHistorySnapshot(
            lastHandledAnnouncedVersion: "1.0.0",
            pending: [preExisting]
        ))
        await storeA.armSuspendLoad()
        let coordA = NoticeDeviceHistoryCoordinator(store: storeA)
        let recTask = Task { @MainActor in
            await coordA.recoverInterruptedAnnouncement(
                announcedVersion: "1.0.0",
                recoverableVersion: "1.0.0",
                checkedAt: fixedDate,
                now: fixedDate,
                pairingState: .verified(scopeA)
            )
        }
        for _ in 0..<40 where !(await storeA.hasSuspendedLoad()) {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(await storeA.hasSuspendedLoad())
        await storeA.releaseLoad()
        let duplicated = await recTask.value
        #expect(!duplicated)
        #expect(coordA.pendingNotices(for: .verified(scopeA)) == [preExisting])
        #expect(await storeA.loadWasOffMainThread)

        // (b) Pre-load discardAllPending() on .unpaired launch automatically loads, replays, and persists without flushDeviceHistory.
        let storeUnpaired = SuspendingNoticeDeviceHistoryStore(snapshot: NoticeDeviceHistorySnapshot(
            lastHandledAnnouncedVersion: "1.0.0",
            pending: [preExisting]
        ))
        let coordUnpaired = NoticeDeviceHistoryCoordinator(store: storeUnpaired)
        coordUnpaired.discardAllPending()
        await coordUnpaired.flushPendingOperations()
        #expect(await storeUnpaired.snapshot.pending.isEmpty)
        #expect(await storeUnpaired.snapshot.lastHandledAnnouncedVersion == "1.0.0")
        #expect(await storeUnpaired.allSavesOffMainThread)

        // (c) markRead(eventID: e1) arriving mid-await completePost(e1, sentRead: false, .synced)
        // alongside concurrent recordAnnouncement(v2) returns .retryReadPromotion and preserves BOTH e1(read:true) and v2 on disk!
        let storeRace = SuspendingNoticeDeviceHistoryStore(snapshot: NoticeDeviceHistorySnapshot(
            lastHandledAnnouncedVersion: "1.0.0",
            pending: [preExisting]
        ))
        let coordRace = NoticeDeviceHistoryCoordinator(store: storeRace)
        await coordRace.ensureLoaded()
        await storeRace.armSuspendNextSave()

        let completeTask = Task { @MainActor in
            await coordRace.completePost(
                eventID: acceptedID1,
                sentRead: false,
                pairingScope: scopeA,
                outcome: .synced(id: acceptedID1)
            )
        }
        for _ in 0..<40 where !(await storeRace.hasSuspendedSave()) {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(await storeRace.hasSuspendedSave())
        #expect(coordRace.markRead(eventID: acceptedID1, pairingState: .verified(scopeA)))
        coordRace.recordAnnouncement(
            version: "1.1.0",
            at: fixedDate.addingTimeInterval(60),
            pairingState: .verified(scopeA)
        )
        await storeRace.releaseSave()

        let followUp = await completeTask.value
        await coordRace.flushPendingOperations()
        #expect(followUp == .retryReadPromotion)
        let finalPending = coordRace.pendingNotices(for: .verified(scopeA))
        #expect(finalPending.map(\.version) == ["1.0.0", "1.1.0"])
        #expect(finalPending.first(where: { $0.eventID == acceptedID1 })?.read == true)
        let persisted = await storeRace.snapshot
        #expect(persisted.pending.map(\.version) == ["1.0.0", "1.1.0"])
        #expect(persisted.pending.first(where: { $0.eventID == acceptedID1 })?.read == true)
        #expect(await storeRace.allSavesOffMainThread)

        // (d) Save failures fail closed across recordAnnouncement, markRead, discardAllPending, and completePost.
        let storeFail = SuspendingNoticeDeviceHistoryStore(snapshot: NoticeDeviceHistorySnapshot(
            lastHandledAnnouncedVersion: "1.0.0",
            pending: [preExisting]
        ))
        let coordFail = NoticeDeviceHistoryCoordinator(store: storeFail)
        await coordFail.ensureLoaded()
        await storeFail.setFailSaves(DeviceHistorySaveFailure())

        coordFail.recordAnnouncement(version: "2.0.0", at: fixedDate, pairingState: .verified(scopeA))
        _ = coordFail.markRead(eventID: acceptedID1, pairingState: .verified(scopeA))
        coordFail.discardAllPending()
        let failFollowUp = await coordFail.completePost(
            eventID: acceptedID1,
            sentRead: false,
            pairingScope: scopeA,
            outcome: .synced(id: acceptedID1)
        )
        await coordFail.flushPendingOperations()
        #expect(failFollowUp == .stopFlush)
        #expect(coordFail.lastHandledAnnouncedVersion == "1.0.0")
        #expect(coordFail.pendingNotices(for: .verified(scopeA)) == [preExisting])
    }

    @Test func fileStoreEnforcesPermissionsSymlinkCapCorruptionAndAtomicPersistenceOffMainActor() async throws {
        let parent = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: parent) }
        #expect(chmod(parent.path, 0o755) == 0)

        let privateDir = parent.appendingPathComponent("notice-device-history", isDirectory: true)
        let fileURL = privateDir.appendingPathComponent("pending.json", isDirectory: false)
        let coord1 = NoticeDeviceHistoryCoordinator(store: FileNoticeDeviceHistoryStore(fileURL: fileURL))

        let base = Date(timeIntervalSince1970: 1_765_060_000)
        for index in 1...10 {
            coord1.recordAnnouncement(
                version: "1.0.\(index)",
                at: base.addingTimeInterval(Double(index * 60)),
                pairingState: .verified(scopeA)
            )
        }
        await coord1.flushPendingOperations()
        let queued = coord1.pendingNotices(for: .verified(scopeA))
        #expect(queued.count == 8)
        #expect(queued.first?.version == "1.0.3")
        #expect(queued.last?.version == "1.0.10")

        // Verify permissions: dedicated dir 0700, file 0600, parent untouched (0755).
        var parentSt = stat()
        var dirSt = stat()
        var fileSt = stat()
        #expect(stat(parent.path, &parentSt) == 0)
        #expect(stat(privateDir.path, &dirSt) == 0)
        #expect(stat(fileURL.path, &fileSt) == 0)
        #expect((parentSt.st_mode & 0o777) == 0o755)
        #expect((dirSt.st_mode & 0o777) == 0o700)
        #expect((fileSt.st_mode & 0o777) == 0o600)

        // Offline restart reload preserves exact event_id, at, and read.
        let targetID = queued[0].eventID
        #expect(coord1.markRead(eventID: targetID, pairingState: .verified(scopeA)))
        await coord1.flushPendingOperations()

        let coord2 = NoticeDeviceHistoryCoordinator(store: FileNoticeDeviceHistoryStore(fileURL: fileURL))
        await coord2.ensureLoaded()
        let reloaded = coord2.pendingNotices(for: .verified(scopeA))
        #expect(reloaded.count == 8)
        #expect(reloaded[0].eventID == targetID)
        #expect(reloaded[0].read == true)
        #expect(reloaded[1].read == false)

        // Symlink refusal.
        let decoy = parent.appendingPathComponent("decoy.json")
        try Data("{}".utf8).write(to: decoy)
        let symDir = parent.appendingPathComponent("sym-case", isDirectory: true)
        try FileManager.default.createDirectory(at: symDir, withIntermediateDirectories: true)
        let symFile = symDir.appendingPathComponent("pending.json")
        #expect(symlink(decoy.path, symFile.path) == 0)
        let symStore = FileNoticeDeviceHistoryStore(fileURL: symFile)
        #expect(await symStore.load().pending.isEmpty)
        await #expect(throws: NoticeDeviceHistoryStoreError.symlinkRefused) {
            try await symStore.save(NoticeDeviceHistorySnapshot())
        }

        // Oversized (>64 KiB) and corrupt JSON fail closed.
        let badFile = parent.appendingPathComponent("bad-case/pending.json")
        try FileManager.default.createDirectory(at: badFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: 65 * 1024).write(to: badFile)
        #expect(await FileNoticeDeviceHistoryStore(fileURL: badFile).load().pending.isEmpty)
        try Data("{not-valid-json".utf8).write(to: badFile)
        #expect(await FileNoticeDeviceHistoryStore(fileURL: badFile).load().pending.isEmpty)
    }

    @Test func wirePayloadCrashRecoveryAndSettings20109Contract() async throws {
        let isolated = makeIsolatedDefaults()
        defer { isolated.clear() }
        let checkedAt = Date(timeIntervalSince1970: 1_765_050_607.789)
        #expect(PendingDeviceNotice.formatUTC(checkedAt) == "2025-12-06T19:50:07Z")

        let crashedController = UpdateController(
            feedURL: nil, publicKey: nil, log: Logger.setup, errorDomain: "app.solstone.observer.updates",
            announce: { _ in }, defaults: isolated.defaults, now: { checkedAt }
        ) { _, _ in nil }
        crashedController.ingestFoundUpdate(version: "3.0.0", releaseNotes: nil)

        let stored = pairing(instanceID: "inst-20109", fingerprint: "fp-20109")
        let app = makeConfirmedAppState(stored: stored)
        let restarted = UpdateController(
            feedURL: nil, publicKey: nil, log: Logger.setup, errorDomain: "app.solstone.observer.updates",
            announce: { _ in }, defaults: isolated.defaults, now: { checkedAt.addingTimeInterval(100) }
        ) { _, _ in nil }

        await app.recoverPendingUpdateAnnouncementHistory(from: restarted, now: checkedAt.addingTimeInterval(100))
        #expect(app.unsyncedDeviceNotices.count == 1)
        let pending = try #require(app.unsyncedDeviceNotices.first)
        #expect(pending.at == "2025-12-06T19:50:07Z")

        // Wire payload has exact 4 keys.
        let json = try parseJSONObject(pending.wirePayload())
        #expect(Set(json.keys) == Set(["event_id", "kind", "at", "read"]))
        #expect((json["event_id"] as? String) == pending.eventID)

        // 2.0.109 Settings contract: on 404/405 OlderJournal, PendingDeviceNotice stays persisted on disk,
        // deviceHistoryUnsupported == true, deviceHistoryNeedsRetry == false, visibleUnsyncedDeviceNotices == [],
        // and routeOrPairingChanged() resets the hold and flushes cleanly!
        let transport = DeviceHistoryScriptedTransport()
        transport.getRoutes["/api/notifications"] = NoticeHTTPResult(
            status: 200,
            body: Data(#"{"protocol_version":1,"generation":"g1","revision":5,"items":[]}"#.utf8),
            failed: false
        )
        transport.getRoutes["/app/notifications/ready.json"] = NoticeHTTPResult(
            status: 200,
            body: Data(#"{"protocol_version":1}"#.utf8),
            failed: false
        )
        transport.postQueue = [
            NoticeHTTPResult(status: 404, body: Data(), failed: false),
            NoticeHTTPResult(status: 200, body: Data(#"{"id":"\#(acceptedID3)"}"#.utf8), failed: false),
        ]
        let loop = NoticeLoop(preferences: InMemoryNoticePreferenceStore(), presenter: makeTestNoticePresenter(), transport: transport)
        app.notices.replaceLoop(loop)
        app.notices.livePort = { 44123 }

        await loop.step(sleep: false)
        #expect(loop.deviceHistoryUnsupported)
        #expect(!app.notices.deviceHistoryNeedsRetry)
        #expect(app.notices.visibleUnsyncedDeviceNotices.isEmpty)
        #expect(app.unsyncedDeviceNotices.count == 1) // Retained on disk for journal upgrade!

        // Journal upgrade / reconnect clears unsupported hold and flushes automatically.
        loop.routeOrPairingChanged()
        #expect(!loop.deviceHistoryUnsupported)
        await loop.step(sleep: false)
        #expect(transport.posts.count == 2)
        #expect(app.unsyncedDeviceNotices.isEmpty)
    }

    @Test func rustDevicePostClassificationDrops400409NonLocked403AndRetries405ReadOnly423And302() async throws {
        let fixedDate = Date(timeIntervalSince1970: 1_765_070_000)
        var fakeNow = fixedDate
        let coord = NoticeDeviceHistoryCoordinator(store: InMemoryNoticeDeviceHistoryStore())
        coord.recordAnnouncement(version: "6.1.0", at: fixedDate, pairingState: .verified(scopeA))
        coord.recordAnnouncement(version: "6.2.0", at: fixedDate, pairingState: .verified(scopeA))
        coord.recordAnnouncement(version: "6.3.0", at: fixedDate, pairingState: .verified(scopeA))
        coord.recordAnnouncement(version: "6.4.0", at: fixedDate, pairingState: .verified(scopeA))
        await coord.flushPendingOperations()

        let transport = DeviceHistoryScriptedTransport()
        transport.getRoutes["/api/notifications"] = NoticeHTTPResult(status: 404, body: Data(), failed: false)
        transport.postQueue = [
            NoticeHTTPResult(status: 400, body: Data(), failed: false), // PermanentDrop -> moves on
            NoticeHTTPResult(status: 409, body: Data(), failed: false), // PermanentDrop -> moves on
            NoticeHTTPResult(status: 403, body: Data(#"{"reason_code":"forbidden"}"#.utf8), failed: false), // PermanentDrop -> moves on
            NoticeHTTPResult(status: 405, body: Data(#"{"reason_code":"read_only"}"#.utf8), failed: false), // Retry -> 30s backoff
            NoticeHTTPResult(status: 423, body: Data(), failed: false), // Retry -> 60s backoff
            NoticeHTTPResult(status: 200, body: Data(#"{"id":"\#(acceptedID2)"}"#.utf8), failed: false), // Synced!
        ]

        let loop = NoticeLoop(preferences: InMemoryNoticePreferenceStore(), presenter: makeTestNoticePresenter(), transport: transport)
        loop.deviceHistory = coord
        loop.pairingState = { .verified(scopeA) }
        loop.port = { 44123 }
        loop.now = { fakeNow }

        await loop.step(sleep: false)
        #expect(transport.posts.count == 4) // 400, 409, non-locked 403 dropped without head-of-line blocking; 405 read_only retried!
        #expect(coord.pendingNotices(for: .verified(scopeA)).map(\.version) == ["6.4.0"])
        #expect(!loop.deviceHistoryUnsupported)
        #expect(loop.deviceHistoryNeedsRetry)

        fakeNow = fakeNow.addingTimeInterval(31)
        await loop.step(sleep: false)
        #expect(transport.posts.count == 5) // 423 -> 60s backoff
        #expect(coord.pendingNotices(for: .verified(scopeA)).count == 1)

        fakeNow = fakeNow.addingTimeInterval(61)
        await loop.step(sleep: false)
        #expect(transport.posts.count == 6)
        #expect(coord.pendingNotices(for: .verified(scopeA)).isEmpty)

        // Real LoopbackNoticeTransport refuses 302 redirects with zero follow-ups (and Rust classifies 3xx as Retry).
        DeviceHistoryRedirectURLProtocol.configure(statusCode: 302, location: "https://off-channel.example/steal")
        let config = BoundedLoopbackClient.makeSessionConfiguration(
            additionalProtocolClasses: [DeviceHistoryRedirectURLProtocol.self]
        )
        let realTransport = LoopbackNoticeTransport(session: BoundedLoopbackClient.makeSession(configuration: config))
        let redirectCoord = NoticeDeviceHistoryCoordinator(store: InMemoryNoticeDeviceHistoryStore())
        redirectCoord.recordAnnouncement(version: "7.5.0", at: fixedDate, pairingState: .verified(scopeA))
        await redirectCoord.flushPendingOperations()
        let redirectLoop = NoticeLoop(preferences: InMemoryNoticePreferenceStore(), presenter: makeTestNoticePresenter(), transport: realTransport)
        redirectLoop.deviceHistory = redirectCoord
        redirectLoop.pairingState = { .verified(scopeA) }
        redirectLoop.port = { 44123 }
        await redirectLoop.step(sleep: false)
        let redirectPosts = DeviceHistoryRedirectURLProtocol.requests.filter { $0.httpMethod == "POST" }
        #expect(redirectPosts.count == 1)
        #expect(redirectPosts.first?.url?.absoluteString == "http://127.0.0.1:44123/api/notifications/device")
        #expect(DeviceHistoryRedirectURLProtocol.requests.allSatisfy { $0.url?.host == "127.0.0.1" })
        #expect(redirectCoord.pendingNotices(for: .verified(scopeA)).count == 1)
        #expect(redirectLoop.deviceHistoryNeedsRetry)
    }

    @Test func noteDeviceHistoryPendingCancelsRealSleepingBackoffAndFlushesWithoutHammeringFeed() async throws {
        let transport = DeviceHistoryScriptedTransport()
        // Feed is locked (will sleep 5s backoff); device POST fails once (30s backoff) then succeeds.
        transport.getRoutes["/api/notifications"] = NoticeHTTPResult(status: 423, body: Data(), failed: false)
        transport.postQueue = [
            NoticeHTTPResult(status: 500, body: Data(), failed: false),
            NoticeHTTPResult(status: 200, body: Data(#"{"id":"\#(acceptedID1)"}"#.utf8), failed: false),
        ]

        let coord = NoticeDeviceHistoryCoordinator(store: InMemoryNoticeDeviceHistoryStore())
        coord.recordAnnouncement(version: "8.0.0", at: Date(), pairingState: .verified(scopeA))
        await coord.flushPendingOperations()

        let loop = NoticeLoop(preferences: InMemoryNoticePreferenceStore(), presenter: makeTestNoticePresenter(), transport: transport)
        loop.deviceHistory = coord
        loop.pairingState = { .verified(scopeA) }
        loop.port = { 44129 }
        // Uses REAL Task.sleep!

        loop.start()
        defer { loop.stop() }

        // Wait until first failed device POST + first 423 feed probe complete and loop enters real sleep.
        for _ in 0..<80 where transport.posts.count < 1 || transport.getPaths.count < 1 {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(transport.posts.count == 1)
        let feedProbesBeforeWake = transport.getPaths.count
        #expect(loop.deviceHistoryNextRetryAt != nil)

        // Wake via noteDeviceHistoryPending() — must cancel the real sleep and flush well within 1s!
        let wakeStarted = ContinuousClock.now
        loop.noteDeviceHistoryPending()
        for _ in 0..<100 where !coord.pendingNotices(for: .verified(scopeA)).isEmpty {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        let elapsed = ContinuousClock.now - wakeStarted
        #expect(coord.pendingNotices(for: .verified(scopeA)).isEmpty)
        #expect(transport.posts.count == 2)
        #expect(elapsed < .seconds(2))
        // Feed is STILL in its 5s locked backoff so waking device history must NOT prematurely re-probe the feed!
        #expect(transport.getPaths.count == feedProbesBeforeWake)
    }

    @Test func midFlightPairingReplacementAndReadPromotionWorkEndToEnd() async throws {
        // Mid-flight pairing replacement: late 200 from pairing A never clears pairing B's entry.
        let raceTransport = DeviceHistoryScriptedTransport()
        raceTransport.suspendNextPost = true
        let raceCoord = NoticeDeviceHistoryCoordinator(store: InMemoryNoticeDeviceHistoryStore())
        raceCoord.recordAnnouncement(version: "8.2.0", at: Date(timeIntervalSince1970: 1_765_092_000), pairingState: .verified(scopeA))
        await raceCoord.flushPendingOperations()
        var currentPairing: DeviceHistoryPairingState = .verified(scopeA)
        let raceLoop = NoticeLoop(preferences: InMemoryNoticePreferenceStore(), presenter: makeTestNoticePresenter(), transport: raceTransport)
        raceLoop.deviceHistory = raceCoord
        raceLoop.pairingState = { currentPairing }
        raceLoop.port = { 44125 }

        let stepTask = Task { @MainActor in await raceLoop.step(sleep: false) }
        for _ in 0..<40 where raceTransport.postContinuation == nil {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        currentPairing = .verified(scopeB)
        raceCoord.recordAnnouncement(version: "8.3.0", at: Date(timeIntervalSince1970: 1_765_093_000), pairingState: .verified(scopeB))
        await raceCoord.flushPendingOperations()
        raceTransport.releaseSuspendedPost()
        _ = await stepTask.value
        #expect(raceCoord.pendingNotices(for: .verified(scopeB)).map(\.version) == ["8.3.0"])

        // Mid-flight markRead on 200 triggers one follow-up idempotent read:true promotion POST.
        let promoTransport = DeviceHistoryScriptedTransport()
        promoTransport.suspendNextPost = true
        promoTransport.postQueue = [
            NoticeHTTPResult(status: 200, body: Data(#"{"id":"\#(acceptedID1)"}"#.utf8), failed: false),
            NoticeHTTPResult(status: 200, body: Data(#"{"id":"\#(acceptedID1)"}"#.utf8), failed: false),
        ]
        let promoCoord = NoticeDeviceHistoryCoordinator(store: InMemoryNoticeDeviceHistoryStore())
        promoCoord.recordAnnouncement(version: "8.6.0", at: Date(timeIntervalSince1970: 1_765_096_000), pairingState: .verified(scopeA))
        await promoCoord.flushPendingOperations()
        let promoteID = try #require(promoCoord.pendingNotices(for: .verified(scopeA)).first?.eventID)

        let promoLoop = NoticeLoop(preferences: InMemoryNoticePreferenceStore(), presenter: makeTestNoticePresenter(), transport: promoTransport)
        promoLoop.deviceHistory = promoCoord
        promoLoop.pairingState = { .verified(scopeA) }
        promoLoop.port = { 44128 }

        let promoTask = Task { @MainActor in await promoLoop.step(sleep: false) }
        for _ in 0..<40 where promoTransport.postContinuation == nil {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(promoCoord.markRead(eventID: promoteID, pairingState: .verified(scopeA)))
        await promoCoord.flushPendingOperations()
        promoTransport.releaseSuspendedPost()
        _ = await promoTask.value
        #expect(promoTransport.posts.count == 2)
        let firstBody = try parseJSONObject(promoTransport.posts[0].httpBody)
        let secondBody = try parseJSONObject(promoTransport.posts[1].httpBody)
        #expect((firstBody["read"] as? Bool) == false)
        #expect((secondBody["read"] as? Bool) == true)
        #expect(promoCoord.pendingNotices(for: .verified(scopeA)).isEmpty)
    }

    @Test func noticeControllerWiredExponentialBackoffSurvivesReconcileAndPreservesNeedsRetry() async throws {
        var fakeNow = Date(timeIntervalSince1970: 1_765_099_000)
        let transport = DeviceHistoryScriptedTransport()
        transport.getRoutes["/api/notifications"] = NoticeHTTPResult(status: 404, body: Data(), failed: false)
        transport.postQueue = [
            NoticeHTTPResult(status: 500, body: Data(), failed: false), // 30s backoff
            NoticeHTTPResult(status: 405, body: Data(#"{"reason_code":"read_only"}"#.utf8), failed: false), // 60s backoff
            NoticeHTTPResult(status: 200, body: Data(#"{"id":"\#(acceptedID1)"}"#.utf8), failed: false),
        ]

        let controller = NoticeController(
            notifier: NoopUserNotifier(),
            initialAuthorizationStatus: .authorized,
            deviceHistoryStore: InMemoryNoticeDeviceHistoryStore(),
            preferences: InMemoryNoticePreferenceStore(),
            presenter: makeTestNoticePresenter(),
            transport: transport
        )
        controller.pairingState = { .verified(scopeA) }
        controller.livePort = { 44130 }
        controller.loop.now = { fakeNow }

        controller.recordUpdateAnnouncement(version: "9.5.0", at: fakeNow)
        await controller.deviceHistory.flushPendingOperations()

        // Step 1: 500 schedules 30s backoff; controller.reconcilePairingState() and repeated steps MUST NOT clear it!
        await controller.loop.step(sleep: false)
        await controller.deviceHistory.flushPendingOperations()
        #expect(transport.posts.count == 1)
        #expect(controller.deviceHistoryNeedsRetry)
        #expect(controller.loop.deviceHistoryFailureCount == 1)
        #expect(controller.loop.deviceHistoryNextRetryAt == fakeNow.addingTimeInterval(30))

        controller.reconcilePairingState()
        await controller.deviceHistory.flushPendingOperations()
        await controller.loop.step(sleep: false)
        #expect(transport.posts.count == 1) // Did NOT tight-retry before 30s!
        #expect(controller.deviceHistoryNeedsRetry)

        // After 31s: 405 read_only escalates to 60s backoff.
        fakeNow = fakeNow.addingTimeInterval(31)
        await controller.loop.step(sleep: false)
        await controller.deviceHistory.flushPendingOperations()
        #expect(transport.posts.count == 2)
        #expect(controller.loop.deviceHistoryFailureCount == 2)
        #expect(controller.loop.deviceHistoryNextRetryAt == fakeNow.addingTimeInterval(60))
        #expect(controller.deviceHistoryNeedsRetry)

        // After 61s: 200 settles cleanly.
        fakeNow = fakeNow.addingTimeInterval(61)
        await controller.loop.step(sleep: false)
        await controller.deviceHistory.flushPendingOperations()
        #expect(transport.posts.count == 3)
        #expect(controller.unsyncedDeviceNotices.isEmpty)
        #expect(!controller.deviceHistoryNeedsRetry)
    }
}
