// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import ApplicationServices
import CoreGraphics
import os

/// The window server's id for an Accessibility window. Not public API, and long stable: without it
/// an Accessibility window can only be paired with a capture window by its frame.
@_silgen_name("_AXUIElementGetWindow")
func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

protocol AccessibilityTitleReading: Sendable {
    func titles(pid: pid_t) -> [CGWindowID: String]
}

/// Thread-safe, lock-free-IPC cache with start-stamped TTL and monotonic generation guard.
/// The lock is never held while `probe()` executes, so `invalidate()` returns immediately even
/// if an IPC probe is hung, and any pre-invalidation probe finishing later cannot repopulate
/// the cache with stale output.
final class ExpiringProbeCache<Value: Sendable>: Sendable {
    private struct State: Sendable {
        var value: Value?
        var expiresAt: ContinuousClock.Instant?
        var generation: UInt64 = 0
    }

    private let ttl: Duration
    private let clock: @Sendable () -> ContinuousClock.Instant
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(
        ttl: Duration,
        clock: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        self.ttl = ttl
        self.clock = clock
    }

    private enum Lookup {
        case hit(Value)
        case miss(UInt64)
    }

    func read(bypassCache: Bool = false, probe: () -> Value) -> Value {
        let probeStart = clock()
        let lookup: Lookup = state.withLock { current in
            if !bypassCache,
               let cached = current.value,
               let expiresAt = current.expiresAt,
               probeStart < expiresAt {
                return .hit(cached)
            }
            return .miss(current.generation)
        }
        switch lookup {
        case .hit(let cached):
            return cached
        case .miss(let startGeneration):
            let fresh = probe()
            state.withLock { current in
                if current.generation == startGeneration {
                    current.value = fresh
                    current.expiresAt = probeStart + ttl
                    current.generation &+= 1
                }
            }
            return fresh
        }
    }

    func invalidate() {
        state.withLock { current in
            current.value = nil
            current.expiresAt = nil
            current.generation &+= 1
        }
    }
}

/// Reads browser window titles through Accessibility, for the opt-in second level of the
/// private-window setting. It reads one attribute, each window's title, of Safari, Chrome, Edge and
/// Brave only, and the titles are used for the exclusion decision and nothing else: never logged,
/// stored or sent.
///
/// Whether reads work is judged by doing one. `AXIsProcessTrusted()` was measured to stay stale in a
/// running process in both directions on macOS 27 (still `true` after access was removed, still
/// `false` after it was given), while real reads followed the switch within a second.
/// So the flag may let a read go ahead, but `false` alone never means access is missing.
/// From macOS 27.3 macOS is also asked about each app by name before it is read. Measured there, that
/// answer followed each change within two seconds in a running process.
struct AccessibilityTitleReader: AccessibilityTitleReading, Sendable {
    static let browserAccessCache = ExpiringProbeCache<BrowserAccess>(ttl: .seconds(1))

    static func invalidateBrowserAccessCache() {
        browserAccessCache.invalidate()
    }
    enum Health: Equatable, Sendable {
        case working
        case notPermitted
    }

    /// A hung browser makes an Accessibility read block for 1.5 s by default; this bounds it.
    static let messagingTimeout: Float = 0.25

