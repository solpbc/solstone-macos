// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import SetupChrome
import SolstoneCore
import SwiftUI

struct SetupProofDecision: Equatable {
    let title: String
    let kind: SetupProofKind
    let reason: String?
    let hint: String?
    let showMeter: Bool
    let isMeterPaused: Bool
    let showPauseMenu: Bool
    let showResume: Bool
    let showCheckStatus: Bool
    let showOffButtons: Bool
}

enum SetupProofDecisionResolver {
    static func resolve(
        source: CaptureSources,
        liveState: PermissionSourceLiveState,
        controls: PermissionSourceLiveControls,
        timeRemaining: TimeInterval? = nil,
        activityGoesOn: (PermissionSourcePauseReason) -> Bool = { _ in false }
    ) -> SetupProofDecision {
        let isScreen = source.contains(.screen)
        switch liveState {
        case .on:
            return SetupProofDecision(
                title: isScreen ? UICopy.SETUP_SCREEN_STATUS_ON : UICopy.SETUP_MICROPHONE_STATUS_ON,
                kind: .on,
                reason: nil,
                hint: UICopy.SETTINGS_PERMISSIONS_LIVE_ON_HINT,
                showMeter: !isScreen,
                isMeterPaused: false,
                showPauseMenu: controls.pause,
                showResume: false,
                showCheckStatus: false,
                showOffButtons: false
            )
        case .paused(let cause):
            let reason: String
            switch cause {
            case .owner:
                reason = pausedHeaderText(timeRemaining: timeRemaining)
            case .protectedVideo:
                reason = UICopy.SETTINGS_OBSERVATION_PROTECTED_VIDEO
            }
            return SetupProofDecision(
                title: isScreen ? UICopy.SETUP_SCREEN_STATUS_PAUSED : UICopy.SETUP_MICROPHONE_STATUS_PAUSED,
                kind: .paused,
                reason: reason,
                hint: UICopy.pausedHint(activityGoesOn: activityGoesOn(cause)),
                showMeter: !isScreen,
                isMeterPaused: true,
                showPauseMenu: false,
                showResume: controls.resume,
                showCheckStatus: false,
                showOffButtons: false
            )
        case .notRunning:
            return SetupProofDecision(
                title: UICopy.SETTINGS_PERMISSIONS_LIVE_NOT_RUNNING,
                kind: .notRunning,
                reason: nil,
                hint: nil,
                showMeter: false,
                isMeterPaused: false,
                showPauseMenu: false,
                showResume: false,
                showCheckStatus: controls.checkStatus,
                showOffButtons: false
            )
        case .off:
            return SetupProofDecision(
                title: isScreen ? UICopy.SETUP_SCREEN_STATUS_OFF : UICopy.SETUP_MICROPHONE_STATUS_OFF,
                kind: .off,
                reason: nil,
                hint: nil,
                showMeter: false,
                isMeterPaused: false,
                showPauseMenu: false,
                showResume: false,
                showCheckStatus: false,
                showOffButtons: true
            )
        }
    }
}

struct SetupMicrophoneProofView: View {
    @Environment(\.colorScheme) private var colorScheme
    let appState: AppState
    let model: SetupModel
    var onCheckStatus: (() -> Void)? = nil

