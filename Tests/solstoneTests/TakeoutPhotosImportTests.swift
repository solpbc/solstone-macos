// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import Foundation
import SwiftUI
import Testing
@testable import solstone

struct TakeoutPhotosImportTests {
    private static let validReviewID = String(repeating: "a", count: 64)
    private static let validImportID = "20261211_183000"

    private static let echoStrings = TakeoutPhotosStrings(
        resolve: { key, args in
            if args.isEmpty { return "[\(key)]" }
            let pairs = args.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
            return "[\(key)|\(pairs)]"
        },
        formatCount: { String($0) }
    )

    @Test func failsClosedOnNilMalformedOrUnknownStates() {
        let samples: [Data?] = [
            nil,
            Data(),
            Data("{bad json".utf8),
            Data("{}".utf8),
            Data(#"{"service_available":true,"availability":"future_state","phase":{"kind":"idle"}}"#.utf8),
            Data(#"{"service_available":true,"availability":"ready","phase":{"kind":"future_phase"}}"#.utf8),
        ]
        for raw in samples {
            let doc = TakeoutPhotosModel.decode(raw)
            #expect(doc.serviceAvailable == false)
            #expect(doc.availability == .serviceUnavailable)
            #expect(doc.phase == .idle)
            #expect(doc.canStartScan == false)
            #expect(doc.canOpenReview == false)
        }
    }

    @Test func validatesSixtyFourLowercaseHexReviewIDsAndImportIDs() {
        #expect(TakeoutPhotosModel.isValidReviewID(Self.validReviewID) == true)
        #expect(TakeoutPhotosModel.isValidReviewID(String(repeating: "A", count: 64)) == false)
        #expect(TakeoutPhotosModel.isValidReviewID(String(repeating: "a", count: 63)) == false)
        #expect(TakeoutPhotosModel.isValidReviewID(String(repeating: "a", count: 65)) == false)
        #expect(TakeoutPhotosModel.isValidReviewID(String(repeating: "a", count: 63) + "g") == false)
        #expect(TakeoutPhotosModel.isValidReviewID(nil) == false)

        #expect(TakeoutPhotosModel.isValidImportID(Self.validImportID) == true)
        #expect(TakeoutPhotosModel.isValidImportID("invalid") == false)
        #expect(TakeoutPhotosModel.isValidImportID(nil) == false)
    }

    @Test func enforcesScanStartPositiveAndNegativeTwins() {
        func preparingJSON(
            serviceAvailable: Bool = true,
            availability: String = "ready",
            blockingIssue: String = "null",
            canStart: Bool = true
        ) -> Data {
            Data("""
            {
              "service_available": \(serviceAvailable),
              "availability": "\(availability)",
              "destination_mark": {"words": "amber · pine", "chips": [{"hex": "#e8913a", "rotated": false}]},
              "phase": {
                "kind": "preparing",
                "source": "manual",
                "input_kind": "archives",
                "items": [{"id": "1", "display_name": "takeout-001.zip", "size_bytes": 1024, "part_number": 1, "is_tgz": false}],
                "total_bytes": 1024,
                "has_tgz": false,
                "unknown_total_parts": true,
                "blocking_issue": \(blockingIssue),
                "can_start_scan": \(canStart)
              }
            }
            """.utf8)
        }

        // Positive twin
        let ready = TakeoutPhotosModel.decode(preparingJSON())
        #expect(ready.canStartScan == true)
        #expect(ready.isActiveRun == true)

        // Negative twins: flipping any single precondition disables scan
        let negativeData: [Data] = [
            preparingJSON(serviceAvailable: false),
            preparingJSON(availability: "journal_offline"),
            preparingJSON(availability: "journal_unsupported"),
            preparingJSON(availability: "unpaired"),
            preparingJSON(availability: "mark_unconfirmed"),
            preparingJSON(availability: "service_unavailable"),
            preparingJSON(canStart: false),
            preparingJSON(blockingIssue: #"{"kind":"missing_parts","missing_numbers":[2]}"#),
        ]
        for raw in negativeData {
            let doc = TakeoutPhotosModel.decode(raw)
            #expect(doc.canStartScan == false)
        }
    }

    @Test func readyToReviewRequiresValidReviewIDAndNeverAllowsMissingOrMalformed() {
        let validRaw = Data("""
        {
          "service_available": true,
          "availability": "ready",
          "phase": {
            "kind": "ready_to_review",
            "review_id": "\(Self.validReviewID)",
            "input_kind": "archives",
            "has_tgz": false,
            "can_cancel": true,
            "resuming": false
          }
        }
        """.utf8)
        let validDoc = TakeoutPhotosModel.decode(validRaw)
        #expect(validDoc.canOpenReview == true)
        if case let .readyToReview(reviewID, _, _, canCancel, resuming) = validDoc.phase {
            #expect(reviewID == Self.validReviewID)
            #expect(canCancel == true)
            #expect(resuming == false)
        } else {
            Issue.record("Expected readyToReview phase")
        }

        for bad in ["null", "\"\"", "\"not-hex\"", "\"\(String(repeating: "A", count: 64))\""] {
            let raw = Data("""
            {
              "service_available": true,
              "availability": "ready",
              "phase": {
                "kind": "ready_to_review",
                "review_id": \(bad),
                "input_kind": "folder",
                "has_tgz": false,
                "can_cancel": true
              }
            }
            """.utf8)
            let doc = TakeoutPhotosModel.decode(raw)
            #expect(doc.canOpenReview == false)
        }
    }

    @Test func forcesCanRetryFalseOnCapacityLimitAndAcceptsNullCountsAndPartialReceipts() {
        let tgzLimit = Data("""
        {
          "service_available": true,
          "availability": "ready",
          "phase": {
            "kind": "failed",
            "input_kind": "archives",
            "has_tgz": true,
            "reason": "limit",
            "received_count": 0,
            "matched_on_receipt": 3,
            "import_id": "\(Self.validImportID)",
            "can_retry": true
          }
        }
        """.utf8)
        let doc = TakeoutPhotosModel.decode(tgzLimit)
        if case let .failed(_, hasTgz, reason, _, receipts, importID, canRetry) = doc.phase {
            #expect(hasTgz == true)
            #expect(reason == .limit)
            #expect(canRetry == false)
            #expect(receipts.anyPositive == true)
            #expect(receipts.matchedOnReceipt == 3)
            #expect(importID == Self.validImportID)
        } else {
            Issue.record("Expected failed limit phase")
        }

        // Corrupt checkpoint failure with null received_count
        let nullCounts = Data("""
        {
          "service_available": true,
          "availability": "ready",
          "phase": {
            "kind": "failed",
            "reason": "other",
            "received_count": null,
            "can_retry": false
          }
        }
        """.utf8)
        let nullDoc = TakeoutPhotosModel.decode(nullCounts)
        if case let .failed(_, _, reason, _, receipts, _, canRetry) = nullDoc.phase {
            #expect(reason == .other)
            #expect(receipts.anyKnown == false)
            #expect(canRetry == false)
        } else {
            Issue.record("Expected failed other phase")
        }
    }

    @Test func classifiesThreeWayEmptySelectionIncludingHeicOnlyAndNegativeTwin() {
        #expect(TakeoutPhotosModel.classifyEmptySelection(scannedTotal: 0, skippedUnsupportedFormat: 0, skippedUnreadable: 0) == .noPhotosFound)
        #expect(TakeoutPhotosModel.classifyEmptySelection(scannedTotal: nil, skippedUnsupportedFormat: 0, skippedUnreadable: 0) == .noPhotosFound)
        // HEIC-only: all 10 checked photo files unsupported
        #expect(TakeoutPhotosModel.classifyEmptySelection(scannedTotal: 10, skippedUnsupportedFormat: 10, skippedUnreadable: 0) == .noEligiblePhotos)
        // Negative twin: 3 unsupported + 1 unreadable < 10 checked
        #expect(TakeoutPhotosModel.classifyEmptySelection(scannedTotal: 10, skippedUnsupportedFormat: 3, skippedUnreadable: 1) == .noMemorablePhotos)
    }

    @Test func mapsTileSignalsWithNonTransferScanningAndNullRestartCounts() {
        let scanning = TakeoutPhotosModel.decode(Data("""
        {
          "service_available": true,
          "availability": "ready",
          "phase": {
            "kind": "scanning",
            "stage": "reading_local",
            "input_kind": "archives",
            "has_tgz": false,
            "parts_done": 1,
            "parts_total": 3,
            "items_checked": 40,
            "photos_found": 35,
            "can_cancel": true
          }
        }
        """.utf8))
        let scanSignal = TakeoutPhotosModel.tileSignal(for: scanning)
        #expect(scanSignal?.priority == .scanning)
        #expect(scanSignal?.wordKey == "macos.desktopimportpage.takeoutphotos.tile.scanningword")

        let restart = TakeoutPhotosModel.decode(Data("""
        {
          "service_available": true,
          "availability": "ready",
          "phase": {
            "kind": "interrupted",
            "stage_before_interrupt": "transferring",
            "reason": "app_restarted",
            "chosen_total": null,
            "received_count": null,
            "matched_on_receipt": null,
            "remaining_count": null,
            "auto_resumes_when_online": false,
            "can_resume_in_place": false,
            "can_relocate": true
          }
        }
        """.utf8))
        let restartSignal = TakeoutPhotosModel.tileSignal(for: restart)
        #expect(restartSignal?.priority == .paused)
    }

    @MainActor
    @Test func hostsIdleAndActiveSwiftUIViewsAcrossKeyPhasesWithoutCrashing() {
        let idleDoc = TakeoutPhotosDocument(
            serviceAvailable: true,
            availability: .ready,
            destinationMark: nil,
            phase: .idle
        )
        let idleHost = NSHostingView(rootView: TakeoutPhotosIdleCardView(
            document: idleDoc,
            strings: Self.echoStrings,
            onAction: { _, _ in }
        ))
        idleHost.frame = NSRect(x: 0, y: 0, width: 420, height: 320)
        idleHost.layoutSubtreeIfNeeded()
        #expect(idleHost.fittingSize.height > 0)

        let phases: [TakeoutPhotosPhase] = [
            .readyToReview(reviewID: Self.validReviewID, inputKind: .archives, hasTgz: false, canCancel: true, resuming: false),
            .completed(
                importID: nil,
                scannedTotal: 10,
                receipts: TakeoutReceiptCounts(received: 0, matchedOnReceipt: 0, suppressedAtReceipt: 0, leftOutAtReceipt: 0),
                locallyCollapsedCopies: 0,
                skippedUnsupportedFormat: 10,
                skippedUnreadable: 0,
                leftOutTotal: 0,
                earliestDate: nil,
                latestDate: nil
            ),
            .failed(
                inputKind: .archives,
                hasTgz: true,
                reason: .limit,
                errorMessage: nil,
                receipts: TakeoutReceiptCounts(received: 0, matchedOnReceipt: 2),
                importID: Self.validImportID,
                canRetry: false
            ),
            .failed(
                inputKind: .archives,
                hasTgz: false,
                reason: .journalUnsupported,
                errorMessage: nil,
                receipts: TakeoutReceiptCounts(),
                importID: nil,
                canRetry: false
            ),
        ]
        for phase in phases {
            let doc = TakeoutPhotosDocument(serviceAvailable: true, availability: .ready, destinationMark: nil, phase: phase)
            let activeHost = NSHostingView(rootView: TakeoutPhotosActiveRunView(
                document: doc,
                strings: Self.echoStrings,
                onAction: { _, _ in }
            ))
            activeHost.frame = NSRect(x: 0, y: 0, width: 420, height: 360)
            activeHost.layoutSubtreeIfNeeded()
            #expect(activeHost.fittingSize.height > 0)
        }
    }

    @Test func rollsUpTakeoutPhotosIntoImportTileWithWorstSignalWins() {
        let scanningData = Data(#"{"service_available":true,"availability":"ready","phase":{"kind":"scanning","stage":"reading_local","input_kind":"archives","has_tgz":false,"parts_done":1,"parts_total":2,"items_checked":10,"photos_found":8,"can_cancel":true}}"#.utf8)
        let scanningTile = deriveImportTile(ImportSnapshot(), takeoutPhotosData: scanningData)
        #expect(scanningTile.state == .waiting)
        #expect(scanningTile.statusLabel != nil)
        #expect(scanningTile.statusLabel != ImportTileState.sending.word)

        let reviewData = Data(#"{"service_available":true,"availability":"ready","phase":{"kind":"ready_to_review","review_id":"\#(Self.validReviewID)","input_kind":"archives","has_tgz":false,"can_cancel":true,"resuming":false}}"#.utf8)
        let reviewTile = deriveImportTile(ImportSnapshot(), takeoutPhotosData: reviewData)
        #expect(reviewTile.state == .readyToReview)

        let failedData = Data(#"{"service_available":true,"availability":"ready","phase":{"kind":"failed","input_kind":"archives","has_tgz":false,"reason":"limit","can_retry":false}}"#.utf8)
        let failedTile = deriveImportTile(ImportSnapshot(), takeoutPhotosData: failedData)
        #expect(failedTile.state == .needsAttention)
    }

}
