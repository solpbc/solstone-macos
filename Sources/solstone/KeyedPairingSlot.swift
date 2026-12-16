// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CryptoKit
import Foundation
import Darwin
import LocalAuthentication
import Security
import SolstoneSPL
import os

enum KeyedPath: Codable, Equatable, Sendable {
    case direct([String], UInt16)
    case relay(String)
}

// Public identity only. No bearer or device key.
struct KeyedBinding: Codable, Equatable, Sendable {
    let jid: String
    let handle: Data
    let cid: Data
    let ca: Data
    let path: KeyedPath

    func validate() throws {
        guard UUID(uuidString: self.jid)?.uuidString.lowercased() == self.jid,
              self.handle.count == 16, self.cid.count == 32, !self.ca.isEmpty
        else { throw KeyedStorageError.unavailable }
        switch self.path {
        case .direct(let addresses, let port):
            guard (1...4).contains(addresses.count), !addresses.contains(""), port > 0 else {
                throw KeyedStorageError.unavailable
            }
        case .relay(let origin):
            guard origin.hasPrefix("https://") else { throw KeyedStorageError.unavailable }
        }
    }
}

// Only verified issuance supplies these values. Revalidate the public identity
// and the exact route in the shared client before comparison or dialing.
struct KeyedDevice: Codable, Sendable, CustomReflectable {
    let binding: KeyedBinding
    let leaf: Data
    let spki: Data
    let privateKey: Data
    let deviceKey: Data
    let relayBundle: Data?

    var customMirror: Mirror { Mirror(self, children: [:]) }

    var usableRoute: Bool {
        switch binding.path {
        case .direct: return relayBundle == nil
        case .relay(let origin):
            guard let relayBundle else { return false }
            return KeyedRelayRoute.accepts(ca: binding.ca, jid: binding.jid, origin: origin,
                                           bundle: relayBundle, now: UInt64(exactly: Date().timeIntervalSince1970.rounded(.down)) ?? .max)
        }
    }

    func validate() throws {
        try self.binding.validate()
        guard self.deviceKey.count == 32, !self.leaf.isEmpty, !self.spki.isEmpty, !self.privateKey.isEmpty,
              Data(SHA256.hash(data: self.leaf)) == self.binding.cid
        else { throw KeyedStorageError.unavailable }
        switch self.binding.path {
        case .direct: guard self.relayBundle == nil else { throw KeyedStorageError.unavailable }
        case .relay: guard self.relayBundle?.isEmpty == false else { throw KeyedStorageError.unavailable }
        }
    }
}

enum KeyedStorageError: Error { case unavailable }

protocol KeyedItem: Sendable {
    func read() throws -> Data?
    func write(_ bytes: Data, creating: Bool) throws
}

