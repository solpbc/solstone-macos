// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import Security

public struct LocalEndpoint: Codable, Sendable, Equatable {
    public let host: String
    public let port: Int
    public let scope: String

    public init(host: String, port: Int, scope: String) {
        self.host = host
        self.port = port
        self.scope = scope
    }

    // Encode/decode the canonical "ip" key while tolerating the legacy "host" key
    // so an in-place upgrade from older builds never drops a stored pairing.
    private enum CodingKeys: String, CodingKey {
        case ip
        case host
        case port
        case scope
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let ip = try container.decodeIfPresent(String.self, forKey: .ip) {
            host = ip
        } else {
            host = try container.decode(String.self, forKey: .host)
        }
        port = try container.decode(Int.self, forKey: .port)
        scope = try container.decode(String.self, forKey: .scope)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(host, forKey: .ip)
        try container.encode(port, forKey: .port)
        try container.encode(scope, forKey: .scope)
    }
}

public enum RelayEnrollment: Codable, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    case enrolled(deviceToken: String, expiresAt: String?)
    case unavailable

    public var description: String {
        switch self {
        case .enrolled(_, let expiresAt):
            "RelayEnrollment.enrolled(<redacted>, expiresAt: \(expiresAt ?? "nil"))"
        case .unavailable:
            "RelayEnrollment.unavailable"
        }
    }

    public var debugDescription: String { description }

    private enum CodingKeys: String, CodingKey {
        case enrolled
        case unavailable
    }

    private enum EnrolledCodingKeys: String, CodingKey {
        case deviceToken
        case expiresAt
    }

    private struct EmptyPayload: Codable {}

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if container.contains(.enrolled) {
            let nested = try container.nestedContainer(keyedBy: EnrolledCodingKeys.self, forKey: .enrolled)
            let deviceToken = try nested.decode(String.self, forKey: .deviceToken)
            let expiresAt = try nested.decodeIfPresent(String.self, forKey: .expiresAt)
            self = .enrolled(deviceToken: deviceToken, expiresAt: expiresAt)
            return
        }
        if container.contains(.unavailable) {
            self = .unavailable
            return
        }
        throw DecodingError.dataCorrupted(
            DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "invalid relay enrollment")
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .enrolled(let deviceToken, let expiresAt):
            var nested = container.nestedContainer(keyedBy: EnrolledCodingKeys.self, forKey: .enrolled)
            try nested.encode(deviceToken, forKey: .deviceToken)
            try nested.encodeIfPresent(expiresAt, forKey: .expiresAt)
        case .unavailable:
            try container.encode(EmptyPayload(), forKey: .unavailable)
        }
    }
}

#if SOLSTONE_SPL2
public enum KeyedPairingPhase: String, Sendable, Equatable, Hashable, Codable {
    case unconfirmed
    case approved
    case confirmed
}

public struct KeyedPairingInfo: Sendable, Equatable, Hashable {
    public let handle: Data
    public let revision: UUID
    public let phase: KeyedPairingPhase
    public let isRelay: Bool

    public init(handle: Data, revision: UUID, phase: KeyedPairingPhase, isRelay: Bool) {
        self.handle = handle
        self.revision = revision
        self.phase = phase
        self.isRelay = isRelay
    }

    public var handleHex: String {
        handle.map { String(format: "%02x", $0) }.joined()
    }
}
#endif

