// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CryptoKit
import Foundation
import MacTestSupport
import os
import SolstoneCore
import SolstonePhotosCore
import SolstoneSPL
import Testing
@testable import solstone

@Suite("Quiet connected status lanes", .serialized)
struct QuietConnectedStatusTests {
    private let store = ObserverURLProtocolStore()

    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("solstone-quiet-status-\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func makeSegmentDir(
        root: URL,
        day: String = "2026-12-13",
        segment: String,
        files: [String: Data]
    ) throws -> URL {
        let dir = root
            .appendingPathComponent(day, isDirectory: true)
            .appendingPathComponent(segment, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, data) in files {
            try data.write(to: dir.appendingPathComponent(name))
        }
        return dir
    }

    /// Creates a snapshot `AppState` whose baseline delivery outcome is `.delivered` so
    /// `showsNothingWaiting` starts `false` and each source signal can be verified in isolation.
    @MainActor
    func makeDeliveredAppState() -> (appState: AppState, pairing: StoredPairing, fingerprint: JournalConnectionFingerprint) {
        let stored = pairing()
        let identity = TunnelPairingIdentity(instanceID: stored.instanceID, fingerprint: stored.fingerprint)
        let fp = tunnelJournalConnectionFingerprint(for: identity)
        let deliveryStore = InMemoryLastJournalDeliveryStore()
        _ = deliveryStore.write(LastJournalDeliveryPayload(date: Date(), fingerprint: fp.value))
        var config = AppConfig()
        config.serviceMode = .external
        config.isScreenCaptureEnabled = false
        config.isMicrophoneCaptureEnabled = false
        config.isSystemAudioCaptureEnabled = false
        config.isTerminalEnabled = false
        let appState = AppState.forSnapshot(
            config: config,
            initialTunnelPairing: stored,
            lastDeliveryStore: deliveryStore,
            journalMarkConfirmationStore: InMemoryJournalMarkConfirmationStore(confirmedJournal: stored.instanceID)
        )
        appState.uploadCoordinator.refreshLastJournalDelivery()
        return (appState, stored, fp)
    }

    // MARK: - 1. Pure Status Lane Presentation & Precedence

    @Test func connectedStatusLanePrecedenceAndMenuStatusLine() {
        // Default connected: caught up, caught-up pill dot, menu appends caught-up lead.
        let caughtUp = DesktopStatusLeadPresentation.resolve(
            .connected,
            holdsUncountedMemories: false,
            showsNothingWaiting: false
        )
        #expect(caughtUp.connectedLane == .caughtUp)
        #expect(caughtUp.showsCaughtUpPillDot)
        #expect(!caughtUp.menuCaughtUpUnknown)
        #expect(menuStatusLine(.connected, caughtUpUnknown: caughtUp.menuCaughtUpUnknown) != JournalPill.connected.text)

        // Case 1 only: nothingWaiting lane, caught-up pill dot, menu suppresses caught-up lead.
        let nothingWaiting = DesktopStatusLeadPresentation.resolve(
            .connected,
            holdsUncountedMemories: false,
            showsNothingWaiting: true
        )
        #expect(nothingWaiting.connectedLane == .nothingWaiting)
        #expect(nothingWaiting.showsCaughtUpPillDot)
        #expect(nothingWaiting.menuCaughtUpUnknown)
        #expect(menuStatusLine(.connected, caughtUpUnknown: nothingWaiting.menuCaughtUpUnknown) == JournalPill.connected.text)

        // Case 3 only: holdsUncounted lane, hollow pill dot, menu suppresses caught-up lead.
        let holdsOnly = DesktopStatusLeadPresentation.resolve(
            .connected,
            holdsUncountedMemories: true,
            showsNothingWaiting: false
        )
        #expect(holdsOnly.connectedLane == .holdsUncounted)
        #expect(!holdsOnly.showsCaughtUpPillDot)
        #expect(holdsOnly.menuCaughtUpUnknown)
        #expect(menuStatusLine(.connected, caughtUpUnknown: holdsOnly.menuCaughtUpUnknown) == JournalPill.connected.text)

        // Precedence: holdsUncounted beats showsNothingWaiting.
        let both = DesktopStatusLeadPresentation.resolve(
            .connected,
            holdsUncountedMemories: true,
            showsNothingWaiting: true
        )
        #expect(both.connectedLane == .holdsUncounted)
        #expect(!both.showsCaughtUpPillDot)
        #expect(both.menuCaughtUpUnknown)

        // Non-connected pills never select a connected lane.
        let waiting = DesktopStatusLeadPresentation.resolve(
            .waiting(2),
            holdsUncountedMemories: true,
            showsNothingWaiting: true
        )
        #expect(waiting.connectedLane == nil)
        #expect(!waiting.showsCaughtUpPillDot)
        #expect(!waiting.menuCaughtUpUnknown)
    }

    // MARK: - 2. Recordings (SyncService + UploadCoordinator)

