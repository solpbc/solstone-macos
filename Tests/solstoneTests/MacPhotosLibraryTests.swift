// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import os
import SolstonePhotosCore
import Testing
@testable import solstone

private final class StubPhotosMedia: PhotosLibraryMediaAccess, @unchecked Sendable {
    var accessValue: PhotosAccessState = .full
    var availabilityValue: PhotosLibraryAvailabilityState = .available
    var exportResult: PhotosCopyExportResult = .missingOnDevice
    var changesResult: PhotosMetadataChanges = .delta(addedOrUpdated: [], removedIDs: [], token: nil)
    var catalogValue: [PhotosSmartAlbumEntry] = [
        PhotosSmartAlbumEntry(id: "recents-lib-a/L0/040", subtype: 209, title: "Recents", count: 0),
    ]
    var currentTokenValue: Data? = Data([1, 2, 3])
    var scanTokenValue: Data? = Data([1, 2, 3])
    var scanRows: [PhotosScanAssetRow] = []
    var scanCount = 0
    var availabilityListener: (@Sendable (PhotosLibraryAvailabilityState) -> Void)?

    func photosAccess() -> PhotosAccessState { accessValue }
    func requestPhotosAccess() async -> PhotosAccessState { accessValue }
    func setPhotosLibraryObserving(_ on: Bool) {}
    func addPhotosLibraryOnChange(_ listener: @escaping @Sendable () -> Void) {}
    func libraryAvailability() -> PhotosLibraryAvailabilityState { availabilityValue }
    func addPhotosLibraryAvailabilityOnChange(_ listener: @escaping @Sendable (PhotosLibraryAvailabilityState) -> Void) {
        availabilityListener = listener
    }

    func fetchSmartAlbumCatalog() async throws -> [PhotosSmartAlbumEntry] {
        catalogValue
    }

    func scanAllVisibleMetadata(
        batchSize: Int,
        onBatch: @escaping @Sendable (Int, [PhotosScanAssetRow], Int) async throws -> Void
    ) async throws -> PhotosFullScanSummary {
        scanCount += 1
        if !scanRows.isEmpty {
            try await onBatch(0, scanRows, scanRows.count)
        }
        return PhotosFullScanSummary(totalItems: scanRows.count, earliestItemAt: nil, changeToken: scanTokenValue)
    }

    func fetchMetadataChanges(since token: Data?) async -> PhotosMetadataChanges { changesResult }
    func currentPhotosChangeToken() async -> Data? { currentTokenValue }

    func exportPhotoCopy(
        localIdentifier: String,
        cloudID: String?,
        maxEdge: Int,
        allowNetwork: Bool
    ) async -> PhotosCopyExportResult {
        exportResult
    }
}

private final class StubPhotosTransport: PhotosLibraryTransport, @unchecked Sendable {
    var capabilityResult: Bool? = false
    var dashboardResult: PhotosDashboardFetchResult = .failed
    var scanStartCount = 0
    var pauseCount = 0
    var resumeCount = 0
    var postedStatuses: [PhotosCopyUploadPayload] = []

    func checkCapability() async -> Bool? { capabilityResult }
    func postScanStart(_ payload: PhotosScanStartPayload) async throws { scanStartCount += 1 }
    func postScanBatch(_ payload: PhotosScanBatchPayload) async throws {}
    func postScanFinish(_ payload: PhotosScanFinishPayload) async throws {}
    func postScanChanges(_ payload: PhotosScanChangesPayload) async throws {}
    func postStatus(_ payload: PhotosDeviceStatusPayload) async throws {}
    func fetchWanted(limit: Int) async throws -> PhotosWantedResponse {
        PhotosWantedResponse(paused: false, range: nil, wanted: [], remaining: 0)
    }
    func postCopy(_ payload: PhotosCopyUploadPayload) async throws -> PhotosCopyReceipt {
        postedStatuses.append(payload)
        return .received
    }
    func fetchDashboardState() async -> PhotosJournalDashboardSummary? {
        guard case .ok(let summary) = dashboardResult else { return nil }
        return summary
    }
    func fetchDashboardStateResult() async -> PhotosDashboardFetchResult { dashboardResult }
    func postPause() async throws {
        pauseCount += 1
        dashboardResult = .ok(PhotosJournalDashboardSummary(
            state: "paused",
            substate: "",
            attentionReason: nil,
            choice: .init(range: "last_90_days", canWiden: true),
            progress: .init(chosenTotal: 0, arrived: 0, inJournal: 0, waitingOnPhone: 0),
            scan: .init(itemsChecked: 0, itemsTotal: 0, paused: false)
        ))
    }
    func postResume() async throws {
        resumeCount += 1
        dashboardResult = .ok(PhotosJournalDashboardSummary(
            state: "on",
            substate: "up_to_date",
            attentionReason: nil,
            choice: .init(range: "last_90_days", canWiden: true),
            progress: .init(chosenTotal: 0, arrived: 0, inJournal: 0, waitingOnPhone: 0),
            scan: .init(itemsChecked: 0, itemsTotal: 0, paused: false)
        ))
    }
}

private final class PackageFlagFolderReader: FolderSystemReading, @unchecked Sendable {
    var packagePaths: Set<String> = []
    func homePath() -> String { "/tmp" }
    func checkFolderAccess(path: String) -> FolderWalkResult.RootStatus { .ok }
    func isThirdPartyStoragePath(_ path: String) -> Bool { false }
    func isPackageDirectory(_ path: String) -> Bool {
        if packagePaths.contains(path) { return true }
        return URL(fileURLWithPath: path, isDirectory: true).pathComponents.contains {
            FolderPhotoMetadataConstants.isPhotoLibraryPackageDirectory($0)
        }
    }
    func walk(rootPath: String, bookmark: Data?) -> FolderWalkResult {
        FolderWalkResult()
    }
    func readMetadata(path: String, canonicalRoot: String, isImage: Bool) -> (isScreenshot: Bool, platform: FolderPlatformMetadata?) {
        (false, nil)
    }
    func readAndHash(path: String, canonicalRoot: String, expectedDevice: UInt64?, expectedInode: UInt64?, maxInlineBytes: Int?) -> FolderFileReadResult? {
        nil
    }
    func stageFile(sourcePath: String, canonicalRoot: String, destinationURL: URL, expectedSHA256: String?, imageConversion: FolderImageConversion, maxImagePixels: Int64, maxBytes: Int64) -> FolderStagedFileResult {
        .missing
    }
}

struct MacPhotosLibraryTests {
    private static func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mac-photos-tests-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func summary(
        state: String,
        substate: String = "",
        attentionReason: String? = nil,
        range: String? = "last_90_days",
        canWiden: Bool = true,
        chosenTotal: Int = 0,
        arrived: Int = 0,
        waitingOnPhone: Int = 0,
        transferred: Int? = nil,
        pendingAnalysis: Int? = nil
    ) -> PhotosJournalDashboardSummary {
        PhotosJournalDashboardSummary(
            state: state,
            substate: substate,
            attentionReason: attentionReason,
            choice: .init(range: range, canWiden: canWiden),
            progress: .init(
                chosenTotal: chosenTotal,
                arrived: arrived,
                inJournal: arrived,
                waitingOnPhone: waitingOnPhone,
                transferred: transferred,
                pendingAnalysis: pendingAnalysis
            ),
            scan: .init(itemsChecked: 0, itemsTotal: 0, paused: false)
        )
    }

