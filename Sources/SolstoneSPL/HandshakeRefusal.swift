// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Crypto
import Foundation
import os
import Security

private let refusalLog = SPLLogging.logger(for: .session)

public enum HandshakeRefusalPolicy {
    public static let refusalLimit = 7
    public static let refusalSpacing: Duration = .seconds(300)
}

public enum HandshakeStop: String, Codable, Sendable, Equatable {
    case accessDenied
    case refusalsExhausted

    var sessionError: SessionError {
        switch self {
        case .accessDenied:
            .revoked
        case .refusalsExhausted:
            .refusalsExhausted
        }
    }
}

enum HandshakeFailure: Sendable, Equatable {
    case unreachable
    case accessDenied
    case certificateUnknown
    case refused
    case unknownJournal

    var sessionError: SessionError {
        switch self {
        case .unreachable:
            .unreachable
        case .accessDenied:
            .revoked
        case .certificateUnknown:
            .certificateUnknown
        case .refused:
            .refused
        case .unknownJournal:
            .unknownJournal
        }
    }

    static func from(abiFailure: String?, alertCode: UInt8?) -> HandshakeFailure? {
        if let alertCode {
            switch alertCode {
            case 49:
                return .accessDenied
            case 46:
                return .certificateUnknown
            default:
                if abiFailure == "tls_refused" || abiFailure == "tls_access_denied" || abiFailure == "tls_certificate_unknown" {
                    return .refused
                }
            }
        }
        switch abiFailure {
        case "tls_access_denied":
            return .accessDenied
        case "tls_certificate_unknown":
            return .certificateUnknown
        case "tls_refused":
            return .refused
        case "unknown_journal":
            return .unknownJournal
        default:
            return nil
        }
    }
}

public struct HandshakeRefusalRecord: Codable, Sendable, Equatable {
    public var refusals: Int
    public var lastCountedAt: Date?
    public var stop: HandshakeStop?

    public init(refusals: Int = 0, lastCountedAt: Date? = nil, stop: HandshakeStop? = nil) {
        self.refusals = refusals
        self.lastCountedAt = lastCountedAt
        self.stop = stop
    }
}

public protocol HandshakeRefusalStore: Sendable {
    func loadRefusalRecord(credential: String) throws -> HandshakeRefusalRecord?
    func saveRefusalRecord(_ record: HandshakeRefusalRecord, credential: String) throws
}

public enum HandshakeRefusalStoreError: Error, Equatable, Sendable {
    case loadFailed(status: OSStatus)
    case saveFailed(status: OSStatus)
    case decodingFailed
    case encodingFailed
}

public struct SPLKeychainRefusalStore: HandshakeRefusalStore, Equatable, Hashable {
    public let pairingPolicy: KeychainPolicy

    public init(pairingPolicy: KeychainPolicy) {
        self.pairingPolicy = pairingPolicy
    }

    public func loadRefusalRecord(credential: String) throws -> HandshakeRefusalRecord? {
        var query = recordPolicy(credential: credential).baseQuery()
        query[kSecReturnData as String] = kCFBooleanTrue as Any
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else {
                throw HandshakeRefusalStoreError.loadFailed(status: errSecInternalError)
            }
            return try Self.decode(data)
        case errSecItemNotFound:
            return nil
        default:
            throw HandshakeRefusalStoreError.loadFailed(status: status)
        }
    }

    public func saveRefusalRecord(_ record: HandshakeRefusalRecord, credential: String) throws {
        let data = try Self.encode(record)
        let policy = recordPolicy(credential: credential)
        let status = SecItemAdd(policy.addAttributes(data: data) as CFDictionary, nil)
        switch status {
        case errSecSuccess:
            return
        case errSecDuplicateItem:
            let updateStatus = SecItemUpdate(
                policy.baseQuery() as CFDictionary,
                policy.updateAttributes(data: data) as CFDictionary
            )
            guard updateStatus == errSecSuccess else {
                throw HandshakeRefusalStoreError.saveFailed(status: updateStatus)
            }
        default:
            throw HandshakeRefusalStoreError.saveFailed(status: status)
        }
    }

    static func encode(_ record: HandshakeRefusalRecord) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .deferredToDate
        do {
            return try encoder.encode(record)
        } catch {
            throw HandshakeRefusalStoreError.encodingFailed
        }
    }

    static func decode(_ data: Data) throws -> HandshakeRefusalRecord {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .deferredToDate
        do {
            return try decoder.decode(HandshakeRefusalRecord.self, from: data)
        } catch {
            throw HandshakeRefusalStoreError.decodingFailed
        }
    }

    func recordPolicy(credential: String) -> KeychainPolicy {
        KeychainPolicy(
            service: pairingPolicy.service,
            account: "spl-handshake-refusals.\(credential)",
            accessGroup: pairingPolicy.accessGroup,
            useDataProtectionKeychain: pairingPolicy.useDataProtectionKeychain,
            accessibility: pairingPolicy.accessibility
        )
    }
}

