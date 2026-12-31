// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import os
import SolstoneCore
@preconcurrency import ScreenCaptureKit

@MainActor
protocol CaptureLifecycleDelegate: AnyObject {
    var lifecycleCurrentState: CaptureManager.State { get }
    var lifecycleOwnerPauseIsHeld: Bool { get }
    var lifecycleHoldIsOn: Bool { get }
    var lifecycleIntakeIsClosed: Bool { get }
    func lifecycleCloseIntakeForHold()
    func lifecycleStartCapture(
        reason: StartReason,
        sources: CaptureSources,
        disabledMicUIDs: Set<String>,
        enabledMicUIDs: Set<String>,
        shouldVetoCommit: @escaping @MainActor () -> Bool
    ) async throws -> StartResult
    func lifecycleResetForRestartFromError() async
    func lifecycleStartFromErrorFailed(_ failure: TransitionFailure)
    func lifecycleStopCapture(reason: StopReason) async
    func lifecycleRotateSegment(
        reason: RotateReason,
        shouldVetoCommit: @escaping @MainActor () -> Bool
    ) async -> RotationResult
    func lifecyclePauseCapture(reason: PauseReason, stopAudio: Bool) async -> URL?
    func lifecycleApplyResumeReason(_ reason: ResumeReason) -> ResumeResolution
    func lifecyclePrepareResume(trigger: String, writeProtectedVideoNote: Bool) async throws
    func lifecycleCommitResume(trigger: String)
    func lifecycleAbortPreparedResume(restore: Set<PauseReason>?, trigger: String) async
    func lifecycleTransitionToError(message: String, error: Error, trigger: String)
    func lifecycleProcessSegment(_ url: URL, useSleepActivity: Bool)
    func lifecycleProtectedVideoOnScreen() -> Bool
    func lifecycleProtectedVideoOnScreen(for sources: CaptureSources?) -> Bool
    func lifecycleHoldForProtectedVideo()
}

extension CaptureLifecycleDelegate {
    func lifecyclePrepareResume(trigger: String) async throws {
        try await lifecyclePrepareResume(trigger: trigger, writeProtectedVideoNote: false)
    }

    func lifecycleProtectedVideoOnScreen(for sources: CaptureSources?) -> Bool {
        lifecycleProtectedVideoOnScreen()
    }
}

enum ResumeResolution: Sendable {
    case stayedPaused
    case readyToResume(restore: Set<PauseReason>)
}

@MainActor
internal protocol RecoveryTimerToken: AnyObject {
    func invalidate()
}

internal typealias RecoveryScheduler = @MainActor (
    _ delay: TimeInterval,
    _ fire: @escaping @MainActor @Sendable () async -> Void
) -> any RecoveryTimerToken

@MainActor
private final class LiveRecoveryTimerToken: RecoveryTimerToken {
    private let timer: Timer

    init(_ timer: Timer) {
        self.timer = timer
    }

    func invalidate() {
        timer.invalidate()
    }
}

@MainActor
final class CaptureLifecycleManager {
    weak var delegate: (any CaptureLifecycleDelegate)?
    var ownerPauseIsHeld: @MainActor () -> Bool = { false }
    var protectedVideoOnScreen: @MainActor () -> Bool = { false }
    internal var isMachineAwake: Bool = true
    internal var isSessionActive = true
    internal var onIntakeEligibilityChanged: (@MainActor () -> Void)?
    private var intakeLockHeld = false
    // The existing lock notifications close intake immediately, while media recovery
    // retains its provider-based semantics. No additional lock observer is installed.
    internal var isActivityScreenLocked: Bool { intakeLockHeld || isScreenLocked() }
    // Nobody is at this Mac: it is asleep (a dark wake included), locked, or another
    // user's session is in front. Desktop activity and browser reads both stop here.
    internal var isAway: Bool { !isMachineAwake || isActivityScreenLocked || !isSessionActive }
    nonisolated(unsafe) private var resignObserver: NSObjectProtocol?
    nonisolated(unsafe) private var activeObserver: NSObjectProtocol?

    private var recoveryTimer: (any RecoveryTimerToken)?
    private var recoveryAttemptDepth: Int = 0
    internal var onRecoveryStateChanged: (@MainActor () -> Void)?
    private static let retryDelays: [TimeInterval] = [5, 30, 60]
    private static let fallbackRecoveryDelay: TimeInterval = 300
    private let maxRetryCount = 20
    private var retryCount: Int = 0
    private let recoveryScheduler: RecoveryScheduler
    private let isScreenLockedProvider: @MainActor () -> Bool
    var glowHeld: Bool {
        get { executor.glowHeld }
        set { executor.glowHeld = newValue }
    }

    private let executor: CaptureExecutor
    private let workspaceCenter: NotificationCenter

