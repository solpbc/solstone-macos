// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import Testing
@testable import solstone

@Suite("Coding Agent Sources & Terminal Visibility")
struct AgentSessionsViewModelTests {
    @Test func terminalHiddenWhenUnknownOrOffWithoutTmuxSocket() {
        var unknownInputs = DeckInputs()
        unknownInputs.terminalOn = false
        unknownInputs.terminalState = .unknown
        unknownInputs.terminalProblem = nil
        unknownInputs.agentSessions.terminalAvailable = false
        #expect(!visibleDeckSources(unknownInputs).contains(.terminal))

        var offInputs = unknownInputs
        offInputs.terminalState = .off
        #expect(!visibleDeckSources(offInputs).contains(.terminal))

        var socketInputs = unknownInputs
        socketInputs.agentSessions.terminalAvailable = true
        #expect(visibleDeckSources(socketInputs).contains(.terminal))

        var enabledInputs = unknownInputs
        enabledInputs.terminalOn = true
        #expect(visibleDeckSources(enabledInputs).contains(.terminal))

        var attentionInputs = unknownInputs
        attentionInputs.terminalState = .tmuxNotFound
        #expect(visibleDeckSources(attentionInputs).contains(.terminal))
    }

    @Test func perAgentVisibilityGatesOnEachOfTheFiveFlags() {
        let base = DeckInputs()
        #expect(!visibleDeckSources(base).contains(.claudeCode))
        #expect(!visibleDeckSources(base).contains(.codex))

        let flags: [AgentSessionSourceStatus] = [
            AgentSessionSourceStatus(detected: true),
            AgentSessionSourceStatus(enabled: true),
            AgentSessionSourceStatus(busy: true),
            AgentSessionSourceStatus(pending: 1),
            AgentSessionSourceStatus(error: true),
        ]
        for flag in flags {
            var claudeOnly = DeckInputs()
            claudeOnly.agentSessions.claudeCode = flag
            #expect(visibleDeckSources(claudeOnly).contains(.claudeCode))
            #expect(!visibleDeckSources(claudeOnly).contains(.codex))

            var codexOnly = DeckInputs()
            codexOnly.agentSessions.codex = flag
            #expect(visibleDeckSources(codexOnly).contains(.codex))
            #expect(!visibleDeckSources(codexOnly).contains(.claudeCode))
        }
    }

    @Test func tileStatesSwitchDisciplineBusyLockAndQuietFoldPromotion() {
        var ready = DeckInputs()
        ready.agentSessions.claudeCode = AgentSessionSourceStatus(detected: true)
        let readyTile = deriveDeckTile(.claudeCode, ready)
        #expect(readyTile.state == .readyToSetUp)
        #expect(readyTile.switchOn == nil)
        #expect(!readyTile.switchDisabled)

        var importing = DeckInputs()
        importing.agentSessions.claudeCode = AgentSessionSourceStatus(detected: true, busy: true)
        let importingTile = deriveDeckTile(.claudeCode, importing)
        #expect(importingTile.state == .settingUp)
        #expect(importingTile.switchOn == nil)
        #expect(importingTile.switchDisabled)

        var waitingOnce = DeckInputs()
        waitingOnce.agentSessions.codex = AgentSessionSourceStatus(detected: true, pending: 3)
        let waitingTile = deriveDeckTile(.codex, waitingOnce)
        #expect(waitingTile.state == .settingUp)
        #expect(waitingTile.switchOn == nil)
        #expect(waitingTile.subline != nil)

        var enabledBusy = DeckInputs()
        enabledBusy.agentSessions.claudeCode = AgentSessionSourceStatus(detected: true, enabled: true, busy: true)
        let enabledBusyTile = deriveDeckTile(.claudeCode, enabledBusy)
        #expect(enabledBusyTile.state == .on)
        #expect(enabledBusyTile.switchOn == true)
        #expect(enabledBusyTile.switchDisabled)

        var paused = DeckInputs()
        paused.ownerPaused = true
        paused.agentSessions.claudeCode = AgentSessionSourceStatus(detected: true, enabled: true, pending: 2)
        let pausedTile = deriveDeckTile(.claudeCode, paused)
        #expect(pausedTile.state == .paused)
        #expect(pausedTile.switchOn == true)
        paused.ownerPaused = false
        paused.agentSyncPaused = true
        paused.agentSessions.codex = AgentSessionSourceStatus(enabled: true)
        let declarations = paused.declarations(vaultConfirmed: false, browserConfigured: false, permissionsChecked: false)
        for slug in ["claude_code", "codex"] {
            let matches = declarations.filter { $0.source == slug }
            #expect(matches.count == 1)
            #expect(matches.first?.state == "paused")
        }

        var errored = DeckInputs()
        errored.ownerPaused = true
        errored.agentSessions.claudeCode = AgentSessionSourceStatus(detected: true, enabled: true, error: true)
        let erroredTile = deriveDeckTile(.claudeCode, errored)
        #expect(erroredTile.state == .needsAttention)
        let menuRows = shellMenuRows(
            tiles: deriveDeck(errored, sources: visibleDeckSources(errored)),
            pill: .connected,
            pausedLine: nil,
            canPause: false,
            canResume: true,
            hasJournal: true,
            canOpenJournal: true
        )
        #expect(menuRows.contains(.attention(.claudeCode)))

        let layout = deriveHomeDeckLayout(tiles: deriveDeck(importing, sources: visibleDeckSources(importing)))
        #expect(layout.visibleTiles.contains { $0.source == .claudeCode })

        let readyLayout = deriveHomeDeckLayout(tiles: deriveDeck(ready, sources: visibleDeckSources(ready)))
        #expect(!readyLayout.visibleTiles.contains { $0.source == .claudeCode })
    }

