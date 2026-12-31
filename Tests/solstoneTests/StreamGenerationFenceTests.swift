// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import os
@preconcurrency import ScreenCaptureKit
import Testing
@testable import solstone

@Suite("ScreenshotCapturer StreamGenerationFence", .serialized)
@MainActor
struct ScreenshotCapturerStreamGenerationFenceTests {
    private let suppressedTrace = "restart suppressed - stream generation changed"
    private let proceedingTrace = "restart proceeding"

    @Test func systemAudioRestartSuppressedAfterStopDoesNotResurrect() async throws {
        let oldTap = FakeSystemAudioTap()
        let restartStartGate = OneShotContinuationGate()
        let restartingTap = FakeSystemAudioTap(startGates: [restartStartGate])
        let factory = FakeSystemAudioTapFactory([oldTap, restartingTap])
        let manager = SystemAudioCaptureManager(
            permissionProvider: .constant(cause: .authorized),
            tapFactory: factory.factory
        )
        try await manager.start()
        manager._restartParkHookForTesting = {}

        let restartTask = Task { @MainActor in
            await manager._restartStreamForTesting()
        }
        await restartingTap.startCount.waitUntilCount(1)

        await manager.stop()
        restartStartGate.release()
        await restartTask.value

        #expect(manager.isRunning == false)
        #expect(factory.createdTaps.count == 2)
        // Stop before start completes cannot establish final native quiescence.
        // The late successful start must be stopped again before retirement.
        #expect(restartingTap.stopCount.count == 2)
        #expect(manager._restartDecisionTraceForTesting.contains(suppressedTrace))
        #expect(manager._restartDecisionTraceForTesting.contains(proceedingTrace))
    }

    @Test func screenshotRestartSuppressedAfterStopDoesNotResurrect() async throws {
        let root = try makeTempDirectory("screenshot-generation-resurrection")
        defer { try? FileManager.default.removeItem(at: root) }

        let oldStream = FakeCaptureStream()
        let factory = FakeCaptureStreamFactory([oldStream, FakeCaptureStream()])
        let capturer = try makeScreenshotCapturer(root: root, factory: factory)
        try await capturer.start()

        let parkGate = OneShotContinuationGate()
        let parkCount = LockedCounter()
        capturer._restartParkHookForTesting = {
            parkCount.increment()
            await parkGate.wait()
        }

        let restartTask = Task { @MainActor in
            await capturer._restartStreamForTesting()
        }
        await parkCount.waitUntilCount(1)

        await capturer.stop()
        parkGate.release()
        await restartTask.value

        #expect(factory.createdStreams.count == 1)
        #expect(capturer._restartDecisionTraceForTesting.contains(suppressedTrace))
        #expect(!capturer._restartDecisionTraceForTesting.contains(proceedingTrace))
    }

    @Test func systemAudioStaleRestartDoesNotTouchHealthyNewStream() async throws {
        let oldTap = FakeSystemAudioTap()
        let newTap = FakeSystemAudioTap()
        let staleTap = FakeSystemAudioTap()
        let factory = FakeSystemAudioTapFactory([oldTap, newTap, staleTap])
        let manager = SystemAudioCaptureManager(
            permissionProvider: .constant(cause: .authorized),
            tapFactory: factory.factory
        )
        try await manager.start()

        let parkGate = OneShotContinuationGate()
        let parkCount = LockedCounter()
        manager._restartParkHookForTesting = {
            parkCount.increment()
            await parkGate.wait()
        }

        let restartTask = Task { @MainActor in
            await manager._restartStreamForTesting()
        }
        await parkCount.waitUntilCount(1)

        await manager.stop()
        try await manager.start()
        #expect(manager.isRunning)
        #expect(factory.createdTaps.count == 2)

        parkGate.release()
        await restartTask.value

        #expect(manager.isRunning)
        #expect(factory.createdTaps.count == 2)
        #expect(newTap.stopCount.count == 0)
        #expect(manager._restartDecisionTraceForTesting.contains(suppressedTrace))
    }

