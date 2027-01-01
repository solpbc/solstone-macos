// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AVFAudio
import CoreMedia
import Foundation
import os
import SolstoneCore
@preconcurrency import ScreenCaptureKit

/// Information about a display for recording
public struct DisplayInfo: Sendable {
    public let displayID: CGDirectDisplayID
    public let width: Int
    public let height: Int
    public let bounds: CGRect  // Global screen coordinates

    public init(displayID: CGDirectDisplayID, width: Int, height: Int, bounds: CGRect) {
        self.displayID = displayID
        self.width = width
        self.height = height
        self.bounds = bounds
    }

    public init(from display: SCDisplay) {
        self.displayID = display.displayID
        self.width = display.width
        self.height = display.height
        // Get display bounds from CoreGraphics
        self.bounds = CGDisplayBounds(display.displayID)
    }
}

/// Only the ordinary capture path owns one of these. A recovered job shares
/// the remix queue, but its recording was interrupted before this launch.
final class LiveRecording: Sendable {
    private static let paths = OSAllocatedUnfairLock(initialState: [String: Int]())
    private let path: String

    init(_ directory: URL) {
        path = directory.standardizedFileURL.path
        Self.paths.withLock { $0[path, default: 0] += 1 }
    }

    deinit {
        Self.paths.withLock { paths in
            paths[path, default: 0] -= 1
            if paths[path] == 0 { paths[path] = nil }
        }
    }

    static func contains(_ directory: URL) -> Bool {
        let path = directory.standardizedFileURL.path
        return paths.withLock { $0[path] != nil }
    }
}

/// Result from finishing capture (used for background remix)
public struct SegmentCaptureResult: Sendable {
    public let segmentDirectory: URL
    public let timePrefix: String
    public let capturedDurationSeconds: Int?
    public let audioInputs: [AudioRemixerInput]
    public let silenceMusic: Bool
    public let micMetadataJSON: String?
    public let audioDiagnostics: AudioCaptureRecorder?
    public let audioOwnership: AudioNativeOwnership?
    fileprivate var liveRecording: LiveRecording?

    public init(segmentDirectory: URL, timePrefix: String, capturedDurationSeconds: Int?,
                audioInputs: [AudioRemixerInput], silenceMusic: Bool, micMetadataJSON: String?,
                audioDiagnostics: AudioCaptureRecorder? = nil, audioOwnership: AudioNativeOwnership? = nil) {
        self.segmentDirectory = segmentDirectory
        self.timePrefix = timePrefix
        self.capturedDurationSeconds = capturedDurationSeconds
        self.audioInputs = audioInputs
        self.silenceMusic = silenceMusic
        self.micMetadataJSON = micMetadataJSON
        self.audioDiagnostics = audioDiagnostics
        self.audioOwnership = audioOwnership
    }
}

@MainActor
public protocol SegmentScreenshotCapturing: AnyObject, Sendable {
    var onTerminalStop: (@MainActor () -> Void)? { get set }
    var onScreenStopped: (@MainActor () -> Void)? { get set }
    var onFrameDelivered: (@MainActor () -> Void)? { get set }
    /// The stream doesn't run until it gets a filter it can start on. `onWaitEnded` says it does.
    var isWaitingForFilter: Bool { get }
    var onWaitEnded: (@MainActor () -> Void)? { get set }
    var currentPreviewEpoch: (@Sendable () -> UInt64)? { get set }
    var shouldDeliverLatestFrame: (@MainActor @Sendable (Bool) -> Bool)? { get set }
    var onLatestFrame: (@MainActor @Sendable (CGImage, Int, UInt64) -> Void)? { get set }
    var siteFrameGate: SiteFrameGate? { get set }
    var isSiteRuleActive: Bool { get set }
    var hasStream: Bool { get }
    func reevaluateHeldFrames()
    func discardPendingSiteFrames()
    func start() async throws
    func stop() async
    func updateContentFilter(_ filter: SCContentFilter) async throws
    func finishWithTimeout(seconds: Double) async -> Result<(URL, Int), Error>?
}

public extension SegmentScreenshotCapturing {
    var onTerminalStop: (@MainActor () -> Void)? {
        get { nil }
        set {}
    }
    var onScreenStopped: (@MainActor () -> Void)? {
        get { nil }
        set {}
    }
    var onFrameDelivered: (@MainActor () -> Void)? {
        get { nil }
        set {}
    }
    var isWaitingForFilter: Bool {
        get { false }
    }
    var onWaitEnded: (@MainActor () -> Void)? {
        get { nil }
        set {}
    }
    var currentPreviewEpoch: (@Sendable () -> UInt64)? {
        get { nil }
        set {}
    }
    var shouldDeliverLatestFrame: (@MainActor @Sendable (Bool) -> Bool)? {
        get { nil }
        set {}
    }
    var onLatestFrame: (@MainActor @Sendable (CGImage, Int, UInt64) -> Void)? {
        get { nil }
        set {}
    }
    var siteFrameGate: SiteFrameGate? {
        get { nil }
        set {}
    }
    var isSiteRuleActive: Bool {
        get { false }
        set {}
    }
    var hasStream: Bool {
        get { false }
    }
    func reevaluateHeldFrames() {}
    func discardPendingSiteFrames() {}
}

