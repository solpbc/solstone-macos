// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import SetupChrome
import SolstoneCore
import SolstonePhotosCore
import SwiftUI

/// Pure view-presentation model for the folder photo-selection section on macOS.
/// Built directly from the shared `FolderPhotoControlsPolicy` and canonical status summary.
struct FolderPhotoSectionPresentation: Equatable, Sendable {
    enum PrimaryStatus: Equatable, Sendable {
        case scanning
        case scanPaused
        case choose
        case paused
        case counts(inJournal: Int, selected: Int)
        case inJournalOnly(Int)
        case olderScanned
        case waitingNew
        case noneYet
    }

    enum ExportNotice: Equatable, Sendable {
        case googleTakeout
        case generic
    }

    enum JournalAction: Equatable, Sendable {
        case none
        case chooseInitial(JournalWindowDestination)
        case chooseOlder(prominent: Bool, destination: JournalWindowDestination)
        case openInJournal(JournalWindowDestination)

        var destination: JournalWindowDestination? {
            switch self {
            case .none: return nil
            case .chooseInitial(let dest), .chooseOlder(_, let dest), .openInJournal(let dest):
                return dest
            }
        }

        var isProminent: Bool {
            switch self {
            case .chooseInitial: return true
            case .chooseOlder(let prominent, _): return prominent
            case .openInJournal, .none: return false
            }
        }
    }

    let isVisible: Bool
    let showsOptInSwitch: Bool
    let showsSetupIntro: Bool
    let showsControls: Bool
    let showsScanOlderAction: Bool
    let showsStatus: Bool
    let primaryStatus: PrimaryStatus?
    let waitingOnDevice: Int
    let unavailable: Int
    let selectedOriginals: Int
    let undated: Int
    let exportNotice: ExportNotice?
    let journalAction: JournalAction

    init(folder: FolderSummary, snapshot: FoldersSnapshot) {
        let isSetup = folder.mode == .settingUp
        let policy = FolderPhotoControlsPolicy(
            folderID: folder.id,
            folderPhotosCapabilityListed: snapshot.folderPhotosCapabilityListed,
            isSetup: isSetup,
            kindsPhotosEnabled: folder.kinds.photos,
            photoPathOptedIn: folder.photoPathOptedIn,
            photoHistoryOptedIn: folder.photoHistoryOptedIn,
            hasHeldOutPhotoHistory: folder.hasHeldOutPhotoHistory,
            olderPhotoHistoryScanned: folder.olderPhotoHistoryScanned,
            photoStatus: folder.photoStatus
        )

        let wideningUnopted = isSetup && folder.returning && !folder.photoPathOptedIn
        let visible = policy.showsSharedPhotoControls && folder.mode != .off && !wideningUnopted
        let showOptIn = visible && !isSetup
        let showSetupIntro = visible && isSetup && !folder.returning
        let showControls = visible && policy.showsInterpretationAndOriginals
        let showScanOlder = visible
            && policy.showsScanOlderPhotosAction
            && folder.mode == .on
            && folder.attention == nil

        let status = folder.photoStatus
        let showStatus = visible && !isSetup && folder.photoPathOptedIn && status != nil

        let primary: PrimaryStatus?
        if showStatus, let status {
            let counts = status.counts
            if status.state == "setting_up" && status.substate == "scanning" {
                primary = .scanning
            } else if status.state == "setting_up" && status.substate == "scan_paused" {
                primary = .scanPaused
            } else if policy.showsChooseInitialRangeInJournal {
                primary = .choose
            } else if status.state == "paused" {
                primary = .paused
            } else if counts.selected > 0 {
                primary = .counts(inJournal: counts.inJournal, selected: counts.selected)
            } else if counts.inJournal > 0 {
                primary = .inJournalOnly(counts.inJournal)
            } else if policy.showsOlderPhotosScannedPrompt {
                primary = .olderScanned
            } else if folder.hasHeldOutPhotoHistory || !folder.photoHistoryOptedIn {
                primary = .waitingNew
            } else {
                primary = .noneYet
            }
        } else {
            primary = nil
        }

        let exportHint = folder.recognizedExport ?? status?.recognizedExport
        let notice: ExportNotice?
        if visible && showControls, let exportHint {
            notice = exportHint.kind == "google_takeout" ? .googleTakeout : .generic
        } else {
            notice = nil
        }

        let action: JournalAction
        if visible && snapshot.paired && !isSetup && folder.photoPathOptedIn {
            let deviceCID = status?.collectionDeviceCID
            let detailDest = Self.destination(folderID: folder.id, deviceCID: deviceCID, openHistory: false)
            let historyDest = Self.destination(folderID: folder.id, deviceCID: deviceCID, openHistory: true)
            if policy.showsChooseInitialRangeInJournal {
                action = .chooseInitial(historyDest)
            } else if policy.showsOlderPhotosScannedPrompt {
                action = .chooseOlder(prominent: !policy.showsActiveCounts, destination: historyDest)
            } else if policy.showsOpenInJournalAction {
                action = .openInJournal(detailDest)
            } else {
                action = .none
            }
        } else {
            action = .none
        }

        self.isVisible = visible
        self.showsOptInSwitch = showOptIn
        self.showsSetupIntro = showSetupIntro
        self.showsControls = showControls
        self.showsScanOlderAction = showScanOlder
        self.showsStatus = showStatus
        self.primaryStatus = primary
        self.waitingOnDevice = showStatus ? max(0, status?.counts.waitingOnDevice ?? 0) : 0
        self.unavailable = showStatus ? max(0, status?.counts.unavailable ?? 0) : 0
        self.selectedOriginals = showStatus ? max(0, status?.counts.selectedOriginals ?? 0) : 0
        self.undated = showStatus ? max(0, status?.counts.undated ?? 0) : 0
        self.exportNotice = notice
        self.journalAction = action
    }

