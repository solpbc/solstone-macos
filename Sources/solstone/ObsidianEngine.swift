// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Darwin
import Foundation
import os

/// One pending entry owned by a table row, addressed by its window key and vault-relative path.
struct ObsidianPendingKey: Codable, Equatable, Hashable, Sendable {
    var windowKey: String
    var path: String
}

/// What the source remembers about one note. Survives turning the source off and on.
struct ObsidianTableRow: Codable, Equatable, Sendable {
    var mtimeMs: Int64
    var size: Int64
    var fileID: UInt64
    var contentHash: String?
    /// The `changed_at` of the last line this note produced. Nil if it has never produced one.
    var lastReportedMs: Int64?
    /// The last window sent for this note.
    var sentWindow: String?
    /// When this note was first found missing, while a delete is held for one scan.
    var heldSinceMs: Int64?
    var tooLarge: Bool = false
    /// Stable identity assigned when this row is first tracked; nil on legacy rows.
    var incarnation: String? = nil
    /// The path this note was most recently sealed under.
    var sealedPath: String? = nil
    /// Additional sealed paths absorbed by slot transfer that still require removal if never sealed over.
    var displacedSealedPaths: [String]? = nil
    /// Highest sealed window represented by `displacedSealedPaths`; nil when none remain.
    var displacedSealedWindow: String? = nil
    /// Pending window/path entries currently owned by this row; nil when empty.
    var pendingKeys: [ObsidianPendingKey]? = nil
}

private extension ObsidianTableRow {
    mutating func addPendingKey(_ key: ObsidianPendingKey) {
        if var keys = pendingKeys {
            if !keys.contains(key) {
                keys.append(key)
                pendingKeys = keys
            }
        } else {
            pendingKeys = [key]
        }
    }

    mutating func removePendingKey(_ key: ObsidianPendingKey) {
        guard var keys = pendingKeys else { return }
        keys.removeAll { $0 == key }
        pendingKeys = keys.isEmpty ? nil : keys
    }

    mutating func addDisplacedSealedPath(_ path: String) {
        if var paths = displacedSealedPaths {
            if !paths.contains(path) {
                paths.append(path)
                displacedSealedPaths = paths
            }
        } else {
            displacedSealedPaths = [path]
        }
    }

    mutating func removeDisplacedSealedPath(_ path: String) {
        guard var paths = displacedSealedPaths else {
            displacedSealedWindow = nil
            return
        }
        paths.removeAll { $0 == path }
        if paths.isEmpty {
            displacedSealedPaths = nil
            displacedSealedWindow = nil
        } else {
            displacedSealedPaths = paths
        }
    }
}

/// One note's waiting change in one window, persisted so nothing is lost across launches.
struct ObsidianPendingEntry: Codable, Sendable {
    var vault: String
    var change: ObsidianChange
    var path: String
    var previousPath: String?
    var changedAt: ObsidianStamp
    var observedAt: ObsidianStamp
    var text: String?
    var contentHash: String?
    /// True while the journal has never been told about this note.
    var firstSeen: Bool
    /// Identity of the owning table row when recorded; nil on legacy or removal entries.
    var incarnation: String? = nil
    /// Sealed window superseded by a removal entry.
    var replacesSealedWindow: String? = nil
    /// True only when first queued during the vault's initial scan (`!state.firstScanDone`).
    var initialSync: Bool? = nil

    var line: ObsidianNoteLine {
        ObsidianNoteLine(
            change: change, vault: vault, path: path, previousPath: previousPath,
            changedAt: changedAt, observedAt: observedAt, text: text, contentHash: contentHash
        )
    }
}

/// The source's own persisted settings. Carries no journal identity: what's waiting goes
/// to whichever journal is paired and confirmed when it's delivered.
struct ObsidianSourceState: Codable, Equatable, Sendable {
    var enabled = false
    var vaultPath: String?
    var vaultName: String?
    var firstSendCleared = false
    var firstScanDone = false
    var firstSyncTotal: Int?
    var firstSyncDelivered = 0
    /// When the last completed scan ran. Kept so a scan after the app was off still has it.
    var lastScanMs: Int64?
    /// Whether this vault's opening note list has been recorded into the lifetime counter store.
    /// Nil in older state files; treated as matching `firstScanDone`.
    var baselineSeeded: Bool?
    /// Folders that could not be listed when this vault was turned on, still awaiting baseline.
    var baselinePendingDirs: [String]?
    /// What each other vault this device has used remembers, by its folder's path.
    var knownVaults: [String: ObsidianVaultMemo]?
    /// True while re-confirming for a new pairing after a vault was previously cleared/scanned.
    /// Nil in older state files; decodes cleanly as nil.
    var returningSetup: Bool? = nil
}

/// The parts of the source's state that belong to one vault, kept while another is in use.
struct ObsidianVaultMemo: Codable, Equatable, Sendable {
    var firstSendCleared: Bool
    var firstScanDone: Bool
    var firstSyncTotal: Int?
    var firstSyncDelivered: Int
    var lastScanMs: Int64?
    var baselineSeeded: Bool?
    var baselinePendingDirs: [String]?
}

struct ObsidianEngineSnapshot: Equatable, Sendable {
    var state = ObsidianSourceState()
    var lastCheckedMs: Int64?
    var lastWalkSeconds: Double = 0
    var vaultUnreadable = false
    var partUnreadable = false
    var waiting = 0
    /// Count of sealed delivery files in `outboxRoot` (excludes unclosed 5-min pending windows and `setAside`).
    var sealedOutboxFiles = 0
    var notOnDevice = 0
    var tooLarge = 0
    var setAside = 0

    static let empty = ObsidianEngineSnapshot()
}

struct ObsidianOutboxFile: Equatable, Sendable {
    let url: URL
    let window: ObsidianWindow
}

/// What the owner chose last, while it isn't saved.
enum ObsidianUnsavedChoice: Sendable {
    /// To send the vault although the journal has one of its name.
    case goAhead
    case off
    /// Not to send it, which also turns it off and drops what it had waiting.
    case decline
}

