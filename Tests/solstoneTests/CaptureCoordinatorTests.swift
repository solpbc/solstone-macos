// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import MacTestSupport
import Observation
import ScreenCaptureKit
import SolstoneCore
import Testing
@testable import solstone

@MainActor
@Suite("CaptureCoordinator")
struct CaptureCoordinatorTests {
    @Test func stateChangeProjectsSynchronously() throws {
        let (coordinator, root) = try makeCoordinator()
        defer { try? FileManager.default.removeItem(at: root) }
        var bannerMessages: [String?] = []
        coordinator.handleCaptureStateChange(.recording)

        #expect(coordinator.isRecording)
        #expect(!coordinator.isPaused)
        #expect(!coordinator.isUserPaused)
        #expect(coordinator.captureError == nil)
        #expect(bannerMessages.isEmpty)

        coordinator.handleCaptureStateChange(.paused(reasons: [.user]))
        #expect(coordinator.isRecording)
        #expect(coordinator.isPaused)
        #expect(coordinator.isUserPaused)

        coordinator.handleCaptureStateChange(.paused(reasons: [.lock]))
        #expect(coordinator.isRecording)
        #expect(coordinator.isPaused)
        #expect(!coordinator.isUserPaused)

        let (sinkCoordinator, sinkRoot) = try makeCoordinator(bannerSink: { bannerMessages.append($0) })
        defer { try? FileManager.default.removeItem(at: sinkRoot) }

        sinkCoordinator.handleCaptureStateChange(.recording)

        #expect(sinkCoordinator.isRecording)
        #expect(bannerMessages == [nil])
    }

    @Test func concurrentStartsEnterStartOperationOnce() async throws {
        let harness = StartOperationHarness(gateStarts: true)
        let (coordinator, root) = try makeCoordinator(startOperation: harness.operation)
        defer { try? FileManager.default.removeItem(at: root) }

        let first = Task { @MainActor in
            await coordinator.startRecording()
        }
        await harness.waitForStartCount(1)
        #expect(harness.startCount == 1)

        let second = Task { @MainActor in
            await coordinator.startRecording()
        }
        try await waitUntil(timeout: .seconds(5)) {
            await MainActor.run {
                harness.queuedIntentSnapshot == [IntentSnapshot(kind: .start(.user), stopAudio: false)]
            }
        }

        #expect(harness.startCount == 1)
        harness.releaseStart()
        await first.value
        await second.value
    }

    @Test func startLatchReleasesAfterSuccessAndThrow() async throws {
        let successHarness = StartOperationHarness()
        let (successCoordinator, successRoot) = try makeCoordinator(startOperation: successHarness.operation)
        defer { try? FileManager.default.removeItem(at: successRoot) }

        await successCoordinator.startRecording()
        successHarness.lifecycleCurrentState = .idle
        await successCoordinator.startRecording()

        #expect(successHarness.startCount == 2)

        var throwCount = 0
        var bannerMessages: [String?] = []
        let (throwCoordinator, throwRoot) = try makeCoordinator(
            bannerSink: { bannerMessages.append($0) },
            startOperation: { _, _, _ in
                throwCount += 1
                if throwCount == 1 {
                    return .threw(TransitionFailure(message: "failed", isPermissionError: false))
                }
                return .committed
            }
        )
        defer { try? FileManager.default.removeItem(at: throwRoot) }

        await throwCoordinator.startRecording()
        await throwCoordinator.startRecording()

        #expect(throwCount == 2)
        #expect(throwCoordinator.captureError == UICopy.ERROR_START_OBSERVING)
        #expect(bannerMessages == [UICopy.ERROR_START_OBSERVING])
    }

    @Test func startPermissionFailureMapsToDeniedWithoutBanner() async throws {
        var bannerMessages: [String?] = []
        let (coordinator, root) = try makeCoordinator(
            bannerSink: { bannerMessages.append($0) },
            startOperation: { _, _, _ in
                .threw(TransitionFailure(message: "permission denied", isPermissionError: true))
            }
        )
        defer { try? FileManager.default.removeItem(at: root) }

        await coordinator.startRecording()

        #expect(!coordinator.screenRecordingGranted)
        #expect(coordinator.captureError == nil)
        #expect(bannerMessages.isEmpty)
    }

    @Test func microphoneGrantedDerivesFromAuthorizationCause() throws {
        let source = try readWireUpSource("Sources/solstone/CaptureCoordinator.swift")
        #expect(!source.contains("public internal(set) var microphoneGranted = false"))

        let (coordinator, root) = try makeCoordinator()
        defer { try? FileManager.default.removeItem(at: root) }

        let cases: [(MicrophoneAuthorizationCause, Bool)] = [
            (.authorized, true),
            (.notDetermined, false),
            (.denied, false),
            (.restricted, false),
            (.unknown, false),
        ]

        for (cause, granted) in cases {
            coordinator.microphoneAuthorizationCause = cause
            #expect(coordinator.microphoneGranted == granted)
        }
    }

    @Test func refreshMicrophoneAuthorizationUsesReaderWithoutStartingOrPolling() throws {
        let (coordinator, root) = try makeCoordinator()
        defer { try? FileManager.default.removeItem(at: root) }
        coordinator.publishScreenRecordingPermission(.granted)
        coordinator.microphoneAuthorizationReader = { .authorized }
        let wasPolling = coordinator.isPermissionPollingActiveForTesting

        coordinator.refreshMicrophoneAuthorization()

        #expect(coordinator.microphoneGranted)
        #expect(!coordinator.isRecording)
        #expect(coordinator.isPermissionPollingActiveForTesting == wasPolling)
    }

    @Test func refreshMicrophoneAuthorizationWorksWhileRecordingWithoutPolling() throws {
        let (coordinator, root) = try makeCoordinator()
        defer { try? FileManager.default.removeItem(at: root) }
        coordinator.microphoneAuthorizationCause = .denied
        coordinator.handleCaptureStateChange(.recording)
        #expect(coordinator.isRecording)
        #expect(!coordinator.isPermissionPollingActiveForTesting)
        coordinator.microphoneAuthorizationReader = { .authorized }

        coordinator.refreshMicrophoneAuthorization()

        #expect(coordinator.microphoneAuthorizationCause == .authorized)
        #expect(coordinator.microphoneGranted)
        #expect(!coordinator.isPermissionPollingActiveForTesting)
    }

