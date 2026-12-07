// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import Testing
@testable import solstone

private let tileA = "tl_0123456789abcdef01234567"
private let tileB = "tl_89abcdef0123456789abcdef"
private let tileC = "tl_fedcba9876543210fedcba98"

private func tileCard(_ id: String) -> HomeTileCard {
    HomeTileCard(tileID: id, manifestCID: "bafyreia", title: id, origin: nil, glyph: .neutralLetter("t"))
}

@Suite("Home cards")
struct HomeCardsTests {
    private let screen = HomeCardKey.source(.screen)
    private let audio = HomeCardKey.source(.audio)
    private let folders = HomeCardKey.source(.folders)

    @Test func cardKeysRoundTripAndRejectStrangers() {
        for key in [screen, HomeCardKey.tile(tileA)] {
            #expect(HomeCardKey(storageKey: key.storageKey) == key)
        }
        #expect(HomeCardKey(storageKey: "source:nope") == nil)
        #expect(HomeCardKey(storageKey: "tile:../x") == nil)
        #expect(HomeCardKey(storageKey: "import") == nil)
    }

    @Test func defaultOrderIsSourcesThenPinsInPinOrder() {
        let defaults = [screen, audio, .tile(tileA), .tile(tileB)]
        #expect(arrangeHomeCardKeys(defaultOrder: defaults, saved: []) == defaults)
    }

    @Test func savedOrderAppliesAndANewPinGoesLast() {
        let saved = [HomeCardKey.tile(tileA), audio, screen].map(\.storageKey)
        let now = [screen, audio, .tile(tileA), .tile(tileB)]
        #expect(arrangeHomeCardKeys(defaultOrder: now, saved: saved) == [.tile(tileA), audio, screen, .tile(tileB)])
    }

    @Test func unpinnedAndVanishedKeysAreSkipped() {
        let saved = [HomeCardKey.tile(tileB), .tile(tileA), audio, screen].map(\.storageKey) + ["tile:gone", "garbage"]
        let now = [screen, audio, .tile(tileA)]
        #expect(arrangeHomeCardKeys(defaultOrder: now, saved: saved) == [.tile(tileA), audio, screen])
    }

    @Test func aSourceNewToTheGridKeepsItsDefaultNeighbour() {
        // Folders leaves the quiet fold and joins the grid after the order was saved.
        let saved = [HomeCardKey.tile(tileA), screen, audio].map(\.storageKey)
        let now = [screen, audio, folders, .tile(tileA)]
        #expect(arrangeHomeCardKeys(defaultOrder: now, saved: saved) == [.tile(tileA), screen, audio, folders])
        // A first source with nothing ranked before it goes first.
        let later = [folders, screen, .tile(tileA)]
        #expect(arrangeHomeCardKeys(defaultOrder: later, saved: [HomeCardKey.tile(tileA), screen].map(\.storageKey))
                == [folders, .tile(tileA), screen])
    }

    @Test func movesStepAndDropAndStopAtTheEnds() {
        let order = [screen, audio, HomeCardKey.tile(tileA), .tile(tileB)]
        #expect(movingHomeCard(.tile(tileA), by: -1, in: order) == [screen, .tile(tileA), audio, .tile(tileB)])
        #expect(movingHomeCard(.tile(tileB), by: 1, in: order) == nil)
        #expect(movingHomeCard(screen, by: -1, in: order) == nil)
        #expect(movingHomeCard(.tile(tileB), onto: screen, in: order) == [.tile(tileB), screen, audio, .tile(tileA)])
        #expect(movingHomeCard(screen, onto: .tile(tileA), in: order) == [audio, .tile(tileA), screen, .tile(tileB)])
        #expect(movingHomeCard(screen, onto: screen, in: order) == nil)
    }

    @Test func gridMixesCardsWhenLitAndIsTodaysWhenDark() {
        let sources = deriveDeck(DeckInputs())
        let tiles = [tileCard(tileA), tileCard(tileB), tileCard(tileC)]
        let lit = deriveHomeCards(sources: sources, tiles: tiles, savedOrder: [], tilesLit: true)
        #expect(lit.map(\.key) == sources.map { .source($0.source) } + [.tile(tileA), .tile(tileB), .tile(tileC)])

        // The saved order is always the whole grid, as a move writes it.
        let saved = ([HomeCardKey.tile(tileC)] + lit.map(\.key).filter { $0 != .tile(tileC) }).map(\.storageKey)
        #expect(deriveHomeCards(sources: sources, tiles: tiles, savedOrder: saved, tilesLit: true).first?.key == .tile(tileC))

        let dark = deriveHomeCards(sources: sources, tiles: tiles, savedOrder: saved, tilesLit: false)
        #expect(dark.map(\.key) == sources.map { .source($0.source) })
    }

    @Test func focusFollowsTheArrangedOrder() {
        let order: [DeckTileFocus] = [.tile(tileA), .source(.screen), .source(.audio), .importTile, .addMore]
        #expect(moveDeckTileFocus(from: .tile(tileA), direction: .right, order: order, columns: 2) == .source(.screen))
        #expect(moveDeckTileFocus(from: .tile(tileA), direction: .down, order: order, columns: 2) == .source(.audio))
        #expect(DeckTileFocus(HomeCardKey.tile(tileB)) == .tile(tileB))
    }

    @Test func movedAnnouncementCarriesPositionAndCount() {
        #expect(homeCardMovedAnnouncement(position: 3, count: 7) == MacStrings.macos_deck_tile_a11y_moved(MacStrings.number(3), MacStrings.number(7)))
    }
}
