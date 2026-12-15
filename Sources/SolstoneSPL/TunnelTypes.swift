// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import os

private let transportLog = SPLLogging.logger(for: .transport)

// MARK: - SessionError

public enum SessionError: Error, Equatable, Sendable {
    case unreachable
    case tlsFailed(String)
    case revoked
    case refused
    case certificateUnknown
    case unknownJournal
    case refusalsExhausted
    case authRefreshRequired
    case notEntitled
    case notConnected
    case directKeepaliveMissed
    case relayKeepaliveMissed
    case transportFailed(String)
    case inboundClosed(fault: String?)
}

// MARK: - Policies

public struct KeepalivePolicy: Sendable, Equatable {
    public let interval: Duration
    public let missedLimit: Int
    public let deferralLimit: Duration
    public let runsOnRelayPath: Bool

    public init(
        interval: Duration = .milliseconds(500),
        missedLimit: Int = 3,
        deferralLimit: Duration = .seconds(30),
        runsOnRelayPath: Bool = false
    ) {
        self.interval = interval
        self.missedLimit = missedLimit
        self.deferralLimit = deferralLimit
        self.runsOnRelayPath = runsOnRelayPath
    }
}

public struct RacePolicy: Sendable, Equatable {
    public let stagger: Duration
    public let loserGrace: Duration
    public let budget: Duration
    public let directConnectTimeout: Duration
    public let relayOpenTimeout: Duration
    public let heldRelayTimeout: Duration

    public init(
        stagger: Duration = .milliseconds(50),
        loserGrace: Duration = .milliseconds(250),
        budget: Duration = .seconds(15),
        directConnectTimeout: Duration = .seconds(5),
        relayOpenTimeout: Duration = .seconds(12),
        heldRelayTimeout: Duration = .seconds(600)
    ) {
        self.stagger = stagger
        self.loserGrace = loserGrace
        self.budget = budget
        self.directConnectTimeout = directConnectTimeout
        self.relayOpenTimeout = relayOpenTimeout
        self.heldRelayTimeout = heldRelayTimeout
    }
}

public struct ProbeWatchdogPolicy: Sendable, Equatable {
    public let healthyInterval: Duration
    public let degradedInterval: Duration
    public let silentFailureLimit: Int
    public let activeInboundFailureLimit: Int
    public let forcedReconnectDegradedIntervalCap: Duration
    public let jitterRange: ClosedRange<Double>

    public init(
        healthyInterval: Duration,
        degradedInterval: Duration = .seconds(5),
        silentFailureLimit: Int = 3,
        activeInboundFailureLimit: Int = 6,
        forcedReconnectDegradedIntervalCap: Duration = .seconds(120),
        jitterRange: ClosedRange<Double> = 0.75...1.25
    ) {
        self.healthyInterval = healthyInterval
        self.degradedInterval = degradedInterval
        self.silentFailureLimit = silentFailureLimit
        self.activeInboundFailureLimit = activeInboundFailureLimit
        self.forcedReconnectDegradedIntervalCap = forcedReconnectDegradedIntervalCap
        self.jitterRange = jitterRange
    }
}

public struct SessionPolicy: Sendable, Equatable {
    public let race: RacePolicy
    public let keepalive: KeepalivePolicy
    public let returnsToBetterPath: Bool

    public init(
        race: RacePolicy = RacePolicy(),
        keepalive: KeepalivePolicy = KeepalivePolicy(),
        returnsToBetterPath: Bool = false
    ) {
        self.race = race
        self.keepalive = keepalive
        self.returnsToBetterPath = returnsToBetterPath
    }
}

// MARK: - Backoff & ProbeWatchdog

public struct ReconnectBackoff: Sendable {
    public struct Step: Sendable, Equatable {
        public let attempt: Int
        public let delay: Duration
    }

    public enum Schedule: Sendable, Equatable {
        case table([Duration])
        case exponential(initial: Duration, multiplier: Double, cap: Duration)

        public static let defaultTable: [Duration] = [
            .seconds(1),
            .seconds(5),
            .seconds(10),
            .seconds(30),
        ]

        public static let `default`: Schedule = .table(defaultTable)

        func delay(forAttempt attempt: Int) -> Duration {
            let clampedAttempt = max(attempt, 1)
            switch self {
            case .table(let table):
                guard !table.isEmpty else {
                    return .seconds(0)
                }
                let index = min(clampedAttempt - 1, table.count - 1)
                return table[index]
            case .exponential(let initial, let multiplier, let cap):
                var delay = initial
                if clampedAttempt > 1 {
                    for _ in 2...clampedAttempt {
                        delay = minDuration(scaledDuration(delay, by: multiplier), cap)
                    }
                }
                return delay
            }
        }
    }

