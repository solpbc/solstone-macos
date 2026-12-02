// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Compression
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Packages an Apple Journal export (either an unzipped `AppleJournalEntries/`
/// folder from macOS `Journal -> File -> Export` or an `AppleJournalEntries.zip`
/// archive from iOS/iPadOS) into a clean ZIP archive for the journal, converting
/// every embedded HEIC/HEIF photo (including Apple's HEIC-bytes-named-`.jpeg`
/// exports) to JPEG on this Mac via `ImageIO` while preserving EXIF metadata,
/// `.m4a` voice recordings, `.json` timestamp sidecars, and non-HEIC images.
enum AppleJournalImportPackager {
    enum PackageError: Error, Equatable {
        case notAppleJournal
        case unreadable
        case tooLarge
        case noSpace
    }

    struct Summary: Equatable, Sendable {
        var entryCount: Int
        var convertedHEICCount: Int
        var copiedImageCount: Int
        var audioCount: Int
        var skippedMediaCount: Int
    }

    static let maxEntryHTMLBytes = 4 * 1024 * 1024
    static let maxIndexHTMLBytes = 16 * 1024 * 1024
    static let maxSidecarJSONBytes = 64 * 1024
    static let maxRawImageBytes = 50 * 1024 * 1024
    static let maxConvertedImageBytes = 25 * 1024 * 1024
    static let maxAudioBytes = 256 * 1024 * 1024
    static let maxExpandedBytes: UInt64 = 4 * 1024 * 1024 * 1024
    static let maxImageDimension = 25_000
    static let maxImagePixels = 200_000_000
    static let maxEntries = AppleNotesZipWriter.maxEntries
    static let claimProbeBytes = 64 * 1024
    static let jpegQuality: CGFloat = 0.90

    private static let chromeResourceNames: Set<String> = [
        "photos_icon.heic",
        "quotebubble.heic",
        "audioplaybutton.heic",
        "mediaplayicon.heic",
        "podcasticon.heic",
    ]

    private static let audioExtensions: Set<String> = [
        "m4a", "mp3", "wav", "flac", "ogg", "opus",
    ]

    // MARK: - Detection

    /// Fast, symlink-safe check whether `url` is an unzipped Apple Journal export folder.
    static func looksLikeAppleJournalDirectory(_ url: URL) -> Bool {
        guard !isSymbolicLink(url),
              let (_, entriesDir) = discoverDirectoryLayout(url) else {
            return false
        }
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: entriesDir,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            return false
        }
        var checked = 0
        for item in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            if checked >= 4 { break }
            guard isHTMLFilename(item.lastPathComponent),
                  let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isSymbolicLink != true,
                  values.isRegularFile == true,
                  let sample = readPrefix(of: item, maxBytes: claimProbeBytes) else {
                continue
            }
            checked += 1
            if looksLikeAppleJournalHTML(sample) {
                return true
            }
        }
        return false
    }

    /// Fast, bounded check whether `url` is an Apple Journal ZIP archive.
    /// Does not reject archives larger than `maxArchiveBytes` here so callers
    /// can surface `.tooLarge` instead of falling through to raw upload.
    static func looksLikeAppleJournalArchive(_ url: URL) -> Bool {
        guard !isSymbolicLink(url),
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let size = values.fileSize,
              size >= 22,
              let reader = try? BoundedZipReader(url: url) else {
            return false
        }
        guard let (_, entryRecords) = discoverZipLayout(reader) else {
            return false
        }
        for record in entryRecords.prefix(4) {
            if let data = try? reader.readEntry(record, maxBytes: maxEntryHTMLBytes),
               looksLikeAppleJournalHTML(Data(data.prefix(claimProbeBytes))) {
                return true
            }
        }
        return false
    }

    // MARK: - Packaging

    /// Package an unzipped Apple Journal folder into `outputZipURL`, converting HEIC photos to JPEG.
    @discardableResult
    static func packageDirectory(
        _ directoryURL: URL,
        to outputZipURL: URL,
        maxBytes: Int64,
        freeSpace: () -> Int64
    ) throws -> Summary {
        guard !isSymbolicLink(directoryURL),
              let (rootDir, entriesDir) = discoverDirectoryLayout(directoryURL) else {
            throw PackageError.notAppleJournal
        }
        let resourcesDir = rootDir.appendingPathComponent("Resources", isDirectory: true)
        let indexURL = rootDir.appendingPathComponent("index.html", isDirectory: false)

        guard let rawItems = try? FileManager.default.contentsOfDirectory(
            at: entriesDir,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw PackageError.unreadable
        }
        let htmlFiles = rawItems
            .filter { item in
                guard isHTMLFilename(item.lastPathComponent),
                      let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                      values.isSymbolicLink != true,
                      values.isRegularFile == true else {
                    return false
                }
                return true
            }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        guard !htmlFiles.isEmpty else { throw PackageError.notAppleJournal }
        guard htmlFiles.count <= maxEntries else { throw PackageError.tooLarge }

        let source = DirectorySource(rootDir: rootDir, resourcesDir: resourcesDir, indexURL: indexURL)
        return try packageCommon(
            entryNamesAndReaders: htmlFiles.map { file in
                (file.lastPathComponent, { try readBoundedFile(file, maxBytes: maxEntryHTMLBytes) })
            },
            readIndex: { source.readIndex() },
            readResource: { name, cap in try source.readResource(name, maxBytes: cap) },
            sourceHasResource: { name in source.hasResource(name) },
            to: outputZipURL,
            maxBytes: maxBytes,
            freeSpace: freeSpace
        )
    }

    /// Repackage an Apple Journal `.zip` archive into `outputZipURL`, converting HEIC photos to JPEG.
    @discardableResult
    static func packageArchive(
        _ archiveURL: URL,
        to outputZipURL: URL,
        maxBytes: Int64,
        freeSpace: () -> Int64
    ) throws -> Summary {
        guard !isSymbolicLink(archiveURL),
              let values = try? archiveURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let size = values.fileSize else {
            throw PackageError.notAppleJournal
        }
        let effectiveMax = min(UInt64(max(0, maxBytes)), AppleNotesZipWriter.maxArchiveBytes)
        if UInt64(size) > effectiveMax {
            throw PackageError.tooLarge
        }
        guard let reader = try? BoundedZipReader(url: archiveURL, maxTotalExpandedBytes: maxExpandedBytes),
              let (prefix, entryRecords) = discoverZipLayout(reader) else {
            throw PackageError.notAppleJournal
        }
        guard !entryRecords.isEmpty else { throw PackageError.notAppleJournal }
        guard entryRecords.count <= maxEntries else { throw PackageError.tooLarge }

        let entries: [(String, () throws -> Data)] = entryRecords.map { record in
            let leaf = record.name.split(separator: "/").last.map(String.init) ?? record.name
            return (leaf, { try reader.readEntry(record, maxBytes: maxEntryHTMLBytes) })
        }
        return try packageCommon(
            entryNamesAndReaders: entries,
            readIndex: {
                let target = "\(prefix)index.html"
                guard let rec = reader.record(namedCaseInsensitive: target) else { return nil }
                return try? reader.readEntry(rec, maxBytes: maxIndexHTMLBytes)
            },
            readResource: { name, cap in
                let target = "\(prefix)Resources/\(name)"
                guard let rec = reader.record(namedCaseInsensitive: target) else { return nil }
                return try reader.readEntry(rec, maxBytes: cap)
            },
            sourceHasResource: { name in
                reader.record(namedCaseInsensitive: "\(prefix)Resources/\(name)") != nil
            },
            to: outputZipURL,
            maxBytes: maxBytes,
            freeSpace: freeSpace
        )
    }

    // MARK: - Core packaging loop

    private enum ProcessedResource {
        case written(String)
        case skipped
    }

    private static func packageCommon(
        entryNamesAndReaders: [(String, () throws -> Data)],
        readIndex: () -> Data?,
        readResource: (String, Int) throws -> Data?,
        sourceHasResource: (String) -> Bool,
        to outputZipURL: URL,
        maxBytes: Int64,
        freeSpace: () -> Int64
    ) throws -> Summary {
        let effectiveMax = min(UInt64(max(0, maxBytes)), AppleNotesZipWriter.maxArchiveBytes)
        guard freeSpace() >= importMinFreeBytes else { throw PackageError.noSpace }

        let writer: AppleNotesZipWriter
        do {
            writer = try AppleNotesZipWriter(url: outputZipURL)
        } catch {
            throw PackageError.noSpace
        }

        var writtenBytes: UInt64 = 0
        var expandedBytes: UInt64 = 0
        func chargeExpanded(_ count: Int) throws {
            let (next, overflow) = expandedBytes.addingReportingOverflow(UInt64(max(0, count)))
            guard !overflow, next <= maxExpandedBytes else { throw PackageError.tooLarge }
            expandedBytes = next
        }
        func writeChecked(path: String, data: Data) throws {
            let entryOverhead = UInt64(data.count) + UInt64(path.utf8.count) + 96
            let (next, overflow) = writtenBytes.addingReportingOverflow(entryOverhead)
            guard !overflow, next <= effectiveMax else { throw PackageError.tooLarge }
            if freeSpace() < importMinFreeBytes { throw PackageError.noSpace }
            do {
                try writer.addEntry(path: path, data: data)
            } catch let error as AppleNotesZipWriter.WriterError {
                switch error {
                case .archiveTooLarge: throw PackageError.tooLarge
                case .invalidPath, .ioFailed: throw PackageError.noSpace
                }
            }
            writtenBytes = next
        }

        if let indexData = readIndex(), !indexData.isEmpty {
            try chargeExpanded(indexData.count)
            try writeChecked(path: "AppleJournalEntries/index.html", data: indexData)
        }

        var processedResources: [String: ProcessedResource] = [:]
        var writtenResourceNames: Set<String> = []
        var writtenSidecars: Set<String> = []
        var summary = Summary(entryCount: 0, convertedHEICCount: 0, copiedImageCount: 0, audioCount: 0, skippedMediaCount: 0)
        var verified = false

        func allocateConvertedName(from originalName: String, ext: String) -> String {
            let candidate = replaceExtension(originalName, with: ext)
            let candidateLower = candidate.lowercased()
            let origLower = originalName.lowercased()
            if candidateLower == origLower
                || (!writtenResourceNames.contains(candidateLower) && !sourceHasResource(candidate)) {
                return candidate
            }
            let stem = resourceStem(originalName) ?? originalName
            var suffix = 1
            while true {
                let alt = suffix == 1 ? "\(stem)_converted.\(ext)" : "\(stem)_converted_\(suffix).\(ext)"
                let altLower = alt.lowercased()
                if !writtenResourceNames.contains(altLower) && !sourceHasResource(alt) {
                    return alt
                }
                suffix += 1
            }
        }

        for (fileName, readHTML) in entryNamesAndReaders {
            guard isSafeLeafName(fileName) else { continue }
            try autoreleasepool {
                let htmlData: Data
                do {
                    htmlData = try readHTML()
                } catch PackageError.tooLarge, BoundedZipReader.ReaderError.entryTooLarge {
                    throw PackageError.tooLarge
                } catch {
                    throw PackageError.unreadable
                }
                try chargeExpanded(htmlData.count)
                guard looksLikeAppleJournalHTML(htmlData) else { return }
                verified = true

                var html = String(decoding: htmlData, as: UTF8.self)
                let refs = extractReferencedResources(from: html)

                for ref in refs {
                    try autoreleasepool {
                        let lower = ref.name.lowercased()
                        guard !chromeResourceNames.contains(lower) else { return }

                        // Copy companion `<UUID>.json` timestamp sidecar once (including for video/other).
                        if let stem = resourceStem(ref.name) {
                            let sidecarKey = stem.lowercased()
                            if writtenSidecars.insert(sidecarKey).inserted {
                                if let sidecar = try? readResource("\(stem).json", maxSidecarJSONBytes), !sidecar.isEmpty {
                                    try chargeExpanded(sidecar.count)
                                    try writeChecked(path: "AppleJournalEntries/Resources/\(stem).json", data: sidecar)
                                }
                            }
                        }

                        if ref.kind == .other {
                            return
                        }

                        if let cached = processedResources[lower] {
                            if case .written(let finalName) = cached, finalName != ref.name {
                                html = rewriteResourceRef(in: html, from: ref.name, to: finalName)
                            }
                            return
                        }

                        let ext = (ref.name as NSString).pathExtension.lowercased()
                        if ref.kind == .audio || audioExtensions.contains(ext) {
                            let audioData: Data?
                            do {
                                audioData = try readResource(ref.name, maxAudioBytes)
                            } catch BoundedZipReader.ReaderError.entryTooLarge {
                                audioData = nil
                            } catch {
                                audioData = nil
                            }
                            if let audioData, !audioData.isEmpty {
                                try chargeExpanded(audioData.count)
                                try writeChecked(path: "AppleJournalEntries/Resources/\(ref.name)", data: audioData)
                                processedResources[lower] = .written(ref.name)
                                writtenResourceNames.insert(lower)
                                summary.audioCount += 1
                            } else {
                                processedResources[lower] = .skipped
                                summary.skippedMediaCount += 1
                            }
                            return
                        }

                        if ref.kind == .image {
                            let rawData: Data?
                            do {
                                rawData = try readResource(ref.name, maxRawImageBytes)
                            } catch {
                                rawData = nil
                            }
                            guard let rawData, !rawData.isEmpty else {
                                processedResources[lower] = .skipped
                                summary.skippedMediaCount += 1
                                return
                            }
                            try chargeExpanded(rawData.count)

                            if looksLikeHEIC(rawData) || ext == "heic" || ext == "heif" {
                                if let jpegData = convertHEICDataToJPEG(rawData),
                                   jpegData.count <= maxConvertedImageBytes {
                                    let finalName = (ext == "heic" || ext == "heif")
                                        ? allocateConvertedName(from: ref.name, ext: "jpg")
                                        : ref.name
                                    try writeChecked(path: "AppleJournalEntries/Resources/\(finalName)", data: jpegData)
                                    processedResources[lower] = .written(finalName)
                                    writtenResourceNames.insert(finalName.lowercased())
                                    if finalName != ref.name {
                                        html = rewriteResourceRef(in: html, from: ref.name, to: finalName)
                                    }
                                    summary.convertedHEICCount += 1
                                } else {
                                    processedResources[lower] = .skipped
                                    summary.skippedMediaCount += 1
                                }
                            } else if looksLikeSupportedRasterImage(rawData) {
                                guard rawData.count <= maxConvertedImageBytes else {
                                    processedResources[lower] = .skipped
                                    summary.skippedMediaCount += 1
                                    return
                                }
                                try writeChecked(path: "AppleJournalEntries/Resources/\(ref.name)", data: rawData)
                                processedResources[lower] = .written(ref.name)
                                writtenResourceNames.insert(lower)
                                summary.copiedImageCount += 1
                            } else if let jpegData = convertHEICDataToJPEG(rawData),
                                      jpegData.count <= maxConvertedImageBytes {
                                // Fallback for TIFF/BMP/platform-only images ImageIO can decode.
                                let finalName = allocateConvertedName(from: ref.name, ext: "jpg")
                                try writeChecked(path: "AppleJournalEntries/Resources/\(finalName)", data: jpegData)
                                processedResources[lower] = .written(finalName)
                                writtenResourceNames.insert(finalName.lowercased())
                                if finalName != ref.name {
                                    html = rewriteResourceRef(in: html, from: ref.name, to: finalName)
                                }
                                summary.convertedHEICCount += 1
                            } else {
                                processedResources[lower] = .skipped
                                summary.skippedMediaCount += 1
                            }
                        }
                    }
                }

                try writeChecked(path: "AppleJournalEntries/Entries/\(fileName)", data: Data(html.utf8))
                summary.entryCount += 1
            }
        }

        guard verified, summary.entryCount > 0 else {
            throw PackageError.notAppleJournal
        }

        do {
            try writer.finish()
        } catch let error as AppleNotesZipWriter.WriterError {
            switch error {
            case .archiveTooLarge: throw PackageError.tooLarge
            case .invalidPath, .ioFailed: throw PackageError.noSpace
            }
        }
        return summary
    }

    // MARK: - ImageIO HEIC -> JPEG conversion

    /// Convert HEIC/HEIF (or other Apple ImageIO-readable) image data to JPEG,
    /// preserving EXIF capture date and orientation properties while rejecting
    /// extreme pixel-dimension bombs before decoding.
    static func convertHEICDataToJPEG(_ data: Data) -> Data? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(src) > 0 else {
            return nil
        }
        let primary = CGImageSourceGetPrimaryImageIndex(src)
        if let props = CGImageSourceCopyPropertiesAtIndex(src, primary, nil) as? [CFString: Any] {
            let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
            let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
            if width <= 0 || height <= 0
                || width > maxImageDimension || height > maxImageDimension
                || Int64(width) * Int64(height) > Int64(maxImagePixels) {
                return nil
            }
        }
        let out = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(
            out as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let options = [kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary
        CGImageDestinationAddImageFromSource(dst, src, primary, options)
        guard CGImageDestinationFinalize(dst), out.length > 0 else {
            return nil
        }
        return out as Data
    }

    /// True when `data` begins with an ISO-BMFF `ftyp` box declaring a HEIC/HEIF brand.
    static func looksLikeHEIC(_ data: Data) -> Bool {
        guard data.count >= 12 else { return false }
        let bytes = [UInt8](data.prefix(min(data.count, 64)))
        guard bytes[4] == 0x66, bytes[5] == 0x74, bytes[6] == 0x79, bytes[7] == 0x70 else {
            return false // "ftyp"
        }
        func isHEICBrand(_ slice: ArraySlice<UInt8>) -> Bool {
            guard slice.count == 4, let s = String(bytes: slice, encoding: .ascii) else { return false }
            return ["heic", "heix", "hevc", "hevx", "heim", "heis", "mif1", "msf1"].contains(s)
        }
        if isHEICBrand(bytes[8..<12]) { return true }
        let boxLen = Int(UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3]))
        let end = min(boxLen, bytes.count)
        var offset = 16
        while offset + 4 <= end {
            if isHEICBrand(bytes[offset..<(offset + 4)]) { return true }
            offset += 4
        }
        return false
    }

    /// True when `data` starts with genuine PNG, JPEG, WebP, or GIF magic bytes.
    static func looksLikeSupportedRasterImage(_ data: Data) -> Bool {
        let bytes = [UInt8](data.prefix(12))
        if bytes.count >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF {
            return true // JPEG
        }
        if bytes.count >= 8 && bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47
            && bytes[4] == 0x0D && bytes[5] == 0x0A && bytes[6] == 0x1A && bytes[7] == 0x0A {
            return true // PNG
        }
        if bytes.count >= 6 && bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x38
            && (bytes[4] == 0x37 || bytes[4] == 0x39) && bytes[5] == 0x61 {
            return true // GIF
        }
        if bytes.count >= 12 && bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46
            && bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50 {
            return true // WebP
        }
        return false
    }

    // MARK: - HTML scanning

    private enum ResourceKind {
        case image
        case audio
        case other
    }

    private struct ResourceRef: Equatable {
        var name: String
        var kind: ResourceKind
    }

    private static let chromeClassTokens: Set<String> = [
        "photobannericon",
        "mediaplayicon",
        "audioplaybutton",
    ]

    private static func looksLikeAppleJournalHTML(_ data: Data) -> Bool {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return false
        }
        let hasContainer = text.contains("class=\"pageContainer\"") || text.contains("class='pageContainer'")
        let hasSection = text.contains("pageHeader")
            || text.contains("bodyText")
            || text.contains("assetGrid")
            || text.contains("reflectionPrompt")
        return hasContainer && hasSection
    }

    private static func extractReferencedResources(from html: String) -> [ResourceRef] {
        var refs: [ResourceRef] = []
        var seen: Set<String> = []
        var inAudio = false
        var inVideo = false

        var index = html.startIndex
        while index < html.endIndex {
            guard let lt = html[index...].firstIndex(of: "<") else { break }
            let afterLT = html.index(after: lt)
            if afterLT >= html.endIndex { break }

            // Skip comments
            if html[afterLT...].hasPrefix("!--") {
                if let end = html.range(of: "-->", range: afterLT..<html.endIndex) {
                    index = end.upperBound
                    continue
                }
                break
            }
            guard let gt = findTagEnd(in: html, from: afterLT) else { break }
            let rawTag = String(html[afterLT..<gt]).trimmingCharacters(in: .whitespacesAndNewlines)
            index = html.index(after: gt)
            guard !rawTag.isEmpty, !rawTag.hasPrefix("!"), !rawTag.hasPrefix("?") else { continue }

            let isClosing = rawTag.hasPrefix("/")
            let body = isClosing ? String(rawTag.dropFirst()).trimmingCharacters(in: .whitespaces) : rawTag
            let parts = body.split(maxSplits: 1, whereSeparator: { $0.isWhitespace || $0 == "/" })
            guard let first = parts.first else { continue }
            let name = first.lowercased()

            if !isClosing && !rawTag.hasSuffix("/") && (name == "script" || name == "style") {
                index = skipRawElement(in: html, from: index, tagName: name)
                continue
            }

            let attrSource = parts.count > 1 ? String(parts[1]) : ""
            let attrs = isClosing ? [:] : parseAttributes(attrSource)

            if name == "audio" {
                if isClosing {
                    inAudio = false
                } else {
                    inAudio = !rawTag.hasSuffix("/")
                    if let src = attrs["src"], let res = resolveResourceName(src) {
                        if seen.insert("a:\(res.lowercased())").inserted {
                            refs.append(ResourceRef(name: res, kind: .audio))
                        }
                    }
                }
                continue
            }
            if name == "video" {
                if isClosing {
                    inVideo = false
                } else {
                    inVideo = !rawTag.hasSuffix("/")
                    if let src = attrs["src"], let res = resolveResourceName(src) {
                        if seen.insert("o:\(res.lowercased())").inserted {
                            refs.append(ResourceRef(name: res, kind: .other))
                        }
                    }
                }
                continue
            }
            if isClosing { continue }

            if name == "img" {
                if let cls = attrs["class"] {
                    let tokens = cls.split(whereSeparator: { $0.isWhitespace }).map { $0.lowercased() }
                    if tokens.contains(where: { chromeClassTokens.contains($0) }) {
                        continue
                    }
                }
                if let src = attrs["src"], let res = resolveResourceName(src) {
                    if seen.insert("i:\(res.lowercased())").inserted {
                        refs.append(ResourceRef(name: res, kind: .image))
                    }
                }
            } else if name == "source" {
                guard let src = attrs["src"], let res = resolveResourceName(src) else { continue }
                let ext = (res as NSString).pathExtension.lowercased()
                let mime = attrs["type"]?.lowercased() ?? ""
                if inAudio || (!inVideo && (mime.hasPrefix("audio/") || audioExtensions.contains(ext))) {
                    if seen.insert("a:\(res.lowercased())").inserted {
                        refs.append(ResourceRef(name: res, kind: .audio))
                    }
                } else if inVideo {
                    if seen.insert("o:\(res.lowercased())").inserted {
                        refs.append(ResourceRef(name: res, kind: .other))
                    }
                }
            }
        }
        return refs
    }

    private static func skipRawElement(in html: String, from start: String.Index, tagName: String) -> String.Index {
        let needle = "</\(tagName)"
        var search = start
        while let range = html.range(of: needle, options: [.caseInsensitive], range: search..<html.endIndex) {
            let after = range.upperBound
            if after < html.endIndex {
                let ch = html[after]
                if ch == ">" {
                    return html.index(after: after)
                }
                if ch.isWhitespace || ch == "/" {
                    if let gt = html[after...].firstIndex(of: ">") {
                        return html.index(after: gt)
                    }
                    return html.endIndex
                }
            }
            search = after
        }
        return html.endIndex
    }

    private static func findTagEnd(in html: String, from start: String.Index) -> String.Index? {
        var quote: Character?
        var idx = start
        while idx < html.endIndex {
            let ch = html[idx]
            if let q = quote {
                if ch == q { quote = nil }
            } else if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch == ">" {
                return idx
            }
            idx = html.index(after: idx)
        }
        return nil
    }

    /// Single-pass quote-aware attribute parser over a tag's attribute tail.
    /// Never indexes across separate strings and never matches keys inside quoted values.
    private static func parseAttributes(_ tail: String) -> [String: String] {
        var result: [String: String] = [:]
        var idx = tail.startIndex
        let end = tail.endIndex

        while idx < end {
            while idx < end && (tail[idx].isWhitespace || tail[idx] == "/") {
                idx = tail.index(after: idx)
            }
            if idx >= end { break }

            let keyStart = idx
            while idx < end && !tail[idx].isWhitespace && tail[idx] != "=" && tail[idx] != "/" {
                idx = tail.index(after: idx)
            }
            let key = String(tail[keyStart..<idx]).lowercased()
            if key.isEmpty {
                if idx < end { idx = tail.index(after: idx) }
                continue
            }

            while idx < end && tail[idx].isWhitespace {
                idx = tail.index(after: idx)
            }

            if idx < end && tail[idx] == "=" {
                idx = tail.index(after: idx)
                while idx < end && tail[idx].isWhitespace {
                    idx = tail.index(after: idx)
                }
                guard idx < end else {
                    if result[key] == nil { result[key] = "" }
                    break
                }
                let ch = tail[idx]
                if ch == "\"" || ch == "'" {
                    idx = tail.index(after: idx)
                    let valStart = idx
                    if let valEnd = tail[valStart...].firstIndex(of: ch) {
                        if result[key] == nil { result[key] = String(tail[valStart..<valEnd]) }
                        idx = tail.index(after: valEnd)
                    } else {
                        if result[key] == nil { result[key] = String(tail[valStart..<end]) }
                        idx = end
                    }
                } else {
                    let valStart = idx
                    while idx < end && !tail[idx].isWhitespace && tail[idx] != "/" {
                        idx = tail.index(after: idx)
                    }
                    if result[key] == nil { result[key] = String(tail[valStart..<idx]) }
                }
            } else if result[key] == nil {
                result[key] = ""
            }
        }
        return result
    }

    private static func decodeHTMLEntities(_ input: String) -> String {
        guard input.contains("&") else { return input }
        var out = ""
        var idx = input.startIndex
        while idx < input.endIndex {
            guard let amp = input[idx...].firstIndex(of: "&") else {
                out.append(contentsOf: input[idx...])
                break
            }
            out.append(contentsOf: input[idx..<amp])
            let afterAmp = input.index(after: amp)
            let scanLimit = input.index(afterAmp, offsetBy: 12, limitedBy: input.endIndex) ?? input.endIndex
            if let semi = input[afterAmp..<scanLimit].firstIndex(of: ";") {
                let entity = String(input[afterAmp..<semi])
                if let decoded = decodeSingleEntity(entity) {
                    out.append(decoded)
                    idx = input.index(after: semi)
                    continue
                }
            }
            out.append("&")
            idx = afterAmp
        }
        return out
    }

    private static func decodeSingleEntity(_ entity: String) -> String? {
        if entity.hasPrefix("#x") || entity.hasPrefix("#X"),
           let code = UInt32(entity.dropFirst(2), radix: 16),
           let scalar = UnicodeScalar(code) {
            return String(scalar)
        }
        if entity.hasPrefix("#"),
           let code = UInt32(entity.dropFirst(1), radix: 10),
           let scalar = UnicodeScalar(code) {
            return String(scalar)
        }
        switch entity {
        case "amp": return "&"
        case "apos": return "'"
        case "quot": return "\""
        case "lt": return "<"
        case "gt": return ">"
        default: return nil
        }
    }

    private static func resolveResourceName(_ rawSrc: String) -> String? {
        let trimmed = decodeHTMLEntities(rawSrc).trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        guard !trimmed.isEmpty,
              !lower.hasPrefix("http://"),
              !lower.hasPrefix("https://"),
              !lower.hasPrefix("data:") else {
            return nil
        }
        let noQuery = trimmed.split(separator: "?", maxSplits: 1).first.map(String.init) ?? trimmed
        let noFrag = noQuery.split(separator: "#", maxSplits: 1).first.map(String.init) ?? noQuery
        let decoded = (noFrag.removingPercentEncoding ?? noFrag).replacingOccurrences(of: "\\", with: "/")
        let prefixes = ["../Resources/", "./Resources/", "Resources/", "../resources/", "./resources/", "resources/"]
        var leaf: String?
        for prefix in prefixes {
            if decoded.hasPrefix(prefix) {
                leaf = String(decoded.dropFirst(prefix.count))
                break
            }
        }
        guard let leaf, isSafeLeafName(leaf) else { return nil }
        return leaf
    }

    private static func rewriteResourceRef(in html: String, from oldName: String, to newName: String) -> String {
        var result = html
        let encodedOld = oldName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? oldName
        let encodedNew = newName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? newName
        let htmlOld = oldName.replacingOccurrences(of: "&", with: "&amp;")
        let htmlNew = newName.replacingOccurrences(of: "&", with: "&amp;")
        let prefixes = ["../Resources/", "./Resources/", "Resources/", "../resources/", "./resources/", "resources/"]
        for (a, b) in [(oldName, newName), (encodedOld, encodedNew), (htmlOld, htmlNew)] {
            for prefix in prefixes {
                result = result.replacingOccurrences(of: "\(prefix)\(a)", with: "\(prefix)\(b)")
            }
        }
        return result
    }

    // MARK: - Path helpers

    private static func discoverDirectoryLayout(_ url: URL) -> (root: URL, entries: URL)? {
        let direct = url.appendingPathComponent("Entries", isDirectory: true)
        if isRealDirectory(direct) {
            return (url, direct)
        }
        let nestedRoot = url.appendingPathComponent("AppleJournalEntries", isDirectory: true)
        let nestedEntries = nestedRoot.appendingPathComponent("Entries", isDirectory: true)
        if isRealDirectory(nestedRoot) && isRealDirectory(nestedEntries) {
            return (nestedRoot, nestedEntries)
        }
        return nil
    }

    private static func discoverZipLayout(_ reader: BoundedZipReader) -> (prefix: String, entries: [BoundedZipReader.Entry])? {
        var groups: [String: [BoundedZipReader.Entry]] = [:]
        for entry in reader.entries {
            if entry.name.hasSuffix("/") || isIgnoredZipPath(entry.name) || !isSafeRelativePath(entry.name) {
                continue
            }
            let parts = entry.name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            if parts.count == 2 && parts[0].lowercased() == "entries" && isHTMLFilename(parts[1]) && !parts[1].hasPrefix(".") {
                groups["", default: []].append(entry)
            } else if parts.count == 3 && !parts[0].isEmpty && parts[1].lowercased() == "entries" && isHTMLFilename(parts[2]) && !parts[2].hasPrefix(".") {
                groups["\(parts[0])/", default: []].append(entry)
            }
        }
        if groups.count == 1, let (prefix, list) = groups.first {
            return (prefix, list.sorted { $0.name < $1.name })
        }
        if let rootList = groups[""] {
            return ("", rootList.sorted { $0.name < $1.name })
        }
        return nil
    }

    private static func isRealDirectory(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else {
            return false
        }
        return values.isSymbolicLink != true && values.isDirectory == true
    }

    private static func isSymbolicLink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
    }

    private static func isHTMLFilename(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return ext == "html" || ext == "htm"
    }

    private static func isSafeLeafName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && !name.contains("\\") && !name.contains("\0") && name != "." && name != ".."
    }

    private static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0") else {
            return false
        }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".."
        }
    }

    private static func isIgnoredZipPath(_ path: String) -> Bool {
        path.split(separator: "/").contains { part in
            part == "__MACOSX" || part.lowercased() == ".ds_store" || part.hasPrefix("._")
        }
    }

    private static func resourceStem(_ name: String) -> String? {
        guard let dot = name.lastIndex(of: "."), dot > name.startIndex else { return nil }
        return String(name[..<dot])
    }

    private static func replaceExtension(_ name: String, with ext: String) -> String {
        if let stem = resourceStem(name) {
            return "\(stem).\(ext)"
        }
        return "\(name).\(ext)"
    }

    private static func readPrefix(of url: URL, maxBytes: Int) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: maxBytes)
    }

    private static func readBoundedFile(_ url: URL, maxBytes: Int) throws -> Data {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isSymbolicLink != true,
              values.isRegularFile == true else {
            throw PackageError.unreadable
        }
        if let size = values.fileSize, size > maxBytes {
            throw PackageError.tooLarge
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            throw PackageError.unreadable
        }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxBytes + 1) else {
            throw PackageError.unreadable
        }
        if data.count > maxBytes {
            throw PackageError.tooLarge
        }
        return data
    }

    private final class DirectorySource {
        let rootDir: URL
        let resourcesDir: URL
        let indexURL: URL
        private lazy var resourceNamesByLower: [String: URL] = {
            guard isRealDirectory(resourcesDir),
                  let items = try? FileManager.default.contentsOfDirectory(
                      at: resourcesDir,
                      includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                      options: [.skipsHiddenFiles]
                  ) else {
                return [:]
            }
            var map: [String: URL] = [:]
            for item in items {
                map[item.lastPathComponent.lowercased()] = item
            }
            return map
        }()

        init(rootDir: URL, resourcesDir: URL, indexURL: URL) {
            self.rootDir = rootDir
            self.resourcesDir = resourcesDir
            self.indexURL = indexURL
        }

        func readIndex() -> Data? {
            try? readBoundedFile(indexURL, maxBytes: maxIndexHTMLBytes)
        }

        func hasResource(_ name: String) -> Bool {
            guard isSafeLeafName(name), isRealDirectory(resourcesDir) else { return false }
            let direct = resourcesDir.appendingPathComponent(name, isDirectory: false)
            if FileManager.default.fileExists(atPath: direct.path) {
                return true
            }
            return resourceNamesByLower[name.lowercased()] != nil
        }

        func readResource(_ name: String, maxBytes: Int) throws -> Data? {
            guard isSafeLeafName(name), isRealDirectory(resourcesDir) else { return nil }
            let direct = resourcesDir.appendingPathComponent(name, isDirectory: false)
            if FileManager.default.fileExists(atPath: direct.path) {
                return try readBoundedFile(direct, maxBytes: maxBytes)
            }
            if let fallback = resourceNamesByLower[name.lowercased()] {
                return try readBoundedFile(fallback, maxBytes: maxBytes)
            }
            return nil
        }
    }
}

