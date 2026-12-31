// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CoreGraphics
import Foundation
import os
import Testing
@testable import solstone

@Suite("PermissionCompanion")
struct PermissionCompanionTests {
    @Test func osModeDetectsMacOS273Cutoff() {
        let sequoia = PermissionCompanionOSMode.resolve(
            version: OperatingSystemVersion(majorVersion: 15, minorVersion: 4, patchVersion: 0)
        )
        #expect(sequoia.supportsPrivacyListDrag)
        #expect(!sequoia.usesPerAppAccessibilityOverride)
        #expect(UICopy.Websites.accessibilityName(macOS: sequoia.operatingSystemVersion) == "Accessibility")

        let tahoe = PermissionCompanionOSMode.resolve(
            version: OperatingSystemVersion(majorVersion: 26, minorVersion: 2, patchVersion: 0)
        )
        #expect(tahoe.supportsPrivacyListDrag)
        #expect(!tahoe.usesPerAppAccessibilityOverride)
        #expect(UICopy.Websites.accessibilityName(macOS: tahoe.operatingSystemVersion) == "Accessibility")

        let mac272 = PermissionCompanionOSMode.resolve(
            version: OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 9)
        )
        #expect(mac272.supportsPrivacyListDrag)
        #expect(!mac272.usesPerAppAccessibilityOverride)
        #expect(UICopy.Websites.accessibilityName(macOS: mac272.operatingSystemVersion) == "Device Control and Data Access")

