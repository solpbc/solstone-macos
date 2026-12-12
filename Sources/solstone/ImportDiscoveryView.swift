// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import Foundation
import JournalMarkKit
import SetupChrome
import SwiftUI

let defaultImportDiscoveryTransferLimitBytes: Int64 = 4 * 1024 * 1024 * 1024
let maxImportDiscoverySplitPartNumber = 999

enum ImportDiscoveryIssue: String, Codable, Equatable, Sendable, CaseIterable {
    case changed
    case gone
    case unavailable
    case access
    case failed
}

enum ImportDiscoveryCapabilityIssue: String, Codable, Equatable, Sendable {
    case unsupported
    case offline
}

enum ImportDiscoveryDefaultUnavailableReason: String, Codable, Equatable, Sendable {
    case access
    case cloud
    case home
    case unavailable
}

enum ImportDiscoveryPhase: String, Codable, Equatable, Sendable {
    case checking
    case complete
    case partial
    case paused
    case unavailable
}

enum ImportDiscoveryRowKind: String, Codable, Equatable, Sendable {
    case keep
    case blogger
    case keepBlogger = "keep_blogger"
    case gemini
    case health
    case journal
    case journalFolder = "journal_folder"
    case enex
    case chat
    case takeoutPhotos = "takeout_photos"
}

enum ImportDiscoveryConfirmationScope: String, Codable, Equatable, Sendable {
    case wholeFile = "whole_file"
    case journalPackage = "journal_package"
}

struct ImportDiscoveryRow: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var size: Int64?
    var modified: Int64?
    var kind: ImportDiscoveryRowKind
    var mixed: Bool = false
    var oversize: Bool = false
    var sizeLimit: Int64?
    var dismissed: Bool = false
    var canChoose: Bool = false
    var part: Int?
    var gap: Bool = false
    var groupId: String?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case size
        case modified
        case kind
        case mixed
        case oversize
        case sizeLimit = "size_limit"
        case dismissed
        case canChoose = "can_choose"
        case part
        case gap
        case groupId = "group_id"
    }

    init(
        id: String,
        name: String,
        size: Int64? = nil,
        modified: Int64? = nil,
        kind: ImportDiscoveryRowKind,
        mixed: Bool = false,
        oversize: Bool = false,
        sizeLimit: Int64? = nil,
        dismissed: Bool = false,
        canChoose: Bool = false,
        part: Int? = nil,
        gap: Bool = false,
        groupId: String? = nil
    ) {
        self.id = id
        self.name = name
        self.size = size
        self.modified = modified
        self.kind = kind
        self.mixed = mixed
        self.oversize = oversize
        self.sizeLimit = sizeLimit
        self.dismissed = dismissed
        self.canChoose = canChoose
        self.part = part
        self.gap = gap
        self.groupId = groupId
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        size = try c.decodeIfPresent(Int64.self, forKey: .size)
        modified = try c.decodeIfPresent(Int64.self, forKey: .modified)
        kind = try c.decode(ImportDiscoveryRowKind.self, forKey: .kind)
        mixed = try c.decodeIfPresent(Bool.self, forKey: .mixed) ?? false
        oversize = kind == .takeoutPhotos ? false : (try c.decodeIfPresent(Bool.self, forKey: .oversize) ?? false)
        sizeLimit = try c.decodeIfPresent(Int64.self, forKey: .sizeLimit)
        dismissed = try c.decodeIfPresent(Bool.self, forKey: .dismissed) ?? false
        canChoose = try c.decodeIfPresent(Bool.self, forKey: .canChoose) ?? false
        let rawPart = try c.decodeIfPresent(Int.self, forKey: .part)
        part = rawPart.flatMap { ($0 > 0 && $0 <= maxImportDiscoverySplitPartNumber) ? $0 : nil }
        gap = try c.decodeIfPresent(Bool.self, forKey: .gap) ?? false
        groupId = try c.decodeIfPresent(String.self, forKey: .groupId)
    }
}

struct ImportDiscoveryCheck: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var location: String
    var phase: ImportDiscoveryPhase
    var lastSuccess: Int64?
    var skipped: Int = 0
    var reasons: [String] = []
    var canRepeat: Bool = false
    var overlapsFolders: Bool = false
    var rows: [ImportDiscoveryRow] = []

    enum CodingKeys: String, CodingKey {
        case id
        case location
        case phase
        case lastSuccess = "last_success"
        case skipped
        case reasons
        case canRepeat = "can_repeat"
        case overlapsFolders = "overlaps_folders"
        case rows
    }

    init(
        id: String,
        location: String,
        phase: ImportDiscoveryPhase,
        lastSuccess: Int64? = nil,
        skipped: Int = 0,
        reasons: [String] = [],
        canRepeat: Bool = false,
        overlapsFolders: Bool = false,
        rows: [ImportDiscoveryRow] = []
    ) {
        self.id = id
        self.location = location
        self.phase = phase
        self.lastSuccess = lastSuccess
        self.skipped = skipped
        self.reasons = reasons
        self.canRepeat = canRepeat
        self.overlapsFolders = overlapsFolders
        self.rows = rows
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        location = try c.decode(String.self, forKey: .location)
        phase = try c.decode(ImportDiscoveryPhase.self, forKey: .phase)
        lastSuccess = try c.decodeIfPresent(Int64.self, forKey: .lastSuccess)
        skipped = try c.decodeIfPresent(Int.self, forKey: .skipped) ?? 0
        reasons = try c.decodeIfPresent([String].self, forKey: .reasons) ?? []
        canRepeat = try c.decodeIfPresent(Bool.self, forKey: .canRepeat) ?? false
        overlapsFolders = try c.decodeIfPresent(Bool.self, forKey: .overlapsFolders) ?? false
        rows = try c.decodeIfPresent([ImportDiscoveryRow].self, forKey: .rows) ?? []
    }
}

struct ImportDiscoveryConfirmation: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var rowId: String
    var destination: String
    var scope: ImportDiscoveryConfirmationScope = .wholeFile

    enum CodingKeys: String, CodingKey {
        case id
        case rowId = "row_id"
        case destination
        case scope
    }

    init(
        id: String,
        rowId: String,
        destination: String,
        scope: ImportDiscoveryConfirmationScope = .wholeFile
    ) {
        self.id = id
        self.rowId = rowId
        self.destination = destination
        self.scope = scope
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        rowId = try c.decode(String.self, forKey: .rowId)
        destination = try c.decode(String.self, forKey: .destination)
        scope = try c.decodeIfPresent(ImportDiscoveryConfirmationScope.self, forKey: .scope) ?? .wholeFile
    }
}

struct ImportDiscoveryState: Codable, Equatable, Sendable {
    var oneTime: ImportDiscoveryCheck?
    var repeatCheck: ImportDiscoveryCheck?
    var unseen: Int = 0
    var issue: ImportDiscoveryIssue?
    var confirmation: ImportDiscoveryConfirmation?
    var capabilityIssue: ImportDiscoveryCapabilityIssue?
    var defaultLocation: String?
    var defaultUnavailableReason: ImportDiscoveryDefaultUnavailableReason?

