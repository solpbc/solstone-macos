// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CoreAudio
import Foundation
import os
import SolstoneCore
@preconcurrency import ScreenCaptureKit

@MainActor
public protocol CaptureSegmentWriting: AnyObject, Sendable {
    var outputDirectory: URL { get }

    @discardableResult
    func start(
        sources: CaptureSources,
        displayInfos: [DisplayInfo],
        filters: [CGDirectDisplayID: SCContentFilter],
        mics: [AudioInputDevice],
        micCaptureManager: MicrophoneCaptureManager?,
        systemAudioCaptureManager: SystemAudioCaptureManager?
    ) async throws -> CaptureSources
    func finishCapture() async -> SegmentCaptureResult?
    func updateContentFilter(_ filters: [CGDirectDisplayID: SCContentFilter]) async throws
    func addMicrophone(_ device: AudioInputDevice) throws
    func removeMicrophone(deviceUID: String)
    func deselectMicrophone(deviceUID: String)
    func hasMicrophone(deviceUID: String) -> Bool
    func activeMicrophoneUIDs() -> [String]
    func recordMicrophoneStall(deviceUID: String)
    func sourcesWithLoss() -> [String]
    func cutAudio()
    func closeIntake()
    var isIntakeClosed: Bool { get }
    var systemAudioPermissionDenied: Bool { get }
    var hasSystemAudioCallbackAttached: Bool { get }
    func handOffAudio(to handoff: AudioRotationHandoff)
    func continueAudio(from handoff: AudioRotationHandoff)
    var onTerminalStop: (@MainActor () -> Void)? { get set }
    var onCaptureIssue: (@MainActor (String) -> Void)? { get set }
    var onSegmentSetAside: (@MainActor (String) -> Void)? { get set }
    var onScreenFailure: (@MainActor (ScreenFailureKind) -> Void)? { get set }
    var onFrameDelivered: (@MainActor (CGDirectDisplayID) -> Void)? { get set }
    var currentPreviewEpoch: (@Sendable () -> UInt64)? { get set }
    var shouldDeliverLatestFrame: (@MainActor @Sendable (Bool) -> Bool)? { get set }
    var onLatestFrame: (@MainActor @Sendable (CGImage, Int, UInt64) -> Void)? { get set }
    var siteFrameGate: SiteFrameGate? { get set }
    var isSiteRuleActive: Bool { get set }
    func reevaluateSiteFrames()
    func discardPendingSiteBuffers()
}

public extension CaptureSegmentWriting {
    var systemAudioPermissionDenied: Bool { false }
    var hasSystemAudioCallbackAttached: Bool { false }
    var siteFrameGate: SiteFrameGate? {
        get { nil }
        set {}
    }
    var isSiteRuleActive: Bool {
        get { false }
        set {}
    }
    func reevaluateSiteFrames() {}
    func discardPendingSiteBuffers() {}
    func deselectMicrophone(deviceUID: String) { removeMicrophone(deviceUID: deviceUID) }
    func recordMicrophoneStall(deviceUID: String) { deselectMicrophone(deviceUID: deviceUID) }
    func sourcesWithLoss() -> [String] { [] }
    func cutAudio() {}
    func handOffAudio(to handoff: AudioRotationHandoff) {}
    func continueAudio(from handoff: AudioRotationHandoff) {}
    var onCaptureIssue: (@MainActor (String) -> Void)? {
        get { nil }
        set {}
    }
    var onTerminalStop: (@MainActor () -> Void)? {
        get { nil }
        set {}
    }
    var onScreenFailure: (@MainActor (ScreenFailureKind) -> Void)? {
        get { nil }
        set {}
    }
    var onFrameDelivered: (@MainActor (CGDirectDisplayID) -> Void)? {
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
}

extension SegmentWriter: CaptureSegmentWriting {}

/// Manages continuous recording with segment rotation
/// Thread safety: All access is isolated to MainActor
@MainActor
public final class CaptureManager {
    public typealias SegmentFactory = @MainActor @Sendable (
        _ outputDirectory: URL,
        _ timePrefix: String,
        _ silenceMusic: Bool,
        _ verbose: Bool
    ) -> any CaptureSegmentWriting

    /// Current state of the capture manager
    enum State: Equatable, Sendable {
        case idle
        case recording
        case paused(reasons: Set<PauseReason>)
        case error(String)

        /// Check if state matches a case (ignoring associated values)
        var isIdle: Bool {
            if case .idle = self { return true }
            return false
        }

        var isRecording: Bool {
            if case .recording = self { return true }
            return false
        }

        var isPaused: Bool {
            if case .paused = self { return true }
            return false
        }

        var pausedReasons: Set<PauseReason> {
            if case .paused(let reasons) = self { return reasons }
            return []
        }

        var isError: Bool {
            if case .error = self { return true }
            return false
        }

        var label: String {
            switch self {
            case .idle: return "idle"
            case .recording: return "recording"
            case .paused: return "paused"
            case .error: return "error"
            }
        }
    }

    // MARK: - Properties

    private let storageManager: StorageManager
    private var currentSegment: (any CaptureSegmentWriting)? {
        didSet { updateSiteSamplerDemand() }
    }

    /// Called with a segment's `.incomplete` directory as its capture ends, before it is finished,
    /// so desktop activity for its interval is written into it. A discarded segment is not offered.
    var onSegmentCaptureEnding: (@MainActor (URL) -> Void)?

    /// A capture segment is open, or ending, and will be offered through `onSegmentCaptureEnding`.
    var hasOpenSegment: Bool { currentSegment != nil }
    #if DEBUG || SOLSTONE_TEST_SUPPORT
    internal var beforeResumeNativeStartForTesting: (@MainActor () async throws -> Void)?
    internal var afterSegmentDirectoryCreatedForTesting: (@MainActor () async throws -> Void)?
    #endif
    private var segmentTimer: Timer?
    private var segmentTimerRevision: UInt64 = 0
    private var heartbeatTimer: Timer?
    private var heartbeatTimerRevision: UInt64 = 0
    private var livenessTimer: Timer?
    static let livenessInterval: TimeInterval = 5
    /// How long display notifications must stay quiet before the display set is re-read.
    internal var displayChangeSettleDelay: Duration = .seconds(2)
    private var pendingDisplayChange: Task<Void, Never>?
    /// A running microphone engine with no tap buffer for this long has stalled.
    static let microphoneStallSeconds: TimeInterval = 5
    private var segmentStartGeneration = 0
    private var displays: [SCDisplay] = []
    private var filtersByDisplayID: [CGDirectDisplayID: SCContentFilter] = [:]
    private let verbose: Bool
    internal let lifecycleManager: CaptureLifecycleManager
    private let windowExclusionManager: WindowExclusionManager
    private var streamReadyTask: Task<Void, Never>?
    private let segmentFactory: SegmentFactory
    private let recoveryCoordinator: IncompleteSegmentRecoveryCoordinator
    private let finalizer: any SegmentFinalizing
    private let rotationTimeoutSeconds: TimeInterval
    private let captureZoneSource: CaptureZoneSource
    private var now: @Sendable () -> Date
    internal var siteNowSeconds: @Sendable () -> TimeInterval
    // Test-only bypass for fake segment factories without ScreenCaptureKit display state; defaults false.
    private let allowsEmptyDisplayConfigurationForTesting: Bool

    /// Persistent mic capture manager - keeps native AUHAL captures alive across segment rotations
    /// This prevents audio playback interference during rotation
    private let micCaptureManager: MicrophoneCaptureManager
    /// The one place that decides when a stopped audio source is tried again.
    private(set) internal var audioRecovery = AudioRecoveryManager()
    static let systemAudioSourceID = "system"

    /// Persistent system audio capture manager - keeps Core Audio Process Tap alive across segment rotations
    private let systemAudioCaptureManager: SystemAudioCaptureManager

    /// Closure to check if music silencing is enabled
    private let silenceMusic: @Sendable () -> Bool

    /// UIDs of microphones to exclude from recording (disabled mics)
    private var disabledMicUIDs: Set<String> = []
    private var enabledMicUIDs: Set<String> = []
    private var hasLiveMicrophoneSelection = false
    /// Last logged admission of each selected microphone, so only changes are logged.
    private var microphoneAdmissionNotes: [String: String] = [:]
    internal var microphoneSelectionProvider: (@MainActor () -> (disabled: Set<String>, enabled: Set<String>))?
    internal var microphoneChoiceProvider: (@MainActor (String) -> MicrophoneChoice?)?

    public private(set) var activeSources: CaptureSources = [] {
        didSet {
            if oldValue.contains(.screen) != activeSources.contains(.screen) {
                onScreenActiveSourcesChanged?(activeSources.contains(.screen))
            }
        }
    }
    public var onScreenActiveSourcesChanged: (@MainActor (Bool) -> Void)?
    internal private(set) var sessionSources: CaptureSources = [] {
        didSet { updateSiteSamplerDemand() }
    }
    internal var sessionSourcesForTesting: CaptureSources { sessionSources }
    internal func setSessionSourcesForTesting(_ sources: CaptureSources) { sessionSources = sources }
    internal var configuredSources: (@MainActor () -> CaptureSources)?
    private let noteStore = ProtectedVideoNoteStore()
    private var clearSince: Date?
    private var resumeNotBefore: Date?
    private var backoffStep: Int = 0
    public private(set) var pauseForProtectedVideo: Bool
    public private(set) var protectedVideoTitlePatterns: [String]
    public let siteFrameGate = SiteFrameGate()
    internal private(set) var siteSampler: SiteSampler?
    public private(set) var siteRuleActive: Bool = false
    /// Websites are listed, whether or not the rule can act on them.
    private var siteListConfigured = false
    /// Accessibility probes in a row that failed while websites are listed.
    private var siteAXFailures = 0
    /// Accessibility is confirmed off, so the list does nothing until it works again. No app is
    /// kept out in its place: without Accessibility, Settings and the extensions offer no leave-out.
    public private(set) var siteRuleSuspended = false
    /// One failed probe holds frames as before; this many in a row means Accessibility is off.
    static let siteAXFailuresToSuspend = 2
    public var onSiteRuleSuspended: (@MainActor (Bool) -> Void)?
    internal let siteRuleLock: OSAllocatedUnfairLock<Bool>
    public var onSiteSafariCaution: (@MainActor (Bool) -> Void)?
    public var onSafariKeptOut: (@MainActor (Set<PrivateBrowser>) -> Void)?
    public var onSiteChromiumCaution: (@MainActor (PrivateBrowser, Bool) -> Void)?
    public var onSiteScreenHeld: (@MainActor (Bool) -> Void)?
    public private(set) var siteKeptOutBrowsers: Set<PrivateBrowser> = []
    public var safariKeptOut: Bool { siteKeptOutBrowsers.contains(.safari) }
    /// Browsers macOS doesn't let solstone read while it lets it read others. The website list does
    /// nothing in them, so none is kept out for it.
    private var siteUnallowedBrowsers: Set<PrivateBrowser> = []
    /// The browsers the menu names as left out: those kept out, less any out only for a panel.
    public private(set) var siteNamedKeptOutBrowsers: Set<PrivateBrowser> = []
    public private(set) var siteChromeCaution = false
    public private(set) var siteEdgeCaution = false
    public private(set) var siteBraveCaution = false
    public private(set) var siteFirefoxCaution = false
    public private(set) var chromiumActivitySnapshot = ChromiumActivitySnapshot()
    /// The website rule is dropping whole frames, for long enough to say so.
    public private(set) var siteScreenHeld = false
#if DEBUG || SOLSTONE_TEST_SUPPORT
    internal var displayInfosForTesting: [DisplayInfo]? = nil
#endif
    internal private(set) var siteListGeneration: UInt64 = 0
    private enum SiteSamplerCommand: Sendable {
        case sites(UInt64, [String])
        case demand(Bool)
    }
    private var siteListContinuation: AsyncStream<SiteSamplerCommand>.Continuation?
    private var siteListTask: Task<Void, Never>?
    /// The website sampler runs only while screen capture records or is starting, or desktop
    /// activity collects. It stops `siteSamplerStopGrace` after the last of them ends, so a lock,
    /// sleep or pause with websites listed stops its 4 Hz poll, 1 Hz walk and 2 s probe.
    private(set) var siteSamplerDemanded = false
    private var siteScreenStarting = false
    private var siteActivityDemand = false
    private var siteSamplerStopTask: Task<Void, Never>?
    private var siteSamplerHasStopped = false
    /// Host seconds when the current run started, after an earlier stop. A reading begun before
    /// it belongs to the run that ended and is ignored.
    private var siteRunStart: TimeInterval = -.infinity
    /// The run has delivered a reading, and which Chromium reads that first reading started are
    /// still out.
    private var siteRunHasReading = false
    /// Whether this run has had its first Accessibility verdict. A suspended rule can only come
    /// back on through one, so a start while suspended waits for it as well.
    private var siteRunHasDecision = false
    private var siteRunPendingBrowserReads: Set<CGWindowID> = []
    private var siteReadingWaiters: [UUID: (browserReads: Bool, continuation: CheckedContinuation<Void, Never>)] = [:]
    internal var siteSamplerStopGrace: Duration = .seconds(5)
    internal var siteReadingWait: Duration = .seconds(2)
    internal var siteSamplerHooks = SiteSamplerHooks()
    internal var accessibilityProbe = AccessibilityProbe()
    public var isSnapshot: Bool = false
    private var windowListProvider: @MainActor () -> [OnScreenWindowRecord]
    private let ownPidProvider: @MainActor () -> pid_t
    private let accessibilityTitlesReader: any AccessibilityTitleReading
    private let workspaceNotificationCenter: NotificationCenter
    private let protectedVideoTimerEnabled: Bool
    nonisolated(unsafe) private var protectedVideoTimer: Timer?
    nonisolated(unsafe) private var protectedVideoWorkspaceObservers: [NSObjectProtocol] = []
    private let microphoneDevices: @MainActor () -> [AudioInputDevice]
    nonisolated private static func defaultLayoutReader(_ deviceID: AudioDeviceID) -> MicrophoneMonitor.MicrophoneLayoutResult {
        #if DEBUG || SOLSTONE_TEST_SUPPORT
        if deviceID == 0 {
            return .available(MicrophoneMonitor.MicrophoneLayout(
                fingerprint: MicrophoneLayoutFingerprint(streams: [MicrophoneLayoutFingerprint.StreamSpan(startingChannel: 1, channelCount: 1)]),
                channelCount: 1,
                labels: [nil]
            ))
        }
        #endif
        return MicrophoneMonitor.readLayout(deviceID: deviceID)
    }

