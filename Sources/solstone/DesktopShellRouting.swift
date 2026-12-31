// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import SolstoneCore
import SwiftUI

/// The window's sidebar. Raw values are the sidebar's accessibility ids, kept from
/// the panes these rows replace so automation that knew `service` and `updates` still finds them.
enum ShelfRow: String, CaseIterable, Hashable, Sendable {
    case home = "home"
    case service = "service"
    case glow = "glow"
    case observer = "observer"
    case updates = "updates"
    case help = "help"
}

/// What opens in the one pane beside the deck.
enum HomePane: Hashable, Sendable {
    case status
    case source(DeckSource)
    case importPage
    case addMore
}

/// What the right-hand pane beside the Home deck actually renders.
enum ResolvedHomePane: Hashable, Sendable {
    case status
    case journal(HomeJournalStage)
    case source(DeckSource)
    case importPage
    case addMore
}

extension ResolvedHomePane {
    /// The same for every stage of the journal's pane.
    var scrollIdentity: ResolvedHomePane {
        if case .journal = self { return .journal(.invite) }
        return self
    }
}

/// What Home's pane says about the journal, from no journal yet to a first one with nothing waiting.
enum HomeJournalStage: Hashable, Sendable {
    /// Never paired, with nothing waiting.
    case invite
    /// Never paired, with memories waiting on this Mac.
    case waiting(Int)
    /// The first journal is paired, and this Mac is reaching it.
    case connecting
    /// Connected, with nothing moving right now. At zero the pane says only that it's connected: a
    /// memory can leave the queue without going in.
    case connected(left: Int)
    /// What waited is on its way in.
    case filling(left: Int)
}

/// The journal's own pane, or nil when Status has something more useful to say: an ordinary paired
/// Mac, a count that can't be read, or anything that stops the memories going in.
func deriveHomeJournalStage(isNeverPairedLocalOnly: Bool, pill: JournalPill, firstFill: Bool) -> HomeJournalStage? {
    if isNeverPairedLocalOnly {
        switch pill {
        case .notPaired: return .invite
        case .localWaiting(let count?): return .waiting(count)
        default: return nil
        }
    }
    guard firstFill else { return nil }
    switch pill {
    case .connecting: return .connecting
    case .waiting(let left): return .connected(left: left)
    case .syncing(let left): return .filling(left: left)
    case .connected: return .connected(left: 0)
    default: return nil
    }
}

/// What waited for this Mac's first journal, while it goes in.
struct FirstJournalFill: Equatable {
    let journal: PairingIdentityRead
    /// The most that has been waiting since the journal connected.
    var most: Int
    /// The queue has emptied once, so the next new memory is an ordinary one.
    var emptied = false

    /// The next step for what the journal's pill says now, or nil once it's over.
    func advanced(pill: JournalPill, pending: Int) -> FirstJournalFill? {
        var next = self
        switch pill {
        case .connecting: break
        // An import to review, or one that needs something, isn't in the queue, so it doesn't hold this open.
        case .connected, .readyToReview, .connectedHeld: next.emptied = true
        default:
            if emptied { return nil }
            next.most = max(most, pending)
        }
        return next
    }
}

/// Resolves the active right-hand pane on Home. With nothing chosen it's the journal's pane while
/// there is one, and Status otherwise. An explicit choice, Status included, always wins.
func resolveHomePane(
    explicit: HomePane?,
    visibleSources: Set<DeckSource>,
    journalStage: HomeJournalStage?
) -> ResolvedHomePane {
    let defaultPane = journalStage.map(ResolvedHomePane.journal) ?? .status
    guard let explicit else { return defaultPane }
    switch explicit {
    case .status:
        return .status
    case .importPage:
        return .importPage
    case .addMore:
        return .addMore
    case .source(let source):
        return visibleSources.contains(source) ? .source(source) : defaultPane
    }
}

