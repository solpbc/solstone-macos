// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import os
import SolstoneCore

enum PauseReason: Sendable, Hashable {
    case sleep
    case lock
    case user
    case protectedVideo
    case glow

    var trigger: String {
        switch self {
        case .sleep: "sleep"
        case .lock: "lock"
        case .user: "user"
        case .protectedVideo: "protectedVideo"
        case .glow: "glow"
        }
    }
}

enum ResumeReason: Sendable, Equatable {
    case wake
    case unlock
    case user
    case pauseDeadline
    case recovery
    case protectedVideoCleared
    case glowClosed

    var trigger: String {
        switch self {
        case .wake: "wake"
        case .unlock: "unlock"
        case .user: "user"
        case .pauseDeadline: "pauseDeadline"
        case .recovery: "recovery"
        case .protectedVideoCleared: "protectedVideoCleared"
        case .glowClosed: "glowClosed"
        }
    }

    var displayTrigger: String {
        switch self {
        case .wake: MacStrings.macos_capture_resumewake()
        case .unlock: MacStrings.macos_capture_resumeunlock()
        case .user: MacStrings.macos_capture_resumeuser()
        case .pauseDeadline: MacStrings.macos_capture_resumepausedeadline()
        case .recovery, .glowClosed: MacStrings.macos_capture_resumerecovery()
        case .protectedVideoCleared: MacStrings.macos_capture_resumeprotectedvideocleared()
        }
    }

    var clearsPauseReasons: Set<PauseReason> {
        switch self {
        case .wake, .unlock:
            [.sleep, .lock]
        case .user, .pauseDeadline:
            [.user]
        case .recovery:
            []
        case .protectedVideoCleared:
            [.protectedVideo]
        case .glowClosed:
            [.glow]
        }
    }
}

public enum StartReason: Sendable, Equatable {
    case user
    case autoStart

    var trigger: String {
        switch self {
        case .user: "user"
        case .autoStart: "autoStart"
        }
    }
}

public enum StopReason: Sendable, Equatable {
    case user
    case quit
    case update
    case userStopped
    case sourcesChanged

    var trigger: String {
        switch self {
        case .user: "user"
        case .quit: "quit"
        case .update: "update"
        case .userStopped: "userStopped"
        case .sourcesChanged: "sourcesChanged"
        }
    }
}

func renderPauseReasons(_ reasons: Set<PauseReason>) -> String {
    reasons.map(\.trigger).sorted().joined(separator: ",")
}

enum RotateReason: Sendable, Equatable {
    case boundary
    case displayChange
    case debugToggle

    var trigger: String {
        switch self {
        case .boundary: "boundary"
        case .displayChange: "displayChange"
        case .debugToggle: "debugToggle"
        }
    }
}

enum CaptureIntent: Sendable, Equatable {
    case start(reason: StartReason, sources: CaptureSources, disabledMicUIDs: Set<String>, enabledMicUIDs: Set<String>)
    case stop(reason: StopReason)
    case rotate(reason: RotateReason)
    case pause(reason: PauseReason, stopAudio: Bool)
    case resume(reason: ResumeReason)

    var kind: IntentKind {
        switch self {
        case .start(let reason, _, _, _):
            .start(reason)
        case .stop(let reason):
            .stop(reason)
        case .rotate(let reason):
            .rotate(reason)
        case .pause(let reason, _):
            .pause(reason)
        case .resume(let reason):
            .resume(reason)
        }
    }

    var isResume: Bool {
        if case .resume = self { return true }
        return false
    }

    var isPause: Bool {
        if case .pause = self { return true }
        return false
    }

    var isGlowPause: Bool {
        if case .pause(.glow, _) = self { return true }
        return false
    }

    var isNonGlowPause: Bool {
        isPause && !isGlowPause
    }

    var isStop: Bool {
        if case .stop = self { return true }
        return false
    }

    var snapshot: IntentSnapshot {
        switch self {
        case .start(let reason, _, _, _):
            IntentSnapshot(kind: .start(reason), stopAudio: false)
        case .stop(let reason):
            IntentSnapshot(kind: .stop(reason), stopAudio: false)
        case .rotate(let reason):
            IntentSnapshot(kind: .rotate(reason), stopAudio: false)
        case .pause(let reason, let stopAudio):
            IntentSnapshot(kind: .pause(reason), stopAudio: stopAudio)
        case .resume(let reason):
            IntentSnapshot(kind: .resume(reason), stopAudio: false)
        }
    }

