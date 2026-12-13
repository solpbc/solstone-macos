// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import Observation

struct NoticeHTTPResult: Equatable, Sendable {
    var status: Int
    var body: Data
    var failed: Bool
}

@MainActor
protocol NoticeTransport: AnyObject {
    func get(_ request: URLRequest) async -> NoticeHTTPResult
}

@MainActor
final class LoopbackNoticeTransport: NoticeTransport {
    func get(_ request: URLRequest) async -> NoticeHTTPResult {
        let path = request.url?.path ?? ""
        let waiting = path.hasSuffix("/changes")
        let deadline: Duration = waiting ? .seconds(14) : .seconds(12)
        let maxBytes = path == "/api/notifications" ? 256 * 1024 : 64 * 1024
        do {
            let (data, response) = try await BoundedLoopbackClient.execute(
                request: request,
                session: BoundedLoopbackClient.sharedSession,
                deadline: deadline,
                maxBytes: maxBytes
            )
            return NoticeHTTPResult(status: response.statusCode, body: data, failed: false)
        } catch {
            return NoticeHTTPResult(status: 0, body: Data(), failed: true)
        }
    }
}

struct NoticeDocument: Equatable {
    var version: Int?
    var generation: String?
    var revision: UInt64?
    var reset = false
    var rows: [NoticeRow] = []
    var changes: [NoticeChangeItem] = []
}

enum NoticeJSON {
    static func document(_ data: Data) -> NoticeDocument? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var document = NoticeDocument()
        document.version = int(object["protocol_version"])
        document.generation = object["generation"] as? String
        document.revision = uint(object["revision"])
        document.reset = bool(object["reset"]) ?? false
        if let item = object["item"] as? [String: Any], let row = row(item) {
            document.rows = [row]
        }
        if let items = object["items"] as? [[String: Any]] {
            if items.contains(where: { $0["op"] != nil }) {
                document.changes = items.compactMap(change)
            } else {
                document.rows = items.compactMap(row)
            }
        }
        return document
    }

    static func support(for result: NoticeHTTPResult) -> NoticeSupport {
        if result.failed || result.status == 0 { return .offline }
        if result.status == 401 || result.status == 423 { return .locked }
        if result.status == 403 { return .journalDenied }
        if result.status == 404 || result.status == 410 || result.status == 501 { return .unsupported }
        if !(200..<300).contains(result.status) { return .offline }
        guard let document = document(result.body), document.version == 1 else { return .unsupported }
        return .ready
    }

    static func ready(_ result: NoticeHTTPResult) -> Bool {
        guard !result.failed, result.status == 200, let document = document(result.body) else { return false }
        return document.version == 1
    }

    private static func row(_ object: [String: Any]) -> NoticeRow? {
        guard let id = object["id"] as? String, NoticeID.isItem(id) else { return nil }
        return NoticeRow(
            id: id,
            revision: uint(object["revision"]) ?? 0,
            state: (object["state"] as? String) ?? "",
            read: bool(object["read"]) ?? false,
            alert: bool(object["alert"]) ?? false,
            title: (object["title"] as? String) ?? ""
        )
    }

    private static func change(_ object: [String: Any]) -> NoticeChangeItem? {
        guard let id = object["id"] as? String, NoticeID.isItem(id) else { return nil }
        let op = (object["op"] as? String) ?? ""
        guard op == "upsert" || op == "cancel" else { return nil }
        return NoticeChangeItem(
            id: id,
            revision: uint(object["revision"]) ?? 0,
            op: op,
            alert: bool(object["alert"]) ?? false
        )
    }

    private static func int(_ value: Any?) -> Int? {
        if let number = value as? Int { return number }
        if let number = value as? NSNumber { return number.intValue }
        return nil
    }

    private static func uint(_ value: Any?) -> UInt64? {
        if let number = value as? UInt64 { return number }
        if let number = value as? Int, number >= 0 { return UInt64(number) }
        if let number = value as? NSNumber, number.int64Value >= 0 { return number.uint64Value }
        return nil
    }

    private static func bool(_ value: Any?) -> Bool? {
        if let flag = value as? Bool { return flag }
        if let number = value as? NSNumber { return number.boolValue }
        return nil
    }
}

@MainActor
@Observable
final class NoticeLoop {
    var engine = NoticeEngine()
    let preferences: any NoticePreferenceStoring
    var presenter: NoticePresenter
    var transport: any NoticeTransport
    var port: () -> Int? = { nil }
    var pairing: () -> String? = { nil }
    var carrier: () -> NoticeCarrier = { .direct }
    var view: () -> NoticeViewState = { NoticeViewState() }
    var authorization: () async -> NoticePermission = { .notDetermined }
    var open: (JournalWindowDestination) -> Void = { _ in }
    var hostPublisher: (() -> Void)?

    private var task: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private(set) var requests: [String] = []

