// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import SolstoneCore

/// Pure state model, wire decoder, guards, and tile rollup for one-time
/// in-place Google Takeout Photos imports in macOS desktop Import.
public enum TakeoutPhotosAvailability: String, Sendable, Equatable, Codable {
    case ready
    case featureDisabled = "feature_disabled"
    case serviceUnavailable = "service_unavailable"
    case unpaired
    case markUnconfirmed = "mark_unconfirmed"
    case journalOffline = "journal_offline"
    case journalUnsupported = "journal_unsupported"
    case storeUnreadable = "store_unreadable"
}

public struct TakeoutJournalMarkChip: Sendable, Equatable, Codable {
    public let hex: String
    public let rotated: Bool

    public init(hex: String, rotated: Bool) {
        self.hex = hex
        self.rotated = rotated
    }
}

public struct TakeoutJournalMarkSummary: Sendable, Equatable, Codable {
    public let words: String
    public let chips: [TakeoutJournalMarkChip]

    public init(words: String, chips: [TakeoutJournalMarkChip]) {
        self.words = words
        self.chips = chips
    }
}

public struct TakeoutInputItem: Sendable, Equatable, Identifiable {
    public let id: String
    public let displayName: String
    public let sizeBytes: Int64?
    public let partNumber: Int?
    public let isTgz: Bool

    public init(id: String, displayName: String, sizeBytes: Int64?, partNumber: Int?, isTgz: Bool) {
        self.id = id
        self.displayName = displayName
        self.sizeBytes = sizeBytes
        self.partNumber = partNumber
        self.isTgz = isTgz
    }
}

public enum TakeoutInputKind: String, Sendable, Equatable {
    case archives
    case folder
}

public enum TakeoutPreparingSource: String, Sendable, Equatable {
    case manual
    case discovery
    case drop
}

public enum TakeoutPreparingIssue: Sendable, Equatable {
    case missingParts([Int])
    case mixedSeries
    case cloudPlaceholder(count: Int)
    case unreadableInput
    case notPhotosExport(suggestedOrdinaryKind: String?)
    case unsupportedLocation
    case pickerLimit
}

public enum TakeoutScanningStage: String, Sendable, Equatable {
    case readingLocal = "reading_local"
    case selectingInJournal = "selecting_in_journal"
}

public enum TakeoutInterruptReason: String, Sendable, Equatable {
    case journalOffline = "journal_offline"
    case appRestarted = "app_restarted"
    case sourceMissing = "source_missing"
    case sourceChanged = "source_changed"
    case journalError = "journal_error"
}

public enum TakeoutInterruptStage: String, Sendable, Equatable {
    case scanning
    case transferring
}

public enum TakeoutCancelStage: String, Sendable, Equatable {
    case scanning
    case selection
    case transferring
}

public enum TakeoutFailureReason: String, Sendable, Equatable {
    case unreadableArchive = "unreadable_archive"
    case encryptedArchive = "encrypted_archive"
    case corruptArchive = "corrupt_archive"
    case noPhotos = "no_photos"
    case limit
    case selectionFailed = "selection_failed"
    case journalUnsupported = "journal_unsupported"
    case insufficientSpace = "insufficient_space"
    case sourceChanged = "source_changed"
    case other
}

public struct TakeoutReceiptCounts: Sendable, Equatable {
    public let received: Int?
    public let matchedOnReceipt: Int?
    public let suppressedAtReceipt: Int?
    public let leftOutAtReceipt: Int?

    public init(
        received: Int? = nil,
        matchedOnReceipt: Int? = nil,
        suppressedAtReceipt: Int? = nil,
        leftOutAtReceipt: Int? = nil
    ) {
        self.received = received
        self.matchedOnReceipt = matchedOnReceipt
        self.suppressedAtReceipt = suppressedAtReceipt
        self.leftOutAtReceipt = leftOutAtReceipt
    }

    public var anyKnown: Bool {
        received != nil || matchedOnReceipt != nil || suppressedAtReceipt != nil || leftOutAtReceipt != nil
    }

    public var anyPositive: Bool {
        (received ?? 0) > 0
            || (matchedOnReceipt ?? 0) > 0
            || (suppressedAtReceipt ?? 0) > 0
            || (leftOutAtReceipt ?? 0) > 0
    }