    public static let defaultJitterRange = 0.75...1.25

    private let schedule: Schedule
    private let jitterRange: ClosedRange<Double>
    private let random: @Sendable (ClosedRange<Double>) -> Double
    private var nextAttempt = 1

    public init(
        schedule: Schedule = .default,
        jitterRange: ClosedRange<Double> = defaultJitterRange,
        random: @escaping @Sendable (ClosedRange<Double>) -> Double = { Double.random(in: $0) }
    ) {
        self.schedule = schedule
        self.jitterRange = jitterRange
        self.random = random
    }

    public mutating func reset() {
        nextAttempt = 1
    }

    public mutating func nextDelay() -> Step {
        let attempt = nextAttempt
        nextAttempt += 1
        return Step(
            attempt: attempt,
            delay: jitteredDuration(
                schedule.delay(forAttempt: attempt),
                range: jitterRange,
                random: random
            )
        )
    }
}

public enum ProbeHealth: Sendable, Equatable {
    case unknown
    case healthy
    case degraded
}

public enum ProbeAction: Sendable, Equatable {
    case none
    case reconnect
}

public struct ProbeWatchdogVerdict: Sendable, Equatable {
    public let health: ProbeHealth
    public let action: ProbeAction
    public let nextInterval: Duration

    init(health: ProbeHealth, action: ProbeAction, nextInterval: Duration) {
        self.health = health
        self.action = action
        self.nextInterval = nextInterval
    }
}

public struct ProbeWatchdog: Sendable {
    private let policy: ProbeWatchdogPolicy
    private let random: @Sendable (ClosedRange<Double>) -> Double
    private var consecutiveFailures = 0
    private var consecutiveForcedReconnects = 0

    public init(
        policy: ProbeWatchdogPolicy,
        random: @escaping @Sendable (ClosedRange<Double>) -> Double = { Double.random(in: $0) }
    ) {
        self.policy = policy
        self.random = random
    }

    public mutating func noteConnectionEstablished() {
        consecutiveFailures = 0
    }

    public mutating func evaluate(
        probeSucceeded: Bool,
        inboundAdvanced: Bool,
        activeLocalTransfers: Int
    ) -> ProbeWatchdogVerdict {
        if probeSucceeded {
            consecutiveFailures = 0
            consecutiveForcedReconnects = 0
            return ProbeWatchdogVerdict(
                health: .healthy,
                action: .none,
                nextInterval: jitteredDuration(
                    policy.healthyInterval,
                    range: policy.jitterRange,
                    random: random
                )
            )
        }

        consecutiveFailures += 1
        let failureLimit = inboundAdvanced ? policy.activeInboundFailureLimit : policy.silentFailureLimit
        let shouldReconnect = consecutiveFailures >= failureLimit
        let health: ProbeHealth = consecutiveFailures >= 2 ? .degraded : .unknown

        if shouldReconnect {
            consecutiveFailures = 0
            consecutiveForcedReconnects += 1
        }

        return ProbeWatchdogVerdict(
            health: health,
            action: shouldReconnect ? .reconnect : .none,
            nextInterval: intervalForFailedProbe()
        )
    }

    private func intervalForFailedProbe() -> Duration {
        if consecutiveFailures == 0 {
            return jitteredDuration(
                policy.healthyInterval,
                range: policy.jitterRange,
                random: random
            )
        }
        return jitteredDuration(
            degradedInterval(),
            range: policy.jitterRange,
            random: random
        )
    }

    private func degradedInterval() -> Duration {
        var interval = policy.degradedInterval
        for _ in 0..<consecutiveForcedReconnects {
            interval = minDuration(scaledDuration(interval, by: 2), policy.forcedReconnectDegradedIntervalCap)
        }
        return minDuration(interval, policy.forcedReconnectDegradedIntervalCap)
    }
}

func jitteredDuration(
    _ duration: Duration,
    range: ClosedRange<Double>,
    random: @Sendable (ClosedRange<Double>) -> Double
) -> Duration {
    scaledDuration(duration, by: random(range))
}

func scaledDuration(_ duration: Duration, by multiplier: Double) -> Duration {
    let components = duration.components
    let nanoseconds = Double(components.seconds) * 1_000_000_000
        + Double(components.attoseconds) / 1_000_000_000
    return .nanoseconds(Int64((nanoseconds * multiplier).rounded()))
}

