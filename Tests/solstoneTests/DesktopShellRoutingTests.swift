// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Testing
@testable import solstone

@Suite("Desktop shell routing")
struct DesktopShellRoutingTests {
    private func route(_ name: String, screenMissing: Bool = false, microphoneMissing: Bool = false) -> ShellRoute? {
        SettingsView.Tab(legacyRoute: name).map {
            ShellRoute(tab: $0, screenPermissionMissing: screenMissing, microphonePermissionMissing: microphoneMissing)
        }
    }

    @Test func everyLegacyRouteLandsOnItsNewHome() {
        #expect(route("home") == ShellRoute(shelf: .home, pane: nil))
        #expect(route("sources") == ShellRoute(shelf: .home, pane: nil))
        #expect(route("status") == ShellRoute(shelf: .home, pane: .status))
        #expect(route("microphones") == ShellRoute(shelf: .home, pane: .source(.audio)))
        #expect(route("privacy") == ShellRoute(shelf: .home, pane: .source(.screen)))
        #expect(route("journal") == ShellRoute(shelf: .service, pane: nil))
        #expect(route("service") == ShellRoute(shelf: .service, pane: nil))
        #expect(route("observer") == ShellRoute(shelf: .observer, pane: nil))
        #expect(route("general") == ShellRoute(shelf: .observer, pane: nil))
        #expect(route("updates") == ShellRoute(shelf: .updates, pane: nil))
        #expect(route("help") == ShellRoute(shelf: .help, pane: nil))
        #expect(route("nonsense") == nil)
    }

    @Test func permissionsOpensThePageWhosePermissionIsMissing() {
        #expect(route("permissions", screenMissing: true)?.pane == .source(.screen))
        #expect(route("permissions", microphoneMissing: true)?.pane == .source(.audio))
        #expect(route("permissions", screenMissing: true, microphoneMissing: true)?.pane == .source(.screen))
        #expect(route("permissions")?.pane == .source(.screen))
    }

    @Test func leftOutListsLiveOnScreenAndBrowsersOnly() {
        #expect(SettingsView.paneHoldsLeftOut(.source(.screen)))
        #expect(SettingsView.paneHoldsLeftOut(.source(.browsers)))
        #expect(!SettingsView.paneHoldsLeftOut(.source(.audio)))
        #expect(!SettingsView.paneHoldsLeftOut(.status))
        #expect(!SettingsView.paneHoldsLeftOut(nil))
    }

    /// Release automation clicks these by id, so they stay exactly as they were.
    @Test func idsAutomationDependsOnAreUnchanged() {
        #expect(AXID.Settings.Sidebar.row(.service) == "settings.sidebar.tab.service")
        #expect(AXID.Settings.Sidebar.row(.updates) == "settings.sidebar.tab.updates")
        #expect(AXID.Deck.pill == "settings.sidebar.tab.status")
        #expect(AXID.Settings.Status.observingState == "settings.status.observing.state")
        #expect(AXID.Settings.Status.nextSegmentSeconds == "settings.status.observing.nextSegment.state")
        #expect(AXID.Settings.Permissions.screenRecordingLiveState == "settings.permissions.screenRecording.live.state")
        #expect(AXID.Settings.Permissions.microphoneLiveState == "settings.permissions.microphone.live.state")
        #expect(SolstoneSceneID.settings.rawValue == "settings")
        let contract = Set(AXContract.enumerableIDs)
        #expect(contract.contains("settings.sidebar.tab.service"))
        #expect(contract.contains("settings.sidebar.tab.updates"))
        #expect(contract.contains("settings.sidebar.tab.status"))
    }

    @Test func visitedTabNamesKeepTheirPersistedStrings() {
        #expect(SettingsView.Tab.service.rawValue == "service")
        #expect(SettingsView.Tab.status.rawValue == "status")
        #expect(SettingsView.Tab.permissions.rawValue == "permissions")
    }

    @Test func homeOpensOnTheJournalUntilThereIsOneAndAnExplicitChoiceWins() {
        let sources: Set<DeckSource> = [.audio, .screen]
        let pane = { resolveHomePane(explicit: $0, visibleSources: sources, journalStage: $1) }
        for stage in [HomeJournalStage.invite, .waiting(12), .connecting, .connected(left: 12), .filling(left: 8), .connected(left: 0)] {
            #expect(pane(nil, stage) == .journal(stage))
            // Status is always one press away, and an open source page stays open.
            #expect(pane(.status, stage) == .status)
            #expect(pane(.source(.audio), stage) == .source(.audio))
            #expect(pane(.source(.terminal), stage) == .journal(stage))
        }
        #expect(pane(nil, nil) == .status)
        #expect(pane(.source(.terminal), nil) == .status)
    }

    @Test func theFirstFillEndsWithTheFirstNewMemoryAfterTheQueueEmpties() throws {
        let start = FirstJournalFill(journal: .absent, most: 12)
        let grown = try #require(start.advanced(pill: .syncing(14), pending: 14))
        #expect(grown.most == 14)
        #expect(grown.advanced(pill: .syncing(3), pending: 3) == grown)
        // Losing the connection on the way keeps it.
        #expect(grown.advanced(pill: .offline(waiting: 3), pending: 3) == grown)
        let emptied = try #require(grown.advanced(pill: .connected, pending: 0))
        #expect(emptied.emptied)
        #expect(emptied.advanced(pill: .connecting, pending: 0) == emptied)
        #expect(emptied.advanced(pill: .waiting(1), pending: 1) == nil)
        // An import that's there when the queue empties belongs to status, and doesn't keep this going.
        for pill in [JournalPill.readyToReview(1), .connectedHeld(.importsNeedYou), .connectedHeld(.unfinishedRecording)] {
            #expect(deriveHomeJournalStage(isNeverPairedLocalOnly: false, pill: pill, firstFill: true) == nil)
            let done = try #require(grown.advanced(pill: pill, pending: 0))
            #expect(done.emptied)
            #expect(done.advanced(pill: .waiting(1), pending: 1) == nil)
        }
    }

    @Test func theJournalsPaneFollowsWhatIsWaitingAndGivesWayToStatus() {
        let before = { deriveHomeJournalStage(isNeverPairedLocalOnly: true, pill: $0, firstFill: false) }
        #expect(before(.notPaired) == .invite)
        #expect(before(.localWaiting(1)) == .waiting(1))
        // A count that can't be read is status's to explain.
        #expect(before(.localWaiting(nil)) == nil)

        let after = { deriveHomeJournalStage(isNeverPairedLocalOnly: false, pill: $0, firstFill: true) }
        #expect(after(.connecting) == .connecting)
        // Only a transfer under way reads as going in.
        #expect(after(.waiting(12)) == .connected(left: 12))
        #expect(after(.syncing(8)) == .filling(left: 8))
        #expect(after(.connected) == .connected(left: 0))
        // Whatever stops them going in is status's to explain too, and never reads as in.
        for pill: JournalPill in [.confirmMark(waiting: 12), .syncPaused(waiting: 12), .pairAgain(waiting: 12),
                                  .offline(waiting: 12), .blocked(waiting: 12), .cantCheckWaiting,
                                  .connectedHeld(.importsNeedYou), .readyToReview(1), .needsNewLink] {
            #expect(after(pill) == nil)
        }
        // An ordinary paired Mac opens on status.
        #expect(deriveHomeJournalStage(isNeverPairedLocalOnly: false, pill: .waiting(3), firstFill: false) == nil)
    }
}