    public var doneTotal: Int {
        (received ?? 0) + (matchedOnReceipt ?? 0) + (suppressedAtReceipt ?? 0) + (leftOutAtReceipt ?? 0)
    }
}

public enum TakeoutPhotosPhase: Sendable, Equatable {
    case idle
    case preparing(
        source: TakeoutPreparingSource,
        inputKind: TakeoutInputKind,
        items: [TakeoutInputItem],
        totalBytes: Int64?,
        hasTgz: Bool,
        unknownTotalParts: Bool,
        blockingIssue: TakeoutPreparingIssue?,
        canStartScan: Bool
    )
    case scanning(
        stage: TakeoutScanningStage,
        inputKind: TakeoutInputKind,
        hasTgz: Bool,
        partsDone: Int,
        partsTotal: Int,
        itemsChecked: Int,
        photosFound: Int,
        unsupportedFormatSkipped: Int,
        unreadableSkipped: Int,
        fraction: Double?,
        canCancel: Bool
    )
    case readyToReview(
        reviewID: String?,
        inputKind: TakeoutInputKind,
        hasTgz: Bool,
        canCancel: Bool,
        resuming: Bool
    )
    case transferring(
        runID: String?,
        importID: String?,
        hasTgz: Bool,
        chosenTotal: Int,
        receipts: TakeoutReceiptCounts,
        pendingToDeliver: Int?,
        skippedUnsupportedFormat: Int,
        skippedUnreadable: Int,
        canCancel: Bool
    )
    case interrupted(
        runID: String?,
        importID: String?,
        inputKind: TakeoutInputKind?,
        stageBeforeInterrupt: TakeoutInterruptStage,
        reason: TakeoutInterruptReason,
        errorMessage: String?,
        chosenTotal: Int?,
        receipts: TakeoutReceiptCounts,
        remainingCount: Int?,
        autoResumesWhenOnline: Bool,
        canResumeInPlace: Bool,
        canRelocate: Bool
    )
    case cancelled(
        stageBeforeCancel: TakeoutCancelStage,
        receipts: TakeoutReceiptCounts,
        importID: String?
    )
    case completed(
        importID: String?,
        scannedTotal: Int?,
        receipts: TakeoutReceiptCounts,
        locallyCollapsedCopies: Int,
        skippedUnsupportedFormat: Int,
        skippedUnreadable: Int,
        leftOutTotal: Int,
        earliestDate: String?,
        latestDate: String?
    )
    case failed(
        inputKind: TakeoutInputKind?,
        hasTgz: Bool,
        reason: TakeoutFailureReason,
        errorMessage: String?,
        receipts: TakeoutReceiptCounts,
        importID: String?,
        canRetry: Bool
    )

    /// True when an interrupted transfer requires manual resume and still has remaining photos.
    public var holdsBack: Bool {
        guard case let .interrupted(_, _, _, stage, _, _, chosenTotal, receipts, remainingCount, autoResumes, _, _) = self else {
            return false
        }
        guard stage == .transferring, !autoResumes else { return false }
        let remaining = remainingCount ?? max(0, (chosenTotal ?? 0) - receipts.doneTotal)
        return remaining > 0
    }
}

public struct TakeoutPhotosDocument: Sendable, Equatable {
    public let serviceAvailable: Bool
    public let availability: TakeoutPhotosAvailability
    public let destinationMark: TakeoutJournalMarkSummary?
    public let phase: TakeoutPhotosPhase

    public init(
        serviceAvailable: Bool,
        availability: TakeoutPhotosAvailability,
        destinationMark: TakeoutJournalMarkSummary?,
        phase: TakeoutPhotosPhase
    ) {
        self.serviceAvailable = serviceAvailable
        self.availability = availability
        self.destinationMark = destinationMark
        self.phase = phase
    }