    @Test func deckSourceOrderGlyphAndNoOS27Gate() {
        #expect(DeckSource.allCases == [.audio, .screen, .terminal, .browsers, .obsidian, .screenshots, .photos, .folders])
        #expect(DeckSource.available.contains(.photos))
        #expect(DeckSource.photos.systemImage == "photo.on.rectangle.angled")
        #expect(DeckSource.photos.label == "photos")
        #expect(!DeckSource.photos.isHighTouch)
        #expect(DeckSource.photos.visitedTabName == "sources")
    }

    private static func makeDoc(
        enabled: Bool = false,
        everEnabled: Bool = false,
        scanComplete: Bool = false,
        lastChangeCheckAt: Date? = nil
    ) -> PhotosLibraryDocument {
        var doc = PhotosLibraryDocument()
        doc.enabled = enabled
        doc.everEnabled = everEnabled
        doc.scanComplete = scanComplete
        doc.lastChangeCheckAt = lastChangeCheckAt
        return doc
    }

    @Test func settingUpPromotesOutOfQuietFoldAlongsideNeedsAttention() {
        let doc = Self.makeDoc(enabled: true, everEnabled: true, scanComplete: true)
        let settingUpSnap = MacPhotosSnapshot.resolve(
            paired: true,
            access: .full,
            capability: .listed,
            availability: .available,
            document: doc,
            isScanning: false,
            isSyncingCopies: false,
            scanChecked: 120,
            scanTotal: 120,
            journal: Self.summary(state: "setting_up", substate: "choose", range: nil),
            lastPromptResult: nil,
            ownerPaused: false
        )
        #expect(settingUpSnap.state == .settingUp)
        #expect(settingUpSnap.subline == MacPhotosCopy.tileChoose)
        #expect(settingUpSnap.action == .choosePhotosInJournal)

        var inputs = DeckInputs()
        inputs.paired = true
        inputs.microphoneOn = true
        inputs.microphoneAccess = .granted
        inputs.microphoneLive = .on
        inputs.screenOn = true
        inputs.screenAccess = .granted
        inputs.screenLive = .on
        inputs.terminalOn = true
        inputs.terminalState = .running
        inputs.browsersOn = false
        inputs.obsidianState = .on
        var shot = ScreenshotSnapshot.notSetUp
        shot.state = .on
        shot.switchOn = true
        shot.configuredForDeclaration = true
        inputs.screenshot = shot
        inputs.photos = settingUpSnap

        let layout = deriveHomeDeckLayout(tiles: deriveDeck(inputs, sources: DeckSource.allCases))
        #expect(layout.visibleTiles.map(\.source).contains(.photos))
        #expect(!layout.quietTiles.map(\.source).contains(.photos))
        #expect(layout.quietTiles.map(\.source) == [.terminal, .obsidian, .screenshots])
    }

    @Test func stateMapAndStrictFiveRowMenuBarAttentionRule() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let enUS = Locale(identifier: "en_US")
        let empty = PhotosLibraryDocument()
        let activeDoc = Self.makeDoc(
            enabled: true, everEnabled: true, scanComplete: true, lastChangeCheckAt: now
        )
        let steadyJournal = Self.summary(state: "on", substate: "up_to_date", canWiden: true)

        func hasMenuDot(_ snap: MacPhotosSnapshot) -> Bool {
            var inputs = DeckInputs()
            inputs.paired = true
            inputs.photos = snap
            let rows = shellMenuRows(
                tiles: deriveDeck(inputs, sources: DeckSource.allCases),
                pill: deriveJournalPill(JournalPillInputs()),
                pausedLine: nil,
                canPause: false,
                canResume: false,
                hasJournal: true,
                canOpenJournal: true
            )
            return rows.contains(.attention(.photos))
        }

        // Non-attention rows (must NEVER dot menu bar):
        let unpaired = MacPhotosSnapshot.resolve(
            paired: false, access: .notDetermined, capability: .unknown, availability: .available,
            document: empty, isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
            journal: nil, lastPromptResult: nil, ownerPaused: false, locale: enUS, now: now
        )
        #expect(unpaired.state == .readyToSetUp && unpaired.reason == MacPhotosCopy.unpairedReason && unpaired.action == nil)
        #expect(unpaired.lastCheckedAt == nil)
        #expect(!hasMenuDot(unpaired))

        let oldJournal = MacPhotosSnapshot.resolve(
            paired: true, access: .notDetermined, capability: .notListed, availability: .available,
            document: empty, isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
            journal: nil, lastPromptResult: nil, ownerPaused: false, locale: enUS, now: now
        )
        #expect(oldJournal.state == .readyToSetUp && oldJournal.reason == MacPhotosCopy.waitingForJournalUpdate && oldJournal.action == nil)
        #expect(!hasMenuDot(oldJournal))

        let fresh = MacPhotosSnapshot.resolve(
            paired: true, access: .notDetermined, capability: .listed, availability: .available,
            document: empty, isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
            journal: nil, lastPromptResult: nil, ownerPaused: false, locale: enUS, now: now
        )
        #expect(fresh.state == .readyToSetUp && fresh.action == .turnOnPhotos && fresh.actionHint == MacPhotosCopy.turnOnHint)
        #expect(!hasMenuDot(fresh))

        let alreadyAllowed = MacPhotosSnapshot.resolve(
            paired: true, access: .full, capability: .listed, availability: .available,
            document: empty, isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
            journal: nil, lastPromptResult: nil, ownerPaused: false, locale: enUS, now: now
        )
        #expect(alreadyAllowed.state == .readyToSetUp && alreadyAllowed.reason == MacPhotosCopy.alreadyGranted && alreadyAllowed.action == .scanPhotosLibrary && alreadyAllowed.actionHint == MacPhotosCopy.scanYourLibraryHint)
        #expect(!hasMenuDot(alreadyAllowed))

        // .limited collapses cleanly to .denied both before and after turning on.
        for access: PhotosAccessState in [.denied, .limited] {
            let declined = MacPhotosSnapshot.resolve(
                paired: true, access: access, capability: .listed, availability: .available,
                document: empty, isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
                journal: nil, lastPromptResult: nil, ownerPaused: false, locale: enUS, now: now
            )
            #expect(declined.state == .readyToSetUp && declined.reason == MacPhotosCopy.declinedAtPrompt && declined.action == .openPhotosSettings)
            #expect(!hasMenuDot(declined))
        }

