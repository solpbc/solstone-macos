// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AVFAudio
import CoreMedia
import Foundation
import os

/// Retained by finalization independently of the metadata recorder. A sealed
/// sidecar does not imply that AVAssetWriter has stopped owning its file.
public final class AudioNativeOwnership: Sendable {
    private let query: @Sendable () -> Bool
    public init(isQuiescent: @escaping @Sendable () -> Bool) { query = isQuiescent }
    public var isQuiescent: Bool { query() }
}

/// Manages individual audio writers per source
/// Handles dynamic microphone additions/removals during segment
/// Uses MicrophoneCaptureManager for persistent mic captures across segments
public final class PerSourceAudioManager: @unchecked Sendable {
    /// Active source writer (capture is managed by MicrophoneCaptureManager for mics)
    private struct SourceWriter: Sendable {
        let writer: SingleTrackAudioWriter
        var attached: Bool = true
        var legacyCapture: ExternalMicCapture?
    }

    private var sourceWriters: [String: SourceWriter] = [:]  // keyed by source ID
    private var finishingWriters: [String: SourceWriter] = [:]
    private var finishedAcceptedSpans: [String: [(Double, Double)]] = [:]
    private var finishCompleted = false
    private var micMetadata: [String: AudioInputDevice] = [:]  // keyed by device UID
    private let outputDirectory: URL
    private let timePrefix: String
    private var segmentStartTime: CMTime?
    private let verbose: Bool
    private let lock = NSLock()
    private let boundaryLock = NSLock()

    /// Shared capture manager for persistent mic captures
    private let captureManager: MicrophoneCaptureManager?
    private let startMicrophoneCapture: (@Sendable (AudioInputDevice) throws -> Void)?

    /// Microphone gain for legacy path (when captureManager is nil)
    private let gain: Float

    private var isFinishing = false
    private var admissionClosed = false
    private var boundaryCaptures: [String: (capture: ExternalMicCapture, cutoff: CMTime)] = [:]
    private var systemCutoff: CMTime?
    private var systemBudget = AudioMediaBudget()
    private var diagnostics: AudioCaptureRecorder?
    /// The rotation this segment continues from: its held audio for a source
    /// goes into that source's writer here before anything newer.
    private var rotationHandoff: AudioRotationHandoff?
    /// Sources this segment handed off, whose old writers wait for the cutoff to be covered.
    private var handedOffStreams: [String: AudioHandoffStream] = [:]
    /// Bound on that wait: about one capture buffer, so a quiet source never holds the rotation.
    static let cutoffCoverageTimeout: TimeInterval = 0.3

    public func bindRotationHandoff(_ handoff: AudioRotationHandoff) {
        lock.withLock { rotationHandoff = handoff }
    }

    public func bindDiagnostics(_ recorder: AudioCaptureRecorder) {
        lock.withLock { diagnostics = recorder }
    }
    public func bindSystemAudioBudget(_ budget: AudioMediaBudget) {
        lock.withLock {
            guard sourceWriters[AudioTrackType.systemSourceID] == nil else { return }
            systemBudget = budget
        }
    }

    public func acceptedAudioSpans() -> [String: [(Double, Double)]] {
        let (writers, completed) = lock.withLock {
            (sourceWriters.merging(finishingWriters) { _, finishing in finishing }, finishedAcceptedSpans)
        }
        var spans = completed
        for (id, source) in writers {
            let accepted = source.writer.acceptedSpansSnapshot()
            if !accepted.isEmpty { spans[id] = accepted }
        }
        return spans
    }

    public func audioStatistics() -> [String: AudioWriterStatistics] {
        let writers = lock.withLock { sourceWriters.merging(finishingWriters) { _, finishing in finishing } }
        return writers.mapValues { $0.writer.statisticsSnapshot }
    }

    public func audioOwnership() -> AudioNativeOwnership? {
        AudioNativeOwnership { [self] in lock.withLock { finishCompleted } }
    }