extension SPLKeychainStore {
    public var refusalStore: SPLKeychainRefusalStore {
        SPLKeychainRefusalStore(pairingPolicy: policy)
    }
}

extension StoredPairing {
    var refusalCredential: String {
        if let leaf = try? CertChain.certificates(fromPEM: clientCertPEM).first {
            return CertChain.sha256Fingerprint(of: leaf)
        }
        return CertChain.hex(SHA256.hash(data: Data(clientCertPEM.utf8)))
    }
}

final class EphemeralRefusalStore: HandshakeRefusalStore, @unchecked Sendable {
    private let lock = NSLock()
    private var records: [String: HandshakeRefusalRecord] = [:]

    func loadRefusalRecord(credential: String) throws -> HandshakeRefusalRecord? {
        lock.withLock { records[credential] }
    }

    func saveRefusalRecord(_ record: HandshakeRefusalRecord, credential: String) throws {
        lock.withLock { records[credential] = record }
    }
}

/// Registry-scoped key tying one in-process ledger to `(store identity / policy, credential)`.
private enum RefusalLedgerKey: Hashable, Sendable {
    case keychain(KeychainPolicy, String)
    case reference(ObjectIdentifier, String)
}

private final class RefusalLedgerRegistry: @unchecked Sendable {
    static let shared = RefusalLedgerRegistry()
    private let lock = NSLock()
    private var ledgers: [RefusalLedgerKey: HandshakeRefusalLedger] = [:]

    func ledger(credential: String, store: any HandshakeRefusalStore) -> HandshakeRefusalLedger {
        let key: RefusalLedgerKey?
        if let keychainStore = store as? SPLKeychainRefusalStore {
            key = .keychain(keychainStore.pairingPolicy, credential)
        } else if type(of: store) is AnyClass {
            let object = store as AnyObject
            key = .reference(ObjectIdentifier(object), credential)
        } else {
            key = nil
        }

        guard let key else {
            return HandshakeRefusalLedger(credential: credential, store: store)
        }

        return lock.withLock {
            if let existing = ledgers[key] {
                return existing
            }
            let created = HandshakeRefusalLedger(credential: credential, store: store)
            ledgers[key] = created
            return created
        }
    }
}

