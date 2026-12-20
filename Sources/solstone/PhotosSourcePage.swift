// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import SetupChrome
import SwiftUI

extension SettingsView {
    private static let photosJournalFallback = JournalWindowDestination(path: "/app/sources/")

    /// True when Photos has never been enabled on this Mac, no journal is on record yet
    /// (`canOfferLocalJournal`), and no permission-recovery or non-setup action is waiting.
    /// Matches `derivePhotosTile`'s `needsJournal` check so declined Photos permission
    /// (`action == .openPhotosSettings`) or a mark-pending journal never gets overwritten
    /// with `"connect your journal first..."` or hides its recovery action.
    static func showsUnpairedMinimalPhotosPage(
        canChooseJournalRange: Bool,
        canOfferLocalJournal: Bool,
        snapshot: MacPhotosSnapshot
    ) -> Bool {
        let needsJournalAction = snapshot.action == nil
            || snapshot.action == .turnOnPhotos
            || snapshot.action == .scanPhotosLibrary
        return !canChooseJournalRange
            && canOfferLocalJournal
            && needsJournalAction
            && !snapshot.everEnabled
            && snapshot.switchOn != true
            && !snapshot.showsTurnOff
            && snapshot.state == .readyToSetUp
            && snapshot.lastCheckedAt == nil
            && snapshot.photosWaiting == 0
    }

