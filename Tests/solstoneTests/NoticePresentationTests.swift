// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import Foundation
import Observation
import os
import SolstoneSPL
import Testing
import UserNotifications
import WebKit
@testable import solstone

private final class ObservationCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    func increment() {
        lock.withLock { storage += 1 }
    }

    var count: Int {
        lock.withLock { storage }
    }
}

private let itemA = String(repeating: "a", count: 32)
private let itemB = String(repeating: "b", count: 32)
private let scopeA = String(repeating: "1", count: 64)
private let scopeB = String(repeating: "2", count: 64)
private let legacyKeyA = "alpha:finger"
private let legacyKeyB = "beta:finger"

@MainActor
private final class ForegroundTestWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isVisible: Bool { true }
    override var isMiniaturized: Bool { false }
}

@MainActor
private final class NoticeSink {
    var attempts: [(id: String, title: String, sound: Bool)] = []
    var pending: [String] = []
    var delivered: [String] = []
    var ownIdentifiersCalls = 0
    var accept = true
    var reject: Set<String> = []

    func presenter() -> NoticePresenter {
        NoticePresenter(
            add: { [weak self] identifier, title, sound in
                guard let self else { return false }
                self.attempts.append((identifier, title, sound))
                guard self.accept, !self.reject.contains(identifier) else { return false }
                self.pending.append(identifier)
                self.delivered.append(identifier)
                return true
            },
            removePending: { [weak self] identifiers in
                self?.pending.removeAll { identifiers.contains($0) }
            },
            removeDelivered: { [weak self] identifiers in
                self?.delivered.removeAll { identifiers.contains($0) }
            },
            ownIdentifiers: { [weak self] in
                guard let self else { return [] }
                self.ownIdentifiersCalls += 1
                return (self.pending + self.delivered).filter(NoticeIdentifier.isOwn)
            }
        )
    }
}

@MainActor
private final class ScriptedNoticeTransport: NoticeTransport {
    var routes: [String: NoticeHTTPResult] = [:]
    var queuedRoutes: [String: [NoticeHTTPResult]] = [:]
    var calls: [String] = []
    var onRequest: (@MainActor (String) async -> Void)?

    func get(_ request: URLRequest) async -> NoticeHTTPResult {
        let path = request.url?.path ?? ""
        calls.append(path)
        await onRequest?(path)
        if var queue = queuedRoutes[path], !queue.isEmpty {
            let next = queue.removeFirst()
            queuedRoutes[path] = queue
            return next
        }
        return routes[path] ?? NoticeHTTPResult(status: 500, body: Data(), failed: false)
    }

    func post(_ request: URLRequest) async -> NoticeHTTPResult {
        let path = request.url?.path ?? ""
        calls.append(path)
        await onRequest?(path)
        if var queue = queuedRoutes[path], !queue.isEmpty {
            let next = queue.removeFirst()
            queuedRoutes[path] = queue
            return next
        }
        return routes[path] ?? NoticeHTTPResult(status: 500, body: Data(), failed: false)
    }
}

private actor MutableTestNotifier: UserNotifying {
    var status: UNAuthorizationStatus
    init(status: UNAuthorizationStatus = .authorized) {
        self.status = status
    }

    func setStatus(_ next: UNAuthorizationStatus) {
        status = next
    }

    func currentAuthorizationStatus() async -> UNAuthorizationStatus { status }
    func requestAuthorization(options: UNAuthorizationOptions) async -> Bool { true }
    func post(identifier: String, title: String, body: String, sound: Bool) async {}
}

private final class OversizedPayloadURLProtocol: URLProtocol, @unchecked Sendable {
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var statusCode = 200
        var body = Data()
        var requestPaths: [String] = []
    }

    private static let state = State()

    static func configure(statusCode: Int, body: Data) {
        state.lock.withLock {
            state.statusCode = statusCode
            state.body = body
            state.requestPaths = []
        }
    }

    static var requestPaths: [String] {
        state.lock.withLock { state.requestPaths }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let (status, body) = Self.state.lock.withLock { () -> (Int, Data) in
            Self.state.requestPaths.append(request.url?.path ?? "")
            return (Self.state.statusCode, Self.state.body)
        }
        guard let url = request.url,
              let response = HTTPURLResponse(
                  url: url,
                  statusCode: status,
                  httpVersion: "HTTP/1.1",
                  headerFields: ["Content-Type": "application/json"]
              )
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@MainActor
private final class NoticeHarness {
    let store = InMemoryNoticePreferenceStore()
    let sink = NoticeSink()
    let transport = ScriptedNoticeTransport()
    let loop: NoticeLoop
    var opened: [String] = []
    var published = 0
    var pairingState: DeviceHistoryPairingState = .verified(scopeA)
    var legacyKey: String? = legacyKeyA
    var port: Int? = 44009
    var permission = NoticePermission.authorized
    var view = NoticeViewState()
    var visibleNoticeID: String?
    var fakeNow = Date(timeIntervalSince1970: 1_765_000_000)
    var waits: [Duration] = []

    init() {
        loop = NoticeLoop(preferences: store, presenter: sink.presenter(), transport: transport)
        loop.pairingState = { [weak self] in self?.pairingState ?? .unpaired }
        loop.legacyPreferenceKey = { [weak self] in self?.legacyKey }
        loop.port = { [weak self] in self?.port ?? nil }
        loop.view = { [weak self] in self?.view ?? NoticeViewState() }
        loop.authorization = { [weak self] in self?.permission ?? .notDetermined }
        loop.open = { [weak self] destination in self?.opened.append(destination.path) }
        loop.hostPublisher = { [weak self] in self?.published += 1 }
        loop.visibleNoticeID = { [weak self] in self?.visibleNoticeID }
        loop.now = { [weak self] in self?.fakeNow ?? Date() }
        loop.wait = { [weak self] duration in
            guard let self else { return }
            self.waits.append(duration)
            let secs = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
            self.fakeNow = self.fakeNow.addingTimeInterval(secs)
        }
    }

    func serveList(_ rows: [[String: Any]], revision: Int = 3, generation: String = "g1") {
        transport.routes["/api/notifications"] = jsonResult([
            "protocol_version": 1,
            "generation": generation,
            "revision": revision,
            "items": rows,
        ])
        transport.routes["/app/notifications/ready.json"] = jsonResult(["protocol_version": 1])
    }

    func serveChanges(_ items: [[String: Any]], revision: Int, generation: String = "g1", reset: Bool = false) {
        transport.routes["/api/notifications/changes"] = jsonResult([
            "protocol_version": 1,
            "generation": generation,
            "revision": revision,
            "reset": reset,
            "items": items,
        ])
    }

    func serveDetail(
        _ id: String,
        revision: Int,
        generation: String = "g1",
        read: Bool = false,
        title: String = "note",
        body: String = "body",
        state: String = "event",
        alert: Bool = true
    ) {
        transport.routes["/api/notifications/\(id)"] = jsonResult([
            "protocol_version": 1,
            "generation": generation,
            "revision": revision,
            "item": noticeRow(id, revision: revision, alert: alert, read: read, title: title, body: body, state: state),
        ])
    }
}

private func noticeRow(
    _ id: String,
    revision: Int,
    alert: Bool = false,
    read: Bool = false,
    title: String = "note",
    body: String = "body",
    state: String = "event"
) -> [String: Any] {
    [
        "id": id,
        "revision": revision,
        "state": state,
        "read": read,
        "alert": alert,
        "title": title,
        "body": body,
    ]
}

private func jsonResult(_ object: [String: Any], status: Int = 200) -> NoticeHTTPResult {
    NoticeHTTPResult(status: status, body: try! JSONSerialization.data(withJSONObject: object), failed: false)
}

private func noticeID(_ id: String, pairing: String = scopeA, generation: String = "g1") -> String {
    NoticeIdentifier.make(pairing: pairing, generation: generation, id: id)
}

private func makeItemID(_ index: Int) -> String {
    String(format: "%032x", index)
}

@MainActor
private func makeConfirmedApp(
    stored: StoredPairing,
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
        journalMarkConfirmationStore: markStore
    )
}

