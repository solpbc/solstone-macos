// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import MacTestSupport
import Observation
import os
import Testing
import UniformTypeIdentifiers
@testable import solstone

// Every fixture here is made up: invented tile ids, names and handles, no journal content.

private let tileA = "tl_0123456789abcdef01234567"
private let tileB = "tl_89abcdef0123456789abcdef"
private let tileC = "tl_fedcba9876543210fedcba98"
private let iconCID = "bafkreie2grvv6epokcwlxyj3dexqf2hkhuwxop2pg4p7koagzmg3frn4xi"

private func item(
    _ id: String, name: String, at: Int64, origin: TilePinOrigin = .ownerFile,
    icons: [TileIconRef] = [], theme: String? = nil, background: String? = nil
) -> TilePinItem {
    TilePinItem(
        tile_id: id, manifest_cid: "bafyreib\(id.dropFirst(3))", name: name,
        theme_color: theme, background_color: background, icons: icons, origin: origin, pinned_at_ms: at
    )
}

private func status(_ json: String) throws -> JournalSystemStatus {
    try JSONDecoder().decode(JournalSystemStatus.self, from: Data(json.utf8))
}

private func vendoredVectors() throws -> [String: Any] {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let data = try Data(contentsOf: root.appendingPathComponent("vendor/contracts/tiles/app-api.v1.vectors.json"))
    let top = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    return try #require(top["vectors"] as? [String: Any])
}

/// A small real PNG, drawn and encoded by the platform.
private func pngBytes(side: Int) throws -> Data {
    let context = try #require(CGContext(
        data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.setFillColor(CGColor(srgbRed: 0.9, green: 0.57, blue: 0.23, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: side, height: side))
    let image = try #require(context.makeImage())
    let out = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    return out as Data
}

/// `b` + lowercase base32 of `01 55 12 20` and the SHA-256 of `data`: the CID the journal serves it by.
private func rawCID(_ data: Data) -> String {
    let alphabet = Array("abcdefghijklmnopqrstuvwxyz234567")
    var out = "b"
    var buffer = 0
    var bits = 0
    for byte in Data([0x01, 0x55, 0x12, 0x20]) + Data(SHA256.hash(data: data)) {
        buffer = (buffer << 8) | Int(byte)
        bits += 8
        while bits >= 5 {
            bits -= 5
            out.append(alphabet[(buffer >> bits) & 31])
        }
        buffer &= (1 << bits) - 1
    }
    if bits > 0 { out.append(alphabet[(buffer << (5 - bits)) & 31]) }
    return out
}

@MainActor
private final class TilesJournalFixture: TilePinsTransport {
    var status = JournalSystemStatus(capabilities: ["tiles"], sources_rev: nil, tilesPinsRev: .value("rev-1"))
    var statusError: Error?
    var statusReads = 0
    var snapshot = TilePinsSnapshot(pins_rev: "rev-1", items: [])
    var pinsError: Error?
    var pinsETags: [String?] = []
    var blobs: [String: Data] = [:]
    var blobReads: [String] = []
    var pinWrites: [String] = []
    var pinError: Error?

    func read(_ route: SharedSourceRoute) async throws -> JournalSystemStatus {
        statusReads += 1
        if let statusError { throw statusError }
        return status
    }

    func tilePins(serverURL: String, ifNoneMatch revision: String?) async throws -> TilePinsFetch {
        pinsETags.append(revision)
        if let pinsError { throw pinsError }
        if let revision, revision == snapshot.pins_rev { return .notModified }
        return .snapshot(snapshot)
    }

    func tileBlob(serverURL: String, cid: String, maxBytes: Int) async throws -> Data {
        blobReads.append(cid)
        guard let data = blobs[cid] else { throw UploadError.serverError(.init(statusCode: 404)) }
        return data
    }

    func setTilePinned(serverURL: String, tileID: String, pinned: Bool) async throws {
        pinWrites.append(tileID)
        if let pinError { throw pinError }
        snapshot = TilePinsSnapshot(pins_rev: snapshot.pins_rev + "+", items: snapshot.items.filter { $0.tile_id != tileID })
        status = JournalSystemStatus(capabilities: ["tiles"], sources_rev: nil, tilesPinsRev: .value(snapshot.pins_rev))
    }
}

@MainActor
private final class TilesRig {
    let journal = TilesJournalFixture()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("tiles-home-test-\(UUID().uuidString)", isDirectory: true)
    var route: SharedSourceRoute? = .init(identity: "first credential", port: 7654, incarnation: 1)
    lazy var store = makeStore()

    func makeStore(sleep: @escaping @Sendable (Duration) async throws -> Void = { _ in try await Task.sleep(for: .seconds(3600)) }) -> TilePins {
        let journal = self.journal
        return TilePins(transport: journal, statusRead: { try await journal.read($0) }, directory: directory, sleep: sleep)
    }

    func connect(_ store: TilePins? = nil) async {
        let store = store ?? self.store
        store.update(identity: route?.identity, route: route)
        await store.waitForPendingWork()
    }

    var pinsFile: URL { directory.appendingPathComponent("pins.json") }
    func clean() { try? FileManager.default.removeItem(at: directory) }
}

@MainActor
@Suite("Pinned tiles client")
struct TilePinsTests {
    // MARK: status decode

    @Test func statusDecodeKeepsAbsentNullAndValueApart() throws {
        #expect(decodeTilesAvailability(try status(#"{"capabilities":["shared_sources"],"sources_rev":"a"}"#)) == .off)
        #expect(decodeTilesAvailability(try status(#"{"capabilities":["shared_sources"],"tiles_pins_rev":"r"}"#)) == .off)
        #expect(decodeTilesAvailability(try status(#"{"capabilities":["tiles"]}"#)) == .off)
        #expect(decodeTilesAvailability(try status(#"{"capabilities":["tiles"],"tiles_pins_rev":null}"#)) == .unreadable)
        #expect(decodeTilesAvailability(try status(#"{"capabilities":["tiles"],"tiles_pins_rev":"4f53"}"#)) == .on("4f53"))
        #expect(try status(#"{"capabilities":["tiles"]}"#).tilesPinsRev == .absent)
        #expect(try status(#"{"capabilities":["tiles"],"tiles_pins_rev":null}"#).tilesPinsRev == .null)
        // Existing fields still read as before.
        #expect(try status(#"{"capabilities":null,"sources_rev":null}"#).capabilities == nil)
    }