    private let layoutReader: (AudioDeviceID) -> MicrophoneMonitor.MicrophoneLayoutResult
    private let inputDevicesQuery: @MainActor () -> [AudioInputDevice]?
    /// UIDs of input devices another process is currently running input on.
    internal var inputInUseElsewhere: @MainActor () -> Set<String> = MicrophoneMonitor.inputDeviceUIDsInUseByOtherProcesses
    private let shareableContentProvider: @MainActor () async throws -> SCShareableContent
    private(set) var state: State = .idle {
        didSet {
            if !state.isError {
                lastOwnerErrorMessage = nil
                lastErrorSources = []
            }
            if oldValue.pausedReasons.contains(.protectedVideo) != state.pausedReasons.contains(.protectedVideo) {
                clearSince = nil
                onProtectedVideoPauseChanged?(state.pausedReasons.contains(.protectedVideo))
            }
        }
    }
    public private(set) var lastErrorSources: CaptureSources = []
    public private(set) var lastOwnerErrorMessage: String?
    public var isAutoRecovering: Bool {
        lifecycleManager.isAutoRecovering
    }
    public var onRecoveryStateChanged: (@MainActor () -> Void)? {
        get { lifecycleManager.onRecoveryStateChanged }
        set { lifecycleManager.onRecoveryStateChanged = newValue }
    }
    /// Owner-facing capture error once automatic recovery has exhausted or does not apply.
    /// Returns nil while auto-recovery is active or when permission state owns the message.
    public var ownerVisibleCaptureError: (message: String, sources: CaptureSources)? {
        guard state.isError, !lifecycleManager.isAutoRecovering, let message = lastOwnerErrorMessage else {
            return nil
        }
        return (message, lastErrorSources)
    }
    public var onProtectedVideoPauseChanged: (@MainActor (Bool) -> Void)?

    /// Called when state changes
    var onStateChanged: ((State) -> Void)?

    /// Called when an underlying stream encounters a terminal stop (e.g. macOS Stop Sharing)
    public var onTerminalStreamStop: (@MainActor () -> Void)?
    /// Called on every liveness tick while recording so permission changes are noticed promptly.
    public var onLivenessTick: (@MainActor () -> Void)?
    /// Called when Core Audio reports `kTCCServiceAudioCapture` was denied or revoked mid-session.
    public var onSystemAudioPermissionRevoked: (@MainActor () -> Void)?
    public var onAudioCaptureIssue: (@MainActor (String?) -> Void)?
    var onSegmentSetAside: (@MainActor (String) -> Void)?
    public private(set) var currentAudioCaptureIssue: String?
    /// Owner-facing audio health: which source isn't coming through, or dropped out and is back.
    /// Information, not an error: it never puts the menu into its error state.
    public private(set) var currentAudioHealthNote: AudioHealthNote? {
        didSet { if currentAudioHealthNote != oldValue { onAudioHealthNote?(currentAudioHealthNote) } }
    }
    public var onAudioHealthNote: (@MainActor (AudioHealthNote?) -> Void)?

    public private(set) var currentScreenFailure: ScreenFailureKind?
    public var onScreenFailureChanged: (@MainActor (ScreenFailureKind?) -> Void)?
    public var currentPreviewEpoch: (@Sendable () -> UInt64)?
    public var shouldDeliverLatestFrame: (@MainActor @Sendable (Bool) -> Bool)?
    public var onLatestFrame: (@MainActor @Sendable (CGImage, Int, UInt64) -> Void)?
    private var requestedDisplayIDs: Set<CGDirectDisplayID> = []
    private var framedSinceFailure: Set<CGDirectDisplayID> = []
    private var isDisplayMembershipKnown: Bool = true

    public var onScreenPreviewInvalidated: (@MainActor () -> Void)?

    public func clearScreenFailure() {
        currentScreenFailure = nil
        framedSinceFailure.removeAll()
        requestedDisplayIDs.removeAll()
        isDisplayMembershipKnown = true
        onScreenFailureChanged?(nil)
    }

    internal func recordScreenFailure(_ kind: ScreenFailureKind) {
        currentScreenFailure = kind
        onScreenPreviewInvalidated?()
        framedSinceFailure.removeAll()
        onScreenFailureChanged?(kind)
    }

    private func recordFrame(displayID: CGDirectDisplayID) {
        framedSinceFailure.insert(displayID)
        checkScreenFailureRecovery()
    }

    private func checkScreenFailureRecovery() {
        if currentScreenFailure != nil && !requestedDisplayIDs.isEmpty && requestedDisplayIDs.isSubset(of: framedSinceFailure) {
            currentScreenFailure = nil
            onScreenFailureChanged?(nil)
        }
    }

    public func handleTerminalStreamStop() {
        onTerminalStreamStop?()
    }

    /// Time remaining in current segment
    public var segmentTimeRemaining: TimeInterval {
        guard let timer = segmentTimer else { return 0 }
        return max(0, timer.fireDate.timeIntervalSinceNow)
    }

    // MARK: - Initialization

    internal convenience init(
        storageManager: StorageManager,
        silenceMusic: @escaping @Sendable () -> Bool = { true },
        excludedApps: [AppEntry] = [],
        excludedAppNames: [String] = [],
        excludePrivateBrowsing: Bool = true,
        excludedTitlePatterns: [String] = [],
        excludePrivateBrowsingAccessibility: Bool = false,
        microphoneGain: Float = 2.0,
        verbose: Bool = false,
        segmentFactory: SegmentFactory? = nil,
        recoveryCoordinator: IncompleteSegmentRecoveryCoordinator = .shared,
        finalizer: any SegmentFinalizing = RemixQueue.shared,
        rotationTimeoutSeconds: TimeInterval = 30,
        captureZoneSource: CaptureZoneSource = .device,
        now: @escaping @Sendable () -> Date = Date.init,
        siteNowSeconds: @escaping @Sendable () -> TimeInterval = { HostClock.seconds(ticks: mach_absolute_time()) },
        allowsEmptyDisplayConfigurationForTesting: Bool = false,
        microphoneDevices: @escaping @MainActor () -> [AudioInputDevice] = MicrophoneMonitor.listInputDevices,
        layoutReader: @escaping (AudioDeviceID) -> MicrophoneMonitor.MicrophoneLayoutResult = CaptureManager.defaultLayoutReader,
        inputDevicesQuery: @escaping @MainActor () -> [AudioInputDevice]? = { MicrophoneMonitor.queryInputDevices() },
        shareableContentProvider: @escaping @MainActor () async throws -> SCShareableContent = { try await SCShareableContent.current },
        pauseForProtectedVideo: Bool = true,
        protectedVideoTitlePatterns: [String] = [],
        protectedVideoTimerEnabled: Bool = false,
        windowList: @escaping @MainActor () -> [OnScreenWindowRecord] = { OnScreenWindowList.layer0Records(from: OnScreenWindowList.copyOnScreenInfo()) },
        ownPid: @escaping @MainActor () -> pid_t = { ProcessInfo.processInfo.processIdentifier },
        accessibilityTitles: any AccessibilityTitleReading = AccessibilityTitleReader(),
        workspaceNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        systemAudioPermissionProvider: SystemAudioPermissionProvider = .live,
        systemAudioTapFactory: SystemAudioCaptureManager.TapFactory? = nil,
        recoveryScheduler: @escaping RecoveryScheduler = CaptureLifecycleManager.liveRecoveryScheduler,
        isScreenLocked: @escaping @MainActor () -> Bool = CaptureLifecycleManager.defaultIsScreenLocked,
        unlockResumeDelay: (@MainActor @Sendable () async throws -> Void)? = nil,
        preResumeSettle: (@MainActor () async -> Void)? = nil,
        transitionTimeoutSeconds: TimeInterval = 30
    ) {
        self.init(
            storageManager: storageManager,
            silenceMusic: silenceMusic,
            excludedApps: excludedApps,
            excludedAppNames: excludedAppNames,
            excludePrivateBrowsing: excludePrivateBrowsing,
            excludedTitlePatterns: excludedTitlePatterns,
            excludePrivateBrowsingAccessibility: excludePrivateBrowsingAccessibility,
            microphoneGain: microphoneGain,
            verbose: verbose,
            segmentFactory: segmentFactory,
            recoveryCoordinator: recoveryCoordinator,
            finalizer: finalizer,
            rotationTimeoutSeconds: rotationTimeoutSeconds,
            captureZoneSource: captureZoneSource,
            now: now,
            siteNowSeconds: siteNowSeconds,
            allowsEmptyDisplayConfigurationForTesting: allowsEmptyDisplayConfigurationForTesting,
            microphoneDevices: microphoneDevices,
            layoutReader: layoutReader,
            inputDevicesQuery: inputDevicesQuery,
            shareableContentProvider: shareableContentProvider,
            systemAudioPermissionProvider: systemAudioPermissionProvider,
            systemAudioTapFactory: systemAudioTapFactory,
            recoveryScheduler: recoveryScheduler,
            isScreenLocked: isScreenLocked,
            pauseForProtectedVideo: pauseForProtectedVideo,
            protectedVideoTitlePatterns: protectedVideoTitlePatterns,
            protectedVideoTimerEnabled: protectedVideoTimerEnabled,
            windowList: windowList,
            ownPid: ownPid,
            accessibilityTitles: accessibilityTitles,
            workspaceNotificationCenter: workspaceNotificationCenter,
            unlockResumeDelay: unlockResumeDelay,
            preResumeSettle: preResumeSettle,
            transitionTimeoutSeconds: transitionTimeoutSeconds
        )
    }

    internal init(
        storageManager: StorageManager,
        silenceMusic: @escaping @Sendable () -> Bool = { true },
        excludedApps: [AppEntry] = [],
        excludedAppNames: [String] = [],
        excludePrivateBrowsing: Bool = true,
        excludedTitlePatterns: [String] = [],
        excludePrivateBrowsingAccessibility: Bool = false,
        microphoneGain: Float = 2.0,
        verbose: Bool = false,
        segmentFactory: SegmentFactory? = nil,
        recoveryCoordinator: IncompleteSegmentRecoveryCoordinator = .shared,
        finalizer: any SegmentFinalizing = RemixQueue.shared,
        rotationTimeoutSeconds: TimeInterval = 30,
        captureZoneSource: CaptureZoneSource = .device,
        now: @escaping @Sendable () -> Date = Date.init,
        siteNowSeconds: @escaping @Sendable () -> TimeInterval = { HostClock.seconds(ticks: mach_absolute_time()) },
        allowsEmptyDisplayConfigurationForTesting: Bool = false,
        microphoneDevices: @escaping @MainActor () -> [AudioInputDevice] = MicrophoneMonitor.listInputDevices,
        layoutReader: @escaping (AudioDeviceID) -> MicrophoneMonitor.MicrophoneLayoutResult = CaptureManager.defaultLayoutReader,
        inputDevicesQuery: @escaping @MainActor () -> [AudioInputDevice]? = { MicrophoneMonitor.queryInputDevices() },
        shareableContentProvider: @escaping @MainActor () async throws -> SCShareableContent = { try await SCShareableContent.current },
        systemAudioPermissionProvider: SystemAudioPermissionProvider = .live,
        systemAudioTapFactory: SystemAudioCaptureManager.TapFactory? = nil,
        recoveryScheduler: @escaping RecoveryScheduler,
        isScreenLocked: @escaping @MainActor () -> Bool = CaptureLifecycleManager.defaultIsScreenLocked,
        microphoneCaptureManager: MicrophoneCaptureManager? = nil,
        systemAudioCaptureManager: SystemAudioCaptureManager? = nil,
        pauseForProtectedVideo: Bool = true,
        protectedVideoTitlePatterns: [String] = [],
        protectedVideoTimerEnabled: Bool = false,
        windowList: @escaping @MainActor () -> [OnScreenWindowRecord] = { OnScreenWindowList.layer0Records(from: OnScreenWindowList.copyOnScreenInfo()) },
        ownPid: @escaping @MainActor () -> pid_t = { ProcessInfo.processInfo.processIdentifier },
        accessibilityTitles: any AccessibilityTitleReading = AccessibilityTitleReader(),
        workspaceNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        unlockResumeDelay: (@MainActor @Sendable () async throws -> Void)? = nil,
        preResumeSettle: (@MainActor () async -> Void)? = nil,
        transitionTimeoutSeconds: TimeInterval = 30
    ) {
        let siteRuleLock = OSAllocatedUnfairLock(initialState: false)
        self.siteRuleLock = siteRuleLock
        self.storageManager = storageManager
        self.silenceMusic = silenceMusic
        self.verbose = verbose
        self.segmentFactory = segmentFactory ?? { outputDirectory, timePrefix, silenceMusic, verbose in
            SegmentWriter(
                outputDirectory: outputDirectory,
                timePrefix: timePrefix,
                silenceMusic: silenceMusic,
                verbose: verbose,
                siteRuleLock: siteRuleLock
            )
        }
        self.recoveryCoordinator = recoveryCoordinator
        self.finalizer = finalizer
        self.rotationTimeoutSeconds = rotationTimeoutSeconds
        self.captureZoneSource = captureZoneSource
        self.now = now
        self.siteNowSeconds = siteNowSeconds
        self.allowsEmptyDisplayConfigurationForTesting = allowsEmptyDisplayConfigurationForTesting
        self.microphoneDevices = microphoneDevices
        self.layoutReader = layoutReader
        self.inputDevicesQuery = inputDevicesQuery
        self.shareableContentProvider = shareableContentProvider
        self.micCaptureManager = microphoneCaptureManager ?? MicrophoneCaptureManager(gain: microphoneGain, verbose: verbose)
        if let systemAudioCaptureManager {
            self.systemAudioCaptureManager = systemAudioCaptureManager
        } else if let systemAudioTapFactory {
            self.systemAudioCaptureManager = SystemAudioCaptureManager(
                verbose: verbose,
                permissionProvider: systemAudioPermissionProvider,
                tapFactory: systemAudioTapFactory
            )
        } else {
            self.systemAudioCaptureManager = SystemAudioCaptureManager(
                verbose: verbose,
                permissionProvider: systemAudioPermissionProvider
            )
        }
        self.systemAudioCaptureManager.seedExclusions(SystemAudioExclusionPolicy.from(excludedApps: excludedApps))
        self.pauseForProtectedVideo = pauseForProtectedVideo
        self.protectedVideoTitlePatterns = protectedVideoTitlePatterns
        self.protectedVideoTimerEnabled = protectedVideoTimerEnabled
        self.windowListProvider = windowList
        self.ownPidProvider = ownPid
        self.accessibilityTitlesReader = accessibilityTitles
        self.workspaceNotificationCenter = workspaceNotificationCenter

        if let unlockResumeDelay {
            self.lifecycleManager = CaptureLifecycleManager(
                recoveryScheduler: recoveryScheduler,
                isScreenLocked: isScreenLocked,
                unlockResumeDelay: unlockResumeDelay,
                transitionTimeoutSeconds: transitionTimeoutSeconds,
                preResumeSettle: preResumeSettle,
                workspaceCenter: workspaceNotificationCenter
            )
        } else {
            self.lifecycleManager = CaptureLifecycleManager(
                recoveryScheduler: recoveryScheduler,
                isScreenLocked: isScreenLocked,
                transitionTimeoutSeconds: transitionTimeoutSeconds,
                preResumeSettle: preResumeSettle,
                workspaceCenter: workspaceNotificationCenter
            )
        }
        self.windowExclusionManager = WindowExclusionManager(
            excludedAppNames: excludedAppNames,
            excludePrivateBrowsing: excludePrivateBrowsing,
            excludedTitlePatterns: excludedTitlePatterns,
            readsAccessibilityTitles: excludePrivateBrowsingAccessibility,
            verbose: verbose
        )

        // Listen for display changes
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.noteScreenParametersChanged() }
        }

