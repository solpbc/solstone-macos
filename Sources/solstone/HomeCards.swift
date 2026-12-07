// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation

// One grid on `home`: the sources this Mac shows, then the tiles the owner pinned, then `import`
// and `add more`. The owner can arrange it, and this Mac keeps its own order. Nothing here reads
// app state, so every rule can be tested without the app running.

/// A card's identity on `home`, stable across launches.
enum HomeCardKey: Hashable, Sendable {
    case source(DeckSource)
    case tile(String)

    var storageKey: String {
        switch self {
        case .source(let source): return "source:\(source.rawValue)"
        case .tile(let id): return "tile:\(id)"
        }
    }

    init?(storageKey: String) {
        if storageKey.hasPrefix("source:"), let source = DeckSource(rawValue: String(storageKey.dropFirst(7))) {
            self = .source(source)
        } else if storageKey.hasPrefix("tile:"), tileIDIsSafe(String(storageKey.dropFirst(5))) {
            self = .tile(String(storageKey.dropFirst(5)))
        } else {
            return nil
        }
    }
}

/// The saved order is a ranking of card keys, applied to whatever is on the grid now:
/// - cards in the saved list sort by it;
/// - a source not in the list keeps its default place relative to its neighbours;
/// - a new pin goes after every other movable card;
/// - a key no longer on the grid is skipped (and dropped at the next save).
/// `import` and `add more` aren't part of it: they always come last.
func arrangeHomeCardKeys(defaultOrder: [HomeCardKey], saved: [String]) -> [HomeCardKey] {
    let present = Set(defaultOrder)
    var rank: [HomeCardKey: Int] = [:]
    for (index, raw) in saved.enumerated() {
        guard let key = HomeCardKey(storageKey: raw), present.contains(key), rank[key] == nil else { continue }
        rank[key] = index
    }
    var result = defaultOrder.filter { rank[$0] != nil }.sorted { rank[$0]! < rank[$1]! }
    for (index, key) in defaultOrder.enumerated() {
        guard rank[key] == nil, case .source = key else { continue }
        var insertAt = 0
        for earlier in defaultOrder[..<index].reversed() {
            if let placed = result.firstIndex(of: earlier) {
                insertAt = placed + 1
                break
            }
        }
        result.insert(key, at: insertAt)
    }
    for key in defaultOrder where rank[key] == nil {
        if case .tile = key { result.append(key) }
    }
    return result
}

/// One step earlier (`-1`) or later (`+1`). Nil when the card can't go that way.
func movingHomeCard(_ key: HomeCardKey, by offset: Int, in order: [HomeCardKey]) -> [HomeCardKey]? {
    guard let index = order.firstIndex(of: key) else { return nil }
    let target = index + offset
    guard order.indices.contains(target), target != index else { return nil }
    var next = order
    next.remove(at: index)
    next.insert(key, at: target)
    return next
}

/// A drop onto another card takes that card's place: moving later lands after it, earlier before it.
func movingHomeCard(_ key: HomeCardKey, onto target: HomeCardKey, in order: [HomeCardKey]) -> [HomeCardKey]? {
    guard key != target, let from = order.firstIndex(of: key), let to = order.firstIndex(of: target) else { return nil }
    var next = order
    next.remove(at: from)
    next.insert(key, at: to)
    return next
}

// MARK: - the tile card

/// An RGB colour from a package's `#RGB` or `#RRGGBB`.
struct TileColor: Equatable, Sendable {
    let red: Double, green: Double, blue: Double

