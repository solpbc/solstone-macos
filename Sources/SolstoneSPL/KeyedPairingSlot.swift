// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Crypto
import Darwin
import Foundation
import ImportArchiveBridge
import os
import Security

public enum KeyedStorageError: Error, Sendable, Equatable {
    case unavailable
    case occupied
    case legacyPresent
    case staleRevision
    case invalidTransition
    case corruptRecord
    case cancelled
    case enrollmentFailed
    case wrongJournal
    case fenced
    case backingFailed
}

public protocol KeyedSlotBacking: Sendable {
    var gateID: ObjectIdentifier { get }
    func loadRaw() throws -> Data?
    func saveRaw(_ data: Data) throws
    func delete() throws
}

private final class PolicyGateToken: @unchecked Sendable {}

private let policyGateRegistry = OSAllocatedUnfairLock<[KeychainPolicy: PolicyGateToken]>(initialState: [:])

public final class SPLKeychainKeyedBacking: KeyedSlotBacking, Sendable {
    public let store: SPLKeychainStore
    public let gateID: ObjectIdentifier

    public init(store: SPLKeychainStore) {
        self.store = store
        let token = policyGateRegistry.withLock { table in
            if let existing = table[store.policy] {
                return existing
            }
            let created = PolicyGateToken()
            table[store.policy] = created
            return created
        }
        self.gateID = ObjectIdentifier(token)
    }

    public func loadRaw() throws -> Data? {
        try store.loadRaw()
    }

    public func saveRaw(_ data: Data) throws {
        try store.saveRaw(data)
    }

    public func delete() throws {
        try store.delete()
    }
}

public final class InMemoryKeyedBacking: KeyedSlotBacking, Sendable {
    private struct State {
        var data: Data?
        var reads = 0
        var writes = 0
        var deletes = 0
        var failReads = false
        var failWrites = false
        var failDeletes = false
    }

    private let state: OSAllocatedUnfairLock<State>

    public var gateID: ObjectIdentifier { ObjectIdentifier(self) }

    public init(initialData: Data? = nil) {
        self.state = OSAllocatedUnfairLock(initialState: State(data: initialData))
    }

    public var counts: (reads: Int, writes: Int, deletes: Int) {
        state.withLock { ($0.reads, $0.writes, $0.deletes) }
    }

    public func setFaults(failReads: Bool? = nil, failWrites: Bool? = nil, failDeletes: Bool? = nil) {
        state.withLock { s in
            if let failReads { s.failReads = failReads }
            if let failWrites { s.failWrites = failWrites }
            if let failDeletes { s.failDeletes = failDeletes }
        }
    }

    public func resetCounts() {
        state.withLock { s in
            s.reads = 0
            s.writes = 0
            s.deletes = 0
        }
    }

    public func seedRaw(_ data: Data?) {
        state.withLock { s in
            if var old = s.data {
                wipeDataInPlace(&old)
            }
            s.data = data.map { Data($0) }
        }
    }

    public func rawSnapshot() -> Data? {
        state.withLock { $0.data.map { Data($0) } }
    }

    public func loadRaw() throws -> Data? {
        try state.withLock { s in
            s.reads += 1
            if s.failReads {
                throw SPLKeychainError.loadFailed(status: errSecIO)
            }
            return s.data.map { Data($0) }
        }
    }

    public func saveRaw(_ data: Data) throws {
        try state.withLock { s in
            s.writes += 1
            if s.failWrites {
                throw SPLKeychainError.saveFailed(status: errSecIO)
            }
            if var old = s.data {
                wipeDataInPlace(&old)
            }
            s.data = Data(data)
        }
    }

    public func delete() throws {
        try state.withLock { s in
            s.deletes += 1
            if s.failDeletes {
                throw SPLKeychainError.deleteFailed(status: errSecIO)
            }
            if var old = s.data {
                wipeDataInPlace(&old)
            }
            s.data = nil
        }
    }
}

public enum KeyedRoutePath: Sendable, Equatable, Hashable {
    case direct(addresses: [String], port: UInt16)
    case relay(origin: String)
}

/// Public (non-secret) metadata describing a paired keyed device.
public struct KeyedBinding: Sendable, Equatable, Hashable {
    public let jid: String
    public let handle: Data
    public let cid: Data
    public let ca: Data
    public let leaf: Data
    public let spki: Data
    public let path: KeyedRoutePath

    public init(
        jid: String,
        handle: Data,
        cid: Data,
        ca: Data,
        leaf: Data,
        spki: Data,
        path: KeyedRoutePath
    ) {
        self.jid = jid
        self.handle = handle
        self.cid = cid
        self.ca = ca
        self.leaf = leaf
        self.spki = spki
        self.path = path
    }
}

public struct KeyedDevice: Codable, Sendable, Equatable, CustomReflectable, CustomStringConvertible, CustomDebugStringConvertible {
    public let jid: String
    public let handle: Data
    public let cid: Data
    public let ca: Data
    public let leaf: Data
    public let spki: Data
    public let privateKey: Data
    public let deviceKey: Data
    public let addresses: [String]?
    public let port: UInt16?
    public let origin: String?
    public let relayBundle: Data?

    public init(
        jid: String,
        handle: Data,
        cid: Data,
        ca: Data,
        leaf: Data,
        spki: Data,
        privateKey: Data,
        deviceKey: Data,
        addresses: [String]? = nil,
        port: UInt16? = nil,
        origin: String? = nil,
        relayBundle: Data? = nil
    ) {
        self.jid = jid
        self.handle = handle
        self.cid = cid
        self.ca = ca
        self.leaf = leaf
        self.spki = spki
        self.privateKey = privateKey
        self.deviceKey = deviceKey
        self.addresses = addresses
        self.port = port
        self.origin = origin
        self.relayBundle = relayBundle
    }

    public var customMirror: Mirror { Mirror(self, children: [:]) }
    public var description: String { "<redacted>" }
    public var debugDescription: String { "<redacted>" }

    func validatedBinding() -> KeyedBinding? {
        guard isCanonicalJID(jid),
              handle.count == 16,
              cid.count == 32,
              deviceKey.count == 32,
              !ca.isEmpty, ca.count <= 65535,
              !leaf.isEmpty, leaf.count <= 65535,
              !spki.isEmpty, spki.count <= 65535,
              !privateKey.isEmpty,
              Data(SHA256.hash(data: leaf)) == cid else {
            return nil
        }

        if let addresses, let port, port != 0 {
            guard origin == nil,
                  relayBundle == nil,
                  (1...4).contains(addresses.count),
                  addresses.allSatisfy(isValidDirectIPv4),
                  addresses.joined(separator: ",").utf8.count <= 63 else {
                return nil
            }
            return KeyedBinding(
                jid: jid,
                handle: handle,
                cid: cid,
                ca: ca,
                leaf: leaf,
                spki: spki,
                path: .direct(addresses: addresses, port: port)
            )
        }

        if let origin, let relayBundle {
            guard addresses == nil,
                  (port == nil || port == 0),
                  isCanonicalRelayOrigin(origin),
                  !relayBundle.isEmpty, relayBundle.count <= 65535 else {
                return nil
            }
            return KeyedBinding(
                jid: jid,
                handle: handle,
                cid: cid,
                ca: ca,
                leaf: leaf,
                spki: spki,
                path: .relay(origin: origin)
            )
        }

        return nil
    }
}