    @Test func corruptRegistryVectorReadsAsUnreadable() throws {
        let vector = try #require(try vendoredVectors()["status_corrupt_registry_200"] as? [String: Any])
        let excerpt = try #require(vector["body_excerpt"] as? [String: Any])
        let capability = try #require(excerpt["capabilities_includes"] as? String)
        #expect(excerpt.keys.contains("tiles_pins_rev") && excerpt["tiles_pins_rev"] is NSNull)
        let body: [String: Any] = ["capabilities": [capability], "tiles_pins_rev": NSNull(), "ok": true]
        let decoded = try JSONDecoder().decode(JournalSystemStatus.self, from: JSONSerialization.data(withJSONObject: body))
        #expect(decodeTilesAvailability(decoded) == .unreadable)
    }

    @Test func dashboardLockRevisionPassesThroughWhenPresent() throws {
        #expect(try status(#"{"capabilities":["tiles"],"tiles_pins_rev":"r","dashboard_lock_revision":"7"}"#).dashboardLockRevision == "7")
        #expect(try status(#"{"capabilities":["tiles"],"tiles_pins_rev":"r"}"#).dashboardLockRevision == nil)
        #expect(try status(#"{"capabilities":["tiles"],"dashboard_lock_revision":3}"#).dashboardLockRevision == nil)
    }

