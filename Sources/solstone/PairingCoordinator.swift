// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import Observation
import SolstoneCore
import SolstoneSPL
import os

private let pairingLog = Logger(subsystem: SolstoneLogSubsystem.observerSPL, category: "pairing")

enum PairingFlowState: Equatable, Sendable {
    case idle
    case pairing
    case switchConfirmPending
    /// A switch's ceremony finished. Its pairing is held in memory and the owner is being asked
    /// about its mark. The pairing already stored stays in use.
    case switchMarkPending
    /// The owner said no to a held pairing's mark, or cancelled when it couldn't be worked out.
    /// Nothing changed.
    case switchDeclined
    case paired
    case alreadyConnected
    case switched
    case saveFailed
    case failed(PairingFailure)
}

/// The pairing a switch's ceremony produced, kept in memory until the owner answers about its mark.
struct HeldSwitch: Equatable, Sendable {
    let attempt: UUID
    let pairing: StoredPairing
}

enum PairingFailure: Equatable, Sendable {
    case staleLink
    case homeUnreachable
    case relayUnauthorized
    case instanceMismatch
    case network
    case connectionDropped
    case invalidLink(String)
    case localSetup
    /// macOS would not let the app reach the local network: Local Network access is off.
    case localNetworkDenied
}

@MainActor
@Observable
final class PairingCoordinator {
    typealias PairOperation = @Sendable (PairURL, String, URL) async throws -> StoredPairing
    typealias LoadPairing = @Sendable () throws -> StoredPairing?
    typealias SavePairing = @Sendable (StoredPairing) throws -> Void
    typealias Reactivate = @MainActor @Sendable () async -> Void
    typealias OwnerState = @MainActor @Sendable () -> TunnelLifecycleState
    typealias RelayEndpointSource = @Sendable () -> URL
    typealias DeviceLabelSource = @Sendable () -> String
    typealias ClearLastSuccessfulJournalContact = @MainActor @Sendable () -> Void
    typealias ClearJournalMarkConfirmation = @MainActor @Sendable () -> Void
    /// A new pairing starts every source's first setup again for the journal paired now.
    typealias RestartSourcesFirstSetup = @MainActor @Sendable () async -> Void
    typealias RetireOwnCredential = @MainActor @Sendable (StoredPairing, String) async -> Bool
    typealias FenceOrdinaryTraffic = @MainActor @Sendable (StoredPairing) async -> Void
    typealias EndSelfRetirement = @MainActor @Sendable () -> Void
    typealias SwitchAsksMark = @MainActor @Sendable () -> Bool

    private(set) var state: PairingFlowState = .idle {
        didSet {
            // A held pairing lives only while its question is open, so no later state can commit it.
            if state != .switchMarkPending { heldSwitch = nil }
            // Every refusal leaves its reason in the log, including one that never dialled.
            if case .failed(let failure) = state {
                pairingLog.notice("pairing failed reason=\(failure.axToken, privacy: .public)")
            }
        }
    }
    /// Never written anywhere. Quitting loses it, and the stored pairing simply carries on.
    private(set) var heldSwitch: HeldSwitch?
    private(set) var pendingMigrationDecision: CarriedPairingDecision?
    private(set) var replacementTargets: [CarriedPairingClientRow] = []
    private(set) var replacementOfferVisible = false
    private(set) var replacementPickerVisible = false
    private(set) var selectedReplacementCID: String?
    private(set) var migrationDecisionState: String?
    private(set) var replacementListUnavailable = false
    private(set) var replacementTargetMissing = false
    /// The one address a failed ceremony dialed, when the link named exactly one.
    private(set) var failedAddress: String?

    @ObservationIgnored
    private let pair: PairOperation
    @ObservationIgnored
    private let loadPairing: LoadPairing
    @ObservationIgnored
    private let savePairing: @Sendable (StoredPairing) throws -> Void
    @ObservationIgnored
    @ObservationIgnored
    private let reactivate: Reactivate
    @ObservationIgnored
    private let ownerState: OwnerState
    @ObservationIgnored
    private let relayEndpoint: RelayEndpointSource
    @ObservationIgnored
    private let deviceLabel: DeviceLabelSource
    @ObservationIgnored
    private let clearLastSuccessfulJournalContact: ClearLastSuccessfulJournalContact
    @ObservationIgnored
    private let clearJournalMarkConfirmation: ClearJournalMarkConfirmation
    @ObservationIgnored
    private let restartSourcesFirstSetup: RestartSourcesFirstSetup
    @ObservationIgnored
    private let retireOwnCredential: RetireOwnCredential
    @ObservationIgnored
    private let endSelfRetirement: EndSelfRetirement
    @ObservationIgnored
    private let credentialStore: PairingCredentialStore?
    @ObservationIgnored
    private let fenceOrdinaryTraffic: FenceOrdinaryTraffic
    @ObservationIgnored
    private let carriedPairingControl: any CarriedPairingControlRequesting
    @ObservationIgnored
    private let localPort: @MainActor @Sendable () -> Int?
    @ObservationIgnored
    private let switchAsksMark: SwitchAsksMark
    @ObservationIgnored
    private var pendingSwitchLink: PairURL?
    /// Whether the latest ceremony came from Settings' same-computer link.
    private(set) var lastSubmissionWasSameComputer = false
    @ObservationIgnored
    private let classifiedLog: any ClassifiedLogSinking
    @ObservationIgnored
    private var freshPairMarkConfirmed = false
    @ObservationIgnored
    private var inFlightFreshPairEligibility: (revision: PairingCredentialRevision, attempt: String)?
    @ObservationIgnored
    private var supportingAttempt: (id: UUID, handoffID: UUID)?

    var tunnelState: TunnelLifecycleState {
        ownerState()
    }

    init(
        pair: PairOperation? = nil,
        clientInfo: SPLClientInfo = SPLRuntime.clientInfo,
        keychainStore: any PairingStoring = SPLPairingKeychain.store(),
        credentialStore: PairingCredentialStore? = nil,
        loadPairing: LoadPairing? = nil,
        savePairing: SavePairing? = nil,
        reactivate: @escaping Reactivate = {},
        ownerState: @escaping OwnerState = { .disconnected },
        relayEndpoint: @escaping RelayEndpointSource = { SPLPairingDefaults.relayEndpointURL },
        deviceLabel: @escaping DeviceLabelSource = { SPLPairingDefaults.deviceLabel },
        clearLastSuccessfulJournalContact: @escaping ClearLastSuccessfulJournalContact = {},
        clearJournalMarkConfirmation: @escaping ClearJournalMarkConfirmation = {},
        restartSourcesFirstSetup: @escaping RestartSourcesFirstSetup = {},
        retireOwnCredential: @escaping RetireOwnCredential = { _, _ in true },
        endSelfRetirement: @escaping EndSelfRetirement = {},
        fenceOrdinaryTraffic: @escaping FenceOrdinaryTraffic = { _ in },
        carriedPairingControl: any CarriedPairingControlRequesting = URLSessionCarriedPairingControlClient(),
        localPort: @escaping @MainActor @Sendable () -> Int? = { nil },
        switchAsksMark: @escaping SwitchAsksMark = { true },
        classifiedLog: any ClassifiedLogSinking = LoggerClassifiedLogSink(logger: pairingLog)
    ) {
        let store = credentialStore ?? PairingCredentialStore(store: keychainStore)
        self.credentialStore = store
        self.pair = pair ?? { pairURL, deviceLabel, relayEndpoint in
            try await PairClient(clientInfo: clientInfo).pair(pairURL: pairURL, deviceLabel: deviceLabel, relayEndpoint: relayEndpoint)
        }
        self.loadPairing = loadPairing ?? { try store.load() }
        if let savePairing {
            self.savePairing = savePairing
        } else {
            self.savePairing = { try store.saveFreshPair($0) }
        }
        self.reactivate = reactivate
        self.ownerState = ownerState
        self.relayEndpoint = relayEndpoint
        self.deviceLabel = deviceLabel
        self.clearLastSuccessfulJournalContact = clearLastSuccessfulJournalContact
        self.clearJournalMarkConfirmation = clearJournalMarkConfirmation
        self.restartSourcesFirstSetup = restartSourcesFirstSetup
        self.retireOwnCredential = retireOwnCredential
        self.endSelfRetirement = endSelfRetirement
        self.fenceOrdinaryTraffic = fenceOrdinaryTraffic
        self.carriedPairingControl = carriedPairingControl
        self.localPort = localPort
        self.switchAsksMark = switchAsksMark
        self.classifiedLog = classifiedLog
    }

