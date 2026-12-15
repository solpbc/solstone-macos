// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import ImportArchiveBridge
import Network
import os

// MARK: - Client Info & Logging

/// Supplies the client app identifier used for direct encrypted communication with the journal home server.
public struct SPLClientInfo: Sendable {
    public let userAgent: String
    /// Fixed platform hint sent at pairing (`macos` or `ios`).
    public let platform: SPLPlatform?

    public init(userAgent: String, platform: SPLPlatform? = nil) {
        self.userAgent = userAgent
        self.platform = platform
    }
}

/// The `platform` pairing hint values the two consuming apps send.
public enum SPLPlatform: String, Sendable, Equatable {
    case macos
    case ios
}

enum SPLLogCategory: String, Sendable, CaseIterable {
    case dial
    case mux
    case tls
    case session
    case race
    case loopback
    case pair
    case deviceToken = "device-token"
    case transport
}

public enum SPLLogging {
    private static let defaultSubsystem = "app.solstone.observer.spl"
    private static let stateLock = OSAllocatedUnfairLock(
        initialState: State(subsystem: defaultSubsystem, frozen: false)
    )

    /// Configures the process-wide SPL logging subsystem. First write wins.
    public static func configure(subsystem: String) {
        stateLock.withLock { state in
            guard !state.frozen else {
                return
            }
            state.subsystem = subsystem
            state.frozen = true
        }
    }

    static func logger(for category: SPLLogCategory) -> Logger {
        let configured = stateLock.withLock { state in
            if !state.frozen {
                state.frozen = true
            }
            return state.subsystem
        }
        switch configured {
        case "app.solstone.observer":
            return Logger(subsystem: "app.solstone.observer", category: category.rawValue)
        case "app.solstone.journal":
            return Logger(subsystem: "app.solstone.journal", category: category.rawValue)
        default:
            return Logger(subsystem: "app.solstone.observer.spl", category: category.rawValue)
        }
    }

    private struct State {
        var subsystem: String
        var frozen: Bool
    }
}

// MARK: - Mark Derivation (backed by spl_derive_mark)

/// One chip's tint: a locked palette name and its hex value.
public struct MarkColor: Codable, Equatable, Sendable {
    public let name: String
    public let hex: String

    public init(name: String, hex: String) {
        self.name = name
        self.hex = hex
    }
}

/// One chip: a glyph, its tint and its rotation in degrees, `0` or `45`.
public struct MarkIconSpec: Codable, Equatable, Sendable {
    public let name: String
    public let svg: String
    public let color: MarkColor
    public let rot: Int

    public init(name: String, svg: String, color: MarkColor, rot: Int) {
        self.name = name
        self.svg = svg
        self.color = color
        self.rot = rot
    }
}

/// What a client draws: two chips and two words, the shape a journal serves for its own screens.
public struct MarkRenderSpec: Codable, Equatable, Sendable {
    public let icon1: MarkIconSpec
    public let icon2: MarkIconSpec
    public let words: [String]

    public init(icon1: MarkIconSpec, icon2: MarkIconSpec, words: [String]) {
        self.icon1 = icon1
        self.icon2 = icon2
        self.words = words
    }
}

public enum MarkError: Error, Equatable, Sendable {
    /// The journal ID isn't a hyphenated 36-character UUID.
    case invalidJournalID
    /// Argon2id failed, which on these fixed parameters means it couldn't get its memory.
    case hashFailed(code: Int32)
    /// A locked table doesn't have its fixed size.
    case invalidTables
}

private struct DeriveMarkRequest: Encodable, Sendable {
    let jid: String
}

private struct DeriveMarkResponse: Decodable, Sendable {
    let jid: String
    let icon1: MarkIconSpec
    let icon2: MarkIconSpec
    let words: [String]
}

/// Derives a journal's mark from its journal ID via `spl_derive_mark`.
public func markFromJournalID(_ journalID: String) throws -> MarkRenderSpec {
    do {
        let resp = try SPLFFI.callSync(
            DeriveMarkRequest(jid: journalID),
            as: DeriveMarkResponse.self
        ) { ptr, len in
            spl_derive_mark(ptr, len)
        }
        return MarkRenderSpec(icon1: resp.icon1, icon2: resp.icon2, words: resp.words)
    } catch let error as FFIAbiError {
        let lowered = error.message.lowercased()
        if lowered.contains("invalid journal id") || lowered.contains("invalid_jid") {
            throw MarkError.invalidJournalID
        }
        if lowered.contains("asset") || lowered.contains("table") {
            throw MarkError.invalidTables
        }
        throw MarkError.hashFailed(code: -1)
    }
}