    init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    init?(hex: String?) {
        guard var text = hex?.trimmingCharacters(in: .whitespaces), text.hasPrefix("#") else { return nil }
        text.removeFirst()
        guard text.utf8.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x46) || ($0 >= 0x61 && $0 <= 0x66) }) else {
            return nil
        }
        if text.count == 3 { text = text.map { "\($0)\($0)" }.joined() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        red = Double((value >> 16) & 0xFF) / 255
        green = Double((value >> 8) & 0xFF) / 255
        blue = Double(value & 0xFF) / 255
    }

    /// WCAG relative luminance.
    var luminance: Double {
        func channel(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * channel(red) + 0.7152 * channel(green) + 0.0722 * channel(blue)
    }

    func contrast(with other: TileColor) -> Double {
        let (a, b) = (luminance, other.luminance)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}

/// What the card's chip shows.
enum TileGlyph: Equatable, Sendable {
    /// The package's own icon, already checked drawable.
    case image(Data)
    /// The title's first letter on the package's colours, which reach 4.5:1.
    case letter(String, ink: TileColor, ground: TileColor)
    /// The title's first letter on the deck's neutral chip.
    case neutralLetter(String)
}

struct HomeTileCard: Equatable, Sendable, Identifiable {
    let tileID: String
    let manifestCID: String
    let title: String
    /// The origin words, or nil for a kind this app doesn't know.
    let origin: String?
    let glyph: TileGlyph

    var id: String { tileID }
}

func tileFirstLetter(_ title: String) -> String {
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    let letter = trimmed.first(where: { $0.isLetter || $0.isNumber }) ?? trimmed.first
    return letter.map(String.init) ?? "?"
}

func tileGlyph(for item: TilePinItem, iconData: Data?) -> TileGlyph {
    if let iconData { return .image(iconData) }
    let letter = tileFirstLetter(item.title)
    guard let ground = TileColor(hex: item.background_color), let ink = TileColor(hex: item.theme_color),
          ink.contrast(with: ground) >= 4.5 else {
        return .neutralLetter(letter)
    }
    return .letter(letter, ink: ink, ground: ground)
}

/// The card's sub-line: who made the tile, or where it came from.
func tileOriginLine(_ origin: TilePinOrigin) -> String? {
    switch origin {
    case .agent(let label):
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : MacStrings.macos_deck_tile_origin_agent(trimmed)
    case .ownerFile:
        return MacStrings.macos_deck_tile_origin_file()
    case .record(let handle):
        var trimmed = handle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        while trimmed.hasPrefix("@") { trimmed.removeFirst() }
        return trimmed.isEmpty
            ? MacStrings.macos_deck_tile_origin_record_nohandle()
            : MacStrings.macos_deck_tile_origin_record(trimmed)
    case .other:
        return nil
    }
}

func deriveHomeTileCard(_ item: TilePinItem, iconData: Data?) -> HomeTileCard {
    HomeTileCard(
        tileID: item.tile_id,
        manifestCID: item.manifest_cid,
        title: item.title,
        origin: tileOriginLine(item.origin),
        glyph: tileGlyph(for: item, iconData: iconData)
    )
}

/// What a screen reader hears: the title, `tile`, then where it came from (or that it opens when
/// connected). The hint is dropped offline.
func tileCardAccessibilityLabel(_ card: HomeTileCard, offline: Bool) -> String {
    let line = offline ? MacStrings.macos_deck_tile_offline() : card.origin
    return [card.title, MacStrings.macos_deck_tile_a11y_kind(), line].compactMap { $0 }.joined(separator: ", ")
}

// MARK: - the grid

enum HomeCard: Equatable, Sendable {
    case source(DeckTile)
    case tile(HomeTileCard)

    var key: HomeCardKey {
        switch self {
        case .source(let tile): return .source(tile.source)
        case .tile(let card): return .tile(card.tileID)
        }
    }
}

/// The grid's movable cards in order. With tiles dark the grid is exactly today's: the sources
/// in their own order, no tiles, and no saved order applied.
func deriveHomeCards(
    sources: [DeckTile],
    tiles: [HomeTileCard],
    savedOrder: [String],
    tilesLit: Bool
) -> [HomeCard] {
    guard tilesLit else { return sources.map(HomeCard.source) }
    let cards = sources.map(HomeCard.source) + tiles.map(HomeCard.tile)
    var byKey: [HomeCardKey: HomeCard] = [:]
    for card in cards where byKey[card.key] == nil { byKey[card.key] = card }
    let defaultOrder = cards.map(\.key).reduce(into: [HomeCardKey]()) { keys, key in
        if !keys.contains(key) { keys.append(key) }
    }
    return arrangeHomeCardKeys(defaultOrder: defaultOrder, saved: savedOrder).compactMap { byKey[$0] }
}

/// `moved to 3 of 7`, spoken after a move.
func homeCardMovedAnnouncement(position: Int, count: Int) -> String {
    MacStrings.macos_deck_tile_a11y_moved(MacStrings.number(position), MacStrings.number(count))
}
