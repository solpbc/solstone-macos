// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import JournalMarkKit
import SolstoneSPL
import Testing
@testable import solstone

@Suite("PairingCredentialStore")
struct PairingCredentialStoreTests {
    @Test func aStoredCredentialIsAdmittedUnlessADurableInvalidationIsPending() throws {
        let stored = pairing()
        let backend = PairingStore(pairing: stored)
        let credentials = PairingCredentialStore(store: backend)
        let loaded = try #require(try credentials.load())
        // A credential saved before the device record existed is still ready.
        #expect(credentials.admission(for: loaded) == .ready)
        #expect(credentials.admission(for: nil) == .absent)

        _ = try credentials.beginInvalidation(for: loaded, operationID: "unpair")
        #expect(credentials.admission(for: loaded) == .blocked)
    }

    @Test func unreadableDeviceRecordBlocksAdmission() throws {
        let stored = pairing()
        let backend = PairingStore(pairing: stored)
        backend.setCarriedRecordLoadError(SPLKeychainError.loadFailed(status: -1))

        #expect(PairingCredentialStore(store: backend).admission(for: stored) == .blocked)
    }

    @Test func invalidationOwnershipIncludesCredentialRevisionAndOperationID() throws {
        let old = pairing()
        let backend = PairingStore(pairing: old)
        let credentials = PairingCredentialStore(store: backend)
        _ = try credentials.load()
        let oldRevision = PairingCredentialRevision(from: old)
        _ = try credentials.beginInvalidation(for: old, operationID: "operation-a")
        #expect(credentials.owns(oldRevision, operationID: "operation-a"))
        #expect(!credentials.owns(oldRevision, operationID: "operation-b"))

        let replacement = StoredPairing(
            instanceID: old.instanceID,
            homeLabel: old.homeLabel,
            relayEndpoint: old.relayEndpoint,
            fingerprint: "replacement-fingerprint",
            clientCertPEM: "replacement-cert",
            clientKeyPEM: "replacement-key",
            caChainPEM: old.caChainPEM,
            relayEnrollment: old.relayEnrollment,
            localEndpoints: old.localEndpoints,
            pairedAt: old.pairedAt
        )
        try backend.save(replacement)
        #expect(!credentials.owns(oldRevision, operationID: "operation-a"))
    }

    @Test func markAnswerRequiresCurrentCredentialAndNoDurableInvalidation() throws {
        let old = pairing()
        let backend = PairingStore(pairing: old)
        let credentials = PairingCredentialStore(store: backend)
        _ = try credentials.load()
        let oldRevision = PairingCredentialRevision(from: old)
        #expect(credentials.markAnswerIsCurrent(oldRevision))

        let invalidation = try credentials.beginInvalidation(for: old, operationID: "mark-revocation")
        #expect(!credentials.markAnswerIsCurrent(oldRevision))

        let replacement = StoredPairing(
            instanceID: old.instanceID,
            homeLabel: old.homeLabel,
            relayEndpoint: old.relayEndpoint,
            fingerprint: "replacement-fingerprint",
            clientCertPEM: "replacement-certificate",
            clientKeyPEM: "replacement-private-key",
            caChainPEM: old.caChainPEM,
            relayEnrollment: old.relayEnrollment,
            localEndpoints: old.localEndpoints,
            pairedAt: old.pairedAt
        )
        try credentials.save(replacement)
        let replacementRevision = PairingCredentialRevision(from: replacement)
        try credentials.clearInvalidation(
            operationID: invalidation.operationID,
            fingerprint: invalidation.fingerprint,
            revision: invalidation.revision,
            expectedCurrentPairing: replacementRevision
        )

        #expect(credentials.markAnswerIsCurrent(replacementRevision))
        #expect(!credentials.markAnswerIsCurrent(oldRevision))
    }