/// Single-use proof loaded from the slot for a keyed connect or reconnect.
/// Secret byte buffers are backed by `WipedBytes` and wiped automatically on release.
public final class KeyedProof: Sendable, CustomReflectable, CustomStringConvertible {
    public let binding: KeyedBinding
    public let deviceKey: WipedBytes
    public let relayBundle: WipedBytes?

    public init(binding: KeyedBinding, deviceKey: WipedBytes, relayBundle: WipedBytes?) {
        self.binding = binding
        self.deviceKey = deviceKey
        self.relayBundle = relayBundle
    }

    public func wipe() {
        deviceKey.wipe()
        relayBundle?.wipe()
    }

    public var customMirror: Mirror { Mirror(self, children: [:]) }
    public var description: String { "KeyedProof(<redacted>)" }
}

struct KeyedRecord: Codable, Sendable, Equatable {
    let version: Int
    let revision: UUID
    let phase: KeyedPairingPhase
    let pairedAt: UInt64
    let label: String
    let device: KeyedDevice
}

private struct KeyedEnvelopeWrapper: Codable {
    let spl2: KeyedRecord
}

enum KeyedSlotEnvelope {
    static let maxBytes = 1_048_576
    static let currentVersion = 1

    enum Classification {
        case spl2(KeyedRecord, KeyedBinding)
        case legacy
        case corrupt
    }

    static func encode(_ record: KeyedRecord) throws -> Data {
        let data = try JSONEncoder().encode(KeyedEnvelopeWrapper(spl2: record))
        guard data.count <= maxBytes else {
            throw KeyedStorageError.corruptRecord
        }
        return data
    }

    static func classifyRaw(_ data: Data) -> Classification {
        guard !data.isEmpty, data.count <= maxBytes else {
            return .corrupt
        }
        guard let keys = scanTopLevelObjectKeys(data) else {
            return .corrupt
        }
        if keys.contains("spl2") {
            guard keys.count == 1 else {
                return .corrupt
            }
            guard let wrapper = try? JSONDecoder().decode(KeyedEnvelopeWrapper.self, from: data) else {
                return .corrupt
            }
            let record = wrapper.spl2
            guard record.version == currentVersion,
                  record.revision != KeyedPairingSlot.emptyRevision,
                  let binding = record.device.validatedBinding() else {
                return .corrupt
            }
            return .spl2(record, binding)
        }
        return .legacy
    }

    /// Strict top-level UTF-8 JSON object key scanner that rejects duplicate top-level
    /// keys (which `JSONSerialization` collapses), non-objects, malformed syntax,
    /// trailing garbage, and excessive nesting.
    static func scanTopLevelObjectKeys(_ data: Data) -> Set<String>? {
        data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else {
                return nil
            }
            let bytes = UnsafeBufferPointer(start: base, count: raw.count)
            var scanner = JSONKeyScanner(bytes: bytes)
            return scanner.parseTopLevelKeys()
        }
    }
}

private struct JSONKeyScanner {
    let bytes: UnsafeBufferPointer<UInt8>
    var index = 0
    static let maxDepth = 64

    mutating func parseTopLevelKeys() -> Set<String>? {
        skipWhitespace()
        guard consume(UInt8(ascii: "{")) else { return nil }
        skipWhitespace()
        var keys: Set<String> = []
        if consume(UInt8(ascii: "}")) {
            skipWhitespace()
            return index == bytes.count ? keys : nil
        }
        while true {
            skipWhitespace()
            guard let key = readString() else { return nil }
            guard keys.insert(key).inserted else { return nil }
            skipWhitespace()
            guard consume(UInt8(ascii: ":")) else { return nil }
            guard skipValue(depth: 1) else { return nil }
            skipWhitespace()
            if consume(UInt8(ascii: ",")) {
                continue
            }
            guard consume(UInt8(ascii: "}")) else { return nil }
            skipWhitespace()
            return index == bytes.count ? keys : nil
        }
    }

    private mutating func skipWhitespace() {
        while index < bytes.count {
            switch bytes[index] {
            case 0x20, 0x09, 0x0A, 0x0D:
                index += 1
            default:
                return
            }
        }
    }

    private mutating func consume(_ expected: UInt8) -> Bool {
        guard index < bytes.count, bytes[index] == expected else { return false }
        index += 1
        return true
    }

    private mutating func readString() -> String? {
        guard consume(UInt8(ascii: "\"")) else { return nil }
        var scalars: [UnicodeScalar] = []
        var rawStart = index

        func flushRaw(upTo end: Int) -> Bool {
            guard end > rawStart else { return true }
            let slice = UnsafeBufferPointer(rebasing: bytes[rawStart..<end])
            guard let piece = String(bytes: slice, encoding: .utf8) else { return false }
            scalars.append(contentsOf: piece.unicodeScalars)
            return true
        }

        while index < bytes.count {
            let b = bytes[index]
            if b == UInt8(ascii: "\"") {
                guard flushRaw(upTo: index) else { return nil }
                index += 1
                var out = ""
                out.unicodeScalars.append(contentsOf: scalars)
                return out
            }
            if b < 0x20 {
                return nil
            }
            if b == UInt8(ascii: "\\") {
                guard flushRaw(upTo: index) else { return nil }
                index += 1
                guard index < bytes.count else { return nil }
                let esc = bytes[index]
                index += 1
                switch esc {
                case UInt8(ascii: "\""): scalars.append("\"")
                case UInt8(ascii: "\\"): scalars.append("\\")
                case UInt8(ascii: "/"): scalars.append("/")
                case UInt8(ascii: "b"): scalars.append("\u{08}")
                case UInt8(ascii: "f"): scalars.append("\u{0C}")
                case UInt8(ascii: "n"): scalars.append("\n")
                case UInt8(ascii: "r"): scalars.append("\r")
                case UInt8(ascii: "t"): scalars.append("\t")
                case UInt8(ascii: "u"):
                    guard let unit = readHex4() else { return nil }
                    if (0xD800...0xDBFF).contains(unit) {
                        guard consume(UInt8(ascii: "\\")), consume(UInt8(ascii: "u")),
                              let low = readHex4(),
                              (0xDC00...0xDFFF).contains(low) else {
                            return nil
                        }
                        let combined = 0x10000 + ((UInt32(unit) - 0xD800) << 10) + (UInt32(low) - 0xDC00)
                        guard let scalar = UnicodeScalar(combined) else { return nil }
                        scalars.append(scalar)
                    } else if (0xDC00...0xDFFF).contains(unit) {
                        return nil
                    } else {
                        guard let scalar = UnicodeScalar(unit) else { return nil }
                        scalars.append(scalar)
                    }
                default:
                    return nil
                }
                rawStart = index
            } else {
                index += 1
            }
        }
        return nil
    }

