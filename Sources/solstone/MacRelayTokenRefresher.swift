// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import SolstoneSPL

enum TunnelTokenRefreshOutcome: Sendable, Equatable {
    case refreshed(StoredPairing)
    case notNeeded(StoredPairing)
    case transientFailure(StoredPairing)
    case renewFromHome(StoredPairing)
    case definitiveAuthFailure

    init(from result: DeviceTokenRefreshResult) {
        switch result {
        case .refreshed(let pairing):
            self = .refreshed(pairing)
        case .notNeeded(let pairing):
            self = .notNeeded(pairing)
        case .transientFailure(let pairing):
            self = .transientFailure(pairing)
        case .definitiveAuthFailure:
            self = .definitiveAuthFailure
        }
    }
}

struct MacRelayTokenRefresher: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Int, Data)

    private static let maxResponseBytes = 65_536
    private static let requestTimeout: TimeInterval = 15
    private static let userAgent = "spl"
    private static let maxSafeInteger: Int64 = 9_007_199_254_740_991

    private let send: Transport
    private let elapsedSeconds: @Sendable () -> TimeInterval

    init(
        send: @escaping Transport = MacRelayTokenRefresher.liveSend,
        elapsedSeconds: @escaping @Sendable () -> TimeInterval = { Date().timeIntervalSince1970 }
    ) {
        self.send = send
        self.elapsedSeconds = elapsedSeconds
    }

    func refreshIfNeeded(pairing: StoredPairing, now: Date) async -> TunnelTokenRefreshOutcome {
        guard case .enrolled(let deviceToken, _) = pairing.relayEnrollment else {
            return .notNeeded(pairing)
        }
        guard DeviceTokenClaims.needsRefresh(token: deviceToken, now: now) else {
            return .notNeeded(pairing)
        }
        return await refreshNow(pairing: pairing, now: now)
    }

    func refreshNow(pairing: StoredPairing, now: Date = Date()) async -> TunnelTokenRefreshOutcome {
        guard case .enrolled(let deviceToken, _) = pairing.relayEnrollment else {
            return .notNeeded(pairing)
        }
        guard let currentIsV2 = Self.classifyCurrentToken(
            deviceToken,
            expectedInstanceID: pairing.instanceID,
            now: now
        ) else {
            return .transientFailure(pairing)
        }
        guard let controlURL = Self.controlRefreshURL(from: pairing.relayEndpoint) else {
            return .transientFailure(pairing)
        }

        let request: URLRequest
        do {
            var req = URLRequest(url: controlURL)
            req.httpMethod = "POST"
            req.timeoutInterval = Self.requestTimeout
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
            req.httpBody = try JSONEncoder().encode(RefreshRequestPayload(
                deviceToken: deviceToken,
                protocolVersion: 2
            ))
            request = req
        } catch {
            return .transientFailure(pairing)
        }

        let started = elapsedSeconds()
        let status: Int
        let data: Data
        do {
            (status, data) = try await send(request)
        } catch {
            return .transientFailure(pairing)
        }
        guard data.count <= Self.maxResponseBytes else {
            return .transientFailure(pairing)
        }

        switch status {
        case 200:
            let validationNow = now.addingTimeInterval(max(0, elapsedSeconds() - started))
            return Self.validateSuccessResponse(
                data: data,
                pairing: pairing,
                currentIsV2: currentIsV2,
                now: validationNow
            )
        case 410:
            return .renewFromHome(pairing)
        case 401:
            if Self.errorReason(from: data) == "expired" {
                return .definitiveAuthFailure
            }
            return .transientFailure(pairing)
        case 403:
            if Self.errorField(from: data) == "instance revoked" {
                return .definitiveAuthFailure
            }
            return .transientFailure(pairing)
        default:
            return .transientFailure(pairing)
        }
    }

    static func controlRefreshURL(from rawEndpoint: String) -> URL? {
        guard !rawEndpoint.unicodeScalars.contains(where: { $0.value <= 32 || $0.value == 127 }),
              let url = URL(string: rawEndpoint),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let rawScheme = components.scheme?.lowercased(),
              rawScheme == "https" || rawScheme == "wss",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              !host.unicodeScalars.contains(where: {
                  $0.value <= 32 || $0.value == 127 || "/\\?#@%".unicodeScalars.contains($0)
              }),
              components.port.map({ (1...65535).contains($0) }) ?? true
        else {
            return nil
        }

        components.scheme = "https"
        components.host = host.lowercased()
        if components.port == 443 {
            components.port = nil
        }

        var path = components.percentEncodedPath
        while path.hasSuffix("/") {
            path.removeLast()
        }
        components.percentEncodedPath = path + "/token/refresh"
        return components.url
    }

    private static func classifyCurrentToken(
        _ token: String,
        expectedInstanceID: String,
        now: Date
    ) -> Bool? {
        guard let payloadData = decodeJWTPayload(token),
              let rawObject = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any]
        else {
            return nil
        }
        if rawObject.keys.contains("ver") {
            guard validateV2RenewalClaims(
                payloadData: payloadData,
                expectedInstanceID: expectedInstanceID,
                now: now
            ) else {
                return nil
            }
            return true
        }
        guard validateLegacyJWTClaims(
            payloadData: payloadData,
            expectedInstanceID: expectedInstanceID,
            expiresAt: nil,
            now: now,
            requireUsable: false
        ) else {
            return nil
        }
        return false
    }

    private static func validateSuccessResponse(
        data: Data,
        pairing: StoredPairing,
        currentIsV2: Bool,
        now: Date
    ) -> TunnelTokenRefreshOutcome {
        guard let envelope = try? JSONDecoder().decode(RefreshResponsePayload.self, from: data) else {
            return .transientFailure(pairing)
        }
        if let version = envelope.protocolVersion {
            guard version == 2, let expiresAt = envelope.expiresAt else {
                return .transientFailure(pairing)
            }
            do {
                try RelayAccessValidation.validateV2Token(
                    envelope.deviceToken,
                    expectedInstanceID: pairing.instanceID,
                    expiresAt: expiresAt,
                    now: now
                )
            } catch {
                return .transientFailure(pairing)
            }
            return .refreshed(Self.updatingEnrollment(
                pairing,
                .enrolled(deviceToken: envelope.deviceToken, expiresAt: expiresAt)
            ))
        }

        // Downgrade guard: never replace a v2 token with an unversioned legacy v1 token.
        if currentIsV2 {
            return .transientFailure(pairing)
        }
        guard let payloadData = decodeJWTPayload(envelope.deviceToken),
              validateLegacyJWTClaims(
                  payloadData: payloadData,
                  expectedInstanceID: pairing.instanceID,
                  expiresAt: envelope.expiresAt,
                  now: now,
                  requireUsable: true
              )
        else {
            return .transientFailure(pairing)
        }
        return .refreshed(Self.updatingEnrollment(
            pairing,
            .enrolled(deviceToken: envelope.deviceToken, expiresAt: envelope.expiresAt)
        ))
    }

    private static func updatingEnrollment(
        _ pairing: StoredPairing,
        _ enrollment: RelayEnrollment
    ) -> StoredPairing {
        StoredPairing(
            instanceID: pairing.instanceID,
            homeLabel: pairing.homeLabel,
            relayEndpoint: pairing.relayEndpoint,
            fingerprint: pairing.fingerprint,
            clientCertPEM: pairing.clientCertPEM,
            clientKeyPEM: pairing.clientKeyPEM,
            caChainPEM: pairing.caChainPEM,
            relayEnrollment: enrollment,
            localEndpoints: pairing.localEndpoints,
            pairedAt: pairing.pairedAt
        )
    }

    private static func decodeJWTPayload(_ token: String) -> Data? {
        let segments = token.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count == 3,
              segments.allSatisfy({
                  !$0.isEmpty && $0.utf8.allSatisfy {
                      (65...90).contains($0) || (97...122).contains($0) ||
                          (48...57).contains($0) || $0 == 45 || $0 == 95
                  }
              })
        else {
            return nil
        }
        var base64 = String(segments[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        guard remainder != 1 else { return nil }
        if remainder > 0 {
            base64.append(String(repeating: "=", count: 4 - remainder))
        }
        return Data(base64Encoded: base64)
    }

    private static func validateTimes(iat: Int64, exp: Int64, now: Date, requireUsable: Bool) -> Bool {
        guard iat >= 0, exp > iat, exp <= maxSafeInteger else { return false }
        let sampledNow = now.timeIntervalSince1970
        guard sampledNow.isFinite else { return false }
        guard Double(iat) <= floor(sampledNow) + 60 else { return false }
        if requireUsable && sampledNow >= Double(exp) { return false }
        return true
    }

    private static func validateV2RenewalClaims(
        payloadData: Data,
        expectedInstanceID: String,
        now: Date
    ) -> Bool {
        guard let claims = try? JSONDecoder().decode(StrictV2Claims.self, from: payloadData) else {
            return false
        }
        return claims.ver == 2 &&
            claims.aud == "spl-relay" &&
            claims.scope == "session.dial" &&
            claims.instanceID == expectedInstanceID &&
            claims.sub == "instance:\(expectedInstanceID)" &&
            !claims.iss.isEmpty &&
            !claims.jti.isEmpty &&
            validateTimes(iat: claims.iat, exp: claims.exp, now: now, requireUsable: false)
    }

    private static func validateLegacyJWTClaims(
        payloadData: Data,
        expectedInstanceID: String,
        expiresAt: String?,
        now: Date,
        requireUsable: Bool
    ) -> Bool {
        guard let claims = try? JSONDecoder().decode(LegacyClaims.self, from: payloadData) else {
            return false
        }
        guard claims.instanceID == expectedInstanceID,
              claims.aud == "spl-relay",
              claims.scope == "session.dial",
              claims.sub.hasPrefix("device:"), claims.sub.count > 7,
              !claims.iss.isEmpty, !claims.jti.isEmpty,
              claims.deviceFP.hasPrefix("sha256:"),
              claims.deviceFP.utf8.count == 71,
              claims.deviceFP.dropFirst(7).allSatisfy({ $0.isASCII && $0.isHexDigit }),
              validateTimes(iat: claims.iat, exp: claims.exp, now: now, requireUsable: requireUsable)
        else {
            return false
        }
        if let expiresAt {
            guard let parsed = parseExactRFC3339(expiresAt),
                  parsed.timeIntervalSince1970 == Double(claims.exp)
            else {
                return false
            }
        }
        return true
    }

    private static func parseExactRFC3339(_ value: String) -> Date? {
        let pattern = #"^[0-9]{4}-[0-9]{2}-[0-9]{2}[Tt][0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?([Zz]|[+-][0-9]{2}:[0-9]{2})$"#
        guard value.range(of: pattern, options: .regularExpression) == value.startIndex..<value.endIndex else {
            return nil
        }
        if let dot = value.firstIndex(of: ".") {
            let digits = value[value.index(after: dot)...].prefix(while: { $0.isASCII && $0.isNumber })
            guard !digits.isEmpty, digits.allSatisfy({ $0 == "0" }) else { return nil }
        }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value.uppercased()) {
            return date
        }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: value.uppercased())
    }

    private static func errorReason(from data: Data) -> String? {
        try? JSONDecoder().decode(RefreshErrorPayload.self, from: data).reason
    }

    private static func errorField(from data: Data) -> String? {
        try? JSONDecoder().decode(RefreshErrorPayload.self, from: data).error
    }

    private static let liveSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = requestTimeout
        config.timeoutIntervalForResource = requestTimeout
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        return URLSession(configuration: config, delegate: RedirectBlockingDelegate(), delegateQueue: nil)
    }()

    private static func liveSend(_ request: URLRequest) async throws -> (Int, Data) {
        let (data, response) = try await liveSession.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        if (300...399).contains(http.statusCode) {
            throw URLError(.httpTooManyRedirects)
        }
        guard data.count <= maxResponseBytes else {
            throw URLError(.dataLengthExceedsMaximum)
        }
        return (http.statusCode, data)
    }
}

