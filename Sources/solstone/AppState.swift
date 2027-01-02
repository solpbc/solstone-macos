// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import Observation
import SwiftUI
import ServiceManagement
import UserNotifications
import WebKit
import os
import JournalLocalAccess
import JournalMarkKit
import SolstoneCore
import SolstoneSPL
import UpdateKit

/// Thread-safe holder for a debug setting value
/// Allows Sendable closures to read the current value
final class DebugSettingHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Bool

    var value: Bool {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }

    init(value: Bool) {
        self._value = value
    }
}

@MainActor
private final class AppStateBridgeTarget: @unchecked Sendable {
    weak var state: AppState?
}

/// Observable state for the entire application
@MainActor
@Observable
public final class AppState {
    internal static let terminationRemixDrainTimeoutSeconds: Double = 30

    /// Shared instance for app-wide access (registered by normal startup composition).
    nonisolated(unsafe) public static var shared: AppState?
    private static var snapshotAudioMonitorMode = false

    private static func makeAudioDeviceMonitor() -> AudioDeviceMonitor {
        if snapshotAudioMonitorMode {
            return AudioDeviceMonitor(startListening: false)
        }
        return AudioDeviceMonitor()
    }

    // MARK: - Managers

    public let capture: CaptureCoordinator
    public let pauseManager: PauseManager
    public let shortcutController: PauseShortcutController
    public let storageManager: StorageManager
    var activitySource: DesktopActivitySource?
    var sharedSources: SharedSources?
    var discoveryCatalog: JournalDiscoveryCatalogStore?
    /// The tiles client: tiles on or off, the pinned list, and unpinning. The tile view reads it too.
    var tilePins: TilePins?
    var glow: GlowController?
    /// This Mac's order for the cards on `home`, for the current pairing.
    private(set) var homeCardOrder: [String] = []
    @ObservationIgnored private var homeCardOrderScope: String?
    private static let obsidianLocalDiscoveryDismissedKey = "solstone.discovery.obsidianDismissed"
    @ObservationIgnored private var discoveryDefaults: UserDefaults?
    var obsidianLocalDiscoveryDismissed = false
    /// Shared rolling transfer-activity tracker across all upload transports.
    let transferActivity = TransferActivityTracker()
    /// Observed active-transfer and post-drain linger flags updated by `observeSyncPresentation()`.
    var syncPresentationActivelyTransferring = false
    var syncPresentationLingers = false
    @ObservationIgnored private var desktopSyncLinger = DesktopSyncLingerPresenter()
    @ObservationIgnored private var syncPresentationTimerTask: Task<Void, Never>?
    @ObservationIgnored private var syncPresentationStarted = false
    @ObservationIgnored var syncPresentationNowProvider: @MainActor () -> Date = { Date() }
    @ObservationIgnored private let sessionSyncWorker = FolderSyncWorker()
    @ObservationIgnored private let sessionSyncController = AgentSessionWorkerController()
    @ObservationIgnored private var lastSessionNudgeRoute: SharedSourceRoute?
    private var sessionGeneration = 0

    internal func applyAgentSessionsStatus(_ next: AgentSessionsStatus) {
        if agentSessions != next {
            agentSessions = next
        }
    }

    @discardableResult
    private func updateSessions(_ action: String, _ agent: String = "", token: String = "") async -> Bool {
        let generation = sessionGeneration
        let fresh: AgentSessionsStatus? = await AgentSessionBridge.call(action, agent, token: token)
        guard generation == sessionGeneration else { return false }
        if let fresh {
            applyAgentSessionsStatus(fresh)
            return true
        } else {
            var next = agentSessions
            next.claudeCode.error = next.claudeCode.isVisible || agent == "claude_code"
            next.codex.error = next.codex.isVisible || agent == "codex"
            next.claudeCode.busy = false
            next.codex.busy = false
            applyAgentSessionsStatus(next)
            return false
        }
    }

    private func startSessionWorker() {
        guard automaticObservationPipelineEnabled else { return }
        sessionSyncWorker.start { [weak self] () -> FolderSyncSchedule in
            guard let self else { return .stop }
            return await self.deliverSessions()
        }
    }

    internal func nudgeSessionWorker(refreshStatus: Bool = false) {
        if refreshStatus {
            sessionSyncController.requestStatusRefresh()
        }
        guard automaticObservationPipelineEnabled else { return }
        sessionSyncWorker.wake()
    }

    private func sessionsCurrent(_ generation: Int) -> Bool {
        generation == sessionGeneration && canOpenJournalForImport && !pauseManager.isPaused && !config.syncPaused && !Task.isCancelled
    }

    private func deliverSessions() async -> FolderSyncSchedule {
        let generation = sessionGeneration
        return await sessionSyncController.runPass(
            currentStatus: { [weak self] in self?.agentSessions ?? .empty },
            isDeliverable: { [weak self] in
                guard let self else { return false }
                return self.folderSourceClient != nil && self.sessionsCurrent(generation)
            },
            identity: { [weak self] in self?.currentJournalIdentity().fingerprint?.value },
            resolveAddress: { [weak self] in
                guard let self, case .url(let address) = await self.ingestBaseURLResolver.resolve() else { return nil }
                return address
            },
            updateStatus: { [weak self] action, agent, token in
                await self?.updateSessions(action, agent, token: token) ?? false
            },
            fetchCapabilities: { [weak self] address in
                guard let client = self?.folderSourceClient else { return nil }
                return try? await client.capabilities(serverURL: address)
            },
            deliverPending: { [weak self] address, identity, fetched in
                await self?.uploadPendingSessions(generation: generation, address: address, identity: identity, fetched: fetched)
            }
        )
    }

    private func uploadPendingSessions(generation: Int, address: String, identity: String, fetched: [String]??) async {
        guard let client = folderSourceClient else { return }
        let listed: [String]?
        if let fetched {
            listed = fetched
        } else {
            listed = try? await client.capabilities(serverURL: address)
        }
        guard sessionsCurrent(generation), currentJournalIdentity().fingerprint?.value == identity else { return }
        if let listed {
            let takes = listed.contains("agent_sessions_v2")
            if takes != (agentSessions.finals == true) {
                guard await updateSessions("finals", token: takes ? identity : "") else { return }
            }
        }
        let supported = listed ?? []
        guard supported.contains("agent_sessions_v1") else {
            if agentSessions.claudeCode.pending > 0 { _ = await AgentSessionBridge.trouble("claude_code") }
            if agentSessions.codex.pending > 0 { _ = await AgentSessionBridge.trouble("codex") }
            await updateSessions("status")
            return
        }
        while sessionsCurrent(generation),
              let item: AgentSessionBridge.Delivery = await AgentSessionBridge.call("next") {
            guard let ready: Bool = await AgentSessionBridge.call("ready", item.source), ready else { break }
            guard currentJournalIdentity().fingerprint?.value == identity else { break }
            let file = URL(fileURLWithPath: item.path)
            let result = await client.uploadFolderFile(
                file, serverURL: address, day: item.day, segment: item.segment, metadata: nil, source: item.source,
                bodyURL: file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString),
                isCurrent: { [weak self] in await self?.sessionsCurrent(generation) == true },
                classify: { @Sendable code, body in
                    guard (200...299).contains(code) else { return .retry }
                    return ObsidianDelivery.classify(statusCode: code, body: body)
                }
            )
            guard sessionsCurrent(generation), currentJournalIdentity().fingerprint?.value == identity else { break }
            if result == .delivered {
                guard await AgentSessionBridge.ack(item) else { break }
            } else if !(await AgentSessionBridge.trouble(item.source)) {
                break
            }
        }
        await updateSessions("status")
    }

    private var folderSourceClient: UploadClient?
    var obsidianSource: ObsidianVaultSource?
    var screenshotSource: ScreenshotSource?
    var photosSource: MacPhotosLibrarySource?
    var folderSource: FolderSource?
    var importSource: ImportSource?
    let journalPage = JournalPageKeeper()
    let journalChrome = JournalWindowChrome()
    let dashboardLock: DashboardDeviceLock
    @ObservationIgnored private var dashboardLockPairingState: DashboardLockPairingState = .untracked
    @ObservationIgnored let exportTransferManager = JournalExportTransferManager()
    var terminalSource: TerminalSource?
    var agentSessions: AgentSessionsStatus = .empty
    var agentSessionsInFlight: Set<String> = []
#if DEBUG || SOLSTONE_TEST_SUPPORT
    @ObservationIgnored var agentSessionsActionHandler: (@MainActor (String, String) async -> Void)?
#endif

    @MainActor
    func setAgentSessions(_ agent: String, action: String) async {
        guard !agentSessionsInFlight.contains(agent) else { return }
        agentSessionsInFlight.insert(agent)
        defer { agentSessionsInFlight.remove(agent) }
#if DEBUG || SOLSTONE_TEST_SUPPORT
        if let handler = agentSessionsActionHandler {
            await handler(agent, action)
            return
        }
#endif
        guard ["on", "off", "once"].contains(action) else { return }
        sessionGeneration += 1
        sessionSyncController.resetCapabilityBackoff()
        await updateSessions(action, agent)
        nudgeSessionWorker()
    }

    /// The owner turned terminal on and solstone for tmux is still here: ask first.
    var terminalMoveOffer = false
    /// A move that could not start, for the Terminal row.
    var terminalMoveRefusal: String?
    @ObservationIgnored var terminalTakeoverStore: TerminalTakeoverStore?
    @ObservationIgnored var terminalTakeoverDriver: TerminalTakeoverDriver?
    @ObservationIgnored var terminalTakeoverHost: TerminalTakeoverHost = .live()
    @ObservationIgnored private var sourceTotals: SourceTotals?
    /// Set when this Mac's first journal connects with memories waiting for it.
    var firstFill: FirstJournalFill?
#if DEBUG || SOLSTONE_TEST_SUPPORT
    /// Snapshot renders set the deck's facts directly, so every state can be drawn without a session.
    var snapshotDeckInputs: DeckInputs?
    var snapshotObsidianPeers: [SharedSourceDevice]?
    var snapshotObsidianFoundVaults: [ObsidianFoundVault]?
    var snapshotDiscoveryCatalogState: JournalDiscoveryCatalogState?
    var snapshotSelfClientID: String?
    var snapshotJournalPillInputs: JournalPillInputs?
    var snapshotSourceTotals: SourceTotals.View?
    /// The status pane's journal facts as label and value, for renders with no journal behind them.
    var snapshotJournalFacts: [[String]]?
    /// Pinned tiles for renders: the list, each icon's bytes by tile id, and whether the journal is reachable.
    var snapshotTilePins: [TilePinItem]?
    var snapshotTileIcons: [String: Data] = [:]
    var snapshotTilesOffline = false
    /// Expand `technical details` in snapshot renders when testing disclosed rows.
    var snapshotTechnicalDetailsExpanded = false
#endif
    public let audioDeviceMonitor: AudioDeviceMonitor
    public var captureManager: CaptureManager { capture.captureManager }
    public private(set) var uploadCoordinator: UploadCoordinator!
    internal private(set) var appQuitCoordinator: AppQuitCoordinator!
    public let recoveryCoordinator: IncompleteSegmentRecoveryCoordinator
    internal let tunnelLifecycleOwner: TunnelLifecycleOwner
    internal let pairingCoordinator: PairingCoordinator
    internal let credentialStore: PairingCredentialStore?
    internal let journalWebDataStore: JournalWebDataStoreController?
    internal let setupModel: SetupModel
    #if SOLSTONE_BROWSER_INTAKE_PREVIEW
    public enum BrowserIntakeStartupState: Equatable, Sendable {
        case idle
        case starting
        case started
        case failed
    }

    @ObservationIgnored private var browserIntakeOwner: BrowserIntakeOwner?
    @ObservationIgnored var browserHostListener: BrowserHostListener?
    @ObservationIgnored private var runningApplicationsObserver: RunningApplicationsObserver?
    @ObservationIgnored private var browserIntakeStartupScheduled = false
    @ObservationIgnored private weak var lastBrowserUpdateController: UpdateController?
    public internal(set) var browserIntakeStartupState: BrowserIntakeStartupState = .idle
    @ObservationIgnored private var browserIntakeCredentialStore: PairingCredentialStore?
    @ObservationIgnored private var browserIntakeRouteState: BrowserIntakeRouteState?
    public private(set) var browserIntakeStore: BrowserIntakeStore?
    public private(set) var browserIntakeAuthority: BrowserIntakeAuthority?
    public let browserHostSnapshot = BrowserHostSnapshot()
    var browserPendingDiscard = BrowserPendingDiscardInteraction<BrowserPendingDiscardToken>()
    @ObservationIgnored private var browserPendingDiscardRefreshRevision: UInt64 = 0
    @ObservationIgnored private var browserPendingDiscardRefreshRunning = false
    @ObservationIgnored private var browserPendingDiscardCompletion:
        (request: BrowserPendingDiscardInteraction<BrowserPendingDiscardToken>.DiscardRequest,
         store: BrowserIntakeStore, result: BrowserPendingDiscardResult)?
#if DEBUG || SOLSTONE_TEST_SUPPORT
    @ObservationIgnored var browserPendingDiscardResultBarrier: @Sendable () async -> Void = {}
#endif
    @ObservationIgnored private let browserRepairValidity = BrowserRepairValidity()
    var browserRepair = BrowserRepairController() {
        didSet {
            if oldValue.attempt != browserRepair.attempt ||
               oldValue.destinationGeneration != browserRepair.destinationGeneration ||
               oldValue.lifecycleGeneration != browserRepair.lifecycleGeneration ||
               oldValue.viewGeneration != browserRepair.viewGeneration {
                browserRepairValidity.invalidate()
            }
        }
    }
    var browserStoreCatalog = BrowserStoreCatalog.live
    var browserStoreOpener: @MainActor (URL, BrowserBrand) -> Bool = { url, brand in
        let bundleID: String
        switch brand {
        case .chrome: bundleID = "com.google.Chrome"
        case .edge: bundleID = "com.microsoft.edgemac"
        case .firefox: bundleID = "org.mozilla.firefox"
        case .safari: bundleID = "com.apple.Safari"
        }
        if let application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            NSWorkspace.shared.open(
                [url],
                withApplicationAt: application,
                configuration: NSWorkspace.OpenConfiguration(),
                completionHandler: nil
            )
            return true
        }
        return NSWorkspace.shared.open(url)
    }
    var browserStoreLaunch: [BrowserBrand: BrowserStoreLaunch] = [:]
    var safariExtensionControl = SafariExtensionControl.live
    var safariExtensionHealth = SafariExtensionHealth()
    var safariExtensionState: SafariExtensionAXState { safariExtensionHealth.state }
    var safariExtensionNeedsAttention: Bool { config.isBrowserIntakeEnabled && safariExtensionHealth.needsAttention }
    var safariSettingsLaunch: BrowserStoreLaunch = .disabled
    public private(set) var browserUploadGate: BrowserUploadGate?
    public private(set) var browserUploadPlanner: BrowserUploadPlanner?
    #endif
    private let homeBaseURLResolver: HomeBaseURLResolver
    private let ingestBaseURLResolver: HomeBaseURLResolver
    @ObservationIgnored internal var startLocalKeyedPairing: @MainActor @Sendable () async -> Result<SameMachineKeyedPairStartResponse, SameMachinePairStartFailure> = {
        await SameMachineKeyedPairClient(client: OwnJournalAccess.client).start()
    }
    internal let sameMachinePairStart: @MainActor @Sendable (
        _ baseURL: String,
        _ deviceLabel: String
    ) async -> Result<SameMachinePairStartResponse, SameMachinePairStartFailure>
    // Test seam for observing tunnel-connected sync nudges when UploadCoordinator short-circuits.
    private let triggerTunnelConnectedSync: @MainActor @Sendable (AppState) -> Void
    private let journalURLOpener: @MainActor @Sendable (URL) -> Bool
    private let loginService: any LoginItemService
    private let loginItemRegistrationReconciler: LoginItemRegistrationReconciler
    private let lastContactStore: any LastSuccessfulJournalContactStoring
    private let journalMarkConfirmationStore: any JournalMarkConfirmationStoring
    internal let heldSocialJoinStore: any HeldSocialJoinStoring
    internal let notices: NoticeController
    @ObservationIgnored private var lastNotifiedNoticePairingState: DeviceHistoryPairingState?
    private let recorder: DiagnosticEvidenceRecorder
    private let logAdapter: DiagnosticEvidenceLoggingAdapter
    internal let isSnapshot: Bool
    private let automaticObservationPipelineEnabled: Bool
    public private(set) var config: AppConfig
    internal var privateWindowAccessibilityMonitor = PrivateWindowAccessibilityMonitor()
    internal var accessibilityProbe: AccessibilityProbe
    public var snapshotSiteSafariCaution: Bool = false
    public var snapshotAccessibilityCaution: Bool = false
    private var silenceMusicHolder: DebugSettingHolder!
    private var didAttemptSameMachineMigration = false
    private static let sameMachineMigrationRetryDelays: [Duration] = [
        .zero,
        .seconds(1),
        .seconds(2),
        .seconds(7),
        .seconds(20),
    ]
    internal private(set) var sameMachineMigrationLastResult: SameMachineHomePairingResult?
    /// True only while the automatic same-machine adoption is driving the pairing ceremony.
    /// Owner-initiated pairing never sets it, so the journal-mark confirmation still runs there.
    /// An adoption that lands no pairing clears it, and so does every pairing the owner starts.
    /// Settable within the module so both branches can be exercised directly in tests.
    internal var isAdoptingSameMachineHomeAutomatically = false
    /// Settings' link to the journal on this Mac, from starting until it has verified over the
    /// tunnel. Kept across a tunnel that takes a while. Not kept across launches: a pairing left
    /// unverified by a quit is held and asks like any other.
    internal var pendingSameComputerLink: PendingSameComputerLink?

    /// The same-computer link has landed and is waiting on the tunnel. It says nothing about any
    /// other pairing, and nothing once the owner has disconnected.
    internal var sameComputerLinkAwaitsVerification: Bool {
        guard let pendingSameComputerLink else { return false }
        return currentDurablePairing?.instanceID == pendingSameComputerLink.instanceID
    }
    /// Once the owner starts a pairing of their own, the automatic adoption does not run again
    /// in this launch, so it can never re-arm the mark exemption under the owner's pairing.
    private var ownerStartedPairingThisLaunch = false

    // MARK: - State

    public internal(set) var isRecording: Bool {
        get { capture.isRecording }
        set { capture.isRecording = newValue }
    }

    public internal(set) var isPaused: Bool {
        get { capture.isPaused }
        set { capture.isPaused = newValue }
    }

    public var screenFailure: ScreenFailureKind? {
        capture.screenFailure
    }

    /// Intake faults only. A failure of a settings action belongs beside that setting.
    public internal(set) var errorMessage: String?
    /// Sources targeted by the current owner-visible capture error (empty = unspecified/both).
    public internal(set) var errorSources: CaptureSources = []
    public internal(set) var loginItemError: String?
    public internal(set) var configSaveError: String?
    private(set) var segmentSetAside = SegmentSetAsideRecord.empty

    func recordSegmentSetAside(_ stage: String) {
        segmentSetAside.note(stage, at: Date())
    }

    public internal(set) var audioReconciledCount: Int {
        get { capture.audioReconciledCount }
        set { capture.audioReconciledCount = newValue }
    }

    public internal(set) var captureQueuedForJournalReadiness: Bool {
        get { capture.captureQueuedForJournalReadiness }
        set { capture.captureQueuedForJournalReadiness = newValue }
    }

    internal private(set) var journalOpenIntent: JournalOpenIntent?
    internal var pendingJournalWindowOpen = false
    internal private(set) var journalHomeBaseChangeToken: UInt64 = 0
    public internal(set) var journalHandoffActive = false
    internal private(set) var confirmedMark: JournalMark?
    public var notificationAuthorizationStatus: UNAuthorizationStatus {
        notices.authorizationStatus
    }
    internal var noticeDeviceHistory: NoticeDeviceHistoryCoordinator {
        notices.deviceHistory
    }

    /// Screen recording permission — polled periodically via SCShareableContent.
    public var screenRecordingGranted: Bool { capture.screenRecordingGranted }

    /// Websites and added names are matched by window title, so without screen recording they
    /// can't pause computer sound. The TV and Prime Video apps are matched by name and still do.
    /// With screen on, the screen page's repair card already asks for the grant.
    internal var protectedVideoNeedsScreenRecording: Bool {
        config.pauseForProtectedVideo
            && !config.isScreenCaptureEnabled
            && config.selectedSources.contains(.systemAudio)
            && systemAudioGranted
            && !capture.windowTitlesReadable
    }

    /// Microphone permission — derived from the current authorization cause.
    public var microphoneGranted: Bool {
        capture.microphoneGranted
    }

    internal var microphoneAuthorizationCause: MicrophoneAuthorizationCause {
        get { capture.microphoneAuthorizationCause }
        set { capture.microphoneAuthorizationCause = newValue }
    }

    /// Computer sound permission (`kTCCServiceAudioCapture`) for Core Audio Process Taps.
    public var systemAudioGranted: Bool {
        capture.systemAudioGranted
    }

    internal var systemAudioAuthorizationCause: SystemAudioAuthorizationCause {
        get { capture.systemAudioAuthorizationCause }
        set { capture.systemAudioAuthorizationCause = newValue }
    }

    private var hasEvaluatedSystemAudioUpgradePrompt = false

    /// Set by SetupView to tell SettingsView which tab to open to
    public var pendingSettingsTab: String?
    /// Set when a surface outside SettingsView (such as JournalWindow's mark-held overlay) asks
    /// to open Settings and present journal mark confirmation even if SettingsView was unmounted.
    public var pendingReaskJournalMark = false
    public var pendingPairingLink: String?
    public var pendingPairingLinkError: String?
    internal var showingDisconnectFirst = false

    /// The older ceremony can hold its replacement until approval. Keyed
    /// credentials occupy the only slot, so leave them and their mark intact.
    private func blockReplacementIfNeeded(incomingKeyed: Bool) -> Bool {
        guard tunnelLifecycleOwner.hasPersistedPairing,
              incomingKeyed || isCurrentPairingKeyed else { return false }
        showingDisconnectFirst = true
        return true
    }
    var bringSolstoneToFront: @MainActor () -> Void = {}

    /// Only the currently visible pairing surface may consume an arriving link.
    internal func takePendingPairingLink(forSetup: Bool) -> String? {
        guard (setupModel.phase != nil) == forSetup else { return nil }
        defer { pendingPairingLink = nil }
        return pendingPairingLink
    }

    internal var pendingPrivateWindowSettingsTarget: UUID?
    internal var pendingWebsiteSettingsTarget: UUID?

    public func handleIngressURL(_ url: URL) {
        handleIngressURLString(url.absoluteString)
    }

    @discardableResult
    public func handleJournalUniversalLinkURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https" else { return false }
        if isPairingUniversalLink(url) {
            handleIngressURL(url)
            return true
        }
        return handleJournalLinkURLString(url.absoluteString)
    }

    @discardableResult
    internal func handleJournalLinkURLString(_ raw: String) -> Bool {
        switch JournalLink(raw) {
        case .tile(let tileId):
            // The same flow as a card tap, unlock first included. It brings its own window up.
            Task { @MainActor in await WebTileOpener.shared.open(tileId: tileId, title: "", entry: .link) }
            return true
        case .destination(let destination):
            if let spaceRef = SocialJoinLink.spaceRef(from: destination) {
                heldSocialJoinStore.save(spaceRef)
                if usesLegacySameMacBrowserDoor {
                    openSameMacSocialJoin(spaceRef: spaceRef, destination: destination)
                } else {
                    openJournalWindowDirectly(destination)
                }
                return true
            }
            // A paired journal uses the app's window, including one on this Mac.
            // The older saved-address setup has no tunnel and keeps its browser door.
            openJournalDestinationDirectly(destination)
            return true
        case .invalid:
            showInvalidJournalLinkNotice()
            return true
        case .unrelated:
            return false
        }
    }

    public func handleIngressURLString(_ raw: String) {
        if handleJournalLinkURLString(raw) {
            return
        }
        switch translatePairingLink(raw) {
        case .success(let canonical):
            pendingPairingLinkError = nil
            let decision = decideIngressPairing(
                flowState: pairingCoordinator.state,
                heldState: tunnelLifecycleOwner.sameMachineStoredPairingState,
                canonicalLink: canonical
            )
            switch decision {
            case .store(let link):
                pendingPairingLink = link
                pendingSettingsTab = "journal"
                NotificationCenter.default.post(name: .openSettingsWindow, object: nil)
                bringSolstoneToFront()
            case .leaveUntouched:
                guard pairingCoordinator.state != .pairing else { return }
                var bytes = Data(canonical.utf8)
                defer { wipeDataInPlace(&bytes) }
                if blockReplacementIfNeeded(incomingKeyed: KeyedEnrollment.classify(bytes) != nil) {
                    pendingSettingsTab = "journal"
                    NotificationCenter.default.post(name: .openSettingsWindow, object: nil)
                    bringSolstoneToFront()
                }
            }
        case .failure(let error):
            pendingPairingLink = nil
            pendingPairingLinkError = PairingCoordinator.invalidLinkReason(error)
            pendingSettingsTab = "journal"
            NotificationCenter.default.post(name: .openSettingsWindow, object: nil)
        }
    }

    @ObservationIgnored
    internal var showInvalidJournalLinkNotice: @MainActor () -> Void = {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = UICopy.JOURNAL_LINK_INVALID_TITLE
        alert.informativeText = UICopy.JOURNAL_LINK_INVALID_BODY
        alert.addButton(withTitle: MacStrings.macos_desktopshellviews_close())
        alert.runModal()
    }

    public func ingestStep5IfNeeded() {
        setupModel.ingestStep5IfNeeded()
    }

    internal let previewEpochLock = OSAllocatedUnfairLock(initialState: UInt64(0))

    public var previewEpoch: UInt64 {
        previewEpochLock.withLock { $0 }
    }

    private func configureScreenPreviewInvalidation() {
        capture.onPauseTriggered = { [weak self] in self?.clearLatestFrameIfNeeded() }
        capture.captureManager.onScreenActiveSourcesChanged = { [weak self] _ in
            self?.invalidatePreviewEpoch()
        }
        capture.captureManager.onProtectedVideoPauseChanged = { [weak self] _ in
            self?.invalidatePreviewEpoch()
        }
        pauseManager.onPauseIntake = { [weak self] in
            self?.invalidatePreviewEpoch()
        }
        pauseManager.onResumeIntake = { [weak self] in
            self?.invalidatePreviewEpoch()
            self?.nudgeSessionWorker()
        }
        capture.captureManager.onScreenPreviewInvalidated = { [weak self] in
            self?.invalidatePreviewEpoch()
        }
        let epochLock = previewEpochLock
        capture.captureManager.currentPreviewEpoch = { [epochLock] in
            epochLock.withLock { $0 }
        }
        capture.captureManager.shouldDeliverLatestFrame = { [weak self] isIdle in
            self?.needsLiveScreenPreview(isIdle: isIdle) ?? false
        }
        capture.captureManager.onLatestFrame = { [weak self] image, _, epoch in
            self?.updateLatestFrame(image, epoch: epoch)
        }
        setupModel.onPhaseChanged = { [weak self] phase in
            if phase != .screen {
                self?.clearLatestFrame()
            }
        }
    }

    internal func invalidatePreviewEpoch() {
        previewEpochLock.withLock { $0 &+= 1 }
        _latestFrame = nil
    }

    public var isLiveScreenPreviewEligible: Bool {
        config.isScreenCaptureEnabled &&
        screenRecordingGranted &&
        capture.captureManager.activeSources.contains(.screen) &&
        capture.captureManager.currentScreenFailure == nil &&
        !pauseManager.isPaused &&
        !protectedVideoHeld
    }

    public private(set) var latestFrame: CGImage? {
        get {
            // Register the frame dependency even before the non-observable capture manager
            // commits its active sources, so the first delivered frame refreshes the view.
            let frame = _latestFrame
            guard isLiveScreenPreviewEligible else {
                return nil
            }
            return frame
        }
        set {
            _latestFrame = newValue
        }
    }
    private var _latestFrame: CGImage?

    internal var isLiveScreenPreviewDisplayed: Bool {
        openSceneIds.contains(.settings) && setupModel.phase == .screen
    }

    internal func needsLiveScreenPreview(isIdle: Bool) -> Bool {
        isLiveScreenPreviewDisplayed && isLiveScreenPreviewEligible && (!isIdle || _latestFrame == nil)
    }

    private func clearLatestFrame() {
        if _latestFrame != nil {
            _latestFrame = nil
        }
    }

    internal func updateLatestFrame(_ image: CGImage, epoch: UInt64) {
        guard epoch == previewEpoch, isLiveScreenPreviewEligible else { return }
        _latestFrame = image
    }

    internal func clearLatestFrameIfNeeded() {
        if !isLiveScreenPreviewEligible {
            invalidatePreviewEpoch()
        }
    }

    internal var privateWindowAccessibilityEnabled: Bool {
        config.excludePrivateBrowsing && config.excludePrivateBrowsingAccessibility
    }

    internal var requestPrivateWindowAccessibility: @MainActor () -> Void = {
        AccessibilityTitleReader.ask(
            requiredBrowsers: PrivateBrowser.accessibilityBrowsers,
            unless: { $0.coversPrivateWindows }
        )
    }

    internal func requestPrivateWindowSettingsRecovery() {
        pendingSettingsTab = "privacy"
        pendingPrivateWindowSettingsTarget = UUID()
        NotificationCenter.default.post(name: .openSettingsWindow, object: nil)
    }

    internal var browserSessionNowProvider: @MainActor () -> Date = Date.init
    internal var invalidateAccessibilityCaches: @MainActor () -> Void = {
        PrivateBrowser.invalidateInstalledCache()
        AccessibilityTitleReader.invalidateBrowserAccessCache()
    }
    @ObservationIgnored private var lastAuthorizedBrowserExtensionSession = false

    internal var needsLiveAccessibilityPolling: Bool {
        guard !isSnapshot, !isTerminating, !capture.captureManager.lifecycleManager.isAway else { return false }
        if openSceneIds.contains(.settings) { return true }
        if privateWindowAccessibilityEnabled && (config.isScreenCaptureEnabled || config.isActivityEnabled) {
            return true
        }
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
        if sessionAuthorizes(browserHostSnapshot.value, now: browserSessionNowProvider()) {
            return true
        }
#endif
        return false
    }

    internal func reconcilePrivateWindowAccessibility() {
        guard !isSnapshot else { return }
        privateWindowAccessibilityMonitor.reconcile(
            privateWindows: privateWindowAccessibilityEnabled,
            // Always: leaving a website out is offered only while Accessibility works, so the
            // app has to know before the first site is added, in Settings or from an extension.
            sites: true,
            activity: config.activityAccessibilityEnabled,
            livePolling: needsLiveAccessibilityPolling,
            allowInitialSeed: !isTerminating && !capture.captureManager.lifecycleManager.isAway
        )
    }

    private func configureAccessibilityPollingObservers() {
        guard !isSnapshot else { return }
        let lifecycle = capture.captureManager.lifecycleManager
        let previousEligibility = lifecycle.onIntakeEligibilityChanged
        lifecycle.onIntakeEligibilityChanged = { [weak self] in
            previousEligibility?()
            self?.reconcilePrivateWindowAccessibility()
        }
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
        lastAuthorizedBrowserExtensionSession = sessionAuthorizes(
            browserHostSnapshot.value,
            now: browserSessionNowProvider()
        )
        observeBrowserExtensionAccessibilityPolling()
#endif
    }