    @Test func permissionReturnWhileInErrorStartsThroughInjectedOperation() async throws {
        let harness = StartOperationHarness()
        let (coordinator, root) = try makeCoordinator(startOperation: harness.operation)
        defer { try? FileManager.default.removeItem(at: root) }

        harness.lifecycleCurrentState = .error("permission denied")
        coordinator.handleCaptureStateChange(.error("permission denied"))
        coordinator.publishScreenRecordingPermission(.granted)
        coordinator.microphoneAuthorizationCause = .authorized

        await coordinator.startRecording(reason: .autoStart)

        #expect(harness.startCount == 1)
        #expect(harness.resetForRestartCount == 1)
        #expect(harness.lifecycleCurrentState.isRecording)
        #expect(coordinator.screenRecordingGranted)
    }

    @Test func captureStateIngestionControlsPermissionPollingAndBanner() throws {
        var bannerMessages: [String?] = []
        let scheduler = PermissionPollTestScheduler()
        let (coordinator, root) = try makeCoordinator(
            bannerSink: { bannerMessages.append($0) },
            permissionPollScheduler: scheduler.scheduler
        )
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(!coordinator.isPermissionPollingActiveForTesting)

        coordinator.handleCaptureStateChange(.idle)
        #expect(coordinator.isPermissionPollingActiveForTesting)
        #expect(scheduler.armCount == 1)
        #expect(bannerMessages.isEmpty)

        coordinator.handleCaptureStateChange(.recording)
        #expect(!coordinator.isPermissionPollingActiveForTesting)
        #expect(scheduler.cancellationCount == 1)
        #expect(bannerMessages == [nil])

        coordinator.handleCaptureStateChange(.error("boom"))
        #expect(coordinator.isPermissionPollingActiveForTesting)
        #expect(scheduler.armCount == 2)
        #expect(bannerMessages == [nil, "boom"])
        #expect(coordinator.captureError == "boom")

        coordinator.handleCaptureStateChange(.recording)
        #expect(!coordinator.isPermissionPollingActiveForTesting)
        #expect(scheduler.cancellationCount == 2)
    }

    @Test func ordinaryStartDoesNotRunOrEndOwnerPause() async throws {
        for userPausedSession in [false, true] {
            let isolated = IsolatedUserDefaults()
            defer { isolated.clear() }
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            let pauseManager = makeOwnerPauseManager(defaults: isolated.defaults, now: now)
            pauseManager.pause(for: .indefinite)
            let startCount = LockedCounter()
            let (coordinator, root) = try makeCoordinator(
                pauseManager: pauseManager,
                startOperation: { _, _, _ in
                    startCount.increment()
                    return .committed
                }
            )
            defer { try? FileManager.default.removeItem(at: root) }

            if userPausedSession {
                let segment = FakeCaptureSegment(outputDirectory: root.appendingPathComponent("111116.incomplete", isDirectory: true))
                coordinator.captureManager.seedRecordingForTesting(currentSegment: segment)
                _ = await coordinator.captureManager.enqueueTransition(.pause(reason: .user, stopAudio: true))
                coordinator.handleCaptureStateChange(.paused(reasons: [.user]))
            }

            await coordinator.startRecording(reason: .user)

            #expect(startCount.count == 0)
            #expect(pauseManager.isPaused)
            #expect(PauseManager(defaults: isolated.defaults, now: { now }).isPaused)
        }
    }

    @Test func stopLeavesOwnerPauseHeld() async throws {
        let stopReasons: [StopReason] = [.quit, .update, .user, .userStopped]
        for indefinite in [true, false] {
            for reason in stopReasons {
                let isolated = IsolatedUserDefaults()
                defer { isolated.clear() }
                let now = Date(timeIntervalSince1970: 1_800_000_000)
                let pauseManager = makeOwnerPauseManager(defaults: isolated.defaults, now: now)
                pauseManager.pause(for: indefinite ? .indefinite : .minutes(15))
                let scheduler = PermissionPollTestScheduler()
                let startCount = LockedCounter()
                let (coordinator, root) = try makeCoordinator(
                    pauseManager: pauseManager,
                    startOperation: { _, _, _ in
                        startCount.increment()
                        return .committed
                    },
                    screenPermissionProvider: grantedScreenPermissionProvider(),
                    permissionPollScheduler: scheduler.scheduler
                )
                defer { try? FileManager.default.removeItem(at: root) }
                let expectedDeadline = pauseManager.pauseState.expirationDate
                let segment = FakeCaptureSegment(outputDirectory: root.appendingPathComponent("111116.incomplete", isDirectory: true))
                coordinator.captureManager.seedRecordingForTesting(currentSegment: segment)
                _ = await coordinator.captureManager.enqueueTransition(.pause(reason: .user, stopAudio: true))
                var resumeCallbackCount = 0
                pauseManager.onResume = { _ in resumeCallbackCount += 1 }
                coordinator.activate()
                coordinator.handleCaptureStateChange(.paused(reasons: [.user]))

                let outcome = await coordinator.stopRecording(reason: reason)

                guard case .committed = outcome else {
                    Issue.record("expected stop from user pause to commit for \(reason)")
                    continue
                }
                #expect(pauseManager.isPaused)
                #expect(pauseManager.pauseState.expirationDate == expectedDeadline)
                #expect(resumeCallbackCount == 0)
                let restored = PauseManager(defaults: isolated.defaults, now: { now })
                #expect(restored.isPaused)
                #expect(restored.pauseState.expirationDate == expectedDeadline)

                if reason == .update {
                    coordinator.microphoneAuthorizationReader = { .authorized }
                    await scheduler.fireOutstandingPasses()
                    #expect(startCount.count == 0)
                }
            }
        }
    }

