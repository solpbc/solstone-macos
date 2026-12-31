// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import JournalMarkKit
import os
import SolstoneCore
import SolstoneSPL

enum LocalJournalDiscoveryResult: Equatable {
    case found(JournalMark)
    case uncommitted
    case notOwnJournal
    case fork
}

enum OnDiskJournalDiscovery: Equatable {
    case none
    case found(path: String)
}

enum LocalJournalDiscoveryPanelModel: Equatable {
    case none
    case foundRunning(JournalMark)
    case uncommitted
    case notOwnJournal
    case foundOnDisk(path: String)
}

protocol SolstoneUserConfigReading: Sendable {
    func readConfigToml() async -> String?
}

struct LiveSolstoneUserConfigReader: SolstoneUserConfigReading {
    func readConfigToml() async -> String? {
        let url = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("solstone", isDirectory: true)
            .appendingPathComponent("config.toml", isDirectory: false)
        return try? String(contentsOf: url, encoding: .utf8)
    }
}

func isJournalPathValid(_ journalPath: String?, fileManager: FileManager = .default) -> Bool {
    guard let journalPath = journalPath?.trimmingCharacters(in: .whitespacesAndNewlines),
          !journalPath.isEmpty
    else {
        return false
    }
    var isDirectory: ObjCBool = false
    guard fileManager.fileExists(atPath: journalPath, isDirectory: &isDirectory),
          isDirectory.boolValue
    else {
        return false
    }
    return true
}

func shouldProbeLocalJournal(
    isUploadConfigured: Bool,
    hasPersistedPairing: Bool,
    localDiscoveryCompleted: Bool,
    journalPathIsValid: Bool
) -> Bool {
    (!isUploadConfigured || !journalPathIsValid) && !hasPersistedPairing && !localDiscoveryCompleted
}

func shouldReprobeLocalJournalOnReturn(
    showsConfiguredJournal: Bool,
    hasPersistedPairing: Bool,
    runningJournalFound: Bool,
    localLinkInProgress: Bool,
    freshJournalWaiting: Bool,
    discoveryInFlight: Bool,
    lastProbeFinishedAt: Date?,
    now: Date
) -> Bool {
    guard !showsConfiguredJournal,
          !hasPersistedPairing,
          !runningJournalFound,
          !localLinkInProgress,
          !freshJournalWaiting,
          !discoveryInFlight
    else {
        return false
    }
    if let lastProbeFinishedAt, now.timeIntervalSince(lastProbeFinishedAt) < 2 {
        return false
    }
    return true
}

func reprobedLocalJournalPanelModel(
    current: LocalJournalDiscoveryPanelModel,
    probeResult: LocalJournalDiscoveryPanelModel
) -> LocalJournalDiscoveryPanelModel {
    if case .foundRunning = current {
        return current
    }
    switch probeResult {
    case .foundRunning:
        return probeResult
    case .uncommitted, .notOwnJournal:
        return probeResult
    case .none:
        if case .notOwnJournal = current {
            return .none
        }
        return current
    case .foundOnDisk:
        if case .foundOnDisk = current {
            return probeResult
        }
        return current
    }
}

@MainActor
func discoverLocalJournal(
    fetchIdentity: @escaping @MainActor @Sendable (String) async -> JournalIdentityResolution
) async -> LocalJournalDiscoveryResult {
    let resolution = await fetchIdentity(ServiceMode.bundledServiceURL)
    switch resolution {
    case .mark(let mark, _):
        return .found(mark)
    case .uncommitted:
        return .uncommitted
    case .failed(let failure) where SetupModel.journalIsStillInItsFirstRun(failure):
        return .uncommitted
    case .failed(.instanceMismatch):
        return .notOwnJournal
    case .absent, .failed:
        return .fork
    }
}

