// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CryptoKit
import Foundation
import ImportArchiveBridge
import SolstoneSPL
import UserNotifications

// MARK: - Shared Rust Protocol & Decision Types

enum NoticeRevision: String, Codable, Equatable, Sendable {
    case absent
    case older
    case same
    case newer
}

enum NoticeArrival: String, Codable, Equatable, Sendable {
    case live
    case catchUp = "catch_up"
    case repeated = "repeat"
    case sealed
}

enum NoticeDisposition: String, Codable, Equatable, Sendable {
    case event
    case active
    case resolved
    case withdrawn
}

enum NoticeEffect: String, Codable, Equatable, Sendable {
    case ignore
    case reset
    case clear
    case inline
    case local
    case sealed
}

struct NoticeFact: Codable, Equatable, Sendable {
    var scopeChanged = false
    var sameScope = true
    var revision: NoticeRevision = .newer
    var arrival: NoticeArrival = .live
    var disposition: NoticeDisposition? = .event
    var alert = false
    var read = false
    var explicitUnread = false
    var settled = false
    var outstanding = false
    var permission = false
    var preference = false
    var foreground = false

    enum CodingKeys: String, CodingKey {
        case scopeChanged = "scope_changed"
        case sameScope = "same_scope"
        case revision
        case arrival
        case disposition
        case alert
        case read
        case explicitUnread = "explicit_unread"
        case settled
        case outstanding
        case permission
        case preference
        case foreground
    }
}

struct NoticeDecisionResult: Codable, Equatable, Sendable {
    var effect: NoticeEffect
    var accept: Bool
    var remember: Bool

    static let closed = NoticeDecisionResult(effect: .ignore, accept: false, remember: false)
}

struct NoticeListMeta: Codable, Equatable, Sendable {
    var generation: String
    var revision: UInt64
    var unreadTotal: UInt64

    enum CodingKeys: String, CodingKey {
        case generation
        case revision
        case unreadTotal = "unread_total"
    }
}

enum NoticeListProbeResult: Decodable, Equatable, Sendable {
    case needsReady(NoticeListMeta)
    case older
    case locked
    case denied
    case retry

    private enum CodingKeys: String, CodingKey {
        case kind
        case generation
        case revision
        case unreadTotal = "unread_total"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(String.self, forKey: .kind) {
        case "needs_ready":
            self = .needsReady(NoticeListMeta(
                generation: try container.decode(String.self, forKey: .generation),
                revision: try container.decode(UInt64.self, forKey: .revision),
                unreadTotal: try container.decode(UInt64.self, forKey: .unreadTotal)
            ))
        case "older": self = .older
        case "locked": self = .locked
        case "denied": self = .denied
        case "retry": self = .retry
        default:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: container, debugDescription: "Unknown list probe kind")
        }
    }
}

enum NoticeReadyProbeResult: Decodable, Equatable, Sendable {
    case ready(NoticeListMeta)
    case apiOnly
    case locked
    case denied
    case retry

    private enum CodingKeys: String, CodingKey {
        case kind
        case generation
        case revision
        case unreadTotal = "unread_total"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(String.self, forKey: .kind) {
        case "ready":
            self = .ready(NoticeListMeta(
                generation: try container.decode(String.self, forKey: .generation),
                revision: try container.decode(UInt64.self, forKey: .revision),
                unreadTotal: try container.decode(UInt64.self, forKey: .unreadTotal)
            ))
        case "api_only": self = .apiOnly
        case "locked": self = .locked
        case "denied": self = .denied
        case "retry": self = .retry
        default:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: container, debugDescription: "Unknown ready probe kind")
        }
    }
}

struct NoticeCollectionItem: Codable, Equatable, Sendable {
    var id: String
    var kind: String
    var title: String
    var body: String
    var createdAt: String
    var target: String?
    var state: NoticeDisposition
    var read: Bool
    var viewedAt: String?
    var alert: Bool
    var feedRevision: UInt64
    var contentRevision: UInt64?
    var attentionRevision: UInt64?