    @Test func lockAndSleepPausesStaySessionOnly() async throws {
        for reasons: Set<PauseReason> in [[.lock], [.sleep]] {
            let isolated = IsolatedUserDefaults()
            defer { isolated.clear() }
            let pauseManager = PauseManager(defaults: isolated.defaults)
            let (coordinator, root) = try makeCoordinator(pauseManager: pauseManager)
            defer { try? FileManager.default.removeItem(at: root) }
            let segment = FakeCaptureSegment(outputDirectory: root.appendingPathComponent("111116.incomplete", isDirectory: true))
            coordinator.captureManager.seedRecordingForTesting(currentSegment: segment)
            for reason in reasons {
                _ = await coordinator.captureManager.enqueueTransition(.pause(reason: reason, stopAudio: reason == .lock))
            }

            _ = await coordinator.stopRecording(reason: .quit)

            #expect(!PauseManager(defaults: isolated.defaults).isPaused)
        }

        let isolated = IsolatedUserDefaults()
        defer { isolated.clear() }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let pauseManager = makeOwnerPauseManager(defaults: isolated.defaults, now: now)
        pauseManager.pause(for: .minutes(15))
        let deadline = pauseManager.pauseState.expirationDate
        let (coordinator, root) = try makeCoordinator(pauseManager: pauseManager)
        defer { try? FileManager.default.removeItem(at: root) }
        let segment = FakeCaptureSegment(outputDirectory: root.appendingPathComponent("111116.incomplete", isDirectory: true))
        coordinator.captureManager.seedRecordingForTesting(currentSegment: segment)
        _ = await coordinator.captureManager.enqueueTransition(.pause(reason: .user, stopAudio: true))
        _ = await coordinator.captureManager.enqueueTransition(.pause(reason: .lock, stopAudio: true))

        _ = await coordinator.stopRecording(reason: .quit)

        let restored = PauseManager(defaults: isolated.defaults, now: { now })
        #expect(restored.isPaused)
        #expect(restored.pauseState.expirationDate == deadline)
    }

    @Test func preservingPausePolicyKeepsTheTimedDeadline() async throws {
        let pauseManager = PauseManager()
        pauseManager.pause(for: .minutes(15))
        let deadline = pauseManager.pauseState.expirationDate
        let (coordinator, root) = try makeCoordinator(
            pauseManager: pauseManager,
            startOperation: { _, _, _ in .committed }
        )
        defer { try? FileManager.default.removeItem(at: root) }
        var resumeIntake = 0
        pauseManager.onResumeIntake = { resumeIntake += 1 }
        coordinator.handleCaptureStateChange(.paused(reasons: [.user]))
        let segment = FakeCaptureSegment(outputDirectory: root.appendingPathComponent("111116.incomplete", isDirectory: true))
        coordinator.captureManager.seedRecordingForTesting(currentSegment: segment)
        _ = await coordinator.captureManager.enqueueTransition(.pause(reason: .user, stopAudio: true))

        let outcome = await coordinator.stopRecording(reason: .user, preservingPausePolicy: true)
        guard case .committed = outcome else {
            Issue.record("expected preserved stop to commit")
            return
        }
        await coordinator.startRecording(preservingPausePolicy: true)
        pauseManager.reapply()

        #expect(pauseManager.pauseState.isPaused)
        #expect(pauseManager.pauseState.expirationDate == deadline)
        #expect(!pauseManager.pauseState.isIndefinite)
        #expect(resumeIntake == 0)
    }

    @Test func toggleRecordingWhileUserPausedResumesWithoutStarting() async throws {
        let pauseManager = PauseManager()
        pauseManager.pause(for: .indefinite)
        let startCount = LockedCounter()
        let (coordinator, root) = try makeCoordinator(
            pauseManager: pauseManager,
            startOperation: { _, _, _ in
                startCount.increment()
                return .committed
            }
        )
        defer { try? FileManager.default.removeItem(at: root) }
        let resumeCallbackCount = LockedCounter()
        pauseManager.onResume = { _ in
            resumeCallbackCount.increment()
        }
        coordinator.handleCaptureStateChange(.paused(reasons: [.user]))

        await coordinator.toggleRecording()

        try await withTimeout(seconds: 2) {
            await resumeCallbackCount.waitUntilCount(1)
        }
        #expect(startCount.count == 0)
        #expect(!pauseManager.pauseState.isPaused)
    }

    @Test func toggleRecordingWhileHeldIdleResumesWithoutStarting() async throws {
        let pauseManager = PauseManager()
        pauseManager.pause(for: .indefinite)
        let startCount = LockedCounter()
        let (coordinator, root) = try makeCoordinator(
            pauseManager: pauseManager,
            startOperation: { _, _, _ in
                startCount.increment()
                return .committed
            }
        )
        defer { try? FileManager.default.removeItem(at: root) }

        await coordinator.toggleRecording()

        #expect(!pauseManager.isPaused)
        #expect(startCount.count == 0)
    }

