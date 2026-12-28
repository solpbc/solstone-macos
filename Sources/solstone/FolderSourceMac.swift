// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import CoreFoundation
import CoreServices
import CryptoKit
import Darwin
import Foundation
import Network
import SolstonePhotosCore

/// One regular file discovered during a non-hydrating recursive folder walk.
struct FolderScannedFile: Equatable, Sendable {
    var relativePath: String
    var absolutePath: String
    var fileExtension: String
    var sizeBytes: Int64
    var modifiedMs: Int64
    var createdMs: Int64?
    var device: UInt64
    var inode: UInt64
    var isSymlink: Bool
    /// True when the file's bytes are only in cloud storage (`SF_DATALESS`):
    /// name, size and dates are real, and nothing may read bytes without downloading first.
    var isPlaceholder: Bool = false
    var photoBirth: FolderPhotoBirth? = nil
    var onMount = false
}

/// Output of one non-hydrating recursive folder walk.
struct FolderWalkResult: Equatable, Sendable {
    enum RootStatus: Equatable, Sendable {
        case ok
        case missing
        case accessOff
        case unreadable
    }

    var status: RootStatus = .ok
    /// True only when every non-package subdirectory was enumerated completely.
    var complete: Bool = true
    var files: [FolderScannedFile] = []
    /// Relative paths of legacy `.icloud` stubs or in-progress downloads.
    /// Tracked entries matching these paths must not be treated as deleted.
    var deferredPaths: Set<String> = []
    var skippedPaths: Set<String> = []
    var mountedDirectories: [String: UInt64] = [:]
    /// Relative directory prefixes (without trailing slash) that were unreadable or failed to list.
    /// Tracked entries under these prefixes must not be treated as deleted.
    var unreachablePrefixes: [String] = []
    /// Relative directory prefixes (without trailing slash) skipped because macOS treats them as
    /// atomic document/app packages (e.g. `.pages`, `.key`, `.rtfd`). Previously tracked internal
    /// parts under these prefixes are retired locally without emitting journal removals.
    var packagePrefixes: [String] = []
    /// Owner-visible relative paths of non-empty software packages left out during this walk.
    var excludedPackages: [String] = []
    /// Silent software caches (`__pycache__`) and empty excluded packages left out during this walk.
    var silentExcludedPackages: [String] = []
    /// Merged union of `excludedPackages` and `silentExcludedPackages` retired without `"removed"`.
    var retirePackages: [String] = []
    var unreadableDirs: Int = 0
    /// How many of `unreachablePrefixes` this app isn't allowed into.
    var deniedDirs: Int = 0
    /// The volumes the listed directories are on.
    var volumes: Set<UInt64> = []

    /// Whether only folders this app isn't allowed into were missed.
    var isWholeButForDeniedDirs: Bool { status == .ok && unreachablePrefixes.count == deniedDirs }
}

/// Read result from safely streaming a local non-dataless file on disk.
struct FolderFileReadResult: Equatable, Sendable {
    var sha256: String
    var sizeBytes: Int64
    /// Populated when the caller requested inline bytes (e.g. text classification or note baseline).
    var inlineData: Data?
}

/// Lightweight non-hydrating stat probe for one file path.
struct FolderFileProbe: Equatable, Sendable {
    var isRegular: Bool
    var isSymlink: Bool
    var isDataless: Bool
}

/// Result of requesting one cloud-only file's bytes from its provider.
enum FolderCloudFetchResult: Equatable, Sendable {
    /// File was cloud-only and this app downloaded its bytes locally.
    /// Carries the post-download size and mtime so callers can release it safely if the folder changes mid-flight.
    case downloaded(sizeBytes: Int64, modifiedMs: Int64)
    /// File was already local before this app requested it; do not evict it later.
    case alreadyLocal
    /// Download failed, timed out, or the file was no longer eligible.
    case failed
}

/// Protocol abstracting macOS filesystem, metadata, image conversion, and access checks for tests.
protocol FolderSystemReading: Sendable {
    func homePath() -> String
    func checkFolderAccess(path: String) -> FolderWalkResult.RootStatus
    func isThirdPartyStoragePath(_ path: String) -> Bool
    func isPackageDirectory(_ path: String) -> Bool
    func isPackageDirectory(path: String, bookmark: Data?) -> Bool
    func cloudProvider(for path: String) -> FolderCloudProvider
    func walk(rootPath: String, bookmark: Data?) -> FolderWalkResult
    func walk(rootPath: String, bookmark: Data?, includeSoftwarePackages: Bool) -> FolderWalkResult
    func probeFile(path: String, rootPath: String, bookmark: Data?) -> FolderFileProbe?
    func readMetadata(path: String, canonicalRoot: String, isImage: Bool) -> (isScreenshot: Bool, platform: FolderPlatformMetadata?)
    func canOpen(path: String, canonicalRoot: String) -> Bool
    func readAndHash(path: String, canonicalRoot: String, expectedDevice: UInt64?, expectedInode: UInt64?, maxInlineBytes: Int?) -> FolderFileReadResult?
    func stageFile(sourcePath: String, canonicalRoot: String, destinationURL: URL, expectedSHA256: String?, imageConversion: FolderImageConversion, maxImagePixels: Int64, maxBytes: Int64) -> FolderStagedFileResult
    /// Download one cloud-only file so its bytes are local. Blocks until local, failed, or `timeout` elapses.
    func fetchFromCloud(path: String, rootPath: String, bookmark: Data?, timeout: TimeInterval) -> FolderCloudFetchResult
    /// Remove the local copy of an iCloud file this app downloaded, only if unchanged since it was read.
    func releaseCloudDownload(path: String, rootPath: String, bookmark: Data?, sizeBytes: Int64, modifiedMs: Int64)
    /// Non-hydrating check for `kMDItemIsScreenCapture` xattr on a cloud-only still placeholder.
    func isCloudScreenshotPlaceholder(path: String, rootPath: String, bookmark: Data?) -> Bool
    /// Non-hydrating stat of one photo candidate inside the watched folder root.
    func statPhotoFile(path: String, rootPath: String, bookmark: Data?) -> FolderPhotoFileStat
    /// Bounded (`<= 256 KiB`) non-hydrating header + optional exact `.xmp` sidecar inspection.
    func inspectPhotoHeader(
        path: String,
        sidecarPath: String?,
        sidecarState: PhotoSidecarPairingState,
        rootPath: String,
        bookmark: Data?
    ) -> (outcome: FolderPhotoEdgeMetadataResult, bytesRead: UInt64)
    /// On-demand `preview_512` generation for a journal-selected photo (hydrating from cloud ONLY when `allowRemote == true`).
    func preparePhotoPreview512(
        path: String,
        rootPath: String,
        bookmark: Data?,
        maxEdge: Int,
        maxBytes: UInt64,
        allowRemote: Bool,
        timeout: TimeInterval
    ) -> Result<FolderPhotoPreparedPayload, FolderPhotoPrepareFailure>
    /// On-demand original byte read (`<= maxBytes`) for a journal-selected photo with `keep_originals` authorized.
    func readPhotoOriginal(
        path: String,
        rootPath: String,
        bookmark: Data?,
        maxBytes: UInt64,
        allowRemote: Bool,
        timeout: TimeInterval
    ) -> Result<FolderPhotoPreparedPayload, FolderPhotoPrepareFailure>
}

extension FolderSystemReading {
    func isPackageDirectory(_ path: String) -> Bool {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        return url.pathComponents.contains {
            FolderPhotoMetadataConstants.isPhotoLibraryPackageDirectory($0)
        }
    }

    func isPackageDirectory(path: String, bookmark: Data?) -> Bool {
        isPackageDirectory(path)
    }

    func cloudProvider(for path: String) -> FolderCloudProvider {
        isThirdPartyStoragePath(path) ? .thirdPartyStorage : .none
    }

    func walk(rootPath: String, bookmark: Data?, includeSoftwarePackages: Bool) -> FolderWalkResult {
        walk(rootPath: rootPath, bookmark: bookmark)
    }

    func probeFile(path: String, rootPath: String, bookmark: Data?) -> FolderFileProbe? {
        guard let p = FolderSyncFile.probe(path: path) else { return nil }
        return FolderFileProbe(
            isRegular: p.isRegular,
            isSymlink: (p.info.st_mode & S_IFMT) == S_IFLNK,
            isDataless: p.isDataless
        )
    }

    func canOpen(path: String, canonicalRoot: String) -> Bool { true }

    func fetchFromCloud(path: String, rootPath: String, bookmark: Data?, timeout: TimeInterval) -> FolderCloudFetchResult {
        .failed
    }

    func releaseCloudDownload(path: String, rootPath: String, bookmark: Data?, sizeBytes: Int64, modifiedMs: Int64) {}

    func isCloudScreenshotPlaceholder(path: String, rootPath: String, bookmark: Data?) -> Bool {
        false
    }

