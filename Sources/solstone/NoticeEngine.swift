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
    var path: String?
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
    var scope: String
    var generation: String?
    var id: String
    /// The destination was already handed out for this tap.
    var routed = false
}

struct NoticeIntent: Equatable {
    var id: String
    var revision: UInt64?
    var effect: NoticeEffect
    var accept: Bool
    var remember: Bool
    var markRead: Bool
    var title: String
    var apply: Bool

    static func skipped(id: String) -> NoticeIntent {
        NoticeIntent(
            id: id, revision: nil, effect: .ignore, accept: false, remember: false,
            markRead: false, title: "", apply: false
        )
    }
}

struct NoticeCommit: Equatable {
    var post: [String] = []
    var remove: [String] = []
}

struct NoticeSnapshotApplied: Equatable {
    var commit = NoticeCommit()
    var drop: [String] = []
    /// Same-scope delivered ids missing from this page. Absence is not removal.
    var reconcile: [String] = []
}

struct NoticeDoor: Equatable {
    var authorization: NoticePermission
    var preferenceOn: Bool
    var support: NoticeSupport
    var history: [String]
    var connected: Bool
    var screenLocked: Bool
    var covered: Bool = false

    var historyVisible: Bool { true }
    var showsBannerControl: Bool { authorization == .provisional }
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
    var presentedID: String?
    var backoff = false
    var needsSnapshot = true
    var pendingOpen: NoticePendingOpen?
    var host = NoticeHostState.empty
    var lastEffect: NoticeEffect = .ignore

    var foreground: Bool { windowOpen && windowVisible && !covered && !screenLocked }

    /// True only when this id was sampled from the rendered page.
    func presents(_ id: String) -> Bool {
        foreground && presentedID == id
    }

    var wantsChanges: Bool {
        support == .ready && !needsSnapshot && !backoff && generation != nil && cursor != nil
    }

