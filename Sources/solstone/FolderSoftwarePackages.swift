// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import ImportArchiveBridge
import os

enum FolderImmediateDirClass: Equatable, Sendable {
    case keep
    case silentCache
    case excludePackage
    case excludeEmptyPackage
}

struct FolderPackageHit: Equatable, Sendable {
    var relPath: String
    var silent: Bool
    var empty: Bool
}

enum FolderSoftwarePackageError: Error, Equatable, Sendable {
    case detectorFailed
}

/// Bridge to the vendored Rust software-package detector plus ASCII case-insensitive
/// segment-boundary path helpers shared across macOS folder walks, engine, and photo sync.
enum FolderSoftwarePackages {
    static let maxFFIInputBytes = 32 * 1024 * 1024

    static func isSilentCacheDirName(_ name: String) -> Bool {
        asciiLower(name) == "__pycache__"
    }

    static func classifyImmediateDir(
        dirName: String,
        childDirs: [String],
        childFiles: [String],
        siblingDirs: [String],
        siblingFiles: [String]
    ) throws -> FolderImmediateDirClass {
        var payload = Data()
        appendString(dirName, to: &payload)
        appendStringList(childDirs, to: &payload)
        appendStringList(childFiles, to: &payload)
        appendStringList(siblingDirs, to: &payload)
        appendStringList(siblingFiles, to: &payload)

        guard payload.count <= maxFFIInputBytes else {
            Logger.upload.error("Folder software-package classify input exceeded cap (\(payload.count) bytes)")
            throw FolderSoftwarePackageError.detectorFailed
        }

        let code = classifyRaw(payload)
        switch code {
        case 0: return .keep
        case 1: return .silentCache
        case 2: return .excludePackage
        case 3: return .excludeEmptyPackage
        default:
            Logger.upload.error("Folder software-package classifier failed (code \(code))")
            throw FolderSoftwarePackageError.detectorFailed
        }
    }

    static func detectTreePackages(
        filePaths: [String],
        emptyDirs: [String]
    ) throws -> [FolderPackageHit] {
        let totalCount = filePaths.count + emptyDirs.count
        guard let countU32 = UInt32(exactly: totalCount) else {
            Logger.upload.error("Folder software-package entry count overflow")
            throw FolderSoftwarePackageError.detectorFailed
        }
        var payload = Data()
        payload.reserveCapacity(4 + totalCount * 32)
        appendUInt32LE(countU32, to: &payload)
        for path in filePaths {
            payload.append(0)
            appendString(path, to: &payload)
        }
        for path in emptyDirs {
            payload.append(1)
            appendString(path, to: &payload)
        }

        guard payload.count <= maxFFIInputBytes else {
            Logger.upload.error("Folder software-package tree input exceeded cap (\(payload.count) bytes)")
            throw FolderSoftwarePackageError.detectorFailed
        }

        var outPtr: UnsafeMutablePointer<UInt8>?
        var outLen: Int = 0
        let ok = payload.withUnsafeBytes { raw -> Bool in
            let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self)
            return solstone_folder_detect_packages(ptr, payload.count, &outPtr, &outLen)
        }
        defer {
            if let outPtr {
                solstone_folder_free_bytes(outPtr, outLen)
            }
        }
        guard ok else {
            Logger.upload.error("Folder software-package tree detector failed")
            throw FolderSoftwarePackageError.detectorFailed
        }
        guard let outPtr, outLen >= 4 else {
            Logger.upload.error("Folder software-package tree detector returned truncated output")
            throw FolderSoftwarePackageError.detectorFailed
        }