/// Where a request to open the window lands.
struct ShellRoute: Equatable {
    var shelf: ShelfRow
    var pane: HomePane?

    init(shelf: ShelfRow, pane: HomePane?) {
        self.shelf = shelf
        self.pane = pane
    }

    @MainActor
    init(tab: SettingsView.Tab, appState: AppState) {
        let screenMissing = appState.config.isScreenCaptureEnabled && !appState.screenRecordingGranted
        let audioMissing = appState.config.isMicrophoneCaptureEnabled
            && (!appState.microphoneGranted || (appState.config.isSystemAudioCaptureEnabled && !appState.systemAudioGranted))
        self.init(tab: tab, screenPermissionMissing: screenMissing, microphonePermissionMissing: audioMissing)
    }

    init(tab: SettingsView.Tab, screenPermissionMissing: Bool, microphonePermissionMissing: Bool) {
        switch tab {
        case .home, .sources: (shelf, pane) = (.home, nil)
        case .status: (shelf, pane) = (.home, .status)
        case .microphones: (shelf, pane) = (.home, .source(.audio))
        case .privacy: (shelf, pane) = (.home, .source(.screen))
        case .permissions:
            if !screenPermissionMissing && microphonePermissionMissing {
                (shelf, pane) = (.home, .source(.audio))
            } else {
                (shelf, pane) = (.home, .source(.screen))
            }
        case .service: (shelf, pane) = (.service, nil)
        case .observer: (shelf, pane) = (.observer, nil)
        case .updates: (shelf, pane) = (.updates, nil)
        case .help: (shelf, pane) = (.help, nil)
        }
    }
}

extension SettingsView.Tab {
    /// The route strings menus, notifications and other windows have always written.
    init?(legacyRoute: String) {
        switch legacyRoute {
        case "home": self = .home
        case "observer", "general": self = .observer
        case "permissions": self = .permissions
        case "service", "journal": self = .service
        case "sources": self = .sources
        case "microphones": self = .microphones
        case "privacy": self = .privacy
        case "help": self = .help
        case "status": self = .status
        case "updates": self = .updates
        default: return nil
        }
    }
}

extension SettingsView {
    /// Every in-window jump goes through here, so a legacy place always opens its new home.
    func navigate(_ tab: Tab) {
        let route = ShellRoute(tab: tab, appState: appState)
        shelf = route.shelf
        homePane = route.pane
    }

    /// The page that holds the left-out lists is showing. Websites live on screen and browsers;
    /// private windows on screen.
    var leftOutShowing: Bool {
        shelf == .home && Self.paneHoldsLeftOut(homePane)
    }

    static func paneHoldsLeftOut(_ pane: HomePane?) -> Bool {
        pane == .source(.screen) || pane == .source(.browsers)
    }

    @ViewBuilder
    func shelfLabel(
        _ title: String,
        row: ShelfRow,
        systemImage: String,
        badge: SidebarBadgeState = .blank,
        doneAccessibilityLabel: String = UICopy.SETTINGS_TAB_DONE_A11Y
    ) -> some View {
        let label = Label(title, systemImage: systemImage)
        Group {
            switch badge {
            case .blank:
                label
                    .accessibilityIdentifier(AXID.Settings.Sidebar.row(row))
            case .attention:
                HStack {
                    label
                    Spacer()
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(SolstoneColors.solOrange)
                        .accessibilityHidden(true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(title), \(UICopy.SETTINGS_TAB_ATTENTION_A11Y)")
                .accessibilityIdentifier(AXID.Settings.Sidebar.row(row))
            case .done:
                HStack {
                    label
                    Spacer()
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(doneAccessibilityLabel)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(title), \(doneAccessibilityLabel)")
                .accessibilityIdentifier(AXID.Settings.Sidebar.row(row))
            }
        }
        .overlay(alignment: .topLeading) {
            AXStateCompanion(id: AXID.Settings.Sidebar.rowState(row), value: badge.axToken)
        }
        .tag(row)
    }
}