    static func linkNamesJournal(_ pairURL: PairURL, of stored: StoredPairing) -> Bool {
        let certificates: [SecCertificate]
        do {
            certificates = try CertChain.certificates(fromPEM: stored.caChainPEM)
        } catch {
            return false
        }
        for certificate in certificates {
            if CertChain.pinMatches(certificate: certificate, pin: pairURL.caPin) {
                return true
            }
        }
        return false
    }

    func cancelSupportingPairing(handoffID: UUID) {
        guard supportingAttempt?.handoffID == handoffID else { return }
        supportingAttempt = nil
        if state == .pairing { state = .idle }
    }

    /// This fresh local handoff may not replace an owner's held credential.
    func submitSupportingPairingLink(
        _ rawLink: String,
        handoffID: UUID,
        expectedInstanceID: String,
        expectedCAFingerprint: String,
        while operationIsCurrent: @escaping @MainActor () -> Bool
    ) async {
        guard state != .pairing, operationIsCurrent(), !Task.isCancelled,
              let credentialStore else { return }
        let pairURL: PairURL
        let generation: UInt64
        do {
            pairURL = try parsePairURL(rawLink)
            if let existing = try credentialStore.load() {
                #if SOLSTONE_SPL2
                if existing.isKeyed {
                    state = .failed(.localSetup)
                }
                #endif
                return
            }
            guard credentialStore.admission(for: nil) == .absent else { return }
            generation = credentialStore.pairingGeneration
        } catch {
            state = .failed(.localSetup)
            return
        }
        let id = UUID()
        supportingAttempt = (id, handoffID)
        state = .pairing
        failedAddress = nil
        func current() -> Bool {
            supportingAttempt?.id == id && operationIsCurrent() && !Task.isCancelled
        }
        defer {
            if supportingAttempt?.id == id {
                supportingAttempt = nil
                if state == .pairing { state = .idle }
            }
        }
        let result: StoredPairing
        do {
            let label = await SPLPairingDefaults.deviceLabelOffMainThread(deviceLabel)
            result = try await pair(pairURL, label, relayEndpoint())
        } catch {
            guard current() else { return }
            state = .failed(Self.failure(for: error))
            return
        }
        guard current() else { return }
        guard result.instanceID == expectedInstanceID,
              caChainContainsFingerprint(caChainPEM: result.caChainPEM,
                                         expectedLowerHex: expectedCAFingerprint) else {
            state = .failed(.instanceMismatch)
            return
        }
        let revision = PairingCredentialRevision(from: result)
        do {
            // Keep admission and the conditional commit in one MainActor turn.
            // Security calls are synchronous; this is not a wall-clock deadline.
            try credentialStore.saveFreshPairIfAbsent(result, expectedGeneration: generation)
            guard current(), let saved = try credentialStore.load(),
                  PairingCredentialRevision(from: saved) == revision else { return }
            let expectedRecord = try credentialStore.carriedPairingRecord()
            var record = expectedRecord
            record.freshPairObligation = revision
            record.freshPairIntent = nil
            record.freshPairEligibilityAttempt = nil
            record.replacementOfferID = nil
            record.replacementOfferShown = false
            record.decision = nil
            record.invalidation = nil
            try credentialStore.saveCarriedPairingRecord(record, expected: expectedRecord, whilePairing: revision)
        } catch {
            guard current() else { return }
            state = .saveFailed
            return
        }
        guard current(), let saved = try? credentialStore.load(),
              PairingCredentialRevision(from: saved) == revision else { return }
        clearJournalMarkConfirmation()
        clearLastSuccessfulJournalContact()
        await restartSourcesFirstSetup()
        guard current(), let saved = try? credentialStore.load(),
              PairingCredentialRevision(from: saved) == revision else { return }
        await reactivate()
        guard current(), let saved = try? credentialStore.load(),
              PairingCredentialRevision(from: saved) == revision else { return }
        state = .paired
        _ = refreshPendingActions(markConfirmed: false)
    }

    /// `sameComputer` is only for Settings' same-computer link, after it has verified the link's
    /// shape. Every other submission resets it, so the exemption from asking can't outlive that
    /// ceremony or reach a link somebody pasted.
    func submitPairingLink(_ rawLink: String, sameComputer: Bool = false) async {
        guard state != .pairing else { return }
        lastSubmissionWasSameComputer = sameComputer
        pendingSwitchLink = nil
        failedAddress = nil

        let pairURL: PairURL
        do {
            pairURL = try parsePairURL(rawLink)
        } catch let error as PairURLError {
            state = .failed(.invalidLink(Self.invalidLinkReason(error)))
            return
        } catch {
            state = .failed(.invalidLink(MacStrings.macos_app_pairinglinkismalformed()))
            return
        }

        let stored: StoredPairing?
        do {
            stored = try loadPairing()
        } catch {
            pairingLog.error("pairing load failed before ceremony: \(String(describing: type(of: error)), privacy: .public)")
            state = .failed(.localSetup)
            return
        }

        guard let stored else {
            guard let newPairing = await runCeremony(pairURL) else { return }
            await activate(newPairing, successState: .paired)
            return
        }

        #if SOLSTONE_SPL2
        if stored.isKeyed {
            state = .failed(.localSetup)
            return
        }
        #endif

        if Self.linkNamesJournal(pairURL, of: stored) {
            guard let newPairing = await runCeremony(pairURL) else { return }
            // A link pin is only a pre-ceremony hint. Custody and the mark answer
            // use the full instance + CA identity returned by the ceremony.
            guard journalMarkConfirmationIdentity(for: stored) == journalMarkConfirmationIdentity(for: newPairing) else {
                state = .failed(.instanceMismatch)
                return
            }
            guard let invalidation = await beginInvalidation(for: stored),
                  await retireInvalidatedCredential(stored, invalidation: invalidation) else { return }
            await activate(newPairing, successState: .alreadyConnected, invalidation: invalidation)
        } else {
            pendingSwitchLink = pairURL
            state = .switchConfirmPending
        }
    }

    #if SOLSTONE_SPL2
    func submitKeyedPairingLink(
        _ rawLink: Data,
        sameComputer: Bool = false,
        expectedJID: String? = nil,
        expectedCAFingerprint: String? = nil
    ) async {
        guard state != .pairing else { return }
        lastSubmissionWasSameComputer = sameComputer
        pendingSwitchLink = nil
        failedAddress = nil

        guard let credentialStore, let slot = credentialStore.keyedSlot else {
            state = .failed(.localSetup)
            return
        }
        do {
            guard try credentialStore.load() == nil,
                  try credentialStore.carriedPairingRecord().invalidation == nil else {
                state = .failed(.localSetup)
                return
            }
        } catch {
            state = .failed(.localSetup)
            return
        }

        state = .pairing
        let label = await SPLPairingDefaults.deviceLabelOffMainThread(deviceLabel)
        let wipedLink = WipedBytes(copying: rawLink)
        final class CancelBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false
            func cancel() { lock.withLock { value = true } }
            var isCancelled: Bool { lock.withLock { value } }
        }
        let cancelBox = CancelBox()