    /// Titles of every window of `pid`, keyed by window id. Empty when the process cannot be read.
    func titles(pid: pid_t) -> [CGWindowID: String] {
        guard Self.mayRead(pid: pid) else { return [:] }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Self.messagingTimeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return [:] }
        var result: [CGWindowID: String] = [:]
        for window in windows {
            var id: CGWindowID = 0
            guard _AXUIElementGetWindow(window, &id) == .success else { continue }
            AXUIElementSetMessagingTimeout(window, Self.messagingTimeout)
            var title: CFTypeRef?
            guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title) == .success,
                  let text = title as? String else { continue }
            result[id] = text
        }
        return result
    }

    /// Reads Finder's window list (not its titles), since Finder is always running. Only a read
    /// that succeeds counts as working: refused, timed out or unreadable all mean the setting is
    /// not doing its job, whatever System Settings shows.
    func health() -> Health {
        guard Self.readStaysQuiet() else { return .notPermitted }
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else {
            return .notPermitted
        }
        let app = AXUIElementCreateApplication(finder.processIdentifier)
        AXUIElementSetMessagingTimeout(app, Self.messagingTimeout)
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
        return error == .success ? .working : .notPermitted
    }

    /// Which browsers macOS lets solstone read. Before macOS 27.3 access was all or nothing, and one
    /// read answers for every app. From 27.3 the owner can allow chosen apps instead, so each browser
    /// on this mac is asked about. That is the same answer `mayRead` gives, so what settings says and
    /// what is read can't disagree.
    func browserAccess(bypassCache: Bool = false) -> BrowserAccess {
        browserAccess(using: Self.browserAccessCache, bypassCache: bypassCache) {
            rawBrowserAccess()
        }
    }

    internal func browserAccess(
        using cache: ExpiringProbeCache<BrowserAccess>,
        bypassCache: Bool = false,
        probe: () -> BrowserAccess
    ) -> BrowserAccess {
        cache.read(bypassCache: bypassCache, probe: probe)
    }

    internal func rawBrowserAccess() -> BrowserAccess {
        guard #available(macOS 27.3, *) else { return health() == .working ? .every : .none(listed: false) }
        // The plain flag is true once any app is chosen there, even one still set to Ask First.
        return .of(installed: PrivateBrowser.installed, listed: AXIsProcessTrusted(), canRead: canRead)
    }

    /// Whether macOS lets solstone read this app without asking the owner. Every read of another app
    /// checks this first: from macOS 27.3, reading one set to Ask First puts up a prompt, and the
    /// reads repeat every second or two. Before 27.3 access is all or nothing.
    static func mayRead(pid: pid_t) -> Bool {
        guard #available(macOS 27.3, *) else { return readStaysQuiet() }
        guard let bundleIdentifier = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else { return true }
        return isAllowed(bundleIdentifier)
    }

    static let askedKey = "accessibilityAsked"

    /// Written once at launch. An earlier version read at its first launch, so its owner has met
    /// macOS's dialog already and reads carry on as before. A new owner's wait until they ask.
    static func recordInstall(existing: Bool, in defaults: UserDefaults) {
        guard defaults.object(forKey: askedKey) == nil else { return }
        defaults.set(existing, forKey: askedKey)
    }

    /// Whether a read can go ahead without macOS putting up its own dialog. Through macOS 27.2 the
    /// first read by an app that has never asked raises "would like to control this Mac", so on a
    /// new install nothing reads until the owner asks from a setting, or has already allowed solstone.
    static func readStaysQuiet(
        trusted: Bool = AXIsProcessTrusted(),
        asked: Bool = UserDefaults.standard.bool(forKey: askedKey)
    ) -> Bool {
        trusted || asked
    }

    /// True for an app set to Always, and for every app when solstone may control the whole mac.
    @available(macOS 27.3, *)
    private static func isAllowed(_ bundleIdentifier: String) -> Bool {
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionTargetBundleIdentifier as String: bundleIdentifier] as CFDictionary)
    }

    /// A running browser must also not refuse a read; a busy one is still allowed.
    @available(macOS 27.3, *)
    private func canRead(_ browser: PrivateBrowser) -> Bool {
        guard Self.isAllowed(browser.bundleIdentifier) else { return false }
        guard let running = NSRunningApplication.runningApplications(withBundleIdentifier: browser.bundleIdentifier).first else { return true }
        let app = AXUIElementCreateApplication(running.processIdentifier)
        AXUIElementSetMessagingTimeout(app, Self.messagingTimeout)
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) != .apiDisabled
    }

    /// Asks macOS for access. Called only when the owner turns on a setting that needs it, never at
    /// install or first run. Through macOS 27.2 this raises the system's prompt. From 27.3 it raises
    /// nothing and only puts solstone under + in that list, so the list is opened too, unless the
    /// owner has already allowed enough.
    @MainActor
    static func ask(
        requiredBrowsers: [PrivateBrowser]? = nil,
        unless isEnough: @escaping @Sendable (BrowserAccess) -> Bool
    ) {
        request()
        PrivateBrowser.invalidateInstalledCache()
        if #available(macOS 27.3, *) {
            Task {
                let enough = await Task.detached { isEnough(AccessibilityTitleReader().browserAccess(bypassCache: true)) }.value
                if !enough { openList(requiredBrowsers: requiredBrowsers) }
            }
        } else {
            // Through macOS 27.2, `request()` raises Apple's native [Open System Settings / Deny]
            // sheet. Arm the drag-and-drop companion HUD silently if not yet allowed so clicking
            // Open System Settings docks the chip right beneath Accessibility.
            Task {
                let enough = await Task.detached { isEnough(AccessibilityTitleReader().browserAccess(bypassCache: true)) }.value
                if !enough {
                    PermissionCompanionCoordinator.shared.arm(
                        for: .accessibility,
                        appState: AppState.shared,
                        requiredBrowsers: requiredBrowsers
                    )
                }
            }
        }
    }

    @MainActor
    private static func request() {
        // The value of `kAXTrustedCheckOptionPrompt`, which Swift 6 will not read as a global var.
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        UserDefaults.standard.set(true, forKey: askedKey)
        _ = AXIsProcessTrustedWithOptions(options)
        Logger.capture.info("Asked for Accessibility access")
    }

    /// Asks and opens the list, whatever the macOS version.
    @MainActor
    static func askInSystemSettings(requiredBrowsers: [PrivateBrowser]? = nil) {
        request()
        openList(requiredBrowsers: requiredBrowsers)
    }

    /// Opens the list solstone is allowed in. The list offers solstone only after it has asked, so
    /// from macOS 27.3 it asks first, and before that it asks if it never has.
    @MainActor
    static func openSystemSettings(requiredBrowsers: [PrivateBrowser]? = nil) {
        if #available(macOS 27.3, *) {
            request()
        } else if !UserDefaults.standard.bool(forKey: askedKey) {
            request()
        }
        openList(requiredBrowsers: requiredBrowsers)
    }

    /// `UICopy.Websites.accessibilityName` is what this list is called. The link kept its name when
    /// the list was renamed. The separate Accessibility list in macOS 27.3 is for assistive apps.
    @MainActor
    private static func openList(requiredBrowsers: [PrivateBrowser]? = nil) {
        PermissionCompanionCoordinator.shared.openSystemSettings(
            for: .accessibility,
            appState: AppState.shared,
            requiredBrowsers: requiredBrowsers
        )
    }
}

