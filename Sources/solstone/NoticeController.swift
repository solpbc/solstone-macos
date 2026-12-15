// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import Foundation
import Observation
import UpdateKit
import UserNotifications
import WebKit

@MainActor
final class NoticeWebBridge: NSObject, WKScriptMessageHandler {
    static let handlerName = "solstoneNoticeSelection"
    static let scriptMarker = "__solstoneNoticeBridgeInstalled"

    /// Static, immutable document-start script that observes `window.__solstoneNoticeSelection`
    /// without injecting a premature `{visible: false}` host or baking mutable tap intents.
    static let bridgeScriptSource = """
    (function(){
    if(window!==window.top)return;
    if(window.\(scriptMarker))return;
    window.\(scriptMarker)=true;
    var cur=window.__solstoneNoticeSelection||null;
    function emit(v){
    if(!v||typeof v!=="object"||typeof v.intent!=="string"||typeof v.id!=="string")return;
    try{window.webkit.messageHandlers.\(handlerName).postMessage({kind:"selection",intent:v.intent,id:v.id});}catch(_){}
    }
    try{
    Object.defineProperty(window,"__solstoneNoticeSelection",{
    configurable:true,
    get:function(){return cur;},
    set:function(v){cur=v;emit(v);}
    });
    }catch(_){}
    if(cur)emit(cur);
    try{window.webkit.messageHandlers.\(handlerName).postMessage({kind:"ready"});}catch(_){}
    })();
    """

    weak var controller: NoticeController?

    init(controller: NoticeController) {
        self.controller = controller
    }

    static func makeUserScript() -> WKUserScript {
        WKUserScript(
            source: bridgeScriptSource,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true,
            in: .page
        )
    }

    static func ensureScript(on contentController: WKUserContentController) {
        guard !contentController.userScripts.contains(where: { $0.source.contains(scriptMarker) }) else {
            return
        }
        contentController.addUserScript(makeUserScript())
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        let origin = message.frameInfo.securityOrigin
        handleMessage(
            isMainFrame: message.frameInfo.isMainFrame,
            webView: message.webView,
            originProtocol: origin.protocol,
            originHost: origin.host,
            originPort: origin.port,
            body: message.body
        )
    }

    func handleMessage(
        isMainFrame: Bool,
        webView: WKWebView?,
        originProtocol: String,
        originHost: String,
        originPort: Int,
        body: Any
    ) {
        guard isMainFrame,
              let controller,
              let webView,
              controller.matchesAttachedWebView(webView),
              let livePort = controller.livePort(),
              originProtocol == "http",
              originHost == "127.0.0.1",
              originPort == livePort,
              let payload = body as? [String: Any],
              let kind = payload["kind"] as? String
        else {
            return
        }
        switch kind {
        case "ready":
            // Recompute live window visibility before pushing host so a cold-mounted
            // webView that joined a foreground NSWindow after makeNSView never pushes
            // a stale `{visible: false}` that latches `heldReady` in notice_context.js.
            let published = controller.refreshWindowVisibility(deliverPending: false)
            if !published {
                controller.publishNoticeHost()
            }
        case "selection":
            let intent = payload["intent"] as? String
            let id = payload["id"] as? String
            controller.handleWebSelection(intent: intent, id: id)
        default:
            break
        }
    }
}

/// Owns notification authorization, `NoticeLoop`, `NoticeDeviceHistoryCoordinator`,
/// and `WKWebView` notice-host coordination outside `AppState`.
@MainActor
@Observable
final class NoticeController {
    private(set) var authorizationStatus: UNAuthorizationStatus
    private(set) var testRequested = false
    /// Keep the Settings local test button hidden on landing builds until
    /// `POST /api/notifications/test` is backed on the journal main branch.
    var testControlEnabled = false

