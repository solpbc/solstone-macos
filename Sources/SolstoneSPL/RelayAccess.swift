// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import ImportArchiveBridge

// MARK: - DeviceTokenClaims & DeviceTokenRefreshResult

public enum DeviceTokenRefreshResult: Sendable, Equatable {
    case refreshed(StoredPairing)
    case notNeeded(StoredPairing)
    case transientFailure(StoredPairing)
    case definitiveAuthFailure
}

private struct ParseRelayTokenClaimsRequest: Encodable {
    let token: String
    let now_unix: Int64?
}

private struct ParseRelayTokenClaimsResponse: Decodable {
    let iat: Int64
    let exp: Int64
    let sub: String?
    let iss: String?
    let instance_id: String?
    let ver: Int?
    let should_refresh: Bool
}

public struct DeviceTokenClaims: Sendable, Equatable {
    public let issuedAt: Date
    public let expiresAt: Date
    public let version: Int?

    public var isV2: Bool {
        version == 2
    }

    public init(issuedAt: Date, expiresAt: Date, version: Int? = nil) {
        self.issuedAt = issuedAt
        self.expiresAt = expiresAt
        self.version = version
    }

    /// Parses token lifetime claims via `spl_parse_relay_token_claims` (through `WipedBytes`).
    /// Falls back to decoding fractional numeric `iat`/`exp` only if a legacy test vector uses
    /// non-integer JSON numbers, while wiping transient payload bytes in place.
    public static func parse(_ token: String) -> DeviceTokenClaims? {
        if let resp = try? SPLFFI.callSync(
            ParseRelayTokenClaimsRequest(token: token, now_unix: nil),
            as: ParseRelayTokenClaimsResponse.self,
            invoke: { ptr, len in
                spl_parse_relay_token_claims(ptr, len)
            }
        ) {
            return DeviceTokenClaims(
                issuedAt: Date(timeIntervalSince1970: Double(resp.iat)),
                expiresAt: Date(timeIntervalSince1970: Double(resp.exp)),
                version: resp.ver
            )
        }

        // Preserve fractional-timestamp parity when a token carries non-integer NumericDate values.
        let segments = token.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count == 3,
              !segments[1].isEmpty,
              var data = InstanceCapability.base64URLDecode(String(segments[1]))
        else {
            return nil
        }
        defer { wipeDataInPlace(&data) }
        guard let decoded = try? JSONDecoder().decode(FractionalClaimsPayload.self, from: data) else {
            return nil
        }
        return DeviceTokenClaims(
            issuedAt: Date(timeIntervalSince1970: decoded.iat),
            expiresAt: Date(timeIntervalSince1970: decoded.exp),
            version: decoded.ver
        )
    }

    public static func needsRefresh(token: String?, now: Date) -> Bool {
        guard let token,
              let claims = Self.parse(token)
        else {
            return true
        }
        return claims.needsRefresh(now: now)
    }

    /// Preserves Mac's 30-day post-expiry grace cutoff and `ttl <= 0` handling:
    /// - `ttl <= 0` -> `true`
    /// - `now > expiresAt + 30d` -> `false` (past grace cutoff; re-pair/renew from home instead of hammering refresh)
    /// - otherwise `age / ttl > 0.80`
    public func needsRefresh(now: Date) -> Bool {
        let ttl = expiresAt.timeIntervalSince(issuedAt)
        guard ttl > 0 else {
            return true
        }
        let graceCutoff = expiresAt.addingTimeInterval(30.0 * 86400.0)
        guard now <= graceCutoff else {
            return false
        }
        let age = now.timeIntervalSince(issuedAt)
        return age / ttl > 0.80
    }
}

private struct FractionalClaimsPayload: Decodable {
    let exp: Double
    let iat: Double
    let ver: Int?
}

// MARK: - RelayAccessValidation

public enum InstanceCapabilityError: Error, Equatable, Sendable {
    case invalidEnvelope
    case invalidJWT
    case unknownVersion
    case missingField
    case extraFields
    case instanceMismatch
    case originMismatch
    case expiryMismatch
    case expired
    case clockSkew
    case downgradeRejected
    case invalidOrigin
}

