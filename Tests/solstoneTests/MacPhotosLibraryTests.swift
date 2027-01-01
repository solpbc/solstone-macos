// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import Foundation
import MacTestSupport
import os
import SolstonePhotosCore
import SolstoneSPL
import Testing
@testable import solstone

private final class StubPhotosMedia: PhotosLibraryMediaAccess, @unchecked Sendable {
    var accessValue: PhotosAccessState = .full
    var availabilityValue: PhotosLibraryAvailabilityState = .available
    var exportResult: PhotosCopyExportResult = .missingOnDevice
    var exportHandler: (@Sendable (String, String?) -> PhotosCopyExportResult)?
    var changesResult: PhotosMetadataChanges = .delta(addedOrUpdated: [], removedIDs: [], token: nil)
    var changesHandler: (@Sendable (Data?) -> PhotosMetadataChanges)?
    var catalogValue: [PhotosSmartAlbumEntry] = [
        PhotosSmartAlbumEntry(id: "recents-lib-a/L0/040", subtype: 209, title: "Recents", count: 0),
    ]
    var currentTokenValue: Data? = Data([1, 2, 3])
    var currentTokenHandler: (@Sendable () async -> Data?)?
    var scanTokenValue: Data? = Data([1, 2, 3])
    var scanRows: [PhotosScanAssetRow] = []
    var scanRowsPerBatch = Int.max
    /// Runs while the library is being read, before the first batch.
    var scanHandler: (@Sendable () async -> Void)?
    var scanCount = 0
    var catalogCallCount = 0
    var currentTokenCallCount = 0
    var changesCallCount = 0
    var exportCallCount = 0
    var availabilityListener: (@Sendable (PhotosLibraryAvailabilityState) -> Void)?
    /// Answers `requestPhotosAccess()` when set (a test holds the owner's answer here);
    /// otherwise the request returns `accessValue`.
    var requestHandler: (@Sendable () async -> PhotosAccessState)?
    var requestCount = 0
    var availabilityReadCount = 0
    var availabilityObserverRegistrations = 0
    var observingOnCount = 0

    func photosAccess() -> PhotosAccessState { accessValue }
    func requestPhotosAccess() async -> PhotosAccessState {
        requestCount += 1
        if let requestHandler { return await requestHandler() }
        return accessValue
    }
    func setPhotosLibraryObserving(_ on: Bool) {
        if on { observingOnCount += 1 }
    }
    func addPhotosLibraryOnChange(_ listener: @escaping @Sendable () -> Void) {}
    func libraryAvailability() -> PhotosLibraryAvailabilityState {
        availabilityReadCount += 1
        return availabilityValue
    }
    func addPhotosLibraryAvailabilityOnChange(_ listener: @escaping @Sendable (PhotosLibraryAvailabilityState) -> Void) {
        availabilityObserverRegistrations += 1
        availabilityListener = listener
    }

    /// Every PhotoKit call that can raise the Photos prompt, or reads the library, while access
    /// is undecided. `photosAccess()` (`authorizationStatus`) is the one allowed read.
    var promptingContactCount: Int {
        requestCount + availabilityReadCount + availabilityObserverRegistrations + observingOnCount
            + catalogCallCount + currentTokenCallCount + changesCallCount + scanCount + exportCallCount
    }

    func fetchSmartAlbumCatalog() async throws -> [PhotosSmartAlbumEntry] {
        catalogCallCount += 1
        return catalogValue
    }

    func scanAllVisibleMetadata(
        batchSize: Int,
        onBatch: @escaping @Sendable (Int, [PhotosScanAssetRow], Int) async throws -> Void
    ) async throws -> PhotosFullScanSummary {
        scanCount += 1
        await scanHandler?()
        var sent = 0
        var batch = 0
        while sent < scanRows.count {
            let next = scanRows.count - sent > scanRowsPerBatch ? sent + scanRowsPerBatch : scanRows.count
            try await onBatch(batch, Array(scanRows[sent..<next]), next)
            sent = next
            batch += 1
        }
        return PhotosFullScanSummary(totalItems: scanRows.count, earliestItemAt: nil, changeToken: scanTokenValue)
    }

    func fetchMetadataChanges(since token: Data?) async -> PhotosMetadataChanges {
        changesCallCount += 1
        if let changesHandler { return changesHandler(token) }
        return changesResult
    }

    func currentPhotosChangeToken() async -> Data? {
        currentTokenCallCount += 1
        if let currentTokenHandler { return await currentTokenHandler() }
        return currentTokenValue
    }

    func exportPhotoCopy(
        localIdentifier: String,
        cloudID: String?,
        maxEdge: Int,
        allowNetwork: Bool
    ) async -> PhotosCopyExportResult {
        exportCallCount += 1
        if let exportHandler { return exportHandler(localIdentifier, cloudID) }
        return exportResult
    }
}

private final class StubPhotosTransport: PhotosLibraryTransport, @unchecked Sendable {
    var capabilityResult: Bool? = false
    var dashboardResult: PhotosDashboardFetchResult = .failed
    var capabilityCheckCount = 0
    var postStatusCount = 0
    var dashboardFetchCount = 0
    var scanStartCount = 0
    var scanFinishCount = 0
    var pauseCount = 0
    var resumeCount = 0
    var turnOffCount = 0
    var turnOffError: (any Error)?
    var postedStatuses: [PhotosCopyUploadPayload] = []
    var postedChanges: [PhotosScanChangesPayload] = []
    var wantedItems: [PhotosWantedItem] = []

