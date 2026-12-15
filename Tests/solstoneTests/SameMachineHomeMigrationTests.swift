// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import JournalMarkKit
import ServiceManagement
import SolstoneCore
import SolstoneSPL
import Testing
@testable import solstone

@Suite("Same-machine home migration", .serialized)
@MainActor
struct SameMachineHomeMigrationTests {
    @Test func remoteJournalDoesNotStartSameMachineFlow() async {
        let pairStart = PairStartRecorder(responses: [
            .failure(SameMachinePairStartFailure(kind: .transport, detail: "should not start"))
        ])
        let state = AppState.forLoginItemTest(
            config: AppConfig(
                serverURL: "https://journal.example",
                serverKey: "legacy-key",
                serviceMode: .external
            ),
            loginService: NoopLoginItemService(),
            sameMachinePairStart: { baseURL, deviceLabel in
                await pairStart.start(baseURL: baseURL, deviceLabel: deviceLabel)
            }
        )

        state.triggerSameMachineMigrationIfEligible()

        #expect(await pairStart.callCount == 0)
        #expect(state.sameMachineMigrationLastResult == nil)
    }

    @Test func launchTriggerFiresAtMostOncePerLaunch() async throws {
        let pairStart = PairStartRecorder(responses: [
            .failure(SameMachinePairStartFailure(kind: .httpStatus(400), detail: "refused")),
        ])
        let state = AppState.forLoginItemTest(
            config: loopbackRegisteredConfig(),
            loginService: NoopLoginItemService(),
            sameMachinePairStart: { baseURL, deviceLabel in
                await pairStart.start(baseURL: baseURL, deviceLabel: deviceLabel)
            }
        )

        state.triggerSameMachineMigrationIfEligible()
        try await waitUntil {
            await pairStart.callCount == 1
        }
        #expect(state.sameMachineMigrationLastResult == SameMachineHomePairingResult.failed(.pairStart(.httpStatus(400))))

        state.triggerSameMachineMigrationIfEligible()
        state.triggerSameMachineMigrationIfEligible()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(await pairStart.callCount == 1)
    }

    @Test func transientPairStartFailureRetriesAndCanSucceed() async throws {
        let adoptedPairing = pairing(instanceID: "home-instance")
        let store = PairingStore(pairing: nil)
        let pairStart = PairStartRecorder(responses: [
            .failure(SameMachinePairStartFailure(kind: .transport, detail: "journal starting")),
            .success(sameMachinePairStartResponse(pairLink: loopbackDirectPairLink)),
        ])
        let state = AppState.forLoginItemTest(
            config: loopbackRegisteredConfig(),
            loginService: NoopLoginItemService(),
            sameMachinePairStart: { baseURL, deviceLabel in
                await pairStart.start(baseURL: baseURL, deviceLabel: deviceLabel)
            },
            pairingStoring: store,
            pairingOperation: { _, _, _ in adoptedPairing },
            pairingLoad: { try store.load() },
            pairingSave: { try store.save($0) }
        )

        state.triggerSameMachineMigrationIfEligible()

        try await waitUntil(timeout: .seconds(3)) { @MainActor in
            state.sameMachineMigrationLastResult == .pairingStarted
        }
        #expect(await pairStart.callCount == 2)
        #expect(state.sameMachineHomeMigrationComplete)
    }

    @Test func existingDifferentPairingBlocksBeforePairStart() async {
        let pairStart = PairStartRecorder(responses: [
            .success(sameMachinePairStartResponse(pairLink: loopbackDirectPairLink))
        ])
        let submit = PairLinkSubmitRecorder(result: .switchConfirmPending)

        let result = await performSameMachineHomePairing(
            baseURL: ServiceMode.bundledServiceURL,
            existingPairing: .differentHomeHeld,
            startPairing: { baseURL, deviceLabel in
                await pairStart.start(baseURL: baseURL, deviceLabel: deviceLabel)
            },
            submitPairingLink: { link in
                await submit.submit(link)
            }
        )

        #expect(result == .failed(.differentHomeAlreadyPaired))
        #expect(await pairStart.callCount == 0)
        #expect(await submit.links.isEmpty)
    }

