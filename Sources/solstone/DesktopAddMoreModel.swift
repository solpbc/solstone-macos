// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation

/// A local Mac source row in Section 1 (`turn on on this mac`) of the universal `+ add more` pane.
struct AddMoreLocalRow: Equatable, Sendable, Identifiable {
    let tile: DeckTile
    let peers: [SharedSourceDevice]
    let description: String
    let synonyms: [String]
    var needsJournal: Bool = false

    var id: DeckSource { tile.source }

    /// Direct 0-hop switch is only shown for sources that toggle immediately without a setup flow.
    /// Sources in `.readyToSetUp` carry `tile.switchOn == true` in `DesktopShellModel`, so showing
    /// a toggle there would render an already-ON switch; they present a setup cue instead.
    /// Journal-gated rows while unpaired never offer a direct toggle either.
    var showsDirectSwitch: Bool {
        guard !needsJournal else { return false }
        switch tile.source {
        case .audio, .screen, .terminal, .browsers:
            return tile.switchOn != nil && tile.state != .readyToSetUp
        case .obsidian, .screenshots, .photos, .folders, .claudeCode, .codex:
            return false
        }
    }

    /// True when the row belongs in the top actionable group (off or awaiting setup).
    var isActionableFirst: Bool {
        tile.state == .off || tile.state == .readyToSetUp
    }
}

/// An importer row in Section 3 (`import from another app`), paired with an optional matched
/// `family` brand hint when a search query matched an underlying format/product family.
struct AddMoreImporterMatch: Equatable, Sendable, Identifiable {
    let item: JournalDiscoveryCatalog.ImporterItem
    let matchedFamilyHint: String?

    var id: String { item.slug }
}

/// A read-only cross-device row in Section 4 (`available on your other devices`).
struct AddMoreOtherDeviceRow: Equatable, Sendable, Identifiable {
    let source: JournalDiscoveryCatalog.DeviceSourceItem
    let otherDeviceNames: [String]

    var id: String { source.slug }

    /// Localized `"used on <devices>"` line when active on one or more other paired devices.
    var usedOnText: String? {
        guard !otherDeviceNames.isEmpty else { return nil }
        let formatter = ListFormatter()
        if MacStrings.language != "en-US" {
            formatter.locale = Locale(identifier: MacStrings.language)
        }
        let joined = formatter.string(from: otherDeviceNames) ?? otherDeviceNames.joined(separator: ", ")
        return MacStrings.macos_addmore_other_usedon(joined)
    }
}

/// Pure filtered view across all 4 sections of the universal `+ add more` pane.
struct AddMoreFilteredSections: Equatable, Sendable {
    let local: [AddMoreLocalRow]
    let syncs: [JournalDiscoveryCatalog.SyncItem]
    let showImportFileRow: Bool
    let importers: [AddMoreImporterMatch]
    let otherDevices: [AddMoreOtherDeviceRow]
    let isSearching: Bool

    var isEmpty: Bool {
        local.isEmpty && syncs.isEmpty && !showImportFileRow && importers.isEmpty && otherDevices.isEmpty
    }
}

enum AddMoreCopy {
    static func localDescription(for source: DeckSource) -> String {
        switch source {
        case .audio: return MacStrings.macos_addmore_local_audio()
        case .screen: return MacStrings.macos_addmore_local_screen()
        case .terminal: return MacStrings.macos_addmore_local_terminal()
        case .browsers: return MacStrings.macos_addmore_local_browsers()
        case .obsidian: return MacStrings.macos_addmore_local_obsidian()
        case .screenshots: return MacStrings.macos_addmore_local_screenshots()
        case .photos: return MacStrings.macos_addmore_local_photos()
        case .folders: return MacStrings.macos_addmore_local_folders()
        case .claudeCode: return MacStrings.macos_addmore_local_claudecode()
        case .codex: return MacStrings.macos_addmore_local_codex()
        }
    }