    /// Sealed remaining items genuinely queued to deliver for an active or auto-resumable
    /// Takeout Photos transfer. Returns 0 when service/availability is not ready, during
    /// scanning/selection, or when interrupted during scanning or manual-only pause.
    public var waitingCount: Int {
        guard serviceAvailable, availability == .ready else { return 0 }
        switch phase {
        case .transferring(_, _, _, let chosenTotal, let receipts, let pendingToDeliver, _, _, _):
            if let pendingToDeliver {
                return max(0, pendingToDeliver)
            }
            return max(0, chosenTotal - receipts.doneTotal)
        case .interrupted(_, _, _, let stage, _, _, let chosenTotal, let receipts, let remainingCount, let autoResumes, _, _):
            guard stage == .transferring, autoResumes else { return 0 }
            if let remainingCount {
                return max(0, remainingCount)
            }
            if let chosenTotal {
                return max(0, chosenTotal - receipts.doneTotal)
            }
            return 0
        case .idle, .preparing, .scanning, .readyToReview, .cancelled, .completed, .failed:
            return 0
        }
    }

    /// True when a Takeout Photos transfer is interrupted without auto-resume and still has
    /// remaining photos not counted in `waitingCount`.
    public var holdsBack: Bool {
        guard serviceAvailable, availability == .ready else { return false }
        return phase.holdsBack
    }

    public static let failClosed = TakeoutPhotosDocument(
        serviceAvailable: false,
        availability: .serviceUnavailable,
        destinationMark: nil,
        phase: .idle
    )

    public var isActiveRun: Bool {
        if case .idle = phase { return false }
        return true
    }

    public var effectiveAvailability: TakeoutPhotosAvailability {
        if serviceAvailable { return availability }
        return availability == .ready ? .serviceUnavailable : availability
    }

    public var canStartScan: Bool {
        guard serviceAvailable, availability == .ready else { return false }
        guard case let .preparing(_, _, items, _, _, _, blockingIssue, canStart) = phase else { return false }
        return canStart && blockingIssue == nil && !items.isEmpty
    }

    public var canOpenReview: Bool {
        guard serviceAvailable, availability == .ready else { return false }
        guard case let .readyToReview(reviewID, _, _, _, _) = phase else { return false }
        return TakeoutPhotosModel.isValidReviewID(reviewID)
    }
}

public enum TakeoutEmptySelectionKind: Sendable, Equatable {
    case noPhotosFound
    case noEligiblePhotos
    case noMemorablePhotos
}

public enum TakeoutTilePriority: Sendable, Equatable {
    case needsAttention
    case readyToReview
    case sending
    case scanning
    case paused
}

public struct TakeoutPhotosTileSignal: Sendable, Equatable {
    public let priority: TakeoutTilePriority
    public let wordKey: String
    public let sublineKey: String
    public let sublineArgs: [String: String]

    public init(priority: TakeoutTilePriority, wordKey: String, sublineKey: String, sublineArgs: [String: String] = [:]) {
        self.priority = priority
        self.wordKey = wordKey
        self.sublineKey = sublineKey
        self.sublineArgs = sublineArgs
    }
}

/// Keyed string resolver for isolated Takeout Photos presentation.
/// Production integration binds this to generated `MacStrings` calls; isolated tests
/// inject a key-echoing resolver without pinning English text.
public struct TakeoutPhotosStrings: Sendable {
    public let resolve: @Sendable (_ key: String, _ args: [String: String]) -> String
    public let formatCount: @Sendable (_ value: Int) -> String

    public init(
        resolve: @escaping @Sendable (_ key: String, _ args: [String: String]) -> String,
        formatCount: @escaping @Sendable (_ value: Int) -> String = { value in
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            return formatter.string(from: NSNumber(value: value))?.latinDigits ?? String(value)
        }
    ) {
        self.resolve = resolve
        self.formatCount = formatCount
    }

    public func text(_ key: String, _ args: [String: String] = [:]) -> String {
        resolve(key, args)
    }

    public func plural(_ key: String, count: Int, extra: [String: String] = [:]) -> String {
        var args = extra
        args["count"] = String(count)
        args["display"] = formatCount(count)
        return resolve(key, args)
    }
}

public enum TakeoutPhotosModel {
    /// Validates a 64-lowercase-hex public review identifier (never a path or filename).
    public static func isValidReviewID(_ value: String?) -> Bool {
        guard let value, value.utf8.count == 64 else { return false }
        return value.utf8.allSatisfy { b in
            (b >= 0x30 && b <= 0x39) || (b >= 0x61 && b <= 0x66)
        }
    }

