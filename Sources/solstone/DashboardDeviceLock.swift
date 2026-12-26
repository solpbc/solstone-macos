// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import Combine
import JournalMarkKit
import LocalAuthentication
import SetupChrome
import SwiftUI

@MainActor
@Observable
final class DashboardDeviceLock {
    enum Action { case enable, disable, unlock }

    private(set) var enabled: Bool
    private(set) var supported = false
    private(set) var hasTouchID = false
    private(set) var admitted = false
    private(set) var active = false
    private(set) var checking = false
    private(set) var failed = false
    private(set) var toggleFailed = false
    private(set) var pinEnabled = false
    private(set) var pinHandoffPending = false
    private(set) var interval: TimeInterval = 300
    /// The native cover stays up after admission until the page reports it has revealed.
    private(set) var revealPending = false
    /// The current document sent a version 1 policy, so it will report when it reveals.
    private(set) var documentSentPolicy = false
    /// The journal lock's timeout from the last policy any journal page sent, for an open tile
    /// to time out by. Kept across page loads, dropped with the journal.
    private(set) var journalTimeoutSeconds: Int?
    private var revealTicket = 0
    static let revealFallback: TimeInterval = 2
    private var lastUse: Date?
    private var settingsOpenedFromJournal = false
    private var awaitingFocusReturnUntil: Date?
    private var generation = 0
    private var attempt: LAContext?
    // Only a live open holds this proof. It follows the same deadlines as the
    // journal, but an abandoned open can neither admit nor lock the journal.
    private final class TileProof {
        var lastUse: Date?
        var focusDeadline: Date?
    }
    @ObservationIgnored private weak var pendingTile: TileProof?
    static let focusReturnGrace: TimeInterval = 30
    @ObservationIgnored var publish: (() -> Void)?
    /// Tells the open journal page that its owner is using this journal, from the tile window.
    @ObservationIgnored var pageActivity: (() -> Void)?
    @ObservationIgnored var notifyScreenLock: (() -> Void)?
    /// An open tile is part of the journal view: every loss of admission closes it. Closing the
    /// journal window is the one exception; `journalClosed` hears about that instead.
    @ObservationIgnored var closeTiles: (() -> Void)?
    @ObservationIgnored var journalClosed: (() -> Void)?
    /// Whether the journal window's lifecycle is running. While it isn't, an open tile window
    /// drives focus, activity and expiry itself.
    @ObservationIgnored private(set) var journalWindowOpen = false

    func journalWindowOpened() {
        journalWindowOpen = true
    }
    private let save: (Bool) -> Void
    private let now: () -> Date
    private let capability: () -> (Bool, Bool)
    private let verify: @MainActor (LAContext, String) async -> Bool
    private let schedule: @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> Void

    // Current-host defaults keep the switch with the Mac, outside journal configuration.
    static let preference = "dashboardDeviceUnlock"
    convenience init() {
        let key = Self.preference as CFString
        let domain = SolstoneIdentity.bundleIdentifier as CFString
        self.init(enabled: CFPreferencesCopyValue(key, domain, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost) as? Bool ?? false,
                  save: { value in
                      CFPreferencesSetValue(key, value ? kCFBooleanTrue : kCFBooleanFalse, domain, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
                      CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
                  }, capability: {
                      let context = LAContext()
                      let usable = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
                      let biometric = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
                      return (usable, biometric && context.biometryType == .touchID)
                  }, verify: { context, reason in
                      let accepted = await withCheckedContinuation { result in
                          context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { accepted, _ in
                              result.resume(returning: accepted)
                          }
                      }
                      // After its prompt macOS returns to the app that owns the menu bar. That can still be
                      // the previous app when this one started in the menu bar, so come back ourselves.
                      // Only this call, right on the reply, works: macOS ignores a plain `activate()`
                      // here, and this one too a moment later.
                      if accepted { NSApp.activate(ignoringOtherApps: true) }
                      return accepted
                  })
    }

    init(enabled: Bool, save: @escaping (Bool) -> Void, now: @escaping () -> Date = Date.init,
         capability: @escaping () -> (Bool, Bool), verify: @escaping @MainActor (LAContext, String) async -> Bool,
         schedule: @escaping @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> Void = DashboardDeviceLock.after) {
        self.enabled = enabled
        self.save = save
        self.now = now
        self.capability = capability
        self.verify = verify
        self.schedule = schedule
        refresh()
    }

    static func after(_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            action()
        }
    }

