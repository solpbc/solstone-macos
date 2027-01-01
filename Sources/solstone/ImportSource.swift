// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import Foundation
import Observation
import ImportArchiveBridge
import UniformTypeIdentifiers

/// Holds `NotificationCenter` observer tokens so `deinit` removes them cleanly without touching `@MainActor`.
private final class ImportObserverBag: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(NotificationCenter, NSObjectProtocol)] = []

    var isEmpty: Bool { lock.withLock { entries.isEmpty } }

    func add(_ token: NSObjectProtocol, on center: NotificationCenter) {
        lock.withLock { entries.append((center, token)) }
    }

    func removeAll() {
        let current: [(NotificationCenter, NSObjectProtocol)] = lock.withLock {
            defer { entries.removeAll() }
            return entries
        }
        for (center, token) in current {
            center.removeObserver(token)
        }
    }

    deinit { removeAll() }
}

/// Import on this Mac. The engine decides; this runs its loop and publishes the snapshot the
/// shell draws.
@MainActor @Observable
final class ImportSource {
    private(set) var snapshot = ImportSnapshot()
    private(set) var discovery = ImportDiscoveryState()
    private(set) var takeoutPhotosData = Data()
    @ObservationIgnored private var discoveryDirectory: URL?
    @ObservationIgnored private var discoveryLoop: Task<Void, Never>?
    @ObservationIgnored private var discoveryLoopGeneration: UInt64 = 0
    @ObservationIgnored private var discoveryPoll: Task<Void, Never>?
    @ObservationIgnored private var discoveryLocked = false
    @ObservationIgnored private var discoveryPair = ""
    @ObservationIgnored private var discoveryGeneration: UInt64 = 0
    @ObservationIgnored private var discoveryStore: PairingCredentialStore?
    @ObservationIgnored private var discoveryJobs = 0
    @ObservationIgnored private var photosRunning = false
    @ObservationIgnored var openTakeoutReview: (@MainActor (String) -> Void)?
    @ObservationIgnored private var photosReady = false
    @ObservationIgnored private var photosUnavailable = "service_unavailable"
    private static weak var liveDiscovery: ImportSource?
    private(set) var appleNotesState = AppleNotesImportState.idle

    private let engine: ImportEngine
    private let facts: @MainActor () -> ImportFacts
    private let serverURL: @Sendable () async -> String?
    private let runsLoop: Bool
    private let retrySleep: @Sendable (Duration) async throws -> Void
    private let appleNotesBackend: any AppleNotesBackend
    private let appleNotesCursorStore: AppleNotesCursorStore
    private let appleNotesStagingDirectory: URL
    private let transferActivity: TransferActivityTracker?
    private var appleNotesTask: Task<Void, Never>?
    private var appleNotesCancelFlag: AppleNotesCancelFlag?
    private var activeAppleNotesRunID: UUID?
    @ObservationIgnored private let workspaceCenter: NotificationCenter
    @ObservationIgnored private let observers = ImportObserverBag()
    @ObservationIgnored private let worker = FolderSyncWorker()
    private var deliveryTask: Task<Void, Never>?
    private var retryWakeTask: Task<Void, Never>?
    private var sleepTransitionTask: Task<Void, Never>?
    private var progressRefreshTask: Task<Void, Never>?
    private var progressRefreshDirty = false
    @ObservationIgnored private var shutdownTask: Task<Void, Never>?
    private var isShutDown = false

    static let idlePollInterval: TimeInterval = 15
    /// Covers the `1..60s ±20%` resumable chunk retry ladder (up to 72s) with exact timer wakes.
    static let maxPreciseRetryWakeDelay: TimeInterval = 75

    init(
        engine: ImportEngine,
        facts: @escaping @MainActor () -> ImportFacts,
        serverURL: @escaping @Sendable () async -> String?,
        runsLoop: Bool = true,
        retrySleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        appleNotesBackend: any AppleNotesBackend = LiveAppleNotesBackend(),
        appleNotesDirectory: URL? = nil,
        transferActivity: TransferActivityTracker? = nil
    ) {
        self.engine = engine
        self.facts = facts
        self.serverURL = serverURL
        self.runsLoop = runsLoop
        self.retrySleep = retrySleep
        self.workspaceCenter = workspaceCenter
        self.appleNotesBackend = appleNotesBackend
        let baseDir = appleNotesDirectory ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("solstone-apple-notes-\(UUID().uuidString)", isDirectory: true)
        self.appleNotesCursorStore = AppleNotesCursorStore(directory: baseDir)
        self.appleNotesStagingDirectory = baseDir.appendingPathComponent("staging", isDirectory: true)
        self.transferActivity = transferActivity
    }

    static func make(
        appSupportDirectory: URL,
        resolver: HomeBaseURLResolver,
        facts: @escaping @MainActor () -> ImportFacts,
        credentialStore: PairingCredentialStore? = nil,
        sourceTotals: SourceTotals? = nil,
        reportDelivery: @escaping @Sendable (String) async -> Void = { _ in },
        reportPairingRefused: @escaping @Sendable (String) async -> Void = { _ in },
        transferActivity: TransferActivityTracker? = nil
    ) -> ImportSource {
        let importDir = appSupportDirectory.appendingPathComponent("Solstone/import", isDirectory: true)
        let source = ImportSource(
            engine: ImportEngine(
                directory: importDir,
                transport: ImportLiveTransport(transferActivity: transferActivity),
                sourceTotals: sourceTotals,
                onDelivered: reportDelivery,
                onPairingRefused: reportPairingRefused
            ),
            facts: facts,
            serverURL: {
                guard case .url(let url) = await resolver.resolve() else { return nil }
                return url
            },
            appleNotesDirectory: importDir,
            transferActivity: transferActivity
        )
        source.discoveryStore = credentialStore
        source.discoveryDirectory = appSupportDirectory.appendingPathComponent("Solstone/local-import", isDirectory: true)
        return source
    }

