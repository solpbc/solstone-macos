// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import Testing
import UpdateKit
@testable import solstone

@Suite("Desktop shell model")
struct DesktopShellModelTests {
    @Test func aConfirmedOfflineJournalCanKeepTheRangeButLocalAndPendingCannot() {
        var inputs = DeckInputs()
        inputs.paired = false
        let layout = deriveHomeDeckLayout(tiles: deriveDeck(inputs, sources: DeckSource.allCases))
        #expect(!layout.visibleTiles.contains { $0.source == .screenshots })
        #expect(deriveDeckTile(.screenshots, inputs).switchDisabled)
        #expect(deriveDeckTile(.screenshots, inputs).reason == MacStrings.macos_local_range())
        #expect(deriveDeckTile(.screenshots, inputs).subline == MacStrings.macos_local_connect())
        #expect(deriveDeckTile(.folders, inputs).subline == MacStrings.macos_local_connect())
        #expect(deriveDeckTile(.folders, inputs).reason == MacStrings.macos_local_range())
        #expect(!deriveDeckTile(.audio, inputs).switchDisabled)
        #expect(!deriveDeckTile(.screen, inputs).switchDisabled)
        inputs.screenshot = .running(folderLine: "Desktop")
        #expect(!deriveDeckTile(.screenshots, inputs).switchDisabled)
        inputs.screenshot = .notSetUp
        inputs.paired = true
        inputs.markConfirmed = false
        #expect(deriveDeckTile(.screenshots, inputs).switchDisabled)
        inputs.photos.action = .turnOnPhotos
        inputs.photos.reason = "turn on"
        #expect(deriveDeckTile(.photos, inputs).reason == MacPhotosCopy.unpairedReason)
        inputs.photos.action = .openPhotosSettings
        inputs.photos.reason = "recover access"
        #expect(deriveDeckTile(.photos, inputs).reason == "recover access")
        inputs.markConfirmed = true
        #expect(!deriveDeckTile(.screenshots, inputs).switchDisabled)
    }

    @Test func localCountMatchesMenuAndConfirmation() {
        var inputs = JournalPillInputs(hasJournal: false)
        #expect(deriveJournalPill(inputs) == .notPaired)
        #expect(inputs.confirmationWaiting == nil)
        inputs.pending = 1
        #expect(deriveJournalPill(inputs).text == "1 memory waiting")
        inputs.pending = 3
        inputs.waitingSources = [.audio, .import]
        let pill = deriveJournalPill(inputs)
        #expect(pill.text == "3 memories waiting")
        #expect(pill.waiting == 3)
        #expect(menuStatusLine(pill) == inputs.confirmationWaiting)
        inputs.waitingUnavailable = true
        #expect(deriveJournalPill(inputs).text == MacStrings.macos_local_unknown())
        #expect(inputs.confirmationWaiting == MacStrings.macos_local_unknown())
        inputs.waitingUnavailable = false
        inputs.hasJournal = true
        inputs.markHeld = true
        #expect(deriveJournalPill(inputs) == .confirmMark(waiting: 3))
        #expect(inputs.confirmationWaiting == pill.text)
        inputs.markHeld = false
        inputs.connection = .offline
        #expect(deriveJournalPill(inputs) == .offline(waiting: 3))
    }

    // MARK: tiles

    @Test func everySourceIsOnWhenItsSessionRuns() {
        var inputs = DeckInputs()
        inputs.terminalOn = true
        inputs.terminalState = .running
        inputs.obsidianState = .on
        inputs.obsidianVaultName = "field notes"
        inputs.screenshot = .running(folderLine: "Desktop")
        inputs.photos = MacPhotosSnapshot(
            state: .on, subline: MacPhotosCopy.tileSteady, reason: MacPhotosCopy.steadyCanWiden,
            action: .openPhotosInJournal, actionHint: nil, switchOn: true, lastCheckedAt: nil,
            runningForMacPause: true, pausedForMac: false, configuredForDeclaration: true, busy: false
        )
        inputs.folders = FoldersSnapshot(state: .on, subline: "Downloads")
        inputs.agentSessions = AgentSessionsStatus(
            terminalAvailable: true,
            claudeCode: AgentSessionSourceStatus(detected: true, enabled: true),
            codex: AgentSessionSourceStatus(detected: true, enabled: true)
        )
        inputs.browserState = .running(connected: ["Chrome", "Safari"])
        for tile in deriveDeck(inputs, sources: DeckSource.allCases) {
            #expect(tile.state == .on, "\(tile.source)")
        }
        #expect(deriveDeckTile(.obsidian, inputs).subline == "field notes")
    }

    @Test func aSwitchedOffSourceStaysOffThroughAPause() {
        var inputs = DeckInputs()
        inputs.ownerPaused = true
        inputs.microphoneOn = false
        inputs.screenOn = false
        inputs.browsersOn = false
        inputs.activityEnabled = false
        inputs.microphoneLive = .ownerPaused
        inputs.screenLive = .ownerPaused
        inputs.browserState = .paused
        for source in [DeckSource.audio, .screen, .browsers] {
            #expect(deriveDeckTile(source, inputs).state == .off, "\(source)")
        }
    }

    @Test func aSwitchedOnSourceIsPausedThroughAPause() {
        var inputs = DeckInputs()
        inputs.ownerPaused = true
        inputs.microphoneLive = .ownerPaused
        inputs.screenLive = .ownerPaused
        inputs.activityGoingIn = false
        inputs.browserState = .paused
        for source in [DeckSource.audio, .screen, .browsers] {
            #expect(deriveDeckTile(source, inputs).state == .paused, "\(source)")
        }
    }

    @Test func aPausedTileKeepsItsOwnSubLine() {
        var inputs = DeckInputs()
        inputs.ownerPaused = true
        inputs.microphoneLive = .ownerPaused
        inputs.screenLive = .ownerPaused
        inputs.activityGoingIn = false
        inputs.terminalOn = true
        inputs.terminalState = .paused
        inputs.browserState = .paused
        inputs.obsidianState = .paused
        inputs.obsidianVaultName = "field notes"
        let tiles = deriveDeck(inputs, sources: [.audio, .screen, .terminal, .browsers, .obsidian])
        for tile in tiles {
            #expect(tile.state == .paused, "\(tile.source)")
            #expect(!(tile.subline ?? "").contains("intake"), "\(tile.source)")
            #expect(!(tile.subline ?? "").contains("you paused this"), "\(tile.source)")
        }
        #expect(deriveDeckTile(.screen, inputs).subline == DeckCopy.screenWithActivity)
        #expect(deriveDeckTile(.audio, inputs).subline == DeckCopy.audioWithComputerSound)
        #expect(deriveDeckTile(.obsidian, inputs).subline == "field notes")
        inputs.systemAudioOn = false
        #expect(deriveDeckTile(.audio, inputs).subline == nil)
        inputs.activityEnabled = false
        #expect(deriveDeckTile(.screen, inputs).subline == nil)

        // Activity kept on through the pause says so, because it really is still going in.
        inputs.activityEnabled = true
        inputs.activityGoingIn = true
        #expect(deriveDeckTile(.screen, inputs).subline == DeckCopy.activityStillOn)
    }

    @Test func aPauseReachesOnlyARunningBrowserSource() {
        #expect(deckBrowserStatePausing(.running(connected: ["Chrome"]), ownerPaused: true) == .paused)
        #expect(deckBrowserStatePausing(.starting, ownerPaused: true) == .paused)
        #expect(deckBrowserStatePausing(.notPaired, ownerPaused: true) == .notPaired)
        #expect(deckBrowserStatePausing(.fault("x"), ownerPaused: true) == .fault("x"))
        #expect(deckBrowserStatePausing(.running(connected: []), ownerPaused: false) == .running(connected: []))

        var inputs = DeckInputs()
        inputs.ownerPaused = true
        inputs.browserState = deckBrowserStatePausing(.notPaired, ownerPaused: true)
        let tile = deriveDeckTile(.browsers, inputs)
        #expect(tile.state == .readyToSetUp)
        #expect(tile.reason == DeckCopy.browsersNeedJournal)
    }

    @Test func aNeverAskedMicrophoneTheOwnerSwitchedOffIsOff() {
        var inputs = DeckInputs()
        inputs.microphoneOn = false
        inputs.microphoneAccess = .notAsked
        #expect(deriveDeckTile(.audio, inputs).state == .off)
        inputs.microphoneOn = true
        let tile = deriveDeckTile(.audio, inputs)
        #expect(tile.state == .readyToSetUp)
        #expect(tile.subline == nil)
        #expect(tile.action == .askMicrophone)
    }

    @Test func aRestrictedMicrophoneOffersNoAction() {
        var inputs = DeckInputs()
        inputs.microphoneAccess = .restricted
        let tile = deriveDeckTile(.audio, inputs)
        #expect(tile.state == .needsAttention)
        #expect(tile.action == nil)
        inputs.microphoneAccess = .denied
        #expect(deriveDeckTile(.audio, inputs).action == .openMicrophoneSettings)
    }

    @Test func aCaptureErrorShowsOnEverySwitchedOnMediaTileWithTryAgain() {
        var inputs = DeckInputs()
        inputs.captureError = "the recorder stopped"
        for source in [DeckSource.audio, .screen] {
            let tile = deriveDeckTile(source, inputs)
            #expect(tile.state == .needsAttention)
            #expect(tile.reason == "the recorder stopped")
            #expect(tile.action == .tryAgain)
        }
        inputs.microphoneOn = false
        #expect(deriveDeckTile(.audio, inputs).state == .off)
        #expect(deriveDeckTile(.terminal, inputs).state == .off)
    }

    @Test func offNeverHidesAFaultStillRunningUnderTheTile() {
        var inputs = DeckInputs()
        inputs.screenOn = false
        inputs.activityEnabled = true
        inputs.activityGoingIn = false
        inputs.activityFailed = true
        let activityFault = deriveDeckTile(.screen, inputs)
        #expect(activityFault.state == .needsAttention)
        #expect(activityFault.action == .retryActivity)
        inputs.activityFailed = false
        inputs.privateWindowsNeedAttention = true
        inputs.privateWindowsLine = "can't check private windows"
        let privateFault = deriveDeckTile(.screen, inputs)
        #expect(privateFault.state == .needsAttention)
        #expect(privateFault.action == .openAccessibilitySettings)
        // When both screen and activity are off, private-window fault stays calm off.
        inputs.activityEnabled = false
        #expect(deriveDeckTile(.screen, inputs).state == .off)
        inputs.activityEnabled = true
        inputs.privateWindowsNeedAttention = false
        #expect(deriveDeckTile(.screen, inputs).state == .off)
    }

    @Test func screenSaysWhenActivityIsStillGoingIn() {
        var inputs = DeckInputs()
        inputs.screenOn = false
        inputs.activityGoingIn = true
        #expect(deriveDeckTile(.screen, inputs).subline == DeckCopy.activityStillOn)
        inputs.activityGoingIn = false
        #expect(deriveDeckTile(.screen, inputs).subline != DeckCopy.activityStillOn)

        inputs.screenOn = true
        inputs.screenLive = .protectedVideo
        inputs.activityGoingIn = true
        let held = deriveDeckTile(.screen, inputs)
        #expect(held.state == .paused)
        #expect(held.subline == DeckCopy.activityStillOn)
    }

