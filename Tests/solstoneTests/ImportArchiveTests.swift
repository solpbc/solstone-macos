// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import Testing
@testable import solstone

struct ImportArchiveTests {
    private func sample(_ names: [String]) -> Data {
        var bytes = Data()
        var directory = Data()
        func u16(_ n: Int) -> Data {
            withUnsafeBytes(of: UInt16(n).littleEndian) { Data($0) }
        }
        func u32(_ n: Int) -> Data {
            withUnsafeBytes(of: UInt32(n).littleEndian) { Data($0) }
        }
        for name in names {
            let path = Data(name.utf8)
            let offset = bytes.count
            var header = u16(20)
            header.append(Data(repeating: 0, count: 8))
            header.append(u32(0x8cdc1683)) // CRC of "x"
            header.append(u32(1))
            header.append(u32(1))
            header.append(u16(path.count))
            header.append(u16(0))
            bytes.append(u32(0x04034b50))
            bytes.append(header)
            bytes.append(path)
            bytes.append(120)
            directory.append(u32(0x02014b50))
            directory.append(u16(20))
            directory.append(header)
            directory.append(Data(repeating: 0, count: 10))
            directory.append(u32(offset))
            directory.append(path)
        }
        let offset = bytes.count
        bytes.append(directory)
        bytes.append(u32(0x06054b50))
        bytes.append(u32(0))
        bytes.append(u16(names.count))
        bytes.append(u16(names.count))
        bytes.append(u32(directory.count))
        bytes.append(u32(offset))
        bytes.append(u16(0))
        return bytes
    }

    private func withFile(_ bytes: Data, body: (FileHandle, UInt64) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try bytes.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        try file.seek(toOffset: 5)
        try body(file, UInt64(bytes.count))
        #expect(try file.offset() == 5)
        #expect(try file.read(upToCount: 1)?.count == 1)
    }

    @Test func reportsOnlyCompleteListings() throws {
        let names = (0..<1200).map { "Takeout/Keep/\($0).json" } + ["Takeout/Google Photos/x.jpg"]
        let archive = sample(names)
        try withFile(archive) { file, length in
            let report = ImportArchive.inspect(file, length: length) { false }
            #expect(report.status == 0)
            #expect(report.flags == 65)
            #expect(report.keep_bytes == 1200)
            #expect(report.archive_bytes == length)
            var calls = 0
            let cancelled = ImportArchive.inspect(file, length: length) {
                calls += 1
                return calls > 5
            }
            #expect(cancelled.status == 2)
            #expect(cancelled.flags == 0)
            #expect(cancelled.keep_bytes == 0)
            let changed = ImportArchive.inspect(file, length: length + (1 << 32)) { false }
            #expect(changed.status == 3)
            #expect(changed.archive_bytes == 0)
        }
        try withFile(archive.dropLast()) { file, length in
            let report = ImportArchive.inspect(file, length: length) { false }
            #expect(report.status == 1)
            #expect(report.flags == 0)
        }
        try withFile(sample(["word/document.xml"])) { file, length in
            let report = ImportArchive.inspect(file, length: length) { false }
            #expect(report.status == 0)
            #expect(report.flags == 256)
        }
    }
}