    @Test func screenshotStaleRestartDoesNotTouchHealthyNewStream() async throws {
        let root = try makeTempDirectory("screenshot-generation-race")
        defer { try? FileManager.default.removeItem(at: root) }

        let oldStream = FakeCaptureStream()
        let newStream = FakeCaptureStream()
        let staleStream = FakeCaptureStream()
        let factory = FakeCaptureStreamFactory([oldStream, newStream, staleStream])
        let capturer = try makeScreenshotCapturer(root: root, factory: factory)
        try await capturer.start()

        let parkGate = OneShotContinuationGate()
        let parkCount = LockedCounter()
        capturer._restartParkHookForTesting = {
            parkCount.increment()
            await parkGate.wait()
        }

        let restartTask = Task { @MainActor in
            await capturer._restartStreamForTesting()
        }
        await parkCount.waitUntilCount(1)

        await capturer.stop()
        try await capturer.start()
        #expect(factory.createdStreams.count == 2)

        parkGate.release()
        await restartTask.value

        #expect(factory.createdStreams.count == 2)
        #expect(newStream.stopCount.count == 0)
        #expect(capturer._restartDecisionTraceForTesting.contains(suppressedTrace))
    }

    @Test func stopBumpHappensBeforeFirstAwait() async throws {
        let restartStopGate = OneShotContinuationGate()
        let hookGate = OneShotContinuationGate()
        let hookCount = LockedCounter()
        let oldTap = FakeSystemAudioTap(stopGates: [restartStopGate])
        let factory = FakeSystemAudioTapFactory([oldTap, FakeSystemAudioTap()])
        let manager = SystemAudioCaptureManager(
            permissionProvider: .constant(cause: .authorized),
            tapFactory: factory.factory
        )
        try await manager.start()
        manager._restartParkHookForTesting = {
            hookCount.increment()
            await hookGate.wait()
        }

        let restartTask = Task { @MainActor in
            await manager._restartStreamForTesting()
        }
        await oldTap.stopCount.waitUntilCount(1)

        let generationBeforeStop = manager._streamGenerationForTesting
        await manager.stop()
        #expect(manager._streamGenerationForTesting == generationBeforeStop + 1)
        #expect(oldTap.stopCount.count == 1)

        restartStopGate.release()
        try await waitUntil(timeout: .seconds(2)) {
            let suppressed = await MainActor.run {
                manager._restartDecisionTraceForTesting.contains(suppressedTrace)
            }
            return suppressed || hookCount.count > 0
        }

        #expect(manager._restartDecisionTraceForTesting.contains(suppressedTrace))
        #expect(hookCount.count == 0)

        hookGate.release()
        await restartTask.value
    }

    @Test func systemAudioStopTimeoutDropsRefsAndAdmitsFollowup() async throws {
        let oldTap = FakeSystemAudioTap()
        let followupTap = FakeSystemAudioTap()
        let factory = FakeSystemAudioTapFactory([oldTap, followupTap])
        let manager = SystemAudioCaptureManager(
            permissionProvider: .constant(cause: .authorized),
            tapFactory: factory.factory
        )
        try await manager.start()
        let generationBeforeStop = manager._streamGenerationForTesting

        let parkGate = OneShotContinuationGate()
        let parkCount = LockedCounter()
        manager._stopParkHookForTesting = {
            parkCount.increment()
            await parkGate.wait()
        }

        let start = Date()
        await manager.stop()
        let elapsed = Date().timeIntervalSince(start)

        #expect(parkCount.count == 1)
        #expect(elapsed < 6.0)
        #expect(manager._streamGenerationForTesting == generationBeforeStop + 1)
        #expect(manager.isRunning == false)

        parkGate.release()
        await Task.yield()
        try await manager.start()

        #expect(manager.isRunning)
        #expect(factory.createdTaps.count == 2)
        #expect(followupTap.startCount.count == 1)
    }

    @Test func repeatedSegmentStartKeepsRecoveryGenerationAndLatestExclusions() async throws {
        let factory = FakeSystemAudioTapFactory([FakeSystemAudioTap(), FakeSystemAudioTap()])
        let manager = SystemAudioCaptureManager(
            permissionProvider: .constant(cause: .authorized),
            tapFactory: factory.factory
        )
        try await manager.start()
        let generation = manager._streamGenerationForTesting
        let gate = OneShotContinuationGate(), parked = LockedCounter()
        manager._restartParkHookForTesting = { parked.increment(); await gate.wait() }
        let recovery = Task { await manager._restartStreamForTesting() }
        await parked.waitUntilCount(1)
        let latest = SystemAudioExclusionPolicy(excludedBundleIDs: ["com.example.vault"], excludedAppNames: ["Vault"])
        try await manager.start(exclusions: latest)
        #expect(manager._streamGenerationForTesting == generation && factory.createdTaps.count == 1)
        gate.release(); await recovery.value
        #expect(manager.isRunning && factory.createdTaps.count == 2)
        #expect(factory.createdTaps.last?.startedExclusions.last == latest)
        await manager.stop()
    }