private final class RedirectBlockingDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}

private struct RefreshRequestPayload: Encodable {
    let deviceToken: String
    let protocolVersion: Int

    enum CodingKeys: String, CodingKey {
        case deviceToken = "device_token"
        case protocolVersion = "protocol_version"
    }
}

private struct RefreshResponsePayload: Decodable {
    let protocolVersion: Int?
    let deviceToken: String
    let expiresAt: String?

    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol_version"
        case deviceToken = "device_token"
        case expiresAt = "expires_at"
    }
}

private struct RefreshErrorPayload: Decodable {
    let error: String?
    let reason: String?
}

private struct StrictV2Claims: Decodable {
    let iss: String
    let sub: String
    let aud: String
    let scope: String
    let ver: Int
    let instanceID: String
    let iat: Int64
    let exp: Int64
    let jti: String

    enum CodingKeys: String, CodingKey {
        case iss, sub, aud, scope, ver, iat, exp, jti
        case instanceID = "instance_id"
    }

    private struct AnyKey: CodingKey {
        let stringValue: String
        let intValue: Int? = nil
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    init(from decoder: Decoder) throws {
        let all = try decoder.container(keyedBy: AnyKey.self)
        let allowed: Set<String> = ["iss", "sub", "aud", "scope", "ver", "instance_id", "iat", "exp", "jti"]
        guard Set(all.allKeys.map(\.stringValue)) == allowed else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "unexpected v2 claim keys"))
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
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

private struct LegacyClaims: Decodable {
    let iss: String
    let sub: String
    let aud: String
    let scope: String
    let instanceID: String
    let deviceFP: String
    let iat: Int64
    let exp: Int64
    let jti: String

    enum CodingKeys: String, CodingKey {
        case iss, sub, aud, scope, iat, exp, jti
        case instanceID = "instance_id"
        case deviceFP = "device_fp"
    }
}