    var body: some View {
        let isRepair = appState.config.isMicrophoneCaptureEnabled && !appState.microphoneGranted
        if isRepair {
            MicrophonePermissionRepairView(
                cause: appState.microphoneAuthorizationCause,
                onRequestAccess: {
                    model.turnOnMicrophone()
                },
                onOpenSettings: {
                    appState.beginGuidedMicrophonePermission()
                }
            )
        } else {
            let liveState = appState.permissionSourceLiveState(for: .audio)
            let controls = appState.permissionSourceLiveControls(for: .audio)
            let decision = SetupProofDecisionResolver.resolve(
                source: .audio,
                liveState: liveState,
                controls: controls,
                timeRemaining: { _ = appState.pauseManager.refreshTick; return appState.pauseManager.remainingTime }(),
                activityGoesOn: appState.config.activityGoesOn(whilePausedFor:)
            )

            VStack(alignment: .leading, spacing: 12) {
                AXStateCompanion(
                    id: AXID.Settings.Permissions.microphoneLiveState,
                    value: liveState.axState.axToken
                )

                SetupProofLine(kind: decision.kind, title: decision.title) {
                    trailingControls(decision: decision)
                }

                if decision.showMeter {
                    SetupLevelMeter(
                        peak: { appState.microphoneInputPeak },
                        paused: decision.isMeterPaused
                    )
                }

                if let reason = decision.reason {
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(SetupChromeColor.faintInk(for: colorScheme))
                }

                if let hint = decision.hint {
                    Text(hint)
                        .font(.caption)
                        .foregroundStyle(SetupChromeColor.faintInk(for: colorScheme))
                }

                if appState.config.isMicrophoneCaptureEnabled,
                   appState.config.isSystemAudioCaptureEnabled,
                   !appState.systemAudioGranted {
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        Text(MacStrings.macos_uicopy_computersound())
                            .font(.subheadline.weight(.semibold))
                        Text(
                            {
                                switch appState.systemAudioAuthorizationCause {
                                case .notDetermined:
                                    return UICopy.SETTINGS_PERMISSIONS_SYSTEM_AUDIO_EXPLAINER
                                case .unknown:
                                    return UICopy.SETTINGS_SETUP_SHARED_COULD_NOT_CHECK
                                case .denied, .authorized:
                                    return UICopy.SETTINGS_PERMISSIONS_SYSTEM_AUDIO_DENIED
                                }
                            }()
                        )
                        .font(.caption)
                        .foregroundStyle(SetupChromeColor.softInk(for: colorScheme))
                        .fixedSize(horizontal: false, vertical: true)
                        Button(
                            appState.systemAudioAuthorizationCause == .notDetermined
                                ? UICopy.SETTINGS_PERMISSIONS_ENABLE_SYSTEM_AUDIO
                                : UICopy.SETTINGS_PERMISSIONS_OPEN_SYSTEM_SETTINGS
                        ) {
                            appState.beginGuidedSystemAudioPermission()
                        }
                        .buttonStyle(SetupSecondaryButtonStyle())
                    }
                }

                if !appState.config.isMicrophoneCaptureEnabled {
                    HStack(spacing: 8) {
                        Button(UICopy.SETUP_TURN_ON_AUDIO) {
                            model.turnOnMicrophone()
                        }
                        .buttonStyle(SetupPrimaryButtonStyle())
                        .accessibilityIdentifier(AXID.Settings.Setup.Microphone.turnOn)

                        Button(UICopy.SETUP_NOT_NOW) {
                            model.notNowMicrophone()
                        }
                        .buttonStyle(SetupTextButtonStyle())
                        .accessibilityIdentifier(AXID.Settings.Setup.Microphone.notNow)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func trailingControls(decision: SetupProofDecision) -> some View {
        if decision.showPauseMenu {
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
            .accessibilityIdentifier(AXID.Settings.Permissions.microphonePause)
        } else if decision.showResume {
            Button(MacStrings.macos_desktop_shared_setup_wizardpausefailure2()) {
                appState.pauseManager.resume()
            }
            .accessibilityIdentifier(AXID.Settings.Permissions.microphoneResume)
        } else if decision.showCheckStatus, let onCheckStatus {
            Button(UICopy.SETTINGS_PERMISSIONS_CHECK_STATUS) {
                onCheckStatus()
            }
            .accessibilityIdentifier(AXID.Settings.Permissions.microphoneCheckStatus)
        }
    }
}

struct SetupScreenProofView: View {
    @Environment(\.colorScheme) private var colorScheme
    let appState: AppState
    let model: SetupModel
    var onCheckStatus: (() -> Void)? = nil

    var body: some View {
        let isRepair = appState.config.isScreenCaptureEnabled && !appState.screenRecordingGranted
        let repairPhase = ScreenRecordingWaitPhase.resolve(
            screenRecordingGranted: appState.screenRecordingGranted,
            needsRestart: appState.capture.screenRecordingNeedsRestart,
            hasPrompted: appState.capture.screenRecordingHasPrompted(),
            activelyWaiting: PermissionCompanionCoordinator.shared.isActive(for: .screenRecording)
        )
        let shouldPollGrant = isRepair && appState.capture.screenRecordingHasPrompted()
        VStack(alignment: .leading, spacing: 14) {
            if isRepair {
                ScreenRecordingPermissionRepairView(
                    phase: repairPhase,
                    showResetHint: false,
                    onEnable: {
                        model.turnOnScreen()
                    },
                    onOpenSettings: {
                        appState.beginGuidedScreenRecordingPermission(
                            openSettingsImmediately: true,
                            onReopenScreen: {
                                model.prepareScreenRestart(requestRestart: {
                                    appState.appQuitCoordinator.requestSettingsRestart()
                                })
                            }
                        )
                    },
                    onRestart: {
                        model.prepareScreenRestart(requestRestart: {
                            appState.appQuitCoordinator.requestSettingsRestart()
                        })
                    }
                )
                .task(id: shouldPollGrant) {
                    guard shouldPollGrant else { return }
                    while !Task.isCancelled {
                        _ = await appState.pollScreenRecordingGrantProgress()
                        if appState.capture.screenRecordingNeedsRestart || appState.screenRecordingGranted {
                            return
                        }
                        try? await Task.sleep(for: .seconds(1.5))
                    }
                }
            } else {
                let liveState = appState.permissionSourceLiveState(for: .screen)
                let controls = appState.permissionSourceLiveControls(for: .screen)
                let decision = SetupProofDecisionResolver.resolve(
                    source: .screen,
                    liveState: liveState,
                    controls: controls,
                    timeRemaining: { _ = appState.pauseManager.refreshTick; return appState.pauseManager.remainingTime }(),
                    activityGoesOn: appState.config.activityGoesOn(whilePausedFor:)
                )

                AXStateCompanion(
                    id: AXID.Settings.Permissions.screenRecordingLiveState,
                    value: liveState.axState.axToken
                )

                SetupProofLine(kind: decision.kind, title: decision.title) {
                    trailingControls(decision: decision)
                }

                if let reason = decision.reason {
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(SetupChromeColor.faintInk(for: colorScheme))
                }

                if let hint = decision.hint {
                    Text(hint)
                        .font(.caption)
                        .foregroundStyle(SetupChromeColor.faintInk(for: colorScheme))
                }

                if !appState.config.isScreenCaptureEnabled {
                    HStack(spacing: 8) {
                        Button(UICopy.SETUP_TURN_ON_SCREEN) {
                            model.turnOnScreen()
                        }
                        .buttonStyle(SetupPrimaryButtonStyle())
                        .accessibilityIdentifier(AXID.Settings.Setup.Screen.turnOn)

                        Button(UICopy.SETUP_NOT_NOW) {
                            model.notNowScreen()
                        }
                        .buttonStyle(SetupTextButtonStyle())
                        .accessibilityIdentifier(AXID.Settings.Setup.Screen.notNow)
                    }
                }
            }

            // Screen frame: shown for every screen-step state, including off and repair
            let hasLiveFrame = appState.latestFrame != nil
            AXStateCompanion(
                id: AXID.Settings.Setup.Screen.frame,
                value: hasLiveFrame ? SetupScreenFrameAXState.live.rawValue : SetupScreenFrameAXState.off.rawValue
            )

            let frameImage: NSImage? = appState.latestFrame.map {
                NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height))
            }

            SetupScreenFrame(
                image: frameImage,
                placeholder: UICopy.SETUP_SCREEN_SHOWS_HERE,
                caption: UICopy.SETUP_SCREEN_FRAME_CAPTION,
                accessibilityIdentifier: AXID.Settings.Setup.Screen.frame,
                accessibilityValue: hasLiveFrame ? SetupScreenFrameAXState.live.rawValue : SetupScreenFrameAXState.off.rawValue
            )
        }
    }

    @ViewBuilder
    private func trailingControls(decision: SetupProofDecision) -> some View {
        if decision.showPauseMenu {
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
            .accessibilityIdentifier(AXID.Settings.Permissions.screenRecordingPause)
        } else if decision.showResume {
            Button(MacStrings.macos_desktop_shared_setup_wizardpausefailure2()) {
                appState.pauseManager.resume()
            }
            .accessibilityIdentifier(AXID.Settings.Permissions.screenRecordingResume)
        } else if decision.showCheckStatus, let onCheckStatus {
            Button(UICopy.SETTINGS_PERMISSIONS_CHECK_STATUS) {
                onCheckStatus()
            }
            .accessibilityIdentifier(AXID.Settings.Permissions.screenRecordingCheckStatus)
        }
    }
}