    enum CodingKeys: String, CodingKey {
        case oneTime = "one_time"
        case repeatCheck = "repeat_check"
        case unseen
        case issue
        case confirmation
        case capabilityIssue = "capability_issue"
        case defaultLocation = "default_location"
        case defaultUnavailableReason = "default_unavailable_reason"
    }

    init(
        oneTime: ImportDiscoveryCheck? = nil,
        repeatCheck: ImportDiscoveryCheck? = nil,
        unseen: Int = 0,
        issue: ImportDiscoveryIssue? = nil,
        confirmation: ImportDiscoveryConfirmation? = nil,
        capabilityIssue: ImportDiscoveryCapabilityIssue? = nil,
        defaultLocation: String? = nil,
        defaultUnavailableReason: ImportDiscoveryDefaultUnavailableReason? = nil
    ) {
        self.oneTime = oneTime
        self.repeatCheck = repeatCheck
        self.unseen = unseen
        self.issue = issue
        self.confirmation = confirmation
        self.capabilityIssue = capabilityIssue
        self.defaultLocation = defaultLocation
        self.defaultUnavailableReason = defaultUnavailableReason
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        oneTime = try c.decodeIfPresent(ImportDiscoveryCheck.self, forKey: .oneTime)
        repeatCheck = try c.decodeIfPresent(ImportDiscoveryCheck.self, forKey: .repeatCheck)
        unseen = max(0, try c.decodeIfPresent(Int.self, forKey: .unseen) ?? 0)
        issue = try c.decodeIfPresent(ImportDiscoveryIssue.self, forKey: .issue)
        confirmation = try c.decodeIfPresent(ImportDiscoveryConfirmation.self, forKey: .confirmation)
        capabilityIssue = try c.decodeIfPresent(ImportDiscoveryCapabilityIssue.self, forKey: .capabilityIssue)
        defaultLocation = try c.decodeIfPresent(String.self, forKey: .defaultLocation)
        defaultUnavailableReason = try c.decodeIfPresent(
            ImportDiscoveryDefaultUnavailableReason.self,
            forKey: .defaultUnavailableReason
        )
    }

    static func decodeWireJSON(_ data: Data) throws -> ImportDiscoveryState {
        try JSONDecoder().decode(ImportDiscoveryState.self, from: data)
    }
}

/// Extensible typed row-action mode aligned with Takeout Photos seam.
enum DiscoveryRowActionMode: Equatable, Sendable {
    case wholeFileConfirm(mixed: Bool, healthPreview: Bool)
    case macAppleJournalPackage(isFolder: Bool)
    case oversizeManual
    case takeoutPhotosInPlace(candidateId: String, isMixedTakeout: Bool)
}

enum DiscoveryPairingStatus: Equatable, Sendable {
    case ready
    case unpaired
    case markUnconfirmed
}

enum DiscoveryEmptyKind: Equatable, Sendable {
    case hasRows
    case allDismissed
    case emptyPartial
    case emptyClean
    case other
}

enum DiscoverySkippedSummary: Equatable, Sendable {
    case limit
    case counted(Int)
}

struct DiscoverySplitGroup: Equatable, Identifiable, Sendable {
    var id: String
    var rows: [ImportDiscoveryRow]
    var presentParts: [Int]
    var missingParts: [Int]
    var hasGap: Bool
}

struct DiscoveryJournalPairGroup: Equatable, Identifiable, Sendable {
    var id: String
    var rows: [ImportDiscoveryRow]
}

enum DiscoveryGroupedItem: Equatable, Identifiable, Sendable {
    case single(ImportDiscoveryRow)
    case split(DiscoverySplitGroup)
    case macJournalPair(DiscoveryJournalPairGroup)

    var id: String {
        switch self {
        case .single(let r): return "single:\(r.id)"
        case .split(let g): return "split:\(g.id)"
        case .macJournalPair(let p): return "pair:\(p.id)"
        }
    }
}

enum ImportDiscoveryLogic {
    static func folderDisplayName(_ location: String) -> String {
        let trimmed = location.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let stripped = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/\\"))
        guard !stripped.isEmpty else { return trimmed }
        let parts = stripped.split(whereSeparator: { $0 == "/" || $0 == "\\" })
        return parts.last.map(String.init) ?? trimmed
    }

    static func formatBinarySize(_ bytes: Int64) -> String {
        let safe = max(0, bytes)
        let gib: Double = 1024 * 1024 * 1024
        let mib: Double = 1024 * 1024
        let kib: Double = 1024
        let d = Double(safe)
        if d >= gib {
            let v = d / gib
            if abs(v - v.rounded()) < 0.005 {
                return "\(Int(v.rounded())) GiB"
            }
            return String(format: "%.1f GiB", v)
        }
        if d >= mib {
            let v = d / mib
            if v >= 10 || abs(v - v.rounded()) < 0.05 {
                return "\(Int(v.rounded())) MiB"
            }
            return String(format: "%.1f MiB", v)
        }
        if d >= kib {
            return "\(max(1, Int((d / kib).rounded()))) KiB"
        }
        return "\(safe) B"
    }

    static func formatDate(_ epochSecs: Int64) -> String {
        Date(timeIntervalSince1970: TimeInterval(epochSecs)).formatted(date: .abbreviated, time: .omitted)
    }

    static func formatRelative(_ epochSecs: Int64, now: Date = Date()) -> String {
        let diff = max(0, Int(now.timeIntervalSince1970) - Int(epochSecs))
        if diff < 60 { return MacStrings.macos_desktop_shared_app_justnow() }
        let mins = diff / 60
        if mins < 60 { return MacStrings.macos_app_mago(MacStrings.number(mins)) }
        let hours = mins / 60
        if hours < 24 { return MacStrings.macos_app_hago(MacStrings.number(hours)) }
        let days = hours / 24
        return MacStrings.macos_app_dago(MacStrings.number(days))
    }

    static func formatConjunctionList(_ values: [String]) -> String {
        ListFormatter.localizedString(byJoining: values)
    }

    static func rowActionMode(_ row: ImportDiscoveryRow) -> DiscoveryRowActionMode {
        if row.kind == .takeoutPhotos {
            return .takeoutPhotosInPlace(candidateId: row.id, isMixedTakeout: row.mixed)
        }
        if row.oversize { return .oversizeManual }
        if row.kind == .journalFolder { return .macAppleJournalPackage(isFolder: true) }
        if row.kind == .journal { return .macAppleJournalPackage(isFolder: false) }
        return .wholeFileConfirm(mixed: row.mixed, healthPreview: row.kind == .health)
    }

    static func rowCanChoose(_ row: ImportDiscoveryRow) -> Bool {
        if row.kind == .takeoutPhotos { return row.canChoose }
        return row.canChoose && !row.oversize
    }

    /// Returns the rotating `repeatCheck.id` to pass to `seen(id)` so late arrivals stay unseen.
    static func seenCheckId(_ state: ImportDiscoveryState?) -> String? {
        guard let state, state.unseen > 0, let repId = state.repeatCheck?.id, !repId.isEmpty else {
            return nil
        }
        return repId
    }

    static func seenKey(_ state: ImportDiscoveryState?) -> String? {
        seenCheckId(state)
    }