    func statPhotoFile(path: String, rootPath: String, bookmark: Data?) -> FolderPhotoFileStat {
        guard let p = self.probeFile(path: path, rootPath: rootPath, bookmark: bookmark) else {
            return .missing
        }
        guard p.isRegular, !p.isSymlink else { return .unavailable }
        if let st = FolderSyncFile.probe(path: path) {
            let ino = FolderPhotoInode(device: UInt64(bitPattern: Int64(st.info.st_dev)), inode: UInt64(st.info.st_ino))
            let sec = Int64(st.info.st_mtimespec.tv_sec)
            let nsec = Int64(st.info.st_mtimespec.tv_nsec)
            let mtimeMs = sec * 1_000 + nsec / 1_000_000
            return .present(
                inode: ino,
                sizeBytes: UInt64(max(0, st.info.st_size)),
                mtimeMs: mtimeMs,
                resident: !p.isDataless,
                isPlaceholder: p.isDataless
            )
        }
        return .unavailable
    }

    func inspectPhotoHeader(
        path: String,
        sidecarPath: String?,
        sidecarState: PhotoSidecarPairingState,
        rootPath: String,
        bookmark: Data?
    ) -> (outcome: FolderPhotoEdgeMetadataResult, bytesRead: UInt64) {
        guard let p = self.probeFile(path: path, rootPath: rootPath, bookmark: bookmark) else {
            return (.unavailable, 0)
        }
        if p.isDataless { return (.cloudOnly, 0) }
        guard p.isRegular, !p.isSymlink else { return (.unavailable, 0) }
        let canonicalRoot = FolderSourceClassify.canonicalPath(rootPath)
        guard let read = self.readAndHash(
            path: path,
            canonicalRoot: canonicalRoot,
            expectedDevice: nil,
            expectedInode: nil,
            maxInlineBytes: Int(FolderSourceWireConstants.maxContentBytes)
        ), let data = read.inlineData else {
            return (.unavailable, 0)
        }
        guard var extracted = FolderPhotoMetadataExtractor.inspectStillHeader(data: data) else {
            return (.notSupportedStill, min(UInt64(data.count), FolderPhotoMetadataConstants.maxHeaderReadBytes))
        }
        var totalRead = extracted.headerBytesRead
        if sidecarState == .unique, let sidecarPath,
           let xmpRead = self.readAndHash(
            path: sidecarPath,
            canonicalRoot: canonicalRoot,
            expectedDevice: nil,
            expectedInode: nil,
            maxInlineBytes: Int(FolderPhotoMetadataConstants.maxSidecarBytes)
           ), let xmp = xmpRead.inlineData
        {
            totalRead += UInt64(xmp.count)
            FolderPhotoMetadataExtractor.mergeSidecarXMP(into: &extracted, sidecarState: .unique, sidecarData: xmp)
        }
        return (.extracted(extracted), totalRead)
    }

    func preparePhotoPreview512(
        path: String,
        rootPath: String,
        bookmark: Data?,
        maxEdge: Int,
        maxBytes: UInt64,
        allowRemote: Bool,
        timeout: TimeInterval
    ) -> Result<FolderPhotoPreparedPayload, FolderPhotoPrepareFailure> {
        var downloaded = false
        if let p = self.probeFile(path: path, rootPath: rootPath, bookmark: bookmark), p.isDataless {
            guard allowRemote else { return .failure(.cloudWaiting) }
            switch self.fetchFromCloud(path: path, rootPath: rootPath, bookmark: bookmark, timeout: timeout) {
            case .downloaded: downloaded = true
            case .alreadyLocal: downloaded = false
            case .failed: return .failure(.cloudWaiting)
            }
        }
        let canonicalRoot = FolderSourceClassify.canonicalPath(rootPath)
        guard let read = self.readAndHash(
            path: path,
            canonicalRoot: canonicalRoot,
            expectedDevice: nil,
            expectedInode: nil,
            maxInlineBytes: Int(max(FolderSourceWireConstants.maxContentBytes * 2, 128 * 1024 * 1024))
        ), let raw = read.inlineData else {
            return .failure(.unavailable)
        }
        switch FolderPhotoPreviewEncoder.encodePreview512(data: raw, maxEdge: maxEdge, maxBytes: maxBytes) {
        case .success(let jpeg):
            return .success(FolderPhotoPreparedPayload(bytes: jpeg, originalSHA256: read.sha256, downloadedFromCloud: downloaded))
        case .failure(.exceedsMaxBytes):
            return .failure(.exceedsMaxBytes)
        case .failure(.unsupportedOrInvalidImage):
            return .failure(.decodeFailed)
        }
    }

    func readPhotoOriginal(
        path: String,
        rootPath: String,
        bookmark: Data?,
        maxBytes: UInt64,
        allowRemote: Bool,
        timeout: TimeInterval
    ) -> Result<FolderPhotoPreparedPayload, FolderPhotoPrepareFailure> {
        var downloaded = false
        if let p = self.probeFile(path: path, rootPath: rootPath, bookmark: bookmark), p.isDataless {
            guard allowRemote else { return .failure(.cloudWaiting) }
            switch self.fetchFromCloud(path: path, rootPath: rootPath, bookmark: bookmark, timeout: timeout) {
            case .downloaded: downloaded = true
            case .alreadyLocal: downloaded = false
            case .failed: return .failure(.cloudWaiting)
            }
        }
        let canonicalRoot = FolderSourceClassify.canonicalPath(rootPath)
        guard let read = self.readAndHash(
            path: path,
            canonicalRoot: canonicalRoot,
            expectedDevice: nil,
            expectedInode: nil,
            maxInlineBytes: Int(min(maxBytes, UInt64(Int.max)))
        ), let raw = read.inlineData else {
            return .failure(.unavailable)
        }
        guard UInt64(raw.count) <= maxBytes else {
            return .failure(.exceedsMaxBytes)
        }
        return .success(FolderPhotoPreparedPayload(bytes: raw, originalSHA256: read.sha256, downloadedFromCloud: downloaded))
    }
}

enum FolderStagedFileResult: Equatable, Sendable {
    case ready(sha256: String, sizeBytes: Int64, finalExtension: String)
    case missing
    case dataless
    case unreadable
    case invalidContent
}

/// Live macOS filesystem & metadata reader built directly on `FolderSyncFiles`.
struct FolderSourceMacReader: FolderSystemReading {
    typealias ClassifyImmediateDir = @Sendable (String, [String], [String], [String], [String]) throws -> FolderImmediateDirClass
    typealias DetectTreePackages = @Sendable ([String], [String]) throws -> [FolderPackageHit]

    var glowPrivacy: GlowPrivacy? = nil
    let markCache: ScreenshotMarkCache
    let now: @Sendable () -> Date
    let classifyDir: ClassifyImmediateDir
    let detectTree: DetectTreePackages
    static let whereFromsAttribute = "com.apple.metadata:kMDItemWhereFroms"
    static let quarantineAttribute = "com.apple.quarantine"

    init(
        glowPrivacy: GlowPrivacy? = nil,
        markCache: ScreenshotMarkCache = ScreenshotMarkCache(),
        now: @escaping @Sendable () -> Date = Date.init,
        classifyDir: @escaping ClassifyImmediateDir = { dirName, childDirs, childFiles, siblingDirs, siblingFiles in
            try FolderSoftwarePackages.classifyImmediateDir(
                dirName: dirName,
                childDirs: childDirs,
                childFiles: childFiles,
                siblingDirs: siblingDirs,
                siblingFiles: siblingFiles
            )
        },
        detectTree: @escaping DetectTreePackages = { filePaths, emptyDirs in
            try FolderSoftwarePackages.detectTreePackages(filePaths: filePaths, emptyDirs: emptyDirs)
        }
    ) {
        self.glowPrivacy = glowPrivacy
        self.markCache = markCache
        self.now = now
        self.classifyDir = classifyDir
        self.detectTree = detectTree
    }

    private struct DirIdentity: Hashable {
        let dev: dev_t
        let ino: ino_t
    }

    func homePath() -> String {
        FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
    }

    func checkFolderAccess(path: String) -> FolderWalkResult.RootStatus {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let listing = FolderSyncFiles.withAccess(to: url) {
            FolderSyncFiles.withoutMaterialization {
                Self.canListDirectory(path)
            } ?? .failed
        }
        switch listing {
        case .complete: return .ok
        case .missing: return .missing
        case .denied: return .accessOff
        case .deferred, .failed: return .unreadable
        }
    }

    func isThirdPartyStoragePath(_ path: String) -> Bool {
        let expanded = (path as NSString).expandingTildeInPath
        let canonical = FolderSourceClassify.canonicalPath(expanded)
        let home = homePath()
        let cloudStorage = home + "/Library/CloudStorage/"
        let cloudStorageRoot = home + "/Library/CloudStorage"
        return expanded.hasPrefix(cloudStorage)
            || expanded == cloudStorageRoot
            || canonical.hasPrefix(cloudStorage)
            || canonical == cloudStorageRoot
    }

