// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import os
import SolstoneCore

enum FolderSyncAnswer: Equatable, Sendable {
    case delivered, invalid, ahead, retry
}

protocol FolderSyncJournalTransport: Sendable {
    func capabilities(serverURL: String) async throws -> [String]
}

extension UploadClient: FolderSyncJournalTransport {
    func capabilities(serverURL: String) async throws -> [String] {
        try await journalCapabilities(serverURL: serverURL)
    }
}

struct FolderSyncCapability: Sendable {
    enum Policy: Sendable {
        case untilSupported(recheck: TimeInterval)
    }

    let name: String
    let policy: Policy
    private(set) var supported: Bool?
    private var checkedAt: Date?

    init(_ name: String, policy: Policy) {
        self.name = name
        self.policy = policy
    }

    func needsCheck(at now: Date) -> Bool {
        switch policy {
        case .untilSupported(let recheck):
            return supported != true && (checkedAt.map { now.timeIntervalSince($0) >= recheck } ?? true)
        }
    }

    func check(using journal: any FolderSyncJournalTransport, serverURL: String) async throws -> Bool {
        try await journal.capabilities(serverURL: serverURL).contains(name)
    }

    mutating func record(_ listed: Bool, at now: Date) {
        supported = listed
        checkedAt = now
    }

    mutating func reset() {
        supported = nil
        checkedAt = nil
    }
}

/// Tells an engine that is busy reading files that something else is waiting for it.
final class FolderSyncLook: Sendable {
    private struct Waiting {
        var choices = 0
        var isQuitting = false
    }

    private let waiting = OSAllocatedUnfairLock(initialState: Waiting())

    /// A look reads no more files once the owner has made a choice or the app is quitting. A later one
    /// finds the rest.
    var isEnded: Bool { waiting.withLock { $0.choices > 0 || $0.isQuitting } }

    /// Work that can't stop part-way is undone when a choice would otherwise be lost.
    var isChoiceAtRisk: Bool { waiting.withLock { $0.choices > 0 && $0.isQuitting } }

    /// Makes a choice of the owner's without waiting for a look to read every file.
    func choose<T>(isolation: isolated (any Actor)? = #isolation, _ choice: () async -> T) async -> T {
        waiting.withLock { $0.choices += 1 }
        defer { waiting.withLock { $0.choices -= 1 } }
        return await choice()
    }

    /// Lets a source save the owner's last choices as the app quits. Something other than reading can
    /// still keep the engine busy, so this gives up after a few seconds.
    func quit(within seconds: Double = 3, saving save: @escaping @Sendable () async -> Void) async {
        waiting.withLock { $0.isQuitting = true }
        try? await withTimeout(seconds: seconds, operation: save)
        waiting.withLock { $0.isQuitting = false }
    }
}

struct FolderSyncBackoff {
    let initial: TimeInterval
    let limit: TimeInterval
    private var delay: TimeInterval
    private var due = Date.distantPast

    init(initial: TimeInterval, limit: TimeInterval) {
        self.initial = initial
        self.limit = limit
        delay = initial
    }

    func isDue(at now: Date) -> Bool { now >= due }

    func remaining(at now: Date) -> TimeInterval { max(0, due.timeIntervalSince(now)) }

    mutating func deferUntilRetry(from now: Date) {
        due = now.addingTimeInterval(delay)
        delay = min(delay * 2, limit)
    }

    mutating func reset() {
        delay = initial
        due = .distantPast
    }
}

/// Scheduling choice returned by a `FolderSyncWorker` pass.
enum FolderSyncSchedule: Sendable, Equatable {
    case after(Duration)
    /// Stay armed with no timer until an explicit `wake()`.
    case park
    /// Tear down the worker and ignore future `wake()` calls.
    case stop
}

/// A serial periodic worker. A nudge brings a sleeping pass forward or queues one after an
/// active pass. Restarting while a cancelled pass unwinds waits for that pass to leave.
@MainActor
final class FolderSyncWorker {
    private var operation: (@MainActor () async -> FolderSyncSchedule)?
    private var task: Task<Void, Never>?
    private var running = false
    private var woken = false
    private(set) var turnCountForTesting = 0
    private(set) var lastScheduleForTesting: FolderSyncSchedule?

    func start(_ work: @escaping @MainActor () async -> Duration?) {
        start {
            await work().map(FolderSyncSchedule.after) ?? .stop
        }
    }

    func start(_ work: @escaping @MainActor () async -> FolderSyncSchedule) {
        guard operation == nil else { return }
        operation = work
        wake()
    }

    func stop() {
        operation = nil
        woken = false
        task?.cancel()
        if !running { task = nil }
    }

    func wake() {
        guard operation != nil else { return }
        if running {
            woken = true
        } else {
            task?.cancel()
            schedule(after: .zero)
        }
    }

    private func schedule(after delay: Duration) {
        task = Task { [weak self] in
            if delay > .zero {
                do { try await Task.sleep(for: delay) } catch { return }
            }
            guard !Task.isCancelled else { return }
            await self?.run()
        }
    }

    private func run() async {
        guard let operation else { return }
        running = true
        let next = await operation()
        running = false
        task = nil
        lastScheduleForTesting = next
        turnCountForTesting += 1
        if woken, self.operation != nil {
            woken = false
            schedule(after: .zero)
        } else if self.operation != nil {
            switch next {
            case .after(let delay):
                schedule(after: delay)
            case .park:
                break
            case .stop:
                stop()
            }
        } else {
            stop()
        }
    }
}
