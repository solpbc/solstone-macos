// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import SolstonePhotosCore

/// macOS `FolderPhotoEdge` adapter over `FolderSystemReading`, reusing `FolderSyncFiles`
/// non-hydrating guards, `O_NOFOLLOW_ANY`, bounded `<= 256 KiB` header/sidecar reads, and
/// `FolderPhotoPreviewEncoder` with explicit `allowRemote` cloud-download gating.
struct FolderPhotoEdgeMac: FolderPhotoEdge, Sendable {
    private let reader: any FolderSystemReading
    private let rootPath: String
    private let bookmark: Data?
    private let counters: FolderPhotoIOCounters
    private let cloudDownloadTimeout: TimeInterval

    init(
        reader: any FolderSystemReading,
        rootPath: String,
        bookmark: Data?,
        counters: FolderPhotoIOCounters = FolderPhotoIOCounters(),
        cloudDownloadTimeout: TimeInterval = FolderSourceWireConstants.cloudDownloadTimeoutSeconds
    ) {
        self.reader = reader
        self.rootPath = rootPath
        self.bookmark = bookmark
        self.counters = counters
        self.cloudDownloadTimeout = cloudDownloadTimeout
    }

    private func fullPath(for relativePath: String) -> String {
        (self.rootPath as NSString).appendingPathComponent(relativePath)
    }

    func statPhoto(relativePath: String) -> FolderPhotoFileStat {
        self.reader.statPhotoFile(
            path: self.fullPath(for: relativePath),
            rootPath: self.rootPath,
            bookmark: self.bookmark
        )
    }

    func inspectMetadata(
        relativePath: String,
        sidecarPath: String?,
        sidecarState: PhotoSidecarPairingState,
        allowRemote: Bool
    ) -> FolderPhotoEdgeMetadataResult {
        _ = allowRemote
        switch self.statPhoto(relativePath: relativePath) {
        case .unmounted, .missing, .unavailable:
            return .unavailable
        case .present(_, _, _, _, let isPlaceholder):
            if isPlaceholder { return .cloudOnly }
        }
        let (outcome, bytesRead) = self.reader.inspectPhotoHeader(
            path: self.fullPath(for: relativePath),
            sidecarPath: sidecarPath.map { self.fullPath(for: $0) },
            sidecarState: sidecarState,
            rootPath: self.rootPath,
            bookmark: self.bookmark
        )
        if bytesRead > 0 {
            self.counters.recordHeaderRead(bytes: bytesRead)
        }
        return outcome
    }

    func preparePreview512(
        relativePath: String,
        maxEdge: Int,
        maxBytes: UInt64,
        allowRemote: Bool
    ) -> Result<FolderPhotoPreparedPayload, FolderPhotoPrepareFailure> {
        let result = self.reader.preparePhotoPreview512(
            path: self.fullPath(for: relativePath),
            rootPath: self.rootPath,
            bookmark: self.bookmark,
            maxEdge: maxEdge,
            maxBytes: maxBytes,
            allowRemote: allowRemote,
            timeout: self.cloudDownloadTimeout
        )
        if case .success = result {
            self.counters.recordFullRead()
        }
        return result
    }

    func readOriginalForUpload(
        relativePath: String,
        maxBytes: UInt64,
        allowRemote: Bool
    ) -> Result<FolderPhotoPreparedPayload, FolderPhotoPrepareFailure> {
        let result = self.reader.readPhotoOriginal(
            path: self.fullPath(for: relativePath),
            rootPath: self.rootPath,
            bookmark: self.bookmark,
            maxBytes: maxBytes,
            allowRemote: allowRemote,
            timeout: self.cloudDownloadTimeout
        )
        if case .success = result {
            self.counters.recordFullRead()
        }
        return result
    }
}
