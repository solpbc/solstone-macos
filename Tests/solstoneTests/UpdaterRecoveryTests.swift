// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import Testing
@testable import solstone

@MainActor
final class RecoveryDrainer: TerminationDraining {
    var callback: (@Sendable (URL, SegmentReconciliation) async -> Void)?
    var beforeInstall: (() async -> Void)?
    var installs = 0
    var clears = 0

    func setOnSegmentComplete(_ callback: (@Sendable (URL, SegmentReconciliation) async -> Void)?) async {
        if callback != nil {
            installs += 1
            let hook = beforeInstall
            beforeInstall = nil
            await hook?()
        } else {
            clears += 1
        }
        self.callback = callback
    }

    var duringWait: (@MainActor () async -> Void)?

    func waitForCompletion() async {
        let hook = duringWait
        duringWait = nil
        await hook?()
    }
}

@MainActor
final class RecoveryCapture {
    let drainer = RecoveryDrainer()
    var poll: PermissionPollScheduler.Pass?
    var starts = 0

    func makeState(upload: UploadCoordinator? = nil, syncPaused: Bool = false) -> AppState {
        let state = AppState.forSnapshot(
            uploadCoordinator: upload,
            config: AppConfig(isScreenCaptureEnabled: false, syncPaused: syncPaused),
            permissionPollScheduler: PermissionPollScheduler { [weak self] pass in
                self?.poll = pass
                return { [weak self] in self?.poll = nil }
            },
            captureStartOperation: { [weak self] reason, sources, _ in
                #expect(reason == .autoStart)
                #expect(sources == .microphone)
                #expect(self?.drainer.callback != nil)
                self?.starts += 1
                return .committed
            }
        )
        state.terminationDrainer = drainer
        state.capture.microphoneAuthorizationReader = { .authorized }
        state.capture.activate()
        return state
    }
}

@MainActor
struct UpdaterRecoveryTests {
    @Test func failedUpdateCannotUndoAQuitDuringCallbackInstallation() async {
        let capture = RecoveryCapture()
        let state = capture.makeState()
        let coordinator = state.appQuitCoordinator!
        await coordinator.prepareForUpdaterInstall()
        capture.drainer.beforeInstall = { coordinator.requestAppOwnedQuit() }
        await state.recoverAfterFailedUpdaterInstall()
        #expect(capture.drainer.installs == 1)
        #expect(capture.drainer.callback == nil)
        #expect(state.isTerminating)
        #expect(coordinator.isPrepared)
        await capture.poll?()
        #expect(capture.starts == 0)
    }

    @Test func failedUpdatePreservesCaptureHolds() async {
        let capture = RecoveryCapture()
        let state = capture.makeState()
        state.capture.isExplicitlyStopped = true
        await state.appQuitCoordinator.prepareForUpdaterInstall()
        await state.recoverAfterFailedUpdaterInstall()
        await capture.poll?()
        #expect(capture.starts == 0)
        #expect(state.capture.isExplicitlyStopped)
        state.capture.clearOwnerStop()
        state.pauseManager.pause(for: .indefinite)
        await state.appQuitCoordinator.prepareForUpdaterInstall()
        await state.recoverAfterFailedUpdaterInstall()
        await capture.poll?()
        #expect(state.pauseManager.isPaused)
        #expect(capture.starts == 0)
        state.capture.microphoneAuthorizationReader = { .denied }
        state.pauseManager.resume()
        await capture.poll?()
        #expect(capture.starts == 0)
        #expect(capture.drainer.installs == 2)
    }
}