    @Test func exposesDerivedPairedHomeState() {
        let homeState = AppState.forSnapshot(initialTunnelPairing: pairing(
            localEndpoints: [
                LocalEndpoint(host: "192.168.1.10", port: 7657, scope: "lan"),
                LocalEndpoint(host: "127.0.0.1", port: 5015, scope: "local")
            ]
        ))
        let remoteState = AppState.forSnapshot(initialTunnelPairing: pairing(
            localEndpoints: [
                LocalEndpoint(host: "192.168.1.10", port: 7657, scope: "lan")
            ]
        ))

        #expect(homeState.isPairedHome)
        #expect(!remoteState.isPairedHome)
    }

    @Test func automaticAdoptionDoesNotAskTheOwnerToConfirmAMark() {
        // The adoption runs during launch after an upgrade. It re-uses the pairing ceremony to
        // take over a journal the owner already had linked here, so the mark question would land
        // unrequested and hold settings behind a modal.
        let driver = JournalMarkConfirmationDriver()
        let state = AppState.forSnapshot(initialTunnelPairing: pairing(
            localEndpoints: [LocalEndpoint(host: "127.0.0.1", port: 5015, scope: "local")]
        ))
        state.isAdoptingSameMachineHomeAutomatically = true

        driver.startIfNeeded(for: .paired, appState: state)

        #expect(!driver.isPresented)
    }

    @Test func ownerInitiatedSameMachinePairingStillConfirmsItsMark() {
        // Regression guard. Keying the exemption on "is a same-machine home" would silence the mark
        // on any pairing whose stored endpoints look local, which a peer controls. Only the
        // automatic adoption and Settings' own same-computer ceremony skip the question.
        let driver = JournalMarkConfirmationDriver()
        let state = AppState.forSnapshot(initialTunnelPairing: pairing(
            localEndpoints: [LocalEndpoint(host: "127.0.0.1", port: 5015, scope: "local")]
        ))
        #expect(state.isPairedHome)
        #expect(!state.isAdoptingSameMachineHomeAutomatically)

        driver.startIfNeeded(for: .paired, appState: state)

        #expect(driver.isPresented)
    }

    @Test func ownerRelinkAfterAFailedAutomaticAdoptionStillAsksForTheMark() async throws {
        // The adoption failed, so it landed no pairing of its own, and the owner then pressed
        // re-link. That pairing is theirs: if the adoption's mark exemption is still standing,
        // the mark is never asked, so it is never confirmed, and nothing is sent.
        let ownerPairing = pairing(
            instanceID: "home-instance",
            localEndpoints: [LocalEndpoint(host: "127.0.0.1", port: 1234, scope: "local")]
        )
        let store = PairingStore(pairing: nil)
        let pairStart = PairStartRecorder(responses: [
            .failure(SameMachinePairStartFailure(kind: .httpStatus(400), detail: "refused")),
            .success(sameMachinePairStartResponse(pairLink: loopbackDirectPairLink)),
        ])
        let state = AppState.forLoginItemTest(
            config: loopbackRegisteredConfig(),
            loginService: NoopLoginItemService(),
            sameMachinePairStart: { baseURL, deviceLabel in
                await pairStart.start(baseURL: baseURL, deviceLabel: deviceLabel)
            },
            pairingStoring: store,
            pairingOperation: { _, _, _ in ownerPairing },
            pairingLoad: { try store.load() },
            pairingSave: { try store.save($0) }
        )

        state.triggerSameMachineMigrationIfEligible()
        try await waitUntil {
            state.sameMachineMigrationLastResult == SameMachineHomePairingResult.failed(.pairStart(.httpStatus(400)))
        }

        let driver = JournalMarkConfirmationDriver()
        resetForJournalRelink(appState: state, journalMarkDriver: driver)
        let result = await performSameMachineHomePairing(
            baseURL: ServiceMode.bundledServiceURL,
            existingPairing: state.tunnelLifecycleOwner.sameMachineStoredPairingState,
            startPairing: { baseURL, deviceLabel in
                await pairStart.start(baseURL: baseURL, deviceLabel: deviceLabel)
            },
            submitPairingLink: { link in
                await state.pairingCoordinator.submitPairingLink(link)
                return state.pairingCoordinator.state
            }
        )
        #expect(result == .pairingStarted)
        #expect(store.savedPairings == [ownerPairing])

        driver.startIfNeeded(for: .paired, appState: state)

        #expect(driver.isPresented)
    }

