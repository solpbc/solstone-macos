// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import solstone

@Suite("Apple Journal import packager")
struct AppleJournalImportPackagerTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("solstone-aj-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeRealHEICBytes() throws -> Data {
        let width = 8
        let height = 8
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }
        ctx.setFillColor(red: 0.85, green: 0.45, blue: 0.15, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let cgImage = ctx.makeImage() else {
            throw CocoaError(.fileWriteUnknown)
        }
        let out = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(
            out as CFMutableData,
            UTType.heic.identifier as CFString,
            1,
            nil
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let props: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: "2026:12:01 21:49:16",
            ],
        ]
        CGImageDestinationAddImage(dst, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dst) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return out as Data
    }

    private func makeRealPNGBytes() throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: 4,
            height: 4,
            bitsPerComponent: 8,
            bytesPerRow: 16,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let cgImage = ctx.makeImage() else {
            throw CocoaError(.fileWriteUnknown)
        }
        let out = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(
            out as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(dst, cgImage, nil)
        guard CGImageDestinationFinalize(dst) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return out as Data
    }

    private func sampleEntryHTML() -> String {
        """
        <!DOCTYPE html>
        <html>
        <body>
        <div class="pageContainer">
          <div class="pageHeader">Tuesday, December 1, 2026</div>
          <div class="assetGrid">
            <div id="AUDIO-1" class="gridItem assetType_audio">
              <audio controls><source src="../Resources/VOICE-1.m4a" type="audio/mp4"></audio>
            </div>
            <div id="PHOTO-HEIC" class="gridItem assetType_photo">
              <img src="../Resources/IMG-HEIC.heic" />
            </div>
          </div>
          <div class="title">Solstone Export Probe</div>
          <div class='bodyText'>
            <p>First paragraph.</p>
            <div class="anchoredAttachment leading">
              <div id="PHOTO-DISGUISED" class="gridItem assetType_photo">
                <img src="../Resources/DISGUISED.jpeg" />
              </div>
            </div>
            <div class="anchoredAttachment trailing">
              <div id="PHOTO-PNG" class="gridItem assetType_photo">
                <img src="../Resources/REAL.png" />
              </div>
            </div>
          </div>
          <img class="photoBannerIcon" src="../Resources/photos_icon.heic" />
        </div>
        </body>
        </html>
        """
    }

    private func writeSampleExportDirectory(at root: URL, heic: Data, png: Data) throws -> URL {
        let exportDir = root.appendingPathComponent("AppleJournalEntries", isDirectory: true)
        let entriesDir = exportDir.appendingPathComponent("Entries", isDirectory: true)
        let resourcesDir = exportDir.appendingPathComponent("Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: entriesDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: resourcesDir, withIntermediateDirectories: true)

        try Data("<html><body><a href=\"Entries/2026-12-02_Probe.html\">Dec 1, 2026 — Probe</a></body></html>".utf8)
            .write(to: exportDir.appendingPathComponent("index.html"))
        try Data(sampleEntryHTML().utf8)
            .write(to: entriesDir.appendingPathComponent("2026-12-02_Probe.html"))
        // Authentic HEIC bytes disguised with `.jpeg` extension (matches macOS 27.2.1 Apple Journal).
        try heic.write(to: resourcesDir.appendingPathComponent("DISGUISED.jpeg"))
        try Data("{\"date\":817879756.8}".utf8)
            .write(to: resourcesDir.appendingPathComponent("DISGUISED.json"))
        // Explicit `.heic` extension.
        try heic.write(to: resourcesDir.appendingPathComponent("IMG-HEIC.heic"))
        try Data("{\"date\":817879760.0}".utf8)
            .write(to: resourcesDir.appendingPathComponent("IMG-HEIC.json"))
        // Native PNG image.
        try png.write(to: resourcesDir.appendingPathComponent("REAL.png"))
        // Voice recording + sidecar.
        try Data("dummy-m4a-payload".utf8)
            .write(to: resourcesDir.appendingPathComponent("VOICE-1.m4a"))
        try Data("{\"date\":817879810.0}".utf8)
            .write(to: resourcesDir.appendingPathComponent("VOICE-1.json"))
        // Apple UI chrome icon (must be excluded).
        try heic.write(to: resourcesDir.appendingPathComponent("photos_icon.heic"))
        return exportDir
    }

    @Test func packagesUnzippedFolderConvertingDisguisedAndExplicitHEICsToJPEG() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let heic = try makeRealHEICBytes()
        #expect(AppleJournalImportPackager.looksLikeHEIC(heic))
        let png = try makeRealPNGBytes()
        let exportDir = try writeSampleExportDirectory(at: tmp, heic: heic, png: png)

        #expect(AppleJournalImportPackager.looksLikeAppleJournalDirectory(exportDir))

        let outZip = tmp.appendingPathComponent("packaged.zip")
        let summary = try AppleJournalImportPackager.packageDirectory(
            exportDir,
            to: outZip,
            maxBytes: importMaxBytes,
            freeSpace: { importMinFreeBytes * 4 }
        )

        #expect(summary.entryCount == 1)
        #expect(summary.convertedHEICCount == 2)
        #expect(summary.copiedImageCount == 1)
        #expect(summary.audioCount == 1)
        #expect(summary.skippedMediaCount == 0)

        let reader = try BoundedZipReader(url: outZip)
        // Chrome icon must not be present.
        #expect(reader.record(namedCaseInsensitive: "AppleJournalEntries/Resources/photos_icon.heic") == nil)
        // Disguised HEIC-in-.jpeg keeps `.jpeg` name and now holds genuine JPEG bytes with EXIF!
        let disguisedRec = try #require(reader.record(namedCaseInsensitive: "AppleJournalEntries/Resources/DISGUISED.jpeg"))
        let disguisedBytes = try reader.readEntry(disguisedRec, maxBytes: 1024 * 1024)
        #expect(!AppleJournalImportPackager.looksLikeHEIC(disguisedBytes))
        #expect(AppleJournalImportPackager.looksLikeSupportedRasterImage(disguisedBytes))
        let jpegSrc = try #require(CGImageSourceCreateWithData(disguisedBytes as CFData, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(jpegSrc, 0, nil) as? [CFString: Any])
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
        #expect(exif?[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:12:01 21:49:16")

        // Explicit `.heic` converted to `.jpg` and rewritten in HTML.
        #expect(reader.record(namedCaseInsensitive: "AppleJournalEntries/Resources/IMG-HEIC.heic") == nil)
        let explicitRec = try #require(reader.record(namedCaseInsensitive: "AppleJournalEntries/Resources/IMG-HEIC.jpg"))
        let explicitBytes = try reader.readEntry(explicitRec, maxBytes: 1024 * 1024)
        #expect(AppleJournalImportPackager.looksLikeSupportedRasterImage(explicitBytes))

        let htmlRec = try #require(reader.record(namedCaseInsensitive: "AppleJournalEntries/Entries/2026-12-02_Probe.html"))
        let htmlText = String(decoding: try reader.readEntry(htmlRec, maxBytes: 1024 * 1024), as: UTF8.self)
        #expect(htmlText.contains("../Resources/IMG-HEIC.jpg"))
        #expect(!htmlText.contains("../Resources/IMG-HEIC.heic"))

        // PNG, m4a, and JSON sidecars preserved.
        #expect(reader.record(namedCaseInsensitive: "AppleJournalEntries/Resources/REAL.png") != nil)
        #expect(reader.record(namedCaseInsensitive: "AppleJournalEntries/Resources/VOICE-1.m4a") != nil)
        #expect(reader.record(namedCaseInsensitive: "AppleJournalEntries/Resources/VOICE-1.json") != nil)
        #expect(reader.record(namedCaseInsensitive: "AppleJournalEntries/Resources/DISGUISED.json") != nil)
        #expect(reader.record(namedCaseInsensitive: "AppleJournalEntries/index.html") != nil)
    }

    @Test func repackagesDeflatedZipArchiveFromIOSOrFinder() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let heic = try makeRealHEICBytes()
        let png = try makeRealPNGBytes()
        let exportDir = try writeSampleExportDirectory(at: tmp, heic: heic, png: png)

        // Create a real DEFLATE-compressed ZIP using `/usr/bin/zip` (matches Finder / iOS Files).
        let inputZip = tmp.appendingPathComponent("AppleJournalEntries.zip")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        proc.currentDirectoryURL = tmp
        proc.arguments = ["-r", "-q", inputZip.path, exportDir.lastPathComponent]
        try proc.run()
        proc.waitUntilExit()
        #expect(proc.terminationStatus == 0)

        #expect(AppleJournalImportPackager.looksLikeAppleJournalArchive(inputZip))

        let outZip = tmp.appendingPathComponent("repackaged.zip")
        let summary = try AppleJournalImportPackager.packageArchive(
            inputZip,
            to: outZip,
            maxBytes: importMaxBytes,
            freeSpace: { importMinFreeBytes * 4 }
        )
        #expect(summary.entryCount == 1)
        #expect(summary.convertedHEICCount == 2)
        #expect(summary.copiedImageCount == 1)
        #expect(summary.audioCount == 1)

        let reader = try BoundedZipReader(url: outZip)
        let disguisedRec = try #require(reader.record(namedCaseInsensitive: "AppleJournalEntries/Resources/DISGUISED.jpeg"))
        let disguisedBytes = try reader.readEntry(disguisedRec, maxBytes: 1024 * 1024)
        #expect(!AppleJournalImportPackager.looksLikeHEIC(disguisedBytes))
        #expect(AppleJournalImportPackager.looksLikeSupportedRasterImage(disguisedBytes))
    }

    @Test func rejectsUnrelatedDirectoriesSymlinksAndNonAppleJournalZips() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let randomDir = tmp.appendingPathComponent("random", isDirectory: true)
        try FileManager.default.createDirectory(at: randomDir, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: randomDir.appendingPathComponent("note.txt"))
        #expect(!AppleJournalImportPackager.looksLikeAppleJournalDirectory(randomDir))

        let heic = try makeRealHEICBytes()
        let png = try makeRealPNGBytes()
        let exportDir = try writeSampleExportDirectory(at: tmp, heic: heic, png: png)
        let symlink = tmp.appendingPathComponent("symlink-export")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: exportDir)
        #expect(!AppleJournalImportPackager.looksLikeAppleJournalDirectory(symlink))

        // Non-Apple-Journal ZIP passes untouched (not claimed).
        let otherZip = tmp.appendingPathComponent("other.zip")
        let writer = try AppleNotesZipWriter(url: otherZip)
        try writer.addEntry(path: "Entries/hello.html", data: Data("<html><body>plain</body></html>".utf8))
        try writer.finish()
        #expect(!AppleJournalImportPackager.looksLikeAppleJournalArchive(otherZip))
    }

    @Test func discoveryPackageCannotFallBackToTheRawArchive() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let original = tmp.appendingPathComponent("archive.zip")
        let writer = try AppleNotesZipWriter(url: original)
        try writer.addEntry(path: "AppleJournalEntries/Entries/note.html", data: Data("<html>unrecognized</html>".utf8))
        try writer.addEntry(path: "unrelated.txt", data: Data("private marker".utf8))
        try writer.finish()
        let store = ImportCustodyStore(root: tmp.appendingPathComponent("custody"))
        let length = Int64(try Data(contentsOf: original).count)
        func attempt(_ journal: Bool, _ count: Int64, _ free: Int64, _ permitted: Bool) throws -> ImportAddOutcome {
            let target = tmp.appendingPathComponent(UUID().uuidString + ".zip")
            let checked = DiscoveryIntake(file: try FileHandle(forReadingFrom: original), length: count,
                journalPackage: journal, current: { true }, move: { from, to in
                    guard permitted else { return false }
                    return rename(from.path, to.path) == 0
                })
            return importIntake([target], store: store, freeSpace: { free }, convertHEIC: importConvertHEICToJPEG,
                maxBytes: importMaxBytes, runningMarker: tmp.appendingPathComponent("running"), checked: checked).outcomes[0].outcome
        }
        let plenty = importMinFreeBytes * 4
        #expect(try attempt(true, length, plenty, true) == .refused(.unsupportedType))
        #expect(try attempt(false, length + 1, plenty, true) == .refused(.unreadable))
        #expect(try attempt(false, length, importMinFreeBytes, true) == .refused(.noSpace))
        #expect(try attempt(false, length, plenty, false) == .refused(.noSpace))
        guard case .added(let id) = try attempt(false, length, plenty, true) else {
            Issue.record("expected the checked whole-file choice to publish")
            return
        }
        let item = try #require(store.item(id))
        #expect(try Data(contentsOf: item.payloadURL) == Data(contentsOf: original))
    }

    @Test func importEngineAcceptsAppleJournalFolderAndStillRefusesOrdinaryFolders() async throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let heic = try makeRealHEICBytes()
        let png = try makeRealPNGBytes()
        let exportDir = try writeSampleExportDirectory(at: tmp, heic: heic, png: png)
        let ordinaryDir = tmp.appendingPathComponent("ordinary", isDirectory: true)
        try FileManager.default.createDirectory(at: ordinaryDir, withIntermediateDirectories: true)

        let custodyDir = tmp.appendingPathComponent("custody", isDirectory: true)
        let store = ImportCustodyStore(root: custodyDir)
        let marker = tmp.appendingPathComponent("running")
        let result = importIntake(
            [exportDir, ordinaryDir],
            store: store,
            freeSpace: { importMinFreeBytes * 4 },
            convertHEIC: importConvertHEICToJPEG,
            maxBytes: importMaxBytes,
            runningMarker: marker
        )

        #expect(result.outcomes.count == 2)
        if case .added(let id) = result.outcomes[0].outcome {
            let item = try #require(store.item(id))
            #expect(item.displayName == "AppleJournalEntries.zip")
            #expect(item.mime == "application/zip")
            let reader = try BoundedZipReader(url: item.payloadURL)
            let rec = try #require(reader.record(namedCaseInsensitive: "AppleJournalEntries/Resources/DISGUISED.jpeg"))
            let bytes = try reader.readEntry(rec, maxBytes: 1024 * 1024)
            #expect(AppleJournalImportPackager.looksLikeSupportedRasterImage(bytes))
        } else {
            Issue.record("expected Apple Journal folder to be accepted, got \(result.outcomes[0].outcome)")
        }
        #expect(result.outcomes[1].outcome == .refused(.unsupportedType))
    }

    @Test func handlesUnicodeAltAttributesNameCollisionsAndRejectsCorruptZipCRC() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let heic = try makeRealHEICBytes()
        let png = try makeRealPNGBytes()
        let exportRoot = tmp.appendingPathComponent("AppleJournalEntries", isDirectory: true)
        let entriesDir = exportRoot.appendingPathComponent("Entries", isDirectory: true)
        let resourcesDir = exportRoot.appendingPathComponent("Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: entriesDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: resourcesDir, withIntermediateDirectories: true)

        // Both IMG.heic AND IMG.jpg exist, plus alt contains İstanbul (UTF-8 length shift on lowercase) and fake src=.
        try heic.write(to: resourcesDir.appendingPathComponent("IMG.heic"))
        try png.write(to: resourcesDir.appendingPathComponent("IMG.jpg"))
        let html = """
        <!DOCTYPE html>
        <html><body>
        <div class="pageContainer">
          <div class="pageHeader">Tuesday, December 1, 2026</div>
          <script>const fake = '<img src="../Resources/NONEXISTENT.heic">';</script>
          <div class="assetGrid">
            <div class="gridItem assetType_photo">
              <img alt="İstanbul trip src=bogus" src="../Resources/IMG.heic" />
              <img src="../Resources/IMG.jpg" />
            </div>
          </div>
          <div class="bodyText"><p>Collision and unicode attribute test.</p></div>
        </div>
        </body></html>
        """
        try Data(html.utf8).write(to: entriesDir.appendingPathComponent("2026-12-01_Edge.html"))

        let outZip = tmp.appendingPathComponent("edge.zip")
        let summary = try AppleJournalImportPackager.packageDirectory(
            exportRoot,
            to: outZip,
            maxBytes: importMaxBytes,
            freeSpace: { importMinFreeBytes * 4 }
        )
        #expect(summary.entryCount == 1)
        #expect(summary.convertedHEICCount == 1)
        #expect(summary.copiedImageCount == 1)
        #expect(summary.skippedMediaCount == 0)

        let reader = try BoundedZipReader(url: outZip)
        let names = reader.entries.map(\.name)
        #expect(Set(names).count == names.count, "packaged ZIP must never contain duplicate entry names")
        #expect(reader.record(namedCaseInsensitive: "AppleJournalEntries/Resources/IMG_converted.jpg") != nil)
        #expect(reader.record(namedCaseInsensitive: "AppleJournalEntries/Resources/IMG.jpg") != nil)
        let entryRec = try #require(reader.record(namedCaseInsensitive: "AppleJournalEntries/Entries/2026-12-01_Edge.html"))
        let entryHTML = String(decoding: try reader.readEntry(entryRec, maxBytes: 1024 * 1024), as: UTF8.self)
        #expect(entryHTML.contains("../Resources/IMG_converted.jpg"))
        #expect(entryHTML.contains("../Resources/IMG.jpg"))

        // Corrupt a byte inside the stored HTML payload and confirm BoundedZipReader rejects CRC mismatch.
        var corruptData = try Data(contentsOf: outZip)
        if let range = corruptData.range(of: Data("Collision and unicode".utf8)) {
            corruptData[range.lowerBound] ^= 0xFF
            let corruptZip = tmp.appendingPathComponent("corrupt.zip")
            try corruptData.write(to: corruptZip)
            let corruptReader = try BoundedZipReader(url: corruptZip)
            let corruptEntry = try #require(corruptReader.record(namedCaseInsensitive: "AppleJournalEntries/Entries/2026-12-01_Edge.html"))
            #expect(throws: BoundedZipReader.ReaderError.invalidArchive) {
                _ = try corruptReader.readEntry(corruptEntry, maxBytes: 1024 * 1024)
            }
        } else {
            Issue.record("expected stored HTML marker in output zip")
        }
    }
}
