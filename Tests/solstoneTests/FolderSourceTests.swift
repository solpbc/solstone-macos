// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import ImageIO
import Observation
import os
import SolstonePhotosCore
import Testing
import UniformTypeIdentifiers
@testable import solstone

@Suite("Folder source")
struct FolderSourceTests {

    // MARK: - Helpers

    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("solstone-folder-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func writeFile(_ url: URL, text: String, modified: Date? = nil) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        if let modified {
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        }
    }

    private func writeFile(_ url: URL, data: Data, modified: Date? = nil) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        if let modified {
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        }
    }

    private func makeSummary(
        id: String,
        name: String? = nil,
        mode: FolderMode = .on,
        state: DeckStateWord = .on,
        attention: FolderAttention? = nil
    ) -> FolderSummary {
        FolderSummary(
            id: id,
            name: name ?? id,
            path: "/tmp/\(id)",
            displayPath: id,
            mode: mode,
            state: state,
            attention: attention,
            kinds: .allOn,
            facet: nil,
            span: .last30Days,
            returning: false,
            widening: false,
            overlap: nil,
            preview: FolderPreviewSummary(),
            backfillDone: 0,
            backfillTotal: nil,
            waiting: 0,
            deliveredTotal: 0,
            lastAddedAt: nil,
            lastCheckedAt: nil,
            cantRead: 0,
            fallbackToDetails: 0,
            pausedByMac: false
        )
    }

    // MARK: - Classification, partials, junk, symlinks

    @Test func classifyMatchesRulesetV8AndSizeFallbacks() {
        let supported = FolderSupportedList.defaults
        let allOn = FolderKinds.allOn

        // Short markdown note
        let shortNote = Data("# Todo\n\n- check build\n- ship release\n".utf8)
        #expect(FolderSourceClassify.classifyFile(extension: "md", sizeBytes: Int64(shortNote.count), isScreenshot: false, noteBytes: shortNote, kinds: allOn, supported: supported) == (.notes, .content))

        // Structured prose (>= 1,500 words, >= 2 heading levels, >= 70% prose) promotes to document
        var structured = "# Chapter One\n\n## Section A\n\n"
        structured += Array(repeating: "prose", count: 1_550).joined(separator: " ")
        let structuredData = Data(structured.utf8)
        #expect(FolderSourceClassify.classifyFile(extension: "md", sizeBytes: Int64(structuredData.count), isScreenshot: false, noteBytes: structuredData, kinds: allOn, supported: supported) == (.documents, .content))

        // PDF -> document, VTT -> transcript, screenshot vs photo
        #expect(FolderSourceClassify.classifyFile(extension: "pdf", sizeBytes: 120_000, isScreenshot: false, noteBytes: nil, kinds: allOn, supported: supported) == (.documents, .content))
        #expect(FolderSourceClassify.classifyFile(extension: "vtt", sizeBytes: 4_000, isScreenshot: false, noteBytes: nil, kinds: allOn, supported: supported) == (.transcripts, .content))
        #expect(FolderSourceClassify.classifyFile(extension: "png", sizeBytes: 50_000, isScreenshot: true, noteBytes: nil, kinds: allOn, supported: supported) == (.screenshots, .content))
        #expect(FolderSourceClassify.classifyFile(extension: "png", sizeBytes: 50_000, isScreenshot: false, noteBytes: nil, kinds: allOn, supported: supported) == (.photos, .content))
        #expect(FolderSourceClassify.classifyFile(extension: "heic", sizeBytes: 50_000, isScreenshot: false, noteBytes: nil, kinds: allOn, supported: supported) == (.photos, .content))

        // Unsupported types (.docx, .dmg, .mp4) -> metadata-only when `other` is on, ignored when off
        #expect(FolderSourceClassify.classifyFile(extension: "docx", sizeBytes: 40_000, isScreenshot: false, noteBytes: nil, kinds: allOn, supported: supported) == (.other, .metadataOnly))
        #expect(FolderSourceClassify.classifyFile(extension: "dmg", sizeBytes: 12_000_000, isScreenshot: false, noteBytes: nil, kinds: allOn, supported: supported) == (.other, .metadataOnly))
        var noOther = allOn
        noOther.other = false
        #expect(FolderSourceClassify.classifyFile(extension: "docx", sizeBytes: 40_000, isScreenshot: false, noteBytes: nil, kinds: noOther, supported: supported) == (.other, .ignore))

        // Over 64 MiB falls back to metadata-only when `other` is on
        #expect(FolderSourceClassify.classifyFile(extension: "pdf", sizeBytes: supported.maxContentBytes + 1, isScreenshot: false, noteBytes: nil, kinds: noOther, supported: supported) == (.documents, .metadataOnly))

        // Disabling documents with `other` on sends PDFs as metadata-only; disabling both ignores them
        var noDocs = allOn
        noDocs.documents = false
        #expect(FolderSourceClassify.classifyFile(extension: "pdf", sizeBytes: 20_000, isScreenshot: false, noteBytes: nil, kinds: noDocs, supported: supported) == (.documents, .metadataOnly))
        noDocs.other = false
        #expect(FolderSourceClassify.classifyFile(extension: "pdf", sizeBytes: 20_000, isScreenshot: false, noteBytes: nil, kinds: noDocs, supported: supported) == (.documents, .ignore))

        // Binary NUL bytes in a .txt file fall back to `.other`
        #expect(FolderSourceClassify.classifyTextFile(Data([0x61, 0x00, 0x62]), supported: supported) == .other)
    }

    @Test func partialDownloadsJunkAndSymlinkConfinementWork() throws {
        #expect(FolderSourceClassify.isPartialDownload("archive.zip.crdownload"))
        #expect(FolderSourceClassify.isPartialDownload("Installer.dmg.download"))
        #expect(FolderSourceClassify.isPartialDownload("file.part"))
        #expect(FolderSourceClassify.isPartialDownload("draft.tmp"))
        #expect(!FolderSourceClassify.isPartialDownload("report.pdf"))

        #expect(FolderSourceClassify.isJunkEntry(".DS_Store"))
        #expect(FolderSourceClassify.isJunkEntry("~$budget.xlsx"))
        #expect(FolderSourceClassify.isJunkEntry("notes.md~"))
        #expect(FolderSourceClassify.isJunkEntry(".hidden"))
        #expect(!FolderSourceClassify.isJunkEntry("notes.md"))

        #expect(FolderSourceClassify.isValidRelativePath("sub/plan.md"))
        #expect(!FolderSourceClassify.isValidRelativePath("/abs/plan.md"))
        #expect(!FolderSourceClassify.isValidRelativePath("../escape.md"))
        #expect(!FolderSourceClassify.isValidRelativePath("bad\\path.md"))
        #expect(!FolderSourceClassify.isValidRelativePath("ctrl\u{0007}.md"))

        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("chosen", isDirectory: true)
        let inside = root.appendingPathComponent("ok.txt")
        let outside = base.appendingPathComponent("secret.txt")
        try writeFile(inside, text: "ok")
        try writeFile(outside, text: "secret")
        let inLink = root.appendingPathComponent("local-link.txt")
        let escLink = root.appendingPathComponent("escape-link.txt")
        try FileManager.default.createSymbolicLink(at: inLink, withDestinationURL: inside)
        try FileManager.default.createSymbolicLink(at: escLink, withDestinationURL: outside)

        let canonRoot = FolderSourceClassify.canonicalPath(root.path)
        #expect(FolderSourceClassify.symlinkStaysInside(canonicalRoot: canonRoot, entryPath: inLink.path))
        #expect(!FolderSourceClassify.symlinkStaysInside(canonicalRoot: canonRoot, entryPath: escLink.path))
    }

    @Test func overlapLinesAreChosenByTargetAndCarryItsName() {
        func info(_ kind: FolderOverlapInfo.TargetKind) -> FolderOverlapInfo {
            FolderOverlapInfo(targetKind: kind, targetName: "field notes", targetFolderID: nil)
        }
        #expect(FolderSourceCopy.overlapHeading(info(.folder)) == MacStrings.macos_folders_overlapheading_folder("field notes"))
        #expect(FolderSourceCopy.overlapHeading(info(.obsidian)) == MacStrings.macos_folders_overlapheading_obsidian("field notes"))
        #expect(FolderSourceCopy.overlapHeading(info(.screenshots)) == MacStrings.macos_folders_overlapheading_screenshots("field notes"))
        #expect(FolderSourceCopy.overlapFact(info(.folder)) == MacStrings.macos_folders_overlapfact_folder("field notes"))
        #expect(FolderSourceCopy.overlapFact(info(.obsidian)) == MacStrings.macos_folders_overlapfact_obsidian("field notes"))
        #expect(FolderSourceCopy.overlapFact(info(.screenshots)) == MacStrings.macos_folders_overlapfact_screenshots("field notes"))
    }

    @Test func overlapDetectsExactDuplicateObsidianScreenshotsAndParentChild() throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let vault = base.appendingPathComponent("Vault", isDirectory: true)
        let subVault = vault.appendingPathComponent("notes", isDirectory: true)
        let shots = base.appendingPathComponent("Pictures/Screenshots", isDirectory: true)
        let dl = base.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: subVault, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dl, withIntermediateDirectories: true)

        let obsOverlap = FolderSourceClassify.detectOverlap(
            candidatePath: subVault.path,
            obsidian: (path: vault.path, name: "field notes"),
            screenshots: nil,
            existingFolders: []
        )
        #expect(obsOverlap == .overlap(FolderOverlapInfo(targetKind: .obsidian, targetName: "field notes", targetFolderID: nil)))

        let shotOverlap = FolderSourceClassify.detectOverlap(
            candidatePath: base.appendingPathComponent("Pictures").path,
            obsidian: nil,
            screenshots: (path: shots.path, name: "Screenshots"),
            existingFolders: []
        )
        #expect(shotOverlap == .overlap(FolderOverlapInfo(targetKind: .screenshots, targetName: "Screenshots", targetFolderID: nil)))

        let exact = FolderSourceClassify.detectOverlap(
            candidatePath: dl.path,
            obsidian: nil,
            screenshots: nil,
            existingFolders: [(id: "downloads-1234abcd", path: dl.path, name: "Downloads")]
        )
        #expect(exact == .alreadyAdded(id: "downloads-1234abcd", name: "Downloads"))

        // Folder ID matches wire regex ^[a-z0-9][a-z0-9_-]{0,63}$
        let id = FolderSourceClassify.makeFolderID(name: "My Work Notes!", canonicalPath: dl.path)
        #expect(id.range(of: #"^[a-z0-9][a-z0-9_-]{0,63}$"#, options: .regularExpression) != nil)
    }

    // MARK: - macOS metadata & wire contract

    @Test func macOSWhereFromsAndQuarantineMetadataParseCleanly() throws {
        let whereFroms = ["https://releases.example.com/app.dmg", "https://releases.example.com/downloads"]
        let plist = try PropertyListSerialization.data(fromPropertyList: whereFroms, format: .binary, options: 0)
        let parsedWF = FolderSourceMacReader.parseWhereFromsPlist(plist)
        #expect(parsedWF == whereFroms)

        let q = FolderSourceMacReader.parseQuarantine("0083;6928abcd;Google\\x20Chrome;11112222-3333-4444-5555-666677778888")
        #expect(q?.agent == "Google Chrome")
        #expect(q?.raw.hasPrefix("0083;") == true)

        // End-to-end real file xattr read on disk
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("installer.dmg")
        try writeFile(file, data: Data("dmg-bytes".utf8))
        let wfSet = plist.withUnsafeBytes { buf in
            setxattr(file.path, FolderSourceMacReader.whereFromsAttribute, buf.baseAddress, plist.count, 0, 0)
        }
        let qBytes = Data("0083;6928abcd;Safari;AAAA-BBBB".utf8)
        let qSet = qBytes.withUnsafeBytes { buf in
            setxattr(file.path, FolderSourceMacReader.quarantineAttribute, buf.baseAddress, qBytes.count, 0, 0)
        }
        #expect(wfSet == 0 && qSet == 0)

        let reader = FolderSourceMacReader()
        let (isShot, meta) = reader.readMetadata(path: file.path, canonicalRoot: FolderSourceClassify.canonicalPath(dir.path), isImage: false)
        #expect(!isShot)
        #expect(meta?.originURL == "https://releases.example.com/app.dmg")
        #expect(meta?.referrerURL == "https://releases.example.com/downloads")
        #expect(meta?.downloadedBy == "Safari")
        #expect(meta?.whereFroms == whereFroms)

        // Screenshot xattr sets isScreenshot + sourceApp
        let shotFile = dir.appendingPathComponent("shot.png")
        try writeFile(shotFile, data: Data([0x89, 0x50, 0x4E, 0x47]))
        let boolPlist = try PropertyListSerialization.data(fromPropertyList: true, format: .binary, options: 0)
        _ = boolPlist.withUnsafeBytes { buf in
            setxattr(shotFile.path, ScreenshotMac.screenCaptureAttribute, buf.baseAddress, boolPlist.count, 0, 0)
        }
        let (shotFlag, shotMeta) = reader.readMetadata(path: shotFile.path, canonicalRoot: FolderSourceClassify.canonicalPath(dir.path), isImage: true)
        #expect(shotFlag)
        #expect(shotMeta?.sourceApp != nil)
    }

    @Test func wireEncodingAndAnswersTableConformToContract() throws {
        let added = FolderActivityWireLine(
            event: "added",
            path: "notes/plan.md",
            previousPath: "should-be-omitted.md",
            at: "2026-11-27T14:06:10-07:00",
            observedAt: "2026-11-27T14:06:12-07:00",
            fileType: "md",
            size: 120,
            createdAt: "2026-11-27T14:06:09-07:00",
            modifiedAt: "2026-11-27T14:06:10-07:00",
            contentHash: String(repeating: "a", count: 64),
            part: "c_01.md",
            kindHint: "notes",
            platform: nil
        )
        let renamed = FolderActivityWireLine(
            event: "renamed",
            path: "notes/final.md",
            previousPath: "notes/plan.md",
            at: "2026-11-27T14:07:00-07:00",
            observedAt: "2026-11-27T14:07:02-07:00",
            fileType: "md",
            size: 120,
            createdAt: nil,
            modifiedAt: nil,
            contentHash: nil,
            part: nil,
            kindHint: nil,
            platform: nil
        )
        let removed = FolderActivityWireLine(
            event: "removed",
            path: "notes/old.md",
            previousPath: "bad.md",
            at: "2026-11-27T14:08:00-07:00",
            observedAt: "2026-11-27T14:08:02-07:00",
            fileType: "md",
            size: 10,
            createdAt: nil,
            modifiedAt: nil,
            contentHash: String(repeating: "b", count: 64),
            part: "c_02.md",
            kindHint: nil,
            platform: nil
        )

        let (filename, bytes) = try FolderSourceWire.encodeActivityJSONL([added, renamed, removed])
        let expectedHex = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        #expect(filename == "folder_\(expectedHex).jsonl")
        #expect(bytes.last == 0x0A)

        let text = try #require(String(data: bytes, encoding: .utf8))
        let lines = text.split(separator: "\n")
        #expect(lines.count == 3)
        // `previous_path` omitted on added/removed, present on renamed
        #expect(!lines[0].contains("previous_path"))
        #expect(lines[1].contains("\"previous_path\":\"notes/plan.md\""))
        // `part` and `content_hash` forbidden on removed
        #expect(!lines[2].contains("\"part\""))
        #expect(!lines[2].contains("\"content_hash\""))
        #expect(!lines[2].contains("previous_path"))

        // Answers table
        #expect(FolderSourceWire.classifyAnswer(statusCode: 200, body: Data(#"{"status":"ok"}"#.utf8)) == .delivered())
        #expect(FolderSourceWire.classifyAnswer(statusCode: 200, body: Data(#"{"status":"duplicate"}"#.utf8)) == .delivered())
        #expect(FolderSourceWire.classifyAnswer(
            statusCode: 200,
            body: Data(#"{"status":"ok","refused_files":[{"path":"bad.pdf","part":"c_01.pdf","reason_code":"folder_file_invalid"}]}"#.utf8)
        ) == .deliveredWithRefused(serverRefused: ["bad.pdf"]))
        #expect(FolderSourceWire.classifyAnswer(
            statusCode: 400,
            body: Data(#"{"reason_code":"folder_file_invalid","refused_files":[{"path":"bad.pdf"}]}"#.utf8)
        ) == .allFilesRefused(["bad.pdf"]))
        #expect(FolderSourceWire.classifyAnswer(statusCode: 400, body: Data(#"{"reason_code":"folder_ahead"}"#.utf8)) == .ahead)
        #expect(FolderSourceWire.classifyAnswer(statusCode: 400, body: Data(#"{"reason_code":"folder_invalid"}"#.utf8)) == .invalid)
        #expect(FolderSourceWire.classifyAnswer(statusCode: 503, body: Data(#"{"reason_code":"journal_read_failed"}"#.utf8)) == .retry)

        // `/supported` parser honors dynamic document extensions without hardcoding
        let supportedJSON = Data(#"""
        {
          "version": 1,
          "ruleset_version": 9,
          "window_seconds": 300,
          "max_file_bytes": 67108864,
          "max_note_bytes": 4194304,
          "max_image_pixels": 67108864,
          "document_revision_cooldown_seconds": 1800,
          "kinds": {
            "notes": {"extensions": ["md", "txt"]},
            "documents": {"extensions": ["pdf", "docx", "md"], "thresholds": {"structured_prose_min_words": 1200, "structured_prose_min_heading_levels": 2, "long_prose_min_words": 4000}},
            "transcripts": {"extensions": ["vtt", "srt", "json"]},
            "screenshots": {"extensions": ["png", "webp"], "convert_to_png_on_device": ["heic"]},
            "photos": {"extensions": ["png", "jpg"], "convert_to_png_on_device": ["tiff"]}
          }
        }
        """#.utf8)
        let parsed = try #require(FolderSourceWire.parseSupportedList(supportedJSON))
        #expect(parsed.rulesetVersion == 9)
        #expect(parsed.documentRevisionCooldownMs == 1_800_000)
        #expect(parsed.documentExtensions.contains("docx"))
        #expect(!parsed.documentExtensions.contains("md"))
        #expect(parsed.transcriptExtensions == ["vtt", "srt", "json"])
        let border = String(repeating: "=", count: 62)
        let examples: [(String, String)] = [
            ("log", "--- Log opened Tue Sep 3 00:00:00 2024\n00:00 -!- lio has joined\n00:01 <@lio> Ready.\n00:01 < val> Over here.\n00:02 <@lio> Coming."),
            ("txt", "\(border)\nGuild: Potters\nChannel: firing\n\(border)\n[4/7/2025 10:02 AM] lio\nReady.\n[4/7/2025 10:03 AM] val\nComing.\n\(border)\nExported 2 message(s)\n\(border)"),
            ("txt", "Unknown Speaker  0:04\nThe wind is picking up.\nUnknown Speaker  2:13\nThe smaller boats have tied up.\nTranscribed by https://otter.ai"),
            ("txt", "\u{200e}[17/08/2025, 09:01:01] Pia: Where is the shelf?\n[17/08/2025, 09:01:03] Ivo: Around the corner."),
            ("txt", "8/17/25, 9:01 AM - Pia: Where is it?\n8/17/25, 9:02\u{202f}AM - Ivo: At the shop."),
            ("json", #"{"language":"en","text":"hi","segments":[{"start":0,"end":1,"text":"hi"}]}"#),
            ("json", #"{"text":"hi","segments":[{"speaker":"A","start":0,"end":2,"text":"hi"}]}"#),
            ("json", #"{"version":"1.0","segments":[{"startTime":0,"endTime":1,"body":"hi"}]}"#),
            ("json", #"[{"type":"message","ts":"1730000000.000123","user":"A","text":"hi"}]"#),
            ("json", #"{"type":"personal_chat","messages":[{"type":"message","from_id":"user1","date_unixtime":"1730000000","text":"hi"}]}"#),
            ("tsv", "start\tend\ttext\n0\t120\tReady."),
            ("csv", "Speaker,Start Time,End Time,Sentence\nA,00:01,00:03,\"Hello, there\""),
            ("html", #"<div class="page_body chat_page"><div class="history"><div class="message default"><div class="text">Hi</div></div></div></div>"#),
            ("md", "**User:** Hello\n**Assistant:** Here I am."),
            ("txt", "10:07:10 From Ivo : Hold it.\n10:07:12 From Pia to Everyone : Holding.")
        ]
        for (ext, item) in examples {
            #expect(FolderTranscriptLayout.detectedKind(ext, data: Data(item.utf8)) == .transcripts)
        }
        for (ext, item) in [("json", #"{"type":"personal_chat","messages":[{"type":"message","date_unixtime":"1730000000","text":"hi"}]}"#),
                            ("json", #"{"rows":[{"text":"hi"}]}"#), ("csv", "name,items\nA,2"),
                            ("tsv", "start\tend\ttext\nabc\t123\tbroken"), ("html", "<p>message history text</p>"),
                            ("txt", "Unknown Speaker  0:04\nWind.\nUnknown Speaker  2:13\nBoats."),
                            ("txt", "I meant to find this later.\nTranscribed by https://otter.ai"),
                            ("txt", "Guild: Potters\nChannel: firing\n[4/7/2025 10:02 AM] lio\nReady."),
                            ("log", "Kiln maintenance notes\n00:01 <@lio> Ready.\n00:02 < val> Over here.\n00:03 <@lio> Coming."),
                            ("txt", "Groceries:\nBread\nMilk")] {
            #expect(FolderTranscriptLayout.detectedKind(ext, data: Data(item.utf8)) != .transcripts)
        }
        #expect(parsed.convertibleImageExtensions == ["heic", "tiff"])
    }

    @Test func structuredTranscriptDeliveryRequiresNegotiationAndReadableRows() throws {
        let wire = #"{"kinds":{"documents":{"extensions":["pdf","tsv","csv","html"]},"transcripts":{"extensions":["vtt","json","tsv","csv","html"]}}}"#
        var rules = try #require(FolderSourceWire.parseSupportedList(Data(wire.utf8)))
        func classify(_ text: String, ext: String = "TSV", transcripts: Bool = true, documents: Bool = true)
            -> (FolderFileKind, FolderDeliveryMode) {
            FolderSourceClassify.classifyFile(
                extension: ext, sizeBytes: Int64(text.utf8.count), isScreenshot: false,
                noteBytes: Data(text.utf8), kinds: FolderKinds(documents: documents, transcripts: transcripts),
                supported: rules
            )
        }
        let valid = " start\tend\ttext \n0\t1\tready"
        for (ext, sample) in [
            ("tsv", valid),
            ("csv", "Speaker,Start Time,End Time,Sentence\nA,00:01,00:03,Hi"),
            ("html", #"<div class="page_body chat_page"><div class="history"><div class="message default"><div class="text">Hi</div></div></div></div>"#)
        ] {
            #expect(classify(sample, ext: ext) == (.transcripts, .content))
            #expect(classify(sample, ext: ext, documents: false) == (.transcripts, .content))
            #expect(classify(sample, ext: ext, transcripts: false) == (.transcripts, .metadataOnly))
        }
        let row = "start\tend\ttext\n0\t1\t"
        #expect(classify(row + "   ", transcripts: false) == (.other, .metadataOnly))
        #expect(classify(row + String(repeating: "x", count: 8168)) == (.transcripts, .content))
        for enabled in [false, true] {
            let large = row + String(repeating: "x", count: 8180)
            #expect(classify(large, transcripts: enabled) == (.other, .metadataOnly))
            #expect(classify("item\tcount\ncup\t1", transcripts: enabled) == (.documents, .content))
        }
        #expect(classify("Speaker, \"Start Time\", \"End Time\", Sentence\nA,00:01,00:03,Hi",
                         ext: "csv", transcripts: false) == (.other, .metadataOnly))
        for suffix in [UInt8(0), 255] {
            let data = Data(valid.utf8) + Data([suffix])
            #expect(FolderSourceClassify.classifyFile(
                extension: "tsv", sizeBytes: Int64(data.count), isScreenshot: false,
                noteBytes: data, kinds: FolderKinds(documents: true, transcripts: false), supported: rules
            ) == (.other, .metadataOnly))
        }
        rules.transcriptExtensions.remove("tsv")
        #expect(classify(valid, documents: false) == (.documents, .metadataOnly))
        #expect(FolderTranscriptLayout.detectedKind("json", data: Data()) == nil)
    }

    @Test func onlyOrdinaryTableIsEstimatedAndStagedWithTranscriptsOff() async throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appendingPathComponent("Exports", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let now = Date(timeIntervalSince1970: 1_795_700_000)
        let table = Data("id\tname\n0\tHi".utf8)
        for (name, data) in [
            ("table.tsv", table),
            ("valid.tsv", Data(" start\tend\ttext \n0\t1\tHi".utf8)),
            ("damaged.tsv", Data(" start\tend\ttext \nx\t1\tHi".utf8)),
            ("unfinished.tsv.part", table)
        ] {
            try writeFile(folder.appendingPathComponent(name), data: data, modified: now.addingTimeInterval(-600))
        }
        var rules = FolderSupportedList.defaults
        rules.transcriptExtensions.insert("tsv")
        rules.documentExtensions.insert("tsv")
        let engine = FolderSourceEngine(directory: base.appendingPathComponent("state"))
        await engine.setSupportedList(rules)
        guard case .added(let id) = await engine.checkAndAddFolder(rawPath: folder.path, overlapContext: .init()) else {
            Issue.record("folder selection failed")
            return
        }
        _ = await engine.selectSpan(id: id, span: .allOfIt)
        _ = await engine.updateKinds(id: id, kinds: FolderKinds(transcripts: false, other: false))
        let preview = try #require(await engine.computePreview(id: id, now: now))
        #expect(preview.estimateItems.map(\.path) == ["table.tsv"])
        let estimate = try #require(preview.estimateItems.first)
        let hash = SHA256.hash(data: table).map { String(format: "%02x", $0) }.joined()
        #expect(estimate.hasContent && estimate.kindHint == "documents")
        #expect(estimate.contentHash == hash)
        #expect(await engine.nextDelivery(now: now, ownerPaused: false) == nil)
        #expect(await engine.confirmFolder(id: id, now: now))
        _ = await engine.scanAll(now: now)
        let batch = try #require(await engine.nextDelivery(now: now, ownerPaused: false))
        #expect(batch.items.map(\.path) == ["table.tsv"])
        let item = try #require(batch.items.first)
        #expect(item.expectedSHA256 == hash)
        let path = try #require(item.sourcePath)
        let bytes = try Data(contentsOf: URL(fileURLWithPath: path))
        #expect(bytes == table)
    }

    @Test func structuredExportLargerThanANoteKeepsItsTranscriptBytes() async throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appendingPathComponent("Exports", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let now = Date(timeIntervalSince1970: 1_795_700_000)
        let sentence = String(repeating: "conversation ", count: 512)
        let rows = (0..<640).map { "\($0 * 1000)\t\($0 * 1000 + 999)\t\(sentence)" }
        let data = Data(("start\tend\ttext\n" + rows.joined(separator: "\n")).utf8)
        var rules = FolderSupportedList.defaults
        rules.transcriptExtensions.insert("tsv")
        #expect(data.count > rules.maxNoteBytes)
        try writeFile(folder.appendingPathComponent("interview.tsv"), data: data, modified: now.addingTimeInterval(-600))
        let engine = FolderSourceEngine(directory: base.appendingPathComponent("state"))
        await engine.setSupportedList(rules)
        guard case .added(let id) = await engine.checkAndAddFolder(rawPath: folder.path, overlapContext: .init()) else {
            Issue.record("folder selection failed")
            return
        }
        _ = await engine.selectSpan(id: id, span: .allOfIt)
        _ = await engine.updateKinds(id: id, kinds: FolderKinds(notes: false, other: false))
        #expect(await engine.confirmFolder(id: id, now: now))
        let batch = try #require(await engine.nextDelivery(now: now, ownerPaused: false))
        #expect(batch.items.map(\.kindHint) == ["transcripts"])
        #expect(batch.items.first?.expectedSHA256 != nil)
    }

    @Test func bomMarkedUTF16NotesKeepTheirText() throws {
        for (bom, encoding) in [(Data([0xff, 0xfe]), String.Encoding.utf16LittleEndian),
                                (Data([0xfe, 0xff]), .utf16BigEndian)] {
            let bytes = bom + (try #require("Résumé".data(using: encoding)))
            #expect(FolderSourceClassify.classifyTextFile(bytes, supported: .defaults) == .notes)
            #expect(FolderSourceClassify.decodeText(bytes) == "Résumé")
        }
    }

    @Test func todayStartsAtLocalMidnightAndDeletedDetailsAreHeldUntilRescan() async throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appendingPathComponent("Today", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let tz = TimeZone(secondsFromGMT: -7 * 3600)!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tz
        let now = Date(timeIntervalSince1970: 1_795_700_000)
        let midnight = calendar.startOfDay(for: now)
        try writeFile(folder.appendingPathComponent("old.md"), text: "old", modified: midnight.addingTimeInterval(-1))
        try writeFile(folder.appendingPathComponent("today.md"), text: "today", modified: midnight)
        let transient = folder.appendingPathComponent("transient.bin")
        try writeFile(transient, text: "temporary", modified: midnight)
        let engine = FolderSourceEngine(directory: base.appendingPathComponent("state"), timeZone: { tz })
        guard case .added(let id) = await engine.checkAndAddFolder(rawPath: folder.path, overlapContext: .init()) else {
            Issue.record("folder selection failed")
            return
        }
        _ = await engine.selectSpan(id: id, span: .fromToday)
        let preview = try #require(await engine.computePreview(id: id, now: now))
        #expect(preview.summary.totalItems == 2)
        #expect(preview.summary.earliestMs == Int64(midnight.timeIntervalSince1970 * 1000))
        #expect(await engine.confirmFolder(id: id, now: now))
        try FileManager.default.removeItem(at: transient)
        let delivery = try #require(await engine.nextDelivery(now: now, ownerPaused: false))
        #expect(delivery.items.map(\.path) == ["today.md"])
    }

    // MARK: - Engine scenarios (note revert, 1h revision, rename, delete-before-send, pause, refused, restartFirstSetup)

    @MainActor
    @Test func folderProgressPublishesBeforeSendingTheNextWindow() async throws {
        @MainActor final class Journal: FolderSourceTransport {
            weak var source: FolderSource?
            var deliveredBeforeSend: [Int?] = []

            func capabilities(serverURL: String) async throws -> [String] { [FolderSourceWireConstants.capability] }
            func fetchFacets(serverURL: String) async throws -> [FolderFacet] { [] }
            func fetchSupported(serverURL: String) async throws -> FolderSupportedList { .defaults }
            func fetchEstimate(serverURL: String, request: FolderEstimateRequest) async throws -> FolderBackfillEstimate {
                throw URLError(.unsupportedURL)
            }
            func sendSegment(_ upload: FolderSegmentUpload, reader: any FolderSystemReading,
                             supported: FolderSupportedList, serverURL: String,
                             isCurrent: @Sendable () async -> Bool) async -> FolderDeliveryAnswer {
                deliveredBeforeSend.append(source?.snapshot.folders.first?.deliveredTotal)
                return deliveredBeforeSend.count == 1 ? .delivered() : .invalid
            }
        }

        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Photos", isDirectory: true)
        let now = Date(timeIntervalSince1970: 1_795_700_000)
        for minutes in [0, 10, 20] {
            try writeFile(folder.appendingPathComponent("\(minutes).jpg"), data: Data([UInt8(minutes)]),
                          modified: now.addingTimeInterval(TimeInterval(-60 * minutes)))
        }
        let engine = FolderSourceEngine(directory: root.appendingPathComponent("state"))
        guard case .added(let id) = await engine.checkAndAddFolder(rawPath: folder.path, overlapContext: .init()) else {
            Issue.record("could not select test folder")
            return
        }
        let journal = Journal()
        let source = FolderSource(engine: engine, transport: journal, ownerPaused: { false }, paired: { true },
                                  syncPaused: { false }, serverURL: { "http://localhost" }, now: { now }, runsLoop: false)
        journal.source = source
        await source.confirmFolder(id: id)
        // Today's open window will be regular activity once it closes.
        #expect(source.snapshot.folders.first?.backfillTotal == 2)
        await source.tick()
        #expect(journal.deliveredBeforeSend == [0, 1])
        let summary = try #require(source.snapshot.folders.first)
        #expect(summary.deliveredTotal == 1)
        #expect(summary.waiting == 1)
        #expect(summary.backfillTotal == nil, "a rejected historical window cannot keep the folder in backfill forever")
    }

    @Test func engineHandlesEndToEndLifecycleInvariants() async throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let stateDir = base.appendingPathComponent("state", isDirectory: true)
        let folder = base.appendingPathComponent("Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let totals = SourceTotals(directory: stateDir, clock: .init(now: Date(timeIntervalSince1970: 1_795_700_000), timeZone: TimeZone(secondsFromGMT: 0)!))
        let engine = FolderSourceEngine(
            directory: stateDir.appendingPathComponent("folders", isDirectory: true),
            reader: FolderSourceMacReader(),
            totals: totals,
            timeZone: { TimeZone(secondsFromGMT: 0)! }
        )

        // Seed 3 files: a note, a PDF, a .icloud stub, and a partial download
        let t0 = Date(timeIntervalSince1970: 1_795_700_000) // aligned cleanly
        try writeFile(folder.appendingPathComponent("note.md"), text: "line 1\nline 2\n", modified: t0.addingTimeInterval(-600))
        try writeFile(folder.appendingPathComponent("doc.pdf"), data: Data("%PDF-1.4\nhello".utf8), modified: t0.addingTimeInterval(-600))
        try writeFile(folder.appendingPathComponent(".evicted.pdf.icloud"), data: Data("stub".utf8), modified: t0.addingTimeInterval(-600))
        try writeFile(folder.appendingPathComponent("pending.zip.crdownload"), data: Data("partial".utf8), modified: t0.addingTimeInterval(-600))

        let pick = await engine.checkAndAddFolder(rawPath: folder.path, overlapContext: .init())
        guard case .added(let id) = pick else {
            Issue.record("expected .added, got \(pick)")
            return
        }

        // Preview counts only note.md + doc.pdf (skips .icloud stub and .crdownload partial)
        let previewPair = await engine.computePreview(id: id, now: t0)
        let summary = try #require(previewPair?.summary)
        #expect(summary.totalItems == 2)
        #expect(summary.contentItems == 2)
        #expect(summary.metadataOnlyItems == 0)

        // Confirm while unpaired: files queue locally, and first pairing (`restartFirstSetup`)
        // restarts setup but preserves the confirmed waiting queue so files deliver on connect.
        #expect(await engine.confirmFolder(id: id, now: t0))
        await engine.restartFirstSetup()
        let snapAfterFirstPair = await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready)
        #expect(snapAfterFirstPair.folders.first?.mode == .settingUp)
        #expect(snapAfterFirstPair.folders.first?.waiting == 2)

        let firstUpload = try #require(await engine.nextDelivery(now: t0, ownerPaused: false))
        #expect(firstUpload.items.count == 2)
        await engine.recordAnswer(.delivered(), for: firstUpload, now: t0)
        #expect(totals.view()?.foldersTotal == 2)

        #expect(await engine.confirmFolder(id: id, now: t0))
        #expect(await engine.nextDelivery(now: t0, ownerPaused: false) == nil)

        // Zero journal identity stored in ledger.json
        let ledgerBytes = try Data(contentsOf: stateDir.appendingPathComponent("folders/ledger.json"))
        let ledgerStr = try #require(String(data: ledgerBytes, encoding: .utf8))
        #expect(!ledgerStr.contains("fingerprint"))
        #expect(!ledgerStr.contains("127.0.0.1"))
        #expect(!ledgerStr.contains("journal_id"))

        // Note edit + revert within same 5-minute window suppresses sending
        let t1 = t0.addingTimeInterval(60)
        try writeFile(folder.appendingPathComponent("note.md"), text: "line 1\nline 2\nline 3\n", modified: t1)
        await engine.scanAll(now: t1.addingTimeInterval(5))
        #expect(await engine.hasPendingUploads())
        // Revert back before window closes
        let t2 = t1.addingTimeInterval(30)
        try writeFile(folder.appendingPathComponent("note.md"), text: "line 1\nline 2\n", modified: t2)
        await engine.scanAll(now: t2.addingTimeInterval(5))
        #expect(await !engine.hasPendingUploads())

        // Document revision waits 1 full hour without saves
        let tDocSave = t0.addingTimeInterval(120)
        try writeFile(folder.appendingPathComponent("doc.pdf"), data: Data("%PDF-1.4\nrev 2".utf8), modified: tDocSave)
        await engine.scanAll(now: tDocSave.addingTimeInterval(10))
        #expect(await !engine.hasPendingUploads())
        // 30 minutes later: still cooling down
        await engine.scanAll(now: tDocSave.addingTimeInterval(1800))
        #expect(await !engine.hasPendingUploads())
        // 61 minutes later: revision becomes due!
        let tDocDue = tDocSave.addingTimeInterval(3660)
        await engine.scanAll(now: tDocDue)
        let revUpload = try #require(await engine.nextDelivery(now: tDocDue.addingTimeInterval(360), ownerPaused: false))
        #expect(revUpload.items.count == 1)
        #expect(revUpload.items[0].verb == .revised)
        #expect(revUpload.items[0].verb.wireEvent == "changed")
        await engine.recordAnswer(.delivered(), for: revUpload, now: tDocDue.addingTimeInterval(360))

        // Delete-before-send: drop a newly added file before its window closes -> nothing leaves!
        let tTemp = tDocDue.addingTimeInterval(600)
        let ephemeral = folder.appendingPathComponent("ephemeral.txt")
        try writeFile(ephemeral, text: "oops", modified: tTemp)
        await engine.scanAll(now: tTemp.addingTimeInterval(5))
        #expect(await engine.hasPendingUploads())
        try FileManager.default.removeItem(at: ephemeral)
        await engine.scanAll(now: tTemp.addingTimeInterval(10))
        #expect(await !engine.hasPendingUploads())
        #expect(await engine.nextDelivery(now: tTemp.addingTimeInterval(600), ownerPaused: false) == nil)

        // Rename of delivered file emits `renamed` with `previous_path`
        let tRen = tTemp.addingTimeInterval(700)
        try FileManager.default.moveItem(at: folder.appendingPathComponent("note.md"), to: folder.appendingPathComponent("renamed-note.md"))
        await engine.scanAll(now: tRen)
        let renUpload = try #require(await engine.nextDelivery(now: tRen.addingTimeInterval(400), ownerPaused: false))
        #expect(renUpload.items.count == 1)
        #expect(renUpload.items[0].verb == .renamed)
        #expect(renUpload.items[0].path == "renamed-note.md")
        #expect(renUpload.items[0].previousPath == "note.md")
        await engine.recordAnswer(.delivered(), for: renUpload, now: tRen.addingTimeInterval(400))

        // Pause holds sync WITHOUT skipping changes; resume delivers them!
        #expect(await engine.pauseFolder(id: id))
        let tPaused = tRen.addingTimeInterval(1000)
        try writeFile(folder.appendingPathComponent("while-paused.md"), text: "captured while paused\n", modified: tPaused)
        await engine.scanAll(now: tPaused.addingTimeInterval(5))
        // Still held while paused (even after window closes)
        #expect(await engine.nextDelivery(now: tPaused.addingTimeInterval(400), ownerPaused: false) == nil)
        // Resume -> queued change delivers immediately!
        #expect(await engine.resumeFolder(id: id))
        let pausedUpload = try #require(await engine.nextDelivery(now: tPaused.addingTimeInterval(400), ownerPaused: false))
        #expect(await engine.canSend(pausedUpload))
        #expect(await engine.pauseFolder(id: id))
        #expect(await !engine.canSend(pausedUpload))
        #expect(await engine.resumeFolder(id: id))
        #expect(pausedUpload.items.contains { $0.path == "while-paused.md" })
        #expect(await engine.updateKinds(id: id, kinds: FolderKinds(notes: false)))
        #expect(await !engine.canSend(pausedUpload))
        let details = try #require(await engine.nextDelivery(now: tPaused.addingTimeInterval(400), ownerPaused: false))
        #expect(details.items.allSatisfy { $0.sourcePath == nil && $0.inlineNoteData == nil })
        await engine.recordAnswer(.delivered(), for: details, now: tPaused.addingTimeInterval(400))

        // Refused file falls back to details-only (`fallbackToDetails` increments ONLY once details land)
        #expect(await engine.updateKinds(id: id, kinds: FolderKinds(other: false)))
        let tBad = tPaused.addingTimeInterval(1000)
        try writeFile(folder.appendingPathComponent("corrupt.pdf"), data: Data("not-really-a-pdf".utf8), modified: tBad)
        await engine.scanAll(now: tBad.addingTimeInterval(5))
        let badUpload = try #require(await engine.nextDelivery(now: tBad.addingTimeInterval(400), ownerPaused: false))
        await engine.recordAnswer(.allFilesRefused(["corrupt.pdf"]), for: badUpload, now: tBad.addingTimeInterval(400))
        let snapBeforeFallbackLands = await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready)
        #expect(snapBeforeFallbackLands.folders.first?.fallbackToDetails == 0)
        let fallbackUpload = try #require(await engine.nextDelivery(now: tBad.addingTimeInterval(405), ownerPaused: false))
        #expect(fallbackUpload.items.count == 1)
        #expect(fallbackUpload.items[0].path == "corrupt.pdf")
        #expect(fallbackUpload.items[0].sourcePath == nil)
        await engine.recordAnswer(.delivered(), for: fallbackUpload, now: tBad.addingTimeInterval(405))
        let snapAfterFallbackLands = await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready)
        #expect(snapAfterFallbackLands.folders.first?.fallbackToDetails == 1)

        let offlineDate = tBad.addingTimeInterval(1200)
        let heldFile = folder.appendingPathComponent("offline.md")
        try writeFile(heldFile, text: "held for pairing", modified: offlineDate)
        await engine.scanAll(now: offlineDate.addingTimeInterval(10))
        await engine.restartFirstSetup()
        let closed = offlineDate.addingTimeInterval(400)
        func snapshot() async -> FoldersSnapshot {
            await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: closed)
        }
        let snapAfterReset = await snapshot()
        #expect(snapAfterReset.folders.first?.mode == .settingUp)
        #expect(snapAfterReset.sealedWaiting == 1)
        let held = try #require(await engine.nextDelivery(now: closed, ownerPaused: false))
        #expect(held.items.map(\.path) == ["offline.md"])
        await engine.recordAnswer(.retry, for: held, now: closed)
        #expect(await engine.nextDelivery(now: closed, ownerPaused: false) == nil)
        #expect(await snapshot().sealedWaiting == 1)
        let later = closed.addingTimeInterval(600)
        let retry = try #require(await engine.nextDelivery(now: later, ownerPaused: false))
        await engine.recordAnswer(.delivered(), for: retry, now: later)
        #expect(await engine.nextDelivery(now: later, ownerPaused: false) == nil)
        #expect(await snapshot().sealedWaiting == 0)
    }

    // MARK: - Declarations & SharedSources capability gate (contract § 9)

    @Test @MainActor func folderDeclarationsPrioritizeSeverityRespectCapAndGateOnCapability() async throws {
        var deck = DeckInputs()
        deck.screenOn = true
        deck.microphoneOn = true
        deck.terminalOn = true
        deck.terminalState = .running
        deck.browsersOn = false
        deck.obsidianState = .off

        // Create 70 folders across all modes: attention, paused, on, off, settingUp
        var list: [FolderSummary] = []
        list.append(makeSummary(id: "z-off", mode: .off, state: .off))
        list.append(makeSummary(id: "z-setup", mode: .settingUp, state: .settingUp))
        list.append(makeSummary(id: "b-attn", mode: .on, state: .needsAttention, attention: .missing))
        list.append(makeSummary(id: "a-attn", mode: .paused, state: .needsAttention, attention: .accessOff))
        list.append(makeSummary(id: "b-paused", mode: .paused, state: .paused))
        list.append(makeSummary(id: "a-paused", mode: .paused, state: .paused))
        for i in 0..<65 {
            let fid = String(format: "on-%02d", i)
            list.append(makeSummary(id: fid, mode: .on, state: .on))
        }
        deck.folders = FoldersSnapshot.compose(
            folders: list,
            paired: true,
            ownerPaused: false,
            journalNeedsUpdate: false,
            facets: [],
            facetsState: .ready,
            busy: false
        )

        let declared = deck.declarations(vaultConfirmed: false, browserConfigured: false, permissionsChecked: true)
        #expect(declared.count == 64)

        // All 3 non-folder sources appear first, never displaced
        #expect(declared[0].source == "audio")
        #expect(declared[1].source == "screen")
        #expect(declared[2].source == "terminal")

        // Next come attention (sorted by id), then paused (sorted by id), then on (sorted by id)
        #expect(declared[3] == SourceDeclaration(source: "folder", state: "needs_attention", detail: "a-attn"))
        #expect(declared[4] == SourceDeclaration(source: "folder", state: "needs_attention", detail: "b-attn"))
        #expect(declared[5] == SourceDeclaration(source: "folder", state: "paused", detail: "a-paused"))
        #expect(declared[6] == SourceDeclaration(source: "folder", state: "paused", detail: "b-paused"))
        #expect(declared[7] == SourceDeclaration(source: "folder", state: "on", detail: "on-00"))
        // off and settingUp are never emitted
        #expect(!declared.contains { $0.detail == "z-off" || $0.detail == "z-setup" })

        // Whole-Mac pause maps active `on` folders to `"paused"` while keeping `needs_attention`
        deck.ownerPaused = true
        let pausedDeclared = deck.declarations(vaultConfirmed: false, browserConfigured: false, permissionsChecked: true)
        #expect(pausedDeclared.first { $0.detail == "a-attn" }?.state == "needs_attention")
        #expect(pausedDeclared.first { $0.detail == "on-00" }?.state == "paused")

        // SharedSources omits `"folder"` when journal status omits `"folder"`, sends it when present
        final class FakeSharedTransport: SharedSourceTransport, @unchecked Sendable {
            var caps: [String]
            var sent: [[SourceDeclaration]] = []
            init(caps: [String]) { self.caps = caps }
            func systemStatus(serverURL: String) async throws -> JournalSystemStatus {
                JournalSystemStatus(capabilities: caps, sources_rev: "rev1")
            }
            func declareSources(_ sources: [SourceDeclaration], serverURL: String) async throws {
                sent.append(sources)
            }
            func knownSources(serverURL: String) async throws -> SharedSourceSnapshot {
                SharedSourceSnapshot(self_cid: nil, sources_rev: "rev1", devices: [])
            }
        }

        let suite = "folder-shared-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let oldTransport = FakeSharedTransport(caps: ["shared_sources"])
        let sharedOld = SharedSources(defaults: defaults, transport: oldTransport)
        let route = SharedSourceRoute(identity: "id1", port: 12345, incarnation: 1)
        sharedOld.currentRoute = { route }
        sharedOld.update(identity: "id1", route: route, sources: [
            SourceDeclaration(source: "audio", state: "on"),
            SourceDeclaration(source: "folder", state: "on", detail: "downloads-1234abcd"),
        ])
        await sharedOld.waitForPendingWork()
        #expect(oldTransport.sent == [[SourceDeclaration(source: "audio", state: "on")]])

        let newTransport = FakeSharedTransport(caps: ["shared_sources", "folder"])
        let sharedNew = SharedSources(defaults: defaults, transport: newTransport)
        sharedNew.currentRoute = { route }
        sharedNew.update(identity: "id1", route: route, sources: [
            SourceDeclaration(source: "audio", state: "on"),
            SourceDeclaration(source: "folder", state: "on", detail: "downloads-1234abcd"),
        ])
        await sharedNew.waitForPendingWork()
        #expect(newTransport.sent == [[
            SourceDeclaration(source: "audio", state: "on"),
            SourceDeclaration(source: "folder", state: "on", detail: "downloads-1234abcd"),
        ]])
    }

    @Test func worstSignalRollupAndTotalsWork() {
        let onF = makeSummary(id: "dl-1", name: "Downloads", mode: .on, state: .on)
        let pausedF = makeSummary(id: "docs-2", name: "Documents", mode: .paused, state: .paused)
        let setupF = makeSummary(id: "desk-3", name: "Desktop", mode: .settingUp, state: .settingUp)
        let attnF = makeSummary(id: "work-4", name: "Work", mode: .on, state: .needsAttention, attention: .accessOff)

        let s1 = FoldersSnapshot.compose(folders: [onF, pausedF, setupF, attnF], paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, busy: false)
        #expect(s1.state == .needsAttention)

        let s2 = FoldersSnapshot.compose(folders: [onF, pausedF, setupF], paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, busy: false)
        #expect(s2.state == .settingUp)

        let s3 = FoldersSnapshot.compose(folders: [onF, pausedF], paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, busy: false)
        #expect(s3.state == .on)

        let s4 = FoldersSnapshot.compose(folders: [pausedF], paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, busy: false)
        #expect(s4.state == .paused)

        let s5 = FoldersSnapshot.compose(folders: [], paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, busy: false)
        #expect(s5.state == .readyToSetUp)

        var deck = DeckInputs()
        deck.folders = s1
        let tile = deriveDeckTile(.folders, deck)
        #expect(tile.source == .folders)
        #expect(tile.state == .needsAttention)
        #expect(tile.switchOn == nil)
    }

    @Test func evictedFileInNewerWindowDoesNotHeadOfLineBlockOlderWindow() async throws {
        final class DatalessOverrideReader: FolderSystemReading, @unchecked Sendable {
            private let base = FolderSourceMacReader()
            var datalessFileName: String?

            func homePath() -> String { base.homePath() }
            func checkFolderAccess(path: String) -> FolderWalkResult.RootStatus { base.checkFolderAccess(path: path) }
            func isThirdPartyStoragePath(_ path: String) -> Bool { base.isThirdPartyStoragePath(path) }
            func walk(rootPath: String, bookmark: Data?) -> FolderWalkResult { base.walk(rootPath: rootPath, bookmark: bookmark) }
            func probeFile(path: String, rootPath: String, bookmark: Data?) -> FolderFileProbe? {
                if let name = datalessFileName, path.hasSuffix("/" + name) {
                    return FolderFileProbe(isRegular: true, isSymlink: false, isDataless: true)
                }
                return base.probeFile(path: path, rootPath: rootPath, bookmark: bookmark)
            }
            func readMetadata(path: String, canonicalRoot: String, isImage: Bool) -> (isScreenshot: Bool, platform: FolderPlatformMetadata?) {
                base.readMetadata(path: path, canonicalRoot: canonicalRoot, isImage: isImage)
            }
            func readAndHash(path: String, canonicalRoot: String, expectedDevice: UInt64?, expectedInode: UInt64?, maxInlineBytes: Int?) -> FolderFileReadResult? {
                base.readAndHash(path: path, canonicalRoot: canonicalRoot, expectedDevice: expectedDevice, expectedInode: expectedInode, maxInlineBytes: maxInlineBytes)
            }
            func stageFile(sourcePath: String, canonicalRoot: String, destinationURL: URL, expectedSHA256: String?, imageConversion: FolderImageConversion, maxImagePixels: Int64, maxBytes: Int64) -> FolderStagedFileResult {
                base.stageFile(sourcePath: sourcePath, canonicalRoot: canonicalRoot, destinationURL: destinationURL, expectedSHA256: expectedSHA256, imageConversion: imageConversion, maxImagePixels: maxImagePixels, maxBytes: maxBytes)
            }
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("folder-hol-\(UUID().uuidString)", isDirectory: true)
        let folder = dir.appendingPathComponent("Mix", isDirectory: true)
        let state = dir.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let tz = TimeZone(secondsFromGMT: -7 * 3600)!
        let tOld = Date(timeIntervalSince1970: 1_795_800_000) // earlier closed window
        let tNew = tOld.addingTimeInterval(600)               // newer closed window
        let tNow = tOld.addingTimeInterval(1200)

        let older = folder.appendingPathComponent("older.pdf")
        let newer = folder.appendingPathComponent("newer.pdf")
        try Data("%PDF-1.4\nolder\n".utf8).write(to: older)
        try Data("%PDF-1.4\nnewer\n".utf8).write(to: newer)
        try FileManager.default.setAttributes([.modificationDate: tOld], ofItemAtPath: older.path)
        try FileManager.default.setAttributes([.modificationDate: tNew], ofItemAtPath: newer.path)

        let reader = DatalessOverrideReader()
        let engine = FolderSourceEngine(directory: state, reader: reader, timeZone: { tz })
        guard case .added(let id) = await engine.checkAndAddFolder(rawPath: folder.path, overlapContext: .init()) else {
            Issue.record("failed to add folder")
            return
        }
        _ = await engine.selectSpan(id: id, span: .allOfIt)
        #expect(await engine.confirmFolder(id: id, now: tNow))

        // Simulate newer.pdf getting evicted to iCloud while waiting in the newest window.
        reader.datalessFileName = "newer.pdf"
        let upload = try #require(await engine.nextDelivery(now: tNow, ownerPaused: false))
        #expect(upload.items.map(\.path) == ["older.pdf"])

        // Back on this Mac, the newest window goes first.
        reader.datalessFileName = nil
        let next = try #require(await engine.nextDelivery(now: tNow, ownerPaused: false))
        #expect(next.items.map(\.path) == ["newer.pdf"])
    }

    @Test func deletedDeliveredDocumentClearsQueuedRevisionAndEmitsRemoved() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("folder-delrev-\(UUID().uuidString)", isDirectory: true)
        let folder = dir.appendingPathComponent("Docs", isDirectory: true)
        let state = dir.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let tz = TimeZone(secondsFromGMT: -7 * 3600)!
        let t0 = Date(timeIntervalSince1970: 1_795_800_000)
        let pdf = folder.appendingPathComponent("spec.pdf")
        try Data("%PDF-1.4\nv1\n".utf8).write(to: pdf)
        try FileManager.default.setAttributes([.modificationDate: t0.addingTimeInterval(-600)], ofItemAtPath: pdf.path)

        let engine = FolderSourceEngine(directory: state, timeZone: { tz })
        guard case .added(let id) = await engine.checkAndAddFolder(rawPath: folder.path, overlapContext: .init()) else {
            Issue.record("failed to add folder")
            return
        }
        _ = await engine.selectSpan(id: id, span: .allOfIt)
        #expect(await engine.confirmFolder(id: id, now: t0))
        let first = try #require(await engine.nextDelivery(now: t0, ownerPaused: false))
        await engine.recordAnswer(.delivered(), for: first, now: t0)

        // Revise the PDF, wait past 1h cool-down so the revision enters pending, then delete it before delivery.
        let t1 = t0.addingTimeInterval(600)
        try Data("%PDF-1.4\nv2-revised\n".utf8).write(to: pdf)
        try FileManager.default.setAttributes([.modificationDate: t1], ofItemAtPath: pdf.path)
        await engine.scanAll(now: t1.addingTimeInterval(10))
        let tDue = t1.addingTimeInterval(3900)
        await engine.scanAll(now: tDue)
        try FileManager.default.removeItem(at: pdf)
        await engine.scanAll(now: tDue.addingTimeInterval(10))

        let next = try #require(await engine.nextDelivery(now: tDue.addingTimeInterval(400), ownerPaused: false))
        #expect(next.items.count == 1)
        #expect(next.items[0].verb == .removed)
        #expect(next.items[0].path == "spec.pdf")
        #expect(next.items[0].sourcePath == nil)
    }

    @Test func intermediateSymlinkEscapeBlockedOnReadAndStage() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("folder-sym-\(UUID().uuidString)", isDirectory: true)
        let root = dir.appendingPathComponent("Root", isDirectory: true)
        let outside = dir.appendingPathComponent("Outside", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let secret = outside.appendingPathComponent("secret.txt")
        try Data("do not escape\n".utf8).write(to: secret)
        let linkDir = root.appendingPathComponent("sub")
        try FileManager.default.createSymbolicLink(at: linkDir, withDestinationURL: outside)

        let escapedPath = linkDir.appendingPathComponent("secret.txt").path
        let canonicalRoot = FolderSourceClassify.canonicalPath(root.path)
        let reader = FolderSourceMacReader()
        #expect(reader.readAndHash(path: escapedPath, canonicalRoot: canonicalRoot, expectedDevice: nil, expectedInode: nil, maxInlineBytes: 1024) == nil)
        let dest = dir.appendingPathComponent("staged.txt")
        let staged = reader.stageFile(sourcePath: escapedPath, canonicalRoot: canonicalRoot, destinationURL: dest, expectedSHA256: nil, imageConversion: .none, maxImagePixels: 67_108_864, maxBytes: 1024)
        #expect(staged == .unreadable)
    }

    // MARK: - Cloud-only files (iCloud Drive & File Provider) and macOS packages

    private final class MockCloudReader: FolderSystemReading, @unchecked Sendable {
        private let lock = NSLock()
        private let base = FolderSourceMacReader()
        let rootPath: String
        var provider: FolderCloudProvider
        var placeholderPaths: Set<String>
        var failFetchPaths: Set<String> = []
        var hangFetchPaths: Set<String> = []
        let hangRelease = DispatchSemaphore(value: 0)
        var alreadyLocalPaths: Set<String> = []
        var fetchedPaths: [String] = []
        var releasedCalls: [(path: String, sizeBytes: Int64, modifiedMs: Int64)] = []
        var readAttemptsOnPlaceholder: [String] = []

        init(rootPath: String, provider: FolderCloudProvider = .icloud, placeholderPaths: Set<String> = []) {
            self.rootPath = FolderSourceClassify.canonicalPath(rootPath)
            self.provider = provider
            self.placeholderPaths = placeholderPaths
        }

        private func relPath(for absPath: String) -> String? {
            let canon = FolderSourceClassify.canonicalPath(absPath)
            let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
            guard canon.hasPrefix(prefix) else { return nil }
            return String(canon.dropFirst(prefix.count))
        }

        func homePath() -> String { base.homePath() }
        func checkFolderAccess(path: String) -> FolderWalkResult.RootStatus { base.checkFolderAccess(path: path) }
        func isThirdPartyStoragePath(_ path: String) -> Bool { provider == .thirdPartyStorage }
        func cloudProvider(for path: String) -> FolderCloudProvider { provider }

        func walk(rootPath: String, bookmark: Data?) -> FolderWalkResult {
            var res = base.walk(rootPath: rootPath, bookmark: bookmark)
            let placeholders = lock.withLock { placeholderPaths }
            for i in res.files.indices {
                if placeholders.contains(res.files[i].relativePath) {
                    res.files[i].isPlaceholder = true
                }
            }
            return res
        }

        func probeFile(path: String, rootPath: String, bookmark: Data?) -> FolderFileProbe? {
            guard var probe = base.probeFile(path: path, rootPath: rootPath, bookmark: bookmark) else { return nil }
            if let rel = relPath(for: path), lock.withLock({ placeholderPaths.contains(rel) }) {
                probe.isDataless = true
            }
            return probe
        }

        func readMetadata(path: String, canonicalRoot: String, isImage: Bool) -> (isScreenshot: Bool, platform: FolderPlatformMetadata?) {
            if let rel = relPath(for: path), lock.withLock({ placeholderPaths.contains(rel) }) {
                lock.withLock { readAttemptsOnPlaceholder.append("meta:\(rel)") }
                return (false, nil)
            }
            return base.readMetadata(path: path, canonicalRoot: canonicalRoot, isImage: isImage)
        }

        func readAndHash(path: String, canonicalRoot: String, expectedDevice: UInt64?, expectedInode: UInt64?, maxInlineBytes: Int?) -> FolderFileReadResult? {
            if let rel = relPath(for: path), lock.withLock({ placeholderPaths.contains(rel) }) {
                lock.withLock { readAttemptsOnPlaceholder.append("read:\(rel)") }
                return nil
            }
            return base.readAndHash(path: path, canonicalRoot: canonicalRoot, expectedDevice: expectedDevice, expectedInode: expectedInode, maxInlineBytes: maxInlineBytes)
        }

        func stageFile(sourcePath: String, canonicalRoot: String, destinationURL: URL, expectedSHA256: String?, imageConversion: FolderImageConversion, maxImagePixels: Int64, maxBytes: Int64) -> FolderStagedFileResult {
            if let rel = relPath(for: sourcePath), lock.withLock({ placeholderPaths.contains(rel) }) {
                lock.withLock { readAttemptsOnPlaceholder.append("stage:\(rel)") }
                return .dataless
            }
            return base.stageFile(sourcePath: sourcePath, canonicalRoot: canonicalRoot, destinationURL: destinationURL, expectedSHA256: expectedSHA256, imageConversion: imageConversion, maxImagePixels: maxImagePixels, maxBytes: maxBytes)
        }

        func fetchFromCloud(path: String, rootPath: String, bookmark: Data?, timeout: TimeInterval) -> FolderCloudFetchResult {
            guard let rel = relPath(for: path) else { return .failed }
            if lock.withLock({ hangFetchPaths.contains(rel) }) {
                // A provider that downloads inside the read and does not come back until released.
                lock.withLock { fetchedPaths.append(rel) }
                // Bounded so a regression fails the timing expectation instead of hanging the suite.
                _ = hangRelease.wait(timeout: .now() + 10)
                return lock.withLock {
                    placeholderPaths.remove(rel)
                    var st = stat()
                    guard lstat(path, &st) == 0 else { return .failed }
                    let modMs = Int64(st.st_mtimespec.tv_sec) * 1000 + Int64(st.st_mtimespec.tv_nsec) / 1_000_000
                    return .downloaded(sizeBytes: Int64(st.st_size), modifiedMs: modMs)
                }
            }
            return lock.withLock {
                fetchedPaths.append(rel)
                if failFetchPaths.contains(rel) { return .failed }
                if alreadyLocalPaths.contains(rel) {
                    placeholderPaths.remove(rel)
                    return .alreadyLocal
                }
                placeholderPaths.remove(rel)
                var st = stat()
                guard lstat(path, &st) == 0 else { return .failed }
                let modMs = Int64(st.st_mtimespec.tv_sec) * 1000 + Int64(st.st_mtimespec.tv_nsec) / 1_000_000
                return .downloaded(sizeBytes: Int64(st.st_size), modifiedMs: modMs)
            }
        }

        func releaseCloudDownload(path: String, rootPath: String, bookmark: Data?, sizeBytes: Int64, modifiedMs: Int64) {
            guard provider == .icloud, let rel = relPath(for: path) else { return }
            lock.withLock {
                var st = stat()
                guard lstat(path, &st) == 0,
                      Int64(st.st_size) == sizeBytes,
                      Int64(st.st_mtimespec.tv_sec) * 1000 + Int64(st.st_mtimespec.tv_nsec) / 1_000_000 == modifiedMs else {
                    return
                }
                releasedCalls.append((rel, sizeBytes, modifiedMs))
                placeholderPaths.insert(rel)
            }
        }
    }

    private final class TestClock: @unchecked Sendable {
        private let lock = NSLock()
        private var current: Date
        init(_ date: Date) { self.current = date }
        func now() -> Date { lock.withLock { current } }
        func advance(by seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
    }

    @MainActor
    private final class MutableBox<T> {
        var value: T
        init(_ value: T) { self.value = value }
    }

    private final class MockFolderTransport: FolderSourceTransport, @unchecked Sendable {
        private let lock = NSLock()
        var deliveredUploads: [FolderSegmentUpload] = []
        var supported: FolderSupportedList = .defaults
        private var _capabilityCalls = 0
        var capabilityCalls: Int { lock.withLock { _capabilityCalls } }

        func capabilities(serverURL: String) async throws -> [String] {
            lock.withLock { _capabilityCalls += 1 }
            return ["folder"]
        }
        func fetchSupported(serverURL: String) async throws -> FolderSupportedList { supported }
        func fetchFacets(serverURL: String) async throws -> [FolderFacet] { [] }
        func fetchEstimate(serverURL: String, request: FolderEstimateRequest) async throws -> FolderBackfillEstimate {
            FolderBackfillEstimate(items: request.items.count, contentItems: request.items.filter(\.hasContent).count)
        }
        func sendSegment(
            _ upload: FolderSegmentUpload,
            reader: any FolderSystemReading,
            supported: FolderSupportedList,
            serverURL: String,
            isCurrent: @Sendable () async -> Bool
        ) async -> FolderDeliveryAnswer {
            guard await isCurrent() else { return .retry }
            for item in upload.items where item.requiresLocalBytes {
                if let path = item.sourcePath,
                   let probe = reader.probeFile(path: path, rootPath: upload.rootPath, bookmark: upload.bookmark),
                   probe.isDataless {
                    return .retry
                }
            }
            lock.withLock { deliveredUploads.append(upload) }
            return .delivered()
        }
    }

    @Test func couldBeContentDecidesFromMetadataAndKindsAlone() {
        var supported = FolderSupportedList.defaults
        supported.transcriptExtensions = ["vtt", "srt", "json"]
        let allOn = FolderKinds.allOn

        #expect(FolderSourceClassify.couldBeContent(extension: "md", sizeBytes: 1_000, kinds: allOn, supported: supported))
        #expect(FolderSourceClassify.couldBeContent(extension: "pdf", sizeBytes: 100_000, kinds: allOn, supported: supported))
        #expect(FolderSourceClassify.couldBeContent(extension: "vtt", sizeBytes: 5_000, kinds: allOn, supported: supported))
        #expect(FolderSourceClassify.couldBeContent(extension: "json", sizeBytes: 10_000, kinds: allOn, supported: supported))
        #expect(!FolderSourceClassify.couldBeContent(extension: "json", sizeBytes: Int64(FolderTranscriptLayout.maxBytes) + 1, kinds: allOn, supported: supported))
        #expect(FolderSourceClassify.couldBeContent(extension: "heic", sizeBytes: 500_000, kinds: allOn, supported: supported))

        // Unsupported extensions & over-limit sizes are never content candidates.
        #expect(!FolderSourceClassify.couldBeContent(extension: "dmg", sizeBytes: 10_000, kinds: allOn, supported: supported))
        #expect(!FolderSourceClassify.couldBeContent(extension: "zip", sizeBytes: 10_000, kinds: allOn, supported: supported))
        #expect(!FolderSourceClassify.couldBeContent(extension: "", sizeBytes: 100, kinds: allOn, supported: supported))
        #expect(!FolderSourceClassify.couldBeContent(extension: "pdf", sizeBytes: supported.maxContentBytes + 1, kinds: allOn, supported: supported))

        // Note over maxNoteBytes can only be `.documents`, never `.notes`.
        var notesOnly = FolderKinds(notes: true, documents: false, transcripts: false, screenshots: false, photos: false, other: true)
        #expect(FolderSourceClassify.couldBeContent(extension: "md", sizeBytes: 1_000, kinds: notesOnly, supported: supported))
        #expect(!FolderSourceClassify.couldBeContent(extension: "md", sizeBytes: supported.maxNoteBytes + 1, kinds: notesOnly, supported: supported))

        let docsOnly = FolderKinds(notes: false, documents: true, transcripts: false, screenshots: false, photos: false, other: true)
        #expect(FolderSourceClassify.couldBeContent(extension: "md", sizeBytes: supported.maxNoteBytes + 1, kinds: docsOnly, supported: supported))
        #expect(FolderSourceClassify.couldBeContent(extension: "md", sizeBytes: 1_000, kinds: docsOnly, supported: supported))
        #expect(!FolderSourceClassify.couldBeContent(extension: "png", sizeBytes: 1_000, kinds: docsOnly, supported: supported))

        // Screenshots-only still allows images because screenshot xattr requires local read.
        notesOnly.screenshots = true
        #expect(FolderSourceClassify.couldBeContent(extension: "png", sizeBytes: 1_000, kinds: notesOnly, supported: supported))
    }

    @Test @MainActor func cloudOffNeverDownloadsAndDetailsOnlyDeliversWhileOnDownloadsEligibleAndReleases() async throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appendingPathComponent("CloudDocs", isDirectory: true)
        let state = base.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let tNow = Date(timeIntervalSince1970: 1_795_800_000)
        let tRecent = tNow.addingTimeInterval(-3_600)
        let tOld = tNow.addingTimeInterval(-90 * 86_400)

        try writeFile(folder.appendingPathComponent("note.md"), text: "# Cloud note\nhello\n", modified: tRecent)
        try writeFile(folder.appendingPathComponent("report.pdf"), data: Data("%PDF-1.4\nbody\n".utf8), modified: tRecent.addingTimeInterval(-60))
        try writeFile(folder.appendingPathComponent("old.md"), text: "# Too old\n", modified: tOld)
        try writeFile(folder.appendingPathComponent("archive.dmg"), data: Data("installer-bytes".utf8), modified: tRecent.addingTimeInterval(-120))

        let reader = MockCloudReader(
            rootPath: folder.path,
            provider: .icloud,
            placeholderPaths: ["note.md", "report.pdf", "old.md", "archive.dmg"]
        )
        let transport = MockFolderTransport()
        let tz = TimeZone(secondsFromGMT: -7 * 3600)!
        let engine = FolderSourceEngine(directory: state, reader: reader, timeZone: { tz })
        let source = FolderSource(
            engine: engine,
            reader: reader,
            transport: transport,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            serverURL: { "http://127.0.0.1:9999" },
            now: { tNow },
            runsLoop: false
        )

        guard case .added(let id) = await source.pickFolder(url: folder) else {
            Issue.record("expected folder to be added")
            return
        }

        // Downloads off by default: preview counts cloud items separately, includes details-only, reads zero placeholders.
        let offSnap = try #require(source.snapshot.folders.first(where: { $0.id == id }))
        #expect(offSnap.cloudProvider == .icloud)
        #expect(!offSnap.downloadsFromCloud)
        #expect(offSnap.preview.cloudItems == 2)
        #expect(offSnap.preview.totalItems == 1) // archive.dmg details-only
        #expect(offSnap.preview.metadataOnlyItems == 1)
        #expect(offSnap.preview.contentItems == 0)
        #expect(reader.readAttemptsOnPlaceholder.isEmpty)
        #expect(reader.fetchedPaths.isEmpty)

        // Confirm with downloads off -> tick delivers details-only archive.dmg with zero downloads.
        await source.confirmFolder(id: id)
        await source.tick()
        let deliveredOff = transport.deliveredUploads.flatMap(\.items).map(\.path)
        #expect(deliveredOff == ["archive.dmg"])
        #expect(reader.fetchedPaths.isEmpty)
        #expect(reader.readAttemptsOnPlaceholder.isEmpty)
        let afterOff = try #require(source.snapshot.folders.first(where: { $0.id == id }))
        #expect(afterOff.cloudWaiting == 2)
        #expect(afterOff.cloudWaitingBytes > 0)

        // Turn downloads on -> tick downloads ONLY note.md and report.pdf (never old.md), delivers, and releases both!
        await source.setDownloadsFromCloud(id: id, on: true)
        await source.tick()
        await source.waitForCloudReleases()

        #expect(Set(reader.fetchedPaths) == ["note.md", "report.pdf"])
        #expect(!reader.fetchedPaths.contains("old.md"))
        #expect(!reader.fetchedPaths.contains("archive.dmg"))
        let deliveredAll = Set(transport.deliveredUploads.flatMap(\.items).map(\.path))
        #expect(deliveredAll == ["archive.dmg", "note.md", "report.pdf"])
        #expect(Set(reader.releasedCalls.map(\.path)) == ["note.md", "report.pdf"])
        #expect(reader.placeholderPaths.contains("note.md"))
        #expect(reader.placeholderPaths.contains("report.pdf"))

        // Next tick sees both back as placeholders: zero `.removed` events and zero re-downloads!
        let deliveredCountBefore = transport.deliveredUploads.count
        let fetchCountBefore = reader.fetchedPaths.count
        await source.tick()
        #expect(transport.deliveredUploads.count == deliveredCountBefore)
        #expect(reader.fetchedPaths.count == fetchCountBefore)
        #expect(source.snapshot.folders.first(where: { $0.id == id })?.cloudWaiting == 0)
    }

    @Test @MainActor func cloudNeverReleasesOwnerDownloadedOrThirdPartyStorageFiles() async throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let icloudDir = base.appendingPathComponent("iCloudFolder", isDirectory: true)
        let thirdPartyDir = base.appendingPathComponent("DropboxFolder", isDirectory: true)
        let state = base.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: icloudDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: thirdPartyDir, withIntermediateDirectories: true)

        let tNow = Date(timeIntervalSince1970: 1_795_800_000)
        let tFile = tNow.addingTimeInterval(-3_600)
        try writeFile(icloudDir.appendingPathComponent("owner-opened.md"), text: "owner opened in finder\n", modified: tFile)
        try writeFile(thirdPartyDir.appendingPathComponent("dropbox-note.md"), text: "from dropbox\n", modified: tFile)

        // 1. iCloud file that was already local before fetchFromCloud ran -> never released.
        let icloudReader = MockCloudReader(rootPath: icloudDir.path, provider: .icloud, placeholderPaths: ["owner-opened.md"])
        icloudReader.alreadyLocalPaths = ["owner-opened.md"]
        let icloudTransport = MockFolderTransport()
        let icloudEngine = FolderSourceEngine(directory: state.appendingPathComponent("ic"), reader: icloudReader)
        let icloudSource = FolderSource(
            engine: icloudEngine,
            reader: icloudReader,
            transport: icloudTransport,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            serverURL: { "http://127.0.0.1:9999" },
            now: { tNow },
            runsLoop: false
        )
        guard case .added(let icID) = await icloudSource.pickFolder(url: icloudDir) else { return }
        await icloudSource.setDownloadsFromCloud(id: icID, on: true)
        await icloudSource.confirmFolder(id: icID)
        await icloudSource.tick()
        await icloudSource.waitForCloudReleases()
        #expect(icloudTransport.deliveredUploads.flatMap(\.items).map(\.path) == ["owner-opened.md"])
        #expect(icloudReader.releasedCalls.isEmpty)

        // 2. Third-party cloud storage downloads and delivers, but never evicts.
        let tpReader = MockCloudReader(rootPath: thirdPartyDir.path, provider: .thirdPartyStorage, placeholderPaths: ["dropbox-note.md"])
        let tpTransport = MockFolderTransport()
        let tpEngine = FolderSourceEngine(directory: state.appendingPathComponent("tp"), reader: tpReader)
        let tpSource = FolderSource(
            engine: tpEngine,
            reader: tpReader,
            transport: tpTransport,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            serverURL: { "http://127.0.0.1:9999" },
            now: { tNow },
            runsLoop: false
        )
        guard case .added(let tpID) = await tpSource.pickFolder(url: thirdPartyDir) else { return }
        #expect(tpSource.snapshot.folders.first(where: { $0.id == tpID })?.cloudProvider == .thirdPartyStorage)
        await tpSource.setDownloadsFromCloud(id: tpID, on: true)
        await tpSource.confirmFolder(id: tpID)
        await tpSource.tick()
        await tpSource.waitForCloudReleases()
        #expect(tpTransport.deliveredUploads.flatMap(\.items).map(\.path) == ["dropbox-note.md"])
        #expect(tpReader.releasedCalls.isEmpty)
        #expect(!tpReader.placeholderPaths.contains("dropbox-note.md"))
    }

    @Test @MainActor func cloudDownloadsWaitDuringPauseAndSystemHoldReasons() async throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appendingPathComponent("Held", isDirectory: true)
        let state = base.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let tNow = Date(timeIntervalSince1970: 1_795_800_000)
        try writeFile(folder.appendingPathComponent("wait.md"), text: "wait for eligible\n", modified: tNow.addingTimeInterval(-3_600))

        let reader = MockCloudReader(rootPath: folder.path, provider: .icloud, placeholderPaths: ["wait.md"])
        let transport = MockFolderTransport()
        let isOwnerPaused = MutableBox(false)
        let isSyncPaused = MutableBox(false)
        let holdReason = MutableBox<FolderCloudHoldReason?>(.lowPower)

        let engine = FolderSourceEngine(directory: state, reader: reader)
        let source = FolderSource(
            engine: engine,
            reader: reader,
            transport: transport,
            ownerPaused: { isOwnerPaused.value },
            paired: { true },
            syncPaused: { isSyncPaused.value },
            serverURL: { "http://127.0.0.1:9999" },
            cloudFetchHoldReason: { holdReason.value },
            now: { tNow },
            runsLoop: false
        )

        guard case .added(let id) = await source.pickFolder(url: folder) else { return }
        await source.setDownloadsFromCloud(id: id, on: true)
        await source.confirmFolder(id: id)

        // Check every system hold reason blocks downloads and surfaces the hold reason on the snapshot.
        for reason in [FolderCloudHoldReason.lowPower, .meteredNetwork, .offline, .sleeping] {
            holdReason.value = reason
            await source.tick()
            #expect(reader.fetchedPaths.isEmpty)
            #expect(source.snapshot.folders.first(where: { $0.id == id })?.cloudHoldReason == reason)
        }

        // Clear system hold, verify whole-Mac pause, sync pause, and folder pause each block downloads.
        holdReason.value = nil
        isOwnerPaused.value = true
        await source.tick()
        #expect(reader.fetchedPaths.isEmpty)
        isOwnerPaused.value = false

        isSyncPaused.value = true
        await source.tick()
        #expect(reader.fetchedPaths.isEmpty)
        isSyncPaused.value = false

        await source.pauseFolder(id: id)
        await source.tick()
        #expect(reader.fetchedPaths.isEmpty)

        // Resume -> downloads and delivers cleanly!
        await source.resumeFolder(id: id)
        await source.tick()
        await source.waitForCloudReleases()
        #expect(reader.fetchedPaths == ["wait.md"])
        #expect(transport.deliveredUploads.flatMap(\.items).map(\.path) == ["wait.md"])
        #expect(source.snapshot.folders.first(where: { $0.id == id })?.cloudHoldReason == nil)
    }

    @Test @MainActor func cloudFailureSetsAsideFileAppliesBackoffAndRespectsBatchCap() async throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appendingPathComponent("Many", isDirectory: true)
        let state = base.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let clock = TestClock(Date(timeIntervalSince1970: 1_795_800_000))
        var placeholders: Set<String> = []
        for i in 0..<20 {
            let name = String(format: "f%02d.md", i)
            placeholders.insert(name)
            try writeFile(
                folder.appendingPathComponent(name),
                text: "file \(i)\n",
                modified: clock.now().addingTimeInterval(TimeInterval(-7_200 + i * 60))
            )
        }

        let reader = MockCloudReader(rootPath: folder.path, provider: .icloud, placeholderPaths: placeholders)
        // Newest file fails so it would stall everything without per-file set-aside.
        reader.failFetchPaths = ["f19.md"]
        let transport = MockFolderTransport()
        let engine = FolderSourceEngine(directory: state, reader: reader)
        let source = FolderSource(
            engine: engine,
            reader: reader,
            transport: transport,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            serverURL: { "http://127.0.0.1:9999" },
            now: { clock.now() },
            runsLoop: false
        )

        guard case .added(let id) = await source.pickFolder(url: folder) else { return }
        await source.setDownloadsFromCloud(id: id, on: true)
        await source.confirmFolder(id: id)

        // Tick 1: tries newest (f19.md), fails -> backs off globally for 2 min and sets f19.md aside for 30 min.
        await source.tick()
        #expect(reader.fetchedPaths == ["f19.md"])

        // Tick 2 (+60s, still in 2-min backoff): zero attempts.
        clock.advance(by: 60)
        await source.tick()
        #expect(reader.fetchedPaths == ["f19.md"])

        // Tick 3 (+130s, past 2-min backoff, inside 30-min set-aside): skips f19.md, downloads 16 newest remaining.
        clock.advance(by: 70)
        await source.tick()
        await source.waitForCloudReleases()
        let wave1 = Array(reader.fetchedPaths.dropFirst())
        #expect(wave1.count == FolderSourceWireConstants.maxCloudDownloadsPerCheck)
        #expect(wave1.first == "f18.md")
        #expect(!wave1.contains("f19.md"))

        // Tick 4 (+15s): downloads remaining 3 non-failed files (f02, f01, f00); f19 still set aside.
        clock.advance(by: 15)
        await source.tick()
        await source.waitForCloudReleases()
        let wave2 = Array(reader.fetchedPaths.dropFirst(1 + wave1.count))
        #expect(Set(wave2) == ["f02.md", "f01.md", "f00.md"])

        // After 30 minutes, f19.md leaves set-aside and succeeds when provider recovers.
        reader.failFetchPaths.removeAll()
        clock.advance(by: FolderSourceWireConstants.cloudFileRetrySeconds + 60)
        await source.tick()
        await source.waitForCloudReleases()
        #expect(reader.fetchedPaths.last == "f19.md")
        #expect(transport.deliveredUploads.flatMap(\.items).count == 20)
    }

    @Test(.timeLimit(.minutes(1))) @MainActor
    func cloudFetchThatHangsIsBoundedSetAsideAndReleasedWhenItLandsLate() async throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appendingPathComponent("Hang", isDirectory: true)
        let state = base.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let clock = TestClock(Date(timeIntervalSince1970: 1_795_800_000))
        try writeFile(folder.appendingPathComponent("a.md"), text: "older\n", modified: clock.now().addingTimeInterval(-7_200))
        try writeFile(folder.appendingPathComponent("b.md"), text: "newer\n", modified: clock.now().addingTimeInterval(-3_600))

        let reader = MockCloudReader(rootPath: folder.path, provider: .icloud, placeholderPaths: ["a.md", "b.md"])
        reader.hangFetchPaths = ["b.md"]
        let transport = MockFolderTransport()
        let engine = FolderSourceEngine(directory: state, reader: reader)
        let source = FolderSource(
            engine: engine,
            reader: reader,
            transport: transport,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            serverURL: { "http://127.0.0.1:9999" },
            now: { clock.now() },
            runsLoop: false,
            cloudFetchDeadline: 0.3
        )

        guard case .added(let id) = await source.pickFolder(url: folder) else { return }
        await source.setDownloadsFromCloud(id: id, on: true)
        await source.confirmFolder(id: id)

        // The newest file's provider never answers: the check still returns, and the file counts as failed.
        let started = ContinuousClock.now
        await source.tick()
        #expect(ContinuousClock.now - started < .seconds(5))
        #expect(reader.fetchedPaths == ["b.md"])

        // The provider finally delivers after we gave up: that copy is released again, not left behind.
        reader.hangRelease.signal()
        for _ in 0..<100 where reader.releasedCalls.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(reader.releasedCalls.map(\.path) == ["b.md"])

        // Past the 2 min backoff, b.md is still set aside, so the folder moves on to a.md.
        reader.hangFetchPaths.removeAll()
        clock.advance(by: FolderSourceWireConstants.cloudDownloadBackoffSeconds + 10)
        await source.tick()
        await source.waitForCloudReleases()
        #expect(reader.fetchedPaths == ["b.md", "a.md"])
    }

    @Test(arguments: [true, false]) @MainActor
    func aDownloadedLongTextIsReleasedOnceTheJournalSaysWhatItTakes(isChat: Bool) async throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appendingPathComponent("Long", isDirectory: true)
        let clock = TestClock(Date(timeIntervalSince1970: 1_795_800_000))
        let prose = String(repeating: "This is an ordinary sentence of prose in a long text.\n", count: 600)
        try writeFile(
            folder.appendingPathComponent("long.txt"), text: (isChat ? "User: hi\nAssistant: hello\n" : "") + prose,
            modified: clock.now().addingTimeInterval(-3_600)
        )
        let reader = MockCloudReader(rootPath: folder.path, provider: .icloud, placeholderPaths: ["long.txt"])
        let transport = MockFolderTransport()
        transport.supported.transcriptExtensions.insert("txt")
        transport.supported.fromJournal = true
        let address = MutableBox<String?>(nil)
        let source = FolderSource(
            engine: FolderSourceEngine(directory: base.appendingPathComponent("state", isDirectory: true), reader: reader),
            reader: reader,
            transport: transport,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            serverURL: { await address.value },
            now: { clock.now() },
            runsLoop: false
        )
        guard case .added(let id) = await source.pickFolder(url: folder) else {
            Issue.record("the folder is added")
            return
        }
        await source.setKinds(id: id, kinds: FolderKinds(transcripts: false, other: false))
        await source.setDownloadsFromCloud(id: id, on: true)
        await source.confirmFolder(id: id)
        await source.tick()
        await source.waitForCloudReleases()
        #expect(reader.fetchedPaths == ["long.txt"])
        #expect(reader.releasedCalls.isEmpty, "it is still to go")

        address.value = "http://127.0.0.1:9999"
        for _ in 0..<2 {
            clock.advance(by: 15)
            await source.tick()
            await source.waitForCloudReleases()
            #expect(transport.deliveredUploads.flatMap(\.items).map(\.kindHint) == (isChat ? [] : ["documents"]))
            #expect(reader.releasedCalls.map(\.path) == ["long.txt"])
        }
        #expect(reader.fetchedPaths == ["long.txt"], "it isn't downloaded again")
    }

    @Test @MainActor func cloudUnwantedDownloadReleasesWithoutLoopAndBoundedWhenUnpaired() async throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appendingPathComponent("Unwanted", isDirectory: true)
        let state = base.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let tNow = Date(timeIntervalSince1970: 1_795_800_000)
        try writeFile(folder.appendingPathComponent("config.json"), text: "{\"hello\":\"not-a-transcript\"}\n", modified: tNow.addingTimeInterval(-3_600))

        let reader = MockCloudReader(rootPath: folder.path, provider: .icloud, placeholderPaths: ["config.json"])
        let transport = MockFolderTransport()
        var supported = FolderSupportedList.defaults
        supported.transcriptExtensions = ["vtt", "srt", "json"]
        transport.supported = supported
        let engine = FolderSourceEngine(directory: state, reader: reader)
        await engine.setSupportedList(supported)

        let source = FolderSource(
            engine: engine,
            reader: reader,
            transport: transport,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            serverURL: { "http://127.0.0.1:9999" },
            now: { tNow },
            runsLoop: false
        )

        guard case .added(let id) = await source.pickFolder(url: folder) else { return }
        await source.setKinds(id: id, kinds: FolderKinds(notes: false, documents: false, transcripts: true, screenshots: false, photos: false, other: false))
        await source.setDownloadsFromCloud(id: id, on: true)
        await source.confirmFolder(id: id)

        // Tick 1: downloads config.json to inspect transcript layout -> not a transcript -> releases immediately!
        await source.tick()
        await source.waitForCloudReleases()
        #expect(reader.fetchedPaths == ["config.json"])
        #expect(reader.releasedCalls.map(\.path) == ["config.json"])
        #expect(transport.deliveredUploads.isEmpty)

        // Tick 2: does NOT re-download config.json in a loop!
        await source.tick()
        #expect(reader.fetchedPaths == ["config.json"])
        #expect(source.snapshot.folders.first(where: { $0.id == id })?.cloudWaiting == 0)

        // Unpaired bound: at most 16 unreleased downloads per folder while unpaired.
        let folder2 = base.appendingPathComponent("Unpaired", isDirectory: true)
        try FileManager.default.createDirectory(at: folder2, withIntermediateDirectories: true)
        var placeholders2: Set<String> = []
        for i in 0..<20 {
            let name = String(format: "u%02d.md", i)
            placeholders2.insert(name)
            try writeFile(folder2.appendingPathComponent(name), text: "unpaired \(i)\n", modified: tNow.addingTimeInterval(TimeInterval(-3_600 + i * 60)))
        }
        let reader2 = MockCloudReader(rootPath: folder2.path, provider: .icloud, placeholderPaths: placeholders2)
        let isPaired = MutableBox(false)
        let engine2 = FolderSourceEngine(directory: base.appendingPathComponent("state2"), reader: reader2)
        let source2 = FolderSource(
            engine: engine2,
            reader: reader2,
            transport: transport,
            ownerPaused: { false },
            paired: { isPaired.value },
            syncPaused: { false },
            serverURL: { "http://127.0.0.1:9999" },
            now: { tNow },
            runsLoop: false
        )
        guard case .added(let id2) = await source2.pickFolder(url: folder2) else { return }
        await source2.setDownloadsFromCloud(id: id2, on: true)
        await source2.confirmFolder(id: id2)

        await source2.tick()
        #expect(reader2.fetchedPaths.count == FolderSourceWireConstants.maxCloudDownloadsPerCheck)
        // Second tick while still unpaired must download ZERO more so SSD stays bounded.
        await source2.tick()
        #expect(reader2.fetchedPaths.count == FolderSourceWireConstants.maxCloudDownloadsPerCheck)

        // Once paired, the first 16 deliver and release, then the remaining 4 download.
        isPaired.value = true
        await source2.tick()
        await source2.waitForCloudReleases()
        await source2.tick()
        await source2.waitForCloudReleases()
        #expect(reader2.fetchedPaths.count == 20)
    }

    @Test func packagesAreSkippedAndLegacyTrackedPartsRetireWithoutRemovedEvents() async throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("Docs", isDirectory: true)
        let state = base.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)

        let t0 = Date(timeIntervalSince1970: 1_795_800_000)
        try writeFile(root.appendingPathComponent("sibling.md"), text: "normal file\n", modified: t0.addingTimeInterval(-3_600))
        try writeFile(root.appendingPathComponent("doc.rtfd/TXT.rtf"), text: "{\\rtf1 hello}", modified: t0.addingTimeInterval(-3_600))
        try writeFile(root.appendingPathComponent("doc.rtfd/image.png"), data: Data([0x89, 0x50, 0x4E, 0x47]), modified: t0.addingTimeInterval(-3_600))
        try writeFile(root.appendingPathComponent("deck.pages/index.xml"), text: "<deck/>", modified: t0.addingTimeInterval(-3_600))

        let reader = FolderSourceMacReader()
        let walk = reader.walk(rootPath: root.path, bookmark: nil)
        #expect(walk.status == .ok)
        #expect(walk.complete)
        #expect(walk.files.map(\.relativePath) == ["sibling.md"])
        #expect(Set(walk.packagePrefixes) == ["deck.pages", "doc.rtfd"])

        // Seed a legacy v1 ledger (with NO new cloud fields) containing previously tracked package parts
        // plus one unsent pending package-part event and a delivered sibling.
        let canonicalRoot = FolderSourceClassify.canonicalPath(root.path)
        let siblingStat = try FileManager.default.attributesOfItem(atPath: root.appendingPathComponent("sibling.md").path)
        let siblingSize = (siblingStat[.size] as? NSNumber)?.int64Value ?? 12
        let legacyLedger = """
        {
          "v": 1,
          "folders": [
            {
              "id": "docs-1234abcd",
              "path": "\(canonicalRoot)",
              "name": "Docs",
              "mode": "on",
              "returning": true,
              "widening": false,
              "kinds": { "notes": true, "documents": true, "transcripts": true, "screenshots": true, "photos": true, "other": true },
              "span": "last30Days",
              "backfillDone": 0,
              "deliveredTotal": 2,
              "fallbackToDetails": 0,
              "cantRead": 0,
              "files": {
                "sibling.md": {
                  "relPath": "sibling.md",
                  "device": 1,
                  "inode": 1,
                  "sizeBytes": \(siblingSize),
                  "modifiedMs": \(Int64(t0.addingTimeInterval(-3_600).timeIntervalSince1970 * 1000)),
                  "fileExtension": "md",
                  "kind": "notes",
                  "delivery": "content",
                  "deliveredToJournal": true,
                  "excludedBeforeSpan": false
                },
                "doc.rtfd/TXT.rtf": {
                  "relPath": "doc.rtfd/TXT.rtf",
                  "device": 1,
                  "inode": 2,
                  "sizeBytes": 12,
                  "modifiedMs": \(Int64(t0.addingTimeInterval(-3_600).timeIntervalSince1970 * 1000)),
                  "fileExtension": "rtf",
                  "kind": "other",
                  "delivery": "metadataOnly",
                  "deliveredToJournal": true,
                  "excludedBeforeSpan": false
                }
              },
              "pending": [
                {
                  "id": "ev-pkg-1",
                  "relPath": "doc.rtfd/image.png",
                  "verb": "added",
                  "kind": "photos",
                  "delivery": "content",
                  "eventMs": \(Int64(t0.addingTimeInterval(-3_600).timeIntervalSince1970 * 1000)),
                  "observedMs": \(Int64(t0.addingTimeInterval(-3_600).timeIntervalSince1970 * 1000)),
                  "atRFC3339": "2026-11-27T14:00:00Z",
                  "observedRFC3339": "2026-11-27T14:00:00Z",
                  "window": { "day": "2026-11-27", "segment": "168" },
                  "windowEndMs": \(Int64(t0.addingTimeInterval(-3_000).timeIntervalSince1970 * 1000)),
                  "isRevision": false,
                  "backfill": false,
                  "isFallbackDetailsOnly": false,
                  "tries": 0
                }
              ]
            }
          ]
        }
        """
        try Data(legacyLedger.utf8).write(to: state.appendingPathComponent("ledger.json"))

        let engine = FolderSourceEngine(directory: state, reader: reader)
        let initialSnap = await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready)
        #expect(initialSnap.folders.count == 1)
        #expect(!initialSnap.folders[0].downloadsFromCloud)

        // Scan retires both doc.rtfd/TXT.rtf and pending doc.rtfd/image.png silently with ZERO `.removed` events!
        await engine.scanAll(now: t0)
        #expect(await engine.nextDelivery(now: t0.addingTimeInterval(600), ownerPaused: false) == nil)

        // Deleting the package afterward STILL emits ZERO `.removed` events.
        try FileManager.default.removeItem(at: root.appendingPathComponent("doc.rtfd"))
        await engine.scanAll(now: t0.addingTimeInterval(10))
        #expect(await engine.nextDelivery(now: t0.addingTimeInterval(600), ownerPaused: false) == nil)

        // Deleting the real sibling file DOES emit `.removed`.
        try FileManager.default.removeItem(at: root.appendingPathComponent("sibling.md"))
        await engine.scanAll(now: t0.addingTimeInterval(20))
        let rem = try #require(await engine.nextDelivery(now: t0.addingTimeInterval(600), ownerPaused: false))
        #expect(rem.items.count == 1)
        #expect(rem.items[0].verb == .removed)
        #expect(rem.items[0].path == "sibling.md")
    }

    @Test @MainActor func cloudTurningOffReleasesInFlightAndEditedCopyStaysLocalAndDatalessRenamePreservesTracking() async throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appendingPathComponent("Lifecycle", isDirectory: true)
        let state = base.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let clock = TestClock(Date(timeIntervalSince1970: 1_795_800_000))
        try writeFile(folder.appendingPathComponent("stay-edited.md"), text: "v1\n", modified: clock.now().addingTimeInterval(-3_600))
        try writeFile(folder.appendingPathComponent("in-flight.md"), text: "flight\n", modified: clock.now().addingTimeInterval(-3_600))

        let reader = MockCloudReader(rootPath: folder.path, provider: .icloud, placeholderPaths: ["stay-edited.md", "in-flight.md"])
        let transport = MockFolderTransport()
        let isPaired = MutableBox(false)
        let engine = FolderSourceEngine(directory: state, reader: reader)
        let source = FolderSource(
            engine: engine,
            reader: reader,
            transport: transport,
            ownerPaused: { false },
            paired: { isPaired.value },
            syncPaused: { false },
            serverURL: { "http://127.0.0.1:9999" },
            now: { clock.now() },
            runsLoop: false
        )

        guard case .added(let id) = await source.pickFolder(url: folder) else { return }
        await source.setDownloadsFromCloud(id: id, on: true)
        await source.confirmFolder(id: id)

        // Download both while unpaired so both sit in pending with fetchedFromCloud = true.
        await source.tick()
        #expect(Set(reader.fetchedPaths) == ["stay-edited.md", "in-flight.md"])

        // Turn downloads OFF before delivery, AND edit stay-edited.md on disk!
        await source.setDownloadsFromCloud(id: id, on: false)
        clock.advance(by: 30)
        try writeFile(folder.appendingPathComponent("stay-edited.md"), text: "v2 edited by owner\n", modified: clock.now())

        // Pair and deliver: in-flight.md delivers AND releases even though toggle is now off;
        // stay-edited.md is NOT released because the owner edited it!
        isPaired.value = true
        clock.advance(by: 600)
        await source.tick()
        await source.waitForCloudReleases()
        #expect(reader.releasedCalls.map(\.path) == ["in-flight.md"])
        #expect(reader.placeholderPaths.contains("in-flight.md"))
        #expect(!reader.placeholderPaths.contains("stay-edited.md"))

        // Rename evicted in-flight.md while still a placeholder -> emits `.renamed` with zero download & zero `.removed`.
        let fetchesBeforeRename = reader.fetchedPaths.count
        try FileManager.default.moveItem(
            at: folder.appendingPathComponent("in-flight.md"),
            to: folder.appendingPathComponent("renamed-cloud.md")
        )
        reader.placeholderPaths.remove("in-flight.md")
        reader.placeholderPaths.insert("renamed-cloud.md")
        clock.advance(by: 10)
        await source.tick()
        clock.advance(by: 400)
        await source.tick()
        #expect(reader.fetchedPaths.count == fetchesBeforeRename)
        let verbsForMove = transport.deliveredUploads.flatMap(\.items).filter { $0.path == "renamed-cloud.md" || ($0.path == "in-flight.md" && $0.verb == .removed) }
        #expect(verbsForMove.count == 1)
        #expect(verbsForMove[0].verb == .renamed)
        #expect(verbsForMove[0].previousPath == "in-flight.md")
    }

    @Test @MainActor func cloudRepairExternalEvictionFutureTimestampAndMidFlightTurnOffAreSafe() async throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appendingPathComponent("EdgeCases", isDirectory: true)
        let state = base.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let clock = TestClock(Date(timeIntervalSince1970: 1_795_800_000))
        // Include a cloud photo, a cloud note, and a future-dated cloud note.
        try writeFile(folder.appendingPathComponent("photo.png"), data: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]), modified: clock.now().addingTimeInterval(-3_600))
        try writeFile(folder.appendingPathComponent("note.md"), text: "re-pair note\n", modified: clock.now().addingTimeInterval(-3_600))
        try writeFile(folder.appendingPathComponent("future.md"), text: "clock skew note\n", modified: clock.now().addingTimeInterval(3_600))

        let reader = MockCloudReader(rootPath: folder.path, provider: .icloud, placeholderPaths: ["photo.png", "note.md", "future.md"])
        let transport = MockFolderTransport()
        let isPaired = MutableBox(true)
        let engine = FolderSourceEngine(directory: state, reader: reader)
        let source = FolderSource(
            engine: engine,
            reader: reader,
            transport: transport,
            ownerPaused: { false },
            paired: { isPaired.value },
            syncPaused: { false },
            serverURL: { "http://127.0.0.1:9999" },
            now: { clock.now() },
            runsLoop: false
        )

        guard case .added(let id) = await source.pickFolder(url: folder) else { return }
        await source.setDownloadsFromCloud(id: id, on: true)
        await source.confirmFolder(id: id)

        // 1. Future-dated cloud file downloads, settles immediately (clamped to now), delivers after window closes, and releases!
        await source.tick()
        clock.advance(by: 400)
        await source.tick()
        await source.waitForCloudReleases()
        let firstDelivered = Set(transport.deliveredUploads.flatMap(\.items).map(\.path))
        #expect(firstDelivered == ["photo.png", "note.md", "future.md"])
        #expect(reader.placeholderPaths.isSuperset(of: ["photo.png", "note.md", "future.md"]))

        // 2. Re-pair (`restartFirstSetup`) clears stale hashes and re-delivers both cloud note AND cloud photo without looping!
        transport.deliveredUploads.removeAll()
        reader.fetchedPaths.removeAll()
        await source.restartFirstSetup()
        await source.selectSpan(id: id, span: .allOfIt)
        await source.confirmFolder(id: id)
        await source.tick()
        clock.advance(by: 400)
        await source.tick()
        await source.waitForCloudReleases()
        let repairedDelivered = Set(transport.deliveredUploads.flatMap(\.items).map(\.path))
        #expect(repairedDelivered == ["photo.png", "note.md", "future.md"])
        let fetchesAfterRepair = reader.fetchedPaths.count
        await source.tick()
        #expect(reader.fetchedPaths.count == fetchesAfterRepair)

        // 3. External eviction of all 16 downloaded files while unpaired must NOT deadlock headroom!
        let folder2 = base.appendingPathComponent("DeadlockCheck", isDirectory: true)
        try FileManager.default.createDirectory(at: folder2, withIntermediateDirectories: true)
        var placeholders2: Set<String> = []
        for i in 0..<16 {
            let name = String(format: "d%02d.md", i)
            placeholders2.insert(name)
            try writeFile(folder2.appendingPathComponent(name), text: "item \(i)\n", modified: clock.now().addingTimeInterval(-3_600))
        }
        let reader2 = MockCloudReader(rootPath: folder2.path, provider: .icloud, placeholderPaths: placeholders2)
        let transport2 = MockFolderTransport()
        let isPaired2 = MutableBox(false)
        let engine2 = FolderSourceEngine(directory: base.appendingPathComponent("state-deadlock"), reader: reader2)
        let source2 = FolderSource(
            engine: engine2,
            reader: reader2,
            transport: transport2,
            ownerPaused: { false },
            paired: { isPaired2.value },
            syncPaused: { false },
            serverURL: { "http://127.0.0.1:9999" },
            now: { clock.now() },
            runsLoop: false
        )
        guard case .added(let id2) = await source2.pickFolder(url: folder2) else { return }
        await source2.setDownloadsFromCloud(id: id2, on: true)
        await source2.confirmFolder(id: id2)
        await source2.tick()
        #expect(reader2.fetchedPaths.count == 16)

        // Simulate macOS Optimize Mac Storage evicting all 16 files before delivery!
        reader2.placeholderPaths = placeholders2
        isPaired2.value = true
        await source2.tick()
        await source2.waitForCloudReleases()
        #expect(transport2.deliveredUploads.flatMap(\.items).count == 16)

        // 4. Mid-flight turnOffFolder releases a download that finishes after the folder turned off.
        let folder3 = base.appendingPathComponent("MidFlight", isDirectory: true)
        try FileManager.default.createDirectory(at: folder3, withIntermediateDirectories: true)
        let mfFile = folder3.appendingPathComponent("late.md")
        try writeFile(mfFile, text: "late\n", modified: clock.now().addingTimeInterval(-3_600))
        let reader3 = MockCloudReader(rootPath: folder3.path, provider: .icloud, placeholderPaths: [])
        let engine3 = FolderSourceEngine(directory: base.appendingPathComponent("state-mf"), reader: reader3)
        guard case .added(let id3) = await engine3.checkAndAddFolder(rawPath: folder3.path, overlapContext: .init()) else { return }
        _ = await engine3.confirmFolder(id: id3, now: clock.now())
        _ = await engine3.turnOffFolder(id: id3)
        var st = stat()
        #expect(lstat(mfFile.path, &st) == 0)
        let modMs = Int64(st.st_mtimespec.tv_sec) * 1000 + Int64(st.st_mtimespec.tv_nsec) / 1_000_000
        let accepted = await engine3.recordCloudFetched(
            folderID: id3,
            expectedRootPath: FolderSourceClassify.canonicalPath(folder3.path),
            relPath: "late.md",
            absPath: mfFile.path,
            bookmark: nil,
            sizeBytes: Int64(st.st_size),
            modifiedMs: modMs
        )
        #expect(!accepted)
        await engine3.waitForCloudReleases()
        #expect(reader3.releasedCalls.map(\.path) == ["late.md"])
    }

    @Test func folderSyncConvertsHEICPhotosToJPEGAndHEICScreenshotsToPNG() async throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appendingPathComponent("MixedImages", isDirectory: true)
        let state = base.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        // Generate a real HEIC image with EXIF capture date and orientation = 6.
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil,
            width: 32,
            height: 24,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(CGColor(red: 0.15, green: 0.55, blue: 0.85, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
        let cgImage = try #require(ctx.makeImage())
        let heicOut = NSMutableData()
        let dst = try #require(CGImageDestinationCreateWithData(heicOut as CFMutableData, UTType.heic.identifier as CFString, 1, nil))
        let exifProps: [CFString: Any] = [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:12:01 09:45:00"],
        ]
        CGImageDestinationAddImage(dst, cgImage, exifProps as CFDictionary)
        #expect(CGImageDestinationFinalize(dst))
        let heicBytes = heicOut as Data
        #expect(ScreenshotBytes.kind(header: heicBytes) == .heic)

        let tFile = Date(timeIntervalSince1970: 1_795_800_000)
        let tNow = tFile.addingTimeInterval(600)

        let photoURL = folder.appendingPathComponent("vacation.heic")
        try heicBytes.write(to: photoURL)
        try FileManager.default.setAttributes([.modificationDate: tFile], ofItemAtPath: photoURL.path)

        let shotURL = folder.appendingPathComponent("capture.heic")
        try heicBytes.write(to: shotURL)
        let plistTrue = try PropertyListSerialization.data(fromPropertyList: true, format: .binary, options: 0)
        let rc = plistTrue.withUnsafeBytes { buf in
            setxattr(shotURL.path, ScreenshotMac.screenCaptureAttribute, buf.baseAddress, buf.count, 0, 0)
        }
        #expect(rc == 0)
        try FileManager.default.setAttributes([.modificationDate: tFile], ofItemAtPath: shotURL.path)

        let reader = FolderSourceMacReader()
        let engine = FolderSourceEngine(directory: state, reader: reader, timeZone: { TimeZone(secondsFromGMT: 0)! })
        guard case .added(let id) = await engine.checkAndAddFolder(rawPath: folder.path, overlapContext: .init()) else {
            Issue.record("expected folder to be added")
            return
        }
        _ = await engine.selectSpan(id: id, span: .allOfIt)
        #expect(await engine.confirmFolder(id: id, now: tNow))

        let upload = try #require(await engine.nextDelivery(now: tNow, ownerPaused: false))
        let photoItem = try #require(upload.items.first { $0.path == "vacation.heic" })
        let shotItem = try #require(upload.items.first { $0.path == "capture.heic" })
        #expect(photoItem.kindHint == "photos")
        #expect(photoItem.imageConversion == .jpeg)
        #expect(shotItem.kindHint == "screenshots")
        #expect(shotItem.imageConversion == .png)

        let canonicalRoot = FolderSourceClassify.canonicalPath(folder.path)
        let stagedPhotoURL = base.appendingPathComponent("staged_photo.jpg")
        let stagedPhoto = reader.stageFile(
            sourcePath: try #require(photoItem.sourcePath),
            canonicalRoot: canonicalRoot,
            destinationURL: stagedPhotoURL,
            expectedSHA256: photoItem.expectedSHA256,
            imageConversion: photoItem.imageConversion,
            maxImagePixels: FolderSourceWireConstants.maxImagePixels,
            maxBytes: FolderSourceWireConstants.maxContentBytes
        )
        if case .ready(_, _, let ext) = stagedPhoto {
            #expect(ext == "jpg")
            let jpgData = try Data(contentsOf: stagedPhotoURL)
            #expect(ScreenshotBytes.kind(header: jpgData) == .jpeg)
            let src = try #require(CGImageSourceCreateWithData(jpgData as CFData, nil))
            let props = try #require(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])
            let exif = try #require(props[kCGImagePropertyExifDictionary] as? [CFString: Any])
            #expect(exif[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:12:01 09:45:00")
            #expect((props[kCGImagePropertyOrientation] as? NSNumber)?.intValue == 6)
        } else {
            Issue.record("expected HEIC photo to stage as JPEG, got \(stagedPhoto)")
        }

        let stagedShotURL = base.appendingPathComponent("staged_shot.png")
        let stagedShot = reader.stageFile(
            sourcePath: try #require(shotItem.sourcePath),
            canonicalRoot: canonicalRoot,
            destinationURL: stagedShotURL,
            expectedSHA256: shotItem.expectedSHA256,
            imageConversion: shotItem.imageConversion,
            maxImagePixels: FolderSourceWireConstants.maxImagePixels,
            maxBytes: FolderSourceWireConstants.maxContentBytes
        )
        if case .ready(_, _, let ext) = stagedShot {
            #expect(ext == "png")
            let pngData = try Data(contentsOf: stagedShotURL)
            #expect(ScreenshotBytes.kind(header: pngData) == .png)
        } else {
            Issue.record("expected HEIC screenshot to stage as PNG, got \(stagedShot)")
        }

        // Verify prepareJPEG rejects oversized pixel counts and PDFs masquerading as photos.
        let overLimitDest = base.appendingPathComponent("overlimit.jpg")
        #expect(ScreenshotPrepare.prepareJPEG(source: photoURL, destination: overLimitDest, maxBytes: 1_000_000, maxPixels: 100) == .overLimit)
        #expect(!FileManager.default.fileExists(atPath: overLimitDest.path))

        let fakePDFURL = base.appendingPathComponent("fake.heic")
        try Data("%PDF-1.7\n%fake\n".utf8).write(to: fakePDFURL)
        let pdfDest = base.appendingPathComponent("fake.jpg")
        #expect(ScreenshotPrepare.prepareJPEG(source: fakePDFURL, destination: pdfDest) == .undecodable)
        #expect(!FileManager.default.fileExists(atPath: pdfDest.path))

        // Verify extension/kind routing table directly.
        let defaults = FolderSupportedList.defaults
        for ext in ["heic", "heif", "tif", "tiff", "gif", "bmp"] {
            #expect(defaults.imageConversion(for: .photos, extension: ext) == .jpeg)
            #expect(defaults.imageConversion(for: .screenshots, extension: ext) == .png)
            #expect(defaults.imageConversion(for: .documents, extension: ext) == .none)
            #expect(defaults.imageConversion(for: .other, extension: ext) == .none)
        }
        for ext in ["jpg", "jpeg", "png", "webp"] {
            #expect(defaults.imageConversion(for: .photos, extension: ext) == .none)
            #expect(defaults.imageConversion(for: .screenshots, extension: ext) == .none)
        }
    }

    private func setAsideLedgers(in directory: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("ledger.unreadable-") }
    }

    @Test(arguments: ["corrupt", "version"])
    func anUnusableLedgerIsKeptAsideByTheNextFolderNotReplaced(cause: String) async throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appendingPathComponent("Notes", isDirectory: true)
        let stateDir = base.appendingPathComponent("state", isDirectory: true)
        for url in [folder, stateDir] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        let ledgerURL = stateDir.appendingPathComponent("ledger.json")
        let original = Data((cause == "corrupt" ? #"{"v":1,"folders":[{"id":"# : #"{"v":\#(cause == "version" ? 99 : 1),"folders":[]}"#).utf8)
        try original.write(to: ledgerURL)

        // Reading alone changes nothing on disk.
        let engine = FolderSourceEngine(directory: stateDir)
        #expect(try setAsideLedgers(in: stateDir).isEmpty)

        guard case .added(let id) = await engine.checkAndAddFolder(rawPath: folder.path, overlapContext: .init()) else {
            Issue.record("expected folder to be added")
            return
        }
        let kept = try setAsideLedgers(in: stateDir)
        #expect(kept.count == 1)
        let keptURL = try #require(kept.first)
        #expect(try Data(contentsOf: keptURL) == original)
        #expect(try String(contentsOf: ledgerURL, encoding: .utf8).contains(id))
    }

    /// Fails either the move that keeps the old ledger or the one that publishes the new one, for
    /// as long as the `block` file exists. Everything else stays writable and replaceable.
    @Test(arguments: ["keep", "publish"])
    func anUnreadLedgerSurvivesAFailedMoveAndIsKeptByTheNextSave(failing: String) async throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let stateDir = base.appendingPathComponent("state", isDirectory: true)
        let first = base.appendingPathComponent("First", isDirectory: true)
        let second = base.appendingPathComponent("Second", isDirectory: true)
        for url in [stateDir, first, second] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        let ledgerURL = stateDir.appendingPathComponent("ledger.json")
        let original = Data("not a ledger".utf8)
        try original.write(to: ledgerURL)
        let block = base.appendingPathComponent("block")
        try Data().write(to: block)

        let engine = FolderSourceEngine(directory: stateDir, moveFile: { source, destination in
            let keeping = destination.lastPathComponent.hasPrefix("ledger.unreadable-")
            let publishing = destination.lastPathComponent == "ledger.json"
                && !source.lastPathComponent.hasPrefix("ledger.unreadable-")
            if FileManager.default.fileExists(atPath: block.path), failing == "keep" ? keeping : publishing {
                throw CocoaError(.fileWriteNoPermission)
            }
            try FileManager.default.moveItem(at: source, to: destination)
        })
        #expect(await engine.checkAndAddFolder(rawPath: first.path, overlapContext: .init()) == .notSaved)
        #expect(try Data(contentsOf: ledgerURL) == original)
        #expect(try setAsideLedgers(in: stateDir).isEmpty)

        try FileManager.default.removeItem(at: block)
        _ = await engine.checkAndAddFolder(rawPath: second.path, overlapContext: .init())
        let kept = try setAsideLedgers(in: stateDir)
        #expect(kept.count == 1)
        #expect(try Data(contentsOf: #require(kept.first)) == original)
        #expect(try Data(contentsOf: ledgerURL) != original)
    }

    @Test func aMissingOrVanishedLedgerSavesWithNothingSetAside() async throws {
        for vanished in [false, true] {
            let base = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: base) }
            let folder = base.appendingPathComponent("Notes", isDirectory: true)
            let stateDir = base.appendingPathComponent("state", isDirectory: true)
            for url in [folder, stateDir] {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            }
            let ledgerURL = stateDir.appendingPathComponent("ledger.json")
            if vanished { try Data("not a ledger".utf8).write(to: ledgerURL) }
            let engine = FolderSourceEngine(directory: stateDir)
            if vanished { try FileManager.default.removeItem(at: ledgerURL) }
            _ = await engine.checkAndAddFolder(rawPath: folder.path, overlapContext: .init())
            #expect(FileManager.default.fileExists(atPath: ledgerURL.path))
            #expect(try setAsideLedgers(in: stateDir).isEmpty)
        }
    }

    @Test func settingUpFolderWithAccessAttentionStaysSettingUpWhileConfirmedFolderNeedsAttention() async throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appendingPathComponent("Notes", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let stateDir = base.appendingPathComponent("state", isDirectory: true)
        let engine = FolderSourceEngine(directory: stateDir)
        guard case .added(let id) = await engine.checkAndAddFolder(rawPath: folder.path, overlapContext: .init()) else {
            Issue.record("expected folder to be added")
            return
        }
        // Simulate access loss while still in mode == .settingUp (unconfirmed).
        let ledgerURL = stateDir.appendingPathComponent("ledger.json")
        var raw = try #require(
            JSONSerialization.jsonObject(with: Data(contentsOf: ledgerURL)) as? [String: Any]
        )
        var folders = try #require(raw["folders"] as? [[String: Any]])
        let idx = try #require(folders.firstIndex { ($0["id"] as? String) == id })
        folders[idx]["mode"] = FolderMode.settingUp.rawValue
        folders[idx]["attention"] = FolderAttention.accessOff.rawValue
        raw["folders"] = folders
        try JSONSerialization.data(withJSONObject: raw).write(to: ledgerURL, options: .atomic)

        let reloadedSettingUp = FolderSourceEngine(directory: stateDir)
        let settingUpSnap = await reloadedSettingUp.snapshot(
            paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready
        )
        #expect(settingUpSnap.folders.first?.state == .settingUp)
        #expect(settingUpSnap.state == .settingUp)

        // Once confirmed (mode == .on), the exact same .accessOff attention surfaces .needsAttention.
        folders[idx]["mode"] = FolderMode.on.rawValue
        raw["folders"] = folders
        try JSONSerialization.data(withJSONObject: raw).write(to: ledgerURL, options: .atomic)
        let reloadedOn = FolderSourceEngine(directory: stateDir)
        let onSnap = await reloadedOn.snapshot(
            paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready
        )
        #expect(onSnap.folders.first?.state == .needsAttention)
        #expect(onSnap.state == .needsAttention)
    }

    @Test @MainActor func folderSourceParksWhenEmptyOrAllOffAndGatesPendingPhotoTurnOffsOnConnectivity() async throws {
        final class PhotoTurnOffTransport: FolderSourceTransport, @unchecked Sendable {
            private let lock = NSLock()
            private var caps: [String] = ["folder", "folder_photos_v2"]
            private var turnOffFail = true

            func setCaps(_ next: [String]) { lock.withLock { caps = next } }
            func setTurnOffFail(_ next: Bool) { lock.withLock { turnOffFail = next } }

            func capabilities(serverURL: String) async throws -> [String] { lock.withLock { caps } }
            func fetchSupported(serverURL: String) async throws -> FolderSupportedList { .defaults }
            func fetchFacets(serverURL: String) async throws -> [FolderFacet] { [] }
            func fetchEstimate(serverURL: String, request: FolderEstimateRequest) async throws -> FolderBackfillEstimate {
                FolderBackfillEstimate(items: 0, contentItems: 0)
            }
            func sendSegment(
                _ upload: FolderSegmentUpload,
                reader: any FolderSystemReading,
                supported: FolderSupportedList,
                serverURL: String,
                isCurrent: @Sendable () async -> Bool
            ) async -> FolderDeliveryAnswer { .delivered() }
            func postFolderPhotoConfigure(_ request: FolderPhotoConfigureRequest, serverURL: String) async -> FolderPhotoHTTPResult<PhotoCollectionStatus> {
                if lock.withLock({ turnOffFail }) {
                    return .retryable(statusCode: 503, retryAfterMs: nil)
                }
                return .ok(PhotoCollectionStatus(
                    collection: .folder(deviceCID: "dev-test", folderID: request.folderID),
                    state: "off",
                    substate: "turned_off"
                ))
            }
        }

        // 1. 0 folders and no pending photo turn-offs: parks and emits 0 unchanged snapshot invalidations.
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let emptyStateDir = base.appendingPathComponent("empty-state", isDirectory: true)
        let emptyEngine = FolderSourceEngine(directory: emptyStateDir)
        let emptySource = FolderSource(
            engine: emptyEngine,
            transport: MockFolderTransport(),
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            serverURL: { "http://127.0.0.1:5015" }
        )
        await emptySource.start()
        for _ in 0..<40 {
            if emptySource.workerLastScheduleForTesting != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(emptySource.workerLastScheduleForTesting == .park)

        let beforeUpdate = emptySource.workerTurnCountForTesting
        let app = AppState.forSnapshot()
        app.terminationDrainer = RecoveryDrainer()
        app.folderSource = emptySource
        await app.appQuitCoordinator.prepareForUpdaterInstall()
        await app.recoverAfterFailedUpdaterInstall()
        try await waitUntil { emptySource.workerTurnCountForTesting > beforeUpdate }
        #expect(emptySource.workerLastScheduleForTesting == .park)

        let invalidations = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking {
            _ = emptySource.snapshot
        } onChange: {
            invalidations.withLock { $0 += 1 }
        }
        let turnsBefore = emptySource.workerTurnCountForTesting
        emptySource.nudge()
        for _ in 0..<40 {
            if emptySource.workerTurnCountForTesting > turnsBefore { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(invalidations.withLock { $0 } == 0)
        #expect(emptySource.workerLastScheduleForTesting == .park)
        await emptySource.shutdown()

        // 2. 0 folders with pending photo turn-off: polls when connected + supported, parks when offline or unsupported.
        let turnOffStateDir = base.appendingPathComponent("turnoff-state", isDirectory: true)
        try FileManager.default.createDirectory(at: turnOffStateDir, withIntermediateDirectories: true)
        try Data(#"{"v":1,"folders":[],"pendingPhotoTurnOffs":["removed-folder-1"]}"#.utf8)
            .write(to: turnOffStateDir.appendingPathComponent("ledger.json"))
        let photoTransport = PhotoTurnOffTransport()
        let isPaired = OSAllocatedUnfairLock(initialState: false)
        let turnOffEngine = FolderSourceEngine(directory: turnOffStateDir)
        let turnOffSource = FolderSource(
            engine: turnOffEngine,
            transport: photoTransport,
            ownerPaused: { false },
            paired: { isPaired.withLock { $0 } },
            syncPaused: { false },
            serverURL: { isPaired.withLock { $0 } ? "http://127.0.0.1:5015" : nil }
        )
        await turnOffSource.start()
        for _ in 0..<40 {
            if turnOffSource.workerLastScheduleForTesting != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        // Offline / unpaired with pending photo turn-off MUST park (no 15 s offline spin).
        #expect(turnOffSource.workerLastScheduleForTesting == .park)

        // Connected with folder_photos_v2 capability + transient 503 keeps polling to drain turn-off.
        isPaired.withLock { $0 = true }
        let turnsBeforeConnect = turnOffSource.workerTurnCountForTesting
        turnOffSource.nudge()
        for _ in 0..<40 {
            if turnOffSource.workerTurnCountForTesting > turnsBeforeConnect { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(turnOffSource.workerLastScheduleForTesting == .after(.seconds(15)))

        // Once turn-off succeeds, pendingPhotoTurnOffs clears and worker parks.
        photoTransport.setTurnOffFail(false)
        let turnsBeforeDrain = turnOffSource.workerTurnCountForTesting
        turnOffSource.nudge()
        for _ in 0..<40 {
            if turnOffSource.workerTurnCountForTesting > turnsBeforeDrain { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(turnOffSource.workerLastScheduleForTesting == .park)
        await turnOffSource.shutdown()

        // 3. Pending photo turn-off with journal lacking folder_photos_v2 parks instead of spinning.
        let unsupportedStateDir = base.appendingPathComponent("unsupported-turnoff-state", isDirectory: true)
        try FileManager.default.createDirectory(at: unsupportedStateDir, withIntermediateDirectories: true)
        try Data(#"{"v":1,"folders":[],"pendingPhotoTurnOffs":["removed-folder-2"]}"#.utf8)
            .write(to: unsupportedStateDir.appendingPathComponent("ledger.json"))
        let unsupportedTransport = PhotoTurnOffTransport()
        unsupportedTransport.setCaps(["folder"])
        let unsupportedSource = FolderSource(
            engine: FolderSourceEngine(directory: unsupportedStateDir),
            transport: unsupportedTransport,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            serverURL: { "http://127.0.0.1:5015" }
        )
        await unsupportedSource.start()
        for _ in 0..<40 {
            if unsupportedSource.workerLastScheduleForTesting != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(unsupportedSource.workerLastScheduleForTesting == .park)
        await unsupportedSource.shutdown()

        // 4. Configured folder turned off (all folders .off) parks cleanly.
        let offFolderDir = base.appendingPathComponent("off-folder-content", isDirectory: true)
        try FileManager.default.createDirectory(at: offFolderDir, withIntermediateDirectories: true)
        let offStateDir = base.appendingPathComponent("off-folder-state", isDirectory: true)
        let offEngine = FolderSourceEngine(directory: offStateDir)
        let offSource = FolderSource(
            engine: offEngine,
            transport: MockFolderTransport(),
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            serverURL: { "http://127.0.0.1:5015" }
        )
        await offSource.start()
        for _ in 0..<40 {
            if offSource.workerTurnCountForTesting >= 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard case .added(let offFolderID) = await offEngine.checkAndAddFolder(rawPath: offFolderDir.path, overlapContext: .init()) else {
            Issue.record("expected folder add to succeed")
            return
        }
        _ = await offEngine.confirmFolder(id: offFolderID, now: Date())
        _ = await offEngine.turnOffFolder(id: offFolderID)
        let turnsBeforeOff = offSource.workerTurnCountForTesting
        offSource.nudge()
        for _ in 0..<40 {
            if offSource.workerTurnCountForTesting > turnsBeforeOff { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(offSource.snapshot.folders.count == 1)
        #expect(offSource.snapshot.folders.first?.mode == .off)
        #expect(offSource.workerLastScheduleForTesting == .park)
        await offSource.shutdown()
    }

    @Test @MainActor func folderSourceTickDefersServerURLWhenAllFoldersOffAndCallsItWhenActive() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("folder-defer-url-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let contentDir = base.appendingPathComponent("content", isDirectory: true)
        try FileManager.default.createDirectory(at: contentDir, withIntermediateDirectories: true)
        let stateDir = base.appendingPathComponent("state", isDirectory: true)
        let engine = FolderSourceEngine(directory: stateDir)
        let transport = MockFolderTransport()
        let urlCalls = OSAllocatedUnfairLock(initialState: 0)
        let source = FolderSource(
            engine: engine,
            transport: transport,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            serverURL: {
                urlCalls.withLock { $0 += 1 }
                return "http://127.0.0.1:5015"
            },
            runsLoop: false
        )

        // No folders -> 0 serverURL() calls and 0 /api/system/status calls.
        #expect(await engine.hasWorkNeedingServer() == false)
        await source.tick()
        #expect(urlCalls.withLock { $0 } == 0)
        #expect(transport.capabilityCalls == 0)

        // Folder turned OFF -> still 0 serverURL() calls.
        guard case .added(let id) = await engine.checkAndAddFolder(rawPath: contentDir.path, overlapContext: .init()) else {
            Issue.record("expected add to succeed")
            return
        }
        _ = await engine.confirmFolder(id: id, now: Date())
        _ = await engine.turnOffFolder(id: id)
        #expect(await engine.hasWorkNeedingServer() == false)
        await source.tick()
        #expect(urlCalls.withLock { $0 } == 0)
        #expect(transport.capabilityCalls == 0)

        // Positive twin 1: turning folder back ON calls serverURL() and capabilities().
        _ = await engine.turnOnFolder(id: id)
        #expect(await engine.hasWorkNeedingServer() == true)
        await source.tick()
        #expect(urlCalls.withLock { $0 } == 1)
        #expect(transport.capabilityCalls == 1)

        // Positive twin 2: 0 active folders with a pending photo turn-off still calls serverURL().
        let turnOffStateDir = base.appendingPathComponent("defer-turnoff-state", isDirectory: true)
        try FileManager.default.createDirectory(at: turnOffStateDir, withIntermediateDirectories: true)
        try Data(#"{"v":1,"folders":[],"pendingPhotoTurnOffs":["removed-folder-1"]}"#.utf8)
            .write(to: turnOffStateDir.appendingPathComponent("ledger.json"))
        let turnOffEngine = FolderSourceEngine(directory: turnOffStateDir)
        let turnOffURLCalls = OSAllocatedUnfairLock(initialState: 0)
        let turnOffSource = FolderSource(
            engine: turnOffEngine,
            transport: MockFolderTransport(),
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            serverURL: {
                turnOffURLCalls.withLock { $0 += 1 }
                return "http://127.0.0.1:5015"
            },
            runsLoop: false
        )
        #expect(await turnOffEngine.hasWorkNeedingServer() == true)
        await turnOffSource.tick()
        #expect(turnOffURLCalls.withLock { $0 } == 1)
    }

    // MARK: - Bulk scan and queue parity tests

    private final class SyntheticFolderReader: FolderSystemReading, @unchecked Sendable {
        private let lock = NSLock()
        private let base = FolderSourceMacReader()
        var walksByRoot: [String: FolderWalkResult] = [:]
        var readHandlers: [String: FolderFileReadResult?] = [:]
        var probeHandlers: [String: FolderFileProbe?] = [:]
        var defaultProbe: FolderFileProbe = FolderFileProbe(isRegular: true, isSymlink: false, isDataless: false)
        var readAndHashCounts: [String: Int] = [:]
        var onReadAndHash: (@Sendable (String) -> Void)?

        func homePath() -> String { base.homePath() }
        func checkFolderAccess(path: String) -> FolderWalkResult.RootStatus { .ok }
        func isThirdPartyStoragePath(_ path: String) -> Bool { false }
        func isPackageDirectory(_ path: String) -> Bool { false }
        func isPackageDirectory(path: String, bookmark: Data?) -> Bool { false }
        func cloudProvider(for path: String) -> FolderCloudProvider { .none }
        func walk(rootPath: String, bookmark: Data?) -> FolderWalkResult {
            lock.withLock { walksByRoot[rootPath] ?? FolderWalkResult() }
        }
        func walk(rootPath: String, bookmark: Data?, includeSoftwarePackages: Bool) -> FolderWalkResult {
            walk(rootPath: rootPath, bookmark: bookmark)
        }
        func probeFile(path: String, rootPath: String, bookmark: Data?) -> FolderFileProbe? {
            lock.withLock {
                if let explicit = probeHandlers[path] { return explicit }
                return defaultProbe
            }
        }
        func readMetadata(path: String, canonicalRoot: String, isImage: Bool) -> (isScreenshot: Bool, platform: FolderPlatformMetadata?) {
            (false, nil)
        }
        func canOpen(path: String, canonicalRoot: String) -> Bool { true }
        func readAndHash(
            path: String,
            canonicalRoot: String,
            expectedDevice: UInt64?,
            expectedInode: UInt64?,
            maxInlineBytes: Int?
        ) -> FolderFileReadResult? {
            let (hook, result): ((@Sendable (String) -> Void)?, FolderFileReadResult?) = lock.withLock {
                readAndHashCounts[path, default: 0] += 1
                let h = onReadAndHash
                if let explicit = readHandlers[path] { return (h, explicit) }
                let bytes = Data("body-\(path)".utf8)
                return (h, FolderFileReadResult(
                    sha256: "hash-\(path)",
                    sizeBytes: Int64(bytes.count),
                    inlineData: maxInlineBytes != nil ? bytes : nil
                ))
            }
            hook?(path)
            return result
        }

        func readCount(for path: String) -> Int {
            lock.withLock { readAndHashCounts[path, default: 0] }
        }
        func stageFile(
            sourcePath: String, canonicalRoot: String, destinationURL: URL,
            expectedSHA256: String?, imageConversion: FolderImageConversion, maxImagePixels: Int64, maxBytes: Int64
        ) -> FolderStagedFileResult {
            .ready(sha256: expectedSHA256 ?? "staged-sha", sizeBytes: 32, finalExtension: (sourcePath as NSString).pathExtension)
        }
    }

    private struct DecodedFolderLedger: Codable {
        var v: Int
        var folders: [FolderSourceEngine.FolderRecord]
    }

    private func makeSyntheticPending(
        folderID: String = "f1",
        relPath: String,
        previousPath: String? = nil,
        verb: FolderActivityVerb,
        kind: FolderFileKind = .notes,
        delivery: FolderDeliveryMode = .metadataOnly,
        eventMs: Int64,
        inlineNoteText: String? = nil,
        contentHash: String? = nil,
        fileExtension: String? = "md",
        sizeBytes: Int64? = 32
    ) -> FolderSourceEngine.PendingEvent {
        let tz = TimeZone(identifier: "UTC")!
        let stamp = ObsidianStamp(milliseconds: eventMs, timeZone: tz)
        let windowSecs = FolderSourceWireConstants.windowSeconds
        let localWallSec = stamp.epochSeconds + Int64(stamp.offsetSeconds)
        let rem = ((localWallSec % windowSecs) + windowSecs) % windowSecs
        let winEnd = (stamp.epochSeconds + (windowSecs - rem)) * 1000
        return FolderSourceEngine.PendingEvent(
            id: "\(folderID)|\(relPath)|\(verb.rawValue)|\(eventMs)",
            relPath: relPath,
            previousPath: previousPath,
            verb: verb,
            kind: kind,
            delivery: delivery,
            eventMs: eventMs,
            observedMs: eventMs,
            atRFC3339: stamp.rfc3339,
            observedRFC3339: stamp.rfc3339,
            createdRFC3339: nil,
            modifiedRFC3339: stamp.rfc3339,
            fileExtension: fileExtension,
            sizeBytes: sizeBytes,
            window: stamp.window,
            windowEndMs: winEnd,
            contentHash: contentHash,
            inlineNoteText: inlineNoteText,
            platform: nil
        )
    }

    @Test func confirmFolderPendingInvariantsAndScaleParity() async throws {
        let stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("folder-confirm-invariants-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stateDir) }

        let root = "/synthetic/confirm-root"
        let nowDate = Date(timeIntervalSince1970: 1_798_500_000)
        let nowMs = Int64(nowDate.timeIntervalSince1970 * 1000)
        let recentMs = nowMs - 60_000
        let preSpanMs = nowMs - (60 * 86_400 * 1000) // 60 days old (< 30 day cutoff)

        let prePending: [FolderSourceEngine.PendingEvent] = [
            makeSyntheticPending(relPath: "replace-removed.md", verb: .removed, eventMs: recentMs - 5_000),
            makeSyntheticPending(relPath: "replace-plain-rename.md", previousPath: "old-a.md", verb: .renamed, delivery: .metadataOnly, eventMs: recentMs - 5_000),
            makeSyntheticPending(relPath: "keep-content-rename.md", previousPath: "old-b.md", verb: .renamed, delivery: .content, eventMs: recentMs - 5_000, inlineNoteText: "kept text", contentHash: "h-keep"),
            makeSyntheticPending(relPath: "keep-waiting-added.md", verb: .added, delivery: .content, eventMs: recentMs - 5_000, inlineNoteText: "waiting text", contentHash: "h-wait"),
            makeSyntheticPending(relPath: "unreadable-keep.md", verb: .removed, eventMs: recentMs - 5_000),
            makeSyntheticPending(relPath: "ignored-keep.xyz", verb: .removed, kind: .documents, eventMs: recentMs - 5_000, fileExtension: "xyz"),
            makeSyntheticPending(relPath: "prespan-keep.md", verb: .removed, eventMs: recentMs - 5_000),
            makeSyntheticPending(relPath: "photo.jpg", previousPath: "old-photo.jpg", verb: .renamed, kind: .photos, delivery: .metadataOnly, eventMs: recentMs - 5_000, fileExtension: "jpg"),
            makeSyntheticPending(relPath: "photo.jpg", verb: .removed, kind: .photos, delivery: .metadataOnly, eventMs: recentMs - 4_000, fileExtension: "jpg"),
        ]
        var kinds = FolderKinds.allOn
        kinds.other = false
        let folder = FolderSourceEngine.FolderRecord(
            id: "f1",
            path: root,
            name: "ConfirmTest",
            mode: .settingUp,
            kinds: kinds,
            span: .last30Days,
            pending: prePending,
            photoPathOptedIn: true
        )
        try JSONEncoder().encode(DecodedFolderLedger(v: 1, folders: [folder]))
            .write(to: stateDir.appendingPathComponent("ledger.json"))

        let reader = SyntheticFolderReader()
        func scanned(_ rel: String, ext: String, modMs: Int64 = recentMs, inode: UInt64) -> FolderScannedFile {
            FolderScannedFile(
                relativePath: rel, absolutePath: "\(root)/\(rel)", fileExtension: ext,
                sizeBytes: 64, modifiedMs: modMs, createdMs: modMs, device: 1, inode: inode, isSymlink: false
            )
        }
        var walkFiles: [FolderScannedFile] = [
            scanned("replace-removed.md", ext: "md", inode: 1),
            scanned("replace-plain-rename.md", ext: "md", inode: 2),
            scanned("keep-content-rename.md", ext: "md", inode: 3),
            scanned("keep-waiting-added.md", ext: "md", inode: 4),
            scanned("unreadable-keep.md", ext: "md", inode: 5),
            scanned("ignored-keep.xyz", ext: "xyz", inode: 6),
            scanned("prespan-keep.md", ext: "md", modMs: preSpanMs, inode: 7),
            scanned("photo.jpg", ext: "jpg", inode: 8),
        ]
        for i in 0..<1_500 {
            let ext = i % 2 == 0 ? "md" : "pdf"
            walkFiles.append(scanned("scale-\(String(format: "%04d", i)).\(ext)", ext: ext, inode: UInt64(100 + i)))
        }
        reader.walksByRoot[root] = FolderWalkResult(status: .ok, complete: true, files: walkFiles)
        reader.readHandlers["\(root)/unreadable-keep.md"] = .some(nil)

        let engine = FolderSourceEngine(directory: stateDir, reader: reader, timeZone: { TimeZone(identifier: "UTC")! })
        // Leave folderPhotosCapabilityListed == nil so holdsPhotos == true for photos!
        let confirmed = await engine.confirmFolder(id: "f1", now: nowDate)
        #expect(confirmed)

        let saved = try JSONDecoder().decode(
            DecodedFolderLedger.self,
            from: Data(contentsOf: stateDir.appendingPathComponent("ledger.json"))
        )
        let savedFolder = try #require(saved.folders.first)
        let pendingByPath = Dictionary(grouping: savedFolder.pending, by: \.relPath)

        // Replaced pre-existing .removed and plain .renamed with confirmed .added.
        #expect(pendingByPath["replace-removed.md"]?.map(\.verb) == [.added])
        #expect(pendingByPath["replace-plain-rename.md"]?.map(\.verb) == [.added])
        // waitingPaths (content-carrying .renamed and .added) stayed untouched in place.
        #expect(pendingByPath["keep-content-rename.md"]?.map(\.verb) == [.renamed])
        #expect(pendingByPath["keep-content-rename.md"]?.first?.inlineNoteText == "kept text")
        #expect(pendingByPath["keep-waiting-added.md"]?.map(\.verb) == [.added])
        #expect(pendingByPath["keep-waiting-added.md"]?.first?.inlineNoteText == "waiting text")
        // Early-skip / failure branches left pre-existing pending untouched.
        #expect(pendingByPath["unreadable-keep.md"]?.map(\.verb) == [.removed])
        #expect(pendingByPath["ignored-keep.xyz"]?.map(\.verb) == [.removed])
        #expect(pendingByPath["prespan-keep.md"]?.map(\.verb) == [.removed])
        // holdsPhotos dropped .renamed while retaining .removed.
        #expect(pendingByPath["photo.jpg"]?.map(\.verb) == [.removed])
        // All 1,500 scale files appended in exact order, with exact total pending count and ordering.
        let scalePending = savedFolder.pending.filter { $0.relPath.hasPrefix("scale-") }
        #expect(scalePending.count == 1_500)
        #expect(scalePending.map(\.relPath) == (0..<1_500).map { i in
            "scale-\(String(format: "%04d", i)).\(i % 2 == 0 ? "md" : "pdf")"
        })
        #expect(savedFolder.pending.count == 1_508)
        #expect(savedFolder.files.count == 1_503) // 1500 scale + replace-removed + replace-plain-rename + prespan-keep

        // Mid-walk `look.isChoiceAtRisk` abort restores `before` (including `before.pending` verbatim)
        // even after earlier files have accumulated deferred removals/appends.
        let abortDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("folder-confirm-abort-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: abortDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: abortDir) }
        try JSONEncoder().encode(DecodedFolderLedger(v: 1, folders: [folder]))
            .write(to: abortDir.appendingPathComponent("ledger.json"))
        let abortReader = SyntheticFolderReader()
        abortReader.walksByRoot[root] = FolderWalkResult(status: .ok, complete: true, files: [
            scanned("replace-removed.md", ext: "md", inode: 1),
            scanned("photo.jpg", ext: "jpg", inode: 8),
            scanned("scale-0000.md", ext: "md", inode: 100),
            scanned("scale-0001.pdf", ext: "pdf", inode: 101),
        ])
        let abortEngine = FolderSourceEngine(directory: abortDir, reader: abortReader, timeZone: { TimeZone(identifier: "UTC")! })
        let riskEntered = DispatchSemaphore(value: 0)
        let (riskStream, riskContinuation) = AsyncStream<Void>.makeStream()
        let riskTaskLock = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
        let riskWaitResult = OSAllocatedUnfairLock<DispatchTimeoutResult?>(initialState: nil)
        abortReader.onReadAndHash = { path in
            guard path.hasSuffix("/scale-0000.md") else { return }
            let task = Task.detached {
                await abortEngine.look.quit(within: 5) {
                    await abortEngine.look.choose {
                        riskEntered.signal()
                        for await _ in riskStream {}
                    }
                }
            }
            riskTaskLock.withLock { $0 = task }
            let waitOutcome = riskEntered.wait(timeout: .now() + 5)
            riskWaitResult.withLock { $0 = waitOutcome }
        }
        let abortedConfirm = await abortEngine.confirmFolder(id: "f1", now: nowDate)
        riskContinuation.finish()
        if let task = riskTaskLock.withLock({ $0 }) {
            await task.value
        }
        #expect(riskWaitResult.withLock { $0 } == .success)
        #expect(!abortedConfirm)
        // Flush live in-memory ledger via a no-op choice update to inspect exact restored `before.pending`.
        _ = await abortEngine.selectSpan(id: "f1", span: .last30Days)
        let afterAbort = try JSONDecoder().decode(
            DecodedFolderLedger.self,
            from: Data(contentsOf: abortDir.appendingPathComponent("ledger.json"))
        )
        let abortedFolder = try #require(afterAbort.folders.first)
        #expect(abortedFolder.mode == .settingUp)
        #expect(abortedFolder.pending == prePending)
        #expect(abortedFolder.files.isEmpty)
    }

    @Test func scanOneStep1RenameNegativeTwinsAndStep2LastWaitingMsParity() async throws {
        let stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("folder-scan-twins-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stateDir) }

        let root = "/synthetic/scan-root"
        let nowDate = Date(timeIntervalSince1970: 1_798_500_000)
        let nowMs = Int64(nowDate.timeIntervalSince1970 * 1000)
        let oldMs = nowMs - 600_000

        func tracked(
            _ rel: String, ext: String = "pdf", dev: UInt64 = 1, ino: UInt64, size: Int64 = 50,
            hash: String? = nil, kind: FolderFileKind = .documents,
            delivered: Bool = true, excludedBeforeSpan: Bool = false
        ) -> FolderSourceEngine.TrackedFile {
            FolderSourceEngine.TrackedFile(
                relPath: rel, device: dev, inode: ino, sizeBytes: size, modifiedMs: oldMs,
                createdMs: oldMs, fileExtension: ext, kind: kind, delivery: .content,
                contentHash: hash, deliveredToJournal: delivered, excludedBeforeSpan: excludedBeforeSpan
            )
        }

        let files: [String: FolderSourceEngine.TrackedFile] = [
            // Negative twin (a): inode == 0 files on same device with distinct sizes/hashes must NOT match.
            "zero-old-1.pdf": tracked("zero-old-1.pdf", ino: 0, size: 101, hash: "h-z1"),
            "zero-old-2.pdf": tracked("zero-old-2.pdf", ino: 0, size: 102, hash: "h-z2"),
            // Negative twin (b): two identical (size, sha256) disappeared files with distinct inodes 101 & 102.
            "dup-a.pdf": tracked("dup-a.pdf", ino: 101, size: 200, hash: "h-dup"),
            "dup-b.pdf": tracked("dup-b.pdf", ino: 102, size: 200, hash: "h-dup"),
            // Negative twin (c): readAndHash == nil leaves bucket unconsumed for next candidate.
            "unreadable-target.pdf": tracked("unreadable-target.pdf", ino: 201, size: 300, hash: "h-300"),
            // Negative twin (d): hash fallback with newer modifiedMs keeps isEdited == false (both delivered
            // and pre-span undelivered files — setting isEdited = true would double readAndHash AND wrongly
            // clear excludedBeforeSpan / enqueue .added on the pre-span file).
            "hash-mtime.pdf": tracked("hash-mtime.pdf", ino: 301, size: 400, hash: "h-400"),
            "hash-prespan.pdf": tracked("hash-prespan.pdf", ino: 302, size: 405, hash: "h-405", delivered: false, excludedBeforeSpan: true),
            // Step 2 (a): non-note doc B with pending .renamed A -> B at rename.eventMs == nowMs -> tombstoned -> evMs == nowMs.
            "step2-nonnote-b.pdf": tracked("step2-nonnote-b.pdf", ino: 401, size: 500, hash: "h-500"),
            // Step 2 (b): earlier-sorted "step2-chain-a.pdf" emits .removed at nowMs, then "step2-chain-b.pdf"
            // (with .renamed "step2-chain-a.pdf" -> "step2-chain-b.pdf" at nowMs - 10_000) resolves knownAs == "step2-chain-a.pdf"
            // and bumps its .removed eventMs to nowMs + 1.
            "step2-chain-a.pdf": tracked("step2-chain-a.pdf", ino: 501, size: 501, hash: "h-501"),
            "step2-chain-b.pdf": tracked("step2-chain-b.pdf", ino: 502, size: 502, hash: "h-502"),
        ]
        let pending: [FolderSourceEngine.PendingEvent] = [
            makeSyntheticPending(
                relPath: "step2-nonnote-b.pdf", previousPath: "step2-nonnote-a.pdf",
                verb: .renamed, kind: .documents, delivery: .metadataOnly, eventMs: nowMs, fileExtension: "pdf"
            ),
            makeSyntheticPending(
                relPath: "step2-chain-b.pdf", previousPath: "step2-chain-a.pdf",
                verb: .renamed, kind: .documents, delivery: .metadataOnly, eventMs: nowMs - 10_000, fileExtension: "pdf"
            ),
        ]
        let folder = FolderSourceEngine.FolderRecord(
            id: "f1", path: root, name: "ScanTwins", mode: .on, files: files, pending: pending
        )
        try JSONEncoder().encode(DecodedFolderLedger(v: 1, folders: [folder]))
            .write(to: stateDir.appendingPathComponent("ledger.json"))

        let reader = SyntheticFolderReader()
        let settledModMs = nowMs - 60_000
        func cand(_ rel: String, ino: UInt64, size: Int64, modMs: Int64 = oldMs) -> FolderScannedFile {
            FolderScannedFile(
                relativePath: rel, absolutePath: "\(root)/\(rel)", fileExtension: "pdf",
                sizeBytes: size, modifiedMs: modMs, createdMs: modMs, device: 1, inode: ino, isSymlink: false
            )
        }
        reader.walksByRoot[root] = FolderWalkResult(status: .ok, complete: true, files: [
            cand("zero-new-1.pdf", ino: 0, size: 111),
            cand("zero-new-2.pdf", ino: 0, size: 112),
            cand("moved-dup-a.pdf", ino: 101, size: 200),
            cand("moved-dup-b-hash.pdf", ino: 999, size: 200),
            cand("fail-read-300.pdf", ino: 888, size: 300),
            cand("good-read-300.pdf", ino: 889, size: 300),
            cand("moved-hash-mtime.pdf", ino: 777, size: 400, modMs: settledModMs),
            cand("moved-hash-prespan.pdf", ino: 778, size: 405, modMs: settledModMs),
        ])
        reader.readHandlers["\(root)/zero-new-1.pdf"] = FolderFileReadResult(sha256: "h-n1", sizeBytes: 111, inlineData: nil)
        reader.readHandlers["\(root)/zero-new-2.pdf"] = FolderFileReadResult(sha256: "h-n2", sizeBytes: 112, inlineData: nil)
        reader.readHandlers["\(root)/moved-dup-b-hash.pdf"] = FolderFileReadResult(sha256: "h-dup", sizeBytes: 200, inlineData: nil)
        reader.readHandlers["\(root)/fail-read-300.pdf"] = .some(nil)
        reader.readHandlers["\(root)/good-read-300.pdf"] = FolderFileReadResult(sha256: "h-300", sizeBytes: 300, inlineData: nil)
        reader.readHandlers["\(root)/moved-hash-mtime.pdf"] = FolderFileReadResult(sha256: "h-400", sizeBytes: 400, inlineData: nil)
        reader.readHandlers["\(root)/moved-hash-prespan.pdf"] = FolderFileReadResult(sha256: "h-405", sizeBytes: 405, inlineData: nil)

        let engine = FolderSourceEngine(directory: stateDir, reader: reader, timeZone: { TimeZone(identifier: "UTC")! })
        _ = await engine.scanFolder(id: "f1", now: nowDate)

        let saved = try JSONDecoder().decode(
            DecodedFolderLedger.self,
            from: Data(contentsOf: stateDir.appendingPathComponent("ledger.json"))
        )
        let savedFolder = try #require(saved.folders.first)
        let renames = savedFolder.pending.filter { $0.verb == .renamed }
        let removals = savedFolder.pending.filter { $0.verb == .removed }

        // (a) inode == 0 files did NOT rename-match; both emitted .removed.
        #expect(!renames.contains { $0.previousPath == "zero-old-1.pdf" || $0.previousPath == "zero-old-2.pdf" })
        #expect(removals.contains { $0.relPath == "zero-old-1.pdf" })
        #expect(removals.contains { $0.relPath == "zero-old-2.pdf" })

        // (b) dup-a matched by inode; dup-b matched by hash fallback.
        #expect(renames.contains { $0.previousPath == "dup-a.pdf" && $0.relPath == "moved-dup-a.pdf" })
        #expect(renames.contains { $0.previousPath == "dup-b.pdf" && $0.relPath == "moved-dup-b-hash.pdf" })

        // (c) fail-read-300 left bucket unconsumed -> good-read-300 matched unreadable-target.pdf,
        // and fail-read-300 routed to remainingNew where its unreadable read bumped cantRead without tracking/pending.
        #expect(renames.contains { $0.previousPath == "unreadable-target.pdf" && $0.relPath == "good-read-300.pdf" })
        #expect(savedFolder.cantRead == 1)
        #expect(savedFolder.files["fail-read-300.pdf"] == nil)
        #expect(!savedFolder.pending.contains { $0.relPath == "fail-read-300.pdf" })

        // (d) hash-fallback match with newer modifiedMs kept isEdited == false:
        // hashed exactly ONCE (not re-hashed in Step 4), updated modifiedMs, and preserved excludedBeforeSpan == true
        // with zero .added/.edited/.renamed events on the pre-span file.
        #expect(renames.contains { $0.previousPath == "hash-mtime.pdf" && $0.relPath == "moved-hash-mtime.pdf" })
        #expect(savedFolder.files["moved-hash-mtime.pdf"]?.modifiedMs == settledModMs)
        #expect(reader.readCount(for: "\(root)/moved-hash-mtime.pdf") == 1)
        #expect(!savedFolder.pending.contains { $0.relPath == "moved-hash-mtime.pdf" && $0.verb != .renamed })
        #expect(reader.readCount(for: "\(root)/moved-hash-prespan.pdf") == 1)
        #expect(savedFolder.files["moved-hash-prespan.pdf"]?.excludedBeforeSpan == true)
        #expect(savedFolder.files["moved-hash-prespan.pdf"]?.modifiedMs == settledModMs)
        #expect(!savedFolder.pending.contains { $0.relPath == "moved-hash-prespan.pdf" })

        // Step 2 (a): tombstoned rename at nowMs excluded from lastWaitingMs -> .removed has eventMs == nowMs.
        let nonNoteRemoval = try #require(removals.first { $0.relPath == "step2-nonnote-a.pdf" })
        #expect(nonNoteRemoval.eventMs == nowMs)

        // Step 2 (b): two chained removals targeting "step2-chain-a.pdf" get nowMs and nowMs + 1.
        let chainRemovals = removals.filter { $0.relPath == "step2-chain-a.pdf" }.map(\.eventMs).sorted()
        #expect(chainRemovals == [nowMs, nowMs + 1])
    }

    @Test func scanOneBulkDirectoryRenameAndBulkRemovalParity() async throws {
        let stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("folder-bulk-rename-remove-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stateDir) }

        let root = "/synthetic/bulk-root"
        let nowDate = Date(timeIntervalSince1970: 1_798_500_000)
        let nowMs = Int64(nowDate.timeIntervalSince1970 * 1000)
        let oldMs = nowMs - 600_000
        let count = 1_000

        var files: [String: FolderSourceEngine.TrackedFile] = [:]
        var pending: [FolderSourceEngine.PendingEvent] = []
        var movedWalk: [FolderScannedFile] = []
        for i in 0..<count {
            let isNote = i % 2 == 0
            let ext = isNote ? "md" : "pdf"
            let oldRel = "dir-a/item-\(String(format: "%04d", i)).\(ext)"
            let newRel = "dir-b/item-\(String(format: "%04d", i)).\(ext)"
            files[oldRel] = FolderSourceEngine.TrackedFile(
                relPath: oldRel, device: 1, inode: UInt64(10_000 + i), sizeBytes: 64,
                modifiedMs: oldMs, createdMs: oldMs, fileExtension: ext,
                kind: isNote ? .notes : .documents, delivery: .content,
                contentHash: "h-\(i)", deliveredToJournal: true
            )
            if i < 50 {
                // Pre-existing rename chain + pending note text on first 50 items.
                pending.append(makeSyntheticPending(
                    relPath: oldRel, previousPath: "dir-0/item-\(String(format: "%04d", i)).\(ext)",
                    verb: .renamed, kind: isNote ? .notes : .documents, delivery: .metadataOnly,
                    eventMs: oldMs, fileExtension: ext
                ))
                if isNote {
                    pending.append(makeSyntheticPending(
                        relPath: oldRel, verb: .edited, kind: .notes, delivery: .content,
                        eventMs: oldMs + 100, inlineNoteText: "note-body-\(i)",
                        contentHash: "h-\(i)", fileExtension: "md"
                    ))
                }
            }
            movedWalk.append(FolderScannedFile(
                relativePath: newRel, absolutePath: "\(root)/\(newRel)", fileExtension: ext,
                sizeBytes: 64, modifiedMs: oldMs, createdMs: oldMs,
                device: 1, inode: UInt64(10_000 + i), isSymlink: false
            ))
        }
        let folder = FolderSourceEngine.FolderRecord(
            id: "f1", path: root, name: "Bulk", mode: .on, files: files, pending: pending
        )
        try JSONEncoder().encode(DecodedFolderLedger(v: 1, folders: [folder]))
            .write(to: stateDir.appendingPathComponent("ledger.json"))

        let reader = SyntheticFolderReader()
        reader.walksByRoot[root] = FolderWalkResult(status: .ok, complete: true, files: movedWalk)
        let engine = FolderSourceEngine(directory: stateDir, reader: reader, timeZone: { TimeZone(identifier: "UTC")! })
        _ = await engine.scanFolder(id: "f1", now: nowDate)

        let afterRename = try JSONDecoder().decode(
            DecodedFolderLedger.self,
            from: Data(contentsOf: stateDir.appendingPathComponent("ledger.json"))
        )
        let renamedFolder = try #require(afterRename.folders.first)
        let renamedEvents = renamedFolder.pending.filter { $0.verb == .renamed }
        #expect(renamedEvents.count == count)
        #expect(renamedFolder.pending.filter { $0.verb == .removed }.isEmpty)
        // First 50 preserved original dir-0 previousPath and original rename eventMs (oldMs),
        // while unchained renames stamp nowMs; notes kept inline text.
        let chained0 = try #require(renamedEvents.first { $0.relPath == "dir-b/item-0000.md" })
        #expect(chained0.previousPath == "dir-0/item-0000.md")
        #expect(chained0.eventMs == oldMs)
        let unchained999 = try #require(renamedEvents.first { $0.relPath == "dir-b/item-0999.pdf" })
        #expect(unchained999.previousPath == "dir-a/item-0999.pdf")
        #expect(unchained999.eventMs == nowMs)
        #expect(renamedFolder.pending.contains { $0.relPath == "dir-b/item-0000.md" && $0.inlineNoteText == "note-body-0" })

        // Now remove all 1,000 files in one scan -> 1,000 .removed events with exact knownAs paths and timestamps.
        let removeDate = nowDate.addingTimeInterval(60)
        let removeMs = Int64(removeDate.timeIntervalSince1970 * 1000)
        reader.walksByRoot[root] = FolderWalkResult(status: .ok, complete: true, files: [])
        _ = await engine.scanFolder(id: "f1", now: removeDate)
        let afterRemove = try JSONDecoder().decode(
            DecodedFolderLedger.self,
            from: Data(contentsOf: stateDir.appendingPathComponent("ledger.json"))
        )
        let removedFolder = try #require(afterRemove.folders.first)
        let removalEvents = removedFolder.pending.filter { $0.verb == .removed }
        #expect(removalEvents.count == count)
        // Note removal with pending rename uses leftMs (rename.eventMs == oldMs); document removal uses removeMs.
        let noteRemoval = try #require(removalEvents.first { $0.relPath == "dir-0/item-0000.md" })
        #expect(noteRemoval.eventMs == oldMs)
        let docRemoval = try #require(removalEvents.first { $0.relPath == "dir-a/item-0999.pdf" })
        #expect(docRemoval.eventMs == removeMs)
    }

    @Test func nextDeliverySkipsBlockedWindowsAndPreservesFolderTieAndOrder() async throws {
        let stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("folder-nextdelivery-skip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stateDir) }

        let root1 = "/synthetic/nd-f1"
        let root2 = "/synthetic/nd-f2"
        let baseMs: Int64 = 1_798_000_000_000 // aligned well before now
        let nowDate = Date(timeIntervalSince1970: Double(baseMs) / 1000.0 + 60_000)

        var f1Pending: [FolderSourceEngine.PendingEvent] = []
        var f1Files: [String: FolderSourceEngine.TrackedFile] = [:]
        func trackedDoc(_ rel: String, hash: String, ino: UInt64) -> FolderSourceEngine.TrackedFile {
            FolderSourceEngine.TrackedFile(
                relPath: rel, device: 1, inode: ino, sizeBytes: 32, modifiedMs: oldestMs, createdMs: oldestMs,
                fileExtension: "pdf", kind: .documents, delivery: .content, contentHash: hash,
                deliveredToJournal: false, excludedBeforeSpan: false, lastSentHash: nil, lastNoteText: nil
            )
        }
        let reader = SyntheticFolderReader()
        // Window 0 (oldest): two deliverable events in f1, plus one in f2 (tie).
        let oldestMs = baseMs
        f1Pending.append(makeSyntheticPending(
            folderID: "f1", relPath: "deliver-first.pdf", verb: .added, kind: .documents,
            delivery: .content, eventMs: oldestMs + 1_000, contentHash: "h-1", fileExtension: "pdf"
        ))
        f1Files["deliver-first.pdf"] = trackedDoc("deliver-first.pdf", hash: "h-1", ino: 1)
        f1Pending.append(makeSyntheticPending(
            folderID: "f1", relPath: "deliver-second.pdf", verb: .added, kind: .documents,
            delivery: .content, eventMs: oldestMs + 2_000, contentHash: "h-2", fileExtension: "pdf"
        ))
        f1Files["deliver-second.pdf"] = trackedDoc("deliver-second.pdf", hash: "h-2", ino: 2)
        // Windows 1..99 (newer): dataless content files in f1 that must be skipped.
        for w in 1...99 {
            let rel = "blocked-\(w).pdf"
            f1Pending.append(makeSyntheticPending(
                folderID: "f1", relPath: rel, verb: .added, kind: .documents,
                delivery: .content, eventMs: oldestMs + Int64(w) * 300_000, contentHash: "hb-\(w)", fileExtension: "pdf"
            ))
            f1Files[rel] = trackedDoc(rel, hash: "hb-\(w)", ino: UInt64(10 + w))
            reader.probeHandlers["\(root1)/\(rel)"] = FolderFileProbe(isRegular: true, isSymlink: false, isDataless: true)
        }
        let f2Pending: [FolderSourceEngine.PendingEvent] = [
            makeSyntheticPending(
                folderID: "f2", relPath: "f2-doc.pdf", verb: .added, kind: .documents,
                delivery: .content, eventMs: oldestMs + 500, contentHash: "h-f2", fileExtension: "pdf"
            )
        ]
        let f2Files: [String: FolderSourceEngine.TrackedFile] = [
            "f2-doc.pdf": trackedDoc("f2-doc.pdf", hash: "h-f2", ino: 200)
        ]

        let f1 = FolderSourceEngine.FolderRecord(id: "f1", path: root1, name: "F1", mode: .on, files: f1Files, pending: f1Pending)
        let f2 = FolderSourceEngine.FolderRecord(id: "f2", path: root2, name: "F2", mode: .on, files: f2Files, pending: f2Pending)
        try JSONEncoder().encode(DecodedFolderLedger(v: 1, folders: [f1, f2]))
            .write(to: stateDir.appendingPathComponent("ledger.json"))

        let engine = FolderSourceEngine(directory: stateDir, reader: reader, timeZone: { TimeZone(identifier: "UTC")! })
        let upload = try #require(await engine.nextDelivery(now: nowDate, ownerPaused: false))
        // Folder 1 (idx == 0) wins window tie over Folder 2 after skipping all 99 blocked windows,
        // and preserves oldest-first event order within window 0.
        #expect(upload.folderID == "f1")
        #expect(upload.items.map(\.path) == ["deliver-first.pdf", "deliver-second.pdf"])
    }

    @Test @MainActor func inventoryThroughCheckpointsEvery300sSkipsIncompleteWalksAndFlushesOnShutdown() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("folder-through-checkpoint-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let contentDir = base.appendingPathComponent("content", isDirectory: true)
        try FileManager.default.createDirectory(at: contentDir, withIntermediateDirectories: true)
        let stateDir = base.appendingPathComponent("state", isDirectory: true)
        let ledgerURL = stateDir.appendingPathComponent("ledger.json")

        func inode(_ url: URL) throws -> Int {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            return try #require(attrs[.systemFileNumber] as? Int)
        }

        let t0 = Date(timeIntervalSince1970: 1_798_500_000)
        try Data("initial\n".utf8).write(to: contentDir.appendingPathComponent("note.md"))
        try FileManager.default.setAttributes([.modificationDate: t0.addingTimeInterval(-60)], ofItemAtPath: contentDir.appendingPathComponent("note.md").path)

        let engine = FolderSourceEngine(directory: stateDir)
        guard case .added(let id) = await engine.checkAndAddFolder(rawPath: contentDir.path, overlapContext: .init()) else {
            Issue.record("expected add")
            return
        }
        #expect(await engine.confirmFolder(id: id, now: t0))

        // First complete scan transitions inventory.through nil -> non-nil and persists ledger.json.
        _ = await engine.scanAll(now: t0.addingTimeInterval(15))
        let inoAfterFirst = try inode(ledgerURL)

        // Two consecutive idle complete scans 15s apart (< 300s) leave ledger.json inode unchanged!
        _ = await engine.scanAll(now: t0.addingTimeInterval(30))
        #expect(try inode(ledgerURL) == inoAfterFirst)
        _ = await engine.scanAll(now: t0.addingTimeInterval(45))
        #expect(try inode(ledgerURL) == inoAfterFirst)
        #expect(await engine.isRetryOwed == false)

        // Negative twin: adding a settled file writes ledger.json immediately (inode changes).
        let secondFile = contentDir.appendingPathComponent("added.md")
        try Data("new\n".utf8).write(to: secondFile)
        try FileManager.default.setAttributes([.modificationDate: t0.addingTimeInterval(-30)], ofItemAtPath: secondFile.path)
        let tAdd = t0.addingTimeInterval(60)
        _ = await engine.scanAll(now: tAdd)
        let inoAfterAdd = try inode(ledgerURL)
        #expect(inoAfterAdd != inoAfterFirst)

        // Idle scan < 300s after add keeps inode unchanged; >= 300s checkpoints ledger.json!
        _ = await engine.scanAll(now: tAdd.addingTimeInterval(15))
        #expect(try inode(ledgerURL) == inoAfterAdd)
        let tCheckpoint = tAdd.addingTimeInterval(300)
        _ = await engine.scanAll(now: tCheckpoint)
        let inoAfterCheckpoint = try inode(ledgerURL)
        #expect(inoAfterCheckpoint != inoAfterAdd)

        // Clean shutdown flushes an in-memory-only inventory.through advance!
        let tBeforeQuit = tCheckpoint.addingTimeInterval(30)
        _ = await engine.scanAll(now: tBeforeQuit)
        #expect(try inode(ledgerURL) == inoAfterCheckpoint)
        let source = FolderSource(
            engine: engine,
            transport: MockFolderTransport(),
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            serverURL: { nil },
            runsLoop: false
        )
        await source.shutdown()
        let inoAfterShutdown = try inode(ledgerURL)
        #expect(inoAfterShutdown != inoAfterCheckpoint)
        struct LedgerDecode: Decodable {
            var folders: [FolderSourceEngine.FolderRecord]
        }
        let flushedLedger = try JSONDecoder().decode(LedgerDecode.self, from: Data(contentsOf: ledgerURL))
        let expectedFlushMs = Int64(tBeforeQuit.timeIntervalSince1970 * 1000)
        #expect(flushedLedger.folders.first?.inventory?.through == expectedFlushMs)

        // Failed writeLedger() leaves persistedInventoryThroughMs unchanged so the next writable scan persists.
        let tOverdueFail = tBeforeQuit.addingTimeInterval(310)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stateDir.path) }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: stateDir.path)
        _ = await engine.scanAll(now: tOverdueFail)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stateDir.path)
        #expect(try inode(ledgerURL) == inoAfterShutdown)
        // Just 15s later (< 300s since the failed attempt), the overdue checkpoint now persists!
        let tRecoveredWrite = tOverdueFail.addingTimeInterval(15)
        _ = await engine.scanAll(now: tRecoveredWrite)
        let inoAfterWriteRecover = try inode(ledgerURL)
        #expect(inoAfterWriteRecover != inoAfterShutdown)

        // readListAgain() recovering a ledger with non-nil inventory.through honors the 300s checkpoint interval.
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: ledgerURL.path) }
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: ledgerURL.path)
        let recoveredEngine = FolderSourceEngine(directory: stateDir)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: ledgerURL.path)
        #expect(await recoveredEngine.readListAgain())
        _ = await recoveredEngine.scanAll(now: tRecoveredWrite.addingTimeInterval(15))
        #expect(try inode(ledgerURL) == inoAfterWriteRecover)
        _ = await recoveredEngine.scanAll(now: tRecoveredWrite.addingTimeInterval(305))
        let inoAfterReadAgainCheckpoint = try inode(ledgerURL)
        #expect(inoAfterReadAgainCheckpoint != inoAfterWriteRecover)

        // Turn off, repoint, and remove purge persistedInventoryThroughMs cleanly (falsified via
        // flushInventoryThrough: true, which would spuriously rewrite ledger.json if a stale key remained).
        #expect(await recoveredEngine.turnOffFolder(id: id))
        let inoAfterTurnOff = try inode(ledgerURL)
        #expect(inoAfterTurnOff != inoAfterReadAgainCheckpoint)
        await recoveredEngine.saveWhatIsOwed(flushInventoryThrough: true)
        #expect(try inode(ledgerURL) == inoAfterTurnOff)

        #expect(await recoveredEngine.turnOnFolder(id: id))
        let tReconfirm = tRecoveredWrite.addingTimeInterval(320)
        #expect(await recoveredEngine.confirmFolder(id: id, now: tReconfirm))
        let repointDir = base.appendingPathComponent("repoint", isDirectory: true)
        try FileManager.default.createDirectory(at: repointDir, withIntermediateDirectories: true)
        #expect(await recoveredEngine.repointFolder(id: id, newPath: repointDir.path))
        let inoAfterRepoint = try inode(ledgerURL)
        await recoveredEngine.saveWhatIsOwed(flushInventoryThrough: true)
        #expect(try inode(ledgerURL) == inoAfterRepoint)
        // Repoint clears inventory to nil: a complete scan < 300s later transitions inventory.through nil -> non-nil
        // and persists immediately (exercising scanOne's throughBecameKnown branch).
        _ = await recoveredEngine.scanAll(now: tReconfirm.addingTimeInterval(15))
        let inoAfterNilToNonNil = try inode(ledgerURL)
        #expect(inoAfterNilToNonNil != inoAfterRepoint)

        #expect(await recoveredEngine.removeFolder(id: id))
        let inoAfterRemove = try inode(ledgerURL)
        #expect(inoAfterRemove != inoAfterNilToNonNil)
        await recoveredEngine.saveWhatIsOwed(flushInventoryThrough: true)
        #expect(try inode(ledgerURL) == inoAfterRemove)

        // Incomplete walks (walk.complete == false, inventory == nil / through == nil) perform 0 idle rewrites.
        final class IncompleteWalkReader: FolderSystemReading, @unchecked Sendable {
            private let base = FolderSourceMacReader()
            func homePath() -> String { base.homePath() }
            func checkFolderAccess(path: String) -> FolderWalkResult.RootStatus { .ok }
            func isThirdPartyStoragePath(_ path: String) -> Bool { false }
            func isPackageDirectory(_ path: String) -> Bool { false }
            func isPackageDirectory(path: String, bookmark: Data?) -> Bool { false }
            func cloudProvider(for path: String) -> FolderCloudProvider { .none }
            func walk(rootPath: String, bookmark: Data?) -> FolderWalkResult {
                FolderWalkResult(status: .ok, complete: false, files: [])
            }
            func walk(rootPath: String, bookmark: Data?, includeSoftwarePackages: Bool) -> FolderWalkResult {
                walk(rootPath: rootPath, bookmark: bookmark)
            }
            func probeFile(path: String, rootPath: String, bookmark: Data?) -> FolderFileProbe? { nil }
            func readMetadata(path: String, canonicalRoot: String, isImage: Bool) -> (isScreenshot: Bool, platform: FolderPlatformMetadata?) { (false, nil) }
            func canOpen(path: String, canonicalRoot: String) -> Bool { true }
            func readAndHash(path: String, canonicalRoot: String, expectedDevice: UInt64?, expectedInode: UInt64?, maxInlineBytes: Int?) -> FolderFileReadResult? { nil }
            func stageFile(sourcePath: String, canonicalRoot: String, destinationURL: URL, expectedSHA256: String?, imageConversion: FolderImageConversion, maxImagePixels: Int64, maxBytes: Int64) -> FolderStagedFileResult { .unreadable }
        }
        let incState = base.appendingPathComponent("inc-state", isDirectory: true)
        let incEngine = FolderSourceEngine(directory: incState, reader: IncompleteWalkReader())
        guard case .added(let incID) = await incEngine.checkAndAddFolder(rawPath: contentDir.path, overlapContext: .init()) else {
            Issue.record("expected incomplete add")
            return
        }
        #expect(await incEngine.confirmFolder(id: incID, now: t0))
        let incLedger = incState.appendingPathComponent("ledger.json")
        let inoInc0 = try inode(incLedger)
        _ = await incEngine.scanAll(now: t0.addingTimeInterval(15))
        _ = await incEngine.scanAll(now: t0.addingTimeInterval(400))
        #expect(try inode(incLedger) == inoInc0)
    }

    @Test @MainActor func folderSourceBusyAndPartialFailureSchedulingAvoids2sSpins() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("folder-busy-nonspin-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let contentDir = base.appendingPathComponent("content", isDirectory: true)
        try FileManager.default.createDirectory(at: contentDir, withIntermediateDirectories: true)
        let stateDir = base.appendingPathComponent("state", isDirectory: true)

        final class FlakyCapTransport: FolderSourceTransport, @unchecked Sendable {
            private let lock = NSLock()
            var capThrows = false
            var caps: [String] = ["folder"]
            var capCalls = 0
            var uploads = 0
            var onCap: (@Sendable () async -> Void)?

            func capabilities(serverURL: String) async throws -> [String] {
                let (shouldThrow, result) = lock.withLock {
                    capCalls += 1
                    return (capThrows, caps)
                }
                await onCap?()
                if shouldThrow { throw URLError(.cannotConnectToHost) }
                return result
            }
            func fetchSupported(serverURL: String) async throws -> FolderSupportedList { .defaults }
            func fetchFacets(serverURL: String) async throws -> [FolderFacet] { [] }
            func fetchEstimate(serverURL: String, request: FolderEstimateRequest) async throws -> FolderBackfillEstimate {
                FolderBackfillEstimate(items: request.items.count, contentItems: 0)
            }
            func sendSegment(
                _ upload: FolderSegmentUpload, reader: any FolderSystemReading, supported: FolderSupportedList,
                serverURL: String, isCurrent: @Sendable () async -> Bool
            ) async -> FolderDeliveryAnswer {
                lock.withLock { uploads += 1 }
                return .delivered()
            }
        }

        // Start inside a 5-minute window so a freshly confirmed file is UNCLOSED first, then closes 310s later.
        let t0 = Date(timeIntervalSince1970: 1_798_500_000) // aligned to 5m boundary (divisible by 300)
        let fileURL = contentDir.appendingPathComponent("doc.pdf")
        try Data("pdfbytes".utf8).write(to: fileURL)
        try FileManager.default.setAttributes([.modificationDate: t0.addingTimeInterval(10)], ofItemAtPath: fileURL.path)

        let clock = OSAllocatedUnfairLock(initialState: t0.addingTimeInterval(40))
        let reader = MockCloudReader(rootPath: contentDir.path, provider: .icloud, placeholderPaths: [])
        let engine = FolderSourceEngine(directory: stateDir, reader: reader, timeZone: { TimeZone(identifier: "UTC")! })
        let transport = FlakyCapTransport()
        let ownerPaused = OSAllocatedUnfairLock(initialState: false)
        let paired = OSAllocatedUnfairLock(initialState: true)
        let syncPaused = OSAllocatedUnfairLock(initialState: false)
        let reachable = OSAllocatedUnfairLock(initialState: true)

        let source = FolderSource(
            engine: engine,
            reader: reader,
            transport: transport,
            ownerPaused: { ownerPaused.withLock { $0 } },
            paired: { paired.withLock { $0 } },
            syncPaused: { syncPaused.withLock { $0 } },
            serverURL: { reachable.withLock { $0 } ? "http://127.0.0.1:5015" : nil },
            now: { clock.withLock { $0 } },
            runsLoop: false
        )

        guard case .added(let id) = await engine.checkAndAddFolder(rawPath: contentDir.path, overlapContext: .init()) else {
            Issue.record("expected add")
            return
        }
        #expect(await engine.confirmFolder(id: id, now: clock.withLock { $0 }))

        // 1. Unclosed 5-minute window: snapshot.busy == false -> 15s (NOT 2s).
        #expect(await source.runPassForTesting() == .after(.seconds(15)))
        #expect(!source.snapshot.busy)

        // Advance past window close (310s): keep offline -> 15s (NOT 2s).
        clock.withLock { $0 = t0.addingTimeInterval(310) }
        reachable.withLock { $0 = false }
        #expect(await source.runPassForTesting() == .after(.seconds(15)))

        // syncPaused -> 15s; ownerPaused -> 15s; unpaired -> 15s.
        reachable.withLock { $0 = true }
        syncPaused.withLock { $0 = true }
        #expect(await source.runPassForTesting() == .after(.seconds(15)))
        syncPaused.withLock { $0 = false }
        ownerPaused.withLock { $0 = true }
        #expect(await source.runPassForTesting() == .after(.seconds(15)))
        ownerPaused.withLock { $0 = false }
        paired.withLock { $0 = false }
        #expect(await source.runPassForTesting() == .after(.seconds(15)))
        paired.withLock { $0 = true }

        // Dataless ready file (nextDelivery() == nil) -> lastTickDeliveryStalled -> 15s (NOT 2s).
        reader.placeholderPaths = ["doc.pdf"]
        #expect(await source.runPassForTesting() == .after(.seconds(15)))
        reader.placeholderPaths = []

        // Seed 18 closed-window files across 18 distinct 5-minute windows in a second folder so a
        // single 8-segment pass leaves snapshot.busy == true and !lastTickDeliveryStalled!
        let busyDir = base.appendingPathComponent("busy-windows", isDirectory: true)
        try FileManager.default.createDirectory(at: busyDir, withIntermediateDirectories: true)
        for w in 1...18 {
            let url = busyDir.appendingPathComponent("win-\(String(format: "%02d", w)).pdf")
            try Data("pdf-win-\(w)".utf8).write(to: url)
            let mtime = t0.addingTimeInterval(-Double(w) * 300.0 + 10.0)
            try FileManager.default.setAttributes([.modificationDate: mtime], ofItemAtPath: url.path)
        }
        guard case .added(let busyID) = await engine.checkAndAddFolder(rawPath: busyDir.path, overlapContext: .init()) else {
            Issue.record("expected busy folder add")
            return
        }
        #expect(await engine.confirmFolder(id: busyID, now: clock.withLock { $0 }))

        // Positive twin: healthy pass delivers 8 segments, leaves snapshot.busy == true, and schedules 2s!
        let healthySched = await source.runPassForTesting()
        #expect(transport.uploads == 8)
        #expect(source.snapshot.busy)
        #expect(healthySched == .after(.seconds(2)))

        // Non-vacuous throwing 60s photoCapability recheck (while capability.supported == true &
        // snapshot.busy == true): advances clock +3s inside capabilities() to prove post-await now()
        // backoff computation, delivers 8 MORE segments (leaving 3+ closed windows still pending so
        // snapshot.busy remains true), backs off capability checks, and schedules 15s (NOT 2s)!
        transport.capThrows = true
        transport.onCap = {
            clock.withLock { $0 = $0.addingTimeInterval(3) }
        }
        clock.withLock { $0 = $0.addingTimeInterval(65) }
        let schedAfterCapThrow = await source.runPassForTesting()
        transport.onCap = nil
        let capCallsAfterThrow = transport.capCalls
        #expect(transport.uploads == 16) // folder uploads still proceeded when capability.supported == true
        #expect(source.snapshot.busy)    // still has ready closed-window pending uploads!
        #expect(schedAfterCapThrow == .after(.seconds(15)))

        // While capabilityBackoff is active (+4s from post-await, which is +7s from pre-await > 5s):
        // 0 extra capabilities() calls happen (proving post-await now()!) AND remaining folder uploads STILL proceed!
        clock.withLock { $0 = $0.addingTimeInterval(4) }
        _ = await source.runPassForTesting()
        #expect(transport.capCalls == capCallsAfterThrow)
        #expect(transport.uploads > 16)

        // Advance +2s (total +6s from post-await >= 5s): capability check retries!
        clock.withLock { $0 = $0.addingTimeInterval(2) }
        _ = await source.runPassForTesting()
        #expect(transport.capCalls == capCallsAfterThrow + 1)

        // Package-root folder (isPackageDirectory == true): snapshot.busy == false and 15s schedule (NOT 2s).
        final class PackageRootReader: FolderSystemReading, @unchecked Sendable {
            private let base = FolderSourceMacReader()
            var isPackage = false
            func homePath() -> String { base.homePath() }
            func checkFolderAccess(path: String) -> FolderWalkResult.RootStatus { base.checkFolderAccess(path: path) }
            func isThirdPartyStoragePath(_ path: String) -> Bool { false }
            func isPackageDirectory(_ path: String) -> Bool { isPackage }
            func isPackageDirectory(path: String, bookmark: Data?) -> Bool { isPackage }
            func walk(rootPath: String, bookmark: Data?) -> FolderWalkResult { base.walk(rootPath: rootPath, bookmark: bookmark) }
            func probeFile(path: String, rootPath: String, bookmark: Data?) -> FolderFileProbe? { base.probeFile(path: path, rootPath: rootPath, bookmark: bookmark) }
            func readMetadata(path: String, canonicalRoot: String, isImage: Bool) -> (isScreenshot: Bool, platform: FolderPlatformMetadata?) { base.readMetadata(path: path, canonicalRoot: canonicalRoot, isImage: isImage) }
            func readAndHash(path: String, canonicalRoot: String, expectedDevice: UInt64?, expectedInode: UInt64?, maxInlineBytes: Int?) -> FolderFileReadResult? { base.readAndHash(path: path, canonicalRoot: canonicalRoot, expectedDevice: expectedDevice, expectedInode: expectedInode, maxInlineBytes: maxInlineBytes) }
            func stageFile(sourcePath: String, canonicalRoot: String, destinationURL: URL, expectedSHA256: String?, imageConversion: FolderImageConversion, maxImagePixels: Int64, maxBytes: Int64) -> FolderStagedFileResult { base.stageFile(sourcePath: sourcePath, canonicalRoot: canonicalRoot, destinationURL: destinationURL, expectedSHA256: expectedSHA256, imageConversion: imageConversion, maxImagePixels: maxImagePixels, maxBytes: maxBytes) }
        }
        let pkgDir = base.appendingPathComponent("pkg-root", isDirectory: true)
        let pkgState = base.appendingPathComponent("pkg-state", isDirectory: true)
        try FileManager.default.createDirectory(at: pkgDir, withIntermediateDirectories: true)
        let pkgFile = pkgDir.appendingPathComponent("old.pdf")
        try Data("pkg-pdf".utf8).write(to: pkgFile)
        try FileManager.default.setAttributes([.modificationDate: t0.addingTimeInterval(-600)], ofItemAtPath: pkgFile.path)
        let pkgReader = PackageRootReader()
        let pkgEngine = FolderSourceEngine(directory: pkgState, reader: pkgReader, timeZone: { TimeZone(identifier: "UTC")! })
        guard case .added(let pkgID) = await pkgEngine.checkAndAddFolder(rawPath: pkgDir.path, overlapContext: .init()) else {
            Issue.record("expected pkg add")
            return
        }
        #expect(await pkgEngine.confirmFolder(id: pkgID, now: t0.addingTimeInterval(310)))
        pkgReader.isPackage = true
        let pkgSource = FolderSource(
            engine: pkgEngine,
            reader: pkgReader,
            transport: FlakyCapTransport(),
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            serverURL: { "http://127.0.0.1:5015" },
            now: { t0.addingTimeInterval(310) },
            runsLoop: false
        )
        #expect(await pkgSource.runPassForTesting() == .after(.seconds(15)))
        #expect(!pkgSource.snapshot.busy)

        // In-flight tunnelReconnected() during failing capability check does NOT leave capabilityBackoff armed.
        transport.onCap = {
            await MainActor.run { source.tunnelReconnected() }
        }
        clock.withLock { $0 = $0.addingTimeInterval(65) }
        let callsBefore = transport.capCalls
        _ = await source.runPassForTesting()
        #expect(transport.capCalls == callsBefore + 1)
        transport.onCap = nil
        transport.capThrows = false
        _ = await source.runPassForTesting()
        #expect(transport.capCalls == callsBefore + 2)
    }
}
