// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import os
import SolstoneSPL

/// Which durable observation a peer stream reset earns.
///
/// `streamLimitExceeded` is the journal telling us its carrier already holds as
/// many concurrent streams as it admits. Every other reason is some form of the
/// stream dying, which is what an owner already assumes when an upload fails —
/// so both are recorded, and only the pair makes the distinction readable.
internal func diagnosticEvidenceCode(forPeerStreamReset reason: ResetReason) -> DiagnosticEvidenceCode {
    reason == .streamLimitExceeded ? .tunnelStreamLimitRefused : .tunnelStreamReset
}

enum TunnelConnectionRoute: Sendable, Equatable {
    case lan
    case relay
}

struct TunnelTransportConnection: Sendable, Equatable {
    let localPort: Int
    let via: TunnelConnectionRoute
}

@MainActor
protocol TunnelTransporting: AnyObject, Sendable {
    var stateUpdates: AsyncStream<TunnelState> { get }
    var connectionModeUpdates: AsyncStream<ConnectionMode?> { get }
    var attemptStateUpdates: AsyncStream<TunnelSupervisorAttemptState> { get }
    /// Peers that answered where the paired journal was expected, for as long as this transport
    /// is connecting or connected. Delivered even when another path then connects.
    var unknownJournalSightings: AsyncStream<UnknownJournalSighting> { get }
    var connectionMode: ConnectionMode? { get }

    func connect(
        pairing: StoredPairing,
        candidates: [TransportEndpoint],
        onLocalProxyStart: (@MainActor (Bool) -> Void)?
    ) async throws -> TunnelTransportConnection
    func connect(
        pairing: StoredPairing,
        candidates: [TransportEndpoint],
        preferredPort: UInt16?,
        beforeLocalProxyStart: (@MainActor () async -> Bool)?,
        onLocalProxyStart: (@MainActor (Bool) -> Void)?
    ) async throws -> TunnelTransportConnection
    /// Releases the local loopback listener early during a live replacement so
    /// the replacement transport can rebind the pairing's remembered port.
    func stopLocalProxy() async
    func disconnect() async
    func requestReconnect() async
    /// Try the pairing's better paths without disturbing the working carrier.
    func requestUpgrade() async
    func inboundActivitySnapshot() async -> UInt64
    /// Whether a request is waiting on the journal, or the journal is still answering one.
    func isTransferring() async -> Bool
    /// Rests the keepalive, which then pings every eighteen seconds, or returns it to its
    /// usual cadence with a ping at once. Holds for this connection and every later one.
    func setKeepaliveResting(_ resting: Bool) async
}

extension TunnelTransporting {
    var unknownJournalSightings: AsyncStream<UnknownJournalSighting> {
        AsyncStream { $0.finish() }
    }

    func connect(
        pairing: StoredPairing,
        candidates: [TransportEndpoint]
    ) async throws -> TunnelTransportConnection {
        try await connect(pairing: pairing, candidates: candidates, onLocalProxyStart: nil)
    }

    func connect(
        pairing: StoredPairing,
        candidates: [TransportEndpoint],
        preferredPort: UInt16?,
        beforeLocalProxyStart: (@MainActor () async -> Bool)? = nil,
        onLocalProxyStart: (@MainActor (Bool) -> Void)? = nil
    ) async throws -> TunnelTransportConnection {
        try await connect(pairing: pairing, candidates: candidates, onLocalProxyStart: onLocalProxyStart)
    }

    func stopLocalProxy() async {}
}

protocol TunnelReconnecting: TunnelSessioning {
    var unknownJournalSightings: AsyncStream<UnknownJournalSighting> { get }
    func requestReconnect() async
    func requestUpgrade() async
    func attemptStateUpdates() async -> AsyncStream<TunnelSupervisorAttemptState>
    func isTransferring(quiet: Duration, pendingLimit: Duration) async -> Bool
    func setKeepaliveInterval(_ interval: Duration) async
    func startLoopbackBridge(
        preferredPort: UInt16?,
        onPeerStreamReset: PeerStreamResetObserver?
    ) async throws -> LoopbackBinding
    func stopLoopbackBridge() async
}