    var covered: Bool { enabled && (supported ? (!active || !admitted) : pinHandoffPending) }
    /// What the native overlay and everything that must be unreachable under it follow.
    /// The web view itself follows `covered`, so the page can reveal under the overlay.
    var overlayShown: Bool { covered || revealPending }
    /// The cover's unlock button. An admitted owner waiting for the page gets no second prompt.
    var canRequestUnlock: Bool { !checking && !revealPending }
    var label: String { hasTouchID ? MacStrings.macos_dashboardlock_touch() : MacStrings.macos_dashboardlock_password() }

    func refresh() {
        let (available, touch) = capability()
        hasTouchID = touch
        guard available != supported else { return }
        let wasSupported = supported
        supported = available
        if enabled && wasSupported && !available {
            // Lost Mac password while switch is on: pause on no-PIN/older journals,
            // and keep covered only until an open PIN journal acknowledges handoff.
            let needsPinHandoff = pinEnabled
            clearAdmission(pinHandoff: needsPinHandoff)
            if needsPinHandoff {
                notifyScreenLock?()
            } else {
                publish?()
            }
        } else {
            lock()
        }
    }

    func noteSettingsOpenedFromJournal() {
        settingsOpenedFromJournal = true
    }

    func disableWhenUnavailable() {
        refresh()
        guard enabled, !supported, !checking else { return }
        enabled = false
        save(false)
        settingsOpenedFromJournal = false
        lock()
    }

    /// An unlock obtained for a tile belongs to that open until it is presented.
    func verifyTile() async -> WebTileAdmission {
        guard enabled, supported, !checking else { return .refused }
        let proof = TileProof()
        pendingTile = proof
        let context = LAContext()
        context.touchIDAuthenticationAllowableReuseDuration = 0
        defer { context.invalidate() }
        guard await verify(context, MacStrings.macos_dashboardlock_unlock()), pendingTile === proof else { return .refused }
        let date = now()
        proof.lastUse = date
        if !active { proof.focusDeadline = date.addingTimeInterval(Self.focusReturnGrace) }
        return .confirm { [weak self] in
            guard let self, self.pendingTile === proof else { return false }
            self.expire()
            guard self.pendingTile === proof, self.enabled, self.supported, !self.checking else { return false }
            self.pendingTile = nil
            if !self.admitted { self.finish(.unlock, proof: proof) }
            return self.admitted
        }
    }

    private func expireTile() {
        guard let proof = pendingTile, let lastUse = proof.lastUse else { return }
        let date = now()
        if let deadline = proof.focusDeadline, date >= deadline { pendingTile = nil }
        if interval > 0, date.timeIntervalSince(lastUse) >= interval { pendingTile = nil }
    }

    func perform(_ action: Action) async {
        guard !checking else { return }
        switch action {
        case .enable where enabled, .disable where !enabled, .unlock where !enabled: return
        default: break
        }
        refresh()
        guard supported else { return }
        let reason: String
        switch action {
        case .enable: reason = MacStrings.macos_dashboardlock_enable()
        case .disable: reason = MacStrings.macos_dashboardlock_disable()
        case .unlock: reason = MacStrings.macos_dashboardlock_unlock()
        }
        let ticket = generation
        let context = LAContext()
        context.touchIDAuthenticationAllowableReuseDuration = 0
        checking = true
        failed = false
        toggleFailed = false
        attempt = context
        let ok = await verify(context, reason)
        context.invalidate()
        guard generation == ticket else { return }
        checking = false
        attempt = nil
        guard ok else {
            refresh()
            if action == .unlock {
                failed = true
            } else {
                toggleFailed = true
            }
            return
        }
        finish(action)
    }