public protocol SegmentAudioManaging: AnyObject, Sendable {
    func bindDiagnostics(_ recorder: AudioCaptureRecorder)
    func bindSystemAudioBudget(_ budget: AudioMediaBudget)
    func setSegmentStartTime(_ time: CMTime)
    func startSystemAudio() throws -> String
    func appendSystemAudio(_ sampleBuffer: CMSampleBuffer)
    func addMicrophone(_ device: AudioInputDevice) throws -> String
    func removeMicrophone(deviceUID: String)
    func deselectMicrophone(deviceUID: String)
    func hasMicrophone(deviceUID: String) -> Bool
    func activeMicrophoneUIDs() -> [String]
    func getMicMetadata() -> [[String: Any]]
    func finishAll() async -> [AudioRemixerInput]
    func acceptedAudioSpans() -> [String: [(Double, Double)]]
    func audioStatistics() -> [String: AudioWriterStatistics]
    func audioOwnership() -> AudioNativeOwnership?
    func prepareToFinishCapture() -> CMTime
    func prepareToFinishCapture(handoff: AudioRotationHandoff?) -> CMTime
    func bindRotationHandoff(_ handoff: AudioRotationHandoff)
}

public extension SegmentAudioManaging {
    func deselectMicrophone(deviceUID: String) { removeMicrophone(deviceUID: deviceUID) }
    func bindDiagnostics(_ recorder: AudioCaptureRecorder) {}
    func bindSystemAudioBudget(_ budget: AudioMediaBudget) {}
    func audioStatistics() -> [String: AudioWriterStatistics] { [:] }
    func acceptedAudioSpans() -> [String: [(Double, Double)]] { [:] }
    func audioOwnership() -> AudioNativeOwnership? { nil }
    func prepareToFinishCapture() -> CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }
    func prepareToFinishCapture(handoff: AudioRotationHandoff?) -> CMTime { prepareToFinishCapture() }
    func bindRotationHandoff(_ handoff: AudioRotationHandoff) {}
}

extension ScreenshotCapturer: SegmentScreenshotCapturing {}
extension PerSourceAudioManager: SegmentAudioManaging {}

/// Manages recording for a single 5-minute segment
/// Thread safety: Always accessed from MainActor context (via CaptureManager)
@MainActor
public final class SegmentWriter {
    private let liveRecording: LiveRecording

    public typealias ScreenshotCapturerFactory = @MainActor @Sendable (
        _ info: DisplayInfo,
        _ videoURL: URL,
        _ frameRate: Double,
        _ duration: Double?,
        _ contentFilter: SCContentFilter?,
        _ verbose: Bool,
        _ siteRuleLock: OSAllocatedUnfairLock<Bool>,
        _ appendsClosedLock: OSAllocatedUnfairLock<Bool>
    ) throws -> any SegmentScreenshotCapturing

    public typealias AudioManagerFactory = @Sendable (
        _ outputDirectory: URL,
        _ timePrefix: String,
        _ captureManager: MicrophoneCaptureManager?,
        _ verbose: Bool
    ) -> any SegmentAudioManaging

    /// The directory containing this segment's files (initially HHMMSS.incomplete)
    public let outputDirectory: URL

    /// The time prefix for file naming (e.g., "143022")
    public let timePrefix: String

    public var onTerminalStop: (@MainActor () -> Void)?
    public var onCaptureIssue: (@MainActor (String) -> Void)?
    public var onSegmentSetAside: (@MainActor (String) -> Void)?
    public var onScreenFailure: (@MainActor (ScreenFailureKind) -> Void)?
    public var onFrameDelivered: (@MainActor (CGDirectDisplayID) -> Void)?
    public var currentPreviewEpoch: (@Sendable () -> UInt64)?
    public var shouldDeliverLatestFrame: (@MainActor @Sendable (Bool) -> Bool)?
    public var onLatestFrame: (@MainActor @Sendable (CGImage, Int, UInt64) -> Void)?
    public var siteFrameGate: SiteFrameGate?
    private var intakeLog = IntakeIntervalLog()
    internal let siteRuleLock: OSAllocatedUnfairLock<Bool>
    internal let appendsClosedLock = OSAllocatedUnfairLock(initialState: false)
    public var isSiteRuleActive: Bool {
        get { siteRuleLock.withLock { $0 } }
        set {
            let changedToFalse = siteRuleLock.withLock { current -> Bool in
                let wasTrue = current
                current = newValue
                return wasTrue && !newValue
            }
            if changedToFalse {
                for capturer in liveCapturers {
                    capturer.discardPendingSiteFrames()
                }
            }
        }
    }

    public func reevaluateSiteFrames() {
        for capturer in liveCapturers {
            capturer.reevaluateHeldFrames()
        }
    }

    public func discardPendingSiteBuffers() {
        for capturer in liveCapturers {
            capturer.discardPendingSiteFrames()
        }
    }

