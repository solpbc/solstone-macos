// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CoreGraphics
import Foundation

/// Privacy & Security destinations that can show solstone's floating companion panel beside
/// macOS System Settings.
enum PermissionCompanionTarget: String, Equatable, Hashable, Sendable, CaseIterable {
    case screenRecording
    case systemAudio
    case accessibility
    case microphone
    case filesAndFolders
    case photos
    case automation

    /// Preferred deep-link URLs into System Settings, tried in order.
    var systemSettingsURLs: [URL] {
        switch self {
        case .screenRecording, .systemAudio:
            return [URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!]
        case .accessibility:
            return [URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!]
        case .microphone:
            return [URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!]
        case .filesAndFolders:
            return [
                URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_FilesAndFolders")!,
                URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!,
            ]
        case .photos:
            return [URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos")!]
        case .automation:
            return [URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!]
        }
    }

    /// Denied-recovery panes use a compact one-line docked reminder rather than a full guide.
    var isCompactReminder: Bool {
        switch self {
        case .screenRecording, .systemAudio, .accessibility:
            return false
        case .microphone, .filesAndFolders, .photos, .automation:
            return true
        }
    }

    /// List-based Privacy panes that accept drag-and-drop of `solstone.app` on macOS 15–27.2.
    var supportsLegacyDrag: Bool {
        switch self {
        case .screenRecording, .systemAudio, .accessibility:
            return true
        case .microphone, .filesAndFolders, .photos, .automation:
            return false
        }
    }

    /// Panes whose `+` button opens an app-chooser file dialog where `copy app path` (`⇧⌘G`) helps
    /// on macOS 27.3+ (Accessibility on 27.3+ uses `+ → Recently Requested`, not a file chooser).
    var supportsCopyAppPathOn273: Bool {
        switch self {
        case .screenRecording, .systemAudio:
            return true
        case .accessibility, .microphone, .filesAndFolders, .photos, .automation:
            return false
        }
    }
}

/// Captures the macOS 27.3 Privacy & Security UI cutoff purely from `OperatingSystemVersion`
/// so all OS-adaptive decisions and macOS pane names are deterministically testable on any Mac.
struct PermissionCompanionOSMode: Equatable, Sendable {
    let majorVersion: Int
    let minorVersion: Int
    let patchVersion: Int
    /// Apple disabled drag-and-drop onto Privacy & Security app lists in macOS 27.3.
    let supportsPrivacyListDrag: Bool
    /// macOS 27.3 renamed Accessibility for non-assistive readers to System & App Protection
    /// Override with per-browser `Choose Apps → Always`.
    let usesPerAppAccessibilityOverride: Bool

    var operatingSystemVersion: OperatingSystemVersion {
        OperatingSystemVersion(
            majorVersion: majorVersion,
            minorVersion: minorVersion,
            patchVersion: patchVersion
        )
    }

    static func resolve(version: OperatingSystemVersion) -> PermissionCompanionOSMode {
        let isAtLeast273 = version.majorVersion > 27
            || (version.majorVersion == 27 && version.minorVersion >= 3)
        return PermissionCompanionOSMode(
            majorVersion: version.majorVersion,
            minorVersion: version.minorVersion,
            patchVersion: version.patchVersion,
            supportsPrivacyListDrag: !isAtLeast273,
            usesPerAppAccessibilityOverride: isAtLeast273
        )
    }

    static var current: PermissionCompanionOSMode {
        resolve(version: ProcessInfo.processInfo.operatingSystemVersion)
    }
}

/// One browser row inside the macOS 27.3 live Override checklist.
struct PermissionCompanionBrowserPill: Equatable, Hashable, Sendable, Identifiable {
    let browser: PrivateBrowser
    let allowed: Bool

    var id: PrivateBrowser { browser }
}

/// Live grant status shown inside the floating companion panel.
enum PermissionCompanionGrantState: Equatable, Sendable {
    case pending
    case accessibilityProgress(listed: Bool, browsers: [PermissionCompanionBrowserPill])
    case granted(requiresRestart: Bool)

    var isGranted: Bool {
        if case .granted = self { return true }
        return false
    }