    func start() async {
        guard !isShutDown else { return }
        // Sweep orphaned temporary Apple Notes staging archives from any interrupted prior run.
        if appleNotesTask == nil,
           let leftovers = try? FileManager.default.contentsOfDirectory(
               at: appleNotesStagingDirectory,
               includingPropertiesForKeys: nil
           ) {
            for item in leftovers {
                try? FileManager.default.removeItem(at: item)
            }
        }
        await startWorkers(launch: true, isCurrent: { true })
    }

    func resumeAfterFailedUpdate(isCurrent: @MainActor () -> Bool) async {
        guard let stopping = shutdownTask else { return }
        await stopping.value
#if DEBUG || SOLSTONE_TEST_SUPPORT
        afterShutdownForTesting?()
#endif
        guard shutdownTask == stopping, isCurrent() else { return }
        shutdownTask = nil
        switch appleNotesState {
        case .reading, .packaging: appleNotesState = .idle
        default: break
        }
        isShutDown = false
        await startWorkers(launch: false, isCurrent: isCurrent)
    }

    private func startWorkers(launch: Bool, isCurrent: @MainActor () -> Bool) async {
        installSleepObservers()
        startDiscovery(launch: launch)
        await engine.setProgressHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleProgressRefresh()
            }
        }
        guard !isShutDown, isCurrent() else { return }
        await refresh(sending: false)
        guard !isShutDown, isCurrent() else { return }
        await reconcileNow()
        guard runsLoop, !isShutDown, isCurrent() else { return }
        worker.start { [weak self] () -> FolderSyncSchedule in
            guard let self, !self.isShutDown else { return .stop }
            let isBusy = await self.isDeliveryBusy()
            if isBusy {
                await self.refresh(sending: false)
            } else {
                await self.startDeliveryIfNeededOrRefresh()
            }
            if self.hasActiveReadyToReview {
                await self.reconcileNow()
            }
            return await self.nextWorkerSchedule()
        }
    }

    private func isDeliveryBusy() async -> Bool {
        if deliveryTask != nil { return true }
        return await engine.isRunning
    }

    private func isEngineActive() async -> Bool {
        if deliveryTask != nil { return true }
        if await engine.isRunning { return true }
        return await engine.isReconciling
    }

    private var hasActiveReadyToReview: Bool {
        snapshot.rows.contains { $0.kind == .readyToReview }
    }

    private func nextWorkerSchedule() async -> FolderSyncSchedule {
        guard !isShutDown else { return .stop }
        if await isDeliveryBusy() {
            return .after(.seconds(1))
        }
        if snapshot.countsAsWaiting > 0 || hasActiveReadyToReview {
            return .after(.seconds(Int(Self.idlePollInterval)))
        }
        return .park
    }

    private func resolveLiveFacts(
        requireUnpausedForDelivery: Bool = false
    ) async -> (facts: ImportFacts, serverURLResolved: Bool, changedDuringAwait: Bool) {
        let before = facts()
        guard before.paired && before.markConfirmed && !before.pairingRefused,
              !requireUnpausedForDelivery || !before.syncPaused else {
            return (before, false, false)
        }
        let url = await serverURL()
        let after = facts()
        let unchanged = after.paired == before.paired
            && after.markConfirmed == before.markConfirmed
            && after.pairingRefused == before.pairingRefused
            && after.instance == before.instance
            && (!requireUnpausedForDelivery || after.syncPaused == before.syncPaused)
        if unchanged {
            var bound = after
            bound.serverURL = url
            return (bound, true, false)
        }
        return (after, false, true)
    }

    private func startDeliveryIfNeededOrRefresh() async {
        guard !Task.isCancelled, !isShutDown else { return }
        let probe = facts()
        syncDiscoveryPairIfNeeded()
        let eligible = await engine.hasEligibleDeliveryItems(for: probe)
        guard !Task.isCancelled, !isShutDown else { return }
        guard eligible else {
            await refresh(sending: false)
            return
        }
        let postProbe = facts()
        let probeMatches = postProbe.paired == probe.paired
            && postProbe.markConfirmed == probe.markConfirmed
            && postProbe.pairingRefused == probe.pairingRefused
            && postProbe.instance == probe.instance
            && postProbe.syncPaused == probe.syncPaused
        guard probeMatches else {
            let next = await engine.snapshot(postProbe, serverURLResolved: false)
            if snapshot != next {
                snapshot = next
            }
            if runsLoop && !isShutDown {
                worker.wake()
            }
            return
        }
        let resolved = await resolveLiveFacts(requireUnpausedForDelivery: true)
        guard !Task.isCancelled, !isShutDown else { return }
        if resolved.changedDuringAwait {
            let next = await engine.snapshot(resolved.facts, serverURLResolved: false)
            if snapshot != next {
                snapshot = next
            }
            if runsLoop && !isShutDown {
                worker.wake()
            }
            return
        }
        guard resolved.serverURLResolved, let resolvedURL = resolved.facts.serverURL, !resolvedURL.isEmpty else {
            let next = await engine.snapshot(resolved.facts, serverURLResolved: resolved.serverURLResolved)
            if snapshot != next {
                snapshot = next
            }
            return
        }
        guard deliveryTask == nil else {
            await refresh(sending: false)
            return
        }
        let deliveryFacts = resolved.facts
        deliveryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runDelivery(with: deliveryFacts)
            self.deliveryTask = nil
            if !self.isShutDown {
                self.worker.wake()
            }
        }
        await Task.yield()
    }

    private func runDelivery(with initialFacts: ImportFacts) async {
        guard !Task.isCancelled, !isShutDown else { return }
        let live = facts()
        guard live.paired == initialFacts.paired,
              live.markConfirmed == initialFacts.markConfirmed,
              live.pairingRefused == initialFacts.pairingRefused,
              live.instance == initialFacts.instance,
              live.syncPaused == initialFacts.syncPaused else {
            let next = await engine.snapshot(live, serverURLResolved: false)
            if snapshot != next {
                snapshot = next
            }
            return
        }
        retryWakeTask?.cancel()
        retryWakeTask = nil
        let next = await engine.tick(initialFacts, liveFacts: facts)
        guard !Task.isCancelled, !isShutDown else { return }
        if snapshot != next {
            snapshot = next
        }
        let postProbe = facts()
        if postProbe.paired && postProbe.markConfirmed && !postProbe.pairingRefused && !postProbe.syncPaused {
            if await engine.hasPendingDeliveryItems(for: postProbe) {
                let resolved = await resolveLiveFacts(requireUnpausedForDelivery: true)
                if !resolved.changedDuringAwait, resolved.serverURLResolved {
                    await scheduleRetryWakeIfNeeded(for: resolved.facts)
                }
            }
        }
    }

    internal var workerLastScheduleForTesting: FolderSyncSchedule? { worker.lastScheduleForTesting }
    internal var workerTurnCountForTesting: Int { worker.turnCountForTesting }
    internal var hasActiveDiscoveryLoopForTesting: Bool { discoveryLoop != nil }
    internal var discoveryLoopGenerationForTesting: UInt64 { discoveryLoopGeneration }
    @ObservationIgnored internal var discoveryInvokerForTesting: (@Sendable (Data) -> Data)?
    internal func synchronizePairForTesting() { synchronizePair() }

