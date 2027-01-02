// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import AVFoundation
import Observation
import Photos
import os

/// App-lifetime coordinator that docks solstone's floating companion `NSPanel` beside macOS
/// System Settings during Privacy & Security grants, feeds it live grant probes, and dismisses
/// it cleanly when System Settings closes or solstone regains focus.
@MainActor @Observable
final class PermissionCompanionCoordinator {
    static let shared = PermissionCompanionCoordinator()

    struct Dependencies {
        var now: @MainActor () -> Date
        var osMode: @MainActor () -> PermissionCompanionOSMode
        var openURL: @MainActor (URL) -> Bool
        var findSettingsPID: @MainActor () -> pid_t?
        var frontmostBundleID: @MainActor () -> String?
        var solstoneBundleID: String
        var settingsWindowBounds: @MainActor (pid_t) -> CGRect?
        var visibleScreenFrames: @MainActor () -> [CGRect]
        var primaryScreenHeight: @MainActor () -> CGFloat
        var copyToPasteboard: @MainActor (String) -> Bool
        var bringSolstoneFront: @MainActor () -> Void
        var appBundleURL: @MainActor () -> URL
        var installedBrowsers: @MainActor () -> [PrivateBrowser]
        var probeAccessibility: @Sendable () async -> (BrowserAccess, [PrivateBrowser])
        var microphoneAuthorized: @MainActor () -> Bool
        var systemAudioAuthorized: @MainActor () -> Bool = { SystemAudioTCCBridge.preflight() == .authorized }
        var photosAuthorized: @MainActor () -> Bool

        static func live() -> Dependencies {
            Dependencies(
                now: Date.init,
                osMode: { PermissionCompanionOSMode.current },
                openURL: { NSWorkspace.shared.open($0) },
                findSettingsPID: {
                    NSRunningApplication.runningApplications(
                        withBundleIdentifier: SystemSettingsWindowLocator.systemSettingsBundleID
                    ).first?.processIdentifier
                },
                frontmostBundleID: {
                    NSWorkspace.shared.frontmostApplication?.bundleIdentifier
                },
                solstoneBundleID: Bundle.main.bundleIdentifier ?? "app.solstone.observer",
                settingsWindowBounds: { pid in
                    SystemSettingsWindowLocator.currentMainWindowBounds(pid: pid)
                },
                visibleScreenFrames: {
                    NSScreen.screens.map(\.visibleFrame)
                },
                primaryScreenHeight: {
                    (NSScreen.screens.first(where: { $0.frame.origin == .zero }) ?? NSScreen.screens.first)?.frame.height ?? 900
                },
                copyToPasteboard: { text in
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    return pb.setString(text, forType: .string)
                },
                bringSolstoneFront: {
                    let hasSettingsWindow = NSApp?.windows.contains {
                        $0.sheetParent == nil && SolstoneSceneID.settings.matches(windowIdentifier: $0.identifier?.rawValue)
                    } ?? false
                    if hasSettingsWindow {
                        orderSolstoneSettingsWindowFront()
                    } else {
                        NotificationCenter.default.post(name: .openSettingsWindow, object: nil)
                        NSApp?.activate(ignoringOtherApps: true)
                    }
                },
                appBundleURL: {
                    Bundle.main.bundleURL
                },
                installedBrowsers: {
                    PrivateBrowser.installed
                },
                probeAccessibility: {
                    await Task.detached {
                        PrivateBrowser.invalidateInstalledCache()
                        let access = AccessibilityTitleReader().browserAccess(bypassCache: true)
                        return (access, PrivateBrowser.installed)
                    }.value
                },
                microphoneAuthorized: {
                    AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
                },
                systemAudioAuthorized: {
                    SystemAudioTCCBridge.preflight() == .authorized
                },
                photosAuthorized: {
                    PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized
                }
            )
        }
    }

    private(set) var activeTarget: PermissionCompanionTarget?
    private(set) var grantState: PermissionCompanionGrantState = .pending
    private(set) var pathCopiedFeedback = false
    private(set) var osMode: PermissionCompanionOSMode = .current
    private(set) var isDraggingChip = false