@MainActor
func discoverLocalJournalPanelModel(
    fetchIdentity: @escaping @MainActor @Sendable (String) async -> JournalIdentityResolution,
    onDiskDiscovery: @escaping @MainActor @Sendable () async -> OnDiskJournalDiscovery
) async -> LocalJournalDiscoveryPanelModel {
    let result = await discoverLocalJournal(fetchIdentity: fetchIdentity)
    switch result {
    case .found(let mark):
        return .foundRunning(mark)
    case .uncommitted:
        return .uncommitted
    case .notOwnJournal:
        return .notOwnJournal
    case .fork:
        switch await onDiskDiscovery() {
        case .found(let path):
            return .foundOnDisk(path: path)
        case .none:
            return .none
        }
    }
}

func parseJournalPathFromConfigToml(_ raw: String) -> String? {
    for rawLine in raw.split(whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.isEmpty || line.hasPrefix("#") {
            continue
        }
        if line.hasPrefix("[") {
            return nil
        }

        let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else {
            continue
        }

        let key = parts[0].trimmingCharacters(in: .whitespaces)
        guard key == "journal" else {
            continue
        }

        let value = parts[1].trimmingCharacters(in: .whitespaces)
        guard let parsed = parseTOMLPathString(value) else {
            return nil
        }
        return standardizedJournalPath(parsed)
    }

    return nil
}

func discoverOnDiskJournal(
    configReader: SolstoneUserConfigReading = LiveSolstoneUserConfigReader(),
    fileReader: OnDiskJournalFileReading = LiveOnDiskJournalFileReader(),
    timeout: TimeInterval = 1.0
) async -> OnDiskJournalDiscovery {
    var candidates: [String] = []
    if let rawConfig = await configReader.readConfigToml(),
       let configuredPath = parseJournalPathFromConfigToml(rawConfig) {
        candidates.append(configuredPath)
    }

    let defaultPath = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        .appendingPathComponent( "journal", isDirectory: true)
        .standardizedFileURL
        .path
    if !candidates.contains(defaultPath) {
        candidates.append(defaultPath)
    }

    for candidate in candidates {
        do {
            let qualifies = try await withTimeout(seconds: timeout) {
                await journalDirectoryQualifies(at: candidate, using: fileReader)
            }
            if qualifies {
                return .found(path: candidate)
            }
        } catch {
            continue
        }
    }

    return .none
}

private func parseTOMLPathString(_ value: String) -> String? {
    guard let quote = value.first, quote == "\"" || quote == "'" else {
        return nil
    }

    var result = ""
    var index = value.index(after: value.startIndex)
    var closed = false

    while index < value.endIndex {
        let character = value[index]
        if quote == "\"", character == "\\" {
            let escapeIndex = value.index(after: index)
            guard escapeIndex < value.endIndex else {
                return nil
            }
            let escaped = value[escapeIndex]
            switch escaped {
            case "\\":
                result.append("\\")
            case "\"":
                result.append("\"")
            default:
                return nil
            }
            index = value.index(after: escapeIndex)
            continue
        }

        if character == quote {
            index = value.index(after: index)
            closed = true
            break
        }

        result.append(character)
        index = value.index(after: index)
    }

    guard closed else {
        return nil
    }

    let trailing = value[index...].trimmingCharacters(in: .whitespaces)
    guard !result.isEmpty, trailing.isEmpty || trailing.hasPrefix("#") else {
        return nil
    }

    return result
}

private func standardizedJournalPath(_ path: String) -> String {
    let expanded = (path as NSString).expandingTildeInPath
    return URL(fileURLWithPath: expanded, isDirectory: true)
        .standardizedFileURL
        .path
}

@MainActor
func resetForJournalRelink(
    appState: AppState,
    journalMarkDriver: JournalMarkConfirmationDriver
) {
    journalMarkDriver.resetForNewPairAttempt()
    appState.beginOwnerPairingAttempt()
}

/// What re-link or confirm tells the owner when it ends, and the code diagnostics keep for it.
/// A link that landed says nothing here: the mark question follows it.
struct SameMachineLinkOutcome: Equatable {
    enum Tone: Equatable {
        case notice
        case error
    }