    enum CodingKeys: String, CodingKey {
        case id
        case kind
        case title
        case body
        case createdAt = "created_at"
        case target
        case state
        case read
        case viewedAt = "viewed_at"
        case alert
        case feedRevision = "feed_revision"
        case contentRevision = "content_revision"
        case attentionRevision = "attention_revision"
    }
}

struct NoticeCollectionPage: Codable, Equatable, Sendable {
    var generation: String
    var revision: UInt64
    var unreadTotal: UInt64
    var cursor: String?
    var items: [NoticeCollectionItem]

    enum CodingKeys: String, CodingKey {
        case generation
        case revision
        case unreadTotal = "unread_total"
        case cursor
        case items
    }
}

enum NoticeChangeOp: String, Codable, Equatable, Sendable {
    case upsert
    case cancel
}

struct NoticeChangeItem: Codable, Equatable, Sendable {
    var id: String
    var revision: UInt64
    var op: NoticeChangeOp
    var alert: Bool
}

struct NoticeChangesBatch: Codable, Equatable, Sendable {
    var generation: String
    var revision: UInt64
    var unreadTotal: UInt64
    var reset: Bool
    var sealedNoticeLinks: Bool
    var items: [NoticeChangeItem]

    enum CodingKeys: String, CodingKey {
        case generation
        case revision
        case unreadTotal = "unread_total"
        case reset
        case sealedNoticeLinks = "sealed_notice_links"
        case items
    }
}

struct NoticeDetail: Codable, Equatable, Sendable {
    var generation: String
    var collectionRevision: UInt64?
    var unreadTotal: UInt64?
    var id: String
    var kind: String
    var title: String
    var body: String
    var createdAt: String
    var target: String?
    var state: NoticeDisposition
    var read: Bool
    var viewedAt: String?
    var alert: Bool?
    var contentRevision: UInt64?
    var attentionRevision: UInt64?

    enum CodingKeys: String, CodingKey {
        case generation
        case collectionRevision = "collection_revision"
        case unreadTotal = "unread_total"
        case id
        case kind
        case title
        case body
        case createdAt = "created_at"
        case target
        case state
        case read
        case viewedAt = "viewed_at"
        case alert
        case contentRevision = "content_revision"
        case attentionRevision = "attention_revision"
    }
}

enum NoticeDevicePostOutcome: Decodable, Equatable, Sendable {
    case synced(id: String)
    case deleted
    case olderJournal
    case permanentDrop
    case retry

    private enum CodingKeys: String, CodingKey {
        case kind
        case id
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(String.self, forKey: .kind) {
        case "synced":
            self = .synced(id: try container.decode(String.self, forKey: .id))
        case "deleted": self = .deleted
        case "older_journal": self = .olderJournal
        case "permanent_drop": self = .permanentDrop
        case "retry": self = .retry
        default:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: container, debugDescription: "Unknown device post outcome")
        }
    }
}

struct NoticeBookEntry: Codable, Equatable, Sendable {
    var settled: Bool
    var outstanding: Bool
    var revision: UInt64?
    var osID: String?
    var seenRead: Bool
    var touchedSeq: UInt64

    enum CodingKeys: String, CodingKey {
        case settled
        case outstanding
        case revision
        case osID = "os_id"
        case seenRead = "seen_read"
        case touchedSeq = "touched_seq"
    }
}

struct NoticeBook: Codable, Equatable, Sendable {
    var version: UInt32 = 1
    var pairingScope: String = ""
    var generation: String = ""
    var feedRevision: UInt64 = 0
    var entries: [String: NoticeBookEntry] = [:]

    enum CodingKeys: String, CodingKey {
        case version
        case pairingScope = "pairing_scope"
        case generation
        case feedRevision = "feed_revision"
        case entries
    }
}

struct NoticeLens: Codable, Equatable, Sendable {
    var permission: Bool
    var preference: Bool
    var foregroundNoticeID: String?
    var historyVisible: Bool

    enum CodingKeys: String, CodingKey {
        case permission
        case preference
        case foregroundNoticeID = "foreground_notice_id"
        case historyVisible = "history_visible"
    }
}