    static func shouldSendEnter(
        windowVisible: Bool,
        miniaturized: Bool,
        isImportPane: Bool,
        alreadyEntered: Bool
    ) -> Bool {
        windowVisible && !miniaturized && isImportPane && !alreadyEntered
    }

    static func shouldMarkSeen(
        windowVisible: Bool,
        miniaturized: Bool,
        isImportPane: Bool,
        state: ImportDiscoveryState?,
        lastSeenKey: String?
    ) -> String? {
        guard windowVisible, !miniaturized, isImportPane, let repeatId = seenCheckId(state), repeatId != lastSeenKey else {
            return nil
        }
        return repeatId
    }

    static func checkEmptyKind(_ check: ImportDiscoveryCheck) -> DiscoveryEmptyKind {
        let activeCount = check.rows.filter { !$0.dismissed }.count
        let dismissedCount = check.rows.count - activeCount
        if activeCount > 0 { return .hasRows }
        if dismissedCount > 0 { return .allDismissed }
        if check.phase == .partial { return .emptyPartial }
        if check.phase == .complete { return .emptyClean }
        return .other
    }

    static func skippedSummary(_ check: ImportDiscoveryCheck) -> DiscoverySkippedSummary? {
        guard check.phase == .partial else { return nil }
        if check.reasons.contains("limit") { return .limit }
        if check.skipped > 0 { return .counted(check.skipped) }
        return .limit
    }

    static func groupCheckRows(_ rows: [ImportDiscoveryRow]) -> (active: [DiscoveryGroupedItem], dismissed: [ImportDiscoveryRow]) {
        let dismissed = rows.filter(\.dismissed)
        let activeRows = rows.filter { !$0.dismissed }

        var allByGroup: [String: [ImportDiscoveryRow]] = [:]
        for row in rows {
            if let gid = row.groupId, !gid.isEmpty {
                allByGroup[gid, default: []].append(row)
            }
        }

        // Detect Mac Apple Journal ZIP + unpacked folder pairs (grouped by groupId, or ungrouped pair in same check).
        let ungroupedActiveJournalZip = activeRows.filter { $0.kind == .journal && ($0.groupId ?? "").isEmpty }
        let ungroupedActiveJournalFolder = activeRows.filter { $0.kind == .journalFolder && ($0.groupId ?? "").isEmpty }
        let hasUngroupedJournalPair = !ungroupedActiveJournalZip.isEmpty && !ungroupedActiveJournalFolder.isEmpty

        var emittedGroups = Set<String>()
        var emittedUngroupedPair = false
        var active: [DiscoveryGroupedItem] = []

        for row in activeRows {
            if let part = row.part {
                if let gid = row.groupId, !gid.isEmpty {
                    guard emittedGroups.insert(gid).inserted else { continue }
                    let activeGroup = activeRows
                        .filter { $0.groupId == gid && $0.part != nil }
                        .sorted { ($0.part ?? 0) < ($1.part ?? 0) }
                    let allGroup = allByGroup[gid] ?? activeGroup
                    var presentAll = Set<Int>()
                    var maxPart = 0
                    var anyGap = false
                    for r in allGroup {
                        if let p = r.part {
                            presentAll.insert(p)
                            if p > maxPart { maxPart = p }
                        }
                        if r.gap { anyGap = true }
                    }
                    let cappedMax = min(maxPart, maxImportDiscoverySplitPartNumber)
                    let missing = cappedMax > 0 ? (1...cappedMax).filter { !presentAll.contains($0) } : []
                    let present = Array(Set(activeGroup.compactMap(\.part))).sorted()
                    active.append(.split(DiscoverySplitGroup(
                        id: "group:\(gid)",
                        rows: activeGroup,
                        presentParts: present,
                        missingParts: missing,
                        hasGap: anyGap && !missing.isEmpty
                    )))
                } else {
                    let cappedPart = min(part, maxImportDiscoverySplitPartNumber)
                    let missing = cappedPart > 1 ? Array(1..<cappedPart) : []
                    active.append(.split(DiscoverySplitGroup(
                        id: "row:\(row.id)",
                        rows: [row],
                        presentParts: [part],
                        missingParts: missing,
                        hasGap: row.gap && !missing.isEmpty
                    )))
                }
            } else if row.kind == .journal || row.kind == .journalFolder {
                if let gid = row.groupId, !gid.isEmpty {
                    let pairActive = activeRows.filter {
                        $0.groupId == gid && ($0.kind == .journal || $0.kind == .journalFolder)
                    }
                    let hasZip = pairActive.contains { $0.kind == .journal }
                    let hasFolder = pairActive.contains { $0.kind == .journalFolder }
                    if hasZip && hasFolder {
                        guard emittedGroups.insert("jpair:\(gid)").inserted else { continue }
                        active.append(.macJournalPair(DiscoveryJournalPairGroup(id: gid, rows: pairActive)))
                    } else {
                        active.append(.single(row))
                    }
                } else if hasUngroupedJournalPair {
                    guard !emittedUngroupedPair else { continue }
                    emittedUngroupedPair = true
                    let pairRows = activeRows.filter {
                        ($0.kind == .journal || $0.kind == .journalFolder) && ($0.groupId ?? "").isEmpty
                    }
                    active.append(.macJournalPair(DiscoveryJournalPairGroup(id: "ungrouped", rows: pairRows)))
                } else {
                    active.append(.single(row))
                }
            } else {
                active.append(.single(row))
            }
        }
        return (active, dismissed)
    }

    static func rowKindLabel(_ kind: ImportDiscoveryRowKind) -> String {
        switch kind {
        case .keep: return MacStrings.macos_desktopimportpage_discovery_kindkeep()
        case .blogger: return MacStrings.macos_desktopimportpage_discovery_kindblogger()
        case .keepBlogger: return MacStrings.macos_desktopimportpage_discovery_kindkeepblogger()
        case .gemini: return MacStrings.macos_desktopimportpage_discovery_kindgemini()
        case .health: return MacStrings.macos_desktopimportpage_discovery_kindhealth()
        case .journal, .journalFolder: return MacStrings.macos_desktopimportpage_discovery_kindjournal()
        case .enex: return MacStrings.macos_desktopimportpage_discovery_kindenex()
        case .chat: return MacStrings.macos_desktopimportpage_discovery_kindchat()
        case .takeoutPhotos: return MacStrings.macos_desktopimportpage_discovery_heading()
        }
    }

    static func rowReasonText(_ row: ImportDiscoveryRow) -> String {
        if row.mixed {
            switch row.kind {
            case .keep: return MacStrings.macos_desktopimportpage_discovery_reasonmixedkeep()
            case .blogger: return MacStrings.macos_desktopimportpage_discovery_reasonmixedblogger()
            case .keepBlogger: return MacStrings.macos_desktopimportpage_discovery_reasonmixedkeepblogger()
            case .gemini: return MacStrings.macos_desktopimportpage_discovery_reasonmixedgemini()
            default: break
            }
        }
        switch row.kind {
        case .keep: return MacStrings.macos_desktopimportpage_discovery_reasonkeep()
        case .blogger: return MacStrings.macos_desktopimportpage_discovery_reasonblogger()
        case .keepBlogger: return MacStrings.macos_desktopimportpage_discovery_reasonkeepblogger()
        case .gemini: return MacStrings.macos_desktopimportpage_discovery_reasongemini()
        case .health: return MacStrings.macos_desktopimportpage_discovery_reasonhealth()
        case .journal: return MacStrings.macos_desktopimportpage_discovery_reasonjournalzip()
        case .journalFolder: return MacStrings.macos_desktopimportpage_discovery_reasonjournalfolder()
        case .enex: return MacStrings.macos_desktopimportpage_discovery_reasonenex()
        case .chat: return MacStrings.macos_desktopimportpage_discovery_reasonchat()
        case .takeoutPhotos: return ""
        }
    }