    let message: String?
    let tone: Tone
    /// The journal answered but would not link this way, so a pasted pairing link is the way on.
    let offersPairingLink: Bool
    let evidence: DiagnosticEvidenceCode
}

func sameMachineLinkOutcome(
    for result: SameMachineHomePairingResult,
    failedAddress: String?
) -> SameMachineLinkOutcome {
    switch result {
    case .pairingStarted:
        return SameMachineLinkOutcome(message: nil, tone: .notice, offersPairingLink: false, evidence: .pairingSameMachinePaired)
    case .notEligible:
        return SameMachineLinkOutcome(
            message: UICopy.SAME_MACHINE_LINK_ALREADY_LINKED,
            tone: .notice,
            offersPairingLink: false,
            evidence: .pairingSameMachineAlreadyLinked
        )
    case .failed(let failure):
        return sameMachineLinkFailureOutcome(failure, failedAddress: failedAddress)
    }
}

private func sameMachineLinkFailureOutcome(
    _ failure: SameMachineHomePairingFailure,
    failedAddress: String?
) -> SameMachineLinkOutcome {
    func error(_ message: String, offersPairingLink: Bool = false, _ evidence: DiagnosticEvidenceCode) -> SameMachineLinkOutcome {
        SameMachineLinkOutcome(message: message, tone: .error, offersPairingLink: offersPairingLink, evidence: evidence)
    }

    switch failure {
    case .pairStart(.transport), .pairStart(.httpStatus(503)):
        return error(UICopy.SAME_MACHINE_LINK_UNREACHABLE, .pairingSameMachineUnreachable)
    case .pairStart(.notOwnJournal):
        return error(UICopy.LOCAL_JOURNAL_NOT_YOURS, .pairingSameMachineNotOwnJournal)
    case .pairStart(.httpStatus(let status)) where (400..<500).contains(status):
        return error(UICopy.SAME_MACHINE_LINK_REFUSED, offersPairingLink: true, .pairingSameMachineRefused)
    case .pairStart, .linkShape:
        return error(UICopy.SAME_MACHINE_LINK_UNEXPECTED, offersPairingLink: true, .pairingSameMachineUnexpectedAnswer)
    case .ceremony(.failed(let pairingFailure)):
        return error(pairingFailure.message(address: failedAddress), .pairingSameMachineCeremonyFailed)
    case .ceremony(.saveFailed):
        return error(UICopy.PAIRING_SAVE_FAILED, .pairingSameMachineSaveFailed)
    case .ceremony:
        return error(UICopy.SAME_MACHINE_LINK_UNFINISHED, .pairingSameMachineCeremonyFailed)
    case .pairingUnavailable:
        return error(UICopy.SAME_MACHINE_LINK_CREDENTIALS_UNAVAILABLE, .pairingSameMachineCredentialsUnavailable)
    case .differentHomeAlreadyPaired:
        return error(UICopy.SAME_MACHINE_LINK_OTHER_JOURNAL, .pairingSameMachineOtherJournalPaired)
    case .notVerified:
        return error(UICopy.SETUP_COULDNT_VERIFY_MARK, .pairingSameMachineCeremonyFailed)
    }
}

/// How Settings' same-computer link ended, in the terms of the rest of this flow.
func sameComputerLinkResult(for outcome: SupportingConnectionOutcome) -> SameMachineHomePairingResult {
    switch outcome {
    case .recorded, .alreadyRecorded:
        return .pairingStarted
    case .pairStartFailed(let kind):
        return .failed(.pairStart(kind))
    case .linkRejected(let rejection):
        return .failed(.linkShape(rejection))
    case .ceremonyFailed(let state):
        return .failed(.ceremony(state))
    case .durableInstanceMismatch:
        return .failed(.ceremony(.failed(.instanceMismatch)))
    case .fingerprintOrPinMismatch:
        return .failed(.linkShape(.unparsable))
    case .notEligible:
        return .failed(.differentHomeAlreadyPaired)
    case .stillSettingUp, .fetchAbsent, .fetchFailed, .recordFailed:
        return .failed(.notVerified)
    }
}