        windowExclusionManager.configure(
            onFiltersChanged: { [weak self] newFilters in
                // Video only. The system audio stream keeps the display's base filter: keeping an
                // application out of the video filter would also silence that app's audio.
                guard let self, self.activeSources.contains(.screen), let segment = self.currentSegment else { return }
                try await segment.updateContentFilter(newFilters)
            },
            allDisplays: { [weak self] in self?.displays },
            isRecording: { [weak self] in
                guard let self else { return false }
                return self.state.isRecording && self.activeSources.contains(.screen)
            }
        )
        lifecycleManager.configure(delegate: self)
        lifecycleManager.protectedVideoOnScreen = { [weak self] in
            self?.lifecycleProtectedVideoOnScreen() ?? false
        }
        self.systemAudioCaptureManager.onPermissionRevoked = { [weak self] in
            self?.onSystemAudioPermissionRevoked?()
        }
        audioRecovery.onWake = { [weak self] in self?.reconcileAudioSources() }
        micCaptureManager.onRecoveryNeeded = { [weak self] uid in
            Task { @MainActor [weak self] in
                guard let self else { return }
                Logger.capture.notice("Microphone \(uid, privacy: .public) stopped; recovering")
                self.audioRecovery.noteUnhealthy(uid)
                self.reconcileAudioSources()
            }
        }
    }

    deinit {
        siteListContinuation?.finish()
        siteListTask?.cancel()
        protectedVideoTimer?.invalidate()
        for observer in protectedVideoWorkspaceObservers {
            workspaceNotificationCenter.removeObserver(observer)
        }
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Public Methods

    @discardableResult
    internal func enqueueTransition(_ intent: CaptureIntent) async -> TransitionOutcome {
        await lifecycleManager.enqueue(intent)
    }

    internal var isRecoveryScheduled: Bool {
        lifecycleManager.isRecoveryScheduled
    }

    /// Handles audio device additions/removals
    /// Adds/removes mics from current segment dynamically (no rotation needed)
    public func handleDeviceChange(added: [AudioInputDevice], removed: [AudioInputDevice]) async {
        guard state.isRecording, sessionSources.contains(.microphone) else { return }
        let addedUIDs = Set(added.map(\.uid))
        let removedUIDs = Set(removed.map(\.uid))
        let replacedUIDs = addedUIDs.intersection(removedUIDs)
        let trulyRemoved = removed.filter { !replacedUIDs.contains($0.uid) }

        // Physical loss remains a failure, unlike a deliberate selection change.
        for device in trulyRemoved {
            let capture = micCaptureManager.getCapture(for: device.uid)
            if capture?.isCapturing == true, let boundID = capture?.currentDeviceID,
               boundID != device.id,
               inputDevicesQuery()?.contains(where: { $0.uid == device.uid && $0.id == boundID }) == true { continue }
            currentSegment?.removeMicrophone(deviceUID: device.uid)
            micCaptureManager.stopCapture(deviceUID: device.uid)
        }

        // Replaced UIDs: re-resolve with fresh query, rebind running capture to the new ID, keep the writer.
        for uid in replacedUIDs {
            guard let freshDevices = inputDevicesQuery(),
                  let freshDevice = freshDevices.first(where: { $0.uid == uid }) else {
                continue
            }
            if let capture = micCaptureManager.getCapture(for: uid), capture.isCapturing {
                let choice = microphoneChoiceProvider?(uid)
                let classification = classifyMicrophone(device: freshDevice, choice: choice, layoutResult: layoutReader(freshDevice.id))
                if classification == .admitted {
                    if capture.currentDeviceID == freshDevice.id { continue }
                    do {
                        try capture.rebind(deviceID: freshDevice.id, deviceName: freshDevice.name)
                    } catch {
                        capture.revokeUnacceptedAudio()
                        micCaptureManager.stopCapture(deviceUID: uid)
                    }
                } else {
                    // Layout drifted or needs a choice. Stop this capture and keep the writer.
                    capture.revokeUnacceptedAudio()
                    micCaptureManager.stopCapture(deviceUID: uid)
                }
            }
        }

        // A device that just arrived gets an immediate try, whatever its backoff.
        audioRecovery.reset(addedUIDs)
        // Event payloads can be stale. Admission always uses current enumeration
        // and owner intent.
        reconcileMicrophoneSelection(restartFailed: true)
    }

    public func updateMicrophoneSelection(disabled: Set<String>, enabled: Set<String>) {
        let renewed = disabledMicUIDs.subtracting(disabled).union(enabled.subtracting(enabledMicUIDs))
        audioRecovery.reset(renewed)
        disabledMicUIDs = disabled
        enabledMicUIDs = enabled
        hasLiveMicrophoneSelection = true
        reconcileMicrophoneSelection()
    }

    public func stageMicrophoneChoice(deviceUID: String, choice: MicrophoneChoice?) {
        micCaptureManager.setSavedChoice(for: deviceUID, choice: choice)
    }

    public func authorizeMicrophoneChoice(deviceUID: String, choice: MicrophoneChoice) {
        micCaptureManager.setSavedChoice(for: deviceUID, choice: choice)
        if micCaptureManager.getCapture(for: deviceUID)?.isCapturing == true {
            _ = micCaptureManager.authorizeChoice(for: deviceUID, choice: choice)
            return
        }
        reconcileMicrophoneSelection(restartUIDs: [deviceUID])
    }

    /// Layout drift keeps the saved choice and stops this capture without scheduling recovery.
    /// The owner asked to read this interface's inputs again. Enumeration may be unchanged.
    public func retryMicrophoneLayout(deviceUID: String) {
        guard state.isRecording, sessionSources.contains(.microphone) else { return }
        audioRecovery.reset([deviceUID])
        reconcileMicrophoneSelection(restartUIDs: [deviceUID])
    }

    public func stopMicrophoneUntilChoice(deviceUID: String) {
        micCaptureManager.revokeUnacceptedAudio(for: deviceUID)
        if micCaptureManager.getCapture(for: deviceUID) != nil {
            micCaptureManager.stopCapture(deviceUID: deviceUID)
        }
    }

    public func revokeMicrophoneChoice(deviceUID: String) {
        micCaptureManager.setSavedChoice(for: deviceUID, choice: nil)
        micCaptureManager.revokeUnacceptedAudio(for: deviceUID)
        if let device = microphoneDevices().first(where: { $0.uid == deviceUID }),
           classifyMicrophone(device: device, choice: nil, layoutResult: layoutReader(device.id)) == .admitted,
           micCaptureManager.getCapture(for: deviceUID)?.isCapturing == true {
            _ = micCaptureManager.authorizeChoice(for: deviceUID, choice: nil)
            return
        }
        if micCaptureManager.getCapture(for: deviceUID) != nil {
            micCaptureManager.stopCapture(deviceUID: deviceUID)
        }
    }

    private struct EvaluatedMicrophoneSelection {
        let device: AudioInputDevice
        let choice: MicrophoneChoice?
        let layoutResult: MicrophoneMonitor.MicrophoneLayoutResult
        let state: MicrophoneInterfaceState
    }

    private func evaluateMicrophonesForSegment() -> [EvaluatedMicrophoneSelection] {
        if let current = microphoneSelectionProvider?() {
            disabledMicUIDs = current.disabled
            enabledMicUIDs = current.enabled
        }
        let available = microphoneDevices()
        let following = available.contains {
            $0.transportType == .bluetooth && !disabledMicUIDs.contains($0.uid) && !enabledMicUIDs.contains($0.uid)
        }
        let inUseElsewhere = following ? inputInUseElsewhere() : []
        let selected = available.filter {
            MicrophoneSelection.shouldCapture($0, disabledMicUIDs: disabledMicUIDs, enabledMicUIDs: enabledMicUIDs,
                inUseElsewhere: inUseElsewhere)
        }
        var evaluated: [EvaluatedMicrophoneSelection] = []
        evaluated.reserveCapacity(selected.count)
        var admittedUIDs = Set<String>()
        for device in selected {
            let choice = microphoneChoiceProvider?(device.uid)
            // The first segment starts captures before reconciliation. Seed persisted
            // choices here so its first native attempt has the same policy as a retry.
            if microphoneChoiceProvider != nil {
                micCaptureManager.setSavedChoice(for: device.uid, choice: choice)
            }
            let layoutResult = layoutReader(device.id)
            let state = classifyMicrophone(device: device, choice: choice, layoutResult: layoutResult)
            if state == .admitted { admittedUIDs.insert(device.uid) }
            noteMicrophoneAdmission(device, state: state, hasChoice: choice != nil)
            evaluated.append(EvaluatedMicrophoneSelection(
                device: device,
                choice: choice,
                layoutResult: layoutResult,
                state: state
            ))
        }
        let revoked = micCaptureManager.updateSelection(selected, admittedUIDs: admittedUIDs)
        for uid in revoked {
            currentSegment?.deselectMicrophone(deviceUID: uid)
            micCaptureManager.stopCapture(deviceUID: uid)
        }
        return evaluated
    }

    private func selectedMicrophonesForSegment() -> [AudioInputDevice] {
        evaluateMicrophonesForSegment().map(\.device)
    }

    /// A selected microphone that stops being admitted leaves the journal without any
    /// capture failure, so each change of admission is logged where it is decided.
    private func noteMicrophoneAdmission(_ device: AudioInputDevice, state: MicrophoneInterfaceState, hasChoice: Bool) {
        let note: String
        switch state {
        case .admitted: note = "admitted"
        case .layoutUnavailable: note = "not admitted: input layout unreadable"
        case .needsChoice(let layout):
            let streams = layout.fingerprint.streams.map { "\($0.startingChannel)+\($0.channelCount)" }.joined(separator: ",")
            note = "not admitted: \(hasChoice ? "saved choice does not match" : "no saved choice for") \(layout.channelCount) inputs, streams \(streams)"
        }
        guard microphoneAdmissionNotes.updateValue(note, forKey: device.uid) != note else { return }
        Logger.capture.notice("Microphone \(device.uid, privacy: .public) \(note, privacy: .public)")
    }

    private func reconcileMicrophoneSelection(duringStartup: Bool = false, restartFailed: Bool = false,
                                              restartUIDs: Set<String> = []) {
        let evaluated = evaluateMicrophonesForSegment()
        guard (state.isRecording || duringStartup), sessionSources.contains(.microphone),
              let segment = currentSegment else { return }
        let selectedUIDs = Set(evaluated.map(\.device.uid))
        for uid in segment.activeMicrophoneUIDs() where !selectedUIDs.contains(uid) {
            segment.deselectMicrophone(deviceUID: uid)
        }
        for entry in evaluated {
            let device = entry.device
            let choice = entry.choice
            let classification = entry.state
            let capturing = micCaptureManager.getCapture(for: device.uid)?.isCapturing == true
            let recovering = micCaptureManager.getCapture(for: device.uid)?.isRecoveringConfiguration == true
            if capturing {
                if classification == .admitted {
                    _ = micCaptureManager.authorizeChoice(for: device.uid, choice: choice, layoutResult: entry.layoutResult)
                }
                continue
            }
            guard classification == .admitted, !recovering else { continue }
            let needsStart = !segment.hasMicrophone(deviceUID: device.uid) || restartFailed || restartUIDs.contains(device.uid)
            guard needsStart else { continue }
            // Every start, first or repeated, goes through the backoff.
            guard audioRecovery.canAttempt(device.uid) else { continue }
            audioRecovery.noteAttempt(device.uid, kind: .microphone)
            do { try segment.addMicrophone(device) }
            catch { Logger.capture.warning("Failed to reconcile mic \(device.name, privacy: .public): \(error, privacy: .public)") }
        }
        if segment.activeMicrophoneUIDs().isEmpty { activeSources.remove(.microphone) }
        else { activeSources.insert(.microphone) }
    }

    /// Update segment duration based on debug setting
    /// - Parameter enabled: If true, use 1-minute segments; if false, use 5-minute segments
    public func setDebugSegments(_ enabled: Bool) async {
        let newDuration: TimeInterval = enabled ? 60 : 300
        if SegmentWriter.segmentDuration != newDuration {
            SegmentWriter.segmentDuration = newDuration
            Logger.capture.info("Segment duration changed to \(Int(newDuration), privacy: .public)s")

            // Trigger immediate rotation if recording
            if state.isRecording {
                await enqueueTransition(.rotate(reason: .debugToggle))
            }
        }
    }

    /// Update microphone gain (takes effect immediately on active captures)
    /// - Parameter gain: New gain multiplier (1.0 to 8.0)
    public func setMicrophoneGain(_ gain: Float) {
        micCaptureManager.updateGain(gain)
    }

    internal func recentMicrophoneInputPeak() -> Float? {
        micCaptureManager.recentInputPeak()
    }

    /// Updates the excluded-app list applied natively to Core Audio Process Taps.
    /// Synchronously records the desired policy so an immediate start sees it, and coalesces
    /// any live fail-closed rebuild on a running tap. Private windows and website rules stay
    /// screen-only and never call this.
    public func updateSystemAudioExclusions(_ excludedApps: [AppEntry]) {
        let policy = SystemAudioExclusionPolicy.from(excludedApps: excludedApps)
        systemAudioCaptureManager.setDesiredExclusions(policy)
    }

    /// Update window exclusion settings (takes effect immediately)
    /// - Parameters:
    ///   - excludedAppNames: App names to always exclude
    ///   - excludePrivateBrowsing: Whether to exclude private browser windows
    ///   - excludedTitlePatterns: Patterns to match in any window title
    ///   - excludePrivateBrowsingAccessibility: Whether to also match Safari, Chrome, Edge and Brave by their Accessibility titles
    public func updateWindowExclusions(
        excludedAppNames: [String],
        excludePrivateBrowsing: Bool,
        excludedTitlePatterns: [String],
        excludePrivateBrowsingAccessibility: Bool
    ) {
        windowExclusionManager.updateExclusions(
            excludedAppNames: excludedAppNames,
            excludePrivateBrowsing: excludePrivateBrowsing,
            excludedTitlePatterns: excludedTitlePatterns,
            readsAccessibilityTitles: excludePrivateBrowsingAccessibility
        )
    }

    func receiveSitePoll(_ poll: SitePollSnapshot) {
        guard poll.start >= siteRunStart else { return }
        siteFrameGate.addPoll(poll)
        if !siteRunHasReading {
            siteRunHasReading = true
            siteRunPendingBrowserReads = Set(poll.windows.compactMap { $0.chromium?.isPending == true ? $0.windowID : nil })
            resumeReadySiteReadingWaiters()
        }
        currentSegment?.reevaluateSiteFrames()
        if siteFrameGate.currentAXAvailable {
            var keptOut = Set<PrivateBrowser>()
            if siteRuleActive && siteFrameGate.safariShouldSitOut(isOutNow: safariKeptOut) {
                keptOut.insert(.safari)
            }
            for browser in PrivateBrowser.perPollReadBrowsers {
                if siteRuleActive && siteFrameGate.chromiumShouldSitOut(for: browser, isOutNow: siteKeptOutBrowsers.contains(browser), now: siteNowSeconds()) {
                    keptOut.insert(browser)
                }
            }
            publishKeptOutBrowsers(keptOut)
        }
        publishSiteScreenHeld(siteRuleActive && siteFrameGate.isHoldingNow(now: poll.end))
    }

    private func publishSiteScreenHeld(_ held: Bool) {
        guard held != siteScreenHeld else { return }
        siteScreenHeld = held
        onSiteScreenHeld?(held)
    }

    /// What the exclusion plan keeps out whole for the website rule and every other setting.
    internal var exclusionNamesForTesting: Set<String> { windowExclusionManager.excludedAppNames }

    func receiveUnallowedBrowsers(_ browsers: Set<PrivateBrowser>) {
        siteUnallowedBrowsers = browsers
        chromiumActivitySnapshot.unallowedBrowsers = browsers
        publishKeptOutBrowsers(siteKeptOutBrowsers)
    }

    private func publishKeptOutBrowsers(_ requested: Set<PrivateBrowser>) {
        let keptOut = requested.subtracting(siteUnallowedBrowsers)
        windowExclusionManager.setSiteRule(active: siteRuleActive, keptOutBrowsers: keptOut)
        // A browser out only for a panel on screen is kept out of capture all the same, but the
        // menu row that names browsers left out for a website doesn't name it.
        let named = keptOut.filter { !siteFrameGate.chromiumSitOutIsPanelOnly(for: $0) }
        let namedChanged = named != siteNamedKeptOutBrowsers
        siteNamedKeptOutBrowsers = named
        guard keptOut != siteKeptOutBrowsers || namedChanged else { return }
        siteKeptOutBrowsers = keptOut
        if namedChanged { onSafariKeptOut?(named) }
    }

    func receiveChromiumReadComplete(
        browser: PrivateBrowser,
        results: [CGWindowID: (read: ChromiumPollRead, cgTitle: String, axTitle: String?)],
        startSec: TimeInterval,
        generation: UInt64
    ) {
        let now = siteNowSeconds()
        let deadlineMissed = now >= startSec + 0.5
        let arrivingVerdictIsCovered = results.values.contains(where: { $0.read.verdict == .covered })
        defer {
            if !siteRunPendingBrowserReads.isEmpty, startSec >= siteRunStart {
                siteRunPendingBrowserReads.subtract(results.filter { !$0.value.read.isPending }.keys)
                resumeReadySiteReadingWaiters()
            }
        }

        for (wid, res) in results {
            siteFrameGate.patchChromiumPoll(start: startSec, windowID: wid, read: res.read, at: now)
            chromiumActivitySnapshot.latestCGTitle[wid] = res.cgTitle
            if let ax = res.axTitle {
                chromiumActivitySnapshot.latestAXTitle[wid] = ax
            }
            if !res.read.isPending {
                if deadlineMissed {
                    if res.read.verdict == .covered {
                        chromiumActivitySnapshot.latestCompleteRead[wid] = ChromiumActivityWindowSnapshot(
                            verdict: .covered,
                            host: res.read.host,
                            start: res.read.readStart,
                            listGeneration: res.read.listGeneration
                        )
                    } else {
                        chromiumActivitySnapshot.latestCompleteRead[wid] = ChromiumActivityWindowSnapshot(
                            verdict: .cantTell,
                            host: nil,
                            start: startSec,
                            listGeneration: generation
                        )
                    }
                } else {
                    chromiumActivitySnapshot.latestCompleteRead[wid] = ChromiumActivityWindowSnapshot(
                        verdict: res.read.verdict,
                        host: res.read.host,
                        start: res.read.readStart,
                        listGeneration: res.read.listGeneration
                    )
                }
            }
        }
        if siteFrameGate.currentAXAvailable {
            var keptOut = siteKeptOutBrowsers
            for b in PrivateBrowser.perPollReadBrowsers {
                let alreadyOut = siteKeptOutBrowsers.contains(b)
                let arrivingCovered = (b == browser && arrivingVerdictIsCovered)
                if siteRuleActive && siteFrameGate.chromiumShouldSitOut(for: b, isOutNow: alreadyOut || arrivingCovered, now: now) {
                    keptOut.insert(b)
                } else {
                    keptOut.remove(b)
                }
            }
            publishKeptOutBrowsers(keptOut)
        }
        publishSiteScreenHeld(siteRuleActive && siteFrameGate.isHoldingNow(now: now))
        currentSegment?.reevaluateSiteFrames()
    }

    func receiveChromiumMiss(
        browser: PrivateBrowser,
        windowID: CGWindowID,
        cgTitle: String,
        startSec: TimeInterval,
        generation: UInt64
    ) {
        let now = siteNowSeconds()
        if startSec >= siteRunStart, siteRunPendingBrowserReads.remove(windowID) != nil { resumeReadySiteReadingWaiters() }
        chromiumActivitySnapshot.latestCGTitle[windowID] = cgTitle
        chromiumActivitySnapshot.latestCompleteRead[windowID] = ChromiumActivityWindowSnapshot(
            verdict: .cantTell,
            host: nil,
            start: startSec,
            listGeneration: generation
        )
        if siteFrameGate.currentAXAvailable {
            var keptOut = siteKeptOutBrowsers
            for b in PrivateBrowser.perPollReadBrowsers {
                if siteRuleActive && siteFrameGate.chromiumShouldSitOut(for: b, isOutNow: siteKeptOutBrowsers.contains(b), now: now) {
                    keptOut.insert(b)
                } else {
                    keptOut.remove(b)
                }
            }
            publishKeptOutBrowsers(keptOut)
        }
        publishSiteScreenHeld(siteRuleActive && siteFrameGate.isHoldingNow(now: now))
        currentSegment?.reevaluateSiteFrames()
    }

    func receiveChromiumCaution(browser: PrivateBrowser, caution: Bool) {
        if siteRuleSuspended {
            publishChromiumCaution(browser: browser, caution: false)
            return
        }
        publishChromiumCaution(browser: browser, caution: caution)
    }

    private func publishChromiumCaution(browser: PrivateBrowser, caution: Bool) {
        switch browser {
        case .chrome:
            guard caution != siteChromeCaution else { return }
            siteChromeCaution = caution
        case .edge:
            guard caution != siteEdgeCaution else { return }
            siteEdgeCaution = caution
        case .brave:
            guard caution != siteBraveCaution else { return }
            siteBraveCaution = caution
        case .firefox:
            guard caution != siteFirefoxCaution else { return }
            siteFirefoxCaution = caution
        case .safari:
            break
        }
        onSiteChromiumCaution?(browser, caution)
    }

    func receiveSiteDecision(_ decisions: SiteDecision, axAvailable: Bool, generation: UInt64) {
        guard generation == siteListGeneration else { return }
        siteAXFailures = axAvailable ? 0 : siteAXFailures + 1
        let suspend = siteListConfigured && siteAXFailures >= Self.siteAXFailuresToSuspend
        if suspend != siteRuleSuspended { setSiteRuleSuspended(suspend) }
        if !siteRunHasDecision {
            siteRunHasDecision = true
            resumeReadySiteReadingWaiters()
        }
        if siteRuleSuspended {
            onSiteSafariCaution?(false)
            publishChromiumCaution(browser: .chrome, caution: false)
            publishChromiumCaution(browser: .edge, caution: false)
            publishChromiumCaution(browser: .brave, caution: false)
            publishChromiumCaution(browser: .firefox, caution: false)
            return
        }
        siteFrameGate.updateDecisions(decisions, axAvailable: axAvailable)
        // Without Accessibility every read fails, and Settings already says why.
        onSiteSafariCaution?(axAvailable && decisions.hasSafariCaution)
        var keptOut = siteKeptOutBrowsers
        if siteRuleActive {
            if !axAvailable || siteFrameGate.safariShouldSitOut(isOutNow: safariKeptOut) {
                keptOut.insert(.safari)
            } else {
                keptOut.remove(.safari)
            }
            for browser in PrivateBrowser.perPollReadBrowsers {
                if siteFrameGate.chromiumShouldSitOut(for: browser, isOutNow: siteKeptOutBrowsers.contains(browser), now: siteNowSeconds()) {
                    keptOut.insert(browser)
                } else {
                    keptOut.remove(browser)
                }
            }
        } else {
            keptOut = []
        }
        publishKeptOutBrowsers(keptOut)
        currentSegment?.reevaluateSiteFrames()
    }

    /// Turns the rule off while Accessibility is confirmed off, and back on when a probe works.
    /// Coming back on, every Safari window is unvouched again, so frames hold until it reads.
    private func setSiteRuleSuspended(_ suspended: Bool) {
        siteRuleSuspended = suspended
        let active = siteListConfigured && !suspended
        siteRuleActive = active
        currentSegment?.isSiteRuleActive = active
        siteFrameGate.updateDecisions(SiteDecision(), axAvailable: false)
        if !active {
            _ = siteFrameGate.deactivateAll()
            publishSiteScreenHeld(false)
        }
        publishKeptOutBrowsers([])
        if suspended {
            onSiteSafariCaution?(false)
            publishChromiumCaution(browser: .chrome, caution: false)
            publishChromiumCaution(browser: .edge, caution: false)
            publishChromiumCaution(browser: .brave, caution: false)
            publishChromiumCaution(browser: .firefox, caution: false)
        }
        Logger.capture.info("Website rule \(suspended ? "suspended: Accessibility is off" : "resumed", privacy: .public)")
        onSiteRuleSuspended?(suspended)
    }

    public func updateSiteRule(_ sites: [String]) {
        siteListConfigured = !sites.isEmpty
        if !siteListConfigured {
            siteAXFailures = 0
            if siteRuleSuspended {
                siteRuleSuspended = false
                onSiteRuleSuspended?(false)
            }
        }
        let active = siteListConfigured && !siteRuleSuspended
        siteListGeneration += 1
        let currentGen = siteListGeneration
        chromiumActivitySnapshot.currentGeneration = currentGen
        siteRuleActive = active
        currentSegment?.isSiteRuleActive = active
        siteFrameGate.updateDecisions(SiteDecision(), axAvailable: false)
        siteFrameGate.updateSiteList(sites, generation: currentGen)
        if !active {
            _ = siteFrameGate.deactivateAll()
            publishSiteScreenHeld(false)
        }
        publishKeptOutBrowsers(active ? siteKeptOutBrowsers : [])

        if siteSampler == nil {
            let sampler = SiteSampler(
                probe: accessibilityProbe,
                isSnapshot: isSnapshot,
                hooks: siteSamplerHooks,
                onPoll: { [weak self] poll in
                    self?.receiveSitePoll(poll)
                },
                onDecisionUpdate: { [weak self] decisions, axAvailable, generation in
                    self?.receiveSiteDecision(decisions, axAvailable: axAvailable, generation: generation)
                },
                onChromiumReadComplete: { [weak self] browser, results, startSec, generation in
                    self?.receiveChromiumReadComplete(browser: browser, results: results, startSec: startSec, generation: generation)
                },
                onChromiumCautionUpdate: { [weak self] browser, caution in
                    self?.receiveChromiumCaution(browser: browser, caution: caution)
                },
                onChromiumMiss: { [weak self] browser, windowID, cgTitle, startSec, generation in
                    self?.receiveChromiumMiss(browser: browser, windowID: windowID, cgTitle: cgTitle, startSec: startSec, generation: generation)
                },
                onUnallowedBrowsers: { [weak self] browsers in
                    self?.receiveUnallowedBrowsers(browsers)
                }
            )
            siteSampler = sampler

            let (stream, continuation) = AsyncStream<SiteSamplerCommand>.makeStream()
            siteListContinuation = continuation
            siteListTask = Task { [sampler] in
                for await command in stream {
                    switch command {
                    case .sites(let gen, let s): await sampler.applySites(s, generation: gen)
                    case .demand(let needed): await sampler.setDemand(needed)
                    }
                }
            }
            continuation.yield(.demand(siteSamplerDemanded))
        }

        siteListContinuation?.yield(.sites(currentGen, sites))
    }

    /// Desktop activity reads browsers for the website rule only while it collects.
    func setActivityNeedsSiteReads(_ needed: Bool) {
        guard needed != siteActivityDemand else { return }
        siteActivityDemand = needed
        updateSiteSamplerDemand()
    }

    private func updateSiteSamplerDemand() {
        let wanted = siteActivityDemand || siteScreenStarting
            || (currentSegment != nil && sessionSources.contains(.screen))
        if wanted {
            siteSamplerStopTask?.cancel()
            siteSamplerStopTask = nil
            guard !siteSamplerDemanded else { return }
            siteSamplerDemanded = true
            if siteSamplerHasStopped {
                siteRunStart = siteNowSeconds()
                siteFrameGate.clearPolls()
            }
            siteRunHasReading = false
            siteRunHasDecision = false
            siteRunPendingBrowserReads = []
            siteListContinuation?.yield(.demand(true))
        } else {
            guard siteSamplerDemanded, siteSamplerStopTask == nil else { return }
            siteSamplerStopTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: self?.siteSamplerStopGrace ?? .seconds(5))
                guard let self, !Task.isCancelled else { return }
                self.siteSamplerStopTask = nil
                self.siteSamplerDemanded = false
                self.siteSamplerHasStopped = true
                self.siteRunHasReading = false
                self.siteRunHasDecision = false
                self.siteRunPendingBrowserReads = []
                self.siteFrameGate.clearPolls()
                self.siteListContinuation?.yield(.demand(false))
            }
        }
    }

    /// Waits, at most `siteReadingWait`, for the sampler's first reading of this run, and with
    /// `browserReads` also for the Chromium reads that reading started. Returns at once when the
    /// website rule is off or the reading is already in. If none comes, frames stay held as
    /// before: nothing is released without readings on both sides of it.
    func awaitSiteReading(browserReads: Bool) async {
        guard siteRuleActive || siteRuleSuspended, !isSnapshot, siteSamplerDemanded,
              !siteReadingReady(browserReads: browserReads) else { return }
        let id = UUID()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            siteReadingWaiters[id] = (browserReads, continuation)
            let wait = siteReadingWait
            Task { @MainActor in
                try? await Task.sleep(for: wait)
                self.siteReadingWaiters.removeValue(forKey: id)?.continuation.resume()
            }
        }
    }

    private func siteReadingReady(browserReads: Bool) -> Bool {
        siteRunHasReading && (!browserReads || siteRunPendingBrowserReads.isEmpty)
            && (!siteRuleSuspended || siteRunHasDecision)
    }

    private func resumeReadySiteReadingWaiters() {
        for (id, waiter) in siteReadingWaiters where siteReadingReady(browserReads: waiter.browserReads) {
            siteReadingWaiters.removeValue(forKey: id)
            waiter.continuation.resume()
        }
    }

    internal func waitForSiteListDrain(timeoutSeconds: TimeInterval = 2.0) async throws {
        guard let sampler = siteSampler else { return }
        let deadline = ContinuousClock.now + .seconds(timeoutSeconds)
        while ContinuousClock.now < deadline {
            let applied = await sampler.appliedGenerationForTesting
            if applied >= siteListGeneration {
                return
            }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        throw TimeoutError(seconds: timeoutSeconds)
    }

    public func updateProtectedVideoSettings(pause: Bool, patterns: [String]) {
        self.pauseForProtectedVideo = pause
        self.protectedVideoTitlePatterns = patterns
        armProtectedVideoMonitoring()
    }

    public func protectedVideoOnScreen(sourcesIncludeScreen: Bool) -> Bool {
        guard pauseForProtectedVideo && sourcesIncludeScreen else { return false }
        let windows = windowListProvider()
        let pid = ownPidProvider()
        return ProtectedVideoDetector.match(
            windows: windows,
            patterns: protectedVideoTitlePatterns,
            enabled: pauseForProtectedVideo,
            ownPid: pid
        ) != nil
    }

    internal func checkProtectedVideo() async {
        guard state.isRecording || state.isPaused else { return }

        let hasProtectedVideoPauseReason = state.pausedReasons.contains(.protectedVideo)
        let sessionIncludesProtectedMedia = protectedVideoApplies

        if state.isRecording && (!pauseForProtectedVideo || !sessionIncludesProtectedMedia) {
            clearSince = nil
            return
        }
        if state.isPaused && !hasProtectedVideoPauseReason {
            clearSince = nil
            return
        }

        let match: ProtectedVideoMatch?
        if pauseForProtectedVideo {
            let windows = windowListProvider()
            let pid = ownPidProvider()
            match = ProtectedVideoDetector.match(
                windows: windows,
                patterns: protectedVideoTitlePatterns,
                enabled: pauseForProtectedVideo,
                ownPid: pid
            )
        } else {
            match = nil
        }
        let predicate = (match != nil)
        let currentNow = now()

        let decision = ProtectedVideoMonitorDecision.decide(
            isRecording: state.isRecording,
            isPaused: state.isPaused,
            hasProtectedVideoPauseReason: hasProtectedVideoPauseReason,
            sessionIncludesScreen: sessionIncludesProtectedMedia,
            predicate: predicate,
            toggleEnabled: pauseForProtectedVideo,
            now: currentNow,
            clearSince: clearSince,
            resumeNotBefore: resumeNotBefore,
            backoffStep: backoffStep
        )

        clearSince = decision.nextClearSince
        resumeNotBefore = decision.nextResumeNotBefore
        backoffStep = decision.nextBackoffStep

        if anotherHoldIsOn {
            // Nothing seen during another hold is noted, and no interval spans one.
            noteStore.closeForHold()
        } else if let match, hasProtectedVideoPauseReason || decision.action == .pause {
            noteStore.recordMatch(
                match,
                excludedAppNames: windowExclusionManager.excludedAppNames,
                excludedTitlePatterns: windowExclusionManager.excludedTitlePatterns,
                excludePrivateBrowsing: windowExclusionManager.excludePrivateBrowsing,
                excludePrivateBrowsingAccessibility: windowExclusionManager.isReadingAccessibilityTitles,
                accessibilityReader: accessibilityTitlesReader,
                isScreenLocked: lifecycleManager.isScreenLocked(),
                isMachineAwake: lifecycleManager.isMachineAwake,
                at: currentNow
            )
        }

        switch decision.action {
        case .none:
            break
        case .pause:
            await lifecycleManager.enqueueProtectedVideoPause()
        case .resume:
            noteStore.close()
            let outcome = await lifecycleManager.enqueueProtectedVideoCleared()
            switch outcome {
            case .committed:
                resumeNotBefore = nil
                backoffStep = 0
            case .vetoed:
                if let lastVeto = lifecycleManager.lastVetoReason,
                   lastVeto == .timedOut || lastVeto == .reset {
                    let delay = ProtectedVideoMonitorDecision.backoffDelay(forStep: backoffStep)
                    resumeNotBefore = now().addingTimeInterval(delay)
                    backoffStep += 1
                }
            default:
                break
            }
        }
    }

    /// The owner's Pause, a screen lock or sleep, whether or not capture has finished pausing for it.
    private var anotherHoldIsOn: Bool {
        lifecycleManager.ownerPauseIsHeld()
            || lifecycleManager.isActivityScreenLocked
            || !lifecycleManager.isMachineAwake
    }

    private func stopProtectedVideoTimer() {
        protectedVideoTimer?.invalidate()
        protectedVideoTimer = nil
    }

    private func startProtectedVideoTimer() {
        guard protectedVideoTimer == nil else { return }
        let timer = CaptureTimer.schedule(interval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.checkProtectedVideo()
            }
        }
        timer.tolerance = 0.25
        protectedVideoTimer = timer
    }

    private func startObservingProtectedVideoWorkspaceNotifications() {
        guard protectedVideoWorkspaceObservers.isEmpty else { return }
        let names: [NSNotification.Name] = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didDeactivateApplicationNotification,
        ]
        for name in names {
            let obs = workspaceNotificationCenter.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    await self?.checkProtectedVideo()
                }
            }
            protectedVideoWorkspaceObservers.append(obs)
        }
    }

    private func stopObservingProtectedVideoWorkspaceNotifications() {
        for obs in protectedVideoWorkspaceObservers {
            workspaceNotificationCenter.removeObserver(obs)
        }
        protectedVideoWorkspaceObservers.removeAll()
    }

    private var shouldMonitorProtectedVideo: Bool {
        guard protectedVideoTimerEnabled else { return false }
        if state.isRecording {
            return pauseForProtectedVideo && protectedVideoApplies
        }
        if state.isPaused {
            return state.pausedReasons.contains(.protectedVideo)
        }
        return false
    }

    private func armProtectedVideoMonitoring() {
        guard shouldMonitorProtectedVideo else {
            disarmProtectedVideoMonitoring()
            return
        }
        startProtectedVideoTimer()
        startObservingProtectedVideoWorkspaceNotifications()
    }

    internal var isProtectedVideoMonitoringArmedForTesting: Bool {
        protectedVideoTimer != nil || !protectedVideoWorkspaceObservers.isEmpty
    }

    internal var isWindowExclusionTimerActiveForTesting: Bool {
        windowExclusionManager.isTickTimerActiveForTesting
    }

    private func stopWindowExclusion() {
        streamReadyTask?.cancel()
        streamReadyTask = nil
        windowExclusionManager.stop()
    }

    private func disarmProtectedVideoMonitoring() {
        stopProtectedVideoTimer()
        stopObservingProtectedVideoWorkspaceNotifications()
    }

    private func dropProtectedVideoNotesIfNeeded() {
        if noteStore.dropAll() {
            Logger.capture.debug("[ProtectedVideo] dropped unwritten notes")
        }
    }

    internal func setWindowListProviderForTesting(_ provider: @escaping @MainActor () -> [OnScreenWindowRecord]) {
        self.windowListProvider = provider
    }

    internal func setNowForTesting(_ now: @escaping @Sendable () -> Date) {
        self.now = now
    }

    internal func setProtectedVideoClearSinceForTesting(_ date: Date?) {
        self.clearSince = date
    }

    internal func setProtectedVideoResumeNotBeforeForTesting(_ date: Date?) {
        self.resumeNotBefore = date
    }

    internal func setProtectedVideoBackoffStepForTesting(_ step: Int) {
        self.backoffStep = step
    }

    internal var noteStoreForTesting: ProtectedVideoNoteStore {
        noteStore
    }

    internal var clearSinceForTesting: Date? {
        clearSince
    }

    internal var resumeNotBeforeForTesting: Date? {
        resumeNotBefore
    }

    internal func setRequestedDisplayIDsForTesting(_ ids: Set<CGDirectDisplayID>) {
        self.isDisplayMembershipKnown = true
        self.requestedDisplayIDs = ids
        checkScreenFailureRecovery()
    }

    internal func establishDisplayMembership(_ ids: Set<CGDirectDisplayID>) {
        isDisplayMembershipKnown = true
        requestedDisplayIDs = ids
        framedSinceFailure.removeAll()
    }