    private func finish(_ action: Action, proof: TileProof? = nil) {
        let wasCovered = covered
        let admitFromJournal = action == .enable && settingsOpenedFromJournal
        settingsOpenedFromJournal = false
        if action != .unlock {
            enabled = action == .enable
            save(enabled)
        }
        // Enabling from Settings alone does not admit a journal window; enabling
        // after arriving from the journal window's own Settings button does.
        admitted = action == .unlock || admitFromJournal
        pinHandoffPending = false
        if admitted, let proof {
            lastUse = proof.lastUse
            awaitingFocusReturnUntil = proof.focusDeadline
        } else if admitted {
            lastUse = now()
            awaitingFocusReturnUntil = active ? nil : now().addingTimeInterval(Self.focusReturnGrace)
        } else {
            lastUse = nil
            awaitingFocusReturnUntil = nil
        }
        settleReveal(wasCovered: wasCovered)
        publish?()
    }

    /// Called in the same mutation that changes `covered`. When the view uncovers for a
    /// document that will report its reveal, hold the overlay until it does, or until the
    /// fallback. Any cover, revoke or loss of device unlock ends the hold.
    private func settleReveal(wasCovered: Bool) {
        if covered || !enabled || !supported {
            endRevealHold()
        } else if wasCovered && documentSentPolicy {
            revealTicket += 1
            let ticket = revealTicket
            revealPending = true
            schedule(Self.revealFallback) { [weak self] in
                guard let self, self.revealTicket == ticket else { return }
                self.endRevealHold()
            }
        }
    }

    private func endRevealHold() {
        revealTicket += 1
        if revealPending { revealPending = false }
    }

    /// The current document accepted a state delivery and reported its view uncovered.
    func pageRevealed() {
        endRevealHold()
    }

    private func clearAdmission(pinHandoff: Bool = false, closingTiles: Bool = true) {
        if closingTiles { closeTiles?() }
        generation += 1
        pendingTile = nil
        endRevealHold()
        attempt?.invalidate()
        attempt = nil
        checking = false
        admitted = false
        pinHandoffPending = pinHandoff
        awaitingFocusReturnUntil = nil
        lastUse = nil
        failed = false
        toggleFailed = false
    }

    func lock() {
        clearAdmission()
        publish?()
    }

    func screenLocked() {
        active = false
        settingsOpenedFromJournal = false
        clearAdmission()
        notifyScreenLock?()
    }

    /// The tile was the last window using this admission. Its dismissal may itself
    /// have come from closeTiles, so do not ask the tile to close a second time.
    func tileDismissed() {
        guard !journalWindowOpen, admitted else { return }
        active = false
        clearAdmission(closingTiles: false)
        publish?()
    }

    func journalWindowClosed() {
        journalWindowOpen = false
        active = false
        settingsOpenedFromJournal = false
        clearAdmission(closingTiles: false)
        journalClosed?()
        publish?()
    }

    func appResignedActive() {
        if pendingTile?.focusDeadline != nil { pendingTile = nil }
        if !checking && awaitingFocusReturnUntil != nil {
            lock()
        }
        setActive(false)
    }

    func setActive(_ value: Bool) {
        let wasCovered = covered
        defer { settleReveal(wasCovered: wasCovered) }
        if value {
            expireTile()
            if let proof = pendingTile, proof.focusDeadline != nil {
                proof.focusDeadline = nil
                proof.lastUse = now()
            }
            if !checking { settingsOpenedFromJournal = false }
            if let deadline = awaitingFocusReturnUntil {
                awaitingFocusReturnUntil = nil
                if now() >= deadline {
                    lock()
                } else {
                    lastUse = now()
                }
            } else {
                expire()
            }
        }
        guard active != value else { return }
        active = value
        if !value, interval == 0, pendingTile?.lastUse != nil { pendingTile = nil }
        if !value, interval == 0, admitted { lock() }
    }