    private mutating func readHex4() -> UInt16? {
        guard index + 4 <= bytes.count else { return nil }
        var value: UInt16 = 0
        for _ in 0..<4 {
            let b = bytes[index]
            index += 1
            let digit: UInt16
            switch b {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): digit = UInt16(b - UInt8(ascii: "0"))
            case UInt8(ascii: "a")...UInt8(ascii: "f"): digit = UInt16(b - UInt8(ascii: "a") + 10)
            case UInt8(ascii: "A")...UInt8(ascii: "F"): digit = UInt16(b - UInt8(ascii: "A") + 10)
            default: return nil
            }
            value = (value << 4) | digit
        }
        return value
    }

    private mutating func skipString() -> Bool {
        guard consume(UInt8(ascii: "\"")) else { return false }
        while index < bytes.count {
            let b = bytes[index]
            if b == UInt8(ascii: "\"") {
                index += 1
                return true
            }
            if b < 0x20 { return false }
            if b == UInt8(ascii: "\\") {
                index += 1
                guard index < bytes.count else { return false }
                let esc = bytes[index]
                index += 1
                if esc == UInt8(ascii: "u") {
                    guard readHex4() != nil else { return false }
                } else {
                    switch esc {
                    case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"),
                         UInt8(ascii: "b"), UInt8(ascii: "f"), UInt8(ascii: "n"),
                         UInt8(ascii: "r"), UInt8(ascii: "t"):
                        break
                    default:
                        return false
                    }
                }
            } else {
                index += 1
            }
        }
        return false
    }

    private mutating func skipValue(depth: Int) -> Bool {
        guard depth <= Self.maxDepth else { return false }
        skipWhitespace()
        guard index < bytes.count else { return false }
        switch bytes[index] {
        case UInt8(ascii: "\""):
            return skipString()
        case UInt8(ascii: "{"):
            index += 1
            skipWhitespace()
            if consume(UInt8(ascii: "}")) { return true }
            while true {
                skipWhitespace()
                guard skipString() else { return false }
                skipWhitespace()
                guard consume(UInt8(ascii: ":")) else { return false }
                guard skipValue(depth: depth + 1) else { return false }
                skipWhitespace()
                if consume(UInt8(ascii: ",")) { continue }
                return consume(UInt8(ascii: "}"))
            }
        case UInt8(ascii: "["):
            index += 1
            skipWhitespace()
            if consume(UInt8(ascii: "]")) { return true }
            while true {
                guard skipValue(depth: depth + 1) else { return false }
                skipWhitespace()
                if consume(UInt8(ascii: ",")) { continue }
                return consume(UInt8(ascii: "]"))
            }
        case UInt8(ascii: "t"):
            return consumeLiteral([0x74, 0x72, 0x75, 0x65]) // true
        case UInt8(ascii: "f"):
            return consumeLiteral([0x66, 0x61, 0x6C, 0x73, 0x65]) // false
        case UInt8(ascii: "n"):
            return consumeLiteral([0x6E, 0x75, 0x6C, 0x6C]) // null
        default:
            return skipNumber()
        }
    }

    private mutating func consumeLiteral(_ literal: [UInt8]) -> Bool {
        guard index + literal.count <= bytes.count else { return false }
        for (offset, expected) in literal.enumerated() where bytes[index + offset] != expected {
            return false
        }
        index += literal.count
        return true
    }

    private mutating func skipNumber() -> Bool {
        if index < bytes.count, bytes[index] == UInt8(ascii: "-") {
            index += 1
        }
        guard index < bytes.count else { return false }
        let first = bytes[index]
        if first == UInt8(ascii: "0") {
            index += 1
        } else if (UInt8(ascii: "1")...UInt8(ascii: "9")).contains(first) {
            index += 1
            while index < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[index]) {
                index += 1
            }
        } else {
            return false
        }
        if index < bytes.count, bytes[index] == UInt8(ascii: ".") {
            index += 1
            let start = index
            while index < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[index]) {
                index += 1
            }
            if index == start { return false }
        }
        if index < bytes.count, bytes[index] == UInt8(ascii: "e") || bytes[index] == UInt8(ascii: "E") {
            index += 1
            if index < bytes.count, bytes[index] == UInt8(ascii: "+") || bytes[index] == UInt8(ascii: "-") {
                index += 1
            }
            let start = index
            while index < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[index]) {
                index += 1
            }
            if index == start { return false }
        }
        return true
    }
}

private enum CachedSlot: Equatable, Sendable {
    case vacant
    case legacy
    case keyed(KeyedPairingSlot.Snapshot)
}

private struct Gate: Sendable {
    var cached: CachedSlot?
    var fenced: Set<UUID> = []
    var discarding: Set<UUID> = []
    var fencedHandles: Set<Data> = []
    var attempt: UUID?

    var needsPin: Bool {
        !fenced.isEmpty || !discarding.isEmpty || !fencedHandles.isEmpty || attempt != nil
    }
}

/// Process-wide coordinator per `gateID`.
/// Lock order: `PairingCredentialStore.lock -> queue -> stateLock -> registryLock`.
/// Never perform backing I/O, FFI calls, `now()`, or callbacks while holding `stateLock`.
private final class KeyedSlotCoordinator: @unchecked Sendable {
    private struct RegistryEntry {
        weak var weak: KeyedSlotCoordinator?
        var strong: KeyedSlotCoordinator?
    }

    private static let registryLock = OSAllocatedUnfairLock<[ObjectIdentifier: RegistryEntry]>(initialState: [:])

    let gateID: ObjectIdentifier
    let queue = DispatchQueue(label: "app.solstone.macos.keyed-slot")
    private let stateLock = OSAllocatedUnfairLock(initialState: Gate())

    private init(gateID: ObjectIdentifier) {
        self.gateID = gateID
    }

    static func coordinator(for gateID: ObjectIdentifier) -> KeyedSlotCoordinator {
        registryLock.withLock { table in
            if let existing = table[gateID]?.weak {
                return existing
            }
            let created = KeyedSlotCoordinator(gateID: gateID)
            table[gateID] = RegistryEntry(weak: created, strong: nil)
            return created
        }
    }

    deinit {
        let id = gateID
        Self.registryLock.withLock { table in
            if table[id]?.weak == nil && table[id]?.strong == nil {
                table.removeValue(forKey: id)
            }
        }
    }

    @discardableResult
    func withGate<T: Sendable>(_ body: @Sendable (inout Gate) throws -> T) rethrows -> T {
        let (result, releasedPin): (T, KeyedSlotCoordinator?) = try stateLock.withLock { gate in
            let result = try body(&gate)
            let shouldPin = gate.needsPin
            let prior = Self.registryLock.withLock { table -> KeyedSlotCoordinator? in
                var entry = table[gateID] ?? RegistryEntry(weak: self, strong: nil)
                entry.weak = self
                let prior = entry.strong
                if shouldPin {
                    entry.strong = self
                    table[gateID] = entry
                    return nil
                } else {
                    entry.strong = nil
                    table[gateID] = entry
                    return prior
                }
            }
            return (result, prior)
        }
        _ = releasedPin
        return result
    }

    func readGate<T: Sendable>(_ body: @Sendable (Gate) throws -> T) rethrows -> T {
        try stateLock.withLock { gate in
            try body(gate)
        }
    }
}

/// Single-record SPL/2 pairing slot sharing the macOS Data Protection Keychain item
/// with legacy `StoredPairing` via a mutually exclusive `{"spl2":...}` envelope.
public final class KeyedPairingSlot: Sendable {
    public static let emptyRevision = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    public enum Phase: Sendable, Equatable, Hashable {
        case vacant
        case unconfirmed
        case approved
        case confirmed
    }

    public struct Snapshot: Sendable, Equatable, Hashable {
        public let revision: UUID
        public let phase: Phase
        public let pairedAt: UInt64
        public let label: String
        public let binding: KeyedBinding?

