// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import JournalMarkKit
import os
import SolstoneCore
@testable import SolstoneSPL
import Testing
import WebKit
@testable import solstone

@Suite("Journal web origin", .serialized)
@MainActor
struct JournalWebOriginTests {
    private func makeIsolatedDefaults() -> (suiteName: String, defaults: UserDefaults) {
        let suiteName = "journal-web-origin-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (suiteName, defaults)
    }

    private func makeOriginStore(
        defaults: UserDefaults,
        onCorruptRecord: @escaping @Sendable () -> Void = {}
    ) -> JournalWebOriginStore {
        JournalWebOriginStore(defaults: defaults, onCorruptRecord: onCorruptRecord)
    }

    private func makeMark(word1: String = "amber", word2: String = "cedar") -> JournalMark {
        let icon = JournalMark.Icon(
            name: "leaf",
            color: JournalMark.MarkColor(hex: "#336699", name: "slate"),
            rot: 0,
            svg: "<svg viewBox=\"0 0 1 1\"></svg>"
        )
        return JournalMark(icon1: icon, icon2: icon, words: [word1, word2])
    }

    private func makeCoordinator(
        store: PairingStore,
        credentials: PairingCredentialStore,
        pair: @escaping PairingCoordinator.PairOperation = { _, _, _ in
            throw SessionError.unreachable
        },
        retireOwnCredential: @escaping PairingCoordinator.RetireOwnCredential = { _, _ in true },
        switchAsksMark: @escaping @MainActor @Sendable () -> Bool = { false }
    ) -> PairingCoordinator {
        PairingCoordinator(
            pair: pair,
            clientInfo: SPLClientInfo(userAgent: "solstone-macos/test"),
            keychainStore: store,
            credentialStore: credentials,
            reactivate: {},
            ownerState: { .disconnected },
            clearLastSuccessfulJournalContact: {},
            clearJournalMarkConfirmation: {},
            restartSourcesFirstSetup: {},
            retireOwnCredential: retireOwnCredential,
            endSelfRetirement: {},
            fenceOrdinaryTraffic: { _ in },
            localPort: { nil },
            switchAsksMark: switchAsksMark
        )
    }

    // MARK: - Persistence & Secrecy

    @Test func samePairingPersistsDataStoreIDAndPortAcrossRestartAndNonIdentityUpdates() throws {
        let (suite, defaults) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let baseTime = Date(timeIntervalSince1970: 1_700_000_000.9)
        let truncatedTime = Date(timeIntervalSince1970: 1_700_000_000.0)
        let initial = StoredPairing(
            instanceID: "inst-persist",
            homeLabel: "home",
            relayEndpoint: "https://relay-a.example",
            fingerprint: "fp-persist",
            clientCertPEM: "CERT-SECRET-ALPHA",
            clientKeyPEM: "PRIVATE-KEY-SECRET-ALPHA",
            caChainPEM: testCACertPEM,
            relayEnrollment: .enrolled(deviceToken: "relay-token-secret-1", expiresAt: nil),
            localEndpoints: [LocalEndpoint(host: "10.0.0.2", port: 4000, scope: "lan")],
            pairedAt: baseTime
        )

        let backend = PairingStore(pairing: initial)
        let origins = makeOriginStore(defaults: defaults)
        let credentials = PairingCredentialStore(store: backend, webOriginStore: origins)
        _ = try credentials.load()
        let gen = credentials.pairingGeneration

        let firstID = try #require(credentials.webOriginDataStoreID(for: initial))
        #expect(credentials.recordWebOriginPort(43210, for: initial, expectedGeneration: gen))
        #expect(credentials.preferredWebOriginPort(for: initial, expectedGeneration: gen) == 43210)

        // Relay token refresh preserves dataStoreID and remembered port.
        let gens1 = credentials.currentGenerations()
        let (afterRelay, gens2Access) = try credentials.updateRelayAccess(
            expectedPairingGen: gens1.pairingGeneration,
            expectedAccessGen: gens1.accessMutationGeneration,
            relayOrigin: "https://relay-b.example",
            deviceToken: "relay-token-secret-2",
            expiresAtString: "2030-01-01T00:00:00Z"
        )
        #expect(credentials.webOriginDataStoreID(for: afterRelay) == firstID)
        #expect(credentials.preferredWebOriginPort(for: afterRelay, expectedGeneration: gens1.pairingGeneration) == 43210)

        // Local endpoint update preserves dataStoreID and remembered port.
        let afterEndpoints = try credentials.replaceLocalEndpoints(
            expectedPairingGen: gens1.pairingGeneration,
            endpoints: [LocalEndpoint(host: "192.168.1.42", port: 5000, scope: "lan")]
        )
        #expect(credentials.webOriginDataStoreID(for: afterEndpoints) == firstID)
        #expect(credentials.preferredWebOriginPort(for: afterEndpoints, expectedGeneration: gens1.pairingGeneration) == 43210)

        // Clearing relay access preserves dataStoreID and remembered port.
        let (afterClear, _) = try credentials.clearRelayAccess(
            expectedPairingGen: gens1.pairingGeneration,
            expectedAccessGen: gens2Access
        )
        #expect(credentials.webOriginDataStoreID(for: afterClear) == firstID)
        #expect(credentials.preferredWebOriginPort(for: afterClear, expectedGeneration: gens1.pairingGeneration) == 43210)

        // Simulated restart with whole-second pairedAt precision matching keychain serialization.
        let reloaded = StoredPairing(
            instanceID: afterClear.instanceID,
            homeLabel: afterClear.homeLabel,
            relayEndpoint: afterClear.relayEndpoint,
            fingerprint: afterClear.fingerprint,
            clientCertPEM: afterClear.clientCertPEM,
            clientKeyPEM: afterClear.clientKeyPEM,
            caChainPEM: afterClear.caChainPEM,
            relayEnrollment: afterClear.relayEnrollment,
            localEndpoints: afterClear.localEndpoints,
            pairedAt: truncatedTime
        )
        let freshBackend = PairingStore(pairing: reloaded)
        let freshOrigins = makeOriginStore(defaults: UserDefaults(suiteName: suite)!)
        let freshCredentials = PairingCredentialStore(store: freshBackend, webOriginStore: freshOrigins)
        _ = try freshCredentials.load()
        #expect(freshCredentials.webOriginDataStoreID(for: reloaded) == firstID)
        #expect(freshCredentials.preferredWebOriginPort(for: reloaded, expectedGeneration: freshCredentials.pairingGeneration) == 43210)
        #expect(freshOrigins.pendingRemovals().isEmpty)
    }

