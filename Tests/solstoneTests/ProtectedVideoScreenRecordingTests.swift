// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Testing
@testable import solstone

/// When the protected video setting says that websites and added names can't pause yet.
@Suite("Protected video without screen recording")
@MainActor
struct ProtectedVideoScreenRecordingTests {
    private func app(
        screenOn: Bool = false,
        computerSoundOn: Bool = true,
        computerSoundAllowed: Bool = true,
        pauseOn: Bool = true,
        screenRecordingAllowed: Bool = false
    ) -> AppState {
        let app = AppState.forSnapshot(
            config: AppConfig(
                isScreenCaptureEnabled: screenOn,
                isMicrophoneCaptureEnabled: true,
                isSystemAudioCaptureEnabled: computerSoundOn,
                pauseForProtectedVideo: pauseOn
            ),
            screenPermissionProvider: ScreenRecordingPermissionProvider(
                hasPrompted: { false },
                preflight: { screenRecordingAllowed },
                checkScreenRecording: { screenRecordingAllowed },
                resetPromptedFlag: {}
            )
        )
        app.capture.systemAudioAuthorizationCause = computerSoundAllowed ? .authorized : .denied
        return app
    }

    @Test func saysSoWithComputerSoundOnScreenOffAndNoGrant() {
        #expect(app().protectedVideoNeedsScreenRecording)
    }

    /// A grant made in System Settings without the app ever asking still counts.
    @Test func quietOnceScreenRecordingIsAllowed() {
        #expect(!app(screenRecordingAllowed: true).protectedVideoNeedsScreenRecording)
    }

    @Test func quietWithScreenOn() {
        #expect(!app(screenOn: true).protectedVideoNeedsScreenRecording)
    }

    @Test func askingFromThisSettingLeavesAStopAndScreenAsTheyWere() {
        let app = app()
        app.capture.isExplicitlyStopped = true
        app.beginGuidedScreenRecordingPermission(clearingOwnerStop: false)
        #expect(app.capture.isExplicitlyStopped)
        #expect(!app.config.isScreenCaptureEnabled)
    }

    @Test func quietWhenNothingWouldPause() {
        #expect(!app(computerSoundOn: false).protectedVideoNeedsScreenRecording)
        #expect(!app(computerSoundAllowed: false).protectedVideoNeedsScreenRecording)
        #expect(!app(pauseOn: false).protectedVideoNeedsScreenRecording)
    }
}