    func cloudProvider(for path: String) -> FolderCloudProvider {
        if isThirdPartyStoragePath(path) {
            return .thirdPartyStorage
        }
        let expanded = (path as NSString).expandingTildeInPath
        let canonical = FolderSourceClassify.canonicalPath(expanded)
        let home = homePath()
        let mobileDocs = home + "/Library/Mobile Documents/"
        if expanded.hasPrefix(mobileDocs) || canonical.hasPrefix(mobileDocs) {
            return .icloud
        }
        let isUbiq = FolderSyncFiles.withoutMaterialization {
            FileManager.default.isUbiquitousItem(at: URL(fileURLWithPath: canonical, isDirectory: true))
        } ?? false
        return isUbiq ? .icloud : .none
    }

    func walk(rootPath: String, bookmark: Data?) -> FolderWalkResult {
        walk(rootPath: rootPath, bookmark: bookmark, includeSoftwarePackages: false)
    }

    func walk(rootPath: String, bookmark: Data?, includeSoftwarePackages: Bool) -> FolderWalkResult {
        let resolvedURL = Self.resolveAccessURL(path: rootPath, bookmark: bookmark)
        let effectivePath = resolvedURL.path
        return FolderSyncFiles.withAccess(to: resolvedURL) {
            FolderSyncFiles.withoutMaterialization {
                Self.walkUnlocked(
                    rootPath: effectivePath,
                    privacy: glowPrivacy,
                    markCache: markCache,
                    now: now(),
                    includeSoftwarePackages: includeSoftwarePackages,
                    classifyDir: classifyDir,
                    detectTree: detectTree
                )
            } ?? FolderWalkResult(status: .unreadable, complete: false)
        }
    }

    private static func walkUnlocked(
        rootPath: String,
        privacy: GlowPrivacy?,
        markCache: ScreenshotMarkCache,
        now: Date,
        includeSoftwarePackages: Bool,
        classifyDir: ClassifyImmediateDir,
        detectTree: DetectTreePackages
    ) -> FolderWalkResult {
        var rootStat = stat()
        guard stat(rootPath, &rootStat) == 0 else {
            let status: FolderWalkResult.RootStatus
            switch errno {
            case ENOENT: status = .missing
            case EPERM, EACCES: status = .accessOff
            default: status = .unreadable
            }
            return FolderWalkResult(status: status, complete: false)
        }
        guard (rootStat.st_mode & S_IFMT) == S_IFDIR else {
            return FolderWalkResult(status: .unreadable, complete: false)
        }

        let canonicalRoot: String
        if let resolved = FolderSourceClassify.realpathString(rootPath) {
            canonicalRoot = resolved
        } else if FolderSyncFile.isDataless(flags: rootStat.st_flags),
                  let resolved = Self.withMaterialization(true, { FolderSourceClassify.realpathString(rootPath) }) ?? nil {
            canonicalRoot = resolved
        } else {
            return FolderWalkResult(status: .unreadable, complete: false)
        }

        var canonicalStat = stat()
        guard stat(canonicalRoot, &canonicalStat) == 0 else {
            return FolderWalkResult(status: errno == ENOENT ? .missing : (errno == EPERM || errno == EACCES ? .accessOff : .unreadable), complete: false)
        }

        // Pre-upgrade watched roots or bookmark targets pointing at a Photos library or macOS package
        // (or any subdirectory inside one) reuse the package exclusion so direct files never emit
        // and previously tracked parts retire locally without emitting journal removals.
        if Self.isPackageDirectory(rootPath) || Self.isPackageDirectory(canonicalRoot) {
            return FolderWalkResult(status: .ok, complete: true, files: [], packagePrefixes: [""])
        }

        struct BufferedFile {
            var file: FolderScannedFile
            var info: stat
            var isDataless: Bool
        }
        struct ChildDirCandidate {
            var name: String
            var relPath: String
            var dirPath: String
            var identity: DirIdentity
        }

        var result = FolderWalkResult(status: .ok, complete: true)
        var photoVolumes = FolderPhotoVolumes(rootDevice: canonicalStat.st_dev)
        var bufferedFiles: [BufferedFile] = []
        var emptyDirs: [String] = []
        var phaseAShown: [String] = []
        var phaseASilent: [String] = []
        var detectorFailed = false
        var visitedDirs: Set<DirIdentity> = [DirIdentity(dev: canonicalStat.st_dev, ino: canonicalStat.st_ino)]

        // Stage 1: metadata-only directory traversal + Phase A pruning (zero file opens).
        func descend(
            dirPath: String,
            relPrefix: String,
            dirName: String,
            siblingDirs: [String],
            siblingFiles: [String]
        ) {
            if detectorFailed { return }
            var children: [FolderSyncFile] = []
            let listing = Self.listDirectory(dirPath) { entry in
                children.append(entry)
            }
            switch listing {
            case .complete:
                break
            case .denied:
                if relPrefix.isEmpty {
                    result.status = .accessOff
                } else {
                    result.unreachablePrefixes.append(relPrefix)
                    result.unreadableDirs += 1
                    result.deniedDirs += 1
                }
                result.complete = false
                return
            case .missing:
                if relPrefix.isEmpty {
                    result.status = .missing
                } else {
                    result.unreachablePrefixes.append(relPrefix)
                }
                result.complete = false
                return
            case .deferred, .failed:
                if relPrefix.isEmpty {
                    result.status = .unreadable
                } else {
                    result.unreachablePrefixes.append(relPrefix)
                    result.unreadableDirs += 1
                }
                result.complete = false
                return
            }

            children.sort { $0.name < $1.name }

            var childDirs: [String] = []
            var childFiles: [String] = []
            var dirCandidates: [ChildDirCandidate] = []
            var dirBufferedFiles: [BufferedFile] = []
            var dirDeferred: [String] = []
            var dirSkipped: [String] = []
            var dirPackages: [String] = []

            for entry in children {
                let relPath = relPrefix.isEmpty ? entry.name : "\(relPrefix)/\(entry.name)"

                // Legacy iCloud stub (`.foo.icloud`) stands for `foo` without hydrating it.
                if let stubTarget = entry.cloudStubTarget {
                    let targetRel = relPrefix.isEmpty ? stubTarget : "\(relPrefix)/\(stubTarget)"
                    dirDeferred.append(targetRel)
                    if !FolderSourceClassify.isJunkEntry(stubTarget) {
                        childFiles.append(stubTarget)
                    }
                    continue
                }

                // Skip dotfiles, hidden macOS items, and OS/editor junk.
                if entry.isHidden || FolderSourceClassify.isJunkEntry(entry.name) {
                    if entry.isHidden && !entry.name.hasPrefix(".") { dirSkipped.append(relPath) }
                    continue
                }

                // In-progress downloads (including Safari `.download` packages) wait until finished.
                if FolderSourceClassify.isPartialDownload(entry.name) {
                    dirDeferred.append(relPath)
                    continue
                }

                let mode = entry.info.st_mode & S_IFMT

                if mode == S_IFLNK {
                    guard let resolved = FolderSourceClassify.realpathString(entry.path),
                          resolved == canonicalRoot || resolved.hasPrefix(canonicalRoot + "/") else {
                        continue
                    }
                    var targetInfo = stat()
                    guard lstat(resolved, &targetInfo) == 0 else { continue }
                    let targetMode = targetInfo.st_mode & S_IFMT
                    if targetMode == S_IFDIR {
                        if Self.isPackageDirectory(resolved) {
                            dirPackages.append(relPath)
                            continue
                        }
                        childDirs.append(entry.name)
                        dirCandidates.append(ChildDirCandidate(
                            name: entry.name,
                            relPath: relPath,
                            dirPath: resolved,
                            identity: DirIdentity(dev: targetInfo.st_dev, ino: targetInfo.st_ino)
                        ))
                    } else if targetMode == S_IFREG {
                        guard FolderSourceClassify.isValidRelativePath(relPath) else { continue }
                        let targetDataless = FolderSyncFile.isDataless(flags: targetInfo.st_flags)
                        childFiles.append(entry.name)
                        dirBufferedFiles.append(BufferedFile(
                            file: makeScannedFile(
                                relPath: relPath,
                                absPath: resolved,
                                info: targetInfo,
                                isSymlink: true,
                                isPlaceholder: targetDataless
                            ),
                            info: targetInfo,
                            isDataless: targetDataless
                        ))
                    }
                    continue
                }

                if entry.isDirectory {
                    if Self.isDirectPackageDirectory(entry.path, name: entry.name) {
                        dirPackages.append(relPath)
                        continue
                    }
                    childDirs.append(entry.name)
                    dirCandidates.append(ChildDirCandidate(
                        name: entry.name,
                        relPath: relPath,
                        dirPath: entry.path,
                        identity: DirIdentity(dev: entry.info.st_dev, ino: entry.info.st_ino)
                    ))
                    continue
                }

                if entry.isRegular {
                    guard FolderSourceClassify.isValidRelativePath(relPath) else { continue }
                    childFiles.append(entry.name)
                    dirBufferedFiles.append(BufferedFile(
                        file: makeScannedFile(
                            relPath: relPath,
                            absPath: entry.path,
                            info: entry.info,
                            isSymlink: false,
                            isPlaceholder: entry.isDataless
                        ),
                        info: entry.info,
                        isDataless: entry.isDataless
                    ))
                }
            }

            if !includeSoftwarePackages && !relPrefix.isEmpty {
                do {
                    let cls = try classifyDir(
                        dirName,
                        childDirs,
                        childFiles,
                        siblingDirs,
                        siblingFiles
                    )
                    switch cls {
                    case .keep:
                        break
                    case .silentCache, .excludeEmptyPackage:
                        phaseASilent.append(relPrefix)
                        return
                    case .excludePackage:
                        phaseAShown.append(relPrefix)
                        return
                    }
                } catch {
                    detectorFailed = true
                    result.status = .unreadable
                    result.complete = false
                    return
                }
            }

            result.deferredPaths.formUnion(dirDeferred)
            result.skippedPaths.formUnion(dirSkipped)
            result.packagePrefixes.append(contentsOf: dirPackages)
            bufferedFiles.append(contentsOf: dirBufferedFiles)

            if !relPrefix.isEmpty
                && childDirs.isEmpty
                && childFiles.isEmpty
                && dirDeferred.isEmpty
                && dirPackages.isEmpty {
                emptyDirs.append(relPrefix)
            }

            for child in dirCandidates {
                if detectorFailed { return }
                if !includeSoftwarePackages && FolderSoftwarePackages.isSilentCacheDirName(child.name) {
                    phaseASilent.append(child.relPath)
                    continue
                }
                if visitedDirs.insert(child.identity).inserted {
                    photoVolumes.directory(child.relPath, device: child.identity.dev)
                    descend(
                        dirPath: child.dirPath,
                        relPrefix: child.relPath,
                        dirName: child.name,
                        siblingDirs: childDirs,
                        siblingFiles: childFiles
                    )
                }
            }
        }

        descend(dirPath: canonicalRoot, relPrefix: "", dirName: "", siblingDirs: [], siblingFiles: [])
        if detectorFailed || result.status != .ok {
            return FolderWalkResult(status: result.status == .ok ? .unreadable : result.status, complete: false)
        }

        // Stage 2: Phase B tree detection & filtering before any mark/content probe.
        if !includeSoftwarePackages {
            let phaseBHits: [FolderPackageHit]
            do {
                phaseBHits = try detectTree(
                    bufferedFiles.map(\.file.relativePath),
                    emptyDirs
                )
            } catch {
                return FolderWalkResult(status: .unreadable, complete: false)
            }

            var phaseBShown: [String] = []
            var phaseBSilent: [String] = []
            for hit in phaseBHits {
                if result.unreachablePrefixes.contains(where: { FolderSoftwarePackages.prefixesOverlapCI(hit.relPath, $0) }) {
                    continue
                }
                if hit.silent || hit.empty {
                    phaseBSilent.append(hit.relPath)
                } else {
                    phaseBShown.append(hit.relPath)
                }
            }

            let excluded = FolderSoftwarePackages.mergePackagePrefixesCI(phaseAShown + phaseBShown)
            let silent = FolderSoftwarePackages.mergePackagePrefixesCI(phaseASilent + phaseBSilent)
                .filter { !FolderSoftwarePackages.pathUnderPrefixesCI($0, prefixes: excluded) }
            let retire = FolderSoftwarePackages.mergePackagePrefixesCI(excluded + silent)
            result.excludedPackages = excluded
            result.silentExcludedPackages = silent
            result.retirePackages = retire

            if !retire.isEmpty {
                bufferedFiles.removeAll { FolderSoftwarePackages.pathUnderPrefixesCI($0.file.relativePath, prefixes: retire) }
                result.deferredPaths = result.deferredPaths.filter { !FolderSoftwarePackages.pathUnderPrefixesCI($0, prefixes: retire) }
                result.skippedPaths = result.skippedPaths.filter { !FolderSoftwarePackages.pathUnderPrefixesCI($0, prefixes: retire) }
                result.packagePrefixes.removeAll { !$0.isEmpty && FolderSoftwarePackages.pathUnderPrefixesCI($0, prefixes: retire) }
            }
        }

        // Stage 3: post-filter volume attribution and Glow mark probes on surviving non-package files only.
        if result.retirePackages.isEmpty {
            result.mountedDirectories = photoVolumes.mounts
        } else {
            result.mountedDirectories = photoVolumes.mounts.filter { key, _ in
                !FolderSoftwarePackages.pathUnderPrefixesCI(key, prefixes: result.retirePackages)
            }
        }
        result.files = bufferedFiles.map(\.file)
        let fileStats: [(info: stat, isDataless: Bool)] = bufferedFiles.map { ($0.info, $0.isDataless) }
        for idx in result.files.indices {
            let identity = photoVolumes.identify(fileStats[idx].info, path: result.files[idx].absolutePath)
            result.files[idx].photoBirth = identity.birth
            result.files[idx].onMount = identity.onMount
        }
        result.volumes = Set(visitedDirs.map { UInt64($0.dev) })
        // Filter before classification, including PDF and metadata-only
        // delivery. A withheld replacement is not a removal of the old file.
        if let privacy, privacy.hasExclusions {
            var withheld = Set<String>()
            var keptFiles: [FolderScannedFile] = []
            keptFiles.reserveCapacity(result.files.count)
            var seenPaths = Set<String>()
            seenPaths.reserveCapacity(result.files.count)
            for idx in result.files.indices {
                let file = result.files[idx]
                let statEntry = fileStats[idx]
                seenPaths.insert(file.absolutePath)
                let probe = markCache.lookup(
                    path: file.absolutePath,
                    info: statEntry.info,
                    isDataless: statEntry.isDataless,
                    now: now
                )
                let stamp = Date(timeIntervalSince1970: Double(file.createdMs ?? file.modifiedMs) / 1000)
                if probe.marked, privacy.excludes(probe.spotlightDate ?? stamp) {
                    withheld.insert(file.relativePath)
                } else {
                    keptFiles.append(file)
                }
            }
            result.files = keptFiles
            result.deferredPaths.formUnion(withheld)
            if result.complete {
                markCache.pruneUnder(root: canonicalRoot, keeping: seenPaths)
            }
        }
        return result
    }