    @Test func systemAudioRestartUsesLiveExclusionsOnProceed() async throws {
        let restartStopGate = OneShotContinuationGate()
        let oldTap = FakeSystemAudioTap(stopGates: [restartStopGate])
        let restartedTap = FakeSystemAudioTap()
        let factory = FakeSystemAudioTapFactory([oldTap, restartedTap])
        let manager = SystemAudioCaptureManager(
            permissionProvider: .constant(cause: .authorized),
            tapFactory: factory.factory
        )
        let oldPolicy = SystemAudioExclusionPolicy(excludedBundleIDs: ["com.example.old"], excludedAppNames: ["Old"])
        let newPolicy = SystemAudioExclusionPolicy(excludedBundleIDs: ["com.example.new"], excludedAppNames: ["New"])
        try await manager.start(exclusions: oldPolicy)
        manager._restartParkHookForTesting = {}

        let restartTask = Task { @MainActor in
            await manager._restartStreamForTesting()
        }
        await oldTap.stopCount.waitUntilCount(1)

        try await manager.updateExclusions(newPolicy)
        restartStopGate.release()
        await restartTask.value

        #expect(factory.createdTaps.count == 2)
        #expect(factory.createdTaps[0].startedExclusions.first == oldPolicy)
        #expect(factory.createdTaps[1].startedExclusions.first == newPolicy)
        #expect(manager._restartDecisionTraceForTesting.contains(proceedingTrace))
        #expect(!manager._restartDecisionTraceForTesting.contains(suppressedTrace))
    }

    @Test func systemAudioErrorRestartSuppressedAfterStop() async throws {
        let oldTap = FakeSystemAudioTap()
        let factory = FakeSystemAudioTapFactory([oldTap, FakeSystemAudioTap()])
        let manager = SystemAudioCaptureManager(
            permissionProvider: .constant(cause: .authorized),
            tapFactory: factory.factory
        )
        try await manager.start()

        let parkGate = OneShotContinuationGate()
        let parkCount = LockedCounter()
        manager._restartParkHookForTesting = {
            parkCount.increment()
            await parkGate.wait()
        }

        let errorTask = Task { @MainActor in
            await manager._handleStreamErrorForTesting(NSError(domain: "StreamGenerationFence", code: 1))
        }
        await parkCount.waitUntilCount(1)

        await manager.stop()
        parkGate.release()
        await errorTask.value

        #expect(factory.createdTaps.count == 1)
        #expect(manager._restartDecisionTraceForTesting.contains(suppressedTrace))
    }

    @Test func screenshotErrorRestartSuppressedAfterStopRecordsLogTrace() async throws {
        let root = try makeTempDirectory("screenshot-generation-error")
        defer { try? FileManager.default.removeItem(at: root) }

        let oldStream = FakeCaptureStream()
        let factory = FakeCaptureStreamFactory([oldStream, FakeCaptureStream()])
        let capturer = try makeScreenshotCapturer(root: root, factory: factory)
        try await capturer.start()

        let parkGate = OneShotContinuationGate()
        let parkCount = LockedCounter()
        let healthFailureCount = LockedCounter()
        capturer.onHealthFailure = {
            healthFailureCount.increment()
        }
        capturer._restartParkHookForTesting = {
            parkCount.increment()
            await parkGate.wait()
        }

        await capturer._handleStreamErrorForTesting(NSError(domain: "StreamGenerationFence", code: 2))
        await parkCount.waitUntilCount(1)

        await capturer.stop()
        parkGate.release()
        try await waitUntil(timeout: .seconds(2)) {
            await MainActor.run {
                capturer._restartDecisionTraceForTesting.contains(suppressedTrace)
            }
        }

        #expect(factory.createdStreams.count == 1)
        #expect(capturer._restartDecisionTraceForTesting.contains(suppressedTrace))
        #expect(capturer._restartDecisionTraceForTesting.filter { $0 == suppressedTrace }.count == 1)
        #expect(healthFailureCount.count == 0)
    }