#if DEBUG || SOLSTONE_TEST_SUPPORT
    internal func establishDisplayMembershipForTesting(_ ids: Set<CGDirectDisplayID>) {
        establishDisplayMembership(ids)
    }
#endif

    internal var backoffStepForTesting: Int {
        backoffStep
    }

    // MARK: - Private Methods

    private func rebuildDisplaysAndFilters() async throws {
        let content = try await shareableContentProvider()
        try Task.checkCancellation()
        let newDisplays = content.displays
        guard !newDisplays.isEmpty else {
            throw CaptureError.noDisplaysAvailable
        }
        displays = newDisplays
        filtersByDisplayID = Dictionary(
            uniqueKeysWithValues: newDisplays.map { display in
                (display.displayID, SCContentFilter(display: display, excludingApplications: [], exceptingWindows: []))
            }
        )
        establishDisplayMembership(Set(newDisplays.map(\.displayID)))
    }

    private func captureZoneForNewSegment() -> TimeZone? {
        do {
            return try captureZoneSource.currentTimeZone()
        } catch {
            Logger.storage.warning("Failed to resolve capture time zone: \(error, privacy: .public)")
            return nil
        }
    }

    /// Starts a new recording segment
    private func startNewSegment(writeProtectedVideoNote: Bool = false) async throws {
        try Task.checkCancellation()
        guard !lifecycleHoldIsOn else { throw CancellationError() }
        if sessionSources.contains(.screen) {
            guard allowsEmptyDisplayConfigurationForTesting || (!displays.isEmpty && !filtersByDisplayID.isEmpty)
                || sessionSources.intersects(.audio) else {
                throw CaptureError.notInitialized
            }
        }

        // The protected video note can be present before the writer takes over.
        var starting: LiveRecording?
        defer { withExtendedLifetime(starting) {} }
        let (segmentDir, timePrefix) = try storageManager.createSegmentDirectory(
            segmentStartTime: now(),
            timeZone: captureZoneForNewSegment(),
            onCreated: { starting = LiveRecording($0) },
            takeNoteForWrite: writeProtectedVideoNote ? { [noteStore] date in noteStore.takeForWrite(segmentStart: date) } : nil
        )

        let availableMics = sessionSources.contains(.microphone) ? selectedMicrophonesForSegment() : []

        // Start video/audio capture
        try await startNewSegmentWithDirectory(segmentDir, timePrefix: timePrefix, mics: availableMics,
                                               isHeld: { lifecycleHoldIsOn })
    }

    /// Starts recording to a pre-created segment directory
    /// - Parameters:
    ///   - segmentDir: Directory to write segment files to
    ///   - timePrefix: Time prefix for file naming
    ///   - mics: Microphone devices to start recording
    ///   - isHeld: Whether a hold has arrived, so this segment must not open
    private func startNewSegmentWithDirectory(_ segmentDir: URL, timePrefix: String, mics: [AudioInputDevice] = [],
                                              audioHandoff: AudioRotationHandoff? = nil,
                                              isHeld: @MainActor () -> Bool) async throws {
        try Task.checkCancellation()
        #if DEBUG || SOLSTONE_TEST_SUPPORT
        try await afterSegmentDirectoryCreatedForTesting?()
        #endif
        if sessionSources.contains(.screen) {
            guard allowsEmptyDisplayConfigurationForTesting || (!displays.isEmpty && !filtersByDisplayID.isEmpty)
                || sessionSources.intersects(.audio) else {
                throw CaptureError.notInitialized
            }
            if allowsEmptyDisplayConfigurationForTesting && displays.isEmpty && filtersByDisplayID.isEmpty {
                Logger.capture.info("Starting test segment with empty display/filter configuration")
            }
        }

        segmentStartGeneration += 1
        let generation = segmentStartGeneration

        // Every segment's streams start with the current exclusions, so their first frame never
        // holds an excluded app or a private window.
        var screenFilters = filtersByDisplayID
        if sessionSources.contains(.screen) {
            // With websites listed, the sampler's first reading of this run is in before any
            // stream starts, so every frame has a reading before it. The segment set below keeps
            // the sampler running once this returns.
            siteScreenStarting = true
            updateSiteSamplerDemand()
            defer { siteScreenStarting = false; updateSiteSamplerDemand() }
            await awaitSiteReading(browserReads: false)
            windowExclusionManager.resetForNewSegment()
            if !displays.isEmpty {
                screenFilters = await windowExclusionManager.filtersForNewSegment(displays: displays, base: filtersByDisplayID)
            }
        }

        // Create segment writer
        try Task.checkCancellation()
        guard generation == segmentStartGeneration else { throw CancellationError() }
        guard !isHeld() else {
            await markDiscardedSegmentFailedAndRecover(segmentDir)
            throw CancellationError()
        }
        let segment = segmentFactory(
            segmentDir,
            timePrefix,
            silenceMusic(),
            verbose
        )
        currentAudioCaptureIssue = nil
        currentAudioHealthNote = nil
        if let audioHandoff { segment.continueAudio(from: audioHandoff) }
        segment.onTerminalStop = { [weak self] in
            self?.handleTerminalStreamStop()
        }
        segment.onCaptureIssue = { [weak self, weak segment] message in
            guard let self, let segment, self.currentSegment?.outputDirectory == segment.outputDirectory else { return }
            if message == SegmentWriter.audioHealthChanged { self.refreshAudioHealth(); return }
            self.currentAudioCaptureIssue = message
            self.onAudioCaptureIssue?(message)
        }
        segment.onSegmentSetAside = { [weak self, weak segment] stage in
            guard let self, let segment, self.currentSegment?.outputDirectory == segment.outputDirectory else { return }
            self.onSegmentSetAside?(stage)
        }
        segment.onScreenFailure = { [weak self, weak segment] failure in
            guard let self, let segment, self.currentSegment?.outputDirectory == segment.outputDirectory else { return }
            self.recordScreenFailure(failure)
        }
        segment.onFrameDelivered = { [weak self, weak segment] displayID in
            guard let self, let segment, self.currentSegment?.outputDirectory == segment.outputDirectory else { return }
            self.recordFrame(displayID: displayID)
        }
        segment.currentPreviewEpoch = currentPreviewEpoch
        segment.shouldDeliverLatestFrame = { [weak self, weak segment] isIdle in
            guard let self, let segment, self.currentSegment?.outputDirectory == segment.outputDirectory else { return false }
            return self.shouldDeliverLatestFrame?(isIdle) ?? true
        }
        segment.onLatestFrame = { [weak self, weak segment] image, streamGen, epoch in
            guard let self, let segment, self.currentSegment?.outputDirectory == segment.outputDirectory else { return }
            self.onLatestFrame?(image, streamGen, epoch)
        }
        segment.siteFrameGate = siteFrameGate
        segment.isSiteRuleActive = siteRuleActive
        currentSegment = segment

        // Start recording - convert to DisplayInfo for sendable compliance
#if DEBUG || SOLSTONE_TEST_SUPPORT
        let displayInfos = (sessionSources.contains(.screen) ? (displayInfosForTesting ?? displays.map { DisplayInfo(from: $0) }) : [])
#else
        let displayInfos = sessionSources.contains(.screen) ? displays.map { DisplayInfo(from: $0) } : []
#endif
        if sessionSources.contains(.screen) {
            if isDisplayMembershipKnown {
                requestedDisplayIDs = allowsEmptyDisplayConfigurationForTesting && displays.isEmpty
                    ? (requestedDisplayIDs.isEmpty ? [0] : requestedDisplayIDs)
                    : Set(displays.map(\.displayID))
            } else {
                requestedDisplayIDs = []
            }
            framedSinceFailure.removeAll()
            checkScreenFailureRecovery()
        } else if !(configuredSources?().contains(.screen) ?? false) {
            clearScreenFailure()
        }
        do {
            let startedSources = try await segment.start(
                sources: sessionSources,
                displayInfos: displayInfos,
                filters: sessionSources.contains(.screen) ? screenFilters : [:],
                mics: sessionSources.contains(.microphone) ? mics : [],
                micCaptureManager: sessionSources.contains(.microphone) ? micCaptureManager : nil,
                systemAudioCaptureManager: sessionSources.contains(.systemAudio) ? systemAudioCaptureManager : nil
            )
            try Task.checkCancellation()
            guard generation == segmentStartGeneration else { throw CancellationError() }
            // An audio-only session with microphone enabled begins even when no microphone is in yet:
            // none selected waits for one, and a selected one that failed is retried by recovery.
            // A persistent system-audio-only session rotating while recovering or awaiting rearm
            // also stays admitted without claiming active capture; a failed initial system-audio-only
            // session never commits with zero started sources.
            let allowsEmptyAudioStartup = (sessionSources.contains(.microphone) && sessionSources.isSubset(of: .audio))
                || (sessionSources == [.systemAudio]
                    && segment.hasSystemAudioCallbackAttached
                    && (systemAudioCaptureManager.hasUnresolvedInterruption || systemAudioCaptureManager.isRecoveringTransport)
                    && !systemAudioCaptureManager.hasPermissionDenial)
            guard !startedSources.isEmpty || allowsEmptyAudioStartup || segment.isIntakeClosed else {
                throw CaptureError.noSourcesAvailable
            }
            let sysAudioDenied = segment.systemAudioPermissionDenied || systemAudioCaptureManager.hasPermissionDenial
            if sysAudioDenied {
                sessionSources.remove(.systemAudio)
            }
            self.activeSources = sysAudioDenied ? startedSources.subtracting([.systemAudio]) : startedSources
            if state.isRecording {
                armProtectedVideoMonitoring()
            }
            if sessionSources.contains(.microphone) {
                let latest = selectedMicrophonesForSegment()
                if Set(latest.map(\.uid)) != Set(mics.map(\.uid)) {
                    reconcileMicrophoneSelection(duringStartup: true)
                }
            }
            self.onAudioCaptureIssue?(currentAudioCaptureIssue)
        } catch {
            guard generation == segmentStartGeneration else { throw error }
            currentSegment = nil
            await stopPersistentAudioForDiscard()
            await markIncompleteSegmentAsFailed(segmentDir)
            throw error
        }

        guard generation == segmentStartGeneration else { return }

        // Mark stream as ready after a short delay to allow capture to stabilize.
        streamReadyTask?.cancel()
        streamReadyTask = nil
        if activeSources.contains(.screen) {
            streamReadyTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let self, !Task.isCancelled, self.segmentStartGeneration == generation, self.state.isRecording, self.activeSources.contains(.screen) else { return }
                await self.windowExclusionManager.streamBecameReady()
            }
        } else {
            stopWindowExclusion()
        }

        // Schedule segment rotation
        scheduleSegmentRotation()
    }

    private func scheduleSegmentRotation() {
        stopSegmentRotation()
        let revision = segmentTimerRevision
        let interval = Self.timeUntilNextSegmentBoundary()
        segmentTimer = CaptureTimer.schedule(interval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor in
                await self?.deliverSegmentBoundary(revision: revision)
            }
        }
        Logger.capture.info("Next segment rotation in \(Int(interval), privacy: .public) seconds")
    }

    private func stopSegmentRotation() {
        segmentTimerRevision &+= 1
        segmentTimer?.invalidate()
        segmentTimer = nil
    }

    private func deliverSegmentBoundary(revision: UInt64) async {
        guard segmentTimerRevision == revision, state.isRecording else { return }
        await lifecycleManager.enqueue(.rotate(reason: .boundary), admission: { [weak self] in
            guard let self else { return false }
            return self.segmentTimerRevision == revision && self.state.isRecording
        })
    }

    internal func scheduledBoundaryDeliveryForTesting() -> @MainActor @Sendable () async -> Void {
        scheduleSegmentRotation()
        let revision = segmentTimerRevision
        return { [weak self] in await self?.deliverSegmentBoundary(revision: revision) }
    }

    private func startHeartbeat() {
        stopHeartbeat()
        let revision = heartbeatTimerRevision
        heartbeatTimer = CaptureTimer.schedule(interval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.heartbeatTimerRevision == revision else { return }
                self.handleHeartbeatTick()
            }
        }
        heartbeatTimer?.tolerance = 30.0
        livenessTimer = CaptureTimer.schedule(interval: Self.livenessInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.heartbeatTimerRevision == revision else { return }
                self.handleLivenessTick()
            }
        }
        livenessTimer?.tolerance = 1.0
    }

    /// Drives every selected source back toward capture without owner action.
    /// The recovery manager's per-source backoff bounds churn.
    internal func handleLivenessTick() {
        guard state.isRecording else { return }
        if sessionSources.contains(.microphone), let segment = currentSegment {
            for uid in segment.activeMicrophoneUIDs() {
                guard let capture = micCaptureManager.getCapture(for: uid), !capture.isRecoveringConfiguration,
                      let silent = capture.secondsSinceLastTap else { continue }
                if silent <= Self.microphoneStallSeconds { audioRecovery.noteHealthy(uid); continue }
                Logger.capture.warning("Microphone \(uid, privacy: .public) delivered nothing for \(Int(silent), privacy: .public)s; rebuilding")
                audioRecovery.noteUnhealthy(uid)
                segment.recordMicrophoneStall(deviceUID: uid)
            }
        }
        if sessionSources.contains(.systemAudio) {
            if systemAudioCaptureManager.hasUnresolvedInterruption { audioRecovery.noteUnhealthy(Self.systemAudioSourceID) }
            else { audioRecovery.noteHealthy(Self.systemAudioSourceID) }
        }
        reconcileAudioSources()
        onLivenessTick?()
    }

    /// Starts any selected source that isn't capturing and whose backoff allows it.
    internal func reconcileAudioSources() {
        guard state.isRecording else { return }
        if sessionSources.contains(.microphone) { reconcileMicrophoneSelection(restartFailed: true) }
        if sessionSources.contains(.systemAudio) {
            if systemAudioCaptureManager.needsRearm {
                if audioRecovery.canAttempt(Self.systemAudioSourceID) {
                    audioRecovery.noteAttempt(Self.systemAudioSourceID, kind: .system)
                    systemAudioCaptureManager.rearm()
                }
            } else if systemAudioCaptureManager.isRunning,
                      !systemAudioCaptureManager.hasUnresolvedInterruption,
                      !systemAudioCaptureManager.isRecoveringTransport,
                      currentSegment?.hasSystemAudioCallbackAttached == true {
                let inserted = activeSources.insert(.systemAudio).inserted
                if inserted {
                    armProtectedVideoMonitoring()
                    Task { @MainActor [weak self] in
                        await self?.checkProtectedVideo()
                    }
                }
            }
        }
        refreshAudioHealth()
    }

    /// Names each selected source that is not coming through now, or that dropped out
    /// earlier in this segment and is back. Owner choices and unplugged devices never alarm.
    internal func refreshAudioHealth() {
        guard state.isRecording, let segment = currentSegment else { return }
        var recovering: [String] = []
        if sessionSources.contains(.systemAudio), systemAudioCaptureManager.hasUnresolvedInterruption { recovering.append(Self.systemAudioSourceID) }
        var devicesByUID: [String: AudioInputDevice]?
        func lookupDevices() -> [String: AudioInputDevice] {
            if let devicesByUID { return devicesByUID }
            let map = Dictionary(microphoneDevices().map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })
            devicesByUID = map
            return map
        }
        if sessionSources.contains(.microphone) {
            let nonCapturing = micCaptureManager.selectedDeviceUIDs.filter { uid in
                micCaptureManager.getCapture(for: uid)?.isCapturing != true
            }
            if !nonCapturing.isEmpty {
                let devices = lookupDevices()
                recovering += nonCapturing.filter { uid in
                    guard let device = devices[uid] else { return false }
                    let choice = microphoneChoiceProvider?(uid)
                    return classifyMicrophone(device: device, choice: choice, layoutResult: layoutReader(device.id)) == .admitted
                }
            }
        }
        let recovered = segment.sourcesWithLoss().filter { !recovering.contains($0) }
        let needsMicNames = recovering.contains { $0 != Self.systemAudioSourceID }
            || recovered.contains { $0 != Self.systemAudioSourceID }
        let names = needsMicNames ? lookupDevices().mapValues(\.name) : [:]
        let name: (String) -> String = { $0 == Self.systemAudioSourceID ? UICopy.AUDIO_SOURCE_SYSTEM : (names[$0] ?? UICopy.AUDIO_SOURCE_MICROPHONE) }
        let message = UICopy.audioIssue(recovering: recovering.map(name), recovered: recovered.map(name))
        // The note names `recovering` when any source is, otherwise `recovered`.
        let named = recovering.isEmpty ? recovered : recovering
        var about: CaptureSources = []
        if named.contains(Self.systemAudioSourceID) { about.insert(.systemAudio) }
        if named.contains(where: { $0 != Self.systemAudioSourceID }) { about.insert(.microphone) }
        let note = message.map { AudioHealthNote(text: $0, sources: about) }
        if note != currentAudioHealthNote { currentAudioHealthNote = note }
    }

    internal func handleHeartbeatTick() {
        let segmentName = currentSegment?.outputDirectory.lastPathComponent ?? "none"
        let sysAudio = systemAudioCaptureManager.isRunning ? "running" : "stopped"
        if siteRuleActive {
            Logger.capture.info("[Heartbeat] state=\(self.state.label, privacy: .public) displays=\(self.displays.count, privacy: .public) segment=\(segmentName, privacy: .public) rotation_in=\(Int(self.segmentTimeRemaining), privacy: .public)s sysaudio=\(sysAudio, privacy: .public) sites held=\(self.siteFrameGate.heldCount, privacy: .public) rel=\(self.siteFrameGate.relCount, privacy: .public) cov=\(self.siteFrameGate.covCount, privacy: .public) gap=\(self.siteFrameGate.gapCount, privacy: .public) hold=\(self.siteFrameGate.holdDropCount, privacy: .public) time=\(self.siteFrameGate.timeDropCount, privacy: .public) stall=\(self.siteFrameGate.stallCount, privacy: .public) end=\(self.siteFrameGate.endCount, privacy: .public) panel=\(self.siteFrameGate.panelDropCount, privacy: .public)")
        } else {
            Logger.capture.info("[Heartbeat] state=\(self.state.label, privacy: .public) displays=\(self.displays.count, privacy: .public) segment=\(segmentName, privacy: .public) rotation_in=\(Int(self.segmentTimeRemaining), privacy: .public)s sysaudio=\(sysAudio, privacy: .public)")
        }
        recoveryCoordinator.scheduleDetached(excludingActiveSegment: currentSegment?.outputDirectory.standardizedFileURL.path)
    }

    private func stopHeartbeat() {
        heartbeatTimerRevision &+= 1
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        livenessTimer?.invalidate()
        livenessTimer = nil
        audioRecovery.cancelWake()
    }

    private func finalizeActiveSegmentForTransition(stopAudio: Bool) async -> URL? {
        stopWindowExclusion()
        stopSegmentRotation()
        stopHeartbeat()
        currentAudioHealthNote = nil

        var result: SegmentCaptureResult?
        if let segment = currentSegment {
            segment.cutAudio()
            result = await finishSegmentCapture(segment)
            currentSegment = nil
            if let result {
                await finalizer.enqueue(result)
            }
        }

        if stopAudio {
            micCaptureManager.stopAll()
            await systemAudioCaptureManager.stop()
        }

        return result?.segmentDirectory
    }

    private func discardCurrentSegmentWithoutEnqueue(matching expectedDirectory: URL?) async -> URL? {
        guard let segment = currentSegment else { return nil }
        let segmentDirectory = segment.outputDirectory
        if let expectedDirectory, segmentDirectory != expectedDirectory {
            return nil
        }

        // The finish stops every display before the audio, which can take seconds.
        segment.cutAudio()
        _ = await segment.finishCapture()
        if currentSegment?.outputDirectory == segmentDirectory {
            currentSegment = nil
        }
        stopSegmentRotation()
        return segmentDirectory
    }

    /// Ends a segment that was never committed. Its folder is marked before the audio teardown, which
    /// can be slow, so recovery can't take it for one a crash left behind.
    @discardableResult
    private func discardRejectedSegment(matching expectedDirectory: URL? = nil) async -> URL? {
        let directory = await discardCurrentSegmentWithoutEnqueue(matching: expectedDirectory)
        if let directory { await markDiscardedSegmentFailedAndRecover(directory) }
        await stopPersistentAudioForDiscard()
        return directory
    }

    private func stopPersistentAudioForDiscard() async {
        micCaptureManager.stopAll()
        await systemAudioCaptureManager.stop()
    }

    private func markDiscardedSegmentFailedAndRecover(_ segmentDir: URL) async {
        await markIncompleteSegmentAsFailed(segmentDir)
        recoveryCoordinator.scheduleDetached(excludingActiveSegment: currentSegment?.outputDirectory.standardizedFileURL.path)
    }

    internal func enterNoDisplayRecovery() async {
        clearScreenFailure()
        _ = await finalizeActiveSegmentForTransition(stopAudio: true)
        transitionToError(
            MacStrings.macos_capture_alldisplays(),
            error: CaptureError.noDisplaysAvailable,
            trigger: "no_displays",
            sources: .screen
        )
    }

    private static func sanitizedOwnerErrorMessage(for error: Error) -> String? {
        if isPermissionError(error) {
            return nil
        }
        if let captureError = error as? CaptureError, captureError == .noDisplaysAvailable {
            return MacStrings.macos_capture_alldisplays()
        }
        return UICopy.SETTINGS_OBSERVATION_RECOVERY_FALLBACK
    }

    private func transitionToError(_ message: String, error: Error, trigger: String, sources: CaptureSources? = nil) {
        disarmProtectedVideoMonitoring()
        stopWindowExclusion()
        dropProtectedVideoNotesIfNeeded()
        let oldState = state.label
        let resolvedSources: CaptureSources
        if let sources, !sources.isEmpty {
            resolvedSources = sources
        } else if let captureError = error as? CaptureError, captureError == .noDisplaysAvailable {
            resolvedSources = .screen
        } else if trigger == "recovery_failed", !lastErrorSources.isEmpty {
            resolvedSources = lastErrorSources
        } else if !activeSources.isEmpty {
            resolvedSources = activeSources
        } else if !sessionSources.isEmpty {
            resolvedSources = sessionSources
        } else {
            resolvedSources = .all
        }
        lastErrorSources = resolvedSources
        lastOwnerErrorMessage = Self.sanitizedOwnerErrorMessage(for: error)
        state = .error(message)
        Logger.capture.info("[State] \(oldState, privacy: .public) -> error (trigger: \(trigger, privacy: .public), error: \(message, privacy: .public))")
        if trigger != "recovery_failed" {
            lifecycleManager.startRecoveryIfNeeded(error: error)
        }
        onStateChanged?(state)
    }

    private func transitionFailure(for error: Error) -> TransitionFailure {
        let denied = permissionDeniedSources(for: error)
        return TransitionFailure(
            message: error.localizedDescription,
            isPermissionError: !denied.isEmpty,
            permissionDeniedSources: denied
        )
    }

    /// Calculate seconds until the next 5-minute clock boundary
    private static func timeUntilNextSegmentBoundary() -> TimeInterval {
        let now = Date()
        let calendar = Calendar.current
        let components = calendar.dateComponents([.minute, .second], from: now)
        let minute = components.minute ?? 0
        let second = components.second ?? 0

        // Calculate seconds into the current 5-minute block
        let segmentMinutes = Int(SegmentWriter.segmentDuration / 60)
        let minutesIntoBlock = minute % segmentMinutes
        let secondsIntoBlock = (minutesIntoBlock * 60) + second

        // Time until next boundary
        let secondsUntilNext = Int(SegmentWriter.segmentDuration) - secondsIntoBlock

        // If we're exactly on a boundary, schedule for full duration
        return secondsUntilNext == 0 ? SegmentWriter.segmentDuration : TimeInterval(secondsUntilNext)
    }

    private func finishSegmentCapture(_ segment: any CaptureSegmentWriting) async -> SegmentCaptureResult? {
        onSegmentCaptureEnding?(segment.outputDirectory)
        return await segment.finishCapture()
    }

    private func logSegmentSummary(_ result: SegmentCaptureResult) {
        let dir = result.segmentDirectory
        do {
            let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])
            let totalBytes = files.compactMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }.reduce(0, +)
            let totalMB = Double(totalBytes) / 1_048_576.0
            Logger.capture.info("[Segment] Finished \(dir.lastPathComponent, privacy: .public): \(files.count, privacy: .public) files, \(String(format: "%.1f", totalMB), privacy: .public) MB")
        } catch {
            Logger.capture.info("[Segment] Finished \(dir.lastPathComponent, privacy: .public): unable to read directory")
        }
    }

    private func reapAbandonedStart(generationAtSpawn: Int, abandonedDir: URL) async {
        guard segmentStartGeneration == generationAtSpawn + 1 else { return }
        _ = await discardCurrentSegmentWithoutEnqueue(matching: abandonedDir)
        await stopPersistentAudioForDiscard()
    }

    /// A display reconfiguration (a Screen Sharing viewer joining or leaving, a display
    /// waking) arrives as a burst of notifications over a few seconds. Acting on each one
    /// cut a segment per intermediate display set, so act once the burst has gone quiet.
    internal func noteScreenParametersChanged() {
        pendingDisplayChange?.cancel()
        let settle = displayChangeSettleDelay
        pendingDisplayChange = Task { @MainActor [weak self] in
            try? await Task.sleep(for: settle)
            guard !Task.isCancelled, let self else { return }
            self.pendingDisplayChange = nil
            await self.handleDisplayChange()
        }
    }

    internal func handleDisplayChange() async {
        guard state.isRecording, sessionSources.contains(.screen) else {
            if sessionSources.contains(.screen) {
                await lifecycleManager.noteDisplayChange()
            }
            return
        }

        Logger.capture.info("Display configuration changed")

        do {
            let oldIDs = Set(displays.map { $0.displayID })
            try await rebuildDisplaysAndFilters()
            guard state.isRecording, sessionSources.contains(.screen), !Task.isCancelled else { return }
            let newIDs = Set(displays.map { $0.displayID })

            if oldIDs != newIDs {
                Logger.capture.info("Display set changed, rotating segment")
                await enqueueTransition(.rotate(reason: .displayChange))
            }
        } catch CaptureError.noDisplaysAvailable {
            guard sessionSources.contains(.screen), !Task.isCancelled else { return }
            let error = CaptureError.noDisplaysAvailable
            if sessionSources.intersects(.audio) {
                Logger.capture.warning("No displays available after display change; continuing selected audio: \(error.localizedDescription, privacy: .public)")
                isDisplayMembershipKnown = false
                requestedDisplayIDs.removeAll()
                displays.removeAll()
                filtersByDisplayID.removeAll()
                recordScreenFailure(.couldNotStart)
                await enqueueTransition(.rotate(reason: .displayChange))
            } else {
                Logger.capture.error("No displays available after display change: \(error.localizedDescription, privacy: .public)")
                await enterNoDisplayRecovery()
            }
        } catch {
            guard sessionSources.contains(.screen), !Task.isCancelled else { return }
            Logger.capture.warning("Failed to get updated display list: \(error, privacy: .public)")
            isDisplayMembershipKnown = false
            requestedDisplayIDs.removeAll()
            recordScreenFailure(.stopped)
        }
    }



    // MARK: - Test Support

    #if DEBUG || SOLSTONE_TEST_SUPPORT
    internal func useAudioRecoveryForTesting(_ recovery: AudioRecoveryManager) {
        audioRecovery.cancelWake()
        audioRecovery = recovery
        recovery.onWake = { [weak self] in self?.reconcileAudioSources() }
    }
    #endif

    internal func seedRecordingForTesting(currentSegment: any CaptureSegmentWriting, sources: CaptureSources = .all) {
        self.currentSegment = currentSegment
        self.activeSources = sources
        self.sessionSources = sources
        state = .recording
    }

    internal var rotationTimeoutSecondsForTesting: TimeInterval {
        rotationTimeoutSeconds
    }

    internal var hasSegmentTimerForTesting: Bool {
        segmentTimer != nil
    }

    internal var hasHeartbeatTimerForTesting: Bool {
        heartbeatTimer != nil
    }

    internal var queuedIntentSnapshotForTesting: [IntentSnapshot] {
        lifecycleManager.queuedIntentSnapshotForTesting
    }

    internal var inFlightIntentForTesting: IntentSnapshot? {
        lifecycleManager.inFlightIntentForTesting
    }

    internal var lastVetoReasonForTesting: VetoReason? {
        lifecycleManager.lastVetoReasonForTesting
    }

    internal func nowForTesting() -> Date {
        now()
    }

    internal var currentSegmentForTesting: (any CaptureSegmentWriting)? {
        currentSegment
    }