    var wantsProbe: Bool {
        !backoff && (support == .unknown || support == .offline || (needsSnapshot && support == .ready))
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

    mutating func replacePairing(_ pairing: String) -> (old: String, generation: String?, ids: [String]) {
        let old = self.pairing
        let previousGeneration = generation
        let ids = outstandingIDs()
        self.pairing = pairing
        preference = false
        epoch &+= 1
        generation = nil
        cursor = nil
        memory = [:]
        history = []
        titles = [:]
        support = .unknown
        needsSnapshot = true
        let kept = pendingOpen
        pendingOpen = nil
        host = .empty
        backoff = false
        lastEffect = .reset
        if !pairing.isEmpty, let kept, kept.scope == NoticeIdentifier.scope(for: pairing) {
            pendingOpen = NoticePendingOpen(
                pairing: pairing, scope: kept.scope, generation: kept.generation, id: kept.id
            )
        }
        return (old, previousGeneration, ids)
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

    mutating func applySnapshot(
        rows: [NoticeRow],
        generation: String,
        revision: UInt64,
        ticket: UInt64,
        epoch: UInt64,
        delivered: [String] = []
    ) -> NoticeSnapshotApplied {
        guard accepts(ticket: ticket, epoch: epoch) else { return NoticeSnapshotApplied() }
        if let current = self.generation, current != generation {
            memory = [:]
            titles = [:]
            cursor = nil
            pendingOpen = nil
            host.intent = nil
            host.id = nil
            lastEffect = .reset
        }
        self.generation = generation
        history = rows.map(\.id)
        let seen = Set(history)
        var drop: [String] = []
        var reconcile: [String] = []
        let scope = NoticeIdentifier.scope(for: pairing)
        for identifier in delivered where NoticeIdentifier.isOwn(identifier) {
            guard let click = NoticeIdentifier.parse(identifier),
                  click.scope == scope,
                  click.generation == generation else {
                drop.append(identifier)
                continue
            }
            if memory[click.id]?.outstanding == false {
                drop.append(identifier)
                continue
            }
            if memory[click.id] == nil {
                memory[click.id] = NoticeMemory(outstanding: true)
            }
            if !seen.contains(click.id), !reconcile.contains(click.id) {
                reconcile.append(click.id)
            }
        }
        var commit = NoticeCommit()
        for row in rows {
            if !row.title.isEmpty { titles[row.id] = row.title }
            commit = merge(commit, self.commit(planSnapshot(row, envelope: revision), posted: false))
        }
        if cursor == nil || revision >= (cursor ?? 0) { cursor = revision }
        support = .ready
        needsSnapshot = false
        backoff = false
        dropStalePending()
        return NoticeSnapshotApplied(commit: commit, drop: drop, reconcile: reconcile)
    }

    mutating func applyAPIOnly(rows: [NoticeRow], ticket: UInt64, epoch: UInt64) {
        guard accepts(ticket: ticket, epoch: epoch) else { return }
        history = rows.map(\.id)
        for row in rows where !row.title.isEmpty { titles[row.id] = row.title }
        support = .apiOnly
        needsSnapshot = false
    }

    /// A gap in the current generation. The next probe reconciles in place.
    mutating func noteSameGenerationGap(ticket: UInt64, epoch: UInt64) {
        guard accepts(ticket: ticket, epoch: epoch) else { return }
        needsSnapshot = true
    }

    mutating func applyReset(ticket: UInt64, epoch: UInt64) -> NoticeCommit {
        guard accepts(ticket: ticket, epoch: epoch) else { return NoticeCommit() }
        let remove = outstandingIDs()
        memory = [:]
        generation = nil
        cursor = nil
        needsSnapshot = true
        pendingOpen = nil
        host = .empty
        lastEffect = .reset
        return NoticeCommit(remove: remove)
    }

    mutating func noteChangesRevision(_ revision: UInt64, ticket: UInt64, epoch: UInt64) {
        guard accepts(ticket: ticket, epoch: epoch) else { return }
        guard cursor == nil || revision >= (cursor ?? 0) else { return }
        cursor = revision
    }

    mutating func noteRouteUnavailable() {
        guard !pairing.isEmpty else { return }
        if support != .offline {
            support = .offline
        }
        needsSnapshot = true
    }

    mutating func noteTransportFailure() {
        backoff = true
        if support == .unknown || support == .ready {
            support = .offline
            needsSnapshot = true
        }
    }

    mutating func releaseBackoff() {
        backoff = false
        if support == .offline {
            needsSnapshot = true
        }
    }

    mutating func recordLocalTest(id: String) {
        guard NoticeID.isItem(id) else { return }
        let existing = memory[id]
        memory[id] = NoticeMemory(
            revision: existing?.revision,
            settled: true,
            outstanding: true
        )
    }

    mutating func retry() {
        backoff = false
        needsSnapshot = true
        if support != .ready { support = .unknown }
    }

    /// `envelope` is the collection or detail document revision. It orders the
    /// row when the item's own revision is from an older sequence. The stored
    /// revision stays the item revision. The envelope does not move the cursor.
    func planSnapshot(_ row: NoticeRow, envelope: UInt64) -> NoticeIntent {
        let stored = memory[row.id]?.revision
        let ordering = Self.orderingRevision(stored: stored, item: row.revision, envelope: envelope)
        var intent = plan(
            id: row.id,
            revision: ordering,
            arrival: .catchUp,
            disposition: NoticeDecision.disposition(row.state),
            alert: row.alert,
            read: row.read,
            outstanding: memory[row.id]?.outstanding ?? false
        )
        if ordering != row.revision, intent.accept {
            intent.revision = row.revision
        }
        return intent
    }

    static func orderingRevision(stored: UInt64?, item: UInt64, envelope: UInt64) -> UInt64 {
        guard let stored, item < stored, envelope > stored else { return item }
        return envelope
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
        if intent.effect == .ignore && !intent.accept && !intent.remember {
            return NoticeCommit()
        }
        var mem = memory[intent.id] ?? NoticeMemory()
        if intent.accept, let revision = intent.revision { mem.revision = revision }
        if intent.remember { mem.settled = true }
        if intent.markRead && (intent.accept || intent.remember) { mem.sawRead = true }
        if intent.effect == .clear { mem.outstanding = false }
        if arm && posted { mem.outstanding = true }
        memory[intent.id] = mem
        if !intent.title.isEmpty { titles[intent.id] = intent.title }
        var commit = NoticeCommit()
        if intent.effect == .clear { commit.remove = [intent.id] }
        if arm && posted { commit.post = [intent.id] }
        return commit
    }

    /// A tap can arrive before the first pairing lookup. Keep the latest scoped
    /// reference, and drop it once a known pairing or generation disagrees.
    @discardableResult
    mutating func noteClick(_ click: NoticeIdentifier.Click) -> Bool {
        guard !click.scope.isEmpty, !click.generation.isEmpty, NoticeID.isItem(click.id) else { return false }
        if !pairing.isEmpty, NoticeIdentifier.scope(for: pairing) != click.scope { return false }
        if let generation, generation != click.generation { return false }
        host.intent = nil
        host.id = nil
        pendingOpen = NoticePendingOpen(
            pairing: pairing, scope: click.scope, generation: click.generation, id: click.id
        )
        if support == .ready, let generation, generation == click.generation, !pairing.isEmpty {
            armPendingIntent()
        }
        return true
    }

    func destination(for id: String) -> JournalWindowDestination? {
        guard support == .ready, !screenLocked, !covered, NoticeID.isItem(id) else { return nil }
        return JournalWindowDestination(path: "/app/notifications/\(id)")
    }

    /// A click waits out a cold start. An unknown pairing keeps it. A known
    /// pairing or generation that disagrees drops it.
    mutating func dropStalePending() {
        guard let pending = pendingOpen else { return }
        guard let pendingGeneration = pending.generation, !pendingGeneration.isEmpty, !pending.scope.isEmpty, NoticeID.isItem(pending.id) else {
            clearPendingIntent()
            return
        }
        if pairing.isEmpty { return }
        guard pending.scope == NoticeIdentifier.scope(for: pairing) else {
            clearPendingIntent()
            return
        }
        if pending.pairing != pairing { pendingOpen?.pairing = pairing }
        if let generation, generation != pendingGeneration {
            clearPendingIntent()
        }
    }

    mutating func armPendingIntent() {
        guard let pending = pendingOpen else { return }
        if host.intent == nil { host.intent = NoticeID.nonce() }
        host.id = pending.id
    }

    mutating func takePendingDestination() -> JournalWindowDestination? {
        dropStalePending()
        guard var pending = pendingOpen, !pending.routed else { return nil }
        guard let pendingGeneration = pending.generation,
              let generation,
              generation == pendingGeneration,
              !pairing.isEmpty,
              pending.scope == NoticeIdentifier.scope(for: pairing),
              let destination = destination(for: pending.id) else { return nil }
        pending.routed = true
        pending.pairing = pairing
        pendingOpen = pending
        armPendingIntent()
        return destination
    }

    /// A failed navigation may try the same tap again. A second delivery while
    /// the first route is still waiting does not.
    mutating func releaseRoute() {
        pendingOpen?.routed = false
    }

    private mutating func clearPendingIntent() {
        guard pendingOpen != nil || host.intent != nil || host.id != nil else { return }
        pendingOpen = nil
        host.intent = nil
        host.id = nil
    }

    func listDestination() -> JournalWindowDestination? {
        guard support == .ready, !screenLocked, !covered else { return nil }
        return JournalWindowDestination(path: "/app/notifications/")
    }

    mutating func syncVisibility() {
        host.visible = foreground
    }

    /// Retire only while the journal is visible and the page echoed this tap.
    @discardableResult
    mutating func consumeSelection(intent: String?, id: String?) -> Bool {
        guard host.visible, NoticeHostScript.matches(selectionIntent: intent, selectionID: id, host: host) else { return false }
        host.intent = nil
        host.id = nil
        pendingOpen = nil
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
            foreground: presents(id)
        )
        let decision = NoticeDecision.decide(fact)
        return NoticeIntent(
            id: id,
            revision: revision,
            effect: decision.effect,
            accept: decision.accept,
            remember: decision.remember,
            markRead: read || mem.sawRead,
            title: "",
            apply: true
        )
    }

    private func merge(_ left: NoticeCommit, _ right: NoticeCommit) -> NoticeCommit {
        NoticeCommit(post: left.post + right.post, remove: left.remove + right.remove)
    }
}

enum NoticeSelectionReadback {
    /// Immediate first read, short fast start through the first second, then one read per second
    /// up to 40 seconds while a matching item tap remains visible and pending.
    static let retryDelays: [Duration] = [
        .milliseconds(250),
        .milliseconds(250),
        .milliseconds(500),
    ] + Array(repeating: .seconds(1), count: 39)
    static var limit: Int { retryDelays.count + 1 }