        let buffer = UnsafeBufferPointer(start: outPtr, count: outLen)
        var offset = 0
        guard let hitCount = readUInt32LE(from: buffer, offset: &offset) else {
            Logger.upload.error("Folder software-package tree detector output header unreadable")
            throw FolderSoftwarePackageError.detectorFailed
        }
        var hits: [FolderPackageHit] = []
        hits.reserveCapacity(Int(hitCount))
        for _ in 0..<hitCount {
            guard offset < buffer.count else {
                Logger.upload.error("Folder software-package tree detector output truncated at kind")
                throw FolderSoftwarePackageError.detectorFailed
            }
            let kind = buffer[offset]
            offset += 1
            guard let path = readString(from: buffer, offset: &offset) else {
                Logger.upload.error("Folder software-package tree detector output truncated at path")
                throw FolderSoftwarePackageError.detectorFailed
            }
            switch kind {
            case 1:
                hits.append(FolderPackageHit(relPath: path, silent: true, empty: false))
            case 2:
                hits.append(FolderPackageHit(relPath: path, silent: false, empty: false))
            case 3:
                hits.append(FolderPackageHit(relPath: path, silent: false, empty: true))
            default:
                Logger.upload.error("Folder software-package tree detector returned unknown kind \(kind)")
                throw FolderSoftwarePackageError.detectorFailed
            }
        }
        guard offset == buffer.count else {
            Logger.upload.error("Folder software-package tree detector returned trailing bytes")
            throw FolderSoftwarePackageError.detectorFailed
        }
        return hits
    }

    static func classifyRaw(_ payload: Data) -> UInt8 {
        payload.withUnsafeBytes { raw in
            let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self)
            return solstone_folder_classify_dir(ptr, payload.count)
        }
    }

    static func detectRaw(_ payload: Data) -> Bool {
        var outPtr: UnsafeMutablePointer<UInt8>?
        var outLen: Int = 0
        let ok = payload.withUnsafeBytes { raw in
            let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self)
            return solstone_folder_detect_packages(ptr, payload.count, &outPtr, &outLen)
        }
        if let outPtr {
            solstone_folder_free_bytes(outPtr, outLen)
        }
        return ok
    }

    // MARK: - ASCII case-insensitive segment-boundary helpers

    static func asciiLower(_ s: String) -> String {
        var bytes = Array(s.utf8)
        for i in bytes.indices where bytes[i] >= 0x41 && bytes[i] <= 0x5A {
            bytes[i] &+= 0x20
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    @inline(__always)
    private static func asciiLowerByte(_ b: UInt8) -> UInt8 {
        (b >= 0x41 && b <= 0x5A) ? (b &+ 0x20) : b
    }

    /// Pure UTF-8 ASCII case-insensitive segment-boundary match, matching
    /// `software_packages.rs::path_in_prefix_ci` byte-for-byte with no grapheme
    /// or NFC/NFD index mixing. Empty prefix never matches.
    static func pathInPrefixCI(_ rel: String, prefix: String) -> Bool {
        let p = prefix.utf8
        guard !p.isEmpty else { return false }
        let r = rel.utf8
        guard r.count >= p.count else { return false }
        var ri = r.startIndex
        var pi = p.startIndex
        while pi < p.endIndex {
            if asciiLowerByte(r[ri]) != asciiLowerByte(p[pi]) { return false }
            ri = r.index(after: ri)
            pi = p.index(after: pi)
        }
        return ri == r.endIndex || r[ri] == 0x2F
    }

    static func pathUnderPrefixesCI<S: Sequence>(_ rel: String, prefixes: S) -> Bool where S.Element == String {
        prefixes.contains { pathInPrefixCI(rel, prefix: $0) }
    }

    static func prefixesOverlapCI(_ a: String, _ b: String) -> Bool {
        pathInPrefixCI(a, prefix: b) || pathInPrefixCI(b, prefix: a)
    }

    static func mergePackagePrefixesCI(_ prefixes: [String]) -> [String] {
        let nonEmpty = prefixes.filter { !$0.isEmpty }
        let ordered = nonEmpty.sorted { lhs, rhs in
            let la = asciiLower(lhs)
            let lb = asciiLower(rhs)
            if la != lb { return la < lb }
            return lhs < rhs
        }
        var kept: [String] = []
        for candidate in ordered {
            if kept.contains(where: { pathInPrefixCI(candidate, prefix: $0) }) {
                continue
            }
            kept.append(candidate)
        }
        return kept.sorted()
    }

    // MARK: - Binary framing

    private static func appendUInt32LE(_ value: UInt32, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendString(_ s: String, to data: inout Data) {
        let utf8 = Array(s.utf8)
        appendUInt32LE(UInt32(utf8.count), to: &data)
        data.append(contentsOf: utf8)
    }

    private static func appendStringList(_ list: [String], to data: inout Data) {
        appendUInt32LE(UInt32(list.count), to: &data)
        for item in list {
            appendString(item, to: &data)
        }
    }

    private static func readUInt32LE(from buffer: UnsafeBufferPointer<UInt8>, offset: inout Int) -> UInt32? {
        guard offset + 4 <= buffer.count else { return nil }
        let v = UInt32(buffer[offset])
            | (UInt32(buffer[offset + 1]) << 8)
            | (UInt32(buffer[offset + 2]) << 16)
            | (UInt32(buffer[offset + 3]) << 24)
        offset += 4
        return v
    }

    private static func readString(from buffer: UnsafeBufferPointer<UInt8>, offset: inout Int) -> String? {
        guard let len = readUInt32LE(from: buffer, offset: &offset) else { return nil }
        let count = Int(len)
        guard offset + count <= buffer.count else { return nil }
        let slice = UnsafeBufferPointer(rebasing: buffer[offset..<(offset + count)])
        offset += count
        return String(validating: slice, as: UTF8.self)
    }
}