    @Test func screenNamesActivityOnlyWhileActivityIsOn() {
        var inputs = DeckInputs()
        #expect(deriveDeckTile(.screen, inputs).subline == DeckCopy.screenWithActivity)
        inputs.activityEnabled = false
        #expect(deriveDeckTile(.screen, inputs).subline == nil)
    }

    @Test func audioUnderProtectedVideoIsPausedWithItsOwnReason() {
        var inputs = DeckInputs()
        inputs.microphoneLive = .protectedVideo
        let tile = deriveDeckTile(.audio, inputs)
        #expect(tile.state == .paused)
        #expect(tile.subline == DeckCopy.protectedVideo)
    }

    @Test func browsersStayOnWithNoBrowserConnected() {
        var inputs = DeckInputs()
        inputs.browserState = .running(connected: [])
        let none = deriveDeckTile(.browsers, inputs)
        #expect(none.state == .on)
        #expect(none.subline == nil)
        inputs.browserState = .running(connected: ["Chrome"])
        #expect(deriveDeckTile(.browsers, inputs).state == none.state)
    }

    @Test func browsersWaitToBeSetUpUntilOneHasConnected() {
        var inputs = DeckInputs()
        inputs.browserEverSetUp = false
        for waiting: DeckBrowserState in [.running(connected: []), .paused, .checking, .starting] {
            inputs.browserState = waiting
            #expect(deriveDeckTile(.browsers, inputs).state == .readyToSetUp)
        }
        inputs.browserState = .running(connected: ["Chrome"])
        #expect(deriveDeckTile(.browsers, inputs).state == .on)
        inputs.browsersOn = false
        #expect(deriveDeckTile(.browsers, inputs).state == .off)
    }

    @Test func runningTerminalIsNeverOff() {
        var inputs = DeckInputs()
        inputs.microphoneOn = false
        inputs.screenOn = false
        inputs.browsersOn = false
        inputs.activityEnabled = false
        inputs.terminalOn = true
        inputs.terminalState = .running
        let tiles = deriveDeck(inputs, sources: DeckSource.allCases)
        #expect(tiles.first { $0.source == .terminal }?.state == .on)
        #expect(!deckHasFault(tiles))
    }

    @Test func obsidianOffOffersTheVaultChoiceNotASilentToggle() {
        let tile = deriveDeckTile(.obsidian, DeckInputs())
        #expect(tile.state == .off)
        #expect(tile.switchOn == false)
        #expect(tile.action == .chooseVault)
    }

    @Test func aFaultRaisesTheIconAndNothingElseDoes() {
        var inputs = DeckInputs()
        #expect(!deckHasFault(deriveDeck(inputs)))
        inputs.terminalOn = true
        inputs.terminalState = .tmuxNotFound
        #expect(deckHasFault(deriveDeck(inputs, sources: DeckSource.allCases)))
    }

    @Test func spokenValueIsTheStateWordPlusAReasonOnly() {
        var inputs = DeckInputs()
        #expect(deriveDeckTile(.screen, inputs).accessibilityValue == "on")
        inputs.screenAccess = .denied
        #expect(deriveDeckTile(.screen, inputs).accessibilityValue == "needs attention. \(DeckCopy.screenDenied)")
    }

    // MARK: pill

    @Test func offlineStatusReadsTheSharedWords() {
        let pill = deriveJournalPill(JournalPillInputs(connection: .offline, pending: 12))
        #expect(pill.text == "offline · 12 waiting")
        #expect(statusConnectionValue(pill, connectionLine: "connected to your journal") == "not reaching your journal right now")
        #expect(statusConnectionValue(.connected, connectionLine: "connected to your journal") == "connected to your journal")
    }

    @Test func pillStatesThatAreNotCaughtUpNeverReadConnected() {
        let cases: [JournalPillInputs] = [
            JournalPillInputs(bundledService: true),
            JournalPillInputs(hasJournal: false),
            JournalPillInputs(markHeld: true),
            JournalPillInputs(syncPaused: true),
            JournalPillInputs(pairingRefused: true),
            JournalPillInputs(connection: .waiting),
            JournalPillInputs(connection: .offline),
            JournalPillInputs(connection: .blocked),
            JournalPillInputs(upload: .starting),
            JournalPillInputs(pending: 3, activelyTransferring: true),
            JournalPillInputs(syncingLingers: true),
            JournalPillInputs(pending: 3),
        ]
        for inputs in cases {
            let pill = deriveJournalPill(inputs)
            #expect(pill != .connected, "\(inputs)")
            #expect(!pill.isCaughtUp)
        }
        #expect(deriveJournalPill(JournalPillInputs()) == .connected)
    }

    @Test func pillReadsReachabilityTheWayTheIconDoes() {
        // The upload failed for a reason that is a drop of reachability: the icon keeps observing.
        let reachabilityDrop = classifyJournalConnection(
            isPairedIngestReady: true, presentedConnection: .connected,
            uploadStatus: .offline("x"), lastHealthReason: .uploadFailed
        )
        #expect(deckConnection(reachabilityDrop) == .reachable)
        // The journal answered and refused: offline.
        let refused = classifyJournalConnection(
            isPairedIngestReady: true, presentedConnection: .connected,
            uploadStatus: .offline("x"), lastHealthReason: .journalRefused(reasonCode: "x")
        )
        #expect(deriveJournalPill(JournalPillInputs(connection: deckConnection(refused))) == .offline(waiting: 0))
        // Presented connected, but this pairing is not admitted yet.
        let notReady = classifyJournalConnection(
            isPairedIngestReady: false, presentedConnection: .connected,
            uploadStatus: .synced, lastHealthReason: nil
        )
        #expect(deriveJournalPill(JournalPillInputs(connection: deckConnection(notReady))) != .connected)
        #expect(deckUploadPhase(.notSynced) == .starting)
    }

    @Test func aRefusedPairingSaysPairAgainNotOffline() {
        #expect(deriveJournalPill(JournalPillInputs(pairingRefused: true, connection: .offline, pending: 2)) == .pairAgain(waiting: 2))
    }

    @Test func pillCountsWhatIsWaiting() {
        #expect(deriveJournalPill(JournalPillInputs(connection: .offline, pending: 12)) == .offline(waiting: 12))
        #expect(deriveJournalPill(JournalPillInputs(pending: 4, activelyTransferring: true)) == .syncing(4))
        #expect(deriveJournalPill(JournalPillInputs(syncingLingers: true)) == .syncing(0))
        #expect(deriveJournalPill(JournalPillInputs(upload: .sending, pending: 4)) == .waiting(4))
    }

    @Test func aFinishedPassWithSegmentsLeftReadsWaitingNotSyncing() {
        #expect(deriveJournalPill(JournalPillInputs(pending: 3)) == .waiting(3))
        #expect(JournalPill.waiting(3).waiting == 3)
        #expect(!JournalPill.waiting(3).isCaughtUp)
        #expect(!JournalPill.waiting(3).shouldPulse)
        #expect(JournalPill.syncing(3).shouldPulse)
        #expect(JournalPill.syncing(0).shouldPulse)
    }

    @Test func somethingHeldForTheOwnerNeverReadsCaughtUp() {
        #expect(deriveJournalPill(JournalPillInputs(held: .importsNeedYou)) == .connectedHeld(.importsNeedYou))
        #expect(deriveJournalPill(JournalPillInputs()) == .connected)
        #expect(!JournalPill.connectedHeld(.importsNeedYou).isCaughtUp)
        #expect(JournalPill.connectedHeld(.importsNeedYou).axToken != JournalPill.connected.axToken)
        // Every earlier state wins over held.
        #expect(deriveJournalPill(JournalPillInputs(markHeld: true, held: .importsNeedYou)) == .confirmMark(waiting: 0))
        #expect(deriveJournalPill(JournalPillInputs(syncPaused: true, held: .importsNeedYou)) == .syncPaused(waiting: 0))
        #expect(deriveJournalPill(JournalPillInputs(pairingRefused: true, held: .importsNeedYou)) == .pairAgain(waiting: 0))
        #expect(deriveJournalPill(JournalPillInputs(connection: .offline, held: .importsNeedYou)) == .offline(waiting: 0))
        #expect(deriveJournalPill(JournalPillInputs(connection: .waiting, held: .importsNeedYou)) == .connecting)
        #expect(deriveJournalPill(JournalPillInputs(pending: 2, held: .importsNeedYou)) == .waiting(2))
        #expect(deriveJournalPill(JournalPillInputs(syncingLingers: true, held: .importsNeedYou)) == .syncing(0))
    }