struct NoticeChangeFetch: Codable, Equatable, Sendable {
    var id: String
    var revision: UInt64
    var alert: Bool
}

enum NoticeBookCommand: Encodable, Equatable, Sendable {
    case applyPairingChange(newScope: String)
    case applyLens(lens: NoticeLens)
    case applySnapshot(page: NoticeCollectionPage, lens: NoticeLens, maxDetailChecks: Int)
    case applyChanges(batch: NoticeChangesBatch, lens: NoticeLens)
    case applyDetail(detail: NoticeDetail, arrival: NoticeArrival, changeAlert: Bool, changeRevision: UInt64, lens: NoticeLens)
    case applyMissing(id: String, expectedGeneration: String, revision: UInt64, lens: NoticeLens)
    case markPosted(id: String, osID: String, revision: UInt64?)
    case reconcileActiveOsIds(activeOsIDs: [String])
    case advanceCursor(revision: UInt64)

    private enum CodingKeys: String, CodingKey {
        case cmd
        case newScope = "new_scope"
        case lens
        case page
        case maxDetailChecks = "max_detail_checks"
        case batch
        case detail
        case arrival
        case changeAlert = "change_alert"
        case changeRevision = "change_revision"
        case id
        case expectedGeneration = "expected_generation"
        case revision
        case osID = "os_id"
        case activeOsIDs = "active_os_ids"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .applyPairingChange(let newScope):
            try container.encode("apply_pairing_change", forKey: .cmd)
            try container.encode(newScope, forKey: .newScope)
        case .applyLens(let lens):
            try container.encode("apply_lens", forKey: .cmd)
            try container.encode(lens, forKey: .lens)
        case .applySnapshot(let page, let lens, let maxDetailChecks):
            try container.encode("apply_snapshot", forKey: .cmd)
            try container.encode(page, forKey: .page)
            try container.encode(lens, forKey: .lens)
            try container.encode(maxDetailChecks, forKey: .maxDetailChecks)
        case .applyChanges(let batch, let lens):
            try container.encode("apply_changes", forKey: .cmd)
            try container.encode(batch, forKey: .batch)
            try container.encode(lens, forKey: .lens)
        case .applyDetail(let detail, let arrival, let changeAlert, let changeRevision, let lens):
            try container.encode("apply_detail", forKey: .cmd)
            try container.encode(detail, forKey: .detail)
            try container.encode(arrival, forKey: .arrival)
            try container.encode(changeAlert, forKey: .changeAlert)
            try container.encode(changeRevision, forKey: .changeRevision)
            try container.encode(lens, forKey: .lens)
        case .applyMissing(let id, let expectedGeneration, let revision, let lens):
            try container.encode("apply_missing", forKey: .cmd)
            try container.encode(id, forKey: .id)
            try container.encode(expectedGeneration, forKey: .expectedGeneration)
            try container.encode(revision, forKey: .revision)
            try container.encode(lens, forKey: .lens)
        case .markPosted(let id, let osID, let revision):
            try container.encode("mark_posted", forKey: .cmd)
            try container.encode(id, forKey: .id)
            try container.encode(osID, forKey: .osID)
            try container.encode(revision, forKey: .revision)
        case .reconcileActiveOsIds(let activeOsIDs):
            try container.encode("reconcile_active_os_ids", forKey: .cmd)
            try container.encode(activeOsIDs, forKey: .activeOsIDs)
        case .advanceCursor(let revision):
            try container.encode("advance_cursor", forKey: .cmd)
            try container.encode(revision, forKey: .revision)
        }
    }
}

enum NoticeBookEffect: Decodable, Equatable, Sendable {
    case pairing(clearOsIDs: [String])
    case lens(clearOsIDs: [String])
    case snapshot(clearOsIDs: [String], needDetailIDs: [String], moreDetailChecksPending: Bool, advanceCursor: UInt64?)
    case changes(needResnapshot: Bool, clearOsIDs: [String], fetchDetailIDs: [String], fetchDetails: [NoticeChangeFetch], advanceCursor: UInt64?)
    case item(effect: NoticeEffect, clearOsID: String?, shouldPost: Bool)
    case markPosted
    case reconcileActiveOsIds
    case advanceCursor

