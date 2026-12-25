// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import ImageIO
import SetupChrome
import SwiftUI

/// What a card on `home` can do to its place: one step earlier or later, and for a pinned tile,
/// leave `home`. The same moves sit in the right-click menu and the accessibility actions.
struct HomeCardArrange {
    var canMoveEarlier: Bool
    var canMoveLater: Bool
    var moveEarlier: () -> Void
    var moveLater: () -> Void
    /// Pinned tiles only.
    var remove: (() -> Void)?
}

/// A pinned tile on `home`: the package's glyph, its title, where it came from, and `↗` where a
/// source has its switch, so a tile never looks like something you turn on. No preview, and never
/// anything from the journal. The whole card is the button.
struct HomeTileCardView: View {
    let card: HomeTileCard
    var offline = false
    var compact = false
    var keyboardFocused = false
    var dropTargeted = false
    var arrange: HomeCardArrange?
    let onOpen: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: compact ? .center : .top, spacing: 8) {
                    TileGlyphChip(glyph: card.glyph, offline: offline)
                    if compact { title(16) }
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                        .opacity(offline ? 0.45 : 1)
                        .padding(.top, compact ? 0 : 2)
                        .accessibilityHidden(true)
                }
                if !compact {
                    Spacer(minLength: 8)
                    title(17)
                }
                if let line = offline ? MacStrings.macos_deck_tile_offline() : card.origin {
                    Text(line)
                        .font(.system(size: 11))
                        .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, minHeight: compact ? 66 : 104, maxHeight: .infinity, alignment: .topLeading)
            .padding(compact ? 11 : 13)
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tileCardAccessibilityLabel(card, offline: offline))
        .accessibilityHint(offline ? "" : MacStrings.macos_deck_tile_a11y_hint())
        .accessibilityIdentifier(AXID.Deck.homeTile(card.tileID))
        .modifier(HomeCardArrangeActions(arrange: arrange))
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(SetupChromeColor.card(for: scheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(SetupChromeColor.hairline(for: scheme), lineWidth: 1)
        )
        .modifier(HomeCardChrome(keyboardFocused: keyboardFocused, dropTargeted: dropTargeted))
        .modifier(HomeCardContextMenu(arrange: arrange))
    }

    private func title(_ size: CGFloat) -> some View {
        Text(card.title)
            .font(DeckStyle.name(size))
            .foregroundStyle(offline ? SetupChromeColor.softInk(for: scheme) : SetupChromeColor.ink(for: scheme))
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The 34 pt chip: the package's icon, its letter on its own colours, or its letter on the neutral
/// chip. Offline it goes grey and faint.
struct TileGlyphChip: View {
    let glyph: TileGlyph
    var offline = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        // Grey is drawn into the pixels and colours rather than filtered on top, so it holds in every
        // renderer.
        chip
            .frame(width: 34, height: 34)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .opacity(offline ? 0.55 : 1)
            .accessibilityHidden(true)
    }

    @ViewBuilder private var chip: some View {
        switch glyph {
        case .image(let data):
            if let image = offline ? grayscaleImage(data) : NSImage(data: data) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
            } else {
                neutral("?")
            }
        case .letter(let letter, let ink, let ground):
            ZStack {
                color(ground)
                Text(letter)
                    .font(DeckStyle.name(17))
                    .foregroundStyle(color(ink))
            }
        case .neutralLetter(let letter):
            neutral(letter)
        }
    }

    private func neutral(_ letter: String) -> some View {
        ZStack {
            SetupChromeColor.sheet(for: scheme)
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(SetupChromeColor.hairline(for: scheme), lineWidth: 1)
            Text(letter)
                .font(DeckStyle.name(17))
                .foregroundStyle(SetupChromeColor.ink(for: scheme))
        }
    }

    private func color(_ value: TileColor) -> Color {
        if offline {
            let grey = 0.2126 * value.red + 0.7152 * value.green + 0.0722 * value.blue
            return Color(.sRGB, red: grey, green: grey, blue: grey, opacity: 1)
        }
        return Color(.sRGB, red: value.red, green: value.green, blue: value.blue, opacity: 1)
    }

    private func grayscaleImage(_ data: Data) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
              ) else { return NSImage(data: data) }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let grey = context.makeImage() else { return NSImage(data: data) }
        return NSImage(cgImage: grey, size: NSSize(width: image.width, height: image.height))
    }
}

