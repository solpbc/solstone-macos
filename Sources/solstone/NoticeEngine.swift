// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import SPLTunnel
import UserNotifications

enum NoticeSupport: Equatable {
    case unknown
    case ready
    case apiOnly
    case unsupported
    case locked
    case journalDenied
    case offline
}

enum NoticePermission: Equatable {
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

enum NoticeCarrier: Equatable {
    case direct
    case relay
}

struct NoticeViewState: Equatable {
    var open = false
    var visible = false
    var covered = false
}

struct NoticeRow: Equatable {
    var id: String
    var revision: UInt64
    var state: String
    var read: Bool
    var alert: Bool
    var title: String
}

struct NoticeChangeItem: Equatable {
    var id: String
    var revision: UInt64
    var op: String
    var alert: Bool
}

struct NoticeMemory: Equatable {
    var revision: UInt64?
    var settled = false
    var outstanding = false
    var sawRead = false
}

struct NoticeHostState: Equatable {
    var visible = false
    var intent: String?
    var id: String?

    static let empty = NoticeHostState()
}

struct NoticePendingOpen: Equatable {
    var pairing: String
    var generation: String?
    var id: String
}

struct NoticeIntent: Equatable {
    var id: String
    var revision: UInt64?
    var effect: NoticeEffect
    var accept: Bool
    var remember: Bool
    var markRead: Bool
    var title: String
    var nonce: String?
    var apply: Bool

    static func skipped(id: String) -> NoticeIntent {
        NoticeIntent(
            id: id, revision: nil, effect: .ignore, accept: false, remember: false,
            markRead: false, title: "", nonce: nil, apply: false
        )
    }
}

struct NoticeCommit: Equatable {
    var post: [String] = []
    var remove: [String] = []
}

struct NoticeDoor: Equatable {
    var authorization: NoticePermission
    var preferenceOn: Bool
    var support: NoticeSupport
    var history: [String]
    var connected: Bool
    var screenLocked: Bool

    var historyVisible: Bool { true }
    var showsBannerControl: Bool { authorization == .provisional }

    var status: String {
        if screenLocked { return NoticeCopy.unlock }
        if !connected { return NoticeCopy.connect }
        if authorization == .denied { return NoticeCopy.macosBlocking }
        switch support {
        case .unsupported: return NoticeCopy.noHistory
        case .apiOnly, .locked, .journalDenied: return NoticeCopy.notReady
        case .offline: return NoticeCopy.offline
        case .unknown, .ready:
            return preferenceOn ? "" : NoticeCopy.alertsOff
        }
    }

    var showsRetry: Bool {
        switch support {
        case .offline, .unsupported, .apiOnly, .locked, .journalDenied: return true
        case .unknown, .ready: return false
        }
    }
}

enum NoticeSettingsOrder {
    static let sections = ["history", "authorization"]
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

struct NoticeEngine: Equatable {
    var pairing = ""
    var generation: String?
    var epoch: UInt64 = 0
    var ticket: UInt64 = 0
    var cursor: UInt64?
    var memory: [String: NoticeMemory] = [:]
    var history: [String] = []
    var titles: [String: String] = [:]
    var support: NoticeSupport = .unknown
    var preference = false
    var permission: NoticePermission = .notDetermined
    var carrier: NoticeCarrier = .direct
    var windowOpen = false
    var windowVisible = false
    var covered = false
    var screenLocked = false
    var backoff = false
    var needsSnapshot = true
    var pendingOpen: NoticePendingOpen?
    var host = NoticeHostState.empty
    var lastEffect: NoticeEffect = .ignore

    var foreground: Bool { windowOpen && windowVisible && !covered && !screenLocked }

    var wantsChanges: Bool {
        support == .ready && !needsSnapshot && !backoff && generation != nil && cursor != nil
    }

    var wantsProbe: Bool {
        !backoff && (support == .unknown || (needsSnapshot && support == .ready))
    }

    func outstandingIDs() -> [String] {
        memory.compactMap { $0.value.outstanding ? $0.key : nil }.sorted()
    }

    mutating func beginRequest() -> (ticket: UInt64, epoch: UInt64) {
        ticket &+= 1
        return (ticket, epoch)
    }

    func accepts(ticket: UInt64, epoch: UInt64) -> Bool {
        self.ticket == ticket && self.epoch == epoch
    }

