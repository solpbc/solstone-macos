// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import Carbon
import CoreServices
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import os

private let appleNotesLog = Logger(subsystem: "app.solstone.observer", category: "apple-notes")

// MARK: - Types & Backend Seam

enum AppleNotesPermissionState: Equatable, Sendable {
    case granted
    case wouldPrompt
    case denied
    case targetNotRunning
    case timeout
    case otherError(Int32)
}

enum AppleNotesBackendError: Error, Equatable, Sendable {
    case permissionDenied
    case cancelled
    case notesUnavailable(String)
    case scriptError(code: Int, message: String)
    case timeout
    case inconsistentMetadata
    case invalidInput

    var isFatalSession: Bool {
        switch self {
        case .permissionDenied, .cancelled, .notesUnavailable:
            return true
        case .scriptError(let code, _):
            return code == -1743 || code == -128 || code == -600 || code == -609
        case .timeout, .inconsistentMetadata, .invalidInput:
            return false
        }
    }

    /// Closed content-free token safe for public unified logging.
    var logToken: String {
        switch self {
        case .permissionDenied: return "permission-denied"
        case .cancelled: return "cancelled"
        case .notesUnavailable: return "notes-unavailable"
        case .scriptError(let code, _): return "script-error-\(code)"
        case .timeout: return "timeout"
        case .inconsistentMetadata: return "inconsistent-metadata"
        case .invalidInput: return "invalid-input"
        }
    }
}

/// Thread-safe cooperative cancellation flag for detached Apple Notes export runs.
final class AppleNotesCancelFlag: @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(initialState: false)

    var isCancelled: Bool {
        state.withLock { $0 }
    }

    func cancel() {
        state.withLock { $0 = true }
    }
}

struct AppleNotesMetadata: Codable, Equatable, Sendable {
    let id: String
    let title: String
    let account: String
    let folder: [String]
    let createdAt: Date?
    let modifiedAt: Date?
    let modifiedEpoch: Int64
    let passwordProtected: Bool
}

struct AppleNotesSweep: Equatable, Sendable {
    let notes: [AppleNotesMetadata]
    let trashFoldersSkipped: Int
    let smartFoldersSkipped: Int
}

struct AppleNotesBodyFetch: Equatable, Sendable {
    let html: String?
    let plaintext: String?
    let degradedToPlaintext: Bool
}

protocol AppleNotesBackend: Sendable {
    func checkPermission(askUserIfNeeded: Bool) -> AppleNotesPermissionState
    func ensureNotesRunningHidden() -> AppleNotesPermissionState
    func sweepMetadata() throws -> AppleNotesSweep
    func fetchBody(noteID: String) throws -> AppleNotesBodyFetch
}

// MARK: - Zero-FDA Localized "Recently Deleted" Loader

enum AppleNotesTrashNames {
    static let loctablePath = "/System/Library/PrivateFrameworks/NotesShared.framework/Versions/A/Resources/Localizable.loctable"

    static let staticFallback: [String] = [
        "Recently Deleted", "Zuletzt gelöscht", "Suppr. récentes", "Supprimés récemment",
        "Recién eliminado", "Eliminados recientemente", "Eliminati di recente",
        "Apagados", "Apagados Recentemente", "最近削除した項目", "最近删除", "最近刪除",
        "최근 삭제된 항목", "Недавно удаленные", "Onlangs verwijderd", "Senast raderade",
        "Nylig slettet", "Senest slettede", "Äskettäin poistetut", "Ostatnio usunięte",
        "Nedávno smazané", "Son Silinenler", "المحذوفة مؤخرًا", "נמחקו לאחרונה",
    ]

    static func load(loctablePath: String = Self.loctablePath) -> Set<String> {
        var names = Set<String>(staticFallback)
        if let data = try? Data(contentsOf: URL(fileURLWithPath: loctablePath)),
           let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] {
            for (_, value) in plist {
                if let table = value as? [String: Any],
                   let localized = table["Recently Deleted"] as? String,
                   !localized.isEmpty {
                    names.insert(localized)
                }
            }
        }
        return Set(names.map(normalize))
    }

    static func normalize(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    static func isTrash(_ name: String, trashSet: Set<String>) -> Bool {
        trashSet.contains(normalize(name))
    }
}

// MARK: - Live Apple Notes Backend (macOS Automation, Zero FDA)

final class LiveAppleNotesBackend: AppleNotesBackend, @unchecked Sendable {
    static let notesBundleID = "com.apple.Notes"
    static let automationSettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!

    private let scriptQueue = DispatchQueue(label: "app.solstone.observer.apple-notes", qos: .userInitiated)
    private let trashSet: Set<String>

    init(loctablePath: String = AppleNotesTrashNames.loctablePath) {
        self.trashSet = AppleNotesTrashNames.load(loctablePath: loctablePath)
    }

    func checkPermission(askUserIfNeeded: Bool) -> AppleNotesPermissionState {
        let timeout: Double = askUserIfNeeded ? 60.0 : 10.0
        let sem = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable {
            var code: OSStatus = -99999
        }
        let box = Box()
        DispatchQueue.global(qos: .userInitiated).async {
            var target = AEAddressDesc()
            let createStatus = Self.notesBundleID.withCString { cstr in
                AECreateDesc(DescType(typeApplicationBundleID), cstr, strlen(cstr), &target)
            }
            if createStatus == noErr {
                box.code = AEDeterminePermissionToAutomateTarget(
                    &target,
                    AEEventClass(typeWildCard),
                    AEEventID(typeWildCard),
                    askUserIfNeeded
                )
                AEDisposeDesc(&target)
            } else {
                box.code = OSStatus(createStatus)
            }
            sem.signal()
        }
        if sem.wait(timeout: .now() + timeout) == .timedOut {
            return .timeout
        }
        switch box.code {
        case noErr: return .granted
        case -1744: return .wouldPrompt
        case -1743: return .denied
        case -600: return .targetNotRunning
        default: return .otherError(box.code)
        }
    }