    nonisolated(unsafe) private var willSleepObserver: NSObjectProtocol?
    nonisolated(unsafe) private var didWakeObserver: NSObjectProtocol?
    nonisolated(unsafe) private var screenLockedObserver: NSObjectProtocol?
    nonisolated(unsafe) private var screenUnlockedObserver: NSObjectProtocol?

    internal init(
        recoveryScheduler: @escaping RecoveryScheduler = CaptureLifecycleManager.liveRecoveryScheduler,
        isScreenLocked: @escaping @MainActor () -> Bool = CaptureLifecycleManager.defaultIsScreenLocked,
        unlockResumeDelay: @escaping @MainActor @Sendable () async throws -> Void = {
            try await Task.sleep(nanoseconds: 500_000_000)
        },
        transitionTimeoutSeconds: TimeInterval = 30,
        preResumeSettle: (@MainActor () async -> Void)? = nil,
        workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter
    ) {
        self.recoveryScheduler = recoveryScheduler
        self.isScreenLockedProvider = isScreenLocked
        self.workspaceCenter = workspaceCenter
        self.executor = CaptureExecutor(
            isScreenLocked: isScreenLocked,
            unlockResumeDelay: unlockResumeDelay,
            preResumeSettle: preResumeSettle ?? {},
            transitionTimeoutSeconds: transitionTimeoutSeconds
        )
    }

    internal static func liveRecoveryScheduler(
        delay: TimeInterval,
        fire: @escaping @MainActor @Sendable () async -> Void
    ) -> any RecoveryTimerToken {
        let timer = CaptureTimer.schedule(interval: delay, repeats: false) { _ in
            Task { @MainActor in
                await fire()
            }
        }
        timer.tolerance = 5.0
        return LiveRecoveryTimerToken(timer)
    }

    internal static func recoveryDelay(forRetryCount retryCount: Int) -> TimeInterval {
        guard retryCount >= 0 else { return retryDelays[0] }
        return retryCount < retryDelays.count ? retryDelays[retryCount] : fallbackRecoveryDelay
    }

    internal var retryCountForTesting: Int {
        retryCount
    }

    internal var isRecoveryScheduled: Bool {
        recoveryTimer != nil
    }

    internal var isRecoveryAttemptInFlight: Bool {
        recoveryAttemptDepth > 0
    }

    internal var isAutoRecovering: Bool {
        recoveryTimer != nil || recoveryAttemptDepth > 0
    }

    private func notifyRecoveryStateIfChanged(wasRecovering: Bool) {
        if isAutoRecovering != wasRecovering {
            onRecoveryStateChanged?()
        }
    }

    internal var suspendedForRecovery: Bool {
        executor.suspendedForRecovery
    }

    internal var queuedIntentSnapshotForTesting: [IntentSnapshot] {
        executor.queuedIntentSnapshotForTesting
    }

    internal var queuedIntentCountForTesting: Int {
        executor.queuedIntentCountForTesting
    }

    internal var inFlightIntentForTesting: IntentSnapshot? {
        executor.inFlightIntentForTesting
    }

    internal var lastVetoReasonForTesting: VetoReason? {
        executor.lastVetoReasonForTesting
    }

    internal var lastVetoReason: VetoReason? {
        executor.lastVetoReasonForTesting
    }