#if SOLSTONE_BROWSER_INTAKE_PREVIEW
    private func observeBrowserExtensionAccessibilityPolling() {
        withObservationTracking {
            _ = browserHostSnapshot.value
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let authorized = sessionAuthorizes(
                    self.browserHostSnapshot.value,
                    now: self.browserSessionNowProvider()
                )
                if authorized != self.lastAuthorizedBrowserExtensionSession {
                    self.lastAuthorizedBrowserExtensionSession = authorized
                    if !self.isTerminating {
                        self.reconcilePrivateWindowAccessibility()
                    }
                }
                self.observeBrowserExtensionAccessibilityPolling()
            }
        }
    }
#endif

    /// The owner has this on in solstone and macOS has it off. Judged by a read, because
    /// `AXIsProcessTrusted()` stays stale in a running process.
    var activityAccessibilityOffInMacOS: Bool {
        config.activityAccessibilityEnabled
            && privateWindowAccessibilityMonitor.activityEnabled
            && privateWindowAccessibilityMonitor.lastReadWorks == false
    }

    func requestWebsiteSettings() {
        pendingSettingsTab = "privacy"
        pendingWebsiteSettingsTarget = UUID()
        NotificationCenter.default.post(name: .openSettingsWindow, object: nil)
    }

    /// The owner's own act, from a setting that has said what it's for. Adding a website doesn't
    /// ask: without Accessibility, Settings offers this button in place of the field.
    func askForAccessibility() {
        accessibilityProbe.prompt()
    }

    internal var currentKeptOutBrowsers: Set<PrivateBrowser> = []
    internal var currentSafariKeptOut: Bool {
        !currentKeptOutBrowsers.isEmpty
    }
    public var siteKeptOutMenuTitle: String {
        UICopy.browserKeptOutMenuTitle(browsers: Array(currentKeptOutBrowsers))
    }
    public var siteKeptOutAccessibilityLabel: String {
        UICopy.browserKeptOutAccessibilityLabel(browsers: Array(currentKeptOutBrowsers))
    }
    internal var currentSiteScreenHeld = false
    /// Capture has confirmed Accessibility is off, so the website list does nothing in activity
    /// either, as on screen.
    internal var currentSiteRuleSuspended = false {
        didSet {
            guard oldValue != currentSiteRuleSuspended else { return }
            activitySource?.invalidate()
            activitySource?.configure(activityConfig(config))
        }
    }

    /// Activity's view of the configuration: no website list while it can't act.
    func activityConfig(_ config: AppConfig) -> AppConfig {
        guard currentSiteRuleSuspended else { return config }
        var effective = config
        effective.excludedSites = []
        return effective
    }

    internal var siteIntakeNotes: [SiteIntakeNote] {
        classifySiteIntakeNotes(
            isRecording: isRecording,
            isPaused: isPaused,
            screenActive: captureManager.activeSources.contains(.screen),
            safariKeptOut: currentSafariKeptOut,
            screenHeld: currentSiteScreenHeld
        )
    }

    /// Leaving a website out needs Accessibility: without it solstone can't tell which website a
    /// window shows, so it offers no leave-out and the list does nothing until it's allowed.
    /// Unknown counts as needed, so nothing is offered before the first read answers.
    public var websitesNeedAccessibility: Bool {
        if isSnapshot {
            return snapshotAccessibilityCaution
        }
        return privateWindowAccessibilityMonitor.lastReadWorks != true
    }

    /// Websites are listed, and Accessibility is off, so none of them is being kept out.
    public var siteAccessibilityCaution: Bool {
        !config.excludedSites.isEmpty && websitesNeedAccessibility
    }

    internal var currentSiteSafariCaution: Bool = false {
        didSet {
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
            if oldValue != currentSiteSafariCaution { refreshBrowserSiteList() }
#endif
        }
    }
    internal var currentSiteChromeCaution: Bool = false {
        didSet {
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
            if oldValue != currentSiteChromeCaution { refreshBrowserSiteList() }
#endif
        }
    }
    internal var currentSiteEdgeCaution: Bool = false {
        didSet {
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
            if oldValue != currentSiteEdgeCaution { refreshBrowserSiteList() }
#endif
        }
    }
    internal var currentSiteBraveCaution: Bool = false {
        didSet {
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
            if oldValue != currentSiteBraveCaution { refreshBrowserSiteList() }
#endif
        }
    }
    internal var currentSiteFirefoxCaution: Bool = false {
        didSet {
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
            if oldValue != currentSiteFirefoxCaution { refreshBrowserSiteList() }
#endif
        }
    }



#if SOLSTONE_BROWSER_INTAKE_PREVIEW
    /// Tells every browser extension the app's website list, and what still goes into the
    /// journal from this mac, whenever either changes.
    func refreshBrowserSiteList() {
        guard let listener = browserHostListener else { return }
        let paused = pauseManager.isPaused
        let away = capture.captureManager.lifecycleManager.isAway
        var cautionBundleIDs = Set<String>()
        if siteChromeCaution { cautionBundleIDs.insert(PrivateBrowser.chrome.bundleIdentifier) }
        if siteEdgeCaution { cautionBundleIDs.insert(PrivateBrowser.edge.bundleIdentifier) }
        if siteBraveCaution { cautionBundleIDs.insert(PrivateBrowser.brave.bundleIdentifier) }
        if siteFirefoxCaution { cautionBundleIDs.insert(PrivateBrowser.firefox.bundleIdentifier) }
        let eligibleFirefox = RunningApplicationsObserver.eligibleFirefoxPIDs(
            running: NSWorkspace.shared.runningApplications.map { ($0.processIdentifier, $0.bundleIdentifier) },
            isEligible: { FirefoxEligibility.shared.isEligible(pid: $0) }
        )
        let snapshot = BrowserSiteListSnapshot(
            sites: config.excludedSites,
            epoch: config.excludedSitesEpoch,
            rev: config.excludedSitesRev,
            screen: config.isScreenCaptureEnabled && isRecording && !paused && !away,
            activity: config.isActivitySourceOn && !away && !config.activityHeld(paused: paused, stopped: !isRecording),
            checkedBrands: [.safari],
            accessibilityWorks: !websitesNeedAccessibility,
            brandsWithCaution: siteSafariCaution ? [.safari] : [],
            cautionedBundleIDs: cautionBundleIDs,
            unallowedBundleIDs: Set((privateWindowAccessibilityMonitor.lastAccess?.missing ?? []).map(\.bundleIdentifier)),
            eligibleFirefoxPIDs: eligibleFirefox
        )
        if listener.siteListSource.update(snapshot) {
            Task { await listener.publishSiteListChange() }
        }
    }

    /// Republishes whenever anything the snapshot reads changes: the list, recording, pause,
    /// the Accessibility sample or the Safari caution.
    func observeBrowserSiteList() {
        if runningApplicationsObserver == nil {
            // A Firefox that launches or quits changes which sessions are checked.
            runningApplicationsObserver = RunningApplicationsObserver { [weak self] in
                self?.refreshBrowserSiteList()
            }
        }
        withObservationTracking {
            refreshBrowserSiteList()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeBrowserSiteList() }
        }
    }

    /// A leave-out or include from a browser extension, applied as a Settings edit would be.
    /// A leave-out is refused while Accessibility is off, as Settings refuses it, because nothing
    /// could keep the site out. Including a site again is always allowed.
    func applyBrowserSiteRule(host: String, out: Bool) {
        guard let stored = SiteRule.storedHost(host) else { return }
        var newConfig = config
        if out {
            guard !websitesNeedAccessibility else { return }
            guard !newConfig.excludedSites.contains(stored), newConfig.excludedSites.count < 200 else { return }
            newConfig.excludedSites.append(stored)
        } else {
            guard newConfig.excludedSites.contains(stored) else { return }
            newConfig.excludedSites.removeAll { $0 == stored }
        }
        updateConfig(newConfig)
    }