/// The table, the pending windows and the outbox. All file work happens on this actor's
/// own queue so a long scan can't starve the cooperative pool.
actor ObsidianEngine {
    private let queue = DispatchSerialQueue(label: "app.solstone.observer.obsidian-engine")
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let directory: URL
    private let timeZone: @Sendable () -> TimeZone
    private let walker: @Sendable (URL) -> ObsidianVaultWalkResult
    private let sourceTotals: SourceTotals?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let fileManager = FileManager.default

    private var state = ObsidianSourceState()
    private var table: [String: ObsidianTableRow] = [:]
    private var pendingCount = 0
    private var outboxLines = 0
    private var setAsideCount = 0
    private var lastCheckedMs: Int64?
    private var lastWalkSeconds: Double = 0
    private var vaultUnreadable = false
    private var partUnreadable = false
    private var scanReadFailed = false
    private var notOnDevice = 0
    private var tooLarge = 0
    private var readBuffer: [UInt8] = []
    private var loaded = false
    /// Maximum encoded line bytes buffered in memory during `closeDueWindows` before
    /// spilling excess entries to a second `readEntry` pass.
    internal var inlineCloseBufferLimitBytes: Int = ObsidianWire.maxFileBytes
    internal private(set) var baselineHashCountForTesting = 0
    internal private(set) var readEntryCountForTesting = 0
    internal var readBufferCountForTesting: Int { readBuffer.count }

    internal func setInlineCloseBufferLimitForTesting(_ limit: Int) {
        inlineCloseBufferLimitBytes = limit
    }
    /// Whether the most recent scan completed and persisted without failure.
    private(set) var lastScanSucceeded = true
    /// What `state.json` holds, as far as this launch has read or saved it.
    private var savedState = ObsidianSourceState()
    private(set) var unsavedChoice: ObsidianUnsavedChoice?
    /// Minimum interval between disk checkpoints that persist only an idle `lastScanMs` advance.
    static let lastScanPersistIntervalMs: Int64 = 300_000

    private func statesMatchIgnoringLastScan(_ lhs: ObsidianSourceState, _ rhs: ObsidianSourceState) -> Bool {
        var a = lhs
        var b = rhs
        a.lastScanMs = nil
        b.lastScanMs = nil
        return a == b
    }

    /// Something couldn't be saved yet.
    var isRetryOwed: Bool { unsavedChoice != nil || !statesMatchIgnoringLastScan(state, savedState) }
    nonisolated let look = FolderSyncLook()
    private var isScanCutShort = false

    private func ensureReadBuffer() {
        if readBuffer.isEmpty {
            readBuffer = [UInt8](repeating: 0, count: 1 << 20)
        }
    }

    private var stateURL: URL { directory.appendingPathComponent("state.json") }
    private var tablesRoot: URL { directory.appendingPathComponent("tables", isDirectory: true) }
    private var pendingRoot: URL { directory.appendingPathComponent("pending", isDirectory: true) }
    private var outboxRoot: URL { directory.appendingPathComponent("outbox", isDirectory: true) }
    private var asideRoot: URL { directory.appendingPathComponent("aside", isDirectory: true) }
    var stagingDirectory: URL { directory.appendingPathComponent("staging", isDirectory: true) }
    private var commitStagingRoot: URL { directory.appendingPathComponent("commit-staging", isDirectory: true) }
    private var commitFileURL: URL { directory.appendingPathComponent("commit.json") }

    private struct StoredTable: Codable {
        var rows: [String: ObsidianTableRow]
    }

    private struct DiskCommit: Codable, Sendable {
        struct Move: Codable, Equatable, Sendable {
            var from: String
            var to: String
            var skipIfExists: Bool
        }
        var deletes: [String] = []
        var moves: [Move] = []
        var removeEmptyDirs: [String] = []

        var isEmpty: Bool { deletes.isEmpty && moves.isEmpty && removeEmptyDirs.isEmpty }
    }

    private enum CommitError: Error {
        case invalidPath(String)
        case syscall(Int32)
    }

    private enum PathPresence {
        case present
        case missing
    }

    init(
        directory: URL,
        timeZone: @escaping @Sendable () -> TimeZone = { TimeZone.autoupdatingCurrent },
        walker: @escaping @Sendable (URL) -> ObsidianVaultWalkResult = ObsidianVaultWalker.walk,
        sourceTotals: SourceTotals? = nil
    ) {
        self.directory = directory
        self.timeZone = timeZone
        self.walker = walker
        self.sourceTotals = sourceTotals
    }

    /// Reads what earlier launches left. Off the main thread, and only once.
    func load() {
        guard !loaded else { return }
        ensureBaseDirectories()
        guard recoverCommit(reloadIfApplied: false) else { return }
        loaded = true
        reloadFromDisk()
        for url in (try? fileManager.contentsOfDirectory(at: stagingDirectory, includingPropertiesForKeys: nil)) ?? [] {
            try? fileManager.removeItem(at: url)
        }
        for name in directoryNames(directory) where name.hasPrefix(".") && name.hasSuffix(".tmp") {
            try? fileManager.removeItem(at: directory.appendingPathComponent(name))
        }
        returnSetAsideFiles()
        reconcileLegacyOutboxPendingOverlap()
        pendingCount = Self.fileCount(under: pendingRoot)
        outboxLines = Self.outboxLineTotal(outboxRoot)
        setAsideCount = Self.fileCount(under: asideRoot)
    }

    private func ensureBaseDirectories() {
        for url in [directory, pendingRoot, outboxRoot, asideRoot, stagingDirectory, commitStagingRoot, tablesRoot] {
            try? fileManager.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
    }

    private func reloadFromDisk() {
        if let data = try? Data(contentsOf: stateURL), let decoded = try? decoder.decode(ObsidianSourceState.self, from: data) {
            state = decoded
        }
        savedState = state
        // The first scan saves its table and this flag together. A table without it is left from
        // before a new pairing, and would keep notes from the journal paired now.
        if let path = state.vaultPath, state.firstScanDone {
            table = loadTable(forVaultAt: path)
        } else {
            table = [:]
        }
        pendingCount = Self.fileCount(under: pendingRoot)
        outboxLines = Self.outboxLineTotal(outboxRoot)
        setAsideCount = Self.fileCount(under: asideRoot)
    }

    /// Runs `load()` (including `recoverCommit()`) if one-time startup has not finished,
    /// otherwise runs `recoverCommit()`. Returns false if a pending commit could not be applied.
    private func ensureRecovered() -> Bool {
        if !loaded {
            load()
            return loaded
        }
        return recoverCommit(reloadIfApplied: true)
    }

    /// Replays any persisted `commit.json` and clears `commit-staging/` without touching `staging/`.
    private func recoverCommit(reloadIfApplied: Bool = true) -> Bool {
        ensureBaseDirectories()
        var info = stat()
        guard lstat(commitFileURL.path, &info) == 0 else {
            let code = errno
            guard code == ENOENT else {
                Logger.upload.error("Obsidian commit marker unreadable (errno \(code))")
                return false
            }
            wipeCommitStaging()
            return true
        }
        do {
            let data = try Data(contentsOf: commitFileURL)
            let commit = try decoder.decode(DiskCommit.self, from: data)
            try apply(commit)
            if unlink(commitFileURL.path) != 0 && errno != ENOENT {
                throw CommitError.syscall(errno)
            }
            syncDirectory(directory)
            wipeCommitStaging()
            if reloadIfApplied {
                reloadFromDisk()
            }
            return true
        } catch {
            Logger.upload.error("Obsidian commit recovery failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private func wipeCommitStaging() {
        for url in (try? fileManager.contentsOfDirectory(at: commitStagingRoot, includingPropertiesForKeys: nil)) ?? [] {
            try? fileManager.removeItem(at: url)
        }
    }

    /// Reconciles windows present in both `outbox/` and `pending/` after a legacy mid-close crash.
    private func reconcileLegacyOutboxPendingOverlap() {
        let outboxWindows = Set(directoryNames(outboxRoot).compactMap(ObsidianWindow.init(key:)))
        guard !outboxWindows.isEmpty else { return }
        let overlapping = pendingWindows().filter { outboxWindows.contains($0) }
        guard !overlapping.isEmpty else { return }

        var nextTable = table
        var tableModified = false
        var incarnationToPath: [String: String] = [:]
        for (path, row) in nextTable {
            if let inc = row.incarnation { incarnationToPath[inc] = path }
        }
        var toDelete: [URL] = []
        var touchedWindowDirs: [URL] = []

        for window in overlapping {
            let outboxDir = windowDirectory(outboxRoot, window)
            var outboxHashes = Set<String>()
            for name in directoryNames(outboxDir) where !name.hasPrefix(".") && name.hasSuffix(ObsidianWire.fileSuffix) {
                let url = outboxDir.appendingPathComponent(name)
                guard let data = try? Data(contentsOf: url) else { continue }
                for line in data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true) {
                    outboxHashes.insert(ObsidianWire.sha256Hex(line))
                }
            }
            guard !outboxHashes.isEmpty else { continue }

            let pendingDir = windowDirectory(pendingRoot, window)
            var matchedAny = false
            for name in directoryNames(pendingDir).sorted(by: Self.bytewise) where !name.hasPrefix(".") && name.hasSuffix(".json") {
                let url = pendingDir.appendingPathComponent(name)
                guard case .entry(let entry) = readEntry(url) else { continue }
                let lineHash = ObsidianWire.sha256Hex(entry.line.encoded())
                guard outboxHashes.contains(lineHash) else { continue }
                toDelete.append(url)
                matchedAny = true

                guard entry.vault == state.vaultName else { continue }
                let item = ClosedItem(
                    windowKey: window.key, vault: entry.vault, path: entry.path,
                    previousPath: entry.previousPath, change: entry.change, incarnation: entry.incarnation
                )
                if let inc = entry.incarnation {
                    if let rowPath = incarnationToPath[inc], var row = nextTable[rowPath] {
                        let original = row
                        Self.applyClosedItem(item, onto: &row)
                        if row != original {
                            nextTable[rowPath] = row
                            tableModified = true
                        }
                    }
                } else if var row = nextTable[entry.path], row.incarnation == nil {
                    let original = row
                    Self.applyClosedItem(item, onto: &row)
                    if row != original {
                        nextTable[entry.path] = row
                        tableModified = true
                    }
                }
            }
            if matchedAny {
                touchedWindowDirs.append(pendingDir)
            }
        }

        if tableModified, let vaultPath = state.vaultPath {
            do {
                try writeDurably(encoder.encode(StoredTable(rows: nextTable)), to: tableFile(forVaultAt: vaultPath), flushDrive: true)
                table = nextTable
            } catch {
                Logger.upload.error("Obsidian table not saved during overlap reconciliation: \(error.localizedDescription, privacy: .public)")
                return
            }
        }
        for url in toDelete {
            try? fileManager.removeItem(at: url)
        }
        for dir in touchedWindowDirs {
            if directoryNames(dir).isEmpty {
                try? fileManager.removeItem(at: dir)
            }
        }
    }

    /// A refusal may be about this version of the app. Files set aside get another try,
    /// and go aside again if they're refused again.
    private func returnSetAsideFiles() {
        for window in directoryNames(asideRoot) {
            let source = asideRoot.appendingPathComponent(window, isDirectory: true)
            let destination = outboxRoot.appendingPathComponent(window, isDirectory: true)
            try? fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
            for name in directoryNames(source) where !name.hasPrefix(".") {
                let target = destination.appendingPathComponent(name)
                try? fileManager.removeItem(at: target)
                try? fileManager.moveItem(at: source.appendingPathComponent(name), to: target)
            }
            if directoryNames(source).isEmpty { try? fileManager.removeItem(at: source) }
        }
    }

    // MARK: - Settings

    func currentState() -> ObsidianSourceState { state }

    func snapshot() -> ObsidianEngineSnapshot {
        makeSnapshot(sealedOutbox: outboxFiles().count)
    }

    private func makeSnapshot(sealedOutbox: Int) -> ObsidianEngineSnapshot {
        setAsideCount = Self.fileCount(under: asideRoot)
        return ObsidianEngineSnapshot(
            state: state, lastCheckedMs: lastCheckedMs, lastWalkSeconds: lastWalkSeconds, vaultUnreadable: vaultUnreadable, partUnreadable: partUnreadable,
            waiting: pendingCount + outboxLines, sealedOutboxFiles: sealedOutbox, notOnDevice: notOnDevice,
            tooLarge: tooLarge, setAside: setAsideCount
        )
    }

    /// Turns the source on for a vault. A different vault than last time starts a fresh table;
    /// what's already waiting stays and still goes, because a vault isn't read until its first
    /// send is cleared. Returns false, with the source as it was,
    /// if that couldn't be saved.
    @discardableResult
    func adoptVault(root: URL, name: String) -> Bool {
        guard ensureRecovered() else { return false }
        // A vault that was declined goes first, or what it has waiting would go with this one's.
        if unsavedChoice == .decline, !discardUnsentVault() { return false }
        let previous = state
        if Self.fileCount(under: asideRoot) > 0 {
            returnSetAsideFiles()
            outboxLines = Self.outboxLineTotal(outboxRoot)
        }
        setAsideCount = Self.fileCount(under: asideRoot)
        if state.vaultPath != root.path {
            // Each vault keeps its own table, so one turned back on still finds what changed.
            var known = state.knownVaults ?? [:]
            if let current = state.vaultPath {
                known[current] = ObsidianVaultMemo(
                    firstSendCleared: state.firstSendCleared, firstScanDone: state.firstScanDone,
                    firstSyncTotal: state.firstSyncTotal, firstSyncDelivered: state.firstSyncDelivered,
                    lastScanMs: state.lastScanMs,
                    baselineSeeded: state.baselineSeeded,
                    baselinePendingDirs: state.baselinePendingDirs
                )
            }
            let memo = known.removeValue(forKey: root.path)
            state.knownVaults = known.isEmpty ? nil : known
            state.vaultPath = root.path
            state.firstSendCleared = memo?.firstSendCleared ?? false
            state.firstScanDone = memo?.firstScanDone ?? false
            state.firstSyncTotal = memo?.firstSyncTotal
            state.firstSyncDelivered = memo?.firstSyncDelivered ?? 0
            state.lastScanMs = memo?.lastScanMs
            state.baselineSeeded = memo?.baselineSeeded
            state.baselinePendingDirs = memo?.baselinePendingDirs
            state.returningSetup = nil
        }
        if state.firstSendCleared {
            state.returningSetup = nil
        }
        state.vaultName = name
        state.enabled = true
        guard saveState() else {
            state = previous
            return false
        }
        unsavedChoice = nil
        if previous.vaultPath != root.path {
            table = state.firstScanDone ? loadTable(forVaultAt: root.path) : [:]
            partUnreadable = false
            notOnDevice = 0
            tooLarge = 0
            lastCheckedMs = nil
        }
        vaultUnreadable = false
        return true
    }

    /// Returns false if the choice couldn't be saved, so the next launch may not have it.
    @discardableResult
    func setEnabled(_ enabled: Bool) -> Bool {
        if !enabled {
            // Declining a vault turned it off too.
            guard unsavedChoice != .decline else { return discardUnsentVault() }
            unsavedChoice = .off
        }
        guard ensureRecovered() else { return false }
        state.enabled = enabled
        return saveState()
    }

    /// Returns false if it didn't take effect.
    @discardableResult
    func setFirstSendCleared(byOwner: Bool = false) -> Bool {
        guard ensureRecovered() else { return false }
        state.firstSendCleared = true
        state.returningSetup = nil
        if !saveState(), byOwner { unsavedChoice = .goAhead }
        return true
    }

    /// A new pairing: the next scan sends the vault's current notes once, after the same-name
    /// check. Every vault's table and memo goes, so turning another on later starts the same way.
    /// The vault, the switch and everything waiting stay; what's waiting goes to the journal
    /// paired now. Returns false, with nothing changed, if it couldn't be saved.
    @discardableResult
    func restartFirstSetup() -> Bool {
        guard ensureRecovered() else { return false }
        let previous = state
        let wasConfirmed = state.firstSendCleared
            || state.firstScanDone
            || state.returningSetup == true
            || (state.knownVaults?.values.contains { $0.firstSendCleared || $0.firstScanDone } ?? false)
        state = ObsidianSourceState(
            enabled: state.enabled,
            vaultPath: state.vaultPath,
            vaultName: state.vaultName,
            returningSetup: wasConfirmed ? true : nil
        )
        guard saveState() else {
            state = previous
            return false
        }
        // The owner went ahead for the journal paired before.
        if unsavedChoice == .goAhead { unsavedChoice = nil }
        if Self.fileCount(under: asideRoot) > 0 {
            returnSetAsideFiles()
            outboxLines = Self.outboxLineTotal(outboxRoot)
        }
        setAsideCount = Self.fileCount(under: asideRoot)
        table = [:]
        try? fileManager.removeItem(at: tablesRoot)
        try? fileManager.createDirectory(at: tablesRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        lastCheckedMs = nil
        vaultUnreadable = false
        partUnreadable = false
        notOnDevice = 0
        tooLarge = 0
        return true
    }

    /// Declining the first-send warning leaves the source off. Only this vault's unsent
    /// changes go: its windows never reached the outbox, and what's there is another's.
    /// Returns false if that couldn't be saved.
    @discardableResult
    func discardUnsentVault() -> Bool {
        unsavedChoice = .decline
        guard ensureRecovered() else { return false }
        // Off from now on. Until that is saved, a restart goes back to this vault and what it has waiting.
        state.enabled = false
        let next = ObsidianSourceState(knownVaults: state.knownVaults)
        let vault = state.vaultName
        // Waiting changes carry only the vault's name. A cleared vault of the same name owns
        // them: this one hasn't been read since the last pairing.
        let anothers = (next.knownVaults ?? [:]).contains { path, memo in
            memo.firstSendCleared && URL(fileURLWithPath: path).lastPathComponent == vault
        }
        // Saved together with the choice, so a stop part-way can't leave a change that goes later.
        var commit = DiskCommit()
        for window in anothers ? [] : directoryNames(pendingRoot) {
            let directory = pendingRoot.appendingPathComponent(window, isDirectory: true)
            let unsent = directoryNames(directory).filter { name in
                guard name.hasSuffix(".json"),
                      case .entry(let entry) = readEntry(directory.appendingPathComponent(name)) else { return false }
                return entry.vault == vault
            }
            guard !unsent.isEmpty else { continue }
            commit.deletes += unsent.map { "pending/\(window)/\($0)" }
            commit.removeEmptyDirs.append("pending/\(window)")
        }
        if let path = state.vaultPath { commit.deletes.append(relativeTablePath(forVaultAt: path)) }
        do {
            let staged = try stageFile(encoder.encode(next))
            commit.moves.append(DiskCommit.Move(from: staged, to: "state.json", skipIfExists: false))
            syncDirectory(commitStagingRoot)
            try writeDurably(encoder.encode(commit), to: commitFileURL, flushDrive: true)
        } catch {
            wipeCommitStaging()
            Logger.upload.error("Obsidian decline not saved: \(error.localizedDescription, privacy: .public)")
            return false
        }
        // Applies it and reads the state and the counts again.
        guard recoverCommit() else { return false }
        unsavedChoice = nil
        lastCheckedMs = nil
        vaultUnreadable = false
        partUnreadable = false
        notOnDevice = 0
        tooLarge = 0
        return true
    }

    // MARK: - Scan

    private enum NoteRead {
        case note(text: String, hash: String)
        case tooLarge
        case unreadable
    }

    /// Reads and hashes a note. Opens the file for reading only.
    private func read(root: String, path: String) -> NoteRead {
        if look.isEnded { isScanCutShort = true }
        guard !isScanCutShort else { return .unreadable }
        let result = FolderSyncFiles.withoutMaterialization { readLocal(path: root + "/" + path) }
        if let result { return result }
        scanReadFailed = true
        return .unreadable
    }

    private func readLocal(path: String) -> NoteRead {
        ensureReadBuffer()
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            if errno != ENOENT { scanReadFailed = true }
            return .unreadable
        }
        defer { close(descriptor) }
        var data = Data()
        let capacity = readBuffer.count
        while true {
            let count = Darwin.read(descriptor, &readBuffer, capacity)
            if count < 0 {
                if errno == EINTR { continue }
                scanReadFailed = true
                return .unreadable
            }
            if count == 0 { break }
            data.append(contentsOf: readBuffer[0..<count])
            if data.count > ObsidianWire.maxNoteBytes { return .tooLarge }
        }
        let text = String(decoding: data, as: UTF8.self)
        let bytes = Data(text.utf8)
        guard bytes.count <= ObsidianWire.maxNoteBytes else { return .tooLarge }
        return .note(text: text, hash: ObsidianWire.sha256Hex(bytes))
    }

    private func lineFits(text: String, path: String) -> Bool {
        // Only a text this big can escape past a file's limit.
        guard text.utf8.count > 1_000_000 else { return true }
        let probe = ObsidianStamp(epochSeconds: 0, timeZone: TimeZone(secondsFromGMT: 0) ?? .gmt)
        return ObsidianNoteLine(
            change: .changed, vault: state.vaultName ?? "", path: path, previousPath: nil,
            changedAt: probe, observedAt: probe, text: text, contentHash: String(repeating: "0", count: 64)
        ).fitsInFile
    }

    /// The `changed` rule from the times table.
    private func changeStamp(
        mtimeMs: Int64, row: ObsidianTableRow?, contentChanged: Bool,
        observed: ObsidianStamp, nowMs: Int64, zone: TimeZone
    ) -> ObsidianStamp {
        let stamp = ObsidianStamp(milliseconds: mtimeMs, timeZone: zone)
        var notLater = false
        if contentChanged, let last = row?.lastReportedMs {
            notLater = stamp.epochSeconds <= ObsidianStamp(milliseconds: last, timeZone: zone).epochSeconds
        }
        if mtimeMs > nowMs || notLater || !stamp.isRepresentable { return observed }
        return stamp
    }

    /// One line per note per window: a window already sent for this note moves to the scan's
    /// time. If the scan is still inside that window, nil: a later scan picks the change up.
    /// A sent window later than now means the clock went back, so this is a different window
    /// and waiting for it could take any length of time.
    private func placeInWindow(
        _ stamp: ObsidianStamp, observedAt: ObsidianStamp, scan: ObsidianStamp, sentWindow: String?
    ) -> (changedAt: ObsidianStamp, observedAt: ObsidianStamp)? {
        guard let sentWindow, stamp.window.key <= sentWindow else { return (stamp, observedAt) }
        return scan.window.key == sentWindow ? nil : (scan, scan)
    }

    /// A rename with no edit of its own goes at the earliest change in its scan, so it reaches
    /// the journal at or before the edits Obsidian makes to the notes that link to it.
    private func renameStamp(anchorMs: Int64?, row: ObsidianTableRow, observed: ObsidianStamp, zone: TimeZone) -> ObsidianStamp {
        let candidate = anchorMs.map { ObsidianStamp(milliseconds: $0, timeZone: zone) } ?? observed
        // The journal drops anything earlier than the note's latest as stale.
        if let last = row.lastReportedMs, last > candidate.epochSeconds * 1000 {
            return ObsidianStamp(milliseconds: last, timeZone: zone)
        }
        return candidate
    }

    /// Scans only a vault whose first send is cleared, or returns nil. One the owner leaves or
    /// declines before then has nothing waiting that could go with the next vault's. The check
    /// is here so a vault can't be switched between it and the scan.
    func scanIfCleared(now: Date) -> ObsidianEngineSnapshot? {
        state.firstSendCleared ? scan(now: now) : nil
    }

    /// Walks the vault and turns what it finds into waiting changes.
    @discardableResult
    func scan(now: Date) -> ObsidianEngineSnapshot {
        guard ensureRecovered() else {
            lastScanSucceeded = false
            return makeSnapshot(sealedOutbox: 0)
        }
        guard state.enabled, let rootPath = state.vaultPath, let vault = state.vaultName else { return snapshot() }
        // Only the walk sets the pace: saving what it found waits on the disk,
        // and a stalled write says nothing about the size of the vault.
        let walkBegan = ContinuousClock.now
        let walked = walker(URL(fileURLWithPath: rootPath, isDirectory: true))
        let walkTime = ContinuousClock.now - walkBegan
        lastWalkSeconds = Double(walkTime.components.seconds) + Double(walkTime.components.attoseconds) / 1e18
        guard case .scanned(let walk) = walked else {
            vaultUnreadable = true
            lastScanSucceeded = false
            return snapshot()
        }
        vaultUnreadable = false
        scanReadFailed = false
        isScanCutShort = false
        let zone = timeZone()
        let nowMs = Self.milliseconds(now)
        let observed = ObsidianStamp(milliseconds: nowMs, timeZone: zone)
        let previousScanMs = state.lastScanMs
        let isFirstScan = !state.firstScanDone

        var nextTable = table
        var nextState = state
        var overlay = ScanOverlay()
        let diskWindowKeys = pendingWindows().map(\.key)
        var liveIncarnationCounts: [String: Int] = [:]
        var liveLegacyCount = 0
        for row in nextTable.values {
            if let inc = row.incarnation {
                liveIncarnationCounts[inc, default: 0] += 1
            } else {
                liveLegacyCount += 1
            }
        }

        var dirty = false
        var changedMtimes: [Int64] = []
        var emitted = 0
        var droppedInitialSync = 0
        var placeholders = walk.placeholderOnly.count
        var largeCount = 0
        var newPaths: [String] = []

        for (path, entry) in walk.notes {
            if entry.isPlaceholder {
                placeholders += 1
                if nextTable[path]?.heldSinceMs != nil {
                    nextTable[path]?.heldSinceMs = nil
                    dirty = true
                }
                continue
            }
            guard var row = nextTable[path] else {
                newPaths.append(path)
                continue
            }
            if row.heldSinceMs != nil {
                row.heldSinceMs = nil
                nextTable[path] = row
                dirty = true
            }
            if row.mtimeMs == entry.mtimeMs, row.size == entry.size {
                if row.fileID != entry.fileID {
                    row.fileID = entry.fileID
                    dirty = true
                }
                if row.tooLarge { largeCount += 1 }
                nextTable[path] = row
                continue
            }
            func markTooLarge() {
                row.mtimeMs = entry.mtimeMs
                row.size = entry.size
                row.fileID = entry.fileID
                row.tooLarge = true
                nextTable[path] = row
                largeCount += 1
                dirty = true
            }
            if entry.size > ObsidianWire.maxNoteBytes {
                markTooLarge()
                continue
            }
            switch read(root: rootPath, path: path) {
            case .unreadable:
                continue
            case .tooLarge:
                markTooLarge()
            case .note(let text, let hash):
                guard lineFits(text: text, path: path) else {
                    markTooLarge()
                    continue
                }
                let wasReported = row.lastReportedMs != nil
                let contentChanged = hash != row.contentHash || !wasReported
                let stamp = changeStamp(
                    mtimeMs: entry.mtimeMs, row: row, contentChanged: true,
                    observed: observed, nowMs: nowMs, zone: zone
                )
                let placed = contentChanged
                    ? placeInWindow(stamp, observedAt: observed, scan: observed, sentWindow: row.sentWindow)
                    : (stamp, observed)
                guard let placed else { continue }
                row.mtimeMs = entry.mtimeMs
                row.size = entry.size
                row.fileID = entry.fileID
                row.contentHash = hash
                row.tooLarge = false
                guard contentChanged else {
                    nextTable[path] = row
                    dirty = true
                    continue
                }
                guard stageChanged(
                    row: &row, rowIsNew: false, path: path, text: text, hash: hash,
                    changedAt: placed.changedAt, observedAt: placed.observedAt, observed: observed,
                    firstSeen: !wasReported, isFirstScan: isFirstScan, vault: vault,
                    overlay: &overlay, liveIncarnationCounts: liveIncarnationCounts, liveLegacyCount: liveLegacyCount
                ) else {
                    if overlay.stagingFailed { break }
                    continue
                }
                nextTable[path] = row
                dirty = true
                changedMtimes.append(entry.mtimeMs)
                emitted += 1
            }
            if overlay.stagingFailed { break }
        }
        if overlay.stagingFailed {
            wipeCommitStaging()
            lastScanSucceeded = false
            return snapshot()
        }

        // A note can grow past the limit and move in one step. It isn't gone: its file id is here.
        var tooLargeIDs = Set<UInt64>()
        for (path, entry) in walk.notes where entry.fileID != 0 {
            if entry.size > ObsidianWire.maxNoteBytes || nextTable[path]?.tooLarge == true { tooLargeIDs.insert(entry.fileID) }
        }
        var missing: [String] = []
        for path in nextTable.keys where walk.notes[path] == nil && !walk.placeholderOnly.contains(path) && !walk.isUnderUnreachableDirectory(path) {
            if let row = nextTable[path], row.fileID != 0, tooLargeIDs.contains(row.fileID) {
                if row.heldSinceMs != nil {
                    nextTable[path]?.heldSinceMs = nil
                    dirty = true
                }
                continue
            }
            missing.append(path)
        }
        missing.sort(by: Self.bytewise)
        placeholders += nextTable.keys.filter { walk.notes[$0] == nil && walk.isUnderUnreachableDirectory($0) }.count

        // Pair by file id, then by content. A note that was never reported, or is too large, pairs with nothing.
        var byFileID: [UInt64: String] = [:]
        var unpairedMissing = Set(missing)
        for path in missing {
            guard let row = nextTable[path], row.lastReportedMs != nil, !row.tooLarge, row.fileID != 0 else { continue }
            if byFileID[row.fileID] == nil { byFileID[row.fileID] = path }
        }
        var renames: [(old: String, new: String)] = []
        var unpairedNew: [String] = []
        for path in newPaths.sorted(by: Self.bytewise) {
            guard let entry = walk.notes[path] else { continue }
            if entry.size <= ObsidianWire.maxNoteBytes, entry.fileID != 0,
               let old = byFileID[entry.fileID], unpairedMissing.contains(old) {
                byFileID[entry.fileID] = nil
                unpairedMissing.remove(old)
                renames.append((old, path))
            } else {
                unpairedNew.append(path)
            }
        }
        var byHash: [String: [String]] = [:]
        for path in unpairedMissing.sorted(by: Self.bytewise) {
            guard let row = nextTable[path], row.lastReportedMs != nil, !row.tooLarge, let hash = row.contentHash else { continue }
            byHash[hash, default: []].append(path)
        }
        var remainingNew: [String] = []
        var unreadableSizes = Set<Int64>()
        if byHash.isEmpty {
            remainingNew = unpairedNew
        } else {
            for path in unpairedNew {
                guard let entry = walk.notes[path], entry.size <= ObsidianWire.maxNoteBytes else {
                    remainingNew.append(path)
                    continue
                }
                let hash: String
                switch read(root: rootPath, path: path) {
                case .note(_, let readHash):
                    hash = readHash
                case .tooLarge:
                    remainingNew.append(path)
                    continue
                case .unreadable:
                    // It could be the new name of any missing note of its size.
                    unreadableSizes.insert(entry.size)
                    continue
                }
                guard var candidates = byHash[hash], let old = candidates.first else {
                    remainingNew.append(path)
                    continue
                }
                candidates.removeFirst()
                byHash[hash] = candidates.isEmpty ? nil : candidates
                unpairedMissing.remove(old)
                renames.append((old, path))
            }
        }

        // Every note changed in this scan counts toward a rename's time, so settle them first.
        // Metadata that didn't move means no edit; only the others need reading here.
        for (old, new) in renames {
            guard let entry = walk.notes[new], let row = nextTable[old],
                  entry.mtimeMs != row.mtimeMs || entry.size != row.size,
                  case .note(_, let hash) = read(root: rootPath, path: new), hash != row.contentHash else { continue }
            changedMtimes.append(entry.mtimeMs)
        }
        changedMtimes += remainingNew.compactMap { path in
            walk.notes[path].flatMap { $0.size <= ObsidianWire.maxNoteBytes ? $0.mtimeMs : nil }
        }
        let renameAnchorMs = previousScanMs.flatMap { previous in
            changedMtimes.filter { $0 > previous && $0 <= nowMs }.min()
        }

        for (old, new) in renames {
            guard let entry = walk.notes[new], var row = nextTable[old],
                  case .note(let text, let hash) = read(root: rootPath, path: new) else {
                // Paired but unread: the old row stays as it is until the new path can be read.
                continue
            }
            let contentChanged = hash != row.contentHash
            let stamp = contentChanged
                ? changeStamp(mtimeMs: entry.mtimeMs, row: row, contentChanged: true, observed: observed, nowMs: nowMs, zone: zone)
                : renameStamp(anchorMs: renameAnchorMs, row: row, observed: observed, zone: zone)
            guard let placed = placeInWindow(stamp, observedAt: observed, scan: observed, sentWindow: row.sentWindow) else { continue }
            guard stageRenamed(
                row: &row, old: old, new: new, text: text, hash: hash,
                changedAt: placed.changedAt, observedAt: placed.observedAt, observed: observed,
                vault: vault, overlay: &overlay, droppedInitialSync: &droppedInitialSync
            ) else {
                if overlay.stagingFailed { break }
                continue
            }
            row.mtimeMs = entry.mtimeMs
            row.size = entry.size
            row.fileID = entry.fileID
            row.contentHash = hash
            row.heldSinceMs = nil
            nextTable[old] = nil
            nextTable[new] = row
            dirty = true
            emitted += 1
        }
        if overlay.stagingFailed {
            wipeCommitStaging()
            lastScanSucceeded = false
            return snapshot()
        }

        for path in remainingNew {
            guard let entry = walk.notes[path] else { continue }
            func addTooLarge() {
                let inc = UUID().uuidString
                nextTable[path] = ObsidianTableRow(
                    mtimeMs: entry.mtimeMs, size: entry.size, fileID: entry.fileID,
                    contentHash: nil, lastReportedMs: nil, sentWindow: nil, heldSinceMs: nil, tooLarge: true,
                    incarnation: inc
                )
                liveIncarnationCounts[inc, default: 0] += 1
                largeCount += 1
                dirty = true
            }
            if entry.size > ObsidianWire.maxNoteBytes {
                addTooLarge()
                continue
            }
            switch read(root: rootPath, path: path) {
            case .unreadable:
                unreadableSizes.insert(entry.size)
                continue
            case .tooLarge:
                addTooLarge()
            case .note(let text, let hash):
                guard lineFits(text: text, path: path) else {
                    addTooLarge()
                    continue
                }
                let changedAt = changeStamp(mtimeMs: entry.mtimeMs, row: nil, contentChanged: false,
                                            observed: observed, nowMs: nowMs, zone: zone)
                let inc = UUID().uuidString
                var row = ObsidianTableRow(
                    mtimeMs: entry.mtimeMs, size: entry.size, fileID: entry.fileID, contentHash: hash,
                    lastReportedMs: changedAt.epochSeconds * 1000, sentWindow: nil, heldSinceMs: nil, tooLarge: false,
                    incarnation: inc
                )
                guard stageChanged(
                    row: &row, rowIsNew: true, path: path, text: text, hash: hash,
                    changedAt: changedAt, observedAt: observed, observed: observed,
                    firstSeen: true, isFirstScan: isFirstScan, vault: vault,
                    overlay: &overlay, liveIncarnationCounts: liveIncarnationCounts, liveLegacyCount: liveLegacyCount
                ) else {
                    if overlay.stagingFailed { break }
                    continue
                }
                nextTable[path] = row
                liveIncarnationCounts[inc, default: 0] += 1
                dirty = true
                emitted += 1
            }
            if overlay.stagingFailed { break }
        }
        if overlay.stagingFailed {
            wipeCommitStaging()
            lastScanSucceeded = false
            return snapshot()
        }

        // A placeholder or folder this scan can't see into, with no row, may be a missing note's new name.
        var directoriesWithRows = Set<String>()
        if !walk.unreachableDirectories.isEmpty {
            for path in nextTable.keys {
                var ancestor = path[...]
                while let slash = ancestor.lastIndex(of: "/") {
                    ancestor = ancestor[..<slash]
                    directoriesWithRows.insert(String(ancestor))
                }
            }
        }
        // A stub or folder says nothing about size, so it could be any missing note. A dataless
        // file keeps its size, so it can only be one of the same size.
        let anyNoteCouldBeThere = walk.placeholderOnly.contains { nextTable[$0] == nil }
            || walk.unreachableDirectories.contains { !directoriesWithRows.contains($0) }
        var placeholderSizes = Set<Int64>()
        for (path, entry) in walk.notes where entry.isPlaceholder && nextTable[path] == nil { placeholderSizes.insert(entry.size) }

        for path in unpairedMissing.sorted(by: Self.bytewise) {
            guard var row = nextTable[path] else { continue }
            if unreadableSizes.contains(row.size) {
                continue
            }
            guard let heldSince = row.heldSinceMs else {
                row.heldSinceMs = nowMs
                nextTable[path] = row
                dirty = true
                continue
            }
            if anyNoteCouldBeThere || placeholderSizes.contains(row.size) {
                continue
            }
            // Held for a scan with no partner: a real delete, at the moment it was first missed.
            let firstMissed = ObsidianStamp(milliseconds: heldSince, timeZone: zone)
            let outcome = processConfirmedDeletion(
                path: path, row: row, firstMissed: firstMissed, observed: observed,
                vault: vault, diskWindowKeys: diskWindowKeys,
                nextTable: &nextTable, overlay: &overlay,
                droppedInitialSync: &droppedInitialSync, emitted: &emitted
            )
            switch outcome {
            case .applied:
                if let inc = row.incarnation {
                    if let count = liveIncarnationCounts[inc] {
                        liveIncarnationCounts[inc] = count > 1 ? count - 1 : nil
                    }
                } else {
                    liveLegacyCount = max(0, liveLegacyCount - 1)
                }
                nextTable[path] = nil
                dirty = true
            case .deferred:
                continue
            case .stagingFailed:
                break
            }
            if overlay.stagingFailed { break }
        }
        if overlay.stagingFailed || isScanCutShort {
            wipeCommitStaging()
            lastScanSucceeded = false
            return snapshot()
        }

        var commit = DiskCommit()
        var pendingDelta = 0
        for rel in overlay.entries.keys.sorted() {
            guard let slot = overlay.entries[rel] else { continue }
            let wasOnDisk = overlay.existedOnDisk.contains(rel)
            switch slot {
            case .staged(let meta):
                guard let stagedRel = meta.stagedRelative else { continue }
                commit.moves.append(DiskCommit.Move(from: stagedRel, to: rel, skipIfExists: false))
                if !wasOnDisk { pendingDelta += 1 }
            case .deleted:
                if wasOnDisk {
                    commit.deletes.append(rel)
                    pendingDelta -= 1
                }
            }
        }
        for windowKey in overlay.touchedWindowsForCleanup.sorted() {
            commit.removeEmptyDirs.append("pending/\(windowKey)")
        }
        let nextPendingCount = max(0, pendingCount + pendingDelta)

        let needsVaultBaseline = !(nextState.baselineSeeded ?? nextState.firstScanDone)
        if isFirstScan {
            nextState.firstScanDone = true
            nextState.firstSyncTotal = emitted > 0 ? emitted : nil
            nextState.firstSyncDelivered = 0
        } else if droppedInitialSync > 0, var total = nextState.firstSyncTotal {
            total = max(nextState.firstSyncDelivered, total - droppedInitialSync)
            if total == 0 || nextPendingCount + outboxLines == 0 {
                nextState.firstSyncTotal = nil
                nextState.firstSyncDelivered = 0
            } else {
                nextState.firstSyncTotal = total
            }
        }
        nextState.lastScanMs = nowMs

        let nonLastScanStateChangedBeforeBaseline = !statesMatchIgnoringLastScan(nextState, savedState)
        let hasPendingChanges = !commit.isEmpty

        if dirty {
            do {
                let tableData = try encoder.encode(StoredTable(rows: nextTable))
                let stagedTable = try stageFile(tableData)
                commit.moves.append(DiskCommit.Move(from: stagedTable, to: relativeTablePath(forVaultAt: rootPath), skipIfExists: false))
            } catch {
                wipeCommitStaging()
                lastScanSucceeded = false
                Logger.upload.error("Obsidian table not staged: \(error.localizedDescription, privacy: .public)")
                return snapshot()
            }
        } else if !hasPendingChanges && nonLastScanStateChangedBeforeBaseline && sourceTotals != nil {
            do {
                let probe = try stageFile(Data())
                unlink(directory.appendingPathComponent(probe).path)
            } catch {
                wipeCommitStaging()
                lastScanSucceeded = false
                Logger.upload.error("Obsidian commit staging unavailable: \(error.localizedDescription, privacy: .public)")
                return snapshot()
            }
        }

        if let sourceTotals {
            applySourceTotalsBaseline(sourceTotals, walk: walk, needsVaultBaseline: needsVaultBaseline, nextState: &nextState)
        }

        let nonLastScanNeedsPersist = !statesMatchIgnoringLastScan(nextState, savedState)
        let lastScanCheckpointDue: Bool = {
            guard let persisted = savedState.lastScanMs else { return true }
            return nowMs >= persisted && nowMs - persisted >= Self.lastScanPersistIntervalMs
        }()
        let needsCommit = dirty || hasPendingChanges || unsavedChoice != nil || nonLastScanNeedsPersist
        var didPersist = false
        if !needsCommit {
            if lastScanCheckpointDue {
                do {
                    try writeDurably(encoder.encode(nextState), to: stateURL)
                    didPersist = true
                } catch {
                    lastScanSucceeded = false
                    Logger.upload.error("Obsidian state not saved: \(error.localizedDescription, privacy: .public)")
                    return snapshot()
                }
            }
        } else {
            do {
                let stateData = try encoder.encode(nextState)
                let stagedState = try stageFile(stateData)
                commit.moves.append(DiskCommit.Move(from: stagedState, to: "state.json", skipIfExists: false))
                syncDirectory(commitStagingRoot)
                let commitData = try encoder.encode(commit)
                try writeDurably(commitData, to: commitFileURL, flushDrive: true)
            } catch {
                wipeCommitStaging()
                lastScanSucceeded = false
                Logger.upload.error("Obsidian scan commit not staged: \(error.localizedDescription, privacy: .public)")
                return snapshot()
            }
            do {
                try apply(commit)
                if unlink(commitFileURL.path) != 0 && errno != ENOENT {
                    throw CommitError.syscall(errno)
                }
                syncDirectory(directory)
                wipeCommitStaging()
                didPersist = true
            } catch {
                lastScanSucceeded = false
                Logger.upload.error("Obsidian scan commit failed: \(error.localizedDescription, privacy: .public)")
                return makeSnapshot(sealedOutbox: 0)
            }
        }

        if walk.unsendableNames > 0 {
            Logger.upload.info("Obsidian scan skipped \(walk.unsendableNames, privacy: .public) notes whose names the journal can't take")
        }
        table = nextTable
        state = nextState
        if didPersist { noteSaved() }
        pendingCount = nextPendingCount
        lastCheckedMs = nowMs
        notOnDevice = placeholders
        tooLarge = largeCount
        partUnreadable = scanReadFailed || !walk.failedDirectories.isEmpty
        lastScanSucceeded = true
        return snapshot()
    }

    private func applySourceTotalsBaseline(
        _ sourceTotals: SourceTotals,
        walk: ObsidianVaultWalk,
        needsVaultBaseline: Bool,
        nextState: inout ObsidianSourceState
    ) {
        let hasPendingDirs = !(nextState.baselinePendingDirs?.isEmpty ?? true)
        if !needsVaultBaseline && !hasPendingDirs && !sourceTotals.needsObsidianBaseline {
            return
        }
        let allKnownPaths = Set(walk.notes.keys).union(walk.placeholderOnly)
        if needsVaultBaseline {
            baselineHashCountForTesting += allKnownPaths.count
            let hashes = allKnownPaths.map { ObsidianWire.sha256Hex(Data($0.utf8)) }
            let outcome = sourceTotals.recordObsidianBaseline(hashes: hashes)
            if outcome == .applied || outcome == .unchanged {
                nextState.baselineSeeded = true
                nextState.baselinePendingDirs = walk.unreachableDirectories.isEmpty ? nil : walk.unreachableDirectories.sorted()
            } else {
                nextState.baselineSeeded = false
                nextState.baselinePendingDirs = nil
            }
        } else if let pendingDirs = nextState.baselinePendingDirs, !pendingDirs.isEmpty {
            let pathsUnderPending = allKnownPaths.filter { Self.isPath($0, underAnyOf: pendingDirs) }
            baselineHashCountForTesting += pathsUnderPending.count
            let hashes = pathsUnderPending.map { ObsidianWire.sha256Hex(Data($0.utf8)) }
            let outcome: SourceTotalsOutcome = hashes.isEmpty
                ? .unchanged
                : sourceTotals.recordObsidianBaseline(hashes: hashes)
            if outcome == .applied || outcome == .unchanged {
                let stillPending = walk.unreachableDirectories
                    .filter { Self.isDirectory($0, withinAnyOf: pendingDirs) }
                    .sorted()
                nextState.baselinePendingDirs = stillPending.isEmpty ? nil : stillPending
            }
        } else {
            // Existing installs whose first scan finished before a counter baseline persisted.
            baselineHashCountForTesting += allKnownPaths.count
            let hashes = allKnownPaths.map { ObsidianWire.sha256Hex(Data($0.utf8)) }
            _ = sourceTotals.applyBaseline(hashes: hashes)
        }
    }

    private static func isPath(_ path: String, underAnyOf directories: [String]) -> Bool {
        directories.contains { path.hasPrefix($0 + "/") }
    }

    private static func isDirectory(_ directory: String, withinAnyOf directories: [String]) -> Bool {
        directories.contains { directory == $0 || directory.hasPrefix($0 + "/") }
    }

    private static func bytewise(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf8.lexicographicallyPrecedes(rhs.utf8)
    }

    private static func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded(.down))
    }

    // MARK: - Pending windows

    private func windowDirectory(_ root: URL, _ window: ObsidianWindow) -> URL {
        root.appendingPathComponent(window.key, isDirectory: true)
    }

    private func relativePendingPath(windowKey: String, vault: String, path: String) -> String {
        "pending/\(windowKey)/\(ObsidianWire.sha256Hex(Data("\(vault)\u{0}\(path)".utf8))).json"
    }

    private enum EntryRead {
        case missing
        case entry(ObsidianPendingEntry)
        case corrupt
        case unreadable
    }

    private func readEntry(_ url: URL) -> EntryRead {
        readEntryCountForTesting += 1
        ensureReadBuffer()
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            return errno == ENOENT ? .missing : .unreadable
        }
        defer { close(descriptor) }
        var data = Data()
        let capacity = readBuffer.count
        while true {
            let count = Darwin.read(descriptor, &readBuffer, capacity)
            if count < 0 {
                if errno == EINTR { continue }
                return .unreadable
            }
            if count == 0 { break }
            data.append(contentsOf: readBuffer[0..<count])
        }
        guard let entry = try? decoder.decode(ObsidianPendingEntry.self, from: data) else { return .corrupt }
        return .entry(entry)
    }

    private struct PendingMeta: Sendable {
        var vault: String
        var change: ObsidianChange
        var path: String
        var previousPath: String?
        var changedAt: ObsidianStamp
        var observedAt: ObsidianStamp
        var firstSeen: Bool
        var incarnation: String?
        var replacesSealedWindow: String?
        var initialSync: Bool?
        var stagedRelative: String?

        init(entry: ObsidianPendingEntry, stagedRelative: String? = nil) {
            self.vault = entry.vault
            self.change = entry.change
            self.path = entry.path
            self.previousPath = entry.previousPath
            self.changedAt = entry.changedAt
            self.observedAt = entry.observedAt
            self.firstSeen = entry.firstSeen
            self.incarnation = entry.incarnation
            self.replacesSealedWindow = entry.replacesSealedWindow
            self.initialSync = entry.initialSync
            self.stagedRelative = stagedRelative
        }
    }

    private enum PendingMetaRead {
        case missing
        case meta(PendingMeta)
        case corrupt
        case unreadable
    }

    private enum OverlaySlot {
        case staged(PendingMeta)
        case deleted
    }

    private struct ScanOverlay {
        var entries: [String: OverlaySlot] = [:]
        var existedOnDisk: Set<String> = []
        var touchedWindowsForCleanup: Set<String> = []
        var extraWindows: Set<String> = []
        var stagedByIncarnation: [String: [(relative: String, windowKey: String, path: String)]] = [:]
        var stagingFailed = false
    }

    private func overlayWindowKeys(diskWindows: [String], overlay: ScanOverlay) -> [String] {
        var keys = Set(diskWindows)
        keys.formUnion(overlay.extraWindows)
        return keys.sorted()
    }

    private func readPendingMeta(relative: String, overlay: ScanOverlay) -> PendingMetaRead {
        switch overlay.entries[relative] {
        case .deleted:
            return .missing
        case .staged(let meta):
            return .meta(meta)
        case nil:
            switch readEntry(directory.appendingPathComponent(relative)) {
            case .missing: return .missing
            case .corrupt: return .corrupt
            case .unreadable: return .unreadable
            case .entry(let entry): return .meta(PendingMeta(entry: entry))
            }
        }
    }

    private func readFullEntry(relative: String, overlay: ScanOverlay) -> EntryRead {
        switch overlay.entries[relative] {
        case .deleted:
            return .missing
        case .staged(let meta):
            guard let stagedRel = meta.stagedRelative else { return .missing }
            return readEntry(directory.appendingPathComponent(stagedRel))
        case nil:
            return readEntry(directory.appendingPathComponent(relative))
        }
    }

    private func stagePending(_ entry: ObsidianPendingEntry, windowKey: String, overlay: inout ScanOverlay) -> Bool {
        let rel = relativePendingPath(windowKey: windowKey, vault: entry.vault, path: entry.path)
        do {
            if overlay.entries[rel] == nil {
                if try pathPresence(directory.appendingPathComponent(rel).path) == .present {
                    overlay.existedOnDisk.insert(rel)
                }
            }
            let data = try encoder.encode(entry)
            let stagedRel = try stageFile(data)
            if case .staged(let previous) = overlay.entries[rel], let oldStaged = previous.stagedRelative {
                unlink(directory.appendingPathComponent(oldStaged).path)
            }
            overlay.entries[rel] = .staged(PendingMeta(entry: entry, stagedRelative: stagedRel))
            overlay.extraWindows.insert(windowKey)
            if let inc = entry.incarnation, entry.change != .removed {
                overlay.stagedByIncarnation[inc, default: []].append((rel, windowKey, entry.path))
            }
            return true
        } catch {
            overlay.stagingFailed = true
            Logger.upload.error("Obsidian pending entry not staged: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private func deletePending(relative: String, windowKey: String, overlay: inout ScanOverlay) {
        if overlay.entries[relative] == nil {
            var info = stat()
            if lstat(directory.appendingPathComponent(relative).path, &info) == 0 {
                overlay.existedOnDisk.insert(relative)
            }
        }
        if case .staged(let previous) = overlay.entries[relative], let oldStaged = previous.stagedRelative {
            unlink(directory.appendingPathComponent(oldStaged).path)
        }
        overlay.entries[relative] = .deleted
        overlay.touchedWindowsForCleanup.insert(windowKey)
    }

    private static func maxWindow(_ lhs: String?, _ rhs: String?) -> String? {
        switch (lhs, rhs) {
        case (nil, let right): return right
        case (let left, nil): return left
        case (let left?, let right?): return left >= right ? left : right
        }
    }

    private static func applySlotTransfer(
        onto row: inout ObsidianTableRow,
        origin: String,
        sentWindow: String?,
        asDisplaced: Bool = false,
        preserveSealedWindow: Bool = false
    ) {
        if asDisplaced {
            if preserveSealedWindow {
                row.sentWindow = maxWindow(row.sentWindow, sentWindow)
            } else if row.sealedPath != origin {
                row.displacedSealedWindow = maxWindow(row.displacedSealedWindow, sentWindow)
            }
            if row.sealedPath != origin {
                row.addDisplacedSealedPath(origin)
            }
            return
        }
        row.sentWindow = maxWindow(row.sentWindow, sentWindow)
        if row.sealedPath == nil || row.sealedPath == origin {
            let removedOrigin = row.displacedSealedPaths?.contains(origin) == true
            let priorDisplacedWindow = row.displacedSealedWindow
            row.sealedPath = origin
            row.removeDisplacedSealedPath(origin)
            if removedOrigin {
                row.sentWindow = maxWindow(row.sentWindow, priorDisplacedWindow)
            }
        } else {
            row.addDisplacedSealedPath(origin)
        }
        if row.displacedSealedPaths?.isEmpty ?? true {
            row.displacedSealedWindow = nil
        }
    }

    private func hasPendingEntryOutside(
        windowKey: String,
        row: ObsidianTableRow,
        vault: String,
        overlay: ScanOverlay
    ) -> Bool {
        if (row.pendingKeys ?? []).contains(where: { $0.windowKey != windowKey }) {
            return true
        }
        if let inc = row.incarnation {
            var seen = Set<String>()
            for item in overlay.stagedByIncarnation[inc] ?? [] where item.windowKey != windowKey {
                guard seen.insert(item.relative).inserted else { continue }
                if case .meta(let meta) = readPendingMeta(relative: item.relative, overlay: overlay),
                   meta.change != .removed && meta.incarnation == inc {
                    return true
                }
            }
        }
        return false
    }

    /// Stages a `.changed` entry into the scan overlay, coalescing same-incarnation writes,
    /// adopting pending `.removed` slots, and bumping/deferring on conflicting incarnations.
    private func stageChanged(
        row: inout ObsidianTableRow,
        rowIsNew: Bool,
        path: String,
        text: String,
        hash: String,
        changedAt: ObsidianStamp,
        observedAt: ObsidianStamp,
        observed: ObsidianStamp,
        firstSeen: Bool,
        isFirstScan: Bool,
        vault: String,
        overlay: inout ScanOverlay,
        liveIncarnationCounts: [String: Int],
        liveLegacyCount: Int
    ) -> Bool {
        var candidates: [(changedAt: ObsidianStamp, observedAt: ObsidianStamp)] = [(changedAt, observedAt)]
        if observed.window.key != changedAt.window.key && observed.window.key != row.sentWindow {
            candidates.append((observed, observed))
        }
        for candidate in candidates {
            let windowKey = candidate.changedAt.window.key
            let rel = relativePendingPath(windowKey: windowKey, vault: vault, path: path)
            var entry = ObsidianPendingEntry(
                vault: vault, change: .changed, path: path, previousPath: nil,
                changedAt: candidate.changedAt, observedAt: candidate.observedAt,
                text: text, contentHash: hash, firstSeen: firstSeen,
                incarnation: row.incarnation, replacesSealedWindow: nil,
                initialSync: isFirstScan ? true : nil
            )
            var adoptRemovedWindow: String?
            var adoptRemovedSlot = false
            switch readPendingMeta(relative: rel, overlay: overlay) {
            case .unreadable:
                return false
            case .missing, .corrupt:
                break
            case .meta(let existing):
                if existing.change == .removed {
                    entry.firstSeen = false
                    entry.initialSync = nil
                    adoptRemovedSlot = true
                    adoptRemovedWindow = existing.replacesSealedWindow
                } else if existing.incarnation != row.incarnation {
                    let existingHeld: Bool
                    if let inc = existing.incarnation {
                        existingHeld = (liveIncarnationCounts[inc] ?? 0) > 0
                    } else {
                        existingHeld = liveLegacyCount > 0
                    }
                    if rowIsNew && !existingHeld {
                        entry.change = .changed
                        entry.previousPath = nil
                        entry.firstSeen = true
                        entry.incarnation = row.incarnation
                        entry.initialSync = isFirstScan ? true : nil
                    } else {
                        continue
                    }
                } else {
                    let mergedInitial: Bool? = (existing.initialSync == true || entry.initialSync == true) ? true : nil
                    switch existing.change {
                    case .changed:
                        entry.firstSeen = existing.firstSeen
                        entry.initialSync = mergedInitial
                    case .renamed:
                        entry.change = .renamed
                        entry.previousPath = existing.previousPath
                        entry.firstSeen = false
                        entry.initialSync = mergedInitial
                    case .removed:
                        break
                    }
                }
            }
            guard stagePending(entry, windowKey: windowKey, overlay: &overlay) else { return false }
            if adoptRemovedSlot {
                Self.applySlotTransfer(onto: &row, origin: path, sentWindow: adoptRemovedWindow)
            }
            row.addPendingKey(ObsidianPendingKey(windowKey: windowKey, path: path))
            row.lastReportedMs = candidate.changedAt.epochSeconds * 1000
            return true
        }
        return false
    }

    /// Stages a `.renamed` entry into the scan overlay, collapsing same-window chains without
    /// deleting `source` before `target` is staged, handling `.removed` targets and displaced paths.
    private func stageRenamed(
        row: inout ObsidianTableRow,
        old: String,
        new: String,
        text: String,
        hash: String,
        changedAt: ObsidianStamp,
        observedAt: ObsidianStamp,
        observed: ObsidianStamp,
        vault: String,
        overlay: inout ScanOverlay,
        droppedInitialSync: inout Int
    ) -> Bool {
        let rowWasSealed = (row.sentWindow != nil || row.sealedPath != nil)
        var candidates: [(changedAt: ObsidianStamp, observedAt: ObsidianStamp, isBumped: Bool)] = [(changedAt, observedAt, false)]
        if observed.window.key != changedAt.window.key && observed.window.key != row.sentWindow {
            candidates.append((observed, observed, true))
        }
        for candidate in candidates {
            let windowKey = candidate.changedAt.window.key
            let sourceRel = relativePendingPath(windowKey: windowKey, vault: vault, path: old)
            let targetRel = relativePendingPath(windowKey: windowKey, vault: vault, path: new)

            let sourceMeta: PendingMeta?
            switch readPendingMeta(relative: sourceRel, overlay: overlay) {
            case .unreadable:
                continue
            case .missing, .corrupt:
                sourceMeta = nil
            case .meta(let meta):
                sourceMeta = (meta.change != .removed && meta.incarnation == row.incarnation) ? meta : nil
            }

            let targetRead = readPendingMeta(relative: targetRel, overlay: overlay)
            switch targetRead {
            case .unreadable:
                continue
            case .missing, .corrupt:
                var entry = ObsidianPendingEntry(
                    vault: vault, change: .renamed, path: new, previousPath: old,
                    changedAt: candidate.changedAt, observedAt: candidate.observedAt,
                    text: text, contentHash: hash, firstSeen: false,
                    incarnation: row.incarnation, replacesSealedWindow: nil, initialSync: nil
                )
                var emitDisplacedRemoveOld = false
                if let src = sourceMeta {
                    entry.initialSync = src.initialSync
                    switch src.change {
                    case .changed where src.firstSeen && !rowWasSealed && (row.displacedSealedPaths?.isEmpty ?? true):
                        entry.change = .changed
                        entry.previousPath = nil
                        entry.firstSeen = true
                    case .renamed:
                        if src.previousPath?.utf8.elementsEqual(new.utf8) == true {
                            entry.change = .changed
                            entry.previousPath = nil
                            entry.firstSeen = false
                        } else {
                            entry.previousPath = src.previousPath
                        }
                        if row.displacedSealedPaths?.contains(old) == true {
                            emitDisplacedRemoveOld = true
                        }
                    default:
                        break
                    }
                }
                guard stagePending(entry, windowKey: windowKey, overlay: &overlay) else { return false }
                if emitDisplacedRemoveOld {
                    let effectiveSentWindow = Self.maxWindow(row.sentWindow, row.displacedSealedWindow)
                    let removedOld = ObsidianPendingEntry(
                        vault: vault, change: .removed, path: old, previousPath: nil,
                        changedAt: candidate.changedAt, observedAt: candidate.observedAt,
                        text: nil, contentHash: nil, firstSeen: false,
                        incarnation: nil, replacesSealedWindow: effectiveSentWindow, initialSync: nil
                    )
                    guard stagePending(removedOld, windowKey: windowKey, overlay: &overlay) else { return false }
                    row.removeDisplacedSealedPath(old)
                    row.removePendingKey(ObsidianPendingKey(windowKey: windowKey, path: old))
                } else if sourceMeta != nil {
                    deletePending(relative: sourceRel, windowKey: windowKey, overlay: &overlay)
                    row.removePendingKey(ObsidianPendingKey(windowKey: windowKey, path: old))
                }
                row.addPendingKey(ObsidianPendingKey(windowKey: windowKey, path: new))
                row.lastReportedMs = candidate.changedAt.epochSeconds * 1000
                return true

            case .meta(let targetMeta):
                if targetMeta.change == .removed && !candidate.isBumped,
                   row.incarnation != nil,
                   !rowWasSealed,
                   row.displacedSealedPaths?.isEmpty ?? true,
                   let src = sourceMeta,
                   !hasPendingEntryOutside(windowKey: windowKey, row: row, vault: vault, overlay: overlay) {
                    let entry = ObsidianPendingEntry(
                        vault: vault, change: .changed, path: new, previousPath: nil,
                        changedAt: candidate.changedAt, observedAt: candidate.observedAt,
                        text: text, contentHash: hash, firstSeen: false,
                        incarnation: row.incarnation, replacesSealedWindow: nil, initialSync: nil
                    )
                    guard stagePending(entry, windowKey: windowKey, overlay: &overlay) else { return false }
                    deletePending(relative: sourceRel, windowKey: windowKey, overlay: &overlay)
                    if src.initialSync == true {
                        droppedInitialSync += 1
                    }
                    row.removePendingKey(ObsidianPendingKey(windowKey: windowKey, path: old))
                    row.addPendingKey(ObsidianPendingKey(windowKey: windowKey, path: new))
                    Self.applySlotTransfer(onto: &row, origin: new, sentWindow: targetMeta.replacesSealedWindow)
                    row.lastReportedMs = candidate.changedAt.epochSeconds * 1000
                    return true
                }
                continue
            }
        }
        return false
    }

    private enum DeleteOutcome {
        case applied
        case deferred
        case stagingFailed
    }

    private struct DroppedPending {
        var relative: String
        var windowKey: String
        var path: String
        var meta: PendingMeta
    }

    private enum PlannedTargetAction {
        case slotTransfer(
            origin: String,
            asDisplaced: Bool,
            preserveSealedWindow: Bool,
            restamp: (oldRel: String, oldWindowKey: String, entry: ObsidianPendingEntry)?,
            markRereport: Bool
        )
        case emitRemoved(
            windowKey: String,
            origin: String,
            changedAt: ObsidianStamp,
            observedAt: ObsidianStamp,
            replacesSealedWindow: String?
        )
    }

    private func processConfirmedDeletion(
        path: String,
        row: ObsidianTableRow,
        firstMissed: ObsidianStamp,
        observed: ObsidianStamp,
        vault: String,
        diskWindowKeys: [String],
        nextTable: inout [String: ObsidianTableRow],
        overlay: inout ScanOverlay,
        droppedInitialSync: inout Int,
        emitted: inout Int
    ) -> DeleteOutcome {
        if row.lastReportedMs == nil,
           row.sentWindow == nil,
           row.sealedPath == nil,
           (row.displacedSealedPaths ?? []).isEmpty,
           (row.pendingKeys ?? []).isEmpty {
            return .applied
        }

        let allWindows = overlayWindowKeys(diskWindows: diskWindowKeys, overlay: overlay)
        var dropped: [DroppedPending] = []
        var droppedKeys = Set<String>()
        var missingPendingKey = false
        var hitFirstSeen = false

        if let inc = row.incarnation {
            var seenRel = Set<String>()
            for key in row.pendingKeys ?? [] {
                let rel = relativePendingPath(windowKey: key.windowKey, vault: vault, path: key.path)
                guard seenRel.insert(rel).inserted else { continue }
                switch readPendingMeta(relative: rel, overlay: overlay) {
                case .unreadable:
                    return .deferred
                case .missing, .corrupt:
                    missingPendingKey = true
                case .meta(let meta):
                    if meta.vault == vault && meta.incarnation == inc && meta.change != .removed {
                        dropped.append(DroppedPending(relative: rel, windowKey: key.windowKey, path: key.path, meta: meta))
                        droppedKeys.insert(rel)
                    } else {
                        missingPendingKey = true
                    }
                }
            }
            for item in overlay.stagedByIncarnation[inc] ?? [] {
                guard seenRel.insert(item.relative).inserted else { continue }
                switch readPendingMeta(relative: item.relative, overlay: overlay) {
                case .unreadable:
                    return .deferred
                case .meta(let meta) where meta.vault == vault && meta.incarnation == inc && meta.change != .removed:
                    dropped.append(DroppedPending(relative: item.relative, windowKey: item.windowKey, path: item.path, meta: meta))
                    droppedKeys.insert(item.relative)
                default:
                    break
                }
            }
        } else {
            var currentPath = path
            walkLoop: for windowKey in allWindows.reversed() {
                if let sent = row.sentWindow, windowKey == sent {
                    break walkLoop
                }
                let rel = relativePendingPath(windowKey: windowKey, vault: vault, path: currentPath)
                switch readPendingMeta(relative: rel, overlay: overlay) {
                case .unreadable:
                    return .deferred
                case .corrupt:
                    break walkLoop
                case .missing:
                    continue
                case .meta(let meta):
                    if meta.incarnation != nil || meta.change == .removed {
                        break walkLoop
                    }
                    guard meta.vault == vault else { continue }
                    dropped.append(DroppedPending(relative: rel, windowKey: windowKey, path: currentPath, meta: meta))
                    droppedKeys.insert(rel)
                    if meta.firstSeen {
                        hitFirstSeen = true
                        break walkLoop
                    }
                    if meta.change == .renamed, let prev = meta.previousPath {
                        currentPath = prev
                    }
                }
            }
        }

        let wasSealed: Bool
        if row.incarnation != nil {
            wasSealed = row.sentWindow != nil || row.sealedPath != nil || missingPendingKey
        } else {
            wasSealed = row.sentWindow != nil || row.sealedPath != nil || (row.lastReportedMs != nil && !hitFirstSeen)
        }

        var targets: [String] = []
        var seenTargets = Set<String>()
        if wasSealed {
            let droppedSorted = dropped.sorted { lhs, rhs in
                if lhs.meta.changedAt.epochSeconds != rhs.meta.changedAt.epochSeconds {
                    return lhs.meta.changedAt.epochSeconds < rhs.meta.changedAt.epochSeconds
                }
                if lhs.windowKey != rhs.windowKey { return lhs.windowKey < rhs.windowKey }
                return Self.bytewise(lhs.path, rhs.path)
            }
            let earliestPrev = droppedSorted.compactMap { $0.meta.change == .renamed ? $0.meta.previousPath : nil }.first
            let origin = row.sealedPath ?? earliestPrev ?? path
            if seenTargets.insert(origin).inserted {
                targets.append(origin)
            }
        }
        for displaced in (row.displacedSealedPaths ?? []).sorted(by: Self.bytewise) {
            if seenTargets.insert(displaced).inserted {
                targets.append(displaced)
            }
        }

        // All-or-nothing pre-check before mutating overlay or nextTable.
        let effectiveSentWindow = Self.maxWindow(row.sentWindow, row.displacedSealedWindow)
        var plans: [PlannedTargetAction] = []
        for origin in targets {
            if origin != path, let occupant = nextTable[origin], occupant.lastReportedMs != nil {
                var restampPlan: (oldRel: String, oldWindowKey: String, entry: ObsidianPendingEntry)?
                var markRereport = false
                var hasNewer = false
                var highestAtOrBelow: (windowKey: String, relative: String)?
                var occupantHasCrossPathOrRenamedPending = false
                var oMissingPendingKey = false
                var oHitFirstSeen = false
                let sw = effectiveSentWindow
                let overlaySnapshot = overlay

                if let occInc = occupant.incarnation {
                    var seenOcc = Set<String>()

                    func inspectOccupantKey(windowKey: String, relative: String, fromPendingKeys: Bool) -> Bool {
                        guard seenOcc.insert(relative).inserted else { return true }
                        if droppedKeys.contains(relative) {
                            if fromPendingKeys { oMissingPendingKey = true }
                            return true
                        }
                        switch readPendingMeta(relative: relative, overlay: overlaySnapshot) {
                        case .unreadable:
                            return false
                        case .missing, .corrupt:
                            if fromPendingKeys { oMissingPendingKey = true }
                            return true
                        case .meta(let meta):
                            guard meta.vault == vault, meta.change != .removed, meta.incarnation == occInc else {
                                if fromPendingKeys { oMissingPendingKey = true }
                                return true
                            }
                            if meta.path != origin || meta.change == .renamed {
                                occupantHasCrossPathOrRenamedPending = true
                            }
                            if meta.path == origin, let sw {
                                if windowKey > sw {
                                    hasNewer = true
                                } else if highestAtOrBelow == nil || windowKey > highestAtOrBelow!.windowKey {
                                    highestAtOrBelow = (windowKey, relative)
                                }
                            }
                            return true
                        }
                    }

                    for key in occupant.pendingKeys ?? [] {
                        let rel = relativePendingPath(windowKey: key.windowKey, vault: vault, path: key.path)
                        guard inspectOccupantKey(windowKey: key.windowKey, relative: rel, fromPendingKeys: true) else {
                            return .deferred
                        }
                    }
                    for item in overlay.stagedByIncarnation[occInc] ?? [] {
                        guard inspectOccupantKey(windowKey: item.windowKey, relative: item.relative, fromPendingKeys: false) else {
                            return .deferred
                        }
                    }
                } else {
                    var currentPath = origin
                    occWalk: for windowKey in allWindows.reversed() {
                        if let sent = occupant.sentWindow, windowKey == sent {
                            break occWalk
                        }
                        let rel = relativePendingPath(windowKey: windowKey, vault: vault, path: currentPath)
                        if droppedKeys.contains(rel) {
                            continue
                        }
                        switch readPendingMeta(relative: rel, overlay: overlaySnapshot) {
                        case .unreadable:
                            return .deferred
                        case .corrupt:
                            break occWalk
                        case .missing:
                            continue
                        case .meta(let meta):
                            if meta.incarnation != nil || meta.change == .removed {
                                break occWalk
                            }
                            guard meta.vault == vault else { continue }
                            if meta.path != origin || meta.change == .renamed {
                                occupantHasCrossPathOrRenamedPending = true
                            }
                            if currentPath == origin, let sw {
                                if windowKey > sw {
                                    hasNewer = true
                                } else if highestAtOrBelow == nil || windowKey > highestAtOrBelow!.windowKey {
                                    highestAtOrBelow = (windowKey, rel)
                                }
                            }
                            if meta.firstSeen {
                                oHitFirstSeen = true
                                break occWalk
                            }
                            if meta.change == .renamed, let prev = meta.previousPath {
                                currentPath = prev
                            }
                        }
                    }
                }

                let oWasSealed: Bool
                if occupant.incarnation != nil {
                    oWasSealed = occupant.sentWindow != nil || occupant.sealedPath != nil || oMissingPendingKey
                } else {
                    oWasSealed = occupant.sentWindow != nil || occupant.sealedPath != nil || (occupant.lastReportedMs != nil && !oHitFirstSeen)
                }
                let asDisplaced = occupant.sealedPath == nil && occupantHasCrossPathOrRenamedPending

                if let sw, !hasNewer {
                    if let candidateEntry = highestAtOrBelow {
                        guard observed.window.key > sw else { return .deferred }
                        let obsRel = relativePendingPath(windowKey: observed.window.key, vault: vault, path: origin)
                        let obsRead = droppedKeys.contains(obsRel) ? PendingMetaRead.missing : readPendingMeta(relative: obsRel, overlay: overlay)
                        switch obsRead {
                        case .missing, .corrupt:
                            break
                        case .unreadable, .meta:
                            return .deferred
                        }
                        switch readFullEntry(relative: candidateEntry.relative, overlay: overlay) {
                        case .unreadable:
                            return .deferred
                        case .missing, .corrupt:
                            markRereport = occupant.sentWindow.map { $0 <= sw } ?? true
                        case .entry(var fullEntry):
                            fullEntry.changedAt = observed
                            fullEntry.observedAt = observed
                            restampPlan = (candidateEntry.relative, candidateEntry.windowKey, fullEntry)
                        }
                    } else {
                        markRereport = occupant.sentWindow.map { $0 <= sw } ?? true
                    }
                }
                plans.append(.slotTransfer(
                    origin: origin,
                    asDisplaced: asDisplaced,
                    preserveSealedWindow: oWasSealed,
                    restamp: restampPlan,
                    markRereport: markRereport
                ))
            } else {
                var candidate = firstMissed
                if let sw = effectiveSentWindow, candidate.window.key <= sw {
                    candidate = observed
                }
                var candRel = relativePendingPath(windowKey: candidate.window.key, vault: vault, path: origin)
                var candRead = droppedKeys.contains(candRel) ? PendingMetaRead.missing : readPendingMeta(relative: candRel, overlay: overlay)
                if case .unreadable = candRead { return .deferred }
                if case .meta(let existing) = candRead, existing.change != .removed {
                    candidate = observed
                    candRel = relativePendingPath(windowKey: candidate.window.key, vault: vault, path: origin)
                    candRead = droppedKeys.contains(candRel) ? PendingMetaRead.missing : readPendingMeta(relative: candRel, overlay: overlay)
                    if case .unreadable = candRead { return .deferred }
                }
                if let sw = effectiveSentWindow, sw == candidate.window.key {
                    return .deferred
                }
                if case .meta(let existing) = candRead {
                    guard existing.change == .removed else { return .deferred }
                    let mergedReplaces = Self.maxWindow(effectiveSentWindow, existing.replacesSealedWindow)
                    if mergedReplaces != existing.replacesSealedWindow {
                        plans.append(.emitRemoved(
                            windowKey: candidate.window.key, origin: origin,
                            changedAt: existing.changedAt, observedAt: existing.observedAt,
                            replacesSealedWindow: mergedReplaces
                        ))
                    }
                } else {
                    plans.append(.emitRemoved(
                        windowKey: candidate.window.key, origin: origin,
                        changedAt: candidate, observedAt: candidate,
                        replacesSealedWindow: effectiveSentWindow
                    ))
                }
            }
        }

        // Apply planned mutations into overlay and nextTable.
        for item in dropped {
            deletePending(relative: item.relative, windowKey: item.windowKey, overlay: &overlay)
            if item.meta.initialSync == true {
                droppedInitialSync += 1
            }
        }
        for plan in plans {
            switch plan {
            case .emitRemoved(let windowKey, let origin, let changedAt, let observedAt, let replaces):
                let entry = ObsidianPendingEntry(
                    vault: vault, change: .removed, path: origin, previousPath: nil,
                    changedAt: changedAt, observedAt: observedAt,
                    text: nil, contentHash: nil, firstSeen: false,
                    incarnation: nil, replacesSealedWindow: replaces, initialSync: nil
                )
                guard stagePending(entry, windowKey: windowKey, overlay: &overlay) else { return .stagingFailed }
                emitted += 1
            case .slotTransfer(let origin, let asDisplaced, let preserveSealedWindow, let restamp, let markRereport):
                guard var occupant = nextTable[origin] else { continue }
                if let restamp {
                    let newWindowKey = restamp.entry.changedAt.window.key
                    guard stagePending(restamp.entry, windowKey: newWindowKey, overlay: &overlay) else { return .stagingFailed }
                    deletePending(relative: restamp.oldRel, windowKey: restamp.oldWindowKey, overlay: &overlay)
                    occupant.removePendingKey(ObsidianPendingKey(windowKey: restamp.oldWindowKey, path: origin))
                    occupant.addPendingKey(ObsidianPendingKey(windowKey: newWindowKey, path: origin))
                    occupant.lastReportedMs = max(occupant.lastReportedMs ?? Int64.min, restamp.entry.changedAt.epochSeconds * 1000)
                }
                Self.applySlotTransfer(
                    onto: &occupant,
                    origin: origin,
                    sentWindow: effectiveSentWindow,
                    asDisplaced: asDisplaced,
                    preserveSealedWindow: preserveSealedWindow
                )
                if markRereport {
                    occupant.mtimeMs = Int64.min
                    occupant.contentHash = nil
                }
                nextTable[origin] = occupant
            }
        }
        return .applied
    }

    // MARK: - Closing windows

    private struct ClosedItem {
        var windowKey: String
        var vault: String
        var path: String
        var previousPath: String?
        var change: ObsidianChange
        var incarnation: String?
    }

    private struct InactiveTableCache {
        var rows: [String: ObsidianTableRow]
        var byIncarnation: [String: String]
        var modified: Bool
    }

    private static func applyClosedItem(_ item: ClosedItem, onto row: inout ObsidianTableRow) {
        if item.change != .removed {
            let consumedDisplaced = row.displacedSealedPaths?.contains {
                $0 == item.path || $0 == item.previousPath
            } == true
            let priorDisplacedWindow = row.displacedSealedWindow
            row.removeDisplacedSealedPath(item.path)
            if let prev = item.previousPath {
                row.removeDisplacedSealedPath(prev)
            }
            if row.sentWindow == nil || item.windowKey >= row.sentWindow! {
                let priorSentWindow = row.sentWindow
                row.sentWindow = item.windowKey
                if let oldSealed = row.sealedPath, oldSealed != item.path, oldSealed != item.previousPath {
                    row.addDisplacedSealedPath(oldSealed)
                    row.displacedSealedWindow = maxWindow(row.displacedSealedWindow, priorSentWindow)
                }
                row.sealedPath = item.path
            } else if row.sealedPath == nil || row.sealedPath == item.previousPath {
                row.sealedPath = item.path
            } else if row.sealedPath != item.path {
                row.addDisplacedSealedPath(item.path)
                row.displacedSealedWindow = maxWindow(row.displacedSealedWindow, item.windowKey)
            }
            if consumedDisplaced {
                row.sentWindow = maxWindow(row.sentWindow, priorDisplacedWindow)
            }
        }
        row.removePendingKey(ObsidianPendingKey(windowKey: item.windowKey, path: item.path))
    }

    private func cachedInactiveTable(
        forVaultAt vaultPath: String,
        cache: inout [String: InactiveTableCache]
    ) -> InactiveTableCache {
        if let existing = cache[vaultPath] { return existing }
        let rows = loadTable(forVaultAt: vaultPath)
        var byInc: [String: String] = [:]
        for (path, row) in rows {
            if let rowInc = row.incarnation { byInc[rowInc] = path }
        }
        let entry = InactiveTableCache(rows: rows, byIncarnation: byInc, modified: false)
        cache[vaultPath] = entry
        return entry
    }

    private func pendingWindows() -> [ObsidianWindow] {
        directoryNames(pendingRoot).compactMap(ObsidianWindow.init(key:)).sorted()
    }

    /// Windows that have closed become outbox files; their pending entries go. None
    /// close while the current vault's first send isn't cleared.
    @discardableResult
    func closeDueWindows(now: Date) -> ObsidianEngineSnapshot {
        guard ensureRecovered() else { return makeSnapshot(sealedOutbox: 0) }
        guard state.firstSendCleared else { return makeSnapshot(sealedOutbox: listOutboxFiles().count) }
        let zone = timeZone()
        var commit = DiskCommit()
        var batchEvents: [SourceTotals.ObsidianEvent] = []
        var closedItems: [ClosedItem] = []
        var totalPendingRemoved = 0
        var totalOutboxAdded = 0
        let currentVaultUnseeded = state.baselineSeeded == false
        let pendingDirs = state.baselinePendingDirs ?? []

        for window in pendingWindows() {
            guard let close = window.closeDate(timeZone: zone), close <= now else { continue }
            let windowDir = windowDirectory(pendingRoot, window)
            guard let names = try? fileManager.contentsOfDirectory(atPath: windowDir.path) else { continue }
            var ordered: [(key: ObsidianLineSortKey, name: String, url: URL, vault: String, path: String, change: ObsidianChange, previousPath: String?, incarnation: String?, encodedLine: Data?)] = []
            var bufferedEncodedBytes = 0
            var corruptDeletes: [String] = []
            var sawUnreadable = false

            for name in names where !name.hasPrefix(".") && name.hasSuffix(".json") {
                let url = windowDir.appendingPathComponent(name)
                switch readEntry(url) {
                case .entry(let entry):
                    let encoded = entry.line.encoded()
                    let retained: Data?
                    if bufferedEncodedBytes + encoded.count <= inlineCloseBufferLimitBytes {
                        retained = encoded
                        bufferedEncodedBytes += encoded.count
                    } else {
                        retained = nil
                    }
                    ordered.append((entry.line.sortKey, name, url, entry.vault, entry.path, entry.change, entry.previousPath, entry.incarnation, retained))
                case .corrupt:
                    Logger.upload.error("Obsidian pending entry can't be decoded; scheduled for removal")
                    corruptDeletes.append("pending/\(window.key)/\(name)")
                case .unreadable:
                    Logger.upload.error("Obsidian pending entry unreadable; window stays pending")
                    sawUnreadable = true
                case .missing:
                    continue
                }
                if sawUnreadable { break }
            }
            if sawUnreadable { continue }

            if ordered.isEmpty {
                if !corruptDeletes.isEmpty {
                    commit.deletes.append(contentsOf: corruptDeletes)
                    commit.removeEmptyDirs.append("pending/\(window.key)")
                    totalPendingRemoved += corruptDeletes.count
                } else {
                    try? fileManager.removeItem(at: windowDir)
                }
                continue
            }
            ordered.sort { $0.key < $1.key }

            var accumulator = ObsidianFileAccumulator()
            var windowMoves: [DiskCommit.Move] = []
            var windowStaged: [String] = []
            var windowFailed = false

            func abandonWindow() {
                Logger.upload.error("Obsidian window not closed; it stays pending")
                for stagedRel in windowStaged {
                    unlink(directory.appendingPathComponent(stagedRel).path)
                }
                windowFailed = true
            }

            for item in ordered {
                let encodedLine: Data
                if let cached = item.encodedLine {
                    encodedLine = cached
                } else {
                    guard case .entry(let entry) = readEntry(item.url) else {
                        abandonWindow()
                        break
                    }
                    encodedLine = entry.line.encoded()
                }
                if let finished = accumulator.add(encodedLine) {
                    do {
                        let stagedRel = try stageFile(finished)
                        windowStaged.append(stagedRel)
                        windowMoves.append(DiskCommit.Move(
                            from: stagedRel,
                            to: "outbox/\(window.key)/\(ObsidianWire.fileName(for: finished))",
                            skipIfExists: true
                        ))
                    } catch {
                        abandonWindow()
                        break
                    }
                }
            }
            if !windowFailed, let finished = accumulator.finish() {
                do {
                    let stagedRel = try stageFile(finished)
                    windowStaged.append(stagedRel)
                    windowMoves.append(DiskCommit.Move(
                        from: stagedRel,
                        to: "outbox/\(window.key)/\(ObsidianWire.fileName(for: finished))",
                        skipIfExists: true
                    ))
                } catch {
                    abandonWindow()
                }
            }
            if windowFailed { continue }

            if sourceTotals != nil {
                for item in ordered {
                    let isCurrentVault = item.vault == state.vaultName
                    if isCurrentVault && currentVaultUnseeded { continue }
                    let hash = ObsidianWire.sha256Hex(Data(item.path.utf8))
                    switch item.change {
                    case .changed:
                        if isCurrentVault && !pendingDirs.isEmpty && Self.isPath(item.path, underAnyOf: pendingDirs) {
                            continue
                        }
                        batchEvents.append(.added(hash))
                    case .renamed:
                        let from = item.previousPath.map { ObsidianWire.sha256Hex(Data($0.utf8)) }
                        batchEvents.append(.renamed(from: from, to: hash))
                    case .removed:
                        batchEvents.append(.removed(hash))
                    }
                }
            }

            commit.deletes.append(contentsOf: corruptDeletes)
            for item in ordered {
                commit.deletes.append("pending/\(window.key)/\(item.name)")
                closedItems.append(ClosedItem(
                    windowKey: window.key, vault: item.vault, path: item.path,
                    previousPath: item.previousPath, change: item.change, incarnation: item.incarnation
                ))
            }
            commit.moves.append(contentsOf: windowMoves)
            commit.removeEmptyDirs.append("pending/\(window.key)")
            totalPendingRemoved += corruptDeletes.count + ordered.count
            totalOutboxAdded += ordered.count
        }

        guard !commit.isEmpty else { return makeSnapshot(sealedOutbox: listOutboxFiles().count) }

        var nextTable = table
        var activeTableModified = false
        var activeByIncarnation: [String: String] = [:]
        for (path, row) in nextTable {
            if let inc = row.incarnation { activeByIncarnation[inc] = path }
        }
        let knownVaultPaths = (state.knownVaults ?? [:]).keys.sorted()
        var allVaultPaths = Set(knownVaultPaths)
        if let activePath = state.vaultPath { allVaultPaths.insert(activePath) }
        var vaultsByFolderName: [String: [String]] = [:]
        for vaultPath in allVaultPaths.sorted() {
            let folderName = URL(fileURLWithPath: vaultPath, isDirectory: true).lastPathComponent
            vaultsByFolderName[folderName, default: []].append(vaultPath)
        }
        var inactiveTables: [String: InactiveTableCache] = [:]

        for item in closedItems {
            if let inc = item.incarnation {
                if let rowPath = activeByIncarnation[inc], var row = nextTable[rowPath] {
                    let original = row
                    Self.applyClosedItem(item, onto: &row)
                    if row != original {
                        nextTable[rowPath] = row
                        activeTableModified = true
                    }
                    continue
                }
                for vaultPath in knownVaultPaths {
                    var cached = cachedInactiveTable(forVaultAt: vaultPath, cache: &inactiveTables)
                    if let rowPath = cached.byIncarnation[inc], var row = cached.rows[rowPath] {
                        let original = row
                        Self.applyClosedItem(item, onto: &row)
                        if row != original {
                            cached.rows[rowPath] = row
                            cached.modified = true
                            inactiveTables[vaultPath] = cached
                        }
                        break
                    }
                }
            } else if item.vault == state.vaultName {
                if var row = nextTable[item.path], row.incarnation == nil {
                    let original = row
                    Self.applyClosedItem(item, onto: &row)
                    if row != original {
                        nextTable[item.path] = row
                        activeTableModified = true
                    }
                }
            } else if let matches = vaultsByFolderName[item.vault], matches.count == 1,
                      let targetVaultPath = matches.first, targetVaultPath != state.vaultPath {
                var cached = cachedInactiveTable(forVaultAt: targetVaultPath, cache: &inactiveTables)
                if var row = cached.rows[item.path], row.incarnation == nil {
                    let original = row
                    Self.applyClosedItem(item, onto: &row)
                    if row != original {
                        cached.rows[item.path] = row
                        cached.modified = true
                        inactiveTables[targetVaultPath] = cached
                    }
                }
            }
        }

        do {
            if activeTableModified, let activePath = state.vaultPath {
                let data = try encoder.encode(StoredTable(rows: nextTable))
                let stagedRel = try stageFile(data)
                commit.moves.append(DiskCommit.Move(from: stagedRel, to: relativeTablePath(forVaultAt: activePath), skipIfExists: false))
            }
            for vaultPath in knownVaultPaths {
                guard let cached = inactiveTables[vaultPath], cached.modified else { continue }
                let data = try encoder.encode(StoredTable(rows: cached.rows))
                let stagedRel = try stageFile(data)
                commit.moves.append(DiskCommit.Move(from: stagedRel, to: relativeTablePath(forVaultAt: vaultPath), skipIfExists: false))
            }
            syncDirectory(commitStagingRoot)
        } catch {
            wipeCommitStaging()
            Logger.upload.error("Obsidian close tables not staged: \(error.localizedDescription, privacy: .public)")
            return makeSnapshot(sealedOutbox: listOutboxFiles().count)
        }

        if let sourceTotals, !batchEvents.isEmpty {
            if sourceTotals.applyObsidianQueue(batchEvents) == .saveFailed {
                wipeCommitStaging()
                Logger.upload.error("Obsidian totals save failed; windows stay pending")
                return makeSnapshot(sealedOutbox: listOutboxFiles().count)
            }
        }

        do {
            let commitData = try encoder.encode(commit)
            try writeDurably(commitData, to: commitFileURL, flushDrive: true)
        } catch {
            wipeCommitStaging()
            Logger.upload.error("Obsidian close commit marker not written: \(error.localizedDescription, privacy: .public)")
            return makeSnapshot(sealedOutbox: listOutboxFiles().count)
        }

        do {
            try apply(commit)
            if unlink(commitFileURL.path) != 0 && errno != ENOENT {
                throw CommitError.syscall(errno)
            }
            syncDirectory(directory)
            wipeCommitStaging()
            table = nextTable
            pendingCount = max(0, pendingCount - totalPendingRemoved)
            outboxLines += totalOutboxAdded
            return makeSnapshot(sealedOutbox: listOutboxFiles().count)
        } catch {
            Logger.upload.error("Obsidian close commit apply failed: \(error.localizedDescription, privacy: .public)")
            return makeSnapshot(sealedOutbox: 0)
        }
    }

    // MARK: - Outbox

    /// Every file waiting to go, oldest window first.
    func outboxFiles() -> [ObsidianOutboxFile] {
        guard ensureRecovered() else { return [] }
        return listOutboxFiles()
    }

    private func listOutboxFiles() -> [ObsidianOutboxFile] {
        var files: [ObsidianOutboxFile] = []
        for window in directoryNames(outboxRoot).compactMap(ObsidianWindow.init(key:)).sorted() {
            let directory = windowDirectory(outboxRoot, window)
            for name in directoryNames(directory).sorted() where !name.hasPrefix(".") {
                files.append(ObsidianOutboxFile(url: directory.appendingPathComponent(name), window: window))
            }
        }
        return files
    }

    func markDelivered(_ file: ObsidianOutboxFile) {
        guard ensureRecovered() else { return }
        let lines = Self.lineCount(file.url)
        try? fileManager.removeItem(at: file.url)
        removeWindowDirectoryIfEmpty(file)
        outboxLines = max(0, outboxLines - lines)
        if state.firstSyncTotal != nil {
            state.firstSyncDelivered += lines
            if pendingCount + outboxLines == 0 {
                state.firstSyncTotal = nil
                state.firstSyncDelivered = 0
            }
            saveState()
        }
    }

    /// A file the journal called invalid can't be retried. It's kept aside, off the outbox.
    func setAside(_ file: ObsidianOutboxFile) {
        guard ensureRecovered() else { return }
        let lines = Self.lineCount(file.url)
        let directory = windowDirectory(asideRoot, file.window)
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(file.url.lastPathComponent)
        try? fileManager.removeItem(at: destination)
        if (try? fileManager.moveItem(at: file.url, to: destination)) != nil {
            setAsideCount += 1
            outboxLines = max(0, outboxLines - lines)
            removeWindowDirectoryIfEmpty(file)
        }
    }

    private func removeWindowDirectoryIfEmpty(_ file: ObsidianOutboxFile) {
        let directory = file.url.deletingLastPathComponent()
        if directoryNames(directory).isEmpty { try? fileManager.removeItem(at: directory) }
    }

    // MARK: - Persistence

    private func resolveRelative(_ relative: String) throws -> URL {
        guard !relative.isEmpty, !relative.hasPrefix("/") else {
            throw CommitError.invalidPath(relative)
        }
        for component in relative.split(separator: "/", omittingEmptySubsequences: false) {
            if component.isEmpty || component == "." || component == ".." {
                throw CommitError.invalidPath(relative)
            }
        }
        return directory.appendingPathComponent(relative)
    }

    private func pathPresence(_ path: String) throws -> PathPresence {
        var info = stat()
        if lstat(path, &info) == 0 { return .present }
        let code = errno
        if code == ENOENT { return .missing }
        throw CommitError.syscall(code)
    }

    private func stageFile(_ data: Data) throws -> String {
        let name = UUID().uuidString
        let relative = "commit-staging/\(name)"
        let url = commitStagingRoot.appendingPathComponent(name)
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw DurableWriteError.failed(errno) }
        var published = false
        defer { if !published { unlink(url.path) } }
        do {
            defer { close(descriptor) }
            try data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
                var offset = 0
                while offset < buffer.count {
                    let count = write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                    if count < 0 {
                        if errno == EINTR { continue }
                        throw DurableWriteError.failed(errno)
                    }
                    offset += count
                }
            }
            guard fsync(descriptor) == 0 else { throw DurableWriteError.failed(errno) }
        }
        published = true
        return relative
    }

    private func ensureParentDirectory(_ dir: URL, modifiedParents: inout Set<String>) throws {
        var info = stat()
        if lstat(dir.path, &info) == 0 {
            guard (info.st_mode & S_IFMT) == S_IFDIR else {
                throw CommitError.syscall(ENOTDIR)
            }
            return
        }
        let code = errno
        guard code == ENOENT else { throw CommitError.syscall(code) }
        let rootPath = directory.standardizedFileURL.path
        let dirPath = dir.standardizedFileURL.path
        let parent = dir.deletingLastPathComponent()
        if dirPath != rootPath && dirPath.hasPrefix(rootPath + "/") {
            try ensureParentDirectory(parent, modifiedParents: &modifiedParents)
        }
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: false)
        modifiedParents.insert(parent.path)
        modifiedParents.insert(dir.path)
    }

    private func apply(_ commit: DiskCommit) throws {
        let deleteURLs = try commit.deletes.map(resolveRelative)
        let moveURLs = try commit.moves.map { move in
            (from: try resolveRelative(move.from), to: try resolveRelative(move.to), skipIfExists: move.skipIfExists)
        }
        let dirEntries = try commit.removeEmptyDirs.map { rel in
            (relative: rel, url: try resolveRelative(rel))
        }

        var modifiedParents = Set<String>()

        for url in deleteURLs {
            if unlink(url.path) == 0 {
                modifiedParents.insert(url.deletingLastPathComponent().path)
            } else {
                let code = errno
                if code != ENOENT { throw CommitError.syscall(code) }
            }
        }

        for move in moveURLs {
            if try pathPresence(move.from.path) == .missing {
                modifiedParents.insert(move.from.deletingLastPathComponent().path)
                modifiedParents.insert(move.to.deletingLastPathComponent().path)
                continue
            }
            if move.skipIfExists, try pathPresence(move.to.path) == .present {
                if unlink(move.from.path) != 0 && errno != ENOENT {
                    throw CommitError.syscall(errno)
                }
                modifiedParents.insert(move.from.deletingLastPathComponent().path)
                continue
            }
            let toParent = move.to.deletingLastPathComponent()
            try ensureParentDirectory(toParent, modifiedParents: &modifiedParents)
            guard rename(move.from.path, move.to.path) == 0 else {
                throw CommitError.syscall(errno)
            }
            modifiedParents.insert(move.from.deletingLastPathComponent().path)
            modifiedParents.insert(toParent.path)
        }

        for parent in modifiedParents.sorted() {
            syncDirectory(URL(fileURLWithPath: parent, isDirectory: true))
        }

        var removedParents = Set<String>()
        let sortedDirs = dirEntries.sorted { lhs, rhs in
            let lDepth = lhs.relative.split(separator: "/").count
            let rDepth = rhs.relative.split(separator: "/").count
            if lDepth != rDepth { return lDepth > rDepth }
            return lhs.relative > rhs.relative
        }
        for entry in sortedDirs {
            if Darwin.rmdir(entry.url.path) == 0 {
                removedParents.insert(entry.url.deletingLastPathComponent().path)
            } else {
                let code = errno
                if code != ENOENT && code != ENOTEMPTY && code != EEXIST {
                    throw CommitError.syscall(code)
                }
            }
        }
        for parent in removedParents.subtracting(modifiedParents).sorted() {
            syncDirectory(URL(fileURLWithPath: parent, isDirectory: true))
        }
    }

    private enum DurableWriteError: Error {
        case failed(Int32)
    }

    /// Replaces a file so a crash leaves the old bytes or the new, never a mix. `flushDrive`
    /// also empties the drive's cache, which covers everything already synced before it.
    private func writeDurably(_ data: Data, to url: URL, flushDrive: Bool = false) throws {
        let directory = url.deletingLastPathComponent()
        let staging = directory.appendingPathComponent(".\(UUID().uuidString).tmp")
        let descriptor = open(staging.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw DurableWriteError.failed(errno) }
        var published = false
        defer { if !published { unlink(staging.path) } }
        do {
            defer { close(descriptor) }
            try data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
                var offset = 0
                while offset < buffer.count {
                    let count = write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                    if count < 0 {
                        if errno == EINTR { continue }
                        throw DurableWriteError.failed(errno)
                    }
                    offset += count
                }
            }
            let flushed = flushDrive && fcntl(descriptor, F_FULLFSYNC) == 0
            guard flushed || fsync(descriptor) == 0 else { throw DurableWriteError.failed(errno) }
        }
        guard rename(staging.path, url.path) == 0 else { throw DurableWriteError.failed(errno) }
        published = true
        syncDirectory(directory)
    }

    private func syncDirectory(_ directory: URL) {
        let descriptor = open(directory.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        fsync(descriptor)
    }

    @discardableResult
    private func saveState() -> Bool {
        do {
            try writeDurably(encoder.encode(state), to: stateURL)
            noteSaved()
            return true
        } catch {
            Logger.upload.error("Obsidian state not saved: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private func noteSaved() {
        savedState = state
        switch unsavedChoice {
        case .off where !state.enabled, .goAhead where state.firstSendCleared: unsavedChoice = nil
        default: break
        }
    }

    /// Tries again to save what couldn't be saved. Recovering a commit reads the state from disk again,
    /// so a choice is made again rather than only written again.
    func saveWhatIsOwed(flushLastScan: Bool = false) {
        switch unsavedChoice {
        case .off: setEnabled(false)
        case .decline: discardUnsentVault()
        case .goAhead: setFirstSendCleared(byOwner: true)
        case nil:
            let needsSave = !statesMatchIgnoringLastScan(state, savedState)
                || (flushLastScan && state.lastScanMs != savedState.lastScanMs)
            if needsSave, ensureRecovered() { saveState() }
        }
    }

    private func relativeTablePath(forVaultAt path: String) -> String {
        "tables/\(String(ObsidianWire.sha256Hex(Data(path.utf8)).prefix(16))).json"
    }

    private func tableFile(forVaultAt path: String) -> URL {
        tablesRoot.appendingPathComponent(String(ObsidianWire.sha256Hex(Data(path.utf8)).prefix(16)) + ".json")
    }

    private func loadTable(forVaultAt path: String) -> [String: ObsidianTableRow] {
        guard let data = try? Data(contentsOf: tableFile(forVaultAt: path)),
              let decoded = try? decoder.decode(StoredTable.self, from: data) else { return [:] }
        return decoded.rows
    }

    private static func fileCount(under root: URL) -> Int {
        var count = 0
        for window in names(root) {
            count += names(root.appendingPathComponent(window)).filter { !$0.hasPrefix(".") }.count
        }
        return count
    }

    private static func outboxLineTotal(_ root: URL) -> Int {
        var total = 0
        for window in names(root) {
            let directory = root.appendingPathComponent(window)
            for name in names(directory) where !name.hasPrefix(".") {
                total += lineCount(directory.appendingPathComponent(name))
            }
        }
        return total
    }

    private static func names(_ root: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
    }

    private func directoryNames(_ root: URL) -> [String] { Self.names(root) }

    private static func lineCount(_ url: URL) -> Int {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return 0 }
        defer { try? handle.close() }
        var lines = 0
        while let chunk = try? handle.read(upToCount: 1 << 16), !chunk.isEmpty {
            lines += chunk.reduce(0) { $0 + ($1 == UInt8(ascii: "\n") ? 1 : 0) }
        }
        return lines
    }
}