extension TunnelSupervisor: TunnelReconnecting {}
#if SOLSTONE_SPL2
extension KeyedTunnelSession: TunnelReconnecting {}

private actor MissingKeyedSlotSession: TunnelReconnecting {
    nonisolated let stateUpdates: AsyncStream<TunnelState> = AsyncStream { $0.finish() }
    nonisolated let connectionModeUpdates: AsyncStream<ConnectionMode?> = AsyncStream { $0.finish() }
    nonisolated let unknownJournalSightings: AsyncStream<UnknownJournalSighting> = AsyncStream { $0.finish() }
    var connectionMode: ConnectionMode? { nil }
    func connect(endpoints: [TransportEndpoint]) async throws -> ConnectedVia { throw SessionError.notConnected }
    func disconnect() async {}
    func inboundActivitySnapshot() async -> UInt64 { 0 }
    func requestReconnect() async {}
    func requestUpgrade() async {}
    func attemptStateUpdates() async -> AsyncStream<TunnelSupervisorAttemptState> { AsyncStream { $0.finish() } }
    func isTransferring(quiet: Duration, pendingLimit: Duration) async -> Bool { false }
    func setKeepaliveInterval(_ interval: Duration) async {}
    func startLoopbackBridge(preferredPort: UInt16?, onPeerStreamReset: PeerStreamResetObserver?) async throws -> LoopbackBinding {
        throw SessionError.notConnected
    }
    func stopLoopbackBridge() async {}
}
#endif

@MainActor
final class SPLTunnelTransport: TunnelTransporting {
    private var stateContinuations: [UUID: AsyncStream<TunnelState>.Continuation] = [:]
    private var connectionModeContinuations: [UUID: AsyncStream<ConnectionMode?>.Continuation] = [:]
    private var attemptContinuations: [UUID: AsyncStream<TunnelSupervisorAttemptState>.Continuation] = [:]
    private var sightingContinuations: [UUID: AsyncStream<UnknownJournalSighting>.Continuation] = [:]
    private var lastState: TunnelState = .disconnected
    private var lastAttemptState: TunnelSupervisorAttemptState = .idle
    private(set) var connectionMode: ConnectionMode?