#if DEBUG || SOLSTONE_TEST_SUPPORT
    internal var isSystemAudioRunningForTesting: Bool {
        systemAudioCaptureManager.isRunning
    }
#endif

    // MARK: - Errors

    public enum CaptureError: Error, LocalizedError {
        case noDisplaysAvailable
        case notInitialized
        case noSourcesAvailable

        public var errorDescription: String? {
            switch self {
            case .noDisplaysAvailable:
                return MacStrings.macos_capture_nodisplays()
            case .noSourcesAvailable:
                return UICopy.SOURCES_UNAVAILABLE
            case .notInitialized:
                return MacStrings.macos_capture_notinitialized()
            }
        }
    }
}

// MARK: - CaptureLifecycleDelegate

extension CaptureManager: CaptureLifecycleDelegate {
    var lifecycleCurrentState: CaptureManager.State { state }
    var lifecycleOwnerPauseIsHeld: Bool { lifecycleManager.ownerPauseIsHeld() }
    /// The owner's Pause, a locked screen or sleep. This asks for the lock itself: a missed unlock
    /// notice must not keep capture off.
    var lifecycleHoldIsOn: Bool {
        lifecycleOwnerPauseIsHeld || lifecycleManager.isScreenLocked() || !lifecycleManager.isMachineAwake
    }
    var lifecycleIntakeIsClosed: Bool { currentSegment?.isIntakeClosed ?? false }