    @Test func serializedRecordContainsNoSecretsAndRejectsCorruptOrZeroPortInputs() throws {
        let (suite, defaults) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let corruptCount = OSAllocatedUnfairLock(initialState: 0)
        let origins = makeOriginStore(defaults: defaults) {
            corruptCount.withLock { $0 += 1 }
        }

        // reconcile(activePairingKey:) is a strict no-op when record == nil.
        #expect(origins.reconcile(activePairingKey: "abc") == nil)
        #expect(defaults.object(forKey: JournalWebOriginStore.recordKey) == nil)
        #expect(origins.pendingRemovals().isEmpty)

        let secretPairing = StoredPairing(
            instanceID: "inst-secret",
            homeLabel: "secret-home",
            relayEndpoint: "https://relay.example",
            fingerprint: "fp-secret",
            clientCertPEM: "BEGIN-CERT-SENSITIVE-999",
            clientKeyPEM: "BEGIN-PRIVATE-KEY-SENSITIVE-888",
            caChainPEM: testCACertPEM,
            relayEnrollment: .enrolled(deviceToken: "DEVICE-TOKEN-SENSITIVE-777", expiresAt: nil),
            localEndpoints: [],
            pairedAt: Date(timeIntervalSince1970: 100)
        )

        // Port 0 is rejected on write.
        #expect(origins.recordPort(0, for: secretPairing) == nil)
        #expect(origins.currentRecord() == nil)

        #expect(origins.recordPort(54321, for: secretPairing) == nil)
        let rawData = try #require(defaults.data(forKey: JournalWebOriginStore.recordKey))
        let rawText = try #require(String(data: rawData, encoding: .utf8))
        #expect(!rawText.contains("BEGIN-CERT-SENSITIVE-999"))
        #expect(!rawText.contains("BEGIN-PRIVATE-KEY-SENSITIVE-888"))
        #expect(!rawText.contains("DEVICE-TOKEN-SENSITIVE-777"))
        #expect(!rawText.contains("CERTIFICATE"))
        #expect(!rawText.contains("spl_loopback"))

        let jsonObject = try #require(try JSONSerialization.jsonObject(with: rawData) as? [String: Any])
        #expect(Set(jsonObject.keys) == Set(["pairingKey", "dataStoreID", "port"]))
        let pairingKey = try #require(jsonObject["pairingKey"] as? String)
        #expect(pairingKey.count == 64)
        #expect(pairingKey.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) })
        #expect((jsonObject["port"] as? Int) == 54321)

        // Port 0 persisted externally is normalized to nil on read.
        let zeroPortRecord = JournalWebOriginStore.Record(
            pairingKey: pairingKey,
            dataStoreID: UUID(),
            port: 0
        )
        defaults.set(try JSONEncoder().encode(zeroPortRecord), forKey: JournalWebOriginStore.recordKey)
        #expect(origins.preferredPort(for: secretPairing) == nil)
        #expect(origins.currentRecord()?.port == nil)

        // Corrupt JSON triggers notice callback and returns nil.
        defaults.set(Data("{not-json".utf8), forKey: JournalWebOriginStore.recordKey)
        #expect(origins.currentRecord() == nil)
        #expect(corruptCount.withLock { $0 } == 1)

        // Empty pairingKey triggers notice callback and returns nil.
        let emptyKey = JournalWebOriginStore.Record(pairingKey: "", dataStoreID: UUID(), port: 8080)
        defaults.set(try JSONEncoder().encode(emptyKey), forKey: JournalWebOriginStore.recordKey)
        #expect(origins.currentRecord() == nil)
        #expect(corruptCount.withLock { $0 } == 2)

        // Malformed and duplicate UUID strings in pendingRemoval are ignored cleanly.
        let validA = UUID()
        let validB = UUID()
        defaults.set(["not-a-uuid", validA.uuidString, validA.uuidString, "", validB.uuidString], forKey: JournalWebOriginStore.pendingRemovalKey)
        #expect(origins.pendingRemovals() == [validA, validB])
        origins.markRemoved(validA)
        #expect(origins.pendingRemovals() == [validB])
        origins.markRemoved(validB)
        #expect(defaults.object(forKey: JournalWebOriginStore.pendingRemovalKey) == nil)
    }

    // MARK: - Pairing Transitions & Preservation

    @Test func everyPairingTransitionClearsPortAndQueuesPriorDataStoreID() async throws {
        let (suite, defaults) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let origins = makeOriginStore(defaults: defaults)
        let drainCount = OSAllocatedUnfairLock(initialState: 0)
        let notifyDrain: @Sendable () -> Void = { drainCount.withLock { $0 += 1 } }

        func seedActive(_ p: StoredPairing, port: UInt16) throws -> (PairingStore, PairingCredentialStore, UUID) {
            let store = PairingStore(pairing: p)
            let creds = PairingCredentialStore(store: store, webOriginStore: origins, onOriginPendingDrain: notifyDrain)
            _ = try creds.load()
            let id = try #require(creds.webOriginDataStoreID(for: p))
            #expect(creds.recordWebOriginPort(port, for: p, expectedGeneration: creds.pairingGeneration))
            return (store, creds, id)
        }

        // 1. Normal unpair()
        let p1 = pairing(instanceID: "inst-1", clientCertPEM: "cert-1", fingerprint: "fp-1")
        let (s1, c1, id1) = try seedActive(p1, port: 41001)
        let coord1 = makeCoordinator(store: s1, credentials: c1)
        _ = await coord1.unpair()
        #expect(origins.currentRecord() == nil)
        #expect(origins.pendingRemovals().contains(id1))
        origins.markRemoved(id1)

        // 2. Unreadable-credential unpair() calling direct delete()
        let p2 = pairing(instanceID: "inst-2", clientCertPEM: "cert-2", fingerprint: "fp-2")
        let (_, _, id2) = try seedActive(p2, port: 41002)
        let unreadableStore = PairingStore(pairing: p2, loadError: SPLKeychainError.loadFailed(status: -25308))
        let unreadableCreds = PairingCredentialStore(store: unreadableStore, webOriginStore: origins, onOriginPendingDrain: notifyDrain)
        let unreadableCoord = makeCoordinator(store: unreadableStore, credentials: unreadableCreds)
        _ = await unreadableCoord.unpair()
        #expect(origins.currentRecord() == nil)
        #expect(origins.pendingRemovals().contains(id2))
        origins.markRemoved(id2)

        // 3. Mid-unpair: beginInvalidation succeeds, delete(after:) throws -> already queued
        let p3 = pairing(instanceID: "inst-3", clientCertPEM: "cert-3", fingerprint: "fp-3")
        let (s3, c3, id3) = try seedActive(p3, port: 41003)
        s3.setDeleteError(SPLKeychainError.deleteFailed(status: -50))
        let coord3 = makeCoordinator(store: s3, credentials: c3)
        _ = await coord3.unpair()
        #expect(origins.currentRecord() == nil)
        #expect(origins.pendingRemovals().contains(id3))
        origins.markRemoved(id3)

        // 4. Direct re-pair with new credential to the SAME instanceID (.alreadyConnected)
        let p4Old = pairing(instanceID: "inst-same", caChainPEM: testCACertPEM, clientCertPEM: "cert-old", fingerprint: "fp-old")
        let p4New = pairing(instanceID: "inst-same", caChainPEM: testCACertPEM, clientCertPEM: "cert-new", fingerprint: "fp-new")
        let (s4, c4, id4) = try seedActive(p4Old, port: 41004)
        let coord4 = makeCoordinator(store: s4, credentials: c4, pair: { _, _, _ in p4New })
        await coord4.submitPairingLink(try relayPairLink(caPEM: testCACertPEM))
        #expect(coord4.state == .alreadyConnected)
        #expect(origins.pendingRemovals().contains(id4))
        let id4New = try #require(c4.webOriginDataStoreID(for: p4New))
        #expect(id4New != id4)
        #expect(c4.preferredWebOriginPort(for: p4New, expectedGeneration: c4.pairingGeneration) == nil)
        origins.markRemoved(id4)
        _ = origins.forget()
        origins.markRemoved(id4New)

        // 5. Journal identity switch (.switched)
        let p5Old = pairing(instanceID: "inst-old", caChainPEM: testCACertPEM, clientCertPEM: "cert-5a", fingerprint: "fp-5a")
        let p5New = pairing(instanceID: "inst-new", caChainPEM: otherCACertPEM, clientCertPEM: "cert-5b", fingerprint: "fp-5b")
        let (s5, c5, id5) = try seedActive(p5Old, port: 41005)
        let coord5 = makeCoordinator(store: s5, credentials: c5, pair: { _, _, _ in p5New })
        await coord5.submitPairingLink(try relayPairLink(caPEM: otherCACertPEM))
        #expect(coord5.state == .switchConfirmPending)
        // Still intact before confirming switch.
        #expect(origins.currentDataStoreID == id5)
        await coord5.confirmSwitch()
        #expect(coord5.state == .switched)
        #expect(origins.pendingRemovals().contains(id5))
        let id5New = try #require(c5.webOriginDataStoreID(for: p5New))
        #expect(id5New != id5)
        origins.markRemoved(id5)
        _ = origins.forget()
        origins.markRemoved(id5New)

        // 6. Synthetic same-bytes save(_:) still discards prior origin, and saveFreshPairIfAbsent discards stale origin.
        let p6 = pairing(instanceID: "inst-6", clientCertPEM: "cert-6", fingerprint: "fp-6")
        let (_, c6, id6) = try seedActive(p6, port: 41006)
        try c6.save(p6)
        #expect(origins.currentRecord() == nil)
        #expect(origins.pendingRemovals().contains(id6))
        origins.markRemoved(id6)

        let emptyStore = PairingStore(pairing: nil)
        let absentCreds = PairingCredentialStore(store: emptyStore, webOriginStore: origins, onOriginPendingDrain: notifyDrain)
        _ = try absentCreds.load()
        let orphanID = origins.dataStoreID(for: p6).id
        try absentCreds.saveFreshPairIfAbsent(p6, expectedGeneration: absentCreds.pairingGeneration)
        #expect(origins.currentRecord() == nil)
        #expect(origins.pendingRemovals().contains(orphanID))
        origins.markRemoved(orphanID)

        // 7. External load() returning nil, different pairing, or open invalidation.
        let p7a = pairing(instanceID: "inst-7a", clientCertPEM: "cert-7a", fingerprint: "fp-7a")
        let p7b = pairing(instanceID: "inst-7b", clientCertPEM: "cert-7b", fingerprint: "fp-7b")
        let (s7, c7, id7a) = try seedActive(p7a, port: 41007)
        try s7.delete()
        #expect(try c7.load() == nil)
        #expect(origins.pendingRemovals().contains(id7a))
        origins.markRemoved(id7a)

        let (s7b, c7b, id7b) = try seedActive(p7a, port: 41008)
        try s7b.save(p7b)
        _ = try c7b.load()
        #expect(origins.currentRecord() == nil)
        #expect(origins.pendingRemovals().contains(id7b))
        origins.markRemoved(id7b)

        // 8. noteExternalPairingChange(nil) and noteExternalPairingChange(other) also clear migrationRecordCache.
        let (s8, c8, id8a) = try seedActive(p7a, port: 41009)
        var invRecord = CarriedPairingRecord.empty
        let rev7a = PairingCredentialRevision(from: p7a)
        invRecord.invalidation = CarriedPairingInvalidation(
            operationID: "op-ext",
            fingerprint: rev7a.fingerprint,
            journalIdentity: journalMarkConfirmationIdentity(for: p7a),
            revision: rev7a.revision,
            remoteRetirementAttempted: false,
            remoteRetirementConfirmed: false,
            credentialCleanupPending: true
        )
        try s8.saveCarriedPairingRecord(invRecord)
        _ = try c8.carriedPairingRecord() // prime cache
        try s8.saveCarriedPairingRecord(.empty)
        try c8.noteExternalPairingChange(p7b)
        #expect(origins.currentRecord() == nil)
        #expect(origins.pendingRemovals().contains(id8a))
        #expect(try c8.carriedPairingRecord().invalidation == nil)
        origins.markRemoved(id8a)

        let (_, c8b, id8b) = try seedActive(p7b, port: 41010)
        try c8b.noteExternalPairingChange(nil)
        #expect(origins.currentRecord() == nil)
        #expect(origins.pendingRemovals().contains(id8b))
        origins.markRemoved(id8b)

        // 9. All three recoverDurableInvalidation() branches queue old dataStoreID.
        // (a) Absent credential + open invalidation
        let (_, _, id9a) = try seedActive(p7a, port: 41011)
        let s9a = PairingStore(pairing: nil)
        try s9a.saveCarriedPairingRecord(invRecord)
        let c9a = PairingCredentialStore(store: s9a, webOriginStore: origins, onOriginPendingDrain: notifyDrain)
        await makeCoordinator(store: s9a, credentials: c9a).recoverDurableInvalidation()
        #expect(origins.currentRecord() == nil)
        #expect(origins.pendingRemovals().contains(id9a))
        origins.markRemoved(id9a)

        // (b) Matching invalidated credential -> retires & deletes (fresh store simulates restart)
        let (s9b, _, id9b) = try seedActive(p7a, port: 41012)
        try s9b.saveCarriedPairingRecord(invRecord)
        let c9b = PairingCredentialStore(store: s9b, webOriginStore: origins, onOriginPendingDrain: notifyDrain)
        await makeCoordinator(store: s9b, credentials: c9b).recoverDurableInvalidation()
        #expect(s9b.currentPairing == nil)
        #expect(origins.currentRecord() == nil)
        #expect(origins.pendingRemovals().contains(id9b))
        origins.markRemoved(id9b)

        // (c) Replaced credential + stale open invalidation
        let (_, _, id9c) = try seedActive(p7a, port: 41013)
        let s9c = PairingStore(pairing: p7b)
        try s9c.saveCarriedPairingRecord(invRecord)
        let c9c = PairingCredentialStore(store: s9c, webOriginStore: origins, onOriginPendingDrain: notifyDrain)
        await makeCoordinator(store: s9c, credentials: c9c).recoverDurableInvalidation()
        #expect(origins.currentRecord() == nil)
        #expect(origins.pendingRemovals().contains(id9c))
        origins.markRemoved(id9c)

        #expect(drainCount.withLock { $0 } >= 9)
    }