    var stateUpdates: AsyncStream<TunnelState> {
        AsyncStream { continuation in
            let id = UUID()
            self.stateContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.stateContinuations.removeValue(forKey: id)
                }
            }
            continuation.yield(self.lastState)
        }
    }

    var connectionModeUpdates: AsyncStream<ConnectionMode?> {
        AsyncStream { continuation in
            let id = UUID()
            self.connectionModeContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.connectionModeContinuations.removeValue(forKey: id)
                }
            }
            continuation.yield(self.connectionMode)
        }
    }

    var attemptStateUpdates: AsyncStream<TunnelSupervisorAttemptState> {
        AsyncStream { continuation in
            let id = UUID()
            self.attemptContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.attemptContinuations.removeValue(forKey: id)
                }
            }
            continuation.yield(self.lastAttemptState)
        }
    }

    /// Subscribe before connecting: a sighting is delivered once, to whoever is listening.
    var unknownJournalSightings: AsyncStream<UnknownJournalSighting> {
        AsyncStream { continuation in
            let id = UUID()
            self.sightingContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.sightingContinuations.removeValue(forKey: id)
                }
            }
        }
    }

    /// How long a silent carrier may stay quiet before it counts as gone: a ping
    /// every 2 s, and loss once five go unanswered (about 10 s). Wi-Fi, VPN and
    /// relay paths routinely stall for a second or two; a tighter limit tore down
    /// carriers that were still working, and every teardown redials every path.
    /// While a request is waiting on the journal the library still allows up to
    /// 30 s. The relay path is watched too, because a relay tunnel can end
    /// without the close ever reaching this side.
    ///
    /// A carrier on a worse path than the pairing offers (the relay, or a VPN
    /// address when the LAN address answers again) moves back to the better
    /// path once it connects, without cutting requests in flight.
    static let sessionPolicy = SessionPolicy(
        keepalive: KeepalivePolicy(interval: .seconds(2), missedLimit: 5, runsOnRelayPath: true),
        returnsToBetterPath: true
    )
    /// The resting cadence. Loss still takes five unanswered pings, so a path that
    /// goes dark while resting is found in minutes, not seconds; a request starting
    /// ends the rest, and the ping sent then is counted with the ones already missed.
    static let restingKeepaliveInterval: Duration = .seconds(18)
    /// A request counts as in flight while the journal spoke on it this recently,
    /// or while it has waited this long at most for an answer.
    private static let transferQuiet: Duration = .seconds(5)
    private static let transferPendingLimit: Duration = .seconds(30)

    typealias ProxyStarter = @Sendable (any TunnelReconnecting, UInt16?, PeerStreamResetObserver?) async throws -> LoopbackBinding

    private let clientInfo: SPLClientInfo
    private let policy: SessionPolicy
    private let onPeerStreamReset: PeerStreamResetObserver?
    private let makeSession: @Sendable (StoredPairing, SPLClientInfo, SessionPolicy) -> any TunnelReconnecting
    private let startProxy: ProxyStarter
    private let onFallbackNotice: @Sendable (String) -> Void

    private var generation: UInt64 = 0
    private var session: (any TunnelReconnecting)?
    private var stateForwardTask: Task<Void, Never>?
    private var connectionModeForwardTask: Task<Void, Never>?
    private var attemptStateForwardTask: Task<Void, Never>?
    private var sightingForwardTask: Task<Void, Never>?
    private var keepaliveResting = false

    #if SOLSTONE_SPL2
    init(
        clientInfo: SPLClientInfo = SPLRuntime.clientInfo,
        policy: SessionPolicy = SPLTunnelTransport.sessionPolicy,
        keyedSlot: KeyedPairingSlot? = SPLPairingKeychain.sharedKeyedSlot,
        onPeerStreamReset: PeerStreamResetObserver? = nil,
        makeSession: (@Sendable (StoredPairing, SPLClientInfo, SessionPolicy) -> any TunnelReconnecting)? = nil,
        startProxy: @escaping ProxyStarter = { session, preferredPort, onPeerStreamReset in
            try await session.startLoopbackBridge(preferredPort: preferredPort, onPeerStreamReset: onPeerStreamReset)
        },
        onFallbackNotice: @escaping @Sendable (String) -> Void = { reason in
            Logger.journal.notice("loopback: preferred port fallback reason=\(reason, privacy: .public)")
        }
    ) {
        self.clientInfo = clientInfo
        self.policy = policy
        self.onPeerStreamReset = onPeerStreamReset
        self.makeSession = makeSession ?? { pairing, info, sessionPolicy in
            if pairing.isKeyed {
                guard let keyedSlot else {
                    return MissingKeyedSlotSession()
                }
                return KeyedTunnelSession(pairing: pairing, slot: keyedSlot, policy: sessionPolicy)
            }
            return TunnelSupervisor(pairing: pairing, clientInfo: info, policy: sessionPolicy, refusalStore: SPLPairingKeychain.refusalStore)
        }
        self.startProxy = startProxy
        self.onFallbackNotice = onFallbackNotice
    }
    #else
    init(
        clientInfo: SPLClientInfo = SPLRuntime.clientInfo,
        policy: SessionPolicy = SPLTunnelTransport.sessionPolicy,
        onPeerStreamReset: PeerStreamResetObserver? = nil,
        makeSession: @escaping @Sendable (StoredPairing, SPLClientInfo, SessionPolicy) -> any TunnelReconnecting = {
            TunnelSupervisor(pairing: $0, clientInfo: $1, policy: $2, refusalStore: SPLPairingKeychain.refusalStore)
        },
        startProxy: @escaping ProxyStarter = { session, preferredPort, onPeerStreamReset in
            try await session.startLoopbackBridge(preferredPort: preferredPort, onPeerStreamReset: onPeerStreamReset)
        },
        onFallbackNotice: @escaping @Sendable (String) -> Void = { reason in
            Logger.journal.notice("loopback: preferred port fallback reason=\(reason, privacy: .public)")
        }
    ) {
        self.clientInfo = clientInfo
        self.policy = policy
        self.onPeerStreamReset = onPeerStreamReset
        self.makeSession = makeSession
        self.startProxy = startProxy
        self.onFallbackNotice = onFallbackNotice
    }
    #endif

    static func fallbackReason(for fallback: LoopbackBinding.Fallback) -> String {
        switch fallback {
        case .preferredPortInUse:
            return "port-in-use"
        case .preferredPortFailed:
            return "bind-failed"
        }
    }

    func connect(
        pairing: StoredPairing,
        candidates: [TransportEndpoint],
        onLocalProxyStart: (@MainActor (Bool) -> Void)? = nil
    ) async throws -> TunnelTransportConnection {
        try await connect(
            pairing: pairing,
            candidates: candidates,
            preferredPort: nil,
            beforeLocalProxyStart: nil,
            onLocalProxyStart: onLocalProxyStart
        )
    }

    func connect(
        pairing: StoredPairing,
        candidates: [TransportEndpoint],
        preferredPort: UInt16?,
        beforeLocalProxyStart: (@MainActor () async -> Bool)? = nil,
        onLocalProxyStart: (@MainActor (Bool) -> Void)? = nil
    ) async throws -> TunnelTransportConnection {
        let capturedGeneration = generation
        let session = activeSession(for: pairing)
        await applyKeepaliveInterval(to: session)
        _ = try await session.connect(endpoints: candidates)
        guard generation == capturedGeneration, !Task.isCancelled else {
            await session.disconnect()
            throw CancellationError()
        }
        let mode = await session.connectionMode
        guard generation == capturedGeneration, !Task.isCancelled else {
            await session.disconnect()
            throw CancellationError()
        }
        connectionMode = mode
        if let beforeLocalProxyStart {
            let shouldProceed = await beforeLocalProxyStart()
            guard shouldProceed, generation == capturedGeneration, !Task.isCancelled else {
                await session.disconnect()
                throw CancellationError()
            }
        }
        // A refused stream leaves the carrier up and reaches URLSession as a
        // bare -1005, so the observer is the only thing that can tell an owner
        // afterwards which of the two happened.
        onLocalProxyStart?(true)
        defer { onLocalProxyStart?(false) }
        do {
            let normalizedPreferred = preferredPort.flatMap { $0 == 0 ? nil : $0 }
            let binding = try await startProxy(session, normalizedPreferred, onPeerStreamReset)
            guard generation == capturedGeneration, !Task.isCancelled else {
                await session.stopLoopbackBridge()
                await session.disconnect()
                throw CancellationError()
            }
            if let fallback = binding.fallback {
                onFallbackNotice(Self.fallbackReason(for: fallback))
            }
            return TunnelTransportConnection(
                localPort: Int(binding.port),
                via: Self.route(for: connectionMode)
            )
        } catch {
            await session.stopLoopbackBridge()
            throw error
        }
    }

    func stopLocalProxy() async {
        await session?.stopLoopbackBridge()
    }

    func disconnect() async {
        generation &+= 1
        let oldSession = session
        session = nil
        stateForwardTask?.cancel()
        stateForwardTask = nil
        connectionModeForwardTask?.cancel()
        connectionModeForwardTask = nil
        attemptStateForwardTask?.cancel()
        attemptStateForwardTask = nil
        sightingForwardTask?.cancel()
        sightingForwardTask = nil

        connectionMode = nil
        lastState = .disconnected
        lastAttemptState = .idle
        stateContinuations.values.forEach { $0.finish() }
        stateContinuations.removeAll()
        connectionModeContinuations.values.forEach { $0.finish() }
        connectionModeContinuations.removeAll()
        attemptContinuations.values.forEach { $0.finish() }
        attemptContinuations.removeAll()
        sightingContinuations.values.forEach { $0.finish() }
        sightingContinuations.removeAll()

        // Retire reconnect eligibility first inside `disconnect()`, which transitions
        // lifecycle to `.idle` before tearing down the loopback bridge and carrier.
        await oldSession?.disconnect()
    }

    func requestReconnect() async {
        await session?.requestReconnect()
    }

    func requestUpgrade() async {
        await session?.requestUpgrade()
    }

    func inboundActivitySnapshot() async -> UInt64 {
        guard let session else {
            return 0
        }
        return await session.inboundActivitySnapshot()
    }

    func isTransferring() async -> Bool {
        guard let session else {
            return false
        }
        return await session.isTransferring(quiet: Self.transferQuiet, pendingLimit: Self.transferPendingLimit)
    }

    func setKeepaliveResting(_ resting: Bool) async {
        guard resting != keepaliveResting else { return }
        keepaliveResting = resting
        guard let session else { return }
        await applyKeepaliveInterval(to: session)
    }

    private var keepaliveInterval: Duration {
        keepaliveResting ? Self.restingKeepaliveInterval : policy.keepalive.interval
    }

    /// Returns only once the session holds the current cadence, even if it changed
    /// while the session was being told.
    private func applyKeepaliveInterval(to session: any TunnelReconnecting) async {
        var applied: Duration?
        while applied != keepaliveInterval {
            let interval = keepaliveInterval
            applied = interval
            await session.setKeepaliveInterval(interval)
        }
    }

    private func activeSession(for pairing: StoredPairing) -> any TunnelReconnecting {
        if let session {
            return session
        }

        let session = makeSession(pairing, clientInfo, policy)
        self.session = session
        observe(session)
        observeConnectionMode(session)
        observeAttemptState(session)
        observeSightings(session)
        return session
    }

    private func observeSightings(_ session: any TunnelReconnecting) {
        sightingForwardTask?.cancel()
        let capturedGeneration = generation
        let sightings = session.unknownJournalSightings
        sightingForwardTask = Task { @MainActor [weak self] in
            for await sighting in sightings {
                guard let self, self.generation == capturedGeneration, !Task.isCancelled else { return }
                self.sightingContinuations.values.forEach { $0.yield(sighting) }
            }
        }
    }

    private func observe(_ session: any TunnelSessioning) {
        stateForwardTask?.cancel()
        let capturedGeneration = generation
        stateForwardTask = Task { @MainActor [weak self] in
            for await state in session.stateUpdates {
                guard let self, self.generation == capturedGeneration, !Task.isCancelled else { return }
                self.lastState = state
                self.stateContinuations.values.forEach { $0.yield(state) }
            }
            guard let self, self.generation == capturedGeneration, !Task.isCancelled else { return }
            self.stateContinuations.values.forEach { $0.finish() }
            self.stateContinuations.removeAll()
        }
    }

    private func observeConnectionMode(_ session: any TunnelSessioning) {
        connectionModeForwardTask?.cancel()
        let capturedGeneration = generation
        connectionModeForwardTask = Task { @MainActor [weak self] in
            for await mode in session.connectionModeUpdates {
                guard let self, self.generation == capturedGeneration, !Task.isCancelled else { return }
                self.connectionMode = mode
                self.connectionModeContinuations.values.forEach { $0.yield(mode) }
            }
            guard let self, self.generation == capturedGeneration, !Task.isCancelled else { return }
            self.connectionModeContinuations.values.forEach { $0.finish() }
            self.connectionModeContinuations.removeAll()
        }
    }

    private func observeAttemptState(_ session: any TunnelReconnecting) {
        attemptStateForwardTask?.cancel()
        let capturedGeneration = generation
        attemptStateForwardTask = Task { @MainActor [weak self] in
            let stream = await session.attemptStateUpdates()
            for await attemptState in stream {
                guard let self, self.generation == capturedGeneration, !Task.isCancelled else { return }
                self.lastAttemptState = attemptState
                self.attemptContinuations.values.forEach { $0.yield(attemptState) }
            }
            guard let self, self.generation == capturedGeneration, !Task.isCancelled else { return }
            self.attemptContinuations.values.forEach { $0.finish() }
            self.attemptContinuations.removeAll()
        }
    }

    private static func route(for mode: ConnectionMode?) -> TunnelConnectionRoute {
        switch mode {
        case .plDirect:
            return .lan
        case .plViaSpl, nil:
            return .relay
        }
    }
}