    func lifecycleCloseIntakeForHold() {
        currentSegment?.closeIntake()
    }

    private var startVeto: StartResult {
        lifecycleHoldIsOn && !lifecycleOwnerPauseIsHeld ? .vetoedScreenLocked : .vetoedOwnerPause
    }

    func lifecycleStartCapture(
        reason: StartReason,
        sources: CaptureSources,
        disabledMicUIDs: Set<String>,
        enabledMicUIDs: Set<String>,
        shouldVetoCommit: @escaping @MainActor () -> Bool
    ) async throws -> StartResult {
        dropProtectedVideoNotesIfNeeded()
        guard !lifecycleHoldIsOn else { return startVeto }
        guard !sources.isEmpty else {
            throw transitionFailure(for: CaptureError.notInitialized)
        }
        // Starting is an owner action: every source gets an immediate try.
        audioRecovery.reset()
        if let current = microphoneSelectionProvider?() {
            self.disabledMicUIDs = current.disabled
            self.enabledMicUIDs = current.enabled
        } else if !hasLiveMicrophoneSelection {
            self.disabledMicUIDs = disabledMicUIDs
            self.enabledMicUIDs = enabledMicUIDs
        }
        self.sessionSources = sources
        self.activeSources = []

        do {
            recoveryCoordinator.scheduleDetached(excludingActiveSegment: currentSegment?.outputDirectory.standardizedFileURL.path)

            // Clear any stale recovery state (e.g., user manually restarted while paused from sleep/lock).
            lifecycleManager.resetLifecyclePendingState(stopRecovery: false)

            // Ensure storage directory exists.
            try storageManager.ensureBaseDirectoryExists()

            if sources.contains(.screen) && !allowsEmptyDisplayConfigurationForTesting {
                do {
                    try await rebuildDisplaysAndFilters()
                } catch {
                    // A locked or sleeping Mac may have no display to list.
                    guard !lifecycleHoldIsOn else { throw CancellationError() }
                    isDisplayMembershipKnown = false
                    requestedDisplayIDs.removeAll()
                    displays.removeAll()
                    filtersByDisplayID.removeAll()
                    recordScreenFailure(.couldNotStart)
                    guard sources.intersects(.audio) else { throw error }
                    Logger.capture.warning("Screen initialization failed; starting selected audio: \(error, privacy: .public)")
                }
            }

            // Start first segment.
            try await startNewSegment()
        } catch {
            self.activeSources = []
            if lifecycleHoldIsOn || (error is CancellationError && !Task.isCancelled) {
                stopWindowExclusion()
                return startVeto
            }
            throw transitionFailure(for: error)
        }

        if shouldVetoCommit() || lifecycleHoldIsOn || lifecycleIntakeIsClosed {
            stopWindowExclusion()
            await discardRejectedSegment()
            self.activeSources = []
            return startVeto
        }

        // Keep requested sources across temporary loss, except system audio when
        // kTCCServiceAudioCapture was denied/revoked during startup (admission ended).
        var committedSessionSources = activeSources.union(sources)
        if currentSegment?.systemAudioPermissionDenied == true || systemAudioCaptureManager.hasPermissionDenial {
            committedSessionSources.remove(.systemAudio)
        }
        sessionSources = committedSessionSources

        let oldState = state.label
        state = .recording
        Logger.capture.info("[State] \(oldState, privacy: .public) -> \(self.state.label, privacy: .public) (trigger: \(reason.trigger, privacy: .public))")
        onStateChanged?(state)
        startHeartbeat()
        armProtectedVideoMonitoring()

        Logger.capture.info("Started recording session (\(self.activeSources.logDescription, privacy: .public)) with \(self.displays.count, privacy: .public) display(s)")
        return .committed
    }

