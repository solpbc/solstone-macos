// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import AppKit
import JournalMarkKit
import Observation
import SolstoneCore
import SolstoneSPL
import os

private let splOwnerLog = Logger(subsystem: SolstoneLogSubsystem.observerSPL, category: "owner")

enum TunnelLifecycleState: Sendable, Equatable {
    case disconnected
    case connecting
    case connected(localPort: Int, via: TunnelConnectionRoute)
    case error(TunnelLifecycleError)
}

enum TunnelLifecycleError: Error, Sendable, Equatable {
    case revoked
    /// The journal kept refusing this device until the tunnel stopped dialling
    /// its credential. Presented like `.revoked`, but the pairing is kept: only
    /// a new pairing ends the stop.
    case refusalsExhausted
    case loopbackUnavailable
    case keychainUnavailable
    case notEntitled
}

enum JournalConnectionFailureCause: Sendable, Equatable {
    case noRoute
    case revoked
    case notEntitled
    case keychainUnavailable
    case loopbackUnavailable
    case unreachable(String?)
    case mismatch
    case notServing
}

struct JournalConnectionVerdict: Sendable, Equatable {
    let severity: StatusDotSeverity
    let message: String
    let caption: String?
    let axToken: String
    let failureCause: JournalConnectionFailureCause?

    static let neutral = JournalConnectionVerdict(
        severity: .calm,
        message: MacStrings.macos_desktop_shared_app_notpaired(),
        caption: nil,
        axToken: PairingConnectionAXState.disconnected.axToken,
        failureCause: nil
    )
}

enum PairingRelayAccessStatus: Sendable, Equatable {
    case noPairing
    case available
    case unavailable
}

struct TunnelDeviceTokenRefreshing: Sendable {
    let refreshIfNeeded: @Sendable (StoredPairing, Date) async -> TunnelTokenRefreshOutcome
    let refreshNow: @Sendable (StoredPairing, Date) async -> TunnelTokenRefreshOutcome

    init(
        refreshIfNeeded: @escaping @Sendable (StoredPairing, Date) async -> DeviceTokenRefreshResult,
        refreshNow: @escaping @Sendable (StoredPairing) async -> DeviceTokenRefreshResult
    ) {
        self.refreshIfNeeded = { pairing, now in
            TunnelTokenRefreshOutcome(from: await refreshIfNeeded(pairing, now))
        }
        self.refreshNow = { pairing, _ in
            TunnelTokenRefreshOutcome(from: await refreshNow(pairing))
        }
    }

    static func withOutcomes(
        refreshIfNeeded: @escaping @Sendable (StoredPairing, Date) async -> TunnelTokenRefreshOutcome,
        refreshNow: @escaping @Sendable (StoredPairing, Date) async -> TunnelTokenRefreshOutcome
    ) -> TunnelDeviceTokenRefreshing {
        TunnelDeviceTokenRefreshing(
            outcomeRefreshIfNeeded: refreshIfNeeded,
            outcomeRefreshNow: refreshNow
        )
    }

    private init(
        outcomeRefreshIfNeeded: @escaping @Sendable (StoredPairing, Date) async -> TunnelTokenRefreshOutcome,
        outcomeRefreshNow: @escaping @Sendable (StoredPairing, Date) async -> TunnelTokenRefreshOutcome
    ) {
        self.refreshIfNeeded = outcomeRefreshIfNeeded
        self.refreshNow = outcomeRefreshNow
    }

    static func live(clientInfo _: SPLClientInfo = SPLRuntime.clientInfo) -> TunnelDeviceTokenRefreshing {
        let refresher = MacRelayTokenRefresher()
        return .withOutcomes(
            refreshIfNeeded: { pairing, now in
                await refresher.refreshIfNeeded(pairing: pairing, now: now)
            },
            refreshNow: { pairing, now in
                await refresher.refreshNow(pairing: pairing, now: now)
            }
        )
    }
}

@MainActor
private final class RelayOutcomeTarget {
    weak var owner: TunnelLifecycleOwner?
}

func tunnelIdentityBase(localPort: Int?) -> String? {
    guard let port = localPort, port > 0, port != 5015 else {
        return nil
    }
    return "http://127.0.0.1:\(port)"
}

func tunnelIdentityBase(state: TunnelLifecycleState) -> String? {
    guard case .connected(let localPort, _) = state else {
        return nil
    }
    return tunnelIdentityBase(localPort: localPort)
}

@MainActor
@Observable
final class TunnelLifecycleOwner {
    /// How often the carrier's inbound counter is read. Reading it sends nothing:
    /// the keepalive answers every couple of seconds (about twice a minute while
    /// it rests), and every inbound byte counts as hearing the journal.
    static let livenessSampleInterval: Duration = .seconds(1)
    static let restingLivenessSampleInterval: Duration = .seconds(5)
    /// The reading may come this much late, so it can share a wakeup with other work.
    nonisolated static let livenessSampleTolerance: Duration = .milliseconds(250)
    /// After this much silence the journal is asked directly, over the open tunnel.
    nonisolated static let probeAfterSilence: TimeInterval = 3
    /// The same while the keepalive rests: one resting ping interval, and room for
    /// its answer to be late and to be read.
    nonisolated static let restingProbeAfterSilence: TimeInterval = 35
    /// One such check may take this long. Silence, then one slow check, fits inside
    /// the presenter's lease at either cadence: active 3 s + 1 s + 6 s = 10 s,
    /// resting 35 s + 5 s + 6 s = 46 s.
    static let probeTimeout: Duration = .seconds(6)
    private static let loopbackRetryDelays: [Duration] = [.milliseconds(100), .milliseconds(300)]
    private static let establishmentRetryDelays: [Duration] = [.seconds(1), .seconds(5), .seconds(10), .seconds(30)]

    let journalVersion = JournalVersionMetadata()
    internal(set) var state: TunnelLifecycleState = .disconnected {
        didSet {
            handleStateTransition(old: oldValue, new: state)
        }
    }
    /// What every surface shows about the connection. Derived only by `presenter`.
    private(set) var presentedConnection: PresentedJournalConnection = .connecting
    private(set) var hasPersistedPairing = false
    private(set) var carriedPairingAdmission: CarriedPairingAdmission = .ready
    private(set) var supervisorAttemptState: TunnelSupervisorAttemptState = .idle
    private(set) var proxyStartAttemptID: UInt64? = nil
    var isProxyStarting: Bool { proxyStartAttemptID == transportAttemptID }
    private(set) var isBackingOff = false
    private(set) var connectionVerdict: JournalConnectionVerdict = .neutral
    private let recorder: DiagnosticEvidenceRecorder
    private(set) var isTunnelManaged = false
    #if SOLSTONE_SPL2
    private(set) var cachedKeyedPhase: KeyedPairingPhase?
    private(set) var verifiedRemovalNotice = false
    #endif

    var pairingEnded: Bool {
        #if SOLSTONE_SPL2
        if verifiedRemovalNotice { return true }
        #endif
        return state == .error(.revoked)
    }
    private(set) var isPairedHome = false
    private(set) var ordinaryRouteRevoked = false
    private(set) var relayAccessStatus: PairingRelayAccessStatus = .noPairing
    private(set) var liveRelayEligible: Bool = true
    private(set) var relayAwaitingHomeRenewal: Bool = false
    /// The journal addresses dialed in the current connection cycle, distinct
    /// and in dial order. A `.connecting` plan is not a dial, and the relay is
    /// never listed.
    private(set) var triedAddresses: [String] = []
    private(set) var connectedThrough: JournalConnectedThrough?
    /// The direct address the current connection came through; nil through the relay.
    private var connectedDirectEndpoint: LocalEndpoint?
    private let addressSession: URLSession
    private(set) var pendingDurableClear: (pairingGen: UInt64, accessGen: UInt64)?
    private(set) var transportAttemptID: UInt64 = 0
    private(set) var transportIncarnation: UInt64 = 0
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
    nonisolated let browserIntakeRouteState = BrowserIntakeRouteState()
    private var browserInstalledIdentity: (digest: String, generation: UInt64)?

    private func publishBrowserRoute(for state: TunnelLifecycleState) {
        guard case .connected(let port, _) = state, establishedLoopbackPort == port,
              transport != nil, let identity = browserInstalledIdentity,
              credentialStore.admission(for: currentStoredPairing()) == .ready else {
            browserIntakeRouteState.update(nil)
            return
        }
        let credentials = credentialStore
        browserIntakeRouteState.update(BrowserIntakeRouteCapability(
            serverURL: "http://127.0.0.1:\(port)",
            identityDigest: identity.digest,
            pairingGeneration: identity.generation,
            transportIncarnation: transportIncarnation,
            credentialIsCurrent: { credentials.matchesBrowserPairing(generation: identity.generation, identityDigest: identity.digest) }
        ))
    }
#endif


    private var selfRetiringPairingGeneration: UInt64? = nil
    private var isSelfRetiring = false
    private var isIntentionallyRetiring = false
    private var rejectedAttemptIDs: Set<UInt64> = []
    private var coalescedReconnectInFlight = false
    private var retainedCandidate: (any TunnelTransporting)?
    private var inFlightEstablishmentBackoffTask: Task<Void, any Error>?
    private var inFlightConnectTask: Task<TunnelTransportConnection, any Error>?

    var localPort: Int? {
        guard case .connected(let localPort, _) = state else {
            return nil
        }
        return localPort
    }

    // Populated by the tunnel's ordinary credential load. Rendering source facts must
    // never cause a credential read.
    private(set) var sourcePairingRevision: String?
    private var sourcePairingGeneration: UInt64?
    private var installedSourceGeneration: UInt64?

    var currentSourcePairing: String? {
        guard sourcePairingGeneration == credentialStore.pairingGeneration else { return nil }
        return sourcePairingRevision
    }

    var sourcePort: Int? {
        guard let port = localPort, establishedLoopbackPort == port,
              installedSourceGeneration == credentialStore.pairingGeneration else { return nil }
        return port
    }
    private(set) var sourcePairingAbsent = false

    var cachedPairingIdentity: TunnelPairingIdentity? {
        guard case .loaded(let pairing) = cachedPairingOutcome else {
            return nil
        }
        return TunnelPairingIdentity(
            instanceID: pairing.instanceID,
            fingerprint: pairing.fingerprint
        )
    }

    /// The journal the stored pairing reaches, as the mark confirmation names it.
    var cachedJournalMarkIdentity: String? {
        if cachedPairingOutcome == nil {
            _ = loadPairingCached()
        }
        return cachedJournalMarkIdentityValue
    }

    /// Whether the cached stored pairing's id matches its CA chain's journal id.
    /// Defaults to `true` when no pairing is loaded so legacy grandfathering matches
    /// `currentStoredPairing().map(pairingIsBoundToItsCA) ?? true`.
    var cachedPairingIsBoundToCA: Bool {
        if cachedPairingOutcome == nil {
            _ = loadPairingCached()
        }
        return cachedPairingBoundToCAValue
    }

    /// The cached stored pairing's revision hash, derived once per cached load.
    var cachedPairingRevision: String? {
        if cachedPairingOutcome == nil {
            _ = loadPairingCached()
        }
        return cachedPairingRevisionValue
    }

    /// The stored pairing's journal instance, for checking that a fetched mark is its own.
    var storedPairingInstanceID: String? {
        guard case .loaded(let pairing) = loadPairingCached() else {
            return nil
        }
        return pairing.instanceID
    }

    /// The stored pairing's journal addresses, in the order it holds them.
    var pairedAddresses: [String] {
        guard case .loaded(let pairing) = cachedPairingOutcome else {
            return []
        }
        return JournalAddressText.distinct(pairing.localEndpoints.map(JournalAddressText.format))
    }

    /// The relay's host when a connection attempt would actually dial it.
    var dialableRelayHost: String? {
        guard case .loaded(let pairing) = cachedPairingOutcome else {
            return nil
        }
        #if SOLSTONE_SPL2
        if let keyed = pairing.keyed {
            guard keyed.isRelay, let url = URL(string: pairing.relayEndpoint) else {
                return nil
            }
            return JournalAddressText.relayHost(url)
        }
        #endif
        for candidate in configuredCandidates(for: pairing) {
            if case .relay(let endpoint, _, _) = candidate {
                return JournalAddressText.relayHost(endpoint)
            }
        }
        return nil
    }

    var sameMachineStoredPairingState: SameMachineStoredPairingState {
        switch loadPairingCached() {
        case .loaded(let pairing):
            return Self.isHomePairing(pairing) ? .pairedHome : .differentHomeHeld
        case .absent:
            return .noneHeld
        case .failed:
            return .unavailable
        }
    }

    var pairingIdentityRead: PairingIdentityRead {
        switch loadPairingCached() {
        case .loaded(let pairing):
            return .found(TunnelPairingIdentity(
                instanceID: pairing.instanceID,
                fingerprint: pairing.fingerprint
            ))
        case .absent:
            return .absent
        case .failed:
            return .failed
        }
    }

    /// Published to the Settings service view. Never read into the connection's own state.
    let unknownJournals: UnknownJournalNotices

    @ObservationIgnored
    private var sightingObservations: [ObjectIdentifier: (token: UUID, task: Task<Void, Never>)] = [:]
    @ObservationIgnored
    let credentialStore: PairingCredentialStore
    @ObservationIgnored
    private let loadPairing: @Sendable () throws -> StoredPairing?
    @ObservationIgnored
    private let tokenRefresher: TunnelDeviceTokenRefreshing
    @ObservationIgnored
    private let makeTransport: @MainActor @Sendable () -> any TunnelTransporting
    /// How long the retirement control connection may take to reach the journal
    /// and hear its answer before the owner's unpair or switch proceeds locally.
    private let retirementControlBudget: Duration
    @ObservationIgnored
    private let pathMonitor: PathMonitor
    /// Called on the main actor when the network path changes after the first reading.
    @ObservationIgnored var onNetworkPathChange: (@MainActor () -> Void)?
    @ObservationIgnored
    private let probe: @Sendable (Int, Duration) async -> Bool
    @ObservationIgnored
    private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored
    private let now: @Sendable () -> Date

    @ObservationIgnored
    let clientSelfSequencer: JournalClientSelfSequencer
    @ObservationIgnored
    let relayAccessSequencer: JournalRelayAccessSequencer
    @ObservationIgnored
    private let relayOutcomeTarget: RelayOutcomeTarget