    /// Initialize with shared capture manager (preferred - keeps mics running across segments)
    public init(
        outputDirectory: URL,
        timePrefix: String,
        captureManager: MicrophoneCaptureManager,
        verbose: Bool = false,
        startMicrophoneCapture: (@Sendable (AudioInputDevice) throws -> Void)? = nil
    ) {
        self.outputDirectory = outputDirectory
        self.timePrefix = timePrefix
        self.captureManager = captureManager
        self.startMicrophoneCapture = startMicrophoneCapture ?? { try captureManager.startCapture(for: $0) }
        self.gain = 2.0  // Not used when captureManager is provided
        self.verbose = verbose
    }

    /// Initialize without shared capture manager (legacy - creates/destroys captures each segment)
    public init(
        outputDirectory: URL,
        timePrefix: String,
        gain: Float = 2.0,
        verbose: Bool = false
    ) {
        self.outputDirectory = outputDirectory
        self.timePrefix = timePrefix
        self.captureManager = nil
        self.startMicrophoneCapture = nil
        self.gain = gain
        self.verbose = verbose
    }

    /// Set segment start time (call when segment begins)
    public func setSegmentStartTime(_ time: CMTime) {
        lock.lock()
        defer { lock.unlock() }
        segmentStartTime = time
    }

    /// Start system audio writer
    /// - Returns: The source ID ("system")
    public func startSystemAudio() throws -> String {
        lock.lock()
        defer { lock.unlock() }
        guard !isFinishing, !admissionClosed else { throw SegmentWriter.SegmentError.segmentFinishing }

        let sourceID = AudioTrackType.systemSourceID
        try diagnostics?.admitSource(sourceID, kind: "system")

        guard sourceWriters[sourceID] == nil else {
            return sourceID
        }

        let url = makeURL(for: sourceID)
        let startTime = segmentStartTime ?? CMClockGetTime(CMClockGetHostTimeClock())

        let writer = try SingleTrackAudioWriter(
            url: url,
            trackType: .systemAudio,
            segmentStartTime: startTime,
            verbose: verbose,
            mediaBudget: systemBudget,
            onStatistics: { [diagnostics] in diagnostics?.statistics(sourceID, $0) }
        )

        sourceWriters[sourceID] = SourceWriter(writer: writer)
        Logger.audio.info("Started system audio writer: \(url.lastPathComponent, privacy: .public)")

        return sourceID
    }

    /// Append system audio sample buffer
    public func appendSystemAudio(_ sampleBuffer: CMSampleBuffer) {
        lock.lock()
        guard let source = sourceWriters[AudioTrackType.systemSourceID], !isFinishing, !admissionClosed else {
            lock.unlock()
            return
        }
        let writer = source.writer
        lock.unlock()

        writer.enqueueAudio(sampleBuffer)
    }