    @ObservationIgnored let deviceHistory: NoticeDeviceHistoryCoordinator
    @ObservationIgnored var loop: NoticeLoop
    @ObservationIgnored private let notifier: any UserNotifying
    @ObservationIgnored private var notificationRequestTask: Task<Void, Never>?
    @ObservationIgnored private var testInFlight = false
    @ObservationIgnored private(set) var webView: WKWebView?
    @ObservationIgnored private var viewState = NoticeViewState()
    @ObservationIgnored private lazy var webBridge = NoticeWebBridge(controller: self)

    @ObservationIgnored var pairingState: () -> DeviceHistoryPairingState = { .unpaired }
    @ObservationIgnored var legacyPreferenceKey: () -> String? = { nil }
    @ObservationIgnored var livePort: () -> Int? = { nil }
    @ObservationIgnored var isCovered: () -> Bool = { false }
    @ObservationIgnored var isOverlayShown: () -> Bool = { false }
    @ObservationIgnored var isJournalSceneOpen: () -> Bool = { false }
    @ObservationIgnored var openJournal: (JournalWindowDestination) -> Void = { _ in }
    @ObservationIgnored var appIsActive: () -> Bool = { NSApp?.isActive ?? false }
    @ObservationIgnored var appIsHidden: () -> Bool = { NSApp?.isHidden ?? false }
    @ObservationIgnored var activateApp: () -> Void = { NSApp?.activate(ignoringOtherApps: true) }

    init(
        notifier: any UserNotifying,
        initialAuthorizationStatus: UNAuthorizationStatus = .notDetermined,
        deviceHistoryStore: any NoticeDeviceHistoryStoring,
        preferences: any NoticePreferenceStoring = UserDefaultsNoticePreferenceStore(),
        presenter: NoticePresenter? = nil,
        transport: (any NoticeTransport)? = nil
    ) {
        self.notifier = notifier
        self.authorizationStatus = initialAuthorizationStatus
        self.deviceHistory = NoticeDeviceHistoryCoordinator(store: deviceHistoryStore)
        self.loop = NoticeLoop(
            preferences: preferences,
            presenter: presenter,
            transport: transport
        )
        wireLoop(self.loop)
        self.deviceHistory.onPendingAvailable = { [weak self] in
            self?.loop.noteDeviceHistoryPending()
        }
    }

    func wireLoop(_ target: NoticeLoop) {
        target.deviceHistory = deviceHistory
        target.pairingState = { [weak self] in self?.pairingState() ?? .unpaired }
        target.legacyPreferenceKey = { [weak self] in self?.legacyPreferenceKey() }
        target.port = { [weak self] in self?.livePort() }
        target.view = { [weak self] in
            guard let self else { return NoticeViewState() }
            let covered = self.isCovered()
            if self.webView != nil {
                var state = self.viewState
                state.covered = state.covered || covered
                if state.covered { state.visible = false }
                return state
            }
            let open = self.isJournalSceneOpen()
            return NoticeViewState(open: open, visible: open && !covered, covered: covered)
        }
        target.authorization = { [weak self] in
            guard let self else { return .notDetermined }
            let status = await self.refreshAuthorizationStatus()
            return NoticePermission(status: status)
        }
        target.open = { [weak self] destination in
            self?.openJournal(destination)
        }
        target.hostPublisher = { [weak self] in
            self?.publishNoticeHost()
        }
        target.onPairingChanged = { [weak self] in
            self?.testRequested = false
        }
        target.visibleNoticeID = { [weak self] in
            await self?.sampledVisibleNoticeID()
        }
        target.seedInitialPermission(NoticePermission(status: authorizationStatus))
    }

    func replaceLoop(_ replacement: NoticeLoop) {
        loop.stop()
        loop = replacement
        wireLoop(replacement)
    }

    // MARK: - Single Authorization SOT

    @discardableResult
    func refreshAuthorizationStatus() async -> UNAuthorizationStatus {
        let status = await notifier.currentAuthorizationStatus()
        if authorizationStatus != status {
            authorizationStatus = status
        }
        loop.applyPermission(NoticePermission(status: status))
        return status
    }