    @Test func revokedTransportRetirementClearsOriginAndQueuesPendingRemoval() async throws {
        let (suite, defaults) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let p = pairing(instanceID: "inst-revoked", clientCertPEM: "cert-rev", fingerprint: "fp-rev")
        let store = PairingStore(pairing: p)
        let origins = makeOriginStore(defaults: defaults)
        let credentials = PairingCredentialStore(store: store, webOriginStore: origins)
        let transport = FakeTunnelTransport(connection: .init(localPort: 42111, via: .relay))
        let owner = TunnelLifecycleOwner(
            credentialStore: credentials,
            tokenRefresher: FakeTokenRefresher().seam,
            makeTransport: FakeTransportFactory([transport]).make,
            pathMonitoringSource: NoopPathMonitoringSource(),
            probe: { _, _ in true }
        )

        owner.start()
        try await waitUntil { owner.state == .connected(localPort: 42111, via: .relay) }
        let originalID = try #require(origins.currentDataStoreID)
        #expect(origins.preferredPort(for: p) == 42111)

        transport.emit(.failed(.revoked))
        try await waitUntil { owner.state == .error(.revoked) }

        #expect(origins.currentRecord() == nil)
        #expect(origins.pendingRemovals() == [originalID])
        await owner.stop()
    }

    @Test func nonReplacingFailuresPreserveActiveDataStoreIDAndPort() async throws {
        let (suite, defaults) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let origins = makeOriginStore(defaults: defaults)
        let p = pairing(instanceID: "inst-keep", caChainPEM: testCACertPEM, clientCertPEM: "cert-keep", fingerprint: "fp-keep")
        let store = PairingStore(pairing: p)
        let credentials = PairingCredentialStore(store: store, webOriginStore: origins)
        _ = try credentials.load()
        let keepID = try #require(credentials.webOriginDataStoreID(for: p))
        #expect(credentials.recordWebOriginPort(44111, for: p, expectedGeneration: credentials.pairingGeneration))

        // 1. store.load() throws
        let loadErrStore = PairingStore(pairing: p, loadError: SPLKeychainError.loadFailed(status: -1))
        let loadErrCreds = PairingCredentialStore(store: loadErrStore, webOriginStore: origins)
        #expect(throws: Error.self) { _ = try loadErrCreds.load() }
        #expect(origins.currentDataStoreID == keepID)
        #expect(origins.preferredPort(for: p) == 44111)

        // 2. store.loadCarriedPairingRecord() throws
        store.setCarriedRecordLoadError(SPLKeychainError.loadFailed(status: -2))
        #expect(throws: Error.self) { _ = try credentials.load() }
        store.setCarriedRecordLoadError(nil)
        #expect(origins.currentDataStoreID == keepID)
        #expect(origins.preferredPort(for: p) == 44111)

        // 3. store.save() throws
        let saveErrStore = PairingStore(pairing: p, saveError: SPLKeychainError.saveFailed(status: -3))
        let saveErrCreds = PairingCredentialStore(store: saveErrStore, webOriginStore: origins)
        #expect(throws: Error.self) { try saveErrCreds.save(pairing(instanceID: "other")) }
        #expect(origins.currentDataStoreID == keepID)
        #expect(origins.preferredPort(for: p) == 44111)

        // 4. store.delete() throws (without invalidation)
        let delErrStore = PairingStore(pairing: p, deleteError: SPLKeychainError.deleteFailed(status: -4))
        let delErrCreds = PairingCredentialStore(store: delErrStore, webOriginStore: origins)
        #expect(throws: Error.self) { try delErrCreds.delete() }
        #expect(origins.currentDataStoreID == keepID)
        #expect(origins.preferredPort(for: p) == 44111)

        // 5. beginInvalidation throws (carriedRecordSaveError)
        let invErrStore = PairingStore(pairing: p, carriedRecordSaveError: SPLKeychainError.saveFailed(status: -5))
        let invErrCreds = PairingCredentialStore(store: invErrStore, webOriginStore: origins)
        #expect(throws: Error.self) { _ = try invErrCreds.beginInvalidation(for: p) }
        #expect(origins.currentDataStoreID == keepID)
        #expect(origins.preferredPort(for: p) == 44111)

        // 6. Declined switch, abandoned switch, invalid link, failed ceremony, and instanceMismatch.
        let coord = makeCoordinator(
            store: store,
            credentials: credentials,
            pair: { _, _, _ in throw SessionError.unreachable }
        )
        coord.recordInvalidLink(reason: "bad")
        await coord.submitPairingLink(try relayPairLink(caPEM: testCACertPEM))
        await coord.submitPairingLink(try relayPairLink(caPEM: otherCACertPEM))
        #expect(coord.state == .switchConfirmPending)
        coord.cancelSwitch()
        let markAskCoord = makeCoordinator(
            store: store,
            credentials: credentials,
            pair: { _, _, _ in pairing(instanceID: "other-mark", caChainPEM: otherCACertPEM) },
            switchAsksMark: { true }
        )
        await markAskCoord.submitPairingLink(try relayPairLink(caPEM: otherCACertPEM))
        await markAskCoord.confirmSwitch()
        let declineAttempt = try #require(markAskCoord.heldSwitch?.attempt)
        #expect(markAskCoord.declineHeldSwitch(attempt: declineAttempt))
        #expect(markAskCoord.state == .switchDeclined)
        markAskCoord.clearSwitchDeclined()
        await markAskCoord.submitPairingLink(try relayPairLink(caPEM: otherCACertPEM))
        await markAskCoord.confirmSwitch()
        let abandonAttempt = try #require(markAskCoord.heldSwitch?.attempt)
        markAskCoord.abandonHeldSwitch(attempt: abandonAttempt)
        #expect(markAskCoord.state == .idle)

        let mismatchCoord = makeCoordinator(
            store: store,
            credentials: credentials,
            pair: { _, _, _ in
                pairing(instanceID: "wrong-instance", caChainPEM: otherCACertPEM)
            }
        )
        await mismatchCoord.submitPairingLink(try relayPairLink(caPEM: testCACertPEM))

        #expect(origins.currentDataStoreID == keepID)
        #expect(origins.preferredPort(for: p) == 44111)
        #expect(origins.pendingRemovals().isEmpty)
    }