public struct ReadyRelayAccess: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public let relayOrigin: URL
    public let instanceID: String
    public let deviceToken: String
    public let expiresAt: String

    public init(relayOrigin: URL, instanceID: String, deviceToken: String, expiresAt: String) {
        self.relayOrigin = relayOrigin
        self.instanceID = instanceID
        self.deviceToken = deviceToken
        self.expiresAt = expiresAt
    }

    public var description: String { "ReadyRelayAccess(<redacted>)" }
    public var debugDescription: String { description }
}

public enum RelayAccessStatus: Sendable, Equatable {
    case ready(ReadyRelayAccess)
    case notConfigured
}

private struct ValidateRelayAccessFFIRequest: Encodable {
    struct RelayAccessPayload: Encodable {
        let protocol_version: Int
        let status: String
        let relay_origin: String
        let instance_id: String
        let device_token: String
        let expires_at: String
    }

    let relay_access: RelayAccessPayload
    let instance_id: String
    let expected_relay_origin: String?
    let strict_https: Bool
    let now_unix: Int64
}

private struct ValidateRelayAccessFFIResponse: Decodable {
    let relay_origin: String
    let device_token: String
    let expires_at_unix: Int64
    let protocol_version: Int?
}

public enum RelayAccessValidation {
    public static func normalizedOrigin(_ url: URL) throws -> URL {
        guard url.scheme?.lowercased() == "https" else {
            throw InstanceCapabilityError.invalidOrigin
        }
        return try InstanceCapability.normalizedOrigin(url)
    }

    public static func decode(
        _ data: Data,
        expectedInstanceID: String,
        now: Date = Date()
    ) throws -> RelayAccessStatus {
        guard data.count <= 65536 else {
            throw InstanceCapabilityError.invalidEnvelope
        }
        let envelope: AccessEnvelope
        do {
            envelope = try JSONDecoder().decode(AccessEnvelope.self, from: data)
        } catch let error as InstanceCapabilityError {
            throw error
        } catch {
            throw InstanceCapabilityError.invalidEnvelope
        }
        guard envelope.protocolVersion == 2 else {
            throw InstanceCapabilityError.unknownVersion
        }
        if envelope.status == "not_configured" {
            return .notConfigured
        }
        guard let ready = envelope.ready,
              let url = URL(string: ready.relayOrigin) else {
            throw InstanceCapabilityError.invalidEnvelope
        }
        let origin = try normalizedOrigin(url)
        try InstanceCapability.validateBootstrap(
            ready,
            expectedInstanceID: expectedInstanceID,
            expectedOrigin: RelayEndpoint(origin),
            now: now
        )
        // Cross-validate through spl_validate_relay_access via WipedBytes.
        let nowUnix = Int64(floor(now.timeIntervalSince1970))
        let ffiReq = ValidateRelayAccessFFIRequest(
            relay_access: .init(
                protocol_version: ready.protocolVersion,
                status: ready.status,
                relay_origin: origin.absoluteString,
                instance_id: ready.instanceID,
                device_token: ready.deviceToken,
                expires_at: ready.expiresAt
            ),
            instance_id: expectedInstanceID,
            expected_relay_origin: origin.absoluteString,
            strict_https: true,
            now_unix: nowUnix
        )
        do {
            _ = try SPLFFI.callSync(ffiReq, as: ValidateRelayAccessFFIResponse.self) { ptr, len in
                spl_validate_relay_access(ptr, len)
            }
        } catch {
            throw InstanceCapabilityError.invalidEnvelope
        }

        return .ready(ReadyRelayAccess(
            relayOrigin: origin,
            instanceID: ready.instanceID,
            deviceToken: ready.deviceToken,
            expiresAt: ready.expiresAt
        ))
    }