    static func rowMixedCaveat(_ row: ImportDiscoveryRow) -> String? {
        guard row.mixed, !row.oversize else { return nil }
        if row.kind == .gemini {
            return MacStrings.macos_desktopimportpage_discovery_mixedcaveatgemini()
        }
        return MacStrings.macos_desktopimportpage_discovery_mixedcaveattakeout()
    }

    static func confirmationBodyText(_ row: ImportDiscoveryRow) -> String {
        if row.kind == .journalFolder {
            return MacStrings.macos_desktopimportpage_discovery_confirmmacjournalfolder()
        }
        if row.kind == .journal {
            if let size = row.size {
                return MacStrings.macos_desktopimportpage_discovery_confirmmacjournalzipsized(formatBinarySize(size))
            }
            return MacStrings.macos_desktopimportpage_discovery_confirmmacjournalzipunsized()
        }
        if row.kind == .health {
            if let size = row.size {
                return MacStrings.macos_desktopimportpage_discovery_confirmhealthsized(formatBinarySize(size))
            }
            return MacStrings.macos_desktopimportpage_discovery_confirmhealthunsized()
        }
        if row.mixed {
            if let size = row.size {
                let sz = formatBinarySize(size)
                switch row.kind {
                case .keep: return MacStrings.macos_desktopimportpage_discovery_confirmmixedkeepsized(sz)
                case .blogger: return MacStrings.macos_desktopimportpage_discovery_confirmmixedbloggersized(sz)
                case .keepBlogger: return MacStrings.macos_desktopimportpage_discovery_confirmmixedkeepbloggersized(sz)
                case .gemini: return MacStrings.macos_desktopimportpage_discovery_confirmmixedgeminisized(sz)
                default: return MacStrings.macos_desktopimportpage_discovery_confirmregularautoremovesized(sz)
                }
            } else {
                switch row.kind {
                case .keep: return MacStrings.macos_desktopimportpage_discovery_confirmmixedkeepunsized()
                case .blogger: return MacStrings.macos_desktopimportpage_discovery_confirmmixedbloggerunsized()
                case .keepBlogger: return MacStrings.macos_desktopimportpage_discovery_confirmmixedkeepbloggerunsized()
                case .gemini: return MacStrings.macos_desktopimportpage_discovery_confirmmixedgeminiunsized()
                default: return MacStrings.macos_desktopimportpage_discovery_confirmregularautoremoveunsized()
                }
            }
        }
        let keepable = row.kind == .enex || row.kind == .chat || row.kind == .gemini
        if let size = row.size {
            let sz = formatBinarySize(size)
            return keepable
                ? MacStrings.macos_desktopimportpage_discovery_confirmregularkeepablesized(sz)
                : MacStrings.macos_desktopimportpage_discovery_confirmregularautoremovesized(sz)
        }
        return keepable
            ? MacStrings.macos_desktopimportpage_discovery_confirmregularkeepableunsized()
            : MacStrings.macos_desktopimportpage_discovery_confirmregularautoremoveunsized()
    }

    static func confirmationPrimaryButton(_ row: ImportDiscoveryRow) -> String {
        if row.kind == .journalFolder {
            return MacStrings.macos_desktopimportpage_discovery_confirmbtnpackage()
        }
        if row.mixed {
            return MacStrings.macos_desktopimportpage_discovery_confirmbtnentire()
        }
        return MacStrings.macos_desktopimportpage_discovery_confirmbtnfile()
    }

    static func issueMessage(_ issue: ImportDiscoveryIssue, folder: String) -> String {
        switch issue {
        case .changed: return MacStrings.macos_desktopimportpage_discovery_issuechanged()
        case .gone: return MacStrings.macos_desktopimportpage_discovery_issuegone(folder)
        case .unavailable: return MacStrings.macos_desktopimportpage_discovery_issueunavailable()
        case .access: return MacStrings.macos_desktopimportpage_discovery_issueaccess()
        case .failed: return MacStrings.macos_desktopimportpage_discovery_issuefailed()
        }
    }

    static func markMatchesDestination(mark: JournalMark?, destination: String) -> Bool {
        guard let mark, mark.words.count == 2 else { return false }
        let norm: (String) -> String = {
            $0.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
        }
        return norm("\(mark.words[0]) · \(mark.words[1])") == norm(destination)
    }
}

/// Reserved empty slot immediately above `find exports` for active Google Takeout Photos runs.
struct TakeoutPhotosActiveRunSlot: View {
    var body: some View {
        EmptyView()
    }
}

struct ImportDiscoveryCard: View {
    let state: ImportDiscoveryState?
    let pairingStatus: DiscoveryPairingStatus
    let confirmedMark: JournalMark?
    let onAction: @MainActor (String, String?) async -> Void
    let onRetryCapabilities: @MainActor () -> Void
    var openFilesSettings: @MainActor () -> Void = { ScreenshotMac.openFilesSettings() }
    var announce: @MainActor (String) -> Void = { _ in }

    @State private var busy = false
    @State private var transportError: String?
    @State private var cancelledNotice = false
    @State private var stoppedFolder: String?
    @State private var switchConfirmCheckId: String?
    @State private var optInDismissedCheckId: String?
    @State private var whatLooksAtExpanded = false
    @State private var skippedExpandedIds: Set<String> = []
    @State private var dismissedExpandedIds: Set<String> = []
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(MacStrings.macos_desktopimportpage_discovery_heading())
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                .accessibilityAddTraits(.isHeader)

            bannersView

            contentView
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(SetupChromeColor.card(for: scheme)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(SetupChromeColor.hairline(for: scheme), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AXID.Deck.importDiscovery)
        .onChange(of: state) { _, next in
            // Discard view-local transient state immediately on OS lock / check close / stop.
            let oneId = next?.oneTime?.id
            if oneId == nil || next?.repeatCheck == nil || switchConfirmCheckId != oneId {
                switchConfirmCheckId = nil
            }
            if oneId == nil || optInDismissedCheckId != oneId {
                optInDismissedCheckId = nil
            }
            if next?.repeatCheck != nil {
                stoppedFolder = nil
            }
            if let issue = next?.issue {
                announce(ImportDiscoveryLogic.issueMessage(issue, folder: issueFolderName))
            }
        }
    }

    private var issueFolderName: String {
        let loc = state?.oneTime?.location ?? state?.repeatCheck?.location ?? state?.defaultLocation ?? ""
        let name = ImportDiscoveryLogic.folderDisplayName(loc)
        return name.isEmpty ? MacStrings.macos_desktopimportpage_import() : name
    }