    /// Mac Photo Library source page.
    /// Order: verdict -> reason + one action -> what it takes in (MP8, MP9) -> facts (`so far`,
    /// `last taken in`, `last checked` when known, MP27, MP28). No `SharedSourceCard`, no cadence line,
    /// no children or left-out list (those stay on `/app/sources/photos`).
    @ViewBuilder
    func photosPage() -> some View {
        let tile = deriveDeckTile(.photos, appState.deckInputs)
        let source = appState.photosSource
        // Live source publishes the snapshot; the render harness feeds `deckInputs.photos` directly.
        let snapshot = source?.snapshot ?? appState.deckInputs.photos
        let minimalUnpaired = Self.showsUnpairedMinimalPhotosPage(
            canChooseJournalRange: appState.canChooseJournalRange,
            canOfferLocalJournal: appState.canOfferLocalJournal,
            snapshot: snapshot
        )
        VStack(alignment: .leading, spacing: 16) {
            paneHeader(DeckSource.photos.label, systemImage: DeckSource.photos.systemImage)
            if minimalUnpaired {
                Text(MacPhotosCopy.unpairedReason)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(AXID.Settings.Sources.photosReason)
                if appState.canOfferLocalJournal { localJournalActions }
                VStack(alignment: .leading, spacing: 8) {
                    Text(MacPhotosCopy.whatItTakesIn)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(MacPhotosCopy.systemLibrary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                photosVerdict(tile)
                if appState.canOfferLocalJournal { localJournalActions }
                if tile.reason != nil || snapshot.action != nil {
                    VStack(alignment: .leading, spacing: 8) {
                        if let reason = tile.reason {
                            Text(reason)
                                .font(.callout)
                                .foregroundStyle(tile.state == .needsAttention ? DeckStyle.attentionInk : Color.primary)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier(AXID.Settings.Sources.photosReason)
                        }
                        if let action = snapshot.action {
                            photosAction(action, hint: snapshot.actionHint, source: source)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text(MacPhotosCopy.whatItTakesIn)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(MacPhotosCopy.systemLibrary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                SourceTotalRows(appState: appState, source: .photos)
                photosFacts(snapshot)
                if snapshot.showsTurnOff {
                    PhotosTurnOffSection(source: source)
                }
            }
        }
        .tint(SetupChromeColor.solOrange)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AXID.Deck.page(.photos))
        .onAppear {
            appState.markSettingsTabVisited(.sources)
            source?.nudge()
        }
    }

    private func photosVerdict(_ tile: DeckTile) -> some View {
        HStack(spacing: 8) {
            DeckStateLine(state: tile.state)
            Spacer()
            if let on = tile.switchOn {
                Toggle(tile.source.label, isOn: Binding(get: { on }, set: { switchSource(.photos, on: $0) }))
                    .toggleStyle(.switch)
                    .disabled(tile.switchDisabled)
                    .labelsHidden()
                    .tint(SetupChromeColor.solOrange)
                    .accessibilityLabel(tile.source.label)
                    .accessibilityValue(tile.state.word)
                    .accessibilityIdentifier(AXID.Deck.tileSwitch(.photos) + ".page")
            }
        }
    }

    @ViewBuilder
    private func photosAction(
        _ action: DeckSourceAction,
        hint: String?,
        source: MacPhotosLibrarySource?
    ) -> some View {
        switch action {
        case .turnOnPhotos:
            Button(MacPhotosCopy.turnOn) { Task { await source?.turnOnOrScan() } }
                .disabled(!appState.canChooseJournalRange)
                .accessibilityHint(hint ?? "")
                .accessibilityIdentifier(AXID.Settings.Sources.photosTurnOn)
        case .scanPhotosLibrary:
            Button(MacPhotosCopy.scanYourLibrary) { Task { await source?.turnOnOrScan() } }
                .disabled(!appState.canChooseJournalRange)
                .accessibilityHint(hint ?? "")
                .accessibilityIdentifier(AXID.Settings.Sources.photosScan)
        case .choosePhotosInJournal:
            Button(MacPhotosCopy.chooseWhatComesIn) {
                appState.openJournalCatalogHref("/app/sources/photos", fallback: Self.photosJournalFallback)
            }
            .accessibilityIdentifier(AXID.Settings.Sources.photosChoose)
        case .openPhotosInJournal:
            Button(MacPhotosCopy.openInJournal) {
                appState.openJournalCatalogHref("/app/sources/photos", fallback: Self.photosJournalFallback)
            }
            .accessibilityIdentifier(AXID.Settings.Sources.photosOpenJournal)
        case .openPhotosSettings:
            Button(MacPhotosCopy.openSystemSettings) { MacPhotosLibrarySource.openSystemSettings() }
                .accessibilityIdentifier(AXID.Settings.Sources.photosOpenSettings)
        case .checkPhotosNow:
            Button(MacPhotosCopy.checkNow) { Task { await source?.checkNow() } }
                .accessibilityIdentifier(AXID.Settings.Sources.photosCheckNow)
        case .checkPhotosUpdates:
            Button(MacPhotosCopy.checkForUpdates) {
                openSolstoneWindow(appState: appState, route: ShelfRow.updates.rawValue)
                updateController.checkForUpdates()
            }
            .accessibilityIdentifier(AXID.Settings.Sources.photosCheckUpdates)
        case .resumePhotos:
            Button(MacPhotosCopy.resume) { Task { await source?.setTile(on: true) } }
                .accessibilityIdentifier(AXID.Settings.Sources.photosResume)
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private func photosFacts(_ snapshot: MacPhotosSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let checked = snapshot.lastCheckedAt {
                TimelineView(.everyMinute) { context in
                    photosFactLine(MacPhotosCopy.lastChecked, relativeWords(checked, now: context.date))
                }
                .accessibilityIdentifier(AXID.Settings.Sources.photosLastChecked)
            }
            Group {
                Text(MacPhotosCopy.staysIfDeletedFromPhotos)
                Text(MacPhotosCopy.keepsWhatsIn)
            }
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
    }

    private func photosFactLine(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value).multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct PhotosTurnOffSection: View {
    let source: MacPhotosLibrarySource?
    @State private var showingTurnOffConfirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Divider()
            Button(MacPhotosCopy.turnOff, role: .destructive) {
                showingTurnOffConfirm = true
            }
            .buttonStyle(.borderless)
            .foregroundStyle(DeckStyle.attentionInk)
            .accessibilityIdentifier(AXID.Settings.Sources.photosTurnOff)
        }
        .confirmationDialog(
            MacPhotosCopy.turnOffTitle,
            isPresented: $showingTurnOffConfirm,
            titleVisibility: .visible
        ) {
            Button(MacPhotosCopy.turnOff, role: .destructive) {
                Task { await source?.turnOff() }
            }
            .accessibilityIdentifier(AXID.Settings.Sources.photosTurnOffConfirm)
            Button(FolderSourceCopy.cancel, role: .cancel) {}
        } message: {
            Text(MacPhotosCopy.turnOffBody)
        }
    }
}