    private var liveCapturers: [any SegmentScreenshotCapturing] = []
    private var screenshotCapturers: [CGDirectDisplayID: any SegmentScreenshotCapturing] = [:]
    private var audioManager: (any SegmentAudioManaging)?
    private var audioDiagnostics: AudioCaptureRecorder?
    private var systemAudioCaptureManager: SystemAudioCaptureManager?
    /// True when `.systemAudio` was requested for this segment and failed with a TCC permission error.
    public private(set) var systemAudioPermissionDenied = false
    /// True while a persistent `SystemAudioCaptureManager` callback is attached to this segment
    /// (either actively running or retained across a transient start failure for recovery).
    public var hasSystemAudioCallbackAttached: Bool { systemAudioCaptureManager != nil }
    private let verbose: Bool
    private let capturerStopTimeoutSeconds: TimeInterval
    private let audioFinishTimeoutSeconds: TimeInterval
    private let screenshotCapturerFactory: ScreenshotCapturerFactory
    private let audioManagerFactory: AudioManagerFactory

    /// When true, silence music-only portions of system audio during remix
    private let silenceMusic: Bool

    /// Time when capture actually started (for computing actual duration)
    private var captureStartHostTime: CMTime?

    /// Shared finish task so concurrent lifecycle paths close the segment exactly once.
    private var finishTask: Task<SegmentCaptureResult?, Never>?

    /// Set when this segment's audio goes to the next segment at rotation; the
    /// handoff happens in the finish, where the cutoff always was, and the shared
    /// system-audio destination then belongs to the handoff.
    private var pendingHandoff: AudioRotationHandoff?
    /// The rotation this segment continues from, set before `start`.
    private var rotationHandoff: AudioRotationHandoff?

    /// Segment duration in seconds (default 5 minutes, can be changed for debug mode)
    public static var segmentDuration: TimeInterval = 300

    /// Frame rate for video capture
    public static let frameRate: Double = 1.0

    /// Creates a new segment writer
    /// - Parameters:
    ///   - outputDirectory: Directory to write segment files to (with .incomplete suffix)
    ///   - timePrefix: Time prefix for file naming (e.g., "143022")
    ///   - silenceMusic: Silence music-only portions of system audio during remix
    ///   - verbose: Enable verbose logging
    public init(
        outputDirectory: URL,
        timePrefix: String,
        silenceMusic: Bool = true,
        verbose: Bool = false,
        capturerStopTimeoutSeconds: TimeInterval = 5,
        audioFinishTimeoutSeconds: TimeInterval = 10,
        screenshotCapturerFactory: @escaping ScreenshotCapturerFactory = SegmentWriter.defaultScreenshotCapturerFactory,
        audioManagerFactory: @escaping AudioManagerFactory = SegmentWriter.defaultAudioManagerFactory,
        siteRuleLock: OSAllocatedUnfairLock<Bool> = OSAllocatedUnfairLock(initialState: false)
    ) {
        liveRecording = LiveRecording(outputDirectory)
        self.outputDirectory = outputDirectory
        self.timePrefix = timePrefix
        self.silenceMusic = silenceMusic
        self.verbose = verbose
        self.capturerStopTimeoutSeconds = capturerStopTimeoutSeconds
        self.audioFinishTimeoutSeconds = audioFinishTimeoutSeconds
        self.screenshotCapturerFactory = screenshotCapturerFactory
        self.audioManagerFactory = audioManagerFactory
        self.siteRuleLock = siteRuleLock
    }

    internal var capturerStopTimeoutSecondsForTesting: TimeInterval { capturerStopTimeoutSeconds }

    internal var audioFinishTimeoutSecondsForTesting: TimeInterval { audioFinishTimeoutSeconds }

    public static let defaultScreenshotCapturerFactory: ScreenshotCapturerFactory = { info, videoURL, frameRate, duration, contentFilter, verbose, siteRuleLock, appendsClosedLock in
        guard let contentFilter else {
            throw SegmentError.missingContentFilter(displayID: info.displayID)
        }

        let capturer = try ScreenshotCapturer(
            displayID: info.displayID,
            videoURL: videoURL,
            width: info.width,
            height: info.height,
            frameRate: frameRate,
            duration: duration,
            contentFilter: contentFilter,
            verbose: verbose,
            siteRuleLock: siteRuleLock,
            appendsClosedLock: appendsClosedLock
        )
        capturer.onHealthFailure = {
            Logger.capture.error("ScreenshotCapturer: terminal capture failure for display \(info.displayID, privacy: .public), restart policy exhausted")
        }
        return capturer
    }

    public static let defaultAudioManagerFactory: AudioManagerFactory = { outputDirectory, timePrefix, captureManager, verbose in
        if let captureManager {
            return PerSourceAudioManager(
                outputDirectory: outputDirectory,
                timePrefix: timePrefix,
                captureManager: captureManager,
                verbose: verbose
            )
        }

        return PerSourceAudioManager(
            outputDirectory: outputDirectory,
            timePrefix: timePrefix,
            verbose: verbose
        )
    }