    func refreshAuthorizationStatusSoon() {
        Task { @MainActor [weak self] in
            _ = await self?.refreshAuthorizationStatus()
        }
    }

    func bootstrapAuthorization() async {
        _ = await refreshAuthorizationStatus()
        guard !Task.isCancelled else { return }
        if authorizationStatus == .notDetermined {
            _ = await notifier.requestAuthorization(options: [.alert, .sound, .provisional])
        }
        guard !Task.isCancelled else { return }
        _ = await refreshAuthorizationStatus()
    }

    func elevateNotifications() {
        activateApp()
        notificationRequestTask?.cancel()
        notificationRequestTask = Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.notifier.requestAuthorization(options: [.alert, .sound])
            guard !Task.isCancelled else { return }
            _ = await self.refreshAuthorizationStatus()
        }
    }

    // MARK: - UI Projections & Actions

    var door: NoticeDoor {
        let connected: Bool
        if case .verified = pairingState() {
            connected = true
        } else {
            connected = false
        }
        return loop.door(
            connected: connected,
            authorization: NoticePermission(status: authorizationStatus),
            covered: isCovered()
        )
    }

    var alertsOn: Bool {
        guard case .verified(let scope) = pairingState(), !scope.isEmpty else { return false }
        if loop.uiState.pairing == scope {
            return loop.uiState.preferenceOn
        }
        return loop.preferences.isOn(pairing: scope)
    }

    func setAlerts(_ on: Bool) {
        guard case .verified(let scope) = pairingState(), !scope.isEmpty else { return }
        loop.setPreference(on, pairing: scope)
    }

    var unsyncedDeviceNotices: [PendingDeviceNotice] {
        Array(deviceHistory.pendingNotices(for: pairingState()).reversed())
    }

    /// Settings rows for pending device notices: hidden when locked, covered, or journal is older (2.0.109).
    var visibleUnsyncedDeviceNotices: [PendingDeviceNotice] {
        let currentDoor = door
        guard !currentDoor.screenLocked, !currentDoor.covered, !loop.uiState.deviceHistoryUnsupported else {
            return []
        }
        return unsyncedDeviceNotices
    }

    var deviceHistoryNeedsRetry: Bool {
        guard !loop.uiState.deviceHistoryUnsupported, !unsyncedDeviceNotices.isEmpty else { return false }
        return loop.deviceHistoryNeedsRetry
    }

    var testControlVisible: Bool {
        testContext() != nil
    }

    func sendTest() {
        guard !testInFlight, let context = testContext() else { return }
        testRequested = false
        testInFlight = true
        let pairing = context.pairing
        let generation = context.generation
        let title = NoticeCopy.sectionTitle
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.testInFlight = false }
            guard let request = NoticeRequestBuilder.post(
                base: tunnelIdentityBase(localPort: self.livePort()),
                path: NoticeRequestBuilder.localTestPath,
                body: NoticeRequestBuilder.localTestBody
            ), NoticeRequestBuilder.isPrepared(request) else { return }
            let result = await self.loop.transport.post(request)
            guard let id = NoticeRequestBuilder.acceptedLocalTestID(result) else { return }
            let liveStatus = await self.refreshAuthorizationStatus()
            guard let fresh = self.testContext(authorizationOverride: liveStatus),
                  fresh.pairing == pairing,
                  fresh.generation == generation
            else {
                return
            }
            let posted = await self.loop.postLocalTest(
                pairing: pairing,
                generation: generation,
                id: id,
                title: title,
                sound: fresh.sound
            )
            if posted {
                self.testRequested = true
            }
        }
    }

    private func testContext(
        authorizationOverride: UNAuthorizationStatus? = nil
    ) -> (pairing: String, generation: String, sound: Bool)? {
        guard testControlEnabled else { return nil }
        let currentDoor = door
        guard currentDoor.connected,
              !currentDoor.screenLocked,
              !currentDoor.covered,
              currentDoor.support == .ready,
              currentDoor.preferenceOn
        else {
            return nil
        }
        let status = authorizationOverride ?? authorizationStatus
        guard status == .authorized || status == .provisional else { return nil }
        guard case .verified(let pairing) = pairingState(), !pairing.isEmpty else { return nil }
        guard loop.activePairing == pairing, let generation = loop.generation, !generation.isEmpty else {
            return nil
        }
        return (pairing, generation, status == .authorized)
    }

    // MARK: - Loop & Device-History Lifecycle

    func start() {
        loop.start()
    }

    func stop() {
        notificationRequestTask?.cancel()
        notificationRequestTask = nil
        loop.stop()
    }

    func routeOrPairingChanged() {
        loop.routeOrPairingChanged()
    }

    func reconcilePairingState() {
        let state = pairingState()
        deviceHistory.reconcile(pairingState: state)
        loop.syncPairingPreference()
    }

    func openNotice(_ click: NoticeIdentifier.Click) {
        loop.openClicked(click)
    }

    func openHistory() {
        loop.openList()
    }

    func retry() {
        loop.retry()
    }

    @discardableResult
    func deliverPending() -> Bool {
        loop.deliverPending()
    }

    func recordUpdateAnnouncement(version: String, at: Date = Date()) {
        deviceHistory.recordAnnouncement(
            version: version,
            at: at,
            pairingState: pairingState()
        )
    }

    func recoverPendingUpdateAnnouncementHistory(
        from updateController: UpdateController,
        now: Date = Date()
    ) async {
        let recoverableVersion: String?
        switch updateController.durableUpdateStatus {
        case .available(let version, _),
             .staged(let version, _),
             .failedWithAvailable(let version),
             .deferred(let version):
            recoverableVersion = version
        case .failed, .upToDate, .idle:
            recoverableVersion = nil
        }
        _ = await deviceHistory.recoverInterruptedAnnouncement(
            announcedVersion: updateController.announcedUpdateVersion,
            recoverableVersion: recoverableVersion,
            checkedAt: updateController.lastCheckedAt,
            now: now,
            pairingState: pairingState()
        )
    }

    @discardableResult
    func openUnsyncedDeviceNotice(eventID: String) -> Bool {
        let currentDoor = door
        guard !currentDoor.screenLocked, !currentDoor.covered else { return false }
        return deviceHistory.markRead(eventID: eventID, pairingState: pairingState())
    }

    func discardPendingDeviceHistory() {
        deviceHistory.discardAllPending()
    }

    // MARK: - WebView Bridge & Visibility

    var scriptMessageHandler: NoticeWebBridge {
        webBridge
    }

    func registerBridge(on contentController: WKUserContentController) {
        contentController.add(webBridge, contentWorld: .page, name: NoticeWebBridge.handlerName)
        NoticeWebBridge.ensureScript(on: contentController)
    }

    func ensureBridgeScript(on webView: WKWebView) {
        NoticeWebBridge.ensureScript(on: webView.configuration.userContentController)
    }

    func attachWebView(_ webView: WKWebView) {
        self.webView = webView
        let covered = isCovered()
        let visible = JournalWebView.isWindowForeground(
            window: webView.window,
            appActive: appIsActive(),
            appHidden: appIsHidden(),
            covered: covered
        )
        _ = noteView(open: true, visible: visible, covered: covered, deliverPending: false)
    }

    func detachWebView(_ webView: WKWebView) {
        guard self.webView === webView else { return }
        self.webView = nil
        noteWindowClosed()
    }

    func matchesAttachedWebView(_ candidate: WKWebView) -> Bool {
        webView === candidate
    }

    @discardableResult
    func noteView(open: Bool, visible: Bool, covered: Bool, deliverPending: Bool = true) -> Bool {
        let next = NoticeViewState(open: open, visible: visible, covered: covered)
        let changed = viewState != next
        if changed {
            viewState = next
        }
        let hostChanged = loop.updateView(next, deliverPending: deliverPending)
        if changed && !hostChanged {
            publishNoticeHost()
            return true
        }
        return hostChanged
    }

    /// Handles `isCovered` changes outside `updateNSView` using the explicit `covered`
    /// state directly rather than reading a possibly-lagged `webView.isHidden`.
    @discardableResult
    func noteCoverChanged(covered: Bool, deliverPending: Bool = true) -> Bool {
        guard let webView else {
            return noteView(open: false, visible: false, covered: covered, deliverPending: false)
        }
        let visible = JournalWebView.isWindowForeground(
            window: webView.window,
            appActive: appIsActive(),
            appHidden: appIsHidden(),
            covered: covered
        )
        return noteView(open: true, visible: visible, covered: covered, deliverPending: deliverPending)
    }

    @discardableResult
    func refreshWindowVisibility(deliverPending: Bool = true) -> Bool {
        guard let webView else { return false }
        let covered = isCovered()
        let visible = JournalWebView.isWindowForeground(
            window: webView.window,
            appActive: appIsActive(),
            appHidden: appIsHidden(),
            covered: covered
        )
        return noteView(open: true, visible: visible, covered: covered, deliverPending: deliverPending)
    }

    func noteWindowClosed() {
        _ = noteView(open: false, visible: false, covered: isCovered(), deliverPending: false)
    }

    func noteNavigationFailed() {
        loop.releaseRoute()
    }

    func publishNoticeHost() {
        guard let webView, let script = NoticeHostScript.assignment(loop.host) else { return }
        webView.evaluateJavaScript(script, in: nil, in: .page) { _ in }
    }

    func handleWebSelection(intent: String?, id: String?) {
        guard loop.consumeSelection(intent: intent, id: id) else { return }
        publishNoticeHost()
    }

    // MARK: - Leak-Free Bounded Visible Notice Read

    func sampledVisibleNoticeID() async -> String? {
        guard let webView,
              !isCovered(),
              !isOverlayShown(),
              loop.isForeground
        else {
            return nil
        }
        return await Self.boundedAsyncRead(timeout: .seconds(1)) {
            let value = try await webView.callAsyncJavaScript(
                "return typeof window.__solstoneVisibleNoticeId === 'function' ? window.__solstoneVisibleNoticeId() : null;",
                arguments: [:],
                in: nil,
                contentWorld: .page
            )
            return value as? String
        }
    }

    @MainActor
    private final class BoundedReadGate<T: Sendable> {
        private var continuation: CheckedContinuation<T?, Never>?
        private var readTask: Task<Void, Never>?
        private var timerTask: Task<Void, Never>?

        func start(
            continuation: CheckedContinuation<T?, Never>,
            timeout: Duration,
            operation: @escaping @MainActor () async throws -> T?
        ) {
            self.continuation = continuation
            readTask = Task { @MainActor [weak self] in
                let value = try? await operation()
                self?.finish(with: value)
            }
            timerTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: timeout)
                self?.finish(with: nil)
            }
        }

        func finish(with value: T?) {
            guard let continuation else { return }
            self.continuation = nil
            readTask?.cancel()
            timerTask?.cancel()
            readTask = nil
            timerTask = nil
            continuation.resume(returning: value)
        }
    }

    /// Runs a `@MainActor` async read bounded by `timeout`, cancelling both child tasks
    /// immediately on completion, timeout, or outer cancellation.
    static func boundedAsyncRead<T: Sendable>(
        timeout: Duration,
        operation: @escaping @MainActor () async throws -> T?
    ) async -> T? {
        let gate = BoundedReadGate<T>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                gate.start(continuation: continuation, timeout: timeout, operation: operation)
            }
        } onCancel: {
            Task { @MainActor in
                gate.finish(with: nil)
            }
        }
    }
}