        public init(
            revision: UUID,
            phase: Phase,
            pairedAt: UInt64 = 0,
            label: String = "",
            binding: KeyedBinding? = nil
        ) {
            self.revision = revision
            self.phase = phase
            self.pairedAt = pairedAt
            self.label = label
            self.binding = binding
        }

        public static let vacant = Snapshot(revision: KeyedPairingSlot.emptyRevision, phase: .vacant)

        public var pairingPhase: KeyedPairingPhase? {
            switch phase {
            case .vacant: nil
            case .unconfirmed: .unconfirmed
            case .approved: .approved
            case .confirmed: .confirmed
            }
        }
    }

    public enum Action: Sendable {
        case approve
        case discard
        case trafficOK
        case revoked
        case remove
    }

    public enum UnifiedLoadResult: Sendable, Equatable {
        case vacant
        case legacy(StoredPairing)
        case keyed(Snapshot, StoredPairing)
    }

    public let backing: any KeyedSlotBacking

    // A presentation hint only. Never authorizes a credential mutation or a dial.
    private let revocationNotice: OSAllocatedUnfairLock<Bool>
    private let persistRevocationNotice: @Sendable (Bool) -> Void
    private let revocationObserver = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)

    public var hasRevocationNotice: Bool { revocationNotice.withLock { $0 } }

    public func observeVerifiedRevocation(_ observer: @escaping @Sendable () -> Void) {
        revocationObserver.withLock { $0 = observer }
    }

    // Called on the slot's serial queue, only after the matching write succeeded.
    private func recordRevocationNotice(_ revoked: Bool) {
        revocationNotice.withLock { $0 = revoked }
        persistRevocationNotice(revoked)
        if revoked {
            let notify = revocationObserver.withLock { $0 }
            notify?()
        }
    }
    private let coordinator: KeyedSlotCoordinator
    private let now: @Sendable () -> UInt64
    private let routeChecker: @Sendable (KeyedBinding, WipedBytes?, UInt64) -> Bool

    /// The library call that meets the journal, verifies it and hands back a credential to keep.
    typealias Enroll = @Sendable (
        UnsafePointer<UInt8>?, Int, UnsafePointer<UInt8>?, Int, UnsafeMutableRawPointer?, SolstoneSave?
    ) -> Int32
    private let enroll: Enroll

    public convenience init(
        backing: any KeyedSlotBacking,
        initialRevocationNotice: Bool = false,
        persistRevocationNotice: @escaping @Sendable (Bool) -> Void = { _ in },
        now: @escaping @Sendable () -> UInt64 = { UInt64(max(0, Int64(Date().timeIntervalSince1970))) },
        routeChecker: (@Sendable (KeyedBinding, WipedBytes?, UInt64) -> Bool)? = nil
    ) {
        self.init(
            backing: backing,
            initialRevocationNotice: initialRevocationNotice,
            persistRevocationNotice: persistRevocationNotice,
            now: now,
            routeChecker: routeChecker,
            enroll: { solstone_enroll($0, $1, $2, $3, $4, $5) }
        )
    }

    init(
        backing: any KeyedSlotBacking,
        initialRevocationNotice: Bool = false,
        persistRevocationNotice: @escaping @Sendable (Bool) -> Void = { _ in },
        now: @escaping @Sendable () -> UInt64 = { UInt64(max(0, Int64(Date().timeIntervalSince1970))) },
        routeChecker: (@Sendable (KeyedBinding, WipedBytes?, UInt64) -> Bool)? = nil,
        enroll: @escaping Enroll
    ) {
        self.backing = backing
        self.revocationNotice = OSAllocatedUnfairLock(initialState: initialRevocationNotice)
        self.persistRevocationNotice = persistRevocationNotice
        self.coordinator = KeyedSlotCoordinator.coordinator(for: backing.gateID)
        self.now = now
        self.routeChecker = routeChecker ?? Self.defaultRouteChecker
        self.enroll = enroll
    }

    public convenience init(store: SPLKeychainStore) {
        self.init(backing: SPLKeychainKeyedBacking(store: store))
    }

    private static func defaultRouteChecker(binding: KeyedBinding, bundle: WipedBytes?, now: UInt64) -> Bool {
        switch binding.path {
        case .direct(let addresses, let port):
            return (1...4).contains(addresses.count) && port != 0
        case .relay(let origin):
            guard let bundle, let bundlePtr = bundle.baseAddress, bundle.count > 0 else {
                return false
            }
            let jidBytes = Array(binding.jid.utf8)
            let originBytes = Array(origin.utf8)
            return binding.ca.withUnsafeBytes { caRaw in
                guard let caPtr = caRaw.baseAddress?.assumingMemoryBound(to: UInt8.self), caRaw.count > 0 else {
                    return false
                }
                return jidBytes.withUnsafeBufferPointer { jidBuf in
                    originBytes.withUnsafeBufferPointer { originBuf in
                        solstone_check_relay_route(
                            caPtr, caRaw.count,
                            jidBuf.baseAddress, jidBuf.count,
                            originBuf.baseAddress, originBuf.count,
                            bundlePtr, bundle.count,
                            now
                        ) == 1
                    }
                }
            }
        }
    }

    /// Wait-free, in-memory-only check matching `spl_transport::session::NativeSlot::current`.
    /// Performs zero Keychain I/O and never acquires `queue`.
    public func isRevisionActive(_ snapshot: Snapshot) -> Bool {
        guard snapshot.phase != .vacant else { return false }
        return coordinator.readGate { gate in
            gate.attempt == nil
                && !gate.fenced.contains(snapshot.revision)
                && !gate.discarding.contains(snapshot.revision)
                && gate.cached == .keyed(snapshot)
        }
    }

    /// Wait-free check whether `revision` is currently fenced or being discarded.
    public func isFenced(_ revision: UUID) -> Bool {
        coordinator.readGate { gate in
            gate.fenced.contains(revision) || gate.discarding.contains(revision)
        }
    }

    /// Wait-free check whether `handle` has a revision currently fenced or being discarded.
    public func isHandleFenced(_ handle: Data) -> Bool {
        coordinator.readGate { gate in
            gate.fencedHandles.contains(handle)
        }
    }

    /// Wait-free cached state classification (zero backing I/O).
    public enum CachedStateKind: Equatable, Sendable {
        case uncached
        case vacant
        case legacy
        case keyed(revision: UUID)
    }

    public var cachedStateKind: CachedStateKind {
        coordinator.readGate { gate in
            switch gate.cached {
            case .none:
                return .uncached
            case .vacant:
                return .vacant
            case .legacy:
                return .legacy
            case .keyed(let snap):
                guard !gate.fenced.contains(snap.revision),
                      !gate.discarding.contains(snap.revision) else {
                    return .uncached
                }
                return .keyed(revision: snap.revision)
            }
        }
    }

    /// Wait-free cached non-secret snapshot (zero backing I/O). Returns `nil` if cold,
    /// legacy, or vacant.
    public func cachedKeyedSnapshot() -> Snapshot? {
        coordinator.readGate { gate in
            guard case .keyed(let snap) = gate.cached,
                  !gate.fenced.contains(snap.revision),
                  !gate.discarding.contains(snap.revision) else {
                return nil
            }
            return snap
        }
    }

    public func isRouteAccepted(_ binding: KeyedBinding, bundle: WipedBytes?) -> Bool {
        let timestamp = now()
        return routeChecker(binding, bundle, timestamp)
    }

    public func current() throws -> Snapshot {
        try coordinator.queue.sync {
            try currentOnQueue()
        }
    }

    /// Single-read unified load for `SPLPairingStore.load()`.
    /// Performs 1 backing read on cold load and returns cached `.keyed` directly
    /// without read-after-write after `issue` / `change`.
    public func loadUnified() throws -> UnifiedLoadResult {
        try coordinator.queue.sync {
            let cached = coordinator.readGate { ($0.cached, $0.fenced, $0.discarding) }
            if case .keyed(let snap) = cached.0 {
                if cached.1.contains(snap.revision) || cached.2.contains(snap.revision) {
                    throw SPLKeychainError.decodingFailed
                }
                guard let projection = Self.storedPairingProjection(from: snap) else {
                    throw SPLKeychainError.decodingFailed
                }
                return .keyed(snap, projection)
            }
            guard var raw = try backing.loadRaw() else {
                coordinator.withGate { $0.cached = .vacant }
                return .vacant
            }
            defer { wipeDataInPlace(&raw) }
            switch KeyedSlotEnvelope.classifyRaw(raw) {
            case .spl2(let record, let binding):
                let isBlocked = coordinator.readGate {
                    $0.fenced.contains(record.revision) || $0.discarding.contains(record.revision)
                }
                if isBlocked {
                    coordinator.withGate { $0.cached = nil }
                    throw SPLKeychainError.decodingFailed
                }
                let snap = Self.snapshot(from: record, binding: binding)
                guard let projection = Self.storedPairingProjection(from: snap) else {
                    throw SPLKeychainError.decodingFailed
                }
                coordinator.withGate { $0.cached = .keyed(snap) }
                return .keyed(snap, projection)
            case .legacy:
                let decoded = try SPLKeychainStore.decode(raw)
                coordinator.withGate { $0.cached = .legacy }
                return .legacy(decoded)
            case .corrupt:
                coordinator.withGate { $0.cached = nil }
                throw SPLKeychainError.decodingFailed
            }
        }
    }

    /// Serialized legacy write refusing to overwrite an existing SPL/2 envelope.
    public func saveLegacy(_ pairing: StoredPairing) throws {
        guard !pairing.isKeyed else {
            throw SPLKeychainError.encodingFailed
        }
        try coordinator.queue.sync {
            let cached = coordinator.readGate(\.cached)
            switch cached {
            case .keyed:
                throw SPLKeychainError.saveFailed(status: errSecDuplicateItem)
            case nil:
                if var existing = try backing.loadRaw() {
                    defer { wipeDataInPlace(&existing) }
                    if case .spl2(let record, let binding) = KeyedSlotEnvelope.classifyRaw(existing) {
                        let snap = Self.snapshot(from: record, binding: binding)
                        coordinator.withGate { $0.cached = .keyed(snap) }
                        throw SPLKeychainError.saveFailed(status: errSecDuplicateItem)
                    }
                }
            case .vacant, .legacy:
                break
            }
            var data = try SPLKeychainStore.encode(pairing)
            defer { wipeDataInPlace(&data) }
            do {
                try backing.saveRaw(data)
                recordRevocationNotice(false)
                coordinator.withGate { $0.cached = .legacy }
            } catch {
                coordinator.withGate { $0.cached = nil }
                throw error
            }
        }
    }

    /// Serialized deletion used by `SPLPairingStore.delete()`.
    public func deleteSerialized() throws {
        try removeIfPresent(expectedHandle: nil)
    }

    /// Deletes the underlying item, fencing any active keyed revision and handle before I/O
    /// (and keeping them fenced if deletion fails).
    public func removeIfPresent(expectedHandle: Data?) throws {
        try coordinator.queue.sync {
            if let expectedHandle {
                let state: CachedSlot
                do {
                    state = try ensureCachedForWriteOnQueue()
                } catch KeyedStorageError.corruptRecord {
                    return
                }
                guard case .keyed(let snap) = state, snap.binding?.handle == expectedHandle else {
                    return
                }
                let targetRevision = snap.revision
                coordinator.withGate { gate in
                    gate.fenced.insert(targetRevision)
                    gate.fencedHandles.insert(expectedHandle)
                }
                do {
                    try backing.delete()
                    coordinator.withGate { gate in
                        gate.fenced.remove(targetRevision)
                        gate.discarding.remove(targetRevision)
                        gate.fencedHandles.remove(expectedHandle)
                        gate.cached = .vacant
                    }
                } catch {
                    coordinator.withGate { $0.cached = nil }
                    throw error
                }
                return
            }
            let target: (UUID, Data?)? = coordinator.withGate { gate in
                guard case .keyed(let snap) = gate.cached else { return nil }
                gate.fenced.insert(snap.revision)
                if let handle = snap.binding?.handle {
                    gate.fencedHandles.insert(handle)
                }
                return (snap.revision, snap.binding?.handle)
            }
            do {
                try backing.delete()
                coordinator.withGate { gate in
                    if let (targetRevision, targetHandle) = target {
                        gate.fenced.remove(targetRevision)
                        gate.discarding.remove(targetRevision)
                        if let targetHandle {
                            gate.fencedHandles.remove(targetHandle)
                        }
                    } else {
                        gate.fenced.removeAll()
                        gate.discarding.removeAll()
                        gate.fencedHandles.removeAll()
                    }
                    gate.cached = .vacant
                }
            } catch {
                coordinator.withGate { $0.cached = nil }
                throw error
            }
        }
    }

    public func noteExternalDelete() {
        coordinator.queue.sync {
            coordinator.withGate { gate in
                gate.cached = nil
            }
        }
    }

    public func invalidateCache() {
        coordinator.withGate { $0.cached = nil }
    }

    /// Enrolls a new SPL/2 pairing against a vacant slot. Never holds `queue` or
    /// `stateLock` across the `solstone_enroll` network round-trip.
    public func issue(
        replacing vacancy: Snapshot,
        link: Data,
        label: String,
        expectedJID: String? = nil,
        expectedCAFingerprint: String? = nil,
        cancelled: @escaping @Sendable () -> Bool = { false }
    ) throws -> Snapshot {
        guard vacancy.phase == .vacant, vacancy.revision == Self.emptyRevision else {
            throw KeyedStorageError.staleRevision
        }
        guard !link.isEmpty, link.count <= 1024 else {
            throw KeyedStorageError.enrollmentFailed
        }
        if cancelled() {
            throw KeyedStorageError.cancelled
        }
        let cleanLabel = Self.sanitizeLabel(label)
        let attemptID = Self.freshRevision()

        try coordinator.queue.sync {
            let state = try ensureCachedForWriteOnQueue()
            switch state {
            case .vacant:
                break
            case .legacy:
                throw KeyedStorageError.legacyPresent
            case .keyed:
                throw KeyedStorageError.occupied
            }
            try coordinator.withGate { gate in
                guard gate.attempt == nil else {
                    throw KeyedStorageError.occupied
                }
                gate.attempt = attemptID
            }
        }

        let context = EnrollSaveContext(
            slot: self,
            attemptID: attemptID,
            label: cleanLabel,
            expectedJID: expectedJID,
            expectedCAFingerprint: expectedCAFingerprint,
            cancelled: cancelled
        )
        let wipedLink = WipedBytes(copying: link)
        defer { wipedLink.wipe() }
        let labelBytes = Array(cleanLabel.utf8)

        let commitCode: Int32 = withExtendedLifetime(context) {
            let ctxPtr = Unmanaged.passUnretained(context).toOpaque()
            return labelBytes.withUnsafeBufferPointer { labelBuf in
                enroll(
                    wipedLink.baseAddress,
                    wipedLink.count,
                    labelBuf.baseAddress,
                    labelBuf.count,
                    ctxPtr,
                    enrollSaveTrampoline
                )
            }
        }

        return try coordinator.queue.sync {
            let staged = context.staged
            let failure = context.failure
            if commitCode == 0 {
                if let staged {
                    let stagedHandle = staged.binding?.handle
                    coordinator.withGate { gate in
                        gate.attempt = nil
                        gate.discarding.insert(staged.revision)
                        if let stagedHandle {
                            gate.fencedHandles.insert(stagedHandle)
                        }
                    }
                    do {
                        try backing.delete()
                        coordinator.withGate { gate in
                            gate.discarding.remove(staged.revision)
                            if let stagedHandle {
                                gate.fencedHandles.remove(stagedHandle)
                            }
                            gate.cached = .vacant
                        }
                    } catch {
                        coordinator.withGate { gate in
                            gate.discarding.remove(staged.revision)
                            gate.fenced.insert(staged.revision)
                            gate.cached = nil
                        }
                    }
                } else {
                    coordinator.withGate { $0.attempt = nil }
                }
                throw failure ?? KeyedStorageError.enrollmentFailed
            }

            coordinator.withGate { $0.attempt = nil }
            guard let staged else {
                throw failure ?? KeyedStorageError.enrollmentFailed
            }
            return staged
        }
    }

    fileprivate func handleEnrollStage(_ context: EnrollSaveContext, stage: SolstoneStage) -> Bool {
        if context.invoked { return false }
        context.invoked = true
        if context.cancelled() {
            context.failure = .cancelled
            return false
        }
        guard stage.move_key.len == 0 else {
            context.failure = .corruptRecord
            return false
        }
        let jidData = copySpan(stage.jid)
        guard let jid = String(bytes: jidData, encoding: .utf8) else {
            context.failure = .corruptRecord
            return false
        }
        let handle = copySpan(stage.handle)
        let cid = copySpan(stage.cid)
        let ca = copySpan(stage.ca)
        let leaf = copySpan(stage.leaf)
        let spki = copySpan(stage.spki)
        let privateKey = copySpan(stage.private_key)
        let deviceKey = copySpan(stage.device_key)

        let addresses: [String]?
        let port: UInt16?
        let origin: String?
        let relayBundle: Data?
        if stage.port != 0 {
            let addrData = copySpan(stage.addresses)
            guard stage.origin.len == 0,
                  stage.bundle.len == 0,
                  let addrString = String(bytes: addrData, encoding: .utf8),
                  !addrString.isEmpty else {
                context.failure = .corruptRecord
                return false
            }
            addresses = addrString.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            port = stage.port
            origin = nil
            relayBundle = nil
        } else {
            let originData = copySpan(stage.origin)
            let bundleData = copySpan(stage.bundle)
            guard stage.addresses.len == 0,
                  let originString = String(bytes: originData, encoding: .utf8),
                  !originString.isEmpty,
                  !bundleData.isEmpty else {
                context.failure = .corruptRecord
                return false
            }
            addresses = nil
            port = nil
            origin = originString
            relayBundle = bundleData
        }

        let device = KeyedDevice(
            jid: jid,
            handle: handle,
            cid: cid,
            ca: ca,
            leaf: leaf,
            spki: spki,
            privateKey: privateKey,
            deviceKey: deviceKey,
            addresses: addresses,
            port: port,
            origin: origin,
            relayBundle: relayBundle
        )
        guard let binding = device.validatedBinding() else {
            context.failure = .corruptRecord
            return false
        }
        if let expectedCA = context.expectedCAFingerprint,
           SHA256.hash(data: binding.ca).map({ String(format: "%02x", $0) }).joined() != expectedCA {
            context.failure = .wrongJournal
            return false
        }
        if let expectedJID = context.expectedJID, binding.jid != expectedJID {
            context.failure = .wrongJournal
            return false
        }
        let wipedBundle = relayBundle.map(WipedBytes.init(copying:))
        defer { wipedBundle?.wipe() }
        guard isRouteAccepted(binding, bundle: wipedBundle) else {
            context.failure = .corruptRecord
            return false
        }

        let timestamp = now()
        return coordinator.queue.sync {
            if context.cancelled() {
                context.failure = .cancelled
                return false
            }
            let expectedAttempt = context.attemptID
            let allowed = coordinator.readGate { gate in
                gate.attempt == expectedAttempt && gate.cached == .vacant
            }
            guard allowed else {
                context.failure = .staleRevision
                return false
            }
            let record = KeyedRecord(
                version: KeyedSlotEnvelope.currentVersion,
                revision: context.attemptID,
                phase: .unconfirmed,
                pairedAt: timestamp,
                label: context.label,
                device: device
            )
            var encoded: Data
            do {
                encoded = try KeyedSlotEnvelope.encode(record)
            } catch {
                context.failure = .corruptRecord
                return false
            }
            defer { wipeDataInPlace(&encoded) }
            do {
                try backing.saveRaw(encoded)
            } catch {
                coordinator.withGate { $0.cached = nil }
                context.failure = .backingFailed
                return false
            }
            let snap = Self.snapshot(from: record, binding: binding)
            coordinator.withGate { $0.cached = .keyed(snap) }
            recordRevocationNotice(false)
            context.staged = snap
            return true
        }
    }

    public func change(_ expected: Snapshot, _ action: Action) throws -> Snapshot {
        guard expected.phase != .vacant else {
            throw KeyedStorageError.invalidTransition
        }
        return try coordinator.queue.sync {
            try coordinator.readGate { gate in
                if gate.attempt != nil {
                    throw KeyedStorageError.occupied
                }
                if gate.fenced.contains(expected.revision) || gate.discarding.contains(expected.revision) {
                    throw KeyedStorageError.fenced
                }
                if let cached = gate.cached {
                    guard case .keyed(let current) = cached, current == expected else {
                        throw KeyedStorageError.staleRevision
                    }
                }
            }

            switch action {
            case .discard:
                guard expected.phase == .unconfirmed else {
                    throw KeyedStorageError.invalidTransition
                }
                return try deleteRevisionOnQueue(expected)
            case .revoked:
                guard expected.phase == .approved || expected.phase == .confirmed else {
                    throw KeyedStorageError.invalidTransition
                }
                let vacant = try deleteRevisionOnQueue(expected)
                recordRevocationNotice(true)
                return vacant
            case .remove:
                return try deleteRevisionOnQueue(expected)
            case .approve:
                guard expected.phase == .unconfirmed else {
                    throw KeyedStorageError.invalidTransition
                }
                return try promoteRevisionOnQueue(expected, from: .unconfirmed, to: .approved)
            case .trafficOK:
                guard expected.phase == .approved else {
                    throw KeyedStorageError.invalidTransition
                }
                return try promoteRevisionOnQueue(expected, from: .approved, to: .confirmed)
            }
        }
    }

    public func proof(_ expected: Snapshot) throws -> KeyedProof {
        guard expected.phase == .approved || expected.phase == .confirmed else {
            throw KeyedStorageError.invalidTransition
        }
        let proof: KeyedProof = try coordinator.queue.sync {
            try coordinator.readGate { gate in
                if gate.attempt != nil { throw KeyedStorageError.occupied }
                if gate.fenced.contains(expected.revision) || gate.discarding.contains(expected.revision) {
                    throw KeyedStorageError.fenced
                }
                if let cached = gate.cached {
                    guard case .keyed(let snap) = cached, snap == expected else {
                        throw KeyedStorageError.staleRevision
                    }
                }
            }
            guard var raw = try backing.loadRaw() else {
                coordinator.withGate { $0.cached = .vacant }
                throw KeyedStorageError.staleRevision
            }
            defer { wipeDataInPlace(&raw) }
            switch KeyedSlotEnvelope.classifyRaw(raw) {
            case .spl2(let record, let binding):
                let snap = Self.snapshot(from: record, binding: binding)
                coordinator.withGate { $0.cached = .keyed(snap) }
                guard snap == expected else {
                    throw KeyedStorageError.staleRevision
                }
                return KeyedProof(
                    binding: binding,
                    deviceKey: WipedBytes(copying: record.device.deviceKey),
                    relayBundle: record.device.relayBundle.map(WipedBytes.init(copying:))
                )
            case .legacy:
                coordinator.withGate { $0.cached = .legacy }
                throw KeyedStorageError.staleRevision
            case .corrupt:
                coordinator.withGate { $0.cached = nil }
                throw KeyedStorageError.corruptRecord
            }
        }
        guard isRouteAccepted(proof.binding, bundle: proof.relayBundle) else {
            proof.wipe()
            throw KeyedStorageError.unavailable
        }
        return proof
    }

    public func comparison(_ expected: Snapshot) throws -> MarkRenderSpec {
        guard expected.phase != .vacant else {
            throw KeyedStorageError.invalidTransition
        }
        let binding: KeyedBinding = try coordinator.queue.sync {
            let current = try currentOnQueue()
            guard current == expected, let binding = current.binding else {
                throw KeyedStorageError.staleRevision
            }
            guard isRevisionActive(expected) else {
                throw KeyedStorageError.staleRevision
            }
            return binding
        }
        var packed = Data()
        packed.reserveCapacity(36 + 32 + 6 + binding.ca.count + binding.leaf.count + binding.spki.count)
        packed.append(contentsOf: binding.jid.utf8)
        packed.append(binding.cid)
        appendBE16(&packed, binding.ca)
        appendBE16(&packed, binding.leaf)
        appendBE16(&packed, binding.spki)

        let raw: SplBytes = packed.withUnsafeBytes { buf in
            solstone_comparison(buf.baseAddress?.assumingMemoryBound(to: UInt8.self), buf.count)
        }
        let spec: MarkRenderSpec
        do {
            spec = try SPLFFI.decodeAndFree(raw, as: MarkRenderSpec.self)
        } catch {
            throw KeyedStorageError.corruptRecord
        }
        guard isRevisionActive(expected) else {
            throw KeyedStorageError.staleRevision
        }
        return spec
    }

    public static func storedPairingProjection(from snapshot: Snapshot) -> StoredPairing? {
        guard let binding = snapshot.binding, let phase = snapshot.pairingPhase else {
            return nil
        }
        let localEndpoints: [LocalEndpoint]
        let relayEndpoint: String
        let isRelay: Bool
        switch binding.path {
        case .direct(let addresses, let port):
            localEndpoints = addresses.map { LocalEndpoint(host: $0, port: Int(port), scope: "") }
            relayEndpoint = ""
            isRelay = false
        case .relay(let origin):
            localEndpoints = []
            relayEndpoint = origin
            isRelay = true
        }
        return StoredPairing(
            instanceID: binding.jid,
            homeLabel: snapshot.label,
            relayEndpoint: relayEndpoint,
            fingerprint: CertChain.hex(binding.cid),
            clientCertPEM: CertChain.encodePEM(label: "CERTIFICATE", der: binding.leaf),
            clientKeyPEM: "",
            caChainPEM: CertChain.encodePEM(label: "CERTIFICATE", der: binding.ca),
            relayEnrollment: .unavailable,
            localEndpoints: localEndpoints,
            pairedAt: Date(timeIntervalSince1970: TimeInterval(snapshot.pairedAt)),
            keyed: KeyedPairingInfo(
                handle: binding.handle,
                revision: snapshot.revision,
                phase: phase,
                isRelay: isRelay
            )
        )
    }

    public static func sanitizeLabel(_ raw: String) -> String {
        let strippedScalars = raw.unicodeScalars.filter { $0.properties.generalCategory != .control }
        var cleaned = ""
        cleaned.unicodeScalars.append(contentsOf: strippedScalars)
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "Mac" }
        var out = ""
        var byteCount = 0
        for scalar in cleaned.unicodeScalars {
            let len = scalar.utf8.count
            if byteCount + len > 256 { break }
            out.unicodeScalars.append(scalar)
            byteCount += len
        }
        out = out.trimmingCharacters(in: .whitespacesAndNewlines)
        return out.isEmpty ? "Mac" : out
    }

    #if DEBUG || SOLSTONE_TEST_SUPPORT
    /// Encodes a `KeyedDevice` as an `{"spl2":...}` Keychain envelope for unit tests.
    public static func encodeEnvelopeForTesting(
        device: KeyedDevice,
        phase: KeyedPairingPhase = .unconfirmed,
        revision: UUID = UUID(),
        pairedAt: UInt64 = 1_700_000_000,
        label: String = "Test Mac"
    ) throws -> Data {
        let record = KeyedRecord(
            version: KeyedSlotEnvelope.currentVersion,
            revision: revision,
            phase: phase,
            pairedAt: pairedAt,
            label: sanitizeLabel(label),
            device: device
        )
        return try KeyedSlotEnvelope.encode(record)
    }
    #endif

    // MARK: - Queue-confined helpers

    private func currentOnQueue() throws -> Snapshot {
        if let cached = coordinator.readGate(\.cached) {
            switch cached {
            case .vacant:
                return .vacant
            case .legacy:
                throw KeyedStorageError.legacyPresent
            case .keyed(let snap):
                let blocked = coordinator.readGate {
                    $0.fenced.contains(snap.revision) || $0.discarding.contains(snap.revision)
                }
                if blocked { throw KeyedStorageError.fenced }
                return snap
            }
        }
        guard var raw = try backing.loadRaw() else {
            coordinator.withGate { $0.cached = .vacant }
            return .vacant
        }
        defer { wipeDataInPlace(&raw) }
        switch KeyedSlotEnvelope.classifyRaw(raw) {
        case .spl2(let record, let binding):
            let blocked = coordinator.readGate {
                $0.fenced.contains(record.revision) || $0.discarding.contains(record.revision)
            }
            if blocked {
                coordinator.withGate { $0.cached = nil }
                throw KeyedStorageError.fenced
            }
            let snap = Self.snapshot(from: record, binding: binding)
            coordinator.withGate { $0.cached = .keyed(snap) }
            return snap
        case .legacy:
            coordinator.withGate { $0.cached = .legacy }
            throw KeyedStorageError.legacyPresent
        case .corrupt:
            coordinator.withGate { $0.cached = nil }
            throw KeyedStorageError.corruptRecord
        }
    }

    private func ensureCachedForWriteOnQueue() throws -> CachedSlot {
        if let cached = coordinator.readGate(\.cached) {
            return cached
        }
        guard var raw = try backing.loadRaw() else {
            coordinator.withGate { $0.cached = .vacant }
            return .vacant
        }
        defer { wipeDataInPlace(&raw) }
        switch KeyedSlotEnvelope.classifyRaw(raw) {
        case .spl2(let record, let binding):
            let snap = Self.snapshot(from: record, binding: binding)
            coordinator.withGate { $0.cached = .keyed(snap) }
            return .keyed(snap)
        case .legacy:
            coordinator.withGate { $0.cached = .legacy }
            return .legacy
        case .corrupt:
            coordinator.withGate { $0.cached = nil }
            throw KeyedStorageError.corruptRecord
        }
    }

    private func deleteRevisionOnQueue(_ expected: Snapshot) throws -> Snapshot {
        if coordinator.readGate(\.cached) == nil {
            let loaded = try currentOnQueue()
            guard loaded == expected else {
                throw KeyedStorageError.staleRevision
            }
        }
        let targetHandle = expected.binding?.handle
        coordinator.withGate { gate in
            gate.fenced.insert(expected.revision)
            if let targetHandle {
                gate.fencedHandles.insert(targetHandle)
            }
        }
        do {
            try backing.delete()
            coordinator.withGate { gate in
                gate.fenced.remove(expected.revision)
                gate.discarding.remove(expected.revision)
                if let targetHandle {
                    gate.fencedHandles.remove(targetHandle)
                }
                gate.cached = .vacant
            }
            return .vacant
        } catch {
            coordinator.withGate { $0.cached = nil }
            throw KeyedStorageError.backingFailed
        }
    }

    private func promoteRevisionOnQueue(
        _ expected: Snapshot,
        from requiredPhase: KeyedPairingPhase,
        to nextPhase: KeyedPairingPhase
    ) throws -> Snapshot {
        guard var raw = try backing.loadRaw() else {
            coordinator.withGate { $0.cached = .vacant }
            throw KeyedStorageError.staleRevision
        }
        defer { wipeDataInPlace(&raw) }
        let record: KeyedRecord
        let binding: KeyedBinding
        switch KeyedSlotEnvelope.classifyRaw(raw) {
        case .spl2(let rec, let bind):
            record = rec
            binding = bind
        case .legacy:
            coordinator.withGate { $0.cached = .legacy }
            throw KeyedStorageError.staleRevision
        case .corrupt:
            coordinator.withGate { $0.cached = nil }
            throw KeyedStorageError.corruptRecord
        }
        guard record.revision == expected.revision, record.phase == requiredPhase else {
            let current = Self.snapshot(from: record, binding: binding)
            coordinator.withGate { $0.cached = .keyed(current) }
            throw KeyedStorageError.staleRevision
        }
        let updated = KeyedRecord(
            version: KeyedSlotEnvelope.currentVersion,
            revision: Self.freshRevision(),
            phase: nextPhase,
            pairedAt: record.pairedAt,
            label: record.label,
            device: record.device
        )
        var encoded = try KeyedSlotEnvelope.encode(updated)
        defer { wipeDataInPlace(&encoded) }
        do {
            try backing.saveRaw(encoded)
        } catch {
            coordinator.withGate { $0.cached = nil }
            throw KeyedStorageError.backingFailed
        }
        let next = Self.snapshot(from: updated, binding: binding)
        coordinator.withGate { $0.cached = .keyed(next) }
        return next
    }

    private static func snapshot(from record: KeyedRecord, binding: KeyedBinding) -> Snapshot {
        let phase: Phase
        switch record.phase {
        case .unconfirmed: phase = .unconfirmed
        case .approved: phase = .approved
        case .confirmed: phase = .confirmed
        }
        return Snapshot(
            revision: record.revision,
            phase: phase,
            pairedAt: record.pairedAt,
            label: record.label,
            binding: binding
        )
    }

    private static func freshRevision() -> UUID {
        while true {
            let candidate = UUID()
            if candidate != emptyRevision {
                return candidate
            }
        }
    }
}