    @Test @MainActor func recordingsRefusedBlockedFailedFoldersAndRemoveUnwritten() async throws {
        store.reset()
        let root = try makeTempDir("recordings-refused")
        defer { try? FileManager.default.removeItem(at: root) }

        let dayFolder = "2026-12-13"
        let dayKey = "20261213"
        let idA = TunnelPairingIdentity(instanceID: "inst-rec-a", fingerprint: String(repeating: "a", count: 64))
        let fpA = tunnelJournalConnectionFingerprint(for: idA)
        let idB = TunnelPairingIdentity(instanceID: "inst-rec-b", fingerprint: String(repeating: "b", count: 64))
        let fpB = tunnelJournalConnectionFingerprint(for: idB)
        let currentIdentity = OSAllocatedUnfairLock<JournalIdentityRead>(initialState: .identified(fpA))

        // Empty .failed and post-delivery sealed .failed leftovers must NOT trigger hasRefusedSegments.
        _ = try makeSegmentDir(root: root, day: dayFolder, segment: "090000.failed", files: [:])
        _ = try makeSegmentDir(root: root, day: dayFolder, segment: "090500_300.failed", files: ["leftover.mp4": Data([1])])

        let deliveryStore = InMemoryLastJournalDeliveryStore()
        let storage = StorageManager(baseDirectory: root)
        let client = UploadClient(sessionConfiguration: observerURLProtocolConfiguration(store: store))
        let coordinator = UploadCoordinator(
            storageManager: storage,
            config: AppConfig(),
            client: client,
            resolver: HomeBaseURLResolver { .url("http://127.0.0.1:24891") },
            pairedIngestIdentity: idA,
            automaticSyncEnabled: true,
            lastContactStore: InMemoryLastSuccessfulJournalContactStore(),
            lastDeliveryStore: deliveryStore,
            journalIdentityProvider: { currentIdentity.withLock { $0 } }
        )
        await coordinator.refreshWaitingSnapshotFromDisk()
        #expect(!coordinator.hasRefusedSegments)
        #expect(coordinator.pendingCount == 0)

        // Add one received_not_written segment and one deterministic 422 refused segment.
        let unwrittenData = Data("unwritten-audio".utf8)
        let detData = Data("deterministic-audio".utf8)
        _ = try makeSegmentDir(root: root, day: dayFolder, segment: "100000_300", files: ["100000_300_audio.m4a": unwrittenData])
        _ = try makeSegmentDir(root: root, day: dayFolder, segment: "100500_300", files: ["100500_300_audio.m4a": detData])

        store.registerRoute(matching: { $0.httpMethod == "GET" }, statusCode: 200, body: #"{"protocol_version":3,"total":0,"items":[]}"#)
        store.registerBodyRoute(
            path: IngestProtocolV3.uploadPath,
            bodyContains: "100000_300",
            statusCode: 200,
            body: completeUploadResponseJSON(
                status: "ok",
                segment: "100000_300",
                descriptors: [("100000_300_audio.m4a", "100000_300_audio.m4a", UInt64(unwrittenData.count), sha256Hex(unwrittenData), "received_not_written")]
            )
        )
        store.registerBodyRoute(
            path: IngestProtocolV3.uploadPath,
            bodyContains: "100500_300",
            statusCode: 422,
            body: #"{"status":"error","reason_code":"unsupported_media"}"#
        )

        await coordinator.syncOnStartup()
        try await waitUntil { coordinator.status == .synced && coordinator.unwrittenSegments.count == 1 }
        #expect(coordinator.pendingCount == 0)
        #expect(coordinator.hasRefusedSegments)

        // Removing the unwritten segment keeps hasRefusedSegments true while the deterministic refused segment stays on disk.
        let removed = await coordinator.removeUnwritten(UnwrittenSegment(day: dayKey, segment: "100000_300"))
        #expect(removed == .removed)
        #expect(coordinator.unwrittenSegments.isEmpty)
        #expect(coordinator.hasRefusedSegments)

        // Switching to Journal B clears hasRefusedSegments and makes the remaining segment wait for Journal B.
        currentIdentity.withLock { $0 = .identified(fpB) }
        coordinator.updatePairedIngestIdentity(idB)
        #expect(!coordinator.hasRefusedSegments)
        await coordinator.refreshWaitingSnapshotFromDisk()
        #expect(!coordinator.hasRefusedSegments)
        #expect(coordinator.pendingCount == 1)

        // Remove the deterministic segment and verify a locally blocked (oversized) segment flips hasRefusedSegments.
        try FileManager.default.removeItem(at: root.appendingPathComponent("\(dayFolder)/100500_300"))
        let blockedDir = try makeSegmentDir(root: root, day: dayFolder, segment: "101000_300", files: ["101000_300_audio.m4a": Data("x".utf8)])
        let handle = try FileHandle(forWritingTo: blockedDir.appendingPathComponent("101000_300_audio.m4a"))
        try handle.truncate(atOffset: UInt64(IngestProtocolV3.maxPartBytes) + 1)
        try handle.close()

        await coordinator.syncOnStartup()
        try await waitUntil { coordinator.status == .synced && coordinator.hasRefusedSegments }
        #expect(coordinator.pendingCount == 0)
        #expect(coordinator.hasRefusedSegments)

        // AppState wiring: UploadCoordinator.hasRefusedSegments drives showsNothingWaiting even with capture sources off.
        _ = deliveryStore.write(LastJournalDeliveryPayload(date: Date(), fingerprint: fpB.value))
        coordinator.refreshLastJournalDelivery()
        #expect(coordinator.lastJournalDeliveryOutcome != .noDeliveryYet)
        var offConfig = AppConfig()
        offConfig.serviceMode = .external
        offConfig.isScreenCaptureEnabled = false
        offConfig.isMicrophoneCaptureEnabled = false
        offConfig.isSystemAudioCaptureEnabled = false
        let appState = AppState.forSnapshot(
            uploadCoordinator: coordinator,
            config: offConfig
        )
        #expect(appState.showsNothingWaiting)

        // Deleting the blocked segment clears hasRefusedSegments on rescan.
        try FileManager.default.removeItem(at: blockedDir)
        await coordinator.refreshWaitingSnapshotFromDisk()
        #expect(!coordinator.hasRefusedSegments)
        #expect(!appState.showsNothingWaiting)

        // Single received_not_written segment -> removeUnwritten clears hasRefusedSegments to false.
        let singleData = Data("single-unwritten".utf8)
        _ = try makeSegmentDir(root: root, day: dayFolder, segment: "101500_300", files: ["101500_300_audio.m4a": singleData])
        store.reset()
        store.registerRoute(matching: { $0.httpMethod == "GET" }, statusCode: 200, body: #"{"protocol_version":3,"total":0,"items":[]}"#)
        store.registerBodyRoute(
            path: IngestProtocolV3.uploadPath,
            bodyContains: "101500_300",
            statusCode: 200,
            body: completeUploadResponseJSON(
                status: "ok",
                segment: "101500_300",
                descriptors: [("101500_300_audio.m4a", "101500_300_audio.m4a", UInt64(singleData.count), sha256Hex(singleData), "received_not_written")]
            )
        )
        await coordinator.syncOnStartup()
        try await waitUntil { coordinator.unwrittenSegments == [UnwrittenSegment(day: dayKey, segment: "101500_300")] }
        #expect(coordinator.hasRefusedSegments)
        #expect(await coordinator.removeUnwritten(UnwrittenSegment(day: dayKey, segment: "101500_300")) == .removed)
        #expect(!coordinator.hasRefusedSegments)
    }

    // MARK: - 3. Mac Photos Library

    private final class MinimalPhotosMedia: PhotosLibraryMediaAccess, @unchecked Sendable {
        func photosAccess() -> PhotosAccessState { .full }
        func requestPhotosAccess() async -> PhotosAccessState { .full }
        func setPhotosLibraryObserving(_ on: Bool) {}
        func addPhotosLibraryOnChange(_ listener: @escaping @Sendable () -> Void) {}
        func libraryAvailability() -> PhotosLibraryAvailabilityState { .available }
        func addPhotosLibraryAvailabilityOnChange(_ listener: @escaping @Sendable (PhotosLibraryAvailabilityState) -> Void) {}
        func fetchSmartAlbumCatalog() async throws -> [PhotosSmartAlbumEntry] {
            [PhotosSmartAlbumEntry(id: "recents/L0/040", subtype: 209, title: "Recents", count: 0)]
        }
        func scanAllVisibleMetadata(
            batchSize: Int,
            onBatch: @escaping @Sendable (Int, [PhotosScanAssetRow], Int) async throws -> Void
        ) async throws -> PhotosFullScanSummary {
            PhotosFullScanSummary(totalItems: 0, earliestItemAt: nil, changeToken: Data([1, 2, 3]))
        }
        func fetchMetadataChanges(since token: Data?) async -> PhotosMetadataChanges {
            .delta(addedOrUpdated: [], removedIDs: [], token: Data([1, 2, 3]))
        }
        func currentPhotosChangeToken() async -> Data? { Data([1, 2, 3]) }
        func exportPhotoCopy(localIdentifier: String, cloudID: String?, maxEdge: Int, allowNetwork: Bool) async -> PhotosCopyExportResult { .failed }
    }

    private final class MinimalPhotosTransport: PhotosLibraryTransport, @unchecked Sendable {
        func checkCapability() async -> Bool? { true }
        func postScanStart(_ payload: PhotosScanStartPayload) async throws {}
        func postScanBatch(_ payload: PhotosScanBatchPayload) async throws {}
        func postScanFinish(_ payload: PhotosScanFinishPayload) async throws {}
        func postScanChanges(_ payload: PhotosScanChangesPayload) async throws {}
        func postStatus(_ payload: PhotosDeviceStatusPayload) async throws {}
        func fetchWanted(limit: Int) async throws -> PhotosWantedResponse {
            PhotosWantedResponse(paused: false, range: nil, wanted: [], remaining: 0)
        }
        func postCopy(_ payload: PhotosCopyUploadPayload) async throws -> PhotosCopyReceipt { .received }
        func fetchDashboardState() async -> PhotosJournalDashboardSummary? { nil }
        func fetchDashboardStateResult() async -> PhotosDashboardFetchResult { .failed }
        func postPause() async throws {}
        func postResume() async throws {}
        func postTurnOff() async throws -> PhotosJournalDashboardSummary? { nil }
    }

    @Test @MainActor func macPhotosColdStartRefusedCopyAndOffGating() async throws {
        let dir = try makeTempDir("mac-photos-refused")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Pre-seed enabled Photos state and a cold-start outbox containing 0 waiting + 1 refusalPaced entry.
        let storeURL = dir.appendingPathComponent("state.json")
        var doc = PhotosLibraryDocument()
        doc.enabled = true
        doc.everEnabled = true
        doc.scanComplete = true
        let photosStore = PhotosLibraryStore(fileURL: storeURL)
        photosStore.document = doc
        photosStore.save()

        let entryID = UUID()
        let refusedEntry = MacPhotosOutbox.QueuedEntry(
            itemID: entryID,
            assetID: "refused-asset-1",
            cloudID: nil,
            capturedAt: nil,
            senderOriginalSHA256: nil,
            queuedAt: Date(timeIntervalSince1970: 1_765_630_000),
            attempts: 1,
            nextAttemptAt: Date(timeIntervalSince1970: 1_765_716_400),
            refusalPaced: true
        )
        let queueFolder = MacPhotosOutbox.folder(for: "journal-photos", in: dir)
        try FileManager.default.createDirectory(at: queueFolder, withIntermediateDirectories: true)
        try JSONEncoder().encode(refusedEntry).write(to: queueFolder.appendingPathComponent("\(entryID.uuidString).json"))
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: queueFolder.appendingPathComponent("\(entryID.uuidString).jpg"))

        let outbox = MacPhotosOutbox(
            directory: dir,
            journal: UploadClient(),
            serverURL: { nil },
            admitSend: { false },
            capabilityCheck: { nil },
            pairedJournal: { "journal-photos" },
            onOutcome: { _, _ in },
            onAttention: { _ in }
        )
        let adapter = MacPhotosMediaAdapter(inner: MinimalPhotosMedia(), stateDirectory: dir, tokenValidator: { !$0.isEmpty })
        let engine = PhotosLibraryEngine(
            media: adapter,
            store: photosStore,
            transport: MinimalPhotosTransport(),
            deviceNameProvider: { "Mac" },
            deviceKind: "mac",
            allowICloudDownloadProvider: { false },
            outbox: outbox
        )
        let source = MacPhotosLibrarySource(
            engine: engine,
            media: adapter,
            outbox: outbox,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            runsLoop: false
        )

        // Cold-start start() must read BOTH depth (0) and hasRefusedCopy (true) without a zero-waiting bypass.
        await source.start()
        #expect(source.snapshot.photosWaiting == 0)
        #expect(source.snapshot.hasRefusedCopy)

        let (appState, _, _) = makeDeliveredAppState()
        #expect(!appState.showsNothingWaiting)
        appState.photosSource = source
        #expect(appState.showsNothingWaiting)

        // Clearing the outbox invokes onWaitingChanged with (0, false) and clears hasRefusedCopy even though waiting stayed 0.
        await outbox.clearAll()
        try await waitUntil { !source.snapshot.hasRefusedCopy }
        #expect(!source.snapshot.hasRefusedCopy)
        #expect(!appState.showsNothingWaiting)

        // Direct MacPhotosSnapshot.resolve gating on paired, document.enabled, and journal?.state != "off".
        let offJournal = PhotosJournalDashboardSummary(
            state: "off",
            substate: "off",
            attentionReason: nil,
            choice: .init(range: nil, canWiden: true),
            progress: .init(chosenTotal: 0, arrived: 0, inJournal: 0, waitingOnPhone: 0),
            scan: .init(itemsChecked: 0, itemsTotal: 0, paused: false)
        )
        let snapJournalOff = MacPhotosSnapshot.resolve(
            paired: true, access: .full, capability: .listed, availability: .available,
            document: doc, isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
            journal: offJournal, lastPromptResult: nil, ownerPaused: false, outboxHasRefusedCopy: true
        )
        #expect(!snapJournalOff.hasRefusedCopy)

        var disabledDoc = doc
        disabledDoc.enabled = false
        let snapDisabled = MacPhotosSnapshot.resolve(
            paired: true, access: .full, capability: .listed, availability: .available,
            document: disabledDoc, isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
            journal: nil, lastPromptResult: nil, ownerPaused: false, outboxHasRefusedCopy: true
        )
        #expect(!snapDisabled.hasRefusedCopy)

        let snapUnpaired = MacPhotosSnapshot.resolve(
            paired: false, access: .full, capability: .listed, availability: .available,
            document: doc, isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
            journal: nil, lastPromptResult: nil, ownerPaused: false, outboxHasRefusedCopy: true
        )
        #expect(!snapUnpaired.hasRefusedCopy)

        let snapOfflineDrive = MacPhotosSnapshot.resolve(
            paired: true, access: .full, capability: .listed, availability: .volumeOffline,
            document: doc, isScanning: false, isSyncingCopies: false, scanChecked: 0, scanTotal: 0,
            journal: nil, lastPromptResult: nil, ownerPaused: false, outboxHasRefusedCopy: true
        )
        #expect(snapOfflineDrive.hasRefusedCopy)
    }

    // MARK: - 4. Folders (Case 1 refusedInvalid / cantRead & Case 3 returning setup / cloud downloads)

    private final class CloudStubFolderReader: FolderSystemReading, @unchecked Sendable {
        private let base = FolderSourceMacReader()
        let placeholderPaths: Set<String>
        let unreadablePaths: Set<String>

        init(placeholderPaths: Set<String> = [], unreadablePaths: Set<String> = []) {
            self.placeholderPaths = placeholderPaths
            self.unreadablePaths = unreadablePaths
        }

        func homePath() -> String { base.homePath() }
        func checkFolderAccess(path: String) -> FolderWalkResult.RootStatus { base.checkFolderAccess(path: path) }
        func isThirdPartyStoragePath(_ path: String) -> Bool { false }
        func cloudProvider(for path: String) -> FolderCloudProvider { placeholderPaths.isEmpty ? .none : .icloud }
        func walk(rootPath: String, bookmark: Data?) -> FolderWalkResult {
            var res = base.walk(rootPath: rootPath, bookmark: bookmark)
            for i in res.files.indices where placeholderPaths.contains(res.files[i].relativePath) {
                res.files[i].isPlaceholder = true
            }
            return res
        }
        func probeFile(path: String, rootPath: String, bookmark: Data?) -> FolderFileProbe? { base.probeFile(path: path, rootPath: rootPath, bookmark: bookmark) }
        func readMetadata(path: String, canonicalRoot: String, isImage: Bool) -> (isScreenshot: Bool, platform: FolderPlatformMetadata?) {
            base.readMetadata(path: path, canonicalRoot: canonicalRoot, isImage: isImage)
        }
        func readAndHash(path: String, canonicalRoot: String, expectedDevice: UInt64?, expectedInode: UInt64?, maxInlineBytes: Int?) -> FolderFileReadResult? {
            if unreadablePaths.contains((path as NSString).lastPathComponent) { return nil }
            return base.readAndHash(path: path, canonicalRoot: canonicalRoot, expectedDevice: expectedDevice, expectedInode: expectedInode, maxInlineBytes: maxInlineBytes)
        }
        func stageFile(sourcePath: String, canonicalRoot: String, destinationURL: URL, expectedSHA256: String?, imageConversion: FolderImageConversion, maxImagePixels: Int64, maxBytes: Int64) -> FolderStagedFileResult {
            base.stageFile(sourcePath: sourcePath, canonicalRoot: canonicalRoot, destinationURL: destinationURL, expectedSHA256: expectedSHA256, imageConversion: imageConversion, maxImagePixels: maxImagePixels, maxBytes: maxBytes)
        }
        func fetchFromCloud(path: String, rootPath: String, bookmark: Data?, timeout: TimeInterval) -> FolderCloudFetchResult { .failed }
        func releaseCloudDownload(path: String, rootPath: String, bookmark: Data?, sizeBytes: Int64, modifiedMs: Int64) {}
        func isPackageDirectory(path: String, bookmark: Data?) -> Bool { false }
    }

    @Test func foldersRefusedInvalidClearingCantReadLegacyDecodeAndCase3HoldsBack() async throws {
        let base = try makeTempDir("folders-quiet-status")
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appendingPathComponent("Docs", isDirectory: true)
        let stateDir = base.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let noteURL = folder.appendingPathComponent("note.md")
        let t0 = Date(timeIntervalSince1970: 1_765_630_000)
        let tClosed1 = Date(timeIntervalSince1970: (floor(t0.timeIntervalSince1970 / 300) + 1) * 300)
        try Data("v1".utf8).write(to: noteURL)
        try FileManager.default.setAttributes([.modificationDate: t0], ofItemAtPath: noteURL.path)

        let engine = FolderSourceEngine(directory: stateDir, timeZone: { TimeZone(secondsFromGMT: 0)! })
        guard case .added(let id) = await engine.checkAndAddFolder(rawPath: folder.path, overlapContext: .init()) else {
            Issue.record("expected folder added")
            return
        }

        // Brand-new first-time setup (mode == .settingUp && !returning) must NOT set holdsBack.
        let initialSetup = await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: t0)
        #expect(!initialSetup.holdsUncounted)
        #expect(!initialSetup.hasRefusedItem)

        _ = await engine.selectSpan(id: id, span: .allOfIt)
        #expect(await engine.confirmFolder(id: id, now: t0))
        _ = await engine.scanAll(now: t0)

        // Deliver initial note cleanly.
        let firstUpload = try #require(await engine.nextDelivery(now: tClosed1, ownerPaused: false))
        await engine.recordAnswer(.delivered(), for: firstUpload, now: tClosed1)
        let afterClean = await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: tClosed1)
        #expect(!afterClean.hasRefusedItem)

