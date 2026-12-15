// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import Observation
import os

struct NoticeHTTPResult: Equatable, Sendable {
    var status: Int
    var body: Data
    var failed: Bool
    var bodyTruncated: Bool = false

    var httpStatusCode: UInt16? {
        guard !failed, status > 0, status <= Int(UInt16.max) else { return nil }
        return UInt16(status)
    }

    func decodedBodyForBridge() -> (text: String?, truncated: Bool) {
        if bodyTruncated { return (nil, true) }
        if body.isEmpty { return (nil, false) }
        if let text = String(data: body, encoding: .utf8) {
            return (text, false)
        }
        return (nil, true)
    }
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
        return await executeBounded(request: request, deadline: deadline, maxBytes: maxBytes)
    }

    func post(_ request: URLRequest) async -> NoticeHTTPResult {
        await executeBounded(request: request, deadline: .seconds(12), maxBytes: 64 * 1024)
    }

    private func executeBounded(
        request: URLRequest,
        deadline: Duration,
        maxBytes: Int
    ) async -> NoticeHTTPResult {
        let session = self.session
        do {
            return try await BoundedLoopbackClient.withTaskDeadline(deadline) {
                var req = request
                if req.cachePolicy == .useProtocolCachePolicy {
                    req.cachePolicy = .reloadIgnoringLocalCacheData
                }
                let (asyncBytes, rawResponse) = try await session.bytes(for: req)
                guard let http = rawResponse as? HTTPURLResponse else {
                    throw BoundedLoopbackClientError.invalidResponse
                }
                var data = Data()
                data.reserveCapacity(min(maxBytes, 4096))
                for try await byte in asyncBytes {
                    if data.count >= maxBytes {
                        return NoticeHTTPResult(
                            status: http.statusCode,
                            body: Data(),
                            failed: false,
                            bodyTruncated: true
                        )
                    }
                    data.append(byte)
                }
                return NoticeHTTPResult(status: http.statusCode, body: data, failed: false)
            }
        } catch {
            return NoticeHTTPResult(status: 0, body: Data(), failed: true)
        }
    }
}

/// Minimal diffed projection published to SwiftUI views. Only mutated when a rendered value changes.
struct NoticeUIState: Equatable, Sendable {
    var pairing: String = ""
    var support: NoticeSupport = .unknown
    var preferenceOn: Bool = false
    var screenLocked: Bool = false
    var covered: Bool = false
    var hasGeneration: Bool = false
    var deviceHistoryUnsupported: Bool = false
    var deviceHistoryNeedsRetry: Bool = false
}

@MainActor
@Observable
final class NoticeLoop {
    private static let feedBackoffMinMs: UInt64 = 2_000
    private static let lockedBackoffMinMs: UInt64 = 5_000
    private static let feedBackoffMaxMs: UInt64 = 60_000
    private static let deviceHistoryBackoffMinMs: UInt64 = 30_000
    private static let deviceHistoryBackoffMaxMs: UInt64 = 300_000
    private static let maxPoisonDetailAttempts = 3
    private static let maxSnapshotDetailChecks = 32

    private(set) var uiState = NoticeUIState()

    @ObservationIgnored let preferences: any NoticePreferenceStoring
    @ObservationIgnored var presenter: NoticePresenter
    @ObservationIgnored var transport: any NoticeTransport
    @ObservationIgnored var pairingState: () -> DeviceHistoryPairingState = { .unpaired }
    @ObservationIgnored var legacyPreferenceKey: () -> String? = { nil }
    @ObservationIgnored var port: () -> Int? = { nil }
    @ObservationIgnored var view: () -> NoticeViewState = { NoticeViewState() }
    @ObservationIgnored var authorization: () async -> NoticePermission = { .notDetermined }
    @ObservationIgnored var open: (JournalWindowDestination) -> Void = { _ in }
    @ObservationIgnored var hostPublisher: (() -> Void)?
    @ObservationIgnored var onPairingChanged: (() -> Void)?
    /// One read of the rendered detail. Nil, or a value that is not an item id, is not evidence.
    @ObservationIgnored var visibleNoticeID: (() async -> String?)?
    @ObservationIgnored var wait: (Duration) async -> Void = { duration in
        try? await Task.sleep(for: duration)
    }
    @ObservationIgnored var now: () -> Date = Date.init
    @ObservationIgnored var deviceHistory: NoticeDeviceHistoryCoordinator?

    @ObservationIgnored private(set) var book = NoticeBook()
    @ObservationIgnored private(set) var activePairing = ""
    @ObservationIgnored private var activeLegacyPreferenceKey: String?
    @ObservationIgnored private(set) var support: NoticeSupport = .unknown
    @ObservationIgnored private(set) var preference = false
    @ObservationIgnored private(set) var permission: NoticePermission = .notDetermined
    @ObservationIgnored private(set) var windowOpen = false
    @ObservationIgnored private(set) var windowVisible = false
    @ObservationIgnored private(set) var covered = false
    @ObservationIgnored private(set) var screenLocked = false
    @ObservationIgnored private(set) var host = NoticeHostState.empty
    @ObservationIgnored private(set) var pendingOpen: NoticePendingOpen?

    @ObservationIgnored private var needsSnapshot = true
    @ObservationIgnored private var ticket: UInt64 = 0
    @ObservationIgnored private var epoch: UInt64 = 0
    @ObservationIgnored private var consecutiveErrors: UInt32 = 0
    @ObservationIgnored private var feedNextRetryAt: Date?
    @ObservationIgnored private var poisonedDetails: [String: (revision: UInt64, attempts: Int)] = [:]
    @ObservationIgnored private var poisonedSnapshotAttempts: [String: Int] = [:]
    @ObservationIgnored private var poisonedSnapshotIDs: Set<String> = []
    @ObservationIgnored private var sweptUnpairedColdLaunch = false
    @ObservationIgnored private var sweptDeniedColdLaunch = false

    @ObservationIgnored private(set) var deviceHistoryUnsupported = false
    @ObservationIgnored private(set) var deviceHistoryFailureCount: UInt32 = 0
    @ObservationIgnored private(set) var deviceHistoryNextRetryAt: Date?
    @ObservationIgnored private var deviceHistoryFlushGeneration: UInt64 = 0
    @ObservationIgnored private var lastDeviceHistoryScope: String?
    @ObservationIgnored private var lastReconciledDeviceHistoryState: DeviceHistoryPairingState?

