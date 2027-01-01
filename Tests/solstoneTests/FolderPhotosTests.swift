// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import ImageIO
import SolstonePhotosCore
import Testing
import UniformTypeIdentifiers
@testable import solstone

@Suite("Folder photos")
struct FolderPhotosTests {

    private final class StubTransport: FolderSourceTransport, @unchecked Sendable {
        private let lock = NSLock()
        var caps: [String] = ["folder", "folder_photos"]
        var deviceCID = "cid-mac-test"
        var scanStarts: [FolderPhotoScanStartRequest] = []
        var scanBatches: [FolderPhotoScanBatchRequest] = []
        var scanFinishes: [FolderPhotoScanFinishRequest] = []
        var scanChanges: [FolderPhotoScanChangesRequest] = []
        var configures: [FolderPhotoConfigureRequest] = []
        var nonCopies: [PhotoNonCopyReport] = []
        var uploadedSegments: [FolderSegmentUpload] = []
        var uploadedPixels: [(filename: String, bytes: Data, meta: MetaPhotoUpload, capturedAt: String?)] = []

        var statusOverride: PhotoCollectionStatus?
        var wantedQueue: [FolderPhotoWantedResponse] = []
        var statusResultOverride: FolderPhotoHTTPResult<FolderPhotoStatusResponse>?
        var scanStartResultOverride: FolderPhotoHTTPResult<FolderPhotoScanStartResponse>?
        var pixelUploadResultOverride: FolderPhotoPixelUploadResult?
        var ownerActionWhileWanted: (@Sendable () async -> Void)?
        var journalTurnedOff = false
        var dropNextScanStartReply = false
        var journalPaused = false

        private func defaultStatus(folderID: String) -> PhotoCollectionStatus {
            if let override = self.statusOverride { return override }
            return PhotoCollectionStatus(
                collection: .folder(deviceCID: self.deviceCID, folderID: folderID),
                state: "setting_up",
                substate: "choose",
                upgradeState: .sharedPhotoPathActive,
                counts: PhotoCollectionCounts(scannedTotal: 1, available: 1)
            )
        }

        func capabilities(serverURL: String) async throws -> [String] {
            self.lock.withLock { self.caps }
        }

        func fetchFacets(serverURL: String) async throws -> [FolderFacet] { [] }
        func fetchSupported(serverURL: String) async throws -> FolderSupportedList { .defaults }
        func fetchEstimate(serverURL: String, request: FolderEstimateRequest) async throws -> FolderBackfillEstimate {
            FolderBackfillEstimate(alreadyInJournal: 0, segments: 1, days: 1, thoughts: 0)
        }

        func sendSegment(
            _ upload: FolderSegmentUpload,
            reader: any FolderSystemReading,
            supported: FolderSupportedList,
            serverURL: String,
            isCurrent: @Sendable () async -> Bool
        ) async -> FolderDeliveryAnswer {
            guard await isCurrent() else { return .retry }
            self.lock.withLock { self.uploadedSegments.append(upload) }
            return .delivered()
        }

        func postFolderPhotoScanStart(_ request: FolderPhotoScanStartRequest, serverURL: String) async -> FolderPhotoHTTPResult<FolderPhotoScanStartResponse> {
            self.lock.withLock {
                self.scanStarts.append(request)
                if let override = self.scanStartResultOverride { return override }
                if self.journalTurnedOff {
                    if !request.activate {
                        return .permanentFailure(statusCode: 400, reasonCode: "photo collection is turned off")
                    }
                    self.journalTurnedOff = false
                }
                if self.dropNextScanStartReply {
                    self.dropNextScanStartReply = false
                    return .retryable(statusCode: nil, retryAfterMs: nil)
                }
                return .ok(FolderPhotoScanStartResponse(
                    ok: true,
                    collection: .folder(deviceCID: self.deviceCID, folderID: request.folderID)
                ))
            }
        }

        func postFolderPhotoScanBatch(_ request: FolderPhotoScanBatchRequest, serverURL: String) async -> FolderPhotoHTTPResult<FolderPhotoScanBatchResponse> {
            self.lock.withLock {
                self.scanBatches.append(request)
                return .ok(FolderPhotoScanBatchResponse(ok: true, accepted: request.candidates.count))
            }
        }

        func postFolderPhotoScanFinish(_ request: FolderPhotoScanFinishRequest, serverURL: String) async -> FolderPhotoHTTPResult<FolderPhotoScanFinishResponse> {
            self.lock.withLock {
                self.scanFinishes.append(request)
                return .ok(FolderPhotoScanFinishResponse(
                    ok: true,
                    selectionRevision: "srev-1",
                    status: self.defaultStatus(folderID: request.folderID)
                ))
            }
        }

        func postFolderPhotoScanChanges(_ request: FolderPhotoScanChangesRequest, serverURL: String) async -> FolderPhotoHTTPResult<FolderPhotoScanChangesResponse> {
            self.lock.withLock {
                self.scanChanges.append(request)
                return .ok(FolderPhotoScanChangesResponse(
                    ok: true,
                    selectionRevision: "srev-2",
                    status: self.defaultStatus(folderID: request.folderID)
                ))
            }
        }

        func postFolderPhotoConfigure(_ request: FolderPhotoConfigureRequest, serverURL: String) async -> FolderPhotoHTTPResult<PhotoCollectionStatus> {
            self.lock.withLock {
                self.configures.append(request)
                return .ok(self.defaultStatus(folderID: request.folderID))
            }
        }

        func fetchFolderPhotoWanted(folderID: String, limit: Int, serverURL: String) async -> FolderPhotoHTTPResult<FolderPhotoWantedResponse> {
            let hook: (@Sendable () async -> Void)? = self.lock.withLock {
                let h = self.ownerActionWhileWanted
                self.ownerActionWhileWanted = nil
                return h
            }
            if let hook {
                await hook()
            }
            return self.lock.withLock {
                if self.journalTurnedOff {
                    return .permanentFailure(statusCode: 400, reasonCode: "photo collection is turned off")
                }
                if self.journalPaused {
                    return .ok(FolderPhotoWantedResponse(
                        collection: .folder(deviceCID: self.deviceCID, folderID: folderID),
                        backpressured: false,
                        paused: true,
                        wanted: []
                    ))
                }
                if !self.wantedQueue.isEmpty {
                    return .ok(self.wantedQueue.removeFirst())
                }
                return .ok(FolderPhotoWantedResponse(
                    collection: .folder(deviceCID: self.deviceCID, folderID: folderID),
                    wanted: []
                ))
            }
        }

        func postFolderPhotoNonCopy(_ request: PhotoNonCopyReport, serverURL: String) async -> FolderPhotoHTTPResult<FolderPhotoNonCopyResponse> {
            self.lock.withLock {
                self.nonCopies.append(request)
                return .ok(FolderPhotoNonCopyResponse(
                    ok: true,
                    status: request.status.rawValue,
                    candidateID: request.candidateID,
                    wantedRevision: request.wantedRevision
                ))
            }
        }

        func fetchFolderPhotoStatus(folderID: String, serverURL: String) async -> FolderPhotoHTTPResult<FolderPhotoStatusResponse> {
            self.lock.withLock {
                if let override = self.statusResultOverride { return override }
                if self.journalTurnedOff {
                    return .ok(FolderPhotoStatusResponse(
                        ok: true,
                        status: PhotoCollectionStatus(
                            collection: .folder(deviceCID: self.deviceCID, folderID: folderID),
                            state: "off",
                            substate: "turned_off",
                            upgradeState: .sharedPhotoPathActive
                        )
                    ))
                }
                return .ok(FolderPhotoStatusResponse(ok: true, status: self.defaultStatus(folderID: folderID)))
            }
        }

        func uploadFolderPhotoPixels(
            filename: String,
            bytes: Data,
            metaPhoto: MetaPhotoUpload,
            capturedAt: String?,
            serverURL: String,
            isCurrent: @Sendable () async -> Bool
        ) async -> FolderPhotoPixelUploadResult {
            guard await isCurrent() else { return .retryable(statusCode: nil, retryAfterMs: nil) }
            return self.lock.withLock {
                self.uploadedPixels.append((filename, bytes, metaPhoto, capturedAt))
                if let override = self.pixelUploadResultOverride { return override }
                return .ack(PhotoPixelReceiptAck(
                    collection: metaPhoto.collection,
                    candidateID: metaPhoto.assetID,
                    wantedRevision: metaPhoto.wantedRevision,
                    clientClass: .delivered,
                    receiptID: "rcpt-mac-1"
                ))
            }
        }
    }

    private final class CloudStubReader: FolderSystemReading, @unchecked Sendable {
        private let inner = FolderSourceMacReader()
        private let lock = NSLock()
        var placeholderRelPaths: Set<String> = []
        var fetchCalls: [String] = []
        var releaseCalls: [String] = []
        var readAndHashCalls: [String] = []
        var onPreparePreview: (@Sendable () -> Void)?

        private func isPlaceholder(path: String, rootPath: String) -> Bool {
            let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
            let rel = path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : (path as NSString).lastPathComponent
            return self.lock.withLock { self.placeholderRelPaths.contains(rel) }
        }

