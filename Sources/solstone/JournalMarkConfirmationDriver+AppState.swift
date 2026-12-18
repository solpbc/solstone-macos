import Foundation
import JournalMarkKit
import os

extension JournalMarkConfirmationDriver {
    private static let heldSwitchKeyPrefix = "switch-held:"

    /// The held switch this question is about, or nil when it's about the stored pairing. An answer
    /// follows this and never the coordinator's current state, so it can't reach another pairing.
    var heldSwitchAttempt: UUID? {
        guard let key = activeQuestionKey, key.hasPrefix(Self.heldSwitchKeyPrefix) else { return nil }
        return UUID(uuidString: String(key.dropFirst(Self.heldSwitchKeyPrefix.count)))
    }

    /// The question closed without an answer. Only its own held pairing goes with it.
    func closeQuestion(appState: AppState) {
        let attempt = heldSwitchAttempt
        cancel()
        #if SOLSTONE_SPL2
        appState.clearPendingKeyedComparison()
        #endif
        appState.pairingCoordinator.abandonHeldSwitch(attempt: attempt)
    }

    /// The sheet finished closing. A newer question may already be open, and it stays.
    func sheetDismissed() {
        guard !isPresented else { return }
        cancel()
    }

    @discardableResult
    func confirm(appState: AppState) -> Task<Void, Never>? {
        if let attempt = heldSwitchAttempt {
            guard case .valid(let mark) = phase else { return nil }
            complete()
            return Task { await appState.commitHeldSwitch(attempt: attempt, mark: mark) }
        }
        #if SOLSTONE_SPL2
        if appState.isCurrentPairingKeyed || appState.hasPendingKeyedComparison(for: activeQuestionKey) {
            guard !appState.isKeyedConfirmInFlight else { return nil }
            guard case .valid(let mark) = phase else { return nil }
            guard let key = activeQuestionKey, appState.hasPendingKeyedComparison(for: key) else {
                if let key = activeQuestionKey {
                    self.markUnverified(forQuestionKey: key)
                }
                return nil
            }
            return Task { @MainActor in
                switch await appState.confirmKeyedPairingOutcome(questionKey: key, mark: mark) {
                case .confirmed:
                    self.complete()
                case .failed:
                    self.markUnverified(forQuestionKey: key)
                case .alreadyInFlight:
                    break
                }
            }
        }
        #endif
        confirmStoredPairing(appState: appState)
        return nil
    }

    private func confirmStoredPairing(appState: AppState) {
        guard !appState.setupModel.isPeerSupportingSetup else { return }
        guard case .valid(let mark) = phase,
              appState.recordJournalMarkConfirmed(
                mark: mark,
                expectedRevision: appState.currentJournalMarkAttemptRevision
              ) else { return }
        complete()
    }

    /// Continuing after a check that could not finish is the owner's answer too.
    @discardableResult
    func continueAnyway(appState: AppState) -> Task<Void, Never>? {
        if let attempt = heldSwitchAttempt {
            guard case .unverified = phase else { return nil }
            continueAnyway()
            return Task { await appState.commitHeldSwitch(attempt: attempt, mark: nil) }
        }
        continueAnywayOnStoredPairing(appState: appState)
        return nil
    }

    private func continueAnywayOnStoredPairing(appState: AppState) {
        guard !appState.setupModel.isPeerSupportingSetup else { return }
        guard case .unverified = phase,
              appState.recordJournalMarkConfirmed(
                expectedRevision: appState.currentJournalMarkAttemptRevision,
                compared: false
              ) else { return }
        continueAnyway()
    }

    /// Asks again for a pairing whose question is still open, such as one left unanswered
    /// when the app quit or settings closed. The pairing sends nothing until it is answered.
    func startIfUnconfirmed(appState: AppState) {
        guard !appState.setupModel.isPeerSupportingSetup else { return }
        guard !isPresented,
              appState.needsJournalMarkConfirmation,
              let journal = appState.tunnelLifecycleOwner.cachedJournalMarkIdentity else {
            return
        }
        let key = "unconfirmed:\(journal)"
        #if SOLSTONE_SPL2
        startIfNeeded(for: key, deriveMark: { await appState.markForAnswer(questionKey: key) })
        #else
        startIfNeeded(for: key, deriveMark: { await appState.markForAnswer() })
        #endif
    }

    #if SOLSTONE_SPL2
    func resumeKeyedComparison(appState: AppState) {
        guard appState.canResumeKeyedComparison, !appState.isKeyedConfirmInFlight else { return }
        let key = UUID().uuidString
        startIfNeeded(for: key) { await appState.markForAnswer(questionKey: key) }
    }
    #endif

    func reaskUnconfirmed(journal: String, deriveMark: @escaping MarkDeriver) {
        guard !isPresented else { return }
        resetForNewPairAttempt()
        startIfNeeded(for: "unconfirmed:\(journal)", deriveMark: deriveMark)
    }