    mutating func replacePairing(_ pairing: String) -> (old: String, ids: [String]) {
        let old = self.pairing
        let ids = outstandingIDs()
        self.pairing = pairing
        epoch &+= 1
        generation = nil
        cursor = nil
        memory = [:]
        history = []
        titles = [:]
        support = .unknown
        needsSnapshot = true
        pendingOpen = nil
        host = .empty
        backoff = false
        lastEffect = .reset
        return (old, ids)
    }

    mutating func setPreference(_ on: Bool) -> [NoticeIntent] {
        preference = on
        guard !on else { return [] }
        return outstandingIDs().map { id in
            plan(id: id, revision: memory[id]?.revision ?? 0, arrival: .live, disposition: memory[id].map { _ in .event }, alert: true, read: false, outstanding: true)
        }
    }

    mutating func noteSnapshotFailure(_ kind: NoticeSupport) {
        if support == .unknown || support == .offline || needsSnapshot && support == .ready {
            if kind == .offline { support = .offline } else if support == .unknown { support = kind }
        }
        if kind == .offline || !(kind == .unsupported || kind == .locked || kind == .journalDenied || kind == .apiOnly) {
            backoff = true
        }
        if kind == .unsupported || kind == .locked || kind == .journalDenied || kind == .apiOnly {
            support = kind
            needsSnapshot = false
            backoff = false
        }
    }

    mutating func applySnapshot(rows: [NoticeRow], generation: String, revision: UInt64, ticket: UInt64, epoch: UInt64) -> NoticeCommit {
        guard accepts(ticket: ticket, epoch: epoch) else { return NoticeCommit() }
        self.generation = generation
        history = rows.map(\.id)
        var commit = NoticeCommit()
        let seen = Set(rows.map(\.id))
        for row in rows {
            if !row.title.isEmpty { titles[row.id] = row.title }
            commit = merge(commit, self.commit(planSnapshot(row), posted: false))
        }
        for id in outstandingIDs() where !seen.contains(id) {
            commit = merge(commit, self.commit(planCancel(id: id, revision: (memory[id]?.revision ?? 0) + 1), posted: false))
        }
        if cursor == nil || revision >= (cursor ?? 0) { cursor = revision }
        support = .ready
        needsSnapshot = false
        backoff = false
        return commit
    }

    mutating func applyAPIOnly(rows: [NoticeRow], ticket: UInt64, epoch: UInt64) {
        guard accepts(ticket: ticket, epoch: epoch) else { return }
        history = rows.map(\.id)
        for row in rows where !row.title.isEmpty { titles[row.id] = row.title }
        support = .apiOnly
        needsSnapshot = false
    }

    mutating func applyReset(ticket: UInt64, epoch: UInt64) -> NoticeCommit {
        guard accepts(ticket: ticket, epoch: epoch) else { return NoticeCommit() }
        let remove = outstandingIDs()
        memory = [:]
        cursor = nil
        needsSnapshot = true
        host = .empty
        lastEffect = .reset
        return NoticeCommit(remove: remove)
    }

    mutating func noteChangesRevision(_ revision: UInt64, ticket: UInt64, epoch: UInt64) {
        guard accepts(ticket: ticket, epoch: epoch) else { return }
        guard cursor == nil || revision >= (cursor ?? 0) else { return }
        cursor = revision
    }

    mutating func noteTransportFailure() {
        backoff = true
        if support == .unknown { support = .offline }
    }

    mutating func releaseBackoff() {
        backoff = false
        if support == .offline {
            support = .unknown
            needsSnapshot = true
        }
    }

    mutating func retry() {
        backoff = false
        needsSnapshot = true
        if support != .ready { support = .unknown }
    }

    func planSnapshot(_ row: NoticeRow) -> NoticeIntent {
        plan(
            id: row.id,
            revision: row.revision,
            arrival: .catchUp,
            disposition: NoticeDecision.disposition(row.state),
            alert: row.alert,
            read: row.read,
            outstanding: memory[row.id]?.outstanding ?? false
        )
    }

    func planLive(id: String, revision: UInt64, alert: Bool, detail: NoticeRow) -> NoticeIntent {
        var intent = plan(
            id: id,
            revision: revision,
            arrival: .live,
            disposition: NoticeDecision.disposition(detail.state),
            alert: alert,
            read: detail.read,
            outstanding: memory[id]?.outstanding ?? false
        )
        intent.title = detail.title
        intent.markRead = detail.read || (memory[id]?.sawRead ?? false)
        return intent
    }

    func planCancel(id: String, revision: UInt64) -> NoticeIntent {
        plan(
            id: id,
            revision: revision,
            arrival: .live,
            disposition: .withdrawn,
            alert: false,
            read: false,
            outstanding: memory[id]?.outstanding ?? false
        )
    }