// MARK: - Minimal zero-dependency bounded ZIP reader (STORED + DEFLATE)

/// Read-only bounded PKWARE ZIP reader supporting method 0 (STORED) and method 8
/// (raw RFC 1951 DEFLATE via Apple's `Compression` framework) with CRC-32 verification,
/// exact inflate-length checking, and cumulative expanded-byte bounds.
final class BoundedZipReader {
    struct Entry {
        let name: String
        let flags: UInt16
        let compressionMethod: UInt16
        let crc32: UInt32
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let localHeaderOffset: UInt64
    }

    enum ReaderError: Error {
        case invalidArchive
        case unsupportedCompression
        case entryTooLarge
        case ioFailed
    }

    let entries: [Entry]
    private let entriesByLowerName: [String: Entry]
    private let fileURL: URL
    private let fileSize: UInt64
    private let maxTotalExpandedBytes: UInt64
    private var totalExpandedBytes: UInt64 = 0

    init(url: URL, maxTotalExpandedBytes: UInt64 = AppleJournalImportPackager.maxExpandedBytes) throws {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isSymbolicLink != true,
              values.isRegularFile == true,
              let size = values.fileSize,
              size >= 22 else {
            throw ReaderError.invalidArchive
        }
        self.fileURL = url
        self.fileSize = UInt64(size)
        self.maxTotalExpandedBytes = maxTotalExpandedBytes

        guard let handle = try? FileHandle(forReadingFrom: url) else {
            throw ReaderError.ioFailed
        }
        defer { try? handle.close() }

        // Verify ZIP local file header magic `PK\x03\x04`.
        guard let head = try? handle.read(upToCount: 4), head.count == 4 else {
            throw ReaderError.invalidArchive
        }
        let magic = Self.readUInt32LE(head, at: 0)
        guard magic == 0x0403_4B50 else {
            throw ReaderError.invalidArchive
        }

        // Locate End of Central Directory (EOCD) within the last 65,557 bytes.
        let searchWindow = min(fileSize, UInt64(65_557))
        let tailStart = fileSize - searchWindow
        try handle.seek(toOffset: tailStart)
        guard let tail = try? handle.read(upToCount: Int(searchWindow)), tail.count >= 22 else {
            throw ReaderError.invalidArchive
        }

        var eocdOffset: Int?
        var cursor = tail.count - 22
        while cursor >= 0 {
            if Self.readUInt32LE(tail, at: cursor) == 0x0605_4B50 {
                let commentLen = Int(Self.readUInt16LE(tail, at: cursor + 20))
                if cursor + 22 + commentLen == tail.count {
                    eocdOffset = cursor
                    break
                }
            }
            if cursor == 0 { break }
            cursor -= 1
        }
        guard let eocd = eocdOffset else { throw ReaderError.invalidArchive }

        var totalEntries = UInt64(Self.readUInt16LE(tail, at: eocd + 10))
        var cdSize = UInt64(Self.readUInt32LE(tail, at: eocd + 12))
        var cdOffset = UInt64(Self.readUInt32LE(tail, at: eocd + 16))

        // Support ZIP64 EOCD Locator immediately preceding EOCD when any field is sentinel.
        if totalEntries == 0xFFFF || cdSize == 0xFFFF_FFFF || cdOffset == 0xFFFF_FFFF {
            guard eocd >= 20,
                  Self.readUInt32LE(tail, at: eocd - 20) == 0x0706_4B50 else {
                throw ReaderError.invalidArchive
            }
            let zip64EOCDOffset = Self.readUInt64LE(tail, at: eocd - 12)
            guard zip64EOCDOffset <= fileSize, fileSize - zip64EOCDOffset >= 56 else {
                throw ReaderError.invalidArchive
            }
            try handle.seek(toOffset: zip64EOCDOffset)
            guard let z64 = try? handle.read(upToCount: 56),
                  z64.count == 56,
                  Self.readUInt32LE(z64, at: 0) == 0x0606_4B50 else {
                throw ReaderError.invalidArchive
            }
            totalEntries = Self.readUInt64LE(z64, at: 32)
            cdSize = Self.readUInt64LE(z64, at: 40)
            cdOffset = Self.readUInt64LE(z64, at: 48)
        }

        // Bound central directory size to 64 MiB and 250k entries.
        guard totalEntries <= 250_000,
              cdSize <= 64 * 1024 * 1024,
              cdOffset <= fileSize,
              cdSize <= fileSize - cdOffset else {
            throw ReaderError.invalidArchive
        }

        try handle.seek(toOffset: cdOffset)
        guard let cd = try? handle.read(upToCount: Int(cdSize)), UInt64(cd.count) == cdSize else {
            throw ReaderError.invalidArchive
        }

        var parsed: [Entry] = []
        var byLower: [String: Entry] = [:]
        var pos = 0
        while pos + 46 <= cd.count && UInt64(parsed.count) < totalEntries {
            guard Self.readUInt32LE(cd, at: pos) == 0x0201_4B50 else {
                throw ReaderError.invalidArchive
            }
            let flags = Self.readUInt16LE(cd, at: pos + 8)
            let method = Self.readUInt16LE(cd, at: pos + 10)
            let crc = Self.readUInt32LE(cd, at: pos + 16)
            var compSize = UInt64(Self.readUInt32LE(cd, at: pos + 20))
            var uncompSize = UInt64(Self.readUInt32LE(cd, at: pos + 24))
            let nameLen = Int(Self.readUInt16LE(cd, at: pos + 28))
            let extraLen = Int(Self.readUInt16LE(cd, at: pos + 30))
            let commentLen = Int(Self.readUInt16LE(cd, at: pos + 32))
            var localOffset = UInt64(Self.readUInt32LE(cd, at: pos + 42))

            let nameStart = pos + 46
            let extraStart = nameStart + nameLen
            let nextPos = extraStart + extraLen + commentLen
            guard nextPos <= cd.count else { throw ReaderError.invalidArchive }

            let nameData = cd[nameStart..<extraStart]
            let name = String(decoding: nameData, as: UTF8.self)

            // Parse ZIP64 extra field (header ID 0x0001) strictly when any 32-bit field is sentinel.
            if compSize == 0xFFFF_FFFF || uncompSize == 0xFFFF_FFFF || localOffset == 0xFFFF_FFFF {
                var epos = extraStart
                let extraEnd = extraStart + extraLen
                var resolved = false
                while epos + 4 <= extraEnd {
                    let headerID = Self.readUInt16LE(cd, at: epos)
                    let fieldLen = Int(Self.readUInt16LE(cd, at: epos + 2))
                    let fieldStart = epos + 4
                    let fieldEnd = fieldStart + fieldLen
                    guard fieldEnd <= extraEnd else { throw ReaderError.invalidArchive }
                    if headerID == 0x0001 {
                        var fpos = fieldStart
                        if uncompSize == 0xFFFF_FFFF {
                            guard fpos + 8 <= fieldEnd else { throw ReaderError.invalidArchive }
                            uncompSize = Self.readUInt64LE(cd, at: fpos)
                            fpos += 8
                        }
                        if compSize == 0xFFFF_FFFF {
                            guard fpos + 8 <= fieldEnd else { throw ReaderError.invalidArchive }
                            compSize = Self.readUInt64LE(cd, at: fpos)
                            fpos += 8
                        }
                        if localOffset == 0xFFFF_FFFF {
                            guard fpos + 8 <= fieldEnd else { throw ReaderError.invalidArchive }
                            localOffset = Self.readUInt64LE(cd, at: fpos)
                        }
                        resolved = true
                        break
                    }
                    epos = fieldEnd
                }
                guard resolved else { throw ReaderError.invalidArchive }
            }

            let entry = Entry(
                name: name,
                flags: flags,
                compressionMethod: method,
                crc32: crc,
                compressedSize: compSize,
                uncompressedSize: uncompSize,
                localHeaderOffset: localOffset
            )
            parsed.append(entry)
            byLower[name.lowercased()] = entry
            pos = nextPos
        }

        self.entries = parsed
        self.entriesByLowerName = byLower
    }

