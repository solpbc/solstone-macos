// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import os
import Security
@testable import SolstoneSPL
import Testing
@testable import solstone

@Suite("SolstoneSPL Keychain Compatibility & Refusal Ledger")
struct SolstoneSPLKeychainCompatibilityTests {
    private func fixtureData(_ name: String) throws -> Data {
        let fixturesDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
        return try Data(contentsOf: fixturesDir.appendingPathComponent(name))
    }

    @Test func decodesPreMigration2097GoldenStoredPairingFixture() throws {
        let data = try fixtureData("legacy-stored-pairing-2.0.97.json")
        let decoded = try SPLKeychainStore.decode(data)

        #expect(decoded.instanceID == "inst-fixture-2097-01")
        #expect(decoded.homeLabel == "oak-river-lantern")
        #expect(decoded.relayEndpoint == "https://link.solstone.app")
        #expect(decoded.localEndpoints == [
            LocalEndpoint(host: "192.168.1.42", port: 7657, scope: "lan"),
            LocalEndpoint(host: "127.0.0.1", port: 7657, scope: "loopback"),
        ])
        if case .enrolled(let token, let expiresAt) = decoded.relayEnrollment {
            #expect(token.hasPrefix("eyJhbGciOiJFZERTQSJ9."))
            #expect(expiresAt == "2026-01-05T10:13:20Z")
        } else {
            Issue.record("expected .enrolled relayEnrollment")
        }
        #expect(decoded.pairedAt == Date(timeIntervalSince1970: 1_765_000_000))

        // Re-encoding preserves canonical "ip" localEndpoint key and ISO-8601 date.
        let reencoded = try SPLKeychainStore.encode(decoded)
        let reencodedText = String(decoding: reencoded, as: UTF8.self)
        #expect(reencodedText.contains("\"ip\":\"192.168.1.42\""))
        #expect(try SPLKeychainStore.decode(reencoded) == decoded)
    }

    @Test func decodesLegacyHostKeyAndLegacyTopLevelDeviceTokenFallback() throws {
        let legacyJSON = """
        {
          "instanceID": "inst-legacy-host",
          "homeLabel": "birch-harbor",
          "relayEndpoint": "https://link.solstone.app",
          "fingerprint": "sha256:abcd",
          "clientCertPEM": "CERT",
          "clientKeyPEM": "KEY",
          "caChainPEM": "CA",
          "deviceToken": "legacy-top-level-token",
          "localEndpoints": [{"host": "10.0.0.7", "port": 7657, "scope": "lan"}],
          "pairedAt": "2025-12-06T05:46:40Z"
        }
        """
        let decoded = try SPLKeychainStore.decode(Data(legacyJSON.utf8))
        #expect(decoded.localEndpoints == [LocalEndpoint(host: "10.0.0.7", port: 7657, scope: "lan")])
        #expect(decoded.relayEnrollment == .enrolled(deviceToken: "legacy-top-level-token", expiresAt: nil))
    }

    @Test func decodesPreMigration2097GoldenRefusalRecordFixtureWithFractionalSeconds() throws {
        let data = try fixtureData("legacy-refusal-record-2.0.97.json")
        let decoded = try SPLKeychainRefusalStore.decode(data)
        #expect(decoded.refusals == 4)
        #expect(decoded.stop == nil)
        let counted = try #require(decoded.lastCountedAt)
        #expect(abs(counted.timeIntervalSince1970 - 1_765_000_123.456789) < 0.0001)
    }

    @Test func productionPolicySecItemDictionariesMatchDataProtectionContract() {
        let policy = SPLPairingKeychain.productionPolicy
        #expect(policy.service == "app.solstone.observer.spl")
        #expect(policy.account == "spl-pairing-bundle")
        #expect(policy.accessGroup == "7QCG8V4M6H.app.solstone.observer.spl")
        #expect(policy.useDataProtectionKeychain == true)
        #expect(policy.accessibility == .afterFirstUnlockThisDeviceOnly)

        let base = policy.baseQuery()
        #expect(base[kSecClass as String] as? String == (kSecClassGenericPassword as String))
        #expect(base[kSecAttrService as String] as? String == "app.solstone.observer.spl")
        #expect(base[kSecAttrAccount as String] as? String == "spl-pairing-bundle")
        #expect(base[kSecAttrAccessGroup as String] as? String == "7QCG8V4M6H.app.solstone.observer.spl")
        #expect((base[kSecAttrSynchronizable as String] as? Bool) == false)
        #expect((base[kSecUseDataProtectionKeychain as String] as? Bool) == true)

        let add = policy.addAttributes(data: Data([1, 2, 3]))
        #expect((add[kSecAttrAccessible as String] as? String) == (kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String))

        let update = policy.updateAttributes(data: Data([1, 2, 3]))
        #expect(update[kSecClass as String] == nil)
        #expect(update[kSecAttrService as String] == nil)
        #expect(update[kSecAttrAccount as String] == nil)
        #expect((update[kSecAttrAccessible as String] as? String) == (kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String))

        let refusalPolicy = SPLPairingKeychain.refusalStore.recordPolicy(credential: "abc123")
        #expect(refusalPolicy.service == "app.solstone.observer.spl")
        #expect(refusalPolicy.account == "spl-handshake-refusals.abc123")
        #expect(refusalPolicy.accessGroup == "7QCG8V4M6H.app.solstone.observer.spl")
        #expect(refusalPolicy.useDataProtectionKeychain == true)
        #expect(refusalPolicy.accessibility == .afterFirstUnlockThisDeviceOnly)
    }

    @Test func ephemeralKeychainLiveCRUDRoundTripAndDelete() throws {
        // Unsigned swift test exercises SecItem CRUD against run-ci.sh's ephemeral keychain
        // with useDataProtectionKeychain: false (Data Protection entitlement runs on signed bundle).
        let uniqueService = "app.solstone.test.spl.\(UUID().uuidString)"
        let policy = KeychainPolicy(
            service: uniqueService,
            account: "spl-pairing-bundle",
            accessGroup: nil,
            useDataProtectionKeychain: false,
            accessibility: .afterFirstUnlockThisDeviceOnly
        )
        let store = SPLKeychainStore(policy: policy)
        defer { try? store.delete() }

        #expect(try store.load() == nil)
        let sample = try SPLKeychainStore.decode(try fixtureData("legacy-stored-pairing-2.0.97.json"))
        try store.save(sample)
        #expect(try store.load() == sample)

        // Update existing item (errSecDuplicateItem -> SecItemUpdate path)
        let updated = StoredPairing(
            instanceID: sample.instanceID,
            homeLabel: "updated-home",
            relayEndpoint: sample.relayEndpoint,
            fingerprint: sample.fingerprint,
            clientCertPEM: sample.clientCertPEM,
            clientKeyPEM: sample.clientKeyPEM,
            caChainPEM: sample.caChainPEM,
            relayEnrollment: .unavailable,
            localEndpoints: sample.localEndpoints,
            pairedAt: sample.pairedAt
        )
        try store.save(updated)
        #expect(try store.load() == updated)

        try store.delete()
        #expect(try store.load() == nil)
    }

    @Test func lockedKeychainRefusalReplayAndImmediateSeventhSpacedRefusalStop() async throws {
        final class ToggleLockRefusalStore: HandshakeRefusalStore, @unchecked Sendable {
            private let lock = NSLock()
            var isLocked = false
            var records: [String: HandshakeRefusalRecord] = [:]

            func loadRefusalRecord(credential: String) throws -> HandshakeRefusalRecord? {
                try lock.withLock {
                    if isLocked { throw HandshakeRefusalStoreError.loadFailed(status: errSecInteractionNotAllowed) }
                    return records[credential]
                }
            }

            func saveRefusalRecord(_ record: HandshakeRefusalRecord, credential: String) throws {
                try lock.withLock {
                    if isLocked { throw HandshakeRefusalStoreError.saveFailed(status: errSecInteractionNotAllowed) }
                    records[credential] = record
                }
            }
        }

        let store = ToggleLockRefusalStore()
        let baseWall = Date(timeIntervalSince1970: 1_765_000_000)
        // Seed 5 persisted spaced refusals before lock.
        try store.saveRefusalRecord(
            HandshakeRefusalRecord(refusals: 5, lastCountedAt: baseWall, stop: nil),
            credential: "cred-1"
        )

        let wallOffset = OSAllocatedUnfairLock(initialState: TimeInterval(301))
        let monoBase = ContinuousClock.now
        let ledger = HandshakeRefusalLedger(
            credential: "cred-1",
            store: store,
            clock: .init(
                wall: { baseWall.addingTimeInterval(wallOffset.withLock { $0 }) },
                monotonic: { monoBase.advanced(by: .seconds(Int64(wallOffset.withLock { $0 }))) }
            )
        )

        // Negative twin: lock keychain, record refusal #6 -> must NOT clobber store, queues pending event.
        store.isLocked = true
        let stopWhileLocked = await ledger.record(.refused)
        #expect(stopWhileLocked == nil)
        store.isLocked = false
        #expect(try store.loadRefusalRecord(credential: "cred-1")?.refusals == 5)

        // Positive twin: unlock keychain and advance spacing by another 301 s; record refusal #7
        // (simulating e.g. requestUpgrade() receiving TlsRefused when Rust's tracker is at count 1).
        // Queued #6 + new #7 replay onto persisted 5 -> count 7 -> immediate .refusalsExhausted!
        wallOffset.withLock { $0 = 602 }
        let stopOnSeventh = await ledger.record(.refused)
        #expect(stopOnSeventh == .refusalsExhausted)
        let persisted = try #require(try store.loadRefusalRecord(credential: "cred-1"))
        #expect(persisted.refusals == 7)
        #expect(persisted.stop == .refusalsExhausted)

        // Immediate accessDenied (49) latches even while keychain is locked.
        store.isLocked = true
        let lockedLedger = HandshakeRefusalLedger(credential: "cred-2", store: store)
        let stop49 = await lockedLedger.record(.accessDenied)
        #expect(stop49 == .accessDenied)
        #expect(await lockedLedger.stop() == .accessDenied)
    }
}