#endif

    public var siteSafariCaution: Bool {
        guard !config.excludedSites.isEmpty else { return false }
        if isSnapshot {
            return snapshotSiteSafariCaution
        }
        return !currentSiteRuleSuspended && currentSiteSafariCaution
    }

    public var siteChromeCaution: Bool {
        guard !config.excludedSites.isEmpty else { return false }
        return !currentSiteRuleSuspended && currentSiteChromeCaution
    }

    public var siteEdgeCaution: Bool {
        guard !config.excludedSites.isEmpty else { return false }
        return !currentSiteRuleSuspended && currentSiteEdgeCaution
    }

    public var siteBraveCaution: Bool {
        guard !config.excludedSites.isEmpty else { return false }
        return !currentSiteRuleSuspended && currentSiteBraveCaution
    }

    public var siteFirefoxCaution: Bool {
        guard !config.excludedSites.isEmpty else { return false }
        return !currentSiteRuleSuspended && currentSiteFirefoxCaution
    }

    public var cautionedBrowsers: [PrivateBrowser] {
        if currentSiteRuleSuspended || config.excludedSites.isEmpty { return [] }
        var list: [PrivateBrowser] = []
        if siteSafariCaution { list.append(.safari) }
        if siteChromeCaution { list.append(.chrome) }
        if siteEdgeCaution { list.append(.edge) }
        if siteBraveCaution { list.append(.brave) }
        if siteFirefoxCaution { list.append(.firefox) }
        return list
    }

    @discardableResult
    public func addExcludedSite(_ input: String) async -> String? {
        guard let stored = SiteRule.storedHost(input), stored.utf8.count <= 253 else {
            return UICopy.Websites.ERROR_INVALID_ADDRESS
        }
        guard config.excludedSites.count < 200 else {
            return UICopy.Websites.ERROR_LIMIT_REACHED
        }
        if config.excludedSites.contains(stored) {
            return nil
        }
        guard !websitesNeedAccessibility else {
            return UICopy.Websites.errorNeedsAccessibility(macOS: ProcessInfo.processInfo.operatingSystemVersion)
        }
        var newConfig = config
        newConfig.excludedSites.append(stored)
        updateConfig(newConfig)
        return nil
    }

    /// Removes by value: a browser extension can change the list between render and tap.
    public func removeExcludedSite(_ site: String) {
        guard config.excludedSites.contains(site) else { return }
        var newConfig = config
        newConfig.excludedSites.removeAll { $0 == site }
        updateConfig(newConfig)
    }

    /// Set to true after the first permission check completes, so startup UI knows real state
    public internal(set) var initialPermissionCheckComplete: Bool {
        get { capture.initialPermissionCheckComplete }
        set { capture.initialPermissionCheckComplete = newValue }
    }

    private var tunnelLifecycleObservationEnabled = false
    private var previousTunnelLifecycleState: TunnelLifecycleState?
    private var activationObserver: NSObjectProtocol?
    internal var terminationDrainer: any TerminationDraining = RemixQueue.shared
    internal var terminationDrainRunner: @MainActor (@escaping @Sendable () async -> Void) async throws -> Void = { operation in
        try await withTimeout(
            seconds: AppState.terminationRemixDrainTimeoutSeconds,
            operation: operation
        )
    }
    internal var replacementLaunchRunner: @MainActor (ReplacementLaunchCommand) throws -> Void = ReplacementLaunchGate.runDetached

    // MARK: - Activation Policy

    public internal(set) var openSceneIds: Set<SolstoneSceneID> = [] {
        didSet {
            if oldValue.contains(.journal) && !openSceneIds.contains(.journal) { journalPage.close() }
            if oldValue.contains(.settings) && !openSceneIds.contains(.settings) {
                clearLatestFrame()
                reconcilePrivateWindowAccessibility()
            } else if !oldValue.contains(.settings) && openSceneIds.contains(.settings) {
                invalidateAccessibilityCaches()
                reconcilePrivateWindowAccessibility()
                photosSource?.nudge()
                nudgeSessionWorker(refreshStatus: true)
            }
        }
    }
    public internal(set) var dockMode: DockMode = .auto
    public internal(set) var currentPolicy: NSApplication.ActivationPolicy = .accessory
    public internal(set) var loginLaunchSuppressionExpires: Date = .distantPast
    public internal(set) var isTerminating: Bool = false {
        didSet {
            if isTerminating { setupModel.stopSupportingTasks() }
            if isTerminating != oldValue {
                reconcilePrivateWindowAccessibility()
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
                browserRepairValidity.invalidate()
#endif
            }
        }
    }
    private var activationPolicyWorkItem: DispatchWorkItem?
    private var nextJournalOpenIntentID: UInt64 = 0
    private let dockBehaviorDefaultsKey = "SolstoneDockBehavior"
    private let visitedSettingsTabsDefaultsKey = "SolstoneVisitedSettingsTabs"
    private static let loginLaunchSuppressionInterval: TimeInterval = 2.0


    // MARK: - Computed Properties

    /// Human-readable status text
    public var statusText: String {
        if let error = errorMessage {
            return "Error: \(error)"
        }
        if isPaused {
            return "Paused"
        }
        if isRecording {
            return "on"
        }
        return "Idle"
    }

    public var availableSelectedSources: CaptureSources {
        config.selectedSources.intersection(capture.permittedSources)
    }

    public var permissionsNeedAttention: Bool {
        initialPermissionCheckComplete && !isRecording && !isPaused &&
            !config.selectedSources.isEmpty &&
            capturePermissionsMissing(
                permittedSourcesEmpty: availableSelectedSources.isEmpty,
                startDeferredForProtectedVideo: capture.isStartDeferredForProtectedVideo
            )
    }

    var ownerPauseHeldIdle: Bool {
        pauseManager.isPaused && !isRecording && !capture.isPaused
    }

    var protectedVideoHeld: Bool {
        capture.captureManager.state.pausedReasons.contains(.protectedVideo)
            || capture.isStartDeferredForProtectedVideo
    }

    /// Private-window Accessibility attention applies only while screen capture or desktop activity is enabled.
    var effectivePrivateWindowsNeedAttention: Bool {
        (config.isScreenCaptureEnabled || config.isActivityEnabled)
            && privateWindowAccessibilityEnabled
            && privateWindowAccessibilityMonitor.needsAttention
    }

    /// Unified import fault rollup across Home, menu bar, Status pill, and Status pane.
    var importHasFault: Bool {
        importSurfaceHasFault(snapshot: importSource?.snapshot, takeoutPhotosData: importSource?.takeoutPhotosData)
    }

    @ObservationIgnored var microphoneInputPeakReader: (() -> Float?)?

    var microphoneInputPeak: Float? {
        if let microphoneInputPeakReader { return microphoneInputPeakReader() }
        return capture.captureManager.recentMicrophoneInputPeak()
    }

    /// Obsidian's own status line, when it's on and every media source is off.
    var obsidianOnlyStatusText: String? {
        guard config.selectedSources.isEmpty, let obsidianSource, obsidianSource.isOn else { return nil }
        return UICopy.Obsidian.stateLine(obsidianSource.phase, vaultName: obsidianSource.snapshot.state.vaultName)
    }

    public var captureSourcesStatusText: String {
        if config.selectedSources.isEmpty, let activitySource, activitySource.enabled {
            return activitySource.statusText
        }
        if let obsidianOnlyStatusText { return obsidianOnlyStatusText }
        if config.selectedSources.isEmpty, config.isTerminalEnabled, let terminalSource {
            switch terminalSource.state {
            case .running, .paused, .restarting, .failed:
                return UICopy.Terminal.statusLine(terminalSource.state) ?? UICopy.SOURCES_STARTING
            case .off, .tmuxNotFound, .oldAppInstalled:
                break
            }
        }
        if isRecording || isPaused {
            guard !captureManager.activeSources.isEmpty else { return UICopy.SOURCES_UNAVAILABLE }
            return UICopy.sourceStatus(captureManager.activeSources, isPaused: isPaused)
        }
        if config.selectedSources.isEmpty { return UICopy.SOURCES_NONE }
        if availableSelectedSources.isEmpty { return UICopy.SOURCES_NONE_GRANTED }
        if ownerPauseHeldIdle {
            return UICopy.sourceStatus(availableSelectedSources, isPaused: true)
        }
        return UICopy.SOURCES_STARTING
    }

    public var captureSourceNotice: String? {
        let selected = config.selectedSources
        let active = captureManager.activeSources
        guard !active.isEmpty else { return nil }
        let denied = selected.subtracting(capture.permittedSources)
        if !denied.isEmpty {
            return UICopy.sourceUnavailable(unavailable: denied, running: active)
        }
        if isRecording, !isPaused {
            let unavailable = selected.subtracting(active)
            if !unavailable.isEmpty {
                return UICopy.sourceUnavailable(unavailable: unavailable, running: active)
            }
        }
        return nil
    }

    /// Pure production-branch evaluator for `isNeverPairedLocalOnly`, extracted so unit tests
    /// can falsify every clause directly.
    internal static func evaluateNeverPairedLocalOnly(
        deckHasJournal: Bool,
        serviceMode: ServiceMode?,
        pairingEnded: Bool,
        failureCause: JournalConnectionFailureCause?,
        pairingIdentityRead: PairingIdentityRead,
        needsJournalMarkConfirmation: Bool,
        canResumeKeyedComparison: Bool = false
    ) -> Bool {
        !deckHasJournal
            && serviceMode != .bundled
            && !pairingEnded
            && failureCause == nil
            && pairingIdentityRead == .absent
            && !needsJournalMarkConfirmation
            && !canResumeKeyedComparison
    }

    /// True when this Mac has never been paired with a journal and has no journal fault,
    /// revoked/ended pairing, bundled migration, or held mark confirmation.
    /// Shared by `serviceNeedsAttention`, Home's default two-door journal pane, and
    /// `SettingsView`'s `your journal` tab while keeping `serviceIsDone == false`.
    public var isNeverPairedLocalOnly: Bool {
#if DEBUG || SOLSTONE_TEST_SUPPORT
        if let inputs = snapshotJournalPillInputs {
            return !inputs.hasJournal
                && !inputs.bundledService
                && !inputs.pairingEnded
                && !inputs.markHeld
                && !inputs.pairingRefused
                && tunnelLifecycleOwner.connectionVerdict.failureCause == nil
                && tunnelLifecycleOwner.pairingIdentityRead == .absent
        }
#endif
        return Self.evaluateNeverPairedLocalOnly(
            deckHasJournal: deckHasJournal,
            serviceMode: config.serviceMode,
            pairingEnded: tunnelLifecycleOwner.pairingEnded,
            failureCause: tunnelLifecycleOwner.connectionVerdict.failureCause,
            pairingIdentityRead: tunnelLifecycleOwner.pairingIdentityRead,
            needsJournalMarkConfirmation: needsJournalMarkConfirmation,
            canResumeKeyedComparison: canResumeKeyedComparison
        )
    }

    public var serviceNeedsAttention: Bool {
        if isNeverPairedLocalOnly { return false }
        return !serviceIsDone || tunnelLifecycleOwner.connectionVerdict.failureCause != nil
    }

    /// Keep pairing recovery visible even when the saved identity cannot be read.
    internal var showsConfiguredJournal: Bool {
        tunnelLifecycleOwner.hasPersistedPairing || config.isUploadConfigured
            || tunnelLifecycleOwner.connectionVerdict.failureCause != nil
    }

    internal var canOpenJournal: Bool {
        tunnelLifecycleOwner.cachedPairingIdentity != nil || config.isUploadConfigured
    }

    public var permissionsAreDone: Bool {
        initialPermissionCheckComplete && (isRecording || isPaused || !capture.permittedSources.isEmpty)
    }

    public var serviceIsDone: Bool {
        tunnelLifecycleOwner.cachedPairingIdentity != nil
            || (resolvedServiceMode(for: config) == .external && config.isUploadConfigured
                && !tunnelLifecycleOwner.hasPersistedPairing)
    }

    public internal(set) var visitedSettingsTabs: Set<String> = []

    func markSettingsTabVisited(_ tab: SettingsView.Tab) {
        guard visitedSettingsTabs.insert(tab.rawValue).inserted else { return }
        UserDefaults.standard.set(Array(visitedSettingsTabs).sorted(), forKey: visitedSettingsTabsDefaultsKey)
    }

    private func makeAppQuitCoordinator(
        terminate: @escaping @MainActor () -> Void,
        launchReplacement: @escaping @MainActor () -> Void,
        recorder: DiagnosticEvidenceRecorder,
        logAdapter: DiagnosticEvidenceLoggingAdapter
    ) -> AppQuitCoordinator {
        AppQuitCoordinator(
            dependencies: AppQuitCoordinator.Dependencies(
                setCommitted: { [weak self] committed in
                    self?.isTerminating = committed
                    if committed { self?.activitySource?.invalidate() }
                },
                writeMarker: { [isSnapshot] reason in
                    isSnapshot || ExpectedExitMarker.markExpectedExit(reason: reason.markerString)
                },
                closeBrowserHost: { [weak self] reason, generation in
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
                    self?.browserRepair.lifecycleGeneration += 1
                    self?.browserHostListener?.commitClose(reason: reason, generation: generation)
#endif
                },
                invalidateMarker: { [isSnapshot] in
                    if !isSnapshot { ExpectedExitMarker.invalidate() }
                },
                prepareForQuit: { [weak self] in
                    await self?.performQuitPreparation()
                },
                prepareForUpdate: { [weak self] in
                    await self?.performUpdatePreparation()
                },
                // This scheduler must escape the current MainActor job before
                // entering AppKit termination.
                terminate: terminate,
                launchReplacement: launchReplacement
            ),
            recorder: recorder,
            logAdapter: logAdapter
        )
    }

    internal func launchReplacementForSettingsRestart() {
        let command = ReplacementLaunchGate.command(
            predecessorPID: getpid(),
            bundlePath: Bundle.main.bundlePath
        )
        do {
            try replacementLaunchRunner(command)
        } catch {
            recorder.enqueue(.terminationSettingsRelaunchSpawnFailed)
            logAdapter.terminationSettingsRelaunchSpawnFailed()
            Logger.setup.error("replacement launch failed to spawn: \(String(describing: error), privacy: .public)")
        }
    }

    internal func performQuitPreparation() async {
        glow?.close?()
        glow?.shortcut?.unregister()
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
        let generation = appQuitCoordinator.preparationGeneration
        await browserHostListener?.finishCommittedClose(generation: generation)
        guard appQuitCoordinator.preparationGeneration == generation else { return }
        browserIntakeOwner?.stop()
#endif
        shortcutController.unregister()
        sessionSyncWorker.stop()
        async let sources: Void = shutDownSources()
        photosSource?.shutdown()
        importSource?.shutdown()
        exportTransferManager.cancelForUnpair()
        await terminalSource?.shutdown()
        await stopRecording(reason: .quit)
        await drainRemixQueueForTermination()
        await sources
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
        guard appQuitCoordinator.preparationGeneration == generation else { return }
        await browserHostListener?.finalizeCommittedClose(generation: generation)
#endif
    }

    /// Turning terminal on with solstone for tmux still here asks first.
    public func setTerminalEnabled(_ enabled: Bool) {
        terminalMoveRefusal = nil
        guard enabled else {
            terminalTakeoverStore?.update { $0.ownerTurnedOff = true }
            applyTerminalEnabled(false)
            return
        }
        terminalTakeoverStore?.update { $0.ownerTurnedOff = false }
        let store = terminalTakeoverStore
        let host = terminalTakeoverHost
        Task { [weak self] in
            let needsAsking = await Task.detached {
                store?.load() == .absent && TerminalTakeoverSteps.isInstalled(host)
            }.value
            guard let self else { return }
            if needsAsking {
                self.terminalMoveOffer = true
            } else {
                self.applyTerminalEnabled(true)
                await self.terminalTakeoverDriver?.advance()
            }
        }
    }

    /// The owner agreed: record what the old app is, then move it.
    func confirmTerminalMove() {
        terminalMoveOffer = false
        let store = terminalTakeoverStore
        let host = terminalTakeoverHost
        let driver = terminalTakeoverDriver
        let source = terminalSource
        Task { [weak self] in
            let refusal: String? = await Task.detached {
                do {
                    let record = try TerminalTakeoverSteps.prepare(host)
                    _ = try store?.saveIfAbsent(record)
                    return nil
                } catch TerminalStepError.refused(let text), TerminalStepError.temporary(let text) {
                    return text
                } catch {
                    return MacStrings.macos_terminal_movefailed()
                }
            }.value
            self?.terminalMoveRefusal = refusal
            guard refusal == nil else { return }
            await driver?.advance()
            source?.reconcile()
        }
    }

    private func applyTerminalEnabled(_ enabled: Bool) {
        var newConfig = config
        newConfig.isTerminalEnabled = enabled
        updateConfig(newConfig)
    }

    /// One line on what terminal is doing, when it has something to say.
    var terminalStatusLine: String? {
        if let terminalMoveRefusal { return terminalMoveRefusal }
        switch terminalTakeoverStore?.load() {
        case .unusable(let url):
            return UICopy.Terminal.unreadableRecord(url.path)
        case .present(let record):
            let lines = UICopy.Terminal.moveLine(record)
            let status = config.isTerminalEnabled ? terminalSource.flatMap { UICopy.Terminal.statusLine($0.state) } : nil
            let all = (status.map { [$0] } ?? []) + lines
            return all.isEmpty ? nil : all.joined(separator: "\n")
        default:
            break
        }
        guard config.isTerminalEnabled, let terminalSource else { return nil }
        let unsendable = terminalSource.unsendableCount == 0
            ? [] : [UICopy.Terminal.unsendable(terminalSource.unsendableCount)]
        let lines = [UICopy.Terminal.statusLine(terminalSource.state)].compactMap { $0 } + unsendable
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    internal func performUpdatePreparation() async {
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
        let generation = appQuitCoordinator.preparationGeneration
        await browserHostListener?.finishCommittedClose(generation: generation)
        guard appQuitCoordinator.preparationGeneration == generation else { return }
        await browserIntakeOwner?.stopAndDrain()
        guard appQuitCoordinator.preparationGeneration == generation else { return }
#endif
        sessionSyncWorker.stop()
        async let sources: Void = shutDownSources()
        photosSource?.shutdown()
        importSource?.shutdown()
        exportTransferManager.cancelForUnpair()
        await terminalSource?.shutdown()
        await stopRecording(reason: .update)
        await drainRemixQueueForTermination()
        await sources
    }

    /// Each can take a few seconds to save the owner's last choices, so they go at once.
    private func shutDownSources() async {
        async let obsidian: Void? = obsidianSource?.shutdown()
        async let screenshots: Void? = screenshotSource?.shutdown()
        async let folders: Void? = folderSource?.shutdown()
        _ = await (obsidian, screenshots, folders)
    }

    // The last recording can finish while the installer is preparing to quit, or even
    // after the drain times out. Keep its result until we know whether the app stays open.
    @ObservationIgnored private var updateCompletions: [(URL, SegmentReconciliation)] = []

    private func connectSegmentCompletion() async {
        await terminationDrainer.setOnSegmentComplete { [weak self] directory, reconciliation in
            await self?.segmentFinished(directory, reconciliation)
        }
    }

    private func segmentFinished(_ directory: URL, _ reconciliation: SegmentReconciliation) {
        if appQuitCoordinator.isUpdaterInstall {
            updateCompletions.append((directory, reconciliation))
            return
        }
        applySegmentReconciliation(
            reconciliation,
            setLiveError: { self.errorMessage = $0 },
            recordSetAside: { self.recordSegmentSetAside($0) },
            triggerSync: { self.uploadCoordinator.segmentCompleted(at: directory) },
            incrementReconciled: { self.audioReconciledCount += $0 }
        )
    }

    private func drainRemixQueueForTermination() async {
        let drainer = terminationDrainer
        if !appQuitCoordinator.isUpdaterInstall {
            await drainer.setOnSegmentComplete(nil)
        }
        do {
            try await terminationDrainRunner { await drainer.waitForCompletion() }
        } catch {
            if error is TimeoutError {
                recorder.enqueue(.terminationDrainTimeout)
                logAdapter.terminationDrainTimeout()
            }
            Logger.general.warning("Timed out draining pending remix work during termination; leaving in-flight segment recoverable")
        }
    }

    // MARK: - Login Item

    public internal(set) var isLoginItemEnabled: Bool = false

    private func refreshLoginItemStatus() {
        isLoginItemEnabled = loginService.watchdogStatus == .enabled
    }

    public func setLoginItemEnabled(_ enabled: Bool) {
        do {
            if enabled {
                try loginService.registerWatchdog()
            } else {
                try loginService.unregisterWatchdog()
            }
            loginItemError = nil
            refreshLoginItemStatus()
        } catch {
            Logger.general.error("Failed to update login item: \(error.localizedDescription, privacy: .public)")
            loginItemError = UICopy.ERROR_LOGIN_ITEM
            refreshLoginItemStatus()
        }
    }

    func migrateLoginItemToWatchdogIfNeeded() {
        var loginItemMigrationFailed = false
        let watchdog = loginService.watchdogStatus
        let mainApp = loginService.mainAppStatus

        if watchdog == .enabled {
            if mainApp == .enabled || mainApp == .requiresApproval {
                Logger.general.info("Login item migration: unregistering legacy main app login item")
                do {
                    try loginService.unregisterMainApp()
                } catch {
                    try? loginService.unregisterWatchdog()
                    Logger.general.error("Failed to update login item: \(error.localizedDescription, privacy: .public)")
                    loginItemMigrationFailed = true
                    loginItemError = UICopy.ERROR_LOGIN_ITEM
                }
            }
            refreshLoginItemStatus()
            if !loginItemMigrationFailed { loginItemError = nil }
            return
        }

        if mainApp == .enabled {
            do {
                try loginService.registerWatchdog()
            } catch {
                Logger.general.error("Failed to update login item: \(error.localizedDescription, privacy: .public)")
                loginItemMigrationFailed = true
                loginItemError = UICopy.ERROR_LOGIN_ITEM
                refreshLoginItemStatus()
                return
            }

            guard loginService.watchdogStatus == .enabled else {
                Logger.general.error("Failed to update login item: watchdog agent did not become enabled")
                loginItemMigrationFailed = true
                loginItemError = UICopy.ERROR_LOGIN_ITEM
                refreshLoginItemStatus()
                return
            }

            do {
                try loginService.unregisterMainApp()
            } catch {
                try? loginService.unregisterWatchdog()
                Logger.general.error("Failed to update login item: \(error.localizedDescription, privacy: .public)")
                loginItemMigrationFailed = true
                loginItemError = UICopy.ERROR_LOGIN_ITEM
            }
            refreshLoginItemStatus()
            if !loginItemMigrationFailed { loginItemError = nil }
            return
        }

        if mainApp == .notRegistered {
            refreshLoginItemStatus()
            loginItemError = nil
            return
        }

        if watchdog == .notRegistered {
            refreshLoginItemStatus()
            loginItemError = nil
            return
        }

        if watchdog == .notFound && mainApp == .notFound {
            do {
                try loginService.registerWatchdog()
                Logger.general.info("First launch: enabled login item via watchdog agent")
            } catch {
                Logger.general.error("Failed to update login item: \(error.localizedDescription, privacy: .public)")
                loginItemMigrationFailed = true
                loginItemError = UICopy.ERROR_LOGIN_ITEM
            }
            refreshLoginItemStatus()
            if !loginItemMigrationFailed { loginItemError = nil }
            return
        }

        refreshLoginItemStatus()
        loginItemError = nil
    }

    internal func reconcileLoginItemRegistrationAfterUpdateIfNeeded() async {
        await loginItemRegistrationReconciler.reconcileIfNeeded()
        refreshLoginItemStatus()
    }

    /// Read this interface's inputs again and admit capture when the layout is now usable.
    /// A failed layout query does not change the device list, so device-change handling never runs.
    func retryMicrophoneLayout(uid: String) {
        audioDeviceMonitor.retryPresentedLayout()
        captureManager.retryMicrophoneLayout(deviceUID: uid)
    }

    // MARK: - Configuration

    /// Update and save configuration
    public func updateConfig(_ incoming: AppConfig) {
        let oldConfig = config
        var newConfig = incoming
        // Every change to the website list moves its revision on, whatever made it. A
        // different lineage from a reload (wiped or unreadable settings) is taken as it is,
        // so browser extensions see a new epoch and send back what they had, never an
        // emptied list under the old one.
        let sameLineage = newConfig.excludedSitesEpoch.isEmpty || newConfig.excludedSitesEpoch == oldConfig.excludedSitesEpoch
        if sameLineage {
            newConfig.excludedSitesEpoch = oldConfig.excludedSitesEpoch
            if newConfig.excludedSites != oldConfig.excludedSites {
                newConfig.excludedSitesRev = max(newConfig.excludedSitesRev, oldConfig.excludedSitesRev + 1)
            } else {
                newConfig.excludedSitesRev = max(newConfig.excludedSitesRev, oldConfig.excludedSitesRev)
            }
        }
        let oldPriority = oldConfig.microphonePriority
        let oldDisabled = oldConfig.disabledMicrophoneUIDs
        let oldEnabled = oldConfig.enabledMicrophoneUIDs
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
        let browserIntakeChanged = oldConfig.isBrowserIntakeEnabled != newConfig.isBrowserIntakeEnabled
#endif
        activitySource?.invalidate()
        config = newConfig
        if newConfig.excludedSites.isEmpty {
            currentSiteSafariCaution = false
        }
        activitySource?.configure(activityConfig(newConfig))
        clearLatestFrameIfNeeded()
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
        refreshBrowserSiteList()
#endif
        reconcilePrivateWindowAccessibility()
        uploadCoordinator.updateConfig(newConfig)
        uploadCoordinator.updatePairedIngestIdentity(currentPairedIngestIdentity())
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
        if oldConfig.syncPaused && !newConfig.syncPaused, let owner = browserIntakeOwner {
            Task { await owner.scheduleDelivery() }
        }
#endif
        silenceMusicHolder.value = newConfig.silenceMusic
        if oldConfig.syncPaused != newConfig.syncPaused {
            glow?.syncPaused(newConfig.syncPaused)
            obsidianSource?.nudge()
            screenshotSource?.syncPausedChanged(newConfig.syncPaused)
            photosSource?.nudge()
            folderSource?.nudge()
            importSource?.nudge()
            terminalSource?.reconcile()
            if !newConfig.syncPaused {
                sessionSyncController.resetCapabilityBackoff()
            }
            nudgeSessionWorker()
        }
        if oldConfig.isTerminalEnabled != newConfig.isTerminalEnabled { terminalSource?.reconcile() }

        let modeSelectionChanged = (newConfig.disabledMicrophoneUIDs != oldDisabled ||
                                    newConfig.enabledMicrophoneUIDs != oldEnabled)
        let priorityChanged = newConfig.microphonePriority != oldPriority

        // Update mic gain immediately if it changed
        if newConfig.microphoneGain != oldConfig.microphoneGain {
            capture.captureManager.setMicrophoneGain(newConfig.microphoneGain)
        }

        // Update window exclusions immediately if they changed
        if newConfig.excludedAppNames != oldConfig.excludedAppNames ||
           newConfig.excludePrivateBrowsing != oldConfig.excludePrivateBrowsing ||
           newConfig.excludePrivateBrowsingAccessibility != oldConfig.excludePrivateBrowsingAccessibility ||
           newConfig.excludedTitlePatterns != oldConfig.excludedTitlePatterns {
            capture.captureManager.updateWindowExclusions(
                excludedAppNames: newConfig.excludedAppNames,
                excludePrivateBrowsing: newConfig.excludePrivateBrowsing,
                excludedTitlePatterns: newConfig.excludedTitlePatterns,
                excludePrivateBrowsingAccessibility: newConfig.excludePrivateBrowsingAccessibility
            )
        }

        if newConfig.excludedSites != oldConfig.excludedSites {
            capture.captureManager.updateSiteRule(newConfig.excludedSites)
        }

        if newConfig.pauseForProtectedVideo != oldConfig.pauseForProtectedVideo ||
           newConfig.protectedVideoTitlePatterns != oldConfig.protectedVideoTitlePatterns ||
           newConfig.selectedSources != oldConfig.selectedSources {
            capture.captureManager.updateProtectedVideoSettings(
                pause: newConfig.pauseForProtectedVideo,
                patterns: newConfig.protectedVideoTitlePatterns
            )
            capture.captureManager.configuredSources = { [weak self] in
                self?.config.selectedSources ?? []
            }
            Task { @MainActor [weak self] in
                await self?.capture.captureManager.checkProtectedVideo()
            }
        }

        if newConfig.pauseShortcut != oldConfig.pauseShortcut {
            shortcutController.apply(chord: newConfig.pauseShortcut)
        }

        if !newConfig.selectedSources.contains(.screen) {
            capture.captureManager.clearScreenFailure()
            capture.isUserStopped = false
        }

        do {
            try configSaver(newConfig)
            configSaveError = nil
        } catch {
            config.microphonePriority = oldPriority
            if modeSelectionChanged || priorityChanged {
                for entry in oldPriority {
                    capture.captureManager.stageMicrophoneChoice(deviceUID: entry.uid, choice: entry.choice)
                }
                capture.captureManager.updateMicrophoneSelection(
                    disabled: oldDisabled, enabled: oldEnabled)
            }
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
            if browserIntakeChanged {
                config.isBrowserIntakeEnabled = oldConfig.isBrowserIntakeEnabled
                if let owner = browserIntakeOwner {
                    Task {
                        await owner.setIntakeEnabled(oldConfig.isBrowserIntakeEnabled)
                        await browserHostListener?.refreshSnapshot()
                    }
                }
            }
#endif
            Logger.general.error("Failed to save config: \(error.localizedDescription, privacy: .public)")
            configSaveError = UICopy.ERROR_SAVE_CONFIG
            return
        }

        // Persistence succeeded. Stage the saved choice before any start, then authorize
        // only a live fingerprint match. A mismatch keeps the saved choice and does not record.
        for entry in newConfig.microphonePriority {
            capture.captureManager.stageMicrophoneChoice(deviceUID: entry.uid, choice: entry.choice)
        }
        if modeSelectionChanged {
            capture.captureManager.updateMicrophoneSelection(
                disabled: newConfig.disabledMicrophoneUIDs, enabled: newConfig.enabledMicrophoneUIDs)
        }
        for entry in newConfig.microphonePriority {
            let oldChoice = oldPriority.first(where: { $0.uid == entry.uid })?.choice
            if entry.choice != oldChoice {
                if let choice = entry.choice {
                    if let deviceID = MicrophoneMonitor.deviceIDForUID(entry.uid),
                       case .available(let liveLayout) = MicrophoneMonitor.readLayout(deviceID: deviceID),
                       liveLayout.fingerprint == choice.fingerprint,
                       (liveLayout.channelCount <= 2 || (choice.ordinal >= 0 && choice.ordinal < liveLayout.channelCount)) {
                        capture.captureManager.authorizeMicrophoneChoice(deviceUID: entry.uid, choice: choice)
                    } else {
                        capture.captureManager.stopMicrophoneUntilChoice(deviceUID: entry.uid)
                    }
                } else {
                    capture.captureManager.revokeMicrophoneChoice(deviceUID: entry.uid)
                }
            }
        }
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
        if browserIntakeChanged, let owner = browserIntakeOwner {
            Task {
                await owner.setIntakeEnabled(newConfig.isBrowserIntakeEnabled)
                await browserHostListener?.refreshSnapshot()
            }
        }
#endif
    }

    public func addProtectedVideoTitlePattern(_ pattern: String) {
        var newConfig = config
        if newConfig.addProtectedVideoTitlePattern(pattern) {
            updateConfig(newConfig)
        }
    }

    public func removeProtectedVideoTitlePattern(_ pattern: String) {
        var newConfig = config
        if newConfig.removeProtectedVideoTitlePattern(pattern) {
            updateConfig(newConfig)
        }
    }

    @ObservationIgnored internal var configSaver: (AppConfig) throws -> Void = { try $0.save() }

#if SOLSTONE_BROWSER_INTAKE_PREVIEW
    func refreshBrowserPendingDiscard() {
        browserPendingDiscardRefreshRevision &+= 1
        beginBrowserPendingDiscardRefreshIfNeeded()
    }

    private func beginBrowserPendingDiscardRefreshIfNeeded() {
        guard !browserPendingDiscardRefreshRunning else { return }
        guard let store = browserIntakeStore else {
            browserPendingDiscard.observe(.unknown)
            return
        }
        browserPendingDiscardRefreshRunning = true
        let revision = browserPendingDiscardRefreshRevision
        let window = browserPendingDiscard.viewRevision
        Task.detached(priority: .utility) { [weak self, store] in
            let inventory = store.pendingDiscardInventory()
            await MainActor.run {
                guard let self else { return }
                self.browserPendingDiscardRefreshRunning = false
                if self.browserIntakeStore === store,
                   revision == self.browserPendingDiscardRefreshRevision,
                   window == self.browserPendingDiscard.viewRevision {
                    self.browserPendingDiscard.observe(Self.browserPendingMaterial(inventory))
                    if let completion = self.browserPendingDiscardCompletion, completion.store === store {
                        self.browserPendingDiscardCompletion = nil
                        self.browserPendingDiscard.finishDiscard(completion.request,
                            result: completion.result,
                            inventory: Self.browserPendingMaterial(inventory))
                    }
                }
                if revision != self.browserPendingDiscardRefreshRevision {
                    self.beginBrowserPendingDiscardRefreshIfNeeded()
                }
            }
        }
    }

    private static func browserPendingMaterial(_ inventory: BrowserPendingDiscardInventory) -> BrowserPendingMaterial<BrowserPendingDiscardToken> {
        switch inventory {
        case .unavailable: return .unknown
        case .empty: return .empty
        case .present(let scope): return .present(scope)
        }
    }

    func confirmBrowserPendingDiscard() {
        guard let store = browserIntakeStore, let request = browserPendingDiscard.beginDiscard() else { return }
        browserPendingDiscardRefreshRevision &+= 1
#if DEBUG || SOLSTONE_TEST_SUPPORT
        let resultBarrier = browserPendingDiscardResultBarrier
#endif
        Task.detached(priority: .utility) { [weak self, store] in
            let observation = store.discardPendingPages(request.scope)
#if DEBUG || SOLSTONE_TEST_SUPPORT
            await resultBarrier()
#endif
            let listener = await MainActor.run { () -> BrowserHostListener? in
                guard let self, self.browserIntakeStore === store else { return nil }
                self.browserPendingDiscardCompletion = (request, store, observation.result)
                self.refreshBrowserPendingDiscard()
                return self.browserHostListener
            }
            await listener?.refreshSnapshot()
        }
    }

    public func setBrowserIntakeEnabled(_ enabled: Bool) {
        var newConfig = config
        newConfig.isBrowserIntakeEnabled = enabled
        updateConfig(newConfig)
    }

    func beginBrowserRepair() {
        guard let token = browserRepair.click() else { return }
        let listener = browserHostListener
        let validity = browserRepairValidity
        let revision = validity.value
        let store = browserIntakeOwner?.store
        let destination = store?.getDestinationGeneration()
        let isCurrent: @Sendable () -> Bool = {
            validity.matches(revision) && store?.getDestinationGeneration() == destination
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            @MainActor func isStale() -> Bool {
                if !isCurrent() || token.attempt != self.browserRepair.attempt ||
                   token.destinationGeneration != self.browserRepair.destinationGeneration ||
                   token.lifecycleGeneration != self.browserRepair.lifecycleGeneration ||
                   token.viewGeneration != self.browserRepair.viewGeneration {
                    self.browserRepair.inFlight = false
                    return true
                }
                return false
            }

            var holdsFence = await listener?.holdsEndpointFence ?? false
            if isStale() { return }

            var endpoint: BrowserHostEndpointDisposition?
            let root = NativeHostPaths.hostDirectory()
            if holdsFence {
                endpoint = nil
            } else if let listener {
                endpoint = await listener.repairStaleEndpoint(rootURL: root, isCurrent: isCurrent)
                if isStale() { return }
            } else {
                endpoint = (try? BrowserHostEndpointFence(rootURL: root).repairStaleEndpoint()) ?? .refused
            }

            if endpoint == .refused {
                self.browserRepair.inFlight = false
                self.browserRepair.lastFailureReason = "endpoint_collision"
                Logger.general.error("Browser host endpoint repair refused")
                return
            }

            let bundleURL = Bundle.main.bundleURL
            let prodReport: BrowserHostRegistrationReport
            let devReport: BrowserHostRegistrationReport?
            if let contractRoot = BrowserContractProjection.vendorRootURL(bundleURL: bundleURL) {
                let registration = BrowserHostRegistration(
                    contractRoot: contractRoot,
                    helperURL: bundleURL.appendingPathComponent("Contents/MacOS/solstone-browser-host")
                )
                _ = registration.repair(mode: .production)
                prodReport = registration.check(mode: .production)
                if NativeHostMode.enabledModes.contains(.development) {
                    _ = registration.repair(mode: .development)
                    devReport = registration.check(mode: .development)
                } else {
                    devReport = nil
                }
            } else {
                prodReport = BrowserHostRegistrationReport(outcomes: [:], changedAny: false)
                devReport = nil
            }

            if isStale() { return }

            if !holdsFence, let listener, (endpoint == .absent || endpoint == .removed) {
                await listener.startIfNeeded(rootURL: root, isCurrent: isCurrent)
                if isStale() { return }
                holdsFence = await listener.holdsEndpointFence
                if isStale() { return }
            }

            if isStale() { return }

            await listener?.noteRegistration(prodReport, isCurrent: isCurrent)
            if isStale() { return }

            self.browserRepair.complete(
                token: token,
                report: prodReport,
                devReport: devReport,
                listenerHoldsFence: holdsFence,
                endpoint: endpoint
            )
        }
    }

    func refreshSafariExtensionState() {
        Task { await safariExtensionHealth.refresh() }
    }

    func openSafariExtensionSettings() {
        safariExtensionControl.showSettings { [weak self] opened in
            Task { @MainActor in
                self?.safariSettingsLaunch = opened ? .opened : .failed
                self?.refreshSafariExtensionState()
            }
        }
    }

    func openBrowserStore(_ brand: BrowserBrand) {
        browserStoreLaunch[brand] = performBrowserStoreOpen(
            brand: brand,
            catalog: browserStoreCatalog,
            open: browserStoreOpener
        )
    }
#endif

    var browserRowPermitted: Bool {
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
        browserIntakeIsReady(browserHostSnapshot.value, now: Date()) && !pauseManager.isPaused
#else
        false
#endif
    }

    var browserPauseEnabled: Bool {
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
        deckHasJournal && config.isBrowserIntakeEnabled && !browserHostSnapshot.value.shutdown && !browserHostSnapshot.value.quiescence
#else
        false
#endif
    }

    var browserRowPaused: Bool {
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
        deckHasJournal && pauseManager.isPaused && config.isBrowserIntakeEnabled && !isRecording
#else
        false
#endif
    }

    internal func currentJournalIdentity() -> JournalIdentityRead {
        let pairing: TunnelPairingIdentity?
        switch tunnelLifecycleOwner.pairingIdentityRead {
        case .failed:
            return .failed
        case .found(let identity):
            pairing = identity
        case .absent:
            pairing = nil
        }
        let topology = classifySetupTopology(
            serviceMode: config.serviceMode,
            serverURL: config.serverURL,
            isTunnelManaged: tunnelLifecycleOwner.isTunnelManaged,
            isPairedHome: tunnelLifecycleOwner.isPairedHome
        )
        guard let fingerprint = journalConnectionFingerprint(
            config: config,
            topology: topology,
            isTunnelManaged: tunnelLifecycleOwner.isTunnelManaged,
            tunnelPairing: pairing
        ) else {
            return .absent
        }
        return .identified(fingerprint)
    }

    internal func reevaluateTunnelPairing() async {
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
        browserRepair.destinationGeneration += 1
#endif
        let waited = isNeverPairedLocalOnly ? journalPillInputs.pending : 0
        await tunnelLifecycleOwner.reevaluatePairing()
        if waited > 0, !isNeverPairedLocalOnly {
            firstFill = FirstJournalFill(journal: tunnelLifecycleOwner.pairingIdentityRead, most: waited)
        }
        reconcileDashboardLockPairing()
        notices.routeOrPairingChanged()
        uploadCoordinator.refreshLastJournalDelivery()
    }

    internal func retryRevokedPairingRetirement() async {
        await tunnelLifecycleOwner.retryRevokedPairingRetirement()
    }

    internal var isPairedHome: Bool {
        tunnelLifecycleOwner.isPairedHome
    }

    internal var sameMachineHomeMigrationComplete: Bool {
        isPairedHome
    }

    internal func triggerSameMachineMigrationIfEligible() {
        guard !didAttemptSameMachineMigration,
              isEligibleForSameMachineMigration()
        else {
            return
        }

        didAttemptSameMachineMigration = true
        Task { @MainActor [weak self] in
            guard let self else { return }

            for (attempt, delay) in Self.sameMachineMigrationRetryDelays.enumerated() {
                if attempt > 0 {
                    do {
                        try await Task.sleep(for: delay)
                    } catch {
                        return
                    }
                }

                guard !self.ownerStartedPairingThisLaunch,
                      self.isEligibleForSameMachineMigration() else { return }
                await self.runSameMachineHomeMigration()
                guard self.shouldRetrySameMachineMigration else { return }
            }
        }
    }

    internal func isEligibleForSameMachineMigration() -> Bool {
        guard !isSnapshot,
              BundledJournalEndpoint.isBundledServiceURL(config.serverURL),
              let serverKey = config.serverKey?.trimmingCharacters(in: .whitespacesAndNewlines),
              !serverKey.isEmpty,
              config.serviceMode == .external,
              config.isUploadConfigured,
              !isPairedHome
        else {
            return false
        }

        return tunnelLifecycleOwner.sameMachineStoredPairingState == .noneHeld
    }

    private var shouldRetrySameMachineMigration: Bool {
        guard case let .failed(.pairStart(failure)) = sameMachineMigrationLastResult else {
            return false
        }
        switch failure {
        case .transport, .httpStatus(503):
            return true
        case .invalidURL, .requestEncoding, .notOwnJournal, .invalidResponse, .httpStatus(_), .decode, .emptyPairLink:
            return false
        }
    }

    private func runSameMachineHomeMigration() async {
        guard let baseURL = config.serverURL else {
            sameMachineMigrationLastResult = .notEligible
            return
        }

        // This adoption runs by itself for a journal the owner already had linked on this same
        // Mac. The ceremony would raise the mark question in the middle of a launch, so the
        // question waits until the ceremony is over. It is never answered for the owner: the
        // pairing stays held until they have seen the mark, the next time they open settings.
        isAdoptingSameMachineHomeAutomatically = true
        recorder.enqueue(.pairingAdoptionStarted)

        let result = await performSameMachineHomePairing(
            baseURL: baseURL,
            existingPairing: tunnelLifecycleOwner.sameMachineStoredPairingState,
            startPairing: sameMachinePairStart,
            submitPairingLink: { [pairingCoordinator] exactPairLink in
                await pairingCoordinator.submitPairingLink(exactPairLink)
                return pairingCoordinator.state
            }
        )
        sameMachineMigrationLastResult = result

        if case .pairingStarted = result {
            recorder.enqueue(.pairingAdoptionPaired)
        }
        isAdoptingSameMachineHomeAutomatically = false

        if case .failed(let failure) = result {
            recorder.enqueue(.pairingAdoptionFailed)
            Logger.setup.notice("same-machine home migration did not complete: \(String(describing: failure), privacy: .public)")
        }
    }

    typealias SupportingIdentityResolver = @MainActor @Sendable (String, String) async -> JournalIdentityResolution
    @ObservationIgnored
    private var supportingIdentityResolver: SupportingIdentityResolver = { base, instance in
        let fetcher = JournalIdentityFetcher(prepareRequest: { $0.attachLoopbackCapability() })
        return await fetcher.resolveIdentity(baseURL: base, expectedInstanceID: instance)
    }

    @MainActor
    internal func verifySupportingConnectionFromHandoff(
        baseURL: String = ServiceMode.bundledServiceURL,
        expectedHandoffID: UUID,
        expectedInstanceID: String,
        expectedCAFingerprint: String,
        operationIsCurrent: @escaping @MainActor () -> Bool = { !Task.isCancelled }
    ) async -> SupportingConnectionOutcome {
        let isAlreadyRecorded = self.isJournalMarkConfirmed && self.confirmedMark != nil &&
            self.currentDurablePairing?.instanceID == expectedInstanceID
        return await verifySupportingConnection(
            expectedInstanceID: expectedInstanceID,
            expectedCAFingerprint: expectedCAFingerprint,
            heldState: tunnelLifecycleOwner.sameMachineStoredPairingState,
            isMarkAlreadyRecorded: isAlreadyRecorded,
            operationIsCurrent: { [weak self] in
                operationIsCurrent() && self?.isTerminating == false
            },
            mayStartCeremony: { [weak self] in
                guard let self, operationIsCurrent(), !self.isTerminating,
                      self.setupModel.isPeerSupportingSetup,
                      self.setupModel.continuation?.accepted?.handoffID == expectedHandoffID else { return false }
                return self.tunnelLifecycleOwner.sameMachineStoredPairingState == .noneHeld &&
                    self.currentDurablePairing == nil
            },
            captureAdmission: { [weak self] in
                guard let self, operationIsCurrent() else { return nil }
                return self.beginSupportingJournalMarkConfirmationAttempt(
                    expectedHandoffID: expectedHandoffID,
                    expectedInstanceID: expectedInstanceID,
                    expectedCAFingerprint: expectedCAFingerprint
                )
            },
            confirmAdmission: { [weak self] admission in
                guard let self, operationIsCurrent() else { return false }
                guard let pairing = self.currentDurablePairing,
                      let revision = self.currentDurablePairingRevision,
                      revision == admission.revision,
                      pairing.instanceID == admission.instanceID,
                      admission.instanceID == expectedInstanceID else {
                    return false
                }
                return caChainContainsFingerprint(
                    caChainPEM: pairing.caChainPEM,
                    expectedLowerHex: expectedCAFingerprint
                )
            },
            startPairing: { [sameMachinePairStart] in
                let deviceLabel = await SPLPairingDefaults.deviceLabelOffMainThread()
                return await sameMachinePairStart(baseURL, deviceLabel)
            },
            verifyLink: { verifySameMachinePairLink($0) },
            submit: { [pairingCoordinator] exactPairLink in
                await pairingCoordinator.submitSupportingPairingLink(
                    exactPairLink, handoffID: expectedHandoffID,
                    expectedInstanceID: expectedInstanceID,
                    expectedCAFingerprint: expectedCAFingerprint,
                    while: operationIsCurrent
                )
                return pairingCoordinator.state
            },
            durableInstanceID: { [weak self] in
                self?.currentDurablePairing?.instanceID
            },
            resolveIdentity: { [weak self] in
                guard let self else { return .absent }
                guard let tunnelBase = tunnelIdentityBase(state: self.tunnelLifecycleOwner.state) else {
                    return .absent
                }
                return await self.supportingIdentityResolver(tunnelBase, expectedInstanceID)
            },
            record: { [weak self] revision in
                guard let self, operationIsCurrent(),
                      let pairing = self.currentDurablePairing,
                      let mark = await self.journalMarkDeriver(pairing),
                      operationIsCurrent(),
                      self.recordSupportingJournalMark(
                          handoffID: expectedHandoffID,
                          mark: mark,
                          expectedRevision: revision
                      ) else { return nil }
                return mark
            }
        )
    }

    /// The link from Settings to the journal on this Mac: the same checks as same-computer setup,
    /// with what setup hears from the journal app read from the journal on this Mac instead. It
    /// verifies over the tunnel and records the answer without asking.
    @MainActor
    internal func verifySameComputerLink(
        expected: PendingSameComputerLink,
        pairStart: SameMachinePairStartResponse
    ) async -> SupportingConnectionOutcome {
        await verifySupportingConnection(
            expectedInstanceID: expected.instanceID,
            expectedCAFingerprint: expected.caFingerprint,
            heldState: tunnelLifecycleOwner.sameMachineStoredPairingState,
            isMarkAlreadyRecorded: false,
            operationIsCurrent: { [weak self] in
                !Task.isCancelled && self?.isTerminating == false && self?.pendingSameComputerLink == expected
            },
            mayStartCeremony: { [weak self] in
                guard let self, !Task.isCancelled, !self.isTerminating,
                      self.pendingSameComputerLink == expected else { return false }
                return self.tunnelLifecycleOwner.sameMachineStoredPairingState == .noneHeld &&
                    self.currentDurablePairing == nil
            },
            captureAdmission: { [weak self] in
                guard let self, self.pendingSameComputerLink == expected,
                      case .connected = self.tunnelLifecycleOwner.state,
                      self.tunnelLifecycleOwner.localPort != nil,
                      !self.tunnelLifecycleOwner.ordinaryRouteRevoked,
                      let pairing = self.currentDurablePairing,
                      pairing.instanceID == expected.instanceID,
                      let revision = self.currentDurablePairingRevision,
                      PairingCredentialRevision(from: pairing) == revision,
                      caChainContainsFingerprint(caChainPEM: pairing.caChainPEM, expectedLowerHex: expected.caFingerprint) else {
                    return nil
                }
                self.pendingMarkCredentialRevision = revision
                return SupportingAdmission(revision: revision, instanceID: pairing.instanceID, caMatches: true)
            },
            confirmAdmission: { [weak self] admission in
                guard let self, let pairing = self.currentDurablePairing,
                      self.currentDurablePairingRevision == admission.revision,
                      pairing.instanceID == admission.instanceID else { return false }
                return caChainContainsFingerprint(caChainPEM: pairing.caChainPEM, expectedLowerHex: expected.caFingerprint)
            },
            startPairing: { .success(pairStart) },
            verifyLink: { verifySameMachinePairLink($0) },
            submit: { [pairingCoordinator] exactPairLink in
                await pairingCoordinator.submitPairingLink(exactPairLink, sameComputer: true)
                return pairingCoordinator.state
            },
            durableInstanceID: { [weak self] in
                self?.currentDurablePairing?.instanceID
            },
            resolveIdentity: { [weak self] in
                guard let self, let tunnelBase = tunnelIdentityBase(state: self.tunnelLifecycleOwner.state) else {
                    return .absent
                }
                return await self.supportingIdentityResolver(tunnelBase, expected.instanceID)
            },
            record: { [weak self] revision in
                guard let self, self.pendingSameComputerLink == expected,
                      let pairing = self.currentDurablePairing,
                      let mark = await self.journalMarkDeriver(pairing),
                      self.pendingSameComputerLink == expected,
                      self.recordJournalMarkConfirmed(mark: mark, expectedRevision: revision) else { return nil }
                return mark
            }
        )
    }

    /// Derives the mark of the stored pairing's pinned CA. A test can replace this.
    typealias JournalMarkDeriver = @MainActor @Sendable (StoredPairing) async -> JournalMark?
    @ObservationIgnored
    internal var journalMarkDeriver: JournalMarkDeriver = { pairing in
        await JournalMarkDerivation.mark(forCAChainPEM: pairing.caChainPEM)
    }

    /// The paths that never ask commit a switch at once: Settings' same-computer link, the automatic
    /// adoption, and peer-supporting setup.
    internal var switchAsksMark: Bool {
        !setupModel.isPeerSupportingSetup
            && !isAdoptingSameMachineHomeAutomatically
            && !pairingCoordinator.lastSubmissionWasSameComputer
    }

    /// Derives a held switch's mark and keeps nothing. A test can replace this.
    @ObservationIgnored
    internal var heldSwitchMarkDeriver: JournalMarkDeriver = { pairing in
        await JournalMarkDerivation.markKeepingNothing(forCAChainPEM: pairing.caChainPEM)
    }

    /// The mark to ask about for a held switch, from its own CA. `nil` draws as unavailable.
    internal func markForHeldSwitch(_ held: HeldSwitch) async -> JournalMark? {
        guard pairingCoordinator.heldSwitch == held,
              let mark = await heldSwitchMarkDeriver(held.pairing),
              pairingCoordinator.heldSwitch == held else { return nil }
        return mark
    }

    /// The owner answered for a held switch: commit it and record the answer against that pairing.
    /// `mark` is nil when it couldn't be worked out and the owner chose to continue.
    internal func commitHeldSwitch(attempt: UUID, mark: JournalMark?) async {
        await pairingCoordinator.commitHeldSwitch(attempt: attempt) { pairing in
            self.recordAnswerForNewPairing(pairing, mark: mark)
        }
        guard pairingCoordinator.state == .switched else {
            // The old pairing retired and the new one didn't land: its mark no longer stands.
            if pairingCoordinator.hasOpenInvalidation { clearConfirmedMark() }
            return
        }
        // The tunnel's own connect also lets held work go. This covers a tunnel already up.
        recordJournalMarkConfirmed(mark: mark, compared: mark != nil)
    }

    private func recordAnswerForNewPairing(_ pairing: StoredPairing, mark: JournalMark?) {
        withMutation(keyPath: \.isJournalMarkConfirmed) {
            confirmedMark = mark
            let journal = journalMarkConfirmationIdentity(for: pairing)
            if mark != nil {
                journalMarkConfirmationStore.confirm(journal)
            } else {
                journalMarkConfirmationStore.confirmWithoutComparison(journal)
            }
        }
        folderSource?.nudge()
        photosSource?.nudge()
        importSource?.nudge()
        terminalSource?.reconcile()
        nudgeSessionWorker()
    }

    /// A pairing left in use after a cold launch, direct re-pair, or non-replacing attempt keeps
    /// its confirmed mark on screen once re-derived from the stored CA.
    internal func restoreKeptJournalMark() async {
        guard confirmedMark == nil, isJournalMarkConfirmed else { return }
        await deriveConfirmedMark()
    }

    /// The mark to ask the owner about, bound to the credential it came from. `nil` draws as
    /// unavailable. The credential can take a moment to read as current right after it lands.
    internal func markForAnswer(
        attempts: Int = 30,
        interval: Duration = .milliseconds(100),
        questionKey: String? = nil
    ) async -> JournalMark? {
        if let pairing = currentDurablePairing,
           pairing.keyed?.phase == .unconfirmed {
            let activeStore = credentialStore ?? tunnelLifecycleOwner.credentialStore
            guard let slot = activeStore.keyedSlot else {
                pendingKeyedComparison = nil
                return nil
            }
            let handoff = currentKeyedHandoff
            let derived: (KeyedPairingSlot.Snapshot, MarkRenderSpec)? = await withCheckedContinuation { continuation in
                SPLFFI.queue.async {
                    do {
                        let snapshot = try slot.current()
                        guard snapshot.phase == .unconfirmed else {
                            continuation.resume(returning: nil)
                            return
                        }
                        let spec = try slot.comparison(snapshot)
                        continuation.resume(returning: (snapshot, spec))
                    } catch {
                        continuation.resume(returning: nil)
                    }
                }
            }
            guard let (snapshot, spec) = derived,
                  !spec.icon1.name.isEmpty,
                  !spec.icon2.name.isEmpty,
                  let mark = JournalMark.validate(JournalMark(spec)),
                  slot.isRevisionActive(snapshot), matchesKeyedHandoff(handoff) else {
                pendingKeyedComparison = nil
                return nil
            }
            if let questionKey {
                pendingKeyedComparison = (questionKey: questionKey, snapshot: snapshot, handoff: handoff)
            }
            return mark
        }
        var revision = beginJournalMarkConfirmationAttempt()
        var remaining = attempts
        while revision == nil, remaining > 0, !Task.isCancelled {
            try? await Task.sleep(for: interval)
            revision = beginJournalMarkConfirmationAttempt()
            remaining -= 1
        }
        guard let revision, let pairing = currentDurablePairing,
              let mark = await journalMarkDeriver(pairing),
              isCurrentJournalMarkAttempt(revision) else { return nil }
        return mark
    }

    /// A confirmed pairing's mark, from its stored CA. No connection is needed, and a pairing made
    /// before this Mac derived marks gets its mark here without being asked again.
    internal func deriveConfirmedMark() async {
        guard let pairing = currentDurablePairing else { return }
        let revision = PairingCredentialRevision(from: pairing)
        guard let mark = await journalMarkDeriver(pairing),
              let current = currentDurablePairing,
              PairingCredentialRevision(from: current) == revision else { return }
        setConfirmedMark(mark)
    }

    internal func beginSupportingJournalMarkConfirmationAttempt(
        expectedHandoffID: UUID,
        expectedInstanceID: String,
        expectedCAFingerprint: String
    ) -> SupportingAdmission? {
        guard setupModel.isPeerSupportingSetup else { return nil }
        guard let accepted = setupModel.continuation?.accepted,
              accepted.handoffID == expectedHandoffID,
              accepted.expectedInstanceID == expectedInstanceID else { return nil }
        guard case .connected = tunnelLifecycleOwner.state,
              tunnelLifecycleOwner.localPort != nil,
              !tunnelLifecycleOwner.ordinaryRouteRevoked,
              let pairing = currentDurablePairing,
              pairing.instanceID == expectedInstanceID,
              let revision = currentDurablePairingRevision,
              PairingCredentialRevision(from: pairing) == revision else { return nil }
        guard caChainContainsFingerprint(caChainPEM: pairing.caChainPEM, expectedLowerHex: expectedCAFingerprint) else { return nil }
        pendingMarkCredentialRevision = revision
        return SupportingAdmission(revision: revision, instanceID: pairing.instanceID, caMatches: true)
    }

    internal func recordSupportingJournalMark(
        handoffID: UUID,
        mark: JournalMark,
        expectedRevision: PairingCredentialRevision
    ) -> Bool {
        guard isCurrentJournalMarkAttempt(expectedRevision) else { return false }
        guard setupModel.isPeerSupportingSetup else { return false }
        guard let accepted = setupModel.continuation?.accepted, accepted.handoffID == handoffID else { return false }
        guard let revision = currentDurablePairingRevision, revision == expectedRevision else { return false }
        guard let pairing = currentDurablePairing, PairingCredentialRevision(from: pairing) == revision else { return false }
        guard caChainContainsFingerprint(caChainPEM: pairing.caChainPEM, expectedLowerHex: accepted.expectedCAFingerprint) else { return false }
        guard let journal = tunnelLifecycleOwner.cachedJournalMarkIdentity,
              journalMarkConfirmationIdentity(for: pairing) == journal else { return false }
        withMutation(keyPath: \.isJournalMarkConfirmed) {
            confirmedMark = mark
            journalMarkConfirmationStore.confirm(journal)
            uploadCoordinator.updatePairedIngestIdentity(currentPairedIngestIdentity())
            _ = pairingCoordinator.refreshPendingActions(markConfirmed: true)
            journalHomeBaseChangeToken += 1
            folderSource?.nudge()
            photosSource?.nudge()
            importSource?.reconcile()
            importSource?.nudge()
            terminalSource?.reconcile()
            nudgeSessionWorker()
            guard isPairedIngestReady else { return }
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
            if let owner = browserIntakeOwner {
                Task { await owner.scheduleDelivery() }
            }
#endif
            guard automaticObservationPipelineEnabled else { return }
            triggerTunnelConnectedSync(self)
        }
        pendingMarkCredentialRevision = nil
        reconcileDeviceHistoryPairing()
        return true
    }

    @discardableResult
    @MainActor
    internal func submitPairingInput(_ rawLink: String) async -> PairingFlowState {
        let trimmed = rawLink.trimmingCharacters(in: .whitespacesAndNewlines)
        let keyedCandidate: String
        if let comps = URLComponents(string: trimmed),
           comps.scheme?.lowercased() == "solstone",
           comps.user == nil, comps.password == nil, comps.port == nil,
           comps.host?.lowercased() == "pair",
           (comps.path.isEmpty || comps.path == "/"),
           comps.percentEncodedQuery == nil,
           let fragment = comps.percentEncodedFragment, !fragment.isEmpty {
            keyedCandidate = "https://go.solstone.app/p#\(fragment)"
        } else {
            keyedCandidate = trimmed
        }
        var keyedBytes = Data(keyedCandidate.utf8)
        let keyedKind = KeyedEnrollment.classify(keyedBytes)
        if keyedKind != nil {
            defer { wipeDataInPlace(&keyedBytes) }
            if blockReplacementIfNeeded(incomingKeyed: true) { return pairingCoordinator.state }
            if setupModel.phase != nil {
                guard setupModel.switchToOwnerComparison() else {
                    return pairingCoordinator.state
                }
            }
            beginOwnerPairingAttempt()
            await pairingCoordinator.submitKeyedPairingLink(keyedBytes)
            let resultState = pairingCoordinator.state
            if case .failed = resultState, !pairingCoordinator.hasOpenInvalidation {
                await restoreKeptJournalMark()
            } else if resultState == .saveFailed, !pairingCoordinator.hasOpenInvalidation {
                await restoreKeptJournalMark()
            }
            if setupModel.phase != nil, resultState == .paired {
                setupModel.armBringFrontAfterPairingDial()
            }
            return resultState
        }
        wipeDataInPlace(&keyedBytes)
        if blockReplacementIfNeeded(incomingKeyed: false) { return pairingCoordinator.state }
        switch translatePairingLink(trimmed) {
        case .failure(let error):
            pairingCoordinator.recordInvalidLink(reason: PairingCoordinator.invalidLinkReason(error))
            return pairingCoordinator.state
        case .success(let canonical):
            if setupModel.phase != nil {
                guard setupModel.switchToOwnerComparison() else {
                    return pairingCoordinator.state
                }
            }
            beginOwnerPairingAttempt()
            await pairingCoordinator.submitPairingLink(canonical)
            let resultState = pairingCoordinator.state
            let keptConfirmedPairing: Bool
            switch resultState {
            case .switchConfirmPending, .alreadyConnected:
                keptConfirmedPairing = true
            case .failed, .saveFailed:
                keptConfirmedPairing = !pairingCoordinator.hasOpenInvalidation
            default:
                keptConfirmedPairing = false
            }
            if keptConfirmedPairing {
                await restoreKeptJournalMark()
            }
            if setupModel.phase != nil,
               resultState == .paired || resultState == .switched || resultState == .alreadyConnected {
                setupModel.armBringFrontAfterPairingDial()
            }
            return resultState
        }
    }

    /// The owner started a pairing of their own: re-link, confirm, or a pasted link. The mark
    /// question is owed again, and the automatic adoption steps aside for the rest of this launch.
    internal func beginOwnerPairingAttempt() {
        clearConfirmedMark()
        isAdoptingSameMachineHomeAutomatically = false
        pendingSameComputerLink = nil
        ownerStartedPairingThisLaunch = true
    }

    internal func recordDiagnosticEvidence(_ code: DiagnosticEvidenceCode) {
        recorder.enqueue(code)
    }

    internal func clearLastSuccessfulJournalContact() {
        lastContactStore.clear()
        uploadCoordinator?.refreshLastSuccessfulJournalContact()
        uploadCoordinator?.refreshLastJournalDelivery()
    }

    internal func readDiagnosticEvidence() async -> DiagnosticEvidenceRead {
        await recorder.read()
    }

    public func refreshNotificationAuthorizationStatus() async {
        _ = await notices.refreshAuthorizationStatus()
    }

    public func refreshNotificationAuthorizationStatusSoon() {
        notices.refreshAuthorizationStatusSoon()
    }

    public func bootstrapNotificationAuthorization() async {
        await notices.bootstrapAuthorization()
    }

    public func elevateNotifications() {
        notices.elevateNotifications()
    }

    public func startObservingActivation() {
        guard activationObserver == nil else { return }
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.refreshMicrophoneAuthorization()
                _ = self.refreshSystemAudioAuthorization()
                await self.refreshNotificationAuthorizationStatus()
                self.shortcutController.handleApplicationDidBecomeActive()
                self.ingestStep5IfNeeded()
                self.importSource?.reconcile()
                self.screenshotSource?.nudge()
                if self.openSceneIds.contains(.settings) {
                    self.photosSource?.nudge()
                    self.nudgeSessionWorker(refreshStatus: true)
                }
                if self.setupModel.phase != nil {
                    await self.setupModel.reconcileSourcePermissions()
                }
            }
        }
    }

    internal func refreshMicrophoneAuthorization() {
        capture.refreshMicrophoneAuthorization()
    }

    @discardableResult
    internal func refreshSystemAudioAuthorization(notifyChange: Bool = true) -> Bool {
        capture.refreshSystemAudioAuthorization(notifyChange: notifyChange)
    }

    /// Prompts once after upgrade for owners who already have audio enabled (and have completed
    /// Setup with prior media grants), moving computer sound onto Core Audio Process Taps without
    /// blocking startup or disturbing owners who kept audio off.
    internal func promptSystemAudioOnUpgradeIfNeeded() async {
        guard !isSnapshot,
              !hasEvaluatedSystemAudioUpgradePrompt,
              setupModel.phase == nil,
              config.isMicrophoneCaptureEnabled,
              config.isSystemAudioCaptureEnabled,
              capture.screenRecordingEverGranted || capture.microphoneEverGranted,
              !capture.systemAudioHasPrompted()
        else { return }
        hasEvaluatedSystemAudioUpgradePrompt = true
        _ = capture.refreshSystemAudioAuthorization(notifyChange: false)
        guard systemAudioAuthorizationCause == .notDetermined else { return }
        capture.markSystemAudioPrompted()
        let granted = await capture.requestSystemAudioAuthorization()
        if granted && !capture.isExplicitlyStopped {
            await applySelectedSourcesToRunningSession()
        }
    }

    /// Starts the guided microphone grant flow from Home or the audio pane.
    /// Fires the native OS dialog on first ask, or opens System Settings with the floating
    /// companion reminder when previously denied.
    internal func beginGuidedMicrophonePermission() {
        capture.clearExplicitStop()
        if !isSnapshot {
            refreshMicrophoneAuthorization()
        }
        if microphoneGranted {
            guard !isSnapshot else { return }
            Task { @MainActor [weak self] in
                guard let self, !self.capture.isExplicitlyStopped else { return }
                await self.applySelectedSourcesToRunningSession()
            }
            return
        }
        switch microphoneAuthorizationCause {
        case .notDetermined:
            guard !isSnapshot else { return }
            Task { @MainActor [weak self] in
                await PermissionChecker().requestMicrophone()
                guard let self else { return }
                self.refreshMicrophoneAuthorization()
                guard !self.capture.isExplicitlyStopped else { return }
                await self.applySelectedSourcesToRunningSession()
            }
        case .denied, .unknown:
            guard !isSnapshot else { return }
            PermissionCompanionCoordinator.shared.openSystemSettings(
                for: .microphone,
                appState: self
            )
        case .restricted, .authorized:
            break
        }
    }

    /// Starts the guided computer sound (`kTCCServiceAudioCapture`) grant flow from the audio pane
    /// or Home audio switch. Fires the native macOS System Audio dialog on first ask, or opens
    /// System Settings with the lower-list floating companion HUD when previously denied.
    internal func beginGuidedSystemAudioPermission() {
        capture.clearExplicitStop()
        if !isSnapshot {
            _ = refreshSystemAudioAuthorization(notifyChange: false)
        }
        if systemAudioGranted {
            guard !isSnapshot else { return }
            Task { @MainActor [weak self] in
                guard let self, !self.capture.isExplicitlyStopped else { return }
                await self.applySelectedSourcesToRunningSession()
            }
            return
        }
        switch systemAudioAuthorizationCause {
        case .notDetermined:
            guard !isSnapshot else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = await self.capture.requestSystemAudioAuthorization()
                guard !self.capture.isExplicitlyStopped else { return }
                await self.applySelectedSourcesToRunningSession()
            }
        case .denied, .unknown:
            guard !isSnapshot else { return }
            PermissionCompanionCoordinator.shared.openSystemSettings(
                for: .systemAudio,
                appState: self
            )
        case .authorized:
            break
        }
    }

    /// Starts the guided audio grant sequence when turning Audio ON (microphone first, then
    /// computer sound when enabled and not yet asked).
    internal func beginGuidedAudioPermissions() {
        capture.clearExplicitStop()
        if !isSnapshot {
            refreshMicrophoneAuthorization()
            _ = refreshSystemAudioAuthorization(notifyChange: false)
        }
        let wantsSystemAudio = config.selectedSources.contains(.systemAudio)
        if microphoneGranted && (!wantsSystemAudio || systemAudioGranted) {
            guard !isSnapshot else { return }
            Task { @MainActor [weak self] in
                guard let self, !self.capture.isExplicitlyStopped else { return }
                await self.applySelectedSourcesToRunningSession()
            }
            return
        }
        guard !isSnapshot else { return }
        if !microphoneGranted {
            switch microphoneAuthorizationCause {
            case .notDetermined:
                Task { @MainActor [weak self] in
                    await PermissionChecker().requestMicrophone()
                    guard let self else { return }
                    self.refreshMicrophoneAuthorization()
                    if self.config.selectedSources.contains(.systemAudio) {
                        _ = self.capture.refreshSystemAudioAuthorization(notifyChange: false)
                        if self.systemAudioAuthorizationCause == .notDetermined {
                            _ = await self.capture.requestSystemAudioAuthorization()
                        }
                    }
                    guard !self.capture.isExplicitlyStopped else { return }
                    await self.applySelectedSourcesToRunningSession()
                }
                return
            case .denied, .unknown:
                PermissionCompanionCoordinator.shared.openSystemSettings(
                    for: .microphone,
                    appState: self
                )
                return
            case .restricted, .authorized:
                break
            }
        }
        if wantsSystemAudio && !systemAudioGranted {
            beginGuidedSystemAudioPermission()
        }
    }

    /// Single shared Screen Recording grant poll used by the Home screen pane, Setup Step 6, and
    /// the floating companion HUD. Routes through `capture.screenPermissionProvider` and immediately
    /// reconciles capture when an in-process live grant succeeds without needing a restart.
    @discardableResult
    internal func pollScreenRecordingGrantProgress() async -> Bool {
        let grantedLive = await capture.pollScreenRecordingGrantProgress()
        if grantedLive, !(capture.isExplicitlyStopped || capture.isUserStopped) {
            await applySelectedSourcesToRunningSession()
        }
        return grantedLive
    }

    /// Starts the guided Screen Recording flow from Home, the screen pane, or Setup.
    /// On first prompt (`!hasPrompted && !openSettingsImmediately`), triggers Apple's native
    /// sheet and arms the floating companion HUD silently so it docks the moment System Settings
    /// appears. On repeat clicks (where macOS silently ignores `SCShareableContent`), opens
    /// Screen & System Audio Recording directly with the docked companion HUD.
    internal func beginGuidedScreenRecordingPermission(
        openSettingsImmediately: Bool = false,
        clearingOwnerStop: Bool = true,
        onReopenScreen: (@MainActor () -> Void)? = nil
    ) {
        // Asking with screen off isn't asking to start anything, so a stop stays a stop.
        if clearingOwnerStop { capture.clearOwnerStop() }
        capture.noteApplicationDidBecomeActive()
        guard !screenRecordingGranted else { return }
        guard !isSnapshot else { return }
        let shouldOpenDirectly = openSettingsImmediately || capture.screenRecordingHasPrompted()
        if shouldOpenDirectly {
            PermissionChecker().promptScreenRecording()
            PermissionCompanionCoordinator.shared.openSystemSettings(
                for: .screenRecording,
                appState: self,
                onReopenScreen: onReopenScreen
            )
        } else {
            PermissionCompanionCoordinator.shared.arm(
                for: .screenRecording,
                appState: self,
                onReopenScreen: onReopenScreen
            )
            PermissionChecker().promptScreenRecording()
        }
    }

    /// Auto-adds any newly detected microphones to the priority list
    public func syncMicrophonePriorityList() {
        let available = audioDeviceMonitor.availableDevices
        var configChanged = false

        for device in available {
            if config.addMicrophone(device) {
                configChanged = true
            }
        }
        if config.reseedBluetoothMicrophones(connectedBluetoothUIDs: Set(available.filter { $0.transportType == .bluetooth }.map(\.uid))) {
            configChanged = true
        }

        if configChanged {
            do {
                try config.save()
                configSaveError = nil
            } catch {
                Logger.general.error("Failed to save config: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: - Initialization

    private static func makeHomeBaseURLResolver(target: AppStateBridgeTarget) -> HomeBaseURLResolver {
        HomeBaseURLResolver { [target] in
            await MainActor.run {
                guard let state = target.state else {
                    return .held
                }
                let owner = state.tunnelLifecycleOwner
                if !owner.isTunnelManaged {
                    return Self.homeBase(
                        tunnelManaged: false,
                        admissionReady: false,
                        routeRevoked: false,
                        localPort: nil,
                        configuredServerURL: state.config.serverURL
                    )
                }
                guard !owner.ordinaryRouteRevoked, let localPort = owner.localPort else {
                    return .held
                }
                return Self.homeBase(
                    tunnelManaged: true,
                    admissionReady: state.cachedPairingAdmissionIsReady,
                    routeRevoked: false,
                    localPort: localPort,
                    configuredServerURL: state.config.serverURL
                )
            }
        }
    }

    internal static func makeHomeBaseURLResolverForTesting(_ state: AppState) -> HomeBaseURLResolver {
        let target = AppStateBridgeTarget()
        target.state = state
        return makeHomeBaseURLResolver(target: target)
    }

    internal static func homeBase(
        tunnelManaged: Bool,
        admissionReady: Bool,
        routeRevoked: Bool,
        localPort: Int?,
        configuredServerURL: String?
    ) -> ResolvedHomeBase {
        if tunnelManaged {
            guard admissionReady, !routeRevoked, let localPort else { return .held }
            return .url("http://127.0.0.1:\(localPort)")
        }
        guard let configuredServerURL else { return .held }
        return .url(configuredServerURL)
    }

    /// Ingest never falls back to the configured external server. Journal v3 is
    /// available only over an established paired loopback tunnel.
    private static func makeIngestBaseURLResolver(target: AppStateBridgeTarget) -> HomeBaseURLResolver {
        HomeBaseURLResolver { [target] in
            await MainActor.run {
                guard let state = target.state else { return .held }
                let owner = state.tunnelLifecycleOwner
                guard case .connected = owner.state,
                      let localPort = owner.localPort,
                      let identity = owner.cachedPairingIdentity,
                      !owner.ordinaryRouteRevoked,
                      state.isJournalMarkConfirmed else {
                    return .held
                }
                return Self.ingestBaseURL(
                    lifecycleState: owner.state,
                    localPort: localPort,
                    pairingIdentity: identity,
                    journalMarkConfirmed: true,
                    admissionReady: state.cachedPairingAdmissionIsReady
                )
            }
        }
    }

    internal static func makeIngestBaseURLResolverForTesting(_ state: AppState) -> HomeBaseURLResolver {
        let target = AppStateBridgeTarget()
        target.state = state
        return makeIngestBaseURLResolver(target: target)
    }

    internal static func ingestBaseURL(
        lifecycleState: TunnelLifecycleState,
        localPort: Int?,
        pairingIdentity: TunnelPairingIdentity?,
        journalMarkConfirmed: Bool,
        admissionReady: Bool = true
    ) -> ResolvedHomeBase {
        guard case .connected = lifecycleState,
              let localPort,
              pairingIdentity != nil,
              admissionReady,
              journalMarkConfirmed else {
            return .held
        }
        return .url("http://127.0.0.1:\(localPort)")
    }

    internal var isPairedIngestReady: Bool {
        let owner = tunnelLifecycleOwner
        guard case .connected = owner.state,
              owner.localPort != nil,
              owner.cachedPairingIdentity != nil,
              !owner.ordinaryRouteRevoked,
              cachedPairingAdmissionIsReady else {
            return false
        }
        return isJournalMarkConfirmed
    }

    /// Whether the owner has confirmed the paired journal's mark, or chose to continue
    /// when the check could not finish. Nothing captured here is sent until they have.
    internal var isJournalMarkConfirmed: Bool {
        access(keyPath: \.isJournalMarkConfirmed)
        if let keyedPhase = tunnelLifecycleOwner.cachedKeyedPhase {
            return keyedPhase == .approved || keyedPhase == .confirmed
        }
        guard let journal = tunnelLifecycleOwner.cachedJournalMarkIdentity else {
            return false
        }
        return journalMarkConfirmationStore.isConfirmed(journal, mayGrandfather: tunnelLifecycleOwner.cachedPairingIsBoundToCA)
    }

    /// A pairing whose mark question is still open: connected and not yet answered. The automatic
    /// same-machine adoption and a same-computer link still verifying never ask.
    internal var needsJournalMarkConfirmation: Bool {
        if tunnelLifecycleOwner.cachedKeyedPhase == .unconfirmed {
            return !tunnelLifecycleOwner.ordinaryRouteRevoked && !setupModel.isPeerSupportingSetup
        }
        let tunnelManaged = tunnelLifecycleOwner.isTunnelManaged
        let lifecycleState = tunnelLifecycleOwner.state
        let adoptingAutomatically = isAdoptingSameMachineHomeAutomatically || sameComputerLinkAwaitsVerification
        let routeRevoked = tunnelLifecycleOwner.ordinaryRouteRevoked
        let journalIdentity = tunnelLifecycleOwner.cachedJournalMarkIdentity
        let confirmed = isJournalMarkConfirmed
        guard tunnelManaged,
              case .connected = lifecycleState,
              !adoptingAutomatically,
              !routeRevoked,
              journalIdentity != nil,
              !confirmed else {
            return false
        }
        return Self.needsJournalMarkConfirmation(
            tunnelManaged: tunnelManaged,
            lifecycleState: lifecycleState,
            adoptingAutomatically: adoptingAutomatically,
            journalIdentity: journalIdentity,
            journalMarkConfirmed: confirmed,
            admissionReady: cachedPairingAdmissionIsReady
        )
    }

    internal static func needsJournalMarkConfirmation(
        tunnelManaged: Bool,
        lifecycleState: TunnelLifecycleState,
        adoptingAutomatically: Bool,
        journalIdentity: String?,
        journalMarkConfirmed: Bool,
        admissionReady: Bool = true
    ) -> Bool {
        guard tunnelManaged,
              case .connected = lifecycleState,
              !adoptingAutomatically,
              admissionReady else {
            return false
        }
        return journalIdentity != nil && !journalMarkConfirmed
    }

    /// Whether the owner's answer for the paired journal came from matching its mark, which is
    /// what lets a surface say this is their journal. Continuing with no mark to compare doesn't.
    internal var isJournalMarkCompared: Bool {
        access(keyPath: \.isJournalMarkConfirmed)
        guard isJournalMarkConfirmed,
              let journal = tunnelLifecycleOwner.cachedJournalMarkIdentity else { return false }
        return journalMarkConfirmationStore.uncomparedJournal != journal
    }

    /// Records the owner's answer for the paired journal and lets held work go. `compared` is false
    /// when they continued with no mark to compare.
    @discardableResult
    internal func recordJournalMarkConfirmed(
        mark: JournalMark? = nil,
        expectedRevision: PairingCredentialRevision? = nil,
        compared: Bool = true
    ) -> Bool {
        guard !setupModel.isPeerSupportingSetup else { return false }
        if currentDurablePairing?.isKeyed == true {
            return false
        }
        guard let revision = currentDurablePairingRevision,
              expectedRevision == nil || (!tunnelLifecycleOwner.ordinaryRouteRevoked
                && Self.markAnswerRevisionMatches(
                    expected: expectedRevision,
                    current: revision,
                    activeAttempt: pendingMarkCredentialRevision
                )),
              let pairing = currentDurablePairing,
              PairingCredentialRevision(from: pairing) == revision,
              let journal = tunnelLifecycleOwner.cachedJournalMarkIdentity,
              journalMarkConfirmationIdentity(for: pairing) == journal else { return false }
        withMutation(keyPath: \.isJournalMarkConfirmed) {
            if let mark { confirmedMark = mark }
            if compared {
                journalMarkConfirmationStore.confirm(journal)
            } else {
                journalMarkConfirmationStore.confirmWithoutComparison(journal)
            }
            uploadCoordinator.updatePairedIngestIdentity(currentPairedIngestIdentity())
            _ = pairingCoordinator.refreshPendingActions(markConfirmed: true)
            journalHomeBaseChangeToken += 1
            folderSource?.nudge()
            photosSource?.nudge()
            importSource?.reconcile()
            importSource?.nudge()
            terminalSource?.reconcile()
            nudgeSessionWorker()
            guard isPairedIngestReady else { return }
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
            if let owner = browserIntakeOwner {
                Task { await owner.scheduleDelivery() }
            }
#endif
            guard automaticObservationPipelineEnabled else { return }
            triggerTunnelConnectedSync(self)
        }
        pendingMarkCredentialRevision = nil
        reconcileDeviceHistoryPairing()
        return true
    }

    /// A fetched answer must still name both the current durable credential and
    /// the active mark attempt before it can change confirmation state.
    internal static func markAnswerRevisionMatches(
        expected: PairingCredentialRevision?,
        current: PairingCredentialRevision,
        activeAttempt: PairingCredentialRevision?
    ) -> Bool {
        guard let expected else { return true }
        return expected == current && activeAttempt == expected
    }

    @ObservationIgnored private var pendingMarkCredentialRevision: PairingCredentialRevision?
    @ObservationIgnored private var pendingKeyedComparison: (questionKey: String, snapshot: KeyedPairingSlot.Snapshot, handoff: SetupAcceptedStep5Snapshot?)?

    internal var canResumeKeyedComparison: Bool {
        guard tunnelLifecycleOwner.cachedKeyedPhase == .unconfirmed,
              !tunnelLifecycleOwner.ordinaryRouteRevoked else { return false }
        if setupModel.isPeerSupportingSetup, case .failed = setupModel.connectionStepState { return false }
        return true
    }

    internal var currentKeyedHandoff: SetupAcceptedStep5Snapshot? {
        guard setupModel.isPeerSupportingSetup else { return nil }
        return setupModel.continuation?.accepted
    }

    internal func matchesKeyedHandoff(_ handoff: SetupAcceptedStep5Snapshot?) -> Bool {
        guard let handoff else { return !setupModel.isPeerSupportingSetup }
        guard handoff == currentKeyedHandoff, let pairing = currentDurablePairing,
              pairing.keyed?.phase == .unconfirmed, pairing.instanceID == handoff.expectedInstanceID else { return false }
        return caChainContainsFingerprint(caChainPEM: pairing.caChainPEM, expectedLowerHex: handoff.expectedCAFingerprint)
    }
    @ObservationIgnored private var keyedConfirmInFlight = false

    internal enum KeyedConfirmOutcome {
        case confirmed
        case failed
        case alreadyInFlight
    }

    internal var isKeyedConfirmInFlight: Bool { keyedConfirmInFlight }

    internal var isCurrentPairingKeyed: Bool {
        tunnelLifecycleOwner.cachedKeyedPhase != nil
    }

    internal func clearPendingKeyedComparison() {
        pendingKeyedComparison = nil
    }

    internal func hasPendingKeyedComparison(for questionKey: String?) -> Bool {
        guard let questionKey, let pending = pendingKeyedComparison else { return false }
        return pending.questionKey == questionKey
    }

    internal func confirmKeyedPairingOutcome(questionKey: String, mark: JournalMark) async -> KeyedConfirmOutcome {
        guard !keyedConfirmInFlight else { return .alreadyInFlight }
        let activeStore = credentialStore ?? tunnelLifecycleOwner.credentialStore
        guard !tunnelLifecycleOwner.ordinaryRouteRevoked,
              let pending = pendingKeyedComparison,
              matchesKeyedHandoff(pending.handoff),
              pending.questionKey == questionKey,
              let slot = activeStore.keyedSlot else {
            return .failed
        }
        keyedConfirmInFlight = true
        defer { keyedConfirmInFlight = false }
        let approved: KeyedPairingSlot.Snapshot? = await withCheckedContinuation { continuation in
            SPLFFI.queue.async {
                do {
                    let next = try slot.change(pending.snapshot, .approve)
                    continuation.resume(returning: next.phase == .approved ? next : nil)
                } catch {
                    continuation.resume(returning: nil)
                }
            }
        }
        pendingKeyedComparison = nil
        guard let approved,
              let pairing = try? activeStore.load(),
              pairing.keyed?.revision == approved.revision else {
            return .failed
        }
        let journal = journalMarkConfirmationIdentity(for: pairing)
        withMutation(keyPath: \.isJournalMarkConfirmed) {
            tunnelLifecycleOwner.refreshCachedKeyedProjectionIfNeeded()
            confirmedMark = mark
            journalMarkConfirmationStore.confirm(journal)
            uploadCoordinator?.updatePairedIngestIdentity(currentPairedIngestIdentity())
            journalHomeBaseChangeToken += 1
            folderSource?.nudge()
            photosSource?.nudge()
            importSource?.reconcile()
            importSource?.nudge()
            terminalSource?.reconcile()
            nudgeSessionWorker()
            #if SOLSTONE_BROWSER_INTAKE_PREVIEW
            if let owner = browserIntakeOwner {
                Task { await owner.scheduleDelivery() }
            }
            #endif
        }
        pendingMarkCredentialRevision = nil
        reconcileDeviceHistoryPairing()
        await restartSourcesFirstSetup()
        await reevaluateTunnelPairing()
        return .confirmed
    }

    /// True while a new pairing with this Mac's own journal is being approved, so nothing opens the
    /// question about it meanwhile.
    @ObservationIgnored internal var isApprovingOwnJournal = false

    /// Approves the mark of a pairing just made with this account's own journal, without asking.
    /// `socketJID` is the id that journal gave over the account's own socket in this attempt, and it
    /// has to be the id this pairing's key derives. The mark is drawn from that id, so the owner's
    /// answer could add nothing. Anything short of that leaves the pairing unanswered, sending
    /// nothing, and the app asks. A saved handoff or a loopback address never reaches here alone.
    internal func approveOwnJournal(socketJID: String, handoff: SetupAcceptedStep5Snapshot?) async {
        let key = UUID().uuidString
        guard !Task.isCancelled, matchesKeyedHandoff(handoff),
              let mark = await markForAnswer(questionKey: key) else { return }
        guard !Task.isCancelled, matchesKeyedHandoff(handoff),
              pendingKeyedComparison?.questionKey == key,
              pendingKeyedComparison?.snapshot.binding?.jid == socketJID else {
            if hasPendingKeyedComparison(for: key) { clearPendingKeyedComparison() }
            return
        }
        if await confirmKeyedPairing(questionKey: key, mark: mark) {
            Logger.journalMark.notice("journal-mark approved: this account's own journal named itself over its socket")
        }
    }

    internal func confirmKeyedPairing(questionKey: String, mark: JournalMark) async -> Bool {
        await confirmKeyedPairingOutcome(questionKey: questionKey, mark: mark) == .confirmed
    }

    internal var currentDurablePairingRevision: PairingCredentialRevision? {
        if let credentialStore {
            guard let identity = tunnelLifecycleOwner.cachedPairingIdentity else { return nil }
            return credentialStore.currentAdmittedRevision(matching: identity)
        }
        guard let pairing = currentDurablePairing,
              tunnelLifecycleOwner.carriedPairingAdmission == .ready else { return nil }
        return PairingCredentialRevision(from: pairing)
    }

    internal var cachedAdmittedPairingRevision: PairingCredentialRevision? {
        if let credentialStore {
            guard let identity = tunnelLifecycleOwner.cachedPairingIdentity else { return nil }
            return credentialStore.cachedAdmittedRevision(matching: identity)
        }
        return currentDurablePairingRevision
    }

    internal var cachedPairingAdmissionIsReady: Bool {
        if let credentialStore {
            guard let identity = tunnelLifecycleOwner.cachedPairingIdentity else { return false }
            return credentialStore.cachedAdmissionIsReady(matching: identity)
        }
        return currentDurablePairing != nil && tunnelLifecycleOwner.carriedPairingAdmission == .ready
    }

    internal var currentDurablePairing: StoredPairing? {
        if let credentialStore { return try? credentialStore.load() }
        return tunnelLifecycleOwner.currentStoredPairing()
    }

    internal var cachedHasDurablePairing: Bool {
        if let credentialStore { return credentialStore.cachedHasDurablePairing() }
        return tunnelLifecycleOwner.cachedPairingIdentity != nil
    }

    internal func beginJournalMarkConfirmationAttempt() -> PairingCredentialRevision? {
        guard !setupModel.isPeerSupportingSetup else { return nil }
        guard !tunnelLifecycleOwner.ordinaryRouteRevoked,
              let revision = currentDurablePairingRevision else { return nil }
        pendingMarkCredentialRevision = revision
        return revision
    }

    internal var currentJournalMarkAttemptRevision: PairingCredentialRevision? {
        pendingMarkCredentialRevision
    }

    internal func isCurrentJournalMarkAttempt(_ revision: PairingCredentialRevision) -> Bool {
        pendingMarkCredentialRevision == revision && currentDurablePairingRevision == revision &&
            !tunnelLifecycleOwner.ordinaryRouteRevoked
    }

    /// The owner paired a new journal, so every source starts its first setup again for it.
    /// Adopting a journal this Mac already had linked isn't a new pairing.
    @MainActor
    internal static func applyTilesStatus(
        _ availability: TilesAvailability,
        lockRevision: String?,
        to flow: WebTileOpenFlow
    ) {
        switch availability {
        case .on:
            flow.lockRevisionChanged(to: lockRevision)
            flow.verifyOpenTile()
        case .unreadable:
            flow.lockRevisionChanged(to: lockRevision)
        case .off, .unavailable:
            flow.tilesOff()
        case .unknown:
            break
        }
    }

    internal func restartSourcesFirstSetup() async {
        guard !isAdoptingSameMachineHomeAutomatically else { return }
        sharedSources?.wipe()
        discoveryCatalog?.wipe()
        glow?.wipe()
        tilePins?.wipe()
        WebTileOpener.shared.forgetJournal()
        dashboardLockPairingState = .cleared
        journalPage.retire()
        dashboardLock.changeJournal()
        notices.discardPendingDeviceHistory()
        if !reconcileDeviceHistoryPairingAndReportChange() {
            notices.routeOrPairingChanged()
        }
        sessionGeneration += 1
        sessionSyncController.resetForPairingChange()
        await obsidianSource?.restartFirstSetup()
        await screenshotSource?.restartFirstSetup()
        await photosSource?.restartFirstSetup()
        await folderSource?.restartFirstSetup()
        await terminalSource?.restartFirstSetup()
        importSource?.nudge()
        nudgeSessionWorker()
    }

    internal func clearJournalMarkConfirmation() {
        exportTransferManager.cancelPendingPicker()
        sharedSources?.wipe()
        discoveryCatalog?.wipe()
        glow?.wipe()
        tilePins?.wipe()
        WebTileOpener.shared.forgetJournal()
        dashboardLockPairingState = .cleared
        journalPage.retire()
        dashboardLock.changeJournal()
        // A cleared answer also ends any mark attempt for the old credential, so a
        // later pairing never compares its answer against a stale revision.
        pendingMarkCredentialRevision = nil
        pendingKeyedComparison = nil
        confirmedMark = nil
        withMutation(keyPath: \.isJournalMarkConfirmed) {
            journalMarkConfirmationStore.clear()
            uploadCoordinator?.updatePairedIngestIdentity(currentPairedIngestIdentity())
            _ = pairingCoordinator.refreshPendingActions(markConfirmed: false)
        }
        notices.discardPendingDeviceHistory()
        if !reconcileDeviceHistoryPairingAndReportChange() {
            notices.routeOrPairingChanged()
        }
        importSource?.nudge()
        photosSource?.nudge()
        sessionSyncController.resetForPairingChange()
    }

    /// The sync identity is the paired journal whose mark the owner answered, not
    /// whether its carrier is up right now. A carrier that drops and returns must
    /// not reset upload hold-offs or discard an answer already received; while it
    /// is down, the home-base resolver holds sends.
    private func currentPairedIngestIdentity() -> TunnelPairingIdentity? {
        guard isJournalMarkConfirmed, currentDurablePairingAdmissionIsReady else { return nil }
        return tunnelLifecycleOwner.cachedPairingIdentity
    }

    internal var currentDurablePairingAdmissionIsReady: Bool {
        currentDurablePairingRevision != nil
    }

    internal func cachedActiveJournalWebsiteDataStoreID() -> UUID? {
        guard !tunnelLifecycleOwner.ordinaryRouteRevoked,
              let journalWebDataStore,
              let credentialStore,
              let pairing = credentialStore.cachedPairingOrLoad(),
              let identity = tunnelLifecycleOwner.cachedPairingIdentity,
              identity.instanceID == pairing.instanceID,
              identity.fingerprint == pairing.fingerprint
        else { return nil }
        return journalWebDataStore.cachedStoreID(for: pairing, admittedBy: credentialStore)
    }

    internal func journalWebsiteDataStore(for storeID: UUID?) -> WKWebsiteDataStore {
        guard let storeID, let journalWebDataStore else {
            return JournalWindowWebsiteDataStore.sharedNonPersistent
        }
        return journalWebDataStore.dataStore(for: storeID)
    }

    internal func resolveHomeBase() async -> ResolvedHomeBase {
        await homeBaseURLResolver.resolve()
    }

    /// The journal window's base. The owner can type into a journal from there, so it waits
    /// for the mark answer like everything else that sends; the mark check itself uses
    /// `resolveHomeBase` and is never held by this.
    internal func resolveJournalWindowBase() async -> ResolvedHomeBase {
        #if DEBUG || SOLSTONE_TEST_SUPPORT
        // Test host only, compiled out of production: runs a fixture page, such as the journal's
        // import host conformance kit, through the real journal window.
        if let fixture = ProcessInfo.processInfo.environment["SOLSTONE_JOURNAL_WINDOW_FIXTURE_URL"], !fixture.isEmpty {
            return .url(fixture)
        }
        #endif
        return Self.journalWindowBase(
            homeBase: await resolveHomeBase(),
            tunnelManaged: tunnelLifecycleOwner.isTunnelManaged,
            pairingHeld: tunnelLifecycleOwner.cachedJournalMarkIdentity != nil,
            journalMarkConfirmed: isJournalMarkConfirmed
        )
    }

    internal static func journalWindowBase(
        homeBase: ResolvedHomeBase,
        tunnelManaged: Bool,
        pairingHeld: Bool,
        journalMarkConfirmed: Bool
    ) -> ResolvedHomeBase {
        guard tunnelManaged, pairingHeld, !journalMarkConfirmed else {
            return homeBase
        }
        return .held
    }

    internal func resolveIngestBase() async -> ResolvedHomeBase {
        await ingestBaseURLResolver.resolve()
    }

    internal func setConfirmedMark(_ mark: JournalMark) {
        confirmedMark = mark
        importSource?.nudge()
    }

    internal func clearConfirmedMark() {
        pendingKeyedComparison = nil
        confirmedMark = nil
        importSource?.nudge()
    }

    init(
        config: AppConfig,
        nativeSetupEnabled: Bool,
        notifier: any UserNotifying = UNUserNotificationCenterNotifier(),
        loginService: any LoginItemService = LiveLoginItemService(),
        automaticObservationPipelineEnabled: Bool = true,
        triggerTunnelConnectedSync: @escaping @MainActor @Sendable (AppState) -> Void = {
            $0.uploadCoordinator.triggerSync()
        },
        journalURLOpener: @escaping @MainActor @Sendable (URL) -> Bool = { NSWorkspace.shared.open($0) },
        recorder: DiagnosticEvidenceRecorder = .dormant,
        screenPermissionProvider: ScreenRecordingPermissionProvider = .live,
        systemAudioPermissionProvider: SystemAudioPermissionProvider = .live,
        logAdapter: DiagnosticEvidenceLoggingAdapter = .live
    ) {
        let pauseManager = PauseManager(defaults: .standard)
        let captureTarget = AppStateBridgeTarget()
        let registrar = CarbonPauseShortcutRegistrar()
        let shortcutController = PauseShortcutController(
            registrar: registrar,
            pausePort: pauseManager,
            onPersistChord: { [weak captureTarget] chord in
                guard let state = captureTarget?.state else { return }
                var newConfig = state.config
                newConfig.pauseShortcut = chord
                state.updateConfig(newConfig)
            }
        )
        self.shortcutController = shortcutController
        let storageManager = StorageManager()
        let audioDeviceMonitor = AppState.makeAudioDeviceMonitor()
        let homeBaseURLTarget = AppStateBridgeTarget()
        let fingerprintTarget = AppStateBridgeTarget()
        let recoveryCoordinator = IncompleteSegmentRecoveryCoordinator.shared
        let lastContactStore = UserDefaultsLastSuccessfulJournalContactStore()
        let journalMarkConfirmationStore = UserDefaultsJournalMarkConfirmationStore()
        self.journalMarkConfirmationStore = journalMarkConfirmationStore
        self.heldSocialJoinStore = FileHeldSocialJoinStore()
        self.notices = NoticeController(
            notifier: notifier,
            initialAuthorizationStatus: .notDetermined,
            deviceHistoryStore: FileNoticeDeviceHistoryStore()
        )
        let lastDeliveryStore = UserDefaultsLastJournalDeliveryStore()
        let setupModel = SetupModel(
            enabled: nativeSetupEnabled,
            continuationStore: SetupContinuationStore(),
            mailboxStore: SetupMailboxStore(),
            freshFlow: FreshJournalFlow(dependencies: .live()),
            requestSystemAudio: { [homeBaseURLTarget] in
                guard let state = homeBaseURLTarget.state,
                      state.config.selectedSources.contains(.systemAudio) else { return }
                _ = state.capture.refreshSystemAudioAuthorization(notifyChange: false)
                if state.systemAudioAuthorizationCause == .notDetermined {
                    _ = await state.capture.requestSystemAudioAuthorization()
                }
            },
            requestScreen: { [homeBaseURLTarget] in
                guard let state = homeBaseURLTarget.state else {
                    PermissionChecker().promptScreenRecording()
                    return
                }
                state.beginGuidedScreenRecordingPermission(
                    openSettingsImmediately: false,
                    onReopenScreen: { [weak state] in
                        guard let state else { return }
                        state.setupModel.prepareScreenRestart {
                            state.appQuitCoordinator.requestSettingsRestart()
                        }
                    }
                )
            },
            bringSolstoneToFront: orderSolstoneSettingsWindowFront,
            appState: nil
        )
        self.setupModel = setupModel
        self.bringSolstoneToFront = orderSolstoneSettingsWindowFront
        self.dashboardLock = DashboardDeviceLock()

        self.pauseManager = pauseManager
        self.storageManager = storageManager
        self.audioDeviceMonitor = audioDeviceMonitor
        self.isSnapshot = false
        self.automaticObservationPipelineEnabled = automaticObservationPipelineEnabled
        let probe = AccessibilityProbe()
        self.accessibilityProbe = probe
        // Before capture is built below, so the first frame already leaves these apps out.
        var config = config
        config.addPasswordManagerExclusionsIfNeeded()
        self.config = config
        self.sameMachinePairStart = { _, deviceLabel in
            await OwnJournalAccess.startPairing(deviceLabel: deviceLabel)
        }
        self.triggerTunnelConnectedSync = triggerTunnelConnectedSync
        self.journalURLOpener = journalURLOpener
        self.loginService = loginService
        self.loginItemRegistrationReconciler = LoginItemRegistrationReconciler(
            loginService: loginService,
            receiptStore: UserDefaultsLoginItemRegistrationReceiptStore(),
            stateStore: UserDefaultsLoginItemRegistrationReconciliationStateStore(),
            placementDecision: AppPlacementGate.evaluate(),
            runningBundleURL: Bundle.main.bundleURL,
            versionReader: SolstoneBundleVersionReader.read(fromBundleAt:)
        )
        self.lastContactStore = lastContactStore
        self.recorder = recorder
        self.logAdapter = logAdapter
        self.recoveryCoordinator = recoveryCoordinator
        let splClientInfo = SPLRuntime.clientInfo
        let splKeychainStore = SPLPairingKeychain.store()
        let webOriginStore = JournalWebOriginStore.shared
        let webDataStoreController = JournalWebDataStoreController(origins: webOriginStore)
        let splCredentialStore = PairingCredentialStore(
            store: splKeychainStore,
            webOriginStore: webOriginStore,
            onOriginPendingDrain: {
                Task { @MainActor in
                    webDataStoreController.scheduleDrainPending()
                }
            }
        )
        let tunnelLifecycleOwner = TunnelLifecycleOwner(
            credentialStore: splCredentialStore,
            clientInfo: splClientInfo,
            // Write the refusal down where the owner can read it back. The
            // observer runs on the tunnel's own teardown path, so it hands off
            // to the main actor and returns rather than doing work there.
            onPeerStreamReset: { [recorder] reason in
                Task { @MainActor in
                    recorder.enqueue(diagnosticEvidenceCode(forPeerStreamReset: reason))
                }
            },
            recorder: recorder
        )
        self.tunnelLifecycleOwner = tunnelLifecycleOwner
        self.credentialStore = splCredentialStore
        self.journalWebDataStore = webDataStoreController
        self.pairingCoordinator = PairingCoordinator(
            clientInfo: splClientInfo,
            credentialStore: splCredentialStore,
            reactivate: { [fingerprintTarget] in
                await fingerprintTarget.state?.reevaluateTunnelPairing()
            },
            ownerState: { [owner = tunnelLifecycleOwner] in
                owner.state
            },
            clearLastSuccessfulJournalContact: { [fingerprintTarget, lastContactStore] in
                if let state = fingerprintTarget.state {
                    state.clearLastSuccessfulJournalContact()
                } else {
                    lastContactStore.clear()
                }
            },
            clearJournalMarkConfirmation: { [fingerprintTarget, journalMarkConfirmationStore] in
                if let state = fingerprintTarget.state {
                    state.clearJournalMarkConfirmation()
                } else {
                    journalMarkConfirmationStore.clear()
                }
            },
            restartSourcesFirstSetup: { [fingerprintTarget] in
                await fingerprintTarget.state?.restartSourcesFirstSetup()
            },
            retireOwnCredential: { [owner = tunnelLifecycleOwner] pairing, operationID in
                await owner.retireInvalidatedPairing(pairing, operationID: operationID)
            },
            endSelfRetirement: { [owner = tunnelLifecycleOwner] in
                owner.endSelfRetirement()
            },
            fenceOrdinaryTraffic: { [owner = tunnelLifecycleOwner] pairing in
                await owner.fenceOrdinaryTraffic(for: pairing) {
                    if let state = fingerprintTarget.state {
                        await state.uploadCoordinator?.revokeOrdinaryTraffic()
                    }
                }
            },
            localPort: { [owner = tunnelLifecycleOwner] in
                owner.localPort
            },
            switchAsksMark: { [fingerprintTarget] in
                fingerprintTarget.state?.switchAsksMark ?? true
            }
        )
        let homeBaseURLResolver = Self.makeHomeBaseURLResolver(target: homeBaseURLTarget)
        self.homeBaseURLResolver = homeBaseURLResolver
        let ingestBaseURLResolver = Self.makeIngestBaseURLResolver(target: homeBaseURLTarget)
        self.ingestBaseURLResolver = ingestBaseURLResolver

        // Apply debug segments setting if enabled
        if config.debugSegments {
            SegmentWriter.segmentDuration = 60
            Logger.general.info("Debug segments enabled: using 60s duration")
        }

        // Create thread-safe holders for settings that are read at segment creation time
        let silenceMusicHolder = DebugSettingHolder(value: config.silenceMusic)
        let captureManager = CaptureManager(
            storageManager: storageManager,
            silenceMusic: { silenceMusicHolder.value },
            excludedAppNames: config.excludedAppNames,
            excludePrivateBrowsing: config.excludePrivateBrowsing,
            excludedTitlePatterns: config.excludedTitlePatterns,
            excludePrivateBrowsingAccessibility: config.excludePrivateBrowsingAccessibility,
            microphoneGain: config.microphoneGain,
            verbose: false,
            recoveryCoordinator: recoveryCoordinator,
            pauseForProtectedVideo: config.pauseForProtectedVideo,
            protectedVideoTitlePatterns: config.protectedVideoTitlePatterns,
            protectedVideoTimerEnabled: true,
            systemAudioPermissionProvider: systemAudioPermissionProvider
        )
        captureManager.configuredSources = { [weak captureTarget] in
            captureTarget?.state?.config.selectedSources ?? []
        }
        captureManager.microphoneChoiceProvider = { [weak captureTarget] uid in
            captureTarget?.state?.config.microphonePriority.first(where: { $0.uid == uid })?.choice
        }
        captureManager.accessibilityProbe = probe
        captureManager.isSnapshot = false
        captureManager.onSiteSafariCaution = { [weak captureTarget] caution in
            if captureTarget?.state?.currentSiteSafariCaution != caution { captureTarget?.state?.currentSiteSafariCaution = caution }
        }
        captureManager.onSiteChromiumCaution = { [weak captureTarget] browser, caution in
            guard let state = captureTarget?.state else { return }
            switch browser {
            case .chrome: if state.currentSiteChromeCaution != caution { state.currentSiteChromeCaution = caution }
            case .edge: if state.currentSiteEdgeCaution != caution { state.currentSiteEdgeCaution = caution }
            case .brave: if state.currentSiteBraveCaution != caution { state.currentSiteBraveCaution = caution }
            case .firefox: if state.currentSiteFirefoxCaution != caution { state.currentSiteFirefoxCaution = caution }
            case .safari: break
            }
        }
        captureManager.onSafariKeptOut = { [weak captureTarget] keptOut in
            captureTarget?.state?.currentKeptOutBrowsers = keptOut
        }
        captureManager.onSiteScreenHeld = { [weak captureTarget] held in
            captureTarget?.state?.currentSiteScreenHeld = held
        }
        captureManager.onSiteRuleSuspended = { [weak captureTarget] suspended in
            captureTarget?.state?.currentSiteRuleSuspended = suspended
        }
        if !config.excludedSites.isEmpty {
            captureManager.updateSiteRule(config.excludedSites)
        }
        self.silenceMusicHolder = silenceMusicHolder
        let capture = CaptureCoordinator(
            captureManager: captureManager,
            pauseManager: pauseManager,
            audioDeviceMonitor: audioDeviceMonitor,
            isTerminating: { [captureTarget] in
                captureTarget.state?.isTerminating ?? true
            },
            configProvider: { [captureTarget, config] in
                let currentConfig = captureTarget.state?.config ?? config
                return (
                    sources: currentConfig.selectedSources,
                    disabled: currentConfig.disabledMicrophoneUIDs,
                    enabled: currentConfig.enabledMicrophoneUIDs
                )
            },
            bannerSink: { _ in },
            setAsideSink: { [captureTarget] stage in
                captureTarget.state?.recordSegmentSetAside(stage)
            },
            recorder: recorder,
            screenPermissionProvider: screenPermissionProvider,
            systemAudioPermissionProvider: systemAudioPermissionProvider,
            logAdapter: logAdapter
        )
        capture.onOwnerCaptureErrorChanged = { [captureTarget] ownerError in
            captureTarget.state?.errorMessage = ownerError?.message
            captureTarget.state?.errorSources = ownerError?.sources ?? []
        }
        capture.onInitialPermissionCheckComplete = { [weak captureTarget] in
            Task { @MainActor in
                await captureTarget?.state?.promptSystemAudioOnUpgradeIfNeeded()
            }
        }
        capture.onSystemAudioAuthorizationChanged = { [weak captureTarget] _, isGranted in
            guard let state = captureTarget?.state,
                  state.initialPermissionCheckComplete,
                  !state.isSnapshot,
                  !state.capture.isExplicitlyStopped
            else { return }
            if !isGranted && !state.isRecording && !state.pauseManager.isPaused {
                return
            }
            Task { @MainActor in
                guard !state.capture.isExplicitlyStopped else { return }
                if !isGranted && !state.isRecording && !state.pauseManager.isPaused {
                    return
                }
                await state.applySelectedSourcesToRunningSession()
            }
        }
        self.capture = capture

        uploadCoordinator = UploadCoordinator(
            storageManager: storageManager,
            config: config,
            client: UploadClient(transferActivity: transferActivity),
            resolver: ingestBaseURLResolver,
            pairedIngestIdentity: nil,
            automaticSyncEnabled: automaticObservationPipelineEnabled,
            lastContactStore: lastContactStore,
            lastDeliveryStore: lastDeliveryStore,
            journalIdentityProvider: { [fingerprintTarget] in
                fingerprintTarget.state?.currentJournalIdentity() ?? .absent
            },
            ordinaryAdmission: { [splCredentialStore] in
                splCredentialStore.admission(for: splCredentialStore.currentPairing()) == .ready
            },
            pairingCredentialStore: splCredentialStore,
            recorder: recorder,
            logAdapter: logAdapter
        )
        appQuitCoordinator = makeAppQuitCoordinator(
            terminate: {
                terminateFromMainRunLoop()
            },
            launchReplacement: { [weak self] in
                guard let self else { return }
                self.launchReplacementForSettingsRestart()
            },
            recorder: recorder,
            logAdapter: logAdapter
        )
        captureTarget.state = self
        setupModel.attach(self)
        if !isSnapshot {
            setupModel.activate()
        }
        shortcutController.apply(chord: config.pauseShortcut)

        if automaticObservationPipelineEnabled {
            Task { [weak self] in await self?.connectSegmentCompletion() }
        }

        let connectedOptInOnlyUIDs = Set(audioDeviceMonitor.availableDevices
            .filter { $0.isOptInOnlyMicrophone }
            .map { $0.uid })
        self.config.reseedOptInOnlyMicrophonesIfNeeded(connectedOptInOnlyUIDs: connectedOptInOnlyUIDs)
        self.config.reseedCaptureSourcesOnIfNeeded()

        // Sync microphone priority list with available devices, now and as they connect
        capture.onMicrophonesChanged = { [weak self] in self?.syncMicrophonePriorityList() }
        configureScreenPreviewInvalidation()
        configureDesktopActivity()
        if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let totals = openSourceTotals(appSupport: appSupport)
            Task { await RemixQueue.shared.setSourceTotals(totals) }
        }
        if automaticObservationPipelineEnabled {
            let config = URLSessionConfiguration.ephemeral
            config.urlCache = nil
            config.timeoutIntervalForRequest = 12
            let client = UploadClient(sessionConfiguration: config)
            let shared = SharedSources(transport: client)
            shared.currentRoute = { [weak self] in self?.sharedSourceRoute }
            sharedSources = shared
            discoveryCatalog = JournalDiscoveryCatalogStore(transport: client)
            let tiles = TilePins(
                transport: client,
                statusRead: { [weak shared] route in
                    guard let shared else { throw CancellationError() }
                    return try await shared.readStatus(for: route)
                },
                directory: TilePins.defaultDirectory()
            )
            if GlowRelease.enabled {
                let controller = GlowController()
                let shortcut = PauseShortcutController(
                    registrar: registrar, pausePort: pauseManager,
                    onPersistChord: { [weak controller] chord in
                        guard controller?.change(.shortcut, { $0.shortcut = chord }) == true else {
                            throw CocoaError(.fileWriteUnknown)
                        }
                    }
                )
                shortcut.action = { [weak self] in if let self { GlowWindow.show(self) } }
                controller.shortcut = shortcut
                controller.currentRoute = { [weak self] in self?.sharedSourceRoute }
                controller.refresh = { [weak shared] route in _ = try await shared?.readStatus(for: route) }
                controller.transferActivity = transferActivity
                controller.syncPaused(self.config.syncPaused)
                glow = controller
            }
            shared.onStatus = { [weak tiles, weak self] route, status in
                self?.glow?.ingest(status, route: route)
                tiles?.ingest(status, route: route)
                guard let tiles, tiles.route == route else { return }
                Self.applyTilesStatus(
                    tiles.availability,
                    lockRevision: tiles.dashboardLockRevision,
                    to: WebTileOpener.shared.flow
                )
            }
            tiles.tileAccessLost = { WebTileOpener.shared.flow.tilesOff() }
            tiles.tileStatusUnavailable = { WebTileOpener.shared.flow.statusUnavailable() }
            tilePins = tiles
            WebTileOpener.shared.appState = self
            dashboardLock.closeTiles = { WebTileOpener.shared.flow.lockFired() }
            dashboardLock.journalClosed = { WebTileOpener.shared.journalWindowClosed() }
            folderSourceClient = UploadClient(transferActivity: transferActivity) { url in try await shared.folderCapabilities(serverURL: url) }
        }
        self.discoveryDefaults = .standard
        self.obsidianLocalDiscoveryDismissed = UserDefaults.standard.bool(forKey: Self.obsidianLocalDiscoveryDismissedKey)
        startSessionWorker()
        configureObsidianSource()
        configureScreenshotSource()
        configurePhotosSource()
        configureFolderSource()
        configureImportSource()
        configureTerminalSource()
        observeSharedSourceInputs()
        startSyncPresentationObservation()
        wireNoticeController()
        observeDashboardLockPairing()
        syncMicrophonePriorityList()

        if automaticObservationPipelineEnabled {
            // Recover any incomplete segments from previous sessions.
            recoveryCoordinator.scheduleDetached()
            configureJournalServicesIfNeeded()
        }

        // Listen for external defaults changes (e.g. `defaults write` from terminal)
        visitedSettingsTabs = Set(UserDefaults.standard.stringArray(forKey: visitedSettingsTabsDefaultsKey) ?? [])
        loadDockModeFromDefaults()
        loginLaunchSuppressionExpires = Date().addingTimeInterval(Self.loginLaunchSuppressionInterval)
        Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: UserDefaults.didChangeNotification) {
                self?.handleExternalDefaultsChange()
                self?.handleDockModeDefaultsChange()
            }
        }

        // Complete manager bridge wiring. Normal startup composition registers AppState.shared.
        homeBaseURLTarget.state = self
        fingerprintTarget.state = self
        tunnelLifecycleOwner.journalVersion.onVersionChanged = { [weak self] _ in
            self?.importSource?.nudge()
        }
        uploadCoordinator.updatePairedIngestIdentity(currentPairedIngestIdentity())
        uploadCoordinator.refreshLastSuccessfulJournalContact()
        uploadCoordinator.refreshLastJournalDelivery()
        configureAccessibilityPollingObservers()
        reconcilePrivateWindowAccessibility()
    }

    deinit {
        MainActor.assumeIsolated {
            shortcutController.unregister()
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
            safariExtensionHealth.stop()
#endif
            privateWindowAccessibilityMonitor.stop()
            notices.stop()
            syncPresentationTimerTask?.cancel()
            if let activationObserver {
                NotificationCenter.default.removeObserver(activationObserver)
            }
        }
    }

    // MARK: - Snapshot Construction

    /// Creates an AppState suitable for snapshot previews and testing.
    /// All managers are initialized but no hardware, network, or keychain activity is triggered.
    /// `AppState.shared` is NOT set.
    static func forSnapshot(
        uploadCoordinator: UploadCoordinator? = nil,
        config: AppConfig = AppConfig(),
        notificationStatus: UNAuthorizationStatus = .authorized,
        notifier: (any UserNotifying)? = nil,
        initialTunnelPairing: StoredPairing? = nil,
        setupModel: SetupModel? = nil,
        tunnelLifecycleOwner: TunnelLifecycleOwner? = nil,
        supportingIdentityResolver: SupportingIdentityResolver? = nil,
        sameMachinePairStart: @escaping @MainActor @Sendable (
            _ baseURL: String,
            _ deviceLabel: String
        ) async -> Result<SameMachinePairStartResponse, SameMachinePairStartFailure> = { _, deviceLabel in
            await OwnJournalAccess.startPairing(deviceLabel: deviceLabel)
        },
        triggerTunnelConnectedSync: @escaping @MainActor @Sendable (AppState) -> Void = {
            $0.uploadCoordinator.triggerSync()
        },
        journalURLOpener: @escaping @MainActor @Sendable (URL) -> Bool = { NSWorkspace.shared.open($0) },
        lastContactStore: (any LastSuccessfulJournalContactStoring)? = nil,
        lastDeliveryStore: (any LastJournalDeliveryStoring)? = nil,
        journalMarkConfirmationStore: (any JournalMarkConfirmationStoring)? = nil,
        heldSocialJoinStore: (any HeldSocialJoinStoring)? = nil,
        noticeDeviceHistoryStore: (any NoticeDeviceHistoryStoring)? = nil,
        pairingStoring: (any PairingStoring)? = nil,
        pairingOperation: PairingCoordinator.PairOperation? = nil,
        pairingLoad: PairingCoordinator.LoadPairing? = nil,
        pairingSave: PairingCoordinator.SavePairing? = nil,
        recorder: DiagnosticEvidenceRecorder = .dormant,
        screenPermissionProvider: ScreenRecordingPermissionProvider = .snapshot,
        systemAudioPermissionProvider: SystemAudioPermissionProvider = .constant(cause: .unknown),
        permissionPollScheduler: PermissionPollScheduler = .live(),
        logAdapter: DiagnosticEvidenceLoggingAdapter = .live,
        captureStartOperation: CaptureCoordinator.StartOperation? = nil,
        shortcutState: PauseShortcutController.State = .off,
        screenFailure: ScreenFailureKind? = nil,
        emptyMicrophoneState: MicrophoneEmptyState? = nil,
        snapshotSafariCaution: Bool = false,
        snapshotAccessibilityCaution: Bool = false,
        journalWebDataStore: JournalWebDataStoreController? = nil,
        dashboardLock: DashboardDeviceLock = DashboardDeviceLock()
    ) -> AppState {
        snapshotAudioMonitorMode = true
        defer { snapshotAudioMonitorMode = false }
        let state = AppState(
            snapshotConfig: config,
            notificationStatus: notificationStatus,
            isSnapshot: true,
            notifier: notifier ?? NoopUserNotifier(),
            initialTunnelPairing: initialTunnelPairing,
            setupModel: setupModel,
            tunnelLifecycleOwner: tunnelLifecycleOwner,
            supportingIdentityResolver: supportingIdentityResolver,
            sameMachinePairStart: sameMachinePairStart,
            pairingStoring: pairingStoring,
            triggerTunnelConnectedSync: triggerTunnelConnectedSync,
            journalURLOpener: journalURLOpener,
            lastContactStore: lastContactStore,
            lastDeliveryStore: lastDeliveryStore,
            journalMarkConfirmationStore: journalMarkConfirmationStore,
            heldSocialJoinStore: heldSocialJoinStore,
            noticeDeviceHistoryStore: noticeDeviceHistoryStore,
            pairingOperation: pairingOperation,
            pairingLoad: pairingLoad,
            pairingSave: pairingSave,
            recorder: recorder,
            screenPermissionProvider: screenPermissionProvider,
            systemAudioPermissionProvider: systemAudioPermissionProvider,
            permissionPollScheduler: permissionPollScheduler,
            logAdapter: logAdapter,
            captureStartOperation: captureStartOperation,
            journalWebDataStore: journalWebDataStore,
            dashboardLock: dashboardLock
        )
        if let uploadCoordinator { state.uploadCoordinator = uploadCoordinator }
        state.shortcutController.seedSnapshotState(shortcutState)
        if let screenFailure {
            state.capture.setSnapshotScreenFailure(screenFailure)
        }
        if let emptyMicrophoneState {
            switch emptyMicrophoneState {
            case .access(let cause):
                state.microphoneAuthorizationCause = cause
            case .connect:
                state.microphoneAuthorizationCause = .authorized
            case .couldNotCheck:
                state.microphoneAuthorizationCause = .unknown
            }
        }
        state.snapshotSiteSafariCaution = snapshotSafariCaution
        state.snapshotAccessibilityCaution = snapshotAccessibilityCaution
        if !config.excludedSites.isEmpty {
            state.capture.captureManager.updateSiteRule(config.excludedSites)
        }
        return state
    }

    /// Creates an AppState for login item tests.
    internal static func forLoginItemTest(
        config: AppConfig = AppConfig(),
        loginService: any LoginItemService,
        placementDecision: AppPlacementDecision = AppPlacementGate.evaluate(),
        receiptStore: any LoginItemRegistrationReceiptStoring = UserDefaultsLoginItemRegistrationReceiptStore(),
        stateStore: any LoginItemRegistrationReconciliationStateStoring = UserDefaultsLoginItemRegistrationReconciliationStateStore(),
        runningBundleURL: URL = Bundle.main.bundleURL,
        versionReader: @escaping (URL) throws -> SolstoneBundleVersion = SolstoneBundleVersionReader.read(fromBundleAt:),
        sameMachinePairStart: @escaping @MainActor @Sendable (
            _ baseURL: String,
            _ deviceLabel: String
        ) async -> Result<SameMachinePairStartResponse, SameMachinePairStartFailure> = { _, deviceLabel in
            await OwnJournalAccess.startPairing(deviceLabel: deviceLabel)
        },
        pairingStoring: (any PairingStoring)? = nil,
        pairingOperation: PairingCoordinator.PairOperation? = nil,
        pairingRetire: @escaping PairingCoordinator.RetireOwnCredential = { _, _ in true },
        pairingLoad: PairingCoordinator.LoadPairing? = nil,
        pairingSave: PairingCoordinator.SavePairing? = nil,
        recorder: DiagnosticEvidenceRecorder = .dormant,
        screenPermissionProvider: ScreenRecordingPermissionProvider = .snapshot,
        systemAudioPermissionProvider: SystemAudioPermissionProvider = .constant(cause: .unknown),
        systemAudioCaptureManager: SystemAudioCaptureManager? = nil,
        captureStartOperation: CaptureCoordinator.StartOperation? = nil,
        setupModel: SetupModel? = nil,
        journalMarkConfirmationStore: (any JournalMarkConfirmationStoring)? = nil
    ) -> AppState {
        snapshotAudioMonitorMode = true
        defer { snapshotAudioMonitorMode = false }
        return AppState(
            snapshotConfig: config,
            notificationStatus: .authorized,
            isSnapshot: false,
            notifier: NoopUserNotifier(),
            setupModel: setupModel,
            loginService: loginService,
            placementDecision: placementDecision,
            receiptStore: receiptStore,
            stateStore: stateStore,
            runningBundleURL: runningBundleURL,
            versionReader: versionReader,
            sameMachinePairStart: sameMachinePairStart,
            pairingStoring: pairingStoring,
            journalMarkConfirmationStore: journalMarkConfirmationStore,
            pairingOperation: pairingOperation,
            pairingRetire: pairingRetire,
            pairingLoad: pairingLoad,
            pairingSave: pairingSave,
            recorder: recorder,
            screenPermissionProvider: screenPermissionProvider,
            systemAudioPermissionProvider: systemAudioPermissionProvider,
            systemAudioCaptureManager: systemAudioCaptureManager,
            captureStartOperation: captureStartOperation
        )
    }

    /// Private designated init that creates all managers without activating hardware or side effects.
    private init(
        snapshotConfig config: AppConfig,
        notificationStatus: UNAuthorizationStatus,
        isSnapshot: Bool,
        notifier: any UserNotifying,
        initialTunnelPairing: StoredPairing? = nil,
        setupModel providedSetupModel: SetupModel? = nil,
        tunnelLifecycleOwner providedTunnelLifecycleOwner: TunnelLifecycleOwner? = nil,
        supportingIdentityResolver: SupportingIdentityResolver? = nil,
        loginService: any LoginItemService = LiveLoginItemService(),
        placementDecision: AppPlacementDecision = AppPlacementGate.evaluate(),
        receiptStore: any LoginItemRegistrationReceiptStoring = UserDefaultsLoginItemRegistrationReceiptStore(),
        stateStore: any LoginItemRegistrationReconciliationStateStoring = UserDefaultsLoginItemRegistrationReconciliationStateStore(),
        runningBundleURL: URL = Bundle.main.bundleURL,
        versionReader: @escaping (URL) throws -> SolstoneBundleVersion = SolstoneBundleVersionReader.read(fromBundleAt:),
        sameMachinePairStart: @escaping @MainActor @Sendable (
            _ baseURL: String,
            _ deviceLabel: String
        ) async -> Result<SameMachinePairStartResponse, SameMachinePairStartFailure> = { _, deviceLabel in
            await OwnJournalAccess.startPairing(deviceLabel: deviceLabel)
        },
        pairingStoring: (any PairingStoring)? = nil,
        triggerTunnelConnectedSync: @escaping @MainActor @Sendable (AppState) -> Void = {
            $0.uploadCoordinator.triggerSync()
        },
        journalURLOpener: @escaping @MainActor @Sendable (URL) -> Bool = { NSWorkspace.shared.open($0) },
        lastContactStore providedLastContactStore: (any LastSuccessfulJournalContactStoring)? = nil,
        lastDeliveryStore providedLastDeliveryStore: (any LastJournalDeliveryStoring)? = nil,
        journalMarkConfirmationStore providedJournalMarkConfirmationStore: (any JournalMarkConfirmationStoring)? = nil,
        heldSocialJoinStore providedHeldSocialJoinStore: (any HeldSocialJoinStoring)? = nil,
        noticeDeviceHistoryStore providedNoticeDeviceHistoryStore: (any NoticeDeviceHistoryStoring)? = nil,
        pairingOperation: PairingCoordinator.PairOperation? = nil,
        pairingRetire: @escaping PairingCoordinator.RetireOwnCredential = { _, _ in true },
        pairingLoad: PairingCoordinator.LoadPairing? = nil,
        pairingSave: PairingCoordinator.SavePairing? = nil,
        recorder: DiagnosticEvidenceRecorder = .dormant,
        screenPermissionProvider: ScreenRecordingPermissionProvider = .live,
        systemAudioPermissionProvider: SystemAudioPermissionProvider = .constant(cause: .unknown),
        systemAudioCaptureManager: SystemAudioCaptureManager? = nil,
        permissionPollScheduler: PermissionPollScheduler = .live(),
        logAdapter: DiagnosticEvidenceLoggingAdapter = .live,
        captureStartOperation: CaptureCoordinator.StartOperation? = nil,
        journalWebDataStore providedJournalWebDataStore: JournalWebDataStoreController? = nil,
        dashboardLock providedDashboardLock: DashboardDeviceLock = DashboardDeviceLock()
    ) {
        self.dashboardLock = providedDashboardLock
        let pauseManager = PauseManager()
        let captureTarget = AppStateBridgeTarget()
        let shortcutController = PauseShortcutController(
            registrar: DormantPauseShortcutRegistrar(),
            pausePort: pauseManager,
            onPersistChord: { [weak captureTarget] chord in
                guard let state = captureTarget?.state else { return }
                var newConfig = state.config
                newConfig.pauseShortcut = chord
                state.updateConfig(newConfig)
            }
        )
        self.shortcutController = shortcutController
        let storageManager = StorageManager()
        let audioDeviceMonitor = AppState.makeAudioDeviceMonitor()
        let fingerprintTarget = AppStateBridgeTarget()
        let snapshotResolver = HomeBaseURLResolver { [config] in
            guard let serverURL = config.serverURL else {
                return .held
            }
            return .url(serverURL)
        }
        self.homeBaseURLResolver = snapshotResolver
        let snapshotIngestResolver = HomeBaseURLResolver { .held }
        self.ingestBaseURLResolver = snapshotIngestResolver

        self.pauseManager = pauseManager
        self.storageManager = storageManager
        self.audioDeviceMonitor = audioDeviceMonitor
        self.isSnapshot = isSnapshot
        let probe = AccessibilityProbe(
            readWorks: { false },
            prompt: {}
        )
        self.accessibilityProbe = probe
        // Only the live-probe launch suppresses the automatic pipeline, and it
        // always comes through the designated initializer. This initializer
        // starts no capture, recovery, or startup sync of its own; normal
        // startup composition owns activation after it creates the state.
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
        self.safariExtensionHealth = SafariExtensionHealth(control: nil, loadExpected: { false }, saveExpected: { _ in })
#endif
        self.automaticObservationPipelineEnabled = true
        self.config = config
        self.sameMachinePairStart = sameMachinePairStart
        self.triggerTunnelConnectedSync = triggerTunnelConnectedSync
        self.journalURLOpener = journalURLOpener
        self.loginService = loginService
        self.loginItemRegistrationReconciler = LoginItemRegistrationReconciler(
            loginService: loginService,
            receiptStore: receiptStore,
            stateStore: stateStore,
            placementDecision: placementDecision,
            runningBundleURL: runningBundleURL,
            versionReader: versionReader
        )
        let lastContactStore = providedLastContactStore ?? InMemoryLastSuccessfulJournalContactStore()
        self.lastContactStore = lastContactStore
        let journalMarkConfirmationStore = providedJournalMarkConfirmationStore
            ?? InMemoryJournalMarkConfirmationStore(settled: false)
        self.journalMarkConfirmationStore = journalMarkConfirmationStore
        self.heldSocialJoinStore = providedHeldSocialJoinStore ?? InMemoryHeldSocialJoinStore()
        self.notices = NoticeController(
            notifier: notifier,
            initialAuthorizationStatus: notificationStatus,
            deviceHistoryStore: providedNoticeDeviceHistoryStore ?? InMemoryNoticeDeviceHistoryStore(),
            preferences: InMemoryNoticePreferenceStore(),
            presenter: NoticePresenter(
                add: { _, _, _ in true },
                removePending: { _ in },
                removeDelivered: { _ in },
                ownIdentifiers: { [] }
            )
        )
        self.recorder = recorder
        self.logAdapter = logAdapter
        let lastDeliveryStore = providedLastDeliveryStore ?? InMemoryLastJournalDeliveryStore()
        self.recoveryCoordinator = .shared
        let silenceMusicHolder = DebugSettingHolder(value: true)
        self.silenceMusicHolder = silenceMusicHolder
        let snapshotSetupDir = URL(fileURLWithPath: "/var/tmp").appendingPathComponent("snapshot-setup-\(UUID().uuidString)")
        let setupModel = providedSetupModel ?? SetupModel(
            continuationStore: SetupContinuationStore(directory: snapshotSetupDir),
            mailboxStore: SetupMailboxStore(directory: snapshotSetupDir),
            freshFlow: FreshJournalFlow(dependencies: .inert()),
            appState: nil
        )
        self.setupModel = setupModel
        if let supportingIdentityResolver { self.supportingIdentityResolver = supportingIdentityResolver }
        let captureManager = CaptureManager(
            storageManager: storageManager,
            systemAudioPermissionProvider: systemAudioPermissionProvider,
            recoveryScheduler: CaptureLifecycleManager.liveRecoveryScheduler,
            isScreenLocked: { false },
            systemAudioCaptureManager: systemAudioCaptureManager
        )
        captureManager.configuredSources = { [weak captureTarget] in
            captureTarget?.state?.config.selectedSources ?? []
        }
        captureManager.accessibilityProbe = probe
        captureManager.isSnapshot = isSnapshot
        captureManager.onSiteSafariCaution = { [weak captureTarget] caution in
            if captureTarget?.state?.currentSiteSafariCaution != caution { captureTarget?.state?.currentSiteSafariCaution = caution }
        }
        captureManager.microphoneChoiceProvider = { [weak captureTarget] uid in
            captureTarget?.state?.config.microphonePriority.first(where: { $0.uid == uid })?.choice
        }
        let capture = CaptureCoordinator(
            captureManager: captureManager,
            pauseManager: pauseManager,
            audioDeviceMonitor: audioDeviceMonitor,
            isTerminating: { [captureTarget] in
                captureTarget.state?.isTerminating ?? true
            },
            configProvider: { [captureTarget, config] in
                let currentConfig = captureTarget.state?.config ?? config
                return (
                    sources: currentConfig.selectedSources,
                    disabled: currentConfig.disabledMicrophoneUIDs,
                    enabled: currentConfig.enabledMicrophoneUIDs
                )
            },
            bannerSink: { _ in },
            setAsideSink: { [captureTarget] stage in
                captureTarget.state?.recordSegmentSetAside(stage)
            },
            startOperation: captureStartOperation,
            recorder: recorder,
            screenPermissionProvider: screenPermissionProvider,
            systemAudioPermissionProvider: systemAudioPermissionProvider,
            permissionPollScheduler: permissionPollScheduler,
            logAdapter: logAdapter,
            permissionDefaults: UserDefaults(suiteName: "app.solstone.snapshot.\(UUID().uuidString)") ?? .standard
        )
        capture.systemAudioAuthorizationCause = systemAudioPermissionProvider.readAuthorization()
        capture.onOwnerCaptureErrorChanged = { [captureTarget] ownerError in
            captureTarget.state?.errorMessage = ownerError?.message
            captureTarget.state?.errorSources = ownerError?.sources ?? []
        }
        capture.onSystemAudioAuthorizationChanged = { [weak captureTarget] _, isGranted in
            guard let state = captureTarget?.state,
                  state.initialPermissionCheckComplete,
                  !state.isSnapshot,
                  !state.capture.isExplicitlyStopped
            else { return }
            if !isGranted && !state.isRecording && !state.pauseManager.isPaused {
                return
            }
            Task { @MainActor in
                guard !state.capture.isExplicitlyStopped else { return }
                if !isGranted && !state.isRecording && !state.pauseManager.isPaused {
                    return
                }
                await state.applySelectedSourcesToRunningSession()
            }
        }
        self.capture = capture
        let tunnelPairingLoad: @Sendable () throws -> StoredPairing?
        if let pairingLoad {
            tunnelPairingLoad = pairingLoad
        } else if let initialTunnelPairing {
            tunnelPairingLoad = { initialTunnelPairing }
        } else {
            tunnelPairingLoad = { nil }
        }
        // Snapshots never open a keychain. The owner and the coordinator share one
        // memory-backed store seeded from the pairing this composition holds.
        let snapshotPairingStore: any PairingStoring = pairingStoring
            ?? InMemoryPairingStore(pairing: initialTunnelPairing)
        let sharedCredentialStore: PairingCredentialStore?
        if let providedJournalWebDataStore {
            sharedCredentialStore = providedTunnelLifecycleOwner?.credentialStore ?? PairingCredentialStore(
                store: snapshotPairingStore,
                webOriginStore: providedJournalWebDataStore.origins,
                onOriginPendingDrain: {
                    Task { @MainActor in
                        providedJournalWebDataStore.scheduleDrainPending()
                    }
                }
            )
        } else {
            sharedCredentialStore = nil
        }
        let tunnelLifecycleOwner = providedTunnelLifecycleOwner ?? TunnelLifecycleOwner.dormantForSnapshot(
            keychainStore: snapshotPairingStore,
            credentialStore: sharedCredentialStore,
            loadPairing: tunnelPairingLoad
        )
        self.tunnelLifecycleOwner = tunnelLifecycleOwner
        self.credentialStore = sharedCredentialStore
        self.journalWebDataStore = providedJournalWebDataStore
        self.pairingCoordinator = PairingCoordinator(
            pair: pairingOperation,
            keychainStore: snapshotPairingStore,
            credentialStore: sharedCredentialStore,
            loadPairing: pairingLoad ?? { nil },
            savePairing: pairingSave ?? { _ in },
            reactivate: { [fingerprintTarget] in
                await fingerprintTarget.state?.reevaluateTunnelPairing()
            },
            ownerState: { [owner = tunnelLifecycleOwner] in
                owner.state
            },
            clearLastSuccessfulJournalContact: { [lastContactStore] in
                lastContactStore.clear()
            },
            clearJournalMarkConfirmation: { [fingerprintTarget, journalMarkConfirmationStore] in
                if let state = fingerprintTarget.state {
                    state.clearJournalMarkConfirmation()
                } else {
                    journalMarkConfirmationStore.clear()
                }
            },
            restartSourcesFirstSetup: { [fingerprintTarget] in
                await fingerprintTarget.state?.restartSourcesFirstSetup()
            },
            retireOwnCredential: pairingRetire,
            endSelfRetirement: { [owner = tunnelLifecycleOwner] in
                owner.endSelfRetirement()
            },
            fenceOrdinaryTraffic: { _ in },
            switchAsksMark: { [fingerprintTarget] in
                fingerprintTarget.state?.switchAsksMark ?? true
            }
        )

        uploadCoordinator = UploadCoordinator(
            forSnapshot: storageManager,
            config: config,
            resolver: snapshotIngestResolver,
            lastContactStore: lastContactStore,
            lastDeliveryStore: lastDeliveryStore,
            journalIdentityProvider: { [fingerprintTarget] in
                fingerprintTarget.state?.currentJournalIdentity() ?? .absent
            },
            recorder: recorder,
            logAdapter: logAdapter
        )
        appQuitCoordinator = makeAppQuitCoordinator(
            terminate: {},
            launchReplacement: {},
            recorder: recorder,
            logAdapter: logAdapter
        )
        visitedSettingsTabs = Set(UserDefaults.standard.stringArray(forKey: visitedSettingsTabsDefaultsKey) ?? [])
        captureTarget.state = self
        fingerprintTarget.state = self
        tunnelLifecycleOwner.journalVersion.onVersionChanged = { [weak self] _ in
            self?.importSource?.nudge()
        }
        setupModel.attach(self)
        configureScreenPreviewInvalidation()
        configureAccessibilityPollingObservers()
        uploadCoordinator.refreshLastSuccessfulJournalContact()
        uploadCoordinator.refreshLastJournalDelivery()
        wireNoticeController()
        observeDashboardLockPairing()

        // No pause restore, no segment recovery,
        // no startRecording, no upload sync, no AppState.shared assignment.
    }

    // MARK: - Recording Control

    private var admittedSharedSourceIdentity: String? {
        let owner = tunnelLifecycleOwner
        guard let revision = owner.currentSourcePairing,
              owner.cachedPairingIdentity != nil, owner.carriedPairingAdmission == .ready,
              !owner.ordinaryRouteRevoked, owner.connectionVerdict.failureCause != .revoked,
              isJournalMarkConfirmed else { return nil }
        return revision
    }

    var sharedSourceRoute: SharedSourceRoute? {
        guard let identity = admittedSharedSourceIdentity,
              let port = tunnelLifecycleOwner.sourcePort else { return nil }
        return SharedSourceRoute(identity: identity, port: port, incarnation: tunnelLifecycleOwner.transportIncarnation)
    }

    var otherObsidianDevices: [SharedSourceDevice] {
#if DEBUG || SOLSTONE_TEST_SUPPORT
        if let snapshotObsidianPeers { return snapshotObsidianPeers }
#endif
        guard let sharedSources, let identity = admittedSharedSourceIdentity else { return [] }
        if let source = obsidianSource, source.isOn && !source.vaultConfirmed { return [] }
        return sharedSources.devices(for: identity)
    }

    private enum DashboardLockPairingState: Equatable {
        case untracked
        case paired(String)
        case cleared
    }

    private func observeDashboardLockPairing() {
        withObservationTracking {
            _ = tunnelLifecycleOwner.currentSourcePairing
            _ = tunnelLifecycleOwner.sourcePairingAbsent
            _ = tunnelLifecycleOwner.ordinaryRouteRevoked
            _ = tunnelLifecycleOwner.connectionVerdict.failureCause
            _ = tunnelLifecycleOwner.carriedPairingAdmission
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeDashboardLockPairing() }
        }
        reconcileDashboardLockPairing()
    }

    internal func reconcileDashboardLockPairing() {
        defer { reconcileDeviceHistoryPairing() }
        let owner = tunnelLifecycleOwner
        let revision = owner.currentSourcePairing
        let revoked = owner.ordinaryRouteRevoked || owner.connectionVerdict.failureCause == .revoked
        let absent = owner.sourcePairingAbsent

        if absent || revoked {
            let hadLockState = dashboardLock.admitted
                || dashboardLock.pinEnabled
                || dashboardLock.journalTimeoutSeconds != nil
            let shouldReset = dashboardLockPairingState != .cleared || hadLockState
            dashboardLockPairingState = .cleared
            if shouldReset {
                journalPage.retire()
                dashboardLock.changeJournal()
                notices.routeOrPairingChanged()
            }
            return
        }

        guard let revision else {
            // A transient nil revision while a credential refresh or reconnect is in flight
            // without absence or revocation leaves the current journal's lock state intact.
            return
        }

        switch dashboardLockPairingState {
        case .paired(let previous) where previous != revision:
            dashboardLockPairingState = .paired(revision)
            journalPage.retire()
            dashboardLock.changeJournal()
            notices.routeOrPairingChanged()
        case .paired:
            break
        case .untracked, .cleared:
            dashboardLockPairingState = .paired(revision)
        }
    }

    func startSyncPresentationObservation() {
        guard !syncPresentationStarted else { return }
        syncPresentationStarted = true
        transferActivity.setOnChange { [weak self] in
            Task { @MainActor in self?.refreshSyncPresentation() }
        }
        observeSyncPresentation()
    }

    private func observeSyncPresentation() {
        withObservationTracking {
            _ = deckHasJournal
            _ = config.serviceMode
            _ = isPairedIngestReady
            _ = needsJournalMarkConfirmation
            _ = config.syncPaused
            _ = tunnelLifecycleOwner.presentedConnection
            _ = tunnelLifecycleOwner.connectionVerdict.failureCause
            _ = uploadCoordinator.status
            _ = uploadCoordinator.lastHealthReason
            _ = uploadCoordinator.pendingCount
            _ = uploadCoordinator.waitingPrimaryCounts
            _ = terminalSource?.waitingCount
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
            _ = browserHostSnapshot.value.finalizedWaitingCount
#endif
            _ = obsidianSource?.isOn
            _ = obsidianSource?.phase
            _ = obsidianSource?.snapshot.sealedOutboxFiles
            _ = screenshotSource?.snapshot.waiting
            _ = folderSource?.snapshot.sealedWaiting
            _ = photosSource?.snapshot.photosWaiting
            _ = importSource?.snapshot.countsAsWaiting
            _ = importSource?.takeoutPhotosData
            _ = glow?.available
            _ = glow?.pending
            _ = agentSessions
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeSyncPresentation() }
        }
        refreshSyncPresentation()
    }

    func refreshSyncPresentation() {
        let now = syncPresentationNowProvider()
        let connection = deckConnection(classifyJournalConnection(
            isPairedIngestReady: isPairedIngestReady,
            presentedConnection: tunnelLifecycleOwner.presentedConnection,
            uploadStatus: uploadCoordinator.status,
            lastHealthReason: uploadCoordinator.lastHealthReason
        ))
        let pairingRefused: Bool = {
            switch tunnelLifecycleOwner.connectionVerdict.failureCause {
            case .revoked, .mismatch, .notEntitled: return true
            default: return false
            }
        }()
        let connected = config.serviceMode != .bundled
            && deckHasJournal
            && !needsJournalMarkConfirmation
            && !config.syncPaused
            && !pairingRefused
            && connection == .reachable
        let pending = waitingCountsBySource.values.reduce(0, +)
        let active = transferActivity.isActivelyTransferring(at: now)
        let lingers = desktopSyncLinger.update(
            connected: connected,
            pending: pending,
            activelyTransferring: active,
            at: now
        )
        if syncPresentationActivelyTransferring != active {
            syncPresentationActivelyTransferring = active
        }
        if syncPresentationLingers != lingers {
            syncPresentationLingers = lingers
        }
        advanceFirstFill()
        syncPresentationTimerTask?.cancel()
        syncPresentationTimerTask = nil
        let deadlines = [
            transferActivity.nextDecayDate(at: now),
            desktopSyncLinger.nextChange(after: now)
        ].compactMap { $0 }.filter { $0 > now }
        guard let nextDeadline = deadlines.min() else { return }
        let delayMs = max(1, Int((nextDeadline.timeIntervalSince(now) * 1_000).rounded(.up)))
        syncPresentationTimerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled, let self else { return }
            self.refreshSyncPresentation()
        }
    }

    internal func observeSharedSourceInputs() {
        guard sharedSources != nil else { return }
        let input = withObservationTracking {
            let owner = tunnelLifecycleOwner
            let revision = owner.currentSourcePairing
            let revoked = owner.connectionVerdict.failureCause == .revoked
            let wipe = owner.sourcePairingAbsent || owner.ordinaryRouteRevoked
            let route = sharedSourceRoute
            var sources: [SourceDeclaration] = []
            if route != nil {
                var hasBrowser = false
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
                let snapshot = browserHostSnapshot.value
                let safariAttention = safariExtensionNeedsAttention
                hasBrowser = Self.browserConfiguredForDeclaration(
                    snapshot: snapshot,
                    safariExtensionNeedsAttention: safariAttention,
                    now: Date()
                )
#endif
                sources = deckInputs.declarations(
                    vaultConfirmed: obsidianSource?.vaultConfirmed == true,
                    browserConfigured: hasBrowser, permissionsChecked: initialPermissionCheckComplete
                )
            }
            return (revision: revision, wipe: wipe, route: route, sources: sources, revoked: revoked)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeSharedSourceInputs() }
        }
        applySharedSourceInputs(
            revision: input.revision,
            wipe: input.wipe,
            revoked: input.revoked,
            route: input.route,
            sources: input.sources
        )
    }

    internal func applySharedSourceInputs(
        revision: String?,
        wipe: Bool,
        revoked: Bool,
        route: SharedSourceRoute?,
        sources: [SourceDeclaration]
    ) {
        guard let sharedSources else { return }
        if wipe {
            sharedSources.wipe()
            discoveryCatalog?.wipe()
            glow?.wipe()
            tilePins?.wipe()
            WebTileOpener.shared.forgetJournal()
            sessionSyncController.resetForPairingChange()
        }
        if revoked, let identity = revision {
            sharedSources.revoke(identity: identity)
            discoveryCatalog?.revoke(identity: identity)
            // The pairing itself was revoked. A refused tiles request never gets here.
            glow?.wipe()
            tilePins?.wipe()
            WebTileOpener.shared.forgetJournal()
            sessionSyncController.resetForPairingChange()
        }
        if route != lastSessionNudgeRoute {
            lastSessionNudgeRoute = route
            if route != nil {
                nudgeSessionWorker()
            }
        }
        sharedSources.update(identity: revision, route: route, sources: sources)
        glow?.update(identity: admittedSharedSourceIdentity, route: route)
        let tileCleared = wipe || revoked
        tilePins?.update(identity: tileCleared ? nil : revision, route: tileCleared ? nil : route)
        loadHomeCardOrder(scope: revision)
        if let discoveryCatalog {
            let hasJournal = deckHasJournal
            let admitted = admittedSharedSourceIdentity
            if route != nil, discoveryCatalog.state.catalog == nil, discoveryCatalog.state != .unsupported {
                discoveryCatalog.refresh(hasJournal: hasJournal, identity: admitted, route: route, force: false)
            } else {
                discoveryCatalog.syncPairing(hasJournal: hasJournal, identity: admitted, route: route)
            }
        }
    }

    static func selfClientID(from pairing: StoredPairing?) -> String? {
        PairingCredentialStore.selfClientID(from: pairing)
    }

    var selfClientID: String? {
#if DEBUG || SOLSTONE_TEST_SUPPORT
        if let snapshotSelfClientID { return snapshotSelfClientID }
#endif
        if let credentialStore {
            return credentialStore.cachedSelfClientID()
        }
        return Self.selfClientID(from: tunnelLifecycleOwner.currentStoredPairing())
    }

    var discoveryCatalogState: JournalDiscoveryCatalogState {
#if DEBUG || SOLSTONE_TEST_SUPPORT
        if let snapshotDiscoveryCatalogState { return snapshotDiscoveryCatalogState }
#endif
        return discoveryCatalog?.state ?? (deckHasJournal ? .pairedPending : .unpaired)
    }

    func refreshDiscoveryCatalog(force: Bool = false) {
        discoveryCatalog?.refresh(
            hasJournal: deckHasJournal,
            identity: admittedSharedSourceIdentity,
            route: sharedSourceRoute,
            force: force
        )
    }

    var isPairingRefusedForImport: Bool {
        switch tunnelLifecycleOwner.connectionVerdict.failureCause {
        case .revoked, .mismatch, .notEntitled: return true
        default: return false
        }
    }

    /// Paired, mark-confirmed (for tunnel-managed pairings), and not refused/revoked.
    var canOpenJournalForImport: Bool {
        guard deckHasJournal, !needsJournalMarkConfirmation, !isPairingRefusedForImport else {
            return false
        }
        if tunnelLifecycleOwner.isTunnelManaged {
            return isJournalMarkConfirmed && !tunnelLifecycleOwner.ordinaryRouteRevoked
        }
        return true
    }

    /// Journal-side staged reviews that do not already have a local Mac row in `importSource`.
    var journalOnlyStagedReviews: [JournalDiscoveryCatalog.StagedReview] {
        let localRows = importSource?.snapshot.reviewRows ?? []
#if DEBUG || SOLSTONE_TEST_SUPPORT
        if let snapshotDiscoveryCatalogState {
            return mergeStagedReviews(
                localRows: localRows,
                catalogReviews: snapshotDiscoveryCatalogState.catalog?.waiting.stagedReviews ?? []
            ).journalOnly
        }
#endif
        guard canOpenJournalForImport else { return [] }
        return mergeStagedReviews(
            localRows: localRows,
            catalogReviews: discoveryCatalogState.catalog?.waiting.stagedReviews ?? []
        ).journalOnly
    }

    var homeObsidianFoundVaults: [ObsidianFoundVault] {
#if DEBUG || SOLSTONE_TEST_SUPPORT
        if let snapshotObsidianFoundVaults { return snapshotObsidianFoundVaults }
#endif
        return obsidianSource?.foundVaults ?? []
    }

    var shouldShowHomeObsidianDiscovery: Bool {
        let foundVaults = homeObsidianFoundVaults
        let catalogOtherObsidian = catalogOtherDeviceUsesObsidian(
            catalog: discoveryCatalogState.catalog,
            selfClientID: selfClientID
        )
        let otherCount = otherObsidianDevices.count + (catalogOtherObsidian ? 1 : 0)
        let peerCheckSettled: Bool = {
#if DEBUG || SOLSTONE_TEST_SUPPORT
            if snapshotObsidianFoundVaults != nil { return true }
#endif
            if !deckHasJournal { return true }
            if sharedSources?.hasResolved(for: admittedSharedSourceIdentity) == true { return true }
            return discoveryCatalogState.isSettledForPeerCheck
        }()
        return shouldShowObsidianLocalDiscovery(
            obsidianState: deckInputs.obsidianState,
            hasConfiguredVault: obsidianSource?.hasEverBeenConfigured == true,
            foundVaultsCount: foundVaults.count,
            dismissed: obsidianLocalDiscoveryDismissed,
            otherObsidianCount: otherCount,
            peerCheckSettled: peerCheckSettled
        )
    }

    func dismissObsidianLocalDiscovery() {
        obsidianLocalDiscoveryDismissed = true
        discoveryDefaults?.set(true, forKey: Self.obsidianLocalDiscoveryDismissedKey)
    }

    func bindDiscoveryDefaultsForTesting(_ defaults: UserDefaults) {
        discoveryDefaults = defaults
        obsidianLocalDiscoveryDismissed = defaults.bool(forKey: Self.obsidianLocalDiscoveryDismissedKey)
    }

    // MARK: - tiles on home

    private static let homeCardOrderKey = "solstone.home.cardOrder"

    /// This Mac's order for the current pairing, beside the app's other local preferences. A new
    /// pairing starts from the default order, and its first move replaces the old one.
    private func loadHomeCardOrder(scope: String?) {
        let scope = scope ?? ""
        guard scope != homeCardOrderScope else { return }
        homeCardOrderScope = scope
        let saved = discoveryDefaults?.dictionary(forKey: Self.homeCardOrderKey)
        homeCardOrder = saved?["pairing"] as? String == scope ? (saved?["order"] as? [String] ?? []) : []
    }

    func saveHomeCardOrder(_ order: [HomeCardKey]) {
        let keys = order.map(\.storageKey)
        homeCardOrder = keys
        discoveryDefaults?.set(["pairing": homeCardOrderScope ?? "", "order": keys], forKey: Self.homeCardOrderKey)
    }

    /// The pinned tiles `home` draws, already reduced to what a card shows.
    var homeTileCards: [HomeTileCard] {
#if DEBUG || SOLSTONE_TEST_SUPPORT
        if let snapshotTilePins {
            return snapshotTilePins.filter(\.isWellFormed).map { deriveHomeTileCard($0, iconData: snapshotTileIcons[$0.tile_id]) }
        }
#endif
        guard let tilePins else { return [] }
        return tilePins.pins.map { deriveHomeTileCard($0, iconData: tilePins.iconData(for: $0)) }
    }

    /// Whether this pairing has tiles. Dark, `home` stays exactly as it was: no cards and no arranging.
    var homeTilesLit: Bool {
#if DEBUG || SOLSTONE_TEST_SUPPORT
        if snapshotTilePins != nil { return true }
#endif
        return tilePins?.tilesLit ?? false
    }

    var homeTilesOffline: Bool {
#if DEBUG || SOLSTONE_TEST_SUPPORT
        if snapshotTilePins != nil { return snapshotTilesOffline }
#endif
        return tilePins?.isOffline ?? false
    }

    func openNotice(_ click: NoticeIdentifier.Click) {
        notices.openNotice(click)
    }

    func verifiedDeviceHistoryPairingState() -> DeviceHistoryPairingState {
        let owner = tunnelLifecycleOwner
        if owner.sourcePairingAbsent
            || owner.ordinaryRouteRevoked
            || owner.connectionVerdict.failureCause == .revoked {
            return .unpaired
        }
        guard let revision = owner.currentSourcePairing,
              owner.cachedPairingIdentity != nil else {
            return .unavailable
        }
        guard owner.carriedPairingAdmission == .ready, isJournalMarkConfirmed else {
            return .unverified(revision)
        }
        return .verified(revision)
    }

    func recordUpdateAnnouncementForDeviceHistory(version: String, at: Date = Date()) {
        notices.recordUpdateAnnouncement(version: version, at: at)
    }

    func recoverPendingUpdateAnnouncementHistory(
        from updateController: UpdateController,
        now: Date = Date()
    ) async {
        await notices.recoverPendingUpdateAnnouncementHistory(from: updateController, now: now)
    }

    func reconcileDeviceHistoryPairing() {
        _ = reconcileDeviceHistoryPairingAndReportChange()
    }

    @discardableResult
    private func reconcileDeviceHistoryPairingAndReportChange() -> Bool {
        let state = verifiedDeviceHistoryPairingState()
        notices.reconcilePairingState()
        guard lastNotifiedNoticePairingState != state else { return false }
        let hadPrevious = lastNotifiedNoticePairingState != nil
        lastNotifiedNoticePairingState = state
        if hadPrevious {
            notices.routeOrPairingChanged()
            return true
        }
        return false
    }

    var unsyncedDeviceNotices: [PendingDeviceNotice] {
        notices.unsyncedDeviceNotices
    }

    @discardableResult
    func openUnsyncedDeviceNotice(eventID: String) -> Bool {
        notices.openUnsyncedDeviceNotice(eventID: eventID)
    }

    /// Starts the paired notice subscriber. Idempotent, and not part of tunnel start:
    /// tests construct this state and start the tunnel without a notice loop.
    func startNoticeLoop() {
        notices.start()
    }

    func stopNoticeLoop() {
        notices.stop()
    }

    private func wireNoticeController() {
        notices.pairingState = { [weak self] in
            self?.verifiedDeviceHistoryPairingState() ?? .unpaired
        }
        notices.legacyPreferenceKey = { [weak self] in
            guard let identity = self?.tunnelLifecycleOwner.cachedPairingIdentity else { return nil }
            return "\(identity.instanceID):\(identity.fingerprint)"
        }
        notices.livePort = { [weak self] in
            self?.tunnelLifecycleOwner.sourcePort
        }
        notices.isCovered = { [weak self] in
            self?.dashboardLock.covered == true || self?.journalPage.checkingReturn == true
        }
        notices.isOverlayShown = { [weak self] in
            self?.dashboardLock.overlayShown == true || (self?.openSceneIds.contains(.journal) == true && self?.journalPage.waiting == true)
        }
        notices.isJournalSceneOpen = { [weak self] in
            self?.openSceneIds.contains(.journal) ?? false
        }
        notices.openJournal = { [weak self] destination in
            self?.openJournalWindowDirectly(destination)
        }
    }

    internal func startTunnelLifecycleOwner() {
        _ = pairingCoordinator.refreshPendingActions(markConfirmed: isJournalMarkConfirmed)
        tunnelLifecycleOwner.retireJournalPage = { [weak self] in self?.journalPage.retire() }
        tunnelLifecycleOwner.onNetworkPathChange = { [weak self] in
            self?.uploadCoordinator.noteNetworkChanged()
            self?.importSource?.networkPathChanged()
        }
        tunnelLifecycleOwner.start()
        journalWebDataStore?.scheduleDrainPending()
        Task { await pairingCoordinator.recoverDurableInvalidation() }
        startTunnelLifecycleObservation()
    }

    internal func stopTunnelLifecycleOwner() {
        journalPage.retire()
        stopNoticeLoop()
        tunnelLifecycleObservationEnabled = false
        previousTunnelLifecycleState = nil
        Task { [tunnelLifecycleOwner] in
            await tunnelLifecycleOwner.stop()
        }
    }

    private func startTunnelLifecycleObservation() {
        guard !tunnelLifecycleObservationEnabled else { return }
        tunnelLifecycleObservationEnabled = true
        previousTunnelLifecycleState = tunnelLifecycleOwner.state
        observeTunnelLifecycleState()
    }

    private func observeTunnelLifecycleState() {
        guard tunnelLifecycleObservationEnabled else { return }
        let current = withObservationTracking {
            tunnelLifecycleOwner.state
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observeTunnelLifecycleState()
            }
        }
        handleTunnelLifecycleState(current)
    }

    internal func handleTunnelLifecycleState(_ newState: TunnelLifecycleState) {
        let previousState = previousTunnelLifecycleState
        previousTunnelLifecycleState = newState
        journalHomeBaseChangeToken += 1
        setupModel.handleDownloadRouteChanged()
        uploadCoordinator.updatePairedIngestIdentity(currentPairedIngestIdentity())

        setupModel.bringFrontIfPairingDialSettled(newState)

        switch newState {
        case .connected(_, via: let route):
            exportTransferManager.handleTransportChange(newTransport: route == .relay ? "relay" : "local")
        case .error(.revoked), .error(.refusalsExhausted):
            exportTransferManager.cancelForUnpair()
            notices.discardPendingDeviceHistory()
            sessionSyncController.resetForPairingChange()
            let hadLockState = dashboardLock.admitted
                || dashboardLock.pinEnabled
                || dashboardLock.journalTimeoutSeconds != nil
            if dashboardLockPairingState != .cleared || hadLockState {
                dashboardLockPairingState = .cleared
                journalPage.retire()
                dashboardLock.changeJournal()
            }
            importSource?.nudge()
            photosSource?.nudge()
        case .disconnected, .connecting, .error:
            break
        }
        reconcileDashboardLockPairing()
        if previousState != newState {
            notices.routeOrPairingChanged()
        }

        let becameConnected = isConnected(newState) && !isConnected(previousState)
        if isConnected(newState) && isConnected(previousState) && newState != previousState {
            importSource?.tunnelReconnected()
            refreshDiscoveryCatalog(force: true)
            folderSource?.tunnelReconnected()
            screenshotSource?.tunnelReconnected()
            photosSource?.nudge()
            terminalSource?.reconcile()
            sessionSyncController.tunnelReconnected()
            nudgeSessionWorker()
        }
        guard becameConnected else { return }
        setupModel.handleTunnelConnected()
        importSource?.tunnelReconnected()
        refreshDiscoveryCatalog(force: true)
        folderSource?.tunnelReconnected()
        screenshotSource?.tunnelReconnected()
        photosSource?.nudge()
        terminalSource?.reconcile()
        sessionSyncController.tunnelReconnected()
        nudgeSessionWorker()
        _ = pairingCoordinator.refreshPendingActions(markConfirmed: isJournalMarkConfirmed)
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
        if let owner = browserIntakeOwner {
            Task { await owner.scheduleDelivery() }
        }
#endif
        guard automaticObservationPipelineEnabled else { return }
        triggerTunnelConnectedSync(self)
    }

    private func isConnected(_ state: TunnelLifecycleState?) -> Bool {
        guard let state else { return false }
        if case .connected = state {
            return true
        }
        return false
    }

    /// Opens the on-device source totals once. `started` is this launch's day,
    /// including for a source that is never used.
    @discardableResult
    private func openSourceTotals(appSupport: URL) -> SourceTotals {
        if let sourceTotals { return sourceTotals }
        let totals = SourceTotals(
            directory: appSupport.appendingPathComponent("Solstone", isDirectory: true),
            clock: .live(timeZone: .current)
        )
        let carryURL = terminalTakeoverHost.root.appendingPathComponent(SourceTotals.carriedTerminalFileName)
        _ = totals.considerCarry(try? Data(contentsOf: carryURL))
        SourceTotalsInstall.install(totals)
        sourceTotals = totals
        capture.seedEverGrantedIfNeeded(from: totals.view())
        return totals
    }

    private func configureObsidianSource() {
        guard automaticObservationPipelineEnabled,
              let folderSourceClient,
              let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let source = ObsidianVaultSource.make(
            appSupportDirectory: appSupport,
            journal: folderSourceClient,
            resolver: ingestBaseURLResolver,
            isHeld: { [weak self] in
                guard let self else { return true }
                return self.pauseManager.isPaused || self.config.syncPaused
            },
            sourceTotals: sourceTotals ?? openSourceTotals(appSupport: appSupport)
        )
        obsidianSource = source
        let previousPause = pauseManager.onPauseIntake
        pauseManager.onPauseIntake = { [weak source] in previousPause?(); source?.nudge() }
        let previousResume = pauseManager.onResumeIntake
        pauseManager.onResumeIntake = { [weak source] in previousResume?(); source?.nudge() }
        Task { await source.start() }
    }

    private func configureScreenshotSource() {
        guard automaticObservationPipelineEnabled,
              let folderSourceClient,
              let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let source = ScreenshotSource.make(
            appSupportDirectory: appSupport,
            journal: folderSourceClient,
            resolver: ingestBaseURLResolver,
            pauseFact: { [weak self] in
                guard let self else { return .running }
                return ScreenshotPauseFact(paused: self.pauseManager.isPaused, expiration: self.pauseManager.pauseState.expirationDate)
            },
            paired: { [weak self] in self?.deckHasJournal ?? false },
            syncPaused: { [weak self] in self?.config.syncPaused ?? true },
            sourceTotals: sourceTotals ?? openSourceTotals(appSupport: appSupport),
            // A screenshot the journal kept is a delivery, so status's `last added to your journal` moves.
            reportDelivery: { [weak self] in
                await MainActor.run {
                    guard let self, case .identified(let fingerprint) = self.currentJournalIdentity() else { return }
                    self.uploadCoordinator.noteBrowserDelivery(captured: fingerprint)
                }
            },
            glowPrivacy: .shared
        )
        screenshotSource = source
        let previousPause = pauseManager.onPauseIntake
        pauseManager.onPauseIntake = { [weak source] in previousPause?(); source?.nudge() }
        let previousResume = pauseManager.onResumeIntake
        pauseManager.onResumeIntake = { [weak source] in previousResume?(); source?.nudge() }
        Task { await source.start() }
    }

    private func configurePhotosSource() {
        guard automaticObservationPipelineEnabled,
              let folderSourceClient,
              let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let source = MacPhotosLibrarySource.make(
            appSupportDirectory: appSupport,
            journal: folderSourceClient,
            resolver: ingestBaseURLResolver,
            ownerPaused: { [weak self] in self?.pauseManager.isPaused ?? false },
            paired: { [weak self] in self?.deckHasJournal ?? false },
            pairedJournal: { [weak self] in self?.tunnelLifecycleOwner.cachedJournalMarkIdentity },
            syncPaused: { [weak self] in self?.config.syncPaused ?? true },
            sourceTotals: sourceTotals ?? openSourceTotals(appSupport: appSupport),
            reportDelivery: { [weak self] in
                await MainActor.run {
                    guard let self, case .identified(let fingerprint) = self.currentJournalIdentity() else { return }
                    self.uploadCoordinator.noteBrowserDelivery(captured: fingerprint)
                }
            }
        )
        photosSource = source
        let previousPause = pauseManager.onPauseIntake
        pauseManager.onPauseIntake = { [weak source] in previousPause?(); source?.nudge() }
        let previousResume = pauseManager.onResumeIntake
        pauseManager.onResumeIntake = { [weak source] in previousResume?(); source?.nudge() }
        Task { await source.start() }
    }

    private func configureFolderSource() {
        guard automaticObservationPipelineEnabled,
              let folderSourceClient,
              let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let source = FolderSource.make(
            appSupportDirectory: appSupport,
            journal: folderSourceClient,
            resolver: ingestBaseURLResolver,
            ownerPaused: { [weak self] in self?.pauseManager.isPaused ?? false },
            paired: { [weak self] in self?.deckHasJournal ?? false },
            syncPaused: { [weak self] in self?.config.syncPaused ?? true },
            overlapContext: { [weak self] in
                guard let self else { return .init() }
                var ctx = FolderSourceEngine.OverlapContext()
                if let obs = self.obsidianSource, obs.isOn,
                   let vPath = obs.snapshot.state.vaultPath, !vPath.isEmpty {
                    let vName = obs.snapshot.state.vaultName ?? URL(fileURLWithPath: vPath).lastPathComponent
                    ctx.obsidian = (path: vPath, name: vName)
                }
                if let shot = self.screenshotSource,
                   shot.snapshot.state != .off && shot.snapshot.state != .readyToSetUp,
                   let sPath = shot.snapshot.folderPath, !sPath.isEmpty {
                    let expanded = (sPath as NSString).expandingTildeInPath
                    let sName = URL(fileURLWithPath: expanded).lastPathComponent
                    ctx.screenshots = (path: expanded, name: sName)
                }
                return ctx
            },
            sourceTotals: sourceTotals ?? openSourceTotals(appSupport: appSupport),
            reportDelivery: { [weak self] in
                await MainActor.run {
                    guard let self, case .identified(let fingerprint) = self.currentJournalIdentity() else { return }
                    self.uploadCoordinator.noteBrowserDelivery(captured: fingerprint)
                }
            },
            glowPrivacy: .shared
        )
        folderSource = source
        let previousPause = pauseManager.onPauseIntake
        pauseManager.onPauseIntake = { [weak source] in previousPause?(); source?.nudge() }
        let previousResume = pauseManager.onResumeIntake
        pauseManager.onResumeIntake = { [weak source] in previousResume?(); source?.nudge() }
        Task { await source.start() }
    }

    /// What import's waiting reason and gate are read from.
    var importFacts: ImportFacts {
        var facts = ImportFacts()
        if let credentialStore {
            facts.discoveryBinding = tunnelLifecycleOwner.cachedPairingIdentity.flatMap {
                credentialStore.cachedAdmittedRevision(matching: $0)?.revision
            }
        } else {
            facts.discoveryBinding = tunnelLifecycleOwner.cachedPairingRevision
        }
        facts.discoveryFolderPaths = folderSource?.snapshot.folders.map(\.path) ?? []
        facts.discoveryMark = confirmedMark
        facts.paired = deckHasJournal
        facts.markConfirmed = !needsJournalMarkConfirmation
        facts.syncPaused = config.syncPaused
        switch tunnelLifecycleOwner.connectionVerdict.failureCause {
        case .revoked, .mismatch: facts.pairingRefused = true
        default: facts.pairingRefused = tunnelLifecycleOwner.ordinaryRouteRevoked
        }
        let connection = deckConnection(classifyJournalConnection(
            isPairedIngestReady: isPairedIngestReady,
            presentedConnection: tunnelLifecycleOwner.presentedConnection,
            uploadStatus: uploadCoordinator.status,
            lastHealthReason: uploadCoordinator.lastHealthReason
        ))
        facts.offline = connection == .offline || connection == .blocked
        facts.instance = currentJournalIdentity().fingerprint?.value
        facts.version = tunnelLifecycleOwner.journalVersion.version
        return facts
    }

    private func configureImportSource() {
        guard automaticObservationPipelineEnabled,
              let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let source = ImportSource.make(
            appSupportDirectory: appSupport,
            resolver: ingestBaseURLResolver,
            facts: { [weak self] in self?.importFacts ?? ImportFacts() },
            credentialStore: credentialStore,
            sourceTotals: sourceTotals ?? openSourceTotals(appSupport: appSupport),
            reportDelivery: { [weak self] instance in
                await MainActor.run {
                    self?.uploadCoordinator.noteBrowserDelivery(captured: JournalConnectionFingerprint(value: instance))
                }
            },
            reportPairingRefused: { [weak self] _ in
                await self?.reevaluateTunnelPairing()
            },
            transferActivity: transferActivity
        )
        source.openTakeoutReview = { [weak self] fragment in
            guard let destination = JournalWindowDestination(path: "/app/import/", fragment: fragment) else { return }
            self?.openJournalDestinationDirectly(destination)
        }
        importSource = source
        Task { await source.start() }
    }

    private func configureTerminalSource() {
        guard automaticObservationPipelineEnabled,
              let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let spool = TerminalSpool.rootURL(appSupport: appSupport)
        let resolver = ingestBaseURLResolver
        let store = TerminalTakeoverStore(directory: appSupport.appendingPathComponent("Solstone", isDirectory: true))
        let host = terminalTakeoverHost
        let helperURL = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/solstone-terminal")
        let settingsURL = appSupport.appendingPathComponent("Solstone/terminal-settings.json")
        terminalTakeoverStore = store
        let planner = TerminalUploadPlanner(
            root: spool,
            transport: UploadClient(transferActivity: transferActivity),
            serverURL: {
                guard case .url(let url) = await resolver.resolve() else { return nil }
                return url
            },
            isHeld: { [weak self] in
                await MainActor.run {
                    guard let self else { return true }
                    return self.pauseManager.isPaused || self.config.syncPaused
                }
            },
            activity: { [weak self] working in
                await MainActor.run { self?.terminalSource?.setUploading(working) }
            },
            reportDelivery: { [weak self] in
                await MainActor.run {
                    guard let self, case .identified(let fingerprint) = self.currentJournalIdentity() else { return }
                    self.uploadCoordinator.noteBrowserDelivery(captured: fingerprint)
                }
            },
            uploadsGated: { store.load().uploadsGated },
            listLegacy: { TerminalLegacyRunner.run(helper: helperURL, root: host.root) },
            reportUnsendable: { [weak self] count in
                await MainActor.run { self?.terminalSource?.setUnsendableCount(count) }
            },
            reportWaiting: { [weak self] count in
                await MainActor.run { self?.terminalSource?.setWaitingCount(count) }
            },
            reportRefused: { [weak self] hasRefused in
                await MainActor.run { self?.terminalSource?.setHasRefused(hasRefused) }
            },
            sourceTotals: sourceTotals ?? openSourceTotals(appSupport: appSupport)
        )
        let driver = TerminalTakeoverDriver(
            store: store,
            host: host,
            planner: planner,
            settingsURL: settingsURL,
            serverURL: {
                guard case .url(let url) = await resolver.resolve() else { return nil }
                return url
            },
            appPairing: { [weak self] in
                await MainActor.run {
                    guard let self, let pairing = self.currentDurablePairing else { return nil }
                    return TerminalContinuityPlan.AppPairing(pairing: pairing, confirmed: self.isJournalMarkConfirmed)
                }
            },
            turnTerminalOn: { [weak self] in
                await MainActor.run { self?.applyTerminalEnabled(true) }
            }
        )
        terminalTakeoverDriver = driver
        let source = TerminalSource(
            helperURL: helperURL,
            spool: spool,
            planner: planner,
            isEnabled: { [weak self] in self?.config.isTerminalEnabled ?? false },
            isPaused: { [weak self] in self?.pauseManager.isPaused ?? true },
            oldAppInstalled: {
                switch store.load() {
                case .absent:
                    return TerminalTakeoverSteps.isInstalled(host)
                case .unusable:
                    return FileManager.default.fileExists(atPath: host.plistURL.path)
                        || host.launchctl(["print", host.serviceTarget])
                case .present(let record):
                    return record.phase < .listed || !record.settingsApplied
                }
            },
            helperOptions: {
                let record = store.load().record
                var options = TerminalHelperOptions()
                options.settings = TerminalSettingsFile.forHelper(
                    owner: settingsURL,
                    copy: FileManager.default.temporaryDirectory.appendingPathComponent("solstone-terminal-settings.json")
                )
                if let directory = record?.tmuxTmpdir { options.environment["TMUX_TMPDIR"] = directory }
                options.tmuxPath = record?.tmuxPath
                return options
            },
            advanceTakeover: { await driver.advance() },
            hasActiveTakeover: { await driver.hasPendingWork() }
        )
        terminalSource = source
        let previousPause = pauseManager.onPauseIntake
        pauseManager.onPauseIntake = { [weak source] in previousPause?(); source?.reconcile() }
        let previousResume = pauseManager.onResumeIntake
        pauseManager.onResumeIntake = { [weak source] in previousResume?(); source?.reconcile() }
        source.start()
    }

    private func configureDesktopActivity() {
        guard automaticObservationPipelineEnabled else { return }
        let manager = capture.captureManager
        let lifecycle = manager.lifecycleManager
        let source = DesktopActivitySource(
            storage: storageManager,
            eligibility: { [weak self, weak lifecycle] in
                guard let self, let lifecycle else { return false }
                return !self.isTerminating && !self.activityHeldByOwner && !lifecycle.isAway
            },
            locked: { [weak self, weak lifecycle] in
                guard let self, let lifecycle else { return false }
                return !self.isTerminating && !self.activityHeldByOwner &&
                    lifecycle.isMachineAwake && lifecycle.isActivityScreenLocked
            },
            captureOpen: { [weak manager] in manager?.hasOpenSegment ?? false },
            chromiumSnapshot: { [weak manager] in manager?.chromiumActivitySnapshot ?? ChromiumActivitySnapshot() },
            onSealed: { [weak self] directory in self?.uploadCoordinator.segmentCompleted(at: directory) },
            siteReading: { [weak manager] in await manager?.awaitSiteReading(browserReads: true) },
            onCollectingChanged: { [weak manager] in manager?.setActivityNeedsSiteReads($0) }
        )
        activitySource = source
        // Activity during capture goes into the capture segment it describes, as on Linux and Windows.
        let previousEnding = manager.onSegmentCaptureEnding
        manager.onSegmentCaptureEnding = { [weak source] directory in
            previousEnding?(directory); source?.placeInCaptureSegment(directory)
        }
        let previousEligibility = lifecycle.onIntakeEligibilityChanged
        lifecycle.onIntakeEligibilityChanged = { [weak source, weak self, weak lifecycle] in
            if lifecycle?.isAway == true { self?.glow?.close?() }
            previousEligibility?()
            source?.invalidate()
            source?.sample()
        }
        let previousPause = pauseManager.onPauseIntake
        // Kept on through pause, activity closes its interval at the pause and goes on at once.
        pauseManager.onPauseIntake = { [weak source] in previousPause?(); source?.invalidate(); source?.sample() }
        let previousResume = pauseManager.onResumeIntake
        pauseManager.onResumeIntake = { [weak source] in previousResume?(); source?.invalidate(); source?.sample() }
        source.start(config: activityConfig(config))
    }

    /// Pause and stop hold activity the way they hold audio, unless the owner keeps it on through pause.
    private var activityHeldByOwner: Bool {
        captureManager.lifecycleManager.glowHeld || config.activityHeld(
            paused: pauseManager.isPaused,
            stopped: capture.isExplicitlyStopped || capture.isUserStopped
        )
    }

    public func startRecording(reason: StartReason = .user, preservingPausePolicy: Bool = false) async {
        if reason == .user { capture.clearOwnerStop() }
        activitySource?.sample()
        await capture.startRecording(reason: reason, preservingPausePolicy: preservingPausePolicy)
    }

    public func stopRecording(reason: StopReason = .user, preservingPausePolicy: Bool = false) async {
        // Stop activity synchronously before the first media teardown suspension.
        if reason == .user { capture.isExplicitlyStopped = true }
        if reason == .userStopped { capture.isUserStopped = true }
        activitySource?.invalidate()
        await capture.stopRecording(reason: reason, preservingPausePolicy: preservingPausePolicy)
    }

    public func toggleRecording() async {
        if pauseManager.isPaused {
            pauseManager.resume()
        } else if activitySource?.enabled == true && activitySource?.paused == false &&
                    !config.activityContinuesThroughPause {
            await stopRecording(reason: .user)
        } else {
            await capture.toggleRecording()
            activitySource?.sample()
        }
    }

    /// Brings a running session in line with the owner's current source switches.
    ///
    /// A session freezes the sources it actually started with, so a switch flipped mid-session
    /// needs the session rebuilt to take effect. That rebuild is ours to do — the owner flipped
    /// a switch, they did not ask to stop and restart their capture.
    public func applySelectedSourcesToRunningSession() async {
        if !config.selectedSources.contains(.screen) {
            capture.captureManager.clearScreenFailure()
            capture.isUserStopped = false
        }

        if pauseManager.isPaused && !isRecording {
            return
        }

        if !config.selectedSources.isEmpty {
            capture.clearExplicitStop()
        }

        let admittedSelected = config.selectedSources.intersection(capture.admittedPermittedSources)
        let wasPaused = pauseManager.isPaused
        guard isRecording || wasPaused else {
            // Not running. Start now if a source is already usable; if the owner turned one on
            // but macOS hasn't granted it yet, the latch is clear above, so the permission poll
            // picks it up the moment the grant lands.
            if !admittedSelected.isEmpty {
                if capture.isUserStopped {
                    await capture.startRecording(reason: .autoStart)
                } else {
                    await startRecording(reason: .user)
                }
            }
            return
        }

        let desired = admittedSelected
        guard desired != captureManager.activeSources || desired != captureManager.sessionSources else { return }

        await capture.stopRecording(reason: .sourcesChanged, preservingPausePolicy: wasPaused)

        guard !desired.isEmpty else { return }

        if capture.isUserStopped {
            await capture.startRecording(reason: .autoStart, preservingPausePolicy: wasPaused)
        } else {
            await startRecording(reason: .user, preservingPausePolicy: wasPaused)
        }
        if wasPaused {
            pauseManager.reapply()
        }
    }

    private func configureJournalServicesIfNeeded() {
        captureQueuedForJournalReadiness = false
        scheduleStartupUploadSyncIfNeeded()
        triggerSameMachineMigrationIfEligible()
    }

    private func scheduleStartupUploadSyncIfNeeded() {
        guard isPairedIngestReady else { return }
        Task.detached { [uploadCoordinator] in
            await uploadCoordinator?.syncOnStartup()
        }
    }

    public func didOpenWindow(_ id: SolstoneSceneID) {
        openSceneIds.insert(id)
        reevaluateActivationPolicy(debounced: false)
    }

    /// Restores tracking when a scene window becomes visible without an explicit `didOpenWindow(_:)` call.
    public func ensureWindowTrackedOpen(_ id: SolstoneSceneID) {
        // The Window menu shows the journal's window without asking for a page, so it would stay
        // empty for good. Ask for the one Home's mark opens.
        if id == .journal, journalOpenIntent == nil, canOpenJournal, !usesLegacySameMacBrowserDoor {
            askForJournalPage(.root)
        }
        guard !openSceneIds.contains(id) else { return }
        Logger.general.notice("Tracked window became visible without openSceneIds entry: \(id.rawValue, privacy: .public)")
        didOpenWindow(id)
    }

    /// Whether this installation is an unpaired saved-address setup targeting the bundled local
    /// journal endpoint, which has no mTLS pairing and continues opening in the system browser.
    private var usesLegacySameMacBrowserDoor: Bool {
        tunnelLifecycleOwner.sameMachineStoredPairingState == .noneHeld
            && BundledJournalEndpoint.isBundledServiceURL(config.serverURL)
    }

    /// The page's side menu, for the View menu.
    var journalMenuViews: [JournalMenuView] {
        journalPage.views(revision: tunnelLifecycleOwner.currentSourcePairing)
    }

    /// Opens the journal at a view by its number in the side menu. A window with a page only comes
    /// to the front, because a new open request would load that page again.
    func openJournalView(_ number: Int) {
        guard canOpenJournal, !usesLegacySameMacBrowserDoor, journalPage.fillsWindow != false,
              findJournalWindow(in: NSApp?.windows ?? [])?.attachedSheet == nil else { return }
        if openSceneIds.contains(.journal), journalOpenIntent != nil {
            if firstFill?.emptied == true { firstFill = nil }
            NotificationCenter.default.post(name: .openJournalWindow, object: nil)
        } else {
            openJournalWindowDirectly()
        }
        journalPage.ask(for: number)
    }

    public func requestOpenJournal(_ destination: JournalWindowDestination) {
        openJournalDestinationDirectly(destination)
    }

    /// Routes a journal destination into the app's journal window (same-Mac paired journals included),
    /// falling back to the browser only for the legacy saved-address bundled setup with no tunnel.
    private func openJournalDestinationDirectly(_ destination: JournalWindowDestination) {
        if usesLegacySameMacBrowserDoor {
            openSameMacJournalInBrowser(destination)
        } else {
            openJournalWindowDirectly(destination)
        }
    }

    /// `more imports`: the journal's own import page, in the app's journal window, the same Mac's
    /// journal included. Only the older saved-address setup, which has no tunnel, uses the browser.
    public func openJournalImportPage() {
        guard let destination = JournalWindowDestination(path: "/app/import/") else { return }
        openJournalDestinationDirectly(destination)
    }

    /// Deep-links straight to `/app/import/<id>` in the app's journal window (including same-Mac
    /// local journals), validating strict ASCII `^[0-9]{8}_[0-9]{6}$`.
    @discardableResult
    public func openJournalImport(id: String) -> Bool {
        guard isValidImportID(id),
              let destination = JournalWindowDestination(path: "/app/import/\(id)") else {
            return false
        }
        discoveryCatalog?.noteReviewLinkOpened()
        openJournalDestinationDirectly(destination)
        return true
    }

    /// Validates and opens a 1-hop catalog `href` (such as `/app/sources/<slug>`, `/app/sources/#add`,
    /// `/app/import/#guide/<slug>`, or `/app/import/<id>`) in the app's journal window, degrading
    /// cleanly to `fallback` if provided when `href` is rejected.
    @discardableResult
    public func openJournalCatalogHref(
        _ href: String,
        fallback: JournalWindowDestination? = nil
    ) -> Bool {
        guard let destination = JournalWindowDestination(catalogHref: href) ?? fallback else {
            return false
        }
        if destination.path.hasPrefix("/app/import/") {
            discoveryCatalog?.noteReviewLinkOpened()
        }
        openJournalDestinationDirectly(destination)
        return true
    }

    /// Opens Settings on the journal tab and presents mark confirmation, even if SettingsView is
    /// currently unmounted (closed).
    public func requestConfirmJournalMark(
        openWindow: ((String) -> Void)? = nil,
        activate: () -> Void = { NSApp?.activate(ignoringOtherApps: true) }
    ) {
        pendingSettingsTab = "journal"
        pendingReaskJournalMark = true
        if let openWindow {
            routeOpenSettingsWindow(appState: self, openWindow: openWindow, activate: activate)
        } else {
            NotificationCenter.default.post(name: .openSettingsWindow, object: nil)
        }
        orderSolstoneSettingsWindowFront()
        NotificationCenter.default.post(name: .reaskJournalMark, object: nil)
    }

    public func openJournalWindowDirectly(
        _ destination: JournalWindowDestination = .root,
        openWindow: ((String) -> Void)? = nil,
        activate: () -> Void = { NSApp?.activate(ignoringOtherApps: true) }
    ) {
        askForJournalPage(destination)
        pendingJournalWindowOpen = true
        if let openWindow {
            routeOpenJournalWindow(appState: self, openWindow: openWindow, activate: activate)
        } else {
            NotificationCenter.default.post(name: .openJournalWindow, object: nil)
        }
    }

    private func askForJournalPage(_ destination: JournalWindowDestination) {
        if firstFill?.emptied == true { firstFill = nil }
        nextJournalOpenIntentID += 1
        journalOpenIntent = JournalOpenIntent(
            id: nextJournalOpenIntentID,
            destination: destination
        )
    }

    /// Opens the journal window and reports whether the scene router handled the dispatch.
    /// SwiftUI's `OpenWindowAction` is fire-and-forget; when `openWindow` is `nil` and no
    /// synchronous observer routes `.openJournalWindow`, restores the prior intent so no
    /// unconfirmed open stays armed.
    @discardableResult
    internal func openJournalWindowAndVerifyRouted(
        _ destination: JournalWindowDestination = .root,
        openWindow: ((String) -> Void)? = nil,
        activate: () -> Void = { NSApp?.activate(ignoringOtherApps: true) }
    ) -> Bool {
        let previousIntent = journalOpenIntent
        let previousPending = pendingJournalWindowOpen
        openJournalWindowDirectly(destination, openWindow: openWindow, activate: activate)
        let routed = !pendingJournalWindowOpen && openSceneIds.contains(.journal)
        if !routed {
            journalOpenIntent = previousIntent
            pendingJournalWindowOpen = previousPending
        }
        return routed
    }

    private func openJournalWindowForSameMacHeldSocialJoin(
        spaceRef: String,
        reason: SocialJoinHeldReason,
        destination: JournalWindowDestination
    ) {
        nextJournalOpenIntentID += 1
        journalOpenIntent = JournalOpenIntent(
            id: nextJournalOpenIntentID,
            destination: destination,
            sameMacHeldSocialJoin: SameMacHeldSocialJoinIntent(
                spaceRef: spaceRef,
                reason: reason
            )
        )
        pendingJournalWindowOpen = true
        NotificationCenter.default.post(name: .openJournalWindow, object: nil)
    }

    @ObservationIgnored
    private var sameMacSocialOpenGeneration: UInt64 = 0

    private func openSameMacSocialJoin(spaceRef: String, destination: JournalWindowDestination) {
        let anchor: JournalLocalAnchor = .ownJournal
        sameMacSocialOpenGeneration &+= 1
        let generation = sameMacSocialOpenGeneration
        Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = await self.sameMacSocialStatusProbe(anchor)
            guard self.sameMacSocialOpenGeneration == generation else { return }
            switch outcome {
            case .supported:
                guard let target = SocialJoinLink.browserTarget(forSpaceRef: spaceRef) else {
                    Logger.setup.error("same-Mac journal destination could not be composed")
                    return
                }
                if await self.openSameMacBrowserTarget(target, anchor: anchor) {
                    self.heldSocialJoinStore.clearIfMatching(spaceRef)
                }
            case .needsUpdate:
                self.openJournalWindowForSameMacHeldSocialJoin(
                    spaceRef: spaceRef,
                    reason: .needsUpdate,
                    destination: destination
                )
            case .notReady:
                self.openJournalWindowForSameMacHeldSocialJoin(
                    spaceRef: spaceRef,
                    reason: .notReady,
                    destination: destination
                )
            case .notOwnJournal:
                self.sameMacJournalOpenRefused(Self.sameMacOpenRefusal(for: JournalLocalHTTPError.notOwnJournal))
            case .unreachable:
                self.sameMacJournalOpenRefused(Self.sameMacOpenRefusal(for: JournalLocalHTTPError.unavailable))
            }
        }
    }

    private func openSameMacJournalInBrowser(_ destination: JournalWindowDestination) {
        let anchor: JournalLocalAnchor = .ownJournal
        if destination == .root, let heldSpaceRef = heldSocialJoinStore.load() {
            sameMacSocialOpenGeneration &+= 1
            let generation = sameMacSocialOpenGeneration
            Task { @MainActor [weak self] in
                guard let self else { return }
                let outcome = await self.sameMacSocialStatusProbe(anchor)
                guard self.sameMacSocialOpenGeneration == generation else { return }
                switch outcome {
                case .supported:
                    if self.heldSocialJoinStore.load() == heldSpaceRef,
                       let joinTarget = SocialJoinLink.browserTarget(forSpaceRef: heldSpaceRef) {
                        if await self.openSameMacBrowserTarget(joinTarget, anchor: anchor) {
                            self.heldSocialJoinStore.clearIfMatching(heldSpaceRef)
                        }
                        return
                    }
                    _ = await self.openSameMacBrowserTarget("/", anchor: anchor)
                case .needsUpdate, .notReady:
                    _ = await self.openSameMacBrowserTarget("/", anchor: anchor)
                case .notOwnJournal:
                    self.sameMacJournalOpenRefused(Self.sameMacOpenRefusal(for: JournalLocalHTTPError.notOwnJournal))
                case .unreachable:
                    self.sameMacJournalOpenRefused(Self.sameMacOpenRefusal(for: JournalLocalHTTPError.unavailable))
                }
            }
            return
        }
        guard let target = Self.browserLinkTarget(for: destination) else {
            Logger.setup.error("same-Mac journal destination could not be composed")
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.openSameMacBrowserTarget(target, anchor: anchor)
        }
    }

    internal func probeSameMacSocialStatusForHeldCard() async -> SameMacSocialStatusProbeOutcome {
        await sameMacSocialStatusProbe(.ownJournal)
    }

    @discardableResult
    internal func openSameMacBrowserTarget(
        _ target: String,
        anchor: JournalLocalAnchor,
        notifyRefusal: Bool = true
    ) async -> Bool {
        do {
            let link = try await self.sameMacBrowserLink(target, anchor)
            if !self.journalURLOpener(link) {
                Logger.setup.error("open journal in browser failed")
                return false
            }
            return true
        } catch {
            Logger.setup.notice("open journal refused: \(String(describing: error), privacy: .public)")
            if notifyRefusal {
                self.sameMacJournalOpenRefused(Self.sameMacOpenRefusal(for: error))
            }
            return false
        }
    }

    /// Replaced in tests. Probes `GET /app/experiences/api/social/status` over the local journal client.
    @ObservationIgnored
    internal var sameMacSocialStatusProbe: @MainActor @Sendable (JournalLocalAnchor) async -> SameMacSocialStatusProbeOutcome = { anchor in
        await SocialStatusProbe.probeSameMac(anchor: anchor)
    }

    /// The destination's path, query and fragment, as the link request carries them. The journal puts
    /// them behind the one-time link, so nothing is added to the link it returns.
    internal static func browserLinkTarget(for destination: JournalWindowDestination) -> String? {
        guard let command = JournalWindowComposition.composeLoadCommand(
            base: "http://localhost/",
            destination: destination,
            generation: 0
        ), let parts = URLComponents(url: command.url, resolvingAgainstBaseURL: false) else { return nil }
        var target = parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath
        if let query = parts.percentEncodedQuery { target += "?" + query }
        if let fragment = parts.percentEncodedFragment { target += "#" + fragment }
        return target
    }

    /// Replaced in tests. The journal is checked first; each call makes one live link.
    @ObservationIgnored
    internal var sameMacBrowserLink: @MainActor @Sendable (String, JournalLocalAnchor) async throws -> URL = { target, anchor in
        try await OwnJournalAccess.client.browserLink(path: target, anchor: anchor)
    }

    @ObservationIgnored
    internal var sameMacJournalOpenRefused: @MainActor @Sendable (String) -> Void = { message in
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.runModal()
    }

    internal static func sameMacOpenRefusal(for error: any Error) -> String {
        switch error {
        case JournalLocalHTTPError.notOwnJournal, JournalLocalHTTPError.refused:
            return UICopy.LOCAL_JOURNAL_NOT_YOURS
        case JournalLocalHTTPError.linkFailed:
            return UICopy.JOURNAL_LINK_FAILED
        default:
            return UICopy.SAME_MACHINE_LINK_UNREACHABLE
        }
    }

    @ObservationIgnored
    private var closingWindowTokens: Set<ObjectIdentifier> = []

    /// Replaced in tests to supply visible non-sheet window identifiers without requiring `NSApp`.
    @ObservationIgnored
    internal var visibleWindowIdentifiersOverride: (@MainActor () -> [String])?

    private func currentVisibleWindowIdentifiers() -> [String] {
        if let override = visibleWindowIdentifiersOverride {
            return override()
        }
        guard let app = NSApp else { return [] }
        return app.windows.compactMap { window in
            guard window.isVisible,
                  window.sheetParent == nil,
                  !closingWindowTokens.contains(ObjectIdentifier(window))
            else { return nil }
            return window.identifier?.rawValue
        }
    }

    func beginWindowClose(
        windowToken: ObjectIdentifier,
        identifier: String?,
        remainingOpenIdentifiers: [String]
    ) {
        closingWindowTokens.insert(windowToken)
        DispatchQueue.main.async { [weak self] in
            self?.closingWindowTokens.remove(windowToken)
        }
        handleWindowWillClose(
            identifier: identifier,
            remainingOpenIdentifiers: remainingOpenIdentifiers
        )
    }

    func handleWindowWillClose(identifier: String?, remainingOpenIdentifiers: [String] = []) {
        guard let sceneID = SolstoneSceneID.matching(windowIdentifier: identifier) else { return }
        let stillHasMatchingWindow = remainingOpenIdentifiers.contains {
            SolstoneSceneID.matching(windowIdentifier: $0) == sceneID
        }
        if !stillHasMatchingWindow {
            openSceneIds.remove(sceneID)
        }
        if sceneID == .journal {
            importSource?.reconcile()
        }
        reevaluateActivationPolicy(debounced: true)
    }

    @discardableResult
    func reconcileVisibleTrackedWindows(visibleIdentifiers: [String]) -> Set<SolstoneSceneID> {
        var restored: Set<SolstoneSceneID> = []
        for identifier in visibleIdentifiers {
            guard let sceneID = SolstoneSceneID.matching(windowIdentifier: identifier) else { continue }
            if openSceneIds.insert(sceneID).inserted {
                restored.insert(sceneID)
            }
        }
        if !restored.isEmpty {
            let restoredString = restored.map(\.rawValue).sorted().joined(separator: ",")
            Logger.general.notice("Reconciled untracked visible window(s) into openSceneIds: [\(restoredString, privacy: .public)]")
        }
        return restored
    }

    func reevaluateActivationPolicy(debounced: Bool = true) {
        activationPolicyWorkItem?.cancel()
        activationPolicyWorkItem = nil

        if debounced {
            scheduleActivationPolicyReevaluation(after: 0.5)
            return
        }

        if !isTerminating {
            reconcileVisibleTrackedWindows(visibleIdentifiers: currentVisibleWindowIdentifiers())
        }
        let now = Date()
        applyPolicy(computeDesiredPolicy(now: now))
        if let delay = launchSuppressionRecheckDelay(now: now) {
            scheduleActivationPolicyReevaluation(after: delay)
        }
    }

    /// A window opened during the launch suppression stays open after it ends, and nothing else
    /// re-reads the policy then, so the app would stay out of the Dock and the app switcher.
    func launchSuppressionRecheckDelay(now: Date) -> TimeInterval? {
        guard now < loginLaunchSuppressionExpires, !openSceneIds.isEmpty else { return nil }
        return loginLaunchSuppressionExpires.timeIntervalSince(now)
    }

    private func scheduleActivationPolicyReevaluation(after delay: TimeInterval) {
        let workItem = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.reevaluateActivationPolicy(debounced: false)
            }
        }
        activationPolicyWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    func computeDesiredPolicy(now: Date = Date()) -> NSApplication.ActivationPolicy {
        if isTerminating {
            return currentPolicy
        }
        if dockMode == .alwaysRegular {
            return .regular
        }
        if dockMode == .alwaysAccessory {
            return .accessory
        }
        if now < loginLaunchSuppressionExpires {
            return .accessory
        }
        return openSceneIds.isEmpty ? .accessory : .regular
    }

    private func applyPolicy(_ policy: NSApplication.ActivationPolicy) {
        if policy == currentPolicy {
            return
        }

        NSApp?.setActivationPolicy(policy)
        currentPolicy = policy

        let name = policy == .regular ? "regular" : "accessory"
        let idsString = self.openSceneIds.map(\.rawValue).sorted().joined(separator: ",")
        Logger.general.info("Activation policy → \(name, privacy: .public) (openScenes=\(self.openSceneIds.count, privacy: .public), ids=[\(idsString, privacy: .public)])")

        if policy == .accessory && dockMode == .auto && Date() >= loginLaunchSuppressionExpires && !isTerminating {
            let hasVisibleTrackedWindow = currentVisibleWindowIdentifiers().contains {
                SolstoneSceneID.matching(windowIdentifier: $0) != nil
            }
            if hasVisibleTrackedWindow {
                Logger.general.warning("Activation policy drift: set to accessory but visible solstone window still in NSApp.windows")
            }
        }
    }

    /// Reloads config when an external process writes journal connection settings to UserDefaults.
    /// Guards against feedback loops: updateConfig() -> save() -> notification -> load() -> same values -> return.
    private func handleExternalDefaultsChange() {
        let fresh = AppConfig.load()

        // React to connection, source-intake and shortcut changes.
        let journalConnectionChanged = fresh.serverURL != config.serverURL ||
            fresh.serverKey != config.serverKey ||
            fresh.observerName != config.observerName ||
            fresh.serviceMode != config.serviceMode ||
            fresh.journalPath != config.journalPath ||
            fresh.syncPaused != config.syncPaused
        // Presence is part of a choice: an explicit default and an absent key
        // have the same effective value but must survive saves differently.
        guard fresh != config else {
            return
        }

        Logger.general.info("External defaults change detected, reloading journal connection config")
        let identityChanged = fresh.serverURL != config.serverURL ||
            fresh.serverKey != config.serverKey ||
            fresh.serviceMode != config.serviceMode ||
            fresh.journalPath != config.journalPath
        if identityChanged {
            clearLastSuccessfulJournalContact()
        }
        updateConfig(fresh)

        if journalConnectionChanged, isPairedIngestReady {
            Task.detached { [uploadCoordinator] in
                await uploadCoordinator?.syncOnStartup()
            }
        }
    }

    private func handleDockModeDefaultsChange() {
        let previous = dockMode
        loadDockModeFromDefaults()
        guard dockMode != previous else { return }
        reevaluateActivationPolicy(debounced: false)
    }

    private func loadDockModeFromDefaults() {
        guard let rawValue = UserDefaults.standard.string(forKey: dockBehaviorDefaultsKey) else {
            dockMode = .auto
            return
        }
        dockMode = DockMode(rawValue: rawValue) ?? .auto
    }

