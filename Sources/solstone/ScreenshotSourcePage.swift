// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import SetupChrome
import SwiftUI

extension SettingsView {
    /// True when screenshots have never been consented/enabled and this Mac cannot choose a
    /// journal range yet. Previously-enabled sources keep their switch, faults, and facts.
    static func showsUnpairedMinimalScreenshotsPage(
        canChooseJournalRange: Bool,
        snapshot: ScreenshotSnapshot
    ) -> Bool {
        !canChooseJournalRange
            && snapshot.neverEnabled
            && !snapshot.switchOn
            && snapshot.state == .readyToSetUp
            && !snapshot.showChooser
            && snapshot.lastChecked == nil
            && snapshot.waiting == 0
            && snapshot.refusedLine == nil
            && snapshot.unreadableLine == nil
    }

    @ViewBuilder
    func screenshotPage() -> some View {
        let tile = deriveDeckTile(.screenshots, appState.deckInputs)
        let source = appState.screenshotSource
        // A live source publishes the snapshot. The render harness has none, and the deck input
        // is that same snapshot, so the page draws it.
        let snapshot = source?.snapshot ?? appState.deckInputs.screenshot
        let minimalUnpaired = Self.showsUnpairedMinimalScreenshotsPage(
            canChooseJournalRange: appState.canChooseJournalRange,
            snapshot: snapshot
        )
        VStack(alignment: .leading, spacing: 16) {
            paneHeader(DeckSource.screenshots.label, systemImage: DeckSource.screenshots.systemImage)
            if minimalUnpaired {
                Text(MacStrings.macos_local_range())
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                if appState.canOfferLocalJournal { localJournalActions }
                Text(snapshot.takesIn)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                screenshotVerdict(tile)
                if !appState.canChooseJournalRange {
                    Text(MacStrings.macos_local_range()).font(.callout)
                    if appState.canOfferLocalJournal { localJournalActions }
                }
                if let notice = snapshot.pageNotice {
                    Text(notice)
                        .font(.callout)
                        .foregroundStyle(tile.state == .needsAttention ? DeckStyle.attentionInk : Color.primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier(AXID.Settings.Sources.screenshotsProgress)
                }
                ForEach(snapshot.pageActions, id: \.self) { action in
                    screenshotAction(action, source: source)
                }
                Text(snapshot.takesIn)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let leaves = snapshot.leavesAlone {
                    Text(leaves)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if snapshot.showChooser {
                    screenshotChooser(snapshot, source: source)
                        .disabled(!appState.canChooseJournalRange)
                }
                SourceTotalRows(appState: appState, source: .screenshots)
                screenshotFacts(snapshot, source: source)
                if let refused = snapshot.refusedLine {
                    Text(refused)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier(AXID.Settings.Sources.screenshotsRefused)
                }
                if let unreadable = snapshot.unreadableLine {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(unreadable)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Button(ScreenshotCopy.tryAgain) {
                            guard let source else { return }
                            Task { await source.retryUnreadable() }
                        }
                        .accessibilityIdentifier(AXID.Settings.Sources.screenshotsRetry)
                    }
                    .accessibilityIdentifier(AXID.Settings.Sources.screenshotsUnreadable)
                }
                DisclosureGroup(ScreenshotCopy.moreAboutThis) {
                    Text(ScreenshotCopy.clipboard)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.callout)
                .accessibilityIdentifier(AXID.Settings.Sources.screenshotsDetail)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AXID.Deck.page(.screenshots))
        .onAppear { appState.markSettingsTabVisited(.sources) }
    }

    private func screenshotVerdict(_ tile: DeckTile) -> some View {
        HStack(spacing: 8) {
            DeckStateLine(state: tile.state)
            Spacer()
            if let on = tile.switchOn {
                Toggle(tile.source.label, isOn: Binding(get: { on }, set: { switchSource(.screenshots, on: $0) }))
                    .toggleStyle(.switch)
                    .disabled(tile.switchDisabled)
                    .labelsHidden()
                    .tint(SetupChromeColor.solOrange)
                    .accessibilityLabel(tile.source.label)
                    .accessibilityValue(tile.state.word)
                    .accessibilityIdentifier(AXID.Deck.tileSwitch(.screenshots) + ".page")
            }
        }
    }

    @ViewBuilder
    private func screenshotAction(_ action: DeckSourceAction, source: ScreenshotSource?) -> some View {
        switch action {
        case .allowScreenshotFolder:
            Button(ScreenshotCopy.allow) { Task { await source?.allow() } }
                .disabled(!appState.canChooseJournalRange)
                .accessibilityIdentifier(AXID.Settings.Sources.screenshotsAllow)
        case .openScreenshotSettings:
            Button(ScreenshotCopy.openSystemSettings) { ScreenshotMac.openFilesSettings() }
                .accessibilityIdentifier(AXID.Settings.Sources.screenshotsOpenSettings)
        case .retryScreenshotCount:
            Button(ScreenshotCopy.tryAgain) { Task { await source?.retryCount() } }
                .accessibilityIdentifier(AXID.Settings.Sources.screenshotsRetry)
        case .chooseScreenshotFolder:
            HStack(spacing: 8) {
                Button(ScreenshotCopy.chooseFolder) { chooseScreenshotFolder(source) }
                    .disabled(!appState.canChooseJournalRange)
                    .accessibilityIdentifier(AXID.Settings.Sources.screenshotsChooseFolder)
                Button(ScreenshotCopy.tryAgain) { Task { await source?.retryCount() } }
            }
        case .resumeIntake:
            Button(ScreenshotCopy.resume) { appState.pauseManager.resume() }
                .accessibilityIdentifier(AXID.Settings.Sources.screenshotsResume)
        default:
            EmptyView()
        }
    }

    private func screenshotChooser(_ snapshot: ScreenshotSnapshot, source: ScreenshotSource?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(ScreenshotCopy.fromBeforeToday)
                .font(.callout)
            Picker(ScreenshotCopy.fromBeforeToday, selection: Binding(
                get: { snapshot.span },
                set: { span in Task { await source?.select(span: span) } }
            )) {
                ForEach(ScreenshotSpan.allCases, id: \.self) { span in
                    Text(span.label).tag(span)
                }
            }
            .pickerStyle(.radioGroup)
            .tint(SetupChromeColor.solOrange)
            .labelsHidden()
            .accessibilityIdentifier(AXID.Settings.Sources.screenshotsSpan)
            Text(ScreenshotCopy.seeTheCount)
                .font(.caption)
                .foregroundStyle(.secondary)
            if snapshot.showReturnNote {
                Text(ScreenshotCopy.notBroughtAgain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button(snapshot.confirmTitle) { Task { await source?.confirm() } }
                .disabled(!snapshot.confirmEnabled)
                .accessibilityIdentifier(AXID.Settings.Sources.screenshotsConfirm)
        }
    }

    @ViewBuilder
    private func screenshotFacts(_ snapshot: ScreenshotSnapshot, source: ScreenshotSource?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Group {
                Text(ScreenshotCopy.staysIfDeleted)
                Text(ScreenshotCopy.staysWhenPaused)
                Text(ScreenshotCopy.onlyWhatWeCanTell)
            }
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            if let path = snapshot.folderPath {
                factLine(ScreenshotCopy.folderLabel, path)
                    .accessibilityIdentifier(AXID.Settings.Sources.screenshotsFolder)
                if snapshot.action != .chooseScreenshotFolder {
                    HStack {
                        Spacer(minLength: 0)
                        Button(ScreenshotCopy.chooseFolder) { chooseScreenshotFolder(source) }
                            .disabled(!appState.canChooseJournalRange)
                            .buttonStyle(.borderless)
                            .foregroundStyle(SetupChromeColor.solOrange)
                            .accessibilityIdentifier(AXID.Settings.Sources.screenshotsChooseFolder)
                    }
                }
            }
            if let checked = snapshot.lastChecked {
                factLine(ScreenshotCopy.lastChecked, relativeWords(checked, now: Date()))
                    .accessibilityIdentifier(AXID.Settings.Sources.screenshotsLastChecked)
            }
            if snapshot.waiting > 0 {
                factLine(ScreenshotCopy.waitingLabel, String(snapshot.waiting))
                    .accessibilityIdentifier(AXID.Settings.Sources.screenshotsWaiting)
            }
        }
        // The facts' size and inks are the other source pages' (their `so far` rows and notes).
        .font(.callout)
    }

    private func factLine(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value).multilineTextAlignment(.trailing)
        }
        // One element for VoiceOver, read as "folder, /Users/…", as the totals rows are.
        .accessibilityElement(children: .combine)
    }

    private func chooseScreenshotFolder(_ source: ScreenshotSource?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = ScreenshotCopy.chooseFolder
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let folder = ScreenshotMac.folder(url)
        Task { await source?.choose(folder) }
    }
}