/// Whether a same-computer link that hasn't verified yet should try again: the pairing landed and
/// the tunnel hasn't answered. Anything else has been told something, so it stops.
private func sameComputerLinkShouldKeepTrying(_ outcome: SupportingConnectionOutcome) -> Bool {
    switch outcome {
    case .fetchAbsent, .fetchFailed:
        return true
    default:
        return false
    }
}

/// Settings' link to the journal on this Mac. It reads what the journal says it is, asks it for a
/// same-computer pairing link, and runs the checks same-computer setup runs: one direct loopback
/// candidate, a pin that matches, the same journal over the tunnel. No comparison is asked for, since
/// there's nothing independent to compare. A remote journal never comes through here.
/// This overload makes the older kind of pairing and only tests call it. Settings uses the keyed one below.
@MainActor
func runSettingsSameComputerLink(
    appState: AppState,
    journalMarkDriver: JournalMarkConfirmationDriver,
    startPairing: @escaping @MainActor @Sendable (
        _ baseURL: String,
        _ deviceLabel: String
    ) async -> Result<SameMachinePairStartResponse, SameMachinePairStartFailure>,
    localIdentity: @escaping @MainActor @Sendable (_ baseURL: String) async -> JournalIdentityResolution,
    retryAttempts: Int = 60,
    retryInterval: Duration = .milliseconds(500)
) async -> SameMachineLinkOutcome {
    let resuming = appState.sameComputerLinkAwaitsVerification ? appState.pendingSameComputerLink : nil
    if resuming == nil {
        resetForJournalRelink(appState: appState, journalMarkDriver: journalMarkDriver)
    }
    appState.recordDiagnosticEvidence(.pairingSameMachineStarted)

    func finish(_ result: SameMachineHomePairingResult) async -> SameMachineLinkOutcome {
        let outcome = sameMachineLinkOutcome(for: result, failedAddress: appState.pairingCoordinator.failedAddress)
        appState.recordDiagnosticEvidence(outcome.evidence)
        switch result {
        case .notEligible:
            await appState.restoreKeptJournalMark()
        case .failed(let failure):
            Logger.setup.notice("same-computer link did not complete: \(String(describing: failure), privacy: .public)")
            if !appState.pairingCoordinator.hasOpenInvalidation {
                await appState.restoreKeptJournalMark()
            }
        case .pairingStarted:
            break
        }
        return outcome
    }

    var pairStart: SameMachinePairStartResponse?
    let expected: PendingSameComputerLink
    if let resuming {
        expected = resuming
    } else {
        switch appState.tunnelLifecycleOwner.sameMachineStoredPairingState {
        case .noneHeld:
            break
        case .pairedHome:
            journalMarkDriver.startIfUnconfirmed(appState: appState)
            return await finish(.notEligible)
        case .differentHomeHeld:
            return await finish(.failed(.differentHomeAlreadyPaired))
        case .unavailable:
            return await finish(.failed(.pairingUnavailable))
        }
        let identity = await localIdentity(ServiceMode.bundledServiceURL)
        if case .failed(.instanceMismatch) = identity {
            return await finish(.failed(.pairStart(.notOwnJournal)))
        }
        guard case .mark(_, let instanceID) = identity else {
            return await finish(.failed(.pairStart(.transport)))
        }
        let deviceLabel = await SPLPairingDefaults.deviceLabelOffMainThread()
        switch await startPairing(ServiceMode.bundledServiceURL, deviceLabel) {
        case .success(let response):
            pairStart = response
            expected = PendingSameComputerLink(instanceID: instanceID, caFingerprint: response.caFingerprint.lowercased())
        case .failure(let failure):
            return await finish(.failed(.pairStart(failure.kind)))
        }
    }

    appState.pendingSameComputerLink = expected
    let placeholder = SameMachinePairStartResponse.resumingVerification(caFingerprint: expected.caFingerprint)
    var outcome = await appState.verifySameComputerLink(expected: expected, pairStart: pairStart ?? placeholder)
    var remaining = retryAttempts
    while sameComputerLinkShouldKeepTrying(outcome), remaining > 0, !Task.isCancelled {
        try? await Task.sleep(for: retryInterval)
        outcome = await appState.verifySameComputerLink(expected: expected, pairStart: pairStart ?? placeholder)
        remaining -= 1
    }

    // A pairing that landed but hasn't answered over the tunnel stays pending, so the tunnel coming
    // up can finish it without asking. Anything else ends this attempt.
    if !sameComputerLinkShouldKeepTrying(outcome) {
        appState.pendingSameComputerLink = nil
    }
    return await finish(sameComputerLinkResult(for: outcome))
}