    @ObservationIgnored
    private var transport: (any TunnelTransporting)?
    @ObservationIgnored
    private var startTask: Task<Void, Never>?
    @ObservationIgnored
    private var stateObservationTask: Task<Void, Never>?
    @ObservationIgnored
    private var modeObservationTask: Task<Void, Never>?
    @ObservationIgnored
    private var attemptObservationTask: Task<Void, Never>?
    @ObservationIgnored
    private var probeTask: Task<Void, Never>?
    @ObservationIgnored
    private var livenessSleepTask: Task<Void, any Error>?
    @ObservationIgnored
    private var livenessSleepWoken = false
    @ObservationIgnored
    private var authRefreshTask: Task<Void, Never>?
    @ObservationIgnored
    private var authRefreshGeneration = 0
    @ObservationIgnored
    private var pendingReactiveRefresh = false
    @ObservationIgnored
    private var homeRenewalRedialTask: Task<Void, Never>?
    @ObservationIgnored
    private var homeRenewalRedialGeneration: UInt64 = 0
    @ObservationIgnored
    private var didWakeObserver: NSObjectProtocol?
    @ObservationIgnored
    private var screenUnlockedObserver: NSObjectProtocol?
    @ObservationIgnored
    private let unlockNotificationCenter: NotificationCenter
    @ObservationIgnored
    private let unlockNotificationName: Notification.Name
    @ObservationIgnored
    private var screenLockedObserver: NSObjectProtocol?
    @ObservationIgnored
    private let lockNotificationName: Notification.Name
    @ObservationIgnored
    private var establishedLoopbackPort: Int?
    /// The pairing the installed transport was built from, and whether its
    /// candidates could include the relay. A relay-access answer is compared
    /// against this, not the store.
    @ObservationIgnored
    private var installedPairing: StoredPairing?
    @ObservationIgnored
    private var installedRelayEligible = false
    @ObservationIgnored
    private var establishmentInFlight = false
    @ObservationIgnored
    private var currentPathSignature: NetworkPathSignature?
    @ObservationIgnored
    private var optionalBurstID: UInt64 = 0
    @ObservationIgnored
    private var publishingOptionalBurstID: UInt64?
    @ObservationIgnored
    private var running = false
    @ObservationIgnored
    private var cachedPairingOutcome: PairingLoadOutcome?
    @ObservationIgnored
    private var cachedJournalMarkIdentityValue: String?
    @ObservationIgnored
    private var cachedPairingBoundToCAValue: Bool = true
    @ObservationIgnored
    private var cachedPairingRevisionValue: String?
    @ObservationIgnored
    private var probeGeneration: UInt64 = 0
    @ObservationIgnored
    private let livenessSleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored
    private var presenter: JournalConnectionPresenter
    /// When the journal was last heard over the installed connection. Cleared
    /// whenever that connection stops being the live route.
    @ObservationIgnored
    private var lastHeardAt: Date? {
        didSet {
            silenceBeforeAsking = keepaliveResting ? Self.restingProbeAfterSilence : Self.probeAfterSilence
        }
    }
    /// Whether the screen is locked. Follows the lock and unlock notices, so a launch
    /// behind a locked screen keeps the usual cadence until the next lock.
    @ObservationIgnored
    private var screenLocked = false
    /// The keepalive rests while the screen is locked and no request is in flight.
    @ObservationIgnored
    private var keepaliveResting = false
    /// How long the journal may go unheard, counted from `lastHeardAt`, before it is
    /// asked directly. Follows the keepalive cadence, so resting pings that are
    /// answered are never mistaken for silence.
    @ObservationIgnored
    private var silenceBeforeAsking: TimeInterval = TunnelLifecycleOwner.probeAfterSilence
    @ObservationIgnored
    private var networkAvailable = true
    @ObservationIgnored
    private var presentationTask: Task<Void, Never>?
    @ObservationIgnored
    private var livenessProbeGeneration: UInt64?

    init(
        keychainStore: any PairingStoring = SPLPairingKeychain.store(),
        credentialStore: PairingCredentialStore? = nil,
        loadPairing: (@Sendable () throws -> StoredPairing?)? = nil,
        clientInfo: SPLClientInfo = SPLRuntime.clientInfo,
        tokenRefresher: TunnelDeviceTokenRefreshing? = nil,
        makeTransport: (@MainActor @Sendable () -> any TunnelTransporting)? = nil,
        onPeerStreamReset: PeerStreamResetObserver? = nil,
        recorder: DiagnosticEvidenceRecorder = .dormant,
        pathMonitoringSource: (any PathMonitoringSource)? = nil,
        probe: @escaping @Sendable (Int, Duration) async -> Bool = TunnelLifecycleOwner.httpStatusProbe(localPort:timeout:),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        livenessSleep: @escaping @Sendable (Duration) async throws -> Void = {
            try await Task.sleep(for: $0, tolerance: TunnelLifecycleOwner.livenessSampleTolerance)
        },
        now: @escaping @Sendable () -> Date = { Date() },
        clientSelfSequencer: JournalClientSelfSequencer? = nil,
        relayAccessSequencer: JournalRelayAccessSequencer? = nil,
        loopbackSession: URLSession? = nil,
        optionalJobDeadline: Duration = .seconds(15),
        retirementControlBudget: Duration = .seconds(20),
        unlockNotificationCenter: NotificationCenter = DistributedNotificationCenter.default(),
        unlockNotificationName: Notification.Name = Notification.Name("com.apple.screenIsUnlocked"),
        lockNotificationName: Notification.Name = Notification.Name("com.apple.screenIsLocked"),
        unknownJournals: UnknownJournalNotices? = nil
    ) {
        let store = credentialStore ?? PairingCredentialStore(store: keychainStore)
        self.credentialStore = store
        self.unknownJournals = unknownJournals ?? UnknownJournalNotices()
        self.recorder = recorder
        self.loadPairing = loadPairing ?? { try store.load() }
        self.tokenRefresher = tokenRefresher ?? .live(clientInfo: clientInfo)
        self.makeTransport = makeTransport ?? {
            #if SOLSTONE_SPL2
            SPLTunnelTransport(clientInfo: clientInfo, keyedSlot: store.keyedSlot, onPeerStreamReset: onPeerStreamReset)
            #else
            SPLTunnelTransport(clientInfo: clientInfo, onPeerStreamReset: onPeerStreamReset)
            #endif
        }
        self.pathMonitor = pathMonitoringSource.map { PathMonitor(source: $0) } ?? PathMonitor()
        self.probe = probe
        self.retirementControlBudget = retirementControlBudget
        self.sleep = sleep
        self.livenessSleep = livenessSleep
        self.now = now
        self.presenter = JournalConnectionPresenter(now: now())
        self.unlockNotificationCenter = unlockNotificationCenter
        self.unlockNotificationName = unlockNotificationName
        self.lockNotificationName = lockNotificationName

        let session = loopbackSession ?? BoundedLoopbackClient.sharedSession
        self.addressSession = session
        let jv = self.journalVersion
        self.clientSelfSequencer = clientSelfSequencer ?? JournalClientSelfSequencer(
            session: session,
            deadline: optionalJobDeadline,
            onJournalMetadataUpdated: { identity, gen, version, name, preserveName, deadline, fence in
                await Task { @MainActor in
                    fence.withCurrent {
                        guard ContinuousClock.now < deadline else { return }
                        let result = jv.applyDirectly(identity: identity, generation: gen, version: version, name: name, markCurrent: true, preserveName: preserveName)
                        if case .mismatch? = result {
                            Logger.journal.error("journal about failed reason=mismatch")
                        }
                    }
                }.value
            },
            onJournalAboutUpdated: { target, resource, deadline in
                await Task { @MainActor in
                    guard ContinuousClock.now < deadline else { return "stale" }
                    switch jv.receiveAbout(resource, identity: target.identity, generation: target.metadataGeneration) {
                    case .accepted, .pending:
                        return nil
                    case .mismatch:
                        return "mismatch"
                    case .stale:
                        return "stale"
                    }
                }.value
            }
        )

        let target = RelayOutcomeTarget()
        self.relayOutcomeTarget = target
        if let relayAccessSequencer {
            self.relayAccessSequencer = relayAccessSequencer
        } else {
            self.relayAccessSequencer = JournalRelayAccessSequencer(
                credentialStore: store,
                session: session,
                deadline: optionalJobDeadline,
                now: now,
                onOutcome: { [weak target] outcome in
                    await Task { @MainActor in
                        await target?.owner?.handleRelayAccessOutcome(outcome)
                    }.value
                }
            )
        }
        target.owner = self

        #if SOLSTONE_SPL2
        store.keyedSlot?.observeVerifiedRevocation { [weak self] in
            Task { @MainActor in await self?.handleVerifiedKeyedRemoval() }
        }
        #endif
        refreshTunnelManagedFromStoredPairing()
    }

    /// A dormant owner for snapshots and previews. It never opens a keychain:
    /// credential state lives in memory, seeded from the supplied pairing.
    static func dormantForSnapshot(
        keychainStore: (any PairingStoring)? = nil,
        credentialStore: PairingCredentialStore? = nil,
        loadPairing: @escaping @Sendable () throws -> StoredPairing? = { nil }
    ) -> TunnelLifecycleOwner {
        let store = keychainStore ?? InMemoryPairingStore(pairing: (try? loadPairing()) ?? nil)
        return TunnelLifecycleOwner(
            keychainStore: store,
            credentialStore: credentialStore,
            loadPairing: loadPairing,
            pathMonitoringSource: NoopPathMonitoringSource()
        )
    }

    func start() {
        guard !running else {
            return
        }
        running = true
        clearHomeRenewalParking()
        presenter = JournalConnectionPresenter(now: now())
        screenLocked = false
        keepaliveResting = false
        lastHeardAt = nil
        refreshTunnelManagedFromStoredPairing()
        state = .disconnected
        installWakeUnlockObservers()
        startPathMonitor()
        startTask = Task { @MainActor [weak self] in
            await self?.connectFromStoredPairing()
        }
    }

    func stop() async {
        running = false
        unknownJournals.clearAll()
        transportAttemptID &+= 1
        let stoppingAttempt = transportAttemptID
        removeWakeUnlockObservers()
        startTask?.cancel()
        startTask = nil
        clearHomeRenewalParking()
        cancelReactiveTokenRefresh()
        pathMonitor.stop()
        currentPathSignature = nil
        networkAvailable = true
        presentationTask?.cancel()
        presentationTask = nil
        await clientSelfSequencer.cancel()
        await relayAccessSequencer.cancel()
        guard !running, transportAttemptID == stoppingAttempt else { return }
        await disconnectCurrentTransport()
        guard !running, transportAttemptID == stoppingAttempt else { return }
        state = .disconnected
    }

    func beginProxyStart(attempt: UInt64) {
        guard attempt == transportAttemptID else { return }
        proxyStartAttemptID = attempt
        updateConnectionVerdict()
    }

    func endProxyStart(attempt: UInt64) {
        guard proxyStartAttemptID == attempt else { return }
        proxyStartAttemptID = nil
        updateConnectionVerdict()
    }