    static func localSynonyms(for source: DeckSource) -> [String] {
        switch source {
        case .audio: return ["microphone", "mic", "voice", "sound", "recordings", "ambient"]
        case .screen: return ["display", "apps", "windows", "activity", "computer sound"]
        case .terminal: return ["shell", "cli", "tmux", "command line", "coding"]
        case .browsers: return ["chrome", "safari", "firefox", "edge", "arc", "brave", "web", "pages"]
        case .obsidian: return ["vault", "markdown", "notes", "md", "wiki"]
        case .screenshots: return ["screen grabs", "images", "pictures", "snapshots"]
        case .photos: return ["photo library", "mac photos", "photos app", "pictures", "images", "icloud photos", "camera"]
        case .folders: return ["files", "directory", "local folders", "documents"]
        case .claudeCode: return ["claude", "claude code", "coding", "agent", "sessions", "anthropic", "prompts"]
        case .codex: return ["codex", "openai", "coding", "agent", "sessions", "prompts"]
        }
    }

    static let importFileSearchTerms: [String] = [
        "import", "file", "files", "pdf", "audio", "image", "images", "notes", "zip", "export", "mac", "document", "markdown", "txt",
    ]
}

/// Fail-closed check: returns true only when `selfClientID` is known, device info is available,
/// and another paired device reports `obsidian` active in the discovery catalog.
func catalogOtherDeviceUsesObsidian(
    catalog: JournalDiscoveryCatalog?,
    selfClientID: String?
) -> Bool {
    guard let catalog, let selfClientID, !catalog.devicesUnavailable else { return false }
    guard let obsidian = catalog.deviceSources.first(where: { $0.slug == "obsidian" }) else {
        return false
    }
    return obsidian.activeOn.contains { $0 != selfClientID }
}

/// Derives Section 4 (`available on your other devices`) rows from `catalog`, strictly excluding
/// this Mac's `selfClientID`. Fail-closed: whenever `selfClientID == nil` or
/// `catalog.devicesUnavailable == true`, `otherDeviceNames` is always `[]` so this Mac is never
/// misattributed as another device.
func deriveOtherDeviceSources(
    catalog: JournalDiscoveryCatalog,
    selfClientID: String?,
    localMacSlugs: Set<String> = Set(DeckSource.available.map(\.wireSlug))
) -> [AddMoreOtherDeviceRow] {
    var otherDevicesByID: [String: JournalDiscoveryCatalog.DeviceItem] = [:]
    if let selfClientID, !catalog.devicesUnavailable {
        for device in catalog.devices where device.clientId != selfClientID {
            otherDevicesByID[device.clientId] = device
        }
    }

    return catalog.deviceSources.compactMap { source in
        var names: [String] = []
        var seenNames = Set<String>()
        if let selfClientID, !catalog.devicesUnavailable {
            for cid in source.activeOn where cid != selfClientID {
                guard let device = otherDevicesByID[cid] else { continue }
                let label = device.label.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !label.isEmpty, seenNames.insert(label.lowercased()).inserted else { continue }
                names.append(label)
            }
        }
        let runsOnMac = source.platforms.contains { $0.lowercased() == "macos" }
        let include = !runsOnMac || (!names.isEmpty && !localMacSlugs.contains(source.slug))
        guard include else { return nil }
        return AddMoreOtherDeviceRow(source: source, otherDeviceNames: names)
    }
}

