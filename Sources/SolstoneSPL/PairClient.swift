// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Darwin
import Foundation
import ImportArchiveBridge
import Network
import os

private let pairLog = SPLLogging.logger(for: .pair)

public enum DialError: Error, Equatable, Sendable {
    case invalidPort(Int)
    case invalidRelayURL(String)
    case connectTimeout
    case connectionFailed(String)
    case sendFailed(String)
    case receiveFailed(String)
    case unexpectedTextFrame
    case relayUnauthorized
    case relayNotEntitled
    case relayCloseUnauthorized
    case pairingWindowClosed
    case relayInstanceUnknown
    case wsHandshakeFailed(httpStatus: Int?)
}

public enum PairError: Error, Equatable, Sendable {
    case csrBuildFailed
    case lanRequestFailed(underlying: (any Error)?)
    case lanCAFingerprintMismatch
    case lanClosedBeforeResponse
    case lanResponseInvalid(status: Int?)
    case lanCandidatesExhausted(sawCAFingerprintMismatch: Bool)
    case nonceExpired
    case pairingWindowClosed
    case relayRequestFailed(underlying: (any Error)?)
    case relayResponseInvalid(status: Int?)
    case relayInstanceMismatch
    case relayAccessInvalid
    case attestationRejected(status: Int)
    case directAddressNotLocal
    case directInstanceMismatch
    case localNetworkDenied

    var statusCode: Int? {
        switch self {
        case .lanResponseInvalid(let status),
             .relayResponseInvalid(let status):
            return status
        case .attestationRejected(let status):
            return status
        default:
            return nil
        }
    }

    public static func == (lhs: PairError, rhs: PairError) -> Bool {
        switch (lhs, rhs) {
        case (.csrBuildFailed, .csrBuildFailed),
             (.lanRequestFailed, .lanRequestFailed),
             (.lanCAFingerprintMismatch, .lanCAFingerprintMismatch),
             (.lanClosedBeforeResponse, .lanClosedBeforeResponse),
             (.nonceExpired, .nonceExpired),
             (.pairingWindowClosed, .pairingWindowClosed),
             (.relayRequestFailed, .relayRequestFailed),
             (.relayInstanceMismatch, .relayInstanceMismatch),
             (.relayAccessInvalid, .relayAccessInvalid),
             (.directAddressNotLocal, .directAddressNotLocal),
             (.directInstanceMismatch, .directInstanceMismatch),
             (.localNetworkDenied, .localNetworkDenied):
            return true
        case (.lanCandidatesExhausted(let l), .lanCandidatesExhausted(let r)):
            return l == r
        case (.lanResponseInvalid(let l), .lanResponseInvalid(let r)):
            return l == r
        case (.relayResponseInvalid(let l), .relayResponseInvalid(let r)):
            return l == r
        case (.attestationRejected(let l), .attestationRejected(let r)):
            return l == r
        default:
            return false
        }
    }
}

// MARK: - FFI Wire DTOs

struct FFIEndpointAddr: Codable, Sendable, Equatable {
    let host: String
    let port: UInt16
}

struct FFICredential: Codable, Sendable {
    let client_key_pem: String
    let client_cert_pem: String
    let ca_chain_pem: [String]
    let ca_fp_prefix: [UInt8]
    let instance_id: String
    let home_label: String
    let endpoints: [FFIEndpointAddr]
    let home_attestation: String?
    let local_endpoints: [FFILocalEndpoint]?
    let relay_origin: String?
    let device_token: String?
    let device_token_expires_at: Int64?
}

struct FFILocalEndpoint: Codable, Sendable {
    let ip: String?
    let host: String?
    let port: Int
    let scope: String?

    var toLocalEndpoint: LocalEndpoint? {
        guard let address = ip ?? host, !address.isEmpty, port > 0, port <= 65535 else {
            return nil
        }
        return LocalEndpoint(host: address, port: port, scope: scope ?? "")
    }
}

