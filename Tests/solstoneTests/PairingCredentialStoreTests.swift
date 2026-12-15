// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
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
}