@Suite("Notice presentation", .serialized)
@MainActor
struct NoticePresentationTests {
    init() {
        _ = NSApplication.shared
    }

    // MARK: - 1. Vendored TSV Vector Gate & Full NoticeBridge Coverage

    @Test func sharedVectorsMatchTheBindingAndBridgeOpsFailClosed() throws {
        let url = URL(filePath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("vendor/solstone-notice-presentation/vectors/presentation.tsv")
        let text = try String(contentsOf: url, encoding: .utf8)
        var count = 0
        var seen = Set<String>()
        let named: Set<String> = [
            "snapshot_alert", "live_background", "live_foreground",
            "preference_off_outstanding", "selective_clear", "explicit_unread",
        ]
        for line in text.split(separator: "\n") {
            if line.hasPrefix("#") || line.hasPrefix("case") { continue }
            let fields = line.split(whereSeparator: \.isWhitespace).map(String.init)
            #expect(fields.count == 17, "\(line)")
            guard fields.count == 17 else { continue }
            let fact = try parseVectorFact(fields)
            let expected = NoticeDecisionResult(
                effect: try parseEffect(fields[14]),
                accept: try parseBit(fields[15]),
                remember: try parseBit(fields[16])
            )
            #expect(NoticeBridge.decide(fact) == expected, "\(fields[0])")
            if named.contains(fields[0]) { seen.insert(fields[0]) }
            count += 1
        }
        #expect(count == 44)
        #expect(seen == named)

        // Malformed raw dispatch fails closed; backoffMs never returns 0.
        let malformed = NoticeBridge.dispatchRaw(Data("{bad".utf8))
        let errObj = try #require(try JSONSerialization.jsonObject(with: malformed) as? [String: Any])
        #expect((errObj["ok"] as? Bool) == false)
        #expect(NoticeBridge.backoffMs(consecutiveErrors: 0, minMs: 2_000, maxMs: 60_000) == 2_000)
        #expect(NoticeBridge.backoffMs(consecutiveErrors: 3, minMs: 2_000, maxMs: 60_000) == 8_000)

        // Probe & parser ops.
        let lp = NoticeBridge.listProbe(
            status: 200,
            body: #"{"protocol_version":1,"generation":"g1","revision":5,"unread_total":1}"#
        )
        guard case .needsReady(let meta) = lp else {
            Issue.record("expected needsReady, got \(lp)")
            return
        }
        #expect(NoticeBridge.readyProbe(listMeta: meta, status: 200, body: #"{"protocol_version":1}"#) == .ready(meta))
        #expect(NoticeBridge.listProbe(status: 401, body: nil) == .denied)
        #expect(NoticeBridge.listProbe(status: 401, body: #"{"reason_code":"locked"}"#) == .locked)
        #expect(NoticeBridge.listProbe(status: 423, body: nil) == .locked)
        #expect(NoticeBridge.listProbe(status: 404, body: nil) == .older)
        #expect(NoticeBridge.devicePost(status: 200, body: #"{"id":"\#(itemA)"}"#) == .synced(id: itemA))
        #expect(NoticeBridge.devicePost(status: 405, body: #"{"reason_code":"read_only"}"#) == .retry)
        #expect(NoticeBridge.devicePost(status: 405, body: nil) == .olderJournal)
        #expect(NoticeBridge.devicePost(status: 400, body: nil) == .permanentDrop)

        // Round-trip non-empty NoticeBook across every macOS-used bookStep command.
        let lens = NoticeLens(permission: true, preference: true, foregroundNoticeID: nil, historyVisible: false)
        let s0 = try #require(NoticeBridge.bookStep(book: nil, command: .applyPairingChange(newScope: "s1")))
        let page = try #require(NoticeBridge.parseCollection(body: #"{"protocol_version":1,"generation":"g1","revision":5,"items":[]}"#))
        let s1 = try #require(NoticeBridge.bookStep(book: s0.book, command: .applySnapshot(page: page, lens: lens, maxDetailChecks: 8)))
        let batch = try #require(NoticeBridge.parseChanges(body: #"{"protocol_version":1,"generation":"g1","revision":6,"items":[{"id":"\#(itemA)","revision":6,"op":"upsert","alert":true}]}"#))
        let s2 = try #require(NoticeBridge.bookStep(book: s1.book, command: .applyChanges(batch: batch, lens: lens)))
        let detail = try #require(NoticeBridge.parseDetail(
            body: #"{"protocol_version":1,"generation":"g1","item":{"id":"\#(itemA)","title":"Hi","body":"There","state":"event","read":false}}"#,
            expectedID: itemA
        ))
        let s3 = try #require(NoticeBridge.bookStep(book: s2.book, command: .applyDetail(detail: detail, arrival: .live, changeAlert: true, changeRevision: 6, lens: lens)))
        #expect(s3.effect == .item(effect: .local, clearOsID: nil, shouldPost: true))
        let s4 = try #require(NoticeBridge.bookStep(book: s3.book, command: .markPosted(id: itemA, osID: "os-1", revision: 6)))
        let s5 = try #require(NoticeBridge.bookStep(book: s4.book, command: .advanceCursor(revision: 6)))
        #expect(s5.book.feedRevision == 6)
        let s6 = try #require(NoticeBridge.bookStep(book: s5.book, command: .reconcileActiveOsIds(activeOsIDs: ["os-1"])))
        #expect(s6.book.entries[itemA]?.outstanding == true)
        let s7 = try #require(NoticeBridge.bookStep(book: s6.book, command: .applyMissing(id: itemA, expectedGeneration: "g1", revision: 7, lens: lens)))
        #expect(s7.effect == .item(effect: .clear, clearOsID: "os-1", shouldPost: false))
        let offLens = NoticeLens(permission: true, preference: false, foregroundNoticeID: nil, historyVisible: false)
        let s8 = try #require(NoticeBridge.bookStep(book: s6.book, command: .applyLens(lens: offLens)))
        #expect(s8.effect == .lens(clearOsIDs: ["os-1"]))