    @ViewBuilder
    private var bannersView: some View {
        if cancelledNotice {
            bannerBox(MacStrings.macos_desktopimportpage_discovery_cancelled(), attention: false)
        }
        if let stoppedFolder, state?.repeatCheck == nil {
            VStack(alignment: .leading, spacing: 3) {
                Text(MacStrings.macos_desktopimportpage_discovery_stopped(stoppedFolder))
                    .font(.callout)
                    .foregroundStyle(SetupChromeColor.ink(for: scheme))
                Text(MacStrings.macos_desktopimportpage_discovery_stoppedmacnote())
                    .font(.caption)
                    .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(SetupChromeColor.hairline(for: scheme).opacity(0.28)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(SetupChromeColor.hairline(for: scheme), lineWidth: 1))
        }
        if let issue = state?.issue {
            bannerBox(ImportDiscoveryLogic.issueMessage(issue, folder: issueFolderName), attention: true)
        }
        if let transportError {
            bannerBox(transportError, attention: true)
        }
    }

    private func bannerBox(_ text: String, attention: Bool) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(attention ? SetupChromeColor.solOrange : SetupChromeColor.ink(for: scheme))
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(SetupChromeColor.hairline(for: scheme).opacity(0.28)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(SetupChromeColor.hairline(for: scheme), lineWidth: 1))
    }

    @ViewBuilder
    private var contentView: some View {
        let hasChecks = state?.oneTime != nil || state?.repeatCheck != nil
        switch pairingStatus {
        case .unpaired:
            Text(MacStrings.macos_desktopimportpage_discovery_deferunpaired())
                .font(.callout)
                .foregroundStyle(SetupChromeColor.softInk(for: scheme))
        case .markUnconfirmed:
            Text(MacStrings.macos_desktopimportpage_discovery_defermark())
                .font(.callout)
                .foregroundStyle(SetupChromeColor.softInk(for: scheme))
        case .ready:
            if !hasChecks, state?.capabilityIssue == .unsupported {
                Text(MacStrings.macos_desktopimportpage_discovery_deferunsupported())
                    .font(.callout)
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
            } else if !hasChecks, state?.capabilityIssue == .offline {
                VStack(alignment: .leading, spacing: 8) {
                    Text(MacStrings.macos_desktopimportpage_discovery_deferoffline())
                        .font(.callout)
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                    Button(MacStrings.macos_desktopimportpage_discovery_actiontryagain()) {
                        onRetryCapabilities()
                    }
                    .disabled(busy)
                }
            } else if !hasChecks {
                idleEntryView
            } else if let st = state {
                VStack(alignment: .leading, spacing: 10) {
                    if let repeatCheck = st.repeatCheck {
                        checkBlock(
                            repeatCheck,
                            isRepeat: true,
                            hasRepeatSibling: false,
                            repeatFolderName: nil,
                            confirmation: st.confirmation
                        )
                    }
                    if let oneTime = st.oneTime {
                        let repFolder = st.repeatCheck.map {
                            let n = ImportDiscoveryLogic.folderDisplayName($0.location)
                            return n.isEmpty ? $0.location : n
                        }
                        checkBlock(
                            oneTime,
                            isRepeat: false,
                            hasRepeatSibling: st.repeatCheck != nil,
                            repeatFolderName: repFolder,
                            confirmation: st.confirmation
                        )
                    }
                }
            }
        }
    }

