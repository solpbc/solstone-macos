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
    private(set) var isLivePolling = true
    private(set) var lastAccess: BrowserAccess?
    var lastReadWorks: Bool? { lastAccess?.readsAny }
    private(set) var askedThisSession = false
    private(set) var hasWorkedSinceAsking = false

    @ObservationIgnored private let readAccess: ReadAccess
    @ObservationIgnored private let scheduler: PermissionPollScheduler
    @ObservationIgnored private var cancelPolling: PermissionPollScheduler.Cancellation?
    @ObservationIgnored private var seedTask: Task<Void, Never>?
    @ObservationIgnored private var readGeneration: UInt64 = 0
    @ObservationIgnored private var pollingGeneration: UInt64 = 0
    @ObservationIgnored private var seedTaskID: UInt64 = 0
    @ObservationIgnored private var pendingLiveRefreshAfterDrain = false
    @ObservationIgnored private var pendingSeedAfterDrain = false
    @ObservationIgnored private var isReading = false
    @ObservationIgnored private var isStopped = false

    internal var hasSeedTaskForTesting: Bool { seedTask != nil }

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
        readGeneration &+= 1
        if isReading && isLivePolling {
            pendingLiveRefreshAfterDrain = true
        }
    }

    func setInterests(privateWindows: Bool, sites: Bool, activity: Bool = false) {
        reconcile(
            privateWindows: privateWindows,
            sites: sites,
            activity: activity,
            livePolling: isLivePolling,
            allowInitialSeed: true
        )
    }

    /// Atomically updates Accessibility interests and whether continuous 2 s polling is needed.
    /// When parked (`livePolling == false`) with active interests, cancels the repeating timer
    /// while preserving `lastAccess` and running at most one initial seed read when `lastAccess == nil`
    /// and `allowInitialSeed == true`.
    func reconcile(
        privateWindows: Bool,
        sites: Bool,
        activity: Bool = false,
        livePolling: Bool = true,
        allowInitialSeed: Bool = true
    ) {
        guard !isStopped else { return }
        let wasActive = isReadNeeded
        let isActive = privateWindows || sites || activity

        isEnabled = privateWindows
        sitesEnabled = sites
        activityEnabled = activity
        isLivePolling = livePolling

        if !isActive {
            readGeneration &+= 1
            pollingGeneration &+= 1
            seedTaskID &+= 1
            pendingLiveRefreshAfterDrain = false
            pendingSeedAfterDrain = false
            lastAccess = nil
            cancelPolling?()
            cancelPolling = nil
            seedTask?.cancel()
            seedTask = nil
            return
        }

        if livePolling {
            pendingSeedAfterDrain = false
            if seedTask != nil {
                seedTaskID &+= 1
                seedTask?.cancel()
                seedTask = nil
            }
            if !wasActive {
                readGeneration &+= 1
                lastAccess = nil
            }
            if cancelPolling == nil {
                pollingGeneration &+= 1
                if isReading {
                    pendingLiveRefreshAfterDrain = true
                }
                let armPollingGeneration = pollingGeneration
                cancelPolling = scheduler.armPolling { [weak self] in
                    await self?.readIfNeeded(pollingGeneration: armPollingGeneration)
                }
            }
            return
        }

        // Active interests, parked (no repeating timer).
        if cancelPolling != nil {
            pollingGeneration &+= 1
            cancelPolling?()
            cancelPolling = nil
        }
        pendingLiveRefreshAfterDrain = false

        if !allowInitialSeed {
            pendingSeedAfterDrain = false
            if seedTask != nil {
                seedTaskID &+= 1
                seedTask?.cancel()
                seedTask = nil
            }
            return
        }

        if lastAccess == nil {
            if isReading {
                pendingSeedAfterDrain = true
            } else if seedTask == nil {
                pendingSeedAfterDrain = false
                seedTaskID &+= 1
                let mySeedID = seedTaskID
                let expectedReadGen = readGeneration
                seedTask = Task { @MainActor [weak self] in
                    await self?.runSeedRead(seedID: mySeedID, expectedReadGeneration: expectedReadGen)
                }
            }
        }
    }

    func stop() {
        reconcile(privateWindows: false, sites: false, activity: false, livePolling: false, allowInitialSeed: false)
        isStopped = true
    }

    private func runSeedRead(seedID: UInt64, expectedReadGeneration: UInt64) async {
        defer {
            if seedTaskID == seedID {
                seedTask = nil
            }
        }
        guard !isStopped, isReadNeeded, !isLivePolling, seedTaskID == seedID, !isReading else { return }
        await performRead(expectedReadGeneration: expectedReadGeneration)
    }

    private func readIfNeeded(pollingGeneration armGeneration: UInt64) async {
        guard !isStopped, isReadNeeded, isLivePolling, pollingGeneration == armGeneration, !isReading else { return }
        await performRead(expectedReadGeneration: readGeneration)
    }

    private func performRead(expectedReadGeneration: UInt64) async {
        guard !isStopped, isReadNeeded, readGeneration == expectedReadGeneration, !isReading else { return }
        isReading = true
        let access = await readAccess()
        isReading = false

        guard !isStopped, isReadNeeded else { return }
        guard readGeneration == expectedReadGeneration else {
            // A cancelled arm cannot start a read. Once an obsolete read drains, however,
            // an active live generation (or a parked monitor still owed its initial seed)
            // runs one fresh read without waiting for a tick.
            if isLivePolling {
                pendingLiveRefreshAfterDrain = false
                pendingSeedAfterDrain = false
                await performRead(expectedReadGeneration: readGeneration)
            } else if pendingSeedAfterDrain && lastAccess == nil {
                pendingSeedAfterDrain = false
                await performRead(expectedReadGeneration: readGeneration)
            }
            return
        }
        pendingSeedAfterDrain = false
        if access.coversPrivateWindows && !hasWorkedSinceAsking { hasWorkedSinceAsking = true }
        if lastAccess != access { lastAccess = access }

        if pendingLiveRefreshAfterDrain {
            pendingLiveRefreshAfterDrain = false
            if isLivePolling {
                await performRead(expectedReadGeneration: readGeneration)
            }
        }
    }

    deinit {
        MainActor.assumeIsolated {
            cancelPolling?()
            seedTask?.cancel()
        }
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