    // MARK: - Atomic Race Containment & Lock Release

    @Test func atomicOriginAccessorsRejectStalePairingAfterDeleteSaveAndInvalidation() throws {
        let (suite, defaults) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let origins = makeOriginStore(defaults: defaults)
        let oldPairing = pairing(instanceID: "inst-old", clientCertPEM: "cert-old", fingerprint: "fp-old")
        let newPairing = pairing(instanceID: "inst-new", clientCertPEM: "cert-new", fingerprint: "fp-new")

        // After delete() (no open invalidation record)
        let s1 = PairingStore(pairing: oldPairing)
        let c1 = PairingCredentialStore(store: s1, webOriginStore: origins)
        _ = try c1.load()
        let oldGen1 = c1.pairingGeneration
        _ = try #require(c1.webOriginDataStoreID(for: oldPairing))
        try c1.delete()
        #expect(!c1.recordWebOriginPort(45001, for: oldPairing, expectedGeneration: oldGen1))
        #expect(c1.preferredWebOriginPort(for: oldPairing, expectedGeneration: oldGen1) == nil)
        #expect(c1.webOriginDataStoreID(for: oldPairing) == nil)
        #expect(origins.currentRecord() == nil)

        // After save(newPairing) (cleared invalidation)
        let s2 = PairingStore(pairing: oldPairing)
        let c2 = PairingCredentialStore(store: s2, webOriginStore: origins)
        _ = try c2.load()
        let oldGen2 = c2.pairingGeneration
        try c2.save(newPairing)
        let newID = try #require(c2.webOriginDataStoreID(for: newPairing))
        #expect(c2.recordWebOriginPort(45002, for: newPairing, expectedGeneration: c2.pairingGeneration))
        #expect(!c2.recordWebOriginPort(45001, for: oldPairing, expectedGeneration: oldGen2))
        #expect(!c2.recordWebOriginPort(45001, for: oldPairing, expectedGeneration: c2.pairingGeneration))
        #expect(!c2.recordWebOriginPort(0, for: newPairing, expectedGeneration: c2.pairingGeneration))
        #expect(c2.webOriginDataStoreID(for: oldPairing) == nil)
        #expect(origins.currentDataStoreID == newID)
        #expect(origins.preferredPort(for: newPairing) == 45002)

        // After beginInvalidation()
        _ = try c2.beginInvalidation(for: newPairing, operationID: "op-inv")
        #expect(!c2.recordWebOriginPort(45003, for: newPairing, expectedGeneration: c2.pairingGeneration))
        #expect(c2.preferredWebOriginPort(for: newPairing, expectedGeneration: c2.pairingGeneration) == nil)
        #expect(c2.webOriginDataStoreID(for: newPairing) == nil)
        #expect(origins.currentRecord() == nil)
    }

    #if SOLSTONE_BROWSER_INTAKE_PREVIEW
    @Test func drainCallbackRunsAfterCredentialAndBrowserLocksAreReleased() throws {
        let (suite, defaults) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let origins = makeOriginStore(defaults: defaults)
        let mutationLock = NSLock()
        let allChecksPassed = OSAllocatedUnfairLock(initialState: [Bool]())

        let p1 = pairing(instanceID: "inst-lock-1", clientCertPEM: "cert-1", fingerprint: "fp-1")
        let p2 = pairing(instanceID: "inst-lock-2", clientCertPEM: "cert-2", fingerprint: "fp-2")
        let p3 = pairing(instanceID: "inst-lock-3", clientCertPEM: "cert-3", fingerprint: "fp-3")
        let store = PairingStore(pairing: p1)

        let credentialsBox = OSAllocatedUnfairLock<PairingCredentialStore?>(initialState: nil)
        let credentials = PairingCredentialStore(
            store: store,
            webOriginStore: origins,
            onOriginPendingDrain: {
                // Verify browserMutationLock is unlocked right now (non-recursive NSLock).
                let gotMutation = mutationLock.try()
                if gotMutation { mutationLock.unlock() }
                // Verify browserIdentityLock + lock are unlocked by calling load() on a separate thread.
                let creds = credentialsBox.withLock { $0 }
                let sem = DispatchSemaphore(value: 0)
                let otherThreadDone = OSAllocatedUnfairLock(initialState: false)
                DispatchQueue.global().async {
                    _ = creds?.pairingGeneration
                    _ = try? creds?.load()
                    otherThreadDone.withLock { $0 = true }
                    sem.signal()
                }
                let acquiredOnOtherThread = sem.wait(timeout: .now() + 2) == .success
                    && otherThreadDone.withLock { $0 }
                allChecksPassed.withLock { $0.append(gotMutation && acquiredOnOtherThread) }
            }
        )
        credentialsBox.withLock { $0 = credentials }
        credentials.installBrowserHooks(
            mutationLock: mutationLock,
            beforeMutation: { _ in },
            afterMutation: { _ in },
            afterLoad: { _ in }
        )

        // 1. beginInvalidation
        _ = try credentials.load()
        _ = try #require(credentials.webOriginDataStoreID(for: p1))
        var inv1 = try credentials.beginInvalidation(for: p1, operationID: "op-1")
        inv1.remoteRetirementAttempted = true
        try credentials.updateInvalidation(inv1)

        // 2. saveFreshPair(_:after:) with pre-seeded record to force drain on save
        _ = origins.dataStoreID(for: p1)
        try credentials.saveFreshPair(p2, after: inv1)

        // 3. save(_:after:)
        var inv2 = try credentials.beginInvalidation(for: p2, operationID: "op-2")
        inv2.remoteRetirementAttempted = true
        try credentials.updateInvalidation(inv2)
        _ = origins.dataStoreID(for: p2)
        try credentials.save(p3, after: inv2)
        try credentials.clearInvalidation(
            operationID: inv2.operationID,
            fingerprint: inv2.fingerprint,
            revision: inv2.revision,
            expectedCurrentPairing: PairingCredentialRevision(from: p3)
        )

        // 4. delete(after:)
        var inv3 = try credentials.beginInvalidation(for: p3, operationID: "op-3")
        inv3.remoteRetirementAttempted = true
        try credentials.updateInvalidation(inv3)
        _ = origins.dataStoreID(for: p3)
        try credentials.delete(after: inv3)
        try credentials.clearInvalidation(
            operationID: inv3.operationID,
            fingerprint: inv3.fingerprint,
            revision: inv3.revision,
            expectedCurrentPairing: nil
        )

        // 5. saveFreshPair(_:)
        _ = origins.dataStoreID(for: p3)
        try credentials.saveFreshPair(p1)

        let results = allChecksPassed.withLock { $0 }
        #expect(results.count >= 5)
        #expect(results.allSatisfy { $0 })
    }
    #endif