func minDuration(_ lhs: Duration, _ rhs: Duration) -> Duration {
    lhs <= rhs ? lhs : rhs
}

func durationMilliseconds(_ duration: Duration) -> UInt64 {
    let components = duration.components
    let ms = components.seconds * 1_000 + components.attoseconds / 1_000_000_000_000_000
    return UInt64(max(1, ms))
}

// MARK: - TransportEndpoint, State & Session Protocols

public enum TransportEndpoint: Sendable, Equatable {
    case lan(host: String, port: Int, scope: String, unpinnedInterface: Bool)
    case relay(endpoint: URL, instanceID: String, deviceToken: String)

    public static func lan(host: String, port: Int, scope: String) -> TransportEndpoint {
        .lan(host: host, port: port, scope: scope, unpinnedInterface: false)
    }

    public static func candidates(for pairing: StoredPairing) -> [TransportEndpoint] {
        let local = pairing.localEndpoints.flatMap { endpoint -> [TransportEndpoint] in
            let pinned = TransportEndpoint.lan(host: endpoint.host, port: endpoint.port, scope: endpoint.scope)
            guard TunnelAddressClassifier.isRFC1918IPv4Literal(endpoint.host) else {
                return [pinned]
            }
            return [
                pinned,
                TransportEndpoint.lan(
                    host: endpoint.host,
                    port: endpoint.port,
                    scope: endpoint.scope,
                    unpinnedInterface: true
                ),
            ]
        }

        guard case .enrolled(let deviceToken, _) = pairing.relayEnrollment else {
            transportLog.debug("relay transport unavailable; using lan candidates only")
            return local
        }

        guard !deviceToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            transportLog.debug("relay device token blank; using lan candidates only")
            return local
        }

        guard let relayEndpointURL = URL(string: pairing.relayEndpoint),
              let relayEndpoint = try? RelayEndpoint(relayEndpointURL) else {
            transportLog.error("relay endpoint invalid; using lan candidates only")
            return local
        }

        return local + [
            .relay(
                endpoint: relayEndpoint.url,
                instanceID: pairing.instanceID,
                deviceToken: deviceToken
            ),
        ]
    }

    var isDirect: Bool {
        if case .lan = self { return true }
        return false
    }

    var unpinnedInterface: Bool {
        guard case .lan(_, _, _, let unpinned) = self else { return false }
        return unpinned
    }

    var displayScope: String {
        guard case .lan(_, _, let scope, _) = self else { return "" }
        return scope
    }

    var logDescription: String {
        switch self {
        case .lan(let host, let port, _, _):
            let mode = unpinnedInterface ? " unpinned=true" : ""
            return "lan \(host):\(port) scope=\(displayScope)\(mode)"
        case .relay(let endpoint, _, _):
            let scheme = endpoint.scheme ?? "unknown"
            let host = endpoint.host ?? "unknown"
            let port = endpoint.port.map(String.init) ?? "default"
            return "relay \(scheme)://\(host):\(port)"
        }
    }

    public var connectedVia: ConnectedVia {
        switch self {
        case .lan(let host, let port, _, _):
            return .lanDirect(host: host, port: port)
        case .relay(let endpoint, _, _):
            return .relay(endpoint: endpoint)
        }
    }
}

public enum ConnectedVia: Sendable, Equatable {
    case lanDirect(host: String, port: Int)
    case relay(endpoint: URL)
}

public enum ConnectionMode: Sendable, Equatable {
    case plDirect
    case plViaSpl
}

public enum TunnelState: Sendable, Equatable {
    case disconnected
    case connecting(candidates: [ConnectedVia])
    case tlsHandshaking(via: ConnectedVia)
    case awaitingBroker(via: ConnectedVia)
    case connected(via: ConnectedVia)
    case failed(SessionError)
}

public protocol TunnelSessioning: Sendable {
    nonisolated var stateUpdates: AsyncStream<TunnelState> { get }
    nonisolated var connectionModeUpdates: AsyncStream<ConnectionMode?> { get }
    var connectionMode: ConnectionMode? { get async }

    @discardableResult
    func connect(endpoints: [TransportEndpoint]) async throws -> ConnectedVia
    func disconnect() async
    func inboundActivitySnapshot() async -> UInt64
}

// MARK: - Attempt & Unavailability State

public enum TunnelAttemptRoute: Sendable, Equatable {
    case directPinned
    case directUnpinned
    case relay
}

public enum TunnelAttemptFailureClass: Sendable, Equatable {
    case unreachable
    case tls
    case authRefreshRequired
    case notEntitled
    case revoked
    case refused
    case certificateUnknown
    case unknownJournal
    case refusalsExhausted
    case transport
    case other
}