    var logDescription: String {
        switch self {
        case .start(let reason, let sources, _, _):
            "start(\(reason.trigger), sources:\(sources.logDescription))"
        case .stop(let reason):
            "stop(\(reason.trigger))"
        case .rotate(let reason):
            "rotate(\(reason.trigger))"
        case .pause(let reason, let stopAudio):
            "pause(\(reason.trigger), stopAudio:\(stopAudio))"
        case .resume(let reason):
            "resume(\(reason.trigger))"
        }
    }

    func hasSameKindAndReason(as other: CaptureIntent) -> Bool {
        switch (self, other) {
        case (.start(let lhs, _, _, _), .start(let rhs, _, _, _)):
            lhs == rhs
        case (.stop(let lhs), .stop(let rhs)):
            lhs == rhs
        case (.rotate, .rotate):
            true
        case (.pause(let lhs, _), .pause(let rhs, _)):
            lhs == rhs
        case (.resume(let lhs), .resume(let rhs)):
            lhs == rhs
        default:
            false
        }
    }

    mutating func mergeSameKindAndReason(with other: CaptureIntent) {
        guard hasSameKindAndReason(as: other) else { return }
        if case .pause(let reason, let stopAudio) = self,
           case .pause(_, let otherStopAudio) = other {
            self = .pause(reason: reason, stopAudio: stopAudio || otherStopAudio)
        }
        if case .start(let reason, let sources, _, _) = self,
           case .start(_, _, let disabledMicUIDs, let enabledMicUIDs) = other {
            self = .start(reason: reason, sources: sources, disabledMicUIDs: disabledMicUIDs, enabledMicUIDs: enabledMicUIDs)
        }
        if case .rotate = self,
           case .rotate(let reason) = other {
            self = .rotate(reason: reason)
        }
    }
}

public enum TransitionOutcome: Sendable {
    case committed
    case vetoed
    case threw(TransitionFailure)
    case dropped
    case heldForProtectedVideo
}

struct TransitionResult: Sendable {
    let outcome: TransitionOutcome
    let vetoReason: VetoReason?
}

enum VetoReason: Sendable, Equatable {
    case ownerPause
    case queuedPause
    case queuedTerminalIntent
    case screenLocked
    case stateChanged
    case notSuspended
    case timedOut
    case reset
    case aborted
    case glow
}

public struct TransitionFailure: Error, Sendable {
    public let message: String
    public let isPermissionError: Bool
    /// Which source(s) refused TCC permission, or `[]` when unspecified (falls back to admission set).
    public let permissionDeniedSources: CaptureSources

    public init(
        message: String,
        isPermissionError: Bool,
        permissionDeniedSources: CaptureSources = []
    ) {
        self.message = message
        self.isPermissionError = isPermissionError
        self.permissionDeniedSources = permissionDeniedSources
    }
}

enum StartResult: Sendable {
    case committed
    case vetoedScreenLocked
    case vetoedOwnerPause
}

enum RotationResult: Sendable {
    case committed
    case superseded
    case timedOut
    case failed(TransitionFailure)
}

enum IntentKind: Sendable, Equatable {
    case start(StartReason)
    case stop(StopReason)
    case rotate(RotateReason)
    case pause(PauseReason)
    case resume(ResumeReason)
}

struct IntentSnapshot: Sendable, Equatable {
    let kind: IntentKind
    let stopAudio: Bool
}

@MainActor
final class CaptureExecutor {
    private struct QueuedIntent {
        var intent: CaptureIntent
        let admission: (@MainActor @Sendable () -> Bool)?
        var waiters: [CheckedContinuation<TransitionResult, Never>]
    }

    weak var delegate: (any CaptureLifecycleDelegate)?