        do {
            _ = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<KeyedPairingSlot.Snapshot, Error>) in
                    SPLFFI.queue.async {
                        defer { wipedLink.wipe() }
                        var copy: Data
                        if let base = wipedLink.baseAddress, wipedLink.count > 0 {
                            copy = Data(bytes: base, count: wipedLink.count)
                        } else {
                            copy = Data()
                        }
                        defer { wipeDataInPlace(&copy) }
                        do {
                            let vacancy = try slot.current()
                            let staged = try slot.issue(
                                replacing: vacancy,
                                link: copy,
                                label: label,
                                expectedJID: expectedJID,
                                expectedCAFingerprint: expectedCAFingerprint,
                                cancelled: { cancelBox.isCancelled }
                            )
                            continuation.resume(returning: staged)
                        } catch {
                            continuation.resume(throwing: error)
                        }
                    }
                }
            } onCancel: {
                cancelBox.cancel()
            }
        } catch KeyedStorageError.wrongJournal {
            state = .failed(.instanceMismatch)
            return
        } catch KeyedStorageError.cancelled {
            state = .idle
            return
        } catch {
            state = .failed(.localSetup)
            return
        }

        do {
            _ = try credentialStore.load()
        } catch {
            state = .saveFailed
            return
        }
        await reactivate()
        state = .paired
    }
    #endif

    func recordInvalidLink(reason: String) {
        state = .failed(.invalidLink(reason))
    }

    func confirmSwitch() async {
        guard case .switchConfirmPending = state, let link = pendingSwitchLink else {
            return
        }
        guard let newPairing = await runCeremony(link) else {
            return
        }
        // The mark comes from the new pairing's CA on this device, so asking needs nothing stored.
        // The paths that don't ask commit now.
        guard switchAsksMark() else {
            await commitSwitch(to: newPairing)
            return
        }
        pendingSwitchLink = nil
        heldSwitch = HeldSwitch(attempt: UUID(), pairing: newPairing)
        state = .switchMarkPending
    }

    /// The owner said yes, or continued when the mark couldn't be worked out. `recordAnswer` runs
    /// once the new credential is durable and before anything starts using it, so the owner isn't
    /// asked about it again.
    func commitHeldSwitch(attempt: UUID, recordAnswer: @escaping @MainActor (StoredPairing) -> Void) async {
        guard state == .switchMarkPending, let held = heldSwitch, held.attempt == attempt else { return }
        state = .pairing
        await commitSwitch(to: held.pairing, recordAnswer: recordAnswer)
    }

    /// The owner said no. The held pairing is dropped, and nothing is retired anywhere.
    @discardableResult
    func declineHeldSwitch(attempt: UUID) -> Bool {
        guard state == .switchMarkPending, heldSwitch?.attempt == attempt else { return false }
        state = .switchDeclined
        return true
    }

    /// The question for this attempt went away without an answer: settings closed, or its sheet
    /// was dismissed. Another attempt's held pairing stays.
    func abandonHeldSwitch(attempt: UUID?) {
        guard state == .switchMarkPending, let attempt, heldSwitch?.attempt == attempt else { return }
        state = .idle
    }

    /// `not changed` answers the moment it follows, so it doesn't outlive settings.
    func clearSwitchDeclined() {
        guard state == .switchDeclined else { return }
        state = .idle
    }

    /// An old pairing's retirement has begun and hasn't finished, so its mark no longer stands.
    var hasOpenInvalidation: Bool {
        guard let credentialStore, let record = try? credentialStore.carriedPairingRecord() else { return false }
        return record.invalidation != nil
    }

    private func commitSwitch(
        to newPairing: StoredPairing,
        recordAnswer: (@MainActor (StoredPairing) -> Void)? = nil
    ) async {
        let stored: StoredPairing
        do {
            guard let loaded = try loadPairing() else {
                // The old pairing went away during the question, so there's nothing to retire and
                // the owner's yes still stands.
                if let recordAnswer {
                    await activate(newPairing, successState: .switched, recordAnswer: recordAnswer)
                } else {
                    state = .failed(.localSetup)
                }
                return
            }
            stored = loaded
            #if SOLSTONE_SPL2
            if stored.isKeyed {
                state = .failed(.localSetup)
                return
            }
            #endif
        } catch {
            pairingLog.error("pairing load failed during switch confirmation: \(String(describing: type(of: error)), privacy: .public)")
            state = .failed(.localSetup)
            return
        }
        guard let invalidation = await beginInvalidation(for: stored),
              await retireInvalidatedCredential(stored, invalidation: invalidation) else { return }
        await activate(newPairing, successState: .switched, invalidation: invalidation, recordAnswer: recordAnswer)
    }

    func cancelSwitch() {
        pendingSwitchLink = nil
        state = .idle
    }

    func unpair() async -> Bool {
        guard state != .pairing else { return false }
        state = .pairing
        let stored: StoredPairing?
        var credentialUnreadable = false
        do {
            stored = try loadPairing()
        } catch {
            // An unreadable credential has no identity to invalidate or retire,
            // but the owner asked to unpair: remove whatever is stored.
            pairingLog.error("pairing load failed before unpair: \(String(describing: type(of: error)), privacy: .public)")
            stored = nil
            credentialUnreadable = true
        }
        if let stored {
            guard let credentialStore else {
                state = .failed(.localSetup)
                return false
            }
            #if SOLSTONE_SPL2
            if stored.keyed?.phase == .unconfirmed {
                do {
                    if let slot = credentialStore.keyedSlot {
                        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                            SPLFFI.queue.async {
                                do {
                                    let snap = try slot.current()
                                    if snap.phase == .unconfirmed, snap.binding?.handle == stored.keyed?.handle {
                                        _ = try slot.change(snap, .discard)
                                    } else if snap.phase != .vacant {
                                        throw KeyedStorageError.staleRevision
                                    }
                                    continuation.resume()
                                } catch {
                                    continuation.resume(throwing: error)
                                }
                            }
                        }
                    }
                    try await Task.detached { try credentialStore.delete() }.value
                } catch {
                    pairingLog.error("unconfirmed keyed pairing discard failed: \(String(describing: type(of: error)), privacy: .public)")
                    state = .failed(.localSetup)
                    return false
                }
                endSelfRetirement()
                pendingSwitchLink = nil
                clearJournalMarkConfirmation()
                clearLastSuccessfulJournalContact()
                await reactivate()
                state = .idle
                return true
            }
            #endif
            guard let invalidation = await beginInvalidation(for: stored),
                  await retireInvalidatedCredential(stored, invalidation: invalidation) else { return false }
            do {
                do {
                    try await Task.detached { try credentialStore.delete(after: invalidation) }.value
                } catch PairingCredentialStoreError.staleGeneration {
                    #if SOLSTONE_SPL2
                    guard stored.isKeyed, isCredentialConfirmedAbsent(credentialStore) else {
                        throw PairingCredentialStoreError.staleGeneration
                    }
                    var attempted = (try? credentialStore.carriedPairingRecord())?.invalidation ?? invalidation
                    attempted.remoteRetirementAttempted = true
                    attempted.remoteRetirementConfirmed = true
                    try credentialStore.updateInvalidation(attempted)
                    #else
                    throw PairingCredentialStoreError.staleGeneration
                    #endif
                }
                var completed = (try? credentialStore.carriedPairingRecord())?.invalidation ?? invalidation
                completed.credentialCleanupPending = false
                try credentialStore.updateInvalidation(completed)
                try credentialStore.clearInvalidation(
                    operationID: completed.operationID,
                    fingerprint: completed.fingerprint,
                    revision: completed.revision,
                    expectedCurrentPairing: nil
                )
            } catch {
                pairingLog.error("pairing delete or invalidation cleanup failed: \(String(describing: type(of: error)), privacy: .public)")
                endSelfRetirement()
                state = .failed(.localSetup)
                return false
            }
        } else if let credentialStore {
            do {
                let record = credentialUnreadable ? nil : try credentialStore.carriedPairingRecord()
                if let record, let invalidation = record.invalidation {
                    guard invalidation.remoteRetirementAttempted else {
                        state = .failed(.localSetup)
                        return false
                    }
                    var completed = invalidation
                    completed.credentialCleanupPending = false
                    try credentialStore.updateInvalidation(completed)
                    try credentialStore.clearInvalidation(
                        operationID: completed.operationID,
                        fingerprint: completed.fingerprint,
                        revision: completed.revision,
                        expectedCurrentPairing: nil
                    )
                }
                try await Task.detached { try credentialStore.delete() }.value
            } catch {
                pairingLog.error("pairing delete failed without a readable credential: \(String(describing: type(of: error)), privacy: .public)")
                endSelfRetirement()
                state = .failed(.localSetup)
                return false
            }
        }
        endSelfRetirement()
        pendingSwitchLink = nil
        clearJournalMarkConfirmation()
        clearLastSuccessfulJournalContact()
        await reactivate()
        state = .idle
        return true
    }

    func recoverDurableInvalidation() async {
        guard let credentialStore,
              let record = try? credentialStore.carriedPairingRecord(),
              let invalidation = record.invalidation else { return }
        let pairing: StoredPairing?
        do { pairing = try loadPairing() }
        catch {
            state = .failed(.localSetup)
            return
        }
        guard let pairing else {
            let latestRecord: CarriedPairingRecord
            do { latestRecord = try credentialStore.carriedPairingRecord() }
            catch {
                state = .failed(.localSetup)
                return
            }
            guard latestRecord.invalidation == invalidation,
                  invalidation.remoteRetirementAttempted else {
                state = .failed(.localSetup)
                return
            }
            do {
                var completed = invalidation
                completed.credentialCleanupPending = false
                try credentialStore.updateInvalidation(completed)
                try credentialStore.clearInvalidation(operationID: completed.operationID, fingerprint: completed.fingerprint, revision: completed.revision, expectedCurrentPairing: nil)
                clearJournalMarkConfirmation()
                clearLastSuccessfulJournalContact()
                await reactivate()
                state = .idle
            } catch {
                state = .failed(.localSetup)
            }
            return
        }
        let identity = PairingCredentialRevision(from: pairing)
        guard identity.fingerprint == invalidation.fingerprint,
              identity.revision == invalidation.revision else {
            if invalidation.remoteRetirementAttempted {
                try? credentialStore.clearInvalidation(operationID: invalidation.operationID, fingerprint: invalidation.fingerprint, revision: invalidation.revision, expectedCurrentPairing: identity)
                return
            }
            state = .failed(.localSetup)
            return
        }
        await fenceOrdinaryTraffic(pairing)
        let retired: Bool
        if invalidation.remoteRetirementConfirmed {
            retired = true
        } else {
            retired = await retireOwnCredential(pairing, invalidation.operationID)
        }
        #if SOLSTONE_SPL2
        if pairing.isKeyed,
           !credentialStore.owns(identity, operationID: invalidation.operationID),
           isCredentialConfirmedAbsent(credentialStore) {
            do {
                var completed = invalidation
                completed.remoteRetirementAttempted = true
                completed.remoteRetirementConfirmed = true
                completed.credentialCleanupPending = false
                try credentialStore.updateInvalidation(completed)
                try credentialStore.clearInvalidation(operationID: completed.operationID, fingerprint: completed.fingerprint, revision: completed.revision, expectedCurrentPairing: nil)
                endSelfRetirement()
                clearJournalMarkConfirmation()
                clearLastSuccessfulJournalContact()
                pendingSwitchLink = nil
                await reactivate()
                state = .idle
            } catch {
                state = .failed(.localSetup)
                endSelfRetirement()
            }
            return
        }
        #endif
        guard credentialStore.owns(identity, operationID: invalidation.operationID) else {
            state = .failed(.localSetup)
            endSelfRetirement()
            return
        }
        if !retired {
            pairingLog.notice("journal did not confirm credential retirement; local removal proceeds under the durable invalidation")
        }
        do {
            var completed = invalidation
            completed.remoteRetirementAttempted = true
            completed.remoteRetirementConfirmed = retired
            do {
                try credentialStore.updateInvalidation(completed, whilePairing: pairing)
                guard let current = try loadPairing(), PairingCredentialRevision(from: current) == identity else {
                    throw PairingCredentialStoreError.staleGeneration
                }
                try await Task.detached { try credentialStore.delete(after: invalidation) }.value
            } catch PairingCredentialStoreError.staleGeneration {
                #if SOLSTONE_SPL2
                guard pairing.isKeyed, isCredentialConfirmedAbsent(credentialStore) else {
                    throw PairingCredentialStoreError.staleGeneration
                }
                completed.remoteRetirementAttempted = true
                completed.remoteRetirementConfirmed = true
                try credentialStore.updateInvalidation(completed)
                #else
                throw PairingCredentialStoreError.staleGeneration
                #endif
            }
            completed.credentialCleanupPending = false
            try credentialStore.updateInvalidation(completed)
            try credentialStore.clearInvalidation(operationID: completed.operationID, fingerprint: completed.fingerprint, revision: completed.revision, expectedCurrentPairing: nil)
            endSelfRetirement()
            clearJournalMarkConfirmation()
            clearLastSuccessfulJournalContact()
            pendingSwitchLink = nil
            await reactivate()
            state = .idle
        } catch {
            state = .failed(.localSetup)
            endSelfRetirement()
        }
    }

    #if SOLSTONE_SPL2
    private func isCredentialConfirmedAbsent(_ credentialStore: PairingCredentialStore) -> Bool {
        do {
            return try credentialStore.load() == nil
        } catch {
            return false
        }
    }
    #endif

    private func beginInvalidation(for pairing: StoredPairing) async -> CarriedPairingInvalidation? {
        let invalidation: CarriedPairingInvalidation
        do {
            if let credentialStore {
                invalidation = try credentialStore.beginInvalidation(for: pairing)
            } else {
                let fingerprint = PairingCredentialRevision(from: pairing)
                invalidation = CarriedPairingInvalidation(
                    operationID: UUID().uuidString.lowercased(),
                    fingerprint: fingerprint.fingerprint,
                    journalIdentity: journalMarkConfirmationIdentity(for: pairing),
                    revision: fingerprint.revision,
                    remoteRetirementAttempted: false,
                    remoteRetirementConfirmed: false,
                    credentialCleanupPending: true
                )
            }
        } catch {
            pairingLog.error("durable pairing invalidation failed: \(String(describing: type(of: error)), privacy: .public)")
            if let credentialStore {
                let admission: CarriedPairingAdmission
                do {
                    admission = credentialStore.admission(for: try credentialStore.load())
                } catch {
                    admission = .blocked
                }
                if admission != .ready { await fenceOrdinaryTraffic(pairing) }
            }
            state = .failed(.localSetup)
            return nil
        }
        await fenceOrdinaryTraffic(pairing)
        return invalidation
    }

    private func retireInvalidatedCredential(
        _ pairing: StoredPairing,
        invalidation: CarriedPairingInvalidation
    ) async -> Bool {
        let identity = PairingCredentialRevision(from: pairing)
        guard let credentialStore,
              credentialStore.owns(identity, operationID: invalidation.operationID) else {
            state = .failed(.localSetup)
            return false
        }
        let retired = await retireOwnCredential(pairing, invalidation.operationID)
        var attempted = invalidation
        attempted.remoteRetirementAttempted = true
        attempted.remoteRetirementConfirmed = retired
        do { try credentialStore.updateInvalidation(attempted, whilePairing: pairing) }
        catch PairingCredentialStoreError.staleGeneration {
            #if SOLSTONE_SPL2
            if pairing.isKeyed, isCredentialConfirmedAbsent(credentialStore) {
                attempted.remoteRetirementConfirmed = true
                do {
                    try credentialStore.updateInvalidation(attempted)
                    return true
                } catch {}
            }
            #endif
            endSelfRetirement()
            state = .failed(.localSetup)
            return false
        }
        catch {
            endSelfRetirement()
            state = .failed(.localSetup)
            return false
        }
        // The invalidation is durable, so obsolete work stays fenced whether or
        // not the journal answered. An unreachable journal must not keep the
        // owner paired; local removal proceeds and the attempt is recorded.
        if !retired {
            pairingLog.notice("journal did not confirm credential retirement; local removal proceeds under the durable invalidation")
        }
        return true
    }

    @discardableResult
    func refreshPendingActions(markConfirmed: Bool) -> Task<Void, Never> {
        freshPairMarkConfirmed = markConfirmed
        guard let credentialStore,
              let record = try? credentialStore.carriedPairingRecord() else {
            pendingMigrationDecision = nil
            replacementOfferVisible = false
            return Task {}
        }
        pendingMigrationDecision = record.decision
        let pairing = try? credentialStore.load()
        #if SOLSTONE_SPL2
        if pairing?.isKeyed == true {
            pendingMigrationDecision = nil
            replacementOfferVisible = false
            return Task {}
        }
        #endif
        let currentRevision = pairing.map { PairingCredentialRevision(from: $0) }
        // Visibility is derived here; "shown" is recorded only once the offer
        // sheet is actually on screen, so a launch or a confirmation that never
        // displayed it cannot consume the one-shot offer.
        replacementOfferVisible = markConfirmed
            && record.replacementOfferID != nil
            && !record.replacementOfferShown
            && pairing != nil
            && (record.freshPairObligation == nil || (currentRevision != nil && record.freshPairObligation == currentRevision))

        guard markConfirmed,
              pairing != nil,
              let currentRevision,
              record.freshPairObligation == currentRevision,
              record.replacementOfferID == nil,
              !record.replacementOfferShown,
              record.decision == nil,
              record.invalidation == nil else {
            return Task {}
        }
        guard let port = localPort() else { return Task {} }
        if let flight = inFlightFreshPairEligibility, flight.revision == currentRevision {
            return Task {}
        }
        let attempt = UUID().uuidString.lowercased()
        var attemptRecord = record
        attemptRecord.freshPairEligibilityAttempt = attempt
        do {
            try credentialStore.saveCarriedPairingRecord(
                attemptRecord,
                expected: record,
                whilePairing: currentRevision
            )
        } catch {
            pairingLog.error("fresh pairing eligibility save failed: \(String(describing: type(of: error)), privacy: .public)")
            return Task {}
        }
        inFlightFreshPairEligibility = (revision: currentRevision, attempt: attempt)
        return Task { [weak self] in
            await self?.finishFreshPairEligibility(port: port, revision: currentRevision, attempt: attempt)
        }
    }

    private func finishFreshPairEligibility(
        port: Int,
        revision: PairingCredentialRevision,
        attempt: String
    ) async {
        defer {
            if inFlightFreshPairEligibility?.revision == revision && inFlightFreshPairEligibility?.attempt == attempt {
                inFlightFreshPairEligibility = nil
            }
        }
        guard let credentialStore else { return }
        let rows: [CarriedPairingClientRow]
        do {
            rows = try await carriedPairingControl.clients(localPort: port)
        } catch {
            pairingLog.error("fresh pairing client list failed: \(String(describing: type(of: error)), privacy: .public)")
            guard freshPairMarkConfirmed,
                  let currentPairing = try? credentialStore.load(),
                  PairingCredentialRevision(from: currentPairing) == revision,
                  let record = try? credentialStore.carriedPairingRecord(),
                  record.freshPairObligation == revision,
                  record.freshPairEligibilityAttempt == attempt,
                  record.replacementOfferID == nil,
                  !record.replacementOfferShown,
                  record.decision == nil,
                  record.invalidation == nil else { return }
            var offerRecord = record
            offerRecord.freshPairObligation = nil
            offerRecord.freshPairEligibilityAttempt = nil
            offerRecord.replacementOfferID = UUID().uuidString.lowercased()
            offerRecord.replacementOfferShown = false
            offerRecord.decision = nil
            do {
                try credentialStore.saveCarriedPairingRecord(
                    offerRecord,
                    expected: record,
                    whilePairing: revision
                )
            } catch {
                pairingLog.error("fresh pairing follow-up state save failed: \(String(describing: type(of: error)), privacy: .public)")
                return
            }
            replacementOfferVisible = freshPairMarkConfirmed
                && offerRecord.replacementOfferID != nil
                && !offerRecord.replacementOfferShown
            return
        }

        guard freshPairMarkConfirmed,
              let currentPairing = try? credentialStore.load(),
              PairingCredentialRevision(from: currentPairing) == revision,
              let record = try? credentialStore.carriedPairingRecord(),
              record.freshPairObligation == revision,
              record.freshPairEligibilityAttempt == attempt,
              record.replacementOfferID == nil,
              !record.replacementOfferShown,
              record.decision == nil,
              record.invalidation == nil else {
            return
        }

        let otherRows = rows.filter { $0.cid != currentPairing.fingerprint }
        var outcomeRecord = record
        outcomeRecord.freshPairObligation = nil
        outcomeRecord.freshPairEligibilityAttempt = nil
        outcomeRecord.replacementOfferShown = false
        outcomeRecord.decision = nil
        if otherRows.isEmpty {
            outcomeRecord.replacementOfferID = nil
        } else {
            outcomeRecord.replacementOfferID = UUID().uuidString.lowercased()
        }

        do {
            try credentialStore.saveCarriedPairingRecord(
                outcomeRecord,
                expected: record,
                whilePairing: revision
            )
        } catch {
            pairingLog.error("fresh pairing follow-up state save failed: \(String(describing: type(of: error)), privacy: .public)")
            return
        }

        replacementOfferVisible = freshPairMarkConfirmed
            && outcomeRecord.replacementOfferID != nil
            && !outcomeRecord.replacementOfferShown
    }

    func markReplacementOfferShown() {
        guard replacementOfferVisible,
              let credentialStore,
              var record = try? credentialStore.carriedPairingRecord(),
              record.replacementOfferID != nil,
              !record.replacementOfferShown,
              let pairing = try? credentialStore.load() else { return }
        let expectedRecord = record
        record.replacementOfferShown = true
        do {
            try credentialStore.saveCarriedPairingRecord(
                record,
                expected: expectedRecord,
                whilePairing: PairingCredentialRevision(from: pairing)
            )
        } catch {
            migrationDecisionState = "storage_unavailable"
            replacementOfferVisible = false
        }
    }

    func deferReplacementOffer() {
        guard let credentialStore,
              var record = try? credentialStore.carriedPairingRecord(),
              record.replacementOfferID != nil,
              let pairing = try? credentialStore.load() else { return }
        let expectedRecord = record
        record.replacementOfferShown = true
        do {
            try credentialStore.saveCarriedPairingRecord(
                record,
                expected: expectedRecord,
                whilePairing: PairingCredentialRevision(from: pairing)
            )
            replacementOfferVisible = false
        } catch {
            migrationDecisionState = "storage_unavailable"
        }
    }

    func openReplacementPicker() async {
        guard replacementOfferVisible,
              let credentialStore,
              let pairing = try? credentialStore.load(),
              let record = try? credentialStore.carriedPairingRecord(),
              let offerID = record.replacementOfferID,
              record.replacementOfferShown,
              record.decision == nil else { return }
        let expectedPairing = PairingCredentialRevision(from: pairing)
        replacementListUnavailable = false
        replacementTargetMissing = false
        selectedReplacementCID = nil
        guard await refreshReplacementTargets(offerID: offerID, pairing: expectedPairing) else {
            guard replacementOfferIsCurrent(offerID: offerID, pairing: expectedPairing) else { return }
            replacementListUnavailable = true
            return
        }
        guard replacementOfferIsCurrent(offerID: offerID, pairing: expectedPairing) else { return }
        replacementOfferVisible = false
        replacementPickerVisible = true
    }

    func selectReplacementTarget(cid: String?) {
        guard let cid, replacementTargets.contains(where: { $0.cid == cid }) else {
            selectedReplacementCID = nil
            return
        }
        selectedReplacementCID = cid
    }

    func dismissReplacementPicker() {
        replacementPickerVisible = false
        selectedReplacementCID = nil
        // The sheet recorded the offer as shown when it appeared. An offer
        // whose sheet never appeared stays owed for the next confirmation.
        replacementOfferVisible = false
    }

    func keepBothDevices() async {
        guard let credentialStore,
              replacementOfferVisible,
              let pairing = try? credentialStore.load(),
              let record = try? credentialStore.carriedPairingRecord(),
              let offerID = record.replacementOfferID,
              record.replacementOfferShown,
              record.decision == nil else { return }
        await persistAndSubmitFreshChoice(
            decisionID: offerID,
            choice: .newDevice,
            replacesCID: nil,
            pairing: PairingCredentialRevision(from: pairing)
        )
    }

    func confirmReplacement() async {
        guard replacementPickerVisible,
              let selectedReplacementCID,
              let credentialStore,
              let pairing = try? credentialStore.load(),
              let record = try? credentialStore.carriedPairingRecord(),
              let offerID = record.replacementOfferID,
              record.replacementOfferShown,
              record.decision == nil else { return }
        let expectedPairing = PairingCredentialRevision(from: pairing)
        guard await refreshReplacementTargets(offerID: offerID, pairing: expectedPairing) else {
            guard replacementOfferIsCurrent(offerID: offerID, pairing: expectedPairing) else { return }
            replacementListUnavailable = true
            return
        }
        guard replacementOfferIsCurrent(offerID: offerID, pairing: expectedPairing),
              replacementPickerVisible,
              self.selectedReplacementCID == selectedReplacementCID else { return }
        guard replacementTargets.contains(where: { $0.cid == selectedReplacementCID }) else {
            replacementTargetMissing = true
            return
        }
        replacementPickerVisible = false
        await persistAndSubmitFreshChoice(
            decisionID: offerID,
            choice: .replaceDevice,
            replacesCID: selectedReplacementCID,
            pairing: expectedPairing
        )
    }

    func chooseAnotherReplacementDevice() async {
        guard replacementOfferVisible || replacementPickerVisible else { return }
        guard let credentialStore,
              let pairing = try? credentialStore.load(),
              let record = try? credentialStore.carriedPairingRecord(),
              let offerID = record.replacementOfferID,
              record.replacementOfferShown,
              record.decision == nil else { return }
        let expectedPairing = PairingCredentialRevision(from: pairing)
        replacementTargetMissing = false
        replacementListUnavailable = false
        selectedReplacementCID = nil
        guard await refreshReplacementTargets(offerID: offerID, pairing: expectedPairing) else {
            guard replacementOfferIsCurrent(offerID: offerID, pairing: expectedPairing) else { return }
            replacementListUnavailable = true
            return
        }
        guard replacementOfferIsCurrent(offerID: offerID, pairing: expectedPairing) else { return }
        replacementOfferVisible = false
        replacementPickerVisible = true
    }

    func checkPendingMigrationDecision() async {
        guard let decision = pendingMigrationDecision else { return }
        await transmitDecision(decision, reconcileFirst: true)
    }

    private func refreshReplacementTargets(offerID: String, pairing expectedPairing: PairingCredentialRevision) async -> Bool {
        guard let port = localPort(),
              let credentialStore,
              let pairing = try? credentialStore.load(),
              PairingCredentialRevision(from: pairing) == expectedPairing,
              replacementOfferIsCurrent(offerID: offerID, pairing: expectedPairing) else { return false }
        do {
            let clients = try await carriedPairingControl.clients(localPort: port)
            guard replacementOfferIsCurrent(offerID: offerID, pairing: expectedPairing) else { return false }
            replacementTargets = clients.filter { $0.cid != pairing.fingerprint }
            return true
        } catch {
            return false
        }
    }

    private func replacementOfferIsCurrent(offerID: String, pairing expectedPairing: PairingCredentialRevision) -> Bool {
        guard let credentialStore,
              let pairing = try? credentialStore.load(),
              PairingCredentialRevision(from: pairing) == expectedPairing,
              let record = try? credentialStore.carriedPairingRecord() else { return false }
        return record.replacementOfferID == offerID
            && record.replacementOfferShown
            && record.decision == nil
            && record.invalidation == nil
    }

    private func persistAndSubmitFreshChoice(
        decisionID: String,
        choice: CarriedPairingChoice,
        replacesCID: String?,
        pairing expectedPairing: PairingCredentialRevision
    ) async {
        guard let credentialStore,
              let pairing = try? credentialStore.load(),
              PairingCredentialRevision(from: pairing) == expectedPairing,
              replacementOfferIsCurrent(offerID: decisionID, pairing: expectedPairing) else {
            migrationDecisionState = "storage_unavailable"
            return
        }
        let decision = CarriedPairingDecision(
            decisionID: decisionID,
            choice: choice,
            replacesCID: replacesCID,
            credentialFingerprint: pairing.fingerprint,
            credentialRevision: PairingCredentialRevision(from: pairing).revision
        )
        do {
            var record = try credentialStore.carriedPairingRecord()
            guard record.replacementOfferID == decisionID, record.decision == nil else { return }
            let expectedRecord = record
            record.decision = decision
            try credentialStore.saveCarriedPairingRecord(
                record,
                expected: expectedRecord,
                whilePairing: expectedPairing
            )
            pendingMigrationDecision = decision
            migrationDecisionState = "deciding"
        } catch {
            guard replacementOfferIsCurrent(offerID: decisionID, pairing: expectedPairing) else { return }
            migrationDecisionState = "storage_unavailable"
            return
        }
        await transmitDecision(decision, reconcileFirst: false)
    }

    private func transmitDecision(_ decision: CarriedPairingDecision, reconcileFirst: Bool) async {
        guard let credentialStore else { return }
        guard migrationDecisionIsCurrent(decision, store: credentialStore) else { return }
        guard let pairing = try? credentialStore.load(),
              pairing.fingerprint == decision.credentialFingerprint,
              PairingCredentialRevision(from: pairing).revision == decision.credentialRevision,
              let port = localPort() else {
            migrationDecisionState = "offline"
            return
        }
        if reconcileFirst {
            do {
                let remote = try await carriedPairingControl.migrationState(localPort: port)
                guard migrationDecisionIsCurrent(decision, store: credentialStore) else { return }
                guard remote.protocolVersion == 1,
                      remote.rekeyOperationID == nil,
                      remote.previousCID == nil,
                      remote.state == "none"
                        || (remote.state == Self.terminalState(for: decision.choice)
                            && remote.replacedCID == decision.replacesCID) else {
                    migrationDecisionState = "decision_unknown"
                    return
                }
            } catch {
                guard migrationDecisionIsCurrent(decision, store: credentialStore) else { return }
                migrationDecisionState = "decision_unknown"
                return
            }
        }
        guard migrationDecisionIsCurrent(decision, store: credentialStore) else { return }
        do {
            let reply = try await carriedPairingControl.decide(localPort: port, decision: decision)
            guard migrationDecisionIsCurrent(decision, store: credentialStore) else { return }
            guard Self.replyConfirms(reply, decision: decision, pairing: pairing) else {
                migrationDecisionState = "decision_unknown"
                return
            }
            finishDecision(decision)
        } catch CarriedPairingControlError.refused {
            guard migrationDecisionIsCurrent(decision, store: credentialStore) else { return }
            migrationDecisionState = "decision_refused"
        } catch CarriedPairingControlError.conflict {
            await replayConflictedDecision(decision, pairing: pairing, port: port)
        } catch {
            guard migrationDecisionIsCurrent(decision, store: credentialStore) else { return }
            migrationDecisionState = "decision_unknown"
        }
    }

    /// The status API cannot name a replacement decision. Replay its
    /// already-persisted UUID and exact body so an accepted first request can
    /// return its terminal result without inventing a second operation.
    private func replayConflictedDecision(
        _ decision: CarriedPairingDecision,
        pairing: StoredPairing,
        port: Int
    ) async {
        guard let credentialStore,
              migrationDecisionIsCurrent(decision, store: credentialStore) else { return }
        do {
            let reply = try await carriedPairingControl.decide(localPort: port, decision: decision)
            guard migrationDecisionIsCurrent(decision, store: credentialStore) else { return }
            guard Self.replyConfirms(reply, decision: decision, pairing: pairing) else {
                migrationDecisionState = "decision_unknown"
                return
            }
            finishDecision(decision)
        } catch {
            guard migrationDecisionIsCurrent(decision, store: credentialStore) else { return }
            migrationDecisionState = "decision_unknown"
        }
    }

    private func migrationDecisionIsCurrent(_ decision: CarriedPairingDecision, store: PairingCredentialStore) -> Bool {
        guard let pairing = try? store.load(),
              pairing.fingerprint == decision.credentialFingerprint,
              PairingCredentialRevision(from: pairing).revision == decision.credentialRevision,
              let record = try? store.carriedPairingRecord() else { return false }
        guard record.invalidation == nil, record.decision == decision else { return false }
        return record.replacementOfferID == decision.decisionID && record.replacementOfferShown
    }

    private func finishDecision(_ decision: CarriedPairingDecision) {
        guard let credentialStore,
              migrationDecisionIsCurrent(decision, store: credentialStore) else { return }
        guard let pairing = try? credentialStore.load(),
              pairing.fingerprint == decision.credentialFingerprint,
              PairingCredentialRevision(from: pairing).revision == decision.credentialRevision else {
            return
        }
        do {
            var record = try credentialStore.carriedPairingRecord()
            guard record.invalidation == nil, record.decision == decision else { return }
            let expectedRecord = record
            record.decision = nil
            record.replacementOfferID = nil
            record.replacementOfferShown = true
            try credentialStore.saveCarriedPairingRecord(
                record,
                expected: expectedRecord,
                whilePairing: PairingCredentialRevision(from: pairing)
            )
            pendingMigrationDecision = nil
            migrationDecisionState = nil
            replacementOfferVisible = false
            replacementPickerVisible = false
        } catch {
            migrationDecisionState = "storage_unavailable"
        }
    }

    private static func terminalState(for choice: CarriedPairingChoice) -> String {
        switch choice {
        case .newDevice: "new_device"
        case .replaceDevice: "replaced_device"
        }
    }

    /// Only the exact terminal answer for this decision confirms it; anything
    /// else stays unknown.
    private static func replyConfirms(
        _ reply: CarriedPairingDecisionReply,
        decision: CarriedPairingDecision,
        pairing: StoredPairing
    ) -> Bool {
        reply.protocolVersion == 1
            && reply.operationID == decision.decisionID
            && reply.state == terminalState(for: decision.choice)
            && reply.cid == pairing.fingerprint
            && reply.previousCID == nil
            && reply.replacedCID == decision.replacesCID
    }

    private func parsePairURL(_ rawLink: String) throws -> PairURL {
        let trimmed = rawLink.trimmingCharacters(in: .whitespacesAndNewlines)
        return try PairURL(string: trimmed)
    }

    private func runCeremony(_ pairURL: PairURL) async -> StoredPairing? {
        state = .pairing
        do {
            let label = await SPLPairingDefaults.deviceLabelOffMainThread(deviceLabel)
            return try await pair(pairURL, label, relayEndpoint())
        } catch {
            classifiedLog.emit(
                ClassifiedLogEmission(
                    level: .notice,
                    classification: "pairing-refused",
                    publicFields: ["errorType": String(describing: type(of: error))]
                )
            )
            let failure = Self.failure(for: error)
            failedAddress = failure == .homeUnreachable ? Self.candidateAddresses(pairURL) : nil
            state = .failed(failure)
            return nil
        }
    }

    private func activate(
        _ pairing: StoredPairing,
        successState: PairingFlowState,
        invalidation: CarriedPairingInvalidation? = nil,
        recordAnswer: (@MainActor (StoredPairing) -> Void)? = nil
    ) async {
        do {
            if let invalidation, let credentialStore {
                try await Task.detached {
                    if successState == .switched {
                        try credentialStore.saveFreshPair(pairing, after: invalidation)
                    } else {
                        try credentialStore.save(pairing, after: invalidation)
                    }
                }.value
            } else {
                let savePairing = self.savePairing
                try await Task.detached { try savePairing(pairing) }.value
            }
        } catch {
            pairingLog.error("pairing save failed: \(String(describing: type(of: error)), privacy: .public)")
            endSelfRetirement()
            state = .saveFailed
            return
        }

        // A new journal asks the owner to compare marks after its credential is
        // durable. Same-journal certificate rotation keeps that confirmation.
        if successState != .alreadyConnected {
            clearJournalMarkConfirmation()
        }
        recordAnswer?(pairing)
        // A new pairing. Saved before `reactivate` connects to it, so nothing goes to it first.
        if successState == .paired || successState == .switched {
            await restartSourcesFirstSetup()
        }

        do {
            if successState == .alreadyConnected {
                if let invalidation, let credentialStore {
                    try credentialStore.clearInvalidation(
                        operationID: invalidation.operationID,
                        fingerprint: invalidation.fingerprint,
                        revision: invalidation.revision,
                        expectedCurrentPairing: PairingCredentialRevision(from: pairing)
                    )
                }
            } else if (successState == .paired || successState == .switched), let credentialStore {
                let expectedRecord = try credentialStore.carriedPairingRecord()
                var record = expectedRecord
                record.freshPairObligation = PairingCredentialRevision(from: pairing)
                record.freshPairIntent = nil
                record.freshPairEligibilityAttempt = nil
                record.replacementOfferID = nil
                record.replacementOfferShown = false
                record.decision = nil
                record.invalidation = nil
                try credentialStore.saveCarriedPairingRecord(
                    record,
                    expected: expectedRecord,
                    whilePairing: PairingCredentialRevision(from: pairing)
                )
            }
        } catch {
            pairingLog.error("pairing follow-up state save failed: \(String(describing: type(of: error)), privacy: .public)")
            endSelfRetirement()
            state = .saveFailed
            return
        }

        endSelfRetirement()
        pendingSwitchLink = nil
        clearLastSuccessfulJournalContact()
        await reactivate()
        state = successState
        _ = refreshPendingActions(markConfirmed: false)
    }

    static func failure(for error: any Error) -> PairingFailure {
        if let pairError = error as? PairError {
            return failure(for: pairError)
        }
        if let dialError = error as? DialError {
            return failure(for: dialError)
        }
        if let pairURLError = error as? PairURLError {
            return .invalidLink(invalidLinkReason(pairURLError))
        }
        return .network
    }

    static func failure(for error: PairError) -> PairingFailure {
        switch error {
        case .csrBuildFailed:
            return .localSetup
        case .lanRequestFailed(let underlying):
            if let dialError = underlying as? DialError {
                return failure(for: dialError)
            }
            return .homeUnreachable
        case .lanCAFingerprintMismatch:
            return .instanceMismatch
        case .lanResponseInvalid(let status):
            if let status, (500...599).contains(status) {
                return .homeUnreachable
            }
            return .network
        case .nonceExpired:
            return .staleLink
        case .pairingWindowClosed:
            return .staleLink
        case .lanClosedBeforeResponse:
            return .connectionDropped
        case .directAddressNotLocal:
            return .invalidLink(MacStrings.macos_app_thispairinglinkcontainsanaddressthat())
        case .lanCandidatesExhausted(let sawCAFingerprintMismatch):
            return sawCAFingerprintMismatch ? .instanceMismatch : .homeUnreachable
        case .relayRequestFailed(let underlying):
            if let dialError = underlying as? DialError {
                return failure(for: dialError)
            }
            return .network
        case .relayResponseInvalid(let status):
            if status == 401 || status == 403 {
                return .relayUnauthorized
            }
            return .network
        case .relayInstanceMismatch, .directInstanceMismatch:
            return .instanceMismatch
        case .localNetworkDenied:
            return .localNetworkDenied
        case .relayAccessInvalid:
            return .network
        case .attestationRejected(let status):
            if status == 401 || status == 403 || status == 409 {
                return .staleLink
            }
            return .relayUnauthorized
        }
    }

    static func failure(for error: DialError) -> PairingFailure {
        switch error {
        case .invalidPort:
            return .localSetup
        case .invalidRelayURL:
            return .localSetup
        case .connectTimeout:
            return .homeUnreachable
        case .connectionFailed:
            return .homeUnreachable
        case .sendFailed:
            return .homeUnreachable
        case .receiveFailed:
            return .homeUnreachable
        case .unexpectedTextFrame:
            return .homeUnreachable
        case .relayNotEntitled:
            return .relayUnauthorized
        case .relayUnauthorized:
            return .relayUnauthorized
        case .relayCloseUnauthorized:
            return .staleLink
        case .pairingWindowClosed:
            return .staleLink
        case .relayInstanceUnknown:
            return .instanceMismatch
        case .wsHandshakeFailed(let httpStatus):
            if httpStatus == 401 || httpStatus == 403 {
                return .relayUnauthorized
            }
            if httpStatus == 404 {
                return .instanceMismatch
            }
            if let httpStatus, (500...599).contains(httpStatus) {
                return .homeUnreachable
            }
            return .network
        }
    }

    /// Every address the link gave, as the owner reads them: `a`, `a or b`, `a, b or c`.
    static func candidateAddresses(_ pairURL: PairURL) -> String? {
        let addresses = JournalAddressText.distinct(pairURL.candidates.map {
            JournalAddressText.format(host: $0.address, port: Int($0.port))
        })
        guard let last = addresses.last else { return nil }
        guard addresses.count > 1 else { return last }
        if MacStrings.language != "en-US" {
            return addresses.formatted(.list(type: .or).locale(Locale(identifier: MacStrings.language)))
        }
        return MacStrings.macos_list_orpair(addresses.dropLast().joined(separator: ", "), last)
    }

    static func invalidLinkReason(_ error: PairURLError) -> String {
        switch error {
        case .wrongScheme(nil):
            return MacStrings.macos_pairingcoordinator_pairinglinkmustusehttps()
        case .wrongScheme(let scheme?):
            return MacStrings.macos_pairingcoordinator_pairinglinkmustusehttpsgot("\(scheme)")
        case .wrongHost(nil):
            return MacStrings.macos_pairingcoordinator_pairinglinkmustusegosolstoneapp()
        case .wrongHost(let host?):
            return MacStrings.macos_pairingcoordinator_pairinglinkmustusegosolstoneappgot("\(host)")
        case .wrongPath(let path):
            return MacStrings.macos_pairingcoordinator_pairinglinkpathmustbepgot("\(path)")
        case .missingFragment:
            return MacStrings.macos_pairingcoordinator_pairinglinkismissingitscode()
        case .invalidBase32(.outOfAlphabet(let character)):
            return MacStrings.macos_pairingcoordinator_pairinglinkcontainsaninvalidcharacter("\(character)")
        case .invalidBase32(.nonCanonicalPadBits):
            return MacStrings.macos_pairingcoordinator_pairinglinkcontainsinvalidencodeddata()
        case .invalidVersion, .unsupportedAddrType, .unsupportedCAFingerprintTag:
            return MacStrings.macos_app_pairinglinkismalformed()
        case .invalidRelayOrigin:
            return MacStrings.macos_pairingcoordinator_pairinglinkrelayoriginisinvalid()
        case .truncated(_, let count), .lengthMismatch(_, let count):
            return MacStrings.macos_pairingcoordinator_pairinglinkdatalengthisinvalidbytes(MacStrings.number(count))
        case .invalidCandidateCount:
            return MacStrings.macos_pairingcoordinator_pairinglinkcontainsinvalidencodeddata()
        case .disallowedDirectAddress, .malformedOuterURL:
            return MacStrings.macos_app_pairinglinkismalformed()
        }
    }
}