    init(
        preferences: any NoticePreferenceStoring = UserDefaultsNoticePreferenceStore(),
        presenter: NoticePresenter? = nil,
        transport: (any NoticeTransport)? = nil
    ) {
        self.preferences = preferences
        self.presenter = presenter ?? .live()
        self.transport = transport ?? LoopbackNoticeTransport()
    }

    func start() {
        guard task == nil else { return }
        installObservers()
        task = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled {
                let waited = await self.step(sleep: true)
                if !waited {
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        for observer in observers {
            DistributedNotificationCenter.default().removeObserver(observer)
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
    }

    func setScreenLocked(_ locked: Bool) {
        engine.screenLocked = locked
        if !locked { deliverPending() }
    }

    func setPreference(_ on: Bool, pairing: String) {
        guard !pairing.isEmpty else { return }
        preferences.set(on, pairing: pairing)
        guard pairing == engine.pairing else { return }
        engine.preference = on
        let intents = engine.setPreference(on)
        for intent in intents {
            let commit = engine.commit(intent, posted: false)
            presenter.remove(pairing: engine.pairing, ids: commit.remove)
        }
    }

    func openItem(_ id: String) {
        engine.noteClick(id)
        deliverPending()
    }

    func openList() {
        guard let destination = engine.listDestination() else { return }
        open(destination)
    }

    func retry() {
        engine.retry()
    }

    func deliverPending() {
        guard let destination = engine.takePendingDestination() else { return }
        open(destination)
    }

    func door(connected: Bool) -> NoticeDoor {
        NoticeDoor(
            authorization: engine.permission,
            preferenceOn: engine.preference,
            support: engine.support,
            history: engine.history,
            connected: connected,
            screenLocked: engine.screenLocked
        )
    }

    /// One pass. `sleep` waits out backoff before releasing it. Tests pass false.
    @discardableResult
    func step(sleep: Bool) async -> Bool {
        let view = view()
        engine.windowOpen = view.open
        engine.windowVisible = view.visible
        engine.covered = view.covered
        engine.syncVisibility()
        engine.carrier = carrier()
        engine.permission = await authorization()
        if let pairing = pairing(), pairing != engine.pairing {
            let previous = engine.replacePairing(pairing)
            presenter.remove(pairing: previous.old, ids: previous.ids)
        }
        if !engine.pairing.isEmpty {
            engine.preference = preferences.isOn(pairing: engine.pairing)
        }
        if engine.backoff {
            guard sleep else { return false }
            try? await Task.sleep(for: .seconds(5))
            engine.releaseBackoff()
            return true
        }
        let base = tunnelIdentityBase(localPort: port())
        guard base != nil else { return false }
        let stamp = engine.beginRequest()
        if engine.wantsProbe {
            await probe(base: base, ticket: stamp.ticket, epoch: stamp.epoch)
            return false
        }
        if engine.wantsChanges, let generation = engine.generation, let cursor = engine.cursor {
            let held = await changes(base: base, generation: generation, since: cursor, ticket: stamp.ticket, epoch: stamp.epoch)
            // The changes call itself is the pause when the journal holds the wait.
            // A body that comes back at once, with a post or detail still outstanding,
            // must not be asked again in a tight loop.
            if held && sleep {
                try? await Task.sleep(for: .seconds(5))
            }
            return true
        }
        return false
    }

    func ingest(
        request: URLRequest,
        result: NoticeHTTPResult,
        kind: NoticeIngest,
        ticket: UInt64? = nil,
        epoch: UInt64? = nil
    ) async {
        let ticket = ticket ?? engine.ticket
        let epoch = epoch ?? engine.epoch
        guard NoticeRequestBuilder.isPrepared(request), engine.accepts(ticket: ticket, epoch: epoch) else { return }
        switch kind {
        case .list:
            await applyList(result, ticket: ticket, epoch: epoch, base: request.url?.absoluteString)
        case .changes:
            await applyChanges(result, ticket: ticket, epoch: epoch)
        }
    }

    private func probe(base: String?, ticket: UInt64, epoch: UInt64) async {
        guard let list = await fetch(base: base, path: "/api/notifications?limit=50", ticket: ticket, epoch: epoch) else { return }
        let kind = NoticeJSON.support(for: list)
        guard kind == .ready, let document = NoticeJSON.document(list.body), document.version == 1 else {
            if list.failed || kind == .offline { engine.noteTransportFailure() } else { engine.noteSnapshotFailure(kind) }
            return
        }
        guard let ready = await fetch(base: base, path: "/app/notifications/ready.json", ticket: ticket, epoch: epoch) else { return }
        guard engine.accepts(ticket: ticket, epoch: epoch) else { return }
        if !NoticeJSON.ready(ready) {
            engine.applyAPIOnly(rows: document.rows, ticket: ticket, epoch: epoch)
            return
        }
        guard let generation = document.generation, let revision = document.revision else {
            engine.noteSnapshotFailure(.unsupported)
            return
        }
        let commit = engine.applySnapshot(
            rows: document.rows, generation: generation, revision: revision, ticket: ticket, epoch: epoch
        )
        presenter.remove(pairing: engine.pairing, ids: commit.remove)
        hostPublisher?()
    }

    private func changes(base: String?, generation: String, since: UInt64, ticket: UInt64, epoch: UInt64) async -> Bool {
        let path = NoticeRequestBuilder.changesPath(generation: generation, since: since)
        guard let result = await fetch(base: base, path: path, ticket: ticket, epoch: epoch) else { return false }
        return await applyChanges(result, ticket: ticket, epoch: epoch)
    }

    private func applyList(_ result: NoticeHTTPResult, ticket: UInt64, epoch: UInt64, base: String?) async {
        guard engine.accepts(ticket: ticket, epoch: epoch) else { return }
        let kind = NoticeJSON.support(for: result)
        guard kind == .ready, let document = NoticeJSON.document(result.body), let generation = document.generation, let revision = document.revision else {
            if result.failed || kind == .offline { engine.noteTransportFailure() } else { engine.noteSnapshotFailure(kind) }
            return
        }
        let commit = engine.applySnapshot(rows: document.rows, generation: generation, revision: revision, ticket: ticket, epoch: epoch)
        presenter.remove(pairing: engine.pairing, ids: commit.remove)
    }

    @discardableResult
    private func applyChanges(_ result: NoticeHTTPResult, ticket: UInt64, epoch: UInt64) async -> Bool {
        guard engine.accepts(ticket: ticket, epoch: epoch) else { return false }
        if result.failed || NoticeJSON.support(for: result) == .offline {
            engine.noteTransportFailure()
            return false
        }
        guard NoticeJSON.support(for: result) == .ready, let document = NoticeJSON.document(result.body) else {
            engine.noteSnapshotFailure(NoticeJSON.support(for: result))
            return false
        }
        if document.reset || mismatchedGeneration(document) {
            let commit = engine.applyReset(ticket: ticket, epoch: epoch)
            presenter.remove(pairing: engine.pairing, ids: commit.remove)
            return false
        }
        var holdCursor = false
        for change in document.changes {
            if change.op == "cancel" {
                let commit = engine.commit(engine.planCancel(id: change.id, revision: change.revision), posted: false)
                presenter.remove(pairing: engine.pairing, ids: commit.remove)
                continue
            }
            guard let detail = await detail(id: change.id, ticket: ticket, epoch: epoch) else {
                _ = engine.commit(.skipped(id: change.id), posted: false)
                holdCursor = true
                continue
            }
            guard engine.accepts(ticket: ticket, epoch: epoch) else { return holdCursor }
            let intent = engine.planLive(id: change.id, revision: change.revision, alert: change.alert, detail: detail)
            let armed = intent.effect == .local || intent.effect == .sealed
            let posted = armed ? await presenter.post(pairing: engine.pairing, id: change.id, title: detail.title) : false
            // A rejected post stores nothing, so the same revision has to be asked again.
            if armed && !posted { holdCursor = true }
            let commit = engine.commit(intent, posted: posted)
            presenter.remove(pairing: engine.pairing, ids: commit.remove)
            if intent.effect == .inline { hostPublisher?() }
        }
        if !holdCursor, let revision = document.revision {
            engine.noteChangesRevision(revision, ticket: ticket, epoch: epoch)
        }
        return holdCursor
    }

    private func mismatchedGeneration(_ document: NoticeDocument) -> Bool {
        guard let generation = document.generation, let current = engine.generation else { return false }
        return generation != current
    }

    private func detail(id: String, ticket: UInt64, epoch: UInt64) async -> NoticeRow? {
        guard NoticeID.isItem(id) else { return nil }
        guard let result = await fetch(base: tunnelIdentityBase(localPort: port()), path: "/api/notifications/\(id)", ticket: ticket, epoch: epoch) else { return nil }
        guard !result.failed, NoticeJSON.support(for: result) == .ready, let row = NoticeJSON.document(result.body)?.rows.first else { return nil }
        return row
    }

    private func fetch(base: String?, path: String, ticket: UInt64, epoch: UInt64) async -> NoticeHTTPResult? {
        guard engine.accepts(ticket: ticket, epoch: epoch) else { return nil }
        guard let request = NoticeRequestBuilder.get(base: base, path: path), NoticeRequestBuilder.isPrepared(request) else { return nil }
        requests.append(request.url?.path ?? path)
        let result = await transport.get(request)
        guard !Task.isCancelled, engine.accepts(ticket: ticket, epoch: epoch) else { return nil }
        guard NoticeRequestBuilder.isPrepared(request) else { return nil }
        return result
    }

    private func installObservers() {
        guard observers.isEmpty else { return }
        let locked = Notification.Name("com.apple.screenIsLocked")
        let unlocked = Notification.Name("com.apple.screenIsUnlocked")
        observers.append(DistributedNotificationCenter.default().addObserver(forName: locked, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.setScreenLocked(true) }
        })
        observers.append(DistributedNotificationCenter.default().addObserver(forName: unlocked, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.setScreenLocked(false) }
        })
    }
}

enum NoticeIngest {
    case list
    case changes
}