    func activity() {
        expire()
        if active && admitted { lastUse = now() }
    }

    /// Input in a tile window is use of this journal: the tile is part of the journal view. It
    /// keeps this Mac's unlock alive and, with a journal window open, the page's own deadline too,
    /// which otherwise counts only input on the dashboard and would lock it mid-use.
    func tileActivity() {
        expire()
        guard admitted else { return }
        lastUse = now()
        if journalWindowOpen { pageActivity?() }
    }

    func expire() {
        expireTile()
        if let deadline = awaitingFocusReturnUntil, now() >= deadline {
            lock()
            return
        }
        if admitted, interval > 0, let lastUse, now().timeIntervalSince(lastUse) >= interval { lock() }
    }

    func policy(pinEnabled: Bool, seconds: Int) {
        documentSentPolicy = true
        journalTimeoutSeconds = seconds
        self.pinEnabled = pinEnabled
        interval = pinEnabled ? Double(seconds) : 300
        expire()
        if interval == 0, !active, pendingTile?.focusDeadline == nil, pendingTile?.lastUse != nil { pendingTile = nil }
        if interval == 0 && !active && admitted && awaitingFocusReturnUntil == nil { lock() }
        if !pinEnabled { pinHandoffPending = false }
    }

    func acknowledgedPinGate(pinEnabled: Bool) {
        if pinEnabled && enabled && !supported {
            pinHandoffPending = false
        }
    }

    func changeJournal() {
        journalTimeoutSeconds = nil
        interval = 300
        pinEnabled = false
        settingsOpenedFromJournal = false
        lock()
    }

    func resetDocument() {
        // Retain the last known interval and PIN presence across same-journal loads
        // until a new policy arrives. A freshly loaded PIN page starts covered on its own.
        pinHandoffPending = false
        documentSentPolicy = false
        endRevealHold()
    }
}

struct DashboardLockSettings: View {
    let lock: DashboardDeviceLock
    var body: some View {
        GroupBox(MacStrings.macos_dashboardlock_heading()) {
            VStack(alignment: .leading, spacing: 8) {
                if lock.supported {
                    Toggle(lock.label, isOn: Binding(get: { lock.enabled }, set: { value in
                        Task { await lock.perform(value ? .enable : .disable) }
                    }))
                    .disabled(lock.checking)
                    Text(
                        lock.enabled
                            ? (lock.hasTouchID ? MacStrings.macos_dashboardlock_note() : MacStrings.macos_dashboardlock_note_notouchid())
                            : MacStrings.macos_dashboardlock_browser()
                    )
                        .foregroundStyle(.secondary)
                    if lock.toggleFailed {
                        Text(MacStrings.macos_dashboardlock_togglefailed())
                    } else if lock.failed {
                        Text(MacStrings.macos_dashboardlock_retry())
                    }
                } else if lock.enabled {
                    Text(MacStrings.macos_dashboardlock_paused())
                    HStack(spacing: 8) {
                        DashboardSystemSettingsButton()
                        Button(MacStrings.macos_dashboardlock_turnoff()) { lock.disableWhenUnavailable() }
                    }
                } else {
                    Text(MacStrings.macos_dashboardlock_setup())
                    DashboardSystemSettingsButton()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { lock.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in lock.refresh() }
    }
}

struct DashboardSystemSettingsButton: View {
    var body: some View {
        Button(MacStrings.macos_dashboardlock_settings()) {
            if let url = URL(string: "x-apple.systempreferences:com.apple.Touch-ID-Settings.extension") {
                NSWorkspace.shared.open(url)
            }
        }
    }
}

struct DashboardLockCover: View {
    let lock: DashboardDeviceLock
    var mark: JournalMark? = nil
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        VStack(spacing: 12) {
            if let mark { JournalMarkView(mark: mark, isConfirmed: true) }
            Image(systemName: "lock.fill").accessibilityHidden(true)
            Text(MacStrings.macos_dashboardlock_locked()).font(.headline)
            if lock.supported {
                Button(lock.label) { Task { await lock.perform(.unlock) } }
                    .disabled(!lock.canRequestUnlock)
                if lock.failed { Text(MacStrings.macos_dashboardlock_retry()) }
            } else {
                Text(MacStrings.macos_dashboardlock_paused())
                HStack(spacing: 8) {
                    DashboardSystemSettingsButton()
                    Button(MacStrings.macos_dashboardlock_turnoff()) { lock.disableWhenUnavailable() }
                }
            }
        }
        .padding(20)
        .background(SetupChromeColor.card(for: scheme), in: RoundedRectangle(cornerRadius: 12))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SetupChromeColor.sheet(for: scheme))
    }
}

// Pure coordinator for journal window focus transitions across attached sheets.
@MainActor
final class DashboardWindowFocusCoordinator {
    private(set) var openingSheet = false
    private var pendingDeferrals = 0

