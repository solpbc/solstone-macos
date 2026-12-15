// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CryptoKit
import Foundation
import Observation
import JournalMarkKit
import os
import SolstoneCore
import SolstoneSPL
import Testing
@testable import solstone

/// Nothing this Mac captured goes to a journal until the owner confirms its mark.
@Suite("Journal mark confirmation gate", .serialized)
@MainActor
struct JournalMarkConfirmationGateTests {
    private let connected = TunnelLifecycleState.connected(localPort: 24680, via: .relay)
    private let identity = TunnelPairingIdentity(instanceID: "instance", fingerprint: "fingerprint")

    @Test func heldIsOnlyAConnectedUnansweredOwnerPairing() {
        #expect(AppState.needsJournalMarkConfirmation(
            tunnelManaged: true,
            lifecycleState: connected,
            adoptingAutomatically: false,
            journalIdentity: "journal",
            journalMarkConfirmed: false
        ))

        #expect(!AppState.needsJournalMarkConfirmation(
            tunnelManaged: true,
            lifecycleState: .disconnected,
            adoptingAutomatically: false,
            journalIdentity: "journal",
            journalMarkConfirmed: false
        ))
        #expect(!AppState.needsJournalMarkConfirmation(
            tunnelManaged: true,
            lifecycleState: .connecting,
            adoptingAutomatically: false,
            journalIdentity: "journal",
            journalMarkConfirmed: false
        ))
        #expect(!AppState.needsJournalMarkConfirmation(
            tunnelManaged: true,
            lifecycleState: .error(.revoked),
            adoptingAutomatically: false,
            journalIdentity: "journal",
            journalMarkConfirmed: false
        ))
        #expect(!AppState.needsJournalMarkConfirmation(
            tunnelManaged: true,
            lifecycleState: connected,
            adoptingAutomatically: false,
            journalIdentity: "journal",
            journalMarkConfirmed: true
        ))
        #expect(!AppState.needsJournalMarkConfirmation(
            tunnelManaged: true,
            lifecycleState: connected,
            adoptingAutomatically: true,
            journalIdentity: "journal",
            journalMarkConfirmed: false
        ))
        #expect(!AppState.needsJournalMarkConfirmation(
            tunnelManaged: false,
            lifecycleState: connected,
            adoptingAutomatically: false,
            journalIdentity: "journal",
            journalMarkConfirmed: false
        ))
        #expect(!AppState.needsJournalMarkConfirmation(
            tunnelManaged: true,
            lifecycleState: connected,
            adoptingAutomatically: false,
            journalIdentity: nil,
            journalMarkConfirmed: false
        ))
    }

    @Test func answeringOrClearingTheMarkIsObservable() {
        let answerState = AppState.forSnapshot(
            initialTunnelPairing: pairing(),
            journalMarkConfirmationStore: InMemoryJournalMarkConfirmationStore(settled: true)
        )
        let answerNotified = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = answerState.isJournalMarkConfirmed
        } onChange: {
            answerNotified.withLock { $0 = true }
        }
        answerState.recordJournalMarkConfirmed()
        #expect(answerNotified.withLock { $0 })

        let clearState = AppState.forSnapshot(
            initialTunnelPairing: pairing(),
            journalMarkConfirmationStore: InMemoryJournalMarkConfirmationStore(settled: true)
        )
        #expect(!clearState.isJournalMarkConfirmed)
        let clearNotified = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = clearState.isJournalMarkConfirmed
        } onChange: {
            clearNotified.withLock { $0 = true }
        }
        clearState.clearJournalMarkConfirmation()
        #expect(!clearState.isJournalMarkConfirmed)
        #expect(clearNotified.withLock { $0 })
    }

    @Test func readingAnUnsettledMarkDoesNotPublish() throws {
        let bound = pairing(instanceID: try CertChain.journalID(ofCAChainPEM: testCACertPEM))
        let store = InMemoryJournalMarkConfirmationStore(settled: false)
        let state = AppState.forSnapshot(initialTunnelPairing: bound, journalMarkConfirmationStore: store)
        let notified = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            #expect(state.isJournalMarkConfirmed)
        } onChange: {
            notified.withLock { $0 = true }
        }
        #expect(store.settled)
        #expect(!notified.withLock { $0 })
    }

    @Test func heldLineShowsOnlyWhenHeldAndTheSheetIsDown() {
        #expect(SettingsView.journalMarkHeldLineVisible(needsJournalMarkConfirmation: true, markSheetPresented: false))
        #expect(!SettingsView.journalMarkHeldLineVisible(needsJournalMarkConfirmation: true, markSheetPresented: true))
        #expect(!SettingsView.journalMarkHeldLineVisible(needsJournalMarkConfirmation: false, markSheetPresented: false))
        #expect(!SettingsView.journalMarkHeldLineVisible(needsJournalMarkConfirmation: false, markSheetPresented: true))
    }

    @Test func ingestIsHeldOverAConnectedPairingUntilTheMarkIsConfirmed() {
        #expect(AppState.ingestBaseURL(
            lifecycleState: connected,
            localPort: 24680,
            pairingIdentity: identity,
            journalMarkConfirmed: false
        ) == .held)
        #expect(AppState.ingestBaseURL(
            lifecycleState: connected,
            localPort: 24680,
            pairingIdentity: identity,
            journalMarkConfirmed: true
        ) == .url("http://127.0.0.1:24680"))
    }

    @Test func aNewPairingWaitsForTheOwnersAnswer() {
        let store = InMemoryJournalMarkConfirmationStore(settled: true)
        let state = AppState.forSnapshot(initialTunnelPairing: pairing(), journalMarkConfirmationStore: store)

        #expect(!state.isJournalMarkConfirmed)
        #expect(!state.isPairedIngestReady)

        state.recordJournalMarkConfirmed()

        #expect(state.isJournalMarkConfirmed)
        #expect(store.confirmedJournal == journalMarkConfirmationIdentity(for: pairing()))
    }

    @Test func thePairingThisMacHeldBeforeKeepingAnswersCountsAsConfirmed() throws {
        let bound = pairing(instanceID: try CertChain.journalID(ofCAChainPEM: testCACertPEM))
        let store = InMemoryJournalMarkConfirmationStore(settled: false)
        let state = AppState.forSnapshot(initialTunnelPairing: bound, journalMarkConfirmationStore: store)

        #expect(state.isJournalMarkConfirmed)
        #expect(store.settled)
    }

    @Test func noPairingIsNeverConfirmedAndSettlesNothing() {
        let store = InMemoryJournalMarkConfirmationStore(settled: false)
        let state = AppState.forSnapshot(journalMarkConfirmationStore: store)

        #expect(!state.isJournalMarkConfirmed)
        #expect(!store.settled)
    }

    @Test func invalidatedPairingHasNoMarkRouteOrValidAnswer() throws {
        let stored = pairing()
        let backend = PairingStore(pairing: stored)
        let credentials = PairingCredentialStore(store: backend)
        _ = try credentials.load()
        let revision = PairingCredentialRevision(from: stored)
        _ = try credentials.beginInvalidation(for: stored, operationID: "mark-fetch-revoked")
        #expect(AppState.homeBase(
            tunnelManaged: true,
            admissionReady: credentials.markAnswerIsCurrent(revision),
            routeRevoked: true,
            localPort: 24680,
            configuredServerURL: "http://127.0.0.1:8080"
        ) == .held)
        #expect(!credentials.markAnswerIsCurrent(revision))
    }

    @Test func lateMarkAnswerAfterSameJournalCredentialReplacementCannotConfirmOrShowOffer() async throws {
        let oldPairing = pairing(instanceID: "same-journal-mark-race")
        let backend = PairingStore(pairing: oldPairing)
        let credentials = PairingCredentialStore(store: backend)
        _ = try credentials.load()
        let oldRevision = PairingCredentialRevision(from: oldPairing)
        var record = try credentials.carriedPairingRecord()
        record.replacementOfferID = "existing-fresh-pair-offer"
        record.replacementOfferShown = false
        try credentials.saveCarriedPairingRecord(record)
        let confirmations = InMemoryJournalMarkConfirmationStore()
        let enteredFetch = LockedCounter()
        let responseGate = OneShotContinuationGate()

        let answer = Task {
            enteredFetch.increment()
            await responseGate.wait()
            guard let current = try? credentials.load() else { return false }
            let currentRevision = PairingCredentialRevision(from: current)
            guard credentials.markAnswerIsCurrent(currentRevision),
                  AppState.markAnswerRevisionMatches(
                    expected: oldRevision,
                    current: currentRevision,
                    activeAttempt: oldRevision
                  ) else { return false }
            confirmations.confirm(journalMarkConfirmationIdentity(for: current))
            var updated = try credentials.carriedPairingRecord()
            updated.replacementOfferShown = true
            try credentials.saveCarriedPairingRecord(updated)
            return true
        }
        await enteredFetch.waitUntilCount(1)

        let replacement = StoredPairing(
            instanceID: oldPairing.instanceID,
            homeLabel: oldPairing.homeLabel,
            relayEndpoint: oldPairing.relayEndpoint,
            fingerprint: "same-journal-replacement-certificate",
            clientCertPEM: "replacement-cert",
            clientKeyPEM: "replacement-key",
            caChainPEM: oldPairing.caChainPEM,
            relayEnrollment: oldPairing.relayEnrollment,
            localEndpoints: oldPairing.localEndpoints,
            pairedAt: oldPairing.pairedAt
        )
        try credentials.save(replacement)
        let recordAfterReplacement = try credentials.carriedPairingRecord()
        responseGate.release()
        let didCommitAnswer = try await answer.value
        #expect(!didCommitAnswer)

        #expect(confirmations.confirmedJournal == nil)
        #expect(try credentials.carriedPairingRecord() == recordAfterReplacement)
        #expect(!recordAfterReplacement.replacementOfferShown)
    }

    @Test func theAnswerBelongsToOneJournal() {
        let answered = pairing(instanceID: "journal-a")
        let other = pairing(instanceID: "journal-b")
        let store = InMemoryJournalMarkConfirmationStore(
            confirmedJournal: journalMarkConfirmationIdentity(for: answered),
            settled: true
        )

        let sameJournal = AppState.forSnapshot(initialTunnelPairing: answered, journalMarkConfirmationStore: store)
        let otherJournal = AppState.forSnapshot(initialTunnelPairing: other, journalMarkConfirmationStore: store)

        #expect(sameJournal.isJournalMarkConfirmed)
        #expect(!otherJournal.isJournalMarkConfirmed)
    }

    @Test func pairingAgainWithTheSameJournalNamesTheSameJournal() {
        var repaired = pairing()
        repaired = StoredPairing(
            instanceID: repaired.instanceID,
            homeLabel: repaired.homeLabel,
            relayEndpoint: repaired.relayEndpoint,
            fingerprint: "another-device-certificate",
            clientCertPEM: "another-cert",
            clientKeyPEM: "another-key",
            caChainPEM: repaired.caChainPEM,
            relayEnrollment: repaired.relayEnrollment,
            localEndpoints: repaired.localEndpoints,
            pairedAt: Date(timeIntervalSince1970: 1)
        )

        #expect(journalMarkConfirmationIdentity(for: repaired) == journalMarkConfirmationIdentity(for: pairing()))
        #expect(journalMarkConfirmationIdentity(for: pairing(instanceID: "journal-b")) != journalMarkConfirmationIdentity(for: pairing()))
    }

    @Test func aStoredPairingWhoseIDIsNotItsCAsIsHeldUntilAskedAgain() throws {
        let unbound = pairing(instanceID: "not-this-cas-id")
        #expect(!pairingIsBoundToItsCA(unbound))
        // The answer stored by an earlier version named the journal by its id and CA alone.
        let earlierAnswer = InMemoryJournalMarkConfirmationStore(
            confirmedJournal: try legacyConfirmationIdentity(for: unbound),
            settled: true
        )
        let state = AppState.forSnapshot(initialTunnelPairing: unbound, journalMarkConfirmationStore: earlierAnswer)

        #expect(!state.isJournalMarkConfirmed)

        // Answering keeps: it isn't asked a third time.
        earlierAnswer.confirm(journalMarkConfirmationIdentity(for: unbound))
        let afterRestart = AppState.forSnapshot(initialTunnelPairing: unbound, journalMarkConfirmationStore: earlierAnswer)
        #expect(afterRestart.isJournalMarkConfirmed)
    }

    @Test func aStoredPairingBoundToItsCAKeepsItsAnswer() throws {
        let bound = pairing(instanceID: try CertChain.journalID(ofCAChainPEM: testCACertPEM))
        #expect(pairingIsBoundToItsCA(bound))
        let earlierAnswer = InMemoryJournalMarkConfirmationStore(
            confirmedJournal: try legacyConfirmationIdentity(for: bound),
            settled: true
        )
        let state = AppState.forSnapshot(initialTunnelPairing: bound, journalMarkConfirmationStore: earlierAnswer)

        #expect(state.isJournalMarkConfirmed)
    }

    @Test func aPairingWithNoReadableCAIsHeld() {
        let unreadable = pairing(caChainPEM: "not a certificate")
        #expect(!pairingIsBoundToItsCA(unreadable))
        let store = InMemoryJournalMarkConfirmationStore(settled: false)
        let state = AppState.forSnapshot(initialTunnelPairing: unreadable, journalMarkConfirmationStore: store)

        #expect(!state.isJournalMarkConfirmed)
    }

    @Test func anUnboundPairingFromBeforeAnswersWereKeptIsNotSettledAsConfirmed() {
        let unbound = pairing(instanceID: "not-this-cas-id")
        let store = InMemoryJournalMarkConfirmationStore(settled: false)
        let state = AppState.forSnapshot(initialTunnelPairing: unbound, journalMarkConfirmationStore: store)

        #expect(!state.isJournalMarkConfirmed)
        #expect(store.settled)
    }

    private func legacyConfirmationIdentity(for pairing: StoredPairing) throws -> String {
        func opaque(_ parts: [String]) -> String {
            "sha256:" + SHA256.hash(data: Data(parts.joined(separator: "\u{1F}").utf8)).map { String(format: "%02x", $0) }.joined()
        }
        let certificates = try CertChain.certificates(fromPEM: pairing.caChainPEM)
        let chain = opaque(["journal-version-ca-chain-v1"] + certificates.map(CertChain.sha256Fingerprint(of:)))
        return opaque(["journal-mark-confirmation-v1", pairing.instanceID, chain])
    }

    @Test func confirmingAValidMarkRecordsTheAnswer() async throws {
        let store = InMemoryJournalMarkConfirmationStore(settled: true)
        let state = AppState.forSnapshot(initialTunnelPairing: pairing(), journalMarkConfirmationStore: store)
        let driver = JournalMarkConfirmationDriver()

        driver.confirm(appState: state)
        #expect(!state.isJournalMarkConfirmed)

        driver.startIfNeeded(
            for: .paired,
            deriveMark: { .uiTestSample }
        )
        try await waitUntil(timeout: .seconds(2)) {
            await MainActor.run {
                if case .valid = driver.phase { return true }
                return false
            }
        }
        driver.continueAnyway(appState: state)
        #expect(!state.isJournalMarkConfirmed)

        driver.confirm(appState: state)
        #expect(state.isJournalMarkConfirmed)
    }

    @Test func continuingAfterACheckThatCouldNotFinishRecordsTheAnswer() async throws {
        let store = InMemoryJournalMarkConfirmationStore(settled: true)
        let state = AppState.forSnapshot(initialTunnelPairing: pairing(), journalMarkConfirmationStore: store)
        let driver = JournalMarkConfirmationDriver()

        driver.startIfNeeded(
            for: .paired,
            deriveMark: { nil }
        )
        try await waitUntil(timeout: .seconds(2)) {
            await MainActor.run {
                if case .unverified = driver.phase { return true }
                return false
            }
        }
        driver.confirm(appState: state)
        #expect(!state.isJournalMarkConfirmed)

        driver.continueAnyway(appState: state)
        #expect(state.isJournalMarkConfirmed)
    }

    @Test func aNewPairingClearsTheAnswerBeforeItsCredentialIsSaved() async {
        let events = GateEventLog()
        let store = PairingStore(pairing: nil)
        let coordinator = makeCoordinator(store: store, outcomes: [pairing()], events: events)

        await coordinator.submitPairingLink(gateRelayPairLink)

        #expect(coordinator.state == .paired)
        #expect(events.entries == ["save", "clear"])
    }

    @Test func aSwitchClearsTheAnswerAfterItsCredentialIsDurable() async {
        let events = GateEventLog()
        let store = PairingStore(pairing: pairing(instanceID: "11111111-1111-1111-1111-111111111111"))
        let coordinator = makeCoordinator(
            store: store,
            outcomes: [pairing(instanceID: "22222222-2222-2222-2222-222222222222")],
            events: events
        )

        await coordinator.submitPairingLink(gateRelayPairLink)
        #expect(events.entries.isEmpty)
        await coordinator.confirmSwitch()

        #expect(coordinator.state == .switched)
        #expect(store.currentPairing?.instanceID == "22222222-2222-2222-2222-222222222222")
        #expect(store.saveCount == 1)
        #expect(events.entries == ["clear"])
    }

    @Test func pairingAgainWithTheSameJournalKeepsTheAnswer() async throws {
        let events = GateEventLog()
        let instanceID = "11111111-1111-1111-1111-111111111111"
        let store = PairingStore(pairing: pairing(instanceID: instanceID))
        let coordinator = makeCoordinator(store: store, outcomes: [pairing(instanceID: instanceID)], events: events)

        // Same journal is the CA pin on the link, not the instance id.
        await coordinator.submitPairingLink(try relayPairLink(caPEM: testCACertPEM))

        #expect(coordinator.state == .alreadyConnected)
        #expect(store.saveCount == 1)
        #expect(events.entries.isEmpty)
    }

    @Test func unpairingClearsTheAnswer() async {
        let events = GateEventLog()
        let coordinator = makeCoordinator(store: PairingStore(pairing: pairing()), outcomes: [], events: events)

        #expect(await coordinator.unpair())

        #expect(events.entries == ["clear"])
    }

    @Test func renderReadsAndImportFactsAvoidKeychainWhileDurableCommitDetectsExternalReplacement() async throws {
        let suiteName = "mark-gate-keychain-reads-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let stored = pairing()
        let backend = PairingStore(pairing: stored)
        let origins = JournalWebOriginStore(defaults: defaults)
        let webDataStore = JournalWebDataStoreController(origins: origins, cleanStore: { _ in true })
        let credentials = PairingCredentialStore(store: backend, webOriginStore: origins)
        let transport = FakeTunnelTransport(connection: .init(localPort: 34567, via: .relay))
        let tunnelOwner = TunnelLifecycleOwner(
            credentialStore: credentials,
            tokenRefresher: FakeTokenRefresher(ifNeededResults: [.notNeeded(stored)]).seam,
            makeTransport: { transport },
            pathMonitoringSource: NoopPathMonitoringSource(),
            probe: { _, _ in true },
            sleep: { _ in try await Task.sleep(for: .seconds(10)) }
        )
        tunnelOwner.start()
        try await waitUntil { tunnelOwner.presentedConnection == .connected }

        let markStore = InMemoryJournalMarkConfirmationStore(settled: true)
        let state = AppState.forSnapshot(
            initialTunnelPairing: stored,
            tunnelLifecycleOwner: tunnelOwner,
            journalMarkConfirmationStore: markStore,
            pairingStoring: backend,
            journalWebDataStore: webDataStore
        )
        #expect(state.credentialStore != nil)

        // Positive twin: durable revision read hits backend once (not twice).
        let loadsBeforeDurable = backend.loadCount
        let recordsBeforeDurable = backend.carriedRecordLoadCount
        let durableRev = try #require(state.currentDurablePairingRevision)
        #expect(durableRev == PairingCredentialRevision(from: stored))
        #expect(backend.loadCount == loadsBeforeDurable + 1)
        #expect(backend.carriedRecordLoadCount == recordsBeforeDurable + 1)

        // Connected + unconfirmed: 100 render/fact reads perform 0 backend loads.
        let loadsAfterWarm = backend.loadCount
        let recordsAfterWarm = backend.carriedRecordLoadCount
        for _ in 0..<100 {
            #expect(state.needsJournalMarkConfirmation)
            #expect(!state.isPairedIngestReady)
            #expect(state.importFacts.discoveryBinding == durableRev.revision)
        }
        #expect(backend.loadCount == loadsAfterWarm)
        #expect(backend.carriedRecordLoadCount == recordsAfterWarm)

        // Connected + confirmed: 100 render/fact reads perform 0 backend loads.
        #expect(state.recordJournalMarkConfirmed())
        let loadsAfterConfirm = backend.loadCount
        let recordsAfterConfirm = backend.carriedRecordLoadCount
        for _ in 0..<100 {
            #expect(!state.needsJournalMarkConfirmation)
            #expect(state.isPairedIngestReady)
            #expect(state.importFacts.discoveryBinding == durableRev.revision)
        }
        #expect(backend.loadCount == loadsAfterConfirm)
        #expect(backend.carriedRecordLoadCount == recordsAfterConfirm)

        // Disconnected: 100 render/fact reads perform 0 backend loads.
        await tunnelOwner.stop()
        let loadsAfterStop = backend.loadCount
        let recordsAfterStop = backend.carriedRecordLoadCount
        for _ in 0..<100 {
            #expect(!state.needsJournalMarkConfirmation)
            #expect(!state.isPairedIngestReady)
            _ = state.importFacts
        }
        #expect(backend.loadCount == loadsAfterStop)
        #expect(backend.carriedRecordLoadCount == recordsAfterStop)

        // External replacement in backing store is still rejected by recordJournalMarkConfirmed().
        let secondBackend = PairingStore(pairing: stored)
        let secondCreds = PairingCredentialStore(store: secondBackend, webOriginStore: origins)
        let secondTransport = FakeTunnelTransport(connection: .init(localPort: 34568, via: .relay))
        let secondOwner = TunnelLifecycleOwner(
            credentialStore: secondCreds,
            tokenRefresher: FakeTokenRefresher(ifNeededResults: [.notNeeded(stored)]).seam,
            makeTransport: { secondTransport },
            pathMonitoringSource: NoopPathMonitoringSource(),
            probe: { _, _ in true },
            sleep: { _ in try await Task.sleep(for: .seconds(10)) }
        )
        secondOwner.start()
        try await waitUntil { secondOwner.presentedConnection == .connected }
        defer { Task { await secondOwner.stop() } }

        let secondMarks = InMemoryJournalMarkConfirmationStore(settled: true)
        let secondState = AppState.forSnapshot(
            initialTunnelPairing: stored,
            tunnelLifecycleOwner: secondOwner,
            journalMarkConfirmationStore: secondMarks,
            pairingStoring: secondBackend,
            journalWebDataStore: webDataStore
        )
        #expect(secondState.needsJournalMarkConfirmation)

        let externalReplacement = StoredPairing(
            instanceID: stored.instanceID,
            homeLabel: stored.homeLabel,
            relayEndpoint: stored.relayEndpoint,
            fingerprint: "external-replaced-fp",
            clientCertPEM: "external-cert",
            clientKeyPEM: "external-key",
            caChainPEM: stored.caChainPEM,
            relayEnrollment: stored.relayEnrollment,
            localEndpoints: stored.localEndpoints,
            pairedAt: stored.pairedAt
        )
        try secondBackend.save(externalReplacement)
        #expect(!secondState.recordJournalMarkConfirmed())
        #expect(secondMarks.confirmedJournal == nil)
    }

    @Test func cachedMarkIdentityRefreshesAcrossPairingReevaluationAndPreservesObservation() async throws {
        let suiteName = "mark-gate-cached-obs-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let boundID = try CertChain.journalID(ofCAChainPEM: testCACertPEM)
        let bound = pairing(instanceID: boundID)
        let unbound = pairing(instanceID: "unbound-journal-id")
        let backend = PairingStore(pairing: bound)
        let origins = JournalWebOriginStore(defaults: defaults)
        let webDataStore = JournalWebDataStoreController(origins: origins, cleanStore: { _ in true })
        let credentials = PairingCredentialStore(store: backend, webOriginStore: origins)
        let transport = FakeTunnelTransport(connection: .init(localPort: 34569, via: .relay))
        let owner = TunnelLifecycleOwner(
            credentialStore: credentials,
            tokenRefresher: FakeTokenRefresher(ifNeededResults: [.notNeeded(bound), .notNeeded(bound), .notNeeded(unbound)]).seam,
            makeTransport: { transport },
            pathMonitoringSource: NoopPathMonitoringSource(),
            probe: { _, _ in true },
            sleep: { _ in try await Task.sleep(for: .seconds(10)) }
        )
        let marks = InMemoryJournalMarkConfirmationStore(settled: true)
        let state = AppState.forSnapshot(
            initialTunnelPairing: bound,
            tunnelLifecycleOwner: owner,
            journalMarkConfirmationStore: marks,
            pairingStoring: backend,
            journalWebDataStore: webDataStore
        )
        #expect(state.credentialStore != nil)
        #expect(owner.cachedPairingIsBoundToCA)
        #expect(owner.cachedJournalMarkIdentity == journalMarkConfirmationIdentity(for: bound))

        // Re-evaluating the same pairing rewrites @ObservationIgnored derived caches without firing isJournalMarkConfirmed.
        let spurious = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            #expect(!state.isJournalMarkConfirmed)
        } onChange: {
            spurious.withLock { $0 = true }
        }
        await owner.reevaluatePairing()
        #expect(!spurious.withLock { $0 })

        // Observing needsJournalMarkConfirmation fires on disconnected -> connected -> confirmed -> cleared.
        let connectedNotified = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            #expect(!state.needsJournalMarkConfirmation)
        } onChange: {
            connectedNotified.withLock { $0 = true }
        }
        owner.start()
        try await waitUntil { owner.presentedConnection == .connected }
        defer { Task { await owner.stop() } }
        #expect(connectedNotified.withLock { $0 })
        #expect(state.needsJournalMarkConfirmation)

        let confirmedNotified = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            #expect(state.needsJournalMarkConfirmation)
        } onChange: {
            confirmedNotified.withLock { $0 = true }
        }
        #expect(state.recordJournalMarkConfirmed())
        #expect(confirmedNotified.withLock { $0 })
        #expect(!state.needsJournalMarkConfirmation)

        let clearedNotified = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            #expect(!state.needsJournalMarkConfirmation)
        } onChange: {
            clearedNotified.withLock { $0 = true }
        }
        state.clearJournalMarkConfirmation()
        #expect(clearedNotified.withLock { $0 })
        #expect(state.needsJournalMarkConfirmation)

        // Switching to unbound pairing via reevaluatePairing updates cached identity and CA binding.
        try credentials.save(unbound)
        await owner.reevaluatePairing()
        #expect(!owner.cachedPairingIsBoundToCA)
        #expect(owner.cachedJournalMarkIdentity == journalMarkConfirmationIdentity(for: unbound))
    }

    private func makeCoordinator(
        store: PairingStore,
        outcomes: [StoredPairing],
        events: GateEventLog
    ) -> PairingCoordinator {
        let remaining = GateOutcomes(outcomes)
        let coordinator = PairingCoordinator(
            pair: { _, _, _ in try await remaining.next() },
            keychainStore: store,
            loadPairing: { try store.load() },
            savePairing: { pairing in
                events.record("save")
                try store.save(pairing)
            },
            relayEndpoint: { URL(string: "https://relay.test")! },
            deviceLabel: { "test mac" },
            clearJournalMarkConfirmation: { events.record("clear") },
            switchAsksMark: { false }
        )
        return coordinator
    }
}