    /// Starts recording to this segment
    /// - Parameters:
    ///   - sources: Capture sources to record (.screen, .microphone, .systemAudio, or combinations)
    ///   - displayInfos: Information about displays to capture
    ///   - filters: Content filters keyed by display ID
    ///   - mics: Initial microphone devices to start recording (optional)
    ///   - micCaptureManager: Shared capture manager for persistent mic engines (optional)
    ///   - systemAudioCaptureManager: Shared capture manager for persistent Core Audio process tap (optional)
    @discardableResult
    public func start(
        sources: CaptureSources = .all,
        displayInfos: [DisplayInfo] = [],
        filters: [CGDirectDisplayID: SCContentFilter] = [:],
        mics: [AudioInputDevice] = [],
        micCaptureManager: MicrophoneCaptureManager? = nil,
        systemAudioCaptureManager: SystemAudioCaptureManager? = nil
    ) async throws -> CaptureSources {
        var constructedCapturers: [CGDirectDisplayID: any SegmentScreenshotCapturing] = [:]
        var successfulSources: CaptureSources = []
        var screenError: Error?
        var systemAudioError: Error?
        var micError: Error?
        var micAwaitingRecovery = false
        var systemAudioAwaitingRecovery = false
        // A rotated segment starts at the previous segment's cutoff, and the audio
        // held since then fills it. An implausibly old cutoff starts fresh instead.
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        let handoff = rotationHandoff.flatMap { handoff -> AudioRotationHandoff? in
            guard let cutoff = handoff.cutoff, cutoff <= now,
                  CMTimeSubtract(now, cutoff).seconds <= handoff.maximumHeldSeconds else { return nil }
            return handoff
        }
        let segmentStartTime = handoff?.cutoff ?? now
        captureStartHostTime = segmentStartTime

        let initialMics = micCaptureManager?.microphonesForStartup(fallback: mics) ?? mics
        var expected: [(id: String, kind: String)] = []
        if sources.contains(.systemAudio) { expected.append(("system", "system")) }
        if sources.contains(.microphone) {
            expected += initialMics.map { ($0.uid, "microphone") }
            if initialMics.isEmpty && micCaptureManager?.hasEmptySelection != true {
                expected.append(("microphone", "microphone"))
            }
        }
        let diagnostics = try AudioCaptureRecorder(directory: outputDirectory, timePrefix: timePrefix, expected: expected,
            onFirstFailure: { [weak self] in
                Task { @MainActor in self?.onCaptureIssue?(Self.audioHealthChanged) }
            })
        audioDiagnostics = diagnostics

        var manager: (any SegmentAudioManaging)?
        if sources.intersects(.audio) {
            manager = audioManagerFactory(outputDirectory, timePrefix, micCaptureManager, verbose)
            self.audioManager = manager
            manager?.bindDiagnostics(diagnostics)
            if let systemAudioCaptureManager { manager?.bindSystemAudioBudget(systemAudioCaptureManager.mediaBudget) }
            manager?.setSegmentStartTime(segmentStartTime)
            if let handoff { manager?.bindRotationHandoff(handoff) }
        } else {
            manager = nil
            self.audioManager = nil
        }

        var screenFailureToReport: ScreenFailureKind?

        // System audio subsystem (independent Core Audio Process Tap — starts before screen so
        // computer sound never waits on ScreenCaptureKit display setup)
        if sources.contains(.systemAudio), !isIntakeClosed {
            do {
                guard let manager else {
                    throw SegmentError.failedToCreateAudioOutput
                }
                _ = try manager.startSystemAudio()
                if let sysAudioManager = systemAudioCaptureManager {
                    self.systemAudioCaptureManager = sysAudioManager
                    // System audio held since the previous segment's cutoff goes first.
                    if let stream = handoff?.claim(AudioTrackType.systemSourceID),
                       stream.attach(sample: { [weak manager] buffer in manager?.appendSystemAudio(buffer) }) > 0 {
                        diagnostics.failure("system", stage: "handoff", error: NSError(domain: "SolstoneAudioHandoff", code: 1))
                    }
                    sysAudioManager.setCallback(onError: { diagnostics.failure("system", stage: "capture", error: $0) }) { [weak manager] buffer in
                        manager?.appendSystemAudio(buffer)
                    }
                    if handoff == nil {
                        sysAudioManager.reanchorTimeline()
                    }
                    try await sysAudioManager.start()
                    if sysAudioManager.hasPermissionDenial {
                        throw CoreAudioTapError.permissionDenied
                    }
                    if sysAudioManager.isRunning
                        && !sysAudioManager.hasUnresolvedInterruption
                        && !sysAudioManager.isRecoveringTransport {
                        diagnostics.started("system")
                        successfulSources.insert(.systemAudio)
                    } else if sysAudioManager.hasUnresolvedInterruption || sysAudioManager.isRecoveringTransport {
                        // Persistent tap is already in a session and mid-recovery or awaiting
                        // first valid audio / liveness rearm: keep the callback attached across
                        // rotation without falsely claiming .systemAudio is actively capturing.
                        systemAudioAwaitingRecovery = true
                    }
                } else {
                    let missingError = NSError(domain: "SolstoneAudioCapture", code: 2)
                    systemAudioError = missingError
                    diagnostics.failure("system", stage: "start", error: missingError)
                }
            } catch {
                systemAudioError = error
                diagnostics.failure("system", stage: "start", error: error)
                Logger.capture.error("System audio failed to start: \(error, privacy: .public)")
                if isPermissionError(error) || sources.subtracting([.systemAudio]).isEmpty {
                    if isPermissionError(error) {
                        systemAudioPermissionDenied = true
                    }
                    // Permission denied ends session admission, and a system-audio-only segment
                    // rolls back completely; drop the callback immediately.
                    self.systemAudioCaptureManager?.clearCallback()
                    self.systemAudioCaptureManager = nil
                }
                // On a transient (non-permission) start failure alongside mic/screen, keep the
                // callback and manager wired so health-check/rearm recovery delivers recovered
                // PCM into this segment's already-opened "system" writer and rotation handoff
                // stays intact.
            }
        }

        // Screen capture subsystem (visual screen only)
        if sources.contains(.screen), !isIntakeClosed {
            do {
                guard !displayInfos.isEmpty else { throw CaptureManager.CaptureError.noDisplaysAvailable }

                var anyDisplayStarted = false
                var displayStartFailed = false
                var firstMissingFilterError: SegmentError?
                var allFailuresAreMissingFilter = true
                for info in displayInfos {
                    var returnedCapturer: (any SegmentScreenshotCapturing)?
                    do {
                        let videoURL = outputDirectory.appendingPathComponent("\(timePrefix)_display_\(info.displayID)_screen.mp4")
                        let capturer = try screenshotCapturerFactory(
                            info,
                            videoURL,
                            Self.frameRate,
                            Self.segmentDuration,
                            filters[info.displayID],
                            verbose,
                            siteRuleLock,
                            appendsClosedLock
                        )
                        returnedCapturer = capturer
                        capturer.onTerminalStop = { [weak self] in
                            self?.onTerminalStop?()
                        }
                        capturer.onScreenStopped = { [weak self] in
                            self?.onScreenFailure?(.stopped)
                        }
                        capturer.onFrameDelivered = { [weak self] in
                            self?.onFrameDelivered?(info.displayID)
                        }
                        capturer.currentPreviewEpoch = currentPreviewEpoch
                        capturer.shouldDeliverLatestFrame = { [weak self] isIdle in
                            guard let self else { return false }
                            return self.shouldDeliverLatestFrame?(isIdle) ?? true
                        }
                        capturer.onLatestFrame = { [weak self] image, streamGen, epoch in
                            self?.onLatestFrame?(image, streamGen, epoch)
                        }
                        capturer.siteFrameGate = siteFrameGate
                        siteFrameGate?.intakeLog = intakeLog
                        liveCapturers.append(capturer)
                        let streamBegan: @MainActor () -> Void = { [intakeLog] in
                            intakeLog.beginDisplay(String(info.displayID), at: HostClock.seconds(ticks: mach_absolute_time()))
                        }
                        capturer.onWaitEnded = streamBegan
                        try await capturer.start()
                        if !capturer.isWaitingForFilter { streamBegan() }
                        constructedCapturers[info.displayID] = capturer
                        anyDisplayStarted = true
                    } catch {
                        if let returnedCapturer {
                            await returnedCapturer.stop()
                            allFailuresAreMissingFilter = false
                        } else if case SegmentError.missingContentFilter = error {
                            if firstMissingFilterError == nil {
                                firstMissingFilterError = error as? SegmentError
                            }
                        } else {
                            allFailuresAreMissingFilter = false
                        }
                        displayStartFailed = true
                        diagnostics.failure("screen_\(info.displayID)", stage: "start", error: error)
                        Logger.capture.error("ScreenshotCapturer for display \(info.displayID) failed to start: \(error, privacy: .public)")
                        let url = outputDirectory.appendingPathComponent("\(timePrefix)_display_\(info.displayID)_screen.mp4")
                        try? FileManager.default.removeItem(at: url)
                    }
                }
                screenshotCapturers = constructedCapturers

                if anyDisplayStarted {
                    successfulSources.insert(.screen)
                    if displayStartFailed {
                        screenFailureToReport = .couldNotStart
                    }
                } else {
                    if let firstMissingFilterError, allFailuresAreMissingFilter {
                        throw firstMissingFilterError
                    }
                    throw CaptureManager.CaptureError.noDisplaysAvailable
                }
            } catch {
                screenError = error
                Logger.capture.error("Failed to start screen capture subsystem: \(error, privacy: .public)")
                // Roll back only screen capturers; audio subsystems remain independent.
                for (displayID, capturer) in constructedCapturers {
                    capturer.discardPendingSiteFrames()
                    do {
                        try await withTimeout(seconds: 5) {
                            await capturer.stop()
                        }
                    } catch {
                        Logger.capture.warning("Failed to stop capturer during screen rollback for display \(displayID, privacy: .public): \(error, privacy: .public)")
                    }
                }
                constructedCapturers.removeAll()
                screenshotCapturers.removeAll()
                for info in displayInfos {
                    let url = outputDirectory.appendingPathComponent("\(timePrefix)_display_\(info.displayID)_screen.mp4")
                    try? FileManager.default.removeItem(at: url)
                }
                if sources.intersects(.audio) {
                    screenFailureToReport = .couldNotStart
                }
            }
        }

        // Microphone subsystem
        if sources.contains(.microphone), !isIntakeClosed {
            let currentMics = micCaptureManager?.microphonesForStartup(fallback: mics) ?? mics
            if currentMics.isEmpty && micCaptureManager?.hasEmptySelection != true {
                diagnostics.expect("microphone", kind: "microphone")
                diagnostics.failure("microphone", stage: "start", error: NSError(domain: "SolstoneAudioDevice", code: 2))
            }
            if let manager {
                var startedAnyMic = false
                var micStartFailed = false
                for device in currentMics {
                    do {
                        _ = try manager.addMicrophone(device)
                        diagnostics.started(device.uid)
                        startedAnyMic = true
                    } catch {
                        if error as? MicrophoneCaptureManager.SelectionError == .selectionChanged { continue }
                        diagnostics.failure(device.uid, stage: "start", error: error)
                        micStartFailed = true
                        Logger.capture.warning("Failed to start mic \(device.name, privacy: .public): \(error, privacy: .public)")
                    }
                }
                if startedAnyMic {
                    successfulSources.insert(.microphone)
                }
                // A selected microphone that failed to start is retried by recovery
                // into this segment; an audio-only segment with mic enabled still begins.
                micAwaitingRecovery = micStartFailed
            } else {
                micError = SegmentError.failedToCreateAudioOutput
            }
        }

        // Allow an empty start only when microphone is enabled (and no screen is requested) so
        // mic recovery or hot-plug can attach into the live segment, or when a persistent
        // system-audio-only session rotates while recovering / awaiting liveness rearm.
        // Never allow a failed initial system-audio-only segment to report success with zero started sources.
        let allowsEmptyAudioStartup = (sources.contains(.microphone)
            && sources.isSubset(of: .audio)
            && (micCaptureManager?.hasEmptySelection == true || micAwaitingRecovery))
            || (sources == [.systemAudio] && systemAudioAwaitingRecovery)
        if successfulSources.isEmpty && !isIntakeClosed && !allowsEmptyAudioStartup {
            if let manager {
                await rollbackStart(manager: manager, capturers: constructedCapturers)
            }
            try diagnostics.seal(failed: true)
            if let screenError {
                throw screenError
            }
            if let systemAudioError {
                throw systemAudioError
            }
            if let micError {
                throw micError
            }
            throw SegmentError.failedToCreateAudioOutput
        }

        if let failure = screenFailureToReport, !isIntakeClosed {
            onScreenFailure?(failure)
        }

        Logger.capture.info("Started segment (\(successfulSources.logDescription, privacy: .public)): \(self.outputDirectory.lastPathComponent, privacy: .public)")
        return successfulSources
    }

