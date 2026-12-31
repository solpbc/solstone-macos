// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import SetupChrome
import SwiftUI
import SolstoneCore

/// Warm flat permission repair card container matching the desktop shell palette in light and dark mode.
struct PermissionRepairCardContainer<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(SetupChromeColor.card(for: colorScheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(SetupChromeColor.hairline2(for: colorScheme), lineWidth: 1)
            )
    }
}

struct PermissionSourceLiveRowView: View {
    let source: CaptureSources
    let appState: AppState
    var showOffHint: Bool = true
    var onOpenSources: (() -> Void)? = nil
    var onCheckStatus: (() -> Void)? = nil

    var body: some View {
        let liveState = appState.permissionSourceLiveState(for: source)
        let controls = appState.permissionSourceLiveControls(for: source)
        let isScreen = source.contains(.screen)
        let isMicrophone = source.contains(.microphone)
        let liveStateAXID = isScreen ? AXID.Settings.Permissions.screenRecordingLiveState : (isMicrophone ? AXID.Settings.Permissions.microphoneLiveState : nil)
        let pauseAXID = isScreen ? AXID.Settings.Permissions.screenRecordingPause : (isMicrophone ? AXID.Settings.Permissions.microphonePause : nil)
        let resumeAXID = isScreen ? AXID.Settings.Permissions.screenRecordingResume : (isMicrophone ? AXID.Settings.Permissions.microphoneResume : nil)
        let openSourcesAXID = isScreen ? AXID.Settings.Permissions.screenRecordingOpenSources : (isMicrophone ? AXID.Settings.Permissions.microphoneOpenSources : nil)
        let checkStatusAXID = isScreen ? AXID.Settings.Permissions.screenRecordingCheckStatus : (isMicrophone ? AXID.Settings.Permissions.microphoneCheckStatus : nil)

        if let liveStateAXID {
            AXStateCompanion(id: liveStateAXID, value: liveState.axState.axToken)
        }

        HStack(spacing: 6) {
            if liveState == .on {
                Image(systemName: "circle.fill")
                    .foregroundStyle(.green)
                Text(UICopy.SETTINGS_PERMISSIONS_LIVE_ON)
            } else {
                Image(systemName: "circle")
                    .foregroundStyle(.secondary)
                switch liveState {
                case .on:
                    EmptyView()
                case .paused(.owner):
                    let _ = appState.pauseManager.refreshTick
                    Text(pausedHeaderText(timeRemaining: appState.pauseManager.remainingTime))
                case .paused(.protectedVideo):
                    Text(UICopy.SETTINGS_OBSERVATION_PROTECTED_VIDEO)
                case .off:
                    Text(UICopy.SETTINGS_PERMISSIONS_LIVE_OFF)
                case .notRunning:
                    Text(UICopy.SETTINGS_PERMISSIONS_LIVE_NOT_RUNNING)
                }
            }

            if isMicrophone, liveState == .on {
                TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                    MicrophoneLevelMeter(peak: appState.microphoneInputPeak)
                }
            }

            Spacer()

            if controls.pause {
                Menu(MacStrings.macos_desktop_shared_setup_wizardpausefailure()) {
                    Button(MacStrings.macos_setup_n15minutes()) {
                        appState.pauseManager.pause(for: .minutes(15))
                    }
                    Button(MacStrings.macos_setup_n30minutes()) {
                        appState.pauseManager.pause(for: .minutes(30))
                    }
                    Button(MacStrings.macos_setup_n1hour()) {
                        appState.pauseManager.pause(for: .minutes(60))
                    }
                    Button(MacStrings.macos_setup_untiliresume()) {
                        appState.pauseManager.pause(for: .indefinite)
                    }
                }
                .fixedSize()
                .accessibilityIdentifier(pauseAXID ?? "")
            } else if controls.resume {
                Button(MacStrings.macos_desktop_shared_setup_wizardpausefailure2()) {
                    appState.pauseManager.resume()
                }
                .accessibilityIdentifier(resumeAXID ?? "")
            } else if controls.openSources {
                if let onOpenSources {
                    Button(UICopy.SOURCES_OPEN_ACTION) {
                        onOpenSources()
                    }
                    .accessibilityIdentifier(openSourcesAXID ?? "")
                }
            } else if controls.checkStatus {
                if let onCheckStatus {
                    Button(UICopy.SETTINGS_PERMISSIONS_CHECK_STATUS) {
                        onCheckStatus()
                    }
                    .accessibilityIdentifier(checkStatusAXID ?? "")
                }
            }
        }