    @Test func screenshotRestartExhaustionFailsClosedAndEscalatesOnce() async throws {
        let root = try makeTempDirectory("screenshot-restart-exhaustion")
        defer { try? FileManager.default.removeItem(at: root) }

        let initialStream = FakeCaptureStream()
        let firstFailure = FakeCaptureStream(startError: FakeCaptureError.startFailed)
        let secondFailure = FakeCaptureStream(startError: FakeCaptureError.startFailed)
        let thirdFailure = FakeCaptureStream(startError: FakeCaptureError.startFailed)
        let factory = FakeCaptureStreamFactory([initialStream, firstFailure, secondFailure, thirdFailure])
        let capturer = try makeScreenshotCapturer(root: root, factory: factory)
        try await capturer.start()

        capturer._restartParkHookForTesting = {}
        let healthFailureCount = LockedCounter()
        capturer.onHealthFailure = {
            healthFailureCount.increment()
        }

        await capturer._restartStreamForTesting()

        #expect(healthFailureCount.count == 1)
        #expect(capturer._isRunningForTesting == false)
        #expect(capturer._hasStreamForTesting == false)
        #expect(capturer._isHealthCheckActiveForTesting == false)
        #expect(capturer._restartDecisionTraceForTesting.filter { $0 == proceedingTrace }.count == 3)
        #expect(factory.createdStreams.count == 4)
    }

    @Test func screenshotStreamUserStoppedDoesNotRestartAndCleansUp() async throws {
        let root = try makeTempDirectory("screenshot-user-stopped")
        defer { try? FileManager.default.removeItem(at: root) }

        let initialStream = FakeCaptureStream()
        let factory = FakeCaptureStreamFactory([initialStream, FakeCaptureStream()])
        let capturer = try makeScreenshotCapturer(root: root, factory: factory)
        try await capturer.start()

        let terminalStopCount = LockedCounter()
        capturer.onTerminalStop = {
            terminalStopCount.increment()
        }

        let error = NSError(
            domain: SCStreamErrorDomain,
            code: SCStreamError.Code.userStopped.rawValue,
            userInfo: [NSLocalizedDescriptionKey: "Stream stopped by user"]
        )

        await capturer._handleStreamErrorForTesting(error)

        #expect(factory.createdStreams.count == 1)
        #expect(!capturer._restartDecisionTraceForTesting.contains(proceedingTrace))
        #expect(capturer._isRunningForTesting == false)
        #expect(capturer._hasStreamForTesting == false)
        #expect(capturer._isHealthCheckActiveForTesting == false)
        #expect(terminalStopCount.count == 1)
    }

    @Test func systemAudioPermissionDeniedDoesNotRestartAndNotifiesRevocation() async throws {
        let initialTap = FakeSystemAudioTap()
        let factory = FakeSystemAudioTapFactory([initialTap, FakeSystemAudioTap()])
        let manager = SystemAudioCaptureManager(
            verbose: false,
            permissionProvider: .constant(cause: .authorized),
            tapFactory: factory.factory
        )
        try await manager.start()

        let revocationCount = LockedCounter()
        manager.onPermissionRevoked = {
            revocationCount.increment()
        }

        await manager._handleStreamErrorForTesting(CoreAudioTapError.permissionDenied)

        #expect(factory.createdTaps.count == 1)
        #expect(!manager._restartDecisionTraceForTesting.contains(proceedingTrace))
        #expect(manager.isRunning == false)
        #expect(revocationCount.count == 1)
    }

    private func makeScreenshotCapturer(
        root: URL,
        factory: FakeCaptureStreamFactory
    ) throws -> ScreenshotCapturer {
        try ScreenshotCapturer(
            displayID: 42,
            videoURL: root.appendingPathComponent("screen.mp4"),
            width: 16,
            height: 16,
            frameRate: 1,
            duration: nil,
            contentFilter: SCContentFilter(),
            verbose: false,
            streamFactory: factory.factory,
            siteRuleLock: OSAllocatedUnfairLock(initialState: false),
            appendsClosedLock: OSAllocatedUnfairLock(initialState: false)
        )
    }
}