    func checkCapability() async -> Bool? {
        capabilityCheckCount += 1
        return capabilityResult
    }
    func postScanStart(_ payload: PhotosScanStartPayload) async throws { scanStartCount += 1 }
    func postScanBatch(_ payload: PhotosScanBatchPayload) async throws {}
    func postScanFinish(_ payload: PhotosScanFinishPayload) async throws { scanFinishCount += 1 }
    func postScanChanges(_ payload: PhotosScanChangesPayload) async throws { postedChanges.append(payload) }
    func postStatus(_ payload: PhotosDeviceStatusPayload) async throws { postStatusCount += 1 }
    func fetchWanted(limit: Int) async throws -> PhotosWantedResponse {
        PhotosWantedResponse(paused: false, range: wantedItems.isEmpty ? nil : "all", wanted: wantedItems, remaining: 0)
    }
    func postCopy(_ payload: PhotosCopyUploadPayload) async throws -> PhotosCopyReceipt {
        postedStatuses.append(payload)
        return .received
    }
    func fetchDashboardState() async -> PhotosJournalDashboardSummary? {
        dashboardFetchCount += 1
        guard case .ok(let summary) = dashboardResult else { return nil }
        return summary
    }
    func fetchDashboardStateResult() async -> PhotosDashboardFetchResult {
        dashboardFetchCount += 1
        return dashboardResult
    }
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
    func postTurnOff() async throws -> PhotosJournalDashboardSummary? {
        turnOffCount += 1
        if let turnOffError { throw turnOffError }
        let summary = PhotosJournalDashboardSummary(
            state: "off",
            substate: "off",
            attentionReason: nil,
            choice: .init(range: nil, canWiden: true),
            progress: .init(chosenTotal: 0, arrived: 0, inJournal: 0, waitingOnPhone: 0),
            scan: .init(itemsChecked: 0, itemsTotal: 0, paused: false)
        )
        dashboardResult = .ok(summary)
        return summary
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
        #expect(DeckSource.allCases == [.audio, .screen, .terminal, .browsers, .obsidian, .screenshots, .photos, .folders, .claudeCode, .codex])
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

        // Retrying check failure stays `on` with NO check now action and NO menu dot; the subline keeps
        // its steady line and only the reason says checking is failing.
        var retryingDoc = activeDoc
        retryingDoc.discoveryError = "http_503"
        retryingDoc.discoveryFailureCount = 1
        retryingDoc.discoveryErrorSince = now
        let retrying = MacPhotosSnapshot.resolve(
            paired: true, access: .full, capability: .listed, availability: .available,
            document: retryingDoc, isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
            journal: steadyJournal, lastPromptResult: nil, ownerPaused: false, locale: enUS, now: now
        )
        #expect(retrying.state == .on && retrying.subline == MacPhotosCopy.tileSteady && retrying.reason == MacPhotosCopy.checkRetryingLine && retrying.action == nil)
        #expect(!hasMenuDot(retrying))

        // Retrying initial scan (solstone-photos-swift v0.2.16) stays calm `setting up` with tileScanning and no action/dot.
        var retryingScanDoc = Self.makeDoc(enabled: true, everEnabled: true, scanComplete: false)
        retryingScanDoc.discoveryError = "timeout"
        retryingScanDoc.discoveryFailureCount = 1
        retryingScanDoc.discoveryErrorSince = now
        let retryingScan = MacPhotosSnapshot.resolve(
            paired: true, access: .full, capability: .listed, availability: .available,
            document: retryingScanDoc, isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
            journal: nil, lastPromptResult: nil, ownerPaused: false, locale: enUS, now: now
        )
        #expect(retryingScan.state == .settingUp && retryingScan.subline == MacPhotosCopy.tileScanning && retryingScan.action == nil)
        #expect(!hasMenuDot(retryingScan))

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
        // Before any library baseline is established, missingOnDevice stays retryable.
        #expect(await adapter1.exportPhotoCopy(localIdentifier: "old-1", cloudID: nil, maxEdge: 512, allowNetwork: false) == .failed)
        _ = try await adapter1.scanAllVisibleMetadata(batchSize: 50) { _, _, _ in }
        adapter1.commitCompletedFullScan(lastFullScanAt: Date().addingTimeInterval(1))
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

    @MainActor
    private static func makeUndecidedSource(
        _ label: String,
        stub: StubPhotosMedia
    ) throws -> (dir: URL, engine: PhotosLibraryEngine, source: MacPhotosLibrarySource) {
        let dir = try Self.makeTempDir(label)
        stub.accessValue = .notDetermined
        let adapter = MacPhotosMediaAdapter(inner: stub, stateDirectory: dir, tokenValidator: Self.stubTokenValidator)
        let store = PhotosLibraryStore(fileURL: dir.appendingPathComponent("state.json"))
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
        return (dir, engine, source)
    }

    /// 2.0.92 registered the PhotoKit availability observer at launch, which raised the Photos
    /// prompt nobody asked for and held the main thread until it was answered.
    @Test @MainActor func undecidedAccessWithSourceOffMakesNoPromptingCall() async throws {
        let stub = StubPhotosMedia()
        let (dir, engine, source) = try Self.makeUndecidedSource("undecided-off", stub: stub)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Launch, then the worker's passes, with the source off and Photos undecided.
        await source.start()
        await source.tick()
        await source.tick()

        #expect(stub.requestCount == 0)
        #expect(stub.availabilityObserverRegistrations == 0)
        #expect(stub.observingOnCount == 0)
        #expect(stub.promptingContactCount == 0)
        #expect(!engine.document.enabled)
        // The source waits for the owner's own choice to turn it on.
        #expect(source.snapshot.state == .readyToSetUp)
        #expect(source.snapshot.action == .turnOnPhotos)
    }

    @Test @MainActor func undecidedAccessWithSourceTurnedOnRequestsAsynchronously() async throws {
        let stub = StubPhotosMedia()
        let (dir, engine, source) = try Self.makeUndecidedSource("undecided-on", stub: stub)
        defer { try? FileManager.default.removeItem(at: dir) }
        let (answers, answer) = AsyncStream<PhotosAccessState>.makeStream()
        stub.requestHandler = {
            for await decision in answers { return decision }
            return .notDetermined
        }

        await source.start()
        #expect(stub.promptingContactCount == 0)

        // The owner turns the source on. The request goes out and waits for the owner's answer
        // without holding the main actor: this test keeps running on it meanwhile.
        let turnOn = Task { @MainActor in await source.turnOnOrScan() }
        var waits = 0
        while stub.requestCount == 0 && waits < 500 {
            try await Task.sleep(for: .milliseconds(10))
            waits += 1
        }
        #expect(stub.requestCount == 1)
        #expect(stub.availabilityObserverRegistrations == 0)
        #expect(stub.observingOnCount == 0)
        #expect(!engine.document.enabled)

        stub.accessValue = .full
        answer.yield(.full)
        answer.finish()
        await turnOn.value

        #expect(stub.requestCount == 1)
        #expect(engine.lastPromptResult == .full)
        // Observers are registered once access is granted, never before.
        #expect(stub.availabilityObserverRegistrations == 1)
    }

    @Test @MainActor func deniedAccessLeavesTheSourceOffWithoutRetrying() async throws {
        let stub = StubPhotosMedia()
        let (dir, engine, source) = try Self.makeUndecidedSource("undecided-denied", stub: stub)
        defer { try? FileManager.default.removeItem(at: dir) }
        stub.requestHandler = { [stub] in
            stub.accessValue = .denied
            return .denied
        }

        await source.start()
        await source.turnOnOrScan()

        #expect(stub.requestCount == 1)
        #expect(engine.lastPromptResult == .denied)
        #expect(!engine.document.enabled)
        #expect(source.snapshot.state == .readyToSetUp)
        #expect(source.snapshot.reason == MacPhotosCopy.declinedAtPrompt)
        #expect(source.snapshot.action == .openPhotosSettings)

        // No retry loop: later passes never ask again and never touch the library.
        await source.tick()
        await source.tick()
        #expect(stub.requestCount == 1)
        #expect(!source.hasPendingScanAfterResume)
        #expect(stub.availabilityObserverRegistrations == 0)
        #expect(stub.promptingContactCount == 1)
        #expect(!engine.document.enabled)
    }

    @Test(arguments: [PhotosAccessState.denied, .restricted])
    @MainActor func accessAlreadyRefusedIsNeverAskedAndLeavesTheSourceOff(_ refused: PhotosAccessState) async throws {
        let stub = StubPhotosMedia()
        let (dir, engine, source) = try Self.makeUndecidedSource("refused-\(refused.rawValue)", stub: stub)
        defer { try? FileManager.default.removeItem(at: dir) }
        stub.accessValue = refused

        await source.start()
        await source.turnOnOrScan()
        await source.tick()

        #expect(stub.promptingContactCount == 0)
        #expect(engine.lastPromptResult == nil)
        #expect(!engine.document.enabled)
        #expect(!source.hasPendingScanAfterResume)
        #expect(source.snapshot.state == .readyToSetUp)
        #expect(source.snapshot.reason == (refused == .denied ? MacPhotosCopy.declinedAtPrompt : MacPhotosCopy.restricted))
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
                pairedJournal: { Self.journalA },
                onOutcome: { _, _ in },
                onAttention: { _ in }
            )
        }
        let first = makeOutbox()
        #expect(await first.awaitSpoolLoaded())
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
        let folder = MacPhotosOutbox.folder(for: Self.journalA, in: dir)
        let orphanTmp = folder.appendingPathComponent("tmp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: orphanTmp, withIntermediateDirectories: true)
        try Data([0xFF, 0xD8]).write(to: orphanTmp.appendingPathComponent("library_photo.jpg"))
        let orphanJPG = folder.appendingPathComponent("\(UUID().uuidString).jpg")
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

    @Test @MainActor func silentSwitchAcrossTwoWorkerPassesCommitsBAndReportsGenuineBDeletion() async throws {
        let dir = try Self.makeTempDir("silent-switch-two-passes")
        defer { try? FileManager.default.removeItem(at: dir) }

        let tokenA = Data("tok-lib-a".utf8)
        let tokenB1 = Data("tok-lib-b-1".utf8)
        let tokenB2 = Data("tok-lib-b-2".utf8)
        let tokenB3 = Data("tok-lib-b-3".utf8)

        let stub = StubPhotosMedia()
        stub.catalogValue = [
            PhotosSmartAlbumEntry(id: "RECENTS-LIB-A/L0/040", subtype: 209, title: "Recents", count: 1),
        ]
        stub.currentTokenValue = tokenA
        stub.scanTokenValue = tokenA
        stub.exportResult = .missingOnDevice

        let adapter = MacPhotosMediaAdapter(inner: stub, stateDirectory: dir, tokenValidator: Self.stubTokenValidator)
        let store = PhotosLibraryStore(fileURL: dir.appendingPathComponent("state.json"))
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

        // Complete initial scan on library A (and clear rescan cooldown as if A ran >30m ago).
        await source.turnOnOrScan()
        #expect(adapter.persistedLibraryFingerprint == "RECENTS-LIB-A/L0/040")
        #expect(!adapter.isSwitchGuardActive)
        #expect(transport.scanFinishCount == 1)
        store.document.nextFullRescanAllowedAt = nil

        // Silent System Photo Library switch A -> B (no 3143 callback).
        stub.catalogValue = [
            PhotosSmartAlbumEntry(id: "RECENTS-LIB-B/L0/040", subtype: 209, title: "Recents", count: 1),
        ]
        stub.currentTokenValue = tokenB1
        stub.scanTokenValue = tokenB1
        let deleteB1 = OSAllocatedUnfairLock(initialState: false)
        stub.changesHandler = { since in
            if since == tokenA {
                return .expired(reason: "expired_3105")
            }
            if deleteB1.withLock({ $0 }) {
                return .delta(addedOrUpdated: [], removedIDs: ["b-1/L0/001"], token: tokenB3)
            }
            return .delta(addedOrUpdated: [], removedIDs: [], token: tokenB2)
        }

        // Worker pass 1: libraryChanged() runs replacement scan on B; fingerprint B MUST commit
        // and switch guard MUST clear BEFORE foreground() runs delta sync (no re-arm into 30m cooldown).
        await source.tick()
        #expect(transport.scanFinishCount == 2)
        #expect(adapter.persistedLibraryFingerprint == "RECENTS-LIB-B/L0/040")
        #expect(!adapter.isSwitchGuardActive)
        #expect(!adapter.isAwaitingRecoveryScan)
        #expect(transport.postedStatuses.isEmpty)
        #expect(transport.postedChanges.allSatisfy { $0.removedIDs.isEmpty })

        // Genuine deletion of a library B asset immediately on worker pass 2 (still inside 30m cooldown).
        deleteB1.withLock { $0 = true }
        stub.currentTokenValue = tokenB3
        transport.wantedItems = [
            PhotosWantedItem(
                assetID: "b-1/L0/001",
                cloudID: nil,
                maxEdge: 512,
                capturedAt: "2026-12-08T12:00:00Z",
                reasonKind: "taken_by_me",
                canReportGone: true
            ),
        ]
        await source.tick()
        #expect(transport.scanFinishCount == 2)
        #expect(!adapter.isSwitchGuardActive)
        #expect(transport.postedChanges.contains { $0.removedIDs == ["b-1/L0/001"] })
        #expect(transport.postedStatuses.contains { $0.assetID == "b-1/L0/001" && $0.status == "gone" })
    }

    @Test @MainActor func pausedAndSleepingTicksSkipMetadataProbesWhileKeepingPassiveNotifications() async throws {
        let dir = try Self.makeTempDir("paused-no-probe")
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

        var ownerPaused = true
        var syncPaused = false
        let engine = PhotosLibraryEngine(media: adapter, store: store, transport: transport, deviceKind: "mac")
        let source = MacPhotosLibrarySource(
            engine: engine,
            media: adapter,
            ownerPaused: { ownerPaused },
            paired: { true },
            syncPaused: { syncPaused },
            runsLoop: false
        )
        await source.start()
        stub.catalogCallCount = 0
        stub.currentTokenCallCount = 0
        stub.changesCallCount = 0

        // Owner-paused ticks must not query PhotoKit smart albums or change tokens.
        await source.tick()
        await source.tick()
        #expect(stub.catalogCallCount == 0)
        #expect(stub.currentTokenCallCount == 0)
        #expect(stub.changesCallCount == 0)

        // Sync-paused tick must not query PhotoKit.
        ownerPaused = false
        syncPaused = true
        await source.tick()
        #expect(stub.catalogCallCount == 0)
        #expect(stub.currentTokenCallCount == 0)

        // Sleeping tick must not query PhotoKit.
        syncPaused = false
        source.handleSleepStateChange(sleeping: true)
        await source.tick()
        #expect(stub.catalogCallCount == 0)
        #expect(stub.currentTokenCallCount == 0)

        // Passive availability notifications still propagate and arm switch guard without probing.
        stub.availabilityValue = .volumeOffline
        source.handleAvailabilityChange(.volumeOffline)
        #expect(source.availability == .volumeOffline)
        stub.availabilityValue = .switchingSystemLibrary
        source.handleAvailabilityChange(.switchingSystemLibrary)
        #expect(adapter.isSwitchGuardActive)
        #expect(stub.catalogCallCount == 0)
        #expect(stub.currentTokenCallCount == 0)
    }

    @Test @MainActor func legacyCompletedStateWithoutFingerprintProtectsOutstandingLeaseUntilBaselineEstablished() async throws {
        // Sub-case A: upgraded pre-fingerprint state (scanComplete=true, no library-fingerprint.txt)
        // on a readable DIFFERENT library B while discovery is deferred via peerDeferralUntil.
        let dirA = try Self.makeTempDir("legacy-upgrade-diff-lib")
        defer { try? FileManager.default.removeItem(at: dirA) }

        let tokenA = Data("legacy-tok-a".utf8)
        let tokenB = Data("tok-b-fresh".utf8)
        let stubA = StubPhotosMedia()
        stubA.catalogValue = [
            PhotosSmartAlbumEntry(id: "RECENTS-LIB-B/L0/040", subtype: 209, title: "Recents", count: 1),
        ]
        stubA.currentTokenValue = tokenB
        stubA.scanTokenValue = tokenB
        stubA.exportResult = .missingOnDevice
        stubA.changesHandler = { since in
            since == tokenA
                ? .expired(reason: "expired_3105")
                : .delta(addedOrUpdated: [], removedIDs: [], token: tokenB)
        }

        let adapterA = MacPhotosMediaAdapter(inner: stubA, stateDirectory: dirA, tokenValidator: Self.stubTokenValidator)
        #expect(adapterA.persistedLibraryFingerprint == nil)
        let storeA = PhotosLibraryStore(fileURL: dirA.appendingPathComponent("state.json"))
        storeA.document.enabled = true
        storeA.document.everEnabled = true
        storeA.document.scanComplete = true
        storeA.document.changeToken = tokenA
        storeA.document.lastFullScanAt = Date(timeIntervalSinceNow: -7200)
        storeA.document.peerDeferralUntil = Date(timeIntervalSinceNow: 3600)

        let transportA = StubPhotosTransport()
        transportA.capabilityResult = true
        transportA.dashboardResult = .ok(Self.summary(state: "on", substate: "bringing_in"))
        transportA.wantedItems = [
            PhotosWantedItem(
                assetID: "a-only-1/L0/001",
                cloudID: nil,
                maxEdge: 512,
                capturedAt: "2026-12-08T10:00:00Z",
                reasonKind: "taken_by_me",
                canReportGone: true
            ),
        ]

        let engineA = PhotosLibraryEngine(media: adapterA, store: storeA, transport: transportA, deviceKind: "mac")
        let sourceA = MacPhotosLibrarySource(
            engine: engineA,
            media: adapterA,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            runsLoop: false
        )

        // Deferred discovery polls the outstanding local-only lease: must NOT report "gone".
        await sourceA.tick()
        #expect(stubA.exportCallCount >= 1)
        #expect(transportA.postedStatuses.isEmpty)
        #expect(adapterA.persistedLibraryFingerprint == nil)

        // Clear deferral: old token expires (3105) -> replacement full scan establishes baseline B.
        storeA.document.peerDeferralUntil = nil
        transportA.wantedItems = []
        await sourceA.tick()
        #expect(transportA.scanFinishCount == 1)
        #expect(adapterA.persistedLibraryFingerprint == "RECENTS-LIB-B/L0/040")
        #expect(!adapterA.isAwaitingRecoveryScan)
        #expect(!adapterA.isSwitchGuardActive)

        // After baseline B is established, a genuinely deleted B asset reports "gone" normally.
        transportA.wantedItems = [
            PhotosWantedItem(
                assetID: "b-gone-1/L0/001",
                cloudID: nil,
                maxEdge: 512,
                capturedAt: "2026-12-08T11:00:00Z",
                reasonKind: "taken_by_me",
                canReportGone: true
            ),
        ]
        await sourceA.tick()
        #expect(transportA.postedStatuses.contains { $0.assetID == "b-gone-1/L0/001" && $0.status == "gone" })

        // Sub-case B: upgraded pre-fingerprint state on the SAME library A verifies its old token
        // via an ordinary delta, seeding library-fingerprint.txt across relaunches.
        let dirB = try Self.makeTempDir("legacy-upgrade-same-lib")
        defer { try? FileManager.default.removeItem(at: dirB) }

        let stubB = StubPhotosMedia()
        stubB.catalogValue = [
            PhotosSmartAlbumEntry(id: "RECENTS-LIB-A/L0/040", subtype: 209, title: "Recents", count: 1),
        ]
        stubB.currentTokenValue = tokenA
        stubB.exportResult = .missingOnDevice
        stubB.changesResult = .delta(addedOrUpdated: [], removedIDs: [], token: Data("tok-a-2".utf8))

        let adapterB = MacPhotosMediaAdapter(inner: stubB, stateDirectory: dirB, tokenValidator: Self.stubTokenValidator)
        #expect(adapterB.persistedLibraryFingerprint == nil)
        #expect(await adapterB.exportPhotoCopy(localIdentifier: "a-1", cloudID: nil, maxEdge: 512, allowNetwork: false) == .failed)
        // A nil token delta must not seed the missing baseline.
        _ = await adapterB.fetchMetadataChanges(since: nil)
        #expect(adapterB.persistedLibraryFingerprint == nil)
        // Valid saved token delta proves the library matches and seeds the baseline.
        _ = await adapterB.fetchMetadataChanges(since: tokenA)
        #expect(adapterB.persistedLibraryFingerprint == "RECENTS-LIB-A/L0/040")

        let relaunchedB = MacPhotosMediaAdapter(inner: stubB, stateDirectory: dirB, tokenValidator: Self.stubTokenValidator)
        #expect(relaunchedB.persistedLibraryFingerprint == "RECENTS-LIB-A/L0/040")
        #expect(await relaunchedB.exportPhotoCopy(localIdentifier: "a-1", cloudID: nil, maxEdge: 512, allowNetwork: false) == .missingOnDevice)
    }

    @Test @MainActor func turnOnOrScanAndSetTileRespectPauseAndSleepGateThenHonorExplicitIntentOnResume() async throws {
        // 1. turnOnOrScan() while whole-Mac paused defers scanning with zero PhotoKit metadata reads,
        //    then executes the queued scan automatically once the active-read gate re-opens.
        let dir1 = try Self.makeTempDir("pause-turn-on")
        defer { try? FileManager.default.removeItem(at: dir1) }

        let stub1 = StubPhotosMedia()
        let adapter1 = MacPhotosMediaAdapter(inner: stub1, stateDirectory: dir1, tokenValidator: Self.stubTokenValidator)
        let store1 = PhotosLibraryStore(fileURL: dir1.appendingPathComponent("state.json"))
        let transport1 = StubPhotosTransport()
        transport1.capabilityResult = true
        transport1.dashboardResult = .ok(Self.summary(state: "ready_to_set_up", substate: ""))

        var ownerPaused1 = true
        let engine1 = PhotosLibraryEngine(media: adapter1, store: store1, transport: transport1, deviceKind: "mac")
        let source1 = MacPhotosLibrarySource(
            engine: engine1,
            media: adapter1,
            ownerPaused: { ownerPaused1 },
            paired: { true },
            syncPaused: { false },
            runsLoop: false
        )

        await source1.turnOnOrScan()
        #expect(source1.hasPendingScanAfterResume)
        #expect(stub1.catalogCallCount == 0)
        #expect(stub1.currentTokenCallCount == 0)
        #expect(stub1.scanCount == 0)
        #expect(transport1.scanStartCount == 0)

        // Turning tile off while still paused cancels the deferred scan without probing PhotoKit.
        await source1.setTile(on: false)
        #expect(!source1.hasPendingScanAfterResume)
        #expect(stub1.catalogCallCount == 0)
        #expect(stub1.currentTokenCallCount == 0)

        // Queue again while sleeping; still zero PhotoKit reads until wake + unpause.
        ownerPaused1 = false
        source1.handleSleepStateChange(sleeping: true)
        await source1.turnOnOrScan()
        #expect(source1.hasPendingScanAfterResume)
        #expect(stub1.catalogCallCount == 0)
        #expect(stub1.currentTokenCallCount == 0)
        #expect(stub1.scanCount == 0)
        #expect(transport1.scanStartCount == 0)

        // Unpause + wake while journal is still transiently unreachable (capability == nil):
        // deferred scan must remain queued without dropping the owner's explicit request.
        transport1.capabilityResult = nil
        source1.handleSleepStateChange(sleeping: false)
        await source1.tick()
        #expect(source1.hasPendingScanAfterResume)
        #expect(!store1.document.enabled)
        #expect(stub1.scanCount == 0)
        #expect(transport1.scanStartCount == 0)

        // Connectivity returns: next healthy worker tick runs the deferred scan cleanly once.
        transport1.capabilityResult = true
        await source1.tick()
        #expect(!source1.hasPendingScanAfterResume)
        #expect(store1.document.enabled)
        #expect(stub1.scanCount == 1)
        #expect(transport1.scanStartCount == 1)
        #expect(transport1.scanFinishCount == 1)
        #expect(adapter1.persistedLibraryFingerprint == "recents-lib-a/L0/040")

        // 2. setTile(on: true) while whole-Mac paused/sleeping persists the explicit resume choice
        //    without forcing foregroundActive or discovering/reading PhotoKit, then syncs on resume.
        let dir2 = try Self.makeTempDir("pause-set-tile")
        defer { try? FileManager.default.removeItem(at: dir2) }

        let stub2 = StubPhotosMedia()
        let adapter2 = MacPhotosMediaAdapter(inner: stub2, stateDirectory: dir2, tokenValidator: Self.stubTokenValidator)
        let store2 = PhotosLibraryStore(fileURL: dir2.appendingPathComponent("state.json"))
        store2.document.enabled = true
        store2.document.everEnabled = true
        store2.document.paused = true
        store2.document.scanComplete = true
        store2.document.changeToken = Data([1, 2, 3])

        let transport2 = StubPhotosTransport()
        transport2.capabilityResult = true
        transport2.dashboardResult = .ok(Self.summary(state: "paused", substate: ""))

        var ownerPaused2 = true
        let engine2 = PhotosLibraryEngine(media: adapter2, store: store2, transport: transport2, deviceKind: "mac")
        let source2 = MacPhotosLibrarySource(
            engine: engine2,
            media: adapter2,
            ownerPaused: { ownerPaused2 },
            paired: { true },
            syncPaused: { false },
            runsLoop: false
        )

        await source2.setTile(on: true)
        #expect(!store2.document.paused)
        #expect(store2.document.pendingJournalPause == false)
        #expect(stub2.catalogCallCount == 0)
        #expect(stub2.currentTokenCallCount == 0)
        #expect(stub2.changesCallCount == 0)
        #expect(stub2.exportCallCount == 0)
        #expect(transport2.resumeCount == 0)

        // Still blocked under sleep even if ownerPaused flips false.
        ownerPaused2 = false
        source2.handleSleepStateChange(sleeping: true)
        await source2.setTile(on: true)
        #expect(stub2.catalogCallCount == 0)
        #expect(stub2.currentTokenCallCount == 0)
        #expect(stub2.changesCallCount == 0)
        #expect(transport2.resumeCount == 0)

        // Wake and run tick: replays pendingJournalPause=false (postResume) and runs discovery.
        source2.handleSleepStateChange(sleeping: false)
        await source2.tick()
        #expect(transport2.resumeCount == 1)
        #expect(store2.document.pendingJournalPause == nil)
        #expect(stub2.changesCallCount >= 1)
        #expect(adapter2.persistedLibraryFingerprint == "recents-lib-a/L0/040")
    }

    @Test @MainActor func offPhotosSkipsSteadyStateBackgroundPollingButAnswersExplicitAndAccessChanges() async throws {
        let dir = try Self.makeTempDir("off-photos-idle")
        defer { try? FileManager.default.removeItem(at: dir) }

        let stub = StubPhotosMedia()
        stub.accessValue = .denied
        let adapter = MacPhotosMediaAdapter(inner: stub, stateDirectory: dir, tokenValidator: Self.stubTokenValidator)
        let store = PhotosLibraryStore(fileURL: dir.appendingPathComponent("state.json"))
        let transport = StubPhotosTransport()
        transport.capabilityResult = true
        transport.dashboardResult = .failed

        let engine = PhotosLibraryEngine(media: adapter, store: store, transport: transport, deviceKind: "mac")
        let source = MacPhotosLibrarySource(
            engine: engine,
            media: adapter,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            runsLoop: false
        )

        // 1. Half-completed first tick (.listed but dashboard fetch failed) must NOT settle yet.
        await source.tick()
        #expect(engine.capability == .listed)
        #expect(engine.journalSummary == nil)
        #expect(transport.dashboardFetchCount == 1)

        // Once dashboard state succeeds, the source settles.
        transport.dashboardResult = .ok(Self.summary(state: "off", substate: ""))
        await source.tick()
        #expect(engine.journalSummary != nil)
        let capAfterFirst = transport.capabilityCheckCount
        let statusAfterFirst = transport.postStatusCount
        let dashAfterFirst = transport.dashboardFetchCount
        #expect(dashAfterFirst == 2)

        // 2. Subsequent steady-state background ticks while OFF issue zero HTTP requests.
        await source.tick()
        await source.tick()
        #expect(transport.capabilityCheckCount == capAfterFirst)
        #expect(transport.postStatusCount == statusAfterFirst)
        #expect(transport.dashboardFetchCount == dashAfterFirst)

        // 3. TCC permission change (.denied -> .full) breaks the settled fast path immediately.
        stub.accessValue = .full
        await source.tick()
        #expect(engine.access == .full)
        #expect(transport.postStatusCount > statusAfterFirst || transport.capabilityCheckCount > capAfterFirst)
        let capAfterAccess = transport.capabilityCheckCount
        let statusAfterAccess = transport.postStatusCount
        let dashAfterAccess = transport.dashboardFetchCount

        // Steady-state again after access sync -> zero HTTP.
        await source.tick()
        #expect(transport.capabilityCheckCount == capAfterAccess)
        #expect(transport.postStatusCount == statusAfterAccess)
        #expect(transport.dashboardFetchCount == dashAfterAccess)

        // 4. Older journal (.notListed) also stays quiet on background ticks, then recovers on explicit nudge().
        let dirOld = try Self.makeTempDir("off-photos-notlisted")
        defer { try? FileManager.default.removeItem(at: dirOld) }
        let stubOld = StubPhotosMedia()
        let adapterOld = MacPhotosMediaAdapter(inner: stubOld, stateDirectory: dirOld, tokenValidator: Self.stubTokenValidator)
        let storeOld = PhotosLibraryStore(fileURL: dirOld.appendingPathComponent("state.json"))
        let transportOld = StubPhotosTransport()
        transportOld.capabilityResult = false
        let engineOld = PhotosLibraryEngine(media: adapterOld, store: storeOld, transport: transportOld, deviceKind: "mac")
        let sourceOld = MacPhotosLibrarySource(
            engine: engineOld,
            media: adapterOld,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            runsLoop: false
        )
        await sourceOld.tick()
        #expect(engineOld.capability == .notListed)
        #expect(transportOld.capabilityCheckCount == 1)

        // Background tick stays quiet.
        await sourceOld.tick()
        #expect(transportOld.capabilityCheckCount == 1)

        // Journal upgrades and owner opens Photos page / tunnel reconnects (calls nudge()).
        transportOld.capabilityResult = true
        sourceOld.nudge()
        await sourceOld.tick()
        #expect(transportOld.capabilityCheckCount == 2)
        #expect(engineOld.capability == .listed)
    }

    @Test func transportPostTurnOffPostsExpectedRouteDecodesSummaryAndThrowsOnErrors() async throws {
        let store = ObserverURLProtocolStore()
        let offJSON = """
        {
          "state": "off",
          "substate": "off",
          "attention_reason": null,
          "choice": { "range": null, "can_widen": true },
          "progress": { "chosen_total": 0, "arrived": 0, "in_journal": 19, "waiting_on_phone": 0 },
          "scan": { "items_checked": 0, "items_total": 0, "paused": false }
        }
        """
        store.registerRoute(path: "/app/sources/photos/api/turn-off", method: "POST", statusCode: 200, body: offJSON)

        let client = UploadClient(sessionConfiguration: observerURLProtocolConfiguration(store: store))
        let transport = MacPhotosLibraryTransport(
            journal: client,
            serverURL: { "http://127.0.0.1:18421" },
            admitSend: { true },
            pauseHold: nil
        )

        let summary = try await transport.postTurnOff()
        #expect(summary?.state == "off")
        #expect(summary?.progress.inJournal == 19)
        let reqs = store.snapshotRequests()
        #expect(reqs.count == 1)
        #expect(reqs[0].httpMethod == "POST")
        #expect(reqs[0].url?.path == "/app/sources/photos/api/turn-off")

        for status in [400, 500] {
            store.reset()
            store.registerRoute(
                path: "/app/sources/photos/api/turn-off",
                method: "POST",
                statusCode: status,
                body: #"{"reason_code":"invalid_request"}"#
            )
            do {
                _ = try await transport.postTurnOff()
                Issue.record("expected httpStatus(\(status))")
            } catch let error as PhotosLibraryTransportError {
                #expect(error == .httpStatus(status))
            }
        }

        let deniedTransport = MacPhotosLibraryTransport(
            journal: client,
            serverURL: { "http://127.0.0.1:18421" },
            admitSend: { false },
            pauseHold: nil
        )
        do {
            _ = try await deniedTransport.postTurnOff()
            Issue.record("expected sendNotAdmitted")
        } catch let error as PhotosLibraryTransportError {
            #expect(error == .sendNotAdmitted)
        }
    }

    @Test func outboxClearAllDuringInFlightDrainStopsStaleBatchAndPreservesRestagedCopy() async throws {
        enum ReplyShape {
            case ok200
            case refusal400
            case networkNil
        }

        for shape in [ReplyShape.ok200, .refusal400, .networkNil] {
            let dir = try Self.makeTempDir("outbox-clear-inflight")
            defer { try? FileManager.default.removeItem(at: dir) }

            let store = ObserverURLProtocolStore()
            let entered = OSAllocatedUnfairLock(initialState: false)
            let release = DispatchSemaphore(value: 0)
            let requestCounter = OSAllocatedUnfairLock(initialState: 0)

            let beforeReply: @Sendable () -> Void = {
                let n = requestCounter.withLock { count -> Int in
                    count += 1
                    return count
                }
                if n == 1 {
                    entered.withLock { $0 = true }
                    _ = release.wait(timeout: .now() + 10)
                }
            }

            switch shape {
            case .ok200:
                store.registerRoute(
                    path: "/app/devices/ingest",
                    method: "POST",
                    statusCode: 200,
                    body: #"{"status":"ok"}"#,
                    beforeReply: beforeReply
                )
            case .refusal400:
                store.registerRoute(
                    path: "/app/devices/ingest",
                    method: "POST",
                    statusCode: 400,
                    body: #"{"status":"refused","reason_code":"envelope_invalid"}"#,
                    beforeReply: beforeReply
                )
            case .networkNil:
                store.registerRoute(
                    path: "/app/devices/ingest",
                    method: "POST",
                    error: URLError(.cannotConnectToHost),
                    beforeReply: beforeReply
                )
            }

            let outcomes = OSAllocatedUnfairLock<[String]>(initialState: [])
            let attentionCount = OSAllocatedUnfairLock(initialState: 0)

            let client = UploadClient(sessionConfiguration: observerURLProtocolConfiguration(store: store))
            let outbox = MacPhotosOutbox(
                directory: dir,
                journal: client,
                serverURL: { "http://127.0.0.1:18421" },
                admitSend: { true },
                capabilityCheck: { [PhotosLibraryWire.macCapability, PhotosOutboxWire.capability] },
                pairedJournal: { Self.journalA },
                onOutcome: { assetID, _ in
                    outcomes.withLock { $0.append(assetID) }
                },
                onAttention: { _ in
                    attentionCount.withLock { $0 += 1 }
                }
            )
            #expect(await outbox.awaitSpoolLoaded())

            try await outbox.stage(PhotosOutboxCopy(
                assetID: "asset-a",
                cloudID: nil,
                jpeg: Data([0xFF, 0xD8, 0x01, 0xFF, 0xD9]),
                capturedAt: "2026-12-01T10:00:00Z"
            ))
            try await outbox.stage(PhotosOutboxCopy(
                assetID: "asset-b",
                cloudID: nil,
                jpeg: Data([0xFF, 0xD8, 0x02, 0xFF, 0xD9]),
                capturedAt: "2026-12-01T10:05:00Z"
            ))

            let kickTask = Task { await outbox.kick() }
            for _ in 0..<400 where !entered.withLock({ $0 }) {
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(entered.withLock { $0 })

            // Turn off clears all queued copies while A is mid-upload, then re-enable stages fresh B.
            await outbox.clearQueued()
            #expect(await outbox.awaitSpoolLoaded())
            try await outbox.stage(PhotosOutboxCopy(
                assetID: "asset-b",
                cloudID: nil,
                jpeg: Data([0xFF, 0xD8, 0x03, 0xFF, 0xD9]),
                capturedAt: "2026-12-02T12:00:00Z"
            ))

            release.signal()
            await kickTask.value

            #expect(requestCounter.withLock { $0 } == 1, "stale drain loop must exit without uploading B")
            let progress = await outbox.sendProgress()
            #expect(!progress.endpointHeld)
            #expect(outcomes.withLock { $0 }.isEmpty)
            #expect(attentionCount.withLock { $0 } == 0)
            #expect(await outbox.depth() == 1)
            #expect(await outbox.holds(assetID: "asset-b"))

            // Subsequent kick uploads the newly re-staged B with its updated capturedAt.
            store.reset()
            store.registerRoute(path: "/app/devices/ingest", method: "POST", statusCode: 200, body: #"{"status":"ok"}"#)
            await outbox.kick()
            let uploadedBodies = store.snapshotRequestBodyData()
            #expect(uploadedBodies.count == 1)
            let expectedStamp = Data("2026-12-02T12:00:00Z".utf8)
            #expect(uploadedBodies[0]?.range(of: expectedStamp) != nil)
            #expect(await outbox.depth() == 0)
        }
    }

    @Test @MainActor func turnOffOnlineOfflineReplayAcrossAvailabilityAndCancelsSuspendedTurnOn() async throws {
        // 1. Online turnOff() clears outbox, posts turn-off, disables engine, and hides turn-off action.
        do {
            let dir = try Self.makeTempDir("turnoff-online")
            defer { try? FileManager.default.removeItem(at: dir) }

            let stub = StubPhotosMedia()
            let adapter = MacPhotosMediaAdapter(inner: stub, stateDirectory: dir, tokenValidator: Self.stubTokenValidator)
            let store = PhotosLibraryStore(fileURL: dir.appendingPathComponent("state.json"))
            store.document.everEnabled = true
            store.document.enabled = true
            store.document.scanComplete = true
            let transport = StubPhotosTransport()
            transport.capabilityResult = true
            transport.dashboardResult = .ok(Self.summary(state: "on", substate: "steady"))

            let outbox = MacPhotosOutbox(
                directory: dir,
                journal: UploadClient(),
                serverURL: { nil },
                admitSend: { false },
                capabilityCheck: { nil },
                pairedJournal: { Self.journalA },
                onOutcome: { _, _ in },
                onAttention: { _ in }
            )
            #expect(await outbox.awaitSpoolLoaded())
            try await outbox.stage(PhotosOutboxCopy(
                assetID: "queued-1",
                cloudID: nil,
                jpeg: Data([0xFF, 0xD8, 0xFF, 0xD9]),
                capturedAt: "2026-12-01T10:00:00Z"
            ))
            #expect(await outbox.depth() == 1)

            let engine = PhotosLibraryEngine(media: adapter, store: store, transport: transport, deviceKind: "mac", outbox: outbox)
            let source = MacPhotosLibrarySource(
                engine: engine,
                media: adapter,
                outbox: outbox,
                ownerPaused: { false },
                paired: { true },
                syncPaused: { false },
                runsLoop: false
            )
            await source.turnOff()
            #expect(transport.turnOffCount == 1)
            #expect(!store.document.enabled)
            #expect(!store.document.pendingJournalTurnOff)
            #expect(await outbox.depth() == 0)
            #expect(source.snapshot.state == .off)
            #expect(!source.snapshot.showsTurnOff)
        }

        // 2. Offline turnOff() replays via tick() even under .volumeOffline and .switchingSystemLibrary,
        // without arming switch-guard.flag while disabled.
        for unavailableState in [PhotosLibraryAvailabilityState.volumeOffline, .switchingSystemLibrary] {
            let dir = try Self.makeTempDir("turnoff-offline-replay")
            defer { try? FileManager.default.removeItem(at: dir) }

            let stub = StubPhotosMedia()
            let adapter = MacPhotosMediaAdapter(inner: stub, stateDirectory: dir, tokenValidator: Self.stubTokenValidator)
            let store = PhotosLibraryStore(fileURL: dir.appendingPathComponent("state.json"))
            store.document.everEnabled = true
            store.document.enabled = true
            store.document.scanComplete = true
            let transport = StubPhotosTransport()
            transport.capabilityResult = true
            transport.dashboardResult = .ok(Self.summary(state: "on", substate: "steady"))
            transport.turnOffError = PhotosLibraryTransportError.httpStatus(503)

            let engine = PhotosLibraryEngine(media: adapter, store: store, transport: transport, deviceKind: "mac")
            let source = MacPhotosLibrarySource(
                engine: engine,
                media: adapter,
                ownerPaused: { false },
                paired: { true },
                syncPaused: { false },
                runsLoop: false
            )

            await source.turnOff()
            #expect(transport.turnOffCount == 1)
            #expect(!store.document.enabled)
            #expect(store.document.pendingJournalTurnOff)
            #expect(source.snapshot.state == .off)
            #expect(!source.snapshot.showsTurnOff)

            // Journal comes back while the Mac library is unavailable or switching.
            transport.turnOffError = nil
            stub.availabilityValue = unavailableState
            await source.tick()
            #expect(transport.turnOffCount == 2)
            #expect(!store.document.pendingJournalTurnOff)
            #expect(!adapter.isSwitchGuardActive)
            #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("switch-guard.flag").path))
        }

        // 3. turnOff() cancels performActiveTurnOnOrScan() suspended inside media.refreshAvailability().
        do {
            let dir = try Self.makeTempDir("turnoff-cancels-turnon")
            defer { try? FileManager.default.removeItem(at: dir) }

            let probeEntered = OSAllocatedUnfairLock(initialState: false)
            let gate = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)
            let released = OSAllocatedUnfairLock(initialState: false)

            let stub = StubPhotosMedia()
            stub.currentTokenHandler = {
                probeEntered.withLock { $0 = true }
                await withCheckedContinuation { cont in
                    let already = released.withLock { isReleased -> Bool in
                        if !isReleased {
                            gate.withLock { $0 = cont }
                        }
                        return isReleased
                    }
                    if already { cont.resume() }
                }
                return Data([1, 2, 3])
            }
            let adapter = MacPhotosMediaAdapter(inner: stub, stateDirectory: dir, tokenValidator: Self.stubTokenValidator)
            let store = PhotosLibraryStore(fileURL: dir.appendingPathComponent("state.json"))
            let transport = StubPhotosTransport()
            transport.capabilityResult = true
            transport.dashboardResult = .ok(Self.summary(state: "off", substate: "off"))
            let engine = PhotosLibraryEngine(media: adapter, store: store, transport: transport, deviceKind: "mac")
            let source = MacPhotosLibrarySource(
                engine: engine,
                media: adapter,
                ownerPaused: { false },
                paired: { true },
                syncPaused: { false },
                runsLoop: false
            )

            let turnOnTask = Task { await source.turnOnOrScan() }
            for _ in 0..<200 where !probeEntered.withLock({ $0 }) {
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(probeEntered.withLock { $0 })

            await source.turnOff()
            released.withLock { $0 = true }
            gate.withLock { cont in
                let existing = cont
                cont = nil
                return existing
            }?.resume()
            await turnOnTask.value

            #expect(transport.scanStartCount == 0)
            #expect(!store.document.enabled)
            #expect(!source.hasPendingScanAfterResume)
        }

        // 4. Disabled start() and handleAvailabilityChange(.switchingSystemLibrary) must not arm switch-guard.flag.
        do {
            let dir = try Self.makeTempDir("disabled-no-switch-guard")
            defer { try? FileManager.default.removeItem(at: dir) }

            let stub = StubPhotosMedia()
            stub.availabilityValue = .switchingSystemLibrary
            let adapter = MacPhotosMediaAdapter(inner: stub, stateDirectory: dir, tokenValidator: Self.stubTokenValidator)
            let store = PhotosLibraryStore(fileURL: dir.appendingPathComponent("state.json"))
            store.document.enabled = false
            let transport = StubPhotosTransport()
            let engine = PhotosLibraryEngine(media: adapter, store: store, transport: transport, deviceKind: "mac")
            let source = MacPhotosLibrarySource(
                engine: engine,
                media: adapter,
                ownerPaused: { false },
                paired: { true },
                syncPaused: { false },
                runsLoop: false
            )

            await source.start()
            source.handleAvailabilityChange(.switchingSystemLibrary)
            #expect(!adapter.isSwitchGuardActive)
            #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("switch-guard.flag").path))
        }

        // 5. turnOff() fences concurrent setTile(on: true) suspended in media.refreshAvailability(),
        //    stale post-turnOff setTile(on: true/false), and clears armed switch-guard/fingerprint state.
        do {
            let dir = try Self.makeTempDir("turnoff-fences-settile")
            defer { try? FileManager.default.removeItem(at: dir) }

            let probeEntered = OSAllocatedUnfairLock(initialState: false)
            let gate = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)
            let released = OSAllocatedUnfairLock(initialState: false)

            let stub = StubPhotosMedia()
            stub.currentTokenHandler = {
                probeEntered.withLock { $0 = true }
                await withCheckedContinuation { cont in
                    let already = released.withLock { isReleased -> Bool in
                        if !isReleased {
                            gate.withLock { $0 = cont }
                        }
                        return isReleased
                    }
                    if already { cont.resume() }
                }
                return Data([1, 2, 3])
            }
            let adapter = MacPhotosMediaAdapter(inner: stub, stateDirectory: dir, tokenValidator: Self.stubTokenValidator)
            adapter.armLibrarySwitchGuard()
            #expect(adapter.isSwitchGuardActive)

            let store = PhotosLibraryStore(fileURL: dir.appendingPathComponent("state.json"))
            store.document.everEnabled = true
            store.document.enabled = true
            store.document.paused = true
            store.document.scanComplete = true
            let transport = StubPhotosTransport()
            transport.capabilityResult = true
            transport.dashboardResult = .ok(Self.summary(state: "paused", substate: ""))
            let engine = PhotosLibraryEngine(media: adapter, store: store, transport: transport, deviceKind: "mac")
            let source = MacPhotosLibrarySource(
                engine: engine,
                media: adapter,
                ownerPaused: { false },
                paired: { true },
                syncPaused: { false },
                runsLoop: false
            )

            let resumeTask = Task { await source.setTile(on: true) }
            for _ in 0..<200 where !probeEntered.withLock({ $0 }) {
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(probeEntered.withLock { $0 })

            await source.turnOff()
            released.withLock { $0 = true }
            gate.withLock { cont in
                let existing = cont
                cont = nil
                return existing
            }?.resume()
            await resumeTask.value

            #expect(transport.turnOffCount == 1)
            #expect(transport.resumeCount == 0)
            #expect(transport.pauseCount == 0)
            #expect(!store.document.enabled)
            #expect(store.document.everEnabled)
            #expect(store.document.pendingJournalPause == nil)
            #expect(!adapter.isSwitchGuardActive)
            #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("switch-guard.flag").path))

            // Stale setTile(on: false) and setTile(on: true) after turnOff must be no-ops.
            await source.setTile(on: false)
            await source.setTile(on: true)
            #expect(transport.pauseCount == 0)
            #expect(transport.resumeCount == 0)
            #expect(store.document.pendingJournalPause == nil)
            #expect(!store.document.enabled)
        }
    }

    @Test func snapshotShowsTurnOffMatrixMatchesEnabledNonReadyStates() {
        let enabledDoc = PhotosLibraryDocument(everEnabled: true, enabled: true, scanComplete: true)
        let scanningDoc = PhotosLibraryDocument(everEnabled: true, enabled: true, scanComplete: false)
        var pausedDoc = enabledDoc
        pausedDoc.paused = true
        var pendingTurnOffDoc = enabledDoc
        pendingTurnOffDoc.pendingJournalTurnOff = true

        let steadyJournal = Self.summary(state: "on", substate: "steady")
        let bringingJournal = Self.summary(state: "on", substate: "bringing_in", chosenTotal: 50, arrived: 10, waitingOnPhone: 40)
        let chooseJournal = Self.summary(state: "setting_up", substate: "choose", range: nil)
        let pausedJournal = Self.summary(state: "paused", substate: "")
        let offJournal = Self.summary(state: "off", substate: "off", range: nil)
        let albumHoldJournal = Self.summary(state: "needs_attention", substate: "", attentionReason: "smart_album_contract_failed")

        // Off / ready / unpaired-not-enabled / pendingJournalTurnOff -> false.
        let unpairedFresh = MacPhotosSnapshot.resolve(
            paired: false, access: .full, capability: .listed, availability: .available,
            document: PhotosLibraryDocument(), isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
            journal: nil, lastPromptResult: nil, ownerPaused: false
        )
        #expect(unpairedFresh.state == .readyToSetUp)
        #expect(!unpairedFresh.showsTurnOff)

        let unpairedEnabled = MacPhotosSnapshot.resolve(
            paired: false, access: .full, capability: .listed, availability: .available,
            document: enabledDoc, isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
            journal: steadyJournal, lastPromptResult: nil, ownerPaused: false
        )
        #expect(unpairedEnabled.state == .on)
        #expect(unpairedEnabled.showsTurnOff)

        let freshReady = MacPhotosSnapshot.resolve(
            paired: true, access: .notDetermined, capability: .listed, availability: .available,
            document: PhotosLibraryDocument(), isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
            journal: nil, lastPromptResult: nil, ownerPaused: false
        )
        #expect(!freshReady.showsTurnOff)

        let turnedOff = MacPhotosSnapshot.resolve(
            paired: true, access: .full, capability: .listed, availability: .available,
            document: enabledDoc, isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
            journal: offJournal, lastPromptResult: nil, ownerPaused: false
        )
        #expect(!turnedOff.showsTurnOff)

        let pendingTurnOff = MacPhotosSnapshot.resolve(
            paired: true, access: .full, capability: .listed, availability: .available,
            document: pendingTurnOffDoc, isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
            journal: steadyJournal, lastPromptResult: nil, ownerPaused: false
        )
        #expect(pendingTurnOff.state == .off)
        #expect(!pendingTurnOff.showsTurnOff)

        // Enabled active states -> true.
        let scanning = MacPhotosSnapshot.resolve(
            paired: true, access: .full, capability: .listed, availability: .available,
            document: scanningDoc, isScanning: true, isSyncingCopies: false, scanChecked: 10, scanTotal: 100,
            journal: nil, lastPromptResult: nil, ownerPaused: false
        )
        #expect(scanning.state == .settingUp)
        #expect(scanning.showsTurnOff)

        let choose = MacPhotosSnapshot.resolve(
            paired: true, access: .full, capability: .listed, availability: .available,
            document: enabledDoc, isScanning: false, isSyncingCopies: false, scanChecked: 100, scanTotal: 100,
            journal: chooseJournal, lastPromptResult: nil, ownerPaused: false
        )
        #expect(choose.showsTurnOff)

        let bringing = MacPhotosSnapshot.resolve(
            paired: true, access: .full, capability: .listed, availability: .available,
            document: enabledDoc, isScanning: false, isSyncingCopies: true, scanChecked: 100, scanTotal: 100,
            journal: bringingJournal, lastPromptResult: nil, ownerPaused: false
        )
        #expect(bringing.showsTurnOff)

        let steady = MacPhotosSnapshot.resolve(
            paired: true, access: .full, capability: .listed, availability: .available,
            document: enabledDoc, isScanning: false, isSyncingCopies: false, scanChecked: 100, scanTotal: 100,
            journal: steadyJournal, lastPromptResult: nil, ownerPaused: false
        )
        #expect(steady.showsTurnOff)

        let paused = MacPhotosSnapshot.resolve(
            paired: true, access: .full, capability: .listed, availability: .available,
            document: pausedDoc, isScanning: false, isSyncingCopies: false, scanChecked: 100, scanTotal: 100,
            journal: pausedJournal, lastPromptResult: nil, ownerPaused: false
        )
        #expect(paused.showsTurnOff)

        let wholeMacPaused = MacPhotosSnapshot.resolve(
            paired: true, access: .full, capability: .listed, availability: .available,
            document: enabledDoc, isScanning: false, isSyncingCopies: false, scanChecked: 100, scanTotal: 100,
            journal: steadyJournal, lastPromptResult: nil, ownerPaused: true
        )
        #expect(wholeMacPaused.pausedForMac)
        #expect(wholeMacPaused.showsTurnOff)

        // Needs attention states when enabled -> true.
        for access in [PhotosAccessState.denied, .restricted] {
            let attn = MacPhotosSnapshot.resolve(
                paired: true, access: access, capability: .listed, availability: .available,
                document: enabledDoc, isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
                journal: steadyJournal, lastPromptResult: nil, ownerPaused: false
            )
            #expect(attn.state == .needsAttention)
            #expect(attn.showsTurnOff)
        }
        let albumHold = MacPhotosSnapshot.resolve(
            paired: true, access: .full, capability: .listed, availability: .available,
            document: enabledDoc, isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
            journal: albumHoldJournal, lastPromptResult: nil, ownerPaused: false
        )
        #expect(albumHold.state == .needsAttention)
        #expect(albumHold.showsTurnOff)

        // Active Mac library availability states -> true.
        for avail in [PhotosLibraryAvailabilityState.switchingSystemLibrary, .volumeOffline, .unavailable(code: 3142)] {
            let availSnap = MacPhotosSnapshot.resolve(
                paired: true, access: .full, capability: .listed, availability: avail,
                document: enabledDoc, isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
                journal: steadyJournal, lastPromptResult: nil, ownerPaused: false
            )
            #expect(availSnap.showsTurnOff)
        }
        let guardSnap = MacPhotosSnapshot.resolve(
            paired: true, access: .full, capability: .listed, availability: .available,
            document: scanningDoc, isScanning: false, isSyncingCopies: false, scanChecked: 5, scanTotal: 50,
            journal: steadyJournal, lastPromptResult: nil, ownerPaused: false, switchingLibraryGuard: true
        )
        #expect(guardSnap.showsTurnOff)

        // journalTooOld (.notListed) overrides state to .readyToSetUp across steady/paused/bringing_in/scanning -> false.
        let oldJournalCases: [(PhotosLibraryDocument, Bool, PhotosJournalDashboardSummary?)] = [
            (enabledDoc, false, steadyJournal),
            (pausedDoc, false, pausedJournal),
            (enabledDoc, false, bringingJournal),
            (scanningDoc, true, nil),
        ]
        for (doc, isScanning, journal) in oldJournalCases {
            let snap = MacPhotosSnapshot.resolve(
                paired: true, access: .full, capability: .notListed, availability: .available,
                document: doc, isScanning: isScanning, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
                journal: journal, lastPromptResult: nil, ownerPaused: false
            )
            #expect(snap.state == .readyToSetUp)
            #expect(!snap.showsTurnOff)
        }
    }

    @Test @MainActor func workerParksWhenOffAndSettledOrPausedOrOfflineAndWakesOnChanges() async throws {
        let dir = try Self.makeTempDir("worker-park")
        defer { try? FileManager.default.removeItem(at: dir) }

        let media = StubPhotosMedia()
        media.accessValue = .denied
        let transport = StubPhotosTransport()
        transport.capabilityResult = false // .notListed -> settled immediately on first pass
        let store = PhotosLibraryStore(fileURL: dir.appendingPathComponent("state.json"))
        let adapter = MacPhotosMediaAdapter(inner: media, stateDirectory: dir, tokenValidator: Self.stubTokenValidator)
        let engine = PhotosLibraryEngine(media: adapter, store: store, transport: transport, deviceKind: "mac")

        var paused = false
        let paired = true
        let serverReachable = OSAllocatedUnfairLock(initialState: true)
        let source = MacPhotosLibrarySource(
            engine: engine,
            media: adapter,
            ownerPaused: { paused },
            paired: { paired },
            syncPaused: { false },
            hasServerURL: { serverReachable.withLock { $0 } },
            runsLoop: true
        )
        defer { source.shutdown() }

        await source.start()
        for _ in 0..<40 where source.workerTurnCountForTesting < 1 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(source.workerLastScheduleForTesting == .park)

        let beforeUpdate = source.workerTurnCountForTesting
        let app = AppState.forSnapshot()
        app.terminationDrainer = RecoveryDrainer()
        app.photosSource = source
        await app.appQuitCoordinator.prepareForUpdaterInstall()
        await app.recoverAfterFailedUpdaterInstall()
        try await waitUntil { source.workerTurnCountForTesting > beforeUpdate }
        #expect(source.workerLastScheduleForTesting == .park)
        let turnsAfterSettle = source.workerTurnCountForTesting

        // Pausing + nudging (matching pauseManager.onPauseIntake) must NOT leave explicitRefreshPending stuck active.
        paused = true
        source.nudge()
        for _ in 0..<40 where source.workerTurnCountForTesting <= turnsAfterSettle {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(source.workerLastScheduleForTesting == .park)
        let turnsAfterPause = source.workerTurnCountForTesting

        // Unpausing + external TCC flip (.denied -> .full) + nudge (as Settings open / didBecomeActive does) runs 1 turn, updates snapshot, and re-parks.
        paused = false
        media.accessValue = .full
        source.nudge()
        for _ in 0..<40 where source.workerTurnCountForTesting <= turnsAfterPause {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(source.workerLastScheduleForTesting == .park)
        #expect(engine.access == .full)

        // Paired + offline (hasServerURL == false, capability == .unknown) parks instead of spinning 60 s.
        transport.capabilityResult = nil
        serverReachable.withLock { $0 = false }
        let turnsBeforeOffline = source.workerTurnCountForTesting
        await source.restartFirstSetup()
        for _ in 0..<40 where source.workerTurnCountForTesting <= turnsBeforeOffline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(source.workerLastScheduleForTesting == .park)

        // Offline TCC flip AFTER parking (foregroundActive == false) MUST still update engine.access and stay parked!
        let turnsBeforeOfflineTCC = source.workerTurnCountForTesting
        media.accessValue = .limited
        source.nudge()
        for _ in 0..<40 where source.workerTurnCountForTesting <= turnsBeforeOfflineTCC {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(engine.access == .limited)
        #expect(source.workerLastScheduleForTesting == .park)
        media.accessValue = .full

        // Paired + offline with capability == .listed and journalSummary == nil (not yet settled) ALSO parks!
        serverReachable.withLock { $0 = true }
        transport.capabilityResult = true
        transport.dashboardResult = .failed
        let turnsBeforeListedNoSummary = source.workerTurnCountForTesting
        source.nudge()
        for _ in 0..<40 where source.workerTurnCountForTesting <= turnsBeforeListedNoSummary {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(engine.capability == .listed)
        #expect(engine.journalSummary == nil)
        serverReachable.withLock { $0 = false }
        let turnsBeforeListedOffline = source.workerTurnCountForTesting
        source.nudge()
        for _ in 0..<40 where source.workerTurnCountForTesting <= turnsBeforeListedOffline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(source.workerLastScheduleForTesting == .park)

        // Reset to capability == .unknown while online: live HTTP failure keeps 60 s retry instead of parking.
        transport.capabilityResult = nil
        serverReachable.withLock { $0 = true }
        let turnsBeforeLive503 = source.workerTurnCountForTesting
        await source.restartFirstSetup()
        for _ in 0..<40 where source.workerTurnCountForTesting <= turnsBeforeLive503 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(source.workerLastScheduleForTesting == .after(.seconds(60)))

        // Turning Photos ON wakes and schedules periodic 15s/60s work instead of parking.
        transport.capabilityResult = true
        transport.dashboardResult = .ok(PhotosJournalDashboardSummary(
            state: "on",
            substate: "up_to_date",
            attentionReason: nil,
            choice: .init(range: "last_90_days", canWiden: true),
            progress: .init(chosenTotal: 0, arrived: 0, inJournal: 0, waitingOnPhone: 0),
            scan: .init(itemsChecked: 0, itemsTotal: 0, paused: false)
        ))
        // Settle capability to .listed first, then turn on.
        let turnsBeforeListed = source.workerTurnCountForTesting
        source.nudge()
        for _ in 0..<40 where source.workerTurnCountForTesting <= turnsBeforeListed {
            try await Task.sleep(for: .milliseconds(10))
        }
        let turnsBeforeTurnOn = source.workerTurnCountForTesting
        await source.turnOnOrScan()
        for _ in 0..<40 where source.workerTurnCountForTesting <= turnsBeforeTurnOn || source.workerLastScheduleForTesting == .park {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(source.workerLastScheduleForTesting == .after(.seconds(15))
            || source.workerLastScheduleForTesting == .after(.seconds(60)))
    }

    @Test @MainActor func appStateSettingsOpenActivationAndMarkConfirmationWakeParkedPhotosSource() async throws {
        let dir = try Self.makeTempDir("worker-appstate-wake")
        defer { try? FileManager.default.removeItem(at: dir) }

        let media = StubPhotosMedia()
        media.accessValue = .denied
        let transport = StubPhotosTransport()
        transport.capabilityResult = false
        let store = PhotosLibraryStore(fileURL: dir.appendingPathComponent("state.json"))
        let adapter = MacPhotosMediaAdapter(inner: media, stateDirectory: dir, tokenValidator: Self.stubTokenValidator)
        let engine = PhotosLibraryEngine(media: adapter, store: store, transport: transport, deviceKind: "mac")
        let source = MacPhotosLibrarySource(
            engine: engine,
            media: adapter,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            hasServerURL: { true },
            runsLoop: true
        )
        defer { source.shutdown() }

        await source.start()
        for _ in 0..<40 where source.workerTurnCountForTesting < 1 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(source.workerLastScheduleForTesting == .park)

        let cred = StoredPairing(
            instanceID: "inst-photos-wake",
            homeLabel: "Test",
            relayEndpoint: "https://relay.example",
            fingerprint: "fp-photos-wake",
            clientCertPEM: "",
            clientKeyPEM: "",
            caChainPEM: "",
            relayEnrollment: .unavailable,
            localEndpoints: [],
            pairedAt: Date()
        )
        let pairingStore = InMemoryPairingStore(pairing: cred)
        let appState = AppState.forSnapshot(
            initialTunnelPairing: cred,
            pairingStoring: pairingStore
        )
        appState.photosSource = source
        appState.startObservingActivation()

        // 1. Opening .settings wakes the parked Photos source, refreshes TCC, and re-parks.
        let beforeSettings = source.workerTurnCountForTesting
        media.accessValue = .limited
        appState.openSceneIds.insert(.settings)
        for _ in 0..<40 where source.workerTurnCountForTesting <= beforeSettings {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(source.workerTurnCountForTesting > beforeSettings)
        #expect(engine.access == .limited)
        #expect(source.workerLastScheduleForTesting == .park)

        // 2. Returning from System Settings (didBecomeActive while .settings is open) wakes the parked source and picks up .full.
        let beforeActivate = source.workerTurnCountForTesting
        media.accessValue = .full
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        for _ in 0..<40 where source.workerTurnCountForTesting <= beforeActivate {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(source.workerTurnCountForTesting > beforeActivate)
        #expect(engine.access == .full)
        #expect(source.workerLastScheduleForTesting == .park)

        // 3. Mark confirmation wakes the parked Photos source.
        let beforeMark = source.workerTurnCountForTesting
        let confirmed = appState.recordJournalMarkConfirmed(compared: false)
        #expect(confirmed)
        for _ in 0..<40 where source.workerTurnCountForTesting <= beforeMark {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(source.workerTurnCountForTesting > beforeMark)

        // 4. Clearing mark confirmation (unpair) and tunnel revocation wake the parked Photos source.
        let beforeClear = source.workerTurnCountForTesting
        appState.clearJournalMarkConfirmation()
        for _ in 0..<40 where source.workerTurnCountForTesting <= beforeClear {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(source.workerTurnCountForTesting > beforeClear)

        let beforeRevoke = source.workerTurnCountForTesting
        appState.handleTunnelLifecycleState(.error(.revoked))
        for _ in 0..<40 where source.workerTurnCountForTesting <= beforeRevoke {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(source.workerTurnCountForTesting > beforeRevoke)
    }

    // MARK: - Send queue

    private static let journalA = "sha256:" + String(repeating: "a", count: 64)
    private static let journalB = "sha256:" + String(repeating: "b", count: 64)
    private static let queueIDs = ["old-1", "old-2", "new-1", "new-2", "new-3"]

    /// Photos over a stub library and journal, and a server that sees every upload. Its state is in
    /// `state/`, beside the queue's folders, so a test can lock one without the other.
    @MainActor private final class QueueSource {
        let media = StubPhotosMedia()
        let transport = StubPhotosTransport()
        let paired: OSAllocatedUnfairLock<String?>
        let paused = OSAllocatedUnfairLock(initialState: false)
        let outbox: MacPhotosOutbox
        let engine: PhotosLibraryEngine
        let source: MacPhotosLibrarySource
        private let server = MacPhotosLibraryTests.queueServer()

        var sent: [String] { MacPhotosLibraryTests.sent(server) }
        var sentBodies: [Data?] { server.snapshotRequestBodyData() }

        init(
            _ dir: URL,
            journal: String?,
            capabilities: [String] = [PhotosLibraryWire.macCapability, PhotosOutboxWire.capability],
            now: @escaping @Sendable () -> Date = { Date() },
            hasServerURL: @escaping @Sendable () async -> Bool = { true },
            admitSend: @escaping @Sendable () async -> Bool = { true },
            runsLoop: Bool = false
        ) {
            @MainActor final class EngineBox { weak var engine: PhotosLibraryEngine? }
            let box = EngineBox()
            let paired = OSAllocatedUnfairLock<String?>(initialState: journal)
            let state = dir.appendingPathComponent("state", isDirectory: true)
            try? FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
            let adapter = MacPhotosMediaAdapter(inner: media, stateDirectory: state, tokenValidator: { !$0.isEmpty })
            media.exportResult = .jpeg(Data([0xFF, 0xD8, 0xFF, 0xD9]))
            transport.capabilityResult = true
            transport.dashboardResult = .ok(MacPhotosLibraryTests.summary(state: "on", substate: "steady"))
            self.paired = paired
            outbox = MacPhotosOutbox(
                directory: dir,
                journal: UploadClient(sessionConfiguration: observerURLProtocolConfiguration(store: server)),
                serverURL: { "http://127.0.0.1:18421" },
                admitSend: admitSend,
                capabilityCheck: { capabilities },
                pairedJournal: {
                    await MainActor.run {
                        MacPhotosLibrarySource.queueJournal(
                            engine: box.engine,
                            pairedJournal: { paired.withLock { $0 } }
                        )
                    }
                },
                now: now,
                onOutcome: { _, _ in },
                onAttention: { _ in }
            )
            engine = PhotosLibraryEngine(
                media: adapter,
                store: PhotosLibraryStore(fileURL: state.appendingPathComponent("state.json")),
                transport: transport,
                deviceKind: "mac",
                outbox: outbox
            )
            source = MacPhotosLibrarySource(
                engine: engine,
                media: adapter,
                outbox: outbox,
                ownerPaused: { [paused] in paused.withLock { $0 } },
                paired: { true },
                syncPaused: { false },
                hasServerURL: hasServerURL,
                runsLoop: runsLoop
            )
            box.engine = engine
        }

        func want(_ ids: [String]) {
            transport.wantedItems = ids.map {
                PhotosWantedItem(
                    assetID: $0,
                    cloudID: nil,
                    maxEdge: 512,
                    capturedAt: "2026-12-01T10:00:00Z",
                    reasonKind: "range"
                )
            }
        }
    }

    private static func queueServer(beforeReply: (@Sendable () -> Void)? = nil) -> ObserverURLProtocolStore {
        let server = ObserverURLProtocolStore()
        server.registerRoute(
            path: "/app/devices/ingest",
            method: "POST",
            statusCode: 200,
            body: #"{"status":"ok"}"#,
            beforeReply: beforeReply
        )
        return server
    }

    /// The photos a server was sent, in order.
    private static func sent(_ server: ObserverURLProtocolStore) -> [String] {
        server.snapshotRequestBodyData().map { body in
            queueIDs.first { body?.range(of: Data($0.utf8)) != nil } ?? "unknown"
        }
    }

    private static func makeQueue(
        _ dir: URL,
        _ server: ObserverURLProtocolStore,
        journal: @escaping @Sendable () async -> String?
    ) -> MacPhotosOutbox {
        MacPhotosOutbox(
            directory: dir,
            journal: UploadClient(sessionConfiguration: observerURLProtocolConfiguration(store: server)),
            serverURL: { "http://127.0.0.1:18421" },
            admitSend: { true },
            capabilityCheck: { [PhotosLibraryWire.macCapability, PhotosOutboxWire.capability] },
            pairedJournal: journal,
            onOutcome: { _, _ in },
            onAttention: { _ in }
        )
    }

    private static func queueCopy(_ id: String) -> PhotosOutboxCopy {
        PhotosOutboxCopy(
            assetID: id,
            cloudID: nil,
            jpeg: Data([0xFF, 0xD8, 0xFF, 0xD9]),
            capturedAt: "2026-12-01T10:00:00Z"
        )
    }

    /// Leaves copies waiting for a journal, as an earlier launch would.
    private static func leaveQueued(_ ids: [String], for journal: String, in dir: URL) async throws {
        let outbox = makeQueue(dir, queueServer()) { journal }
        #expect(await outbox.awaitSpoolLoaded())
        for id in ids { try await outbox.stage(queueCopy(id)) }
    }

    /// Leaves copies in `outbox`, as an earlier version would: the first waiting, the rest refused.
    private static func leaveEarlierCopies(_ ids: [String], in dir: URL) throws {
        let folder = dir.appendingPathComponent("outbox", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for id in ids {
            let item = PhotosOutboxWire.itemID(assetID: id).uuidString
            let refused = id != ids.first
            let entry = #"{"refusalPaced":\#(refused),"itemID":"\#(item)","assetID":"\#(id)","#
                + #""nextAttemptAt":820263770.84911,"queuedAt":820263770.84911,"#
                + #""capturedAt":"2026-12-01T10:00:00Z","attempts":\#(refused ? 1 : 0)}"#
            try Data(entry.utf8).write(to: folder.appendingPathComponent("\(item).json"))
            try Data([0xFF, 0xD8, 0x0A, 0xFF, 0xD9]).write(to: folder.appendingPathComponent("\(item).jpg"))
        }
    }

    private static func earlierCopies(in dir: URL) throws -> [String: Data] {
        let folder = dir.appendingPathComponent("outbox", isDirectory: true)
        var files: [String: Data] = [:]
        for name in names(in: folder) {
            files[name] = try Data(contentsOf: folder.appendingPathComponent(name))
        }
        return files
    }

    private static func names(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    @MainActor private static func savePhotosState(
        _ dir: URL,
        _ change: (inout PhotosLibraryDocument) -> Void = { _ in }
    ) {
        let store = PhotosLibraryStore(fileURL: dir.appendingPathComponent("state/state.json"))
        store.document.everEnabled = true
        store.document.enabled = true
        store.document.scanComplete = true
        store.document.lastFullScanAt = Date().addingTimeInterval(-60)
        change(&store.document)
        store.save()
    }

    private static func setMode(_ mode: Int, _ urls: URL...) throws {
        for url in urls {
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        }
    }

    /// Gives back what a test took away, so everything in a folder can be read and removed.
    private static func restoreAccess(_ url: URL) {
        try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: url.path)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        for name in names(in: url) { restoreAccess(url.appendingPathComponent(name)) }
    }

    private static func removeQueueDir(_ dir: URL) {
        restoreAccess(dir)
        try? FileManager.default.removeItem(at: dir)
    }

    @Test func sendQueueHoldsOnlyThePairedJournalsCopies() async throws {
        let dir = try Self.makeTempDir("queue-paired")
        defer { Self.removeQueueDir(dir) }
        try await Self.leaveQueued(["old-1"], for: Self.journalA, in: dir)

        let paired = OSAllocatedUnfairLock<String?>(initialState: Self.journalB)
        let server = Self.queueServer()
        let outbox = Self.makeQueue(dir, server) { paired.withLock { $0 } }
        #expect(await outbox.awaitSpoolLoaded())
        #expect(await outbox.depth() == 0)
        #expect(await outbox.holds(assetID: "old-1") == false)
        try await outbox.stage(Self.queueCopy("new-1"))
        await outbox.kick()
        #expect(Self.sent(server) == ["new-1"])

        // The other journal's copies wait for that journal.
        paired.withLock { $0 = Self.journalA }
        #expect(await outbox.awaitSpoolLoaded())
        #expect(await outbox.depth() == 1)
        await outbox.kick()
        #expect(Self.sent(server) == ["new-1", "old-1"])
    }

    /// The pairing is read before a drain, before each copy, and twice as its upload starts.
    @Test(arguments: 0...3) func copyIsSentOnlyWhileItsJournalIsPaired(readsBeforeTheChange: Int) async throws {
        let dir = try Self.makeTempDir("queue-send")
        defer { Self.removeQueueDir(dir) }
        try await Self.leaveQueued(["old-1"], for: Self.journalA, in: dir)

        let readsLeft = OSAllocatedUnfairLock<Int?>(initialState: nil)
        let server = Self.queueServer()
        let outbox = Self.makeQueue(dir, server) {
            readsLeft.withLock { left in
                guard let count = left else { return Self.journalA }
                left = count - 1
                return count > 0 ? Self.journalA : Self.journalB
            }
        }
        #expect(await outbox.awaitSpoolLoaded())
        readsLeft.withLock { $0 = readsBeforeTheChange }
        await outbox.kick()
        #expect(Self.sent(server).isEmpty)
        #expect(await outbox.depth() == 1)
    }

    @Test func eachCopyInADrainNeedsItsJournalPaired() async throws {
        let dir = try Self.makeTempDir("queue-between")
        defer { Self.removeQueueDir(dir) }
        try await Self.leaveQueued(["old-1", "old-2"], for: Self.journalA, in: dir)

        let paired = OSAllocatedUnfairLock<String?>(initialState: Self.journalA)
        let server = Self.queueServer(beforeReply: { paired.withLock { $0 = Self.journalB } })
        let outbox = Self.makeQueue(dir, server) { paired.withLock { $0 } }
        #expect(await outbox.awaitSpoolLoaded())
        await outbox.kick()
        #expect(Self.sent(server).count == 1)
        #expect(await outbox.depth() == 1)
    }

    @Test(arguments: [true, false]) func openingAnotherQueueEndsTheDrain(canBeListed: Bool) async throws {
        let dir = try Self.makeTempDir("queue-replaced")
        defer { Self.removeQueueDir(dir) }
        try await Self.leaveQueued(["old-1", "old-2"], for: Self.journalA, in: dir)
        try await Self.leaveQueued(["old-1"], for: Self.journalB, in: dir)
        let other = MacPhotosOutbox.folder(for: Self.journalB, in: dir)
        if !canBeListed { try Self.setMode(0o300, other) }

        let entered = OSAllocatedUnfairLock(initialState: false)
        let release = DispatchSemaphore(value: 0)
        let server = Self.queueServer(beforeReply: {
            let first = entered.withLock { seen in
                defer { seen = true }
                return !seen
            }
            if first { _ = release.wait(timeout: .now() + 10) }
        })
        let paired = OSAllocatedUnfairLock<String?>(initialState: Self.journalA)
        let outbox = Self.makeQueue(dir, server) { paired.withLock { $0 } }
        let waiting = OSAllocatedUnfairLock<Int?>(initialState: nil)
        await outbox.setOnWaitingChanged { count, _ in waiting.withLock { $0 = count } }
        #expect(await outbox.awaitSpoolLoaded())
        let drain = Task { await outbox.kick() }
        for _ in 0..<400 where !entered.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(entered.withLock { $0 })

        paired.withLock { $0 = Self.journalB }
        #expect(await outbox.awaitSpoolLoaded() == canBeListed)
        release.signal()
        await drain.value
        #expect(server.snapshotRequests().count == 1)
        #expect(await outbox.depth() == (canBeListed ? 1 : 0))
        for _ in 0..<400 where waiting.withLock({ $0 }) != (canBeListed ? 1 : 0) {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(waiting.withLock { $0 } == (canBeListed ? 1 : 0))

        // The other journal's copy of the same photo is still its own.
        try Self.setMode(0o755, other)
        #expect(Self.names(in: other).count == 2)
        #expect(await outbox.awaitSpoolLoaded())
        await outbox.kick()
        #expect(server.snapshotRequests().count == 2)
        #expect(await outbox.depth() == 0)
    }

    enum QueueFault: CaseIterable, Sendable { case nothing, cannotList, filesLocked }

    @Test(arguments: QueueFault.allCases) func clearedCopiesAreNeverSent(fault: QueueFault) async throws {
        let dir = try Self.makeTempDir("queue-cleared")
        defer { Self.removeQueueDir(dir) }
        try await Self.leaveQueued(["old-1"], for: Self.journalA, in: dir)
        let folder = MacPhotosOutbox.folder(for: Self.journalA, in: dir)

        let server = Self.queueServer()
        let outbox = Self.makeQueue(dir, server) { Self.journalA }
        #expect(await outbox.awaitSpoolLoaded())
        #expect(await outbox.depth() == 1)
        switch fault {
        case .nothing:
            break
        case .cannotList:
            try Self.setMode(0o300, folder, MacPhotosOutbox.queuesFolder(in: dir))
        case .filesLocked:
            for name in Self.names(in: folder) {
                try FileManager.default.setAttributes(
                    [.immutable: true],
                    ofItemAtPath: folder.appendingPathComponent(name).path
                )
            }
        }
        await outbox.clearAll()

        // Not for the same journal, and not after a relaunch.
        let relaunched = Self.makeQueue(dir, server) { Self.journalA }
        for queue in [outbox, relaunched] {
            #expect(await queue.awaitSpoolLoaded())
            #expect(await queue.depth() == 0)
            await queue.kick()
        }
        #expect(Self.sent(server).isEmpty)

        // What couldn't be deleted is deleted once it can be.
        #expect(Self.names(in: dir).count == (fault == .nothing ? 1 : 2))
        Self.restoreAccess(dir)
        await relaunched.deleteCleared()
        #expect(Self.names(in: dir) == ["send-queue"])
    }

    @Test(arguments: [false, true]) @MainActor
    func sendQueueStaysClosedUntilItsClearIsDone(relaunchedForAnotherJournal: Bool) async throws {
        let dir = try Self.makeTempDir("queue-owed")
        defer { Self.removeQueueDir(dir) }
        Self.savePhotosState(dir)
        try await Self.leaveQueued(["old-1"], for: Self.journalA, in: dir)

        var photos = QueueSource(dir, journal: Self.journalA)
        await photos.source.start()
        #expect(await photos.outbox.depth() == 1)
        let queues = MacPhotosOutbox.queuesFolder(in: dir)
        try Self.setMode(0o500, queues, dir)
        await photos.outbox.clearAll()
        if relaunchedForAnotherJournal {
            photos.source.shutdown()
            photos = QueueSource(dir, journal: Self.journalB)
            await photos.source.start()
        }
        photos.want(["new-1", "new-2", "new-3"])
        #expect(await photos.outbox.awaitSpoolLoaded() == false)
        await photos.source.tick()
        #expect(photos.media.exportCallCount == 0)
        #expect(photos.sent.isEmpty)

        try Self.setMode(0o755, dir, queues)
        await photos.source.tick()
        #expect(photos.sent == ["new-1", "new-2", "new-3"])
        #expect(await photos.outbox.depth() == 0)
        photos.source.shutdown()
    }

    @Test(arguments: [true, false]) @MainActor
    func sendQueueThatCannotOpenIsTriedAgain(folderExists: Bool) async throws {
        let dir = try Self.makeTempDir("queue-retry")
        defer { Self.removeQueueDir(dir) }
        Self.savePhotosState(dir)
        let locked: URL
        if folderExists {
            try await Self.leaveQueued(["old-1"], for: Self.journalA, in: dir)
            locked = MacPhotosOutbox.folder(for: Self.journalA, in: dir)
            try Self.setMode(0o300, locked)
        } else {
            locked = MacPhotosOutbox.queuesFolder(in: dir)
            try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
            try Self.setMode(0o500, locked)
        }

        let photos = QueueSource(dir, journal: Self.journalA)
        await photos.source.start()
        photos.want(["new-1", "new-2", "new-3"])
        #expect(await photos.outbox.awaitSpoolLoaded() == false)
        await photos.source.tick()
        #expect(photos.media.exportCallCount == 0)
        #expect(photos.sent.isEmpty)

        try Self.setMode(0o755, locked)
        await photos.source.tick()
        #expect(photos.sent == (folderExists ? ["old-1"] : []) + ["new-1", "new-2", "new-3"])
        photos.source.shutdown()
    }

    @Test @MainActor func pausedPhotosSendsWhatIsQueuedOnceThePairingReads() async throws {
        let dir = try Self.makeTempDir("queue-paused")
        defer { Self.removeQueueDir(dir) }
        Self.savePhotosState(dir) { $0.paused = true }
        try await Self.leaveQueued(["old-1"], for: Self.journalA, in: dir)

        let photos = QueueSource(dir, journal: nil)
        photos.transport.dashboardResult = .ok(Self.summary(state: "paused"))
        await photos.source.start()
        await photos.source.tick()
        #expect(photos.sent.isEmpty)
        #expect(Self.names(in: MacPhotosOutbox.folder(for: Self.journalA, in: dir)).count == 2)

        photos.paired.withLock { $0 = Self.journalA }
        await photos.source.tick()
        #expect(photos.sent == ["old-1"])
        photos.source.shutdown()
    }

    @Test(arguments: [false, true]) @MainActor
    func firstPassAfterANewPairingQueuesAndSends(copiesWereQueued: Bool) async throws {
        let dir = try Self.makeTempDir("queue-new-pairing")
        defer { Self.removeQueueDir(dir) }
        if copiesWereQueued {
            Self.savePhotosState(dir)
            try await Self.leaveQueued(["old-1"], for: Self.journalA, in: dir)
        }

        let photos = QueueSource(dir, journal: Self.journalA)
        await photos.source.start()
        #expect(await photos.outbox.depth() == (copiesWereQueued ? 1 : 0))
        photos.paired.withLock { $0 = Self.journalB }
        await photos.source.restartFirstSetup()
        photos.want(["new-1"])
        await photos.source.turnOnOrScan()
        await photos.source.tick()
        #expect(photos.sent == ["new-1"])
        photos.source.shutdown()
    }

    @Test @MainActor func turningPhotosOffAndOnQueuesAfresh() async throws {
        let dir = try Self.makeTempDir("queue-off-on")
        defer { Self.removeQueueDir(dir) }
        Self.savePhotosState(dir)
        try await Self.leaveQueued(["old-1"], for: Self.journalA, in: dir)

        let photos = QueueSource(dir, journal: Self.journalA)
        await photos.source.start()
        #expect(await photos.outbox.depth() == 1)
        await photos.source.turnOff()
        #expect(await photos.outbox.depth() == 0)

        photos.transport.dashboardResult = .ok(Self.summary(state: "on", substate: "steady"))
        photos.want(["new-1"])
        await photos.source.turnOnOrScan()
        await photos.source.tick()
        #expect(photos.sent == ["new-1"])
        photos.source.shutdown()
    }

    /// The queue is cleared while the copy waits for the pairing to be read.
    @Test(arguments: [false, true]) func copyIsDroppedWhenItsQueueWasCleared(reopened: Bool) async throws {
        let dir = try Self.makeTempDir("queue-late-copy")
        defer { Self.removeQueueDir(dir) }

        let clearing = OSAllocatedUnfairLock<MacPhotosOutbox?>(initialState: nil)
        let outbox = Self.makeQueue(dir, Self.queueServer()) {
            let pending = clearing.withLock { pending in
                defer { pending = nil }
                return pending
            }
            if let pending {
                await pending.clearAll()
                if reopened { _ = await pending.awaitSpoolLoaded() }
            }
            return Self.journalA
        }
        #expect(await outbox.awaitSpoolLoaded())
        clearing.withLock { $0 = outbox }
        try await outbox.stage(Self.queueCopy("new-1"))
        #expect(await outbox.depth() == 0)
        #expect(Self.names(in: dir) == (reopened ? ["send-queue"] : []))
        #expect(Self.names(in: MacPhotosOutbox.folder(for: Self.journalA, in: dir)).isEmpty)
    }

    @Test func copyIsDroppedWhenAnotherJournalIsPaired() async throws {
        let dir = try Self.makeTempDir("queue-other-copy")
        defer { Self.removeQueueDir(dir) }

        let paired = OSAllocatedUnfairLock<String?>(initialState: Self.journalA)
        let outbox = Self.makeQueue(dir, Self.queueServer()) { paired.withLock { $0 } }
        #expect(await outbox.awaitSpoolLoaded())
        paired.withLock { $0 = Self.journalB }
        try await outbox.stage(Self.queueCopy("new-1"))
        #expect(await outbox.depth() == 0)
        #expect(Self.names(in: MacPhotosOutbox.folder(for: Self.journalA, in: dir)).isEmpty)
    }

    @Test @MainActor func exportFinishedAfterAClearIsNotQueued() async throws {
        let dir = try Self.makeTempDir("queue-late-export")
        defer { Self.removeQueueDir(dir) }
        Self.savePhotosState(dir)

        let photos = QueueSource(dir, journal: Self.journalA)
        await photos.source.start()
        let entered = OSAllocatedUnfairLock(initialState: false)
        let release = DispatchSemaphore(value: 0)
        photos.media.exportHandler = { _, _ in
            entered.withLock { $0 = true }
            _ = release.wait(timeout: .now() + 10)
            return .jpeg(Data([0xFF, 0xD8, 0xFF, 0xD9]))
        }
        photos.want(["new-1"])
        photos.engine.setForegroundActive(true)
        let pass = Task { await photos.engine.pollAndDeliverWantedCopies() }
        for _ in 0..<400 where !entered.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(entered.withLock { $0 })
        await photos.outbox.clearAll()
        release.signal()
        _ = await pass.value
        #expect(await photos.outbox.depth() == 0)
        await photos.outbox.kick()
        #expect(photos.sent.isEmpty)
        #expect(Self.names(in: dir) == ["state"])
        photos.source.shutdown()
    }

    /// The pairing changes while a photo the earlier journal asked for is still being exported.
    @Test @MainActor func aPassKeepsTheQueueItOpened() async throws {
        let dir = try Self.makeTempDir("queue-tick-during-export")
        defer { Self.removeQueueDir(dir) }
        Self.savePhotosState(dir)

        let photos = QueueSource(dir, journal: Self.journalA)
        await photos.source.start()
        let entered = OSAllocatedUnfairLock(initialState: false)
        let release = DispatchSemaphore(value: 0)
        photos.media.exportHandler = { _, _ in
            entered.withLock { $0 = true }
            _ = release.wait(timeout: .now() + 10)
            return .jpeg(Data([0xFF, 0xD8, 0xFF, 0xD9]))
        }
        photos.want(["new-1"])
        photos.engine.setForegroundActive(true)
        let pass = Task { await photos.engine.pollAndDeliverWantedCopies() }
        for _ in 0..<400 where !entered.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(entered.withLock { $0 })

        photos.want([])
        photos.paired.withLock { $0 = Self.journalB }
        let turn = Task { await photos.source.tick() }
        // Long enough for the tick to reach the queue. The other journal's folder shows it opened one.
        let other = MacPhotosOutbox.folder(for: Self.journalB, in: dir)
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: other.path) {
            try await Task.sleep(for: .milliseconds(5))
        }
        release.signal()
        _ = await pass.value
        await turn.value
        await photos.outbox.kick()
        #expect(photos.sent.isEmpty)
        #expect(await photos.outbox.holds(assetID: "new-1") == false)
        #expect(Self.names(in: other).isEmpty)
        photos.source.shutdown()
    }

    /// The app shuts its sources down for an update that then fails, and starts them again, while a
    /// photo is still being exported.
    @Test(arguments: [false, true])
    @MainActor func aFailedUpdateKeepsEachJournalsCopies(pairedWithAnother: Bool) async throws {
        let dir = try Self.makeTempDir("queue-failed-update")
        defer { Self.removeQueueDir(dir) }
        Self.savePhotosState(dir)
        try Self.leaveEarlierCopies(["old-1", "old-2"], in: dir)
        try await Self.leaveQueued(["new-1"], for: Self.journalA, in: dir)
        let before = try Self.earlierCopies(in: dir)
        #expect(before.count == 4)

        let photos = QueueSource(dir, journal: Self.journalA)
        await photos.source.start()
        let entered = OSAllocatedUnfairLock(initialState: false)
        let release = DispatchSemaphore(value: 0)
        photos.media.exportHandler = { _, _ in
            entered.withLock { $0 = true }
            _ = release.wait(timeout: .now() + 10)
            return .jpeg(Data([0xFF, 0xD8, 0xFF, 0xD9]))
        }
        photos.want(["new-2"])
        photos.engine.setForegroundActive(true)
        let pass = Task { await photos.engine.pollAndDeliverWantedCopies() }
        for _ in 0..<400 where !entered.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(entered.withLock { $0 })

        let app = AppState.forSnapshot()
        app.terminationDrainer = RecoveryDrainer()
        app.photosSource = photos.source
        await app.appQuitCoordinator.prepareForUpdaterInstall()
        if pairedWithAnother { photos.paired.withLock { $0 = Self.journalB } }
        await app.recoverAfterFailedUpdaterInstall()
        release.signal()
        _ = await pass.value
        #expect(photos.sent.isEmpty)
        #expect(await photos.outbox.holds(assetID: "new-2") == false)

        photos.want([])
        await photos.source.tick()
        #expect(photos.sent == (pairedWithAnother ? [] : ["new-1"]))
        #expect(await photos.outbox.depth() == 0)
        #expect(try Self.earlierCopies(in: dir) == before)

        // The other journal's copy still waits for that journal.
        photos.paired.withLock { $0 = Self.journalA }
        #expect(await photos.outbox.awaitSpoolLoaded())
        #expect(await photos.outbox.holds(assetID: "new-1") == pairedWithAnother)
        photos.source.shutdown()
    }

    /// What a tick waits for before it starts work: the library check with Photos on, also for a scan
    /// asked for during a pause; the journal's address with Photos off; and its first upload.
    enum TickWait: CaseIterable, Sendable { case library, askedScan, server, upload }
    enum AfterShutdown: CaseIterable, Sendable { case stays, startsAgain, startsWithAnotherJournal }

    /// Holds the first caller until it is released, and lets every later one through.
    private actor FirstCallHold {
        private(set) var isHeld = false
        private var released = false
        private var waiter: CheckedContinuation<Void, Never>?

        func pass() async {
            guard !isHeld, !released else { return }
            isHeld = true
            await withCheckedContinuation { waiter = $0 }
        }

        func release() {
            released = true
            waiter?.resume()
            waiter = nil
        }

        func waitUntilHeld() async throws {
            for _ in 0..<400 where !isHeld { try await Task.sleep(for: .milliseconds(5)) }
            try #require(isHeld)
        }
    }

    @MainActor private static func sourceHeld(
        at wait: TickWait, by hold: FirstCallHold, in dir: URL, runsLoop: Bool = false
    ) async throws -> QueueSource {
        if wait != .server { savePhotosState(dir) }
        if wait == .upload { try await leaveQueued(["new-1"], for: journalA, in: dir) }
        let photos = QueueSource(
            dir, journal: journalA,
            hasServerURL: {
                if wait == .server { await hold.pass() }
                return true
            },
            admitSend: {
                if wait == .upload { await hold.pass() }
                return true
            },
            runsLoop: runsLoop
        )
        if wait == .library || wait == .askedScan {
            photos.media.currentTokenHandler = {
                await hold.pass()
                return Data([1, 2, 3])
            }
        }
        photos.want(["new-2"])
        await photos.source.start()
        if wait == .askedScan {
            photos.paused.withLock { $0 = true }
            await photos.source.turnOnOrScan()
            photos.paused.withLock { $0 = false }
        }
        return photos
    }

    /// The tick is called directly, so nothing cancels it: it has to see the shutdown for itself, also
    /// after a failed update has started the source again.
    @Test(arguments: [TickWait.library, .askedScan, .server], AfterShutdown.allCases)
    @MainActor func aTickThatWaitedThroughAShutdownStartsNothing(wait: TickWait, after: AfterShutdown) async throws {
        let dir = try Self.makeTempDir("tick-shutdown")
        defer { Self.removeQueueDir(dir) }
        let hold = FirstCallHold()
        let photos = try await Self.sourceHeld(at: wait, by: hold, in: dir)
        let tick = Task { await photos.source.tick() }
        try await hold.waitUntilHeld()
        let asked = photos.transport.capabilityCheckCount

        photos.source.shutdown()
        if after == .startsWithAnotherJournal { photos.paired.withLock { $0 = Self.journalB } }
        if after != .stays { await photos.source.start() }
        await hold.release()
        await tick.value
        #expect(photos.transport.capabilityCheckCount == asked)
        #expect(photos.media.exportCallCount == 0)
        #expect(await photos.outbox.holds(assetID: "new-2") == false)
        #expect(photos.sent.isEmpty)

        // A tick that belongs to the new start works.
        await photos.source.tick()
        #expect((photos.transport.capabilityCheckCount > asked) == (after != .stays))
        #expect(photos.media.exportCallCount == (wait != .server && after != .stays ? 1 : 0))
        photos.source.shutdown()
    }

    @Test(arguments: TickWait.allCases)
    @MainActor func aTickThatWaitedWhileIntakeWasPausedStartsNothing(wait: TickWait) async throws {
        let dir = try Self.makeTempDir("tick-pause")
        defer { Self.removeQueueDir(dir) }
        let hold = FirstCallHold()
        let photos = try await Self.sourceHeld(at: wait, by: hold, in: dir)
        let tick = Task { await photos.source.tick() }
        try await hold.waitUntilHeld()
        let asked = photos.transport.capabilityCheckCount
        let read = photos.media.currentTokenCallCount

        photos.paused.withLock { $0 = true }
        await hold.release()
        await tick.value
        #expect(photos.transport.capabilityCheckCount == asked)
        #expect(photos.media.exportCallCount == 0)
        #expect(photos.media.scanCount == 0)
        #expect(photos.media.currentTokenCallCount == read)
        #expect(photos.sent == (wait == .upload ? ["new-1"] : []))
        // The tick left the engine in the background, where it starts nothing by itself.
        await photos.engine.foreground()
        #expect(photos.transport.capabilityCheckCount == asked)

        photos.paused.withLock { $0 = false }
        await photos.source.tick()
        #expect(photos.transport.capabilityCheckCount > asked)
        #expect(photos.media.scanCount == (wait == .askedScan ? 1 : 0))
        photos.source.shutdown()
    }

    /// The loop's own tick was cancelled with the loop, and the new loop waits for it to finish.
    @Test @MainActor func theLoopRunsAgainOnceAWaitingTickHasStopped() async throws {
        let dir = try Self.makeTempDir("tick-loop")
        defer { Self.removeQueueDir(dir) }
        let hold = FirstCallHold()
        let photos = try await Self.sourceHeld(at: .library, by: hold, in: dir, runsLoop: true)
        try await hold.waitUntilHeld()
        #expect(photos.source.workerTurnCountForTesting == 0)

        photos.source.shutdown()
        await photos.source.start()
        #expect(photos.media.exportCallCount == 0)
        await hold.release()
        for _ in 0..<400 where photos.source.workerTurnCountForTesting < 2 {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(photos.source.workerTurnCountForTesting == 2)
        #expect(photos.media.exportCallCount == 1)
        #expect(photos.sent == ["new-2"])
        photos.source.shutdown()
    }

    // MARK: requests while the Mac is paused

    /// An answer the server keeps back until the test gives it.
    private final class KeptAnswer: Sendable {
        let path: String
        let bodyContains: String?
        private let asked = OSAllocatedUnfairLock(initialState: false)
        private let answer = DispatchSemaphore(value: 0)

        init(_ path: String, bodyContains: String? = nil) {
            self.path = path
            self.bodyContains = bodyContains
        }

        static func batch(_ index: Int) -> KeptAnswer {
            KeptAnswer("scan/batch", bodyContains: #""batch_index":\#(index)"#)
        }

        var isAsked: Bool { asked.withLock { $0 } }
        func give() { answer.signal() }

        /// Only the first request waits.
        func keep() {
            let isFirst = asked.withLock { state in
                defer { state = true }
                return !state
            }
            if isFirst { _ = answer.wait(timeout: .now() + 20) }
        }
    }

    /// The real transport, engine and source against a stub server.
    @MainActor private final class PauseRig {
        static let root = "/app/devices/photos-library"
        static let capabilities = "/api/system/status"
        let media = StubPhotosMedia()
        let server = ObserverURLProtocolStore()
        let paired = OSAllocatedUnfairLock<String?>(initialState: MacPhotosLibraryTests.journalA)
        let paused = OSAllocatedUnfairLock(initialState: false)
        let syncPaused = OSAllocatedUnfairLock(initialState: false)
        /// Photos in the journal. A new scan turns it on.
        let journalState: OSAllocatedUnfairLock<String>
        let hold: MacPhotosPauseHold
        let transport: MacPhotosLibraryTransport
        let engine: PhotosLibraryEngine
        let source: MacPhotosLibrarySource

        init(
            _ dir: URL, on: Bool, scanned: Bool = true, keeping kept: [KeptAnswer] = [], wanted: [String] = [],
            runsLoop: Bool = true
        ) {
            journalState = OSAllocatedUnfairLock(initialState: on ? "on" : "off")
            let items = wanted.map { #"{"asset_id":"\#($0)","max_edge":512,"reason_kind":"chosen"}"# }
            for answer in kept {
                guard let bodyContains = answer.bodyContains else { continue }
                server.registerBodyRoute(
                    path: "\(Self.root)/\(answer.path)", bodyContains: bodyContains, body: "{}", beforeReply: { answer.keep() })
            }
            for state in ["on", "paused", "off"] {
                server.registerRoute(
                    matching: { [journalState] in
                        $0.url?.path == "/app/sources/photos/api/state" && journalState.withLock { $0 } == state
                    },
                    body: Self.summary(state)
                )
            }
            for (path, method, body) in [
                ("wanted", "GET", #"{"paused":false,"range":"all","wanted":[\#(items.joined(separator: ","))],"remaining":0}"#),
                ("status", "POST", "{}"),
                ("copy", "POST", #"{"status":"landed"}"#),
            ] {
                var beforeReply: (@Sendable () -> Void)?
                if let answer = kept.first(where: { $0.path == path }) {
                    beforeReply = { answer.keep() }
                }
                server.registerRoute(
                    path: "\(Self.root)/\(path)", method: method, body: body, beforeReply: beforeReply)
            }
            server.registerRoute(
                path: "\(Self.root)/scan/start", method: "POST", body: "{}",
                beforeReply: { [journalState] in journalState.withLock { $0 = "on" } })
            server.registerRoute(path: Self.capabilities, body: #"{"capabilities":["\#(PhotosLibraryWire.macCapability)"]}"#)
            server.registerRoute(path: "/app/sources/photos/api/turn-off", method: "POST", body: Self.summary("off"))
            server.registerRoute(matching: { $0.httpMethod == "POST" }, body: "{}")

            media.scanRows = (0..<4).map { MacPhotosLibraryTests.scanRow("a-\($0)") }
            media.scanRowsPerBatch = 1
            media.exportResult = .jpeg(Data([0xFF, 0xD8, 0xFF, 0xD9]))
            let adapter = MacPhotosMediaAdapter(inner: media, stateDirectory: dir, tokenValidator: { !$0.isEmpty })
            let store = PhotosLibraryStore(fileURL: dir.appendingPathComponent("state.json"))
            if on {
                store.document.everEnabled = true
                store.document.enabled = true
                store.document.scanComplete = scanned
                store.document.changeToken = Data([1])
                store.document.lastFullScanAt = scanned ? Date().addingTimeInterval(-60) : nil
                store.save()
            }
            hold = MacPhotosPauseHold(
                ownerPaused: { [paused] in paused.withLock { $0 } },
                pairedJournal: { [paired] in paired.withLock { $0 } }
            )
            transport = MacPhotosLibraryTransport(
                journal: UploadClient(sessionConfiguration: observerURLProtocolConfiguration(store: server)),
                serverURL: { "http://127.0.0.1:18421" },
                admitSend: { [syncPaused] in !syncPaused.withLock { $0 } },
                pauseHold: hold
            )
            engine = PhotosLibraryEngine(media: adapter, store: store, transport: transport, deviceKind: "mac")
            source = MacPhotosLibrarySource(
                engine: engine,
                media: adapter,
                pauseHold: hold,
                ownerPaused: { [paused] in paused.withLock { $0 } },
                paired: { true },
                syncPaused: { [syncPaused] in syncPaused.withLock { $0 } },
                runsLoop: runsLoop
            )
        }

        private static func summary(_ state: String) -> String {
            #"{"state":"\#(state)","substate":"","attention_reason":null,"choice":{"range":"all","can_widen":true},"#
                + #""progress":{"chosen_total":0,"arrived":0,"in_journal":0,"waiting_on_phone":0},"#
                + #""scan":{"items_checked":0,"items_total":0,"paused":false}}"#
        }

        /// The last part of each request's path, in order.
        var requests: [String] {
            server.snapshotRequests().map { request in
                guard let url = request.url else { return "" }
                return url.path == Self.capabilities ? "capabilities" : url.lastPathComponent
            }
        }

        /// Everything about photos: scans, changes, copies, and asking which are wanted.
        var automatic: [String] {
            requests.filter { ["start", "batch", "finish", "changes", "wanted", "copy"].contains($0) }
        }

        private func bodies(of name: String) -> [[String: Any]] {
            zip(requests, server.snapshotRequestBodyData()).compactMap { request, body in
                guard request == name, let body else { return nil }
                return try? JSONSerialization.jsonObject(with: body) as? [String: Any]
            }
        }

        var batches: [(scan: String, index: Int)] {
            bodies(of: "batch").map { ($0["scan_id"] as? String ?? "", $0["batch_index"] as? Int ?? -1) }
        }

        var copies: [String] { bodies(of: "copy").map { $0["asset_id"] as? String ?? "" } }

        func until(_ condition: () -> Bool) async throws {
            for _ in 0..<600 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
            try #require(condition())
        }

        /// Pauses the way the app does, while an answer is kept back, and then gives the answer.
        func pause(during kept: KeptAnswer) async throws {
            try await until { kept.isAsked }
            pause()
            try await Task.sleep(for: .milliseconds(50))
            kept.give()
        }

        func pause() {
            paused.withLock { $0 = true }
            source.nudge()
        }

        func resume() {
            paused.withLock { $0 = false }
            source.nudge()
        }
    }

    private static func scanRow(_ id: String) -> PhotosScanAssetRow {
        PhotosScanAssetRow(
            id: id, cloudId: nil, capturedAt: nil, modifiedAt: nil, mediaType: "image", width: 1, height: 1,
            duration: nil, favorite: false, hidden: false, edited: false, screenshot: false, livePhoto: false,
            panorama: false, hdr: false, depth: false, burstIdentifier: nil, representsBurst: false,
            burstSelection: 0, location: nil, albums: [], extended: nil
        )
    }

    /// Who started a scan decides whether the loop is busy with it. A scan started while Photos was off
    /// and settled runs with the engine in the background.
    enum ScanStart: CaseIterable, Sendable { case turningOn, turningOnOnceSettled, askedAgain, tick }

    @Test(arguments: ScanStart.allCases)
    @MainActor func aPausedScanCarriesOnWithItsNextBatch(startedBy start: ScanStart) async throws {
        let dir = try Self.makeTempDir("pause-scan")
        defer { try? FileManager.default.removeItem(at: dir) }
        let kept = [KeptAnswer.batch(0), .batch(1)]
        let rig = PauseRig(dir, on: start == .askedAgain || start == .tick, scanned: start != .tick, keeping: kept)
        await rig.source.start()
        if start != .tick {
            try await rig.until { rig.source.workerTurnCountForTesting == 1 }
            if start == .turningOnOnceSettled {
                rig.source.handleAvailabilityChange(.available)
                try await rig.until { rig.source.workerTurnCountForTesting == 2 }
            }
            Task { await rig.source.turnOnOrScan() }
        }
        try await rig.pause(during: kept[0])
        try await rig.until { rig.hold.isHolding }
        try await Task.sleep(for: .milliseconds(200))
        #expect(rig.batches.map(\.index) == [0])
        #expect(!rig.requests.contains("finish"))
        #expect(rig.engine.isScanning)
        // Asking for a check now changes nothing.
        await rig.source.checkNow()
        #expect(rig.engine.isScanning)

        let turns = rig.source.workerTurnCountForTesting
        rig.resume()
        try await rig.until { kept[1].isAsked }
        if start != .tick { try await rig.until { rig.source.workerTurnCountForTesting > turns } }
        kept[1].give()
        try await rig.until { !rig.engine.isScanning }
        #expect(rig.engine.document.scanComplete)
        #expect(rig.batches.map(\.index) == [0, 1, 2, 3])
        #expect(Set(rig.batches.map(\.scan)).count == 1)
        #expect(rig.requests.filter { $0 == "start" }.count == 1)
        #expect(rig.requests.filter { $0 == "finish" }.count == 1)
        #expect(rig.media.scanCount == 1)
        #expect(rig.engine.document.discoveryError == nil)
        #expect(rig.engine.document.fullRescanFailureCount == 0)
        rig.source.shutdown()
    }

    @Test @MainActor func pausedLibraryChangesAreSentOnceAfterwards() async throws {
        let dir = try Self.makeTempDir("pause-changes")
        defer { try? FileManager.default.removeItem(at: dir) }
        let kept = KeptAnswer("status")
        let rig = PauseRig(dir, on: true, keeping: [kept])
        let changes = PhotosMetadataChanges.delta(addedOrUpdated: [Self.scanRow("c-1")], removedIDs: [], token: Data([2]))
        rig.media.changesHandler = { $0 == Data([1]) ? changes : .delta(addedOrUpdated: [], removedIDs: [], token: $0) }
        await rig.source.start()
        try await rig.pause(during: kept)
        try await rig.until { rig.source.workerTurnCountForTesting > 0 }
        try await Task.sleep(for: .milliseconds(200))
        #expect(rig.media.changesCallCount == 1)
        #expect(rig.automatic.isEmpty)
        #expect(rig.engine.document.changeToken == Data([1]))

        rig.resume()
        try await rig.until { rig.automatic.contains("wanted") }
        #expect(rig.automatic.filter { $0 == "changes" }.count == 1)
        #expect(rig.engine.document.changeToken == Data([2]))
        #expect(rig.engine.document.discoveryError == nil)
        rig.source.shutdown()
    }

    /// A journal without the send queue's route gets copies directly. The first request named here is
    /// under way when the pause begins.
    @Test(arguments: ["status", "wanted", "copy"])
    @MainActor func pausedPhotosAreNeitherAskedForNorSent(underWay: String) async throws {
        let dir = try Self.makeTempDir("pause-copies")
        defer { try? FileManager.default.removeItem(at: dir) }
        let kept = KeptAnswer(underWay)
        let rig = PauseRig(dir, on: true, keeping: [kept], wanted: ["w-1", "w-2"])
        await rig.source.start()
        try await rig.pause(during: kept)
        try await rig.until { rig.source.workerTurnCountForTesting > 0 }
        try await Task.sleep(for: .milliseconds(200))
        #expect(rig.automatic == (underWay == "status" ? [] : underWay == "wanted" ? ["wanted"] : ["wanted", "copy"]))
        #expect(rig.engine.document.sentCount == (underWay == "copy" ? 1 : 0))

        rig.resume()
        try await rig.until { rig.copies.contains("w-2") }
        #expect(Set(rig.copies) == ["w-1", "w-2"])
        rig.source.shutdown()
    }

    /// What ends the scan a waiting batch belongs to, or makes it wrong to send.
    enum ScanEnd: CaseIterable, Sendable {
        case turnOff, photosPause, sleep, shutdown, newPairing
        case anotherJournal, accessWithdrawn, offInJournal, pausedInJournal, syncPause
        var endsAtOnce: Bool { [.turnOff, .photosPause, .sleep, .shutdown, .newPairing].contains(self) }
    }

    @Test(arguments: ScanEnd.allCases)
    @MainActor func aWaitingBatchIsNotSentOnceItsScanHasEnded(by end: ScanEnd) async throws {
        let dir = try Self.makeTempDir("pause-end")
        defer { try? FileManager.default.removeItem(at: dir) }
        let kept = KeptAnswer.batch(0)
        let rig = PauseRig(dir, on: true, scanned: false, keeping: [kept])
        await rig.source.start()
        try await rig.pause(during: kept)
        try await rig.until { rig.hold.isHolding }
        let scan = try #require(rig.batches.first?.scan)

        switch end {
        case .turnOff: Task { await rig.source.turnOff() }
        case .photosPause: await rig.source.setTile(on: false)
        case .sleep: rig.source.handleSleepStateChange(sleeping: true)
        case .shutdown: rig.source.shutdown()
        case .newPairing: await rig.source.restartFirstSetup()
        case .anotherJournal: rig.paired.withLock { $0 = Self.journalB }
        case .accessWithdrawn: rig.media.accessValue = .denied
        case .offInJournal, .pausedInJournal:
            rig.journalState.withLock { $0 = end == .offInJournal ? "off" : "paused" }
            #expect(await rig.engine.refreshJournalState())
        case .syncPause: rig.syncPaused.withLock { $0 = true }
        }
        if end.endsAtOnce {
            try await rig.until { !rig.engine.isScanning }
        }
        if end == .turnOff {
            try await rig.until { rig.requests.contains("turn-off") }
        }
        // Off reaches the journal while the Mac is still paused.
        #expect(rig.requests.contains("turn-off") == (end == .turnOff))

        rig.resume()
        try await rig.until { !rig.hold.isHolding }
        try await Task.sleep(for: .milliseconds(200))
        #expect(rig.batches.filter { $0.scan == scan }.map(\.index) == [0])
        rig.source.shutdown()
    }

    /// The engine is in the background here, so turning Photos on changes only the scan.
    @Test @MainActor func aWaitingBatchIsNotSentOnceTheOwnerHasAskedPhotosToContinue() async throws {
        let dir = try Self.makeTempDir("pause-continue")
        defer { try? FileManager.default.removeItem(at: dir) }
        let kept = KeptAnswer.batch(0)
        let rig = PauseRig(dir, on: false, keeping: [kept])
        await rig.source.start()
        try await rig.until { rig.source.workerTurnCountForTesting == 1 }
        rig.source.handleAvailabilityChange(.available)
        try await rig.until { rig.source.workerTurnCountForTesting == 2 }
        Task { await rig.source.turnOnOrScan() }
        try await rig.pause(during: kept)
        try await rig.until { rig.hold.isHolding }
        let scan = try #require(rig.batches.first?.scan)

        await rig.source.setTile(on: true)
        try await rig.until { !rig.engine.isScanning }
        rig.resume()
        try await Task.sleep(for: .milliseconds(200))
        #expect(rig.batches.filter { $0.scan == scan }.map(\.index) == [0])
        rig.source.shutdown()
    }

    /// What can stop the owner's new scan while it still waits to begin, so that the journal never
    /// heard of it.
    enum BeforeStart: CaseIterable, Sendable { case sleep, syncPause }

    @Test(arguments: BeforeStart.allCases)
    @MainActor func aScanThatNeverBeganRunsOnceItMay(after stop: BeforeStart) async throws {
        let dir = try Self.makeTempDir("pause-sleep")
        defer { try? FileManager.default.removeItem(at: dir) }
        let reading = FirstCallHold()
        let rig = PauseRig(dir, on: false)
        rig.media.scanHandler = { await reading.pass() }
        await rig.source.start()
        try await rig.until { rig.source.workerTurnCountForTesting == 1 }
        Task { await rig.source.turnOnOrScan() }
        try await reading.waitUntilHeld()
        rig.pause()
        await reading.release()
        try await rig.until { rig.hold.isHolding }
        #expect(!rig.requests.contains("start"))

        switch stop {
        case .sleep: rig.source.handleSleepStateChange(sleeping: true)
        case .syncPause:
            rig.syncPaused.withLock { $0 = true }
            await rig.source.checkNow()
        }
        try await rig.until { !rig.engine.isScanning }
        rig.syncPaused.withLock { $0 = false }
        rig.source.handleSleepStateChange(sleeping: false)
        try await Task.sleep(for: .milliseconds(100))
        #expect(!rig.requests.contains("start"))

        rig.resume()
        try await rig.until { rig.engine.document.scanComplete }
        #expect(rig.requests.filter { $0 == "start" }.count == 1)
        #expect(rig.batches.map(\.index) == [0, 1, 2, 3])
        rig.source.shutdown()
    }

    /// While a library switch is being checked, a tick looks for changes first and then runs a pass.
    @Test @MainActor func noPassFollowsALibraryCheckThatAPauseInterrupted() async throws {
        let dir = try Self.makeTempDir("pause-switch")
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("armedAt=\(Date().timeIntervalSince1970)".utf8)
            .write(to: dir.appendingPathComponent("switch-guard.flag"))
        let kept = KeptAnswer("wanted")
        let rig = PauseRig(dir, on: true, keeping: [kept])
        await rig.source.start()
        try await rig.until { kept.isAsked }
        let before = rig.requests.filter { $0 == "status" }.count
        try await rig.pause(during: kept)
        try await rig.until { rig.source.workerTurnCountForTesting > 0 }
        try await Task.sleep(for: .milliseconds(200))
        #expect(rig.requests.filter { $0 == "status" }.count == before)

        rig.resume()
        try await rig.until { rig.requests.filter { $0 == "status" }.count > before }
        rig.source.shutdown()
    }

    @Test @MainActor func theOwnersChoicesAreNotHeld() async throws {
        let dir = try Self.makeTempDir("pause-choices")
        defer { try? FileManager.default.removeItem(at: dir) }
        let rig = PauseRig(dir, on: true, runsLoop: false)
        rig.paused.withLock { $0 = true }
        try await rig.transport.postPause()
        try await rig.transport.postResume()
        _ = try await rig.transport.postTurnOff()
        #expect(rig.requests == ["pause", "resume", "turn-off"])
    }

    /// Finding the journal takes a while, so the pause is read before and after it.
    @Test @MainActor func aRequestReadsThePauseAgainOnceItHasFoundTheJournal() async throws {
        let paused = OSAllocatedUnfairLock(initialState: false)
        let wanted = OSAllocatedUnfairLock(initialState: true)
        let hold = MacPhotosPauseHold(ownerPaused: { paused.withLock { $0 } }, pairedJournal: { Self.journalA })
        hold.isStillWanted = { wanted.withLock { $0 } }
        #expect(try await hold.pass(.refuse) { 1 } == 1)
        await #expect(throws: CancellationError.self) {
            try await hold.pass(.refuse) { paused.withLock { $0 = true } }
        }
        paused.withLock { $0 = false }

        let found = OSAllocatedUnfairLock(initialState: 0)
        let waiting = Task {
            try await hold.pass(.wait) {
                if found.withLock({ $0 += 1; return $0 }) == 1 { paused.withLock { $0 = true } }
            }
        }
        for _ in 0..<400 where !hold.isHolding { try await Task.sleep(for: .milliseconds(5)) }
        #expect(hold.isHolding)
        paused.withLock { $0 = false }
        hold.recheck()
        try await waiting.value
        #expect(found.withLock { $0 } == 2)

        // A request that arrives after its scan has ended doesn't wait.
        paused.withLock { $0 = true }
        wanted.withLock { $0 = false }
        let late = Task { try await hold.pass(.wait) {} }
        try await Task.sleep(for: .milliseconds(50))
        #expect(!hold.isHolding)
        hold.endWork()
        await #expect(throws: CancellationError.self) { try await late.value }
    }

    @Test func queueWhoseFolderWasRemovedStillTakesCopies() async throws {
        let dir = try Self.makeTempDir("queue-folder-removed")
        defer { Self.removeQueueDir(dir) }
        let server = Self.queueServer()
        let outbox = Self.makeQueue(dir, server) { Self.journalA }
        #expect(await outbox.awaitSpoolLoaded())
        try FileManager.default.removeItem(at: MacPhotosOutbox.queuesFolder(in: dir))
        try await outbox.stage(Self.queueCopy("new-1"))
        #expect(await outbox.depth() == 1)
        await outbox.kick()
        #expect(Self.sent(server) == ["new-1"])
    }

    /// Off is saved while the queue is still busy, so a stop at that point finds it saved.
    @Test @MainActor func turnOffIsSavedBeforeAnythingIsRemoved() async throws {
        let dir = try Self.makeTempDir("queue-off-first")
        defer { Self.removeQueueDir(dir) }
        Self.savePhotosState(dir)
        try Self.leaveEarlierCopies(["old-2"], in: dir)

        enum Hold { case none, next, held }
        let hold = OSAllocatedUnfairLock(initialState: Hold.none)
        let release = DispatchSemaphore(value: 0)
        let photos = QueueSource(dir, journal: Self.journalA, now: {
            let holds = hold.withLock { state in
                guard state == .next else { return false }
                state = .held
                return true
            }
            if holds { _ = release.wait(timeout: .now() + 10) }
            return Date()
        })
        await photos.source.start()
        hold.withLock { $0 = .next }
        let clearing = Task { await photos.outbox.clearQueued() }
        for _ in 0..<400 where hold.withLock({ $0 != .held }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(hold.withLock { $0 == .held })

        let turnOff = Task { await photos.source.turnOff() }
        let state = dir.appendingPathComponent("state/state.json")
        for _ in 0..<400 where PhotosLibraryStore(fileURL: state).document.enabled {
            try await Task.sleep(for: .milliseconds(5))
        }
        let saved = PhotosLibraryStore(fileURL: state).document
        #expect(!saved.enabled)
        #expect(saved.pendingJournalTurnOff)
        #expect(try Self.earlierCopies(in: dir).count == 2)

        release.signal()
        await clearing.value
        await turnOff.value
        #expect(try Self.earlierCopies(in: dir).isEmpty)
        photos.source.shutdown()
    }

    @Test @MainActor func earlierVersionsCopiesStayOutOfTheQueue() async throws {
        let dir = try Self.makeTempDir("queue-earlier")
        defer { Self.removeQueueDir(dir) }
        Self.savePhotosState(dir)
        try Self.leaveEarlierCopies(["old-1", "old-2"], in: dir)
        try await Self.leaveQueued(["new-1"], for: Self.journalA, in: dir)
        let before = try Self.earlierCopies(in: dir)
        #expect(before.count == 4)

        let photos = QueueSource(dir, journal: Self.journalA)
        await photos.source.start()
        #expect(await photos.outbox.depth() == 1)
        #expect(await photos.outbox.holds(assetID: "old-1") == false)

        // The journal asks for one of the same photos: it gets a fresh copy.
        let fresh = Data([0xFF, 0xD8, 0x0B, 0x0B, 0xFF, 0xD9])
        photos.media.exportResult = .jpeg(fresh)
        photos.want(["old-1"])
        await photos.source.tick()
        #expect(photos.sent == ["new-1", "old-1"])
        let body = try #require(photos.sentBodies.last ?? nil)
        #expect(body.range(of: fresh) != nil)
        #expect(await photos.outbox.depth() == 0)
        #expect(try Self.earlierCopies(in: dir) == before)
        photos.source.shutdown()
    }

    enum SavedPhotosState: CaseIterable, Sendable { case on, off, turningOff, unreadable }

    /// A saved Off is finished at launch. State that can't be read decides nothing.
    @Test(arguments: SavedPhotosState.allCases) @MainActor
    func launchFollowsTheSavedState(saved: SavedPhotosState) async throws {
        let dir = try Self.makeTempDir("queue-launch")
        defer { Self.removeQueueDir(dir) }
        Self.savePhotosState(dir) { state in
            guard saved == .off || saved == .turningOff else { return }
            state.enabled = false
            state.scanComplete = false
            state.pendingJournalTurnOff = saved == .turningOff
        }
        if saved == .unreadable {
            try Data("not json".utf8).write(to: dir.appendingPathComponent("state/state.json"))
        }
        try Self.leaveEarlierCopies(["old-2"], in: dir)
        try await Self.leaveQueued(["old-1"], for: Self.journalA, in: dir)
        let cleared = dir.appendingPathComponent("cleared-1", isDirectory: true)
        try FileManager.default.createDirectory(at: cleared, withIntermediateDirectories: true)

        let photos = QueueSource(dir, journal: Self.journalA)
        if saved != .on { photos.transport.dashboardResult = .ok(Self.summary(state: "off", substate: "off")) }
        await photos.source.start()
        #expect(!FileManager.default.fileExists(atPath: cleared.path))
        let queues = MacPhotosOutbox.queuesFolder(in: dir)
        let queueIsKept = saved == .on || saved == .unreadable
        #expect(FileManager.default.fileExists(atPath: queues.path) == queueIsKept)
        #expect(try Self.earlierCopies(in: dir).count == (saved == .turningOff ? 0 : 2))
        await photos.source.tick()
        #expect(photos.sent == (saved == .on ? ["old-1"] : []))
        photos.source.shutdown()
    }

    enum PhotosOff: CaseIterable, Sendable { case confirmedHere, confirmedWithUnreadableState, reportedByTheJournal }

    @Test(arguments: PhotosOff.allCases) @MainActor
    func onlyAConfirmedTurnOffDiscardsEarlierCopies(off: PhotosOff) async throws {
        let dir = try Self.makeTempDir("queue-turn-off")
        defer { Self.removeQueueDir(dir) }
        Self.savePhotosState(dir)
        if off == .confirmedWithUnreadableState {
            try Data("not json".utf8).write(to: dir.appendingPathComponent("state/state.json"))
        }
        try Self.leaveEarlierCopies(["old-2"], in: dir)
        try await Self.leaveQueued(["old-1"], for: Self.journalA, in: dir)

        let photos = QueueSource(dir, journal: Self.journalA)
        await photos.source.start()
        if off == .reportedByTheJournal {
            // Its queued copy isn't sent before the report: the pairing reads as absent until then.
            photos.paired.withLock { $0 = nil }
            photos.transport.dashboardResult = .ok(Self.summary(state: "off", substate: "off"))
            await photos.source.tick()
        } else {
            await photos.source.turnOff()
        }
        #expect(!photos.engine.document.enabled)
        #expect(photos.sent.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: MacPhotosOutbox.queuesFolder(in: dir).path))
        #expect(try Self.earlierCopies(in: dir).count == (off == .reportedByTheJournal ? 2 : 0))
        photos.source.shutdown()
    }

    @Test @MainActor func journalWithoutTheIngestRouteStillGetsCopies() async throws {
        let dir = try Self.makeTempDir("queue-copy-route")
        defer { Self.removeQueueDir(dir) }
        Self.savePhotosState(dir)

        let photos = QueueSource(dir, journal: Self.journalA, capabilities: [PhotosLibraryWire.macCapability])
        await photos.source.start()
        photos.want(["new-1"])
        await photos.source.tick()
        #expect(photos.transport.postedStatuses.map(\.assetID) == ["new-1"])
        #expect(photos.sent.isEmpty)
        photos.source.shutdown()
    }
}