#if DEBUG || SOLSTONE_TEST_SUPPORT
    @ObservationIgnored var afterShutdownForTesting: (() -> Void)?
    var stoppedForTesting: Bool { isShutDown }

    /// For renders: show this snapshot instead of the engine's.
    func showForSnapshot(_ snapshot: ImportSnapshot) { self.snapshot = snapshot }
    func setTakeoutPhotosDataForTesting(_ data: Data) { self.takeoutPhotosData = data }
#endif

    func shutdown() {
        isShutDown = true
        discoveryLoop?.cancel()
        discoveryLoop = nil
        discoveryPoll?.cancel()
        discoveryPoll = nil
        if Self.liveDiscovery === self { Self.liveDiscovery = nil }
        appleNotesCancelFlag?.cancel()
        appleNotesCancelFlag = nil
        activeAppleNotesRunID = nil
        appleNotesTask?.cancel()
        appleNotesTask = nil
        worker.stop()
        // The cancelled delivery keeps its slot until its own completion wakes the worker.
        deliveryTask?.cancel()
        retryWakeTask?.cancel()
        retryWakeTask = nil
        sleepTransitionTask?.cancel()
        sleepTransitionTask = nil
        progressRefreshTask?.cancel()
        progressRefreshTask = nil
        progressRefreshDirty = false
        removeSleepObservers()
        let engine = self.engine
        shutdownTask = Task { await engine.shutdown() }
    }

    private func scheduleProgressRefresh() {
        guard !isShutDown else { return }
        progressRefreshDirty = true
        guard progressRefreshTask == nil else { return }
        progressRefreshTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, !self.isShutDown, self.progressRefreshDirty {
                self.progressRefreshDirty = false
                await self.refresh(sending: false)
            }
            self?.progressRefreshTask = nil
        }
    }

    private func installSleepObservers() {
        guard observers.isEmpty else { return }
        let willSleep = workspaceCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.enqueueSleepTransition { source in
                    await source.handleWillSleep()
                }
            }
        }
        let didWake = workspaceCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.enqueueSleepTransition { source in
                    await source.handleDidWake()
                }
            }
        }
        observers.add(willSleep, on: workspaceCenter)
        observers.add(didWake, on: workspaceCenter)
    }

    private func removeSleepObservers() {
        observers.removeAll()
    }

    private func enqueueSleepTransition(_ work: @escaping @MainActor (ImportSource) async -> Void) {
        guard !isShutDown else { return }
        let previous = sleepTransitionTask
        sleepTransitionTask = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled, !self.isShutDown else { return }
            await work(self)
        }
    }

    internal func handleWillSleep() async {
        guard !isShutDown else { return }
        retryWakeTask?.cancel()
        retryWakeTask = nil
        suspendDiscovery()
        await engine.willSleep()
        await refresh(sending: false)
    }

    internal func handleDidWake() async {
        guard !isShutDown else { return }
        resumeDiscovery()
        await engine.didWake()
        guard !isShutDown else { return }
        await reconcileNow()
        guard !isShutDown else { return }
        if runsLoop {
            worker.wake()
        } else {
            await refresh(sending: true)
        }
    }

    /// Starts a delivery run if none is going; the snapshot is read again when it ends.
    func nudge() {
        guard !isShutDown else { return }
        if runsLoop {
            worker.wake()
            if deliveryTask != nil {
                Task { @MainActor [weak self] in
                    await self?.refresh(sending: false)
                }
            }
        } else {
            Task { await refresh(sending: true) }
        }
    }

    /// Re-reads an unreadable custody store and resumes recovery + delivery if readable again.
    @discardableResult
    func retryLoad() async -> Bool {
        let recovered = await engine.retryLoad()
        await refresh(sending: recovered)
        if recovered {
            await reconcileNow()
            nudge()
        }
        return recovered
    }

    /// Reconciles `ready to review` items via `GET /app/import/api/<id>` even when `waiting == 0`.
    func reconcile() {
        Task { await reconcileNow() }
    }

    func reconcileNow() async {
        guard !isShutDown else { return }
        let probe = facts()
        let engineActive = await isEngineActive()
        let needsURL: Bool
        if probe.paired && probe.markConfirmed && !probe.pairingRefused {
            if engineActive {
                needsURL = true
            } else {
                needsURL = await engine.hasReconcileCandidates(instance: probe.instance)
            }
        } else {
            needsURL = false
        }
        guard !isShutDown else { return }
        if needsURL {
            let resolved = await resolveLiveFacts()
            guard !isShutDown else { return }
            if resolved.changedDuringAwait {
                let next = await engine.snapshot(resolved.facts, serverURLResolved: false)
                if snapshot != next {
                    snapshot = next
                }
                if runsLoop && !isShutDown {
                    worker.wake()
                }
                return
            }
            let next = await engine.reconcile(resolved.facts, serverURLResolved: resolved.serverURLResolved)
            if snapshot != next {
                snapshot = next
            }
        } else {
            let fresh = facts()
            let next = await engine.reconcile(fresh, serverURLResolved: false)
            if snapshot != next {
                snapshot = next
            }
        }
    }

    /// The tunnel connected again (or switched route/port).
    func tunnelReconnected() {
        Task {
            guard !isShutDown else { return }
            await engine.tunnelReconnected()
            await reconcileNow()
            self.nudge()
        }
    }

    /// The Mac's network path changed: clear retry backoff and try waiting/paused uploads promptly.
    func networkPathChanged() {
        Task {
            guard !isShutDown else { return }
            await engine.networkPathChanged()
            self.nudge()
        }
    }

    @discardableResult
    func add(_ urls: [URL]) async -> ImportAddResult {
        let result = await engine.add(urls)
        await refresh(sending: false)
        nudge()
        return result
    }

    /// Files the journal window handed over: kept with the page's area and context.
    func addHandedOver(_ urls: [URL], handoff: ImportHandoff) async -> ImportAddResult {
        let result = await engine.add(urls, handoff: handoff)
        await refresh(sending: false)
        nudge()
        return result
    }

    /// Reads Apple Notes locally on this Mac using macOS Automation (zero Full Disk Access),
    /// packages new/changed notes into a versioned ZIP, and hands custody to `ImportEngine`.
    func importAppleNotes(includeAll: Bool = false) async {
        guard !isShutDown, appleNotesTask == nil else { return }
        let runID = UUID()
        let cancelFlag = AppleNotesCancelFlag()
        let currentInstance = facts().instance
        let cursor = appleNotesCursorStore.load(forInstance: currentInstance)
        let backend = self.appleNotesBackend
        let stagingDir = self.appleNotesStagingDirectory
        activeAppleNotesRunID = runID
        appleNotesCancelFlag = cancelFlag
        appleNotesState = .reading(done: 0, total: 0)

        let reportProgress: @Sendable (Int, Int) -> Void = { [weak self] done, total in
            Task { @MainActor [weak self] in
                guard let self, !self.isShutDown, self.activeAppleNotesRunID == runID else { return }
                self.appleNotesState = .reading(done: done, total: total)
            }
        }
        let reportPackaging: @Sendable () -> Void = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isShutDown, self.activeAppleNotesRunID == runID else { return }
                self.appleNotesState = .packaging
            }
        }

        let task = Task<Void, Never> { [weak self] in
            let outcome = await Task.detached(priority: .userInitiated) {
                AppleNotesExporter.run(
                    backend: backend,
                    cursor: cursor,
                    includeAll: includeAll,
                    stagingDirectory: stagingDir,
                    isCancelled: { cancelFlag.isCancelled },
                    onProgress: reportProgress,
                    onPackaging: reportPackaging
                )
            }.value

            func removeStagedArchive(_ zipURL: URL) {
                let runDir = zipURL.deletingLastPathComponent()
                if runDir.deletingLastPathComponent().standardizedFileURL == stagingDir.standardizedFileURL {
                    try? FileManager.default.removeItem(at: runDir)
                } else {
                    try? FileManager.default.removeItem(at: zipURL)
                }
            }

            guard let self, !self.isShutDown, self.activeAppleNotesRunID == runID else {
                if case .packaged(let url, _, _, _, _) = outcome {
                    removeStagedArchive(url)
                }
                return
            }

            // Re-verify paired journal identity before handing over (Privacy Principle 10a).
            guard self.facts().instance == currentInstance else {
                if case .packaged(let url, _, _, _, _) = outcome {
                    removeStagedArchive(url)
                }
                self.appleNotesState = .idle
                self.appleNotesTask = nil
                self.appleNotesCancelFlag = nil
                self.activeAppleNotesRunID = nil
                return
            }

            switch outcome {
            case .packaged(let zipURL, let noteCount, let lockedSkipped, let degradedCount, let updatedCursor):
                defer { removeStagedArchive(zipURL) }
                let handoff = ImportHandoff(area: "apple_notes", context: "{}")
                let result = await self.addHandedOver([zipURL], handoff: handoff)
                guard !self.isShutDown, self.activeAppleNotesRunID == runID else { return }
                switch result.outcomes.first?.outcome {
                case .added:
                    // Persist cursor only if paired journal identity still matches.
                    if self.facts().instance == currentInstance {
                        self.appleNotesCursorStore.save(updatedCursor)
                    }
                    self.appleNotesState = .queued(
                        noteCount: noteCount,
                        lockedSkipped: lockedSkipped,
                        degradedCount: degradedCount
                    )
                case .refused(let reason):
                    self.appleNotesState = .refused(reason)
                case nil:
                    self.appleNotesState = .prepareFailed
                }
            case .upToDate(let totalNotes, let lockedSkipped):
                self.appleNotesState = .upToDate(totalNotes: totalNotes, lockedSkipped: lockedSkipped)
            case .empty(let lockedSkipped):
                self.appleNotesState = .empty(lockedSkipped: lockedSkipped)
            case .permissionDenied:
                self.appleNotesState = .permissionDenied
            case .cancelled:
                self.appleNotesState = .idle
            case .readFailed:
                self.appleNotesState = .readFailed
            case .prepareFailed:
                self.appleNotesState = .prepareFailed
            }

            if self.activeAppleNotesRunID == runID {
                self.appleNotesTask = nil
                self.appleNotesCancelFlag = nil
                self.activeAppleNotesRunID = nil
            }
        }
        appleNotesTask = task
        await task.value
    }

    @MainActor
    func openAppleNotesAutomationSettings() {
        PermissionCompanionCoordinator.shared.openSystemSettings(
            for: .automation,
            appState: AppState.shared
        )
    }

    func handoffStatus(_ id: String) async -> ImportHandoffStatus {
        await engine.handoffStatus(id)
    }

    @discardableResult
    func retry(_ id: String) async -> ImportActionResult {
        let result = await engine.retry(id)
        await refresh(sending: false)
        nudge()
        return result
    }

    @discardableResult
    func resume(_ id: String) async -> ImportActionResult {
        let result = await engine.resume(id)
        await refresh(sending: false)
        nudge()
        return result
    }

    @discardableResult
    func sendAgain(_ id: String) async -> ImportActionResult {
        let result = await engine.sendAgain(id)
        await refresh(sending: false)
        nudge()
        return result
    }

    @discardableResult
    func cancel(_ id: String) async -> ImportActionResult {
        let resolved = await resolveLiveFacts()
        let result = await engine.cancel(
            id,
            serverURL: resolved.serverURLResolved ? resolved.facts.serverURL : nil,
            instance: resolved.facts.instance,
            serverURLProvided: true
        )
        await refresh(sending: false)
        nudge()
        return result
    }

    @discardableResult
    func remove(_ id: String) async -> ImportActionResult {
        let resolved = await resolveLiveFacts()
        let result = await engine.remove(
            id,
            serverURL: resolved.serverURLResolved ? resolved.facts.serverURL : nil,
            instance: resolved.facts.instance,
            serverURLProvided: true
        )
        await refresh(sending: false)
        return result
    }

    func dismissInterrupted() async {
        await engine.dismissInterrupted()
        await refresh(sending: false)
    }

    func intakeSeen() async {
        await engine.intakeSeen()
        await refresh(sending: false)
    }

    private func syncDiscoveryPairIfNeeded() {
        if discoveryDirectory != nil && (discoveryIdentity != discoveryPair || discoveryGeneration != discoveryStore?.pairingGeneration) {
            synchronizePair()
        }
    }

    private func refresh(sending: Bool) async {
        guard !isShutDown else { return }
        let probe = facts()
        syncDiscoveryPairIfNeeded()
        let engineActive = await isEngineActive()
        let needsURL: Bool
        if probe.paired && probe.markConfirmed && !probe.pairingRefused {
            if engineActive {
                needsURL = true
            } else if sending {
                needsURL = await engine.hasPendingDeliveryItems(for: probe)
            } else {
                needsURL = false
            }
        } else {
            needsURL = false
        }
        guard !isShutDown else { return }
        let effectiveFacts: ImportFacts
        let serverURLResolved: Bool
        if needsURL {
            let resolved = await resolveLiveFacts(requireUnpausedForDelivery: sending)
            guard !isShutDown else { return }
            if resolved.changedDuringAwait {
                let next = await engine.snapshot(resolved.facts, serverURLResolved: false)
                if snapshot != next {
                    snapshot = next
                }
                if runsLoop && !isShutDown {
                    worker.wake()
                }
                return
            }
            effectiveFacts = resolved.facts
            serverURLResolved = resolved.serverURLResolved
        } else {
            effectiveFacts = facts()
            serverURLResolved = false
        }
        guard !isShutDown else { return }
        if sending {
            retryWakeTask?.cancel()
            retryWakeTask = nil
            let next = await engine.tick(effectiveFacts, serverURLResolved: serverURLResolved, liveFacts: facts)
            if snapshot != next {
                snapshot = next
            }
            await scheduleRetryWakeIfNeeded(for: effectiveFacts)
        } else {
            let next = await engine.snapshot(effectiveFacts, serverURLResolved: serverURLResolved)
            if snapshot != next {
                snapshot = next
            }
        }
    }

    private func scheduleRetryWakeIfNeeded(for facts: ImportFacts) async {
        guard runsLoop, !isShutDown else { return }
        guard !(await engine.isRunning),
              let delay = await engine.nextRetryDelay(for: facts),
              delay > 0,
              delay <= Self.maxPreciseRetryWakeDelay,
              !isShutDown else { return }
        retryWakeTask?.cancel()
        let wait = max(delay, 0.1)
        let sleep = retrySleep
        retryWakeTask = Task { @MainActor [weak self] in
            do {
                try await sleep(.seconds(wait))
            } catch {
                return
            }
            guard let self, !Task.isCancelled, !self.isShutDown else { return }
            self.nudge()
        }
    }
}