private struct PairStartRequest: Encodable, Sendable {
    struct DirectCandidate: Encodable, Sendable {
        let host: String
        let port: UInt16
    }

    struct DirectParams: Encodable, Sendable {
        let candidates: [DirectCandidate]
        let nonce_hex: String
        let ca_fp_prefix_hex: String
    }

    struct RelayParams: Encodable, Sendable {
        let s_hex: String
        let ca_fp_spki_hex: String
        let relay_origin: String
    }

    let op_id: UInt64
    let direct: DirectParams?
    let relay: RelayParams?
    let device_label: String
    let additional_fields: [String: String]
    let stagger_ms: UInt64
    let strict_https: Bool
    let skip_enroll: Bool
}

private struct PairStartResponse: Decodable, Sendable {
    let op_id: UInt64
    let kind: String
    let credential: FFICredential
    let winning_endpoint: FFIEndpointAddr?
    let pair_status: UInt16
    let outcomes: [FFIAbiError.CandidateOutcomeDetail]?
    let relay_access_rejected: String?
    let enroll_status: UInt16?
    let enroll_error: FFIAbiError?
}

private struct PairCancelResponse: Decodable, Sendable {
    let cancelled: Bool
}

// MARK: - Monotonic Pair Operation ID

private let pairOpCounter = OSAllocatedUnfairLock(initialState: UInt64(1))

private func nextPairOpID() -> UInt64 {
    pairOpCounter.withLock { value in
        let id = value
        value = value == UInt64.max ? 1 : value + 1
        return id
    }
}

// MARK: - Local Network Denied Diagnostic Probe

/// Bounded 2 s Apple `NWConnection` diagnostic probe run ONLY after direct
/// non-loopback pairing candidates fail unreachable without CA mismatch or
/// window-closed verdicts. Strictly skips loopback targets and reports `true`
/// ONLY when `NWPath.unsatisfiedReason == .localNetworkDenied`.
enum LocalNetworkDeniedProbe {
    static let defaultTimeout: Duration = .seconds(2)

    static func probe(
        candidates: [PairCandidate],
        timeout: Duration = defaultTimeout
    ) async -> Bool {
        let nonLoopback = candidates.filter { !TunnelAddressClassifier.isLoopbackLiteral($0.address) }
        guard let target = nonLoopback.first(where: { TunnelAddressClassifier.isRFC1918IPv4Literal($0.address) }) ?? nonLoopback.first else {
            return false
        }
        let portValue: UInt16 = target.port == 0 ? 7657 : target.port
        guard let nwPort = NWEndpoint.Port(rawValue: portValue) else {
            return false
        }
        let connection = NWConnection(
            host: NWEndpoint.Host(target.address),
            port: nwPort,
            using: .tcp
        )
        let queue = DispatchQueue(label: "app.solstone.spl.local-network-probe", qos: .utility)

        return await withCheckedContinuation { continuation in
            let settled = OSAllocatedUnfairLock(initialState: false)
            let finish: @Sendable (Bool) -> Void = { denied in
                let shouldResume = settled.withLock { done -> Bool in
                    if done { return false }
                    done = true
                    return true
                }
                guard shouldResume else { return }
                connection.stateUpdateHandler = nil
                connection.betterPathUpdateHandler = nil
                connection.viabilityUpdateHandler = nil
                connection.pathUpdateHandler = nil
                connection.cancel()
                continuation.resume(returning: denied)
            }

            connection.stateUpdateHandler = { state in
                switch state {
                case .waiting:
                    if connection.currentPath?.unsatisfiedReason == .localNetworkDenied {
                        finish(true)
                    }
                case .ready:
                    finish(false)
                case .failed:
                    let denied = connection.currentPath?.unsatisfiedReason == .localNetworkDenied
                    finish(denied)
                case .cancelled:
                    finish(false)
                default:
                    break
                }
            }

            connection.pathUpdateHandler = { path in
                if path.status == .unsatisfied && path.unsatisfiedReason == .localNetworkDenied {
                    finish(true)
                }
            }

            let timeoutMs = Int(durationMilliseconds(timeout))
            queue.asyncAfter(deadline: .now() + .milliseconds(timeoutMs)) {
                let denied = connection.currentPath?.unsatisfiedReason == .localNetworkDenied
                finish(denied)
            }

            connection.start(queue: queue)
        }
    }
}

