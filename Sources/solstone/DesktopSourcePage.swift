// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import SetupChrome
import SolstoneCore
import SwiftUI

// A source's page, in one order on every computer: the verdict, the reason and one action,
// what it takes in, what it has taken in, what goes along with it, its children, and what is
// left out of it.
extension SettingsView {
    @ViewBuilder
    func sourcePage(_ source: DeckSource, scrollProxy: ScrollViewProxy) -> some View {
        if source == .screenshots {
            screenshotPage()
        } else if source == .photos {
            photosPage()
        } else if source == .folders {
            foldersPage()
        } else if source == .claudeCode || source == .codex {
            agentSessionPage(for: source)
        } else {
            let tile = deriveDeckTile(source, appState.deckInputs)
            VStack(alignment: .leading, spacing: 16) {
                paneHeader(source.label, systemImage: source.systemImage)
                let peers = source == .obsidian ? appState.otherObsidianDevices : []
                if !peers.isEmpty && tile.state == .off { SharedSourceCard(devices: peers) }
                pageVerdict(tile)
                pageReason(tile)
                if source == .audio, appState.config.isMicrophoneCaptureEnabled, !appState.microphoneGranted {
                    microphonePermissionCard
                }
                if source == .audio,
                   appState.config.isMicrophoneCaptureEnabled,
                   appState.config.isSystemAudioCaptureEnabled,
                   !appState.systemAudioGranted {
                    systemAudioPermissionCard
                }
                if source == .screen, appState.config.isScreenCaptureEnabled, !appState.screenRecordingGranted {
                    screenRecordingPermissionCard
                }
                if appState.canOfferLocalJournal {
                    if source != .browsers || tile.reason != DeckCopy.browsersNeedJournal {
                        Text(MacStrings.macos_local_waiting()).font(.callout)
                    }
                    localJournalActions
                }
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
                if source == .browsers {
                    browserStoreOffer()
                }
#endif
                Text(takesInSentence(source))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                SourceTotalRows(appState: appState, source: source)
                if !peers.isEmpty && tile.state != .off {
                    TimelineView(.everyMinute) { context in
                        ForEach(peers) { device in
                            factRow(device.id == peers.first?.id ? MacStrings.macos_shared_sa5() : "",
                                    device.factLine(at: context.date))
                        }
                    }
                }
                pageBody(source, scrollProxy: scrollProxy)
            }
            // Every checkbox and switch on a page takes sol orange, and every group sits on the
            // page's own left edge.
            .tint(SetupChromeColor.solOrange)
            .groupBoxStyle(PageGroupBoxStyle())
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(AXID.Deck.page(source))
            .onAppear { pageAppeared(source) }
            .onDisappear { pageDisappeared(source) }
        }
    }

    private func takesInSentence(_ source: DeckSource) -> String {
        switch source {
        case .audio: return DeckCopy.audioTakesIn
        case .screen: return DeckCopy.screenTakesIn
        case .terminal: return DeckCopy.terminalTakesIn
        case .browsers: return DeckCopy.browsersTakesIn
        case .obsidian: return UICopy.Obsidian.EXPLAINER
        case .screenshots: return ScreenshotCopy.takesIn
        case .photos: return MacPhotosCopy.whatItTakesIn
        case .folders: return FolderSourceCopy.intro
        case .claudeCode: return AgentSessionsCopy.takesIn(for: .claudeCode)
        case .codex: return AgentSessionsCopy.takesIn(for: .codex)
        }
    }