/// Synchronous only on the Rust worker or detached intake task. Never wait on the UI thread.
private final class DiscoveryReply: @unchecked Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    private var reply: (Int, Data) = (0, Data())

    func wait(_ call: @escaping @MainActor @Sendable () async -> (Int, Data)) -> (Int, Data) {
        precondition(!Thread.isMainThread)
        let task = Task { @MainActor in
            guard !Task.isCancelled else { return }
            self.reply = await call()
            self.semaphore.signal()
        }
        guard semaphore.wait(timeout: .now() + 130) == .success else { task.cancel(); return (0, Data()) }
        return reply
    }
}

struct DiscoveryAuthority: Equatable, Sendable {
    let binding: String
    let generation: UInt64

    func matches(cached: DiscoveryAuthority, live: DiscoveryAuthority) -> Bool {
        !binding.isEmpty && self == cached && self == live
    }
}

extension ImportSource {
    private var cachedAuthority: DiscoveryAuthority {
        DiscoveryAuthority(binding: discoveryPair, generation: discoveryGeneration)
    }

    private func current(_ authority: DiscoveryAuthority) -> Bool {
        guard !discoveryLocked, !isShutDown, let store = discoveryStore else { return false }
        return authority.matches(cached: cachedAuthority, live: DiscoveryAuthority(
            binding: discoveryIdentity, generation: store.pairingGeneration))
    }