/// Filters and actionability-sorts all 4 sections of `+ add more` across display name, description,
/// `synonyms[]`, `family[]`, `categories[]`, `scope_label`, and other-device names.
func filterAddMoreCatalog(
    query: String,
    tiles: [DeckTile],
    obsidianPeers: [SharedSourceDevice],
    catalog: JournalDiscoveryCatalog?,
    selfClientID: String?,
    localMacSlugs: Set<String> = Set(DeckSource.available.map(\.wireSlug)),
    hasJournal: Bool = true,
    canChooseJournalRange: Bool = true
) -> AddMoreFilteredSections {
    let tokens = query
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
        .split(whereSeparator: { $0.isWhitespace })
        .map(String.init)
    let isSearching = !tokens.isEmpty

    let catalogDeviceSynonyms: [String: [String]] = Dictionary(
        (catalog?.deviceSources ?? []).map { ($0.slug, $0.synonyms) },
        uniquingKeysWith: { existing, incoming in existing + incoming }
    )

    let unsortedLocal: [AddMoreLocalRow] = tiles.map { tile in
        let peers = tile.source == .obsidian && tile.state == .off ? obsidianPeers : []
        let mergedSynonyms = AddMoreCopy.localSynonyms(for: tile.source) + (catalogDeviceSynonyms[tile.source.wireSlug] ?? [])
        let isInactive = tile.state == .off || tile.state == .readyToSetUp
        let needsJournal: Bool = {
            guard isInactive else { return false }
            switch tile.source {
            case .screenshots, .photos, .folders:
                return !canChooseJournalRange
            case .browsers:
                return !hasJournal || tile.reason == DeckCopy.browsersNeedJournal
            case .audio, .screen, .terminal, .obsidian, .claudeCode, .codex:
                return false
            }
        }()
        return AddMoreLocalRow(
            tile: tile,
            peers: peers,
            description: (tile.switchDisabled || tile.source == .folders ? tile.reason : nil)
                ?? AddMoreCopy.localDescription(for: tile.source),
            synonyms: mergedSynonyms,
            needsJournal: needsJournal
        )
    }

    let sortedLocal: [AddMoreLocalRow] = unsortedLocal.enumerated().sorted { lhs, rhs in
        let a = lhs.element.isActionableFirst ? 0 : 1
        let b = rhs.element.isActionableFirst ? 0 : 1
        return a != b ? a < b : lhs.offset < rhs.offset
    }.map(\.element)

    let allOtherDevices: [AddMoreOtherDeviceRow] = catalog.map {
        deriveOtherDeviceSources(catalog: $0, selfClientID: selfClientID, localMacSlugs: localMacSlugs)
    } ?? []

    guard isSearching else {
        let popularImporters = (catalog?.importers ?? [])
            .filter(\.popular)
            .map { AddMoreImporterMatch(item: $0, matchedFamilyHint: nil) }
        return AddMoreFilteredSections(
            local: sortedLocal,
            syncs: catalog?.syncs ?? [],
            showImportFileRow: true,
            importers: popularImporters,
            otherDevices: allOtherDevices,
            isSearching: false
        )
    }

    func matchesAllTokens(_ fields: [String]) -> Bool {
        let lowered = fields.map { $0.lowercased() }
        return tokens.allSatisfy { token in
            lowered.contains { $0.contains(token) }
        }
    }

    let matchedLocal = sortedLocal.filter { row in
        matchesAllTokens(
            [row.tile.source.rawValue, row.tile.source.label, row.description, row.tile.state.word]
                + row.synonyms
                + row.peers.map(\.name)
        )
    }

    let matchedSyncs = (catalog?.syncs ?? []).filter { sync in
        matchesAllTokens([sync.slug, sync.name, sync.description, sync.statusLabel] + sync.synonyms)
    }

    let showImportFileRow = matchesAllTokens(
        [MacStrings.macos_addmore_import_file_title(), MacStrings.macos_addmore_import_file_sub()]
            + AddMoreCopy.importFileSearchTerms
    )

    let matchedImporters: [AddMoreImporterMatch] = (catalog?.importers ?? []).compactMap { importer in
        let fields = [importer.slug, importer.name, importer.description, importer.scopeLabel]
            + importer.synonyms
            + importer.family
            + importer.categories
        guard matchesAllTokens(fields) else { return nil }
        let nameLower = importer.name.lowercased()
        let familyHint = importer.family.first { member in
            let lower = member.lowercased()
            return !nameLower.contains(lower) && tokens.contains { lower.contains($0) }
        }
        return AddMoreImporterMatch(item: importer, matchedFamilyHint: familyHint)
    }

    let matchedOtherDevices = allOtherDevices.filter { row in
        matchesAllTokens(
            [row.source.slug, row.source.name, row.source.description, row.source.scopeLabel]
                + row.source.synonyms
                + row.otherDeviceNames
        )
    }

    return AddMoreFilteredSections(
        local: matchedLocal,
        syncs: matchedSyncs,
        showImportFileRow: showImportFileRow,
        importers: matchedImporters,
        otherDevices: matchedOtherDevices,
        isSearching: true
    )
}