        func homePath() -> String { self.inner.homePath() }
        func checkFolderAccess(path: String) -> FolderWalkResult.RootStatus { self.inner.checkFolderAccess(path: path) }
        func isThirdPartyStoragePath(_ path: String) -> Bool { self.inner.isThirdPartyStoragePath(path) }
        func walk(rootPath: String, bookmark: Data?) -> FolderWalkResult {
            var res = self.inner.walk(rootPath: rootPath, bookmark: bookmark)
            let placeholders = self.lock.withLock { self.placeholderRelPaths }
            for i in res.files.indices where placeholders.contains(res.files[i].relativePath) {
                res.files[i].isPlaceholder = true
            }
            return res
        }
        func probeFile(path: String, rootPath: String, bookmark: Data?) -> FolderFileProbe? {
            guard var p = self.inner.probeFile(path: path, rootPath: rootPath, bookmark: bookmark) else { return nil }
            if self.isPlaceholder(path: path, rootPath: rootPath) { p.isDataless = true }
            return p
        }
        func readMetadata(path: String, canonicalRoot: String, isImage: Bool) -> (isScreenshot: Bool, platform: FolderPlatformMetadata?) {
            self.inner.readMetadata(path: path, canonicalRoot: canonicalRoot, isImage: isImage)
        }
        func isCloudScreenshotPlaceholder(path: String, rootPath: String, bookmark: Data?) -> Bool {
            self.inner.isCloudScreenshotPlaceholder(path: path, rootPath: rootPath, bookmark: bookmark)
        }
        func readAndHash(path: String, canonicalRoot: String, expectedDevice: UInt64?, expectedInode: UInt64?, maxInlineBytes: Int?) -> FolderFileReadResult? {
            self.lock.withLock { self.readAndHashCalls.append(path) }
            return self.inner.readAndHash(path: path, canonicalRoot: canonicalRoot, expectedDevice: expectedDevice, expectedInode: expectedInode, maxInlineBytes: maxInlineBytes)
        }
        func stageFile(sourcePath: String, canonicalRoot: String, destinationURL: URL, expectedSHA256: String?, imageConversion: FolderImageConversion, maxImagePixels: Int64, maxBytes: Int64) -> FolderStagedFileResult {
            self.inner.stageFile(sourcePath: sourcePath, canonicalRoot: canonicalRoot, destinationURL: destinationURL, expectedSHA256: expectedSHA256, imageConversion: imageConversion, maxImagePixels: maxImagePixels, maxBytes: maxBytes)
        }
        func cloudProvider(for path: String) -> FolderCloudProvider { .icloud }
        func fetchFromCloud(path: String, rootPath: String, bookmark: Data?, timeout: TimeInterval) -> FolderCloudFetchResult {
            let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
            let rel = path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : (path as NSString).lastPathComponent
            self.lock.withLock {
                self.fetchCalls.append(rel)
                self.placeholderRelPaths.remove(rel)
            }
            var st = stat()
            if lstat(path, &st) == 0 {
                let mtimeMs = Int64(st.st_mtimespec.tv_sec) * 1000 + Int64(st.st_mtimespec.tv_nsec) / 1_000_000
                return .downloaded(sizeBytes: Int64(st.st_size), modifiedMs: mtimeMs)
            }
            return .failed
        }
        func releaseCloudDownload(path: String, rootPath: String, bookmark: Data?, sizeBytes: Int64, modifiedMs: Int64) {
            let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
            let rel = path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : (path as NSString).lastPathComponent
            self.lock.withLock { self.releaseCalls.append(rel) }
        }
        func statPhotoFile(path: String, rootPath: String, bookmark: Data?) -> FolderPhotoFileStat {
            guard case .present(let ino, let size, let mtime, _, _) = self.inner.statPhotoFile(path: path, rootPath: rootPath, bookmark: bookmark) else {
                return self.inner.statPhotoFile(path: path, rootPath: rootPath, bookmark: bookmark)
            }
            let isPH = self.isPlaceholder(path: path, rootPath: rootPath)
            return .present(inode: ino, sizeBytes: size, mtimeMs: mtime, resident: !isPH, isPlaceholder: isPH)
        }
        func inspectPhotoHeader(path: String, sidecarPath: String?, sidecarState: PhotoSidecarPairingState, rootPath: String, bookmark: Data?) -> (outcome: FolderPhotoEdgeMetadataResult, bytesRead: UInt64) {
            if self.isPlaceholder(path: path, rootPath: rootPath) { return (.cloudOnly, 0) }
            return self.inner.inspectPhotoHeader(path: path, sidecarPath: sidecarPath, sidecarState: sidecarState, rootPath: rootPath, bookmark: bookmark)
        }
        func preparePhotoPreview512(path: String, rootPath: String, bookmark: Data?, maxEdge: Int, maxBytes: UInt64, allowRemote: Bool, timeout: TimeInterval) -> Result<FolderPhotoPreparedPayload, FolderPhotoPrepareFailure> {
            let hook: (@Sendable () -> Void)? = self.lock.withLock {
                let h = self.onPreparePreview
                self.onPreparePreview = nil
                return h
            }
            hook?()
            let wasPH = self.isPlaceholder(path: path, rootPath: rootPath)
            if wasPH {
                guard allowRemote else { return .failure(.cloudWaiting) }
                _ = self.fetchFromCloud(path: path, rootPath: rootPath, bookmark: bookmark, timeout: timeout)
            }
            switch self.inner.preparePhotoPreview512(path: path, rootPath: rootPath, bookmark: bookmark, maxEdge: maxEdge, maxBytes: maxBytes, allowRemote: false, timeout: timeout) {
            case .success(let p):
                return .success(FolderPhotoPreparedPayload(
                    bytes: p.bytes,
                    originalSHA256: p.originalSHA256,
                    downloadedFromCloud: wasPH
                ))
            case .failure(let f):
                return .failure(f)
            }
        }
        func readPhotoOriginal(path: String, rootPath: String, bookmark: Data?, maxBytes: UInt64, allowRemote: Bool, timeout: TimeInterval) -> Result<FolderPhotoPreparedPayload, FolderPhotoPrepareFailure> {
            let wasPH = self.isPlaceholder(path: path, rootPath: rootPath)
            if wasPH {
                guard allowRemote else { return .failure(.cloudWaiting) }
                _ = self.fetchFromCloud(path: path, rootPath: rootPath, bookmark: bookmark, timeout: timeout)
            }
            switch self.inner.readPhotoOriginal(path: path, rootPath: rootPath, bookmark: bookmark, maxBytes: maxBytes, allowRemote: false, timeout: timeout) {
            case .success(let p):
                return .success(FolderPhotoPreparedPayload(
                    bytes: p.bytes,
                    originalSHA256: p.originalSHA256,
                    downloadedFromCloud: wasPH
                ))
            case .failure(let f):
                return .failure(f)
            }
        }
    }

    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("solstone-mac-folder-photos-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeJPEG(
        width: Int = 80,
        height: Int = 60,
        dateTimeOriginal: String? = "2026:07:14 10:00:00",
        offset: String? = "+00:00"
    ) throws -> Data {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(red: 0.3, green: 0.6, blue: 0.2, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cg = try #require(ctx.makeImage())
        let out = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil))
        var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.85]
        var exif: [CFString: Any] = [:]
        if let dateTimeOriginal { exif[kCGImagePropertyExifDateTimeOriginal] = dateTimeOriginal }
        if let offset { exif[kCGImagePropertyExifOffsetTimeOriginal] = offset }
        if !exif.isEmpty { props[kCGImagePropertyExifDictionary] = exif }
        CGImageDestinationAddImage(dest, cg, props as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))
        return out as Data
    }

    // MARK: - C1: Pre-Upgrade Ledger, Corrupt Photo State Fail-Closed, & Classifier/Wire Guards

    @Test func preUpgradeLedgerDecodesSafelyAndCorruptPhotoStateFailsClosed() async throws {
        let root = try makeTempDir("preupgrade")
        defer { try? FileManager.default.removeItem(at: root) }
        let storeDir = root.appendingPathComponent("store", isDirectory: true)
        try FileManager.default.createDirectory(at: storeDir, withIntermediateDirectories: true)

        let legacyJSON = Data("""
        {
          "v": 1,
          "folders": [
            {
              "id": "legacy-mac-1",
              "name": "Legacy",
              "path": "/tmp/legacy-mac",
              "mode": "on",
              "kinds": {
                "notes": true,
                "documents": true,
                "transcripts": true,
                "screenshots": true,
                "photos": true,
                "other": true
              },
              "span": "last30Days",
              "returning": true,
              "widening": false,
              "files": {},
              "pending": [],
              "deliveredTotal": 2,
              "backfillDone": 0,
              "cantRead": 0,
              "fallbackToDetails": 0
            }
          ]
        }
        """.utf8)
        try legacyJSON.write(to: storeDir.appendingPathComponent("ledger.json"))

        // Corrupt photos/legacy-mac-1.json must fail closed and never be overwritten.
        let photosDir = storeDir.appendingPathComponent("photos", isDirectory: true)
        try FileManager.default.createDirectory(at: photosDir, withIntermediateDirectories: true)
        let corruptURL = photosDir.appendingPathComponent("legacy-mac-1.json")
        let corruptBytes = Data("{broken".utf8)
        try corruptBytes.write(to: corruptURL)

        let engine = FolderSourceEngine(directory: storeDir)
        let snap = await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready)
        let summary = try #require(snap.folders.first)
        #expect(summary.photoPathOptedIn == false)
        #expect(summary.photoHistoryOptedIn == false)
        #expect(summary.keepOriginals == false)
        #expect(summary.photoInterpretation == .mixed)

        #expect(await engine.readPhotoSyncState(folderID: "legacy-mac-1") == nil)
        await engine.writePhotoSyncState(FolderPhotoSyncState(), folderID: "legacy-mac-1")
        #expect(try Data(contentsOf: corruptURL) == corruptBytes)

        // Stale/untracked folder write must refuse to create or recreate state on disk.
        var clean = FolderPhotoSyncState()
        clean.hydrateCollection(.folder(deviceCID: "secret-mac-cid", folderID: "deleted-mac"))
        await engine.writePhotoSyncState(clean, folderID: "deleted-mac")
        #expect(!FileManager.default.fileExists(atPath: await engine.photoSyncStateURL(for: "deleted-mac").path))

        // Valid save for a real opted-in folder persists zero device_cid / journal identity and 0o600 permissions.
        let optedDir = root.appendingPathComponent("OptedIn", isDirectory: true)
        try FileManager.default.createDirectory(at: optedDir, withIntermediateDirectories: true)
        await engine.setFolderPhotosCapabilityListed(true)
        guard case .added(let optedID) = await engine.checkAndAddFolder(rawPath: optedDir.path, bookmark: nil, overlapContext: .init()) else {
            Issue.record("expected .added")
            return
        }
        _ = await engine.confirmFolder(id: optedID, now: Date())
        clean.hydrateCollection(.folder(deviceCID: "secret-mac-cid", folderID: optedID))
        await engine.writePhotoSyncState(clean, folderID: optedID)
        let savedURL = await engine.photoSyncStateURL(for: optedID)
        let savedText = String(decoding: try Data(contentsOf: savedURL), as: UTF8.self)
        #expect(!savedText.contains("secret-mac-cid"))
        let perms = (try FileManager.default.attributesOfItem(atPath: savedURL.path)[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)
    }

    @Test func classifierCloudScreenshotXattrMetadataAckAndIngestPhotoMIME() throws {
        let dir = try makeTempDir("guards")
        defer { try? FileManager.default.removeItem(at: dir) }

        let photosOnly = FolderKinds(notes: false, documents: false, transcripts: false, screenshots: false, photos: true, other: false)
        #expect(FolderSourceClassify.classifyFile(
            extension: "jpg", sizeBytes: 120_000, isScreenshot: false, noteBytes: nil,
            kinds: photosOnly, supported: .defaults, sharedPhotoPath: true
        ) == (.photos, .metadataOnly))

        // Cloud-only still images never proactively download on shared photo path unless proven screenshot.
        #expect(!FolderSourceClassify.couldBeContent(
            extension: "png", sizeBytes: 120_000, kinds: .allOn, supported: .defaults,
            sharedPhotoPath: true, isProvenScreenshot: false
        ))
        #expect(FolderSourceClassify.couldBeContent(
            extension: "png", sizeBytes: 120_000, kinds: .allOn, supported: .defaults,
            sharedPhotoPath: true, isProvenScreenshot: true
        ))
        #expect(FolderSourceClassify.couldBeContent(
            extension: "jpg", sizeBytes: 120_000, kinds: .allOn, supported: .defaults,
            sharedPhotoPath: false, isProvenScreenshot: false
        ))

        // Real kMDItemIsScreenCapture xattr test (no hydration / no open).
        let normalFile = dir.appendingPathComponent("normal.png")
        let shotFile = dir.appendingPathComponent("shot.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: normalFile)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: shotFile)
        let plistTrue = try PropertyListSerialization.data(fromPropertyList: true, format: .binary, options: 0)
        plistTrue.withUnsafeBytes { raw in
            _ = setxattr(shotFile.path, "com.apple.metadata:kMDItemIsScreenCapture", raw.baseAddress, raw.count, 0, XATTR_NOFOLLOW)
        }
        let reader = FolderSourceMacReader()
        #expect(!reader.isCloudScreenshotPlaceholder(path: normalFile.path, rootPath: dir.path, bookmark: nil))
        #expect(reader.isCloudScreenshotPlaceholder(path: shotFile.path, rootPath: dir.path, bookmark: nil))

        // MetadataAck releases_pending_pixels == true MUST be rejected.
        let badAck = Data("""
        {"status":"ok","metadata_ack":{"ack_kind":"metadata_activity","collection":{"kind":"folder","device_cid":"cid-1","folder_id":"f1"},"events_accepted":1,"pending_pixels_remaining":1,"releases_pending_pixels":true,"segment":{"day":"20261208","stream":"folder","segment":"120000_300"}}}
        """.utf8)
        #expect(FolderSourceWire.classifyAnswer(statusCode: 200, body: badAck) == .retry)

        let goodAck = Data("""
        {"status":"ok","metadata_ack":{"ack_kind":"metadata_activity","collection":{"kind":"folder","device_cid":"cid-1","folder_id":"f1"},"events_accepted":1,"pending_pixels_remaining":1,"releases_pending_pixels":false,"segment":{"day":"20261208","stream":"folder","segment":"120000_300"}}}
        """.utf8)
        #expect(FolderSourceWire.classifyAnswer(statusCode: 200, body: goodAck) == .delivered())

        // IngestV3UploadRequestBuilder uses image MIME types for source == "photos" (never audio/mp4).
        let jpgURL = dir.appendingPathComponent("library_photo.jpg")
        let pngURL = dir.appendingPathComponent("photo_original.png")
        let webpURL = dir.appendingPathComponent("photo_original.webp")
        let gifURL = dir.appendingPathComponent("photo_original.gif")
        try Data([0xFF, 0xD8]).write(to: jpgURL)
        try Data([0x89, 0x50]).write(to: pngURL)
        try Data([0x52, 0x49]).write(to: webpURL)
        try Data([0x47, 0x49]).write(to: gifURL)
        let bodyURL = dir.appendingPathComponent("multipart.body")
        _ = try IngestV3UploadRequestBuilder.build(
            baseURL: "http://127.0.0.1:1",
            day: "20260714",
            segment: "100000_0",
            selectedFiles: [jpgURL, pngURL, webpURL, gifURL],
            meta: ["platform": .string("macos")],
            source: FolderPhotoWire.photosIngestSource,
            boundary: "B-TEST",
            bodyURL: bodyURL
        )
        let bodyText = String(decoding: try Data(contentsOf: bodyURL), as: UTF8.self)
        #expect(bodyText.contains("Content-Type: image/jpeg"))
        #expect(bodyText.contains("Content-Type: image/png"))
        #expect(bodyText.contains("Content-Type: image/webp"))
        #expect(bodyText.contains("Content-Type: image/gif"))
        #expect(!bodyText.contains("audio/mp4"))
    }

    @Test func walkerExcludesPhotoLibraryPackagesAndSkipsRenameHashForPhotos() async throws {
        let root = try makeTempDir("pkg-and-rename")
        defer { try? FileManager.default.removeItem(at: root) }
        let watched = root.appendingPathComponent("Watched", isDirectory: true)
        let pkg = watched.appendingPathComponent("MyLib.photoslibrary/originals", isDirectory: true)
        let lr = watched.appendingPathComponent("Edit.lrdata", isDirectory: true)
        try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: lr, withIntermediateDirectories: true)

        let jpg = try makeJPEG()
        let settled = Date().addingTimeInterval(-600)
        try jpg.write(to: pkg.appendingPathComponent("inside.jpg"))
        try jpg.write(to: lr.appendingPathComponent("thumb.jpg"))
        let p1 = watched.appendingPathComponent("a.jpg")
        try jpg.write(to: p1)
        try FileManager.default.setAttributes([.modificationDate: settled], ofItemAtPath: p1.path)

        let reader = CloudStubReader()
        let walk = reader.walk(rootPath: watched.path, bookmark: nil)
        #expect(walk.files.map(\.relativePath) == ["a.jpg"])

        let engine = FolderSourceEngine(directory: root.appendingPathComponent("store", isDirectory: true), reader: reader)
        await engine.setFolderPhotosCapabilityListed(true)
        guard case .added(let fid) = await engine.checkAndAddFolder(rawPath: watched.path, bookmark: nil, overlapContext: .init()) else {
            Issue.record("expected .added")
            return
        }
        _ = await engine.confirmFolder(id: fid, now: Date())
        reader.readAndHashCalls.removeAll()

        // Rename by copy+unlink (new inode, same size): shared photo path must NOT call readAndHash on still images!
        let p2 = watched.appendingPathComponent("b.jpg")
        try jpg.write(to: p2)
        try FileManager.default.setAttributes([.modificationDate: settled], ofItemAtPath: p2.path)
        try FileManager.default.removeItem(at: p1)
        _ = await engine.scanAll(now: Date())
        #expect(reader.readAndHashCalls.isEmpty, "Shared photo path must not full-read still images for rename hash fallback")
    }

    // MARK: - C2: End-to-End FolderSource Flows, Policy Matrix, Cloud Hold, Offline Turn-Off, & Errors

    @Test @MainActor func newFolderSetupActivitySpanNeverAuthorizesPhotosAndDeliversPreviewAndOriginal() async throws {
        let root = try makeTempDir("new-folder")
        defer { try? FileManager.default.removeItem(at: root) }
        let watched = root.appendingPathComponent("Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: watched, withIntermediateDirectories: true)

        let img = try makeJPEG(width: 120, height: 90, dateTimeOriginal: "2026:07:14 10:00:00", offset: "+00:00")
        let imgURL = watched.appendingPathComponent("IMG_001.jpg")
        try img.write(to: imgURL)
        let settled = Date(timeIntervalSince1970: 1_796_700_000 - 600)
        try FileManager.default.setAttributes([.modificationDate: settled], ofItemAtPath: imgURL.path)

        let clockNow = Date(timeIntervalSince1970: 1_796_700_000)
        let transport = StubTransport()
        let engine = FolderSourceEngine(directory: root.appendingPathComponent("store", isDirectory: true))
        let source = FolderSource(
            engine: engine,
            transport: transport,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            serverURL: { "http://127.0.0.1:1" },
            now: { clockNow },
            runsLoop: false
        )

        #expect(source.suggestedPhotoInterpretation(name: "Photos") == .personalPhotoCollection)
        #expect(source.suggestedPhotoInterpretation(name: "Work") == .mixed)

        guard case .added(let fid) = await source.pickFolder(url: watched) else {
            Issue.record("expected .added")
            return
        }
        #expect(source.snapshot.folderPhotosCapabilityListed == true)
        let picked = try #require(source.snapshot.folders.first { $0.id == fid })
        #expect(picked.photoPathOptedIn == true)
        #expect(picked.keepOriginals == false)
        #expect(picked.photoInterpretation == .personalPhotoCollection)

        // Confirm with FolderSpan.allOfIt: ordinary activity span MUST NOT authorize photo history!
        await source.selectSpan(id: fid, span: .allOfIt)
        await source.confirmFolder(id: fid)
        await source.tick()

        #expect(transport.scanStarts.count == 1)
        #expect(transport.scanFinishes.count == 1)
        #expect(transport.uploadedPixels.isEmpty, "Zero historical photo pixels before journal range selection")
        #expect(source.photoIOCounters.snapshot().fullReads == 0)
        // Ordinary folder segment must carry zero companion photo bytes (copy-day metadata only).
        #expect(transport.uploadedSegments.allSatisfy { seg in
            seg.items.allSatisfy { $0.kindHint != "photo" && $0.sourcePath == nil }
        })
        let afterScan = try #require(source.snapshot.folders.first { $0.id == fid })
        #expect(afterScan.photoStatus?.collectionDeviceCID == "cid-mac-test")
        #expect(afterScan.photoStatus?.substate == "choose")

        // Journal leases preview_512 -> uploads library_photo.jpg!
        let cid = try #require(transport.scanBatches.first?.candidates.first?.candidateID)
        transport.wantedQueue = [
            FolderPhotoWantedResponse(
                collection: .folder(deviceCID: "cid-mac-test", folderID: fid),
                wanted: [
                    PhotoWantedContractItem(
                        candidateID: cid,
                        capturedAt: "2026-07-14T10:00:00Z",
                        reasonKind: "initial_range",
                        deliveryMode: "preview_512",
                        maxEdge: 512,
                        maxBytes: 262_144,
                        selectionRevision: "srev-1",
                        wantedRevision: "wrev-1",
                        canReportGone: true
                    ),
                ]
            ),
        ]
        await source.tick()
        #expect(transport.uploadedPixels.count == 1)
        #expect(transport.uploadedPixels[0].filename == "library_photo.jpg")
        #expect(transport.uploadedPixels[0].meta.deliveryMode == .preview512)
        #expect(PhotosImageEncoder.isRasterOnlyJPEG(transport.uploadedPixels[0].bytes))
        #expect(transport.uploadedPixels[0].meta.senderOriginalSHA256 == PhotosHashing.sha256Hex(img))

        // Turn on keep_originals -> journal leases original -> uploads exact photo_original.jpg bytes!
        await source.setKeepOriginals(id: fid, enabled: true)
        transport.wantedQueue = [
            FolderPhotoWantedResponse(
                collection: .folder(deviceCID: "cid-mac-test", folderID: fid),
                wanted: [
                    PhotoWantedContractItem(
                        candidateID: cid,
                        capturedAt: "2026-07-14T10:00:00Z",
                        reasonKind: "keep_originals",
                        deliveryMode: "original",
                        maxBytes: 64 * 1024 * 1024,
                        selectionRevision: "srev-2",
                        wantedRevision: "wrev-2",
                        canReportGone: true
                    ),
                ]
            ),
        ]
        await source.tick()
        #expect(transport.configures.last?.keepOriginals == true)
        #expect(transport.uploadedPixels.count == 2)
        #expect(transport.uploadedPixels[1].filename == "photo_original.jpg")
        #expect(transport.uploadedPixels[1].bytes == img)

        // Editing a photo on disk must NOT trigger the inline edited-photo content branch on ordinary folder segments.
        let edited = try makeJPEG(width: 140, height: 100)
        try edited.write(to: imgURL)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_796_700_000 - 300)], ofItemAtPath: imgURL.path)
        transport.uploadedSegments.removeAll()
        await source.tick()
        #expect(transport.uploadedSegments.allSatisfy { seg in
            seg.items.allSatisfy { $0.sourcePath == nil }
        })
    }

    @Test @MainActor func existingFolderOptInScanOlderHistoryKeepsRangeNoneAndPolicyMatrix() async throws {
        let root = try makeTempDir("existing-optin")
        defer { try? FileManager.default.removeItem(at: root) }
        let watched = root.appendingPathComponent("Archive", isDirectory: true)
        try FileManager.default.createDirectory(at: watched, withIntermediateDirectories: true)

        let oldImg = try makeJPEG(dateTimeOriginal: "2025:01:10 10:00:00")
        let oldURL = watched.appendingPathComponent("old.jpg")
        try oldImg.write(to: oldURL)
        final class Box<T>: @unchecked Sendable {
            private let lock = NSLock()
            private var storage: T
            init(_ value: T) { self.storage = value }
            var value: T {
                get { self.lock.withLock { self.storage } }
                set { self.lock.withLock { self.storage = newValue } }
            }
        }
        let clockBox = Box(Date(timeIntervalSince1970: 1_796_700_000))
        try FileManager.default.setAttributes([.modificationDate: clockBox.value.addingTimeInterval(-600)], ofItemAtPath: oldURL.path)

        let transport = StubTransport()
        transport.caps = ["folder"] // Legacy journal initially
        let engine = FolderSourceEngine(directory: root.appendingPathComponent("store", isDirectory: true))
        let source = FolderSource(
            engine: engine,
            transport: transport,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            serverURL: { "http://127.0.0.1:1" },
            now: { clockBox.value },
            runsLoop: false
        )

        guard case .added(let fid) = await source.pickFolder(url: watched) else {
            Issue.record("expected .added")
            return
        }
        #expect(source.snapshot.folderPhotosCapabilityListed == false)
        #expect(source.snapshot.folders.first?.photoPathOptedIn == false)
        await source.selectSpan(id: fid, span: .allOfIt)
        await source.confirmFolder(id: fid)
        // Before ticking delivery, old.jpg is queued as legacy content (.photos, .content).
        // Now journal upgrades to folder_photos -> advance clock past 60s recheck!
        transport.caps = ["folder", "folder_photos"]
        clockBox.value = clockBox.value.addingTimeInterval(120)
        await source.setPhotoPath(id: fid, enabled: true, includeHistory: false)

        // Bootstrap sent 0 candidates + conditional configure(initial_range: "none") without range/paused/keep_originals;
        // old.jpg stays held out; 0 pixels sent.
        #expect(transport.scanStarts.first?.totalItems == 0)
        #expect(transport.scanStarts.first?.keepOriginals == nil, "scan/start must omit keep_originals so H is never overwritten")
        #expect(transport.configures.count == 1)
        #expect(transport.configures.first?.initialRange == .newOnly)
        #expect(transport.configures.first?.range == nil)
        #expect(transport.configures.first?.widenRange == nil)
        #expect(transport.configures.first?.paused == nil)
        #expect(transport.configures.first?.keepOriginals == nil)
        #expect(transport.configures.first?.interpretation == nil)
        #expect(transport.uploadedPixels.isEmpty)
        let afterOptIn = try #require(source.snapshot.folders.first { $0.id == fid })
        #expect(afterOptIn.hasHeldOutPhotoHistory == true)
        #expect(afterOptIn.olderPhotoHistoryScanned == false)

        // Delivery tick must send old.jpg ONLY as metadata-only (downgraded queued legacy photo).
        await source.tick()
        #expect(transport.uploadedSegments.allSatisfy { seg in
            seg.items.allSatisfy { $0.sourcePath == nil }
        })

        // Trigger scanOlderPhotoHistory: rescans old.jpg metadata ONLY, NEVER commits history range!
        let postScanZero = PhotoCollectionStatus(
            collection: .folder(deviceCID: "cid-mac-test", folderID: fid),
            state: "on",
            substate: "steady",
            upgradeState: .sharedPhotoPathActive,
            counts: PhotoCollectionCounts(scannedTotal: 1, selected: 0, inJournal: 0, available: 1),
            historyEstimates: [
                "none": PhotoCollectionHistoryEstimate(covered: true),
                "all": PhotoCollectionHistoryEstimate(covered: false, deltaPhotos: 1, photos: 1),
            ]
        )
        transport.statusOverride = postScanZero
        await source.scanOlderPhotoHistory(id: fid)

        let afterScan = try #require(source.snapshot.folders.first { $0.id == fid })
        #expect(afterScan.hasHeldOutPhotoHistory == false)
        #expect(afterScan.olderPhotoHistoryScanned == true)
        #expect(afterScan.photoHistoryOptedIn == false)
        #expect(transport.scanBatches.last?.candidates.map(\.relativePath) == ["old.jpg"])
        #expect(transport.scanStarts.last?.keepOriginals == nil)
        #expect(transport.configures.count == 1, "post-bootstrap scanOlderPhotoHistory must stay scan-only with zero extra configure")
        #expect(transport.configures.last?.range == nil, "scanOlderPhotoHistory must not commit a range")
        #expect(transport.configures.last?.widenRange == nil, "scanOlderPhotoHistory must not commit widen_range")
        #expect(transport.uploadedPixels.isEmpty)

        // Single-field explicit edits emit ONLY the edited field and omit all unrelated fields so H settings stay intact.
        await source.setKeepOriginals(id: fid, enabled: true)
        await source.tick()
        #expect(transport.configures.count == 2)
        #expect(transport.configures.last?.keepOriginals == true)
        #expect(transport.configures.last?.interpretation == nil)
        #expect(transport.configures.last?.paused == nil)
        #expect(transport.configures.last?.initialRange == nil)
        #expect(transport.configures.last?.range == nil)

        await source.setPhotoInterpretation(id: fid, interpretation: .personalPhotoCollection)
        await source.tick()
        #expect(transport.configures.count == 3)
        #expect(transport.configures.last?.interpretation == .personalPhotoCollection)
        #expect(transport.configures.last?.keepOriginals == nil)
        #expect(transport.configures.last?.paused == nil)

        await source.pauseFolder(id: fid)
        await source.tick()
        #expect(transport.configures.count == 4)
        #expect(transport.configures.last?.paused == true)
        #expect(transport.configures.last?.keepOriginals == nil)
        #expect(transport.configures.last?.interpretation == nil)

        await source.resumeFolder(id: fid)
        await source.tick()
        #expect(transport.configures.count == 5)
        #expect(transport.configures.last?.paused == false)
        #expect(transport.configures.last?.keepOriginals == nil)
        #expect(transport.configures.last?.interpretation == nil)

        // Older pre-15.10.0 journal fallback: substate=="choose" with held-out history keeps explicit review open.
        let olderChooseStatus = PhotoCollectionStatus(
            collection: .folder(deviceCID: "cid-mac-test", folderID: fid),
            state: "setting_up",
            substate: "choose",
            upgradeState: .sharedPhotoPathActive,
            counts: PhotoCollectionCounts(),
            historyEstimates: [:]
        )
        let olderChoosePolicy = FolderPhotoControlsPolicy(
            folderID: fid,
            folderPhotosCapabilityListed: true,
            isSetup: false,
            kindsPhotosEnabled: true,
            photoPathOptedIn: true,
            photoHistoryOptedIn: false,
            hasHeldOutPhotoHistory: true,
            olderPhotoHistoryScanned: false,
            photoStatus: FolderPhotoStatusSummary(status: olderChooseStatus)
        )
        #expect(olderChoosePolicy.showsChooseInitialRangeInJournal)
        #expect(olderChoosePolicy.showsScanOlderPhotosAction)

        // Policy matrix: scanned folder (zero vs later nonzero counts) vs fresh range="none" folder.
        let scannedZeroPolicy = FolderPhotoControlsPolicy(
            folderID: fid,
            folderPhotosCapabilityListed: source.snapshot.folderPhotosCapabilityListed,
            isSetup: false,
            kindsPhotosEnabled: afterScan.kinds.photos,
            photoPathOptedIn: afterScan.photoPathOptedIn,
            photoHistoryOptedIn: afterScan.photoHistoryOptedIn,
            hasHeldOutPhotoHistory: afterScan.hasHeldOutPhotoHistory,
            olderPhotoHistoryScanned: afterScan.olderPhotoHistoryScanned,
            photoStatus: afterScan.photoStatus
        )
        #expect(!scannedZeroPolicy.showsActiveCounts)
        #expect(scannedZeroPolicy.showsOlderPhotosScannedPrompt)
        #expect(scannedZeroPolicy.journalHistoryReviewPath == "/app/sources/folders/\(fid)?device_cid=cid-mac-test&action=history")

        let postScanNonzero = PhotoCollectionStatus(
            collection: .folder(deviceCID: "cid-mac-test", folderID: fid),
            state: "on",
            substate: "steady",
            upgradeState: .sharedPhotoPathActive,
            counts: PhotoCollectionCounts(scannedTotal: 2, selected: 1, inJournal: 1, available: 2),
            historyEstimates: [
                "none": PhotoCollectionHistoryEstimate(covered: true, photos: 1),
                "all": PhotoCollectionHistoryEstimate(covered: false, deltaPhotos: 1, photos: 2),
            ]
        )
        transport.statusOverride = postScanNonzero
        await source.tick()
        let afterArrival = try #require(source.snapshot.folders.first { $0.id == fid })
        let scannedNonzeroPolicy = FolderPhotoControlsPolicy(
            folderID: fid,
            folderPhotosCapabilityListed: source.snapshot.folderPhotosCapabilityListed,
            isSetup: false,
            kindsPhotosEnabled: afterArrival.kinds.photos,
            photoPathOptedIn: afterArrival.photoPathOptedIn,
            photoHistoryOptedIn: afterArrival.photoHistoryOptedIn,
            hasHeldOutPhotoHistory: afterArrival.hasHeldOutPhotoHistory,
            olderPhotoHistoryScanned: afterArrival.olderPhotoHistoryScanned,
            photoStatus: afterArrival.photoStatus
        )
        #expect(scannedNonzeroPolicy.showsActiveCounts)
        #expect(scannedNonzeroPolicy.showsOlderPhotosScannedPrompt)

        let freshZeroPolicy = FolderPhotoControlsPolicy(
            folderID: "fresh-new-only",
            folderPhotosCapabilityListed: true,
            isSetup: false,
            kindsPhotosEnabled: true,
            photoPathOptedIn: true,
            photoHistoryOptedIn: false,
            hasHeldOutPhotoHistory: false,
            olderPhotoHistoryScanned: false,
            photoStatus: FolderPhotoStatusSummary(status: postScanZero)
        )
        #expect(!freshZeroPolicy.showsActiveCounts)
        #expect(!freshZeroPolicy.showsOlderPhotosScannedPrompt)
        #expect(freshZeroPolicy.showsOpenInJournalAction)

        let freshNonzeroPolicy = FolderPhotoControlsPolicy(
            folderID: "fresh-new-only",
            folderPhotosCapabilityListed: true,
            isSetup: false,
            kindsPhotosEnabled: true,
            photoPathOptedIn: true,
            photoHistoryOptedIn: false,
            hasHeldOutPhotoHistory: false,
            olderPhotoHistoryScanned: false,
            photoStatus: FolderPhotoStatusSummary(status: postScanNonzero)
        )
        #expect(freshNonzeroPolicy.showsActiveCounts)
        #expect(!freshNonzeroPolicy.showsOlderPhotosScannedPrompt)
        #expect(freshNonzeroPolicy.showsOpenInJournalAction)
    }

    @Test @MainActor func cloudHoldBlocksHydrationOfflineTurnOffSurvivesRestartAndErrorHandling() async throws {
        let root = try makeTempDir("cloud-hold-and-errors")
        defer { try? FileManager.default.removeItem(at: root) }
        let watched = root.appendingPathComponent("CloudPhotos", isDirectory: true)
        try FileManager.default.createDirectory(at: watched, withIntermediateDirectories: true)

        let img = try makeJPEG()
        let imgURL = watched.appendingPathComponent("cloud.jpg")
        try img.write(to: imgURL)
        let clockNow = Date(timeIntervalSince1970: 1_796_700_000)
        try FileManager.default.setAttributes([.modificationDate: clockNow.addingTimeInterval(-600)], ofItemAtPath: imgURL.path)

        let reader = CloudStubReader()
        reader.placeholderRelPaths = ["cloud.jpg"]
        let transport = StubTransport()
        let storeDir = root.appendingPathComponent("store", isDirectory: true)
        final class SendableBox<T>: @unchecked Sendable {
            private let lock = NSLock()
            private var storage: T
            init(_ value: T) { self.storage = value }
            var value: T {
                get { self.lock.withLock { self.storage } }
                set { self.lock.withLock { self.storage = newValue } }
            }
        }
        let online = SendableBox(true)
        let holdReason = SendableBox<FolderCloudHoldReason?>(.lowPower)

        let engine1 = FolderSourceEngine(directory: storeDir, reader: reader)
        let source1 = FolderSource(
            engine: engine1,
            reader: reader,
            transport: transport,
            ownerPaused: { false },
            paired: { online.value },
            syncPaused: { false },
            serverURL: { online.value ? "http://127.0.0.1:1" : nil },
            cloudFetchHoldReason: { holdReason.value },
            now: { clockNow },
            runsLoop: false
        )

        guard case .added(let fid) = await source1.pickFolder(url: watched) else {
            Issue.record("expected .added")
            return
        }
        await source1.setDownloadsFromCloud(id: fid, on: true)
        await source1.confirmFolder(id: fid)
        await source1.tick()

        let cid = try #require(transport.scanBatches.first?.candidates.first?.candidateID)
        // With lowPowerMode hold active: wanted cloud.jpg MUST report cloud_waiting with 0 fetchFromCloud calls!
        transport.wantedQueue = [
            FolderPhotoWantedResponse(
                collection: .folder(deviceCID: "cid-mac-test", folderID: fid),
                wanted: [
                    PhotoWantedContractItem(
                        candidateID: cid,
                        reasonKind: "initial_range",
                        deliveryMode: "preview_512",
                        selectionRevision: "srev-1",
                        wantedRevision: "w-cloud-1",
                        canReportGone: true
                    ),
                ]
            ),
        ]
        await source1.tick()
        #expect(reader.fetchCalls.isEmpty, "MacCloudDownloadPolicy hold must block cloud photo hydration")
        #expect(transport.nonCopies.last?.status == .cloudWaiting)

        // Clear hold -> hydrates, uploads library_photo.jpg, receives delivered ACK -> releases cloud download!
        holdReason.value = nil
        transport.wantedQueue = [
            FolderPhotoWantedResponse(
                collection: .folder(deviceCID: "cid-mac-test", folderID: fid),
                wanted: [
                    PhotoWantedContractItem(
                        candidateID: cid,
                        reasonKind: "initial_range",
                        deliveryMode: "preview_512",
                        selectionRevision: "srev-1",
                        wantedRevision: "w-cloud-2",
                        canReportGone: true
                    ),
                ]
            ),
        ]
        await source1.tick()
        #expect(reader.fetchCalls == ["cloud.jpg"])
        #expect(transport.uploadedPixels.count == 1)
        // Give detached release task a moment to complete.
        for _ in 0..<20 where reader.releaseCalls.isEmpty {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(reader.releaseCalls == ["cloud.jpg"])

        // 409 photos_scan_restart triggers fresh full scan; 404 folder_photos_disabled flips capability to false.
        transport.statusResultOverride = .scanRestartRequired
        await source1.tick()
        transport.statusResultOverride = nil
        let startsBefore = transport.scanStarts.count
        await source1.tick()
        #expect(transport.scanStarts.count == startsBefore + 1)

        transport.statusResultOverride = .folderPhotosDisabled
        await source1.tick()
        #expect(source1.snapshot.folderPhotosCapabilityListed == false)
        transport.statusResultOverride = nil

        // Offline turn-off persists across FolderSourceEngine restart and flushes configure(turn_off: true) on reconnect!
        online.value = false
        await source1.setPhotoPath(id: fid, enabled: false)
        #expect(await engine1.pendingPhotoTurnOffIDs() == [fid])

        online.value = true
        let engine2 = FolderSourceEngine(directory: storeDir, reader: reader)
        let source2 = FolderSource(
            engine: engine2,
            reader: reader,
            transport: transport,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            serverURL: { "http://127.0.0.1:1" },
            now: { clockNow },
            runsLoop: false
        )
        #expect(await engine2.pendingPhotoTurnOffIDs() == [fid])
        await source2.tick()
        #expect(await engine2.pendingPhotoTurnOffIDs().isEmpty)
        #expect(transport.configures.last?.turnOff == true)
        #expect(transport.configures.last?.folderID == fid)
    }

    @Test @MainActor func ownerStopDuringWantedOrPrepareHaltsReadsUploadsAndNeverRecreatesDeletedState() async throws {
        let clockNow = Date(timeIntervalSince1970: 1_796_700_000)
        let settled = clockNow.addingTimeInterval(-600)

        enum StopAction: CaseIterable {
            case disablePhotoPath
            case pauseFolder
            case turnOffFolder
            case removeFolder
            case disableThenReenable
        }

        // 1. Deterministic stop-during-/wanted for every owner stop action + epoch-bump re-enable race.
        for action in StopAction.allCases {
            let root = try makeTempDir("stop-wanted-\(action)")
            defer { try? FileManager.default.removeItem(at: root) }
            let watched = root.appendingPathComponent("Photos", isDirectory: true)
            try FileManager.default.createDirectory(at: watched, withIntermediateDirectories: true)
            let imgURL = watched.appendingPathComponent("IMG_001.jpg")
            try makeJPEG().write(to: imgURL)
            try FileManager.default.setAttributes([.modificationDate: settled], ofItemAtPath: imgURL.path)

            let transport = StubTransport()
            let engine = FolderSourceEngine(directory: root.appendingPathComponent("store", isDirectory: true))
            let source = FolderSource(
                engine: engine,
                transport: transport,
                ownerPaused: { false },
                paired: { true },
                syncPaused: { false },
                serverURL: { "http://127.0.0.1:1" },
                now: { clockNow },
                runsLoop: false
            )
            guard case .added(let fid) = await source.pickFolder(url: watched) else {
                Issue.record("expected .added")
                return
            }
            await source.confirmFolder(id: fid)
            await source.tick()
            let cid = try #require(transport.scanBatches.first?.candidates.first?.candidateID)
            let stateFile = await engine.photoSyncStateURL(for: fid)
            #expect(FileManager.default.fileExists(atPath: stateFile.path))

            transport.wantedQueue = [
                FolderPhotoWantedResponse(
                    collection: .folder(deviceCID: "cid-mac-test", folderID: fid),
                    wanted: [
                        PhotoWantedContractItem(
                            candidateID: cid,
                            capturedAt: "2026-07-14T10:00:00Z",
                            reasonKind: "initial_range",
                            deliveryMode: "preview_512",
                            maxEdge: 512,
                            maxBytes: 262_144,
                            selectionRevision: "srev-1",
                            wantedRevision: "w-race",
                            canReportGone: true
                        ),
                    ]
                ),
            ]
            transport.ownerActionWhileWanted = { @MainActor in
                switch action {
                case .disablePhotoPath:
                    await source.setPhotoPath(id: fid, enabled: false)
                case .pauseFolder:
                    await source.pauseFolder(id: fid)
                case .turnOffFolder:
                    await source.turnOffFolder(id: fid)
                case .removeFolder:
                    await source.removeFolder(id: fid)
                case .disableThenReenable:
                    await source.setPhotoPath(id: fid, enabled: false)
                    await source.setPhotoPath(id: fid, enabled: true, includeHistory: false)
                }
            }

            await source.tick()
            #expect(transport.uploadedPixels.isEmpty, "Owner action \(action) during /wanted must upload 0 pixels")
            #expect(source.photoIOCounters.snapshot().fullReads == 0, "Owner action \(action) during /wanted must do 0 full reads")
            if action == .disablePhotoPath || action == .removeFolder {
                #expect(!FileManager.default.fileExists(atPath: stateFile.path), "Deleted state must not be recreated for \(action)")
            }
        }

        // 2. Deterministic stop-during-prepare: owner disables photo path while off-actor preview prep runs.
        let root = try makeTempDir("stop-prepare")
        defer { try? FileManager.default.removeItem(at: root) }
        let watched = root.appendingPathComponent("Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: watched, withIntermediateDirectories: true)
        let imgURL = watched.appendingPathComponent("IMG_002.jpg")
        try makeJPEG().write(to: imgURL)
        try FileManager.default.setAttributes([.modificationDate: settled], ofItemAtPath: imgURL.path)

        let reader = CloudStubReader()
        let transport = StubTransport()
        let engine = FolderSourceEngine(directory: root.appendingPathComponent("store", isDirectory: true), reader: reader)
        let source = FolderSource(
            engine: engine,
            reader: reader,
            transport: transport,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            serverURL: { "http://127.0.0.1:1" },
            now: { clockNow },
            runsLoop: false
        )
        guard case .added(let fid) = await source.pickFolder(url: watched) else {
            Issue.record("expected .added")
            return
        }
        await source.confirmFolder(id: fid)
        await source.tick()
        let cid = try #require(transport.scanBatches.first?.candidates.first?.candidateID)
        let stateFile = await engine.photoSyncStateURL(for: fid)

        transport.wantedQueue = [
            FolderPhotoWantedResponse(
                collection: .folder(deviceCID: "cid-mac-test", folderID: fid),
                wanted: [
                    PhotoWantedContractItem(
                        candidateID: cid,
                        capturedAt: "2026-07-14T10:00:00Z",
                        reasonKind: "initial_range",
                        deliveryMode: "preview_512",
                        maxEdge: 512,
                        maxBytes: 262_144,
                        selectionRevision: "srev-1",
                        wantedRevision: "w-prep",
                        canReportGone: true
                    ),
                ]
            ),
        ]
        // Synchronously block preparePhotoPreview512 until MainActor finishes disabling the folder!
        reader.onPreparePreview = {
            let sem = DispatchSemaphore(value: 0)
            Task { @MainActor in
                await source.setPhotoPath(id: fid, enabled: false)
                sem.signal()
            }
            sem.wait()
        }

        await source.tick()
        #expect(transport.uploadedPixels.isEmpty, "Stopping folder during preview preparation must upload 0 pixels")
        #expect(!FileManager.default.fileExists(atPath: stateFile.path), "Stopping folder during preview preparation must not recreate deleted state")
    }

    private final class FolderPhotoWireCaptureProtocol: URLProtocol, @unchecked Sendable {
        struct Captured: Sendable {
            let method: String
            let url: URL
            let protocolVersion: String?
            let folderPhotosHeader: String?
            let contentType: String?
            let body: Data
        }

        private static let lock = NSLock()
        nonisolated(unsafe) private static var captured: [Captured] = []
        nonisolated(unsafe) private static var replyBody: Data = Data()

        static func reset(replyJSON: String) {
            self.lock.withLock {
                self.captured = []
                self.replyBody = Data(replyJSON.utf8)
            }
        }

        static func snapshot() -> [Captured] {
            self.lock.withLock { self.captured }
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            var body = self.request.httpBody ?? Data()
            if body.isEmpty, let stream = self.request.httpBodyStream {
                stream.open()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let n = stream.read(&buffer, maxLength: buffer.count)
                    if n <= 0 { break }
                    body.append(buffer, count: n)
                }
                stream.close()
            }
            let record = Captured(
                method: self.request.httpMethod ?? "",
                url: self.request.url ?? URL(string: "http://127.0.0.1")!,
                protocolVersion: self.request.value(forHTTPHeaderField: "X-Solstone-Protocol-Version"),
                folderPhotosHeader: self.request.value(forHTTPHeaderField: FolderPhotoWire.headerName),
                contentType: self.request.value(forHTTPHeaderField: "Content-Type"),
                body: body
            )
            let data = Self.lock.withLock { () -> Data in
                Self.captured.append(record)
                return Self.replyBody
            }
            let response = HTTPURLResponse(
                url: record.url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: data)
            self.client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    @Test("FolderLiveTransport sends POST JSON for /folder/photos/status and GET query for /folder/photos/wanted")
    func liveTransportUsesPostForPhotoStatusAndGetForWanted() async throws {
        let statusReply = """
        {
          "ok": true,
          "status": {
            "contract_version": 1,
            "collection": {"kind": "folder", "device_cid": "sha256:abc", "folder_id": "photos-wire-test"},
            "display_name": "Photos",
            "state": "setting_up",
            "substate": "choose",
            "keep_originals": false,
            "counts": {
              "scanned_total": 1, "selected": 0, "received": 0, "pending_analysis": 0,
              "in_journal": 0, "waiting_on_device": 0, "available": 1, "left_out": 0,
              "undated": 0, "unavailable": 0, "selected_originals": 0, "moved_to_trash_by_owner": 0
            },
            "upgrade_state": "shared_photo_path_active"
          }
        }
        """
        FolderPhotoWireCaptureProtocol.reset(replyJSON: statusReply)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FolderPhotoWireCaptureProtocol.self]
        let transport = FolderLiveTransport(journal: UploadClient(sessionConfiguration: config))

        let statusResult = await transport.fetchFolderPhotoStatus(
            folderID: "photos-wire-test",
            serverURL: "http://127.0.0.1:19999"
        )
        guard case .ok(let decodedStatus) = statusResult else {
            Issue.record("Expected .ok status response, got \(statusResult)")
            return
        }
        #expect(decodedStatus.status.substate == "choose")
        #expect(decodedStatus.status.collection == .folder(deviceCID: "sha256:abc", folderID: "photos-wire-test"))

        let statusReq = try #require(FolderPhotoWireCaptureProtocol.snapshot().first)
        #expect(statusReq.method == "POST")
        #expect(statusReq.url.path == FolderPhotoWire.statusPath)
        #expect(statusReq.url.query == nil)
        #expect(statusReq.protocolVersion == "3")
        #expect(statusReq.folderPhotosHeader == "2")
        #expect(statusReq.contentType == "application/json")
        let reqBody = try JSONDecoder().decode(FolderPhotoStatusRequest.self, from: statusReq.body)
        #expect(reqBody.folderID == "photos-wire-test")

        let wantedReply = """
        {
          "collection": {"kind": "folder", "device_cid": "sha256:abc", "folder_id": "photos-wire-test"},
          "backpressured": false,
          "paused": false,
          "remaining": 0,
          "wanted": []
        }
        """
        FolderPhotoWireCaptureProtocol.reset(replyJSON: wantedReply)
        let wantedResult = await transport.fetchFolderPhotoWanted(
            folderID: "photos-wire-test",
            limit: 12,
            serverURL: "http://127.0.0.1:19999"
        )
        guard case .ok(let decodedWanted) = wantedResult else {
            Issue.record("Expected .ok wanted response, got \(wantedResult)")
            return
        }
        #expect(decodedWanted.wanted.isEmpty)
        let wantedReq = try #require(FolderPhotoWireCaptureProtocol.snapshot().first)
        #expect(wantedReq.method == "GET")
        #expect(wantedReq.url.path == FolderPhotoWire.wantedPath)
        #expect(wantedReq.url.query == "folder_id=photos-wire-test&limit=12")
        #expect(wantedReq.protocolVersion == "3")
        #expect(wantedReq.folderPhotosHeader == "2")

        // Verify actual serialized JSON wire bodies for scan/start and configure through FolderLiveTransport:
        // 1. scan/start omits keep_originals (never clobbers H).
        let startReply = """
        {"ok": true, "collection": {"kind": "folder", "device_cid": "sha256:abc", "folder_id": "photos-wire-test"}}
        """
        FolderPhotoWireCaptureProtocol.reset(replyJSON: startReply)
        var st = FolderPhotoSyncState()
        st.optInExistingFolder(existing: [(relPath: "old.jpg", inode: nil)])
        let full = try #require(st.buildFullScan(
            folderID: "photos-wire-test", scanID: "s-1", displayName: "Photos",
            deviceName: "Mac", deviceKind: "mac", interpretation: .mixed, keepOriginals: false, facet: nil
        ))
        _ = await transport.postFolderPhotoScanStart(full.start, serverURL: "http://127.0.0.1:19999")
        let startReq = try #require(FolderPhotoWireCaptureProtocol.snapshot().first)
        #expect(startReq.folderPhotosHeader == "2")
        let startJSON = try #require(JSONSerialization.jsonObject(with: startReq.body) as? [String: Any])
        #expect(startJSON["keep_originals"] == nil)
        #expect(startJSON["paused"] == nil)

        // 2. Automatic bootstrap configure serializes strictly initial_range="none" and omits range/paused/keep_originals/interpretation.
        let cfgReply = """
        {
          "contract_version": 1,
          "collection": {"kind": "folder", "device_cid": "sha256:abc", "folder_id": "photos-wire-test"},
          "state": "paused",
          "substate": "steady",
          "keep_originals": true,
          "counts": {"scanned_total": 0, "selected": 0, "received": 0, "pending_analysis": 0, "in_journal": 0, "waiting_on_device": 0, "available": 0, "left_out": 0, "undated": 0, "unavailable": 0, "selected_originals": 0, "moved_to_trash_by_owner": 0},
          "upgrade_state": "shared_photo_path_active"
        }
        """
        FolderPhotoWireCaptureProtocol.reset(replyJSON: cfgReply)
        st.markFullScanFinished(sentRevisions: full.sentRevisions, status: decodedStatus.status)
        let autoCfg = try #require(st.buildConfigure(
            folderID: "photos-wire-test", displayName: "Photos",
            interpretation: .mixed, keepOriginals: false, paused: false, facet: nil
        ))
        _ = await transport.postFolderPhotoConfigure(autoCfg, serverURL: "http://127.0.0.1:19999")
        let cfgReq = try #require(FolderPhotoWireCaptureProtocol.snapshot().first)
        #expect(cfgReq.folderPhotosHeader == "2")
        let cfgJSON = try #require(JSONSerialization.jsonObject(with: cfgReq.body) as? [String: Any])
        #expect(cfgJSON["initial_range"] as? String == "none")
        #expect(cfgJSON["range"] == nil)
        #expect(cfgJSON["widen_range"] == nil)
        #expect(cfgJSON["paused"] == nil)
        #expect(cfgJSON["keep_originals"] == nil)
        #expect(cfgJSON["interpretation"] == nil)
        #expect(cfgJSON["display_name"] == nil)
        #expect(cfgJSON["facet"] == nil)

        // 3. Explicit single-field keep_originals edit serializes ONLY keep_originals and omits unrelated keys.
        FolderPhotoWireCaptureProtocol.reset(replyJSON: cfgReply)
        st.markConfigured(status: decodedStatus.status, sentRequest: autoCfg)
        st.markKeepOriginalsDirty()
        let koCfg = try #require(st.buildConfigure(
            folderID: "photos-wire-test", displayName: "Photos",
            interpretation: .mixed, keepOriginals: true, paused: false, facet: nil
        ))
        _ = await transport.postFolderPhotoConfigure(koCfg, serverURL: "http://127.0.0.1:19999")
        let koReq = try #require(FolderPhotoWireCaptureProtocol.snapshot().first)
        let koJSON = try #require(JSONSerialization.jsonObject(with: koReq.body) as? [String: Any])
        #expect(koJSON["keep_originals"] as? Bool == true)
        #expect(koJSON["interpretation"] == nil)
        #expect(koJSON["paused"] == nil)
        #expect(koJSON["initial_range"] == nil)
        #expect(koJSON["range"] == nil)
    }

    @Test
    @MainActor
    func turnOffTombstoneSurvivesRoutineQueuedRestartedFullScanAndResumesOnExplicitReenable() async throws {
        let root = try makeTempDir("mac-turnoff-tombstone")
        defer { try? FileManager.default.removeItem(at: root) }
        let watched = root.appendingPathComponent("Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: watched, withIntermediateDirectories: true)
        let clockNow = Date(timeIntervalSince1970: 1_796_700_000)
        let settled = clockNow.addingTimeInterval(-300)
        let imgURL = watched.appendingPathComponent("IMG_001.jpg")
        try makeJPEG().write(to: imgURL)
        try FileManager.default.setAttributes([.modificationDate: settled], ofItemAtPath: imgURL.path)

        let storeDir = root.appendingPathComponent("store", isDirectory: true)
        let transport = StubTransport()
        let engine = FolderSourceEngine(directory: storeDir)
        let source = FolderSource(
            engine: engine,
            transport: transport,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            serverURL: { "http://127.0.0.1:1" },
            now: { clockNow },
            runsLoop: false
        )

        // 1. Initial brand-new folder setup uses `activate: false` (succeeds for new collections without
        //    ever clearing a tombstone).
        guard case .added(let fid) = await source.pickFolder(url: watched) else {
            Issue.record("expected .added")
            return
        }
        await source.confirmFolder(id: fid)
        await source.tick()
        #expect(transport.scanStarts.map(\.activate) == [false])
        let cid = try #require(transport.scanBatches.first?.candidates.first?.candidateID)

        // 2. Simulate Sources -> Turn off on the journal BEFORE a routine full rescan runs
        //    (`scanOlderPhotoHistory` on the live worker), across an app restart, AND across ordinary repoint!
        transport.journalTurnedOff = true
        transport.wantedQueue = [
            FolderPhotoWantedResponse(
                collection: .folder(deviceCID: "cid-mac-test", folderID: fid),
                wanted: [
                    PhotoWantedContractItem(
                        candidateID: cid,
                        capturedAt: "2026-07-14T10:00:00Z",
                        reasonKind: "initial_range",
                        deliveryMode: "preview_512",
                        maxEdge: 512,
                        maxBytes: 262_144,
                        selectionRevision: "srev-1",
                        wantedRevision: "w-tomb-1",
                        canReportGone: true
                    ),
                ]
            ),
        ]
        await source.scanOlderPhotoHistory(id: fid)

        // Queued routine full scan on real worker sends `activate: false`, leaves tombstone intact,
        // uploads 0 pixels, and refreshes folder photoStatus to "off".
        #expect(transport.scanStarts.map(\.activate) == [false, false])
        #expect(transport.journalTurnedOff == true, "Queued routine full scan must leave journal turn_off tombstone intact")
        #expect(transport.uploadedPixels.isEmpty, "Turned-off collection must upload 0 pixels")
        #expect(source.snapshot.folders.first { $0.id == fid }?.photoStatus?.state == "off")

        // Additional routine tick while off does not spam scan/start or upload pixels.
        await source.tick()
        #expect(transport.scanStarts.map(\.activate) == [false, false])
        #expect(transport.journalTurnedOff == true)
        #expect(transport.uploadedPixels.isEmpty)

        // App restart reloading persisted state from disk: routine rescan STILL sends `activate: false`
        // and leaves tombstone intact with 0 pixels!
        let restartedEngine = FolderSourceEngine(directory: storeDir)
        let restartedSource = FolderSource(
            engine: restartedEngine,
            transport: transport,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            serverURL: { "http://127.0.0.1:1" },
            now: { clockNow },
            runsLoop: false
        )
        await restartedSource.tick()
        #expect(transport.scanStarts.map(\.activate) == [false, false, false])
        #expect(transport.journalTurnedOff == true, "Restarted full scan must leave journal turn_off tombstone intact")
        #expect(transport.uploadedPixels.isEmpty)
        #expect(restartedSource.snapshot.folders.first { $0.id == fid }?.photoStatus?.state == "off")

        // Ordinary repoint MUST NOT set re-enable (`activate: false`, leaves tombstone intact)!
        let repointedDir = root.appendingPathComponent("PhotosMoved", isDirectory: true)
        try FileManager.default.createDirectory(at: repointedDir, withIntermediateDirectories: true)
        let movedImg = repointedDir.appendingPathComponent("IMG_001.jpg")
        try makeJPEG().write(to: movedImg)
        try FileManager.default.setAttributes([.modificationDate: settled], ofItemAtPath: movedImg.path)
        let repointed = await restartedSource.repointFolder(id: fid, url: repointedDir)
        #expect(repointed == true)
        await restartedSource.tick()
        #expect(transport.scanStarts.last?.activate == false, "Ordinary repoint must send activate: false")
        #expect(transport.journalTurnedOff == true, "Ordinary repoint must leave journal turn_off tombstone intact")
        #expect(transport.uploadedPixels.isEmpty)

        // 3. Explicit re-enable with start accepted + reply lost + H off + retry MUST NOT resurrect!
        var kindsWithoutPhotos = FolderKinds.allOn
        kindsWithoutPhotos.photos = false
        await restartedSource.setKinds(id: fid, kinds: kindsWithoutPhotos)
        await restartedSource.setKinds(id: fid, kinds: .allOn)
        transport.dropNextScanStartReply = true
        await restartedSource.tick()
        #expect(transport.scanStarts.last?.activate == true, "Explicit re-enable first attempt sends activate: true")
        #expect(transport.journalTurnedOff == false, "Journal accepted start before reply was lost")
        // H clicks Turn off before retry!
        let startsBeforeLostRetry = transport.scanStarts.count
        transport.journalTurnedOff = true
        await restartedSource.tick()
        #expect(transport.scanStarts.count == startsBeforeLostRetry, "Lost-reply retry seeing status=off must send 0 scan/start and never resurrect tombstone")
        #expect(transport.journalTurnedOff == true, "Lost-reply retry must NOT resurrect H turn_off tombstone")
        #expect(transport.uploadedPixels.isEmpty)

        // 4. Normal explicit device re-enable (Photos kind off -> on) sends `activate: true`,
        //    deletes tombstone, then transient upload retains wanted lease across H folder pause
        //    (`paused: true, wanted: []` -> 0 reads/uploads) and delivers once H resumes!
        transport.wantedQueue.removeAll()
        await restartedSource.setKinds(id: fid, kinds: kindsWithoutPhotos)
        await restartedSource.setKinds(id: fid, kinds: .allOn)
        await restartedSource.tick()
        #expect(transport.scanStarts.last?.activate == true, "Explicit device re-enable must send activate: true")
        #expect(transport.journalTurnedOff == false, "Explicit device re-enable must clear journal tombstone")
        let resumedCID = try #require(transport.scanBatches.last?.candidates.first?.candidateID)
        // Lease resumedCID, fail transiently -> lease retained in pendingWanted.
        transport.pixelUploadResultOverride = .retryable(statusCode: 503, retryAfterMs: nil)
        transport.wantedQueue = [
            FolderPhotoWantedResponse(
                collection: .folder(deviceCID: "cid-mac-test", folderID: fid),
                wanted: [
                    PhotoWantedContractItem(
                        candidateID: resumedCID,
                        capturedAt: "2026-07-14T10:00:00Z",
                        reasonKind: "initial_range",
                        deliveryMode: "preview_512",
                        maxEdge: 512,
                        maxBytes: 262_144,
                        selectionRevision: "srev-2",
                        wantedRevision: "w-pause-mac-1",
                        canReportGone: true
                    ),
                ]
            ),
        ]
        let reoffer = transport.wantedQueue
        await restartedSource.tick()
        #expect(transport.uploadedPixels.count == 1)
        // Use a copy so the same wanted photo is present in both modes.
        let copy = root.appendingPathComponent("snapshot")
        try FileManager.default.copyItem(at: storeDir, to: copy)
        let ledger = copy.appendingPathComponent("ledger.json")
        var raw = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: ledger)) as? [String: Any])
        var records = try #require(raw["folders"] as? [[String: Any]])
        for mode in [FolderMode.on, .settingUp] {
            records[0]["mode"] = mode.rawValue
            raw["folders"] = records
            try JSONSerialization.data(withJSONObject: raw).write(to: ledger, options: .atomic)
            let saved = FolderSourceEngine(directory: copy)
            await saved.setFolderPhotosCapabilityListed(true)
            let photos = await saved.readPhotoSyncState(folderID: fid)
            #expect(photos?.pendingWanted.count == 1)
            let snap = await saved.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: .distantPast)
            #expect(snap.sealedWaiting == (mode == .on ? 1 : 0))
        }
        let fullReadsBeforePause = restartedSource.photoIOCounters.snapshot().fullReads

        // H pauses folder -> /wanted returns `paused: true, wanted: []` (status still reports setting_up/on in stub):
        // Retained lease MUST NOT be prepared/read/uploaded on this pass, and MUST stay queued for resume!
        transport.pixelUploadResultOverride = nil
        transport.journalPaused = true
        await restartedSource.tick()
        #expect(restartedSource.photoIOCounters.snapshot().fullReads == fullReadsBeforePause, "Paused folder must NOT prepare/read retained wanted lease")
        #expect(transport.uploadedPixels.count == 1, "Paused folder must NOT send retained wanted lease")

        // H resumes folder (`paused: false, wanted: []`) -> retained lease now uploads and settles!
        transport.journalPaused = false
        await restartedSource.tick()
        #expect(transport.uploadedPixels.count == 2, "Resumed folder must deliver retained wanted lease")

        transport.pixelUploadResultOverride = .permanentFailure(statusCode: 400, reasonCode: "file_metadata_invalid")
        transport.wantedQueue = reoffer
        await restartedSource.tick()
        #expect(transport.uploadedPixels.count == 3)
        let afterRefusal = FolderSourceEngine(directory: storeDir)
        await afterRefusal.setFolderPhotosCapabilityListed(true)
        let quiet = await afterRefusal.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: .distantPast)
        #expect(quiet.sealedWaiting == 0)
        #expect(!quiet.holdsUncounted)
        #expect(quiet.hasRefusedPhoto)
        #expect(menuStatusLine(.connected, caughtUpUnknown: quiet.hasRefusedPhoto) == JournalPill.connected.text)

        // The refusal must not conceal another copy that can still go on resume.
        var mixed = try #require(await afterRefusal.readPhotoSyncState(folderID: fid))
        mixed.applyWantedResponse(FolderPhotoWantedResponse(
            collection: .folder(deviceCID: "cid-mac-test", folderID: fid),
            wanted: [PhotoWantedContractItem(
                candidateID: "other", capturedAt: "2026-07-14T10:00:00Z", reasonKind: "initial_range",
                deliveryMode: "preview_512", maxEdge: 512, maxBytes: 262_144,
                selectionRevision: "srev-2", wantedRevision: "w-other", canReportGone: true
            )]
        ))
        records[0]["mode"] = FolderMode.paused.rawValue
        raw["folders"] = records
        try JSONSerialization.data(withJSONObject: raw).write(to: ledger, options: .atomic)
        let stopped = FolderSourceEngine(directory: copy)
        await stopped.setFolderPhotosCapabilityListed(true)
        await stopped.writePhotoSyncState(mixed, folderID: fid)
        let held = await stopped.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: .distantPast)
        #expect(held.sealedWaiting == 0)
        #expect(held.hasRefusedPhoto)
        #expect(held.holdsUncounted)
    }

    @Test
    @MainActor
    func failedSpendOfSavedActivationSendsZeroScanStartThenRecovers() async throws {
        let root = try makeTempDir("mac-failed-spend-activation")
        let photosStateDir = root.appendingPathComponent("store/photos", isDirectory: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: photosStateDir.path)
            try? FileManager.default.removeItem(at: root)
        }
        let watched = root.appendingPathComponent("Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: watched, withIntermediateDirectories: true)
        let clockNow = Date(timeIntervalSince1970: 1_796_700_000)
        let settled = clockNow.addingTimeInterval(-300)
        let imgURL = watched.appendingPathComponent("IMG_001.jpg")
        try makeJPEG().write(to: imgURL)
        try FileManager.default.setAttributes([.modificationDate: settled], ofItemAtPath: imgURL.path)

        let storeDir = root.appendingPathComponent("store", isDirectory: true)
        let transport = StubTransport()
        final class PairedFlag: @unchecked Sendable {
            private let lock = NSLock()
            var value = true
            var isPaired: Bool {
                get { lock.withLock { value } }
                set { lock.withLock { value = newValue } }
            }
        }
        let pairedFlag = PairedFlag()
        let engine = FolderSourceEngine(directory: storeDir)
        let source = FolderSource(
            engine: engine,
            transport: transport,
            ownerPaused: { false },
            paired: { pairedFlag.isPaired },
            syncPaused: { false },
            serverURL: { "http://127.0.0.1:1" },
            now: { clockNow },
            runsLoop: false
        )

        // 1. Initial setup completes (items populated and unchanged on disk).
        guard case .added(let fid) = await source.pickFolder(url: watched) else {
            Issue.record("expected .added")
            return
        }
        await source.confirmFolder(id: fid)
        await source.tick()
        #expect(transport.scanStarts.count == 1)
        let stateFile = await engine.photoSyncStateURL(for: fid)

        // 2. Save the reactivation and finish its walk with the same files.
        // The next write must be the pre-send spend, not the walk checkpoint.
        transport.journalTurnedOff = true
        pairedFlag.isPaired = false
        await source.setPhotoPath(id: fid, enabled: true, includeHistory: true)
        var pending = FolderPhotoSyncState.fromJSONData(try Data(contentsOf: stateFile))
        #expect(pending.pendingActivate && pending.needsWalkBeforeFullScan)
        #expect(pending.items.count == 1)
        let files = pending.items.values.map {
            FolderPhotoWalkedFile(relativePath: $0.relPath, inode: $0.inode, sizeBytes: $0.sizeBytes, mtimeMs: $0.mtimeMs)
        }
        pending.applyWalkAndProbes(allWalkedFiles: files, photoFiles: files, probeResults: [], completeListing: true)
        await engine.writePhotoSyncState(pending, folderID: fid)
        let savedBeforeSpend = FolderPhotoSyncState.fromJSONData(try Data(contentsOf: stateFile))
        #expect(savedBeforeSpend.pendingActivate == true)
        #expect(savedBeforeSpend.needsWalkBeforeFullScan == false)

        // 3. Make `store/photos` read-only (`0o500`) so `savePhotoSyncState` fails during the pre-send
        //    spend of `pendingActivate = false`!
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: photosStateDir.path)
        pairedFlag.isPaired = true
        let startsBeforeFailedSpend = transport.scanStarts.count
        await source.tick()

        // Failed durable spend MUST send ZERO `scan/start`, leave tombstone untouched, AND keep
        // `pendingActivate == true` in BOTH in-memory cache and on-disk state!
        #expect(transport.scanStarts.count == startsBeforeFailedSpend, "Failed spend of saved activation must send 0 scan/start")
        #expect(transport.journalTurnedOff == true, "Failed spend must not touch journal tombstone")
        let cachedAfterFail = try #require(await engine.readPhotoSyncState(folderID: fid))
        #expect(cachedAfterFail.pendingActivate == true, "Failed save must NOT advance in-memory cache")
        let diskAfterFail = FolderPhotoSyncState.fromJSONData(try Data(contentsOf: stateFile))
        #expect(diskAfterFail.pendingActivate == true)

        // 4. Restore directory writable (`0o700`) -> next tick spends durably, sends `activate: true`,
        //    clears tombstone, and recovers cleanly!
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: photosStateDir.path)
        await source.tick()
        #expect(transport.scanStarts.count == startsBeforeFailedSpend + 1)
        #expect(transport.scanStarts.last?.activate == true)
        #expect(transport.journalTurnedOff == false, "Recovery after writable disk must clear tombstone")
        let diskAfterRecover = FolderPhotoSyncState.fromJSONData(try Data(contentsOf: stateFile))
        #expect(diskAfterRecover.pendingActivate == false)
        #expect(diskAfterRecover.scanCompleted == true)
    }

    private final class CapabilityWireCaptureProtocol: URLProtocol, @unchecked Sendable {
        struct Record: Sendable {
            let method: String
            let path: String
            let folderPhotosHeader: String?
        }

        private static let lock = NSLock()
        nonisolated(unsafe) private static var captured: [Record] = []
        nonisolated(unsafe) private static var replyBody: Data = Data()

        static func reset(replyJSON: String) {
            self.lock.withLock {
                self.captured = []
                self.replyBody = Data(replyJSON.utf8)
            }
        }

        static func snapshot() -> [Record] {
            self.lock.withLock { self.captured }
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let url = self.request.url ?? URL(string: "http://127.0.0.1")!
            let rec = Record(
                method: self.request.httpMethod ?? "",
                path: url.path,
                folderPhotosHeader: self.request.value(forHTTPHeaderField: FolderPhotoWire.headerName)
            )
            let data = Self.lock.withLock { () -> Data in
                Self.captured.append(rec)
                return Self.replyBody
            }
            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: data)
            self.client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    @Test("Mac folder capability reader accepts old-only, new-only, or both markers and rejects neither")
    @MainActor
    func folderPhotosCapabilityAcceptsOldOnlyNewOnlyOrBothAndRejectsNeither() async throws {
        let cases: [(label: String, statusJSON: String, expected: Bool)] = [
            ("old-only", #"{"capabilities":["folder","folder_photos"]}"#, true),
            ("new-only", #"{"capabilities":["folder","folder_photos_v2"]}"#, true),
            ("both", #"{"capabilities":["folder","folder_photos","folder_photos_v2"]}"#, true),
            ("neither", #"{"capabilities":["folder","photos_library_ingest"]}"#, false),
        ]

        for entry in cases {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("mac-pf-cap-\(entry.label)-\(UUID().uuidString)", isDirectory: true)
            let watched = root.appendingPathComponent("Watched", isDirectory: true)
            try FileManager.default.createDirectory(at: watched, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }

            CapabilityWireCaptureProtocol.reset(replyJSON: entry.statusJSON)
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [CapabilityWireCaptureProtocol.self]
            let liveTransport = FolderLiveTransport(journal: UploadClient(sessionConfiguration: config))

            let engine = FolderSourceEngine(directory: root.appendingPathComponent("store", isDirectory: true))
            let source = FolderSource(
                engine: engine,
                transport: liveTransport,
                ownerPaused: { false },
                paired: { true },
                syncPaused: { false },
                serverURL: { "http://127.0.0.1:19999" },
                runsLoop: false
            )

            _ = await source.pickFolder(url: watched)
            #expect(
                source.snapshot.folderPhotosCapabilityListed == entry.expected,
                "Unexpected folderPhotosCapabilityListed for \(entry.label)"
            )
            let preScoped = CapabilityWireCaptureProtocol.snapshot()
            let statusCall = try #require(preScoped.first(where: { $0.path == "/api/system/status" }))
            #expect(statusCall.folderPhotosHeader == nil, "Status check must not send X-Solstone-Folder-Photos")
            if let facetsCall = preScoped.first(where: { $0.path == "/app/devices/ingest/folder/facets" }) {
                #expect(facetsCall.folderPhotosHeader == nil, "Ordinary folder route must not send X-Solstone-Folder-Photos")
            }

            if entry.label == "new-only" {
                // Capture actual `X-Solstone-Folder-Photos: 2` header on scoped `/folder/photos/*` calls
                // alongside the v2-only capability case, and verify multipart photo ingest omits it.
                CapabilityWireCaptureProtocol.reset(replyJSON: "{}")
                _ = await liveTransport.fetchFolderPhotoStatus(folderID: "f-v2", serverURL: "http://127.0.0.1:19999")
                _ = await liveTransport.fetchFolderPhotoWanted(folderID: "f-v2", limit: 5, serverURL: "http://127.0.0.1:19999")
                _ = await liveTransport.uploadFolderPhotoPixels(
                    filename: "library_photo.jpg",
                    bytes: Data([0xFF, 0xD8, 0xFF, 0xD9]),
                    metaPhoto: MetaPhotoUpload(
                        assetID: "cand-1",
                        collection: .folder(deviceCID: "sha256:abc", folderID: "f-v2"),
                        wantedRevision: "w-1",
                        deliveryMode: .preview512,
                        renditionKind: .preview
                    ),
                    capturedAt: nil,
                    serverURL: "http://127.0.0.1:19999",
                    isCurrent: { true }
                )
                let scoped = CapabilityWireCaptureProtocol.snapshot()
                let photoStatusCall = try #require(scoped.first(where: { $0.path == FolderPhotoWire.statusPath }))
                #expect(photoStatusCall.folderPhotosHeader == "2")
                let photoWantedCall = try #require(scoped.first(where: { $0.path == FolderPhotoWire.wantedPath }))
                #expect(photoWantedCall.folderPhotosHeader == "2")
                let multipartCall = try #require(scoped.first(where: { $0.path == FolderPhotoWire.ingestPath }))
                #expect(multipartCall.folderPhotosHeader == nil, "Multipart /app/devices/ingest must not send X-Solstone-Folder-Photos")
            }
        }
    }

    @Test("Nondefault initial originals and facet seed on initial scan/start only and never replay on lost-reply retry")
    @MainActor
    func nondefaultInitialOriginalsAndFacetNeverReplayAfterLostScanStart() async throws {
        let root = try makeTempDir("mac-nondef-init")
        let watched = root.appendingPathComponent("Studio", isDirectory: true)
        try FileManager.default.createDirectory(at: watched, withIntermediateDirectories: true)
        let img = watched.appendingPathComponent("IMG_001.jpg")
        try makeJPEG().write(to: img)
        let settled = Date().addingTimeInterval(-300)
        try FileManager.default.setAttributes([.modificationDate: settled], ofItemAtPath: img.path)

        let transport = StubTransport()
        let engine = FolderSourceEngine(directory: root.appendingPathComponent("store", isDirectory: true))
        let source = FolderSource(
            engine: engine,
            transport: transport,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            serverURL: { "http://127.0.0.1:1" },
            runsLoop: false
        )

        guard case .added(let fid) = await source.pickFolder(url: watched) else {
            Issue.record("expected .added")
            return
        }
        // Choose nondefault initial settings BEFORE confirming / before first scan.
        await source.setKeepOriginals(id: fid, enabled: true)
        await source.setFacet(id: fid, facet: "work")
        await source.setPhotoInterpretation(id: fid, interpretation: .personalPhotoCollection)
        let preState = try #require(await engine.readPhotoSyncState(folderID: fid))
        #expect(!preState.hasDirtyConfigFields, "Pre-setup edits must not mark configure dirty")

        await source.confirmFolder(id: fid)
        transport.dropNextScanStartReply = true
        await source.tick()
        #expect(transport.scanStarts.count == 1)
        #expect(transport.scanStarts[0].keepOriginals == true)
        #expect(transport.scanStarts[0].facet == "work")
        #expect(transport.scanStarts[0].interpretation == .personalPhotoCollection)
        #expect(transport.configures.isEmpty)

        // Retry after lost scan/start reply (status reports existing collection, not never_set_up):
        // must omit keep_originals/facet/interpretation/display_name and emit 0 automatic configures!
        await source.tick()
        #expect(transport.scanStarts.count == 2)
        #expect(transport.scanStarts[1].keepOriginals == nil)
        #expect(transport.scanStarts[1].facet == nil)
        #expect(transport.scanStarts[1].interpretation == nil)
        #expect(transport.scanStarts[1].displayName == nil)
        #expect(transport.configures.isEmpty, "New-folder initial setup must not send automatic configure")

        // Post-setup explicit toggle sends ONLY keep_originals via configure (omits unchanged facet).
        await source.setKeepOriginals(id: fid, enabled: false)
        await source.tick()
        #expect(transport.configures.count == 1)
        #expect(transport.configures[0].keepOriginals == false)
        #expect(transport.configures[0].facet == nil)
        #expect(transport.configures[0].clearFacet == false)
        #expect(transport.configures[0].interpretation == nil)
        #expect(transport.configures[0].paused == nil)
        let unchangedFacetBody = try #require(try FolderPhotoWire.configureRequest(transport.configures[0]).body)
        let unchangedFacetJSON = try #require(JSONSerialization.jsonObject(with: unchangedFacetBody) as? [String: Any])
        #expect(unchangedFacetJSON["facet"] == nil, "Unchanged facet must omit `facet` key in JSON")

        // Deliberate named->none facet clear (`work -> nil`) serializes explicit `"facet": null` (NSNull).
        await source.setFacet(id: fid, facet: nil)
        await source.tick()
        #expect(transport.configures.count == 2)
        #expect(transport.configures[1].facet == nil)
        #expect(transport.configures[1].clearFacet == true)
        let clearFacetBody = try #require(try FolderPhotoWire.configureRequest(transport.configures[1]).body)
        let clearFacetJSON = try #require(JSONSerialization.jsonObject(with: clearFacetBody) as? [String: Any])
        #expect(clearFacetJSON["facet"] is NSNull, "Deliberate work->none facet clear must emit JSON null (NSNull)")
        #expect(clearFacetJSON["keep_originals"] == nil)
        #expect(clearFacetJSON["interpretation"] == nil)
        #expect(clearFacetJSON["paused"] == nil)

        // No-op nil->nil setFacet emits 0 configures; subsequent unrelated edit omits `facet`.
        await source.setFacet(id: fid, facet: nil)
        await source.tick()
        #expect(transport.configures.count == 2)
        await source.setKeepOriginals(id: fid, enabled: true)
        await source.tick()
        #expect(transport.configures.count == 3)
        let postClearBody = try #require(try FolderPhotoWire.configureRequest(transport.configures[2]).body)
        let postClearJSON = try #require(JSONSerialization.jsonObject(with: postClearBody) as? [String: Any])
        #expect(postClearJSON["facet"] == nil, "Unchanged nil facet must omit `facet` key after clear")
    }
}