    /// Derives the Accessibility HUD state from a real `BrowserAccess` read.
    static func forAccessibility(
        access: BrowserAccess,
        installed: [PrivateBrowser],
        requiredBrowsers: [PrivateBrowser]? = nil
    ) -> PermissionCompanionGrantState {
        let tracked = (requiredBrowsers ?? installed).filter { installed.contains($0) }
        let displayBrowsers = tracked.isEmpty ? installed : tracked
        switch access {
        case .every:
            return .granted(requiresRestart: false)
        case .none(let listed):
            let pills = displayBrowsers.map { PermissionCompanionBrowserPill(browser: $0, allowed: false) }
            return .accessibilityProgress(listed: listed, browsers: pills)
        case .some(let missing):
            let missingSet = Set(missing)
            let pills = displayBrowsers.map {
                PermissionCompanionBrowserPill(browser: $0, allowed: !missingSet.contains($0))
            }
            if !pills.isEmpty && pills.allSatisfy(\.allowed) {
                return .granted(requiresRestart: false)
            }
            return .accessibilityProgress(listed: true, browsers: pills)
        }
    }
}

/// Minimal snapshot of one on-screen window from `CGWindowListCopyWindowInfo`.
/// `kCGWindowOwnerPID`, `kCGWindowLayer`, and `kCGWindowBounds` require zero TCC permissions
/// (verified empirically on macOS 27.3.1 with both Screen Recording and Accessibility denied).
struct SystemSettingsWindowRecord: Equatable, Sendable {
    let ownerPID: pid_t
    let layer: Int
    let bounds: CGRect
}

enum SystemSettingsWindowLocator {
    static let systemSettingsBundleID = "com.apple.systempreferences"
    static let minimumWindowWidth: CGFloat = 400
    static let minimumWindowHeight: CGFloat = 300

    /// Selects the main System Settings window from a front-to-back Quartz window list snapshot.
    /// Picks the largest qualifying layer-0 window (preserving the frontmost window on equal-area
    /// ties) so attached layer-0 modal sheets such as macOS 27.3's `ⓘ` Override sheet never pull
    /// the companion card away from the main window.
    static func findMainWindowBounds(in records: [SystemSettingsWindowRecord], pid: pid_t) -> CGRect? {
        var best: CGRect?
        var bestArea: CGFloat = 0
        for record in records {
            guard record.ownerPID == pid,
                  record.layer == 0,
                  record.bounds.width >= minimumWindowWidth,
                  record.bounds.height >= minimumWindowHeight
            else { continue }
            let area = record.bounds.width * record.bounds.height
            if best == nil || area > bestArea {
                best = record.bounds
                bestArea = area
            }
        }
        return best
    }

    /// Reads on-screen layer-0 windows without requiring Screen Recording or Accessibility TCC.
    static func currentMainWindowBounds(pid: pid_t) -> CGRect? {
        guard let rawList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return nil
        }
        var records: [SystemSettingsWindowRecord] = []
        records.reserveCapacity(rawList.count)
        for entry in rawList {
            guard let ownerPID = entry[kCGWindowOwnerPID as String] as? pid_t,
                  let layer = entry[kCGWindowLayer as String] as? Int,
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict)
            else { continue }
            records.append(SystemSettingsWindowRecord(ownerPID: ownerPID, layer: layer, bounds: bounds))
        }
        return findMainWindowBounds(in: records, pid: pid)
    }
}

/// Pure AppKit coordinate conversion & screen-clamped docking for the floating companion panel.
enum PermissionCompanionGeometry {
    static let defaultGap: CGFloat = 10
    static let defaultEdgeInset: CGFloat = 12
    static let defaultRightInset: CGFloat = 16
    static let overlapBottomInset: CGFloat = 18