    func reaskUnconfirmed(appState: AppState) {
        #if SOLSTONE_SPL2
        if appState.canResumeKeyedComparison {
            if !isPresented { resumeKeyedComparison(appState: appState) }
            return
        }
        #endif
        guard let journal = appState.needsJournalMarkConfirmation
            ? appState.tunnelLifecycleOwner.cachedJournalMarkIdentity
            : nil else { return }
        #if SOLSTONE_SPL2
        let key = "unconfirmed:\(journal)"
        reaskUnconfirmed(journal: journal, deriveMark: { await appState.markForAnswer(questionKey: key) })
        #else
        reaskUnconfirmed(journal: journal, deriveMark: { await appState.markForAnswer() })
        #endif
    }

    func cancelPairing(appState: AppState) async -> Bool {
        if let attempt = heldSwitchAttempt {
            return await cancelPairing(
                clearConfirmedMark: {},
                unpair: { appState.pairingCoordinator.declineHeldSwitch(attempt: attempt) }
            )
        }
        return await cancelPairing(
            clearConfirmedMark: {
                #if SOLSTONE_SPL2
                appState.clearPendingKeyedComparison()
                #endif
                appState.clearConfirmedMark()
            },
            unpair: {
                await appState.pairingCoordinator.unpair()
            }
        )
    }

    func reject(appState: AppState, onMismatch: @MainActor () -> Void) async -> Bool {
        if let attempt = heldSwitchAttempt {
            return await reject(
                clearConfirmedMark: {},
                unpair: { appState.pairingCoordinator.declineHeldSwitch(attempt: attempt) },
                onMismatch: {}
            )
        }
        return await reject(
            clearConfirmedMark: {
                #if SOLSTONE_SPL2
                appState.clearPendingKeyedComparison()
                #endif
                appState.clearConfirmedMark()
            },
            unpair: {
                await appState.pairingCoordinator.unpair()
            },
            onMismatch: onMismatch
        )
    }

    func startIfNeeded(for state: PairingFlowState, appState: AppState) {
        guard !appState.setupModel.isPeerSupportingSetup else { return }
        if heldSwitchAttempt != nil, state != .switchMarkPending {
            cancel()
        }
        if state == .switchMarkPending {
            guard let held = appState.pairingCoordinator.heldSwitch else { return }
            startIfNeeded(
                for: Self.heldSwitchKeyPrefix + held.attempt.uuidString,
                deriveMark: { await appState.markForHeldSwitch(held) }
            )
            return
        }
        // The automatic same-machine adoption re-uses this ceremony to take over a journal the
        // owner already had linked on this Mac. It runs automatically during launch, so leaving the mark
        // question in place means an owner who merely took an update is asked to make a security
        // decision they never started, with settings stuck behind the sheet until they do.
        guard !appState.isAdoptingSameMachineHomeAutomatically else {
            if Self.successKey(for: state) != nil {
                appState.recordDiagnosticEvidence(.pairingMarkSkippedForAdoption)
            }
            Logger.journalMark.info("journal-mark skipped: automatic same-machine adoption of an already-linked journal")
            return
        }
        // Settings' link to the journal on this Mac verifies over the tunnel instead: there is
        // nothing independent to compare. This keys on the ceremony that path ran, never on what a
        // pairing looks like, so a pasted link to a loopback address still asks.
        #if SOLSTONE_SPL2
        let allowSameComputerSkip = !appState.isCurrentPairingKeyed
        #else
        let allowSameComputerSkip = true
        #endif
        if allowSameComputerSkip, appState.pairingCoordinator.lastSubmissionWasSameComputer {
            Logger.journalMark.info("journal-mark skipped: same-computer link verifies over the tunnel")
            return
        }
        #if SOLSTONE_SPL2
        let key = Self.successKey(for: state)
        startIfNeeded(for: state, deriveMark: { await appState.markForAnswer(questionKey: key) })
        #else
        startIfNeeded(for: state, deriveMark: { await appState.markForAnswer() })
        #endif
    }

    func startIfNeeded(for state: PairingFlowState, deriveMark: @escaping MarkDeriver) {
        guard let successKey = Self.successKey(for: state) else { return }
        startIfNeeded(for: successKey, deriveMark: deriveMark)
    }

    private static func successKey(for state: PairingFlowState) -> String? {
        switch state {
        case .paired:
            return "paired"
        case .idle, .pairing, .switchConfirmPending, .switchMarkPending, .switchDeclined, .switched, .alreadyConnected, .saveFailed, .failed:
            // A switch asked before it landed. If its answer somehow didn't stick,
            // `startIfUnconfirmed` still asks, because the pairing reads as unanswered.
            return nil
        }
    }
}
