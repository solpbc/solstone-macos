// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Crypto
import Foundation
import ImportArchiveBridge
import os
import Security

/// One app-owned loopback address for the lifetime of a pairing. The
/// task-local applies only to starting an ordinary bridge, including both
/// kinds of tunnel session. Control sessions remain independent.
public final class JournalOriginReservation: Sendable {
    @TaskLocal public static var current: JournalOriginReservation?
    fileprivate let handle: UInt64

    public init() { handle = sol_origin_create() }

    public func release() async {
        await withCheckedContinuation { continuation in
            SPLFFI.queue.async { [handle] in
                sol_origin_release(handle)
                continuation.resume()
            }
        }
    }

    deinit {
        SPLFFI.queue.async { [handle] in sol_origin_release(handle) }
    }
}

private let sessionLog = SPLLogging.logger(for: .session)

// MARK: - In-Place Upgrade Outcome

enum InPlaceUpgradeOutcome: Sendable, Equatable {
    case alreadyDirect
    case upgraded(via: ConnectedVia, endpoint: TransportEndpoint?)
    case unreachable
    case stopped(SessionError)
}

// MARK: - FFI Wire DTOs for Session / Bridge / Events

struct FFIKeepaliveRequest: Encodable, Sendable, Equatable {
    let interval_ms: UInt64
    let deadline_ms: UInt64
    let missed_limit: UInt32
    let run_on_relay: Bool
}

struct FFIInitialRefusalsRequest: Encodable, Sendable, Equatable {
    let refusals: UInt32
    let last_counted_unix_ms: Int64?
    let stop: String?
}

struct FFISessionCreateRequest: Encodable, Sendable {
    let credential: FFICredential
    let mode: String
    let max_direct_attempts: Int
    let max_relay_attempts: Int
    let auto_refresh: Bool
    let strict_https_relay: Bool
    let no_redial_on_drop: Bool
    let keepalive: FFIKeepaliveRequest
    let initial_refusals: FFIInitialRefusalsRequest?
    let now_unix_ms: Int64?
    let direct_verdict_timeout_ms: UInt64
    let relay_verdict_timeout_ms: UInt64
}

private struct FFISessionCreateResponse: Decodable, Sendable {
    let session_id: UInt64
}

private struct FFIVerdictTimeoutRequest: Encodable, Sendable {
    let verdict_timeout_ms: UInt64?
}

struct FFISessionConnectResponse: Decodable, Sendable {
    let route: String
    let endpoint: String?
}

private struct FFIUpdateEndpointsRequest: Encodable, Sendable {
    let endpoints: [FFIEndpointAddr]
}

private struct FFIUpdateRelayRequest: Encodable, Sendable {
    let relay_origin: String?
    let device_token: String?

    private enum CodingKeys: String, CodingKey {
        case relay_origin
        case device_token
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let relay_origin {
            try container.encode(relay_origin, forKey: .relay_origin)
        } else {
            try container.encodeNil(forKey: .relay_origin)
        }
        if let device_token {
            try container.encode(device_token, forKey: .device_token)
        } else {
            try container.encodeNil(forKey: .device_token)
        }
    }
}

private struct FFIStartBridgeRequest: Encodable, Sendable {
    let port: UInt16
    let preferred_port_fallback: Bool
    let preferred_port_retry_ms: UInt64
    let capability_cookie_name: String
    let upstream_cookie_prefix: String
    let observer_header_name: String
    let protocol_version_header_name: String
    let endpoint_hosts: [String]
    let fixed_capability: String
    let disable_bootstrap: Bool
    let capability_gate: Bool
    let refusal_header_name: String
    let stream_all_responses: Bool
    let max_request_body_bytes: UInt64
}

private struct FFIStartBridgeResponse: Decodable, Sendable {
    let port: UInt16
    let used_preferred: Bool
    let fallback_reason: String?
}

struct FFIUpgradeResponse: Decodable, Sendable {
    let outcome: String
    let endpoint: String?
    let unknown_journal: FFIAbiError.UnknownJournalDetail?
    let alert_code: UInt8?
    let stopped: String?
}

struct FFISessionStatusResponse: Decodable, Sendable {
    let connected: Bool
    let route: String?
    let endpoint: String?
    let inbound_activity: UInt64
    let is_poisoned: Bool
    let bridge_port: UInt16?
    let unknown_journals: [FFIAbiError.UnknownJournalDetail]?
}

private struct FFITransferringResponse: Decodable, Sendable {
    let transferring: Bool
}

private struct FFIAckResponse: Decodable, Sendable {}

struct FFISessionEvent: Decodable, Sendable {
    let type: String
    // state_changed
    let connected: Bool?
    let route: String?
    let endpoint: String?
    let terminal_reason: String?
    // attempt_event
    let ordinal: Int?
    let phase: String?
    let failure_class: String?
    let alert_code: UInt8?
    let relay_close: UInt16?
    let relay_status: UInt16?
    // unknown_journal
    let address: String?
    let jid: String?
    // peer_stream_reset
    let stream_id: UInt32?
    let reason: String?
    let code: UInt8?
}

private struct FFIPollEventsResponse: Decodable, Sendable {
    let events: [FFISessionEvent]
}

struct FFIWaitEventsResponse: Decodable, Sendable {
    let events: [FFISessionEvent]
    let closed: Bool
}

enum SPLSessionFFI {
    static let maxRequestBodyBytes: UInt64 = 4_296_015_872 // ~4 GiB
    static let preferredPortRetryMs: UInt64 = 2_000
    static let eventBatchLimit = 64

    static func startLoopbackBridge(
        sessionID sid: UInt64,
        preferredPort: UInt16?,
        capability: LoopbackCapability
    ) async throws -> LoopbackBinding {
        let request = FFIStartBridgeRequest(
            port: preferredPort ?? 0,
            preferred_port_fallback: true,
            preferred_port_retry_ms: preferredPortRetryMs,
            capability_cookie_name: LoopbackCapability.cookieName,
            upstream_cookie_prefix: "",
            observer_header_name: "",
            protocol_version_header_name: "",
            endpoint_hosts: [],
            fixed_capability: capability.token,
            disable_bootstrap: true,
            capability_gate: true,
            refusal_header_name: "X-SPL-Loopback-Refused",
            stream_all_responses: true,
            max_request_body_bytes: maxRequestBodyBytes
        )
        do {
            let owner = JournalOriginReservation.current
            let resp = try await SPLFFI.callAsync(request, as: FFIStartBridgeResponse.self) { ptr, len in
                if let owner { return sol_origin_serve(owner.handle, sid, ptr, len) }
                return spl_session_start_bridge(sid, ptr, len)
            }
            guard resp.port != 0 else {
                throw LoopbackProxyError.listenerMissingPort
            }
            let fallback: LoopbackBinding.Fallback?
            if let preferredPort, preferredPort != 0, !resp.used_preferred {
                let reason = resp.fallback_reason ?? ""
                let lowered = reason.lowercased()
                if lowered == "addr_in_use" || lowered.contains("in use") || lowered.contains("in_use") || lowered.contains("eaddrinuse") || lowered.contains("addrinuse") {
                    fallback = .preferredPortInUse
                } else {
                    fallback = .preferredPortFailed(reason.isEmpty ? "bind failed" : reason)
                }
            } else {
                fallback = nil
            }
            return LoopbackBinding(port: resp.port, fallback: fallback)
        } catch let error as LoopbackProxyError {
            throw error
        } catch let error as FFIAbiError {
            throw LoopbackProxyError.listenerFailed(error.message)
        }
    }

