// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import JournalMarkKit
import SetupChrome
import SolstonePhotosCore
import SwiftUI
import Testing
@testable import solstone

/// Renders the macOS folder detail surface across legacy (`folder` only) and `folder_photos`
/// states in light and dark mode for visual design review. Asserts only that each render produced
/// non-empty pixels.
@Suite("Folder photo snapshots")
@MainActor
struct FolderPhotoSnapshotTests {
    private static nonisolated(unsafe) var outputDirectory: URL?

    init() {
        _ = NSApplication.shared
        JournalMarkFont.register()
    }

    private func outputDir() throws -> URL {
        if let dir = Self.outputDirectory { return dir }
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let dir = root.appendingPathComponent("snapshots/folder-photos-review")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Self.outputDirectory = dir
        return dir
    }

    private func render(_ snapshot: FoldersSnapshot, folderID: String, name: String, width: CGFloat = 460, height: CGFloat = 1080, dark: Bool) throws {
        let appState = AppState.forSnapshot()
        let view = ScrollView {
            FolderSourcePaneView(
                appState: appState,
                header: { title in
                    AnyView(
                        Text(title)
                            .font(DeckStyle.name(18))
                            .foregroundStyle(SetupChromeColor.ink(for: dark ? .dark : .light))
                    )
                },
                initialSelectedFolderID: folderID,
                overrideSnapshot: snapshot
            )
            .padding(20)
            .frame(width: width, alignment: .leading)
        }
        .frame(width: width, height: height)
        .background(dark ? Color(nsColor: .windowBackgroundColor) : Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, dark ? .dark : .light)

        let host = NSHostingView(rootView: view)
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = NSRect(origin: .zero, size: CGSize(width: width, height: height))
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        let file = try outputDir().appendingPathComponent("\(name)-\(dark ? "dark" : "light").png")
        try png.write(to: file)
        #expect(png.count > 10_000, "\(name) rendered too few bytes")
    }

    private func makeStatus(
        folderID: String,
        state: String,
        substate: String?,
        counts: PhotoCollectionCounts = PhotoCollectionCounts(),
        historyEstimates: [String: PhotoCollectionHistoryEstimate] = [:],
        recognizedExport: PhotoRecognizedExportHint? = nil
    ) -> FolderPhotoStatusSummary {
        FolderPhotoStatusSummary(
            status: PhotoCollectionStatus(
                collection: .folder(deviceCID: "dev-mac-synth", folderID: folderID),
                displayName: folderID,
                state: state,
                substate: substate,
                upgradeState: .sharedPhotoPathActive,
                counts: counts,
                historyEstimates: historyEstimates,
                recognizedExport: recognizedExport
            )
        )
    }

    private func baseFolder(
        id: String,
        name: String,
        mode: FolderMode = .on,
        photoPathOptedIn: Bool = true,
        photoHistoryOptedIn: Bool = false,
        interpretation: FolderPhotoInterpretation = .mixed,
        keepOriginals: Bool = false,
        hasHeldOutPhotoHistory: Bool = false,
        olderPhotoHistoryScanned: Bool = false,
        recognizedExport: PhotoRecognizedExportHint? = nil,
        photoStatus: FolderPhotoStatusSummary? = nil
    ) -> FolderSummary {
        FolderSummary(
            id: id,
            name: name,
            path: "/Users/owner/Documents/\(name)",
            displayPath: "~/Documents/\(name)",
            mode: mode,
            state: mode == .settingUp ? .settingUp : .on,
            attention: nil,
            kinds: .allOn,
            facet: nil,
            span: .last30Days,
            returning: false,
            widening: false,
            overlap: nil,
            preview: FolderPreviewSummary(
                totalItems: 18,
                contentItems: 12,
                contentBytes: 4_200_000,
                metadataOnlyItems: 6,
                estimate: FolderBackfillEstimate(segments: 9, days: 6, thoughts: 9),
                estimateState: .ready
            ),
            backfillDone: 0,
            backfillTotal: nil,
            waiting: 0,
            deliveredTotal: 42,
            lastAddedAt: nil,
            lastCheckedAt: nil,
            cantRead: 0,
            fallbackToDetails: 0,
            pausedByMac: false,
            photoPathOptedIn: photoPathOptedIn,
            photoHistoryOptedIn: photoHistoryOptedIn,
            photoInterpretation: interpretation,
            keepOriginals: keepOriginals,
            hasHeldOutPhotoHistory: hasHeldOutPhotoHistory,
            olderPhotoHistoryScanned: olderPhotoHistoryScanned,
            recognizedExport: recognizedExport,
            photoStatus: photoStatus
        )
    }