    @Test func anAdoptionLeavesTheMarkQuestionForTheOwner() async throws {
        let adopted = pairing(instanceID: try CertChain.journalID(ofCAChainPEM: testCACertPEM))
        let store = PairingStore(pairing: nil)
        let pairStart = PairStartRecorder(responses: [
            .success(sameMachinePairStartResponse(pairLink: loopbackDirectPairLink)),
        ])
        let confirmation = InMemoryJournalMarkConfirmationStore(settled: true)
        let state = AppState.forLoginItemTest(
            config: loopbackRegisteredConfig(),
            loginService: NoopLoginItemService(),
            sameMachinePairStart: { baseURL, deviceLabel in
                await pairStart.start(baseURL: baseURL, deviceLabel: deviceLabel)
            },
            pairingStoring: store,
            pairingOperation: { _, _, _ in adopted },
            pairingLoad: { try store.load() },
            pairingSave: { try store.save($0) },
            journalMarkConfirmationStore: confirmation
        )
        state.journalMarkDeriver = { _ in .uiTestSample }

        state.triggerSameMachineMigrationIfEligible()
        try await waitUntil(timeout: .seconds(3)) { @MainActor in
            state.sameMachineMigrationLastResult == .pairingStarted
                && !state.isAdoptingSameMachineHomeAutomatically
        }

        #expect(state.isPairedHome)
        #expect(!state.isJournalMarkConfirmed)
    }

    @Test func aRefusedOwnerJournalIsNotRetried() async throws {
        let pairStart = PairStartRecorder(responses: [
            .failure(SameMachinePairStartFailure(kind: .notOwnJournal)),
        ])
        let state = AppState.forLoginItemTest(
            config: loopbackRegisteredConfig(),
            loginService: NoopLoginItemService(),
            sameMachinePairStart: { baseURL, deviceLabel in
                await pairStart.start(baseURL: baseURL, deviceLabel: deviceLabel)
            }
        )

        state.triggerSameMachineMigrationIfEligible()
        try await waitUntil {
            state.sameMachineMigrationLastResult == .failed(.pairStart(.notOwnJournal))
        }
        #expect(!state.isPairedHome)
        #expect(await pairStart.callCount == 1)
    }

    @Test func failedAutomaticAdoptionLeavesNoMarkExemptionStanding() async throws {
        let pairStart = PairStartRecorder(responses: [
            .failure(SameMachinePairStartFailure(kind: .httpStatus(400), detail: "refused")),
        ])
        let state = AppState.forLoginItemTest(
            config: loopbackRegisteredConfig(),
            loginService: NoopLoginItemService(),
            sameMachinePairStart: { baseURL, deviceLabel in
                await pairStart.start(baseURL: baseURL, deviceLabel: deviceLabel)
            }
        )

        state.triggerSameMachineMigrationIfEligible()
        try await waitUntil {
            state.sameMachineMigrationLastResult == SameMachineHomePairingResult.failed(.pairStart(.httpStatus(400)))
        }

        #expect(!state.isAdoptingSameMachineHomeAutomatically)
    }