#if SOLSTONE_BROWSER_INTAKE_PREVIEW
    public func configureBrowserIntake(
        owner: BrowserIntakeOwner,
        credentialStore: PairingCredentialStore
    ) async {
        let store = owner.store
        let authority = owner.authority
        let gate = owner.gate
        let planner = owner.planner
        self.browserIntakeOwner = owner
        self.browserIntakeCredentialStore = credentialStore
        if self.browserIntakeStore !== store {
            self.browserPendingDiscard = .init()
            self.browserPendingDiscardCompletion = nil
        }
        self.browserIntakeStore = store
        self.browserIntakeAuthority = authority
        self.browserUploadGate = gate
        self.browserUploadPlanner = planner
        let journalVersion = tunnelLifecycleOwner.journalVersion
        let routeState = tunnelLifecycleOwner.browserIntakeRouteState
        journalVersion.onAboutChanged = { [weak owner, weak journalVersion, routeState] factsAccepted in
            guard let journalVersion else { return }
            let routeEpoch = routeState.aboutEpoch()
            let snapshot = AboutPresentation.nativeSnapshot(journal: journalVersion)
            Task {
                await owner?.updateAboutSnapshot(snapshot, factsAccepted: factsAccepted, routeEpoch: routeEpoch)
            }
        }
        refreshBrowserPendingDiscard()

        owner.bindCredentials(credentialStore)
        await owner.setCarriedPairingAdmissionOpen { [credentialStore] in
            credentialStore.admission(for: credentialStore.currentPairing()) == .ready
        }
        await owner.setCarriedPairingAdmissionCommit { [credentialStore] route, operation in
            try credentialStore.withOrdinaryBrowserAdmission(
                generation: route.pairingGeneration,
                identityDigest: route.identityDigest,
                operation: operation
            ) ?? false
        }
        let routeEpoch = routeState.aboutEpoch()
        let snapshot = AboutPresentation.nativeSnapshot(journal: journalVersion)
        Task {
            await owner.updateAboutSnapshot(
                snapshot,
                factsAccepted: false,
                routeEpoch: routeEpoch
            )
        }
        authority.setPaused(pauseManager.isPaused)
        await owner.setIntakeEnabled(config.isBrowserIntakeEnabled)

        let previousPause = self.pauseManager.onPauseIntake
        self.pauseManager.onPauseIntake = { [weak self, weak authority, weak store] in
            previousPause?()
            authority?.setPaused(true)
            store?.setPaused(true)
            self?.refreshBrowserSiteList()
            if let listener = self?.browserHostListener {
                Task { await listener.refreshSnapshot() }
            }
        }
        let previousResume = self.pauseManager.onResumeIntake
        self.pauseManager.onResumeIntake = { [weak self, weak authority, weak store] in
            previousResume?()
            authority?.setPaused(false)
            store?.setPaused(false)
            self?.refreshBrowserSiteList()
            if let owner = self?.browserIntakeOwner {
                Task { await owner.scheduleDelivery() }
            }
            if let listener = self?.browserHostListener {
                Task { await listener.refreshSnapshot() }
            }
        }

        let lifecycle = capture.captureManager.lifecycleManager
        store.setAway(lifecycle.isAway)
        let previousEligibility = lifecycle.onIntakeEligibilityChanged
        lifecycle.onIntakeEligibilityChanged = { [weak self, weak lifecycle, weak store] in
            previousEligibility?()
            guard let lifecycle else { return }
            store?.setAway(lifecycle.isAway)
            self?.refreshBrowserSiteList()
            if let listener = self?.browserHostListener {
                Task { await listener.refreshSnapshot() }
            }
        }
    }

    public func startBrowserIntake(updateController: UpdateController? = nil) {
        if let updateController {
            lastBrowserUpdateController = updateController
        }
        guard !browserIntakeStartupScheduled, browserIntakeStore == nil,
              let credentialStore, !isTerminating else { return }
        browserIntakeStartupScheduled = true
        browserIntakeStartupState = .starting
        let bundleURL = Bundle.main.bundleURL
        let bridge = AppStateBridgeTarget()
        bridge.state = self
        let routeState = tunnelLifecycleOwner.browserIntakeRouteState
        let routeResolver = Self.makeIngestBaseURLResolver(target: bridge)
        let generation = appQuitCoordinator.preparationGeneration
        let effectiveUpdateController = updateController ?? lastBrowserUpdateController
        let updateGate = BrowserHostUpdateGate {
            effectiveUpdateController?.checkForUpdates()
        }
        let snapshot = browserHostSnapshot
        let state = self
        let totals = sourceTotals
        let tracker = transferActivity
        let initialIntakeEnabled = config.isBrowserIntakeEnabled
        Task.detached(priority: .utility) { [weak state, credentialStore, bridge, tracker] in
            guard let vendorURL = BrowserContractProjection.vendorRootURL(bundleURL: bundleURL),
                  let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
                Logger.storage.error("Browser intake left off: contract or spool path unavailable")
                await MainActor.run {
                    state?.browserIntakeStartupState = .failed
                    state?.browserIntakeStartupScheduled = false
                }
                return
            }
            let projection: BrowserContractProjection
            do {
                projection = try BrowserContractProjection(rootURL: vendorURL)
            } catch {
                Logger.storage.error("Browser intake left off: contract projection failed")
                await MainActor.run {
                    state?.browserIntakeStartupState = .failed
                    state?.browserIntakeStartupScheduled = false
                }
                return
            }
            let pairing: StoredPairing?
            do {
                pairing = try credentialStore.currentPairing() ?? credentialStore.load()
            } catch {
                pairing = nil
                Logger.storage.error("Browser intake credential load failed")
            }
            let owner: BrowserIntakeOwner
            do {
                owner = try BrowserIntakeOwner.start(
                    spoolRoot: appSupport.appendingPathComponent("Solstone/browser-intake"),
                    projection: projection,
                    credentialSnapshot: BrowserCredentialSnapshot(identityToken: pairing.map { PairingCredentialStore.identityToken(for: $0) }),
                    transport: UploadClient(transferActivity: tracker),
                    routeResolver: routeResolver,
                    syncPaused: { [bridge] in await MainActor.run { bridge.state?.config.syncPaused ?? false } },
                    routeState: routeState,
                    journalFingerprint: { [bridge] in
                        await MainActor.run {
                            guard case .identified(let fingerprint) = bridge.state?.currentJournalIdentity() else { return nil }
                            return fingerprint
                        }
                    },
                    reportProvenDelivery: { [bridge] captured in
                        await MainActor.run {
                            bridge.state?.uploadCoordinator.noteBrowserDelivery(captured: captured)
                        }
                    },
                    sourceTotals: totals,
                    intakeEnabled: initialIntakeEnabled
                )
            } catch {
                Logger.storage.error("Browser intake left off: spool unavailable")
                await MainActor.run {
                    state?.browserIntakeStartupState = .failed
                    state?.browserIntakeStartupScheduled = false
                }
                return
            }

            guard let state, await MainActor.run(body: { !state.isTerminating && state.appQuitCoordinator.preparationGeneration == generation }) else {
                await owner.stopAndDrain()
                await MainActor.run {
                    state?.browserIntakeStartupState = .idle
                    state?.browserIntakeStartupScheduled = false
                }
                return
            }
            await MainActor.run { state.browserIntakeRouteState = routeState }
            await state.configureBrowserIntake(owner: owner, credentialStore: credentialStore)
            guard await MainActor.run(body: { !state.isTerminating && state.appQuitCoordinator.preparationGeneration == generation }) else {
                await owner.stopAndDrain()
                await MainActor.run {
                    state.browserIntakeStartupState = .idle
                    state.browserIntakeStartupScheduled = false
                }
                return
            }
            let currentEnabled = await MainActor.run { state.config.isBrowserIntakeEnabled }
            await owner.setIntakeEnabled(currentEnabled)
            await owner.start()

            let helperURL = bundleURL.appendingPathComponent("Contents/MacOS/solstone-browser-host")
            let registration = BrowserHostRegistration(contractRoot: projection.rootURL, helperURL: helperURL)
            if NativeHostMode.enabledModes.contains(.development) {
                _ = registration.repair(mode: .development)
            }
            let registrationReport = registration.repair(mode: .production)
            let listener = BrowserHostListener(
                limits: BrowserHostLimits(projection: projection),
                snapshot: snapshot,
                updateGate: updateGate
            )
            await MainActor.run {
                guard !state.isTerminating, state.appQuitCoordinator.preparationGeneration == generation else { return }
                state.browserHostListener = listener
                state.observeBrowserSiteList()
            }
            await listener.setSiteRuleHandler { [weak state] host, out in
                await MainActor.run { state?.applyBrowserSiteRule(host: host, out: out) }
            }
            guard await MainActor.run(body: { !state.isTerminating && state.appQuitCoordinator.preparationGeneration == generation }) else {
                await owner.stopAndDrain()
                await MainActor.run {
                    state.browserIntakeStartupState = .idle
                    state.browserIntakeStartupScheduled = false
                }
                return
            }
            await listener.start(
                rootURL: NativeHostPaths.hostDirectory(),
                owner: owner,
                projection: projection,
                registration: registrationReport,
                generation: generation,
                modes: NativeHostMode.enabledModes
            )
            SafariExtensionBridge.shared.start()
            await MainActor.run {
                state.browserIntakeStartupState = .started
            }
        }
    }

    func retryBrowserIntake() {
        if browserIntakeStartupState == .starting {
            return
        }
        if browserIntakeStore == nil || browserIntakeStartupState == .failed {
            browserIntakeStartupScheduled = false
            startBrowserIntake(updateController: lastBrowserUpdateController)
            return
        }
        if browserHostSnapshot.value.listener != .available {
            beginBrowserRepair()
            return
        }
        Task { await browserHostListener?.refreshSnapshot() }
    }

    public func stopBrowserIntake() {
        safariExtensionHealth.stop()
        browserIntakeOwner?.stop()
    }