    private var queue: [QueuedIntent] = []
    private var inFlight: (snapshot: IntentSnapshot, task: Task<TransitionResult, Never>)?
    private var isPumping = false
    private var delayedUnlockTask: Task<Void, Never>?
    private let isScreenLocked: @MainActor () -> Bool
    private let unlockResumeDelay: @MainActor @Sendable () async throws -> Void
    private let preResumeSettle: @MainActor () async -> Void
    private let transitionTimeoutSeconds: TimeInterval
    private(set) var suspendedForRecovery = false
    private(set) var lastVetoReason: VetoReason?

    private var hasQueuedTerminalIntent: Bool {
        queue.contains { $0.intent.isStop || $0.intent.isPause }
    }

    init(
        delegate: (any CaptureLifecycleDelegate)? = nil,
        isScreenLocked: @escaping @MainActor () -> Bool,
        unlockResumeDelay: @escaping @MainActor @Sendable () async throws -> Void,
        preResumeSettle: @escaping @MainActor () async -> Void = {},
        transitionTimeoutSeconds: TimeInterval = 30
    ) {
        self.delegate = delegate
        self.isScreenLocked = isScreenLocked
        self.unlockResumeDelay = unlockResumeDelay
        self.preResumeSettle = preResumeSettle
        self.transitionTimeoutSeconds = transitionTimeoutSeconds
    }

    internal var queuedIntentSnapshotForTesting: [IntentSnapshot] {
        queue.map(\.intent.snapshot)
    }

    internal var queuedIntentCountForTesting: Int {
        queue.count
    }

    internal var inFlightIntentForTesting: IntentSnapshot? {
        guard let inFlight else { return nil }
        return inFlight.snapshot
    }

    internal var lastVetoReasonForTesting: VetoReason? {
        lastVetoReason
    }

    func markSuspendedForRecovery() {
        suspendedForRecovery = true
    }

    @discardableResult
    func enqueue(
        _ intent: CaptureIntent,
        admission: (@MainActor @Sendable () -> Bool)? = nil
    ) async -> TransitionOutcome {
        await enqueueWithResult(intent, admission: admission).outcome
    }

    func enqueueWithResult(
        _ intent: CaptureIntent,
        admission: (@MainActor @Sendable () -> Bool)? = nil
    ) async -> TransitionResult {
        await withCheckedContinuation { continuation in
            enqueue(intent, admission: admission, continuation: continuation)
        }
    }