    func reevaluatePairing() async {
        transportAttemptID &+= 1
        journalVersion.clear()
        triedAddresses = []
        connectedThrough = nil
        connectedDirectEndpoint = nil
        invalidatePairingCache()
        liveRelayEligible = true
        clearHomeRenewalParking()
        pendingDurableClear = nil
        refreshTunnelManagedFromStoredPairing()
        switch loadPairingCached() {
        case .loaded(let pairing): unknownJournals.pairingChanged(to: pairing)
        case .absent: unknownJournals.pairingChanged(to: nil)
        case .failed: break
        }
        guard running else {
            return
        }

        let previous = startTask
        previous?.cancel()
        cancelReactiveTokenRefresh()
        startTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.clientSelfSequencer.cancel()
            await self.relayAccessSequencer.cancel()
            let attempt = self.transportAttemptID
            // Retire the old transport before waiting on the old start task. An
            // attempt still dialing the old pairing keeps retrying until its
            // transport is disconnected; cancelling the task alone does not end it.
            await self.disconnectCurrentTransport()
            await previous?.value
            guard self.running, !Task.isCancelled, self.transportAttemptID == attempt else { return }
            await self.connectFromStoredPairing()
        }
    }

    public func requestCoalescedReconnect() async {
        if let pairing = currentStoredPairing(), credentialStore.admission(for: pairing) != .ready {
            transportAttemptID &+= 1
            let attempt = transportAttemptID
            let previous = startTask
            previous?.cancel()
            cancelReactiveTokenRefresh()
            startTask = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.disconnectCurrentTransport()
                await previous?.value
                guard self.running, self.transportAttemptID == attempt else { return }
                await self.connectFromStoredPairing()
            }
            return
        }
        if let transport {
            recorder.enqueue(.tunnelReconnectManual)
            await transport.requestReconnect()
            return
        }

        guard running else { return }
        guard !coalescedReconnectInFlight else { return }
        recorder.enqueue(.tunnelReconnectManual)
        coalescedReconnectInFlight = true

        if relayAwaitingHomeRenewal {
            scheduleHomeRenewalDirectRedial(forCoalescedReconnect: true)
            return
        }

        if establishmentInFlight {
            if inFlightEstablishmentBackoffTask != nil {
                inFlightEstablishmentBackoffTask?.cancel()
                inFlightEstablishmentBackoffTask = nil
            } else if inFlightConnectTask != nil {
                let candidate = retainedCandidate
                retainedCandidate = nil
                rejectedAttemptIDs.insert(transportAttemptID)
                transportAttemptID &+= 1
                inFlightConnectTask?.cancel()
                Task { @MainActor in
                    await candidate?.disconnect()
                }
            }
        } else {
            startTask = Task { @MainActor [weak self] in
                await self?.connect()
            }
        }
    }

    public func beginSelfRetirement(pairingGeneration: UInt64) {
        selfRetiringPairingGeneration = pairingGeneration
        isSelfRetiring = true
    }

    public func endSelfRetirement() {
        selfRetiringPairingGeneration = nil
        isSelfRetiring = false
    }

    func fenceOrdinaryTraffic(
        for pairing: StoredPairing,
        revokeOtherOrdinaryWork: @escaping @MainActor @Sendable () async -> Void = {}
    ) async {
        beginOrdinaryTrafficFence(for: pairing)
        await revokeOtherOrdinaryWork()
        await completeOrdinaryTrafficFence()
    }

    /// Revokes every ordinary route synchronously at the durable invalidation
    /// boundary. Call this before any asynchronous cancellation or teardown.
    func beginOrdinaryTrafficFence(for pairing: StoredPairing) {
        ordinaryRouteRevoked = true
        beginSelfRetirement(pairingGeneration: credentialStore.currentGenerations().pairingGeneration)
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
        browserIntakeRouteState.update(nil)
#endif
        transportAttemptID &+= 1
        startTask?.cancel()
        startTask = nil
        clearHomeRenewalParking()
        cancelReactiveTokenRefresh()
        stopProbe()
        state = .disconnected
    }

    func completeOrdinaryTrafficFence() async {
        await disconnectCurrentTransport()
        await clientSelfSequencer.cancel()
        await relayAccessSequencer.cancel()
    }

    func retireInvalidatedPairing(_ pairing: StoredPairing, operationID: String) async -> Bool {
        let identity = PairingCredentialRevision(from: pairing)
        guard let record = try? credentialStore.carriedPairingRecord(),
              let invalidation = record.invalidation,
              invalidation.operationID == operationID,
              invalidation.fingerprint == identity.fingerprint,
              invalidation.revision == identity.revision,
              credentialStore.owns(identity, operationID: operationID) else { return false }

        let endpoints = usableCandidates(for: pairing)
        guard hasDialableRoute(for: pairing, candidates: endpoints) else { return false }
        let controlTransport = makeTransport()
        // The control connection keeps dialing while every path to the journal
        // fails, and cancelling this task does not end it: only `disconnect()`
        // does. Bound it, so an unreachable journal cannot keep an owner paired.
        let budget = retirementControlBudget
        let budgetTimer = Task { @MainActor in
            do { try await Task.sleep(for: budget) } catch { return }
            await controlTransport.disconnect()
        }
        defer { budgetTimer.cancel() }
        do {
            let connection = try await controlTransport.connect(
                pairing: pairing,
                candidates: endpoints,
                preferredPort: nil,
                beforeLocalProxyStart: nil,
                onLocalProxyStart: nil
            )
            let outcome = await JournalSelfRetirement().retire(pairing: pairing, localPort: connection.localPort)
            await controlTransport.disconnect()
            return outcome == .retired
        } catch {
            await controlTransport.disconnect()
            return false
        }
    }

    public func retryRevokedPairingRetirement() async {
        // A stop after repeated refusals keeps the pairing, so retry only looks
        // again; the tunnel does not dial a stopped credential.
        if state == .error(.refusalsExhausted) {
            await reevaluatePairing()
            return
        }
        let (pGen, aGen) = credentialStore.currentGenerations()
        await retirePairingAndFailRevoked(expectedPairing: pGen, expectedAccess: aGen)
    }

    /// A wake or unlock holds what is shown for a moment and checks the journal at
    /// once. A failed check reconnects nothing: the keepalive owns carrier loss.
    func handleWakeOrUnlock() async {
        guard running else { return }
        presenter.resume(at: now())
        updateConnectionVerdict()
        if let transport { await reconcileKeepalive(on: transport) }
        guard case .connected(let localPort, _) = state else {
            if relayAwaitingHomeRenewal {
                scheduleHomeRenewalDirectRedial()
            }
            return
        }
        if let pairing = currentStoredPairing(), needsRelayAccessUpgrade(for: pairing) {
            await retriggerRelayAccessIfIdle(localPort: localPort)
        }
        let generation = probeGeneration
        let incarnation = transportIncarnation
        let succeeded = await probe(localPort, Self.probeTimeout)
        guard probeResultIsCurrent(localPort: localPort, generation: generation, incarnation: incarnation) else { return }
        if succeeded { noteJournalHeard(at: now()) }
        splOwnerLog.notice("wake probe ok=\(succeeded, privacy: .public) local_port=\(localPort, privacy: .public) reconnect=false")
    }

    private func handleStateTransition(old: TunnelLifecycleState, new: TunnelLifecycleState) {
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
        publishBrowserRoute(for: new)
#endif
        if case .connected = new, credentialStore.admission(for: currentStoredPairing()) != .ready {
            if isSelfRetiring { return }
            state = .disconnected
            return
        }
        if case .connected = new {} else {
            connectedThrough = nil
            connectedDirectEndpoint = nil
            lastHeardAt = nil
        }
        updateConnectionVerdict()
        if case .connected(let port, _) = new {
            journalVersion.adoptConnectedPort(port)
            if case .connected(let oldPort, let oldVia) = old, oldPort == port, case .connected(_, let newVia) = new, oldVia == newVia {
                return
            }

            if let pending = pendingDurableClear {
                let (pGen, aGen) = credentialStore.currentGenerations()
                if pending.pairingGen == pGen && pending.accessGen == aGen {
                    if let (cleared, _) = try? credentialStore.clearRelayAccess(expectedPairingGen: pGen, expectedAccessGen: aGen) {
                        pendingDurableClear = nil
                        setCachedPairingOutcome(.loaded(cleared))
                    }
                } else {
                    pendingDurableClear = nil
                }
            }

            let incarnation = transportIncarnation
            let publicationBurst = publishingOptionalBurstID
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard self.running, self.transportIncarnation == incarnation, self.localPort == port,
                      let pairing = self.currentStoredPairing(),
                      self.credentialStore.admission(for: pairing) == .ready else { return }
                if publicationBurst == nil { self.optionalBurstID &+= 1 }
                let burst = publicationBurst ?? self.optionalBurstID
                let (pGen, aGen) = self.credentialStore.currentGenerations()
                if let identity = journalVersionMetadataIdentity(for: pairing) {
                    await self.clientSelfSequencer.enqueue(
                        target: .init(localPort: port, identity: identity, pairingGeneration: pGen,
                                      metadataGeneration: self.journalVersion.currentGeneration()),
                        burstID: burst
                    )
                }
                #if SOLSTONE_SPL2
                let isKeyedPairing = pairing.isKeyed
                #else
                let isKeyedPairing = false
                #endif
                if !isKeyedPairing {
                    await self.relayAccessSequencer.enqueue(
                        target: .init(localPort: port, instanceID: pairing.instanceID,
                                      pairingGeneration: pGen, accessMutationGeneration: aGen, transportAttempt: self.transportAttemptID),
                        burstID: burst
                    )
                    // A pairing with this Mac's own journal keeps its one loopback address.
                    if !Self.isHomePairing(pairing) {
                        await self.refreshJournalAddresses(localPort: port, incarnation: incarnation, pairingGeneration: pGen)
                    }
                }
            }
        } else {
            journalVersion.disconnected()
        }
    }

    /// Saves the journal's current direct addresses on the pairing, so later dials use them after a
    /// restart or days offline. The direct address this connection came through is kept even when
    /// the list leaves it out; an empty or failed read changes nothing. Reached through the relay,
    /// the new addresses are tried at once; a working direct connection keeps running.
    private func refreshJournalAddresses(localPort: Int, incarnation: UInt64, pairingGeneration: UInt64) async {
        guard let url = URL(string: "http://127.0.0.1:\(localPort)/app/network/local-endpoints") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.attachLoopbackCapability()
        guard let result = try? await BoundedLoopbackClient.execute(
                  request: request,
                  session: addressSession,
                  deadline: BoundedLoopbackClient.defaultDeadline
              ),
              result.response.statusCode == 200,
              let body = try? JSONDecoder().decode(JournalLocalEndpoints.self, from: result.data),
              (body.v ?? 0) >= 2 else {
            splOwnerLog.notice("journal address refresh unavailable; keeping the saved addresses")
            return
        }
        guard running, transportIncarnation == incarnation, self.localPort == localPort else { return }
        var addresses = body.endpoints
        let connected = connectedDirectEndpoint
        if let connected, !addresses.contains(where: { $0.host == connected.host && $0.port == connected.port }) {
            addresses.append(connected)
        }
        guard !addresses.isEmpty,
              let current = currentStoredPairing(),
              addresses != current.localEndpoints,
              let updated = try? credentialStore.replaceLocalEndpoints(
                  expectedPairingGen: pairingGeneration,
                  endpoints: addresses
              ) else { return }
        setCachedPairingOutcome(.loaded(updated))
        splOwnerLog.notice("journal addresses updated count=\(addresses.count, privacy: .public)")
        if connected == nil {
            await replaceLiveTransport(with: updated)
        }
    }

    func currentStoredPairing() -> StoredPairing? {
        if case .loaded(let pairing) = cachedPairingOutcome {
            return pairing
        }
        return try? loadPairing()
    }

    func handleRelayAccessOutcome(_ outcome: JournalRelayAccessSequencer.AccessUpdateOutcome) async {
        guard running, !Task.isCancelled else { return }
        let (currentPairingGen, currentAccessGen) = credentialStore.currentGenerations()

        switch outcome {
        case .received(let data, let target, let deadline, let burstID):
            guard credentialStore.matches(pairing: target.pairingGeneration, access: target.accessMutationGeneration),
                  target.transportAttempt == nil || target.transportAttempt == transportAttemptID,
                  ContinuousClock.now < deadline,
                  let pairing = currentStoredPairing(), pairing.instanceID == target.instanceID,
                  let status = try? RelayAccessValidation.decode(data, expectedInstanceID: pairing.instanceID, now: now())
            else { return }
            switch status {
            case .ready(let ready):
                if installedTransportUses(ready, storedPairing: pairing) {
                    // The live transport already dials the relay with exactly this
                    // access. Rebuilding it would redial every path and cut any
                    // request in flight for nothing.
                    return
                }
                do {
                    let (persisted, _) = try credentialStore.updateRelayAccess(
                        expectedPairingGen: target.pairingGeneration,
                        expectedAccessGen: target.accessMutationGeneration,
                        relayOrigin: ready.relayOrigin.absoluteString,
                        deviceToken: ready.deviceToken,
                        expiresAtString: ready.expiresAt,
                        beforeSave: {
                            guard ContinuousClock.now < deadline else { throw CancellationError() }
                            _ = try RelayAccessValidation.decode(data, expectedInstanceID: pairing.instanceID, now: self.now())
                        }
                    )
                    clearHomeRenewalParking()
                    cancelReactiveTokenRefresh()
                    transportAttemptID &+= 1
                    pendingDurableClear = nil
                    liveRelayEligible = true
                    setCachedPairingOutcome(.loaded(persisted))
                    await replaceLiveTransport(with: persisted, deadline: deadline, burstID: burstID)
                } catch {
                    splOwnerLog.error("relay access save failed: \(String(describing: type(of: error)), privacy: .public)")
                }
            case .notConfigured:
                if pendingDurableClear == nil, pairing.relayEnrollment == .unavailable,
                   !installedTransportDialsRelay {
                    // Nothing holds relay access: neither the store nor the live
                    // transport. Disabling again would only disconnect.
                    liveRelayEligible = false
                    relayAccessStatus = .unavailable
                    return
                }
                await performLiveDisable(deadline: deadline, burstID: burstID)
            }
        case .ready(let updatedPairing, let pairingGen, _, let newAccessGen):
            guard currentPairingGen == pairingGen, currentAccessGen == newAccessGen else {
                splOwnerLog.debug("handleRelayAccessOutcome .ready dropped: generation drift (store: \(currentPairingGen)/\(currentAccessGen), outcome: \(pairingGen)/\(newAccessGen))")
                return
            }
            clearHomeRenewalParking()
            liveRelayEligible = true
            setCachedPairingOutcome(.loaded(updatedPairing))
            await replaceLiveTransport(with: updatedPairing)

        case .notConfiguredLiveDisabled(let pairingGen, let accessGen):
            guard currentPairingGen == pairingGen, currentAccessGen == accessGen else {
                splOwnerLog.debug("handleRelayAccessOutcome .notConfiguredLiveDisabled dropped: generation drift")
                return
            }
            await performLiveDisable()

        case .durableClearPersisted(let clearedPairing, let pairingGen, _, let newAccessGen):
            guard currentPairingGen == pairingGen, currentAccessGen == newAccessGen else {
                splOwnerLog.debug("handleRelayAccessOutcome .durableClearPersisted dropped: generation drift")
                return
            }
            pendingDurableClear = nil
            setCachedPairingOutcome(.loaded(clearedPairing))
            relayAccessStatus = .unavailable

        case .durableClearFailed(let pairingGen, let accessGen):
            guard currentPairingGen == pairingGen, currentAccessGen == accessGen else {
                return
            }
            splOwnerLog.error("durable clear failed for pairingGen=\(pairingGen) accessGen=\(accessGen); live relay disabled")
            pendingDurableClear = (pairingGen: pairingGen, accessGen: accessGen)

        case .ignored:
            break
        }
    }

    /// Whether the installed transport was built from this relay access, and the
    /// store still holds the same access.
    private func installedTransportUses(_ ready: ReadyRelayAccess, storedPairing: StoredPairing) -> Bool {
        guard installedTransportDialsRelay,
              pendingDurableClear == nil,
              let installedPairing,
              Self.relayAccess(of: installedPairing, matches: ready),
              Self.relayAccess(of: storedPairing, matches: ready) else {
            return false
        }
        return true
    }

    private var installedTransportDialsRelay: Bool {
        guard transport != nil, let installedPairing, installedRelayEligible else { return false }
        if case .enrolled = installedPairing.relayEnrollment { return true }
        return false
    }

    private static func relayAccess(of pairing: StoredPairing, matches ready: ReadyRelayAccess) -> Bool {
        guard case .enrolled(let deviceToken, _) = pairing.relayEnrollment,
              deviceToken == ready.deviceToken,
              let storedOrigin = URL(string: pairing.relayEndpoint),
              let normalized = try? RelayAccessValidation.normalizedOrigin(storedOrigin) else {
            return false
        }
        return normalized == ready.relayOrigin
    }

    private func performLiveDisable(deadline: ContinuousClock.Instant = .now + .seconds(15), burstID: UInt64? = nil) async {
        clearHomeRenewalParking()
        liveRelayEligible = false
        relayAccessStatus = .unavailable
        cancelReactiveTokenRefresh()
        transportAttemptID &+= 1
        let attempt = transportAttemptID
        let (pGen, aGen) = credentialStore.currentGenerations()

        // Retire the actual supervisor before any LAN dial or durable clear.
        // Its immutable pairing must no longer be available to autonomous reconnect.
        await disconnectCurrentTransport(deadline: deadline)
        guard operationIsCurrent(pairing: pGen, access: aGen, attempt: attempt) else { return }
        state = .disconnected
        guard ContinuousClock.now < deadline else {
            pendingDurableClear = (pairingGen: pGen, accessGen: aGen)
            return
        }
        do {
            let (cleared, _) = try credentialStore.clearRelayAccess(
                expectedPairingGen: pGen, expectedAccessGen: aGen
            )
            pendingDurableClear = nil
            setCachedPairingOutcome(.loaded(cleared))
        } catch {
            pendingDurableClear = (pairingGen: pGen, accessGen: aGen)
            splOwnerLog.error("durable clear failed; live relay remains disabled: \(String(describing: type(of: error)), privacy: .public)")
        }
        guard let pairing = currentStoredPairing() else { return }
        await replaceLiveTransport(with: pairing, deadline: deadline, burstID: burstID)
    }

    private func operationIsCurrent(pairing: UInt64, access: UInt64, attempt: UInt64) -> Bool {
        running && !Task.isCancelled && transportAttemptID == attempt &&
            credentialStore.matches(pairing: pairing, access: access)
    }

    func replaceLiveTransport(
        with pairing: StoredPairing,
        deadline: ContinuousClock.Instant = .now + .seconds(15),
        burstID: UInt64? = nil
    ) async {
        guard running, !Task.isCancelled, ContinuousClock.now < deadline,
              credentialStore.admission(for: pairing) == .ready else { return }
        let candidates = usableCandidates(for: pairing)
        let hasLiveRoute = {
            if case .connected(let localPort, _) = state, establishedLoopbackPort == localPort, transport != nil {
                return true
            }
            return false
        }()
        guard hasDialableRoute(for: pairing, candidates: candidates) else {
            if !hasLiveRoute { becomeDormant(tunnelManaged: false) }
            return
        }
        transportAttemptID &+= 1
        let attempt = transportAttemptID
        let (pGen, aGen) = credentialStore.currentGenerations()
        let preferredPort = credentialStore.preferredWebOriginPort(for: pairing, expectedGeneration: pGen)
        let candidate = makeTransport()
        observeUnknownJournalSightings(of: candidate)
        let wait = CandidateConnectionWait()
        let releasedBox = ReleasedTransportBox()
        let connection: TunnelTransportConnection
        // A speculative replacement does not own the installed transport's
        // observer. Keep that observer alive if the candidate fails.
        let candidateAttemptObservation = Task { @MainActor [weak self] in
            for await attemptState in candidate.attemptStateUpdates {
                guard let self, self.running, !Task.isCancelled, self.transportAttemptID == attempt else {
                    return
                }
                self.supervisorAttemptState = attemptState
                self.updateConnectionVerdict()
            }
            guard let self, self.running, !Task.isCancelled, self.transportAttemptID == attempt, !self.isIntentionallyRetiring else { return }
            await self.handleUnexpectedAttemptStreamCompletion(forIncarnation: nil, forAttempt: attempt)
        }
        defer { candidateAttemptObservation.cancel() }
        // Only release the installed transport's loopback listener once the
        // candidate carrier has connected, so a failed dial leaves the current
        // route untouched while a successful swap rebinds the same loopback port.
        let beforeLocalProxyStart: (@MainActor () async -> Bool)?
        if preferredPort != nil {
            beforeLocalProxyStart = { @MainActor @Sendable [weak self, releasedBox] in
                guard let self,
                      self.operationIsCurrent(pairing: pGen, access: aGen, attempt: attempt),
                      !self.rejectedAttemptIDs.contains(attempt),
                      ContinuousClock.now < deadline else {
                    return false
                }
                if let installed = self.transport {
                    releasedBox.transport = installed
                    await installed.stopLocalProxy()
                }
                return self.operationIsCurrent(pairing: pGen, access: aGen, attempt: attempt)
                    && !self.rejectedAttemptIDs.contains(attempt)
                    && ContinuousClock.now < deadline
            }
        } else {
            beforeLocalProxyStart = nil
        }
        do {
            connection = try await wait.connect(
                candidate,
                pairing: pairing,
                candidates: candidates,
                preferredPort: preferredPort,
                deadline: deadline,
                beforeLocalProxyStart: beforeLocalProxyStart,
                onLocalProxyStart: { [weak self] starting in
                    if starting {
                        self?.beginProxyStart(attempt: attempt)
                    } else {
                        self?.endProxyStart(attempt: attempt)
                    }
                }
            )
        } catch {
            candidateAttemptObservation.cancel()
            // Teardown can itself stall; it must not extend the dial deadline.
            Task { await candidate.disconnect() }
            if let released = releasedBox.transport {
                recoverReleasedInstalledProxy(
                    released,
                    expectedAttempt: attempt,
                    pairingGeneration: pGen,
                    accessGeneration: aGen
                )
            }
            splOwnerLog.error("replacement connect failed: \(String(describing: type(of: error)), privacy: .public)")
            return
        }
        guard operationIsCurrent(pairing: pGen, access: aGen, attempt: attempt),
              !rejectedAttemptIDs.contains(attempt),
              ContinuousClock.now < deadline else {
            candidateAttemptObservation.cancel()
            await candidate.disconnect()
            if let released = releasedBox.transport {
                recoverReleasedInstalledProxy(
                    released,
                    expectedAttempt: attempt,
                    pairingGeneration: pGen,
                    accessGeneration: aGen
                )
            }
            return
        }
        candidateAttemptObservation.cancel()
        install(candidate, connection: connection, pairing: pairing, pairingGeneration: pGen, attemptID: attempt, burstID: burstID)
    }

    private func recoverReleasedInstalledProxy(
        _ released: any TunnelTransporting,
        expectedAttempt: UInt64,
        pairingGeneration: UInt64,
        accessGeneration: UInt64
    ) {
        guard self.transport === released else { return }
        Task { @MainActor [weak self] in
            guard let self, self.transport === released else { return }
            if self.operationIsCurrent(pairing: pairingGeneration, access: accessGeneration, attempt: expectedAttempt) {
                await self.disconnectCurrentTransport()
                guard self.running, !Task.isCancelled,
                      self.operationIsCurrent(pairing: pairingGeneration, access: accessGeneration, attempt: expectedAttempt) else {
                    return
                }
                self.state = .disconnected
                await self.reevaluatePairing()
            } else {
                // Another attempt owns `transportAttemptID`; retire only the
                // proxy-less transport without cancelling the newer attempt.
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
                self.browserIntakeRouteState.update(nil)
                self.browserInstalledIdentity = nil
#endif
                self.journalVersion.disconnected()
                self.transport = nil
                self.establishedLoopbackPort = nil
                self.installedPairing = nil
                self.installedRelayEligible = false
                self.stateObservationTask?.cancel()
                self.stateObservationTask = nil
                self.modeObservationTask?.cancel()
                self.modeObservationTask = nil
                self.stopProbe()
                if case .connected = self.state {
                    self.state = .disconnected
                }
                self.updateConnectionVerdict()
                await released.disconnect()
            }
        }
    }

    private func install(
        _ candidate: any TunnelTransporting,
        connection: TunnelTransportConnection,
        pairing: StoredPairing,
        pairingGeneration: UInt64,
        attemptID: UInt64? = nil,
        burstID: UInt64? = nil
    ) {
        guard credentialStore.admission(for: pairing) == .ready else {
            Task { await candidate.disconnect() }
            return
        }
        if let attemptID {
            guard !rejectedAttemptIDs.contains(attemptID) else {
                splOwnerLog.notice("refusing install for rejected attempt \(attemptID)")
                Task { await candidate.disconnect() }
                return
            }
        }
        if let boundPort = UInt16(exactly: connection.localPort), boundPort != 0 {
            _ = credentialStore.recordWebOriginPort(boundPort, for: pairing, expectedGeneration: pairingGeneration)
        }
        let oldTransport = transport
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
        browserIntakeRouteState.update(nil)
        browserInstalledIdentity = (BrowserIntakeStore.identityDigest(of: PairingCredentialStore.identityToken(for: pairing)), pairingGeneration)
#endif
        transportIncarnation &+= 1
        transport = candidate
        establishedLoopbackPort = connection.localPort
        installedPairing = pairing
        #if SOLSTONE_SPL2
        if pairing.keyed?.phase == .approved {
            refreshCachedKeyedProjectionIfNeeded()
        }
        #endif
        installedSourceGeneration = pairingGeneration
        installedRelayEligible = liveRelayEligible && !relayAwaitingHomeRenewal
        observe(candidate, generation: transportIncarnation, initialBurstID: burstID)
        if let oldTransport, oldTransport !== candidate { Task { await oldTransport.disconnect() } }
        publishingOptionalBurstID = burstID
        ordinaryRouteRevoked = false
        // The handshake just finished: the journal has been heard on this connection.
        lastHeardAt = now()
        state = .connected(localPort: connection.localPort, via: connection.via)
        publishingOptionalBurstID = nil
        startProbe()
    }

    private func connectFromStoredPairing() async {
        guard running, !Task.isCancelled else {
            return
        }

        let pairing: StoredPairing
        switch loadPairingCached() {
        case .loaded(let loaded):
            pairing = loaded
        case .absent:
            becomeDormant(tunnelManaged: false)
            return
        case .failed:
            await failWithKeychainUnavailable()
            return
        }

        let admission = credentialStore.admission(for: pairing)
        carriedPairingAdmission = admission
        #if SOLSTONE_SPL2
        if pairing.keyed?.phase == .unconfirmed {
            becomeDormant(tunnelManaged: true)
            return
        }
        #endif
        guard admission == .ready else {
            await failWithKeychainUnavailable()
            return
        }

        guard hasDialableRoute(for: pairing, candidates: usableCandidates(for: pairing)) else {
            becomeDormant(tunnelManaged: false)
            return
        }
        isTunnelManaged = true

        #if SOLSTONE_SPL2
        if pairing.isKeyed {
            await connect()
            return
        }
        #endif

        let (capturedPairingGen, capturedAccessGen) = credentialStore.currentGenerations()
        let refreshResult = await tokenRefresher.refreshIfNeeded(pairing, now())

        guard running, !Task.isCancelled,
              credentialStore.matches(pairing: capturedPairingGen, access: capturedAccessGen)
        else { return }

        switch refreshResult {
        case .refreshed(let updated):
            let (curPGen, curAGen) = credentialStore.currentGenerations()
            guard curPGen == capturedPairingGen && curAGen == capturedAccessGen else {
                splOwnerLog.info("proactive token refresh dropped: store generations drifted")
                await connect()
                return
            }

            guard case .enrolled(let deviceToken, let expiresAt) = updated.relayEnrollment else {
                await connect()
                return
            }

            do {
                let (persisted, _) = try credentialStore.updateRelayAccess(
                    expectedPairingGen: capturedPairingGen,
                    expectedAccessGen: capturedAccessGen,
                    relayOrigin: updated.relayEndpoint,
                    deviceToken: deviceToken,
                    expiresAtString: expiresAt
                )
                transportAttemptID &+= 1
                setCachedPairingOutcome(.loaded(persisted))
            } catch {
                splOwnerLog.info("proactive token refresh CAS save failed: \(String(describing: type(of: error)), privacy: .public)")
            }
            await connect()

        case .notNeeded, .transientFailure, .renewFromHome:
            await connect()

        case .definitiveAuthFailure:
            if credentialStore.matches(pairing: capturedPairingGen, access: capturedAccessGen) {
                await retirePairingAndFailRevoked(expectedPairing: capturedPairingGen, expectedAccess: capturedAccessGen)
            }
        }
    }

    private func connect() async {
        establishmentInFlight = true
        defer {
            establishmentInFlight = false
            coalescedReconnectInFlight = false
        }

        var establishmentAttempt = 1
        while running, !Task.isCancelled {
            let outcome = await connectOnceForEstablishment()
            switch outcome {
            case .connected, .dormant, .terminal:
                return

            case .cancelled:
                if coalescedReconnectInFlight && running && !Task.isCancelled {
                    coalescedReconnectInFlight = false
                    continue
                }
                return

            case .retry:
                coalescedReconnectInFlight = false
                state = .connecting
                isBackingOff = true
                updateConnectionVerdict()
                let delay = Self.jitter(Self.establishmentBackoff(forAttempt: establishmentAttempt))
                establishmentAttempt += 1
                splOwnerLog.debug("tunnel establishment retry attempt=\(establishmentAttempt, privacy: .public)")
                let sleepTask: Task<Void, any Error> = Task { @MainActor [weak self] in
                    guard let self else { return }
                    try await self.sleep(delay)
                }
                inFlightEstablishmentBackoffTask = sleepTask
                do {
                    try await sleepTask.value
                    inFlightEstablishmentBackoffTask = nil
                } catch {
                    inFlightEstablishmentBackoffTask = nil
                    isBackingOff = false
                    updateConnectionVerdict()
                    if coalescedReconnectInFlight && running && !Task.isCancelled {
                        coalescedReconnectInFlight = false
                        continue
                    }
                    return
                }
                isBackingOff = false
                updateConnectionVerdict()
            }
        }
    }

    private func connectOnceForEstablishment() async -> EstablishmentResult {
        guard running, !Task.isCancelled else {
            return .cancelled
        }

        let pairing: StoredPairing
        switch loadPairingCached() {
        case .loaded(let loaded):
            pairing = loaded
        case .absent:
            becomeDormant(tunnelManaged: false)
            return .dormant
        case .failed:
            await failWithKeychainUnavailable()
            return .terminal
        }

        let admission = credentialStore.admission(for: pairing)
        carriedPairingAdmission = admission
        #if SOLSTONE_SPL2
        if pairing.keyed?.phase == .unconfirmed {
            becomeDormant(tunnelManaged: true)
            return .dormant
        }
        #endif
        guard admission == .ready else {
            await failWithKeychainUnavailable()
            return .terminal
        }

        let candidates = usableCandidates(for: pairing)
        guard hasDialableRoute(for: pairing, candidates: candidates) else {
            becomeDormant(tunnelManaged: false)
            return .dormant
        }
        isTunnelManaged = true

        if transport == nil {
            state = .connecting
            stopProbe()
        }

        transportAttemptID &+= 1
        let attemptID = transportAttemptID
        let (pGen, aGen) = credentialStore.currentGenerations()
        let candidate = retainedCandidate ?? makeTransport()
        retainedCandidate = candidate
        observeUnknownJournalSightings(of: candidate)
        attemptObservationTask?.cancel()
        attemptObservationTask = Task { @MainActor [weak self] in
            for await attemptState in candidate.attemptStateUpdates {
                guard let self, self.running, !Task.isCancelled, self.transportAttemptID == attemptID else {
                    return
                }
                self.supervisorAttemptState = attemptState
                self.updateConnectionVerdict()
            }
            guard let self, self.running, !Task.isCancelled, self.transportAttemptID == attemptID, !self.isIntentionallyRetiring else { return }
            await self.handleUnexpectedAttemptStreamCompletion(forIncarnation: nil, forAttempt: attemptID)
        }
        // Until install nothing else reads this candidate's dial progress, and a
        // journal that can't be reached is never installed.
        let dialObservation = Task { @MainActor [weak self] in
            for await tunnelState in candidate.stateUpdates {
                guard let self, self.running, !Task.isCancelled, self.transportAttemptID == attemptID else {
                    return
                }
                self.noteDialProgress(tunnelState)
            }
        }
        defer { dialObservation.cancel() }
        var loopbackAttempt = 0
        while operationIsCurrent(pairing: pGen, access: aGen, attempt: attemptID), !rejectedAttemptIDs.contains(attemptID) {
            do {
                let preferredPort = loopbackAttempt == 0
                    ? credentialStore.preferredWebOriginPort(for: pairing, expectedGeneration: pGen)
                    : nil
                let connectTask = Task<TunnelTransportConnection, any Error> { @MainActor in
                    try await candidate.connect(
                        pairing: pairing,
                        candidates: candidates,
                        preferredPort: preferredPort,
                        beforeLocalProxyStart: nil,
                        onLocalProxyStart: { [weak self] starting in
                            if starting {
                                self?.beginProxyStart(attempt: attemptID)
                            } else {
                                self?.endProxyStart(attempt: attemptID)
                            }
                        }
                    )
                }
                inFlightConnectTask = connectTask
                let connection = try await connectTask.value
                inFlightConnectTask = nil
                guard operationIsCurrent(pairing: pGen, access: aGen, attempt: attemptID),
                      !rejectedAttemptIDs.contains(attemptID) else {
                    splOwnerLog.notice("ignoring late tunnel connect success for rejected/superseded attempt=\(attemptID)")
                    await candidate.disconnect()
                    return .cancelled
                }
                install(candidate, connection: connection, pairing: pairing, pairingGeneration: pGen, attemptID: attemptID)
                return .connected
            } catch {
                inFlightConnectTask = nil
                guard operationIsCurrent(pairing: pGen, access: aGen, attempt: attemptID),
                      !rejectedAttemptIDs.contains(attemptID) else {
                    await candidate.disconnect()
                    return .cancelled
                }
                if error is CancellationError {
                    attemptObservationTask?.cancel()
                    attemptObservationTask = nil
                    await candidate.disconnect()
                    return .cancelled
                }
                if error is LoopbackProxyError, loopbackAttempt < Self.loopbackRetryDelays.count {
                    let delay = Self.loopbackRetryDelays[loopbackAttempt]
                    loopbackAttempt += 1
                    do { try await sleep(delay) } catch {
                        attemptObservationTask?.cancel()
                        attemptObservationTask = nil
                        await candidate.disconnect()
                        return .cancelled
                    }
                    continue
                }
                attemptObservationTask?.cancel()
                attemptObservationTask = nil
                await candidate.disconnect()
                guard operationIsCurrent(pairing: pGen, access: aGen, attempt: attemptID),
                      !rejectedAttemptIDs.contains(attemptID) else {
                    return .cancelled
                }
                if error is LoopbackProxyError {
                    retainedCandidate = nil
                    state = .error(.loopbackUnavailable)
                    return .terminal
                }
                if let sessionError = error as? SessionError {
                    switch sessionError {
                    case .authRefreshRequired:
                        retainedCandidate = nil
                        beginReactiveTokenRefresh()
                        return .terminal
                    case .revoked:
                        retainedCandidate = nil
                        await retirePairingAndFailRevoked(expectedPairing: pGen, expectedAccess: aGen)
                        return .terminal
                    case .refusalsExhausted:
                        retainedCandidate = nil
                        await failWithRefusalsExhausted()
                        return .terminal
                    case .notEntitled:
                        retainedCandidate = nil
                        if case .connected(let localPort, _) = state, establishedLoopbackPort == localPort, transport != nil {
                            return .terminal
                        }
                        await failWithNotEntitled()
                        return .terminal
                    default: break
                    }
                }
                return .retry
            }
        }
        attemptObservationTask?.cancel()
        attemptObservationTask = nil
        await candidate.disconnect()
        return .cancelled
    }

    private func observe(_ transport: any TunnelTransporting, generation: UInt64, initialBurstID: UInt64? = nil) {
        let observedRevision = credentialStore.currentGenerations()
        stateObservationTask?.cancel()
        modeObservationTask?.cancel()
        attemptObservationTask?.cancel()

        stateObservationTask = Task { @MainActor [weak self] in
            var firstConnection = true
            for await tunnelState in transport.stateUpdates {
                guard let self, self.running, self.transportIncarnation == generation else {
                    return
                }
                if case .connected = tunnelState, firstConnection {
                    self.publishingOptionalBurstID = initialBurstID
                    firstConnection = false
                }
                await self.handle(tunnelState, pairingRevision: observedRevision.pairingGeneration)
                self.publishingOptionalBurstID = nil
            }
            guard let self, self.running, !Task.isCancelled, self.transportIncarnation == generation, !self.isIntentionallyRetiring else { return }
            await self.handleUnexpectedStateStreamCompletion(forIncarnation: generation)
        }

        modeObservationTask = Task { @MainActor [weak self] in
            for await mode in transport.connectionModeUpdates {
                guard let self, self.running, !Task.isCancelled, self.transportIncarnation == generation else {
                    return
                }
                self.handleConnectionMode(mode)
            }
        }

        attemptObservationTask = Task { @MainActor [weak self] in
            var firstAttempt = true
            for await attempt in transport.attemptStateUpdates {
                guard let self, self.running, !Task.isCancelled, self.transportIncarnation == generation else {
                    return
                }
                let oldAttempt = self.supervisorAttemptState
                self.supervisorAttemptState = attempt
                self.updateConnectionVerdict()
                if !firstAttempt, oldAttempt != .connected, attempt == .connected, case .connected(let port, _) = self.state {
                    let incarnation = self.transportIncarnation
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        guard self.running, self.transportIncarnation == incarnation, self.localPort == port,
                              let pairing = self.currentStoredPairing(),
                              self.credentialStore.admission(for: pairing) == .ready else { return }
                        self.optionalBurstID &+= 1
                        let burst = self.optionalBurstID
                        let (pGen, aGen) = self.credentialStore.currentGenerations()
                        if let identity = journalVersionMetadataIdentity(for: pairing) {
                            await self.clientSelfSequencer.enqueue(
                                target: .init(localPort: port, identity: identity, pairingGeneration: pGen,
                                              metadataGeneration: self.journalVersion.currentGeneration()),
                                burstID: burst
                            )
                        }
                        #if SOLSTONE_SPL2
                        let skipRelayAccess = pairing.isKeyed
                        #else
                        let skipRelayAccess = false
                        #endif
                        if !skipRelayAccess {
                            await self.relayAccessSequencer.enqueue(
                                target: .init(localPort: port, instanceID: pairing.instanceID,
                                              pairingGeneration: pGen, accessMutationGeneration: aGen, transportAttempt: self.transportAttemptID),
                                burstID: burst
                            )
                        }
                    }
                }
                firstAttempt = false
            }
            guard let self, self.running, !Task.isCancelled, self.transportIncarnation == generation, !self.isIntentionallyRetiring else { return }
            await self.handleUnexpectedAttemptStreamCompletion(forIncarnation: generation, forAttempt: nil)
        }
    }

    func handleUnexpectedStateStreamCompletion(forIncarnation incarnation: UInt64?) async {
        guard running, !Task.isCancelled, !isIntentionallyRetiring else { return }
        if let incarnation, transportIncarnation != incarnation { return }

        splOwnerLog.notice("unexpected tunnel state stream completion observed (incarnation=\(incarnation ?? 0), attempt=\(self.transportAttemptID))")
        await failClosedAfterUnexpectedStreamCompletion(forAttempt: transportAttemptID)
    }

    func handleUnexpectedAttemptStreamCompletion(
        forIncarnation incarnation: UInt64?,
        forAttempt attempt: UInt64?
    ) async {
        guard running, !Task.isCancelled, !isIntentionallyRetiring else { return }
        if let incarnation, transportIncarnation != incarnation { return }
        if let attempt, transportAttemptID != attempt { return }

        splOwnerLog.notice("unexpected tunnel attempt stream completion observed (incarnation=\(incarnation ?? 0), attempt=\(attempt ?? self.transportAttemptID))")
        await failClosedAfterUnexpectedStreamCompletion(forAttempt: attempt ?? transportAttemptID)
    }

    private func failClosedAfterUnexpectedStreamCompletion(forAttempt attempt: UInt64) async {
        rejectedAttemptIDs.insert(attempt)
        transportAttemptID &+= 1
        await disconnectCurrentTransport()
        guard running else { return }
        state = .disconnected
        updateConnectionVerdict()
    }

    private func installWakeUnlockObservers() {
        if didWakeObserver == nil {
            didWakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.handleWakeOrUnlock()
                }
            }
        }

        if screenLockedObserver == nil {
            screenLockedObserver = unlockNotificationCenter.addObserver(
                forName: lockNotificationName,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                // The liveness loop rests the keepalive on its next reading.
                Task { @MainActor [weak self] in
                    self?.screenLocked = true
                }
            }
        }

        if screenUnlockedObserver == nil {
            screenUnlockedObserver = unlockNotificationCenter.addObserver(
                forName: unlockNotificationName,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.screenLocked = false
                    await self?.handleWakeOrUnlock()
                }
            }
        }
    }

    private func removeWakeUnlockObservers() {
        if let observer = didWakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            didWakeObserver = nil
        }
        if let observer = screenLockedObserver {
            unlockNotificationCenter.removeObserver(observer)
            screenLockedObserver = nil
        }
        if let observer = screenUnlockedObserver {
            unlockNotificationCenter.removeObserver(observer)
            screenUnlockedObserver = nil
        }
    }

    private func handle(_ tunnelState: TunnelState, pairingRevision: UInt64) async {
        guard running else {
            return
        }
        if case .error = state {
            return
        }
        if credentialStore.currentGenerations().pairingGeneration == pairingRevision {
            noteDialProgress(tunnelState)
        }

        switch tunnelState {
        case .disconnected:
            stopProbe()
            state = .disconnected

        case .connecting, .tlsHandshaking, .awaitingBroker:
            stopProbe()
            state = .connecting

        case .connected(let via):
            if let port = establishedLoopbackPort {
                let wasConnected = {
                    if case .connected = state {
                        return true
                    }
                    return false
                }()
                // The supervisor publishes connected once a handshake has finished.
                lastHeardAt = now()
                state = .connected(localPort: port, via: Self.route(for: via))
                connectedThrough = JournalConnectedThrough(via)
                unknownJournals.clear(at: via)
                if case .lanDirect(let host, let port) = via {
                    connectedDirectEndpoint = LocalEndpoint(host: host, port: port, scope: "lan")
                } else {
                    connectedDirectEndpoint = nil
                }
                if !wasConnected {
                    startProbe()
                }
            } else if !establishmentInFlight {
                splOwnerLog.error("tunnel republished connected with no remembered loopback port")
            }

        case .failed(let error):
            // This is still the installed transport (observe fences incarnation).
            // Updating relay credentials does not invalidate its failure events;
            // a failed replacement can leave it installed with older credentials.
            let currentRevision = credentialStore.currentGenerations()
            guard currentRevision.pairingGeneration == pairingRevision else { return }
            splOwnerLog.notice("tunnel failed error=\(String(describing: type(of: error)), privacy: .public)")
            recorder.enqueue(.tunnelCarrierFailed)
            switch error {
            case .authRefreshRequired:
                beginReactiveTokenRefresh()
            case .revoked:
                await retirePairingAndFailRevoked(expectedPairing: pairingRevision, expectedAccess: currentRevision.accessMutationGeneration)
            case .refusalsExhausted:
                await failWithRefusalsExhausted()
            case .notEntitled:
                await failWithNotEntitled()
            default:
                // Includes a refusal still being counted, a journal that could not
                // read its device list, and a peer that is not the paired journal:
                // all keep the pairing and keep connecting.
                stopProbe()
                state = .connecting
            }
        }
    }

    /// A candidate is watched from before its first dial, because the sightings that matter most
    /// come from a journal that never connects and so is never installed. A retained candidate that
    /// reconnects has finished its earlier stream, so each call subscribes afresh.
    private func observeUnknownJournalSightings(of candidate: any TunnelTransporting) {
        let key = ObjectIdentifier(candidate)
        let token = UUID()
        let sightings = candidate.unknownJournalSightings
        let previous = sightingObservations[key]?.task
        let task = Task { @MainActor [weak self] in
            for await sighting in sightings {
                guard let self, self.running, !Task.isCancelled else { return }
                self.unknownJournals.record(sighting, pairing: self.currentStoredPairing())
            }
            guard let self, self.sightingObservations[key]?.token == token else { return }
            self.sightingObservations.removeValue(forKey: key)
        }
        sightingObservations[key] = (token, task)
        previous?.cancel()
    }

    /// `.tlsHandshaking` is forwarded at each candidate's dial start, so it is
    /// the record of what was dialed; a `.connecting` plan only opens a cycle.
    private func noteDialProgress(_ tunnelState: TunnelState) {
        switch tunnelState {
        case .connecting, .connected:
            setTriedAddresses([])
        case .tlsHandshaking(.lanDirect(let host, let port)):
            let address = JournalAddressText.format(host: host, port: port)
            if !triedAddresses.contains(address) {
                setTriedAddresses(triedAddresses + [address])
            }
        case .disconnected, .tlsHandshaking(.relay), .awaitingBroker, .failed:
            break
        }
    }

    private func setTriedAddresses(_ addresses: [String]) {
        guard addresses != triedAddresses else { return }
        triedAddresses = addresses
        updateConnectionVerdict()
    }

    private func handleConnectionMode(_ mode: ConnectionMode?) {
        guard case .connected(let localPort, _) = state else {
            return
        }
        let route: TunnelConnectionRoute = (mode == .plDirect) ? .lan : .relay
        state = .connected(localPort: localPort, via: route)
    }

    private func beginReactiveTokenRefresh() {
        #if SOLSTONE_SPL2
        if currentStoredPairing()?.isKeyed == true || installedPairing?.isKeyed == true {
            return
        }
        #endif
        guard authRefreshTask == nil else {
            pendingReactiveRefresh = true
            return
        }
        let hasLiveRoute = {
            if case .connected(let localPort, _) = state, establishedLoopbackPort == localPort, transport != nil {
                return true
            }
            return false
        }()
        if !hasLiveRoute {
            state = .connecting
        }
        authRefreshGeneration += 1
        let generation = authRefreshGeneration
        authRefreshTask = Task { @MainActor [weak self] in
            await self?.runReactiveTokenRefresh(generation: generation)
        }
    }

    private func finishReactiveTokenRefresh(generation: Int) {
        guard authRefreshGeneration == generation else {
            return
        }
        authRefreshTask = nil
    }

    private func cancelReactiveTokenRefresh() {
        authRefreshTask?.cancel()
        authRefreshTask = nil
        authRefreshGeneration += 1
        pendingReactiveRefresh = false
    }

    private func runReactiveTokenRefresh(generation: Int) async {
        defer {
            finishReactiveTokenRefresh(generation: generation)
        }

        var attempt = 1
        while running, !Task.isCancelled {
            guard authRefreshGeneration == generation else { return }
            let pairing: StoredPairing
            switch loadPairingCached() {
            case .loaded(let loaded):
                pairing = loaded
            case .absent:
                await disconnectCurrentTransport()
                guard running, !Task.isCancelled else {
                    return
                }
                becomeDormant(tunnelManaged: false)
                return
            case .failed:
                await failWithKeychainUnavailable()
                return
            }

            let (capturedPairingGen, capturedAccessGen) = credentialStore.currentGenerations()
            let result = await tokenRefresher.refreshNow(pairing, now())
            guard running, !Task.isCancelled, authRefreshGeneration == generation,
                  credentialStore.matches(pairing: capturedPairingGen, access: capturedAccessGen)
            else { return }

            switch result {
            case .refreshed(let updated):
                let (curPGen, curAGen) = credentialStore.currentGenerations()
                guard curPGen == capturedPairingGen && curAGen == capturedAccessGen else {
                    splOwnerLog.info("reactive token refresh dropped: generations drifted")
                    return
                }

                guard case .enrolled(let deviceToken, let expiresAt) = updated.relayEnrollment else {
                    return
                }

                do {
                    let (persisted, _) = try credentialStore.updateRelayAccess(
                        expectedPairingGen: capturedPairingGen,
                        expectedAccessGen: capturedAccessGen,
                        relayOrigin: updated.relayEndpoint,
                        deviceToken: deviceToken,
                        expiresAtString: expiresAt
                    )
                    clearHomeRenewalParking()
                    transportAttemptID &+= 1
                    setCachedPairingOutcome(.loaded(persisted))
                } catch {
                    splOwnerLog.info("reactive token refresh CAS failed: \(String(describing: type(of: error)), privacy: .public)")
                    return
                }

                let accepted = credentialStore.currentGenerations()
                let acceptedAttempt = transportAttemptID
                await disconnectCurrentTransport()
                guard operationIsCurrent(pairing: accepted.pairingGeneration, access: accepted.accessMutationGeneration, attempt: acceptedAttempt),
                      authRefreshGeneration == generation else { return }
                pendingReactiveRefresh = false
                await connect()
                guard running, !Task.isCancelled, authRefreshGeneration == generation else {
                    return
                }
                if pendingReactiveRefresh {
                    pendingReactiveRefresh = false
                    state = .connecting
                    let delay = Self.jitter(Self.establishmentBackoff(forAttempt: attempt))
                    attempt += 1
                    do {
                        try await sleep(delay)
                    } catch {
                        return
                    }
                    continue
                }
                return

            case .transientFailure:
                splOwnerLog.info("reactive token refresh transient failure; preserving pairing")
                let hasLiveRoute = {
                    if case .connected(let localPort, _) = state, establishedLoopbackPort == localPort, transport != nil {
                        return true
                    }
                    return false
                }()
                if !hasLiveRoute {
                    state = .connecting
                }
                let delay = Self.jitter(Self.establishmentBackoff(forAttempt: attempt))
                attempt += 1
                do {
                    try await sleep(delay)
                } catch {
                    return
                }

            case .notNeeded:
                let lanCandidates = pairing.localEndpoints.filter {
                    !$0.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && 1...65535 ~= $0.port
                }
                if !lanCandidates.isEmpty {
                    splOwnerLog.info("reactive token refresh not needed; preserving LAN pairing")
                    await disconnectCurrentTransport()
                    guard running, !Task.isCancelled, authRefreshGeneration == generation,
                          credentialStore.matches(pairing: capturedPairingGen, access: capturedAccessGen) else { return }
                    await connect()
                    return
                } else {
                    if credentialStore.matches(pairing: capturedPairingGen, access: capturedAccessGen) {
                        await retirePairingAndFailRevoked(expectedPairing: capturedPairingGen, expectedAccess: capturedAccessGen)
                    }
                    return
                }

            case .renewFromHome:
                splOwnerLog.info("reactive token refresh requires home renewal; preserving pairing and parking relay")
                pendingReactiveRefresh = false
                relayAwaitingHomeRenewal = true
                await disconnectCurrentTransport()
                guard running, !Task.isCancelled, authRefreshGeneration == generation,
                      relayAwaitingHomeRenewal,
                      credentialStore.matches(pairing: capturedPairingGen, access: capturedAccessGen)
                else { return }
                isTunnelManaged = !configuredCandidates(for: pairing).isEmpty
                state = .connecting
                updateConnectionVerdict()
                scheduleHomeRenewalDirectRedial()
                return

            case .definitiveAuthFailure:
                if credentialStore.matches(pairing: capturedPairingGen, access: capturedAccessGen) {
                    await retirePairingAndFailRevoked(expectedPairing: capturedPairingGen, expectedAccess: capturedAccessGen)
                }
                return
            }
        }
    }

    private func clearHomeRenewalParking() {
        relayAwaitingHomeRenewal = false
        homeRenewalRedialGeneration &+= 1
        homeRenewalRedialTask?.cancel()
        homeRenewalRedialTask = nil
    }

    private func needsRelayAccessUpgrade(for pairing: StoredPairing) -> Bool {
        #if SOLSTONE_SPL2
        if pairing.isKeyed { return false }
        #endif
        if relayAwaitingHomeRenewal {
            return true
        }
        guard liveRelayEligible, !installedTransportDialsRelay else {
            return false
        }
        if case .enrolled = pairing.relayEnrollment {
            return true
        }
        return false
    }

    private func retriggerRelayAccessIfIdle(localPort: Int) async {
        guard running, !Task.isCancelled,
              case .connected(let currentPort, _) = state,
              currentPort == localPort,
              establishedLoopbackPort == localPort,
              let pairing = currentStoredPairing(),
              credentialStore.admission(for: pairing) == .ready,
              needsRelayAccessUpgrade(for: pairing) else {
            return
        }
        guard !(await relayAccessSequencer.isBusy) else {
            return
        }
        guard running, !Task.isCancelled,
              case .connected(let recheckedPort, _) = state,
              recheckedPort == localPort,
              establishedLoopbackPort == localPort,
              let recheckedPairing = currentStoredPairing(),
              recheckedPairing.instanceID == pairing.instanceID,
              credentialStore.admission(for: recheckedPairing) == .ready,
              needsRelayAccessUpgrade(for: recheckedPairing) else {
            return
        }
        optionalBurstID &+= 1
        let burst = optionalBurstID
        let (pGen, aGen) = credentialStore.currentGenerations()
        await relayAccessSequencer.enqueue(
            target: .init(
                localPort: localPort,
                instanceID: recheckedPairing.instanceID,
                pairingGeneration: pGen,
                accessMutationGeneration: aGen,
                transportAttempt: transportAttemptID
            ),
            burstID: burst
        )
    }

    private func scheduleHomeRenewalDirectRedial(forCoalescedReconnect: Bool = false) {
        guard running, relayAwaitingHomeRenewal else {
            if forCoalescedReconnect { coalescedReconnectInFlight = false }
            return
        }
        if case .connected(let localPort, _) = state, establishedLoopbackPort == localPort, transport != nil {
            if forCoalescedReconnect { coalescedReconnectInFlight = false }
            return
        }
        let previous = homeRenewalRedialTask
        previous?.cancel()
        homeRenewalRedialGeneration &+= 1
        let generation = homeRenewalRedialGeneration
        homeRenewalRedialTask = Task { @MainActor [weak self] in
            defer {
                if forCoalescedReconnect {
                    self?.coalescedReconnectInFlight = false
                }
            }
            await previous?.value
            guard let self, self.running, !Task.isCancelled,
                  self.relayAwaitingHomeRenewal,
                  self.homeRenewalRedialGeneration == generation else {
                return
            }
            await self.runHomeRenewalDirectRedial(generation: generation)
            if self.homeRenewalRedialGeneration == generation {
                self.homeRenewalRedialTask = nil
            }
        }
    }

    private func runHomeRenewalDirectRedial(generation: UInt64) async {
        guard running, !Task.isCancelled, relayAwaitingHomeRenewal,
              homeRenewalRedialGeneration == generation else {
            return
        }
        if case .connected(let localPort, _) = state, establishedLoopbackPort == localPort, transport != nil {
            return
        }

        let pairing: StoredPairing
        switch loadPairingCached() {
        case .loaded(let loaded):
            pairing = loaded
        case .absent:
            clearHomeRenewalParking()
            becomeDormant(tunnelManaged: false)
            return
        case .failed:
            await failWithKeychainUnavailable()
            return
        }

        let admission = credentialStore.admission(for: pairing)
        carriedPairingAdmission = admission
        guard admission == .ready else {
            await failWithKeychainUnavailable()
            return
        }

        isTunnelManaged = !configuredCandidates(for: pairing).isEmpty
        let directCandidates = usableCandidates(for: pairing)
        guard !directCandidates.isEmpty else {
            state = .connecting
            updateConnectionVerdict()
            return
        }

        state = .connecting
        stopProbe()

        transportAttemptID &+= 1
        let attemptID = transportAttemptID
        let (pGen, aGen) = credentialStore.currentGenerations()
        let candidate = makeTransport()
        retainedCandidate = candidate
        observeUnknownJournalSightings(of: candidate)

        let singleShot = SingleShotTriggerBox()
        let disconnectCandidateOnce: @MainActor () async -> Void = { [weak self] in
            if let existing = singleShot.disconnectTask {
                await existing.value
                return
            }
            let task = Task { @MainActor [weak self] in
                if let self, self.transportAttemptID == attemptID {
                    self.attemptObservationTask?.cancel()
                    self.attemptObservationTask = nil
                    if self.retainedCandidate === candidate {
                        self.retainedCandidate = nil
                    }
                }
                await candidate.disconnect()
            }
            singleShot.disconnectTask = task
            await task.value
        }

        attemptObservationTask?.cancel()
        attemptObservationTask = Task { @MainActor [weak self] in
            for await attemptState in candidate.attemptStateUpdates {
                guard let self, self.running, !Task.isCancelled,
                      self.transportAttemptID == attemptID else {
                    return
                }
                self.supervisorAttemptState = attemptState
                self.updateConnectionVerdict()
                if case .unavailable(.retrying) = attemptState {
                    singleShot.triggeredByRetry = true
                    self.attemptObservationTask = nil
                    if self.retainedCandidate === candidate {
                        self.retainedCandidate = nil
                    }
                    Task { @MainActor in
                        await disconnectCandidateOnce()
                    }
                    return
                }
            }
            guard let self, self.running, !Task.isCancelled,
                  self.transportAttemptID == attemptID,
                  !self.isIntentionallyRetiring,
                  !singleShot.triggeredByRetry,
                  singleShot.disconnectTask == nil else {
                return
            }
            await self.handleUnexpectedAttemptStreamCompletion(forIncarnation: nil, forAttempt: attemptID)
        }

        let dialObservation = Task { @MainActor [weak self] in
            for await tunnelState in candidate.stateUpdates {
                guard let self, self.running, !Task.isCancelled,
                      self.transportAttemptID == attemptID else {
                    return
                }
                self.noteDialProgress(tunnelState)
            }
        }
        defer {
            dialObservation.cancel()
            if self.transportAttemptID == attemptID {
                self.attemptObservationTask?.cancel()
                self.attemptObservationTask = nil
                if self.retainedCandidate === candidate {
                    self.retainedCandidate = nil
                }
            }
        }

        let preferredPort = credentialStore.preferredWebOriginPort(for: pairing, expectedGeneration: pGen)
        let connectTask = Task<TunnelTransportConnection, any Error> { @MainActor [weak self] in
            try await candidate.connect(
                pairing: pairing,
                candidates: directCandidates,
                preferredPort: preferredPort,
                beforeLocalProxyStart: nil,
                onLocalProxyStart: { starting in
                    if starting {
                        self?.beginProxyStart(attempt: attemptID)
                    } else {
                        self?.endProxyStart(attempt: attemptID)
                    }
                }
            )
        }
        inFlightConnectTask = connectTask

        do {
            let connection = try await withTaskCancellationHandler {
                try await connectTask.value
            } onCancel: {
                connectTask.cancel()
                Task { @MainActor in
                    await disconnectCandidateOnce()
                }
            }
            if inFlightConnectTask == connectTask {
                inFlightConnectTask = nil
            }
            guard operationIsCurrent(pairing: pGen, access: aGen, attempt: attemptID),
                  !rejectedAttemptIDs.contains(attemptID),
                  relayAwaitingHomeRenewal,
                  homeRenewalRedialGeneration == generation else {
                await disconnectCandidateOnce()
                return
            }
            if self.retainedCandidate === candidate {
                self.retainedCandidate = nil
            }
            attemptObservationTask?.cancel()
            attemptObservationTask = nil
            install(candidate, connection: connection, pairing: pairing, pairingGeneration: pGen, attemptID: attemptID)
        } catch {
            if inFlightConnectTask == connectTask {
                inFlightConnectTask = nil
            }
            await disconnectCandidateOnce()
            guard operationIsCurrent(pairing: pGen, access: aGen, attempt: attemptID),
                  !rejectedAttemptIDs.contains(attemptID) else {
                return
            }
            if let sessionError = error as? SessionError {
                switch sessionError {
                case .revoked:
                    await retirePairingAndFailRevoked(expectedPairing: pGen, expectedAccess: aGen)
                    return
                case .refusalsExhausted:
                    await failWithRefusalsExhausted()
                    return
                case .notEntitled:
                    await failWithNotEntitled()
                    return
                default:
                    break
                }
            }
            if error is LoopbackProxyError {
                clearHomeRenewalParking()
                state = .error(.loopbackUnavailable)
                return
            }
            if relayAwaitingHomeRenewal, homeRenewalRedialGeneration == generation {
                state = .connecting
                updateConnectionVerdict()
            }
        }
    }

    private func startPathMonitor() {
        pathMonitor.start { [weak self] status in
            Task { @MainActor in
                self?.handlePathStatus(status)
            }
        }
    }

    private func handlePathStatus(_ status: NetworkPathStatus) {
        let previous = currentPathSignature
        currentPathSignature = status.signature
        if let previous, previous != status.signature { onNetworkPathChange?() }
        if networkAvailable != status.isSatisfied {
            networkAvailable = status.isSatisfied
            updateConnectionVerdict()
        }
        guard status.isSatisfied, let previous, previous != status.signature else {
            return
        }
        if case .connected(let localPort, _) = state {
            if let pairing = currentStoredPairing(), needsRelayAccessUpgrade(for: pairing) {
                Task { @MainActor [weak self] in
                    await self?.retriggerRelayAccessIfIdle(localPort: localPort)
                }
            }
            guard previous.bucket != status.bucket else {
                return
            }
            // A slow HTTP answer says nothing about the carrier. Try a better route
            // without tearing down the working carrier.
            let incarnation = transportIncarnation
            let generation = probeGeneration
            Task { @MainActor [weak self] in
                guard let self else { return }
                let answered = await self.probe(localPort, Self.probeTimeout)
                guard self.probeResultIsCurrent(localPort: localPort, generation: generation, incarnation: incarnation) else { return }
                if answered { self.noteJournalHeard(at: self.now()) }
                splOwnerLog.notice("path change probe ok=\(answered, privacy: .public) reconnect=false")
                await self.transport?.requestUpgrade()
            }
            return
        }
        if relayAwaitingHomeRenewal {
            scheduleHomeRenewalDirectRedial()
        }
    }

    /// Gathers evidence that the journal is still there for as long as the
    /// connection is up. Each sample reads the carrier's inbound counter, which
    /// moves on every keepalive answer and every reply, so a healthy connection
    /// is heard without sending anything extra. Only after `silenceBeforeAsking`
    /// of silence is the journal asked directly over the open tunnel, and only
    /// its answer counts. A failed check changes nothing by itself: the lease
    /// runs out, or the keepalive declares the carrier lost and reconnects.
    private func startProbe() {
        guard probeTask == nil else {
            return
        }
        probeTask = Task { @MainActor [weak self] in
            var lastCount: UInt64?
            var lastSampleAt: Date?
            let generation = self?.probeGeneration
            while let self, self.running, !Task.isCancelled, self.probeGeneration == generation {
                // Every way out of the connected state stops this loop; until then it
                // must not end on its own, or the lease would lapse on a live connection.
                if case .connected(let localPort, _) = self.state,
                   self.establishedLoopbackPort == localPort,
                   let transport = self.transport {
                    let incarnation = self.transportIncarnation
                    await self.reconcileKeepalive(on: transport)
                    let count = await transport.inboundActivitySnapshot()
                    if self.probeResultIsCurrent(localPort: localPort, generation: self.probeGeneration, incarnation: incarnation) {
                        let sampledAt = self.now()
                        // The bytes came in after the previous reading; credit them no later than that.
                        if let lastCount, let lastSampleAt, count != lastCount, count != 0 {
                            self.noteJournalHeard(at: lastSampleAt)
                        }
                        lastCount = count
                        lastSampleAt = sampledAt
                        if self.livenessProbeGeneration != self.probeGeneration,
                           sampledAt.timeIntervalSince(self.lastHeardAt ?? .distantPast) >= self.silenceBeforeAsking {
                            self.runLivenessProbe(localPort: localPort, generation: self.probeGeneration, incarnation: incarnation)
                        }
                    }
                }
                let interval = self.keepaliveResting
                    ? Self.restingLivenessSampleInterval
                    : Self.livenessSampleInterval
                let sleepTask = Task { @MainActor [livenessSleep = self.livenessSleep] in
                    try await livenessSleep(interval)
                }
                self.livenessSleepTask = sleepTask
                do {
                    try await sleepTask.value
                    self.livenessSleepTask = nil
                } catch {
                    self.livenessSleepTask = nil
                    if self.livenessSleepWoken && !Task.isCancelled && self.running && self.probeGeneration == generation {
                        self.livenessSleepWoken = false
                        continue
                    }
                    self.livenessSleepWoken = false
                    return
                }
            }
        }
    }

    private func wakeLivenessSleep() {
        guard let sleepTask = livenessSleepTask else { return }
        livenessSleepWoken = true
        sleepTask.cancel()
    }

    /// Rests the keepalive while the screen is locked and no request is in flight,
    /// and returns it to the usual cadence otherwise. With nobody looking and nothing
    /// moving, a ping every couple of seconds only keeps the radio and both machines
    /// busy. The silence the liveness check allows follows the cadence. On the way
    /// back the journal gets the usual time to answer, counted from now: the ping
    /// sent at once has not had its chance yet.
    private func reconcileKeepalive(on transport: any TunnelTransporting) async {
        let busy = screenLocked ? await transport.isTransferring() : false
        // Read again: an unlock may have arrived while the transport was asked.
        let resting = screenLocked && !busy
        if resting != keepaliveResting {
            keepaliveResting = resting
            if resting {
                silenceBeforeAsking = Self.restingProbeAfterSilence
            } else {
                if let lastHeardAt {
                    silenceBeforeAsking = min(
                        silenceBeforeAsking,
                        now().timeIntervalSince(lastHeardAt) + Self.probeAfterSilence
                    )
                }
                wakeLivenessSleep()
            }
            updateConnectionVerdict()
        }
        // Told every time: a transport installed since the last change starts at the usual cadence.
        await transport.setKeepaliveResting(resting)
    }

    private func runLivenessProbe(localPort: Int, generation: UInt64, incarnation: UInt64) {
        livenessProbeGeneration = generation
        Task { @MainActor [weak self] in
            guard let self else { return }
            let answered = await self.probe(localPort, Self.probeTimeout)
            if self.livenessProbeGeneration == generation {
                self.livenessProbeGeneration = nil
            }
            guard self.probeResultIsCurrent(localPort: localPort, generation: generation, incarnation: incarnation) else { return }
            if answered {
                self.noteJournalHeard(at: self.now())
            } else {
                splOwnerLog.notice("liveness check unanswered local_port=\(localPort, privacy: .public) reconnect=false")
            }
        }
    }

    private func stopProbe() {
        // Also fence wake/path results across reconnects that retain the same
        // transport wrapper and loopback port.
        probeGeneration &+= 1
        livenessSleepWoken = false
        livenessSleepTask?.cancel()
        livenessSleepTask = nil
        probeTask?.cancel()
        probeTask = nil
    }

    private func probeResultIsCurrent(localPort: Int, generation: UInt64, incarnation: UInt64) -> Bool {
        running && !Task.isCancelled && probeGeneration == generation &&
            transportIncarnation == incarnation && self.localPort == localPort &&
            establishedLoopbackPort == localPort && transport != nil
    }

    /// The journal was heard over the installed connection at `time`.
    private func noteJournalHeard(at time: Date) {
        guard case .connected = state else { return }
        if let lastHeardAt, lastHeardAt >= time { return }
        lastHeardAt = time
        updateConnectionVerdict()
    }

    private func configuredCandidates(for pairing: StoredPairing) -> [TransportEndpoint] {
        TransportEndpoint.candidates(for: pairing).filter { candidate in
            switch candidate {
            case .lan(let host, let port, _, _):
                return !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && 1...65535 ~= port
            case .relay(let endpoint, let instanceID, let deviceToken):
                guard liveRelayEligible else { return false }
                return endpoint.scheme != nil &&
                    !instanceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                    !deviceToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }
    }

    private func usableCandidates(for pairing: StoredPairing) -> [TransportEndpoint] {
        configuredCandidates(for: pairing).filter { candidate in
            if relayAwaitingHomeRenewal, case .relay = candidate {
                return false
            }
            return true
        }
    }

    private func loadPairingCached() -> PairingLoadOutcome {
        if let cachedPairingOutcome {
            return cachedPairingOutcome
        }
        let outcome: PairingLoadOutcome
        do {
            if let loaded = try loadPairing() {
                outcome = .loaded(loaded)
            } else {
                outcome = .absent
            }
        } catch {
            splOwnerLog.debug("pairing load unavailable: \(String(describing: type(of: error)), privacy: .public)")
            outcome = .failed
        }
        setCachedPairingOutcome(outcome)
        return outcome
    }

    private func hasDialableRoute(for pairing: StoredPairing, candidates: [TransportEndpoint]) -> Bool {
        #if SOLSTONE_SPL2
        if pairing.isKeyed { return true }
        #endif
        return !candidates.isEmpty
    }

    #if SOLSTONE_SPL2
    func refreshCachedKeyedProjectionIfNeeded() {
        guard let snap = credentialStore.keyedSlot?.cachedKeyedSnapshot(),
              let projection = KeyedPairingSlot.storedPairingProjection(from: snap) else {
            return
        }
        credentialStore.refreshCachedKeyedProjection(projection)
        if case .loaded(let existing) = cachedPairingOutcome,
           existing.isKeyed,
           existing.keyed?.handle == projection.keyed?.handle {
            cachedPairingOutcome = .loaded(projection)
            cachedKeyedPhase = projection.keyed?.phase
            carriedPairingAdmission = credentialStore.admission(for: projection)
        }
        if let installed = installedPairing, installed.keyed?.handle == projection.keyed?.handle {
            installedPairing = projection
        }
    }
    #endif

    private func setCachedPairingOutcome(_ outcome: PairingLoadOutcome) {
        cachedPairingOutcome = outcome
        #if SOLSTONE_SPL2
        if case .loaded(let pairing) = outcome {
            cachedKeyedPhase = pairing.keyed?.phase
        } else {
            cachedKeyedPhase = nil
        }
        #endif
        sourcePairingGeneration = credentialStore.pairingGeneration
        if case .absent = outcome { sourcePairingAbsent = true } else { sourcePairingAbsent = false }
        if case .loaded(let pairing) = outcome {
            let revision = PairingCredentialRevision(from: pairing).revision
            sourcePairingRevision = revision
            cachedPairingRevisionValue = revision
            cachedJournalMarkIdentityValue = journalMarkConfirmationIdentity(for: pairing)
            cachedPairingBoundToCAValue = pairingIsBoundToItsCA(pairing)
        } else {
            sourcePairingRevision = nil
            cachedPairingRevisionValue = nil
            cachedJournalMarkIdentityValue = nil
            cachedPairingBoundToCAValue = true
        }
        switch outcome {
        case .loaded(let pairing):
            journalVersion.setIdentity(journalVersionMetadataIdentity(for: pairing))
            carriedPairingAdmission = credentialStore.admission(for: pairing)
        case .absent:
            journalVersion.clear()
            carriedPairingAdmission = credentialStore.admission(for: nil)
        case .failed:
            journalVersion.disconnected()
            carriedPairingAdmission = .blocked
        }
        relayAccessStatus = relayAccessStatus(for: outcome, preserving: relayAccessStatus)
        refreshPairingDerivedState(from: outcome)
    }

    private func relayAccessStatus(
        for outcome: PairingLoadOutcome,
        preserving current: PairingRelayAccessStatus
    ) -> PairingRelayAccessStatus {
        switch outcome {
        case .loaded(let pairing):
            return relayAccessStatus(for: pairing)
        case .absent:
            return .noPairing
        case .failed:
            return current
        }
    }

    private func relayAccessStatus(for pairing: StoredPairing) -> PairingRelayAccessStatus {
        guard liveRelayEligible else { return .unavailable }
        #if SOLSTONE_SPL2
        if let keyed = pairing.keyed {
            return keyed.isRelay && !pairing.relayEndpoint.isEmpty ? .available : .unavailable
        }
        #endif
        switch pairing.relayEnrollment {
        case .enrolled:
            return .available
        case .unavailable:
            return .unavailable
        }
    }

    private static func isHomePairing(_ pairing: StoredPairing) -> Bool {
        pairing.localEndpoints.contains { endpoint in
            LoopbackHost.isLoopbackHost(endpoint.host)
        }
    }

    private func invalidatePairingCache() {
        sourcePairingAbsent = false
        sourcePairingRevision = nil
        cachedPairingOutcome = nil
        #if SOLSTONE_SPL2
        cachedKeyedPhase = nil
        #endif
        cachedJournalMarkIdentityValue = nil
        cachedPairingBoundToCAValue = true
        cachedPairingRevisionValue = nil
    }

    private func refreshTunnelManagedFromStoredPairing() {
        refreshPairingDerivedState(from: loadPairingCached())
    }

    private func refreshPairingDerivedState(from outcome: PairingLoadOutcome) {
        #if SOLSTONE_SPL2
        if case .absent = outcome {
            verifiedRemovalNotice = credentialStore.keyedSlot?.hasRevocationNotice == true
        } else {
            verifiedRemovalNotice = false
        }
        #endif
        switch outcome {
        case .loaded(let pairing):
            hasPersistedPairing = true
            isTunnelManaged = hasDialableRoute(for: pairing, candidates: configuredCandidates(for: pairing))
            isPairedHome = Self.isHomePairing(pairing)
        case .absent:
            hasPersistedPairing = false
            isTunnelManaged = false
            isPairedHome = false
        case .failed:
            hasPersistedPairing = true
            isTunnelManaged = false
            isPairedHome = false
        }
        updateConnectionVerdict()
    }

    private func becomeDormant(tunnelManaged: Bool) {
        clearHomeRenewalParking()
        isTunnelManaged = tunnelManaged
        inFlightConnectTask?.cancel()
        inFlightConnectTask = nil
        retainedCandidate = nil
        state = .disconnected
        updateConnectionVerdict()
    }

    #if SOLSTONE_SPL2
    // Admission removes the exact slot revision before the transport reports the error.
    // Another reader can already have advanced the pairing generation by that point.
    private func handleVerifiedKeyedRemoval() async {
        guard running, selfRetiringPairingGeneration == nil,
              let slot = credentialStore.keyedSlot, slot.hasRevocationNotice else { return }
        let generation = credentialStore.currentGenerations()
        do {
            guard try loadPairing() == nil, slot.hasRevocationNotice else { return }
        } catch {
            // The matching revision was removed but a replacement may now exist.
            // Stop the old route without deleting anything. Retry reloads the slot.
            guard slot.hasRevocationNotice, credentialStore.matches(
                pairing: generation.pairingGeneration, access: generation.accessMutationGeneration
            ) else { return }
            transportAttemptID &+= 1
            clearHomeRenewalParking()
            setCachedPairingOutcome(.failed)
            state = .error(.keychainUnavailable)
            await disconnectCurrentTransport()
            return
        }
        if hasPersistedPairing {
            await retirePairingAndFailRevoked()
        } else {
            refreshPairingDerivedState(from: .absent)
        }
    }
    #endif

    internal func retirePairingAndFailRevoked(expectedPairing: UInt64? = nil, expectedAccess: UInt64? = nil) async {
        #if SOLSTONE_SPL2
        let keyedEntryGen = credentialStore.currentGenerations()
        let keyedGenUnderTest = expectedPairing ?? keyedEntryGen.pairingGeneration
        let keyedPrior: StoredPairing? = {
            if case .loaded(let cached) = cachedPairingOutcome, cached.isKeyed { return cached }
            if let installed = installedPairing, installed.isKeyed { return installed }
            if case .failed = cachedPairingOutcome,
               let cached = credentialStore.currentPairing(),
               let handle = cached.keyed?.handle,
               credentialStore.keyedSlot?.isHandleFenced(handle) == true {
                return cached
            }
            return nil
        }()
        if let targetPairing = keyedPrior, let expectedHandle = targetPairing.keyed?.handle {
            guard credentialStore.matches(
                pairing: expectedPairing ?? keyedEntryGen.pairingGeneration,
                access: expectedAccess ?? keyedEntryGen.accessMutationGeneration
            ) else { return }
            if let selfRetiringPairingGeneration, keyedGenUnderTest == selfRetiringPairingGeneration {
                let existingInvalidation = try? credentialStore.carriedPairingRecord().invalidation
                let hasRevokedCleanup = existingInvalidation?.fingerprint == targetPairing.fingerprint
                    && existingInvalidation?.remoteRetirementConfirmed == true
                let isFencedRetryWithoutInvalidation = credentialStore.keyedSlot?.isHandleFenced(expectedHandle) == true
                    && !credentialStore.hasOpenDurableInvalidation()
                guard hasRevokedCleanup || isFencedRetryWithoutInvalidation else {
                    await disconnectCurrentTransport()
                    return
                }
            }
            let clearSelfRetirementIfOwned: @MainActor () -> Void = {
                if self.selfRetiringPairingGeneration == keyedGenUnderTest {
                    self.endSelfRetirement()
                }
            }
            let initialRemaining: StoredPairing?
            var loadFailed = false
            do {
                initialRemaining = try loadPairing()
            } catch {
                initialRemaining = nil
                loadFailed = true
            }
            if let initialRemaining {
                guard initialRemaining.isKeyed, initialRemaining.keyed?.handle == expectedHandle else {
                    return
                }
            }
            let postLoadGen = credentialStore.currentGenerations()
            if initialRemaining != nil || loadFailed {
                guard credentialStore.matches(
                    pairing: keyedGenUnderTest,
                    access: expectedAccess ?? postLoadGen.accessMutationGeneration
                ) else { return }
            }
            clearHomeRenewalParking()
            carriedPairingAdmission = .blocked
            beginSelfRetirement(pairingGeneration: keyedGenUnderTest)
            await clientSelfSequencer.cancel()
            await relayAccessSequencer.cancel()
            guard credentialStore.matches(
                pairing: postLoadGen.pairingGeneration,
                access: postLoadGen.accessMutationGeneration
            ) else {
                clearSelfRetirementIfOwned()
                return
            }
            var deleteFailed = loadFailed
            do {
                let postAwaitRemaining: StoredPairing?
                var postAwaitFenced = false
                do {
                    postAwaitRemaining = try loadPairing()
                } catch SPLKeychainError.decodingFailed
                    where credentialStore.keyedSlot?.isHandleFenced(expectedHandle) == true
                       && credentialStore.currentPairing()?.keyed?.handle == expectedHandle {
                    postAwaitRemaining = nil
                    postAwaitFenced = true
                }
                if postAwaitFenced {
                    try credentialStore.delete(expectedGeneration: keyedGenUnderTest)
                    if let reloaded = try loadPairing() {
                        guard reloaded.isKeyed, reloaded.keyed?.handle == expectedHandle else {
                            setCachedPairingOutcome(.loaded(reloaded))
                            clearSelfRetirementIfOwned()
                            return
                        }
                        deleteFailed = true
                    } else {
                        deleteFailed = credentialStore.keyedSlot?.isHandleFenced(expectedHandle) == true
                    }
                } else if let remaining = postAwaitRemaining {
                    guard remaining.isKeyed, remaining.keyed?.handle == expectedHandle else {
                        setCachedPairingOutcome(.loaded(remaining))
                        clearSelfRetirementIfOwned()
                        return
                    }
                    try credentialStore.delete(expectedGeneration: keyedGenUnderTest)
                    deleteFailed = false
                } else {
                    deleteFailed = false
                }
                if !deleteFailed,
                   let inv = try? credentialStore.carriedPairingRecord().invalidation,
                   inv.fingerprint == targetPairing.fingerprint,
                   inv.revision == PairingCredentialRevision(from: targetPairing).revision {
                    var completed = inv
                    completed.remoteRetirementAttempted = true
                    completed.remoteRetirementConfirmed = true
                    completed.credentialCleanupPending = false
                    try? credentialStore.updateInvalidation(completed)
                    try? credentialStore.clearInvalidation(
                        operationID: completed.operationID,
                        fingerprint: completed.fingerprint,
                        revision: completed.revision,
                        expectedCurrentPairing: nil
                    )
                }
            } catch PairingCredentialStoreError.staleGeneration {
                clearSelfRetirementIfOwned()
                return
            } catch {
                deleteFailed = true
                splOwnerLog.error("keyed revoked pairing cleanup failed: \(String(describing: type(of: error)), privacy: .public)")
            }
            let postCleanupGen = credentialStore.currentGenerations()
            transportAttemptID &+= 1
            let attempt = transportAttemptID
            await disconnectCurrentTransport()
            guard credentialStore.matches(
                pairing: postCleanupGen.pairingGeneration,
                access: postCleanupGen.accessMutationGeneration
            ) else {
                clearSelfRetirementIfOwned()
                return
            }
            if !deleteFailed {
                unknownJournals.pairingChanged(to: nil)
                setCachedPairingOutcome(.absent)
            } else {
                setCachedPairingOutcome(.failed)
            }
            guard running, transportAttemptID == attempt else {
                if !deleteFailed { clearSelfRetirementIfOwned() }
                return
            }
            state = .error(.revoked)
            if !deleteFailed { clearSelfRetirementIfOwned() }
            return
        }
        #endif
        let generationUnderTest = expectedPairing ?? credentialStore.currentGenerations().pairingGeneration
        let pairing: StoredPairing
        switch loadPairingCached() {
        case .loaded(let loaded): pairing = loaded
        case .absent, .failed:
            return
        }
        let currentGeneration = credentialStore.currentGenerations()
        guard credentialStore.matches(
            pairing: expectedPairing ?? currentGeneration.pairingGeneration,
            access: expectedAccess ?? currentGeneration.accessMutationGeneration
        ) else { return }
        clearHomeRenewalParking()
        if let selfRetiringPairingGeneration, generationUnderTest == selfRetiringPairingGeneration {
            let existingInvalidation = try? credentialStore.carriedPairingRecord().invalidation
            let hasRevokedCleanup = existingInvalidation?.fingerprint == pairing.fingerprint
                && existingInvalidation?.remoteRetirementConfirmed == true
            guard hasRevokedCleanup else {
                await disconnectCurrentTransport()
                return
            }
        }
        let invalidation: CarriedPairingInvalidation
        do {
            invalidation = try credentialStore.beginInvalidation(for: pairing)
        } catch {
            carriedPairingAdmission = .blocked
            splOwnerLog.error("revoked credential invalidation failed: \(String(describing: type(of: error)), privacy: .public)")
            return
        }
        carriedPairingAdmission = .blocked
        beginSelfRetirement(pairingGeneration: generationUnderTest)
        await clientSelfSequencer.cancel()
        await relayAccessSequencer.cancel()
        var completed = invalidation
        completed.remoteRetirementAttempted = true
        completed.remoteRetirementConfirmed = true // The journal already returned revoked.
        var removalComplete = false
        do {
            try credentialStore.updateInvalidation(completed, whilePairing: pairing)
            try credentialStore.delete(after: completed)
            completed.credentialCleanupPending = false
            try credentialStore.updateInvalidation(completed)
            try credentialStore.clearInvalidation(
                operationID: completed.operationID,
                fingerprint: completed.fingerprint,
                revision: completed.revision,
                expectedCurrentPairing: nil
            )
            removalComplete = true
        } catch PairingCredentialStoreError.staleGeneration {
            return
        } catch {
            splOwnerLog.error("revoked pairing cleanup failed: \(String(describing: type(of: error)), privacy: .public)")
        }
        let revision = credentialStore.currentGenerations()
        transportAttemptID &+= 1
        let attempt = transportAttemptID
        do {
            if let remaining = try loadPairing() {
                setCachedPairingOutcome(.loaded(remaining))
            } else {
                setCachedPairingOutcome(.absent)
                unknownJournals.pairingChanged(to: nil)
            }
        } catch {
            setCachedPairingOutcome(.failed)
            liveRelayEligible = false
            relayAccessStatus = .unavailable
        }
        await disconnectCurrentTransport()
        guard running, transportAttemptID == attempt,
              credentialStore.matches(pairing: revision.pairingGeneration, access: revision.accessMutationGeneration) else { return }
        state = .error(.revoked)
        if removalComplete { endSelfRetirement() }
    }

    private func failWithKeychainUnavailable() async {
        clearHomeRenewalParking()
        let attempt = transportAttemptID
        await disconnectCurrentTransport()
        guard running, transportAttemptID == attempt else { return }
        state = .error(.keychainUnavailable)
    }

    /// Keeps the credential, unlike `.revoked`: the stop holds until a new
    /// pairing replaces it, and anything waiting to be delivered stays queued.
    private func failWithRefusalsExhausted() async {
        clearHomeRenewalParking()
        let attempt = transportAttemptID
        await disconnectCurrentTransport()
        guard running, transportAttemptID == attempt else { return }
        state = .error(.refusalsExhausted)
    }

    private func failWithNotEntitled() async {
        clearHomeRenewalParking()
        let attempt = transportAttemptID
        await disconnectCurrentTransport()
        guard running, transportAttemptID == attempt else { return }
        state = .error(.notEntitled)
    }

    private func disconnectCurrentTransport(deadline: ContinuousClock.Instant? = nil) async {
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
        browserIntakeRouteState.update(nil)
        browserInstalledIdentity = nil
#endif
        isIntentionallyRetiring = true
        defer { isIntentionallyRetiring = false }
        journalVersion.disconnected()
        stopProbe()
        establishedLoopbackPort = nil
        installedPairing = nil
        installedRelayEligible = false
        inFlightConnectTask?.cancel()
        inFlightConnectTask = nil
        let retainedCandidate = self.retainedCandidate
        self.retainedCandidate = nil
        stateObservationTask?.cancel()
        stateObservationTask = nil
        modeObservationTask?.cancel()
        modeObservationTask = nil
        attemptObservationTask?.cancel()
        attemptObservationTask = nil
        supervisorAttemptState = .idle
        let transport = self.transport
        self.transport = nil
        if let deadline {
            let completion = AsyncStream<Void>.makeStream()
            Task { @MainActor in
                await transport?.disconnect()
                if let retainedCandidate {
                    if let transport {
                        if retainedCandidate !== transport {
                            await retainedCandidate.disconnect()
                        }
                    } else {
                        await retainedCandidate.disconnect()
                    }
                }
                completion.continuation.finish()
            }
            let timer = Task {
                do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                completion.continuation.finish()
            }
            for await _ in completion.stream {}
            timer.cancel()
        } else {
            await transport?.disconnect()
            if let retainedCandidate {
                if let transport {
                    if retainedCandidate !== transport {
                        await retainedCandidate.disconnect()
                    }
                } else {
                    await retainedCandidate.disconnect()
                }
            }
        }
        updateConnectionVerdict()
    }

    func updateConnectionVerdict() {
        refreshPresentation()
        let verdict = reduceConnectionVerdict()
        if verdict != connectionVerdict {
            connectionVerdict = verdict
        }
    }

    func reduceConnectionVerdict() -> JournalConnectionVerdict {
        #if SOLSTONE_SPL2
        if verifiedRemovalNotice { return Self.revokedVerdict }
        #endif
        return Self.reduceConnectionVerdict(
            state: state,
            presented: presentedConnection,
            hasPersistedPairing: hasPersistedPairing,
            isTunnelManaged: isTunnelManaged,
            isPairedHome: isPairedHome,
            triedAddresses: triedAddresses
        )
    }

    private var connectionEvidence: JournalConnectionEvidence {
        let linkUp: Bool
        if case .connected(let localPort, _) = state, establishedLoopbackPort == localPort, transport != nil {
            linkUp = true
        } else {
            linkUp = false
        }
        let stopped: Bool
        if case .error = state { stopped = true } else { stopped = false }
        let sampleSlack: TimeInterval = keepaliveResting
            ? (Double(Self.restingLivenessSampleInterval.components.seconds)
                - Double(Self.livenessSampleInterval.components.seconds))
            : 0
        return JournalConnectionEvidence(
            trying: running && hasPersistedPairing && isTunnelManaged && !stopped,
            linkUp: linkUp,
            lastHeardAt: lastHeardAt,
            // A journal on this Mac does not need the network.
            networkAvailable: networkAvailable || isPairedHome,
            // Silence, then one slow check, fits inside the lease at either cadence.
            lease: JournalConnectionPresenter.lease + silenceBeforeAsking - Self.probeAfterSilence + sampleSlack
        )
    }

    private func refreshPresentation() {
        let at = now()
        let shown = presenter.update(connectionEvidence, at: at)
        if presentedConnection != shown {
            presentedConnection = shown
        }
        presentationTask?.cancel()
        presentationTask = nil
        guard running, let deadline = presenter.nextChange(after: at) else { return }
        let delay = Duration.milliseconds(Int((deadline.timeIntervalSince(at) * 1_000).rounded(.up)))
        presentationTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, self.running else { return }
            self.updateConnectionVerdict()
        }
    }

    private static var revokedVerdict: JournalConnectionVerdict {
        JournalConnectionVerdict(
            severity: .attention,
            message: MacStrings.macos_app_pairingwasrevokedpairagaintoreconnect(),
            caption: nil,
            axToken: PairingConnectionAXState.revoked.axToken,
            failureCause: .revoked
        )
    }

    /// The owner-facing verdict. Connected and connecting… come from the presented
    /// state, so this agrees with the menu bar and the Settings card; a stop the
    /// owner has to act on, or having no route at all, says so instead.
    static func reduceConnectionVerdict(
        state: TunnelLifecycleState,
        presented: PresentedJournalConnection,
        hasPersistedPairing: Bool,
        isTunnelManaged: Bool,
        isPairedHome: Bool = false,
        triedAddresses: [String] = []
    ) -> JournalConnectionVerdict {
        #if SOLSTONE_SPL2
        // A verified revocation can already have retired the stored pairing.
        if state == .error(.revoked) { return revokedVerdict }
        #endif
        if presented == .connected {
            let msg = isPairedHome ? MacStrings.macos_connection_samemac() : MacStrings.macos_connection_throughjournal()
            return JournalConnectionVerdict(
                severity: .good,
                message: msg,
                caption: nil,
                axToken: PairingConnectionAXState.connected.axToken,
                failureCause: nil
            )
        }

        guard hasPersistedPairing else {
            return .neutral
        }

        if case .error(let error) = state {
            switch error {
            case .notEntitled:
                return JournalConnectionVerdict(
                    severity: .attention,
                    message: MacStrings.macos_app_cantsyncovertheinternetyet(),
                    caption: UICopy.PAIRING_NOTENTITLED_RECOVERY,
                    axToken: PairingConnectionAXState.notEntitled.axToken,
                    failureCause: .notEntitled
                )
            case .revoked, .refusalsExhausted:
                return revokedVerdict
            case .loopbackUnavailable:
                return JournalConnectionVerdict(
                    severity: .attention,
                    message: MacStrings.macos_app_pairedbutthelocalconnectioncouldnt(),
                    caption: nil,
                    axToken: PairingConnectionAXState.loopbackUnavailable.axToken,
                    failureCause: .loopbackUnavailable
                )
            case .keychainUnavailable:
                return JournalConnectionVerdict(
                    severity: .attention,
                    message: MacStrings.macos_app_pairedbutthismaccouldntread(),
                    caption: nil,
                    axToken: PairingConnectionAXState.keychainUnavailable.axToken,
                    failureCause: .keychainUnavailable
                )
            }
        }

        if !isTunnelManaged {
            return JournalConnectionVerdict(
                severity: .attention,
                message: MacStrings.macos_app_cantreachyourjournalrightnow(),
                caption: MacStrings.macos_app_waitingforadirectnetworkrouteor(),
                axToken: PairingConnectionAXState.noRoute.axToken,
                failureCause: .noRoute
            )
        }

        if presented == .connecting {
            return JournalConnectionVerdict(
                severity: .warn,
                message: MacStrings.macos_app_setupconnectingtoyourjournal(),
                caption: nil,
                axToken: PairingConnectionAXState.connecting.axToken,
                failureCause: nil
            )
        }

        return JournalConnectionVerdict(
            severity: .attention,
            message: MacStrings.macos_app_cantreachyourjournalrightnow(),
            caption: UICopy.journalTriedAddresses(triedAddresses),
            axToken: PairingConnectionAXState.unreachable.axToken,
            failureCause: .unreachable(nil)
        )
    }

    private static func route(for via: ConnectedVia) -> TunnelConnectionRoute {
        switch via {
        case .lanDirect:
            return .lan
        case .relay:
            return .relay
        }
    }

    private static func establishmentBackoff(forAttempt attempt: Int) -> Duration {
        establishmentRetryDelays[min(max(attempt - 1, 0), establishmentRetryDelays.count - 1)]
    }

    private static func jitter(_ duration: Duration) -> Duration {
        let components = duration.components
        let seconds = Double(components.seconds) + Double(components.attoseconds) / 1e18
        return .milliseconds(Int(seconds * 1_000 * Double.random(in: 0.75...1.25)))
    }

    static func httpStatusProbe(localPort: Int, timeout: Duration) async -> Bool {
        guard (1...65535).contains(localPort),
              let url = URL(string: "http://127.0.0.1:\(localPort)/app/network/api/status") else {
            return false
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout.timeInterval
        request.attachLoopbackCapability()

        do {
            // URLSession.shared is a pool this process cannot configure, and it
            // aims at the same tunnel as everything else.
            let (_, response) = try await BoundedLoopbackClient.sharedSession.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return false
            }
            return 200..<300 ~= http.statusCode
        } catch {
            return false
        }
    }
}