    private enum CodingKeys: String, CodingKey {
        case kind
        case clearOsIDs = "clear_os_ids"
        case needDetailIDs = "need_detail_ids"
        case moreDetailChecksPending = "more_detail_checks_pending"
        case advanceCursor = "advance_cursor"
        case needResnapshot = "need_resnapshot"
        case fetchDetailIDs = "fetch_detail_ids"
        case fetchDetails = "fetch_details"
        case effect
        case clearOsID = "clear_os_id"
        case shouldPost = "should_post"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(String.self, forKey: .kind) {
        case "pairing":
            self = .pairing(clearOsIDs: try container.decode([String].self, forKey: .clearOsIDs))
        case "lens":
            self = .lens(clearOsIDs: try container.decode([String].self, forKey: .clearOsIDs))
        case "snapshot":
            self = .snapshot(
                clearOsIDs: try container.decode([String].self, forKey: .clearOsIDs),
                needDetailIDs: try container.decode([String].self, forKey: .needDetailIDs),
                moreDetailChecksPending: try container.decode(Bool.self, forKey: .moreDetailChecksPending),
                advanceCursor: try container.decodeIfPresent(UInt64.self, forKey: .advanceCursor)
            )
        case "changes":
            self = .changes(
                needResnapshot: try container.decode(Bool.self, forKey: .needResnapshot),
                clearOsIDs: try container.decode([String].self, forKey: .clearOsIDs),
                fetchDetailIDs: try container.decode([String].self, forKey: .fetchDetailIDs),
                fetchDetails: try container.decode([NoticeChangeFetch].self, forKey: .fetchDetails),
                advanceCursor: try container.decodeIfPresent(UInt64.self, forKey: .advanceCursor)
            )
        case "item":
            self = .item(
                effect: try container.decode(NoticeEffect.self, forKey: .effect),
                clearOsID: try container.decodeIfPresent(String.self, forKey: .clearOsID),
                shouldPost: try container.decode(Bool.self, forKey: .shouldPost)
            )
        case "mark_posted": self = .markPosted
        case "reconcile_active_os_ids": self = .reconcileActiveOsIds
        case "advance_cursor": self = .advanceCursor
        default:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: container, debugDescription: "Unknown book effect kind")
        }
    }
}

struct NoticeBookStepResult: Decodable, Equatable, Sendable {
    var book: NoticeBook
    var effect: NoticeBookEffect
    var dirty: Bool
}

// MARK: - Rust JSON-Bytes FFI Dispatcher

enum NoticeBridge {
    private struct Envelope<Result: Decodable>: Decodable {
        let ok: Bool
        let result: Result?
        let error: String?
    }

    private struct DecideRequest: Encodable {
        let op = "decide"
        let fact: NoticeFact
    }

    private struct ListProbeRequest: Encodable {
        let op = "list_probe"
        let status: UInt16?
        let body: String?
        let bodyTruncated: Bool

        enum CodingKeys: String, CodingKey {
            case op
            case status
            case body
            case bodyTruncated = "body_truncated"
        }
    }

    private struct ReadyProbeRequest: Encodable {
        let op = "ready_probe"
        let listMeta: NoticeListMeta
        let status: UInt16?
        let body: String?
        let bodyTruncated: Bool

        enum CodingKeys: String, CodingKey {
            case op
            case listMeta = "list_meta"
            case status
            case body
            case bodyTruncated = "body_truncated"
        }
    }

    private struct ParseBodyRequest: Encodable {
        let op: String
        let body: String
    }

    private struct ParseDetailRequest: Encodable {
        let op = "parse_detail"
        let body: String
        let expectedID: String

        enum CodingKeys: String, CodingKey {
            case op
            case body
            case expectedID = "expected_id"
        }
    }

    private struct DevicePostRequest: Encodable {
        let op = "device_post"
        let status: UInt16?
        let body: String?
    }