struct PrivateKeyedItem: KeyedItem {
    var query: [String: Any] {
        let context = LAContext()
        context.interactionNotAllowed = true
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "app.solstone.observer.spl2",
            kSecAttrAccount as String: "device",
            kSecAttrAccessGroup as String: SPLPairingKeychain.accessGroup,
            kSecAttrSynchronizable as String: false,
            kSecUseDataProtectionKeychain as String: true,
            kSecUseAuthenticationContext as String: context,
        ]
    }

    func read() throws -> Data? {
        var match = query
        match[kSecMatchLimit as String] = kSecMatchLimitOne
        match[kSecReturnData as String] = true
        match[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(match as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let row = result as? [String: Any] else {
            throw KeyedStorageError.unavailable
        }
        return try checked(row)
    }

    func checked(_ row: [String: Any]) throws -> Data {
        guard row[kSecAttrAccessible as String] as? String == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String,
              row[kSecAttrAccessGroup as String] as? String == SPLPairingKeychain.accessGroup,
              let data = row[kSecValueData as String] as? Data
        else { throw KeyedStorageError.unavailable }
        return data
    }

    func write(_ bytes: Data, creating: Bool) throws {
        let attributes: [String: Any] = [
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: bytes,
        ]
        let status: OSStatus
        if creating {
            status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        } else {
            status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        }
        guard status == errSecSuccess else { throw KeyedStorageError.unavailable }
    }
}

struct KeyedPairingSlot: Sendable {
    enum Phase: String, Codable, Sendable { case vacant, unconfirmed, approved, confirmed }
    enum Action { case approve, mismatch, abandon, trafficOK, revoked }
    struct Snapshot: Sendable, Equatable, CustomReflectable {
        let phase: Phase
        fileprivate let revision: UUID
        var customMirror: Mirror { Mirror(self, children: [:]) }
        let binding: KeyedBinding?
        var jid: String? { binding?.jid }
        var cid: Data? { binding?.cid }
        var ca: Data? { binding?.ca }
        let leaf: Data?
        let spki: Data?
    }

    private struct Local: Codable, Sendable {
        let revision: UUID
        let phase: Phase
        let device: KeyedDevice?

        var snapshot: Snapshot {
            Snapshot(phase: phase, revision: revision, binding: device?.binding, leaf: device?.leaf, spki: device?.spki)
        }
    }

    private let item: any KeyedItem
    private let lockURL: URL?
    private static let guardLock = OSAllocatedUnfairLock(initialState: Set<UUID>())

    init(item: any KeyedItem = PrivateKeyedItem(),
         lockURL: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Solstone/spl2.lock")) {
        self.item = item
        self.lockURL = lockURL
    }

    private func publish(_ phase: Phase, _ device: KeyedDevice?, creating: Bool = false, revision: UUID = UUID()) throws -> Local {
        let local = Local(revision: revision, phase: phase, device: device)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        var data = try encoder.encode(local)
        defer { data.resetBytes(in: data.indices) }
        guard data.count <= 1024 * 1024 else { throw KeyedStorageError.unavailable }
        try item.write(data, creating: creating)
        guard try item.read() == data else { throw KeyedStorageError.unavailable }
        return local
    }

    private func load() throws -> Local {
        guard var data = try item.read() else { return try publish(.vacant, nil, creating: true) }
        defer { data.resetBytes(in: data.indices) }
        guard data.count <= 1024 * 1024 else { throw KeyedStorageError.unavailable }
        let local = try PropertyListDecoder().decode(Local.self, from: data)
        guard (local.phase == .vacant) == (local.device == nil) else { throw KeyedStorageError.unavailable }
        try local.device?.validate()
        return local
    }

    private func reserve() throws -> Int32 {
        guard case .acquired(let fd) = AppInstanceLock.acquire(at: lockURL?.appendingPathExtension("setup")) else {
            throw KeyedStorageError.unavailable
        }
        return fd
    }

    // Always acquire a dedicated lock, including when startup could not take app.lock.
    private func guarded<T: Sendable>(
        _ expected: Snapshot? = nil, retiring: Bool = false, reserved: Bool = false,
        _ body: @Sendable (Local) throws -> T
    ) throws -> T {
        do {
            return try Self.guardLock.withLock { fenced in
                if retiring, let expected { fenced.insert(expected.revision) }
                let setup = reserved ? nil : try reserve()
                defer { if let setup { close(setup) } }
                guard case .acquired(let descriptor) = AppInstanceLock.acquire(at: lockURL) else {
                    throw KeyedStorageError.unavailable
                }
                defer { close(descriptor) }
                let current = try load()
                if let expected, expected != current.snapshot {
                    if expected.revision != current.revision { fenced.remove(expected.revision) }
                    throw KeyedStorageError.unavailable
                }
                guard retiring || !fenced.contains(current.revision) else { throw KeyedStorageError.unavailable }
                let result = try body(current)
                if retiring { fenced.remove(current.revision) }
                return result
            }
        } catch {
            throw KeyedStorageError.unavailable
        }
    }

    func current() throws -> Snapshot { try guarded { $0.snapshot } }

    #if DEBUG || SOLSTONE_TEST_SUPPORT
    func stage(_ device: KeyedDevice, replacing vacancy: Snapshot) throws -> Snapshot {
        try guarded(vacancy) { current in
            guard current.phase == .vacant else { throw KeyedStorageError.unavailable }
            try device.validate()
            return try publish(.unconfirmed, device).snapshot
        }
    }

    #endif

    private struct Attempt {
        var used = false
        var finished = false
        var saved: Snapshot?
    }

    typealias Save = @Sendable (KeyedDevice) -> Bool

    // One nonblocking process reservation spans the ceremony. Each store
    // operation releases its own lock before control returns to the network.
    func issue(
        replacing vacancy: Snapshot, cancelled: @escaping @Sendable () -> Bool,
        run: (@escaping Save) -> EnrollmentResult
    ) throws -> Snapshot {
        let setup = try reserve()
        defer { close(setup) }
        guard !cancelled(), vacancy.phase == .vacant else { throw KeyedStorageError.unavailable }
        try guarded(vacancy, reserved: true) { _ in () }
        let revision = UUID()
        let attempt = OSAllocatedUnfairLock(initialState: Attempt())
        let result = run { device in
            attempt.withLock { state in
                guard !state.finished, !state.used, !cancelled() else { return false }
                state.used = true
                do {
                    let staged = try guarded(vacancy, reserved: true) { _ in
                        try device.validate()
                        guard device.usableRoute, !cancelled() else { throw KeyedStorageError.unavailable }
                        return try publish(.unconfirmed, device, revision: revision).snapshot
                    }
                    state.saved = staged
                    return !cancelled()
                } catch { return false }
            }
        }
        let saved = attempt.withLock { state in
            state.finished = true
            return state.saved
        }
        if result == .notAttempted {
            do {
                try guarded(reserved: true) { current in
                    if current.revision == revision && current.phase == .unconfirmed {
                        _ = try publish(.vacant, nil)
                    }
                }
            } catch {
                Self.guardLock.withLock { _ = $0.insert(revision) }
            }
            throw KeyedStorageError.unavailable
        }
        guard let saved, !cancelled() else { throw KeyedStorageError.unavailable }
        return try guarded(saved, reserved: true) { $0.snapshot }
    }

    func enroll(
        link: Data, label: String, replacing vacancy: Snapshot,
        cancelled: @escaping @Sendable () -> Bool
    ) throws -> Snapshot {
        try issue(replacing: vacancy, cancelled: cancelled) { save in
            KeyedEnrollment.enroll(link: link, label: label) { stage in
                let path = stage.origin.map(KeyedPath.relay) ?? .direct(stage.addresses, stage.port)
                let binding = KeyedBinding(jid: stage.jid, handle: stage.handle, cid: stage.cid,
                                           ca: stage.ca, path: path)
                return save(KeyedDevice(binding: binding, leaf: stage.leaf, spki: stage.spki,
                                       privateKey: stage.signingKey, deviceKey: stage.deviceKey,
                                       relayBundle: stage.bundle))
            }
        }
    }

    func comparison(_ expected: Snapshot) throws -> MarkRenderSpec {
        guard expected.phase == .unconfirmed, let binding = expected.binding,
              let leaf = expected.leaf, let spki = expected.spki,
              try current() == expected else { throw KeyedStorageError.unavailable }
        let mark = try KeyedEnrollment.compare(jid: binding.jid, cid: binding.cid, ca: binding.ca,
                                               leaf: leaf, spki: spki)
        guard try current() == expected else { throw KeyedStorageError.unavailable }
        return mark
    }

    func answer(_ matches: Bool, mark: MarkRenderSpec, for expected: Snapshot) throws -> Snapshot {
        guard try comparison(expected) == mark else { throw KeyedStorageError.unavailable }
        return try change(expected, matches ? .approve : .mismatch)
    }

    func change(_ expected: Snapshot, _ action: Action) throws -> Snapshot {
        let next: Phase
        switch (expected.phase, action) {
        case (.unconfirmed, .approve): next = .approved
        case (.approved, .trafficOK): next = .confirmed
        case (.unconfirmed, .mismatch), (.unconfirmed, .abandon), (.approved, .abandon),
             (.approved, .revoked), (.confirmed, .revoked): next = .vacant
        default: throw KeyedStorageError.unavailable
        }
        return try guarded(expected, retiring: next == .vacant) { current in
            guard current.phase == expected.phase else { throw KeyedStorageError.unavailable }
            return try publish(next, next == .vacant ? nil : current.device).snapshot
        }
    }

    // Every restart still needs fresh admission before ordinary traffic.
    func proof(_ expected: Snapshot) throws -> KeyedDevice {
        try guarded(expected) { current in
            guard [.approved, .confirmed].contains(current.phase), let device = current.device else {
                throw KeyedStorageError.unavailable
            }
            return device
        }
    }
}
