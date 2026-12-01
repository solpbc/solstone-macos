// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import Foundation
import Observation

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
    private(set) var appleNotesState = AppleNotesImportState.idle

    private let engine: ImportEngine
    private let facts: @MainActor () -> ImportFacts
    private let serverURL: @Sendable () async -> String?
    private let runsLoop: Bool
    private let retrySleep: @Sendable (Duration) async throws -> Void
    private let appleNotesBackend: any AppleNotesBackend
    private let appleNotesCursorStore: AppleNotesCursorStore
    private let appleNotesStagingDirectory: URL
    private var appleNotesTask: Task<Void, Never>?
    private var appleNotesCancelFlag: AppleNotesCancelFlag?
    private var activeAppleNotesRunID: UUID?
    @ObservationIgnored private let workspaceCenter: NotificationCenter
    @ObservationIgnored private let observers = ImportObserverBag()
    private var loop: Task<Void, Never>?
    private var retryWakeTask: Task<Void, Never>?
    private var sleepTransitionTask: Task<Void, Never>?
    private var progressRefreshTask: Task<Void, Never>?
    private var progressRefreshDirty = false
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
        appleNotesDirectory: URL? = nil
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
    }

    static func make(
        appSupportDirectory: URL,
        resolver: HomeBaseURLResolver,
        facts: @escaping @MainActor () -> ImportFacts,
        sourceTotals: SourceTotals? = nil,
        reportDelivery: @escaping @Sendable (String) async -> Void = { _ in },
        reportPairingRefused: @escaping @Sendable (String) async -> Void = { _ in }
    ) -> ImportSource {
        let importDir = appSupportDirectory.appendingPathComponent("Solstone/import", isDirectory: true)
        return ImportSource(
            engine: ImportEngine(
                directory: importDir,
                transport: ImportLiveTransport(),
                sourceTotals: sourceTotals,
                onDelivered: reportDelivery,
                onPairingRefused: reportPairingRefused
            ),
            facts: facts,
            serverURL: {
                guard case .url(let url) = await resolver.resolve() else { return nil }
                return url
            },
            appleNotesDirectory: importDir
        )
    }

    func start() async {
        isShutDown = false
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
        installSleepObservers()
        await engine.setProgressHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleProgressRefresh()
            }
        }
        await refresh(sending: false)
        await reconcileNow()
        guard runsLoop else { return }
        loop = Task { [weak self] in
            while let self, !Task.isCancelled {
                self.nudge()
                if self.snapshot.readyToReviewCount > 0 {
                    await self.reconcileNow()
                }
                await self.refresh(sending: false)
                let busy = await self.engine.isRunning
                try? await Task.sleep(for: busy ? .seconds(1) : .seconds(Self.idlePollInterval))
            }
        }
    }

#if DEBUG || SOLSTONE_TEST_SUPPORT
    /// For renders: show this snapshot instead of the engine's.
    func showForSnapshot(_ snapshot: ImportSnapshot) { self.snapshot = snapshot }
#endif

    func shutdown() {
        isShutDown = true
        appleNotesCancelFlag?.cancel()
        appleNotesCancelFlag = nil
        activeAppleNotesRunID = nil
        appleNotesTask?.cancel()
        appleNotesTask = nil
        loop?.cancel()
        loop = nil
        retryWakeTask?.cancel()
        retryWakeTask = nil
        sleepTransitionTask?.cancel()
        sleepTransitionTask = nil
        progressRefreshTask?.cancel()
        progressRefreshTask = nil
        progressRefreshDirty = false
        removeSleepObservers()
        let engine = self.engine
        Task { await engine.shutdown() }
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
        await engine.willSleep()
        await refresh(sending: false)
    }

    internal func handleDidWake() async {
        guard !isShutDown else { return }
        await engine.didWake()
        guard !isShutDown else { return }
        await reconcileNow()
        guard !isShutDown else { return }
        await refresh(sending: true)
    }

    /// Starts a delivery run if none is going; the snapshot is read again when it ends.
    func nudge() {
        Task { await refresh(sending: true) }
    }

    /// Reconciles `ready to review` items via `GET /app/import/api/<id>` even when `waiting == 0`.
    func reconcile() {
        Task { await reconcileNow() }
    }

    func reconcileNow() async {
        guard !isShutDown else { return }
        var current = facts()
        current.serverURL = await serverURL()
        guard !isShutDown else { return }
        snapshot = await engine.reconcile(current)
    }

    /// The tunnel connected again (or switched route/port).
    func tunnelReconnected() {
        Task {
            guard !isShutDown else { return }
            await engine.tunnelReconnected()
            await reconcileNow()
            await refresh(sending: true)
        }
    }

    /// The Mac's network path changed: clear retry backoff and try waiting/paused uploads promptly.
    func networkPathChanged() {
        Task {
            guard !isShutDown else { return }
            await engine.networkPathChanged()
            await refresh(sending: true)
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

    func openAppleNotesAutomationSettings() {
        NSWorkspace.shared.open(LiveAppleNotesBackend.automationSettingsURL)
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
        let current = facts()
        let url = await serverURL()
        let result = await engine.cancel(id, serverURL: url, instance: current.instance)
        await refresh(sending: false)
        nudge()
        return result
    }

    @discardableResult
    func remove(_ id: String) async -> ImportActionResult {
        let current = facts()
        let url = await serverURL()
        let result = await engine.remove(id, serverURL: url, instance: current.instance)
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

    private func refresh(sending: Bool) async {
        guard !isShutDown else { return }
        var current = facts()
        current.serverURL = await serverURL()
        guard !isShutDown else { return }
        if sending {
            retryWakeTask?.cancel()
            retryWakeTask = nil
            snapshot = await engine.tick(current)
            await scheduleRetryWakeIfNeeded(for: current)
        } else {
            snapshot = await engine.snapshot(current)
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