    /// Add a microphone mid-segment (can be called anytime)
    /// - Parameter device: The audio input device
    /// - Returns: The source ID (device UID)
    public func addMicrophone(_ device: AudioInputDevice) throws -> String {
        // Callers are main-actor serialized. The writer lock also gates every
        // system-audio buffer, so it is never held across a native engine start.
        lock.lock()
        guard !isFinishing, !admissionClosed else { lock.unlock(); throw SegmentWriter.SegmentError.segmentFinishing }

        let sourceID = device.uid
        if captureManager?.allowsCapture(deviceUID: sourceID) == false {
            lock.unlock(); throw MicrophoneCaptureManager.SelectionError.selectionChanged
        }
        diagnostics?.expect(sourceID, kind: "microphone")

        // Already exists
        if sourceWriters[sourceID]?.attached == true,
           captureManager == nil || captureManager?.getCapture(for: sourceID)?.isCapturing == true {
            lock.unlock(); return sourceID
        }

        let url = makeURL(for: sourceID)
        let startTime = segmentStartTime ?? CMClockGetTime(CMClockGetHostTimeClock())
        let existing = sourceWriters[sourceID]
        let mediaBudget = existing?.writer.mediaBudget ?? captureManager?.mediaBudget(for: sourceID) ?? AudioMediaBudget()
        let writer: SingleTrackAudioWriter
        do {
            try diagnostics?.admitSource(sourceID, kind: "microphone")
            writer = try existing?.writer ?? SingleTrackAudioWriter(
                url: url,
                trackType: .microphone(name: device.name, deviceUID: device.uid),
                segmentStartTime: startTime,
                verbose: verbose,
                mediaBudget: mediaBudget,
                onStatistics: { [diagnostics] in diagnostics?.statistics(sourceID, $0) }
            )
        } catch { lock.unlock(); throw error }
        lock.unlock()

        do {
            var legacyCapture: ExternalMicCapture?
            // Use shared capture manager if available (keeps engine running across segments)
            if let captureManager = captureManager {
                // Start capture if not already running
                try startMicrophoneCapture?(device)
                lock.lock()
                defer { lock.unlock() }
                guard !isFinishing, !admissionClosed else { throw SegmentWriter.SegmentError.segmentFinishing }
                guard captureManager.allowsCapture(deviceUID: sourceID) else {
                    throw MicrophoneCaptureManager.SelectionError.selectionChanged
                }

                // Audio held since the previous segment's cutoff goes first, then
                // the capture delivers to this segment's writer directly.
                if let stream = rotationHandoff?.claim(sourceID) {
                    let lost = stream.attach(pcm: { [weak writer] buffer, time in
                        writer?.enqueuePCMBuffer(buffer, presentationTime: time)
                    })
                    if lost > 0 { diagnostics?.failure(sourceID, stage: "handoff", error: NSError(domain: "SolstoneAudioHandoff", code: 1)) }
                }
                // Wire callback to this segment's writer
                captureManager.setQueuedCallback(for: device.uid, callback: { [weak writer] buffer, time in
                    writer?.enqueuePCMBuffer(buffer, presentationTime: time)
                }, onError: { [weak writer] in writer?.reportCaptureFailure($0) })
                Logger.audio.info("Wired mic callback: \(device.name, privacy: .public)")
                sourceWriters[sourceID] = SourceWriter(writer: writer, legacyCapture: nil)
                micMetadata[sourceID] = device
                diagnostics?.started(sourceID)
            } else {
                // Legacy path: create capture per segment
                let capture = ExternalMicCapture(device: device, gain: gain, verbose: verbose)
                capture.useMediaBudget(mediaBudget)
                capture.setQueuedCallbacks(audio: { [weak writer] buffer, time in
                    writer?.enqueuePCMBuffer(buffer, presentationTime: time)
                }, error: { [weak writer] in writer?.reportCaptureFailure($0) },
                    rawError: { [weak writer] in writer?.reportCaptureFailure($0) }, admissionGate: nil)
                try capture.start()
                legacyCapture = capture
                Logger.audio.info("Started mic capture (legacy): \(device.name, privacy: .public)")
                lock.lock()
                defer { lock.unlock() }
                sourceWriters[sourceID] = SourceWriter(writer: writer, legacyCapture: legacyCapture)
                micMetadata[sourceID] = device
                diagnostics?.started(sourceID)
            }
        } catch {
            if existing == nil { try? FileManager.default.removeItem(at: url) }
            throw error
        }

        return sourceID
    }

    /// Remove a microphone mid-segment (graceful stop)
    /// Keep the writer until segment finish so a rejoin cannot replace prior audio.
    /// Called when a mic is disconnected during recording
    public func removeMicrophone(deviceUID: String) {
        detachMicrophone(deviceUID: deviceUID, disconnected: true)
    }

    public func deselectMicrophone(deviceUID: String) {
        detachMicrophone(deviceUID: deviceUID, disconnected: false)
    }