    func willBeginSheet(schedule: (@MainActor @escaping () -> Void) -> Void, onDefer: @MainActor @escaping () -> Void) {
        openingSheet = true
        pendingDeferrals += 1
        let ticket = pendingDeferrals
        schedule { [weak self] in
            guard let self, self.pendingDeferrals == ticket else { return }
            self.openingSheet = false
            onDefer()
        }
    }

    func didResignKey(
        hasAttachedSheet: Bool,
        immediateDeactivate: () -> Void,
        schedule: (@MainActor @escaping () -> Void) -> Void,
        onDefer: @MainActor @escaping () -> Void
    ) {
        if openingSheet || hasAttachedSheet {
            pendingDeferrals += 1
            let ticket = pendingDeferrals
            schedule { [weak self] in
                guard let self, self.pendingDeferrals == ticket else { return }
                self.openingSheet = false
                onDefer()
            }
        } else {
            immediateDeactivate()
        }
    }

    func didEndSheet(schedule: (@MainActor @escaping () -> Void) -> Void, onDefer: @MainActor @escaping () -> Void) {
        openingSheet = false
        pendingDeferrals += 1
        let ticket = pendingDeferrals
        schedule { [weak self] in
            guard let self, self.pendingDeferrals == ticket else { return }
            onDefer()
        }
    }

    func reset() {
        openingSheet = false
        pendingDeferrals += 1
    }
}

// Observe only interaction in this journal window. Other app activity cannot extend admission.
struct DashboardLockLifecycle: ViewModifier {
    let lock: DashboardDeviceLock
    @State private var inputMonitor: Any?
    @State private var sheets = DashboardSheetCover()
    @State private var focusCoordinator = DashboardWindowFocusCoordinator()

    private func isJournalWindow(_ window: NSWindow?) -> Bool {
        guard let window else { return false }
        return SolstoneSceneID.journal.matches(windowIdentifier: window.identifier?.rawValue)
    }

    private func foreground() -> Bool {
        guard NSApp.isActive else { return false }
        // The tile window is part of the journal view, whatever the journal window is doing.
        if WebTileOpener.shared.isTileWindow(NSApp.keyWindow) { return true }
        guard let window = findJournalWindow(in: NSApp.windows),
              window.isVisible, !window.isMiniaturized else { return false }
        return window.isKeyWindow || NSApp.keyWindow?.sheetParent === window
    }

    private func updateSheet() {
        sheets.update(window: findJournalWindow(in: NSApp.windows), lock: lock)
    }

    private func updateForeground() {
        lock.setActive(foreground())
        updateSheet()
    }

    private func scheduleDeferred(_ action: @MainActor @escaping () -> Void) {
        Task { @MainActor in
            await Task.yield()
            action()
        }
    }

