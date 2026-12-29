// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import JournalMarkKit
import os
import SetupChrome
import SolstoneCore
import SwiftUI
import WebKit

internal typealias JournalWindowExternalURLOpener = JournalAuthURLOpener
internal typealias JournalWindowWebsiteDataStoreProvider = @MainActor @Sendable () -> WKWebsiteDataStore

private func logJournalWindowLoad(_ url: URL) {
    let host = url.host ?? ""
    let port = url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80)
    Logger.journal.info(
        "journal-window: load host=\(host, privacy: .public) port=\(port, privacy: .public)"
    )
}

@MainActor
internal enum JournalWindowWebsiteDataStore {
    static let sharedNonPersistent = WKWebsiteDataStore.nonPersistent()
}

/// Encodes the open=>render / closed=>inert invariant for the journal scene root.
func shouldRenderJournalContent(journalWindowOpen: Bool) -> Bool { journalWindowOpen }

@MainActor
func findJournalWindow(in windows: [NSWindow]) -> NSWindow? {
    windows.first { window in
        window.sheetParent == nil && SolstoneSceneID.journal.matches(windowIdentifier: window.identifier?.rawValue)
    }
}

private struct NoticeWindowVisibilityLifecycle: ViewModifier {
    let appState: AppState

    private func matchesJournal(_ object: Any?) -> Bool {
        guard let window = object as? NSWindow else { return false }
        return SolstoneSceneID.journal.matches(windowIdentifier: window.identifier?.rawValue)
    }

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willMiniaturizeNotification)) { event in
                if matchesJournal(event.object) {
                    appState.journalPage.putAway()
                    appState.notices.noteView(open: true, visible: false, covered: appState.dashboardLock.covered)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didDeminiaturizeNotification)) { event in
                if matchesJournal(event.object) {
                    appState.journalPage.resume()
                    appState.notices.refreshWindowVisibility()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willHideNotification)) { _ in
                appState.journalPage.putAway()
                appState.notices.noteView(open: true, visible: false, covered: appState.dashboardLock.covered)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didUnhideNotification)) { _ in
                appState.journalPage.resume()
                appState.notices.refreshWindowVisibility()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
                appState.notices.noteView(open: true, visible: false, covered: appState.dashboardLock.covered)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                appState.notices.refreshWindowVisibility()
                appState.tilePins?.refresh()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { event in
                if matchesJournal(event.object) {
                    appState.notices.refreshWindowVisibility()
                    appState.tilePins?.refresh()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { event in
                if matchesJournal(event.object) {
                    appState.notices.refreshWindowVisibility()
                }
            }
    }
}

@MainActor
func bringJournalWindowToFront(in windows: [NSWindow]? = nil) {
    let candidates = windows ?? NSApp?.windows ?? []
    guard let window = findJournalWindow(in: candidates) else { return }
    if window.isMiniaturized {
        window.deminiaturize(nil)
    }
    window.makeKeyAndOrderFront(nil)
}

@MainActor
func routeOpenJournalWindow(
    appState: AppState,
    openWindow: (String) -> Void,
    bringFront: () -> Void = { bringJournalWindowToFront() },
    activate: () -> Void
) {
    appState.pendingJournalWindowOpen = false
    openWindow(SolstoneSceneID.journal.rawValue)
    appState.didOpenWindow(.journal)
    bringFront()
    activate()
}

struct JournalWindowSceneRoot: View {
    let appState: AppState
    private let resolveHomeBase: JournalWindowSession.ResolveHomeBase
    private let connectionVerdict: JournalWindowSession.ConnectionVerdictProvider
    private let pairingBusy: JournalWindowSession.PairingBusyProvider
    private let recover: JournalWindowSession.RecoveryDispatch
    private let settingsRouter: JournalWindowSession.SettingsRouter?
    private let openExternalURL: JournalWindowExternalURLOpener
    private let websiteDataStoreOverride: JournalWindowWebsiteDataStoreProvider?
    private let importIntake: @MainActor () -> (any JournalImportIntake)?
    private let probeSocialStatus: JournalWindowSession.SocialStatusProbeProvider
    private let announceSocialJoinFeedback: JournalWindowSession.SocialFeedbackAnnouncer
    @State private var attemptedMarkRestoreToken: String?
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    internal static func makeRouteAuthority(
        appState: AppState
    ) -> JournalWindowSession.RouteAuthorityProvider {
        { [appState] in
            !appState.tunnelLifecycleOwner.ordinaryRouteRevoked &&
                appState.cachedPairingAdmissionIsReady
        }
    }

    internal struct JournalMarkRestoreKey: Equatable {
        let isConfirmed: Bool
        let needsMark: Bool
        let isTunnelManaged: Bool
        let setupInactive: Bool
        let pairingRevision: String?

        var isEligible: Bool {
            isConfirmed && needsMark && isTunnelManaged && setupInactive
        }

        var attemptToken: String {
            pairingRevision ?? "<no-revision>"
        }
    }

    internal static func shouldRunMarkRestore(
        for key: JournalMarkRestoreKey,
        lastAttemptedToken: inout String?
    ) -> Bool {
        if !key.needsMark || !key.isConfirmed || !key.isTunnelManaged {
            lastAttemptedToken = nil
            return false
        }
        guard key.isEligible else { return false }
        let token = key.attemptToken
        guard lastAttemptedToken != token else { return false }
        lastAttemptedToken = token
        return true
    }

    internal static func resolvedWindowTitle(
        overlayShown: Bool,
        isConfirmed: Bool,
        mark: JournalMark?
    ) -> String {
        if overlayShown {
            return UICopy.JOURNAL_WINDOW_TITLE
        }
        return resolvedJournalDisplayName(isConfirmed: isConfirmed, mark: mark)
    }

    @MainActor
    internal func currentWebsiteDataStoreResolution(
        routeRevoked: Bool? = nil
    ) -> (id: UUID?, store: WKWebsiteDataStore, effectiveRouteRevoked: Bool) {
        let baseRevoked = routeRevoked ?? (
            !appState.cachedPairingAdmissionIsReady ||
            appState.tunnelLifecycleOwner.ordinaryRouteRevoked
        )
        if let websiteDataStoreOverride {
            return (nil, websiteDataStoreOverride(), baseRevoked)
        }
        guard !baseRevoked else {
            return (nil, JournalWindowWebsiteDataStore.sharedNonPersistent, true)
        }
        let storeID = appState.cachedActiveJournalWebsiteDataStoreID()
        let effectiveRevoked = appState.journalWebDataStore != nil && storeID == nil
        return (storeID, appState.journalWebsiteDataStore(for: storeID), effectiveRevoked)
    }

    init(
        appState: AppState,
        resolveHomeBase: JournalWindowSession.ResolveHomeBase? = nil,
        connectionVerdict: JournalWindowSession.ConnectionVerdictProvider? = nil,
        pairingBusy: JournalWindowSession.PairingBusyProvider? = nil,
        recover: JournalWindowSession.RecoveryDispatch? = nil,
        settingsRouter: JournalWindowSession.SettingsRouter? = nil,
        openExternalURL: @escaping JournalWindowExternalURLOpener = { url in
            NSWorkspace.shared.open(url)
        },
        websiteDataStore: JournalWindowWebsiteDataStoreProvider? = nil,
        importIntake: (@MainActor () -> (any JournalImportIntake)?)? = nil,
        probeSocialStatus: JournalWindowSession.SocialStatusProbeProvider? = nil,
        announceSocialJoinFeedback: JournalWindowSession.SocialFeedbackAnnouncer? = nil
    ) {
        self.appState = appState
        self.importIntake = importIntake ?? { [appState] in appState.importSource }
        self.resolveHomeBase = resolveHomeBase ?? { [appState] in
            await appState.resolveJournalWindowBase()
        }
        self.connectionVerdict = connectionVerdict ?? { [appState] in
            appState.tunnelLifecycleOwner.connectionVerdict
        }
        self.pairingBusy = pairingBusy ?? { [appState] in
            if case .pairing = appState.pairingCoordinator.state {
                return true
            }
            return false
        }
        self.recover = recover ?? { [appState] action in
            switch action {
            case .reevaluatePairing:
                await appState.reevaluateTunnelPairing()
            case .coalescedReconnect:
                await appState.tunnelLifecycleOwner.requestCoalescedReconnect()
            default:
                await appState.reevaluateTunnelPairing()
            }
        }
        self.settingsRouter = settingsRouter
        self.openExternalURL = openExternalURL
        self.websiteDataStoreOverride = websiteDataStore
        self.probeSocialStatus = probeSocialStatus ?? { base in
            await SocialStatusProbe.probeLoopback(baseURL: base)
        }
        self.announceSocialJoinFeedback = announceSocialJoinFeedback ?? { message in
            NSAccessibility.post(
                element: NSApp as Any,
                notification: .announcementRequested,
                userInfo: [
                    .announcement: message,
                    .priority: NSAccessibilityPriorityLevel.low.rawValue
                ]
            )
        }
    }

    private var windowTitle: String {
        Self.resolvedWindowTitle(
            overlayShown: appState.dashboardLock.overlayShown,
            isConfirmed: appState.isJournalMarkConfirmed,
            mark: appState.confirmedMark
        )
    }

    private var markRestoreKey: JournalMarkRestoreKey {
        JournalMarkRestoreKey(
            isConfirmed: appState.isJournalMarkConfirmed,
            needsMark: appState.confirmedMark == nil,
            isTunnelManaged: appState.tunnelLifecycleOwner.isTunnelManaged,
            setupInactive: appState.setupModel.phase == nil,
            pairingRevision: appState.tunnelLifecycleOwner.sourcePairingRevision
        )
    }

    var body: some View {
        Group {
            if shouldRenderJournalContent(journalWindowOpen: appState.openSceneIds.contains(.journal)) {
                let baseRevoked = !appState.cachedPairingAdmissionIsReady ||
                    appState.tunnelLifecycleOwner.ordinaryRouteRevoked
                let storeID: UUID? = (websiteDataStoreOverride == nil && !baseRevoked)
                    ? appState.cachedActiveJournalWebsiteDataStoreID()
                    : nil
                let routeRevoked = baseRevoked || (websiteDataStoreOverride == nil && appState.journalWebDataStore != nil && storeID == nil)
                let storeProvider: JournalWindowWebsiteDataStoreProvider = websiteDataStoreOverride ?? { [appState, storeID] in
                    appState.journalWebsiteDataStore(for: storeID)
                }
                JournalWindowView(
                    app: appState,
                    intent: appState.journalOpenIntent,
                    homeBaseChangeToken: appState.journalHomeBaseChangeToken,
                    routeRevoked: routeRevoked,
                    websiteDataStoreID: storeID,
                    resolveHomeBase: resolveHomeBase,
                    connectionVerdict: connectionVerdict,
                    pairingBusy: pairingBusy,
                    recover: recover,
                    openSettings: settingsRouter ?? {
                        appState.pendingSettingsTab = "journal"
                        routeOpenSettingsWindow(
                            appState: appState,
                            openWindow: { openWindow(id: $0) },
                            activate: { NSApp.activate(ignoringOtherApps: true) }
                        )
                    },
                    routeAuthority: Self.makeRouteAuthority(appState: appState),
                    markHeld: { [appState] in
                        appState.needsJournalMarkConfirmation
                    },
                    confirmMark: {
                        appState.requestConfirmJournalMark(
                            openWindow: { openWindow(id: $0) },
                            activate: { NSApp.activate(ignoringOtherApps: true) }
                        )
                    },
                    heldSocialJoinStore: appState.heldSocialJoinStore,
                    probeSocialStatus: probeSocialStatus,
                    probeSameMacSocialStatus: { [appState] in
                        await appState.probeSameMacSocialStatusForHeldCard()
                    },
                    openSameMacBrowserTarget: { [appState] target in
                        await appState.openSameMacBrowserTarget(target, anchor: .ownJournal, notifyRefusal: false)
                    },
                    announceSocialJoinFeedback: announceSocialJoinFeedback,
                    dismissWindow: {
                        dismissWindow(id: SolstoneSceneID.journal.rawValue)
                    },
                    openExternalURL: openExternalURL,
                    websiteDataStore: storeProvider,
                    onMountWebView: { [appState] id in
                        appState.journalWebDataStore?.didMountWebView(storeID: id)
                    },
                    onDismantleWebView: { [appState] id in
                        appState.journalWebDataStore?.didDismantleWebView(storeID: id)
                    },
                    importIntake: importIntake,
                    exportTransferManager: appState.exportTransferManager,
                    transportKind: { [appState] in
                        if case .connected(_, via: let route) = appState.tunnelLifecycleOwner.state {
                            return route == .relay ? "relay" : "local"
                        }
                        return nil
                    },
                    isCovered: appState.dashboardLock.covered,
                    onCoverChanged: { [appState] covered, deliverPending in
                        appState.notices.noteCoverChanged(covered: covered, deliverPending: deliverPending)
                    },
                    tilesAvailable: appState.tilePins?.tilesAvailable ?? false,
                    needsTilesRecheck: appState.tilePins?.needsTilesRecheck ?? false,
                    tilesAvailableProvider: { [appState] in
                        appState.tilePins?.tilesAvailable ?? false
                    },
                    onTilesRouteVisit: { [appState] in
                        appState.tilePins?.refresh()
                    }
                )
                .environment(appState.dashboardLock)
                .accessibilityHidden(appState.journalPage.waiting)
                .allowsHitTesting(!appState.journalPage.waiting)
                .disabled(appState.journalPage.waiting)
                .overlay {
                    if appState.journalPage.waiting {
                        JournalReturnCover(unverified: appState.journalPage.unverified) {
                            appState.journalPage.retry()
                        }
                    }
                }
                .accessibilityHidden(appState.dashboardLock.overlayShown)
                .disabled(appState.dashboardLock.overlayShown)
                .allowsHitTesting(!appState.dashboardLock.overlayShown)
                .overlay {
                    if appState.dashboardLock.overlayShown {
                        DashboardLockCover(lock: appState.dashboardLock,
                                           mark: appState.isJournalMarkCompared ? appState.confirmedMark : nil)
                    }
                }
                .id(appState.tunnelLifecycleOwner.currentSourcePairing)
                .modifier(DashboardLockLifecycle(lock: appState.dashboardLock))
                .modifier(NoticeWindowVisibilityLifecycle(appState: appState))
                .onAppear {
                    appState.dashboardLock.refresh()
                    appState.tilePins?.setJournalVisible(true)
                }
                .onDisappear {
                    appState.tilePins?.setJournalVisible(false)
                }
                .onChange(of: routeRevoked) { _, revoked in if revoked { appState.dashboardLock.lock() } }
                .task(id: markRestoreKey) {
                    guard Self.shouldRunMarkRestore(for: markRestoreKey, lastAttemptedToken: &attemptedMarkRestoreToken) else {
                        return
                    }
                    await appState.restoreKeptJournalMark()
                }
            } else {
                Color.clear
            }
        }
        .overlay(alignment: .top) {
            if appState.journalChrome.isFullScreen {
                JournalFullScreenButtons(chrome: appState.journalChrome)
            } else {
                JournalWindowStrip().frame(height: appState.journalChrome.titleArea).ignoresSafeArea()
            }
        }
        .background(JournalWindowTitleInstaller(title: windowTitle, chrome: appState.journalChrome))
        .background(SceneWindowPresenceTracker(sceneID: .journal, appState: appState))
    }
}

private final class JournalWindowTitleView: NSView {
    var chrome: JournalWindowChrome?
    var titleText: String = UICopy.JOURNAL_WINDOW_TITLE {
        didSet {
            updateTitle()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateTitle()
        if let window { chrome?.adopt(window) }
    }

    private func updateTitle() {
        if let window, window.title != titleText {
            window.title = titleText
        }
    }
}

private struct JournalWindowTitleInstaller: NSViewRepresentable {
    let title: String
    let chrome: JournalWindowChrome

    func makeNSView(context: Context) -> JournalWindowTitleView {
        let view = JournalWindowTitleView()
        view.titleText = title
        view.chrome = chrome
        return view
    }

    func updateNSView(_ nsView: JournalWindowTitleView, context: Context) {
        nsView.titleText = title
    }
}

private struct JournalWindowView: View {
    let app: AppState
    let revision: String?
    let intent: JournalOpenIntent?
    let homeBaseChangeToken: UInt64
    let routeRevoked: Bool
    let websiteDataStoreID: UUID?
    let openExternalURL: JournalWindowExternalURLOpener
    let websiteDataStore: JournalWindowWebsiteDataStoreProvider
    let onMountWebView: (@MainActor @Sendable (UUID) -> Void)?
    let onDismantleWebView: (@MainActor @Sendable (UUID) -> Void)?
    let importIntake: @MainActor () -> (any JournalImportIntake)?
    let exportTransferManager: JournalExportTransferManager
    let transportKind: @MainActor () -> String?
    let isCovered: Bool
    let onCoverChanged: (@MainActor (Bool, Bool) -> Void)?
    let tilesAvailable: Bool
    let needsTilesRecheck: Bool
    let tilesAvailableProvider: (@MainActor () -> Bool)?
    let onTilesRouteVisit: (@MainActor () -> Void)?
    @State private var committedWebsiteDataStoreID: UUID?
    @State private var session: JournalWindowSession
    @Environment(\.colorScheme) private var scheme

    /// A page that doesn't know about its window starts below the buttons.
    private var topSpace: CGFloat {
        app.journalPage.fillsWindow != true && app.journalChrome.isFullScreen ? CGFloat(JournalWindowRoom.fullScreen.start) : 0
    }

    init(
        app: AppState,
        intent: JournalOpenIntent?,
        homeBaseChangeToken: UInt64,
        routeRevoked: Bool,
        websiteDataStoreID: UUID?,
        resolveHomeBase: @escaping JournalWindowSession.ResolveHomeBase,
        connectionVerdict: @escaping JournalWindowSession.ConnectionVerdictProvider,
        pairingBusy: @escaping JournalWindowSession.PairingBusyProvider,
        recover: @escaping JournalWindowSession.RecoveryDispatch,
        openSettings: @escaping JournalWindowSession.SettingsRouter,
        routeAuthority: @escaping JournalWindowSession.RouteAuthorityProvider,
        markHeld: @escaping JournalWindowSession.MarkHeldProvider,
        confirmMark: @escaping JournalWindowSession.MarkConfirmRouter,
        heldSocialJoinStore: any HeldSocialJoinStoring,
        probeSocialStatus: @escaping JournalWindowSession.SocialStatusProbeProvider,
        probeSameMacSocialStatus: @escaping JournalWindowSession.SameMacSocialStatusProbeProvider,
        openSameMacBrowserTarget: @escaping JournalWindowSession.SameMacBrowserOpenHandler,
        announceSocialJoinFeedback: @escaping JournalWindowSession.SocialFeedbackAnnouncer,
        dismissWindow: @escaping JournalWindowSession.WindowDismissHandler,
        openExternalURL: @escaping JournalWindowExternalURLOpener,
        websiteDataStore: @escaping JournalWindowWebsiteDataStoreProvider,
        onMountWebView: (@MainActor @Sendable (UUID) -> Void)? = nil,
        onDismantleWebView: (@MainActor @Sendable (UUID) -> Void)? = nil,
        importIntake: @escaping @MainActor () -> (any JournalImportIntake)?,
        exportTransferManager: JournalExportTransferManager,
        transportKind: @escaping @MainActor () -> String?,
        isCovered: Bool = false,
        onCoverChanged: (@MainActor (Bool, Bool) -> Void)? = nil,
        tilesAvailable: Bool = false,
        needsTilesRecheck: Bool = false,
        tilesAvailableProvider: (@MainActor () -> Bool)? = nil,
        onTilesRouteVisit: (@MainActor () -> Void)? = nil
    ) {
        self.app = app
        let revision = app.tunnelLifecycleOwner.currentSourcePairing
        self.revision = revision
        self.intent = intent
        self.homeBaseChangeToken = homeBaseChangeToken
        self.routeRevoked = routeRevoked
        self.websiteDataStoreID = websiteDataStoreID
        self.openExternalURL = openExternalURL
        self.websiteDataStore = websiteDataStore
        self.onMountWebView = onMountWebView
        self.onDismantleWebView = onDismantleWebView
        self.importIntake = importIntake
        self.exportTransferManager = exportTransferManager
        self.transportKind = transportKind
        self.isCovered = isCovered
        self.onCoverChanged = onCoverChanged
        self.tilesAvailable = tilesAvailable
        self.needsTilesRecheck = needsTilesRecheck
        self.tilesAvailableProvider = tilesAvailableProvider
        self.onTilesRouteVisit = onTilesRouteVisit
        _committedWebsiteDataStoreID = State(initialValue: websiteDataStoreID)
        _session = State(
            initialValue: app.journalPage.retained(for: intent, store: websiteDataStoreID, revision: revision) ?? JournalWindowSession(
                resolveHomeBase: resolveHomeBase,
                connectionVerdict: connectionVerdict,
                pairingBusy: pairingBusy,
                recover: recover,
                openSettings: openSettings,
                routeAuthority: routeAuthority,
                markHeld: markHeld,
                confirmMark: confirmMark,
                heldSocialJoinStore: heldSocialJoinStore,
                probeSocialStatus: probeSocialStatus,
                probeSameMacSocialStatus: probeSameMacSocialStatus,
                openSameMacBrowserTarget: openSameMacBrowserTarget,
                announceSocialJoinFeedback: announceSocialJoinFeedback,
                dismissWindow: dismissWindow
            )
        )
    }

    var body: some View {
        ZStack {
            if session.showsWebView && !routeRevoked {
                JournalWebView(
                    app: app, revision: revision,
                    session: session,
                    loadCommand: websiteDataStoreID == committedWebsiteDataStoreID ? session.loadCommand : nil,
                    openExternalURL: openExternalURL,
                    websiteDataStore: websiteDataStore,
                    websiteDataStoreID: websiteDataStoreID,
                    onMountWebView: onMountWebView,
                    onDismantleWebView: onDismantleWebView,
                    importIntake: importIntake,
                    exportTransferManager: exportTransferManager,
                    transportKind: transportKind,
                    isCovered: isCovered,
                    tilesAvailable: tilesAvailable,
                    needsTilesRecheck: needsTilesRecheck,
                    tilesAvailableProvider: tilesAvailableProvider,
                    onTilesRouteVisit: onTilesRouteVisit
                )
                .id(websiteDataStoreID)
                .padding(.top, topSpace)
                .ignoresSafeArea(.container, edges: app.journalPage.fillsWindow == true ? .top : [])
            }

            if let card = session.socialJoinHeldCard,
               !routeRevoked || card.opensInSameMacBrowser {
                socialJoinHeldCardView(card)
            } else if session.showsHonestyOverlay(routeRevoked: routeRevoked) {
                honestyOverlay
            } else if session.showsLoadingOverlay {
                ProgressView(UICopy.JOURNAL_WINDOW_LOADING)
                    .controlSize(.large)
            } else if session.state == .error {
                VStack(spacing: 12) {
                    Text(UICopy.JOURNAL_WINDOW_ERROR)
                        .font(.headline)
                    Button(UICopy.JOURNAL_WINDOW_RETRY) {
                        Task {
                            if AppState.shared?.notices.deliverPending() != true {
                                await session.retry()
                            }
                        }
                    }
                    .accessibilityIdentifier(AXID.Journal.Browser.retry)
                }
                .modifier(JournalWindowCard())
            }

            AXStateCompanion(
                id: AXID.Journal.Browser.navigationState,
                value: session.state.axToken
            )
            .allowsHitTesting(false)
        }
        // With the title area on top, 480 in all.
        .frame(minWidth: 360, maxWidth: .infinity, minHeight: 452, maxHeight: .infinity)
        .background(app.journalPage.ground.map(Color.init(nsColor:)) ?? SetupChromeColor.sheet(for: scheme))
        .onChange(of: scheme) { app.journalPage.followGround() }
        .onChange(of: app.dashboardLock.overlayShown) { _, shown in
            if !shown { app.journalPage.takeKeysBack() }
        }
        .task(id: intent?.id) {
            guard let intent else { return }
            if app.journalPage.session !== session { app.journalPage.discardIfClosed() }
            await session.open(intent: app.journalPage.recoveredIntent(intent, store: websiteDataStoreID, revision: revision))
            guard !Task.isCancelled, app.journalPage.session === session else { return }
            app.journalPage.resume()
        }
        .onChange(of: homeBaseChangeToken) { _, _ in
            Task {
                await session.reloadRetainedDestination()
            }
        }
        .onChange(of: isCovered) { _, covered in
            if covered { app.journalPage.hide() }
            else { app.journalPage.resume() }
            onCoverChanged?(covered || app.journalPage.waiting, session.state != .error)
        }
        .onChange(of: routeRevoked) { _, _ in
            session.routeAuthorityDidChange()
        }
        .onChange(of: websiteDataStoreID) { _, newStoreID in
            session.websiteDataStoreDidChange()
            committedWebsiteDataStoreID = newStoreID
            if newStoreID != nil && !routeRevoked {
                Task {
                    await session.reloadRetainedDestination()
                }
            }
        }
    }

    @ViewBuilder
    private func socialJoinHeldCardView(_ card: SocialJoinHeldCardState) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(card.title)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)

            Text(card.body)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let feedbackText = card.feedbackText {
                Text(feedbackText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(AXID.Journal.Browser.socialJoinStatus)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    socialJoinPrimaryButtons(card)
                    Spacer(minLength: 8)
                    socialJoinDiscardButton(card)
                }

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        socialJoinPrimaryButtons(card)
                    }
                    socialJoinDiscardButton(card)
                }
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: 420, alignment: .leading)
        .modifier(JournalWindowCard())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AXID.Journal.Browser.socialJoinHeld)
    }

    @ViewBuilder
    private func socialJoinPrimaryButtons(_ card: SocialJoinHeldCardState) -> some View {
        switch card.reason {
        case .needsUpdate:
            Button(card.tryAgainTitle) {
                Task {
                    await session.retrySocialJoin()
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(card.isProbing)
            .accessibilityIdentifier(AXID.Journal.Browser.socialJoinTryAgain)

            Button(card.openJournalTitle) {
                Task {
                    await session.openJournalKeepingHeldInvite()
                }
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier(AXID.Journal.Browser.socialJoinOpenJournal)

        case .notReady:
            Button(card.openJournalTitle) {
                Task {
                    await session.openJournalKeepingHeldInvite()
                }
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier(AXID.Journal.Browser.socialJoinOpenJournal)

            Button(card.tryAgainTitle) {
                Task {
                    await session.retrySocialJoin()
                }
            }
            .buttonStyle(.bordered)
            .disabled(card.isProbing)
            .accessibilityIdentifier(AXID.Journal.Browser.socialJoinTryAgain)
        }
    }

    @ViewBuilder
    private func socialJoinDiscardButton(_ card: SocialJoinHeldCardState) -> some View {
        Button(card.discardTitle) {
            Task {
                await session.discardHeldSocialJoin()
            }
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .accessibilityIdentifier(AXID.Journal.Browser.socialJoinDiscard)
    }

    @ViewBuilder
    private var honestyOverlay: some View {
        let headline = session.headline(routeRevoked: routeRevoked)
        let caption = session.caption(routeRevoked: routeRevoked)
        let overlayAction = session.overlayAction(routeRevoked: routeRevoked)
        let overlayButtonTitle = session.overlayButtonTitle(routeRevoked: routeRevoked)
        let retryEnabled = session.retryEnabled
        let isPairingBusy = session.isPairingBusy

        VStack(spacing: 12) {
            Text(headline)
                .font(.headline)
            if let caption {
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            switch overlayAction {
            case .retry:
                Button(overlayButtonTitle ?? UICopy.JOURNAL_WINDOW_RETRY) {
                    Task {
                        await session.performHonestyRetry()
                    }
                }
                .disabled(!retryEnabled || isPairingBusy)
                .accessibilityIdentifier(AXID.Journal.Browser.retry)
            case .openSettings:
                Button(overlayButtonTitle ?? UICopy.SETTINGS_SETUP_JOURNAL_APP_ACTION) {
                    session.performHonestyRoute(routeRevoked: routeRevoked)
                }
                .accessibilityIdentifier(AXID.Journal.Browser.openSettings)
            case .connectJournal:
                Button(overlayButtonTitle ?? UICopy.SETTINGS_SETUP_JOURNAL_LINK_ACTION) {
                    session.performHonestyRoute(routeRevoked: routeRevoked)
                }
                .accessibilityIdentifier(AXID.Journal.Browser.connectJournal)
            case .confirmMark:
                Button(overlayButtonTitle ?? MacStrings.macos_desktopstatuspane_confirmthemark()) {
                    session.performHonestyRoute(routeRevoked: routeRevoked)
                }
                .accessibilityIdentifier(AXID.Journal.Browser.confirmMark)
            case .none:
                EmptyView()
            }
        }
        .modifier(JournalWindowCard())
    }
}

/// Covers a kept page until it may be shown again, on the same ground as the lock.
struct JournalReturnCover: View {
    let unverified: Bool
    let retry: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            SetupChromeColor.sheet(for: scheme).ignoresSafeArea()
            if unverified {
                VStack(spacing: 12) {
                    Text(UICopy.JOURNAL_WINDOW_ERROR)
                        .font(.headline)
                    Button(UICopy.JOURNAL_WINDOW_RETRY, action: retry)
                }
                .modifier(JournalWindowCard())
            } else {
                ProgressView(UICopy.JOURNAL_WINDOW_LOADING)
                    .controlSize(.large)
            }
        }
    }
}

/// The ground of the window's own messages, the same as the lock's.
private struct JournalWindowCard: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .padding(24)
            .background(SetupChromeColor.card(for: scheme), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct JournalWebView: NSViewRepresentable {
    @Environment(DashboardDeviceLock.self) private var dashboardLock: DashboardDeviceLock?
    var app: AppState? = nil
    var revision: String? = nil
    let session: JournalWindowSession
    let loadCommand: JournalWindowLoadCommand?
    let openExternalURL: JournalWindowExternalURLOpener
    let websiteDataStore: JournalWindowWebsiteDataStoreProvider
    var websiteDataStoreID: UUID? = nil
    var onMountWebView: (@MainActor @Sendable (UUID) -> Void)? = nil
    var onDismantleWebView: (@MainActor @Sendable (UUID) -> Void)? = nil
    var importIntake: @MainActor () -> (any JournalImportIntake)? = { nil }
    var exportTransferManager: JournalExportTransferManager? = nil
    var transportKind: @MainActor () -> String? = { nil }
    var isCovered: Bool = false
    var tilesAvailable: Bool = false
    var needsTilesRecheck: Bool = false
    var tilesAvailableProvider: (@MainActor () -> Bool)? = nil
    var onTilesRouteVisit: (@MainActor () -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        if let keeper = app?.journalPage, keeper.session === session, let coordinator = keeper.coordinator {
            return coordinator
        }
        return Coordinator(
            session: session,
            openExternalURL: openExternalURL,
            importIntake: importIntake,
            exportTransferManager: exportTransferManager,
            transportKind: transportKind
        )
    }

    /// The web view hides only while `covered`. During a reveal hold it is visible under the
    /// native overlay, so the page can reveal before the overlay drops.
    static func webViewHidden(isCovered: Bool, lock: DashboardDeviceLock?) -> Bool {
        isCovered || lock?.covered == true
    }

    static func applyCoverState(_ covered: Bool, to webView: WKWebView) -> Bool {
        let wasHidden = webView.isHidden
        webView.isHidden = covered
        if covered, let window = webView.window,
           let responder = window.firstResponder as? NSView,
           responder === webView || responder.isDescendant(of: webView) {
            window.makeFirstResponder(nil)
        }
        return wasHidden && !covered
    }

    func makeNSView(context: Context) -> WKWebView {
        if let keeper = app?.journalPage, keeper.coordinator === context.coordinator, let web = keeper.view {
            keeper.remount()
            return web
        }
        if let host = context.coordinator.importHost {
            if let app {
                host.windowRoom = { [weak app] in app?.journalChrome.room ?? .window() }
                host.onMenu = { [weak app] in app?.journalPage.took(menu: $0) }
                host.onEscape = { [weak app] in app?.journalChrome.leaveFullScreen() }
                app.journalChrome.onChange = { [weak app] in app?.journalPage.publishRoom() }
            }
            if let tilesAvailableProvider {
                host.tilesAvailable = tilesAvailableProvider
            }
            if let dashboardLock {
                host.dashboardLock = dashboardLock
                host.openDashboardSettings = { [weak dashboardLock] in
                    dashboardLock?.noteSettingsOpenedFromJournal()
                    guard let appState = AppState.shared else { return }
                    appState.pendingSettingsTab = "dashboardLock"
                    NotificationCenter.default.post(name: .openSettingsWindow, object: nil)
                    orderSolstoneSettingsWindowFront()
                }
                dashboardLock.publish = { [weak host] in host?.publishDashboardState() }
                dashboardLock.pageActivity = { [weak host] in host?.publishDashboardActivity() }
                dashboardLock.notifyScreenLock = { [weak host] in host?.screenLocked() }
            }
        }
        context.coordinator.lastTilesAvailable = tilesAvailable
        context.coordinator.needsTilesRecheck = needsTilesRecheck
        context.coordinator.onTilesRouteVisit = onTilesRouteVisit
        let configuration = Self.makeConfiguration(
            dataStore: websiteDataStore(),
            importHost: context.coordinator.importHost,
            noticeController: AppState.shared?.notices
        )
        let webView = JournalDropWebView(frame: .zero, configuration: configuration)
        if let storeID = websiteDataStoreID {
            context.coordinator.recordMountedDataStore(id: storeID, onDismantle: onDismantleWebView)
            onMountWebView?(storeID)
        }
        webView.importHost = context.coordinator.importHost
        context.coordinator.importHost?.webView = webView
        webView.setAccessibilityIdentifier(AXID.Journal.Browser.webView)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        context.coordinator.observeURL(of: webView)
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsMagnification = false
        webView.setValue(false, forKey: "drawsBackground")
        #if DEBUG
        webView.isInspectable = true
        #else
        // Keep Web Inspector unavailable in release builds.
        webView.isInspectable = false
        #endif
        let hidden = Self.webViewHidden(isCovered: isCovered, lock: dashboardLock)
        _ = Self.applyCoverState(hidden, to: webView)
        if let app {
            app.journalPage.mount(webView, coordinator: context.coordinator, session: session,
                store: websiteDataStoreID, revision: revision,
                valid: Self.makeKeptPageValidity(
                    app: app,
                    webView: webView,
                    revision: revision,
                    websiteDataStoreID: websiteDataStoreID
                ),
                live: { [weak app, weak webView] in
                    guard let port = app?.tunnelLifecycleOwner.sourcePort else { return false }
                    return webView?.url?.host == "127.0.0.1" && webView?.url?.port == port
                })
        }
        AppState.shared?.notices.attachWebView(webView)
        return webView
    }

    internal static func makeKeptPageValidity(
        app: AppState,
        webView: WKWebView?,
        revision: String?,
        websiteDataStoreID: UUID?
    ) -> @MainActor () -> Bool {
        { [weak app, weak webView, revision, websiteDataStoreID] in
            guard let app else { return false }
            if let port = app.tunnelLifecycleOwner.sourcePort, port != webView?.url?.port { return false }
            return app.tunnelLifecycleOwner.currentSourcePairing == revision
                && !app.tunnelLifecycleOwner.ordinaryRouteRevoked
                && app.cachedAdmittedPairingRevision?.revision == revision
                && app.cachedActiveJournalWebsiteDataStoreID() == websiteDataStoreID
        }
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        app?.journalPage.update()
        let hidden = Self.webViewHidden(isCovered: isCovered, lock: dashboardLock)
        if Self.applyCoverState(hidden, to: webView) {
            dashboardLock?.publish?()
        }
        context.coordinator.needsTilesRecheck = needsTilesRecheck
        context.coordinator.onTilesRouteVisit = onTilesRouteVisit
        if context.coordinator.lastTilesAvailable != tilesAvailable {
            context.coordinator.lastTilesAvailable = tilesAvailable
            context.coordinator.importHost?.syncTilesAvailability()
        }
        context.coordinator.seam.update(session: session, openExternalURL: openExternalURL)
        guard let loadCommand = context.coordinator.seam.prepareLoadCommandForUpdate(loadCommand) else { return }

        context.coordinator.loadAfterCapabilityCookie(loadCommand, webView: webView)
    }

    static func isWindowForegroundState(
        hasWindow: Bool,
        windowVisible: Bool,
        miniaturized: Bool,
        isKeyOrSheetParent: Bool,
        appActive: Bool,
        appHidden: Bool,
        covered: Bool
    ) -> Bool {
        hasWindow && windowVisible && !miniaturized && isKeyOrSheetParent
            && appActive && !appHidden && !covered
    }

    @MainActor
    static func isWindowForeground(
        window: NSWindow?,
        appActive: Bool,
        appHidden: Bool,
        covered: Bool
    ) -> Bool {
        guard let window else { return false }
        return isWindowForegroundState(
            hasWindow: true,
            windowVisible: window.isVisible,
            miniaturized: window.isMiniaturized,
            isKeyOrSheetParent: window.isKeyWindow || NSApp?.keyWindow?.sheetParent === window,
            appActive: appActive,
            appHidden: appHidden,
            covered: covered
        )
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        guard let keeper = coordinator.keeper else {
            destroy(webView, coordinator: coordinator)
            return
        }
        if keeper.view === webView && !keeper.keeps(webView) { keeper.retire() }
    }

    static func destroy(_ webView: WKWebView, coordinator: Coordinator) {
        AppState.shared?.notices.detachWebView(webView)
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        coordinator.tearDown()
        webView.configuration.userContentController.removeAllUserScripts()
        webView.loadHTMLString("", baseURL: nil)
        coordinator.releaseMountedDataStore()
    }

    static func makeConfiguration(
        dataStore: WKWebsiteDataStore,
        hostContractBytes: Data? = JournalWebHostContract.packagedBytes(),
        logSink: any ClassifiedLogSinking = LoggerClassifiedLogSink.journal,
        importHost: JournalImportHost? = nil,
        noticeController: NoticeController? = nil
    ) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        configuration.userContentController = WKUserContentController()
        configuration.userContentController.removeAllUserScripts()
        if let importHost {
            // Page world, so the journal page can reach it; the host answers only the top
            // document on the live origin, and its script is installed per load for that origin.
            configuration.userContentController.addScriptMessageHandler(importHost, contentWorld: .page, name: JournalImportHost.handlerName)
        }
        if let noticeController {
            noticeController.registerBridge(on: configuration.userContentController)
        }
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.allowsAirPlayForMediaPlayback = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        if let product = JournalWebHostContract.userAgentProduct(from: hostContractBytes, logSink: logSink) {
            configuration.applicationNameForUserAgent = product
        }
        return configuration
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        weak var keeper: JournalPageKeeper?
        let seam: JournalWindowWebViewSeam
        let panels = JournalWebPanels()
        let downloads: JournalWindowDownloads
        let importHost: JournalImportHost?
        private var pendingLoadGeneration: UInt64?
        private var pendingCookieTask: Task<Void, Never>?
        private var mountedDataStoreID: UUID?
        private var onDismantleDataStore: (@MainActor @Sendable (UUID) -> Void)?
        private var urlObservation: NSKeyValueObservation?
        /// What the coming document's response said. It counts once that document is on screen.
        private var nextFillsWindow: Bool?
        var lastTilesAvailable = false
        var needsTilesRecheck = false
        var onTilesRouteVisit: (() -> Void)?
        private var isTornDown = false

        static func isTilesRoutePath(_ path: String) -> Bool {
            path == "/app/tiles" || path.hasPrefix("/app/tiles/")
        }

        func noteTilesRouteVisitIfNeeded(path: String) {
            guard Self.isTilesRoutePath(path), needsTilesRecheck else { return }
            onTilesRouteVisit?()
        }

        func observeURL(of webView: WKWebView) {
            urlObservation?.invalidate()
            urlObservation = webView.observe(\.url, options: [.new]) { [weak self, weak webView] _, _ in
                Task { @MainActor in
                    guard let self, let webView, !self.isTornDown, let path = webView.url?.path else { return }
                    self.keeper?.session?.rememberReadingPlace(webView.url)
                    self.noteTilesRouteVisitIfNeeded(path: path)
                }
            }
        }

        init(
            session: JournalWindowSession,
            openExternalURL: @escaping JournalWindowExternalURLOpener,
            importIntake: @escaping @MainActor () -> (any JournalImportIntake)? = { nil },
            exportTransferManager: JournalExportTransferManager? = nil,
            transportKind: @escaping @MainActor () -> String? = { nil },
            importContract: JournalImportContract? = JournalImportContract.packaged(),
            authContract: JournalAuthContract? = JournalAuthContract.packaged(),
            authListener: @escaping LoopbackListenerFactory = LoopbackOAuthListener.init(host:path:port:),
            exportContract: JournalExportContract? = JournalExportContract.packaged(),
            downloadSavePanel: @escaping JournalWindowDownloads.SavePanelPresenter = JournalWindowDownloads.defaultSavePanelPresenter,
            onDownloadCompletion: (@MainActor (JournalWindowDownloads.CompletionEvent) -> Void)? = nil
        ) {
            let seam = JournalWindowWebViewSeam(session: session, openExternalURL: openExternalURL)
            self.seam = seam
            self.downloads = JournalWindowDownloads(
                currentBaseURL: { [weak seam] in seam?.currentBaseURL },
                presentSavePanel: downloadSavePanel,
                onCompletion: onDownloadCompletion
            )
            let authHost = authContract.map { contract in
                JournalAuthHost(contract: contract, openExternalURL: openExternalURL, listenerFactory: authListener)
            }
            let exportHost = exportContract.flatMap { contract in
                exportTransferManager.map { manager in
                    JournalExportHost(
                        contract: contract,
                        manager: manager,
                        liveBaseURL: { [weak seam] in seam?.currentBaseURL },
                        transportKind: transportKind
                    )
                }
            }
            importHost = importContract.map { contract in
                JournalImportHost(
                    contract: contract,
                    authHost: authHost,
                    exportHost: exportHost,
                    intake: importIntake,
                    liveBaseURL: { [weak seam] in seam?.currentBaseURL }
                )
            }
        }

        func recordMountedDataStore(id: UUID, onDismantle: (@MainActor @Sendable (UUID) -> Void)?) {
            mountedDataStoreID = id
            onDismantleDataStore = onDismantle
        }

        func releaseMountedDataStore() {
            guard let id = mountedDataStoreID else { return }
            let callback = onDismantleDataStore
            mountedDataStoreID = nil
            onDismantleDataStore = nil
            callback?(id)
        }

        func tearDown() {
            guard !isTornDown else { return }
            isTornDown = true
            urlObservation?.invalidate()
            urlObservation = nil
            pendingCookieTask?.cancel()
            pendingCookieTask = nil
            panels.tearDown()
            downloads.tearDown()
            seam.tearDown()
            importHost?.tearDown()
        }

        /// Every app-initiated load first sets the loopback capability cookie in
        /// this web view's store and waits for it, so the load and every request
        /// its page makes carry it. A newer command or a teardown arriving while
        /// the cookie is set supersedes this one.
        func loadAfterCapabilityCookie(_ command: JournalWindowLoadCommand, webView: WKWebView) {
            guard pendingLoadGeneration != command.generation else { return }
            pendingLoadGeneration = command.generation
            pendingCookieTask?.cancel()
            let cookieStore = webView.configuration.websiteDataStore.httpCookieStore
            pendingCookieTask = Task { @MainActor [weak self, weak webView] in
                await setLoopbackCapabilityCookie(for: command.url, in: cookieStore)
                guard let self, let webView, !self.isTornDown, !Task.isCancelled,
                      self.pendingLoadGeneration == command.generation
                else { return }
                logJournalWindowLoad(command.url)
                self.importHost?.ensureExportEmitterAttached()
                self.importHost?.install(on: webView.configuration.userContentController, for: command.baseURL)
                AppState.shared?.notices.ensureBridgeScript(on: webView)
                let navigation = webView.load(URLRequest(url: command.url))
                self.seam.registerAppInitiatedLoad(navigation: navigation, generation: command.generation, command: command)
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            let result = seam.decideNavigationAction(
                requestURL: navigationAction.request.url,
                targetFrameIsMainFrame: navigationAction.targetFrame?.isMainFrame,
                targetFrameIsNil: navigationAction.targetFrame == nil,
                shouldPerformDownload: navigationAction.shouldPerformDownload,
                isUserInitiated: Self.isUserInitiatedNavigation(navigationAction.navigationType)
            )

            switch result {
            case .allow:
                decisionHandler(.allow)
            case .download:
                decisionHandler(.download)
            case .cancel:
                decisionHandler(.cancel)
            case .loadInCurrentWindow(let command):
                loadInCurrentWindow(command, webView: webView)
                decisionHandler(.cancel)
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void
        ) {
            if navigationResponse.isForMainFrame, let http = navigationResponse.response as? HTTPURLResponse,
               [401, 403].contains(http.statusCode), let keeper, keeper.view === webView {
                decisionHandler(.cancel)
                keeper.session?.websiteDataStoreDidChange()
                keeper.retire()
                return
            }
            let contentDisposition = (navigationResponse.response as? HTTPURLResponse)?
                .value(forHTTPHeaderField: "Content-Disposition")
            switch seam.decideNavigationResponse(
                canShowMIMEType: navigationResponse.canShowMIMEType,
                responseURL: navigationResponse.response.url,
                contentDisposition: contentDisposition,
                isForMainFrame: navigationResponse.isForMainFrame
            ) {
            case .allow:
                if navigationResponse.isForMainFrame {
                    nextFillsWindow = JournalWindowWords.areSpoken(inContentType: (navigationResponse.response as? HTTPURLResponse)?
                        .value(forHTTPHeaderField: "Content-Type"))
                }
                decisionHandler(.allow)
            case .download:
                decisionHandler(.download)
            case .cancel:
                decisionHandler(.cancel)
            }
        }

        func webView(
            _ webView: WKWebView,
            navigationAction: WKNavigationAction,
            didBecome download: WKDownload
        ) {
            downloads.adopt(download, from: webView)
        }

        func webView(
            _ webView: WKWebView,
            navigationResponse: WKNavigationResponse,
            didBecome download: WKDownload
        ) {
            downloads.adopt(download, from: webView)
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            nextFillsWindow = nil
            importHost?.provisionalNavigationStarted()
            seam.didStartProvisionalNavigation(navigation)
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            if !isTornDown {
                importHost?.ensureExportEmitterAttached()
            }
            importHost?.mainFrameCommitted()
            keeper?.committed(fillsWindow: nextFillsWindow)
            nextFillsWindow = nil
            importHost?.syncTilesAvailability()
            if let path = webView.url?.path {
                noteTilesRouteVisitIfNeeded(path: path)
            }
            seam.didCommit(navigation: navigation, committedDocumentURL: webView.url)
            let published = AppState.shared?.notices.refreshWindowVisibility() ?? false
            if !published {
                AppState.shared?.notices.publishNoticeHost()
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            importHost?.syncTilesAvailability()
            seam.didFinish(navigation: navigation)
            keeper?.finished()
            keeper?.followGround()
            keeper?.session?.rememberReadingPlace(webView.url)
            let published = AppState.shared?.notices.refreshWindowVisibility() ?? false
            if !published {
                AppState.shared?.notices.publishNoticeHost()
            }
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            seam.didFail(navigation: navigation, error: error)
            if !JournalWindowPolicy.isSelfInflictedCancellation(error) {
                AppState.shared?.notices.noteNavigationFailed()
            }
            AppState.shared?.notices.refreshWindowVisibility(deliverPending: false)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            seam.didFail(navigation: navigation, error: error)
            if !JournalWindowPolicy.isSelfInflictedCancellation(error) {
                AppState.shared?.notices.noteNavigationFailed()
            }
            AppState.shared?.notices.refreshWindowVisibility(deliverPending: false)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            guard !isTornDown else { return }
            importHost?.handleProcessTerminated()
            downloads.cancelActive()
            seam.contentProcessTerminated()
            keeper?.processEnded()
            AppState.shared?.notices.noteNavigationFailed()
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            let result = seam.decideNewWindowNavigationAction(
                requestURL: navigationAction.request.url,
                targetFrameIsMainFrame: navigationAction.targetFrame?.isMainFrame,
                targetFrameIsNil: true,
                shouldPerformDownload: navigationAction.shouldPerformDownload,
                isUserInitiated: Self.isUserInitiatedNavigation(navigationAction.navigationType)
            )
            switch result {
            case .loadInCurrentWindow(let command):
                loadInCurrentWindow(command, webView: webView)
            case .allow, .download, .cancel:
                break
            }
            return nil
        }

        func webView(
            _ webView: WKWebView,
            requestMediaCapturePermissionFor origin: WKSecurityOrigin,
            initiatedByFrame frame: WKFrameInfo,
            type: WKMediaCaptureType,
            decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void
        ) {
            decisionHandler(.deny)
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptAlertPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo
        ) async {
            _ = await panels.present(.alert, message: message, over: webView)
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptConfirmPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo
        ) async -> Bool {
            await panels.present(.confirm, message: message, over: webView) != .cancelled
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptTextInputPanelWithPrompt prompt: String,
            defaultText: String?,
            initiatedByFrame frame: WKFrameInfo
        ) async -> String? {
            switch await panels.present(.prompt(defaultText: defaultText), message: prompt, over: webView) {
            case .accepted(let text):
                return text ?? ""
            case .cancelled:
                return nil
            }
        }

        /// A file input on a journal page, for a journal without the import handoff and for the
        /// folder chooser that grants the journal a folder.
        func webView(
            _ webView: WKWebView,
            runOpenPanelWith parameters: WKOpenPanelParameters,
            initiatedByFrame frame: WKFrameInfo
        ) async -> [URL]? {
            let panel = NSOpenPanel()
            panel.allowsMultipleSelection = parameters.allowsMultipleSelection
            panel.canChooseDirectories = parameters.allowsDirectories
            panel.canChooseFiles = !parameters.allowsDirectories
            panel.resolvesAliases = true
            let response: NSApplication.ModalResponse
            if let window = webView.window {
                response = await panel.beginSheetModal(for: window)
            } else {
                response = await withCheckedContinuation { continuation in
                    panel.begin { continuation.resume(returning: $0) }
                }
            }
            return response == .OK ? panel.urls : nil
        }

        private func loadInCurrentWindow(_ command: JournalWindowLoadCommand, webView: WKWebView) {
            loadAfterCapabilityCookie(command, webView: webView)
        }

        private static func isUserInitiatedNavigation(_ navigationType: WKNavigationType) -> Bool {
            switch navigationType {
            case .linkActivated, .formSubmitted, .backForward, .reload:
                return true
            case .formResubmitted, .other:
                return false
            @unknown default:
                return false
            }
        }

    }
}
