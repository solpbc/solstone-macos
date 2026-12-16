// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CryptoKit
import Foundation
import Darwin
import LocalAuthentication
import Security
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
    struct Snapshot: Sendable, CustomReflectable {
        let phase: Phase
        fileprivate let revision: UUID
        var customMirror: Mirror { Mirror(self, children: [:]) }
        let jid: String?
        let cid: Data?
        let ca: Data?
        let leaf: Data?
        let spki: Data?
    }

    private struct Local: Codable, Sendable {
        let revision: UUID
        let phase: Phase
        let device: KeyedDevice?

        var snapshot: Snapshot {
            Snapshot(phase: phase, revision: revision, jid: device?.binding.jid, cid: device?.binding.cid,
                     ca: device?.binding.ca, leaf: device?.leaf, spki: device?.spki)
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

    private func publish(_ phase: Phase, _ device: KeyedDevice?, creating: Bool = false) throws -> Local {
        let local = Local(revision: UUID(), phase: phase, device: device)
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

    // Always acquire a dedicated lock, including when startup could not take app.lock.
    private func guarded<T: Sendable>(
        _ expected: Snapshot? = nil, retiring: Bool = false,
        _ body: @Sendable (Local) throws -> T
    ) throws -> T {
        do {
            return try Self.guardLock.withLock { fenced in
                if retiring, let expected { fenced.insert(expected.revision) }
                guard case .acquired(let descriptor) = AppInstanceLock.acquire(at: lockURL) else {
                    throw KeyedStorageError.unavailable
                }
                defer { close(descriptor) }
                let current = try load()
                if let expected, expected.revision != current.revision {
                    fenced.remove(expected.revision)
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

    func stage(_ device: KeyedDevice, replacing vacancy: Snapshot) throws -> Snapshot {
        try guarded(vacancy) { current in
            guard current.phase == .vacant else { throw KeyedStorageError.unavailable }
            try device.validate()
            return try publish(.unconfirmed, device).snapshot
        }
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