    static func stopLoopbackBridge(sessionID sid: UInt64) async {
        _ = try? await SPLFFI.callAsyncScalar(as: FFIAckResponse.self) {
            spl_session_stop_bridge(sid)
        }
    }

    static func setKeepalive(sessionID sid: UInt64, interval: Duration, policy: KeepalivePolicy) async throws {
        let ms = durationMilliseconds(interval)
        let req = FFIKeepaliveRequest(
            interval_ms: ms,
            deadline_ms: ms,
            missed_limit: UInt32(max(1, policy.missedLimit)),
            run_on_relay: policy.runsOnRelayPath
        )
        _ = try await SPLFFI.callAsync(req, as: FFIAckResponse.self) { ptr, len in
            spl_session_set_keepalive(sid, ptr, len)
        }
    }

    static func status(sessionID sid: UInt64, nowMs: Int64) -> FFISessionStatusResponse? {
        try? SPLFFI.callSyncScalar(as: FFISessionStatusResponse.self) {
            spl_session_status(sid, nowMs)
        }
    }

    static func isTransferring(sessionID sid: UInt64, quiet: Duration, pendingLimit: Duration) -> Bool {
        let quietMs = durationMilliseconds(quiet)
        let pendingMs = durationMilliseconds(pendingLimit)
        guard let resp = try? SPLFFI.callSyncScalar(as: FFITransferringResponse.self, invoke: {
            spl_session_is_transferring(sid, quietMs, pendingMs)
        }) else {
            return false
        }
        return resp.transferring
    }

    static func waitEvents(sessionID sid: UInt64, max: Int = eventBatchLimit, timeoutMs: UInt64 = .max) async throws -> FFIWaitEventsResponse {
        try await SPLFFI.callAsyncScalar(as: FFIWaitEventsResponse.self) {
            spl_session_wait_events(sid, max, timeoutMs)
        }
    }

    static func requestReconnect(sessionID sid: UInt64) async throws -> FFISessionConnectResponse {
        try await SPLFFI.callAsync(
            FFIVerdictTimeoutRequest(verdict_timeout_ms: nil),
            as: FFISessionConnectResponse.self
        ) { ptr, len in
            spl_session_request_reconnect(sid, ptr, len)
        }
    }

    static func shutdown(sessionID sid: UInt64) async {
        _ = try? await SPLFFI.callAsyncScalar(as: FFIAckResponse.self) {
            spl_session_shutdown(sid)
        }
    }

    static func destroy(sessionID sid: UInt64) async {
        _ = try? await SPLFFI.callAsyncScalar(as: FFIAckResponse.self) {
            spl_session_destroy(sid)
        }
    }
}

// MARK: - RustTunnelSession