    @ObservationIgnored private var running = false
    @ObservationIgnored private var loopGeneration: UInt64 = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var activeSleepTask: Task<Void, Never>?
    @ObservationIgnored private var wakeContinuation: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var wakeGeneration: UInt64 = 0
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init(
        preferences: any NoticePreferenceStoring = UserDefaultsNoticePreferenceStore(),
        presenter: NoticePresenter? = nil,
        transport: (any NoticeTransport)? = nil
    ) {
        self.preferences = preferences
        self.presenter = presenter ?? .live()
        self.transport = transport ?? LoopbackNoticeTransport()
    }

    var isForeground: Bool {
        windowOpen && windowVisible && !covered && !screenLocked
    }

    var generation: String? {
        book.generation.isEmpty ? nil : book.generation
    }

    var deviceHistoryNeedsRetry: Bool {
        guard !uiState.deviceHistoryUnsupported,
              let coordinator = deviceHistory,
              !coordinator.pendingNotices(for: pairingState()).isEmpty
        else {
            return false
        }
        return uiState.deviceHistoryNeedsRetry
    }

    /// True when the loop should park until woken rather than busy-spinning.
    var shouldParkIdle: Bool {
        guard case .verified(let scope) = pairingState(), !scope.isEmpty else { return true }
        if tunnelIdentityBase(localPort: port()) == nil { return true }
        if feedNextRetryAt != nil { return false }
        if activePairing.isEmpty || activePairing != scope { return false }
        switch support {
        case .apiOnly, .unsupported, .journalDenied:
            return true
        case .unknown, .offline, .locked, .ready:
            return false
        }
    }

    private var wantsProbe: Bool {
        guard feedNextRetryAt == nil else { return false }
        switch support {
        case .unknown, .offline, .locked:
            return true
        case .ready:
            return needsSnapshot
        case .apiOnly, .unsupported, .journalDenied:
            return false
        }
    }

    private var wantsChanges: Bool {
        feedNextRetryAt == nil
            && support == .ready
            && !needsSnapshot
            && !book.generation.isEmpty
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
        wakeLoop()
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
        _ = beginRequest()
        if support != .ready {
            support = .unknown
        }
        needsSnapshot = true
        clearFeedBackoff()
        resetDeviceHistoryHold()
        syncPairingPreference()
        if running {
            spawnLoop()
        }
    }

    func retry() {
        _ = beginRequest()
        if support != .ready {
            support = .unknown
        }
        needsSnapshot = true
        clearFeedBackoff()
        resetDeviceHistoryHold()
        publishUIState()
        if running {
            spawnLoop()
        }
    }

    func noteDeviceHistoryPending() {
        deviceHistoryNextRetryAt = nil
        deviceHistoryFailureCount = 0
        publishUIState()
        if running {
            wakeLoop()
        }
    }

    /// Migrates any `2.0.97` legacy preference key for the current verified pairing and
    /// syncs `uiState.preferenceOn` so Settings renders the migrated value before the first poll.
    func syncPairingPreference() {
        if case .verified(let scope) = pairingState(), !scope.isEmpty {
            migrateLegacyPreferenceIfNeeded(for: scope)
            if scope == activePairing {
                preference = preferences.isOn(pairing: scope)
            }
        }
        publishUIState()
    }

    /// Seeds the initial permission value during controller construction without
    /// touching Notification Center or sweeping pre-existing delivered banners.
    func seedInitialPermission(_ initial: NoticePermission) {
        permission = initial
    }

    func applyPermission(_ newPermission: NoticePermission) {
        let wasAllowed = permission.allowsPost
        let changed = permission != newPermission
        permission = newPermission
        if newPermission.allowsPost {
            sweptDeniedColdLaunch = false
        } else {
            let hasOutstanding = book.entries.values.contains(where: \.outstanding)
            if wasAllowed || hasOutstanding || (book.generation.isEmpty && !sweptDeniedColdLaunch) {
                if book.generation.isEmpty {
                    sweptDeniedColdLaunch = true
                }
                applyOfflineLensClear()
            }
        }
        if changed {
            publishUIState()
        }
    }

    func setScreenLocked(_ locked: Bool) {
        screenLocked = locked
        if !locked {
            dropStalePending()
            wakeForLocalUnlockIfNeeded()
        }
        publishVisibility()
        publishUIState()
        if !locked {
            _ = deliverPending()
        }
    }

    @discardableResult
    func updateView(_ next: NoticeViewState, deliverPending shouldDeliver: Bool = true) -> Bool {
        let wasCovered = covered
        let hadVisible = host.visible
        windowOpen = next.open
        windowVisible = next.visible
        covered = next.covered
        syncHostVisibility()
        if wasCovered && !covered {
            wakeForLocalUnlockIfNeeded()
        }
        publishUIState()
        let hostChanged = host.visible != hadVisible
        if hostChanged {
            hostPublisher?()
        }
        if shouldDeliver && wasCovered && !covered && isForeground {
            _ = deliverPending()
        }
        return hostChanged
    }

    func setPreference(_ on: Bool, pairing: String) {
        guard !pairing.isEmpty else { return }
        migrateLegacyPreferenceIfNeeded(for: pairing)
        preferences.set(on, pairing: pairing)
        if pairing == activePairing {
            preference = on
            if !on {
                applyOfflineLensClear()
            }
        } else if !on && book.generation.isEmpty {
            sweepAllOwnBannersDetached()
        }
        publishUIState()
    }

    func openClicked(_ click: NoticeIdentifier.Click) {
        guard !click.scope.isEmpty, !click.generation.isEmpty, NoticeID.isItem(click.id) else { return }
        if !activePairing.isEmpty, NoticeIdentifier.scope(for: activePairing) != click.scope { return }
        if !book.generation.isEmpty, book.generation != click.generation { return }
        host.intent = nil
        host.id = nil
        pendingOpen = NoticePendingOpen(
            pairing: activePairing,
            scope: click.scope,
            generation: click.generation,
            id: click.id
        )
        if support == .ready, !book.generation.isEmpty, book.generation == click.generation, !activePairing.isEmpty {
            armPendingIntent()
        }
        if deliverPending() { return }
        hostPublisher?()
    }

    func openList() {
        guard verifiedScopeMatches(activePairing), !(covered || view().covered) else { return }
        guard support == .ready, !screenLocked,
              let destination = JournalWindowDestination(path: "/app/notifications/")
        else {
            return
        }
        open(destination)
    }