    /// Converts a Quartz global top-left rectangle (`CGWindowListCopyWindowInfo`) into AppKit's
    /// bottom-left global screen coordinate system (`NSWindow.setFrame`).
    static func convertQuartzRectToAppKit(_ cgRect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: cgRect.origin.x,
            y: primaryScreenHeight - (cgRect.origin.y + cgRect.size.height),
            width: cgRect.size.width,
            height: cgRect.size.height
        )
    }

    /// Computes the docked AppKit frame for the floating companion panel relative to System Settings.
    /// Places the panel directly beneath System Settings' right-hand content pane when room exists,
    /// falling back to a clean bottom-right overlay inside System Settings when System Settings
    /// sits near the bottom of the display (above the Dock).
    static func dockFrame(
        settingsWindowCGRect: CGRect,
        panelSize: CGSize,
        visibleScreenFrames: [CGRect],
        primaryScreenHeight: CGFloat,
        gap: CGFloat = defaultGap,
        edgeInset: CGFloat = defaultEdgeInset
    ) -> CGRect {
        let settingsFrame = convertQuartzRectToAppKit(
            settingsWindowCGRect,
            primaryScreenHeight: primaryScreenHeight
        )
        let targetScreen = selectScreen(for: settingsFrame, in: visibleScreenFrames)

        // Align under the right-hand Privacy content list when System Settings is wide enough;
        // center horizontally when System Settings is narrow.
        let desiredX: CGFloat
        if settingsFrame.width >= panelSize.width + defaultRightInset * 2 {
            desiredX = settingsFrame.maxX - panelSize.width - defaultRightInset
        } else {
            desiredX = settingsFrame.midX - panelSize.width / 2
        }

        let preferredBelowY = settingsFrame.minY - gap - panelSize.height

        guard let visible = targetScreen else {
            return CGRect(x: desiredX, y: preferredBelowY, width: panelSize.width, height: panelSize.height)
        }

        let minX = visible.minX + edgeInset
        let maxX = max(minX, visible.maxX - panelSize.width - edgeInset)
        let clampedX = min(max(desiredX, minX), maxX)

        let minY = visible.minY + edgeInset
        let maxY = max(minY, visible.maxY - panelSize.height - edgeInset)

        let chosenY: CGFloat
        if preferredBelowY >= minY {
            chosenY = min(preferredBelowY, maxY)
        } else {
            // System Settings sits close to the Dock/bottom edge: dock inside its bottom edge
            // so the owner can still see and drop onto the Privacy list above it.
            let insideBottomY = settingsFrame.minY + overlapBottomInset
            chosenY = min(max(insideBottomY, minY), maxY)
        }

        return CGRect(
            x: clampedX.rounded(),
            y: chosenY.rounded(),
            width: panelSize.width,
            height: panelSize.height
        )
    }

    private static func selectScreen(for settingsFrame: CGRect, in screens: [CGRect]) -> CGRect? {
        guard !screens.isEmpty else { return nil }
        let center = CGPoint(x: settingsFrame.midX, y: settingsFrame.midY)
        if let containing = screens.first(where: { $0.contains(center) }) {
            return containing
        }
        return screens.max { a, b in
            let ia = a.intersection(settingsFrame)
            let ib = b.intersection(settingsFrame)
            let areaA = ia.isNull ? 0 : ia.width * ia.height
            let areaB = ib.isNull ? 0 : ib.width * ib.height
            return areaA < areaB
        }
    }
}

/// Reason a companion HUD session ended, used by callers to stop inline waiting spinners cleanly.
enum PermissionCompanionDismissReason: Equatable, Sendable {
    case ownerClickedBack
    case ownerClosedPanel
    case returnedToSolstone
    case settingsClosed
    case armedTimeout
    case openSettingsFailed
    case sourceTurnedOff
    case replacedByNewTarget
    case appTerminating
}

enum PermissionCompanionTickEffect: Equatable, Sendable {
    case none
    case show(CGRect)
    case hide
    case dismiss(PermissionCompanionDismissReason)
}

/// Pure, clock-driven lifecycle reducer for the floating companion panel.
/// Guarantees the panel appears only over System Settings, hides immediately when another app
/// takes focus, never moves or dismisses mid-drag, and ends cleanly when System Settings closes
/// or solstone regains focus.
struct PermissionCompanionSessionEngine: Equatable, Sendable {
    static let armedSheetTimeout: TimeInterval = 45
    static let directOpenTimeout: TimeInterval = 15
    static let settingsMissingGrace: TimeInterval = 1.5