    func body(content: Content) -> some View {
        content
            .onAppear {
                lock.journalWindowOpened()
                updateForeground()
                inputMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel]) { event in
                    if isJournalWindow(event.window) || isJournalWindow(event.window?.sheetParent)
                        || WebTileOpener.shared.isTileWindow(event.window) {
                        lock.activity()
                    }
                    return event
                }
            }
            .onDisappear {
                if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
                inputMonitor = nil
                focusCoordinator.reset()
                sheets.remove()
                lock.journalWindowClosed()
            }
            .onChange(of: lock.overlayShown) { _, _ in updateSheet() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willBeginSheetNotification)) { event in
                guard isJournalWindow(event.object as? NSWindow) else { return }
                focusCoordinator.willBeginSheet(schedule: scheduleDeferred) {
                    updateForeground()
                }
                Task { @MainActor in updateSheet() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndSheetNotification)) { event in
                guard isJournalWindow(event.object as? NSWindow) else { return }
                focusCoordinator.didEndSheet(schedule: scheduleDeferred) {
                    updateForeground()
                }
            }
            .task(id: lock.enabled) {
                guard lock.enabled else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1), tolerance: .milliseconds(250))
                    guard !Task.isCancelled else { break }
                    lock.expire()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
                focusCoordinator.reset()
                lock.appResignedActive()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                lock.refresh()
                updateForeground()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in updateForeground() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { event in
                guard let window = event.object as? NSWindow, isJournalWindow(window) else { return }
                focusCoordinator.didResignKey(
                    hasAttachedSheet: window.attachedSheet != nil,
                    // Focus moving to the tile window stays inside the journal view: decide once the
                    // new key window is known.
                    immediateDeactivate: {
                        if WebTileOpener.shared.hasTileWindow { scheduleDeferred { updateForeground() } }
                        else { lock.setActive(false) }
                    },
                    schedule: scheduleDeferred,
                    onDefer: { updateForeground() }
                )
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willMiniaturizeNotification)) { event in
                if isJournalWindow(event.object as? NSWindow) {
                    focusCoordinator.reset()
                    lock.setActive(false)
                }
            }
            .onReceive(DistributedNotificationCenter.default().publisher(for: Notification.Name("com.apple.screenIsUnlocked"))) { _ in updateForeground() }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.sessionDidBecomeActiveNotification)) { _ in updateForeground() }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in updateForeground() }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in lock.screenLocked() }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in lock.screenLocked() }
            .onReceive(DistributedNotificationCenter.default().publisher(for: Notification.Name("com.apple.screenIsLocked"))) { _ in lock.screenLocked() }
    }
}

// An AppKit sheet is a separate window over SwiftUI. Keep its content and completion
// installed while covered, so an open file picker or page prompt resumes in place.
@MainActor
final class DashboardSheetCover {
    private weak var original: NSView?
    private weak var previousResponder: NSResponder?
    private var shield: NSHostingView<DashboardLockCover>?

    func update(window: NSWindow?, lock: DashboardDeviceLock) {
        let sheet = window?.attachedSheet
        if !lock.overlayShown || sheet?.contentView !== original { remove() }
        guard lock.overlayShown, shield == nil, let sheet, let original = sheet.contentView,
              let parent = original.superview else { return }
        self.original = original
        previousResponder = sheet.firstResponder
        let shield = NSHostingView(rootView: DashboardLockCover(lock: lock))
        shield.translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(shield, positioned: .above, relativeTo: original)
        NSLayoutConstraint.activate([
            shield.leadingAnchor.constraint(equalTo: original.leadingAnchor),
            shield.trailingAnchor.constraint(equalTo: original.trailingAnchor),
            shield.topAnchor.constraint(equalTo: original.topAnchor),
            shield.bottomAnchor.constraint(equalTo: original.bottomAnchor)
        ])
        original.isHidden = true
        sheet.makeFirstResponder(shield)
        self.shield = shield
    }

    func remove() {
        guard let shield else { return }
        original?.isHidden = false
        shield.removeFromSuperview()
        if let previousResponder { original?.window?.makeFirstResponder(previousResponder) }
        self.shield = nil
        original = nil
        previousResponder = nil
    }
}
