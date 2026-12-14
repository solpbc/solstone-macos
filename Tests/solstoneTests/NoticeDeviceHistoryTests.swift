// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Darwin
import Foundation
import os
import SPLTunnel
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

    static var requests: [URLRequest] {
        state.lock.withLock { state.requests }
    }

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

private struct DeviceHistorySaveFailure: Error {}

private final class FailingNoticeDeviceHistoryStore: NoticeDeviceHistoryStoring {
    var snapshot = NoticeDeviceHistorySnapshot()
    var failSavesWith: (any Error)?

    func load() -> NoticeDeviceHistorySnapshot { snapshot }

    func save(_ snapshot: NoticeDeviceHistorySnapshot) throws {
        if let error = failSavesWith { throw error }
        self.snapshot = snapshot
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
    @Test func availableAndAvailableToStagedAnnounceAndQueueOnce() async throws {
        let isolated = makeIsolatedDefaults()
        defer { isolated.clear() }
        let notifier = DeviceHistoryTestNotifier()
        let stored = pairing(instanceID: "inst-avail", fingerprint: "fp-avail")
        let app = makeConfirmedAppState(stored: stored, notifier: notifier)
        let fixedDate = Date(timeIntervalSince1970: 1_765_001_000)

        let announcer = UpdateNotificationAnnouncer(
            notifier: notifier,
            onAnnounce: { version in
                app.recordUpdateAnnouncementForDeviceHistory(version: version, at: fixedDate)
            }
        )
        let controller = UpdateController(
            feedURL: nil,
            publicKey: nil,
            log: Logger.setup,
            errorDomain: "app.solstone.observer.updates",
            announce: { version in announcer.announce(version: version) },
            defaults: isolated.defaults,
            now: { fixedDate }
        ) { _, _ in nil }

        controller.ingestFoundUpdate(version: "2.1.0", releaseNotes: nil)
        let postsAfterFound = await notifier.waitForPosts(1)
        #expect(postsAfterFound.count == 1)
        #expect(postsAfterFound[0].identifier == UpdateNotificationIdentifier.make(version: "2.1.0"))
        #expect(postsAfterFound[0].sound == false)
        #expect(app.unsyncedDeviceNotices.count == 1)
        let first = try #require(app.unsyncedDeviceNotices.first)
        #expect(first.kind == "mac_update")
        #expect(first.version == "2.1.0")
        #expect(first.read == false)
        #expect(first.at == "2025-12-06T06:03:20Z")

        // Transitioning the same version .available -> .staged emits neither a second local alert
        // nor a second device-history event.
        controller.ingestStagedUpdate(version: "2.1.0")
        try? await Task.sleep(nanoseconds: 30_000_000)
        #expect(await notifier.posts.count == 1)
        #expect(app.unsyncedDeviceNotices.count == 1)
        #expect(app.unsyncedDeviceNotices.first?.eventID == first.eventID)
    }

    @Test func directStagedAndSubsequentNewerVersionProduceDistinctEvents() async throws {
        let isolated = makeIsolatedDefaults()
        defer { isolated.clear() }
        let notifier = DeviceHistoryTestNotifier()
        let stored = pairing(instanceID: "inst-staged", fingerprint: "fp-staged")
        let app = makeConfirmedAppState(stored: stored, notifier: notifier)
        var currentNow = Date(timeIntervalSince1970: 1_765_002_000)

        let announcer = UpdateNotificationAnnouncer(
            notifier: notifier,
            onAnnounce: { version in
                app.recordUpdateAnnouncementForDeviceHistory(version: version, at: currentNow)
            }
        )
        let controller = UpdateController(
            feedURL: nil,
            publicKey: nil,
            log: Logger.setup,
            errorDomain: "app.solstone.observer.updates",
            announce: { version in announcer.announce(version: version) },
            defaults: isolated.defaults,
            now: { currentNow }
        ) { _, _ in nil }

        controller.ingestStagedUpdate(version: "2.2.0")
        _ = await notifier.waitForPosts(1)
        #expect(app.unsyncedDeviceNotices.count == 1)
        let firstEvent = try #require(app.unsyncedDeviceNotices.first)

        currentNow = Date(timeIntervalSince1970: 1_765_003_000)
        controller.ingestFoundUpdate(version: "2.3.0", releaseNotes: nil)
        _ = await notifier.waitForPosts(2)
        #expect(app.unsyncedDeviceNotices.count == 2)
        let newest = app.unsyncedDeviceNotices[0]
        let older = app.unsyncedDeviceNotices[1]
        #expect(newest.version == "2.3.0")
        #expect(older.version == "2.2.0")
        #expect(newest.eventID != older.eventID)
        #expect(older.eventID == firstEvent.eventID)
    }

    @Test func crashRecoveryAfterLastAnnouncedVersionDoesNotRepeatLocalAlert() async throws {
        let isolated = makeIsolatedDefaults()
        defer { isolated.clear() }
        let checkedAt = Date(timeIntervalSince1970: 1_765_010_000)

        // First run: UpdateController records lastAnnouncedUpdateVersion = "3.0.0",
        // simulating a crash before notice-device-history is written.
        let crashedController = UpdateController(
            feedURL: nil,
            publicKey: nil,
            log: Logger.setup,
            errorDomain: "app.solstone.observer.updates",
            announce: { _ in /* simulated crash before local history write */ },
            defaults: isolated.defaults,
            now: { checkedAt }
        ) { _, _ in nil }
        crashedController.ingestFoundUpdate(version: "3.0.0", releaseNotes: nil)
        #expect(crashedController.announcedUpdateVersion == "3.0.0")
        #expect(crashedController.lastCheckedAt == checkedAt)

        // Restart: local OS alert must NOT repeat; device history recovers once using checkedAt.
        let notifier = DeviceHistoryTestNotifier()
        let store = InMemoryNoticeDeviceHistoryStore()
        let stored = pairing(instanceID: "inst-crash", fingerprint: "fp-crash")
        let app = makeConfirmedAppState(stored: stored, store: store, notifier: notifier)
        let announcer = UpdateNotificationAnnouncer(
            notifier: notifier,
            onAnnounce: { version in app.recordUpdateAnnouncementForDeviceHistory(version: version) }
        )
        let restarted = UpdateController(
            feedURL: nil,
            publicKey: nil,
            log: Logger.setup,
            errorDomain: "app.solstone.observer.updates",
            announce: { version in announcer.announce(version: version) },
            defaults: isolated.defaults,
            now: { Date(timeIntervalSince1970: 1_765_099_999) }
        ) { _, _ in nil }

        restarted.evaluatePendingUpdateAnnouncement()
        app.recoverPendingUpdateAnnouncementHistory(
            from: restarted,
            now: Date(timeIntervalSince1970: 1_765_099_999)
        )
        try? await Task.sleep(nanoseconds: 30_000_000)
        #expect(await notifier.posts.isEmpty)
        #expect(app.unsyncedDeviceNotices.count == 1)
        let recovered = try #require(app.unsyncedDeviceNotices.first)
        #expect(recovered.at == PendingDeviceNotice.formatUTC(checkedAt))

        // Second restart while still pending keeps the exact event_id and at.
        app.recoverPendingUpdateAnnouncementHistory(
            from: restarted,
            now: Date(timeIntervalSince1970: 1_765_100_500)
        )
        #expect(app.unsyncedDeviceNotices.count == 1)
        #expect(app.unsyncedDeviceNotices.first?.eventID == recovered.eventID)
        #expect(app.unsyncedDeviceNotices.first?.at == recovered.at)

        // After settling (200), a subsequent restart while 3.0.0 is still available never resurrects it.
        let scope = PairingCredentialRevision(from: stored).revision
        app.noticeDeviceHistory.completePost(
            eventID: recovered.eventID,
            sentRead: false,
            pairingScope: scope,
            outcome: .settled200
        )
        #expect(app.unsyncedDeviceNotices.isEmpty)
        app.recoverPendingUpdateAnnouncementHistory(from: restarted)
        #expect(app.unsyncedDeviceNotices.isEmpty)
    }

    @Test func crashRecoveryHandlesStagedFailedWithAvailableAndUnpairedNegativeTwin() throws {
        let checkedAt = Date(timeIntervalSince1970: 1_765_020_000)
        let stored = pairing(instanceID: "inst-rec-variants", fingerprint: "fp-rec-variants")

        // Real UpdateController in .staged status -> recovered through AppState.recoverPendingUpdateAnnouncementHistory.
        let stagedDefaults = makeIsolatedDefaults()
        defer { stagedDefaults.clear() }
        let stagedSeed = UpdateController(
            feedURL: nil, publicKey: nil, log: Logger.setup, errorDomain: "app.solstone.observer.updates",
            announce: { _ in }, defaults: stagedDefaults.defaults, now: { checkedAt }
        ) { _, _ in nil }
        stagedSeed.ingestStagedUpdate(version: "3.1.0")
        let stagedRestored = UpdateController(
            feedURL: nil, publicKey: nil, log: Logger.setup, errorDomain: "app.solstone.observer.updates",
            announce: { _ in }, defaults: stagedDefaults.defaults, now: { checkedAt }
        ) { _, _ in nil }
        let stagedApp = makeConfirmedAppState(stored: stored)
        stagedApp.recoverPendingUpdateAnnouncementHistory(from: stagedRestored, now: Date(timeIntervalSince1970: 1_765_030_000))
        #expect(stagedApp.unsyncedDeviceNotices.map(\.version) == ["3.1.0"])
        #expect(stagedApp.unsyncedDeviceNotices.first?.at == PendingDeviceNotice.formatUTC(checkedAt))

        // Real UpdateController in .failedWithAvailable status -> recovered through AppState.
        let failedDefaults = makeIsolatedDefaults()
        defer { failedDefaults.clear() }
        let failedSeed = UpdateController(
            feedURL: nil, publicKey: nil, log: Logger.setup, errorDomain: "app.solstone.observer.updates",
            announce: { _ in }, defaults: failedDefaults.defaults, now: { checkedAt }
        ) { _, _ in nil }
        failedSeed.ingestFoundUpdate(version: "3.1.5", releaseNotes: nil)
        failedSeed.ingestCycleFinished(error: NSError(domain: "test.network", code: 1))
        let failedRestored = UpdateController(
            feedURL: nil, publicKey: nil, log: Logger.setup, errorDomain: "app.solstone.observer.updates",
            announce: { _ in }, defaults: failedDefaults.defaults, now: { checkedAt }
        ) { _, _ in nil }
        #expect(failedRestored.durableUpdateStatus == .failedWithAvailable(version: "3.1.5"))
        let failedApp = makeConfirmedAppState(stored: stored)
        failedApp.recoverPendingUpdateAnnouncementHistory(from: failedRestored, now: Date(timeIntervalSince1970: 1_765_030_000))
        #expect(failedApp.unsyncedDeviceNotices.map(\.version) == ["3.1.5"])

        // Non-recoverable .idle / .upToDate negative twin does not queue.
        let idleDefaults = makeIsolatedDefaults()
        defer { idleDefaults.clear() }
        let idleController = UpdateController(
            feedURL: nil, publicKey: nil, log: Logger.setup, errorDomain: "app.solstone.observer.updates",
            announce: { _ in }, defaults: idleDefaults.defaults, now: { checkedAt }
        ) { _, _ in nil }
        let idleApp = makeConfirmedAppState(stored: stored)
        idleApp.recoverPendingUpdateAnnouncementHistory(from: idleController, now: checkedAt)
        #expect(idleApp.unsyncedDeviceNotices.isEmpty)

        // Unpaired negative twin: records handled version without queuing, and pairing later never backfills.
        let unpairedCoordinator = NoticeDeviceHistoryCoordinator(store: InMemoryNoticeDeviceHistoryStore())
        let queuedUnpaired = unpairedCoordinator.recoverInterruptedAnnouncement(
            announcedVersion: "3.2.0",
            recoverableVersion: "3.2.0",
            checkedAt: checkedAt,
            now: checkedAt,
            pairingState: .unpaired
        )
        #expect(!queuedUnpaired)
        #expect(unpairedCoordinator.lastHandledAnnouncedVersion == "3.2.0")
        #expect(unpairedCoordinator.pendingNotices(for: .verified(scopeA)).isEmpty)
        #expect(!unpairedCoordinator.recoverInterruptedAnnouncement(
            announcedVersion: "3.2.0",
            recoverableVersion: "3.2.0",
            checkedAt: checkedAt,
            now: checkedAt,
            pairingState: .verified(scopeA)
        ))
        #expect(unpairedCoordinator.pendingNotices(for: .verified(scopeA)).isEmpty)
    }

    @Test func liveAnnouncementDuringUnavailableDefersAndDiscardPreventsBackfill() throws {
        let at = Date(timeIntervalSince1970: 1_765_040_000)

        // Settles to .verified -> materializes with original timestamp.
        let verifyCoord = NoticeDeviceHistoryCoordinator(store: InMemoryNoticeDeviceHistoryStore())
        #expect(!verifyCoord.recordAnnouncement(version: "4.0.0", at: at, pairingState: .unavailable))
        #expect(verifyCoord.lastHandledAnnouncedVersion == nil)
        #expect(verifyCoord.reconcile(pairingState: .verified(scopeA)))
        let items = verifyCoord.pendingNotices(for: .verified(scopeA))
        #expect(items.count == 1)
        #expect(items[0].version == "4.0.0")
        #expect(items[0].at == PendingDeviceNotice.formatUTC(at))

        // Settles to .unpaired -> marks handled version and queues zero items.
        let unpairCoord = NoticeDeviceHistoryCoordinator(store: InMemoryNoticeDeviceHistoryStore())
        #expect(!unpairCoord.recordAnnouncement(version: "4.0.0", at: at, pairingState: .unavailable))
        #expect(!unpairCoord.reconcile(pairingState: .unpaired))
        #expect(unpairCoord.lastHandledAnnouncedVersion == "4.0.0")
        #expect(unpairCoord.pendingNotices(for: .verified(scopeA)).isEmpty)

        // Revocation/unpair via discardAllPending() before reconcile still records handled version
        // so pairing B on restart never backfills the deferred pre-unpair announcement.
        let discardCoord = NoticeDeviceHistoryCoordinator(store: InMemoryNoticeDeviceHistoryStore())
        #expect(!discardCoord.recordAnnouncement(version: "4.1.0", at: at, pairingState: .unavailable))
        discardCoord.discardAllPending()
        #expect(discardCoord.lastHandledAnnouncedVersion == "4.1.0")
        #expect(!discardCoord.reconcile(pairingState: .verified(scopeB)))
        #expect(discardCoord.pendingNotices(for: .verified(scopeB)).isEmpty)
        #expect(!discardCoord.recoverInterruptedAnnouncement(
            announcedVersion: "4.1.0",
            recoverableVersion: "4.1.0",
            checkedAt: at,
            now: at,
            pairingState: .verified(scopeB)
        ))
        #expect(discardCoord.pendingNotices(for: .verified(scopeB)).isEmpty)
    }

    @Test func wirePayloadContainsExactFourFieldsAndLocaleIndependentUTC() async throws {
        let fixedDate = Date(timeIntervalSince1970: 1_765_050_607.789) // fractional seconds must be truncated
        let formatted = PendingDeviceNotice.formatUTC(fixedDate)
        #expect(formatted == "2025-12-06T19:50:07Z")
        #expect(PendingDeviceNotice.parseUTC(formatted) != nil)
        #expect(PendingDeviceNotice.parseUTC("2025-12-06T19:23:27.789Z") == nil)
        #expect(PendingDeviceNotice.parseUTC("2025-12-06T19:23:27+00:00") == nil)
        #expect(PendingDeviceNotice.parseUTC("2025-02-30T00:00:00Z") == nil)

        // Verify displayTimestamp works cleanly across non-Gregorian locales without altering wire format.
        #expect(PendingDeviceNotice.displayTimestamp(
            for: formatted,
            locale: Locale(identifier: "ar_SA"),
            timeZone: TimeZone(secondsFromGMT: 0)!
        ) != nil)
        #expect(PendingDeviceNotice.displayTimestamp(
            for: formatted,
            locale: Locale(identifier: "th_TH"),
            timeZone: TimeZone(secondsFromGMT: 0)!
        ) != nil)

        let transport = DeviceHistoryScriptedTransport()
        let coordinator = NoticeDeviceHistoryCoordinator(store: InMemoryNoticeDeviceHistoryStore())
        coordinator.recordAnnouncement(version: "5.0.0", at: fixedDate, pairingState: .verified(scopeA))
        let pending = try #require(coordinator.pendingNotices(for: .verified(scopeA)).first)

        let loop = NoticeLoop(preferences: InMemoryNoticePreferenceStore(), presenter: makeTestNoticePresenter(), transport: transport)
        loop.deviceHistory = coordinator
        loop.verifiedPairing = { .verified(scopeA) }
        loop.deviceHistoryPort = { 44123 }
        loop.port = { 44123 }
        loop.pairing = { "inst:fp" }
        loop.authorization = { .authorized }

        _ = await loop.step(sleep: false)
        let req = try #require(transport.posts.first)
        #expect(req.httpMethod == "POST")
        #expect(req.url?.host == "127.0.0.1")
        #expect(req.url?.port == 44123)
        #expect(req.url?.path == "/api/notifications/device")
        #expect(req.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(req.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(NoticeRequestBuilder.isPrepared(req))

        let json = try parseJSONObject(req.httpBody)
        #expect(Set(json.keys) == Set(["event_id", "kind", "at", "read"]))
        #expect((json["event_id"] as? String) == pending.eventID)
        #expect(NoticeID.isItem((json["event_id"] as? String) ?? ""))
        #expect((json["kind"] as? String) == "mac_update")
        #expect((json["at"] as? String) == "2025-12-06T19:50:07Z")
        let readNumber = try #require(json["read"] as? NSNumber)
        #expect(CFGetTypeID(readNumber as CFTypeRef) == CFBooleanGetTypeID())
        #expect(readNumber.boolValue == false)
        #expect(coordinator.pendingNotices(for: .verified(scopeA)).isEmpty)
    }

    @Test func fileStoreEnforcesPermissionsSymlinkCapCorruptionAndWriteFailure() async throws {
        let parent = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: parent) }
        #expect(chmod(parent.path, 0o755) == 0)

        let privateDir = parent.appendingPathComponent("notice-device-history", isDirectory: true)
        let fileURL = privateDir.appendingPathComponent("pending.json", isDirectory: false)
        let store1 = FileNoticeDeviceHistoryStore(fileURL: fileURL)
        let coord1 = NoticeDeviceHistoryCoordinator(store: store1)

        // Queue 10 distinct versions -> capped at 8 (oldest 2 evicted); duplicate same version is deduped.
        let base = Date(timeIntervalSince1970: 1_765_060_000)
        for index in 1...10 {
            coord1.recordAnnouncement(
                version: "1.0.\(index)",
                at: base.addingTimeInterval(Double(index * 60)),
                pairingState: .verified(scopeA)
            )
        }
        let queued = coord1.pendingNotices(for: .verified(scopeA))
        #expect(queued.count == 8)
        #expect(queued.first?.version == "1.0.3")
        #expect(queued.last?.version == "1.0.10")

        // Re-announcing an already-queued earlier version deduplicates on (pairing_scope, version).
        let existingFive = try #require(queued.first { $0.version == "1.0.5" })
        #expect(!coord1.recordAnnouncement(
            version: "1.0.5",
            at: base.addingTimeInterval(9999),
            pairingState: .verified(scopeA)
        ))
        #expect(coord1.pendingNotices(for: .verified(scopeA)).count == 8)
        #expect(coord1.pendingNotices(for: .verified(scopeA)).first { $0.version == "1.0.5" }?.eventID == existingFive.eventID)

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
        let coord2 = NoticeDeviceHistoryCoordinator(store: FileNoticeDeviceHistoryStore(fileURL: fileURL))
        let reloaded = coord2.pendingNotices(for: .verified(scopeA))
        #expect(reloaded.count == 8)
        #expect(reloaded[0].eventID == targetID)
        #expect(reloaded[0].at == queued[0].at)
        #expect(reloaded[0].read == true)
        #expect(reloaded[1].read == false)

        // Symlink refusal (load fails closed; save throws symlinkRefused).
        let decoy = parent.appendingPathComponent("decoy.json")
        try Data("{}".utf8).write(to: decoy)
        let symDir = parent.appendingPathComponent("sym-case", isDirectory: true)
        try FileManager.default.createDirectory(at: symDir, withIntermediateDirectories: true)
        let symFile = symDir.appendingPathComponent("pending.json")
        #expect(symlink(decoy.path, symFile.path) == 0)
        let symStore = FileNoticeDeviceHistoryStore(fileURL: symFile)
        #expect(symStore.load().pending.isEmpty)
        #expect(throws: NoticeDeviceHistoryStoreError.symlinkRefused) {
            try symStore.save(NoticeDeviceHistorySnapshot())
        }

        // Oversized (>64 KiB) and corrupt JSON fail closed without crashing.
        let badFile = parent.appendingPathComponent("bad-case/pending.json")
        try FileManager.default.createDirectory(at: badFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: 65 * 1024).write(to: badFile)
        #expect(FileNoticeDeviceHistoryStore(fileURL: badFile).load().pending.isEmpty)
        try Data("{not-valid-json".utf8).write(to: badFile)
        #expect(FileNoticeDeviceHistoryStore(fileURL: badFile).load().pending.isEmpty)

        // Disk-write failure fails closed: lastHandledAnnouncedVersion stays unwritten, and local OS alerts still post.
        let failingStore = FailingNoticeDeviceHistoryStore()
        failingStore.failSavesWith = DeviceHistorySaveFailure()
        let failingCoord = NoticeDeviceHistoryCoordinator(store: failingStore)
        let notifier = DeviceHistoryTestNotifier()
        let announcer = UpdateNotificationAnnouncer(
            notifier: notifier,
            onAnnounce: { version in
                _ = failingCoord.recordAnnouncement(version: version, at: base, pairingState: .verified(scopeA))
            }
        )
        announcer.announce(version: "9.0.0")
        let posts = await notifier.waitForPosts(1)
        #expect(posts.count == 1)
        #expect(failingCoord.lastHandledAnnouncedVersion == nil)
        #expect(failingCoord.pendingNotices(for: .verified(scopeA)).isEmpty)
        // Once disk recovers, crash recovery can persist cleanly.
        failingStore.failSavesWith = nil
        #expect(failingCoord.recoverInterruptedAnnouncement(
            announcedVersion: "9.0.0",
            recoverableVersion: "9.0.0",
            checkedAt: base,
            now: base,
            pairingState: .verified(scopeA)
        ))
        #expect(failingCoord.pendingNotices(for: .verified(scopeA)).count == 1)
    }

    @Test func retryBackoffApiOnlyWakeupAndStatusClassification() async throws {
        let transport = DeviceHistoryScriptedTransport()
        transport.getRoutes["/api/notifications"] = NoticeHTTPResult(
            status: 200,
            body: Data(#"{"protocol_version":1,"generation":"g1","revision":1,"items":[]}"#.utf8),
            failed: false
        )
        transport.getRoutes["/app/notifications/ready.json"] = NoticeHTTPResult(
            status: 404,
            body: Data(),
            failed: false
        )
        // 1: transport failure -> 30s; 2: malformed 200 (uppercase id) -> 60s;
        // 3: 500 -> 120s; 4: 429 -> 300s; 5: 200 valid id -> settled!
        transport.postQueue = [
            NoticeHTTPResult(status: 0, body: Data(), failed: true),
            NoticeHTTPResult(status: 200, body: Data(#"{"id":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"}"#.utf8), failed: false),
            NoticeHTTPResult(status: 500, body: Data(), failed: false),
            NoticeHTTPResult(status: 429, body: Data(), failed: false),
            NoticeHTTPResult(status: 200, body: Data(#"{"id":"\#(acceptedID1)"}"#.utf8), failed: false),
        ]

        let coordinator = NoticeDeviceHistoryCoordinator(store: InMemoryNoticeDeviceHistoryStore())
        var fakeNow = Date(timeIntervalSince1970: 1_765_070_000)
        coordinator.recordAnnouncement(version: "6.0.0", at: fakeNow, pairingState: .verified(scopeA))
        let original = try #require(coordinator.pendingNotices(for: .verified(scopeA)).first)

        var waits: [Duration] = []
        let loop = NoticeLoop(preferences: InMemoryNoticePreferenceStore(), presenter: makeTestNoticePresenter(), transport: transport)
        loop.deviceHistory = coordinator
        loop.verifiedPairing = { .verified(scopeA) }
        loop.deviceHistoryPort = { 44123 }
        loop.port = { 44123 }
        loop.pairing = { "inst:fp" }
        loop.authorization = { .authorized }
        loop.deviceHistoryNow = { fakeNow }
        loop.wait = { duration in
            waits.append(duration)
            let secs = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
            fakeNow = fakeNow.addingTimeInterval(secs)
        }

        // Run real spawnLoop() on .apiOnly and verify cooldown retries actually fire and then park without spinning!
        loop.start()
        for _ in 0..<80 where !coordinator.pendingNotices(for: .verified(scopeA)).isEmpty {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        try? await Task.sleep(nanoseconds: 30_000_000)
        let settledPosts = transport.posts.count
        let settledWaits = waits.count
        try? await Task.sleep(nanoseconds: 40_000_000)
        loop.stop()

        #expect(loop.engine.support == .apiOnly)
        #expect(coordinator.pendingNotices(for: .verified(scopeA)).isEmpty)
        #expect(settledPosts == 5)
        #expect(transport.posts.count == settledPosts) // parked cleanly, zero spin
        #expect(waits.count == settledWaits)
        #expect(waits == [.seconds(30), .seconds(60), .seconds(120), .seconds(300)])

        // Every retry carried the exact same event_id and at.
        for request in transport.posts {
            let body = try parseJSONObject(request.httpBody)
            #expect((body["event_id"] as? String) == original.eventID)
            #expect((body["at"] as? String) == original.at)
        }

        // Verify 410 settles, 409 removes single conflicted entry without head-of-line blocking newer entry,
        // 400 pauses blocked without spinning, and 401/403/423 unblock on .ready snapshot.
        let t2 = DeviceHistoryScriptedTransport()
        let c2 = NoticeDeviceHistoryCoordinator(store: InMemoryNoticeDeviceHistoryStore())
        c2.recordAnnouncement(version: "6.1.0", at: fakeNow, pairingState: .verified(scopeA))
        c2.recordAnnouncement(version: "6.2.0", at: fakeNow, pairingState: .verified(scopeA))
        c2.recordAnnouncement(version: "6.3.0", at: fakeNow, pairingState: .verified(scopeA))
        t2.postQueue = [
            NoticeHTTPResult(status: 409, body: Data(), failed: false), // removes 6.1.0, continues to 6.2.0
            NoticeHTTPResult(status: 410, body: Data(), failed: false), // removes 6.2.0, continues to 6.3.0
            NoticeHTTPResult(status: 423, body: Data(), failed: false), // pauses 6.3.0 auth-blocked
            NoticeHTTPResult(status: 200, body: Data(#"{"id":"\#(acceptedID2)"}"#.utf8), failed: false),
        ]
        t2.getRoutes["/api/notifications"] = NoticeHTTPResult(
            status: 200,
            body: Data(#"{"protocol_version":1,"generation":"g1","revision":2,"items":[]}"#.utf8),
            failed: false
        )
        t2.getRoutes["/app/notifications/ready.json"] = NoticeHTTPResult(
            status: 200,
            body: Data(#"{"protocol_version":1}"#.utf8),
            failed: false
        )

        let loop2 = NoticeLoop(preferences: InMemoryNoticePreferenceStore(), presenter: makeTestNoticePresenter(), transport: t2)
        loop2.deviceHistory = c2
        loop2.verifiedPairing = { .verified(scopeA) }
        loop2.deviceHistoryPort = { 44123 }
        loop2.port = { 44123 }
        loop2.pairing = { "inst:fp" }
        loop2.authorization = { .authorized }

        // Step 1: 409 clears 6.1.0, 410 clears 6.2.0, 423 auth-blocks 6.3.0; then probe gets .ready -> clears authBlocked!
        _ = await loop2.step(sleep: false)
        #expect(t2.posts.count == 3)
        #expect(c2.pendingNotices(for: .verified(scopeA)).map(\.version) == ["6.3.0"])
        #expect(loop2.engine.support == .ready)
        #expect(!loop2.deviceHistoryAuthBlocked)

        // Step 2: 6.3.0 now flushes and settles on 200.
        _ = await loop2.step(sleep: false)
        #expect(t2.posts.count == 4)
        #expect(c2.pendingNotices(for: .verified(scopeA)).isEmpty)

        // Permanent 400 pauses without spinning.
        let c3 = NoticeDeviceHistoryCoordinator(store: InMemoryNoticeDeviceHistoryStore())
        c3.recordAnnouncement(version: "6.4.0", at: fakeNow, pairingState: .verified(scopeA))
        let t3 = DeviceHistoryScriptedTransport()
        t3.postQueue = [NoticeHTTPResult(status: 400, body: Data(), failed: false)]
        let loop3 = NoticeLoop(preferences: InMemoryNoticePreferenceStore(), presenter: makeTestNoticePresenter(), transport: t3)
        loop3.deviceHistory = c3
        loop3.verifiedPairing = { .verified(scopeA) }
        loop3.deviceHistoryPort = { 44123 }
        loop3.port = { 44123 }
        loop3.pairing = { "inst:fp" }
        _ = await loop3.step(sleep: false)
        _ = await loop3.step(sleep: false)
        #expect(t3.posts.count == 1)
        #expect(loop3.deviceHistoryUnsupported)
        #expect(!loop3.engine.backoff)
        #expect(c3.pendingNotices(for: .verified(scopeA)).count == 1)
    }

    @Test func olderJournals404And405PreserveLiveReadyNoticesAndRetryCleanly() async throws {
        for status in [404, 405] {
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
            transport.getRoutes["/api/notifications/changes"] = NoticeHTTPResult(
                status: 200,
                body: Data(#"{"protocol_version":1,"generation":"g1","revision":5,"reset":false,"items":[]}"#.utf8),
                failed: false
            )
            transport.postQueue = [
                NoticeHTTPResult(status: status, body: Data(), failed: false),
                NoticeHTTPResult(status: 200, body: Data(#"{"id":"\#(acceptedID3)"}"#.utf8), failed: false),
            ]

            let coordinator = NoticeDeviceHistoryCoordinator(store: InMemoryNoticeDeviceHistoryStore())
            coordinator.recordAnnouncement(
                version: "7.0.0",
                at: Date(timeIntervalSince1970: 1_765_080_000),
                pairingState: .verified(scopeA)
            )
            let loop = NoticeLoop(preferences: InMemoryNoticePreferenceStore(), presenter: makeTestNoticePresenter(), transport: transport)
            loop.deviceHistory = coordinator
            loop.verifiedPairing = { .verified(scopeA) }
            loop.deviceHistoryPort = { 44123 }
            loop.port = { 44123 }
            loop.pairing = { "inst:fp" }
            loop.authorization = { .authorized }

            _ = await loop.step(sleep: false)
            #expect(transport.posts.count == 1)
            #expect(loop.deviceHistoryUnsupported)
            #expect(loop.deviceHistoryNeedsRetry)
            #expect(!loop.engine.backoff)
            #expect(loop.engine.support == .ready)
            #expect(coordinator.pendingNotices(for: .verified(scopeA)).count == 1)

            // Subsequent steps keep live /changes running and send ZERO repeated device POSTs.
            _ = await loop.step(sleep: false)
            _ = await loop.step(sleep: false)
            #expect(transport.posts.count == 1)
            #expect(transport.getPaths.contains("/api/notifications/changes"))

            // Explicit retry() or routeOrPairingChanged() clears the hold and flushes cleanly.
            if status == 404 {
                loop.routeOrPairingChanged()
            } else {
                loop.retry()
            }
            #expect(!loop.deviceHistoryUnsupported)
            _ = await loop.step(sleep: false)
            #expect(transport.posts.count == 2)
            #expect(coordinator.pendingNotices(for: .verified(scopeA)).isEmpty)
        }
    }

    @Test func realLoopbackNoticeTransportRefusesRedirectsWithZeroFollowUps() async throws {
        for statusCode in [302, 307] {
            let redirectTarget = statusCode == 302
                ? "https://off-channel.example/steal"
                : "http://127.0.0.1:9998/other"
            DeviceHistoryRedirectURLProtocol.configure(statusCode: statusCode, location: redirectTarget)
            let config = BoundedLoopbackClient.makeSessionConfiguration(
                additionalProtocolClasses: [DeviceHistoryRedirectURLProtocol.self]
            )
            let session = BoundedLoopbackClient.makeSession(configuration: config)
            let transport = LoopbackNoticeTransport(session: session)

            let coordinator = NoticeDeviceHistoryCoordinator(store: InMemoryNoticeDeviceHistoryStore())
            coordinator.recordAnnouncement(
                version: "7.5.0",
                at: Date(timeIntervalSince1970: 1_765_085_000),
                pairingState: .verified(scopeA)
            )
            let loop = NoticeLoop(preferences: InMemoryNoticePreferenceStore(), presenter: makeTestNoticePresenter(), transport: transport)
            loop.deviceHistory = coordinator
            loop.verifiedPairing = { .verified(scopeA) }
            loop.deviceHistoryPort = { 44123 }
            loop.port = { nil }
            loop.pairing = { "inst:fp" }

            _ = await loop.step(sleep: false)
            #expect(DeviceHistoryRedirectURLProtocol.requests.count == 1)
            #expect(DeviceHistoryRedirectURLProtocol.requests.first?.url?.absoluteString == "http://127.0.0.1:44123/api/notifications/device")
            #expect(loop.deviceHistoryUnsupported)
            #expect(coordinator.pendingNotices(for: .verified(scopeA)).count == 1)
        }
    }

    @Test func pairingSafePortUnpairReplacementStaleGenerationAndMidFlightRead() async throws {
        // 1. Stale localPort during reevaluatePairing (sourcePort == nil) sends ZERO device POSTs.
        let portTransport = DeviceHistoryScriptedTransport()
        let portCoord = NoticeDeviceHistoryCoordinator(store: InMemoryNoticeDeviceHistoryStore())
        portCoord.recordAnnouncement(
            version: "8.0.0",
            at: Date(timeIntervalSince1970: 1_765_090_000),
            pairingState: .verified(scopeA)
        )
        let portLoop = NoticeLoop(preferences: InMemoryNoticePreferenceStore(), presenter: makeTestNoticePresenter(), transport: portTransport)
        portLoop.deviceHistory = portCoord
        portLoop.verifiedPairing = { .verified(scopeA) }
        portLoop.port = { 44123 }
        portLoop.deviceHistoryPort = { nil }
        portLoop.pairing = { "inst:fp" }
        _ = await portLoop.step(sleep: false)
        #expect(portTransport.posts.isEmpty)
        #expect(portCoord.pendingNotices(for: .verified(scopeA)).count == 1)

        // 2. Confirmed unpair and replacement discard pairing A's pending records and never POST to pairing B.
        let unpairTransport = DeviceHistoryScriptedTransport()
        let unpairCoord = NoticeDeviceHistoryCoordinator(store: InMemoryNoticeDeviceHistoryStore())
        unpairCoord.recordAnnouncement(
            version: "8.1.0",
            at: Date(timeIntervalSince1970: 1_765_091_000),
            pairingState: .verified(scopeA)
        )
        // Transient .unavailable keeps pending intact.
        _ = unpairCoord.reconcile(pairingState: .unavailable)
        #expect(unpairCoord.pendingNotices(for: .verified(scopeA)).count == 1)
        // Unpair clears pending while preserving lastHandledAnnouncedVersion.
        _ = unpairCoord.reconcile(pairingState: .unpaired)
        #expect(unpairCoord.pendingNotices(for: .verified(scopeA)).isEmpty)
        #expect(unpairCoord.lastHandledAnnouncedVersion == "8.1.0")
        // Pairing B with same version available sends zero POSTs.
        let unpairLoop = NoticeLoop(preferences: InMemoryNoticePreferenceStore(), presenter: makeTestNoticePresenter(), transport: unpairTransport)
        unpairLoop.deviceHistory = unpairCoord
        unpairLoop.verifiedPairing = { .verified(scopeB) }
        unpairLoop.deviceHistoryPort = { 44124 }
        unpairLoop.pairing = { "instB:fpB" }
        _ = await unpairLoop.step(sleep: false)
        #expect(unpairTransport.posts.isEmpty)

        // 2b. Unverified pairing discards foreign-scope pending records, sends zero POSTs,
        // and records handled version without queuing or backfilling once verified.
        let unverifiedTransport = DeviceHistoryScriptedTransport()
        let unverifiedCoord = NoticeDeviceHistoryCoordinator(store: InMemoryNoticeDeviceHistoryStore())
        unverifiedCoord.recordAnnouncement(
            version: "8.1.5",
            at: Date(timeIntervalSince1970: 1_765_091_500),
            pairingState: .verified(scopeA)
        )
        #expect(!unverifiedCoord.reconcile(pairingState: .unverified(scopeB)))
        #expect(unverifiedCoord.snapshot.pending.isEmpty)
        #expect(!unverifiedCoord.recordAnnouncement(
            version: "8.1.6",
            at: Date(timeIntervalSince1970: 1_765_091_600),
            pairingState: .unverified(scopeB)
        ))
        #expect(unverifiedCoord.lastHandledAnnouncedVersion == "8.1.6")
        #expect(unverifiedCoord.pendingNotices(for: .verified(scopeB)).isEmpty)
        unverifiedCoord.recordAnnouncement(
            version: "8.1.7",
            at: Date(timeIntervalSince1970: 1_765_091_700),
            pairingState: .verified(scopeA)
        )
        let unverifiedLoop = NoticeLoop(preferences: InMemoryNoticePreferenceStore(), presenter: makeTestNoticePresenter(), transport: unverifiedTransport)
        unverifiedLoop.deviceHistory = unverifiedCoord
        unverifiedLoop.verifiedPairing = { .unverified(scopeA) }
        unverifiedLoop.deviceHistoryPort = { 44124 }
        unverifiedLoop.pairing = { "instA:fpA" }
        _ = await unverifiedLoop.step(sleep: false)
        #expect(unverifiedTransport.posts.isEmpty)
        #expect(unverifiedCoord.pendingNotices(for: .verified(scopeA)).map(\.version) == ["8.1.7"])

        // 3. Mid-flight pairing replacement: late 200 from pairing A cannot clear pairing B's entry.
        let raceTransport = DeviceHistoryScriptedTransport()
        raceTransport.suspendNextPost = true
        let raceCoord = NoticeDeviceHistoryCoordinator(store: InMemoryNoticeDeviceHistoryStore())
        raceCoord.recordAnnouncement(
            version: "8.2.0",
            at: Date(timeIntervalSince1970: 1_765_092_000),
            pairingState: .verified(scopeA)
        )
        var currentPairing: DeviceHistoryPairingState = .verified(scopeA)
        let raceLoop = NoticeLoop(preferences: InMemoryNoticePreferenceStore(), presenter: makeTestNoticePresenter(), transport: raceTransport)
        raceLoop.deviceHistory = raceCoord
        raceLoop.verifiedPairing = { currentPairing }
        raceLoop.deviceHistoryPort = { 44125 }
        raceLoop.pairing = { "inst:fp" }

        let stepTask = Task { @MainActor in
            _ = await raceLoop.step(sleep: false)
        }
        for _ in 0..<40 where raceTransport.postContinuation == nil {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(raceTransport.posts.count == 1)
        // Switch pairing mid-flight to B and record a new announcement for B.
        currentPairing = .verified(scopeB)
        raceCoord.recordAnnouncement(
            version: "8.3.0",
            at: Date(timeIntervalSince1970: 1_765_093_000),
            pairingState: .verified(scopeB)
        )
        raceTransport.releaseSuspendedPost()
        await stepTask.value
        #expect(raceCoord.pendingNotices(for: .verified(scopeB)).map(\.version) == ["8.3.0"])

        // 4. Stale flush-generation guard: late 404 after routeOrPairingChanged() cannot poison live connection.
        let staleTransport = DeviceHistoryScriptedTransport()
        staleTransport.suspendNextPost = true
        staleTransport.postQueue = [
            NoticeHTTPResult(status: 404, body: Data(), failed: false),
            NoticeHTTPResult(status: 200, body: Data(#"{"id":"\#(acceptedID1)"}"#.utf8), failed: false),
        ]
        let staleCoord = NoticeDeviceHistoryCoordinator(store: InMemoryNoticeDeviceHistoryStore())
        staleCoord.recordAnnouncement(
            version: "8.4.0",
            at: Date(timeIntervalSince1970: 1_765_094_000),
            pairingState: .verified(scopeA)
        )
        let staleLoop = NoticeLoop(preferences: InMemoryNoticePreferenceStore(), presenter: makeTestNoticePresenter(), transport: staleTransport)
        staleLoop.deviceHistory = staleCoord
        staleLoop.verifiedPairing = { .verified(scopeA) }
        staleLoop.deviceHistoryPort = { 44126 }
        staleLoop.pairing = { "inst:fp" }

        let staleTask = Task { @MainActor in
            _ = await staleLoop.step(sleep: false)
        }
        for _ in 0..<40 where staleTransport.postContinuation == nil {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        staleLoop.routeOrPairingChanged()
        staleTransport.releaseSuspendedPost()
        await staleTask.value
        #expect(!staleLoop.deviceHistoryUnsupported)
        // Fresh step flushes cleanly with 200.
        _ = await staleLoop.step(sleep: false)
        #expect(staleCoord.pendingNotices(for: .verified(scopeA)).isEmpty)

        // 5. Mid-flight markRead:
        // (a) on 500 failure, read == true survives on disk and goes out on retry.
        let readFailTransport = DeviceHistoryScriptedTransport()
        readFailTransport.suspendNextPost = true
        readFailTransport.postQueue = [
            NoticeHTTPResult(status: 500, body: Data(), failed: false),
            NoticeHTTPResult(status: 200, body: Data(#"{"id":"\#(acceptedID1)"}"#.utf8), failed: false),
        ]
        let readFailCoord = NoticeDeviceHistoryCoordinator(store: InMemoryNoticeDeviceHistoryStore())
        readFailCoord.recordAnnouncement(
            version: "8.5.0",
            at: Date(timeIntervalSince1970: 1_765_095_000),
            pairingState: .verified(scopeA)
        )
        let readFailID = try #require(readFailCoord.pendingNotices(for: .verified(scopeA)).first?.eventID)
        var readNow = Date(timeIntervalSince1970: 1_765_095_000)
        let readFailLoop = NoticeLoop(preferences: InMemoryNoticePreferenceStore(), presenter: makeTestNoticePresenter(), transport: readFailTransport)
        readFailLoop.deviceHistory = readFailCoord
        readFailLoop.verifiedPairing = { .verified(scopeA) }
        readFailLoop.deviceHistoryPort = { 44127 }
        readFailLoop.pairing = { "inst:fp" }
        readFailLoop.deviceHistoryNow = { readNow }

        let failTask = Task { @MainActor in _ = await readFailLoop.step(sleep: false) }
        for _ in 0..<40 where readFailTransport.postContinuation == nil {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(readFailCoord.markRead(eventID: readFailID, pairingState: .verified(scopeA)))
        readFailTransport.releaseSuspendedPost()
        await failTask.value
        #expect(readFailCoord.pendingNotices(for: .verified(scopeA)).first?.read == true)
        readNow = readNow.addingTimeInterval(31)
        _ = await readFailLoop.step(sleep: false)
        #expect(readFailTransport.posts.count == 2)
        let retryBody = try parseJSONObject(readFailTransport.posts[1].httpBody)
        #expect((retryBody["read"] as? Bool) == true)
        #expect(readFailCoord.pendingNotices(for: .verified(scopeA)).isEmpty)

        // (b) on 200 while markRead happened mid-flight, sends ONE follow-up idempotent read:true promotion POST.
        let readPromoteTransport = DeviceHistoryScriptedTransport()
        readPromoteTransport.suspendNextPost = true
        readPromoteTransport.postQueue = [
            NoticeHTTPResult(status: 200, body: Data(#"{"id":"\#(acceptedID1)"}"#.utf8), failed: false),
            NoticeHTTPResult(status: 200, body: Data(#"{"id":"\#(acceptedID1)"}"#.utf8), failed: false),
        ]
        let readPromoteCoord = NoticeDeviceHistoryCoordinator(store: InMemoryNoticeDeviceHistoryStore())
        readPromoteCoord.recordAnnouncement(
            version: "8.6.0",
            at: Date(timeIntervalSince1970: 1_765_096_000),
            pairingState: .verified(scopeA)
        )
        let promoteID = try #require(readPromoteCoord.pendingNotices(for: .verified(scopeA)).first?.eventID)
        let readPromoteLoop = NoticeLoop(preferences: InMemoryNoticePreferenceStore(), presenter: makeTestNoticePresenter(), transport: readPromoteTransport)
        readPromoteLoop.deviceHistory = readPromoteCoord
        readPromoteLoop.verifiedPairing = { .verified(scopeA) }
        readPromoteLoop.deviceHistoryPort = { 44128 }
        readPromoteLoop.pairing = { "inst:fp" }

        let promoteTask = Task { @MainActor in _ = await readPromoteLoop.step(sleep: false) }
        for _ in 0..<40 where readPromoteTransport.postContinuation == nil {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(readPromoteCoord.markRead(eventID: promoteID, pairingState: .verified(scopeA)))
        readPromoteTransport.releaseSuspendedPost()
        await promoteTask.value
        #expect(readPromoteTransport.posts.count == 2)
        let firstPromoteBody = try parseJSONObject(readPromoteTransport.posts[0].httpBody)
        let secondPromoteBody = try parseJSONObject(readPromoteTransport.posts[1].httpBody)
        #expect((firstPromoteBody["read"] as? Bool) == false)
        #expect((secondPromoteBody["read"] as? Bool) == true)
        #expect((firstPromoteBody["event_id"] as? String) == (secondPromoteBody["event_id"] as? String))
        #expect((firstPromoteBody["at"] as? String) == (secondPromoteBody["at"] as? String))
        #expect(readPromoteCoord.pendingNotices(for: .verified(scopeA)).isEmpty)
    }

    @Test func explicitViewSemanticsExcludeOSClickAndLockedOrCoveredStates() throws {
        let stored = pairing(instanceID: "inst-view", fingerprint: "fp-view")
        let app = makeConfirmedAppState(stored: stored)
        app.recordUpdateAnnouncementForDeviceHistory(
            version: "9.1.0",
            at: Date(timeIntervalSince1970: 1_765_100_000)
        )
        app.recordUpdateAnnouncementForDeviceHistory(
            version: "9.2.0",
            at: Date(timeIntervalSince1970: 1_765_100_600)
        )
        #expect(app.unsyncedDeviceNotices.count == 2)
        let newestID = app.unsyncedDeviceNotices[0].eventID
        let olderID = app.unsyncedDeviceNotices[1].eventID

        // Existing OS notification click route stays .updates and never sets read = true.
        let updateID = UpdateNotificationIdentifier.make(version: "9.2.0")
        #expect(UserNotificationClick.route(updateID) == .updates)
        #expect(app.unsyncedDeviceNotices.allSatisfy { $0.read == false })

        // Covered or screen-locked states refuse openUnsyncedDeviceNotice.
        let loop = NoticeLoop(preferences: InMemoryNoticePreferenceStore(), presenter: makeTestNoticePresenter())
        app.wireNoticeLoop(loop)
        app.noticeLoop = loop
        loop.engine.screenLocked = true
        #expect(!app.openUnsyncedDeviceNotice(eventID: newestID))
        #expect(app.unsyncedDeviceNotices.allSatisfy { $0.read == false })

        loop.engine.screenLocked = false
        loop.engine.covered = true
        #expect(!app.openUnsyncedDeviceNotice(eventID: newestID))
        #expect(app.unsyncedDeviceNotices.allSatisfy { $0.read == false })

        // Visible, unlocked, uncovered interaction marks ONLY the specific clicked eventID read.
        loop.engine.covered = false
        #expect(app.openUnsyncedDeviceNotice(eventID: newestID))
        #expect(app.unsyncedDeviceNotices.first(where: { $0.eventID == newestID })?.read == true)
        #expect(app.unsyncedDeviceNotices.first(where: { $0.eventID == olderID })?.read == false)
    }

    @Test func appStateClearMarkAndRestartSourcesDiscardPending() async throws {
        let stored = pairing(instanceID: "inst-clear", fingerprint: "fp-clear")
        let app = makeConfirmedAppState(stored: stored)
        app.recordUpdateAnnouncementForDeviceHistory(
            version: "9.3.0",
            at: Date(timeIntervalSince1970: 1_765_110_000)
        )
        #expect(app.unsyncedDeviceNotices.count == 1)

        app.clearJournalMarkConfirmation()
        #expect(app.unsyncedDeviceNotices.isEmpty)
        #expect(app.noticeDeviceHistory.snapshot.pending.isEmpty)
        #expect(app.noticeDeviceHistory.lastHandledAnnouncedVersion == "9.3.0")

        // Re-confirm mark, queue newer version, and verify restartSourcesFirstSetup discards it too.
        let markStore = InMemoryJournalMarkConfirmationStore(
            confirmedJournal: journalMarkConfirmationIdentity(for: stored),
            settled: true
        )
        let app2 = AppState.forSnapshot(
            notificationStatus: .authorized,
            initialTunnelPairing: stored,
            journalMarkConfirmationStore: markStore
        )
        app2.recordUpdateAnnouncementForDeviceHistory(
            version: "9.4.0",
            at: Date(timeIntervalSince1970: 1_765_111_000)
        )
        #expect(app2.unsyncedDeviceNotices.count == 1)
        await app2.restartSourcesFirstSetup()
        #expect(app2.unsyncedDeviceNotices.isEmpty)
        #expect(app2.noticeDeviceHistory.snapshot.pending.isEmpty)
    }
}
