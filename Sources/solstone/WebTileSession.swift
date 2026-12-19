// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc
//
// The tile view's journal side: what a Web Tile's package, session and reads look like on the
// wire, and the one open flow every entry point runs. Keep this file byte-identical in
// solstone-macos and solstone-swift; each app supplies its own `WebTileOpenEnvironment`.

import CryptoKit
import Foundation
#if canImport(TileHostKit)
import TileHostKit
#endif

// MARK: - identifiers and links

/// What opening a tile came to. Callers can ignore it: the tile view shows every outcome itself.
nonisolated enum WebTileOpenResult: Equatable, Sendable {
    case opened
    case unsupported(reason: String)
    case unavailable(reason: String)

    var status: String {
        switch self {
        case .opened: "opened"
        case .unsupported: "unsupported"
        case .unavailable: "unavailable"
        }
    }

    var reason: String? {
        switch self {
        case .opened: nil
        case .unsupported(let reason), .unavailable(let reason): reason
        }
    }
}

nonisolated enum WebTileID {
    /// `tl_` and 24 lowercase hex digits: the journal's random tile id.
    static func isValid(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 27, bytes.starts(with: Array("tl_".utf8)) else { return false }
        return bytes.dropFirst(3).allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

/// `solstone://tile/<tl_…>`, and nothing else: no user, port, query, fragment or extra segment.
nonisolated enum WebTileLink {
    static func tileID(from raw: String) -> String? {
        guard raw.utf8.count <= 64,
              !raw.contains("#"), !raw.contains("?"),
              let components = URLComponents(string: raw),
              components.scheme?.lowercased() == "solstone",
              components.host?.lowercased() == "tile",
              components.user == nil, components.password == nil, components.port == nil,
              components.query == nil, components.fragment == nil
        else { return nil }
        let path = components.percentEncodedPath
        guard path.hasPrefix("/") else { return nil }
        let id = String(path.dropFirst())
        return WebTileID.isValid(id) ? id : nil
    }
}

/// Multibase base32 (`b…`) CID strings, as the journal writes them, to the binary CIDv1 the
/// host checks blobs against.
nonisolated enum WebTileCID {
    static let raw: UInt8 = 0x55
    static let dagCBOR: UInt8 = 0x71
    private static let alphabet = Array("abcdefghijklmnopqrstuvwxyz234567".utf8)

    /// The binary CID, or nil unless it is CIDv1 with `codec`, sha2-256 and a 32-byte digest.
    static func decode(_ text: String, codec: UInt8) -> Data? {
        let bytes = Array(text.utf8)
        guard bytes.count == 59, bytes.first == UInt8(ascii: "b") else { return nil }
        var out: [UInt8] = []
        var buffer: UInt32 = 0
        var bits = 0
        for byte in bytes.dropFirst() {
            guard let value = alphabet.firstIndex(of: byte) else { return nil }
            buffer = (buffer << 5) | UInt32(value)
            bits += 5
            if bits >= 8 {
                bits -= 8
                out.append(UInt8((buffer >> UInt32(bits)) & 0xFF))
            }
        }
        guard buffer & ((1 << UInt32(bits)) - 1) == 0,
              out.count == 36,
              out[0] == 0x01, out[1] == codec, out[2] == 0x12, out[3] == 0x20
        else { return nil }
        return Data(out)
    }

    static func encode(_ cid: Data) -> String {
        var text = "b"
        var buffer: UInt32 = 0
        var bits = 0
        for byte in cid {
            buffer = (buffer << 8) | UInt32(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                text.unicodeScalars.append(UnicodeScalar(alphabet[Int((buffer >> UInt32(bits)) & 31)]))
            }
        }
        if bits > 0 {
            text.unicodeScalars.append(UnicodeScalar(alphabet[Int((buffer << UInt32(5 - bits)) & 31)]))
        }
        return text
    }

    static func blobCID(of bytes: Data) -> Data {
        Data([0x01, raw, 0x12, 0x20]) + Data(SHA256.hash(data: bytes))
    }
}

/// A journal record path a tile's `host_action` may open, checked before anything navigates.
nonisolated struct WebTileRecordPath: Equatable, Sendable {
    let path: String
    let query: String?
    let fragment: String?

    private static func pathByte(_ b: UInt8) -> Bool {
        (48...57).contains(b) || (65...90).contains(b) || (97...122).contains(b)
            || b == UInt8(ascii: "/") || b == UInt8(ascii: "_") || b == UInt8(ascii: ".")
            || b == UInt8(ascii: "~") || b == UInt8(ascii: "-")
    }

    private static func tailByte(_ b: UInt8) -> Bool {
        pathByte(b) || Array("%!$&'()*+,;=:@?".utf8).contains(b)
    }

    /// `%00`-`%1f` and `%7f`: a control character, percent-encoded.
    private static func encodesControl(_ lowered: String) -> Bool {
        let bytes = Array(lowered.utf8)
        guard bytes.count >= 3 else { return false }
        for i in 0..<(bytes.count - 2) where bytes[i] == UInt8(ascii: "%") {
            let hi = bytes[i + 1], lo = bytes[i + 2]
            let hex = (48...57).contains(lo) || (97...102).contains(lo)
            if hex && (hi == UInt8(ascii: "0") || hi == UInt8(ascii: "1")) { return true }
            if hi == UInt8(ascii: "7") && lo == UInt8(ascii: "f") { return true }
        }
        return false
    }

    init?(_ raw: String) {
        let bytes = Array(raw.utf8)
        guard (5...2048).contains(bytes.count), raw.hasPrefix("/app/") else { return nil }
        let lowered = raw.lowercased()
        guard !raw.contains("//"), !raw.contains(".."), !raw.contains("\\"),
              !lowered.contains("%2e"), !lowered.contains("%2f"), !lowered.contains("%5c"),
              !Self.encodesControl(lowered)
        else { return nil }
        let hashParts = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let beforeHash = String(hashParts[0])
        let fragment = hashParts.count == 2 ? String(hashParts[1]) : nil
        let queryParts = beforeHash.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let path = String(queryParts[0])
        let query = queryParts.count == 2 ? String(queryParts[1]) : nil
        guard path.utf8.allSatisfy(Self.pathByte) else { return nil }
        if let query { guard !query.isEmpty, query.utf8.allSatisfy(Self.tailByte) else { return nil } }
        if let fragment {
            guard !fragment.isEmpty, !fragment.contains("#"), fragment.utf8.allSatisfy(Self.tailByte) else { return nil }
        }
        self.path = path
        self.query = query
        self.fragment = fragment
    }
}

// MARK: - package

/// Text the tile's author or the journal supplies for the native bar: one line, no control or
/// invisible format characters (bidirectional overrides included), at most `maxCharacters`.
nonisolated enum WebTileBarText {
    static let maxCharacters = 80

    static func line(_ raw: String) -> String {
        var out = String.UnicodeScalarView()
        var space = false
        for scalar in raw.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator, .spaceSeparator:
                space = !out.isEmpty
            case .format where scalar.value != 0x200D, .surrogate, .privateUse, .unassigned:
                // Bidirectional overrides and other invisible marks go; a joiner inside an
                // emoji stays.
                continue
            default:
                if space { out.append(" ") }
                space = false
                out.append(scalar)
            }
        }
        let line = String(out)
        return line.count <= maxCharacters ? line : String(line.prefix(maxCharacters - 1)) + "\u{2026}"
    }
}

