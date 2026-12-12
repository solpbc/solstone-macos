// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CryptoKit
import Foundation
import TileHostKit

enum GlowError: Error {
    case invalidBundle, invalidReceipt, conflict, incomplete, unavailable, damaged, oversized
}

enum GlowScene: String, CaseIterable, Codable {
    case stars, garden

    // The immutable index ships with the app. No executable scene bytes come
    // from it. Authenticate the entire downloaded CAR before trusting offsets.
    private struct Index: Decodable {
        struct Asset: Decodable {
            let path, mime: String
            let offset, size: Int
            let cid: Data
        }
        let sha, root: Data
        let assets: [Asset]
    }

    func verify(_ car: Data) throws -> TilePackage {
        guard let url = Bundle.module.url(forResource: rawValue, withExtension: "json", subdirectory: "Resources/Glow")
        else { throw GlowError.unavailable }
        let index = try JSONDecoder().decode(Index.self, from: Data(contentsOf: url))
        guard car.count == (self == .stars ? 57_981 : 77_970),
              Data(SHA256.hash(data: car)) == index.sha else { throw GlowError.invalidBundle }
        let resources = index.assets.map {
            TileResource(path: $0.path, cid: $0.cid, mime: $0.mime, contentSecurityPolicy: nil)
        }
        return try TilePackage(entries: resources, manifestCID: index.root) { cid in
            guard let a = index.assets.first(where: { $0.cid == cid }),
                  a.offset >= 0, a.size >= 0, a.size <= car.count, a.offset <= car.count - a.size
            else { throw GlowError.invalidBundle }
            return car.subdata(in: a.offset..<(a.offset + a.size))
        }
    }
}

struct GlowBundle: Codable {
    let v: Int
    let stars, garden: Data
    let words: [String]

    func verified(_ scene: GlowScene) throws -> TilePackage {
        guard v == 1, words.count <= 256, Set(words).count == words.count,
              words.allSatisfy({
                  (1...48).contains($0.utf16.count) &&
                  $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() &&
                  $0.rangeOfCharacter(from: .controlCharacters) == nil
              }) else { throw GlowError.invalidBundle }
        let s = try GlowScene.stars.verify(stars)
        let g = try GlowScene.garden.verify(garden)
        return scene == .stars ? s : g
    }
}

struct GlowCache: Codable {
    let pairing: String
    var enabled = false
    var guided = false
    var refreshed: Date?
    var bundle: GlowBundle?

    func due(_ now: Date) -> Bool {
        guard let refreshed else { return true }
        return now.timeIntervalSince(refreshed) >= 86_400
    }

    mutating func install(_ bytes: Data) throws {
        guard bytes.count <= 512 * 1024 else { throw GlowError.oversized }
        let candidate = try JSONDecoder().decode(GlowBundle.self, from: bytes)
        _ = try candidate.verified(.stars)
        bundle = candidate
    }
}
