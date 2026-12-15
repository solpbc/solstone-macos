// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import CoreFoundation

/// A handle to an armed pause-expiry timer that can be invalidated on resume.
public protocol PauseExpiryTimer: AnyObject {
    func invalidate()
}

extension Timer: PauseExpiryTimer {}

/// Arms a one-shot expiry timer; returns a handle the manager invalidates on resume.
public typealias PauseExpiryScheduler = (_ interval: TimeInterval, _ onExpire: @escaping @Sendable @MainActor () -> Void) -> PauseExpiryTimer

/// Manages user-initiated pause state for capture
@MainActor
@Observable
public final class PauseManager {
    public enum ResumeCause: Sendable { case explicit, deadline }
    /// Duration options for pausing capture
    public enum PauseDuration: Sendable {
        case minutes(Int)
        case seconds(Int)
        case indefinite

        /// Calculate the expiration date for this duration
        public func expirationDate(at now: Date) -> Date? {
            switch self {
            case .minutes(let minutes):
                return now.addingTimeInterval(TimeInterval(minutes * 60))
            case .seconds(let seconds):
                return now.addingTimeInterval(TimeInterval(seconds))
            case .indefinite:
                return nil
            }
        }
    }

    /// State of a pause
    public struct PauseState: Sendable {
        public var isPaused: Bool = false
        public var expirationDate: Date? = nil

        public func timeRemaining(at now: Date) -> TimeInterval? {
            guard isPaused, let expiration = expirationDate else { return nil }
            let remaining = expiration.timeIntervalSince(now)
            return remaining > 0 ? remaining : nil
        }

        public var isIndefinite: Bool {
            isPaused && expirationDate == nil
        }
    }

    // MARK: - Observable State

    public private(set) var pauseState = PauseState()
    public var onPause: (() async -> Void)?
    public var onResume: ((ResumeCause) async -> Void)?
    public var onPauseIntake: (() -> Void)?
    public var onResumeIntake: (() -> Void)?

    /// Convenience property for checking pause status
    public var isPaused: Bool { pauseState.isPaused }

    // MARK: - Timers

    private var pauseTimer: (any PauseExpiryTimer)?
    private var uiRefreshTimer: Timer?
    private var pauseRevision: UInt64 = 0
    private let defaults: UserDefaults?
    private let expiryScheduler: PauseExpiryScheduler
    private let now: @MainActor () -> Date
    private static let ownerPauseKey = "ownerPause"

    /// Triggers UI refresh for time remaining display (incremented every second when paused)
    public private(set) var refreshTick: Int = 0

    // MARK: - Public Methods

    public init(
        defaults: UserDefaults? = nil,
        expiryScheduler: @escaping PauseExpiryScheduler = { interval, onExpire in
            let timer = Timer(timeInterval: interval, repeats: false) { _ in
                Task { @MainActor in onExpire() }
            }
            RunLoop.main.add(timer, forMode: .common)
            return timer
        },
        now: @escaping @MainActor () -> Date = Date.init
    ) {
        self.defaults = defaults
        self.expiryScheduler = expiryScheduler
        self.now = now

        if defaults != nil {
            removeObsoletePauseKeys()
            restorePauseState()
        }
    }

    /// Pause capture for a specified duration
    public func pause(for duration: PauseDuration) {
        pauseRevision &+= 1
        let revision = pauseRevision
        let expirationDate = duration.expirationDate(at: now())

        pauseState = PauseState(isPaused: true, expirationDate: expirationDate)
        if let defaults {
            if let expirationDate {
                defaults.set(expirationDate.timeIntervalSince1970, forKey: Self.ownerPauseKey)
            } else {
                defaults.set("indefinite", forKey: Self.ownerPauseKey)
            }
        }

        scheduleTimer(expiration: expirationDate)
        updateUIRefreshTimer()

        onPauseIntake?()

        if let onPause {
            Task { @MainActor in
                guard self.pauseRevision == revision, self.isPaused else { return }
                await onPause()
            }
        }
    }

    /// Resume capture
    public func resume() { resume(cause: .explicit) }

    private func resume(cause: ResumeCause) {
        pauseRevision &+= 1
        let revision = pauseRevision
        pauseTimer?.invalidate()
        pauseTimer = nil
        pauseState = PauseState()
        defaults?.removeObject(forKey: Self.ownerPauseKey)

        updateUIRefreshTimer()

        onResumeIntake?()

        if let onResume {
            Task { @MainActor in
                guard self.pauseRevision == revision, !self.isPaused else { return }
                await onResume(cause)
            }
        }
    }