    func ensureNotesRunningHidden() -> AppleNotesPermissionState {
        if !NSRunningApplication.runningApplications(withBundleIdentifier: Self.notesBundleID).isEmpty {
            return checkPermission(askUserIfNeeded: false)
        }
        guard let notesURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.notesBundleID) else {
            return .targetNotRunning
        }

        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.hides = true
        config.addsToRecentItems = false

        let sem = DispatchSemaphore(value: 0)
        NSWorkspace.shared.openApplication(at: notesURL, configuration: config) { _, _ in
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 15.0)

        var state = checkPermission(askUserIfNeeded: false)
        let deadline = Date().addingTimeInterval(20.0)
        while state == .targetNotRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.1)
            state = checkPermission(askUserIfNeeded: false)
        }
        return state
    }

    func sweepMetadata() throws -> AppleNotesSweep {
        let treeScript = """
        with timeout of 30 seconds
          tell application "Notes"
            set defAccId to ""
            try
              set defAccId to id of default account
            end try
            set accOut to {}
            set folOut to {}
            repeat with a in accounts
              set aId to id of a
              set aName to name of a
              set end of accOut to {aId, aName, (aId = defAccId)}
              repeat with f in folders of a
                set fId to id of f
                set fName to name of f
                set pId to ""
                try
                  set c to container of f
                  if class of c is folder then
                    set pId to id of c
                  end if
                end try
                set nCount to count of notes of f
                set isSmart to false
                if nCount > 0 then
                  try
                    set realFolderId to id of (container of (note 1 of f))
                    if realFolderId is not fId then
                      set isSmart to true
                    end if
                  end try
                end if
                set end of folOut to {fId, fName, aId, aName, pId, nCount, isSmart}
              end repeat
            end repeat
            return {accOut, folOut}
          end tell
        end timeout
        """

        let treeDesc = try runScript(treeScript)
        var accountCount = 0
        var defaultAccId = ""
        if let accList = treeDesc.atIndex(1) {
            let items = Self.descriptorList(accList)
            accountCount = items.count
            for item in items {
                let aId = item.atIndex(1)?.stringValue ?? ""
                let isDef = item.atIndex(3)?.booleanValue ?? false
                if isDef { defaultAccId = aId }
            }
        }

        struct RawFolder {
            let id: String
            let name: String
            let accountId: String
            let accountName: String
            let parentId: String?
            let noteCount: Int
            let isSmart: Bool
        }

        var rawFolders: [RawFolder] = []
        var byID: [String: RawFolder] = [:]
        if let folList = treeDesc.atIndex(2) {
            for item in Self.descriptorList(folList) {
                let fId = item.atIndex(1)?.stringValue ?? ""
                let fName = item.atIndex(2)?.stringValue ?? ""
                let aId = item.atIndex(3)?.stringValue ?? ""
                let aName = item.atIndex(4)?.stringValue ?? ""
                let pRaw = item.atIndex(5)?.stringValue ?? ""
                let nCount = Int(item.atIndex(6)?.int32Value ?? 0)
                let isSmart = item.atIndex(7)?.booleanValue ?? false
                let rf = RawFolder(
                    id: fId, name: fName, accountId: aId, accountName: aName,
                    parentId: pRaw.isEmpty ? nil : pRaw, noteCount: nCount, isSmart: isSmart
                )
                rawFolders.append(rf)
                byID[fId] = rf
            }
        }

        struct ResolvedFolder {
            let id: String
            let accountName: String
            let path: [String]
            let isTrash: Bool
            let isSmart: Bool
            let noteCount: Int
        }

        var resolvedFolders: [ResolvedFolder] = []
        var trashSkipped = 0
        var smartSkipped = 0
        for rf in rawFolders {
            var chain: [String] = []
            var visited = Set<String>()
            var cur: RawFolder? = rf
            var hasTrashAncestor = false
            while let node = cur, !visited.contains(node.id) {
                visited.insert(node.id)
                if AppleNotesTrashNames.isTrash(node.name, trashSet: trashSet) {
                    hasTrashAncestor = true
                }
                chain.append(node.name)
                cur = node.parentId.flatMap { byID[$0] }
            }
            chain.reverse()
            if rf.accountId != defaultAccId && accountCount > 1 && !rf.accountName.isEmpty {
                chain.insert(rf.accountName, at: 0)
            }
            if hasTrashAncestor { trashSkipped += 1 }
            if rf.isSmart { smartSkipped += 1 }
            resolvedFolders.append(ResolvedFolder(
                id: rf.id, accountName: rf.accountName, path: chain,
                isTrash: hasTrashAncestor, isSmart: rf.isSmart, noteCount: rf.noteCount
            ))
        }

        var notesByID: [String: AppleNotesMetadata] = [:]
        var orderedIDs: [String] = []
        for folder in resolvedFolders where !folder.isTrash && !folder.isSmart && folder.noteCount > 0 {
            let escapedFolderID = try Self.escapeAppleScript(folder.id)
            let bulkScript = """
            with timeout of 30 seconds
              tell application "Notes"
                set f to folder id "\(escapedFolderID)"
                set ids1 to id of notes of f
                set nNames to name of notes of f
                set cDates to creation date of notes of f
                set mDates to modification date of notes of f
                set pwFlags to password protected of notes of f
                set ids2 to id of notes of f
                return {ids1, nNames, cDates, mDates, pwFlags, ids2}
              end tell
            end timeout
            """

            var folderCaptured = false
            for attempt in 1...3 {
                let desc = try runScript(bulkScript)
                let ids1 = desc.atIndex(1).map { Self.descriptorList($0).map { $0.stringValue ?? "" } } ?? []
                let names = desc.atIndex(2).map { Self.descriptorList($0).map { $0.stringValue ?? "" } } ?? []
                let cDates = desc.atIndex(3).map { Self.descriptorList($0).map { $0.dateValue } } ?? []
                let mDates = desc.atIndex(4).map { Self.descriptorList($0).map { $0.dateValue } } ?? []
                let pwFlags = desc.atIndex(5).map { Self.descriptorList($0).map { $0.booleanValue } } ?? []
                let ids2 = desc.atIndex(6).map { Self.descriptorList($0).map { $0.stringValue ?? "" } } ?? []

                let consistent = (ids1 == ids2)
                    && (ids1.count == names.count)
                    && (ids1.count == cDates.count)
                    && (ids1.count == mDates.count)
                    && (ids1.count == pwFlags.count)

                if !consistent {
                    if attempt < 3 {
                        Thread.sleep(forTimeInterval: 0.5)
                        continue
                    }
                    throw AppleNotesBackendError.inconsistentMetadata
                }

                for idx in 0..<ids1.count {
                    let nid = ids1[idx]
                    guard !nid.isEmpty else { continue }
                    let meta = AppleNotesMetadata(
                        id: nid,
                        title: names[idx],
                        account: folder.accountName,
                        folder: folder.path,
                        createdAt: cDates[idx],
                        modifiedAt: mDates[idx],
                        modifiedEpoch: Int64(mDates[idx]?.timeIntervalSince1970 ?? 0),
                        passwordProtected: pwFlags[idx]
                    )
                    if let existing = notesByID[nid] {
                        if meta.folder.count > existing.folder.count {
                            notesByID[nid] = meta
                        }
                    } else {
                        notesByID[nid] = meta
                        orderedIDs.append(nid)
                    }
                }
                folderCaptured = true
                break
            }
            if !folderCaptured {
                throw AppleNotesBackendError.inconsistentMetadata
            }
        }

        let orderedNotes = orderedIDs.compactMap { notesByID[$0] }
        return AppleNotesSweep(
            notes: orderedNotes,
            trashFoldersSkipped: trashSkipped,
            smartFoldersSkipped: smartSkipped
        )
    }

    func fetchBody(noteID: String) throws -> AppleNotesBodyFetch {
        let escaped = try Self.escapeAppleScript(noteID)
        let bodyScript = """
        with timeout of 15 seconds
          tell application "Notes"
            return body of note id "\(escaped)"
          end tell
        end timeout
        """
        let ptScript = """
        with timeout of 15 seconds
          tell application "Notes"
            return plaintext of note id "\(escaped)"
          end tell
        end timeout
        """

        do {
            let html = try runScript(bodyScript).stringValue ?? ""
            var pt: String?
            if html.range(of: #"</(b|i|u|strike|s|em|strong|tt|span|font)>[^\s<]"#, options: .regularExpression) != nil {
                pt = try? runScript(ptScript).stringValue
            }
            return AppleNotesBodyFetch(html: html, plaintext: pt, degradedToPlaintext: false)
        } catch let error as AppleNotesBackendError {
            if error.isFatalSession { throw error }
            if error == .timeout {
                let pt = try runScript(ptScript).stringValue ?? ""
                return AppleNotesBodyFetch(html: nil, plaintext: pt, degradedToPlaintext: true)
            }
            throw error
        }
    }

    private func runScript(_ source: String) throws -> NSAppleEventDescriptor {
        try scriptQueue.sync {
            try autoreleasepool {
                var errDict: NSDictionary?
                guard let script = NSAppleScript(source: source) else {
                    throw AppleNotesBackendError.scriptError(code: -1, message: "NSAppleScript init failed")
                }
                let descriptor = script.executeAndReturnError(&errDict)
                if let errDict {
                    let code = (errDict[NSAppleScript.errorNumber] as? Int) ?? -1
                    let msg = (errDict[NSAppleScript.errorMessage] as? String) ?? String(describing: errDict)
                    switch code {
                    case -1743: throw AppleNotesBackendError.permissionDenied
                    case -128: throw AppleNotesBackendError.cancelled
                    case -600, -609: throw AppleNotesBackendError.notesUnavailable(msg)
                    case -1712: throw AppleNotesBackendError.timeout
                    default: throw AppleNotesBackendError.scriptError(code: code, message: msg)
                    }
                }
                return descriptor
            }
        }
    }

    private static func descriptorList(_ desc: NSAppleEventDescriptor) -> [NSAppleEventDescriptor] {
        guard desc.numberOfItems > 0 else { return [] }
        return (1...desc.numberOfItems).compactMap { desc.atIndex($0) }
    }

    private static func escapeAppleScript(_ raw: String) throws -> String {
        guard !raw.contains("\0") else { throw AppleNotesBackendError.invalidInput }
        return raw.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\t", with: "\\t")
    }
}