    private var idleEntryView: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let loc = state?.defaultLocation, !loc.isEmpty {
                let folder = ImportDiscoveryLogic.folderDisplayName(loc)
                let labelFolder = folder.isEmpty ? loc : folder
                Text(MacStrings.macos_desktopimportpage_discovery_scopedefault(labelFolder))
                    .font(.callout)
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                Text(loc)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                HStack(spacing: 8) {
                    Button(MacStrings.macos_desktopimportpage_discovery_actioncheckdefault(labelFolder)) {
                        runAction("check_downloads")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(SetupChromeColor.solOrange)
                    .disabled(busy)
                    .accessibilityIdentifier(AXID.Deck.importDiscoveryCheckDefault)

                    Button(MacStrings.macos_desktopimportpage_discovery_actionchooseanother()) {
                        runAction("check_folder")
                    }
                    .disabled(busy)
                    .accessibilityIdentifier(AXID.Deck.importDiscoveryChooseFolder)
                }
            } else {
                Text(
                    state?.defaultUnavailableReason == .home
                        ? MacStrings.macos_desktopimportpage_discovery_xdghome()
                        : MacStrings.macos_desktopimportpage_discovery_scopemanual()
                )
                    .font(.callout)
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                Button(MacStrings.macos_desktopimportpage_discovery_actionchoosefolder()) {
                    runAction("check_folder")
                }
                .buttonStyle(.borderedProminent)
                .tint(SetupChromeColor.solOrange)
                .disabled(busy)
                .accessibilityIdentifier(AXID.Deck.importDiscoveryChooseFolder)
            }

            DisclosureGroup(
                MacStrings.macos_desktopimportpage_discovery_detailstoggle(),
                isExpanded: $whatLooksAtExpanded
            ) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(
                        [
                            MacStrings.macos_desktopimportpage_discovery_detailsb1(),
                            MacStrings.macos_desktopimportpage_discovery_detailsb2(),
                            MacStrings.macos_desktopimportpage_discovery_detailsb3(),
                            MacStrings.macos_desktopimportpage_discovery_detailsb4(),
                        ],
                        id: \.self
                    ) { line in
                        Text("• \(line)")
                            .font(.caption)
                            .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                    }
                }
                .padding(.top, 4)
            }
            .font(.caption)
            .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
        }
    }

    @ViewBuilder
    private func checkBlock(
        _ check: ImportDiscoveryCheck,
        isRepeat: Bool,
        hasRepeatSibling: Bool,
        repeatFolderName: String?,
        confirmation: ImportDiscoveryConfirmation?
    ) -> some View {
        let folder = {
            let n = ImportDiscoveryLogic.folderDisplayName(check.location)
            return n.isEmpty ? check.location : n
        }()

        let inner = VStack(alignment: .leading, spacing: 8) {
            if check.phase == .checking {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(MacStrings.macos_desktopimportpage_discovery_checkingfolder(folder))
                            .font(.callout.weight(.semibold))
                        Text(MacStrings.macos_desktopimportpage_discovery_checkingdetail())
                            .font(.caption)
                            .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                    }
                    Spacer(minLength: 8)
                    Button(MacStrings.macos_desktopimportpage_discovery_actioncancel()) {
                        runAction("cancel", id: check.id)
                    }
                    .disabled(busy)
                }
            } else if check.phase == .paused || check.phase == .unavailable {
                recoveryBlock(check, folder: folder, isRepeat: isRepeat)
            } else {
                checkHeader(
                    check,
                    folder: folder,
                    isRepeat: isRepeat,
                    hasRepeatSibling: hasRepeatSibling,
                    repeatFolderName: repeatFolderName
                )

                if !isRepeat, hasRepeatSibling, let oldFolder = repeatFolderName,
                   check.canRepeat, switchConfirmCheckId == check.id {
                    switchConfirmView(checkId: check.id, newFolder: folder, oldFolder: oldFolder)
                }

                if check.overlapsFolders {
                    Text(
                        isRepeat
                            ? MacStrings.macos_desktopimportpage_discovery_overlaprepeat(folder)
                            : MacStrings.macos_desktopimportpage_discovery_overlaponetime(folder)
                    )
                    .font(.caption)
                    .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                }

                checkRowsAndEmpty(check, folder: folder, isRepeat: isRepeat, confirmation: confirmation)

                if let skipped = ImportDiscoveryLogic.skippedSummary(check) {
                    skippedView(check: check, folder: folder, summary: skipped)
                }

                let dismissed = check.rows.filter(\.dismissed)
                if !dismissed.isEmpty {
                    dismissedView(checkId: check.id, rows: dismissed)
                }

                if !isRepeat, !hasRepeatSibling, check.canRepeat, optInDismissedCheckId != check.id {
                    optInCard(check: check, folder: folder)
                }
            }
        }

        if !isRepeat && hasRepeatSibling {
            inner
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(SetupChromeColor.hairline(for: scheme).opacity(0.28)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(SetupChromeColor.hairline(for: scheme), lineWidth: 1))
        } else {
            inner
        }
    }

    @ViewBuilder
    private func recoveryBlock(_ check: ImportDiscoveryCheck, folder: String, isRepeat: Bool) -> some View {
        let isCloud = check.reasons.contains("cloud")
        if isRepeat {
            Text(
                isCloud
                    ? MacStrings.macos_desktopimportpage_discovery_pausedcloudheadline(folder)
                    : MacStrings.macos_desktopimportpage_discovery_pausedaccessheadline(folder)
            )
            .font(.callout.weight(.semibold))
            .foregroundStyle(SetupChromeColor.solOrange)
            Text(
                isCloud
                    ? MacStrings.macos_desktopimportpage_discovery_pausedcloudbody(folder)
                    : MacStrings.macos_desktopimportpage_discovery_pausedaccessbody()
            )
            .font(.callout)
            .foregroundStyle(SetupChromeColor.softInk(for: scheme))
            HStack(spacing: 8) {
                if !isCloud {
                    Button(MacStrings.macos_desktopimportpage_discovery_actionopensystemsettings()) {
                        openFilesSettings()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(SetupChromeColor.solOrange)
                    .accessibilityIdentifier(AXID.Deck.importDiscoveryOpenSettings)
                }
                Button(
                    isCloud
                        ? MacStrings.macos_desktopimportpage_discovery_actionchooselocal()
                        : MacStrings.macos_desktopimportpage_discovery_actionchooseanother()
                ) {
                    runAction("check_folder")
                }
                .disabled(busy)
                Button(MacStrings.macos_desktopimportpage_discovery_actionturnoff()) {
                    runAction("stop")
                }
                .disabled(busy)
            }
        } else if isCloud {
            Text(MacStrings.macos_desktopimportpage_discovery_onetimecloudheadline(folder))
                .font(.callout.weight(.semibold))
            Text(MacStrings.macos_desktopimportpage_discovery_onetimecloudbody())
                .font(.callout)
                .foregroundStyle(SetupChromeColor.softInk(for: scheme))
            HStack(spacing: 8) {
                Button(MacStrings.macos_desktopimportpage_discovery_actionchooselocal()) {
                    runAction("check_folder")
                }
                .buttonStyle(.borderedProminent)
                .tint(SetupChromeColor.solOrange)
                .disabled(busy)
                Button(MacStrings.macos_desktopimportpage_discovery_actionclose()) {
                    runAction("close", id: check.id)
                }
                .disabled(busy)
            }
        } else {
            Text(MacStrings.macos_desktopimportpage_discovery_onetimeaccess(folder))
                .font(.callout)
                .foregroundStyle(SetupChromeColor.softInk(for: scheme))
            HStack(spacing: 8) {
                Button(MacStrings.macos_desktopimportpage_discovery_actionopensystemsettings()) {
                    openFilesSettings()
                }
                .buttonStyle(.borderedProminent)
                .tint(SetupChromeColor.solOrange)
                .accessibilityIdentifier(AXID.Deck.importDiscoveryOpenSettings)
                Button(MacStrings.macos_desktopimportpage_discovery_actionchooseanother()) {
                    runAction("check_folder")
                }
                .disabled(busy)
                Button(MacStrings.macos_desktopimportpage_discovery_actionclose()) {
                    runAction("close", id: check.id)
                }
                .disabled(busy)
            }
        }
    }

    @ViewBuilder
    private func checkHeader(
        _ check: ImportDiscoveryCheck,
        folder: String,
        isRepeat: Bool,
        hasRepeatSibling: Bool,
        repeatFolderName: String?
    ) -> some View {
        let when = check.lastSuccess.map { ImportDiscoveryLogic.formatRelative($0) }
            ?? MacStrings.macos_desktop_shared_app_justnow()
        if isRepeat {
            VStack(alignment: .leading, spacing: 6) {
                Text(MacStrings.macos_desktopimportpage_discovery_repeatactiveidle(folder))
                    .font(.callout.weight(.semibold))
                Text(
                    check.phase == .partial
                        ? MacStrings.macos_desktopimportpage_discovery_repeatmetapartial(when)
                        : MacStrings.macos_desktopimportpage_discovery_repeatmeta(when)
                )
                .font(.caption)
                .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                HStack(spacing: 8) {
                    Button(MacStrings.macos_desktopimportpage_discovery_actionchecknow()) {
                        runAction("check_now")
                    }
                    .disabled(busy)
                    Button(MacStrings.macos_desktopimportpage_discovery_actioncheckanother()) {
                        runAction("check_folder")
                    }
                    .disabled(busy)
                    Button(MacStrings.macos_desktopimportpage_discovery_actionturnoff()) {
                        runAction("stop")
                    }
                    .disabled(busy)
                }
            }
        } else if hasRepeatSibling, let repFolder = repeatFolderName {
            VStack(alignment: .leading, spacing: 6) {
                Text(MacStrings.macos_desktopimportpage_discovery_otherheader(folder))
                    .font(.callout.weight(.semibold))
                Text(MacStrings.macos_desktopimportpage_discovery_othersubnote(repFolder))
                    .font(.caption)
                    .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                HStack(spacing: 8) {
                    if check.canRepeat, switchConfirmCheckId != check.id {
                        Button(MacStrings.macos_desktopimportpage_discovery_actionswitchrepeat(folder)) {
                            switchConfirmCheckId = check.id
                        }
                        .disabled(busy)
                    }
                    Button(MacStrings.macos_desktopimportpage_discovery_actionclose()) {
                        runAction("close", id: check.id)
                    }
                    .disabled(busy)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text(MacStrings.macos_desktopimportpage_discovery_checkedheader(folder, when))
                    .font(.callout.weight(.semibold))
                HStack(spacing: 8) {
                    Button(MacStrings.macos_desktopimportpage_discovery_actionchooseanother()) {
                        runAction("check_folder")
                    }
                    .disabled(busy)
                    Button(MacStrings.macos_desktopimportpage_discovery_actionclose()) {
                        runAction("close", id: check.id)
                    }
                    .disabled(busy)
                }
            }
        }
    }

    private func switchConfirmView(checkId: String, newFolder: String, oldFolder: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(MacStrings.macos_desktopimportpage_discovery_switchheading(newFolder))
                .font(.callout.weight(.semibold))
            Text(MacStrings.macos_desktopimportpage_discovery_switchbody(oldFolder))
                .font(.callout)
                .foregroundStyle(SetupChromeColor.softInk(for: scheme))
            HStack(spacing: 8) {
                Button(MacStrings.macos_desktopimportpage_discovery_switchconfirm()) {
                    switchConfirmCheckId = nil
                    runAction("enable_repeat", id: checkId)
                }
                .buttonStyle(.borderedProminent)
                .tint(SetupChromeColor.solOrange)
                .disabled(busy)
                Button(MacStrings.macos_desktopimportpage_discovery_switchkeep(oldFolder)) {
                    switchConfirmCheckId = nil
                }
                .disabled(busy)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(SetupChromeColor.solOrange.opacity(scheme == .dark ? 0.14 : 0.10)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(SetupChromeColor.solOrange.opacity(0.45), lineWidth: 1))
    }

    @ViewBuilder
    private func checkRowsAndEmpty(
        _ check: ImportDiscoveryCheck,
        folder: String,
        isRepeat: Bool,
        confirmation: ImportDiscoveryConfirmation?
    ) -> some View {
        let grouped = ImportDiscoveryLogic.groupCheckRows(check.rows)
        let emptyKind = ImportDiscoveryLogic.checkEmptyKind(check)
        switch emptyKind {
        case .hasRows:
            VStack(alignment: .leading, spacing: 8) {
                ForEach(grouped.active) { item in
                    switch item {
                    case .single(let row):
                        candidateRow(row, folder: folder, confirmation: confirmation)
                    case .split(let group):
                        splitGroupView(group, folder: folder, confirmation: confirmation)
                    case .macJournalPair(let pair):
                        VStack(alignment: .leading, spacing: 6) {
                            Text(MacStrings.macos_desktopimportpage_discovery_macjournalpair())
                                .font(.caption)
                                .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                            ForEach(pair.rows) { row in
                                candidateRow(row, folder: folder, confirmation: confirmation)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(SetupChromeColor.hairline(for: scheme).opacity(0.28)))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(SetupChromeColor.hairline(for: scheme), lineWidth: 1))
                    }
                }
            }
        case .allDismissed:
            Text(MacStrings.macos_desktopimportpage_discovery_alldismissed())
                .font(.callout)
                .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
        case .emptyPartial:
            VStack(alignment: .leading, spacing: 6) {
                Text(MacStrings.macos_desktopimportpage_discovery_emptypartial(folder))
                    .font(.callout)
                    .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                Button(MacStrings.macos_desktopimportpage_discovery_actioncheckagain()) {
                    if isRepeat {
                        runAction("check_now")
                    } else {
                        runAction("retry", id: check.id)
                    }
                }
                .disabled(busy)
            }
        case .emptyClean:
            Text(MacStrings.macos_desktopimportpage_discovery_emptyclean(folder))
                .font(.callout)
                .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
        case .other:
            EmptyView()
        }
    }

    private func splitGroupView(
        _ group: DiscoverySplitGroup,
        folder: String,
        confirmation: ImportDiscoveryConfirmation?
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(MacStrings.macos_desktopimportpage_discovery_splitheading_plural(group.rows.count))
                .font(.callout.weight(.semibold))
            if group.hasGap {
                let missingText = ImportDiscoveryLogic.formatConjunctionList(group.missingParts.map { MacStrings.number($0) })
                Text(MacStrings.macos_desktopimportpage_discovery_splitgap_plural(group.missingParts.count, missingText))
                    .font(.caption)
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
            } else {
                let partsText = ImportDiscoveryLogic.formatConjunctionList(group.presentParts.map { MacStrings.number($0) })
                Text(MacStrings.macos_desktopimportpage_discovery_splitunknown_plural(group.presentParts.count, partsText))
                    .font(.caption)
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
            }
            Text(MacStrings.macos_desktopimportpage_discovery_splitguidance())
                .font(.caption)
                .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
            ForEach(group.rows) { row in
                candidateRow(row, folder: folder, confirmation: confirmation)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(SetupChromeColor.hairline(for: scheme).opacity(0.28)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(SetupChromeColor.hairline(for: scheme), lineWidth: 1))
    }

    @ViewBuilder
    private func candidateRow(
        _ row: ImportDiscoveryRow,
        folder: String,
        confirmation: ImportDiscoveryConfirmation?
    ) -> some View {
        let isConfirming = confirmation?.rowId == row.id
        VStack(alignment: .leading, spacing: 4) {
            Divider()
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ImportDiscoveryLogic.rowKindLabel(row.kind))
                        .font(.caption)
                        .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                    Text(row.name)
                        .font(.callout.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if row.oversize {
                    Text(MacStrings.macos_desktopimportpage_discovery_oversizechip())
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(SetupChromeColor.hairline(for: scheme).opacity(0.28)))
                        .overlay(Capsule().stroke(SetupChromeColor.hairline(for: scheme), lineWidth: 1))
                }
            }

            Text(metaLine(for: row, folder: folder))
                .font(.caption)
                .foregroundStyle(SetupChromeColor.faintInk(for: scheme))

            if row.oversize {
                let limit = ImportDiscoveryLogic.formatBinarySize(row.sizeLimit ?? defaultImportDiscoveryTransferLimitBytes)
                Text(
                    row.size.map {
                        MacStrings.macos_desktopimportpage_discovery_oversizedetailsized(
                            ImportDiscoveryLogic.formatBinarySize($0),
                            limit
                        )
                    } ?? MacStrings.macos_desktopimportpage_discovery_oversizedetailunsized(limit)
                )
                .font(.caption)
                .foregroundStyle(SetupChromeColor.softInk(for: scheme))
            } else {
                Text(ImportDiscoveryLogic.rowReasonText(row))
                    .font(.caption)
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                if !isConfirming, let caveat = ImportDiscoveryLogic.rowMixedCaveat(row) {
                    Text(caveat)
                        .font(.caption)
                        .foregroundStyle(SetupChromeColor.ink(for: scheme))
                }
            }

            if let confirm = confirmation, confirm.rowId == row.id {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text(MacStrings.macos_desktopimportpage_discovery_confirmdestination())
                            .font(.caption)
                            .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                        if ImportDiscoveryLogic.markMatchesDestination(mark: confirmedMark, destination: confirm.destination),
                           let mark = confirmedMark {
                            JournalMarkInlineView(
                                mark: mark,
                                chipSide: 14,
                                wordSize: 13,
                                wordInk: SetupChromeColor.ink(for: scheme),
                                dotInk: SetupChromeColor.faintInk(for: scheme)
                            )
                        } else {
                            Text(confirm.destination)
                                .font(.callout.weight(.semibold))
                        }
                    }
                    Text(ImportDiscoveryLogic.confirmationBodyText(row))
                        .font(.callout)
                        .foregroundStyle(SetupChromeColor.ink(for: scheme))
                    HStack(spacing: 8) {
                        Button(ImportDiscoveryLogic.confirmationPrimaryButton(row)) {
                            runAction("confirm", id: confirm.id)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(SetupChromeColor.solOrange)
                        .disabled(busy)
                        .accessibilityIdentifier(AXID.Deck.importDiscoveryConfirm)

                        Button(MacStrings.macos_desktopimportpage_discovery_confirmbtnleave()) {
                            runAction("leave")
                        }
                        .disabled(busy)
                        .accessibilityIdentifier(AXID.Deck.importDiscoveryLeave)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(SetupChromeColor.solOrange.opacity(scheme == .dark ? 0.14 : 0.10)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(SetupChromeColor.solOrange.opacity(0.45), lineWidth: 1))
                .padding(.top, 4)
            } else {
                HStack(spacing: 8) {
                    if ImportDiscoveryLogic.rowCanChoose(row) {
                        let actionName: String = {
                            if case .takeoutPhotosInPlace = ImportDiscoveryLogic.rowActionMode(row) {
                                return "prepare_photos"
                            }
                            return "choose"
                        }()
                        Button(MacStrings.macos_desktopimportpage_discovery_actionimport()) {
                            runAction(actionName, id: row.id)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(SetupChromeColor.solOrange)
                        .disabled(busy)
                        .accessibilityLabel(MacStrings.macos_desktopimportpage_discovery_a11yimport(row.name))
                    }
                    Button(MacStrings.macos_desktopimportpage_discovery_actionreveal()) {
                        runAction("reveal", id: row.id)
                    }
                    .disabled(busy)
                    .accessibilityLabel(MacStrings.macos_desktopimportpage_discovery_a11yreveal(row.name))
                    Button(MacStrings.macos_desktopimportpage_discovery_actiondismiss()) {
                        runAction("dismiss", id: row.id)
                    }
                    .disabled(busy)
                    .accessibilityLabel(MacStrings.macos_desktopimportpage_discovery_a11ydismiss(row.name))
                }
                .padding(.top, 4)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AXID.Deck.importDiscoveryRow(row.id))
    }

    private func metaLine(for row: ImportDiscoveryRow, folder: String) -> String {
        let dateStr = row.modified.map { ImportDiscoveryLogic.formatDate($0) }
        switch (row.size, dateStr) {
        case (.some(let sz), .some(let dt)):
            return MacStrings.macos_desktopimportpage_discovery_metasized(
                folder,
                ImportDiscoveryLogic.formatBinarySize(sz),
                dt
            )
        case (.none, .some(let dt)):
            return MacStrings.macos_desktopimportpage_discovery_metaunsized(folder, dt)
        case (.some(let sz), .none):
            return "\(folder) · \(ImportDiscoveryLogic.formatBinarySize(sz))"
        case (.none, .none):
            return folder
        }
    }

    private func skippedView(check: ImportDiscoveryCheck, folder: String, summary: DiscoverySkippedSummary) -> some View {
        let expandedBinding = Binding<Bool>(
            get: { skippedExpandedIds.contains(check.id) },
            set: { if $0 { skippedExpandedIds.insert(check.id) } else { skippedExpandedIds.remove(check.id) } }
        )
        return VStack(alignment: .leading, spacing: 4) {
            Divider()
            Text(
                {
                    switch summary {
                    case .limit:
                        return MacStrings.macos_desktopimportpage_discovery_skippedlimit(folder)
                    case .counted(let n):
                        return MacStrings.macos_desktopimportpage_discovery_skippedcounted_plural(n, folder)
                    }
                }()
            )
            .font(.caption)
            .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
            DisclosureGroup(MacStrings.macos_desktopimportpage_discovery_skippedtoggle(), isExpanded: expandedBinding) {
                Text(MacStrings.macos_desktopimportpage_discovery_skippedbody())
                    .font(.caption)
                    .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                    .padding(.top, 4)
            }
            .font(.caption)
            .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
        }
    }

    private func dismissedView(checkId: String, rows: [ImportDiscoveryRow]) -> some View {
        let expandedBinding = Binding<Bool>(
            get: { dismissedExpandedIds.contains(checkId) },
            set: { if $0 { dismissedExpandedIds.insert(checkId) } else { dismissedExpandedIds.remove(checkId) } }
        )
        return DisclosureGroup(
            MacStrings.macos_desktopimportpage_discovery_dismissedtoggle(MacStrings.number(rows.count)),
            isExpanded: expandedBinding
        ) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(rows) { row in
                    HStack(alignment: .center, spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(ImportDiscoveryLogic.rowKindLabel(row.kind))
                                .font(.caption2)
                                .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                            Text(row.name)
                                .font(.caption.weight(.semibold))
                        }
                        Spacer(minLength: 8)
                        Button(MacStrings.macos_desktopimportpage_discovery_actionshowagain()) {
                            runAction("recover", id: row.id)
                        }
                        .disabled(busy)
                        .accessibilityLabel(MacStrings.macos_desktopimportpage_discovery_a11yrecover(row.name))
                        Button(MacStrings.macos_desktopimportpage_discovery_actionreveal()) {
                            runAction("reveal", id: row.id)
                        }
                        .disabled(busy)
                        .accessibilityLabel(MacStrings.macos_desktopimportpage_discovery_a11yreveal(row.name))
                    }
                }
            }
            .padding(.top, 4)
        }
        .font(.caption)
        .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
    }

    private func optInCard(check: ImportDiscoveryCheck, folder: String) -> some View {
        let isCleanEmpty = ImportDiscoveryLogic.checkEmptyKind(check) == .emptyClean
        return VStack(alignment: .leading, spacing: 6) {
            Text(MacStrings.macos_desktopimportpage_discovery_repeatoptinheading(folder))
                .font(.callout.weight(.semibold))
            Text(
                isCleanEmpty
                    ? MacStrings.macos_desktopimportpage_discovery_repeatoptinempty(folder)
                    : MacStrings.macos_desktopimportpage_discovery_repeatoptinmatches(folder)
            )
            .font(.caption)
            .foregroundStyle(SetupChromeColor.softInk(for: scheme))
            HStack(spacing: 8) {
                Button(MacStrings.macos_desktopimportpage_discovery_repeatoptinenable(folder)) {
                    runAction("enable_repeat", id: check.id)
                }
                .disabled(busy)
                Button(MacStrings.macos_desktopimportpage_discovery_repeatoptinnotnow()) {
                    optInDismissedCheckId = check.id
                }
                .disabled(busy)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(SetupChromeColor.hairline(for: scheme).opacity(0.28)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(SetupChromeColor.hairline(for: scheme), lineWidth: 1))
    }

    private func runAction(_ action: String, id: String? = nil) {
        guard !busy else { return }
        let prevRepeatFolder = state?.repeatCheck.map {
            let n = ImportDiscoveryLogic.folderDisplayName($0.location)
            return n.isEmpty ? $0.location : n
        }
        busy = true
        transportError = nil
        if action == "check_downloads" || action == "check_folder" || action == "check_now" || action == "retry" || action == "close" {
            cancelledNotice = false
            stoppedFolder = nil
        }
        Task { @MainActor in
            await onAction(action, id)
            if action == "cancel" {
                cancelledNotice = true
                announce(MacStrings.macos_desktopimportpage_discovery_cancelled())
            } else if action == "stop", let prev = prevRepeatFolder {
                stoppedFolder = prev
                announce(MacStrings.macos_desktopimportpage_discovery_stopped(prev))
            }
            busy = false
        }
    }
}
