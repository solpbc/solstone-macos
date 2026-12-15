// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import os
@testable import SolstoneSPL
import Testing
@testable import solstone

@Suite("SolstoneSPL Admission, PairClient & Relay Validation")
struct SolstoneSPLAdmissionTests {
    // Crockford Base32 encoder for deterministic test pair-link construction.
    private static func crockfordEncode(_ bytes: [UInt8]) -> String {
        let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
        var out = ""
        var acc: UInt32 = 0
        var bits = 0
        for b in bytes {
            acc = (acc << 8) | UInt32(b)
            bits += 8
            while bits >= 5 {
                bits -= 5
                out.append(alphabet[Int((acc >> bits) & 0x1f)])
            }
        }
        if bits > 0 {
            out.append(alphabet[Int((acc << (5 - bits)) & 0x1f)])
        }
        return out
    }

    private static func makeV04Link(ip: [UInt8], port: UInt16, extraBytes: [UInt8] = []) -> String {
        var payload: [UInt8] = [0x04, 0x01]
        payload.append(contentsOf: ip)
        payload.append(UInt8(port >> 8))
        payload.append(UInt8(port & 0xff))
        payload.append(contentsOf: [UInt8](repeating: 0x11, count: 16))
        payload.append(contentsOf: [UInt8](repeating: 0x22, count: 16))
        payload.append(contentsOf: extraBytes)
        return "https://go.solstone.app/p#\(crockfordEncode(payload))"
    }

    private static func makeV05Link(ips: [[UInt8]], port: UInt16, declaredCount: UInt8? = nil, extraBytes: [UInt8] = []) -> String {
        var payload: [UInt8] = [0x05, 0x01, declaredCount ?? UInt8(ips.count), UInt8(port >> 8), UInt8(port & 0xff)]
        for ip in ips { payload.append(contentsOf: ip) }
        payload.append(contentsOf: [UInt8](repeating: 0x33, count: 16))
        payload.append(contentsOf: [UInt8](repeating: 0x44, count: 16))
        payload.append(contentsOf: extraBytes)
        return "https://go.solstone.app/p#\(crockfordEncode(payload))"
    }

    private static func makeV06Link(customOrigin: String?) -> String {
        var payload: [UInt8] = [0x06]
        payload.append(contentsOf: [UInt8](repeating: 0x55, count: 8))
        payload.append(0x01)
        payload.append(contentsOf: [UInt8](repeating: 0x66, count: 16))
        if let customOrigin {
            let bytes = Array(customOrigin.utf8)
            payload.append(UInt8(bytes.count))
            payload.append(contentsOf: bytes)
        } else {
            payload.append(0x00)
        }
        return "https://go.solstone.app/p#\(crockfordEncode(payload))"
    }

    private static func makeJWT(_ claims: [String: Any]) throws -> String {
        let header = Data("{\"alg\":\"EdDSA\",\"typ\":\"JWT\"}".utf8)
            .base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let body = try JSONSerialization.data(withJSONObject: claims, options: [.sortedKeys])
            .base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return "\(header).\(body).sig"
    }

    @Test func strictNativeAdmissionRejectsNonHTTPS06ExactLengthsAndRetainsPortZero() throws {
        // 1. Pre-dial non-HTTPS 06 rejection across PairURL & SolstoneURLIngress
        for badOrigin in ["http://relay.example", "ws://relay.example", "https://relay.example/path", "ftp://relay.example"] {
            let link = Self.makeV06Link(customOrigin: badOrigin)
            #expect(throws: PairURLError.invalidRelayOrigin) {
                _ = try PairURL(string: link)
            }
            let customScheme = "solstone://pair#\(link.split(separator: "#")[1])"
            #expect(translatePairingLink(customScheme) == .failure(.invalidRelayOrigin))
            #expect(translatePairingLink(link) == .failure(.invalidRelayOrigin))
        }

        // Valid custom HTTPS 06 origin succeeds
        let valid06 = try PairURL(string: Self.makeV06Link(customOrigin: "https://relay.example:8443"))
        #expect(valid06.kind == .relay)
        #expect(valid06.relayOrigin == .custom(URL(string: "https://relay.example:8443")!))