    @Test func pinsVectorAndEveryOriginDecode() throws {
        let vector = try #require(try vendoredVectors()["pins_200"] as? [String: Any])
        let body = try JSONSerialization.data(withJSONObject: try #require(vector["body"]))
        let snapshot = try JSONDecoder().decode(TilePinsSnapshot.self, from: body)
        #expect(snapshot.items.isEmpty)
        #expect(snapshot.pins_rev == "4f53cda18c2baa0c0354bb5f9a3ecbe5ed12ab4d8e11ba873c2f11161202b945")

        let json = """
        {"pins_rev":"r2","items":[
         {"tile_id":"\(tileA)","manifest_cid":"bafyreia","name":"who i talked with this month","short_name":"talks",
          "theme_color":"#F2C14E","background_color":"#1F3A5F",
          "icons":[{"src":"icon.png","cid":"\(iconCID)","content_type":"image/png","sizes":"96x96"}],
          "origin":{"kind":"agent","label":"Claude"},"pinned_at_ms":1,"has_pending_update":false,"has_wasm_asset":false},
         {"tile_id":"\(tileB)","manifest_cid":"bafyreib","name":"gib the cat","origin":{"kind":"owner_file"},
          "pinned_at_ms":2,"has_pending_update":true,"has_wasm_asset":true},
         {"tile_id":"\(tileC)","manifest_cid":"bafyreic","name":"minesweeper",
          "origin":{"kind":"atproto_record","uri":"at://did:plc:abc/ing.dasl.masl/3k","handle_hint":"alice.example.com"},
          "pinned_at_ms":3,"has_pending_update":false,"has_wasm_asset":false},
         {"tile_id":"tl_000000000000000000000000","manifest_cid":"bafyreid","name":"future","origin":{"kind":"later_kind"},
          "pinned_at_ms":4,"has_pending_update":false,"has_wasm_asset":false}
        ]}
        """
        let items = try JSONDecoder().decode(TilePinsSnapshot.self, from: Data(json.utf8)).items
        #expect(items.map(\.origin) == [.agent(label: "Claude"), .ownerFile, .record(handle: "alice.example.com"), .other])
        #expect(items[0].title == "talks")
        #expect(items[1].title == "gib the cat")
        #expect(items[0].icons.first?.cid == iconCID)
    }

    // MARK: AC G: dark

    @Test func noCardsWhenStatusLacksTiles() async throws {
        let rig = TilesRig()
        defer { rig.clean() }
        rig.journal.snapshot = TilePinsSnapshot(pins_rev: "rev-1", items: [item(tileA, name: "talks", at: 1)])
        await rig.connect()
        #expect(rig.store.pins.count == 1)
        #expect(FileManager.default.fileExists(atPath: rig.pinsFile.path))

        // The journal turns tiles off: the first such status clears what this Mac kept.
        rig.journal.status = JournalSystemStatus(capabilities: ["shared_sources"], sources_rev: "s")
        rig.store.refresh()
        await rig.store.waitForPendingWork()
        #expect(rig.store.availability == .off)
        #expect(rig.store.pins.isEmpty)
        #expect(!rig.store.tilesLit)
        #expect(!FileManager.default.fileExists(atPath: rig.directory.path))

        // And a relaunch draws nothing, even offline.
        let relaunched = rig.makeStore()
        relaunched.update(identity: rig.route?.identity, route: nil)
        #expect(relaunched.pins.isEmpty)
        #expect(!relaunched.tilesLit)

        // With tiles dark the grid is exactly today's: sources only, in their own order.
        let sources = deriveDeck(DeckInputs())
        let cards = deriveHomeCards(sources: sources, tiles: [], savedOrder: ["tile:\(tileA)", "source:screen"], tilesLit: false)
        #expect(cards.map(\.key) == sources.map { .source($0.source) })
    }

    @Test func aJournalWithoutTilesNeverFetchesPins() async {
        let rig = TilesRig()
        defer { rig.clean() }
        rig.journal.status = JournalSystemStatus(capabilities: ["shared_sources"], sources_rev: "s")
        await rig.connect()
        #expect(rig.journal.pinsETags.isEmpty)
        #expect(rig.store.availability == .off)
        #expect(rig.store.pins.isEmpty)
    }

    // MARK: E1: sync

    @Test func pinsSyncAndAnUnchangedRevisionReadsNothing() async throws {
        let rig = TilesRig()
        defer { rig.clean() }
        rig.journal.snapshot = TilePinsSnapshot(pins_rev: "rev-1", items: [item(tileA, name: "a", at: 1), item(tileB, name: "b", at: 2)])
        await rig.connect()
        #expect(rig.store.pins.map(\.tile_id) == [tileA, tileB])
        #expect(rig.journal.pinsETags == [nil])

        // Same revision on status: no pins request at all.
        rig.store.refresh()
        await rig.store.waitForPendingWork()
        #expect(rig.journal.pinsETags == [nil])

        // A new revision asks with the old one, and a 304 leaves the list alone.
        rig.journal.status = JournalSystemStatus(capabilities: ["tiles"], sources_rev: nil, tilesPinsRev: .value("rev-2"))
        rig.journal.snapshot = TilePinsSnapshot(pins_rev: "rev-1", items: [])
        rig.store.refresh()
        await rig.store.waitForPendingWork()
        #expect(rig.journal.pinsETags == [nil, "rev-1"])
        #expect(rig.store.pins.map(\.tile_id) == [tileA, tileB])

        // A real change replaces the list.
        rig.journal.snapshot = TilePinsSnapshot(pins_rev: "rev-2", items: [item(tileB, name: "b", at: 2), item(tileC, name: "c", at: 3)])
        rig.store.refresh()
        await rig.store.waitForPendingWork()
        #expect(rig.store.pins.map(\.tile_id) == [tileB, tileC])
        #expect(rig.store.availability == .on("rev-2"))
    }

    @Test func aStatusFromAnotherReaderIsUsedToo() async {
        let rig = TilesRig()
        defer { rig.clean() }
        let route = rig.route!
        rig.store.update(identity: route.identity, route: route)
        await rig.store.waitForPendingWork()
        let before = rig.journal.statusReads
        rig.journal.snapshot = TilePinsSnapshot(pins_rev: "rev-9", items: [item(tileC, name: "c", at: 3)])
        rig.store.ingest(JournalSystemStatus(capabilities: ["tiles"], sources_rev: nil, tilesPinsRev: .value("rev-9")), route: route)
        await rig.store.waitForPendingWork()
        #expect(rig.journal.statusReads == before)
        #expect(rig.store.pins.map(\.tile_id) == [tileC])
        // A reply for a retired route changes nothing.
        rig.store.ingest(JournalSystemStatus(capabilities: [], sources_rev: nil), route: .init(identity: "x", port: 1, incarnation: 9))
        #expect(rig.store.availability == .on("rev-9"))
    }

    @Test func pollsEveryThirtySecondsOnlyWhileHomeOrATileIsOpen() async {
        let rig = TilesRig()
        defer { rig.clean() }
        let sleeps = SleepLog()
        let store = rig.makeStore(sleep: { duration in
            let first = sleeps.record(duration)
            if !first { try await Task.sleep(for: .seconds(3600)) }
        })
        await rig.connect(store)
        let connectReads = rig.journal.statusReads
        #expect(connectReads == 1)
        #expect(sleeps.durations.isEmpty)

        store.setHomeVisible(true)
        for _ in 0..<50 where sleeps.durations.count < 2 { await Task.yield(); try? await Task.sleep(for: .milliseconds(10)) }
        await store.waitForPendingWork()
        #expect(sleeps.durations.first == .seconds(30))
        // Opening home reads once, and the first 30 s tick reads again.
        #expect(rig.journal.statusReads == connectReads + 2)

        store.setHomeVisible(false)
        store.setTileOpen(true)
        #expect(sleeps.durations.count >= 2)
        store.setTileOpen(false)
        store.update(identity: rig.route?.identity, route: nil)
        #expect(store.availability == .unknown)
    }

    // MARK: the error answers

    @Test func aRefusedTilesRequestNeverUnpairs() async throws {
        let rig = TilesRig()
        defer { rig.clean() }
        rig.journal.snapshot = TilePinsSnapshot(pins_rev: "rev-1", items: [item(tileA, name: "a", at: 1)])
        await rig.connect()

        rig.journal.status = JournalSystemStatus(capabilities: ["tiles"], sources_rev: nil, tilesPinsRev: .value("rev-2"))
        var losses = 0
        rig.store.tileAccessLost = { losses += 1 }
        rig.journal.pinsError = UploadError.serverError(.init(statusCode: 403, reasonCode: "pairing_peer"))
        rig.store.refresh()
        await rig.store.waitForPendingWork()
        #expect(rig.store.availability == .unavailable)
        #expect(rig.store.pins.map(\.tile_id) == [tileA])
        #expect(rig.store.route == rig.route)
        #expect(FileManager.default.fileExists(atPath: rig.pinsFile.path))

        rig.journal.pinError = UploadError.serverError(.init(statusCode: 403))
        #expect(await rig.store.unpin(tileId: tileA) == .unavailable)
        #expect(losses == 2)
        #expect(rig.store.pins.map(\.tile_id) == [tileA])
        #expect(rig.store.route == rig.route)
    }

    @Test func aRefusedStatusReadDoesNotRevokeSharedSources() async throws {
        let defaults = try #require(UserDefaults(suiteName: "tiles-shared-\(UUID())"))
        let journal = StatusOnlyJournal()
        let shared = SharedSources(defaults: defaults, transport: journal)
        let route = SharedSourceRoute(identity: "cred", port: 7654, incarnation: 1)
        shared.currentRoute = { route }
        var seen: [JournalSystemStatus] = []
        shared.onStatus = { _, status in seen.append(status) }
        shared.update(identity: route.identity, route: route, sources: [])
        await shared.waitForPendingWork()
        #expect(seen.count == 1)
        let read = try await shared.readStatus(for: route)
        #expect(read.tilesPinsRev == .value("r"))
        #expect(seen.count == 2)
        #expect(shared.hasResolved(for: "cred"))
    }

    @Test func corruptRegistryKeepsTheList() async {
        let rig = TilesRig()
        defer { rig.clean() }
        rig.journal.snapshot = TilePinsSnapshot(pins_rev: "rev-1", items: [item(tileA, name: "a", at: 1)])
        await rig.connect()

        // `tiles_pins_rev: null` on status keeps the list.
        rig.journal.status = JournalSystemStatus(capabilities: ["tiles"], sources_rev: nil, tilesPinsRev: .null)
        rig.store.refresh()
        await rig.store.waitForPendingWork()
        #expect(rig.store.availability == .unreadable)
        #expect(rig.store.pins.map(\.tile_id) == [tileA])
        #expect(rig.store.tilesLit)

        // `503 registry_corrupt` on /pins keeps it too.
        rig.journal.status = JournalSystemStatus(capabilities: ["tiles"], sources_rev: nil, tilesPinsRev: .value("rev-3"))
        rig.journal.pinsError = UploadError.serverError(.init(statusCode: 503, reasonCode: "registry_corrupt"))
        rig.store.refresh()
        await rig.store.waitForPendingWork()
        #expect(rig.store.availability == .unreadable)
        #expect(rig.store.pins.map(\.tile_id) == [tileA])
    }

    @Test func aMissingTilesRouteMeansOff() async {
        let rig = TilesRig()
        defer { rig.clean() }
        rig.journal.snapshot = TilePinsSnapshot(pins_rev: "rev-1", items: [item(tileA, name: "a", at: 1)])
        await rig.connect()
        rig.journal.status = JournalSystemStatus(capabilities: ["tiles"], sources_rev: nil, tilesPinsRev: .value("rev-2"))
        var losses = 0
        rig.store.tileAccessLost = { losses += 1 }
        rig.journal.pinsError = UploadError.serverError(.init(statusCode: 404))
        rig.store.refresh()
        await rig.store.waitForPendingWork()
        #expect(losses == 1)
        #expect(rig.store.availability == .off)
        #expect(rig.store.pins.isEmpty)
    }

    // MARK: E4: offline

    @Test func aFailedStatusCheckCannotBeOverruledByAnOlderSuccess() async {
        let failures: [any Error] = [
            URLError(.timedOut), UploadError.invalidResponse, UploadError.serverError(.init(statusCode: 403))
        ]
        for window in TileStatusWindow.allCases {
            for error in failures {
                let rig = TilesRig()
                defer { rig.clean() }
                rig.journal.snapshot = TilePinsSnapshot(pins_rev: "rev-1", items: [item(tileA, name: "a", at: 1)])
                await rig.connect()
                let result = await exerciseStatusPoll(window) { flow in
                    rig.store.tileStatusUnavailable = { flow.statusUnavailable() }
                    rig.store.tileAccessLost = { flow.tilesOff() }
                    rig.journal.statusError = error
                    await rig.store.checkNow()
                }
                let refused: Bool
                if case UploadError.serverError = error { refused = true } else { refused = false }
                if window.openingTile, !refused {
                    #expect(result.result == .unavailable(reason: "journal_offline"))
                }
                let notice = !refused && window != .dashboard && window != .active
                #expect(result.notices == (notice ? [.offline] : []))
                #expect(result.visible == (window == .active && !refused))
                #expect(result.presentations == (window.hasPriorTile ? 1 : 0))
                #expect(result.reads == (window.renewing ? 1 : 0))
                #expect(result.releases == (window.mintsLateID ? 1 : 0))
                #expect(rig.store.pins.map(\.tile_id) == [tileA])
                #expect(rig.store.isOffline)
            }
        }
    }

    @Test func unreachableJournalKeepsTheCardsQuieter() async {
        let rig = TilesRig()
        defer { rig.clean() }
        rig.journal.snapshot = TilePinsSnapshot(pins_rev: "rev-1", items: [item(tileA, name: "a", at: 1)])
        await rig.connect()
        rig.journal.statusError = URLError(.timedOut)
        rig.store.refresh()
        await rig.store.waitForPendingWork()
        #expect(rig.store.availability == .unknown)
        #expect(rig.store.isOffline)
        #expect(rig.store.pins.map(\.tile_id) == [tileA])
        #expect(rig.store.tilesLit)

        // Losing the route entirely reads the same.
        rig.journal.statusError = nil
        rig.store.update(identity: rig.route?.identity, route: nil)
        #expect(rig.store.isOffline)
        #expect(rig.store.pins.map(\.tile_id) == [tileA])
    }

    /// One (bytes, CID) pair computed outside every app (Python `hashlib` and `base64.b32encode`).
    @Test func iconCIDCheckReadsAnIndependentVector() {
        let bytes = Data("solstone tile icon cid vector 1".utf8)
        let raw = "bafkreiamwkjl4g2rn2cjsj7jc7ibor3fld6soilu2dr6su2xdgileu5mva"
        let dagCBOR = "bafyreiamwkjl4g2rn2cjsj7jc7ibor3fld6soilu2dr6su2xdgileu5mva"
        #expect(tileIconMatchesCID(raw, bytes))
        #expect(rawCID(bytes) == raw)
        var changed = bytes
        changed[0] ^= 1
        #expect(!tileIconMatchesCID(raw, changed))
        #expect(!tileIconMatchesCID(dagCBOR, bytes))
        #expect(!tileIconMatchesCID(String(raw.dropLast(4)), bytes))
        #expect(!tileIconMatchesCID("bafkrei!!", bytes))
    }

    @Test func anIconWhoseBytesAreNotItsCIDIsNeitherKeptNorStored() async throws {
        let rig = TilesRig()
        defer { rig.clean() }
        let iconCID = rawCID(try pngBytes(side: 96))
        // Another drawable PNG, served under the first one's CID.
        rig.journal.blobs[iconCID] = try pngBytes(side: 97)
        let icon = TileIconRef(cid: iconCID, content_type: "image/png", sizes: "96x96", purpose: nil)
        rig.journal.snapshot = TilePinsSnapshot(pins_rev: "rev-1", items: [
            item(tileA, name: "talks", at: 1, icons: [icon]),
        ])
        await rig.connect()
        #expect(rig.journal.blobReads == [iconCID])
        #expect(rig.store.iconData(for: rig.store.pins[0]) == nil)
        let file = rig.directory.appendingPathComponent("icons").appendingPathComponent(iconCID)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func aStoredIconWhoseBytesAreNotItsCIDIsNotRestored() async throws {
        let rig = TilesRig()
        defer { rig.clean() }
        let png = try pngBytes(side: 96)
        let iconCID = rawCID(png)
        rig.journal.blobs[iconCID] = png
        let icon = TileIconRef(cid: iconCID, content_type: "image/png", sizes: "96x96", purpose: nil)
        rig.journal.snapshot = TilePinsSnapshot(pins_rev: "rev-1", items: [
            item(tileA, name: "talks", at: 1, icons: [icon]),
        ])
        await rig.connect()
        let file = rig.directory.appendingPathComponent("icons").appendingPathComponent(iconCID)
        try pngBytes(side: 97).write(to: file)

        let relaunched = rig.makeStore()
        relaunched.update(identity: rig.route?.identity, route: nil)
        #expect(relaunched.pins.map(\.tile_id) == [tileA])
        #expect(relaunched.iconData(for: relaunched.pins[0]) == nil)
    }

    @Test func offlineRelaunchKeepsTheCardsAndTheirIcons() async throws {
        let rig = TilesRig()
        defer { rig.clean() }
        let png = try pngBytes(side: 96)
        let iconCID = rawCID(png)
        rig.journal.blobs[iconCID] = png
        let icon = TileIconRef(cid: iconCID, content_type: "image/png", sizes: "96x96", purpose: nil)
        rig.journal.snapshot = TilePinsSnapshot(pins_rev: "rev-1", items: [
            item(tileA, name: "talks", at: 1, origin: .agent(label: "Claude"), icons: [icon]),
            item(tileB, name: "sleep", at: 2, theme: "#F2C14E", background: "#1F3A5F"),
        ])
        await rig.connect()
        #expect(rig.journal.blobReads == [iconCID])
        #expect(rig.store.iconData(for: rig.store.pins[0]) == png)

        // The app relaunches while the journal can't be reached.
        let relaunched = rig.makeStore()
        relaunched.update(identity: rig.route?.identity, route: nil)
        #expect(relaunched.pins.map(\.tile_id) == [tileA, tileB])
        #expect(relaunched.isOffline)
        #expect(relaunched.tilesLit)
        #expect(relaunched.iconData(for: relaunched.pins[0]) == png)

        // The stored folder is private and left out of backups.
        let values = try rig.directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
        let mode = try FileManager.default.attributesOfItem(atPath: rig.directory.path)[.posixPermissions] as? Int
        #expect(mode == 0o700)
    }

    @Test func unpairAndRepairClearTheStoredList() async {
        let rig = TilesRig()
        defer { rig.clean() }
        rig.journal.snapshot = TilePinsSnapshot(pins_rev: "rev-1", items: [item(tileA, name: "a", at: 1)])
        await rig.connect()
        #expect(FileManager.default.fileExists(atPath: rig.pinsFile.path))

        // Re-pair: a different pairing's list never shows, and it leaves the disk.
        rig.store.update(identity: "second credential", route: nil)
        #expect(rig.store.pins.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: rig.pinsFile.path))

        // So does a relaunch under the new pairing.
        await rig.connect()
        let relaunched = rig.makeStore()
        relaunched.update(identity: "third credential", route: nil)
        #expect(relaunched.pins.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: rig.pinsFile.path))

        await rig.connect(relaunched)
        #expect(FileManager.default.fileExists(atPath: rig.pinsFile.path))
        relaunched.wipe()
        #expect(relaunched.pins.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: rig.directory.path))
    }

    // MARK: unpin

    @Test func unpinRemovesTheCardAndReadsAgain() async {
        let rig = TilesRig()
        defer { rig.clean() }
        rig.journal.snapshot = TilePinsSnapshot(pins_rev: "rev-1", items: [item(tileA, name: "a", at: 1), item(tileB, name: "b", at: 2)])
        await rig.connect()
        #expect(await rig.store.unpin(tileId: tileA) == .removed)
        await rig.store.waitForPendingWork()
        #expect(rig.journal.pinWrites == [tileA])
        #expect(rig.store.pins.map(\.tile_id) == [tileB])
        #expect(rig.store.availability == .on("rev-1+"))
        #expect(await rig.store.unpin(tileId: "../etc") == .failed)
    }

    @Test func failedUnpinShowsInTheTilesWindowOrElseOnHome() async throws {
        let rig = TilesRig()
        defer { rig.clean() }
        rig.journal.snapshot = TilePinsSnapshot(pins_rev: "rev-1", items: [item(tileA, name: "a", at: 1)])
        await rig.connect()
        let controller = WebTileWindowController(lock: nil)
        defer { controller.dismiss() }
        let line = controller.unpinFailureForTesting
        let container = controller.containerForTesting
        controller.show(notice: "waiting", tileId: tileA, title: "a")
        let content = try #require(controller.window.contentView)
        content.layoutSubtreeIfNeeded()
        #expect(line.isHidden)
        #expect(container.frame.size == content.bounds.size)

        // The window still shows the tile: the line takes its own room above it.
        WebTileOpener.showUnpinFailure(tileId: tileA, window: controller, pins: rig.store)
        content.layoutSubtreeIfNeeded()
        #expect(!line.isHidden && line.frame.height > 0)
        #expect(container.frame.width == content.bounds.width)
        #expect(abs(container.frame.height + line.frame.height - content.bounds.height) < 1)
        #expect(!rig.store.unpinFailed)

        // The window moved on to another tile: home says it.
        controller.show(notice: "waiting", tileId: tileB, title: "b")
        #expect(line.isHidden)
        WebTileOpener.showUnpinFailure(tileId: tileA, window: controller, pins: rig.store)
        #expect(line.isHidden)
        #expect(rig.store.unpinFailed)

        // The window closed: home says it, but only about a card home still has.
        rig.store.unpinFailed = false
        WebTileOpener.showUnpinFailure(tileId: tileA, window: nil, pins: rig.store)
        #expect(rig.store.unpinFailed)
        WebTileOpener.showUnpinFailure(tileId: tileB, window: nil, pins: rig.store)
        #expect(!rig.store.unpinFailed)
    }

    // MARK: the wire

    @Test func tilesRequestsMatchTheJournal() async throws {
        let store = ObserverURLProtocolStore()
        store.registerRoute(matching: { $0.url?.path == "/app/tiles/api/pins" && $0.value(forHTTPHeaderField: "If-None-Match") == nil },
                            body: #"{"pins_rev":"r1","items":[]}"#)
        store.registerRoute(matching: { $0.url?.path == "/app/tiles/api/pins" && $0.value(forHTTPHeaderField: "If-None-Match") == "\"r1\"" },
                            statusCode: 304)
        store.registerRoute(path: "/app/tiles/api/blobs/\(iconCID)", method: "GET", body: "abc")
        store.registerRoute(path: "/app/tiles/api/tiles/\(tileA)/pin", method: "PUT", body: #"{"tile_id":"x","pinned":false}"#)
        store.registerRoute(path: "/app/tiles/api/tiles/\(tileB)/pin", method: "PUT", statusCode: 403,
                            body: #"{"error":"forbidden","reason_code":"pairing_peer","detail":"no"}"#)
        let client = UploadClient(sessionConfiguration: observerURLProtocolConfiguration(store: store))
        let base = "http://127.0.0.1:7654"
        #expect(try await client.tilePins(serverURL: base, ifNoneMatch: nil) == .snapshot(.init(pins_rev: "r1", items: [])))
        #expect(try await client.tilePins(serverURL: base, ifNoneMatch: "r1") == .notModified)
        #expect(try await client.tileBlob(serverURL: base, cid: iconCID, maxBytes: 16) == Data("abc".utf8))
        await #expect(throws: UploadError.invalidResponse) {
            try await client.tileBlob(serverURL: base, cid: iconCID, maxBytes: 2)
        }
        try await client.setTilePinned(serverURL: base, tileID: tileA, pinned: false)
        await #expect(throws: UploadError.serverError(.init(statusCode: 403, reasonCode: "pairing_peer"))) {
            try await client.setTilePinned(serverURL: base, tileID: tileB, pinned: false)
        }
        let sent = try store.requestBodyData.compactMap { $0 }.map { try JSONSerialization.jsonObject(with: $0) as? [String: Bool] }
        #expect(sent.first == ["pinned": false])
    }

    // MARK: the card

    @Test func iconRuleTakesRasterOnlyWithinTheCaps() throws {
        let svg = TileIconRef(cid: "bafkreisvg", content_type: "image/svg+xml", sizes: "any", purpose: nil)
        let small = TileIconRef(cid: "bafkreismall", content_type: "image/png", sizes: "32x32", purpose: nil)
        let mid = TileIconRef(cid: "bafkreimid", content_type: "image/webp", sizes: "96x96", purpose: "any maskable")
        let big = TileIconRef(cid: "bafkreibig", content_type: "image/jpeg", sizes: "512x512", purpose: nil)
        let mask = TileIconRef(cid: "bafkreimask", content_type: "image/png", sizes: "72x72", purpose: "maskable")
        #expect(chooseTileIcon([svg, small, big, mid, mask])?.cid == "bafkreimid")
        #expect(chooseTileIcon([svg, small])?.cid == "bafkreismall")
        #expect(chooseTileIcon([svg, mask]) == nil)

        #expect(tileIconIsDrawable(try pngBytes(side: 96)))
        #expect(!tileIconIsDrawable(try pngBytes(side: 1100)))
        #expect(!tileIconIsDrawable(Data(#"<svg xmlns="http://www.w3.org/2000/svg"/>"#.utf8)))
        #expect(!tileIconIsDrawable(Data(count: TileIconRules.maxBytes + 1)))
    }

    @Test func letterChipUsesThePackageColoursOnlyAtFourPointFiveToOne() {
        let readable = item(tileA, name: "sleep and walking rhythm", at: 1, theme: "#F2C14E", background: "#1F3A5F")
        guard case .letter(let letter, _, _) = tileGlyph(for: readable, iconData: nil) else {
            Issue.record("expected the package's colours")
            return
        }
        #expect(letter == "s")
        let faint = item(tileA, name: "week", at: 1, theme: "#CCCCCC", background: "#FFFFFF")
        #expect(tileGlyph(for: faint, iconData: nil) == .neutralLetter("w"))
        let missing = item(tileA, name: "week", at: 1, theme: "#123", background: nil)
        #expect(tileGlyph(for: missing, iconData: nil) == .neutralLetter("w"))
        #expect(TileColor(hex: "#fff") == TileColor(hex: "#FFFFFF"))
        #expect(TileColor(hex: "red") == nil)
        #expect(tileGlyph(for: faint, iconData: Data([1])) == .image(Data([1])))
    }

    @Test func cardShowsTitleOriginAndGlyphOnly() {
        let card = deriveHomeTileCard(item(tileA, name: "who i talked with this month", at: 1, origin: .agent(label: "Claude")), iconData: nil)
        #expect(card.title == "who i talked with this month")
        #expect(card.origin == MacStrings.macos_deck_tile_origin_agent("Claude"))
        #expect(tileOriginLine(.ownerFile) == MacStrings.macos_deck_tile_origin_file())
        #expect(tileOriginLine(.record(handle: "alice.example.com")) == MacStrings.macos_deck_tile_origin_record("alice.example.com"))
        #expect(tileOriginLine(.record(handle: "@alice.example.com")) == MacStrings.macos_deck_tile_origin_record("alice.example.com"))
        #expect(tileOriginLine(.record(handle: nil)) == MacStrings.macos_deck_tile_origin_record_nohandle())
        #expect(tileOriginLine(.other) == nil)
        let spoken = tileCardAccessibilityLabel(card, offline: false)
        #expect(spoken.hasPrefix(card.title) && spoken.contains(MacStrings.macos_deck_tile_a11y_kind()) && spoken.hasSuffix(card.origin!))
        #expect(tileCardAccessibilityLabel(card, offline: true).hasSuffix(MacStrings.macos_deck_tile_offline()))
        #expect(AXID.Deck.homeTile(tileA).hasPrefix("settings.deck.pinned."))
        #expect(!AXID.Deck.homeTile(tileA).hasPrefix("settings.deck.tile."))
        #expect(AXID.Deck.homeTile(tileA).range(of: AXContract.idPattern, options: .regularExpression) != nil)
    }

    @Test func pollsEveryThirtySecondsWhileJournalWindowIsVisibleWithHomeAndTileClosed() async {
        let rig = TilesRig()
        defer { rig.clean() }
        let sleeps = SleepLog()
        let store = rig.makeStore(sleep: { duration in
            let first = sleeps.record(duration)
            if !first {
                do {
                    try await Task.sleep(for: .seconds(3600))
                } catch is CancellationError {
                    sleeps.markCancelled()
                    throw CancellationError()
                }
            }
        })
        await rig.connect(store)
        let connectReads = rig.journal.statusReads
        #expect(connectReads == 1)
        #expect(sleeps.durations.isEmpty)

        store.setJournalVisible(true)
        for _ in 0..<50 where sleeps.durations.count < 2 { await Task.yield(); try? await Task.sleep(for: .milliseconds(10)) }
        await store.waitForPendingWork()
        #expect(sleeps.durations.first == .seconds(30))
        #expect(rig.journal.statusReads == connectReads + 2)

        store.setJournalVisible(false)
        for _ in 0..<50 where !sleeps.cancelled { await Task.yield(); try? await Task.sleep(for: .milliseconds(10)) }
        #expect(sleeps.cancelled)
        let afterClose = rig.journal.statusReads
        await Task.yield()
        #expect(rig.journal.statusReads == afterClose)
    }

    @Test func wipeAndIdentityTransitionsResetSeenTilesOnAndAvailabilityCleanly() async {
        let rig = TilesRig()
        defer { rig.clean() }
        rig.journal.status = JournalSystemStatus(
            capabilities: ["tiles"],
            sources_rev: nil,
            tilesPinsRev: .value("rev-1"),
            dashboardLockRevision: "lock-1"
        )
        rig.journal.snapshot = TilePinsSnapshot(pins_rev: "rev-1", items: [item(tileA, name: "a", at: 1)])
        await rig.connect()
        #expect(rig.store.seenTilesOn)
        #expect(rig.store.tilesAvailable)
        #expect(!rig.store.needsTilesRecheck)
        #expect(rig.store.dashboardLockRevision == "lock-1")

        // Wipe + (nil, nil): stays .off, seenTilesOn false (revoked path does not clobber .off).
        rig.store.wipe()
        #expect(rig.store.availability == .off)
        #expect(!rig.store.seenTilesOn)
        #expect(!rig.store.tilesAvailable)
        rig.store.update(identity: nil, route: nil)
        #expect(rig.store.availability == .off)
        #expect(!rig.store.seenTilesOn)
        #expect(rig.store.dashboardLockRevision == nil)

        // New identity without route starts .unknown (not stale .off) and clears lock revision.
        rig.store.update(identity: "second credential", route: nil)
        #expect(rig.store.availability == .unknown)
        #expect(!rig.store.seenTilesOn)
        #expect(!rig.store.tilesAvailable)
        #expect(rig.store.needsTilesRecheck)
        #expect(rig.store.dashboardLockRevision == nil)

        // New identity with route triggers immediate status check and transitions to .on.
        let secondRoute = SharedSourceRoute(identity: "second credential", port: 7655, incarnation: 2)
        rig.store.update(identity: "second credential", route: secondRoute)
        await rig.store.waitForPendingWork()
        #expect(rig.store.availability == .on("rev-1"))
        #expect(rig.store.seenTilesOn)
        #expect(rig.store.tilesAvailable)

        // Unchanged identity tick after explicit .off must NOT resurrect seenTilesOn.
        rig.journal.status = JournalSystemStatus(capabilities: [], sources_rev: nil)
        rig.store.refresh()
        await rig.store.waitForPendingWork()
        #expect(rig.store.availability == .off)
        #expect(!rig.store.seenTilesOn)
        rig.store.update(identity: "second credential", route: secondRoute)
        #expect(!rig.store.seenTilesOn)
        #expect(!rig.store.tilesAvailable)

        // 403 on /pins sets .unavailable while keeping tilesAvailable true so open routes to refused/unavailable.
        rig.journal.status = JournalSystemStatus(capabilities: ["tiles"], sources_rev: nil, tilesPinsRev: .value("rev-2"))
        rig.journal.pinsError = UploadError.serverError(.init(statusCode: 403))
        rig.store.refresh()
        await rig.store.waitForPendingWork()
        #expect(rig.store.availability == .unavailable)
        #expect(rig.store.tilesAvailable)
    }

    @Test func appStateRevokeAndOrdinaryRouteFenceKeepTilePinsOff() async {
        let rig = TilesRig()
        defer { rig.clean() }
        let defaultsSuite = "app.solstone.tests.tile-reconcile.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsSuite)!
        defer { defaults.removePersistentDomain(forName: defaultsSuite) }
        let shared = SharedSources(defaults: defaults, transport: StatusOnlyJournal())
        let state = AppState.forSnapshot()
        state.sharedSources = shared
        state.tilePins = rig.store

        rig.journal.status = JournalSystemStatus(
            capabilities: ["tiles"],
            sources_rev: nil,
            tilesPinsRev: .value("rev-1"),
            dashboardLockRevision: "lock-1"
        )
        await rig.connect()
        #expect(rig.store.availability == .on("rev-1"))
        #expect(rig.store.seenTilesOn)

        // ordinaryRouteRevoked sets wipe=true while revision is still non-nil and revoked=false:
        // must NOT re-attach the wiped identity or flip availability back to .unknown.
        state.applySharedSourceInputs(
            revision: rig.route?.identity,
            wipe: true,
            revoked: false,
            route: nil,
            sources: []
        )
        #expect(rig.store.availability == .off)
        #expect(!rig.store.seenTilesOn)
        #expect(!rig.store.tilesAvailable)
        #expect(rig.store.dashboardLockRevision == nil)

        // Reconnect, then simulate connectionVerdict.failureCause == .revoked with non-nil revision.
        await rig.connect()
        #expect(rig.store.availability == .on("rev-1"))
        #expect(rig.store.seenTilesOn)
        state.applySharedSourceInputs(
            revision: rig.route?.identity,
            wipe: false,
            revoked: true,
            route: nil,
            sources: []
        )
        #expect(rig.store.availability == .off)
        #expect(!rig.store.seenTilesOn)
        #expect(!rig.store.tilesAvailable)
        #expect(rig.store.dashboardLockRevision == nil)

        // End-to-end through AppState.observeSharedSourceInputs() with ordinaryRouteRevoked == true
        // and non-nil currentSourcePairing.
        let cred = pairing()
        let ownerState = AppState.forSnapshot(initialTunnelPairing: cred)
        ownerState.sharedSources = shared
        ownerState.tilePins = rig.store
        await rig.connect()
        #expect(rig.store.availability == .on("rev-1"))
        ownerState.tunnelLifecycleOwner.beginOrdinaryTrafficFence(for: cred)
        #expect(ownerState.tunnelLifecycleOwner.ordinaryRouteRevoked)
        ownerState.observeSharedSourceInputs()
        #expect(rig.store.availability == .off)
        #expect(!rig.store.seenTilesOn)
        #expect(!rig.store.tilesAvailable)
        await ownerState.tunnelLifecycleOwner.completeOrdinaryTrafficFence()
    }

    @Test @MainActor func ingestSkipsRedundantObservationsOnRepeatedOnAndOffReplies() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tilepins-obs-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let journal = TilesJournalFixture()
        journal.snapshot = TilePinsSnapshot(pins_rev: "rev-1", items: [item(tileA, name: "Home", at: 1)])
        let route = SharedSourceRoute(identity: "pair-1", port: 5015, incarnation: 1)
        let store = TilePins(
            transport: journal,
            statusRead: { _ in journal.status },
            directory: dir,
            sleep: { _ in try await Task.sleep(for: .seconds(3_600)) }
        )
        let onStatus = try status(#"{"capabilities":["tiles"],"tiles_pins_rev":"rev-1","dashboard_lock_revision":"lock-1"}"#)
        journal.status = onStatus
        store.update(identity: "pair-1", route: route)

        store.ingest(onStatus, route: route)
        await store.waitForPendingWork()
        #expect(store.availability == .on("rev-1"))
        #expect(FileManager.default.fileExists(atPath: dir.path))

        // Repeated identical .on reply triggers 0 @Observable invalidations.
        let onInvalidations = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking {
            _ = store.availability
            _ = store.seenTilesOn
            _ = store.dashboardLockRevision
            _ = store.pins
        } onChange: {
            onInvalidations.withLock { $0 += 1 }
        }
        store.ingest(onStatus, route: route)
        #expect(onInvalidations.withLock { $0 } == 0)

        // Transition .on -> .off invalidates and removes cached store files.
        let offStatus = try status(#"{"capabilities":[],"tiles_pins_rev":null,"dashboard_lock_revision":"lock-1"}"#)
        let transitionInvalidations = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking {
            _ = store.availability
            _ = store.seenTilesOn
            _ = store.pins
        } onChange: {
            transitionInvalidations.withLock { $0 += 1 }
        }
        store.ingest(offStatus, route: route)
        #expect(transitionInvalidations.withLock { $0 } == 1)
        #expect(store.availability == .off)
        #expect(!FileManager.default.fileExists(atPath: dir.path))

        // Plant a sentinel at `dir` so a redundant FileManager.removeItem on repeated .off would delete it.
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let sentinel = dir.appendingPathComponent("keep-me")
        try Data("ok".utf8).write(to: sentinel)

        // Repeated identical .off reply triggers 0 @Observable invalidations and skips redundant removeItem.
        let offInvalidations = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking {
            _ = store.availability
            _ = store.seenTilesOn
            _ = store.dashboardLockRevision
            _ = store.pins
        } onChange: {
            offInvalidations.withLock { $0 += 1 }
        }
        store.ingest(offStatus, route: route)
        #expect(offInvalidations.withLock { $0 } == 0)
        #expect(FileManager.default.fileExists(atPath: sentinel.path))
    }
}

/// Records poll sleeps; the first returns at once so one tick runs.
private final class SleepLog: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Duration] = []
    private var wasCancelled = false
    var durations: [Duration] { lock.withLock { recorded } }
    var cancelled: Bool { lock.withLock { wasCancelled } }
    func record(_ duration: Duration) -> Bool {
        lock.withLock {
            recorded.append(duration)
            return recorded.count == 1
        }
    }
    func markCancelled() {
        lock.withLock { wasCancelled = true }
    }
}

@MainActor
private final class StatusOnlyJournal: SharedSourceTransport {
    func systemStatus(serverURL: String) async throws -> JournalSystemStatus {
        JournalSystemStatus(capabilities: ["tiles"], sources_rev: nil, tilesPinsRev: .value("r"))
    }
    func declareSources(_ sources: [SourceDeclaration], serverURL: String) async throws {}
    func knownSources(serverURL: String) async throws -> SharedSourceSnapshot {
        throw UploadError.serverError(.init(statusCode: 500))
    }
}
