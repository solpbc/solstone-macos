// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CoreAudio
import CoreMedia
import Foundation
import os
import SolstoneCore

/// Manages persistent system audio capture via Core Audio Process Taps across segment rotations.
/// The tap stays running across segment boundaries — only the audio callback destination changes.
@MainActor
public final class SystemAudioCaptureManager {
    public typealias TapFactory = @MainActor (DispatchQueue, SystemAudioPermissionProvider) -> any SystemAudioTapControlling

    /// Remains alive across transport replacement and segment rotation.
    public let mediaBudget = AudioMediaBudget()
    /// Current audio callback - can be changed while tap is running.
    public var onAudioBuffer: ((CMSampleBuffer) -> Void)? {
        get { desiredAudioCallback }
        set {
            desiredAudioCallback = newValue
            streamOutput?.onAudioBuffer = newValue
            audioCallbackRevision &+= 1
        }
    }
    /// Changes with every destination change, so a caller can undo only its own.
    private(set) var audioCallbackRevision: UInt64 = 0
    private var desiredAudioCallback: ((CMSampleBuffer) -> Void)?
    public var onCaptureError: ((Error) -> Void)?
    /// Fired when TCC `kTCCServiceAudioCapture` is denied or revoked mid-session so the
    /// coordinator can refresh permission truth and reconcile the running session immediately.
    public var onPermissionRevoked: (@MainActor () -> Void)?

    private var transport: (any SystemAudioTapControlling)?
    private var streamOutput: SystemAudioStreamOutput?
    private var currentExclusions: SystemAudioExclusionPolicy = .empty
    private var appliedTransportExclusions: SystemAudioExclusionPolicy?
    private var exclusionSyncTask: Task<Void, Error>?
    private var exclusionSyncRevision: UInt64 = 0
    private var streamGeneration: Int = 0
    private var activeStreamID: UUID?
    private var isRecovering = false
    private var recoveryAttempts = 0
    private var sessionRequested = false
    private var interruptionRevision: UInt64 = 0
    private var unresolvedInterruption: Error?
    private var retiringTransports: [UUID: any SystemAudioTapControlling] = [:]
    private var pendingNativeOperations: [UUID: Int] = [:]
    private var cleanupTasks: [UUID: Task<Void, Error>] = [:]
    private var invalidateRestartListener: (() -> Void)?
    private var listenerRevision: UInt64 = 0
    private var resetRecoveryScheduled = false
    private var pendingServiceReset = false
    internal typealias RestartListenerFactory = @MainActor (@escaping @MainActor () -> Void) throws -> (() -> Void)
    private let restartListenerFactory: RestartListenerFactory
    private let permissionProvider: SystemAudioPermissionProvider
    private let operationTimeoutSeconds: Double
    private let verbose: Bool
    private let tapFactory: TapFactory
#if DEBUG || SOLSTONE_TEST_SUPPORT
    internal private(set) var _restartDecisionTraceForTesting: [String] = []
    internal var _restartParkHookForTesting: (@MainActor () async -> Void)?
    internal var _stopParkHookForTesting: (@MainActor () async -> Void)?
    internal var _ackParkHookForTesting: (@MainActor () async -> Void)?
    internal var _resetAdmissionParkHookForTesting: (@MainActor () async -> Void)?
    internal var _resetRecoveryScheduledForTesting: Bool { resetRecoveryScheduled }
    internal var _streamGenerationForTesting: Int { streamGeneration }
    internal var _currentExclusionsForTesting: SystemAudioExclusionPolicy { currentExclusions }
#endif

    /// Health check timer - monitors for missing audio buffers or mid-session permission revocation.
    private var healthCheckTimer: Timer?
    /// Serial so audio buffers reach the writer in the order the tap produced them.
    private let sampleQueue = DispatchQueue(label: "app.solstone.system-audio.samples", qos: .userInitiated)
    private let healthCheckInterval: TimeInterval = 30.0  // Check every 30 seconds
    private var consecutiveEmptyChecks: Int = 0
    private let maxEmptyChecks: Int = 2  // Restart after 2 consecutive empty checks (60s of no callbacks)