/// How many of this mac's browsers macOS lets solstone read.
enum BrowserAccess: Equatable, Sendable {
    /// `listed`: solstone is already in the list with an app chosen, but none it can read yet.
    case none(listed: Bool)
    /// Some of them. Enough to leave websites out in those: the list does nothing in the others,
    /// and settings names them.
    case some(missing: [PrivateBrowser])
    case every

    /// Whether every browser whose private windows are told apart this way can be read. The
    /// private-window setting needs that, because an unread window there is let in after a moment.
    var coversPrivateWindows: Bool {
        switch self {
        case .none: false
        case .some(let missing): PrivateBrowser.accessibilityBrowsers.allSatisfy { !missing.contains($0) }
        case .every: true
        }
    }

    /// The browsers that can't be read while others can. Empty when none can.
    var missing: [PrivateBrowser] {
        if case .some(let missing) = self { return missing }
        return []
    }

    /// Whether any browser can be read, which is what leaving websites out and activity need.
    var readsAny: Bool {
        if case .none = self { return false }
        return true
    }

    static func of(installed: [PrivateBrowser], listed: Bool, canRead: (PrivateBrowser) -> Bool) -> Self {
        let missing = installed.filter { !canRead($0) }
        guard missing.count < installed.count else { return .none(listed: listed) }
        return missing.isEmpty ? .every : .some(missing: missing)
    }
}

/// What the private-window setting's second level shows the owner. It comes from a real read, so
/// the setting never reads "on" while it is doing nothing.
public enum PrivateWindowAccessibilityState: String, CaseIterable, Equatable, Sendable {
    case off
    case checking
    /// Turned on in this session and not working yet: the owner is still answering macOS.
    case waiting
    case working
    /// Was working and stopped, or is on from an earlier session and does not work.
    case notWorking

    public var axToken: String {
        switch self {
        case .off: return "off"
        case .checking: return "checking"
        case .waiting: return "waiting"
        case .working: return "working"
        case .notWorking: return "not_working"
        }
    }

    /// The state to show after a read.
    static func after(readWorks: Bool, askedThisSession: Bool, hasWorkedSinceAsking: Bool) -> Self {
        if readWorks { return .working }
        return askedThisSession && !hasWorkedSinceAsking ? .waiting : .notWorking
    }
}