    private struct BackoffRequest: Encodable {
        let op = "backoff"
        let consecutiveErrors: UInt32
        let minMs: UInt64
        let maxMs: UInt64
        let seed: UInt64?
        let jitterPct: UInt8?

        enum CodingKeys: String, CodingKey {
            case op
            case consecutiveErrors = "consecutive_errors"
            case minMs = "min_ms"
            case maxMs = "max_ms"
            case seed
            case jitterPct = "jitter_pct"
        }
    }

    private struct BackoffResult: Decodable {
        let delayMs: UInt64

        enum CodingKeys: String, CodingKey {
            case delayMs = "delay_ms"
        }
    }

    private struct BookStepRequest: Encodable {
        let op = "book_step"
        let book: NoticeBook?
        let command: NoticeBookCommand
    }

    static func dispatchRaw(_ input: Data) -> Data {
        let raw: SolNoticeBytes = input.withUnsafeBytes { buffer in
            let ptr = buffer.bindMemory(to: UInt8.self).baseAddress
            return sol_notice_dispatch(ptr, buffer.count)
        }
        defer { sol_notice_bytes_free(raw) }
        guard let data = raw.data, raw.length > 0 else { return Data() }
        return Data(bytes: data, count: raw.length)
    }

    private static func call<Req: Encodable, Res: Decodable>(_ request: Req, as _: Res.Type = Res.self) -> Res? {
        guard let encoded = try? JSONEncoder().encode(request) else { return nil }
        let output = dispatchRaw(encoded)
        guard !output.isEmpty,
              let envelope = try? JSONDecoder().decode(Envelope<Res>.self, from: output),
              envelope.ok,
              let result = envelope.result
        else {
            return nil
        }
        return result
    }

    static func decide(_ fact: NoticeFact) -> NoticeDecisionResult {
        call(DecideRequest(fact: fact), as: NoticeDecisionResult.self) ?? .closed
    }

    static func listProbe(status: UInt16?, body: String?, bodyTruncated: Bool = false) -> NoticeListProbeResult {
        call(
            ListProbeRequest(status: status, body: body, bodyTruncated: bodyTruncated),
            as: NoticeListProbeResult.self
        ) ?? .retry
    }

    static func readyProbe(
        listMeta: NoticeListMeta,
        status: UInt16?,
        body: String?,
        bodyTruncated: Bool = false
    ) -> NoticeReadyProbeResult {
        call(
            ReadyProbeRequest(listMeta: listMeta, status: status, body: body, bodyTruncated: bodyTruncated),
            as: NoticeReadyProbeResult.self
        ) ?? .retry
    }

    static func parseCollection(body: String) -> NoticeCollectionPage? {
        call(ParseBodyRequest(op: "parse_collection", body: body), as: NoticeCollectionPage.self)
    }

    static func parseChanges(body: String) -> NoticeChangesBatch? {
        call(ParseBodyRequest(op: "parse_changes", body: body), as: NoticeChangesBatch.self)
    }

    static func parseDetail(body: String, expectedID: String) -> NoticeDetail? {
        call(ParseDetailRequest(body: body, expectedID: expectedID), as: NoticeDetail.self)
    }

    static func devicePost(status: UInt16?, body: String?) -> NoticeDevicePostOutcome {
        call(DevicePostRequest(status: status, body: body), as: NoticeDevicePostOutcome.self) ?? .retry
    }

    static func backoffMs(
        consecutiveErrors: UInt32,
        minMs: UInt64,
        maxMs: UInt64,
        seed: UInt64? = nil,
        jitterPct: UInt8? = nil
    ) -> UInt64 {
        let floor = max(minMs, 1)
        guard let result = call(
            BackoffRequest(
                consecutiveErrors: max(consecutiveErrors, 1),
                minMs: floor,
                maxMs: max(maxMs, floor),
                seed: seed,
                jitterPct: jitterPct
            ),
            as: BackoffResult.self
        ) else {
            return floor
        }
        return max(result.delayMs, floor)
    }