        // Edit the already-delivered note and have the journal answer `.invalid`: must set hasRefusedItem == true!
        let tEdit1 = tClosed1.addingTimeInterval(10)
        let tClosed2 = Date(timeIntervalSince1970: (floor(tEdit1.timeIntervalSince1970 / 300) + 1) * 300)
        try Data("v2-bad-edit".utf8).write(to: noteURL)
        try FileManager.default.setAttributes([.modificationDate: tEdit1], ofItemAtPath: noteURL.path)
        _ = await engine.scanAll(now: tEdit1.addingTimeInterval(5))
        let badUpload = try #require(await engine.nextDelivery(now: tClosed2, ownerPaused: false))
        await engine.recordAnswer(.invalid, for: badUpload, now: tClosed2)

        let afterInvalid = await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: tClosed2)
        #expect(afterInvalid.sealedWaiting == 0)
        #expect(afterInvalid.hasRefusedItem)

        // 4a. Clear on subsequent file edit + clean delivery.
        let tEdit2 = tClosed2.addingTimeInterval(10)
        let tClosed3 = Date(timeIntervalSince1970: (floor(tEdit2.timeIntervalSince1970 / 300) + 1) * 300)
        try Data("v3-good-edit".utf8).write(to: noteURL)
        try FileManager.default.setAttributes([.modificationDate: tEdit2], ofItemAtPath: noteURL.path)
        _ = await engine.scanAll(now: tEdit2.addingTimeInterval(5))
        let afterEditClear = await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: tClosed3)
        #expect(!afterEditClear.hasRefusedItem)
        let goodUpload = try #require(await engine.nextDelivery(now: tClosed3, ownerPaused: false))
        await engine.recordAnswer(.delivered(), for: goodUpload, now: tClosed3)

        // Trigger .invalid again and verify clearing via updateKinds (turning notes off).
        let tEdit3 = tClosed3.addingTimeInterval(10)
        let tClosed4 = Date(timeIntervalSince1970: (floor(tEdit3.timeIntervalSince1970 / 300) + 1) * 300)
        try Data("v4-bad-kind".utf8).write(to: noteURL)
        try FileManager.default.setAttributes([.modificationDate: tEdit3], ofItemAtPath: noteURL.path)
        _ = await engine.scanAll(now: tEdit3.addingTimeInterval(5))
        let kindBadUpload = try #require(await engine.nextDelivery(now: tClosed4, ownerPaused: false))
        await engine.recordAnswer(.invalid, for: kindBadUpload, now: tClosed4)
        #expect(await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: tClosed4).hasRefusedItem)

        var kinds = FolderKinds.allOn
        kinds.notes = false
        #expect(await engine.updateKinds(id: id, kinds: kinds))
        #expect(!(await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: tClosed4).hasRefusedItem))

        // Re-enable notes, trigger .invalid again, and verify clearing on file removal.
        #expect(await engine.updateKinds(id: id, kinds: .allOn))
        let tEdit4 = tClosed4.addingTimeInterval(10)
        let tClosed5 = Date(timeIntervalSince1970: (floor(tEdit4.timeIntervalSince1970 / 300) + 1) * 300)
        try Data("v5-bad-remove".utf8).write(to: noteURL)
        try FileManager.default.setAttributes([.modificationDate: tEdit4], ofItemAtPath: noteURL.path)
        _ = await engine.scanAll(now: tEdit4.addingTimeInterval(5))
        let remBadUpload = try #require(await engine.nextDelivery(now: tClosed5, ownerPaused: false))
        await engine.recordAnswer(.invalid, for: remBadUpload, now: tClosed5)
        #expect(await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: tClosed5).hasRefusedItem)
        try FileManager.default.removeItem(at: noteURL)
        _ = await engine.scanAll(now: tClosed5.addingTimeInterval(5))
        #expect(!(await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: tClosed5.addingTimeInterval(5)).hasRefusedItem))

        // Verify turnOffFolder clears refusedInvalid and returning setup after turnOnFolder sets holdsBack when sealedWaiting == 0.
        let secondNote = folder.appendingPathComponent("second.md")
        let tSecond = tClosed5.addingTimeInterval(20)
        let tClosed6 = Date(timeIntervalSince1970: (floor(tSecond.timeIntervalSince1970 / 300) + 1) * 300)
        try Data("second-bad".utf8).write(to: secondNote)
        try FileManager.default.setAttributes([.modificationDate: tSecond], ofItemAtPath: secondNote.path)
        _ = await engine.scanAll(now: tSecond.addingTimeInterval(5))
        let secondUpload = try #require(await engine.nextDelivery(now: tClosed6, ownerPaused: false))
        await engine.recordAnswer(.invalid, for: secondUpload, now: tClosed6)
        #expect(await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: tClosed6).hasRefusedItem)

        #expect(await engine.turnOffFolder(id: id))
        let offSnap = await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: tClosed6)
        #expect(!offSnap.hasRefusedItem)
        #expect(!offSnap.holdsUncounted)

        #expect(await engine.turnOnFolder(id: id))
        let returningSnap = await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: tClosed6)
        #expect(returningSnap.sealedWaiting == 0)
        #expect(returningSnap.holdsUncounted)
        #expect(!returningSnap.hasRefusedItem)

        // Verify an independently authored pre-change ledger.json omitting `refusedInvalid` decodes cleanly,
        // and that excluded software packages with stale refusal flags are ignored by `hasRefusedItem`.
        let legacyStateDir = base.appendingPathComponent("state-legacy", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyStateDir, withIntermediateDirectories: true)
        let preChangeLedgerJSON = """
        {
          "v": 1,
          "folders": [
            {
              "id": "legacy-folder-1",
              "path": "\(folder.path)",
              "name": "Docs",
              "mode": "on",
              "files": {
                "legacy.md": {
                  "relPath": "legacy.md",
                  "device": 1,
                  "inode": 42,
                  "sizeBytes": 12,
                  "modifiedMs": 1765630000000,
                  "fileExtension": "md",
                  "kind": "notes",
                  "delivery": "content",
                  "deliveredToJournal": true,
                  "excludedBeforeSpan": false
                },
                "pkg/excluded.md": {
                  "relPath": "pkg/excluded.md",
                  "device": 1,
                  "inode": 43,
                  "sizeBytes": 16,
                  "modifiedMs": 1765630000000,
                  "fileExtension": "md",
                  "kind": "notes",
                  "delivery": "content",
                  "deliveredToJournal": true,
                  "excludedBeforeSpan": false,
                  "refusedContentHash": "stale-hash",
                  "excludedSoftwarePackage": true
                }
              },
              "pending": []
            }
          ]
        }
        """
        try Data(preChangeLedgerJSON.utf8).write(to: legacyStateDir.appendingPathComponent("ledger.json"))
        let legacyEngine = FolderSourceEngine(directory: legacyStateDir, timeZone: { TimeZone(secondsFromGMT: 0)! })
        let legacySnap = await legacyEngine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: tClosed6)
        #expect(legacySnap.folders.count == 1)
        #expect(!legacySnap.hasRefusedItem)

        // Verify a refused edit inside a software package clears when the package is retired.
        let pkgFolder = base.appendingPathComponent("PkgRetire", isDirectory: true)
        let pkgStateDir = base.appendingPathComponent("state-pkg-retire", isDirectory: true)
        try FileManager.default.createDirectory(at: pkgFolder.appendingPathComponent("pkg/cores", isDirectory: true), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: pkgFolder.appendingPathComponent("pkg/variants", isDirectory: true), withIntermediateDirectories: true)
        let pkgReadme = pkgFolder.appendingPathComponent("pkg/readme.md")
        for (rel, body) in [
            ("owner.md", "# owner\n"),
            ("pkg/boards.txt", "b"),
            ("pkg/platform.txt", "p"),
            ("pkg/cores/a.c", "c"),
            ("pkg/variants/b.h", "h"),
            ("pkg/readme.md", "# pkg v1\n"),
        ] {
            let fileURL = pkgFolder.appendingPathComponent(rel)
            try Data(body.utf8).write(to: fileURL)
            try FileManager.default.setAttributes([.modificationDate: t0], ofItemAtPath: fileURL.path)
        }
        let pkgEngine = FolderSourceEngine(directory: pkgStateDir, timeZone: { TimeZone(secondsFromGMT: 0)! })
        guard case .added(let pkgID) = await pkgEngine.checkAndAddFolder(rawPath: pkgFolder.path, overlapContext: .init()) else {
            Issue.record("expected software-package folder added")
            return
        }
        #expect(await pkgEngine.setIncludeSoftwarePackages(id: pkgID, on: true))
        _ = await pkgEngine.selectSpan(id: pkgID, span: .allOfIt)
        #expect(await pkgEngine.confirmFolder(id: pkgID, now: t0))
        _ = await pkgEngine.scanAll(now: t0)
        while let upload = await pkgEngine.nextDelivery(now: tClosed1, ownerPaused: false) {
            await pkgEngine.recordAnswer(.delivered(), for: upload, now: tClosed1)
        }
        #expect(!(await pkgEngine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: tClosed1).hasRefusedItem))

        // Edit pkg/readme.md and refuse it via .invalid.
        try Data("# pkg v2 refused\n".utf8).write(to: pkgReadme)
        try FileManager.default.setAttributes([.modificationDate: tEdit1], ofItemAtPath: pkgReadme.path)
        _ = await pkgEngine.scanAll(now: tEdit1.addingTimeInterval(5))
        let pkgBadUpload = try #require(await pkgEngine.nextDelivery(now: tClosed2, ownerPaused: false))
        await pkgEngine.recordAnswer(.invalid, for: pkgBadUpload, now: tClosed2)
        #expect(await pkgEngine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: tClosed2).hasRefusedItem)

        // Turning software packages off retires pkg/ and clears refusedInvalid + hasRefusedItem.
        #expect(await pkgEngine.setIncludeSoftwarePackages(id: pkgID, on: false))
        _ = await pkgEngine.scanAll(now: tClosed2.addingTimeInterval(5))
        let afterPkgRetire = await pkgEngine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: tClosed2.addingTimeInterval(5))
        #expect(!afterPkgRetire.hasRefusedItem)
        let pkgLedgerData = try Data(contentsOf: pkgStateDir.appendingPathComponent("ledger.json"))
        let pkgLedgerObj = try #require(try JSONSerialization.jsonObject(with: pkgLedgerData) as? [String: Any])
        let pkgFolders = try #require(pkgLedgerObj["folders"] as? [[String: Any]])
        let pkgFiles = try #require(pkgFolders.first?["files"] as? [String: [String: Any]])
        let retiredReadme = try #require(pkgFiles["pkg/readme.md"])
        #expect(retiredReadme["excludedSoftwarePackage"] as? Bool == true)
        #expect(retiredReadme["refusedInvalid"] == nil)
        #expect(retiredReadme["refusedContentHash"] == nil)

        // Verify cantRead triggers hasRefusedItem and resets on restartFirstSetup (alongside returning holdsBack).
        let cantReadFolder = base.appendingPathComponent("CantRead", isDirectory: true)
        let cantReadState = base.appendingPathComponent("state-cantread", isDirectory: true)
        try FileManager.default.createDirectory(at: cantReadFolder, withIntermediateDirectories: true)
        let lockedNote = cantReadFolder.appendingPathComponent("locked.md")
        try Data("secret".utf8).write(to: lockedNote)
        try FileManager.default.setAttributes([.modificationDate: t0], ofItemAtPath: lockedNote.path)
        let unreadableReader = CloudStubFolderReader(unreadablePaths: ["locked.md"])
        let cantReadEngine = FolderSourceEngine(directory: cantReadState, reader: unreadableReader, timeZone: { TimeZone(secondsFromGMT: 0)! })
        guard case .added(let crID) = await cantReadEngine.checkAndAddFolder(rawPath: cantReadFolder.path, overlapContext: .init()) else {
            Issue.record("expected cantRead folder added")
            return
        }
        _ = await cantReadEngine.selectSpan(id: crID, span: .allOfIt)
        #expect(await cantReadEngine.confirmFolder(id: crID, now: t0))
        _ = await cantReadEngine.scanAll(now: t0.addingTimeInterval(5))
        let crSnap = await cantReadEngine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: tClosed1)
        #expect(crSnap.folders.first?.cantRead == 1)
        #expect(crSnap.hasRefusedItem)

        await cantReadEngine.restartFirstSetup()
        let crAfterRestart = await cantReadEngine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: tClosed1)
        #expect(crAfterRestart.folders.first?.cantRead == 0)
        #expect(!crAfterRestart.hasRefusedItem)
        #expect(crAfterRestart.holdsUncounted)

        // Verify cloudWaitingToFetch holds ONLY when mode != .settingUp && mode != .off && downloadsFromCloudOn.
        let cloudFolder = base.appendingPathComponent("CloudDocs", isDirectory: true)
        let cloudState = base.appendingPathComponent("state-cloud", isDirectory: true)
        try FileManager.default.createDirectory(at: cloudFolder, withIntermediateDirectories: true)
        let evicted = cloudFolder.appendingPathComponent("evicted.md")
        try Data("cloud-body".utf8).write(to: evicted)
        try FileManager.default.setAttributes([.modificationDate: t0], ofItemAtPath: evicted.path)
        let cloudReader = CloudStubFolderReader(placeholderPaths: ["evicted.md"])
        let cloudEngine = FolderSourceEngine(directory: cloudState, reader: cloudReader, timeZone: { TimeZone(secondsFromGMT: 0)! })
        guard case .added(let cloudID) = await cloudEngine.checkAndAddFolder(rawPath: cloudFolder.path, overlapContext: .init()) else {
            Issue.record("expected cloud folder added")
            return
        }
        // First-time setup with downloadsFromCloudOn must NOT hold.
        _ = await cloudEngine.setDownloadsFromCloud(id: cloudID, on: true)
        let cloudSetupSnap = await cloudEngine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: t0)
        #expect(!cloudSetupSnap.holdsUncounted)

        _ = await cloudEngine.selectSpan(id: cloudID, span: .allOfIt)
        #expect(await cloudEngine.confirmFolder(id: cloudID, now: t0))
        _ = await cloudEngine.scanAll(now: t0.addingTimeInterval(5))
        let cloudOptedInSnap = await cloudEngine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: tClosed1)
        #expect(cloudOptedInSnap.folders.first?.cloudWaiting == 1)
        #expect(cloudOptedInSnap.sealedWaiting == 0)
        #expect(cloudOptedInSnap.holdsUncounted)

        // Turning downloadsFromCloud off stops holding on cloudWaiting.
        #expect(await cloudEngine.setDownloadsFromCloud(id: cloudID, on: false))
        let cloudOptedOutSnap = await cloudEngine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: tClosed1)
        #expect(cloudOptedOutSnap.folders.first?.cloudWaiting == 1)
        #expect(!cloudOptedOutSnap.holdsUncounted)
    }

    // MARK: - 5. Screenshots (Cloud-safe clearing, restartFirstSetup, returningSetup, legacy decode)

    private final class StubShotReader: ScreenshotReading, @unchecked Sendable {
        let look = FolderSyncLook()
        let folder = ScreenshotFolder(path: "/Users/test/Desktop", name: "Desktop", isDesktop: true)
        private let lock = NSLock()
        private var _files: [ScreenshotCandidate] = []
        var files: [ScreenshotCandidate] {
            get { lock.withLock { _files } }
            set { lock.withLock { _files = newValue } }
        }
        private var _onDownload: (@Sendable (ScreenshotCandidate) -> Void)?
        var onDownload: (@Sendable (ScreenshotCandidate) -> Void)? {
            get { lock.withLock { _onDownload } }
            set { lock.withLock { _onDownload = newValue } }
        }
        func systemFolder() -> ScreenshotFolder { folder }
        func homePath() -> String { "/Users/test" }
        func list(_ folder: ScreenshotFolder, now: Date) -> ScreenshotList { .files(files) }
        func startDownload(_ file: ScreenshotCandidate) throws {
            onDownload?(file)
        }
    }

    private final class StubShotTransport: ScreenshotTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var _answers: [FolderSyncAnswer] = []
        var answers: [FolderSyncAnswer] {
            get { lock.withLock { _answers } }
            set { lock.withLock { _answers = newValue } }
        }
        func capabilities(serverURL: String) async throws -> [String] { ["screenshots"] }
        func send(_ upload: ScreenshotUpload, serverURL: String, isCurrent: @Sendable () async -> Bool) async -> FolderSyncAnswer {
            lock.withLock {
                _answers.isEmpty ? .delivered : _answers.removeFirst()
            }
        }
    }

    @Test func screenshotsRefusedCloudSafeClearingReturningSetupAndLegacyDecode() async throws {
        let dir = try makeTempDir("screenshots-quiet-status")
        defer { try? FileManager.default.removeItem(at: dir) }

        let t0 = Date(timeIntervalSince1970: 1_765_630_000)
        func candidate(
            path: String = "/Users/test/Desktop/shot.png",
            hash: String? = "hash-1",
            unreadable: Bool = false,
            cloudOnly: Bool = false,
            fileID: UInt64? = 101
        ) -> ScreenshotCandidate {
            ScreenshotCandidate(
                path: path, marked: true, platformDate: t0, fileDate: t0,
                byteCount: 64, stable: true, header: ScreenshotBytes.pngHeader(width: 4, height: 4),
                sha256: cloudOnly || unreadable ? nil : hash, pixelCount: 16,
                unreadable: unreadable, fileExtension: "png", cloudOnly: cloudOnly, fileID: fileID
            )
        }

        let reader = StubShotReader()
        let transport = StubShotTransport()
        reader.files = [candidate(hash: "bad-hash")]
        transport.answers = [.invalid]

        let engine = ScreenshotEngine(directory: dir, reader: reader, transport: transport, timeZone: { TimeZone(secondsFromGMT: 0)! })
        // Brand-new first setup must NOT hold or report hasRefused.
        let beforeConfirm = await engine.allow(now: t0, pause: .running, paired: true)
        #expect(!beforeConfirm.holdsUncounted)
        #expect(!beforeConfirm.hasRefused)

        await engine.confirm(now: t0)
        let afterRefusal = await engine.tick(now: t0, pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        #expect(afterRefusal.waiting == 0)
        #expect(afterRefusal.hasRefused)
        #expect(!afterRefusal.holdsUncounted)

        // Cloud-evicted file still at item.path must PRESERVE .refused (never falsely clear to .deleted).
        reader.files = [candidate(hash: nil, cloudOnly: true)]
        let whileCloud = await engine.tick(now: t0.addingTimeInterval(10), pause: .running, serverURL: nil, paired: true, syncPaused: true)
        #expect(whileCloud.hasRefused)

        // Deleting the file from disk clears .refused -> .deleted -> hasRefused == false.
        reader.files = []
        let afterDelete = await engine.tick(now: t0.addingTimeInterval(20), pause: .running, serverURL: nil, paired: true, syncPaused: true)
        #expect(!afterDelete.hasRefused)

        // Unreadable file sets hasRefused, and becoming readable on the same fileID re-evaluates and delivers.
        reader.files = [candidate(path: "/Users/test/Desktop/unr.png", hash: nil, unreadable: true, fileID: 202)]
        let whileUnreadable = await engine.tick(now: t0.addingTimeInterval(30), pause: .running, serverURL: nil, paired: true, syncPaused: true)
        #expect(whileUnreadable.hasRefused)

        reader.files = [candidate(path: "/Users/test/Desktop/unr.png", hash: "readable-now", unreadable: false, fileID: 202)]
        transport.answers = [.delivered]
        let afterReadable = await engine.tick(now: t0.addingTimeInterval(40), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        #expect(!afterReadable.hasRefused)
        #expect(afterReadable.waiting == 0)

        // Refusal present before restartFirstSetup() is cleared, returningSetup becomes true, and showReturnNote stays false.
        reader.files = [candidate(path: "/Users/test/Desktop/refused-a.png", hash: "refused-a", fileID: 303)]
        transport.answers = [.invalid]
        let beforeRestart = await engine.tick(now: t0.addingTimeInterval(50), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        #expect(beforeRestart.hasRefused)

        await engine.restartFirstSetup(now: t0.addingTimeInterval(60))
        let afterRestart = await engine.snapshot(now: t0.addingTimeInterval(60), pause: .running, paired: true)
        #expect(!afterRestart.hasRefused)
        #expect(afterRestart.holdsUncounted)
        #expect(!afterRestart.showReturnNote)

        // A second re-pair before confirming must preserve returningSetup and holdsUncounted.
        await engine.restartFirstSetup(now: t0.addingTimeInterval(65))
        let afterSecondRestart = await engine.snapshot(now: t0.addingTimeInterval(65), pause: .running, paired: true)
        #expect(!afterSecondRestart.hasRefused)
        #expect(afterSecondRestart.holdsUncounted)
        #expect(!afterSecondRestart.showReturnNote)

        // Confirming clears returningSetup and holdsUncounted.
        await engine.confirm(now: t0.addingTimeInterval(70))
        transport.answers = [.delivered]
        let confirmedAgain = await engine.tick(now: t0.addingTimeInterval(70), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        #expect(!confirmedAgain.holdsUncounted)
        #expect(!confirmedAgain.hasRefused)

        // Turn off clears returningSetup; turning back on after wasOn sets returningSetup and holdsUncounted.
        await engine.turnOff()
        let turnedOff = await engine.snapshot(now: t0.addingTimeInterval(80), pause: .running, paired: true)
        #expect(!turnedOff.holdsUncounted)
        #expect(!turnedOff.hasRefused)

        await engine.turnBackOn(now: t0.addingTimeInterval(90))
        let turnedBackOn = await engine.snapshot(now: t0.addingTimeInterval(90), pause: .running, paired: true)
        #expect(turnedBackOn.holdsUncounted)
        #expect(!turnedBackOn.hasRefused)

        // Replaced cloud-slot .unreadable screenshot must clear to .deleted rather than staying stuck.
        let cloudSlotDir = try makeTempDir("screenshots-cloud-slot-replaced")
        defer { try? FileManager.default.removeItem(at: cloudSlotDir) }
        let cloudReader = StubShotReader()
        let cloudTransport = StubShotTransport()
        let (downloadEvents, downloadContinuation) = AsyncStream.makeStream(of: String.self)
        defer { downloadContinuation.finish() }
        cloudReader.onDownload = { downloadContinuation.yield($0.path) }
        let cloudPath = "/Users/test/Desktop/cloud-shot.png"
        cloudReader.files = [
            ScreenshotCandidate(
                path: cloudPath, marked: true, platformDate: t0, fileDate: t0,
                byteCount: 64, stable: true, header: Data(), sha256: nil, pixelCount: nil,
                unreadable: false, fileExtension: "png", cloudOnly: true, fileID: nil
            )
        ]
        let cloudEngine = ScreenshotEngine(
            directory: cloudSlotDir,
            reader: cloudReader,
            transport: cloudTransport,
            timeZone: { TimeZone(secondsFromGMT: 0)! },
            downloadTimeout: 10
        )
        _ = await cloudEngine.allow(now: t0, pause: .running, paired: true)
        await cloudEngine.confirm(now: t0)
        _ = await cloudEngine.tick(now: t0, pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        var downloadIter = downloadEvents.makeAsyncIterator()
        #expect(await downloadIter.next() == cloudPath)
        let cloudTimedOut = await cloudEngine.tick(now: t0.addingTimeInterval(15), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        #expect(cloudTimedOut.hasRefused)
        #expect(cloudTimedOut.unreadableLine != nil)

        // Replace at the same path with a different stable readable screenshot -> clears .unreadable and delivers replacement.
        cloudReader.files = [
            ScreenshotCandidate(
                path: cloudPath, marked: true, platformDate: t0.addingTimeInterval(20), fileDate: t0.addingTimeInterval(20),
                byteCount: 128, stable: true, header: ScreenshotBytes.pngHeader(width: 8, height: 8),
                sha256: "replacement-hash", pixelCount: 64, unreadable: false, fileExtension: "png",
                cloudOnly: false, fileID: nil
            )
        ]
        cloudTransport.answers = [.delivered]
        let afterCloudReplace = await cloudEngine.tick(now: t0.addingTimeInterval(25), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        #expect(!afterCloudReplace.hasRefused)
        #expect(afterCloudReplace.unreadableLine == nil)
        #expect(afterCloudReplace.waiting == 0)

        // Legacy ledger.json without `returningSetup` (and with a fileID-less .unreadable row replaced by a stable readable file) decodes and clears cleanly.
        let legacyDir = try makeTempDir("screenshots-legacy")
        defer { try? FileManager.default.removeItem(at: legacyDir) }
        let legacyPath = "/Users/test/Desktop/legacy-unr.png"
        let legacyJSON = """
        {"version":1,"consented":true,"enabled":true,"confirmed":true,"wasOn":true,"path":"/Users/test/Desktop","folderName":"Desktop","isDesktop":true,"ownerChose":false,"systemPathAtConsent":"/Users/test/Desktop","access":"ok","movedName":"Desktop","span":"last30Days","items":[{"id":"path:\(legacyPath)","path":"\(legacyPath)","outcome":"unreadable","capturedAt":\(t0.timeIntervalSinceReferenceDate),"byteCount":32,"inFrozen":true,"fileExtension":"png"}],"pauseWindows":[],"seenCandidates":[]}
        """
        try legacyJSON.write(to: legacyDir.appendingPathComponent("ledger.json"), atomically: true, encoding: .utf8)
        let legacyReader = StubShotReader()
        let legacyTransport = StubShotTransport()
        legacyReader.files = [
            ScreenshotCandidate(
                path: legacyPath, marked: true, platformDate: t0.addingTimeInterval(40), fileDate: t0.addingTimeInterval(40),
                byteCount: 96, stable: true, header: ScreenshotBytes.pngHeader(width: 6, height: 6),
                sha256: "legacy-replacement", pixelCount: 36, unreadable: false, fileExtension: "png",
                cloudOnly: false, fileID: nil
            )
        ]
        legacyTransport.answers = [.delivered]
        let legacyEngine = ScreenshotEngine(directory: legacyDir, reader: legacyReader, transport: legacyTransport)
        let legacyBeforeTick = await legacyEngine.snapshot(now: t0, pause: .running, paired: true)
        #expect(!legacyBeforeTick.holdsUncounted)
        #expect(legacyBeforeTick.hasRefused)
        let legacyAfterReplace = await legacyEngine.tick(now: t0.addingTimeInterval(45), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        #expect(!legacyAfterReplace.hasRefused)
        #expect(legacyAfterReplace.unreadableLine == nil)
    }

    // MARK: - 6. Obsidian (First setup vs returning setup, waitingForJournalUpdate, notOnDevice, setAside, tooLarge)

    private final class StubObsidianTransport: ObsidianJournalTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var _caps: [String] = ["obsidian_notes"]
        private var _vaults: [ObsidianJournalVault] = []
        private var _answers: [FolderSyncAnswer] = [.delivered]

        var caps: [String] {
            get { lock.withLock { _caps } }
            set { lock.withLock { _caps = newValue } }
        }
        var vaults: [ObsidianJournalVault] {
            get { lock.withLock { _vaults } }
            set { lock.withLock { _vaults = newValue } }
        }
        var answers: [FolderSyncAnswer] {
            get { lock.withLock { _answers } }
            set { lock.withLock { _answers = newValue } }
        }

        func capabilities(serverURL: String) async throws -> [String] { caps }
        func vaults(serverURL: String) async throws -> [ObsidianJournalVault] { vaults }
        func send(file: ObsidianOutboxFile, serverURL: String, stagingDirectory: URL, isCurrent: @Sendable () async -> Bool) async -> FolderSyncAnswer {
            lock.withLock { _answers.isEmpty ? .delivered : _answers.removeFirst() }
        }
    }

    @Test @MainActor func obsidianReturningSetupWaitingForUpdateNotOnDeviceSetAsideAndTooLarge() async throws {
        let base = try makeTempDir("obsidian-quiet-status")
        defer { try? FileManager.default.removeItem(at: base) }
        let vaultDir = base.appendingPathComponent("Notes", isDirectory: true)
        let storeDir = base.appendingPathComponent("store", isDirectory: true)
        try FileManager.default.createDirectory(at: vaultDir.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        let t0 = Date(timeIntervalSince1970: 1_765_630_000)
        let noteURL = vaultDir.appendingPathComponent("hello.md")
        try Data("hello note\n".utf8).write(to: noteURL)
        try FileManager.default.setAttributes([.modificationDate: t0], ofItemAtPath: noteURL.path)

        let clock = OSAllocatedUnfairLock(initialState: t0)
        let transport = StubObsidianTransport()
        transport.vaults = [ObsidianJournalVault(vault: "Notes", device: "other-mac", lastSyncedAt: nil)]

        let engine = ObsidianEngine(directory: storeDir, timeZone: { TimeZone(secondsFromGMT: 0)! })
        let source = ObsidianVaultSource(
            engine: engine,
            transport: transport,
            resolver: HomeBaseURLResolver { .url("http://127.0.0.1:9") },
            isHeld: { false },
            clock: { clock.withLock { $0 } },
            configURL: base.appendingPathComponent("none.json"),
            runsLoop: false
        )
        let (appState, _, _) = makeDeliveredAppState()
        appState.obsidianSource = source

        // Brand-new first setup (.settingUp and .needsConfirmation with 0 waiting) must NOT hold!
        await source.turnOn(vaultDir)
        #expect(source.phase == .settingUp)
        #expect(!source.isReturningSetup)
        #expect(!appState.holdsUncountedMemories)
        #expect(!appState.showsNothingWaiting)

        await source.tick()
        #expect(source.phase == .needsConfirmation)
        #expect(!source.isReturningSetup)
        #expect(!appState.holdsUncountedMemories)

        // Confirm vault and force an invalid answer so a file goes to aside/.
        transport.answers = [.invalid]
        await source.continueAfterAlreadySynced()
        clock.withLock { $0 = $0.addingTimeInterval(600) }
        await source.tick()
        #expect(source.phase == .on)
        #expect(source.snapshot.setAside == 1)
        #expect(appState.showsNothingWaiting)
        #expect(!appState.holdsUncountedMemories)

        // External deletion from aside/ clears setAside on the next snapshot/tick.
        let asideDir = storeDir.appendingPathComponent("aside", isDirectory: true)
        for child in try FileManager.default.contentsOfDirectory(at: asideDir, includingPropertiesForKeys: nil) {
            try FileManager.default.removeItem(at: child)
        }
        await source.tick()
        #expect(source.snapshot.setAside == 0)
        #expect(!appState.showsNothingWaiting)

        // Write a fresh note, set it aside again, and verify restartFirstSetup returns aside -> outbox and marks returningSetup.
        let secondNote = vaultDir.appendingPathComponent("second.md")
        let t2 = clock.withLock { $0.addingTimeInterval(10) }
        try Data("second note\n".utf8).write(to: secondNote)
        try FileManager.default.setAttributes([.modificationDate: t2], ofItemAtPath: secondNote.path)
        clock.withLock { $0 = t2.addingTimeInterval(600) }
        transport.answers = [.invalid]
        await source.tick()
        #expect(source.snapshot.setAside == 1)
        #expect(appState.showsNothingWaiting)

        await source.restartFirstSetup()
        #expect(source.snapshot.setAside == 0)
        #expect(source.phase == .settingUp)
        #expect(source.isReturningSetup)
        #expect(appState.holdsUncountedMemories)

        // Clear returningSetup and deliver returned outbox file cleanly.
        transport.vaults = []
        transport.answers = [.delivered, .delivered]
        clock.withLock { $0 = $0.addingTimeInterval(600) }
        await source.tick()
        clock.withLock { $0 = $0.addingTimeInterval(600) }
        await source.tick()
        #expect(source.phase == .on)
        #expect(!source.isReturningSetup)
        #expect(source.snapshot.sealedOutboxFiles == 0)
        #expect(source.snapshot.waiting == 0)
        #expect(!appState.holdsUncountedMemories)
        #expect(!appState.showsNothingWaiting)

        // restartFirstSetup from a clean state (sealedOutboxFiles == 0 && waiting == 0) must still hold via isReturningSetup alone.
        await source.restartFirstSetup()
        #expect(source.phase == .settingUp)
        #expect(source.isReturningSetup)
        #expect(source.snapshot.sealedOutboxFiles == 0)
        #expect(source.snapshot.waiting == 0)
        #expect(appState.holdsUncountedMemories)
        #expect(!appState.showsNothingWaiting)

        // Older journal (.waitingForJournalUpdate) with pending notes MUST hold.
        let oldBase = try makeTempDir("obsidian-old-journal")
        defer { try? FileManager.default.removeItem(at: oldBase) }
        let oldVault = oldBase.appendingPathComponent("OldNotes", isDirectory: true)
        try FileManager.default.createDirectory(at: oldVault.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        try Data("pending note\n".utf8).write(to: oldVault.appendingPathComponent("p.md"))
        let oldTransport = StubObsidianTransport()
        oldTransport.caps = ["obsidian_notes"]
        let oldClock = OSAllocatedUnfairLock(initialState: t0)
        let oldEngine = ObsidianEngine(directory: oldBase.appendingPathComponent("store"), timeZone: { TimeZone(secondsFromGMT: 0)! })
        let oldSource = ObsidianVaultSource(
            engine: oldEngine, transport: oldTransport,
            resolver: HomeBaseURLResolver { .url("http://127.0.0.1:9") },
            isHeld: { false }, clock: { oldClock.withLock { $0 } },
            configURL: oldBase.appendingPathComponent("none.json"), runsLoop: false
        )
        await oldSource.turnOn(oldVault)
        // First clear with capability supported, then drop capability via restartFirstSetup + pending note.
        oldTransport.caps = ["obsidian_notes"]
        oldClock.withLock { $0 = t0.addingTimeInterval(600) }
        await oldSource.tick()
        // Now simulate journal downgrade (empty capabilities) with a new pending note.
        await oldSource.restartFirstSetup()
        oldTransport.caps = []
        await oldEngine.setFirstSendCleared()
        let newNote = oldVault.appendingPathComponent("q.md")
        try Data("waiting note\n".utf8).write(to: newNote)
        oldClock.withLock { $0 = $0.addingTimeInterval(600) }
        await oldSource.tick()
        appState.obsidianSource = oldSource
        #expect(oldSource.phase == .waitingForJournalUpdate)
        #expect(oldSource.snapshot.waiting > 0)
        #expect(appState.holdsUncountedMemories)

        // notOnDevice > 0 alone must NEVER hold or flip showsNothingWaiting; tooLarge > 0 flips showsNothingWaiting while on.
        let walkBase = try makeTempDir("obsidian-walk-flags")
        defer { try? FileManager.default.removeItem(at: walkBase) }
        let walkVault = walkBase.appendingPathComponent("CloudVault", isDirectory: true)
        try FileManager.default.createDirectory(at: walkVault.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        let walkMode = OSAllocatedUnfairLock(initialState: 0)
        let customEngine = ObsidianEngine(
            directory: walkBase.appendingPathComponent("store"),
            timeZone: { TimeZone(secondsFromGMT: 0)! },
            walker: { _ in
                if walkMode.withLock({ $0 }) == 0 {
                    return .scanned(ObsidianVaultWalk(notes: [:], placeholderOnly: ["evicted.md"]))
                }
                let big = ObsidianVaultEntry(
                    mtimeMs: Int64(t0.timeIntervalSince1970 * 1000),
                    size: Int64(ObsidianWire.maxNoteBytes + 1),
                    fileID: 1,
                    isPlaceholder: false
                )
                return .scanned(ObsidianVaultWalk(notes: ["huge.md": big], placeholderOnly: []))
            }
        )
        let customTransport = StubObsidianTransport()
        let customSource = ObsidianVaultSource(
            engine: customEngine, transport: customTransport,
            resolver: HomeBaseURLResolver { .url("http://127.0.0.1:9") },
            isHeld: { false }, clock: { t0 },
            configURL: walkBase.appendingPathComponent("none.json"), runsLoop: false
        )
        await customSource.turnOn(walkVault)
        await customSource.tick()
        await customSource.tick()
        appState.obsidianSource = customSource
        #expect(customSource.phase == .on)
        #expect(customSource.snapshot.notOnDevice == 1)
        #expect(!appState.holdsUncountedMemories)
        #expect(!appState.showsNothingWaiting)

        walkMode.withLock { $0 = 1 }
        await customSource.retryNow()
        #expect(customSource.snapshot.tooLarge == 1)
        #expect(appState.showsNothingWaiting)
        #expect(!appState.holdsUncountedMemories)

        // Turning Obsidian off clears showsNothingWaiting.
        await customSource.turnOff()
        #expect(!appState.showsNothingWaiting)

        // Legacy state.json without returningSetup decodes cleanly.
        let legacyState = try JSONDecoder().decode(
            ObsidianSourceState.self,
            from: Data(#"{"enabled":true,"vaultPath":"/tmp/v","vaultName":"v","firstSendCleared":false,"firstScanDone":false,"firstSyncDelivered":0}"#.utf8)
        )
        #expect(legacyState.returningSetup == nil)
    }

    // MARK: - 7. Terminal (Prune refusedUntil & unsendable on deletion + pairing reset)

    private struct StubTerminalTransport: TerminalUploadTransport {
        let onPrepare: @Sendable (TerminalSpoolSegment) throws -> Void
        let onUpload: @Sendable (String) async -> UploadResult

        func getSegmentsDay(serverURL: String, day: String, source: String?) async throws -> IngestProtocolV3.SegmentsDay {
            IngestProtocolV3.SegmentsDay(total: 0, items: [])
        }
        func prepareTerminalUpload(serverURL: String, segment: TerminalSpoolSegment, bodyURL: URL) throws -> PreparedIngestV3Upload {
            try onPrepare(segment)
            try Data("term".utf8).write(to: bodyURL)
            var req = URLRequest(url: URL(string: "\(serverURL)/app/devices/ingest")!)
            req.httpMethod = "POST"
            return PreparedIngestV3Upload(
                request: req, bodyURL: bodyURL, stagedParts: [], submittedSegment: segment.segment, metadata: nil
            )
        }
        func uploadStaged(prepared: PreparedIngestV3Upload) async -> UploadResult {
            await onUpload(prepared.submittedSegment)
        }
    }

    @Test @MainActor func terminalPrunesRefusedAndUnsendableOnExternalRemovalAndPairingReset() async throws {
        let root = try makeTempDir("terminal-refused")
        defer { try? FileManager.default.removeItem(at: root) }
        let segRefused = root.appendingPathComponent("20261213/100000_300", isDirectory: true)
        let segUnsendable = root.appendingPathComponent("20261213/100500_300", isDirectory: true)
        try FileManager.default.createDirectory(at: segRefused, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: segUnsendable, withIntermediateDirectories: true)
        try Data("r".utf8).write(to: segRefused.appendingPathComponent("pane.log"))
        try Data("u".utf8).write(to: segUnsendable.appendingPathComponent("pane.log"))

        let lastWaiting = OSAllocatedUnfairLock(initialState: -1)
        let lastUnsendable = OSAllocatedUnfairLock(initialState: -1)
        let lastRefused = OSAllocatedUnfairLock(initialState: false)
        let transport = StubTerminalTransport(
            onPrepare: { seg in
                if seg.segment == "100500_300" { throw UploadError.invalidRequest }
            },
            onUpload: { _ in
                .failure(UploadError.serverError(IngestServerError(statusCode: 422, reasonCode: "invalid_terminal", bodyStatus: "error")))
            }
        )
        let planner = TerminalUploadPlanner(
            root: root,
            transport: transport,
            serverURL: { "http://127.0.0.1:9" },
            isHeld: { false },
            reportUnsendable: { count in lastUnsendable.withLock { $0 = count } },
            reportWaiting: { count in lastWaiting.withLock { $0 = count } },
            reportRefused: { refused in lastRefused.withLock { $0 = refused } }
        )

        await planner.planAndUpload()
        #expect(lastWaiting.withLock { $0 } == 0)
        #expect(lastUnsendable.withLock { $0 } == 1)
        #expect(lastRefused.withLock { $0 })

        // Pairing reset clears journal-refused pacing (segRefused returns to waiting), while unsendable stays refused.
        await planner.resetRefusalsForPairingChange()
        #expect(lastWaiting.withLock { $0 } == 1)
        #expect(lastUnsendable.withLock { $0 } == 1)
        #expect(lastRefused.withLock { $0 })

        // Re-refuse segRefused, then remove segUnsendable externally: unsendableCount drops to 0, hasRefused stays true.
        await planner.planAndUpload()
        #expect(lastWaiting.withLock { $0 } == 0)
        try FileManager.default.removeItem(at: segUnsendable)
        await planner.refreshWaitingCount()
        #expect(lastUnsendable.withLock { $0 } == 0)
        #expect(lastRefused.withLock { $0 })

        // Removing segRefused externally clears hasRefused to false.
        try FileManager.default.removeItem(at: segRefused)
        await planner.refreshWaitingCount()
        #expect(lastRefused.withLock { $0 } == false)

        // AppState wiring: terminalSource.hasRefused triggers showsNothingWaiting even when terminal capture is off.
        let (appState, _, _) = makeDeliveredAppState()
        let termSource = TerminalSource(
            helperURL: root.appendingPathComponent("helper"),
            spool: root,
            planner: planner,
            isEnabled: { false },
            isPaused: { false },
            oldAppInstalled: { false }
        )
        appState.terminalSource = termSource
        #expect(!appState.showsNothingWaiting)
        termSource.setHasRefused(true)
        #expect(appState.showsNothingWaiting)
        termSource.setHasRefused(false)
        #expect(!appState.showsNothingWaiting)
    }

    // MARK: - 8. Browsers (Store -> Owner -> Listener both rebuild sites -> Snapshot -> AppState)

#if SOLSTONE_BROWSER_INTAKE_PREVIEW
    private struct NoopBrowserTransport: BrowserUploadTransport {
        func getSegmentsDay(serverURL: String, day: String, source: String?) async throws -> IngestProtocolV3.SegmentsDay {
            throw POSIXError(.ENETDOWN)
        }
        func prepareUpload(serverURL: String, day: String, segment: String, mediaFiles: [URL], metadata: [String: IngestJSONValue]?, source: String?, boundary: String, bodyURL: URL, ioInjector: BrowserIntakeIOInjector) throws -> PreparedIngestV3Upload {
            throw POSIXError(.ENETDOWN)
        }
        func uploadStaged(prepared: PreparedIngestV3Upload, lease: BrowserUploadLease) async -> UploadResult {
            .failure(POSIXError(.ENETDOWN))
        }
    }

    @Test func browsersRefusedPeriodsPropagationAcrossStoreOwnerListenerAndAppState() async throws {
        // Short root under /private/var/tmp to stay well within macOS Unix socket path limit.
        let root = URL(fileURLWithPath: "/private/var/tmp", isDirectory: true)
            .appendingPathComponent("sqs-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let vendorURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("vendor")
        let projection = try BrowserContractProjection(rootURL: vendorURL)
        let owner = try BrowserIntakeOwner.start(
            spoolRoot: root.appendingPathComponent("spool"),
            projection: projection,
            credentialSnapshot: BrowserCredentialSnapshot(identityToken: "browser-refused-token"),
            transport: NoopBrowserTransport(),
            routeResolver: HomeBaseURLResolver { .url("http://127.0.0.1:1") },
            syncPaused: { true },
            journalFingerprint: { nil },
            reportProvenDelivery: { _ in }
        )
        let snapshot = await MainActor.run { BrowserHostSnapshot() }
        let listener = BrowserHostListener(
            limits: BrowserHostLimits(projection: projection),
            snapshot: snapshot,
            updateGate: BrowserHostUpdateGate(checkForUpdates: {})
        )
        await owner.start()
        await listener.start(
            rootURL: root.appendingPathComponent("ep"),
            owner: owner,
            projection: projection,
            registration: BrowserHostRegistrationReport(outcomes: [:], changedAny: false),
            generation: 1
        )

        // Initially clean: 0 waiting, no refused periods.
        #expect(!owner.store.hasRefusedPeriods())
        #expect(!(await owner.currentFacts().hasRefusedPeriods))
        #expect(!(await owner.currentHostProjection().facts.hasRefusedPeriods))

        // Store failed with NO custody stays false.
        owner.store.setStoreFailed(true)
        #expect(!owner.store.hasRefusedPeriods())
        owner.store.setStoreFailed(false)

        // Failure code with 0 finalized periods stays false except unaccepted_lost.
        owner.store.setDeliveryFailure("journal_rejected")
        #expect(!owner.store.hasRefusedPeriods())
        owner.store.setDeliveryFailure("unaccepted_lost")
        #expect(owner.store.hasRefusedPeriods())
        owner.store.setDeliveryFailure(nil)

        // Accept and finalize a real non-empty period.
        let gen = try #require(owner.store.getDestinationGeneration())
        let batch = """
        {"type":"batch","destination_generation":"\(gen)","inst":"inst-1","batch_id":"22222222222222222222222222222222","queued_at_ms":1765630000000,"records":[{"t":"segment_start","ts":1000.0,"rel":1.0,"site":"example.com","url":"https://example.com","title":"Example","adapter":"web","ctx":"ctx-1","blocks":[{"id":"b1","text":"hello"}],"snapshot_reason":"delivery_recovery"}]}
        """
        _ = await owner.accept(bytes: Data(batch.utf8), direction: "extension_to_host")
        let openPid = try #require(owner.store.getOpenPeriodId())
        try owner.store.finalizePeriod(
            periodId: openPid,
            reason: "test",
            civilDate: Date(timeIntervalSince1970: 1_765_630_400),
            timeZone: TimeZone(identifier: "UTC")!
        )
        #expect(owner.store.finalizedWaitingCount() == 1)
        #expect(!owner.store.hasRefusedPeriods())

        // Each local failure code drops finalizedWaitingCount to 0 and sets hasRefusedPeriods == true.
        for code in ["age_policy", "local_io"] {
            owner.store.setDeliveryFailure(code)
            #expect(owner.store.finalizedWaitingCount() == 0)
            #expect(owner.store.hasRefusedPeriods())
        }
        // `journal_rejected` covers answers about the journal as a whole too, so only the batches it
        // refused stop counting as waiting.
        owner.store.setDeliveryFailure("journal_rejected")
        #expect(owner.store.finalizedWaitingCount() == 1)
        #expect(!owner.store.hasRefusedPeriods())
        owner.store.markRefused([openPid])
        #expect(owner.store.finalizedWaitingCount() == 0)
        #expect(owner.store.hasRefusedPeriods())

        // Propagates through Owner -> Listener rebuild site #2 (`publishCurrentStatus` via `refreshSnapshot`) -> BrowserHostSnapshot -> AppState.
        #expect(await owner.currentFacts().hasRefusedPeriods)
        #expect(await owner.currentHostProjection().facts.hasRefusedPeriods)
        await listener.refreshSnapshot()

        let publishedAfterRefresh = await MainActor.run { snapshot.value }
        #expect(publishedAfterRefresh.finalizedWaitingCount == 0)
        #expect(publishedAfterRefresh.hasRefusedPeriods)

        // Listener rebuild site #1 (`publishStatus` invoked inside `close(...)`) must preserve `hasRefusedPeriods`.
        await listener.close(reason: .ordinaryQuit, generation: 2)
        try await Task.sleep(for: .milliseconds(30))
        let publishedAfterStatusRebuild = await MainActor.run { snapshot.value }
        #expect(publishedAfterStatusRebuild.hasRefusedPeriods)

        // AppState wiring: browserHostSnapshot.value.hasRefusedPeriods flips showsNothingWaiting even with intake off.
        await MainActor.run {
            let (appState, _, _) = makeDeliveredAppState()
            #expect(!appState.showsNothingWaiting)
            appState.browserHostSnapshot.publish(publishedAfterRefresh)
            #expect(appState.showsNothingWaiting)
            var cleared = publishedAfterRefresh
            cleared.hasRefusedPeriods = false
            appState.browserHostSnapshot.publish(cleared)
            #expect(!appState.showsNothingWaiting)
        }

        // Store failed WITH custody present returns true; stopDeliveryProofs clears it.
        owner.store.setDeliveryFailure(nil)
        owner.store.setStoreFailed(true)
        #expect(owner.store.hasRefusedPeriods())
        owner.store.stopDeliveryProofs()
        #expect(!owner.store.hasRefusedPeriods())

        await owner.stopAndDrain()
    }
#endif

    // MARK: - 9. Glow, Coding-Agent Sessions & Takeout Photos (.interrupted) AppState Wiring

    @Test @MainActor func glowAgentSessionsAndTakeoutPhotosAppStateWiring() async throws {
        let (appState, _, _) = makeDeliveredAppState()
        #expect(!appState.showsNothingWaiting)
        #expect(!appState.holdsUncountedMemories)

        // --- Glow ---
        let glowDir = try makeTempDir("glow-quiet-status")
        defer { try? FileManager.default.removeItem(at: glowDir) }
        var draft = GlowDraft(date: Date(timeIntervalSince1970: 25_199), zone: TimeZone(secondsFromGMT: 0)!)
        let openDir = glowDir.appendingPathComponent(draft.id + ".open")
        try GlowFiles.directory(openDir)
        draft.changeMode(typing: true, at: 2)
        try draft.edit("glow note", directory: openDir, at: 2)
        try GlowDraft.recover(openDir)

        let route = SharedSourceRoute(identity: "sha256:glow-journal", port: 9876, incarnation: 1)
        let glow = GlowController(root: glowDir)
        glow.currentRoute = { route }
        glow.update(identity: route.identity, route: route)
        appState.glow = glow

        // Pending ready glow while !available -> holdsUncountedMemories == true, not in waitingCountsBySource.
        #expect(!glow.available)
        #expect(glow.pending == 1)
        #expect(appState.waitingCountsBySource[.glow] == nil)
        #expect(appState.holdsUncountedMemories)
        #expect(!appState.showsNothingWaiting)

        // Mark journal capable (available == true) and return 409 conflict -> conflict == true, pending == 0 -> showsNothingWaiting!
        glow.transmit = { _, _ in .init(status: 409, body: Data(#"{"reason_code":"glow_conflict"}"#.utf8)) }
        glow.ingest(.init(capabilities: ["glow"], sources_rev: nil), route: route)
        await glow.finishPass()
        #expect(glow.available)
        #expect(glow.conflict)
        #expect(glow.pending == 0)
        #expect(!appState.holdsUncountedMemories)
        #expect(appState.showsNothingWaiting)

        // Wipe clears conflict.
        glow.wipe()
        #expect(!glow.conflict)
        #expect(!appState.showsNothingWaiting)
        appState.glow = nil

        // --- Coding-Agent Sessions ---
        // Clean / off source without error does NOT trigger showsNothingWaiting.
        appState.applyAgentSessionsStatus(AgentSessionsStatus(
            claudeCode: AgentSessionSourceStatus(detected: true, enabled: false, pending: 0, busy: false, error: false),
            codex: AgentSessionSourceStatus(detected: true, enabled: false, pending: 0, busy: false, error: false),
            once: false
        ))
        #expect(!appState.showsNothingWaiting)

        // Finished failed one-shot scan (`once: false, enabled: false, pending: 0, error: true`) -> showsNothingWaiting == true.
        appState.applyAgentSessionsStatus(AgentSessionsStatus(
            claudeCode: AgentSessionSourceStatus(detected: true, enabled: false, pending: 0, busy: false, error: true),
            once: false
        ))
        #expect(appState.showsNothingWaiting)

        appState.applyAgentSessionsStatus(AgentSessionsStatus(
            codex: AgentSessionSourceStatus(detected: true, enabled: false, pending: 0, busy: false, error: true),
            once: false
        ))
        #expect(appState.showsNothingWaiting)

        // Enabled Claude Code error with pending == 0 -> showsNothingWaiting == true.
        appState.applyAgentSessionsStatus(AgentSessionsStatus(
            claudeCode: AgentSessionSourceStatus(detected: true, enabled: true, pending: 0, busy: false, error: true),
            once: false
        ))
        #expect(appState.showsNothingWaiting)

        // Enabled Codex error with pending == 0 -> showsNothingWaiting == true.
        appState.applyAgentSessionsStatus(AgentSessionsStatus(
            codex: AgentSessionSourceStatus(detected: true, enabled: true, pending: 0, busy: false, error: true),
            once: false
        ))
        #expect(appState.showsNothingWaiting)

        // Active one-shot (`once == true`) error with enabled == false and pending == 0 -> showsNothingWaiting == true.
        appState.applyAgentSessionsStatus(AgentSessionsStatus(
            claudeCode: AgentSessionSourceStatus(detected: true, enabled: false, pending: 0, busy: false, error: true),
            once: true
        ))
        #expect(appState.showsNothingWaiting)

        // Error with pending > 0 counts in waitingCountsBySource rather than unqueued failure.
        appState.applyAgentSessionsStatus(AgentSessionsStatus(
            codex: AgentSessionSourceStatus(detected: true, enabled: true, pending: 2, busy: false, error: true),
            once: false
        ))
        #expect(!appState.agentSessions.hasUnqueuedFailure)
        #expect(appState.waitingCountsBySource[.codex] == 2)
        appState.applyAgentSessionsStatus(.empty)
        #expect(!appState.showsNothingWaiting)

        // --- Takeout Photos `.interrupted` ---
        let importDir = try makeTempDir("takeout-quiet-status")
        defer { try? FileManager.default.removeItem(at: importDir) }
        let importEngine = ImportEngine(directory: importDir, transport: ImportLiveTransport())
        let importSource = ImportSource(
            engine: importEngine,
            facts: { ImportFacts(paired: true, markConfirmed: true, syncPaused: false) },
            serverURL: { nil },
            runsLoop: false
        )
        appState.importSource = importSource

        // Interrupted transferring with manual resume (`auto_resumes_when_online: false`), remaining_count nil, chosenTotal > doneTotal -> holdsBack!
        let manualInterruptedJSON = Data("""
        {
          "service_available": true,
          "availability": "ready",
          "phase": {
            "kind": "interrupted",
            "run_id": "r1",
            "import_id": "20261213_120000",
            "input_kind": "archives",
            "stage_before_interrupt": "transferring",
            "reason": "app_restarted",
            "chosen_total": 10,
            "received_count": 3,
            "matched_on_receipt": 1,
            "remaining_count": null,
            "auto_resumes_when_online": false,
            "can_resume_in_place": true,
            "can_relocate": false
          }
        }
        """.utf8)
        let manualDoc = TakeoutPhotosModel.decode(manualInterruptedJSON)
        #expect(manualDoc.waitingCount == 0)
        #expect(manualDoc.holdsBack)
        importSource.setTakeoutPhotosDataForTesting(manualInterruptedJSON)
        #expect(appState.holdsUncountedMemories)
        #expect(!appState.importHasFault)

        // Auto-resuming transfer counts in waitingCount and does NOT set holdsBack.
        let autoResumeJSON = Data("""
        {
          "service_available": true,
          "availability": "ready",
          "phase": {
            "kind": "interrupted",
            "run_id": "r1",
            "import_id": "20261213_120000",
            "input_kind": "archives",
            "stage_before_interrupt": "transferring",
            "reason": "journal_offline",
            "chosen_total": 10,
            "received_count": 4,
            "remaining_count": 6,
            "auto_resumes_when_online": true,
            "can_resume_in_place": true,
            "can_relocate": false
          }
        }
        """.utf8)
        let autoDoc = TakeoutPhotosModel.decode(autoResumeJSON)
        #expect(autoDoc.waitingCount == 6)
        #expect(!autoDoc.holdsBack)
        importSource.setTakeoutPhotosDataForTesting(autoResumeJSON)
        #expect(!appState.holdsUncountedMemories)

        // Interrupted during scanning or with 0 remaining does NOT hold.
        let scanningInterruptedJSON = Data("""
        {
          "service_available": true,
          "availability": "ready",
          "phase": {
            "kind": "interrupted",
            "run_id": "r1",
            "stage_before_interrupt": "scanning",
            "reason": "app_restarted",
            "chosen_total": 10,
            "auto_resumes_when_online": false
          }
        }
        """.utf8)
        #expect(!TakeoutPhotosModel.decode(scanningInterruptedJSON).holdsBack)

        let zeroRemainingJSON = Data("""
        {
          "service_available": true,
          "availability": "ready",
          "phase": {
            "kind": "interrupted",
            "run_id": "r1",
            "stage_before_interrupt": "transferring",
            "reason": "app_restarted",
            "chosen_total": 5,
            "received_count": 5,
            "remaining_count": null,
            "auto_resumes_when_online": false
          }
        }
        """.utf8)
        #expect(!TakeoutPhotosModel.decode(zeroRemainingJSON).holdsBack)
    }
}
