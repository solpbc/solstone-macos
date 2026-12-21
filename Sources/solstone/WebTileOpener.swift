// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import Foundation
import Observation
import TileHostKit

/// The one way into a tile on this Mac. A `home` card calls `open(tileId:manifestCid:title:)`,
/// the dashboard's `tile.open` and `solstone://tile/<id>` call `open(tileId:title:entry:)`; all
/// of them run the same flow and show the tile in its own window, one at a time.
@MainActor
final class WebTileOpener: WebTileOpenEnvironment {
    static let shared = WebTileOpener()

    private(set) var flow: WebTileOpenFlow!
    weak var appState: AppState?
    private var window: WebTileWindowController?

    private init() {
        flow = WebTileOpenFlow(environment: self, cache: .default())
        // Until there is a window, its screen-lock observers cannot hear a lock.
        _ = NotificationCenter.default.addObserver(
            forName: NSApplication.willResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.window == nil, let lock = self.appState?.dashboardLock,
                      !lock.journalWindowOpen else { return }
                lock.appResignedActive()
            }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for (center, name) in [
            (workspace, NSWorkspace.willSleepNotification),
            (workspace, NSWorkspace.sessionDidResignActiveNotification),
            (DistributedNotificationCenter.default() as NotificationCenter, Notification.Name("com.apple.screenIsLocked")),
        ] {
            _ = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // A dismissal removes the window observer. Retire the tile-only
                    // admission before dismissing, even between windows on a reload.
                    if let lock = self.appState?.dashboardLock, !lock.journalWindowOpen { lock.screenLocked() }
                    self.flow.lockFired()
                }
            }
        }
    }

    /// `home` cards: `tileId` is the only input relied on; `manifestCid` and `title` are hints.
    @discardableResult
    func open(tileId: String, manifestCid: String, title: String) async -> WebTileOpenResult {
        await open(tileId: tileId, title: title, entry: .card)
    }

    @discardableResult
    func open(tileId: String, title: String, entry: WebTileEntry) async -> WebTileOpenResult {
        await flow.open(tileId: tileId, title: title, entry: entry)
    }

    /// Whether the dashboard may be told `tile.open` exists: the paired journal says it has tiles.
    var tilesAvailable: Bool {
        appState?.tilePins?.tilesAvailable ?? false
    }

    func isTileWindow(_ candidate: NSWindow?) -> Bool {
        guard let candidate, let window = window?.window else { return false }
        return candidate === window || candidate.sheetParent === window
    }

    var hasTileWindow: Bool { window != nil }

    /// The dashboard covered itself on its own (the journal's PIN timer): an open tile goes too.
    func dashboardCovered() {
        flow.lockFired()
    }

    /// The journal window closed. With this Mac's own unlock on, the tile window keeps its own
    /// watch and stays. With only the journal's PIN, nothing here can time it out, so it goes.
    func journalWindowClosed() {
        guard let lock = appState?.dashboardLock else { return }
        Self.journalWindowClosed(flow: flow, lock: lock)
    }

    static func journalWindowClosed(flow: WebTileOpenFlow, lock: DashboardDeviceLock) {
        guard !(lock.enabled && lock.supported), flow.journalLockRequired else { return }
        flow.lockFired()
    }

    /// Unpaired, or paired with another journal: close the tile and empty the package cache.
    func forgetJournal() {
        flow.lockFired()
        WebTileBlobCache.default()?.forgetJournal()
    }

    // MARK: WebTileOpenEnvironment

    func transport() -> (any WebTileTransport)? {
        appState?.tilePins?.route.map { WebTileClient(base: $0.base) }
    }

    func pairingIdentity() -> String? {
        appState?.tilePins?.route?.identity
    }

    /// How long a link that launched the app waits for its connection to the journal.
    static let linkWait: Duration = .seconds(10)

    func tilesState(entry: WebTileEntry) async -> WebTilesState {
        if entry == .link, appState?.canOfferLocalJournal == true { return .offline }
        guard let pins = appState?.tilePins else { return .off }
        if entry == .link, pins.route == nil {
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: Self.linkWait)
            while pins.route == nil, clock.now < deadline, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        if pins.availability == .unknown {
            // No answer yet: one status read for this open, fed back into the tiles client.
            await pins.checkNow()
        }
        switch pins.availability {
        case .on, .unreadable: return .on(lockRevision: pins.dashboardLockRevision)
        case .off: return .off
        case .unavailable: return .refused
        case .unknown: return .offline
        }
    }

    func refreshStatus() async {
        await appState?.tilePins?.checkNow()
    }

    func admit(entry: WebTileEntry, journalLockOn: Bool) async -> WebTileAdmission {
        guard let appState else { return .refused }
        let lock = appState.dashboardLock
        lock.refresh()
        // An unlock left from earlier counts only while it's still inside its timeout.
        lock.expire()
        // The dashboard's own lock stands in front of its `open`; a covered page can't ask.
        if entry == .dashboard {
            if lock.enabled && lock.supported {
                guard lock.admitted else { return .refused }
                return .confirm { lock.expire(); return lock.admitted }
            }
            guard !journalLockOn || lock.journalWindowOpen else { return .refused }
            return .confirm {
                !(lock.enabled && lock.supported) && (!journalLockOn || lock.journalWindowOpen)
            }
        }
        if lock.enabled && lock.supported {
            if lock.admitted { return .confirm { lock.expire(); return lock.admitted } }
            return await lock.verifyTile()
        }
        if journalLockOn {
            // This Mac has no unlock of its own turned on: the journal's PIN page is the lock.
            if let destination = JournalWindowDestination(path: "/app/tiles/") {
                appState.requestOpenJournal(destination)
            }
            return .handedToJournal
        }
        return .confirm { !lock.enabled || !lock.supported }
    }

    private struct DescriptorOrigin: Decodable { let origin: TilePinOrigin? }

    func origin(tileId: String, descriptor: Data) -> String? {
        if let pin = appState?.tilePins?.pins.first(where: { $0.tile_id == tileId }) {
            return tileOriginLine(pin.origin)
        }
        // Not pinned: where the journal says the package came from. The name in the bar is the
        // tile author's; this line isn't.
        guard let origin = (try? JSONDecoder().decode(DescriptorOrigin.self, from: descriptor))?.origin else { return nil }
        return tileOriginLine(origin)
    }

    func present(_ session: WebTileSession) {
        let controller = windowController()
        controller.show(session)
        NSApp.activate()
    }

    func present(notice: WebTileNotice, tileId: String, title: String) {
        let text = switch notice {
        case .offline: appState?.canOfferLocalJournal == true ? MacStrings.macos_local_tile() : MacStrings.macos_webtile_offline()
        case .closed: MacStrings.macos_webtile_closed()
        case .busy: MacStrings.macos_webtile_busy()
        case .cantOpen: MacStrings.macos_webtile_cantopen()
        }
        appState?.dashboardLock.tileDismissed()
        windowController().show(notice: text, tileId: tileId, title: title)
        NSApp.activate()
    }

    func dismissTile() {
        window?.dismiss()
        window = nil
        appState?.dashboardLock.tileDismissed()
    }

    func openRecord(_ record: WebTileRecordPath) {
        guard let destination = JournalWindowDestination(tileRecord: record) else { return }
        appState?.requestOpenJournal(destination)
        bringJournalWindowToFront()
    }

    func tileOpenChanged(_ open: Bool) {
        appState?.tilePins?.setTileOpen(open)
    }

    // MARK: window

    private func windowController() -> WebTileWindowController {
        if let window { return window }
        let controller = WebTileWindowController(lock: appState?.dashboardLock)
        controller.onOwnerClose = { [weak self, weak controller] in
            guard let self, self.window === controller else { return }
            self.window = nil
            self.flow.close(.owner)
            // Closing the last window that shows journal data locks, as closing the journal
            // window does: the next card or link asks again.
            self.appState?.dashboardLock.tileDismissed()
        }
        controller.onLock = { [weak self] in self?.flow.lockFired() }
        controller.onReload = { [weak self] tileId, title in
            self?.flow.queueReload(tileId: tileId, title: title)
        }
        controller.onManage = { [weak self] in
            guard let destination = JournalWindowDestination(path: "/app/tiles/") else { return }
            self?.appState?.requestOpenJournal(destination)
            bringJournalWindowToFront()
        }
        controller.onUnpin = { [weak self] tileId in
            Task { @MainActor in
                guard let pins = self?.appState?.tilePins else { return }
                self?.window?.hideUnpinFailure()
                pins.unpinFailed = false
                guard await pins.unpin(tileId: tileId) == .failed else { return }
                Self.showUnpinFailure(tileId: tileId, window: self?.window, pins: pins)
            }
        }
        window = controller
        return controller
    }

    /// The window may have closed, or moved on to another tile, before the journal answered. Then
    /// `home` says it, as long as the tile's card is still there to try again.
    static func showUnpinFailure(tileId: String, window: WebTileWindowController?, pins: TilePins) {
        if window?.showUnpinFailure(tileId: tileId) == true { return }
        pins.unpinFailed = pins.pins.contains { $0.tile_id == tileId }
    }
}