    func record(namedCaseInsensitive name: String) -> Entry? {
        entriesByLowerName[name.lowercased()]
    }

    func readEntry(_ entry: Entry, maxBytes: Int) throws -> Data {
        guard (entry.flags & 0x0001) == 0 else {
            throw ReaderError.unsupportedCompression
        }
        guard entry.uncompressedSize <= UInt64(maxBytes),
              entry.compressedSize <= UInt64(maxBytes) + 65_536 else {
            throw ReaderError.entryTooLarge
        }
        let (projectedExpanded, expOverflow) = totalExpandedBytes.addingReportingOverflow(entry.uncompressedSize)
        guard !expOverflow, projectedExpanded <= maxTotalExpandedBytes else {
            throw ReaderError.entryTooLarge
        }
        guard entry.localHeaderOffset <= fileSize, fileSize - entry.localHeaderOffset >= 30 else {
            throw ReaderError.invalidArchive
        }
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
            throw ReaderError.ioFailed
        }
        defer { try? handle.close() }

        try handle.seek(toOffset: entry.localHeaderOffset)
        guard let local = try? handle.read(upToCount: 30),
              local.count == 30,
              Self.readUInt32LE(local, at: 0) == 0x0403_4B50 else {
            throw ReaderError.invalidArchive
        }
        let localFlags = Self.readUInt16LE(local, at: 6)
        guard (localFlags & 0x0001) == 0 else {
            throw ReaderError.unsupportedCompression
        }
        let nameLen = UInt64(Self.readUInt16LE(local, at: 26))
        let extraLen = UInt64(Self.readUInt16LE(local, at: 28))
        let (step1, o1) = entry.localHeaderOffset.addingReportingOverflow(30)
        let (step2, o2) = step1.addingReportingOverflow(nameLen)
        let (dataOffset, o3) = step2.addingReportingOverflow(extraLen)
        guard !o1, !o2, !o3, dataOffset <= fileSize, entry.compressedSize <= fileSize - dataOffset else {
            throw ReaderError.invalidArchive
        }