    @Test func everyPillTokenIsInTheAXContract() throws {
        let pills: [JournalPill] = [
            .needsNewLink, .notPaired, .confirmMark(waiting: 1), .syncPaused(waiting: 1), .pairAgain(waiting: 1),
            .offline(waiting: 1), .blocked(waiting: 1), .cantCheckWaiting,
            .connecting, .syncing(1), .syncing(0), .waiting(1), .readyToReview(1), .connected,
            .connectedHeld(.importsNeedYou),
        ]
        let listed = try #require(AXContract.vocabularies["JournalPill"])
        for pill in pills { #expect(listed.contains(pill.axToken), "\(pill.axToken)") }

        let blockedLead = DesktopStatusLeadPresentation.resolve(.blocked(waiting: 2))
        #expect(blockedLead.showsCount)
        #expect(blockedLead.count == 2)

        let tileListed = try #require(AXContract.vocabularies["ImportTileState"])
        for state in ImportTileState.allCases {
            #expect(tileListed.contains(state.axToken), "\(state.axToken)")
        }
    }

    @Test func removeWaitsOnlyWhileAPassRuns() {
        #expect(unwrittenRemoveBlocked(status: .syncing(checked: 0, total: 1), syncPaused: false))
        #expect(unwrittenRemoveBlocked(status: .uploading(segment: "s"), syncPaused: false))
        #expect(unwrittenRemoveBlocked(status: .retrying(segment: "s", attempts: 1), syncPaused: false))
        for status: UploadCoordinator.Status in [.synced, .offline("x"), .blocked("x"), .awaitingTunnel, .notSynced] {
            #expect(!unwrittenRemoveBlocked(status: status, syncPaused: false))
        }
        #expect(!unwrittenRemoveBlocked(status: .uploading(segment: "s"), syncPaused: true))
    }

    @Test func aDeclinedSegmentIsNamedByItsStart() throws {
        let utc = try #require(TimeZone(identifier: "UTC"))
        let name = unwrittenSegmentName(UnwrittenSegment(day: "20261111", segment: "143000_300"), timeZone: utc)
        #expect(name.contains("2026"))
        #expect(name == name.lowercased())
        #expect(unwrittenSegmentName(UnwrittenSegment(day: "bad", segment: "143000_300")) == "143000_300")
    }

    // MARK: small pieces

    @Test func greetingBands() {
        #expect(deckGreeting(forHour: 5) == deckGreeting(forHour: 11))
        #expect(deckGreeting(forHour: 12) == deckGreeting(forHour: 16))
        #expect(deckGreeting(forHour: 4) == deckGreeting(forHour: 17))
        #expect(Set([deckGreeting(forHour: 9), deckGreeting(forHour: 14), deckGreeting(forHour: 20)]).count == 3)

        for loc in ["en-US", "de"] {
            #expect(deckGreetingBand(forHour: 4, language: loc) == .evening)
            #expect(deckGreetingBand(forHour: 5, language: loc) == .morning)
            #expect(deckGreetingBand(forHour: 11, language: loc) == .morning)
            #expect(deckGreetingBand(forHour: 12, language: loc) == .afternoon)
            #expect(deckGreetingBand(forHour: 14, language: loc) == .afternoon)
            #expect(deckGreetingBand(forHour: 15, language: loc) == .afternoon)
            #expect(deckGreetingBand(forHour: 16, language: loc) == .afternoon)
            #expect(deckGreetingBand(forHour: 17, language: loc) == .evening)
            #expect(deckGreetingBand(forHour: 18, language: loc) == .evening)
            #expect(deckGreetingBand(forHour: 23, language: loc) == .evening)
        }
        for loc in ["vi", "vi-VN", "vi_VN"] {
            #expect(deckGreetingBand(forHour: 4, language: loc) == .evening)
            #expect(deckGreetingBand(forHour: 5, language: loc) == .morning)
            #expect(deckGreetingBand(forHour: 11, language: loc) == .morning)
            #expect(deckGreetingBand(forHour: 12, language: loc) == .afternoon)
            #expect(deckGreetingBand(forHour: 16, language: loc) == .afternoon)
            #expect(deckGreetingBand(forHour: 17, language: loc) == .afternoon)
            #expect(deckGreetingBand(forHour: 18, language: loc) == .evening)
            #expect(deckGreetingBand(forHour: 23, language: loc) == .evening)
        }
        for loc in ["id", "id-ID", "in-ID", "id_ID"] {
            #expect(deckGreetingBand(forHour: 4, language: loc) == .evening)
            #expect(deckGreetingBand(forHour: 5, language: loc) == .morning)
            #expect(deckGreetingBand(forHour: 11, language: loc) == .morning)
            #expect(deckGreetingBand(forHour: 12, language: loc) == .afternoon)
            #expect(deckGreetingBand(forHour: 14, language: loc) == .afternoon)
            #expect(deckGreetingBand(forHour: 15, language: loc) == .lateAfternoon)
            #expect(deckGreetingBand(forHour: 16, language: loc) == .lateAfternoon)
            #expect(deckGreetingBand(forHour: 17, language: loc) == .lateAfternoon)
            #expect(deckGreetingBand(forHour: 18, language: loc) == .evening)
            #expect(deckGreetingBand(forHour: 23, language: loc) == .evening)
        }
    }

    @Test func unwrittenDeleteDistinguishesFromImportRemove() throws {
        #expect(UnwrittenCopy.delete == MacStrings.macos_desktopstatuspane_delete())
        #expect(ImportCopy.remove == MacStrings.macos_desktopimportpage_remove())
        #expect(UnwrittenCopy.delete != ImportCopy.remove)
        #expect(UnwrittenCopy.deleteItemA11y("x") == MacStrings.macos_accessibility_deleteitem("x"))
        #expect(ImportCopy.removeItemA11y("x") == MacStrings.macos_accessibility_removeitem("x"))
        #expect(UnwrittenCopy.deleteItemA11y("x") != ImportCopy.removeItemA11y("x"))
        #expect(UnwrittenCopy.confirmTitle("x") != ImportCopy.removeTitle("x"))
        #expect(UnwrittenCopy.confirmMessage != ImportCopy.plainRemove)

        let idStringsURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/solstone/Localization/id.lproj/Mac.strings")
        let table = try #require(NSDictionary(contentsOf: idStringsURL) as? [String: String])
        func key(_ id: String) -> String { "m" + id.utf8.map { String(format: "%02x", $0) }.joined() }
        let afternoon = try #require(table[key("macos.desktopshellmodel.goodafternoon")])
        let lateAfternoon = try #require(table[key("macos.desktopshellmodel.goodlateafternoon")])
        #expect(!afternoon.isEmpty && !lateAfternoon.isEmpty && afternoon != lateAfternoon)
        let deleteAction = try #require(table[key("macos.desktopstatuspane.delete")])
        let importRemove = try #require(table[key("macos.desktopimportpage.remove")])
        #expect(!deleteAction.isEmpty && !importRemove.isEmpty && deleteAction != importRemove)
        let deleteA11y = try #require(table[key("macos.accessibility.deleteitem")])
        let removeA11y = try #require(table[key("macos.accessibility.removeitem")])
        #expect(!deleteA11y.isEmpty && !removeA11y.isEmpty && deleteA11y != removeA11y)
    }

    @Test func widthsPickTheLayoutAndTheDeckNeverReflowsWithThePane() {
        #expect(ShellLayout(width: 1400) == .full)
        #expect(ShellLayout(width: ShellLayout.fullMinimum) == .full)
        #expect(ShellLayout(width: ShellLayout.fullMinimum - 1) == .narrow)
        #expect(ShellLayout(width: ShellLayout.narrowMinimum) == .narrow)
        #expect(ShellLayout(width: ShellLayout.narrowMinimum - 1) == .phone)
        #expect(ShellLayout.full.deckColumns == 3)
        #expect(ShellLayout.narrow.deckColumns == 2)
    }

    @Test func menuStatusLineAddsTheLeadOnlyWhenCaughtUp() {
        #expect(menuStatusLine(.connected) != JournalPill.connected.text)
        #expect(menuStatusLine(.connected).hasPrefix(JournalPill.connected.text))
        // Nothing delivered yet, or something held back: connected, never caught up.
        #expect(menuStatusLine(.connected, caughtUpUnknown: true) == JournalPill.connected.text)
        #expect(menuStatusLine(.waiting(3), caughtUpUnknown: true) == menuStatusLine(.waiting(3)))
        #expect(menuStatusLine(.offline(waiting: 12)) == JournalPill.offline(waiting: 12).text)
    }

    @Test func menuStatusLineSaysConnectedBeforeAWaitingCountAndNeverCaughtUpWhenHeld() {
        #expect(menuStatusLine(.waiting(3)).hasSuffix(JournalPill.waiting(3).text))
        #expect(menuStatusLine(.waiting(3)) != JournalPill.waiting(3).text)
        #expect(menuStatusLine(.waiting(3)).hasPrefix(JournalPill.connected.text))
        #expect(menuStatusLine(.connectedHeld(.importsNeedYou)) != menuStatusLine(.connected))
        #expect(!menuStatusLine(.syncing(0)).isEmpty)
        #expect(menuStatusLine(.syncing(0)) != menuStatusLine(.connected))
    }

    @Test func statusRowsCarryTheTotalAloneOrNothingYetAcross() throws {
        let now = try #require(SourceTotals.parseInstant("2026-11-10T15:00:00Z"))
        let row = try #require(sourceTotalColumns(view(audioSeconds: 7200, audioLast: "2026-11-10T12:00:00Z"), source: .audio, now: now, calendar: utc))
        #expect(!row.soFar.contains("since"))
        #expect(row.lastTakenIn != nil)
        let empty = try #require(sourceTotalColumns(view(), source: .audio, now: now, calendar: utc))
        #expect(empty.lastTakenIn == nil)
        #expect(sourceTotalColumns(nil, source: .audio, now: now) == nil)
    }

    @Test func timeLeftRoundsUpAndIndefiniteDiffers() throws {
        #expect(pausedTimeLeftLine(isPaused: false, remaining: 300) == nil)
        let fourteen = try #require(pausedTimeLeftLine(isPaused: true, remaining: 13 * 60 + 5))
        #expect(fourteen.contains("14"))
        let lastMinute = try #require(pausedTimeLeftLine(isPaused: true, remaining: 30))
        #expect(!lastMinute.contains("0"))
        let indefinite = try #require(pausedTimeLeftLine(isPaused: true, remaining: nil))
        #expect(indefinite != fourteen)
        #expect(indefinite.allSatisfy { !$0.isNumber })
    }

    // MARK: totals

    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }

    private func view(audioSeconds: Int = 0, audioLast: String? = nil, started: String = "2026-03-03") -> SourceTotals.View {
        SourceTotals.View(
            audioSeconds: audioSeconds, audioRemainderMs: 0, audioLast: audioLast, audioSegments: [], audioStarted: started,
            screenSeconds: 0, screenRemainderMs: 0, screenLast: nil, screenSegments: [], screenStarted: started,
            terminalSeconds: 0, terminalLast: nil, terminalCarried: false, terminalStarted: started,
            browsersTotal: 1, browsersLast: nil, browsersTabs: [:], browsersStarted: started,
            obsidianTotal: 0, obsidianLast: nil, obsidianNotes: [], obsidianBaseline: true, obsidianStarted: started
        )
    }

    @Test func anUnreadableRecordHidesBothRows() {
        #expect(sourceTotalFacts(nil, source: .audio, now: Date(), calendar: utc) == nil)
    }

    @Test func nothingTakenInReadsNothingYetWithNoLastRow() throws {
        let facts = try #require(sourceTotalFacts(view(), source: .audio, now: Date(), calendar: utc))
        #expect(facts.lastTakenIn == nil)
        #expect(facts.soFar.allSatisfy { !$0.isNumber })
    }