    private static func isDirectPackageDirectory(_ path: String, name: String) -> Bool {
        if FolderPhotoMetadataConstants.isPhotoLibraryPackageDirectory(name) {
            return true
        }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        return (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
    }

    func isPackageDirectory(_ path: String) -> Bool {
        Self.isPackageDirectory(path)
    }

    func isPackageDirectory(path: String, bookmark: Data?) -> Bool {
        if Self.isPackageDirectory(path) {
            return true
        }
        guard let bookmark else { return false }
        let resolvedURL = Self.resolveAccessURL(path: path, bookmark: bookmark)
        let resolvedPath = resolvedURL.path
        if Self.isPackageDirectory(resolvedPath) {
            return true
        }
        if let real = FolderSourceClassify.realpathString(resolvedPath), Self.isPackageDirectory(real) {
            return true
        }
        return false
    }

    private static func isPackageDirectory(_ path: String) -> Bool {
        let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        if url.pathComponents.contains(where: { FolderPhotoMetadataConstants.isPhotoLibraryPackageDirectory($0) }) {
            return true
        }
        return FolderSyncFiles.withoutMaterialization {
            var current = url
            for _ in 0..<256 {
                if (try? current.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true {
                    return true
                }
                let parent = current.deletingLastPathComponent()
                if parent.path == current.path {
                    break
                }
                current = parent
            }
            return false
        } ?? false
    }

    private static func canListDirectory(_ path: String) -> FolderSyncFiles.Listing {
        var info = stat()
        guard stat(path, &info) == 0 else { return classifyErrno(errno) }
        guard (info.st_mode & S_IFMT) == S_IFDIR else { return .failed }
        let unlisted = FolderSyncFile.isDataless(flags: info.st_flags)
        let openCheck: () -> FolderSyncFiles.Listing = {
            guard let handle = opendir(path) else { return classifyErrno(errno) }
            closedir(handle)
            return .complete
        }
        if unlisted {
            return withMaterialization(true, openCheck) ?? .failed
        }
        return openCheck()
    }

    /// List one canonicalized directory level without ever materializing regular file contents.
    /// Opens with `O_NOFOLLOW_ANY` so a symlink swapped between `lstat` and open cannot escape the
    /// folder root while materialization is temporarily enabled for a dataless directory.
    private static func listDirectory(_ path: String, visit: (FolderSyncFile) -> Void) -> FolderSyncFiles.Listing {
        var info = stat()
        guard lstat(path, &info) == 0 else { return classifyErrno(errno) }
        guard (info.st_mode & S_IFMT) == S_IFDIR else { return .failed }
        let unlisted = FolderSyncFile.isDataless(flags: info.st_flags)

        let readNames: () -> (FolderSyncFiles.Listing, [String]) = {
            let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            guard fd >= 0 else { return (classifyErrno(errno), []) }
            var openedInfo = stat()
            guard fstat(fd, &openedInfo) == 0, (openedInfo.st_mode & S_IFMT) == S_IFDIR else {
                let err = errno
                close(fd)
                return (classifyErrno(err), [])
            }
            guard let handle = fdopendir(fd) else {
                let err = errno
                close(fd)
                return (classifyErrno(err), [])
            }
            defer { closedir(handle) }
            var names: [String] = []
            while true {
                errno = 0
                guard let entry = readdir(handle) else {
                    return (errno == 0 ? .complete : classifyErrno(errno), names)
                }
                guard let name = direntName(entry), name != ".", name != ".." else { continue }
                names.append(name)
            }
        }

        let (dirStatus, names): (FolderSyncFiles.Listing, [String])
        if unlisted {
            guard let listed = withMaterialization(true, readNames) else { return .failed }
            (dirStatus, names) = listed
        } else {
            (dirStatus, names) = readNames()
        }
        guard dirStatus == .complete else { return dirStatus }

        var result: FolderSyncFiles.Listing = .complete
        for name in names {
            let child = path + "/" + name
            var childInfo = stat()
            guard lstat(child, &childInfo) == 0 else {
                if errno != ENOENT { result = .failed }
                continue
            }
            visit(FolderSyncFile(path: child, name: name, info: childInfo))
        }
        return result
    }

    private static func withMaterialization<T>(_ on: Bool, _ work: () -> T) -> T? {
        let type = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let scope = IOPOL_SCOPE_THREAD
        let previous = getiopolicy_np(type, scope)
        let wanted = on ? IOPOL_MATERIALIZE_DATALESS_FILES_ON : IOPOL_MATERIALIZE_DATALESS_FILES_OFF
        guard previous >= 0, setiopolicy_np(type, scope, wanted) == 0 else { return nil }
        defer { _ = setiopolicy_np(type, scope, previous) }
        return work()
    }

    private static func classifyErrno(_ code: Int32) -> FolderSyncFiles.Listing {
        switch code {
        case EPERM, EACCES: return .denied
        case ENOENT: return .missing
        default: return .failed
        }
    }

    private static func direntName(_ entry: UnsafeMutablePointer<dirent>) -> String? {
        let length = Int(entry.pointee.d_namlen)
        return withUnsafePointer(to: &entry.pointee.d_name) { pointer in
            pointer.withMemoryRebound(to: UInt8.self, capacity: length) { bytes in
                String(validating: UnsafeBufferPointer(start: bytes, count: length), as: UTF8.self)
            }
        }
    }

    private static func statModifiedMs(_ info: stat) -> Int64 {
        Int64(info.st_mtimespec.tv_sec) * 1000 + Int64(info.st_mtimespec.tv_nsec) / 1_000_000
    }

    private static func makeScannedFile(
        relPath: String,
        absPath: String,
        info: stat,
        isSymlink: Bool,
        isPlaceholder: Bool
    ) -> FolderScannedFile {
        let modifiedMs = statModifiedMs(info)
        let birthSec = Int64(info.st_birthtimespec.tv_sec)
        let createdMs: Int64? = birthSec > 0
            ? birthSec * 1000 + Int64(info.st_birthtimespec.tv_nsec) / 1_000_000
            : nil
        let ext = (relPath as NSString).pathExtension.lowercased()
        return FolderScannedFile(
            relativePath: relPath,
            absolutePath: absPath,
            fileExtension: ext,
            sizeBytes: Int64(info.st_size),
            modifiedMs: modifiedMs,
            createdMs: createdMs,
            device: UInt64(info.st_dev),
            inode: UInt64(info.st_ino),
            isSymlink: isSymlink,
            isPlaceholder: isPlaceholder
        )
    }

    func probeFile(path: String, rootPath: String, bookmark: Data?) -> FolderFileProbe? {
        let accessURL = Self.resolveAccessURL(path: rootPath, bookmark: bookmark)
        return FolderSyncFiles.withAccess(to: accessURL) {
            FolderSyncFiles.withoutMaterialization {
                let canonicalRoot = FolderSourceClassify.canonicalPath(accessURL.path)
                let rootPrefix = canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/"
                guard let target = FolderSourceClassify.realpathString(path),
                      target.hasPrefix(rootPrefix),
                      let p = FolderSyncFile.probe(path: target) else { return nil }
                return FolderFileProbe(
                    isRegular: p.isRegular,
                    isSymlink: (p.info.st_mode & S_IFMT) == S_IFLNK,
                    isDataless: p.isDataless
                )
            } ?? nil
        }
    }

    func fetchFromCloud(path: String, rootPath: String, bookmark: Data?, timeout: TimeInterval) -> FolderCloudFetchResult {
        let accessURL = Self.resolveAccessURL(path: rootPath, bookmark: bookmark)
        return FolderSyncFiles.withAccess(to: accessURL) {
            let precheck: (target: String, rootPrefix: String, alreadyLocal: Bool)? = FolderSyncFiles.withoutMaterialization {
                let canonicalRoot = FolderSourceClassify.canonicalPath(accessURL.path)
                let rootPrefix = canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/"
                guard let target = FolderSourceClassify.realpathString(path),
                      target.hasPrefix(rootPrefix) else { return nil }
                var before = stat()
                guard lstat(target, &before) == 0, (before.st_mode & S_IFMT) == S_IFREG else { return nil }
                return (target, rootPrefix, !FolderSyncFile.isDataless(flags: before.st_flags))
            } ?? nil
            guard let precheck else { return .failed }
            if precheck.alreadyLocal { return .alreadyLocal }

            let fileURL = URL(fileURLWithPath: precheck.target, isDirectory: false)
            let coordinator = NSFileCoordinator()
            let watchdog = FolderCoordinatorWatchdog(coordinator)
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + max(1, timeout)) {
                watchdog.fire()
            }
            var coordError: NSError?
            var downloadedInfo: (sizeBytes: Int64, modifiedMs: Int64)?
            coordinator.coordinate(readingItemAt: fileURL, options: .withoutChanges, error: &coordError) { url in
                guard let coordResolved = FolderSourceClassify.realpathString(url.path),
                      coordResolved.hasPrefix(precheck.rootPrefix) else { return }
                downloadedInfo = Self.withMaterialization(true) {
                    // Open with O_NONBLOCK first so a swapped FIFO/device can never wedge the coordinator.
                    let fd = open(coordResolved, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
                    guard fd >= 0 else { return nil }
                    defer { close(fd) }
                    var beforeRead = stat()
                    guard fstat(fd, &beforeRead) == 0, (beforeRead.st_mode & S_IFMT) == S_IFREG else {
                        return nil
                    }
                    let flags = fcntl(fd, F_GETFL)
                    if flags >= 0 {
                        _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK)
                    }
                    var byte: UInt8 = 0
                    _ = read(fd, &byte, 1)
                    var after = stat()
                    guard fstat(fd, &after) == 0,
                          (after.st_mode & S_IFMT) == S_IFREG,
                          !FolderSyncFile.isDataless(flags: after.st_flags) else {
                        return nil
                    }
                    return (Int64(after.st_size), Self.statModifiedMs(after))
                } ?? nil
            }
            watchdog.finish()
            guard coordError == nil, let info = downloadedInfo else { return .failed }
            return .downloaded(sizeBytes: info.sizeBytes, modifiedMs: info.modifiedMs)
        }
    }

    func releaseCloudDownload(path: String, rootPath: String, bookmark: Data?, sizeBytes: Int64, modifiedMs: Int64) {
        // Only iCloud Drive supports client-initiated eviction via `evictUbiquitousItem(at:)`.
        // Third-party File Provider domains under `~/Library/CloudStorage` have no public client
        // eviction API; their copies stay until the provider frees them.
        guard cloudProvider(for: rootPath) == .icloud else { return }
        let accessURL = Self.resolveAccessURL(path: rootPath, bookmark: bookmark)
        FolderSyncFiles.withAccess(to: accessURL) {
            let targetToEvict: String? = FolderSyncFiles.withoutMaterialization {
                let canonicalRoot = FolderSourceClassify.canonicalPath(accessURL.path)
                let rootPrefix = canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/"
                guard let target = FolderSourceClassify.realpathString(path),
                      target.hasPrefix(rootPrefix) else { return nil }
                var st = stat()
                // Only release the exact copy this app downloaded and read; any edit since stays put.
                guard lstat(target, &st) == 0,
                      (st.st_mode & S_IFMT) == S_IFREG,
                      !FolderSyncFile.isDataless(flags: st.st_flags),
                      Int64(st.st_size) == sizeBytes,
                      Self.statModifiedMs(st) == modifiedMs else { return nil }
                return target
            } ?? nil
            guard let targetToEvict else { return }
            // Never wrap `evictUbiquitousItem(at:)` in NSFileCoordinator (Apple docs warn it can deadlock).
            try? FileManager.default.evictUbiquitousItem(at: URL(fileURLWithPath: targetToEvict, isDirectory: false))
        }
    }

    func isCloudScreenshotPlaceholder(path: String, rootPath: String, bookmark: Data?) -> Bool {
        let accessURL = Self.resolveAccessURL(path: rootPath, bookmark: bookmark)
        return FolderSyncFiles.withAccess(to: accessURL) {
            FolderSyncFiles.withoutMaterialization {
                let canonicalRoot = FolderSourceClassify.canonicalPath(accessURL.path)
                let parentDir = (path as NSString).deletingLastPathComponent
                guard let resolvedParent = FolderSourceClassify.realpathString(parentDir),
                      resolvedParent == canonicalRoot || resolvedParent.hasPrefix(canonicalRoot + "/")
                else { return false }
                var st = stat()
                guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return false }
                let len = getxattr(path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, XATTR_NOFOLLOW)
                guard len > 0, len <= 4_096 else { return false }
                var buf = Data(count: len)
                let got = buf.withUnsafeMutableBytes { raw -> Int in
                    guard let base = raw.baseAddress else { return -1 }
                    return getxattr(path, "com.apple.metadata:kMDItemIsScreenCapture", base, len, 0, XATTR_NOFOLLOW)
                }
                guard got > 0 else { return false }
                let trimmed = buf.prefix(got)
                if let boolVal = (try? PropertyListSerialization.propertyList(from: trimmed, options: [], format: nil)) as? Bool {
                    return boolVal
                }
                if let numVal = (try? PropertyListSerialization.propertyList(from: trimmed, options: [], format: nil)) as? NSNumber {
                    return numVal.boolValue
                }
                return false
            } ?? false
        }
    }