        try handle.seek(toOffset: dataOffset)
        let compressed = try handle.read(upToCount: Int(entry.compressedSize)) ?? Data()
        guard UInt64(compressed.count) == entry.compressedSize else {
            throw ReaderError.invalidArchive
        }

        let decoded: Data
        switch entry.compressionMethod {
        case 0: // STORED
            guard compressed.count <= maxBytes,
                  UInt64(compressed.count) == entry.uncompressedSize else {
                throw ReaderError.invalidArchive
            }
            decoded = compressed
        case 8: // DEFLATE (raw RFC 1951 — matches COMPRESSION_ZLIB in Apple's Compression framework)
            if entry.uncompressedSize == 0 {
                decoded = Data()
            } else {
                let expected = Int(entry.uncompressedSize)
                guard expected <= maxBytes else { throw ReaderError.entryTooLarge }
                decoded = try Self.inflateRawDeflate(compressed, expectedSize: expected, maxBytes: maxBytes)
            }
        default:
            throw ReaderError.unsupportedCompression
        }

        totalExpandedBytes = projectedExpanded
        guard AppleNotesZipWriter.crc32(decoded) == entry.crc32 else {
            throw ReaderError.invalidArchive
        }
        return decoded
    }

    private static func inflateRawDeflate(_ compressed: Data, expectedSize: Int, maxBytes: Int) throws -> Data {
        // Allocate exact expected size + 1 sentinel byte to detect lied-about uncompressed sizes.
        let cap = min(expectedSize + 1, maxBytes + 1)
        var output = Data(count: cap)
        let decodedCount: Int = output.withUnsafeMutableBytes { dstBuf in
            compressed.withUnsafeBytes { srcBuf in
                guard let dst = dstBuf.bindMemory(to: UInt8.self).baseAddress,
                      let src = srcBuf.bindMemory(to: UInt8.self).baseAddress else {
                    return 0
                }
                return compression_decode_buffer(
                    dst,
                    cap,
                    src,
                    compressed.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard decodedCount == expectedSize, decodedCount <= maxBytes, decodedCount < cap else {
            throw ReaderError.invalidArchive
        }
        output.count = decodedCount
        return output
    }

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        let base = data.startIndex + offset
        return UInt16(data[base]) | (UInt16(data[base + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        return UInt32(data[base])
            | (UInt32(data[base + 1]) << 8)
            | (UInt32(data[base + 2]) << 16)
            | (UInt32(data[base + 3]) << 24)
    }

    private static func readUInt64LE(_ data: Data, at offset: Int) -> UInt64 {
        let lo = UInt64(readUInt32LE(data, at: offset))
        let hi = UInt64(readUInt32LE(data, at: offset + 4))
        return lo | (hi << 32)
    }
}
