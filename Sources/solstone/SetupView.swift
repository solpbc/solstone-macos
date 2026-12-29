// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import JournalMarkKit
import SetupChrome
import SolstoneCore
import SwiftUI

// The window test process can host SwiftUI without AppKit exporting an AX tree.
// Report the identifiers on the mounted controls, including duplicates.
#if DEBUG || SOLSTONE_TEST_SUPPORT
struct SetupControlIDs: PreferenceKey {
    static let defaultValue: [String] = []
    static func reduce(value: inout [String], nextValue: () -> [String]) {
        value += nextValue()
    }
}
#endif

extension View {
    func setupControl(_ id: String) -> some View {
        #if DEBUG || SOLSTONE_TEST_SUPPORT
        accessibilityIdentifier(id).preference(key: SetupControlIDs.self, value: [id])
        #else
        accessibilityIdentifier(id)
        #endif
    }
}

struct SetupView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openWindow) private var openWindow
    @Bindable var model: SetupModel
    let appState: AppState
    let journalMarkDriver: JournalMarkConfirmationDriver
    var sun: SunArcBackgroundView = SunArcBackgroundView()
    var welcomeFrameTime: TimeInterval?
    var localJournalOffer: AnyView?
    var journalLaunchInProgress = false
    var onLocalStart: (String) -> Void = { _ in }

    @State private var localSaveFailed = false
    @State private var pairingLinkInput: String = ""
    @State private var localLinkError: String?

    private func pairOnThisMac() {
        localLinkError = nil
        Task {
            let outcome = await runOwnerSameMachineLink(appState: appState, journalMarkDriver: journalMarkDriver)
            if outcome.tone == .error { localLinkError = outcome.message }
        }
    }
    @State private var setupWindowPairingSucceeded = false
    @State var connectChoiceRevealed = false
    @State var guideExpanded = false

    private var isRevealOpen: Bool {
        connectChoiceRevealed
            || !pairingLinkInput.isEmpty
            || appState.pendingPairingLink != nil
            || appState.pendingPairingLinkError != nil
            || localLinkError != nil
            || model.ownerPairingError != nil
            || appState.pairingCoordinator.state != .idle
    }

    var body: some View {
        SetupWindow(appLabel: UICopy.SETUP_APP_LABEL, windowTitle: UICopy.SETUP_WINDOW_TITLE,
                    background: sun, welcome: showsEntry) {
            if let phase = model.phase {
                AXStateCompanion(
                    id: AXID.Settings.Setup.phase,
                    value: phase.rawValue
                )
                VStack(spacing: 0) {
                    if phase != .connection, showKeyedComparisonAction {
                        heldComparison
                            .padding()
                    }
                    if appState.showingDisconnectFirst, appState.tunnelLifecycleOwner.hasPersistedPairing {
                        Text(MacStrings.macos_pairing_alreadypaired())
                            .padding()
                    }
                    if pairingEnded {
                        SetupErrorText(MacStrings.macos_app_pairingwasrevokedpairagaintoreconnect())
                            .padding()
                    }
                    switch phase {
                    case .journal:
                        journalStepView
                    case .microphone:
                        microphoneStepView
                    case .screen:
                        screenStepView
                    case .connection:
                        connectionStepView
                    }
                }
            }
        }
        .onAppear {
            if appState.pendingPairingLink != nil {
                consumePendingPairingLink()
            }
        }
        .onChange(of: model.keyedComparisonRequest, initial: true) { _, request in
            guard let request else { return }
            let key = request.uuidString
            journalMarkDriver.startIfNeeded(for: key) {
                await appState.markForAnswer(questionKey: key)
            }
        }
        .onChange(of: journalMarkDriver.isPresented) { _, presented in
            if !presented { model.keyedComparisonClosed() }
        }
        .onChange(of: appState.pendingPairingLink) { _, newValue in
            if newValue != nil {
                consumePendingPairingLink()
            }
        }
        .onChange(of: pairingLinkInput) { oldValue, newValue in
            model.setJournalPairingLinkHeld(!newValue.isEmpty || appState.pendingPairingLink != nil)
            if !oldValue.isEmpty && newValue.isEmpty && appState.pendingPairingLink == nil && !setupWindowPairingSucceeded {
                model.startJournalPhase()
            }
        }
        .onChange(of: appState.pairingCoordinator.state) { _, newState in
            if SetupPairingLinkOffer.clearsSetupLink(on: newState) {
                localLinkError = nil
                setupWindowPairingSucceeded = true
                pairingLinkInput = ""
            }
        }
    }

    // MARK: - Footer Helper

    @ViewBuilder
    private func stepFooter(phase: SetupPhase, @ViewBuilder primary: () -> some View = { EmptyView() }) -> some View {
        let progressVal = SetupStepProgress.value(phase: phase)
        let dest = SetupBack.destination(from: phase)
        let downloadRows = (model.isPeerSupportingSetup && phase != .journal)
            ? SetupDownloadPresentation.rows(downloads: model.downloadProgress.downloads)
            : []

        SetupFooter(
            back: {
                if let dest {
                    Button {
                        model.setPhase(dest)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                            Text(UICopy.SETUP_BACK)
                        }
                    }
                    .buttonStyle(SetupTextButtonStyle())
                }
            },
            progress: {
                if let progressVal {
                    SetupProgress(
                        index: progressVal.index,
                        count: progressVal.count,
                        label: UICopy.setupStepProgress(n: progressVal.index, m: progressVal.count)
                    )
                }
            },
            downloads: {
                if !downloadRows.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(downloadRows.enumerated()), id: \.offset) { _, row in
                            SetupDownloadRow(
                                name: row.name,
                                detail: row.detail,
                                fraction: row.fraction,
                                indeterminate: row.indeterminate,
                                actionTitle: row.actionTitle,
                                actionEnabled: model.downloadProgress.actionsEnabled,
                                action: {
                                    if let action = row.action {
                                        model.performDownloadAction(action)
                                    }
                                }
                            )
                        }
                    }
                }
            },
            primary: primary
        )
    }

    // MARK: - Journal Step

    private var showsEntry: Bool {
        model.phase == .journal && (journalStepContent == .create || journalStepContent == .omitted)
    }

    private var showsWelcome: Bool {
        model.phase == .journal && !isRevealOpen && journalStepContent == .create
    }

    private var statusCaption: String? {
        SetupJournalStatus.caption(flowState: model.freshFlow.state, journalPollingText: model.journalPollingText)
    }

    private var journalStepContent: SetupJournalStepContent {
        SetupJournalStep.content(
            isOwnerComparison: model.continuation?.mode == .ownerComparison && appState.confirmedMark == nil,
            isPeerSupporting: model.isPeerSupportingSetup,
            hasMark: (appState.confirmedMark ?? model.olderDiscoveredMark) != nil,
            hasError: model.journalPollingError != nil,
            hasStatus: statusCaption != nil,
            linkWaiting: !pairingLinkInput.isEmpty || appState.pendingPairingLink != nil
        )
    }

    private var journalStepView: some View {
        journalStepView(content: journalStepContent, statusCaption: statusCaption)
    }

    @ViewBuilder
    private func journalStepView(content: SetupJournalStepContent, statusCaption: String?) -> some View {
        let showPairingBlock = SetupPairingLinkOffer.isVisible(
            phase: .journal,
            isPeerSupportingSetup: model.isPeerSupportingSetup,
            hasPendingPairing: hasPendingPairing,
            setupWindowPairingSucceeded: setupWindowPairingSucceeded
        )

        switch content {
        case .create, .omitted:
            if showsWelcome {
                HStack(spacing: 44) {
                    WelcomeIllustration(frameTime: welcomeFrameTime)
                    VStack(alignment: .leading, spacing: 16) {
                        Text(UICopy.SETUP_WELCOME_HEADLINE)
                            .font(JournalMarkFont.isRegistered
                                ? .custom("Comfortaa-Bold", size: 34, relativeTo: .largeTitle)
                                : .system(size: 34, weight: .bold, design: .rounded))
                            .lineSpacing(JournalMarkFont.lineSpacing(for: UICopy.SETUP_WELCOME_HEADLINE, size: 34))
                            .tracking(-1)
                            .foregroundStyle(SetupChromeColor.ink(for: colorScheme))
                        Text(MacStrings.macos_local_welcome())
                            .font(.system(size: 17))
                            .lineSpacing(4)
                            .foregroundStyle(SetupChromeColor.softInk(for: colorScheme))
                            .fixedSize(horizontal: false, vertical: true)
                        VStack(spacing: 14) {
                            if model.canChooseLocalSetup { startLocallyButton }
                            if model.canChooseCreate { createButton }
                            Button { connectChoiceRevealed = true } label: {
                                Text(MacStrings.macos_local_existing())
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundStyle(SetupChromeColor.orangeText(for: colorScheme))
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        .frame(maxWidth: 372)
                        .padding(.top, 12)
                    }
                    .frame(maxWidth: 410, alignment: .leading)
                }
                .padding(28)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                connectEntry
            }

        case .ownerComparison:
            SetupStep(
                headline: UICopy.SETUP_JOURNAL_CARD_HEADING,
                explanations: []
            ) {
                SetupCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(UICopy.SETUP_CONNECT_TO_YOUR_JOURNAL).font(.headline)
                        if model.canChooseLocalSetup { startLocallyButton }
                        if model.canChooseCreate { createButton }
                        if showPairingBlock {
                            Divider()
                            pairingLinkBlock
                        }
                    }
                }
            } footer: {
                // Unnumbered: no progress and no primary, so no footer bar at all.
                EmptyView()
            }

        case .peerSupporting:
            SetupStep(
                headline: UICopy.SETUP_JOURNAL_CARD_HEADING,
                explanations: []
            ) {
                SetupCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(UICopy.SETUP_OPEN_THE_JOURNAL_APP_TO_CONTINUE)
                            .font(.headline)
                        if let text = model.journalPollingText {
                            Text(text)
                                .font(.caption)
                                .foregroundStyle(SetupChromeColor.softInk(for: colorScheme))
                        }
                        if let error = model.journalPollingError {
                            SetupErrorText(error)
                            if model.journalPollingOffersJournalAppDownload {
                                JournalAppDownloadLink()
                            }
                            Button(UICopy.SETUP_TRY_AGAIN) {
                                model.retryJournalPhase()
                            }
                            .buttonStyle(SetupSecondaryButtonStyle())
                            .accessibilityIdentifier(AXID.Settings.Setup.Journal.retry)
                        }
                        if showPairingBlock {
                            Divider()
                            pairingLinkBlock
                        }
                    }
                }
            } footer: {
                // Unnumbered: no progress and no primary, so no footer bar at all.
                EmptyView()
            }

        case .mark:
            SetupStep(
                headline: UICopy.SETUP_JOURNAL_CARD_HEADING,
                explanations: []
            ) {
                SetupCard {
                    VStack(alignment: .leading, spacing: 12) {
                        if let mark = appState.confirmedMark ?? model.olderDiscoveredMark {
                            JournalMarkView(mark: mark, isConfirmed: appState.isJournalMarkCompared)
                            HStack {
                                if !appState.isJournalMarkConfirmed {
                                    Button(MacStrings.macos_desktop_shared_setup_pair()) {
                                        pairOnThisMac()
                                    }
                                    .buttonStyle(SetupSecondaryButtonStyle())
                                    .accessibilityIdentifier(AXID.Settings.Setup.Journal.retry)
                                }

                                Button(UICopy.SETUP_CONTINUE) {
                                    model.continueFromOlderJournal()
                                }
                                .buttonStyle(SetupPrimaryButtonStyle())
                                .accessibilityIdentifier(AXID.Settings.Setup.Journal.continue)
                            }
                        } else {
                            SetupMarkSlot.withoutMark(isConfirmed: appState.isJournalMarkConfirmed)
                        }
                        if showPairingBlock {
                            Divider()
                            pairingLinkBlock
                        }
                    }
                }
            } footer: {
                // Unnumbered: no progress and no primary, so no footer bar at all.
                EmptyView()
            }

        case .failure:
            SetupStep(
                headline: UICopy.SETUP_JOURNAL_CARD_HEADING,
                explanations: []
            ) {
                SetupCard {
                    VStack(alignment: .leading, spacing: 12) {
                        if let error = model.journalPollingError {
                            SetupErrorText(error)
                        }
                        if model.journalPollingOffersJournalAppDownload {
                            JournalAppDownloadLink()
                        }
                        Button(UICopy.SETUP_TRY_AGAIN) {
                            if model.canChooseCreate { model.chooseCreate() }
                            else { model.retryJournalPhase() }
                        }
                        .buttonStyle(SetupPrimaryButtonStyle())
                        .accessibilityIdentifier(AXID.Settings.Setup.Journal.retry)

                        if model.canChooseLocalSetup { startLocallyButton }
                        if showPairingBlock {
                            Divider()
                            pairingLinkBlock
                        }
                    }
                }
            } footer: {
                // Unnumbered: no progress and no primary, so no footer bar at all.
                EmptyView()
            }

        case .activity:
            SetupStep(
                headline: UICopy.SETUP_JOURNAL_CARD_HEADING,
                explanations: []
            ) {
                SetupCard {
                    VStack(alignment: .leading, spacing: 12) {
                        if let statusCaption {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text(statusCaption)
                                    .font(.caption)
                                    .foregroundStyle(SetupChromeColor.softInk(for: colorScheme))
                            }
                        }
                        if showPairingBlock {
                            Divider()
                            pairingLinkBlock
                        }
                    }
                }
            } footer: {
                // Unnumbered: no progress and no primary, so no footer bar at all.
                EmptyView()
            }
        }
    }

    // MARK: - Step 5 (Microphone)

    private var microphoneStepView: some View {
        let showPairingBlock = SetupPairingLinkOffer.isVisible(
            phase: .microphone,
            isPeerSupportingSetup: model.isPeerSupportingSetup,
            hasPendingPairing: hasPendingPairing,
            setupWindowPairingSucceeded: setupWindowPairingSucceeded
        )

        return SetupStep(
            headline: UICopy.SETUP_MICROPHONE_HEADLINE,
            explanations: [UICopy.SETUP_MICROPHONE_EXPLAINER]
        ) {
            SetupCard {
                VStack(alignment: .leading, spacing: 14) {
                    SetupMicrophoneProofView(appState: appState, model: model)

                    if let error = model.acknowledgementError {
                        HStack(spacing: 8) {
                            SetupErrorText(error)
                            Button(UICopy.SETUP_TRY_AGAIN) {
                                model.ingestStep5IfNeeded()
                            }
                            .buttonStyle(SetupTextButtonStyle())
                        }
                    }

                    if showPairingBlock {
                        Divider()
                        pairingLinkBlock
                    }
                }
            }
        } footer: {
            stepFooter(phase: .microphone) {
                if appState.config.isMicrophoneCaptureEnabled {
                    Button(UICopy.SETUP_CONTINUE) {
                        model.continueFromMicrophone()
                    }
                    .buttonStyle(SetupPrimaryButtonStyle())
                    .accessibilityIdentifier(AXID.Settings.Setup.Microphone.continue)
                    .keyboardShortcut(SetupReturnKey.shortcut(pairingLinkWaiting: hasPendingPairing))
                }
            }
        }
    }

    // MARK: - Step 6 (Screen & Computer Sound)

    private var screenStepView: some View {
        let showPairingBlock = SetupPairingLinkOffer.isVisible(
            phase: .screen,
            isPeerSupportingSetup: model.isPeerSupportingSetup,
            hasPendingPairing: hasPendingPairing,
            setupWindowPairingSucceeded: setupWindowPairingSucceeded
        )

        return SetupStep(
            headline: UICopy.SETUP_SCREEN_HEADLINE,
            explanations: [UICopy.SETUP_SCREEN_EXPLAINER, UICopy.SETUP_SCREEN_STORAGE, UICopy.SETUP_SCREEN_LEFT_OUT]
        ) {
            SetupCard {
                VStack(alignment: .leading, spacing: 14) {
                    SetupScreenProofView(appState: appState, model: model)

                    if let error = model.acknowledgementError {
                        HStack(spacing: 8) {
                            SetupErrorText(error)
                            Button(UICopy.SETUP_TRY_AGAIN) {
                                model.ingestStep5IfNeeded()
                            }
                            .buttonStyle(SetupTextButtonStyle())
                        }
                    }

                    if showPairingBlock {
                        Divider()
                        pairingLinkBlock
                    }
                }
            }
        } footer: {
            stepFooter(phase: .screen) {
                if appState.config.isScreenCaptureEnabled {
                    Button(UICopy.SETUP_CONTINUE) {
                        model.continueFromScreen()
                    }
                    .buttonStyle(SetupPrimaryButtonStyle())
                    .accessibilityIdentifier(AXID.Settings.Setup.Screen.continue)
                    .keyboardShortcut(SetupReturnKey.shortcut(pairingLinkWaiting: hasPendingPairing))
                }
            }
        }
    }

    // MARK: - Step 7 (Connection)

    private var showKeyedComparisonAction: Bool {
        appState.canResumeKeyedComparison && !journalMarkDriver.isPresented
    }

    private var pairingEnded: Bool {
        appState.tunnelLifecycleOwner.pairingEnded
    }

    @ViewBuilder
    private var heldComparison: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(UICopy.JOURNAL_MARK_HELD)
            Text(UICopy.JOURNAL_MARK_HELD_CAPTION).font(.caption)
            Button(UICopy.JOURNAL_MARK_CONFIRM_ACTION) {
                journalMarkDriver.resumeKeyedComparison(appState: appState)
            }
            .buttonStyle(SetupPrimaryButtonStyle())
        }
    }

    private var isBranchVerified: Bool {
        guard case .connected = appState.pairingCoordinator.tunnelState else {
            return false
        }
        if model.isPeerSupportingSetup {
            if case .connected = model.connectionStepState {
                return true
            }
            return false
        } else {
            return appState.isJournalMarkConfirmed
        }
    }

    private var connectionStepView: some View {
        let tunnelConnected: Bool = {
            if case .connected = appState.pairingCoordinator.tunnelState { return true }
            return false
        }()
        let heading = SetupConnectionStep.content(
            isPeerSupporting: model.isPeerSupportingSetup,
            state: pairingEnded ? .idle : model.connectionStepState,
            tunnelConnected: tunnelConnected && appState.isJournalMarkConfirmed,
            ownerMarkWords: appState.confirmedMark?.words
        )
        let showPairingBlock = SetupPairingLinkOffer.isVisible(
            phase: .connection,
            isPeerSupportingSetup: model.isPeerSupportingSetup,
            hasPendingPairing: hasPendingPairing,
            setupWindowPairingSucceeded: setupWindowPairingSucceeded
        )
        let explanations: [String] = {
            if heading.headline != UICopy.SETUP_CONNECT_TO_YOUR_JOURNAL {
                return [UICopy.SETUP_CONNECTED_EXPLANATION]
            }
            return []
        }()

        return SetupStep(
            headline: heading.headline,
            explanations: explanations
        ) {
            SetupCard {
                VStack(alignment: .leading, spacing: 14) {
                    if showKeyedComparisonAction {
                        heldComparison
                    } else if pairingEnded {
                        if !showPairingBlock { pairingLinkBlock }
                    } else if model.isPeerSupportingSetup {
                        switch model.connectionStepState {
                        case .connecting, .idle:
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text(UICopy.SETUP_CONNECTING_TO_YOUR_JOURNAL)
                                    .font(.caption)
                                    .foregroundStyle(SetupChromeColor.softInk(for: colorScheme))
                            }
                        case .failed(let msg):
                            SetupMarkSlot.afterFailedConnection(message: msg, isConfirmed: appState.isJournalMarkConfirmed)
                            SetupErrorText(msg)
                            Button(UICopy.SETUP_TRY_AGAIN) {
                                model.retryConnection()
                            }
                            .buttonStyle(SetupPrimaryButtonStyle())
                            .accessibilityIdentifier(AXID.Settings.Setup.Connection.retry)
                            if !showPairingBlock && !appState.cachedHasDurablePairing {
                                pairingLinkBlock
                            }
                        case .connected(let mark):
                            JournalMarkView(mark: mark, isConfirmed: true)
                        }
                    } else {
                        if let mark = appState.confirmedMark {
                            JournalMarkView(mark: mark, isConfirmed: appState.isJournalMarkCompared)
                        } else {
                            SetupMarkSlot.withoutMark(isConfirmed: appState.isJournalMarkConfirmed)
                            Button(UICopy.SETUP_TRY_AGAIN) {
                                pairOnThisMac()
                            }
                            .buttonStyle(SetupPrimaryButtonStyle())
                            .accessibilityIdentifier(AXID.Settings.Setup.Connection.retry)
                        }
                    }

                    Divider()

                    SetupToggle(
                        isOn: Binding(
                            get: { appState.isLoginItemEnabled },
                            set: { appState.setLoginItemEnabled($0) }
                        ),
                        label: MacStrings.macos_desktop_shared_setup_startatlogin(),
                        accessibilityIdentifier: AXID.Settings.Setup.Connection.loginItem
                    )

                    if let error = appState.loginItemError {
                        SetupErrorText(error)
                    }

                    if let error = model.acknowledgementError {
                        HStack(spacing: 8) {
                            SetupErrorText(error)
                            Button(UICopy.SETUP_TRY_AGAIN) {
                                model.ingestStep5IfNeeded()
                            }
                            .buttonStyle(SetupTextButtonStyle())
                        }
                    }

                    if let error = model.finalOpenError {
                        HStack(spacing: 8) {
                            SetupErrorText(error)
                            Button(UICopy.SETUP_TRY_AGAIN) {
                                model.performSetupFinalOpen(openWindow: { openWindow(id: $0) })
                            }
                            .buttonStyle(SetupTextButtonStyle())
                        }
                    }

                    if showPairingBlock {
                        Divider()
                        pairingLinkBlock
                    }
                }
            }
        } footer: {
            stepFooter(phase: .connection) {
                Button(UICopy.SETUP_OPEN_YOUR_JOURNAL) {
                    model.performSetupFinalOpen(openWindow: { openWindow(id: $0) })
                }
                .buttonStyle(SetupPrimaryButtonStyle())
                .accessibilityIdentifier(AXID.Settings.Setup.Connection.openJournal)
                .disabled(!isBranchVerified)
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    private var hasPendingPairing: Bool {
        appState.pendingPairingLink != nil
            || !pairingLinkInput.isEmpty
            || localLinkError != nil
            || model.ownerPairingError != nil
            || appState.pendingPairingLinkError != nil
    }

    @ViewBuilder
    private var startLocallyButton: some View {
        let action = Button {
            localSaveFailed = !model.finishLocally()
            if !localSaveFailed { onLocalStart(pairingLinkInput) }
        } label: {
            Text(MacStrings.macos_local_start()).frame(maxWidth: .infinity)
        }
        .keyboardShortcut(SetupReturnKey.shortcut(pairingLinkWaiting: isRevealOpen))
        if showsEntry {
            action.buttonStyle(WelcomeActionStyle(primary: true, quiet: !showsWelcome))
        } else {
            action.buttonStyle(SetupPrimaryButtonStyle())
        }
        if localSaveFailed { SetupErrorText(MacStrings.macos_local_save()) }
    }

    @ViewBuilder
    private var createButton: some View {
        let action = Button {
            model.chooseCreate()
        } label: {
            Text(MacStrings.macos_local_create()).frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier(AXID.Settings.Setup.Journal.create)
        .disabled(journalLaunchInProgress)
        if showsEntry {
            action.buttonStyle(WelcomeActionStyle(primary: false))
        } else {
            action.buttonStyle(SetupSecondaryButtonStyle())
        }
    }

    /// A held link stays mounted while the owner considers their options.
    private var connectEntry: some View {
        VStack(alignment: .leading, spacing: 0) {
            if connectChoiceRevealed && !hasPendingPairing && appState.pairingCoordinator.state == .idle {
                Button {
                    connectChoiceRevealed = false
                    guideExpanded = false
                } label: {
                    Label(UICopy.SETUP_BACK, systemImage: "chevron.left")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(SetupChromeColor.orangeText(for: colorScheme))
                        .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .disabled(model.requestingLocalInvitation)
            }
            HStack(spacing: 40) {
                VStack(alignment: .leading, spacing: 14) {
                    Text(MacStrings.macos_local_connect())
                        .font(.custom("Comfortaa-Bold", size: 29, relativeTo: .title))
                        .lineSpacing(max(3, JournalMarkFont.lineSpacing(for: MacStrings.macos_local_connect(), size: 29)))
                        .tracking(-0.8)
                        .foregroundStyle(SetupChromeColor.ink(for: colorScheme))
                    Text(MacStrings.macos_local_find())
                    Text(MacStrings.macos_local_steps())
                    Text(MacStrings.macos_local_more()).font(.system(size: 15))
                    DisclosureGroup(isExpanded: $guideExpanded) {
                        PairingDashboard(animate: welcomeFrameTime == nil)
                    } label: {
                        Text(MacStrings.macos_local_demowhere())
                            .fontWeight(.semibold)
                            .foregroundStyle(SetupChromeColor.orangeText(for: colorScheme))
                    }
                }
                .font(.system(size: 17))
                .lineSpacing(3)
                .foregroundStyle(SetupChromeColor.softInk(for: colorScheme))
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    connectActions
                }
                .defaultScrollAnchor(.center, for: .alignment)
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, 30)
        .padding(.vertical, 12)
    }

    private var connectActions: some View {
        VStack(spacing: 14) {
            if connectChoiceRevealed && !hasPendingPairing &&
                (model.canDiscoverJournal || model.requestingLocalInvitation) {
                localJournalOffer
            }
            Group {
                pairingLinkBlock
                if model.canChooseCreate { createButton }
                if model.canChooseLocalSetup { startLocallyButton }
            }
            .disabled(model.requestingLocalInvitation || appState.pairingCoordinator.state == .pairing)
        }
        .padding(20)
        .background(SetupChromeColor.sheet(for: colorScheme), in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(SetupChromeColor.hairline(for: colorScheme)))
    }

    private var pairingLinkBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(MacStrings.macos_settings_pairinglink())
                .font(.subheadline)
                .foregroundStyle(SetupChromeColor.softInk(for: colorScheme))
            HStack(spacing: 8) {
                TextField(MacStrings.macos_setup_pairinglinkplaceholder(), text: $pairingLinkInput)
                    .textFieldStyle(.roundedBorder)
                    .setupControl(AXID.Settings.Service.pairingLink)
                Button(MacStrings.macos_settings_connect()) {
                    Task {
                        _ = await appState.submitPairingInput(pairingLinkInput)
                    }
                }
                .buttonStyle(SetupSecondaryButtonStyle())
                .setupControl(AXID.Settings.Service.pairingConnect)
                .disabled(pairingLinkInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if !showsEntry { PairingLinkHelp() }
            if let error = model.ownerPairingError ?? appState.pendingPairingLinkError ?? localLinkError {
                SetupErrorText(error)
            }
            switch appState.pairingCoordinator.state {
            case .failed(let failure):
                SetupErrorText(failure.message(address: appState.pairingCoordinator.failedAddress))
            case .saveFailed:
                SetupErrorText(UICopy.PAIRING_SAVE_FAILED)
            default:
                EmptyView()
            }
        }
    }

    private func consumePendingPairingLink() {
        model.setJournalPairingLinkHeld(true)
        guard let pending = appState.takePendingPairingLink(forSetup: true) else { return }
        pairingLinkInput = pending
    }
}

/// Return activates a step's one footer primary, as it does on the journal app's steps, except
/// while a pairing link is typed or waiting: then Return belongs to the link, never to continue.
enum SetupReturnKey {
    static func shortcut(pairingLinkWaiting: Bool) -> KeyboardShortcut? {
        pairingLinkWaiting ? nil : .defaultAction
    }
}

/// The native sequence starts from the journal app on this Mac, so after its
/// first step there is no other journal to choose. Pairing elsewhere stays
/// offered in the older setup on every step, on the first step of the native
/// sequence, whenever a pairing link or its error is waiting to be seen, and
/// is hidden on later steps after setup-window pairing succeeds.
enum SetupPairingLinkOffer {
    static func isVisible(
        phase: SetupPhase,
        isPeerSupportingSetup: Bool,
        hasPendingPairing: Bool,
        setupWindowPairingSucceeded: Bool
    ) -> Bool {
        if hasPendingPairing { return true }
        if setupWindowPairingSucceeded && phase != .journal { return false }
        return !isPeerSupportingSetup || phase == .journal
    }

    static func clearsSetupLink(on state: PairingFlowState) -> Bool {
        switch state {
        case .paired, .alreadyConnected, .switched:
            return true
        case .idle, .pairing, .switchConfirmPending, .switchMarkPending, .switchDeclined, .saveFailed, .failed:
            return false
        }
    }
}

enum SetupJournalStepContent: Equatable {
    case ownerComparison
    case peerSupporting
    case mark
    case failure
    case activity
    case create
    case omitted
}

enum SetupJournalStep {
    static func content(
        isOwnerComparison: Bool,
        isPeerSupporting: Bool,
        hasMark: Bool,
        hasError: Bool,
        hasStatus: Bool,
        linkWaiting: Bool
    ) -> SetupJournalStepContent {
        if isOwnerComparison { return .ownerComparison }
        if isPeerSupporting { return .peerSupporting }
        if hasMark { return .mark }
        if hasError { return .failure }
        if hasStatus { return .activity }
        if !linkWaiting { return .create }
        return .omitted
    }
}

struct SetupConnectionStepContent: Equatable {
    let headline: String
    let showsConnectedCaption: Bool
}

enum SetupConnectionStep {
    static func content(
        isPeerSupporting: Bool,
        state: SetupModel.ConnectionStepState,
        tunnelConnected: Bool,
        ownerMarkWords: [String]? = nil
    ) -> SetupConnectionStepContent {
        if isPeerSupporting {
            switch state {
            case .connected(let mark):
                return SetupConnectionStepContent(
                    headline: mark.words.isEmpty
                        ? UICopy.SETUP_CONNECTED_TO_YOUR_JOURNAL
                        : UICopy.connectedTo(mark: JournalMarkSlot.join(mark.words)),
                    showsConnectedCaption: false
                )
            case .idle, .connecting, .failed:
                return SetupConnectionStepContent(
                    headline: UICopy.SETUP_CONNECT_TO_YOUR_JOURNAL,
                    showsConnectedCaption: false
                )
            }
        } else if tunnelConnected {
            let words = ownerMarkWords ?? []
            return SetupConnectionStepContent(
                headline: words.isEmpty
                    ? UICopy.SETUP_CONNECTED_TO_YOUR_JOURNAL
                    : UICopy.connectedTo(mark: JournalMarkSlot.join(words)),
                showsConnectedCaption: false
            )
        } else {
            return SetupConnectionStepContent(
                headline: UICopy.SETUP_CONNECT_TO_YOUR_JOURNAL,
                showsConnectedCaption: false
            )
        }
    }
}

enum SetupJournalStatus {
    static func caption(flowState: FreshJournalState, journalPollingText: String?) -> String? {
        switch flowState {
        case .acquiring:
            let message = flowState.ownerStatusMessage
            return message.isEmpty ? nil : message
        case .launching:
            return UICopy.SETUP_OPENING_YOUR_JOURNAL
        case .idle, .waitingForJournal, .failed:
            return journalPollingText
        }
    }
}

/// The mark slot when setup has no mark to draw. It never disappears: a confirmed journal whose
/// read failed is unavailable, and anything else has no identity to show yet.
enum SetupMarkSlot: Equatable, View {
    case generic
    case unavailable

    static func withoutMark(isConfirmed: Bool) -> SetupMarkSlot {
        isConfirmed ? .unavailable : .generic
    }

    static func afterFailedConnection(message: String, isConfirmed: Bool = true) -> SetupMarkSlot {
        if message == UICopy.SETUP_JOURNAL_STILL_BEING_SET_UP || !isConfirmed {
            return .generic
        }
        return .unavailable
    }

    var body: some View {
        switch self {
        case .generic:
            JournalMarkView(mark: nil)
        case .unavailable:
            JournalMarkUnavailableView()
        }
    }
}

struct PairingLinkHelp: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(MacStrings.macos_local_find())
            DisclosureGroup(MacStrings.macos_local_demowhere()) {
                PairingDashboard()
                Text(MacStrings.macos_local_more())
                Text(MacStrings.macos_local_steps())
            }
        }
        .font(.callout)
        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
        .fixedSize(horizontal: false, vertical: true)
    }
}