    @Test func totalsCarryTheirStartAndLastTime() throws {
        let now = try #require(SourceTotals.parseInstant("2026-11-10T15:00:00Z"))
        let facts = try #require(sourceTotalFacts(
            view(audioSeconds: 2618 * 3600 + 5, audioLast: "2026-11-10T12:00:00Z"),
            source: .audio, now: now, calendar: utc
        ))
        #expect(facts.soFar.contains("2,618"))
        #expect(facts.soFar.contains("3"))
        #expect(facts.lastTakenIn?.contains("3") == true)
        #expect(totalWords(1, unit: .pages) != totalWords(2, unit: .pages).replacingOccurrences(of: "2", with: "1"))
        #expect(totalWords(40 * 60, unit: .seconds).contains("40"))
    }

    @Test func aStartFromAnotherYearCarriesItsYear() throws {
        let now = try #require(SourceTotals.parseInstant("2026-11-10T15:00:00Z"))
        let facts = try #require(sourceTotalFacts(view(audioSeconds: 7200, started: "2025-03-03"), source: .audio, now: now, calendar: utc))
        #expect(facts.soFar.contains("2025"))
    }

    // MARK: menu rows

    private func menu(_ tiles: [DeckTile], pill: JournalPill = .connected, paused: String? = nil,
                      canPause: Bool = true, canResume: Bool = false, hasJournal: Bool = true, canOpen: Bool = true,
                      update: DurableUpdateStatus = .upToDate) -> [ShellMenuRow] {
        shellMenuRows(tiles: tiles, pill: pill, pausedLine: paused, canPause: canPause, canResume: canResume,
                      hasJournal: hasJournal, canOpenJournal: canOpen, update: update)
    }

    @Test func menuOffersAJournalUnderWhatIsWaitingForOne() {
        let rows = shellMenuRows(
            tiles: [], pill: .localWaiting(12), pausedLine: nil, canPause: true, canResume: false,
            hasJournal: false, canOpenJournal: false, offersJournal: true
        )
        #expect(Array(rows.prefix(3)) == [.status("12 memories waiting"), .createJournal, .pause])
        #expect(!menu([]).contains(.createJournal))
    }

    @Test func menuLeadsWithEachSourceThatNeedsAttentionAndNamesNoOther() {
        var inputs = DeckInputs()
        inputs.screenAccess = .denied
        inputs.terminalOn = true
        inputs.terminalState = .tmuxNotFound
        let rows = menu(deriveDeck(inputs, sources: DeckSource.allCases))
        #expect(Array(rows.prefix(2)) == [.attention(.screen), .attention(.terminal)])
        #expect(rows.filter { if case .attention = $0 { return true } else { return false } }.count == 2)
        #expect(rows[2] == .status(menuStatusLine(.connected)))
        #expect(rows.contains(.pause))
        #expect(!rows.contains(.resume))
    }

    @Test func menuWithNothingWrongHasNoAttentionRows() {
        let rows = menu(deriveDeck(DeckInputs()))
        #expect(rows.first == .status(menuStatusLine(.connected)))
        #expect(rows.map(\.title) == [menuStatusLine(.connected), "pause", "", "open settings", "open journal", "", "about solstone", ShellMenuRow.checkForUpdates.title, "", "quit solstone"])
    }

    @Test func aStagedUpdateIsNamedUnderTheFaultsAndTakesTheCheckRowsPlace() {
        var inputs = DeckInputs()
        inputs.screenAccess = .denied
        let rows = menu(deriveDeck(inputs, sources: DeckSource.allCases), update: .staged(version: "2.0.70", releaseNotes: nil))
        #expect(Array(rows.prefix(3)) == [.attention(.screen), .update(.ready), .status(menuStatusLine(.connected))])
        #expect(!rows.contains(.checkForUpdates))
    }

    @Test func withNoUpdateWaitingTheCheckRowSitsUnderAbout() throws {
        for status in [DurableUpdateStatus.upToDate, .idle] {
            let rows = menu(deriveDeck(DeckInputs()), update: status)
            let about = try #require(rows.firstIndex(of: .about))
            #expect(rows[about + 1] == .checkForUpdates)
            #expect(!rows.contains { if case .update = $0 { return true } else { return false } })
        }
    }

    @Test func eachUpdateStateTheIconBadgesHasWordsInTheMenu() {
        let statuses: [DurableUpdateStatus] = [
            .deferred(version: "2.0.70"), .staged(version: "2.0.70", releaseNotes: nil),
            .failedWithAvailable(version: "2.0.70"), .available(version: "2.0.70", releaseNotes: nil),
            .failed, .upToDate, .idle,
        ]
        for status in statuses {
            // The icon's dot and the updates row's badge come from this one reason; the menu must name it too.
            let badged = updateAttentionReason(for: status) != nil
            #expect((ShellMenuUpdateNotice(status) != nil) == badged)
            #expect((updatesSidebarBadge(for: status) == .attention) == badged)
        }
        #expect(ShellMenuUpdateNotice(.available(version: "2.0.70", releaseNotes: nil)) == .available)
        #expect(ShellMenuUpdateNotice(.deferred(version: "2.0.70")) == .available)
        #expect(ShellMenuUpdateNotice(.failed) == .checkFailed)
    }

    @Test func pausedMenuShowsTheTimeLeftAndResumeInPlaceOfPause() throws {
        let line = try #require(pausedTimeLeftLine(isPaused: true, remaining: 14 * 60))
        let rows = menu(deriveDeck(DeckInputs()), paused: line, canPause: false, canResume: true)
        #expect(rows.first == .status(line))
        #expect(rows.contains(.resume))
        #expect(!rows.contains(.pause))
    }

    @Test func offlineMenuShowsThePillWordsAndAnUnreachableJournalIsDisabled() {
        let pill = JournalPill.offline(waiting: 12)
        let rows = menu(deriveDeck(DeckInputs()), pill: pill, canOpen: false)
        #expect(rows.first == .status(pill.text))
        #expect(rows.contains(.openJournal(enabled: false)))
    }

    @Test func unpairedMenuHasNoOpenJournal() {
        let rows = menu(deriveDeck(DeckInputs()), pill: .notPaired, hasJournal: false)
        #expect(!rows.contains { if case .openJournal = $0 { return true } else { return false } })
        #expect(rows.first == .status(JournalPill.notPaired.text))
    }

    @Test func statusRowPutsNothingYetUnderSoFarAndAlwaysExists() throws {
        let now = try #require(SourceTotals.parseInstant("2026-11-10T15:00:00Z"))
        let missing = statusSourceRow(nil, source: .terminal, now: now, calendar: utc)
        #expect(missing.lastTakenIn == nil)
        #expect(missing.soFar == statusSourceRow(view(), source: .audio, now: now, calendar: utc).soFar)
        let counted = statusSourceRow(view(audioSeconds: 7200, audioLast: "2026-11-10T14:56:00Z"), source: .audio, now: now, calendar: utc)
        #expect(counted.lastTakenIn != nil)
        #expect(counted.soFar != missing.soFar)
    }

    // MARK: import tile, review pill, and import totals

    @Test func importTileWorstSignalWinsAndPreservesCalmIdle() {
        var s = ImportSnapshot()
        let idle = deriveImportTile(s)
        #expect(idle.state == .idle)
        #expect(idle.subline == "files")
        #expect(idle.accessibilityValue == "files")

        // Waiting while paired & online vs offline/unpaired
        s.waiting = .waiting
        s.rows = [ImportRow(id: "w1", name: "a.pdf", kind: .waiting, retryable: false, savedAtJournal: false)]
        let waitingOnline = deriveImportTile(s)
        #expect(waitingOnline.state == .waiting)
        #expect(waitingOnline.subline == "1 waiting")
        #expect(waitingOnline.accessibilityValue == "waiting. 1 waiting.")

        s.offline = true
        #expect(deriveImportTile(s).subline == "waiting for your journal")
        s.offline = false
        s.waiting = .unpaired
        #expect(deriveImportTile(s).subline == "waiting for your journal")
        s.waiting = .waiting

        // Sending outranks waiting
        s.rows.append(ImportRow(id: "s1", name: "notes.txt", kind: .sending, retryable: false, savedAtJournal: false))
        let sendingOne = deriveImportTile(s)
        #expect(sendingOne.state == .sending)
        #expect(sendingOne.subline == "notes.txt")

        s.rows.append(ImportRow(id: "s2", name: "photo.jpg", kind: .sending, retryable: false, savedAtJournal: false))
        #expect(deriveImportTile(s).subline == "2 files")

        // Ready to review outranks sending & waiting
        s.rows.append(ImportRow(id: "r1", name: "export.zip", kind: .readyToReview, retryable: false, savedAtJournal: true, importID: "20261122_140000"))
        let reviewOne = deriveImportTile(s)
        #expect(reviewOne.state == .readyToReview)
        #expect(reviewOne.subline == "export.zip")
        #expect(reviewOne.accessibilityValue == "ready to review. export.zip.")

        s.rows.append(ImportRow(id: "r2", name: "archive.zip", kind: .reviewExpired, retryable: true, savedAtJournal: false, importID: "20261122_140100", reviewExpired: true))
        #expect(deriveImportTile(s).subline == "2 ready in your journal")

        // Needs attention outranks ready to review
        s.rows.append(ImportRow(id: "f1", name: "broken.bin", kind: .refused("not supported"), retryable: false, savedAtJournal: false))
        let faultOne = deriveImportTile(s)
        #expect(faultOne.state == .needsAttention)
        #expect(faultOne.subline == "broken.bin")

        s.rows.append(ImportRow(id: "f2", name: "lost.jpg", kind: .missingCopy, retryable: false, savedAtJournal: false))
        #expect(deriveImportTile(s).subline == "2 items")

        // Unreadable store always needs attention
        var unreadable = ImportSnapshot()
        unreadable.storeUnreadable = true
        #expect(deriveImportTile(unreadable).state == .needsAttention)
    }

    @Test func importTileShowsResumableProgressCheckingAndPausedWithWorstSignalPriority() {
        let fourGiB: Int64 = 4 * 1024 * 1024 * 1024
        let onePointTwoGiB: Int64 = 1_288_490_188

        // Active resumable sending (single file) -> "sending" + "1.2 GB of 4.0 GB"
        var s = ImportSnapshot()
        s.waiting = .sending
        s.rows = [
            ImportRow(
                id: "big-1",
                name: "takeout-2026.zip",
                kind: .sending,
                retryable: false,
                savedAtJournal: false,
                byteSize: fourGiB,
                progress: ImportResumableProgress(bytesSent: onePointTwoGiB, bytesTotal: fourGiB, phase: .sending)
            ),
        ]
        let activeSingle = deriveImportTile(s)
        #expect(activeSingle.state == .sending)
        #expect(activeSingle.displayedWord == "sending")
        #expect(activeSingle.subline == "1.2 GB of 4.0 GB")
        #expect(activeSingle.accessibilityValue == "sending. 1.2 GB of 4.0 GB.")

        // Active resumable sending with 2 more waiting -> "1.2 GB of 4.0 GB · 2 more waiting"
        s.rows.append(ImportRow(id: "w-1", name: "a.pdf", kind: .waiting, retryable: false, savedAtJournal: false))
        s.rows.append(ImportRow(id: "w-2", name: "b.pdf", kind: .waiting, retryable: false, savedAtJournal: false))
        let activeQueued = deriveImportTile(s)
        #expect(activeQueued.state == .sending)
        #expect(activeQueued.subline == "1.2 GB of 4.0 GB · 2 more waiting")

        // Checking phase at commit -> displayedWord "checking file" while state stays .sending
        s.rows = [
            ImportRow(
                id: "big-1",
                name: "takeout-2026.zip",
                kind: .sending,
                retryable: false,
                savedAtJournal: false,
                byteSize: fourGiB,
                progress: ImportResumableProgress(bytesSent: fourGiB, bytesTotal: fourGiB, phase: .checking)
            ),
        ]
        let checking = deriveImportTile(s)
        #expect(checking.state == .sending)
        #expect(checking.displayedWord == "checking file")
        #expect(checking.subline == "takeout-2026.zip")
        #expect(checking.accessibilityValue == "checking file. takeout-2026.zip.")

        // Paused mid-transfer (non-fault) outranks plain waiting, loses to sending / review / fault
        s.waiting = .waiting
        s.offline = true
        s.rows = [
            ImportRow(
                id: "big-1",
                name: "takeout-2026.zip",
                kind: .paused,
                retryable: false,
                savedAtJournal: false,
                byteSize: fourGiB,
                progress: ImportResumableProgress(bytesSent: onePointTwoGiB, bytesTotal: fourGiB, phase: .paused)
            ),
            ImportRow(id: "w-1", name: "a.pdf", kind: .waiting, retryable: false, savedAtJournal: false),
        ]
        let paused = deriveImportTile(s)
        #expect(paused.state == .paused)
        #expect(paused.state.axToken == "paused")
        #expect(paused.displayedWord == "paused")
        #expect(paused.subline == "1.2 GB of 4.0 GB · 1 more waiting")

        // Actionable fault detail mapping for 507 / 422 / 404
        let spaceRow = ImportRow(
            id: "e1", name: "big.zip", kind: .refused("server msg"), retryable: true,
            savedAtJournal: false, reasonCode: "insufficient_journal_space", byteSize: fourGiB
        )
        #expect(ImportCopy.faultDetail(for: spaceRow, serverSentence: "server msg")
            == "not enough space where your journal lives for this 4.0 GB file. free up space there or cancel unfinished imports, then try again.")
        let corruptRow = ImportRow(
            id: "e2", name: "big.zip", kind: .refused("server msg"), retryable: true,
            savedAtJournal: false, reasonCode: "whole_file_checksum_mismatch", byteSize: fourGiB
        )
        #expect(ImportCopy.faultDetail(for: corruptRow, serverSentence: "server msg")
            == "the file didn't arrive intact. try sending it again.")
        let goneRow = ImportRow(
            id: "e3", name: "big.zip", kind: .refused("server msg"), retryable: true,
            savedAtJournal: false, reasonCode: "upload_not_found", byteSize: fourGiB
        )
        #expect(ImportCopy.faultDetail(for: goneRow, serverSentence: "server msg")
            == "this unfinished import is no longer waiting in your journal. try again to start over.")

        // Paused detail routes formatted progress through the single paused-detail catalog entry
        let progress = ImportResumableProgress(bytesSent: onePointTwoGiB, bytesTotal: fourGiB, phase: .paused)
        #expect(ImportCopy.pausedDetail(progress: progress)
            == MacStrings.macos_desktopimportpage_pauseddetail("1.2 GB", "4.0 GB"))
    }

    @Test func deckKeyboardNavigationIncludesImportTile() {
        let order: [DeckTileFocus] = DeckSource.allCases.map { .source($0) } + [.importTile]
        #expect(moveDeckTileFocus(from: .source(.screenshots), direction: .right, order: order, columns: 3) == .source(.photos))
        #expect(moveDeckTileFocus(from: .source(.photos), direction: .right, order: order, columns: 3) == .source(.folders))
        #expect(moveDeckTileFocus(from: .source(.folders), direction: .right, order: order, columns: 3) == .source(.claudeCode))
        #expect(moveDeckTileFocus(from: .source(.claudeCode), direction: .right, order: order, columns: 3) == .source(.codex))
        #expect(moveDeckTileFocus(from: .source(.codex), direction: .right, order: order, columns: 3) == .importTile)
        #expect(moveDeckTileFocus(from: .importTile, direction: .left, order: order, columns: 3) == .source(.codex))
        #expect(moveDeckTileFocus(from: .importTile, direction: .up, order: order, columns: 3) == .source(.folders))
        #expect(moveDeckTileFocus(from: .source(.folders), direction: .down, order: order, columns: 3) == .importTile)
        #expect(moveDeckTileFocus(from: .importTile, direction: .up, order: order, columns: 2) == .source(.claudeCode))
        #expect(moveDeckTileFocus(from: .importTile, direction: .right, order: order, columns: 3) == .importTile)
    }

    @Test func readyToReviewPillAndMenuRollupHonorFaultBoundary() {
        let reviewPill = deriveJournalPill(JournalPillInputs(readyToReview: 2))
        #expect(reviewPill == .readyToReview(2))
        #expect(reviewPill.text == "2 ready to review")
        #expect(reviewPill.waiting == 0)
        #expect(!reviewPill.isCaughtUp)
        #expect(menuStatusLine(reviewPill) == "connected · 2 ready to review")

        // Real faults & earlier states beat readyToReview
        #expect(deriveJournalPill(JournalPillInputs(held: .importsNeedYou, readyToReview: 2)) == .connectedHeld(.importsNeedYou))
        #expect(deriveJournalPill(JournalPillInputs(pending: 1, readyToReview: 2)) == .waiting(1))
        #expect(deriveJournalPill(JournalPillInputs(connection: .offline, readyToReview: 2)) == .offline(waiting: 0))
        #expect(deriveJournalPill(JournalPillInputs(markHeld: true, readyToReview: 2)) == .confirmMark(waiting: 0))

        // Real import fault rolls up to deckHasFault and menu attention row; readyToReview does NOT
        let cleanTiles = deriveDeck(DeckInputs())
        #expect(!deckHasFault(cleanTiles, importHasFault: false))
        #expect(deckHasFault(cleanTiles, importHasFault: true))

        var reviewOnly = ImportSnapshot()
        reviewOnly.rows = [ImportRow(id: "r1", name: "a.zip", kind: .readyToReview, retryable: false, savedAtJournal: true, importID: "20261122_140000")]
        #expect(!reviewOnly.hasFault)
        #expect(reviewOnly.readyToReviewCount == 1)

        let faultMenu = shellMenuRows(
            tiles: cleanTiles, pill: .connectedHeld(.importsNeedYou), pausedLine: nil,
            canPause: true, canResume: false, hasJournal: true, canOpenJournal: true,
            update: .upToDate, importHasFault: true
        )
        #expect(faultMenu.first == .importAttention)

        let reviewMenu = shellMenuRows(
            tiles: cleanTiles, pill: reviewPill, pausedLine: nil,
            canPause: true, canResume: false, hasJournal: true, canOpenJournal: true,
            update: .upToDate, importHasFault: false
        )
        #expect(!reviewMenu.contains(.importAttention))
        #expect(reviewMenu.first == .status("connected · 2 ready to review"))
    }

    @Test func onDeviceRowsSortActionableFirstAndExcludeReviewRows() {
        var s = ImportSnapshot()
        s.rows = [
            ImportRow(id: "w1", name: "waiting.txt", kind: .waiting, retryable: false, savedAtJournal: false),
            ImportRow(id: "r1", name: "review.zip", kind: .readyToReview, retryable: false, savedAtJournal: true, importID: "20261122_140000"),
            ImportRow(id: "s1", name: "sending.pdf", kind: .sending, retryable: false, savedAtJournal: false),
            ImportRow(id: "f1", name: "refused.bin", kind: .refused("bad"), retryable: false, savedAtJournal: false),
            ImportRow(id: "m1", name: "missing.jpg", kind: .missingCopy, retryable: false, savedAtJournal: false),
        ]
        #expect(s.reviewRows.map(\.id) == ["r1"])
        #expect(s.onDeviceRows.map(\.id) == ["f1", "m1", "s1", "w1"])
    }

    @Test func importTotalFactsFormatsItemsAndHidesWhenUnreadable() throws {
        let now = try #require(SourceTotals.parseInstant("2026-11-22T15:00:00Z"))
        #expect(importTotalFacts(nil, now: now, calendar: utc) == nil)

        let empty = try #require(importTotalFacts(view(), now: now, calendar: utc))
        #expect(empty.soFar == "nothing yet")
        #expect(empty.lastTakenIn == nil)

        var oneView = view()
        oneView.importsTotal = 1
        oneView.importsLast = "2026-11-22T14:58:00Z"
        oneView.importsStarted = "2026-11-22"
        let one = try #require(importTotalFacts(oneView, now: now, calendar: utc))
        #expect(one.totalOnly == "1 item")
        #expect(one.lastTakenIn == "2 min ago")

        var manyView = view()
        manyView.importsTotal = 1_234
        manyView.importsLast = "2026-11-22T12:00:00Z"
        manyView.importsStarted = "2026-03-03"
        let many = try #require(importTotalFacts(manyView, now: now, calendar: utc))
        #expect(many.totalOnly == "1,234 items")
        #expect(many.soFar.contains("1,234 items"))
        #expect(many.lastTakenIn == "3 hours ago")
    }