private final class EnrollSaveContext {
    let slot: KeyedPairingSlot
    let attemptID: UUID
    let label: String
    let expectedJID: String?
    let expectedCAFingerprint: String?
    let cancelled: @Sendable () -> Bool
    var invoked = false
    var staged: KeyedPairingSlot.Snapshot?
    var failure: KeyedStorageError?

    init(
        slot: KeyedPairingSlot,
        attemptID: UUID,
        label: String,
        expectedJID: String?,
        expectedCAFingerprint: String?,
        cancelled: @escaping @Sendable () -> Bool
    ) {
        self.slot = slot
        self.attemptID = attemptID
        self.label = label
        self.expectedJID = expectedJID
        self.expectedCAFingerprint = expectedCAFingerprint
        self.cancelled = cancelled
    }
}

private func enrollSaveTrampoline(_ rawContext: UnsafeMutableRawPointer?, _ rawStage: UnsafePointer<SolstoneStage>?) -> Int32 {
    guard let rawContext, let rawStage else { return 0 }
    let context = Unmanaged<EnrollSaveContext>.fromOpaque(rawContext).takeUnretainedValue()
    return context.slot.handleEnrollStage(context, stage: rawStage.pointee) ? 1 : 0
}

private func copySpan(_ span: SolstoneSpan) -> Data {
    guard let ptr = span.ptr, span.len > 0 else { return Data() }
    return Data(bytes: ptr, count: span.len)
}