        switch liveState {
        case .on:
            Text(UICopy.SETTINGS_PERMISSIONS_LIVE_ON_HINT)
                .font(.caption)
                .foregroundStyle(.secondary)
        case .paused(let reason):
            Text(UICopy.pausedHint(activityGoesOn: appState.config.activityGoesOn(whilePausedFor: reason)))
                .font(.caption)
                .foregroundStyle(.secondary)
        case .off:
            if showOffHint {
                Text(UICopy.SETTINGS_PERMISSIONS_LIVE_OFF_HINT)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .notRunning:
            EmptyView()
        }
    }
}

struct MicrophonePermissionRepairView: View {
    let cause: MicrophoneAuthorizationCause
    let onRequestAccess: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch cause {
            case .authorized:
                EmptyView()
            case .denied:
                microphoneSettingsButton(message: UICopy.SETTINGS_PERMISSIONS_MIC_DENIED)
            case .restricted:
                Text(UICopy.SETTINGS_PERMISSIONS_MIC_RESTRICTED)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .notDetermined:
                Button(UICopy.SETTINGS_PERMISSIONS_ENABLE_MICROPHONE) {
                    onRequestAccess()
                }
                .buttonStyle(SetupPrimaryButtonStyle())
                .accessibilityIdentifier(AXID.Settings.Permissions.microphoneGrantAccess)
            case .unknown:
                microphoneSettingsButton(message: UICopy.SETTINGS_SETUP_SHARED_COULD_NOT_CHECK)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func microphoneSettingsButton(message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(UICopy.SETTINGS_PERMISSIONS_OPEN_SYSTEM_SETTINGS) {
                onOpenSettings()
            }
            .buttonStyle(SetupPrimaryButtonStyle())
            .accessibilityIdentifier(AXID.Settings.Permissions.microphoneGrantAccess)
        }
    }
}

struct ScreenRecordingPermissionRepairView: View {
    let phase: ScreenRecordingWaitPhase
    let showResetHint: Bool
    let onEnable: () -> Void
    let onOpenSettings: () -> Void
    let onRestart: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch phase {
            case .needsRestart:
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(SetupChromeColor.solOrange)
                    Text(UICopy.SOURCES_RESTART_READY)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button(UICopy.SOURCES_RESTART) {
                    onRestart()
                }
                .buttonStyle(SetupPrimaryButtonStyle())
                .accessibilityIdentifier(AXID.Settings.Permissions.screenRecordingRestartNow)

            case .waitingForSettings:
                Text(UICopy.SETTINGS_PERMISSIONS_SCREEN_EXPLAINER)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                resetHintIfNeeded
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text(UICopy.SETTINGS_PERMISSIONS_SCREEN_WAITING)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { waitingButtons }
                    VStack(alignment: .leading, spacing: 8) { waitingButtons }
                }

            case .idleRetry:
                Text(UICopy.SETTINGS_PERMISSIONS_SCREEN_EXPLAINER)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                resetHintIfNeeded
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { waitingButtons }
                    VStack(alignment: .leading, spacing: 8) { waitingButtons }
                }

            case .notPrompted, .granted:
                Text(UICopy.SETTINGS_PERMISSIONS_SCREEN_EXPLAINER)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                resetHintIfNeeded
                Button(UICopy.SETTINGS_PERMISSIONS_ENABLE_SCREEN_RECORDING) {
                    onEnable()
                }
                .buttonStyle(SetupPrimaryButtonStyle())
                .accessibilityIdentifier(AXID.Settings.Permissions.screenRecordingEnable)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var resetHintIfNeeded: some View {
        if showResetHint {
            Text(UICopy.SETTINGS_PERMISSIONS_SCREEN_RECORDING_RESET_HINT)
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier(AXID.Settings.Permissions.screenRecordingResetHint)
        }
    }

    @ViewBuilder
    private var waitingButtons: some View {
        Button(UICopy.SETTINGS_PERMISSIONS_OPEN_SYSTEM_SETTINGS) {
            onOpenSettings()
        }
        .buttonStyle(SetupPrimaryButtonStyle())
        .accessibilityIdentifier(AXID.Settings.Permissions.screenRecordingOpenSystemSettings)
        Button(UICopy.SETTINGS_PERMISSIONS_SCREEN_REOPEN) {
            onRestart()
        }
        .buttonStyle(.link)
        .accessibilityIdentifier(AXID.Settings.Permissions.screenRecordingReopen)
    }
}
