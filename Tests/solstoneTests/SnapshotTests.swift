// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import CoreAudio
import os
import ServiceManagement
import SwiftUI
import SolstoneSPL
import Testing
import UserNotifications
import SolstoneCore
import JournalMarkKit
import SetupChrome
import UpdateKit
@testable import solstone

private func runGit(_ args: String...) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = Array(args)
    let pipe = Pipe()
    process.standardOutput = pipe
    try process.run()
    process.waitUntilExit()
    return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)!
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

private func makeSnapshotOutputDir() throws -> URL {
    let repoRoot = try runGit("rev-parse", "--show-toplevel")
    let gitHash = try runGit("rev-parse", "--short", "HEAD")

    let dirtyCheck = Process()
    dirtyCheck.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    dirtyCheck.arguments = ["diff", "--quiet", "HEAD"]
    dirtyCheck.currentDirectoryURL = URL(fileURLWithPath: repoRoot)
    try dirtyCheck.run()
    dirtyCheck.waitUntilExit()
    let isDirty = dirtyCheck.terminationStatus != 0

    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd_HHmmss"
    let dirName = "\(formatter.string(from: Date()))_\(gitHash)\(isDirty ? "-dirty" : "")"

    let url = URL(fileURLWithPath: repoRoot).appendingPathComponent("snapshots/\(dirName)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Suite("Snapshots")
@MainActor
struct SnapshotTests {
    private let isolatedDefaults = IsolatedUserDefaults()

    private static nonisolated(unsafe) var _outputDir: URL?

    private var outputDir: URL {
        get throws {
            if let dir = Self._outputDir { return dir }
            let dir = try makeSnapshotOutputDir()
            Self._outputDir = dir
            return dir
        }
    }

    init() {
        _ = NSApplication.shared
    }

    private func makeSnapshotUpdateController() -> UpdateController {
        UpdateController(
            feedURL: nil,
            publicKey: nil,
            log: Logger.setup,
            errorDomain: "app.solstone.observer.updates",
            defaults: isolatedDefaults.defaults
        ) { _, _ in nil }
    }

    private func render<V: View>(
        _ view: V,
        size: CGSize,
        to filename: String,
        appearance: NSAppearance? = nil,
        maximumWhiteRatio: Double? = nil
    ) throws {
        let hostingView = NSHostingView(rootView: view)
        hostingView.appearance = appearance
        hostingView.frame = NSRect(origin: .zero, size: size)
        hostingView.layoutSubtreeIfNeeded()

        guard let bitmapRep = hostingView.bitmapImageRepForCachingDisplay(in: hostingView.bounds) else {
            throw RenderError.noBitmap
        }
        hostingView.cacheDisplay(in: hostingView.bounds, to: bitmapRep)

        guard let pngData = bitmapRep.representation(using: .png, properties: [:]) else {
            throw RenderError.noPNG
        }

        let url = try outputDir.appendingPathComponent(filename)
        try pngData.write(to: url)

        guard let bitmapData = bitmapRep.bitmapData else { return }
        let bytesPerPixel = bitmapRep.bitsPerPixel / 8
        let bytesPerRow = bitmapRep.bytesPerRow
        let width = bitmapRep.pixelsWide
        let height = bitmapRep.pixelsHigh
        var backgroundCount = 0
        for y in 0..<height {
            for x in 0..<width {
                let pixel = bitmapData.advanced(by: y * bytesPerRow + x * bytesPerPixel)
                if pixel[0] >= 250, pixel[1] >= 250, pixel[2] >= 250 {
                    backgroundCount += 1
                }
            }
        }
        let whiteRatio = Double(backgroundCount) / Double(width * height)
        let threshold = maximumWhiteRatio ?? emptinessThreshold
        if whiteRatio > threshold {
            throw RenderError.emptyContent(filename: filename, whiteRatio: whiteRatio, threshold: threshold)
        }
    }

    private enum RenderError: Error, CustomStringConvertible {
        case noBitmap
        case noPNG
        case emptyContent(filename: String, whiteRatio: Double, threshold: Double)

        var description: String {
            switch self {
            case .noBitmap: return "failed to create bitmap rep"
            case .noPNG: return "failed to encode PNG"
            case let .emptyContent(filename, whiteRatio, threshold):
                return "\(filename): \(String(format: "%.3f", whiteRatio)) near-white exceeds \(String(format: "%.2f", threshold)) threshold"
            }
        }
    }

    private let menuSize = CGSize(width: 250, height: 350)

    private func markPermissionsReady(_ state: AppState) {
        state.initialPermissionCheckComplete = true
        state.capture.publishScreenRecordingPermission(.granted)
        state.microphoneAuthorizationCause = .authorized
    }

    private let statusIconSize = CGSize(width: 28, height: 28)

    private func statusIconSnapshot(icon: MenubarIconState, overlay: MenubarIconOverlayState) -> some View {
        MenubarIconGlyphView(icon: icon, overlay: overlay)
            .frame(width: 20, height: 20)
            .padding(4)
            .background(Color(nsColor: .windowBackgroundColor))
    }

    @Test func statusIconAttentionHaloLight() throws {
        try render(
            statusIconSnapshot(icon: .recording, overlay: .attention),
            size: statusIconSize,
            to: "status-icon-attention-light.png",
            appearance: try #require(NSAppearance(named: .aqua))
        )
    }

    @Test func statusIconAttentionHaloDark() throws {
        try render(
            statusIconSnapshot(icon: .recording, overlay: .attention),
            size: statusIconSize,
            to: "status-icon-attention-dark.png",
            appearance: try #require(NSAppearance(named: .darkAqua))
        )
    }

    @Test func statusIconClear() throws {
        try render(
            statusIconSnapshot(icon: .recording, overlay: .none),
            size: statusIconSize,
            to: "status-icon-clear.png",
            appearance: try #require(NSAppearance(named: .aqua))
        )
    }

    @Test func statusIconBundledJournalBadging() throws {
        let state = AppState.forSnapshot(config: AppConfig(serviceMode: .bundled))
        markPermissionsReady(state)
        state.isRecording = true
        let presentation = state.menubarPresentation(durableUpdateStatus: .idle)
        #expect(presentation.attention == .journal)
        #expect(presentation.overlayState == .attention)

        try render(
            statusIconSnapshot(icon: presentation.icon, overlay: presentation.overlayState),
            size: statusIconSize,
            to: "status-icon-bundled-journal-badging.png",
            appearance: try #require(NSAppearance(named: .aqua))
        )
    }

    @Test func statusIconUpdateAvailableRecordingBadging() throws {
        let presentation = classifyMenubarPresentation(
            observation: .observing,
            permissionsNeedAttention: false,
            journalNeedsAttention: false,
            durableUpdateStatus: .available(version: "1.3.9", releaseNotes: nil)
        )
        #expect(presentation.icon == .recording)
        #expect(presentation.attention == .updateAvailable)
        #expect(presentation.overlayState == .attention)

        try render(
            statusIconSnapshot(icon: presentation.icon, overlay: presentation.overlayState),
            size: statusIconSize,
            to: "status-icon-update-available-recording.png",
            appearance: try #require(NSAppearance(named: .aqua))
        )
    }

    @Test func menuStarting() throws {
        let state = AppState.forSnapshot()
        let updateController = makeSnapshotUpdateController()
        try render(MenuContent(appState: state, updateController: updateController), size: menuSize, to: "menu-starting.png")
    }

    @Test func menuObservingFullExternal() throws {
        let config = AppConfig(serverURL: "https://solstone.example.com", serverKey: "sk-test-key-1234")
        let state = AppState.forSnapshot(config: config)
        markPermissionsReady(state)
        state.isRecording = true
        state.uploadCoordinator.status = .synced
        let updateController = makeSnapshotUpdateController()
        try render(MenuContent(appState: state, updateController: updateController), size: menuSize, to: "menu-observing-full-external.png")
    }

    @Test func menuObservingFullBundled() throws {
        let state = AppState.forSnapshot(config: AppConfig(serviceMode: .bundled))
        markPermissionsReady(state)
        state.isRecording = true
        let updateController = makeSnapshotUpdateController()
        try render(MenuContent(appState: state, updateController: updateController), size: menuSize, to: "menu-observing-full-bundled.png")
    }

    @Test func menuObservingHalfOffline() throws {
        let config = AppConfig(serverURL: "https://solstone.example.com", serverKey: "sk-test-key-1234")
        let state = AppState.forSnapshot(config: config)
        markPermissionsReady(state)
        state.isRecording = true
        state.uploadCoordinator.status = .notSynced
        let updateController = makeSnapshotUpdateController()
        try render(MenuContent(appState: state, updateController: updateController), size: menuSize, to: "menu-observing-half-offline.png")
    }

    @Test func menuObservingHalfSyncPaused() throws {
        let config = AppConfig(
            serverURL: "https://solstone.example.com",
            serverKey: "sk-test-key-1234",
            syncPaused: true
        )
        let state = AppState.forSnapshot(config: config)
        markPermissionsReady(state)
        state.isRecording = true
        let updateController = makeSnapshotUpdateController()
        try render(MenuContent(appState: state, updateController: updateController), size: menuSize, to: "menu-observing-half-sync-paused.png")
    }

    @Test func menuObservingHalfLocalOnly() throws {
        let state = AppState.forSnapshot()
        markPermissionsReady(state)
        state.isRecording = true
        let updateController = makeSnapshotUpdateController()
        try render(MenuContent(appState: state, updateController: updateController), size: menuSize, to: "menu-observing-half-local-only.png")
    }

    @Test func menuObservingHalfBundledUnhealthy() throws {
        let state = AppState.forSnapshot(config: AppConfig(serviceMode: .bundled))
        markPermissionsReady(state)
        state.isRecording = true
        let updateController = makeSnapshotUpdateController()
        try render(MenuContent(appState: state, updateController: updateController), size: menuSize, to: "menu-observing-half-bundled-unhealthy.png")
    }

    @Test func menuObservingHalfStoppedByUser() throws {
        let state = AppState.forSnapshot(config: AppConfig(serviceMode: .bundled))
        markPermissionsReady(state)
        state.isRecording = true
        let updateController = makeSnapshotUpdateController()
        try render(MenuContent(appState: state, updateController: updateController), size: menuSize, to: "menu-observing-half-stopped-by-user.png")
    }

    @Test func menuPaused() throws {
        let state = AppState.forSnapshot()
        markPermissionsReady(state)
        state.isRecording = true
        state.pauseManager.pause(for: .seconds(125))
        let expectedHeader = pausedHeaderText(timeRemaining: state.pauseManager.remainingTime)
        #expect(expectedHeader.hasPrefix("paused, "))
        #expect(expectedHeader.hasSuffix(" left"))
        let updateController = makeSnapshotUpdateController()
        try render(MenuContent(appState: state, updateController: updateController), size: menuSize, to: "menu-paused.png")
    }

    @Test func menuPausedShort() throws {
        let longState = AppState.forSnapshot()
        markPermissionsReady(longState)
        longState.isRecording = true
        longState.pauseManager.pause(for: .seconds(125))
        let headerLong = pausedHeaderText(timeRemaining: longState.pauseManager.remainingTime)

        let state = AppState.forSnapshot()
        markPermissionsReady(state)
        state.isRecording = true
        state.pauseManager.pause(for: .seconds(35))
        let expectedHeader = pausedHeaderText(timeRemaining: state.pauseManager.remainingTime)
        #expect(expectedHeader.hasPrefix("paused, "))
        #expect(expectedHeader.hasSuffix(" left"))
        #expect(headerLong != expectedHeader)
        let updateController = makeSnapshotUpdateController()
        try render(MenuContent(appState: state, updateController: updateController), size: menuSize, to: "menu-paused-short.png")
    }

    @Test func menuPausedIndefinite() throws {
        let state = AppState.forSnapshot()
        markPermissionsReady(state)
        state.isRecording = true
        state.pauseManager.pause(for: .indefinite)
        #expect(pausedHeaderText(timeRemaining: state.pauseManager.remainingTime) == "paused")
        let updateController = makeSnapshotUpdateController()
        try render(MenuContent(appState: state, updateController: updateController), size: menuSize, to: "menu-paused-indefinite.png")
    }

    @Test func menuError() throws {
        let state = AppState.forSnapshot()
        state.errorMessage = "Screen recording permission denied"
        let updateController = makeSnapshotUpdateController()
        try render(MenuContent(appState: state, updateController: updateController), size: menuSize, to: "menu-error.png")
    }

    @Test func menuErrorPermissions() throws {
        let state = AppState.forSnapshot()
        state.initialPermissionCheckComplete = true
        state.capture.publishScreenRecordingPermission(.notGranted)
        state.microphoneAuthorizationCause = .denied
        let updateController = makeSnapshotUpdateController()
        try render(MenuContent(appState: state, updateController: updateController), size: menuSize, to: "menu-error-permissions.png")
    }

    @Test func menuErrorWedge() throws {
        let state = AppState.forSnapshot()
        markPermissionsReady(state)
        let updateController = makeSnapshotUpdateController()
        try render(MenuContent(appState: state, updateController: updateController), size: menuSize, to: "menu-error-wedge.png")
    }

    @Test func menuScreenFailure() throws {
        let state = AppState.forSnapshot(screenFailure: .couldNotStart)
        markPermissionsReady(state)
        state.isRecording = true
        let updateController = makeSnapshotUpdateController()
        try render(MenuContent(appState: state, updateController: updateController), size: menuSize, to: "menu-screen-failure.png")
    }

    private let settingsSize = CGSize(width: 800, height: 560)
    private let emptinessThreshold = 0.95  // blank-pane regressions (5fd16e5) rendered ~99% near-white; healthy snapshots stay below ~85%

    // MARK: - Capture sources

    @Test func settingsSourcesBothOn() throws {
        let state = AppState.forSnapshot()
        markPermissionsReady(state)
        state.isRecording = true
        state.captureManager.seedRecordingForTesting(
            currentSegment: FakeCaptureSegment(outputDirectory: FileManager.default.temporaryDirectory),
            sources: .all
        )
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .sources, initialStorageUsedMB: 42),
            size: settingsSize,
            to: "settings-sources-both-on.png"
        )
    }

    @Test func settingsSourcesMicrophoneOnly() throws {
        let state = AppState.forSnapshot(
            config: AppConfig(isScreenCaptureEnabled: false, isMicrophoneCaptureEnabled: true)
        )
        markPermissionsReady(state)
        state.isRecording = true
        state.captureManager.seedRecordingForTesting(
            currentSegment: FakeCaptureSegment(outputDirectory: FileManager.default.temporaryDirectory),
            sources: .microphone
        )
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .sources, initialStorageUsedMB: 42),
            size: settingsSize,
            to: "settings-sources-microphone-only.png"
        )
    }

    @Test func settingsSourcesBothOff() throws {
        let state = AppState.forSnapshot(
            config: AppConfig(isScreenCaptureEnabled: false, isMicrophoneCaptureEnabled: false)
        )
        markPermissionsReady(state)
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .sources, initialStorageUsedMB: 42),
            size: settingsSize,
            to: "settings-sources-both-off.png"
        )
    }

    // Everything granted, nothing running.
    @Test func settingsStatusBothSourcesOff() throws {
        let state = AppState.forSnapshot(
            config: AppConfig(isScreenCaptureEnabled: false, isMicrophoneCaptureEnabled: false)
        )
        markPermissionsReady(state)
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .status, initialStorageUsedMB: 42),
            size: settingsSize,
            to: "settings-status-both-sources-off.png"
        )
    }

    @Test func menuBothSourcesOff() throws {
        let state = AppState.forSnapshot(
            config: AppConfig(isScreenCaptureEnabled: false, isMicrophoneCaptureEnabled: false)
        )
        markPermissionsReady(state)
        let updateController = makeSnapshotUpdateController()
        try render(
            MenuContent(appState: state, updateController: updateController),
            size: menuSize,
            to: "menu-both-sources-off.png"
        )
    }

    @Test func menuObservingMicrophoneOnly() throws {
        let state = AppState.forSnapshot(
            config: AppConfig(isScreenCaptureEnabled: false, isMicrophoneCaptureEnabled: true)
        )
        markPermissionsReady(state)
        state.isRecording = true
        state.captureManager.seedRecordingForTesting(
            currentSegment: FakeCaptureSegment(outputDirectory: FileManager.default.temporaryDirectory),
            sources: .microphone
        )
        let updateController = makeSnapshotUpdateController()
        try render(
            MenuContent(appState: state, updateController: updateController),
            size: menuSize,
            to: "menu-observing-microphone-only.png"
        )
    }

    @Test func settingsObserver() throws {
        let state = AppState.forSnapshot()
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .observer, initialStorageUsedMB: 42),
            size: settingsSize,
            to: "settings-observer.png"
        )
    }

    @Test func settingsObserverAuthorizedNotifications() throws {
        let state = AppState.forSnapshot(notificationStatus: .authorized)
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .observer, initialStorageUsedMB: 42),
            size: settingsSize,
            to: "settings-observer-notifications-authorized.png"
        )
    }

    @Test func settingsObserverDeniedNotifications() throws {
        let state = AppState.forSnapshot(notificationStatus: .denied)
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .observer, initialStorageUsedMB: 42),
            size: settingsSize,
            to: "settings-observer-notifications-denied.png"
        )
    }

    @Test func settingsObserverProvisionalNotifications() throws {
        let state = AppState.forSnapshot(notificationStatus: .provisional)
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .observer, initialStorageUsedMB: 42),
            size: settingsSize,
            to: "settings-observer-notifications-provisional.png"
        )
    }

    @Test func settingsObserverShortcutOff() throws {
        let state = AppState.forSnapshot(shortcutState: .off)
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .observer, initialStorageUsedMB: 42),
            size: settingsSize,
            to: "settings-observer-shortcut-off.png"
        )
    }

    @Test func settingsObserverShortcutConfigured() throws {
        let chord = try #require(PauseShortcutChord(keyCode: 0, carbonModifiers: PauseShortcutChord.cmdKey))
        let state = AppState.forSnapshot(shortcutState: .active(chord))
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .observer, initialStorageUsedMB: 42),
            size: settingsSize,
            to: "settings-observer-shortcut-configured.png"
        )
    }

    @Test func settingsObserverShortcutConflict() throws {
        let chord = try #require(PauseShortcutChord(keyCode: 0, carbonModifiers: PauseShortcutChord.cmdKey))
        let state = AppState.forSnapshot(shortcutState: .conflict(chord))
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .observer, initialStorageUsedMB: 42),
            size: settingsSize,
            to: "settings-observer-shortcut-conflict.png"
        )
    }

    @Test func settingsServiceEmpty() throws {
        let state = AppState.forSnapshot()
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .service, initialStorageUsedMB: 42),
            size: settingsSize,
            to: "settings-service-empty.png"
        )
    }

    @Test func settingsServicePermissionsAttention() throws {
        let state = AppState.forSnapshot()
        state.initialPermissionCheckComplete = true
        state.capture.publishScreenRecordingPermission(.notGranted)
        state.microphoneAuthorizationCause = .authorized
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .service, initialStorageUsedMB: 42),
            size: settingsSize,
            to: "settings-service-permissions-attention.png"
        )
    }

    @Test func settingsServiceConfigured() throws {
        var config = AppConfig(serverURL: "https://solstone.example.com")
        config.serverKey = "sk-test-key-1234"
        let state = AppState.forSnapshot(config: config)
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .service, initialStorageUsedMB: 42),
            size: settingsSize,
            to: "settings-service-configured.png"
        )
    }

    @Test func settingsServiceYourJournalConfigured() throws {
        let config = AppConfig(
            serverURL: ServiceMode.bundledServiceURL,
            serverKey: "sk-test-key-1234",
            serviceMode: .external
        )
        let state = AppState.forSnapshot(config: config)
        state.setConfirmedMark(.uiTestSample)
        state.uploadCoordinator.status = .synced
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(
                appState: state,
                updateController: updateController,
                selectedTab: .service,
                initialStorageUsedMB: 42
            ),
            size: settingsSize,
            to: "settings-service-your-journal-configured.png"
        )
    }

    @Test func settingsServiceRelayUnavailable() throws {
        let config = AppConfig(
            serverURL: ServiceMode.bundledServiceURL,
            serverKey: "sk-test-key-1234",
            serviceMode: .external
        )
        let state = AppState.forSnapshot(
            config: config,
            initialTunnelPairing: pairing(relayEnrollment: .unavailable)
        )
        state.setConfirmedMark(.uiTestSample)
        state.uploadCoordinator.status = .synced
        #expect(state.tunnelLifecycleOwner.relayAccessStatus == .unavailable)
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(
                appState: state,
                updateController: updateController,
                selectedTab: .service,
                initialStorageUsedMB: 42,
                initialShowPairingFlow: true
            ),
            // This paired relay state repeats the journal mark inside pairing, so it needs a taller canvas.
            size: CGSize(width: settingsSize.width, height: 780),
            to: "settings-service-relay-unavailable.png"
        )
    }

    @Test func settingsServiceYourJournalUnconfigured() throws {
        let state = AppState.forSnapshot()
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(
                appState: state,
                updateController: updateController,
                selectedTab: .service,
                initialStorageUsedMB: 42,
                initialLocalDiscoveryCompleted: false,
                localIdentityFetch: { _ in .absent }
            ),
            size: settingsSize,
            to: "settings-service-your-journal-unconfigured.png"
        )
    }

    @Test func settingsServiceYourJournalFork() throws {
        let state = AppState.forSnapshot()
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(
                appState: state,
                updateController: updateController,
                selectedTab: .service,
                initialStorageUsedMB: 42,
                initialLocalDiscoveryCompleted: true
            ),
            size: settingsSize,
            to: "settings-service-your-journal-fork.png"
        )
    }

    @Test func settingsServiceFoundOnDiskJournal() throws {
        let state = AppState.forSnapshot()
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(
                appState: state,
                updateController: updateController,
                selectedTab: .service,
                initialStorageUsedMB: 42,
                initialLocalOnDiskDiscoveryPath: "/Users/owner/journal",
                initialLocalDiscoveryCompleted: true
            ),
            size: settingsSize,
            to: "settings-service-found-on-disk-journal.png"
        )
    }

    @Test func settingsServiceFoundLocalJournal() throws {
        let state = AppState.forSnapshot()
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(
                appState: state,
                updateController: updateController,
                selectedTab: .service,
                initialStorageUsedMB: 42,
                initialLocalJournalMark: .uiTestSample,
                initialLocalDiscoveryCompleted: true
            ),
            size: settingsSize,
            to: "settings-service-found-local-journal.png"
        )
    }

    private func markStates() -> some View {
        HStack(alignment: .top, spacing: 16) {
            JournalMarkView(mark: .uiTestSample)
            JournalMarkView(mark: .uiTestSample, isConfirmed: true)
            JournalMarkView(mark: nil)
            JournalMarkUnavailableView()
        }
        .padding(16)
        .frame(width: 960, height: 240)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @Test func journalMarkStatesLight() throws {
        try render(
            markStates(),
            size: CGSize(width: 960, height: 240),
            to: "journal-mark-states-light.png",
            appearance: NSAppearance(named: .aqua)
        )
    }

    @Test func journalMarkStatesDark() throws {
        try render(
            markStates(),
            size: CGSize(width: 960, height: 240),
            to: "journal-mark-states-dark.png",
            appearance: NSAppearance(named: .darkAqua)
        )
    }

    private func markSheet(_ phase: JournalMarkConfirmationDriver.Phase) -> some View {
        JournalMarkSheetContent(
            phase: phase,
            onMismatch: {},
            onConfirm: {},
            onCancelPairing: {},
            onContinueAnyway: {}
        )
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @Test func journalMarkSheetLocalWaiting() throws {
        let inputs = JournalPillInputs(markHeld: true, pending: 3)
        try render(
            JournalMarkSheetContent(phase: .valid(.uiTestSample), waiting: inputs.confirmationWaiting,
                                    onMismatch: {}, onConfirm: {}, onCancelPairing: {}, onContinueAnyway: {},
                                    allowContinueAnyway: false)
                .background(Color(nsColor: .windowBackgroundColor)),
            size: CGSize(width: 380, height: 510),
            to: "journal-mark-sheet-local.png"
        )
    }

    @Test func journalMarkSheetIdentified() throws {
        try render(
            markSheet(.valid(.uiTestSample)),
            size: CGSize(width: 380, height: 460),
            to: "journal-mark-sheet-identified.png"
        )
    }

    @Test func journalMarkSheetCouldntVerify() throws {
        try render(
            markSheet(.unverified),
            size: CGSize(width: 380, height: 460),
            to: "journal-mark-sheet-couldnt-verify.png"
        )
    }

    /// The sheet as an owner sees it: a mark derived from a journal ID, in both appearances.
    @Test func journalMarkSheetDerivedInBothAppearances() throws {
        JournalMarkFont.register()
        let derived = JournalMark(try markFromJournalID("f30ed159-ef46-8e9c-913f-e49f0fe7d201"))
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            try render(
                markSheet(.valid(derived)),
                size: CGSize(width: 380, height: 460),
                to: "journal-mark-sheet-derived-\(name).png",
                appearance: NSAppearance(named: appearance)
            )
            try render(
                markSheet(.unverified),
                size: CGSize(width: 380, height: 460),
                to: "journal-mark-sheet-unavailable-\(name).png",
                appearance: NSAppearance(named: appearance)
            )
        }
    }

    /// Settings' link to the journal on this Mac, in both appearances: a mark and one action.
    @Test func settingsSameComputerLinkPanel() throws {
        JournalMarkFont.register()
        let mark = JournalMark(try markFromJournalID("f30ed159-ef46-8e9c-913f-e49f0fe7d201"))
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let state = AppState.forSnapshot()
            let view = SettingsView(
                appState: state,
                updateController: makeSnapshotUpdateController(),
                selectedTab: .service,
                initialLocalJournalMark: mark,
                initialLocalDiscoveryCompleted: true
            )
            try render(
                view.background(Color(nsColor: .windowBackgroundColor)),
                size: settingsSize,
                to: "settings-same-computer-link-\(name).png",
                appearance: NSAppearance(named: appearance)
            )
        }
    }

    @Test func settingsServiceMigrationBanner() throws {
        let config = AppConfig(
            serverURL: ServiceMode.bundledServiceURL,
            serverKey: "sk-test-key-1234",
            serviceMode: .bundled
        )
        let state = AppState.forSnapshot(config: config)
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(
                appState: state,
                updateController: updateController,
                selectedTab: .service,
                initialStorageUsedMB: 42
            ),
            size: settingsSize,
            to: "settings-service-migration-banner.png"
        )
    }

    @Test func settingsMicrophones() throws {
        let config = AppConfig(
            microphonePriority: [
                MicrophoneEntry(uid: "uid-builtin", name: "MacBook Pro Microphone"),
                MicrophoneEntry(uid: "uid-usb", name: "Blue Yeti"),
                MicrophoneEntry(uid: "uid-bt", name: "AirPods Pro", isDisabled: true),
            ],
            microphoneGain: 2.0
        )
        let state = AppState.forSnapshot(config: config)
        let updateController = makeSnapshotUpdateController()
        state.audioDeviceMonitor.availableDevices = [
            AudioInputDevice(
                id: AudioDeviceID(1),
                name: "MacBook Pro Microphone",
                uid: "uid-builtin",
                manufacturer: "Apple Inc.",
                sampleRate: 48000,
                transportType: .builtin
            )
        ]
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .microphones),
            size: settingsSize,
            to: "settings-microphones.png"
        )
    }

    @Test func settingsMicrophonesEmpty() throws {
        let state = AppState.forSnapshot()
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .microphones),
            size: settingsSize,
            to: "settings-microphones-empty.png"
        )
    }

    @Test func settingsMicrophonesEmptyAccess() throws {
        let state = AppState.forSnapshot(emptyMicrophoneState: .access(.denied))
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .microphones),
            size: settingsSize,
            to: "settings-microphones-empty-access.png"
        )
    }

    @Test func settingsMicrophonesEmptyNoDevice() throws {
        let state = AppState.forSnapshot(emptyMicrophoneState: .connect)
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .microphones),
            size: settingsSize,
            to: "settings-microphones-empty-no-device.png"
        )
    }

    @Test func settingsPrivacy() throws {
        let config = AppConfig(
            excludedApps: [
                AppEntry(bundleID: "com.1password.1password", name: "1Password"),
                AppEntry(bundleID: "com.bitwarden.desktop", name: "Bitwarden"),
            ],
            excludedTitlePatterns: ["reddit"],
            excludePrivateBrowsing: true
        )
        let state = AppState.forSnapshot(config: config)
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .privacy),
            size: settingsSize,
            to: "settings-privacy.png"
        )
    }

    @Test func settingsPrivacyEmpty() throws {
        let config = AppConfig(
            excludedApps: [],
            excludedTitlePatterns: [],
            excludePrivateBrowsing: false
        )
        let state = AppState.forSnapshot(config: config)
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .privacy),
            size: settingsSize,
            to: "settings-privacy-empty.png"
        )
    }

    @Test func settingsPrivacyWebsitesEmpty() throws {
        let config = AppConfig(
            excludedApps: [],
            excludedTitlePatterns: [],
            excludedSites: [],
            excludePrivateBrowsing: false
        )
        let state = AppState.forSnapshot(config: config)
        let updateController = makeSnapshotUpdateController()
        let filename = "settings-privacy-websites-empty.png"
        defer { try? FileManager.default.removeItem(at: outputDir.appendingPathComponent(filename)) }
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .privacy),
            size: settingsSize,
            to: filename
        )
    }

    @Test func settingsPrivacyWebsitesList() throws {
        let config = AppConfig(
            excludedApps: [],
            excludedTitlePatterns: [],
            excludedSites: ["bank.com", "login.bank.com"],
            excludePrivateBrowsing: false
        )
        let state = AppState.forSnapshot(config: config, snapshotAccessibilityCaution: false)
        let updateController = makeSnapshotUpdateController()
        let filename = "settings-privacy-websites-list.png"
        defer { try? FileManager.default.removeItem(at: outputDir.appendingPathComponent(filename)) }
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .privacy),
            size: settingsSize,
            to: filename
        )
    }

    @Test func settingsPrivacyWebsitesAccessibilityCaution() throws {
        let config = AppConfig(
            excludedApps: [],
            excludedTitlePatterns: [],
            excludedSites: ["bank.com"],
            excludePrivateBrowsing: false
        )
        let state = AppState.forSnapshot(config: config, snapshotAccessibilityCaution: true)
        let updateController = makeSnapshotUpdateController()
        let filename = "settings-privacy-websites-accessibility-caution.png"
        defer { try? FileManager.default.removeItem(at: outputDir.appendingPathComponent(filename)) }
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .privacy),
            size: settingsSize,
            to: filename
        )
    }

    @Test func settingsPrivacyWebsitesBrowserCaution() throws {
        let config = AppConfig(
            excludedApps: [],
            excludedTitlePatterns: [],
            excludedSites: ["bank.com"],
            excludePrivateBrowsing: false
        )
        let state = AppState.forSnapshot(config: config, snapshotSafariCaution: true)
        let updateController = makeSnapshotUpdateController()
        let filename = "settings-privacy-websites-browser-caution.png"
        defer { try? FileManager.default.removeItem(at: outputDir.appendingPathComponent(filename)) }
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .privacy),
            size: settingsSize,
            to: filename
        )
    }

    @Test func settingsStatusStarting() throws {
        let state = AppState.forSnapshot(config: AppConfig(serviceMode: .bundled))
        let updateController = makeSnapshotUpdateController()
        state.uploadCoordinator.status = .synced
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .status, initialStorageUsedMB: 42),
            size: settingsSize,
            to: "settings-status-starting.png"
        )
    }

    @Test func settingsStatusRecording() throws {
        let state = AppState.forSnapshot(config: AppConfig(serviceMode: .bundled))
        let updateController = makeSnapshotUpdateController()
        markPermissionsReady(state)
        state.isRecording = true
        state.uploadCoordinator.status = .syncing(checked: 3, total: 10)
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .status, initialStorageUsedMB: 42),
            size: settingsSize,
            to: "settings-status-recording.png"
        )
    }

    @Test func settingsStatusSetupReady() throws {
        let store = InMemoryLastSuccessfulJournalContactStore()
        let deliveryStore = InMemoryLastJournalDeliveryStore()
        let state = AppState.forSnapshot(config: AppConfig(
            serverURL: ServiceMode.bundledServiceURL,
            serverKey: "observer-key",
            serviceMode: .external
        ), lastContactStore: store, lastDeliveryStore: deliveryStore)
        markPermissionsReady(state)
        state.isRecording = true
        state.uploadCoordinator.status = .synced
        let recentDate = Date(timeIntervalSinceNow: -120)
        let fingerprint = try #require(state.currentJournalIdentity().fingerprint?.value)
        store.write(LastSuccessfulJournalContactPayload(date: recentDate, fingerprint: fingerprint))
        #expect(deliveryStore.write(LastJournalDeliveryPayload(
            date: recentDate,
            fingerprint: fingerprint
        )) == .confirmed)
        state.uploadCoordinator.refreshLastSuccessfulJournalContact()
        state.uploadCoordinator.refreshLastJournalDelivery()
        #expect(state.uploadCoordinator.lastSuccessfulJournalContactOutcome == .synced(recentDate))
        #expect(state.uploadCoordinator.lastJournalDeliveryOutcome == .delivered(recentDate))
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(
                appState: state,
                updateController: updateController,
                selectedTab: .status,
                initialStorageUsedMB: 42,
                initialSetupProbeSnapshot: setupProbeSnapshot(
                    solAppPlacement: .ready,
                    journalAppInstalled: .ready
                )
            ),
            size: settingsSize,
            to: "settings-status-setup-ready.png"
        )
    }

    @Test func settingsStatusSetupNeedsAttention() throws {
        let state = AppState.forSnapshot()
        state.initialPermissionCheckComplete = true
        state.capture.publishScreenRecordingPermission(.notGranted)
        state.microphoneAuthorizationCause = .denied
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(
                appState: state,
                updateController: updateController,
                selectedTab: .status,
                initialStorageUsedMB: 42,
                initialSetupProbeSnapshot: setupProbeSnapshot(
                    solAppPlacement: .needsAttention,
                    journalAppInstalled: .needsAttention,
                    hasPromptedScreenRecording: true,
                    screenDiagnostic: ScreenRecordingPermissionDiagnostic(
                        preflightSucceeded: false,
                        sckFailedAfterPositivePreflight: false
                    )
                )
            ),
            size: settingsSize,
            to: "settings-status-setup-needs-attention.png"
        )
    }

    @Test func settingsStatusSetupUnavailable() throws {
        let state = AppState.forSnapshot(config: AppConfig(
            serverURL: ServiceMode.bundledServiceURL,
            serverKey: "observer-key",
            serviceMode: .external
        ))
        state.initialPermissionCheckComplete = true
        state.capture.publishScreenRecordingPermission(.notGranted)
        state.microphoneAuthorizationCause = .authorized
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(
                appState: state,
                updateController: updateController,
                selectedTab: .status,
                initialStorageUsedMB: 42,
                initialSetupProbeSnapshot: setupProbeSnapshot(
                    solAppPlacement: .ready,
                    journalAppInstalled: .unavailable,
                    screenDiagnostic: ScreenRecordingPermissionDiagnostic(
                        preflightSucceeded: true,
                        sckFailedAfterPositivePreflight: true
                    )
                )
            ),
            size: settingsSize,
            to: "settings-status-setup-unavailable.png"
        )
    }

    @Test func settingsStatusError() throws {
        let state = AppState.forSnapshot(config: AppConfig(serviceMode: .bundled))
        let updateController = makeSnapshotUpdateController()
        state.errorMessage = "observation stopped unexpectedly — try again to resume."
        #expect(state.observationRowState == .error)
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .status, initialStorageUsedMB: 42),
            size: settingsSize,
            to: "settings-status-error.png"
        )
    }

    @Test func statusCardScreenFailure() throws {
        let state = AppState.forSnapshot(initialTunnelPairing: pairing(), screenFailure: .couldNotStart)
        markPermissionsReady(state)
        state.isRecording = true
        let summary = StatusHealthSummary.make(
            serviceMode: state.config.serviceMode, isRecording: state.isRecording,
            isPaused: state.isPaused, held: false,
            hasPersistedPairing: state.tunnelLifecycleOwner.hasPersistedPairing,
            uploadStatus: .synced, pendingCount: 0, lastDeliveryOutcome: .delivered(Date()),
            journalSlot: "test-home", now: Date(), screenFailure: state.screenFailure
        )
        #expect(summary.axValue == AXID.Settings.Status.screenIntake)
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .status, initialStorageUsedMB: 42),
            size: settingsSize,
            to: "status-card-screen-failure.png"
        )
    }

    // Intentionally no settings-status-error-inflight.png snapshot: tryAgainInFlight
    // is view-local SettingsView @State with no init hook, and changes only during a retry.
    // Exercising it would require a production seam; this task only permits the
    // tunnel pairing injection seam above.

    @Test func settingsUpdatesFailedArm() throws {
        let controller = UpdateController(
            feedURL: "https://updates.solstone.app/solstone-macos/appcast.xml",
            publicKey: "11qYAYKxCrfVS/7TyWQHOg7hcvPa9jIlrwIaaPcHUho=",
            log: Logger.setup,
            errorDomain: "app.solstone.observer.updates",
            defaults: isolatedDefaults.defaults
        ) { _, _ in nil }
        #expect(controller.canCheckForUpdates)
        #expect(controller.updaterArmState == .failedToArm(reason: "the update system couldn't be prepared."))
        try render(
            SettingsView(appState: AppState.forSnapshot(), updateController: controller, selectedTab: .updates),
            size: settingsSize,
            to: "settings-updates-failed-arm.png"
        )
    }

    @Test func settingsPermissions() throws {
        let state = AppState.forSnapshot()
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .permissions),
            size: settingsSize,
            to: "settings-permissions.png"
        )
    }

    @Test func settingsPermissionsScreenWaiting() throws {
        let state = AppState.forSnapshot(
            screenPermissionProvider: ScreenRecordingPermissionProvider(
                hasPrompted: { true },
                preflight: { false },
                checkScreenRecording: { false },
                resetPromptedFlag: {}
            )
        )
        #expect(state.capture.screenRecordingHasPrompted())
        #expect(!state.screenRecordingGranted)
        #expect(!state.capture.screenRecordingNeedsRestart)
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .permissions),
            size: settingsSize,
            to: "settings-permissions-screen-waiting.png"
        )
    }

    @Test func settingsPermissionsScreenRestart() async throws {
        let state = AppState.forSnapshot(
            screenPermissionProvider: ScreenRecordingPermissionProvider(
                hasPrompted: { true },
                preflight: { false },
                checkScreenRecording: { false },
                resetPromptedFlag: {},
                probe: { .granted }
            )
        )
        await state.capture.probeScreenRecordingGrantIfWaiting()
        #expect(state.capture.screenRecordingNeedsRestart)
        #expect(!state.screenRecordingGranted)
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .permissions),
            size: settingsSize,
            to: "settings-permissions-screen-restart.png"
        )
    }

    @Test func settingsPermissionsRecovery() throws {
        let state = AppState.forSnapshot()
        state.initialPermissionCheckComplete = true
        state.capture.publishScreenRecordingPermission(.notGranted)
        state.microphoneAuthorizationCause = .authorized
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(
                appState: state,
                updateController: updateController,
                selectedTab: .permissions,
                initialSetupProbeSnapshot: setupProbeSnapshot(
                    hasPromptedScreenRecording: true,
                    screenDiagnostic: ScreenRecordingPermissionDiagnostic(
                        preflightSucceeded: false,
                        sckFailedAfterPositivePreflight: false
                    )
                )
            ),
            size: settingsSize,
            to: "settings-permissions-recovery.png"
        )
    }

    @Test func settingsPermissionsCDHashRecovery() throws {
        let state = AppState.forSnapshot()
        state.initialPermissionCheckComplete = true
        state.capture.publishScreenRecordingPermission(.notGranted)
        state.microphoneAuthorizationCause = .authorized
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(
                appState: state,
                updateController: updateController,
                selectedTab: .permissions,
                initialSetupProbeSnapshot: setupProbeSnapshot(
                    hasPromptedScreenRecording: false,
                    screenDiagnostic: ScreenRecordingPermissionDiagnostic(
                        preflightSucceeded: true,
                        sckFailedAfterPositivePreflight: true
                    )
                )
            ),
            size: settingsSize,
            to: "settings-permissions-cdhash-recovery.png"
        )
    }

    // MARK: - Onboarding Snapshots

    private let onboardingSize = CGSize(width: 880, height: 580)
    private let onboardingSun = SunArcBackgroundView(
        fixedDate: Date(timeIntervalSince1970: 1_790_190_000),
        timeZone: TimeZone(identifier: "America/Denver")!
    )
    /// 9 pm the same day, when the sky behind setup is dark in light mode too.
    private let onboardingNightSun = SunArcBackgroundView(
        fixedDate: Date(timeIntervalSince1970: 1_790_218_800),
        timeZone: TimeZone(identifier: "America/Denver")!
    )

    @Test func switchNotChangedPane() throws {
        try render(
            PairingSwitchNotChangedPane().padding(16).frame(width: 520).background(Color.white),
            size: CGSize(width: 520, height: 100),
            to: "settings-pairing-switch-not-changed.png",
            appearance: NSAppearance(named: .aqua)
        )
    }

    private final class SnapshotLoginItems: LoginItemService {
        var watchdogStatus: SMAppService.Status { .notRegistered }
        var mainAppStatus: SMAppService.Status { .notRegistered }
        func registerWatchdog() throws {}
        func unregisterWatchdog() throws {}
        func unregisterWatchdogAwaitingCompletion() async throws {}
        func unregisterMainApp() throws {}
    }

    @Test func settingsServiceMarkByHowItWasAnswered() throws {
        let paired = pairing(instanceID: "11111111-1111-1111-1111-111111111111", caChainPEM: testCACertPEM)
        let journal = journalMarkConfirmationIdentity(for: paired)
        for (compared, filename) in [
            (true, "settings-service-mark-compared.png"),
            (false, "settings-service-mark-continued-without-comparing.png")
        ] {
            let answers = InMemoryJournalMarkConfirmationStore()
            if compared {
                answers.confirm(journal)
            } else {
                answers.confirmWithoutComparison(journal)
            }
            let store = PairingStore(pairing: paired)
            let state = AppState.forLoginItemTest(
                config: AppConfig(serverURL: "https://solstone.example.com"),
                loginService: SnapshotLoginItems(),
                pairingStoring: store,
                pairingLoad: { try store.load() },
                journalMarkConfirmationStore: answers
            )
            state.setConfirmedMark(.uiTestSample)
            #expect(state.isJournalMarkCompared == compared)
            try render(
                SettingsView(appState: state, updateController: makeSnapshotUpdateController(), selectedTab: .service, initialStorageUsedMB: 42),
                size: settingsSize,
                to: filename
            )
        }
    }

    private func renderUnknownJournal(
        _ notices: [UnknownJournalNotice],
        expanded: Set<UnknownJournalSite>,
        size: CGSize,
        to filename: String,
        appearance: NSAppearance
    ) throws {
        try render(
            UnknownJournalNoticeList(
                notices: notices,
                yourJournal: .mark(.uiTestSample),
                initiallyExpanded: expanded,
                onPairAgain: {}
            )
            .padding(16)
            .frame(width: 560, alignment: .topLeading)
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .background(Color(nsColor: .windowBackgroundColor)),
            size: size,
            to: filename,
            appearance: appearance,
            // Two collapsed text rows are 96% near-white on macOS 27. They are
            // intentionally sparse; a missing view still fails this local limit.
            maximumWhiteRatio: expanded.isEmpty ? 0.98 : nil
        )
    }

    @Test func menuUnknownJournal() throws {
        let state = AppState.forSnapshot(initialTunnelPairing: pairing())
        markPermissionsReady(state)
        let notices = state.tunnelLifecycleOwner.unknownJournals
        notices.record(
            UnknownJournalSighting(dialled: .lanDirect(host: "192.168.4.63", port: 7657), claimedJournalID: nil),
            pairing: pairing()
        )
        notices.record(
            UnknownJournalSighting(dialled: URL(string: "https://relay.example")!.relayConnectedVia, claimedJournalID: nil),
            pairing: pairing()
        )
        try render(
            MenuContent(appState: state, updateController: makeSnapshotUpdateController()),
            size: menuSize,
            to: "menu-unknown-journal.png"
        )
    }

    @Test func unknownJournalNotices() throws {
        let address = UnknownJournalSite.address("192.168.4.63:7657")
        let claimedMark = JournalMark(
            icon1: JournalMark.uiTestSample.icon2,
            icon2: JournalMark.uiTestSample.icon1,
            words: ["bramble", "quokka"]
        )
        let claimed = UnknownJournalNotice(site: address, claimedJournalID: "jid", whatAnswered: .claimed(claimedMark))
        let noJID = UnknownJournalNotice(site: address, claimedJournalID: nil, whatAnswered: .notPresented)
        let relay = UnknownJournalNotice(site: .relay, claimedJournalID: nil, whatAnswered: .notPresented)
        let light = try #require(NSAppearance(named: .aqua))
        let dark = try #require(NSAppearance(named: .darkAqua))

        try renderUnknownJournal(
            [claimed, relay], expanded: [], size: CGSize(width: 560, height: 150),
            to: "settings-unknown-journal-rows.png", appearance: light
        )
        try renderUnknownJournal(
            [claimed], expanded: [address], size: CGSize(width: 560, height: 470),
            to: "settings-unknown-journal-detail-claimed.png", appearance: light
        )
        try renderUnknownJournal(
            [noJID], expanded: [address], size: CGSize(width: 560, height: 470),
            to: "settings-unknown-journal-detail-no-jid.png", appearance: light
        )
        try renderUnknownJournal(
            [noJID], expanded: [address], size: CGSize(width: 560, height: 470),
            to: "settings-unknown-journal-detail-no-jid-dark.png", appearance: dark
        )
        try renderUnknownJournal(
            [relay], expanded: [.relay], size: CGSize(width: 560, height: 430),
            to: "settings-unknown-journal-detail-relay.png", appearance: light
        )
    }

    private func renderOnboarding(model: SetupModel, state: AppState, sun: SunArcBackgroundView? = nil, to baseFilename: String) throws {
        JournalMarkFont.register()
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            try render(
                SetupView(model: model, appState: state, journalMarkDriver: JournalMarkConfirmationDriver(),
                          sun: sun ?? onboardingSun, welcomeFrameTime: baseFilename == "journal-transfer" ? 2.35 : 4.2,
                          connectChoiceRevealed: ["journal-create-revealed", "connect", "connect-guide"].contains(baseFilename),
                          guideExpanded: baseFilename == "connect-guide")
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .environment(\.colorScheme, appearance == .darkAqua ? .dark : .light),
                size: onboardingSize,
                to: "onboarding-\(baseFilename)-\(name).png",
                appearance: NSAppearance(named: appearance)
            )
        }
    }

    @Test func welcomeVectorsHaveMatchingArtboards() throws {
        #expect(WelcomeIllustration.layers.count == 7)
        for image in WelcomeIllustration.layers.values {
            #expect(image.size == CGSize(width: 325, height: 187))
        }
    }

    @Test func onboardingJournalStates() throws {
        // 1. journal-create
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("setup-render-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: dir) }
            let store = SetupContinuationStore(directory: dir)
            try store.save(SetupContinuation(phase: .journal))
            let model = SetupModel(enabled: true, mailboxDirectory: dir)
            let state = AppState.forSnapshot(
                config: AppConfig(isScreenCaptureEnabled: false, isMicrophoneCaptureEnabled: false),
                setupModel: model
            )
            try renderOnboarding(model: model, state: state, to: "journal-create")
            try renderOnboarding(model: model, state: state, to: "journal-transfer")
            try renderOnboarding(model: model, state: state, to: "connect")
            try renderOnboarding(model: model, state: state, to: "connect-guide")
        }

        // 2. journal-create-revealed
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("setup-render-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: dir) }
            let store = SetupContinuationStore(directory: dir)
            try store.save(SetupContinuation(phase: .journal))
            let model = SetupModel(enabled: true, mailboxDirectory: dir)
            let state = AppState.forSnapshot(
                config: AppConfig(isScreenCaptureEnabled: false, isMicrophoneCaptureEnabled: false),
                setupModel: model
            )
            state.pendingPairingLink = "solstone://pair#0R0J6HB7H6NWVVR1VTPVXVYAZTXBW0938NKRKAYDXW00"
            try renderOnboarding(model: model, state: state, to: "journal-create-revealed")
        }

        // 3. journal-activity
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("setup-render-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: dir) }
            let store = SetupContinuationStore(directory: dir)
            try store.save(SetupContinuation(phase: .journal))
            let model = SetupModel(enabled: true, mailboxDirectory: dir)
            model.journalPollingText = UICopy.SETUP_JOURNAL_STILL_BEING_SET_UP
            let state = AppState.forSnapshot(
                config: AppConfig(isScreenCaptureEnabled: false, isMicrophoneCaptureEnabled: false),
                setupModel: model
            )
            try renderOnboarding(model: model, state: state, to: "journal-activity")
        }

        // 3b. The same step for an owner who came from the app, waiting and then stopped.
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("setup-render-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: dir) }
            try SetupContinuationStore(directory: dir).save(SetupContinuation(phase: .journal, startedFromApp: true))
            let model = SetupModel(enabled: true, mailboxDirectory: dir)
            let state = AppState.forSnapshot(
                config: AppConfig(isScreenCaptureEnabled: false, isMicrophoneCaptureEnabled: false),
                setupModel: model
            )
            model.journalPollingText = UICopy.SETUP_JOURNAL_STILL_BEING_SET_UP
            try renderOnboarding(model: model, state: state, to: "journal-activity-from-app")
            model.journalPollingText = nil
            model.journalPollingError = UICopy.SETUP_COULDNT_REACH_YOUR_JOURNAL
            try renderOnboarding(model: model, state: state, to: "journal-failure-from-app")
        }

        // 4. journal-open-app
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("setup-render-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: dir) }
            let store = SetupContinuationStore(directory: dir)
            let accepted = SetupAcceptedStep5Snapshot(
                handoffID: UUID(),
                journalRootPath: "/fixture/journal",
                expectedInstanceID: "fixture-instance",
                expectedCAFingerprint: String(repeating: "a", count: 64)
            )
            try store.save(SetupContinuation(phase: .journal, accepted: accepted, mode: .supporting))
            let model = SetupModel(enabled: true, mailboxDirectory: dir)
            model.activate()
            #expect(model.isPeerSupportingSetup)
            let state = AppState.forSnapshot(
                config: AppConfig(isScreenCaptureEnabled: false, isMicrophoneCaptureEnabled: false),
                setupModel: model
            )
            try renderOnboarding(model: model, state: state, to: "journal-open-app")
        }

        // 5. journal-mark-pair
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("setup-render-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: dir) }
            let store = SetupContinuationStore(directory: dir)
            try store.save(SetupContinuation(phase: .journal))
            let model = SetupModel(enabled: true, mailboxDirectory: dir)
            model.olderDiscoveredMark = .uiTestSample
            let state = AppState.forSnapshot(
                config: AppConfig(isScreenCaptureEnabled: false, isMicrophoneCaptureEnabled: false),
                setupModel: model
            )
            try renderOnboarding(model: model, state: state, to: "journal-mark-pair")
        }

        // 6. journal-failure
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("setup-render-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: dir) }
            let store = SetupContinuationStore(directory: dir)
            try store.save(SetupContinuation(phase: .journal))
            let model = SetupModel(enabled: true, mailboxDirectory: dir)
            model.journalPollingError = UICopy.SETUP_COULDNT_INSTALL_JOURNAL_APP
            let state = AppState.forSnapshot(
                config: AppConfig(isScreenCaptureEnabled: false, isMicrophoneCaptureEnabled: false),
                setupModel: model
            )
            try renderOnboarding(model: model, state: state, to: "journal-failure")
        }
    }

    @Test func onboardingMicrophoneStates() throws {
        for mode in ["off", "on", "paused", "not-running", "repair"] {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("setup-render-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: dir) }
            let store = SetupContinuationStore(directory: dir)
            try store.save(SetupContinuation(phase: .microphone))
            let model = SetupModel(enabled: true, mailboxDirectory: dir)
            let isEnabled = mode != "off"
            let state = AppState.forSnapshot(
                config: AppConfig(isScreenCaptureEnabled: true, isMicrophoneCaptureEnabled: isEnabled),
                setupModel: model
            )
            switch mode {
            case "repair":
                state.capture.microphoneAuthorizationReader = { .denied }
                state.capture.refreshMicrophoneAuthorization()
            case "not-running":
                state.capture.microphoneAuthorizationReader = { .authorized }
                state.capture.refreshMicrophoneAuthorization()
            case "on":
                state.capture.microphoneAuthorizationReader = { .authorized }
                state.capture.refreshMicrophoneAuthorization()
                state.captureManager.seedRecordingForTesting(
                    currentSegment: FakeCaptureSegment(outputDirectory: dir),
                    sources: .microphone
                )
                state.capture.handleCaptureStateChange(.recording)
                state.microphoneInputPeakReader = { 0.3 }
            case "paused":
                state.capture.microphoneAuthorizationReader = { .authorized }
                state.capture.refreshMicrophoneAuthorization()
                state.captureManager.seedRecordingForTesting(
                    currentSegment: FakeCaptureSegment(outputDirectory: dir),
                    sources: .microphone
                )
                state.capture.handleCaptureStateChange(.paused(reasons: [.user]))
                state.pauseManager.pause(for: .indefinite)
            default: // off
                state.capture.microphoneAuthorizationReader = { .authorized }
                state.capture.refreshMicrophoneAuthorization()
            }
            try renderOnboarding(model: model, state: state, to: "microphone-\(mode)")
            if mode == "on" {
                try renderOnboarding(model: model, state: state, sun: onboardingNightSun, to: "microphone-on-night")
            }
        }
    }

    @Test func onboardingScreenStates() throws {
        for mode in ["off", "on", "paused", "repair"] {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("setup-render-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: dir) }
            let store = SetupContinuationStore(directory: dir)
            try store.save(SetupContinuation(phase: .screen))
            let model = SetupModel(enabled: true, mailboxDirectory: dir)
            let isEnabled = mode != "off"
            let state = AppState.forSnapshot(
                config: AppConfig(isScreenCaptureEnabled: isEnabled, isMicrophoneCaptureEnabled: true),
                setupModel: model
            )
            switch mode {
            case "repair":
                state.capture.publishScreenRecordingPermission(.notGranted)
                state.capture.screenRecordingNeedsRestart = true
            case "on":
                state.capture.publishScreenRecordingPermission(.granted)
                state.captureManager.seedRecordingForTesting(
                    currentSegment: FakeCaptureSegment(outputDirectory: dir),
                    sources: .all
                )
                state.capture.handleCaptureStateChange(.recording)
                let context = try #require(CGContext(data: nil, width: 320, height: 180, bitsPerComponent: 8,
                    bytesPerRow: 1280, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
                context.setFillColor(NSColor.windowBackgroundColor.cgColor)
                context.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
                context.setFillColor(NSColor.systemOrange.cgColor)
                context.fill(CGRect(x: 32, y: 32, width: 120, height: 80))
                state.updateLatestFrame(try #require(context.makeImage()), epoch: state.previewEpoch)
            case "paused":
                state.capture.publishScreenRecordingPermission(.granted)
                state.captureManager.seedRecordingForTesting(
                    currentSegment: FakeCaptureSegment(outputDirectory: dir),
                    sources: .all
                )
                state.capture.handleCaptureStateChange(.paused(reasons: [.user]))
                state.pauseManager.pause(for: .indefinite)
            default: // off
                state.capture.publishScreenRecordingPermission(.granted)
            }
            try renderOnboarding(model: model, state: state, to: "screen-\(mode)")
        }
    }

    @Test func onboardingConnectionStates() throws {
        // 1. connection-connecting
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("setup-render-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: dir) }
            let store = SetupContinuationStore(directory: dir)
            let accepted = SetupAcceptedStep5Snapshot(
                handoffID: UUID(),
                journalRootPath: "/fixture/journal",
                expectedInstanceID: "fixture-instance",
                expectedCAFingerprint: String(repeating: "a", count: 64)
            )
            try store.save(SetupContinuation(phase: .connection, accepted: accepted, mode: .supporting))
            let model = SetupModel(enabled: true, mailboxDirectory: dir)
            model.activate()
            #expect(model.isPeerSupportingSetup)
            model.publishConnectionStepState(.connecting)
            let state = AppState.forSnapshot(
                config: AppConfig(isScreenCaptureEnabled: true, isMicrophoneCaptureEnabled: true),
                setupModel: model
            )
            try renderOnboarding(model: model, state: state, to: "connection-connecting")
        }

        // 2. connection-connected-mark (confirmed and compared) & connection-connected-mark-uncompared
        for (compared, name) in [(true, "connection-connected-mark"), (false, "connection-connected-mark-uncompared")] {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("setup-render-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: dir) }
            let paired = pairing(instanceID: "11111111-1111-1111-1111-111111111111", caChainPEM: testCACertPEM)
            let journal = journalMarkConfirmationIdentity(for: paired)
            let answers = InMemoryJournalMarkConfirmationStore()
            if compared {
                answers.confirm(journal)
            } else {
                answers.confirmWithoutComparison(journal)
            }
            let pairingStore = PairingStore(pairing: paired)
            let store = SetupContinuationStore(directory: dir)
            let accepted = SetupAcceptedStep5Snapshot(
                handoffID: UUID(),
                journalRootPath: "/fixture/journal",
                expectedInstanceID: paired.instanceID,
                expectedCAFingerprint: String(repeating: "a", count: 64)
            )
            try store.save(SetupContinuation(phase: .connection, accepted: accepted, mode: .supporting))
            let model = SetupModel(enabled: true, mailboxDirectory: dir)
            model.activate()
            #expect(model.isPeerSupportingSetup)
            model.publishConnectionStepState(.connected(.uiTestSample))
            let state = AppState.forLoginItemTest(
                config: AppConfig(isScreenCaptureEnabled: true, isMicrophoneCaptureEnabled: true),
                loginService: SnapshotLoginItems(),
                pairingStoring: pairingStore,
                pairingLoad: { try pairingStore.load() },
                setupModel: model,
                journalMarkConfirmationStore: answers
            )
            state.setConfirmedMark(.uiTestSample)
            state.tunnelLifecycleOwner.state = .connected(localPort: 54321, via: .lan)
            #expect(state.isJournalMarkCompared == compared)
            try renderOnboarding(model: model, state: state, to: name)
        }

        // 2b. connection-unconfirmed (keyed pairing waiting on mark confirmation)
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("setup-render-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: dir) }
            let unconfirmedPairing = StoredPairing(
                instanceID: "11111111-1111-1111-1111-111111111111",
                homeLabel: "fixture-home",
                relayEndpoint: "",
                fingerprint: "fixture-fingerprint",
                clientCertPEM: "",
                clientKeyPEM: "",
                caChainPEM: testCACertPEM,
                relayEnrollment: .unavailable,
                localEndpoints: [],
                pairedAt: Date(),
                keyed: KeyedPairingInfo(
                    handle: Data([1, 2, 3, 4]),
                    revision: UUID(),
                    phase: .unconfirmed,
                    isRelay: false
                )
            )
            let pairingStore = PairingStore(pairing: unconfirmedPairing)
            let store = SetupContinuationStore(directory: dir)
            let accepted = SetupAcceptedStep5Snapshot(
                handoffID: UUID(),
                journalRootPath: "/fixture/journal",
                expectedInstanceID: unconfirmedPairing.instanceID,
                expectedCAFingerprint: String(repeating: "a", count: 64)
            )
            try store.save(SetupContinuation(phase: .connection, accepted: accepted, mode: .supporting))
            let model = SetupModel(enabled: true, mailboxDirectory: dir)
            model.activate()
            #expect(model.isPeerSupportingSetup)
            let state = AppState.forLoginItemTest(
                config: AppConfig(isScreenCaptureEnabled: true, isMicrophoneCaptureEnabled: true),
                loginService: SnapshotLoginItems(),
                pairingStoring: pairingStore,
                pairingLoad: { try pairingStore.load() },
                setupModel: model
            )
            #expect(state.canResumeKeyedComparison)
            #expect(!state.isJournalMarkConfirmed)
            try renderOnboarding(model: model, state: state, to: "connection-unconfirmed")
        }

        // 3. connection-connected-nomark
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("setup-render-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: dir) }
            let store = SetupContinuationStore(directory: dir)
            try store.save(SetupContinuation(phase: .connection))
            let model = SetupModel(enabled: true, mailboxDirectory: dir)
            let state = AppState.forSnapshot(
                config: AppConfig(isScreenCaptureEnabled: true, isMicrophoneCaptureEnabled: true),
                setupModel: model
            )
            state.tunnelLifecycleOwner.state = .connected(localPort: 54321, via: .lan)
            try renderOnboarding(model: model, state: state, to: "connection-connected-nomark")
        }

        // 4. connection-failed
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("setup-render-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: dir) }
            let store = SetupContinuationStore(directory: dir)
            let accepted = SetupAcceptedStep5Snapshot(
                handoffID: UUID(),
                journalRootPath: "/fixture/journal",
                expectedInstanceID: "fixture-instance",
                expectedCAFingerprint: String(repeating: "a", count: 64)
            )
            try store.save(SetupContinuation(phase: .connection, accepted: accepted, mode: .supporting))
            let model = SetupModel(enabled: true, mailboxDirectory: dir)
            model.activate()
            #expect(model.isPeerSupportingSetup)
            model.publishConnectionStepState(.failed(UICopy.SETUP_COULDNT_VERIFY_MARK))
            let state = AppState.forSnapshot(
                config: AppConfig(isScreenCaptureEnabled: true, isMicrophoneCaptureEnabled: true),
                setupModel: model
            )
            try renderOnboarding(model: model, state: state, to: "connection-failed")
        }
    }

    @Test func onboardingFooterDownloadStates() async throws {
        func job(_ state: SetupDownloadState, attempt: String? = nil, done: UInt64 = 0, total: UInt64? = nil,
                 code: String? = nil) -> SetupDownloadJob {
            SetupDownloadJob(state: state, attemptID: attempt, bytesDone: done, bytesTotal: total,
                             error: code.map { .init(code: $0, detail: "fixture detail") })
        }
        let speechDone = job(.complete, done: 483_300_000, total: 483_300_000)
        let thinkingRunning = SetupDownloads(
            speech: speechDone,
            thinking: job(.downloading, attempt: "attempt-1", done: 1_200_000_000, total: 3_430_000_000)
        )
        let thinkingFailed = SetupDownloads(
            speech: speechDone,
            thinking: job(.error, attempt: "attempt-1", code: "download_failed")
        )

        for (mode, downloads) in [("running", thinkingRunning), ("failed", thinkingFailed)] {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("setup-render-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: dir) }
            let accepted = SetupAcceptedStep5Snapshot(
                handoffID: UUID(),
                journalRootPath: "/fixture/journal",
                expectedInstanceID: "fixture-instance",
                expectedCAFingerprint: String(repeating: "a", count: 64)
            )
            try SetupContinuationStore(directory: dir).save(
                SetupContinuation(phase: .microphone, accepted: accepted, mode: .supporting)
            )
            let progress = SetupDownloadProgress(read: { _ in downloads }, send: { _ in })
            let model = SetupModel(enabled: true, mailboxDirectory: dir, downloadProgress: progress)
            let state = AppState.forSnapshot(
                config: AppConfig(isScreenCaptureEnabled: false, isMicrophoneCaptureEnabled: false),
                setupModel: model
            )
            let admission = SetupDownloadAdmission(
                handoffID: accepted.handoffID,
                credential: .init(fingerprint: "fixture-fingerprint", revision: "revision-1"),
                routeGeneration: 1,
                baseURL: "http://127.0.0.1:18321"
            )
            await progress.refresh(admission: { admission }, verifyDirect: { _ in true })
            #expect(model.isPeerSupportingSetup)
            try renderOnboarding(model: model, state: state, to: "footer-download-\(mode)")
        }
    }

    @Test func settingsPermissionsLiveOn() throws {
        let state = AppState.forSnapshot()
        markPermissionsReady(state)
        state.capture.microphoneAuthorizationReader = { .authorized }
        state.isRecording = true
        state.captureManager.seedRecordingForTesting(
            currentSegment: FakeCaptureSegment(outputDirectory: FileManager.default.temporaryDirectory),
            sources: .all
        )
        state.microphoneInputPeakReader = { Float(pow(10.0, -18.0 / 20.0)) }
        #expect(state.permissionSourceLiveState(for: .microphone) == .on)
        #expect(state.permissionSourceLiveState(for: .screen) == .on)
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .permissions),
            size: settingsSize,
            to: "settings-permissions-live-on.png"
        )
    }

    @Test func settingsPermissionsLivePaused() throws {
        let state = AppState.forSnapshot()
        markPermissionsReady(state)
        state.capture.microphoneAuthorizationReader = { .authorized }
        state.captureManager.seedRecordingForTesting(
            currentSegment: FakeCaptureSegment(outputDirectory: FileManager.default.temporaryDirectory),
            sources: .all
        )
        state.capture.handleCaptureStateChange(.paused(reasons: [.user]))
        state.pauseManager.pause(for: .minutes(15))
        #expect(state.permissionSourceLiveState(for: .microphone) == .paused(.owner))
        #expect(state.permissionSourceLiveState(for: .screen) == .paused(.owner))
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .permissions),
            size: settingsSize,
            to: "settings-permissions-live-paused.png"
        )
    }

    @Test func settingsPermissionsLiveOff() throws {
        let state = AppState.forSnapshot(config: AppConfig(isMicrophoneCaptureEnabled: false))
        markPermissionsReady(state)
        state.capture.microphoneAuthorizationReader = { .authorized }
        state.isRecording = true
        state.captureManager.seedRecordingForTesting(
            currentSegment: FakeCaptureSegment(outputDirectory: FileManager.default.temporaryDirectory),
            sources: .screen
        )
        #expect(state.permissionSourceLiveState(for: .microphone) == .off)
        #expect(state.permissionSourceLiveState(for: .screen) == .on)
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .permissions),
            size: settingsSize,
            to: "settings-permissions-live-off.png"
        )
    }

    @Test func settingsPermissionsMicDenied() throws {
        let state = AppState.forSnapshot()
        state.initialPermissionCheckComplete = true
        state.capture.publishScreenRecordingPermission(.granted)
        state.isRecording = true
        state.captureManager.seedRecordingForTesting(
            currentSegment: FakeCaptureSegment(outputDirectory: FileManager.default.temporaryDirectory),
            sources: .all
        )
        state.microphoneAuthorizationCause = .denied
        state.capture.microphoneAuthorizationReader = { .denied }
        #expect(state.permissionSourceLiveState(for: .screen) == .on)
        #expect(state.microphoneGranted == false)
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .permissions),
            size: settingsSize,
            to: "settings-permissions-mic-denied.png"
        )
    }

    @Test func settingsHelp() throws {
        let state = AppState.forSnapshot()
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(appState: state, updateController: updateController, selectedTab: .help),
            size: settingsSize,
            to: "settings-help.png"
        )
    }

    @Test func settingsHelpDiagnosticsExpanded() throws {
        let now = Date(timeIntervalSince1970: 1_000)
        let report = buildDiagnosticReport(DiagnosticReportInput(
            appVersion: AppVersion.short,
            screenRecording: .granted,
            microphone: .granted,
            isRecording: true,
            isPaused: false,
            hasError: false,
            lastDelivery: .delivered(now.addingTimeInterval(-120)),
            lastJournalContact: .synced(now.addingTimeInterval(-30)),
            evidence: .available(DiagnosticEvidenceEnvelope(
                schemaVersion: DiagnosticEvidenceEnvelope.currentSchemaVersion,
                entries: [
                    DiagnosticEvidenceEntry(
                        code: .appLaunch,
                        firstAt: now.addingTimeInterval(-300),
                        lastAt: now.addingTimeInterval(-300),
                        repeatCount: 1
                    ),
                    DiagnosticEvidenceEntry(
                        code: .captureOn,
                        firstAt: now.addingTimeInterval(-60),
                        lastAt: now.addingTimeInterval(-60),
                        repeatCount: 1
                    )
                ]
            )),
            ingestReason: nil,
            ingestRoute: nil,
            now: now
        ))
        let state = AppState.forSnapshot()
        let updateController = makeSnapshotUpdateController()
        try render(
            SettingsView(
                appState: state,
                updateController: updateController,
                selectedTab: .help,
                initialDiagnosticsExpanded: true,
                initialDiagnosticReport: report
            ),
            size: CGSize(width: settingsSize.width, height: 720),
            to: "settings-help-diagnostics-expanded.png"
        )
    }

    private let aboutSize = CGSize(width: 440, height: 400)

    @Test func about() throws {
        try render(
            AboutView(aboutBlock: { "solstone macos app 2.0.0 · macos 15.6 · arm64\njournal unknown" }, clipboardWrite: { _ in false }),
            size: aboutSize,
            to: "about.png"
        )
    }

    private func setupProbeSnapshot(
        solAppPlacement: SetupProbeOutcome = .ready,
        journalAppInstalled: SetupProbeOutcome = .ready,
        hasPromptedScreenRecording: Bool = false,
        screenDiagnostic: ScreenRecordingPermissionDiagnostic? = nil
    ) -> SetupProbeSnapshot {
        SetupProbeSnapshot(
            solAppPlacement: solAppPlacement,
            journalAppInstalled: journalAppInstalled,
            hasPromptedScreenRecording: hasPromptedScreenRecording,
            screenDiagnostic: screenDiagnostic
        )
    }

    @Test(arguments: [0.95, 0.98]) func emptinessGuardFiresOnBlankView(threshold: Double) {
        #expect {
            try render(Color.white, size: settingsSize, to: "blank-view-guard.png", maximumWhiteRatio: threshold)
        } throws: { error in
            guard case RenderError.emptyContent = error else { return false }
            return true
        }
    }
}