/// `GET /app/tiles/api/tiles/{id}/package`.
nonisolated struct WebTileDescriptor: Decodable, Sendable, Equatable {
    struct Resource: Decodable, Sendable, Equatable {
        let path: String
        let cid: String
        let size: UInt64
        let content_type: String
        let headers: [String: String]?
    }

    let tile_id: String
    let manifest_cid: String
    let name: String
    let short_name: String?
    let resources: [Resource]

    static let maxResources = 256
    static let maxAssetBytes: UInt64 = 8 * 1024 * 1024
    static let maxTotalBytes: UInt64 = 32 * 1024 * 1024

    var title: String {
        let line = WebTileBarText.line(name)
        return line.isEmpty ? WebTileBarText.line(short_name ?? "") : line
    }

    /// The host's entries for these resources. Only a resource's own CSP is carried; every other
    /// response header comes from the host.
    func entries() throws -> [TileResource] {
        guard resources.count <= Self.maxResources else { throw WebTileFailure.broken }
        var total: UInt64 = 0
        return try resources.map { resource in
            guard resource.size <= Self.maxAssetBytes,
                  let cid = WebTileCID.decode(resource.cid, codec: WebTileCID.raw)
            else { throw WebTileFailure.broken }
            total += resource.size
            guard total <= Self.maxTotalBytes else { throw WebTileFailure.broken }
            let csp = resource.headers?.first { $0.key.lowercased() == "content-security-policy" }?.value
            return TileResource(path: resource.path, cid: cid, mime: resource.content_type, contentSecurityPolicy: csp)
        }
    }
}

/// Why an open or a read stopped, in the dashboard bridge's terms.
nonisolated enum WebTileFailure: Error, Equatable, Sendable {
    /// The journal can't be reached.
    case offline
    /// The journal has no such tile: removed, or never there.
    case notAvailable
    /// The journal is at its open-session limit.
    case busy
    /// The journal is there but didn't answer in time.
    case timedOut
    /// The journal no longer knows the session.
    case sessionGone
    /// The package or session didn't check out, or the journal refused for another reason.
    case broken
    /// The journal refused the tile routes to this device (`403`). Never a reason to unpair.
    case refused

    var result: WebTileOpenResult {
        switch self {
        case .offline: .unavailable(reason: "journal_offline")
        case .busy, .timedOut: .unavailable(reason: "busy")
        case .notAvailable, .sessionGone, .broken, .refused: .unavailable(reason: "not_available")
        }
    }

    /// The line shown in place of the tile for a card or a link.
    var notice: WebTileNotice {
        switch self {
        case .offline: .offline
        case .notAvailable, .sessionGone: .closed
        case .busy: .busy
        case .timedOut, .broken, .refused: .cantOpen
        }
    }

    /// A journal error reply, by its status and `reason_code`.
    static func from(status: Int, body: Data) -> WebTileFailure {
        if status == 403 { return .refused }
        let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        switch object?["reason_code"] as? String {
        case "session_not_found": return .sessionGone
        case "tile_not_found": return .notAvailable
        case "session_limit": return .busy
        default: return .broken
        }
    }

    /// A request that got no reply: a timeout means the journal is there but slow.
    static func from(transport error: Error) -> WebTileFailure {
        if error is WebTileTimeout || (error as? URLError)?.code == .timedOut { return .timedOut }
        return .offline
    }
}

/// A transport's deadline passed before the journal answered.
nonisolated struct WebTileTimeout: Error, Equatable, Sendable {}

nonisolated struct WebTileHTTPReply: Sendable {
    let status: Int
    let body: Data
}

/// The journal routes a tile uses. A thrown error is a transport failure (journal unreachable);
/// an HTTP error comes back as a reply.
@MainActor
protocol WebTileTransport: AnyObject {
    /// A separate read started now. A shared poll could predate this session.
    func freshState() async -> WebTilesState
    func package(tileId: String) async throws -> WebTileHTTPReply
    func blob(cid: String) async throws -> Data
    func openSession(tileId: String) async throws -> WebTileHTTPReply
    func data(sessionId: String, body: Data) async throws -> WebTileHTTPReply
    func closeSession(sessionId: String) async
}