    private var discoveryIdentity: String {
        let current = facts()
        guard current.paired, current.markConfirmed, !current.pairingRefused,
              current.discoveryMark != nil else { return "" }
        return current.discoveryBinding ?? ""
    }

    private func exchange(_ authority: DiscoveryAuthority, _ body: Data?) async -> (Int, Data) {
        guard current(authority),
              let url = await serverURL(), let port = URL(string: url)?.port.flatMap(UInt16.init(exactly:)),
              let response = try? await UploadClient.takeoutPhotosExchange(
                port: port, body: body, isCurrent: { [weak self] in
                    await self?.current(authority) == true
                },
                transferActivity: transferActivity
              ) else { return (0, Data()) }
        guard current(authority) else { return (0, Data()) }
        return (response.status, response.data)
    }

    nonisolated private static func invoke(_ request: Data) -> Data {
        guard let response = String(decoding: request, as: UTF8.self).withCString({ input in
            sol_discovery(input) { identity, generation, bytes, length, output, capacity in
                let binding = String(cString: identity)
                let body = bytes.flatMap { length > 0 ? Data(bytes: $0, count: length) : nil }
                let (status, data) = DiscoveryReply().wait {
                    guard let source = ImportSource.liveDiscovery else { return (0, Data()) }
                    return await source.exchange(DiscoveryAuthority(binding: binding, generation: generation), body)
                }
                guard status == 200 else { return -Int32(status) }
                guard data.count <= capacity else { return -413 }
                data.copyBytes(to: output, count: data.count)
                return Int32(data.count)
            }
        }) else { return Data() }
        defer { sol_discovery_release(response) }
        return Data(bytes: response, count: strlen(response))
    }