    // MARK: - Dynamic Microphone Management

    /// Add a microphone during recording (no segment rotation needed)
    /// - Parameter device: The audio input device to add
    public func addMicrophone(_ device: AudioInputDevice) throws {
        guard finishTask == nil, !isIntakeClosed else { throw SegmentError.segmentFinishing }
        guard let manager = audioManager else {
            throw SegmentError.failedToCreateAudioOutput
        }
        audioDiagnostics?.expect(device.uid, kind: "microphone")
        do {
            _ = try manager.addMicrophone(device)
            audioDiagnostics?.started(device.uid)
        } catch {
            if error as? MicrophoneCaptureManager.SelectionError == .selectionChanged { return }
            audioDiagnostics?.failure(device.uid, stage: "start", error: error)
            throw error
        }
    }

    /// Remove a microphone during recording (graceful stop)
    /// - Parameter deviceUID: The device UID to remove
    public func removeMicrophone(deviceUID: String) {
        audioManager?.removeMicrophone(deviceUID: deviceUID)
    }

    public func deselectMicrophone(deviceUID: String) {
        audioManager?.deselectMicrophone(deviceUID: deviceUID)
    }

    /// A running engine that stopped delivering is real loss: record it, then
    /// release the capture so reconciliation rebuilds it into the retained writer.
    /// Sent through `onCaptureIssue` when audio health changed; the owner-facing text
    /// is derived from current source health, not from this signal.
    public static let audioHealthChanged = "audio-health-changed"
    public func sourcesWithLoss() -> [String] { audioDiagnostics?.sourcesWithLoss() ?? [] }

