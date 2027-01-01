// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import Observation
import os

/// A vault this journal already has, from another device.
struct ObsidianJournalVault: Decodable, Equatable, Sendable {
    let vault: String
    let device: String?
    let lastSyncedAt: String?

    enum CodingKeys: String, CodingKey {
        case vault, device
        case lastSyncedAt = "last_synced_at"
    }
}

/// The journal side of delivery. A protocol so tests run without a network.
protocol ObsidianJournalTransport: FolderSyncJournalTransport {
    func vaults(serverURL: String) async throws -> [ObsidianJournalVault]
    func send(
        file: ObsidianOutboxFile,
        serverURL: String,
        stagingDirectory: URL,
        isCurrent: @Sendable () async -> Bool
    ) async -> FolderSyncAnswer
}

enum ObsidianDelivery {
    private struct Answer: Decodable {
        let status: IngestProtocolV3.UploadStatus
    }

    /// The answers table. The journal replaces a note file with its own memory, so a good
    /// answer names a different file or none, and there's no part to prove against the upload.
    /// Anything not named here is retried.
    static func classify(statusCode: Int, body: Data) -> FolderSyncAnswer {
        if (200...299).contains(statusCode) {
            return (try? JSONDecoder().decode(Answer.self, from: body)) != nil ? .delivered : .retry
        }
        switch parseIngestErrorBody(body).reasonCode {
        case "segment_removed": return .delivered
        case "obsidian_note_ahead": return .ahead
        case "obsidian_note_invalid": return .invalid
        default: return .retry
        }
    }
}

extension UploadClient: ObsidianJournalTransport {
    func vaults(serverURL: String) async throws -> [ObsidianJournalVault] {
        try await obsidianVaults(serverURL: serverURL)
    }

    func send(
        file: ObsidianOutboxFile,
        serverURL: String,
        stagingDirectory: URL,
        isCurrent: @Sendable () async -> Bool
    ) async -> FolderSyncAnswer {
        await uploadFolderFile(
            file.url, serverURL: serverURL, day: file.window.day, segment: file.window.segment,
            metadata: nil, source: ObsidianWire.source,
            bodyURL: stagingDirectory.appendingPathComponent("upload-\(UUID().uuidString)"),
            isCurrent: isCurrent, classify: ObsidianDelivery.classify
        )
    }
}

struct ObsidianFoundVault: Identifiable, Equatable, Sendable {
    let name: String
    let url: URL
    var id: String { url.path }
}

enum ObsidianVaultChoice: Equatable {
    case accepted(name: String)
    case refusedNotAVault
    case refusedUnreadable
    case refusedUnusableName

    static func evaluate(_ url: URL) -> ObsidianVaultChoice {
        switch ObsidianVaultWalker.configFolder(in: url) {
        case .absent: return .refusedNotAVault
        case .unreadable: return .refusedUnreadable
        case .present: break
        }
        let name = url.lastPathComponent
        guard ObsidianWire.isUsableVaultName(name) else { return .refusedUnusableName }
        return .accepted(name: name)
    }
}