    @Test func renderAllFolderPhotoStatesLightAndDark() throws {
        let legacyFolder = baseFolder(id: "field-notes", name: "field notes", mode: .on, photoPathOptedIn: false)
        let legacySnap = FoldersSnapshot(folders: [legacyFolder], state: .on, paired: true, folderPhotosCapabilityListed: false)

        let setupFolder = baseFolder(id: "trip-photos", name: "trip photos", mode: .settingUp, photoPathOptedIn: true)
        let setupSnap = FoldersSnapshot(folders: [setupFolder], state: .settingUp, paired: true, folderPhotosCapabilityListed: true)

        let optInOffFolder = baseFolder(id: "project-files", name: "project files", mode: .on, photoPathOptedIn: false)
        let optInOffSnap = FoldersSnapshot(folders: [optInOffFolder], state: .on, paired: true, folderPhotosCapabilityListed: true)

        let futureOnlyFolder = baseFolder(
            id: "studio-docs",
            name: "studio docs",
            mode: .on,
            photoPathOptedIn: true,
            photoHistoryOptedIn: false,
            hasHeldOutPhotoHistory: true,
            olderPhotoHistoryScanned: false,
            photoStatus: makeStatus(
                folderID: "studio-docs",
                state: "on",
                substate: "steady",
                historyEstimates: ["none": PhotoCollectionHistoryEstimate(covered: true)]
            )
        )
        let futureOnlySnap = FoldersSnapshot(folders: [futureOnlyFolder], state: .on, paired: true, folderPhotosCapabilityListed: true)

        let freshRangeNoneFolder = baseFolder(
            id: "camera-drop",
            name: "camera drop",
            mode: .on,
            photoPathOptedIn: true,
            photoHistoryOptedIn: false,
            hasHeldOutPhotoHistory: false,
            olderPhotoHistoryScanned: false,
            photoStatus: makeStatus(
                folderID: "camera-drop",
                state: "on",
                substate: "steady",
                counts: PhotoCollectionCounts(selected: 0, inJournal: 0),
                historyEstimates: [
                    "none": PhotoCollectionHistoryEstimate(covered: true),
                    "1y": PhotoCollectionHistoryEstimate(covered: false, days: 18, deltaDays: 18, deltaPhotos: 42, deltaSegments: 18, deltaThoughts: 42, photos: 42, segments: 18, thoughts: 42),
                ]
            )
        )
        let freshRangeNoneSnap = FoldersSnapshot(folders: [freshRangeNoneFolder], state: .on, paired: true, folderPhotosCapabilityListed: true)

        let scanningFolder = baseFolder(
            id: "studio-docs",
            name: "studio docs",
            mode: .on,
            photoPathOptedIn: true,
            photoHistoryOptedIn: false,
            hasHeldOutPhotoHistory: false,
            olderPhotoHistoryScanned: true,
            photoStatus: makeStatus(folderID: "studio-docs", state: "setting_up", substate: "scanning")
        )
        let scanningSnap = FoldersSnapshot(folders: [scanningFolder], state: .on, paired: true, folderPhotosCapabilityListed: true)

        let olderScannedFolder = baseFolder(
            id: "studio-docs",
            name: "studio docs",
            mode: .on,
            photoPathOptedIn: true,
            photoHistoryOptedIn: false,
            hasHeldOutPhotoHistory: false,
            olderPhotoHistoryScanned: true,
            photoStatus: makeStatus(
                folderID: "studio-docs",
                state: "on",
                substate: "steady",
                counts: PhotoCollectionCounts(selected: 0, inJournal: 0),
                historyEstimates: [
                    "none": PhotoCollectionHistoryEstimate(covered: true),
                    "1y": PhotoCollectionHistoryEstimate(covered: false, days: 22, deltaDays: 22, deltaPhotos: 65, deltaSegments: 22, deltaThoughts: 65, photos: 65, segments: 22, thoughts: 65),
                ]
            )
        )
        let olderScannedSnap = FoldersSnapshot(folders: [olderScannedFolder], state: .on, paired: true, folderPhotosCapabilityListed: true)

        let chooseFolder = baseFolder(
            id: "trip-photos",
            name: "trip photos",
            mode: .on,
            photoPathOptedIn: true,
            photoStatus: makeStatus(folderID: "trip-photos", state: "setting_up", substate: "choose")
        )
        let chooseSnap = FoldersSnapshot(folders: [chooseFolder], state: .on, paired: true, folderPhotosCapabilityListed: true)

        let richFolder = baseFolder(
            id: "family-archive",
            name: "family archive",
            mode: .on,
            photoPathOptedIn: true,
            photoHistoryOptedIn: true,
            interpretation: .personalPhotoCollection,
            keepOriginals: true,
            photoStatus: makeStatus(
                folderID: "family-archive",
                state: "on",
                substate: "bringing_in",
                counts: PhotoCollectionCounts(
                    selected: 48,
                    inJournal: 39,
                    waitingOnDevice: 7,
                    unavailable: 2,
                    undated: 5,
                    selectedOriginals: 12
                ),
                recognizedExport: PhotoRecognizedExportHint(kind: "google_takeout", marker: "Takeout/Google Photos")
            )
        )
        let richSnap = FoldersSnapshot(folders: [richFolder], state: .on, paired: true, folderPhotosCapabilityListed: true)

        let scenes: [(String, FoldersSnapshot, String, CGFloat)] = [
            ("01-legacy-no-capability", legacySnap, "field-notes", 960),
            ("02-new-setup", setupSnap, "trip-photos", 1280),
            ("03-existing-opt-in-off", optInOffSnap, "project-files", 980),
            ("04-existing-future-only", futureOnlySnap, "studio-docs", 1180),
            ("05-fresh-range-none", freshRangeNoneSnap, "camera-drop", 1160),
            ("06-scanning-older", scanningSnap, "studio-docs", 1140),
            ("07-older-scanned-review", olderScannedSnap, "studio-docs", 1180),
            ("08-choose-initial", chooseSnap, "trip-photos", 1160),
            ("09-steady-rich-personal-originals", richSnap, "family-archive", 1260),
        ]

        for (name, snap, folderID, height) in scenes {
            try render(snap, folderID: folderID, name: name, width: 460, height: height, dark: false)
            try render(snap, folderID: folderID, name: name, width: 460, height: height, dark: true)
        }
        // Narrow settings column verification
        try render(richSnap, folderID: "family-archive", name: "10-narrow-360-rich", width: 360, height: 1320, dark: false)
    }
}
