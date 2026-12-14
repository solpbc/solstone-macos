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
    func post(_ request: URLRequest) async -> NoticeHTTPResult
}

@MainActor
final class LoopbackNoticeTransport: NoticeTransport {
    private let session: URLSession

    init(session: URLSession = BoundedLoopbackClient.sharedSession) {
        self.session = session
    }

    func get(_ request: URLRequest) async -> NoticeHTTPResult {
        let path = request.url?.path ?? ""
        let waiting = path.hasSuffix("/changes")
        let deadline: Duration = waiting ? .seconds(14) : .seconds(12)
        let maxBytes = path == "/api/notifications" ? 256 * 1024 : 64 * 1024
        do {
            let (data, response) = try await BoundedLoopbackClient.execute(
                request: request,
                session: session,
                deadline: deadline,
                maxBytes: maxBytes
            )
            return NoticeHTTPResult(status: response.statusCode, body: data, failed: false)
        } catch {
            return NoticeHTTPResult(status: 0, body: Data(), failed: true)
        }
    }

    func post(_ request: URLRequest) async -> NoticeHTTPResult {
        do {
            let (data, response) = try await BoundedLoopbackClient.execute(
                request: request,
                session: session,
                deadline: .seconds(12),
                maxBytes: 64 * 1024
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
        let rawGeneration = object["generation"] as? String
        document.generation = (rawGeneration?.isEmpty == false) ? rawGeneration : nil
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
        guard let number = value as? NSNumber else { return nil }
        guard CFGetTypeID(number as CFTypeRef) != CFBooleanGetTypeID() else { return nil }
        switch String(cString: number.objCType) {
        case "d", "f":
            return nil
        case "C", "S", "I", "L", "Q":
            return Int(exactly: number.uint64Value)
        default:
            return Int(exactly: number.int64Value)
        }
    }

    private static func uint(_ value: Any?) -> UInt64? {
        guard let number = value as? NSNumber else { return nil }
        guard CFGetTypeID(number as CFTypeRef) != CFBooleanGetTypeID() else { return nil }
        switch String(cString: number.objCType) {
        case "d", "f":
            return nil
        case "C", "S", "I", "L", "Q":
            return number.uint64Value
        default:
            guard number.int64Value >= 0 else { return nil }
            return UInt64(number.int64Value)
        }
    }

    private static func bool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber else { return nil }
        guard CFGetTypeID(number as CFTypeRef) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }
}

@MainActor
@Observable
final class NoticeLoop {
    var engine = NoticeEngine()
    private(set) var preferenceRevision: UInt64 = 0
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
    /// Called when the active pairing changes so callers can clear pairing-scoped UI feedback.
    var onPairingChanged: (() -> Void)?
    /// One read of the rendered detail. Nil, or a value that is not an item id, is not evidence.
    var visibleNoticeID: (() async -> String?)?
    var wait: (Duration) async -> Void = { duration in
        try? await Task.sleep(for: duration)
    }
    var deviceHistory: NoticeDeviceHistoryCoordinator?
    var verifiedPairing: () -> DeviceHistoryPairingState = { .unpaired }
    var deviceHistoryPort: () -> Int? = { nil }
    var deviceHistoryNow: () -> Date = Date.init
    private(set) var deviceHistoryUnsupported = false
    private(set) var deviceHistoryAuthBlocked = false
    private(set) var deviceHistoryFailureCount = 0
    private(set) var deviceHistoryNextRetryAt: Date?

    private var running = false
    private var loopGeneration: UInt64 = 0
    @ObservationIgnored private var deviceHistoryFlushGeneration: UInt64 = 0
    @ObservationIgnored private var lastDeviceHistoryScope: String?
    private var task: Task<Void, Never>?
    private var wakeContinuation: CheckedContinuation<Void, Never>?
    private var wakeGeneration: UInt64 = 0
    private var observers: [NSObjectProtocol] = []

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
        guard !running else { return }
        running = true
        installObservers()
        spawnLoop()
    }