private func appendBE16(_ out: inout Data, _ bytes: Data) {
    var len = UInt16(bytes.count).bigEndian
    withUnsafeBytes(of: &len) { out.append(contentsOf: $0) }
    out.append(bytes)
}

func isCanonicalJID(_ value: String) -> Bool {
    let utf8 = Array(value.utf8)
    guard utf8.count == 36 else { return false }
    for (idx, byte) in utf8.enumerated() {
        switch idx {
        case 8, 13, 18, 23:
            if byte != UInt8(ascii: "-") { return false }
        default:
            let isDigit = (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
            let isLowerHex = (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(byte)
            if !isDigit && !isLowerHex { return false }
        }
    }
    return true
}

private func isValidDirectIPv4(_ host: String) -> Bool {
    guard !host.isEmpty, host.utf8.count <= 15 else { return false }
    var addr = in_addr()
    guard host.withCString({ inet_pton(AF_INET, $0, &addr) }) == 1 else { return false }
    let value = UInt32(bigEndian: addr.s_addr)
    let first = (value >> 24) & 0xff
    guard first != 0, first < 224 else { return false }
    let canonical = "\(first).\((value >> 16) & 0xff).\((value >> 8) & 0xff).\(value & 0xff)"
    return canonical == host
}

private func isCanonicalRelayOrigin(_ origin: String) -> Bool {
    guard !origin.isEmpty,
          origin.utf8.count <= 255,
          origin.hasPrefix("https://"),
          !origin.hasSuffix("/"),
          let url = URL(string: origin),
          let canonical = try? RelayEndpoint.canonicalHTTPSOriginString(from: url) else {
        return false
    }
    return canonical == origin
}