// MARK: - PairClient

public struct PairClient: Sendable {
    typealias LocalNetworkProbe = @Sendable ([PairCandidate]) async -> Bool

    private let clientInfo: SPLClientInfo
    private let directDialStaggerMs: UInt64
    private let localNetworkProbe: LocalNetworkProbe

    public init(clientInfo: SPLClientInfo) {
        self.init(
            clientInfo: clientInfo,
            directDialStaggerMs: 500,
            localNetworkProbe: { await LocalNetworkDeniedProbe.probe(candidates: $0) }
        )
    }

    init(
        clientInfo: SPLClientInfo,
        directDialStaggerMs: UInt64 = 500,
        localNetworkProbe: @escaping LocalNetworkProbe = { await LocalNetworkDeniedProbe.probe(candidates: $0) }
    ) {
        self.clientInfo = clientInfo
        self.directDialStaggerMs = directDialStaggerMs
        self.localNetworkProbe = localNetworkProbe
    }

    public func pair(
        pairURL: PairURL,
        deviceLabel: String,
        relayEndpoint: URL,
        now: Date = Date(),
        orderCandidates: @Sendable ([PairCandidate]) -> [PairCandidate] = { $0 }
    ) async throws -> StoredPairing {
        switch pairURL.kind {
        case .direct:
            return try await pairDirect(
                pairURL: pairURL,
                deviceLabel: deviceLabel,
                relayEndpoint: relayEndpoint,
                now: now,
                orderCandidates: orderCandidates
            )
        case .relay:
            return try await pairViaRelay(
                pairURL: pairURL,
                deviceLabel: deviceLabel,
                defaultRelayEndpoint: relayEndpoint,
                now: now
            )
        }
    }

    private func pairDirect(
        pairURL: PairURL,
        deviceLabel: String,
        relayEndpoint: URL,
        now: Date,
        orderCandidates: @Sendable ([PairCandidate]) -> [PairCandidate]
    ) async throws -> StoredPairing {
        do {
            try pairURL.admitDirectCandidates()
        } catch {
            pairLog.notice("direct pair candidates rejected reason=\("invalid_candidate", privacy: .public) count=\(pairURL.candidates.count, privacy: .public)")
            throw PairError.directAddressNotLocal
        }

        let canonical = Self.coalesceCandidates(pairURL.candidates)
        let ordered = Self.validatedOrderedCandidates(
            requested: orderCandidates(canonical),
            canonical: canonical
        )

        let opID = nextPairOpID()
        let additionalFields = clientInfo.platform.map { ["platform": $0.rawValue] } ?? [:]
        let request = PairStartRequest(
            op_id: opID,
            direct: .init(
                candidates: ordered.map { .init(host: $0.address, port: $0.port) },
                nonce_hex: CertChain.hex(pairURL.nonceBytes),
                ca_fp_prefix_hex: CertChain.hex(pairURL.caFingerprintBytes)
            ),
            relay: nil,
            device_label: deviceLabel,
            additional_fields: additionalFields,
            stagger_ms: directDialStaggerMs,
            strict_https: true,
            skip_enroll: false
        )

        let resp: PairStartResponse
        do {
            resp = try await Self.invokeCancellablePairStart(opID: opID, request: request)
        } catch let error as FFIAbiError {
            throw await Self.mapDirectPairError(
                error,
                candidates: ordered,
                localNetworkProbe: localNetworkProbe
            )
        }
        try Task.checkCancellation()

        let winning = resp.winning_endpoint.map {
            let normalizedPort = $0.port == 0 ? 7657 : Int($0.port)
            return LocalEndpoint(host: $0.host, port: normalizedPort, scope: "")
        }
        let enrollmentEndpoint = try? RelayEndpoint(relayEndpoint)
        let enrollment = Self.resolveDirectRelayEnrollment(
            credential: resp.credential,
            expectedEndpoint: enrollmentEndpoint,
            relayAccessRejected: resp.relay_access_rejected
        )
        return try Self.makeStoredPairing(
            credential: resp.credential,
            relayEndpoint: relayEndpoint,
            relayEnrollment: enrollment,
            winningEndpoint: winning,
            pairedAt: now
        )
    }

