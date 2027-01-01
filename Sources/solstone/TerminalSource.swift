// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import Observation
import os

/// What a run of the helper needs from an earlier install.
struct TerminalHelperOptions: Sendable {
    var settings: URL?
    var environment: [String: String] = [:]
    var tmuxPath: String?
}

/// The owner's terminal choices, in `terminal-settings.json`. A move from solstone for
/// tmux fills it, and the owner can edit it. It's read each time the helper starts, and
/// the helper gets a copy holding only the keys it accepts, so a mistake in the file
/// leaves that key at its default instead of stopping terminal.
enum TerminalSettingsFile {
    static func forHelper(owner: URL, copy: URL) -> URL? {
        guard let data = try? Data(contentsOf: owner) else { return nil }
        guard let accepted = TerminalTakeoverSteps.acceptedSettings(data) else {
            Logger.general.error("terminal-settings.json has no setting terminal can use")
            return nil
        }
        do {
            try accepted.write(to: copy, options: .atomic)
        } catch {
            Logger.general.error("Terminal settings were not handed on: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        return copy
    }
}

/// Terminal as one of this app's sources. While it is on and the app isn't paused,
/// the bundled helper takes in the owner's tmux sessions; this app delivers what it
/// writes over its own pairing. The screen being locked or another user in front
/// doesn't stop it: only pause, turning it off and quitting do.
@MainActor
@Observable
final class TerminalSource {
    enum State: Equatable {
        case off
        case paused
        case tmuxNotFound
        case oldAppInstalled
        case running
        case restarting
        case failed
    }

    private(set) var state: State = .off
    /// Segments that could not be made ready to send, for the Terminal row.
    private(set) var unsendableCount = 0
    /// Finished sealed terminal segments genuinely queued to sync (excluding refused/unsendable).
    private(set) var waitingCount = 0
    /// At least one live finished spool segment was refused or could not be prepared to send.
    private(set) var hasRefused = false

    @ObservationIgnored private let helperURL: URL
    @ObservationIgnored private let spool: URL
    @ObservationIgnored private let planner: TerminalUploadPlanner
    @ObservationIgnored private let isEnabled: () -> Bool
    @ObservationIgnored private let isPaused: () -> Bool
    @ObservationIgnored private let oldAppInstalled: @Sendable () -> Bool
    @ObservationIgnored private let locateTmux: @Sendable () -> String?
    @ObservationIgnored private var probing = false
    @ObservationIgnored private var process: TerminalHelperProcess?
    @ObservationIgnored private var restartTask: Task<Void, Never>?
    @ObservationIgnored private let worker = FolderSyncWorker()
    @ObservationIgnored private let helperOptions: @Sendable () -> TerminalHelperOptions
    @ObservationIgnored private let advanceTakeover: @Sendable () async -> Void
    @ObservationIgnored private let hasActiveTakeover: @Sendable () async -> Bool
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var shuttingDown = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var stoppingRuns: Set<Int> = []

    private static let stopWait: Duration = .seconds(12)
    private static let planInterval: Duration = .seconds(60)
    internal static let maxAutomaticRestarts = 5

    init(
        helperURL: URL,
        spool: URL,
        planner: TerminalUploadPlanner,
        isEnabled: @escaping () -> Bool,
        isPaused: @escaping () -> Bool,
        oldAppInstalled: @escaping @Sendable () -> Bool,
        locateTmux: @escaping @Sendable () -> String? = { TerminalTmuxLocator.locate() },
        helperOptions: @escaping @Sendable () -> TerminalHelperOptions = { TerminalHelperOptions() },
        advanceTakeover: @escaping @Sendable () async -> Void = {},
        hasActiveTakeover: @escaping @Sendable () async -> Bool = { false }
    ) {
        self.helperURL = helperURL
        self.spool = spool
        self.planner = planner
        self.isEnabled = isEnabled
        self.isPaused = isPaused
        self.oldAppInstalled = oldAppInstalled
        self.locateTmux = locateTmux
        self.helperOptions = helperOptions
        self.advanceTakeover = advanceTakeover
        self.hasActiveTakeover = hasActiveTakeover
    }

    func start() {
        shuttingDown = false
        Task { await planner.refreshWaitingCount() }
        worker.start { [weak self] () -> FolderSyncSchedule in
            guard let self, !self.shuttingDown else { return .stop }
            await self.advanceTakeover()
            self.reconcileNow()
            await self.planner.planAndUpload()
            return await self.nextSchedule()
        }
    }

    private func setState(_ next: State) {
        if state != next {
            state = next
        }
    }

    private func nextSchedule() async -> FolderSyncSchedule {
        guard !shuttingDown else { return .stop }
        if isEnabled() || waitingCount > 0 || !stoppingRuns.isEmpty {
            return .after(Self.planInterval)
        }
        if await planner.hasAnyPendingSpoolSegments() {
            return .after(Self.planInterval)
        }
        if await hasActiveTakeover() {
            return .after(Self.planInterval)
        }
        return .park
    }

    /// Brings the helper in line with the owner's settings and wakes a parked cadence worker.
    func reconcile() {
        reconcileNow()
        if !shuttingDown {
            worker.wake()
        }
    }

    /// Internal pass invoked by the cadence worker itself; never calls `worker.wake()` re-entrantly.
    private func reconcileNow() {
        guard !shuttingDown else { return }
        restartTask?.cancel()
        restartTask = nil
        guard isEnabled() else {
            stopHelper()
            failures = 0
            setState(.off)
            return
        }
        guard !isPaused() else {
            stopHelper()
            setState(.paused)
            return
        }
        guard state != .failed else { return }
        guard process == nil, !probing else { return }
        // A login shell can take seconds to answer, so this stays off the main actor.
        probing = true
        let oldAppInstalled = oldAppInstalled
        let locateTmux = locateTmux
        let helperOptions = helperOptions
        Task { [weak self] in
            let (installed, tmux, options) = await Task.detached { () -> (Bool, String?, TerminalHelperOptions) in
                let installed = oldAppInstalled()
                let options = helperOptions()
                let carried = options.tmuxPath
                    .flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil }
                    .map { TerminalTmuxLocator.stableLink(to: $0) }
                return (installed, installed ? nil : carried ?? locateTmux(), options)
            }.value
            self?.finishProbe(oldAppInstalled: installed, tmux: tmux, options: options)
        }
    }

    private func finishProbe(oldAppInstalled installed: Bool, tmux: String?, options: TerminalHelperOptions) {
        probing = false
        guard !shuttingDown, isEnabled(), !isPaused(), process == nil else { return }
        guard !installed else {
            setState(.oldAppInstalled)
            return
        }
        guard let tmux else {
            setState(.tmuxNotFound)
            failures += 1
            scheduleRestart()
            return
        }
        startHelper(tmux: tmux, options: options)
    }

    private func startHelper(tmux: String, options: TerminalHelperOptions) {
        do {
            try TerminalSpool.ensureRoot(spool)
            generation += 1
            let run = generation
            let helper = TerminalHelperProcess(
                helper: helperURL,
                spool: spool,
                tmux: tmux,
                settings: options.settings,
                environment: options.environment,
                onEvent: { [weak self] event in
                    Task { @MainActor in self?.handle(event, run: run) }
                },
                onExit: { [weak self] status in
                    Task { @MainActor in self?.helperExited(status: status, run: run) }
                }
            )
            try helper.start()
            process = helper
            setState(.running)
            Task { await planner.planAndUpload() }
        } catch {
            Logger.general.error("Terminal helper did not start: \(error.localizedDescription, privacy: .public)")
            handleHelperFailure()
        }
    }

    private func handleHelperFailure() {
        failures += 1
        if failures >= Self.maxAutomaticRestarts {
            restartTask?.cancel()
            restartTask = nil
            setState(.failed)
            return
        }
        setState(.restarting)
        scheduleRestart()
    }

    /// Explicit owner retry after crash-loop escalation or missing tmux.
    func retryNow() {
        guard !shuttingDown, isEnabled(), !isPaused() else { return }
        stopHelper()
        failures = 0
        setState(.restarting)
        reconcile()
    }

    internal var failureCountForTesting: Int { failures }
    internal var isProbingForTesting: Bool { probing }
    internal var workerLastScheduleForTesting: FolderSyncSchedule? { worker.lastScheduleForTesting }
    internal var workerTurnCountForTesting: Int { worker.turnCountForTesting }

    private func handle(_ event: TerminalHelperEvent, run: Int) {
        if stoppingRuns.contains(run) {
            if case .segment = event, !shuttingDown {
                worker.wake()
            }
            return
        }
        guard run == generation else { return }
        switch event {
        case .ready:
            failures = 0
        case .segment:
            Task { await planner.planAndUpload() }
        case .tmuxHealth(let found):
            setState(found ? .running : .tmuxNotFound)
        case .stopped:
            break
        }
    }

    private func helperExited(status: Int32, run: Int) {
        if stoppingRuns.remove(run) != nil {
            if !shuttingDown {
                worker.wake()
            }
            return
        }
        guard run == generation else { return }
        process = nil
        Task { await planner.planAndUpload() }
        guard !shuttingDown, isEnabled(), !isPaused() else { return }
        Logger.general.error("Terminal helper exited with status \(status, privacy: .public)")
        handleHelperFailure()
    }

    private func scheduleRestart() {
        let delay = min(60, 2 << min(failures, 5))
        restartTask?.cancel()
        restartTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.reconcile()
        }
    }