    func lifecycleResetForRestartFromError() async {
        disarmProtectedVideoMonitoring()
        Logger.capture.info("[Executor] resetting for restart from error")
        stopWindowExclusion()

        stopSegmentRotation()
        stopHeartbeat()
        lifecycleManager.resetLifecyclePendingState(stopRecovery: true)

        if let segment = currentSegment {
            let result = await finishSegmentCapture(segment)
            currentSegment = nil
            if let result {
                await finalizer.enqueue(result)
            }
        }

        micCaptureManager.stopAll()
        await systemAudioCaptureManager.stop()
    }

    func lifecycleStartFromErrorFailed(_ failure: TransitionFailure) {
        lifecycleManager.noteStartFromErrorFailed(isPermissionError: failure.isPermissionError)
    }

    func lifecycleStopCapture(reason: StopReason) async {
        let shouldRecordUserStoppedFailure = reason == .userStopped
            && (configuredSources?().contains(.screen) ?? sessionSources.contains(.screen))
        disarmProtectedVideoMonitoring()
        dropProtectedVideoNotesIfNeeded()
        stopWindowExclusion()

        // Cancel timers.
        stopSegmentRotation()
        stopHeartbeat()
        lifecycleManager.resetLifecyclePendingState(stopRecovery: true)

        // Finish current segment and enqueue remix before tearing down persistent captures.
        if let segment = currentSegment {
            let result = await finishSegmentCapture(segment)
            currentSegment = nil
            if let result {
                await finalizer.enqueue(result)
            }
        }

        // Stop all persistent captures (only when fully stopping recording).
        micCaptureManager.stopAll()
        await systemAudioCaptureManager.stop()

        if shouldRecordUserStoppedFailure {
            recordScreenFailure(.stopped)
        }

        activeSources = []
        sessionSources = []
        let oldState = state.label
        state = .idle
        Logger.capture.info("[State] \(oldState, privacy: .public) -> \(self.state.label, privacy: .public) (trigger: \(reason.trigger, privacy: .public))")
        onStateChanged?(state)

        Logger.capture.info("Stopped recording")
    }

