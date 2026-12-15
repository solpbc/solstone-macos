// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import ImportArchiveBridge

public enum PairLinkKind: Sendable, Equatable, Hashable {
    case direct
    case relay
}

public struct PairCandidate: Sendable, Equatable, Hashable {
    public let address: String
    public let port: UInt16

    public init(address: String, port: UInt16) {
        self.address = address
        self.port = port
    }
}

public enum PairURLError: Error, Equatable, Sendable {
    case wrongScheme(String?)
    case wrongHost(String?)
    case wrongPath(String)
    case missingFragment
    case invalidBase32(Crockford32Error)
    case invalidVersion(UInt8)
    case unsupportedAddrType(UInt8)
    case unsupportedCAFingerprintTag(UInt8)
    case invalidRelayOrigin
    case truncated(expected: Int, got: Int)
    case lengthMismatch(expected: Int, got: Int)
    case invalidCandidateCount(UInt8)
    case disallowedDirectAddress(String)
    case malformedOuterURL
}

private struct ParsePairLinkRequest: Encodable {
    let link: String
    let admission: String
    let normalize_zero_port: Bool
}

private struct ParsePairLinkResponse: Decodable {
    struct Candidate: Decodable {
        let host: String
        let port: UInt16
    }

    let kind: String
    let candidates: [Candidate]?
    let nonce_hex: String?
    let ca_fp_prefix_hex: String?
    let s_hex: String?
    let ca_fp_spki_hex: String?
    let relay_origin: String?
    let effective_relay_origin: String?
}

public struct PairURL: Sendable, Equatable, Hashable {
    private static let directVersion: UInt8 = 0x04
    private static let multiVersion: UInt8 = 0x05
    private static let relayVersion: UInt8 = 0x06

    let version: UInt8
    public let kind: PairLinkKind
    public let candidates: [PairCandidate]
    public let nonceBytes: [UInt8]
    public let sBytes: [UInt8]
    public let caPin: PairingCAPin
    public let relayOrigin: RelayOrigin?

    public var caFingerprintBytes: [UInt8] {
        caPin.prefixBytes
    }

    public static func parse(_ url: URL) throws -> PairURL {
        try PairURL(url: url)
    }

    public init(string: String) throws {
        guard let url = URL(string: string) else {
            throw PairURLError.malformedOuterURL
        }
        try self.init(url: url)
    }

    public init(url: URL) throws {
        guard url.scheme?.lowercased() == "https" else {
            throw PairURLError.wrongScheme(url.scheme)
        }
        guard url.host?.lowercased() == "go.solstone.app" else {
            throw PairURLError.wrongHost(url.host)
        }
        guard url.path == "/p" else {
            throw PairURLError.wrongPath(url.path)
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let fragment = components.percentEncodedFragment,
              !fragment.isEmpty else {
            throw PairURLError.missingFragment
        }

        let resp: ParsePairLinkResponse
        do {
            resp = try SPLFFI.callSync(
                ParsePairLinkRequest(
                    link: url.absoluteString,
                    admission: "strict_native",
                    normalize_zero_port: false
                ),
                as: ParsePairLinkResponse.self
            ) { ptr, len in
                spl_parse_pair_link(ptr, len)
            }
        } catch let error as FFIAbiError {
            throw Self.mapError(error)
        }

        switch resp.kind {
        case "direct":
            guard let rawCandidates = resp.candidates,
                  !rawCandidates.isEmpty,
                  let nonceHex = resp.nonce_hex,
                  let nonce = CertChain.decodeHex(nonceHex),
                  let fpHex = resp.ca_fp_prefix_hex,
                  let fp = CertChain.decodeHex(fpHex) else {
                throw PairURLError.malformedOuterURL
            }
            let parsedCandidates = rawCandidates.map { PairCandidate(address: $0.host, port: $0.port) }
            self.version = parsedCandidates.count == 1 ? Self.directVersion : Self.multiVersion
            self.kind = .direct
            self.candidates = parsedCandidates
            self.nonceBytes = nonce
            self.sBytes = []
            self.caPin = PairingCAPin(kind: .certificateSHA256, prefixBytes: fp)
            self.relayOrigin = nil

        case "relay":
            guard let sHex = resp.s_hex,
                  let s = CertChain.decodeHex(sHex),
                  let spkiHex = resp.ca_fp_spki_hex,
                  let spki = CertChain.decodeHex(spkiHex) else {
                throw PairURLError.malformedOuterURL
            }
            let origin: RelayOrigin
            if let custom = resp.relay_origin {
                guard let customURL = URL(string: custom),
                      let validated = try? RelayEndpoint(customURL) else {
                    throw PairURLError.invalidRelayOrigin
                }
                origin = .custom(validated.url)
            } else {
                origin = .wellKnown
            }
            self.version = Self.relayVersion
            self.kind = .relay
            self.candidates = []
            self.nonceBytes = []
            self.sBytes = s
            self.caPin = PairingCAPin(kind: .spkiSHA256, prefixBytes: spki)
            self.relayOrigin = origin

        default:
            throw PairURLError.malformedOuterURL
        }
    }

    func admitDirectCandidates() throws {
        if let refused = candidates.first(where: {
            !TunnelAddressClassifier.isValidDirectDialAddressLiteral($0.address)
        }) {
            throw PairURLError.disallowedDirectAddress(refused.address)
        }
    }

    private static func mapError(_ error: FFIAbiError) -> PairURLError {
        guard let detail = error.pairLink else {
            return .malformedOuterURL
        }
        switch detail.kind {
        case "missing_fragment":
            return .missingFragment
        case "invalid_symbol":
            let ch = detail.symbol?.first ?? Character("?")
            return .invalidBase32(.outOfAlphabet(ch))
        case "non_zero_padding":
            return .invalidBase32(.nonCanonicalPadBits)
        case "unsupported_version":
            return .invalidVersion(detail.version ?? 0)
        case "unsupported_address_type":
            return .unsupportedAddrType(detail.addressType ?? 0)
        case "invalid_candidate_count":
            return .invalidCandidateCount(detail.count ?? 0)
        case "disallowed_direct_ipv4":
            return .disallowedDirectAddress(detail.address ?? "")
        case "unknown_ca_fp_tag":
            return .unsupportedCAFingerprintTag(detail.tag ?? 0)
        case "length_mismatch":
            return .lengthMismatch(expected: detail.expected ?? 0, got: detail.got ?? 0)
        case "truncated":
            return .truncated(expected: detail.expected ?? 0, got: detail.got ?? 0)
        case "bad_relay_origin":
            return .invalidRelayOrigin
        default:
            return .malformedOuterURL
        }
    }
}