    public func recordMicrophoneStall(deviceUID: String) {
        audioDiagnostics?.failure(deviceUID, stage: "stall", error: NSError(domain: "SolstoneAudioStall", code: 1))
        audioManager?.deselectMicrophone(deviceUID: deviceUID)
    }

    /// Check if a microphone is currently being recorded
    public func hasMicrophone(deviceUID: String) -> Bool {
        return audioManager?.hasMicrophone(deviceUID: deviceUID) ?? false
    }

    /// Get list of currently active microphone UIDs
    public func activeMicrophoneUIDs() -> [String] {
        return audioManager?.activeMicrophoneUIDs() ?? []
    }

    /// Updates the content filter for window exclusion (video only)
    /// Note: Computer sound is system-wide (self-exclusion only in CoreAudioProcessTapTransport)
    /// - Parameter filters: New content filters keyed by display ID
    public func updateContentFilter(_ filters: [CGDirectDisplayID: SCContentFilter]) async throws {
        try await Self.applyContentFilters(filters, to: screenshotCapturers)
    }

    /// Updates every capturer, then reports the first failure. A capturer with no filter here keeps
    /// the one it has, and its vouch stays true of that filter. While a segment is starting there
    /// are no capturers yet, so nothing has taken the filter.
    internal static func applyContentFilters(
        _ filters: [CGDirectDisplayID: SCContentFilter],
        to capturers: [CGDirectDisplayID: any SegmentScreenshotCapturing]
    ) async throws {
        guard !capturers.isEmpty else { throw CaptureFilterUpdateError.noRunningStream }
        var firstFailure: Error?
        for (displayID, capturer) in capturers {
            guard let filter = filters[displayID] else {
                let keyList = filters.keys.sorted().map(String.init).joined(separator: ",")
                Logger.capture.error("Missing SCContentFilter for display \(displayID, privacy: .public); available filter keys=[\(keyList, privacy: .public)]")
                continue
            }
            do {
                try await capturer.updateContentFilter(filter)
            } catch {
                firstFailure = firstFailure ?? error
            }
        }
        if let firstFailure { throw firstFailure }
    }