    public convenience init(
        verbose: Bool = false,
        permissionProvider: SystemAudioPermissionProvider = .live
    ) {
        self.init(
            verbose: verbose,
            permissionProvider: permissionProvider,
            tapFactory: { queue, provider in
                CoreAudioProcessTapTransport(sampleQueue: queue, permissionProvider: provider)
            }
        )
    }

    internal init(
        verbose: Bool = false,
        permissionProvider: SystemAudioPermissionProvider = .live,
        tapFactory: @escaping TapFactory,
        operationTimeoutSeconds: Double = 5,
        restartListenerFactory: @escaping RestartListenerFactory = SystemAudioCaptureManager.liveRestartListenerFactory
    ) {
        self.verbose = verbose
        self.permissionProvider = permissionProvider
        self.tapFactory = tapFactory
        self.operationTimeoutSeconds = operationTimeoutSeconds
        self.restartListenerFactory = restartListenerFactory
    }

    private static func liveRestartListenerFactory(_ onChange: @escaping @MainActor () -> Void) throws -> (() -> Void) {
        let listener = HALPropertyListener(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyServiceRestarted,
            onChange: onChange
        )
        guard listener.registrationStatus == noErr else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(listener.registrationStatus))
        }
        return { listener.invalidate() }
    }

    private func registerRestartListener() {
        invalidateRestartListener?(); invalidateRestartListener = nil
        listenerRevision &+= 1
        let revision = listenerRevision
        guard sessionRequested else { return }
        do {
            invalidateRestartListener = try restartListenerFactory { [weak self] in
                guard let self, self.sessionRequested, self.listenerRevision == revision else { return }
                self.handleServiceRestart()
            }
        } catch {
            onCaptureError?(error)
            Logger.audio.error("[SystemAudio] HAL restart observation unavailable: \(error, privacy: .public)")
        }
    }

    private func handleServiceRestart() {
        guard sessionRequested else { return }
        recordInterruption(NSError(domain: "SolstoneAudioTransport", code: 1))
        registerRestartListener()
        retireCurrentTransport()
        if !isRecovering { recoveryAttempts = 0 }
        pendingServiceReset = true
        scheduleResetRecovery()
    }

    private func scheduleResetRecovery() {
        guard sessionRequested, pendingServiceReset, !isRecovering, !resetRecoveryScheduled else { return }
        resetRecoveryScheduled = true
        let generation = streamGeneration
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.resetRecoveryScheduled = false
                self.scheduleResetRecovery()
            }
#if DEBUG || SOLSTONE_TEST_SUPPORT
            if let hook = self._resetAdmissionParkHookForTesting { await hook() }