    private func pageVerdict(_ tile: DeckTile) -> some View {
        HStack(spacing: 8) {
            DeckStateLine(state: tile.state)
            Spacer()
            if let on = tile.switchOn {
                Toggle(tile.source.label, isOn: Binding(get: { on }, set: { switchSource(tile.source, on: $0) }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .tint(SetupChromeColor.solOrange)
                    .disabled(tile.switchDisabled)
                    .accessibilityLabel(tile.source.label)
                    .accessibilityValue(tile.state.word)
                    .accessibilityIdentifier(pageSwitchAXID(tile.source))
            }
        }
    }

    /// The page switches keep the ids their checkboxes had in the shipped sources pane.
    private func pageSwitchAXID(_ source: DeckSource) -> String {
        switch source {
        case .audio: return AXID.Settings.Sources.microphoneCaptureEnabled
        case .screen: return AXID.Settings.Sources.screenCaptureEnabled
        case .terminal: return AXID.Settings.Sources.terminalEnabled
        case .browsers: return AXID.Settings.Sources.browserIntakeEnabled
        case .obsidian: return AXID.Deck.tileSwitch(.obsidian) + ".page"
        case .screenshots: return AXID.Deck.tileSwitch(.screenshots) + ".page"
        case .photos: return AXID.Deck.pageSwitch(.photos)
        case .folders: return AXID.Deck.pageSwitch(.folders)
        case .claudeCode: return AXID.Deck.pageSwitch(.claudeCode)
        case .codex: return AXID.Deck.pageSwitch(.codex)
        }
    }

    private func permissionCardShownBelow(_ source: DeckSource) -> Bool {
        switch source {
        case .audio:
            return appState.config.isMicrophoneCaptureEnabled
                && (!appState.microphoneGranted
                    || (appState.config.isSystemAudioCaptureEnabled && !appState.systemAudioGranted))
        case .screen:
            return appState.config.isScreenCaptureEnabled && !appState.screenRecordingGranted
        default:
            return false
        }
    }

    @ViewBuilder
    private func pageReason(_ tile: DeckTile) -> some View {
        let suppressedByPermissionCard = permissionCardShownBelow(tile.source)
            && (tile.action == .openMicrophoneSettings || tile.action == .askMicrophone
                || tile.action == .openSystemAudioSettings || tile.action == .askSystemAudio
                || tile.action == .openScreenRecordingSettings || tile.action == .askScreenRecording
                || tile.action == .restartApp
                || (tile.source == .audio && appState.microphoneAuthorizationCause == .restricted))
        if let reason = tile.reason, tile.state != .on, !suppressedByPermissionCard {
            VStack(alignment: .leading, spacing: 8) {
                Text(reason)
                    .font(.callout)
                    .foregroundStyle(tile.state == .needsAttention ? DeckStyle.attentionInk : Color.primary)
                    .fixedSize(horizontal: false, vertical: true)
                pageReasonAction(tile.action)
            }
        }
    }

    @ViewBuilder
    private func pageReasonAction(_ action: DeckSourceAction?) -> some View {
        switch action {
        case .tryAgain:
            Button(tryAgainInFlight ? UICopy.SETTINGS_TRY_AGAIN_IN_FLIGHT : UICopy.SETTINGS_TRY_AGAIN) {
                tryAgainInFlight = true
                Task {
                    await appState.startRecording(reason: .user)
                    tryAgainInFlight = false
                }
            }
            .disabled(tryAgainInFlight)
            .accessibilityIdentifier(AXID.Settings.Status.tryAgain)
        case .restartApp:
            Button(UICopy.SETTINGS_PERMISSIONS_SCREEN_REOPEN) {
                PendingRestartReturnRoute.save(route: "source:screen")
                appState.appQuitCoordinator.requestSettingsRestart()
            }
        case .openAccessibilitySettings:
            Button(UICopy.SETTINGS_PERMISSIONS_OPEN_SYSTEM_SETTINGS) {
                AccessibilityTitleReader.openSystemSettings(requiredBrowsers: PrivateBrowser.accessibilityBrowsers)
            }
        case .retryActivity:
            Button(UICopy.SETTINGS_TRY_AGAIN) {
                appState.activitySource?.retryFromFailure()
            }
        case .openSafariSettings:
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
            Button(UICopy.SOURCES_BROWSER_SAFARI_SETTINGS_ACTION) {
                appState.openSafariExtensionSettings()
            }
#else
            EmptyView()
#endif
        case .retryBrowsers:
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
            Button(UICopy.SETTINGS_TRY_AGAIN) {
                appState.retryBrowserIntake()
            }
#else
            EmptyView()
#endif
        case .moveOldTerminal:
            Button(UICopy.Terminal.moveOldApp) {
                appState.terminalMoveOffer = true
            }
        case .retryTerminal:
            Button(UICopy.SETTINGS_TRY_AGAIN) {
                if appState.terminalMoveRefusal != nil {
                    appState.terminalMoveRefusal = nil
                    appState.confirmTerminalMove()
                } else {
                    appState.terminalSource?.retryNow()
                }
            }
        default:
            EmptyView()
        }
    }

    func pageSection(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.top, 4)
            .accessibilityAddTraits(.isHeader)
    }

    private func sharedListLine(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func pageBody(_ source: DeckSource, scrollProxy: ScrollViewProxy) -> some View {
        switch source {
        case .audio:
            VStack(alignment: .leading, spacing: 14) {
                audioHealthNoteView(for: .audio)
                pageSection(MacStrings.macos_desktopsource_goesalongwithit())
                computerSoundGroup
                pageSection(MacStrings.macos_desktopsource_microphones())
                microphoneTab
            }
            .overlay(alignment: .topLeading) {
                AXStateCompanion(
                    id: AXID.Settings.Permissions.microphoneLiveState,
                    value: appState.permissionSourceLiveState(for: .audio).axState.axToken
                )
            }
        case .screen:
            screenRecordingGrantWatcher(
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(appState.siteIntakeNotes, id: \.self) { note in
                        switch note {
                        case .safariKeptOut: Text(appState.siteKeptOutAccessibilityLabel).font(.caption).foregroundStyle(.secondary)
                        case .screenHeld: Text(UICopy.MENUBAR_SITE_SCREEN_HELD).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    pageSection(MacStrings.macos_desktopsource_goesalongwithit())
                    activityControls
                    pageSection(MacStrings.macos_desktopsource_leftout())
                    excludedAppsGroup
                    titlePatternsGroup
                    sharedListLine(MacStrings.macos_desktopsource_thislistappliesto())
                    websitesGroup(scrollProxy: scrollProxy)
                    sharedListLine(MacStrings.macos_desktopsource_thislistappliesto2())
                    protectedVideoGroup
                    privateBrowsingGroup(scrollProxy: scrollProxy)
                }
            )
            .overlay(alignment: .topLeading) {
                AXStateCompanion(
                    id: AXID.Settings.Permissions.screenRecordingLiveState,
                    value: appState.permissionSourceLiveState(for: .screen).axState.axToken
                )
            }
        case .terminal:
            VStack(alignment: .leading, spacing: 10) {
                ForEach(terminalPageNotes, id: \.self) { line in
                    Text(line).font(.caption).foregroundStyle(.secondary)
                }
            }
            .alert(UICopy.Terminal.moveTitle, isPresented: Binding(
                get: { appState.terminalMoveOffer },
                set: { appState.terminalMoveOffer = $0 }
            )) {
                Button(UICopy.Terminal.moveConfirm) { appState.confirmTerminalMove() }
                Button(UICopy.Terminal.moveCancel, role: .cancel) {}
            } message: {
                Text(!appState.cachedHasDurablePairing
                    ? "\(UICopy.Terminal.moveBody) \(UICopy.Terminal.moveBodyUnpaired)"
                    : UICopy.Terminal.moveBody)
            }
        case .browsers:
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
            VStack(alignment: .leading, spacing: 14) {
                browserSourcesGroup
                pageSection(MacStrings.macos_desktopsource_leftout())
                websitesGroup(scrollProxy: scrollProxy)
                sharedListLine(MacStrings.macos_desktopsource_thislistappliesto3())
            }
#else
            EmptyView()
#endif
        case .obsidian:
            if let obsidianSource = appState.obsidianSource {
                ObsidianSourceSettingsView(source: obsidianSource, onSourcePage: true)
            }
        case .screenshots, .photos, .folders, .claudeCode, .codex:
            EmptyView()
        }
    }

    /// The audio health note, on the page of each source it names (microphones and computer sound
    /// both live under audio).
    @ViewBuilder
    private func audioHealthNoteView(for source: CaptureSources) -> some View {
        if appState.isRecording, !appState.isPaused, let note = appState.capture.audioHealthNote,
           note.sources.intersects(source) {
            Text(note.text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier(AXID.Menubar.audioHealthNote)
        }
    }

    /// What the terminal page says beyond its state word: a move in progress or refused.
    private var terminalPageNotes: [String] {
        if let refusal = appState.terminalMoveRefusal, !appState.config.isTerminalEnabled { return [refusal] }
        switch appState.terminalTakeoverStore?.load() {
        case .unusable(let url):
            return [UICopy.Terminal.unreadableRecord(url.path)]
        case .present(let record):
            return UICopy.Terminal.moveLine(record)
        default:
            return []
        }
    }

    private func pageAppeared(_ source: DeckSource) {
        if source == .obsidian, appState.obsidianSource?.isOn == false { appState.sharedSources?.opened(detail: true) }
        switch source {
        case .audio:
            appState.markSettingsTabVisited(.microphones)
            appState.markSettingsTabVisited(.permissions)
            if !appState.isSnapshot {
                appState.refreshMicrophoneAuthorization()
                _ = appState.refreshSystemAudioAuthorization()
            }
            appState.syncMicrophonePriorityList()
            refreshMicrophoneEmptyState()
        case .screen:
            appState.markSettingsTabVisited(.privacy)
            appState.markSettingsTabVisited(.permissions)
            privateWindowAnnouncements.reset(to: privateWindowAccessibilityState)
            refreshSetupProbes()
        case .terminal, .browsers, .obsidian, .screenshots, .photos, .folders, .claudeCode, .codex:
            appState.markSettingsTabVisited(.sources)
        }
    }

    private func pageDisappeared(_ source: DeckSource) {
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
        if source == .browsers { appState.browserRepair.viewGeneration += 1 }
#endif
    }
}

/// A group on a source page: its name on the page's left edge, and its box the page's full width.
struct PageGroupBoxStyle: GroupBoxStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            configuration.label
                .font(.system(size: 12, weight: .medium))
            configuration.content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.primary.opacity(0.07), lineWidth: 1)
                )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// `so far` and `last taken in`, read from the on-device record every 30 seconds while shown.
/// Both rows are absent when the record can't be read.
struct SourceTotalRows: View {
    let appState: AppState
    let source: DeckSource

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            if let facts = sourceTotalFacts(appState.sourceTotalsView, source: source, now: context.date) {
                VStack(spacing: 6) {
                    factRow(MacStrings.macos_desktopsource_sofar(), facts.soFar)
                    if let last = facts.lastTakenIn {
                        factRow(MacStrings.macos_desktopsource_lasttakenin(), last)
                    }
                }
                .font(.callout)
            }
        }
    }
}

private func factRow(_ label: String, _ value: String) -> some View {
    HStack(alignment: .firstTextBaseline) {
        Text(label).foregroundStyle(.secondary)
        Spacer(minLength: 12)
        Text(value).multilineTextAlignment(.trailing)
    }
    .accessibilityElement(children: .combine)
}
