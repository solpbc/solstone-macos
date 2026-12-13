// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import Foundation
import JournalMarkKit
import SwiftUI
import Testing
@testable import solstone

@Suite("Import discovery logic, contract, and snapshots")
@MainActor
struct ImportDiscoveryViewTests {
    private let isolatedDefaults = IsolatedUserDefaults()

    init() {
        _ = NSApplication.shared
        JournalMarkFont.register()
    }

    @Test func wireJSONRoundTripAndIssueCapabilityCoverage() throws {
        let json = """
        {
          "one_time": {
            "id": "chk-1",
            "location": "/Users/alex/Downloads/",
            "phase": "partial",
            "last_success": 1765400100,
            "skipped": 3,
            "reasons": ["cloud", "limit"],
            "can_repeat": true,
            "overlaps_folders": true,
            "future_check_field": "ignored",
            "rows": [
              {
                "id": "r1",
                "name": "huge.enex",
                "size": 2684354560,
                "modified": 1765390000,
                "kind": "enex",
                "mixed": false,
                "oversize": true,
                "size_limit": 2147483648,
                "dismissed": false,
                "can_choose": false,
                "gap": false,
                "future_row_field": 123
              }
            ]
          },
          "unseen": 2,
          "issue": "gone",
          "capability_issue": "offline",
          "default_location": "/Users/alex/Downloads",
          "default_unavailable_reason": "access",
          "future_top_level": true
        }
        """
        let state = try ImportDiscoveryState.decodeWireJSON(Data(json.utf8))
        #expect(state.unseen == 2)
        #expect(state.issue == .gone)
        #expect(state.capabilityIssue == .offline)
        #expect(state.defaultUnavailableReason == .access)
        let oneTime = try #require(state.oneTime)
        #expect(oneTime.overlapsFolders)
        #expect(ImportDiscoveryLogic.folderDisplayName(oneTime.location) == "Downloads")
        #expect(ImportDiscoveryLogic.folderDisplayName("/") == "/")
        #expect(oneTime.rows[0].sizeLimit == 2_147_483_648)
        #expect(ImportDiscoveryLogic.skippedSummary(oneTime) == .limit)
        #expect(ImportDiscoveryLogic.formatBinarySize(defaultImportDiscoveryTransferLimitBytes) == "4 GiB")
        #expect(ImportDiscoveryLogic.formatBinarySize(2_147_483_648) == "2 GiB")

        let messages = Set(ImportDiscoveryIssue.allCases.map { ImportDiscoveryLogic.issueMessage($0, folder: "Downloads") })
        #expect(messages.count == 5)
    }