    func stop() {
        running = false
        loopGeneration &+= 1
        resetDeviceHistoryHold()
        resumeWake()
        task?.cancel()
        task = nil
        for observer in observers {
            DistributedNotificationCenter.default().removeObserver(observer)
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
    }

    /// Cancels any parked changes wait when the tunnel drops, reconnects, or switches pairing.
    func routeOrPairingChanged() {
        _ = engine.beginRequest()
        resetDeviceHistoryHold()
        if running {
            spawnLoop()
        }
    }

    func noteDeviceHistoryPending() {
        if running {
            resumeWake()
        }
    }

    static func deviceHistoryBackoffSeconds(failureCount: Int) -> TimeInterval {
        switch failureCount {
        case ...0: 0
        case 1: 30
        case 2: 60
        case 3: 120
        default: 300
        }
    }

    var deviceHistoryNeedsRetry: Bool {
        guard let coordinator = deviceHistory,
              !coordinator.pendingNotices(for: verifiedPairing()).isEmpty else {
            return false
        }
        return deviceHistoryUnsupported || deviceHistoryAuthBlocked || deviceHistoryNextRetryAt != nil
    }

    private func resetDeviceHistoryHold() {
        deviceHistoryFlushGeneration &+= 1
        deviceHistoryUnsupported = false
        deviceHistoryAuthBlocked = false
        deviceHistoryFailureCount = 0
        deviceHistoryNextRetryAt = nil
    }

    private var hasFlushableDeviceHistoryNow: Bool {
        guard let coordinator = deviceHistory,
              case .verified(let scope) = verifiedPairing(),
              !deviceHistoryUnsupported,
              !deviceHistoryAuthBlocked,
              tunnelIdentityBase(localPort: deviceHistoryPort()) != nil,
              !coordinator.pendingNotices(for: .verified(scope)).isEmpty else {
            return false
        }
        if let retryAt = deviceHistoryNextRetryAt {
            return deviceHistoryNow() >= retryAt
        }
        return true
    }

    private var deviceHistoryCooldownRemaining: Duration? {
        guard let coordinator = deviceHistory,
              case .verified(let scope) = verifiedPairing(),
              !deviceHistoryUnsupported,
              !deviceHistoryAuthBlocked,
              tunnelIdentityBase(localPort: deviceHistoryPort()) != nil,
              !coordinator.pendingNotices(for: .verified(scope)).isEmpty,
              let retryAt = deviceHistoryNextRetryAt else {
            return nil
        }
        let seconds = max(0, retryAt.timeIntervalSince(deviceHistoryNow()))
        return .seconds(seconds)
    }

    private func resumeWake(matching generation: UInt64? = nil) {
        if let generation, wakeGeneration != generation { return }
        let pending = wakeContinuation
        wakeContinuation = nil
        wakeGeneration = 0
        pending?.resume()
    }

    private var shouldParkIdle: Bool {
        if engine.backoff { return false }
        if engine.pairing.isEmpty { return true }
        if tunnelIdentityBase(localPort: port()) == nil { return true }
        switch engine.support {
        case .apiOnly, .unsupported, .locked, .journalDenied:
            return true
        case .unknown, .offline, .ready:
            return false
        }
    }

    private func loopStillActive(_ generation: UInt64?) -> Bool {
        guard !Task.isCancelled else { return false }
        guard let generation else { return true }
        return running && loopGeneration == generation
    }

    private func parkUntilWoken(generation: UInt64) async {
        guard loopStillActive(generation) else { return }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                guard self.loopStillActive(generation) else {
                    continuation.resume()
                    return
                }
                self.resumeWake()
                self.wakeContinuation = continuation
                self.wakeGeneration = generation
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.resumeWake(matching: generation)
            }
        }
    }

    private func spawnLoop() {
        loopGeneration &+= 1
        let generation = loopGeneration
        resumeWake()
        task?.cancel()
        task = Task { @MainActor [weak self] in
            while let self, self.loopStillActive(generation) {
                let waited = await self.step(sleep: true, loopGeneration: generation)
                guard self.loopStillActive(generation) else { break }
                if !waited {
                    if !self.engine.backoff && self.hasFlushableDeviceHistoryNow {
                        await Task.yield()
                        continue
                    }
                    if self.shouldParkIdle {
                        if let cooldown = self.deviceHistoryCooldownRemaining {
                            await self.wait(cooldown)
                        } else {
                            await self.parkUntilWoken(generation: generation)
                        }
                    } else if self.engine.wantsChanges || self.engine.wantsProbe || self.engine.backoff {
                        await Task.yield()
                        continue
                    } else {
                        await self.wait(.seconds(1))
                    }
                } else {
                    await Task.yield()
                }
            }
        }
    }

    func setScreenLocked(_ locked: Bool) {
        engine.screenLocked = locked
        if !locked { engine.dropStalePending() }
        publishVisibility()
        if !locked { deliverPending() }
    }

    func setPreference(_ on: Bool, pairing: String) {
        guard !pairing.isEmpty else { return }
        preferences.set(on, pairing: pairing)
        preferenceRevision &+= 1
        guard pairing == engine.pairing else { return }
        engine.preference = on
        let intents = engine.setPreference(on)
        for intent in intents {
            let commit = engine.commit(intent, posted: false)
            withdraw(commit.remove)
        }
    }

    func openItem(_ id: String) {
        guard !engine.pairing.isEmpty, let generation = engine.generation else { return }
        openClicked(NoticeIdentifier.Click(
            scope: NoticeIdentifier.scope(for: engine.pairing),
            generation: generation,
            id: id
        ))
    }

    func openClicked(_ click: NoticeIdentifier.Click) {
        guard engine.noteClick(click) else { return }
        if deliverPending() { return }
        hostPublisher?()
    }

    func openList() {
        guard providerMatches(engine.pairing), !(engine.covered || view().covered) else { return }
        guard let destination = engine.listDestination() else { return }
        open(destination)
    }

    func retry() {
        engine.retry()
        resetDeviceHistoryHold()
        if running {
            spawnLoop()
        }
    }

    func postLocalTest(pairing: String, generation: String, id: String, title: String, sound: Bool) async -> Bool {
        guard providerMatches(pairing), engine.pairing == pairing, engine.generation == generation, engine.preference else { return false }
        let posted = await presenter.post(
            pairing: pairing,
            generation: generation,
            id: id,
            title: title,
            sound: sound
        )
        guard posted else { return false }
        guard providerMatches(pairing), engine.pairing == pairing, engine.generation == generation, engine.preference else {
            withdraw([id], generation: generation, pairing: pairing)
            return false
        }
        engine.recordLocalTest(id: id)
        return true
    }

    @discardableResult
    func deliverPending() -> Bool {
        guard providerMatches(engine.pairing), !(engine.covered || view().covered) else { return false }
        guard let destination = engine.takePendingDestination() else { return false }
        hostPublisher?()
        open(destination)
        return true
    }

    func releaseRoute() {
        engine.releaseRoute()
    }

    /// The pairing closure is the live provider. The engine's cached value can
    /// still name the journal that was current when a request was parked.
    private func providerMatches(_ expected: String) -> Bool {
        guard !expected.isEmpty, let current = pairing(), current == expected else { return false }
        return true
    }

    func door(connected: Bool, covered: Bool = false) -> NoticeDoor {
        NoticeDoor(
            authorization: engine.permission,
            preferenceOn: engine.preference,
            support: engine.support,
            history: engine.history,
            connected: connected,
            screenLocked: engine.screenLocked,
            covered: engine.covered || covered
        )
    }

    /// One pass. `sleep` waits out backoff before releasing it. Tests pass false.
    @discardableResult
    func step(sleep: Bool) async -> Bool {
        await step(sleep: sleep, loopGeneration: nil)
    }

    private func step(sleep: Bool, loopGeneration: UInt64?) async -> Bool {
        guard loopStillActive(loopGeneration) else { return false }
        reconcileDeviceHistoryScope(verifiedPairing())
        let view = view()
        engine.windowOpen = view.open
        engine.windowVisible = view.visible
        engine.covered = view.covered
        engine.presentedID = nil
        publishVisibility()
        engine.carrier = carrier()
        let permission = await authorization()
        guard loopStillActive(loopGeneration) else { return false }
        engine.permission = permission
        guard let provided = pairing(), !provided.isEmpty else {
            if !engine.pairing.isEmpty {
                let previous = engine.replacePairing("")
                engine.syncVisibility()
                onPairingChanged?()
                hostPublisher?()
                if !previous.old.isEmpty {
                    withdraw(previous.ids, generation: previous.generation, pairing: previous.old)
                    await sweepRemovedPairing(previous.old)
                    guard loopStillActive(loopGeneration) else { return false }
                }
            }
            return false
        }
        if provided != engine.pairing {
            let previous = engine.replacePairing(provided)
            engine.syncVisibility()
            onPairingChanged?()
            hostPublisher?()
            // A first pairing has no previous scope. Delivered notices stay for the snapshot to reconcile.
            if !previous.old.isEmpty {
                withdraw(previous.ids, generation: previous.generation, pairing: previous.old)
                await sweepRemovedPairing(previous.old)
                guard loopStillActive(loopGeneration) else { return false }
            }
        }
        if !engine.pairing.isEmpty {
            engine.preference = preferences.isOn(pairing: engine.pairing)
        }
        if engine.backoff {
            guard sleep else { return false }
            await wait(.seconds(5))
            guard loopStillActive(loopGeneration) else { return false }
            engine.releaseBackoff()
            return true
        }
        await flushDeviceHistory(loopGeneration: loopGeneration)
        guard loopStillActive(loopGeneration) else { return false }
        let base = tunnelIdentityBase(localPort: port())
        guard base != nil else {
            engine.noteRouteUnavailable()
            return false
        }
        let stamp = engine.beginRequest()
        if engine.wantsProbe {
            await probe(base: base, ticket: stamp.ticket, epoch: stamp.epoch)
            return false
        }
        if engine.wantsChanges, let generation = engine.generation, let cursor = engine.cursor {
            let pacing = await changes(base: base, generation: generation, since: cursor, ticket: stamp.ticket, epoch: stamp.epoch)
            // The changes call itself is the pause when the journal holds the wait.
            // A body that comes back at once, with a post or detail still outstanding
            // or with an empty response instead of holding the poll, must not spin.
            if sleep && loopStillActive(loopGeneration) && providerMatches(engine.pairing) {
                switch pacing {
                case .held:
                    await wait(.seconds(5))
                case .fastEmpty:
                    await wait(.seconds(1))
                case .none:
                    break
                }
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
            await applyList(result, ticket: ticket, epoch: epoch)
        case .changes:
            await applyChanges(result, ticket: ticket, epoch: epoch)
        }
    }

    private func probe(base: String?, ticket: UInt64, epoch: UInt64) async {
        guard let list = await fetch(base: base, path: "/api/notifications?limit=50", ticket: ticket, epoch: epoch) else { return }
        guard providerMatches(engine.pairing) else { return }
        let kind = NoticeJSON.support(for: list)
        guard kind == .ready, let document = NoticeJSON.document(list.body), document.version == 1 else {
            if list.failed || kind == .offline { engine.noteTransportFailure() } else { engine.noteSnapshotFailure(kind) }
            return
        }
        guard let ready = await fetch(base: base, path: "/app/notifications/ready.json", ticket: ticket, epoch: epoch) else { return }
        guard engine.accepts(ticket: ticket, epoch: epoch), providerMatches(engine.pairing) else { return }
        if !NoticeJSON.ready(ready) {
            let readyKind = NoticeJSON.support(for: ready)
            if ready.failed || readyKind == .offline {
                engine.noteTransportFailure()
            } else if readyKind == .locked || readyKind == .journalDenied {
                engine.noteSnapshotFailure(readyKind)
            } else {
                engine.applyAPIOnly(rows: document.rows, ticket: ticket, epoch: epoch)
            }
            return
        }
        guard let generation = document.generation, let revision = document.revision else {
            engine.noteSnapshotFailure(.unsupported)
            return
        }
        let delivered = await presenter.ownIdentifiers()
        guard engine.accepts(ticket: ticket, epoch: epoch), providerMatches(engine.pairing) else { return }
        let applied = engine.applySnapshot(
            rows: document.rows, generation: generation, revision: revision, ticket: ticket, epoch: epoch,
            delivered: delivered
        )
        withdraw(applied.commit.remove, generation: generation)
        presenter.removeRaw(applied.drop)
        await reconcile(applied.reconcile, ticket: ticket, epoch: epoch)
        engine.syncVisibility()
        hostPublisher?()
        _ = deliverPending()
        if deviceHistoryAuthBlocked {
            deviceHistoryAuthBlocked = false
        }
    }

    private enum ChangesPacing {
        case none
        case fastEmpty
        case held
    }

    private func changes(base: String?, generation: String, since: UInt64, ticket: UInt64, epoch: UInt64) async -> ChangesPacing {
        let started = ContinuousClock.now
        let path = NoticeRequestBuilder.changesPath(generation: generation, since: since)
        guard let result = await fetch(base: base, path: path, ticket: ticket, epoch: epoch) else { return .none }
        let outcome = await applyChanges(result, ticket: ticket, epoch: epoch)
        if outcome.held { return .held }
        if outcome.empty && ContinuousClock.now - started < .milliseconds(250) { return .fastEmpty }
        return .none
    }

    private func applyList(_ result: NoticeHTTPResult, ticket: UInt64, epoch: UInt64) async {
        guard engine.accepts(ticket: ticket, epoch: epoch), providerMatches(engine.pairing) else { return }
        let kind = NoticeJSON.support(for: result)
        guard kind == .ready,
              let document = NoticeJSON.document(result.body),
              let generation = document.generation, !generation.isEmpty,
              let revision = document.revision else {
            if result.failed || kind == .offline {
                engine.noteTransportFailure()
            } else {
                engine.noteSnapshotFailure(kind == .ready ? .unsupported : kind)
            }
            return
        }
        let delivered = await presenter.ownIdentifiers()
        guard engine.accepts(ticket: ticket, epoch: epoch), providerMatches(engine.pairing) else { return }
        let applied = engine.applySnapshot(
            rows: document.rows, generation: generation, revision: revision, ticket: ticket, epoch: epoch,
            delivered: delivered
        )
        withdraw(applied.commit.remove, generation: generation)
        presenter.removeRaw(applied.drop)
        await reconcile(applied.reconcile, ticket: ticket, epoch: epoch)
        _ = deliverPending()
        if deviceHistoryAuthBlocked {
            deviceHistoryAuthBlocked = false
        }
    }

    @discardableResult
    private func applyChanges(_ result: NoticeHTTPResult, ticket: UInt64, epoch: UInt64) async -> (held: Bool, empty: Bool) {
        guard engine.accepts(ticket: ticket, epoch: epoch), providerMatches(engine.pairing) else { return (false, false) }
        let supportKind = NoticeJSON.support(for: result)
        if result.failed || supportKind == .offline {
            engine.noteTransportFailure()
            return (false, false)
        }
        guard supportKind == .ready,
              let document = NoticeJSON.document(result.body),
              let documentGeneration = document.generation, !documentGeneration.isEmpty else {
            engine.noteSnapshotFailure(supportKind == .ready ? .unsupported : supportKind)
            return (false, false)
        }
        guard let currentGeneration = engine.generation, !currentGeneration.isEmpty else {
            return (false, false)
        }
        if documentGeneration != currentGeneration {
            let commit = engine.applyReset(ticket: ticket, epoch: epoch)
            withdraw(commit.remove, generation: currentGeneration)
            engine.syncVisibility()
            hostPublisher?()
            return (false, false)
        }
        if document.reset {
            engine.noteSameGenerationGap(ticket: ticket, epoch: epoch)
            engine.syncVisibility()
            hostPublisher?()
            return (false, false)
        }
        let activePairing = engine.pairing
        var holdCursor = false
        for change in document.changes {
            guard !Task.isCancelled,
                  engine.accepts(ticket: ticket, epoch: epoch),
                  providerMatches(activePairing),
                  engine.pairing == activePairing,
                  engine.generation == currentGeneration else { return (holdCursor, false) }
            if change.op == "cancel" {
                let commit = engine.commit(engine.planCancel(id: change.id, revision: change.revision), posted: false)
                withdraw(commit.remove, generation: currentGeneration, pairing: activePairing)
                continue
            }
            switch await detail(id: change.id, ticket: ticket, epoch: epoch) {
            case .retry:
                guard !Task.isCancelled,
                      engine.accepts(ticket: ticket, epoch: epoch),
                      providerMatches(activePairing),
                      engine.pairing == activePairing,
                      engine.generation == currentGeneration else { return (holdCursor, false) }
                _ = engine.commit(.skipped(id: change.id), posted: false)
                holdCursor = true
                continue
            case .gone:
                guard !Task.isCancelled,
                      engine.accepts(ticket: ticket, epoch: epoch),
                      providerMatches(activePairing),
                      engine.pairing == activePairing,
                      engine.generation == currentGeneration else { return (holdCursor, false) }
                continue
            case .row(let detail, _):
                guard detail.id == change.id else { continue }
                guard !Task.isCancelled,
                      engine.accepts(ticket: ticket, epoch: epoch),
                      providerMatches(activePairing),
                      engine.pairing == activePairing,
                      engine.generation == currentGeneration else { return (holdCursor, false) }
                // Refresh live authorization after the long-poll and detail fetch so
                // permission revoked mid-wait stops posting.
                let livePermission = await authorization()
                guard !Task.isCancelled,
                      engine.accepts(ticket: ticket, epoch: epoch),
                      providerMatches(activePairing),
                      engine.pairing == activePairing,
                      engine.generation == currentGeneration else { return (holdCursor, false) }
                engine.permission = livePermission
                engine.presentedID = nil
                var intent = engine.planLive(id: change.id, revision: change.revision, alert: change.alert, detail: detail)
                if intent.effect == .local || intent.effect == .sealed, engine.foreground {
                    let visible = await sampledVisibleID()
                    guard !Task.isCancelled,
                          engine.accepts(ticket: ticket, epoch: epoch),
                          providerMatches(activePairing),
                          engine.pairing == activePairing,
                          engine.generation == currentGeneration else { return (holdCursor, false) }
                    engine.presentedID = visible == change.id ? visible : nil
                    intent = engine.planLive(id: change.id, revision: change.revision, alert: change.alert, detail: detail)
                    engine.presentedID = nil
                }
                let armed = (intent.effect == .local || intent.effect == .sealed)
                    && engine.preference
                    && engine.permission.allowsPost
                let posted = armed ? await presenter.post(
                    pairing: activePairing,
                    generation: currentGeneration,
                    id: change.id,
                    title: detail.title,
                    sound: engine.permission == .authorized
                ) : false
                guard !Task.isCancelled,
                      engine.accepts(ticket: ticket, epoch: epoch),
                      providerMatches(activePairing),
                      engine.pairing == activePairing,
                      engine.generation == currentGeneration else {
                    if posted { withdraw([change.id], generation: currentGeneration, pairing: activePairing) }
                    return (holdCursor, false)
                }
                if posted && (!engine.preference || !engine.permission.allowsPost) {
                    withdraw([change.id], generation: currentGeneration, pairing: activePairing)
                    let refreshed = engine.planLive(id: change.id, revision: change.revision, alert: change.alert, detail: detail)
                    let commit = engine.commit(refreshed, posted: false)
                    withdraw(commit.remove, generation: currentGeneration, pairing: activePairing)
                    continue
                }
                // A rejected post stores nothing, so the same revision has to be asked again.
                if armed && !posted { holdCursor = true }
                let commit = engine.commit(intent, posted: posted)
                withdraw(commit.remove, generation: currentGeneration, pairing: activePairing)
            }
        }
        guard !Task.isCancelled,
              engine.accepts(ticket: ticket, epoch: epoch),
              providerMatches(activePairing),
              engine.pairing == activePairing,
              engine.generation == currentGeneration else { return (holdCursor, false) }
        if !holdCursor, let revision = document.revision {
            engine.noteChangesRevision(revision, ticket: ticket, epoch: epoch)
        }
        return (holdCursor, document.changes.isEmpty)
    }

    /// Ask detail for delivered ids the first page did not include. A confirmed
    /// deletion, read, or withdrawal clears that notice. A failure leaves it.
    /// Detail revisions do not move the collection cursor.
    private func reconcile(_ ids: [String], ticket: UInt64, epoch: UInt64) async {
        let activePairing = engine.pairing
        let generation = engine.generation
        for id in ids {
            guard !Task.isCancelled,
                  engine.accepts(ticket: ticket, epoch: epoch),
                  providerMatches(activePairing),
                  engine.pairing == activePairing,
                  engine.generation == generation else { return }
            switch await detail(id: id, ticket: ticket, epoch: epoch) {
            case .retry:
                continue
            case .gone:
                guard !Task.isCancelled,
                      providerMatches(activePairing),
                      engine.pairing == activePairing else { return }
                clearReconciled(id, ticket: ticket, epoch: epoch, generation: generation)
            case .row(let row, let envelope):
                guard row.id == id,
                      !Task.isCancelled,
                      engine.accepts(ticket: ticket, epoch: epoch),
                      providerMatches(activePairing),
                      engine.pairing == activePairing,
                      engine.generation == generation else { return }
                let commit = engine.commit(engine.planSnapshot(row, envelope: envelope), posted: false)
                withdraw(commit.remove, generation: generation, pairing: activePairing)
            }
        }
    }

    private func clearReconciled(_ id: String, ticket: UInt64, epoch: UInt64, generation: String?) {
        guard engine.accepts(ticket: ticket, epoch: epoch), engine.generation == generation else { return }
        let commit = engine.commit(engine.planCancel(id: id, revision: (engine.memory[id]?.revision ?? 0) + 1), posted: false)
        withdraw(commit.remove, generation: generation)
    }

    private enum DetailResult {
        case row(NoticeRow, envelope: UInt64)
        case gone
        case retry
    }

    /// A missing detail is gone and the cursor moves on. Transport, a missing
    /// generation, or a body that is not this id is asked again. The live pairing
    /// provider is checked after the fetch, not only the value cached before it.
    private func detail(id: String, ticket: UInt64, epoch: UInt64) async -> DetailResult {
        guard NoticeID.isItem(id) else { return .gone }
        let pairing = engine.pairing
        guard let generation = engine.generation, !generation.isEmpty else { return .retry }
        guard let result = await fetch(base: tunnelIdentityBase(localPort: port()), path: "/api/notifications/\(id)", ticket: ticket, epoch: epoch) else { return .retry }
        guard providerMatches(pairing), engine.pairing == pairing, engine.generation == generation, engine.accepts(ticket: ticket, epoch: epoch) else { return .retry }
        if result.status == 404 || result.status == 410 { return .gone }
        guard !result.failed, NoticeJSON.support(for: result) == .ready,
              let document = NoticeJSON.document(result.body),
              let row = document.rows.first, row.id == id else { return .retry }
        guard let documentGeneration = document.generation, !documentGeneration.isEmpty else { return .retry }
        if documentGeneration != generation { return .gone }
        return .row(row, envelope: document.revision ?? row.revision)
    }

    private func reconcileDeviceHistoryScope(_ pairingState: DeviceHistoryPairingState) {
        let nextScope: String?
        switch pairingState {
        case .verified(let scope):
            nextScope = scope
        case .unpaired, .unverified:
            nextScope = nil
        case .unavailable:
            nextScope = lastDeviceHistoryScope
        }
        if nextScope != lastDeviceHistoryScope {
            lastDeviceHistoryScope = nextScope
            resetDeviceHistoryHold()
        }
        deviceHistory?.reconcile(pairingState: pairingState)
    }

    private func flushDeviceHistory(loopGeneration: UInt64?) async {
        guard let coordinator = deviceHistory else { return }
        let maxIterations = NoticeDeviceHistorySnapshot.maxPending * 2
        for _ in 0..<maxIterations {
            guard loopStillActive(loopGeneration),
                  !deviceHistoryUnsupported,
                  !deviceHistoryAuthBlocked else {
                return
            }
            if let retryAt = deviceHistoryNextRetryAt, deviceHistoryNow() < retryAt {
                return
            }
            let state = verifiedPairing()
            reconcileDeviceHistoryScope(state)
            guard case .verified(let scope) = state else { return }
            guard let port = deviceHistoryPort(),
                  let base = tunnelIdentityBase(localPort: port) else {
                return
            }
            guard let entry = coordinator.pendingNotices(for: .verified(scope)).first else {
                return
            }
            guard let body = entry.wirePayload() else {
                let followUp = coordinator.completePost(
                    eventID: entry.eventID,
                    sentRead: entry.read,
                    pairingScope: scope,
                    outcome: .conflict
                )
                if followUp == .stopFlush {
                    scheduleDeviceHistoryBackoff()
                    return
                }
                continue
            }
            guard let request = NoticeRequestBuilder.post(
                base: base,
                path: NoticeRequestBuilder.deviceHistoryPath,
                body: body
            ), NoticeRequestBuilder.isPrepared(request) else {
                return
            }

            let capturedGeneration = deviceHistoryFlushGeneration
            let sentRead = entry.read
            let result = await transport.post(request)

            guard loopStillActive(loopGeneration),
                  deviceHistoryFlushGeneration == capturedGeneration,
                  verifiedPairing() == .verified(scope),
                  deviceHistoryPort() == port else {
                if loopStillActive(loopGeneration) {
                    reconcileDeviceHistoryScope(verifiedPairing())
                }
                return
            }

            let outcome = NoticeRequestBuilder.classifyDeviceHistoryResponse(result)
            switch outcome {
            case .settled200, .settled410, .conflict:
                let followUp = coordinator.completePost(
                    eventID: entry.eventID,
                    sentRead: sentRead,
                    pairingScope: scope,
                    outcome: outcome
                )
                switch followUp {
                case .continueQueue, .retryReadPromotion:
                    deviceHistoryFailureCount = 0
                    deviceHistoryNextRetryAt = nil
                    continue
                case .stopFlush:
                    scheduleDeviceHistoryBackoff()
                    return
                }

            case .unsupported, .permanentError:
                deviceHistoryUnsupported = true
                deviceHistoryFailureCount = 0
                deviceHistoryNextRetryAt = nil
                return

            case .authBlocked:
                deviceHistoryAuthBlocked = true
                deviceHistoryFailureCount = 0
                deviceHistoryNextRetryAt = nil
                return

            case .retryable:
                scheduleDeviceHistoryBackoff()
                return
            }
        }
    }

    private func scheduleDeviceHistoryBackoff() {
        deviceHistoryFailureCount += 1
        let delay = Self.deviceHistoryBackoffSeconds(failureCount: deviceHistoryFailureCount)
        deviceHistoryNextRetryAt = deviceHistoryNow().addingTimeInterval(delay)
    }

    private func fetch(base: String?, path: String, ticket: UInt64, epoch: UInt64) async -> NoticeHTTPResult? {
        guard engine.accepts(ticket: ticket, epoch: epoch) else { return nil }
        guard let request = NoticeRequestBuilder.get(base: base, path: path), NoticeRequestBuilder.isPrepared(request) else { return nil }
        let result = await transport.get(request)
        guard !Task.isCancelled, engine.accepts(ticket: ticket, epoch: epoch) else { return nil }
        guard NoticeRequestBuilder.isPrepared(request) else { return nil }
        return result
    }

    /// Ask the page once. A missing page, a thrown read, a page that left the front, or any other result does not suppress.
    private func sampledVisibleID() async -> String? {
        guard engine.foreground, let visibleNoticeID else { return nil }
        guard let visible = await visibleNoticeID(), engine.foreground, NoticeID.isItem(visible) else { return nil }
        return visible
    }

    private func publishVisibility() {
        let visible = engine.foreground
        let changed = engine.host.visible != visible
        engine.syncVisibility()
        if changed { hostPublisher?() }
    }

    /// Sweep any untracked Notification Center alerts belonging to a removed pairing.
    /// Runs inside an unstructured task so cancelling the active loop task on a
    /// concurrent route/pairing change cannot drop cleanup mid-XPC await.
    private func sweepRemovedPairing(_ oldPairing: String) async {
        let oldScope = NoticeIdentifier.scope(for: oldPairing)
        let sweepPresenter = presenter
        let sweep = Task { @MainActor [weak self] in
            let own = await sweepPresenter.ownIdentifiers()
            let stale: [String]
            if let self {
                if self.engine.pairing.isEmpty {
                    stale = own
                } else {
                    let liveScope = NoticeIdentifier.scope(for: self.engine.pairing)
                    stale = own.filter { NoticeIdentifier.parse($0)?.scope != liveScope }
                }
            } else {
                stale = own.filter { NoticeIdentifier.parse($0)?.scope == oldScope }
            }
            if !stale.isEmpty {
                sweepPresenter.removeRaw(stale)
            }
        }
        await sweep.value
    }

    private func withdraw(_ ids: [String], generation: String? = nil, pairing: String? = nil) {
        guard let generation = generation ?? engine.generation, !generation.isEmpty else { return }
        presenter.remove(pairing: pairing ?? engine.pairing, generation: generation, ids: ids)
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