/// ``markFromJournalID(_:)`` off the caller's actor on the dedicated FFI queue.
public func deriveMark(fromJournalID journalID: String) async throws -> MarkRenderSpec {
    do {
        let resp = try await SPLFFI.callAsync(
            DeriveMarkRequest(jid: journalID),
            as: DeriveMarkResponse.self
        ) { ptr, len in
            spl_derive_mark(ptr, len)
        }
        return MarkRenderSpec(icon1: resp.icon1, icon2: resp.icon2, words: resp.words)
    } catch let error as FFIAbiError {
        let lowered = error.message.lowercased()
        if lowered.contains("invalid journal id") || lowered.contains("invalid_jid") {
            throw MarkError.invalidJournalID
        }
        if lowered.contains("asset") || lowered.contains("table") {
            throw MarkError.invalidTables
        }
        throw MarkError.hashFailed(code: -1)
    }
}

// MARK: - Loopback Capability, Binding, Stats & Reset Reasons

/// Proof that a loopback client is this app rather than another process on
/// the same machine. Held in memory for the life of the process and never
/// persisted or logged.
public struct LoopbackCapability: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    /// The cookie name the loopback bridge looks for.
    public static let cookieName = "spl_loopback"

    /// This process's capability, generated on first use.
    public static let process = LoopbackCapability(token: randomToken())

    let token: String

    init(token: String) {
        self.token = token
    }

    /// The `Cookie` header value a URLSession request to the bridge carries.
    public var cookieHeaderValue: String {
        "\(Self.cookieName)=\(token)"
    }

    /// The cookie a web view's cookie store holds so its pages carry the
    /// capability on every request to `host`.
    public func httpCookie(host: String = "127.0.0.1") -> HTTPCookie? {
        HTTPCookie(properties: [
            .name: Self.cookieName,
            .value: token,
            .domain: host,
            .path: "/",
            .sameSitePolicy: HTTPCookieStringPolicy.sameSiteStrict.rawValue,
            HTTPCookiePropertyKey("HttpOnly"): "TRUE",
        ])
    }

    public var description: String {
        "LoopbackCapability(redacted)"
    }

    public var debugDescription: String {
        description
    }

    private static func randomToken() -> String {
        let hex: [UInt8] = Array("0123456789abcdef".utf8)
        var generator = SystemRandomNumberGenerator()
        var output: [UInt8] = []
        output.reserveCapacity(64)
        for _ in 0..<32 {
            let byte = UInt8.random(in: .min ... .max, using: &generator)
            output.append(hex[Int(byte >> 4)])
            output.append(hex[Int(byte & 0x0f)])
        }
        return String(decoding: output, as: UTF8.self)
    }
}

public enum LoopbackProxyError: Error, Sendable, Equatable {
    case listenerMissingPort
    case listenerFailed(String)
    case listenerCancelled
}

/// The port a started bridge listens on, and why it is not the port the
/// caller preferred when it is not.
public struct LoopbackBinding: Sendable, Equatable {
    public enum Fallback: Sendable, Equatable {
        /// The preferred port stayed in use for the whole preferred attempt.
        case preferredPortInUse
        /// Binding the preferred port failed for another reason.
        case preferredPortFailed(String)
    }

    public let port: UInt16
    /// `nil` when the bridge listens on the preferred port, or none was asked for.
    public let fallback: Fallback?

    public init(port: UInt16, fallback: Fallback?) {
        self.port = port
        self.fallback = fallback
    }
}

public struct LoopbackProxyStats: Sendable, Equatable {
    public var streamOpenFailures: Int
    public var idleReclaims: Int
    public var streamResets: Int
    public var streamLimitRefusals: Int
    public var capabilityRefusals: Int

    public init(
        streamOpenFailures: Int = 0,
        idleReclaims: Int = 0,
        streamResets: Int = 0,
        streamLimitRefusals: Int = 0,
        capabilityRefusals: Int = 0
    ) {
        self.streamOpenFailures = streamOpenFailures
        self.idleReclaims = idleReclaims
        self.streamResets = streamResets
        self.streamLimitRefusals = streamLimitRefusals
        self.capabilityRefusals = capabilityRefusals
    }
}

public enum ResetReason: UInt8, Sendable, Equatable {
    case protocolError = 0x01
    case flowControlError = 0x02
    case streamLimitExceeded = 0x03
    case internalError = 0x04
    case cancel = 0x05
    case unspecified = 0xff

    static func normalized(fromRawByte rawByte: UInt8) -> ResetReason {
        ResetReason(rawValue: rawByte) ?? .unspecified
    }

    static func from(abiReason: String?, code: UInt8?) -> ResetReason {
        if let code, let exact = ResetReason(rawValue: code) {
            return exact
        }
        switch abiReason {
        case "protocol_error":
            return .protocolError
        case "flow_control_error":
            return .flowControlError
        case "stream_limit_exceeded":
            return .streamLimitExceeded
        case "internal_error":
            return .internalError
        case "cancel":
            return .cancel
        default:
            return .unspecified
        }
    }
}