    private func pairViaRelay(
        pairURL: PairURL,
        deviceLabel: String,
        defaultRelayEndpoint: URL,
        now: Date
    ) async throws -> StoredPairing {
        let validatedDefault: RelayEndpoint
        do {
            validatedDefault = try RelayEndpoint(defaultRelayEndpoint)
        } catch {
            throw PairError.relayResponseInvalid(status: nil)
        }

        let targetOriginString: String
        switch pairURL.relayOrigin {
        case .none, .some(.wellKnown):
            do {
                targetOriginString = try validatedDefault.canonicalHTTPSOrigin
            } catch {
                throw PairError.relayResponseInvalid(status: nil)
            }
        case .some(.custom(let customURL)):
            do {
                targetOriginString = try RelayEndpoint(customURL).canonicalHTTPSOrigin
            } catch {
                throw PairError.relayResponseInvalid(status: nil)
            }
        }

        guard let targetOriginURL = URL(string: targetOriginString) else {
            throw PairError.relayResponseInvalid(status: nil)
        }

        let opID = nextPairOpID()
        let additionalFields = clientInfo.platform.map { ["platform": $0.rawValue] } ?? [:]
        let request = PairStartRequest(
            op_id: opID,
            direct: nil,
            relay: .init(
                s_hex: CertChain.hex(pairURL.sBytes),
                ca_fp_spki_hex: CertChain.hex(pairURL.caFingerprintBytes),
                relay_origin: targetOriginString
            ),
            device_label: deviceLabel,
            additional_fields: additionalFields,
            stagger_ms: directDialStaggerMs,
            strict_https: true,
            skip_enroll: false
        )

        let resp: PairStartResponse
        do {
            resp = try await Self.invokeCancellablePairStart(opID: opID, request: request)
        } catch let error as FFIAbiError {
            throw Self.mapRelayPairError(error)
        }
        try Task.checkCancellation()

        let enrollment = Self.resolveRelayPairEnrollment(
            credential: resp.credential,
            enrollError: resp.enroll_error,
            enrollStatus: resp.enroll_status
        )

        return try Self.makeStoredPairing(
            credential: resp.credential,
            relayEndpoint: targetOriginURL,
            relayEnrollment: enrollment,
            winningEndpoint: nil,
            pairedAt: now
        )
    }

    // MARK: - Candidate Ordering & StoredPairing Construction

    static func coalesceCandidates(_ candidates: [PairCandidate]) -> [PairCandidate] {
        var seen: Set<PairCandidate> = []
        var result: [PairCandidate] = []
        result.reserveCapacity(candidates.count)
        for candidate in candidates where !seen.contains(candidate) {
            seen.insert(candidate)
            result.append(candidate)
        }
        return result
    }

    static func validatedOrderedCandidates(
        requested: [PairCandidate],
        canonical: [PairCandidate]
    ) -> [PairCandidate] {
        let canonicalCounts = candidateCounts(canonical)
        let requestedCounts = candidateCounts(requested)
        guard requestedCounts == canonicalCounts else {
            pairLog.notice("direct pair candidate order rejected reason=\("invalid_permutation", privacy: .public) using=\("candidate_link_order", privacy: .public)")
            return canonical
        }
        return requested
    }