    enum Phase: Equatable, Sendable {
        case idle
        case armed(target: PermissionCompanionTarget, armedAt: Date, timeout: TimeInterval)
        case visible(target: PermissionCompanionTarget, frame: CGRect)
        case hiddenForOtherApp(target: PermissionCompanionTarget)
    }

    private(set) var phase: Phase = .idle
    private(set) var hasSeenSettingsWindow = false
    private(set) var settingsMissingSince: Date?

    var activeTarget: PermissionCompanionTarget? {
        switch phase {
        case .idle: return nil
        case .armed(let target, _, _), .visible(let target, _), .hiddenForOtherApp(let target):
            return target
        }
    }

    var isActive: Bool { activeTarget != nil }

    mutating func begin(
        target: PermissionCompanionTarget,
        now: Date,
        timeout: TimeInterval = PermissionCompanionSessionEngine.armedSheetTimeout
    ) {
        phase = .armed(target: target, armedAt: now, timeout: timeout)
        hasSeenSettingsWindow = false
        settingsMissingSince = nil
    }

    mutating func dismiss() {
        phase = .idle
        hasSeenSettingsWindow = false
        settingsMissingSince = nil
    }

    mutating func tick(
        now: Date,
        isDragging: Bool,
        settingsRunning: Bool,
        settingsFrontmost: Bool,
        solstoneFrontmost: Bool,
        settingsWindowBounds: CGRect?,
        panelSize: CGSize,
        visibleScreenFrames: [CGRect],
        primaryScreenHeight: CGFloat
    ) -> PermissionCompanionTickEffect {
        guard let target = activeTarget else { return .none }
        if isDragging { return .none }

        // If the owner returned to solstone after System Settings was open, close the HUD cleanly.
        if hasSeenSettingsWindow && solstoneFrontmost {
            dismiss()
            return .dismiss(.returnedToSolstone)
        }

        // If System Settings closed after we saw it, dismiss after a brief grace window (covers
        // momentary transitions such as sheet dismissal).
        if hasSeenSettingsWindow && (!settingsRunning || settingsWindowBounds == nil) {
            if !settingsRunning {
                dismiss()
                return .dismiss(.settingsClosed)
            }
            if let missingSince = settingsMissingSince {
                if now.timeIntervalSince(missingSince) >= Self.settingsMissingGrace {
                    dismiss()
                    return .dismiss(.settingsClosed)
                }
            } else {
                settingsMissingSince = now
            }
            if case .visible = phase {
                phase = .hiddenForOtherApp(target: target)
                return .hide
            }
            return .none
        }

        settingsMissingSince = nil

        // While armed and waiting for System Settings to open (e.g., while Apple's "Open System
        // Settings / Deny" sheet is on screen), stay hidden until System Settings actually opens.
        if !hasSeenSettingsWindow {
            guard settingsRunning, settingsFrontmost, let bounds = settingsWindowBounds else {
                if case .armed(_, let armedAt, let timeout) = phase,
                   now.timeIntervalSince(armedAt) >= timeout {
                    dismiss()
                    return .dismiss(.armedTimeout)
                }
                return .none
            }
            hasSeenSettingsWindow = true
            let frame = PermissionCompanionGeometry.dockFrame(
                settingsWindowCGRect: bounds,
                panelSize: panelSize,
                visibleScreenFrames: visibleScreenFrames,
                primaryScreenHeight: primaryScreenHeight
            )
            phase = .visible(target: target, frame: frame)
            return .show(frame)
        }

        // System Settings has appeared; show only while System Settings is frontmost.
        if !settingsFrontmost {
            if case .visible = phase {
                phase = .hiddenForOtherApp(target: target)
                return .hide
            }
            return .none
        }

        guard let bounds = settingsWindowBounds else {
            if case .visible = phase {
                phase = .hiddenForOtherApp(target: target)
                return .hide
            }
            return .none
        }

        let nextFrame = PermissionCompanionGeometry.dockFrame(
            settingsWindowCGRect: bounds,
            panelSize: panelSize,
            visibleScreenFrames: visibleScreenFrames,
            primaryScreenHeight: primaryScreenHeight
        )
        if case .visible(_, let currentFrame) = phase, currentFrame == nextFrame {
            return .none
        }
        phase = .visible(target: target, frame: nextFrame)
        return .show(nextFrame)
    }
}