    /// Finishes capture and returns data for background remix
    /// Does NOT wait for remix - returns immediately after streams stop
    /// Use this for segment rotation to minimize gap between segments
    /// Stops audio admission now. Pause and stop call this before the slower finish,
    /// so nothing said after the owner paused reaches the segment.
    public func cutAudio() {
        guard pendingHandoff == nil else { return }
        systemAudioCaptureManager?.clearCallback()
        _ = audioManager?.prepareToFinishCapture()
    }

    /// A hold is on: nothing more goes into this segment, or is held for the next one, while its
    /// start or finish is still running. A display that starts later stops at once.
    public func closeIntake() {
        appendsClosedLock.withLock { $0 = true }
        pendingHandoff?.discard()
        pendingHandoff = nil
        cutAudio()
    }

    public var isIntakeClosed: Bool { appendsClosedLock.withLock { $0 } }

    /// Rotation: this segment's finish stops its audio at one cutoff and holds
    /// everything after it for the next segment. Call before `finishCapture`.
    public func handOffAudio(to handoff: AudioRotationHandoff) {
        guard pendingHandoff == nil, finishTask == nil, !isIntakeClosed else { return }
        pendingHandoff = handoff
    }

    /// Redirects system audio into the handoff first, then splits every source at the cutoff.
    private func performHandoff(_ handoff: AudioRotationHandoff) -> CMTime {
        let cutoff = CMClockGetTime(CMClockGetHostTimeClock())
        handoff.setCutoff(cutoff)
        if let system = systemAudioCaptureManager, let stream = handoff.stream(for: AudioTrackType.systemSourceID) {
            system.onCaptureError = nil
            system.onAudioBuffer = { stream.receive(sample: $0) }
            system.reanchorTimeline(after: cutoff, unless: { stream.hasPostCutoffAudio })
            // Undo only this redirect: a newer segment may already own the callback.
            let revision = system.audioCallbackRevision
            handoff.setRelease(for: AudioTrackType.systemSourceID) { [weak system] in system?.clearCallback(ifRevision: revision) }
        } else {
            systemAudioCaptureManager?.clearCallback()
        }
        let resolvedCutoff = audioManager?.prepareToFinishCapture(handoff: handoff) ?? cutoff
        handoff.setCutoff(resolvedCutoff)
        return handoff.cutoff ?? resolvedCutoff
    }

    /// Rotation: continue from the previous segment's cutoff. Call before `start`.
    public func continueAudio(from handoff: AudioRotationHandoff) {
        rotationHandoff = handoff
    }

    public func finishCapture() async -> SegmentCaptureResult? {
        appendsClosedLock.withLock { $0 = true }
        if let finishTask {
            return await finishTask.value
        }

        let task = Task { @MainActor in
            await self.performFinishCapture()
        }
        finishTask = task
        return await task.value
    }