    // MARK: - Transport Preferred Port, Fallback Logging, & Proxy Swap

    @Test func splTunnelTransportForwardsPreferredPortLogsFallbackReasonsWithoutSecretsAndSupportsRealLoopback() async throws {
        let p = pairing(instanceID: "inst-transport")
        let endpoints = [TransportEndpoint.lan(host: "127.0.0.1", port: 9443, scope: "lan")]

        let seenPreferred = OSAllocatedUnfairLock(initialState: [UInt16?]())
        let seenReasons = OSAllocatedUnfairLock(initialState: [String]())

        let inUseTransport = SPLTunnelTransport(
            makeSession: { _, _, _ in FakeTunnelReconnectingSession() },
            startProxy: { _, preferred, _ in
                seenPreferred.withLock { $0.append(preferred) }
                return LoopbackBinding(port: 51234, fallback: .preferredPortInUse)
            },
            onFallbackNotice: { reason in seenReasons.withLock { $0.append(reason) } }
        )
        let conn1 = try await inUseTransport.connect(
            pairing: p,
            candidates: endpoints,
            preferredPort: 49999,
            beforeLocalProxyStart: nil,
            onLocalProxyStart: nil
        )
        #expect(conn1.localPort == 51234)
        await inUseTransport.disconnect()

        let failedTransport = SPLTunnelTransport(
            makeSession: { _, _, _ in FakeTunnelReconnectingSession() },
            startProxy: { _, preferred, _ in
                seenPreferred.withLock { $0.append(preferred) }
                return LoopbackBinding(port: 52345, fallback: .preferredPortFailed("EACCES"))
            },
            onFallbackNotice: { reason in seenReasons.withLock { $0.append(reason) } }
        )
        let conn2 = try await failedTransport.connect(
            pairing: p,
            candidates: endpoints,
            preferredPort: 0, // normalized to nil
            beforeLocalProxyStart: nil,
            onLocalProxyStart: nil
        )
        #expect(conn2.localPort == 52345)
        await failedTransport.disconnect()

        #expect(seenPreferred.withLock { $0 } == [49999, nil])
        let reasons = seenReasons.withLock { $0 }
        #expect(reasons == ["port-in-use", "bind-failed"])
        for reason in reasons {
            #expect(!reason.contains("51234"))
            #expect(!reason.contains("52345"))
            #expect(!reason.contains("49999"))
            #expect(!reason.contains("spl_loopback"))
        }

        // beforeLocalProxyStart returning false aborts without starting proxy.
        let startedProxy = OSAllocatedUnfairLock(initialState: false)
        let abortedTransport = SPLTunnelTransport(
            makeSession: { _, _, _ in FakeTunnelReconnectingSession() },
            startProxy: { _, _, _ in
                startedProxy.withLock { $0 = true }
                return LoopbackBinding(port: 53000, fallback: nil)
            }
        )
        await #expect(throws: CancellationError.self) {
            _ = try await abortedTransport.connect(
                pairing: p,
                candidates: endpoints,
                preferredPort: 53000,
                beforeLocalProxyStart: { false },
                onLocalProxyStart: nil
            )
        }
        #expect(!startedProxy.withLock { $0 })

        // Real LoopbackProxy reuse + real busy-port fallback.
        let holder = SPLTunnelTransport(makeSession: { _, _, _ in FakeTunnelReconnectingSession() })
        let firstConn = try await holder.connect(
            pairing: p,
            candidates: endpoints,
            preferredPort: nil,
            beforeLocalProxyStart: nil,
            onLocalProxyStart: nil
        )
        let boundPort = try #require(UInt16(exactly: firstConn.localPort))
        #expect(boundPort != 0)

        // While holder still holds boundPort, another transport requesting boundPort falls back cleanly.
        let busyNotices = OSAllocatedUnfairLock(initialState: [String]())
        let contender = SPLTunnelTransport(
            makeSession: { _, _, _ in FakeTunnelReconnectingSession() },
            onFallbackNotice: { reason in busyNotices.withLock { $0.append(reason) } }
        )
        let fallbackConn = try await contender.connect(
            pairing: p,
            candidates: endpoints,
            preferredPort: boundPort,
            beforeLocalProxyStart: nil,
            onLocalProxyStart: nil
        )
        #expect(fallbackConn.localPort != firstConn.localPort)
        #expect(busyNotices.withLock { $0 } == ["port-in-use"])
        await contender.disconnect()

