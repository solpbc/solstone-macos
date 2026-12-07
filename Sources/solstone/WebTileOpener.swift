// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation

/// What opening a tile came to. The caller can ignore it: the tile view shows every outcome itself.
enum WebTileOpenResult: Equatable, Sendable {
    case opened
    case unsupported(reason: String)
    case unavailable(reason: String)
}

/// The one way into a tile on this Mac: a pinned card on `home` calls it on tap and does nothing
/// else. `tileId` is the only input relied on; `manifestCid` and `title` are hints.
///
/// The tile view isn't in this app yet, so this answers `unsupported` and opens nothing. Tiles are
/// dark on every shipped journal, so no owner can reach it.
@MainActor
final class WebTileOpener {
    static let shared = WebTileOpener()

    private init() {}

    func open(tileId: String, manifestCid: String, title: String) async -> WebTileOpenResult {
        .unsupported(reason: "not_available")
    }
}