extension JournalWindowDestination {
    /// A record a tile asked to open, already checked by `WebTileRecordPath`.
    init?(tileRecord record: WebTileRecordPath) {
        self.init(path: record.path, query: record.query, fragment: record.fragment)
    }
}

/// The tile's own window: the package name and origin in the title bar, `reload` and
/// `more options` in a toolbar our process draws, and the tile under them. The tile has no
/// handle on any of it.
@MainActor
final class WebTileWindowController: NSObject, NSWindowDelegate, NSToolbarDelegate {
    static let identifier = NSUserInterfaceItemIdentifier("solstone-web-tile")
    private static let reloadItem = NSToolbarItem.Identifier("solstone.webtile.reload")
    private static let moreItem = NSToolbarItem.Identifier("solstone.webtile.more")

    let window: NSWindow
    private let container = NSView()
    /// Our own line above the tile, there only after removing the tile from `home` failed.
    private let unpinFailure = NSView()
    private weak var lock: DashboardDeviceLock?
    private var session: WebTileSession?
    private var tileId = ""
    private var title = ""
    private var dismissing = false
    private var monitor: Any?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var idleTimer: Timer?
    private var watching = false
    private var observingLock = false
    private var lastActivity = Date()
    /// Owner input in this window only, for the journal lock's own timeout.
    let idle = WebTileIdleWatch()