    @discardableResult
    func deliverPending() -> Bool {
        guard verifiedScopeMatches(activePairing), !(covered || view().covered) else { return false }
        dropStalePending()
        guard var pending = pendingOpen, !pending.routed else { return false }
        guard let pendingGeneration = pending.generation,
              !book.generation.isEmpty,
              book.generation == pendingGeneration,
              !activePairing.isEmpty,
              pending.scope == NoticeIdentifier.scope(for: activePairing),
              support == .ready,
              !screenLocked,
              NoticeID.isItem(pending.id),
              let destination = JournalWindowDestination(path: "/app/notifications/\(pending.id)")
        else {
            return false
        }
        pending.routed = true
        pending.pairing = activePairing
        pendingOpen = pending
        armPendingIntent()
        hostPublisher?()
        open(destination)
        return true
    }

    func releaseRoute() {
        pendingOpen?.routed = false
    }

    @discardableResult
    func consumeSelection(intent: String?, id: String?) -> Bool {
        guard host.visible, NoticeHostScript.matches(selectionIntent: intent, selectionID: id, host: host) else {
            return false
        }
        host.intent = nil
        host.id = nil
        pendingOpen = nil
        return true
    }

    func postLocalTest(pairing: String, generation: String, id: String, title: String, sound: Bool) async -> Bool {
        guard verifiedScopeMatches(pairing),
              activePairing == pairing,
              !book.generation.isEmpty,
              book.generation == generation,
              preference
        else {
            return false
        }
        let osID = NoticeIdentifier.make(pairing: pairing, generation: generation, id: id)
        let posted = await presenter.post(
            pairing: pairing,
            generation: generation,
            id: id,
            title: title,
            sound: sound
        )
        guard posted else { return false }
        guard verifiedScopeMatches(pairing),
              activePairing == pairing,
              book.generation == generation,
              preference
        else {
            presenter.removeRaw([osID])
            return false
        }
        _ = runBook(.markPosted(id: id, osID: osID, revision: nil))
        return true
    }

    func door(connected: Bool, authorization: NoticePermission, covered: Bool = false) -> NoticeDoor {
        let liveVerified: String?
        if case .verified(let scope) = pairingState(), !scope.isEmpty {
            liveVerified = scope
        } else {
            liveVerified = nil
        }
        let matchesUI = connected && liveVerified != nil && uiState.pairing == liveVerified
        let effectivePreference: Bool
        if matchesUI {
            effectivePreference = uiState.preferenceOn
        } else if let liveVerified {
            effectivePreference = preferences.isOn(pairing: liveVerified)
        } else {
            effectivePreference = false
        }
        return NoticeDoor(
            authorization: authorization,
            preferenceOn: connected && effectivePreference,
            support: matchesUI ? uiState.support : .unknown,
            connected: connected,
            screenLocked: uiState.screenLocked,
            covered: uiState.covered || covered
        )
    }

    /// One pass. `sleep` waits out backoff before releasing it. Tests may pass false.
    @discardableResult
    func step(sleep: Bool) async -> Bool {
        await step(sleep: sleep, loopGeneration: nil)
    }

    // MARK: - Loop Driver

    private func spawnLoop() {
        loopGeneration &+= 1
        let generation = loopGeneration
        wakeLoop()
        task?.cancel()
        task = Task { @MainActor [weak self] in
            while let self, self.loopStillActive(generation) {
                let waited = await self.step(sleep: true, loopGeneration: generation)
                guard self.loopStillActive(generation) else { break }
                if !waited {
                    if self.hasFlushableDeviceHistoryNow {
                        await Task.yield()
                        continue
                    }
                    if self.shouldParkIdle {
                        if let cooldown = self.deviceHistoryCooldownRemaining {
                            _ = await self.sleepOrWake(cooldown, generation: generation)
                        } else {
                            await self.parkUntilWoken(generation: generation)
                        }
                    } else if self.wantsChanges || self.wantsProbe || self.feedNextRetryAt != nil {
                        await Task.yield()
                        continue
                    } else {
                        _ = await self.sleepOrWake(.seconds(1), generation: generation)
                    }
                } else {
                    await Task.yield()
                }
            }
        }
    }

    private var hasFlushableDeviceHistoryNow: Bool {
        guard let coordinator = deviceHistory,
              case .verified(let scope) = pairingState(),
              !deviceHistoryUnsupported,
              tunnelIdentityBase(localPort: port()) != nil,
              !coordinator.pendingNotices(for: .verified(scope)).isEmpty
        else {
            return false
        }
        if let retryAt = deviceHistoryNextRetryAt {
            return now() >= retryAt
        }
        return true
    }

    private var deviceHistoryCooldownRemaining: Duration? {
        guard let coordinator = deviceHistory,
              case .verified(let scope) = pairingState(),
              !deviceHistoryUnsupported,
              tunnelIdentityBase(localPort: port()) != nil,
              !coordinator.pendingNotices(for: .verified(scope)).isEmpty,
              let retryAt = deviceHistoryNextRetryAt
        else {
            return nil
        }
        let seconds = max(0, retryAt.timeIntervalSince(now()))
        return .seconds(seconds)
    }

    private func loopStillActive(_ generation: UInt64?) -> Bool {
        guard !Task.isCancelled else { return false }
        guard let generation else { return true }
        return running && loopGeneration == generation
    }

    private func wakeLoop() {
        let sleeper = activeSleepTask
        activeSleepTask = nil
        sleeper?.cancel()
        resumeWake()
    }

    private func resumeWake(matching generation: UInt64? = nil) {
        if let generation, wakeGeneration != generation { return }
        let pending = wakeContinuation
        wakeContinuation = nil
        wakeGeneration = 0
        pending?.resume()
    }

