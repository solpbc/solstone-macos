// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation

/// Zero-dependency PKWARE STORED (method 0) ZIP writer with UTF-8 filenames and
/// IEEE 802.3 CRC-32. Streams entries straight to disk so large exports never
/// buffer the whole archive in memory.
final class AppleNotesZipWriter {
    enum WriterError: Error {
        case invalidPath(String)
        case archiveTooLarge
        case ioFailed(String)

        var logToken: String {
            switch self {
            case .invalidPath: return "invalid-path"
            case .archiveTooLarge: return "archive-too-large"
            case .ioFailed: return "io-failed"
            }
        }
    }

    /// Archive upload ceiling matching the journal's 2 GiB cap (`MAX_EXPORT_BYTES`),
    /// kept strictly below ZIP32's `0xFFFF_FFFF` sentinel.
    static let maxArchiveBytes: UInt64 = 2 * 1024 * 1024 * 1024
    /// Strict ZIP32 entry limit (`0xFFFF` is reserved as the ZIP64 sentinel).
    static let maxEntries: Int = Int(UInt16.max) - 1

    private struct CentralEntry {
        let name: Data
        let crc32: UInt32
        let size: UInt32
        let localHeaderOffset: UInt32
    }

    private static let crcTable: [UInt32] = (0..<256).map { index -> UInt32 in
        var c = UInt32(index)
        for _ in 0..<8 {
            c = (c & 1) != 0 ? (0xEDB8_8320 ^ (c >> 1)) : (c >> 1)
        }
        return c
    }

    private let handle: FileHandle
    private var offset: UInt64 = 0
    private var entries: [CentralEntry] = []
    private var finished = false

    init(url: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            try fm.removeItem(at: url)
        }
        guard fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw WriterError.ioFailed("unable to create archive at \(url.path)")
        }
        self.handle = try FileHandle(forWritingTo: url)
    }

    deinit {
        if !finished {
            try? handle.close()
        }
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            let idx = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = crcTable[idx] ^ (crc >> 8)
        }
        return ~crc
    }

    func addEntry(path: String, data: Data) throws {
        guard !finished else { throw WriterError.ioFailed("archive already finalized") }
        guard Self.isSafeRelativePath(path) else { throw WriterError.invalidPath(path) }
        let nameData = Data(path.utf8)
        guard entries.count < Self.maxEntries,
              nameData.count <= Int(UInt16.max),
              UInt64(data.count) < UInt64(UInt32.max),
              offset < UInt64(UInt32.max) else {
            throw WriterError.archiveTooLarge
        }

        let localOffset = UInt32(offset)
        let size = UInt32(data.count)
        let crc = Self.crc32(data)

        var header = Data(capacity: 30 + nameData.count)
        header.appendLE(UInt32(0x0403_4B50)) // Local file header signature
        header.appendLE(UInt16(20))          // Version needed to extract (2.0)
        header.appendLE(UInt16(0x0800))      // UTF-8 filename flag
        header.appendLE(UInt16(0))           // Compression method: STORED
        header.appendLE(UInt16(0))           // Mod time
        header.appendLE(UInt16(0))           // Mod date
        header.appendLE(crc)
        header.appendLE(size)
        header.appendLE(size)
        header.appendLE(UInt16(nameData.count))
        header.appendLE(UInt16(0))           // Extra field length
        header.append(nameData)

        let projected = offset + UInt64(header.count) + UInt64(data.count)
        guard projected < UInt64(UInt32.max), projected <= Self.maxArchiveBytes else {
            throw WriterError.archiveTooLarge
        }

        try writeAll(header)
        if !data.isEmpty {
            try writeAll(data)
        }
        entries.append(CentralEntry(name: nameData, crc32: crc, size: size, localHeaderOffset: localOffset))
    }

    func finish() throws {
        guard !finished else { return }
        defer {
            finished = true
            try? handle.close()
        }
        guard entries.count <= Self.maxEntries, offset < UInt64(UInt32.max) else {
            throw WriterError.archiveTooLarge
        }
        let centralStart = UInt32(offset)
        var centralBytes: UInt64 = 0

        for entry in entries {
            var cd = Data(capacity: 46 + entry.name.count)
            cd.appendLE(UInt32(0x0201_4B50)) // Central directory file header signature
            cd.appendLE(UInt16(20))          // Version made by
            cd.appendLE(UInt16(20))          // Version needed
            cd.appendLE(UInt16(0x0800))      // UTF-8 filename flag
            cd.appendLE(UInt16(0))           // Method: STORED
            cd.appendLE(UInt16(0))           // Mod time
            cd.appendLE(UInt16(0))           // Mod date
            cd.appendLE(entry.crc32)
            cd.appendLE(entry.size)
            cd.appendLE(entry.size)
            cd.appendLE(UInt16(entry.name.count))
            cd.appendLE(UInt16(0))           // Extra length
            cd.appendLE(UInt16(0))           // Comment length
            cd.appendLE(UInt16(0))           // Disk number start
            cd.appendLE(UInt16(0))           // Internal attrs
            cd.appendLE(UInt32(0))           // External attrs
            cd.appendLE(entry.localHeaderOffset)
            cd.append(entry.name)
            try writeAll(cd)
            centralBytes += UInt64(cd.count)
        }

        guard centralBytes < UInt64(UInt32.max),
              offset + 22 <= Self.maxArchiveBytes else {
            throw WriterError.archiveTooLarge
        }
        let count = UInt16(entries.count)
        var eocd = Data(capacity: 22)
        eocd.appendLE(UInt32(0x0605_4B50))   // End of central directory signature
        eocd.appendLE(UInt16(0))             // Disk number
        eocd.appendLE(UInt16(0))             // Disk with central directory
        eocd.appendLE(count)
        eocd.appendLE(count)
        eocd.appendLE(UInt32(centralBytes))
        eocd.appendLE(centralStart)
        eocd.appendLE(UInt16(0))             // Archive comment length
        try writeAll(eocd)
        try handle.synchronize()
    }

    private func writeAll(_ data: Data) throws {
        try handle.write(contentsOf: data)
        offset += UInt64(data.count)
    }

    private static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0") else {
            return false
        }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { segment in
            !segment.isEmpty && segment != "." && segment != ".."
        }
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    mutating func appendLE(_ value: UInt32) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }
}