extension AppState {
    @discardableResult
    func submitLocalKeyedInvitation(
        _ response: SameMachineKeyedPairStartResponse, handoff: SetupAcceptedStep5Snapshot? = nil
    ) async -> PairingFlowState {
        defer { response.fragment.wipe() }
        guard !Task.isCancelled,
              handoff == nil || (handoff == currentKeyedHandoff &&
                                  handoff?.expectedInstanceID == response.expectedJID) else {
            return .failed(.instanceMismatch)
        }
        var linkData: Data
        if let base = response.fragment.baseAddress, response.fragment.count > 0 {
            linkData = Data(bytes: base, count: response.fragment.count)
        } else {
            linkData = Data()
        }
        defer { wipeDataInPlace(&linkData) }
        // `sameComputer` stays false: it says where a link came from, which approves nothing. The id
        // the journal gave over this account's own socket, just now, is what does.
        isApprovingOwnJournal = true
        defer { isApprovingOwnJournal = false }
        await pairingCoordinator.submitKeyedPairingLink(
            linkData,
            sameComputer: false,
            expectedJID: response.expectedJID,
            expectedCAFingerprint: handoff?.expectedCAFingerprint,
            beforePaired: {
                await approveOwnJournal(socketJID: response.expectedJID, handoff: handoff)
            }
        )
        return pairingCoordinator.state
    }
}

@MainActor
func runSettingsSameComputerLink(
    appState: AppState,
    journalMarkDriver: JournalMarkConfirmationDriver,
    startKeyedPairing: @escaping @MainActor @Sendable () async -> Result<SameMachineKeyedPairStartResponse, SameMachinePairStartFailure>
) async -> SameMachineLinkOutcome {
    resetForJournalRelink(appState: appState, journalMarkDriver: journalMarkDriver)
    appState.recordDiagnosticEvidence(.pairingSameMachineStarted)

    func finish(_ result: SameMachineHomePairingResult) async -> SameMachineLinkOutcome {
        let outcome = sameMachineLinkOutcome(for: result, failedAddress: appState.pairingCoordinator.failedAddress)
        appState.recordDiagnosticEvidence(outcome.evidence)
        switch result {
        case .notEligible:
            await appState.restoreKeptJournalMark()
        case .failed(let failure):
            Logger.setup.notice("same-computer keyed link did not complete: \(String(describing: failure), privacy: .public)")
            if !appState.pairingCoordinator.hasOpenInvalidation {
                await appState.restoreKeptJournalMark()
            }
        case .pairingStarted:
            break
        }
        return outcome
    }

    switch appState.tunnelLifecycleOwner.sameMachineStoredPairingState {
    case .noneHeld:
        break
    case .pairedHome:
        journalMarkDriver.startIfUnconfirmed(appState: appState)
        return await finish(.notEligible)
    case .differentHomeHeld:
        return await finish(.failed(.differentHomeAlreadyPaired))
    case .unavailable:
        return await finish(.failed(.pairingUnavailable))
    }

    switch await startKeyedPairing() {
    case .success(let response):
        let finalState = await appState.submitLocalKeyedInvitation(response)
        if finalState == .paired {
            return await finish(.pairingStarted)
        }
        return await finish(.failed(.ceremony(finalState)))
    case .failure(let failure):
        return await finish(.failed(.pairStart(failure.kind)))
    }
}

