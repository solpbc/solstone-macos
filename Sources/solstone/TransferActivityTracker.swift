// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import os

/// Rolling wall-clock byte-transfer window and active in-flight transfer counter
/// shared across all macOS upload transports.
///
/// Active `syncing` requires either a data upload currently in flight or bytes
/// transferred within `windowSeconds` (15 s). Retry backoff sleeps, directory scans,
/// capability checks, and read-only status/custody GETs never activate this tracker.
public final class TransferActivityTracker: @unchecked Sendable {
    public static let defaultWindowSeconds: TimeInterval = 15.0

    private struct ByteSample: Sendable {
        let timestamp: Date
        let bytes: Int64
    }

    private struct State: Sendable {
        var inFlightCount: Int = 0
        var samples: [ByteSample] = []
        var onChange: (@Sendable () -> Void)?
    }

    private let windowSeconds: TimeInterval
    private let now: @Sendable () -> Date
    private let state = OSAllocatedUnfairLock(initialState: State())

    public init(
        windowSeconds: TimeInterval = TransferActivityTracker.defaultWindowSeconds,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.windowSeconds = windowSeconds
        self.now = now
    }

    public func setOnChange(_ handler: (@Sendable () -> Void)?) {
        state.withLock { $0.onChange = handler }
    }

    public var inFlightCount: Int {
        state.withLock { $0.inFlightCount }
    }

    /// Runs `body` while holding an in-flight transfer slot. Always decrements on exit,
    /// including cancellation or thrown errors.
    public func withTransfer<T>(
        isolation: isolated (any Actor)? = #isolation,
        _ body: () async throws -> T
    ) async rethrows -> T {
        let notifyEnter: (@Sendable () -> Void)? = state.withLock { s in
            let wasZero = s.inFlightCount == 0
            s.inFlightCount += 1
            return wasZero ? s.onChange : nil
        }
        notifyEnter?()
        defer {
            let notifyExit: (@Sendable () -> Void)? = state.withLock { s in
                s.inFlightCount = max(0, s.inFlightCount - 1)
                return s.inFlightCount == 0 ? s.onChange : nil
            }
            notifyExit?()
        }
        return try await body()
    }

    /// Records confirmed transferred bytes into the rolling window.
    /// Call only after a data upload succeeds (never on HTTP 4xx/5xx or IO failures).
    public func recordTransferredBytes(_ bytes: Int64, at timestamp: Date? = nil) {
        guard bytes > 0 else { return }
        let ts = timestamp ?? now()
        let cutoff = ts.addingTimeInterval(-windowSeconds)
        let notify: (@Sendable () -> Void)? = state.withLock { s in
            s.samples.removeAll { $0.timestamp <= cutoff }
            s.samples.append(ByteSample(timestamp: ts, bytes: bytes))
            return s.onChange
        }
        notify?()
    }

    public func recentBytesPerSecond(at timestamp: Date? = nil) -> Double {
        let ts = timestamp ?? now()
        let cutoff = ts.addingTimeInterval(-windowSeconds)
        let totalBytes: Int64 = state.withLock { s in
            s.samples.removeAll { $0.timestamp <= cutoff }
            return s.samples.reduce(0) { $0 + $1.bytes }
        }
        guard totalBytes > 0, windowSeconds > 0 else { return 0 }
        return Double(totalBytes) / windowSeconds
    }

    public func isActivelyTransferring(at timestamp: Date? = nil) -> Bool {
        let ts = timestamp ?? now()
        let cutoff = ts.addingTimeInterval(-windowSeconds)
        return state.withLock { s in
            s.samples.removeAll { $0.timestamp <= cutoff }
            return s.inFlightCount > 0 || !s.samples.isEmpty
        }
    }

    /// Exact instant `isActivelyTransferring` flips from `true` to `false` when idle.
    /// Returns `nil` while an upload is still in flight or when no active samples remain.
    public func nextDecayDate(at timestamp: Date? = nil) -> Date? {
        let ts = timestamp ?? now()
        let cutoff = ts.addingTimeInterval(-windowSeconds)
        return state.withLock { s in
            s.samples.removeAll { $0.timestamp <= cutoff }
            guard s.inFlightCount == 0, let newest = s.samples.map(\.timestamp).max() else {
                return nil
            }
            let expiry = newest.addingTimeInterval(windowSeconds)
            return expiry > ts ? expiry : nil
        }
    }
}

/// Holds the pill in `.syncing(0)` for 1.5 s after an active transfer drains to zero,
/// so consecutive uploads read as one catch-up without strobing. Dropping or pausing a
/// calm `.waiting` backlog never arms the linger.
struct DesktopSyncLingerPresenter: Sendable, Equatable {
    static let linger: TimeInterval = 1.5

    private(set) var syncingLingers = false
    private var drainedAt: Date?
    private var lastPending = 0
    private var lastWasTransferring = false

    @discardableResult
    mutating func update(
        connected: Bool,
        pending: Int,
        activelyTransferring: Bool,
        at now: Date
    ) -> Bool {
        defer {
            lastPending = pending
            lastWasTransferring = connected && pending > 0 && activelyTransferring
        }
        guard connected, pending == 0 else {
            drainedAt = nil
            syncingLingers = false
            return false
        }
        if let drained = drainedAt {
            if now >= drained.addingTimeInterval(Self.linger) {
                drainedAt = nil
                syncingLingers = false
            } else {
                syncingLingers = true
            }
            return syncingLingers
        }
        if lastPending > 0 && (lastWasTransferring || activelyTransferring) {
            drainedAt = now
            syncingLingers = true
            return true
        }
        syncingLingers = false
        return false
    }

    func nextChange(after now: Date) -> Date? {
        guard syncingLingers, let drainedAt else { return nil }
        let end = drainedAt.addingTimeInterval(Self.linger)
        return end > now ? end : nil
    }
}