        // After stopping holder's local proxy, a new transport rebinds the exact remembered port.
        await holder.stopLocalProxy()
        let reuser = SPLTunnelTransport(makeSession: { _, _, _ in FakeTunnelReconnectingSession() })
        let reusedConn = try await reuser.connect(
            pairing: p,
            candidates: endpoints,
            preferredPort: boundPort,
            beforeLocalProxyStart: nil,
            onLocalProxyStart: nil
        )
        #expect(reusedConn.localPort == firstConn.localPort)
        await reuser.disconnect()
        await holder.disconnect()
    }

    @Test func replaceLiveTransportSwapsProxyToPreservePortAndRecoversOnPostReleaseFailure() async throws {
        let (suite, defaults) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let p = pairing(instanceID: "inst-swap", deviceToken: "tok-1")
        let store = PairingStore(pairing: p)
        let origins = makeOriginStore(defaults: defaults)
        let credentials = PairingCredentialStore(store: store, webOriginStore: origins)

        let first = PortRecordingTransport(resultPort: 46100)
        let failingDial = PortRecordingTransport(dialError: SessionError.unreachable)
        let swapper = PortRecordingTransport(resultPort: 46100, reusePreferredPort: true)
        let failingAfterRelease = PortRecordingTransport(proxyError: SessionError.unreachable)
        let recovered = PortRecordingTransport(resultPort: 46100, reusePreferredPort: true)
        var queue = [first, failingDial, swapper, failingAfterRelease, recovered]

        let owner = TunnelLifecycleOwner(
            credentialStore: credentials,
            tokenRefresher: FakeTokenRefresher().seam,
            makeTransport: { queue.removeFirst() },
            pathMonitoringSource: NoopPathMonitoringSource(),
            probe: { _, _ in true }
        )

        owner.start()
        try await waitUntil { owner.state == .connected(localPort: 46100, via: .relay) }
        let originalID = try #require(origins.currentDataStoreID)
        #expect(first.receivedPreferredPorts == [nil])
        #expect(origins.preferredPort(for: p) == 46100)

        // 1. Failed carrier dial never stops the installed proxy and keeps origin intact.
        let updated1 = pairing(instanceID: "inst-swap", deviceToken: "tok-2")
        await owner.replaceLiveTransport(with: updated1)
        #expect(first.stopLocalProxyCount == 0)
        #expect(first.disconnectCount == 0)
        #expect(owner.state == .connected(localPort: 46100, via: .relay))
        #expect(origins.currentDataStoreID == originalID)
        #expect(origins.preferredPort(for: p) == 46100)

        // 2. Successful replacement stops old proxy only after carrier dial and rebinds the same port.
        let gens = credentials.currentGenerations()
        let (persisted, _) = try credentials.updateRelayAccess(
            expectedPairingGen: gens.pairingGeneration,
            expectedAccessGen: gens.accessMutationGeneration,
            relayOrigin: "https://relay.example",
            deviceToken: "tok-3",
            expiresAtString: nil
        )
        await owner.replaceLiveTransport(with: persisted)
        #expect(swapper.receivedPreferredPorts == [46100])
        #expect(first.stopLocalProxyCount == 1)
        #expect(owner.state == .connected(localPort: 46100, via: .relay))
        #expect(origins.currentDataStoreID == originalID)
        #expect(origins.preferredPort(for: persisted) == 46100)

        // 3. Even when state is .connecting while transport != nil, beforeLocalProxyStart releases old proxy;
        //    and if proxy start fails after release, owner disconnects the proxy-less transport and recovers.
        swapper.emitState(.connecting(candidates: []))
        try await waitUntil { owner.state == .connecting }
        await owner.replaceLiveTransport(with: persisted)
        try await waitUntil { owner.state == .connected(localPort: 46100, via: .relay) && recovered.connectCount == 1 }
        #expect(swapper.stopLocalProxyCount == 1)
        #expect(swapper.disconnectCount >= 1)
        #expect(failingAfterRelease.receivedPreferredPorts == [46100])
        #expect(recovered.receivedPreferredPorts == [46100])
        #expect(origins.currentDataStoreID == originalID)

        // 4. CandidateConnectionWait forwards preferredPort and beforeLocalProxyStart directly.
        let waitTarget = PortRecordingTransport(resultPort: 46200, reusePreferredPort: true)
        var hookCalled = false
        let wait = CandidateConnectionWait()
        let waitedConn = try await wait.connect(
            waitTarget,
            pairing: persisted,
            candidates: [.lan(host: "127.0.0.1", port: 9443, scope: "lan")],
            preferredPort: 46155,
            deadline: .now + .seconds(5),
            beforeLocalProxyStart: {
                hookCalled = true
                return true
            }
        )
        #expect(hookCalled)
        #expect(waitTarget.receivedPreferredPorts == [46155])
        #expect(waitedConn.localPort == 46155)

        // 5. retireInvalidatedPairing uses preferredPort: nil and does not write origin store.
        let inv = try credentials.beginInvalidation(for: persisted, operationID: "op-retire")
        let retireTransport = PortRecordingTransport(dialError: SessionError.unreachable)
        queue.append(retireTransport)
        _ = await owner.retireInvalidatedPairing(persisted, operationID: inv.operationID)
        #expect(retireTransport.receivedPreferredPorts == [nil])
        #expect(origins.currentRecord() == nil)

        await owner.stop()
    }

    // MARK: - Data Store Controller Refcount, Cancellation, Retry, & Startup Drain

    @Test func controllerDefersWhileMountedHandlesCancellationAndRetriesAcrossRestart() async throws {
        let (suite, defaults) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let origins = makeOriginStore(defaults: defaults)
        let p = pairing(instanceID: "inst-ctrl")
        let id = origins.dataStoreID(for: p).id

        // Underflow-safe dismantle when count is 0.
        let cleaned = OSAllocatedUnfairLock(initialState: [UUID]())
        let shouldSucceed = OSAllocatedUnfairLock(initialState: false)
        let controller = JournalWebDataStoreController(
            origins: origins,
            cleanStore: { target in
                cleaned.withLock { $0.append(target) }
                return shouldSucceed.withLock { $0 }
            }
        )
        controller.didDismantleWebView(storeID: id)
        #expect(controller.activeViewCount(for: id) == 0)

        // Mount two views -> forget -> drain must defer until 2 -> 1 -> 0.
        controller.didMountWebView(storeID: id)
        controller.didMountWebView(storeID: id)
        #expect(controller.activeViewCount(for: id) == 2)
        controller.forgetPairing()
        await Task.yield()
        await controller.drainPending()
        #expect(cleaned.withLock { $0 }.isEmpty)
        #expect(origins.pendingRemovals() == [id])

        controller.didDismantleWebView(storeID: id)
        #expect(controller.activeViewCount(for: id) == 1)
        await Task.yield()
        await controller.drainPending()
        #expect(cleaned.withLock { $0 }.isEmpty)

        // Cleaner returning false retains UUID in pendingRemoval across simulated restart.
        controller.didDismantleWebView(storeID: id)
        try await waitUntil { cleaned.withLock { $0.count } >= 1 }
        #expect(cleaned.withLock { $0 } == [id])
        #expect(controller.activeViewCount(for: id) == 0)
        #expect(origins.pendingRemovals() == [id])

        // Concurrent drain deduplication + cancellation releases inFlightRemovals.
        let startedCount = OSAllocatedUnfairLock(initialState: 0)
        final class ContinuationHolder: @unchecked Sendable {
            let lock = NSLock()
            var cont: CheckedContinuation<Void, Never>?
        }
        let releaseHolder = ContinuationHolder()
        let gatedShouldBlock = OSAllocatedUnfairLock(initialState: true)
        let gatedController = JournalWebDataStoreController(
            origins: JournalWebOriginStore(defaults: UserDefaults(suiteName: suite)!),
            cleanStore: { _ in
                startedCount.withLock { $0 += 1 }
                guard gatedShouldBlock.withLock({ $0 }) else { return false }
                await withTaskCancellationHandler {
                    await withCheckedContinuation { cont in
                        releaseHolder.lock.withLock { releaseHolder.cont = cont }
                    }
                } onCancel: {
                    let cont = releaseHolder.lock.withLock { () -> CheckedContinuation<Void, Never>? in
                        let c = releaseHolder.cont
                        releaseHolder.cont = nil
                        return c
                    }
                    cont?.resume()
                }
                return !Task.isCancelled
            }
        )
        let firstDrain = Task { @MainActor in await gatedController.drainPending() }
        try await waitUntil { startedCount.withLock { $0 } == 1 }
        let secondDrain = Task { @MainActor in await gatedController.drainPending() }
        await secondDrain.value
        #expect(startedCount.withLock { $0 } == 1) // deduplicated while in flight

        firstDrain.cancel()
        await firstDrain.value
        #expect(origins.pendingRemovals() == [id])

        // Cancellation released inFlightRemovals on the SAME controller instance.
        gatedShouldBlock.withLock { $0 = false }
        await gatedController.drainPending()
        #expect(startedCount.withLock { $0 } == 2)
        #expect(origins.pendingRemovals() == [id])

        // Post-await re-check: if a view mounts while cleanStore awaits, do NOT markRemoved.
        final class BoolContinuationHolder: @unchecked Sendable {
            let lock = NSLock()
            var cont: CheckedContinuation<Bool, Never>?
        }
        let remountHolder = BoolContinuationHolder()
        let remountControllerBox = OSAllocatedUnfairLock<JournalWebDataStoreController?>(initialState: nil)
        let remountTriggered = OSAllocatedUnfairLock(initialState: false)
        let remountController = JournalWebDataStoreController(
            origins: origins,
            cleanStore: { target in
                let isFirst = remountTriggered.withLock { value -> Bool in
                    if value { return false }
                    value = true
                    return true
                }
                guard isFirst else { return false }
                return await withCheckedContinuation { cont in
                    remountHolder.lock.withLock { remountHolder.cont = cont }
                    remountControllerBox.withLock { $0 }?.didMountWebView(storeID: target)
                }
            }
        )
        remountControllerBox.withLock { $0 = remountController }
        let remountTask = Task { @MainActor in await remountController.drainPending() }
        try await waitUntil { remountHolder.lock.withLock { remountHolder.cont != nil } }
        let remountCont = remountHolder.lock.withLock { () -> CheckedContinuation<Bool, Never>? in
            let c = remountHolder.cont
            remountHolder.cont = nil
            return c
        }
        remountCont?.resume(returning: true)
        await remountTask.value
        #expect(origins.pendingRemovals() == [id])
        remountController.didDismantleWebView(storeID: id)

        // Final clean after restart clears pendingRemoval.
        shouldSucceed.withLock { $0 = true }
        let restarted = JournalWebDataStoreController(
            origins: JournalWebOriginStore(defaults: UserDefaults(suiteName: suite)!),
            cleanStore: { target in
                cleaned.withLock { $0.append(target) }
                return true
            }
        )
        await restarted.drainPending()
        #expect(origins.pendingRemovals().isEmpty)
    }

    @Test func startTunnelLifecycleOwnerDrainsPrePopulatedPendingRemovalWithMatchingPairing() async throws {
        let (suite, defaults) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let p = pairing(instanceID: "inst-startup-drain")
        let origins = makeOriginStore(defaults: defaults)
        let activeID = origins.dataStoreID(for: p).id
        let staleID = UUID()
        defaults.set([staleID.uuidString], forKey: JournalWebOriginStore.pendingRemovalKey)

        let drained = OSAllocatedUnfairLock(initialState: [UUID]())
        let controller = JournalWebDataStoreController(
            origins: origins,
            cleanStore: { id in
                drained.withLock { $0.append(id) }
                return true
            }
        )
        let appState = AppState.forSnapshot(
            initialTunnelPairing: p,
            journalWebDataStore: controller
        )
        appState.startTunnelLifecycleOwner()
        try await waitUntil { origins.pendingRemovals().isEmpty }
        #expect(drained.withLock { $0 } == [staleID])
        #expect(origins.currentDataStoreID == activeID)
        appState.stopTunnelLifecycleOwner()
    }

    // MARK: - Real WebKit Persistent Store & Crash-Safe Wipe

    @Test func realPersistentWebKitStoreRefreshesCapabilityCookieAndWipesWithoutShowingWebView() async throws {
        let id = UUID()
        let store = JournalWebDataStoreController.liveMakeStore(id: id)
        #expect(store.isPersistent)
        #expect(!JournalWindowWebsiteDataStore.sharedNonPersistent.isPersistent)

        let loopbackURL = try #require(URL(string: "http://127.0.0.1:48123/"))
        await setLoopbackCapabilityCookie(for: loopbackURL, in: store.httpCookieStore)
        let beforeCookies = await store.httpCookieStore.allCookies()
        #expect(beforeCookies.contains { $0.name == "spl_loopback" })

        let wiped = await JournalWebDataStoreController.liveCleanStore(id: id)
        #expect(wiped)
        let afterCookies = await store.httpCookieStore.allCookies()
        #expect(!afterCookies.contains { $0.name == "spl_loopback" })
    }

    @Test func sourcesNeverCallRemoveForIdentifier() throws {
        let originSource = try readWireUpSource("Sources/solstone/JournalWebOrigin.swift")
        let windowSource = try readWireUpSource("Sources/solstone/JournalWindow.swift")
        #expect(!originSource.contains("remove(forIdentifier:"))
        #expect(!windowSource.contains("remove(forIdentifier:"))
        #expect(wireUpContains(windowSource, ".id(websiteDataStoreID)"))
        #expect(wireUpContains(windowSource, "committedWebsiteDataStoreID"))
        #expect(wireUpContains(windowSource, "Self.resolvedWindowTitle("))
        #expect(wireUpContains(windowSource, "recordMountedDataStore("))
        #expect(wireUpContains(windowSource, "releaseMountedDataStore()"))
    }

    // MARK: - Production Default Wiring & Stale-Command Clearing

    @Test func journalWindowSceneRootDefaultResolvesPersistentWhenPairedAndNonPersistentWhenUnpairedOrSnapshot() async throws {
        let (suite, defaults) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let p = pairing(instanceID: "inst-wired")
        let origins = makeOriginStore(defaults: defaults)
        let controller = JournalWebDataStoreController(origins: origins, cleanStore: { _ in true })

        let pairedState = AppState.forSnapshot(
            initialTunnelPairing: p,
            journalWebDataStore: controller
        )
        pairedState.startTunnelLifecycleOwner()
        defer { pairedState.stopTunnelLifecycleOwner() }

        let pairedRoot = JournalWindowSceneRoot(appState: pairedState)
        let pairedResolution = pairedRoot.currentWebsiteDataStoreResolution()
        #expect(!pairedResolution.effectiveRouteRevoked)
        let assignedID = try #require(pairedResolution.id)
        #expect(pairedResolution.store.isPersistent)
        #expect(origins.currentDataStoreID == assignedID)

        // Unpaired state with controller stays revoked and non-persistent.
        let unpairedState = AppState.forSnapshot(
            initialTunnelPairing: nil,
            journalWebDataStore: JournalWebDataStoreController(origins: makeOriginStore(defaults: defaults), cleanStore: { _ in true })
        )
        let unpairedResolution = JournalWindowSceneRoot(appState: unpairedState).currentWebsiteDataStoreResolution()
        #expect(unpairedResolution.id == nil)
        #expect(!unpairedResolution.store.isPersistent)
        #expect(unpairedResolution.effectiveRouteRevoked)

        // Snapshot state without controller falls back to sharedNonPersistent.
        let snapshotState = AppState.forSnapshot(initialTunnelPairing: p)
        let snapshotResolution = JournalWindowSceneRoot(appState: snapshotState).currentWebsiteDataStoreResolution(routeRevoked: false)
        #expect(snapshotResolution.id == nil)
        #expect(snapshotResolution.store === JournalWindowWebsiteDataStore.sharedNonPersistent)
        #expect(!snapshotResolution.effectiveRouteRevoked)

        // Single-pass websiteDataStoreID swap clears stale loadCommand on JournalWindowSession.
        let session = JournalWindowSession(
            resolveHomeBase: { .url("http://127.0.0.1:48888") },
            connectionVerdict: { .neutral },
            pairingBusy: { false },
            recover: { _ in },
            openSettings: {},
            routeAuthority: { true },
            markHeld: { false },
            confirmMark: {},
            heldSocialJoinStore: InMemoryHeldSocialJoinStore(),
            probeSocialStatus: { _ in .supported },
            probeSameMacSocialStatus: { .supported },
            openSameMacBrowserTarget: { _ in true },
            announceSocialJoinFeedback: { _ in },
            dismissWindow: {}
        )
        let opened = await session.open(intent: JournalOpenIntent(id: 1, destination: .root))
        #expect(opened != nil)
        #expect(session.loadCommand != nil)
        session.websiteDataStoreDidChange()
        #expect(session.loadCommand == nil)
        #expect(session.state == .held)
    }

    // MARK: - Journal Window Title & Mark Restoration

    @Test func resolvedWindowTitleMatchesContractAcrossAllStates() {
        let mark = makeMark(word1: "amber", word2: "cedar")

        let lockedConfirmed = JournalWindowSceneRoot.resolvedWindowTitle(overlayShown: true, isConfirmed: true, mark: mark)
        #expect(lockedConfirmed == UICopy.JOURNAL_WINDOW_TITLE)
        #expect(lockedConfirmed.lowercased() != "solstone")

        let lockedUnconfirmed = JournalWindowSceneRoot.resolvedWindowTitle(overlayShown: true, isConfirmed: false, mark: nil)
        #expect(lockedUnconfirmed == UICopy.JOURNAL_WINDOW_TITLE)

        let unconfirmed = JournalWindowSceneRoot.resolvedWindowTitle(overlayShown: false, isConfirmed: false, mark: mark)
        #expect(unconfirmed == UICopy.SETTINGS_SETUP_JOURNAL_LINK_LABEL)
        #expect(unconfirmed == UICopy.JOURNAL_WINDOW_TITLE)
        #expect(unconfirmed.lowercased() != "solstone")

        let confirmedWithMark = JournalWindowSceneRoot.resolvedWindowTitle(overlayShown: false, isConfirmed: true, mark: mark)
        #expect(confirmedWithMark == "amber\u{00B7}cedar")
        #expect(confirmedWithMark.contains("\u{00B7}"))
        #expect(confirmedWithMark.lowercased() != "solstone")

        let confirmedUnavailable = JournalWindowSceneRoot.resolvedWindowTitle(overlayShown: false, isConfirmed: true, mark: nil)
        #expect(confirmedUnavailable == JournalMarkUnavailable.slot)
        #expect(confirmedUnavailable.lowercased() != "solstone")
    }

    @Test func markRestoreKeyHandlesTransitionsWithoutLoopingOnNilDerivation() {
        var lastToken: String? = nil

        // Not yet managed -> does not run.
        let unmanaged = JournalWindowSceneRoot.JournalMarkRestoreKey(
            isConfirmed: true, needsMark: true, isTunnelManaged: false, setupInactive: true, pairingRevision: "rev-1"
        )
        #expect(!JournalWindowSceneRoot.shouldRunMarkRestore(for: unmanaged, lastAttemptedToken: &lastToken))

        // Setup active -> does not run.
        let duringSetup = JournalWindowSceneRoot.JournalMarkRestoreKey(
            isConfirmed: true, needsMark: true, isTunnelManaged: true, setupInactive: false, pairingRevision: "rev-1"
        )
        #expect(!JournalWindowSceneRoot.shouldRunMarkRestore(for: duringSetup, lastAttemptedToken: &lastToken))

        // Eligible cold launch -> runs once, does NOT repeat for same revision if derivation yields nil.
        let eligible1 = JournalWindowSceneRoot.JournalMarkRestoreKey(
            isConfirmed: true, needsMark: true, isTunnelManaged: true, setupInactive: true, pairingRevision: "rev-1"
        )
        #expect(JournalWindowSceneRoot.shouldRunMarkRestore(for: eligible1, lastAttemptedToken: &lastToken))
        #expect(!JournalWindowSceneRoot.shouldRunMarkRestore(for: eligible1, lastAttemptedToken: &lastToken))

        // New credential revision -> runs once for rev-2.
        let eligible2 = JournalWindowSceneRoot.JournalMarkRestoreKey(
            isConfirmed: true, needsMark: true, isTunnelManaged: true, setupInactive: true, pairingRevision: "rev-2"
        )
        #expect(JournalWindowSceneRoot.shouldRunMarkRestore(for: eligible2, lastAttemptedToken: &lastToken))

        // Once mark is populated, token resets so a later clear re-derives once.
        let populated = JournalWindowSceneRoot.JournalMarkRestoreKey(
            isConfirmed: true, needsMark: false, isTunnelManaged: true, setupInactive: true, pairingRevision: "rev-2"
        )
        #expect(!JournalWindowSceneRoot.shouldRunMarkRestore(for: populated, lastAttemptedToken: &lastToken))
        #expect(JournalWindowSceneRoot.shouldRunMarkRestore(for: eligible2, lastAttemptedToken: &lastToken))
    }

    @Test func restoreKeptJournalMarkCoversColdLaunchAlreadyConnectedAndKeptFailedAttempts() async throws {
        let pOld = pairing(instanceID: "inst-mark", caChainPEM: testCACertPEM, clientCertPEM: "cert-m1", fingerprint: "fp-m1")
        let pNew = pairing(instanceID: "inst-mark", caChainPEM: testCACertPEM, clientCertPEM: "cert-m2", fingerprint: "fp-m2")
        let confirmStore = TestMarkConfirmationStore()
        confirmStore.confirm(journalMarkConfirmationIdentity(for: pOld))
        let expectedMark = makeMark(word1: "harbor", word2: "linden")

        let outcomeBox = OSAllocatedUnfairLock<Result<StoredPairing, any Error>>(initialState: .success(pNew))
        let store = PairingStore(pairing: pOld)
        let state = AppState.forSnapshot(
            initialTunnelPairing: pOld,
            journalMarkConfirmationStore: confirmStore,
            pairingStoring: store,
            pairingOperation: { _, _, _ in try outcomeBox.withLock { $0 }.get() },
            pairingLoad: { try store.load() },
            pairingSave: { try store.save($0) }
        )
        state.journalMarkDeriver = { _ in expectedMark }
        state.startTunnelLifecycleOwner()
        defer { state.stopTunnelLifecycleOwner() }

        // Cold launch: confirmedMark starts nil until restored.
        #expect(state.isJournalMarkConfirmed)
        #expect(state.confirmedMark == nil)
        await state.restoreKeptJournalMark()
        #expect(state.confirmedMark == expectedMark)

        // Same-journal direct re-pair (.alreadyConnected) restores mark after clearing in beginOwnerPairingAttempt.
        let link = try relayPairLink(caPEM: testCACertPEM)
        let rePairState = await state.submitPairingInput(link)
        #expect(rePairState == .alreadyConnected)
        #expect(state.confirmedMark == expectedMark)

        // Kept-pairing failed attempt restores mark when no invalidation is open.
        outcomeBox.withLock { $0 = .failure(SessionError.unreachable) }
        let failedState = await state.submitPairingInput(link)
        if case .failed = failedState {
            #expect(state.confirmedMark == expectedMark)
        } else {
            Issue.record("expected .failed state, got \(failedState)")
        }

        // Kept-pairing same-computer link exits restore confirmedMark after resetForJournalRelink clears it.
        let driver = JournalMarkConfirmationDriver()
        let keptEvidences: Set<DiagnosticEvidenceCode> = [
            .pairingSameMachineAlreadyLinked,
            .pairingSameMachineOtherJournalPaired,
            .pairingSameMachineUnreachable,
        ]
        let sameComputerOutcome = await runSettingsSameComputerLink(
            appState: state,
            journalMarkDriver: driver,
            startPairing: { _, _ in .failure(SameMachinePairStartFailure(kind: .transport)) },
            localIdentity: { _ in .absent }
        )
        #expect(keptEvidences.contains(sameComputerOutcome.evidence))
        #expect(state.confirmedMark == expectedMark)

        let sameMachineOutcome = await runOwnerSameMachineLink(
            appState: state,
            journalMarkDriver: driver,
            startPairing: { _, _ in .failure(SameMachinePairStartFailure(kind: .transport)) }
        )
        #expect(keptEvidences.contains(sameMachineOutcome.evidence))
        #expect(state.confirmedMark == expectedMark)

        // Closed scene stays inert.
        #expect(!shouldRenderJournalContent(journalWindowOpen: false))
    }
}