    internal var needsIdleTimer: Bool {
        Self.needsIdleTimer(
            lock: lock,
            hasSession: session != nil,
            lockRevision: session?.lockRevision
        )
    }

    internal static func needsIdleTimer(
        lock: DashboardDeviceLock?,
        hasSession: Bool,
        lockRevision: String?
    ) -> Bool {
        let deviceLockOn = lock.map { $0.enabled && $0.supported } ?? false
        let journalLockOn = hasSession && WebTilesState.journalLockOn(lockRevision)
        return deviceLockOn || journalLockOn
    }

#if DEBUG || SOLSTONE_TEST_SUPPORT
    internal var isIdleTimerActiveForTesting: Bool { idleTimer != nil }
    internal var unpinFailureForTesting: NSView { unpinFailure }
    internal var containerForTesting: NSView { container }
#endif

    var onOwnerClose: (() -> Void)?
    var onLock: (() -> Void)?
    var onReload: ((String, String) -> Void)?
    var onManage: (() -> Void)?
    var onUnpin: ((String) -> Void)?

    init(lock: DashboardDeviceLock?) {
        self.lock = lock
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let size = NSSize(width: min(900, screen.width * 0.9), height: min(700, screen.height * 0.9))
        window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        super.init()
        window.identifier = Self.identifier
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.minSize = NSSize(width: 320, height: 240)
        window.setFrameAutosaveName("")
        window.contentView = contentStack()
        window.delegate = self
        let toolbar = NSToolbar(identifier: "solstone.webtile.toolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.center()
        watchLock()
    }

    private func contentStack() -> NSView {
        let label = NSTextField(wrappingLabelWithString: MacStrings.macos_deck_unpinfailed())
        label.font = .preferredFont(forTextStyle: .caption1)
        label.textColor = .systemRed
        label.translatesAutoresizingMaskIntoConstraints = false
        unpinFailure.addSubview(label)
        unpinFailure.isHidden = true
        let stack = NSStackView(views: [unpinFailure, container])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.distribution = .fill
        stack.spacing = 0
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: unpinFailure.topAnchor, constant: 8),
            label.bottomAnchor.constraint(equalTo: unpinFailure.bottomAnchor, constant: -8),
            label.leadingAnchor.constraint(equalTo: unpinFailure.leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(equalTo: unpinFailure.trailingAnchor, constant: -16),
            unpinFailure.widthAnchor.constraint(equalTo: stack.widthAnchor),
            container.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        return stack
    }

    /// False when this window isn't showing that tile any more, so nothing was said.
    func showUnpinFailure(tileId: String) -> Bool {
        guard !dismissing, tileId == self.tileId else { return false }
        unpinFailure.isHidden = false
        return true
    }

    func hideUnpinFailure() {
        unpinFailure.isHidden = true
    }

    func show(_ session: WebTileSession) {
        clearContent()
        self.session = session
        reconcileIdleTimer()
        tileId = session.tileId
        title = session.descriptor.title
        window.title = title
        window.subtitle = session.origin ?? ""
        present()
        guard let host = session.host else { return }
        Task { @MainActor [weak self, weak session] in
            do {
                let view = try await host.open(frame: self?.container.bounds ?? .zero)
                guard let self, let session, session.isOpen, self.session === session else { return }
                view.frame = self.container.bounds
                view.autoresizingMask = [.width, .height]
                self.container.addSubview(view)
            } catch {
                session?.close(.ended)
            }
        }
    }

    func show(notice: String, tileId: String, title: String) {
        clearContent()
        session = nil
        reconcileIdleTimer()
        self.tileId = tileId
        self.title = title
        window.title = title
        window.subtitle = ""
        let label = NSTextField(wrappingLabelWithString: notice)
        label.alignment = .center
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            label.widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor, constant: -48),
        ])
        present()
    }

    /// The flow closed the tile (lock, or the tile went away): the window goes without asking.
    func dismiss() {
        dismissing = true
        stopWatching()
        clearContent()
        window.close()
    }

    private func present() {
        window.contentView?.layoutSubtreeIfNeeded()
        window.makeKeyAndOrderFront(nil)
        lastActivity = Date()
        idle.input()
    }

    private func clearContent() {
        hideUnpinFailure()
        container.subviews.forEach { $0.removeFromSuperview() }
    }

    // MARK: NSWindowDelegate

    func windowDidBecomeKey(_ notification: Notification) {
        lastActivity = Date()
        // With the journal window open, its lifecycle counts this window as the journal view.
        guard let lock, !lock.journalWindowOpen else { return }
        lock.setActive(true)
    }

    func windowDidResignKey(_ notification: Notification) {
        Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, !self.dismissing, let lock = self.lock, !lock.journalWindowOpen,
                  !self.window.isKeyWindow
            else { return }
            lock.setActive(false)
        }
    }

    func windowWillClose(_ notification: Notification) {
        stopWatching()
        clearContent()
        guard !dismissing else { return }
        dismissing = true
        onOwnerClose?()
    }

    // MARK: lock

    /// Closing the journal window leaves this window open, so it keeps its own watch: the screen
    /// or session locking, sleep, and this Mac's dashboard unlock timing out while neither window
    /// has been used. While no journal window is open, it also drives the lock's focus, activity
    /// and expiry, as the journal window's lifecycle would.
    private func watchLock() {
        watching = true
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        for (center, name) in [
            (workspace, NSWorkspace.willSleepNotification),
            (workspace, NSWorkspace.sessionDidResignActiveNotification),
            (distributed as NotificationCenter, Notification.Name("com.apple.screenIsLocked")),
        ] {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // The journal window's lifecycle locks for itself; without it, this window does.
                    if let lock = self.lock, !lock.journalWindowOpen { lock.screenLocked() }
                    self.onLock?()
                }
            }
            observers.append((center, token))
        }
        let resign = NotificationCenter.default.addObserver(
            forName: NSApplication.willResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let lock = self.lock else { return }
                if !lock.journalWindowOpen { lock.appResignedActive() }
                guard Self.timed(lock), lock.interval == 0 else { return }
                self.onLock?()
            }
        }
        observers.append((NotificationCenter.default, resign))
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel]) { [weak self] event in
            guard let self else { return event }
            if event.window === self.window || findJournalWindow(in: [event.window].compactMap { $0 }) != nil {
                self.lastActivity = Date()
                if event.window === self.window { self.idle.input() }
                if event.window === self.window, let lock = self.lock { lock.tileActivity() }
            }
            return event
        }
        reconcileIdleTimer()
        startLockObservation()
    }

    private func startLockObservation() {
        guard watching, !observingLock, lock != nil else { return }
        observingLock = true
        trackNextLockChange()
    }

    private func trackNextLockChange() {
        guard watching, observingLock, let lock else {
            observingLock = false
            return
        }
        withObservationTracking {
            _ = lock.enabled
            _ = lock.supported
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.watching, self.observingLock else { return }
                self.reconcileIdleTimer()
                self.trackNextLockChange()
            }
        }
    }

    internal func reconcileIdleTimer() {
        guard watching, needsIdleTimer else {
            idleTimer?.invalidate()
            idleTimer = nil
            return
        }
        guard idleTimer == nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // The dashboard lock, kept here: either lock on and idle past its timeout, the tile goes.
                if let session = self.session,
                   self.idle.expired(
                       lockRevision: session.lockRevision,
                       deviceLockOn: self.lock.map { $0.enabled && $0.supported } ?? false,
                       policySeconds: self.lock?.journalTimeoutSeconds
                   ) {
                    self.onLock?()
                    return
                }
                guard let lock = self.lock else { return }
                if !lock.journalWindowOpen { lock.expire() }
                guard lock.enabled, lock.supported, lock.interval > 0,
                      Date().timeIntervalSince(self.lastActivity) >= lock.interval
                else { return }
                self.onLock?()
            }
        }
        timer.tolerance = 0.25
        idleTimer = timer
    }

    /// Leaving the app closes the tile when this Mac's unlock or the journal's PIN times out at
    /// once.
    static func timed(_ lock: DashboardDeviceLock) -> Bool {
        (lock.enabled && lock.supported) || lock.pinEnabled
    }

    private func stopWatching() {
        watching = false
        observingLock = false
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        idleTimer?.invalidate()
        idleTimer = nil
    }

    // MARK: toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, Self.reloadItem, Self.moreItem]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch itemIdentifier {
        case Self.reloadItem:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            let label = MacStrings.macos_webtile_bar_reload()
            item.label = label
            item.toolTip = label
            item.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: label)
            item.target = self
            item.action = #selector(reload)
            return item
        case Self.moreItem:
            let item = NSMenuToolbarItem(itemIdentifier: itemIdentifier)
            let label = MacStrings.macos_webtile_bar_more()
            item.label = label
            item.toolTip = label
            item.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: label)
            item.showsIndicator = false
            let menu = NSMenu()
            menu.addItem(withTitle: MacStrings.macos_webtile_menu_reload(), action: #selector(reload), keyEquivalent: "").target = self
            menu.addItem(withTitle: MacStrings.macos_webtile_menu_manage(), action: #selector(manage), keyEquivalent: "").target = self
            menu.addItem(withTitle: MacStrings.macos_deck_tile_menu_unpin(), action: #selector(unpin), keyEquivalent: "").target = self
            item.menu = menu
            return item
        default:
            return nil
        }
    }

    @objc private func reload() {
        guard WebTileID.isValid(tileId) else { return }
        onReload?(tileId, title)
    }

    @objc private func manage() {
        onManage?()
    }

    @objc private func unpin() {
        guard WebTileID.isValid(tileId) else { return }
        onUnpin?(tileId)
    }
}