public enum TunnelAttemptPhase: Sendable, Equatable {
    case started
    case waitingForBroker(elapsedMilliseconds: Int)
    case transportReady(elapsedMilliseconds: Int)
    case selected(elapsedMilliseconds: Int)
    case failed(TunnelAttemptFailureClass, elapsedMilliseconds: Int)
    case cancelled(elapsedMilliseconds: Int)
}

public struct TunnelAttemptEvent: Sendable, Equatable {
    public let route: TunnelAttemptRoute
    public let ordinal: Int
    public let phase: TunnelAttemptPhase

    public init(route: TunnelAttemptRoute, ordinal: Int, phase: TunnelAttemptPhase) {
        self.route = route
        self.ordinal = ordinal
        self.phase = phase
    }
}

public protocol TunnelAttemptObserving: Sendable {
    nonisolated var attemptUpdates: AsyncStream<TunnelAttemptEvent> { get }
}

public enum TunnelSupervisorAttemptState: Sendable, Equatable, CustomStringConvertible {
    case idle
    case attempting
    case unavailable(TunnelSupervisorUnavailability)
    case connected
    case terminal(TunnelAttemptFailureClass)

    public var description: String {
        switch self {
        case .idle:
            return "idle"
        case .attempting:
            return "attempting"
        case .unavailable(let unavailability):
            return "unavailable(\(unavailability))"
        case .connected:
            return "connected"
        case .terminal(let failureClass):
            return "terminal(\(failureClass))"
        }
    }
}

public enum TunnelSupervisorUnavailability: Sendable, Equatable, CustomStringConvertible {
    case retrying(failureClass: TunnelAttemptFailureClass, attempt: Int, retryAfter: Duration)
    case replacing

    public var description: String {
        switch self {
        case .retrying(let failureClass, let attempt, let retryAfter):
            return "retrying(failureClass: \(failureClass), attempt: \(attempt), retryAfter: \(retryAfter))"
        case .replacing:
            return "replacing"
        }
    }
}

extension SessionError {
    var attemptFailureClass: TunnelAttemptFailureClass {
        switch self {
        case .unreachable:
            .unreachable
        case .tlsFailed:
            .tls
        case .authRefreshRequired:
            .authRefreshRequired
        case .notEntitled:
            .notEntitled
        case .revoked:
            .revoked
        case .refused:
            .refused
        case .certificateUnknown:
            .certificateUnknown
        case .unknownJournal:
            .unknownJournal
        case .refusalsExhausted:
            .refusalsExhausted
        case .transportFailed, .inboundClosed, .directKeepaliveMissed, .relayKeepaliveMissed:
            .transport
        case .notConnected:
            .other
        }
    }
}

// MARK: - UnknownJournalSighting, CandidateOrdering, DialPlanner, ReconnectStatus

public struct UnknownJournalSighting: Sendable, Equatable {
    public let dialled: ConnectedVia
    public let claimedJournalID: String?

    public init(dialled: ConnectedVia, claimedJournalID: String?) {
        self.dialled = dialled
        self.claimedJournalID = claimedJournalID
    }
}

public enum CandidateOrdering {
    public static func sorted(
        _ endpoints: [TransportEndpoint],
        preferredEndpoint: TransportEndpoint? = nil
    ) -> [TransportEndpoint] {
        endpoints.enumerated()
            .sorted { lhs, rhs in
                let leftPreferred = lhs.element == preferredEndpoint ? 0 : 1
                let rightPreferred = rhs.element == preferredEndpoint ? 0 : 1
                if leftPreferred != rightPreferred {
                    return leftPreferred < rightPreferred
                }
                let leftRank = rank(lhs.element)
                let rightRank = rank(rhs.element)
                if leftRank == rightRank {
                    return lhs.offset < rhs.offset
                }
                return leftRank < rightRank
            }
            .map(\.element)
    }

    static func rank(_ endpoint: TransportEndpoint) -> Int {
        switch endpoint {
        case .lan(let host, _, _, _):
            if TunnelAddressClassifier.isRFC1918IPv4Literal(host), !endpoint.unpinnedInterface {
                return 0
            }
            if TunnelAddressClassifier.isIPv6ULA(host) {
                return 1
            }
            if TunnelAddressClassifier.isRFC1918IPv4Literal(host), endpoint.unpinnedInterface {
                return 3
            }
            return 2
        case .relay:
            return 4
        }
    }
}

