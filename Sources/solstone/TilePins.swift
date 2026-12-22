// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CryptoKit
import Foundation
import ImageIO
import Observation
import os
import UniformTypeIdentifiers

// The tiles client for `home`: whether the journal has tiles on, which tiles the owner pinned,
// and the one write `home` makes, unpinning. The tile view reads the same client, so there is
// one status reader and one pin list per app.

/// What the journal says about tiles for this pairing.
enum TilesAvailability: Equatable, Sendable {
    /// No `tiles` capability, or no pins revision: a journal without tiles. `home` shows nothing.
    case off
    /// Tiles are on but the journal couldn't read its tiles registry. The last list stays.
    case unreadable
    /// Tiles are on, at this pins revision.
    case on(String)
    /// The journal can't be reached right now. The last list stays, drawn quieter.
    case unknown
    /// The journal refused this device's tiles request. The pairing is untouched, the list stays.
    case unavailable
}

/// Reads the status reply, keeping an absent pins revision and a `null` one apart.
func decodeTilesAvailability(_ status: JournalSystemStatus) -> TilesAvailability {
    guard status.capabilities?.contains("tiles") == true else { return .off }
    switch status.tilesPinsRev {
    case .absent: return .off
    case .null: return .unreadable
    case .value(let revision): return .on(revision)
    }
}

// MARK: - the pin list

struct TileIconRef: Codable, Equatable, Sendable {
    let cid: String
    let content_type: String
    var sizes: String?
    var purpose: String?
}

/// Where a pinned tile came from, as its card says it.
enum TilePinOrigin: Equatable, Sendable, Codable {
    case agent(label: String)
    case ownerFile
    case record(handle: String?)
    /// A kind this app doesn't know yet. The card leaves the line empty.
    case other

    private enum CodingKeys: String, CodingKey { case kind, label, handle_hint }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decodeIfPresent(String.self, forKey: .kind) {
        case "agent":
            self = .agent(label: (try? container.decode(String.self, forKey: .label)) ?? "")
        case "owner_file":
            self = .ownerFile
        case "atproto_record":
            self = .record(handle: try? container.decodeIfPresent(String.self, forKey: .handle_hint))
        default:
            self = .other
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .agent(let label):
            try container.encode("agent", forKey: .kind)
            try container.encode(label, forKey: .label)
        case .ownerFile:
            try container.encode("owner_file", forKey: .kind)
        case .record(let handle):
            try container.encode("atproto_record", forKey: .kind)
            try container.encodeIfPresent(handle, forKey: .handle_hint)
        case .other:
            try container.encode("other", forKey: .kind)
        }
    }
}

/// One pinned tile: package metadata only, never anything from the journal's memories.
struct TilePinItem: Codable, Equatable, Sendable, Identifiable {
    let tile_id: String
    let manifest_cid: String
    let name: String
    var short_name: String?
    var theme_color: String?
    var background_color: String?
    var icons: [TileIconRef]
    let origin: TilePinOrigin
    let pinned_at_ms: Int64

    var id: String { tile_id }

    /// `short_name` when it has words, else `name`.
    var title: String {
        let short = short_name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return short.isEmpty ? name.trimmingCharacters(in: .whitespacesAndNewlines) : short
    }

    init(
        tile_id: String, manifest_cid: String, name: String, short_name: String? = nil,
        theme_color: String? = nil, background_color: String? = nil, icons: [TileIconRef] = [],
        origin: TilePinOrigin, pinned_at_ms: Int64
    ) {
        self.tile_id = tile_id
        self.manifest_cid = manifest_cid
        self.name = name
        self.short_name = short_name
        self.theme_color = theme_color
        self.background_color = background_color
        self.icons = icons
        self.origin = origin
        self.pinned_at_ms = pinned_at_ms
    }