        let restrictedBefore = MacPhotosSnapshot.resolve(
            paired: true, access: .restricted, capability: .listed, availability: .available,
            document: empty, isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
            journal: nil, lastPromptResult: nil, ownerPaused: false, locale: enUS, now: now
        )
        #expect(restrictedBefore.state == .readyToSetUp && restrictedBefore.reason == MacPhotosCopy.restricted && restrictedBefore.action == nil)
        #expect(!hasMenuDot(restrictedBefore))

        let scanning = MacPhotosSnapshot.resolve(
            paired: true, access: .full, capability: .listed, availability: .available,
            document: Self.makeDoc(enabled: true, everEnabled: true, scanComplete: false),
            isScanning: true, isSyncingCopies: false, scanChecked: 250, scanTotal: 1_200,
            journal: nil, lastPromptResult: nil, ownerPaused: false, locale: enUS, now: now
        )
        #expect(scanning.state == .settingUp && scanning.subline == MacPhotosCopy.tileScanning && scanning.action == nil)
        #expect(scanning.reason == "scanning 250 of 1,200 items… details only, no photos brought in yet.")
        #expect(!hasMenuDot(scanning))

        let bringingInTransferred = MacPhotosSnapshot.resolve(
            paired: true, access: .full, capability: .listed, availability: .available,
            document: activeDoc, isScanning: false, isSyncingCopies: true, scanChecked: 0, scanTotal: 0,
            journal: Self.summary(state: "on", substate: "bringing_in", chosenTotal: 50, arrived: 10, waitingOnPhone: 30, transferred: 20, pendingAnalysis: 10),
            lastPromptResult: nil, ownerPaused: false, locale: enUS, now: now
        )
        #expect(bringingInTransferred.state == .on)
        #expect(bringingInTransferred.subline == "20 of 50 checked")
        #expect(bringingInTransferred.reason == "20 of 50 photos checked")
        #expect(bringingInTransferred.action == .openPhotosInJournal)
        #expect(bringingInTransferred.switchOn == true)
        #expect(!hasMenuDot(bringingInTransferred))

        let steadyWiden = MacPhotosSnapshot.resolve(
            paired: true, access: .full, capability: .listed, availability: .available,
            document: activeDoc, isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
            journal: steadyJournal, lastPromptResult: nil, ownerPaused: false, locale: enUS, now: now
        )
        #expect(steadyWiden.state == .on && steadyWiden.subline == MacPhotosCopy.tileSteady && steadyWiden.reason == MacPhotosCopy.steadyCanWiden && steadyWiden.action == .openPhotosInJournal && steadyWiden.lastCheckedAt == now)
        #expect(!hasMenuDot(steadyWiden))

        let steadyAll = MacPhotosSnapshot.resolve(
            paired: true, access: .full, capability: .listed, availability: .available,
            document: activeDoc, isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
            journal: Self.summary(state: "on", substate: "up_to_date", canWiden: false),
            lastPromptResult: nil, ownerPaused: false, locale: enUS, now: now
        )
        #expect(steadyAll.reason == MacPhotosCopy.steadyAll)

        // Retrying check failure stays `on` with NO check now action and NO menu dot.
        var retryingDoc = activeDoc
        retryingDoc.discoveryError = "http_503"
        retryingDoc.discoveryFailureCount = 1
        retryingDoc.discoveryErrorSince = now
        let retrying = MacPhotosSnapshot.resolve(
            paired: true, access: .full, capability: .listed, availability: .available,
            document: retryingDoc, isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
            journal: steadyJournal, lastPromptResult: nil, ownerPaused: false, locale: enUS, now: now
        )
        #expect(retrying.state == .on && retrying.subline == MacPhotosCopy.checkRetryingTile && retrying.reason == MacPhotosCopy.checkRetryingLine && retrying.action == nil)
        #expect(!hasMenuDot(retrying))

        // macOS edge states: calm `on` or silent `setting up`, NEVER menu dot!
        let driveOffline = MacPhotosSnapshot.resolve(
            paired: true, access: .full, capability: .listed, availability: .volumeOffline,
            document: activeDoc, isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
            journal: steadyJournal, lastPromptResult: nil, ownerPaused: false, locale: enUS, now: now
        )
        #expect(driveOffline.state == .on && driveOffline.subline == MacPhotosCopy.driveOfflineTile && driveOffline.reason == MacPhotosCopy.driveOfflineReason && driveOffline.action == nil)
        #expect(!hasMenuDot(driveOffline))

        for avail: PhotosLibraryAvailabilityState in [.relinquishingBundle, .inFileProviderSyncRoot, .unavailable(code: 9999)] {
            let unavail = MacPhotosSnapshot.resolve(
                paired: true, access: .full, capability: .listed, availability: avail,
                document: activeDoc, isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
                journal: steadyJournal, lastPromptResult: nil, ownerPaused: false, locale: enUS, now: now
            )
            #expect(unavail.state == .on && unavail.subline == MacPhotosCopy.libraryUnavailableTile && unavail.reason == MacPhotosCopy.libraryUnavailableReason && unavail.action == nil)
            #expect(!hasMenuDot(unavail))
        }

        let switching = MacPhotosSnapshot.resolve(
            paired: true, access: .full, capability: .listed, availability: .switchingSystemLibrary,
            document: activeDoc, isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
            journal: steadyJournal, lastPromptResult: nil, ownerPaused: false, locale: enUS, now: now
        )
        #expect(switching.state == .settingUp && switching.subline == MacPhotosCopy.tileScanning && switching.action == nil)
        #expect(!hasMenuDot(switching))

        // Whole-computer pause preserves subline, omits reason/action, no menu dot.
        let macPaused = MacPhotosSnapshot.resolve(
            paired: true, access: .full, capability: .listed, availability: .available,
            document: activeDoc, isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
            journal: steadyJournal, lastPromptResult: nil, ownerPaused: true, locale: enUS, now: now
        )
        #expect(macPaused.state == .paused && macPaused.subline == MacPhotosCopy.tileSteady && macPaused.reason == nil && macPaused.action == nil && macPaused.pausedForMac)
        #expect(!hasMenuDot(macPaused))

        // Source pause (journal-wide) shows MP6 + resume.
        var pausedDoc = activeDoc
        pausedDoc.paused = true
        let sourcePaused = MacPhotosSnapshot.resolve(
            paired: true, access: .full, capability: .listed, availability: .available,
            document: pausedDoc, isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
            journal: Self.summary(state: "paused"), lastPromptResult: nil, ownerPaused: false, locale: enUS, now: now
        )
        #expect(sourcePaused.state == .paused && sourcePaused.subline == MacPhotosCopy.tilePaused && sourcePaused.action == .resumePhotos && sourcePaused.switchOn == false)
        #expect(!hasMenuDot(sourcePaused))

        // Off in journal shows MP10 + scan when access stays full, turnOn otherwise.
        let offFull = MacPhotosSnapshot.resolve(
            paired: true, access: .full, capability: .listed, availability: .available,
            document: activeDoc, isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
            journal: Self.summary(state: "off", range: nil), lastPromptResult: nil, ownerPaused: false, locale: enUS, now: now
        )
        #expect(offFull.state == .off && offFull.reason == MacPhotosCopy.offLine && offFull.action == .scanPhotosLibrary)
        #expect(!hasMenuDot(offFull))