/// Authoritative per-credential handshake refusal ledger.
actor HandshakeRefusalLedger {
    struct Clock: Sendable {
        let wall: @Sendable () -> Date
        let monotonic: @Sendable () -> ContinuousClock.Instant

        static let system = Clock(wall: { Date() }, monotonic: { .now })
    }

    private enum Event: Sendable {
        case accepted
        case accessDenied
        case refusalsExhausted
        case refused(wall: Date, instant: ContinuousClock.Instant)
    }

    private struct Anchor: Sendable {
        let wall: Date
        let instant: ContinuousClock.Instant
    }

    private static let storeLock = NSLock()

    static func shared(credential: String, store: any HandshakeRefusalStore) -> HandshakeRefusalLedger {
        RefusalLedgerRegistry.shared.ledger(credential: credential, store: store)
    }

    let credential: String
    private let store: any HandshakeRefusalStore
    private let clock: Clock
    private var persisted = HandshakeRefusalRecord()
    private var anchor: Anchor?
    private var pending: [Event] = []
    private var latched: HandshakeStop?
    private(set) var lastStoreFailure: (any Error)?

    init(credential: String, store: any HandshakeRefusalStore, clock: Clock = .system) {
        self.credential = credential
        self.store = store
        self.clock = clock
    }

    func stop() -> HandshakeStop? {
        if let latched {
            return latched
        }
        synchronize()
        return latchFromView()
    }

    func accepted() {
        pending.append(.accepted)
        synchronize()
    }

    @discardableResult
    func record(_ failure: HandshakeFailure) -> HandshakeStop? {
        switch failure {
        case .accessDenied:
            if latched == nil {
                latched = .accessDenied
            }
            pending.append(.accessDenied)
        case .refused:
            pending.append(.refused(wall: clock.wall(), instant: clock.monotonic()))
        case .unreachable, .certificateUnknown, .unknownJournal:
            return stop()
        }
        synchronize()
        return latchFromView()
    }

    /// Records and persists a transport-declared `refusals_exhausted` stop without
    /// downgrading an existing `.accessDenied` stop already latched or stored on disk.
    @discardableResult
    func recordRefusalsExhausted() -> HandshakeStop {
        pending.append(.refusalsExhausted)
        synchronize()
        return latchFromView() ?? .refusalsExhausted
    }

    func synchronizedSeedSnapshot() -> (stop: HandshakeStop?, record: HandshakeRefusalRecord, now: Date) {
        let currentStop = stop()
        return (currentStop, view(), clock.wall())
    }

    func latch(_ stop: HandshakeStop) {
        if latched == nil {
            latched = stop
        }
    }

    func view() -> HandshakeRefusalRecord {
        var record = persisted
        var anchor = anchor
        for event in pending {
            Self.apply(event, to: &record, anchor: &anchor)
        }
        return record
    }

    private func latchFromView() -> HandshakeStop? {
        if latched == nil, let stop = view().stop {
            latched = stop
        }
        return latched
    }

    private func synchronize() {
        Self.storeLock.withLock {
            let stored: HandshakeRefusalRecord
            do {
                stored = try store.loadRefusalRecord(credential: credential) ?? HandshakeRefusalRecord()
            } catch {
                lastStoreFailure = error
                refusalLog.error("refusal record read failed pending=\(self.pending.count, privacy: .public)")
                return
            }
            var record = stored
            var anchor = anchor
            for event in pending {
                Self.apply(event, to: &record, anchor: &anchor)
            }
            if record != stored {
                do {
                    try store.saveRefusalRecord(record, credential: credential)
                } catch {
                    lastStoreFailure = error
                    persisted = stored
                    refusalLog.error("refusal record write failed pending=\(self.pending.count, privacy: .public)")
                    return
                }
            }
            if record.refusals != stored.refusals || record.stop != stored.stop {
                refusalLog.notice("refusal record refusals=\(record.refusals, privacy: .public) stop=\(record.stop?.rawValue ?? "none", privacy: .public)")
            }
            pending.removeAll()
            persisted = record
            self.anchor = anchor
            lastStoreFailure = nil
        }
    }

    private static func apply(_ event: Event, to record: inout HandshakeRefusalRecord, anchor: inout Anchor?) {
        switch event {
        case .accepted:
            record.refusals = 0
            record.lastCountedAt = nil
            anchor = nil
        case .accessDenied:
            if record.stop == nil {
                record.stop = .accessDenied
            }
        case .refusalsExhausted:
            if record.refusals < HandshakeRefusalPolicy.refusalLimit {
                record.refusals = HandshakeRefusalPolicy.refusalLimit
            }
            if record.stop == nil {
                record.stop = .refusalsExhausted
            }
        case .refused(let wall, let instant):
            guard counts(wall: wall, instant: instant, record: record, anchor: anchor) else {
                return
            }
            record.refusals = min(record.refusals, Int.max - 1) + 1
            record.lastCountedAt = wall
            anchor = Anchor(wall: wall, instant: instant)
            if record.refusals >= HandshakeRefusalPolicy.refusalLimit, record.stop == nil {
                record.stop = .refusalsExhausted
            }
        }
    }

    private static func counts(
        wall: Date,
        instant: ContinuousClock.Instant,
        record: HandshakeRefusalRecord,
        anchor: Anchor?
    ) -> Bool {
        guard let last = record.lastCountedAt else {
            return true
        }
        if let anchor, anchor.wall == last {
            return anchor.instant.duration(to: instant) >= HandshakeRefusalPolicy.refusalSpacing
        }
        guard last <= wall else {
            return true
        }
        let spacing = HandshakeRefusalPolicy.refusalSpacing.components
        let spacingSeconds = Double(spacing.seconds) + Double(spacing.attoseconds) / 1e18
        return wall.timeIntervalSince(last) >= spacingSeconds
    }
}
