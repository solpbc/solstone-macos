// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Crypto
import Foundation
import ImportArchiveBridge
import Security

public enum PairingCAPinKind: Sendable, Equatable, Hashable {
    case certificateSHA256
    case spkiSHA256
}

public struct PairingCAPin: Sendable, Equatable, Hashable {
    public let kind: PairingCAPinKind
    public let prefixBytes: [UInt8]

    public init(kind: PairingCAPinKind, prefixBytes: [UInt8]) {
        self.kind = kind
        self.prefixBytes = prefixBytes
    }
}

public enum CertChainError: Error, Equatable, Sendable {
    case invalidPEM
    case emptyChain
    case invalidCertificate
    case invalidPublicKey
    case nonCanonicalP256SPKI
}

private struct ExtractCaJidRequest: Encodable {
    let ca_pem: String
}

private struct ExtractCaJidResponse: Decodable {
    let jid: String
}

private struct CertChainFingerprintsRequest: Encodable {
    let pem_chain: [String]
}

private struct CertChainFingerprintsResponse: Decodable {
    let fingerprints: [String]
}

private struct VerifyKeyBindingRequest: Encodable {
    let cert_pem: String
    let key_pem: String
}

private struct VerifyKeyBindingResponse: Decodable {
    let matches: Bool
}

/// Certificate helpers for pair-response storage, CA-chain pinning, and journal ID extraction.
public enum CertChain {
    public static func certificates(fromPEM pem: String) throws -> [SecCertificate] {
        let blocks = try pemBlocks(from: pem, label: "CERTIFICATE")
        guard !blocks.isEmpty else {
            throw CertChainError.emptyChain
        }

        return try blocks.map { der in
            guard let certificate = SecCertificateCreateWithData(nil, Data(der) as CFData) else {
                throw CertChainError.invalidCertificate
            }
            return certificate
        }
    }

    public static func sha256Fingerprint(of certificate: SecCertificate) -> String {
        let data = SecCertificateCopyData(certificate) as Data
        return hex(SHA256.hash(data: data))
    }

    public static func pinMatches(certificate: SecCertificate, pin: PairingCAPin) -> Bool {
        guard !pin.prefixBytes.isEmpty else {
            return false
        }

        let digest: [UInt8]
        switch pin.kind {
        case .certificateSHA256:
            let data = SecCertificateCopyData(certificate) as Data
            digest = Array(SHA256.hash(data: data))
        case .spkiSHA256:
            guard let spkiDER = try? canonicalP256SubjectPublicKeyInfoDER(certificate: certificate) else {
                return false
            }
            digest = Array(SHA256.hash(data: Data(spkiDER)))
        }
        guard pin.prefixBytes.count <= digest.count else {
            return false
        }
        return Array(digest.prefix(pin.prefixBytes.count)) == pin.prefixBytes
    }

    public static func canonicalP256SubjectPublicKeyInfoDER(certificate: SecCertificate) throws -> [UInt8] {
        guard let key = SecCertificateCopyKey(certificate) else {
            throw CertChainError.invalidPublicKey
        }
        var error: Unmanaged<CFError>?
        guard let keyData = SecKeyCopyExternalRepresentation(key, &error) as Data? else {
            throw CertChainError.invalidPublicKey
        }
        do {
            let publicKey = try P256.Signing.PublicKey(x963Representation: keyData)
            return Array(publicKey.derRepresentation)
        } catch {
            throw CertChainError.invalidPublicKey
        }
    }

    /// The journal ID of the CA heading a stored pairing's chain via `spl_extract_ca_jid`.
    public static func journalID(ofCAChainPEM caChainPEM: String) throws -> String {
        // Validate PEM structure up front to preserve exact CertChainError cases.
        _ = try certificates(fromPEM: caChainPEM)
        do {
            let resp = try SPLFFI.callSync(
                ExtractCaJidRequest(ca_pem: caChainPEM),
                as: ExtractCaJidResponse.self
            ) { ptr, len in
                spl_extract_ca_jid(ptr, len)
            }
            return resp.jid
        } catch {
            throw CertChainError.nonCanonicalP256SPKI
        }
    }

    /// Computes `sha256:<hex>` fingerprints for PEM certificate blocks via `spl_cert_chain_fingerprints`.
    public static func fingerprints(fromPEM pemChain: [String]) throws -> [String] {
        do {
            let resp = try SPLFFI.callSync(
                CertChainFingerprintsRequest(pem_chain: pemChain),
                as: CertChainFingerprintsResponse.self
            ) { ptr, len in
                spl_cert_chain_fingerprints(ptr, len)
            }
            return resp.fingerprints
        } catch {
            throw CertChainError.invalidCertificate
        }
    }

    /// Verifies that a client certificate PEM matches a private key PEM via `spl_verify_key_binding`.
    /// The request payload containing `keyPEM` is wiped immediately via `WipedBytes`.
    public static func verifyKeyBinding(certPEM: String, keyPEM: String) throws -> Bool {
        do {
            let resp = try SPLFFI.callSync(
                VerifyKeyBindingRequest(cert_pem: certPEM, key_pem: keyPEM),
                as: VerifyKeyBindingResponse.self
            ) { ptr, len in
                spl_verify_key_binding(ptr, len)
            }
            return resp.matches
        } catch {
            throw CertChainError.invalidPublicKey
        }
    }

    static func pemBlocks(from pem: String, label: String) throws -> [[UInt8]] {
        let begin = "-----BEGIN \(label)-----"
        let end = "-----END \(label)-----"
        var cursor = pem.startIndex
        var blocks: [[UInt8]] = []

        while let beginRange = pem.range(of: begin, range: cursor..<pem.endIndex) {
            guard let endRange = pem.range(of: end, range: beginRange.upperBound..<pem.endIndex) else {
                throw CertChainError.invalidPEM
            }

            let body = pem[beginRange.upperBound..<endRange.lowerBound]
                .filter { !$0.isWhitespace }
            guard let data = Data(base64Encoded: String(body)) else {
                throw CertChainError.invalidPEM
            }
            blocks.append(Array(data))
            cursor = endRange.upperBound
        }

        return blocks
    }

    static func splitPEMCertificates(_ pem: String) -> [String] {
        let begin = "-----BEGIN CERTIFICATE-----"
        let end = "-----END CERTIFICATE-----"
        var cursor = pem.startIndex
        var out: [String] = []
        while let beginRange = pem.range(of: begin, range: cursor..<pem.endIndex),
              let endRange = pem.range(of: end, range: beginRange.upperBound..<pem.endIndex) {
            out.append(String(pem[beginRange.lowerBound..<endRange.upperBound]) + "\n")
            cursor = endRange.upperBound
        }
        return out
    }

    static func hex<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func decodeHex(_ hex: String) -> [UInt8]? {
        let utf8 = Array(hex.utf8)
        guard utf8.count % 2 == 0 else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(utf8.count / 2)
        for idx in stride(from: 0, to: utf8.count, by: 2) {
            guard let hi = hexNibble(utf8[idx]), let lo = hexNibble(utf8[idx + 1]) else {
                return nil
            }
            out.append((hi << 4) | lo)
        }
        return out
    }

    private static func hexNibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): byte - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): byte - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): byte - UInt8(ascii: "A") + 10
        default: nil
        }
    }
}