/// Notified when the peer resets one of this bridge's streams, with the wire reason it gave.
public typealias PeerStreamResetObserver = @Sendable (ResetReason) -> Void

// MARK: - Crockford, Relay Origin & Address Helpers

public enum Crockford32Error: Error, Equatable, Sendable {
    case outOfAlphabet(Character)
    case nonCanonicalPadBits
}

public enum RelayOrigin: Sendable, Equatable, Hashable {
    case wellKnown
    case custom(URL)

    public static let wellKnownDefault = URL(string: "https://link.solstone.app")!

    public func resolved(default origin: URL = RelayOrigin.wellKnownDefault) -> URL {
        switch self {
        case .wellKnown:
            origin
        case .custom(let url):
            url
        }
    }
}

struct RelayEndpoint: Sendable, Equatable {
    let url: URL

    init(_ url: URL) throws {
        guard let scheme = url.scheme?.lowercased(),
              Self.secureSchemes.contains(scheme),
              url.host != nil else {
            throw RelayEndpointError.invalid
        }
        self.url = url
    }

    /// Canonicalizes a secure bare relay origin (`https://` or legacy `wss://`, with optional
    /// trailing `/`, uppercase host, or default `:443`) into the exact bare HTTPS origin accepted
    /// by `spl-core::pairlink::canonicalize_strict_https_origin`. Rejects `http://`, `ws://`,
    /// userinfo, non-root paths, queries, fragments, and invalid ports.
    var canonicalHTTPSOrigin: String {
        get throws {
            try Self.canonicalHTTPSOriginString(from: url)
        }
    }

    static func canonicalHTTPSOriginString(from url: URL) throws -> String {
        let raw = url.absoluteString
        guard !raw.contains("?"), !raw.contains("#") else {
            throw RelayEndpointError.invalid
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              Self.secureSchemes.contains(scheme),
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil,
              components.path.isEmpty || components.path == "/",
              let rawHost = components.host,
              !rawHost.isEmpty else {
            throw RelayEndpointError.invalid
        }
        let loweredHost = rawHost.lowercased()
        let formattedHost: String
        if loweredHost.contains(":"), !(loweredHost.hasPrefix("[") && loweredHost.hasSuffix("]")) {
            formattedHost = "[\(loweredHost)]"
        } else {
            formattedHost = loweredHost
        }
        if let port = components.port {
            guard (1...65535).contains(port) else {
                throw RelayEndpointError.invalid
            }
            if port != 443 {
                return "https://\(formattedHost):\(port)"
            }
        }
        return "https://\(formattedHost)"
    }

    private static let secureSchemes: Set<String> = ["https", "wss"]
}

enum RelayEndpointError: Error, Equatable, Sendable {
    case invalid
}

enum TunnelAddressClassifier {
    static func isIPv6ULA(_ host: String) -> Bool {
        var normalized = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.hasPrefix("["), normalized.hasSuffix("]") {
            normalized.removeFirst()
            normalized.removeLast()
        }
        if let zoneIndex = normalized.firstIndex(of: "%") {
            normalized = String(normalized[..<zoneIndex])
        }
        guard let address = IPv6Address(normalized), let firstByte = address.rawValue.first else {
            return false
        }
        return firstByte & 0xfe == 0xfc
    }

    static func isRFC1918IPv4Literal(_ host: String) -> Bool {
        guard let octets = ipv4Octets(host) else {
            return false
        }
        switch (octets[0], octets[1]) {
        case (10, _), (172, 16...31), (192, 168):
            return true
        default:
            return false
        }
    }

    static func isLoopbackLiteral(_ host: String) -> Bool {
        var normalized = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.hasPrefix("["), normalized.hasSuffix("]") {
            normalized.removeFirst()
            normalized.removeLast()
        }
        if normalized.lowercased() == "localhost" {
            return true
        }
        if let octets = ipv4Octets(normalized) {
            return octets[0] == 127
        }
        if let v6 = IPv6Address(normalized) {
            return v6.isLoopback
        }
        return false
    }

    static func isValidDirectDialAddressLiteral(_ host: String) -> Bool {
        guard let octets = ipv4Octets(host) else {
            return false
        }
        return octets[0] != 0 && octets[0] < 224
    }

    private static func ipv4Octets(_ host: String) -> [Int]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        let octets = parts.map { Int($0) }
        guard octets.allSatisfy({ $0 != nil }) else {
            return nil
        }
        let values = octets.compactMap(\.self)
        guard values.count == 4, values.allSatisfy({ 0...255 ~= $0 }) else {
            return nil
        }
        return values
    }
}
