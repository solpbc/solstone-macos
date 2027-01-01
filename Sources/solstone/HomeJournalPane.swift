// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import JournalMarkKit
import SetupChrome
import SwiftUI

/// Home's pane about the journal: the invitation, what's waiting for it, and what's left to go in.
struct HomeJournalPane: View {
    let stage: HomeJournalStage
    /// Nil draws the stand-in: before there's a journal, or until its own mark is known.
    let mark: JournalMark?
    /// Only a matched mark lets the pane say this is their journal.
    let isCompared: Bool
    let waiting: [StatusWaitingSource: Int]
    /// The most that has been waiting since the journal connected, for the bar to measure against.
    let most: Int
    let onCreate: () -> Void
    let onConnect: () -> Void
    let onOpen: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            JournalMarkView(mark: mark, isConfirmed: isCompared)
            DeckStyle.title(heading, 22)
                .accessibilityAddTraits(.isHeader)
            switch stage {
            case .invite:
                line(MacStrings.macos_local_homeinvite())
                doors
            case .waiting:
                sources
                line(MacStrings.macos_local_homewaitingline())
                doors
            case .connecting:
                ProgressView().controlSize(.small).accessibilityHidden(true)
                openButton
            case .connected(left: 0):
                openButton
            case .connected(let left), .filling(let left):
                ProgressView(value: Double(max(0, most - left)), total: Double(max(most, 1)))
                    .tint(SetupChromeColor.solOrange)
                    .accessibilityHidden(true)
                if left > 0 { line(MacStrings.macos_local_homeleft(left)) }
                openButton
            }
        }
        .frame(maxWidth: 420, alignment: .leading)
    }

    private var heading: String {
        switch stage {
        case .invite: MacStrings.macos_local_home()
        case .waiting(let count): MacStrings.macos_local_homewaiting(count)
        case .connecting: MacStrings.macos_app_setupconnectingtoyourjournal()
        case .connected: MacStrings.macos_local_homeconnected()
        case .filling: MacStrings.macos_local_homefilling()
        }
    }

    private func line(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(SetupChromeColor.softInk(for: scheme))
            .fixedSize(horizontal: false, vertical: true)
    }

    /// In the tiles' order, so audio comes before screen.
    private var waitingSources: [StatusWaitingSource] {
        let first: [StatusWaitingSource] = [.audio, .screen]
        return (first + StatusWaitingSource.allCases.filter { !first.contains($0) }).filter { (waiting[$0] ?? 0) > 0 }
    }

    private var sources: some View {
        VStack(spacing: 0) {
            ForEach(waitingSources, id: \.self) { source in
                HStack(spacing: 8) {
                    Image(systemName: source.systemImage).frame(width: 18).accessibilityHidden(true)
                    Text(source.label)
                    Spacer()
                    Text(MacStrings.number(waiting[source] ?? 0)).monospacedDigit()
                }
                .font(.callout)
                .foregroundStyle(SetupChromeColor.ink(for: scheme))
                .padding(.vertical, 7)
                .overlay(alignment: .bottom) { SetupChromeColor.hairline(for: scheme).frame(height: 1) }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var doors: some View {
        VStack(spacing: 6) {
            Button(action: onCreate) {
                Text(MacStrings.macos_local_create()).frame(maxWidth: .infinity)
            }
            .buttonStyle(SetupPrimaryButtonStyle())
            .accessibilityIdentifier(AXID.Deck.journalPill)
            Button(action: onConnect) {
                Text(MacStrings.macos_local_existing()).frame(maxWidth: .infinity)
            }
            .buttonStyle(SetupSecondaryButtonStyle())
        }
        .frame(maxWidth: 320)
    }

    private var openButton: some View {
        Button(action: onOpen) {
            Text(MacStrings.macos_desktop_shared_copy_setupopenyourjournal()).frame(maxWidth: .infinity)
        }
        .buttonStyle(SetupPrimaryButtonStyle())
        .accessibilityIdentifier(AXID.Deck.journalOpen)
        .frame(maxWidth: 320)
    }
}

/// The same case at phone width, in one row above the tiles, where there's no pane to make it.
struct JournalWaitingRow: View {
    let count: Int
    let onCreate: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DeckStyle.title(MacStrings.macos_local_homewaiting(count), 15)
                .foregroundStyle(SetupChromeColor.ink(for: scheme))
            Button(action: onCreate) {
                Text(MacStrings.macos_local_create()).frame(maxWidth: .infinity)
            }
            .buttonStyle(SetupPrimaryButtonStyle())
            .accessibilityIdentifier(AXID.Deck.journalPill)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(SetupChromeColor.card(for: scheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(SetupChromeColor.hairline(for: scheme), lineWidth: 1)
        )
    }
}