#if SOLSTONE_BROWSER_INTAKE_PREVIEW
    @Test @MainActor func browserDeclarationsOmitColdStartAndQuiescenceAndEmitConfiguredFaultsIncludingWhilePaused() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        func declarations(
            snapshot: BrowserHostSnapshotValue,
            safariExtensionNeedsAttention: Bool = false,
            ownerPaused: Bool = false
        ) -> [SourceDeclaration] {
            var inputs = DeckInputs()
            inputs.microphoneOn = false
            inputs.screenOn = false
            inputs.terminalOn = false
            inputs.browsersOn = true
            inputs.ownerPaused = ownerPaused
            inputs.browserState = AppState.deriveDeckBrowserState(
                snapshot: snapshot,
                safariExtensionNeedsAttention: safariExtensionNeedsAttention,
                hasJournal: true,
                ownerPaused: ownerPaused,
                now: now
            )
            let configured = AppState.browserConfiguredForDeclaration(
                snapshot: snapshot,
                safariExtensionNeedsAttention: safariExtensionNeedsAttention,
                now: now
            )
            return inputs.declarations(vaultConfirmed: false, browserConfigured: configured, permissionsChecked: true)
        }

        // Cold-start (capture == "unavailable", listener == .unavailable, connectedCount == 0) omits "browsers".
        let coldStart = BrowserHostSnapshotValue(capture: "unavailable", listener: .unavailable)
        #expect(!AppState.browserConfiguredForDeclaration(snapshot: coldStart, safariExtensionNeedsAttention: false, now: now))
        #expect(declarations(snapshot: coldStart).isEmpty)

        // Normal Quit / Sparkle quiescence and shutdown with zero connected browsers omit "browsers".
        let quiescent = BrowserHostSnapshotValue(capture: "permitted", listener: .available, quiescence: true)
        let shuttingDown = BrowserHostSnapshotValue(capture: "permitted", listener: .available, shutdown: true)
        #expect(!AppState.browserConfiguredForDeclaration(snapshot: quiescent, safariExtensionNeedsAttention: false, now: now))
        #expect(!AppState.browserConfiguredForDeclaration(snapshot: shuttingDown, safariExtensionNeedsAttention: false, now: now))
        #expect(declarations(snapshot: quiescent).isEmpty)
        #expect(declarations(snapshot: shuttingDown).isEmpty)

        // Safari extension fault emits {"source": "browsers", "state": "needs_attention"} both unpaused and paused.
        for paused in [false, true] {
            #expect(declarations(snapshot: coldStart, safariExtensionNeedsAttention: true, ownerPaused: paused)
                == [SourceDeclaration(source: "browsers", state: "needs_attention")])
        }

        // Native-messaging registration .refused emits {"source": "browsers", "state": "needs_attention"} both unpaused and paused.
        let refused = BrowserHostSnapshotValue(
            capture: "permitted",
            registration: [.chrome: BrowserHostRegistrationSummary(state: .refused, reasonCode: "permission_denied")],
            listener: .available
        )
        for paused in [false, true] {
            #expect(declarations(snapshot: refused, ownerPaused: paused)
                == [SourceDeclaration(source: "browsers", state: "needs_attention")])
        }
    }