    @Test func heldPauseBlocksPermissionAutoStartButStillPublishesCheckCompletion() async throws {
        let scheduler = PermissionPollTestScheduler()
        let isolated = IsolatedUserDefaults()
        defer { isolated.clear() }
        let pauseManager = makeOwnerPauseManager(defaults: isolated.defaults, now: Date())
        pauseManager.pause(for: .indefinite)
        let heldStartCount = LockedCounter()
        let (held, heldRoot) = try makeCoordinator(
            pauseManager: pauseManager,
            startOperation: { _, _, _ in
                heldStartCount.increment()
                return .committed
            },
            screenPermissionProvider: grantedScreenPermissionProvider(),
            permissionPollScheduler: scheduler.scheduler
        )
        defer { try? FileManager.default.removeItem(at: heldRoot) }
        held.microphoneAuthorizationReader = { .authorized }

        await held.checkPermissionsAndAutoStart()

        #expect(heldStartCount.count == 0)
        #expect(held.initialPermissionCheckComplete)
        let coordinatorSource = try readWireUpSource("Sources/solstone/CaptureCoordinator.swift")
        #expect(wireUpContains(
            coordinatorSource,
            "!isRecording && !isUserPaused && !pauseManager.isPaused && !captureManager.isRecoveryScheduled"
        ))

        let unpausedStartCount = LockedCounter()
        let (unpaused, unpausedRoot) = try makeCoordinator(
            startOperation: { _, _, _ in
                unpausedStartCount.increment()
                return .committed
            },
            screenPermissionProvider: grantedScreenPermissionProvider()
        )
        defer { try? FileManager.default.removeItem(at: unpausedRoot) }
        unpaused.microphoneAuthorizationReader = { .authorized }
        await unpaused.checkPermissionsAndAutoStart()
        #expect(unpausedStartCount.count == 1)
    }

    @Test func resumingHeldIdleStartsImmediatelyUnlessAnotherStartLatchIsSet() async throws {
        for latch in ["none", "explicit-stop", "user-stop", "recovery"] {
            let scheduler = PermissionPollTestScheduler()
            let recoveryScheduler = FakeRecoveryScheduler()
            let pauseManager = PauseManager()
            let startCount = LockedCounter()
            let (coordinator, root) = try makeCoordinator(
                pauseManager: pauseManager,
                startOperation: { _, _, _ in
                    startCount.increment()
                    return .committed
                },
                screenPermissionProvider: grantedScreenPermissionProvider(),
                permissionPollScheduler: scheduler.scheduler,
                recoveryScheduler: recoveryScheduler
            )
            defer { try? FileManager.default.removeItem(at: root) }
            coordinator.microphoneAuthorizationReader = { .authorized }

            switch latch {
            case "explicit-stop":
                _ = await coordinator.stopRecording(reason: .user)
            case "user-stop":
                _ = await coordinator.stopRecording(reason: .userStopped)
            case "recovery":
                coordinator.captureManager.lifecycleTransitionToError(
                    message: "transient",
                    error: CaptureManager.CaptureError.noDisplaysAvailable,
                    trigger: "test"
                )
            default:
                break
            }
            pauseManager.pause(for: .indefinite)
            coordinator.activate()
            pauseManager.resume()

            if latch == "none" {
                try await waitUntil(timeout: .seconds(2)) { await MainActor.run { startCount.count == 1 } }
                #expect(startCount.count == 1)
            } else {
                try await waitUntil(timeout: .seconds(2)) {
                    await MainActor.run { coordinator.initialPermissionCheckComplete }
                }
                #expect(startCount.count == 0)
            }
            #expect(!pauseManager.isPaused)
            #expect(scheduler.outstandingArmCount > 0)
        }
    }

    @Test func sourceChangesWhileHeldIdleDoNotStopOrStart() async throws {
        for initiallyAdmitted in [true, false] {
            let scheduler = PermissionPollTestScheduler()
            let config = AppConfig(
                isScreenCaptureEnabled: initiallyAdmitted,
                isMicrophoneCaptureEnabled: initiallyAdmitted,
                isBrowserIntakeEnabled: false
            )
            let startCount = LockedCounter()
            let state = AppState.forSnapshot(
                config: config,
                screenPermissionProvider: ScreenRecordingPermissionProvider(
                    hasPrompted: { true },
                    preflight: { true },
                    checkScreenRecording: { true },
                    resetPromptedFlag: {}
                ),
                permissionPollScheduler: scheduler.scheduler,
                captureStartOperation: { _, _, _ in
                    startCount.increment()
                    return .committed
                },
            )
            state.configSaver = { _ in }
            state.capture.publishScreenRecordingPermission(.granted)
            state.microphoneAuthorizationCause = .authorized
            state.pauseManager.pause(for: .indefinite)
            state.capture.activate()

            await state.applySelectedSourcesToRunningSession()

            #expect(startCount.count == 0)
            #expect(!state.capture.isExplicitlyStopped)
            #expect(state.captureManager.queuedIntentSnapshotForTesting.isEmpty)
            #expect(state.captureManager.inFlightIntentForTesting == nil)

            var resumedConfig = state.config
            resumedConfig.isScreenCaptureEnabled = true
            resumedConfig.isMicrophoneCaptureEnabled = true
            state.updateConfig(resumedConfig)
            state.capture.microphoneAuthorizationReader = { .authorized }
            state.pauseManager.resume()
            try await waitUntil(timeout: .seconds(2)) { await MainActor.run { startCount.count == 1 } }
            #expect(startCount.count == 1)
        }
    }

    @Test func autoStartPollDefersToScheduledRecoveryAndFiresWhenUnscheduled() async throws {
        let deferredStartCount = LockedCounter()
        let (deferredCoordinator, deferredRoot) = try makeCoordinator(
            startOperation: { _, _, _ in
                deferredStartCount.increment()
                return .committed
            },
            screenPermissionProvider: grantedScreenPermissionProvider()
        )
        defer { try? FileManager.default.removeItem(at: deferredRoot) }
        deferredCoordinator.captureManager.lifecycleTransitionToError(
            message: "transient",
            error: CaptureManager.CaptureError.noDisplaysAvailable,
            trigger: "test"
        )

        #expect(deferredCoordinator.captureManager.isRecoveryScheduled)
        deferredCoordinator.microphoneAuthorizationReader = { .authorized }

        await deferredCoordinator.checkPermissionsAndAutoStart()

        #expect(deferredStartCount.count == 0)
        #expect(deferredCoordinator.initialPermissionCheckComplete)

        let firedStartCount = LockedCounter()
        let (firedCoordinator, firedRoot) = try makeCoordinator(
            startOperation: { _, _, _ in
                firedStartCount.increment()
                return .committed
            },
            screenPermissionProvider: grantedScreenPermissionProvider()
        )
        defer { try? FileManager.default.removeItem(at: firedRoot) }

        #expect(!firedCoordinator.captureManager.isRecoveryScheduled)
        firedCoordinator.microphoneAuthorizationReader = { .authorized }

        await firedCoordinator.checkPermissionsAndAutoStart()

        #expect(firedStartCount.count == 1)
        #expect(firedCoordinator.initialPermissionCheckComplete)
    }

    @Test func livePermissionPollSchedulerContract() async throws {
        let spy = LivePermissionPollTimerSpy()
        let deliveries = LockedCounter()
        let passStarts = LockedCounter()
        let scheduler = PermissionPollScheduler.live(
            scheduleTimer: { interval, repeats, delivery in
                spy.allocationCount += 1
                spy.interval = interval
                spy.repeats = repeats
                let timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: repeats) { _ in
                    deliveries.increment()
                    delivery()
                }
                spy.delivery = delivery
                spy.timer = timer
                return timer
            }
        )

        let cancel = scheduler.armPolling {
            passStarts.increment()
        }
        let timer = try #require(spy.timer)
        defer { timer.invalidate() }
        timer.fireDate = .distantFuture

        #expect(spy.allocationCount == 1)
        #expect(spy.interval == 5.0)
        #expect(spy.repeats == true)
        #expect(timer.tolerance == 2.0)
        #expect(timer.isValid)
        #expect(deliveries.count == 0)

        try await withTimeout(seconds: 10) {
            await passStarts.waitUntilCount(1)
        }
        await Task.yield()
        #expect(passStarts.count == 1)

        timer.fire()
        timer.fireDate = .distantFuture

        #expect(deliveries.count == 1)
        try await withTimeout(seconds: 10) {
            await passStarts.waitUntilCount(2)
        }
        await Task.yield()
        #expect(passStarts.count == 2)

        let delivery = try #require(spy.delivery)
        delivery()

        #expect(deliveries.count == 1)
        try await withTimeout(seconds: 10) {
            await passStarts.waitUntilCount(3)
        }
        await Task.yield()
        #expect(passStarts.count == 3)

        cancel()

        #expect(!timer.isValid)

        timer.fire()

        #expect(deliveries.count == 1)
        await Task.yield()
        #expect(passStarts.count == 3)

        cancel()

        #expect(!timer.isValid)
        #expect(deliveries.count == 1)
        await Task.yield()
        #expect(passStarts.count == 3)
    }

    @Test func startRecordingLogsCaptureNotRunningWhenNoSourcesEnabled() async throws {
        let log = RecordingClassifiedLogSink()
        let (coordinator, root) = try makeCoordinator(
            configProvider: { (sources: CaptureSources(), disabled: Set<String>(), enabled: Set<String>()) },
            classifiedLog: log
        )
        defer { try? FileManager.default.removeItem(at: root) }

        await coordinator.startRecording()

        let emission = try #require(log.emissions.first)
        #expect(emission.level == .notice)
        #expect(emission.classification == "capture-not-running")
        #expect(emission.publicFields["reason"] == "no-sources")
    }

    @Test func startRecordingLogsCaptureNotRunningWhenSourcesNotPermitted() async throws {
        let log = RecordingClassifiedLogSink()
        let (coordinator, root) = try makeCoordinator(classifiedLog: log)
        defer { try? FileManager.default.removeItem(at: root) }
        coordinator.publishScreenRecordingPermission(.notGranted)
        coordinator.microphoneAuthorizationCause = .denied

        await coordinator.startRecording()

        let emission = try #require(log.emissions.first)
        #expect(emission.level == .notice)
        #expect(emission.classification == "capture-not-running")
        #expect(emission.publicFields["reason"] == "not-permitted")
    }

    @Test func startRecordingLogsPermissionRefused() async throws {
        let log = RecordingClassifiedLogSink()
        let (coordinator, root) = try makeCoordinator(
            startOperation: { _, _, _ in
                .threw(TransitionFailure(message: "permission", isPermissionError: true))
            },
            classifiedLog: log
        )
        defer { try? FileManager.default.removeItem(at: root) }

        await coordinator.startRecording()

        let emission = try #require(log.emissions.first)
        #expect(emission.level == .notice)
        #expect(emission.classification == "permission-refused")
    }

    @Test func startRecordingLogsStartFailedWithoutFailureMessage() async throws {
        let log = RecordingClassifiedLogSink()
        let marker = "AC11-START-FAILED-SECRET"
        let (coordinator, root) = try makeCoordinator(
            startOperation: { _, _, _ in
                .threw(TransitionFailure(message: marker, isPermissionError: false))
            },
            classifiedLog: log
        )
        defer { try? FileManager.default.removeItem(at: root) }

        await coordinator.startRecording()

        let emission = try #require(log.emissions.first)
        #expect(emission.level == .error)
        #expect(emission.classification == "capture-not-running")
        #expect(emission.publicFields["reason"] == "start-failed")
        let concatenated = emission.classification + emission.publicFields.values.joined()
        #expect(!concatenated.contains(marker))
    }

    @Test func userStoppedStreamSuppressesAutoStartUntilExplicitUserStart() async throws {
        let scheduler = PermissionPollTestScheduler()
        let startCounter = LockedCounter()
        let (coordinator, root) = try makeCoordinator(
            startOperation: { _, _, _ in
                startCounter.increment()
                return .committed
            },
            screenPermissionProvider: grantedScreenPermissionProvider(),
            permissionPollScheduler: scheduler.scheduler
        )
        defer { try? FileManager.default.removeItem(at: root) }

        coordinator.activate()
        await scheduler.fireOutstandingPasses()
        #expect(startCounter.count == 1)

        coordinator.handleCaptureStateChange(.recording)

        await coordinator.stopRecording(reason: .userStopped)
        #expect(coordinator.isUserStopped)

        coordinator.handleCaptureStateChange(.idle)

        await scheduler.fireOutstandingPasses()
        #expect(startCounter.count == 1)

        coordinator.clearExplicitStop()
        #expect(coordinator.isUserStopped)
        await scheduler.fireOutstandingPasses()
        #expect(startCounter.count == 1)

        await coordinator.startRecording(reason: .user)
        #expect(!coordinator.isUserStopped)
        #expect(startCounter.count == 2)
    }

    @Test func userStoppedStopPathDoesNotEmitPermissionRefused() async throws {
        let log = RecordingClassifiedLogSink()
        let (coordinator, root) = try makeCoordinator(
            classifiedLog: log
        )
        defer { try? FileManager.default.removeItem(at: root) }

        coordinator.handleCaptureStateChange(.recording)
        await coordinator.stopRecording(reason: .userStopped)
        coordinator.handleCaptureStateChange(.idle)

        let permissionRefused = log.emissions.filter { $0.classification == "permission-refused" }
        #expect(permissionRefused.isEmpty)
    }

    @Test func userStoppedProjectsStoppedUIStateNotPermissions() async throws {
        let (coordinator, root) = try makeCoordinator(
            screenPermissionProvider: grantedScreenPermissionProvider()
        )
        defer { try? FileManager.default.removeItem(at: root) }

        coordinator.initialPermissionCheckComplete = true
        coordinator.handleCaptureStateChange(.recording)
        await coordinator.stopRecording(reason: .userStopped)
        coordinator.handleCaptureStateChange(.idle)

        #expect(!coordinator.isRecording)
        #expect(coordinator.screenRecordingGranted)
        #expect(coordinator.captureError == nil)

        let status = classifyObservationRowState(
            permissionsNeedAttention: false,
            errorMessage: coordinator.captureError,
            initialPermissionCheckComplete: coordinator.initialPermissionCheckComplete,
            isRecording: coordinator.isRecording,
            isPaused: coordinator.isPaused,
            serviceMode: nil,
            syncPaused: false,
            isPairedIngestReady: false,
            uploadStatus: .notSynced
        )
        #expect(status == .stopped)
    }

    @Test func setAsideSinkReceivesTheStageWithoutTheBanner() throws {
        var stages: [String] = []
        var banners: [String?] = []
        let (coordinator, root) = try makeCoordinator(
            bannerSink: { banners.append($0) },
            setAsideSink: { stages.append($0) }
        )
        defer { try? FileManager.default.removeItem(at: root) }
        coordinator.activate()
        coordinator.captureManager.onSegmentSetAside?("metadata_seal")
        #expect(stages == ["metadata_seal"])
        #expect(banners.isEmpty)
    }

    @Test func remixFailureAndSealNoteTheSameSetAsideRecord() throws {
        let record = LockedValue<SegmentSetAsideRecord>()
        record.set(.empty)
        let note: @MainActor (String) -> Void = { stage in
            var value = record.current ?? .empty
            value.note(stage, at: Date())
            record.set(value)
        }
        applySegmentReconciliation(
            .failed(SegmentSetAsideStage.duration.rawValue),
            setLiveError: { _ in },
            recordSetAside: note,
            triggerSync: {},
            incrementReconciled: { _ in }
        )
        let (coordinator, root) = try makeCoordinator(setAsideSink: note)
        defer { try? FileManager.default.removeItem(at: root) }
        coordinator.activate()
        coordinator.captureManager.onSegmentSetAside?(SegmentSetAsideStage.metadataSeal.rawValue)
        let noted = try #require(record.current)
        #expect(noted.count == 2)
        #expect(noted.stageToken == SegmentSetAsideStage.metadataSeal.rawValue)
    }

    @Test func autoRecoverySuppressesOwnerErrorScopesNoDisplaysToScreenAndSanitizesRawNSError() async throws {
        // 1. Screen-only [.screen] session throwing noDisplaysAvailable across every
        // recovery attempt stays suppressed while auto-recovering and surfaces ONLY on .screen once exhausted.
        let scheduler1 = FakeRecoveryScheduler()
        let suite1 = "CaptureCoordinatorWave3.1.\(UUID().uuidString)"
        let defaults1 = try #require(UserDefaults(suiteName: suite1))
        defer { defaults1.removePersistentDomain(forName: suite1) }
        let (coordinator1, root1) = try makeCoordinator(
            recoveryScheduler: scheduler1,
            permissionDefaults: defaults1,
            shareableContentProvider: { throw CaptureManager.CaptureError.noDisplaysAvailable }
        )
        defer { try? FileManager.default.removeItem(at: root1) }
        coordinator1.captureManager.setSessionSourcesForTesting([.screen])
        coordinator1.activate()

        await coordinator1.captureManager.enterNoDisplayRecovery()
        #expect(coordinator1.captureManager.state.isError)
        #expect(coordinator1.captureManager.isAutoRecovering)
        #expect(coordinator1.ownerCaptureError == nil)

        // First recovery attempt via noteDisplayChange() hits lifecycleTransitionToError(trigger: "recovery_failed").
        await coordinator1.captureManager.lifecycleManager.noteDisplayChange()
        #expect(coordinator1.captureManager.isAutoRecovering)
        #expect(coordinator1.ownerCaptureError == nil)
        #expect(coordinator1.captureManager.lastErrorSources == .screen)

        // Exhaust remaining automatic recovery attempts; ownerCaptureError must surface on .screen ONLY.
        var guardTicks = 0
        while coordinator1.captureManager.isAutoRecovering && guardTicks < 30 {
            await scheduler1.fireNext()
            guardTicks += 1
        }
        #expect(!coordinator1.captureManager.isAutoRecovering)
        let surfaced = try #require(coordinator1.ownerCaptureError)
        #expect(surfaced.sources == .screen)
        #expect(surfaced.message == MacStrings.macos_capture_alldisplays())

        // 1b. Multi-source [.screen, .systemAudio] session where display lookup throws noDisplaysAvailable
        // and the fallback system-audio tap also fails to start must still scope ownerCaptureError to .screen ONLY
        // (falsifying removal of the `.noDisplaysAvailable -> .screen` scoping clause).
        let scheduler1b = FakeRecoveryScheduler()
        let suite1b = "CaptureCoordinatorWave3.1b.\(UUID().uuidString)"
        let defaults1b = try #require(UserDefaults(suiteName: suite1b))
        defer { defaults1b.removePersistentDomain(forName: suite1b) }
        let (coordinator1b, root1b) = try makeCoordinator(
            recoveryScheduler: scheduler1b,
            permissionDefaults: defaults1b,
            shareableContentProvider: { throw CaptureManager.CaptureError.noDisplaysAvailable },
            systemAudioTapFactory: { _, _ in
                FakeSystemAudioTap(startError: CoreAudioTapError.createTapFailed(-1))
            }
        )
        defer { try? FileManager.default.removeItem(at: root1b) }
        coordinator1b.captureManager.setSessionSourcesForTesting([.screen, .systemAudio])
        coordinator1b.activate()

        await coordinator1b.captureManager.enterNoDisplayRecovery()
        await coordinator1b.captureManager.lifecycleManager.noteDisplayChange()
        #expect(coordinator1b.captureManager.lastErrorSources == .screen)

        var guardTicks1b = 0
        while coordinator1b.captureManager.isAutoRecovering && guardTicks1b < 30 {
            await scheduler1b.fireNext()
            guardTicks1b += 1
        }
        #expect(!coordinator1b.captureManager.isAutoRecovering)
        let surfaced1b = try #require(coordinator1b.ownerCaptureError)
        #expect(surfaced1b.sources == .screen)
        #expect(surfaced1b.message == MacStrings.macos_capture_alldisplays())

        // 2. Fresh coordinator negative twin: raw NSError prose stays suppressed while recovering
        // and sanitizes to SETTINGS_OBSERVATION_RECOVERY_FALLBACK once automatic recovery exhausts.
        let rawError = NSError(
            domain: "SCKit",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "SCContentFilter_INTERNAL_SENTINEL"]
        )
        let scheduler2 = FakeRecoveryScheduler()
        let suite2 = "CaptureCoordinatorWave3.2.\(UUID().uuidString)"
        let defaults2 = try #require(UserDefaults(suiteName: suite2))
        defer { defaults2.removePersistentDomain(forName: suite2) }
        let (coordinator2, root2) = try makeCoordinator(
            recoveryScheduler: scheduler2,
            permissionDefaults: defaults2,
            shareableContentProvider: { throw rawError }
        )
        defer { try? FileManager.default.removeItem(at: root2) }
        coordinator2.captureManager.setSessionSourcesForTesting([.screen])
        coordinator2.activate()

        coordinator2.captureManager.lifecycleTransitionToError(
            message: "SCContentFilter_INTERNAL_SENTINEL",
            error: rawError,
            trigger: "rotation_failed"
        )
        #expect(coordinator2.captureManager.isAutoRecovering)
        #expect(coordinator2.ownerCaptureError == nil)
        var rawTicks = 0
        while coordinator2.captureManager.isAutoRecovering && rawTicks < 30 {
            await scheduler2.fireNext()
            rawTicks += 1
        }
        #expect(!coordinator2.captureManager.isAutoRecovering)
        let sanitized = try #require(coordinator2.ownerCaptureError)
        #expect(!sanitized.message.contains("SCContentFilter_INTERNAL_SENTINEL"))
        #expect(sanitized.message == UICopy.SETTINGS_OBSERVATION_RECOVERY_FALLBACK)
    }

    @Test func everGrantedStartsFalseAndSeedsFromSourceTotalsForUpgradingInstalls() throws {
        let suiteName = "CaptureEverGranted.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let root = try makeTempDirectory("ever-granted")
        defer { try? FileManager.default.removeItem(at: root) }

        let captureManager = CaptureManager(
            storageManager: StorageManager(baseDirectory: root),
            systemAudioPermissionProvider: .constant(cause: .denied),
            systemAudioTapFactory: FakeSystemAudioTapFactory().factory
        )
        let coordinator = CaptureCoordinator(
            captureManager: captureManager,
            pauseManager: PauseManager(),
            audioDeviceMonitor: AudioDeviceMonitor(startListening: false),
            isTerminating: { false },
            configProvider: { (.all, [], []) },
            bannerSink: { _ in },
            systemAudioPermissionProvider: .constant(cause: .denied),
            permissionPollScheduler: PermissionPollTestScheduler().scheduler,
            permissionDefaults: defaults
        )
        #expect(!coordinator.microphoneEverGranted)
        #expect(!coordinator.screenRecordingEverGranted)

        let totals = SourceTotals(directory: root, clock: SourceTotals.Clock(now: Date(), timeZone: .current))
        // Audio totals include system audio from screen capture, so they must not seed microphoneEverGranted.
        _ = totals.applyCapture(segmentID: "seg-1", audioMilliseconds: 5000, screenMilliseconds: 0)
        coordinator.seedEverGrantedIfNeeded(from: totals.view())
        #expect(!coordinator.microphoneEverGranted)
        #expect(!coordinator.screenRecordingEverGranted)

        let afterAudioOnly = CaptureCoordinator(
            captureManager: captureManager,
            pauseManager: PauseManager(),
            audioDeviceMonitor: AudioDeviceMonitor(startListening: false),
            isTerminating: { false },
            configProvider: { (.all, [], []) },
            bannerSink: { _ in },
            systemAudioPermissionProvider: .constant(cause: .denied),
            permissionPollScheduler: PermissionPollTestScheduler().scheduler,
            permissionDefaults: defaults
        )
        #expect(!afterAudioOnly.microphoneEverGranted)
        #expect(!afterAudioOnly.screenRecordingEverGranted)

        _ = totals.applyCapture(segmentID: "seg-2", audioMilliseconds: 0, screenMilliseconds: 5000)
        afterAudioOnly.seedEverGrantedIfNeeded(from: totals.view())
        #expect(!afterAudioOnly.microphoneEverGranted)
        #expect(afterAudioOnly.screenRecordingEverGranted)

        // Screen ever-granted persists across relaunch in the isolated suite.
        let relaunched = CaptureCoordinator(
            captureManager: captureManager,
            pauseManager: PauseManager(),
            audioDeviceMonitor: AudioDeviceMonitor(startListening: false),
            isTerminating: { false },
            configProvider: { (.all, [], []) },
            bannerSink: { _ in },
            systemAudioPermissionProvider: .constant(cause: .denied),
            permissionPollScheduler: PermissionPollTestScheduler().scheduler,
            permissionDefaults: defaults
        )
        #expect(!relaunched.microphoneEverGranted)
        #expect(relaunched.screenRecordingEverGranted)
    }

    private func makeCoordinator(
        pauseManager: PauseManager = PauseManager(),
        isTerminating: @escaping CaptureCoordinator.IsTerminatingProvider = { false },
        configProvider: @escaping CaptureCoordinator.CaptureConfigProvider = {
            (sources: .all, disabled: Set<String>(), enabled: Set<String>())
        },
        bannerSink: @escaping CaptureCoordinator.BannerSink = { _ in },
        setAsideSink: @escaping @MainActor (String) -> Void = { _ in },
        startOperation: CaptureCoordinator.StartOperation? = nil,
        screenPermissionProvider: ScreenRecordingPermissionProvider = .live,
        permissionPollScheduler: PermissionPollScheduler? = nil,
        recoveryScheduler: FakeRecoveryScheduler? = nil,
        permissionDefaults: UserDefaults? = nil,
        shareableContentProvider: (@MainActor () async throws -> SCShareableContent)? = nil,
        systemAudioTapFactory: SystemAudioCaptureManager.TapFactory? = nil,
        classifiedLog: any ClassifiedLogSinking = LoggerClassifiedLogSink.general
    ) throws -> (CaptureCoordinator, URL) {
        let root = try makeTempDirectory("capture-coordinator")
        let storageManager = StorageManager(baseDirectory: root)
        let captureManager: CaptureManager
        let effectiveTapFactory = systemAudioTapFactory ?? FakeSystemAudioTapFactory().factory
        if let recoveryScheduler {
            captureManager = CaptureManager(
                storageManager: storageManager,
                shareableContentProvider: shareableContentProvider ?? { try await SCShareableContent.current },
                systemAudioPermissionProvider: .constant(cause: .authorized),
                systemAudioTapFactory: effectiveTapFactory,
                recoveryScheduler: { delay, fire in
                    recoveryScheduler.schedule(delay: delay, fire: fire)
                }
            )
        } else {
            captureManager = CaptureManager(
                storageManager: storageManager,
                systemAudioPermissionProvider: .constant(cause: .authorized),
                systemAudioTapFactory: effectiveTapFactory
            )
        }
        let coordinator = CaptureCoordinator(
            captureManager: captureManager,
            pauseManager: pauseManager,
            audioDeviceMonitor: AudioDeviceMonitor(startListening: false),
            isTerminating: isTerminating,
            configProvider: configProvider,
            bannerSink: bannerSink,
            setAsideSink: setAsideSink,
            startOperation: startOperation,
            screenPermissionProvider: screenPermissionProvider,
            systemAudioPermissionProvider: .constant(cause: .authorized),
            permissionPollScheduler: permissionPollScheduler ?? PermissionPollTestScheduler().scheduler,
            classifiedLog: classifiedLog,
            permissionDefaults: permissionDefaults ?? UserDefaults(suiteName: "CaptureCoordinatorTests.\(UUID().uuidString)")!
        )
        coordinator.microphoneAuthorizationCause = .authorized
        coordinator.publishScreenRecordingPermission(.granted)
        return (coordinator, root)
    }

    private func makeOwnerPauseManager(defaults: UserDefaults, now: Date) -> PauseManager {
        PauseManager(
            defaults: defaults,
            expiryScheduler: { _, _ in FakePauseExpiryTimer {} },
            now: { now }
        )
    }

    private func grantedScreenPermissionProvider() -> ScreenRecordingPermissionProvider {
        ScreenRecordingPermissionProvider(
            hasPrompted: { true },
            preflight: { true },
            checkScreenRecording: { true },
            resetPromptedFlag: {}
        )
    }

    @Test func steadyStatePermissionPollDoesNotFireRedundantObservationInvalidations() async throws {
        let (coordinator, root) = try makeCoordinator(
            screenPermissionProvider: grantedScreenPermissionProvider()
        )
        defer { try? FileManager.default.removeItem(at: root) }
        coordinator.microphoneAuthorizationReader = { .authorized }
        coordinator.pauseManager.pause(for: .indefinite)

        // First poll establishes initialPermissionCheckComplete, storedScreenRecordingGranted, and microphoneAuthorizationCause.
        await coordinator.checkPermissionsAndAutoStart()
        #expect(coordinator.initialPermissionCheckComplete)
        #expect(coordinator.screenRecordingGranted)
        #expect(coordinator.microphoneAuthorizationCause == .authorized)

        // Second identical poll must fire zero Observation invalidations.
        let invalidations = LockedCounter()
        withObservationTracking {
            _ = coordinator.screenRecordingGranted
            _ = coordinator.microphoneAuthorizationCause
            _ = coordinator.initialPermissionCheckComplete
            _ = coordinator.isStartDeferredForProtectedVideo
        } onChange: {
            invalidations.increment()
        }
        await coordinator.checkPermissionsAndAutoStart()
        coordinator.refreshMicrophoneAuthorization()
        #expect(invalidations.count == 0)

        // Real transition (permission revoked) still invalidates observers.
        coordinator.publishScreenRecordingPermission(.notGranted)
        #expect(invalidations.count == 1)
        #expect(!coordinator.screenRecordingGranted)
    }
}