    func configure(delegate: any CaptureLifecycleDelegate) {
        guard willSleepObserver == nil else { return }
        self.delegate = delegate
        executor.delegate = delegate

        resignObserver = workspaceCenter.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.isSessionActive = false
                self?.onIntakeEligibilityChanged?()
            }
        }
        activeObserver = workspaceCenter.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.isSessionActive = true
                self?.onIntakeEligibilityChanged?()
            }
        }
        willSleepObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.handleWillSleep()
            }
        }

        didWakeObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.handleDidWake()
            }
        }

        screenLockedObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.handleScreenLocked()
            }
        }

        screenUnlockedObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.handleScreenUnlocked()
            }
        }
    }

    deinit {
        if let resignObserver { workspaceCenter.removeObserver(resignObserver) }
        if let activeObserver { workspaceCenter.removeObserver(activeObserver) }
        if let observer = willSleepObserver {
            workspaceCenter.removeObserver(observer)
        }
        if let observer = didWakeObserver {
            workspaceCenter.removeObserver(observer)
        }
        if let observer = screenLockedObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
        if let observer = screenUnlockedObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
        }

        MainActor.assumeIsolated {
            recoveryTimer?.invalidate()
            executor.reset()
        }
    }

    func reset(stopRecovery: Bool) {
        executor.reset()
        if stopRecovery {
            stopRecoveryTimer()
        }
    }

    func resetLifecyclePendingState(stopRecovery: Bool) {
        executor.resetLifecyclePendingState()
        if stopRecovery {
            stopRecoveryTimer()
        }
    }

    @discardableResult
    func enqueue(
        _ intent: CaptureIntent,
        admission: (@MainActor @Sendable () -> Bool)? = nil
    ) async -> TransitionOutcome {
        await executor.enqueue(intent, admission: admission)
    }

    @discardableResult
    func enqueueProtectedVideoPause() async -> TransitionOutcome {
        await executor.enqueue(.pause(reason: .protectedVideo, stopAudio: true))
    }

    @discardableResult
    func enqueueProtectedVideoCleared() async -> TransitionOutcome {
        await executor.enqueue(.resume(reason: .protectedVideoCleared))
    }

    func startRecoveryIfNeeded(error: Error) {
        guard !deferRecoveryForOwnerPause() else { return }
        if isPermissionError(error) {
            Logger.capture.info("[Recovery] Skipping auto-recovery: permission error requires user action")
        } else {
            startRecoveryTimer()
        }
    }

    func noteStartFromErrorFailed(isPermissionError: Bool) {
        guard delegate?.lifecycleCurrentState.isError == true else { return }

        guard !deferRecoveryForOwnerPause() else { return }

        let wasRecovering = isAutoRecovering
        recoveryTimer?.invalidate()
        recoveryTimer = nil

        if isPermissionError {
            Logger.capture.info("[Recovery] Skipping restart recovery: permission error requires permission polling")
            notifyRecoveryStateIfChanged(wasRecovering: wasRecovering)
            return
        }

        retryCount = 0
        startRecoveryTimer()
        notifyRecoveryStateIfChanged(wasRecovering: wasRecovering)
    }

    internal func noteDisplayChange() async {
        guard delegate?.lifecycleCurrentState.isError == true else { return }
        guard recoveryTimer != nil || retryCount > 0 else { return }

        let wasRecovering = isAutoRecovering
        recoveryAttemptDepth += 1
        recoveryTimer?.invalidate()
        recoveryTimer = nil
        retryCount = 0
        notifyRecoveryStateIfChanged(wasRecovering: wasRecovering)
        defer {
            let beforeExit = isAutoRecovering
            recoveryAttemptDepth -= 1
            notifyRecoveryStateIfChanged(wasRecovering: beforeExit)
        }

        await attemptRecovery()
    }

    internal func handleWillSleep() async {
        isMachineAwake = false
        onIntakeEligibilityChanged?()
        let state = delegate?.lifecycleCurrentState
        let stateLabel = state?.label ?? "unknown"
        Logger.capture.info("[Event] willSleep (state: \(stateLabel, privacy: .public), suspended: \(self.suspendedForRecovery, privacy: .public))")

        // Before the state check: a start or a recovery may have a segment open already.
        delegate?.lifecycleCloseIntakeForHold()
        guard state?.isRecording == true || state?.isPaused == true else { return }
        executor.markSuspendedForRecovery()
        // Sleep stops audio like lock does: nothing is taken in while asleep, and the
        // transport's sleep teardown is not reported as an interruption on wake.
        _ = await executor.enqueue(.pause(reason: .sleep, stopAudio: true))
        Logger.capture.info("Capture paused for sleep")
    }

    internal func handleDidWake() async {
        isMachineAwake = true
        onIntakeEligibilityChanged?()
        let stateLabel = delegate?.lifecycleCurrentState.label ?? "unknown"
        Logger.capture.info("[Event] didWake (state: \(stateLabel, privacy: .public), suspended: \(self.suspendedForRecovery, privacy: .public))")

        guard suspendedForRecovery else { return }

        // If screen is locked, defer resume to unlock handler.
        guard !isScreenLocked() else {
            Logger.capture.info("Screen is locked after wake, deferring to unlock handler")
            return
        }

        _ = await executor.enqueue(.resume(reason: .wake))
    }

    internal func handleScreenLocked() async {
        intakeLockHeld = true
        onIntakeEligibilityChanged?()
        let state = delegate?.lifecycleCurrentState
        let stateLabel = state?.label ?? "unknown"
        Logger.capture.info("[Event] screenLocked (state: \(stateLabel, privacy: .public), suspended: \(self.suspendedForRecovery, privacy: .public))")

        delegate?.lifecycleCloseIntakeForHold()
        guard state?.isRecording == true || state?.isPaused == true else { return }
        executor.markSuspendedForRecovery()
        _ = await executor.enqueue(.pause(reason: .lock, stopAudio: true))
        Logger.capture.info("Capture paused for screen lock")
    }

    internal func handleScreenUnlocked() async {
        intakeLockHeld = false
        // Only a Mac that is awake can be unlocked, whether or not its wake was noticed.
        isMachineAwake = true
        onIntakeEligibilityChanged?()
        let stateLabel = delegate?.lifecycleCurrentState.label ?? "unknown"
        Logger.capture.info("[Event] screenUnlocked (state: \(stateLabel, privacy: .public), suspended: \(self.suspendedForRecovery, privacy: .public))")

        guard suspendedForRecovery else { return }
        executor.scheduleUnlockResume()
    }

    internal static func defaultIsScreenLocked() -> Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any],
              let locked = dict["CGSSessionScreenIsLocked"] as? Bool else {
            return false
        }
        return locked
    }

    internal func isScreenLocked() -> Bool {
        isScreenLockedProvider()
    }

    private func startRecoveryTimer() {
        let wasRecovering = isAutoRecovering
        recoveryTimer?.invalidate()
        recoveryTimer = nil

        guard retryCount < maxRetryCount else {
            Logger.capture.error("[Recovery] Giving up after \(self.maxRetryCount, privacy: .public) failed attempts")
            notifyRecoveryStateIfChanged(wasRecovering: wasRecovering)
            return
        }

        let delay = Self.recoveryDelay(forRetryCount: retryCount)
        Logger.capture.info("[Recovery] Scheduling attempt \(self.retryCount + 1, privacy: .public)/\(self.maxRetryCount, privacy: .public) in \(Int(delay), privacy: .public)s")

        recoveryTimer = recoveryScheduler(delay) { [weak self] in
            await self?.attemptRecovery()
        }
        notifyRecoveryStateIfChanged(wasRecovering: wasRecovering)
    }

    private func stopRecoveryTimer() {
        let wasRecovering = isAutoRecovering
        recoveryTimer?.invalidate()
        recoveryTimer = nil
        retryCount = 0
        notifyRecoveryStateIfChanged(wasRecovering: wasRecovering)
    }

    private func deferRecoveryForOwnerPause() -> Bool {
        guard ownerPauseIsHeld() else { return false }
        stopRecoveryTimer()
        Logger.capture.info("[Recovery] Not starting capture because the owner pause is held")
        return true
    }

    internal func attemptRecovery() async {
        let wasRecovering = isAutoRecovering
        recoveryAttemptDepth += 1
        notifyRecoveryStateIfChanged(wasRecovering: wasRecovering)
        defer {
            let beforeExit = isAutoRecovering
            recoveryAttemptDepth -= 1
            notifyRecoveryStateIfChanged(wasRecovering: beforeExit)
        }

        guard !deferRecoveryForOwnerPause() else { return }
        guard delegate?.lifecycleCurrentState.isError == true else {
            stopRecoveryTimer()
            return
        }

        if protectedVideoOnScreen() {
            Logger.capture.info("[Recovery] Protected video is on screen, deferring recovery")
            startRecoveryTimer()
            return
        }

        if glowHeld {
            Logger.capture.info("[Recovery] Glow is open, deferring recovery")
            startRecoveryTimer()
            return
        }

        let attempt = retryCount + 1
        Logger.capture.info("[Recovery] Attempting recovery \(attempt, privacy: .public)/\(self.maxRetryCount, privacy: .public)")

        let result = await executor.enqueueWithResult(.resume(reason: .recovery))
        switch result.outcome {
        case .committed:
            stopRecoveryTimer()
            Logger.capture.info("[Recovery] Successfully recovered on attempt \(attempt, privacy: .public)")
        case .vetoed:
            if (glowHeld || result.vetoReason == .glow),
               delegate?.lifecycleCurrentState.isError == true {
                Logger.capture.info("[Recovery] Recovery resume deferred while glow is open")
                startRecoveryTimer()
            } else {
                stopRecoveryTimer()
                Logger.capture.info("[Recovery] Recovery resume vetoed on attempt \(attempt, privacy: .public)")
            }
        case .dropped:
            stopRecoveryTimer()
            Logger.capture.info("[Recovery] Recovery resume dropped on attempt \(attempt, privacy: .public)")
        case .heldForProtectedVideo:
            Logger.capture.info("[Recovery] Recovery resume held for protected video, rescheduling")
            startRecoveryTimer()
        case .threw(let failure):
            retryCount += 1
            Logger.capture.info("[Recovery] Attempt \(attempt, privacy: .public) failed: \(failure.message, privacy: .public)")

            if failure.isPermissionError {
                Logger.capture.info("[Recovery] Permission error detected, stopping auto-recovery")
                stopRecoveryTimer()
            } else if retryCount >= maxRetryCount {
                recoveryTimer?.invalidate()
                recoveryTimer = nil
                Logger.capture.error("[Recovery] Giving up after \(self.maxRetryCount, privacy: .public) failed attempts")
            } else {
                startRecoveryTimer()
            }
        }
    }
}