    private func detachMicrophone(deviceUID: String, disconnected: Bool) {
        lock.lock()
        guard var source = sourceWriters[deviceUID], source.attached, !isFinishing else {
            lock.unlock()
            return
        }

        source.attached = false
        sourceWriters[deviceUID] = source
        if disconnected {
            diagnostics?.failure(deviceUID, stage: "disconnect", error: NSError(domain: "SolstoneAudioDevice", code: 1))
        }

        lock.unlock()

        // Clear callback and stop capture (device is disconnected)
        if let captureManager = captureManager {
            captureManager.setCallback(for: deviceUID, callback: nil)
            captureManager.stopCapture(deviceUID: deviceUID)
        }
        source.legacyCapture?.stop()
    }

    /// Check if a microphone is currently being recorded
    public func hasMicrophone(deviceUID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return sourceWriters[deviceUID]?.attached == true && !isFinishing
    }

    /// Get list of currently active microphone UIDs
    public func activeMicrophoneUIDs() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return sourceWriters.compactMap { key, source in
            key != AudioTrackType.systemSourceID && source.attached && !isFinishing ? key : nil
        }
    }

    /// Finish all writers and return their inputs for remix
    /// Note: Mic captures are NOT stopped here - they persist across segments
    /// - Returns: Array of remix inputs with timing info
    public func finishAll() async -> [AudioRemixerInput] {
        _ = prepareToFinishCapture()
        guard let writers = takeWritersForFinish() else { return [] }

        // Clear all mic callbacks (engines keep running, just no destination)
        // This prevents audio from being written to the old segment's writers
        let boundaries = lock.withLock { boundaryCaptures }
        let systemBoundary = lock.withLock { systemCutoff }
        let handedOff = lock.withLock { handedOffStreams }
        // Completion is segment/source-specific. Shared-budget old owners do
        // not gate this writer, and one held writer cannot delay healthy peers.
        var inputs = await withTaskGroup(of: AudioRemixerInput.self) { group in
            for (id, source) in writers {
                let boundary = boundaries[id]
                group.addTask {
                    // A handed-off source first receives its part of the buffer that straddles the cutoff.
                    await handedOff[id]?.waitUntilCutoffCovered(timeout: Self.cutoffCoverageTimeout)
                    await boundary?.capture.drainConversion()
                    source.legacyCapture?.stop()
                    let cutoff = source.attached ? (id == AudioTrackType.systemSourceID ? systemBoundary : boundary?.cutoff) : nil
                    let timingInfo = await source.writer.finish(captureCutoff: cutoff)
                    return AudioRemixerInput(url: source.writer.url, timingInfo: timingInfo)
                }
            }
            var results: [AudioRemixerInput] = []
            for await result in group { results.append(result) }
            return results
        }

        // Sort by source ID to ensure consistent track order
        // System audio first, then mics alphabetically by UID
        inputs.sort { a, b in
            let aIsSystem = a.timingInfo.trackType.sourceID == AudioTrackType.systemSourceID
            let bIsSystem = b.timingInfo.trackType.sourceID == AudioTrackType.systemSourceID

            if aIsSystem && !bIsSystem { return true }
            if !aIsSystem && bIsSystem { return false }
            return a.timingInfo.trackType.sourceID < b.timingInfo.trackType.sourceID
        }

        var completedSpans: [String: [(Double, Double)]] = [:]
        for (id, source) in writers {
            let accepted = source.writer.acceptedSpansSnapshot()
            if !accepted.isEmpty { completedSpans[id] = accepted }
        }

        clearState(acceptedSpans: completedSpans)

        // A healthy source that produced no audio left no file and has nothing to
        // remix. A file that exists without accepted audio still goes on, honestly.
        return inputs.filter { $0.timingInfo.hasAudio || FileManager.default.fileExists(atPath: $0.url.path) }
    }

    @discardableResult
    public func prepareToFinishCapture() -> CMTime {
        prepareToFinishCapture(handoff: nil)
    }

    /// Closes admission at one cutoff. With a handoff, the cutoff is taken first
    /// and each source's later audio is split at it: what was captured before it
    /// still reaches this segment's writer, and the rest is held for the next.
    @discardableResult
    public func prepareToFinishCapture(handoff: AudioRotationHandoff?) -> CMTime {
        boundaryLock.withLock {
        let shouldDetach = lock.withLock { () -> Bool in
            guard !admissionClosed else { return false }
            admissionClosed = true
            return true
        }
        guard shouldDetach else { return lock.withLock { systemCutoff ?? CMClockGetTime(CMClockGetHostTimeClock()) } }
        var handoffCutoff: CMTime?
        if let handoff {
            handoff.setCutoff(CMClockGetTime(CMClockGetHostTimeClock()))
            if let cutoff = handoff.cutoff {
                handoffCutoff = cutoff
                let writers = lock.withLock { sourceWriters.filter { $0.value.attached }.mapValues(\.writer) }
                for (id, writer) in writers {
                    guard let stream = handoff.stream(for: id) else { continue }
                    lock.withLock { handedOffStreams[id] = stream }
                    if id == AudioTrackType.systemSourceID {
                        stream.setPredecessor(cutoff: cutoff, sample: { [weak writer] in _ = writer?.enqueueAudio($0) })
                    } else {
                        stream.setPredecessor(cutoff: cutoff, pcm: { [weak writer] in writer?.enqueuePCMBuffer($0, presentationTime: $1) })
                    }
                }
            }
        }
        var boundaries = captureManager?.detachForBoundary(handoff: handoff) ?? [:]
        let legacy = lock.withLock { sourceWriters.compactMapValues(\.legacyCapture) }
        for (id, capture) in legacy { boundaries[id] = (capture, capture.detachForBoundary()) }
        let cutoff = handoffCutoff ?? CMClockGetTime(CMClockGetHostTimeClock())
        // Every source of a handed-off segment ends at the one cutoff.
        if handoffCutoff != nil { boundaries = boundaries.mapValues { ($0.capture, cutoff) } }
        lock.withLock { boundaryCaptures = boundaries; systemCutoff = cutoff }
        return cutoff
        }
    }

    private func takeWritersForFinish() -> [String: SourceWriter]? {
        lock.lock()
        defer { lock.unlock() }
        guard !isFinishing else { return nil }
        isFinishing = true
        let writers = sourceWriters
        finishingWriters = writers
        sourceWriters.removeAll()
        return writers
    }

    /// Clear all state after finishAll (thread-safe helper for async context)
    private func clearState(acceptedSpans: [String: [(Double, Double)]]) {
        lock.lock()
        finishedAcceptedSpans = acceptedSpans
        sourceWriters.removeAll()
        finishingWriters.removeAll()
        boundaryCaptures.removeAll()
        handedOffStreams.removeAll()
        finishCompleted = true
        micMetadata.removeAll()
        lock.unlock()
    }

    /// Get metadata for all mics that were active during this segment
    /// Returns array of mic metadata dictionaries suitable for JSON serialization
    public func getMicMetadata() -> [[String: Any]] {
        lock.lock()
        let mics = Array(micMetadata.values)
        lock.unlock()
        return mics.map { $0.toMetadata() }
    }

    // MARK: - Private

    private func makeURL(for sourceID: String) -> URL {
        // Sanitize sourceID for filename (replace special chars)
        let safeID = sourceID.replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "/", with: "_")
        let filename = "\(timePrefix)_audio_\(safeID).m4a"
        return outputDirectory.appendingPathComponent(filename)
    }

#if DEBUG || SOLSTONE_TEST_SUPPORT
    internal func _sourceWriterForTesting(_ sourceID: String) -> SingleTrackAudioWriter? {
        lock.withLock { sourceWriters[sourceID]?.writer }
    }
    /// Test-only: inject a pre-built source writer + device metadata directly into
    /// segment state, bypassing addMicrophone's hardware capture. Excluded from shipping builds.
    internal func _addSourceWriterForTesting(_ writer: SingleTrackAudioWriter, device: AudioInputDevice) {
        lock.lock()
        sourceWriters[device.uid] = SourceWriter(writer: writer)
        micMetadata[device.uid] = device
        lock.unlock()
    }
#endif
}