    @Test func ownerPairingStopsAnAdoptionStillWaitingToRetry() async throws {
        // The adoption retries a journal that isn't answering yet. If the owner starts a pairing
        // in the meantime, a later retry must not re-arm the mark exemption under it.
        let pairStart = PairStartRecorder(responses: [
            .failure(SameMachinePairStartFailure(kind: .transport, detail: "journal starting")),
            .success(sameMachinePairStartResponse(pairLink: loopbackDirectPairLink)),
        ])
        let state = AppState.forLoginItemTest(
            config: loopbackRegisteredConfig(),
            loginService: NoopLoginItemService(),
            sameMachinePairStart: { baseURL, deviceLabel in
                await pairStart.start(baseURL: baseURL, deviceLabel: deviceLabel)
            }
        )

        state.triggerSameMachineMigrationIfEligible()
        try await waitUntil {
            await pairStart.callCount == 1
        }
        state.beginOwnerPairingAttempt()
        try await Task.sleep(for: .seconds(2))

        #expect(await pairStart.callCount == 1)
        #expect(!state.isAdoptingSameMachineHomeAutomatically)
    }

    @Test func ownerSameMachineLinkRecordsItsAttemptAndHowItEnded() async throws {
        let harness = DiagnosticEvidenceHarness()
        let ownerPairing = pairing(
            instanceID: "home-instance",
            localEndpoints: [LocalEndpoint(host: "127.0.0.1", port: 1234, scope: "local")]
        )
        let store = PairingStore(pairing: nil)
        let pairStart = PairStartRecorder(responses: [
            .failure(SameMachinePairStartFailure(kind: .httpStatus(400), detail: "refused")),
            .success(sameMachinePairStartResponse(pairLink: loopbackDirectPairLink)),
        ])
        let state = AppState.forLoginItemTest(
            config: loopbackRegisteredConfig(),
            loginService: NoopLoginItemService(),
            sameMachinePairStart: { baseURL, deviceLabel in
                await pairStart.start(baseURL: baseURL, deviceLabel: deviceLabel)
            },
            pairingStoring: store,
            pairingOperation: { _, _, _ in ownerPairing },
            pairingLoad: { try store.load() },
            pairingSave: { try store.save($0) },
            recorder: harness.recorder
        )
        state.triggerSameMachineMigrationIfEligible()
        try await waitUntil {
            state.sameMachineMigrationLastResult == SameMachineHomePairingResult.failed(.pairStart(.httpStatus(400)))
        }

        let driver = JournalMarkConfirmationDriver()
        let outcome = await runOwnerSameMachineLink(
            appState: state,
            journalMarkDriver: driver,
            startPairing: { baseURL, deviceLabel in
                await pairStart.start(baseURL: baseURL, deviceLabel: deviceLabel)
            }
        )
        driver.startIfNeeded(for: state.pairingCoordinator.state, appState: state)

        #expect(outcome.message == nil)
        #expect(driver.isPresented)
        #expect(await harness.entries().map(\.code) == [
            .pairingAdoptionStarted,
            .pairingAdoptionFailed,
            .pairingSameMachineStarted,
            .pairingSameMachinePaired,
        ])
    }

    @Test func ownerSameMachineLinkOnAnAlreadyLinkedMacSaysSo() async throws {
        let harness = DiagnosticEvidenceHarness()
        let homePairing = pairing(
            instanceID: "home-instance",
            localEndpoints: [LocalEndpoint(host: "127.0.0.1", port: 1234, scope: "local")]
        )
        let store = PairingStore(pairing: homePairing)
        let pairStart = PairStartRecorder(responses: [])
        let state = AppState.forLoginItemTest(
            config: AppConfig(serverURL: ServiceMode.bundledServiceURL, serviceMode: .bundled),
            loginService: NoopLoginItemService(),
            sameMachinePairStart: { baseURL, deviceLabel in
                await pairStart.start(baseURL: baseURL, deviceLabel: deviceLabel)
            },
            pairingStoring: store,
            pairingLoad: { try store.load() },
            pairingSave: { try store.save($0) },
            recorder: harness.recorder
        )

        let outcome = await runOwnerSameMachineLink(
            appState: state,
            journalMarkDriver: JournalMarkConfirmationDriver(),
            startPairing: { baseURL, deviceLabel in
                await pairStart.start(baseURL: baseURL, deviceLabel: deviceLabel)
            }
        )

        #expect(outcome.tone == .notice)
        #expect(outcome.message == UICopy.SAME_MACHINE_LINK_ALREADY_LINKED)
        #expect(await pairStart.callCount == 0)
        #expect(await harness.entries().map(\.code) == [
            .pairingSameMachineStarted,
            .pairingSameMachineAlreadyLinked,
        ])
    }

    @Test func pairStartRefusedReportsNotYetPairedAndCaptureContinues() async {
        let state = AppState.forSnapshot(config: loopbackRegisteredConfig())
        state.isRecording = true
        let pairStart = PairStartRecorder(responses: [
            .failure(SameMachinePairStartFailure(kind: .httpStatus(400), detail: "refused"))
        ])

        let result = await performSameMachineHomePairing(
            baseURL: ServiceMode.bundledServiceURL,
            existingPairing: .noneHeld,
            startPairing: { baseURL, deviceLabel in
                await pairStart.start(baseURL: baseURL, deviceLabel: deviceLabel)
            },
            submitPairingLink: { _ in
                Issue.record("pair client should not be invoked after pair-start refusal")
                return .paired
            }
        )

        #expect(result == .failed(.pairStart(.httpStatus(400))))
        #expect(!state.sameMachineHomeMigrationComplete)
        #expect(state.isRecording)
    }

    @Test func wrongLinkShapeReportsNotYetPairedAndCaptureContinues() async {
        let state = AppState.forSnapshot(config: loopbackRegisteredConfig())
        state.isRecording = true
        let pairStart = PairStartRecorder(responses: [
            .success(sameMachinePairStartResponse(pairLink: lanDirectPairLink))
        ])

        let result = await performSameMachineHomePairing(
            baseURL: ServiceMode.bundledServiceURL,
            existingPairing: .noneHeld,
            startPairing: { baseURL, deviceLabel in
                await pairStart.start(baseURL: baseURL, deviceLabel: deviceLabel)
            },
            submitPairingLink: { _ in
                Issue.record("pair client should not be invoked for wrong link shape")
                return .paired
            }
        )

        #expect(result == .failed(.linkShape(.lanCandidate)))
        #expect(!state.sameMachineHomeMigrationComplete)
        #expect(state.isRecording)
    }

    @Test func ceremonyRejectedReportsNotYetPairedAndCaptureContinues() async {
        let state = AppState.forSnapshot(config: loopbackRegisteredConfig())
        state.isRecording = true
        let pairStart = PairStartRecorder(responses: [
            .success(sameMachinePairStartResponse(pairLink: loopbackDirectPairLink))
        ])

        let result = await performSameMachineHomePairing(
            baseURL: ServiceMode.bundledServiceURL,
            existingPairing: .noneHeld,
            startPairing: { baseURL, deviceLabel in
                await pairStart.start(baseURL: baseURL, deviceLabel: deviceLabel)
            },
            submitPairingLink: { _ in .failed(.homeUnreachable) }
        )

        #expect(result == .failed(.ceremony(.failed(.homeUnreachable))))
        #expect(!state.sameMachineHomeMigrationComplete)
        #expect(state.isRecording)
    }

    @Test func loopbackRegisteredConfigMigratesAndAdoptsExistingPairedHome() async throws {
        let adoptedPairing = pairing(instanceID: "home-instance")
        let store = PairingStore(pairing: nil)
        let pairStart = PairStartRecorder(responses: [
            .success(sameMachinePairStartResponse(pairLink: loopbackDirectPairLink))
        ])
        let state = AppState.forLoginItemTest(
            config: loopbackRegisteredConfig(),
            loginService: NoopLoginItemService(),
            sameMachinePairStart: { baseURL, deviceLabel in
                await pairStart.start(baseURL: baseURL, deviceLabel: deviceLabel)
            },
            pairingStoring: store,
            pairingOperation: { _, _, _ in adoptedPairing },
            pairingLoad: { try store.load() },
            pairingSave: { try store.save($0) }
        )
        state.journalMarkDeriver = { _ in .uiTestSample }

        state.triggerSameMachineMigrationIfEligible()
        try await waitUntil {
            state.sameMachineMigrationLastResult == SameMachineHomePairingResult.pairingStarted
        }
        #expect(store.savedPairings == [adoptedPairing])
        #expect(state.isPairedHome)

        #expect(await pairStart.callCount == 1)
        #expect(state.config.serverURL == ServiceMode.bundledServiceURL)
        #expect(state.config.serverKey == "legacy-key")
        #expect(state.config.observerName == nil)
        #expect(state.config.serviceMode == .external)
        #expect(state.sameMachineHomeMigrationComplete)
    }

    @Test func journalLocationLabelReflectsPairedHomeAndBundledBase() {
        let bundledVariants = [ServiceMode.bundledServiceURL, "http://127.0.0.1:5015"]
        let remoteURL = "https://journal.example"

        // .pairedHome is always "this mac", regardless of retained serverURL.
        for url in [bundledVariants[0], bundledVariants[1], "http://127.0.0.1:49152", remoteURL, nil] as [String?] {
            #expect(isSameMacJournalDoor(sameMachineStoredPairingState: .pairedHome, serverURL: url))
            #expect(journalLocationLabel(
                isSameMacJournalDoor: isSameMacJournalDoor(
                    sameMachineStoredPairingState: .pairedHome,
                    serverURL: url
                )
            ) == UICopy.JOURNAL_MODE_THIS_MAC_LABEL)
        }

        // Legacy unpaired .noneHeld falls back to bundled serverURL only.
        for bundled in bundledVariants {
            #expect(isSameMacJournalDoor(sameMachineStoredPairingState: .noneHeld, serverURL: bundled))
            #expect(journalLocationLabel(
                isSameMacJournalDoor: isSameMacJournalDoor(
                    sameMachineStoredPairingState: .noneHeld,
                    serverURL: bundled
                )
            ) == UICopy.JOURNAL_MODE_THIS_MAC_LABEL)
        }
        for url in [remoteURL, nil] as [String?] {
            #expect(!isSameMacJournalDoor(sameMachineStoredPairingState: .noneHeld, serverURL: url))
            #expect(journalLocationLabel(
                isSameMacJournalDoor: isSameMacJournalDoor(
                    sameMachineStoredPairingState: .noneHeld,
                    serverURL: url
                )
            ) == UICopy.JOURNAL_MODE_ANOTHER_MACHINE_LABEL)
        }

        // .differentHomeHeld and .unavailable never treat a retained bundled serverURL as this Mac.
        for state in [SameMachineStoredPairingState.differentHomeHeld, .unavailable] {
            for url in [bundledVariants[0], bundledVariants[1], remoteURL, nil] as [String?] {
                #expect(!isSameMacJournalDoor(sameMachineStoredPairingState: state, serverURL: url))
                #expect(journalLocationLabel(
                    isSameMacJournalDoor: isSameMacJournalDoor(
                        sameMachineStoredPairingState: state,
                        serverURL: url
                    )
                ) == UICopy.JOURNAL_MODE_ANOTHER_MACHINE_LABEL)
            }
        }
    }

    @Test func sameMacDoorBooleanMatchesLocationLabelForDisconnectedLoopback() {
        let state = AppState.forSnapshot(initialTunnelPairing: pairing())
        let isSameMac = isSameMacJournalDoor(
            sameMachineStoredPairingState: state.tunnelLifecycleOwner.sameMachineStoredPairingState,
            serverURL: state.config.serverURL
        )
        #expect(isSameMac)
        #expect(journalLocationLabel(isSameMacJournalDoor: isSameMac) == UICopy.JOURNAL_MODE_THIS_MAC_LABEL)
        #expect(state.tunnelLifecycleOwner.state == .disconnected)
    }

    @Test func pairedHomePairingResultTextRequiresCompletedMigration() {
        #expect(pairingResultText(
            for: .paired,
            isPairedHome: true,
            sameMachineHomeMigrationComplete: false
        ) == nil)
        #expect(pairingResultText(
            for: .paired,
            isPairedHome: true,
            sameMachineHomeMigrationComplete: true
        ) == "paired ✓")
    }

    @Test func sameMachineCeremonyShowsResultOncePairedHomeIsStored() async throws {
        let remotePairing = pairing(
            instanceID: "remote-home",
            localEndpoints: [
                LocalEndpoint(host: "192.168.1.10", port: 7657, scope: "lan")
            ]
        )
        let homePairing = pairing(instanceID: "home-instance")
        let store = PairingStore(pairing: remotePairing)
        let initialTransport = FakeTunnelTransport()
        initialTransport.armConnectGate()
        let replacementTransport = FakeTunnelTransport()
        let transportFactory = FakeTransportFactory([initialTransport, replacementTransport])
        let owner = TunnelLifecycleOwner(
            keychainStore: store,
            loadPairing: { try store.load() },
            tokenRefresher: FakeTokenRefresher(ifNeededResults: [.notNeeded(remotePairing)]).seam,
            makeTransport: { transportFactory.make() },
            pathMonitoringSource: NoopPathMonitoringSource()
        )
        let coordinator = PairingCoordinator(
            pair: { _, _, _ in homePairing },
            keychainStore: store,
            loadPairing: { try store.load() },
            savePairing: { try store.save($0) },
            reactivate: { await owner.reevaluatePairing() },
            ownerState: { owner.state },
            relayEndpoint: { URL(string: "https://relay.test")! },
            deviceLabel: { "test mac" }
        )

        owner.start()
        try await waitUntil {
            initialTransport.pendingConnectCount == 1
        }
        try store.delete()

        await coordinator.submitPairingLink(loopbackDirectPairLink)

        #expect(coordinator.state == .paired)
        #expect(owner.isPairedHome)
        #expect(pairingResultText(
            for: coordinator.state,
            isPairedHome: owner.isPairedHome,
            sameMachineHomeMigrationComplete: owner.isPairedHome
        ) == "paired ✓")

        initialTransport.releaseNextConnect()
        await owner.stop()
    }
}

private func loopbackRegisteredConfig() -> AppConfig {
    AppConfig(
        serverURL: ServiceMode.bundledServiceURL,
        serverKey: "legacy-key",
        serviceMode: .external
    )
}

private func sameMachinePairStartResponse(pairLink: String) -> SameMachinePairStartResponse {
    SameMachinePairStartResponse(
        nonce: "nonce-1",
        pairLink: pairLink,
        expiresIn: 300,
        deviceLabel: "test mac",
        caFingerprint: "ca-fingerprint"
    )
}

@MainActor
private final class NoopLoginItemService: LoginItemService {
    var watchdogStatus: SMAppService.Status = .notRegistered
    var mainAppStatus: SMAppService.Status = .notRegistered

    func registerWatchdog() throws {}
    func unregisterWatchdog() throws {}
    func unregisterWatchdogAwaitingCompletion() async throws {}
    func unregisterMainApp() throws {}
}
