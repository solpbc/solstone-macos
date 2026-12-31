// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import JournalMarkKit
import SetupChrome
import SolstoneCore
import SwiftUI

// The window's home: the deck on the warm ground, and the pane beside it, defaulting to two-door
// journal setup before first pairing with 0 waiting memories, and to status once memories wait or
// a journal is connected. At phone width it becomes one column that pushes like the iPhone.
extension SettingsView {
    @ViewBuilder
    func deskHome(scrollProxy: ScrollViewProxy) -> some View {
        let visibleSources = Set(visibleDeckSources(appState.deckInputs))
        let pillInputs = appState.journalPillInputs
        let pane = resolveHomePane(
            explicit: homePane,
            visibleSources: visibleSources,
            isNeverPairedLocalOnly: appState.isNeverPairedLocalOnly,
            waitingPending: pillInputs.pending,
            waitingUnavailable: pillInputs.waitingUnavailable
        )
        Group {
            if shellLayout == .phone {
                if phonePushed {
                    paneScroll(pane, scrollProxy: scrollProxy)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    deckColumn(resolvedPane: pane)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                HStack(spacing: 0) {
                    deckColumn(resolvedPane: pane)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Divider()
                    paneScroll(pane, scrollProxy: scrollProxy)
                        .frame(width: shellLayout.paneWidth)
                        .frame(maxHeight: .infinity)
                }
            }
        }
        .onChange(of: visibleSources) { _, nextVisible in
            if case .source(let source) = homePane, !nextVisible.contains(source) {
                homePane = nil
                phonePushed = false
            }
        }
    }

    private func paneScroll(_ pane: ResolvedHomePane, scrollProxy: ScrollViewProxy) -> some View {
        ScrollView {
            paneContent(pane, scrollProxy: scrollProxy)
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        // Each pane opens at its top, however far down the last one was scrolled.
        .id(pane)
        // The pane's sheet runs to the window's top edge, like the ground beside it.
        .background(DeckPaneGround().ignoresSafeArea(edges: .top))
    }

    /// Opens a pane: a source's page, status or add more. At phone width it pushes.
    func openPane(_ pane: HomePane) {
        homePane = pane
        if shellLayout == .phone { phonePushed = true }
    }

    /// Back to the default pane at the wider widths, back to the deck at phone width.
    func closePane() {
        if shellLayout == .phone {
            phonePushed = false
        } else {
            homePane = nil
        }
    }

    private func deckColumn(resolvedPane pane: ResolvedHomePane) -> some View {
        let layout = deriveHomeDeckLayout(tiles: appState.deckTiles)
        let tilesLit = appState.homeTilesLit
        let cards = deriveHomeCards(
            sources: layout.visibleTiles,
            tiles: tilesLit ? appState.homeTileCards : [],
            savedOrder: appState.homeCardOrder,
            tilesLit: tilesLit
        )
        let order = cards.map(\.key)
        let tilesOffline = appState.homeTilesOffline
        let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: shellLayout.deckColumns)
        let paused = appState.pauseManager.isPaused
        let journalOnlyReviews = appState.journalOnlyStagedReviews
        return VStack(alignment: .leading, spacing: 14) {
            // The greeting gives way first, then the pill takes a line of its own, so its words stay whole.
            ViewThatFits(in: .horizontal) {
                deckHeaderRow(greetingSize: 26, paused: paused, pane: pane)
                deckHeaderRow(greetingSize: 20, paused: paused, pane: pane)
                VStack(alignment: .leading, spacing: 8) {
                    deckHeaderGreeting(size: 26)
                    HStack(spacing: 10) { deckHeaderControls(paused: paused, pane: pane) }
                }
            }
            if appState.tilePins?.unpinFailed == true {
                Text(MacStrings.macos_deck_unpinfailed())
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            if let glow = appState.glow, glow.available {
                if let error = glow.storageFailure {
                    Text(error).font(.callout)
                } else if glow.failedOpen {
                    Text(MacStrings.macos_glow_state_openfailed()).font(.callout)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                        ForEach(cards, id: \.key) { card in
                            homeCard(card, order: order, arranging: tilesLit, offline: tilesOffline, pane: pane)
                        }
                        ImportTile(
                            snapshot: appState.importSource?.snapshot ?? ImportSnapshot(),
                            journalOnlyReviews: journalOnlyReviews,
                            discoveryUnseen: appState.importSource?.discovery.unseen ?? 0,
                            takeoutPhotosData: appState.importSource?.takeoutPhotosData,
                            selected: shellLayout != .phone && pane == .importPage,
                            compact: shellLayout == .narrow,
                            keyboardFocused: tileFocusFromKeyboard && focusedTile == .importTile
                        ) {
                            openPane(.importPage)
                        }
                        .focusable()
                        .focusEffectDisabled()
                        .focused($focusedTile, equals: .importTile)
                        .onKeyPress(.return) {
                            openPane(.importPage)
                            return .handled
                        }
                        .onKeyPress(.space) {
                            openPane(.importPage)
                            return .handled
                        }
                        AddMoreTile(
                            selected: shellLayout != .phone && pane == .addMore,
                            compact: shellLayout == .narrow,
                            keyboardFocused: tileFocusFromKeyboard && focusedTile == .addMore
                        ) {
                            openPane(.addMore)
                        }
                        .focusable()
                        .focusEffectDisabled()
                        .focused($focusedTile, equals: .addMore)
                        .onKeyPress(.return) {
                            openPane(.addMore)
                            return .handled
                        }
                        .onKeyPress(.space) {
                            openPane(.addMore)
                            return .handled
                        }
                    }
                    .padding(4)
                    .onMoveCommand { direction in
                        tileFocusFromKeyboard = true
                        moveTileFocus(direction, order: order)
                    }
                    // A click focuses a tile too; only focus that arrived by key draws the ring.
                    .onChange(of: focusedTile) { _, _ in
                        tileFocusFromKeyboard = NSApp.currentEvent?.type == .keyDown
                    }

                    if !layout.quietTiles.isEmpty {
                        QuietSourcesFoldView(
                            tiles: layout.quietTiles,
                            expanded: $quietFoldExpanded,
                            selectedSource: shellLayout != .phone ? selectedSource(for: pane) : nil,
                            appState: appState,
                            onSelect: { openPane(.source($0)) }
                        )
                        .padding(.horizontal, 4)
                    }

                    if appState.shouldShowHomeObsidianDiscovery {
                        LocalObsidianDiscoveryCard(
                            vaults: appState.homeObsidianFoundVaults,
                            onTurnOn: { openPane(.source(.obsidian)) },
                            onDismiss: { appState.dismissObsidianLocalDiscovery() }
                        )
                        .padding(.horizontal, 4)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .onAppear { appState.tilePins?.setHomeVisible(true) }
            .onDisappear { appState.tilePins?.setHomeVisible(false) }
            if appState.canOfferLocalJournal {
                // At wider sizes the visible pane carries the same two choices.
                if shellLayout == .phone {
                    compactLocalJournalFooter.frame(maxWidth: .infinity)
                }
            } else {
                HStack {
                    Spacer()
                    DeckJournalPill(appState: appState) { navigate(.service) }
                    Spacer()
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
        .padding(.top, shellLayout == .full ? 20 : 30)
    }

    private func deckHeaderRow(greetingSize: CGFloat, paused: Bool, pane: ResolvedHomePane) -> some View {
        HStack(alignment: .top, spacing: 10) {
            deckHeaderGreeting(size: greetingSize)
            Spacer(minLength: 8)
            deckHeaderControls(paused: paused, pane: pane)
        }
    }

    private func deckHeaderGreeting(size: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            DeckGreeting(size: size)
            DeckPausedLine(appState: appState)
        }
    }

    @ViewBuilder
    private func deckHeaderControls(paused: Bool, pane: ResolvedHomePane) -> some View {
        if paused, appState.deckPauseControls.resume {
            DeckResumeButton(appState: appState)
        }
        JournalPillButton(pill: appState.journalPill, selected: shellLayout != .phone && pane == .status) {
            openPane(.status)
        }
    }

    /// Compact phone-width Home footer matching Welcome wording (`create your journal` +
    /// `i already have a journal`), kept separate from `localJournalActions` for all other callers.
    var compactLocalJournalFooter: some View {
        VStack(spacing: 6) {
            Button {
                showPairingFlow = false
                navigate(.service)
            } label: {
                Text(MacStrings.macos_local_create()).frame(maxWidth: .infinity)
            }
            .buttonStyle(SetupPrimaryButtonStyle())
            .accessibilityIdentifier(AXID.Deck.journalPill)
            Button {
                showPairingFlow = true
                navigate(.service)
            } label: {
                Text(MacStrings.macos_local_existing()).frame(maxWidth: .infinity)
            }
            .buttonStyle(SetupSecondaryButtonStyle())
        }
        .frame(maxWidth: 320, alignment: .leading)
    }

    /// Journal settings checks for an existing journal before offering to create one.
    var localJournalActions: some View {
        VStack(spacing: 6) {
            Button {
                showPairingFlow = false
                navigate(.service)
            } label: {
                Text(MacStrings.macos_local_create()).frame(maxWidth: .infinity)
            }
            .buttonStyle(SetupPrimaryButtonStyle())
            .accessibilityIdentifier(AXID.Deck.journalPill)
            Button {
                showPairingFlow = true
                navigate(.service)
            } label: {
                Text(MacStrings.macos_local_connect()).frame(maxWidth: .infinity)
            }
            .buttonStyle(SetupSecondaryButtonStyle())
        }
        .frame(maxWidth: 320, alignment: .leading)
    }

    private func selectedSource(for pane: ResolvedHomePane) -> DeckSource? {
        if case .source(let source) = pane { return source }
        return nil
    }

    /// The tile switch. Turning Obsidian on needs a folder, so that opens its page instead.
    /// Turning unpermitted audio or screen on acts immediately ("the permission is the switch"):
    /// opens the source's pane and triggers the native prompt or docked System Settings HUD.
    func switchSource(_ source: DeckSource, on: Bool) {
        if source == .obsidian, on {
            openPane(.source(.obsidian))
            return
        }
        if source == .screenshots, on {
            openPane(.source(.screenshots))
            guard appState.canChooseJournalRange else { return }
            Task { await appState.screenshotSource?.turnOn() }
            return
        }
        if source == .audio || source == .screen {
            if source == .audio, on, !appState.isSnapshot {
                appState.refreshMicrophoneAuthorization()
                _ = appState.refreshSystemAudioAuthorization(notifyChange: false)
            }
            let action = HomeMediaSwitchAction.resolve(
                source: source,
                on: on,
                microphoneGranted: appState.microphoneGranted,
                microphoneCause: appState.microphoneAuthorizationCause,
                systemAudioOn: appState.config.isSystemAudioCaptureEnabled,
                systemAudioGranted: appState.systemAudioGranted,
                systemAudioCause: appState.systemAudioAuthorizationCause,
                screenGranted: appState.screenRecordingGranted,
                screenNeedsRestart: appState.capture.screenRecordingNeedsRestart,
                screenHasPrompted: appState.capture.screenRecordingHasPrompted()
            )
            switch action {
            case .turnOff:
                appState.setDeckSource(source, on: false)
            case .turnOnAlreadyPermitted:
                if source == .audio {
                    appState.capture.clearExplicitStop()
                } else {
                    appState.capture.clearOwnerStop()
                }
                appState.setDeckSource(source, on: true)
            case .openPaneAndRequestMicrophone, .openPaneAndOpenMicrophoneSettings:
                appState.setDeckSource(.audio, on: true)
                openPane(.source(.audio))
                appState.beginGuidedAudioPermissions()
            case .openPaneAndRequestSystemAudio, .openPaneAndOpenSystemAudioSettings:
                appState.setDeckSource(.audio, on: true)
                openPane(.source(.audio))
                appState.beginGuidedSystemAudioPermission()
            case .openPaneOnly:
                appState.setDeckSource(source, on: true)
                openPane(.source(source))
            case .openPaneAndPromptScreenFirstTime:
                appState.setDeckSource(.screen, on: true)
                openPane(.source(.screen))
                screenRecordingPrompted = true
                appState.beginGuidedScreenRecordingPermission(openSettingsImmediately: false)
            case .openPaneAndOpenScreenSettings:
                appState.setDeckSource(.screen, on: true)
                openPane(.source(.screen))
                screenRecordingPrompted = true
                appState.beginGuidedScreenRecordingPermission(openSettingsImmediately: true)
            }
            return
        }
        appState.setDeckSource(source, on: on)
    }

    // MARK: - the cards

    /// One movable card: a source, or a pinned tile. Arranging exists only while tiles are lit, so
    /// with tiles dark the deck is exactly what it was.
    @ViewBuilder
    private func homeCard(_ card: HomeCard, order: [HomeCardKey], arranging: Bool, offline: Bool, pane: ResolvedHomePane) -> some View {
        let key = card.key
        let arrange = arranging ? homeCardArrange(key, order: order) : nil
        switch card {
        case .source(let tile):
            DeckTileView(
                tile: tile,
                peers: peersForTile(tile),
                selected: shellLayout != .phone && pane == .source(tile.source),
                compact: shellLayout == .narrow,
                keyboardFocused: tileFocusFromKeyboard && focusedTile == .source(tile.source),
                arrange: arrange,
                onOpen: { openPane(.source(tile.source)) },
                onSwitch: { on in switchSource(tile.source, on: on) }
            )
            .modifier(HomeCardChrome(keyboardFocused: false, dropTargeted: homeDropTarget == key))
            .modifier(HomeCardContextMenu(arrange: arrange))
            .modifier(HomeCardDragAndDrop(enabled: arranging, key: key, order: order, target: $homeDropTarget, onDrop: moveHomeCard))
            .focusable()
            .focusEffectDisabled()
            .focused($focusedTile, equals: .source(tile.source))
            .onKeyPress(.space) {
                if let on = tile.switchOn, !tile.switchDisabled { switchSource(tile.source, on: !on) }
                return .handled
            }
            .onKeyPress(.return) {
                openPane(.source(tile.source))
                return .handled
            }
        case .tile(let tile):
            HomeTileCardView(
                card: tile,
                offline: offline,
                compact: shellLayout == .narrow,
                keyboardFocused: tileFocusFromKeyboard && focusedTile == .tile(tile.tileID),
                dropTargeted: homeDropTarget == key,
                arrange: arrange,
                onOpen: { openTile(tile) }
            )
            .modifier(HomeCardDragAndDrop(enabled: arranging, key: key, order: order, target: $homeDropTarget, onDrop: moveHomeCard))
            .focusable()
            .focusEffectDisabled()
            .focused($focusedTile, equals: .tile(tile.tileID))
            .onKeyPress(.return) {
                openTile(tile)
                return .handled
            }
            .onKeyPress(.space) {
                openTile(tile)
                return .handled
            }
        }
    }

    private func homeCardArrange(_ key: HomeCardKey, order: [HomeCardKey]) -> HomeCardArrange {
        let index = order.firstIndex(of: key) ?? 0
        var remove: (() -> Void)?
        if case .tile(let id) = key {
            remove = {
                guard let pins = appState.tilePins else { return }
                pins.unpinFailed = false
                Task {
                    if await pins.unpin(tileId: id) == .failed { pins.unpinFailed = true }
                }
            }
        }
        return HomeCardArrange(
            canMoveEarlier: index > 0,
            canMoveLater: index < order.count - 1,
            moveEarlier: { moveHomeCard(key, to: movingHomeCard(key, by: -1, in: order)) },
            moveLater: { moveHomeCard(key, to: movingHomeCard(key, by: 1, in: order)) },
            remove: remove
        )
    }

    private func moveHomeCard(_ key: HomeCardKey, to next: [HomeCardKey]?) {
        guard let next, let position = next.firstIndex(of: key) else { return }
        appState.saveHomeCardOrder(next)
        announceHomeCardMove(position: position + 1, count: next.count)
    }

    /// The card's one action. The tile view shows whatever comes of it, so the result is ignored.
    private func openTile(_ tile: HomeTileCard) {
        Task { _ = await WebTileOpener.shared.open(tileId: tile.tileID, manifestCid: tile.manifestCID, title: tile.title) }
    }

    private func moveTileFocus(_ direction: MoveCommandDirection, order cards: [HomeCardKey]) {
        let order: [DeckTileFocus] = cards.map(DeckTileFocus.init) + [.importTile, .addMore]
        let mapped: DeckFocusDirection
        switch direction {
        case .left: mapped = .left
        case .right: mapped = .right
        case .up: mapped = .up
        case .down: mapped = .down
        @unknown default: return
        }
        focusedTile = moveDeckTileFocus(from: focusedTile, direction: mapped, order: order, columns: shellLayout.deckColumns)
    }

    // MARK: - the pane

    @ViewBuilder
    func paneContent(_ pane: ResolvedHomePane, scrollProxy: ScrollViewProxy) -> some View {
        switch pane {
        case .status:
            statusPane
                .onAppear {
                    appState.markSettingsTabVisited(.status)
                    refreshSetupProbes()
                }
        case .localJournalSetup:
            localJournalSetupPane
        case .importPage:
            DesktopImportPage(
                appState: appState,
                header: AnyView(paneHeader(ImportCopy.title, systemImage: "square.and.arrow.down")),
                openScreenshots: { openPane(.source(.screenshots)) },
                discoveryState: appState.importSource?.discovery,
                discoveryAction: { action, id in
                    await appState.importSource?.discoveryAction(action, id: id)
                },
                openUpdates: { navigate(.updates) },
                journalActions: AnyView(localJournalActions)
            )
        case .addMore:
            DesktopAddMorePane(
                appState: appState,
                header: AnyView(paneHeader(MacStrings.macos_desktopshellviews_addmore())),
                searchQuery: $addMoreSearchQuery,
                onOpenSource: { openPane(.source($0)) },
                onSwitchSource: { source, on in switchSource(source, on: on) },
                onOpenImportPage: { openPane(.importPage) },
                onOpenJournalSettings: { navigate(.service) },
                journalActions: AnyView(localJournalActions)
            )
        case .source(let source):
            sourcePage(source, scrollProxy: scrollProxy)
                .id(source)
        }
    }

    private var localJournalSetupPane: some View {
        VStack(alignment: .leading, spacing: 16) {
            paneHeader(MacStrings.macos_desktop_shared_copy_setupjournalcardheading(), closable: false)
            LocalJournalTwoDoorSetup(
                freshFlowState: freshFlow.state,
                freshStatusColor: freshJournalStatusColor(for: freshFlow.state),
                createAccessibilityID: AXID.Deck.journalPill,
                connectAccessibilityID: nil,
                onCreate: { freshFlow.start() },
                onConnect: {
                    showPairingFlow = true
                    navigate(.service)
                }
            )
        }
    }

    /// A pane's title row. Status has no `×`, because the pane always shows it; at phone width
    /// every pushed page carries `‹ home` above its title instead.
    func paneHeader(_ title: String, systemImage: String? = nil, closable: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if shellLayout == .phone {
                Button {
                    closePane()
                } label: {
                    Text(MacStrings.macos_desktopshellviews_home())
                        .font(.system(size: 13))
                        .foregroundStyle(SetupChromeColor.solOrange)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(MacStrings.macos_desktopshellviews_home2())
                .accessibilityIdentifier(AXID.Deck.paneBack)
            }
            HStack(spacing: 8) {
                if let systemImage {
                    Image(systemName: systemImage).font(.system(size: 16)).accessibilityHidden(true)
                }
                DeckStyle.title(title, 20)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if closable, shellLayout != .phone {
                    Button {
                        closePane()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .semibold))
                            .padding(6)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(MacStrings.macos_desktopshellviews_close())
                    .accessibilityIdentifier(AXID.Deck.paneClose)
                }
            }
        }
    }

    private func peersForTile(_ tile: DeckTile) -> [SharedSourceDevice] {
        tile.source == .obsidian && tile.state == .off ? appState.otherObsidianDevices : []
    }
}

/// Collapsible `running quietly (N)` fold below the visible Home grid for healthy steady background
/// feeders once active sources grow. Faulted sources never appear here.
struct QuietSourcesFoldView: View {
    let tiles: [DeckTile]
    @Binding var expanded: Bool
    let selectedSource: DeckSource?
    let appState: AppState
    let onSelect: (DeckSource) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let state: QuietFoldState = expanded ? .expanded : .collapsed
        let allRunning = tiles.allSatisfy { $0.state == .on }
        let heading = allRunning
            ? MacStrings.macos_deck_quiet_heading(tiles.count)
            : MacStrings.macos_deck_quiet_heading_background(tiles.count)
        let expandHint = allRunning
            ? MacStrings.macos_deck_quiet_a11y_expand()
            : MacStrings.macos_deck_quiet_a11y_expand_background()
        let collapseHint = allRunning
            ? MacStrings.macos_deck_quiet_a11y_collapse()
            : MacStrings.macos_deck_quiet_a11y_collapse_background()
        VStack(alignment: .leading, spacing: 0) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                        .frame(width: 12)
                        .accessibilityHidden(true)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { headingAndSources(heading) }
                        VStack(alignment: .leading, spacing: 2) { headingAndSources(heading) }
                    }
                    Spacer(minLength: 6)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(heading)
            .accessibilityHint(expanded ? collapseHint : expandHint)
            .accessibilityIdentifier(AXID.Deck.quietFoldToggle)
            .overlay(alignment: .topLeading) {
                AXStateCompanion(id: AXID.Deck.quietFoldState, value: state.axToken)
            }

            if expanded {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    let totals = appState.sourceTotalsView
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(tiles, id: \.source) { tile in
                            Divider()
                                .overlay(SetupChromeColor.hairline(for: scheme))
                            quietRow(tile, totals: totals, now: context.date)
                        }
                    }
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(SetupChromeColor.card(for: scheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(SetupChromeColor.hairline(for: scheme), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func headingAndSources(_ heading: String) -> some View {
        Text(heading)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(SetupChromeColor.ink(for: scheme))
        if !expanded {
            Text(tiles.map(\.source.label).joined(separator: " · "))
                .font(.system(size: 11.5))
                .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                .lineLimit(2)
        }
    }

    private func quietRow(_ tile: DeckTile, totals: SourceTotals.View?, now: Date) -> some View {
        let isSelected = selectedSource == tile.source
        let freshness = sourceTotalFacts(totals, source: tile.source, now: now)?.lastTakenIn ?? tile.subline
        return Button {
            onSelect(tile.source)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: tile.source.systemImage)
                    .font(.system(size: 13))
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                    .frame(width: 18)
                    .accessibilityHidden(true)
                Text(tile.source.label)
                    .font(DeckStyle.name(13.5))
                    .foregroundStyle(SetupChromeColor.ink(for: scheme))
                    .lineLimit(1)
                Spacer(minLength: 8)
                if let freshness, !freshness.isEmpty {
                    Text(freshness)
                        .font(.system(size: 11))
                        .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                DeckStateLine(state: tile.state)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(isSelected ? SetupChromeColor.orangeWash(for: scheme) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tile.source.label)
        .accessibilityValue(tile.accessibilityValue)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(AXID.Deck.quietRow(tile.source))
    }
}

/// Calm dismissible local discovery card shown on Home when an Obsidian vault is detected on this
/// Mac and Obsidian is not yet configured here or on another paired device.
struct LocalObsidianDiscoveryCard: View {
    let vaults: [ObsidianFoundVault]
    let onTurnOn: () -> Void
    let onDismiss: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: DeckSource.obsidian.systemImage)
                .font(.system(size: 16))
                .foregroundStyle(SetupChromeColor.orangeText(for: scheme))
                .frame(width: 22)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(MacStrings.macos_deck_discovery_eyebrow())
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                Text(DeckSource.obsidian.label)
                    .font(DeckStyle.name(15))
                    .foregroundStyle(SetupChromeColor.ink(for: scheme))
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                Button(action: onTurnOn) {
                    Text(MacStrings.macos_deck_discovery_turnon())
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(SetupChromeColor.primaryLabel)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(SetupChromeColor.solOrange)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(AXID.Deck.obsidianDiscoveryTurnOn)

                Button(action: onDismiss) {
                    Text(MacStrings.macos_desktop_shared_copy_deferchoice())
                        .font(.system(size: 12))
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(AXID.Deck.obsidianDiscoveryDismiss)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(SetupChromeColor.card(for: scheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(SetupChromeColor.hairline(for: scheme), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AXID.Deck.obsidianDiscoveryCard)
    }

    private var subtitle: String {
        if vaults.count == 1, let first = vaults.first {
            return MacStrings.macos_deck_discovery_obsidian_one(first.name)
        }
        return MacStrings.macos_deck_discovery_obsidian_many_plural(vaults.count)
    }
}

/// `add more` on the deck: dotted, with the category as its sub-line.
struct AddMoreTile: View {
    var selected = false
    var compact = false
    var keyboardFocused = false
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    Image(systemName: "plus")
                        .font(.system(size: 15))
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                        .accessibilityHidden(true)
                    if compact { name }
                }
                if !compact {
                    Spacer(minLength: 8)
                    name
                }
                Text(MacStrings.macos_desktop_shared_app_sourcestitle())
                    .font(.system(size: 11))
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
            }
            .frame(maxWidth: .infinity, minHeight: compact ? 66 : 104, maxHeight: .infinity, alignment: .topLeading)
            .padding(compact ? 11 : 13)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        SetupChromeColor.card(for: scheme).opacity(
                            scheme == .dark ? (selected ? 0.34 : 0.14) : (selected ? 0.82 : 0.62)
                        )
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(selected ? SetupChromeColor.solOrange : SetupChromeColor.hairline2(for: scheme),
                        style: StrokeStyle(lineWidth: selected ? 2 : 1, dash: selected ? [] : [4, 3]))
        )
        .overlay {
            if keyboardFocused {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .stroke(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 3)
                    .padding(-3)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityLabel(MacStrings.macos_desktopshellviews_addmoresources())
        .accessibilityIdentifier(AXID.Deck.addMore)
    }

    private var name: some View {
        DeckStyle.title(MacStrings.macos_desktopshellviews_addmore(), compact ? 16 : 17)
            .foregroundStyle(SetupChromeColor.ink(for: scheme))
    }
}

/// The pane's ground: the warm sheet, flat.
struct DeckPaneGround: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View { SetupChromeColor.sheet(for: scheme) }
}

/// Shared warm two-door journal setup used on the unpaired wide Home right pane (at 0 waiting)
/// and in `your journal` settings when no local journal is discovered.
struct LocalJournalTwoDoorSetup: View {
    let freshFlowState: FreshJournalState
    let freshStatusColor: Color
    let createAccessibilityID: String?
    let connectAccessibilityID: String?
    let onCreate: () -> Void
    let onConnect: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // journal-mark.md section 4.3 — generic paper-backed mark ("your · journal").
            JournalMarkView(mark: nil)

            Text(MacStrings.macos_local_waiting())
                .font(.callout)
                .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                .fixedSize(horizontal: false, vertical: true)

            doorCard {
                Text(MacStrings.macos_local_doorcreate())
                    .font(DeckStyle.name(15))
                    .foregroundStyle(SetupChromeColor.ink(for: scheme))

                createButton

                if freshFlowState != .idle {
                    Text(freshFlowState.ownerStatusMessage)
                        .font(.caption)
                        .foregroundStyle(freshStatusColor)
                        .fixedSize(horizontal: false, vertical: true)
                    if freshFlowState.offersJournalAppDownload {
                        JournalAppDownloadLink()
                    }
                }
            }

            doorCard {
                Text(MacStrings.macos_local_doorhaveone())
                    .font(DeckStyle.name(15))
                    .foregroundStyle(SetupChromeColor.ink(for: scheme))

                Text(MacStrings.macos_local_doorhaveonesub())
                    .font(.caption)
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                    .fixedSize(horizontal: false, vertical: true)

                connectButton
            }
        }
        .frame(maxWidth: 420, alignment: .leading)
    }

    @ViewBuilder
    private var createButton: some View {
        let button = Button(action: onCreate) {
            Text(MacStrings.macos_local_create()).frame(maxWidth: .infinity)
        }
        .buttonStyle(SetupPrimaryButtonStyle())
        .disabled(freshFlowState.isBusy)

        if let id = createAccessibilityID {
            button.accessibilityIdentifier(id)
        } else {
            button
        }
    }

    @ViewBuilder
    private var connectButton: some View {
        let button = Button(action: onConnect) {
            Text(MacStrings.macos_settings_connect()).frame(maxWidth: .infinity)
        }
        .buttonStyle(SetupSecondaryButtonStyle())

        if let id = connectAccessibilityID {
            button.accessibilityIdentifier(id)
        } else {
            button
        }
    }

    private func doorCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(SetupChromeColor.card(for: scheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(SetupChromeColor.hairline(for: scheme), lineWidth: 1)
        )
    }
}