private enum EstablishmentResult {
    case connected
    case dormant
    case retry
    case terminal
    case cancelled
}

private enum PairingLoadOutcome {
    case loaded(StoredPairing)
    case absent
    case failed
}

private extension Duration {
    var timeInterval: TimeInterval {
        let components = components
        return TimeInterval(components.seconds) + TimeInterval(components.attoseconds) / 1e18
    }
}

@MainActor
private final class ReleasedTransportBox {
    var transport: (any TunnelTransporting)?
}

@MainActor
private final class SingleShotTriggerBox {
    var triggeredByRetry = false
    var disconnectTask: Task<Void, Never>?
}

// A cancelled network operation may finish after its caller's deadline. The
// continuation has one winner; the late candidate is always disconnected.
@MainActor
internal final class CandidateConnectionWait {
    private var continuation: CheckedContinuation<TunnelTransportConnection, any Error>?
    private var completed = false
    private var timer: Task<Void, Never>?
    private var operation: Task<Void, Never>?

    func connect(
        _ candidate: any TunnelTransporting,
        pairing: StoredPairing,
        candidates: [TransportEndpoint],
        preferredPort: UInt16? = nil,
        deadline: ContinuousClock.Instant,
        beforeLocalProxyStart: (@MainActor () async -> Bool)? = nil,
        onLocalProxyStart: (@MainActor (Bool) -> Void)? = nil
    ) async throws -> TunnelTransportConnection {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                if completed {
                    self.continuation = nil
                    continuation.resume(throwing: CancellationError())
                    return
                }
                operation = Task { @MainActor in
                    do {
                        let connection = try await candidate.connect(
                            pairing: pairing,
                            candidates: candidates,
                            preferredPort: preferredPort,
                            beforeLocalProxyStart: beforeLocalProxyStart,
                            onLocalProxyStart: onLocalProxyStart
                        )
                        guard !self.completed, ContinuousClock.now < deadline else {
                            await candidate.disconnect()
                            self.finish(.failure(BoundedLoopbackClientError.timedOut))
                            return
                        }
                        self.finish(.success(connection))
                    } catch {
                        self.finish(.failure(error))
                    }
                }
                timer = Task { @MainActor in
                    do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                    self.finish(.failure(BoundedLoopbackClientError.timedOut))
                    self.operation?.cancel()
                }
            }
        } onCancel: {
            Task { @MainActor in
                self.finish(.failure(CancellationError()))
                self.operation?.cancel()
            }
        }
    }

    private func finish(_ result: Result<TunnelTransportConnection, any Error>) {
        guard !completed else { return }
        completed = true
        timer?.cancel()
        let continuation = continuation
        self.continuation = nil
        continuation?.resume(with: result)
    }
}

/// The journal's `/app/network/local-endpoints` body: `{"v":2,"endpoints":[{ip,port,scope}],...}`.
/// From `v` 2 the list carries the journal's configured address, so it can replace the saved set.
private struct JournalLocalEndpoints: Decodable {
    let v: Int?
    let endpoints: [LocalEndpoint]
}
