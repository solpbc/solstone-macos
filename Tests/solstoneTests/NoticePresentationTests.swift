// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import Foundation
import Observation
import os
import Testing
import UserNotifications
import WebKit
@testable import solstone

private let itemA = String(repeating: "a", count: 32)
private let itemB = String(repeating: "b", count: 32)
private let pairingA = "alpha:finger"
private let pairingB = "beta:finger"

@MainActor
private final class NoticeSink {
    var attempts: [(id: String, title: String)] = []
    var pending: [String] = []
    var delivered: [String] = []
    var accept = true
    var reject: Set<String> = []

    func presenter() -> NoticePresenter {
        NoticePresenter(
            add: { [weak self] identifier, title, _ in
                guard let self else { return false }
                self.attempts.append((identifier, title))
                guard self.accept, !self.reject.contains(identifier) else { return false }
                self.pending.append(identifier)
                self.delivered.append(identifier)
                return true
            },
            removePending: { [weak self] identifiers in
                self?.pending.removeAll { identifiers.contains($0) }
            },
            removeDelivered: { [weak self] identifiers in
                self?.delivered.removeAll { identifiers.contains($0) }
            },
            ownIdentifiers: { [weak self] in
                guard let self else { return [] }
                return (self.pending + self.delivered).filter(NoticeIdentifier.isOwn)
            }
        )
    }
}

@MainActor
private final class ScriptedNoticeTransport: NoticeTransport {
    var routes: [String: NoticeHTTPResult] = [:]
    var calls: [String] = []
    var urls: [String] = []
    var onRequest: ((String) -> Void)?

    func get(_ request: URLRequest) async -> NoticeHTTPResult {
        let path = request.url?.path ?? ""
        calls.append(path)
        if let url = request.url { urls.append(url.absoluteString) }
        onRequest?(path)
        return routes[path] ?? NoticeHTTPResult(status: 500, body: Data(), failed: false)
    }

    func post(_ request: URLRequest) async -> NoticeHTTPResult {
        let path = request.url?.path ?? ""
        calls.append(path)
        if let url = request.url { urls.append(url.absoluteString) }
        onRequest?(path)
        return routes[path] ?? NoticeHTTPResult(status: 500, body: Data(), failed: false)
    }
}

@MainActor
private final class NoticeHarness {
    let store = InMemoryNoticePreferenceStore()
    let sink = NoticeSink()
    let transport = ScriptedNoticeTransport()
    let loop: NoticeLoop
    var opened: [String] = []
    var published = 0
    var pairing = pairingA
    var port: Int? = 9
    var permission = NoticePermission.authorized
    var carrier = NoticeCarrier.direct
    var view = NoticeViewState()
    var visibleNoticeID: String?

    init() {
        loop = NoticeLoop(preferences: store, presenter: sink.presenter(), transport: transport)
        loop.port = { [weak self] in self?.port ?? nil }
        loop.pairing = { [weak self] in self?.pairing }
        loop.carrier = { [weak self] in self?.carrier ?? .direct }
        loop.view = { [weak self] in self?.view ?? NoticeViewState() }
        loop.authorization = { [weak self] in self?.permission ?? .notDetermined }
        loop.open = { [weak self] destination in self?.opened.append(destination.path) }
        loop.hostPublisher = { [weak self] in self?.published += 1 }
        loop.visibleNoticeID = { [weak self] in self?.visibleNoticeID }
    }

    func serveList(_ rows: [[String: Any]], revision: Int = 3, generation: String = "g1") {
        transport.routes["/api/notifications"] = jsonResult([
            "protocol_version": 1,
            "generation": generation,
            "revision": revision,
            "items": rows,
        ])
        transport.routes["/app/notifications/ready.json"] = jsonResult(["protocol_version": 1])
    }

    func serveChanges(_ items: [[String: Any]], revision: Int, generation: String = "g1", reset: Bool = false) {
        transport.routes["/api/notifications/changes"] = jsonResult([
            "protocol_version": 1,
            "generation": generation,
            "revision": revision,
            "reset": reset,
            "items": items,
        ])
    }

    func serveDetail(_ id: String, revision: Int, read: Bool = false, title: String = "note", state: String = "event") {
        transport.routes["/api/notifications/\(id)"] = jsonResult([
            "protocol_version": 1,
            "generation": "g1",
            "revision": revision,
            "item": noticeRow(id, revision: revision, read: read, title: title, state: state),
        ])
    }
}

private func noticeHTTP(_ status: Int, _ body: String) -> NoticeHTTPResult {
    NoticeHTTPResult(status: status, body: Data(body.utf8), failed: false)
}

private func noticeRow(
    _ id: String,
    revision: Int,
    alert: Bool = false,
    read: Bool = false,
    title: String = "note",
    state: String = "event"
) -> [String: Any] {
    ["id": id, "revision": revision, "state": state, "read": read, "alert": alert, "title": title]
}

private func jsonResult(_ object: [String: Any], status: Int = 200) -> NoticeHTTPResult {
    NoticeHTTPResult(status: status, body: try! JSONSerialization.data(withJSONObject: object), failed: false)
}

private func noticeID(_ id: String, pairing: String = pairingA, generation: String = "g1") -> String {
    NoticeIdentifier.make(pairing: pairing, generation: generation, id: id)
}

@MainActor
private func openHistoryThenItem(_ id: String) async -> NoticeHarness {
    let harness = NoticeHarness()
    harness.serveList([noticeRow(id, revision: 1)])
    await harness.loop.step(sleep: false)
    harness.loop.openList()
    harness.loop.openItem(id)
    harness.loop.engine.windowOpen = true
    harness.loop.engine.windowVisible = true
    harness.loop.engine.syncVisibility()
    return harness
}

@MainActor
private func foregroundArrival(_ id: String, path: String, visible: String?) async -> NoticeHarness {
    let harness = NoticeHarness()
    harness.store.set(true, pairing: pairingA)
    harness.serveList([noticeRow(id, revision: 1)])
    await harness.loop.step(sleep: false)
    harness.view = NoticeViewState(open: true, visible: true, covered: false, path: path)
    harness.visibleNoticeID = visible
    harness.serveChanges([["id": id, "revision": 4, "op": "upsert", "alert": true]], revision: 4)
    harness.serveDetail(id, revision: 4, title: "note")
    await harness.loop.step(sleep: false)
    return harness
}

/// Runs the production readback schedule with synthetic time in milliseconds.
/// Cover, lock, departure, or replacement stop before the next read.
@MainActor
private func walkNoticeReadback(
    _ harness: NoticeHarness,
    intent: String?,
    id: String,
    canContinue: (@MainActor (Int) -> Bool)? = nil,
    beforeRead: (@MainActor (Int) -> Void)? = nil,
    visible: @MainActor (Int) -> Bool
) async -> (timesMs: [Int], consumes: Int) {
    var timesMs: [Int] = []
    var consumes = 0
    var elapsedMs = 0
    await NoticeSelectionReadback.run(
        canContinue: {
            beforeRead?(elapsedMs)
            if let canContinue, !canContinue(elapsedMs) { return false }
            return !harness.loop.engine.covered && !harness.loop.engine.screenLocked
        },
        read: {
            timesMs.append(elapsedMs)
            if visible(elapsedMs) {
                return (intent, id)
            }
            return (nil, nil)
        },
        consume: { readIntent, readID in
            let matched = harness.loop.engine.consumeSelection(intent: readIntent, id: readID)
            if matched { consumes += 1 }
            return matched
        },
        intentPending: {
            harness.loop.engine.host.intent != nil
        },
        sleep: { delay in
            let ms = Int(delay.components.seconds) * 1000
                + Int(delay.components.attoseconds / 1_000_000_000_000_000)
            elapsedMs += ms
        }
    )
    return (timesMs, consumes)
}