/// Persistent Rust-backed SPL/1 session actor wrapping one `spl_client` `session_id`.
///
/// Design invariants:
/// - Lazy `spl_session_create` inside `connect(endpoints:preferredEndpoint:)` scoped
///   strictly to the caller-supplied `candidates` subset (omitting relay credentials
///   whenever `.relay` is absent).
/// - Always sets `"auto_refresh": false`, `"no_redial_on_drop": true`, `"strict_https_relay": true`,
///   `max_direct_attempts: 1`, `max_relay_attempts: 1`, and Mac `KeepalivePolicy` (`run_on_relay`,
///   `missed_limit`, `deadline_ms == interval_ms`).
/// - Runs a single blocking `spl_session_wait_events` pump per `session_id` on `SPLFFI.queue`
///   (zero idle wakeups) so `PeerStreamReset`, `UnknownJournal`, post-Finished verdicts, and
///   unexpected carrier drops surface immediately while idle or bridged.
/// - Feeds every inner TLS verdict into Swift's single authoritative `HandshakeRefusalLedger`;
///   whenever the ledger latches a stop (including a 7th spaced refusal during `connect`,
///   `reconnectInPlace`, or `upgradeInPlace`), immediately calls `spl_session_shutdown`.
/// - On `disconnect()`, executes `stopLoopbackBridge` -> single-owner `spl_session_shutdown`
///   (waking `wait_events`) -> await pump exit -> final non-blocking `spl_session_poll_events`
///   drain -> `spl_session_destroy`.
actor RustTunnelSession: TunnelGeneration {
    nonisolated var supportsInPlaceReconnect: Bool { true }

    nonisolated var stateUpdates: AsyncStream<TunnelState> { stateStream }
    nonisolated var connectionModeUpdates: AsyncStream<ConnectionMode?> { connectionModeStream }

    private(set) var connectionMode: ConnectionMode?

    static let emptyPollEventsPayload: StaticString = #"{"ok":true,"value":{"events":[]}}"#

    private let pairing: StoredPairing
    private let policy: SessionPolicy
    private let refusals: HandshakeRefusalLedger
    private let unknownJournalObserver: @Sendable (UnknownJournalSighting) -> Void
    private let capability: LoopbackCapability

    private let stateStream: AsyncStream<TunnelState>
    private let stateContinuation: AsyncStream<TunnelState>.Continuation
    private let connectionModeStream: AsyncStream<ConnectionMode?>
    private let connectionModeContinuation: AsyncStream<ConnectionMode?>.Continuation

    private var sessionID: UInt64?
    private var keepaliveInterval: Duration
    private var lastPushedKeepalive: Duration?
    private var pushingKeepalive = false
    private var currentConnectedEndpoint: TransportEndpoint?
    private var currentCandidates: [TransportEndpoint] = []
    private var relayEndpointURL: URL?
    private var bridgeBound = false
    private var onPeerStreamReset: PeerStreamResetObserver?
    private var eventPumpTask: Task<Void, Never>?
    private var eventPumpSessionID: UInt64?
    private var tearingDownSessionID: UInt64?
    private var activeTeardownTask: Task<Void, Never>?
    private var inFlightPumpBatchCount = 0
    private var pumpBatchWaiters: [CheckedContinuation<Void, Never>] = []
    private var pendingPumpStop: HandshakeStop?
    private var isConnectedCarrier = false
    private var suppressDropEvents = false
    private var disconnected = false
    private var reportedUnknownJournals: Set<String> = []
    #if DEBUG || SOLSTONE_TEST_SUPPORT
    private let autoStartEventPump: Bool
    private var beforeReconnectRequestHook: (@Sendable () async -> Void)?
    private var onWaitForInFlightPumpBatchesHook: (@Sendable () -> Void)?

    func setReconnectHooksForTesting(
        beforeReconnectRequest: (@Sendable () async -> Void)? = nil,
        onWaitForInFlightPumpBatches: (@Sendable () -> Void)? = nil
    ) {
        self.beforeReconnectRequestHook = beforeReconnectRequest
        self.onWaitForInFlightPumpBatchesHook = onWaitForInFlightPumpBatches
    }
    #endif

    init(
        pairing: StoredPairing,
        policy: SessionPolicy,
        refusalLedger: HandshakeRefusalLedger,
        unknownJournalObserver: @escaping @Sendable (UnknownJournalSighting) -> Void,
        capability: LoopbackCapability = .process
    ) {
        self.pairing = pairing
        self.policy = policy
        self.keepaliveInterval = policy.keepalive.interval
        self.refusals = refusalLedger
        self.unknownJournalObserver = unknownJournalObserver
        self.capability = capability
        #if DEBUG || SOLSTONE_TEST_SUPPORT
        self.autoStartEventPump = true
        #endif

        let state = AsyncStream<TunnelState>.makeStream()
        self.stateStream = state.stream
        self.stateContinuation = state.continuation

        let mode = AsyncStream<ConnectionMode?>.makeStream()
        self.connectionModeStream = mode.stream
        self.connectionModeContinuation = mode.continuation
    }

    #if DEBUG || SOLSTONE_TEST_SUPPORT
    init(
        pairing: StoredPairing,
        policy: SessionPolicy,
        refusalLedger: HandshakeRefusalLedger,
        unknownJournalObserver: @escaping @Sendable (UnknownJournalSighting) -> Void,
        capability: LoopbackCapability = .process,
        autoStartEventPump: Bool
    ) {
        self.pairing = pairing
        self.policy = policy
        self.keepaliveInterval = policy.keepalive.interval
        self.refusals = refusalLedger
        self.unknownJournalObserver = unknownJournalObserver
        self.capability = capability
        self.autoStartEventPump = autoStartEventPump

        let state = AsyncStream<TunnelState>.makeStream()
        self.stateStream = state.stream
        self.stateContinuation = state.continuation

        let mode = AsyncStream<ConnectionMode?>.makeStream()
        self.connectionModeStream = mode.stream
        self.connectionModeContinuation = mode.continuation
    }
    #endif

    // MARK: - Deterministic Request Builder (exposed internally for unit tests)

    static func buildSessionCreateRequest(
        pairing: StoredPairing,
        candidates: [TransportEndpoint],
        preferredEndpoint: TransportEndpoint?,
        policy: SessionPolicy,
        keepaliveInterval: Duration,
        initialRefusals: HandshakeRefusalRecord?,
        nowUnixMs: Int64?
    ) throws -> FFISessionCreateRequest {
        guard !pairing.isKeyed else {
            throw SessionError.tlsFailed("keyed pairing requires keyed session")
        }
        let sorted = CandidateOrdering.sorted(candidates, preferredEndpoint: preferredEndpoint)
        var directAddrs: [FFIEndpointAddr] = []
        var seenDirect: Set<String> = []
        var relayOrigin: String?
        var deviceToken: String?

        for candidate in sorted {
            switch candidate {
            case .lan(let host, let port, _, _):
                guard (1...65535).contains(port) else { continue }
                let key = "\(host):\(port)"
                if seenDirect.insert(key).inserted {
                    directAddrs.append(FFIEndpointAddr(host: host, port: UInt16(port)))
                }
            case .relay(let endpoint, _, let token):
                if relayOrigin == nil {
                    guard let canonical = try? RelayEndpoint.canonicalHTTPSOriginString(from: endpoint) else {
                        throw SessionError.unreachable
                    }
                    relayOrigin = canonical
                    deviceToken = token
                }
            }
        }

        let hasDirect = !directAddrs.isEmpty
        let hasRelay = relayOrigin != nil && deviceToken != nil
        guard hasDirect || hasRelay else {
            throw SessionError.unreachable
        }
        // Always keep mode = "auto" with max_direct_attempts = 1 and max_relay_attempts = 1
        // because TransportClient's DialPolicy flags are immutable for the session's lifetime.
        // Candidate scoping is enforced via endpoints ([] opens 0 direct sockets) and
        // live_relay (nil relay_origin/device_token marks relay ineligible with 0 relay dials),
        // allowing bridged sessions to upgrade relay -> direct or adopt a renewed relay token
        // in place without stranding the established loopback port.
        let mode = "auto"

        guard let headCA = (try? CertChain.certificates(fromPEM: pairing.caChainPEM))?.first else {
            throw SessionError.tlsFailed("invalid ca chain")
        }
        let caDER = SecCertificateCopyData(headCA) as Data
        let caFPBytes = Array(SHA256.hash(data: caDER))
        let caChainBlocks = CertChain.splitPEMCertificates(pairing.caChainPEM)
        guard !caChainBlocks.isEmpty else {
            throw SessionError.tlsFailed("empty ca chain")
        }

        let credential = FFICredential(
            client_key_pem: pairing.clientKeyPEM,
            client_cert_pem: pairing.clientCertPEM,
            ca_chain_pem: caChainBlocks,
            ca_fp_prefix: caFPBytes,
            instance_id: pairing.instanceID,
            home_label: pairing.homeLabel,
            endpoints: directAddrs,
            home_attestation: nil,
            local_endpoints: nil,
            relay_origin: relayOrigin,
            device_token: deviceToken,
            device_token_expires_at: nil
        )

        let keepaliveMs = durationMilliseconds(keepaliveInterval)
        let keepalive = FFIKeepaliveRequest(
            interval_ms: keepaliveMs,
            deadline_ms: keepaliveMs,
            missed_limit: UInt32(max(1, policy.keepalive.missedLimit)),
            run_on_relay: policy.keepalive.runsOnRelayPath
        )

        let ffiInitialRefusals: FFIInitialRefusalsRequest? = initialRefusals.map { record in
            let stop = record.stop.map { value -> String in
                switch value {
                case .accessDenied: "tls_access_denied"
                case .refusalsExhausted: "refusals_exhausted"
                }
            }
            return FFIInitialRefusalsRequest(
                refusals: UInt32(clamping: max(0, record.refusals)),
                last_counted_unix_ms: record.lastCountedAt.map { Int64($0.timeIntervalSince1970 * 1000.0) },
                stop: stop
            )
        }

        return FFISessionCreateRequest(
            credential: credential,
            mode: mode,
            max_direct_attempts: 1,
            max_relay_attempts: 1,
            auto_refresh: false,
            strict_https_relay: true,
            no_redial_on_drop: true,
            keepalive: keepalive,
            initial_refusals: ffiInitialRefusals,
            now_unix_ms: nowUnixMs,
            direct_verdict_timeout_ms: durationMilliseconds(policy.race.directConnectTimeout),
            relay_verdict_timeout_ms: durationMilliseconds(policy.race.relayOpenTimeout)
        )
    }

    // MARK: - TunnelSessioning / TunnelGeneration

    @discardableResult
    func connect(endpoints: [TransportEndpoint]) async throws -> ConnectedVia {
        try await connect(endpoints: endpoints, preferredEndpoint: nil)
    }

    @discardableResult
    func connect(
        endpoints: [TransportEndpoint],
        preferredEndpoint: TransportEndpoint?
    ) async throws -> ConnectedVia {
        guard !endpoints.isEmpty else {
            throw SessionError.unreachable
        }

        // Release any prior Rust session handle before snapshotting refusals and creating a
        // fresh session so trailing terminal verdicts from `prior` are captured and no FFI
        // handle is leaked on repeated `connect()` calls.
        if sessionID != nil || activeTeardownTask != nil {
            await teardownActiveSession()
        }

        let refusalSeed = await refusals.synchronizedSeedSnapshot()
        if let stop = refusalSeed.stop {
            publish(.failed(stop.sessionError))
            throw stop.sessionError
        }

        disconnected = false
        currentCandidates = endpoints
        relayEndpointURL = endpoints.compactMap { ep -> URL? in
            if case .relay(let url, _, _) = ep { return url }
            return nil
        }.first

        publish(.connecting(candidates: endpoints.map(\.connectedVia)))

        let createdKeepalive = keepaliveInterval
        let createReq = try Self.buildSessionCreateRequest(
            pairing: pairing,
            candidates: endpoints,
            preferredEndpoint: preferredEndpoint,
            policy: policy,
            keepaliveInterval: createdKeepalive,
            initialRefusals: refusalSeed.record,
            nowUnixMs: Int64(refusalSeed.now.timeIntervalSince1970 * 1000.0)
        )

        let created: FFISessionCreateResponse
        do {
            created = try await SPLFFI.callAsync(createReq, as: FFISessionCreateResponse.self) { ptr, len in
                spl_session_create(ptr, len)
            }
        } catch let error as FFIAbiError {
            let mapped = mapSessionError(error)
            publish(.failed(mapped))
            throw mapped
        }

        if disconnected || Task.isCancelled {
            _ = try? await SPLFFI.callAsyncScalar(as: FFIAckResponse.self) {
                spl_session_destroy(created.session_id)
            }
            throw CancellationError()
        }

        self.sessionID = created.session_id
        let sid = created.session_id
        self.lastPushedKeepalive = createdKeepalive
        if keepaliveInterval != createdKeepalive {
            await flushKeepaliveInterval()
        }

        suppressDropEvents = true
        defer { suppressDropEvents = false }

        do {
            let resp = try await SPLFFI.callAsync(
                FFIVerdictTimeoutRequest(verdict_timeout_ms: nil),
                as: FFISessionConnectResponse.self
            ) { ptr, len in
                spl_session_connect(sid, ptr, len)
            }
            if disconnected || Task.isCancelled || sessionID != sid {
                throw CancellationError()
            }
            let drain = await drainEventsAndApply(sessionID: sid, allowDropSignal: false)
            let status = drainStatusUnknownJournals(sessionID: sid)
            if let stop = drain.stop {
                await immediateShutdownForStop(sid)
                publish(.failed(stop.sessionError))
                throw stop.sessionError
            }
            // If the newly established carrier already dropped or poisoned before we
            // finished draining, fail immediately rather than publishing a wedged `.connected`.
            if let status, !status.connected || status.is_poisoned {
                isConnectedCarrier = false
                publish(.failed(.inboundClosed(fault: nil)))
                throw SessionError.inboundClosed(fault: nil)
            }
            await refusals.accepted()
            let (via, endpoint, mode) = resolveConnectedRoute(
                route: resp.route,
                endpoint: resp.endpoint,
                candidates: endpoints
            )
            currentConnectedEndpoint = endpoint
            isConnectedCarrier = true
            setConnectionMode(mode)
            publish(.connected(via: via))
            startEventPump(sessionID: sid)
            return via
        } catch let error as FFIAbiError {
            if disconnected || Task.isCancelled || sessionID != sid {
                throw CancellationError()
            }
            await waitForInFlightPumpBatches()
            var drain = await drainEventsAndApply(sessionID: sid, allowDropSignal: false)
            if let pending = pendingPumpStop {
                drain.stop = drain.stop ?? pending
            }
            drainStatusUnknownJournals(sessionID: sid)
            let mapped = await classifyAndRecordFailure(error, drain: drain, sessionID: sid)
            publish(.failed(mapped))
            throw mapped
        } catch is CancellationError {
            if !disconnected, sessionID == sid {
                drainStatusUnknownJournals(sessionID: sid)
            }
            throw CancellationError()
        } catch let error as SessionError {
            if !disconnected, sessionID == sid {
                drainStatusUnknownJournals(sessionID: sid)
            }
            throw error
        } catch {
            if disconnected || Task.isCancelled || sessionID != sid {
                throw CancellationError()
            }
            drainStatusUnknownJournals(sessionID: sid)
            publish(.failed(.unreachable))
            throw SessionError.unreachable
        }
    }

    func reconnectInPlace(
        endpoints: [TransportEndpoint],
        preferredEndpoint: TransportEndpoint?
    ) async throws -> (via: ConnectedVia, endpoint: TransportEndpoint?) {
        guard let sid = sessionID, !disconnected else {
            throw SessionError.notConnected
        }
        // Keep the single blocking `spl_session_wait_events` pump running across in-place
        // reconnect so no cancelled in-flight C call can steal a one-shot event from the new
        // carrier. Stale drops are suppressed while refusals and unknown-journal sightings
        // are still recorded; `waitForInFlightPumpBatches()` fences any suspended refusal call
        // before declaring `.connected`.
        isConnectedCarrier = false
        pendingPumpStop = nil
        suppressDropEvents = true
        defer {
            suppressDropEvents = false
            pendingPumpStop = nil
        }

        if let stop = await refusals.stop() {
            await immediateShutdownForStop(sid)
            throw stop.sessionError
        }

        currentCandidates = endpoints
        let sorted = CandidateOrdering.sorted(endpoints, preferredEndpoint: preferredEndpoint)
        var directAddrs: [FFIEndpointAddr] = []
        var seen: Set<String> = []
        var relayPair: (URL, String, String)?
        for candidate in sorted {
            switch candidate {
            case .lan(let host, let port, _, _) where (1...65535).contains(port):
                let key = "\(host):\(port)"
                if seen.insert(key).inserted {
                    directAddrs.append(FFIEndpointAddr(host: host, port: UInt16(port)))
                }
            case .relay(let url, _, let token):
                if relayPair == nil {
                    guard let canonical = try? RelayEndpoint.canonicalHTTPSOriginString(from: url) else {
                        throw SessionError.unreachable
                    }
                    relayPair = (url, canonical, token)
                }
            default:
                break
            }
        }
        relayEndpointURL = relayPair?.0

        do {
            _ = try await SPLFFI.callAsync(
                FFIUpdateEndpointsRequest(endpoints: directAddrs),
                as: FFIAckResponse.self
            ) { ptr, len in
                spl_session_update_endpoints(sid, ptr, len)
            }
            // Unconditionally update relay state so direct-only bridged reconnects clear and
            // zeroize any previously installed live_relay inside Rust. Propagate failures so
            // stale relay state is never silently dialed.
            _ = try await SPLFFI.callAsync(
                FFIUpdateRelayRequest(
                    relay_origin: relayPair?.1,
                    device_token: relayPair?.2
                ),
                as: FFIAckResponse.self
            ) { ptr, len in
                spl_session_update_relay(sid, ptr, len)
            }
        } catch let error as FFIAbiError {
            isConnectedCarrier = false
            throw mapSessionError(error)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            isConnectedCarrier = false
            throw SessionError.unreachable
        }

        publish(.connecting(candidates: endpoints.map(\.connectedVia)))

        #if DEBUG || SOLSTONE_TEST_SUPPORT
        if let hook = beforeReconnectRequestHook {
            beforeReconnectRequestHook = nil
            await hook()
        }
        #endif

        do {
            let resp = try await SPLFFI.callAsync(
                FFIVerdictTimeoutRequest(verdict_timeout_ms: nil),
                as: FFISessionConnectResponse.self
            ) { ptr, len in
                spl_session_request_reconnect(sid, ptr, len)
            }
            if disconnected || Task.isCancelled || sessionID != sid {
                throw CancellationError()
            }
            await waitForInFlightPumpBatches()
            let drain = await drainEventsAndApply(sessionID: sid, allowDropSignal: false)
            let status = drainStatusUnknownJournals(sessionID: sid)
            if let stop = drain.stop ?? pendingPumpStop {
                await immediateShutdownForStop(sid)
                throw stop.sessionError
            }
            if let stop = await refusals.stop() {
                await immediateShutdownForStop(sid)
                throw stop.sessionError
            }
            if let status, !status.connected || status.is_poisoned {
                isConnectedCarrier = false
                throw SessionError.inboundClosed(fault: nil)
            }
            await refusals.accepted()
            let (via, endpoint, mode) = resolveConnectedRoute(
                route: resp.route,
                endpoint: resp.endpoint,
                candidates: endpoints
            )
            currentConnectedEndpoint = endpoint
            isConnectedCarrier = true
            setConnectionMode(mode)
            publish(.connected(via: via))
            startEventPump(sessionID: sid)
            return (via: via, endpoint: endpoint)
        } catch let error as FFIAbiError {
            if disconnected || Task.isCancelled || sessionID != sid {
                throw CancellationError()
            }
            await waitForInFlightPumpBatches()
            var drain = await drainEventsAndApply(sessionID: sid, allowDropSignal: false)
            if let pending = pendingPumpStop {
                drain.stop = drain.stop ?? pending
            }
            drainStatusUnknownJournals(sessionID: sid)
            let mapped = await classifyAndRecordFailure(error, drain: drain, sessionID: sid)
            isConnectedCarrier = false
            // Do not asynchronously publish `.failed(mapped)` on the shared state stream during
            // bridged in-place retries; returning/throwing `mapped` drives `TunnelSupervisor`
            // synchronously without racing a subsequent retry attempt on the same generation token.
            throw mapped
        } catch is CancellationError {
            if !disconnected, sessionID == sid {
                drainStatusUnknownJournals(sessionID: sid)
            }
            throw CancellationError()
        } catch let error as SessionError {
            if !disconnected, sessionID == sid {
                drainStatusUnknownJournals(sessionID: sid)
            }
            throw error
        } catch {
            if disconnected || Task.isCancelled || sessionID != sid {
                throw CancellationError()
            }
            drainStatusUnknownJournals(sessionID: sid)
            isConnectedCarrier = false
            throw SessionError.unreachable
        }
    }

    func upgradeInPlace(directEndpoints: [TransportEndpoint]) async throws -> InPlaceUpgradeOutcome {
        guard let sid = sessionID, !disconnected else {
            return .unreachable
        }
        if let stop = await refusals.stop() {
            await immediateShutdownForStop(sid)
            return .stopped(stop.sessionError)
        }

        if currentConnectedEndpoint?.isDirect == true {
            _ = await drainEventsAndApply(sessionID: sid, allowDropSignal: true)
            drainStatusUnknownJournals(sessionID: sid)
            return .alreadyDirect
        }

        let sorted = CandidateOrdering.sorted(directEndpoints, preferredEndpoint: nil)
        var directAddrs: [FFIEndpointAddr] = []
        var seen: Set<String> = []
        for candidate in sorted {
            if case .lan(let host, let port, _, _) = candidate, (1...65535).contains(port) {
                let key = "\(host):\(port)"
                if seen.insert(key).inserted {
                    directAddrs.append(FFIEndpointAddr(host: host, port: UInt16(port)))
                }
            }
        }
        guard !directAddrs.isEmpty else {
            return .unreachable
        }

        do {
            _ = try await SPLFFI.callAsync(
                FFIUpdateEndpointsRequest(endpoints: directAddrs),
                as: FFIAckResponse.self
            ) { ptr, len in
                spl_session_update_endpoints(sid, ptr, len)
            }
        } catch {
            return .unreachable
        }

        let resp: FFIUpgradeResponse
        do {
            resp = try await SPLFFI.callAsync(
                FFIVerdictTimeoutRequest(verdict_timeout_ms: nil),
                as: FFIUpgradeResponse.self
            ) { ptr, len in
                spl_session_request_upgrade(sid, ptr, len)
            }
            if disconnected || Task.isCancelled || sessionID != sid {
                return .unreachable
            }
        } catch {
            if disconnected || Task.isCancelled || sessionID != sid {
                return .unreachable
            }
            // Allow drop signals: `spl-transport` only emits `state_changed(connected: false)`
            // when the active carrier is no longer live (never on a healthy retiring relay).
            let drain = await drainEventsAndApply(sessionID: sid, allowDropSignal: true)
            drainStatusUnknownJournals(sessionID: sid)
            if let stop = drain.stop {
                await immediateShutdownForStop(sid)
                return .stopped(stop.sessionError)
            }
            return .unreachable
        }

        let drain = await drainEventsAndApply(sessionID: sid, allowDropSignal: true)
        drainStatusUnknownJournals(sessionID: sid)
        if let stop = drain.stop {
            await immediateShutdownForStop(sid)
            return .stopped(stop.sessionError)
        }

        return await applyUpgradeResponse(resp, sessionID: sid, directEndpoints: directEndpoints, drain: drain)
    }

    /// Active Rust FFI session handle (exposed internally for unit tests driving `applyUpgradeResponse`).
    var activeSessionIDForTesting: UInt64? { sessionID }
    var lastPushedKeepaliveForTesting: Duration? { lastPushedKeepalive }

    /// Test-only helper to simulate a relay-connected endpoint (with `autoStartEventPump: false`)
    /// so `upgradeInPlace` exercises the full `spl_session_request_upgrade` + drain path directly.
    func prepareNonDirectUpgradeDrainForTesting(relayEndpoint: TransportEndpoint) {
        currentConnectedEndpoint = relayEndpoint
    }

    /// Processes a decoded `FFIUpgradeResponse` against the active session and authoritative
    /// `HandshakeRefusalLedger` (exposed internally for deterministic unit verification).
    func applyUpgradeResponse(
        _ resp: FFIUpgradeResponse,
        sessionID sid: UInt64,
        directEndpoints: [TransportEndpoint],
        drain: DrainResult = DrainResult()
    ) async -> InPlaceUpgradeOutcome {
        switch resp.outcome {
        case "already_direct":
            return .alreadyDirect

        case "upgraded":
            drainStatusUnknownJournals(sessionID: sid)
            await refusals.accepted()
            let (via, endpoint, _) = resolveConnectedRoute(
                route: "direct",
                endpoint: resp.endpoint,
                candidates: directEndpoints
            )
            currentConnectedEndpoint = endpoint
            setConnectionMode(.plDirect)
            return .upgraded(via: via, endpoint: endpoint)

        case "access_denied":
            let stop: HandshakeStop
            if drain.recordedAccessDenied {
                stop = await refusals.stop() ?? .accessDenied
            } else {
                stop = await refusals.record(.accessDenied) ?? .accessDenied
            }
            await immediateShutdownForStop(sid)
            return .stopped(stop.sessionError)

        case "refused":
            // Persist any transport-declared exhaustion immediately, even if an earlier
            // attempt event already recorded the refusal or Swift's spacing window differs.
            if resp.stopped == "refusals_exhausted" {
                let stop = await refusals.recordRefusalsExhausted()
                await immediateShutdownForStop(sid)
                return .stopped(stop.sessionError)
            }
            // Even if the transport tracker has not stopped yet (e.g. refusals added to
            // Swift's ledger after session creation), enforce Swift's 7-refusal limit here.
            if drain.recordedRefused {
                if let stop = await refusals.stop() {
                    await immediateShutdownForStop(sid)
                    return .stopped(stop.sessionError)
                }
                return .unreachable
            }
            if let stop = await refusals.record(.refused) {
                await immediateShutdownForStop(sid)
                return .stopped(stop.sessionError)
            }
            return .unreachable

        case "unknown_journal":
            if let detail = resp.unknown_journal {
                emitUnknownJournal(address: detail.address, jid: detail.jid)
            }
            return .unreachable

        case "certificate_unknown", "unreachable":
            return .unreachable

        default:
            return .unreachable
        }
    }

    func startLoopbackBridge(
        preferredPort: UInt16?,
        onPeerStreamReset: PeerStreamResetObserver?
    ) async throws -> LoopbackBinding {
        guard let sid = sessionID, !disconnected else {
            throw LoopbackProxyError.listenerFailed("session not connected")
        }
        self.onPeerStreamReset = onPeerStreamReset
        let binding = try await SPLSessionFFI.startLoopbackBridge(
            sessionID: sid,
            preferredPort: preferredPort,
            capability: capability
        )
        bridgeBound = true
        return binding
    }

    func stopLoopbackBridge() async {
        guard let sid = sessionID, bridgeBound else {
            bridgeBound = false
            return
        }
        bridgeBound = false
        await SPLSessionFFI.stopLoopbackBridge(sessionID: sid)
    }

    func disconnect() async {
        disconnected = true
        isConnectedCarrier = false
        onPeerStreamReset = nil

        if bridgeBound {
            await stopLoopbackBridge()
        }

        await teardownActiveSession()

        currentConnectedEndpoint = nil
        setConnectionMode(nil)
        publish(.disconnected)
        stateContinuation.finish()
        connectionModeContinuation.finish()
    }

    /// Single-owner teardown so concurrent `disconnect()` or `connect()` replacement calls
    /// never double-shutdown or double-destroy a Rust session handle. Shuts down the session
    /// before awaiting the blocking `spl_session_wait_events` pump so it wakes immediately and
    /// drains trailing events before `spl_session_destroy`.
    private func teardownActiveSession() async {
        if let active = activeTeardownTask {
            await active.value
            return
        }
        guard let sid = sessionID else { return }
        sessionID = nil
        tearingDownSessionID = sid
        let pump = eventPumpTask
        eventPumpTask = nil
        eventPumpSessionID = nil

        let task = Task { [self] in
            await SPLSessionFFI.shutdown(sessionID: sid)
            await pump?.value
            await self.finishTeardownAfterPump(sessionID: sid)
            await SPLSessionFFI.destroy(sessionID: sid)
        }
        activeTeardownTask = task
        await task.value
        if activeTeardownTask == task {
            activeTeardownTask = nil
        }
    }

    private func finishTeardownAfterPump(sessionID sid: UInt64) async {
        await waitForInFlightPumpBatches()
        // Final non-blocking poll + status drain before destroy so unknown-journal sightings
        // and final refusal verdicts are never dropped on teardown.
        _ = await drainEventsAndApply(sessionID: sid, allowDropSignal: false)
        drainStatusUnknownJournals(sessionID: sid)
        if tearingDownSessionID == sid {
            tearingDownSessionID = nil
        }
    }

    deinit {
        if let sid = sessionID {
            SPLFFI.queue.async {
                spl_bytes_free(spl_session_shutdown(sid))
                spl_bytes_free(spl_session_destroy(sid))
            }
        }
    }

    func connectedEndpoint() async -> TransportEndpoint? {
        currentConnectedEndpoint
    }

    func inboundActivitySnapshot() async -> UInt64 {
        guard let sid = sessionID else { return 0 }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)
        return SPLSessionFFI.status(sessionID: sid, nowMs: nowMs)?.inbound_activity ?? 0
    }

    func isTransferring(quiet: Duration, pendingLimit: Duration) async -> Bool {
        guard let sid = sessionID else { return false }
        return SPLSessionFFI.isTransferring(sessionID: sid, quiet: quiet, pendingLimit: pendingLimit)
    }

    func setKeepaliveInterval(_ interval: Duration) async {
        guard interval != keepaliveInterval else { return }
        keepaliveInterval = interval
        guard sessionID != nil else { return }
        await flushKeepaliveInterval()
    }

    /// Serializes `spl_session_set_keepalive` calls per session so back-to-back resting <-> active
    /// flips cannot execute out of order on the concurrent `SPLFFI.queue` and leave Rust stale.
    private func flushKeepaliveInterval() async {
        guard !pushingKeepalive else { return }
        pushingKeepalive = true
        defer { pushingKeepalive = false }
        while !disconnected, let activeSid = sessionID, lastPushedKeepalive != keepaliveInterval {
            let target = keepaliveInterval
            do {
                try await SPLSessionFFI.setKeepalive(sessionID: activeSid, interval: target, policy: policy.keepalive)
                if sessionID == activeSid {
                    lastPushedKeepalive = target
                }
            } catch {
                break
            }
        }
    }

    // MARK: - Blocking Background Event Pump & Event Routing

    private func startEventPump(sessionID sid: UInt64) {
        #if DEBUG || SOLSTONE_TEST_SUPPORT
        guard autoStartEventPump else { return }
        #endif
        guard !disconnected, self.sessionID == sid else { return }
        if eventPumpSessionID == sid, eventPumpTask != nil {
            return
        }
        eventPumpSessionID = sid
        eventPumpTask = Task { [weak self] in
            while true {
                let batch: FFIWaitEventsResponse
                do {
                    batch = try await SPLSessionFFI.waitEvents(
                        sessionID: sid,
                        max: SPLSessionFFI.eventBatchLimit,
                        timeoutMs: .max
                    )
                } catch {
                    return
                }
                guard let self else { return }
                let keepRunning = await self.applyWaitBatch(batch, sessionID: sid)
                if !keepRunning || (batch.closed && batch.events.isEmpty) {
                    return
                }
            }
        }
    }

    func applyWaitBatch(_ batch: FFIWaitEventsResponse, sessionID sid: UInt64) async -> Bool {
        let isActive = (self.sessionID == sid && !disconnected)
        let isTearingDown = (self.tearingDownSessionID == sid)
        guard isActive || isTearingDown else { return false }
        inFlightPumpBatchCount += 1
        defer {
            inFlightPumpBatchCount -= 1
            if inFlightPumpBatchCount == 0, !pumpBatchWaiters.isEmpty {
                let waiters = pumpBatchWaiters
                pumpBatchWaiters.removeAll()
                for waiter in waiters { waiter.resume() }
            }
        }
        let allowDrop = isActive && !suppressDropEvents
        var result = DrainResult()
        for event in batch.events {
            await applyPolledEvent(
                event,
                allowDropSignal: allowDrop,
                reconcilePromotion: isActive,
                result: &result
            )
        }
        if let stop = result.stop {
            if suppressDropEvents {
                pendingPumpStop = pendingPumpStop ?? stop
            }
            await immediateShutdownForStop(sid)
            if isActive && !disconnected && self.sessionID == sid && !suppressDropEvents {
                publish(.failed(stop.sessionError))
            }
            return false
        }
        if batch.closed && batch.events.isEmpty {
            return false
        }
        return self.sessionID == sid || self.tearingDownSessionID == sid
    }

    private func waitForInFlightPumpBatches() async {
        guard inFlightPumpBatchCount > 0 else { return }
        await withCheckedContinuation { continuation in
            pumpBatchWaiters.append(continuation)
            #if DEBUG || SOLSTONE_TEST_SUPPORT
            onWaitForInFlightPumpBatchesHook?()
            #endif
        }
    }

    struct DrainResult: Sendable {
        var stop: HandshakeStop?
        var recordedRefused: Bool = false
        var recordedAccessDenied: Bool = false
    }

    @discardableResult
    private func drainEventsAndApply(
        sessionID sid: UInt64,
        allowDropSignal: Bool,
        reconcilePromotion: Bool = false
    ) async -> DrainResult {
        var result = DrainResult()

        while true {
            // `spl_session_poll_events` only drains the bounded in-memory queue under a
            // std::sync::Mutex (no I/O or awaits); call synchronously and skip JSON decode
            // on the exact empty envelope.
            guard let resp = (try? SPLFFI.callSyncScalarSkippingExact(
                emptyPayload: Self.emptyPollEventsPayload,
                as: FFIPollEventsResponse.self,
                invoke: { spl_session_poll_events(sid, 64) }
            )) ?? nil else {
                break
            }
            if resp.events.isEmpty {
                break
            }
            for event in resp.events {
                await applyPolledEvent(
                    event,
                    allowDropSignal: allowDropSignal,
                    reconcilePromotion: reconcilePromotion,
                    result: &result
                )
            }
            if resp.events.count < 64 {
                break
            }
        }

        return result
    }

    /// Applies one decoded `FFISessionEvent` to session state (internal seam for deterministic testing).
    func applyPolledEvent(
        _ event: FFISessionEvent,
        allowDropSignal: Bool,
        reconcilePromotion: Bool,
        result: inout DrainResult
    ) async {
        switch event.type {
        case "peer_stream_reset":
            let reason = ResetReason.from(abiReason: event.reason, code: event.code)
            onPeerStreamReset?(reason)

        case "unknown_journal":
            emitUnknownJournal(address: event.address, jid: event.jid)

        case "attempt_event":
            if event.phase == "verdict" {
                if let failure = HandshakeFailure.from(
                    abiFailure: event.failure_class,
                    alertCode: event.alert_code
                ) {
                    if failure == .refused {
                        result.recordedRefused = true
                    } else if failure == .accessDenied {
                        result.recordedAccessDenied = true
                    }
                    if let stop = await refusals.record(failure) {
                        result.stop = result.stop ?? stop
                    }
                }
            } else if event.phase == "dial", !isConnectedCarrier {
                // Emit `.tlsHandshaking` for every dial attempt (including failed LAN dials)
                // while establishing so `TunnelLifecycleOwner` records tried addresses, and
                // never while a carrier is already live (e.g. background `upgradeInPlace`).
                let via = connectedViaForAttempt(route: event.route, endpoint: event.endpoint)
                publish(.tlsHandshaking(via: via))
            }

        case "state_changed":
            if event.connected == true, reconcilePromotion, allowDropSignal, isConnectedCarrier, let route = event.route {
                // Reconcile late carrier promotion (e.g. a cancelled upgrade task whose FFI
                // dial still promoted the active carrier in Rust) so Swift never diverges.
                let (via, endpoint, mode) = resolveConnectedRoute(
                    route: route,
                    endpoint: event.endpoint,
                    candidates: currentCandidates
                )
                if connectionMode != mode || currentConnectedEndpoint != endpoint {
                    currentConnectedEndpoint = endpoint
                    setConnectionMode(mode)
                    publish(.connected(via: via))
                }
            } else if event.connected == false {
                if let terminal = event.terminal_reason {
                    if terminal == "tls_access_denied" {
                        result.recordedAccessDenied = true
                        let stop = await refusals.record(.accessDenied) ?? .accessDenied
                        result.stop = result.stop ?? stop
                    } else if terminal == "refusals_exhausted" {
                        result.recordedRefused = true
                        let stop = await refusals.recordRefusalsExhausted()
                        result.stop = result.stop ?? stop
                    }
                } else if allowDropSignal && isConnectedCarrier {
                    isConnectedCarrier = false
                    // Emit `.inboundClosed(fault: nil)` on unexpected carrier drops: preserves
                    // `.transport` failure class without arming `DialPlanner.relayOnlyNextCycle`
                    // on routine LAN drops or journal restarts (`spl-rust` `mode: "auto"`
                    // already tries LAN first and falls back to relay within the same dial).
                    publish(.failed(.inboundClosed(fault: nil)))
                }
            }

        default:
            break
        }
    }

    private func emitUnknownJournal(address: String?, jid: String?) {
        let key = "\(address ?? "")|\(jid ?? "")"
        guard reportedUnknownJournals.insert(key).inserted else {
            return
        }
        let dialled = connectedViaForEventAddress(address)
        unknownJournalObserver(UnknownJournalSighting(
            dialled: dialled,
            claimedJournalID: jid
        ))
    }

    /// Surfaces any `UnknownJournal` recorded during a dial that ultimately succeeded on
    /// another candidate (e.g. LAN hit a different journal while a fallback endpoint or relay
    /// connected). `spl_session_poll_events` emits `UnknownJournal` on the failure path, while
    /// `spl_session_status.unknown_journals` retains sightings recorded before fallback success.
    @discardableResult
    private func drainStatusUnknownJournals(sessionID sid: UInt64) -> FFISessionStatusResponse? {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)
        guard let status = try? SPLFFI.callSyncScalar(as: FFISessionStatusResponse.self, invoke: {
            spl_session_status(sid, nowMs)
        }) else {
            return nil
        }
        // Reconcile dedup set against active sightings so a later re-sighting after recovery
        // is surfaced cleanly on long-lived bridged sessions.
        let sightings = status.unknown_journals ?? []
        let activeKeys = Set(sightings.map { "\($0.address ?? "")|\($0.jid ?? "")" })
        reportedUnknownJournals.formIntersection(activeKeys)
        for detail in sightings {
            emitUnknownJournal(address: detail.address, jid: detail.jid)
        }
        return status
    }

    private func immediateShutdownForStop(_ sid: UInt64) async {
        // Keep `eventPumpTask` intact so `teardownActiveSession()` still awaits its exit
        // before calling `spl_session_destroy(sid)`.
        isConnectedCarrier = false
        await SPLSessionFFI.shutdown(sessionID: sid)
    }

    // MARK: - Error & Route Mapping Helpers

    private func classifyAndRecordFailure(
        _ error: FFIAbiError,
        drain: DrainResult,
        sessionID sid: UInt64
    ) async -> SessionError {
        if let stop = drain.stop {
            await immediateShutdownForStop(sid)
            return stop.sessionError
        }

        // Record direct error verdict only if not already counted from drained AttemptEvent.
        if error.code == "tls_access_denied" || error.failure == "tls_access_denied" || error.alertCode == 49 {
            let stop: HandshakeStop
            if drain.recordedAccessDenied {
                stop = await refusals.stop() ?? .accessDenied
            } else {
                stop = await refusals.record(.accessDenied) ?? .accessDenied
            }
            await immediateShutdownForStop(sid)
            return stop.sessionError
        }
        if error.code == "tls_refused" || error.failure == "tls_refused" {
            if let stop = await refusals.stop() {
                await immediateShutdownForStop(sid)
                return stop.sessionError
            }
            if !drain.recordedRefused, let stop = await refusals.record(.refused) {
                await immediateShutdownForStop(sid)
                return stop.sessionError
            }
            return .refused
        }
        if let stop = await refusals.stop() {
            await immediateShutdownForStop(sid)
            return stop.sessionError
        }

        return mapSessionError(error)
    }

    private func mapSessionError(_ error: FFIAbiError) -> SessionError {
        if error.code == "tls_access_denied" || error.failure == "tls_access_denied" || error.alertCode == 49 {
            return .revoked
        }
        if error.code == "refusals_exhausted" {
            return .refusalsExhausted
        }
        if error.code == "tls_certificate_unknown" || error.failure == "tls_certificate_unknown" || error.alertCode == 46 {
            return .certificateUnknown
        }
        if error.code == "tls_refused" || error.failure == "tls_refused" {
            return .refused
        }
        if error.code == "unknown_journal" || error.failure == "unknown_journal" {
            return .unknownJournal
        }
        if error.relayError == "unauthorized" || error.code == "relay_unauthorized" || error.relayWsClose == 4401 {
            return .authRefreshRequired
        }
        if error.relayError == "unpaid" || error.code == "relay_unpaid" {
            return .notEntitled
        }
        if error.code == "tls" {
            return .tlsFailed(error.code)
        }
        return .unreachable
    }

    private func resolveConnectedRoute(
        route: String,
        endpoint: String?,
        candidates: [TransportEndpoint]
    ) -> (ConnectedVia, TransportEndpoint?, ConnectionMode) {
        if route == "relay" {
            let relayCandidate = candidates.first { !$0.isDirect }
            let url: URL
            if case .relay(let candidateURL, _, _) = relayCandidate {
                url = candidateURL
            } else if let endpoint, let parsed = URL(string: endpoint) {
                url = parsed
            } else if let fallback = relayEndpointURL ?? URL(string: pairing.relayEndpoint) {
                url = fallback
            } else {
                url = RelayOrigin.wellKnownDefault
            }
            return (.relay(endpoint: url), relayCandidate, .plViaSpl)
        }

        if let endpoint, let parsed = parseHostPort(endpoint) {
            let matched = candidates.first { candidate in
                if case .lan(let h, let p, _, _) = candidate {
                    return h == parsed.host && p == parsed.port
                }
                return false
            } ?? .lan(host: parsed.host, port: parsed.port, scope: "")
            return (.lanDirect(host: parsed.host, port: parsed.port), matched, .plDirect)
        }

        if let firstDirect = candidates.first(where: \.isDirect) {
            return (firstDirect.connectedVia, firstDirect, .plDirect)
        }
        return (.lanDirect(host: "127.0.0.1", port: 7657), nil, .plDirect)
    }

    private func connectedViaForEventAddress(_ address: String?) -> ConnectedVia {
        if let address, !address.isEmpty {
            if address.hasPrefix("https://") || address.hasPrefix("wss://") || address.hasPrefix("http://"),
               let url = URL(string: address) {
                return .relay(endpoint: url)
            }
            if let parsed = parseHostPort(address) {
                return .lanDirect(host: parsed.host, port: parsed.port)
            }
        }
        // In `spl-transport`, `UnknownJournal.address == None` unconditionally denotes a
        // relay-routed sighting; never attribute it to a LAN candidate.
        return .relay(endpoint: relayEndpointURL ?? URL(string: pairing.relayEndpoint) ?? RelayOrigin.wellKnownDefault)
    }

    private func connectedViaForAttempt(route: String?, endpoint: String?) -> ConnectedVia {
        if route == "relay" {
            let url = endpoint.flatMap(URL.init(string:))
                ?? relayEndpointURL
                ?? URL(string: pairing.relayEndpoint)
                ?? RelayOrigin.wellKnownDefault
            return .relay(endpoint: url)
        }
        if let endpoint, let parsed = parseHostPort(endpoint) {
            return .lanDirect(host: parsed.host, port: parsed.port)
        }
        if let first = currentCandidates.first {
            return first.connectedVia
        }
        return .lanDirect(host: "127.0.0.1", port: 7657)
    }

    private func parseHostPort(_ raw: String) -> (host: String, port: Int)? {
        if raw.hasPrefix("["), let close = raw.firstIndex(of: "]") {
            let host = String(raw[raw.index(after: raw.startIndex)..<close])
            let after = raw[raw.index(after: close)...]
            if after.hasPrefix(":"), let port = Int(after.dropFirst()) {
                return (host, port)
            }
            return nil
        }
        guard let colon = raw.lastIndex(of: ":"),
              let port = Int(raw[raw.index(after: colon)...]) else {
            return nil
        }
        let host = String(raw[..<colon])
        guard !host.isEmpty else { return nil }
        return (host, port)
    }

    private func publish(_ state: TunnelState) {
        stateContinuation.yield(state)
    }

    private func setConnectionMode(_ mode: ConnectionMode?) {
        connectionMode = mode
        connectionModeContinuation.yield(mode)
    }
}