extension PairingFailure {
    var message: String {
        message(address: nil)
    }

    func message(address: String?) -> String {
        switch self {
        case .staleLink:
            return MacStrings.macos_pairingcoordinator_thispairingwindowclosedorexpiredgetafreshlink()
        case .homeUnreachable:
            if let address {
                return MacStrings.macos_pairingcoordinator_couldntreachyourjournalatmakesureitsrunningth("\(address)")
            }
            return MacStrings.macos_pairingcoordinator_couldntreachyourjournalmakesureitsrunningthen()
        case .relayUnauthorized:
            return MacStrings.macos_pairingcoordinator_yourjournaldidntacceptthispairinglinkgetafres()
        case .instanceMismatch:
            return MacStrings.macos_pairingcoordinator_thislinkisforadifferentjournalgetafreshlinkfr()
        case .network:
            return MacStrings.macos_pairingcoordinator_pairingcouldntreachyourjournalcheckyourconnec()
        case .connectionDropped:
            return MacStrings.macos_pairingcoordinator_losttheconnectiontoyourjournalbeforeitanswere()
        case .invalidLink(let reason):
            return reason
        case .localSetup:
            return MacStrings.macos_pairingcoordinator_pairingcouldntstartonthismactryagain()
        case .localNetworkDenied:
            return MacStrings.macos_pairingcoordinator_localnetworkaccessisoff()
        }
    }
}