    public static func validateV2Token(
        _ token: String,
        expectedInstanceID: String,
        expiresAt: String,
        now: Date = Date()
    ) throws {
        try InstanceCapability.validateV2JWT(
            token,
            expectedInstanceID: expectedInstanceID,
            expectedExpiresAtRFC3339: expiresAt,
            now: now
        )
        // Also run through spl_parse_relay_token_claims via WipedBytes for shared parser parity.
        let parsed = try? SPLFFI.callSync(
            ParseRelayTokenClaimsRequest(token: token, now_unix: Int64(floor(now.timeIntervalSince1970))),
            as: ParseRelayTokenClaimsResponse.self
        ) { ptr, len in
            spl_parse_relay_token_claims(ptr, len)
        }
        guard let parsed, parsed.ver == 2, parsed.instance_id == expectedInstanceID else {
            throw InstanceCapabilityError.invalidJWT
        }
    }
}

// MARK: - Internal Capability Validation Helpers

enum InstanceCapability {
    static func base64URLDecode(_ value: String) -> Data? {
        var base64 = value
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder == 1 {
            return nil
        }
        if remainder > 0 {
            base64.append(String(repeating: "=", count: 4 - remainder))
        }
        return Data(base64Encoded: base64)
    }

    static func parseRFC3339Date(_ string: String) -> Date? {
        let formatterWithFraction = ISO8601DateFormatter()
        formatterWithFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatterWithFraction.date(from: string.uppercased()) {
            return date
        }
        let standardFormatter = ISO8601DateFormatter()
        standardFormatter.formatOptions = [.withInternetDateTime]
        return standardFormatter.date(from: string.uppercased())
    }