// MARK: - Local Test Helpers

private final class TestMarkConfirmationStore: JournalMarkConfirmationStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var _confirmedJournal: String?
    private var _uncomparedJournal: String?
    private var _settled = false

    var confirmedJournal: String? { lock.withLock { _confirmedJournal } }
    var uncomparedJournal: String? { lock.withLock { _uncomparedJournal } }
    var settled: Bool { lock.withLock { _settled } }

    func confirm(_ journal: String) {
        lock.withLock {
            _confirmedJournal = journal
            _uncomparedJournal = nil
            _settled = true
        }
    }

    func confirmWithoutComparison(_ journal: String) {
        lock.withLock {
            _confirmedJournal = journal
            _uncomparedJournal = journal
            _settled = true
        }
    }

    func clear() {
        lock.withLock {
            _confirmedJournal = nil
            _uncomparedJournal = nil
        }
    }
}

@MainActor
private final class PortRecordingTransport: TunnelTransporting {
    private let resultPort: Int
    private let reusePreferredPort: Bool
    private let dialError: (any Error)?
    private let proxyError: (any Error)?
    private var stateContinuations: [UUID: AsyncStream<TunnelState>.Continuation] = [:]
    private var pendingEmittedStates: [TunnelState] = []
    private(set) var receivedPreferredPorts: [UInt16?] = []
    private(set) var stopLocalProxyCount = 0
    private(set) var disconnectCount = 0
    private(set) var connectCount = 0
    var connectionMode: ConnectionMode? = .plViaSpl