@MainActor
private final class LivePermissionPollTimerSpy {
    var allocationCount = 0
    var interval: TimeInterval?
    var repeats: Bool?
    var delivery: (@Sendable () -> Void)?
    var timer: Timer?
}

@MainActor
private final class StartOperationHarness: CaptureLifecycleDelegate {
    var lifecycleCurrentState: CaptureManager.State = .idle

    private let executor: CaptureExecutor
    private let startGate: OneShotContinuationGate?
    private let startCounter = LockedCounter()
    private let resetForRestartCounter = LockedCounter()

    init(gateStarts: Bool = false) {
        self.startGate = gateStarts ? OneShotContinuationGate() : nil
        self.executor = CaptureExecutor(
            isScreenLocked: { false },
            unlockResumeDelay: {}
        )
        executor.delegate = self
    }

    var startCount: Int {
        startCounter.count
    }

    var resetForRestartCount: Int {
        resetForRestartCounter.count
    }

    var queuedIntentSnapshot: [IntentSnapshot] {
        executor.queuedIntentSnapshotForTesting
    }

    func waitForStartCount(_ target: Int) async {
        await startCounter.waitUntilCount(target)
    }

    func releaseStart() {
        startGate?.release()
    }

    func operation(reason: StartReason, sources: CaptureSources, config: CaptureCoordinator.MicUIDConfig) async -> TransitionOutcome {
        await executor.enqueue(
            .start(
                reason: reason,
                sources: sources,
                disabledMicUIDs: config.disabled,
                enabledMicUIDs: config.enabled
            )
        )
    }

