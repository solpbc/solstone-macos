// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import SetupChrome
import SwiftUI
import UniformTypeIdentifiers

/// Universal searchable `+ add more` pane spanning local Mac sources (Section 1),
/// live journal syncs (Section 2), local file pick + guided importers (Section 3),
/// and read-only cross-device awareness (Section 4).
struct DesktopAddMorePane: View {
    let appState: AppState
    let header: AnyView
    @Binding var searchQuery: String
    let onOpenSource: (DeckSource) -> Void
    let onSwitchSource: (DeckSource, Bool) -> Void
    let onOpenImportPage: () -> Void
    let onOpenJournalSettings: () -> Void
    var journalActions: AnyView? = nil
    @Environment(\.colorScheme) private var scheme

    private static let sourcesFallback = JournalWindowDestination(path: "/app/sources/")
    private static let importFallback = JournalWindowDestination(path: "/app/import/")

    var body: some View {
        let catalogState = appState.discoveryCatalogState
        let catalog = catalogState.catalog
        let filtered = filterAddMoreCatalog(
            query: searchQuery,
            tiles: appState.deckTiles,
            obsidianPeers: appState.otherObsidianDevices,
            catalog: catalog,
            selfClientID: appState.selfClientID,
            hasJournal: appState.journalPillInputs.hasJournal,
            canChooseJournalRange: appState.canChooseJournalRange
        )
        let canOpenJournal = appState.canOpenJournalForImport
            || catalogState == .unsupported
            || (catalog != nil && catalogState != .unpaired)
        let localStoreUnreadable = appState.importSource?.snapshot.storeUnreadable == true

        VStack(alignment: .leading, spacing: 16) {
            header

            searchField

            if filtered.isSearching && filtered.isEmpty && catalogState == .unpaired {
                // Email and other apps come from the journal's catalog, so without a journal a search
                // can't say they don't exist.
                journalSyncsSection(syncs: [], catalogState: catalogState, canOpenJournal: canOpenJournal, isSearching: false)
            } else if filtered.isSearching && filtered.isEmpty {
                emptySearchCard(canOpenJournal: canOpenJournal, isUnsupported: catalogState == .unsupported)
            } else {
                if !filtered.local.isEmpty {
                    localSection(filtered.local)
                }

                if !filtered.isSearching || !filtered.syncs.isEmpty {
                    journalSyncsSection(
                        syncs: filtered.syncs,
                        catalogState: catalogState,
                        canOpenJournal: canOpenJournal,
                        isSearching: filtered.isSearching
                    )
                }

                if filtered.showImportFileRow
                    || !filtered.importers.isEmpty
                    || (!filtered.isSearching && catalog == nil) {
                    importersSection(
                        showImportFileRow: filtered.showImportFileRow,
                        importers: filtered.importers,
                        catalogState: catalogState,
                        canOpenJournal: canOpenJournal,
                        localStoreUnreadable: localStoreUnreadable,
                        isSearching: filtered.isSearching
                    )
                }

                if !filtered.otherDevices.isEmpty {
                    otherDevicesSection(filtered.otherDevices)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AXID.Deck.addMorePane)
        .onAppear {
            appState.refreshDiscoveryCatalog(force: true)
        }
    }

    // MARK: - Search

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13))
                .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                .accessibilityHidden(true)
            TextField(MacStrings.macos_addmore_search_placeholder(), text: $searchQuery)
                .textFieldStyle(.plain)
                .font(.callout)
                .accessibilityLabel(MacStrings.macos_addmore_search_a11y())
                .accessibilityIdentifier(AXID.Deck.addMoreSearch)
            if !searchQuery.isEmpty {
                Button {
                    searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(MacStrings.macos_ui_clear())
                .accessibilityIdentifier(AXID.Deck.addMoreSearchClear)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(SetupChromeColor.card(for: scheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(SetupChromeColor.hairline(for: scheme), lineWidth: 1)
        )
    }

    private func emptySearchCard(canOpenJournal: Bool, isUnsupported: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(MacStrings.macos_addmore_search_empty())
                .font(DeckStyle.name(15))
                .foregroundStyle(SetupChromeColor.ink(for: scheme))
            Text(MacStrings.macos_addmore_search_emptydetail())
                .font(.callout)
                .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button {
                    searchQuery = ""
                } label: {
                    Text(MacStrings.macos_addmore_search_clear())
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(SetupChromeColor.ink(for: scheme))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(SetupChromeColor.sheet(for: scheme))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(SetupChromeColor.hairline2(for: scheme), lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)

                if canOpenJournal {
                    Button {
                        let href = isUnsupported ? "/app/import/" : "/app/sources/#add"
                        appState.openJournalCatalogHref(href, fallback: Self.importFallback)
                    } label: {
                        Text(MacStrings.macos_addmore_import_browseall())
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(SetupChromeColor.orangeText(for: scheme))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
        .overlay(cardBorder)
    }

    // MARK: - Section 1: Turn on on this mac

    private func localSection(_ rows: [AddMoreLocalRow]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader(MacStrings.macos_addmore_section_thismac())
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 {
                        rowDivider
                    }
                    localRowView(row)
                }
            }
            .background(cardBackground)
            .overlay(cardBorder)
        }
    }

    private func localRowView(_ row: AddMoreLocalRow) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Button {
                onOpenSource(row.tile.source)
            } label: {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: row.tile.source.systemImage)
                        .font(.system(size: 14))
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                        .frame(width: 20)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        DeckStyle.title(row.tile.source.label, 14)
                            .foregroundStyle(SetupChromeColor.ink(for: scheme))
                            .fixedSize(horizontal: false, vertical: true)
                        if !row.peers.isEmpty {
                            SharedSourceHeading(count: row.peers.count)
                        } else {
                            Text(row.description)
                                .font(.caption)
                                .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(row.tile.source.label)
            .accessibilityValue(
                row.peers.isEmpty
                    ? row.tile.accessibilityValue
                    : MacStrings.macos_shared_sa12(row.peers.count)
            )
            .accessibilityIdentifier(AXID.Deck.addMoreLocal(row.tile.source))

            if row.showsDirectSwitch, let on = row.tile.switchOn {
                Toggle(row.tile.source.label, isOn: Binding(get: { on }, set: { onSwitchSource(row.tile.source, $0) }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .tint(SetupChromeColor.solOrange)
                    .controlSize(.small)
                    .accessibilityLabel(row.tile.source.label)
                    .accessibilityIdentifier(AXID.Deck.addMoreLocalSwitch(row.tile.source))
            } else {
                Button {
                    onOpenSource(row.tile.source)
                } label: {
                    HStack(spacing: 5) {
                        if row.needsJournal {
                            Text(MacStrings.macos_addmore_needsjournal())
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                        } else if !row.peers.isEmpty && (row.tile.state == .off || row.tile.state == .readyToSetUp) {
                            EmptyView()
                        } else if row.tile.state == .off || row.tile.state == .readyToSetUp {
                            Text(MacStrings.macos_addmore_setup())
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(SetupChromeColor.orangeText(for: scheme))
                        } else {
                            DeckStateLine(state: row.tile.state)
                        }
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                            .accessibilityHidden(true)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    // MARK: - Section 2: Connect to your journal

    private func journalSyncsSection(
        syncs: [JournalDiscoveryCatalog.SyncItem],
        catalogState: JournalDiscoveryCatalogState,
        canOpenJournal: Bool,
        isSearching: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader(MacStrings.macos_addmore_section_journal())

            if !syncs.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(syncs.enumerated()), id: \.element.id) { index, sync in
                        if index > 0 {
                            rowDivider
                        }
                        syncRowView(sync)
                    }
                }
                .background(cardBackground)
                .overlay(cardBorder)
            } else if !isSearching {
                journalSyncsFallbackCard(catalogState: catalogState, canOpenJournal: canOpenJournal)
            }
        }
    }

    private func syncRowView(_ sync: JournalDiscoveryCatalog.SyncItem) -> some View {
        Button {
            appState.openJournalCatalogHref(sync.href, fallback: Self.sourcesFallback)
        } label: {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: catalogIconSystemName(sync.icon))
                    .font(.system(size: 14))
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                    .frame(width: 20)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(sync.name)
                        .font(DeckStyle.name(14))
                        .foregroundStyle(SetupChromeColor.ink(for: scheme))
                        .lineLimit(1)
                    Text(sync.description)
                        .font(.caption)
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                syncStatusBadge(status: sync.status, label: sync.statusLabel)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(sync.name)
        .accessibilityValue(sync.statusLabel)
        .accessibilityHint(MacStrings.macos_addmore_opensinjournal())
        .accessibilityIdentifier(AXID.Deck.addMoreSync(sync.slug))
    }

    private func syncStatusBadge(status: String, label: String) -> some View {
        let lower = status.lowercased()
        let ink: Color
        let fill: Color
        switch lower {
        case "attention":
            ink = DeckStyle.attentionInk
            fill = DeckStyle.attentionInk.opacity(scheme == .dark ? 0.18 : 0.10)
        case "connected":
            ink = SetupChromeColor.successInk(for: scheme)
            fill = SetupChromeColor.successDot(for: scheme).opacity(scheme == .dark ? 0.22 : 0.14)
        case "setting_up", "paused":
            ink = SetupChromeColor.orangeText(for: scheme)
            fill = SetupChromeColor.orangeWash(for: scheme)
        default:
            ink = SetupChromeColor.softInk(for: scheme)
            fill = SetupChromeColor.sheet(for: scheme)
        }
        return Text(label)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(ink)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(fill))
    }

    @ViewBuilder
    private func journalSyncsFallbackCard(
        catalogState: JournalDiscoveryCatalogState,
        canOpenJournal: Bool
    ) -> some View {
        switch catalogState {
        case .unpaired:
            VStack(alignment: .leading, spacing: 10) {
                Text(MacStrings.macos_addmore_journal_unpaired())
                    .font(.callout)
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                if appState.canOfferLocalJournal, let journalActions {
                    journalActions
                } else {
                    Button(MacStrings.macos_desktopstatuspane_connectajournal(), action: onOpenJournalSettings)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(cardBackground)
            .overlay(cardBorder)

        case .loading:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(MacStrings.macos_addmore_journal_loading())
                    .font(.callout)
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(cardBackground)
            .overlay(cardBorder)

        case .pairedPending where !canOpenJournal:
            VStack(alignment: .leading, spacing: 10) {
                Text(MacStrings.macos_addmore_journal_notready())
                    .font(.callout)
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                Button(action: onOpenJournalSettings) {
                    Text(MacStrings.macos_desktop_shared_copy_setupjournalcardheading())
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(SetupChromeColor.orangeText(for: scheme))
                }
                .buttonStyle(.plain)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(cardBackground)
            .overlay(cardBorder)

        default:
            VStack(alignment: .leading, spacing: 10) {
                Text(MacStrings.macos_addmore_journal_fallback())
                    .font(.callout)
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    appState.openJournalCatalogHref("/app/sources/", fallback: Self.sourcesFallback)
                } label: {
                    HStack(spacing: 5) {
                        Text(MacStrings.macos_addmore_journal_opensources())
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 10, weight: .semibold))
                            .accessibilityHidden(true)
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(SetupChromeColor.ink(for: scheme))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(SetupChromeColor.sheet(for: scheme)))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(SetupChromeColor.hairline2(for: scheme), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(AXID.Deck.addMoreOpenJournalSources)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(cardBackground)
            .overlay(cardBorder)
        }
    }

    // MARK: - Section 3: Import from another app

    private func importersSection(
        showImportFileRow: Bool,
        importers: [AddMoreImporterMatch],
        catalogState: JournalDiscoveryCatalogState,
        canOpenJournal: Bool,
        localStoreUnreadable: Bool,
        isSearching: Bool
    ) -> some View {
        let hasFileRow = showImportFileRow
        let hasImporters = !importers.isEmpty
        let showFallbackNote = !isSearching && catalogState.catalog == nil && canOpenJournal && catalogState != .loading(cached: nil)
        let showBrowseAll = canOpenJournal && !isSearching

        return VStack(alignment: .leading, spacing: 8) {
            sectionHeader(MacStrings.macos_addmore_section_import())
            VStack(alignment: .leading, spacing: 0) {
                if hasFileRow {
                    importFileRowView(disabled: localStoreUnreadable)
                }

                ForEach(Array(importers.enumerated()), id: \.element.id) { index, match in
                    if hasFileRow || index > 0 {
                        rowDivider
                    }
                    importerRowView(match)
                }

                if showFallbackNote {
                    if hasFileRow || hasImporters {
                        rowDivider
                    }
                    Text(MacStrings.macos_addmore_import_fallback())
                        .font(.caption)
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 42)
                        .padding(.trailing, 12)
                        .padding(.vertical, 9)
                }

                if showBrowseAll {
                    if hasFileRow || hasImporters || showFallbackNote {
                        rowDivider
                    }
                    browseAllImportersRow(isUnsupported: catalogState == .unsupported)
                }
            }
            .background(cardBackground)
            .overlay(cardBorder)
        }
    }

    private func importFileRowView(disabled: Bool) -> some View {
        Button {
            pickFilesToImport()
        } label: {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "square.and.arrow.down")
                    .font(.system(size: 14))
                    .foregroundStyle(SetupChromeColor.orangeText(for: scheme))
                    .frame(width: 20)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(MacStrings.macos_addmore_import_file_title())
                        .font(DeckStyle.name(14))
                        .foregroundStyle(SetupChromeColor.ink(for: scheme).opacity(disabled ? 0.5 : 1.0))
                        .lineLimit(1)
                    Text(MacStrings.macos_addmore_import_file_sub())
                        .font(.caption)
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel(MacStrings.macos_addmore_import_file_title())
        .accessibilityIdentifier(AXID.Deck.addMoreImportFile)
    }

    private func importerRowView(_ match: AddMoreImporterMatch) -> some View {
        let item = match.item
        return Button {
            appState.openJournalCatalogHref(item.href, fallback: Self.importFallback)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: catalogIconSystemName(item.icon))
                    .font(.system(size: 14))
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                    .frame(width: 20)
                    .padding(.top, 2)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name)
                        .font(DeckStyle.name(14))
                        .foregroundStyle(SetupChromeColor.ink(for: scheme))
                        .lineLimit(1)
                    Text(item.description)
                        .font(.caption)
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        if let family = match.matchedFamilyHint {
                            Text(MacStrings.macos_addmore_import_includes(family))
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(SetupChromeColor.orangeText(for: scheme))
                        }
                        if !item.scopeLabel.isEmpty {
                            Text(item.scopeLabel)
                                .font(.system(size: 10.5))
                                .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                                .lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 6)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                    .padding(.top, 4)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.name)
        .accessibilityValue(item.scopeLabel)
        .accessibilityHint(MacStrings.macos_addmore_opensinjournal())
        .accessibilityIdentifier(AXID.Deck.addMoreImporter(item.slug))
    }

    private func browseAllImportersRow(isUnsupported: Bool) -> some View {
        Button {
            let href = isUnsupported ? "/app/import/" : "/app/sources/#add"
            appState.openJournalCatalogHref(href, fallback: Self.importFallback)
        } label: {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "square.grid.2x2")
                    .font(.system(size: 14))
                    .foregroundStyle(SetupChromeColor.orangeText(for: scheme))
                    .frame(width: 20)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(MacStrings.macos_addmore_import_browseall())
                        .font(DeckStyle.name(13.5))
                        .foregroundStyle(SetupChromeColor.ink(for: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(MacStrings.macos_addmore_import_browseall_sub())
                        .font(.caption)
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(MacStrings.macos_addmore_import_browseall())
        .accessibilityHint(MacStrings.macos_addmore_opensinjournal())
        .accessibilityIdentifier(AXID.Deck.addMoreBrowseAll)
    }

    // MARK: - Section 4: Available on your other devices (read-only)

    private func otherDevicesSection(_ rows: [AddMoreOtherDeviceRow]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader(MacStrings.macos_addmore_section_otherdevices())
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 {
                        rowDivider
                    }
                    otherDeviceRowView(row)
                }
            }
            .background(cardBackground)
            .overlay(cardBorder)
        }
    }

    private func otherDeviceRowView(_ row: AddMoreOtherDeviceRow) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: catalogIconSystemName(row.source.icon))
                .font(.system(size: 14))
                .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                .frame(width: 20)
                .padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(row.source.name)
                    .font(DeckStyle.name(14))
                    .foregroundStyle(SetupChromeColor.ink(for: scheme))
                    .lineLimit(1)
                Text(row.source.description)
                    .font(.caption)
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                if !row.source.scopeLabel.isEmpty {
                    Text(row.source.scopeLabel)
                        .font(.system(size: 10.5))
                        .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(SetupChromeColor.sheet(for: scheme)))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(SetupChromeColor.hairline(for: scheme), lineWidth: 1))
                }
                if let usedOn = row.usedOnText {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(SetupChromeColor.faintInk(for: scheme))
                            .frame(width: 6, height: 6)
                            .accessibilityHidden(true)
                        Text(usedOn)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(SetupChromeColor.ink(for: scheme))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 1)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(AXID.Deck.addMoreOtherDevice(row.source.slug))
    }

    // MARK: - Helpers

    private func pickFilesToImport() {
        guard let source = appState.importSource, !source.snapshot.storeUnreadable else {
            onOpenImportPage()
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.item]
        panel.prompt = ImportCopy.choose
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, !panel.urls.isEmpty else { return }
            onOpenImportPage()
            Task { await source.add(panel.urls) }
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(panel.runModal())
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
            .accessibilityAddTraits(.isHeader)
    }

    private var rowDivider: some View {
        Divider()
            .overlay(SetupChromeColor.hairline(for: scheme))
            .padding(.leading, 42)
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(SetupChromeColor.card(for: scheme))
    }

    private var cardBorder: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .stroke(SetupChromeColor.hairline(for: scheme), lineWidth: 1)
    }
}