        // Exactly the FIVE needs-attention rows (each MUST dot menu bar):
        var checkFailDoc = activeDoc
        checkFailDoc.discoveryError = "http_503"
        checkFailDoc.discoveryFailureCount = 3
        checkFailDoc.discoveryErrorSince = now
        let checkFail = MacPhotosSnapshot.resolve(
            paired: true, access: .full, capability: .listed, availability: .available,
            document: checkFailDoc, isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
            journal: steadyJournal, lastPromptResult: nil, ownerPaused: false, locale: enUS, now: now
        )
        #expect(checkFail.state == .needsAttention && checkFail.subline == MacPhotosCopy.checkFailedTile && checkFail.reason == MacPhotosCopy.checkFailedReason && checkFail.action == .checkPhotosNow)
        #expect(hasMenuDot(checkFail))

        var scanFailDoc = Self.makeDoc(enabled: true, everEnabled: true, scanComplete: false)
        scanFailDoc.discoveryError = "timeout"
        scanFailDoc.discoveryFailureCount = 3
        let scanFail = MacPhotosSnapshot.resolve(
            paired: true, access: .full, capability: .listed, availability: .available,
            document: scanFailDoc, isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
            journal: nil, lastPromptResult: nil, ownerPaused: false, locale: enUS, now: now
        )
        #expect(scanFail.state == .needsAttention && scanFail.subline == MacPhotosCopy.scanFailedTile && scanFail.reason == MacPhotosCopy.scanFailedReason && scanFail.action == .checkPhotosNow)
        #expect(hasMenuDot(scanFail))

        let album422 = MacPhotosSnapshot.resolve(
            paired: true, access: .full, capability: .listed, availability: .available,
            document: activeDoc, isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
            journal: Self.summary(state: "needs_attention", substate: "album_contract_error", attentionReason: "smart_album_contract_failed"),
            lastPromptResult: nil, ownerPaused: false, locale: enUS, now: now
        )
        #expect(album422.state == .needsAttention && album422.subline == MacPhotosCopy.albumCheckTile && album422.reason == MacPhotosCopy.albumCheckReason && album422.action == .checkPhotosUpdates)
        #expect(hasMenuDot(album422))

        for access: PhotosAccessState in [.denied, .limited] {
            let revoked = MacPhotosSnapshot.resolve(
                paired: true, access: access, capability: .listed, availability: .available,
                document: activeDoc, isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
                journal: steadyJournal, lastPromptResult: nil, ownerPaused: false, locale: enUS, now: now
            )
            #expect(revoked.state == .needsAttention && revoked.subline == MacPhotosCopy.accessOffTile && revoked.reason == MacPhotosCopy.accessOffLater && revoked.action == .openPhotosSettings)
            #expect(hasMenuDot(revoked))
        }