#endif

    // MARK: active-only home, quiet fold, local Obsidian discovery, merged staged reviews, + add more

    @Test func homeDeckKeepsHighTouchVisibleHidesOffBackgroundAndFoldsHealthyBackgroundWhenActiveGrows() {
        // Fresh / 0-active: audio & screen stay visible; off/readyToSetUp background feeders stay in + add more
        var fresh = DeckInputs()
        fresh.paired = false
        fresh.microphoneAccess = .notAsked
        fresh.screenAccess = .notAsked
        fresh.terminalOn = false
        fresh.browsersOn = false
        fresh.obsidianState = .off
        fresh.screenshot = .notSetUp
        fresh.folders = .empty
        let freshLayout = deriveHomeDeckLayout(tiles: deriveDeck(fresh, sources: DeckSource.allCases))
        #expect(freshLayout.visibleTiles.map(\.source) == [.audio, .screen])
        #expect(freshLayout.quietTiles.isEmpty)

        // Small active deck (<= 4 active, <= 2 healthy background): no quiet fold
        var small = DeckInputs()
        small.terminalOn = true
        small.terminalState = .running
        small.browsersOn = false
        small.obsidianState = .on
        small.obsidianVaultName = "notes"
        let smallLayout = deriveHomeDeckLayout(tiles: deriveDeck(small, sources: DeckSource.allCases))
        #expect(smallLayout.visibleTiles.map(\.source) == [.audio, .screen, .terminal, .obsidian])
        #expect(smallLayout.quietTiles.isEmpty)

        // 5 active sources (3 healthy background feeders): healthy background folds into quietTiles
        var large = small
        large.screenshot = .running(folderLine: "Desktop")
        let largeLayout = deriveHomeDeckLayout(tiles: deriveDeck(large, sources: DeckSource.allCases))
        #expect(largeLayout.visibleTiles.map(\.source) == [.audio, .screen])
        #expect(largeLayout.quietTiles.map(\.source) == [.terminal, .obsidian, .screenshots])

        // Fault auto-promotes out of quietTiles onto visibleTiles
        var faulted = large
        faulted.obsidianState = .needsAttention
        let faultLayout = deriveHomeDeckLayout(tiles: deriveDeck(faulted, sources: DeckSource.allCases))
        #expect(faultLayout.visibleTiles.map(\.source) == [.audio, .screen, .obsidian])
        #expect(faultLayout.quietTiles.map(\.source) == [.terminal, .screenshots])
    }

    @Test func obsidianLocalDiscoveryHonorsAllGuardsAndAsyncRefreshRespectsSnapshotLock() async throws {
        // Happy path
        #expect(shouldShowObsidianLocalDiscovery(
            obsidianState: .off, hasConfiguredVault: false, foundVaultsCount: 1,
            dismissed: false, otherObsidianCount: 0, peerCheckSettled: true
        ))
        // Guard failures
        #expect(!shouldShowObsidianLocalDiscovery(
            obsidianState: .on, hasConfiguredVault: false, foundVaultsCount: 1,
            dismissed: false, otherObsidianCount: 0, peerCheckSettled: true
        ))
        #expect(!shouldShowObsidianLocalDiscovery(
            obsidianState: .off, hasConfiguredVault: true, foundVaultsCount: 1,
            dismissed: false, otherObsidianCount: 0, peerCheckSettled: true
        ))
        #expect(!shouldShowObsidianLocalDiscovery(
            obsidianState: .off, hasConfiguredVault: false, foundVaultsCount: 0,
            dismissed: false, otherObsidianCount: 0, peerCheckSettled: true
        ))
        #expect(!shouldShowObsidianLocalDiscovery(
            obsidianState: .off, hasConfiguredVault: false, foundVaultsCount: 1,
            dismissed: true, otherObsidianCount: 0, peerCheckSettled: true
        ))
        #expect(!shouldShowObsidianLocalDiscovery(
            obsidianState: .off, hasConfiguredVault: false, foundVaultsCount: 1,
            dismissed: false, otherObsidianCount: 1, peerCheckSettled: true
        ))
        #expect(!shouldShowObsidianLocalDiscovery(
            obsidianState: .off, hasConfiguredVault: false, foundVaultsCount: 1,
            dismissed: false, otherObsidianCount: 0, peerCheckSettled: false
        ))

        // Catalog other-device Obsidian check is fail-closed when selfClientID is nil or devicesUnavailable
        let catalog = try sampleDiscoveryCatalog()
        #expect(!catalogOtherDeviceUsesObsidian(catalog: catalog, selfClientID: "sha256:self-mac"))
        #expect(catalogOtherDeviceUsesObsidian(catalog: catalog, selfClientID: "sha256:other-iphone"))
        #expect(!catalogOtherDeviceUsesObsidian(catalog: catalog, selfClientID: nil))

        // Off-main-actor refreshFoundVaultsAsync populates from fixture obsidian.json and respects snapshot lock
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("obsidian-discovery-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let vaultDir = tempDir.appendingPathComponent("field-notes", isDirectory: true)
        try FileManager.default.createDirectory(at: vaultDir.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        let configURL = tempDir.appendingPathComponent("obsidian.json")
        let configBody = try JSONSerialization.data(withJSONObject: ["vaults": ["v1": ["path": vaultDir.path]]])
        try configBody.write(to: configURL)

        let source = await MainActor.run {
            ObsidianVaultSource(
                engine: ObsidianEngine(
                    directory: tempDir.appendingPathComponent("engine", isDirectory: true)
                ),
                transport: UploadClient(),
                resolver: HomeBaseURLResolver { .held },
                isHeld: { false },
                configURL: configURL,
                runsLoop: false
            )
        }
        await source.refreshFoundVaultsAsync()
        let discovered = await MainActor.run { source.foundVaults }
        #expect(discovered.count == 1)
        #expect(discovered.first?.name == "field-notes")

        let pinned = ObsidianFoundVault(name: "pinned-vault", url: tempDir.appendingPathComponent("pinned"))
        await MainActor.run { source.showFoundVaultsForSnapshot([pinned]) }
        await source.refreshFoundVaultsAsync()
        let afterRefresh = await MainActor.run { source.foundVaults }
        #expect(afterRefresh == [pinned])
    }

    @Test @MainActor func mergedStagedReviewsDeduplicateAndMatchAcrossTilePillAndStatusRow() throws {
        let catalog = try sampleDiscoveryCatalog()
        // Overlap on 20261204_120000; 20261204_121500 is journal-only
        var snapshot = ImportSnapshot()
        snapshot.canOpenJournalImport = true
        snapshot.rows = [
            ImportRow(
                id: "local-1",
                name: "DayOne-Export.zip",
                kind: .readyToReview,
                retryable: false,
                savedAtJournal: true,
                importID: "20261204_120000"
            ),
        ]
        let merged = mergeStagedReviews(localRows: snapshot.reviewRows, catalogReviews: catalog.waiting.stagedReviews)
        #expect(merged.localRows.map(\.id) == ["local-1"])
        #expect(merged.journalOnly.map(\.id) == ["20261204_121500"])
        #expect(merged.totalCount == 2)

        // Import tile reflects deduplicated count (2), not 3
        let tile = deriveImportTile(snapshot, journalOnlyReviews: merged.journalOnly)
        #expect(tile.state == .readyToReview)
        #expect(tile.subline == MacStrings.macos_desktopimportpage_tileready_plural(2))

        // Journal-only single review shows its filename when no local rows exist
        let remoteOnlyTile = deriveImportTile(ImportSnapshot(), journalOnlyReviews: [catalog.waiting.stagedReviews[1]])
        #expect(remoteOnlyTile.state == .readyToReview)
        #expect(remoteOnlyTile.subline == "export.zip")

        // Status row subline includes extra journal-only reviews when local snapshot is empty
        #expect(ImportCopy.statusRowSubline(ImportSnapshot(), extraReviewCount: 1) == ImportCopy.pillReady(1))

        // AppState.journalPillInputs agrees with merged count and stays non-fault
        let app = AppState.forSnapshot(
            initialTunnelPairing: pairing(),
            journalMarkConfirmationStore: InMemoryJournalMarkConfirmationStore(settled: true)
        )
        app.recordJournalMarkConfirmed()
        app.snapshotDiscoveryCatalogState = .loaded(catalog)
        let importSrc = ImportSource(
            engine: ImportEngine(
                directory: FileManager.default.temporaryDirectory.appendingPathComponent("merge-test-\(UUID().uuidString)"),
                transport: ImportLiveTransport()
            ),
            facts: { ImportFacts() },
            serverURL: { nil },
            runsLoop: false
        )
        importSrc.showForSnapshot(snapshot)
        app.importSource = importSrc

        #expect(app.journalOnlyStagedReviews.map(\.id) == ["20261204_121500"])
        #expect(app.journalPillInputs.readyToReview == 2)
        #expect(!deckHasFault(deriveDeck(DeckInputs()), importHasFault: snapshot.hasFault))

        // canOpenJournalForImport respects journal mark confirmation gate
        app.clearJournalMarkConfirmation()
        #expect(!app.canOpenJournalForImport)
    }

    @Test func addMoreFilterSortsActionablyMatchesFamilyAndSynonymsAndFailsClosedOnSelfClientID() throws {
        let catalog = try sampleDiscoveryCatalog()

        var inputs = DeckInputs()
        inputs.microphoneAccess = .notAsked // audio -> readyToSetUp (switchOn == true)
        inputs.terminalOn = false // terminal -> off
        inputs.obsidianState = .on
        inputs.obsidianVaultName = "notes"
        let tiles = deriveDeck(inputs, sources: DeckSource.allCases)

        // Idle browse: off/readyToSetUp first, .readyToSetUp hides direct ON switch, popular importers only
        let idle = filterAddMoreCatalog(
            query: "",
            tiles: tiles,
            obsidianPeers: [],
            catalog: catalog,
            selfClientID: "sha256:self-mac",
            localMacSlugs: Set(DeckSource.allCases.map(\.rawValue))
        )
        let firstActiveIndex = idle.local.firstIndex { !$0.isActionableFirst } ?? idle.local.count
        #expect(idle.local.prefix(firstActiveIndex).allSatisfy { $0.isActionableFirst })
        #expect(idle.local.first { $0.tile.source == .audio }?.showsDirectSwitch == false)
        #expect(idle.local.first { $0.tile.source == .terminal }?.showsDirectSwitch == true)
        #expect(idle.importers.map(\.id) == ["day_one", "chatgpt"])

        // Section 4 excludes selfClientID ("studio mac") and never duplicates Mac sources ("audio", "obsidian")
        #expect(!idle.otherDevices.contains { $0.id == "audio" || $0.id == "obsidian" })
        let locationRow = try #require(idle.otherDevices.first { $0.id == "location" })
        #expect(locationRow.otherDeviceNames == ["pocket iphone"])
        #expect(idle.otherDevices.first { $0.id == "watch" }?.otherDeviceNames == [])

        // Fail-closed: selfClientID == nil OR devicesUnavailable == true emits empty otherDeviceNames
        let nilSelf = deriveOtherDeviceSources(catalog: catalog, selfClientID: nil)
        #expect(nilSelf.allSatisfy { $0.otherDeviceNames.isEmpty })
        let unavailableCatalog = JournalDiscoveryCatalog(
            version: catalog.version,
            waiting: catalog.waiting,
            syncs: catalog.syncs,
            categories: catalog.categories,
            importers: catalog.importers,
            devices: catalog.devices,
            devicesUnavailable: true,
            deviceSources: catalog.deviceSources
        )
        let unavailableRows = deriveOtherDeviceSources(catalog: unavailableCatalog, selfClientID: "sha256:self-mac")
        #expect(unavailableRows.allSatisfy { $0.otherDeviceNames.isEmpty })

        // Search across family[] finds non-popular `old_blogs` via "wordpress" with family hint
        let wpSearch = filterAddMoreCatalog(
            query: "wordpress",
            tiles: tiles,
            obsidianPeers: [],
            catalog: catalog,
            selfClientID: "sha256:self-mac"
        )
        #expect(wpSearch.importers.map(\.id) == ["old_blogs"])
        #expect(wpSearch.importers.first?.matchedFamilyHint == "WordPress")

        // Search across synonyms[] finds `day_one` via "diary"
        let diarySearch = filterAddMoreCatalog(
            query: "diary",
            tiles: tiles,
            obsidianPeers: [],
            catalog: catalog,
            selfClientID: "sha256:self-mac"
        )
        #expect(diarySearch.importers.map(\.id) == ["day_one"])
    }

    @Test func offTilesDescribeWhatTheyCaptureAndPreserveActivityStillOn() {
        var inputs = DeckInputs()
        inputs.paired = false
        inputs.microphoneOn = false
        inputs.screenOn = false
        inputs.activityEnabled = false
        inputs.activityGoingIn = false
        inputs.terminalOn = false
        inputs.browsersOn = false
        inputs.obsidianState = .off

        let audio = deriveDeckTile(.audio, inputs)
        #expect(audio.state == .off)
        #expect(audio.subline == AddMoreCopy.localDescription(for: .audio))
        #expect(audio.reason == nil)
        #expect(audio.subline != "turn it on any time.")

        let screen = deriveDeckTile(.screen, inputs)
        #expect(screen.state == .off)
        #expect(screen.subline == AddMoreCopy.localDescription(for: .screen))
        #expect(screen.reason == nil)

        inputs.activityEnabled = true
        inputs.activityGoingIn = true
        let screenWithActivity = deriveDeckTile(.screen, inputs)
        #expect(screenWithActivity.state == .off)
        #expect(screenWithActivity.subline == DeckCopy.activityStillOn)
        #expect(screenWithActivity.reason == nil)

        let terminal = deriveDeckTile(.terminal, inputs)
        #expect(terminal.subline == AddMoreCopy.localDescription(for: .terminal))
        #expect(terminal.reason == nil)

        let browsers = deriveDeckTile(.browsers, inputs)
        #expect(browsers.subline == AddMoreCopy.localDescription(for: .browsers))
        #expect(browsers.reason == nil)

        let obsidian = deriveDeckTile(.obsidian, inputs)
        #expect(obsidian.subline == AddMoreCopy.localDescription(for: .obsidian))
        #expect(obsidian.reason == DeckCopy.chooseVault)

        var shotFacts = ScreenshotFacts()
        shotFacts.consented = true
        shotFacts.enabled = false
        shotFacts.paired = false
        let offShot = presentScreenshots(shotFacts)
        #expect(offShot.state == .off)
        #expect(offShot.subline == AddMoreCopy.localDescription(for: .screenshots))
        #expect(offShot.reason == nil)
        #expect(offShot.pageNotice == nil)
        #expect(!offShot.neverEnabled)
    }

    @Test func addMoreMarksAllJournalGatedInactiveRowsAsNeedsJournalWhenUnpaired() {
        // Test both browsers `.readyToSetUp` (on + notPaired) and `.off` (switched off) while unpaired.
        for browsersOn in [true, false] {
            var inputs = DeckInputs()
            inputs.paired = false
            inputs.markConfirmed = false
            inputs.microphoneOn = false
            inputs.screenOn = false
            inputs.browsersOn = browsersOn
            inputs.browserState = .notPaired
            inputs.obsidianState = .off
            inputs.screenshot = .notSetUp
            inputs.photos = .notSetUp
            inputs.folders = .empty

            let tiles = deriveDeck(inputs, sources: DeckSource.allCases)
            let sections = filterAddMoreCatalog(
                query: "",
                tiles: tiles,
                obsidianPeers: [],
                catalog: nil,
                selfClientID: nil,
                hasJournal: false,
                canChooseJournalRange: false
            )
            let bySource = Dictionary(uniqueKeysWithValues: sections.local.map { ($0.tile.source, $0) })

            for gated in [DeckSource.screenshots, .photos, .folders, .browsers] {
                let row = bySource[gated]
                #expect(row?.needsJournal == true, "expected \(gated) needsJournal when browsersOn=\(browsersOn)")
                #expect(row?.showsDirectSwitch == false, "expected \(gated) no direct switch when browsersOn=\(browsersOn)")
            }
            for local in [DeckSource.audio, .screen, .obsidian] {
                #expect(bySource[local]?.needsJournal == false, "expected \(local) not journal-gated")
            }
        }

        // Once paired and mark confirmed, journal-gated rows drop `needsJournal` and off browsers restores its switch.
        var pairedInputs = DeckInputs()
        pairedInputs.browsersOn = false
        let pairedSections = filterAddMoreCatalog(
            query: "",
            tiles: deriveDeck(pairedInputs, sources: DeckSource.allCases),
            obsidianPeers: [],
            catalog: nil,
            selfClientID: nil,
            hasJournal: true,
            canChooseJournalRange: true
        )
        let pairedBySource = Dictionary(uniqueKeysWithValues: pairedSections.local.map { ($0.tile.source, $0) })
        for gated in [DeckSource.screenshots, .photos, .folders, .browsers] {
            #expect(pairedBySource[gated]?.needsJournal == false)
        }
        #expect(pairedBySource[.browsers]?.showsDirectSwitch == true)
    }

    @Test func statusSourceFilteringAndJournalSectionVisibility() {
        let allSources: [DeckSource] = [.audio, .screen, .terminal, .browsers, .obsidian, .screenshots, .photos, .folders, .claudeCode, .codex]
        let emptyTotals = SourceTotals.View(
            audioSeconds: 0, audioRemainderMs: 0, audioLast: nil, audioSegments: [], audioStarted: "2026-03-03",
            screenSeconds: 0, screenRemainderMs: 0, screenLast: nil, screenSegments: [], screenStarted: "2026-03-03",
            terminalSeconds: 0, terminalLast: nil, terminalCarried: false, terminalStarted: "2026-03-03",
            browsersTotal: 0, browsersLast: nil, browsersTabs: [:], browsersStarted: "2026-03-03",
            obsidianTotal: 0, obsidianLast: nil, obsidianNotes: [], obsidianBaseline: true, obsidianStarted: "2026-03-03"
        )

        // Unpaired with nil or all-zero totals hides all rows (so StatusSourceRows hides the header too).
        #expect(statusVisibleSources(visibleDeckSources: allSources, totals: nil, hasJournal: false).isEmpty)
        #expect(statusVisibleSources(visibleDeckSources: allSources, totals: emptyTotals, hasJournal: false).isEmpty)

        // Unpaired with structured activity on audio (amount > 0) or screen (valid lastDate) shows ONLY those rows.
        var partial = emptyTotals
        partial.audioSeconds = 120
        partial.screenLast = "2026-12-20T12:00:00Z"
        #expect(statusVisibleSources(visibleDeckSources: allSources, totals: partial, hasJournal: false) == [.audio, .screen])

        // Paired always shows all non-agent visible sources even when totals are empty or unreadable.
        #expect(statusVisibleSources(visibleDeckSources: allSources, totals: nil, hasJournal: true)
            == [.audio, .screen, .terminal, .browsers, .obsidian, .screenshots, .photos, .folders])

        // Journal section & "kept on this mac" visibility rules.
        let unpairedZero = DesktopStatusJournalSectionPresentation.resolve(
            hasJournal: false, hasSnapshotJournalFacts: false, serviceModeIsExternal: true, storageUsedMB: 0
        )
        #expect(!unpairedZero.showsYourJournalSection)
        #expect(!unpairedZero.showsKeptOnThisMac)

        let unpairedNil = DesktopStatusJournalSectionPresentation.resolve(
            hasJournal: false, hasSnapshotJournalFacts: false, serviceModeIsExternal: true, storageUsedMB: nil
        )
        #expect(!unpairedNil.showsYourJournalSection)
        #expect(!unpairedNil.showsKeptOnThisMac)

        let unpairedUsed = DesktopStatusJournalSectionPresentation.resolve(
            hasJournal: false, hasSnapshotJournalFacts: false, serviceModeIsExternal: true, storageUsedMB: 14
        )
        #expect(!unpairedUsed.showsYourJournalSection)
        #expect(unpairedUsed.showsKeptOnThisMac)

        let pairedZero = DesktopStatusJournalSectionPresentation.resolve(
            hasJournal: true, hasSnapshotJournalFacts: false, serviceModeIsExternal: true, storageUsedMB: 0
        )
        #expect(pairedZero.showsYourJournalSection)
        #expect(!pairedZero.showsKeptOnThisMac)

        let pairedUsed = DesktopStatusJournalSectionPresentation.resolve(
            hasJournal: true, hasSnapshotJournalFacts: false, serviceModeIsExternal: true, storageUsedMB: 42
        )
        #expect(pairedUsed.showsYourJournalSection)
        #expect(pairedUsed.showsKeptOnThisMac)
    }

    @Test @MainActor func screenshotsAndPhotosMinimalUnpairedGatePreservesPreviouslyEnabledSources() {
        // Screenshots: fresh never-enabled while unpaired -> minimal clean page
        #expect(SettingsView.showsUnpairedMinimalScreenshotsPage(
            canChooseJournalRange: false,
            snapshot: .notSetUp
        ))
        #expect(SettingsView.showsUnpairedMinimalScreenshotsPage(
            canChooseJournalRange: false,
            snapshot: presentScreenshots(ScreenshotFacts())
        ))
        // Paired -> full page
        #expect(!SettingsView.showsUnpairedMinimalScreenshotsPage(
            canChooseJournalRange: true,
            snapshot: .notSetUp
        ))
        // Previously enabled / running / faulted while disconnected -> full page (preserves turn-off & fault controls)
        #expect(!SettingsView.showsUnpairedMinimalScreenshotsPage(
            canChooseJournalRange: false,
            snapshot: .running(folderLine: "Desktop")
        ))
        var revokedShot = ScreenshotFacts()
        revokedShot.consented = true
        revokedShot.enabled = true
        revokedShot.access = .denied
        revokedShot.accessHeld = true
        #expect(!SettingsView.showsUnpairedMinimalScreenshotsPage(
            canChooseJournalRange: false,
            snapshot: presentScreenshots(revokedShot)
        ))
        var disabledLaterShot = ScreenshotFacts()
        disabledLaterShot.consented = true
        disabledLaterShot.enabled = false
        #expect(!SettingsView.showsUnpairedMinimalScreenshotsPage(
            canChooseJournalRange: false,
            snapshot: presentScreenshots(disabledLaterShot)
        ))

        // Photos: fresh never-enabled while unpaired -> minimal clean page
        #expect(SettingsView.showsUnpairedMinimalPhotosPage(
            canChooseJournalRange: false,
            canOfferLocalJournal: true,
            snapshot: .notSetUp
        ))
        // Turn-on / scan setup actions while never-enabled & unpaired still qualify for minimal page
        for setupAction: DeckSourceAction in [.turnOnPhotos, .scanPhotosLibrary] {
            var setupPhotos = MacPhotosSnapshot.notSetUp
            setupPhotos.action = setupAction
            #expect(SettingsView.showsUnpairedMinimalPhotosPage(
                canChooseJournalRange: false,
                canOfferLocalJournal: true,
                snapshot: setupPhotos
            ))
        }
        // Paired -> full page
        #expect(!SettingsView.showsUnpairedMinimalPhotosPage(
            canChooseJournalRange: true,
            canOfferLocalJournal: false,
            snapshot: .notSetUp
        ))
        // Paired journal awaiting mark confirmation (or journal too old): canOfferLocalJournal == false -> never overwrite with unpaired copy
        #expect(!SettingsView.showsUnpairedMinimalPhotosPage(
            canChooseJournalRange: false,
            canOfferLocalJournal: false,
            snapshot: .notSetUp
        ))
        // Declined Photos permission (action == .openPhotosSettings) preserves recovery action even while unpaired
        var declinedPhotos = MacPhotosSnapshot.notSetUp
        declinedPhotos.action = .openPhotosSettings
        #expect(!SettingsView.showsUnpairedMinimalPhotosPage(
            canChooseJournalRange: false,
            canOfferLocalJournal: true,
            snapshot: declinedPhotos
        ))
        // Previously enabled / showsTurnOff / faulted while disconnected -> full page (preserves turn-off & fault controls)
        var prevEnabledPhotos = MacPhotosSnapshot.notSetUp
        prevEnabledPhotos.everEnabled = true
        #expect(!SettingsView.showsUnpairedMinimalPhotosPage(
            canChooseJournalRange: false,
            canOfferLocalJournal: true,
            snapshot: prevEnabledPhotos
        ))
        var turnOffPhotos = MacPhotosSnapshot.notSetUp
        turnOffPhotos.showsTurnOff = true
        #expect(!SettingsView.showsUnpairedMinimalPhotosPage(
            canChooseJournalRange: false,
            canOfferLocalJournal: true,
            snapshot: turnOffPhotos
        ))
        var faultedPhotos = MacPhotosSnapshot.notSetUp
        faultedPhotos.state = .needsAttention
        #expect(!SettingsView.showsUnpairedMinimalPhotosPage(
            canChooseJournalRange: false,
            canOfferLocalJournal: true,
            snapshot: faultedPhotos
        ))
    }

    @Test func wave3SignalInvariantsAcrossAudioScreenBrowsersObsidianTerminalAndImport() {
        // M1: source-scoped capture error hits only the affected tile.
        var scoped = DeckInputs()
        scoped.screenCaptureError = MacStrings.macos_capture_alldisplays()
        #expect(deriveDeckTile(.audio, scoped).state == .on)
        let screenErr = deriveDeckTile(.screen, scoped)
        #expect(screenErr.state == .needsAttention)
        #expect(screenErr.action == .tryAgain)

        // M4: never-granted .denied / .restricted stay calm .readyToSetUp; .needsRestart is calm .settingUp; .unknown is .checking.
        var freshPerms = DeckInputs()
        freshPerms.microphoneEverGranted = false
        freshPerms.microphoneAccess = .denied
        let micNeverGranted = deriveDeckTile(.audio, freshPerms)
        #expect(micNeverGranted.state == .readyToSetUp)
        #expect(micNeverGranted.action == .openMicrophoneSettings)
        freshPerms.microphoneAccess = .restricted
        let micRestrictedFresh = deriveDeckTile(.audio, freshPerms)
        #expect(micRestrictedFresh.state == .readyToSetUp)
        #expect(micRestrictedFresh.action == nil)
        freshPerms.screenEverGranted = false
        freshPerms.screenAccess = .denied
        #expect(deriveDeckTile(.screen, freshPerms).state == .readyToSetUp)
        freshPerms.screenAccess = .needsRestart
        let restartTile = deriveDeckTile(.screen, freshPerms)
        #expect(restartTile.state == .settingUp)
        #expect(restartTile.action == .restartApp)
        #expect(!deckHasFault([restartTile]))
        freshPerms.screenAccess = .unknown
        #expect(deriveDeckTile(.screen, freshPerms).state == .checking)

        // M6: Obsidian .needsConfirmation promotes out of quiet fold as .settingUp.
        var obs = DeckInputs()
        obs.obsidianState = .needsConfirmation
        obs.obsidianVaultName = "Notes"
        let obsTile = deriveDeckTile(.obsidian, obs)
        #expect(obsTile.state == .settingUp)
        #expect(obsTile.subline == "Notes")

        // M7: Terminal .failed / .oldAppInstalled / .tmuxNotFound / terminalProblem carry explicit recovery actions.
        var term = DeckInputs()
        term.terminalOn = true
        term.terminalState = .failed
        let failedTerm = deriveDeckTile(.terminal, term)
        #expect(failedTerm.state == .needsAttention)
        #expect(failedTerm.action == .retryTerminal)
        term.terminalState = .oldAppInstalled
        #expect(deriveDeckTile(.terminal, term).action == .moveOldTerminal)
        term.terminalState = .tmuxNotFound
        #expect(deriveDeckTile(.terminal, term).action == .retryTerminal)

        // M8: journalTooOld filters queued rows for subline & fault parity; Takeout Photos fault rolls into importSurfaceHasFault.
        let reviewRow = ImportRow(id: "r1", name: "review.zip", kind: .readyToReview, retryable: false, savedAtJournal: true)
        let queuedRow = ImportRow(id: "q1", name: "queued.pdf", kind: .waiting, retryable: false, savedAtJournal: false)
        var reviewOnlyOld = ImportSnapshot()
        reviewOnlyOld.waiting = .journalTooOld
        reviewOnlyOld.rows = [reviewRow]
        #expect(!reviewOnlyOld.hasFault)
        #expect(deriveImportTile(reviewOnlyOld).state == .readyToReview)

        var mixedOld = ImportSnapshot()
        mixedOld.waiting = .journalTooOld
        mixedOld.rows = [reviewRow, queuedRow]
        #expect(mixedOld.hasFault)
        let mixedTile = deriveImportTile(mixedOld)
        #expect(mixedTile.state == .needsAttention)
        #expect(mixedTile.subline == "queued.pdf")

        let takeoutFaultJSON = Data("""
        {
          "service_available": true,
          "availability": "ready",
          "phase": {
            "kind": "failed",
            "reason": "local_io",
            "message": "couldn't read archive",
            "can_retry": true
          }
        }
        """.utf8)
        #expect(importSurfaceHasFault(snapshot: ImportSnapshot(), takeoutPhotosData: takeoutFaultJSON))
    }