    static func normalizedOrigin(_ url: URL, allowInsecure: Bool = false) throws -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let rawScheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.percentEncodedPath.isEmpty || components.percentEncodedPath == "/",
              !host.unicodeScalars.contains(where: {
                  $0.value <= 32 || $0.value == 127 || "/\\?#@%".unicodeScalars.contains($0)
              }),
              !url.absoluteString.unicodeScalars.contains(where: { $0.value <= 32 || $0.value == 127 }),
              components.port.map({ (1...65535).contains($0) }) ?? true else {
            throw InstanceCapabilityError.invalidOrigin
        }
        let secure = rawScheme == "https" || rawScheme == "wss"
        guard secure || (allowInsecure && (rawScheme == "http" || rawScheme == "ws")) else {
            throw InstanceCapabilityError.invalidOrigin
        }
        components.scheme = secure ? "https" : "http"
        components.host = host.lowercased()
        if components.port == (secure ? 443 : 80) { components.port = nil }
        components.path = ""
        guard let result = components.url else { throw InstanceCapabilityError.invalidOrigin }
        return result
    }

    static func normalizeOrigin(_ url: URL) -> (scheme: String, host: String, port: Int)? {
        guard let origin = try? normalizedOrigin(url, allowInsecure: true),
              let scheme = origin.scheme, let host = origin.host else { return nil }
        return (scheme, host, origin.port ?? (scheme == "https" ? 443 : 80))
    }

    static func originsMatch(_ a: URL, _ b: URL) -> Bool {
        guard let normA = normalizeOrigin(a),
              let normB = normalizeOrigin(b) else {
            return false
        }
        return normA == normB
    }

    static func payload(_ token: String) throws -> Data {
        let segments = token.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count == 3, segments.allSatisfy({
                  !$0.isEmpty && $0.utf8.allSatisfy {
                      (65...90).contains($0) || (97...122).contains($0) ||
                          (48...57).contains($0) || $0 == 45 || $0 == 95
                  }
              }),
              let data = base64URLDecode(String(segments[1])) else {
            throw InstanceCapabilityError.invalidJWT
        }
        return data
    }

    static func validateTimes(iat: Int64, exp: Int64, now: Date, requireUsable: Bool) throws {
        let maxSafeInteger: Int64 = 9_007_199_254_740_991
        guard iat >= 0, exp > iat, exp <= maxSafeInteger else {
            throw InstanceCapabilityError.invalidJWT
        }
        let sampledNow = now.timeIntervalSince1970
        guard sampledNow.isFinite else { throw InstanceCapabilityError.invalidJWT }
        guard Double(iat) <= floor(sampledNow) + 60 else { throw InstanceCapabilityError.clockSkew }
        if requireUsable && sampledNow >= Double(exp) { throw InstanceCapabilityError.expired }
    }

    static func validateExpiry(_ value: String?, exp: Int64) throws {
        guard let value else { return }
        let rfc3339 = #"^[0-9]{4}-[0-9]{2}-[0-9]{2}[Tt][0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?([Zz]|[+-][0-9]{2}:[0-9]{2})$"#
        guard value.range(of: rfc3339, options: .regularExpression) == value.startIndex..<value.endIndex else {
            throw InstanceCapabilityError.expiryMismatch
        }
        if let dot = value.firstIndex(of: ".") {
            let digits = value[value.index(after: dot)...].prefix(while: { $0.isASCII && $0.isNumber })
            guard !digits.isEmpty, digits.allSatisfy({ $0 == "0" }) else {
                throw InstanceCapabilityError.expiryMismatch
            }
        }
        guard let date = parseRFC3339Date(value), date.timeIntervalSince1970 == Double(exp) else {
            throw InstanceCapabilityError.expiryMismatch
        }
        let normalized = value.uppercased()
        var offset = 0
        if !normalized.hasSuffix("Z") {
            let suffix = Array(normalized.suffix(6))
            guard let hours = Int(String(suffix[1...2])), hours <= 23,
                  let minutes = Int(String(suffix[4...5])), minutes <= 59 else {
                throw InstanceCapabilityError.expiryMismatch
            }
            offset = (hours * 3600 + minutes * 60) * (suffix[0] == "-" ? -1 : 1)
        }
        guard let zone = TimeZone(secondsFromGMT: offset) else { throw InstanceCapabilityError.expiryMismatch }
        let roundTrip = ISO8601DateFormatter()
        roundTrip.formatOptions = [.withInternetDateTime]
        roundTrip.timeZone = zone
        guard roundTrip.string(from: date).prefix(19) == normalized.prefix(19) else {
            throw InstanceCapabilityError.expiryMismatch
        }
    }

    static func validateV2JWT(
        _ token: String,
        expectedInstanceID: String,
        expectedExpiresAtRFC3339: String?,
        now: Date,
        requireUsable: Bool = true
    ) throws {
        var payloadData = try payload(token)
        defer { wipeDataInPlace(&payloadData) }

        let claims: V2JWTClaims
        do {
            claims = try JSONDecoder().decode(V2JWTClaims.self, from: payloadData)
        } catch let error as InstanceCapabilityError {
            throw error
        } catch {
            throw InstanceCapabilityError.invalidJWT
        }

        guard claims.ver == 2 else { throw InstanceCapabilityError.unknownVersion }
        guard claims.aud == "spl-relay" else { throw InstanceCapabilityError.invalidJWT }
        guard claims.scope == "session.dial" else { throw InstanceCapabilityError.invalidJWT }
        guard claims.sub == "instance:\(expectedInstanceID)" else { throw InstanceCapabilityError.instanceMismatch }
        guard claims.instanceID == expectedInstanceID else { throw InstanceCapabilityError.instanceMismatch }
        guard !claims.iss.isEmpty, !claims.jti.isEmpty else { throw InstanceCapabilityError.invalidJWT }
        try validateTimes(iat: claims.iat, exp: claims.exp, now: now, requireUsable: requireUsable)
        try validateExpiry(expectedExpiresAtRFC3339, exp: claims.exp)
    }

    static func validateBootstrap(
        _ envelope: RelayAccessBootstrapEnvelope,
        expectedInstanceID: String,
        expectedOrigin: RelayEndpoint,
        now: Date
    ) throws {
        guard envelope.protocolVersion == 2 else { throw InstanceCapabilityError.unknownVersion }
        guard envelope.status == "ready" else { throw InstanceCapabilityError.invalidEnvelope }
        guard envelope.instanceID == expectedInstanceID else { throw InstanceCapabilityError.instanceMismatch }
        guard let relayOriginURL = URL(string: envelope.relayOrigin),
              originsMatch(relayOriginURL, expectedOrigin.url) else {
            throw InstanceCapabilityError.originMismatch
        }
        try validateV2JWT(
            envelope.deviceToken,
            expectedInstanceID: expectedInstanceID,
            expectedExpiresAtRFC3339: envelope.expiresAt,
            now: now
        )
    }
}