        let mac273 = PermissionCompanionOSMode.resolve(
            version: OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)
        )
        #expect(!mac273.supportsPrivacyListDrag)
        #expect(mac273.usesPerAppAccessibilityOverride)
        #expect(UICopy.Websites.accessibilityName(macOS: mac273.operatingSystemVersion) == "System & App Protection Override")

        let mac280 = PermissionCompanionOSMode.resolve(
            version: OperatingSystemVersion(majorVersion: 28, minorVersion: 0, patchVersion: 0)
        )
        #expect(!mac280.supportsPrivacyListDrag)
        #expect(mac280.usesPerAppAccessibilityOverride)
    }

    @Test func targetMetadataMatchesScope() {
        for target in PermissionCompanionTarget.allCases {
            #expect(!target.systemSettingsURLs.isEmpty)
        }
        #expect(!PermissionCompanionTarget.screenRecording.isCompactReminder)
        #expect(!PermissionCompanionTarget.systemAudio.isCompactReminder)
        #expect(!PermissionCompanionTarget.accessibility.isCompactReminder)
        #expect(PermissionCompanionTarget.microphone.isCompactReminder)
        #expect(PermissionCompanionTarget.filesAndFolders.isCompactReminder)
        #expect(PermissionCompanionTarget.photos.isCompactReminder)
        #expect(PermissionCompanionTarget.automation.isCompactReminder)

        #expect(PermissionCompanionTarget.screenRecording.supportsCopyAppPathOn273)
        #expect(PermissionCompanionTarget.systemAudio.supportsCopyAppPathOn273)
        #expect(PermissionCompanionTarget.systemAudio.supportsLegacyDrag)
        #expect(!PermissionCompanionTarget.accessibility.supportsCopyAppPathOn273)
        #expect(PermissionCompanionTarget.systemAudio.systemSettingsURLs == PermissionCompanionTarget.screenRecording.systemSettingsURLs)
    }

    @Test func geometryConvertsQuartzToAppKitAndDocksBelowWhenRoomExists() {
        // Primary display 1440x900; visible frame leaves 70pt Dock at bottom and 25pt menu bar at top.
        let primaryHeight: CGFloat = 900
        let visible = [CGRect(x: 0, y: 70, width: 1440, height: 805)]
        // Quartz top-left rect: top=100, height=500 -> bottom at Quartz y=600 -> AppKit minY = 900 - 600 = 300.
        let settingsCG = CGRect(x: 300, y: 100, width: 720, height: 500)
        let panelSize = CGSize(width: 440, height: 110)

        let converted = PermissionCompanionGeometry.convertQuartzRectToAppKit(
            settingsCG,
            primaryScreenHeight: primaryHeight
        )
        #expect(converted == CGRect(x: 300, y: 300, width: 720, height: 500))

        let dock = PermissionCompanionGeometry.dockFrame(
            settingsWindowCGRect: settingsCG,
            panelSize: panelSize,
            visibleScreenFrames: visible,
            primaryScreenHeight: primaryHeight
        )
        // Right-aligned inside System Settings (300 + 720 - 440 - 16 = 564), 10pt below minY (300 - 10 - 110 = 180).
        #expect(dock == CGRect(x: 564, y: 180, width: 440, height: 110))
    }

    @Test func geometryDocksInsideBottomEdgeWhenSystemSettingsTouchesDock() {
        let primaryHeight: CGFloat = 900
        let visible = [CGRect(x: 0, y: 70, width: 1440, height: 805)]
        // System Settings bottom is right at AppKit y=80 (Quartz top=120, height=700 -> minY = 900 - 820 = 80).
        let settingsCG = CGRect(x: 300, y: 120, width: 720, height: 700)
        let panelSize = CGSize(width: 440, height: 110)

        let dock = PermissionCompanionGeometry.dockFrame(
            settingsWindowCGRect: settingsCG,
            panelSize: panelSize,
            visibleScreenFrames: visible,
            primaryScreenHeight: primaryHeight
        )
        // Below would be 80 - 10 - 110 = -40 (off-screen), so it docks inside bottom edge: 80 + 18 = 98.
        #expect(dock.origin.y == 98)
        #expect(dock.origin.y >= visible[0].minY + PermissionCompanionGeometry.defaultEdgeInset)
        #expect(dock.origin.x == 564)
    }

    @Test func geometrySupportsSecondaryDisplayAndClampsHorizontally() {
        let primaryHeight: CGFloat = 900
        let screens = [
            CGRect(x: 0, y: 70, width: 1440, height: 805),
            CGRect(x: 1440, y: 0, width: 1920, height: 1055),
        ]
        // Window sits on secondary monitor near right edge.
        let settingsCG = CGRect(x: 2800, y: 100, width: 700, height: 500)
        let panelSize = CGSize(width: 440, height: 100)

        let dock = PermissionCompanionGeometry.dockFrame(
            settingsWindowCGRect: settingsCG,
            panelSize: panelSize,
            visibleScreenFrames: screens,
            primaryScreenHeight: primaryHeight
        )
        // Clamped within secondary screen right edge (1440 + 1920 - 440 - 12 = 2908).
        #expect(dock.origin.x <= 2908)
        #expect(dock.origin.x >= 1452)
    }

    @Test func windowLocatorSkipsWrongPIDNonZeroLayerAndSmallPopovers() {
        let records = [
            SystemSettingsWindowRecord(ownerPID: 100, layer: 0, bounds: CGRect(x: 0, y: 0, width: 800, height: 600)),
            SystemSettingsWindowRecord(ownerPID: 200, layer: 3, bounds: CGRect(x: 10, y: 10, width: 700, height: 500)),
            SystemSettingsWindowRecord(ownerPID: 200, layer: 0, bounds: CGRect(x: 50, y: 50, width: 220, height: 120)),
            // Frontmost attached layer-0 modal sheet (e.g. macOS 27.3 Override `i` sheet) >= 400x300
            // must not hijack anchoring from the larger main System Settings window behind it.
            SystemSettingsWindowRecord(ownerPID: 200, layer: 0, bounds: CGRect(x: 310, y: 180, width: 480, height: 360)),
            SystemSettingsWindowRecord(ownerPID: 200, layer: 0, bounds: CGRect(x: 200, y: 120, width: 715, height: 620)),
            SystemSettingsWindowRecord(ownerPID: 200, layer: 0, bounds: CGRect(x: 400, y: 200, width: 715, height: 620)),
        ]
        let found = SystemSettingsWindowLocator.findMainWindowBounds(in: records, pid: 200)
        #expect(found == CGRect(x: 200, y: 120, width: 715, height: 620))
        #expect(SystemSettingsWindowLocator.findMainWindowBounds(in: records, pid: 999) == nil)
    }

    @Test func sessionEngineLifecycleHandlesArmedShowHideDragAndDismiss() {
        var engine = PermissionCompanionSessionEngine()
        let t0 = Date(timeIntervalSince1970: 1_000)
        let screens = [CGRect(x: 0, y: 70, width: 1440, height: 805)]
        let bounds = CGRect(x: 300, y: 100, width: 720, height: 500)
        let panelSize = CGSize(width: 440, height: 110)

        engine.begin(target: .screenRecording, now: t0)
        #expect(engine.isActive)

        // While Apple's modal sheet is open and System Settings hasn't opened yet, stay hidden.
        let e1 = engine.tick(
            now: t0.addingTimeInterval(2),
            isDragging: false,
            settingsRunning: false,
            settingsFrontmost: false,
            solstoneFrontmost: true,
            settingsWindowBounds: nil,
            panelSize: panelSize,
            visibleScreenFrames: screens,
            primaryScreenHeight: 900
        )
        #expect(e1 == .none)
        #expect(engine.isActive)

        // System Settings opens -> panel appears docked.
        let e2 = engine.tick(
            now: t0.addingTimeInterval(3),
            isDragging: false,
            settingsRunning: true,
            settingsFrontmost: true,
            solstoneFrontmost: false,
            settingsWindowBounds: bounds,
            panelSize: panelSize,
            visibleScreenFrames: screens,
            primaryScreenHeight: 900
        )
        guard case .show(let initialFrame) = e2 else {
            Issue.record("Expected .show when System Settings became frontmost, got \(e2)")
            return
        }
        #expect(initialFrame.size == panelSize)

        // While dragging chip, never hide or dismiss even if focus/bounds wobble.
        let eDrag = engine.tick(
            now: t0.addingTimeInterval(4),
            isDragging: true,
            settingsRunning: true,
            settingsFrontmost: false,
            solstoneFrontmost: true,
            settingsWindowBounds: nil,
            panelSize: panelSize,
            visibleScreenFrames: screens,
            primaryScreenHeight: 900
        )
        #expect(eDrag == .none)
        #expect(engine.isActive)

        // Owner clicks Safari (third-party app) -> hides cleanly without dismissing.
        let e3 = engine.tick(
            now: t0.addingTimeInterval(5),
            isDragging: false,
            settingsRunning: true,
            settingsFrontmost: false,
            solstoneFrontmost: false,
            settingsWindowBounds: bounds,
            panelSize: panelSize,
            visibleScreenFrames: screens,
            primaryScreenHeight: 900
        )
        #expect(e3 == .hide)
        #expect(engine.isActive)

        // Owner returns to System Settings -> shows again.
        let e4 = engine.tick(
            now: t0.addingTimeInterval(6),
            isDragging: false,
            settingsRunning: true,
            settingsFrontmost: true,
            solstoneFrontmost: false,
            settingsWindowBounds: bounds,
            panelSize: panelSize,
            visibleScreenFrames: screens,
            primaryScreenHeight: 900
        )
        #expect(e4 == .show(initialFrame))

        // Owner returns to solstone -> dismisses cleanly.
        let e5 = engine.tick(
            now: t0.addingTimeInterval(7),
            isDragging: false,
            settingsRunning: true,
            settingsFrontmost: false,
            solstoneFrontmost: true,
            settingsWindowBounds: bounds,
            panelSize: panelSize,
            visibleScreenFrames: screens,
            primaryScreenHeight: 900
        )
        #expect(e5 == .dismiss(.returnedToSolstone))
        #expect(!engine.isActive)
    }

    @Test func sessionEngineDismissesOnArmedTimeoutAndClosedSettings() {
        var engine = PermissionCompanionSessionEngine()
        let t0 = Date(timeIntervalSince1970: 2_000)
        let screens = [CGRect(x: 0, y: 70, width: 1440, height: 805)]
        let panelSize = CGSize(width: 440, height: 110)

        engine.begin(target: .screenRecording, now: t0)
        let timedOut = engine.tick(
            now: t0.addingTimeInterval(PermissionCompanionSessionEngine.armedSheetTimeout + 1),
            isDragging: false,
            settingsRunning: false,
            settingsFrontmost: false,
            solstoneFrontmost: true,
            settingsWindowBounds: nil,
            panelSize: panelSize,
            visibleScreenFrames: screens,
            primaryScreenHeight: 900
        )
        #expect(timedOut == .dismiss(.armedTimeout))

        // Direct open uses the shorter directOpenTimeout.
        engine.begin(target: .screenRecording, now: t0, timeout: PermissionCompanionSessionEngine.directOpenTimeout)
        let directTimedOut = engine.tick(
            now: t0.addingTimeInterval(PermissionCompanionSessionEngine.directOpenTimeout + 1),
            isDragging: false,
            settingsRunning: false,
            settingsFrontmost: false,
            solstoneFrontmost: true,
            settingsWindowBounds: nil,
            panelSize: panelSize,
            visibleScreenFrames: screens,
            primaryScreenHeight: 900
        )
        #expect(directTimedOut == .dismiss(.armedTimeout))

        // Second run: System Settings appears, then its window disappears for >= grace window.
        engine.begin(target: .screenRecording, now: t0)
        _ = engine.tick(
            now: t0.addingTimeInterval(1),
            isDragging: false,
            settingsRunning: true,
            settingsFrontmost: true,
            solstoneFrontmost: false,
            settingsWindowBounds: CGRect(x: 300, y: 100, width: 720, height: 500),
            panelSize: panelSize,
            visibleScreenFrames: screens,
            primaryScreenHeight: 900
        )
        let firstMiss = engine.tick(
            now: t0.addingTimeInterval(2),
            isDragging: false,
            settingsRunning: true,
            settingsFrontmost: false,
            solstoneFrontmost: false,
            settingsWindowBounds: nil,
            panelSize: panelSize,
            visibleScreenFrames: screens,
            primaryScreenHeight: 900
        )
        #expect(firstMiss == .hide)
        let closed = engine.tick(
            now: t0.addingTimeInterval(2 + PermissionCompanionSessionEngine.settingsMissingGrace + 0.1),
            isDragging: false,
            settingsRunning: true,
            settingsFrontmost: false,
            solstoneFrontmost: false,
            settingsWindowBounds: nil,
            panelSize: panelSize,
            visibleScreenFrames: screens,
            primaryScreenHeight: 900
        )
        #expect(closed == .dismiss(.settingsClosed))
    }

    @Test func accessibilityGrantStateTracksInstalledAndRequiredBrowsers() {
        let installed: [PrivateBrowser] = [.safari, .chrome, .firefox]

        let noneUnlisted = PermissionCompanionGrantState.forAccessibility(
            access: .none(listed: false),
            installed: installed
        )
        #expect(noneUnlisted == .accessibilityProgress(listed: false, browsers: [
            PermissionCompanionBrowserPill(browser: .safari, allowed: false),
            PermissionCompanionBrowserPill(browser: .chrome, allowed: false),
            PermissionCompanionBrowserPill(browser: .firefox, allowed: false),
        ]))

        let partial = PermissionCompanionGrantState.forAccessibility(
            access: .some(missing: [.chrome]),
            installed: installed
        )
        #expect(partial == .accessibilityProgress(listed: true, browsers: [
            PermissionCompanionBrowserPill(browser: .safari, allowed: true),
            PermissionCompanionBrowserPill(browser: .chrome, allowed: false),
            PermissionCompanionBrowserPill(browser: .firefox, allowed: true),
        ]))

        // When only accessibilityBrowsers are required (private windows), missing Firefox still counts as granted.
        let privateWindowsSatisfied = PermissionCompanionGrantState.forAccessibility(
            access: .some(missing: [.firefox]),
            installed: installed,
            requiredBrowsers: PrivateBrowser.accessibilityBrowsers
        )
        #expect(privateWindowsSatisfied == .granted(requiresRestart: false))

        let every = PermissionCompanionGrantState.forAccessibility(
            access: .every,
            installed: installed
        )
        #expect(every == .granted(requiresRestart: false))
    }

    @Test func screenRecordingWaitPhaseEliminatesEternalSpinner() {
        #expect(ScreenRecordingWaitPhase.resolve(
            screenRecordingGranted: false,
            needsRestart: false,
            hasPrompted: false,
            activelyWaiting: false
        ) == .notPrompted)

        #expect(ScreenRecordingWaitPhase.resolve(
            screenRecordingGranted: false,
            needsRestart: false,
            hasPrompted: true,
            activelyWaiting: true
        ) == .waitingForSettings)

        // Closing System Settings without granting settles cleanly to .idleRetry (no spinner).
        #expect(ScreenRecordingWaitPhase.resolve(
            screenRecordingGranted: false,
            needsRestart: false,
            hasPrompted: true,
            activelyWaiting: false
        ) == .idleRetry)

        #expect(ScreenRecordingWaitPhase.resolve(
            screenRecordingGranted: false,
            needsRestart: true,
            hasPrompted: true,
            activelyWaiting: false
        ) == .needsRestart)

        #expect(ScreenRecordingWaitPhase.resolve(
            screenRecordingGranted: true,
            needsRestart: false,
            hasPrompted: true,
            activelyWaiting: false
        ) == .granted)

        // Live grant always takes precedence over a stale needsRestart flag.
        #expect(ScreenRecordingWaitPhase.resolve(
            screenRecordingGranted: true,
            needsRestart: true,
            hasPrompted: true,
            activelyWaiting: false
        ) == .granted)
    }

    @Test func homeMediaSwitchActionRoutesEveryPermissionStateDirectly() {
        #expect(HomeMediaSwitchAction.resolve(
            source: .audio, on: true,
            microphoneGranted: false, microphoneCause: .notDetermined,
            screenGranted: false, screenNeedsRestart: false, screenHasPrompted: false
        ) == .openPaneAndRequestMicrophone)

        #expect(HomeMediaSwitchAction.resolve(
            source: .audio, on: true,
            microphoneGranted: false, microphoneCause: .denied,
            screenGranted: false, screenNeedsRestart: false, screenHasPrompted: false
        ) == .openPaneAndOpenMicrophoneSettings)

        #expect(HomeMediaSwitchAction.resolve(
            source: .audio, on: true,
            microphoneGranted: false, microphoneCause: .restricted,
            screenGranted: false, screenNeedsRestart: false, screenHasPrompted: false
        ) == .openPaneOnly)

        #expect(HomeMediaSwitchAction.resolve(
            source: .audio, on: true,
            microphoneGranted: true, microphoneCause: .authorized,
            screenGranted: false, screenNeedsRestart: false, screenHasPrompted: false
        ) == .turnOnAlreadyPermitted)

        #expect(HomeMediaSwitchAction.resolve(
            source: .audio, on: true,
            microphoneGranted: true, microphoneCause: .authorized,
            systemAudioOn: true, systemAudioGranted: false, systemAudioCause: .notDetermined,
            screenGranted: false, screenNeedsRestart: false, screenHasPrompted: false
        ) == .openPaneAndRequestSystemAudio)

        #expect(HomeMediaSwitchAction.resolve(
            source: .audio, on: true,
            microphoneGranted: true, microphoneCause: .authorized,
            systemAudioOn: true, systemAudioGranted: false, systemAudioCause: .denied,
            screenGranted: false, screenNeedsRestart: false, screenHasPrompted: false
        ) == .openPaneAndOpenSystemAudioSettings)

        #expect(HomeMediaSwitchAction.resolve(
            source: .audio, on: true,
            microphoneGranted: true, microphoneCause: .authorized,
            systemAudioOn: true, systemAudioGranted: false, systemAudioCause: .unknown,
            screenGranted: false, screenNeedsRestart: false, screenHasPrompted: false
        ) == .openPaneAndOpenSystemAudioSettings)

        #expect(HomeMediaSwitchAction.resolve(
            source: .audio, on: true,
            microphoneGranted: true, microphoneCause: .authorized,
            systemAudioOn: true, systemAudioGranted: true, systemAudioCause: .authorized,
            screenGranted: false, screenNeedsRestart: false, screenHasPrompted: false
        ) == .turnOnAlreadyPermitted)

        #expect(HomeMediaSwitchAction.resolve(
            source: .screen, on: true,
            microphoneGranted: false, microphoneCause: .notDetermined,
            screenGranted: false, screenNeedsRestart: false, screenHasPrompted: false
        ) == .openPaneAndPromptScreenFirstTime)

        #expect(HomeMediaSwitchAction.resolve(
            source: .screen, on: true,
            microphoneGranted: false, microphoneCause: .notDetermined,
            screenGranted: false, screenNeedsRestart: false, screenHasPrompted: true
        ) == .openPaneAndOpenScreenSettings)

        #expect(HomeMediaSwitchAction.resolve(
            source: .screen, on: true,
            microphoneGranted: false, microphoneCause: .notDetermined,
            screenGranted: false, screenNeedsRestart: true, screenHasPrompted: true
        ) == .openPaneOnly)

        #expect(HomeMediaSwitchAction.resolve(
            source: .screen, on: false,
            microphoneGranted: false, microphoneCause: .notDetermined,
            screenGranted: false, screenNeedsRestart: false, screenHasPrompted: false
        ) == .turnOff)
    }

    @Test func pendingRestartReturnRouteConsumesOnceAndHonorsTTL() {
        let isolated = IsolatedUserDefaults()
        let t0 = Date(timeIntervalSince1970: 5_000)

        PendingRestartReturnRoute.save(route: "privacy", now: t0, defaults: isolated.defaults)
        #expect(PendingRestartReturnRoute.consume(now: t0.addingTimeInterval(15), defaults: isolated.defaults) == "privacy")
        // One-shot: second consume returns nil.
        #expect(PendingRestartReturnRoute.consume(now: t0.addingTimeInterval(20), defaults: isolated.defaults) == nil)

        // Expired route returns nil and clears storage.
        PendingRestartReturnRoute.save(route: "privacy", now: t0, defaults: isolated.defaults)
        #expect(PendingRestartReturnRoute.consume(
            now: t0.addingTimeInterval(PendingRestartReturnRoute.ttl + 1),
            defaults: isolated.defaults
        ) == nil)
    }

    @MainActor
    private final class MockPanelHost: PermissionCompanionPanelHosting {
        var shownFrames: [CGRect] = []
        var hideCount = 0
        var dragPassthroughStates: [Bool] = []
        var layoutRefreshes = 0

        func preferredPanelSize() -> CGSize { CGSize(width: 440, height: 110) }
        func show(at frame: CGRect) { shownFrames.append(frame) }
        func hide() { hideCount += 1 }
        func setDragPassthrough(_ passthrough: Bool) { dragPassthroughStates.append(passthrough) }
        func refreshLayout() { layoutRefreshes += 1 }
    }

    @Test @MainActor func coordinatorDrivesLiveProbesCopyPathAndReopen() async {
        let mockHost = MockPanelHost()
        var openedURLs: [URL] = []
        var copiedStrings: [String] = []
        var broughtFront = 0
        var reopened = 0
        var now = Date(timeIntervalSince1970: 10_000)
        var settingsFrontmost = true
        let probeAccess = OSAllocatedUnfairLock(initialState: BrowserAccess.none(listed: false))

        let deps = PermissionCompanionCoordinator.Dependencies(
            now: { now },
            osMode: { PermissionCompanionOSMode.resolve(version: OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 1)) },
            openURL: { openedURLs.append($0); return true },
            findSettingsPID: { 4242 },
            frontmostBundleID: { settingsFrontmost ? SystemSettingsWindowLocator.systemSettingsBundleID : "app.solstone.observer" },
            solstoneBundleID: "app.solstone.observer",
            settingsWindowBounds: { _ in CGRect(x: 300, y: 100, width: 720, height: 500) },
            visibleScreenFrames: { [CGRect(x: 0, y: 70, width: 1440, height: 805)] },
            primaryScreenHeight: { 900 },
            copyToPasteboard: { copiedStrings.append($0); return true },
            bringSolstoneFront: { broughtFront += 1 },
            appBundleURL: { URL(fileURLWithPath: "/Applications/solstone.app") },
            installedBrowsers: { [.safari, .chrome] },
            probeAccessibility: { (probeAccess.withLock { $0 }, [.safari, .chrome]) },
            microphoneAuthorized: { false },
            photosAuthorized: { false }
        )

        let coordinator = PermissionCompanionCoordinator(
            dependencies: deps,
            panelHostFactory: { _ in mockHost },
            startBackgroundLoops: false
        )

        let opened = coordinator.openSystemSettings(
            for: .accessibility,
            appState: nil,
            requiredBrowsers: [.safari, .chrome]
        )
        #expect(opened)
        #expect(openedURLs == PermissionCompanionTarget.accessibility.systemSettingsURLs)
        #expect(coordinator.isActive(for: .accessibility))

        _ = coordinator.performTrackingTick()
        #expect(mockHost.shownFrames.count == 1)

        await coordinator.performProbeTick()
        #expect(coordinator.grantState == .accessibilityProgress(listed: false, browsers: [
            PermissionCompanionBrowserPill(browser: .safari, allowed: false),
            PermissionCompanionBrowserPill(browser: .chrome, allowed: false),
        ]))

        probeAccess.withLock { $0 = .some(missing: [.chrome]) }
        await coordinator.performProbeTick()
        #expect(coordinator.grantState == .accessibilityProgress(listed: true, browsers: [
            PermissionCompanionBrowserPill(browser: .safari, allowed: true),
            PermissionCompanionBrowserPill(browser: .chrome, allowed: false),
        ]))

        probeAccess.withLock { $0 = .every }
        await coordinator.performProbeTick()
        #expect(coordinator.grantState == .granted(requiresRestart: false))

        coordinator.copyAppPath()
        #expect(copiedStrings == ["/Applications/solstone.app"])
        #expect(coordinator.pathCopiedFeedback)

        coordinator.setDraggingChip(true)
        coordinator.setDraggingChip(false)
        #expect(mockHost.dragPassthroughStates == [true, false])

        coordinator.returnToSolstone()
        #expect(!coordinator.isActive)
        #expect(broughtFront == 1)

        // Screen Recording reopen callback fires cleanly from HUD.
        coordinator.arm(for: .screenRecording, appState: nil, onReopenScreen: { reopened += 1 })
        coordinator.triggerReopenSolstone()
        #expect(reopened == 1)
        #expect(!coordinator.isActive)

        // Dismiss matching target only.
        coordinator.arm(for: .microphone, appState: nil)
        coordinator.dismissIfActive(for: .screenRecording, reason: .sourceTurnedOff)
        #expect(coordinator.isActive(for: .microphone))
        coordinator.dismissIfActive(for: .microphone, reason: .sourceTurnedOff)
        #expect(!coordinator.isActive)

        // Coordinator-level returnedToSolstone dismissal via injected solstoneBundleID.
        coordinator.arm(for: .screenRecording, appState: nil)
        settingsFrontmost = true
        now = now.addingTimeInterval(1)
        _ = coordinator.performTrackingTick()
        #expect(coordinator.isActive(for: .screenRecording))
        settingsFrontmost = false
        now = now.addingTimeInterval(1)
        let returnEffect = coordinator.performTrackingTick()
        #expect(returnEffect == .dismiss(.returnedToSolstone))
        #expect(!coordinator.isActive)
    }

    @Test @MainActor func openSystemSettingsFailsClosedOnRefusedURLAndSnapshotAppState() {
        let mockHost = MockPanelHost()
        var openCalls = 0
        let deps = PermissionCompanionCoordinator.Dependencies(
            now: { Date(timeIntervalSince1970: 30_000) },
            osMode: { PermissionCompanionOSMode.resolve(version: OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 1)) },
            openURL: { _ in openCalls += 1; return false },
            findSettingsPID: { nil },
            frontmostBundleID: { nil },
            solstoneBundleID: "app.solstone.observer",
            settingsWindowBounds: { _ in nil },
            visibleScreenFrames: { [CGRect(x: 0, y: 70, width: 1440, height: 805)] },
            primaryScreenHeight: { 900 },
            copyToPasteboard: { _ in true },
            bringSolstoneFront: {},
            appBundleURL: { URL(fileURLWithPath: "/Applications/solstone.app") },
            installedBrowsers: { [] },
            probeAccessibility: { (.none(listed: false), []) },
            microphoneAuthorized: { false },
            photosAuthorized: { false }
        )
        let coordinator = PermissionCompanionCoordinator(
            dependencies: deps,
            panelHostFactory: { _ in mockHost },
            startBackgroundLoops: false
        )

        // When every URL fails to open, coordinator must not remain armed.
        let opened = coordinator.openSystemSettings(for: .screenRecording, appState: nil)
        #expect(!opened)
        #expect(openCalls == 1)
        #expect(!coordinator.isActive)

        // When appState is a snapshot, openSystemSettings must not call openURL at all.
        let snapshotState = AppState.forSnapshot()
        let snapshotOpened = coordinator.openSystemSettings(for: .screenRecording, appState: snapshotState)
        #expect(!snapshotOpened)
        #expect(openCalls == 1)
        #expect(!coordinator.isActive)
    }

    @Test @MainActor func realPanelControllerKeepsHostingFrameMatchedAcrossSteadyStateTicks() async {
        var controllerRef: PermissionCompanionPanelController?
        var settingsFrontmost = true
        let probeAccess = OSAllocatedUnfairLock(initialState: BrowserAccess.none(listed: false))
        let deps = PermissionCompanionCoordinator.Dependencies(
            now: { Date(timeIntervalSince1970: 40_000) },
            osMode: { PermissionCompanionOSMode.resolve(version: OperatingSystemVersion(majorVersion: 26, minorVersion: 2, patchVersion: 0)) },
            openURL: { _ in true },
            findSettingsPID: { 7777 },
            frontmostBundleID: { settingsFrontmost ? SystemSettingsWindowLocator.systemSettingsBundleID : "com.apple.SecurityAgent" },
            solstoneBundleID: "app.solstone.observer",
            settingsWindowBounds: { _ in CGRect(x: 300, y: 100, width: 720, height: 500) },
            visibleScreenFrames: { [CGRect(x: 0, y: 70, width: 1440, height: 805)] },
            primaryScreenHeight: { 900 },
            copyToPasteboard: { _ in true },
            bringSolstoneFront: {},
            appBundleURL: { URL(fileURLWithPath: "/Applications/solstone.app") },
            installedBrowsers: { [.safari, .chrome] },
            probeAccessibility: { (probeAccess.withLock { $0 }, [.safari, .chrome]) },
            microphoneAuthorized: { false },
            photosAuthorized: { false }
        )
        let coordinator = PermissionCompanionCoordinator(
            dependencies: deps,
            panelHostFactory: { coord in
                let controller = PermissionCompanionPanelController(coordinator: coord)
                controllerRef = controller
                return controller
            },
            startBackgroundLoops: false
        )
        defer { coordinator.dismiss(reason: .appTerminating) }

        coordinator.arm(for: .screenRecording, appState: nil)
        let firstEffect = coordinator.performTrackingTick()
        guard case .show(let shownFrame) = firstEffect, let controller = controllerRef else {
            Issue.record("Expected real panel controller to show on first tick")
            return
        }
        #expect(controller.panelFrameForTesting.size == shownFrame.size)
        #expect(controller.hostingViewFrameForTesting.size == shownFrame.size)

        // Repeated steady-state ticks return .none and MUST NOT stretch hostingView.frame to maxPanelHeight.
        for _ in 0..<5 {
            #expect(coordinator.performTrackingTick() == .none)
            #expect(controller.hostingViewFrameForTesting.size == controller.panelFrameForTesting.size)
        }

        // Mid-drag ticks return early without mutating hostingView.frame.
        coordinator.setDraggingChip(true)
        #expect(coordinator.performTrackingTick() == .none)
        #expect(controller.hostingViewFrameForTesting.size == controller.panelFrameForTesting.size)
        coordinator.setDraggingChip(false)

        // Panel reuse across dismiss -> re-arm with compact target re-measures cleanly (not clamped to stale empty size).
        coordinator.dismiss(reason: .ownerClosedPanel)
        coordinator.arm(for: .microphone, appState: nil)
        let compactEffect = coordinator.performTrackingTick()
        guard case .show(let compactFrame) = compactEffect else {
            Issue.record("Expected compact microphone panel to show after re-arm")
            return
        }
        #expect(compactFrame.width == 376)
        #expect(controller.panelFrameForTesting.size == compactFrame.size)
        #expect(controller.hostingViewFrameForTesting.size == compactFrame.size)

        // Re-arming full Screen Recording panel after compact reminder restores full width & non-clipped height.
        coordinator.dismiss(reason: .ownerClosedPanel)
        coordinator.arm(for: .screenRecording, appState: nil)
        let fullAgainEffect = coordinator.performTrackingTick()
        guard case .show(let fullAgainFrame) = fullAgainEffect else {
            Issue.record("Expected full screen recording panel to show after compact reuse")
            return
        }
        #expect(fullAgainFrame.width == 440)
        #expect(fullAgainFrame.height == shownFrame.height)
        #expect(controller.hostingViewFrameForTesting.size == fullAgainFrame.size)

        // Hidden-to-visible grant transition (e.g. Touch ID SecurityAgent sheet frontmost while grant lands).
        coordinator.dismiss(reason: .ownerClosedPanel)
        coordinator.arm(for: .accessibility, appState: nil)
        _ = coordinator.performTrackingTick()
        settingsFrontmost = false
        #expect(coordinator.performTrackingTick() == .hide)
        probeAccess.withLock { $0 = .every }
        await coordinator.performProbeTick()
        #expect(coordinator.grantState == .granted(requiresRestart: false))
        settingsFrontmost = true
        let reshownEffect = coordinator.performTrackingTick()
        guard case .show(let grantedFrame) = reshownEffect else {
            Issue.record("Expected granted HUD to re-show after SecurityAgent dismissed")
            return
        }
        #expect(grantedFrame.width == 440)
        #expect(controller.panelFrameForTesting.size == grantedFrame.size)
        #expect(controller.hostingViewFrameForTesting.size == grantedFrame.size)
    }

    @Test @MainActor func realPanelControllerReleasesCoordinatorWithoutRetainCycle() {
        weak var weakCoordinator: PermissionCompanionCoordinator?
        autoreleasepool {
            let deps = PermissionCompanionCoordinator.Dependencies(
                now: { Date(timeIntervalSince1970: 41_000) },
                osMode: { PermissionCompanionOSMode.resolve(version: OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 1)) },
                openURL: { _ in true },
                findSettingsPID: { 8888 },
                frontmostBundleID: { SystemSettingsWindowLocator.systemSettingsBundleID },
                solstoneBundleID: "app.solstone.observer",
                settingsWindowBounds: { _ in CGRect(x: 300, y: 100, width: 720, height: 500) },
                visibleScreenFrames: { [CGRect(x: 0, y: 70, width: 1440, height: 805)] },
                primaryScreenHeight: { 900 },
                copyToPasteboard: { _ in true },
                bringSolstoneFront: {},
                appBundleURL: { URL(fileURLWithPath: "/Applications/solstone.app") },
                installedBrowsers: { PrivateBrowser.allCases },
                probeAccessibility: { (.none(listed: false), PrivateBrowser.allCases) },
                microphoneAuthorized: { false },
                photosAuthorized: { false }
            )
            let coordinator = PermissionCompanionCoordinator(
                dependencies: deps,
                panelHostFactory: { PermissionCompanionPanelController(coordinator: $0) },
                startBackgroundLoops: false
            )
            weakCoordinator = coordinator
            coordinator.arm(for: .screenRecording, appState: nil)
            _ = coordinator.performTrackingTick()
            coordinator.dismiss(reason: .ownerClosedPanel)
        }
        #expect(weakCoordinator == nil)
    }

    @Test @MainActor func screenRecordingProbeCoversBothLiveGrantAndNeedsRestartPaths() async {
        // 1. Child-process grant probe (preflight false -> needsRestart true).
        let needsRestartState = AppState.forSnapshot(
            config: AppConfig(isScreenCaptureEnabled: true, isMicrophoneCaptureEnabled: false),
            screenPermissionProvider: ScreenRecordingPermissionProvider(
                hasPrompted: { true },
                preflight: { false },
                checkScreenRecording: { false },
                resetPromptedFlag: {},
                probe: { .granted }
            )
        )
        let liveGrantDetected = await needsRestartState.pollScreenRecordingGrantProgress()
        #expect(!liveGrantDetected)
        #expect(needsRestartState.capture.screenRecordingNeedsRestart)
        #expect(!needsRestartState.screenRecordingGranted)

        // Publishing a live .granted clears stale screenRecordingNeedsRestart.
        needsRestartState.capture.publishScreenRecordingPermission(.granted)
        #expect(needsRestartState.screenRecordingGranted)
        #expect(!needsRestartState.capture.screenRecordingNeedsRestart)

        // 2. In-process live grant (preflight true + checkScreenRecording true -> granted, no restart needed).
        let liveState = AppState.forSnapshot(
            config: AppConfig(isScreenCaptureEnabled: true, isMicrophoneCaptureEnabled: false),
            screenPermissionProvider: ScreenRecordingPermissionProvider(
                hasPrompted: { true },
                preflight: { true },
                checkScreenRecording: { true },
                resetPromptedFlag: {},
                probe: { .denied }
            )
        )
        let grantedLive = await liveState.pollScreenRecordingGrantProgress()
        #expect(grantedLive)
        #expect(liveState.screenRecordingGranted)
        #expect(!liveState.capture.screenRecordingNeedsRestart)

        // 3. Negative twins: already-granted or unprompted state must NOT poll SCK or clear an explicit stop.
        let checkCalls = OSAllocatedUnfairLock(initialState: 0)
        liveState.capture.isExplicitlyStopped = true
        let repeatedPoll = await liveState.pollScreenRecordingGrantProgress()
        #expect(!repeatedPoll)
        #expect(liveState.capture.isExplicitlyStopped)

        let unpromptedState = AppState.forSnapshot(
            config: AppConfig(isScreenCaptureEnabled: true, isMicrophoneCaptureEnabled: false),
            screenPermissionProvider: ScreenRecordingPermissionProvider(
                hasPrompted: { false },
                preflight: { true },
                checkScreenRecording: {
                    checkCalls.withLock { $0 += 1 }
                    return true
                },
                resetPromptedFlag: {},
                probe: { .granted }
            )
        )
        unpromptedState.capture.isExplicitlyStopped = true
        #expect(!(await unpromptedState.pollScreenRecordingGrantProgress()))
        #expect(checkCalls.withLock { $0 } == 0)
        #expect(unpromptedState.capture.isExplicitlyStopped)

        // 4. Even on a genuine live grant transition, an owner's explicit stop must stay respected.
        let stoppedGrantState = AppState.forSnapshot(
            config: AppConfig(isScreenCaptureEnabled: true, isMicrophoneCaptureEnabled: false),
            screenPermissionProvider: ScreenRecordingPermissionProvider(
                hasPrompted: { true },
                preflight: { true },
                checkScreenRecording: { true },
                resetPromptedFlag: {},
                probe: { .denied }
            )
        )
        stoppedGrantState.capture.isExplicitlyStopped = true
        #expect(await stoppedGrantState.pollScreenRecordingGrantProgress())
        #expect(stoppedGrantState.screenRecordingGranted)
        #expect(stoppedGrantState.capture.isExplicitlyStopped)
    }

    @Test @MainActor func legacyMacOSAccessibilityKeepsDragChipUntilGranted() async {
        let mockHost = MockPanelHost()
        let probeAccess = OSAllocatedUnfairLock(initialState: BrowserAccess.none(listed: false))
        let deps = PermissionCompanionCoordinator.Dependencies(
            now: { Date(timeIntervalSince1970: 20_000) },
            osMode: { PermissionCompanionOSMode.resolve(version: OperatingSystemVersion(majorVersion: 26, minorVersion: 2, patchVersion: 0)) },
            openURL: { _ in true },
            findSettingsPID: { 5151 },
            frontmostBundleID: { SystemSettingsWindowLocator.systemSettingsBundleID },
            solstoneBundleID: "app.solstone.observer",
            settingsWindowBounds: { _ in CGRect(x: 300, y: 100, width: 720, height: 500) },
            visibleScreenFrames: { [CGRect(x: 0, y: 70, width: 1440, height: 805)] },
            primaryScreenHeight: { 900 },
            copyToPasteboard: { _ in true },
            bringSolstoneFront: {},
            appBundleURL: { URL(fileURLWithPath: "/Applications/solstone.app") },
            installedBrowsers: { [.safari, .chrome] },
            probeAccessibility: { (probeAccess.withLock { $0 }, [.safari, .chrome]) },
            microphoneAuthorized: { false },
            photosAuthorized: { false }
        )
        let coordinator = PermissionCompanionCoordinator(
            dependencies: deps,
            panelHostFactory: { _ in mockHost },
            startBackgroundLoops: false
        )

        coordinator.openSystemSettings(for: .accessibility, appState: nil)
        await coordinator.performProbeTick()
        // Pre-27.3 must stay in .pending (showing the drag chip), never overwrite with 27.3 browser checklist.
        #expect(coordinator.grantState == .pending)

        probeAccess.withLock { $0 = .every }
        await coordinator.performProbeTick()
        #expect(coordinator.grantState == .granted(requiresRestart: false))
    }

    @Test @MainActor func systemAudioCompanionProbesLiveGrantAndRespectsExplicitStopWithoutBlockingOnScreenUserStop() async {
        let mockHost = MockPanelHost()
        let allowed = OSAllocatedUnfairLock(initialState: false)
        let deps = PermissionCompanionCoordinator.Dependencies(
            now: { Date(timeIntervalSince1970: 60_000) },
            osMode: { PermissionCompanionOSMode.resolve(version: OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 1)) },
            openURL: { _ in true },
            findSettingsPID: { 6262 },
            frontmostBundleID: { SystemSettingsWindowLocator.systemSettingsBundleID },
            solstoneBundleID: "app.solstone.observer",
            settingsWindowBounds: { _ in CGRect(x: 300, y: 100, width: 720, height: 500) },
            visibleScreenFrames: { [CGRect(x: 0, y: 70, width: 1440, height: 805)] },
            primaryScreenHeight: { 900 },
            copyToPasteboard: { _ in true },
            bringSolstoneFront: {},
            appBundleURL: { URL(fileURLWithPath: "/Applications/solstone.app") },
            installedBrowsers: { [] },
            probeAccessibility: { (.none(listed: false), []) },
            microphoneAuthorized: { true },
            systemAudioAuthorized: { allowed.withLock { $0 } },
            photosAuthorized: { false }
        )
        let coordinator = PermissionCompanionCoordinator(
            dependencies: deps,
            panelHostFactory: { _ in mockHost },
            startBackgroundLoops: false
        )

        let started = LockedArray<CaptureSources>([])
        let appState = AppState.forLoginItemTest(
            config: AppConfig(isScreenCaptureEnabled: false, isMicrophoneCaptureEnabled: true, isSystemAudioCaptureEnabled: true),
            loginService: FakeLoginItemService(watchdogStatus: .notRegistered, mainAppStatus: .notRegistered),
            systemAudioPermissionProvider: SystemAudioPermissionProvider(
                readAuthorization: { allowed.withLock { $0 } ? .authorized : .denied },
                requestAuthorization: { allowed.withLock { $0 } },
                hasPrompted: { true },
                markPrompted: {}
            ),
            captureStartOperation: { _, sources, _ in
                started.append(sources)
                return .committed
            }
        )
        appState.isTerminating = false
        appState.microphoneAuthorizationCause = .authorized
        appState.capture.isUserStopped = true // screen-only stop must NOT block audio grant reconciliation

        #expect(coordinator.openSystemSettings(for: .systemAudio, appState: appState))
        #expect(coordinator.grantState == .pending)

        await coordinator.performProbeTick()
        #expect(coordinator.grantState == .pending)

        allowed.withLock { $0 = true }
        await coordinator.performProbeTick()
        #expect(coordinator.grantState == .granted(requiresRestart: false))
        #expect(appState.systemAudioGranted)
        #expect(started.all == [[.microphone, .systemAudio]])

        // Negative twin: explicit owner stop (`isExplicitlyStopped == true`) suppresses auto-start
        // even when the companion probe sees kTCCServiceAudioCapture transition to granted.
        allowed.withLock { $0 = false }
        let stoppedCoordinator = PermissionCompanionCoordinator(
            dependencies: deps,
            panelHostFactory: { _ in MockPanelHost() },
            startBackgroundLoops: false
        )
        let stoppedStarts = LockedArray<CaptureSources>([])
        let stoppedAppState = AppState.forLoginItemTest(
            config: AppConfig(isScreenCaptureEnabled: false, isMicrophoneCaptureEnabled: true, isSystemAudioCaptureEnabled: true),
            loginService: FakeLoginItemService(watchdogStatus: .notRegistered, mainAppStatus: .notRegistered),
            systemAudioPermissionProvider: SystemAudioPermissionProvider(
                readAuthorization: { allowed.withLock { $0 } ? .authorized : .denied },
                requestAuthorization: { allowed.withLock { $0 } },
                hasPrompted: { true },
                markPrompted: {}
            ),
            captureStartOperation: { _, sources, _ in
                stoppedStarts.append(sources)
                return .committed
            }
        )
        stoppedAppState.isTerminating = false
        stoppedAppState.microphoneAuthorizationCause = .authorized
        _ = await stoppedAppState.capture.stopRecording(reason: .user)
        #expect(stoppedAppState.capture.isExplicitlyStopped)

        #expect(stoppedCoordinator.openSystemSettings(for: .systemAudio, appState: stoppedAppState))
        allowed.withLock { $0 = true }
        await stoppedCoordinator.performProbeTick()
        #expect(stoppedCoordinator.grantState == .granted(requiresRestart: false))
        #expect(stoppedAppState.systemAudioGranted)
        #expect(stoppedStarts.all.isEmpty)
    }
}