    func lifecycleStartCapture(
        reason: StartReason,
        sources: CaptureSources,
        disabledMicUIDs: Set<String>,
        enabledMicUIDs: Set<String>,
        shouldVetoCommit: @escaping @MainActor () -> Bool
    ) async throws -> StartResult {
        startCounter.increment()
        await startGate?.wait()
        lifecycleCurrentState = .recording
        return .committed
    }

    func lifecycleResetForRestartFromError() async {
        resetForRestartCounter.increment()
    }

    func lifecycleStartFromErrorFailed(_ failure: TransitionFailure) {}

    func lifecycleStopCapture(reason: StopReason) async {
        lifecycleCurrentState = .idle
    }

    func lifecycleRotateSegment(
        reason: RotateReason,
        shouldVetoCommit: @escaping @MainActor () -> Bool
    ) async -> RotationResult {
        .committed
    }

    func lifecyclePauseCapture(reason: PauseReason, stopAudio: Bool) async -> URL? {
        lifecycleCurrentState = .paused(reasons: lifecycleCurrentState.pausedReasons.union([reason]))
        return nil
    }

    func lifecycleApplyResumeReason(_ reason: ResumeReason) -> ResumeResolution {
        let current = lifecycleCurrentState.pausedReasons
        let remaining = current.subtracting(reason.clearsPauseReasons)
        if remaining.isEmpty {
            return .readyToResume(restore: current)
        }
        lifecycleCurrentState = .paused(reasons: remaining)
        return .stayedPaused
    }

    var lifecycleOwnerPauseIsHeld: Bool { false }
    var lifecycleHoldIsOn: Bool { false }
    var lifecycleIntakeIsClosed: Bool { false }
    func lifecycleCloseIntakeForHold() {}

    func lifecyclePrepareResume(trigger: String, writeProtectedVideoNote: Bool) async throws {}

    func lifecycleProtectedVideoOnScreen() -> Bool { false }

    func lifecycleHoldForProtectedVideo() {}

    func lifecycleCommitResume(trigger: String) {
        lifecycleCurrentState = .recording
    }

    func lifecycleAbortPreparedResume(restore: Set<PauseReason>?, trigger: String) async {
        let reasons = restore?.isEmpty == false ? restore! : Set<PauseReason>([.lock])
        lifecycleCurrentState = .paused(reasons: reasons)
    }

    func lifecycleTransitionToError(message: String, error: Error, trigger: String) {
        lifecycleCurrentState = .error(message)
    }

    func lifecycleProcessSegment(_ url: URL, useSleepActivity: Bool) {}
}