        // Corrupt book fails closed without panicking.
        let corrupt = NoticeBook(version: 99, pairingScope: "s1", generation: "g1", feedRevision: 0, entries: [:])
        #expect(NoticeBridge.bookStep(book: corrupt, command: .advanceCursor(revision: 1)) == nil)
    }

    // MARK: - 2. @Observable Stability & Uncover Race

    @Test func steadyStateProducesZeroObservationNotificationsWhileRealChangesFire() async {
        let notifier = MutableTestNotifier(status: .authorized)
        let transport = ScriptedNoticeTransport()
        let sink = NoticeSink()
        let prefs = InMemoryNoticePreferenceStore()
        let controller = NoticeController(
            notifier: notifier,
            initialAuthorizationStatus: .authorized,
            deviceHistoryStore: InMemoryNoticeDeviceHistoryStore(),
            preferences: prefs,
            presenter: sink.presenter(),
            transport: transport
        )
        controller.pairingState = { .verified(scopeA) }
        controller.livePort = { 44010 }

        transport.routes["/api/notifications"] = jsonResult([
            "protocol_version": 1, "generation": "g1", "revision": 5, "items": [],
        ])
        transport.routes["/app/notifications/ready.json"] = jsonResult(["protocol_version": 1])
        transport.routes["/api/notifications/changes"] = jsonResult([
            "protocol_version": 1, "generation": "g1", "revision": 5, "reset": false, "items": [],
        ])

        // Positive control: setAlerts before first loop step must notify SwiftUI observers.
        let preStepNotifications = ObservationCounter()
        withObservationTracking {
            _ = controller.alertsOn
            _ = controller.door
        } onChange: {
            preStepNotifications.increment()
        }
        controller.setAlerts(true)
        #expect(preStepNotifications.count >= 1)
        #expect(controller.alertsOn == true)

        // Initial probe settles to .ready.
        await controller.loop.step(sleep: false)
        #expect(controller.door.support == .ready)

        // Steady-state empty /changes + no-op view/visibility refreshes must emit 0 notifications.
        let steadyNotifications = ObservationCounter()
        withObservationTracking {
            _ = controller.door
            _ = controller.alertsOn
            _ = controller.authorizationStatus
            _ = controller.visibleUnsyncedDeviceNotices
            _ = controller.deviceHistoryNeedsRetry
            _ = controller.loop.uiState
        } onChange: {
            steadyNotifications.increment()
        }
        await controller.loop.step(sleep: false)
        await controller.loop.step(sleep: false)
        _ = controller.noteView(open: false, visible: false, covered: false, deliverPending: false)
        _ = controller.refreshWindowVisibility(deliverPending: false)
        #expect(steadyNotifications.count == 0)

        // Real change (authorization revocation) fires >= 1 notification.
        let changeNotifications = ObservationCounter()
        withObservationTracking {
            _ = controller.door
            _ = controller.authorizationStatus
        } onChange: {
            changeNotifications.increment()
        }
        await notifier.setStatus(.denied)
        _ = await controller.refreshAuthorizationStatus()
        #expect(changeNotifications.count >= 1)
        #expect(controller.authorizationStatus == .denied)
    }

    @Test func noteCoverChangedUncoversAndDeliversPendingEvenWhileWebViewIsStillHidden() async throws {
        let controller = NoticeController(
            notifier: MutableTestNotifier(status: .authorized),
            initialAuthorizationStatus: .authorized,
            deviceHistoryStore: InMemoryNoticeDeviceHistoryStore(),
            preferences: InMemoryNoticePreferenceStore(),
            presenter: NoticeSink().presenter(),
            transport: ScriptedNoticeTransport()
        )
        let transport = controller.loop.transport as! ScriptedNoticeTransport
        transport.routes["/api/notifications"] = jsonResult([
            "protocol_version": 1, "generation": "g1", "revision": 1, "items": [],
        ])
        transport.routes["/app/notifications/ready.json"] = jsonResult(["protocol_version": 1])
        var covered = true
        var opened: [String] = []
        controller.pairingState = { .verified(scopeA) }
        controller.livePort = { 44011 }
        controller.isCovered = { covered }
        controller.isOverlayShown = { covered }
        controller.appIsActive = { true }
        controller.appIsHidden = { false }
        controller.openJournal = { opened.append($0.path) }

        await controller.loop.step(sleep: false)

        let window = ForegroundTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: JournalWebView.makeConfiguration(dataStore: .nonPersistent(), noticeController: controller))
        window.contentView = webView
        webView.isHidden = true // Simulate lagged updateNSView.
        controller.attachWebView(webView)
        defer { window.orderOut(nil) }

        let click = try #require(NoticeIdentifier.parse(noticeID(itemA)))
        controller.openNotice(click)
        #expect(opened.isEmpty) // Held while covered.

        covered = false
        // webView.isHidden is STILL true before updateNSView runs!
        _ = controller.noteCoverChanged(covered: false, deliverPending: true)
        #expect(!controller.loop.covered)
        #expect(controller.loop.host.visible)
        #expect(opened == ["/app/notifications/\(itemA)"])

        // Subsequent refreshWindowVisibility and sampledVisibleNoticeID must NOT revert covered
        // or short-circuit to nil from lagged webView.isHidden.
        _ = controller.refreshWindowVisibility(deliverPending: false)
        #expect(!controller.loop.covered)
        #expect(controller.loop.host.visible)

        webView.loadHTMLString(
            "<!doctype html><html><body><script>window.__solstoneVisibleNoticeId = function(){ return \"\(itemA)\"; };</script></body></html>",
            baseURL: URL(string: "http://127.0.0.1:44011/app/notifications/\(itemA)")
        )
        for _ in 0..<40 where webView.isLoading {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        #expect(webView.isHidden)
        #expect(await controller.sampledVisibleNoticeID() == itemA)
    }

    @Test func controllerInitDoesNotTouchNotificationCenterOrWipeColdLaunchBanners() async {
        let notifier = MutableTestNotifier(status: .authorized)
        let sink = NoticeSink()
        let existingBanner = noticeID(itemA, pairing: scopeA, generation: "g1")
        sink.delivered = [existingBanner]

        // Construction with .notDetermined must NOT touch ownIdentifiers() or remove banners.
        let controller = NoticeController(
            notifier: notifier,
            initialAuthorizationStatus: .notDetermined,
            deviceHistoryStore: InMemoryNoticeDeviceHistoryStore(),
            preferences: InMemoryNoticePreferenceStore(),
            presenter: sink.presenter(),
            transport: ScriptedNoticeTransport()
        )
        try? await Task.sleep(nanoseconds: 25_000_000)
        #expect(sink.ownIdentifiersCalls == 0)
        #expect(sink.delivered == [existingBanner])

        // Authoritative .authorized read preserves existing banners for snapshot reconciliation.
        await controller.bootstrapAuthorization()
        #expect(controller.authorizationStatus == .authorized)
        #expect(sink.ownIdentifiersCalls == 0)
        #expect(sink.delivered == [existingBanner])

        // Authoritative .denied read sweeps pre-snapshot banners ONCE without spamming on repeated steps.
        await notifier.setStatus(.denied)
        _ = await controller.refreshAuthorizationStatus()
        try? await Task.sleep(nanoseconds: 25_000_000)
        #expect(sink.delivered.isEmpty)
        let callsAfterFirstDenied = sink.ownIdentifiersCalls
        #expect(callsAfterFirstDenied == 1)
        _ = await controller.refreshAuthorizationStatus()
        _ = await controller.refreshAuthorizationStatus()
        try? await Task.sleep(nanoseconds: 25_000_000)
        #expect(sink.ownIdentifiersCalls == callsAfterFirstDenied)
    }

    @Test func stalePairingNoticeDoorFailsClosedAndOpenListRequiresMatchingPairing() async {
        let transport = ScriptedNoticeTransport()
        transport.routes["/api/notifications"] = jsonResult([
            "protocol_version": 1, "generation": "g1", "revision": 1, "items": [],
        ])
        transport.routes["/app/notifications/ready.json"] = jsonResult(["protocol_version": 1])
        let prefs = InMemoryNoticePreferenceStore()
        var currentState: DeviceHistoryPairingState = .verified(scopeA)
        var opened: [String] = []
        let controller = NoticeController(
            notifier: MutableTestNotifier(status: .authorized),
            initialAuthorizationStatus: .authorized,
            deviceHistoryStore: InMemoryNoticeDeviceHistoryStore(),
            preferences: prefs,
            presenter: NoticeSink().presenter(),
            transport: transport
        )
        controller.pairingState = { currentState }
        controller.livePort = { 44012 }
        controller.openJournal = { opened.append($0.path) }

        controller.setAlerts(true)
        await controller.loop.step(sleep: false)
        #expect(controller.door.support == .ready)
        #expect(controller.door.historyOpenEnabled)
        #expect(controller.alertsOn)

        // Switch pairing A -> B BEFORE loop.step() runs: door and alertsOn must fail closed to B!
        currentState = .verified(scopeB)
        controller.routeOrPairingChanged()
        #expect(controller.door.connected)
        #expect(controller.door.support == .unknown)
        #expect(!controller.door.historyOpenEnabled)
        #expect(!controller.alertsOn)
        controller.openHistory()
        #expect(opened.isEmpty)

        // Toggling alerts for B before step() updates uiState.preferenceOn immediately while keeping support .unknown.
        let prefNotified = ObservationCounter()
        withObservationTracking {
            _ = controller.alertsOn
            _ = controller.door
        } onChange: {
            prefNotified.increment()
        }
        controller.setAlerts(true)
        #expect(prefNotified.count >= 1)
        #expect(controller.alertsOn)
        #expect(controller.door.support == .unknown)
    }

    // MARK: - 3. Pairing Trust Unification, 2.0.97 Migration & Unpair Sweeps

    @Test func pairingTrustBlocksUnverifiedParksUnavailableAndCleansOnMarkClearAndRestart() async {
        let harness = NoticeHarness()
        harness.serveList([noticeRow(itemA, revision: 1)])
        harness.store.set(true, pairing: scopeA)

        // 1. Verified pairing runs cleanly and posts/tracks banners.
        await harness.loop.step(sleep: false)
        #expect(harness.loop.support == .ready)
        #expect(harness.transport.calls.contains("/api/notifications"))

        // Seed a real outstanding banner in both NoticeBook and NoticeSink via live /changes (revision > snapshot rev 3).
        harness.serveChanges([["id": itemA, "revision": 4, "op": "upsert", "alert": true]], revision: 4, generation: "g1")
        harness.serveDetail(itemA, revision: 4, generation: "g1", title: "Live A")
        await harness.loop.step(sleep: false)
        let osA = noticeID(itemA, pairing: scopeA, generation: "g1")
        #expect(harness.loop.book.entries[itemA]?.outstanding == true)
        #expect(harness.sink.delivered.contains(osA))

        // 2. .verified -> .unavailable parks without wiping preference, book, or banners (even with non-nil port).
        harness.pairingState = .unavailable
        #expect(harness.loop.shouldParkIdle)
        let callsBeforeUnavailable = harness.transport.calls.count
        await harness.loop.step(sleep: false)
        #expect(harness.transport.calls.count == callsBeforeUnavailable)
        #expect(harness.store.isOn(pairing: scopeA))
        #expect(harness.loop.activePairing == scopeA)
        #expect(harness.sink.delivered.contains(osA))

        // 3. .verified -> .unverified withdraws banners and clears loop state while preserving preference.
        harness.pairingState = .unverified(scopeA)
        await harness.loop.step(sleep: false)
        #expect(harness.loop.activePairing.isEmpty)
        #expect(harness.store.isOn(pairing: scopeA))
        #expect(harness.sink.delivered.isEmpty)
        #expect(harness.loop.shouldParkIdle)

        // 4. sourcePort == nil blocks polling.
        harness.pairingState = .verified(scopeA)
        harness.port = nil
        let callsWithNilPort = harness.transport.calls.count
        await harness.loop.step(sleep: false)
        #expect(harness.transport.calls.count == callsWithNilPort)
        #expect(harness.loop.shouldParkIdle)

        // 5. AppState .unverified -> .verified wakes NoticeLoop via reconcileDeviceHistoryPairing(),
        // and clearJournalMarkConfirmation() / restartSourcesFirstSetup() discard history and call routeOrPairingChanged().
        let stored = pairing(instanceID: "inst-trust", fingerprint: "fp-trust")
        let unconfirmedStore = InMemoryJournalMarkConfirmationStore(confirmedJournal: nil, settled: true)
        let app = AppState.forSnapshot(
            notificationStatus: .authorized,
            initialTunnelPairing: stored,
            journalMarkConfirmationStore: unconfirmedStore
        )
        let appTransport = ScriptedNoticeTransport()
        appTransport.routes["/api/notifications"] = jsonResult([
            "protocol_version": 1, "generation": "g1", "revision": 1, "items": [],
        ])
        appTransport.routes["/app/notifications/ready.json"] = jsonResult(["protocol_version": 1])
        appTransport.routes["/api/notifications/changes"] = jsonResult([
            "protocol_version": 1, "generation": "g1", "revision": 1, "reset": false, "items": [],
        ])
        let appLoop = NoticeLoop(preferences: InMemoryNoticePreferenceStore(), presenter: NoticeSink().presenter(), transport: appTransport)
        app.notices.replaceLoop(appLoop)
        app.notices.livePort = { 44019 }
        app.startNoticeLoop()
        defer { app.stopNoticeLoop() }
        try? await Task.sleep(nanoseconds: 30_000_000)
        // Unconfirmed mark -> .unverified -> loop stays parked with zero network probes.
        #expect(appTransport.calls.isEmpty)

        // Confirm mark and reconcile -> .unverified -> .verified wakes NoticeLoop automatically!
        unconfirmedStore.confirm(journalMarkConfirmationIdentity(for: stored))
        app.reconcileDeviceHistoryPairing()
        for _ in 0..<60 where app.notices.door.support != .ready {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(app.notices.door.support == .ready)

        // clearJournalMarkConfirmation() discards pending history AND calls routeOrPairingChanged() (waking loop to clear activePairing).
        app.recordUpdateAnnouncementForDeviceHistory(version: "2.5.0")
        await app.notices.deviceHistory.flushPendingOperations()
        #expect(app.unsyncedDeviceNotices.count == 1)
        app.clearJournalMarkConfirmation()
        await app.notices.deviceHistory.flushPendingOperations()
        for _ in 0..<60 where !app.notices.loop.activePairing.isEmpty {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(app.unsyncedDeviceNotices.isEmpty)
        #expect(app.notices.door.connected == false)
        #expect(app.notices.loop.activePairing.isEmpty)

        // restartSourcesFirstSetup() discards pending history AND notifies loop via routeOrPairingChanged().
        let app2 = makeConfirmedApp(stored: stored)
        let app2Transport = ScriptedNoticeTransport()
        app2Transport.routes["/api/notifications"] = NoticeHTTPResult(status: 404, body: Data(), failed: false)
        let app2Loop = NoticeLoop(preferences: InMemoryNoticePreferenceStore(), presenter: NoticeSink().presenter(), transport: app2Transport)
        app2.notices.replaceLoop(app2Loop)
        app2.notices.livePort = { 44019 }
        await app2Loop.step(sleep: false)
        #expect(app2Loop.support == .unsupported)
        app2.recordUpdateAnnouncementForDeviceHistory(version: "2.6.0")
        await app2.notices.deviceHistory.flushPendingOperations()
        #expect(app2.unsyncedDeviceNotices.count == 1)
        await app2.restartSourcesFirstSetup()
        await app2.notices.deviceHistory.flushPendingOperations()
        #expect(app2.unsyncedDeviceNotices.isEmpty)
        // routeOrPairingChanged() reset non-ready .unsupported back to .unknown!
        #expect(app2Loop.support == .unknown)
    }

    @Test func legacyPreferenceMigrationAndUnpairColdLaunchSweep() async {
        // (a) 2.0.97 legacyKey=true migrates to scopeA and removes legacyKey.
        let harness = NoticeHarness()
        harness.store.set(true, pairing: legacyKeyA)
        harness.loop.syncPairingPreference()
        #expect(harness.store.isOn(pairing: scopeA))
        #expect(!harness.store.isOn(pairing: legacyKeyA))
        #expect(harness.loop.uiState.preferenceOn)

        // (b) Absent legacy key stays false.
        let absentStore = InMemoryNoticePreferenceStore()
        absentStore.migrate(from: "missing:key", to: scopeA)
        #expect(!absentStore.isOn(pairing: scopeA))

        // (c) Explicit scope=false with stale legacyKey=true keeps scope=false and deletes legacyKey.
        let explicitStore = InMemoryNoticePreferenceStore()
        explicitStore.set(false, pairing: scopeA)
        explicitStore.set(true, pairing: legacyKeyA)
        explicitStore.migrate(from: legacyKeyA, to: scopeA)
        #expect(!explicitStore.isOn(pairing: scopeA))
        #expect(!explicitStore.isOn(pairing: legacyKeyA))

        // (d) Direct switch A -> B removes A's current and legacy keys so re-pairing A never resurrects them.
        harness.serveList([], revision: 1)
        await harness.loop.step(sleep: false)
        harness.store.set(true, pairing: legacyKeyA) // simulate stale legacy key
        harness.pairingState = .verified(scopeB)
        harness.legacyKey = legacyKeyB
        await harness.loop.step(sleep: false)
        #expect(!harness.store.isOn(pairing: scopeA))
        #expect(!harness.store.isOn(pairing: legacyKeyA))

        // (e) Unpair clears all preference keys so re-pairing starts false.
        harness.loop.setPreference(true, pairing: scopeB)
        #expect(harness.store.isOn(pairing: scopeB))
        harness.pairingState = .unpaired
        await harness.loop.step(sleep: false)
        #expect(!harness.store.isOn(pairing: scopeB))

        // (f) Unpaired cold launch sweeps all own banners once while sparing update notifications.
        let cold = NoticeHarness()
        cold.pairingState = .unpaired
        let staleNotice = noticeID(itemA, pairing: legacyKeyA, generation: "g0")
        let updateBanner = UpdateNotificationIdentifier.make(version: "2.9.0")
        cold.sink.delivered = [staleNotice, updateBanner]
        await cold.loop.step(sleep: false)
        #expect(!cold.sink.delivered.contains(staleNotice))
        #expect(cold.sink.delivered.contains(updateBanner))
    }

    // MARK: - 4. Cold-Launch Reconciliation, Multi-Pass Poison & Offline Sweep

    @Test func coldLaunchReconcilesPreExistingBannersMultiPassPoisonAndOfflineSweep() async {
        // 1. Cold launch with wrong-scope, wrong-gen, on-page read, off-page 404, off-page unread.
        let harness = NoticeHarness()
        harness.store.set(true, pairing: scopeA)
        let idOnPageRead = makeItemID(1)
        let idOffPageGone = makeItemID(2)
        let idOffPageUnread = makeItemID(3)
        let wrongScopeBanner = noticeID(makeItemID(9), pairing: scopeB, generation: "g1")
        let wrongGenBanner = noticeID(makeItemID(10), pairing: scopeA, generation: "g0")
        let onPageBanner = noticeID(idOnPageRead, pairing: scopeA, generation: "g1")
        let offPageGoneBanner = noticeID(idOffPageGone, pairing: scopeA, generation: "g1")
        let offPageUnreadBanner = noticeID(idOffPageUnread, pairing: scopeA, generation: "g1")
        harness.sink.delivered = [wrongScopeBanner, wrongGenBanner, onPageBanner, offPageGoneBanner, offPageUnreadBanner]

        harness.serveList([noticeRow(idOnPageRead, revision: 1, read: true)], revision: 10, generation: "g1")
        harness.transport.routes["/api/notifications/\(idOffPageGone)"] = NoticeHTTPResult(status: 404, body: Data(), failed: false)
        harness.serveDetail(idOffPageUnread, revision: 10, generation: "g1", read: false)

        await harness.loop.step(sleep: false)
        #expect(harness.loop.support == .ready)
        #expect(harness.loop.book.feedRevision == 10)
        #expect(harness.sink.delivered == [offPageUnreadBanner])

        // Re-running snapshot at same revision must NOT re-fetch already-stamped off-page unread item.
        let detailCallsBefore = harness.transport.calls.filter { $0 == "/api/notifications/\(idOffPageUnread)" }.count
        harness.loop.retry()
        await harness.loop.step(sleep: false)
        let detailCallsAfter = harness.transport.calls.filter { $0 == "/api/notifications/\(idOffPageUnread)" }.count
        #expect(detailCallsAfter == detailCallsBefore)

        // 2. Multi-pass snapshot (33 banners -> max_detail_checks = 32 -> more_detail_checks_pending == true)
        // where item #1 returns 3x malformed 200 across revision increments converges cleanly without livelock.
        let multi = NoticeHarness()
        multi.store.set(true, pairing: scopeA)
        let idPoison = makeItemID(1)
        for i in 1...33 {
            let id = makeItemID(i)
            multi.sink.delivered.append(noticeID(id, pairing: scopeA, generation: "g1"))
            if i == 1 {
                multi.transport.routes["/api/notifications/\(id)"] = NoticeHTTPResult(status: 200, body: Data("{bad".utf8), failed: false)
            } else {
                multi.serveDetail(id, revision: 10, generation: "g1", read: false)
            }
        }
        // Increment page.revision on each snapshot pass to verify poison counter is NOT reset by revision bumps.
        multi.serveList([], revision: 10, generation: "g1")
        await multi.loop.step(sleep: true) // pass 1: item #1 malformed attempt 1 -> holds cursor, schedules backoff
        #expect(multi.loop.book.feedRevision == 0)
        await multi.loop.step(sleep: true) // backoff sleep
        multi.serveList([], revision: 11, generation: "g1")
        await multi.loop.step(sleep: true) // pass 2: item #1 malformed attempt 2
        await multi.loop.step(sleep: true) // backoff sleep
        multi.serveList([], revision: 12, generation: "g1")
        await multi.loop.step(sleep: true) // pass 3: item #1 hits attempt 3 -> skipped & stamped! Still 1 remaining (#33)
        await multi.loop.step(sleep: true) // pass 4: #33 checked, #1 NOT re-queried -> converges!
        #expect(multi.loop.book.feedRevision == 12)
        // Poisoned item #1's os_id is STILL tracked so offline preference-off clears it!
        multi.loop.setPreference(false, pairing: scopeA)
        #expect(!multi.sink.delivered.contains(noticeID(idPoison, pairing: scopeA, generation: "g1")))

        // 3. Cold-launch pre-snapshot offline sweep clears BOTH current-scope and pre-upgrade 2.0.97 banners, sparing updates.
        let offlineSweep = NoticeHarness()
        offlineSweep.store.set(true, pairing: scopeA)
        let legacyBanner = noticeID(itemA, pairing: legacyKeyA, generation: "g0")
        let currentBanner = noticeID(itemB, pairing: scopeA, generation: "g1")
        let updateBanner = UpdateNotificationIdentifier.make(version: "2.9.1")
        offlineSweep.sink.delivered = [legacyBanner, currentBanner, updateBanner]
        offlineSweep.loop.setPreference(false, pairing: scopeA)
        try? await Task.sleep(nanoseconds: 25_000_000)
        #expect(offlineSweep.sink.delivered == [updateBanner])
    }

    // MARK: - 5. .locked Recovery, Exponential Backoff & Unlock Wakeups

    @Test func lockedUsesRustBackoffWithoutFlickerAndRecoversOnUnlockUncoverOrRouteChange() async {
        let harness = NoticeHarness()
        let coordinator = NoticeDeviceHistoryCoordinator(store: InMemoryNoticeDeviceHistoryStore())
        harness.loop.deviceHistory = coordinator
        harness.transport.routes["/api/notifications"] = NoticeHTTPResult(status: 423, body: Data(), failed: false)
        harness.transport.routes["/api/notifications/device"] = NoticeHTTPResult(status: 423, body: Data(), failed: false)

        // Probe 1 -> .locked + 5s feed backoff.
        await harness.loop.step(sleep: true)
        #expect(harness.loop.support == .locked)

        // Failed re-probes stay .locked with ZERO uiState notifications (no flicker) and exponential waits (5s -> 10s -> 20s).
        let flickerCount = ObservationCounter()
        withObservationTracking {
            _ = harness.loop.uiState
        } onChange: {
            flickerCount.increment()
        }
        await harness.loop.step(sleep: true) // waits 5s
        await harness.loop.step(sleep: true) // re-probe -> still 423 -> 10s
        await harness.loop.step(sleep: true) // waits 10s
        await harness.loop.step(sleep: true) // re-probe -> still 423 -> 20s
        await harness.loop.step(sleep: true) // waits 20s
        #expect(flickerCount.count == 0)
        #expect(harness.waits == [.seconds(5), .seconds(10), .seconds(20)])

        // Queue a pending device notice so device POST hits 423 (setting deviceHistoryNextRetryAt)
        // right before the journal unlocks -> .locked -> .ready recovery clears deviceHistoryNextRetryAt!
        coordinator.recordAnnouncement(version: "5.0.0", at: harness.fakeNow, pairingState: .verified(scopeA))
        await coordinator.flushPendingOperations()
        harness.serveList([], revision: 4, generation: "g1")
        await harness.loop.step(sleep: true) // device POST hits 423 -> sets backoff, then probe gets 200 -> .ready clears it!
        #expect(harness.loop.support == .ready)
        #expect(harness.loop.deviceHistoryNextRetryAt == nil)

        // Re-enter .locked (401 with locked reason_code) + deviceHistory backoff -> screen unlock resets both.
        harness.transport.routes["/api/notifications/changes"] = NoticeHTTPResult(
            status: 401,
            body: Data(#"{"reason_code":"journal_locked"}"#.utf8),
            failed: false
        )
        await harness.loop.step(sleep: false)
        #expect(harness.loop.support == .locked)
        #expect(harness.loop.deviceHistoryNextRetryAt != nil)
        harness.loop.setScreenLocked(true)
        harness.loop.setScreenLocked(false)
        #expect(harness.loop.support == .unknown)
        #expect(harness.loop.deviceHistoryNextRetryAt == nil)

        // Re-enter .locked -> dashboard uncover (covered: true -> false) resets both!
        harness.transport.routes["/api/notifications"] = NoticeHTTPResult(status: 423, body: Data(), failed: false)
        await harness.loop.step(sleep: false)
        #expect(harness.loop.support == .locked)
        #expect(harness.loop.deviceHistoryNextRetryAt != nil)
        _ = harness.loop.updateView(NoticeViewState(open: true, visible: false, covered: true), deliverPending: false)
        _ = harness.loop.updateView(NoticeViewState(open: true, visible: true, covered: false), deliverPending: false)
        #expect(harness.loop.support == .unknown)
        #expect(harness.loop.deviceHistoryNextRetryAt == nil)

        // Re-enter .locked -> routeOrPairingChanged() resets both!
        await harness.loop.step(sleep: false)
        #expect(harness.loop.support == .locked)
        #expect(harness.loop.deviceHistoryNextRetryAt != nil)
        harness.loop.routeOrPairingChanged()
        #expect(harness.loop.support == .unknown)
        #expect(harness.loop.deviceHistoryNextRetryAt == nil)
    }

    // MARK: - 6. /changes Errors, Poisoned detail(), Live Auth Check & Fast-Empty

    @Test func changesMixedBatchPoisonSkipMalformedChangesPostReject401LiveAuthAndGenReset() async {
        let harness = NoticeHarness()
        harness.store.set(true, pairing: scopeA)
        harness.serveList([], revision: 1, generation: "g1")
        await harness.loop.step(sleep: false)
        #expect(harness.loop.support == .ready)

        // 1. Malformed 200 on /changes backs off without flipping support to .unsupported.
        harness.transport.routes["/api/notifications/changes"] = NoticeHTTPResult(status: 200, body: Data("not json".utf8), failed: false)
        await harness.loop.step(sleep: false)
        #expect(harness.loop.support == .ready)
        await harness.loop.step(sleep: true) // consumes 2s backoff
        #expect(harness.waits.last == .seconds(2))

        // 2. Mixed batch [malformed detail A, valid detail B]: holds cursor AND backs off (4s, 8s continuing from
        // consecutiveErrors=1 above, NOT reset to 0 by valid itemB); on 3rd attempt skips poisoned detail A so cursor advances!
        harness.serveChanges([
            ["id": itemA, "revision": 2, "op": "upsert", "alert": true],
            ["id": itemB, "revision": 3, "op": "upsert", "alert": true],
        ], revision: 3, generation: "g1")
        harness.transport.routes["/api/notifications/\(itemA)"] = NoticeHTTPResult(status: 200, body: Data("{bad".utf8), failed: false)
        harness.serveDetail(itemB, revision: 3, generation: "g1", title: "B")

        harness.waits.removeAll()
        await harness.loop.step(sleep: true) // attempt 1 -> holdCursor (consecutiveErrors=2 -> 4s)
        #expect(harness.loop.book.feedRevision == 1)
        await harness.loop.step(sleep: true) // waits 4s
        await harness.loop.step(sleep: true) // attempt 2 -> holdCursor (consecutiveErrors=3 -> 8s, NOT reset by valid itemB!)
        #expect(harness.loop.book.feedRevision == 1)
        await harness.loop.step(sleep: true) // waits 8s
        await harness.loop.step(sleep: true) // attempt 3 -> skips itemA, advances cursor to 3 and resets consecutiveErrors=0!
        #expect(harness.loop.book.feedRevision == 3)
        #expect(harness.waits == [.seconds(4), .seconds(8)])
        #expect(harness.sink.delivered.contains(noticeID(itemB)))

        // 3. presenter.post returning false skips mark_posted, holds cursor, and backs off starting fresh at 2s.
        let itemC = makeItemID(30)
        harness.serveChanges([["id": itemC, "revision": 4, "op": "upsert", "alert": true]], revision: 4, generation: "g1")
        harness.serveDetail(itemC, revision: 4, generation: "g1", title: "C")
        harness.sink.accept = false
        harness.waits.removeAll()
        await harness.loop.step(sleep: false)
        #expect(harness.loop.book.feedRevision == 3)
        #expect(harness.loop.book.entries[itemC]?.outstanding != true)
        await harness.loop.step(sleep: true) // consume backoff (2s proves reset after batch 2 succeeded)
        #expect(harness.waits == [.seconds(2)])
        harness.sink.accept = true
        await harness.loop.step(sleep: false)
        #expect(harness.loop.book.feedRevision == 4)
        #expect(harness.loop.book.entries[itemC]?.outstanding == true)

        // 4. Fast-empty /changes (< 250ms) applies 1s pacing.
        harness.serveChanges([], revision: 4, generation: "g1")
        harness.waits.removeAll()
        await harness.loop.step(sleep: true)
        #expect(harness.waits == [.seconds(1)])

        // 5. Permission revoked mid-long-poll blocks presenter.post.
        let itemD = makeItemID(31)
        let attemptsBefore = harness.sink.attempts.count
        harness.serveChanges([["id": itemD, "revision": 5, "op": "upsert", "alert": true]], revision: 5, generation: "g1")
        harness.serveDetail(itemD, revision: 5, generation: "g1", title: "D")
        harness.transport.onRequest = { path in
            if path == "/api/notifications/\(itemD)" {
                harness.permission = .denied
            }
        }
        await harness.loop.step(sleep: false)
        harness.transport.onRequest = nil
        #expect(harness.sink.attempts.count == attemptsBefore)
        #expect(harness.sink.delivered.isEmpty) // apply_lens also cleared existing banners

        // 6. Generation mismatch clears pendingOpen and host intent/id.
        harness.permission = .authorized
        harness.loop.openClicked(NoticeIdentifier.Click(scope: NoticeIdentifier.scope(for: scopeA), generation: "g1", id: itemB))
        #expect(harness.loop.pendingOpen != nil)
        harness.serveChanges([], revision: 1, generation: "g2")
        await harness.loop.step(sleep: false)
        #expect(harness.loop.pendingOpen == nil)
        #expect(harness.loop.host.intent == nil)
        #expect(harness.loop.host.id == nil)

        // 7. 401 without locked reason_code maps to .journalDenied.
        harness.serveList([], revision: 1, generation: "g2")
        await harness.loop.step(sleep: false)
        harness.transport.routes["/api/notifications/changes"] = NoticeHTTPResult(status: 401, body: Data(), failed: false)
        await harness.loop.step(sleep: false)
        #expect(harness.loop.support == .journalDenied)
    }

    // MARK: - 7. Real LoopbackNoticeTransport Oversized Truncation

    @Test func realLoopbackNoticeTransportPreservesStatusAndTruncatesOversizedResponses() async {
        let config = BoundedLoopbackClient.makeSessionConfiguration(
            additionalProtocolClasses: [OversizedPayloadURLProtocol.self]
        )
        let session = BoundedLoopbackClient.makeSession(configuration: config)
        let transport = LoopbackNoticeTransport(session: session)
        let oversized = Data(repeating: 0x41, count: 70 * 1024)

        // > 64 KiB 404 probe preserves status 404 -> Older (.unsupported).
        OversizedPayloadURLProtocol.configure(statusCode: 404, body: oversized)
        let req404 = NoticeRequestBuilder.get(base: "http://127.0.0.1:44020", path: "/api/notifications?limit=50")!
        let res404 = await transport.get(req404)
        #expect(!res404.failed)
        #expect(res404.status == 404)
        #expect(res404.bodyTruncated == false) // /api/notifications cap is 256 KiB; test > 64 KiB on detail & 423 below!

        let req404Detail = NoticeRequestBuilder.get(base: "http://127.0.0.1:44020", path: "/api/notifications/\(itemA)")!
        let res404Detail = await transport.get(req404Detail)
        #expect(res404Detail.status == 404 && res404Detail.bodyTruncated)
        #expect(NoticeBridge.listProbe(status: res404Detail.httpStatusCode, body: nil, bodyTruncated: true) == .older)

        // > 64 KiB 423 preserves status 423 -> Locked.
        OversizedPayloadURLProtocol.configure(statusCode: 423, body: oversized)
        let req423 = NoticeRequestBuilder.get(base: "http://127.0.0.1:44020", path: "/api/notifications/changes?generation=g1&since=1&wait=10")!
        let res423 = await transport.get(req423)
        #expect(res423.status == 423 && res423.bodyTruncated)
        #expect(NoticeBridge.listProbe(status: res423.httpStatusCode, body: nil, bodyTruncated: true) == .locked)

        // > 64 KiB 200 detail preserves status 200 + bodyTruncated and triggers bounded 3-attempt skip in NoticeLoop!
        OversizedPayloadURLProtocol.configure(statusCode: 200, body: oversized)
        let res200 = await transport.get(req404Detail)
        #expect(!res200.failed && res200.status == 200 && res200.bodyTruncated)

        let skipHarness = NoticeHarness()
        skipHarness.store.set(true, pairing: scopeA)
        skipHarness.serveList([], revision: 1, generation: "g1")
        await skipHarness.loop.step(sleep: false)
        skipHarness.serveChanges([["id": itemA, "revision": 2, "op": "upsert", "alert": true]], revision: 2, generation: "g1")
        skipHarness.transport.routes["/api/notifications/\(itemA)"] = res200
        await skipHarness.loop.step(sleep: true) // attempt 1 -> holdCursor
        await skipHarness.loop.step(sleep: true) // backoff
        await skipHarness.loop.step(sleep: true) // attempt 2 -> holdCursor
        await skipHarness.loop.step(sleep: true) // backoff
        await skipHarness.loop.step(sleep: true) // attempt 3 -> skip & advance cursor to 2!
        #expect(skipHarness.loop.book.feedRevision == 2)
    }

    // MARK: - 8. Single Authorization SOT & Gated Test Control

    @Test func singleAuthorizationSOTClearsOnRevocationAndKeepsTestControlGatedOff() async {
        let notifier = MutableTestNotifier(status: .authorized)
        let sink = NoticeSink()
        let transport = ScriptedNoticeTransport()
        let controller = NoticeController(
            notifier: notifier,
            initialAuthorizationStatus: .authorized,
            deviceHistoryStore: InMemoryNoticeDeviceHistoryStore(),
            preferences: InMemoryNoticePreferenceStore(),
            presenter: sink.presenter(),
            transport: transport
        )
        controller.pairingState = { .verified(scopeA) }
        controller.livePort = { 44030 }
        controller.setAlerts(true)

        transport.routes["/api/notifications"] = jsonResult(["protocol_version": 1, "generation": "g1", "revision": 1, "items": []])
        transport.routes["/app/notifications/ready.json"] = jsonResult(["protocol_version": 1])
        await controller.loop.step(sleep: false)
        #expect(controller.door.support == .ready)
        #expect(!controller.testControlEnabled)
        #expect(!controller.testControlVisible)

        // Enabling testControlEnabled allows sendTest() through the same authorization SOT.
        controller.testControlEnabled = true
        #expect(controller.testControlVisible)
        transport.routes[NoticeRequestBuilder.localTestPath] = jsonResult(["v": 1, "requested": true, "id": itemA])
        controller.sendTest()
        for _ in 0..<40 where !controller.testRequested {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(controller.testRequested)
        #expect(sink.delivered.contains(noticeID(itemA, pairing: scopeA, generation: "g1")))

        // Revoking OS permission via refreshAuthorizationStatus clears outstanding banners offline immediately.
        await notifier.setStatus(.denied)
        _ = await controller.refreshAuthorizationStatus()
        #expect(controller.authorizationStatus == .denied)
        #expect(controller.door.authorization == .denied)
        #expect(sink.delivered.isEmpty)
    }

    // MARK: - 9. NoticeWebBridge Security, Cold Ready, Null Selection & No Reload Replay

    @Test func noticeWebBridgeDeduplicatesScriptEnforcesOriginRefreshesOnColdReadyAndNeverReplays() async throws {
        let controller = NoticeController(
            notifier: MutableTestNotifier(status: .authorized),
            initialAuthorizationStatus: .authorized,
            deviceHistoryStore: InMemoryNoticeDeviceHistoryStore(),
            preferences: InMemoryNoticePreferenceStore(),
            presenter: NoticeSink().presenter(),
            transport: ScriptedNoticeTransport()
        )
        let transport = controller.loop.transport as! ScriptedNoticeTransport
        transport.routes["/api/notifications"] = jsonResult(["protocol_version": 1, "generation": "g1", "revision": 1, "items": []])
        transport.routes["/app/notifications/ready.json"] = jsonResult(["protocol_version": 1])
        var livePort: Int? = 44040
        var covered = false
        controller.pairingState = { .verified(scopeA) }
        controller.livePort = { livePort }
        controller.isCovered = { covered }
        controller.appIsActive = { true }
        controller.appIsHidden = { false }
        await controller.loop.step(sleep: false)

        // 1. Deduplicated static document-start WKUserScript even when importHost == nil,
        // and publishNoticeHost never strips unrelated userScripts.
        let config = JournalWebView.makeConfiguration(dataStore: .nonPersistent(), importHost: nil, noticeController: controller)
        let unrelated = WKUserScript(source: "window.__unrelated=1;", injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page)
        config.userContentController.addUserScript(unrelated)
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 320, height: 240), configuration: config)
        controller.ensureBridgeScript(on: webView)
        controller.ensureBridgeScript(on: webView)
        let bridgeScripts = webView.configuration.userContentController.userScripts.filter {
            $0.source.contains(NoticeWebBridge.scriptMarker)
        }
        #expect(bridgeScripts.count == 1)

        // Attach before joining window (cold mount: window == nil).
        controller.attachWebView(webView)
        #expect(!controller.loop.host.visible)
        controller.publishNoticeHost()
        #expect(webView.configuration.userContentController.userScripts.contains(where: { $0.source == "window.__unrelated=1;" }))

        // Join foreground window; invalid "ready" messages (subframe/wrong-port/non-loopback/stale) are ignored,
        // and valid cold-mount "ready" refreshes visibility to true unconditionally!
        let window = ForegroundTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = webView
        defer { window.orderOut(nil) }

        let staleWebView = WKWebView(frame: .zero, configuration: JournalWebView.makeConfiguration(dataStore: .nonPersistent()))
        controller.scriptMessageHandler.handleMessage(isMainFrame: false, webView: webView, originProtocol: "http", originHost: "127.0.0.1", originPort: 44040, body: ["kind": "ready"])
        controller.scriptMessageHandler.handleMessage(isMainFrame: true, webView: webView, originProtocol: "http", originHost: "127.0.0.1", originPort: 9999, body: ["kind": "ready"])
        controller.scriptMessageHandler.handleMessage(isMainFrame: true, webView: webView, originProtocol: "http", originHost: "evil.example", originPort: 44040, body: ["kind": "ready"])
        controller.scriptMessageHandler.handleMessage(isMainFrame: true, webView: staleWebView, originProtocol: "http", originHost: "127.0.0.1", originPort: 44040, body: ["kind": "ready"])
        #expect(!controller.loop.host.visible)

        controller.scriptMessageHandler.handleMessage(
            isMainFrame: true,
            webView: webView,
            originProtocol: "http",
            originHost: "127.0.0.1",
            originPort: 44040,
            body: ["kind": "ready"]
        )
        #expect(controller.loop.host.visible)

        // Arm a pending click intent.
        let click = try #require(NoticeIdentifier.parse(noticeID(itemA)))
        controller.openNotice(click)
        let intent = try #require(controller.loop.host.intent)
        #expect(controller.loop.host.visible)

        // Reject subframe, wrong port, non-loopback host, stale webView, and null/malformed selection.
        let validPayload: [String: Any] = ["kind": "selection", "intent": intent, "id": itemA]
        controller.scriptMessageHandler.handleMessage(isMainFrame: false, webView: webView, originProtocol: "http", originHost: "127.0.0.1", originPort: 44040, body: validPayload)
        controller.scriptMessageHandler.handleMessage(isMainFrame: true, webView: webView, originProtocol: "http", originHost: "127.0.0.1", originPort: 9999, body: validPayload)
        controller.scriptMessageHandler.handleMessage(isMainFrame: true, webView: webView, originProtocol: "http", originHost: "evil.example", originPort: 44040, body: validPayload)
        controller.scriptMessageHandler.handleMessage(isMainFrame: true, webView: staleWebView, originProtocol: "http", originHost: "127.0.0.1", originPort: 44040, body: validPayload)
        controller.scriptMessageHandler.handleMessage(isMainFrame: true, webView: webView, originProtocol: "http", originHost: "127.0.0.1", originPort: 44040, body: ["kind": "selection"])
        #expect(controller.loop.host.intent == intent)

        // Reject while covered, then re-consume cleanly once uncovered!
        covered = true
        _ = controller.noteCoverChanged(covered: true, deliverPending: false)
        controller.scriptMessageHandler.handleMessage(isMainFrame: true, webView: webView, originProtocol: "http", originHost: "127.0.0.1", originPort: 44040, body: validPayload)
        #expect(controller.loop.host.intent == intent)

        covered = false
        _ = controller.noteCoverChanged(covered: false, deliverPending: false)
        controller.scriptMessageHandler.handleMessage(isMainFrame: true, webView: webView, originProtocol: "http", originHost: "127.0.0.1", originPort: 44040, body: validPayload)
        #expect(controller.loop.host.intent == nil)
        #expect(controller.loop.pendingOpen == nil)

        // Same-origin reload firing "ready" never replays a consumed intent (bridge script is static & immutable).
        #expect(!NoticeWebBridge.bridgeScriptSource.contains(intent))
        controller.scriptMessageHandler.handleMessage(isMainFrame: true, webView: webView, originProtocol: "http", originHost: "127.0.0.1", originPort: 44040, body: ["kind": "ready"])
        #expect(controller.loop.host.intent == nil)

        // Real WKWebView JS -> WKScriptMessageHandler round-trip:
        // null selection does not clear pending intent; valid selection assignment invokes NoticeWebBridge and consumes it.
        controller.openNotice(click)
        let jsIntent = try #require(controller.loop.host.intent)
        webView.loadHTMLString("<!doctype html><html><body>ok</body></html>", baseURL: URL(string: "http://127.0.0.1:44040/app/notifications/"))
        for _ in 0..<40 where webView.isLoading {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        let nullCheck = try await webView.callAsyncJavaScript(
            "window.__solstoneNoticeSelection = null; return Boolean(window.\(NoticeWebBridge.scriptMarker));",
            arguments: [:],
            in: nil,
            contentWorld: .page
        ) as? Bool
        #expect(nullCheck == true)
        #expect(controller.loop.host.intent == jsIntent)

        _ = try await webView.callAsyncJavaScript(
            "window.__solstoneNoticeSelection = { intent: intentArg, id: idArg }; return true;",
            arguments: ["intentArg": jsIntent, "idArg": itemA],
            in: nil,
            contentWorld: .page
        )
        for _ in 0..<40 where controller.loop.host.intent != nil {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(controller.loop.host.intent == nil)
        #expect(controller.loop.pendingOpen == nil)

        // Verify boundedAsyncRead returns promptly and cancels timed-out reads cleanly.
        let timedOut: String? = await NoticeController.boundedAsyncRead(timeout: .milliseconds(40)) {
            try await Task.sleep(for: .seconds(10))
            return "late"
        }
        #expect(timedOut == nil)
        livePort = nil
    }

    // MARK: - Vector Helpers

    private func parseBit(_ token: String) throws -> Bool {
        switch token {
        case "0": return false
        case "1": return true
        default: throw NSError(domain: "NoticeVector", code: 1)
        }
    }

    private func parseRevision(_ token: String) throws -> NoticeRevision {
        try #require(NoticeRevision(rawValue: token))
    }

    private func parseArrival(_ token: String) throws -> NoticeArrival {
        try #require(NoticeArrival(rawValue: token))
    }

    private func parseDisposition(_ token: String) throws -> NoticeDisposition? {
        if token == "none" { return nil }
        guard let value = NoticeDisposition(rawValue: token) else {
            throw NSError(domain: "NoticeVector", code: 2)
        }
        return value
    }

    private func parseEffect(_ token: String) throws -> NoticeEffect {
        try #require(NoticeEffect(rawValue: token))
    }

    private func parseVectorFact(_ fields: [String]) throws -> NoticeFact {
        NoticeFact(
            scopeChanged: try parseBit(fields[1]),
            sameScope: try parseBit(fields[2]),
            revision: try parseRevision(fields[3]),
            arrival: try parseArrival(fields[4]),
            disposition: try parseDisposition(fields[5]),
            alert: try parseBit(fields[6]),
            read: try parseBit(fields[7]),
            explicitUnread: try parseBit(fields[8]),
            settled: try parseBit(fields[9]),
            outstanding: try parseBit(fields[10]),
            permission: try parseBit(fields[11]),
            preference: try parseBit(fields[12]),
            foreground: try parseBit(fields[13])
        )
    }
}