    /// Reapplies pause effects without changing the existing deadline or timer.
    public func reapply() {
        guard pauseState.isPaused else { return }
        let revision = pauseRevision
        onPauseIntake?()
        if let onPause {
            Task { @MainActor in
                guard self.pauseRevision == revision, self.isPaused else { return }
                await onPause()
            }
        }
    }

    /// Remove obsolete capture-pause keys. An owner's pause stays until the owner resumes or its deadline passes.
    public func removeObsoletePauseKeys() {
        guard let defaults else { return }
        defaults.removeObject(forKey: "audioMuteExpiration")
        defaults.removeObject(forKey: "audioMuteIndefinite")
        defaults.removeObject(forKey: "videoMuteExpiration")
        defaults.removeObject(forKey: "videoMuteIndefinite")
        defaults.removeObject(forKey: "pauseExpiration")
        defaults.removeObject(forKey: "pauseIndefinite")
    }

    private func restorePauseState() {
        guard let defaults, let storedValue = defaults.object(forKey: Self.ownerPauseKey) else { return }

        if storedValue is String {
            restoreIndefinitePause()
            return
        }

        guard let number = storedValue as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              String(cString: number.objCType) == "d",
              number.doubleValue.isFinite else {
            restoreIndefinitePause()
            return
        }

        let expiration = Date(timeIntervalSince1970: number.doubleValue)
        guard expiration > now() else {
            defaults.removeObject(forKey: Self.ownerPauseKey)
            return
        }

        pauseState = PauseState(isPaused: true, expirationDate: expiration)
        scheduleTimer(expiration: expiration)
        updateUIRefreshTimer()
    }

    private func restoreIndefinitePause() {
        pauseState = PauseState(isPaused: true, expirationDate: nil)
        updateUIRefreshTimer()
    }

    public var remainingTime: TimeInterval? {
        guard pauseState.isPaused else { return nil }
        return pauseState.timeRemaining(at: now())
    }

    /// Format remaining time as a human-readable string with natural units
    public func formatTimeRemaining() -> String? {
        guard pauseState.isPaused else { return nil }

        if pauseState.isIndefinite {
            return nil
        }

        guard let remaining = pauseState.timeRemaining(at: now()) else { return nil }

        let totalSeconds = Int(remaining)
        let hours = totalSeconds / 3600
        let mins = (totalSeconds % 3600) / 60

        if hours > 0 {
            if mins > 30 {
                return MacStrings.macos_pausemanager_hrs("\(hours + 1)")
            } else if hours == 1 && mins == 0 {
                return MacStrings.macos_pausemanager_n1hr()
            } else if mins > 0 {
                return MacStrings.macos_pausemanager_hrsmins(MacStrings.number(hours), "\(mins)")
            } else {
                return MacStrings.macos_pausemanager_hrs(MacStrings.number(hours))
            }
        } else if mins > 0 {
            return MacStrings.macos_pausemanager_mins_plural(mins)
        } else {
            return MacStrings.macos_pausemanager_secs("\(totalSeconds)")
        }
    }

    // MARK: - Private Methods

    private func startUIRefreshTimer() {
        guard uiRefreshTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshTick += 1
            }
        }
        timer.tolerance = 0.5
        // Common modes keep the countdown moving while the menu is open.
        RunLoop.main.add(timer, forMode: .common)
        uiRefreshTimer = timer
    }

    private func stopUIRefreshTimer() {
        uiRefreshTimer?.invalidate()
        uiRefreshTimer = nil
    }

    private func updateUIRefreshTimer() {
        if isPaused && pauseState.expirationDate != nil {
            startUIRefreshTimer()
        } else {
            stopUIRefreshTimer()
        }
    }

    private func scheduleTimer(expiration: Date?) {
        pauseTimer?.invalidate()
        pauseTimer = nil
        guard let expiration = expiration else { return }
        let revision = pauseRevision

        let interval = expiration.timeIntervalSince(now())
        guard interval > 0 else {
            resume(cause: .deadline)
            return
        }

        pauseTimer = expiryScheduler(interval) { [weak self] in
            guard let self, self.pauseRevision == revision, self.isPaused,
                  self.pauseState.expirationDate == expiration else { return }
            self.resume(cause: .deadline)
        }
    }

    var expirySchedulerForTesting: PauseExpiryScheduler { expiryScheduler }

#if DEBUG || SOLSTONE_TEST_SUPPORT
    var isUIRefreshTimerActiveForTesting: Bool { uiRefreshTimer != nil }
#endif

}