    mutating func commit(_ intent: NoticeIntent, posted: Bool) -> NoticeCommit {
        lastEffect = intent.effect
        guard intent.apply else { return NoticeCommit() }
        if intent.effect == .reset {
            let remove = outstandingIDs()
            memory = [:]
            cursor = nil
            needsSnapshot = true
            return NoticeCommit(remove: remove)
        }
        let arm = intent.effect == .local || intent.effect == .sealed
        guard !arm || posted else { return NoticeCommit() }
        var mem = memory[intent.id] ?? NoticeMemory()
        if intent.accept, let revision = intent.revision { mem.revision = revision }
        if intent.remember { mem.settled = true }
        if intent.markRead { mem.sawRead = true }
        if intent.effect == .clear { mem.outstanding = false }
        if arm && posted { mem.outstanding = true }
        memory[intent.id] = mem
        if !intent.title.isEmpty { titles[intent.id] = intent.title }
        if intent.effect == .inline, let nonce = intent.nonce {
            host = NoticeHostState(visible: true, intent: nonce, id: intent.id)
        }
        var commit = NoticeCommit()
        if intent.effect == .clear { commit.remove = [intent.id] }
        if arm && posted { commit.post = [intent.id] }
        return commit
    }

    mutating func noteClick(_ id: String) {
        guard NoticeID.isItem(id) else { return }
        pendingOpen = NoticePendingOpen(pairing: pairing, generation: generation, id: id)
    }

    func destination(for id: String) -> JournalWindowDestination? {
        guard support == .ready, !screenLocked, !covered, NoticeID.isItem(id) else { return nil }
        return JournalWindowDestination(path: "/app/notifications/\(id)")
    }

    mutating func takePendingDestination() -> JournalWindowDestination? {
        guard let pending = pendingOpen else { return nil }
        guard pending.pairing == pairing, pending.generation == generation else {
            pendingOpen = nil
            return nil
        }
        guard let destination = destination(for: pending.id) else { return nil }
        pendingOpen = nil
        return destination
    }

    func listDestination() -> JournalWindowDestination? {
        guard support == .ready, !screenLocked, !covered else { return nil }
        return JournalWindowDestination(path: "/app/notifications/")
    }

    mutating func syncVisibility() {
        if foreground, host.id != nil {
            host.visible = true
            return
        }
        host.visible = false
        if pendingOpen == nil {
            host.intent = nil
            host.id = nil
        }
    }

    /// The page echoed this tap. A different intent is stale and leaves the current one in place.
    @discardableResult
    mutating func consumeSelection(intent: String?, id: String?) -> Bool {
        guard NoticeHostScript.matches(selectionIntent: intent, selectionID: id, host: host) else { return false }
        host.intent = nil
        host.id = nil
        return true
    }

    private func plan(
        id: String,
        revision: UInt64,
        arrival: NoticeArrival,
        disposition: NoticeDisposition?,
        alert: Bool,
        read: Bool,
        outstanding: Bool
    ) -> NoticeIntent {
        let mem = memory[id] ?? NoticeMemory()
        let explicit = arrival == .live && mem.sawRead && !read && disposition != .withdrawn
        let fact = NoticeFact(
            scopeChanged: false,
            sameScope: true,
            revision: NoticeDecision.compare(stored: mem.revision, incoming: revision),
            arrival: arrival,
            disposition: disposition,
            alert: alert,
            read: read,
            explicitUnread: explicit,
            settled: mem.settled,
            outstanding: outstanding,
            permission: permission.allowsPost,
            preference: preference,
            foreground: foreground
        )
        let decision = NoticeDecision.decide(fact)
        let nonce = decision.effect == .inline ? NoticeID.nonce() : nil
        return NoticeIntent(
            id: id,
            revision: revision,
            effect: decision.effect,
            accept: decision.accept,
            remember: decision.remember,
            markRead: read || mem.sawRead,
            title: "",
            nonce: nonce,
            apply: true
        )
    }

    private func merge(_ left: NoticeCommit, _ right: NoticeCommit) -> NoticeCommit {
        NoticeCommit(post: left.post + right.post, remove: left.remove + right.remove)
    }
}

enum NoticeRequestBuilder {
    static let changesWait = "10"

    static func get(base: String?, path: String) -> URLRequest? {
        guard let base, let url = URL(string: base + path), url.host == "127.0.0.1" else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.attachLoopbackCapability()
        return request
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
}