    func lifecycleRotateSegment(
        reason: RotateReason,
        shouldVetoCommit: @escaping @MainActor () -> Bool
    ) async -> RotationResult {
        Logger.capture.info("Rotating segment...")

        // Create new segment directory FIRST.
        let newSegmentDir: URL
        let newTimePrefix: String
        do {
            (newSegmentDir, newTimePrefix) = try storageManager.createSegmentDirectory(
                segmentStartTime: now(),
                timeZone: captureZoneForNewSegment()
            )
        } catch {
            // The old segment ends here, so nothing later takes it for one that was never kept.
            _ = await finalizeActiveSegmentForTransition(stopAudio: true)
            transitionToError(MacStrings.macos_capture_directory(error.localizedDescription), error: error, trigger: "rotation_failed")
            Logger.capture.error("Failed to rotate segment: \(error, privacy: .public)")
            return .failed(transitionFailure(for: error))
        }

        // The old segment's audio stops at one cutoff, which is also the new
        // segment's origin; audio after it is held until the new writers attach.
        // Whatever no new writer claims is dropped when the rotation ends.
        let audioHandoff = AudioRotationHandoff()
        defer { audioHandoff.discard() }
        var oldResult: SegmentCaptureResult?
        if let segment = currentSegment {
            segment.handOffAudio(to: audioHandoff)
            oldResult = await finishSegmentCapture(segment)
        }
        if let oldResult {
            logSegmentSummary(oldResult)
        }

        /// A pause, lock or stop is queued and will end this capture. It finishes the old segment
        /// too, unless the new one has already taken its place.
        @MainActor func supersede() async -> RotationResult {
            Logger.capture.info("Segment rotation superseded by pause/lock; bailing without a new segment")
            stopWindowExclusion()
            audioHandoff.discard()
            if currentSegment?.outputDirectory == newSegmentDir {
                await discardRejectedSegment(matching: newSegmentDir)
            } else if FileManager.default.fileExists(atPath: newSegmentDir.path) {
                await markDiscardedSegmentFailedAndRecover(newSegmentDir)
            }
            if currentSegment == nil, let oldResult {
                await finalizer.enqueue(oldResult)
            }
            return .superseded
        }

        if shouldVetoCommit() { return await supersede() }

        let generationAtSpawn = segmentStartGeneration
        let startTask = Task { @MainActor in
            let availableMics = self.sessionSources.contains(.microphone) ? self.selectedMicrophonesForSegment() : []
            try await self.startNewSegmentWithDirectory(
                newSegmentDir,
                timePrefix: newTimePrefix,
                mics: availableMics,
                audioHandoff: audioHandoff,
                isHeld: shouldVetoCommit
            )
        }

        do {
            try await withTimeout(seconds: rotationTimeoutSeconds) { @MainActor in
                try await startTask.value
            }
        } catch is TimeoutError {
            startTask.cancel()
            Logger.capture.error("[Rotation] Segment rotation timed out after \(Int(self.rotationTimeoutSeconds), privacy: .public)s; tearing down abandoned start and arming recovery (trigger: rotation_timeout)")
            _ = await discardCurrentSegmentWithoutEnqueue(matching: newSegmentDir)
            currentSegment = nil
            await stopPersistentAudioForDiscard()
            await markDiscardedSegmentFailedAndRecover(newSegmentDir)
            transitionToError(
                MacStrings.macos_capture_rotationtimeout(),
                error: TimeoutError(seconds: rotationTimeoutSeconds),
                trigger: "rotation_timeout"
            )
            Task { @MainActor [weak self] in
                _ = await startTask.result
                await self?.reapAbandonedStart(generationAtSpawn: generationAtSpawn, abandonedDir: newSegmentDir)
            }
            if let oldResult {
                await finalizer.enqueue(oldResult)
            }
            return .timedOut
        } catch {
            if shouldVetoCommit() { return await supersede() }
            transitionToError(MacStrings.macos_capture_newsegment(error.localizedDescription), error: error, trigger: "rotation_failed")
            Logger.capture.error("Failed to start new segment: \(error, privacy: .public)")
            currentSegment = nil
            if let oldResult {
                await finalizer.enqueue(oldResult)
            }
            return .failed(transitionFailure(for: error))
        }

        if shouldVetoCommit() { return await supersede() }

        if let oldResult {
            await finalizer.enqueue(oldResult)
        }
        return .committed
    }

    func lifecyclePauseCapture(reason: PauseReason, stopAudio: Bool) async -> URL? {
        let completedURL = await finalizeActiveSegmentForTransition(stopAudio: stopAudio)

        let oldState = state.label
        var newReasons = state.pausedReasons.union([reason])
        // The owner may have resumed while this waited its turn.
        if reason != .user, !lifecycleOwnerPauseIsHeld { newReasons.remove(.user) }
        state = .paused(reasons: newReasons)
        if [.user, .lock, .sleep].contains(reason) {
            // No check runs during sleep, and a short hold can fall between two checks.
            noteStore.closeForHold()
        }
        Logger.capture.info("[State] \(oldState, privacy: .public) -> \(self.state.label, privacy: .public) reasons=[\(renderPauseReasons(newReasons), privacy: .public)] (trigger: \(reason.trigger, privacy: .public))")
        onStateChanged?(state)
        armProtectedVideoMonitoring()

        return completedURL
    }

    func lifecycleApplyResumeReason(_ reason: ResumeReason) -> ResumeResolution {
        let currentReasons = state.pausedReasons
        var remainingReasons = currentReasons.subtracting(reason.clearsPauseReasons)
        // A reason can outlast its hold when a pause and a resume cross. Nothing else would clear it.
        if !lifecycleOwnerPauseIsHeld { remainingReasons.remove(.user) }
        if reason == .user || reason == .pauseDeadline {
            if !lifecycleManager.isActivityScreenLocked { remainingReasons.remove(.lock) }
            if lifecycleManager.isMachineAwake { remainingReasons.remove(.sleep) }
        }

        if remainingReasons.isEmpty {
            return .readyToResume(restore: currentReasons)
        }

        let oldState = state.label
        state = .paused(reasons: remainingReasons)
        Logger.capture.info("[State] \(oldState, privacy: .public) -> \(self.state.label, privacy: .public) reasons=[\(renderPauseReasons(remainingReasons), privacy: .public)] (trigger: \(reason.trigger, privacy: .public))")
        onStateChanged?(state)
        armProtectedVideoMonitoring()
        return .stayedPaused
    }

    func lifecyclePrepareResume(trigger: String, writeProtectedVideoNote: Bool = false) async throws {
        try Task.checkCancellation()
        // Resume, wake and unlock all re-arm every source immediately.
        audioRecovery.reset()
        recoveryCoordinator.scheduleDetached(excludingActiveSegment: currentSegment?.outputDirectory.standardizedFileURL.path)

        if sessionSources.contains(.screen) && !allowsEmptyDisplayConfigurationForTesting {
            do {
                try await withTimeout(seconds: 10) { @MainActor in
                    try await self.rebuildDisplaysAndFilters()
                }
            } catch {
                guard !(error is CancellationError), !lifecycleHoldIsOn else { throw error }
                isDisplayMembershipKnown = false
                requestedDisplayIDs.removeAll()
                displays.removeAll()
                filtersByDisplayID.removeAll()
                recordScreenFailure(.couldNotStart)
                guard sessionSources.intersects(.audio) else { throw error }
                Logger.capture.warning("Screen resume failed; resuming selected audio: \(error, privacy: .public)")
            }
        }

        #if DEBUG || SOLSTONE_TEST_SUPPORT
        try await beforeResumeNativeStartForTesting?()
        #endif
        try Task.checkCancellation()
        try await startNewSegment(writeProtectedVideoNote: writeProtectedVideoNote)
    }

    func lifecycleCommitResume(trigger: String) {
        let oldState = state.label
        state = .recording
        Logger.capture.info("[State] \(oldState, privacy: .public) -> \(self.state.label, privacy: .public) (trigger: \(trigger, privacy: .public))")
        onStateChanged?(state)
        startHeartbeat()
        armProtectedVideoMonitoring()
    }

    private var protectedVideoApplies: Bool {
        if state.isRecording {
            if activeSources.intersects([.screen, .systemAudio]) {
                return true
            }
            // When computer sound failed transiently at start alongside microphone, its
            // callback remains attached for recovery into this segment; keep protected-video
            // monitoring armed so recovery cannot record through protected video before the
            // next liveness tick.
            return sessionSources.contains(.systemAudio) && (currentSegment?.hasSystemAudioCallbackAttached == true)
        }
        return sessionSources.intersects([.screen, .systemAudio])
    }

    func lifecycleProtectedVideoOnScreen(for requestedSources: CaptureSources?) -> Bool {
        let applies: Bool
        if let requestedSources {
            applies = requestedSources.intersects([.screen, .systemAudio])
        } else if state.isRecording || state.isPaused {
            applies = protectedVideoApplies
        } else if !sessionSources.isEmpty {
            applies = sessionSources.intersects([.screen, .systemAudio])
        } else {
            applies = configuredSources?().intersects([.screen, .systemAudio]) ?? false
        }
        return protectedVideoOnScreen(sourcesIncludeScreen: applies)
    }

    func lifecycleProtectedVideoOnScreen() -> Bool {
        lifecycleProtectedVideoOnScreen(for: nil)
    }

    func lifecycleHoldForProtectedVideo() {
        stopWindowExclusion()
        let oldState = state.label
        state = .paused(reasons: [.protectedVideo])
        Logger.capture.info("[State] \(oldState, privacy: .public) -> \(self.state.label, privacy: .public) reasons=[\(renderPauseReasons([.protectedVideo]), privacy: .public)] (trigger: protectedVideo)")
        onStateChanged?(state)
        armProtectedVideoMonitoring()
    }

    func lifecycleAbortPreparedResume(restore: Set<PauseReason>?, trigger: String) async {
        stopWindowExclusion()
        if let abortedDirectory = await discardRejectedSegment() {
            Logger.capture.info("[Event] \(trigger, privacy: .public): aborted prepared resume segment \(abortedDirectory.lastPathComponent, privacy: .public)")
        } else {
            Logger.capture.info("[Event] \(trigger, privacy: .public): aborting prepared resume with no active segment")
            recoveryCoordinator.scheduleDetached(excludingActiveSegment: currentSegment?.outputDirectory.standardizedFileURL.path)
        }

        let oldState = state.label
        let reasons = restore?.isEmpty == false ? restore! : Set<PauseReason>([.lock])
        state = .paused(reasons: reasons)
        Logger.capture.info("[State] \(oldState, privacy: .public) -> \(self.state.label, privacy: .public) reasons=[\(renderPauseReasons(reasons), privacy: .public)] (trigger: \(trigger, privacy: .public)_aborted)")
        onStateChanged?(state)
        armProtectedVideoMonitoring()
    }

    func lifecycleTransitionToError(message: String, error: Error, trigger: String) {
        transitionToError(message, error: error, trigger: trigger)
    }

    func lifecycleProcessSegment(_ url: URL, useSleepActivity: Bool) {
        if useSleepActivity {
            let activity = ProcessInfo.processInfo.beginActivity(
                options: [.suddenTerminationDisabled, .automaticTerminationDisabled],
                reason: "Processing and uploading segment before sleep"
            )

            Task {
                Logger.capture.info("Starting processing and upload in background before sleep")
                await self.finalizer.waitForCompletion()
                Logger.capture.info("Processing and upload completed before sleep")
                ProcessInfo.processInfo.endActivity(activity)
            }
        } else {
            Task {
                Logger.capture.info("Waiting for segment processing after lock: \(url.lastPathComponent, privacy: .public)")
                await self.finalizer.waitForCompletion()
            }
        }
    }
}

/// An audio health note and the capture sources it is about: microphones, computer sound, or both.
public struct AudioHealthNote: Equatable, Sendable {
    public let text: String
    public let sources: CaptureSources
}