    static func destination(folderID: String, deviceCID: String?, openHistory: Bool) -> JournalWindowDestination {
        let components = FolderPhotoWire.journalFolderDetailDestination(
            folderID: folderID,
            deviceCID: deviceCID,
            openHistory: openHistory
        )
        return JournalWindowDestination(path: components.path, query: components.query)
            ?? JournalWindowDestination(path: FolderPhotoWire.sourcesFallbackPath)!
    }
}

extension SettingsView {
    @ViewBuilder
    func foldersPage() -> some View {
        FolderSourcePaneView(
            appState: appState,
            header: { title in AnyView(paneHeader(title, systemImage: DeckSource.folders.systemImage)) },
            journalActions: AnyView(localJournalActions)
        )
        .tint(SetupChromeColor.solOrange)
        .groupBoxStyle(PageGroupBoxStyle())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AXID.Deck.page(.folders))
        .onAppear {
            appState.markSettingsTabVisited(.sources)
            Task { await appState.folderSource?.refreshFacets() }
        }
    }
}

private enum FolderPickNotice: Equatable {
    case alreadyAdded(id: String, name: String)
    case overlap(path: String, name: String, overlap: FolderOverlapInfo)
    case refusedLocal
    case refusedStorageProvider
    case notSaved
    case repointFailed
}

struct FolderSourcePaneView: View {
    let appState: AppState
    let header: (String) -> AnyView
    private let overrideSnapshot: FoldersSnapshot?
    private let journalActions: AnyView?

    @State private var selectedFolderID: String?
    @State private var pickNotice: FolderPickNotice?
    @State private var removingFolder: FolderSummary?
    @State private var confirmingCloudFolder: FolderSummary?
    @State private var confirmingSoftwareFolder: FolderSummary?
    @State private var expandedSoftwareFolders: Set<String> = []
    @Environment(\.colorScheme) private var scheme

    init(
        appState: AppState,
        header: @escaping (String) -> AnyView,
        initialSelectedFolderID: String? = nil,
        overrideSnapshot: FoldersSnapshot? = nil,
        journalActions: AnyView? = nil
    ) {
        self.appState = appState
        self.header = header
        self.journalActions = journalActions
        self.overrideSnapshot = overrideSnapshot
        self._selectedFolderID = State(initialValue: initialSelectedFolderID)
    }

    private var snapshot: FoldersSnapshot {
        overrideSnapshot ?? appState.folderSource?.snapshot ?? appState.deckInputs.folders
    }

    private var selectedFolder: FolderSummary? {
        guard let selectedFolderID else { return nil }
        return snapshot.folders.first { $0.id == selectedFolderID }
    }