    @ObservationIgnored private var engine = PermissionCompanionSessionEngine()
    @ObservationIgnored private var dependencies: Dependencies
    @ObservationIgnored private var panelHost: (any PermissionCompanionPanelHosting)?
    @ObservationIgnored private let panelHostFactory: @MainActor (PermissionCompanionCoordinator) -> any PermissionCompanionPanelHosting
    @ObservationIgnored private var trackingTask: Task<Void, Never>?
    @ObservationIgnored private var probeTask: Task<Void, Never>?
    @ObservationIgnored private var copyResetTask: Task<Void, Never>?
    @ObservationIgnored private var requiredBrowsers: [PrivateBrowser]?
    @ObservationIgnored private weak var boundAppState: AppState?
    @ObservationIgnored private var onReopenScreen: (@MainActor () -> Void)?
    @ObservationIgnored private var sessionGeneration: UInt64 = 0
    @ObservationIgnored nonisolated(unsafe) private var workspaceTerminateObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var appTerminateObserver: NSObjectProtocol?
    @ObservationIgnored private let startBackgroundLoops: Bool

    deinit {
        if let workspaceTerminateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceTerminateObserver)
        }
        if let appTerminateObserver {
            NotificationCenter.default.removeObserver(appTerminateObserver)
        }
    }

    init(
        dependencies: Dependencies = .live(),
        panelHostFactory: @escaping @MainActor (PermissionCompanionCoordinator) -> any PermissionCompanionPanelHosting = { coordinator in
            PermissionCompanionPanelController(coordinator: coordinator)
        },
        startBackgroundLoops: Bool = true
    ) {
        self.dependencies = dependencies
        self.panelHostFactory = panelHostFactory
        self.startBackgroundLoops = startBackgroundLoops
        self.osMode = dependencies.osMode()
    }

    var isActive: Bool { activeTarget != nil }

    func isActive(for target: PermissionCompanionTarget) -> Bool {
        activeTarget == target
    }

    var appBundleURL: URL { dependencies.appBundleURL() }

    /// Arms the companion HUD for a target whose OS prompt is currently on screen (for example
    /// macOS's Screen Recording "Open System Settings / Deny" sheet). The panel stays invisible
    /// until System Settings actually opens, and disarms quietly if the owner clicks Deny.
    func arm(
        for target: PermissionCompanionTarget,
        appState: AppState? = AppState.shared,
        requiredBrowsers: [PrivateBrowser]? = nil,
        onReopenScreen: (@MainActor () -> Void)? = nil,
        armedTimeout: TimeInterval = PermissionCompanionSessionEngine.armedSheetTimeout
    ) {
        if let appState, appState.isSnapshot { return }
        if activeTarget != nil {
            dismiss(reason: .replacedByNewTarget)
        }
        installObserversIfNeeded()
        sessionGeneration &+= 1
        boundAppState = appState
        self.requiredBrowsers = requiredBrowsers
        self.onReopenScreen = onReopenScreen
        osMode = dependencies.osMode()
        pathCopiedFeedback = false
        isDraggingChip = false
        grantState = initialGrantState(for: target)
        activeTarget = target
        engine.begin(target: target, now: dependencies.now(), timeout: armedTimeout)
        panelHost?.refreshLayout()

        if target == .screenRecording {
            appState?.capture.noteApplicationDidBecomeActive()
        }

        if startBackgroundLoops {
            startTrackingLoop()
            startProbeLoop(for: target, generation: sessionGeneration)
        }
        Logger.setup.info("[PermissionCompanion] armed target=\(target.rawValue, privacy: .public) drag=\(self.osMode.supportsPrivacyListDrag, privacy: .public)")
    }

    /// Opens the System Settings Privacy pane for `target` and arms the floating companion HUD.
    /// Fails closed if `appState` is a snapshot or if macOS refuses every deep-link URL.
    @discardableResult
    func openSystemSettings(
        for target: PermissionCompanionTarget,
        appState: AppState? = AppState.shared,
        requiredBrowsers: [PrivateBrowser]? = nil,
        onReopenScreen: (@MainActor () -> Void)? = nil
    ) -> Bool {
        if let appState, appState.isSnapshot { return false }
        var opened = false
        for url in target.systemSettingsURLs {
            if dependencies.openURL(url) {
                opened = true
                break
            }
        }
        guard opened else {
            Logger.setup.warning("[PermissionCompanion] failed to open System Settings for target=\(target.rawValue, privacy: .public)")
            dismiss(reason: .openSettingsFailed)
            return false
        }
        arm(
            for: target,
            appState: appState,
            requiredBrowsers: requiredBrowsers,
            onReopenScreen: onReopenScreen,
            armedTimeout: PermissionCompanionSessionEngine.directOpenTimeout
        )
        return true
    }

    func dismissIfActive(for target: PermissionCompanionTarget, reason: PermissionCompanionDismissReason) {
        guard activeTarget == target else { return }
        dismiss(reason: reason)
    }

    func dismiss(reason: PermissionCompanionDismissReason) {
        guard let previousTarget = activeTarget else { return }
        sessionGeneration &+= 1
        trackingTask?.cancel()
        trackingTask = nil
        probeTask?.cancel()
        probeTask = nil
        copyResetTask?.cancel()
        copyResetTask = nil
        engine.dismiss()
        activeTarget = nil
        grantState = .pending
        pathCopiedFeedback = false
        isDraggingChip = false
        requiredBrowsers = nil
        onReopenScreen = nil
        panelHost?.hide()
        Logger.setup.info("[PermissionCompanion] dismissed target=\(previousTarget.rawValue, privacy: .public) reason=\(String(describing: reason), privacy: .public)")
    }

    // MARK: - HUD actions

    func returnToSolstone() {
        dismiss(reason: .ownerClickedBack)
        dependencies.bringSolstoneFront()
    }

    func closeFromPanel() {
        dismiss(reason: .ownerClosedPanel)
    }

    func copyAppPath() {
        let path = dependencies.appBundleURL().path
        guard dependencies.copyToPasteboard(path) else { return }
        pathCopiedFeedback = true
        copyResetTask?.cancel()
        copyResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            self?.pathCopiedFeedback = false
        }
    }

    /// The grant was asked for with screen off, as the protected video setting does.
    var screenSourceIsOff: Bool {
        boundAppState.map { !$0.config.isScreenCaptureEnabled } ?? false
    }

    func triggerReopenSolstone() {
        let reopen = onReopenScreen
        let state = boundAppState ?? AppState.shared
        dismiss(reason: .ownerClickedBack)
        if let reopen {
            reopen()
        } else if let state {
            if state.setupModel.phase == .screen {
                state.setupModel.prepareScreenRestart {
                    state.appQuitCoordinator.requestSettingsRestart()
                }
            } else {
                PendingRestartReturnRoute.save(route: "source:screen")
                state.appQuitCoordinator.requestSettingsRestart()
            }
        }
    }

    func setDraggingChip(_ dragging: Bool) {
        guard isDraggingChip != dragging else { return }
        isDraggingChip = dragging
        panelHost?.setDragPassthrough(dragging)
    }

    // MARK: - Tracking & Live Probes

    @discardableResult
    internal func performTrackingTick() -> PermissionCompanionTickEffect {
        guard activeTarget != nil, !isDraggingChip else { return .none }
        let settingsPID = dependencies.findSettingsPID()
        let frontmost = dependencies.frontmostBundleID()
        let settingsFrontmost = frontmost == SystemSettingsWindowLocator.systemSettingsBundleID
        let solstoneFrontmost = frontmost == dependencies.solstoneBundleID
        let bounds = settingsPID.flatMap { dependencies.settingsWindowBounds($0) }

        let host = ensurePanelHost()
        let panelSize = host.preferredPanelSize()
        let effect = engine.tick(
            now: dependencies.now(),
            isDragging: isDraggingChip,
            settingsRunning: settingsPID != nil,
            settingsFrontmost: settingsFrontmost,
            solstoneFrontmost: solstoneFrontmost,
            settingsWindowBounds: bounds,
            panelSize: panelSize,
            visibleScreenFrames: dependencies.visibleScreenFrames(),
            primaryScreenHeight: dependencies.primaryScreenHeight()
        )
        switch effect {
        case .none:
            break
        case .show(let frame):
            host.show(at: frame)
        case .hide:
            host.hide()
        case .dismiss(let reason):
            dismiss(reason: reason)
        }
        return effect
    }

    internal func performProbeTick() async {
        guard let target = activeTarget else { return }
        let generation = sessionGeneration
        switch target {
        case .screenRecording:
            guard let state = boundAppState else { return }
            if state.screenRecordingGranted {
                updateGrantState(.granted(requiresRestart: false))
                return
            }
            let grantedLive = await state.pollScreenRecordingGrantProgress()
            guard !Task.isCancelled, sessionGeneration == generation, activeTarget == .screenRecording else { return }
            if grantedLive || state.screenRecordingGranted {
                updateGrantState(.granted(requiresRestart: false))
            } else if state.capture.screenRecordingNeedsRestart {
                updateGrantState(.granted(requiresRestart: true))
            }
        case .accessibility:
            let (access, installed) = await dependencies.probeAccessibility()
            guard !Task.isCancelled, sessionGeneration == generation, activeTarget == .accessibility else { return }
            let next: PermissionCompanionGrantState
            if osMode.usesPerAppAccessibilityOverride {
                next = PermissionCompanionGrantState.forAccessibility(
                    access: access,
                    installed: installed,
                    requiredBrowsers: requiredBrowsers
                )
            } else {
                // On macOS 15–27.2 Accessibility is Mac-wide with drag-to-allow; stay in `.pending`
                // (keeping the drag chip visible) until the real read confirms access works.
                next = access == .every ? .granted(requiresRestart: false) : .pending
            }
            updateGrantState(next)
            if next.isGranted {
                AccessibilityTitleReader.invalidateBrowserAccessCache()
            }
        case .microphone:
            if dependencies.microphoneAuthorized() {
                updateGrantState(.granted(requiresRestart: false))
                if let state = boundAppState {
                    state.refreshMicrophoneAuthorization()
                    if !state.capture.isExplicitlyStopped {
                        await state.applySelectedSourcesToRunningSession()
                    }
                }
            }
        case .systemAudio:
            if dependencies.systemAudioAuthorized() {
                updateGrantState(.granted(requiresRestart: false))
                if let state = boundAppState {
                    _ = state.capture.refreshSystemAudioAuthorization(notifyChange: false)
                    if !state.capture.isExplicitlyStopped {
                        await state.applySelectedSourcesToRunningSession()
                    }
                }
            }
        case .photos:
            if dependencies.photosAuthorized() {
                updateGrantState(.granted(requiresRestart: false))
            }
        case .filesAndFolders, .automation:
            break
        }
    }

    internal func updateGrantState(_ next: PermissionCompanionGrantState) {
        guard grantState != next else { return }
        grantState = next
        // Always refresh layout (even when hidden behind Touch ID / SecurityAgent) so the
        // next show measures the updated SwiftUI tree instead of a stale cached size.
        panelHost?.refreshLayout()
        if case .visible = engine.phase {
            _ = performTrackingTick()
        }
    }

    private func initialGrantState(for target: PermissionCompanionTarget) -> PermissionCompanionGrantState {
        switch target {
        case .screenRecording:
            if let state = boundAppState {
                if state.screenRecordingGranted {
                    return .granted(requiresRestart: false)
                }
                if state.capture.screenRecordingNeedsRestart {
                    return .granted(requiresRestart: true)
                }
            }
            return .pending
        case .accessibility:
            if osMode.usesPerAppAccessibilityOverride {
                let installed = dependencies.installedBrowsers()
                let tracked = (requiredBrowsers ?? installed).filter { installed.contains($0) }
                let display = tracked.isEmpty ? installed : tracked
                return .accessibilityProgress(
                    listed: false,
                    browsers: display.map { PermissionCompanionBrowserPill(browser: $0, allowed: false) }
                )
            }
            return .pending
        case .microphone:
            return dependencies.microphoneAuthorized() ? .granted(requiresRestart: false) : .pending
        case .systemAudio:
            return dependencies.systemAudioAuthorized() ? .granted(requiresRestart: false) : .pending
        case .photos:
            return dependencies.photosAuthorized() ? .granted(requiresRestart: false) : .pending
        case .filesAndFolders, .automation:
            return .pending
        }
    }

    private func startTrackingLoop() {
        trackingTask?.cancel()
        trackingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.activeTarget != nil else { return }
                _ = self.performTrackingTick()
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
    }

    private func startProbeLoop(for target: PermissionCompanionTarget, generation: UInt64) {
        probeTask?.cancel()
        switch target {
        case .filesAndFolders, .automation:
            return
        case .screenRecording, .systemAudio, .accessibility, .microphone, .photos:
            break
        }
        probeTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.sessionGeneration == generation, self.activeTarget == target else { return }
                await self.performProbeTick()
                guard !Task.isCancelled, self.sessionGeneration == generation else { return }
                if self.grantState.isGranted { return }
                try? await Task.sleep(for: .milliseconds(1500))
            }
        }
    }

    private func ensurePanelHost() -> any PermissionCompanionPanelHosting {
        if let panelHost { return panelHost }
        let created = panelHostFactory(self)
        panelHost = created
        return created
    }

    private func installObserversIfNeeded() {
        guard workspaceTerminateObserver == nil else { return }
        workspaceTerminateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let bundleID = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            guard bundleID == SystemSettingsWindowLocator.systemSettingsBundleID else { return }
            MainActor.assumeIsolated {
                self?.dismiss(reason: .settingsClosed)
            }
        }
        appTerminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.dismiss(reason: .appTerminating)
            }
        }
    }
}

/// Narrow abstraction over the floating `NSPanel` so unit tests drive `PermissionCompanionCoordinator`
/// headlessly without creating AppKit windows.
@MainActor
protocol PermissionCompanionPanelHosting: AnyObject {
    func preferredPanelSize() -> CGSize
    func show(at frame: CGRect)
    func hide()
    func setDragPassthrough(_ passthrough: Bool)
    func refreshLayout()
}