    func statPhotoFile(path: String, rootPath: String, bookmark: Data?) -> FolderPhotoFileStat {
        let accessURL = Self.resolveAccessURL(path: rootPath, bookmark: bookmark)
        return FolderSyncFiles.withAccess(to: accessURL) {
            FolderSyncFiles.withoutMaterialization {
                var rootSt = stat()
                guard stat(accessURL.path, &rootSt) == 0, (rootSt.st_mode & S_IFMT) == S_IFDIR else {
                    return .unmounted
                }
                let canonicalRoot = FolderSourceClassify.canonicalPath(accessURL.path)
                let parentDir = (path as NSString).deletingLastPathComponent
                guard let resolvedParent = FolderSourceClassify.realpathString(parentDir),
                      resolvedParent == canonicalRoot || resolvedParent.hasPrefix(canonicalRoot + "/")
                else { return .unavailable }
                var st = stat()
                guard lstat(path, &st) == 0 else {
                    return errno == ENOENT ? .missing : .unavailable
                }
                if (st.st_mode & S_IFMT) == S_IFLNK || (st.st_mode & S_IFMT) != S_IFREG {
                    return .unavailable
                }
                let dataless = FolderSyncFile.isDataless(flags: st.st_flags)
                let ino = FolderPhotoInode(device: UInt64(bitPattern: Int64(st.st_dev)), inode: UInt64(st.st_ino))
                return .present(
                    inode: ino,
                    sizeBytes: UInt64(max(0, st.st_size)),
                    mtimeMs: Self.statModifiedMs(st),
                    resident: !dataless,
                    isPlaceholder: dataless
                )
            } ?? .unmounted
        }
    }