/// The right-click menu every movable card shares.
struct HomeCardMenu: View {
    let arrange: HomeCardArrange?

    var body: some View {
        if let arrange {
            Button(MacStrings.macos_deck_tile_menu_earlier(), action: arrange.moveEarlier)
                .disabled(!arrange.canMoveEarlier)
            Button(MacStrings.macos_deck_tile_menu_later(), action: arrange.moveLater)
                .disabled(!arrange.canMoveLater)
            if let remove = arrange.remove {
                Divider()
                Button(MacStrings.macos_deck_tile_menu_unpin(), action: remove)
            }
        }
    }
}

/// The menu, only where there is something to arrange: with tiles dark a card has no menu at all.
struct HomeCardContextMenu: ViewModifier {
    let arrange: HomeCardArrange?

    func body(content: Content) -> some View {
        if arrange != nil {
            content.contextMenu { HomeCardMenu(arrange: arrange) }
        } else {
            content
        }
    }
}

/// The same moves as named accessibility actions, so nobody has to drag.
struct HomeCardArrangeActions: ViewModifier {
    let arrange: HomeCardArrange?

    func body(content: Content) -> some View {
        if let arrange {
            content
                .accessibilityAction(named: Text(MacStrings.macos_deck_tile_menu_earlier())) {
                    if arrange.canMoveEarlier { arrange.moveEarlier() }
                }
                .accessibilityAction(named: Text(MacStrings.macos_deck_tile_menu_later())) {
                    if arrange.canMoveLater { arrange.moveLater() }
                }
                .modifier(RemoveFromHomeAction(remove: arrange.remove))
        } else {
            content
        }
    }
}

private struct RemoveFromHomeAction: ViewModifier {
    let remove: (() -> Void)?

    func body(content: Content) -> some View {
        if let remove {
            content.accessibilityAction(named: Text(MacStrings.macos_deck_tile_menu_unpin()), remove)
        } else {
            content
        }
    }
}

/// The keyboard ring, and the dashed orange slot where a dragged card will land.
struct HomeCardChrome: ViewModifier {
    var keyboardFocused: Bool
    var dropTargeted: Bool

    func body(content: Content) -> some View {
        content
            .overlay {
                if dropTargeted {
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .stroke(SetupChromeColor.solOrange, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                        .padding(-4)
                        .accessibilityHidden(true)
                }
            }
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

/// Says where a card landed, for VoiceOver.
@MainActor
func announceHomeCardMove(position: Int, count: Int) {
    let text = homeCardMovedAnnouncement(position: position, count: count)
    NSAccessibility.post(
        element: NSApp.keyWindow ?? NSApp as Any,
        notification: .announcementRequested,
        userInfo: [
            .announcement: text,
            .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ]
    )
}

/// Drag a card onto another to take its place. `import` and `add more` never get this, so they
/// neither move nor take a drop.
struct HomeCardDragAndDrop: ViewModifier {
    let enabled: Bool
    let key: HomeCardKey
    let order: [HomeCardKey]
    @Binding var target: HomeCardKey?
    let onDrop: (HomeCardKey, [HomeCardKey]?) -> Void

    func body(content: Content) -> some View {
        if enabled {
            content
                .draggable(key.storageKey)
                .dropDestination(for: String.self) { items, _ in
                    defer { target = nil }
                    guard let raw = items.first, let dragged = HomeCardKey(storageKey: raw),
                          dragged != key, order.contains(dragged) else { return false }
                    onDrop(dragged, movingHomeCard(dragged, onto: key, in: order))
                    return true
                } isTargeted: { over in
                    if over {
                        target = key
                    } else if target == key {
                        target = nil
                    }
                }
        } else {
            content
        }
    }
}