    static func delay(afterAttempt attempt: Int) -> Duration? {
        guard attempt >= 0, attempt < retryDelays.count else { return nil }
        return retryDelays[attempt]
    }

    static func shouldRetry(matched: Bool, intentPending: Bool, attempt: Int) -> Bool {
        !matched && intentPending && delay(afterAttempt: attempt) != nil
    }

    /// Runs the bounded readback schedule until the selection matches, the tap is no longer
    /// visible and pending, the caller supersedes this pass, or the schedule expires.
    @MainActor
    static func run(
        canContinue: @MainActor () -> Bool,
        read: @MainActor () async -> (intent: String?, id: String?),
        consume: @MainActor (String?, String?) -> Bool,
        intentPending: @MainActor () -> Bool,
        sleep: @MainActor (Duration) async -> Void
    ) async {
        var attempt = 0
        while !Task.isCancelled && canContinue() && intentPending() {
            let selection = await read()
            guard !Task.isCancelled && canContinue() else { return }
            let matched = consume(selection.intent, selection.id)
            guard shouldRetry(matched: matched, intentPending: intentPending(), attempt: attempt),
                  let delay = delay(afterAttempt: attempt) else { return }
            await sleep(delay)
            attempt += 1
        }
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

    static let localTestPath = "/api/notifications/test"
    static let localTestBody = Data(#"{"delivery":"local"}"#.utf8)
    static let deviceHistoryPath = "/api/notifications/device"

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

    /// The recorded device-history notification id, or nil when the response is not
    /// a `200` JSON object carrying an exact 32-lowercase-hex `"id"`.
    static func acceptedDeviceHistoryID(_ result: NoticeHTTPResult) -> String? {
        guard !result.failed, result.status == 200 else { return nil }
        guard let object = try? JSONSerialization.jsonObject(with: result.body) as? [String: Any] else { return nil }
        guard let id = object["id"] as? String, NoticeID.isItem(id) else { return nil }
        return id
    }

    static func classifyDeviceHistoryResponse(_ result: NoticeHTTPResult) -> DeviceHistoryPostOutcome {
        if result.failed || result.status == 0 {
            return .retryable
        }
        switch result.status {
        case 200:
            return acceptedDeviceHistoryID(result) != nil ? .settled200 : .retryable
        case 410:
            return .settled410
        case 409:
            return .conflict
        case 404, 405, 300..<400:
            return .unsupported
        case 401, 403, 423:
            return .authBlocked
        case 408, 429, 500..<600:
            return .retryable
        case 400..<500:
            return .permanentError
        default:
            return .retryable
        }
    }

    /// The recorded test id, or nil when the response is not the one success object.
    static func acceptedLocalTestID(_ result: NoticeHTTPResult) -> String? {
        guard !result.failed, result.status == 200 else { return nil }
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