    func inspectPhotoHeader(
        path: String,
        sidecarPath: String?,
        sidecarState: PhotoSidecarPairingState,
        rootPath: String,
        bookmark: Data?
    ) -> (outcome: FolderPhotoEdgeMetadataResult, bytesRead: UInt64) {
        let accessURL = Self.resolveAccessURL(path: rootPath, bookmark: bookmark)
        return FolderSyncFiles.withAccess(to: accessURL) {
            FolderSyncFiles.withoutMaterialization {
                let canonicalRoot = FolderSourceClassify.canonicalPath(accessURL.path)
                var preSt = stat()
                guard lstat(path, &preSt) == 0 else { return (.unavailable, 0) }
                if FolderSyncFile.isDataless(flags: preSt.st_flags) { return (.cloudOnly, 0) }
                guard let opened = Self.openLocalRegularFile(path: path, canonicalRoot: canonicalRoot) else {
                    return (.unavailable, 0)
                }
                defer { close(opened.fd) }
                if FolderSyncFile.isDataless(flags: opened.info.st_flags) { return (.cloudOnly, 0) }
                guard opened.info.st_size > 0 else { return (.notSupportedStill, 0) }
                return FolderPhotoPOSIXFileProcessor.inspectStillHeader(
                    fd: opened.fd,
                    fileLength: UInt64(opened.info.st_size),
                    sidecarState: sidecarState,
                    readSidecar: {
                        guard let sidecarPath,
                              let xmpOpened = Self.openLocalRegularFile(path: sidecarPath, canonicalRoot: canonicalRoot)
                        else { return nil }
                        defer { close(xmpOpened.fd) }
                        guard !FolderSyncFile.isDataless(flags: xmpOpened.info.st_flags),
                              xmpOpened.info.st_size > 0,
                              UInt64(xmpOpened.info.st_size) <= FolderPhotoMetadataConstants.maxSidecarBytes
                        else { return nil }
                        let xmpReader = FolderPhotoPOSIXSeekableReader(
                            fd: xmpOpened.fd,
                            fileLength: UInt64(xmpOpened.info.st_size)
                        )
                        return try? xmpReader.read(at: 0, length: Int(xmpOpened.info.st_size))
                    }
                )
            } ?? (.unavailable, 0)
        }
    }

    func preparePhotoPreview512(
        path: String,
        rootPath: String,
        bookmark: Data?,
        maxEdge: Int,
        maxBytes: UInt64,
        allowRemote: Bool,
        timeout: TimeInterval
    ) -> Result<FolderPhotoPreparedPayload, FolderPhotoPrepareFailure> {
        var downloaded = false
        switch self.statPhotoFile(path: path, rootPath: rootPath, bookmark: bookmark) {
        case .unmounted: return .failure(.unmounted)
        case .missing: return .failure(.missing)
        case .unavailable: return .failure(.unavailable)
        case .present(_, _, _, _, let isPlaceholder):
            if isPlaceholder {
                guard allowRemote else { return .failure(.cloudWaiting) }
                switch self.fetchFromCloud(path: path, rootPath: rootPath, bookmark: bookmark, timeout: timeout) {
                case .downloaded: downloaded = true
                case .alreadyLocal: downloaded = false
                case .failed: return .failure(.cloudWaiting)
                }
            }
        }
        let accessURL = Self.resolveAccessURL(path: rootPath, bookmark: bookmark)
        return FolderSyncFiles.withAccess(to: accessURL) {
            FolderSyncFiles.withoutMaterialization {
                let canonicalRoot = FolderSourceClassify.canonicalPath(accessURL.path)
                guard let resolved = FolderSourceClassify.realpathString(path),
                      resolved == canonicalRoot || resolved.hasPrefix(canonicalRoot + "/")
                else { return .failure(.unavailable) }
                guard let opened = Self.openLocalRegularFile(path: resolved, canonicalRoot: canonicalRoot) else {
                    return .failure(.unavailable)
                }
                defer { close(opened.fd) }
                if FolderSyncFile.isDataless(flags: opened.info.st_flags) { return .failure(.cloudWaiting) }

                let result = FolderPhotoPOSIXFileProcessor.preparePreview512(
                    fd: opened.fd,
                    resolvedPath: resolved,
                    beforeStat: opened.info,
                    maxEdge: maxEdge,
                    maxBytes: maxBytes,
                    downloadedFromCloud: downloaded
                )
                if case .failure(let err) = result, downloaded, err == .exceedsMaxBytes || err == .decodeFailed {
                    self.releaseCloudDownload(
                        path: path,
                        rootPath: rootPath,
                        bookmark: bookmark,
                        sizeBytes: Int64(max(0, opened.info.st_size)),
                        modifiedMs: Self.statModifiedMs(opened.info)
                    )
                }
                return result
            } ?? .failure(.unmounted)
        }
    }