struct DialPlan: Sendable, Equatable {
    let candidates: [TransportEndpoint]
    let preferredEndpoint: TransportEndpoint?
}

struct DialPlanner: Sendable {
    private let trustWindow: Duration
    private var trustedDirectEndpoint: TransportEndpoint?
    private var trustExpiresAt: ContinuousClock.Instant?
    private var relayOnlyNextCycle = false

    init(trustWindow: Duration = .seconds(5)) {
        self.trustWindow = trustWindow
    }

    mutating func plan(
        candidates: [TransportEndpoint],
        now: ContinuousClock.Instant
    ) -> DialPlan {
        if relayOnlyNextCycle {
            relayOnlyNextCycle = false
            let relayCandidates = candidates.filter { !$0.isDirect }
            return DialPlan(
                candidates: relayCandidates.isEmpty ? candidates : relayCandidates,
                preferredEndpoint: nil
            )
        }

        guard let trustedDirectEndpoint, let trustExpiresAt else {
            return DialPlan(candidates: candidates, preferredEndpoint: nil)
        }

        guard now < trustExpiresAt, candidates.contains(trustedDirectEndpoint) else {
            clearTrustedDirect()
            return DialPlan(candidates: candidates, preferredEndpoint: nil)
        }

        return DialPlan(candidates: candidates, preferredEndpoint: trustedDirectEndpoint)
    }

    mutating func noteConnected(endpoint: TransportEndpoint?, now: ContinuousClock.Instant) {
        guard let endpoint, endpoint.isDirect else {
            clearTrustedDirect()
            return
        }
        trustedDirectEndpoint = endpoint
        trustExpiresAt = now.advanced(by: trustWindow)
    }

    mutating func noteFailure(_ error: SessionError, attemptedTrustedEndpoint: TransportEndpoint?) {
        if attemptedTrustedEndpoint != nil {
            clearTrustedDirect()
        }
        if error == .directKeepaliveMissed {
            clearTrustedDirect()
            relayOnlyNextCycle = true
        }
    }

    mutating func noteTerminalPause() {
        clearTrustedDirect()
        relayOnlyNextCycle = false
    }

    private mutating func clearTrustedDirect() {
        trustedDirectEndpoint = nil
        trustExpiresAt = nil
    }
}

public struct ReconnectStatus: Sendable, Equatable {
    public let reason: SessionError?
    public let attempt: Int
    public let retryAfter: Duration?
    public let terminalPause: Bool

    init(
        reason: SessionError?,
        attempt: Int,
        retryAfter: Duration?,
        terminalPause: Bool
    ) {
        self.reason = reason
        self.attempt = attempt
        self.retryAfter = retryAfter
        self.terminalPause = terminalPause
    }
}

enum TunnelStateLogDescription {
    static func describe(_ state: TunnelState) -> String {
        switch state {
        case .disconnected:
            return "disconnected"
        case .connecting(let candidates):
            return "connecting candidates=\(describe(candidates))"
        case .tlsHandshaking(let via):
            return "tls_handshaking via=\(describe(via))"
        case .awaitingBroker(let via):
            return "awaiting_broker via=\(describe(via))"
        case .connected(let via):
            return "connected via=\(describe(via))"
        case .failed(let error):
            return "failed error=\(describe(error))"
        }
    }

    static func describe(_ candidates: [ConnectedVia]) -> String {
        candidates.map { describe($0) }.joined(separator: ", ")
    }

    static func describe(_ via: ConnectedVia) -> String {
        switch via {
        case .lanDirect(let host, let port):
            return "lan \(host):\(port)"
        case .relay(let endpoint):
            let scheme = endpoint.scheme ?? "unknown"
            let host = endpoint.host ?? "unknown"
            let port = endpoint.port.map(String.init) ?? "default"
            return "relay \(scheme)://\(host):\(port)"
        }
    }

    static func describe(_ error: SessionError) -> String {
        switch error {
        case .unreachable: "unreachable"
        case .tlsFailed: "tlsFailed"
        case .revoked: "revoked"
        case .refused: "refused"
        case .certificateUnknown: "certificateUnknown"
        case .unknownJournal: "unknownJournal"
        case .refusalsExhausted: "refusalsExhausted"
        case .authRefreshRequired: "authRefreshRequired"
        case .notEntitled: "notEntitled"
        case .notConnected: "notConnected"
        case .directKeepaliveMissed: "directKeepaliveMissed"
        case .relayKeepaliveMissed: "relayKeepaliveMissed"
        case .transportFailed: "transportFailed"
        case .inboundClosed: "inboundClosed"
        }
    }
}