    @Test func homeTilePrecedenceAndSeenDeduplication() {
        var idleSnap = ImportSnapshot()
        idleSnap.waiting = .waiting
        let unseen1 = deriveImportTile(idleSnap, discoveryUnseen: 1)
        #expect(unseen1.state == .idle)
        #expect(unseen1.displayedWord == nil)
        #expect(unseen1.subline == MacStrings.macos_desktopimportpage_tilediscovery_plural(1))
        #expect(unseen1.accessibilityValue == MacStrings.macos_desktopimportpage_tilediscovery_plural(1))

        let zero = deriveImportTile(idleSnap, discoveryUnseen: 0)
        #expect(zero.subline == ImportCopy.tileSubline)

        var activeSnap = ImportSnapshot()
        activeSnap.rows = [ImportRow(id: "r1", name: "a.zip", kind: .sending, retryable: false, savedAtJournal: false)]
        let sendingBeats = deriveImportTile(activeSnap, discoveryUnseen: 4)
        #expect(sendingBeats.state == .sending)

        var reviewSnap = ImportSnapshot()
        reviewSnap.rows = [ImportRow(id: "r2", name: "b.zip", kind: .readyToReview, retryable: false, savedAtJournal: true)]
        let reviewBeats = deriveImportTile(reviewSnap, discoveryUnseen: 4)
        #expect(reviewBeats.state == .readyToReview)

        let state = ImportDiscoveryState(
            repeatCheck: ImportDiscoveryCheck(id: "rep-1", location: "/Users/alex/Downloads", phase: .complete, lastSuccess: 1_765_400_000),
            unseen: 2
        )
        #expect(ImportDiscoveryLogic.shouldMarkSeen(windowVisible: false, miniaturized: false, isImportPane: true, state: state, lastSeenKey: nil) == nil)
        #expect(ImportDiscoveryLogic.shouldMarkSeen(windowVisible: true, miniaturized: true, isImportPane: true, state: state, lastSeenKey: nil) == nil)
        #expect(ImportDiscoveryLogic.shouldMarkSeen(windowVisible: true, miniaturized: false, isImportPane: false, state: state, lastSeenKey: nil) == nil)
        let firstDecision = ImportDiscoveryLogic.shouldMarkSeenDecision(
            windowVisible: true,
            miniaturized: false,
            isImportPane: true,
            state: state,
            lastSeenKey: nil
        )
        #expect(firstDecision?.repeatCheckId == "rep-1")
        #expect(ImportDiscoveryLogic.shouldMarkSeenDecision(
            windowVisible: true,
            miniaturized: false,
            isImportPane: true,
            state: state,
            lastSeenKey: firstDecision?.dedupKey
        ) == nil)
        // Advancing lastSuccess or unseen with same repeatCheck.id re-dispatches seen(rep-1).
        let advancedState = ImportDiscoveryState(
            repeatCheck: ImportDiscoveryCheck(id: "rep-1", location: "/Users/alex/Downloads", phase: .complete, lastSuccess: 1_765_400_900),
            unseen: 3
        )
        let secondDecision = ImportDiscoveryLogic.shouldMarkSeenDecision(
            windowVisible: true,
            miniaturized: false,
            isImportPane: true,
            state: advancedState,
            lastSeenKey: firstDecision?.dedupKey
        )
        #expect(secondDecision?.repeatCheckId == "rep-1")
        // Zero unseen never dispatches seen.
        let zeroUnseen = ImportDiscoveryState(
            repeatCheck: ImportDiscoveryCheck(id: "rep-1", location: "/Users/alex/Downloads", phase: .complete, lastSuccess: 1_765_400_900),
            unseen: 0
        )
        #expect(ImportDiscoveryLogic.shouldMarkSeenDecision(
            windowVisible: true,
            miniaturized: false,
            isImportPane: true,
            state: zeroUnseen,
            lastSeenKey: nil
        ) == nil)
        // Settings window visibility must ignore menubar/status windows, sheets, hidden app, and miniaturized Settings.
        let statusBarOnly = [ImportDiscoveryWindowSnapshot(isSettings: false, isSheet: false, isVisible: true, isMiniaturized: false)]
        #expect(!ImportDiscoveryLogic.isSettingsWindowVisible(appHidden: false, windows: statusBarOnly))
        let miniaturizedSettingsWithStatusBar = statusBarOnly + [
            ImportDiscoveryWindowSnapshot(isSettings: true, isSheet: false, isVisible: true, isMiniaturized: true)
        ]
        #expect(!ImportDiscoveryLogic.isSettingsWindowVisible(appHidden: false, windows: miniaturizedSettingsWithStatusBar))
        let visibleSettings = statusBarOnly + [
            ImportDiscoveryWindowSnapshot(isSettings: true, isSheet: false, isVisible: true, isMiniaturized: false)
        ]
        #expect(!ImportDiscoveryLogic.isSettingsWindowVisible(appHidden: true, windows: visibleSettings))
        #expect(ImportDiscoveryLogic.isSettingsWindowVisible(appHidden: false, windows: visibleSettings))
        // Passive enter fires once per visible entry even when unseen == 0.
        #expect(ImportDiscoveryLogic.shouldSendEnter(windowVisible: true, miniaturized: false, isImportPane: true, alreadyEntered: false))
        #expect(!ImportDiscoveryLogic.shouldSendEnter(windowVisible: true, miniaturized: false, isImportPane: true, alreadyEntered: true))
        #expect(!ImportDiscoveryLogic.shouldSendEnter(windowVisible: false, miniaturized: false, isImportPane: true, alreadyEntered: false))
        #expect(!ImportDiscoveryLogic.shouldSendEnter(windowVisible: true, miniaturized: true, isImportPane: true, alreadyEntered: false))
    }

    @Test func splitGroupingLeadingGapMacJournalPairAndUnsizedConfirmation() {
        let rows: [ImportDiscoveryRow] = [
            ImportDiscoveryRow(id: "a2", name: "takeout-002.zip", kind: .keep, canChoose: true, part: 2, gap: true, groupId: "g1"),
            ImportDiscoveryRow(id: "a3", name: "takeout-003.zip", kind: .keep, canChoose: true, part: 3, gap: true, groupId: "g1"),
            ImportDiscoveryRow(id: "b1", name: "other-001.zip", kind: .keep, canChoose: true, part: 1, gap: false, groupId: "g2"),
            ImportDiscoveryRow(id: "b2", name: "other-002.zip", kind: .keep, dismissed: true, canChoose: true, part: 2, gap: false, groupId: "g2"),
            ImportDiscoveryRow(id: "b3", name: "other-003.zip", kind: .keep, canChoose: false, part: 3, gap: false, groupId: "g2"),
            ImportDiscoveryRow(id: "j-zip", name: "AppleJournalEntries.zip", size: 120_000_000, kind: .journal, canChoose: true, groupId: "jp1"),
            ImportDiscoveryRow(id: "j-dir", name: "AppleJournalEntries", kind: .journalFolder, canChoose: true, groupId: "jp1"),
        ]
        let grouped = ImportDiscoveryLogic.groupCheckRows(rows)
        #expect(grouped.dismissed.count == 1)
        #expect(grouped.active.count == 3)
        if case .split(let g1) = grouped.active[0] {
            #expect(g1.missingParts == [1])
            #expect(g1.hasGap)
        } else {
            Issue.record("Expected split group 1")
        }
        if case .split(let g2) = grouped.active[1] {
            #expect(g2.missingParts.isEmpty)
            #expect(!g2.hasGap)
        } else {
            Issue.record("Expected split group 2")
        }
        if case .macJournalPair(let pair) = grouped.active[2] {
            #expect(pair.rows.count == 2)
        } else {
            Issue.record("Expected Mac Apple Journal pair")
        }

        // Size-absent confirmation produces no double spaces; Mac Apple Journal folder and ZIP both use package-only confirmation ahead of mixed.
        let unsizedZip = ImportDiscoveryRow(id: "jz", name: "AppleJournalEntries.zip", size: nil, kind: .journal, canChoose: true)
        let sizedZip = ImportDiscoveryRow(id: "jzs", name: "AppleJournalEntries.zip", size: 310_000_000, kind: .journal, canChoose: true)
        let mixedJournalZip = ImportDiscoveryRow(id: "jzm", name: "AppleJournalEntries.zip", size: 310_000_000, kind: .journal, mixed: true, canChoose: true)
        for zipRow in [unsizedZip, sizedZip, mixedJournalZip] {
            let body = ImportDiscoveryLogic.confirmationBodyText(zipRow)
            #expect(!body.contains("  "))
            #expect(!body.localizedCaseInsensitiveContains("otherwise"))
            #expect(!body.localizedCaseInsensitiveContains("entire"))
            #expect(body.contains("nothing goes to your journal"))
            #expect(ImportDiscoveryLogic.confirmationPrimaryButton(zipRow) == MacStrings.macos_desktopimportpage_discovery_confirmbtnpackage())
        }

        let macDir = ImportDiscoveryRow(id: "jd", name: "AppleJournalEntries", size: nil, kind: .journalFolder, canChoose: true)
        #expect(ImportDiscoveryLogic.confirmationPrimaryButton(macDir) == MacStrings.macos_desktopimportpage_discovery_confirmbtnpackage())

        let failedMsg = ImportDiscoveryLogic.issueMessage(.failed, folder: "Downloads")
        #expect(failedMsg == MacStrings.macos_desktopimportpage_discovery_issuefailed())
        #expect(failedMsg.contains("nothing went to your journal"))

        // Mark destination match check (spaced and compact middot both match)
        let sample = JournalMark.uiTestSample
        let matched = "\(sample.words[0]) · \(sample.words[1])"
        let compact = "\(sample.words[0])·\(sample.words[1])"
        #expect(ImportDiscoveryLogic.markMatchesDestination(mark: sample, destination: matched))
        #expect(ImportDiscoveryLogic.markMatchesDestination(mark: sample, destination: compact))
        #expect(!ImportDiscoveryLogic.markMatchesDestination(mark: sample, destination: "other · journal"))

        // rowCanChoose & whole-file confirmation boundaries
        let notChoosable = ImportDiscoveryRow(id: "nc", name: "a.zip", kind: .keep, canChoose: false)
        #expect(!ImportDiscoveryLogic.rowCanChoose(notChoosable))
        let oversizeChoosable = ImportDiscoveryRow(id: "ov", name: "big.enex", kind: .enex, oversize: true, canChoose: true)
        #expect(!ImportDiscoveryLogic.rowCanChoose(oversizeChoosable))
        let photosRow = ImportDiscoveryRow(id: "tp", name: "takeout-photos.zip", kind: .takeoutPhotos, mixed: true, canChoose: true)
        #expect(ImportDiscoveryLogic.rowCanChoose(photosRow))
        #expect(!ImportDiscoveryLogic.rowKindLabel(.takeoutPhotos).isEmpty)
        #expect(!ImportDiscoveryLogic.rowKindLabel(for: photosRow).isEmpty)
        #expect(!ImportDiscoveryLogic.rowReasonText(photosRow).isEmpty)
        #expect(ImportDiscoveryLogic.rowGuaranteeText(photosRow) != nil)
        #expect(ImportDiscoveryLogic.rowMixedCaveat(photosRow) != nil)
        #expect(ImportDiscoveryLogic.rowMixedCaveat(photosRow) != MacStrings.macos_desktopimportpage_discovery_mixedcaveattakeout())
        let cfm = ImportDiscoveryConfirmation(id: "c1", rowId: "tp", destination: matched, scope: .wholeFile)
        #expect(!ImportDiscoveryLogic.canRenderWholeFileConfirmation(row: photosRow, confirmation: cfm))
        let cfmOversize = ImportDiscoveryConfirmation(id: "c2", rowId: "ov", destination: matched, scope: .wholeFile)
        #expect(!ImportDiscoveryLogic.canRenderWholeFileConfirmation(row: oversizeChoosable, confirmation: cfmOversize))
    }

    @Test func actionModelStopCancelLockAndIssueBoundaries() async {
        let model = ImportDiscoveryCardModel()
        var announced: [String] = []
        var dispatched: [(String, String?)] = []
        var currentState: ImportDiscoveryState? = ImportDiscoveryState(
            repeatCheck: ImportDiscoveryCheck(id: "rep-1", location: "/Users/alex/Downloads", phase: .complete),
            defaultLocation: "/Users/alex/Downloads"
        )

        // Two-step repeat switch: opening/keeping dispatches nothing; confirm dispatches enable_repeat(checkId).
        model.beginSwitchConfirm(checkId: "one-b")
        #expect(model.switchConfirmCheckId == "one-b")
        #expect(dispatched.isEmpty)
        model.keepExistingRepeatFolder()
        #expect(model.switchConfirmCheckId == nil)
        #expect(dispatched.isEmpty)

        // Throwing stop surfaces transportError, passes repeatCheck.id, and NEVER sets stoppedFolder.
        struct StubErr: Error {}
        await model.runAction(
            "stop",
            sourceFolder: "Downloads",
            currentState: { currentState },
            onAction: { action, id in
                dispatched.append((action, id))
                throw StubErr()
            },
            announce: { announced.append($0) }
        )
        #expect(dispatched.last?.0 == "stop" && dispatched.last?.1 == "rep-1")
        #expect(model.transportError == MacStrings.macos_desktopimportpage_discovery_actionerror())
        #expect(model.stoppedFolder == nil)
        #expect(!announced.contains(MacStrings.macos_desktopimportpage_discovery_stopped("Downloads")))

        // Locked/empty stop reply or explicit stopped=false must NOT report stopped.
        announced.removeAll()
        await model.runAction(
            "stop",
            id: "rep-1",
            sourceFolder: "Downloads",
            currentState: { currentState },
            onAction: { _, _ in
                currentState = ImportDiscoveryState()
            },
            announce: { announced.append($0) }
        )
        #expect(model.stoppedFolder == nil)
        #expect(!announced.contains(MacStrings.macos_desktopimportpage_discovery_stopped("Downloads")))

        currentState = ImportDiscoveryState(
            repeatCheck: ImportDiscoveryCheck(id: "rep-1", location: "/Users/alex/Downloads", phase: .complete),
            defaultLocation: "/Users/alex/Downloads"
        )
        await model.runAction(
            "stop",
            id: "rep-1",
            sourceFolder: "Downloads",
            currentState: { currentState },
            onAction: { _, _ in
                currentState = ImportDiscoveryState(defaultLocation: "/Users/alex/Downloads", stopped: false)
            },
            announce: { announced.append($0) }
        )
        #expect(model.stoppedFolder == nil)
        #expect(!announced.contains(MacStrings.macos_desktopimportpage_discovery_stopped("Downloads")))

        // Non-throwing failed stop (repeatCheck stays active with issue=.failed) must NOT report stopped.
        currentState = ImportDiscoveryState(
            repeatCheck: ImportDiscoveryCheck(id: "rep-1", location: "/Users/alex/Downloads", phase: .complete),
            defaultLocation: "/Users/alex/Downloads"
        )
        announced.removeAll()
        await model.runAction(
            "stop",
            id: "rep-1",
            sourceFolder: "Downloads",
            currentState: { currentState },
            onAction: { _, _ in
                currentState = ImportDiscoveryState(
                    repeatCheck: ImportDiscoveryCheck(id: "rep-1", location: "/Users/alex/Downloads", phase: .complete),
                    issue: .failed,
                    defaultLocation: "/Users/alex/Downloads"
                )
            },
            announce: { announced.append($0) }
        )
        #expect(model.stoppedFolder == nil)
        #expect(!announced.contains(MacStrings.macos_desktopimportpage_discovery_stopped("Downloads")))

        // Explicit stopped=true and locked=true wire decode distinguish locked-offline from unlocked-offline stop.
        let decodedStopped = try? ImportDiscoveryState.decodeWireJSON(Data(#"{"unseen":0,"stopped":true}"#.utf8))
        #expect(decodedStopped?.stopped == true)
        #expect(ImportDiscoveryLogic.confirmStopCompleted(state: decodedStopped))
        let unlockedOfflineStopped = try? ImportDiscoveryState.decodeWireJSON(
            Data(#"{"unseen":0,"capability_issue":"offline","stopped":true}"#.utf8)
        )
        #expect(!ImportDiscoveryLogic.isStateLockedOrCleared(unlockedOfflineStopped))
        #expect(ImportDiscoveryLogic.confirmStopCompleted(state: unlockedOfflineStopped))
        let lockedOffline = try? ImportDiscoveryState.decodeWireJSON(
            Data(#"{"unseen":0,"capability_issue":"offline","locked":true}"#.utf8)
        )
        #expect(lockedOffline?.locked == true)
        #expect(ImportDiscoveryLogic.isStateLockedOrCleared(lockedOffline))
        #expect(!ImportDiscoveryLogic.confirmStopCompleted(state: lockedOffline))
        // State read without stopped=true never confirms stop on its own.
        #expect(!ImportDiscoveryLogic.confirmStopCompleted(state: ImportDiscoveryState(defaultLocation: "/Users/alex/Downloads")))
        #expect(!ImportDiscoveryLogic.confirmStopCompleted(state: ImportDiscoveryState()))

        // Clean stop (explicit stopped=true, unlocked, repeatCheck cleared, issue nil) sets stoppedFolder and announces once.
        announced.removeAll()
        await model.runAction(
            "stop",
            id: "rep-1",
            sourceFolder: "Downloads",
            currentState: { currentState },
            onAction: { _, _ in
                currentState = ImportDiscoveryState(defaultLocation: "/Users/alex/Downloads", stopped: true)
            },
            announce: { announced.append($0) }
        )
        #expect(model.stoppedFolder == "Downloads")
        #expect(announced == [MacStrings.macos_desktopimportpage_discovery_stopped("Downloads")])

        // Late stop completion after lock/unpair generation bump must NOT set stoppedFolder.
        announced.removeAll()
        currentState = ImportDiscoveryState(
            repeatCheck: ImportDiscoveryCheck(id: "rep-2", location: "/Users/alex/Downloads", phase: .complete),
            defaultLocation: "/Users/alex/Downloads"
        )
        await model.runAction(
            "stop",
            id: "rep-2",
            sourceFolder: "Downloads",
            currentState: { currentState },
            onAction: { _, _ in
                model.clearTransientOnLockOrUnpair()
                currentState = ImportDiscoveryState(defaultLocation: "/Users/alex/Downloads", stopped: true)
            },
            announce: { announced.append($0) }
        )
        #expect(model.stoppedFolder == nil)
        #expect(announced.isEmpty)

        // OS lock / cleared state immediately wipes stoppedFolder & cancelledNotice so no folder name leaks.
        let prev = currentState
        currentState = ImportDiscoveryState()
        model.reconcile(old: prev, next: currentState, pairingStatus: .ready, announce: { announced.append($0) })
        #expect(model.stoppedFolder == nil)
        #expect(!model.cancelledNotice)

        // Cancel is allowed while a scan action is busy; offline try again dispatches "enter".
        var releaseScan: CheckedContinuation<Void, Never>?
        currentState = ImportDiscoveryState(
            oneTime: ImportDiscoveryCheck(id: "chk-live", location: "/Users/alex/Downloads", phase: .checking),
            defaultLocation: "/Users/alex/Downloads"
        )
        let scanTask = Task { @MainActor in
            await model.runAction(
                "check_downloads",
                sourceFolder: "Downloads",
                currentState: { currentState },
                onAction: { action, id in
                    dispatched.append((action, id))
                    await withCheckedContinuation { cont in releaseScan = cont }
                },
                announce: { announced.append($0) }
            )
        }
        await Task.yield()
        #expect(model.busy)
        await model.runAction(
            "cancel",
            id: "chk-live",
            sourceFolder: "Downloads",
            currentState: { currentState },
            onAction: { action, id in
                dispatched.append((action, id))
                currentState = ImportDiscoveryState(defaultLocation: "/Users/alex/Downloads")
            },
            announce: { announced.append($0) }
        )
        #expect(dispatched.contains(where: { $0.0 == "cancel" && $0.1 == "chk-live" }))
        #expect(model.cancelledNotice)
        releaseScan?.resume()
        await scanTask.value

        // Issue announcement deduplicates when old.issue == next.issue.
        announced.removeAll()
        let withIssue = ImportDiscoveryState(issue: .changed, defaultLocation: "/Users/alex/Downloads")
        model.reconcile(old: currentState, next: withIssue, pairingStatus: .ready, announce: { announced.append($0) })
        model.reconcile(old: withIssue, next: withIssue, pairingStatus: .ready, announce: { announced.append($0) })
        #expect(announced.count == 1)
    }

    @Test func emptyAndPartialCheckKinds() {
        let base = ImportDiscoveryCheck(id: "c1", location: "/Users/alex/Downloads", phase: .complete)
        #expect(ImportDiscoveryLogic.checkEmptyKind(base) == .emptyClean)

        var partial = base
        partial.phase = .partial
        partial.skipped = 2
        #expect(ImportDiscoveryLogic.checkEmptyKind(partial) == .emptyPartial)
        #expect(ImportDiscoveryLogic.skippedSummary(partial) == .counted(2))

        var allDismissed = base
        allDismissed.rows = [ImportDiscoveryRow(id: "d1", name: "a.zip", kind: .keep, dismissed: true)]
        #expect(ImportDiscoveryLogic.checkEmptyKind(allDismissed) == .allDismissed)
    }

    @Test func smallMixedTakeoutWithPhotosModelAndFailClosedGating() throws {
        let json = Data(#"""
        {
          "unseen": 0,
          "default_location": "/Users/alex/Downloads",
          "one_time": {
            "id": "chk-sm",
            "location": "/Users/alex/Downloads",
            "phase": "complete",
            "rows": [
              {
                "id": "dual-keep",
                "name": "takeout-small-keep.zip",
                "size": 18874368,
                "kind": "takeout_photos",
                "mixed": true,
                "can_choose": true,
                "includes_photos": true,
                "whole_zip_notes_kind": "keep"
              },
              {
                "id": "bad-kind",
                "name": "takeout-bad.zip",
                "kind": "takeout_photos",
                "mixed": true,
                "can_choose": true,
                "includes_photos": true,
                "whole_zip_notes_kind": "gemini"
              },
              {
                "id": "single-numbered-001",
                "name": "takeout-20261212T000000Z-001.zip",
                "kind": "takeout_photos",
                "mixed": true,
                "can_choose": true,
                "part": 1,
                "gap": false,
                "group_id": "g-single",
                "includes_photos": true,
                "whole_zip_notes_kind": "keep"
              },
              {
                "id": "split-part-2",
                "name": "takeout-20261212T000000Z-002.zip",
                "kind": "takeout_photos",
                "mixed": true,
                "can_choose": true,
                "part": 2,
                "gap": false,
                "group_id": "g-2",
                "includes_photos": true,
                "whole_zip_notes_kind": "keep"
              },
              {
                "id": "gap-part-1",
                "name": "takeout-20261212T000000Z-001.zip",
                "kind": "takeout_photos",
                "mixed": true,
                "can_choose": true,
                "part": 1,
                "gap": true,
                "group_id": "g-gap",
                "includes_photos": true,
                "whole_zip_notes_kind": "keep"
              },
              {
                "id": "part-zero",
                "name": "takeout-000.zip",
                "kind": "takeout_photos",
                "mixed": true,
                "can_choose": true,
                "part": 0,
                "gap": false,
                "includes_photos": true,
                "whole_zip_notes_kind": "keep"
              },
              {
                "id": "part-overflow",
                "name": "takeout-1000.zip",
                "kind": "takeout_photos",
                "mixed": true,
                "can_choose": true,
                "part": 1000,
                "gap": false,
                "includes_photos": true,
                "whole_zip_notes_kind": "keep"
              },
              {
                "id": "case-b-kb",
                "name": "takeout-kb.zip",
                "size": 22000000,
                "kind": "keep_blogger",
                "mixed": false,
                "can_choose": true,
                "includes_photos": true,
                "whole_zip_notes_kind": "keep_blogger"
              },
              {
                "id": "case-b-part-zero",
                "name": "takeout-kb-000.zip",
                "kind": "keep",
                "mixed": true,
                "can_choose": true,
                "part": 0,
                "gap": false,
                "includes_photos": true
              },
              {
                "id": "case-b-part-overflow",
                "name": "takeout-kb-1000.zip",
                "kind": "keep",
                "mixed": true,
                "can_choose": true,
                "part": 1000,
                "gap": false,
                "includes_photos": true
              }
            ]
          },
          "confirmation": {
            "id": "cfm-sm",
            "row_id": "dual-keep",
            "destination": "amber · pine",
            "scope": "whole_file_with_photos"
          }
        }
        """#.utf8)
        let decoded = try ImportDiscoveryState.decodeWireJSON(json)
        let rows = try #require(decoded.oneTime?.rows)
        #expect(rows.count == 10)
        #expect(rows[0].includesPhotos == true)
        #expect(rows[0].wholeZipNotesKind == .keep)
        #expect(rows[1].wholeZipNotesKind == nil)
        #expect(rows[2].wholeZipNotesKind == .keep)
        #expect(ImportDiscoveryLogic.effectivePhotosNotesKind(rows[2]) == .keep)
        #expect(ImportDiscoveryLogic.canRenderWholeFileConfirmation(
            row: rows[2],
            confirmation: ImportDiscoveryConfirmation(id: "c-001", rowId: rows[2].id, destination: "amber · pine", scope: .wholeFileWithPhotos)
        ))
        #expect(rows[3].wholeZipNotesKind == nil)
        #expect(rows[4].wholeZipNotesKind == nil)
        #expect(rows[5].wholeZipNotesKind == nil)
        #expect(rows[6].wholeZipNotesKind == nil)
        #expect(rows[7].includesPhotos == true)
        #expect(rows[7].wholeZipNotesKind == nil)
        #expect(!ImportDiscoveryLogic.rowCanChoose(rows[8]))
        #expect(ImportDiscoveryLogic.rowMixedCaveat(rows[8]) == nil)
        #expect(!ImportDiscoveryLogic.rowCanChoose(rows[9]))
        #expect(ImportDiscoveryLogic.rowMixedCaveat(rows[9]) == nil)
        #expect(decoded.confirmation?.scope == .wholeFileWithPhotos)

        let dualKeep = rows[0]
        let caseB = rows[7]
        var postAccepted = dualKeep
        postAccepted.wholeZipNotesKind = nil
        let plainKeep = ImportDiscoveryRow(id: "plain-keep", name: "keep.zip", kind: .keep, mixed: true, canChoose: true)
        let geminiPhotos = ImportDiscoveryRow(id: "gem-p", name: "gem.zip", kind: .gemini, mixed: true, canChoose: true, includesPhotos: true)

        // Fail-closed confirmation gating matrix.
        #expect(ImportDiscoveryLogic.canRenderWholeFileConfirmation(row: dualKeep, confirmation: decoded.confirmation))
        #expect(!ImportDiscoveryLogic.canRenderWholeFileConfirmation(
            row: dualKeep,
            confirmation: ImportDiscoveryConfirmation(id: "c1", rowId: dualKeep.id, destination: "amber · pine", scope: .wholeFile)
        ))
        #expect(!ImportDiscoveryLogic.canRenderWholeFileConfirmation(row: postAccepted, confirmation: decoded.confirmation))
        #expect(ImportDiscoveryLogic.canRenderWholeFileConfirmation(
            row: caseB,
            confirmation: ImportDiscoveryConfirmation(id: "c2", rowId: caseB.id, destination: "amber · pine", scope: .wholeFileWithPhotos)
        ))
        #expect(!ImportDiscoveryLogic.canRenderWholeFileConfirmation(
            row: caseB,
            confirmation: ImportDiscoveryConfirmation(id: "c3", rowId: caseB.id, destination: "amber · pine", scope: .wholeFile)
        ))
        #expect(!ImportDiscoveryLogic.canRenderWholeFileConfirmation(
            row: plainKeep,
            confirmation: ImportDiscoveryConfirmation(id: "c4", rowId: plainKeep.id, destination: "amber · pine", scope: .wholeFileWithPhotos)
        ))
        #expect(ImportDiscoveryLogic.canRenderWholeFileConfirmation(
            row: plainKeep,
            confirmation: ImportDiscoveryConfirmation(id: "c5", rowId: plainKeep.id, destination: "amber · pine", scope: .wholeFile)
        ))
        #expect(!ImportDiscoveryLogic.rowCanChoose(geminiPhotos))
        #expect(ImportDiscoveryLogic.rowMixedCaveat(geminiPhotos) == nil)
        var caseBGap = caseB
        caseBGap.part = 1
        caseBGap.gap = true
        #expect(ImportDiscoveryLogic.effectivePhotosNotesKind(caseBGap) == nil)
        #expect(!ImportDiscoveryLogic.rowCanChoose(caseBGap))
        #expect(ImportDiscoveryLogic.rowMixedCaveat(caseBGap) == nil)
        #expect(!ImportDiscoveryLogic.canRenderWholeFileConfirmation(
            row: geminiPhotos,
            confirmation: ImportDiscoveryConfirmation(id: "c6", rowId: geminiPhotos.id, destination: "amber · pine", scope: .wholeFileWithPhotos)
        ))
        #expect(!ImportDiscoveryLogic.canRenderWholeFileConfirmation(
            row: plainKeep,
            confirmation: ImportDiscoveryConfirmation(id: "c7", rowId: plainKeep.id, destination: "amber · pine", scope: .unknown)
        ))

        // Copy routing: dual-action, post-accepted_notes, and Case-B notes.
        #expect(ImportDiscoveryLogic.rowGuaranteeText(dualKeep) == nil)
        #expect(ImportDiscoveryLogic.rowReasonText(dualKeep) == MacStrings.macos_desktopimportpage_discovery_reasonphotoskeep())
        #expect(ImportDiscoveryLogic.rowMixedCaveat(dualKeep) == MacStrings.macos_desktopimportpage_discovery_mixedcaveatphotosdualkeep())
        #expect(ImportDiscoveryLogic.confirmationPrimaryButton(dualKeep) == MacStrings.macos_desktopimportpage_discovery_confirmbtnsendentire())
        #expect(!ImportDiscoveryLogic.confirmationBodyText(dualKeep).contains("  "))

        #expect(ImportDiscoveryLogic.rowGuaranteeText(postAccepted) == MacStrings.macos_desktopimportpage_takeoutphotos_discovery_guarantee())
        #expect(ImportDiscoveryLogic.rowReasonText(postAccepted) == MacStrings.macos_desktopimportpage_takeoutphotos_discovery_reasonphotos())
        #expect(ImportDiscoveryLogic.rowMixedCaveat(postAccepted) == MacStrings.macos_desktopimportpage_takeoutphotos_discovery_mixedcaveat())

        #expect(ImportDiscoveryLogic.rowMixedCaveat(caseB) == MacStrings.macos_desktopimportpage_discovery_mixedcaveatphotosnoteskeepblogger())
        #expect(ImportDiscoveryLogic.confirmationPrimaryButton(caseB) == MacStrings.macos_desktopimportpage_discovery_confirmbtnsendentire())
        #expect(!ImportDiscoveryLogic.explicitNotesActionTitle(.keep).isEmpty)
        #expect(!ImportDiscoveryLogic.explicitNotesA11yLabel(.keepBlogger, name: "takeout.zip").isEmpty)
    }

    // MARK: - Rendered visual proof snapshots (light + dark)

    enum DiscoveryScene: String, CaseIterable {
        case discoveryIdle = "discovery-idle"
        case discoveryFindingsConfirm = "discovery-findings-confirm"
        case discoverySmallMixedPhotos = "discovery-small-mixed-photos"
        case discoveryRepeatAndOtherB = "discovery-repeat-and-other-b"
        case discoveryEdgesSplitOversizePartial = "discovery-edges-split-oversize-partial"
        case discoveryRecoveryPaused = "discovery-recovery-paused"
    }

    private func outputDir() throws -> URL {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let dir = root.appendingPathComponent("snapshots/import-discovery")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func render<V: View>(_ view: V, size: CGSize, to name: String, dark: Bool) throws {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: try outputDir().appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
        #expect(png.count > 10_000, "\(name) rendered almost nothing")
    }

    private func discoveryFixture(_ scene: DiscoveryScene) -> ImportDiscoveryState {
        let sample = JournalMark.uiTestSample
        let markWords = "\(sample.words[0]) · \(sample.words[1])"
        switch scene {
        case .discoveryIdle:
            return ImportDiscoveryState(defaultLocation: "~/Downloads")
        case .discoveryFindingsConfirm:
            return ImportDiscoveryState(
                oneTime: ImportDiscoveryCheck(
                    id: "chk-1",
                    location: "~/Downloads",
                    phase: .complete,
                    lastSuccess: Int64(Date().timeIntervalSince1970) - 90,
                    canRepeat: true,
                    rows: [
                        ImportDiscoveryRow(
                            id: "row-keep",
                            name: "takeout-20261211T101500Z-001.zip",
                            size: 650_000_000,
                            modified: 1_765_400_000,
                            kind: .keep,
                            mixed: true,
                            canChoose: true
                        ),
                        ImportDiscoveryRow(
                            id: "row-chat",
                            name: "openai-export.zip",
                            size: 18_500_000,
                            modified: 1_765_350_000,
                            kind: .chat,
                            canChoose: true
                        ),
                    ]
                ),
                confirmation: ImportDiscoveryConfirmation(
                    id: "cfm-1",
                    rowId: "row-keep",
                    destination: markWords,
                    scope: .wholeFile
                ),
                defaultLocation: "~/Downloads"
            )
        case .discoveryRepeatAndOtherB:
            return ImportDiscoveryState(
                oneTime: ImportDiscoveryCheck(
                    id: "chk-b",
                    location: "~/Desktop/Backups",
                    phase: .complete,
                    lastSuccess: Int64(Date().timeIntervalSince1970) - 45,
                    canRepeat: true,
                    overlapsFolders: true,
                    rows: [
                        ImportDiscoveryRow(
                            id: "row-enex",
                            name: "archive-notes.enex",
                            size: 44_000_000,
                            modified: 1_765_300_000,
                            kind: .enex,
                            canChoose: true
                        )
                    ]
                ),
                repeatCheck: ImportDiscoveryCheck(
                    id: "rep-a",
                    location: "~/Downloads",
                    phase: .complete,
                    lastSuccess: Int64(Date().timeIntervalSince1970) - 600,
                    canRepeat: false,
                    rows: []
                ),
                defaultLocation: "~/Downloads"
            )
        case .discoveryEdgesSplitOversizePartial:
            return ImportDiscoveryState(
                oneTime: ImportDiscoveryCheck(
                    id: "chk-edge",
                    location: "~/Downloads",
                    phase: .partial,
                    lastSuccess: Int64(Date().timeIntervalSince1970) - 120,
                    skipped: 3,
                    reasons: ["cloud", "busy"],
                    canRepeat: true,
                    rows: [
                        ImportDiscoveryRow(
                            id: "sp-2",
                            name: "takeout-keep-002.zip",
                            size: 420_000_000,
                            modified: 1_765_400_000,
                            kind: .keep,
                            canChoose: true,
                            part: 2,
                            gap: true,
                            groupId: "split-1"
                        ),
                        ImportDiscoveryRow(
                            id: "big-enex",
                            name: "old-evernote-all.enex",
                            size: 2_684_354_560,
                            modified: 1_765_200_000,
                            kind: .enex,
                            oversize: true,
                            sizeLimit: 2_147_483_648,
                            canChoose: false
                        ),
                        ImportDiscoveryRow(
                            id: "aj-dir",
                            name: "AppleJournalEntries",
                            kind: .journalFolder,
                            canChoose: true,
                            groupId: "aj-pair"
                        ),
                        ImportDiscoveryRow(
                            id: "aj-zip",
                            name: "AppleJournalEntries.zip",
                            size: 310_000_000,
                            modified: 1_765_390_000,
                            kind: .journal,
                            canChoose: true,
                            groupId: "aj-pair"
                        ),
                    ]
                ),
                confirmation: ImportDiscoveryConfirmation(
                    id: "conf-aj-zip",
                    rowId: "aj-zip",
                    destination: "\(JournalMark.uiTestSample.words[0]) \u{00B7} \(JournalMark.uiTestSample.words[1])",
                    scope: .journalPackage
                ),
                defaultLocation: "~/Downloads"
            )
        case .discoveryRecoveryPaused:
            return ImportDiscoveryState(
                repeatCheck: ImportDiscoveryCheck(
                    id: "rep-paused",
                    location: "~/Downloads",
                    phase: .paused,
                    reasons: ["access"],
                    canRepeat: false,
                    rows: []
                ),
                issue: .failed,
                defaultLocation: "~/Downloads"
            )
        case .discoverySmallMixedPhotos:
            return ImportDiscoveryState(
                oneTime: ImportDiscoveryCheck(
                    id: "chk-small-mixed",
                    location: "~/Downloads",
                    phase: .complete,
                    lastSuccess: Int64(Date().timeIntervalSince1970) - 45,
                    canRepeat: false,
                    rows: [
                        ImportDiscoveryRow(
                            id: "dual-rest",
                            name: "takeout-20261212T101500Z-001.zip",
                            size: 18_874_368,
                            modified: 1_765_534_500,
                            kind: .takeoutPhotos,
                            mixed: true,
                            canChoose: true,
                            includesPhotos: true,
                            wholeZipNotesKind: .keepBlogger
                        ),
                        ImportDiscoveryRow(
                            id: "dual-confirm",
                            name: "takeout-20261212T102000Z-001.zip",
                            size: 14_680_064,
                            modified: 1_765_534_800,
                            kind: .takeoutPhotos,
                            mixed: true,
                            canChoose: true,
                            includesPhotos: true,
                            wholeZipNotesKind: .keep
                        ),
                    ]
                ),
                confirmation: ImportDiscoveryConfirmation(
                    id: "conf-small-mixed",
                    rowId: "dual-confirm",
                    destination: markWords,
                    scope: .wholeFileWithPhotos
                ),
                defaultLocation: "~/Downloads"
            )
        }
    }

    @Test(arguments: DiscoveryScene.allCases)
    func renderDiscoveryScenes(_ scene: DiscoveryScene) throws {
        let appState = AppState.forSnapshot()
        let source = ImportSource(
            engine: ImportEngine(
                directory: FileManager.default.temporaryDirectory.appendingPathComponent("disc-snap-\(UUID().uuidString)"),
                transport: ImportLiveTransport()
            ),
            facts: { ImportFacts() },
            serverURL: { nil },
            runsLoop: false
        )
        var snap = ImportSnapshot()
        snap.canOpenJournalImport = true
        snap.waiting = .waiting
        source.showForSnapshot(snap)
        appState.importSource = source

        let fixture = discoveryFixture(scene)
        let height: CGFloat = {
            switch scene {
            case .discoveryEdgesSplitOversizePartial: return 1580
            case .discoverySmallMixedPhotos: return 1320
            case .discoveryFindingsConfirm: return 1140
            case .discoveryRepeatAndOtherB: return 1020
            case .discoveryIdle, .discoveryRecoveryPaused: return 920
            }
        }()
        for dark in [false, true] {
            let page = DesktopImportPage(
                appState: appState,
                header: AnyView(Text(ImportCopy.title).font(DeckStyle.name(20))),
                openScreenshots: {},
                discoveryState: fixture,
                discoveryConfirmedMarkOverride: JournalMark.uiTestSample
            )
            .padding(20)
            .frame(width: 440, height: height, alignment: .topLeading)
            .background(DeckPaneGround())
            try render(
                page,
                size: CGSize(width: 440, height: height),
                to: scene.rawValue,
                dark: dark
            )
        }
    }

    @Test func renderHomeTileUnseenAndReviewPrecedence() throws {
        var idleSnap = ImportSnapshot()
        idleSnap.waiting = .waiting
        var reviewSnap = ImportSnapshot()
        reviewSnap.rows = [
            ImportRow(
                id: "rev-1",
                name: "apple-health-export.zip",
                kind: .readyToReview,
                retryable: false,
                savedAtJournal: true,
                importID: "20261211_120000"
            )
        ]

        for dark in [false, true] {
            let tilePair = HStack(spacing: 12) {
                ImportTile(snapshot: idleSnap, discoveryUnseen: 2, action: {})
                ImportTile(snapshot: reviewSnap, discoveryUnseen: 2, action: {})
            }
            .padding(20)
            .frame(width: 460, height: 160)
            .background(DeckPaneGround())
            try render(tilePair, size: CGSize(width: 460, height: 160), to: "home-tile-discovery-3a", dark: dark)
        }
    }
}