    func readPhotoOriginal(
        path: String,
        rootPath: String,
        bookmark: Data?,
        maxBytes: UInt64,
        allowRemote: Bool,
        timeout: TimeInterval
    ) -> Result<FolderPhotoPreparedPayload, FolderPhotoPrepareFailure> {
        var downloaded = false
        switch self.statPhotoFile(path: path, rootPath: rootPath, bookmark: bookmark) {
        case .unmounted: return .failure(.unmounted)
        case .missing: return .failure(.missing)
        case .unavailable: return .failure(.unavailable)
        case .present(_, let sizeBytes, _, _, let isPlaceholder):
            if sizeBytes > maxBytes { return .failure(.exceedsMaxBytes) }
            if isPlaceholder {
                guard allowRemote else { return .failure(.cloudWaiting) }
                switch self.fetchFromCloud(path: path, rootPath: rootPath, bookmark: bookmark, timeout: timeout) {
                case .downloaded: downloaded = true
                case .alreadyLocal: downloaded = false
                case .failed: return .failure(.cloudWaiting)
                }
            }
        }
        let accessURL = Self.resolveAccessURL(path: rootPath, bookmark: bookmark)
        return FolderSyncFiles.withAccess(to: accessURL) {
            FolderSyncFiles.withoutMaterialization {
                let canonicalRoot = FolderSourceClassify.canonicalPath(accessURL.path)
                guard let resolved = FolderSourceClassify.realpathString(path),
                      resolved == canonicalRoot || resolved.hasPrefix(canonicalRoot + "/")
                else { return .failure(.unavailable) }
                guard let opened = Self.openLocalRegularFile(path: resolved, canonicalRoot: canonicalRoot) else {
                    return .failure(.unavailable)
                }
                defer { close(opened.fd) }
                if FolderSyncFile.isDataless(flags: opened.info.st_flags) { return .failure(.cloudWaiting) }
                let result = FolderPhotoPOSIXFileProcessor.readOriginal(
                    fd: opened.fd,
                    resolvedPath: resolved,
                    beforeStat: opened.info,
                    maxBytes: maxBytes,
                    downloadedFromCloud: downloaded
                )
                if case .failure(.exceedsMaxBytes) = result, downloaded {
                    self.releaseCloudDownload(
                        path: path,
                        rootPath: rootPath,
                        bookmark: bookmark,
                        sizeBytes: Int64(max(0, opened.info.st_size)),
                        modifiedMs: Self.statModifiedMs(opened.info)
                    )
                }
                return result
            } ?? .failure(.unmounted)
        }
    }

    func readMetadata(path: String, canonicalRoot: String, isImage: Bool) -> (isScreenshot: Bool, platform: FolderPlatformMetadata?) {
        FolderSyncFiles.withoutMaterialization {
            guard let opened = Self.openLocalRegularFile(path: path, canonicalRoot: canonicalRoot) else {
                return (false, nil)
            }
            defer { close(opened.fd) }
            // Spotlight accepts the volume's stable file-ID pathname. xattrs use the same opened file.
            let referencePath = "/.vol/\(opened.info.st_dev)/\(opened.info.st_ino)"
            var meta = FolderPlatformMetadata()
            var isScreenshot = false

            if let whereFroms = Self.readWhereFroms(opened.fd, referencePath: referencePath), !whereFroms.isEmpty {
                meta.whereFroms = whereFroms
                meta.originURL = whereFroms.first
                if whereFroms.count >= 2 {
                    meta.referrerURL = whereFroms[1]
                }
            }

            if let quarantine = Self.readQuarantine(opened.fd) {
                meta.quarantine = quarantine.raw
                meta.downloadedBy = quarantine.agent
            }

            if isImage && Self.isScreenCapture(opened.fd, referencePath: referencePath) {
                isScreenshot = true
                meta.sourceApp = Self.spotlightCreator(referencePath) ?? "Screenshot"
            }

            return (isScreenshot, meta.sanitized())
        } ?? (false, nil)
    }

    func canOpen(path: String, canonicalRoot: String) -> Bool {
        FolderSyncFiles.withoutMaterialization {
            guard let opened = Self.openLocalRegularFile(path: path, canonicalRoot: canonicalRoot) else { return false }
            close(opened.fd)
            return true
        } ?? false
    }

    func readAndHash(
        path: String,
        canonicalRoot: String,
        expectedDevice: UInt64?,
        expectedInode: UInt64?,
        maxInlineBytes: Int?
    ) -> FolderFileReadResult? {
        FolderSyncFiles.withoutMaterialization {
            guard let resolved = Self.openLocalRegularFile(path: path, canonicalRoot: canonicalRoot) else {
                return nil
            }
            let fd = resolved.fd
            let initialStat = resolved.info
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? file.close() }

            if let expectedDevice, UInt64(initialStat.st_dev) != expectedDevice { return nil }
            if let expectedInode, UInt64(initialStat.st_ino) != expectedInode { return nil }

            var hasher = SHA256()
            var totalBytes: Int64 = 0
            var inline = Data()
            let captureInline = maxInlineBytes != nil && Int64(initialStat.st_size) <= Int64(maxInlineBytes ?? 0)

            do {
                while let chunk = try file.read(upToCount: 1 << 20), !chunk.isEmpty {
                    totalBytes += Int64(chunk.count)
                    guard totalBytes <= initialStat.st_size else { return nil }
                    hasher.update(data: chunk)
                    if captureInline, let cap = maxInlineBytes, inline.count + chunk.count <= cap {
                        inline.append(chunk)
                    }
                }
                var finalStat = stat()
                guard fstat(fd, &finalStat) == 0,
                      finalStat.st_size == initialStat.st_size,
                      finalStat.st_mtimespec.tv_sec == initialStat.st_mtimespec.tv_sec,
                      finalStat.st_mtimespec.tv_nsec == initialStat.st_mtimespec.tv_nsec,
                      !FolderSyncFile.isDataless(flags: finalStat.st_flags) else {
                    return nil
                }
                let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
                return FolderFileReadResult(
                    sha256: hex,
                    sizeBytes: totalBytes,
                    inlineData: captureInline ? inline : nil
                )
            } catch {
                return nil
            }
        } ?? nil
    }

    func stageFile(
        sourcePath: String,
        canonicalRoot: String,
        destinationURL: URL,
        expectedSHA256: String?,
        imageConversion: FolderImageConversion,
        maxImagePixels: Int64,
        maxBytes: Int64
    ) -> FolderStagedFileResult {
        FolderSyncFiles.withoutMaterialization {
            // Check dataless before opening so we never hydrate.
            var preStat = stat()
            guard lstat(sourcePath, &preStat) == 0 else {
                return errno == ENOENT ? .missing : .unreadable
            }
            if FolderSyncFile.isDataless(flags: preStat.st_flags) {
                return .dataless
            }

            guard let opened = Self.openLocalRegularFile(path: sourcePath, canonicalRoot: canonicalRoot) else {
                return .unreadable
            }
            let fd = opened.fd
            let initialStat = opened.info
            let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? input.close() }

            let needsConversion = imageConversion != .none
            let maxRawBytes: Int64 = needsConversion ? max(maxBytes * 2, 100 * 1024 * 1024) : maxBytes
            if Int64(initialStat.st_size) > maxRawBytes {
                return .invalidContent
            }

            let rawDest: URL
            if needsConversion {
                rawDest = destinationURL.deletingLastPathComponent().appendingPathComponent("raw-\(UUID().uuidString)")
            } else {
                rawDest = destinationURL
            }
            defer {
                if needsConversion {
                    try? FileManager.default.removeItem(at: rawDest)
                }
            }

            guard FileManager.default.createFile(atPath: rawDest.path, contents: nil, attributes: [.posixPermissions: 0o600]),
                  let output = try? FileHandle(forWritingTo: rawDest) else {
                return .unreadable
            }
            defer { try? output.close() }

            var hasher = SHA256()
            var copied: Int64 = 0
            do {
                while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
                    copied += Int64(chunk.count)
                    if copied > maxRawBytes {
                        try? output.close()
                        try? FileManager.default.removeItem(at: rawDest)
                        return .invalidContent
                    }
                    hasher.update(data: chunk)
                    try output.write(contentsOf: chunk)
                }
                try output.close()
                var finalStat = stat()
                guard fstat(fd, &finalStat) == 0,
                      finalStat.st_size == initialStat.st_size,
                      finalStat.st_mtimespec.tv_sec == initialStat.st_mtimespec.tv_sec,
                      finalStat.st_mtimespec.tv_nsec == initialStat.st_mtimespec.tv_nsec,
                      !FolderSyncFile.isDataless(flags: finalStat.st_flags) else {
                    try? FileManager.default.removeItem(at: rawDest)
                    return .unreadable
                }
            } catch {
                try? FileManager.default.removeItem(at: rawDest)
                return .unreadable
            }

            let rawHex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            if let expectedSHA256, rawHex != expectedSHA256 {
                // Source file changed on disk since queueing; caller will re-scan.
                try? FileManager.default.removeItem(at: rawDest)
                return .unreadable
            }

            guard needsConversion else {
                let ext = (sourcePath as NSString).pathExtension.lowercased()
                return .ready(sha256: rawHex, sizeBytes: copied, finalExtension: ext.isEmpty ? "bin" : ext)
            }

            // Convert convertible image formats (HEIC, TIFF, GIF, BMP) via ImageIO:
            // screenshots -> lossless PNG, photos -> JPEG (preserving EXIF & orientation).
            let prepared: ScreenshotPrepareResult
            let fallbackExt: String
            switch imageConversion {
            case .png:
                prepared = ScreenshotPrepare.prepare(source: rawDest, destination: destinationURL, pdfScale: 2)
                fallbackExt = "png"
            case .jpeg:
                prepared = ScreenshotPrepare.prepareJPEG(
                    source: rawDest,
                    destination: destinationURL,
                    maxBytes: maxBytes,
                    maxPixels: maxImagePixels
                )
                fallbackExt = "jpg"
            case .none:
                let ext = (sourcePath as NSString).pathExtension.lowercased()
                return .ready(sha256: rawHex, sizeBytes: copied, finalExtension: ext.isEmpty ? "bin" : ext)
            }
            switch prepared {
            case .ready:
                guard let convertedData = try? Data(contentsOf: destinationURL, options: [.mappedIfSafe]) else {
                    return .unreadable
                }
                if Int64(convertedData.count) > maxBytes {
                    try? FileManager.default.removeItem(at: destinationURL)
                    return .invalidContent
                }
                if let pixels = ScreenshotBytes.pixelCount(data: convertedData), pixels > maxImagePixels {
                    try? FileManager.default.removeItem(at: destinationURL)
                    return .invalidContent
                }
                let actualExt: String
                switch ScreenshotBytes.kind(header: convertedData) {
                case .png: actualExt = "png"
                case .jpeg: actualExt = "jpg"
                case .webp: actualExt = "webp"
                default: actualExt = fallbackExt
                }
                let convertedHex = SHA256.hash(data: convertedData).map { String(format: "%02x", $0) }.joined()
                return .ready(sha256: convertedHex, sizeBytes: Int64(convertedData.count), finalExtension: actualExt)
            case .undecodable, .overLimit:
                return .invalidContent
            case .retry:
                return .unreadable
            }
        } ?? .unreadable
    }

    private static func openLocalRegularFile(path: String, canonicalRoot: String) -> (fd: Int32, info: stat)? {
        // Resolve every component (including intermediate directories) and ensure the final
        // target stays inside the chosen canonical folder root before opening with O_NOFOLLOW.
        guard let resolved = FolderSourceClassify.realpathString(path),
              resolved.hasPrefix(canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/") else {
            return nil
        }
        let fd = open(resolved, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0,
              info.st_mode & S_IFMT == S_IFREG,
              !FolderSyncFile.isDataless(flags: info.st_flags) else {
            close(fd)
            return nil
        }
        return (fd, info)
    }

    // MARK: - macOS xattr & Spotlight provenance parsing

    private static func readWhereFroms(_ fd: Int32, referencePath path: String) -> [String]? {
        if let data = readXattr(fd: fd, name: whereFromsAttribute),
           let parsed = parseWhereFromsPlist(data), !parsed.isEmpty {
            return parsed
        }
        guard let item = MDItemCreate(kCFAllocatorDefault, path as CFString),
              let values = MDItemCopyAttribute(item, kMDItemWhereFroms) as? [String] else {
            return nil
        }
        let cleaned = values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return cleaned.isEmpty ? nil : cleaned
    }

    static func parseWhereFromsPlist(_ data: Data) -> [String]? {
        guard let raw = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String] else {
            return nil
        }
        let cleaned = raw.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func readQuarantine(_ fd: Int32) -> (raw: String, agent: String?)? {
        guard let data = readXattr(fd: fd, name: quarantineAttribute),
              let raw = String(data: data, encoding: .utf8) else {
            return nil
        }
        return parseQuarantine(raw)
    }

    /// Parse `com.apple.quarantine` (`flags;hex_timestamp;agent_name;uuid`) into raw + downloaded_by agent.
    static func parseQuarantine(_ raw: String) -> (raw: String, agent: String?)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: ";", omittingEmptySubsequences: false)
        var agent: String?
        if parts.count >= 3 {
            let decoded = unescapeQuarantineField(String(parts[2]))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !decoded.isEmpty {
                agent = decoded
            }
        }
        return (trimmed, agent)
    }

    private static func unescapeQuarantineField(_ value: String) -> String {
        var result = ""
        var i = value.startIndex
        while i < value.endIndex {
            if value[i] == "\\",
               let next = value.index(i, offsetBy: 1, limitedBy: value.endIndex),
               next < value.endIndex,
               value[next] == "x",
               let hexEnd = value.index(i, offsetBy: 4, limitedBy: value.endIndex) {
                let hexStart = value.index(i, offsetBy: 2)
                if let byte = UInt8(value[hexStart..<hexEnd], radix: 16), byte >= 0x20, byte != 0x7F {
                    result.append(Character(UnicodeScalar(byte)))
                    i = hexEnd
                    continue
                }
            }
            result.append(value[i])
            i = value.index(after: i)
        }
        return result
    }

    private static func isScreenCapture(_ fd: Int32, referencePath path: String) -> Bool {
        if let data = readXattr(fd: fd, name: ScreenshotMac.screenCaptureAttribute),
           ScreenshotMac.plistBool(data) {
            return true
        }
        guard let item = MDItemCreate(kCFAllocatorDefault, path as CFString) else { return false }
        return (MDItemCopyAttribute(item, ScreenshotMac.isScreenCaptureName as CFString) as? Bool) == true
    }

    private static func spotlightCreator(_ path: String) -> String? {
        guard let item = MDItemCreate(kCFAllocatorDefault, path as CFString),
              let creator = MDItemCopyAttribute(item, kMDItemCreator) as? String else {
            return nil
        }
        let trimmed = creator.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func readXattr(fd: Int32, name: String) -> Data? {
        let size = fgetxattr(fd, name, nil, 0, 0, 0)
        guard size > 0, size < (1 << 20) else { return nil }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { buffer in
            fgetxattr(fd, name, buffer.baseAddress, size, 0, 0)
        }
        guard read == size else { return nil }
        return data
    }

    // MARK: - Optional bookmark helper

    static func makeBookmark(for url: URL) -> Data? {
        if let scoped = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            return scoped
        }
        return try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    static func resolveAccessURL(path: String, bookmark: Data?) -> URL {
        if let bookmark {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale) {
                return url
            }
            if let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale) {
                return url
            }
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }
}

