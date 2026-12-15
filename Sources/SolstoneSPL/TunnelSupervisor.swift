// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import os

private let supervisorLog = SPLLogging.logger(for: .session)

protocol TunnelGeneration: TunnelSessioning {
    var supportsInPlaceReconnect: Bool { get }

    @discardableResult
    func connect(endpoints: [TransportEndpoint], preferredEndpoint: TransportEndpoint?) async throws -> ConnectedVia
    func connectedEndpoint() async -> TransportEndpoint?
    func isTransferring(quiet: Duration, pendingLimit: Duration) async -> Bool
    func setKeepaliveInterval(_ interval: Duration) async
    func startLoopbackBridge(
        preferredPort: UInt16?,
        onPeerStreamReset: PeerStreamResetObserver?
    ) async throws -> LoopbackBinding
    func stopLoopbackBridge() async
    @discardableResult
    func reconnectInPlace(
        endpoints: [TransportEndpoint],
        preferredEndpoint: TransportEndpoint?
    ) async throws -> (via: ConnectedVia, endpoint: TransportEndpoint?)
    func upgradeInPlace(directEndpoints: [TransportEndpoint]) async throws -> InPlaceUpgradeOutcome
}

extension TunnelGeneration {
    var supportsInPlaceReconnect: Bool { false }

    func reconnectInPlace(
        endpoints: [TransportEndpoint],
        preferredEndpoint: TransportEndpoint?
    ) async throws -> (via: ConnectedVia, endpoint: TransportEndpoint?) {
        let via = try await connect(endpoints: endpoints, preferredEndpoint: preferredEndpoint)
        let endpoint = await connectedEndpoint()
        return (via: via, endpoint: endpoint)
    }

    func upgradeInPlace(directEndpoints: [TransportEndpoint]) async throws -> InPlaceUpgradeOutcome {
        .unreachable
    }
}

struct TunnelGenerationContext: Sendable {
    let refusals: HandshakeRefusalLedger
    let unknownJournalObserver: @Sendable (UnknownJournalSighting) -> Void
}

typealias TunnelGenerationFactory = @Sendable (
    StoredPairing,
    SPLClientInfo,
    SessionPolicy,
    TunnelGenerationContext
) async -> any TunnelGeneration