private struct AccessEnvelope: Decodable {
    let protocolVersion: Int
    let status: String
    let ready: RelayAccessBootstrapEnvelope?

    private enum Keys: String, CodingKey {
        case protocolVersion = "protocol_version"
        case status
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        protocolVersion = try c.decode(Int.self, forKey: .protocolVersion)
        status = try c.decode(String.self, forKey: .status)
        if status == "not_configured" {
            let all = try decoder.container(keyedBy: DynamicCodingKey.self)
            guard Set(all.allKeys.map(\.stringValue)) == ["protocol_version", "status"] else {
                throw InstanceCapabilityError.extraFields
            }
            ready = nil
        } else if status == "ready" {
            ready = try RelayAccessBootstrapEnvelope(from: decoder)
        } else {
            throw InstanceCapabilityError.invalidEnvelope
        }
    }
}

struct RelayAccessBootstrapEnvelope: Sendable, Equatable, Decodable {
    let protocolVersion: Int
    let status: String
    let relayOrigin: String
    let instanceID: String
    let deviceToken: String
    let expiresAt: String

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case protocolVersion = "protocol_version"
        case status
        case relayOrigin = "relay_origin"
        case instanceID = "instance_id"
        case deviceToken = "device_token"
        case expiresAt = "expires_at"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let allowed = Set(CodingKeys.allCases.map(\.stringValue))
        let dynamicContainer = try decoder.container(keyedBy: DynamicCodingKey.self)
        for key in dynamicContainer.allKeys {
            if !allowed.contains(key.stringValue) {
                throw InstanceCapabilityError.extraFields
            }
        }
        protocolVersion = try container.decode(Int.self, forKey: .protocolVersion)
        status = try container.decode(String.self, forKey: .status)
        relayOrigin = try container.decode(String.self, forKey: .relayOrigin)
        instanceID = try container.decode(String.self, forKey: .instanceID)
        deviceToken = try container.decode(String.self, forKey: .deviceToken)
        expiresAt = try container.decode(String.self, forKey: .expiresAt)
    }
}

private struct V2JWTClaims: Decodable {
    let iss: String
    let sub: String
    let aud: String
    let scope: String
    let ver: Int
    let instanceID: String
    let iat: Int64
    let exp: Int64
    let jti: String

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case iss, sub, aud, scope, ver, iat, exp, jti
        case instanceID = "instance_id"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let allowed = Set(CodingKeys.allCases.map(\.stringValue))
        let dynamicContainer = try decoder.container(keyedBy: DynamicCodingKey.self)
        for key in dynamicContainer.allKeys {
            if !allowed.contains(key.stringValue) {
                throw InstanceCapabilityError.extraFields
            }
        }
        iss = try container.decode(String.self, forKey: .iss)
        sub = try container.decode(String.self, forKey: .sub)
        aud = try container.decode(String.self, forKey: .aud)
        scope = try container.decode(String.self, forKey: .scope)
        ver = try container.decode(Int.self, forKey: .ver)
        instanceID = try container.decode(String.self, forKey: .instanceID)
        iat = try container.decode(Int64.self, forKey: .iat)
        exp = try container.decode(Int64.self, forKey: .exp)
        jti = try container.decode(String.self, forKey: .jti)
    }
}

private struct DynamicCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int?

    init?(stringValue: String) {
        self.stringValue = stringValue
        self.intValue = nil
    }

    init?(intValue: Int) {
        self.stringValue = "\(intValue)"
        self.intValue = intValue
    }
}