/// Native macOS picker & System Settings launcher for folders.
enum FolderSourceMacUI {
    @MainActor
    static func chooseFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.title = FolderSourceCopy.chooseFolder
        panel.prompt = FolderSourceCopy.chooseFolder
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        guard panel.runModal() == .OK else { return nil }
        return panel.url?.standardizedFileURL
    }

    @MainActor
    static func openFilesSettings() {
        ScreenshotMac.openFilesSettings()
    }
}

/// Cancels a coordinated read that is still waiting when its watchdog timeout expires.
private final class FolderCoordinatorWatchdog: @unchecked Sendable {
    private let lock = NSLock()
    private let coordinator: NSFileCoordinator
    private var done = false

    init(_ coordinator: NSFileCoordinator) {
        self.coordinator = coordinator
    }

    func fire() {
        lock.withLock {
            if !done {
                coordinator.cancel()
            }
        }
    }

    func finish() {
        lock.withLock { done = true }
    }
}

/// Tracks macOS system conditions under which cloud downloads should wait:
/// system sleep / inactive console session, Low Power Mode, offline, and Low Data Mode / Personal Hotspot.
@MainActor
final class MacCloudDownloadPolicy {
    var onHoldReasonChanged: (@MainActor (FolderCloudHoldReason?) -> Void)?

    private var isSleeping = false
    private var isSessionActive = true
    private var isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
    private var networkKnown = false
    private var networkSatisfied = false
    private var networkMetered = false

    private var pathMonitor: NWPathMonitor?
    private let monitorQueue = DispatchQueue(label: "app.solstone.folders.cloud-network", qos: .utility)
    private var observers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private var started = false

    var holdReason: FolderCloudHoldReason? {
        if isSleeping || !isSessionActive { return .sleeping }
        if isLowPowerMode { return .lowPower }
        if !networkKnown || !networkSatisfied { return .offline }
        if networkMetered { return .meteredNetwork }
        return nil
    }

    func start() {
        guard !started else { return }
        started = true
        isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled

        let powerObs = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.updateState { $0.isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled }
            }
        }
        observers.append(powerObs)

        let ws = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.updateState { $0.isSleeping = true }
            }
        })
        workspaceObservers.append(ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.updateState { $0.isSleeping = false }
            }
        })
        workspaceObservers.append(ws.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.updateState { $0.isSessionActive = false }
            }
        })
        workspaceObservers.append(ws.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.updateState { $0.isSessionActive = true }
            }
        })

        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            let metered = path.isExpensive || path.isConstrained
            Task { @MainActor in
                self?.updateState { policy in
                    policy.networkKnown = true
                    policy.networkSatisfied = satisfied
                    policy.networkMetered = metered
                }
            }
        }
        monitor.start(queue: monitorQueue)
        pathMonitor = monitor
    }

    func stop() {
        started = false
        pathMonitor?.cancel()
        pathMonitor = nil
        for obs in observers {
            NotificationCenter.default.removeObserver(obs)
        }
        observers.removeAll()
        let ws = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers {
            ws.removeObserver(obs)
        }
        workspaceObservers.removeAll()
    }

    private func updateState(_ mutate: (MacCloudDownloadPolicy) -> Void) {
        let before = holdReason
        mutate(self)
        let after = holdReason
        if before != after {
            onHoldReasonChanged?(after)
        }
    }
}