/// Obsidian's own vault list, read only to offer choices.
enum ObsidianVaultLocator {
    static var defaultConfigURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/obsidian/obsidian.json")
    }

    static func foundVaults(configURL: URL = defaultConfigURL) -> [ObsidianFoundVault] {
        guard let data = try? Data(contentsOf: configURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let entries: [[String: Any]]
        if let keyed = root["vaults"] as? [String: [String: Any]] {
            entries = Array(keyed.values)
        } else if let list = root["vaults"] as? [[String: Any]] {
            entries = list
        } else {
            return []
        }
        var seen = Set<String>()
        var found: [ObsidianFoundVault] = []
        for entry in entries {
            guard let path = entry["path"] as? String, seen.insert(path).inserted else { continue }
            let url = URL(fileURLWithPath: path, isDirectory: true)
            guard ObsidianVaultWalker.looksLikeVault(url), ObsidianWire.isUsableVaultName(url.lastPathComponent) else { continue }
            found.append(ObsidianFoundVault(name: url.lastPathComponent, url: url))
        }
        return found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// The source's lifecycle, its status for Settings, and its delivery to the journal.
@MainActor @Observable
final class ObsidianVaultSource {
    enum Phase: Equatable, Sendable {
        /// `settingUp`: on, but not read until the journal has been asked about the vault's name.
        case off, on, paused, settingUp, needsConfirmation, waitingForJournalUpdate, needsAttention
    }

    enum Refusal: Equatable, Sendable {
        case notAVault, unreadable, unusableName, notSaved
    }

    struct AlreadySynced: Equatable, Sendable {
        let vault: String
        let device: String?
        let lastSyncedAt: String?
    }

    private(set) var phase: Phase = .off
    private(set) var snapshot = ObsidianEngineSnapshot.empty
    private(set) var foundVaults: [ObsidianFoundVault] = []
    private(set) var alreadySynced: AlreadySynced?
    var refusal: Refusal?
    /// The owner's last choice here, while it isn't saved. Each pass tries again.
    private(set) var unsavedChoice: ObsidianUnsavedChoice?
    /// The owner turned it off, but that wasn't saved, so the next launch would turn it on.
    var offUnsaved: Bool { unsavedChoice == .off || unsavedChoice == .decline }
    /// A new pairing's fresh start that isn't saved yet. Each pass tries again first, and
    /// nothing is delivered until it is.
    private var restartOwed = false
    /// Goes up each time the owner turns it off, so a turn-on still under way stops there.
    private var offCount = 0

    var isOn: Bool { active }
    var vaultConfirmed: Bool { active && alreadySynced == nil && !restartOwed && snapshot.state.firstSendCleared }
    /// True when a previously confirmed vault is re-confirming for a new pairing.
    var isReturningSetup: Bool {
        snapshot.state.returningSetup == true
            || (restartOwed && (snapshot.state.firstSendCleared || snapshot.state.firstScanDone))
    }
    /// True once the owner has configured a vault on this Mac, even after turning Obsidian off.
    var hasEverBeenConfigured: Bool { snapshot.state.vaultPath != nil }
#if DEBUG || SOLSTONE_TEST_SUPPORT
    private var snapshotFoundVaultsLocked = false
#endif

    private let engine: ObsidianEngine
    private let transport: any ObsidianJournalTransport
    private let resolver: HomeBaseURLResolver
    private let isHeld: @MainActor () -> Bool
    private let clock: @Sendable () -> Date
    private let configURL: URL
    private let runsLoop: Bool

    private var active = false
    private var capability = FolderSyncCapability(ObsidianWire.capability, policy: .untilSupported(recheck: 60))
    private var nextScanAt = Date.distantPast
    private var backoff = FolderSyncBackoff(initial: tickSeconds, limit: retryCapSeconds)
    private let worker = FolderSyncWorker()
    private var tickRunning = false
    private var retryPending = false
    private var wasHeld = false
    private var lastScanSucceeded = true
    private var retryWaiters: [CheckedContinuation<Void, Never>] = []
    /// Moves when a new pairing starts the first setup again, so a journal check already on
    /// its way can't clear or warn about the first send for the journal paired before.
    private var setupGeneration = 0

    static let tickSeconds: TimeInterval = 60
    private static let retryCapSeconds: TimeInterval = 15 * 60

    /// The time until the next scan after one that took `duration` seconds.
    static func scanInterval(afterScanTaking duration: TimeInterval) -> TimeInterval {
        guard duration > 0.6 else { return tickSeconds }
        return min(duration * 100, 15 * 60)
    }

    init(
        engine: ObsidianEngine,
        transport: any ObsidianJournalTransport,
        resolver: HomeBaseURLResolver,
        isHeld: @escaping @MainActor () -> Bool,
        clock: @escaping @Sendable () -> Date = Date.init,
        configURL: URL = ObsidianVaultLocator.defaultConfigURL,
        runsLoop: Bool = true
    ) {
        self.engine = engine
        self.transport = transport
        self.resolver = resolver
        self.isHeld = isHeld
        self.clock = clock
        self.configURL = configURL
        self.runsLoop = runsLoop
    }

    /// Picks up where the last launch left off.
    func start() async {
        await engine.load()
        wasHeld = isHeld()
        let state = await engine.currentState()
        if state.enabled, state.vaultPath != nil {
            active = true
            applySnapshot(await engine.snapshot())
            startLoop()
        }
        refreshPhase()
    }

    private func applySnapshot(_ next: ObsidianEngineSnapshot) {
        if snapshot != next {
            snapshot = next
        }
    }

    private func setPhase(_ next: Phase) {
        if phase != next {
            phase = next
        }
    }

    func refreshFoundVaults() {
#if DEBUG || SOLSTONE_TEST_SUPPORT
        if snapshotFoundVaultsLocked { return }
#endif
        foundVaults = ObsidianVaultLocator.foundVaults(configURL: configURL)
    }

    /// Scans Obsidian's local config off `@MainActor` so Home and Settings stay responsive.
    func refreshFoundVaultsAsync() async {
#if DEBUG || SOLSTONE_TEST_SUPPORT
        if snapshotFoundVaultsLocked { return }
#endif
        let url = configURL
        let vaults = await Task.detached(priority: .utility) {
            ObsidianVaultLocator.foundVaults(configURL: url)
        }.value
#if DEBUG || SOLSTONE_TEST_SUPPORT
        if snapshotFoundVaultsLocked { return }
#endif
        foundVaults = vaults
    }

#if DEBUG || SOLSTONE_TEST_SUPPORT
    func showFoundVaultsForSnapshot(_ vaults: [ObsidianFoundVault]) {
        snapshotFoundVaultsLocked = true
        foundVaults = vaults
    }
#endif

    func turnOn(_ url: URL) async {
        // Off the main thread: the first read of a protected folder can wait on a macOS prompt.
        let offs = offCount
        let choice = await Task.detached { ObsidianVaultChoice.evaluate(url) }.value
        guard offs == offCount else { return }
        switch choice {
        case .refusedNotAVault:
            refusal = .notAVault
            return
        case .refusedUnreadable:
            refusal = .unreadable
            return
        case .refusedUnusableName:
            refusal = .unusableName
            return
        case .accepted(let name):
            setupGeneration += 1
            let generation = setupGeneration
            let warning = alreadySynced
            refusal = nil
            alreadySynced = nil
            guard await engine.adoptVault(root: url, name: name) else {
                refusal = .notSaved
                if active && generation == setupGeneration { alreadySynced = warning }
                refreshPhase()
                return
            }
            if restartOwed { restartOwed = await !engine.restartFirstSetup() }
            guard offs == offCount else { return }
            await showUnsavedChoice()
            active = true
            wasHeld = isHeld()
            lastScanSucceeded = true
            capability.reset()
            nextScanAt = .distantPast
            applySnapshot(await engine.snapshot())
            startLoop()
            refreshPhase()
        }
    }

    /// Stops scanning and delivery. Nothing is removed from the journal, and what's waiting stays.
    func turnOff() async {
        offCount += 1
        active = false
        stopLoop()
        alreadySynced = nil
        await engine.look.choose { _ = await engine.setEnabled(false) }
        await finishTurningOff()
    }

    private func finishTurningOff() async {
        await showUnsavedChoice()
        refusal = offUnsaved ? .notSaved : nil
        applySnapshot(await engine.snapshot())
        refreshPhase()
        // It keeps trying to save that until it can.
        if offUnsaved { startLoop() }
    }

    /// Shows whether the owner's last choice is saved.
    private func showUnsavedChoice() async {
        let choice = await engine.unsavedChoice
        guard choice != unsavedChoice else { return }
        unsavedChoice = choice
        if choice == nil, refusal == .notSaved { refusal = nil }
    }

    /// The owner goes ahead although the journal has this vault from elsewhere.
    func continueAfterAlreadySynced() async {
        let warning = alreadySynced
        let generation = setupGeneration
        alreadySynced = nil
        let cleared = await engine.setFirstSendCleared(byOwner: true)
        await showUnsavedChoice()
        refusal = cleared ? nil : .notSaved
        if !cleared && active && generation == setupGeneration { alreadySynced = warning }
        nextScanAt = .distantPast
        if tickRunning { retryPending = true }
        applySnapshot(await engine.snapshot())
        refreshPhase()
        nudge()
    }

    /// The owner declines: the source stays off and nothing it read is kept.
    func cancelAfterAlreadySynced() async {
        offCount += 1
        alreadySynced = nil
        active = false
        stopLoop()
        await engine.look.choose { _ = await engine.discardUnsentVault() }
        await finishTurningOff()
    }

    /// A new pairing. On or off, the vault's notes go once more, after the same-name check.
    func restartFirstSetup() async {
        setupGeneration += 1
        alreadySynced = nil
        capability.reset()
        nextScanAt = .distantPast
        backoff.reset()
        restartOwed = true
        restartOwed = await !engine.restartFirstSetup()
        applySnapshot(await engine.snapshot())
        await showUnsavedChoice()
        refreshPhase()
        nudge()
    }

    /// Ends the loop as the app quits. Everything waiting is already on disk, except perhaps the owner's
    /// last choice, which is ahead of the last save here.
    func shutdown() async {
        stopLoop()
        await engine.look.quit { [engine] in await engine.saveWhatIsOwed(flushLastScan: true) }
    }

    func resumeAfterFailedUpdate(isCurrent: @MainActor () -> Bool) async {
        await showUnsavedChoice()
        if isCurrent(), active || offUnsaved { startLoop() }
    }

    /// Runs one pass soon, without waiting for the next tick.
    func nudge() {
        let currentlyHeld = isHeld()
        if wasHeld && !currentlyHeld {
            nextScanAt = .distantPast
            if tickRunning { retryPending = true }
        }
        wasHeld = currentlyHeld
        worker.wake()
    }

    /// Explicit owner retry: forces an immediate scan even if a tick is finishing.
    func retryNow() async {
        guard active else { return }
        nextScanAt = .distantPast
        backoff.reset()
        if tickRunning {
            retryPending = true
            await withCheckedContinuation { retryWaiters.append($0) }
            return
        }
        await tick()
    }

    private func startLoop() {
        guard runsLoop else { return }
        worker.start { [weak self] in
            guard let self else { return nil }
            await self.tick()
            let isRetryOwed = await self.engine.isRetryOwed
            return self.active || isRetryOwed ? .seconds(Self.tickSeconds) : nil
        }
        // It may be running already, to save an earlier off.
        worker.wake()
    }

    private func stopLoop() {
        worker.stop()
    }

    /// One pass: scan if it's time, then close windows and deliver unless held.
    func tick() async {
        if await engine.isRetryOwed {
            await engine.saveWhatIsOwed()
            await showUnsavedChoice()
        }
        guard active, !tickRunning else { return }
        tickRunning = true
        defer {
            tickRunning = false
            let waiters = retryWaiters
            retryWaiters.removeAll()
            for waiter in waiters { waiter.resume() }
        }
        repeat {
            let heldAtStart = isHeld()
            if wasHeld && !heldAtStart {
                nextScanAt = .distantPast
            }
            wasHeld = heldAtStart
            let forcedScan = retryPending
            retryPending = false
            let now = clock()
            if restartOwed {
                let restarted = await engine.restartFirstSetup()
                applySnapshot(await engine.snapshot())
                restartOwed = !restarted
                // Nothing goes to a new journal as if it were the last one.
                if restartOwed {
                    refreshPhase()
                    return
                }
            }
            let generation = setupGeneration
            let scanned = forcedScan || now >= nextScanAt ? await engine.scanIfCleared(now: now) : nil
            let didScan = scanned != nil
            if let scanned {
                applySnapshot(scanned)
                lastScanSucceeded = await engine.lastScanSucceeded
                if generation == setupGeneration && !retryPending {
                    nextScanAt = now.addingTimeInterval(Self.scanInterval(afterScanTaking: snapshot.lastWalkSeconds))
                }
            }
            if !isHeld() {
                let generation = setupGeneration
                let serverURL = await journalReadyForDelivery(generation: generation, now: now, didScan: didScan)
                if deliveryIsCurrent(generation) {
                    if lastScanSucceeded && !snapshot.vaultUnreadable && !heldAtStart && !retryPending {
                        applySnapshot(await engine.closeDueWindows(now: now))
                    }
                    if let serverURL { await sendOutbox(serverURL: serverURL, generation: generation, now: now) }
                }
            }
            let heldAtEnd = isHeld()
            if wasHeld && !heldAtEnd {
                nextScanAt = .distantPast
            }
            wasHeld = heldAtEnd
            applySnapshot(await engine.snapshot())
            refreshPhase()
        } while retryPending && active
    }

    private func refreshPhase() {
        guard active else {
            setPhase(.off)
            return
        }
        if snapshot.vaultUnreadable || snapshot.partUnreadable {
            setPhase(.needsAttention)
        } else if alreadySynced != nil {
            setPhase(.needsConfirmation)
        } else if isHeld() {
            setPhase(.paused)
        } else if capability.supported == false {
            setPhase(.waitingForJournalUpdate)
        } else if restartOwed || !snapshot.state.firstSendCleared {
            setPhase(.settingUp)
        } else {
            setPhase(.on)
        }
    }

    /// The paired journal's address, once it takes notes and this vault's first send is cleared.
    private func journalReadyForDelivery(generation: Int, now: Date, didScan: Bool) async -> String? {
        guard case .url(let serverURL) = await resolver.resolve(), deliveryIsCurrent(generation) else { return nil }
        do {
            if capability.needsCheck(at: now) {
                let listed = try await capability.check(using: transport, serverURL: serverURL)
                guard deliveryIsCurrent(generation) else { return nil }
                capability.record(listed, at: now)
            }
        } catch {
            Logger.upload.info("Obsidian capability check failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        guard capability.supported == true else { return nil }
        if alreadySynced != nil { return nil }
        let state = await engine.currentState()
        guard deliveryIsCurrent(generation) else { return nil }
        if !state.firstSendCleared {
            do {
                let vaults = try await transport.vaults(serverURL: serverURL)
                guard deliveryIsCurrent(generation) else { return nil }
                let matches = vaults.filter { $0.vault == state.vaultName }
                if let match = matches.max(by: { ($0.lastSyncedAt ?? "") < ($1.lastSyncedAt ?? "") }) {
                    alreadySynced = AlreadySynced(vault: match.vault, device: match.device, lastSyncedAt: match.lastSyncedAt)
                    return nil
                }
                guard await engine.setFirstSendCleared() else { return nil }
                if !didScan && deliveryIsCurrent(generation) {
                    nextScanAt = .distantPast
                    retryPending = true
                    return nil
                }
            } catch {
                Logger.upload.info("Obsidian vault list not read: \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }
        return deliveryIsCurrent(generation) ? serverURL : nil
    }

    private func deliveryIsCurrent(_ generation: Int) -> Bool {
        active && !restartOwed && generation == setupGeneration && !isHeld() && !Task.isCancelled
    }

    private func sendOutbox(serverURL: String, generation: Int, now: Date) async {
        guard backoff.isDue(at: now) else { return }
        let stagingDirectory = await engine.stagingDirectory
        for file in await engine.outboxFiles() {
            guard deliveryIsCurrent(generation) else { return }
            let answer = await transport.send(file: file, serverURL: serverURL, stagingDirectory: stagingDirectory) { [weak self] in
                await self?.deliveryIsCurrent(generation) == true
            }
            guard generation == setupGeneration else { return }
            switch answer {
            case .delivered:
                await engine.markDelivered(file)
                applySnapshot(await engine.snapshot())
                backoff.reset()
            case .invalid:
                await engine.setAside(file)
                applySnapshot(await engine.snapshot())
            case .ahead, .retry:
                if deliveryIsCurrent(generation) { backoff.deferUntilRetry(from: clock()) }
                return
            }
        }
    }
}

extension ObsidianVaultSource {
    static func make(appSupportDirectory: URL, journal: UploadClient = UploadClient(), resolver: HomeBaseURLResolver, isHeld: @escaping @MainActor () -> Bool, sourceTotals: SourceTotals? = nil) -> ObsidianVaultSource {
        ObsidianVaultSource(
            engine: ObsidianEngine(directory: appSupportDirectory.appendingPathComponent("Solstone/obsidian", isDirectory: true), sourceTotals: sourceTotals),
            transport: journal,
            resolver: resolver,
            isHeld: isHeld
        )
    }

    /// For the running app: the engine's own decisions are the status; this names them for AX.
    var axState: ObsidianSourceAXState {
        switch phase {
        case .off: return .off
        case .on, .settingUp: return .on
        case .paused: return .paused
        case .needsConfirmation: return .confirming
        case .waitingForJournalUpdate: return .waitingForJournalUpdate
        case .needsAttention: return .needsAttention
        }
    }
}