    private enum CodingKeys: String, CodingKey {
        case tile_id, manifest_cid, name, short_name, theme_color, background_color, icons, origin, pinned_at_ms
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tile_id = try container.decode(String.self, forKey: .tile_id)
        manifest_cid = try container.decode(String.self, forKey: .manifest_cid)
        name = try container.decode(String.self, forKey: .name)
        short_name = try container.decodeIfPresent(String.self, forKey: .short_name)
        theme_color = try container.decodeIfPresent(String.self, forKey: .theme_color)
        background_color = try container.decodeIfPresent(String.self, forKey: .background_color)
        icons = (try? container.decodeIfPresent([TileIconRef].self, forKey: .icons)) ?? []
        origin = (try? container.decode(TilePinOrigin.self, forKey: .origin)) ?? .other
        pinned_at_ms = try container.decode(Int64.self, forKey: .pinned_at_ms)
    }

    /// A tile id and CID go into request paths, so only plain ids are kept.
    var isWellFormed: Bool {
        tileIDIsSafe(tile_id) && cidIsSafe(manifest_cid) && !title.isEmpty
    }
}

struct TilePinsSnapshot: Decodable, Equatable, Sendable {
    let pins_rev: String
    let items: [TilePinItem]
}

func tileIDIsSafe(_ id: String) -> Bool {
    (1...64).contains(id.utf8.count) && id.utf8.allSatisfy { byte in
        (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
            || byte == 0x5F || byte == 0x2D
    }
}

func cidIsSafe(_ cid: String) -> Bool {
    (1...128).contains(cid.utf8.count) && cid.utf8.allSatisfy { byte in
        (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
    }
}

// MARK: - transport

enum TilePinsFetch: Equatable, Sendable {
    case notModified
    case snapshot(TilePinsSnapshot)
}

protocol TilePinsTransport: Sendable {
    func tilePins(serverURL: String, ifNoneMatch revision: String?) async throws -> TilePinsFetch
    func tileBlob(serverURL: String, cid: String, maxBytes: Int) async throws -> Data
    func setTilePinned(serverURL: String, tileID: String, pinned: Bool) async throws
}

enum TileUnpinResult: Equatable, Sendable {
    case removed
    /// The journal refused this device's tiles request. Nothing was unpaired.
    case unavailable
    case failed
}

// MARK: - icons

enum TileIconRules {
    static let chipPoints = 34
    static let maxBytes = 256 * 1024
    static let maxPixels = 1024
    static let contentTypes: Set<String> = ["image/png", "image/jpeg", "image/webp"]
    static let imageTypes: Set<String> = [UTType.png.identifier, UTType.jpeg.identifier, UTType.webP.identifier]
}

/// The icon a card draws: PNG, JPEG or WebP, for any purpose, the smallest at least twice the
/// chip's size, else the largest there is. Nil means the card draws a letter.
func chooseTileIcon(_ icons: [TileIconRef], chipPoints: Int = TileIconRules.chipPoints) -> TileIconRef? {
    let wanted = chipPoints * 2
    let usable = icons.filter { icon in
        guard TileIconRules.contentTypes.contains(icon.content_type.lowercased()), cidIsSafe(icon.cid) else { return false }
        guard let purpose = icon.purpose?.trimmingCharacters(in: .whitespaces), !purpose.isEmpty else { return true }
        return purpose.lowercased().split(separator: " ").contains("any")
    }
    func size(_ icon: TileIconRef) -> Int? {
        let sides = (icon.sizes ?? "").lowercased().split(separator: " ").compactMap { pair -> Int? in
            let parts = pair.split(separator: "x")
            guard parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]) else { return nil }
            return min(w, h)
        }
        return sides.max()
    }
    let bigEnough = usable.filter { (size($0) ?? 0) >= wanted }.sorted { size($0)! < size($1)! }
    if let first = bigEnough.first { return first }
    let unsized = usable.filter { size($0) == nil }
    if let first = unsized.first { return first }
    return usable.sorted { (size($0) ?? 0) > (size($1) ?? 0) }.first
}