// MARK: - HTML -> Markdown Converter & Inline Image Extractor

struct AppleNotesExtractedImage: Equatable, Sendable {
    let fileName: String
    let archivePath: String
    let mimeType: String
    let data: Data
}

struct AppleNotesConvertedBody: Equatable, Sendable {
    let markdown: String
    let images: [AppleNotesExtractedImage]
}

enum AppleNotesHTMLConverter {
    static let maxInlineImageBytes = 25 * 1024 * 1024

    static func convert(
        html: String,
        plaintext: String?,
        noteSlug: String
    ) -> AppleNotesConvertedBody {
        var s = html
        var extractedImages: [AppleNotesExtractedImage] = []
        var seenImageHashes = Set<String>()

        // 1. Extract inline base64 data:image/... URIs BEFORE parsing HTML.
        if let imgRx = try? NSRegularExpression(
            pattern: #"<img\b[^>]*src="data:image/([a-zA-Z0-9.+-]+);base64,([^"]+)"[^>]*/?>"#,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) {
            let ns = s as NSString
            let matches = imgRx.matches(in: s, range: NSRange(location: 0, length: ns.length))
            var orderedReplacements: [(NSRange, String)] = []
            var nextImageIndex = 1
            for m in matches {
                let subtype = ns.substring(with: m.range(at: 1)).lowercased()
                let b64 = ns.substring(with: m.range(at: 2))
                    .replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
                guard let rawData = Data(base64Encoded: b64),
                      !rawData.isEmpty,
                      rawData.count <= maxInlineImageBytes,
                      let normalized = normalizeImageData(rawData, subtype: subtype) else {
                    orderedReplacements.append((m.range, ""))
                    continue
                }
                let hash = sha256Hex(normalized.data)
                if seenImageHashes.contains(hash) {
                    orderedReplacements.append((m.range, ""))
                    continue
                }
                seenImageHashes.insert(hash)
                let fileName = "\(noteSlug)-img-\(nextImageIndex).\(normalized.ext)"
                let archivePath = "assets/\(fileName)"
                nextImageIndex += 1
                extractedImages.append(AppleNotesExtractedImage(
                    fileName: fileName,
                    archivePath: archivePath,
                    mimeType: normalized.mime,
                    data: normalized.data
                ))
                orderedReplacements.append((m.range, "<div>![image](\(archivePath))</div>"))
            }
            for (range, replacement) in orderedReplacements.reversed() {
                s = (s as NSString).replacingCharacters(in: range, with: replacement)
            }
        }

        // 2. Unwrap <object> around <table>.
        s = s.replacingOccurrences(
            of: #"(?si)<object\b[^>]*>\s*(<table\b.*?</table>)\s*</object>"#,
            with: "$1",
            options: .regularExpression
        )

        // 3. Convert <table> blocks into GFM pipe tables.
        var tableBlocks: [String] = []
        if let tblRx = try? NSRegularExpression(pattern: #"<table\b[^>]*>.*?</table>"#, options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            let ns = s as NSString
            for m in tblRx.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed() {
                let token = "ZZZTABLEBLOCK\(tableBlocks.count)ZZZ"
                tableBlocks.append(convertTable(ns.substring(with: m.range)))
                s = (s as NSString).replacingCharacters(in: m.range, with: "<div>\(token)</div>")
            }
        }

        // 4. Convert lists, including Apple Notes' sibling-nested <ul>/<ol> structure.
        var listBlocks: [String] = []
        if let tagRx = try? NSRegularExpression(pattern: #"</?(?:ul|ol|li)\b[^>]*>"#, options: .caseInsensitive) {
            let ns = s as NSString
            let matches = tagRx.matches(in: s, range: NSRange(location: 0, length: ns.length))
            var depth = 0
            var listStart: Int?
            var replacements: [(NSRange, String)] = []
            for m in matches {
                let tag = ns.substring(with: m.range).lowercased()
                if tag.hasPrefix("<ul") || tag.hasPrefix("<ol") {
                    if depth == 0 { listStart = m.range.location }
                    depth += 1
                } else if tag.hasPrefix("</ul") || tag.hasPrefix("</ol") {
                    depth = max(0, depth - 1)
                    if depth == 0, let start = listStart {
                        let fullRange = NSRange(location: start, length: m.range.location + m.range.length - start)
                        let listHtml = ns.substring(with: fullRange)
                        let token = "ZZZLISTBLOCK\(listBlocks.count)ZZZ"
                        listBlocks.append(convertList(listHtml, tagRx: tagRx))
                        replacements.append((fullRange, "<div>\(token)</div>"))
                        listStart = nil
                    }
                }
            }
            for (range, replacement) in replacements.reversed() {
                s = (s as NSString).replacingCharacters(in: range, with: replacement)
            }
        }

        // 5. Block-level newlines, split heading merge, and headings (incl. macOS 27 <font>-wrapped 24px/18px spans).
        s = s.replacingOccurrences(of: #"<div\b[^>]*>\s*<br\s*/?>\s*</div>"#, with: "\n\n", options: [.regularExpression, .caseInsensitive])
        for level in 1...3 {
            s = s.replacingOccurrences(
                of: "</h\(level)>\\s*(?:</(?:b|strong|i|em|span|font)>)*\\s*(?:<(?:b|strong|i|em|span|font)\\b[^>]*>)*\\s*<h\(level)\\b[^>]*>",
                with: "",
                options: [.regularExpression, .caseInsensitive]
            )
        }
        if let hRx = try? NSRegularExpression(pattern: #"<h([1-6])\b[^>]*>(.*?)</h\1>"#, options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            let ns = s as NSString
            for m in hRx.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed() {
                let level = Int(ns.substring(with: m.range(at: 1))) ?? 1
                let text = stripTags(ns.substring(with: m.range(at: 2))).trimmingCharacters(in: .whitespacesAndNewlines)
                let hashes = String(repeating: "#", count: min(6, max(1, level)))
                s = (s as NSString).replacingCharacters(in: m.range, with: "\n\(hashes) \(text)\n")
            }
        }
        if let szRx = try? NSRegularExpression(
            pattern: #"<div\b[^>]*>(?:\s|<(?:b|strong|font)\b[^>]*>)*<span\b[^>]*font-size:\s*(24|18)px[^>]*>(.*?)</span>(?:\s|</(?:b|strong|font)>)*</div>"#,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) {
            let ns = s as NSString
            for m in szRx.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed() {
                let px = ns.substring(with: m.range(at: 1))
                let text = stripTags(ns.substring(with: m.range(at: 2))).trimmingCharacters(in: .whitespacesAndNewlines)
                let hashes = (px == "24") ? "#" : "##"
                s = (s as NSString).replacingCharacters(in: m.range, with: "\n\(hashes) \(text)\n")
            }
        }

        s = s.replacingOccurrences(of: #"</?(?:div|p)\b[^>]*>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
        s = convertInline(s)

        for (idx, tbl) in tableBlocks.enumerated() {
            s = s.replacingOccurrences(of: "ZZZTABLEBLOCK\(idx)ZZZ", with: tbl)
        }
        for (idx, lst) in listBlocks.enumerated() {
            s = s.replacingOccurrences(of: "ZZZLISTBLOCK\(idx)ZZZ", with: lst)
        }

        let rawLines = s.components(separatedBy: "\n").map {
            $0.replacingOccurrences(of: #"[ \t]+$"#, with: "", options: .regularExpression)
        }
        var cleaned: [String] = []
        var blankRun = 0
        for line in rawLines {
            if line.isEmpty {
                blankRun += 1
                if blankRun <= 1 && !cleaned.isEmpty { cleaned.append("") }
            } else {
                blankRun = 0
                cleaned.append(line)
            }
        }
        var md = cleaned.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)

        // 6. Restore dropped U+2028 soft line breaks when plaintext was fetched lazily.
        if let pt = plaintext, pt.contains("\u{2028}") {
            for ptLine in pt.components(separatedBy: "\n") where ptLine.contains("\u{2028}") {
                let parts = ptLine.components(separatedBy: "\u{2028}")
                if parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty {
                    let glued = parts[0] + parts[1]
                    if md.contains(glued) {
                        md = md.replacingOccurrences(of: glued, with: parts[0] + "\n" + parts[1])
                    }
                }
            }
        }

        return AppleNotesConvertedBody(markdown: md.isEmpty ? "" : (md + "\n"), images: extractedImages)
    }

    private static func normalizeImageData(_ data: Data, subtype: String) -> (data: Data, ext: String, mime: String)? {
        switch subtype {
        case "png": return (data, "png", "image/png")
        case "jpeg", "jpg": return (data, "jpg", "image/jpeg")
        case "gif": return (data, "gif", "image/gif")
        case "webp": return (data, "webp", "image/webp")
        case "heic", "heif", "bmp", "x-ms-bmp", "tiff", "tif":
            // Convert platform-only formats (HEIC, BMP, TIFF) to JPEG via ImageIO so the journal accepts them.
            guard let src = CGImageSourceCreateWithData(data as CFData, nil),
                  CGImageSourceGetCount(src) > 0 else {
                return nil
            }
            let out = NSMutableData()
            guard let dst = CGImageDestinationCreateWithData(out as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
                return nil
            }
            let primary = CGImageSourceGetPrimaryImageIndex(src)
            let options = [kCGImageDestinationLossyCompressionQuality: 0.90] as CFDictionary
            CGImageDestinationAddImageFromSource(dst, src, primary, options)
            guard CGImageDestinationFinalize(dst), out.length > 0, out.length <= maxInlineImageBytes else {
                return nil
            }
            return (out as Data, "jpg", "image/jpeg")
        default:
            return nil
        }
    }

    private static func convertList(_ listHtml: String, tagRx: NSRegularExpression) -> String {
        let lns = listHtml as NSString
        let matches = tagRx.matches(in: listHtml, range: NSRange(location: 0, length: lns.length))
        var stack: [(ordered: Bool, idx: Int)] = []
        var mdLines: [String] = []
        var liStart: Int?

        func flushLI(end: Int) {
            guard let start = liStart else { return }
            let raw = lns.substring(with: NSRange(location: start, length: max(0, end - start)))
            let txt = convertInline(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            if !txt.isEmpty {
                let indent = String(repeating: "  ", count: max(0, stack.count - 1))
                if let top = stack.last, top.ordered {
                    stack[stack.count - 1].idx += 1
                    mdLines.append("\(indent)\(stack[stack.count - 1].idx). \(txt)")
                } else {
                    mdLines.append("\(indent)- \(txt)")
                }
            }
            liStart = nil
        }

        for m in matches {
            let tag = lns.substring(with: m.range).lowercased()
            if tag.hasPrefix("<ul") {
                flushLI(end: m.range.location)
                stack.append((false, 0))
            } else if tag.hasPrefix("<ol") {
                flushLI(end: m.range.location)
                stack.append((true, 0))
            } else if tag.hasPrefix("</ul") || tag.hasPrefix("</ol") {
                flushLI(end: m.range.location)
                if !stack.isEmpty { stack.removeLast() }
            } else if tag.hasPrefix("<li") {
                liStart = m.range.location + m.range.length
            } else if tag.hasPrefix("</li") {
                flushLI(end: m.range.location)
            }
        }
        return mdLines.joined(separator: "\n")
    }

    private static func convertTable(_ tableHtml: String) -> String {
        guard let trRx = try? NSRegularExpression(pattern: #"<tr\b[^>]*>(.*?)</tr>"#, options: [.caseInsensitive, .dotMatchesLineSeparators]),
              let tdRx = try? NSRegularExpression(pattern: #"<t[dh]\b[^>]*>(.*?)</t[dh]>"#, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return stripTags(tableHtml)
        }
        var rows: [[String]] = []
        let ns = tableHtml as NSString
        for tr in trRx.matches(in: tableHtml, range: NSRange(location: 0, length: ns.length)) {
            let rowHtml = ns.substring(with: tr.range(at: 1))
            let rns = rowHtml as NSString
            var cells: [String] = []
            for td in tdRx.matches(in: rowHtml, range: NSRange(location: 0, length: rns.length)) {
                let cell = convertInline(rns.substring(with: td.range(at: 1)))
                    .replacingOccurrences(of: "\n", with: " ")
                    .replacingOccurrences(of: "|", with: "\\|")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                cells.append(cell)
            }
            if !cells.isEmpty { rows.append(cells) }
        }
        guard let first = rows.first else { return "" }
        let colCount = rows.map(\.count).max() ?? first.count
        func padRow(_ r: [String]) -> String {
            let padded = r + Array(repeating: "", count: max(0, colCount - r.count))
            return "| " + padded.joined(separator: " | ") + " |"
        }
        var mdLines = [
            padRow(first),
            "| " + Array(repeating: "---", count: colCount).joined(separator: " | ") + " |",
        ]
        for r in rows.dropFirst() { mdLines.append(padRow(r)) }
        return "\n" + mdLines.joined(separator: "\n") + "\n"
    }

    private static func convertInline(_ html: String) -> String {
        var s = html
        if let rx = try? NSRegularExpression(pattern: #"<a\b[^>]*href="([^"]+)"[^>]*>(.*?)</a>"#, options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            let ns = s as NSString
            for m in rx.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed() {
                let href = decodeEntities(ns.substring(with: m.range(at: 1)))
                let text = stripTags(ns.substring(with: m.range(at: 2))).trimmingCharacters(in: .whitespacesAndNewlines)
                let md = (text.isEmpty || text == href) ? href : "[\(text)](\(href))"
                s = (s as NSString).replacingCharacters(in: m.range, with: md)
            }
        }
        if let rx = try? NSRegularExpression(pattern: #"<tt\b[^>]*>(.*?)</tt>"#, options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            let ns = s as NSString
            for m in rx.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed() {
                let inner = stripTags(ns.substring(with: m.range(at: 1)))
                s = (s as NSString).replacingCharacters(in: m.range, with: "`\(inner)`")
            }
        }
        if let rx = try? NSRegularExpression(pattern: #"<font\b[^>]*face="[^"]*(?:Courier|Menlo|Monaco|SF Mono)[^"]*"[^>]*>(.*?)</font>"#, options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            let ns = s as NSString
            for m in rx.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed() {
                let inner = stripTags(ns.substring(with: m.range(at: 1)))
                s = (s as NSString).replacingCharacters(in: m.range, with: "`\(inner)`")
            }
        }
        s = s.replacingOccurrences(of: #"<(?:b|strong)\b[^>]*>(.*?)</(?:b|strong)>"#, with: "**$1**", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: #"<(?:i|em)\b[^>]*>(.*?)</(?:i|em)>"#, with: "*$1*", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: #"<(?:strike|s|del)\b[^>]*>(.*?)</(?:strike|s|del)>"#, with: "~~$1~~", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
        return stripTags(s)
    }

    private static func stripTags(_ s: String) -> String {
        let stripped = s.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        return decodeEntities(stripped)
    }

    private static func decodeEntities(_ s: String) -> String {
        guard let rx = try? NSRegularExpression(pattern: #"&(?:amp|lt|gt|quot|apos|nbsp|#\d+|#x[0-9a-fA-F]+);"#) else {
            return s
        }
        let ns = s as NSString
        let matches = rx.matches(in: s, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return s }
        var out = ""
        out.reserveCapacity(s.count)
        var cursor = 0
        for m in matches {
            if m.range.location > cursor {
                out += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            }
            let entity = ns.substring(with: m.range)
            switch entity {
            case "&nbsp;": out += " "
            case "&amp;": out += "&"
            case "&lt;": out += "<"
            case "&gt;": out += ">"
            case "&quot;": out += "\""
            case "&apos;": out += "'"
            default:
                // Numeric entity: &#123; or &#x1F600;
                let inner = String(entity.dropFirst(2).dropLast())
                let val: UInt32? = inner.lowercased().hasPrefix("x")
                    ? UInt32(inner.dropFirst(), radix: 16)
                    : UInt32(inner, radix: 10)
                if let val, let scalar = UnicodeScalar(val) {
                    out += String(scalar)
                } else {
                    out += entity
                }
            }
            cursor = m.range.location + m.range.length
        }
        if cursor < ns.length {
            out += ns.substring(from: cursor)
        }
        return out
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Incremental Cursor & Export Packager

struct AppleNotesCursorEntry: Codable, Equatable, Sendable {
    let modifiedEpoch: Int64
    let folder: [String]
    let title: String
}

struct AppleNotesCursor: Codable, Equatable, Sendable {
    var version: Int = 1
    var instanceID: String?
    var notes: [String: AppleNotesCursorEntry] = [:]
}

struct AppleNotesExportManifest: Encodable {
    struct ImageRef: Encodable {
        let file_name: String
        let path: String
        let mime_type: String
    }

    struct NoteRef: Encodable {
        let id: String
        let account: String
        let folder: [String]
        let title: String
        let created_at: String?
        let modified_at: String?
        let body_path: String
        let degraded_plaintext: Bool
        let images: [ImageRef]
    }

    let schema: String
    let exported_at: String
    let locked_skipped: Int
    let degraded_plaintext: Int
    let notes: [NoteRef]
}

enum AppleNotesExportOutcome: Equatable, Sendable {
    case packaged(url: URL, noteCount: Int, lockedSkipped: Int, degradedCount: Int, updatedCursor: AppleNotesCursor)
    case upToDate(totalNotes: Int, lockedSkipped: Int)
    case empty(lockedSkipped: Int)
    case permissionDenied
    case cancelled
    case readFailed(String)
    case prepareFailed(String)
}

enum AppleNotesImportState: Equatable, Sendable {
    case idle
    case reading(done: Int, total: Int)
    case packaging
    case upToDate(totalNotes: Int, lockedSkipped: Int)
    case queued(noteCount: Int, lockedSkipped: Int, degradedCount: Int)
    case empty(lockedSkipped: Int)
    case permissionDenied
    case readFailed
    case prepareFailed
    case refused(ImportIntakeRefusal)
}

struct AppleNotesCursorStore: Sendable {
    let fileURL: URL

    init(directory: URL) {
        self.fileURL = directory.appendingPathComponent("apple-notes-cursor.json")
    }

    func load(forInstance instanceID: String?) -> AppleNotesCursor {
        guard let data = try? Data(contentsOf: fileURL),
              let cursor = try? JSONDecoder().decode(AppleNotesCursor.self, from: data) else {
            return AppleNotesCursor(instanceID: instanceID, notes: [:])
        }
        // A new paired journal starts fresh so all notes reach the new journal.
        if cursor.instanceID != instanceID {
            return AppleNotesCursor(instanceID: instanceID, notes: [:])
        }
        return cursor
    }

    func save(_ cursor: AppleNotesCursor) {
        let fm = FileManager.default
        let dir = fileURL.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(cursor) else { return }
        let tempURL = dir.appendingPathComponent(".apple-notes-cursor-\(UUID().uuidString).tmp")
        guard fm.createFile(atPath: tempURL.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            return
        }
        if rename(tempURL.path, fileURL.path) != 0 {
            try? fm.removeItem(at: tempURL)
        }
    }
}

enum AppleNotesExporter {
    static let exportSchema = "solstone.apple_notes.export.v1"
    static let manifestFilename = "solstone-apple-notes.json"
    /// Matches the journal's 4 MiB per-note UTF-8 ceiling (`MAX_NOTE_BYTES`).
    static let maxNoteBodyBytes = 4 * 1024 * 1024

    static func run(
        backend: any AppleNotesBackend,
        cursor: AppleNotesCursor,
        includeAll: Bool,
        stagingDirectory: URL,
        now: Date = Date(),
        isCancelled: @Sendable () -> Bool = { false },
        onProgress: @Sendable (Int, Int) -> Void = { _, _ in },
        onPackaging: @Sendable () -> Void = {}
    ) -> AppleNotesExportOutcome {
        if isCancelled() { return .cancelled }

        // 1. Ensure Notes is running (hidden on explicit user click) and Automation is granted.
        var perm = backend.checkPermission(askUserIfNeeded: false)
        if perm == .targetNotRunning {
            perm = backend.ensureNotesRunningHidden()
        }
        if perm == .wouldPrompt {
            perm = backend.checkPermission(askUserIfNeeded: true)
        }
        switch perm {
        case .granted:
            break
        case .denied:
            return .permissionDenied
        case .targetNotRunning, .timeout, .wouldPrompt, .otherError:
            return .readFailed("permission-state-\(perm)")
        }

        if isCancelled() { return .cancelled }

        // 2. Bulk metadata sweep across accounts and folders (excludes Trash & Smart Folders).
        let sweep: AppleNotesSweep
        do {
            sweep = try backend.sweepMetadata()
        } catch AppleNotesBackendError.permissionDenied {
            return .permissionDenied
        } catch AppleNotesBackendError.cancelled {
            return .cancelled
        } catch let error as AppleNotesBackendError {
            appleNotesLog.error("apple notes sweep failed: \(error.logToken, privacy: .public)")
            return .readFailed("sweep-failed")
        } catch {
            appleNotesLog.error("apple notes sweep failed: unexpected-error")
            return .readFailed("sweep-failed")
        }

        if isCancelled() { return .cancelled }

        var unlocked: [AppleNotesMetadata] = []
        var lockedSkipped = 0
        for note in sweep.notes {
            if note.passwordProtected {
                lockedSkipped += 1
            } else {
                unlocked.append(note)
            }
        }
        if unlocked.isEmpty {
            return .empty(lockedSkipped: lockedSkipped)
        }

        // 3. Diff against local cursor unless includeAll is requested.
        let toFetch: [AppleNotesMetadata]
        if includeAll {
            toFetch = unlocked
        } else {
            toFetch = unlocked.filter { note in
                guard let prev = cursor.notes[note.id] else { return true }
                return prev.modifiedEpoch != note.modifiedEpoch
                    || prev.folder != note.folder
                    || prev.title != note.title
            }
        }

        if toFetch.isEmpty {
            return .upToDate(totalNotes: unlocked.count, lockedSkipped: lockedSkipped)
        }

        // 4. Fetch bodies and stream notes + extracted images into a per-run UUID staging dir.
        onProgress(0, toFetch.count)
        let runDir = stagingDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let zipName = archiveFilename(for: now)
        let zipURL = runDir.appendingPathComponent(zipName)
        do {
            try FileManager.default.createDirectory(
                at: runDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let writer = try AppleNotesZipWriter(url: zipURL)
            var manifestNotes: [AppleNotesExportManifest.NoteRef] = []
            var nextCursor = cursor
            var degradedCount = 0

            for (index, note) in toFetch.enumerated() {
                if isCancelled() {
                    try? FileManager.default.removeItem(at: runDir)
                    return .cancelled
                }
                let fetched: AppleNotesBodyFetch
                do {
                    fetched = try backend.fetchBody(noteID: note.id)
                } catch let error as AppleNotesBackendError where error.isFatalSession {
                    try? FileManager.default.removeItem(at: runDir)
                    if error == .permissionDenied { return .permissionDenied }
                    if error == .cancelled { return .cancelled }
                    appleNotesLog.error("apple notes session ended: \(error.logToken, privacy: .public)")
                    return .readFailed("session-interrupted")
                } catch let error as AppleNotesBackendError {
                    appleNotesLog.notice("skipping unreadable note \(note.id, privacy: .private): \(error.logToken, privacy: .public)")
                    onProgress(index + 1, toFetch.count)
                    continue
                } catch {
                    appleNotesLog.notice("skipping unreadable note \(note.id, privacy: .private): unexpected-error")
                    onProgress(index + 1, toFetch.count)
                    continue
                }

                let slug = String(AppleNotesHTMLConverter.sha256Hex(Data(note.id.utf8)).prefix(16))
                let bodyPath = "notes/\(slug).md"
                let markdown: String
                var imageRefs: [AppleNotesExportManifest.ImageRef] = []

                if let html = fetched.html {
                    let converted = AppleNotesHTMLConverter.convert(
                        html: html,
                        plaintext: fetched.plaintext,
                        noteSlug: slug
                    )
                    markdown = converted.markdown
                    for img in converted.images {
                        try writer.addEntry(path: img.archivePath, data: img.data)
                        imageRefs.append(AppleNotesExportManifest.ImageRef(
                            file_name: img.fileName,
                            path: img.archivePath,
                            mime_type: img.mimeType
                        ))
                    }
                } else if let pt = fetched.plaintext {
                    markdown = pt.hasSuffix("\n") ? pt : (pt + "\n")
                    if fetched.degradedToPlaintext { degradedCount += 1 }
                } else {
                    onProgress(index + 1, toFetch.count)
                    continue
                }

                let bodyData = Self.boundedUTF8(markdown, maxBytes: Self.maxNoteBodyBytes)
                try writer.addEntry(path: bodyPath, data: bodyData)
                manifestNotes.append(AppleNotesExportManifest.NoteRef(
                    id: note.id,
                    account: note.account,
                    folder: note.folder,
                    title: note.title,
                    created_at: note.createdAt.map(iso8601String),
                    modified_at: note.modifiedAt.map(iso8601String),
                    body_path: bodyPath,
                    degraded_plaintext: fetched.degradedToPlaintext,
                    images: imageRefs
                ))
                nextCursor.notes[note.id] = AppleNotesCursorEntry(
                    modifiedEpoch: note.modifiedEpoch,
                    folder: note.folder,
                    title: note.title
                )
                onProgress(index + 1, toFetch.count)
            }

            if isCancelled() {
                try? FileManager.default.removeItem(at: runDir)
                return .cancelled
            }

            if manifestNotes.isEmpty {
                try? FileManager.default.removeItem(at: runDir)
                return .readFailed("no-readable-notes")
            }

            onPackaging()
            let manifest = AppleNotesExportManifest(
                schema: exportSchema,
                exported_at: iso8601String(now),
                locked_skipped: lockedSkipped,
                degraded_plaintext: degradedCount,
                notes: manifestNotes
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let manifestData = try encoder.encode(manifest)
            try writer.addEntry(path: manifestFilename, data: manifestData)
            try writer.finish()

            // Prune cursor entries for notes deleted from Apple Notes since last run.
            let liveIDs = Set(unlocked.map(\.id))
            nextCursor.notes = nextCursor.notes.filter { liveIDs.contains($0.key) }

            return .packaged(
                url: zipURL,
                noteCount: manifestNotes.count,
                lockedSkipped: lockedSkipped,
                degradedCount: degradedCount,
                updatedCursor: nextCursor
            )
        } catch let error as AppleNotesZipWriter.WriterError {
            try? FileManager.default.removeItem(at: runDir)
            appleNotesLog.error("apple notes packaging failed: \(error.logToken, privacy: .public)")
            return .prepareFailed("package-failed")
        } catch {
            try? FileManager.default.removeItem(at: runDir)
            appleNotesLog.error("apple notes packaging failed: unexpected-error")
            return .prepareFailed("package-failed")
        }
    }

    static func boundedUTF8(_ text: String, maxBytes: Int) -> Data {
        let raw = Data(text.utf8)
        guard raw.count > maxBytes else { return raw }
        var end = maxBytes > 1 ? maxBytes - 1 : 0
        // Walk back to a UTF-8 character boundary (avoid splitting multi-byte scalars).
        while end > 0 && (raw[end] & 0xC0) == 0x80 {
            end -= 1
        }
        var slice = Data(raw.prefix(end))
        slice.append(0x0A)
        return slice
    }

    static func archiveFilename(for date: Date) -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone.current
        fmt.dateFormat = "yyyy-MM-dd-HHmmss"
        return "apple-notes-\(fmt.string(from: date)).zip"
    }

    static func iso8601String(_ date: Date) -> String {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime]
        return fmt.string(from: date)
    }
}