/// Package blobs by content address in the app's caches. Hash-checked before every write and on
/// every read, so a bad file is a miss. Nothing else is ever stored.
nonisolated struct WebTileBlobCache: Sendable {
    let directory: URL
    let budget: Int

    init(directory: URL, budget: Int = Self.maxBytes) {
        self.directory = directory
        self.budget = budget
    }

    // A pairing change and its replacement can use different handles for one directory.
    // Invalidate pending loads immediately and order all disk work behind the wipe.
    private static let disk = DispatchQueue(label: "WebTileBlobCache")
    @MainActor private static var generations: [URL: UInt64] = [:]
    @MainActor var generation: UInt64 { Self.generations[directory, default: 0] }

    @MainActor func forgetJournal() {
        Self.generations[directory, default: 0] &+= 1
        Self.disk.async { wipe() }
    }

    @MainActor func lookup(_ cid: Data) async -> Data? {
        await withCheckedContinuation { continuation in
            Self.disk.async { continuation.resume(returning: read(cid)) }
        }
    }

    @MainActor func commit(_ misses: [Data: Data], generation: UInt64) async {
        guard self.generation == generation else { return }
        await withCheckedContinuation { continuation in
            Self.disk.async {
                for (cid, bytes) in misses { write(bytes, cid: cid) }
                trim(maxBytes: budget)
                continuation.resume()
            }
        }
    }

    static func `default`() -> WebTileBlobCache? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first.map {
            // Under the app's own folder: the Mac app isn't sandboxed, so `Caches` is shared.
            WebTileBlobCache(directory: $0
                .appendingPathComponent(Bundle.main.bundleIdentifier ?? "solstone", isDirectory: true)
                .appendingPathComponent("web-tiles", isDirectory: true))
        }
    }

    private func url(_ cid: Data) -> URL {
        directory.appendingPathComponent(WebTileCID.encode(cid), isDirectory: false)
    }

    func read(_ cid: Data) -> Data? {
        guard let data = try? Data(contentsOf: url(cid)), WebTileCID.blobCID(of: data) == cid else { return nil }
        return data
    }

    func write(_ data: Data, cid: Data) {
        guard WebTileCID.blobCID(of: data) == cid else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: url(cid), options: [.atomic])
    }

    /// The most the cache keeps; the least recently written go first.
    static let maxBytes = 64 * 1024 * 1024

    func trim(maxBytes: Int = WebTileBlobCache.maxBytes) {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return }
        var entries = files.compactMap { file -> (URL, Int, Date)? in
            guard let values = try? file.resourceValues(forKeys: Set(keys)) else { return nil }
            return (file, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.1 }
        entries.sort { $0.2 < $1.2 }
        for (file, size, _) in entries where total > maxBytes {
            try? FileManager.default.removeItem(at: file)
            total -= size
        }
    }

    /// Unpairing or pairing another journal empties it: a package can carry journal data.
    func wipe() {
        try? FileManager.default.removeItem(at: directory)
    }
}

nonisolated struct WebTileLoadedPackage: Sendable {
    let descriptor: WebTileDescriptor
    /// The descriptor as the journal sent it, for the fields each app reads itself (`origin`).
    let descriptorBody: Data
    let package: TilePackage
}

@MainActor
enum WebTilePackageLoader {
    /// The descriptor, fresh, then each blob cache-first, every byte checked against its CID.
    static func load(tileId: String, transport: any WebTileTransport, cache: WebTileBlobCache?) async throws -> WebTileLoadedPackage {
        let generation = cache?.generation
        let reply: WebTileHTTPReply
        do { reply = try await transport.package(tileId: tileId) } catch is CancellationError { throw CancellationError() } catch { throw WebTileFailure.from(transport: error) }
        guard reply.status == 200 else { throw WebTileFailure.from(status: reply.status, body: reply.body) }
        guard let descriptor = try? JSONDecoder().decode(WebTileDescriptor.self, from: reply.body),
              descriptor.tile_id == tileId,
              let manifestCID = WebTileCID.decode(descriptor.manifest_cid, codec: WebTileCID.dagCBOR)
        else { throw WebTileFailure.broken }
        let entries: [TileResource]
        do { entries = try descriptor.entries() } catch { throw WebTileFailure.broken }
        var blobs: [Data: Data] = [:]
        var misses: [Data: Data] = [:]
        // What the descriptor declares is checked in `entries()`; this caps what actually arrives.
        var total = 0
        for entry in entries where blobs[entry.cid] == nil {
            try Task.checkCancellation()
            if let hit = await cache?.lookup(entry.cid) {
                total += hit.count
                guard total <= Int(WebTileDescriptor.maxTotalBytes) else { throw WebTileFailure.broken }
                blobs[entry.cid] = hit
                continue
            }
            let bytes: Data
            do {
                bytes = try await transport.blob(cid: WebTileCID.encode(entry.cid))
            } catch is CancellationError {
                throw CancellationError()
            } catch let failure as WebTileFailure {
                throw failure
            } catch {
                throw WebTileFailure.from(transport: error)
            }
            total += bytes.count
            guard bytes.count <= Int(WebTileDescriptor.maxAssetBytes),
                  total <= Int(WebTileDescriptor.maxTotalBytes),
                  WebTileCID.blobCID(of: bytes) == entry.cid
            else { throw WebTileFailure.broken }
            blobs[entry.cid] = bytes
            if cache != nil { misses[entry.cid] = bytes }
        }
        do {
            let package = try TilePackage(entries: entries, manifestCID: manifestCID) { cid in
                guard let bytes = blobs[cid] else { throw TileHostError.resourceCIDMismatch("") }
                return bytes
            }
            if let cache, let generation { await cache.commit(misses, generation: generation) }
            return WebTileLoadedPackage(descriptor: descriptor, descriptorBody: reply.body, package: package)
        } catch {
            throw WebTileFailure.broken
        }
    }
}

// MARK: - relay