    @discardableResult
    private func sleepOrWake(_ duration: Duration, generation: UInt64?) async -> Bool {
        guard loopStillActive(generation) else { return false }
        let waitImpl = self.wait
        let sleeper = Task { @MainActor in
            await waitImpl(duration)
        }
        activeSleepTask = sleeper
        await withTaskCancellationHandler {
            await sleeper.value
        } onCancel: {
            sleeper.cancel()
        }
        if activeSleepTask == sleeper {
            activeSleepTask = nil
        }
        return !sleeper.isCancelled && loopStillActive(generation)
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

    // MARK: - Single Step Execution

    private enum PairingStepAction {
        case park
        case active(String)
    }

    private func step(sleep: Bool, loopGeneration: UInt64?) async -> Bool {
        guard loopStillActive(loopGeneration) else { return false }
        let currentView = view()
        windowOpen = currentView.open
        windowVisible = currentView.visible
        covered = currentView.covered
        publishVisibility()

        let livePermission = await authorization()
        guard loopStillActive(loopGeneration) else { return false }
        applyPermission(livePermission)

        let pairingAction = await reconcilePairingTransition(pairingState(), loopGeneration: loopGeneration)
        guard loopStillActive(loopGeneration) else { return false }
        guard case .active = pairingAction else {
            return false
        }

        await flushDeviceHistory(loopGeneration: loopGeneration)
        guard loopStillActive(loopGeneration) else { return false }

        if let retryAt = feedNextRetryAt {
            let remaining = retryAt.timeIntervalSince(now())
            if remaining > 0 {
                guard sleep else { return false }
                let feedDelay = Duration.seconds(remaining)
                let targetDelay: Duration
                if let deviceDelay = deviceHistoryCooldownRemaining, deviceDelay < feedDelay {
                    targetDelay = deviceDelay
                } else {
                    targetDelay = feedDelay
                }
                let completed = await sleepOrWake(targetDelay, generation: loopGeneration)
                guard loopStillActive(loopGeneration) else { return false }
                if completed && targetDelay == feedDelay {
                    feedNextRetryAt = nil
                    if support == .offline {
                        needsSnapshot = true
                    }
                    publishUIState()
                }
                return true
            } else {
                feedNextRetryAt = nil
                if support == .offline {
                    needsSnapshot = true
                }
                publishUIState()
            }
        }

        guard let base = tunnelIdentityBase(localPort: port()) else {
            if !activePairing.isEmpty {
                if support != .offline {
                    support = .offline
                }
                needsSnapshot = true
                publishUIState()
            }
            return false
        }

        let stamp = beginRequest()
        if wantsProbe {
            await probe(base: base, ticket: stamp.ticket, epoch: stamp.epoch)
            return false
        }
        if wantsChanges {
            let pacing = await changes(
                base: base,
                generation: book.generation,
                since: book.feedRevision,
                ticket: stamp.ticket,
                epoch: stamp.epoch
            )
            if sleep && loopStillActive(loopGeneration) && verifiedScopeMatches(activePairing) {
                if case .fastEmpty = pacing {
                    _ = await sleepOrWake(.seconds(1), generation: loopGeneration)
                }
            }
            return true
        }
        return false
    }

    private func reconcilePairingTransition(
        _ state: DeviceHistoryPairingState,
        loopGeneration: UInt64?
    ) async -> PairingStepAction {
        switch state {
        case .unavailable:
            publishUIState()
            return .park

        case .unpaired:
            reconcileDeviceHistoryScope(.unpaired)
            if !activePairing.isEmpty {
                let clearOsIDs = clearActivePairingState(newScope: "")
                preferences.removeAll()
                presenter.removeRaw(clearOsIDs)
                await sweepAllOwnBanners()
                guard loopStillActive(loopGeneration) else { return .park }
                sweptUnpairedColdLaunch = true
            } else if !sweptUnpairedColdLaunch {
                sweptUnpairedColdLaunch = true
                preferences.removeAll()
                await sweepAllOwnBanners()
                guard loopStillActive(loopGeneration) else { return .park }
            }
            publishUIState()
            return .park

        case .unverified(let scope):
            reconcileDeviceHistoryScope(.unverified(scope))
            if !activePairing.isEmpty {
                let oldPairing = activePairing
                let clearOsIDs = clearActivePairingState(newScope: "")
                presenter.removeRaw(clearOsIDs)
                await sweepRemovedPairing(oldPairing)
                guard loopStillActive(loopGeneration) else { return .park }
            }
            publishUIState()
            return .park

        case .verified(let scope):
            guard !scope.isEmpty else {
                publishUIState()
                return .park
            }
            sweptUnpairedColdLaunch = false
            reconcileDeviceHistoryScope(.verified(scope))
            let currentLegacy = legacyPreferenceKey()
            migrateLegacyPreferenceIfNeeded(for: scope)
            if scope != activePairing {
                let oldPairing = activePairing
                let oldLegacy = activeLegacyPreferenceKey
                let keptPending = pendingOpen
                let clearOsIDs = clearActivePairingState(newScope: NoticeIdentifier.scope(for: scope))
                activePairing = scope
                activeLegacyPreferenceKey = currentLegacy
                if let keptPending, keptPending.scope == NoticeIdentifier.scope(for: scope) {
                    pendingOpen = NoticePendingOpen(
                        pairing: scope,
                        scope: keptPending.scope,
                        generation: keptPending.generation,
                        id: keptPending.id
                    )
                }
                if !oldPairing.isEmpty {
                    preferences.remove(pairing: oldPairing)
                    if let oldLegacy, !oldLegacy.isEmpty, oldLegacy != scope {
                        preferences.remove(pairing: oldLegacy)
                    }
                    presenter.removeRaw(clearOsIDs)
                    await sweepRemovedPairing(oldPairing)
                    guard loopStillActive(loopGeneration) else { return .park }
                }
            } else if activeLegacyPreferenceKey == nil, let currentLegacy {
                activeLegacyPreferenceKey = currentLegacy
            }
            preference = preferences.isOn(pairing: scope)
            publishUIState()
            return .active(scope)
        }
    }

    private func clearActivePairingState(newScope: String) -> [String] {
        var clearOsIDs: [String] = []
        if let step = runBook(.applyPairingChange(newScope: newScope)),
           case .pairing(let ids) = step.effect {
            clearOsIDs = ids
        } else {
            book = NoticeBook(pairingScope: newScope)
        }
        activePairing = ""
        activeLegacyPreferenceKey = nil
        preference = false
        epoch &+= 1
        support = .unknown
        needsSnapshot = true
        clearFeedBackoff()
        poisonedDetails = [:]
        poisonedSnapshotAttempts = [:]
        poisonedSnapshotIDs = []
        sweptDeniedColdLaunch = false
        pendingOpen = nil
        host = .empty
        syncHostVisibility()
        onPairingChanged?()
        hostPublisher?()
        return clearOsIDs
    }

    // MARK: - Probe & Snapshot Reconciliation

    private func probe(base: String, ticket: UInt64, epoch: UInt64) async {
        guard let listResult = await fetch(base: base, path: "/api/notifications?limit=50", ticket: ticket, epoch: epoch) else { return }
        guard verifiedScopeMatches(activePairing) else { return }
        let listDecoded = listResult.decodedBodyForBridge()
        let listOutcome = NoticeBridge.listProbe(
            status: listResult.httpStatusCode,
            body: listDecoded.text,
            bodyTruncated: listDecoded.truncated
        )
        let listMeta: NoticeListMeta
        switch listOutcome {
        case .needsReady(let meta):
            listMeta = meta
        case .older:
            support = .unsupported
            needsSnapshot = false
            clearFeedBackoff()
            publishUIState()
            return
        case .locked:
            noteLockedFailure()
            return
        case .denied:
            support = .journalDenied
            needsSnapshot = false
            clearFeedBackoff()
            publishUIState()
            return
        case .retry:
            noteTransientFeedFailure()
            return
        }

        guard let listText = listDecoded.text,
              let page = NoticeBridge.parseCollection(body: listText)
        else {
            noteTransientFeedFailure()
            return
        }

        guard let readyResult = await fetch(base: base, path: "/app/notifications/ready.json", ticket: ticket, epoch: epoch) else { return }
        guard accepts(ticket: ticket, epoch: epoch), verifiedScopeMatches(activePairing) else { return }
        let readyDecoded = readyResult.decodedBodyForBridge()
        switch NoticeBridge.readyProbe(
            listMeta: listMeta,
            status: readyResult.httpStatusCode,
            body: readyDecoded.text,
            bodyTruncated: readyDecoded.truncated
        ) {
        case .ready:
            break
        case .apiOnly:
            support = .apiOnly
            needsSnapshot = false
            clearFeedBackoff()
            publishUIState()
            return
        case .locked:
            noteLockedFailure()
            return
        case .denied:
            support = .journalDenied
            needsSnapshot = false
            clearFeedBackoff()
            publishUIState()
            return
        case .retry:
            noteTransientFeedFailure()
            return
        }

        let delivered = await presenter.ownIdentifiers()
        guard accepts(ticket: ticket, epoch: epoch), verifiedScopeMatches(activePairing) else { return }

        _ = runBook(.reconcileActiveOsIds(activeOsIDs: delivered))

        if !book.generation.isEmpty && book.generation != page.generation {
            clearGenerationTransientState()
        }

        let currentScope = NoticeIdentifier.scope(for: activePairing)
        var drop: [String] = []
        for identifier in delivered where NoticeIdentifier.isOwn(identifier) {
            guard let click = NoticeIdentifier.parse(identifier),
                  click.scope == currentScope,
                  click.generation == page.generation
            else {
                drop.append(identifier)
                continue
            }
            if book.generation.isEmpty || book.generation == page.generation {
                if let entry = book.entries[click.id] {
                    if !entry.outstanding {
                        drop.append(identifier)
                    }
                } else {
                    _ = runBook(.markPosted(id: click.id, osID: identifier, revision: nil))
                }
            }
        }

        // Advance previously-poisoned off-page items to `page.revision` before `apply_snapshot`
        // so multi-pass reconciliation converges without re-fetching them even across revision bumps.
        for id in poisonedSnapshotIDs {
            if let entry = book.entries[id], entry.outstanding, let osID = entry.osID {
                _ = runBook(.markPosted(id: id, osID: osID, revision: page.revision))
            }
        }

        guard let snapStep = runBook(.applySnapshot(
            page: page,
            lens: currentLens(),
            maxDetailChecks: Self.maxSnapshotDetailChecks
        )),
            case .snapshot(let clearOsIDs, let needDetailIDs, let morePending, let advanceCursor) = snapStep.effect
        else {
            noteTransientFeedFailure()
            return
        }

        presenter.removeRaw(clearOsIDs + drop)

        var allReconciled = true
        var hadTransientError = false
        for id in needDetailIDs {
            guard !Task.isCancelled,
                  accepts(ticket: ticket, epoch: epoch),
                  verifiedScopeMatches(activePairing),
                  book.generation == page.generation
            else {
                return
            }
            switch await fetchDetail(base: base, id: id, ticket: ticket, epoch: epoch) {
            case .gone:
                if let step = runBook(.applyMissing(
                    id: id,
                    expectedGeneration: page.generation,
                    revision: page.revision,
                    lens: currentLens()
                )),
                   case .item(_, let clearID, _) = step.effect,
                   let clearID {
                    presenter.removeRaw([clearID])
                }
                poisonedSnapshotAttempts.removeValue(forKey: id)

            case .detail(let detail):
                if detail.generation != page.generation {
                    needsSnapshot = true
                    clearGenerationTransientState()
                    publishUIState()
                    return
                }
                if let step = runBook(.applyDetail(
                    detail: detail,
                    arrival: .catchUp,
                    changeAlert: false,
                    changeRevision: page.revision,
                    lens: currentLens()
                )),
                   case .item(_, let clearID, _) = step.effect,
                   let clearID {
                    presenter.removeRaw([clearID])
                }
                poisonedSnapshotAttempts.removeValue(forKey: id)

            case .permanentSkip:
                markSnapshotDetailPoisoned(id: id, revision: page.revision)

            case .malformed:
                let attempts = (poisonedSnapshotAttempts[id] ?? 0) + 1
                if attempts >= Self.maxPoisonDetailAttempts {
                    Logger.general.error("Skipping malformed snapshot notice detail after 3 attempts")
                    markSnapshotDetailPoisoned(id: id, revision: page.revision)
                } else {
                    poisonedSnapshotAttempts[id] = attempts
                    allReconciled = false
                    hadTransientError = true
                }

            case .locked:
                noteLockedFailure()
                return

            case .denied:
                support = .journalDenied
                needsSnapshot = false
                clearFeedBackoff()
                publishUIState()
                return

            case .retry:
                allReconciled = false
                hadTransientError = true
            }
        }

        guard !Task.isCancelled, accepts(ticket: ticket, epoch: epoch), verifiedScopeMatches(activePairing) else { return }

        support = .ready
        if !morePending && allReconciled {
            if let adv = advanceCursor {
                _ = runBook(.advanceCursor(revision: adv))
            }
            needsSnapshot = false
            clearFeedBackoff()
            deviceHistoryNextRetryAt = nil
            deviceHistoryFailureCount = 0
        } else {
            needsSnapshot = true
            if hadTransientError {
                scheduleFeedBackoff(minMs: Self.feedBackoffMinMs)
            }
        }

        dropStalePending()
        syncHostVisibility()
        publishUIState()
        hostPublisher?()
        _ = deliverPending()
    }

    private func markSnapshotDetailPoisoned(id: String, revision: UInt64) {
        poisonedSnapshotAttempts.removeValue(forKey: id)
        poisonedSnapshotIDs.insert(id)
        if let osID = book.entries[id]?.osID {
            _ = runBook(.markPosted(id: id, osID: osID, revision: revision))
        }
    }

    // MARK: - Changes Long-Poll & Detail Reconciliation

    private enum ChangesPacing {
        case none
        case fastEmpty
    }

    private func changes(
        base: String,
        generation: String,
        since: UInt64,
        ticket: UInt64,
        epoch: UInt64
    ) async -> ChangesPacing {
        let started = ContinuousClock.now
        let path = NoticeRequestBuilder.changesPath(generation: generation, since: since)
        guard let result = await fetch(base: base, path: path, ticket: ticket, epoch: epoch) else { return .none }
        guard accepts(ticket: ticket, epoch: epoch), verifiedScopeMatches(activePairing) else { return .none }

        if result.failed || result.status != 200 {
            let decoded = result.decodedBodyForBridge()
            switch NoticeBridge.listProbe(
                status: result.httpStatusCode,
                body: decoded.text,
                bodyTruncated: decoded.truncated
            ) {
            case .older:
                support = .unsupported
                needsSnapshot = false
                clearFeedBackoff()
                publishUIState()
            case .locked:
                noteLockedFailure()
            case .denied:
                support = .journalDenied
                needsSnapshot = false
                clearFeedBackoff()
                publishUIState()
            case .retry, .needsReady:
                noteTransientFeedFailure()
            }
            return .none
        }

        let decoded = result.decodedBodyForBridge()
        guard !decoded.truncated,
              let text = decoded.text,
              let batch = NoticeBridge.parseChanges(body: text)
        else {
            scheduleFeedBackoff(minMs: Self.feedBackoffMinMs)
            publishUIState()
            return .none
        }

        guard let step = runBook(.applyChanges(batch: batch, lens: currentLens())),
              case .changes(let needResnapshot, let clearOsIDs, _, let fetchDetails, let advanceCursor) = step.effect
        else {
            scheduleFeedBackoff(minMs: Self.feedBackoffMinMs)
            publishUIState()
            return .none
        }

        presenter.removeRaw(clearOsIDs)

        if needResnapshot {
            if book.generation.isEmpty {
                clearGenerationTransientState()
            }
            needsSnapshot = true
            syncHostVisibility()
            publishUIState()
            hostPublisher?()
            return .none
        }

        let currentPairing = activePairing
        let currentGeneration = book.generation
        var holdCursor = false

        for fetch in fetchDetails {
            guard !Task.isCancelled,
                  accepts(ticket: ticket, epoch: epoch),
                  verifiedScopeMatches(currentPairing),
                  activePairing == currentPairing,
                  book.generation == currentGeneration
            else {
                return .none
            }

            switch await fetchDetail(base: base, id: fetch.id, ticket: ticket, epoch: epoch) {
            case .gone:
                if let missing = runBook(.applyMissing(
                    id: fetch.id,
                    expectedGeneration: currentGeneration,
                    revision: fetch.revision,
                    lens: currentLens()
                )),
                   case .item(_, let clearID, _) = missing.effect,
                   let clearID {
                    presenter.removeRaw([clearID])
                }
                poisonedDetails.removeValue(forKey: fetch.id)

            case .permanentSkip:
                poisonedDetails.removeValue(forKey: fetch.id)

            case .malformed:
                let prev = poisonedDetails[fetch.id]
                let attempts = (prev?.revision == fetch.revision) ? (prev!.attempts + 1) : 1
                if attempts >= Self.maxPoisonDetailAttempts {
                    Logger.general.error("Skipping malformed notice detail after 3 attempts")
                    poisonedDetails.removeValue(forKey: fetch.id)
                } else {
                    poisonedDetails[fetch.id] = (revision: fetch.revision, attempts: attempts)
                    holdCursor = true
                }

            case .locked:
                noteLockedFailure()
                return .none

            case .denied:
                support = .journalDenied
                needsSnapshot = false
                clearFeedBackoff()
                publishUIState()
                return .none

            case .retry:
                holdCursor = true

            case .detail(let detail):
                if detail.generation != currentGeneration {
                    needsSnapshot = true
                    clearGenerationTransientState()
                    publishUIState()
                    return .none
                }

                // Refresh live authorization after the long-poll and detail fetch so
                // permission revoked mid-wait stops posting.
                let livePermission = await authorization()
                guard !Task.isCancelled,
                      accepts(ticket: ticket, epoch: epoch),
                      verifiedScopeMatches(currentPairing),
                      activePairing == currentPairing,
                      book.generation == currentGeneration
                else {
                    return .none
                }
                applyPermission(livePermission)

                guard let itemStep = runBook(.applyDetail(
                    detail: detail,
                    arrival: .live,
                    changeAlert: fetch.alert,
                    changeRevision: fetch.revision,
                    lens: currentLens()
                )),
                    case .item(_, let clearID, let shouldPost) = itemStep.effect
                else {
                    holdCursor = true
                    continue
                }
                if let clearID {
                    presenter.removeRaw([clearID])
                }
                guard shouldPost else {
                    poisonedDetails.removeValue(forKey: fetch.id)
                    continue
                }

                if isForeground {
                    let visible = await sampledVisibleID()
                    guard !Task.isCancelled,
                          accepts(ticket: ticket, epoch: epoch),
                          verifiedScopeMatches(currentPairing),
                          activePairing == currentPairing,
                          book.generation == currentGeneration
                    else {
                        return .none
                    }
                    if visible == fetch.id {
                        _ = runBook(.applyDetail(
                            detail: detail,
                            arrival: .live,
                            changeAlert: fetch.alert,
                            changeRevision: fetch.revision,
                            lens: currentLens(foregroundNoticeID: visible)
                        ))
                        poisonedDetails.removeValue(forKey: fetch.id)
                        continue
                    }
                }

                guard preference && permission.allowsPost else {
                    _ = runBook(.applyLens(lens: currentLens()))
                    continue
                }

                let osID = NoticeIdentifier.make(pairing: currentPairing, generation: currentGeneration, id: fetch.id)
                let posted = await presenter.post(
                    pairing: currentPairing,
                    generation: currentGeneration,
                    id: fetch.id,
                    title: detail.title,
                    sound: permission == .authorized
                )
                guard !Task.isCancelled,
                      accepts(ticket: ticket, epoch: epoch),
                      verifiedScopeMatches(currentPairing),
                      activePairing == currentPairing,
                      book.generation == currentGeneration
                else {
                    if posted { presenter.removeRaw([osID]) }
                    return .none
                }
                if posted && (!preference || !permission.allowsPost) {
                    presenter.removeRaw([osID])
                    applyOfflineLensClear()
                    continue
                }
                if posted {
                    _ = runBook(.markPosted(id: fetch.id, osID: osID, revision: fetch.revision))
                    poisonedDetails.removeValue(forKey: fetch.id)
                } else {
                    holdCursor = true
                }
            }
        }

        guard !Task.isCancelled,
              accepts(ticket: ticket, epoch: epoch),
              verifiedScopeMatches(currentPairing),
              activePairing == currentPairing,
              book.generation == currentGeneration
        else {
            return .none
        }

        if holdCursor {
            scheduleFeedBackoff(minMs: Self.feedBackoffMinMs)
            publishUIState()
            return .none
        }

        if let adv = advanceCursor {
            _ = runBook(.advanceCursor(revision: adv))
        }
        clearFeedBackoff()
        publishUIState()
        if batch.items.isEmpty && ContinuousClock.now - started < .milliseconds(250) {
            return .fastEmpty
        }
        return .none
    }

    private enum DetailFetchOutcome {
        case detail(NoticeDetail)
        case gone
        case permanentSkip
        case malformed
        case locked
        case denied
        case retry
    }

    private func fetchDetail(base: String, id: String, ticket: UInt64, epoch: UInt64) async -> DetailFetchOutcome {
        guard NoticeID.isItem(id) else { return .gone }
        let currentPairing = activePairing
        let currentGeneration = book.generation
        guard !currentGeneration.isEmpty else { return .retry }
        guard let result = await fetch(base: base, path: "/api/notifications/\(id)", ticket: ticket, epoch: epoch) else {
            return .retry
        }
        guard verifiedScopeMatches(currentPairing),
              activePairing == currentPairing,
              book.generation == currentGeneration,
              accepts(ticket: ticket, epoch: epoch)
        else {
            return .retry
        }
        if result.status == 404 || result.status == 410 {
            return .gone
        }
        if result.status == 400 || result.status == 422 {
            return .permanentSkip
        }
        if result.failed || result.status != 200 {
            let decoded = result.decodedBodyForBridge()
            switch NoticeBridge.listProbe(
                status: result.httpStatusCode,
                body: decoded.text,
                bodyTruncated: decoded.truncated
            ) {
            case .locked:
                return .locked
            case .denied:
                return .denied
            case .older, .retry, .needsReady:
                return .retry
            }
        }
        let decoded = result.decodedBodyForBridge()
        guard !decoded.truncated,
              let text = decoded.text,
              let detail = NoticeBridge.parseDetail(body: text, expectedID: id)
        else {
            return .malformed
        }
        return .detail(detail)
    }

    // MARK: - Device History Flush

    private func reconcileDeviceHistoryScope(_ state: DeviceHistoryPairingState) {
        let nextScope: String?
        switch state {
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
        if lastReconciledDeviceHistoryState != state {
            lastReconciledDeviceHistoryState = state
            deviceHistory?.reconcile(pairingState: state)
        }
    }

    private func flushDeviceHistory(loopGeneration: UInt64?) async {
        guard let coordinator = deviceHistory else { return }
        await coordinator.ensureLoaded()
        guard loopStillActive(loopGeneration) else { return }

        let maxIterations = NoticeDeviceHistorySnapshot.maxPending * 2
        for _ in 0..<maxIterations {
            guard loopStillActive(loopGeneration), !deviceHistoryUnsupported else { return }
            if let retryAt = deviceHistoryNextRetryAt, now() < retryAt { return }

            let state = pairingState()
            reconcileDeviceHistoryScope(state)
            guard case .verified(let scope) = state else { return }
            guard let livePort = port(),
                  let base = tunnelIdentityBase(localPort: livePort)
            else {
                return
            }
            guard let entry = coordinator.pendingNotices(for: .verified(scope)).first else { return }
            guard let body = entry.wirePayload() else {
                let followUp = await coordinator.completePost(
                    eventID: entry.eventID,
                    sentRead: entry.read,
                    pairingScope: scope,
                    outcome: .permanentDrop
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
                  pairingState() == .verified(scope),
                  port() == livePort
            else {
                if loopStillActive(loopGeneration) {
                    reconcileDeviceHistoryScope(pairingState())
                }
                return
            }

            let decoded = result.decodedBodyForBridge()
            let outcome = NoticeBridge.devicePost(
                status: result.httpStatusCode,
                body: decoded.truncated ? nil : decoded.text
            )
            switch outcome {
            case .synced, .deleted, .permanentDrop:
                let followUp = await coordinator.completePost(
                    eventID: entry.eventID,
                    sentRead: sentRead,
                    pairingScope: scope,
                    outcome: outcome
                )
                switch followUp {
                case .continueQueue, .retryReadPromotion:
                    deviceHistoryFailureCount = 0
                    deviceHistoryNextRetryAt = nil
                    publishUIState()
                    continue
                case .stopFlush:
                    scheduleDeviceHistoryBackoff()
                    return
                }

            case .olderJournal:
                deviceHistoryUnsupported = true
                deviceHistoryFailureCount = 0
                deviceHistoryNextRetryAt = nil
                publishUIState()
                return

            case .retry:
                scheduleDeviceHistoryBackoff()
                return
            }
        }
    }

    private func resetDeviceHistoryHold() {
        deviceHistoryFlushGeneration &+= 1
        deviceHistoryUnsupported = false
        deviceHistoryFailureCount = 0
        deviceHistoryNextRetryAt = nil
        publishUIState()
    }

    private func scheduleDeviceHistoryBackoff() {
        deviceHistoryFailureCount &+= 1
        let delayMs = NoticeBridge.backoffMs(
            consecutiveErrors: deviceHistoryFailureCount,
            minMs: Self.deviceHistoryBackoffMinMs,
            maxMs: Self.deviceHistoryBackoffMaxMs
        )
        deviceHistoryNextRetryAt = now().addingTimeInterval(Double(delayMs) / 1000.0)
        publishUIState()
    }

    // MARK: - Helpers

    @discardableResult
    private func runBook(_ command: NoticeBookCommand) -> NoticeBookStepResult? {
        guard let step = NoticeBridge.bookStep(book: book, command: command) else {
            Logger.general.error("Notice book_step failed closed")
            return nil
        }
        book = step.book
        return step
    }

    private func currentLens(foregroundNoticeID: String? = nil) -> NoticeLens {
        NoticeLens(
            permission: permission.allowsPost,
            preference: preference,
            foregroundNoticeID: foregroundNoticeID,
            historyVisible: false
        )
    }

    private func applyOfflineLensClear() {
        if let step = runBook(.applyLens(lens: currentLens())),
           case .lens(let clearOsIDs) = step.effect {
            presenter.removeRaw(clearOsIDs)
        }
        if book.generation.isEmpty {
            sweepAllOwnBannersDetached()
        }
    }

    private func beginRequest() -> (ticket: UInt64, epoch: UInt64) {
        ticket &+= 1
        return (ticket, epoch)
    }

    private func accepts(ticket: UInt64, epoch: UInt64) -> Bool {
        self.ticket == ticket && self.epoch == epoch
    }

    private func verifiedScopeMatches(_ expected: String) -> Bool {
        guard !expected.isEmpty, case .verified(let live) = pairingState() else { return false }
        return live == expected
    }

    private func migrateLegacyPreferenceIfNeeded(for scope: String) {
        guard let legacy = legacyPreferenceKey(), !legacy.isEmpty, legacy != scope else { return }
        preferences.migrate(from: legacy, to: scope)
    }

    private func clearFeedBackoff() {
        consecutiveErrors = 0
        feedNextRetryAt = nil
    }

    private func scheduleFeedBackoff(minMs: UInt64) {
        consecutiveErrors &+= 1
        let delayMs = NoticeBridge.backoffMs(
            consecutiveErrors: consecutiveErrors,
            minMs: minMs,
            maxMs: Self.feedBackoffMaxMs
        )
        feedNextRetryAt = now().addingTimeInterval(Double(delayMs) / 1000.0)
    }

    private func noteLockedFailure() {
        support = .locked
        needsSnapshot = true
        scheduleFeedBackoff(minMs: Self.lockedBackoffMinMs)
        publishUIState()
    }

    private func noteTransientFeedFailure() {
        if support == .unknown || support == .ready {
            support = .offline
            needsSnapshot = true
        }
        scheduleFeedBackoff(minMs: Self.feedBackoffMinMs)
        publishUIState()
    }

    private func wakeForLocalUnlockIfNeeded() {
        var shouldWake = false
        if support == .locked {
            support = .unknown
            needsSnapshot = true
            clearFeedBackoff()
            shouldWake = true
        }
        if deviceHistoryNextRetryAt != nil {
            deviceHistoryNextRetryAt = nil
            deviceHistoryFailureCount = 0
            shouldWake = true
        }
        if shouldWake && running {
            wakeLoop()
        }
    }

    private func clearGenerationTransientState() {
        poisonedDetails = [:]
        poisonedSnapshotAttempts = [:]
        poisonedSnapshotIDs = []
        clearPendingIntent()
        hostPublisher?()
    }

    private func clearPendingIntent() {
        guard pendingOpen != nil || host.intent != nil || host.id != nil else { return }
        pendingOpen = nil
        host.intent = nil
        host.id = nil
    }

    private func dropStalePending() {
        guard let pending = pendingOpen else { return }
        guard let pendingGeneration = pending.generation,
              !pendingGeneration.isEmpty,
              !pending.scope.isEmpty,
              NoticeID.isItem(pending.id)
        else {
            clearPendingIntent()
            return
        }
        if activePairing.isEmpty { return }
        guard pending.scope == NoticeIdentifier.scope(for: activePairing) else {
            clearPendingIntent()
            return
        }
        if pending.pairing != activePairing {
            pendingOpen?.pairing = activePairing
        }
        if !book.generation.isEmpty, book.generation != pendingGeneration {
            clearPendingIntent()
        }
    }

    private func armPendingIntent() {
        guard let pending = pendingOpen else { return }
        if host.intent == nil {
            host.intent = NoticeID.nonce()
        }
        host.id = pending.id
    }

    private func syncHostVisibility() {
        host.visible = isForeground
    }

    private func publishVisibility() {
        let visible = isForeground
        let changed = host.visible != visible
        syncHostVisibility()
        if changed {
            hostPublisher?()
        }
    }

    private func publishUIState() {
        let verifiedScope: String?
        if case .verified(let scope) = pairingState(), !scope.isEmpty {
            verifiedScope = scope
        } else {
            verifiedScope = nil
        }
        let matchesActive = verifiedScope != nil && verifiedScope == activePairing
        let effectivePairing = verifiedScope ?? ""
        let effectiveSupport: NoticeSupport = matchesActive ? support : .unknown
        let effectivePref: Bool
        if matchesActive {
            effectivePref = preference
        } else if let verifiedScope {
            effectivePref = preferences.isOn(pairing: verifiedScope)
        } else {
            effectivePref = false
        }
        let next = NoticeUIState(
            pairing: effectivePairing,
            support: effectiveSupport,
            preferenceOn: effectivePref,
            screenLocked: screenLocked,
            covered: covered,
            hasGeneration: matchesActive && !book.generation.isEmpty,
            deviceHistoryUnsupported: matchesActive && deviceHistoryUnsupported,
            deviceHistoryNeedsRetry: matchesActive && !deviceHistoryUnsupported && deviceHistoryNextRetryAt != nil
        )
        if next != uiState {
            uiState = next
        }
    }

    private func fetch(base: String, path: String, ticket: UInt64, epoch: UInt64) async -> NoticeHTTPResult? {
        guard accepts(ticket: ticket, epoch: epoch) else { return nil }
        guard let request = NoticeRequestBuilder.get(base: base, path: path),
              NoticeRequestBuilder.isPrepared(request)
        else {
            return nil
        }
        let result = await transport.get(request)
        guard !Task.isCancelled, accepts(ticket: ticket, epoch: epoch) else { return nil }
        return result
    }

    private func sampledVisibleID() async -> String? {
        guard isForeground, let visibleNoticeID else { return nil }
        guard let visible = await visibleNoticeID(), isForeground, NoticeID.isItem(visible) else { return nil }
        return visible
    }

    /// Sweeps all own Notification Center banners in an unstructured task so cancelling
    /// the active loop task on a concurrent route/pairing change cannot drop cleanup mid-XPC await.
    private func sweepAllOwnBanners() async {
        let sweepPresenter = presenter
        let sweep = Task { @MainActor in
            let own = await sweepPresenter.ownIdentifiers()
            if !own.isEmpty {
                sweepPresenter.removeRaw(own)
            }
        }
        await sweep.value
    }

    private func sweepAllOwnBannersDetached() {
        let sweepPresenter = presenter
        Task { @MainActor in
            let own = await sweepPresenter.ownIdentifiers()
            if !own.isEmpty {
                sweepPresenter.removeRaw(own)
            }
        }
    }

    private func sweepRemovedPairing(_ oldPairing: String) async {
        let oldScope = NoticeIdentifier.scope(for: oldPairing)
        let sweepPresenter = presenter
        let sweep = Task { @MainActor [weak self] in
            let own = await sweepPresenter.ownIdentifiers()
            let stale: [String]
            if let self {
                if self.activePairing.isEmpty {
                    stale = own
                } else {
                    let liveScope = NoticeIdentifier.scope(for: self.activePairing)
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