#if SOLSTONE_BROWSER_INTAKE_PREVIEW
    @Test @MainActor func browserDeckStateHandlesStartupShutdownHoldsAndTypedActions() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let unavail = BrowserHostSnapshotValue(capture: "unavailable", listener: .unavailable)
        #expect(AppState.deriveDeckBrowserState(
            snapshot: unavail, safariExtensionNeedsAttention: false, hasJournal: true,
            ownerPaused: false, startupState: .starting, now: now
        ) == .checking)
        #expect(AppState.deriveDeckBrowserState(
            snapshot: unavail, safariExtensionNeedsAttention: false, hasJournal: true,
            ownerPaused: false, startupState: .failed, now: now
        ) == .fault(UICopy.SOURCES_BROWSER_CANNOT_START, action: .retryBrowsers))

        let shuttingDown = BrowserHostSnapshotValue(capture: "permitted", listener: .available, shutdown: true)
        #expect(AppState.deriveDeckBrowserState(
            snapshot: shuttingDown, safariExtensionNeedsAttention: false, hasJournal: true,
            ownerPaused: false, startupState: .started, now: now
        ) == .checking)

        let full = BrowserHostSnapshotValue(capture: "permitted", delivery: "kept_locally", custodyFull: true, custodyPresent: true, listener: .available)
        #expect(AppState.deriveDeckBrowserState(
            snapshot: full, safariExtensionNeedsAttention: false, hasJournal: true,
            ownerPaused: false, startupState: .started, now: now
        ) == .running(connected: []))

        for syncReason in ["relay_unavailable", "journal_rejected"] {
            let held = BrowserHostSnapshotValue(
                intakeEnabled: true, capture: "intake_off", delivery: "failed", failureCode: syncReason, listener: .available
            )
            #expect(AppState.deriveDeckBrowserState(
                snapshot: held, safariExtensionNeedsAttention: false, hasJournal: true,
                ownerPaused: false, startupState: .started, now: now
            ) == .running(connected: []))
        }
        for syncReason in ["resource_exhausted", "queue_full", "age_policy"] {
            let held = BrowserHostSnapshotValue(
                intakeEnabled: true, capture: "permitted", delivery: "kept_locally", failureCode: syncReason, listener: .available
            )
            #expect(AppState.deriveDeckBrowserState(
                snapshot: held, safariExtensionNeedsAttention: false, hasJournal: true,
                ownerPaused: false, startupState: .started, now: now
            ) == .running(connected: []))
        }

        let localIO = BrowserHostSnapshotValue(
            intakeEnabled: true, capture: "permitted", delivery: "kept_locally", failureCode: "local_io", listener: .available
        )
        #expect(AppState.deriveDeckBrowserState(
            snapshot: localIO, safariExtensionNeedsAttention: false, hasJournal: true,
            ownerPaused: false, startupState: .started, now: now
        ) == .fault(UICopy.SOURCES_BROWSER_HELD, action: nil))

        let lost = BrowserHostSnapshotValue(
            intakeEnabled: true, capture: "permitted", delivery: "kept_locally", failureCode: "unaccepted_lost", listener: .available
        )
        #expect(AppState.deriveDeckBrowserState(
            snapshot: lost, safariExtensionNeedsAttention: false, hasJournal: true,
            ownerPaused: false, startupState: .started, now: now
        ) == .fault(UICopy.SOURCES_BROWSER_LOST_AND_HELD, action: nil))

        #expect(AppState.deriveDeckBrowserState(
            snapshot: unavail, safariExtensionNeedsAttention: true, hasJournal: true,
            ownerPaused: false, startupState: .started, now: now
        ) == .fault(UICopy.SOURCES_BROWSER_SAFARI_UNAVAILABLE, action: .openSafariSettings))
    }
#endif
}