#endif
            guard self.sessionRequested, self.streamGeneration == generation, self.pendingServiceReset else { return }
            self.pendingServiceReset = false
            await self.restartStream()
        }
    }

    private func recordInterruption(_ error: Error) {
        interruptionRevision &+= 1
        unresolvedInterruption = error
        onCaptureError?(error)
    }

    private func acknowledgeAudio(streamID: UUID, revision: UInt64) async -> Bool {
#if DEBUG || SOLSTONE_TEST_SUPPORT
        if let hook = _ackParkHookForTesting { await hook() }
#endif
        guard sessionRequested, activeStreamID == streamID, transport != nil,
              interruptionRevision == revision else { return false }
        unresolvedInterruption = nil
        recoveryAttempts = 0
        consecutiveEmptyChecks = 0
        return true
    }

    private func retireCurrentTransport() {
        exclusionSyncRevision &+= 1
        exclusionSyncTask?.cancel()
        exclusionSyncTask = nil
        appliedTransportExclusions = nil
        streamOutput?.onAudioBuffer = nil
        if let transport, let activeStreamID { retiringTransports[activeStreamID] = transport }
        transport = nil; streamOutput = nil; activeStreamID = nil
    }

    /// Retain ownership on unknown cleanup failure; never overlap a replacement.
    private func cleanupRetiredTransport(only: UUID? = nil) async throws {
        for (id, retired) in retiringTransports where only == nil || only == id {
            guard retiringTransports[id] === retired else { continue }
            let cleanup: Task<Void, Error>
            if let existing = cleanupTasks[id] { cleanup = existing }
            else {
                cleanup = Task { @MainActor in
                    defer { self.cleanupTasks.removeValue(forKey: id) }
                    try await retired.stopCapture()
                }
                cleanupTasks[id] = cleanup
            }
            try await withTimeout(seconds: operationTimeoutSeconds) { try await cleanup.value }
            guard pendingNativeOperations[id, default: 0] == 0 else {
                throw NSError(domain: "SolstoneAudioTransport", code: 2)
            }
            if retiringTransports[id] === retired { retiringTransports.removeValue(forKey: id) }
        }
    }

    private func startNativeTransport(
        _ transport: any SystemAudioTapControlling,
        id: UUID,
        exclusions: SystemAudioExclusionPolicy,
        output: SystemAudioStreamOutput
    ) async throws {
        pendingNativeOperations[id, default: 0] += 1
        defer { endNativeOperation(id) }
        try await transport.startCapture(
            exclusions: exclusions,
            mediaBudget: mediaBudget,
            onSampleBuffer: { [weak output] sampleBuffer in
                output?.deliverAudio(sampleBuffer)
            },
            onError: { [weak self] error in
                Task { @MainActor [weak self] in
                    if case CoreAudioTapError.mediaBudgetExhausted = error {
                        // Transient raw-stage backpressure drops only that buffer; report to
                        // segment diagnostics without tearing down the Core Audio tap.
                        self?.onCaptureError?(error)
                        return
                    }
                    await self?.handleStreamError(error, streamID: id)
                }
            }
        )
        if Task.isCancelled {
            try? await transport.stopCapture()
            throw CancellationError()
        }
    }

    private func endNativeOperation(_ id: UUID) {
        let remaining = pendingNativeOperations[id, default: 1] - 1
        if remaining == 0 { pendingNativeOperations.removeValue(forKey: id) }
        else { pendingNativeOperations[id] = remaining }
    }

    private func endSessionAdmission() {
        sessionRequested = false
        pendingServiceReset = false
        listenerRevision &+= 1
        invalidateRestartListener?(); invalidateRestartListener = nil
        stopHealthCheck()
    }

    /// Start the persistent Core Audio Process Tap system audio stream.
    public func start(exclusions: SystemAudioExclusionPolicy? = nil) async throws {
        if sessionRequested {
            if isRecovering || resetRecoveryScheduled {
                if let exclusions { currentExclusions = exclusions }
                return
            }
            if transport != nil {
                if let exclusions {
                    try await updateExclusions(exclusions)
                }
                return
            }
            if let exclusions { currentExclusions = exclusions }
            await restartStream()
            if hasPermissionDenial {
                throw CoreAudioTapError.permissionDenied
            }
            return
        }
        if let exclusions {
            currentExclusions = exclusions
        }
        streamGeneration += 1
        let gen = streamGeneration
        sessionRequested = true
        interruptionRevision &+= 1
        unresolvedInterruption = nil
        recoveryAttempts = 0
        let initialRevision = interruptionRevision
        registerRestartListener()
        startHealthCheck()
        do {
            try await cleanupRetiredTransport()
            let started = try await startStream(exclusions: currentExclusions, gen: gen, traceProceed: false)
            if !started, sessionRequested, streamGeneration == gen {
                await restartStream()
                if hasPermissionDenial {
                    throw CoreAudioTapError.permissionDenied
                }
            }
        } catch {
            if sessionRequested, streamGeneration == gen, interruptionRevision == initialRevision {
                recordInterruption(error)
                if isPermissionError(error) {
                    endSessionAdmission()
                    onPermissionRevoked?()
                }
            }
            throw error
        }
    }

    /// Internal transport start - used for initial start and restarts.
    private func startStream(exclusions: SystemAudioExclusionPolicy, gen: Int, traceProceed: Bool) async throws -> Bool {
        Logger.audio.info("[SystemAudio] Starting persistent Core Audio process tap...")

        let streamID = UUID()
        let revision = interruptionRevision
        let output = SystemAudioStreamOutput(verbose: verbose, onValidAudio: { [weak self] output in
            Task { @MainActor in
                let accepted = await self?.acknowledgeAudio(streamID: streamID, revision: revision) ?? false
                output.completeAudioAcknowledgement(accepted)
            }
        })

        guard streamGeneration == gen else {
            Logger.audio.info("[SystemAudio] restart suppressed - stream generation changed")
            appendRestartSuppressedTraceForTesting()
            return false
        }
        if traceProceed {
            appendRestartProceedTraceForTesting()
        }
        let newTransport = tapFactory(sampleQueue, permissionProvider)

        activeStreamID = streamID
        retiringTransports[streamID] = newTransport
        let appliedExclusions: SystemAudioExclusionPolicy
        do {
            try await withTimeout(seconds: operationTimeoutSeconds) {
                try await self.startNativeTransport(newTransport, id: streamID, exclusions: exclusions, output: output)
            }
            guard sessionRequested, streamGeneration == gen, activeStreamID == streamID,
                  interruptionRevision == revision else {
                appendRestartSuppressedTraceForTesting()
                retiringTransports[streamID] = newTransport
                try await cleanupRetiredTransport(only: streamID)
                return false
            }
            appliedExclusions = try await withTimeout(seconds: operationTimeoutSeconds) {
                try await self.applyLatestExclusions(to: newTransport, id: streamID, initial: exclusions, generation: gen, revision: revision)
            }
        } catch {
            if activeStreamID == streamID { activeStreamID = nil }
            retiringTransports[streamID] = newTransport
            do { try await cleanupRetiredTransport(only: streamID) }
            catch { Logger.audio.error("[SystemAudio] Uncommitted tap cleanup failed: \(error, privacy: .public)") }
            throw error
        }
        guard sessionRequested, streamGeneration == gen, activeStreamID == streamID,
              interruptionRevision == revision else {
            appendRestartSuppressedTraceForTesting()
            retiringTransports[streamID] = newTransport
            try await cleanupRetiredTransport(only: streamID)
            return false
        }

        self.streamOutput = output
        output.onAudioBuffer = desiredAudioCallback
        self.transport = newTransport
        self.appliedTransportExclusions = appliedExclusions
        pendingServiceReset = false
        retiringTransports.removeValue(forKey: streamID)
        consecutiveEmptyChecks = 0
        if currentExclusions != appliedExclusions {
            _ = ensureExclusionSyncTask()
        }

        Logger.audio.info("[SystemAudio] Started persistent Core Audio system audio capture successfully")
        return true
    }

    private func applyLatestExclusions(
        to transport: any SystemAudioTapControlling,
        id: UUID,
        initial: SystemAudioExclusionPolicy,
        generation: Int,
        revision: UInt64
    ) async throws -> SystemAudioExclusionPolicy {
        pendingNativeOperations[id, default: 0] += 1
        defer { endNativeOperation(id) }
        var applied = initial
        while currentExclusions != applied {
            let desired = currentExclusions
            try Task.checkCancellation()
            guard sessionRequested, streamGeneration == generation, interruptionRevision == revision else { throw CancellationError() }
            try await transport.updateExclusions(desired)
            applied = desired
        }
        try Task.checkCancellation()
        return applied
    }

    public func stop() async {
        streamGeneration += 1
        endSessionAdmission()
        retireCurrentTransport()
        onAudioBuffer = nil
        onCaptureError = nil
        unresolvedInterruption = nil
        do {
#if DEBUG || SOLSTONE_TEST_SUPPORT
            let hook = _stopParkHookForTesting
            try await withTimeout(seconds: operationTimeoutSeconds) {
                if let hook { await hook(); try Task.checkCancellation() }
                try await self.cleanupRetiredTransport()
            }
#else
            try await cleanupRetiredTransport()
#endif
        } catch {
            Logger.audio.warning("[SystemAudio] Error stopping tap: \(error, privacy: .public)")
        }
    }

    /// Seeds initial excluded-app policy before capture starts (e.g. during `CaptureManager.init`).
    public func seedExclusions(_ exclusions: SystemAudioExclusionPolicy) {
        currentExclusions = exclusions
    }

    /// True when the latest unresolved interruption was a TCC permission denial/revocation
    /// that ended session admission (`kTCCServiceAudioCapture`). Cleared on the next `start()`.
    public var hasPermissionDenial: Bool {
        !sessionRequested && unresolvedInterruption.map(isPermissionError) == true
    }

    /// Synchronously updates the desired excluded-app policy (so any immediate `start()` reads it
    /// with zero Task-ordering race) and coalesces any live fail-closed rebuild on a running tap.
    public func setDesiredExclusions(_ exclusions: SystemAudioExclusionPolicy) {
        currentExclusions = exclusions
        guard transport != nil, currentExclusions != appliedTransportExclusions else { return }
        _ = ensureExclusionSyncTask()
    }

    @discardableResult
    private func ensureExclusionSyncTask() -> Task<Void, Error> {
        if let existing = exclusionSyncTask {
            return existing
        }
        exclusionSyncRevision &+= 1
        let revision = exclusionSyncRevision
        let task = Task { @MainActor [weak self] in
            defer {
                if let self, self.exclusionSyncRevision == revision {
                    self.exclusionSyncTask = nil
                }
            }
            while let self, !Task.isCancelled {
                guard let transport = self.transport, let id = self.activeStreamID else { break }
                let target = self.currentExclusions
                guard target != self.appliedTransportExclusions else { break }
                do {
                    try await withTimeout(seconds: self.operationTimeoutSeconds) {
                        try await self.updateNativeExclusions(transport, id: id, exclusions: target)
                    }
                    if self.activeStreamID == id {
                        self.appliedTransportExclusions = target
                    }
                } catch {
                    // Fail closed: detach exclusionSyncTask before handleStreamError calls
                    // retireCurrentTransport() so retiring the failed tap does not cancel
                    // this task's own recovery restart.
                    if self.exclusionSyncRevision == revision {
                        self.exclusionSyncTask = nil
                    }
                    if self.activeStreamID == id {
                        await self.handleStreamError(error, streamID: id)
                    }
                    throw error
                }
            }
        }
        exclusionSyncTask = task
        return task
    }

    /// Updates the excluded-app policy (from `AppConfig.excludedApps`).
    /// Remembered even when stopped or recovering so the next start inherits it immediately.
    /// Serializes with any in-flight coalesced `setDesiredExclusions` task on the same transport.
    public func updateExclusions(_ exclusions: SystemAudioExclusionPolicy) async throws {
        currentExclusions = exclusions
        guard transport != nil else { return }
        while transport != nil {
            if exclusionSyncTask == nil, currentExclusions == appliedTransportExclusions {
                return
            }
            let task = ensureExclusionSyncTask()
            try await task.value
            if currentExclusions == appliedTransportExclusions {
                return
            }
        }
    }

    private func updateNativeExclusions(
        _ transport: any SystemAudioTapControlling,
        id: UUID,
        exclusions: SystemAudioExclusionPolicy
    ) async throws {
        pendingNativeOperations[id, default: 0] += 1
        defer { endNativeOperation(id) }
        try await transport.updateExclusions(exclusions)
        try Task.checkCancellation()
    }

    /// Clear the audio callback (called during segment rotation).
    public func clearCallback() {
        let hadCallback = onAudioBuffer != nil
        onAudioBuffer = nil
        onCaptureError = nil
        Logger.audio.info("[SystemAudio] Cleared callback (had callback: \(hadCallback, privacy: .public), tap running: \(self.isRunning, privacy: .public))")
    }

    /// Clears the callback only if it is still the one `revision` names.
    func clearCallback(ifRevision revision: UInt64) {
        guard audioCallbackRevision == revision else { return }
        clearCallback()
    }

    /// Wire up a new callback (called when new segment starts).
    public func setCallback(onError: ((Error) -> Void)? = nil, _ callback: @escaping (CMSampleBuffer) -> Void) {
        onAudioBuffer = callback
        onCaptureError = onError
        if let unresolvedInterruption { onError?(unresolvedInterruption) }
        Logger.audio.info("[SystemAudio] Wired callback to new segment (tap running: \(self.isRunning, privacy: .public))")
    }

    /// Check if capture transport is active.
    public var isRunning: Bool {
        transport != nil
    }

    /// True while the persistent tap is actively rebuilding or scheduled for HAL-reset recovery
    /// (including callback-absence rebuilds where `unresolvedInterruption` is still nil).
    public var isRecoveringTransport: Bool {
        sessionRequested && (isRecovering || resetRecoveryScheduled)
    }

    /// Re-anchors the transport's sample timeline when starting a fresh segment without a handoff.
    public func reanchorTimeline() {
        transport?.reanchorTimeline()
    }

    /// Schedules a post-cutoff boundary re-anchor across a rotation handoff so neither adjacent
    /// segment writer ever sees a backward PTS jump.
    public func reanchorTimeline(after cutoff: CMTime, unless skipIf: @escaping @Sendable () -> Bool) {
        transport?.reanchorTimeline(after: cutoff, unless: skipIf)
    }

    // MARK: - Error Handling

    private func handleStreamError(_ error: Error, streamID: UUID) async {
        guard sessionRequested, activeStreamID == streamID else { return }
        recordInterruption(error)
        retireCurrentTransport()
        if isPermissionError(error) {
            endSessionAdmission()
            try? await cleanupRetiredTransport(only: streamID)
            onPermissionRevoked?()
            return
        }
        await restartStream()
    }

    // MARK: - Health Check

    private func startHealthCheck() {
        stopHealthCheck()

        let timer = CaptureTimer.schedule(interval: healthCheckInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.performHealthCheck()
            }
        }
        timer.tolerance = 10.0
        healthCheckTimer = timer
        if verbose { Logger.audio.debug("[SystemAudio] Started health check timer (interval: \(Int(self.healthCheckInterval), privacy: .public)s)") }
    }

    private func stopHealthCheck() {
        healthCheckTimer?.invalidate()
        healthCheckTimer = nil
        consecutiveEmptyChecks = 0
    }

    private func performHealthCheck() async {
        guard sessionRequested, !isRecovering else { return }
        // Check TCC preflight first so mid-session revocation fails fast instead of looping on silence.
        if permissionProvider.readAuthorization() != .authorized {
            Logger.audio.notice("[SystemAudio] Health check detected kTCCServiceAudioCapture revocation; stopping tap")
            recordInterruption(CoreAudioTapError.permissionDenied)
            retireCurrentTransport()
            endSessionAdmission()
            try? await cleanupRetiredTransport()
            onPermissionRevoked?()
            return
        }
        guard let output = streamOutput, let currentTransport = transport else {
            await restartStream()
            return
        }
        if !currentTransport.isDeviceRunning {
            Logger.audio.notice("[SystemAudio] Health check detected stopped Core Audio tap IOContext; rebuilding tap")
            recordInterruption(CoreAudioTapError.startDeviceFailed(kAudioHardwareNotRunningError))
            retireCurrentTransport()
            await restartStream()
            return
        }

        let bufferCount = output.getAndResetBufferCount()
        if bufferCount == 0 {
            consecutiveEmptyChecks += 1
            Logger.audio.warning("[SystemAudio] Health check: No buffers received (consecutive: \(self.consecutiveEmptyChecks, privacy: .public)/\(self.maxEmptyChecks, privacy: .public))")

            if consecutiveEmptyChecks >= maxEmptyChecks {
                Logger.audio.notice("[SystemAudio] Callback absence; bounded fallback transport rebuild")
                await restartStream()
            }
        } else {
            if consecutiveEmptyChecks > 0 {
                Logger.audio.info("[SystemAudio] Health check: Buffers resumed (\(bufferCount, privacy: .public) received)")
            }
            consecutiveEmptyChecks = 0
        }
    }

    /// A recorded interruption that hasn't been resolved by a delivering tap.
    public var hasUnresolvedInterruption: Bool { sessionRequested && unresolvedInterruption != nil }

    /// The interruption outlasted its rebuild budget.
    public var needsRearm: Bool {
        sessionRequested && !isRecovering && !resetRecoveryScheduled &&
            recoveryAttempts >= 3 && unresolvedInterruption != nil
    }

    /// Rebuilds the transport once more for an unresolved interruption.
    public func rearm() {
        guard needsRearm else { return }
        let revision = interruptionRevision
        Logger.audio.notice("[SystemAudio] Interruption still unresolved; rebuilding Core Audio tap")
        Task { @MainActor [weak self] in
            guard let self, self.interruptionRevision == revision, self.unresolvedInterruption != nil,
                  self.recoveryAttempts >= 3 else { return }
            self.recoveryAttempts = 0
            await self.restartStream()
            if self.unresolvedInterruption != nil { self.recoveryAttempts = max(self.recoveryAttempts, 3) }
        }
    }

    private func restartStream() async {
        guard sessionRequested, !isRecovering, recoveryAttempts < 3 else { return }
        isRecovering = true
        defer { isRecovering = false; scheduleResetRecovery() }
        let gen = streamGeneration
        retireCurrentTransport()
        while sessionRequested, streamGeneration == gen, recoveryAttempts < 3 {
            recoveryAttempts += 1
            do {
                try await cleanupRetiredTransport()
                try await restartBackoff()
                guard sessionRequested, streamGeneration == gen else {
                    appendRestartSuppressedTraceForTesting(); return
                }
                if try await startStream(exclusions: currentExclusions, gen: gen, traceProceed: true) { return }
            } catch {
                guard sessionRequested, streamGeneration == gen else { appendRestartSuppressedTraceForTesting(); return }
                recordInterruption(error)
                Logger.audio.error("[SystemAudio] Recovery failed: \(error, privacy: .public)")
                if isPermissionError(error) {
                    endSessionAdmission()
                    onPermissionRevoked?()
                    return
                }
                if !retiringTransports.isEmpty { return }
            }
        }
    }

    private func restartBackoff() async throws {
#if DEBUG || SOLSTONE_TEST_SUPPORT
        if let hook = _restartParkHookForTesting {
            await hook()
            return
        }
#endif
        try await Task.sleep(nanoseconds: 500_000_000)
    }

    private func appendRestartSuppressedTraceForTesting() {
#if DEBUG || SOLSTONE_TEST_SUPPORT
        _restartDecisionTraceForTesting.append("restart suppressed - stream generation changed")
#endif
    }

    private func appendRestartProceedTraceForTesting() {
#if DEBUG || SOLSTONE_TEST_SUPPORT
        _restartDecisionTraceForTesting.append("restart proceeding")
#endif
    }

#if DEBUG || SOLSTONE_TEST_SUPPORT
    internal func _restartStreamForTesting() async {
        await restartStream()
    }

    internal func _handleStreamErrorForTesting(_ error: Error, from origin: UUID? = nil) async {
        guard let streamID = origin ?? activeStreamID else { return }
        await handleStreamError(error, streamID: streamID)
    }
    internal var _activeStreamIDForTesting: UUID? { activeStreamID }
    internal var _streamOutputForTesting: SystemAudioStreamOutput? { streamOutput }
    internal func _performHealthCheckForTesting() async { await performHealthCheck() }
#endif
}