    init(
        resultPort: Int = 46000,
        reusePreferredPort: Bool = false,
        dialError: (any Error)? = nil,
        proxyError: (any Error)? = nil
    ) {
        self.resultPort = resultPort
        self.reusePreferredPort = reusePreferredPort
        self.dialError = dialError
        self.proxyError = proxyError
    }

    var stateUpdates: AsyncStream<TunnelState> {
        AsyncStream { continuation in
            let id = UUID()
            self.stateContinuations[id] = continuation
            for state in self.pendingEmittedStates {
                continuation.yield(state)
            }
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.stateContinuations.removeValue(forKey: id)
                }
            }
        }
    }

    var connectionModeUpdates: AsyncStream<ConnectionMode?> {
        AsyncStream { continuation in
            continuation.yield(self.connectionMode)
        }
    }

    var attemptStateUpdates: AsyncStream<TunnelSupervisorAttemptState> {
        AsyncStream { _ in }
    }

    func emitState(_ state: TunnelState) {
        pendingEmittedStates.append(state)
        for continuation in stateContinuations.values {
            continuation.yield(state)
        }
    }

    func connect(
        pairing: StoredPairing,
        candidates: [TransportEndpoint],
        onLocalProxyStart: (@MainActor (Bool) -> Void)?
    ) async throws -> TunnelTransportConnection {
        try await connect(
            pairing: pairing,
            candidates: candidates,
            preferredPort: nil,
            beforeLocalProxyStart: nil,
            onLocalProxyStart: onLocalProxyStart
        )
    }

    func connect(
        pairing: StoredPairing,
        candidates: [TransportEndpoint],
        preferredPort: UInt16?,
        beforeLocalProxyStart: (@MainActor () async -> Bool)?,
        onLocalProxyStart: (@MainActor (Bool) -> Void)?
    ) async throws -> TunnelTransportConnection {
        connectCount += 1
        receivedPreferredPorts.append(preferredPort)
        if let dialError {
            throw dialError
        }
        if let beforeLocalProxyStart {
            let proceed = await beforeLocalProxyStart()
            if !proceed { throw CancellationError() }
        }
        onLocalProxyStart?(true)
        defer { onLocalProxyStart?(false) }
        if let proxyError {
            throw proxyError
        }
        let chosen = (reusePreferredPort ? preferredPort.map(Int.init) : nil) ?? resultPort
        return TunnelTransportConnection(localPort: chosen, via: .relay)
    }

    func stopLocalProxy() async {
        stopLocalProxyCount += 1
    }

    func disconnect() async {
        disconnectCount += 1
        for continuation in stateContinuations.values {
            continuation.finish()
        }
        stateContinuations.removeAll()
    }

    func requestReconnect() async {}
    func requestUpgrade() async {}
    func inboundActivitySnapshot() async -> UInt64 { 0 }
    func isTransferring() async -> Bool { false }
    func setKeepaliveResting(_ resting: Bool) async {}
}
