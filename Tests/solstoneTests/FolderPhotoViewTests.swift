// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import SolstonePhotosCore
import Testing
@testable import solstone

@Suite("Folder photo presentation")
struct FolderPhotoViewTests {

    private func makeStatus(
        folderID: String = "trip-photos",
        deviceCID: String? = "dev-mac-1",
        state: String = "on",
        substate: String? = "steady",
        counts: PhotoCollectionCounts = PhotoCollectionCounts(),
        historyEstimates: [String: PhotoCollectionHistoryEstimate] = [:],
        upgradeState: PhotoCollectionUpgradeState? = .sharedPhotoPathActive,
        recognizedExport: PhotoRecognizedExportHint? = nil
    ) -> FolderPhotoStatusSummary {
        let collection: PhotoCollectionRef = if let deviceCID {
            .folder(deviceCID: deviceCID, folderID: folderID)
        } else {
            .library(collectionID: "photos_library", provider: "apple_photokit")
        }
        return FolderPhotoStatusSummary(
            status: PhotoCollectionStatus(
                collection: collection,
                displayName: folderID,
                state: state,
                substate: substate,
                upgradeState: upgradeState,
                counts: counts,
                historyEstimates: historyEstimates,
                recognizedExport: recognizedExport
            )
        )
    }

    private func makeFolder(
        id: String = "trip-photos",
        mode: FolderMode = .on,
        returning: Bool = false,
        attention: FolderAttention? = nil,
        kinds: FolderKinds = .allOn,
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
            name: id,
            path: "/tmp/\(id)",
            displayPath: id,
            mode: mode,
            state: mode == .settingUp ? .settingUp : (mode == .paused ? .paused : (mode == .off ? .off : .on)),
            attention: attention,
            kinds: kinds,
            facet: nil,
            span: .last30Days,
            returning: returning,
            widening: false,
            overlap: nil,
            preview: FolderPreviewSummary(),
            backfillDone: 0,
            backfillTotal: nil,
            waiting: 0,
            deliveredTotal: 0,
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

    private func makeSnapshot(
        folder: FolderSummary,
        folderPhotosCapabilityListed: Bool? = true,
        paired: Bool = true
    ) -> FoldersSnapshot {
        FoldersSnapshot(
            folders: [folder],
            state: folder.state,
            paired: paired,
            folderPhotosCapabilityListed: folderPhotosCapabilityListed
        )
    }

    @Test func hiddenWhenCapabilityAbsentOrFalse() {
        let folder = makeFolder()
        let nilCap = FolderPhotoSectionPresentation(folder: folder, snapshot: makeSnapshot(folder: folder, folderPhotosCapabilityListed: nil))
        let falseCap = FolderPhotoSectionPresentation(folder: folder, snapshot: makeSnapshot(folder: folder, folderPhotosCapabilityListed: false))
        #expect(!nilCap.isVisible)
        #expect(!falseCap.isVisible)
        #expect(falseCap.journalAction == .none)
    }

    @Test func hiddenWhenPhotosKindOffOrFolderOff() {
        var noPhotos = FolderKinds.allOn
        noPhotos.photos = false
        let disabledKind = makeFolder(kinds: noPhotos)
        #expect(!FolderPhotoSectionPresentation(folder: disabledKind, snapshot: makeSnapshot(folder: disabledKind)).isVisible)

        let offFolder = makeFolder(mode: .off)
        #expect(!FolderPhotoSectionPresentation(folder: offFolder, snapshot: makeSnapshot(folder: offFolder)).isVisible)
    }

    @Test func newFolderSetupShowsIntroAndControlsWithoutOptInOrHistoryCTA() {
        let folder = makeFolder(mode: .settingUp, returning: false, photoPathOptedIn: true)
        let presentation = FolderPhotoSectionPresentation(folder: folder, snapshot: makeSnapshot(folder: folder))
        #expect(presentation.isVisible)
        #expect(!presentation.showsOptInSwitch)
        #expect(presentation.showsSetupIntro)
        #expect(presentation.showsControls)
        #expect(!presentation.showsScanOlderAction)
        #expect(!presentation.showsStatus)
        #expect(presentation.journalAction == .none)
    }

    @Test func wideningReturningFolderNeverShowsSetupIntro() {
        let unopted = makeFolder(mode: .settingUp, returning: true, photoPathOptedIn: false)
        #expect(!FolderPhotoSectionPresentation(folder: unopted, snapshot: makeSnapshot(folder: unopted)).isVisible)

        let opted = makeFolder(mode: .settingUp, returning: true, photoPathOptedIn: true)
        let presentation = FolderPhotoSectionPresentation(folder: opted, snapshot: makeSnapshot(folder: opted))
        #expect(presentation.isVisible)
        #expect(!presentation.showsSetupIntro)
        #expect(presentation.showsControls)
    }

    @Test func existingFolderOptInOffShowsSwitchOnly() {
        let folder = makeFolder(mode: .on, photoPathOptedIn: false)
        let presentation = FolderPhotoSectionPresentation(folder: folder, snapshot: makeSnapshot(folder: folder))
        #expect(presentation.isVisible)
        #expect(presentation.showsOptInSwitch)
        #expect(!presentation.showsControls)
        #expect(!presentation.showsScanOlderAction)
        #expect(!presentation.showsStatus)
        #expect(presentation.journalAction == .none)
    }

    @Test func existingFolderFutureOnlyShowsScanOlderAndWaitingNew() {
        let status = makeStatus(
            state: "on",
            substate: "steady",
            counts: PhotoCollectionCounts(),
            historyEstimates: ["none": PhotoCollectionHistoryEstimate(covered: true)]
        )
        let folder = makeFolder(
            mode: .on,
            photoPathOptedIn: true,
            photoHistoryOptedIn: false,
            hasHeldOutPhotoHistory: true,
            olderPhotoHistoryScanned: false,
            photoStatus: status
        )
        let presentation = FolderPhotoSectionPresentation(folder: folder, snapshot: makeSnapshot(folder: folder))
        #expect(presentation.isVisible)
        #expect(presentation.showsOptInSwitch)
        #expect(presentation.showsControls)
        #expect(presentation.showsScanOlderAction)
        #expect(presentation.primaryStatus == .waitingNew)
        #expect(presentation.journalAction == .openInJournal(
            JournalWindowDestination(path: "/app/sources/folders/trip-photos", query: "device_cid=dev-mac-1")!
        ))
    }

    @Test func freshNewPhotosOnlyFolderWithOlderFilesNeverClaimsOlderPhotosScanned() {
        let status = makeStatus(
            state: "on",
            substate: "steady",
            counts: PhotoCollectionCounts(selected: 0, inJournal: 0),
            historyEstimates: [
                "none": PhotoCollectionHistoryEstimate(covered: true),
                "1y": PhotoCollectionHistoryEstimate(covered: false, days: 18, deltaDays: 18, deltaPhotos: 42, deltaSegments: 18, deltaThoughts: 42, photos: 42, segments: 18, thoughts: 42),
            ]
        )
        let folder = makeFolder(
            mode: .on,
            photoPathOptedIn: true,
            photoHistoryOptedIn: false,
            hasHeldOutPhotoHistory: false,
            olderPhotoHistoryScanned: false,
            photoStatus: status
        )
        let presentation = FolderPhotoSectionPresentation(folder: folder, snapshot: makeSnapshot(folder: folder))
        #expect(presentation.isVisible)
        #expect(!presentation.showsScanOlderAction)
        #expect(presentation.primaryStatus == .waitingNew)
        #expect(presentation.primaryStatus != .olderScanned)
        #expect(presentation.journalAction == .openInJournal(
            JournalWindowDestination(path: "/app/sources/folders/trip-photos", query: "device_cid=dev-mac-1")!
        ))
    }

    @Test func olderPhotoScanFlowAndCancelledJournalRangeChoicePreserveTruth() {
        let scanningStatus = makeStatus(state: "setting_up", substate: "scanning")
        let scanningFolder = makeFolder(
            mode: .on,
            photoPathOptedIn: true,
            photoHistoryOptedIn: false,
            hasHeldOutPhotoHistory: false,
            olderPhotoHistoryScanned: true,
            photoStatus: scanningStatus
        )
        let duringScan = FolderPhotoSectionPresentation(folder: scanningFolder, snapshot: makeSnapshot(folder: scanningFolder))
        #expect(duringScan.primaryStatus == .scanning)
        #expect(!duringScan.showsScanOlderAction)
        #expect(duringScan.journalAction == .none)

        // After scan finishes (and equally if the owner opens journal review and cancels without committing):
        let postScanStatus = makeStatus(
            state: "on",
            substate: "steady",
            counts: PhotoCollectionCounts(selected: 0, inJournal: 0),
            historyEstimates: [
                "none": PhotoCollectionHistoryEstimate(covered: true),
                "1y": PhotoCollectionHistoryEstimate(covered: false, days: 22, deltaDays: 22, deltaPhotos: 65, deltaSegments: 22, deltaThoughts: 65, photos: 65, segments: 22, thoughts: 65),
            ]
        )
        let postScanFolder = makeFolder(
            mode: .on,
            photoPathOptedIn: true,
            photoHistoryOptedIn: false,
            hasHeldOutPhotoHistory: false,
            olderPhotoHistoryScanned: true,
            photoStatus: postScanStatus
        )
        let postScan = FolderPhotoSectionPresentation(folder: postScanFolder, snapshot: makeSnapshot(folder: postScanFolder))
        #expect(postScan.primaryStatus == .olderScanned)
        #expect(postScan.journalAction == .chooseOlder(
            prominent: true,
            destination: JournalWindowDestination(path: "/app/sources/folders/trip-photos", query: "device_cid=dev-mac-1&action=history")!
        ))

        // If a new post-opt-in photo lands while older history stays unchosen, active counts stay on top.
        let withNewArrivalStatus = makeStatus(
            state: "on",
            substate: "steady",
            counts: PhotoCollectionCounts(selected: 1, inJournal: 1),
            historyEstimates: [
                "none": PhotoCollectionHistoryEstimate(covered: true),
                "1y": PhotoCollectionHistoryEstimate(covered: false, days: 22, deltaDays: 22, deltaPhotos: 65, deltaSegments: 22, deltaThoughts: 65, photos: 66, segments: 23, thoughts: 66),
            ]
        )
        let withNewArrival = makeFolder(
            mode: .on,
            photoPathOptedIn: true,
            photoHistoryOptedIn: false,
            hasHeldOutPhotoHistory: false,
            olderPhotoHistoryScanned: true,
            photoStatus: withNewArrivalStatus
        )
        let arrivalPres = FolderPhotoSectionPresentation(folder: withNewArrival, snapshot: makeSnapshot(folder: withNewArrival))
        #expect(arrivalPres.primaryStatus == .counts(inJournal: 1, selected: 1))
        #expect(arrivalPres.journalAction == .chooseOlder(
            prominent: false,
            destination: JournalWindowDestination(path: "/app/sources/folders/trip-photos", query: "device_cid=dev-mac-1&action=history")!
        ))
    }

    @Test func chooseStateAndRichSteadyStatusAndFallbackDestination() {
        let chooseStatus = makeStatus(state: "setting_up", substate: "choose", upgradeState: .pendingChoice)
        let chooseFolder = makeFolder(mode: .on, photoPathOptedIn: true, photoStatus: chooseStatus)
        let choosePres = FolderPhotoSectionPresentation(folder: chooseFolder, snapshot: makeSnapshot(folder: chooseFolder))
        #expect(choosePres.primaryStatus == .choose)
        #expect(choosePres.journalAction == .chooseInitial(
            JournalWindowDestination(path: "/app/sources/folders/trip-photos", query: "device_cid=dev-mac-1&action=history")!
        ))

        let richStatus = makeStatus(
            deviceCID: nil,
            state: "on",
            substate: "bringing_in",
            counts: PhotoCollectionCounts(
                selected: 24,
                inJournal: 18,
                waitingOnDevice: 4,
                unavailable: 2,
                undated: 3,
                selectedOriginals: 6
            ),
            recognizedExport: PhotoRecognizedExportHint(kind: "google_takeout", marker: "Takeout/Google Photos")
        )
        let richFolder = makeFolder(
            mode: .on,
            photoPathOptedIn: true,
            photoHistoryOptedIn: true,
            interpretation: .personalPhotoCollection,
            keepOriginals: true,
            photoStatus: richStatus
        )
        let richPres = FolderPhotoSectionPresentation(folder: richFolder, snapshot: makeSnapshot(folder: richFolder))
        #expect(richPres.primaryStatus == .counts(inJournal: 18, selected: 24))
        #expect(richPres.waitingOnDevice == 4)
        #expect(richPres.unavailable == 2)
        #expect(richPres.selectedOriginals == 6)
        #expect(richPres.undated == 3)
        #expect(richPres.exportNotice == .googleTakeout)
        #expect(richPres.journalAction == .openInJournal(JournalWindowDestination(path: "/app/sources/")!))

        let unpaired = FolderPhotoSectionPresentation(folder: richFolder, snapshot: makeSnapshot(folder: richFolder, paired: false))
        #expect(unpaired.journalAction == .none)
    }
}