    private func performFinishCapture() async -> SegmentCaptureResult? {

        // Stop all screenshot capturers first
        Logger.capture.info("Stopping \(self.liveCapturers.count, privacy: .public) screenshot capturer(s) for background remix...")
        for capturer in liveCapturers {
            do {
                try await withTimeout(seconds: capturerStopTimeoutSeconds) {
                    await capturer.stop()
                }
            } catch is TimeoutError {
                Logger.capture.warning("Timeout stopping capturer")
            } catch {
                Logger.capture.warning("Error stopping capturer: \(error, privacy: .public)")
            }
        }

        // Clear system audio callback (stream keeps running for next segment),
        // or, at a rotation, hand every source to the next segment.
        let captureCutoff: CMTime
        if let pendingHandoff {
            captureCutoff = performHandoff(pendingHandoff)
        } else {
            systemAudioCaptureManager?.clearCallback()
            captureCutoff = audioManager?.prepareToFinishCapture() ?? CMClockGetTime(CMClockGetHostTimeClock())
        }

        // Capture mic metadata BEFORE finishAll() clears the state
        let micMetadata = getMicMetadata()
        let micMetadataJSON: String?
        if !micMetadata.isEmpty {
            let metadata: [String: Any] = ["mics": micMetadata]
            if let data = try? JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys]),
               let jsonString = String(data: data, encoding: .utf8) {
                micMetadataJSON = jsonString
            } else {
                micMetadataJSON = nil
            }
        } else {
            micMetadataJSON = nil
        }

        // Finish audio writers (but don't remix - returns inputs for background remix)
        var audioInputs: [AudioRemixerInput] = []
        if let manager = audioManager {
            do {
                audioInputs = try await withTimeout(seconds: audioFinishTimeoutSeconds) {
                    await manager.finishAll()
                }
            } catch let error as TimeoutError {
                Logger.capture.warning("Timed out finishing audio writers; proceeding without audio inputs")
                audioDiagnostics?.finishFailure(error)
                audioInputs = []
            } catch {
                Logger.capture.warning("Failed to finish audio writers: \(error, privacy: .public)")
                audioDiagnostics?.finishFailure(error)
                audioInputs = []
            }
        }

        // Finish all screenshot capturers (video writers)
        if verbose { Logger.capture.debug("Finishing \(self.screenshotCapturers.count, privacy: .public) video output(s)...") }
        for (displayID, capturer) in screenshotCapturers {
            let result = await capturer.finishWithTimeout(seconds: 10)
            if let result {
                switch result {
                case let .success((url, frameCount)):
                    if self.verbose { Logger.capture.debug("Saved video for display \(displayID, privacy: .public): \(url.lastPathComponent, privacy: .public) (\(frameCount, privacy: .public) frames)") }
                case let .failure(error):
                    Logger.capture.warning("Error finishing video for display \(displayID, privacy: .public): \(error, privacy: .public)")
                }
            }
        }
        for capturer in liveCapturers where !screenshotCapturers.values.contains(where: { $0 === capturer }) {
            // A capturer that never became part of this segment (an abandoned or
            // failed start) gives back any frames it held in the shared gate.
            capturer.discardPendingSiteFrames()
            if capturer.hasStream {
                _ = await capturer.finishWithTimeout(seconds: 10)
            }
        }

        let capturedDurationSeconds: Int?
        if let startTime = captureStartHostTime {
            capturedDurationSeconds = clampedSegmentDurationSeconds(CMTimeSubtract(captureCutoff, startTime).seconds)
        } else {
            Logger.capture.warning("No capture start time recorded")
            capturedDurationSeconds = nil
        }

        for (id, statistics) in audioManager?.audioStatistics() ?? [:] { audioDiagnostics?.statistics(id, statistics) }
        do { try audioDiagnostics?.seal() }
        catch {
            Logger.capture.error("Segment \(self.outputDirectory.lastPathComponent, privacy: .public) audio metadata could not be saved and was set aside on this Mac at stage \(SegmentSetAsideStage.metadataSeal.rawValue, privacy: .public)")
            onSegmentSetAside?(SegmentSetAsideStage.metadataSeal.rawValue)
            await markIncompleteSegmentAsFailed(outputDirectory)
            return nil
        }
        for (id, spans) in audioManager?.acceptedAudioSpans() ?? [:] {
            for span in spans {
                intakeLog.acceptAudio(source: id, start: span.0, end: span.1)
            }
        }
        intakeLog.endAll(at: HostClock.seconds(ticks: mach_absolute_time()))
        intakeLog.write(into: outputDirectory, segmentSeconds: capturedDurationSeconds)
        siteFrameGate?.intakeLog = nil
        Logger.capture.info("Capture finished, queued for background remix: \(self.outputDirectory.lastPathComponent, privacy: .public)")

        var result = SegmentCaptureResult(
            segmentDirectory: outputDirectory,
            timePrefix: timePrefix,
            capturedDurationSeconds: capturedDurationSeconds,
            audioInputs: audioInputs,
            silenceMusic: silenceMusic,
            micMetadataJSON: micMetadataJSON,
            audioDiagnostics: audioDiagnostics,
            audioOwnership: audioManager?.audioOwnership()
        )
        result.liveRecording = liveRecording
        return result
    }

    /// Get mic metadata collected during this segment
    public func getMicMetadata() -> [[String: Any]] {
        return audioManager?.getMicMetadata() ?? []
    }

    private func rollbackStart(
        manager: any SegmentAudioManaging,
        capturers: [CGDirectDisplayID: any SegmentScreenshotCapturing]
    ) async {
        Logger.capture.warning("Rolling back partially started segment: \(self.outputDirectory.lastPathComponent, privacy: .public)")
        systemAudioCaptureManager?.clearCallback()

        for (displayID, capturer) in capturers {
            do {
                try await withTimeout(seconds: 5) {
                    await capturer.stop()
                }
            } catch {
                Logger.capture.warning("Failed to stop capturer during rollback for display \(displayID, privacy: .public): \(error, privacy: .public)")
            }
        }

        do {
            _ = try await withTimeout(seconds: 5) {
                await manager.finishAll()
            }
        } catch {
            Logger.capture.warning("Failed to finish audio writers during rollback: \(error, privacy: .public)")
        }

        screenshotCapturers.removeAll()
        audioManager = nil
        systemAudioCaptureManager = nil
        captureStartHostTime = nil
    }

    /// Errors that can occur during segment recording
    public enum SegmentError: Error, LocalizedError {
        case failedToCreateScreenshotCapturer(displayID: CGDirectDisplayID)
        case failedToCreateAudioOutput
        case segmentFinishing
        case missingContentFilter(displayID: CGDirectDisplayID)

        public var errorDescription: String? {
            switch self {
            case .failedToCreateScreenshotCapturer(let displayID):
                return MacStrings.macos_capture_screenshot("\(displayID)")
            case .failedToCreateAudioOutput:
                return MacStrings.macos_capture_audiooutput()
            case .segmentFinishing:
                return MacStrings.macos_capture_finishedaudio()
            case .missingContentFilter(let displayID):
                return MacStrings.macos_capture_filter("\(displayID)")
            }
        }
    }
}