/// The SHA-256 digest a raw-codec CIDv1 names (`b` + lowercase base32 of `01 55 12 20` and 32 digest
/// bytes), or nil when `cid` isn't one.
func rawTileCIDDigest(_ cid: String) -> Data? {
    guard cid.first == "b" else { return nil }
    var out = Data()
    var buffer: UInt64 = 0
    var bits = 0
    for byte in cid.utf8.dropFirst() {
        let value: UInt64
        switch byte {
        case UInt8(ascii: "a")...UInt8(ascii: "z"): value = UInt64(byte - UInt8(ascii: "a"))
        case UInt8(ascii: "2")...UInt8(ascii: "7"): value = UInt64(byte - UInt8(ascii: "2") + 26)
        default: return nil
        }
        buffer = (buffer << 5) | value
        bits += 5
        if bits >= 8 {
            bits -= 8
            out.append(UInt8((buffer >> UInt64(bits)) & 0xFF))
            buffer &= (1 << UInt64(bits)) - 1
        }
    }
    let prefix = Data([0x01, 0x55, 0x12, 0x20])
    guard out.count == prefix.count + 32, out.prefix(prefix.count) == prefix else { return nil }
    return out.suffix(32)
}

/// True when `data` is the blob `cid` names. An icon that fails this is neither stored nor drawn.
func tileIconMatchesCID(_ cid: String, _ data: Data) -> Bool {
    guard let digest = rawTileCIDDigest(cid) else { return false }
    return Data(SHA256.hash(data: data)) == digest
}

/// True when the platform's decoder reads these bytes as one PNG, JPEG or WebP image within the caps.
func tileIconIsDrawable(_ data: Data) -> Bool {
    guard !data.isEmpty, data.count <= TileIconRules.maxBytes,
          let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
          let type = CGImageSourceGetType(source) as String?,
          TileIconRules.imageTypes.contains(type),
          CGImageSourceGetCount(source) >= 1,
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? Int,
          let height = properties[kCGImagePropertyPixelHeight] as? Int
    else { return false }
    return width > 0 && height > 0 && width <= TileIconRules.maxPixels && height <= TileIconRules.maxPixels
}

// MARK: - the store

/// The tiles client. One per app. It keeps the last pin list and icon bytes for this pairing on
/// this Mac, in private storage left out of backups, so pinned cards stay on `home` across an
/// offline relaunch. Both are package metadata, never journal data. They go on unpair, on
/// re-pair, and on the first status that says tiles are off.
@MainActor @Observable
final class TilePins {
    static let pollInterval: Duration = .seconds(30)
    static let maxPins = 128

    struct Stored: Codable, Equatable {
        let identity: String
        var revision: String
        var items: [TilePinItem]
    }

    @ObservationIgnored var tileAccessLost: (() -> Void)?
    @ObservationIgnored var tileStatusUnavailable: (() -> Void)?
    private(set) var availability: TilesAvailability = .unknown
    private(set) var seenTilesOn = false
    /// `home` says the last try at removing a tile failed. The next try clears it.
    var unpinFailed = false
    /// Passed through from status for the tile view; `home` doesn't change with it.
    private(set) var dashboardLockRevision: String?
    private(set) var stored: Stored?
    private var icons: [String: Data] = [:]
    private var hidden: Set<String> = []
    private var identity: String?
    private(set) var route: SharedSourceRoute?
    private var homeVisible = false
    private var journalVisible = false
    private var tileOpen = false

    @ObservationIgnored private let transport: any TilePinsTransport
    @ObservationIgnored private let statusRead: @MainActor (SharedSourceRoute) async throws -> JournalSystemStatus
    @ObservationIgnored private let directory: URL?
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var checkTask: Task<Void, Never>?
    @ObservationIgnored private var checkAgain = false
    @ObservationIgnored private var pinsTask: Task<Void, Never>?
    @ObservationIgnored private var pinsAgain = false
    @ObservationIgnored private var iconTask: Task<Void, Never>?
    @ObservationIgnored private var failedIcons: Set<String> = []
    @ObservationIgnored private var storeDirCleared = false

    init(
        transport: any TilePinsTransport,
        statusRead: @escaping @MainActor (SharedSourceRoute) async throws -> JournalSystemStatus,
        directory: URL?,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.transport = transport
        self.statusRead = statusRead
        self.directory = directory
        self.sleep = sleep
        loadFromDisk()
    }