/// Single shared Swift supervision actor used by both production (`RustTunnelSession`)
/// and unit-test fakes (`ActualSupervisorRecorder`).
///
/// - Pre-bridge establishment retries spawn fresh `makeSession` children under `ReconnectBackoff`.
/// - Once `startLoopbackBridge(preferredPort:onPeerStreamReset:)` has bound the loopback bridge
///   on a `RustTunnelSession`, reconnects and `returnsToBetterPath` upgrades run in-place on that
///   established session handle so `127.0.0.1:<establishedLoopbackPort>` remains bound without
///   interruption.
public actor TunnelSupervisor: TunnelSessioning {
    public nonisolated var stateUpdates: AsyncStream<TunnelState> { stateStream }
    public nonisolated var connectionModeUpdates: AsyncStream<ConnectionMode?> { connectionModeStream }
    public nonisolated var reconnectUpdates: AsyncStream<ReconnectStatus> { reconnectStream }
    public nonisolated var unknownJournalSightings: AsyncStream<UnknownJournalSighting> { sightingsStream }

    public private(set) var connectionMode: ConnectionMode?
    public private(set) var reconnectStatus: ReconnectStatus?
    public private(set) var attemptState: TunnelSupervisorAttemptState = .idle

    var attemptStateSubscriberCount: Int {
        attemptStateSubscribers.count
    }

    private enum Lifecycle: Sendable, Equatable {
        case idle
        case running
        case paused
    }

    enum RetirementCommitCaller: Sendable, Equatable {
        case establishment
        case activeChildConnected
    }

    private struct Generation: Sendable {
        let token: UInt64
        let session: any TunnelGeneration
    }

    private struct RetiringGeneration: Sendable {
        let generation: Generation
        let stateTask: Task<Void, Never>?
    }

    private struct Establishment: Sendable {
        let token: UInt64
        let task: Task<ConnectedVia, Error>
    }

    private struct RedriveRequest: Sendable, Equatable {
        var sourceToken: UInt64?
        var reason: SessionError?
        var userInitiated: Bool

        mutating func merge(reason: SessionError?, userInitiated: Bool, sourceToken: UInt64?) {
            if self.reason == nil {
                self.reason = reason
            }
            self.userInitiated = self.userInitiated || userInitiated
            if let sourceToken {
                self.sourceToken = sourceToken
            }
        }
    }

    private static let stableGenerationInterval: Duration = .seconds(60)
    private static let upgradeDelays: [Duration] = [.seconds(30), .seconds(120), .seconds(600)]
    private static let drainQuiet: Duration = .seconds(5)
    private static let drainPendingLimit: Duration = .seconds(30)
    private static let drainCap: Duration = .seconds(120)
    private static let drainPoll: Duration = .seconds(1)

    private let pairing: StoredPairing
    private let clientInfo: SPLClientInfo
    private let policy: SessionPolicy
    private let makeSession: TunnelGenerationFactory
    private let sleeper: @Sendable (Duration) async throws -> Void
    private let upgradeSleeper: @Sendable (Duration) async throws -> Void
    private let now: @Sendable () -> ContinuousClock.Instant
    private let retirementCommitTestGate: (@Sendable (UInt64, RetirementCommitCaller) async -> Void)?
    private let stateEmissionTestObserver: @Sendable (TunnelState) -> Void
    private let redriveRequestTestObserver: @Sendable () -> Void

    private let stateStream: AsyncStream<TunnelState>
    private let stateContinuation: AsyncStream<TunnelState>.Continuation
    private let connectionModeStream: AsyncStream<ConnectionMode?>
    private let connectionModeContinuation: AsyncStream<ConnectionMode?>.Continuation
    private let reconnectStream: AsyncStream<ReconnectStatus>
    private let reconnectContinuation: AsyncStream<ReconnectStatus>.Continuation
    private let sightingsStream: AsyncStream<UnknownJournalSighting>
    private let sightingsContinuation: AsyncStream<UnknownJournalSighting>.Continuation
    private let refusals: HandshakeRefusalLedger

    private var lifecycle: Lifecycle = .idle
    private var generation: Generation?
    private var retiringGeneration: RetiringGeneration?
    private var nextGenerationToken: UInt64 = 0
    private var connectingToken: UInt64?
    private var establishment: Establishment?
    private var nextEstablishmentToken: UInt64 = 0
    private var stateTask: Task<Void, Never>?
    private var modeTask: Task<Void, Never>?
    private var redriveTask: Task<Void, Never>?
    private var stabilityTask: Task<Void, Never>?
    private var pendingRedrive: RedriveRequest?
    private var redriveSourceToken: UInt64?
    private var nextStabilityToken: UInt64 = 0
    private var activeStabilityToken: UInt64?
    private var generationFailure: (token: UInt64, error: SessionError)?
    private var plannedEndpoints: [TransportEndpoint] = []
    private var keepaliveInterval: Duration
    private var currentVia: ConnectedVia?
    private var currentEndpoint: TransportEndpoint?
    private var hasActiveBridge = false
    /// Monotonic token incremented on every connected carrier incarnation (including bridged
    /// in-place reconnects that reuse the same `RustTunnelSession` handle), preventing a post-
    /// reconnect drop from colliding with the prior redrive's `redriveSourceToken`.
    private var activeCarrierToken: UInt64 = 0
    /// Generation token and pending `.connected` FIFO marker count for bridged in-place
    /// reconnects on a reused generation token, structurally ignoring stale pre-reconnect
    /// non-terminal `.failed` events even if `reconnectInPlace` returns before `stateTask` drains.
    private var bridgedReconnectToken: UInt64?
    private var awaitingBridgedConnectedMarkerCount = 0
    private var upgradeTask: Task<Void, Never>?
    private var upgradeAttempts = 0
    private var upgradeDialing = false
    private var lastPromotedToken: UInt64?
    private var draining: [UInt64: (session: any TunnelGeneration, task: Task<Void, Never>)] = [:]
    private var planner = DialPlanner()
    private var backoff = ReconnectBackoff()
    private var pendingRetryStep: ReconnectBackoff.Step?
    private var attemptStateSubscribers: [UInt64: AsyncStream<TunnelSupervisorAttemptState>.Continuation] = [:]
    private var nextAttemptStateSubscriberID: UInt64 = 0

    public init(
        pairing: StoredPairing,
        clientInfo: SPLClientInfo,
        policy: SessionPolicy = SessionPolicy(),
        refusalStore: any HandshakeRefusalStore
    ) {
        self.init(
            pairing: pairing,
            clientInfo: clientInfo,
            policy: policy,
            refusalLedger: HandshakeRefusalLedger.shared(
                credential: pairing.refusalCredential,
                store: refusalStore
            )
        )
    }

    init(
        pairing: StoredPairing,
        clientInfo: SPLClientInfo,
        policy: SessionPolicy = SessionPolicy(),
        reconnectBackoff: ReconnectBackoff = ReconnectBackoff(),
        sleeper: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        upgradeSleeper: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        makeSession: @escaping TunnelGenerationFactory = { pairing, _, policy, context in
            RustTunnelSession(
                pairing: pairing,
                policy: policy,
                refusalLedger: context.refusals,
                unknownJournalObserver: context.unknownJournalObserver
            )
        },
        refusalLedger: HandshakeRefusalLedger? = nil,
        retirementCommitTestGate: (@Sendable (UInt64, RetirementCommitCaller) async -> Void)? = nil,
        stateEmissionTestObserver: @escaping @Sendable (TunnelState) -> Void = { _ in },
        redriveRequestTestObserver: @escaping @Sendable () -> Void = {}
    ) {
        self.pairing = pairing
        self.clientInfo = clientInfo
        self.policy = policy
        self.keepaliveInterval = policy.keepalive.interval
        self.refusals = refusalLedger ?? HandshakeRefusalLedger(
            credential: pairing.refusalCredential,
            store: EphemeralRefusalStore()
        )
        self.backoff = reconnectBackoff
        self.sleeper = sleeper
        self.upgradeSleeper = upgradeSleeper
        self.now = now
        self.makeSession = makeSession
        self.retirementCommitTestGate = retirementCommitTestGate
        self.stateEmissionTestObserver = stateEmissionTestObserver
        self.redriveRequestTestObserver = redriveRequestTestObserver

        let state = AsyncStream<TunnelState>.makeStream()
        self.stateStream = state.stream
        self.stateContinuation = state.continuation

        let mode = AsyncStream<ConnectionMode?>.makeStream()
        self.connectionModeStream = mode.stream
        self.connectionModeContinuation = mode.continuation

        let reconnect = AsyncStream<ReconnectStatus>.makeStream(bufferingPolicy: .bufferingNewest(1))
        self.reconnectStream = reconnect.stream
        self.reconnectContinuation = reconnect.continuation

        let sightings = AsyncStream<UnknownJournalSighting>.makeStream(bufferingPolicy: .bufferingNewest(32))
        self.sightingsStream = sightings.stream
        self.sightingsContinuation = sightings.continuation

        state.continuation.yield(.disconnected)
        mode.continuation.yield(nil)
    }

    public func attemptStateUpdates() -> AsyncStream<TunnelSupervisorAttemptState> {
        let (stream, continuation) = AsyncStream<TunnelSupervisorAttemptState>.makeStream(bufferingPolicy: .bufferingNewest(1))
        nextAttemptStateSubscriberID += 1
        let subscriberID = nextAttemptStateSubscriberID
        attemptStateSubscribers[subscriberID] = continuation
        continuation.yield(attemptState)
        continuation.onTermination = { [weak self] _ in
            Task {
                await self?.removeAttemptStateSubscriber(subscriberID)
            }
        }
        return stream
    }

    private func removeAttemptStateSubscriber(_ id: UInt64) {
        attemptStateSubscribers.removeValue(forKey: id)
    }

    @discardableResult
    public func connect(endpoints: [TransportEndpoint]) async throws -> ConnectedVia {
        guard !endpoints.isEmpty else {
            throw SessionError.unreachable
        }
        if let stop = await refusals.stop() {
            await presentStop(stop.sessionError)
            throw stop.sessionError
        }

        plannedEndpoints = endpoints
        switch lifecycle {
        case .running:
            if let currentVia {
                return currentVia
            }
            return try await establish(reason: nil, userInitiated: true)
        case .idle, .paused:
            lifecycle = .running
            pendingRedrive = nil
            redriveSourceToken = nil
            redriveTask?.cancel()
            redriveTask = nil
            cancelEstablishment()
            backoff.reset()
            pendingRetryStep = nil
            setReconnectStatus(nil)
        }

        return try await establish(reason: nil, userInitiated: true)
    }

    public func startLoopbackBridge(
        preferredPort: UInt16?,
        onPeerStreamReset: PeerStreamResetObserver? = nil
    ) async throws -> LoopbackBinding {
        guard let current = generation, lifecycle == .running else {
            throw LoopbackProxyError.listenerFailed("no active tunnel generation")
        }
        let binding = try await current.session.startLoopbackBridge(
            preferredPort: preferredPort,
            onPeerStreamReset: onPeerStreamReset
        )
        guard generation?.token == current.token, lifecycle == .running else {
            await current.session.stopLoopbackBridge()
            throw CancellationError()
        }
        hasActiveBridge = true
        return binding
    }

    public func stopLoopbackBridge() async {
        hasActiveBridge = false
        await generation?.session.stopLoopbackBridge()
    }

    public func disconnect() async {
        lifecycle = .idle
        hasActiveBridge = false
        cancelUpgrade()
        await disconnectDraining()
        pendingRedrive = nil
        redriveSourceToken = nil
        redriveTask?.cancel()
        redriveTask = nil
        cancelStabilityTimer()
        cancelEstablishment()
        connectingToken = nil
        bridgedReconnectToken = nil
        awaitingBridgedConnectedMarkerCount = 0
        backoff.reset()
        pendingRetryStep = nil
        setReconnectStatus(nil)
        currentVia = nil
        currentEndpoint = nil
        publishAttemptState(.idle)
        await clearGeneration(disconnect: true)
        setConnectionMode(nil)
        publish(.disconnected)
    }

    public func requestReconnect() async {
        guard lifecycle == .running else {
            return
        }
        let current = currentGenerationToken()
        let inFlight = redriveSourceToken.flatMap { source in
            current == lastPromotedToken && current != source ? nil : source
        }
        requestRedrive(reason: nil, userInitiated: false, sourceToken: inFlight ?? current)
    }

    public func requestUpgrade() async {
        guard lifecycle == .running, let current = generation, currentVia != nil, !upgradeDialing else {
            return
        }
        upgradeAttempts = 0
        scheduleUpgrade(from: current.token, connectedTo: currentEndpoint, immediately: true)
    }

    public func inboundActivitySnapshot() async -> UInt64 {
        guard let session = generation?.session else {
            return 0
        }
        return await session.inboundActivitySnapshot()
    }

    public func isTransferring(quiet: Duration, pendingLimit: Duration) async -> Bool {
        guard let session = generation?.session else {
            return false
        }
        return await session.isTransferring(quiet: quiet, pendingLimit: pendingLimit)
    }

    public func setKeepaliveInterval(_ interval: Duration) async {
        guard interval != keepaliveInterval else {
            return
        }
        keepaliveInterval = interval
        await generation?.session.setKeepaliveInterval(interval)
    }

    private func applyKeepaliveInterval(to session: any TunnelGeneration) async {
        var applied: Duration?
        while applied != keepaliveInterval {
            applied = keepaliveInterval
            await session.setKeepaliveInterval(keepaliveInterval)
        }
    }

    private func establish(
        reason: SessionError?,
        userInitiated: Bool,
        sourceToken: UInt64? = nil
    ) async throws -> ConnectedVia {
        let current = ensureEstablishment(reason: reason, userInitiated: userInitiated, sourceToken: sourceToken)
        do {
            let via = try await current.task.value
            clearEstablishment(token: current.token)
            return via
        } catch {
            clearEstablishment(token: current.token)
            throw error
        }
    }

    private func ensureEstablishment(
        reason: SessionError?,
        userInitiated: Bool,
        sourceToken: UInt64?
    ) -> Establishment {
        if let establishment {
            return establishment
        }

        nextEstablishmentToken += 1
        let token = nextEstablishmentToken
        let task = Task {
            try await self.connectUntilEstablished(
                reason: reason,
                userInitiated: userInitiated,
                sourceToken: sourceToken
            )
        }
        let establishment = Establishment(token: token, task: task)
        self.establishment = establishment
        return establishment
    }

    private func clearEstablishment(token: UInt64) {
        guard establishment?.token == token else { return }
        establishment = nil
    }

    private func cancelEstablishment() {
        establishment?.task.cancel()
        establishment = nil
    }

    private func connectUntilEstablished(
        reason: SessionError?,
        userInitiated: Bool,
        sourceToken: UInt64?
    ) async throws -> ConnectedVia {
        var nextReason = reason
        var nextUserInitiated = userInitiated
        var source = sourceToken
        while lifecycle == .running {
            if !nextUserInitiated {
                let step = consumeRetryStep()
                setReconnectStatus(ReconnectStatus(
                    reason: nextReason,
                    attempt: step.attempt,
                    retryAfter: step.delay,
                    terminalPause: false
                ))
                try await sleeper(step.delay)
                guard lifecycle == .running else {
                    throw SessionError.notConnected
                }
            } else {
                setReconnectStatus(ReconnectStatus(
                    reason: nextReason,
                    attempt: 1,
                    retryAfter: nil,
                    terminalPause: false
                ))
            }

            if let source, let via = supersedingCarrier(of: source) {
                setReconnectStatus(nil)
                publishAttemptState(.connected)
                return via
            }

            do {
                let via = try await startGeneration()
                setReconnectStatus(nil)
                return via
            } catch let error as SessionError {
                if Self.isTerminalPause(error) {
                    if lifecycle == .running {
                        await pause(error)
                    }
                    throw error
                }
                guard lifecycle == .running else {
                    throw SessionError.notConnected
                }
                publishRetryingUnavailable(error)
                nextReason = error
                nextUserInitiated = false
                source = generation != nil ? activeCarrierToken : nil
            }
        }
        throw SessionError.notConnected
    }

    private func supersedingCarrier(of source: UInt64) -> ConnectedVia? {
        guard lifecycle == .running,
              let current = generation,
              activeCarrierToken != source,
              generationFailure?.token != current.token else {
            return nil
        }
        return currentVia
    }

    private func startGeneration() async throws -> ConnectedVia {
        guard !plannedEndpoints.isEmpty else {
            throw SessionError.unreachable
        }

        // Post-bridge in-place reconnect on the established RustTunnelSession keeps
        // 127.0.0.1:<establishedLoopbackPort> continuously bound across carrier drops
        // and manual requestReconnect() calls.
        if hasActiveBridge, let current = generation, current.session.supportsInPlaceReconnect {
            return try await reconnectBridgedGeneration(current)
        }

        nextGenerationToken += 1
        let token = nextGenerationToken
        let session = await makeSession(pairing, clientInfo, policy, generationContext)
        guard lifecycle == .running, nextGenerationToken == token else {
            throw SessionError.notConnected
        }
        await installGeneration(session, token: token)
        await applyKeepaliveInterval(to: session)

        let plan = planner.plan(candidates: plannedEndpoints, now: now())
        connectingToken = token
        guard lifecycle == .running, nextGenerationToken == token else {
            connectingToken = nil
            throw SessionError.notConnected
        }
        publishAttemptState(.attempting)
        let connected: (via: ConnectedVia, endpoint: TransportEndpoint?)
        do {
            let via = try await session.connect(
                endpoints: plan.candidates,
                preferredEndpoint: plan.preferredEndpoint
            )
            let endpoint = await session.connectedEndpoint()
            guard generation?.token == token, lifecycle == .running else {
                throw SessionError.notConnected
            }
            if let failure = generationFailure, failure.token == token {
                throw failure.error
            }
            connectingToken = nil
            currentVia = via
            setConnectionMode(Self.connectionMode(for: via))
            connected = (via, endpoint)
        } catch let error as SessionError {
            if generationFailure?.token != token {
                generationFailure = (token: token, error: error)
            }
            planner.noteFailure(error, attemptedTrustedEndpoint: plan.preferredEndpoint)
            throw error
        } catch {
            if generationFailure?.token != token {
                generationFailure = (token: token, error: .unreachable)
            }
            planner.noteFailure(.unreachable, attemptedTrustedEndpoint: plan.preferredEndpoint)
            throw SessionError.unreachable
        }

        guard await commitRetiringGeneration(for: token, caller: .establishment) else {
            if let failure = generationFailure, failure.token == token {
                throw failure.error
            }
            throw SessionError.notConnected
        }
        publishAttemptState(.connected)
        currentEndpoint = connected.endpoint
        planner.noteConnected(endpoint: connected.endpoint, now: now())
        armStabilityTimer(for: token)
        scheduleUpgrade(from: token, connectedTo: connected.endpoint, immediately: false)
        supervisorLog.notice("supervisor connected generation=\(token, privacy: .public)")
        return connected.via
    }

    private func reconnectBridgedGeneration(_ current: Generation) async throws -> ConnectedVia {
        cancelStabilityTimer()
        cancelUpgrade()
        currentVia = nil
        currentEndpoint = nil
        await applyKeepaliveInterval(to: current.session)
        let plan = planner.plan(candidates: plannedEndpoints, now: now())
        connectingToken = current.token
        bridgedReconnectToken = current.token
        awaitingBridgedConnectedMarkerCount += 1
        generationFailure = nil
        publishAttemptState(.attempting)
        defer {
            if connectingToken == current.token {
                connectingToken = nil
            }
        }
        do {
            let (via, endpoint) = try await current.session.reconnectInPlace(
                endpoints: plan.candidates,
                preferredEndpoint: plan.preferredEndpoint
            )
            // No `await` after `reconnectInPlace` returns: update all supervisor state
            // atomically so an immediate post-reconnect drop cannot race or be swallowed.
            guard generation?.token == current.token, lifecycle == .running else {
                throw SessionError.notConnected
            }
            if let failure = generationFailure, failure.token == current.token {
                throw failure.error
            }
            connectingToken = nil
            nextGenerationToken += 1
            activeCarrierToken = nextGenerationToken
            lastPromotedToken = activeCarrierToken
            currentVia = via
            currentEndpoint = endpoint
            setConnectionMode(Self.connectionMode(for: via))
            publishAttemptState(.connected)
            planner.noteConnected(endpoint: endpoint, now: now())
            armStabilityTimer(for: current.token)
            scheduleUpgrade(from: current.token, connectedTo: endpoint, immediately: false)
            supervisorLog.notice("supervisor reconnected bridged generation=\(current.token, privacy: .public) carrier=\(self.activeCarrierToken, privacy: .public)")
            return via
        } catch let error as SessionError {
            if bridgedReconnectToken == current.token, awaitingBridgedConnectedMarkerCount > 0 {
                awaitingBridgedConnectedMarkerCount -= 1
                if awaitingBridgedConnectedMarkerCount == 0 {
                    bridgedReconnectToken = nil
                }
            }
            if generationFailure?.token != current.token {
                generationFailure = (token: current.token, error: error)
            }
            planner.noteFailure(error, attemptedTrustedEndpoint: plan.preferredEndpoint)
            throw error
        } catch {
            if bridgedReconnectToken == current.token, awaitingBridgedConnectedMarkerCount > 0 {
                awaitingBridgedConnectedMarkerCount -= 1
                if awaitingBridgedConnectedMarkerCount == 0 {
                    bridgedReconnectToken = nil
                }
            }
            if generationFailure?.token != current.token {
                generationFailure = (token: current.token, error: .unreachable)
            }
            planner.noteFailure(.unreachable, attemptedTrustedEndpoint: plan.preferredEndpoint)
            throw SessionError.unreachable
        }
    }

    private func installGeneration(_ session: any TunnelGeneration, token: UInt64) async {
        cancelStabilityTimer()
        cancelUpgrade()
        let outgoing = generation
        let shouldRetireOutgoing = outgoing.map { generationFailure?.token == $0.token } ?? false
        if shouldRetireOutgoing, retiringGeneration == nil, let outgoing {
            retireActiveGeneration(outgoing)
        } else {
            await clearActiveGeneration(disconnect: true)
        }
        generation = Generation(token: token, session: session)
        activeCarrierToken = token
        currentVia = nil
        currentEndpoint = nil
        generationFailure = nil
        stateTask = Task { [session] in
            for await state in session.stateUpdates {
                await self.handleChildState(state, token: token)
            }
        }
        modeTask = Task { [session] in
            for await mode in session.connectionModeUpdates {
                await self.handleChildMode(mode, token: token)
            }
        }
    }

    private func clearGeneration(disconnect: Bool) async {
        cancelStabilityTimer()
        await clearActiveGeneration(disconnect: disconnect)
        await clearRetiringGeneration(disconnect: disconnect)
    }

    private func retireActiveGeneration(_ outgoing: Generation) {
        let outgoingStateTask = stateTask
        stateTask = nil
        modeTask?.cancel()
        modeTask = nil
        generation = nil
        generationFailure = nil
        retiringGeneration = RetiringGeneration(generation: outgoing, stateTask: outgoingStateTask)
    }

    private func clearActiveGeneration(disconnect: Bool) async {
        stateTask?.cancel()
        stateTask = nil
        modeTask?.cancel()
        modeTask = nil
        let session = generation?.session
        let wasConnected = (attemptState == .connected)
        generation = nil
        generationFailure = nil
        if lifecycle == .running, wasConnected, session != nil {
            publishAttemptState(.unavailable(.replacing))
        }
        if disconnect {
            await session?.disconnect()
        }
    }

    private func isValidInstalledGeneration(_ token: UInt64) -> Bool {
        generation?.token == token &&
            lifecycle == .running &&
            generationFailure?.token != token
    }

    private func commitRetiringGeneration(
        for token: UInt64,
        caller: RetirementCommitCaller
    ) async -> Bool {
        guard isValidInstalledGeneration(token) else { return false }
        guard retiringGeneration != nil else { return true }
        if let retirementCommitTestGate {
            await retirementCommitTestGate(token, caller)
        }
        guard isValidInstalledGeneration(token) else { return false }
        guard let retiringGeneration else { return true }
        self.retiringGeneration = nil
        retiringGeneration.stateTask?.cancel()
        await retiringGeneration.generation.session.disconnect()
        return isValidInstalledGeneration(token)
    }

    private func clearRetiringGeneration(disconnect: Bool) async {
        guard let retiringGeneration else { return }
        self.retiringGeneration = nil
        retiringGeneration.stateTask?.cancel()
        if disconnect {
            await retiringGeneration.generation.session.disconnect()
        }
    }

    private func armStabilityTimer(for generationToken: UInt64) {
        cancelStabilityTimer()
        nextStabilityToken &+= 1
        let stabilityToken = nextStabilityToken
        activeStabilityToken = stabilityToken
        stabilityTask = Task {
            do {
                try await sleeper(Self.stableGenerationInterval)
            } catch {
                return
            }
            self.completeStabilityTimer(
                generationToken: generationToken,
                stabilityToken: stabilityToken
            )
        }
    }

    private func cancelStabilityTimer() {
        stabilityTask?.cancel()
        stabilityTask = nil
        activeStabilityToken = nil
    }

    private func completeStabilityTimer(generationToken: UInt64, stabilityToken: UInt64) {
        guard activeStabilityToken == stabilityToken,
              generation?.token == generationToken,
              lifecycle == .running,
              currentVia != nil else {
            return
        }
        if let failure = generationFailure, failure.token == generationToken {
            return
        }
        backoff.reset()
        pendingRetryStep = nil
        stabilityTask = nil
        activeStabilityToken = nil
        if let currentEndpoint, betterCandidates(than: currentEndpoint).isEmpty {
            upgradeAttempts = 0
        }
    }

    private func handleChildState(_ childState: TunnelState, token: UInt64) async {
        if generation?.token == token {
            await handleActiveChildState(childState, token: token)
            return
        }

        guard retiringGeneration?.generation.token == token,
              case .failed(let error) = childState,
              Self.isStop(error) else {
            return
        }
        await pause(error)
    }

    private func handleActiveChildState(_ childState: TunnelState, token: UInt64) async {
        switch childState {
        case .disconnected:
            break
        case .connecting, .tlsHandshaking, .awaitingBroker:
            publish(childState)
        case .connected(let via):
            if bridgedReconnectToken == token, awaitingBridgedConnectedMarkerCount > 0 {
                awaitingBridgedConnectedMarkerCount -= 1
                if awaitingBridgedConnectedMarkerCount == 0 {
                    bridgedReconnectToken = nil
                }
            }
            guard await commitRetiringGeneration(for: token, caller: .activeChildConnected) else {
                return
            }
            if let existing = currentVia, existing != via {
                nextGenerationToken += 1
                activeCarrierToken = nextGenerationToken
                lastPromotedToken = activeCarrierToken
                currentVia = via
                if case .lanDirect(let h, let p) = via {
                    currentEndpoint = plannedEndpoints.first(where: { $0.connectedVia == via })
                        ?? .lan(host: h, port: p, scope: "")
                } else if case .relay = via {
                    currentEndpoint = plannedEndpoints.first(where: { !$0.isDirect }) ?? currentEndpoint
                }
                setConnectionMode(Self.connectionMode(for: via))
            }
            publish(childState)
        case .failed(let error):
            // Ignore stale non-terminal drops from the outgoing carrier queued before the
            // bridged in-place reconnect's `.connected` marker drains from the FIFO stream.
            if !Self.isTerminalPause(error),
               bridgedReconnectToken == token,
               awaitingBridgedConnectedMarkerCount > 0 {
                return
            }
            currentVia = nil
            currentEndpoint = nil
            cancelUpgrade()
            let alreadyRecorded = generationFailure?.token == token
            generationFailure = (token: token, error: error)
            cancelStabilityTimer()
            if Self.isTerminalPause(error) {
                await pause(error)
                return
            }
            guard connectingToken != token else { return }
            guard !alreadyRecorded else { return }
            publishRetryingUnavailable(error)
            planner.noteFailure(error, attemptedTrustedEndpoint: nil)
            publish(.connecting(candidates: plannedEndpoints.map(\.connectedVia)))
            requestRedrive(reason: error, userInitiated: false, sourceToken: activeCarrierToken)
        }
    }

    private func handleChildMode(_ mode: ConnectionMode?, token: UInt64) async {
        guard generation?.token == token else { return }
        setConnectionMode(mode)
    }

    private func requestRedrive(reason: SessionError?, userInitiated: Bool, sourceToken: UInt64?) {
        guard lifecycle == .running else { return }
        if let redriveSourceToken, redriveSourceToken == sourceToken { return }
        if var request = pendingRedrive {
            request.merge(reason: reason, userInitiated: userInitiated, sourceToken: sourceToken)
            pendingRedrive = request
        } else {
            pendingRedrive = RedriveRequest(sourceToken: sourceToken, reason: reason, userInitiated: userInitiated)
        }
        redriveRequestTestObserver()
        guard redriveTask == nil else { return }
        redriveTask = Task {
            await self.runRedrive()
        }
    }

    private func runRedrive() async {
        while lifecycle == .running {
            guard let request = pendingRedrive else { break }
            pendingRedrive = nil
            redriveSourceToken = request.sourceToken
            do {
                _ = try await establish(
                    reason: request.reason,
                    userInitiated: request.userInitiated,
                    sourceToken: request.sourceToken
                )
            } catch {
                if !Self.isTerminalPause(error) {
                    supervisorLog.notice("supervisor redrive stopped")
                }
            }
            redriveSourceToken = nil
        }
        redriveTask = nil
    }

    private func pause(_ error: SessionError) async {
        guard lifecycle == .running else { return }
        if let stop = Self.stop(for: error) {
            await refusals.latch(stop)
            guard lifecycle == .running else { return }
        }
        lifecycle = .paused
        hasActiveBridge = false
        cancelUpgrade()
        await disconnectDraining()
        pendingRedrive = nil
        redriveSourceToken = nil
        redriveTask?.cancel()
        redriveTask = nil
        cancelStabilityTimer()
        cancelEstablishment()
        connectingToken = nil
        bridgedReconnectToken = nil
        awaitingBridgedConnectedMarkerCount = 0
        backoff.reset()
        pendingRetryStep = nil
        planner.noteTerminalPause()
        currentVia = nil
        currentEndpoint = nil
        publishAttemptState(.terminal(error.attemptFailureClass))
        await clearGeneration(disconnect: true)
        setConnectionMode(nil)
        setReconnectStatus(ReconnectStatus(
            reason: error,
            attempt: 1,
            retryAfter: nil,
            terminalPause: true
        ))
        publish(.failed(error))
    }

    private func betterCandidates(than endpoint: TransportEndpoint) -> [TransportEndpoint] {
        let currentRank = CandidateOrdering.rank(endpoint)
        return plannedEndpoints.filter { CandidateOrdering.rank($0) < currentRank }
    }

    private func cancelUpgrade() {
        upgradeTask?.cancel()
        upgradeTask = nil
    }

    private func scheduleUpgrade(from token: UInt64, connectedTo endpoint: TransportEndpoint?, immediately: Bool) {
        cancelUpgrade()
        guard policy.returnsToBetterPath, let endpoint, !betterCandidates(than: endpoint).isEmpty else {
            return
        }
        let delay = immediately
            ? Duration.zero
            : Self.upgradeDelays[min(upgradeAttempts, Self.upgradeDelays.count - 1)]
        let upgradeSleeper = upgradeSleeper
        upgradeTask = Task {
            if delay > .zero {
                do {
                    try await upgradeSleeper(delay)
                } catch {
                    return
                }
            }
            await self.attemptUpgrade(from: token)
        }
    }

    private func isCurrentHealthyGeneration(_ token: UInt64) -> Bool {
        !Task.isCancelled && lifecycle == .running && generation?.token == token && currentVia != nil
    }

    private func attemptUpgrade(from token: UInt64) async {
        guard isCurrentHealthyGeneration(token), let current = generation, let endpoint = currentEndpoint else {
            return
        }
        let better = betterCandidates(than: endpoint)
        guard !better.isEmpty else { return }
        upgradeAttempts += 1
        upgradeDialing = true
        defer { upgradeDialing = false }

        // On bridged RustTunnelSession, promote carrier in-place so the loopback
        // listener stays bound on the same port without dropping active requests.
        if current.session.supportsInPlaceReconnect {
            let outcome = (try? await current.session.upgradeInPlace(directEndpoints: better)) ?? .unreachable
            switch outcome {
            case .alreadyDirect:
                if currentEndpoint?.isDirect == false, isCurrentHealthyGeneration(token) {
                    if let ep = await current.session.connectedEndpoint(), ep.isDirect {
                        nextGenerationToken += 1
                        activeCarrierToken = nextGenerationToken
                        lastPromotedToken = activeCarrierToken
                        currentEndpoint = ep
                        currentVia = ep.connectedVia
                    }
                    setConnectionMode(.plDirect)
                }
                return
            case .stopped(let error):
                await pause(error)
                return
            case .upgraded(let via, let upgradedEndpoint):
                guard isCurrentHealthyGeneration(token) else { return }
                nextGenerationToken += 1
                activeCarrierToken = nextGenerationToken
                lastPromotedToken = activeCarrierToken
                currentVia = via
                currentEndpoint = upgradedEndpoint
                setConnectionMode(.plDirect)
                planner.noteConnected(endpoint: upgradedEndpoint, now: now())
                armStabilityTimer(for: token)
                publishAttemptState(.connected)
                publish(.connected(via: via))
                scheduleUpgrade(from: token, connectedTo: upgradedEndpoint, immediately: false)
                return
            case .unreachable:
                if isCurrentHealthyGeneration(token) {
                    scheduleUpgrade(from: token, connectedTo: endpoint, immediately: false)
                }
                return
            }
        }

        // Non-in-place fallback for test fake generations.
        let candidate = await makeSession(pairing, clientInfo, policy, generationContext)
        guard isCurrentHealthyGeneration(token) else {
            await candidate.disconnect()
            return
        }
        let via: ConnectedVia
        do {
            via = try await candidate.connect(endpoints: better, preferredEndpoint: nil)
        } catch {
            await candidate.disconnect()
            if let sessionError = error as? SessionError, Self.isStop(sessionError) {
                await pause(sessionError)
                return
            }
            if isCurrentHealthyGeneration(token) {
                scheduleUpgrade(from: token, connectedTo: endpoint, immediately: false)
            }
            return
        }
        let upgradedEndpoint = await candidate.connectedEndpoint()
        await applyKeepaliveInterval(to: candidate)
        guard isCurrentHealthyGeneration(token) else {
            await candidate.disconnect()
            return
        }
        promote(candidate, via: via, endpoint: upgradedEndpoint, replacing: current)
    }

    private func promote(
        _ session: any TunnelGeneration,
        via: ConnectedVia,
        endpoint: TransportEndpoint?,
        replacing old: Generation
    ) {
        cancelStabilityTimer()
        stateTask?.cancel()
        stateTask = nil
        modeTask?.cancel()
        modeTask = nil
        nextGenerationToken += 1
        let token = nextGenerationToken
        lastPromotedToken = token
        generation = Generation(token: token, session: session)
        activeCarrierToken = token
        generationFailure = nil
        currentVia = via
        currentEndpoint = endpoint
        stateTask = Task { [session] in
            var connected = false
            for await state in session.stateUpdates {
                if !connected {
                    if case .connected = state { connected = true }
                    continue
                }
                await self.handleChildState(state, token: token)
            }
        }
        modeTask = Task { [session] in
            for await mode in session.connectionModeUpdates where mode != nil {
                await self.handleChildMode(mode, token: token)
            }
        }
        drain(old)
        setConnectionMode(endpoint?.isDirect == false ? .plViaSpl : .plDirect)
        planner.noteConnected(endpoint: endpoint, now: now())
        armStabilityTimer(for: token)
        publishAttemptState(.connected)
        publish(.connected(via: via))
        scheduleUpgrade(from: token, connectedTo: endpoint, immediately: false)
    }

    private func drain(_ old: Generation) {
        let token = old.token
        let session = old.session
        let start = now()
        let now = now
        let poll = upgradeSleeper
        let task = Task {
            while true {
                let busy = await session.isTransferring(quiet: Self.drainQuiet, pendingLimit: Self.drainPendingLimit)
                if !busy || start.duration(to: now()) >= Self.drainCap { break }
                do { try await poll(Self.drainPoll) } catch { break }
            }
            await self.finishDrain(token)
        }
        draining[token] = (session, task)
    }

    private func finishDrain(_ token: UInt64) async {
        guard let entry = draining.removeValue(forKey: token) else { return }
        await entry.session.disconnect()
    }

    private func disconnectDraining() async {
        let entries = draining
        draining.removeAll()
        for (_, entry) in entries {
            entry.task.cancel()
            await entry.session.disconnect()
        }
    }

    private func publishAttemptState(_ new: TunnelSupervisorAttemptState) {
        guard new != attemptState else { return }
        attemptState = new
        for continuation in attemptStateSubscribers.values {
            continuation.yield(new)
        }
        supervisorLog.notice("supervisor attempt_state=\(String(describing: new), privacy: .public)")
    }

    private func publishRetryingUnavailable(_ error: SessionError) {
        let step = backoff.nextDelay()
        pendingRetryStep = step
        publishAttemptState(.unavailable(.retrying(
            failureClass: error.attemptFailureClass,
            attempt: step.attempt,
            retryAfter: step.delay
        )))
    }

    private func consumeRetryStep() -> ReconnectBackoff.Step {
        if let pending = pendingRetryStep {
            pendingRetryStep = nil
            return pending
        }
        return backoff.nextDelay()
    }

    private func publish(_ newState: TunnelState) {
        stateEmissionTestObserver(newState)
        stateContinuation.yield(newState)
        supervisorLog.notice("supervisor state=\(TunnelStateLogDescription.describe(newState), privacy: .public)")
    }

    private static func connectionMode(for via: ConnectedVia) -> ConnectionMode {
        switch via {
        case .lanDirect: .plDirect
        case .relay: .plViaSpl
        }
    }

    private func setConnectionMode(_ newMode: ConnectionMode?) {
        connectionMode = newMode
        connectionModeContinuation.yield(newMode)
    }

    private func setReconnectStatus(_ status: ReconnectStatus?) {
        reconnectStatus = status
        if let status {
            reconnectContinuation.yield(status)
        }
    }

    private func currentGenerationToken() -> UInt64? {
        generation != nil ? activeCarrierToken : connectingToken
    }

    private static func isTerminalPause(_ error: any Error) -> Bool {
        guard let error = error as? SessionError else { return false }
        return isTerminalPause(error)
    }

    private static func isTerminalPause(_ error: SessionError) -> Bool {
        switch error {
        case .authRefreshRequired, .notEntitled, .revoked, .refusalsExhausted:
            return true
        case .unreachable, .tlsFailed, .notConnected, .directKeepaliveMissed,
             .relayKeepaliveMissed, .transportFailed, .inboundClosed,
             .refused, .certificateUnknown, .unknownJournal:
            return false
        }
    }

    static func isStop(_ error: SessionError) -> Bool {
        stop(for: error) != nil
    }

    private static func stop(for error: SessionError) -> HandshakeStop? {
        switch error {
        case .revoked: .accessDenied
        case .refusalsExhausted: .refusalsExhausted
        default: nil
        }
    }

    private var generationContext: TunnelGenerationContext {
        let sightings = sightingsContinuation
        return TunnelGenerationContext(
            refusals: refusals,
            unknownJournalObserver: { sightings.yield($0) }
        )
    }

    private func presentStop(_ error: SessionError) async {
        if lifecycle == .running {
            await pause(error)
            return
        }
        let terminal = TunnelSupervisorAttemptState.terminal(error.attemptFailureClass)
        guard attemptState != terminal else { return }
        lifecycle = .paused
        hasActiveBridge = false
        cancelUpgrade()
        pendingRedrive = nil
        redriveSourceToken = nil
        redriveTask?.cancel()
        redriveTask = nil
        cancelEstablishment()
        connectingToken = nil
        bridgedReconnectToken = nil
        awaitingBridgedConnectedMarkerCount = 0
        backoff.reset()
        pendingRetryStep = nil
        planner.noteTerminalPause()
        currentVia = nil
        currentEndpoint = nil
        publishAttemptState(terminal)
        await clearGeneration(disconnect: true)
        setConnectionMode(nil)
        setReconnectStatus(ReconnectStatus(
            reason: error,
            attempt: 1,
            retryAfter: nil,
            terminalPause: true
        ))
        publish(.failed(error))
    }
}