    @Test func wireSlugsExcludeUndetectedAgentsAndHiddenTerminalFromSectionFour() {
        #expect(DeckSource.claudeCode.rawValue == "claudeCode")
        #expect(DeckSource.claudeCode.wireSlug == "claude_code")
        #expect(DeckSource.codex.wireSlug == "codex")
        #expect(DeckSource(slug: "claude_code") == .claudeCode)
        #expect(DeckSource(slug: "claudeCode") == .claudeCode)
        #expect(DeckSource(slug: "codex") == .codex)

        let catalog = JournalDiscoveryCatalog(
            version: 1,
            waiting: .init(repairsCount: 0, stagedReviews: [], activeUploadsCount: 0),
            syncs: [],
            categories: [],
            importers: [],
            devices: [
                .init(
                    clientId: "linux-1",
                    label: "Work Linux",
                    platform: "linux",
                    kind: "desktop",
                    lastSeenAt: nil,
                    activeSources: ["terminal", "claude_code", "codex", "location"]
                ),
            ],
            devicesUnavailable: false,
            deviceSources: [
                .init(
                    slug: "terminal",
                    name: "terminal",
                    description: "tmux",
                    icon: "terminal",
                    platforms: ["macos", "linux"],
                    scopeLabel: "macOS & Linux",
                    synonyms: ["tmux"],
                    activeOn: ["linux-1"]
                ),
                .init(
                    slug: "claude_code",
                    name: "Claude Code",
                    description: "sessions",
                    icon: "code",
                    platforms: ["macos", "linux"],
                    scopeLabel: "Desktop",
                    synonyms: ["claude"],
                    activeOn: ["linux-1"]
                ),
                .init(
                    slug: "codex",
                    name: "Codex",
                    description: "sessions",
                    icon: "code",
                    platforms: ["macos", "linux"],
                    scopeLabel: "Desktop",
                    synonyms: ["codex"],
                    activeOn: ["linux-1"]
                ),
                .init(
                    slug: "location",
                    name: "location",
                    description: "places",
                    icon: "map-pin",
                    platforms: ["ios"],
                    scopeLabel: "iOS",
                    synonyms: [],
                    activeOn: ["linux-1"]
                ),
            ]
        )

        let other = deriveOtherDeviceSources(catalog: catalog, selfClientID: "mac-self")
        #expect(other.map(\.id) == ["location"])
        #expect(!AddMoreLocalRow(
            tile: deriveDeckTile(.claudeCode, DeckInputs()),
            peers: [],
            description: AddMoreCopy.localDescription(for: .claudeCode),
            synonyms: AddMoreCopy.localSynonyms(for: .claudeCode)
        ).showsDirectSwitch)
    }

    @Test func statusTotalsNeverFabricatesRowsAndCopyBranchDiffersForCodex() {
        #expect(sourceTotalFacts(nil, source: .claudeCode, now: Date()) == nil)
        #expect(sourceTotalFacts(nil, source: .codex, now: Date()) == nil)
        #expect(AgentSessionsCopy.takesIn(for: .claudeCode) != AgentSessionsCopy.takesIn(for: .codex))
    }

    @MainActor
    @Test func appStateDispatchesWireSlugAndCountsWaiting() async {
        let appState = AppState.forSnapshot()
        appState.agentSessions = AgentSessionsStatus(
            terminalAvailable: false,
            claudeCode: AgentSessionSourceStatus(detected: true, enabled: true, pending: 4),
            codex: AgentSessionSourceStatus(detected: false, enabled: false, pending: 0)
        )
        #expect(appState.waitingCountsBySource[.claudeCode] == 4)
        #expect(appState.waitingCountsBySource[.codex] == nil)
        #expect(!appState.deckTiles.contains { $0.source == .terminal })
        #expect(appState.deckTiles.contains { $0.source == .claudeCode })
        #expect(!appState.deckTiles.contains { $0.source == .codex })

        var calls: [(String, String)] = []
        appState.agentSessionsActionHandler = { agent, action in
            calls.append((agent, action))
        }
        await appState.setAgentSessions(DeckSource.claudeCode.wireSlug, action: "off")
        await appState.setAgentSessions(DeckSource.codex.wireSlug, action: "once")
        #expect(calls.count == 2)
        #expect(calls[0].0 == "claude_code")
        #expect(calls[0].1 == "off")
        #expect(calls[1].0 == "codex")
        #expect(calls[1].1 == "once")
        #expect(appState.agentSessionsInFlight.isEmpty)
    }
}