    /// `~/Library/Application Support/Solstone/tiles-home`.
    static func defaultDirectory() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Solstone", isDirectory: true)
            .appendingPathComponent("tiles-home", isDirectory: true)
    }

    // MARK: what readers see

    /// The pinned tiles for this pairing, in the journal's order. Empty while tiles are off.
    var pins: [TilePinItem] {
        guard availability != .off, let stored, let identity, stored.identity == identity else { return [] }
        return stored.items.filter { !hidden.contains($0.tile_id) }
    }

    /// The journal can't be reached, so the cards go quieter and say they open when connected.
    var isOffline: Bool { availability == .unknown }

    /// Whether this pairing has tiles at all. With tiles dark, `home` is exactly what it was.
    var tilesLit: Bool {
        switch availability {
        case .on, .unreadable, .unavailable: return true
        case .off: return false
        case .unknown: return !pins.isEmpty
        }
    }

    /// Whether the journal window should advertise `tile.open`. Stays true across
    /// transient offline and 403 states after tiles were confirmed on so dashboard opens
    /// surface offline or unavailable instead of claiming tiles are unsupported.
    var tilesAvailable: Bool {
        switch availability {
        case .on, .unreadable, .unavailable:
            return true
        case .unknown:
            return seenTilesOn
        case .off:
            return false
        }
    }

    /// True when opening or navigating to `/app/tiles/` should re-read status.
    var needsTilesRecheck: Bool {
        switch availability {
        case .off, .unknown:
            return true
        case .on, .unreadable, .unavailable:
            return false
        }
    }

    /// The bytes of the icon this tile's card draws, when they were fetched and drawable.
    func iconData(for item: TilePinItem) -> Data? {
        guard let icon = chooseTileIcon(item.icons) else { return nil }
        return icons[icon.cid]
    }

    // MARK: inputs

    /// The pairing and its route, from the app's shared-source inputs. A different pairing's list goes.
    func update(identity next: String?, route nextRoute: SharedSourceRoute?) {
        if let next, let stored, stored.identity != next { clearStore() }
        if next != identity {
            identity = next
            hidden = []
            unpinFailed = false
            dashboardLockRevision = nil
            if let next, stored?.identity == next {
                seenTilesOn = true
            } else {
                seenTilesOn = false
            }
            availability = next == nil ? .off : .unknown
        }
        guard nextRoute != route else { return }
        route = nextRoute
        pinsTask?.cancel()
        pinsTask = nil
        iconTask?.cancel()
        iconTask = nil
        if nextRoute == nil {
            if availability != .off { availability = .unknown }
        } else {
            refresh()
        }
        reschedulePoll()
    }

    /// Unpaired, or the pairing was revoked: nothing of it stays.
    func wipe() {
        clearStore()
        identity = nil
        route = nil
        hidden = []
        unpinFailed = false
        seenTilesOn = false
        availability = .off
        dashboardLockRevision = nil
        pollTask?.cancel()
        pollTask = nil
        checkTask?.cancel()
        checkTask = nil
        pinsTask?.cancel()
        pinsTask = nil
        iconTask?.cancel()
        iconTask = nil
    }

    func setHomeVisible(_ visible: Bool) {
        guard visible != homeVisible else { return }
        homeVisible = visible
        if visible { refresh() }
        reschedulePoll()
    }

    /// The open Journal window keeps status polling active even while `home` is closed.
    func setJournalVisible(_ visible: Bool) {
        guard visible != journalVisible else { return }
        journalVisible = visible
        if visible { refresh() }
        reschedulePoll()
    }

    /// The tile view says when a tile is open, so a lock change reaches it while it covers `home`.
    func setTileOpen(_ open: Bool) {
        guard open != tileOpen else { return }
        tileOpen = open
        reschedulePoll()
    }

    /// Connect, foreground, window focus, or a pin change: read status now.
    func refresh() {
        guard route != nil else { return }
        if checkTask != nil {
            checkAgain = true
            return
        }
        checkTask = Task { [weak self] in
            guard let self else { return }
            repeat {
                checkAgain = false
                await runCheck()
            } while checkAgain && !Task.isCancelled
            // A cancelled task was already replaced by whoever cancelled it.
            if !Task.isCancelled { checkTask = nil }
        }
    }

    /// Read status once, now, and wait for it: an open with no answer yet, a link, or a
    /// dropped tile session deciding whether to renew. No poller.
    func checkNow() async {
        guard route != nil else { return }
        await runCheck()
    }

    func waitForPendingWork() async {
        while let task = checkTask ?? pinsTask ?? iconTask {
            await task.value
        }
    }

    /// A status reply, from this client's own read or any other reader of the same request.
    func ingest(_ status: JournalSystemStatus, route target: SharedSourceRoute) {
        guard target == route else { return }
        if dashboardLockRevision != status.dashboardLockRevision {
            dashboardLockRevision = status.dashboardLockRevision
        }
        switch decodeTilesAvailability(status) {
        case .off:
            clearStore()
            if seenTilesOn { seenTilesOn = false }
            if availability != .off { availability = .off }
        case .unreadable:
            if !seenTilesOn { seenTilesOn = true }
            if availability != .unreadable { availability = .unreadable }
        case .on(let revision):
            if !seenTilesOn { seenTilesOn = true }
            if availability != .on(revision) { availability = .on(revision) }
            if stored?.identity != target.identity || stored?.revision != revision {
                fetchPins()
            } else {
                fetchMissingIcons()
            }
        case .unknown, .unavailable:
            break
        }
    }

    // MARK: unpin

    func unpin(tileId: String) async -> TileUnpinResult {
        guard let target = route, tileIDIsSafe(tileId) else { return .failed }
        hidden.insert(tileId)
        do {
            try await transport.setTilePinned(serverURL: target.base, tileID: tileId, pinned: false)
            hidden.remove(tileId)
            guard target == route else { return .removed }
            if var next = stored, next.identity == target.identity {
                next.items.removeAll { $0.tile_id == tileId }
                stored = next
                persist()
            }
            refresh()
            return .removed
        } catch {
            hidden.remove(tileId)
            guard target == route else { return .failed }
            if case UploadError.serverError(let refusal) = error, refusal.statusCode == 403 {
                availability = .unavailable
                tileAccessLost?()
                return .unavailable
            }
            refresh()
            return .failed
        }
    }

    // MARK: work

    private func runCheck() async {
        guard let target = route else { return }
        do {
            let status = try await statusRead(target)
            ingest(status, route: target)
        } catch is CancellationError {
            return
        } catch {
            guard target == route, !Task.isCancelled else { return }
            if availability != .off { availability = .unknown }
            if case UploadError.serverError(let refusal) = error, refusal.statusCode == 403 {
                tileAccessLost?()
            } else {
                tileStatusUnavailable?()
            }
        }
    }

    private func reschedulePoll() {
        let shouldPoll = route != nil && (homeVisible || journalVisible || tileOpen)
        if !shouldPoll {
            pollTask?.cancel()
            pollTask = nil
            return
        }
        guard pollTask == nil else { return }
        let sleep = self.sleep
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await sleep(Self.pollInterval) } catch { return }
                guard let self, !Task.isCancelled else { return }
                refresh()
            }
        }
    }

    private func fetchPins() {
        if pinsTask != nil {
            pinsAgain = true
            return
        }
        pinsTask = Task { [weak self] in
            guard let self else { return }
            repeat {
                pinsAgain = false
                await runPins()
            } while pinsAgain && !Task.isCancelled
            if !Task.isCancelled { pinsTask = nil }
        }
    }

    private func runPins() async {
        guard let target = route else { return }
        let etag = stored?.identity == target.identity ? stored?.revision : nil
        do {
            let result = try await transport.tilePins(serverURL: target.base, ifNoneMatch: etag)
            guard target == route, !Task.isCancelled else { return }
            switch result {
            case .notModified:
                seenTilesOn = true
                if let etag { availability = .on(etag) }
                fetchMissingIcons()
            case .snapshot(let snapshot):
                replace(snapshot, identity: target.identity)
            }
        } catch is CancellationError {
            return
        } catch {
            guard target == route else { return }
            apply(error)
        }
    }

    private func apply(_ error: Error) {
        guard case UploadError.serverError(let refusal) = error else {
            if availability != .off { availability = .unknown }
            return
        }
        switch refusal.statusCode {
        case 404:
            // The journal has no tiles routes: tiles are off.
            clearStore()
            seenTilesOn = false
            availability = .off
            tileAccessLost?()
        case 403:
            // Not now, for this device. The pairing is left alone.
            availability = .unavailable
            tileAccessLost?()
        case 503:
            // `registry_corrupt`: the journal couldn't read its registry. Keep the list.
            availability = .unreadable
        default:
            if availability != .off { availability = .unknown }
        }
    }

    private func replace(_ snapshot: TilePinsSnapshot, identity owner: String) {
        let items = Array(snapshot.items.filter(\.isWellFormed).prefix(Self.maxPins))
        stored = Stored(identity: owner, revision: snapshot.pins_rev, items: items)
        seenTilesOn = true
        availability = .on(snapshot.pins_rev)
        let wanted = Set(items.compactMap { chooseTileIcon($0.icons)?.cid })
        for cid in icons.keys where !wanted.contains(cid) {
            icons[cid] = nil
            removeIconFile(cid)
        }
        persist()
        failedIcons = []
        fetchMissingIcons()
    }

    private func fetchMissingIcons() {
        guard iconTask == nil, let target = route, let stored, stored.identity == target.identity else { return }
        var seen: Set<String> = []
        let missing = stored.items.compactMap { chooseTileIcon($0.icons)?.cid }
            .filter { icons[$0] == nil && !failedIcons.contains($0) && seen.insert($0).inserted }
        guard !missing.isEmpty else { return }
        iconTask = Task { [weak self] in
            guard let self else { return }
            for cid in missing {
                guard target == route, !Task.isCancelled else { break }
                do {
                    let data = try await transport.tileBlob(serverURL: target.base, cid: cid, maxBytes: TileIconRules.maxBytes)
                    guard target == route else { break }
                    if tileIconIsDrawable(data), tileIconMatchesCID(cid, data) {
                        icons[cid] = data
                        persistIcon(cid, data)
                    } else {
                        Logger.upload.debug("A tile icon was refused: \(cid, privacy: .public)")
                        failedIcons.insert(cid)
                    }
                } catch is CancellationError {
                    break
                } catch {
                    // A failed icon falls back to the letter; the next pin list tries again.
                    failedIcons.insert(cid)
                }
            }
            if !Task.isCancelled { iconTask = nil }
        }
    }

    // MARK: disk

    private var pinsFile: URL? { directory?.appendingPathComponent("pins.json") }

    private func iconFile(_ cid: String) -> URL? {
        guard cidIsSafe(cid) else { return nil }
        return directory?.appendingPathComponent("icons", isDirectory: true).appendingPathComponent(cid)
    }

    private func loadFromDisk() {
        guard let pinsFile, let data = try? Data(contentsOf: pinsFile),
              let saved = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        stored = saved
        for cid in Set(saved.items.compactMap({ chooseTileIcon($0.icons)?.cid })) {
            if let url = iconFile(cid), let bytes = try? Data(contentsOf: url), tileIconIsDrawable(bytes),
               tileIconMatchesCID(cid, bytes) {
                icons[cid] = bytes
            }
        }
    }

    private func prepareDirectory() -> Bool {
        guard var directory else { return false }
        let manager = FileManager.default
        do {
            try manager.createDirectory(
                at: directory.appendingPathComponent("icons", isDirectory: true),
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            storeDirCleared = false
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
            return true
        } catch {
            Logger.upload.error("Couldn't prepare the pinned tiles folder: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private func persist() {
        guard let pinsFile, let stored, prepareDirectory() else { return }
        do {
            try JSONEncoder().encode(stored).write(to: pinsFile, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: pinsFile.path)
        } catch {
            Logger.upload.error("Couldn't save the pinned tiles: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func persistIcon(_ cid: String, _ data: Data) {
        guard let url = iconFile(cid), prepareDirectory() else { return }
        do {
            try data.write(to: url, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            Logger.upload.error("Couldn't save a tile icon: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func removeIconFile(_ cid: String) {
        guard let url = iconFile(cid) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private func clearStore() {
        if stored != nil { stored = nil }
        if !icons.isEmpty { icons = [:] }
        if !failedIcons.isEmpty { failedIcons = [] }
        if !storeDirCleared, let directory {
            do {
                try FileManager.default.removeItem(at: directory)
                storeDirCleared = true
            } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError {
                storeDirCleared = true
            } catch {
                // Keep storeDirCleared == false so a later .off or wipe() retries cleanup.
            }
        }
    }
}