/// Truthful presentation phase for Screen Recording permission repair across Home and Setup.
/// Separates an active handoff to System Settings from a settled retry state so closing System
/// Settings never leaves an indefinite spinner.
enum ScreenRecordingWaitPhase: Equatable, Sendable {
    case granted
    case needsRestart
    case waitingForSettings
    case idleRetry
    case notPrompted

    static func resolve(
        screenRecordingGranted: Bool,
        needsRestart: Bool,
        hasPrompted: Bool,
        activelyWaiting: Bool
    ) -> ScreenRecordingWaitPhase {
        if screenRecordingGranted {
            return .granted
        }
        if needsRestart {
            return .needsRestart
        }
        if activelyWaiting {
            return .waitingForSettings
        }
        return hasPrompted ? .idleRetry : .notPrompted
    }
}

/// Direct-trigger action taken when an owner flips `audio` or `screen` on Home, Add More, or
/// its source page ("the platform's permission is the switch").
enum HomeMediaSwitchAction: Equatable, Sendable {
    case turnOff
    case turnOnAlreadyPermitted
    case openPaneAndRequestMicrophone
    case openPaneAndOpenMicrophoneSettings
    case openPaneAndRequestSystemAudio
    case openPaneAndOpenSystemAudioSettings
    case openPaneOnly
    case openPaneAndPromptScreenFirstTime
    case openPaneAndOpenScreenSettings

    static func resolve(
        source: DeckSource,
        on: Bool,
        microphoneGranted: Bool,
        microphoneCause: MicrophoneAuthorizationCause,
        systemAudioOn: Bool = false,
        systemAudioGranted: Bool = true,
        systemAudioCause: SystemAudioAuthorizationCause = .authorized,
        screenGranted: Bool,
        screenNeedsRestart: Bool,
        screenHasPrompted: Bool
    ) -> HomeMediaSwitchAction {
        guard on else { return .turnOff }
        switch source {
        case .audio:
            if !microphoneGranted {
                switch microphoneCause {
                case .notDetermined:
                    return .openPaneAndRequestMicrophone
                case .denied, .unknown:
                    return .openPaneAndOpenMicrophoneSettings
                case .restricted:
                    return .openPaneOnly
                case .authorized:
                    break
                }
            }
            if systemAudioOn && !systemAudioGranted {
                switch systemAudioCause {
                case .notDetermined:
                    return .openPaneAndRequestSystemAudio
                case .denied, .unknown:
                    return .openPaneAndOpenSystemAudioSettings
                case .authorized:
                    break
                }
            }
            return .turnOnAlreadyPermitted
        case .screen:
            if screenGranted { return .turnOnAlreadyPermitted }
            if screenNeedsRestart { return .openPaneOnly }
            return screenHasPrompted ? .openPaneAndOpenScreenSettings : .openPaneAndPromptScreenFirstTime
        default:
            return .turnOnAlreadyPermitted
        }
    }
}

/// Persists a one-shot Settings route across an explicit `reopen solstone` restart (with a short
/// TTL so an aborted restart never surprises a later launch).
enum PendingRestartReturnRoute {
    static let routeKey = "pendingRestartReturnRoute"
    static let timestampKey = "pendingRestartReturnRouteTimestamp"
    static let ttl: TimeInterval = 120

    static func save(
        route: String,
        now: Date = Date(),
        defaults: UserDefaults = .standard
    ) {
        defaults.set(route, forKey: routeKey)
        defaults.set(now.timeIntervalSince1970, forKey: timestampKey)
    }

    static func clear(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: routeKey)
        defaults.removeObject(forKey: timestampKey)
    }

    static func consume(
        now: Date = Date(),
        defaults: UserDefaults = .standard
    ) -> String? {
        guard let route = defaults.string(forKey: routeKey), !route.isEmpty else {
            return nil
        }
        let savedAt = defaults.double(forKey: timestampKey)
        clear(defaults: defaults)
        guard savedAt > 0 else { return nil }
        let age = now.timeIntervalSince1970 - savedAt
        guard age >= 0 && age <= ttl else { return nil }
        return route
    }
}