    /// Validates a journal import identifier (`YYYYMMDD_HHMMSS`).
    public static func isValidImportID(_ value: String?) -> Bool {
        guard let value, value.utf8.count == 15 else { return false }
        let bytes = Array(value.utf8)
        for idx in 0..<15 {
            if idx == 8 {
                if bytes[idx] != 0x5F { return false }
            } else if bytes[idx] < 0x30 || bytes[idx] > 0x39 {
                return false
            }
        }
        return true
    }

    /// Decodes a raw JSON snapshot from `ImportSource.takeoutPhotosData`.
    /// Fails closed on nil, malformed JSON, or unknown availability/phase kinds.
    public static func decode(_ data: Data?) -> TakeoutPhotosDocument {
        guard let data, !data.isEmpty,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return .failClosed
        }
        guard let serviceAvailable = root["service_available"] as? Bool,
              let availStr = root["availability"] as? String,
              let availability = TakeoutPhotosAvailability(rawValue: availStr),
              let phaseObj = root["phase"] as? [String: Any],
              let phase = decodePhase(phaseObj)
        else {
            return .failClosed
        }
        let mark = decodeMark(root["destination_mark"])
        return TakeoutPhotosDocument(
            serviceAvailable: serviceAvailable,
            availability: availability,
            destinationMark: mark,
            phase: phase
        )
    }

    public static func classifyEmptySelection(
        scannedTotal: Int?,
        skippedUnsupportedFormat: Int,
        skippedUnreadable: Int
    ) -> TakeoutEmptySelectionKind {
        let scanned = max(0, scannedTotal ?? 0)
        if scanned == 0 { return .noPhotosFound }
        if skippedUnsupportedFormat + skippedUnreadable >= scanned {
            return .noEligiblePhotos
        }
        return .noMemorablePhotos
    }

    public static func tileSignal(
        for doc: TakeoutPhotosDocument,
        formatCount: (Int) -> String = { String($0) }
    ) -> TakeoutPhotosTileSignal? {
        switch doc.phase {
        case .failed:
            return TakeoutPhotosTileSignal(
                priority: .needsAttention,
                wordKey: "macos.desktopshellmodel.needsattention",
                sublineKey: "macos.desktopimportpage.takeoutphotos.tile.attention"
            )
        case let .interrupted(_, _, _, _, reason, _, _, _, _, _, _, _):
            switch reason {
            case .sourceMissing, .sourceChanged, .journalError:
                return TakeoutPhotosTileSignal(
                    priority: .needsAttention,
                    wordKey: "macos.desktopshellmodel.needsattention",
                    sublineKey: "macos.desktopimportpage.takeoutphotos.tile.attention"
                )
            case .journalOffline, .appRestarted:
                return TakeoutPhotosTileSignal(
                    priority: .paused,
                    wordKey: "macos.desktopimportpage.paused",
                    sublineKey: "macos.desktopimportpage.takeoutphotos.tile.paused"
                )
            }
        case .readyToReview:
            return TakeoutPhotosTileSignal(
                priority: .readyToReview,
                wordKey: "macos.desktopimportpage.readytoreview",
                sublineKey: "macos.desktopimportpage.takeoutphotos.tile.review"
            )
        case let .transferring(_, _, _, chosenTotal, receipts, _, _, _, _):
            let mixed = (receipts.matchedOnReceipt ?? 0) > 0
                || (receipts.suppressedAtReceipt ?? 0) > 0
                || (receipts.leftOutAtReceipt ?? 0) > 0
            let done = mixed ? receipts.doneTotal : (receipts.received ?? 0)
            return TakeoutPhotosTileSignal(
                priority: .sending,
                wordKey: "macos.desktopimportpage.sending",
                sublineKey: "macos.desktopimportpage.takeoutphotos.tile.sending",
                sublineArgs: [
                    "count": String(chosenTotal),
                    "doneDisplay": formatCount(done),
                    "totalDisplay": formatCount(chosenTotal),
                ]
            )
        case .scanning:
            return TakeoutPhotosTileSignal(
                priority: .scanning,
                wordKey: "macos.desktopimportpage.takeoutphotos.tile.scanningword",
                sublineKey: "macos.desktopimportpage.takeoutphotos.tile.scanning"
            )
        case .idle, .preparing, .cancelled, .completed:
            return nil
        }
    }

    public static func formatByteSize(_ bytes: Int64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(max(0, bytes))
        var idx = 0
        while value >= 1024.0 && idx < units.count - 1 {
            value /= 1024.0
            idx += 1
        }
        let formatted: String
        if idx == 0 {
            formatted = String(Int64(value.rounded()))
        } else {
            let raw = sizeNumber(value, places: value >= 10.0 ? 1 : 2)
            formatted = raw.replacingOccurrences(of: #"[.,]?0+$"#, with: "", options: .regularExpression)
        }
        return "\(formatted) \(units[idx])"
    }

    // MARK: - Private JSON helpers

    private static func nonEmptyString(_ raw: Any?) -> String? {
        guard let str = raw as? String else { return nil }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func nonNegInt(_ raw: Any?) -> Int? {
        guard let num = raw as? NSNumber else { return nil }
        if CFGetTypeID(num) == CFBooleanGetTypeID() { return nil }
        let val = num.intValue
        return val >= 0 ? val : nil
    }

    private static func nonNegInt64(_ raw: Any?) -> Int64? {
        guard let num = raw as? NSNumber else { return nil }
        if CFGetTypeID(num) == CFBooleanGetTypeID() { return nil }
        let val = num.int64Value
        return val >= 0 ? val : nil
    }

    private static func decodeMark(_ raw: Any?) -> TakeoutJournalMarkSummary? {
        guard let dict = raw as? [String: Any],
              let words = nonEmptyString(dict["words"])
        else { return nil }
        let chipsArr = dict["chips"] as? [[String: Any]] ?? []
        let chips = chipsArr.compactMap { entry -> TakeoutJournalMarkChip? in
            guard let hex = nonEmptyString(entry["hex"]) else { return nil }
            return TakeoutJournalMarkChip(hex: hex, rotated: (entry["rotated"] as? Bool) == true)
        }
        return TakeoutJournalMarkSummary(words: words, chips: chips)
    }

    private static func decodeBlockingIssue(_ raw: Any?) -> TakeoutPreparingIssue? {
        guard let dict = raw as? [String: Any], let kind = dict["kind"] as? String else { return nil }
        switch kind {
        case "missing_parts":
            let nums = (dict["missing_numbers"] as? [Any] ?? [])
                .compactMap(nonNegInt)
                .filter { $0 > 0 }
            return .missingParts(nums)
        case "mixed_series":
            return .mixedSeries
        case "cloud_placeholder":
            return .cloudPlaceholder(count: max(1, nonNegInt(dict["count"]) ?? 1))
        case "unreadable_input":
            return .unreadableInput
        case "not_photos_export":
            return .notPhotosExport(suggestedOrdinaryKind: nonEmptyString(dict["suggested_ordinary_kind"]))
        case "unsupported_location":
            return .unsupportedLocation
        case "picker_limit":
            return .pickerLimit
        default:
            return nil
        }
    }

    private static func decodeReceipts(_ p: [String: Any]) -> TakeoutReceiptCounts {
        TakeoutReceiptCounts(
            received: nonNegInt(p["received_count"]),
            matchedOnReceipt: nonNegInt(p["matched_on_receipt"]),
            suppressedAtReceipt: nonNegInt(p["suppressed_at_receipt"]),
            leftOutAtReceipt: nonNegInt(p["left_out_at_receipt"])
        )
    }

    private static func decodePhase(_ p: [String: Any]) -> TakeoutPhotosPhase? {
        guard let kind = p["kind"] as? String else { return nil }
        switch kind {
        case "idle":
            return .idle
        case "preparing":
            let source = (p["source"] as? String).flatMap(TakeoutPreparingSource.init(rawValue:)) ?? .manual
            let inputKind = (p["input_kind"] as? String).flatMap(TakeoutInputKind.init(rawValue:)) ?? .archives
            let rawItems = p["items"] as? [[String: Any]] ?? []
            let items = rawItems.compactMap { entry -> TakeoutInputItem? in
                guard let id = nonEmptyString(entry["id"]),
                      let name = nonEmptyString(entry["display_name"])
                else { return nil }
                return TakeoutInputItem(
                    id: id,
                    displayName: name,
                    sizeBytes: nonNegInt64(entry["size_bytes"]),
                    partNumber: nonNegInt(entry["part_number"]),
                    isTgz: (entry["is_tgz"] as? Bool) == true
                )
            }
            let rawBlocking = p["blocking_issue"]
            let hasRawBlockingIssue = rawBlocking != nil && !(rawBlocking is NSNull)
            let issue = decodeBlockingIssue(rawBlocking)
            let canStart = (p["can_start_scan"] as? Bool) == true && !hasRawBlockingIssue && !items.isEmpty
            return .preparing(
                source: source,
                inputKind: inputKind,
                items: items,
                totalBytes: nonNegInt64(p["total_bytes"]),
                hasTgz: (p["has_tgz"] as? Bool) == true,
                unknownTotalParts: (p["unknown_total_parts"] as? Bool) == true,
                blockingIssue: issue,
                canStartScan: canStart
            )
        case "scanning":
            let stage = (p["stage"] as? String).flatMap(TakeoutScanningStage.init(rawValue:)) ?? .readingLocal
            let inputKind = (p["input_kind"] as? String).flatMap(TakeoutInputKind.init(rawValue:)) ?? .archives
            let fracNum = (p["fraction"] as? NSNumber).flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() ? nil : $0.doubleValue }
            let clampedFraction = fracNum.flatMap { $0.isFinite ? min(1.0, max(0.0, $0)) : nil }
            return .scanning(
                stage: stage,
                inputKind: inputKind,
                hasTgz: (p["has_tgz"] as? Bool) == true,
                partsDone: nonNegInt(p["parts_done"]) ?? 0,
                partsTotal: nonNegInt(p["parts_total"]) ?? 0,
                itemsChecked: nonNegInt(p["items_checked"]) ?? 0,
                photosFound: nonNegInt(p["photos_found"]) ?? 0,
                unsupportedFormatSkipped: nonNegInt(p["unsupported_format_skipped"]) ?? 0,
                unreadableSkipped: nonNegInt(p["unreadable_skipped"]) ?? 0,
                fraction: clampedFraction,
                canCancel: (p["can_cancel"] as? Bool) != false
            )
        case "ready_to_review":
            let rawID = nonEmptyString(p["review_id"])
            let validReviewID = isValidReviewID(rawID) ? rawID : nil
            let inputKind = (p["input_kind"] as? String).flatMap(TakeoutInputKind.init(rawValue:)) ?? .archives
            let rawImport = nonEmptyString(p["import_id"])
            let priorReceipts = TakeoutReceiptCounts(
                received: nonNegInt(p["received_count"]),
                matchedOnReceipt: nonNegInt(p["matched_on_receipt"]),
                suppressedAtReceipt: nonNegInt(p["suppressed_at_receipt"]),
                leftOutAtReceipt: nonNegInt(p["left_out_at_receipt"])
            )
            let inferredResuming = (p["resuming"] as? Bool) ?? (isValidImportID(rawImport) || priorReceipts.anyPositive)
            return .readyToReview(
                reviewID: validReviewID,
                inputKind: inputKind,
                hasTgz: (p["has_tgz"] as? Bool) == true,
                canCancel: (p["can_cancel"] as? Bool) != false,
                resuming: inferredResuming
            )
        case "transferring":
            let rawImport = nonEmptyString(p["import_id"])
            return .transferring(
                runID: nonEmptyString(p["run_id"]),
                importID: isValidImportID(rawImport) ? rawImport : nil,
                hasTgz: (p["has_tgz"] as? Bool) == true,
                chosenTotal: nonNegInt(p["chosen_total"]) ?? 0,
                receipts: TakeoutReceiptCounts(
                    received: nonNegInt(p["received_count"]) ?? 0,
                    matchedOnReceipt: nonNegInt(p["matched_on_receipt"]) ?? 0,
                    suppressedAtReceipt: nonNegInt(p["suppressed_at_receipt"]) ?? 0,
                    leftOutAtReceipt: nonNegInt(p["left_out_at_receipt"]) ?? 0
                ),
                pendingToDeliver: nonNegInt(p["pending_to_deliver"]),
                skippedUnsupportedFormat: nonNegInt(p["skipped_unsupported_format"]) ?? 0,
                skippedUnreadable: nonNegInt(p["skipped_unreadable"]) ?? 0,
                canCancel: (p["can_cancel"] as? Bool) != false
            )
        case "interrupted":
            let stage = (p["stage_before_interrupt"] as? String).flatMap(TakeoutInterruptStage.init(rawValue:)) ?? .transferring
            let reason = (p["reason"] as? String).flatMap(TakeoutInterruptReason.init(rawValue:)) ?? .journalError
            let rawImport = nonEmptyString(p["import_id"])
            return .interrupted(
                runID: nonEmptyString(p["run_id"]),
                importID: isValidImportID(rawImport) ? rawImport : nil,
                inputKind: (p["input_kind"] as? String).flatMap(TakeoutInputKind.init(rawValue:)),
                stageBeforeInterrupt: stage,
                reason: reason,
                errorMessage: nonEmptyString(p["error_message"]),
                chosenTotal: nonNegInt(p["chosen_total"]),
                receipts: decodeReceipts(p),
                remainingCount: nonNegInt(p["remaining_count"]),
                autoResumesWhenOnline: (p["auto_resumes_when_online"] as? Bool) == true,
                canResumeInPlace: (p["can_resume_in_place"] as? Bool) == true,
                canRelocate: (p["can_relocate"] as? Bool) != false
            )
        case "cancelled":
            let stage = (p["stage_before_cancel"] as? String).flatMap(TakeoutCancelStage.init(rawValue:)) ?? .scanning
            let rawImport = nonEmptyString(p["import_id"])
            return .cancelled(
                stageBeforeCancel: stage,
                receipts: TakeoutReceiptCounts(
                    received: nonNegInt(p["received_count"]) ?? 0,
                    matchedOnReceipt: nonNegInt(p["matched_on_receipt"]) ?? 0,
                    suppressedAtReceipt: nonNegInt(p["suppressed_at_receipt"]) ?? 0,
                    leftOutAtReceipt: nonNegInt(p["left_out_at_receipt"]) ?? 0
                ),
                importID: isValidImportID(rawImport) ? rawImport : nil
            )
        case "completed":
            let rawImport = nonEmptyString(p["import_id"])
            return .completed(
                importID: isValidImportID(rawImport) ? rawImport : nil,
                scannedTotal: nonNegInt(p["scanned_total"]),
                receipts: TakeoutReceiptCounts(
                    received: nonNegInt(p["received_count"]) ?? 0,
                    matchedOnReceipt: nonNegInt(p["matched_on_receipt"]) ?? 0,
                    suppressedAtReceipt: nonNegInt(p["suppressed_at_receipt"]) ?? 0,
                    leftOutAtReceipt: nonNegInt(p["left_out_at_receipt"]) ?? 0
                ),
                locallyCollapsedCopies: nonNegInt(p["locally_collapsed_copies"]) ?? 0,
                skippedUnsupportedFormat: nonNegInt(p["skipped_unsupported_format"]) ?? 0,
                skippedUnreadable: nonNegInt(p["skipped_unreadable"]) ?? 0,
                leftOutTotal: nonNegInt(p["left_out_total"]) ?? 0,
                earliestDate: nonEmptyString(p["earliest_date"]),
                latestDate: nonEmptyString(p["latest_date"])
            )
        case "failed":
            let reason = (p["reason"] as? String).flatMap(TakeoutFailureReason.init(rawValue:)) ?? .other
            let rawImport = nonEmptyString(p["import_id"])
            let canRetry = reason == .limit ? false : (p["can_retry"] as? Bool) == true
            return .failed(
                inputKind: (p["input_kind"] as? String).flatMap(TakeoutInputKind.init(rawValue:)),
                hasTgz: (p["has_tgz"] as? Bool) == true,
                reason: reason,
                errorMessage: nonEmptyString(p["error_message"]),
                receipts: decodeReceipts(p),
                importID: isValidImportID(rawImport) ? rawImport : nil,
                canRetry: canRetry
            )
        default:
            return nil
        }
    }
}