        // 2. Exact 04 length (40 B) and port-0 retention
        let v04PortZero = try PairURL(string: Self.makeV04Link(ip: [192, 168, 1, 10], port: 0))
        #expect(v04PortZero.candidates == [PairCandidate(address: "192.168.1.10", port: 0)])

        #expect(throws: PairURLError.lengthMismatch(expected: 40, got: 41)) {
            _ = try PairURL(string: Self.makeV04Link(ip: [192, 168, 1, 10], port: 7657, extraBytes: [0x99]))
        }

        // 3. Exact 05 lengths (37 + 4*count) & candidate count 1..4
        let v05Two = try PairURL(string: Self.makeV05Link(ips: [[192, 168, 1, 10], [10, 0, 0, 5]], port: 0))
        #expect(v05Two.candidates.count == 2)
        #expect(v05Two.candidates.allSatisfy { $0.port == 0 })

        #expect(throws: PairURLError.invalidCandidateCount(0)) {
            _ = try PairURL(string: Self.makeV05Link(ips: [], port: 7657, declaredCount: 0))
        }
        #expect(throws: PairURLError.invalidCandidateCount(5)) {
            _ = try PairURL(string: Self.makeV05Link(ips: [[10, 0, 0, 1], [10, 0, 0, 2], [10, 0, 0, 3], [10, 0, 0, 4], [10, 0, 0, 5]], port: 7657, declaredCount: 5))
        }

        // 4. Disallowed direct addresses (0.0.0.0, 224.0.0.1)
        #expect(throws: PairURLError.disallowedDirectAddress("0.0.0.0")) {
            _ = try PairURL(string: Self.makeV04Link(ip: [0, 0, 0, 0], port: 7657))
        }
        #expect(throws: PairURLError.disallowedDirectAddress("224.0.0.1")) {
            _ = try PairURL(string: Self.makeV04Link(ip: [224, 0, 0, 1], port: 7657))
        }

        // 5. InvalidSymbol(char) offending character preservation
        #expect(throws: PairURLError.invalidBase32(.outOfAlphabet("!"))) {
            _ = try PairURL(string: "https://go.solstone.app/p#ABC!DEF")
        }
        #expect(throws: PairURLError.invalidBase32(.outOfAlphabet("U"))) {
            _ = try PairURL(string: "https://go.solstone.app/p#ABCUDEF")
        }
    }

    @Test func pairClientCandidateOrderWinningEndpointExpectedOriginAndErrorPrecedence() async throws {
        // 1. orderCandidates valid permutation vs invalid fallback
        let a = PairCandidate(address: "192.168.1.1", port: 7657)
        let b = PairCandidate(address: "10.0.0.2", port: 7657)
        #expect(PairClient.validatedOrderedCandidates(requested: [b, a], canonical: [a, b]) == [b, a])
        #expect(PairClient.validatedOrderedCandidates(requested: [a, a], canonical: [a, b]) == [a, b])
        #expect(PairClient.validatedOrderedCandidates(requested: [a], canonical: [a, b]) == [a, b])

        // 2. Winning endpoint promoted to localEndpoints[0] preserving existing scope
        let cred = FFICredential(
            client_key_pem: "KEY",
            client_cert_pem: testCACertPEM,
            ca_chain_pem: [testCACertPEM],
            ca_fp_prefix: [1, 2, 3, 4],
            instance_id: "inst-1",
            home_label: "oak-river",
            endpoints: [.init(host: "10.0.0.1", port: 7657)],
            home_attestation: nil,
            local_endpoints: [
                .init(ip: "10.0.0.1", host: nil, port: 7657, scope: "vpn"),
                .init(ip: "192.168.1.20", host: nil, port: 7657, scope: "lan"),
            ],
            relay_origin: "https://link.solstone.app",
            device_token: "tok-abc",
            device_token_expires_at: 1_800_000_000
        )
        let stored = try PairClient.makeStoredPairing(
            credential: cred,
            relayEndpoint: URL(string: "https://link.solstone.app")!,
            relayEnrollment: .unavailable,
            winningEndpoint: LocalEndpoint(host: "192.168.1.20", port: 7657, scope: ""),
            pairedAt: Date(timeIntervalSince1970: 1_765_000_000)
        )
        #expect(stored.localEndpoints.first == LocalEndpoint(host: "192.168.1.20", port: 7657, scope: "lan"))
        #expect(stored.localEndpoints.count == 2)

        // 2b. Port-0 direct-pair promotion normalizes winningEndpoint and credential.endpoints port 0 -> 7657
        // and deduplicates cleanly preserving scope.
        let port0Cred = FFICredential(
            client_key_pem: "KEY",
            client_cert_pem: testCACertPEM,
            ca_chain_pem: [testCACertPEM],
            ca_fp_prefix: [1, 2, 3, 4],
            instance_id: "inst-port0",
            home_label: "oak-river",
            endpoints: [.init(host: "192.168.1.20", port: 0)],
            home_attestation: nil,
            local_endpoints: [
                .init(ip: "192.168.1.20", host: nil, port: 7657, scope: "lan"),
            ],
            relay_origin: nil,
            device_token: nil,
            device_token_expires_at: nil
        )
        let storedPort0 = try PairClient.makeStoredPairing(
            credential: port0Cred,
            relayEndpoint: URL(string: "https://link.solstone.app")!,
            relayEnrollment: .unavailable,
            winningEndpoint: LocalEndpoint(host: "192.168.1.20", port: 0, scope: ""),
            pairedAt: Date(timeIntervalSince1970: 1_765_000_000)
        )
        #expect(storedPort0.localEndpoints == [LocalEndpoint(host: "192.168.1.20", port: 7657, scope: "lan")])

        let fallbackPort0Cred = FFICredential(
            client_key_pem: "KEY",
            client_cert_pem: testCACertPEM,
            ca_chain_pem: [testCACertPEM],
            ca_fp_prefix: [1, 2, 3, 4],
            instance_id: "inst-port0-fallback",
            home_label: "oak-river",
            endpoints: [.init(host: "192.168.1.55", port: 0)],
            home_attestation: nil,
            local_endpoints: nil,
            relay_origin: nil,
            device_token: nil,
            device_token_expires_at: nil
        )
        let storedFallbackPort0 = try PairClient.makeStoredPairing(
            credential: fallbackPort0Cred,
            relayEndpoint: URL(string: "https://link.solstone.app")!,
            relayEnrollment: .unavailable,
            winningEndpoint: nil,
            pairedAt: Date(timeIntervalSince1970: 1_765_000_000)
        )
        #expect(storedFallbackPort0.localEndpoints == [LocalEndpoint(host: "192.168.1.55", port: 7657, scope: "")])

        // 3. Direct-pair expectedOrigin check & enroll_error preservation (degrades cleanly to .unavailable)
        let matching = PairClient.resolveDirectRelayEnrollment(
            credential: cred,
            expectedEndpoint: try RelayEndpoint(URL(string: "https://link.solstone.app:443")!),
            relayAccessRejected: nil
        )
        if case .enrolled(let token, _) = matching {
            #expect(token == "tok-abc")
        } else {
            Issue.record("expected matching origin to enroll")
        }

        let mismatched = PairClient.resolveDirectRelayEnrollment(
            credential: cred,
            expectedEndpoint: try RelayEndpoint(URL(string: "https://other.relay.example")!),
            relayAccessRejected: nil
        )
        #expect(mismatched == .unavailable)

        // Pass token-bearing `cred` so rejecting `relayAccessRejected` genuinely exercises the guard.
        let enrollErrorPreserved = PairClient.resolveDirectRelayEnrollment(
            credential: cred,
            expectedEndpoint: try RelayEndpoint(URL(string: "https://link.solstone.app")!),
            relayAccessRejected: "relay enroll returned 503"
        )
        #expect(enrollErrorPreserved == .unavailable)
        let pairedWithEnrollError = try PairClient.makeStoredPairing(
            credential: cred,
            relayEndpoint: URL(string: "https://link.solstone.app")!,
            relayEnrollment: enrollErrorPreserved,
            winningEndpoint: nil,
            pairedAt: Date(timeIntervalSince1970: 1_765_000_000)
        )
        #expect(pairedWithEnrollError.instanceID == "inst-1")
        #expect(pairedWithEnrollError.relayEnrollment == .unavailable)

        // Relay-pair enroll_error degrades cleanly to .unavailable even when credential carries a token;
        // without enroll_error the token enrolls cleanly.
        let relayPairEnrollFailed = PairClient.resolveRelayPairEnrollment(
            credential: cred,
            enrollError: FFIAbiError.simple(code: "relay_enroll_failed", message: "relay enroll 503"),
            enrollStatus: 503
        )
        #expect(relayPairEnrollFailed == .unavailable)
        let relayPairEnrolled = PairClient.resolveRelayPairEnrollment(
            credential: cred,
            enrollError: nil,
            enrollStatus: nil
        )
        if case .enrolled(let tok, _) = relayPairEnrolled {
            #expect(tok == "tok-abc")
        } else {
            Issue.record("expected token-bearing relay pair without enroll_error to enroll")
        }

        // 4. Distinct HTTP 403 "pairing window closed" vs other HTTP 403 (direct AND relay)
        // plus actionable pairing error message classification.
        let closedErr = FFIAbiError(
            code: "http_403", message: "rejected", pairLink: nil, httpStatus: 403,
            alertCode: nil, windowClosed: true, relayError: nil, relayWsClose: nil,
            relayUpgradeStatus: nil, failure: nil, unknownJournal: nil,
            peerResetReason: nil, peerResetCode: nil, timedOut: nil, outcomes: nil
        )
        let mappedClosed = await PairClient.mapDirectPairError(closedErr, candidates: [a], localNetworkProbe: { _ in true })
        #expect((mappedClosed as? PairError) == .pairingWindowClosed)
        let mappedRelayClosed = PairClient.mapRelayPairError(closedErr)
        #expect((mappedRelayClosed as? PairError) == .pairingWindowClosed)

        let generic403 = FFIAbiError(
            code: "http_403", message: "forbidden", pairLink: nil, httpStatus: 403,
            alertCode: nil, windowClosed: false, relayError: nil, relayWsClose: nil,
            relayUpgradeStatus: nil, failure: nil, unknownJournal: nil,
            peerResetReason: nil, peerResetCode: nil, timedOut: nil, outcomes: nil
        )
        let mapped403 = await PairClient.mapDirectPairError(generic403, candidates: [a], localNetworkProbe: { _ in true })
        #expect((mapped403 as? PairError) == .lanResponseInvalid(status: 403))
        let mappedRelay403 = PairClient.mapRelayPairError(generic403)
        #expect((mappedRelay403 as? PairError) == .relayResponseInvalid(status: 403))

        // Post-TLS close before response (`code == "mux"` incomplete or post-TLS-win `code == "io"`)
        // MUST map to `.lanClosedBeforeResponse` without invoking `localNetworkProbe` or returning
        // `.lanCandidatesExhausted`.
        let muxProbeCount = OSAllocatedUnfairLock(initialState: 0)
        let muxIncomplete = FFIAbiError(
            code: "mux",
            message: "mux error: response not complete (stream not closed)",
            pairLink: nil, httpStatus: nil, alertCode: nil, windowClosed: nil,
            relayError: nil, relayWsClose: nil, relayUpgradeStatus: nil,
            failure: nil, unknownJournal: nil, peerResetReason: nil,
            peerResetCode: nil, timedOut: nil,
            outcomes: [.init(ordinal: 0, host: "192.168.1.10", port: 7657, succeeded: true, errorCode: nil, alertCode: nil, unknownJournalJid: nil)]
        )
        let mappedMux = await PairClient.mapDirectPairError(muxIncomplete, candidates: [a, b]) { _ in
            muxProbeCount.withLock { $0 += 1 }
            return true
        }
        #expect((mappedMux as? PairError) == .lanClosedBeforeResponse)
        #expect(muxProbeCount.withLock { $0 } == 0)

        let postTLSIo = FFIAbiError(
            code: "io",
            message: "unexpected eof",
            pairLink: nil, httpStatus: nil, alertCode: nil, windowClosed: nil,
            relayError: nil, relayWsClose: nil, relayUpgradeStatus: nil,
            failure: nil, unknownJournal: nil, peerResetReason: nil,
            peerResetCode: nil, timedOut: nil,
            outcomes: [.init(ordinal: 0, host: "192.168.1.10", port: 7657, succeeded: true, errorCode: nil, alertCode: nil, unknownJournalJid: nil)]
        )
        let mappedPostTLSIo = await PairClient.mapDirectPairError(postTLSIo, candidates: [a, b]) { _ in
            muxProbeCount.withLock { $0 += 1 }
            return true
        }
        #expect((mappedPostTLSIo as? PairError) == .lanClosedBeforeResponse)
        #expect(muxProbeCount.withLock { $0 } == 0)

        let relayBootstrapMalformed = FFIAbiError(
            code: "pairing", message: "relay bootstrap malformed", pairLink: nil, httpStatus: nil,
            alertCode: nil, windowClosed: nil, relayError: nil, relayWsClose: nil,
            relayUpgradeStatus: nil, failure: nil, unknownJournal: nil,
            peerResetReason: nil, peerResetCode: nil, timedOut: nil, outcomes: nil
        )
        #expect((PairClient.mapRelayPairError(relayBootstrapMalformed) as? PairError) == .relayAccessInvalid)

        let relayPinnedCAMismatch = FFIAbiError(
            code: "pairing", message: "relay pinned ca not found", pairLink: nil, httpStatus: nil,
            alertCode: nil, windowClosed: nil, relayError: nil, relayWsClose: nil,
            relayUpgradeStatus: nil, failure: nil, unknownJournal: nil,
            peerResetReason: nil, peerResetCode: nil, timedOut: nil, outcomes: nil
        )
        #expect((PairClient.mapRelayPairError(relayPinnedCAMismatch) as? PairError) == .relayInstanceMismatch)

        let directPinnedCAMismatch = FFIAbiError(
            code: "pairing", message: "direct pinned ca not found", pairLink: nil, httpStatus: nil,
            alertCode: nil, windowClosed: nil, relayError: nil, relayWsClose: nil,
            relayUpgradeStatus: nil, failure: nil, unknownJournal: nil,
            peerResetReason: nil, peerResetCode: nil, timedOut: nil, outcomes: nil
        )
        let mappedDirectPinned = await PairClient.mapDirectPairError(directPinnedCAMismatch, candidates: [a], localNetworkProbe: { _ in true })
        #expect((mappedDirectPinned as? PairError) == .directInstanceMismatch)

        let malformedResp = FFIAbiError(
            code: "pairing", message: "pair response malformed", pairLink: nil, httpStatus: nil,
            alertCode: nil, windowClosed: nil, relayError: nil, relayWsClose: nil,
            relayUpgradeStatus: nil, failure: nil, unknownJournal: nil,
            peerResetReason: nil, peerResetCode: nil, timedOut: nil, outcomes: nil
        )
        #expect((PairClient.mapRelayPairError(malformedResp) as? PairError) == .relayResponseInvalid(status: nil))
        let mappedDirectMalformed = await PairClient.mapDirectPairError(malformedResp, candidates: [a], localNetworkProbe: { _ in true })
        #expect((mappedDirectMalformed as? PairError) == .lanResponseInvalid(status: nil))

        let relayIoUnreachable = FFIAbiError(
            code: "io", message: "connection refused", pairLink: nil, httpStatus: nil,
            alertCode: nil, windowClosed: nil, relayError: nil, relayWsClose: nil,
            relayUpgradeStatus: nil, failure: "unreachable", unknownJournal: nil,
            peerResetReason: nil, peerResetCode: nil, timedOut: nil, outcomes: nil
        )
        if case .relayRequestFailed(let underlying) = PairClient.mapRelayPairError(relayIoUnreachable) as? PairError {
            #expect((underlying as? DialError) == .connectionFailed("io"))
        } else {
            Issue.record("expected relayRequestFailed(.connectionFailed(\"io\")) for closed TCP relay")
        }

        // 5. Precedence: CA mismatch outranks localNetworkDenied
        let caMismatch = FFIAbiError(
            code: "unknown_journal", message: "mismatch", pairLink: nil, httpStatus: nil,
            alertCode: nil, windowClosed: false, relayError: nil, relayWsClose: nil,
            relayUpgradeStatus: nil, failure: "unknown_journal", unknownJournal: nil,
            peerResetReason: nil, peerResetCode: nil, timedOut: nil, outcomes: nil
        )
        let mappedCA = await PairClient.mapDirectPairError(caMismatch, candidates: [a], localNetworkProbe: { _ in true })
        #expect((mappedCA as? PairError) == .lanCAFingerprintMismatch)

        // 6. LocalNetworkDeniedProbe skips loopback strictly with zero false positive
        let loopbackDenied = await LocalNetworkDeniedProbe.probe(
            candidates: [PairCandidate(address: "127.0.0.1", port: 7657), PairCandidate(address: "::1", port: 7657)]
        )
        #expect(loopbackDenied == false)
    }

    @Test func deviceTokenClaims30DayGraceCutoffAndRelayAccessValidationStrictness() throws {
        let now = Date(timeIntervalSince1970: 1_765_000_000)

        // nil / malformed / ttl <= 0 -> true
        #expect(DeviceTokenClaims.needsRefresh(token: nil, now: now) == true)
        #expect(DeviceTokenClaims.needsRefresh(token: "not-a-jwt", now: now) == true)
        let zeroTTL = DeviceTokenClaims(issuedAt: now, expiresAt: now, version: 2)
        #expect(zeroTTL.needsRefresh(now: now) == true)

        // 50% of TTL -> false; 81% of TTL -> true
        let claims = DeviceTokenClaims(
            issuedAt: Date(timeIntervalSince1970: 1_000),
            expiresAt: Date(timeIntervalSince1970: 2_000),
            version: 2
        )
        #expect(claims.needsRefresh(now: Date(timeIntervalSince1970: 1_500)) == false)
        #expect(claims.needsRefresh(now: Date(timeIntervalSince1970: 1_810)) == true)

        // Past 30-day post-expiry grace cutoff -> false
        let pastGrace = claims.expiresAt.addingTimeInterval(30.0 * 86400.0 + 1.0)
        #expect(claims.needsRefresh(now: pastGrace) == false)

        // Exact 2-key not_configured accepted; extra field rejected
        let validNotConfigured = Data(#"{"protocol_version":2,"status":"not_configured"}"#.utf8)
        #expect(try RelayAccessValidation.decode(validNotConfigured, expectedInstanceID: "inst-1", now: now) == .notConfigured)

        let extraNotConfigured = Data(#"{"protocol_version":2,"status":"not_configured","extra":1}"#.utf8)
        #expect(throws: InstanceCapabilityError.extraFields) {
            _ = try RelayAccessValidation.decode(extraNotConfigured, expectedInstanceID: "inst-1", now: now)
        }

        // :443 canonicalization
        let canon = try RelayAccessValidation.normalizedOrigin(URL(string: "https://LINK.SOLSTONE.APP:443/")!)
        #expect(canon.absoluteString == "https://link.solstone.app")

        // Strict 9-key v2 token + ready decode through spl_validate_relay_access
        let iat = Int64(now.timeIntervalSince1970) - 10
        let exp = Int64(now.timeIntervalSince1970) + 3600
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        let expRFC = formatter.string(from: Date(timeIntervalSince1970: Double(exp)))

        let validJWT = try Self.makeJWT([
            "iss": "https://link.solstone.app",
            "sub": "instance:inst-1",
            "aud": "spl-relay",
            "scope": "session.dial",
            "ver": 2,
            "instance_id": "inst-1",
            "iat": iat,
            "exp": exp,
            "jti": "jti-1",
        ])
        try RelayAccessValidation.validateV2Token(validJWT, expectedInstanceID: "inst-1", expiresAt: expRFC, now: now)

        let readyPayload = try JSONSerialization.data(withJSONObject: [
            "protocol_version": 2,
            "status": "ready",
            "relay_origin": "https://link.solstone.app:443",
            "instance_id": "inst-1",
            "device_token": validJWT,
            "expires_at": expRFC,
        ])
        let decodedReady = try RelayAccessValidation.decode(readyPayload, expectedInstanceID: "inst-1", now: now)
        if case .ready(let access) = decodedReady {
            #expect(access.relayOrigin.absoluteString == "https://link.solstone.app")
            #expect(access.deviceToken == validJWT)
        } else {
            Issue.record("expected .ready status")
        }

        // Clock skew (> now + 60) rejected
        let skewJWT = try Self.makeJWT([
            "iss": "https://link.solstone.app",
            "sub": "instance:inst-1",
            "aud": "spl-relay",
            "scope": "session.dial",
            "ver": 2,
            "instance_id": "inst-1",
            "iat": Int64(now.timeIntervalSince1970) + 120,
            "exp": Int64(now.timeIntervalSince1970) + 3600,
            "jti": "jti-skew",
        ])
        #expect(throws: InstanceCapabilityError.clockSkew) {
            try RelayAccessValidation.validateV2Token(skewJWT, expectedInstanceID: "inst-1", expiresAt: expRFC, now: now)
        }
    }

    @Test func macRelayTokenRefresherStatusGatingDistinguishesDefinitiveVsTransientAnd410() async throws {
        let now = Date(timeIntervalSince1970: 1_765_000_000)
        let iat = Int64(now.timeIntervalSince1970) - 900
        let exp = Int64(now.timeIntervalSince1970) + 100
        let jwt = try Self.makeJWT([
            "iss": "https://link.solstone.app",
            "sub": "instance:inst-1",
            "aud": "spl-relay",
            "scope": "session.dial",
            "ver": 2,
            "instance_id": "inst-1",
            "iat": iat,
            "exp": exp,
            "jti": "jti-old",
        ])
        let p = StoredPairing(
            instanceID: "inst-1",
            homeLabel: "home",
            relayEndpoint: "https://link.solstone.app",
            fingerprint: "sha256:aa",
            clientCertPEM: testCACertPEM,
            clientKeyPEM: "KEY",
            caChainPEM: testCACertPEM,
            relayEnrollment: .enrolled(deviceToken: jwt, expiresAt: nil),
            localEndpoints: [],
            pairedAt: now
        )

        let r401Expired = MacRelayTokenRefresher(send: { _ in (401, Data(#"{"reason":"expired"}"#.utf8)) })
        #expect(await r401Expired.refreshNow(pairing: p, now: now) == .definitiveAuthFailure)

        let r403Revoked = MacRelayTokenRefresher(send: { _ in (403, Data(#"{"error":"instance revoked"}"#.utf8)) })
        #expect(await r403Revoked.refreshNow(pairing: p, now: now) == .definitiveAuthFailure)

        let r403WAF = MacRelayTokenRefresher(send: { _ in (403, Data("<html>WAF blocked</html>".utf8)) })
        #expect(await r403WAF.refreshNow(pairing: p, now: now) == .transientFailure(p))

        let r404 = MacRelayTokenRefresher(send: { _ in (404, Data(#"{"error":"not found"}"#.utf8)) })
        #expect(await r404.refreshNow(pairing: p, now: now) == .transientFailure(p))

        let r410 = MacRelayTokenRefresher(send: { _ in (410, Data(#"{"error":"renew"}"#.utf8)) })
        #expect(await r410.refreshNow(pairing: p, now: now) == .renewFromHome(p))
    }
}