@MainActor
func runOwnerSameMachineLink(
    appState: AppState, journalMarkDriver: JournalMarkConfirmationDriver
) async -> SameMachineLinkOutcome {
    return await runSettingsSameComputerLink(
        appState: appState, journalMarkDriver: journalMarkDriver,
        startKeyedPairing: appState.startLocalKeyedPairing
    )
}

/// The owner's re-link or confirm for the journal on this Mac, end to end except for what the
/// settings pane shows. The mark question is owed again, the attempt and its ending are kept for
/// diagnostics, and a Mac that turns out to be linked already re-asks a mark still unanswered.
/// This overload makes the older kind of pairing and only tests call it. The app uses the keyed one above.
@MainActor
func runOwnerSameMachineLink(
    appState: AppState,
    journalMarkDriver: JournalMarkConfirmationDriver,
    startPairing: @escaping @MainActor @Sendable (
        _ baseURL: String,
        _ deviceLabel: String
    ) async -> Result<SameMachinePairStartResponse, SameMachinePairStartFailure>
) async -> SameMachineLinkOutcome {
    resetForJournalRelink(appState: appState, journalMarkDriver: journalMarkDriver)
    appState.recordDiagnosticEvidence(.pairingSameMachineStarted)

    let result = await performSameMachineHomePairing(
        baseURL: ServiceMode.bundledServiceURL,
        existingPairing: appState.tunnelLifecycleOwner.sameMachineStoredPairingState,
        startPairing: startPairing,
        submitPairingLink: { exactPairLink in
            await appState.pairingCoordinator.submitPairingLink(exactPairLink)
            return appState.pairingCoordinator.state
        }
    )

    let outcome = sameMachineLinkOutcome(for: result, failedAddress: appState.pairingCoordinator.failedAddress)
    appState.recordDiagnosticEvidence(outcome.evidence)
    switch result {
    case .pairingStarted:
        if appState.pairingCoordinator.state == .alreadyConnected {
            await appState.restoreKeptJournalMark()
        }
    case .notEligible:
        journalMarkDriver.startIfUnconfirmed(appState: appState)
        await appState.restoreKeptJournalMark()
    case .failed(let failure):
        Logger.setup.notice("same-machine link did not complete: \(String(describing: failure), privacy: .public)")
        if !appState.pairingCoordinator.hasOpenInvalidation {
            await appState.restoreKeptJournalMark()
        }
    }
    return outcome
}

/// How a pasted pairing link ended, for diagnostics. A switch still waiting on the owner has
/// not ended, so it keeps no code.
func pairingLinkEvidence(for state: PairingFlowState) -> DiagnosticEvidenceCode? {
    switch state {
    case .paired, .alreadyConnected, .switched:
        return .pairingLinkPaired
    case .failed:
        return .pairingLinkFailed
    case .saveFailed:
        return .pairingLinkSaveFailed
    case .idle, .pairing, .switchConfirmPending, .switchMarkPending, .switchDeclined:
        return nil
    }
}

/// Where a saved journal address sends, as host and port only, for owner copy.
func journalAddressForOwner(_ serverURL: String?) -> String? {
    guard let serverURL,
          let components = URLComponents(string: serverURL),
          let host = components.host,
          !host.isEmpty else {
        return nil
    }
    guard let port = components.port else {
        return host
    }
    return "\(host):\(port)"
}

func resolvedJournalDisplayName(
    isConfirmed: Bool,
    mark: JournalMark?
) -> String {
    guard isConfirmed else {
        return UICopy.SETTINGS_SETUP_JOURNAL_LINK_LABEL
    }
    if let mark {
        return JournalMarkSlot.join(mark.words)
    }
    return JournalMarkUnavailable.slot
}