nonisolated enum WebTileRelay {
    /// The tile's half of a `/data` reply and the native side-action stripped from it.
    struct Split {
        let tileReply: [String: Any]
        let record: WebTileRecordPath?
    }

    enum Outcome {
        case reply(Split)
        case sessionGone
    }

    /// What the tile gets for one `/data` round trip. A journal error that isn't
    /// `session_not_found` reaches the tile as a typed `tp-data` error, never as a close.
    static func outcome(for reply: WebTileHTTPReply?, request: [String: Any]) throws -> Outcome {
        guard let reply else { return .reply(Split(tileReply: try error(for: request, code: "temporary_failure"), record: nil)) }
        if reply.status == 200 {
            guard let object = (try? JSONSerialization.jsonObject(with: reply.body)) as? [String: Any],
                  let tileReply = object["tile_reply"] as? [String: Any]
            else { return .reply(Split(tileReply: try error(for: request, code: "temporary_failure"), record: nil)) }
            var record: WebTileRecordPath?
            if let action = object["host_action"] as? [String: Any],
               action["kind"] as? String == "open_record",
               let path = action["dashboard_path"] as? String {
                record = WebTileRecordPath(path)
            }
            return .reply(Split(tileReply: tileReply, record: record))
        }
        if WebTileFailure.from(status: reply.status, body: reply.body) == .sessionGone { return .sessionGone }
        let code: String
        switch reply.status {
        case 400, 413: code = "invalid"
        default: code = "temporary_failure"
        }
        return .reply(Split(tileReply: try error(for: request, code: code), record: nil))
    }

    /// A `tp-data` error envelope answering `request`. A request without a valid id has nothing
    /// to answer, so it throws and the tile's call rejects.
    static func error(for request: [String: Any], code: String) throws -> [String: Any] {
        let id: Any
        if let text = request["id"] as? String, (1...128).contains(text.utf8.count) {
            id = text
        } else if let number = request["id"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue == number.doubleValue.rounded() {
            id = number
        } else {
            throw TileHostError.payloadInvalidOrTooLarge
        }
        return ["proto": "solstone.journal.tile", "v": 1, "id": id, "ok": false,
                "error": ["code": code, "message": "the journal couldn't answer right now"]]
    }
}

// MARK: - one opening

nonisolated enum WebTileCloseReason: Equatable, Sendable {
    /// The owner closed it, opened another tile, or reloaded it.
    case owner
    /// A lock fired, the journal's lock changed, or tiles went off: the view goes, silently.
    case lock
    /// The journal dropped the session and the tile changed or went: say so.
    case changed
    /// The tile's content process ended.
    case ended
    /// The journal dropped the session and it couldn't be renewed for another reason.
    case failed(WebTileFailure)
}

/// What one fresh status and descriptor read says about a session the journal dropped.
nonisolated enum WebTileRenewal: Equatable, Sendable {
    /// Same tile, same lock: the journal's new session id.
    case renewed(String)
    /// The lock changed, or reads as locked: close silently.
    case lockChanged
    /// The tile changed or was removed.
    case changed
    case failed(WebTileFailure)
}

/// One opened tile: its journal session, its host, and every read in flight.
@MainActor
final class WebTileSession {
    let tileId: String
    private(set) var sessionId: String
    let descriptor: WebTileDescriptor
    let lockRevision: String?
    let origin: String?
    /// How it was opened, so a reopen goes through the same door.
    let entry: WebTileEntry
    private(set) var host: SolstoneTileHost?
    private(set) var closeReason: WebTileCloseReason?
    private let transport: any WebTileTransport
    private let ready: [String: Any]
    let owner: String
    private let scope: TileScope
    let generation: UInt64
    private let currentGeneration: @MainActor () -> UInt64
    var onRecord: (@MainActor (WebTileRecordPath) -> Void)?
    var onClosed: (@MainActor (WebTileCloseReason) -> Void)?
    /// Asks the journal for a fresh session after it dropped this one (idle expiry, restart).
    var renew: (@MainActor () async -> WebTileRenewal)?
    private var renewal: Task<WebTileRenewal, Never>?
    private var renewalLostStatus = false

    init(
        tileId: String,
        sessionId: String,
        descriptor: WebTileDescriptor,
        package: TilePackage,
        ready: [String: Any],
        owner: String,
        lockRevision: String?,
        origin: String?,
        entry: WebTileEntry,
        transport: any WebTileTransport,
        generation: UInt64,
        currentGeneration: @escaping @MainActor () -> UInt64
    ) throws {
        self.tileId = tileId
        self.sessionId = sessionId
        self.descriptor = descriptor
        self.lockRevision = lockRevision
        self.origin = origin
        self.entry = entry
        self.transport = transport
        self.ready = ready
        self.generation = generation
        self.currentGeneration = currentGeneration
        self.owner = owner
        self.scope = TileScope(
            owner: Self.uuid(from: "owner:" + owner),
            pin: Self.uuid(from: "tile:" + tileId),
            manifestCID: package.manifestCID,
            grantGeneration: generation
        )
        let host = try SolstoneTileHost(
            package: package,
            scope: scope,
            store: nil,
            isAuthorized: { [weak self] scope in self?.authorizes(scope) ?? false },
            read: { [weak self] _, payload in
                guard let self else { throw TileHostError.unauthorized }
                return try await self.relay(payload)
            },
            onReady: { [weak self] in self?.sendReady() }
        )
        host.onClosed = { [weak self] in self?.hostClosed() }
        self.host = host
    }

    var isOpen: Bool { closeReason == nil }
    var isRenewing: Bool { renewal != nil }

    /// Block further traffic immediately, including replies to parallel reads.
    /// The renewal reports the offline notice only if this view still owns it.
    func cancelRenewalForMissingStatus() {
        guard let renewal else { return }
        renewalLostStatus = true
        renewal.cancel()
    }

    private func authorizes(_ candidate: TileScope) -> Bool {
        isOpen && !renewalLostStatus && candidate == scope && currentGeneration() == generation
    }

    private func sendReady() {
        guard let host, isOpen else { return }
        let ready = self.ready
        Task { @MainActor in try? await host.send(ready) }
    }

    private static func deliverable(_ reply: [String: Any]) -> Bool {
        guard JSONSerialization.isValidJSONObject(reply),
              let data = try? JSONSerialization.data(withJSONObject: reply)
        else { return false }
        return data.count <= SolstoneTileHost.maxMessageBytes
    }

    /// One `tp-data` round trip through the journal. Only `tile_reply` reaches the tile. A
    /// dropped session is renewed once and the read retried once; otherwise the view closes.
    func relay(_ payload: [String: Any]) async throws -> [String: Any] {
        guard isOpen, !renewalLostStatus else { throw TileHostError.unauthorized }
        let body = try JSONSerialization.data(withJSONObject: payload)
        var retried = false
        while true {
            let used = sessionId
            var reply: WebTileHTTPReply?
            do {
                reply = try await transport.data(sessionId: used, body: body)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                reply = nil
            }
            try Task.checkCancellation()
            guard isOpen, !renewalLostStatus else { throw TileHostError.unauthorized }
            switch try WebTileRelay.outcome(for: reply, request: payload) {
            case .reply(let split):
                guard used == sessionId else { throw TileHostError.unauthorized }
                // Act only on a reply the host will deliver: one it would refuse opens nothing.
                if let record = split.record, Self.deliverable(split.tileReply) { onRecord?(record) }
                return split.tileReply
            case .sessionGone:
                guard !retried else {
                    close(.failed(.sessionGone))
                    throw TileHostError.sessionNotFound
                }
                retried = true
                // Another read already renewed it: retry under the new id.
                if sessionId != used { continue }
                let outcome = await renewed()
                guard isOpen else { throw TileHostError.unauthorized }
                switch outcome {
                case .renewed:
                    try Task.checkCancellation()
                    continue
                case .lockChanged:
                    close(.lock)
                case .changed:
                    close(.changed)
                case .failed(let failure):
                    close(.failed(failure))
                }
                throw TileHostError.sessionNotFound
            }
        }
    }

    /// One renewal at a time; reads that hit the same dropped session share it.
    private func renewed() async -> WebTileRenewal {
        if let renewal { return await renewal.value }
        guard let renew else { return .failed(.sessionGone) }
        // Commit before waking any waiter, regardless of which reader resumes first.
        let task = Task { @MainActor in
            let outcome = await renew()
            if case .renewed(let id) = outcome {
                if self.isOpen && !Task.isCancelled {
                    self.sessionId = id
                } else {
                    let transport = self.transport
                    Task { @MainActor in await transport.closeSession(sessionId: id) }
                }
            }
            self.renewal = nil
            if self.renewalLostStatus { return WebTileRenewal.failed(.offline) }
            return outcome
        }
        renewal = task
        return await task.value
    }

    /// Tears the view down, cancels every read in flight, then tells the journal, best effort.
    func close(_ reason: WebTileCloseReason) {
        guard closeReason == nil else { return }
        closeReason = reason
        renewal?.cancel()
        let host = self.host
        self.host = nil
        host?.onClosed = nil
        host?.close()
        let transport = self.transport
        let sessionId = self.sessionId
        // Best effort, and harmless for a session the journal already dropped.
        Task { @MainActor in await transport.closeSession(sessionId: sessionId) }
        onClosed?(reason)
    }

    private func hostClosed() {
        guard closeReason == nil else { return }
        close(.ended)
    }

    static func uuid(from text: String) -> UUID {
        let digest = Array(SHA256.hash(data: Data(text.utf8)))
        return UUID(uuid: (digest[0], digest[1], digest[2], digest[3], digest[4], digest[5], digest[6], digest[7],
                           digest[8], digest[9], digest[10], digest[11], digest[12], digest[13], digest[14], digest[15]))
    }
}

// MARK: - the open flow

nonisolated enum WebTileEntry: Equatable, Sendable {
    /// A `home` card, or the bar's reload.
    case card
    /// `solstone://tile/<id>`.
    case link
    /// The dashboard's `tile.open`; the page's own lock already stands in front of it.
    case dashboard
}

/// What the app's tiles client knows, read once per open.
nonisolated enum WebTilesState: Equatable, Sendable {
    /// The journal has tiles. `lockRevision` is its dashboard lock: `"off"`, a revision, or nil
    /// when the journal sent `null` or nothing (both read as locked).
    case on(lockRevision: String?)
    case off
    case offline
    /// The journal refused the tiles routes to this device.
    case refused

    static func journalLockOn(_ revision: String?) -> Bool { revision != "off" }
}

/// The dashboard lock, kept by the tile view itself: with either lock on (the journal's, or
/// this device's unlock: the same pair an open unlocks first for), an open tile closes after
/// the lock's timeout with no owner input in the tile, as the dashboard page would
/// (`dashboard-lock.js`: `timeout_seconds || 60`). The timeout is the last policy the app saw,
/// else 60 seconds.
@MainActor
final class WebTileIdleWatch {
    static let fallbackSeconds = 60
    private let now: () -> Date
    private(set) var lastInput: Date

    init(now: @escaping () -> Date = Date.init) {
        self.now = now
        lastInput = now()
    }

    static func timeout(policySeconds: Int?) -> TimeInterval {
        guard let policySeconds, policySeconds > 0 else { return TimeInterval(fallbackSeconds) }
        return TimeInterval(policySeconds)
    }

    /// Owner input in the tile view, or the tile just shown.
    func input() { lastInput = now() }

    /// Whether the tile opened under `lockRevision` has now gone idle past the lock's timeout.
    func expired(lockRevision: String?, deviceLockOn: Bool, policySeconds: Int?) -> Bool {
        guard WebTilesState.journalLockOn(lockRevision) || deviceLockOn else { return false }
        return now().timeIntervalSince(lastInput) >= Self.timeout(policySeconds: policySeconds)
    }
}

enum WebTileAdmission {
    /// Commit a new device unlock only after the open is known to be current.
    case confirm(@MainActor () -> Bool)
    case admitted
    case refused
    /// The journal's own lock page has it: the owner unlocks there and opens the tile from it.
    case handedToJournal
}

nonisolated enum WebTileNotice: Equatable, Sendable {
    /// The journal can't be reached.
    case offline
    /// The tile closed, or isn't there to open: it changed, went, or stopped.
    case closed
    /// The journal is at its limit of open tiles.
    case busy
    /// The journal is slow, or the tile's files didn't check out.
    case cantOpen
}

@MainActor
protocol WebTileOpenEnvironment: AnyObject {
    /// The paired journal's tile routes, or nil when there's no connection.
    func transport() -> (any WebTileTransport)?
    /// The pairing the tile's scope is bound to.
    func pairingIdentity() -> String?
    /// Tiles on or off, and the dashboard lock, from the tiles client; one status read when it
    /// has no answer yet. A link that arrives while the app is still connecting waits for it,
    /// briefly.
    func tilesState(entry: WebTileEntry) async -> WebTilesState
    /// One status read now, whatever the tiles client already holds; a failed read leaves it
    /// saying offline, never the last answer.
    func refreshStatus() async
    /// The app's unlock, when the tile needs one.
    func admit(entry: WebTileEntry, journalLockOn: Bool) async -> WebTileAdmission
    /// The bar's origin line: the pinned entry's, else the package descriptor's `origin`.
    func origin(tileId: String, descriptor: Data) -> String?
    func present(_ session: WebTileSession)
    /// A one-line notice in place of the tile. Never for the dashboard, which shows its own.
    func present(notice: WebTileNotice, tileId: String, title: String)
    func dismissTile()
    func openRecord(_ record: WebTileRecordPath)
    func tileOpenChanged(_ open: Bool)
}

/// Every way into a tile runs this: gate, available, lock, one at a time, package, session, view.
@MainActor
final class WebTileOpenFlow {
    private weak var environment: (any WebTileOpenEnvironment)?
    private let cache: WebTileBlobCache?
    private(set) var current: WebTileSession?
    /// Bumped by every open, lock and close-from-outside: an open in progress that sees it move
    /// stops, closes any journal session it opened, and shows nothing.
    private(set) var ticket: UInt64 = 0
    private var openingRevision: String?
    private var offlineTicket: UInt64?
    // A replacement may close the host before its successor is ready. Keep ownership of
    // the old presentation across intervening tickets until a replacement takes it over.
    private var retiringRevision: String?

    var journalLockRequired: Bool {
        [current?.lockRevision, openingRevision, retiringRevision]
            .compactMap { $0 }.contains { WebTilesState.journalLockOn($0) }
    }
    /// Bumped on every lock, so a scope minted before it no longer authorizes anything.
    private(set) var generation: UInt64 = 1
    init(environment: any WebTileOpenEnvironment, cache: WebTileBlobCache?) {
        self.environment = environment
        self.cache = cache
    }

    /// The open in progress, cancelled by a lock, tiles going off, or a newer open, so none of
    /// its requests keep running.
    private var opening: Task<WebTileOpenResult, Never>?
    private var verifyTask: Task<Void, Never>?
    private var verifyTicket: UInt64 = 0

    nonisolated enum PackageCheckVerdict: Equatable, Sendable {
        case keep
        case closed
        case refused
    }

    private nonisolated struct PackageIdentity: Decodable {
        let tile_id: String
        let manifest_cid: String
    }

    nonisolated static func packageCheckVerdict(
        status: Int,
        body: Data,
        tileId: String,
        manifestCID: String
    ) -> PackageCheckVerdict {
        if status == 403 { return .refused }
        if status == 404 || status == 409 {
            let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
            let reason = object?["reason_code"] as? String
            if status == 404 && reason == "tile_not_found" { return .closed }
            if status == 409 && reason == "invalid_state" { return .closed }
            return .keep
        }
        guard status == 200,
              let identity = try? JSONDecoder().decode(PackageIdentity.self, from: body),
              identity.tile_id == tileId,
              !identity.manifest_cid.isEmpty
        else { return .keep }
        return identity.manifest_cid == manifestCID ? .keep : .closed
    }

    private func cancelVerify() {
        verifyTicket &+= 1
        verifyTask?.cancel()
        verifyTask = nil
    }

    /// Checks that the open tile is still installed at the same manifest.
    /// Called on fresh `on` status polls after lock-revision verification; deduplicated and
    /// cancelled on open, close, lock, or pairing change.
    func verifyOpenTile() {
        guard verifyTask == nil,
              opening == nil,
              let environment,
              let session = current,
              session.isOpen,
              !session.isRenewing,
              session.owner == environment.pairingIdentity(),
              let transport = environment.transport()
        else { return }
        verifyTicket &+= 1
        let mine = verifyTicket
        let tileId = session.tileId
        let manifestCID = session.descriptor.manifest_cid
        let owner = session.owner
        let gen = session.generation
        verifyTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.verifyTicket == mine {
                    self.verifyTask = nil
                }
            }
            guard let reply = try? await transport.package(tileId: tileId) else { return }
            guard let self,
                  !Task.isCancelled,
                  self.verifyTicket == mine,
                  let env = self.environment,
                  self.current === session,
                  session.isOpen,
                  !session.isRenewing,
                  self.opening == nil,
                  self.generation == gen,
                  env.pairingIdentity() == owner
            else { return }
            switch Self.packageCheckVerdict(
                status: reply.status,
                body: reply.body,
                tileId: tileId,
                manifestCID: manifestCID
            ) {
            case .keep: break
            case .closed: session.close(.changed)
            case .refused: self.tilesOff()
            }
        }
    }

    func waitForVerifyForTesting() async {
        await verifyTask?.value
    }

    @discardableResult
    func queueReload(tileId: String, title: String) -> Task<Void, Never> {
        let requested = ticket
        return Task { @MainActor in
            guard self.ticket == requested else { return }
            _ = await self.open(tileId: tileId, title: title, entry: .card)
        }
    }

    func open(tileId: String, title: String, entry: WebTileEntry) async -> WebTileOpenResult {
        guard !Task.isCancelled, environment != nil else { return .unavailable(reason: "not_available") }
        // The gate: the deployment target is the floor on every Apple platform, so there is
        // nothing to refuse at run time.
        guard WebTileID.isValid(tileId) else { return .unavailable(reason: "not_available") }
        ticket &+= 1
        let mine = ticket
        cancelVerify()
        openingRevision = nil
        opening?.cancel()
        let task = Task { @MainActor in await self.run(tileId: tileId, title: title, entry: entry, mine: mine) }
        opening = task
        var result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        if opening == task {
            opening = nil
            openingRevision = nil
            // Only the original owner reports a failed poll. A lock, owner
            // close or successor takes that right away while cleanup runs.
            if mine == ticket, offlineTicket == mine, !Task.isCancelled {
                result = fail(.offline, tileId: tileId, title: title, entry: entry)
            }
            offlineTicket = nil
            if retiringRevision != nil {
                retiringRevision = nil
                environment?.dismissTile()
            }
        }
        return result
    }

    private func run(tileId: String, title: String, entry: WebTileEntry, mine: UInt64) async -> WebTileOpenResult {
        guard let environment else { return .unavailable(reason: "not_available") }
        let superseded: WebTileOpenResult = .unavailable(reason: "busy")
        var state = await environment.tilesState(entry: entry)
        guard mine == ticket, !Task.isCancelled else { return superseded }
        if entry == .link, case .on = state {
            // A link may arrive long after the last status read: read it again before trusting it.
            await environment.refreshStatus()
            guard mine == ticket, !Task.isCancelled else { return superseded }
            state = await environment.tilesState(entry: entry)
            guard mine == ticket, !Task.isCancelled else { return superseded }
        }
        let lockRevision: String
        switch state {
        case .off:
            return .unsupported(reason: "not_available")
        case .refused:
            return fail(.refused, tileId: tileId, title: title, entry: entry)
        case .offline:
            return fail(.offline, tileId: tileId, title: title, entry: entry)
        case .on(let revision):
            guard let revision, !revision.isEmpty else {
                lockFired()
                return .unavailable(reason: "not_available")
            }
            lockRevision = revision
        }
        guard let owner = environment.pairingIdentity() else {
            return fail(.offline, tileId: tileId, title: title, entry: entry)
        }
        openingRevision = lockRevision
        defer { if ticket == mine { openingRevision = nil } }
        let admission = await environment.admit(entry: entry, journalLockOn: WebTilesState.journalLockOn(lockRevision))
        guard mine == ticket, !Task.isCancelled else { return superseded }
        let confirm: @MainActor () -> Bool
        switch admission {
        case .admitted: confirm = { true }
        case .confirm(let check): confirm = check
        case .refused, .handedToJournal: return .unavailable(reason: "not_available")
        }
        guard owner == environment.pairingIdentity() else { return superseded }
        if let current {
            retiringRevision = current.lockRevision
            current.close(.owner)
        }
        guard let transport = environment.transport() else {
            return fail(.offline, tileId: tileId, title: title, entry: entry)
        }
        // A journal session opened here and not yet handed to a view: every way out closes it.
        var pending: String?
        func release() {
            guard let id = pending else { return }
            pending = nil
            Task { @MainActor in await transport.closeSession(sessionId: id) }
        }
        do {
            var loaded = try await WebTilePackageLoader.load(tileId: tileId, transport: transport, cache: cache)
            guard mine == ticket, !Task.isCancelled else { return superseded }
            var opened = try await openSession(tileId: tileId, transport: transport)
            pending = opened.sessionId
            if opened.manifestCID != loaded.descriptor.manifest_cid {
                // The tile was updated while it opened: read the package again, once.
                release()
                guard mine == ticket, !Task.isCancelled else { return superseded }
                loaded = try await WebTilePackageLoader.load(tileId: tileId, transport: transport, cache: cache)
                guard mine == ticket, !Task.isCancelled else { return superseded }
                opened = try await openSession(tileId: tileId, transport: transport)
                pending = opened.sessionId
                guard opened.manifestCID == loaded.descriptor.manifest_cid else { throw WebTileFailure.broken }
            }
            guard mine == ticket, !Task.isCancelled else { release(); return superseded }
            let latest = await transport.freshState()
            guard mine == ticket, !Task.isCancelled else { release(); return superseded }
            guard environment.pairingIdentity() == owner, latest == .on(lockRevision: lockRevision) else {
                release()
                if latest == .offline, owner == environment.pairingIdentity() {
                    return fail(.offline, tileId: tileId, title: title, entry: entry)
                }
                lockFired()
                return .unavailable(reason: "not_available")
            }
            let origin = environment.origin(tileId: tileId, descriptor: loaded.descriptorBody)
                .map(WebTileBarText.line).flatMap { $0.isEmpty ? nil : $0 }
            let session = try WebTileSession(
                tileId: tileId,
                sessionId: opened.sessionId,
                descriptor: loaded.descriptor,
                package: loaded.package,
                ready: opened.ready,
                owner: owner,
                lockRevision: lockRevision,
                origin: origin,
                entry: entry,
                transport: transport,
                generation: generation,
                currentGeneration: { [weak self] in self?.generation ?? 0 }
            )
            // The constructed session now owns the id. Check cancellation after
            // host setup, immediately before committing the device admission.
            // From that point through presentation there is no suspension or
            // further cancellation check that could strand a committed unlock.
            pending = nil
            guard mine == ticket, !Task.isCancelled else {
                session.close(.owner)
                return superseded
            }
            guard confirm() else {
                session.close(.owner)
                if mine == ticket { lockFired() }
                return superseded
            }
            openingRevision = nil
            retiringRevision = nil
            session.onRecord = { [weak environment] record in environment?.openRecord(record) }
            session.onClosed = { [weak self, weak session] reason in
                guard let self, let session else { return }
                self.closed(session, reason: reason)
            }
            session.renew = { [weak self, weak session] in
                guard let self, let session else { return .failed(.sessionGone) }
                return await self.renew(session)
            }
            current = session
            environment.tileOpenChanged(true)
            environment.present(session)
            return .opened
        } catch let failure as WebTileFailure {
            release()
            guard mine == ticket, !Task.isCancelled else { return superseded }
            return fail(failure, tileId: tileId, title: title, entry: entry)
        } catch {
            release()
            guard mine == ticket, !Task.isCancelled else { return superseded }
            return fail(.broken, tileId: tileId, title: title, entry: entry)
        }
    }

    private func openSession(tileId: String, transport: any WebTileTransport) async throws -> (sessionId: String, manifestCID: String, ready: [String: Any]) {
        let reply: WebTileHTTPReply
        do { reply = try await transport.openSession(tileId: tileId) } catch is CancellationError { throw CancellationError() } catch { throw WebTileFailure.from(transport: error) }
        guard reply.status == 200 else { throw WebTileFailure.from(status: reply.status, body: reply.body) }
        guard let object = (try? JSONSerialization.jsonObject(with: reply.body)) as? [String: Any],
              let sessionId = object["session_id"] as? String, sessionId.hasPrefix("ts_"),
              (4...128).contains(sessionId.utf8.count),
              sessionId.utf8.allSatisfy({ (48...57).contains($0) || (97...122).contains($0) || $0 == UInt8(ascii: "_") }),
              object["tile_id"] as? String == tileId,
              let manifestCID = object["manifest_cid"] as? String,
              let ready = object["ready"] as? [String: Any]
        else { throw WebTileFailure.broken }
        return (sessionId, manifestCID, ready)
    }

    /// A card or a link always shows what happened; the dashboard shows its own.
    private func fail(_ failure: WebTileFailure, tileId: String, title: String, entry: WebTileEntry) -> WebTileOpenResult {
        if entry != .dashboard {
            current?.close(.owner)
            retiringRevision = nil
            environment?.present(notice: failure.notice, tileId: tileId, title: title)
        }
        return failure.result
    }

    /// The open tile, closed by its owner: the bar, the window, or another tile replacing it.
    func close(_ reason: WebTileCloseReason) {
        ticket &+= 1
        cancelVerify()
        openingRevision = nil
        retiringRevision = nil
        opening?.cancel()
        current?.close(reason)
    }

    /// A lock fired: the open tile closes, its reads are cancelled, an open in progress stops, and
    /// nothing minted before now authorizes again.
    func lockFired() {
        generation &+= 1
        let dismiss = retiringRevision != nil
        close(.lock)
        if dismiss { environment?.dismissTile() }
    }

    /// The journal stopped offering tiles: the open tile goes, and so does an open in progress.
    func tilesOff() {
        lockFired()
    }

    /// A failed status poll leaves an open view alone while offline. It cannot
    /// authorize a pending opening or a replacement for an expired session.
    func statusUnavailable() {
        current?.cancelRenewalForMissingStatus()
        guard openingRevision != nil else { return }
        offlineTicket = ticket
        opening?.cancel()
    }

    /// The tiles client's latest dashboard-lock revision. Any change from what the tile opened
    /// under closes it, `null` included.
    func lockRevisionChanged(to revision: String?) {
        if let retiringRevision, retiringRevision != revision { lockFired(); return }
        if let openingRevision, openingRevision != revision { lockFired(); return }
        if let current, current.isOpen, current.lockRevision != revision { lockFired() }
    }

    private func closed(_ session: WebTileSession, reason: WebTileCloseReason) {
        guard current === session else { return }
        cancelVerify()
        current = nil
        environment?.tileOpenChanged(false)
        let notice: WebTileNotice
        switch reason {
        case .owner:
            return
        case .lock:
            environment?.dismissTile()
            return
        case .changed, .ended:
            notice = .closed
        case .failed(let failure):
            notice = failure.notice
        }
        environment?.present(notice: notice, tileId: session.tileId, title: session.descriptor.title)
    }

    /// The journal dropped the session (an idle expiry, a restart, a lock-policy change, an
    /// update). Check status again after creating the replacement: tiles on, the same
    /// non-null lock revision and the same manifest get a new session; anything else closes.
    func renew(_ session: WebTileSession) async -> WebTileRenewal {
        guard let environment else { return .failed(.sessionGone) }
        cancelVerify()
        // Fresh, not the tiles client's last answer: a lock-policy change must not renew through.
        await environment.refreshStatus()
        guard !Task.isCancelled, session.isOpen, current === session else { return .failed(.sessionGone) }
        let state = await environment.tilesState(entry: .card)
        guard case .on(let revision) = state, let revision, revision == session.lockRevision else {
            if case .offline = state { return .failed(.offline) }
            return .lockChanged
        }
        guard !Task.isCancelled, session.isOpen, current === session, session.owner == environment.pairingIdentity(), let transport = environment.transport() else {
            return .failed(.offline)
        }
        do {
            let reply = try await transport.package(tileId: session.tileId)
            guard reply.status == 200 else {
                let failure = WebTileFailure.from(status: reply.status, body: reply.body)
                return failure == .notAvailable ? .changed : .failed(failure)
            }
            guard let descriptor = try? JSONDecoder().decode(WebTileDescriptor.self, from: reply.body),
                  descriptor.tile_id == session.tileId
            else { return .failed(.broken) }
            guard descriptor.manifest_cid == session.descriptor.manifest_cid else { return .changed }
            guard session.isOpen, !Task.isCancelled else { return .failed(.sessionGone) }
            let opened = try await openSession(tileId: session.tileId, transport: transport)
            var adopted = false
            defer {
                if !adopted {
                    Task { @MainActor in await transport.closeSession(sessionId: opened.sessionId) }
                }
            }
            guard opened.manifestCID == session.descriptor.manifest_cid else { return .changed }
            guard session.isOpen, !Task.isCancelled else { return .failed(.sessionGone) }
            let latest = await transport.freshState()
            guard session.isOpen, current === session, !Task.isCancelled else { return .failed(.sessionGone) }
            guard session.owner == environment.pairingIdentity(), latest == .on(lockRevision: revision) else {
                return latest == .offline ? .failed(.offline) : .lockChanged
            }
            adopted = true
            return .renewed(opened.sessionId)
        } catch let failure as WebTileFailure {
            return failure == .notAvailable ? .changed : .failed(failure)
        } catch {
            return .failed(WebTileFailure.from(transport: error))
        }
    }
}