    private func stopHelper() {
        guard let helper = process else { return }
        process = nil
        stoppingRuns.insert(generation)
        generation += 1
        helper.sendStop()
        Task {
            try? await Task.sleep(for: Self.stopWait)
            helper.kill()
        }
    }

    func setUnsendableCount(_ count: Int) {
        if unsendableCount != count {
            unsendableCount = count
        }
    }

    func setWaitingCount(_ count: Int) {
        if waitingCount != count {
            waitingCount = count
        }
    }

    func setHasRefused(_ value: Bool) {
        if hasRefused != value {
            hasRefused = value
        }
    }

    /// A new pairing: clear journal-scoped refusal pacing so spool segments can try the new journal.
    func restartFirstSetup() async {
        await planner.resetRefusalsForPairingChange()
        if !shuttingDown {
            worker.wake()
        }
    }

    func setUploading(_ working: Bool) {
        process?.sendSync(working: working)
    }

    /// Lets the open segment finish and the owner's tmux options come back.
    func shutdown() async {
        shuttingDown = true
        worker.stop()
        restartTask?.cancel()
        guard let helper = process else { return }
        helper.sendStop()
        let deadline = ContinuousClock.now + Self.stopWait
        while !Task.isCancelled, process != nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        if process != nil { helper.kill() }
    }
}