    @Test func staleSameJournalInvalidationCannotDeleteReplacementCredential() throws {
        let old = pairing()
        let backend = PairingStore(pairing: old)
        let credentials = PairingCredentialStore(store: backend)
        _ = try credentials.load()
        var invalidation = try credentials.beginInvalidation(for: old, operationID: "retire-old")
        invalidation.remoteRetirementAttempted = true
        invalidation.remoteRetirementConfirmed = true
        try credentials.updateInvalidation(invalidation)

        let replacement = StoredPairing(
            instanceID: old.instanceID,
            homeLabel: old.homeLabel,
            relayEndpoint: old.relayEndpoint,
            fingerprint: "new-certificate-fingerprint",
            clientCertPEM: "new-certificate",
            clientKeyPEM: "new-key",
            caChainPEM: old.caChainPEM,
            relayEnrollment: old.relayEnrollment,
            localEndpoints: old.localEndpoints,
            pairedAt: old.pairedAt
        )
        try credentials.save(replacement, after: invalidation)
        #expect(throws: PairingCredentialStoreError.staleGeneration) {
            try credentials.delete(after: invalidation)
        }
        #expect(try credentials.load() == replacement)
        #expect(credentials.admission(for: replacement) == .blocked)
    }

    @Test func lateInvalidationCannotClearReplacementDecisionForSameJournal() throws {
        let old = pairing()
        let backend = PairingStore(pairing: old)
        let credentials = PairingCredentialStore(store: backend)
        _ = try credentials.load()
        var invalidation = try credentials.beginInvalidation(for: old, operationID: "retire-old")
        invalidation.remoteRetirementAttempted = true
        invalidation.remoteRetirementConfirmed = true
        try credentials.updateInvalidation(invalidation)

        let replacement = StoredPairing(
            instanceID: old.instanceID,
            homeLabel: old.homeLabel,
            relayEndpoint: old.relayEndpoint,
            fingerprint: "replacement-certificate-fingerprint",
            clientCertPEM: "replacement-certificate",
            clientKeyPEM: "replacement-private-key",
            caChainPEM: old.caChainPEM,
            relayEnrollment: old.relayEnrollment,
            localEndpoints: old.localEndpoints,
            pairedAt: old.pairedAt
        )
        try credentials.save(replacement, after: invalidation)
        let replacementRevision = PairingCredentialRevision(from: replacement)
        var record = try credentials.carriedPairingRecord()
        record.decision = CarriedPairingDecision(
            decisionID: "new-decision",
            choice: .newDevice,
            replacesCID: nil,
            credentialFingerprint: replacement.fingerprint,
            credentialRevision: replacementRevision.revision
        )
        try credentials.saveCarriedPairingRecord(record)

        #expect(throws: PairingCredentialStoreError.staleGeneration) {
            try credentials.clearInvalidation(
                operationID: invalidation.operationID,
                fingerprint: invalidation.fingerprint,
                revision: invalidation.revision,
                expectedCurrentPairing: PairingCredentialRevision(from: old)
            )
        }
        try credentials.clearInvalidation(
            operationID: invalidation.operationID,
            fingerprint: invalidation.fingerprint,
            revision: invalidation.revision,
            expectedCurrentPairing: replacementRevision
        )

        let latest = try credentials.carriedPairingRecord()
        #expect(latest.invalidation == nil)
        #expect(latest.decision?.decisionID == "new-decision")
    }

    @Test func currentAdmittedRevisionLoadsOnceAndDetectsExternalReplacementAndInvalidation() throws {
        let old = pairing()
        let backend = PairingStore(pairing: old)
        let credentials = PairingCredentialStore(store: backend)
        let identity = TunnelPairingIdentity(instanceID: old.instanceID, fingerprint: old.fingerprint)

        let revision = try #require(credentials.currentAdmittedRevision(matching: identity))
        #expect(revision == PairingCredentialRevision(from: old))
        #expect(backend.loadCount == 1)
        #expect(backend.carriedRecordLoadCount == 1)

        _ = try credentials.beginInvalidation(for: old, operationID: "revoke")
        #expect(credentials.currentAdmittedRevision(matching: identity) == nil)
        #expect(backend.loadCount == 3) // +1 in beginInvalidation, +1 in currentAdmittedRevision

        // External replacement in backing store is detected immediately on the next durable check.
        let freshBackend = PairingStore(pairing: old)
        let freshCredentials = PairingCredentialStore(store: freshBackend)
        #expect(freshCredentials.currentAdmittedRevision(matching: identity) == PairingCredentialRevision(from: old))
        let replacement = StoredPairing(
            instanceID: old.instanceID,
            homeLabel: old.homeLabel,
            relayEndpoint: old.relayEndpoint,
            fingerprint: "external-replacement-fingerprint",
            clientCertPEM: "external-cert",
            clientKeyPEM: "external-key",
            caChainPEM: old.caChainPEM,
            relayEnrollment: old.relayEnrollment,
            localEndpoints: old.localEndpoints,
            pairedAt: old.pairedAt
        )
        try freshBackend.save(replacement)
        #expect(freshCredentials.currentAdmittedRevision(matching: identity) == nil)
    }

    @Test func unchangedReloadsWithWebOriginStoreReuseIdentityTokenAndRevision() throws {
        let suiteName = "pairing-cred-store-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let stored = pairing()
        let backend = PairingStore(pairing: stored)
        let origins = JournalWebOriginStore(defaults: defaults)
        let initialStoreID = origins.dataStoreID(for: stored).id
        let credentials = PairingCredentialStore(store: backend, webOriginStore: origins)
        let identity = TunnelPairingIdentity(instanceID: stored.instanceID, fingerprint: stored.fingerprint)

        let seedCounter = PairingCredentialStore._IdentityTokenCounterForTesting()
        let first = try PairingCredentialStore.$_identityTokenCounterForTesting.withValue(seedCounter) {
            try #require(credentials.currentAdmittedRevision(matching: identity))
        }
        #expect(first == PairingCredentialRevision(from: stored))
        #expect(seedCounter.count == 1)
        #expect(origins.currentDataStoreID == initialStoreID)
        #expect(origins.pendingRemovals().isEmpty)

        // Steady-state reloads with a seeded webOriginStore must call identityToken(for:) 0 times.
        let steadyCounter = PairingCredentialStore._IdentityTokenCounterForTesting()
        try PairingCredentialStore.$_identityTokenCounterForTesting.withValue(steadyCounter) {
            for _ in 0..<10 {
                let loaded = try credentials.load()
                #expect(loaded == stored)
                #expect(credentials.currentAdmittedRevision(matching: identity) == first)
            }
        }
        #expect(backend.loadCount == 21)
        #expect(steadyCounter.count == 0)
        #expect(origins.currentDataStoreID == initialStoreID)
        #expect(origins.pendingRemovals().isEmpty)

        let updated = StoredPairing(
            instanceID: stored.instanceID,
            homeLabel: stored.homeLabel,
            relayEndpoint: stored.relayEndpoint,
            fingerprint: stored.fingerprint,
            clientCertPEM: "rotated-cert-pem",
            clientKeyPEM: stored.clientKeyPEM,
            caChainPEM: stored.caChainPEM,
            relayEnrollment: stored.relayEnrollment,
            localEndpoints: stored.localEndpoints,
            pairedAt: stored.pairedAt
        )
        try backend.save(updated)
        let replaceCounter = PairingCredentialStore._IdentityTokenCounterForTesting()
        let second = try PairingCredentialStore.$_identityTokenCounterForTesting.withValue(replaceCounter) {
            try #require(credentials.currentAdmittedRevision(matching: identity))
        }
        #expect(second == PairingCredentialRevision(from: updated))
        #expect(second != first)
        #expect(replaceCounter.count == 1)
        #expect(origins.pendingRemovals().contains(initialStoreID))
    }

    @Test func cachedAdmissionIsReadyAvoidsKeychainReadsAndTracksTransitions() throws {
        let old = pairing()
        let backend = PairingStore(pairing: old)
        let credentials = PairingCredentialStore(store: backend)
        let oldIdentity = TunnelPairingIdentity(instanceID: old.instanceID, fingerprint: old.fingerprint)
        let expectedOldRevision = PairingCredentialRevision(from: old)

        _ = try credentials.load()
        let loadsAfterSeed = backend.loadCount
        let recordLoadsAfterSeed = backend.carriedRecordLoadCount

        for _ in 0..<50 {
            #expect(credentials.cachedAdmissionIsReady(matching: oldIdentity))
            #expect(credentials.cachedAdmittedRevision(matching: oldIdentity) == expectedOldRevision)
        }
        #expect(backend.loadCount == loadsAfterSeed)
        #expect(backend.carriedRecordLoadCount == recordLoadsAfterSeed)

        // In-process invalidation and clearInvalidation update migrationRecordCache synchronously.
        let invalidation = try credentials.beginInvalidation(for: old, operationID: "inv-1")
        let loadsAfterInvalidation = backend.loadCount
        let recordLoadsAfterInvalidation = backend.carriedRecordLoadCount
        #expect(!credentials.cachedAdmissionIsReady(matching: oldIdentity))
        #expect(credentials.cachedAdmittedRevision(matching: oldIdentity) == nil)
        #expect(backend.loadCount == loadsAfterInvalidation)
        #expect(backend.carriedRecordLoadCount == recordLoadsAfterInvalidation)

        try credentials.clearInvalidation(
            operationID: invalidation.operationID,
            fingerprint: invalidation.fingerprint,
            revision: invalidation.revision,
            expectedCurrentPairing: expectedOldRevision
        )
        let loadsAfterClear = backend.loadCount
        let recordLoadsAfterClear = backend.carriedRecordLoadCount
        #expect(credentials.cachedAdmissionIsReady(matching: oldIdentity))
        #expect(backend.loadCount == loadsAfterClear)
        #expect(backend.carriedRecordLoadCount == recordLoadsAfterClear)

        // save(replacement) invalidates migrationRecordCache; next read reloads once, then stays cached.
        let replacement = StoredPairing(
            instanceID: old.instanceID,
            homeLabel: old.homeLabel,
            relayEndpoint: old.relayEndpoint,
            fingerprint: "replacement-fp",
            clientCertPEM: "replacement-cert",
            clientKeyPEM: "replacement-key",
            caChainPEM: old.caChainPEM,
            relayEnrollment: old.relayEnrollment,
            localEndpoints: old.localEndpoints,
            pairedAt: old.pairedAt
        )
        let replacementIdentity = TunnelPairingIdentity(instanceID: replacement.instanceID, fingerprint: replacement.fingerprint)
        try credentials.save(replacement)
        let loadsAfterSave = backend.loadCount
        #expect(credentials.cachedAdmissionIsReady(matching: replacementIdentity))
        #expect(backend.loadCount == loadsAfterSave + 1)
        #expect(credentials.cachedAdmissionIsReady(matching: replacementIdentity))
        #expect(backend.loadCount == loadsAfterSave + 1)

        // Transient loadCarriedPairingRecord failure after cache clear denies admission, then recovers.
        try credentials.noteExternalPairingChange(replacement)
        backend.setCarriedRecordLoadError(SPLKeychainError.loadFailed(status: -25308))
        #expect(!credentials.cachedAdmissionIsReady(matching: replacementIdentity))
        backend.setCarriedRecordLoadError(nil)
        #expect(credentials.cachedAdmissionIsReady(matching: replacementIdentity))
    }

    @Test func cachedAdmissionIsReadyColdFallthroughReleasesLocksBeforeDrainCallback() throws {
        let suiteName = "pairing-cred-lock-order-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let old = pairing(instanceID: "old-journal")
        let fresh = pairing(instanceID: "fresh-journal")
        let origins = JournalWebOriginStore(defaults: defaults)
        // Seed an origin record for `old` so loading `fresh` triggers `shouldDrain = true`.
        _ = origins.dataStoreID(for: old)

        let backend = PairingStore(pairing: fresh)
        let drainFired = LockedCounter()
        let lockHeldDuringDrain = LockedValue<Bool>()
        let credentialsBox = LockedValue<PairingCredentialStore>()
        let mutationLock = NSLock()

        let credentials = PairingCredentialStore(
            store: backend,
            webOriginStore: origins,
            onOriginPendingDrain: {
                drainFired.increment()
                // Run on another thread: if `lock` or `mutationLock` were still held, acquiring
                // them from a different thread would deadlock or fail `try()`.
                let sema = DispatchSemaphore(value: 0)
                DispatchQueue.global().async {
                    let gotMutation = mutationLock.try()
                    if gotMutation { mutationLock.unlock() }
                    _ = credentialsBox.current?.pairingGeneration
                    lockHeldDuringDrain.set(!gotMutation)
                    sema.signal()
                }
                let result = sema.wait(timeout: .now() + 2)
                if result == .timedOut {
                    lockHeldDuringDrain.set(true)
                }
            }
        )
        credentialsBox.set(credentials)
        #if SOLSTONE_BROWSER_INTAKE_PREVIEW
        credentials.installBrowserHooks(
            mutationLock: mutationLock,
            beforeMutation: { _ in },
            afterMutation: { _ in },
            afterLoad: { _ in }
        )
        #endif

        let identity = TunnelPairingIdentity(instanceID: fresh.instanceID, fingerprint: fresh.fingerprint)
        #expect(credentials.cachedAdmissionIsReady(matching: identity))
        #expect(drainFired.count == 1)
        #expect(lockHeldDuringDrain.current == false)
    }

    @Test func cachedSelfClientIDHasDurablePairingAndWebOriginStoreIDAvoidKeychainStormsPairedAndUnpaired() throws {
        // 1. Unpaired steady state: load() runs once on cold cache, 0 times on subsequent reads.
        let unpairedBackend = PairingStore(pairing: nil)
        let unpairedCreds = PairingCredentialStore(store: unpairedBackend)
        #expect(unpairedCreds.cachedHasDurablePairing() == false)
        #expect(unpairedCreds.cachedSelfClientID() == nil)
        let unpairedLoads = unpairedBackend.loadCount
        #expect(unpairedLoads == 1)
        for _ in 0..<25 {
            #expect(unpairedCreds.cachedHasDurablePairing() == false)
            #expect(unpairedCreds.cachedSelfClientID() == nil)
        }
        #expect(unpairedBackend.loadCount == unpairedLoads)

        // 2. Paired steady state with real PEM certificates: non-nil sha256 client ID,
        // 0 Keychain loads, and 0 identityToken/PEM parses in steady-state loops.
        let suiteName = "pairing-cred-webstore-cache-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let origins = JournalWebOriginStore(defaults: defaults)

        func realPEMPairing(instanceID: String, certPEM: String, caPEM: String) -> StoredPairing {
            let base = pairing(instanceID: instanceID, caChainPEM: caPEM)
            return StoredPairing(
                instanceID: base.instanceID,
                homeLabel: base.homeLabel,
                relayEndpoint: base.relayEndpoint,
                fingerprint: base.fingerprint,
                clientCertPEM: certPEM,
                clientKeyPEM: base.clientKeyPEM,
                caChainPEM: caPEM,
                relayEnrollment: base.relayEnrollment,
                localEndpoints: base.localEndpoints,
                pairedAt: base.pairedAt
            )
        }

        let p1 = realPEMPairing(instanceID: "journal-one", certPEM: testCACertPEM, caPEM: testCACertPEM)
        let p2 = realPEMPairing(instanceID: "journal-two", certPEM: otherCACertPEM, caPEM: otherCACertPEM)
        let expectedID1 = try #require(PairingCredentialStore.selfClientID(from: p1))
        let expectedID2 = try #require(PairingCredentialStore.selfClientID(from: p2))
        #expect(expectedID1.hasPrefix("sha256:"))
        #expect(expectedID2.hasPrefix("sha256:"))
        #expect(expectedID1 != expectedID2)

        let pairedBackend = PairingStore(pairing: p1)
        let pairedCreds = PairingCredentialStore(store: pairedBackend, webOriginStore: origins)

        #expect(pairedCreds.cachedHasDurablePairing() == true)
        #expect(pairedCreds.cachedSelfClientID() == expectedID1)
        let storeID1 = try #require(pairedCreds.cachedWebOriginDataStoreID(for: p1))
        let loadsAfterWarm = pairedBackend.loadCount
        let recordLoadsAfterWarm = pairedBackend.carriedRecordLoadCount

        let steadyIdentityCounter = PairingCredentialStore._IdentityTokenCounterForTesting()
        PairingCredentialStore.$_identityTokenCounterForTesting.withValue(steadyIdentityCounter) {
            for _ in 0..<25 {
                #expect(pairedCreds.cachedHasDurablePairing() == true)
                #expect(pairedCreds.cachedSelfClientID() == expectedID1)
                #expect(pairedCreds.cachedWebOriginDataStoreID(for: p1) == storeID1)
            }
        }
        #expect(pairedBackend.loadCount == loadsAfterWarm)
        #expect(pairedBackend.carriedRecordLoadCount == recordLoadsAfterWarm)
        #expect(steadyIdentityCounter.count == 0)

        // save() transitions both cachedSelfClientID() and cachedWebOriginDataStoreID(for:) to p2.
        try pairedCreds.save(p2)
        #expect(pairedCreds.cachedSelfClientID() == expectedID2)
        let storeID2 = try #require(pairedCreds.cachedWebOriginDataStoreID(for: p2))
        #expect(storeID2 != storeID1)
        #expect(pairedCreds.cachedWebOriginDataStoreID(for: p1) == nil)

        // noteExternalPairingChange() invalidates derived caches and reloads p1 cleanly.
        try pairedBackend.save(p1)
        try pairedCreds.noteExternalPairingChange(p1)
        #expect(pairedCreds.cachedSelfClientID() == expectedID1)
        let storeID1Reloaded = try #require(pairedCreds.cachedWebOriginDataStoreID(for: p1))
        #expect(storeID1Reloaded != storeID2)

        // Invalidation immediately revokes cachedWebOriginDataStoreID; delete clears cachedHasDurablePairing & selfClientID (non-nil -> nil).
        _ = try pairedCreds.beginInvalidation(for: p1, operationID: "inv-web")
        #expect(pairedCreds.cachedWebOriginDataStoreID(for: p1) == nil)
        try pairedCreds.delete()
        let loadsAfterDelete = pairedBackend.loadCount
        #expect(pairedCreds.cachedHasDurablePairing() == false)
        #expect(pairedCreds.cachedSelfClientID() == nil)
        #expect(pairedBackend.loadCount == loadsAfterDelete)

        // Malformed PEM negative-caching subcase: caches nil without re-touching Keychain.
        let malformed = pairing(instanceID: "malformed-pem")
        #expect(PairingCredentialStore.selfClientID(from: malformed) == nil)
        let malformedBackend = PairingStore(pairing: malformed)
        let malformedCreds = PairingCredentialStore(store: malformedBackend)
        #expect(malformedCreds.cachedSelfClientID() == nil)
        let malformedLoads = malformedBackend.loadCount
        for _ in 0..<10 {
            #expect(malformedCreds.cachedSelfClientID() == nil)
        }
        #expect(malformedBackend.loadCount == malformedLoads)

        // Cold fallthrough on cachedSelfClientID releases lock before onOriginPendingDrain.
        let old = realPEMPairing(instanceID: "old-for-client-id", certPEM: testCACertPEM, caPEM: testCACertPEM)
        let fresh = realPEMPairing(instanceID: "fresh-for-client-id", certPEM: otherCACertPEM, caPEM: otherCACertPEM)
        let drainOrigins = JournalWebOriginStore(defaults: defaults)
        _ = drainOrigins.dataStoreID(for: old)
        let drainFired = LockedCounter()
        let lockHeld = LockedValue<Bool>()
        let box = LockedValue<PairingCredentialStore>()
        let coldCreds = PairingCredentialStore(
            store: PairingStore(pairing: fresh),
            webOriginStore: drainOrigins,
            onOriginPendingDrain: {
                drainFired.increment()
                let sema = DispatchSemaphore(value: 0)
                DispatchQueue.global().async {
                    _ = box.current?.pairingGeneration
                    lockHeld.set(false)
                    sema.signal()
                }
                if sema.wait(timeout: .now() + 2) == .timedOut { lockHeld.set(true) }
            }
        )
        box.set(coldCreds)
        let coldID = try #require(coldCreds.cachedSelfClientID())
        #expect(coldID == expectedID2)
        #expect(drainFired.count == 1)
        #expect(lockHeld.current == false)
    }

    @Test func cachedAdmittedRevisionHandlesUnpairedVacantInvalidationAndLegacySlotInvalidation() throws {
        // 1. Unpaired vacant slot: steady-state cachedAdmittedRevision returns nil with 0 backing reads.
        let backing = InMemoryKeyedBacking()
        let slot = KeyedPairingSlot(backing: backing)
        let store = InMemoryPairingStore(keyedBacking: backing, keyedSlot: slot)
        let cred = PairingCredentialStore(store: store)
        let probeIdentity = TunnelPairingIdentity(instanceID: "inst-1", fingerprint: "fp-1")

        #expect(try cred.load() == nil)
        #expect(slot.cachedStateKind == .vacant)
        let readsAfterSeed = backing.counts.reads
        for _ in 0..<10 {
            #expect(cred.cachedAdmittedRevision(matching: probeIdentity) == nil)
        }
        #expect(backing.counts.reads == readsAfterSeed)

        // After invalidateCache() + external save, cachedStateKind is .uncached -> cachedAdmittedRevision
        // falls through to .miss directly (without calling cred.load() first) and reads the new pairing.
        let dev = try KeyedTestFixtures.directDevice(handleByte: 0x33)
        let rawDev = try KeyedPairingSlot.encodeEnvelopeForTesting(device: dev, phase: .approved)
        let probeBacking = InMemoryKeyedBacking(initialData: rawDev)
        let probeSlot = KeyedPairingSlot(backing: probeBacking)
        let probeStored = try #require(try InMemoryPairingStore(keyedBacking: probeBacking, keyedSlot: probeSlot).load())
        let freshID = TunnelPairingIdentity(
            instanceID: probeStored.instanceID,
            fingerprint: probeStored.fingerprint
        )
        backing.seedRaw(rawDev)
        slot.invalidateCache()
        #expect(slot.cachedStateKind == .uncached)
        let directRev = try #require(cred.cachedAdmittedRevision(matching: freshID))
        #expect(!directRev.revision.isEmpty)

        // 2. Unconfirmed -> approved via slot.change(snap, .approve) without cred.load() must fall through to .miss.
        let dev2 = try KeyedTestFixtures.directDevice(handleByte: 0x44)
        let b2 = InMemoryKeyedBacking(initialData: try KeyedPairingSlot.encodeEnvelopeForTesting(device: dev2, phase: .unconfirmed))
        let slot2 = KeyedPairingSlot(backing: b2)
        let store2 = InMemoryPairingStore(keyedBacking: b2, keyedSlot: slot2)
        let cred2 = PairingCredentialStore(store: store2)
        let p2 = try #require(try cred2.load())
        let id2 = TunnelPairingIdentity(instanceID: p2.instanceID, fingerprint: p2.fingerprint)
        #expect(cred2.cachedAdmittedRevision(matching: id2) == nil)

        let snapUnconf = try slot2.current()
        _ = try slot2.change(snapUnconf, .approve)
        let approvedRev = try #require(cred2.cachedAdmittedRevision(matching: id2))
        #expect(approvedRev == PairingCredentialRevision(from: p2))

        // 3. Cached legacy pairing falls through to .miss when keyedSlot is invalidated and deleted.
        let legacyPairing = pairing(instanceID: "legacy-inst")
        let legacyEncoder = JSONEncoder()
        legacyEncoder.dateEncodingStrategy = .iso8601
        let legacyData = try legacyEncoder.encode(legacyPairing)
        let bLegacy = InMemoryKeyedBacking(initialData: legacyData)
        let slotLegacy = KeyedPairingSlot(backing: bLegacy)
        let storeLegacy = InMemoryPairingStore(keyedBacking: bLegacy, keyedSlot: slotLegacy)
        let credLegacy = PairingCredentialStore(store: storeLegacy)
        let loadedLegacy = try #require(try credLegacy.load())
        let legacyID = TunnelPairingIdentity(instanceID: loadedLegacy.instanceID, fingerprint: loadedLegacy.fingerprint)
        #expect(slotLegacy.cachedStateKind == .legacy)
        #expect(credLegacy.cachedAdmittedRevision(matching: legacyID) != nil)

        bLegacy.seedRaw(nil)
        slotLegacy.invalidateCache()
        #expect(credLegacy.cachedAdmittedRevision(matching: legacyID) == nil)
    }

    private final class CountingPairingStore: PairingStoring, @unchecked Sendable {
        private let lock = NSLock()
        private let inner: InMemoryPairingStore
        private var _loadCalls = 0
        private var _carriedRecordReads = 0

        init(inner: InMemoryPairingStore) {
            self.inner = inner
        }

        var loadCalls: Int { lock.withLock { _loadCalls } }
        var carriedRecordReads: Int { lock.withLock { _carriedRecordReads } }
        var keyedSlot: KeyedPairingSlot? { inner.keyedSlot }

        func load() throws -> StoredPairing? {
            lock.withLock { _loadCalls += 1 }
            return try inner.load()
        }

        func save(_ pairing: StoredPairing) throws { try inner.save(pairing) }
        func delete() throws { try inner.delete() }

        func loadCarriedPairingRecord() throws -> CarriedPairingRecord {
            lock.withLock { _carriedRecordReads += 1 }
            return try inner.loadCarriedPairingRecord()
        }

        func saveCarriedPairingRecord(_ record: CarriedPairingRecord) throws {
            try inner.saveCarriedPairingRecord(record)
        }
    }

    @Test @MainActor func appStateResolversAndJournalWindowUseCachedAdmissionWithZeroSteadyStateKeychainReads() async throws {
        let dev = try KeyedTestFixtures.directDevice(handleByte: 0x55)
        let backing = InMemoryKeyedBacking(initialData: try KeyedPairingSlot.encodeEnvelopeForTesting(device: dev, phase: .approved))
        let slot = KeyedPairingSlot(backing: backing)
        defer {
            backing.setFaults(failDeletes: false)
            try? slot.removeIfPresent(expectedHandle: dev.handle)
        }
        let store = CountingPairingStore(inner: InMemoryPairingStore(keyedBacking: backing, keyedSlot: slot))
        let suiteName = "resolver-cache-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let webOrigins = JournalWebOriginStore(defaults: defaults)
        let webDataStore = JournalWebDataStoreController(origins: webOrigins)
        let cred = PairingCredentialStore(store: store, webOriginStore: webOrigins)
        let loaded = try #require(try cred.load())
        let identity = TunnelPairingIdentity(instanceID: loaded.instanceID, fingerprint: loaded.fingerprint)
        let revision = PairingCredentialRevision(from: loaded).revision

        let owner = TunnelLifecycleOwner.dormantForSnapshot(
            keychainStore: store,
            credentialStore: cred,
            loadPairing: { loaded }
        )
        owner.state = .connected(localPort: 51580, via: .lan)

        let state = AppState.forSnapshot(
            config: AppConfig(serverURL: "https://fallback.example"),
            initialTunnelPairing: loaded,
            tunnelLifecycleOwner: owner,
            pairingStoring: store,
            journalWebDataStore: webDataStore
        )
        let homeResolver = AppState.makeHomeBaseURLResolverForTesting(state)
        let ingestResolver = AppState.makeIngestBaseURLResolverForTesting(state)
        let routeAuthority = JournalWindowSceneRoot.makeRouteAuthority(appState: state)
        let storeID = try #require(state.cachedActiveJournalWebsiteDataStoreID())
        let keptValid = JournalWebView.makeKeptPageValidity(
            app: state,
            webView: nil,
            revision: revision,
            websiteDataStoreID: storeID
        )

        // Warm once.
        _ = try #require(cred.cachedAdmittedRevision(matching: identity))
        let readsBefore = backing.counts.reads
        let loadsBefore = store.loadCalls
        let carriedBefore = store.carriedRecordReads

        // Steady-state keyed approved: all 4 closures stay hot with 0 Keychain backing, load, AND carried-record reads.
        #expect(state.isJournalMarkConfirmed)
        for _ in 0..<10 {
            #expect(await homeResolver.resolve() == .url("http://127.0.0.1:51580"))
            #expect(await ingestResolver.resolve() == .url("http://127.0.0.1:51580"))
            #expect(routeAuthority())
            #expect(keptValid())
            #expect(state.cachedAdmittedPairingRevision?.revision == revision)
        }
        #expect(backing.counts.reads == readsBefore)
        #expect(store.loadCalls == loadsBefore)
        #expect(store.carriedRecordReads == carriedBefore)

        // Legacy pairing with unconfirmed mark: homeBase STILL resolves (mark-check path!) with 0 Keychain reads,
        // while ingestBase is held until mark confirmation.
        let legacyCred = pairing(instanceID: "legacy-mark-inst")
        let legacyEncoder = JSONEncoder()
        legacyEncoder.dateEncodingStrategy = .iso8601
        let legacyBacking = InMemoryKeyedBacking(initialData: try legacyEncoder.encode(legacyCred))
        let legacySlot = KeyedPairingSlot(backing: legacyBacking)
        let legacyStore = CountingPairingStore(inner: InMemoryPairingStore(keyedBacking: legacyBacking, keyedSlot: legacySlot))
        let legacyCredStore = PairingCredentialStore(store: legacyStore, webOriginStore: webOrigins)
        let loadedLegacy = try #require(try legacyCredStore.load())
        let legacyIdentity = TunnelPairingIdentity(instanceID: loadedLegacy.instanceID, fingerprint: loadedLegacy.fingerprint)
        let legacyOwner = TunnelLifecycleOwner.dormantForSnapshot(
            keychainStore: legacyStore,
            credentialStore: legacyCredStore,
            loadPairing: { loadedLegacy }
        )
        legacyOwner.state = .connected(localPort: 51581, via: .lan)
        let legacyState = AppState.forSnapshot(
            config: AppConfig(serverURL: "https://fallback.example"),
            initialTunnelPairing: loadedLegacy,
            tunnelLifecycleOwner: legacyOwner,
            pairingStoring: legacyStore,
            journalWebDataStore: webDataStore
        )
        let legacyHomeResolver = AppState.makeHomeBaseURLResolverForTesting(legacyState)
        let legacyIngestResolver = AppState.makeIngestBaseURLResolverForTesting(legacyState)
        _ = try #require(legacyCredStore.cachedAdmittedRevision(matching: legacyIdentity))
        let legacyReadsBefore = legacyBacking.counts.reads
        let legacyLoadsBefore = legacyStore.loadCalls
        let legacyCarriedBefore = legacyStore.carriedRecordReads
        #expect(!legacyState.isJournalMarkConfirmed)
        #expect(await legacyHomeResolver.resolve() == .url("http://127.0.0.1:51581"))
        #expect(await legacyIngestResolver.resolve() == .held)
        #expect(legacyBacking.counts.reads == legacyReadsBefore)
        #expect(legacyStore.loadCalls == legacyLoadsBefore)
        #expect(legacyStore.carriedRecordReads == legacyCarriedBefore)

        #expect(legacyState.recordJournalMarkConfirmed(compared: false))
        let legacyReadsAfterConfirm = legacyBacking.counts.reads
        let legacyLoadsAfterConfirm = legacyStore.loadCalls
        let legacyCarriedAfterConfirm = legacyStore.carriedRecordReads
        for _ in 0..<10 {
            #expect(await legacyHomeResolver.resolve() == .url("http://127.0.0.1:51581"))
            #expect(await legacyIngestResolver.resolve() == .url("http://127.0.0.1:51581"))
        }
        #expect(legacyBacking.counts.reads == legacyReadsAfterConfirm)
        #expect(legacyStore.loadCalls == legacyLoadsAfterConfirm)
        #expect(legacyStore.carriedRecordReads == legacyCarriedAfterConfirm)

        // Revoking ordinaryRouteRevoked denies resolvers and JournalWindow closures immediately with 0 reads.
        owner.beginOrdinaryTrafficFence(for: loaded)
        #expect(await homeResolver.resolve() == .held)
        #expect(await ingestResolver.resolve() == .held)
        #expect(!routeAuthority())
        #expect(!keptValid())
        #expect(backing.counts.reads == readsBefore)
        #expect(store.loadCalls == loadsBefore)
        #expect(store.carriedRecordReads == carriedBefore)
        await owner.completeOrdinaryTrafficFence()

        // Failed revoked() slot fence tested against a FRESH connected, non-ordinaryRouteRevoked AppState
        // so all 4 closures actually reach cachedAdmittedRevision -> fenced .hit(nil) with 0 Keychain reads.
        let fenceDev = try KeyedTestFixtures.directDevice(handleByte: 0x66)
        let fenceBacking = InMemoryKeyedBacking(initialData: try KeyedPairingSlot.encodeEnvelopeForTesting(device: fenceDev, phase: .approved))
        let fenceSlot = KeyedPairingSlot(backing: fenceBacking)
        defer {
            fenceBacking.setFaults(failDeletes: false)
            try? fenceSlot.removeIfPresent(expectedHandle: fenceDev.handle)
        }
        let fenceStore = CountingPairingStore(inner: InMemoryPairingStore(keyedBacking: fenceBacking, keyedSlot: fenceSlot))
        let fenceCred = PairingCredentialStore(store: fenceStore, webOriginStore: webOrigins)
        let fenceLoaded = try #require(try fenceCred.load())
        let fenceIdentity = TunnelPairingIdentity(instanceID: fenceLoaded.instanceID, fingerprint: fenceLoaded.fingerprint)
        let fenceRevision = PairingCredentialRevision(from: fenceLoaded).revision
        let fenceOwner = TunnelLifecycleOwner.dormantForSnapshot(
            keychainStore: fenceStore,
            credentialStore: fenceCred,
            loadPairing: { fenceLoaded }
        )
        fenceOwner.state = .connected(localPort: 51582, via: .lan)
        let fenceState = AppState.forSnapshot(
            config: AppConfig(serverURL: "https://fallback.example"),
            initialTunnelPairing: fenceLoaded,
            tunnelLifecycleOwner: fenceOwner,
            pairingStoring: fenceStore,
            journalWebDataStore: webDataStore
        )
        let fenceHome = AppState.makeHomeBaseURLResolverForTesting(fenceState)
        let fenceIngest = AppState.makeIngestBaseURLResolverForTesting(fenceState)
        let fenceRouteAuthority = JournalWindowSceneRoot.makeRouteAuthority(appState: fenceState)
        let fenceStoreID = try #require(fenceState.cachedActiveJournalWebsiteDataStoreID())
        let fenceKeptValid = JournalWebView.makeKeptPageValidity(
            app: fenceState,
            webView: nil,
            revision: fenceRevision,
            websiteDataStoreID: fenceStoreID
        )
        _ = try #require(fenceCred.cachedAdmittedRevision(matching: fenceIdentity))
        #expect(!fenceOwner.ordinaryRouteRevoked)
        #expect(fenceOwner.localPort == 51582)
        #expect(await fenceHome.resolve() == .url("http://127.0.0.1:51582"))
        #expect(await fenceIngest.resolve() == .url("http://127.0.0.1:51582"))
        #expect(fenceRouteAuthority())
        #expect(fenceKeptValid())

        fenceBacking.setFaults(failDeletes: true)
        let snap = try fenceSlot.current()
        _ = try? fenceSlot.change(snap, .revoked)
        let readsAfterFence = fenceBacking.counts.reads
        let loadsAfterFence = fenceStore.loadCalls
        let carriedAfterFence = fenceStore.carriedRecordReads
        #expect(!fenceOwner.ordinaryRouteRevoked)
        #expect(fenceOwner.localPort == 51582)
        #expect(await fenceHome.resolve() == .held)
        #expect(await fenceIngest.resolve() == .held)
        #expect(!fenceRouteAuthority())
        #expect(!fenceKeptValid())
        #expect(fenceState.cachedAdmittedPairingRevision == nil)
        #expect(fenceBacking.counts.reads == readsAfterFence)
        #expect(fenceStore.loadCalls == loadsAfterFence)
        #expect(fenceStore.carriedRecordReads == carriedAfterFence)

        // Deleting a live connected pairing (.keyed -> .vacant) immediately denies all four closures
        // with 0 steady-state Keychain reads afterward.
        let delDev = try KeyedTestFixtures.directDevice(handleByte: 0x77)
        let delBacking = InMemoryKeyedBacking(initialData: try KeyedPairingSlot.encodeEnvelopeForTesting(device: delDev, phase: .approved))
        let delSlot = KeyedPairingSlot(backing: delBacking)
        let delStore = CountingPairingStore(inner: InMemoryPairingStore(keyedBacking: delBacking, keyedSlot: delSlot))
        let delCred = PairingCredentialStore(store: delStore, webOriginStore: webOrigins)
        let delLoaded = try #require(try delCred.load())
        let delRevision = PairingCredentialRevision(from: delLoaded).revision
        let delOwner = TunnelLifecycleOwner.dormantForSnapshot(
            keychainStore: delStore,
            credentialStore: delCred,
            loadPairing: { delLoaded }
        )
        delOwner.state = .connected(localPort: 51583, via: .lan)
        let delState = AppState.forSnapshot(
            config: AppConfig(serverURL: "https://fallback.example"),
            initialTunnelPairing: delLoaded,
            tunnelLifecycleOwner: delOwner,
            pairingStoring: delStore,
            journalWebDataStore: webDataStore
        )
        let delHome = AppState.makeHomeBaseURLResolverForTesting(delState)
        let delIngest = AppState.makeIngestBaseURLResolverForTesting(delState)
        let delRouteAuthority = JournalWindowSceneRoot.makeRouteAuthority(appState: delState)
        let delStoreID = try #require(delState.cachedActiveJournalWebsiteDataStoreID())
        let delKeptValid = JournalWebView.makeKeptPageValidity(
            app: delState,
            webView: nil,
            revision: delRevision,
            websiteDataStoreID: delStoreID
        )
        #expect(await delHome.resolve() == .url("http://127.0.0.1:51583"))
        #expect(await delIngest.resolve() == .url("http://127.0.0.1:51583"))
        #expect(delRouteAuthority())
        #expect(delKeptValid())

        try delCred.delete()
        #expect(delSlot.cachedStateKind == .vacant)
        let readsAfterDel = delBacking.counts.reads
        let loadsAfterDel = delStore.loadCalls
        let carriedAfterDel = delStore.carriedRecordReads
        #expect(await delHome.resolve() == .held)
        #expect(await delIngest.resolve() == .held)
        #expect(!delRouteAuthority())
        #expect(!delKeptValid())
        #expect(delState.cachedAdmittedPairingRevision == nil)
        #expect(delBacking.counts.reads == readsAfterDel)
        #expect(delStore.loadCalls == loadsAfterDel)
        #expect(delStore.carriedRecordReads == carriedAfterDel)

        // Non-tunnel-managed homeBase resolver returns configured serverURL with 0 Keychain reads.
        let emptyBacking = InMemoryKeyedBacking()
        let emptySlot = KeyedPairingSlot(backing: emptyBacking)
        let emptyStore = CountingPairingStore(inner: InMemoryPairingStore(keyedBacking: emptyBacking, keyedSlot: emptySlot))
        let emptyCred = PairingCredentialStore(store: emptyStore, webOriginStore: webOrigins)
        let unmanagedOwner = TunnelLifecycleOwner.dormantForSnapshot(
            keychainStore: emptyStore,
            credentialStore: emptyCred,
            loadPairing: { nil }
        )
        let unmanagedState = AppState.forSnapshot(
            config: AppConfig(serverURL: "https://fallback.example"),
            tunnelLifecycleOwner: unmanagedOwner,
            pairingStoring: emptyStore,
            journalWebDataStore: webDataStore
        )
        let unmanagedHome = AppState.makeHomeBaseURLResolverForTesting(unmanagedState)
        let emptyReadsBefore = emptyBacking.counts.reads
        let emptyLoadsBefore = emptyStore.loadCalls
        let emptyCarriedBefore = emptyStore.carriedRecordReads
        #expect(!unmanagedOwner.isTunnelManaged)
        #expect(await unmanagedHome.resolve() == .url("https://fallback.example"))
        #expect(emptyBacking.counts.reads == emptyReadsBefore)
        #expect(emptyStore.loadCalls == emptyLoadsBefore)
        #expect(emptyStore.carriedRecordReads == emptyCarriedBefore)
    }
}