private func source(_ name: String) throws -> String {
    let url = URL(filePath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Sources/solstone/\(name)")
    return try String(contentsOf: url, encoding: .utf8)
}

@MainActor
@Suite("Notice presentation")
struct NoticePresentationTests {
    @Test func reviewColdAndRepeat() async {
        for cold in [true, false] {
            let h = NoticeHarness()
            let tap = NoticeIdentifier.Click(scope: NoticeIdentifier.scope(for: pairingA), generation: "g1", id: itemA)
            h.serveList([noticeRow(itemA, revision: 1)])
            if cold { h.loop.openClicked(tap) }
            await h.loop.step(sleep: false)
            if !cold { h.loop.openClicked(tap) }
            #expect(h.opened.count == 1)
            _ = h.loop.deliverPending()
            #expect(h.opened.count == 1)
        }
    }

    @Test func reviewLaterChoiceDoesNotReplay() async {
        let h = NoticeHarness()
        h.serveList([noticeRow(itemA, revision: 1), noticeRow(itemB, revision: 2)])
        await h.loop.step(sleep: false)
        h.loop.openItem(itemA)
        let first = h.loop.engine.host.intent
        #expect(h.opened == ["/app/notifications/\(itemA)"])
        h.loop.openItem(itemB)
        let second = h.loop.engine.host.intent
        #expect(second != nil)
        #expect(second != first)
        #expect(h.opened == ["/app/notifications/\(itemA)", "/app/notifications/\(itemB)"])
        h.loop.deliverPending()
        #expect(h.opened.count == 2)
        h.loop.engine.windowOpen = true
        h.loop.engine.windowVisible = true
        h.loop.engine.syncVisibility()
        let consumed = h.loop.engine.consumeSelection(intent: second, id: itemB)
        #expect(consumed)
        h.loop.releaseRoute()
        h.loop.deliverPending()
        #expect(h.opened.count == 2)

        let retry = NoticeHarness()
        retry.serveList([noticeRow(itemA, revision: 1)])
        await retry.loop.step(sleep: false)
        retry.loop.openItem(itemA)
        retry.loop.deliverPending()
        #expect(retry.opened.count == 1)
        retry.loop.releaseRoute()
        #expect(retry.loop.deliverPending())
        #expect(retry.opened.count == 2)
        retry.loop.deliverPending()
        #expect(retry.opened.count == 2)
    }

    @Test func reviewSwitchDuringDetail() async {
        for change in [false, true] {
            let h = NoticeHarness()
            h.store.set(true, pairing: pairingA)
            h.serveList([])
            await h.loop.step(sleep: false)
            h.serveChanges([["id": itemA, "revision": 4, "op": "upsert", "alert": true]], revision: 4)
            h.serveDetail(itemA, revision: 1)
            h.transport.onRequest = { [weak h] path in
                if change && path == "/api/notifications/" + itemA { h?.pairing = pairingB }
            }
            await h.loop.step(sleep: false)
            #expect(h.pairing == (change ? pairingB : pairingA))
            #expect(h.sink.attempts.count == (change ? 0 : 1))
        }

        let stopped = NoticeHarness()
        stopped.store.set(true, pairing: pairingA)
        stopped.serveList([noticeRow(itemA, revision: 1)])
        await stopped.loop.step(sleep: false)
        stopped.serveChanges([["id": itemB, "revision": 4, "op": "upsert", "alert": true]], revision: 4)
        stopped.serveDetail(itemB, revision: 4, title: "two")
        stopped.loop.pairing = { nil }
        let calls = stopped.transport.calls.count
        await stopped.loop.step(sleep: false)
        #expect(stopped.transport.calls.count == calls)
        #expect(stopped.sink.attempts.isEmpty)
        #expect(stopped.loop.engine.pairing.isEmpty)
    }

    @Test func reviewMissingDelivered() async {
        let h = NoticeHarness()
        h.store.set(true, pairing: pairingA)
        let update = UpdateNotificationIdentifier.make(version: "1.0.0")
        h.sink.delivered = [noticeID(itemA), noticeID(itemB), update]
        var rows = [noticeRow(itemA, revision: 1, read: true)]
        for n in 1...49 {
            rows.append(noticeRow(String(format: "%032x", n), revision: 1))
        }
        h.serveList(rows, revision: 60)
        h.transport.routes["/api/notifications"] = jsonResult([
            "protocol_version": 1, "generation": "g1", "revision": 60,
            "items": rows, "total": 51, "unread_total": 50, "cursor": "page-two"
        ])
        h.serveDetail(itemB, revision: 1, read: false)
        await h.loop.step(sleep: false)
        #expect(!h.sink.delivered.contains(noticeID(itemA)))
        #expect(h.sink.delivered.contains(noticeID(itemB)))
        #expect(h.sink.delivered.contains(update))
        #expect(h.loop.engine.cursor == 60)
        #expect(h.sink.attempts.isEmpty)
    }

    @Test func reviewSameGenerationResetKeepsTheOtherNoticeAndTheTap() async {
        let h = NoticeHarness()
        h.store.set(true, pairing: pairingA)
        let update = UpdateNotificationIdentifier.make(version: "1.0.0")
        h.sink.delivered = [noticeID(itemA), noticeID(itemB), update]
        h.sink.pending = [noticeID(itemA), noticeID(itemB), update]
        h.serveList([
            noticeRow(itemA, revision: 12),
            noticeRow(itemB, revision: 12),
        ], revision: 12)
        await h.loop.step(sleep: false)
        h.loop.openItem(itemA)
        #expect(h.opened == ["/app/notifications/\(itemA)"])
        h.serveChanges([], revision: 20, generation: "g1", reset: true)
        await h.loop.step(sleep: false)
        #expect(h.loop.engine.needsSnapshot)
        #expect(h.loop.engine.generation == "g1")
        #expect(h.loop.engine.cursor == 12)
        #expect(h.loop.engine.memory[itemA]?.revision == 12)
        #expect(h.loop.engine.memory[itemB]?.revision == 12)
        #expect(h.loop.engine.memory[itemB]?.outstanding == true)
        #expect(h.sink.delivered.contains(noticeID(itemB)))
        #expect(h.sink.pending.contains(noticeID(itemB)))
        #expect(h.sink.delivered.contains(noticeID(itemA)))
        #expect(h.sink.delivered.contains(update))
        #expect(h.loop.engine.pendingOpen?.id == itemA)
        #expect(h.loop.engine.host.intent != nil)
        #expect(h.opened.count == 1)
        #expect(h.sink.attempts.isEmpty)
        let calls = h.transport.calls.count
        h.serveList([noticeRow(itemB, revision: 12)], revision: 13)
        await h.loop.step(sleep: false)
        #expect(h.transport.calls.dropFirst(calls).first == "/api/notifications")
        #expect(h.sink.delivered.contains(noticeID(itemB)))
        #expect(h.loop.engine.pendingOpen?.id == itemA)
        #expect(h.opened.count == 1)
        #expect(h.loop.engine.cursor == 13)
        #expect(h.sink.attempts.isEmpty)
    }

    @Test func reviewEnvelopeOrdersAReadAheadOfTheItemRevision() async {
        #expect(NoticeEngine.orderingRevision(stored: 12, item: 1, envelope: 13) == 13)
        #expect(NoticeEngine.orderingRevision(stored: 12, item: 1, envelope: 12) == 1)
        #expect(NoticeEngine.orderingRevision(stored: 12, item: 14, envelope: 13) == 14)
        #expect(NoticeEngine.orderingRevision(stored: nil, item: 1, envelope: 13) == 1)

        let read = await deliveredAtFeedRevision(12)
        read.serveChanges([], revision: 20, generation: "g1", reset: true)
        await read.loop.step(sleep: false)
        #expect(read.loop.engine.memory[itemA]?.revision == 12)
        #expect(read.loop.engine.memory[itemB]?.revision == 12)
        read.serveList([noticeRow(itemA, revision: 1, read: true)], revision: 13)
        read.transport.routes["/api/notifications/\(itemB)"] = detailDocument(
            itemB, documentRevision: 40, itemRevision: 1, read: true
        )
        await read.loop.step(sleep: false)
        #expect(!read.sink.delivered.contains(noticeID(itemA)))
        #expect(!read.sink.pending.contains(noticeID(itemA)))
        #expect(!read.sink.delivered.contains(noticeID(itemB)))
        #expect(!read.sink.pending.contains(noticeID(itemB)))
        #expect(read.loop.engine.memory[itemA]?.outstanding != true)
        #expect(read.loop.engine.memory[itemB]?.outstanding != true)
        #expect(read.loop.engine.memory[itemA]?.revision == 1)
        #expect(read.loop.engine.memory[itemB]?.revision == 1)
        #expect(read.loop.engine.cursor == 13)
        #expect(read.sink.attempts.isEmpty)

        let unread = await deliveredAtFeedRevision(12)
        unread.serveChanges([], revision: 20, generation: "g1", reset: true)
        await unread.loop.step(sleep: false)
        unread.serveList([noticeRow(itemA, revision: 1, read: true)], revision: 13)
        unread.transport.routes["/api/notifications/\(itemB)"] = detailDocument(
            itemB, documentRevision: 40, itemRevision: 1, alert: true, read: false
        )
        await unread.loop.step(sleep: false)
        #expect(!unread.sink.delivered.contains(noticeID(itemA)))
        #expect(unread.sink.delivered.contains(noticeID(itemB)))
        #expect(unread.sink.pending.contains(noticeID(itemB)))
        #expect(unread.loop.engine.memory[itemB]?.outstanding == true)
        #expect(unread.loop.engine.cursor == 13)
        #expect(unread.sink.attempts.isEmpty)

        let stale = await deliveredAtFeedRevision(12)
        stale.loop.engine.needsSnapshot = true
        stale.serveList([noticeRow(itemA, revision: 1, read: true)], revision: 12)
        await stale.loop.step(sleep: false)
        #expect(stale.sink.delivered.contains(noticeID(itemA)))
        #expect(stale.loop.engine.memory[itemA]?.outstanding == true)
        #expect(stale.loop.engine.memory[itemA]?.revision == 12)
        #expect(stale.loop.engine.cursor == 12)
    }

    @Test func sharedVectorsMatchTheBinding() throws {
        let url = URL(filePath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("vendor/solstone-notice-presentation/vectors/presentation.tsv")
        let text = try String(contentsOf: url, encoding: .utf8)
        var count = 0
        var seen = Set<String>()
        let named: Set<String> = [
            "snapshot_alert", "live_background", "live_foreground",
            "preference_off_outstanding", "selective_clear", "explicit_unread",
        ]
        for line in text.split(separator: "\n") {
            if line.hasPrefix("#") || line.hasPrefix("case") { continue }
            let fields = line.split(whereSeparator: \.isWhitespace).map(String.init)
            #expect(fields.count == 17, "\(line)")
            guard fields.count == 17 else { continue }
            let fact = try fact(fields)
            let raw = NoticeDecision.packed(fact)
            let effect = try code(fields[14], effect: true)
            let accept = try bit(fields[15])
            let remember = try bit(fields[16])
            let expected = UInt32(effect) | (UInt32(accept) << 8) | (UInt32(remember) << 16)
            #expect(raw == expected, "\(fields[0])")
            if named.contains(fields[0]) { seen.insert(fields[0]) }
            count += 1
        }
        #expect(count == 44)
        #expect(seen == named)
        #expect(NoticeDecision.decideUnknownCode() == .closed)
        let unlisted = NoticeFact(
            revision: .newer, arrival: .live, disposition: .active, alert: true,
            permission: true, preference: true, foreground: true
        )
        #expect(NoticeDecision.decide(unlisted).effect == .inline)
    }

    @Test func historyStaysReachableWithAlertsOff() async {
        let harness = NoticeHarness()
        harness.serveList([
            noticeRow(itemA, revision: 1, alert: true, title: "one"),
            noticeRow(itemB, revision: 2, alert: true, title: "two"),
        ])
        await harness.loop.step(sleep: false)
        #expect(harness.loop.engine.history == [itemA, itemB])
        #expect(harness.sink.attempts.isEmpty)
        #expect(harness.loop.engine.memory[itemA]?.revision == 1)
        #expect(harness.loop.engine.memory[itemA]?.settled == false)
        #expect(!harness.store.isStored(pairing: pairingA))
        let door = harness.loop.door(connected: true)
        #expect(door.historyVisible)
        #expect(door.history == [itemA, itemB])
        #expect(door.historyBody == NoticeCopy.readyBody)
        #expect(door.historyOpenEnabled)
        #expect(door.switchShown)
        harness.loop.openItem(itemA)
        #expect(harness.opened == ["/app/notifications/\(itemA)"])
        #expect(JournalWindowDestination(catalogHref: "/app/notifications/\(itemA)") == nil)
        #expect(harness.transport.calls.allSatisfy(allowedPath))
    }

    @Test func doorStaysForEveryAuthorization() {
        for authorization in [NoticePermission.authorized, .provisional, .denied] {
            for on in [false, true] {
                let door = NoticeDoor(
                    authorization: authorization, preferenceOn: on, support: .ready,
                    history: [itemA, itemB], connected: true, screenLocked: false
                )
                #expect(door.historyVisible)
                #expect(door.history == [itemA, itemB])
                #expect(door.historyBody == NoticeCopy.readyBody)
                #expect(door.historyOpenEnabled)
            }
        }
        #expect(NoticeDoor(
            authorization: .provisional, preferenceOn: false, support: .ready,
            history: [], connected: true, screenLocked: false
        ).showsBannerControl)
        #expect(!NoticeDoor(
            authorization: .authorized, preferenceOn: true, support: .ready,
            history: [], connected: true, screenLocked: false
        ).showsBannerControl)
        let denied = NoticeDoor(
            authorization: .denied, preferenceOn: false, support: .ready,
            history: [itemA], connected: true, screenLocked: false
        )
        #expect(denied.historyVisible)
        #expect(denied.historyBody == NoticeCopy.readyBody)
        #expect(denied.historyOpenEnabled)
        let offline = NoticeDoor(
            authorization: .authorized, preferenceOn: false, support: .offline,
            history: [], connected: true, screenLocked: false
        )
        #expect(offline.historyBody == NoticeCopy.offline)
        #expect(offline.historyBody != MacStrings.macos_app_cantreachyourjournalrightnow())
        #expect(offline.showsRetry)
        #expect(offline.switchShown)
        #expect(!offline.historyOpenEnabled)
    }

    @Test func historyCopyFollowsTheJournal() {
        let readyOff = NoticeDoor(
            authorization: .authorized, preferenceOn: false, support: .ready,
            history: [itemA], connected: true, screenLocked: false
        )
        #expect(readyOff.historyBody == NoticeCopy.readyBody)
        #expect(readyOff.historyOpenEnabled)
        #expect(readyOff.switchShown)
        let covered = NoticeDoor(
            authorization: .authorized, preferenceOn: true, support: .ready,
            history: [itemA], connected: true, screenLocked: false, covered: true
        )
        #expect(covered.historyBody == NoticeCopy.readyBody)
        #expect(!covered.historyOpenEnabled)
        #expect(covered.switchShown)
        let screen = NoticeDoor(
            authorization: .authorized, preferenceOn: true, support: .offline,
            history: [], connected: true, screenLocked: true
        )
        #expect(screen.historyBody == NoticeCopy.unlock)
        #expect(screen.historyBody != NoticeCopy.offline)
        #expect(!screen.switchShown)
        #expect(!screen.historyOpenEnabled)
        let unpaired = NoticeDoor(
            authorization: .authorized, preferenceOn: true, support: .ready,
            history: [itemA], connected: false, screenLocked: false
        )
        #expect(unpaired.historyBody == NoticeCopy.unpaired)
        #expect(!unpaired.switchShown)
        #expect(!unpaired.historyOpenEnabled)
        let unsupported = NoticeDoor(
            authorization: .authorized, preferenceOn: true, support: .unsupported,
            history: [], connected: true, screenLocked: false
        )
        #expect(unsupported.historyBody == NoticeCopy.olderJournal)
        #expect(unsupported.historyBody != MacStrings.macos_settings_thisjournaldoesnthavehistoryyet())
        #expect(unsupported.historyBody != NoticeCopy.notReady)
        #expect(!unsupported.historyOpenEnabled)
        let apiOnly = NoticeDoor(
            authorization: .authorized, preferenceOn: true, support: .apiOnly,
            history: [itemA], connected: true, screenLocked: false
        )
        let journalDenied = NoticeDoor(
            authorization: .authorized, preferenceOn: true, support: .journalDenied,
            history: [], connected: true, screenLocked: false
        )
        #expect(apiOnly.historyBody == NoticeCopy.apiOnly)
        #expect(journalDenied.historyBody == NoticeCopy.notReady)
        #expect(apiOnly.historyBody != journalDenied.historyBody)
        #expect(!apiOnly.historyOpenEnabled)
        #expect(!journalDenied.historyOpenEnabled)
        let locked = NoticeDoor(
            authorization: .authorized, preferenceOn: true, support: .locked,
            history: [], connected: true, screenLocked: false
        )
        #expect(locked.historyBody == NoticeCopy.journalLocked)
        #expect(NoticeCopy.journalLocked == MacStrings.macos_dashboardlock_locked())
        #expect(locked.showsRetry)
        #expect(locked.switchShown)
        #expect(!locked.historyOpenEnabled)
        let unknown = NoticeDoor(
            authorization: .notDetermined, preferenceOn: false, support: .unknown,
            history: [], connected: true, screenLocked: false
        )
        #expect(unknown.historyBody == "")
        #expect(!unknown.historyOpenEnabled)
        #expect(!unknown.showsRetry)
    }

    @Test func closedWindowPostsOneAlertAndForegroundDoesNot() async {
        let harness = NoticeHarness()
        harness.store.set(true, pairing: pairingA)
        harness.serveList([noticeRow(itemA, revision: 1)])
        await harness.loop.step(sleep: false)
        harness.serveChanges([["id": itemA, "revision": 4, "op": "upsert", "alert": true]], revision: 4)
        harness.serveDetail(itemA, revision: 4, title: "one")
        await harness.loop.step(sleep: false)
        #expect(harness.sink.attempts.count == 1)
        #expect(harness.sink.pending == [noticeID(itemA)])
        #expect(harness.loop.engine.memory[itemA]?.outstanding == true)
        #expect(harness.loop.engine.cursor == 4)
        harness.view = NoticeViewState(open: true, visible: true, covered: false, path: "/app/notifications/\(itemB)")
        harness.visibleNoticeID = itemB
        harness.serveChanges([["id": itemB, "revision": 5, "op": "upsert", "alert": true]], revision: 5)
        harness.serveDetail(itemB, revision: 5, title: "two")
        let published = harness.published
        await harness.loop.step(sleep: false)
        #expect(harness.sink.attempts.count == 1)
        #expect(harness.loop.engine.host.visible)
        #expect(!harness.loop.engine.presents(itemB))
        #expect(harness.loop.engine.presentedID == nil)
        #expect(harness.loop.engine.host.id == nil)
        #expect(harness.loop.engine.host.intent == nil)
        #expect(harness.published == published + 1)
        #expect(harness.loop.engine.lastEffect == .inline)
    }

    @Test func unrelatedPageStillPostsTheAlert() async {
        let harness = NoticeHarness()
        harness.store.set(true, pairing: pairingA)
        harness.serveList([noticeRow(itemA, revision: 1)])
        await harness.loop.step(sleep: false)
        harness.serveChanges([["id": itemA, "revision": 4, "op": "upsert", "alert": true]], revision: 4)
        harness.serveDetail(itemA, revision: 4, title: "one")
        await harness.loop.step(sleep: false)
        harness.view = NoticeViewState(open: true, visible: true, covered: false, path: "/app/home/")
        harness.serveChanges([["id": itemB, "revision": 5, "op": "upsert", "alert": true]], revision: 5)
        harness.serveDetail(itemB, revision: 5, title: "two")
        await harness.loop.step(sleep: false)
        #expect(harness.sink.attempts.count == 2)
        #expect(harness.sink.attempts.last?.0 == noticeID(itemB))
        #expect(harness.loop.engine.host.visible)
        #expect(!harness.loop.engine.presents(itemB))
        #expect(harness.loop.engine.presentedID == nil)
        #expect(harness.loop.engine.host.intent == nil)
        #expect(harness.loop.engine.lastEffect == .local)
    }

    @Test func renderedDetailSuppressesOnlyThatArrival() async {
        let failed = await foregroundArrival(itemA, path: "/app/notifications/\(itemA)", visible: nil)
        #expect(failed.sink.attempts.count == 1)
        #expect(failed.loop.engine.lastEffect == .local)
        #expect(failed.loop.engine.presentedID == nil)

        let rendered = await foregroundArrival(itemA, path: "/app/notifications/\(itemA)", visible: itemA)
        #expect(rendered.sink.attempts.isEmpty)
        #expect(rendered.loop.engine.lastEffect == .inline)
        #expect(!rendered.loop.engine.presents(itemA))

        let back = await foregroundArrival(itemA, path: "/app/notifications/", visible: nil)
        #expect(back.sink.attempts.count == 1)
        #expect(back.loop.engine.lastEffect == .local)

        let other = await foregroundArrival(itemB, path: "/app/notifications/\(itemA)", visible: itemA)
        #expect(other.sink.attempts.count == 1)
        #expect(other.sink.attempts.last?.0 == noticeID(itemB))
        #expect(other.loop.engine.lastEffect == .local)

        let unknown = await foregroundArrival(itemA, path: "/app/notifications/\(itemA)", visible: "not-an-item")
        #expect(unknown.sink.attempts.count == 1)
        #expect(unknown.loop.engine.lastEffect == .local)
        #expect(unknown.loop.engine.presentedID == nil)
    }

    @Test func coldClickWaitsUntilTheSnapshotAgrees() async {
        let click = NoticeIdentifier.Click(
            scope: NoticeIdentifier.scope(for: pairingA), generation: "g1", id: itemA
        )
        let before = NoticeHarness()
        before.loop.openClicked(click)
        #expect(before.opened.isEmpty)
        #expect(before.loop.engine.pendingOpen?.id == itemA)
        #expect(before.loop.engine.pendingOpen?.generation == "g1")
        #expect(before.loop.engine.pendingOpen?.scope == click.scope)
        #expect(before.loop.engine.host.intent == nil)

        let harness = NoticeHarness()
        await harness.loop.step(sleep: false)
        #expect(harness.loop.engine.pairing == pairingA)
        #expect(harness.loop.engine.generation == nil)
        harness.loop.openClicked(click)
        #expect(harness.opened.isEmpty)
        #expect(harness.loop.engine.host.intent == nil)
        #expect(harness.loop.engine.pendingOpen?.generation == "g1")
        #expect(harness.loop.engine.pendingOpen?.id == itemA)
        harness.serveList([noticeRow(itemA, revision: 1)], generation: "g1")
        harness.loop.retry()
        await harness.loop.step(sleep: false)
        #expect(harness.opened == ["/app/notifications/\(itemA)"])
        #expect(harness.loop.engine.host.intent != nil)
        #expect(harness.loop.engine.pendingOpen?.id == itemA)
        harness.loop.deliverPending()
        #expect(harness.opened.count == 1)
        #expect(harness.loop.engine.pendingOpen?.id == itemA)
        harness.loop.engine.windowOpen = true
        harness.loop.engine.windowVisible = true
        harness.loop.engine.syncVisibility()
        let intent = harness.loop.engine.host.intent
        let consumed = harness.loop.engine.consumeSelection(intent: intent, id: itemA)
        #expect(consumed)
        #expect(harness.loop.engine.pendingOpen == nil)
        harness.loop.deliverPending()
        #expect(harness.opened.count == 1)

        let stale = NoticeHarness()
        await stale.loop.step(sleep: false)
        stale.loop.openClicked(NoticeIdentifier.Click(
            scope: NoticeIdentifier.scope(for: pairingA), generation: "g9", id: itemA
        ))
        stale.serveList([noticeRow(itemA, revision: 1)], generation: "g1")
        stale.loop.retry()
        await stale.loop.step(sleep: false)
        #expect(stale.opened.isEmpty)
        #expect(stale.loop.engine.pendingOpen == nil)
        #expect(stale.loop.engine.host.intent == nil)
    }

    @Test func deletedDetailAdvancesAndAWrongBodyDoesNotPost() async {
        let deleted = NoticeHarness()
        deleted.store.set(true, pairing: pairingA)
        deleted.serveList([
            noticeRow(itemA, revision: 1),
            noticeRow(itemB, revision: 2),
        ], revision: 3)
        await deleted.loop.step(sleep: false)
        deleted.serveChanges([
            ["id": itemA, "revision": 4, "op": "upsert", "alert": true],
            ["id": itemB, "revision": 5, "op": "upsert", "alert": true],
        ], revision: 5)
        deleted.transport.routes["/api/notifications/\(itemA)"] = NoticeHTTPResult(status: 404, body: Data(), failed: false)
        deleted.serveDetail(itemB, revision: 5, title: "two")
        await deleted.loop.step(sleep: false)
        #expect(deleted.sink.attempts.count == 1)
        #expect(deleted.sink.pending == [noticeID(itemB)])
        #expect(deleted.loop.engine.cursor == 5)
        #expect(deleted.loop.engine.memory[itemA]?.revision == 1)
        #expect(deleted.loop.engine.memory[itemB]?.revision == 5)

        let gone = NoticeHarness()
        gone.store.set(true, pairing: pairingA)
        gone.serveList([noticeRow(itemA, revision: 1)], revision: 3)
        await gone.loop.step(sleep: false)
        gone.serveChanges([["id": itemA, "revision": 4, "op": "upsert", "alert": true]], revision: 4)
        gone.transport.routes["/api/notifications/\(itemA)"] = NoticeHTTPResult(status: 410, body: Data(), failed: false)
        await gone.loop.step(sleep: false)
        #expect(gone.sink.attempts.isEmpty)
        #expect(gone.loop.engine.cursor == 4)

        let mismatch = NoticeHarness()
        mismatch.store.set(true, pairing: pairingA)
        mismatch.serveList([noticeRow(itemA, revision: 1)], revision: 3)
        await mismatch.loop.step(sleep: false)
        mismatch.serveChanges([["id": itemA, "revision": 4, "op": "upsert", "alert": true]], revision: 4)
        mismatch.transport.routes["/api/notifications/\(itemA)"] = jsonResult([
            "protocol_version": 1,
            "generation": "g1",
            "item": noticeRow(itemB, revision: 4, title: "other"),
        ])
        await mismatch.loop.step(sleep: false)
        #expect(mismatch.sink.attempts.isEmpty)
        #expect(mismatch.loop.engine.cursor == 3)
        #expect(mismatch.loop.engine.memory[itemA]?.revision == 1)

        let otherGeneration = NoticeHarness()
        otherGeneration.store.set(true, pairing: pairingA)
        otherGeneration.serveList([noticeRow(itemA, revision: 1)], revision: 3)
        await otherGeneration.loop.step(sleep: false)
        otherGeneration.serveChanges([["id": itemA, "revision": 4, "op": "upsert", "alert": true]], revision: 4)
        otherGeneration.transport.routes["/api/notifications/\(itemA)"] = jsonResult([
            "protocol_version": 1,
            "generation": "g9",
            "item": noticeRow(itemA, revision: 4, title: "one"),
        ])
        await otherGeneration.loop.step(sleep: false)
        #expect(otherGeneration.sink.attempts.isEmpty)
        #expect(otherGeneration.loop.engine.cursor == 4)
    }

    @Test func rejectedPostIsAskedAgainAndHistoryRemains() async {
        let harness = NoticeHarness()
        harness.store.set(true, pairing: pairingA)
        harness.sink.accept = false
        harness.serveList([noticeRow(itemA, revision: 1, title: "one")], revision: 3)
        await harness.loop.step(sleep: false)
        harness.serveChanges([["id": itemA, "revision": 4, "op": "upsert", "alert": true]], revision: 8)
        harness.serveDetail(itemA, revision: 4, title: "one")
        await harness.loop.step(sleep: false)
        #expect(harness.sink.attempts.count == 1)
        #expect(harness.sink.pending.isEmpty)
        #expect(harness.loop.engine.memory[itemA]?.revision == 1)
        #expect(harness.loop.engine.memory[itemA]?.settled == false)
        #expect(harness.loop.engine.memory[itemA]?.outstanding != true)
        #expect(harness.loop.engine.cursor == 3)
        #expect(harness.loop.engine.history == [itemA])
        harness.sink.accept = true
        await harness.loop.step(sleep: false)
        #expect(harness.sink.attempts.count == 2)
        #expect(harness.loop.engine.memory[itemA]?.revision == 4)
        #expect(harness.loop.engine.lastEffect == .local)
        #expect(harness.sink.pending == [noticeID(itemA)])
    }

    @Test func rejectedPostDoesNotStallTheNextItemOrSpin() async {
        let harness = NoticeHarness()
        harness.store.set(true, pairing: pairingA)
        harness.serveList([
            noticeRow(itemA, revision: 1),
            noticeRow(itemB, revision: 2),
        ], revision: 3)
        await harness.loop.step(sleep: false)
        harness.sink.reject = [noticeID(itemA)]
        harness.serveChanges([
            ["id": itemA, "revision": 4, "op": "upsert", "alert": true],
            ["id": itemB, "revision": 5, "op": "upsert", "alert": true],
        ], revision: 5)
        harness.serveDetail(itemA, revision: 4, title: "one")
        harness.serveDetail(itemB, revision: 5, title: "two")
        var slept: [Duration] = []
        harness.loop.wait = { slept.append($0) }
        await harness.loop.step(sleep: true)
        #expect(slept == [.seconds(5)])
        #expect(harness.sink.pending == [noticeID(itemB)])
        #expect(harness.loop.engine.memory[itemA]?.revision == 1)
        #expect(harness.loop.engine.memory[itemB]?.revision == 5)
        #expect(harness.loop.engine.cursor == 3)
        let attempts = harness.sink.attempts.count
        harness.sink.reject = []
        await harness.loop.step(sleep: false)
        #expect(harness.sink.attempts.count == attempts + 1)
        #expect(harness.sink.attempts.last?.0 == noticeID(itemA))
        #expect(harness.loop.engine.memory[itemA]?.revision == 4)
        #expect(harness.loop.engine.cursor == 5)
        #expect(harness.sink.pending.contains(noticeID(itemB)))
    }

    @Test func alertFalseAndFailedDetailDoNotPost() async {
        let harness = NoticeHarness()
        harness.store.set(true, pairing: pairingA)
        harness.serveList([noticeRow(itemA, revision: 1)], revision: 3)
        await harness.loop.step(sleep: false)
        harness.serveChanges([["id": itemA, "revision": 4, "op": "upsert", "alert": false]], revision: 4)
        harness.serveDetail(itemA, revision: 4)
        await harness.loop.step(sleep: false)
        #expect(harness.sink.attempts.isEmpty)
        #expect(harness.loop.engine.memory[itemA]?.revision == 4)
        #expect(harness.loop.engine.memory[itemA]?.settled == false)
        harness.serveChanges([["id": itemB, "revision": 6, "op": "upsert", "alert": true]], revision: 6)
        harness.transport.routes["/api/notifications/\(itemB)"] = NoticeHTTPResult(status: 500, body: Data(), failed: false)
        await harness.loop.step(sleep: false)
        #expect(harness.sink.attempts.isEmpty)
        #expect(harness.loop.engine.memory[itemB] == nil)
        #expect(harness.loop.engine.cursor == 4)
    }

    @Test func cancelClearsOnlyThatIdentifier() async {
        let harness = NoticeHarness()
        harness.store.set(true, pairing: pairingA)
        harness.serveList([
            noticeRow(itemA, revision: 1, title: "one"),
            noticeRow(itemB, revision: 2, title: "two"),
        ])
        await harness.loop.step(sleep: false)
        harness.serveChanges([
            ["id": itemA, "revision": 4, "op": "upsert", "alert": true],
            ["id": itemB, "revision": 5, "op": "upsert", "alert": true],
        ], revision: 5)
        harness.serveDetail(itemA, revision: 4, title: "one")
        harness.serveDetail(itemB, revision: 5, title: "two")
        await harness.loop.step(sleep: false)
        let update = UpdateNotificationIdentifier.make(version: "9.9.9")
        harness.sink.pending.append(update)
        harness.sink.delivered.append(update)
        harness.serveChanges([["id": itemA, "revision": 6, "op": "cancel"]], revision: 6)
        let before = harness.transport.calls.count
        await harness.loop.step(sleep: false)
        #expect(harness.loop.engine.history == [itemA, itemB])
        #expect(harness.loop.engine.outstandingIDs() == [itemB])
        #expect(!harness.sink.pending.contains(noticeID(itemA)))
        #expect(!harness.sink.delivered.contains(noticeID(itemA)))
        #expect(harness.sink.pending.contains(noticeID(itemB)))
        #expect(harness.sink.delivered.contains(noticeID(itemB)))
        #expect(harness.sink.pending.contains(update))
        #expect(harness.sink.delivered.contains(update))
        #expect(!harness.transport.calls.dropFirst(before).contains("/api/notifications/\(itemA)"))
    }

    @Test func olderCancelDoesNotClear() async {
        let harness = NoticeHarness()
        harness.store.set(true, pairing: pairingA)
        harness.serveList([noticeRow(itemA, revision: 1)])
        await harness.loop.step(sleep: false)
        harness.serveChanges([["id": itemA, "revision": 8, "op": "upsert", "alert": true]], revision: 8)
        harness.serveDetail(itemA, revision: 8)
        await harness.loop.step(sleep: false)
        harness.serveChanges([["id": itemA, "revision": 3, "op": "cancel"]], revision: 9)
        await harness.loop.step(sleep: false)
        #expect(harness.loop.engine.memory[itemA]?.outstanding == true)
        #expect(harness.sink.pending.contains(noticeID(itemA)))
        #expect(harness.loop.engine.cursor == 9)
    }

    @Test func preferenceOffLeavesRoomForALaterNote() async {
        let harness = NoticeHarness()
        harness.serveList([noticeRow(itemA, revision: 1)])
        await harness.loop.step(sleep: false)
        harness.loop.engine.memory[itemA] = NoticeMemory(revision: 4, settled: false, outstanding: true, sawRead: false)
        harness.sink.pending = [noticeID(itemA)]
        harness.sink.delivered = [noticeID(itemA)]
        harness.loop.setPreference(false, pairing: pairingA)
        #expect(harness.loop.engine.memory[itemA]?.settled == false)
        #expect(harness.loop.engine.memory[itemA]?.outstanding == false)
        #expect(harness.sink.pending.isEmpty)
        #expect(harness.store.isOn(pairing: pairingA) == false)
        harness.loop.setPreference(true, pairing: pairingA)
        harness.serveChanges([["id": itemA, "revision": 5, "op": "upsert", "alert": true]], revision: 5)
        harness.serveDetail(itemA, revision: 5)
        await harness.loop.step(sleep: false)
        #expect(harness.sink.attempts.count == 1)
        #expect(harness.loop.engine.lastEffect == .local)
    }

    @Test func pairingOnDoesNotTurnAnotherPairingOn() async {
        let harness = NoticeHarness()
        harness.store.set(true, pairing: pairingA)
        harness.serveList([noticeRow(itemA, revision: 1, alert: true)])
        await harness.loop.step(sleep: false)
        #expect(harness.loop.engine.preference)
        #expect(harness.sink.attempts.isEmpty)
        harness.pairing = pairingB
        await harness.loop.step(sleep: false)
        #expect(!harness.loop.engine.preference)
        #expect(!harness.store.isStored(pairing: pairingB))
        #expect(harness.store.isOn(pairing: pairingA))
        #expect(harness.loop.engine.pendingOpen == nil)
        #expect(harness.sink.attempts.isEmpty)
    }

    @Test func readThenUnreadDoesNotPostAgain() async {
        let harness = NoticeHarness()
        harness.store.set(true, pairing: pairingA)
        harness.serveList([noticeRow(itemA, revision: 1)])
        await harness.loop.step(sleep: false)
        var remembered = harness.loop.engine.memory[itemA] ?? NoticeMemory()
        remembered.sawRead = true
        remembered.outstanding = true
        harness.loop.engine.memory[itemA] = remembered
        harness.serveChanges([["id": itemA, "revision": 5, "op": "upsert", "alert": true]], revision: 5)
        harness.serveDetail(itemA, revision: 5, read: false)
        await harness.loop.step(sleep: false)
        #expect(harness.sink.attempts.isEmpty)
        #expect(harness.loop.engine.memory[itemA]?.settled == true)
        #expect(harness.loop.engine.memory[itemA]?.outstanding == true)
        #expect(harness.loop.engine.memory[itemA]?.revision == 5)
    }

    @Test func deniedAndUndecidedDoNotPost() async {
        for permission in [NoticePermission.denied, .notDetermined] {
            let harness = NoticeHarness()
            harness.permission = permission
            harness.store.set(true, pairing: pairingA)
            harness.serveList([noticeRow(itemA, revision: 1)])
            await harness.loop.step(sleep: false)
            harness.serveChanges([["id": itemA, "revision": 4, "op": "upsert", "alert": true]], revision: 4)
            harness.serveDetail(itemA, revision: 4)
            await harness.loop.step(sleep: false)
            #expect(harness.sink.attempts.isEmpty)
            #expect(harness.loop.engine.lastEffect != .local)
        }
    }

    @Test func unsupportedJournalsDoNotWaitOrOpen() async {
        let missing = NoticeHarness()
        missing.transport.routes["/api/notifications"] = jsonResult(["protocol_version": 2])
        await missing.loop.step(sleep: false)
        missing.loop.openItem(itemA)
        await missing.loop.step(sleep: false)
        #expect(missing.loop.engine.support == .unsupported)
        #expect(missing.opened.isEmpty)
        #expect(!missing.transport.calls.contains("/api/notifications/changes"))

        let apiOnly = NoticeHarness()
        apiOnly.transport.routes["/api/notifications"] = jsonResult([
            "protocol_version": 1, "generation": "g1", "revision": 2,
            "items": [noticeRow(itemA, revision: 1)],
        ])
        apiOnly.transport.routes["/app/notifications/ready.json"] = NoticeHTTPResult(status: 404, body: Data(), failed: false)
        await apiOnly.loop.step(sleep: false)
        apiOnly.loop.openItem(itemA)
        await apiOnly.loop.step(sleep: false)
        #expect(apiOnly.loop.engine.support == .apiOnly)
        #expect(apiOnly.loop.engine.history == [itemA])
        #expect(apiOnly.opened.isEmpty)
        #expect(!apiOnly.transport.calls.contains("/api/notifications/changes"))

        let locked = NoticeHarness()
        locked.transport.routes["/api/notifications"] = NoticeHTTPResult(status: 401, body: Data(), failed: false)
        await locked.loop.step(sleep: false)
        locked.loop.openItem(itemA)
        await locked.loop.step(sleep: false)
        #expect(locked.loop.engine.support == .locked)
        #expect(locked.opened.isEmpty)
        #expect(locked.transport.calls == ["/api/notifications"])

        let denied = NoticeHarness()
        denied.transport.routes["/api/notifications"] = NoticeHTTPResult(status: 403, body: Data(), failed: false)
        await denied.loop.step(sleep: false)
        #expect(denied.loop.engine.support == .journalDenied)
        #expect(!denied.transport.calls.contains("/api/notifications/changes"))
    }

    @Test func landedListWithoutReadyPageStaysApiOnly() async {
        let harness = NoticeHarness()
        harness.store.set(true, pairing: pairingA)
        harness.transport.routes["/api/notifications"] = jsonResult([
            "protocol_version": 1,
            "items": [[
                "id": itemA,
                "kind": "episode",
                "title": "weekly",
                "body": "",
                "created_at": "2026-12-13T00:00:00Z",
                "target": "/app/week/",
                "state": "active",
                "read": false,
                "viewed_at": NSNull(),
                "revision": 1,
                "attention_revision": 1,
            ]],
            "total": 1,
            "cursor": NSNull(),
            "unread_total": 1,
            "generation": "g1",
            "revision": 4,
        ])
        harness.transport.routes["/app/notifications/ready.json"] = NoticeHTTPResult(
            status: 404,
            body: Data("<!doctype html><title>not found</title>".utf8),
            failed: false
        )
        await harness.loop.step(sleep: false)
        await harness.loop.step(sleep: false)
        #expect(harness.loop.engine.support == .apiOnly)
        #expect(harness.loop.engine.history == [itemA])
        #expect(harness.loop.engine.titles[itemA] == "weekly")
        #expect(harness.loop.engine.generation == nil)
        let door = harness.loop.door(connected: true)
        #expect(door.historyBody == NoticeCopy.apiOnly)
        #expect(door.historyBody != NoticeCopy.notReady)
        #expect(door.showsRetry)
        #expect(door.historyVisible)
        #expect(!door.historyOpenEnabled)
        harness.loop.openItem(itemA)
        harness.loop.openList()
        #expect(harness.opened.isEmpty)
        #expect(harness.transport.calls == ["/api/notifications", "/app/notifications/ready.json"])
    }

    @Test func failedListDoesNotClearOrAdvance() async {
        let harness = NoticeHarness()
        harness.store.set(true, pairing: pairingA)
        harness.serveList([noticeRow(itemA, revision: 1)], revision: 7)
        await harness.loop.step(sleep: false)
        harness.serveChanges([["id": itemA, "revision": 8, "op": "upsert", "alert": true]], revision: 8)
        harness.serveDetail(itemA, revision: 8)
        await harness.loop.step(sleep: false)
        #expect(harness.loop.engine.outstandingIDs() == [itemA])
        harness.transport.routes["/api/notifications/changes"] = NoticeHTTPResult(status: 500, body: Data(), failed: false)
        let calls = harness.transport.calls.count
        await harness.loop.step(sleep: false)
        await harness.loop.step(sleep: false)
        #expect(harness.transport.calls.count == calls + 1)
        #expect(harness.loop.engine.cursor == 8)
        #expect(harness.loop.engine.outstandingIDs() == [itemA])
        #expect(harness.loop.engine.history == [itemA])
    }

    @Test func resetDropsTheBodyAndSnapshotsNext() async {
        let harness = NoticeHarness()
        harness.store.set(true, pairing: pairingA)
        harness.serveList([noticeRow(itemA, revision: 1)], revision: 3)
        await harness.loop.step(sleep: false)
        harness.serveChanges([["id": itemA, "revision": 4, "op": "upsert", "alert": true]], revision: 4)
        harness.serveDetail(itemA, revision: 4)
        await harness.loop.step(sleep: false)
        harness.serveChanges(
            [["id": itemA, "revision": 9, "op": "upsert", "alert": true]],
            revision: 9, generation: "g2", reset: true
        )
        let before = harness.transport.calls.count
        await harness.loop.step(sleep: false)
        #expect(harness.loop.engine.memory.isEmpty)
        #expect(harness.loop.engine.cursor == nil)
        #expect(harness.loop.engine.needsSnapshot)
        #expect(harness.sink.attempts.count == 1)
        #expect(!harness.transport.calls.dropFirst(before).contains("/api/notifications/\(itemA)"))
        await harness.loop.step(sleep: false)
        #expect(harness.transport.calls.dropFirst(before + 1).first == "/api/notifications")
    }

    @Test func olderCollectionRevisionDoesNotMoveBackward() async {
        let harness = NoticeHarness()
        harness.serveList([noticeRow(itemA, revision: 1)], revision: 10)
        await harness.loop.step(sleep: false)
        harness.serveChanges([], revision: 4)
        await harness.loop.step(sleep: false)
        #expect(harness.loop.engine.cursor == 10)
    }

    @Test func transportFailureWaitsForBackoff() async {
        let harness = NoticeHarness()
        harness.serveList([noticeRow(itemA, revision: 1)])
        await harness.loop.step(sleep: false)
        harness.transport.routes["/api/notifications/changes"] = NoticeHTTPResult(status: 0, body: Data(), failed: true)
        await harness.loop.step(sleep: false)
        let calls = harness.transport.calls.count
        let paused = await harness.loop.step(sleep: false)
        #expect(!paused)
        #expect(harness.transport.calls.count == calls)
        #expect(harness.loop.engine.backoff)
    }

    @Test func pairingChangeDropsNoticesAndKeepsTheUpdate() async {
        let harness = NoticeHarness()
        harness.store.set(true, pairing: pairingA)
        harness.serveList([noticeRow(itemA, revision: 1, title: "one")])
        await harness.loop.step(sleep: false)
        harness.serveChanges([["id": itemA, "revision": 4, "op": "upsert", "alert": true]], revision: 4)
        harness.serveDetail(itemA, revision: 4, title: "one")
        await harness.loop.step(sleep: false)
        harness.loop.engine.covered = true
        harness.loop.openItem(itemA)
        #expect(harness.loop.engine.pendingOpen?.id == itemA)
        let update = UpdateNotificationIdentifier.make(version: "1.2.3")
        harness.sink.pending.append(update)
        harness.sink.delivered.append(update)
        harness.pairing = pairingB
        await harness.loop.step(sleep: false)
        #expect(harness.loop.engine.pendingOpen == nil)
        #expect(!harness.sink.pending.contains(noticeID(itemA)))
        #expect(!harness.sink.delivered.contains(noticeID(itemA)))
        #expect(harness.sink.pending.contains(update))
        #expect(harness.sink.delivered.contains(update))
        #expect(!harness.store.isStored(pairing: pairingB))
    }

    @Test func lockAndCoverHoldTheOpen() async {
        let harness = NoticeHarness()
        harness.serveList([noticeRow(itemA, revision: 1)])
        await harness.loop.step(sleep: false)
        harness.loop.setScreenLocked(true)
        harness.loop.openItem(itemA)
        #expect(harness.opened.isEmpty)
        #expect(harness.loop.engine.pendingOpen?.id == itemA)
        harness.loop.setScreenLocked(false)
        #expect(harness.opened == ["/app/notifications/\(itemA)"])

        let covered = NoticeHarness()
        covered.serveList([noticeRow(itemA, revision: 1)])
        await covered.loop.step(sleep: false)
        covered.loop.engine.covered = true
        covered.loop.openItem(itemA)
        #expect(covered.opened.isEmpty)
        #expect(covered.loop.engine.pendingOpen?.id == itemA)
        covered.loop.engine.covered = false
        covered.loop.deliverPending()
        #expect(covered.opened == ["/app/notifications/\(itemA)"])
    }

    @Test func lockedClickIsScopedAgainAfterUnlock() async {
        let current = NoticeIdentifier.Click(
            scope: NoticeIdentifier.scope(for: pairingA), generation: "g1", id: itemA
        )
        let foreign = NoticeIdentifier.Click(
            scope: NoticeIdentifier.scope(for: pairingB), generation: "g1", id: itemA
        )
        let harness = NoticeHarness()
        harness.store.set(true, pairing: pairingA)
        harness.serveList([noticeRow(itemA, revision: 1)])
        await harness.loop.step(sleep: false)
        harness.loop.setScreenLocked(true)
        harness.loop.openClicked(foreign)
        #expect(harness.opened.isEmpty)
        #expect(harness.loop.engine.pendingOpen == nil)
        #expect(harness.loop.engine.host.intent == nil)
        harness.loop.openClicked(current)
        #expect(harness.opened.isEmpty)
        #expect(harness.loop.engine.pendingOpen?.pairing == pairingA)
        #expect(harness.loop.engine.pendingOpen?.generation == "g1")
        #expect(harness.loop.engine.pendingOpen?.id == itemA)
        harness.pairing = pairingB
        await harness.loop.step(sleep: false)
        harness.loop.setScreenLocked(false)
        #expect(harness.opened.isEmpty)
        #expect(harness.loop.engine.pendingOpen == nil)
        #expect(harness.loop.engine.host.intent == nil)

        let restored = NoticeHarness()
        restored.store.set(true, pairing: pairingA)
        restored.serveList([noticeRow(itemA, revision: 1)])
        await restored.loop.step(sleep: false)
        restored.loop.setScreenLocked(true)
        restored.loop.openClicked(current)
        restored.serveChanges([], revision: 4, generation: "g2", reset: true)
        await restored.loop.step(sleep: false)
        restored.loop.setScreenLocked(false)
        #expect(restored.opened.isEmpty)
        #expect(restored.loop.engine.host.intent == nil)

        let kept = NoticeHarness()
        kept.store.set(true, pairing: pairingA)
        kept.serveList([noticeRow(itemA, revision: 1)])
        await kept.loop.step(sleep: false)
        kept.loop.setScreenLocked(true)
        kept.loop.openClicked(current)
        kept.loop.setScreenLocked(false)
        #expect(kept.opened == ["/app/notifications/\(itemA)"])
        #expect(kept.loop.engine.host.intent != nil)
        #expect(kept.loop.engine.host.id == itemA)
    }

    @Test func foregroundRequiresAnOpenVisibleUncoveredWindow() {
        var engine = NoticeEngine()
        #expect(!engine.foreground)
        engine.windowOpen = true
        #expect(!engine.foreground)
        engine.windowVisible = true
        #expect(engine.foreground)
        engine.covered = true
        #expect(!engine.foreground)
        engine.covered = false
        engine.screenLocked = true
        #expect(!engine.foreground)
        engine.screenLocked = false
        engine.presentedID = itemA
        #expect(engine.presents(itemA))
        #expect(!engine.presents(itemB))
        engine.presentedID = nil
        #expect(!engine.presents(itemA))
        let totalDelayMs = NoticeSelectionReadback.retryDelays.reduce(0) { sum, delay in
            sum + Int(delay.components.seconds) * 1000 + Int(delay.components.attoseconds / 1_000_000_000_000_000)
        }
        #expect(totalDelayMs == 40_000)
        #expect(NoticeSelectionReadback.retryDelays.prefix(3) == [.milliseconds(250), .milliseconds(250), .milliseconds(500)])
        #expect(NoticeSelectionReadback.limit == NoticeSelectionReadback.retryDelays.count + 1)
        #expect(NoticeSelectionReadback.shouldRetry(matched: false, intentPending: true, attempt: 0))
        #expect(!NoticeSelectionReadback.shouldRetry(matched: true, intentPending: true, attempt: 0))
        #expect(!NoticeSelectionReadback.shouldRetry(matched: false, intentPending: false, attempt: 0))
        #expect(NoticeSelectionReadback.shouldRetry(
            matched: false, intentPending: true, attempt: NoticeSelectionReadback.retryDelays.count - 1
        ))
        #expect(!NoticeSelectionReadback.shouldRetry(
            matched: false, intentPending: true, attempt: NoticeSelectionReadback.retryDelays.count
        ))
    }

    @Test func slowSelectionConsumesOnceAndLeavesHistoryOpen() async throws {
        let fast = await openHistoryThenItem(itemA)
        let fastIntent = try #require(fast.loop.engine.host.intent)
        let fastRun = await walkNoticeReadback(fast, intent: fastIntent, id: itemA) { ms in
            ms >= 250
        }
        #expect(fastRun.timesMs == [0, 250])
        #expect(fastRun.consumes == 1)
        #expect(fast.loop.engine.pendingOpen == nil)

        let six = await openHistoryThenItem(itemA)
        #expect(six.opened == ["/app/notifications/", "/app/notifications/\(itemA)"])
        #expect(six.loop.engine.host.visible)
        let intent = try #require(six.loop.engine.host.intent)
        let walked = await walkNoticeReadback(six, intent: intent, id: itemA) { ms in
            ms >= 6_000 && ms <= 10_000
        }
        #expect(walked.timesMs == [0, 250, 500, 1_000, 2_000, 3_000, 4_000, 5_000, 6_000])
        #expect(walked.consumes == 1)
        #expect(six.loop.engine.host.intent == nil)
        #expect(six.loop.engine.pendingOpen == nil)
        #expect(six.opened == ["/app/notifications/", "/app/notifications/\(itemA)"])
        #expect(six.loop.engine.listDestination()?.path == "/app/notifications/")
        #expect(!six.loop.door(connected: true).showsRetry)
        let replay = six.loop.engine.consumeSelection(intent: intent, id: itemA)
        #expect(!replay)
        six.loop.releaseRoute()
        #expect(!six.loop.deliverPending())
        #expect(six.opened.count == 2)

        let four = await openHistoryThenItem(itemA)
        let early = try #require(four.loop.engine.host.intent)
        let lateStart = await walkNoticeReadback(four, intent: early, id: itemA) { ms in
            ms >= 4_000 && ms <= 10_000
        }
        #expect(lateStart.timesMs == [0, 250, 500, 1_000, 2_000, 3_000, 4_000])
        #expect(lateStart.consumes == 1)
        #expect(four.loop.engine.pendingOpen == nil)
        #expect(four.opened.count == 2)
        four.loop.releaseRoute()
        #expect(!four.loop.deliverPending())

        let tail = await openHistoryThenItem(itemA)
        let tailIntent = try #require(tail.loop.engine.host.intent)
        let atBound = await walkNoticeReadback(tail, intent: tailIntent, id: itemA) { ms in
            ms == 40_000
        }
        #expect(atBound.timesMs.first == 0)
        #expect(atBound.timesMs.last == 40_000)
        #expect(atBound.timesMs.count == NoticeSelectionReadback.limit)
        #expect(atBound.consumes == 1)
        #expect(tail.opened.count == 2)

        let missed = await openHistoryThenItem(itemA)
        let missedIntent = try #require(missed.loop.engine.host.intent)
        let afterBound = await walkNoticeReadback(missed, intent: missedIntent, id: itemA) { ms in
            ms == 41_000
        }
        #expect(afterBound.timesMs.last == 40_000)
        #expect(afterBound.timesMs.count == NoticeSelectionReadback.limit)
        #expect(afterBound.consumes == 0)
        #expect(missed.loop.engine.host.intent == missedIntent)
        #expect(missed.loop.engine.pendingOpen?.id == itemA)
        #expect(!missed.loop.deliverPending())
        #expect(missed.opened.count == 2)

        let covered = await openHistoryThenItem(itemA)
        let coverIntent = try #require(covered.loop.engine.host.intent)
        let held = await walkNoticeReadback(covered, intent: coverIntent, id: itemA, beforeRead: { ms in
            if ms == 2_000 { covered.loop.engine.covered = true }
        }) { _ in false }
        #expect(held.timesMs == [0, 250, 500, 1_000])
        #expect(held.consumes == 0)
        #expect(covered.loop.engine.host.intent == coverIntent)
        #expect(covered.opened.count == 2)

        let left = await openHistoryThenItem(itemA)
        let leftIntent = try #require(left.loop.engine.host.intent)
        let departed = await walkNoticeReadback(left, intent: leftIntent, id: itemA, beforeRead: { ms in
            if ms == 3_000 {
                left.loop.engine.host.intent = nil
                left.loop.engine.host.id = nil
            }
        }) { _ in false }
        #expect(departed.timesMs == [0, 250, 500, 1_000, 2_000])
        #expect(departed.consumes == 0)
        #expect(left.opened.count == 2)

        let replaced = await openHistoryThenItem(itemA)
        let replacedIntent = try #require(replaced.loop.engine.host.intent)
        let superseded = await walkNoticeReadback(
            replaced, intent: replacedIntent, id: itemA,
            canContinue: { ms in ms < 2_000 }
        ) { _ in false }
        #expect(superseded.timesMs == [0, 250, 500, 1_000])
        #expect(superseded.consumes == 0)

        let noIntent = await openHistoryThenItem(itemA)
        noIntent.loop.engine.host.intent = nil
        noIntent.loop.engine.host.id = nil
        let idle = await walkNoticeReadback(noIntent, intent: nil, id: itemA) { _ in true }
        #expect(idle.timesMs.isEmpty)
        #expect(idle.consumes == 0)
    }

    @Test func noticeJSONRejectsMisTypedBooleansAndNumbers() throws {
        let boolVersion = NoticeHTTPResult(
            status: 200,
            body: Data(#"{"protocol_version":true,"generation":"g1","revision":1,"items":[]}"#.utf8),
            failed: false
        )
        #expect(NoticeJSON.support(for: boolVersion) == .unsupported)
        #expect(!NoticeJSON.ready(boolVersion))

        let floatVersion = NoticeHTTPResult(
            status: 200,
            body: Data(#"{"protocol_version":1.0,"generation":"g1","revision":1,"items":[]}"#.utf8),
            failed: false
        )
        #expect(NoticeJSON.support(for: floatVersion) == .unsupported)
        #expect(!NoticeJSON.ready(floatVersion))

        let numericFlags = Data(
            #"{"protocol_version":1,"generation":"g1","revision":4,"reset":1,"items":[{"id":"\#(itemA)","revision":4,"op":"upsert","alert":1}]}"#.utf8
        )
        let parsedChanges = try #require(NoticeJSON.document(numericFlags))
        #expect(parsedChanges.version == 1)
        #expect(parsedChanges.revision == 4)
        #expect(parsedChanges.reset == false)
        #expect(parsedChanges.changes.first?.alert == false)

        let boolRevision = Data(
            #"{"protocol_version":1,"generation":"g1","revision":true,"items":[{"id":"\#(itemA)","revision":1,"state":"event","read":1,"alert":1,"title":"t"}]}"#.utf8
        )
        let parsedRows = try #require(NoticeJSON.document(boolRevision))
        #expect(parsedRows.revision == nil)
        #expect(parsedRows.rows.first?.read == false)
        #expect(parsedRows.rows.first?.alert == false)
    }

    @Test func realWebViewBridgeSamplesVisibleDetailAndConsumesSelection() async throws {
        let itemC = String(repeating: "c", count: 32)
        let store = InMemoryNoticePreferenceStore()
        let sink = NoticeSink()
        let transport = ScriptedNoticeTransport()
        let app = AppState.forSnapshot()
        let loop = NoticeLoop(preferences: store, presenter: sink.presenter(), transport: transport)
        app.noticeLoop = loop
        app.wireNoticeLoop(loop)
        loop.pairing = { pairingA }
        loop.port = { 9 }
        loop.authorization = { .authorized }
        var opened: [String] = []
        loop.open = { destination in opened.append(destination.path) }
        store.set(true, pairing: pairingA)

        transport.routes["/api/notifications"] = jsonResult([
            "protocol_version": 1, "generation": "g1", "revision": 3,
            "items": [noticeRow(itemA, revision: 1)],
        ])
        transport.routes["/app/notifications/ready.json"] = jsonResult(["protocol_version": 1])
        await loop.step(sleep: false)
        #expect(loop.engine.support == .ready)

        let config = JournalWebView.makeConfiguration(dataStore: .nonPersistent())
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 640, height: 480), configuration: config)
        let window = NSWindow(
            contentRect: webView.frame,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = webView
        defer {
            app.detachNoticeWebView(webView)
            app.noteNoticeWindowClosed()
            window.contentView = nil
            window.orderOut(nil)
            window.close()
        }

        let html = """
        <!doctype html><html><body><script>
        window.__testVisible = null;
        window.__testDelaySelection = false;
        window.addEventListener('solstone:notice-host', function () {
          var h = window.__solstoneNoticeHost;
          if (!h || !h.visible || !h.intent || !h.id) {
            window.__solstoneNoticeSelection = null;
            return;
          }
          if (window.__testDelaySelection) {
            setTimeout(function () {
              window.__solstoneNoticeSelection = { v: 1, intent: h.intent, id: h.id };
            }, 150);
          }
        });
        </script></body></html>
        """
        webView.loadHTMLString(html, baseURL: URL(string: "http://127.0.0.1:9/app/notifications/\(itemA)"))
        var loaded = false
        for _ in 0..<50 {
            if let ready = try? await webView.callAsyncJavaScript(
                "return document.readyState;", arguments: [:], in: nil, contentWorld: .page
            ) as? String, ready == "complete" {
                loaded = true
                break
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(loaded)

        app.attachNoticeWebView(webView)
        app.noteNoticeView(open: true, visible: true, covered: false)

        // 1. Missing getter (failed / non-notification page on A's URL) does not suppress A.
        transport.routes["/api/notifications/changes"] = jsonResult([
            "protocol_version": 1, "generation": "g1", "revision": 4, "reset": false,
            "items": [["id": itemA, "revision": 4, "op": "upsert", "alert": true]],
        ])
        transport.routes["/api/notifications/\(itemA)"] = jsonResult([
            "protocol_version": 1, "generation": "g1", "revision": 4,
            "item": noticeRow(itemA, revision: 4, title: "first"),
        ])
        await loop.step(sleep: false)
        #expect(sink.attempts.count == 1)
        #expect(loop.engine.lastEffect == .local)

        // 2. Rendered A opened manually (no host intent) suppresses A, not unrelated B.
        _ = try await webView.callAsyncJavaScript(
            "window.__solstoneVisibleNoticeId = function () { return window.__testVisible; }; window.__testVisible = '\(itemA)';",
            arguments: [:], in: nil, contentWorld: .page
        )
        let itemD = String(repeating: "d", count: 32)
        _ = try await webView.callAsyncJavaScript(
            "window.__testVisible = '\(itemD)';",
            arguments: [:], in: nil, contentWorld: .page
        )
        transport.routes["/api/notifications/changes"] = jsonResult([
            "protocol_version": 1, "generation": "g1", "revision": 5, "reset": false,
            "items": [
                ["id": itemD, "revision": 5, "op": "upsert", "alert": true],
                ["id": itemB, "revision": 5, "op": "upsert", "alert": true],
            ],
        ])
        transport.routes["/api/notifications/\(itemD)"] = jsonResult([
            "protocol_version": 1, "generation": "g1", "revision": 5,
            "item": noticeRow(itemD, revision: 5, title: "rendered"),
        ])
        transport.routes["/api/notifications/\(itemB)"] = jsonResult([
            "protocol_version": 1, "generation": "g1", "revision": 5,
            "item": noticeRow(itemB, revision: 5, title: "other"),
        ])
        await loop.step(sleep: false)
        #expect(sink.attempts.count == 2)
        #expect(sink.attempts.last?.id == noticeID(itemB))
        #expect(loop.engine.memory[itemD]?.settled == true)
        #expect(loop.engine.memory[itemD]?.outstanding == false)

        // 3. After Back (getter returns null), live arrival for C alerts normally.
        _ = try await webView.callAsyncJavaScript(
            "window.__testVisible = null;",
            arguments: [:], in: nil, contentWorld: .page
        )
        transport.routes["/api/notifications/changes"] = jsonResult([
            "protocol_version": 1, "generation": "g1", "revision": 6, "reset": false,
            "items": [["id": itemC, "revision": 6, "op": "upsert", "alert": true]],
        ])
        transport.routes["/api/notifications/\(itemC)"] = jsonResult([
            "protocol_version": 1, "generation": "g1", "revision": 6,
            "item": noticeRow(itemC, revision: 6, title: "after-back"),
        ])
        await loop.step(sleep: false)
        #expect(sink.attempts.count == 3)
        #expect(sink.attempts.last?.id == noticeID(itemC))

        // 4. Delayed selection echoed after host publish is consumed once on fast-start readback.
        _ = try await webView.callAsyncJavaScript(
            "window.__testDelaySelection = true;",
            arguments: [:], in: nil, contentWorld: .page
        )
        loop.openItem(itemA)
        #expect(opened == ["/app/notifications/\(itemA)"])
        #expect(loop.engine.pendingOpen?.id == itemA)
        var consumed = false
        for _ in 0..<40 {
            if loop.engine.pendingOpen == nil && loop.engine.host.intent == nil {
                consumed = true
                break
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(consumed)
        #expect(opened == ["/app/notifications/\(itemA)"])

        // 5. Covering the journal prevents suppression even when the getter still returns the id.
        let itemE = String(repeating: "e", count: 32)
        _ = try await webView.callAsyncJavaScript(
            "window.__testVisible = '\(itemE)';",
            arguments: [:], in: nil, contentWorld: .page
        )
        app.noteNoticeView(open: true, visible: false, covered: true)
        transport.routes["/api/notifications/changes"] = jsonResult([
            "protocol_version": 1, "generation": "g1", "revision": 7, "reset": false,
            "items": [["id": itemE, "revision": 7, "op": "upsert", "alert": true]],
        ])
        transport.routes["/api/notifications/\(itemE)"] = jsonResult([
            "protocol_version": 1, "generation": "g1", "revision": 7,
            "item": noticeRow(itemE, revision: 7, title: "covered"),
        ])
        await loop.step(sleep: false)
        #expect(sink.attempts.count == 4)
        #expect(sink.attempts.last?.id == noticeID(itemE))
    }

    @Test func unpreparedAndLateRepliesStoreNothing() async {
        let harness = NoticeHarness()
        harness.loop.engine.pairing = pairingA
        var bare = URLRequest(url: URL(string: "http://127.0.0.1:9/api/notifications")!)
        bare.httpMethod = "GET"
        let stamp = harness.loop.engine.beginRequest()
        let list = jsonResult([
            "protocol_version": 1, "generation": "g1", "revision": 2,
            "items": [noticeRow(itemA, revision: 1)],
        ])
        await harness.loop.ingest(request: bare, result: list, kind: .list, ticket: stamp.ticket, epoch: stamp.epoch)
        #expect(harness.loop.engine.history.isEmpty)
        #expect(harness.sink.attempts.isEmpty)

        let prepared = NoticeRequestBuilder.get(base: "http://127.0.0.1:9", path: "/api/notifications")
        #expect(prepared != nil)
        #expect(NoticeRequestBuilder.isPrepared(prepared!))
        let late = harness.loop.engine.beginRequest()
        _ = harness.loop.engine.beginRequest()
        await harness.loop.ingest(request: prepared!, result: list, kind: .list, ticket: late.ticket, epoch: late.epoch)
        #expect(harness.loop.engine.history.isEmpty)
        let current = harness.loop.engine.beginRequest()
        _ = harness.loop.engine.replacePairing(pairingB)
        await harness.loop.ingest(request: prepared!, result: list, kind: .list, ticket: current.ticket, epoch: current.epoch)
        #expect(harness.loop.engine.history.isEmpty)
    }

    @Test func reservedPortAndDirectRelayAreRecorded() async {
        #expect(tunnelIdentityBase(localPort: nil) == nil)
        #expect(tunnelIdentityBase(localPort: 0) == nil)
        #expect(tunnelIdentityBase(localPort: 5015) == nil)
        #expect(tunnelIdentityBase(localPort: 9) == "http://127.0.0.1:9")
        let reserved = NoticeHarness()
        reserved.port = 5015
        reserved.serveList([noticeRow(itemA, revision: 1)])
        await reserved.loop.step(sleep: false)
        #expect(reserved.transport.calls.isEmpty)
        let relay = NoticeHarness()
        relay.carrier = .relay
        relay.serveList([noticeRow(itemA, revision: 1)])
        await relay.loop.step(sleep: false)
        #expect(relay.loop.engine.carrier == .relay)
        relay.carrier = .direct
        await relay.loop.step(sleep: false)
        #expect(relay.loop.engine.carrier == .direct)
    }

    @Test func hostConsumesOnlyTheMatchingTap() {
        let host = NoticeHostState(visible: true, intent: itemA, id: itemB)
        let script = NoticeHostScript.assignment(host)
        #expect(script?.contains("window.__solstoneNoticeHost") == true)
        #expect(script?.contains("solstone:notice-host") == true)
        #expect(NoticeHostScript.assignment(NoticeHostState(visible: true, intent: "nope", id: nil)) == nil)
        var engine = NoticeEngine()
        engine.host = host
        engine.host.visible = false
        let hidden = engine.consumeSelection(intent: itemA, id: itemB)
        #expect(!hidden)
        #expect(engine.host.intent == itemA)
        engine.host.visible = true
        let wrongIntent = engine.consumeSelection(intent: itemB, id: itemB)
        #expect(!wrongIntent)
        #expect(engine.host.intent == itemA)
        let matched = engine.consumeSelection(intent: itemA, id: itemB)
        #expect(matched)
        #expect(engine.host.intent == nil)
        let again = engine.consumeSelection(intent: itemA, id: itemB)
        #expect(!again)
    }

    @Test func assignedDelegateRoutesNoticesAndLeavesOtherIdentifiersQuiet() throws {
        let delegate = UserNotificationCenterDelegate()
        let update = UpdateNotificationIdentifier.make(version: "1.3.9")
        let notice = noticeID(itemA)
        let retiredIdentifier = "app.solstone.observer.settings-test"
        #expect(delegate.presentationOptions(for: update) == [.list])
        #expect(delegate.presentationOptions(for: notice) == [.banner, .list])
        #expect(delegate.presentationOptions(for: notice, authorization: .provisional) == [.list])
        #expect(delegate.presentationOptions(for: retiredIdentifier) == [])
        #expect(delegate.presentationOptions(for: retiredIdentifier, authorization: .provisional) == [])
        let other = try #require(UNAuthorizationStatus(rawValue: 4))
        #expect(delegate.presentationOptions(for: retiredIdentifier, authorization: other) == [])
        #expect(delegate.presentationOptions(for: "req-1") == [])
        #expect(delegate.presentationOptions(for: "req-1", authorization: .provisional) == [])
        #expect(!NoticeIdentifier.isOwn(retiredIdentifier))
        #expect(!NoticeIdentifier.isNotice(retiredIdentifier))
        #expect(delegate.clickRoute(for: retiredIdentifier) == .ignored)
        #expect(delegate.clickRoute(for: update) == .updates)
        #expect(delegate.clickRoute(for: notice) == .notice(NoticeIdentifier.Click(
            scope: NoticeIdentifier.scope(for: pairingA), generation: "g1", id: itemA
        )))
        #expect(delegate.clickRoute(for: "req-1") == .ignored)
        #expect(delegate.clickRoute(for: NoticeIdentifier.prefix + "alphafinger." + itemA) == .ignored)
        let loopSource = try source("NoticeLoop.swift")
        #expect(!loopSource.contains("requestAuthorization"))
        #expect(!loopSource.contains("var requests"))
        #expect(!loopSource.contains("localTestPath"))
        #expect(!loopSource.contains("/api/notifications/test"))
        #expect(!loopSource.contains("/api/push/test"))
        let engineSource = try source("NoticeEngine.swift")
        #expect(!engineSource.contains("NoticeSettingsOrder"))
        #expect(!engineSource.contains("noticeID(on:"))
        let app = try source("SolstoneCaptureApp.swift")
        #expect(app.contains("UNUserNotificationCenter.current().delegate = delegate"))
        #expect(app.contains("state.startNoticeLoop()"))
        let state = try source("AppState.swift")
        #expect(state.contains("window.__solstoneVisibleNoticeId()"))
        #expect(state.contains("contentWorld: .page"))
        #expect(state.contains("NoticeSelectionReadback.run("))
        #expect(state.contains("Task.sleep(for: duration)"))
        let readback = try #require(state.range(of: "private func readNoticeSelection"))
        let following = try #require(state.range(of: "internal func wireNoticeLoop"))
        let read = state[readback.lowerBound..<following.lowerBound]
        #expect(read.contains("window.__solstoneNoticeSelection"))
        #expect(read.contains("NoticeSelectionReadback.run"))
        #expect(read.contains("engine.covered != true"))
        #expect(read.contains("engine.screenLocked != true"))
        #expect(read.contains("noticeHostGeneration == generation"))
        #expect(read.contains("ObjectIdentifier"))
        #expect(!read.contains("Timer"))
        #expect(!read.contains("URLRequest"))
        #expect(state.contains("noteNoticeNavigationFailed()"))
        #expect(state.contains("state.path = self.noticeWebView?.url?.path"))
        let window = try source("JournalWindow.swift")
        #expect(window.contains("noteNoticeNavigationFailed()"))
        let stop = try #require(state.range(of: "func stopTunnelLifecycleOwner()"))
        let next = try #require(state.range(of: "private func startTunnelLifecycleObservation()"))
        #expect(state[stop.lowerBound..<next.lowerBound].contains("stopNoticeLoop()"))
        let settings = try source("SettingsView.swift")
        let history = try #require(settings.range(of: "noticeHistorySection"))
        let authorization = try #require(settings.range(of: "notificationAuthorizationDetails"))
        #expect(history.lowerBound < authorization.lowerBound)
        #expect(!settings.contains("ForEach(door.history)"))
        #expect(!settings.contains("func noticeTitle"))
        let observer = try #require(settings.range(of: "var observerTab"))
        let service = try #require(settings.range(of: "// MARK: - Service Tab"))
        let observerTab = settings[observer.lowerBound..<service.lowerBound]
        let general = try #require(observerTab.range(of: "macos_settings_general()"))
        let notifications = try #require(observerTab.range(of: "macos_settings_notifications()"))
        #expect(general.lowerBound < notifications.lowerBound)
        let retired = [
            "macos_settings_alertsfornewnotes",
            "macos_settings_alertsareoffhistorystayshere",
            "macos_settings_macosisblockingalertshistorystayshere",
            "macos_settings_wantsolstonesnotestoshowup",
            "macos_settings_connectajournaltoopenhistory",
            "macos_settings_thisjournaldoesnthavehistoryyet",
        ]
        for symbol in retired {
            #expect(!observerTab.contains(symbol))
        }
        #expect(observerTab.contains("NoticeCopy.mirroring"))
        #expect(observerTab.contains("openURL(url)"))
        #expect(observerTab.contains("door.connected, door.preferenceOn"))
        let deniedBranch = try #require(observerTab.range(of: "else if status == .denied"))
        let authorizedBranch = try #require(observerTab[deniedBranch.upperBound...].range(of: "else if status == .authorized"))
        let deniedSection = observerTab[deniedBranch.lowerBound..<authorizedBranch.lowerBound]
        #expect(deniedSection.contains("NoticeCopy.denied"))
        #expect(deniedSection.contains("NoticeCopy.deniedAction"))
        #expect(deniedSection.contains(".accessibilityIdentifier(AXID.Settings.Observer.notificationDeniedState)"))
        #expect(deniedSection.contains(".accessibilityValue(String(status == .denied))"))
        #expect(settings.components(separatedBy: "AXID.Settings.Observer.notificationDeniedState").count - 1 == 1)
        #expect(!state.contains("func noticeTitle"))
        #expect(!state.contains("func openNotice(_ id:"))
        #expect(state.contains("func openNotice(_ click:"))
        #expect(state.contains("NoticeRequestBuilder.localTestPath"))
        #expect(state.contains("NoticeRequestBuilder.localTestBody"))
        #expect(!state.contains("/api/push/test"))
        #expect(!state.contains("settings-test"))
        #expect(!state.contains("NoticeTestIdentifier"))
        let presenter = try source("NoticePresenter.swift")
        #expect(presenter.contains("title.isEmpty ? NoticeCopy.history : title"))
    }

    @Test func localTestAcceptsOnlyARecordedOne() throws {
        let id = String(repeating: "a", count: 32)
        let success = #"{"v":1,"id":"\#(id)","requested":true,"extra":1}"#
        #expect(NoticeRequestBuilder.acceptedLocalTestID(noticeHTTP(200, success)) == id)
        let spaced = #"{"requested": true, "v": 1, "id": "\#(id)"}"#
        #expect(NoticeRequestBuilder.acceptedLocalTestID(noticeHTTP(200, spaced)) == id)
        let rejected = [
            #"{"v":1.0,"id":"\#(id)","requested":true}"#,
            #"{"v":true,"id":"\#(id)","requested":true}"#,
            #"{"v":"1","id":"\#(id)","requested":true}"#,
            #"{"v":1,"id":"\#(id)","requested":1}"#,
            #"{"v":1,"id":"\#(id)","requested":false}"#,
            #"{"v":1,"id":"\#(String(repeating: "A", count: 32))","requested":true}"#,
            #"{"v":1,"id":"abc","requested":true}"#,
            #"{"v":2,"id":"\#(id)","requested":true}"#,
            "[]",
            "",
        ]
        for body in rejected {
            #expect(NoticeRequestBuilder.acceptedLocalTestID(noticeHTTP(200, body)) == nil)
        }
        #expect(NoticeRequestBuilder.acceptedLocalTestID(noticeHTTP(404, success)) == nil)
        #expect(NoticeRequestBuilder.acceptedLocalTestID(noticeHTTP(403, #"{"reason_code":"forbidden"}"#)) == nil)
        #expect(NoticeRequestBuilder.acceptedLocalTestID(NoticeHTTPResult(status: 0, body: Data(), failed: true)) == nil)
        let request = try #require(NoticeRequestBuilder.post(
            base: "http://127.0.0.1:9",
            path: NoticeRequestBuilder.localTestPath,
            body: NoticeRequestBuilder.localTestBody
        ))
        #expect(request.httpMethod == "POST")
        #expect(request.httpBody == NoticeRequestBuilder.localTestBody)
        #expect(request.url?.path == NoticeRequestBuilder.localTestPath)
        #expect(NoticeRequestBuilder.isPrepared(request))
        #expect(NoticeRequestBuilder.post(base: nil, path: NoticeRequestBuilder.localTestPath, body: NoticeRequestBuilder.localTestBody) == nil)
        #expect(NoticeRequestBuilder.post(base: "http://10.0.0.8:9", path: NoticeRequestBuilder.localTestPath, body: NoticeRequestBuilder.localTestBody) == nil)
        #expect(NoticeRequestBuilder.localTestPath != "/api/push/test")
    }

    @Test func emptyBannerTitleUsesTheHistoryCatalogString() async {
        let sink = NoticeSink()
        let posted = await sink.presenter().post(pairing: pairingA, generation: "g1", id: itemA, title: "")
        #expect(posted)
        #expect(sink.attempts.first?.title == NoticeCopy.history)
        #expect(NoticeCopy.history == MacStrings.macos_settings_history())
        #expect(NoticeCopy.history != NoticeCopy.historyTitle)
        #expect(NoticeCopy.history != NoticeCopy.openHistory)
    }

    @Test func presenterRemovesOnlyItsOwnIdentifier() {
        let sink = NoticeSink()
        let presenter = sink.presenter()
        let update = UpdateNotificationIdentifier.make(version: "1.0.0")
        sink.pending = [update, noticeID(itemA), noticeID(itemB)]
        sink.delivered = sink.pending
        presenter.remove(pairing: pairingA, generation: "g1", ids: [itemA])
        #expect(sink.pending == [update, noticeID(itemB)])
        #expect(sink.delivered == [update, noticeID(itemB)])
    }

    @Test func visibilityPublishesWithoutATap() async {
        let harness = NoticeHarness()
        harness.store.set(true, pairing: pairingA)
        harness.serveList([noticeRow(itemA, revision: 1)])
        await harness.loop.step(sleep: false)
        #expect(!harness.loop.engine.host.visible)
        #expect(harness.loop.engine.host.intent == nil)
        #expect(harness.loop.engine.host.id == nil)
        harness.view = NoticeViewState(open: true, visible: true, covered: false)
        harness.serveChanges([], revision: 3)
        let published = harness.published
        await harness.loop.step(sleep: false)
        #expect(harness.loop.engine.host.visible)
        #expect(harness.loop.engine.host.intent == nil)
        #expect(harness.loop.engine.host.id == nil)
        #expect(harness.published == published + 1)
        let intent = harness.loop.engine.host.intent
        harness.loop.openItem(itemA)
        #expect(harness.loop.engine.host.intent != nil)
        #expect(harness.loop.engine.host.intent != intent)
        #expect(harness.loop.engine.host.id == itemA)
        #expect(harness.loop.engine.host.visible)
        #expect(harness.loop.engine.pendingOpen?.id == itemA)
        harness.view = NoticeViewState()
        await harness.loop.step(sleep: false)
        #expect(!harness.loop.engine.host.visible)
        #expect(harness.loop.engine.host.id == itemA)
        #expect(harness.loop.engine.pendingOpen?.id == itemA)
        let kept = harness.loop.engine.host.intent
        let hidden = harness.loop.engine.consumeSelection(intent: kept, id: itemA)
        #expect(!hidden)
        #expect(harness.loop.engine.host.intent == kept)
        harness.view = NoticeViewState(open: true, visible: true, covered: false, path: "/app/notifications/\(itemA)")
        await harness.loop.step(sleep: false)
        #expect(harness.loop.engine.host.visible)
        let consumed = harness.loop.engine.consumeSelection(intent: kept, id: itemA)
        #expect(consumed)
        #expect(harness.loop.engine.host.intent == nil)
        #expect(harness.loop.engine.host.id == nil)
        #expect(harness.loop.engine.pendingOpen == nil)
    }

    @Test func pairedClickRejectsRePairAndRestore() async throws {
        let harness = NoticeHarness()
        harness.serveList([
            noticeRow(itemA, revision: 1),
            noticeRow(itemB, revision: 2),
        ], generation: "g1")
        await harness.loop.step(sleep: false)
        let current = try #require(NoticeIdentifier.parse(noticeID(itemA)))
        #expect(current.generation == "g1")
        #expect(current.scope == NoticeIdentifier.scope(for: pairingA))
        #expect(current.scope != NoticeIdentifier.scope(for: "alphafinger"))
        #expect(NoticeIdentifier.parse(NoticeIdentifier.prefix + "alphafinger." + itemA) == nil)
        harness.loop.openClicked(current)
        #expect(harness.opened == ["/app/notifications/\(itemA)"])
        let intent = try #require(harness.loop.engine.host.intent)
        #expect(harness.loop.engine.host.id == itemA)
        #expect(harness.loop.engine.pendingOpen?.id == itemA)
        harness.loop.engine.windowOpen = true
        harness.loop.engine.windowVisible = true
        harness.loop.engine.syncVisibility()
        let consumed = harness.loop.engine.consumeSelection(intent: intent, id: itemA)
        #expect(consumed)
        #expect(harness.loop.engine.host.intent == nil)
        #expect(harness.loop.engine.pendingOpen == nil)
        let other = try #require(NoticeIdentifier.parse(noticeID(itemB, pairing: pairingB)))
        harness.loop.openClicked(other)
        #expect(harness.opened.count == 1)
        #expect(harness.loop.engine.host.id == nil)

        harness.pairing = pairingB
        await harness.loop.step(sleep: false)
        harness.loop.openClicked(current)
        #expect(harness.opened.count == 1)
        #expect(harness.loop.engine.pendingOpen == nil)

        harness.pairing = pairingA
        harness.serveList([noticeRow(itemA, revision: 1)], generation: "g1")
        await harness.loop.step(sleep: false)
        harness.serveChanges([], revision: 4, generation: "g2", reset: true)
        await harness.loop.step(sleep: false)
        harness.loop.openClicked(current)
        #expect(harness.opened.count == 1)
        harness.serveList([noticeRow(itemA, revision: 1)], revision: 4, generation: "g2")
        await harness.loop.step(sleep: false)
        harness.loop.openClicked(current)
        #expect(harness.opened.count == 1)
        let restored = try #require(NoticeIdentifier.parse(noticeID(itemA, generation: "g2")))
        harness.loop.openClicked(restored)
        #expect(harness.opened.count == 2)
        #expect(harness.opened.last == "/app/notifications/\(itemA)")
    }

    @Test func restartReconcilesDeliveredNotices() async {
        let harness = NoticeHarness()
        harness.store.set(true, pairing: pairingA)
        let readID = String(repeating: "c", count: 32)
        let current = noticeID(itemA)
        let read = noticeID(readID)
        let restored = noticeID(itemB, generation: "g0")
        let other = noticeID(itemB, pairing: pairingB)
        let legacy = NoticeIdentifier.prefix + "alphafinger." + itemA
        let update = UpdateNotificationIdentifier.make(version: "1.0.0")
        harness.sink.pending = [current, read, restored, other, legacy, update]
        harness.sink.delivered = harness.sink.pending
        harness.serveList([
            noticeRow(itemA, revision: 1),
            noticeRow(readID, revision: 2, read: true),
            noticeRow(itemB, revision: 3),
        ], generation: "g1")
        await harness.loop.step(sleep: false)
        #expect(harness.sink.delivered.contains(current))
        #expect(harness.sink.pending.contains(current))
        #expect(!harness.sink.delivered.contains(read))
        #expect(!harness.sink.pending.contains(read))
        #expect(!harness.sink.delivered.contains(restored))
        #expect(!harness.sink.delivered.contains(other))
        #expect(!harness.sink.delivered.contains(legacy))
        #expect(harness.sink.delivered.contains(update))
        #expect(harness.sink.pending.contains(update))
        #expect(harness.loop.engine.memory[itemA]?.outstanding == true)
        #expect(harness.loop.engine.memory[readID]?.outstanding != true)
        #expect(!harness.transport.calls.contains("/api/notifications/\(itemA)"))
        #expect(!harness.transport.calls.contains("/api/notifications/\(itemB)"))
        #expect(!harness.transport.calls.contains("/api/notifications/\(readID)"))
    }

    @Test func restartKeepsAnOlderUnreadNoticeAndAReadDuringReconciliation() async {
        let harness = deliveredRestart(detailDocument(
            itemB, documentRevision: 9, itemRevision: 2, alert: true, title: "older"
        ))
        let currentA = noticeID(itemA)
        let olderB = noticeID(itemB)
        await harness.loop.step(sleep: false)
        #expect(harness.loop.engine.cursor == 4)
        #expect(harness.loop.engine.history == [itemA])
        #expect(harness.loop.engine.backoff == false)
        #expect(harness.sink.attempts.isEmpty)
        #expect(harness.sink.pending.contains(currentA))
        #expect(harness.sink.delivered.contains(currentA))
        #expect(harness.sink.pending.contains(olderB))
        #expect(harness.sink.delivered.contains(olderB))
        #expect(harness.loop.engine.memory[itemA]?.outstanding == true)
        #expect(harness.loop.engine.memory[itemA]?.revision == 1)
        #expect(harness.loop.engine.memory[itemB]?.outstanding == true)
        #expect(harness.loop.engine.memory[itemB]?.revision == 2)
        #expect(harness.transport.calls.contains("/api/notifications/\(itemB)"))
        #expect(!harness.transport.calls.contains("/api/notifications/changes"))

        harness.serveChanges([["id": itemA, "revision": 5, "op": "cancel"]], revision: 6)
        await harness.loop.step(sleep: false)
        #expect(harness.loop.engine.cursor == 6)
        #expect(!harness.sink.pending.contains(currentA))
        #expect(!harness.sink.delivered.contains(currentA))
        #expect(harness.loop.engine.memory[itemA]?.outstanding != true)
        #expect(harness.sink.pending.contains(olderB))
        #expect(harness.sink.delivered.contains(olderB))
        #expect(harness.loop.engine.memory[itemB]?.outstanding == true)
        #expect(harness.loop.engine.memory[itemB]?.revision == 2)
        #expect(harness.sink.attempts.isEmpty)
        #expect(harness.transport.urls.contains(where: { $0.contains("generation=g1") && $0.contains("since=4") }))
        #expect(!harness.transport.urls.contains(where: { $0.contains("since=9") }))
    }

    @Test func restartDetailConfirmsRemovalAndAFailureLeavesIt() async {
        let missing = deliveredRestart(NoticeHTTPResult(status: 404, body: Data(), failed: false))
        await missing.loop.step(sleep: false)
        #expect(missing.loop.engine.cursor == 4)
        #expect(missing.loop.engine.backoff == false)
        #expect(missing.sink.attempts.isEmpty)
        #expect(!missing.sink.pending.contains(noticeID(itemB)))
        #expect(!missing.sink.delivered.contains(noticeID(itemB)))
        #expect(missing.loop.engine.memory[itemB]?.outstanding != true)
        #expect(missing.sink.pending.contains(noticeID(itemA)))
        missing.serveChanges([["id": itemA, "revision": 5, "op": "cancel"]], revision: 6)
        await missing.loop.step(sleep: false)
        #expect(missing.loop.engine.cursor == 6)
        #expect(missing.transport.urls.contains(where: { $0.contains("since=4") }))

        let gone = deliveredRestart(NoticeHTTPResult(status: 410, body: Data(), failed: false))
        await gone.loop.step(sleep: false)
        #expect(gone.loop.engine.cursor == 4)
        #expect(gone.sink.attempts.isEmpty)
        #expect(!gone.sink.delivered.contains(noticeID(itemB)))
        #expect(gone.loop.engine.backoff == false)

        let withdrawn = deliveredRestart(detailDocument(
            itemB, documentRevision: 9, itemRevision: 2, state: "withdrawn"
        ))
        await withdrawn.loop.step(sleep: false)
        #expect(withdrawn.loop.engine.cursor == 4)
        #expect(withdrawn.sink.attempts.isEmpty)
        #expect(!withdrawn.sink.delivered.contains(noticeID(itemB)))
        #expect(withdrawn.loop.engine.memory[itemB]?.outstanding != true)
        #expect(withdrawn.loop.engine.memory[itemB]?.revision == 2)

        let failed = deliveredRestart(NoticeHTTPResult(status: 500, body: Data(), failed: false))
        await failed.loop.step(sleep: false)
        #expect(failed.loop.engine.cursor == 4)
        #expect(failed.loop.engine.backoff == false)
        #expect(failed.sink.attempts.isEmpty)
        #expect(failed.sink.pending.contains(noticeID(itemB)))
        #expect(failed.sink.delivered.contains(noticeID(itemB)))
        #expect(failed.loop.engine.memory[itemB]?.outstanding == true)
        failed.serveChanges([["id": itemA, "revision": 5, "op": "cancel"]], revision: 6)
        await failed.loop.step(sleep: false)
        #expect(failed.loop.engine.cursor == 6)
        #expect(failed.sink.delivered.contains(noticeID(itemB)))
        #expect(failed.sink.pending.contains(noticeID(itemB)))
        #expect(failed.sink.attempts.isEmpty)
        #expect(failed.transport.urls.contains(where: { $0.contains("since=4") }))

        let down = deliveredRestart(NoticeHTTPResult(status: 0, body: Data(), failed: true))
        await down.loop.step(sleep: false)
        #expect(down.loop.engine.cursor == 4)
        #expect(down.loop.engine.backoff == false)
        #expect(down.sink.attempts.isEmpty)
        #expect(down.sink.delivered.contains(noticeID(itemB)))
        #expect(down.sink.pending.contains(noticeID(itemB)))

        let moved = deliveredRestart(detailDocument(
            itemB, documentRevision: 9, itemRevision: 2, alert: true
        ))
        moved.transport.onRequest = { path in
            if path == "/api/notifications/\(itemB)" {
                moved.loop.engine.generation = "g9"
            }
        }
        await moved.loop.step(sleep: false)
        #expect(moved.loop.engine.cursor == 4)
        #expect(moved.sink.attempts.isEmpty)
        #expect(moved.sink.pending.contains(noticeID(itemB)))
        #expect(moved.sink.delivered.contains(noticeID(itemB)))
        #expect(moved.loop.engine.memory[itemB]?.outstanding == true)
        #expect(moved.loop.engine.memory[itemB]?.revision == nil)
    }

    @Test func pairedOfflineStartAndDropTransitionToOfflineAndRecoverWithoutBlankFlicker() async {
        // 1. Start paired with no tunnel port -> transitions to .offline immediately (not .unknown).
        let startOffline = NoticeHarness()
        startOffline.port = nil
        await startOffline.loop.step(sleep: false)
        #expect(startOffline.loop.engine.support == .offline)
        #expect(startOffline.loop.door(connected: true).historyBody == NoticeCopy.offline)
        #expect(startOffline.loop.door(connected: true).showsRetry)
        #expect(!startOffline.loop.door(connected: true).historyOpenEnabled)
        #expect(startOffline.transport.calls.isEmpty)

        // Tunnel comes up -> probes automatically and reaches .ready.
        startOffline.port = 9
        startOffline.serveList([noticeRow(itemA, revision: 1)], revision: 1)
        await startOffline.loop.step(sleep: false)
        #expect(startOffline.loop.engine.support == .ready)
        #expect(startOffline.loop.door(connected: true).historyOpenEnabled)

        // 2. Tunnel drops after .ready (port == nil) -> transitions back to .offline, then recovers.
        startOffline.port = nil
        await startOffline.loop.step(sleep: false)
        #expect(startOffline.loop.engine.support == .offline)
        #expect(startOffline.loop.door(connected: true).historyBody == NoticeCopy.offline)
        #expect(!startOffline.loop.door(connected: true).historyOpenEnabled)
        startOffline.port = 9
        await startOffline.loop.step(sleep: false)
        #expect(startOffline.loop.engine.support == .ready)

        // 3. Transport failure after .ready -> transitions to .offline, releaseBackoff keeps .offline (no blank .unknown), then recovers.
        startOffline.store.set(true, pairing: pairingA)
        startOffline.serveChanges([["id": itemA, "revision": 2, "op": "upsert", "alert": true]], revision: 2)
        startOffline.serveDetail(itemA, revision: 2, title: "held")
        await startOffline.loop.step(sleep: false)
        #expect(startOffline.sink.delivered == [noticeID(itemA)])

        startOffline.transport.routes["/api/notifications/changes"] = NoticeHTTPResult(status: 0, body: Data(), failed: true)
        await startOffline.loop.step(sleep: false)
        #expect(startOffline.loop.engine.support == .offline)
        #expect(startOffline.loop.engine.backoff)
        #expect(startOffline.sink.delivered == [noticeID(itemA)])

        var waited: [Duration] = []
        startOffline.loop.wait = { waited.append($0) }
        await startOffline.loop.step(sleep: true)
        #expect(waited == [.seconds(5)])
        #expect(!startOffline.loop.engine.backoff)
        #expect(startOffline.loop.engine.support == .offline)
        #expect(startOffline.loop.engine.wantsProbe)

        startOffline.serveList([noticeRow(itemA, revision: 2)], revision: 2)
        await startOffline.loop.step(sleep: false)
        #expect(startOffline.loop.engine.support == .ready)
        #expect(startOffline.sink.delivered == [noticeID(itemA)])
    }

    @Test func readyProbeClassifiesTransientAndAuthFailuresWithoutWedgingAPIOnly() async {
        // Transient 500 on ready.json -> offline + backoff, recovers when ready.json returns 200.
        let transient = NoticeHarness()
        transient.serveList([noticeRow(itemA, revision: 1)], revision: 1)
        transient.transport.routes["/app/notifications/ready.json"] = NoticeHTTPResult(status: 500, body: Data(), failed: false)
        await transient.loop.step(sleep: false)
        #expect(transient.loop.engine.support == .offline)
        #expect(transient.loop.engine.backoff)
        transient.loop.wait = { _ in }
        await transient.loop.step(sleep: true)
        transient.transport.routes["/app/notifications/ready.json"] = jsonResult(["protocol_version": 1])
        await transient.loop.step(sleep: false)
        #expect(transient.loop.engine.support == .ready)

        // Network failure on ready.json -> offline + backoff, never apiOnly.
        let failed = NoticeHarness()
        failed.serveList([noticeRow(itemA, revision: 1)], revision: 1)
        failed.transport.routes["/app/notifications/ready.json"] = NoticeHTTPResult(status: 0, body: Data(), failed: true)
        await failed.loop.step(sleep: false)
        #expect(failed.loop.engine.support == .offline)
        #expect(failed.loop.engine.backoff)

        // 401/423 on ready.json -> locked (not apiOnly).
        for status in [401, 423] {
            let locked = NoticeHarness()
            locked.serveList([noticeRow(itemA, revision: 1)], revision: 1)
            locked.transport.routes["/app/notifications/ready.json"] = NoticeHTTPResult(status: status, body: Data(), failed: false)
            await locked.loop.step(sleep: false)
            #expect(locked.loop.engine.support == .locked)
            #expect(locked.loop.door(connected: true).historyBody == NoticeCopy.journalLocked)
        }

        // 403 on ready.json -> journalDenied (not apiOnly).
        let denied = NoticeHarness()
        denied.serveList([noticeRow(itemA, revision: 1)], revision: 1)
        denied.transport.routes["/app/notifications/ready.json"] = NoticeHTTPResult(status: 403, body: Data(), failed: false)
        await denied.loop.step(sleep: false)
        #expect(denied.loop.engine.support == .journalDenied)
        #expect(denied.loop.door(connected: true).historyBody == NoticeCopy.notReady)
    }

    @Test func unpairResetsPreferenceAndClearsDeliveredBeforeLaterRePair() async {
        let harness = NoticeHarness()
        harness.store.set(true, pairing: pairingA)
        harness.serveList([noticeRow(itemA, revision: 1)], revision: 1)
        await harness.loop.step(sleep: false)
        // Include a pre-restart/untracked delivered banner from pairing A plus an update notification.
        let update = UpdateNotificationIdentifier.make(version: "1.9.0")
        let tracked = noticeID(itemA, pairing: pairingA)
        let untracked = noticeID(itemB, pairing: pairingA)
        harness.sink.pending = [update, tracked, untracked]
        harness.sink.delivered = [update, tracked, untracked]
        #expect(harness.loop.door(connected: true).preferenceOn)

        // Unpair: A -> unpaired (empty/nil).
        harness.pairing = ""
        await harness.loop.step(sleep: false)
        #expect(harness.loop.engine.pairing.isEmpty)
        #expect(!harness.loop.engine.preference)
        #expect(!harness.loop.door(connected: false).connected)
        #expect(!harness.loop.door(connected: false).preferenceOn)
        #expect(harness.sink.pending == [update])
        #expect(harness.sink.delivered == [update])

        // Re-pair to B after unpair: A -> nil -> B keeps zero A alerts and starts with B's default preference (false).
        harness.pairing = pairingB
        harness.serveList([noticeRow(itemA, revision: 1)], revision: 1)
        await harness.loop.step(sleep: false)
        #expect(harness.loop.engine.pairing == pairingB)
        #expect(!harness.loop.engine.preference)
        #expect(harness.sink.delivered == [update])
    }

    @Test func optOutDuringVisibleSampleAndPairingSwitchDuringProbeFailClosed() async {
        // 1. User opts out while visibleNoticeID() is awaited -> no alert posted.
        let optOut = NoticeHarness()
        optOut.store.set(true, pairing: pairingA)
        optOut.serveList([noticeRow(itemA, revision: 1)], revision: 1)
        await optOut.loop.step(sleep: false)
        optOut.view = NoticeViewState(open: true, visible: true, covered: false)
        optOut.loop.visibleNoticeID = {
            optOut.loop.setPreference(false, pairing: pairingA)
            return nil
        }
        optOut.serveChanges([["id": itemB, "revision": 2, "op": "upsert", "alert": true]], revision: 2)
        optOut.serveDetail(itemB, revision: 2, title: "late opt out")
        await optOut.loop.step(sleep: false)
        #expect(optOut.sink.attempts.isEmpty)
        #expect(optOut.sink.delivered.isEmpty)

        // 2. Pairing switches while probe is awaiting ready.json -> stale snapshot/drop ignored.
        let switching = NoticeHarness()
        let deliveredB = noticeID(itemB, pairing: pairingB)
        switching.sink.delivered = [deliveredB]
        switching.sink.pending = [deliveredB]
        switching.serveList([noticeRow(itemA, revision: 1)], revision: 1)
        switching.transport.onRequest = { path in
            if path == "/app/notifications/ready.json" {
                switching.pairing = pairingB
            }
        }
        await switching.loop.step(sleep: false)
        #expect(switching.loop.engine.support == .unknown)
        #expect(switching.sink.delivered == [deliveredB])
    }

    @Test func journalWindowForegroundChecksMiniaturizeHideActiveAndCover() {
        // Positive case: visible, not miniaturized, key/sheet parent, app active, not hidden, not covered.
        #expect(JournalWebView.isWindowForegroundState(
            hasWindow: true, windowVisible: true, miniaturized: false,
            isKeyOrSheetParent: true, appActive: true, appHidden: false, covered: false
        ))
        // Every single negative condition independently returns false.
        #expect(!JournalWebView.isWindowForegroundState(
            hasWindow: false, windowVisible: true, miniaturized: false,
            isKeyOrSheetParent: true, appActive: true, appHidden: false, covered: false
        ))
        #expect(!JournalWebView.isWindowForegroundState(
            hasWindow: true, windowVisible: false, miniaturized: false,
            isKeyOrSheetParent: true, appActive: true, appHidden: false, covered: false
        ))
        #expect(!JournalWebView.isWindowForegroundState(
            hasWindow: true, windowVisible: true, miniaturized: true,
            isKeyOrSheetParent: true, appActive: true, appHidden: false, covered: false
        ))
        #expect(!JournalWebView.isWindowForegroundState(
            hasWindow: true, windowVisible: true, miniaturized: false,
            isKeyOrSheetParent: false, appActive: true, appHidden: false, covered: false
        ))
        #expect(!JournalWebView.isWindowForegroundState(
            hasWindow: true, windowVisible: true, miniaturized: false,
            isKeyOrSheetParent: true, appActive: false, appHidden: false, covered: false
        ))
        #expect(!JournalWebView.isWindowForegroundState(
            hasWindow: true, windowVisible: true, miniaturized: false,
            isKeyOrSheetParent: true, appActive: true, appHidden: true, covered: false
        ))
        #expect(!JournalWebView.isWindowForegroundState(
            hasWindow: true, windowVisible: true, miniaturized: false,
            isKeyOrSheetParent: true, appActive: true, appHidden: false, covered: true
        ))

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer {
            window.orderOut(nil)
            window.close()
        }
        #expect(!JournalWebView.isWindowForeground(window: nil, appActive: true, appHidden: false, covered: false))
        #expect(!JournalWebView.isWindowForeground(window: window, appActive: true, appHidden: false, covered: true))
        #expect(!JournalWebView.isWindowForeground(window: window, appActive: false, appHidden: false, covered: false))
        #expect(!JournalWebView.isWindowForeground(window: window, appActive: true, appHidden: true, covered: false))
        #expect(!JournalWebView.isWindowForeground(window: window, appActive: true, appHidden: false, covered: false))
    }

    @Test func userScriptUpdatesOnConsumeAndNeverReplaysOnSameOriginReload() async throws {
        let store = InMemoryNoticePreferenceStore()
        let sink = NoticeSink()
        let transport = ScriptedNoticeTransport()
        let app = AppState.forSnapshot()
        let loop = NoticeLoop(preferences: store, presenter: sink.presenter(), transport: transport)
        app.noticeLoop = loop
        app.wireNoticeLoop(loop)
        loop.pairing = { pairingA }
        loop.port = { 9 }
        loop.authorization = { .authorized }
        loop.open = { _ in }
        transport.routes["/api/notifications"] = jsonResult([
            "protocol_version": 1, "generation": "g1", "revision": 2,
            "items": [noticeRow(itemA, revision: 1)],
        ])
        transport.routes["/app/notifications/ready.json"] = jsonResult(["protocol_version": 1])
        await loop.step(sleep: false)

        let config = JournalWebView.makeConfiguration(dataStore: .nonPersistent())
        let sentinel = WKUserScript(
            source: "window.__sentinelHost = true;",
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true,
            in: .page
        )
        config.userContentController.addUserScript(sentinel)
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 480, height: 360), configuration: config)
        let window = NSWindow(
            contentRect: webView.frame,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = webView
        defer {
            app.detachNoticeWebView(webView)
            app.noteNoticeWindowClosed()
            window.contentView = nil
            window.orderOut(nil)
            window.close()
        }
        app.attachNoticeWebView(webView)
        app.noteNoticeView(open: true, visible: true, covered: false)

        // Start a pending tap and sync the document-start script (matching loadAfterCapabilityCookie).
        loop.openItem(itemA)
        let tapIntent = try #require(loop.engine.host.intent)
        app.syncNoticeUserScript(on: webView)
        #expect(config.userContentController.userScripts.count == 2)
        #expect(config.userContentController.userScripts.contains { $0.source == sentinel.source })

        // First page load receives the pending tap at document start and publishes a matching selection.
        let baseURL = URL(string: "http://127.0.0.1:9/app/notifications/\(itemA)")!
        let page = """
        <!doctype html><html><body><script>
        window.__bootHost = window.__solstoneNoticeHost || null;
        if (window.__bootHost && window.__bootHost.intent && window.__bootHost.id) {
          window.__solstoneNoticeSelection = { v: 1, intent: window.__bootHost.intent, id: window.__bootHost.id };
        }
        </script></body></html>
        """
        webView.loadHTMLString(page, baseURL: baseURL)
        for _ in 0..<40 {
            let boot = try? await webView.callAsyncJavaScript(
                "return window.__bootHost ? window.__bootHost.intent : null;",
                arguments: [:], in: nil, contentWorld: .page
            ) as? String
            if boot == tapIntent { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        app.publishNoticeHost()
        for _ in 0..<40 where loop.engine.host.intent != nil {
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(loop.engine.host.intent == nil)
        #expect(loop.engine.pendingOpen == nil)
        // Sentinel user script preserved and notice script replaced (never accumulated).
        #expect(config.userContentController.userScripts.count == 2)
        #expect(config.userContentController.userScripts.contains { $0.source == sentinel.source })

        // Subsequent same-origin navigation/reload must NOT replay the consumed tap at document start.
        let reloadPage = """
        <!doctype html><html><body><script>
        window.__reloadedHost = window.__solstoneNoticeHost || null;
        window.__reloadReady = true;
        </script></body></html>
        """
        webView.loadHTMLString(reloadPage, baseURL: URL(string: "http://127.0.0.1:9/app/notifications/")!)
        for _ in 0..<40 {
            let ready = try? await webView.callAsyncJavaScript(
                "return window.__reloadReady === true;",
                arguments: [:], in: nil, contentWorld: .page
            ) as? Bool
            if ready == true { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        let replayedIntent = try await webView.callAsyncJavaScript(
            "return window.__reloadedHost ? window.__reloadedHost.intent : 'missing';",
            arguments: [:], in: nil, contentWorld: .page
        )
        let sentinelPresent = try await webView.callAsyncJavaScript(
            "return window.__sentinelHost === true;",
            arguments: [:], in: nil, contentWorld: .page
        ) as? Bool
        #expect(replayedIntent == nil || replayedIntent is NSNull)
        #expect(sentinelPresent == true)
    }

    @Test func parkedChangesIgnoresStalePairingAndSkipsHoldSleep() async {
        let harness = NoticeHarness()
        harness.store.set(true, pairing: pairingA)
        harness.serveList([noticeRow(itemA, revision: 1)], revision: 1)
        await harness.loop.step(sleep: false)
        harness.serveChanges([
            ["id": itemA, "revision": 5, "op": "upsert", "alert": true],
        ], revision: 5)
        harness.serveDetail(itemA, revision: 5, title: "stale")
        var slept: [Duration] = []
        harness.loop.wait = { slept.append($0) }
        harness.transport.onRequest = { path in
            if path == "/api/notifications/changes" {
                harness.pairing = pairingB
            }
        }
        await harness.loop.step(sleep: true)
        #expect(slept.isEmpty)
        #expect(harness.loop.engine.cursor == 1)
        #expect(harness.sink.attempts.isEmpty)

        // Next step immediately switches to pairingB with zero hold delay.
        harness.transport.onRequest = nil
        harness.serveList([noticeRow(itemB, revision: 2)], revision: 2)
        await harness.loop.step(sleep: false)
        #expect(harness.loop.engine.pairing == pairingB)
        #expect(harness.loop.engine.support == .ready)
    }

    @Test func stalePairingNoticeDoorFailsClosedAndOpenListRequiresMatchingPairing() throws {
        let app = AppState.forSnapshot(
            notificationStatus: .authorized,
            initialTunnelPairing: pairing()
        )
        let currentKey = try #require(app.noticePairingKey())
        let store = InMemoryNoticePreferenceStore()
        store.set(true, pairing: "stale:pairing")
        let sink = NoticeSink()
        let loop = NoticeLoop(preferences: store, presenter: sink.presenter(), transport: ScriptedNoticeTransport())
        loop.engine.pairing = "stale:pairing"
        loop.engine.generation = "g1"
        loop.engine.support = .ready
        loop.engine.preference = true
        loop.engine.history = [itemA]
        loop.pairing = { currentKey }
        var opened: [String] = []
        loop.open = { opened.append($0.path) }
        app.noticeLoop = loop

        // Door fails closed for unprobed currentKey instead of leaking stale pairing's .ready / preferenceOn.
        let staleDoor = app.noticeDoor
        #expect(staleDoor.connected)
        #expect(staleDoor.support == .unknown)
        #expect(staleDoor.history.isEmpty)
        #expect(!staleDoor.historyOpenEnabled)
        #expect(!staleDoor.preferenceOn)
        #expect(!app.noticeAlertsOn)

        // openNoticeHistory refuses while engine.pairing != currentKey.
        app.openNoticeHistory()
        #expect(opened.isEmpty)

        // Toggling preference before first step updates observable preferenceRevision and matches door.
        let beforeRev = loop.preferenceRevision
        app.setNoticeAlerts(true)
        #expect(loop.preferenceRevision == beforeRev + 1)
        #expect(app.noticeAlertsOn)
        #expect(app.noticeDoor.preferenceOn)
        #expect(app.noticeDoor.support == .unknown)
    }

    @Test func liveDashboardLockCoverBlocksDoorOpenAndTestEvenWhenEngineCoverStale() throws {
        let lock = DashboardDeviceLock(
            enabled: true,
            save: { _ in },
            capability: { (true, false) },
            verify: { _, _ in false }
        )
        #expect(lock.covered)
        let app = AppState.forSnapshot(
            notificationStatus: .authorized,
            initialTunnelPairing: pairing(),
            dashboardLock: lock
        )
        let currentKey = try #require(app.noticePairingKey())
        let store = InMemoryNoticePreferenceStore()
        store.set(true, pairing: currentKey)
        let sink = NoticeSink()
        let loop = NoticeLoop(preferences: store, presenter: sink.presenter(), transport: ScriptedNoticeTransport())
        app.noticeLoop = loop
        app.wireNoticeLoop(loop)
        loop.engine.pairing = currentKey
        loop.engine.generation = "g1"
        loop.engine.support = .ready
        loop.engine.preference = true
        loop.engine.covered = false
        app.noticeTestControlEnabled = true
        var opened: [String] = []
        loop.open = { opened.append($0.path) }

        // Live dashboardLock.covered blocks door, openList, deliverPending, and test control
        // even while engine.covered is still false from an earlier pass.
        #expect(app.noticeDoor.covered)
        #expect(!app.noticeDoor.historyOpenEnabled)
        #expect(!app.noticeTestControlVisible)
        loop.openList()
        #expect(opened.isEmpty)
        loop.openItem(itemA)
        #expect(opened.isEmpty)
        #expect(loop.engine.pendingOpen?.id == itemA)
    }

    @Test func routeOrPairingChangedCancelsSuspendedStepAndIdleLoopParks() async throws {
        // 1. A cancelled task resuming from authorization() does not bump ticket or clobber a newer task,
        //    and a cancelled task resuming from backoff wait does not release the newer task's backoff.
        let harness = NoticeHarness()
        harness.pairing = pairingA
        harness.serveList([noticeRow(itemA, revision: 1)], revision: 1)

        var authGates: [CheckedContinuation<NoticePermission, Never>] = []
        var waitGates: [CheckedContinuation<Void, Never>] = []
        var authCalls = 0
        harness.loop.authorization = {
            authCalls += 1
            if authCalls == 1 {
                return await withCheckedContinuation { continuation in
                    authGates.append(continuation)
                }
            }
            return .authorized
        }

        harness.loop.start()
        defer {
            for gate in authGates { gate.resume(returning: .authorized) }
            authGates.removeAll()
            for gate in waitGates { gate.resume() }
            waitGates.removeAll()
            harness.loop.stop()
        }
        for _ in 0..<40 where authGates.isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(authGates.count == 1)

        // Fire routeOrPairingChanged() while Task 1 is parked inside authorization().
        // Task 2 runs immediately and reaches .ready with apiOnly -> parks idle.
        // Install a non-sleeping wait recorder before entering .apiOnly so any 1 Hz fallback fails immediately.
        var idleWaits: [Duration] = []
        harness.loop.wait = { duration in
            idleWaits.append(duration)
            await Task.yield()
        }
        harness.transport.routes["/app/notifications/ready.json"] = NoticeHTTPResult(status: 404, body: Data(), failed: false)
        harness.loop.routeOrPairingChanged()
        for _ in 0..<40 where harness.loop.engine.support != .apiOnly {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(harness.loop.engine.support == .apiOnly)
        let ticketAfterTask2 = harness.loop.engine.ticket

        // Now release cancelled Task 1 from authorization() and confirm it exits without bumping ticket.
        authGates.removeFirst().resume(returning: .authorized)
        try? await Task.sleep(for: .milliseconds(40))
        #expect(harness.loop.engine.ticket == ticketAfterTask2)
        #expect(harness.loop.engine.support == .apiOnly)

        // Idle loop stays parked on .apiOnly with zero wait() calls or extra auth polls until retry() wakes it.
        let callsWhileParked = authCalls
        for _ in 0..<10 {
            await Task.yield()
        }
        try? await Task.sleep(for: .milliseconds(40))
        #expect(idleWaits.isEmpty)
        #expect(authCalls == callsWhileParked)

        // retry() wakes the parked loop immediately and reaches .ready once ready.json is 200.
        harness.transport.routes["/app/notifications/ready.json"] = jsonResult(["protocol_version": 1])
        harness.loop.engine.backoff = true
        harness.loop.wait = { _ in
            await withCheckedContinuation { continuation in
                waitGates.append(continuation)
            }
        }
        // Respawn into backoff wait, then wake via routeOrPairingChanged() and release cancelled backoff wait.
        harness.loop.routeOrPairingChanged()
        for _ in 0..<40 where waitGates.isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(waitGates.count == 1)
        harness.loop.engine.backoff = true
        harness.loop.routeOrPairingChanged()
        for _ in 0..<40 where waitGates.count < 2 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        // Releasing cancelled Task 1's backoff wait must NOT clear engine.backoff!
        waitGates.removeFirst().resume()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(harness.loop.engine.backoff)

        // retry() clears backoff, wakes cleanly, and a fast-empty /changes response paces at 1s rather than spinning.
        var paced: [Duration] = []
        harness.loop.wait = { duration in
            paced.append(duration)
            try? await Task.sleep(for: .milliseconds(10))
        }
        harness.serveChanges([], revision: 1)
        harness.loop.retry()
        for gate in waitGates { gate.resume() }
        waitGates.removeAll()
        for _ in 0..<40 where paced.isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(harness.loop.engine.support == .ready)
        #expect(paced.first == .seconds(1))
        harness.loop.stop()

        // 2. A -> B pairing switch filters out B's scope from ownIdentifiers removal.
        let switchHarness = NoticeHarness()
        switchHarness.store.set(true, pairing: pairingA)
        switchHarness.store.set(true, pairing: pairingB)
        switchHarness.serveList([noticeRow(itemA, revision: 1, alert: true)], revision: 1)
        await switchHarness.loop.step(sleep: false)
        let oldAlert = noticeID(itemA, pairing: pairingA)
        let newAlert = noticeID(itemB, pairing: pairingB)
        switchHarness.sink.pending = [oldAlert, newAlert]
        switchHarness.sink.delivered = [oldAlert, newAlert]
        switchHarness.pairing = pairingB
        switchHarness.serveList([noticeRow(itemB, revision: 1, alert: true)], revision: 1)
        await switchHarness.loop.step(sleep: false)
        #expect(!switchHarness.sink.delivered.contains(oldAlert))
        #expect(switchHarness.sink.delivered.contains(newAlert))
    }

    @Test func selfInflictedCancellationAndStaleWebViewTeardownPreserveLiveState() throws {
        // Self-inflicted cancellation is distinguished from genuine navigation failure.
        let cancelled = NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)
        let timedOut = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)
        #expect(JournalWindowPolicy.isSelfInflictedCancellation(cancelled))
        #expect(!JournalWindowPolicy.isSelfInflictedCancellation(timedOut))
        let windowSource = try source("JournalWindow.swift")
        #expect(windowSource.contains("if !JournalWindowPolicy.isSelfInflictedCancellation(error)"))

        // Detaching a superseded WKWebView after a replacement mounted leaves the replacement open.
        let app = AppState.forSnapshot()
        let sink = NoticeSink()
        let loop = NoticeLoop(preferences: InMemoryNoticePreferenceStore(), presenter: sink.presenter(), transport: ScriptedNoticeTransport())
        app.noticeLoop = loop
        let first = WKWebView(frame: .zero, configuration: JournalWebView.makeConfiguration(dataStore: .nonPersistent()))
        let second = WKWebView(frame: .zero, configuration: JournalWebView.makeConfiguration(dataStore: .nonPersistent()))
        app.attachNoticeWebView(first)
        app.noteNoticeView(open: true, visible: true, covered: false)
        app.attachNoticeWebView(second)
        app.detachNoticeWebView(first)
        #expect(app.noticeLoop?.engine.windowOpen == true)
        #expect(app.noticeLoop?.engine.windowVisible == true)
        app.detachNoticeWebView(second)
        #expect(app.noticeLoop?.engine.windowOpen == false)
    }

    @Test func livePermissionRevocationDuringChangesStopsPostAndEmptyGenerationRejected() async {
        // 1. Permission revoked to .denied during /changes stops posting even if authorized at step entry.
        let harness = NoticeHarness()
        harness.store.set(true, pairing: pairingA)
        harness.serveList([noticeRow(itemA, revision: 1)], revision: 1)
        await harness.loop.step(sleep: false)
        harness.serveChanges([["id": itemB, "revision": 2, "op": "upsert", "alert": true]], revision: 2)
        harness.serveDetail(itemB, revision: 2, title: "revoked mid wait")
        harness.transport.onRequest = { path in
            if path == "/api/notifications/changes" {
                harness.loop.authorization = { .denied }
            }
        }
        await harness.loop.step(sleep: false)
        #expect(harness.sink.attempts.isEmpty)
        #expect(harness.loop.engine.permission == .denied)

        // 2. Empty generation string is rejected as .unsupported (never .ready).
        let emptyGen = NoticeHarness()
        emptyGen.serveList([noticeRow(itemA, revision: 1)], revision: 1, generation: "")
        await emptyGen.loop.step(sleep: false)
        #expect(emptyGen.loop.engine.support == .unsupported)
        #expect(emptyGen.loop.engine.generation == nil)
    }

    @Test func changesAndDetailRequireNonEmptyGeneration() async {
        // 1. /changes missing or empty generation never applies cancellation or advances cursor.
        for badBody in [
            jsonResult([
                "protocol_version": 1,
                "revision": 5,
                "reset": false,
                "items": [["id": itemA, "revision": 5, "op": "cancel"]],
            ]),
            jsonResult([
                "protocol_version": 1,
                "generation": "",
                "revision": 5,
                "reset": false,
                "items": [["id": itemA, "revision": 5, "op": "cancel"]],
            ]),
        ] {
            let harness = NoticeHarness()
            harness.store.set(true, pairing: pairingA)
            harness.sink.pending = [noticeID(itemA)]
            harness.sink.delivered = [noticeID(itemA)]
            harness.serveList([noticeRow(itemA, revision: 1, alert: true)], revision: 1)
            await harness.loop.step(sleep: false)
            #expect(harness.loop.engine.memory[itemA]?.outstanding == true)
            #expect(harness.sink.delivered == [noticeID(itemA)])

            harness.transport.routes["/api/notifications/changes"] = badBody
            await harness.loop.step(sleep: false)
            #expect(harness.loop.engine.support == .unsupported)
            #expect(harness.loop.engine.cursor == 1)
            #expect(harness.loop.engine.memory[itemA]?.outstanding == true)
            #expect(harness.sink.delivered == [noticeID(itemA)])
        }

        // 2. Detail missing or empty generation retries (holds cursor and does not post).
        for badDetail in [
            jsonResult([
                "protocol_version": 1,
                "revision": 2,
                "item": noticeRow(itemB, revision: 2, title: "missing gen"),
            ]),
            jsonResult([
                "protocol_version": 1,
                "generation": "",
                "revision": 2,
                "item": noticeRow(itemB, revision: 2, title: "empty gen"),
            ]),
        ] {
            let harness = NoticeHarness()
            harness.store.set(true, pairing: pairingA)
            harness.serveList([noticeRow(itemA, revision: 1)], revision: 1)
            await harness.loop.step(sleep: false)
            harness.serveChanges([["id": itemB, "revision": 2, "op": "upsert", "alert": true]], revision: 2)
            harness.transport.routes["/api/notifications/\(itemB)"] = badDetail
            var slept: [Duration] = []
            harness.loop.wait = { slept.append($0) }
            await harness.loop.step(sleep: true)
            #expect(harness.sink.attempts.isEmpty)
            #expect(harness.loop.engine.cursor == 1)
            #expect(slept == [.seconds(5)])

            harness.serveDetail(itemB, revision: 2, title: "valid gen")
            await harness.loop.step(sleep: false)
            #expect(harness.sink.attempts.count == 1)
            #expect(harness.sink.attempts.last?.id == noticeID(itemB))
            #expect(harness.loop.engine.cursor == 2)
        }
    }

    @Test func failedNavigationReleasesRouteWithoutImmediateRedeliveryLoop() async throws {
        let app = AppState.forSnapshot(
            notificationStatus: .authorized,
            initialTunnelPairing: pairing()
        )
        let currentKey = try #require(app.noticePairingKey())
        let sink = NoticeSink()
        let loop = NoticeLoop(preferences: InMemoryNoticePreferenceStore(), presenter: sink.presenter(), transport: ScriptedNoticeTransport())
        loop.pairing = { currentKey }
        loop.engine.pairing = currentKey
        loop.engine.generation = "g1"
        loop.engine.support = .ready
        var opened: [String] = []
        loop.open = { opened.append($0.path) }
        app.noticeLoop = loop

        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: JournalWebView.makeConfiguration(dataStore: .nonPersistent()))
        app.attachNoticeWebView(webView)
        app.noteNoticeView(open: true, visible: true, covered: false)

        // Tap opens itemA once.
        loop.openItem(itemA)
        #expect(opened == ["/app/notifications/\(itemA)"])
        #expect(loop.engine.pendingOpen?.id == itemA)
        #expect(loop.engine.pendingOpen?.routed == true)

        // Failure callback releases route, then error-state SwiftUI updateNSView and visibility refreshes run -> no loop.
        app.noteNoticeNavigationFailed()
        JournalWebView.syncNoticeView(
            appState: app, webView: webView, covered: false, sessionState: .error, appActive: true, appHidden: false
        )
        app.noteNoticeView(open: true, visible: true, covered: false)
        _ = app.refreshNoticeWindowVisibility(deliverPending: false)
        // Even uncovering while still in .error does not auto-reopen.
        app.noteNoticeView(open: true, visible: false, covered: true, deliverPending: false)
        JournalWebView.syncNoticeView(
            appState: app, webView: webView, covered: false, sessionState: .error, appActive: true, appHidden: false
        )
        app.noteNoticeView(open: true, visible: true, covered: false, deliverPending: false)
        #expect(opened == ["/app/notifications/\(itemA)"])
        #expect(loop.engine.pendingOpen?.id == itemA)
        #expect(loop.engine.pendingOpen?.routed == false)

        // A later intentional retry delivers the held tap once.
        #expect(loop.deliverPending())
        #expect(opened == ["/app/notifications/\(itemA)", "/app/notifications/\(itemA)"])
        #expect(loop.engine.pendingOpen?.routed == true)

        // A tap held behind dashboard lock still delivers when uncovered in a non-error state.
        app.noteNoticeView(open: true, visible: false, covered: true)
        loop.openItem(itemB)
        #expect(opened.count == 2)
        app.noteNoticeView(open: true, visible: true, covered: false)
        #expect(opened == ["/app/notifications/\(itemA)", "/app/notifications/\(itemA)", "/app/notifications/\(itemB)"])

        // Failure callbacks, updateNSView, and Retry wiring stay intact in JournalWindow.swift.
        let windowSource = try source("JournalWindow.swift")
        let failMatches = windowSource.components(separatedBy: "refreshNoticeWindowVisibility(deliverPending: false)").count - 1
        #expect(failMatches == 2)
        #expect(windowSource.contains("Self.syncNoticeView(appState: AppState.shared, webView: webView, covered: hidden, sessionState: session.state)"))
        #expect(windowSource.contains("if AppState.shared?.noticeLoop?.deliverPending() != true"))
    }

    @Test func snapshotGenerationChangeResetsStaleCursorAndMemory() async {
        let harness = NoticeHarness()
        harness.store.set(true, pairing: pairingA)
        harness.sink.pending = [noticeID(itemA, generation: "g1")]
        harness.sink.delivered = [noticeID(itemA, generation: "g1")]
        harness.serveList([noticeRow(itemA, revision: 50, alert: true, read: true)], revision: 50, generation: "g1")
        await harness.loop.step(sleep: false)
        #expect(harness.loop.engine.generation == "g1")
        #expect(harness.loop.engine.cursor == 50)
        #expect(harness.loop.engine.memory[itemA]?.sawRead == true)

        // Simulate offline transport failure (retains g1, cursor 50, memory) then journal restore to g2 at lower revision 2.
        harness.transport.routes["/api/notifications/changes"] = NoticeHTTPResult(status: 0, body: Data(), failed: true)
        await harness.loop.step(sleep: false)
        #expect(harness.loop.engine.support == .offline)
        #expect(harness.loop.engine.cursor == 50)
        harness.loop.engine.releaseBackoff()

        let oldAlert = noticeID(itemA, generation: "g1")
        harness.sink.pending = [oldAlert]
        harness.sink.delivered = [oldAlert]
        harness.serveList([noticeRow(itemB, revision: 2, alert: true)], revision: 2, generation: "g2")
        await harness.loop.step(sleep: false)
        #expect(harness.loop.engine.support == .ready)
        #expect(harness.loop.engine.generation == "g2")
        #expect(harness.loop.engine.cursor == 2)
        #expect(harness.loop.engine.memory[itemA] == nil)
        #expect(!harness.sink.delivered.contains(oldAlert))

        // A live arrival on g2 at revision 3 (below old g1 cursor 50) still posts and advances cursor to 3.
        harness.serveChanges([["id": itemA, "revision": 3, "op": "upsert", "alert": true]], revision: 3, generation: "g2")
        harness.transport.routes["/api/notifications/\(itemA)"] = jsonResult([
            "protocol_version": 1,
            "generation": "g2",
            "revision": 3,
            "item": noticeRow(itemA, revision: 3, title: "restored gen"),
        ])
        await harness.loop.step(sleep: false)
        #expect(harness.loop.engine.cursor == 3)
        #expect(harness.sink.attempts.last?.id == noticeID(itemA, generation: "g2"))
    }

    @Test func cancelledOwnIdentifiersSweepStillClearsOldPairingAndFiresCallbacks() async {
        let store = InMemoryNoticePreferenceStore()
        store.set(true, pairing: pairingA)
        store.set(true, pairing: pairingB)
        let transport = ScriptedNoticeTransport()
        let oldUntracked = noticeID(itemA, pairing: pairingA)
        let newAlert = noticeID(itemB, pairing: pairingB)
        var removedRaw: [String] = []
        var ownGates: [CheckedContinuation<[String], Never>] = []
        var suspendOwn = false
        let presenter = NoticePresenter(
            add: { _, _, _ in true },
            removePending: { removedRaw.append(contentsOf: $0) },
            removeDelivered: { _ in },
            ownIdentifiers: {
                if suspendOwn {
                    return await withCheckedContinuation { continuation in
                        ownGates.append(continuation)
                    }
                }
                return []
            }
        )
        let loop = NoticeLoop(preferences: store, presenter: presenter, transport: transport)
        var activePairing: String? = pairingA
        loop.pairing = { activePairing }
        loop.port = { 9 }
        loop.authorization = { .authorized }
        var pairingChangedCount = 0
        var hostPublishCount = 0
        loop.onPairingChanged = { pairingChangedCount += 1 }
        loop.hostPublisher = { hostPublishCount += 1 }

        transport.routes["/api/notifications"] = jsonResult([
            "protocol_version": 1, "generation": "g1", "revision": 1,
            "items": [noticeRow(itemA, revision: 1)],
        ])
        transport.routes["/app/notifications/ready.json"] = jsonResult(["protocol_version": 1])
        await loop.step(sleep: false)
        #expect(loop.engine.pairing == pairingA)
        let callbacksBefore = pairingChangedCount
        let publishesBefore = hostPublishCount

        // Switch pairing A -> B while ownIdentifiers() suspends, then cancel the loop task via routeOrPairingChanged().
        suspendOwn = true
        activePairing = pairingB
        transport.routes["/app/notifications/ready.json"] = NoticeHTTPResult(status: 404, body: Data(), failed: false)
        loop.start()
        defer {
            for gate in ownGates { gate.resume(returning: []) }
            ownGates.removeAll()
            loop.stop()
        }
        for _ in 0..<40 where ownGates.isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(ownGates.count == 1)
        // Callbacks already fired synchronously right after replacePairing before ownIdentifiers() resolved.
        #expect(pairingChangedCount == callbacksBefore + 1)
        #expect(hostPublishCount > publishesBefore)
        #expect(loop.engine.pairing == pairingB)

        // Cancel the first task while its ownIdentifiers() XPC call is still suspended.
        suspendOwn = false
        loop.routeOrPairingChanged()
        for _ in 0..<40 where loop.engine.support != .apiOnly {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(loop.engine.support == .apiOnly)

        // Release the suspended ownIdentifiers() sweep and verify A's untracked alert is removed while B's stays.
        ownGates.removeFirst().resume(returning: [oldUntracked, newAlert])
        for _ in 0..<40 where !removedRaw.contains(oldUntracked) {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(removedRaw.contains(oldUntracked))
        #expect(!removedRaw.contains(newAlert))
    }

    @Test func staleReadSnapshotDoesNotPoisonSawRead() async {
        var engine = NoticeEngine()
        engine.pairing = pairingA
        engine.generation = "g1"
        engine.support = .ready
        engine.preference = true
        engine.permission = .authorized
        engine.memory[itemA] = NoticeMemory(revision: 5, settled: false, outstanding: false, sawRead: false)

        // Stale snapshot row (revision 3 < stored 5) with read: true is rejected by decide and must not set sawRead.
        let staleRow = NoticeRow(id: itemA, revision: 3, state: "event", read: true, alert: false, title: "stale title")
        let staleIntent = engine.planSnapshot(staleRow, envelope: 3)
        #expect(staleIntent.effect == .ignore)
        #expect(!staleIntent.accept)
        #expect(!staleIntent.remember)
        _ = engine.commit(staleIntent, posted: false)
        #expect(engine.memory[itemA]?.sawRead == false)
        #expect(engine.memory[itemA]?.revision == 5)
        #expect(engine.titles[itemA] == nil)

        // A later newer live unread arrival (revision 6) must still plan as .local (not suppressed as explicit_unread).
        let liveRow = NoticeRow(id: itemA, revision: 6, state: "event", read: false, alert: true, title: "fresh")
        let liveIntent = engine.planLive(id: itemA, revision: 6, alert: true, detail: liveRow)
        #expect(liveIntent.effect == .local)
    }

    @Test func staleChangesBatchCannotCancelReplacementScope() async {
        // 1. Pairing switches mid-detail fetch in [upsert(itemA), cancel(itemB)]:
        //    detail returns .retry, and the following cancel must not clear or mutate pairingB's itemB.
        let switched = NoticeHarness()
        switched.store.set(true, pairing: pairingA)
        switched.store.set(true, pairing: pairingB)
        switched.serveList([noticeRow(itemA, revision: 1)], revision: 1, generation: "g1")
        await switched.loop.step(sleep: false)
        switched.serveChanges([
            ["id": itemA, "revision": 2, "op": "upsert", "alert": true],
            ["id": itemB, "revision": 3, "op": "cancel"],
        ], revision: 3, generation: "g1")
        switched.serveDetail(itemA, revision: 2, title: "stale")
        let alertB = noticeID(itemB, pairing: pairingB, generation: "g1")
        switched.transport.onRequest = { path in
            if path == "/api/notifications/\(itemA)" {
                switched.pairing = pairingB
                _ = switched.loop.engine.replacePairing(pairingB)
                switched.loop.engine.generation = "g1"
                switched.loop.engine.support = .ready
                switched.loop.engine.preference = true
                switched.loop.engine.memory[itemB] = NoticeMemory(revision: 1, settled: false, outstanding: true)
                switched.loop.engine.lastEffect = .local
                switched.sink.pending = [alertB]
                switched.sink.delivered = [alertB]
            }
        }
        await switched.loop.step(sleep: false)
        #expect(switched.loop.engine.pairing == pairingB)
        #expect(switched.loop.engine.memory[itemB]?.outstanding == true)
        #expect(switched.loop.engine.memory[itemB]?.settled == false)
        #expect(switched.loop.engine.memory[itemB]?.revision == 1)
        #expect(switched.loop.engine.lastEffect == .local)
        #expect(switched.sink.delivered == [alertB])

        // 2. Generation switches mid-detail fetch in [upsert(itemA), cancel(itemB)]:
        //    the following cancel from g1 must not clear or mutate g2's itemB.
        let rotated = NoticeHarness()
        rotated.store.set(true, pairing: pairingA)
        rotated.serveList([noticeRow(itemA, revision: 1)], revision: 1, generation: "g1")
        await rotated.loop.step(sleep: false)
        rotated.serveChanges([
            ["id": itemA, "revision": 2, "op": "upsert", "alert": true],
            ["id": itemB, "revision": 3, "op": "cancel"],
        ], revision: 3, generation: "g1")
        rotated.serveDetail(itemA, revision: 2, title: "stale")
        let alertG2 = noticeID(itemB, pairing: pairingA, generation: "g2")
        rotated.transport.onRequest = { path in
            if path == "/api/notifications/\(itemA)" {
                rotated.loop.engine.generation = "g2"
                rotated.loop.engine.memory = [itemB: NoticeMemory(revision: 1, settled: false, outstanding: true)]
                rotated.loop.engine.lastEffect = .local
                rotated.sink.pending = [alertG2]
                rotated.sink.delivered = [alertG2]
            }
        }
        await rotated.loop.step(sleep: false)
        #expect(rotated.loop.engine.generation == "g2")
        #expect(rotated.loop.engine.memory[itemB]?.outstanding == true)
        #expect(rotated.loop.engine.memory[itemB]?.settled == false)
        #expect(rotated.loop.engine.memory[itemB]?.revision == 1)
        #expect(rotated.loop.engine.lastEffect == .local)
        #expect(rotated.sink.delivered == [alertG2])
    }

    @Test func noOpNoticeViewUpdateDoesNotNotifyObservationAndPreservesPendingTap() throws {
        let app = AppState.forSnapshot(
            notificationStatus: .authorized,
            initialTunnelPairing: pairing()
        )
        let currentKey = try #require(app.noticePairingKey())
        let sink = NoticeSink()
        let loop = NoticeLoop(preferences: InMemoryNoticePreferenceStore(), presenter: sink.presenter(), transport: ScriptedNoticeTransport())
        loop.pairing = { currentKey }
        loop.engine.pairing = currentKey
        loop.engine.generation = "g1"
        loop.engine.support = .ready
        var opened: [String] = []
        loop.open = { opened.append($0.path) }
        app.noticeLoop = loop

        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: JournalWebView.makeConfiguration(dataStore: .nonPersistent()))
        app.attachNoticeWebView(webView)

        func observeUpdate(_ body: () -> Void) -> Bool {
            let notified = OSAllocatedUnfairLock(initialState: false)
            withObservationTracking {
                _ = app.noticeLoop
                _ = app.noticeView
                _ = loop.engine
            } onChange: {
                notified.withLock { $0 = true }
            }
            body()
            return notified.withLock { $0 }
        }

        // 1. Simulated SwiftUI tracked updateNSView loop settles within 2 passes instead of spinning forever.
        var passes = 0
        var invalidated = true
        while invalidated && passes < 10 {
            passes += 1
            invalidated = observeUpdate {
                JournalWebView.syncNoticeView(
                    appState: app,
                    webView: webView,
                    covered: false,
                    sessionState: .loaded,
                    appActive: true,
                    appHidden: false
                )
            }
        }
        #expect(passes <= 2)
        #expect(!invalidated)

        // 2. Direct real transition notifies once; identical repeat notifies zero times and does not republish.
        let becameForeground = observeUpdate {
            _ = app.noteNoticeView(open: true, visible: true, covered: false)
        }
        #expect(becameForeground)
        #expect(loop.engine.windowOpen)
        #expect(loop.engine.windowVisible)
        #expect(!loop.engine.covered)

        let noOpRepeat = observeUpdate {
            let published = app.noteNoticeView(open: true, visible: true, covered: false)
            #expect(!published)
        }
        #expect(!noOpRepeat)

        // 3. Pending tap held while covered stays held across no-op covered updates, then delivers once on uncover.
        let coveredChanged = observeUpdate {
            _ = app.noteNoticeView(open: true, visible: false, covered: true)
        }
        #expect(coveredChanged)
        loop.openItem(itemA)
        #expect(opened.isEmpty)
        #expect(loop.engine.pendingOpen?.id == itemA)

        let noOpCovered = observeUpdate {
            let published = app.noteNoticeView(open: true, visible: false, covered: true)
            #expect(!published)
        }
        #expect(!noOpCovered)
        #expect(opened.isEmpty)

        let uncoveredChanged = observeUpdate {
            _ = app.noteNoticeView(open: true, visible: true, covered: false)
        }
        #expect(uncoveredChanged)
        #expect(opened == ["/app/notifications/\(itemA)"])
        #expect(loop.engine.pendingOpen?.routed == true)

        let noOpAfterUncover = observeUpdate {
            let published = app.noteNoticeView(open: true, visible: true, covered: false)
            #expect(!published)
        }
        #expect(!noOpAfterUncover)
        #expect(opened == ["/app/notifications/\(itemA)"])
    }
}

@MainActor
private func deliveredAtFeedRevision(_ revision: Int) async -> NoticeHarness {
    let harness = NoticeHarness()
    harness.store.set(true, pairing: pairingA)
    harness.sink.pending = [noticeID(itemA), noticeID(itemB)]
    harness.sink.delivered = harness.sink.pending
    harness.serveList([
        noticeRow(itemA, revision: revision),
        noticeRow(itemB, revision: revision),
    ], revision: revision)
    await harness.loop.step(sleep: false)
    return harness
}

@MainActor
private func deliveredRestart(_ detail: NoticeHTTPResult) -> NoticeHarness {
    let harness = NoticeHarness()
    harness.store.set(true, pairing: pairingA)
    harness.sink.pending = [noticeID(itemA), noticeID(itemB)]
    harness.sink.delivered = harness.sink.pending
    harness.serveList([noticeRow(itemA, revision: 1, alert: true)], revision: 4, generation: "g1")
    harness.transport.routes["/api/notifications/\(itemB)"] = detail
    return harness
}

private func detailDocument(
    _ id: String,
    documentRevision: Int,
    itemRevision: Int,
    alert: Bool = false,
    read: Bool = false,
    title: String = "note",
    state: String = "event"
) -> NoticeHTTPResult {
    jsonResult([
        "protocol_version": 1,
        "generation": "g1",
        "revision": documentRevision,
        "item": noticeRow(id, revision: itemRevision, alert: alert, read: read, title: title, state: state),
    ])
}

private func allowedPath(_ path: String) -> Bool {
    if path == "/api/notifications" || path == "/api/notifications/changes" || path == "/app/notifications/ready.json" {
        return true
    }
    return path == "/api/notifications/\(itemA)" || path == "/api/notifications/\(itemB)"
}

private func bit(_ value: String) throws -> UInt8 {
    if value == "0" { return 0 }
    if value == "1" { return 1 }
    throw NoticeVectorError.bad
}

private func code(_ value: String, effect: Bool) throws -> UInt8 {
    if effect {
        switch value {
        case "ignore": return 0
        case "reset": return 1
        case "clear": return 2
        case "inline": return 3
        case "local": return 4
        case "sealed": return 5
        default: throw NoticeVectorError.bad
        }
    }
    switch value {
    case "absent": return 0
    case "older": return 1
    case "same": return 2
    case "newer": return 3
    case "live": return 0
    case "catch_up": return 1
    case "repeat": return 2
    case "sealed": return 3
    case "none": return 0
    case "event": return 1
    case "active": return 2
    case "resolved": return 3
    case "withdrawn": return 4
    default: throw NoticeVectorError.bad
    }
}

private func fact(_ fields: [String]) throws -> NoticeFact {
    func flag(_ value: String) throws -> Bool { try bit(value) == 1 }
    let disposition: NoticeDisposition? = switch fields[5] {
    case "none": nil
    case "event": .event
    case "active": .active
    case "resolved": .resolved
    case "withdrawn": .withdrawn
    default: throw NoticeVectorError.bad
    }
    let revision: NoticeRevision = switch fields[3] {
    case "absent": .absent
    case "older": .older
    case "same": .same
    case "newer": .newer
    default: throw NoticeVectorError.bad
    }
    let arrival: NoticeArrival = switch fields[4] {
    case "live": .live
    case "catch_up": .catchUp
    case "repeat": .repeated
    case "sealed": .sealed
    default: throw NoticeVectorError.bad
    }
    return NoticeFact(
        scopeChanged: try flag(fields[1]),
        sameScope: try flag(fields[2]),
        revision: revision,
        arrival: arrival,
        disposition: disposition,
        alert: try flag(fields[6]),
        read: try flag(fields[7]),
        explicitUnread: try flag(fields[8]),
        settled: try flag(fields[9]),
        outstanding: try flag(fields[10]),
        permission: try flag(fields[11]),
        preference: try flag(fields[12]),
        foreground: try flag(fields[13])
    )
}

private enum NoticeVectorError: Error {
    case bad
}
