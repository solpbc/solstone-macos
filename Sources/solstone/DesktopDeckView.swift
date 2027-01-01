// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import JournalMarkKit
import SetupChrome
import SolstoneCore
import SwiftUI

/// The deck's ground and face: the phone's warm ground in both appearances, Comfortaa for
/// names, the system face for everything read, sol orange as the one accent.
enum DeckStyle {
    static let nameFont = "Comfortaa-Bold"
    /// A fault's ink: dark red on the light ground, a lighter red on the dark one, so both read.
    static let attentionInk = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 1.0, green: 0.48, blue: 0.42, alpha: 1)
            : NSColor(srgbRed: 0.70, green: 0.16, blue: 0.13, alpha: 1)
    })

    static func name(_ size: CGFloat) -> Font { .custom(nameFont, size: size) }

    /// A name or headline that can wrap.
    static func title(_ text: String, _ size: CGFloat) -> some View {
        Text(text)
            .font(name(size))
            .lineSpacing(JournalMarkFont.lineSpacing(for: text, size: size))
    }
}

/// One source's tile: name, glyph, state word, sub-line, and a switch where the Mac can start
/// and stop it. The tile opens the source's page; the switch is its own control beside it.
/// Compact puts the name beside the glyph, so the deck fits the narrower window without scrolling.
struct DeckTileView: View {
    let tile: DeckTile
    var peers: [SharedSourceDevice] = []
    var selected = false
    var compact = false
    /// Drawn only when focus came from the keyboard, at the card's own radius.
    var keyboardFocused = false
    /// The moves this card offers as accessibility actions, while tiles are lit.
    var arrange: HomeCardArrange?
    let onOpen: () -> Void
    let onSwitch: (Bool) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if peers.isEmpty {
            card(at: .now)
        } else {
            TimelineView(.everyMinute) { context in card(at: context.date) }
        }
    }

    private func card(at now: Date) -> some View {
        ZStack(alignment: .topTrailing) {
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 7) {
                        Image(systemName: tile.source.systemImage)
                            .font(.system(size: 15))
                            .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                            .accessibilityHidden(true)
                        if compact {
                            Text(tile.source.label)
                                .font(DeckStyle.name(16))
                                .foregroundStyle(SetupChromeColor.ink(for: scheme))
                                .lineLimit(1)
                        }
                    }
                    .padding(.trailing, compact && tile.switchOn != nil ? 44 : 0)
                    if !compact {
                        Spacer(minLength: 8)
                        DeckStyle.title(tile.source.label, 17)
                            .foregroundStyle(SetupChromeColor.ink(for: scheme))
                    }
                    if let peer = peers.first {
                        SharedSourceHeading(count: peers.count)
                        Text(peer.tileLine(at: now))
                            .font(.system(size: 11))
                            .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        DeckStateLine(state: tile.state)
                    }
                    if peers.isEmpty, let subline = tile.subline {
                        Text(subline)
                            .font(.system(size: 11))
                            .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: compact ? 66 : 104, maxHeight: .infinity, alignment: .topLeading)
                .padding(compact ? 11 : 13)
                .contentShape(RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(tile.source.label)
            .accessibilityValue(peers.first.map { MacStrings.macos_shared_sa12(peers.count) + ". " + $0.summary(at: now) } ?? tile.accessibilityValue)
            .accessibilityIdentifier(AXID.Deck.tile(tile.source))
            .modifier(HomeCardArrangeActions(arrange: arrange))
            .overlay(alignment: .topLeading) {
                AXStateCompanion(id: AXID.Deck.tileState(tile.source), value: tile.state.axToken)
            }

            if let on = tile.switchOn {
                Toggle(tile.source.label, isOn: Binding(get: { on }, set: onSwitch))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .tint(SetupChromeColor.solOrange)
                    .controlSize(.small)
                    .disabled(tile.switchDisabled)
                    .padding(11)
                    .accessibilityLabel(tile.source.label)
                    .accessibilityIdentifier(AXID.Deck.tileSwitch(tile.source))
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(SetupChromeColor.card(for: scheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(selected ? SetupChromeColor.solOrange : SetupChromeColor.hairline(for: scheme), lineWidth: selected ? 2 : 1)
        )
        .overlay {
            if keyboardFocused {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .stroke(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 3)
                    .padding(-3)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// The state word with its mark: a filled dot for on, two bars for paused, a diamond for a
/// fault, a ring for anything not yet running.
struct DeckStateLine: View {
    let state: DeckStateWord
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 5) {
            mark
                .accessibilityHidden(true)
            Text(state.word)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ink)
        }
    }

    private var ink: Color {
        switch state {
        case .needsAttention: return DeckStyle.attentionInk
        case .readyToSetUp: return SetupChromeColor.orangeText(for: scheme)
        case .off: return SetupChromeColor.softInk(for: scheme)
        default: return SetupChromeColor.ink(for: scheme)
        }
    }

    @ViewBuilder private var mark: some View {
        switch state {
        case .on:
            Circle().fill(SetupChromeColor.solOrange).frame(width: 7, height: 7)
        case .paused:
            HStack(spacing: 2) {
                Rectangle().frame(width: 2, height: 8)
                Rectangle().frame(width: 2, height: 8)
            }
            .foregroundStyle(SetupChromeColor.softInk(for: scheme))
        case .needsAttention:
            Rectangle().fill(DeckStyle.attentionInk).frame(width: 6, height: 6).rotationEffect(.degrees(45))
        case .readyToSetUp:
            Circle().stroke(SetupChromeColor.orangeText(for: scheme), lineWidth: 1.2).frame(width: 7, height: 7)
        case .off, .settingUp, .checking:
            Circle().stroke(SetupChromeColor.faintInk(for: scheme), lineWidth: 1.2).frame(width: 7, height: 7)
        }
    }
}

/// Pulsing sol-orange dot for active syncing (static filled orange under Reduce Motion).
struct SyncingPulseDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dimmed = false

    var body: some View {
        Circle()
            .fill(SetupChromeColor.solOrange)
            .frame(width: 7, height: 7)
            .opacity(reduceMotion ? 1.0 : (dimmed ? 0.35 : 1.0))
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                    dimmed = true
                }
            }
            .onChange(of: reduceMotion) { _, reduced in
                if reduced {
                    withAnimation(nil) { dimmed = false }
                } else {
                    withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                        dimmed = true
                    }
                }
            }
    }
}