    static func bookStep(book: NoticeBook?, command: NoticeBookCommand) -> NoticeBookStepResult? {
        call(BookStepRequest(book: book, command: command), as: NoticeBookStepResult.self)
    }
}

// MARK: - macOS Identity, Routing, UI & Request Helpers

enum NoticeID {
    static func isItem(_ id: String) -> Bool {
        id.count == 32 && id.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x61 && byte <= 0x66)
        }
    }

    static func nonce() -> String {
        (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }
}

enum NoticeIdentifier {
    static let prefix = "app.solstone.observer.notice."

    struct Click: Equatable, Sendable {
        var scope: String
        var generation: String
        var id: String
    }

    /// SHA-256 of the pairing. The notification id does not carry the pairing itself.
    static func scope(for pairing: String) -> String {
        SHA256.hash(data: Data(pairing.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func make(pairing: String, generation: String, id: String) -> String {
        prefix + scope(for: pairing) + "." + hex(generation) + "." + id
    }

    static func parse(_ identifier: String) -> Click? {
        guard identifier.hasPrefix(prefix) else { return nil }
        let rest = identifier.dropFirst(prefix.count)
        let parts = rest.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts[0].count == 64, isHex(parts[0]), NoticeID.isItem(parts[2]) else { return nil }
        guard let generation = unhex(parts[1]), !generation.isEmpty else { return nil }
        return Click(scope: parts[0], generation: generation, id: parts[2])
    }

    static func isOwn(_ identifier: String) -> Bool {
        identifier.hasPrefix(prefix)
    }

    static func isNotice(_ identifier: String) -> Bool {
        parse(identifier) != nil
    }

    private static func isHex(_ text: String) -> Bool {
        text.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x61 && byte <= 0x66)
        }
    }

    private static func hex(_ text: String) -> String {
        text.utf8.map { String(format: "%02x", $0) }.joined()
    }

    private static func unhex(_ text: String) -> String? {
        guard !text.isEmpty, text.count.isMultiple(of: 2), isHex(text) else { return nil }
        var bytes: [UInt8] = []
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            guard let byte = UInt8(text[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return String(bytes: bytes, encoding: .utf8)
    }
}

enum UserNotificationClickRoute: Equatable, Sendable {
    case updates
    case notice(NoticeIdentifier.Click)
    case ignored
}

enum UserNotificationClick {
    static func route(_ identifier: String) -> UserNotificationClickRoute {
        if UpdateNotificationIdentifier.isUpdateNotification(identifier) { return .updates }
        if let click = NoticeIdentifier.parse(identifier) { return .notice(click) }
        return .ignored
    }
}

enum NoticeSupport: Equatable, Sendable {
    case unknown
    case ready
    case apiOnly
    case unsupported
    case locked
    case journalDenied
    case offline
}

enum NoticePermission: Equatable, Sendable {
    case notDetermined
    case provisional
    case authorized
    case denied
    case other

    var allowsPost: Bool { self == .provisional || self == .authorized }

    init(status: UNAuthorizationStatus) {
        switch status {
        case .notDetermined: self = .notDetermined
        case .provisional: self = .provisional
        case .authorized: self = .authorized
        case .denied: self = .denied
        default: self = .other
        }
    }
}

struct NoticeViewState: Equatable, Sendable {
    var open = false
    var visible = false
    var covered = false
}

struct NoticeHostState: Equatable, Sendable {
    var visible = false
    var intent: String?
    var id: String?

    static let empty = NoticeHostState()
}

struct NoticePendingOpen: Equatable, Sendable {
    var pairing: String
    var scope: String
    var generation: String?
    var id: String
    /// The destination was already handed out for this tap.
    var routed = false
}

struct NoticeDoor: Equatable, Sendable {
    var authorization: NoticePermission
    var preferenceOn: Bool
    var support: NoticeSupport
    var connected: Bool
    var screenLocked: Bool
    var covered: Bool = false

    var switchShown: Bool { connected && !screenLocked }

    /// First match wins. Ready copy stays when alerts are off, denied, or the journal is covered.
    var historyBody: String {
        if screenLocked { return NoticeCopy.unlock }
        if !connected { return NoticeCopy.unpaired }
        switch support {
        case .offline: return NoticeCopy.offline
        case .unsupported: return NoticeCopy.olderJournal
        case .apiOnly: return NoticeCopy.apiOnly
        case .locked: return NoticeCopy.journalLocked
        case .journalDenied: return NoticeCopy.notReady
        case .unknown: return ""
        case .ready: return NoticeCopy.readyBody
        }
    }

    var historyOpenEnabled: Bool {
        connected && support == .ready && !screenLocked && !covered
    }

    var showsRetry: Bool {
        switch support {
        case .offline, .unsupported, .apiOnly, .locked, .journalDenied: return true
        case .unknown, .ready: return false
        }
    }
}

enum NoticeHostScript {
    static func assignment(_ host: NoticeHostState) -> String? {
        if let intent = host.intent, !NoticeID.isItem(intent) { return nil }
        if let id = host.id, !NoticeID.isItem(id) { return nil }
        let intent = jsonString(host.intent)
        let id = jsonString(host.id)
        let visible = host.visible ? "true" : "false"
        return "window.__solstoneNoticeHost={v:1,visible:\(visible),intent:\(intent),id:\(id)};window.dispatchEvent(new Event(\"solstone:notice-host\"));"
    }

    static func matches(selectionIntent: String?, selectionID: String?, host: NoticeHostState) -> Bool {
        guard let selectionIntent, let selectionID, let intent = host.intent, let id = host.id else { return false }
        return selectionIntent == intent && selectionID == id
    }

    private static func jsonString(_ value: String?) -> String {
        guard let value else { return "null" }
        return "\"\(value)\""
    }
}

enum NoticeRequestBuilder {
    static let changesWait = "10"
    static let localTestPath = "/api/notifications/test"
    static let localTestBody = Data(#"{"delivery":"local"}"#.utf8)
    static let deviceHistoryPath = "/api/notifications/device"

    static func get(base: String?, path: String) -> URLRequest? {
        guard let base, let url = URL(string: base + path), url.host == "127.0.0.1" else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.attachLoopbackCapability()
        return request
    }

    static func post(base: String?, path: String, body: Data) -> URLRequest? {
        guard let base, let url = URL(string: base + path), url.host == "127.0.0.1" else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        request.attachLoopbackCapability()
        return request
    }

    /// The recorded test id, or nil when the response is not the one success object.
    static func acceptedLocalTestID(_ result: NoticeHTTPResult) -> String? {
        guard !result.failed, !result.bodyTruncated, result.status == 200 else { return nil }
        guard let object = try? JSONSerialization.jsonObject(with: result.body) as? [String: Any] else { return nil }
        guard jsonIntegerOne(object["v"]), jsonBool(object["requested"]) == true else { return nil }
        guard let id = object["id"] as? String, NoticeID.isItem(id) else { return nil }
        return id
    }

    static func isPrepared(_ request: URLRequest) -> Bool {
        request.url?.host == "127.0.0.1"
            && request.value(forHTTPHeaderField: "Cookie") == LoopbackCapability.process.cookieHeaderValue
            && request.httpShouldHandleCookies == false
    }

    static func changesPath(generation: String, since: UInt64) -> String {
        var components = URLComponents()
        components.path = "/api/notifications/changes"
        components.queryItems = [
            URLQueryItem(name: "generation", value: generation),
            URLQueryItem(name: "since", value: String(since)),
            URLQueryItem(name: "wait", value: changesWait),
        ]
        return components.string ?? "/api/notifications/changes"
    }

    private static func jsonBool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber else { return nil }
        guard CFGetTypeID(number as CFTypeRef) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    private static func jsonIntegerOne(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber else { return false }
        guard CFGetTypeID(number as CFTypeRef) != CFBooleanGetTypeID() else { return false }
        switch String(cString: number.objCType) {
        case "d", "f":
            return false
        default:
            return number.int64Value == 1 && number.doubleValue == 1
        }
    }
}