    func scheduleUnlockResume() {
        delayedUnlockTask?.cancel()
        delayedUnlockTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.unlockResumeDelay()
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self.delayedUnlockTask = nil
            _ = await self.enqueue(.resume(reason: .unlock))
        }
    }

    func reset() {
        delayedUnlockTask?.cancel()
        delayedUnlockTask = nil
        for entry in queue {
            resume(entry.waiters, with: TransitionResult(outcome: .dropped, vetoReason: nil))
        }
        queue.removeAll()
        inFlight?.task.cancel()
        suspendedForRecovery = false
    }

    func resetLifecyclePendingState() {
        delayedUnlockTask?.cancel()
        delayedUnlockTask = nil

        var kept: [QueuedIntent] = []
        for entry in queue {
            if entry.intent.isPause || entry.intent.isResume {
                resume(entry.waiters, with: TransitionResult(outcome: .dropped, vetoReason: nil))
            } else {
                kept.append(entry)
            }
        }
        queue = kept
        suspendedForRecovery = false
    }

    private func enqueue(
        _ intent: CaptureIntent,
        admission: (@MainActor @Sendable () -> Bool)?,
        continuation: CheckedContinuation<TransitionResult, Never>
    ) {
        if intent.isPause, intent.snapshot.kind != .pause(.glow) {
            delayedUnlockTask?.cancel()
            delayedUnlockTask = nil
            dropQueuedResumes()
        }

        // A guarded deadline owns its revision; keep it separate from other requests.
        if admission == nil, let lastIndex = queue.indices.last,
           queue[lastIndex].admission == nil,
           queue[lastIndex].intent.hasSameKindAndReason(as: intent) {
            queue[lastIndex].intent.mergeSameKindAndReason(with: intent)
            queue[lastIndex].waiters.append(continuation)
        } else {
            queue.append(QueuedIntent(intent: intent, admission: admission, waiters: [continuation]))
        }

        if !isPumping {
            startPump()
        }
    }

    private func dropQueuedResumes() {
        var kept: [QueuedIntent] = []
        for entry in queue {
            if entry.intent.isResume, entry.intent.snapshot.kind != .resume(.glowClosed) {
                lastVetoReason = .queuedPause
                resume(entry.waiters, with: TransitionResult(outcome: .dropped, vetoReason: nil))
            } else {
                kept.append(entry)
            }
        }
        queue = kept
    }

    private func startPump() {
        isPumping = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            while !self.queue.isEmpty {
                let entry = self.queue.removeFirst()
                let result = await self.runTransition(entry.intent, admission: entry.admission)
                self.resume(entry.waiters, with: result)
            }
            self.isPumping = false
        }
    }

    private func runTransition(
        _ intent: CaptureIntent,
        admission: (@MainActor @Sendable () -> Bool)?
    ) async -> TransitionResult {
        let task = Task<TransitionResult, Never> { @MainActor [weak self] in
            // Ownership can change while this intent waits behind another transition.
            guard let self, admission?() != false else {
                return TransitionResult(outcome: .dropped, vetoReason: nil)
            }
            let outcome: TransitionOutcome
            switch intent {
            case .start(let reason, let sources, let disabledMicUIDs, let enabledMicUIDs):
                outcome = await self.runStart(reason, sources: sources, disabledMicUIDs: disabledMicUIDs, enabledMicUIDs: enabledMicUIDs)
            case .stop(let reason):
                outcome = await self.runStop(reason)
            case .rotate(let reason):
                outcome = await self.runRotate(reason)
            case .pause(let reason, let stopAudio):
                outcome = await self.runPause(reason, stopAudio: stopAudio)
            case .resume(let reason):
                outcome = await self.runResume(reason)
            }
            let vetoReason: VetoReason?
            if case .vetoed = outcome {
                vetoReason = self.lastVetoReason
            } else {
                vetoReason = nil
            }
            return TransitionResult(outcome: outcome, vetoReason: vetoReason)
        }
        inFlight = (snapshot: intent.snapshot, task: task)
        let result = await task.value
        inFlight = nil
        return result
    }

    var glowHeld = false

    private func runStart(
        _ reason: StartReason,
        sources: CaptureSources,
        disabledMicUIDs: Set<String>,
        enabledMicUIDs: Set<String>
    ) async -> TransitionOutcome {
        guard let delegate else {
            Logger.capture.info("[Executor] drop start(\(reason.trigger, privacy: .public)) with no delegate")
            return .dropped
        }

        guard !glowHeld, !delegate.lifecycleOwnerPauseIsHeld else {
            lastVetoReason = .ownerPause
            return .vetoed
        }

        let state = delegate.lifecycleCurrentState
        let restartingFromError = state.isError
        guard state.isIdle || state.isPaused || restartingFromError else {
            Logger.capture.info("[Executor] drop start(\(reason.trigger, privacy: .public)) on \(state.label, privacy: .public)")
            return .dropped
        }

        if delegate.lifecycleProtectedVideoOnScreen(for: sources) {
            Logger.capture.info("[Executor] start(\(reason.trigger, privacy: .public)) held for protected video")
            return .heldForProtectedVideo
        }

        if restartingFromError {
            await delegate.lifecycleResetForRestartFromError()
        }

        do {
            let result = try await delegate.lifecycleStartCapture(
                reason: reason,
                sources: sources,
                disabledMicUIDs: disabledMicUIDs,
                enabledMicUIDs: enabledMicUIDs,
                shouldVetoCommit: { @MainActor [weak self] in
                    self?.isScreenLocked() ?? false
                }
            )
            switch result {
            case .committed:
                Logger.capture.info("[Executor] start(\(reason.trigger, privacy: .public)) committed")
                return .committed
            case .vetoedScreenLocked:
                lastVetoReason = .screenLocked
                Logger.capture.info("[Executor] start(\(reason.trigger, privacy: .public)) vetoed because screen is locked")
                return .vetoed
            case .vetoedOwnerPause:
                lastVetoReason = .ownerPause
                Logger.capture.info("[Executor] start vetoed because owner pause is held")
                return .vetoed
            }
        } catch let failure as TransitionFailure {
            Logger.capture.error("[Executor] start(\(reason.trigger, privacy: .public)) failed: \(failure.message, privacy: .public)")
            if restartingFromError {
                delegate.lifecycleStartFromErrorFailed(failure)
            }
            return .threw(failure)
        } catch {
            let failure = TransitionFailure(
                message: error.localizedDescription,
                isPermissionError: isPermissionError(error)
            )
            Logger.capture.error("[Executor] start(\(reason.trigger, privacy: .public)) failed: \(failure.message, privacy: .public)")
            if restartingFromError {
                delegate.lifecycleStartFromErrorFailed(failure)
            }
            return .threw(failure)
        }
    }

    private func runStop(_ reason: StopReason) async -> TransitionOutcome {
        guard let delegate else {
            Logger.capture.info("[Executor] drop stop(\(reason.trigger, privacy: .public)) with no delegate")
            return .dropped
        }

        let state = delegate.lifecycleCurrentState
        guard state.isRecording || state.isPaused || state.isError else {
            Logger.capture.info("[Executor] drop stop(\(reason.trigger, privacy: .public)) on \(state.label, privacy: .public)")
            return .dropped
        }

        await delegate.lifecycleStopCapture(reason: reason)
        Logger.capture.info("[Executor] stop(\(reason.trigger, privacy: .public)) committed")
        return .committed
    }

    private func runRotate(_ reason: RotateReason) async -> TransitionOutcome {
        guard let delegate else {
            Logger.capture.info("[Executor] drop rotate(\(reason.trigger, privacy: .public)) with no delegate")
            return .dropped
        }

        let state = delegate.lifecycleCurrentState
        guard state.isRecording else {
            Logger.capture.info("[Executor] drop rotate(\(reason.trigger, privacy: .public)) on \(state.label, privacy: .public)")
            return .dropped
        }

        let result = await delegate.lifecycleRotateSegment(
            reason: reason,
            shouldVetoCommit: { @MainActor [weak self] in
                self?.hasQueuedTerminalIntent ?? false
            }
        )
        switch result {
        case .committed:
            Logger.capture.info("[Executor] rotate(\(reason.trigger, privacy: .public)) committed")
            return .committed
        case .superseded:
            lastVetoReason = .queuedTerminalIntent
            Logger.capture.info("[Executor] rotate(\(reason.trigger, privacy: .public)) superseded by queued terminal intent")
            return .vetoed
        case .timedOut:
            Logger.capture.info("[Executor] rotate(\(reason.trigger, privacy: .public)) timed out")
            return .threw(TransitionFailure(message: MacStrings.macos_capture_rotationtimeout(), isPermissionError: false))
        case .failed(let failure):
            Logger.capture.info("[Executor] rotate(\(reason.trigger, privacy: .public)) failed: \(failure.message, privacy: .public)")
            return .threw(failure)
        }
    }

    private func runPause(_ reason: PauseReason, stopAudio: Bool) async -> TransitionOutcome {
        guard let delegate else {
            Logger.capture.info("[Executor] drop pause(\(reason.trigger, privacy: .public)) with no delegate")
            return .dropped
        }

        let state = delegate.lifecycleCurrentState
        let stateLabel = state.label
        guard state.isRecording || state.isPaused else {
            Logger.capture.info("[Executor] drop pause(\(reason.trigger, privacy: .public)) on \(stateLabel, privacy: .public)")
            return .dropped
        }

        let createdPause = state.isRecording
        // Pause runs unbounded; withTimeout cancels while leaving the operation running.
        // Resume prepare is the hang risk.
        let completedURL = await delegate.lifecyclePauseCapture(reason: reason, stopAudio: stopAudio)

        // Already-paused upgrades intentionally re-emit .paused through the delegate;
        // coordinator state ingestion is idempotent. Only a newly finalized segment is processed.
        if createdPause, let completedURL {
            delegate.lifecycleProcessSegment(completedURL, useSleepActivity: reason == .sleep)
        }
        Logger.capture.info("[Executor] pause(\(reason.trigger, privacy: .public)) committed")
        return .committed
    }

    private func runResume(_ reason: ResumeReason) async -> TransitionOutcome {
        guard let delegate else {
            Logger.capture.info("[Executor] drop resume(\(reason.trigger, privacy: .public)) with no delegate")
            return .dropped
        }

        if glowHeld && (reason == .recovery || reason == .glowClosed) {
            lastVetoReason = .glow
            return .vetoed
        }
        guard !delegate.lifecycleOwnerPauseIsHeld || reason == .wake || reason == .unlock || reason == .glowClosed else {
            lastVetoReason = .ownerPause
            return .vetoed
        }
        let state = delegate.lifecycleCurrentState
        switch reason {
        case .wake, .unlock:
            guard state.isPaused else {
                lastVetoReason = .stateChanged
                Logger.capture.info("[Executor] drop resume(\(reason.trigger, privacy: .public)) on \(state.label, privacy: .public)")
                return .dropped
            }
            guard suspendedForRecovery else {
                lastVetoReason = .notSuspended
                Logger.capture.info("[Executor] drop resume(\(reason.trigger, privacy: .public)) because not suspended")
                return .dropped
            }
        case .user, .pauseDeadline, .protectedVideoCleared, .glowClosed:
            guard state.isPaused else {
                lastVetoReason = .stateChanged
                Logger.capture.info("[Executor] drop resume(\(reason.trigger, privacy: .public)) on \(state.label, privacy: .public)")
                return .dropped
            }
        case .recovery:
            guard state.isError else {
                lastVetoReason = .stateChanged
                Logger.capture.info("[Executor] drop resume(recovery) on \(state.label, privacy: .public)")
                return .dropped
            }
        }

        let restoreReasons: Set<PauseReason>?
        if reason == .recovery {
            if delegate.lifecycleProtectedVideoOnScreen() {
                Logger.capture.info("[Executor] recovery resume held for protected video")
                return .heldForProtectedVideo
            }
            restoreReasons = nil
        } else {
            switch delegate.lifecycleApplyResumeReason(reason) {
            case .stayedPaused:
                Logger.capture.info("[Executor] resume(\(reason.trigger, privacy: .public)) shrank reasons, staying paused")
                return .committed
            case .readyToResume(let restore):
                restoreReasons = restore
            }
        }

        if reason != .recovery {
            if await vetoResumeForGlowIfNeeded(trigger: reason.trigger) {
                return .vetoed
            }
            if delegate.lifecycleProtectedVideoOnScreen() {
                Logger.capture.info("[Executor] resume(\(reason.trigger, privacy: .public)) held for protected video")
                delegate.lifecycleHoldForProtectedVideo()
                return .heldForProtectedVideo
            }
            await preResumeSettle()
            if await vetoResumeForGlowIfNeeded(trigger: reason.trigger) {
                return .vetoed
            }
        }

        if Task.isCancelled {
            lastVetoReason = .reset
            return .vetoed
        }
        if reason == .glowClosed {
            if await vetoGlowClosedForSupersedingPauseIfNeeded(delegate: delegate, trigger: reason.trigger) {
                return .vetoed
            }
        } else if delegate.lifecycleOwnerPauseIsHeld {
            lastVetoReason = .ownerPause
            return .vetoed
        }
        do {
            try await withTimeout(seconds: transitionTimeoutSeconds) { @MainActor [weak self] in
                guard let self, let delegate = self.delegate else { return }
                try await delegate.lifecyclePrepareResume(
                    trigger: reason.trigger,
                    writeProtectedVideoNote: reason != .recovery
                )
            }
        } catch let error as TimeoutError {
            lastVetoReason = .timedOut
            if reason == .glowClosed {
                await abortGlowClosedFailure(
                    delegate: delegate,
                    reason: reason,
                    restoreReasons: restoreReasons,
                    error: error,
                    errorTrigger: "\(reason.trigger)_timeout",
                    overrideVetoReason: .timedOut
                )
            } else {
                await shieldedAbort(reason.trigger, restore: restoreReasons)
            }
            Logger.capture.warning("[Executor] resume(\(reason.trigger, privacy: .public)) timed out")
            return .vetoed
        } catch let error as CancellationError {
            if reason == .glowClosed, !Task.isCancelled {
                lastVetoReason = .aborted
                await abortGlowClosedFailure(
                    delegate: delegate,
                    reason: reason,
                    restoreReasons: restoreReasons,
                    error: error,
                    errorTrigger: "\(reason.trigger)_cancelled",
                    overrideVetoReason: nil
                )
            } else if Task.isCancelled {
                lastVetoReason = .reset
                await shieldedAbort(reason.trigger, restore: restoreReasons)
            } else {
                await abortForHold(reason, restore: restoreReasons, delegate: delegate)
            }
            Logger.capture.info("[Executor] resume(\(reason.trigger, privacy: .public)) cancelled")
            return .vetoed
        } catch {
            let failure = TransitionFailure(
                message: error.localizedDescription,
                isPermissionError: isPermissionError(error)
            )
            delegate.lifecycleTransitionToError(
                message: MacStrings.macos_capture_resume(reason.displayTrigger, failure.message),
                error: error,
                trigger: "\(reason.trigger)_failed"
            )
            Logger.capture.error("Failed to prepare resume after \(reason.trigger, privacy: .public): \(error, privacy: .public)")
            return .threw(failure)
        }

        if Task.isCancelled {
            lastVetoReason = .reset
            await shieldedAbort(reason.trigger, restore: restoreReasons)
            return .vetoed
        }

        if reason == .glowClosed {
            if await vetoGlowClosedForSupersedingPauseIfNeeded(delegate: delegate, trigger: reason.trigger) {
                return .vetoed
            }
        } else {
            if queue.contains(where: { $0.intent.isNonGlowPause }) {
                lastVetoReason = .queuedPause
                suspendedForRecovery = true
                await shieldedAbort(reason.trigger, restore: restoreReasons)
                return .vetoed
            }

            if isScreenLocked() || delegate.lifecycleOwnerPauseIsHeld {
                lastVetoReason = delegate.lifecycleOwnerPauseIsHeld ? .ownerPause : .screenLocked
                suspendedForRecovery = true
                await shieldedAbort(reason.trigger, restore: restoreReasons)
                return .vetoed
            }
        }

        if await vetoResumeForGlowIfNeeded(trigger: reason.trigger) {
            return .vetoed
        }

        switch reason {
        case .wake, .unlock:
            guard delegate.lifecycleCurrentState.isPaused else {
                lastVetoReason = .stateChanged
                await shieldedAbort(reason.trigger, restore: restoreReasons)
                return .vetoed
            }
            guard suspendedForRecovery else {
                lastVetoReason = .notSuspended
                await shieldedAbort(reason.trigger, restore: restoreReasons)
                return .vetoed
            }
        case .user, .pauseDeadline, .protectedVideoCleared, .glowClosed:
            guard delegate.lifecycleCurrentState.isPaused else {
                lastVetoReason = .stateChanged
                await shieldedAbort(reason.trigger, restore: restoreReasons)
                return .vetoed
            }
        case .recovery:
            break
        }

        // A hold came during this resume, and nothing after it went into the segment.
        if delegate.lifecycleIntakeIsClosed {
            await abortForHold(reason, restore: restoreReasons, delegate: delegate)
            return .vetoed
        }

        delegate.lifecycleCommitResume(trigger: reason.trigger)
        suspendedForRecovery = false
        Logger.capture.info("[Executor] resume(\(reason.trigger, privacy: .public)) committed")
        return .committed
    }

    private var queuedNonGlowPauseReasons: Set<PauseReason> {
        var reasons: Set<PauseReason> = []
        for entry in queue {
            if case .pause(let pauseReason, _) = entry.intent, pauseReason != .glow {
                reasons.insert(pauseReason)
            }
        }
        return reasons
    }

    private func glowClosedSupersedingReasons(delegate: any CaptureLifecycleDelegate) -> Set<PauseReason>? {
        var reasons = queuedNonGlowPauseReasons
        if delegate.lifecycleOwnerPauseIsHeld { reasons.insert(.user) }
        if isScreenLocked() { reasons.insert(.lock) }
        return reasons.isEmpty ? nil : reasons
    }

    private func abortGlowClosedFailure(
        delegate: any CaptureLifecycleDelegate,
        reason: ResumeReason,
        restoreReasons: Set<PauseReason>?,
        error: Error,
        errorTrigger: String,
        overrideVetoReason: VetoReason?
    ) async {
        if let superseding = glowClosedSupersedingReasons(delegate: delegate) {
            if let overrideVetoReason {
                lastVetoReason = overrideVetoReason
            } else {
                lastVetoReason = !queuedNonGlowPauseReasons.isEmpty
                    ? .queuedPause
                    : (delegate.lifecycleOwnerPauseIsHeld ? .ownerPause : .screenLocked)
            }
            if !superseding.isDisjoint(with: [.lock, .sleep]) {
                suspendedForRecovery = true
            }
            await shieldedAbort(reason.trigger, restore: superseding)
            return
        }
        await shieldedAbort(reason.trigger, restore: restoreReasons)
        if let superseding = glowClosedSupersedingReasons(delegate: delegate) {
            if let overrideVetoReason {
                lastVetoReason = overrideVetoReason
            } else {
                lastVetoReason = !queuedNonGlowPauseReasons.isEmpty
                    ? .queuedPause
                    : (delegate.lifecycleOwnerPauseIsHeld ? .ownerPause : .screenLocked)
            }
            if !superseding.isDisjoint(with: [.lock, .sleep]) {
                suspendedForRecovery = true
            }
            await shieldedAbort(reason.trigger, restore: superseding)
        } else if !Task.isCancelled, !(glowHeld || queue.contains(where: { $0.intent.isGlowPause })) {
            delegate.lifecycleTransitionToError(
                message: MacStrings.macos_capture_resume(reason.displayTrigger, error.localizedDescription),
                error: error,
                trigger: errorTrigger
            )
        }
    }

    private func vetoGlowClosedForSupersedingPauseIfNeeded(
        delegate: any CaptureLifecycleDelegate,
        trigger: String
    ) async -> Bool {
        let nonGlowPauses = queuedNonGlowPauseReasons
        guard let reasons = glowClosedSupersedingReasons(delegate: delegate) else { return false }
        if !nonGlowPauses.isEmpty {
            lastVetoReason = .queuedPause
        } else {
            lastVetoReason = delegate.lifecycleOwnerPauseIsHeld ? .ownerPause : .screenLocked
        }
        if !reasons.isDisjoint(with: [.lock, .sleep]) {
            suspendedForRecovery = true
        }
        await shieldedAbort(trigger, restore: reasons)
        return true
    }

    private func vetoResumeForGlowIfNeeded(trigger: String) async -> Bool {
        guard !Task.isCancelled,
              glowHeld || queue.contains(where: { $0.intent.isGlowPause }),
              !queue.contains(where: { $0.intent.isNonGlowPause }),
              !isScreenLocked(),
              delegate?.lifecycleOwnerPauseIsHeld != true else {
            return false
        }
        lastVetoReason = .glow
        suspendedForRecovery = false
        await shieldedAbort(trigger, restore: [.glow])
        return true
    }

    /// Ends a resume that a hold interrupted. The next unlock or wake picks capture up again. A lock
    /// or sleep during a recovery queues no pause, so if it is already over, nothing else would.
    private func abortForHold(
        _ reason: ResumeReason,
        restore: Set<PauseReason>?,
        delegate: any CaptureLifecycleDelegate
    ) async {
        lastVetoReason = delegate.lifecycleHoldIsOn && !delegate.lifecycleOwnerPauseIsHeld ? .screenLocked : .ownerPause
        suspendedForRecovery = true
        await shieldedAbort(reason.trigger, restore: restore)
        if reason == .recovery, !delegate.lifecycleHoldIsOn {
            scheduleUnlockResume()
        }
    }

    private func shieldedAbort(_ trigger: String, restore: Set<PauseReason>?) async {
        await Task { @MainActor [weak self] in
            await self?.delegate?.lifecycleAbortPreparedResume(restore: restore, trigger: trigger)
        }.value
    }

    private func resume(
        _ waiters: [CheckedContinuation<TransitionResult, Never>],
        with result: TransitionResult
    ) {
        for waiter in waiters {
            waiter.resume(returning: result)
        }
    }
}