public struct StoredPairing: Codable, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public let instanceID: String
    public let homeLabel: String
    public let relayEndpoint: String
    public let fingerprint: String
    public let clientCertPEM: String
    public let clientKeyPEM: String
    public let caChainPEM: String
    public let relayEnrollment: RelayEnrollment
    public let localEndpoints: [LocalEndpoint]
    public let pairedAt: Date
    #if SOLSTONE_SPL2
    public let keyed: KeyedPairingInfo?

    public var isKeyed: Bool { keyed != nil }
    #endif

    public var description: String {
        "StoredPairing(instanceID: \(instanceID), <redacted>)"
    }

    public var debugDescription: String { description }

    enum CodingKeys: String, CodingKey {
        case instanceID
        case homeLabel
        case relayEndpoint
        case fingerprint
        case clientCertPEM
        case clientKeyPEM
        case caChainPEM
        case relayEnrollment
        case deviceToken
        case localEndpoints
        case pairedAt
    }

    #if SOLSTONE_SPL2
    public init(
        instanceID: String,
        homeLabel: String,
        relayEndpoint: String,
        fingerprint: String,
        clientCertPEM: String,
        clientKeyPEM: String,
        caChainPEM: String,
        relayEnrollment: RelayEnrollment,
        localEndpoints: [LocalEndpoint] = [],
        pairedAt: Date,
        keyed: KeyedPairingInfo? = nil
    ) {
        self.instanceID = instanceID
        self.homeLabel = homeLabel
        self.relayEndpoint = relayEndpoint
        self.fingerprint = fingerprint
        self.clientCertPEM = clientCertPEM
        self.clientKeyPEM = clientKeyPEM
        self.caChainPEM = caChainPEM
        self.relayEnrollment = relayEnrollment
        self.localEndpoints = localEndpoints
        self.pairedAt = pairedAt
        self.keyed = keyed
    }
    #else
    public init(
        instanceID: String,
        homeLabel: String,
        relayEndpoint: String,
        fingerprint: String,
        clientCertPEM: String,
        clientKeyPEM: String,
        caChainPEM: String,
        relayEnrollment: RelayEnrollment,
        localEndpoints: [LocalEndpoint] = [],
        pairedAt: Date
    ) {
        self.instanceID = instanceID
        self.homeLabel = homeLabel
        self.relayEndpoint = relayEndpoint
        self.fingerprint = fingerprint
        self.clientCertPEM = clientCertPEM
        self.clientKeyPEM = clientKeyPEM
        self.caChainPEM = caChainPEM
        self.relayEnrollment = relayEnrollment
        self.localEndpoints = localEndpoints
        self.pairedAt = pairedAt
    }
    #endif

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        instanceID = try container.decode(String.self, forKey: .instanceID)
        homeLabel = try container.decode(String.self, forKey: .homeLabel)
        relayEndpoint = try container.decode(String.self, forKey: .relayEndpoint)
        fingerprint = try container.decode(String.self, forKey: .fingerprint)
        clientCertPEM = try container.decode(String.self, forKey: .clientCertPEM)
        clientKeyPEM = try container.decode(String.self, forKey: .clientKeyPEM)
        caChainPEM = try container.decode(String.self, forKey: .caChainPEM)
        if let enrollment = try container.decodeIfPresent(RelayEnrollment.self, forKey: .relayEnrollment) {
            relayEnrollment = enrollment
        } else if let legacyDeviceToken = try container.decodeIfPresent(String.self, forKey: .deviceToken) {
            relayEnrollment = .enrolled(deviceToken: legacyDeviceToken, expiresAt: nil)
        } else {
            relayEnrollment = .unavailable
        }
        localEndpoints = try container.decodeIfPresent([LocalEndpoint].self, forKey: .localEndpoints) ?? []
        pairedAt = try container.decode(Date.self, forKey: .pairedAt)
        #if SOLSTONE_SPL2
        keyed = nil
        #endif
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(instanceID, forKey: .instanceID)
        try container.encode(homeLabel, forKey: .homeLabel)
        try container.encode(relayEndpoint, forKey: .relayEndpoint)
        try container.encode(fingerprint, forKey: .fingerprint)
        try container.encode(clientCertPEM, forKey: .clientCertPEM)
        try container.encode(clientKeyPEM, forKey: .clientKeyPEM)
        try container.encode(caChainPEM, forKey: .caChainPEM)
        try container.encode(relayEnrollment, forKey: .relayEnrollment)
        try container.encode(localEndpoints, forKey: .localEndpoints)
        try container.encode(pairedAt, forKey: .pairedAt)
    }
}

public struct KeychainPolicy: Sendable, Equatable, Hashable {
    public let service: String
    public let account: String
    public let accessGroup: String?
    public let useDataProtectionKeychain: Bool
    public let accessibility: Accessibility