    var body: some View {
        Group {
            if let folder = selectedFolder {
                folderDetailView(folder)
            } else {
                folderListView
            }
        }
        .confirmationDialog(
            removingFolder.map { FolderSourceCopy.removeHeading($0.name) } ?? "",
            isPresented: Binding(
                get: { removingFolder != nil },
                set: { if !$0 { removingFolder = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let folder = removingFolder {
                Button(FolderSourceCopy.remove, role: .destructive) {
                    let targetID = folder.id
                    removingFolder = nil
                    if selectedFolderID == targetID { selectedFolderID = nil }
                    Task { await appState.folderSource?.removeFolder(id: targetID) }
                }
                Button(FolderSourceCopy.cancel, role: .cancel) {
                    removingFolder = nil
                }
            }
        } message: {
            if let folder = removingFolder {
                Text(FolderSourceCopy.removeBody(folder.name))
            }
        }
    }

    // MARK: - Level 1: folders list

    @ViewBuilder private var rangeHelp: some View {
        if !appState.canChooseJournalRange {
            Text(MacStrings.macos_local_range()).font(.callout)
            if appState.canOfferLocalJournal { journalActions }
        }
    }

    private var folderListView: some View {
        VStack(alignment: .leading, spacing: 16) {
            header(DeckSource.folders.label)
            rangeHelp

            if snapshot.folders.isEmpty {
                DeckStateLine(state: .readyToSetUp)
                Text(FolderSourceCopy.intro)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(FolderSourceCopy.chooseFolder) {
                    pickNewFolder()
                }
                .buttonStyle(.borderedProminent)
                .tint(SetupChromeColor.solOrange)
                .disabled(!appState.canChooseJournalRange)
                .accessibilityIdentifier(AXID.Settings.Sources.foldersAdd)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(snapshot.folders) { folder in
                        folderListRow(folder)
                    }
                }
                .accessibilityIdentifier(AXID.Settings.Sources.foldersList)

                Button(FolderSourceCopy.addFolder) {
                    pickNewFolder()
                }
                .disabled(!appState.canChooseJournalRange)
                .accessibilityIdentifier(AXID.Settings.Sources.foldersAdd)

                SourceTotalRows(appState: appState, source: .folders)
            }

            if let pickNotice {
                pickNoticeCard(pickNotice)
            }

            DisclosureGroup(FolderSourceCopy.moreAboutThis) {
                Text(FolderSourceCopy.icloudNote)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.callout)
            .accessibilityIdentifier(AXID.Settings.Sources.foldersDetail)
        }
    }

    private func folderListRow(_ folder: FolderSummary) -> some View {
        Button {
            pickNotice = nil
            selectedFolderID = folder.id
            if folder.mode == .settingUp || folder.widening {
                Task {
                    await appState.folderSource?.refreshFacets()
                    await appState.folderSource?.refreshPreview(id: folder.id)
                }
            }
        } label: {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(folder.name)
                            .font(DeckStyle.name(14))
                            .foregroundStyle(SetupChromeColor.ink(for: scheme))
                            .lineLimit(1)
                        if let facet = facetTitle(for: folder.facet) {
                            Text(facet)
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.primary.opacity(0.07)))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(folder.displayPath)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    DeckStateLine(state: folder.state)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.primary.opacity(0.07), lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(folder.name)
        .accessibilityValue(folder.state.word)
    }

    @ViewBuilder
    private func pickNoticeCard(_ notice: FolderPickNotice) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            switch notice {
            case .alreadyAdded(let id, let name):
                Text(FolderSourceCopy.alreadyAdded(name))
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Button(FolderSourceCopy.openFolder(name)) {
                    pickNotice = nil
                    selectedFolderID = id
                }

            case .overlap(let path, _, let overlap):
                Text(FolderSourceCopy.overlapHeading(overlap))
                    .font(.callout.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(FolderSourceCopy.overlapBody)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button(FolderSourceCopy.overlapChoose) {
                        pickNotice = nil
                        pickNewFolder()
                    }
                    Button(FolderSourceCopy.overlapOverride) {
                        pickNotice = nil
                        let url = URL(fileURLWithPath: path, isDirectory: true)
                        Task { await addPickedFolder(url: url, allowOverlap: true) }
                    }
                    .accessibilityIdentifier(AXID.Settings.Sources.foldersOverlapOverride)
                }

            case .refusedLocal:
                Text(FolderSourceCopy.refusedLocal)
                    .font(.callout)
                    .foregroundStyle(DeckStyle.attentionInk)
                    .fixedSize(horizontal: false, vertical: true)
                Button(FolderSourceCopy.overlapChoose) {
                    pickNotice = nil
                    pickNewFolder()
                }

            case .refusedStorageProvider:
                Text(FolderSourceCopy.refusedStorage)
                    .font(.callout)
                    .foregroundStyle(DeckStyle.attentionInk)
                    .fixedSize(horizontal: false, vertical: true)
                Button(FolderSourceCopy.overlapChoose) {
                    pickNotice = nil
                    pickNewFolder()
                }

            case .notSaved, .repointFailed:
                Text(notice == .notSaved ? UICopy.ERROR_SAVE_CONFIG : MacStrings.macos_folders_repointfailed())
                    .font(.callout)
                    .foregroundStyle(DeckStyle.attentionInk)
                    .fixedSize(horizontal: false, vertical: true)
                Button(UICopy.JOURNAL_PANEL_OK) {
                    pickNotice = nil
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.primary.opacity(0.10), lineWidth: 1)
        )
        .accessibilityIdentifier(AXID.Settings.Sources.foldersOverlapNotice)
    }

    // MARK: - Level 2: single folder detail / setup

    private func folderDetailView(_ folder: FolderSummary) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Button {
                pickNotice = nil
                selectedFolderID = nil
            } label: {
                Text("‹ \(FolderSourceCopy.label)")
                    .font(.system(size: 13))
                    .foregroundStyle(SetupChromeColor.solOrange)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(AXID.Settings.Sources.foldersBack)

            header(folder.name)
            folderVerdictRow(folder)
            rangeHelp
            folderReasonBlock(folder)

            if let pickNotice {
                pickNoticeCard(pickNotice)
            }

            Text(FolderSourceCopy.oneIntro(folder.name))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            kindsSection(folder)

            if (folder.mode == .on || folder.mode == .paused) && showsSoftwareSection(folder) {
                softwarePackagesBlock(folder, inSetupPreview: false)
            }

            let photoPresentation = FolderPhotoSectionPresentation(folder: folder, snapshot: snapshot)
            if photoPresentation.isVisible {
                photoSelectionSection(folder, presentation: photoPresentation)
            }

            facetSection(folder)

            if showsCloudSection(folder) {
                cloudSection(folder)
            }

            if folder.mode == .settingUp || folder.widening {
                spanAndPreviewSection(folder)
            }

            if folder.mode == .on && !folder.widening && folder.attention == nil {
                Button(FolderSourceCopy.bringInOlder) {
                    Task { await appState.folderSource?.startWidening(id: folder.id) }
                }
                .disabled(!appState.canChooseJournalRange)
                .accessibilityIdentifier(AXID.Settings.Sources.foldersBringInOlder)
            }

            folderFactsSection(folder)

            DisclosureGroup(FolderSourceCopy.moreAboutThis) {
                Text(FolderSourceCopy.icloudNote)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.callout)
            .accessibilityIdentifier(AXID.Settings.Sources.foldersDetail)

            Divider()

            Button(FolderSourceCopy.remove, role: .destructive) {
                removingFolder = folder
            }
            .buttonStyle(.borderless)
            .foregroundStyle(DeckStyle.attentionInk)
            .accessibilityIdentifier(AXID.Settings.Sources.foldersRemove)
        }
        .confirmationDialog(
            confirmingCloudFolder.map { FolderSourceCopy.cloudConfirmTitle(for: $0.cloudProvider) } ?? "",
            isPresented: Binding(
                get: { confirmingCloudFolder != nil },
                set: { if !$0 { confirmingCloudFolder = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let pending = confirmingCloudFolder {
                let current = snapshot.folders.first(where: { $0.id == pending.id }) ?? pending
                Button(FolderSourceCopy.cloudToggle(for: current.cloudProvider)) {
                    let targetID = current.id
                    confirmingCloudFolder = nil
                    Task { await appState.folderSource?.setDownloadsFromCloud(id: targetID, on: true) }
                }
                .accessibilityIdentifier(AXID.Settings.Sources.foldersCloudConfirm)
                Button(FolderSourceCopy.cancel, role: .cancel) {
                    confirmingCloudFolder = nil
                }
            }
        } message: {
            if let pending = confirmingCloudFolder {
                let current = snapshot.folders.first(where: { $0.id == pending.id }) ?? pending
                Text(FolderSourceCopy.cloudConfirmBody(
                    for: current.cloudProvider,
                    bytes: cloudConfirmBytes(for: current)
                ))
            }
        }
        .background {
            Color.clear
                .frame(width: 0, height: 0)
                .confirmationDialog(
                    confirmingSoftwareFolder != nil ? FolderSourceCopy.softwareConfirmTitle : "",
                    isPresented: Binding(
                        get: { confirmingSoftwareFolder != nil },
                        set: { if !$0 { confirmingSoftwareFolder = nil } }
                    ),
                    titleVisibility: .visible
                ) {
                    if let pending = confirmingSoftwareFolder {
                        Button(FolderSourceCopy.softwareConfirmAction) {
                            let targetID = pending.id
                            confirmingSoftwareFolder = nil
                            Task { await appState.folderSource?.setIncludeSoftwarePackages(id: targetID, on: true) }
                        }
                        .accessibilityIdentifier(AXID.Settings.Sources.foldersSoftwareConfirm)
                        Button(FolderSourceCopy.cancel, role: .cancel) {
                            confirmingSoftwareFolder = nil
                        }
                    }
                } message: {
                    if confirmingSoftwareFolder != nil {
                        Text(FolderSourceCopy.softwareConfirmBody)
                    }
                }
        }
    }

    private func showsSoftwareSection(_ folder: FolderSummary) -> Bool {
        folder.mode != .off
            && (folder.includeSoftwarePackages
                || !folder.excludedPackages.isEmpty
                || folder.softwarePackagesRechecking)
    }

    private func softwarePackagesBlock(_ folder: FolderSummary, inSetupPreview: Bool) -> some View {
        let packages = folder.excludedPackages
        let isExpanded = expandedSoftwareFolders.contains(folder.id)
        let visiblePackages = (packages.count <= 4 || isExpanded) ? packages : Array(packages.prefix(3))
        let showStaysNote = !folder.includeSoftwarePackages && (folder.returning || !inSetupPreview)

        return VStack(alignment: .leading, spacing: 6) {
            if !folder.includeSoftwarePackages {
                Text(FolderSourceCopy.softwareLeftOut)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)

                if !visiblePackages.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(visiblePackages, id: \.self) { path in
                            Text(path)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if packages.count >= 5 && !isExpanded {
                            Button(FolderSourceCopy.softwareShowAll(packages.count)) {
                                expandedSoftwareFolders.insert(folder.id)
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                            .foregroundStyle(SetupChromeColor.solOrange)
                            .accessibilityIdentifier(AXID.Settings.Sources.foldersSoftwareShowAll)
                        }
                    }
                }
            } else if !inSetupPreview {
                Text(FolderSourceCopy.softwareHeading)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
            }

            let activeNote = folder.includeSoftwarePackages ? FolderSourceCopy.softwareOnNote : FolderSourceCopy.softwareOffNote
            let toggleHint = showStaysNote ? "\(activeNote) \(FolderSourceCopy.softwareStaysNote)" : activeNote

            Toggle(FolderSourceCopy.softwareToggle, isOn: Binding(
                get: { folder.includeSoftwarePackages },
                set: { next in
                    if next {
                        if inSetupPreview {
                            Task { await appState.folderSource?.setIncludeSoftwarePackages(id: folder.id, on: true) }
                        } else {
                            confirmingSoftwareFolder = folder
                        }
                    } else {
                        Task { await appState.folderSource?.setIncludeSoftwarePackages(id: folder.id, on: false) }
                    }
                }
            ))
            .toggleStyle(.switch)
            .tint(SetupChromeColor.solOrange)
            .disabled((folder.mode == .settingUp || folder.widening) && folder.preview.scanning)
            .accessibilityHint(toggleHint)
            .accessibilityIdentifier(AXID.Settings.Sources.foldersSoftwareToggle)

            Text(activeNote)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if showStaysNote {
                Text(FolderSourceCopy.softwareStaysNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityIdentifier(AXID.Settings.Sources.foldersSoftwareSection)
    }

    private func showsCloudSection(_ folder: FolderSummary) -> Bool {
        folder.cloudProvider != .none
            || folder.downloadsFromCloud
            || folder.cloudWaiting > 0
            || folder.preview.cloudItems > 0
    }

    private func cloudConfirmBytes(for folder: FolderSummary) -> Int64 {
        if folder.mode == .settingUp || folder.widening {
            return folder.preview.cloudBytes
        }
        return folder.cloudWaitingBytes
    }

    private func cloudSection(_ folder: FolderSummary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(FolderSourceCopy.cloudHeading(for: folder.cloudProvider))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)

            Toggle(FolderSourceCopy.cloudToggle(for: folder.cloudProvider), isOn: Binding(
                get: { folder.downloadsFromCloud },
                set: { next in
                    if next {
                        confirmingCloudFolder = folder
                    } else {
                        Task { await appState.folderSource?.setDownloadsFromCloud(id: folder.id, on: false) }
                    }
                }
            ))
            .toggleStyle(.switch)
            .tint(SetupChromeColor.solOrange)
            .disabled((folder.mode == .settingUp || folder.widening) && folder.preview.scanning)
            .accessibilityIdentifier(AXID.Settings.Sources.foldersCloudToggle)

            if folder.mode != .settingUp && !folder.widening && folder.cloudWaiting > 0 {
                if let status = cloudSteadyStatus(folder) {
                    Text(status)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier(AXID.Settings.Sources.foldersCloudStatus)
                }
            }

            Text(folder.downloadsFromCloud
                 ? FolderSourceCopy.cloudOnNote(for: folder.cloudProvider)
                 : FolderSourceCopy.cloudOffNote(for: folder.cloudProvider))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func cloudSteadyStatus(_ folder: FolderSummary) -> String? {
        guard folder.cloudWaiting > 0 else { return nil }
        if !folder.downloadsFromCloud {
            return FolderSourceCopy.cloudWaitingOff(count: folder.cloudWaiting, provider: folder.cloudProvider)
        }
        if let hold = folder.cloudHoldReason {
            return FolderSourceCopy.cloudHoldStatus(count: folder.cloudWaiting, reason: hold)
        }
        if folder.mode == .on && !folder.pausedByMac && folder.attention == nil {
            return FolderSourceCopy.cloudDownloading(count: folder.cloudWaiting, provider: folder.cloudProvider)
        }
        return nil
    }

    private func folderVerdictRow(_ folder: FolderSummary) -> some View {
        HStack(spacing: 8) {
            DeckStateLine(state: folder.state)
            Spacer()
            if folder.attention == nil {
                if folder.pausedByMac {
                    Button(FolderSourceCopy.resume) {
                        appState.pauseManager.resume()
                    }
                    .accessibilityIdentifier(AXID.Settings.Sources.foldersResume)
                } else if folder.mode == .on {
                    Button(FolderSourceCopy.pause) {
                        Task { await appState.folderSource?.pauseFolder(id: folder.id) }
                    }
                    .accessibilityIdentifier(AXID.Settings.Sources.foldersPause)
                } else if folder.mode == .paused {
                    Button(FolderSourceCopy.resume) {
                        Task { await appState.folderSource?.resumeFolder(id: folder.id) }
                    }
                    .accessibilityIdentifier(AXID.Settings.Sources.foldersResume)
                }
            }
            if folder.mode != .settingUp {
                let isOn = folder.mode != .off
                Toggle(folder.name, isOn: Binding(
                    get: { isOn },
                    set: { next in
                        Task {
                            if next {
                                await appState.folderSource?.turnOnFolder(id: folder.id)
                            } else {
                                await appState.folderSource?.turnOffFolder(id: folder.id)
                            }
                        }
                    }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .tint(SetupChromeColor.solOrange)
                .accessibilityLabel(folder.name)
                .accessibilityValue(folder.state.word)
                .disabled(!isOn && !appState.canChooseJournalRange)
                .accessibilityIdentifier(AXID.Settings.Sources.foldersSwitch)
            }
        }
    }

    @ViewBuilder
    private func folderReasonBlock(_ folder: FolderSummary) -> some View {
        if let attention = folder.attention {
            VStack(alignment: .leading, spacing: 8) {
                switch attention {
                case .accessOff:
                    Text(FolderSourceCopy.accessOff(folder.name))
                        .font(.callout)
                        .foregroundStyle(DeckStyle.attentionInk)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button(FolderSourceCopy.openSystemSettings) {
                            FolderSourceMacUI.openFilesSettings()
                        }
                        .accessibilityIdentifier(AXID.Settings.Sources.foldersOpenSettings)
                        Button(FolderSourceCopy.chooseFolder) {
                            repointFolder(folder)
                        }
                    }
                case .missing:
                    Text(FolderSourceCopy.missing(folder.name))
                        .font(.callout)
                        .foregroundStyle(DeckStyle.attentionInk)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(FolderSourceCopy.chooseFolder) {
                        repointFolder(folder)
                    }
                case .unreadable:
                    Text(FolderSourceCopy.unreadable(folder.name))
                        .font(.callout)
                        .foregroundStyle(DeckStyle.attentionInk)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button(FolderSourceCopy.chooseFolder) {
                            repointFolder(folder)
                        }
                        Button(FolderSourceCopy.tryAgain) {
                            Task { await appState.folderSource?.retryScan() }
                        }
                    }
                }
            }
        } else if folder.mode == .off {
            Text(FolderSourceCopy.offReason)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if folder.pausedByMac {
            Text(FolderSourceCopy.pausedMac)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if folder.mode == .paused {
            Text(FolderSourceCopy.pausedFolder)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if folder.mode == .on && !snapshot.paired {
            Text(FolderSourceCopy.unpaired)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if folder.mode == .on && snapshot.journalNeedsUpdate {
            Text(FolderSourceCopy.journalUpdate)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if folder.isBackfilling, let total = folder.backfillTotal {
            VStack(alignment: .leading, spacing: 4) {
                Text(FolderSourceCopy.pageProgress(done: folder.backfillDone, total: total))
                    .font(.callout)
                    .accessibilityIdentifier(AXID.Settings.Sources.foldersProgress)
                Text(FolderSourceCopy.backfillStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func kindsSection(_ folder: FolderSummary) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(FolderSourceCopy.whatComesIn)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)

            kindToggleRow(
                title: FolderSourceCopy.kindNotes,
                detail: FolderSourceCopy.kindNotesDesc,
                isOn: folder.kinds.notes
            ) { val in updateKind(folder) { $0.notes = val } }

            kindToggleRow(
                title: FolderSourceCopy.kindDocuments,
                detail: FolderSourceCopy.kindDocumentsDesc,
                isOn: folder.kinds.documents
            ) { val in updateKind(folder) { $0.documents = val } }

            kindToggleRow(
                title: FolderSourceCopy.kindTranscripts,
                detail: FolderSourceCopy.kindTranscriptsDesc,
                isOn: folder.kinds.transcripts
            ) { val in updateKind(folder) { $0.transcripts = val } }

            kindToggleRow(
                title: FolderSourceCopy.kindScreenshots,
                detail: FolderSourceCopy.kindScreenshotsDesc,
                isOn: folder.kinds.screenshots
            ) { val in updateKind(folder) { $0.screenshots = val } }

            kindToggleRow(
                title: FolderSourceCopy.kindPhotos,
                detail: FolderSourceCopy.kindPhotosDesc,
                isOn: folder.kinds.photos
            ) { val in updateKind(folder) { $0.photos = val } }

            kindToggleRow(
                title: FolderSourceCopy.kindOther,
                detail: FolderSourceCopy.kindOtherDesc,
                isOn: folder.kinds.other
            ) { val in updateKind(folder) { $0.other = val } }

            if !folder.kinds.anySelected {
                Text(FolderSourceCopy.chooseAtLeastOne)
                    .font(.caption)
                    .foregroundStyle(DeckStyle.attentionInk)
                    .fixedSize(horizontal: false, vertical: true)
            } else if folder.mode != .settingUp {
                Text(FolderSourceCopy.kindsGoingForward)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityIdentifier(AXID.Settings.Sources.foldersKinds)
    }

    private func photoSelectionSection(
        _ folder: FolderSummary,
        presentation: FolderPhotoSectionPresentation
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(FolderSourceCopy.photosHeading)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)

            if presentation.showsOptInSwitch {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(FolderSourceCopy.photosUseSelection, isOn: Binding(
                        get: { folder.photoPathOptedIn },
                        set: { next in
                            Task {
                                await appState.folderSource?.setPhotoPath(
                                    id: folder.id,
                                    enabled: next,
                                    includeHistory: false
                                )
                            }
                        }
                    ))
                    .toggleStyle(.switch)
                    .tint(SetupChromeColor.solOrange)
                    .disabled(!folder.photoPathOptedIn && !appState.canChooseJournalRange)
                    .accessibilityIdentifier(AXID.Settings.Sources.foldersPhotosOptIn)

                    Text(photoOptInCaption(folder))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if presentation.showsSetupIntro {
                Text(FolderSourceCopy.photosSetupIntro)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if presentation.showsControls {
                Text(FolderSourceCopy.photosUseSelectionOn)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if presentation.showsControls {
                VStack(alignment: .leading, spacing: 6) {
                    Text(FolderSourceCopy.photosInterpretation)
                        .font(.callout)

                    Picker(FolderSourceCopy.photosInterpretation, selection: Binding(
                        get: { folder.photoInterpretation },
                        set: { next in
                            Task {
                                await appState.folderSource?.setPhotoInterpretation(
                                    id: folder.id,
                                    interpretation: next
                                )
                            }
                        }
                    )) {
                        Text(FolderSourceCopy.photosMixed).tag(FolderPhotoInterpretation.mixed)
                        Text(FolderSourceCopy.photosPersonal).tag(FolderPhotoInterpretation.personalPhotoCollection)
                    }
                    .pickerStyle(.radioGroup)
                    .tint(SetupChromeColor.solOrange)
                    .labelsHidden()
                    .accessibilityIdentifier(AXID.Settings.Sources.foldersPhotosInterpretation)

                    Text(FolderSourceCopy.photosInterpretationNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Toggle(FolderSourceCopy.photosKeepOriginals, isOn: Binding(
                        get: { folder.keepOriginals },
                        set: { next in
                            Task {
                                await appState.folderSource?.setKeepOriginals(
                                    id: folder.id,
                                    enabled: next
                                )
                            }
                        }
                    ))
                    .toggleStyle(.checkbox)
                    .tint(SetupChromeColor.solOrange)
                    .accessibilityIdentifier(AXID.Settings.Sources.foldersPhotosKeepOriginals)

                    Text(FolderSourceCopy.photosKeepOriginalsNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if presentation.showsStatus, let primary = presentation.primaryStatus {
                photoStatusCard(primary: primary, presentation: presentation)
            }

            if let notice = presentation.exportNotice {
                Text(notice == .googleTakeout
                     ? FolderSourceCopy.photosExportTakeout
                     : FolderSourceCopy.photosExportGeneric)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(AXID.Settings.Sources.foldersPhotosExportNotice)
            }

            if presentation.showsScanOlderAction || presentation.journalAction != .none {
                HStack(spacing: 8) {
                    if presentation.showsScanOlderAction {
                        Button(FolderSourceCopy.photosScanOlder) {
                            Task { await appState.folderSource?.scanOlderPhotoHistory(id: folder.id) }
                        }
                        .accessibilityIdentifier(AXID.Settings.Sources.foldersPhotosScanOlder)
                    }

                    photoJournalActionButton(presentation.journalAction)
                }
            }
        }
        .accessibilityIdentifier(AXID.Settings.Sources.foldersPhotosSection)
    }

    private func photoOptInCaption(_ folder: FolderSummary) -> String {
        if !folder.photoPathOptedIn {
            return FolderSourceCopy.photosUseSelectionOff
        }
        if folder.hasHeldOutPhotoHistory {
            return FolderSourceCopy.photosFutureOnlyNote
        }
        return FolderSourceCopy.photosUseSelectionOn
    }

    private func photoStatusCard(
        primary: FolderPhotoSectionPresentation.PrimaryStatus,
        presentation: FolderPhotoSectionPresentation
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(photoPrimaryStatusText(primary))
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)

            if presentation.waitingOnDevice > 0 {
                Text(FolderSourceCopy.photosStatusWaiting(presentation.waitingOnDevice))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if presentation.unavailable > 0 {
                Text(FolderSourceCopy.photosStatusUnavailable(presentation.unavailable))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if presentation.selectedOriginals > 0 {
                Text(FolderSourceCopy.photosStatusOriginals(presentation.selectedOriginals))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if presentation.undated > 0 {
                Text(FolderSourceCopy.photosStatusUndated(presentation.undated))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.primary.opacity(0.07), lineWidth: 1)
        )
        .accessibilityIdentifier(AXID.Settings.Sources.foldersPhotosStatus)
    }

    private func photoPrimaryStatusText(_ status: FolderPhotoSectionPresentation.PrimaryStatus) -> String {
        switch status {
        case .scanning:
            return FolderSourceCopy.photosStatusScanning
        case .scanPaused:
            return FolderSourceCopy.photosStatusScanPaused
        case .choose:
            return FolderSourceCopy.photosStatusChoose
        case .paused:
            return FolderSourceCopy.photosStatusPaused
        case .counts(let inJournal, let selected):
            return FolderSourceCopy.photosStatusCounts(inJournal: inJournal, selected: selected)
        case .inJournalOnly(let count):
            return FolderSourceCopy.photosStatusInJournal(count)
        case .olderScanned:
            return FolderSourceCopy.photosStatusOlderScanned
        case .waitingNew:
            return FolderSourceCopy.photosStatusWaitingNew
        case .noneYet:
            return FolderSourceCopy.photosStatusNone
        }
    }

    @ViewBuilder
    private func photoJournalActionButton(_ action: FolderPhotoSectionPresentation.JournalAction) -> some View {
        switch action {
        case .none:
            EmptyView()
        case .chooseInitial(let destination):
            Button(FolderSourceCopy.photosChooseInJournal) {
                appState.openJournalWindowDirectly(destination)
            }
            .buttonStyle(.borderedProminent)
            .tint(SetupChromeColor.solOrange)
            .accessibilityIdentifier(AXID.Settings.Sources.foldersPhotosOpenJournal)
        case .chooseOlder(let prominent, let destination):
            if prominent {
                Button(FolderSourceCopy.photosChooseOlderInJournal) {
                    appState.openJournalWindowDirectly(destination)
                }
                .buttonStyle(.borderedProminent)
                .tint(SetupChromeColor.solOrange)
                .accessibilityIdentifier(AXID.Settings.Sources.foldersPhotosOpenJournal)
            } else {
                Button(FolderSourceCopy.photosChooseOlderInJournal) {
                    appState.openJournalWindowDirectly(destination)
                }
                .accessibilityIdentifier(AXID.Settings.Sources.foldersPhotosOpenJournal)
            }
        case .openInJournal(let destination):
            Button(FolderSourceCopy.photosOpenJournal) {
                appState.openJournalWindowDirectly(destination)
            }
            .accessibilityIdentifier(AXID.Settings.Sources.foldersPhotosOpenJournal)
        }
    }

    private func kindToggleRow(title: String, detail: String, isOn: Bool, onChange: @escaping @Sendable @MainActor (Bool) -> Void) -> some View {
        Toggle(isOn: Binding(get: { isOn }, set: onChange)) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.checkbox)
        .tint(SetupChromeColor.solOrange)
    }

    private func facetSection(_ folder: FolderSummary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(FolderSourceCopy.facetHeading)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)

            if snapshot.facetsState == .ready || folder.facet != nil {
                Picker(FolderSourceCopy.facetHeading, selection: Binding(
                    get: { folder.facet ?? "" },
                    set: { next in
                        Task { await appState.folderSource?.setFacet(id: folder.id, facet: next.isEmpty ? nil : next) }
                    }
                )) {
                    Text(FolderSourceCopy.facetNone).tag("")
                    ForEach(snapshot.facets) { facet in
                        Text(facet.title).tag(facet.name)
                    }
                    if let current = folder.facet, !snapshot.facets.contains(where: { $0.name == current }) {
                        Text(current).tag(current)
                    }
                }
                .labelsHidden()
                .accessibilityIdentifier(AXID.Settings.Sources.foldersFacet)
            }

            facetHelperLine(folder)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func facetHelperLine(_ folder: FolderSummary) -> some View {
        if snapshot.facetsState == .unpaired {
            Text(FolderSourceCopy.facetUnpaired)
        } else if snapshot.facetsState == .needsJournalUpdate {
            Text(FolderSourceCopy.facetJournalUpdate)
        } else if snapshot.facetsState == .offline {
            Text(FolderSourceCopy.facetOffline)
        } else if let title = facetTitle(for: folder.facet) {
            Text(folder.mode == .settingUp
                ? FolderSourceCopy.facetHelpSetup(title)
                : FolderSourceCopy.facetHelpActive(title))
        } else {
            Text(FolderSourceCopy.facetHelpNone)
        }
    }

    private func spanAndPreviewSection(_ folder: FolderSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(FolderSourceCopy.fromBeforeToday)
                .font(.callout)

            Picker(FolderSourceCopy.fromBeforeToday, selection: Binding(
                get: { folder.span },
                set: { next in Task { await appState.folderSource?.selectSpan(id: folder.id, span: next) } }
            )) {
                ForEach(FolderSpan.allCases, id: \.self) { span in
                    Text(span.label).tag(span)
                }
            }
            .pickerStyle(.radioGroup)
            .tint(SetupChromeColor.solOrange)
            .labelsHidden()
            .disabled(!appState.canChooseJournalRange)
            .accessibilityIdentifier(AXID.Settings.Sources.foldersSpan)

            previewCard(folder)

            if folder.mode == .settingUp && !folder.returning {
                Text(FolderSourceCopy.nothingUntilConfirm)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if folder.returning || folder.widening {
                Text(FolderSourceCopy.noRepeat)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button(FolderSourceCopy.confirmTitle(span: folder.span, count: folder.preview.totalItems)) {
                    Task { await appState.folderSource?.confirmFolder(id: folder.id) }
                }
                .buttonStyle(.borderedProminent)
                .tint(SetupChromeColor.solOrange)
                .disabled(!appState.canChooseJournalRange || !folder.kinds.anySelected || folder.preview.scanning || folder.preview.scanFailed)
                .accessibilityIdentifier(AXID.Settings.Sources.foldersConfirm)

                if folder.widening {
                    Button(FolderSourceCopy.cancel) {
                        Task { await appState.folderSource?.cancelWidening(id: folder.id) }
                    }
                }
            }
        }
    }

    private func previewCard(_ folder: FolderSummary) -> some View {
        let preview = folder.preview
        return VStack(alignment: .leading, spacing: 6) {
            Text(FolderSourceCopy.previewHeading)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)

            if preview.scanning {
                Text(FolderSourceCopy.checkingFolder)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if preview.scanFailed {
                Text(FolderSourceCopy.previewFailed)
                    .font(.callout)
                    .foregroundStyle(DeckStyle.attentionInk)
                Button(FolderSourceCopy.tryAgain) {
                    Task { await appState.folderSource?.refreshPreview(id: folder.id) }
                }
            } else {
                Text(previewHeaderLine(preview))
                    .font(.callout.weight(.medium))

                if let breakdown = FolderSourceCopy.previewBreakdown(
                    contentItems: preview.contentItems,
                    contentBytes: preview.contentBytes,
                    metadataOnlyItems: preview.metadataOnlyItems
                ) {
                    Text(breakdown)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if preview.cloudItems > 0 {
                    Text(FolderSourceCopy.cloudPreviewLine(
                        count: preview.cloudItems,
                        bytes: preview.cloudBytes,
                        on: folder.downloadsFromCloud,
                        provider: folder.cloudProvider
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(AXID.Settings.Sources.foldersPreviewCloud)
                }

                if folder.span != .fromToday && preview.totalItems > 0 {
                    estimateBlock(preview)
                }
            }

            if folder.mode == .settingUp && !folder.widening && showsSoftwareSection(folder) {
                Divider()
                softwarePackagesBlock(folder, inSetupPreview: true)
            }

            if !preview.scanning && !preview.scanFailed {
                Text(FolderSourceCopy.scopeNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.primary.opacity(0.07), lineWidth: 1)
        )
        .accessibilityIdentifier(AXID.Settings.Sources.foldersPreview)
    }

    @ViewBuilder
    private func estimateBlock(_ preview: FolderPreviewSummary) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            switch preview.estimateState {
            case .ready:
                if let est = preview.estimate {
                    Text(FolderSourceCopy.estHeading)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(FolderSourceCopy.estimateLine(segments: est.segments, days: est.days, thoughts: est.thoughts))
                        .font(.callout)
                    Text(FolderSourceCopy.estGloss)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            case .loading:
                Text(FolderSourceCopy.checkingFolder)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .unpaired:
                EmptyView()
            case .needsJournalUpdate:
                Text(FolderSourceCopy.journalUpdate)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .offline:
                Text(FolderSourceCopy.estOffline)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .idle:
                EmptyView()
            }
        }
        .padding(.top, 4)
    }

    private func folderFactsSection(_ folder: FolderSummary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(FolderSourceCopy.stays)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(folder.kinds.other ? FolderSourceCopy.otherOn : FolderSourceCopy.otherOff)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let overlap = folder.overlap {
                Text(FolderSourceCopy.overlapFact(overlap))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            folderFactRow(FolderSourceCopy.folderLabel, folder.displayPath)
            HStack {
                Spacer(minLength: 0)
                Button(FolderSourceCopy.chooseFolder) { repointFolder(folder) }
                    .buttonStyle(.borderless)
                    .foregroundStyle(SetupChromeColor.solOrange)
            }

            if folder.deliveredTotal > 0 {
                folderFactRow(FolderSourceCopy.soFar, FolderSourceCopy.itemCount(folder.deliveredTotal))
            }
            if let lastAdded = folder.lastAddedAt {
                folderFactRow(FolderSourceCopy.lastTakenIn, relativeWords(lastAdded, now: Date()))
            }
            if let checked = folder.lastCheckedAt {
                folderFactRow(FolderSourceCopy.lastChecked, relativeWords(checked, now: Date()))
            }
            if folder.waiting > 0 {
                folderFactRow(FolderSourceCopy.waitingLabel, String(folder.waiting))
            }
            if let fallback = FolderSourceCopy.fallback(folder.fallbackToDetails) {
                Text(fallback)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let cantRead = FolderSourceCopy.cantRead(folder.cantRead) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(cantRead)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(FolderSourceCopy.tryAgain) {
                        Task { await appState.folderSource?.retryScan() }
                    }
                }
            }
        }
        .font(.callout)
    }

    private func folderFactRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value).multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Helpers

    private func previewHeaderLine(_ preview: FolderPreviewSummary) -> String {
        if let startMs = preview.earliestMs, let endMs = preview.latestMs {
            let startDate = Date(timeIntervalSince1970: Double(startMs) / 1000.0)
            let endDate = Date(timeIntervalSince1970: Double(endMs) / 1000.0)
            let startText = shortMonthDay(startDate)
            let endText = shortMonthDay(endDate)
            return FolderSourceCopy.previewSpan(count: preview.totalItems, start: startText, end: endText)
        }
        return preview.totalItems == 0 ? FolderSourceCopy.previewZero : FolderSourceCopy.previewCount(preview.totalItems)
    }

    private func shortMonthDay(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: MacStrings.language)
        let sameYear = Calendar.current.component(.year, from: date) == Calendar.current.component(.year, from: Date())
        formatter.setLocalizedDateFormatFromTemplate(sameYear ? "MMMd" : "yMMMd")
        return lowercaseVoiceDate(formatter.string(from: date).latinDigits, locale: formatter.locale)
    }

    private func facetTitle(for slug: String?) -> String? {
        guard let slug, !slug.isEmpty else { return nil }
        return snapshot.facets.first(where: { $0.name == slug })?.title ?? slug
    }

    private func updateKind(_ folder: FolderSummary, mutate: (inout FolderKinds) -> Void) {
        var next = folder.kinds
        mutate(&next)
        Task { await appState.folderSource?.setKinds(id: folder.id, kinds: next) }
    }

    private func pickNewFolder() {
        guard let url = FolderSourceMacUI.chooseFolder() else { return }
        Task { await addPickedFolder(url: url, allowOverlap: false) }
    }

    private func addPickedFolder(url: URL, allowOverlap: Bool) async {
        guard appState.canChooseJournalRange else { return }
        guard let source = appState.folderSource else { return }
        let outcome = await source.pickFolder(url: url, allowOverlap: allowOverlap)
        switch outcome {
        case .added(let id):
            pickNotice = nil
            selectedFolderID = id
        case .alreadyAdded(let id, let name):
            pickNotice = .alreadyAdded(id: id, name: name)
        case .needsOverlapConfirmation(let path, let name, let overlap):
            pickNotice = .overlap(path: path, name: name, overlap: overlap)
        case .refusedLocal:
            pickNotice = .refusedLocal
        case .refusedStorageProvider:
            pickNotice = .refusedStorageProvider
        case .notSaved:
            pickNotice = .notSaved
        }
    }

    private func repointFolder(_ folder: FolderSummary) {
        guard let url = FolderSourceMacUI.chooseFolder() else { return }
        Task {
            let ok = await appState.folderSource?.repointFolder(id: folder.id, url: url) ?? false
            if !ok { pickNotice = .repointFailed }
        }
    }
}