/// The status pill: whether what was taken in reached the journal. Never a source's state.
struct JournalPillButton: View {
    let pill: JournalPill
    /// Something is here that the pill's count leaves out, so the dot can't be green.
    var holdsUncounted = false
    var selected = false
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let lead = DesktopStatusLeadPresentation.resolve(
            pill,
            holdsUncountedMemories: holdsUncounted
        )
        Button(action: action) {
            HStack(spacing: 6) {
                if lead.showsCaughtUpPillDot {
                    Circle().fill(SetupChromeColor.successDot(for: scheme)).frame(width: 7, height: 7)
                } else if pill.shouldPulse {
                    SyncingPulseDot()
                } else if case .readyToReview = pill {
                    ZStack {
                        Circle()
                            .stroke(SetupChromeColor.orangeText(for: scheme), lineWidth: 1.5)
                            .frame(width: 9, height: 9)
                        Circle()
                            .fill(SetupChromeColor.solOrange)
                            .frame(width: 3.5, height: 3.5)
                    }
                } else {
                    Circle().stroke(SetupChromeColor.softInk(for: scheme), lineWidth: 1.2).frame(width: 7, height: 7)
                }
                Text(pill.text)
                    .font(.system(size: 12))
                    .foregroundStyle(SetupChromeColor.ink(for: scheme))
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(Capsule().fill(SetupChromeColor.card(for: scheme)))
            .overlay(Capsule().stroke(selected ? SetupChromeColor.solOrange : SetupChromeColor.hairline(for: scheme), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(pill.text)
        .accessibilityIdentifier(AXID.Deck.pill)
        .overlay(alignment: .topLeading) {
            AXStateCompanion(id: AXID.Deck.pillState, value: pill.axToken)
        }
    }
}

/// The header's one button while paused. Pause itself lives only in the menu bar menu.
struct DeckResumeButton: View {
    let appState: AppState

    var body: some View {
        Button {
            appState.pauseManager.resume()
        } label: {
            Text(MacStrings.macos_desktop_shared_setup_wizardpausefailure2())
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(SetupChromeColor.primaryLabel)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Capsule().fill(SetupChromeColor.solOrange))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(AXID.Deck.resume)
    }
}

/// The time-left line while paused, refreshed with the pause manager's own tick. Its room is there
/// whether or not anything is paused.
struct DeckPausedLine: View {
    let appState: AppState
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let _ = appState.pauseManager.refreshTick
        let state = appState.pauseManager.pauseState
        if let line = pausedTimeLeftLine(isPaused: state.isPaused, remaining: state.timeRemaining(at: Date())) {
            Text(line)
                .font(.system(size: 12))
                .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                .accessibilityIdentifier(AXID.Deck.pausedLine)
        } else {
            // The line's room is kept, so the deck doesn't move when a pause starts or ends.
            Text(" ")
                .font(.system(size: 12))
                .hidden()
                .accessibilityHidden(true)
        }
    }
}

/// The journal at the foot: its mark and words, and the way in. With no journal it shows the
/// generic mark, which says "your · journal". Light, it sits on the mark's own card; dark, on the
/// deck's dark card, as windows and linux draw it.
struct DeckJournalPill: View {
    let appState: AppState
    let fallback: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let mark = appState.confirmedMark
        Button {
            if appState.canOpenJournal {
                appState.requestOpenJournal(.root)
            } else {
                fallback()
            }
        } label: {
            let dark = scheme == .dark
            JournalMarkInlineView(
                mark: mark,
                wordInk: dark ? SetupChromeColor.ink(for: scheme) : nil,
                dotInk: dark ? SetupChromeColor.faintInk(for: scheme) : nil
            )
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(dark ? SetupChromeColor.card(for: scheme) : JournalMarkInlineView.cardFill))
                .overlay(Capsule().stroke(dark ? SetupChromeColor.hairline(for: scheme) : JournalMarkInlineView.cardBorder, lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(MacStrings.macos_desktop_shared_copy_setupjournalcardheading())
        .accessibilityIdentifier(AXID.Deck.journalPill)
    }
}

/// The greeting band, refreshed each minute.
struct DeckGreeting: View {
    var size: CGFloat = 26
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        TimelineView(.everyMinute) { context in
            Text(deckGreeting(forHour: Calendar.current.component(.hour, from: context.date)))
                .font(DeckStyle.name(size))
                .foregroundStyle(SetupChromeColor.ink(for: scheme))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .accessibilityAddTraits(.isHeader)
        }
    }
}