    private func message(_ op: String, _ values: [String: Any] = [:]) -> Data {
        var request = values
        request["op"] = op
        request["binding"] = discoveryPair
        request["generation"] = discoveryGeneration
        request["private"] = discoveryDirectory?.path
        return (try? JSONSerialization.data(withJSONObject: request)) ?? Data()
    }

    @discardableResult
    private func renderDiscovery(_ data: Data) -> [String: Any] {
        guard !discoveryLocked, !isShutDown, discoveryIdentity == discoveryPair else { return [:] }
        guard let reply = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            discovery = ImportDiscoveryState()
            discovery.issue = .failed
            takeoutPhotosData = Data()
            reconcileDiscoveryLoop()
            return [:]
        }
        if let dashboard = reply["dashboard"] as? Bool { photosReady = dashboard }
        if let wire = reply["state"], let bytes = try? JSONSerialization.data(withJSONObject: wire),
           var state = try? ImportDiscoveryState.decodeWireJSON(bytes) {
            let paths = facts().discoveryFolderPaths
            func overlap(_ location: String) -> Bool {
                paths.contains { location == $0 || location.hasPrefix($0 + "/") }
            }
            if let location = state.oneTime?.location { state.oneTime?.overlapsFolders = overlap(location) }
            if let location = state.repeatCheck?.location { state.repeatCheck?.overlapsFolders = overlap(location) }
            if state != discovery { discovery = state }
            reconcileDiscoveryLoop()
        } else {
            discovery = ImportDiscoveryState()
            discovery.issue = .failed
            takeoutPhotosData = Data()
            reconcileDiscoveryLoop()
            return [:]
        }
        var mark: Any = NSNull()
        if let current = facts().discoveryMark {
            mark = ["words": current.words.joined(separator: " · "),
                    "chips": [current.icon1,current.icon2].map { ["hex": $0.color.hex, "rotated": $0.rot != 0] as [String: Any] }] as [String: Any]
        }
        let phase = (reply["photos"] as? [String: Any])?["kind"] as? String ?? "idle"
        photosRunning = ["scanning", "ready_to_review", "transferring"].contains(phase) || (phase == "selection_ready" && (reply["photos"] as? [String: Any])?["can_confirm"] as? Bool == false)
        if !photosRunning && discoveryJobs == 0 { discoveryPoll?.cancel(); discoveryPoll = nil }
        let photos: [String: Any] = [
            "destination_mark": mark, "service_available": photosReady || photosUnavailable != "service_unavailable",
            "availability": photosReady ? "ready" : photosUnavailable,
            "phase": reply["photos"] ?? ["kind": "idle"]
        ]
        if let data = try? JSONSerialization.data(withJSONObject: photos, options: [.sortedKeys]), data != takeoutPhotosData {
            takeoutPhotosData = data
        }
        return reply
    }

    private func startDiscovery(launch: Bool) {
        guard let directory = discoveryDirectory, runsLoop else { return }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            var dir = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try dir.setResourceValues(values)
        } catch { discovery.issue = .failed; return }
        Self.liveDiscovery = self
        if launch {
            let staging = directory.appendingPathComponent("intake", isDirectory: true)
            if fm.fileExists(atPath: staging.path) { try? fm.removeItem(at: staging) }
            var setup: [String: Any] = ["home": fm.homeDirectoryForCurrentUser.path, "small_mixed_notes": true]
            setup["downloads"] = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first?.path
            _ = Self.invoke(message("setup", setup))
        }
        let distributed = DistributedNotificationCenter.default() as NotificationCenter
        for (center, name, locked) in [
            (workspaceCenter, NSWorkspace.sessionDidResignActiveNotification, true),
            (workspaceCenter, NSWorkspace.sessionDidBecomeActiveNotification, false),
            (distributed, Notification.Name("com.apple.screenIsLocked"), true),
            (distributed, Notification.Name("com.apple.screenIsUnlocked"), false)
        ] {
            observers.add(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    if locked { self?.suspendDiscovery() } else { self?.resumeDiscovery() }
                }
            }, on: center)
        }
        discoveryLocked = CaptureLifecycleManager.defaultIsScreenLocked()
        synchronizePair()
        reconcileDiscoveryLoop()
    }

    internal func setDiscoveryForTesting(_ state: ImportDiscoveryState, directory: URL? = nil, locked: Bool? = nil) {
        if let directory { discoveryDirectory = directory }
        discovery = state
        if let locked { discoveryLocked = locked }
        reconcileDiscoveryLoop()
    }

    private func reconcileDiscoveryLoop() {
        guard discoveryDirectory != nil else { return }
        let shouldRun = runsLoop && !isShutDown && !discoveryLocked && discovery.repeatCheck != nil
        if shouldRun {
            guard discoveryLoop == nil else { return }
            discoveryLoopGeneration &+= 1
            let token = discoveryLoopGeneration
            discoveryLoop = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self, !self.isShutDown, !self.discoveryLocked, self.discovery.repeatCheck != nil else {
                        break
                    }
                    if self.checkDue {
                        await self.discoveryAction("tick")
                    }
                    guard !Task.isCancelled, !self.isShutDown, !self.discoveryLocked, self.discovery.repeatCheck != nil else {
                        break
                    }
                    try? await Task.sleep(for: .seconds(60))
                }
                if let self, self.discoveryLoopGeneration == token {
                    self.discoveryLoop = nil
                }
            }
        } else if let loop = discoveryLoop {
            discoveryLoopGeneration &+= 1
            loop.cancel()
            discoveryLoop = nil
        }
    }

    private var checkDue: Bool {
        let response = Self.invoke(message("due"))
        return (try? JSONSerialization.jsonObject(with: response) as? [String: Bool])?["due"] == true
    }

    private func suspendDiscovery() {
        guard discoveryDirectory != nil else { return }
        discoveryLocked = true
        discoveryPoll?.cancel()
        discoveryPoll = nil
        discovery = ImportDiscoveryState()
        takeoutPhotosData = Data()
        reconcileDiscoveryLoop()
        _ = Self.invoke(message("suspend"))
    }

    private func resumeDiscovery() {
        guard !CaptureLifecycleManager.defaultIsScreenLocked(), discoveryDirectory != nil else { return }
        discoveryLocked = false
        synchronizePair()
        reconcileDiscoveryLoop()
        if discovery.repeatCheck != nil { Task { await discoveryAction("wake") } }
    }

    private func synchronizePair() {
        discoveryPoll?.cancel()
        discoveryPoll = nil
        let wasReady = !discoveryPair.isEmpty
        discoveryPair = discoveryIdentity
        discoveryGeneration = discoveryStore?.pairingGeneration ?? 0
        photosReady = false
        photosUnavailable = discoveryPair.isEmpty
            ? (discoveryStore == nil || (try? discoveryStore?.load()) == nil ? "unpaired" : "mark_unconfirmed")
            : "service_unavailable"
        discovery = ImportDiscoveryState()
        // A temporarily unavailable mark is not an unpair. Keep the grant inaccessible
        // until the stored pairing is readable and its destination has been confirmed.
        if discoveryPair.isEmpty {
            reconcileDiscoveryLoop()
            let offlinePhotos: [String: Any] = [
                "destination_mark": NSNull(),
                "service_available": true,
                "availability": photosUnavailable,
                "phase": ["kind": "idle"],
            ]
            takeoutPhotosData = (try? JSONSerialization.data(withJSONObject: offlinePhotos)) ?? Data()
            guard let store = discoveryStore else { return }
            do {
                let stored = try store.load()
                let saved = stored.map { PairingCredentialRevision(from: $0).revision } ?? ""
                let suspended: [String: Any] = ["op": "update", "binding": saved, "generation": discoveryGeneration, "locked": true]
                _ = Self.invoke(try JSONSerialization.data(withJSONObject: suspended))
            } catch {
                _ = Self.invoke(Data(#"{"op":"suspend"}"#.utf8))
            }
            return
        }
        takeoutPhotosData = Data()
        let value = message("update", ["locked": discoveryLocked, "mark": facts().discoveryMark?.words.joined(separator: " · ") ?? ""])
        let replyData = discoveryInvokerForTesting?(value) ?? Self.invoke(value)
        renderDiscovery(replyData)
        reconcileDiscoveryLoop()
        if !wasReady && discovery.repeatCheck != nil && !discoveryLocked {
            Task { [weak self] in await self?.discoveryAction("wake") }
        }
    }

    private func refreshCapabilities(_ binding: String, required: Bool) async -> Bool {
        let authority = cachedAuthority
        guard authority.binding == binding, current(authority) else { return false }
        let (status, data) = await exchange(authority, nil)
        guard current(authority) else { return false }
        var update: [String: Any] = ["mark": facts().discoveryMark?.words.joined(separator: " · ") ?? ""]
        photosUnavailable = status == 0
            ? "journal_offline"
            : ((401...403).contains(status) || status == 429 || status >= 500
                ? "service_unavailable"
                : "journal_unsupported")
        if status == 200, let catalog = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            update["catalog"] = catalog
            // Rust validates the exact dashboard capability for both listing and scan.
        } else if status == 200 {
            update["catalog"] = NSNull()
            photosUnavailable = "service_unavailable"
            photosReady = false
        } else if status != 0 {
            update["catalog"] = NSNull()
            photosReady = false
        }
        renderDiscovery(Self.invoke(message("update", update)))
        if required && (status != 200 || update["catalog"] == nil) {
            renderDiscovery(Self.invoke(message("action", ["action": "offline"])))
            return false
        }
        return true
    }

    private func pollDiscovery() {
        guard discoveryPoll == nil else { return }
        discoveryPoll = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(450))
                guard let self, !self.isShutDown, !self.discoveryLocked else { break }
                self.renderDiscovery(Self.invoke(self.message("state")))
                if self.discoveryPoll == nil { break }
            }
        }
    }

    private func repeatAccess(_ check: ImportDiscoveryCheck) -> URL? {
        let data = Self.invoke(message("bookmark"))
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: String],
              let encoded = object["bookmark"], let saved = Data(base64Encoded: encoded) else { return nil }
        let options: [URL.BookmarkResolutionOptions] = [
            [.withSecurityScope, .withoutUI, .withoutMounting], [.withoutUI, .withoutMounting]
        ]
        for option in options {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: saved, options: option, relativeTo: nil, bookmarkDataIsStale: &stale),
               !stale, url.path == check.location { return url }
        }
        return nil
    }

    func discoveryAction(_ action: String, id: String? = nil) async {
        guard let directory = discoveryDirectory, !isShutDown, !discoveryLocked else { return }
        let binding = discoveryIdentity
        guard !binding.isEmpty else { return }
        if binding != discoveryPair || discoveryGeneration != discoveryStore?.pairingGeneration { synchronizePair() }
        let authority = cachedAuthority
        guard current(authority) else { return }
        let required = ["choose", "confirm", "prepare_photos"].contains(action)
        if required || ["enter", "tick", "wake", "retry", "check_now", "check_downloads", "check_folder"].contains(action) {
            guard await refreshCapabilities(binding, required: required) else { return }
        }
        var argument = id ?? ""
        if action == "check_folder" {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
            guard await panel.begin() == .OK, let url = panel.url else { return }
            argument = url.path
        }
        guard current(authority) else { return }
        let stage = directory.appendingPathComponent("intake").appendingPathComponent(UUID().uuidString, isDirectory: true)
        if action == "confirm" {
            do {
                try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            } catch { discovery.issue = .failed; return }
        }
        defer { if action == "confirm" { try? FileManager.default.removeItem(at: stage) } }
        var values: [String: Any] = ["action": action, "id": argument, "stage": stage.path]
        if action == "enable_repeat", let check = discovery.oneTime, check.id == argument {
            let url = URL(fileURLWithPath: check.location, isDirectory: true)
            values["bookmark"] = FolderSourceMacReader.makeBookmark(for: url)?.base64EncodedString()
        }
        var access: URL?
        if let check = discovery.repeatCheck, ["enter", "tick", "wake", "check_now"].contains(action) {
            if action != "check_now" && check.phase == .paused && check.reasons.contains("access") { return }
            guard let url = repeatAccess(check) else {
                renderDiscovery(Self.invoke(message("action", ["action": "missing_grant", "id": check.id])))
                return
            }
            if url.startAccessingSecurityScopedResource() { access = url }
        }
        defer { access?.stopAccessingSecurityScopedResource() }
        let request = message("action", values)
        discoveryJobs += 1
        defer {
            discoveryJobs -= 1
            if !photosRunning && discoveryJobs == 0 { discoveryPoll?.cancel(); discoveryPoll = nil }
        }
        pollDiscovery()
        let data = await Task.detached { Self.invoke(request) }.value
        guard current(authority) else { return }
        if action == "stop" {
            renderDiscovery(data)
            return
        }
        let reply = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        renderDiscovery(Self.invoke(message("state")))
        if let path = reply["reveal"] as? String {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        }
        if let path = reply["source"] as? String, action == "confirm" {
            let generation = discoveryGeneration
            let currentRequest = message("current", ["id": argument])
            let key = argument
            let store = discoveryStore
            let kind = reply["kind"] as? String
            let folder = kind == "journal_folder"
            var input: FileHandle?
            if !folder {
                let response = Self.invoke(message("descriptor", ["id": key]))
                guard let info = try? JSONSerialization.jsonObject(with: response) as? [String: Int32],
                      let fd = info["fd"], fd >= 0 else {
                    renderDiscovery(Self.invoke(message("finish", ["id": key, "accepted": false])))
                    return
                }
                input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            }
            let intake = DiscoveryIntake(file: input, length: (reply["length"] as? NSNumber)?.int64Value ?? -1,
                journalPackage: folder || kind == "journal",
                current: {
                    guard store?.pairingGeneration == generation else { return false }
                    let response = Self.invoke(currentRequest)
                    return (try? JSONSerialization.jsonObject(with: response) as? [String: Bool])?["valid"] == true
                }, move: { from, to in
                    guard let store else { return false }
                    let args = ["op": "commit", "id": key, "from": from.path, "to": to.path]
                    guard let request = try? JSONSerialization.data(withJSONObject: args) else { return false }
                    return store.commitDiscoveredImport(generation: generation, binding: binding) {
                        let response = Self.invoke(request)
                        return (try? JSONSerialization.jsonObject(with: response) as? [String: Bool])?["valid"] == true
                    }
                })
            let result = await engine.add([URL(fileURLWithPath: path)], checked: intake)
            let accepted = result.outcomes.contains { if case .added = $0.outcome { return true }; return false }
            renderDiscovery(Self.invoke(message("finish", ["id": argument, "accepted": accepted])))
            await refresh(sending: false)
            nudge()
        }

    }

    static func openCurrentReview(
        current: () -> Bool, refresh: () async -> Bool,
        resolve: () -> String?, open: (String) -> Void
    ) async {
        guard current(), await refresh(), current(), let fragment = resolve() else { return }
        open(fragment)
    }

    func takeoutPhotosAction(_ action: String, id: String? = nil) async {
        if action == "start_from_discovery" { await discoveryAction("prepare_photos", id: id); return }
        let authority = cachedAuthority
        guard current(authority) else {
            if !discoveryLocked && !isShutDown { synchronizePair() }
            return
        }
        let binding = authority.binding
        if ["confirm_import", "select_range"].contains(action) { return }
        if action == "open_review" {
            guard let id else { return }
            await Self.openCurrentReview(
                current: { self.current(authority) },
                refresh: { await self.refreshCapabilities(binding, required: true) && self.photosReady },
                resolve: {
                    let response = Self.invoke(self.message("review", ["id": id]))
                    let value = try? JSONSerialization.jsonObject(with: response) as? [String: String]
                    return value?["fragment"]
                },
                open: { self.openTakeoutReview?($0) }
            )
            return
        }
        if ["start_scan", "retry_run", "rescan_to_resume"].contains(action) {
            guard await refreshCapabilities(binding, required: true), photosReady else { return }
        }
        guard current(authority), photosReady || ["cancel_run", "dismiss_run", "remove_input_item"].contains(action) else { return }
        var values: [String: Any] = ["action": action, "id": id ?? ""]
        if ["pick_archives", "pick_folder", "pick_export", "add_more_parts", "relocate_export"].contains(action) {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = action == "pick_folder" || action == "pick_export"
            panel.canChooseFiles = action != "pick_folder"
            panel.allowsMultipleSelection = action != "pick_folder"
            panel.allowedContentTypes = [.zip, .gzip, .folder]
            guard await panel.begin() == .OK, !panel.urls.isEmpty else { return }
            if panel.urls.first?.hasDirectoryPath == true { values["action"] = "pick_folder" }
            if panel.urls.count > 128 {
                values["picker_limit"] = true
            } else {
                values["paths"] = panel.urls.map(\.path)
            }
        }
        guard current(authority) else { return }
        let request = message("photos", values)
        let data = await Task.detached { Self.invoke(request) }.value
        guard !data.isEmpty, current(authority) else { return }
        renderDiscovery(Self.invoke(message("state")))
        if photosRunning { pollDiscovery() }
    }
}
