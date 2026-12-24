// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import Observation

/// App-lifetime availability for the opted-in private-window check. Capture keeps its own
/// fresh reads; this sample serves Settings and the menu even when intake is stopped.
@MainActor @Observable
final class PrivateWindowAccessibilityMonitor {
    typealias ReadAccess = @Sendable () async -> BrowserAccess

    private(set) var isEnabled = false
    private(set) var sitesEnabled = false
    private(set) var activityEnabled = false
    private(set) var lastAccess: BrowserAccess?
    var lastReadWorks: Bool? { lastAccess?.readsAny }
    private(set) var askedThisSession = false
    private(set) var hasWorkedSinceAsking = false

    @ObservationIgnored private let readAccess: ReadAccess
    @ObservationIgnored private let scheduler: PermissionPollScheduler
    @ObservationIgnored private var cancelPolling: PermissionPollScheduler.Cancellation?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var isReading = false
    @ObservationIgnored private var isStopped = false

    init(
        readAccess: @escaping ReadAccess = {
            await Task.detached { AccessibilityTitleReader().browserAccess() }.value
        },
        scheduler: PermissionPollScheduler = .live(interval: 2, tolerance: 0.5)
    ) {
        self.readAccess = readAccess
        self.scheduler = scheduler
    }

    var state: PrivateWindowAccessibilityState {
        guard isEnabled else { return .off }
        guard let lastAccess else {
            return askedThisSession && !hasWorkedSinceAsking ? .waiting : .checking
        }
        return .after(
            readWorks: lastAccess.coversPrivateWindows,
            askedThisSession: askedThisSession,
            hasWorkedSinceAsking: hasWorkedSinceAsking
        )
    }

    var needsAttention: Bool { state == .notWorking }

    private var isReadNeeded: Bool { isEnabled || sitesEnabled || activityEnabled }

    /// Called by the setting before configuration starts polling, never by menu recovery.
    func prepareForOwnerEnable() {
        askedThisSession = true
        hasWorkedSinceAsking = false
        lastAccess = nil
    }

    func setInterests(privateWindows: Bool, sites: Bool, activity: Bool = false) {
        guard !isStopped else { return }
        guard privateWindows != isEnabled || sites != sitesEnabled || activity != activityEnabled else { return }
        let wasActive = isReadNeeded
        let isActive = privateWindows || sites || activity
        isEnabled = privateWindows
        sitesEnabled = sites
        activityEnabled = activity

        if wasActive && !isActive {
            generation &+= 1
            lastAccess = nil
            cancelPolling?()
            cancelPolling = nil
        } else if !wasActive && isActive {
            generation &+= 1
            lastAccess = nil
            cancelPolling?()
            cancelPolling = nil
            let armGeneration = generation
            cancelPolling = scheduler.armPolling { [weak self] in
                await self?.readIfNeeded(generation: armGeneration)
            }
        }
    }

    func stop() {
        setInterests(privateWindows: false, sites: false)
        isStopped = true
    }

    private func readIfNeeded(generation readGeneration: UInt64) async {
        guard !isStopped, isReadNeeded, generation == readGeneration, !isReading else { return }
        isReading = true
        let access = await readAccess()
        isReading = false

        guard !isStopped, isReadNeeded else { return }
        guard generation == readGeneration else {
            // A cancelled arm cannot start a read. Once an obsolete read drains, however,
            // the enabled generation needs its own immediate read, without waiting for a tick.
            await readIfNeeded(generation: generation)
            return
        }
        if access.coversPrivateWindows && !hasWorkedSinceAsking { hasWorkedSinceAsking = true }
        if lastAccess != access { lastAccess = access }
    }

    deinit {
        MainActor.assumeIsolated { cancelPolling?() }
    }
}

/// The visible pane establishes a baseline when it opens or becomes visible again.
struct PrivateWindowAccessibilityAnnouncementPolicy {
    private var previous: PrivateWindowAccessibilityState?

    mutating func reset(to state: PrivateWindowAccessibilityState) { previous = state }

    mutating func observe(
        _ state: PrivateWindowAccessibilityState,
        isVisible: Bool
    ) -> String? {
        defer { previous = state }
        guard isVisible, let previous, previous != state else { return nil }
        switch state {
        case .working:
            return MacStrings.macos_accessibility_privatewindowskept()
        case .notWorking:
            return MacStrings.macos_accessibility_privatewindowsnotworking()
        case .off, .checking, .waiting:
            return nil
        }
    }
}