    private static func candidateCounts(_ candidates: [PairCandidate]) -> [PairCandidate: Int] {
        var counts: [PairCandidate: Int] = [:]
        for candidate in candidates {
            counts[candidate, default: 0] += 1
        }
        return counts
    }

    private enum PairOpPhase: Sendable {
        case pending
        case inFlight
        case finished
        case cancelled
    }

    /// Invokes `spl_pair_start` on `SPLFFI.queue` with lock-coordinated cancellation so a
    /// pre-cancelled task never dials, and an in-flight cancel retries `spl_pair_cancel(opID)`
    /// briefly until Rust registers `opID` or `spl_pair_start` returns.
    private static func invokeCancellablePairStart(
        opID: UInt64,
        request: PairStartRequest
    ) async throws -> PairStartResponse {
        try Task.checkCancellation()
        let payload = try SPLFFI.encodeWiped(request)
        let state = OSAllocatedUnfairLock(initialState: PairOpPhase.pending)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<PairStartResponse, Error>) in
                SPLFFI.queue.async {
                    defer { payload.wipe() }
                    let shouldStart = state.withLock { phase -> Bool in
                        guard phase == .pending else { return false }
                        phase = .inFlight
                        return true
                    }
                    guard shouldStart else {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    let raw = spl_pair_start(payload.baseAddress, payload.count)
                    state.withLock { $0 = .finished }
                    do {
                        let decoded = try SPLFFI.decodeAndFree(raw, as: PairStartResponse.self)
                        continuation.resume(returning: decoded)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            let needCancelPoll = state.withLock { phase -> Bool in
                switch phase {
                case .pending:
                    phase = .cancelled
                    return false
                case .inFlight:
                    return true
                case .finished, .cancelled:
                    return false
                }
            }
            guard needCancelPoll else { return }
            SPLFFI.queue.async {
                let deadline = ContinuousClock.now + .seconds(2)
                while ContinuousClock.now < deadline {
                    if state.withLock({ $0 }) == .finished {
                        return
                    }
                    if let ack = try? SPLFFI.callSyncScalar(as: PairCancelResponse.self, invoke: {
                        spl_pair_cancel(opID)
                    }), ack.cancelled {
                        return
                    }
                    usleep(5_000)
                }
            }
        }
    }

    static func resolveRelayPairEnrollment(
        credential: FFICredential,
        enrollError: FFIAbiError?,
        enrollStatus: UInt16?
    ) -> RelayEnrollment {
        if enrollError != nil {
            pairLog.notice("relay enrollment unavailable after relay pair status=\(enrollStatus ?? 0, privacy: .public)")
            return .unavailable
        }
        guard let token = credential.device_token, !token.isEmpty else {
            return .unavailable
        }
        let expiresAt = credential.device_token_expires_at.map(formatRFC3339(unixSeconds:))
        return .enrolled(deviceToken: token, expiresAt: expiresAt)
    }

    static func resolveDirectRelayEnrollment(
        credential: FFICredential,
        expectedEndpoint: RelayEndpoint?,
        relayAccessRejected: String?
    ) -> RelayEnrollment {
        if relayAccessRejected != nil {
            pairLog.notice("relay access rejected on direct pair")
            return .unavailable
        }
        guard let token = credential.device_token,
              !token.isEmpty,
              let originStr = credential.relay_origin,
              let originURL = URL(string: originStr),
              let expectedEndpoint,
              InstanceCapability.originsMatch(originURL, expectedEndpoint.url) else {
            if credential.device_token != nil {
                pairLog.notice("relay access origin mismatch on direct pair")
            }
            return .unavailable
        }
        let expiresAt = credential.device_token_expires_at.map(formatRFC3339(unixSeconds:))
        return .enrolled(deviceToken: token, expiresAt: expiresAt)
    }

    static func makeStoredPairing(
        credential: FFICredential,
        relayEndpoint: URL,
        relayEnrollment: RelayEnrollment,
        winningEndpoint: LocalEndpoint?,
        pairedAt: Date
    ) throws -> StoredPairing {
        let certificates = try? CertChain.certificates(fromPEM: credential.client_cert_pem)
        guard let clientCertificate = certificates?.first else {
            throw PairError.lanResponseInvalid(status: nil)
        }

        var localEndpoints: [LocalEndpoint]
        if let rawLocals = credential.local_endpoints {
            localEndpoints = rawLocals.compactMap(\.toLocalEndpoint)
        } else {
            localEndpoints = credential.endpoints.map {
                let normalizedPort = $0.port == 0 ? 7657 : Int($0.port)
                return LocalEndpoint(host: $0.host, port: normalizedPort, scope: "")
            }
        }

        if let winningEndpoint {
            let normalizedWinning = LocalEndpoint(
                host: winningEndpoint.host,
                port: winningEndpoint.port == 0 ? 7657 : winningEndpoint.port,
                scope: winningEndpoint.scope
            )
            let existingScope = localEndpoints.first {
                $0.host == normalizedWinning.host && $0.port == normalizedWinning.port
            }?.scope
            localEndpoints.removeAll {
                $0.host == normalizedWinning.host && $0.port == normalizedWinning.port
            }
            localEndpoints.insert(
                LocalEndpoint(
                    host: normalizedWinning.host,
                    port: normalizedWinning.port,
                    scope: existingScope ?? normalizedWinning.scope
                ),
                at: 0
            )
        }

        return StoredPairing(
            instanceID: credential.instance_id,
            homeLabel: credential.home_label,
            relayEndpoint: relayEndpoint.absoluteString,
            fingerprint: "sha256:\(CertChain.sha256Fingerprint(of: clientCertificate))",
            clientCertPEM: credential.client_cert_pem,
            clientKeyPEM: credential.client_key_pem,
            caChainPEM: joinPEMChain(credential.ca_chain_pem),
            relayEnrollment: relayEnrollment,
            localEndpoints: localEndpoints,
            pairedAt: pairedAt
        )
    }

    private static func joinPEMChain(_ chain: [String]) -> String {
        chain.map { pem in
            pem.hasSuffix("\n") ? pem : "\(pem)\n"
        }.joined()
    }

    private static func formatRFC3339(unixSeconds: Int64) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: Date(timeIntervalSince1970: Double(unixSeconds)))
    }

    // MARK: - Error Classification

    static func mapDirectPairError(
        _ error: FFIAbiError,
        candidates: [PairCandidate],
        localNetworkProbe: LocalNetworkProbe
    ) async -> Error {
        if error.code == "cancelled" {
            return CancellationError()
        }
        // Precedence 1: Explicit pairing-window closed / expired nonce.
        if error.httpStatus == 410 {
            return PairError.nonceExpired
        }
        if error.windowClosed == true || error.code == "pair_window_closed" || error.alertCode == 116 {
            return PairError.pairingWindowClosed
        }
        if let status = error.httpStatus {
            if (500...599).contains(status) {
                return PairError.lanRequestFailed(underlying: nil)
            }
            return PairError.lanResponseInvalid(status: Int(status))
        }
        if error.code == "pairing" {
            let lowered = error.message.lowercased()
            if lowered.contains("instance")
                || lowered.contains("pinned ca")
                || lowered.contains("ca spki")
                || lowered.contains("ca not self signed")
                || lowered.contains("fingerprint mismatch")
                || lowered.contains("public key")
                || lowered.contains("peer leaf") {
                return PairError.directInstanceMismatch
            }
            return PairError.lanResponseInvalid(status: nil)
        }
        let anyCandidateConnected = error.outcomes?.contains(where: \.succeeded) == true
        let loweredMsg = error.message.lowercased()
        // In `spl-transport`, a peer closing after TLS before completing the pairing HTTP
        // response yields `TransportError::Mux(MuxError::Incomplete)` (`code == "mux"`) or
        // post-TLS `code == "io"` with a succeeded candidate in `outcomes`.
        if error.code == "mux"
            || (error.code == "http" && loweredMsg.contains("eof"))
            || (anyCandidateConnected && error.code == "io") {
            return PairError.lanClosedBeforeResponse
        }

        // Precedence 2: CA fingerprint mismatch / unknown journal outranks localNetworkDenied.
        let sawCAMismatch = error.code == "unknown_journal"
            || error.failure == "unknown_journal"
            || (error.outcomes?.contains {
                $0.errorCode == "unknown_journal" || $0.unknownJournalJid != nil
            } ?? false)
        if sawCAMismatch {
            return candidates.count == 1
                ? PairError.lanCAFingerprintMismatch
                : PairError.lanCandidatesExhausted(sawCAFingerprintMismatch: true)
        }

        // If a candidate already established TLS before failing, skip local-network-denied
        // probing and candidate-exhaustion fallback.
        if anyCandidateConnected {
            if error.timedOut == true {
                return PairError.lanRequestFailed(underlying: DialError.connectTimeout)
            }
            return PairError.lanRequestFailed(underlying: DialError.connectionFailed(error.code))
        }

        // Precedence 3: Bounded Swift NWConnection local-network-denied probe (non-loopback only).
        if await localNetworkProbe(candidates) {
            return PairError.localNetworkDenied
        }

        if candidates.count > 1 {
            return PairError.lanCandidatesExhausted(sawCAFingerprintMismatch: false)
        }
        if error.timedOut == true {
            return PairError.lanRequestFailed(underlying: DialError.connectTimeout)
        }
        return PairError.lanRequestFailed(underlying: DialError.connectionFailed(error.code))
    }

    static func mapRelayPairError(_ error: FFIAbiError) -> Error {
        if error.code == "cancelled" {
            return CancellationError()
        }
        if error.httpStatus == 410 {
            return PairError.nonceExpired
        }
        if error.windowClosed == true
            || error.code == "pair_window_closed"
            || error.code == "relay_pair_window_closed"
            || error.relayError == "pair_window_closed"
            || error.alertCode == 116 {
            return PairError.pairingWindowClosed
        }
        if error.code == "relay_unauthorized" || error.relayError == "unauthorized" {
            return PairError.pairingWindowClosed
        }
        if error.code == "relay_unpaid" || error.relayError == "unpaid" {
            return PairError.relayRequestFailed(underlying: DialError.relayNotEntitled)
        }
        if error.code == "relay_unknown_instance" || error.relayError == "unknown_instance" {
            return PairError.relayRequestFailed(underlying: DialError.relayInstanceUnknown)
        }
        if let status = error.httpStatus {
            if (500...599).contains(status) {
                return PairError.relayRequestFailed(underlying: nil)
            }
            return PairError.relayResponseInvalid(status: Int(status))
        }
        if error.code == "unknown_journal" || error.failure == "unknown_journal" {
            return PairError.lanCAFingerprintMismatch
        }
        if error.code == "pairing" {
            let lowered = error.message.lowercased()
            if lowered.contains("relay_access")
                || lowered.contains("relay access")
                || lowered.contains("bootstrap") {
                return PairError.relayAccessInvalid
            }
            if lowered.contains("instance")
                || lowered.contains("pinned ca")
                || lowered.contains("ca spki")
                || lowered.contains("ca not self signed")
                || lowered.contains("fingerprint mismatch")
                || lowered.contains("public key")
                || lowered.contains("peer leaf") {
                return PairError.relayInstanceMismatch
            }
            return PairError.relayResponseInvalid(status: nil)
        }
        if let upgrade = error.relayUpgradeStatus {
            return PairError.relayRequestFailed(underlying: DialError.wsHandshakeFailed(httpStatus: Int(upgrade)))
        }
        if error.timedOut == true {
            return PairError.relayRequestFailed(underlying: DialError.connectTimeout)
        }
        return PairError.relayRequestFailed(underlying: DialError.connectionFailed(error.code))
    }
}
