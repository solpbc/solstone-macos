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
    private(set) var pinFallback = false
    private(set) var interval: TimeInterval = 300
    private var lastUse: Date?
    private var generation = 0
    private var attempt: LAContext?
    @ObservationIgnored var publish: (() -> Void)?
    @ObservationIgnored var notifyScreenLock: (() -> Void)?
    private let save: (Bool) -> Void
    private let now: () -> Date
    private let capability: () -> (Bool, Bool)
    private let verify: @MainActor (LAContext, String) async -> Bool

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
                      await withCheckedContinuation { result in
                          context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { accepted, _ in
                              result.resume(returning: accepted)
                          }
                      }
                  })
    }

    init(enabled: Bool, save: @escaping (Bool) -> Void, now: @escaping () -> Date = Date.init,
         capability: @escaping () -> (Bool, Bool), verify: @escaping @MainActor (LAContext, String) async -> Bool) {
        self.enabled = enabled
        self.save = save
        self.now = now
        self.capability = capability
        self.verify = verify
        refresh()
    }

    var covered: Bool { enabled && (!active || (!admitted && !pinFallback)) }
    var label: String { hasTouchID ? MacStrings.macos_dashboardlock_touch() : MacStrings.macos_dashboardlock_password() }

    func refresh() {
        let (available, touch) = capability()
        hasTouchID = touch
        guard available != supported else { return }
        supported = available
        lock()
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
        attempt = context
        let ok = await verify(context, reason)
        context.invalidate()
        guard generation == ticket else { return }
        checking = false
        attempt = nil
        guard ok else { refresh(); failed = true; return }
        if action != .unlock {
            enabled = action == .enable
            save(enabled)
        }
        // Changing a setting does not open a journal window.
        admitted = action == .unlock
        pinFallback = false
        lastUse = admitted ? now() : nil
        publish?()
    }

    func lock() {
        generation += 1
        attempt?.invalidate()
        attempt = nil
        checking = false
        admitted = false
        pinFallback = false
        lastUse = nil
        failed = false
        publish?()
    }

    func screenLocked() {
        active = false
        lock()
        notifyScreenLock?()
    }

    func setActive(_ value: Bool) {
        if value { expire() }
        guard active != value else { return }
        active = value
        if !value, interval == 0, admitted { lock() }
    }

    func activity() {
        expire()
        if active && admitted { lastUse = now() }
    }

    func expire() {
        if admitted, interval > 0, let lastUse, now().timeIntervalSince(lastUse) >= interval { lock() }
    }

    func policy(pinEnabled: Bool, seconds: Int) {
        interval = pinEnabled ? Double(seconds) : 300
        expire()
        if interval == 0 && !active && admitted { lock() }
        if !pinEnabled { pinFallback = false }
    }

    func acknowledgedPinGate(pinEnabled: Bool) {
        pinFallback = pinEnabled && enabled && !supported
    }

    func changeJournal() {
        interval = 300
        lock()
    }

    func resetDocument() {
        // Retain the last known interval across same-journal loads until a new
        // policy arrives. A page in flight must not extend the owner's grace.
        pinFallback = false
    }
}

struct DashboardLockSettings: View {
    let lock: DashboardDeviceLock
    var body: some View {
        GroupBox(MacStrings.macos_dashboardlock_heading()) {
            VStack(alignment: .leading, spacing: 8) {
                Toggle(lock.label, isOn: Binding(get: { lock.enabled }, set: { value in
                    Task { await lock.perform(value ? .enable : .disable) }
                }))
                .disabled(!lock.supported || lock.checking)
                Text(lock.enabled ? MacStrings.macos_dashboardlock_note() : MacStrings.macos_dashboardlock_browser())
                    .foregroundStyle(.secondary)
                if !lock.supported {
                    Text(MacStrings.macos_dashboardlock_setup())
                    DashboardSystemSettingsButton()
                } else if lock.failed {
                    Text(MacStrings.macos_dashboardlock_retry())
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
                    .disabled(lock.checking)
                if lock.failed { Text(MacStrings.macos_dashboardlock_retry()) }
            } else {
                Text(MacStrings.macos_dashboardlock_unavailable())
                DashboardSystemSettingsButton()
            }
        }
        .padding(20)
        .background(SetupChromeColor.card(for: scheme), in: RoundedRectangle(cornerRadius: 12))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SetupChromeColor.sheet(for: scheme))
    }
}

// Observe only interaction in this journal window. Other app activity cannot extend admission.
struct DashboardLockLifecycle: ViewModifier {
    let lock: DashboardDeviceLock
    @State private var inputMonitor: Any?
    @State private var sheets = DashboardSheetCover()
    private let ticks = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private func foreground() -> Bool {
        guard NSApp.isActive, let window = findJournalWindow(in: NSApp.windows),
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

    func body(content: Content) -> some View {
        content
            .onAppear {
                updateForeground()
                inputMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel]) { event in
                    if let window = event.window, SolstoneSceneID.journal.matches(windowIdentifier: window.identifier?.rawValue) {
                        lock.activity()
                    }
                    return event
                }
            }
            .onDisappear {
                if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
                inputMonitor = nil
                sheets.remove()
                lock.setActive(false)
                lock.lock()
            }
            .onChange(of: lock.covered) { _, _ in updateSheet() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willBeginSheetNotification)) { _ in
                Task { @MainActor in updateSheet() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndSheetNotification)) { _ in updateForeground() }
            .onReceive(ticks) { _ in lock.expire() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in lock.setActive(false) }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                lock.refresh()
                updateForeground()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in updateForeground() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { event in
                if let window = event.object as? NSWindow, SolstoneSceneID.journal.matches(windowIdentifier: window.identifier?.rawValue) {
                    lock.setActive(false)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willMiniaturizeNotification)) { event in
                if let window = event.object as? NSWindow, SolstoneSceneID.journal.matches(windowIdentifier: window.identifier?.rawValue) {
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
        if !lock.covered || sheet?.contentView !== original { remove() }
        guard lock.covered, shield == nil, let sheet, let original = sheet.contentView,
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