private final class GateEventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    var entries: [String] { lock.withLock { recorded } }

    func record(_ entry: String) {
        lock.withLock { recorded.append(entry) }
    }
}

private actor GateOutcomes {
    private var outcomes: [StoredPairing]

    init(_ outcomes: [StoredPairing]) {
        self.outcomes = outcomes
    }

    func next() throws -> StoredPairing {
        guard !outcomes.isEmpty else { throw CancellationError() }
        return outcomes.removeFirst()
    }
}

// The same relay link the coordinator tests use; the scripted ceremony ignores its contents.
private let gateRelayPairLink = "https://go.solstone.app/p#0R0J6HB7H6NWVVR1VTPVXVYAZTXBW0938NKRKAYDXW00"

@Suite("Journal window waits for the mark answer")
@MainActor
struct JournalWindowMarkGateTests {
    @Test func theJournalWindowIsHeldOverAPairingUntilTheMarkIsConfirmed() {
        let live = ResolvedHomeBase.url("http://127.0.0.1:24680")

        #expect(AppState.journalWindowBase(
            homeBase: live, tunnelManaged: true, pairingHeld: true, journalMarkConfirmed: false
        ) == .held)
        #expect(AppState.journalWindowBase(
            homeBase: live, tunnelManaged: true, pairingHeld: true, journalMarkConfirmed: true
        ) == live)
        #expect(AppState.journalWindowBase(
            homeBase: .url("https://journal.example"), tunnelManaged: false, pairingHeld: false, journalMarkConfirmed: false
        ) == .url("https://journal.example"))
    }
}