    public init(
        service: String,
        account: String = "spl-pairing-bundle",
        accessGroup: String?,
        useDataProtectionKeychain: Bool,
        accessibility: Accessibility
    ) {
        self.service = service
        self.account = account
        self.accessGroup = accessGroup
        self.useDataProtectionKeychain = useDataProtectionKeychain
        self.accessibility = accessibility
    }

    public enum Accessibility: Sendable, Equatable, Hashable {
        case afterFirstUnlock
        case afterFirstUnlockThisDeviceOnly
        case whenUnlockedThisDeviceOnly

        var secAttrValue: CFString {
            switch self {
            case .afterFirstUnlock:
                kSecAttrAccessibleAfterFirstUnlock
            case .afterFirstUnlockThisDeviceOnly:
                kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            case .whenUnlockedThisDeviceOnly:
                kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            }
        }
    }
}

public enum SPLKeychainError: Error, Equatable, Sendable {
    case encodingFailed
    case decodingFailed
    case saveFailed(status: OSStatus)
    case loadFailed(status: OSStatus)
    case deleteFailed(status: OSStatus)
}

public struct SPLKeychainStore: Sendable {
    public let policy: KeychainPolicy

    public init(policy: KeychainPolicy) {
        self.policy = policy
    }

    public func save(_ pairing: StoredPairing) throws {
        #if SOLSTONE_SPL2
        guard !pairing.isKeyed else {
            throw SPLKeychainError.encodingFailed
        }
        #endif
        var data = try Self.encode(pairing)
        defer { wipeDataInPlace(&data) }
        try saveRaw(data)
    }

    public func saveRaw(_ data: Data) throws {
        var copy = data
        defer { wipeDataInPlace(&copy) }
        let status = SecItemAdd(policy.addAttributes(data: copy) as CFDictionary, nil)
        switch status {
        case errSecSuccess:
            return
        case errSecDuplicateItem:
            let updateStatus = SecItemUpdate(
                policy.baseQuery() as CFDictionary,
                policy.updateAttributes(data: copy) as CFDictionary
            )
            guard updateStatus == errSecSuccess else {
                throw SPLKeychainError.saveFailed(status: updateStatus)
            }
        default:
            throw SPLKeychainError.saveFailed(status: status)
        }
    }

    public func loadRaw() throws -> Data? {
        var query = policy.baseQuery()
        query[kSecReturnData as String] = kCFBooleanTrue as Any
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else {
                throw SPLKeychainError.loadFailed(status: errSecInternalError)
            }
            return data
        case errSecItemNotFound:
            return nil
        default:
            throw SPLKeychainError.loadFailed(status: status)
        }
    }

    public func load() throws -> StoredPairing? {
        guard var data = try loadRaw() else {
            return nil
        }
        defer { wipeDataInPlace(&data) }
        return try Self.decode(data)
    }

    public func delete() throws {
        let status = SecItemDelete(policy.baseQuery() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SPLKeychainError.deleteFailed(status: status)
        }
    }

    static func encode(_ pairing: StoredPairing) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            return try encoder.encode(pairing)
        } catch {
            throw SPLKeychainError.encodingFailed
        }
    }

    static func decode(_ data: Data) throws -> StoredPairing {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(StoredPairing.self, from: data)
        } catch {
            throw SPLKeychainError.decodingFailed
        }
    }
}

extension KeychainPolicy {
    func baseQuery() -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
        ]

        if useDataProtectionKeychain {
            query[kSecUseDataProtectionKeychain as String] = kCFBooleanTrue as Any
        }
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }

        return query
    }

    func addAttributes(data: Data) -> [String: Any] {
        baseQuery().merging([
            kSecValueData as String: data,
            kSecAttrAccessible as String: accessibility.secAttrValue,
        ]) { _, new in new }
    }

    func updateAttributes(data: Data) -> [String: Any] {
        var attributes: [String: Any] = [kSecValueData as String: data]
        if useDataProtectionKeychain {
            attributes[kSecAttrAccessible as String] = accessibility.secAttrValue
        }
        return attributes
    }
}