#endif

    @ObservationIgnored private var reconnectingCompletion = false

    internal func recoverAfterFailedUpdaterInstall() async {
        guard appQuitCoordinator.canRecoverUpdaterInstall, !reconnectingCompletion else { return }
        let prepared = appQuitCoordinator.preparationGeneration
        // Idle permission polling can start capture as soon as termination clears.
        if automaticObservationPipelineEnabled {
            reconnectingCompletion = true
            await connectSegmentCompletion()
            reconnectingCompletion = false
            guard appQuitCoordinator.preparationGeneration == prepared,
                  appQuitCoordinator.canRecoverUpdaterInstall else {
                await terminationDrainer.setOnSegmentComplete(nil)
                return
            }
        }

        appQuitCoordinator.resetAfterFailedUpdaterInstall()
        let generation = prepared &+ 1
        guard recoveryIsCurrent(generation) else { return }
        for (directory, reconciliation) in updateCompletions {
            segmentFinished(directory, reconciliation)
        }
        updateCompletions.removeAll()
        if folderSourceClient != nil { startSessionWorker() }
        terminalSource?.start()
        async let obsidian: Void = restartSource(generation) {
            await self.obsidianSource?.resumeAfterFailedUpdate { self.recoveryIsCurrent(generation) }
        }
        async let folders: Void = restartSource(generation) { await self.folderSource?.start() }
        async let screenshots: Void = restartSource(generation) { await self.screenshotSource?.start() }
        async let photos: Void = restartSource(generation) { await self.photosSource?.start() }
        async let imports: Void = restartSource(generation) {
            await self.importSource?.resumeAfterFailedUpdate { self.recoveryIsCurrent(generation) }
        }
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
        await recoverBrowserIntake(generation)
#endif
        _ = await (obsidian, folders, screenshots, photos, imports)
    }

    private func recoveryIsCurrent(_ generation: Int) -> Bool {
        !isTerminating && appQuitCoordinator.preparationGeneration == generation
    }

    private func restartSource(_ generation: Int, start: @MainActor () async -> Void) async {
        guard recoveryIsCurrent(generation) else { return }
        await start()
    }

#if SOLSTONE_BROWSER_INTAKE_PREVIEW
    private func recoverBrowserIntake(_ recoveryGeneration: Int) async {
        browserRepair.lifecycleGeneration += 1
        let revision = browserRepairValidity.value
        let validity = browserRepairValidity
        let current: @Sendable () -> Bool = { validity.matches(revision) }
        guard !isTerminating, let owner = browserIntakeOwner, let credentials = browserIntakeCredentialStore else { return }
        do {
            let pairing = try credentials.load()
            await owner.resumeAfterFailedUpdate(
                credentialSnapshot: BrowserCredentialSnapshot(identityToken: pairing.map { PairingCredentialStore.identityToken(for: $0) }),
                isCurrent: current
            )
            guard recoveryIsCurrent(recoveryGeneration), current() else { return }
            await browserHostListener?.resumeAfterFailedUpdaterInstall(generation: recoveryGeneration, isCurrent: current)
        } catch {
            Logger.storage.error("Browser intake update recovery failed: \(error.localizedDescription, privacy: .public)")
        }
    }
#endif
}