        let restrictedAfter = MacPhotosSnapshot.resolve(
            paired: true, access: .restricted, capability: .listed, availability: .available,
            document: activeDoc, isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
            journal: steadyJournal, lastPromptResult: nil, ownerPaused: false, locale: enUS, now: now
        )
        #expect(restrictedAfter.state == .needsAttention && restrictedAfter.subline == MacPhotosCopy.restrictedTile && restrictedAfter.reason == MacPhotosCopy.restricted && restrictedAfter.action == nil)
        #expect(hasMenuDot(restrictedAfter))
    }

    private static let stubTokenValidator: @Sendable (Data) -> Bool = { data in
        !data.isEmpty && data != Data("null-token".utf8)
    }

    @Test func librarySwitchGuard3143SuppressesGoneAndPersistsAcrossRestart() async throws {
        let dir = try Self.makeTempDir("switch3143")
        defer { try? FileManager.default.removeItem(at: dir) }

        let stub = StubPhotosMedia()
        stub.exportResult = .missingOnDevice
        let adapter1 = MacPhotosMediaAdapter(inner: stub, stateDirectory: dir, tokenValidator: Self.stubTokenValidator)
        #expect(!adapter1.isSwitchGuardActive)
        #expect(await adapter1.exportPhotoCopy(localIdentifier: "old-1", cloudID: nil, maxEdge: 512, allowNetwork: false) == .missingOnDevice)

        adapter1.armLibrarySwitchGuard()
        // Re-instantiate to verify persistence across relaunch.
        let adapter2 = MacPhotosMediaAdapter(inner: stub, stateDirectory: dir, tokenValidator: Self.stubTokenValidator)
        #expect(adapter2.isSwitchGuardActive)
        #expect(await adapter2.exportPhotoCopy(localIdentifier: "old-1", cloudID: nil, maxEdge: 512, allowNetwork: false) == .failed)
        let changes = await adapter2.fetchMetadataChanges(since: Data([9]))
        #expect(changes == .expired(reason: "library_switched"))

        adapter2.clearLibrarySwitchGuard()
        let adapter3 = MacPhotosMediaAdapter(inner: stub, stateDirectory: dir, tokenValidator: Self.stubTokenValidator)
        #expect(!adapter3.isSwitchGuardActive)
        #expect(await adapter3.exportPhotoCopy(localIdentifier: "old-1", cloudID: nil, maxEdge: 512, allowNetwork: false) == .missingOnDevice)
    }

    @Test @MainActor func oldJournalLackingPhotosLibraryMacNeverCallsScanStart() async throws {
        let dir = try Self.makeTempDir("oldjournal")
        defer { try? FileManager.default.removeItem(at: dir) }

        let stub = StubPhotosMedia()
        let adapter = MacPhotosMediaAdapter(inner: stub, stateDirectory: dir, tokenValidator: Self.stubTokenValidator)
        let store = PhotosLibraryStore(fileURL: dir.appendingPathComponent("state.json"))
        let transport = StubPhotosTransport()
        transport.capabilityResult = false

        let engine = PhotosLibraryEngine(
            media: adapter,
            store: store,
            transport: transport,
            deviceKind: "mac"
        )
        let source = MacPhotosLibrarySource(
            engine: engine,
            media: adapter,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            runsLoop: false
        )
        await source.tick()
        await source.turnOnOrScan()
        #expect(transport.scanStartCount == 0)
        #expect(source.snapshot.state == .readyToSetUp)
        #expect(source.snapshot.reason == MacPhotosCopy.waitingForJournalUpdate)
    }

    @Test @MainActor func wholeComputerPauseDoesNotPauseJournalWhileTileSwitchDoes() async throws {
        let dir = try Self.makeTempDir("pause")
        defer { try? FileManager.default.removeItem(at: dir) }

        let stub = StubPhotosMedia()
        let adapter = MacPhotosMediaAdapter(inner: stub, stateDirectory: dir, tokenValidator: Self.stubTokenValidator)
        let store = PhotosLibraryStore(fileURL: dir.appendingPathComponent("state.json"))
        store.document.enabled = true
        store.document.everEnabled = true
        store.document.scanComplete = true
        let transport = StubPhotosTransport()
        transport.capabilityResult = true
        transport.dashboardResult = .ok(Self.summary(state: "on", substate: "up_to_date"))

        var macPaused = false
        let engine = PhotosLibraryEngine(media: adapter, store: store, transport: transport, deviceKind: "mac")
        let source = MacPhotosLibrarySource(
            engine: engine,
            media: adapter,
            ownerPaused: { macPaused },
            paired: { true },
            syncPaused: { false },
            runsLoop: false
        )
        await source.tick()
        #expect(source.snapshot.state == .on)

        macPaused = true
        await source.tick()
        #expect(source.snapshot.state == .paused)
        #expect(source.snapshot.pausedForMac)
        #expect(transport.pauseCount == 0)

        macPaused = false
        await source.setTile(on: false)
        #expect(transport.pauseCount == 1)
        await source.setTile(on: true)
        #expect(transport.resumeCount == 1)
    }

    @Test func sourceTotalsPhotosCounterDeduplicatesAndUpgradesLegacyJSON() throws {
        let dir = try Self.makeTempDir("totals")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fixed = Date(timeIntervalSince1970: 1_800_000_000)
        let clock = SourceTotals.Clock(now: fixed, timeZone: TimeZone(secondsFromGMT: 0)!)
        let totals = SourceTotals(directory: dir, clock: clock)
        #expect(totals.applyPhoto(assetID: "asset-1", at: fixed) == .applied)
        #expect(totals.applyPhoto(assetID: "asset-1", at: fixed) == .unchanged)
        #expect(totals.applyPhoto(assetID: "asset-2", at: fixed) == .applied)

        let reloaded = SourceTotals(directory: dir, clock: clock)
        #expect(reloaded.view()?.photosTotal == 2)
        #expect(totalWords(1, unit: .photos) == "1 photo")
        #expect(totalWords(1_480, unit: .photos) == "1,480 photos")
    }

    @Test func folderSourceBlocksPhotosLibraryAndPackageRoots() async throws {
        let dir = try Self.makeTempDir("folder-pkg")
        defer { try? FileManager.default.removeItem(at: dir) }

        let reader = PackageFlagFolderReader()
        reader.packagePaths.insert("/tmp/CustomBundle.bundle")
        let engine = FolderSourceEngine(directory: dir, reader: reader)
        let ctx = FolderSourceEngine.OverlapContext()

        let libOutcome = await engine.checkAndAddFolder(
            rawPath: "/tmp/Photos Library.photoslibrary",
            overlapContext: ctx
        )
        #expect(libOutcome == .refusedLocal)

        let subOutcome = await engine.checkAndAddFolder(
            rawPath: "/tmp/Photos Library.photoslibrary/originals",
            overlapContext: ctx
        )
        #expect(subOutcome == .refusedLocal)

        let pkgOutcome = await engine.checkAndAddFolder(
            rawPath: "/tmp/CustomBundle.bundle",
            overlapContext: ctx
        )
        #expect(pkgOutcome == .refusedLocal)

        let okOutcome = await engine.checkAndAddFolder(
            rawPath: "/tmp/RegularPhotosFolder",
            overlapContext: ctx
        )
        guard case .added(let id) = okOutcome else {
            Issue.record("expected normal folder to be added, got \(okOutcome)")
            return
        }
        let repointRefused = await engine.repointFolder(
            id: id,
            newPath: "/tmp/Another.photoslibrary"
        )
        #expect(!repointRefused)
    }

    @Test func preUpgradePackageRootRetiresLocallyWithoutEmittingOrDeliveringFiles() async throws {
        let dir = try Self.makeTempDir("preupgrade-pkg")
        defer { try? FileManager.default.removeItem(at: dir) }

        let libRoot = dir.appendingPathComponent("Test.photoslibrary", isDirectory: true)
        let originals = libRoot.appendingPathComponent("originals", isDirectory: true)
        try FileManager.default.createDirectory(at: originals, withIntermediateDirectories: true)
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: originals.appendingPathComponent("IMG_0001.jpg"))

        let rtfdSub = dir.appendingPathComponent("Notes.rtfd/sub", isDirectory: true)
        try FileManager.default.createDirectory(at: rtfdSub, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: rtfdSub.appendingPathComponent("note.txt"))

        let realReader = FolderSourceMacReader()

        // 1. Real macOS walk on .photoslibrary root, nested originals subfolder, and .rtfd package subdir.
        for target in [libRoot.path, originals.path, rtfdSub.path] {
            let walk = realReader.walk(rootPath: target, bookmark: nil)
            #expect(walk.status == .ok)
            #expect(walk.complete)
            #expect(walk.files.isEmpty)
            #expect(walk.packagePrefixes == [""])
            #expect(realReader.isPackageDirectory(target))
        }

        // 2. Stale pre-move path whose URL bookmark now resolves inside .photoslibrary/originals.
        let bookmark = try originals.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        let stalePath = dir.appendingPathComponent("RenamedOldFolder").path
        #expect(realReader.isPackageDirectory(path: stalePath, bookmark: bookmark))
        let bookmarkedWalk = realReader.walk(rootPath: stalePath, bookmark: bookmark)
        #expect(bookmarkedWalk.status == .ok && bookmarkedWalk.files.isEmpty && bookmarkedWalk.packagePrefixes == [""])

        // 3. Control: ordinary sibling folder still walks its file normally.
        let regular = dir.appendingPathComponent("Regular", isDirectory: true)
        try FileManager.default.createDirectory(at: regular, withIntermediateDirectories: true)
        try Data("ok".utf8).write(to: regular.appendingPathComponent("doc.txt"))
        let regularWalk = realReader.walk(rootPath: regular.path, bookmark: nil)
        #expect(regularWalk.status == .ok && regularWalk.files.map(\.relativePath) == ["doc.txt"] && regularWalk.packagePrefixes.isEmpty)

        // 4. Synthetic pre-upgrade ledger with restored .photoslibrary/originals root + retained work.
        struct TestLedger: Codable {
            var v: Int
            var folders: [FolderSourceEngine.FolderRecord]
        }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let pastMs = Int64((now.timeIntervalSince1970 - 600) * 1000)
        func writePreUpgradeLedger(to stateDir: URL, path: String, bookmark: Data?) throws {
            try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
            let tracked = FolderSourceEngine.TrackedFile(
                relPath: "IMG_0001.jpg",
                device: 1,
                inode: 101,
                sizeBytes: 4,
                modifiedMs: pastMs,
                createdMs: pastMs,
                fileExtension: "jpg",
                kind: .photos,
                delivery: .content,
                contentHash: String(repeating: "a", count: 64),
                deliveredToJournal: true
            )
            let pending = FolderSourceEngine.PendingEvent(
                id: "ev-1",
                relPath: "IMG_0001.jpg",
                verb: .added,
                kind: .photos,
                delivery: .content,
                eventMs: pastMs,
                observedMs: pastMs,
                atRFC3339: "2027-01-15T07:50:00Z",
                observedRFC3339: "2027-01-15T07:50:00Z",
                fileExtension: "jpg",
                sizeBytes: 4,
                window: ObsidianWindow(day: "20270115", segment: "075000_0"),
                windowEndMs: pastMs + 300_000
            )
            var record = FolderSourceEngine.FolderRecord(
                id: "legacy-photos-sub",
                path: path,
                name: "originals",
                bookmark: bookmark,
                mode: .on,
                files: ["IMG_0001.jpg": tracked],
                pending: [pending],
                backfillDone: 2,
                deliveredTotal: 3
            )
            record.cloudRequested = ["IMG_0001.jpg"]
            record.cloudWaiting = 1
            record.cloudWaitingBytes = 4
            record.photoPathOptedIn = true
            let data = try JSONEncoder().encode(TestLedger(v: FolderSourceEngine.ledgerVersion, folders: [record]))
            try data.write(to: stateDir.appendingPathComponent(FolderSourceEngine.ledgerFileName))
        }

        // 4a. Resume -> nextDelivery BEFORE scan must NOT deliver retained work, and retires it locally.
        let stateA = dir.appendingPathComponent("state-a", isDirectory: true)
        try writePreUpgradeLedger(to: stateA, path: originals.path, bookmark: nil)
        let engineA = FolderSourceEngine(directory: stateA, reader: realReader)
        await engineA.setFolderPhotosCapabilityListed(true)
        #expect(await !engineA.hasPendingUploads())
        #expect(await engineA.activePhotoFolders().isEmpty)
        let uploadA = await engineA.nextDelivery(now: now, ownerPaused: false)
        #expect(uploadA == nil)
        let persistedA = try JSONDecoder().decode(
            TestLedger.self,
            from: Data(contentsOf: stateA.appendingPathComponent(FolderSourceEngine.ledgerFileName))
        )
        let recA = try #require(persistedA.folders.first)
        #expect(recA.files.isEmpty)
        #expect(recA.pending.isEmpty)
        #expect(recA.cloudRequested == nil)
        #expect(recA.cloudWaiting == nil)
        #expect(recA.deliveredTotal == 3)

        // 4b. Resume with stale path + bookmark into .photoslibrary/originals -> scanAll retires locally with zero .removed events.
        let stateB = dir.appendingPathComponent("state-b", isDirectory: true)
        try writePreUpgradeLedger(to: stateB, path: stalePath, bookmark: bookmark)
        let engineB = FolderSourceEngine(directory: stateB, reader: realReader)
        let outcomeB = await engineB.scanAll(now: now)
        #expect(outcomeB.fetchTargets.isEmpty)
        #expect(await engineB.nextDelivery(now: now, ownerPaused: false) == nil)
        let persistedB = try JSONDecoder().decode(
            TestLedger.self,
            from: Data(contentsOf: stateB.appendingPathComponent(FolderSourceEngine.ledgerFileName))
        )
        let recB = try #require(persistedB.folders.first)
        #expect(recB.files.isEmpty)
        #expect(recB.pending.isEmpty)
        #expect(recB.deliveredTotal == 3)
    }

    @Test func outboxPersistsCopiesWithAdvisoryDigestAcrossRestart() async throws {
        let dir = try Self.makeTempDir("outbox")
        defer { try? FileManager.default.removeItem(at: dir) }

        let sha = String(repeating: "a", count: 64)
        let makeOutbox = {
            MacPhotosOutbox(
                directory: dir,
                journal: UploadClient(),
                serverURL: { nil },
                admitSend: { false },
                capabilityCheck: { nil },
                onOutcome: { _, _ in },
                onAttention: {}
            )
        }
        let first = makeOutbox()
        try await first.stage(PhotosOutboxCopy(
            assetID: "local-42",
            cloudID: "cloud-42",
            jpeg: Data([0xFF, 0xD8, 0xFF, 0xD9]),
            capturedAt: "2026-12-08T10:00:00Z",
            senderOriginalSHA256: sha
        ))
        // Staging same assetID twice deduplicates.
        try await first.stage(PhotosOutboxCopy(
            assetID: "local-42",
            cloudID: "cloud-42",
            jpeg: Data([0xFF, 0xD8, 0xFF, 0xD9]),
            capturedAt: "2026-12-08T10:00:00Z",
            senderOriginalSHA256: sha
        ))
        #expect(await first.depth() == 1)
        #expect(await first.holds(assetID: "local-42"))

        // Plant orphan crash artifacts (tmp-* staging dir + unmatched .jpg) and confirm recovery prunes them.
        let orphanTmp = dir.appendingPathComponent("tmp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: orphanTmp, withIntermediateDirectories: true)
        try Data([0xFF, 0xD8]).write(to: orphanTmp.appendingPathComponent("library_photo.jpg"))
        let orphanJPG = dir.appendingPathComponent("\(UUID().uuidString).jpg")
        try Data([0xFF, 0xD8]).write(to: orphanJPG)

        // Fresh instance recovers persisted spool from disk and prunes orphans.
        let second = makeOutbox()
        #expect(await second.awaitSpoolLoaded())
        #expect(await second.depth() == 1)
        #expect(await second.holds(assetID: "local-42"))
        #expect(!FileManager.default.fileExists(atPath: orphanTmp.path))
        #expect(!FileManager.default.fileExists(atPath: orphanJPG.path))

        // Journal 409 photo_not_wanted & scoped pixel_receipt_ack.client_class=not_wanted retire cleanly.
        let notWantedBody = Data(#"{"status":"refused","reason_code":"photo_not_wanted","error":"selection changed"}"#.utf8)
        #expect(MacPhotosOutbox.isRemovedInJournal(statusCode: 409, data: notWantedBody))
        let scopedAckBody = Data(#"{"pixel_receipt_ack":{"client_class":"not_wanted"}}"#.utf8)
        #expect(MacPhotosOutbox.isRemovedInJournal(statusCode: 409, data: scopedAckBody))
        let other400 = Data(#"{"status":"refused","reason_code":"envelope_invalid","error":"bad field"}"#.utf8)
        #expect(!MacPhotosOutbox.isRemovedInJournal(statusCode: 400, data: other400))

        await second.clearAll()
        #expect(await second.depth() == 0)
    }

    @Test @MainActor func switchGuardTimestampSurvivesRestartWithoutClearingOnOldScan() async throws {
        let dir = try Self.makeTempDir("switch-restart")
        defer { try? FileManager.default.removeItem(at: dir) }

        let oldScanAt = Date(timeIntervalSince1970: 1_800_000_000)
        let switchAt = oldScanAt.addingTimeInterval(600)
        let firstAdapter = MacPhotosMediaAdapter(inner: StubPhotosMedia(), stateDirectory: dir, tokenValidator: Self.stubTokenValidator)
        firstAdapter.armLibrarySwitchGuard(at: switchAt)

        // Simulated relaunch: new adapter reads persisted armedAt from switch-guard.flag.
        let reloaded = MacPhotosMediaAdapter(inner: StubPhotosMedia(), stateDirectory: dir, tokenValidator: Self.stubTokenValidator)
        #expect(reloaded.isSwitchGuardActive)
        #expect(reloaded.switchGuardArmedAt == switchAt)

        let store = PhotosLibraryStore(fileURL: dir.appendingPathComponent("state.json"))
        store.document.enabled = true
        store.document.everEnabled = true
        store.document.scanComplete = true
        store.document.lastFullScanAt = oldScanAt
        store.document.pendingRecoveryScan = false

        let transport = StubPhotosTransport()
        transport.capabilityResult = false
        let engine = PhotosLibraryEngine(media: reloaded, store: store, transport: transport, deviceKind: "mac")
        let source = MacPhotosLibrarySource(
            engine: engine,
            media: reloaded,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            runsLoop: false
        )
        // Failed/skipped pass after relaunch must NOT clear switch guard based on oldScanAt.
        await source.tick()
        #expect(reloaded.isSwitchGuardActive)
        #expect(await reloaded.exportPhotoCopy(localIdentifier: "old-1", cloudID: nil, maxEdge: 512, allowNetwork: false) == .failed)
    }

    @Test @MainActor func checkNowRunsEvenBeforeFirstTickWarmsForegroundActive() async throws {
        let dir = try Self.makeTempDir("checknow-cold")
        defer { try? FileManager.default.removeItem(at: dir) }

        let stub = StubPhotosMedia()
        let adapter = MacPhotosMediaAdapter(inner: stub, stateDirectory: dir, tokenValidator: Self.stubTokenValidator)
        let store = PhotosLibraryStore(fileURL: dir.appendingPathComponent("state.json"))
        store.document.enabled = true
        store.document.everEnabled = true
        store.document.scanComplete = false
        let transport = StubPhotosTransport()
        transport.capabilityResult = true
        transport.dashboardResult = .ok(Self.summary(state: "on", substate: "up_to_date"))

        let engine = PhotosLibraryEngine(media: adapter, store: store, transport: transport, deviceKind: "mac")
        let source = MacPhotosLibrarySource(
            engine: engine,
            media: adapter,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            runsLoop: false
        )
        // Never called source.tick(); explicit checkNow must activate foreground and run the scan.
        await source.checkNow()
        #expect(stub.scanCount == 1)
    }

    @Test func sharedSourcesDeclarationTracksPhotosLifecycle() {
        var inputs = DeckInputs()
        inputs.paired = true
        inputs.photos = MacPhotosSnapshot.notSetUp
        #expect(!inputs.declarations(vaultConfirmed: false, browserConfigured: false, permissionsChecked: true).contains { $0.source == "photos" })

        let activeDoc = Self.makeDoc(enabled: true, everEnabled: true, scanComplete: true)
        inputs.photos = MacPhotosSnapshot.resolve(
            paired: true, access: .full, capability: .listed, availability: .available,
            document: activeDoc, isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
            journal: Self.summary(state: "on", substate: "up_to_date"),
            lastPromptResult: nil, ownerPaused: false
        )
        let decls = inputs.declarations(vaultConfirmed: false, browserConfigured: false, permissionsChecked: true)
        #expect(decls.contains(SourceDeclaration(source: "photos", state: "on")))
    }

    @Test func realNSKeyedArchiverNullTokenIsRejectedWithoutByteLengthAssumption() throws {
        let nullArchive = try NSKeyedArchiver.archivedData(withRootObject: NSNull(), requiringSecureCoding: true)
        let stringArchive = try NSKeyedArchiver.archivedData(withRootObject: "not-a-token" as NSString, requiringSecureCoding: true)
        #expect(!MacPhotosMediaAdapter.isReadableArchivedChangeToken(nullArchive))
        #expect(!MacPhotosMediaAdapter.isReadableArchivedChangeToken(stringArchive))
        #expect(!MacPhotosMediaAdapter.isReadableArchivedChangeToken(Data()))
    }

    @Test @MainActor func coldUnmountAmbiguousAvailabilityRetriesWithoutGoneRemovedOrEmptyScan() async throws {
        let dir = try Self.makeTempDir("cold-unmount")
        defer { try? FileManager.default.removeItem(at: dir) }

        let nullArchive = try NSKeyedArchiver.archivedData(withRootObject: NSNull(), requiringSecureCoding: true)
        let stub = StubPhotosMedia()
        stub.availabilityValue = .available
        stub.currentTokenValue = nullArchive
        stub.scanTokenValue = nullArchive
        stub.catalogValue = []
        stub.exportResult = .missingOnDevice
        stub.changesResult = .delta(addedOrUpdated: [], removedIDs: ["keep-1"], token: nullArchive)

        let adapter = MacPhotosMediaAdapter(inner: stub, stateDirectory: dir)
        #expect(await adapter.currentPhotosChangeToken() == nil)
        #expect(await adapter.exportPhotoCopy(localIdentifier: "keep-1", cloudID: nil, maxEdge: 512, allowNetwork: false) == .failed)
        let delta = await adapter.fetchMetadataChanges(since: Data([1, 2, 3]))
        if case .failed = delta {
            // Expected retryable failure — never emits removedIDs.
        } else {
            Issue.record("expected retryable .failed on cold unmount, got \(delta)")
        }
        await #expect(throws: PhotosLibraryPhotoKitError.self) {
            _ = try await adapter.fetchSmartAlbumCatalog()
        }
        await #expect(throws: PhotosLibraryPhotoKitError.self) {
            _ = try await adapter.scanAllVisibleMetadata(batchSize: 50) { _, _, _ in }
        }
        #expect(stub.scanCount == 0)

        let store = PhotosLibraryStore(fileURL: dir.appendingPathComponent("state.json"))
        store.document.enabled = true
        store.document.everEnabled = true
        store.document.scanComplete = true
        let transport = StubPhotosTransport()
        transport.capabilityResult = true
        let engine = PhotosLibraryEngine(media: adapter, store: store, transport: transport, deviceKind: "mac")
        let source = MacPhotosLibrarySource(
            engine: engine,
            media: adapter,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            runsLoop: false
        )
        await source.tick()
        #expect(source.availability == .unavailable(code: -1))
        #expect(source.snapshot.state == .on)
        #expect(source.snapshot.subline == MacPhotosCopy.libraryUnavailableTile)
        #expect(transport.scanStartCount == 0)
        #expect(transport.postedStatuses.isEmpty)
    }

    @Test @MainActor func liveEjectCodeMinusOnePausesCalmlyWithoutGone() async throws {
        let dir = try Self.makeTempDir("live-eject")
        defer { try? FileManager.default.removeItem(at: dir) }

        let stub = StubPhotosMedia()
        stub.exportResult = .missingOnDevice
        let adapter = MacPhotosMediaAdapter(inner: stub, stateDirectory: dir, tokenValidator: Self.stubTokenValidator)
        let store = PhotosLibraryStore(fileURL: dir.appendingPathComponent("state.json"))
        store.document.enabled = true
        store.document.everEnabled = true
        store.document.scanComplete = true
        let transport = StubPhotosTransport()
        transport.capabilityResult = true
        let engine = PhotosLibraryEngine(media: adapter, store: store, transport: transport, deviceKind: "mac")
        let source = MacPhotosLibrarySource(
            engine: engine,
            media: adapter,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            runsLoop: false
        )

        stub.availabilityValue = .unavailable(code: -1)
        source.handleAvailabilityChange(.unavailable(code: -1))
        #expect(source.snapshot.state == .on)
        #expect(source.snapshot.subline == MacPhotosCopy.libraryUnavailableTile)
        #expect(await adapter.exportPhotoCopy(localIdentifier: "ext-1", cloudID: nil, maxEdge: 512, allowNetwork: false) == .failed)
        await source.tick()
        #expect(transport.scanStartCount == 0)
        #expect(transport.postedStatuses.isEmpty)
    }

    @Test func silentSwitchWithout3143ArmsGuardWhileOrdinary3105DoesNot() async throws {
        let dir = try Self.makeTempDir("silent-switch")
        defer { try? FileManager.default.removeItem(at: dir) }

        let stub = StubPhotosMedia()
        stub.catalogValue = [
            PhotosSmartAlbumEntry(id: "RECENTS-LIB-A/L0/040", subtype: 209, title: "Recents", count: 2),
        ]
        stub.exportResult = .missingOnDevice

        let adapter = MacPhotosMediaAdapter(inner: stub, stateDirectory: dir, tokenValidator: Self.stubTokenValidator)
        _ = try await adapter.scanAllVisibleMetadata(batchSize: 50) { _, _, _ in }
        let firstScanAt = Date()
        adapter.commitCompletedFullScan(lastFullScanAt: firstScanAt)
        #expect(adapter.persistedLibraryFingerprint == "RECENTS-LIB-A/L0/040")

        // Ordinary token expiry (3105) on the SAME library must NOT persist switch-guard.flag,
        // yet suppresses false .missingOnDevice until a NEW recovery full scan finishes (an older
        // pre-expiry scan timestamp during cooldown must not clear it).
        stub.changesResult = .expired(reason: "expired_3105")
        let expiry = await adapter.fetchMetadataChanges(since: Data([1, 2, 3]))
        #expect(expiry == .expired(reason: "expired_3105"))
        #expect(!adapter.isSwitchGuardActive)
        #expect(adapter.isAwaitingRecoveryScan)
        adapter.commitCompletedFullScan(lastFullScanAt: firstScanAt.addingTimeInterval(-10))
        #expect(adapter.isAwaitingRecoveryScan)
        #expect(await adapter.exportPhotoCopy(localIdentifier: "a-1", cloudID: nil, maxEdge: 512, allowNetwork: false) == .failed)
        _ = try await adapter.scanAllVisibleMetadata(batchSize: 50) { _, _, _ in }
        adapter.commitCompletedFullScan(lastFullScanAt: Date().addingTimeInterval(1))
        #expect(!adapter.isAwaitingRecoveryScan)
        #expect(await adapter.exportPhotoCopy(localIdentifier: "a-1", cloudID: nil, maxEdge: 512, allowNetwork: false) == .missingOnDevice)

        // Silent System Photo Library switch (no 3143 callback): Recents localIdentifier changes.
        stub.catalogValue = [
            PhotosSmartAlbumEntry(id: "RECENTS-LIB-B/L0/040", subtype: 209, title: "Recents", count: 0),
        ]
        stub.changesResult = .delta(addedOrUpdated: [], removedIDs: ["a-1"], token: Data([4, 5, 6]))
        #expect(await adapter.exportPhotoCopy(localIdentifier: "a-1", cloudID: nil, maxEdge: 512, allowNetwork: false) == .failed)
        #expect(adapter.isSwitchGuardActive)
        let relaunched = MacPhotosMediaAdapter(inner: stub, stateDirectory: dir, tokenValidator: Self.stubTokenValidator)
        #expect(relaunched.isSwitchGuardActive)
        #expect(await relaunched.fetchMetadataChanges(since: Data([1, 2, 3])) == .expired(reason: "library_switched"))
    }

    @Test func remountAndRelaunchRecoverOnceReadableLibraryIsProved() async throws {
        let dir = try Self.makeTempDir("remount-recover")
        defer { try? FileManager.default.removeItem(at: dir) }

        let stub = StubPhotosMedia()
        stub.catalogValue = []
        stub.currentTokenValue = Data("null-token".utf8)
        let adapter = MacPhotosMediaAdapter(inner: stub, stateDirectory: dir, tokenValidator: Self.stubTokenValidator)
        #expect(await adapter.refreshAvailability() == .unavailable(code: -1))
        #expect(adapter.libraryAvailability() == .unavailable(code: -1))

        stub.catalogValue = [
            PhotosSmartAlbumEntry(id: "RECENTS-MOUNTED/L0/040", subtype: 209, title: "Recents", count: 1),
        ]
        stub.currentTokenValue = Data([7, 8, 9])
        #expect(await adapter.refreshAvailability() == .available)
        #expect(adapter.libraryAvailability() == .available)

        let relaunched = MacPhotosMediaAdapter(inner: stub, stateDirectory: dir, tokenValidator: Self.stubTokenValidator)
        #expect(await relaunched.refreshAvailability() == .available)
        #expect(await relaunched.currentPhotosChangeToken() == Data([7, 8, 9]))
    }

    @Test func healthyEmptyLibraryRemainsReadableAndCommitsZeroAssetScan() async throws {
        let dir = try Self.makeTempDir("healthy-empty")
        defer { try? FileManager.default.removeItem(at: dir) }

        let stub = StubPhotosMedia()
        stub.scanRows = []
        stub.catalogValue = [
            PhotosSmartAlbumEntry(id: "RECENTS-EMPTY/L0/040", subtype: 209, title: "Recents", count: 0),
            PhotosSmartAlbumEntry(id: "SAVED-EMPTY/L0/040", subtype: 1000000218, title: "Recently Saved", count: 0),
        ]
        stub.currentTokenValue = Data([10, 11, 12])
        stub.scanTokenValue = Data([10, 11, 12])

        let adapter = MacPhotosMediaAdapter(inner: stub, stateDirectory: dir, tokenValidator: Self.stubTokenValidator)
        #expect(await adapter.refreshAvailability() == .available)
        let summary = try await adapter.scanAllVisibleMetadata(batchSize: 50) { _, _, _ in }
        #expect(summary.totalItems == 0)
        #expect(stub.scanCount == 1)
        adapter.commitCompletedFullScan(lastFullScanAt: Date().addingTimeInterval(1))
        #expect(adapter.persistedLibraryFingerprint == "RECENTS-EMPTY/L0/040")
        #expect(!adapter.isSwitchGuardActive)
    }
}
