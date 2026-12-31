// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import Observation
import os
import Testing
import SolstoneCore
import UpdateKit
@testable import solstone

extension PrivateWindowAccessibilityMonitor {
    /// All or nothing, as before macOS 27.3.
    convenience init(readWorks: @escaping @Sendable () async -> Bool, scheduler: PermissionPollScheduler) {
        self.init(readAccess: { await readWorks() ? .every : .none(listed: false) }, scheduler: scheduler)
    }
}

@Suite("Private-window Accessibility monitor")
@MainActor
struct PrivateWindowAccessibilityMonitorTests {
    /// Leaving websites out works with some browsers allowed. Private windows don't claim to be on.
    @Test func someBrowsersAllowedIsEnoughForWebsitesOnly() async {
        let polling = ManualAccessibilityPolling()
        let monitor = PrivateWindowAccessibilityMonitor(readAccess: { .some(missing: [.edge]) }, scheduler: polling.scheduler)
        monitor.setInterests(privateWindows: true, sites: true)
        await polling.passes[0]()
        #expect(monitor.lastReadWorks == true)
        #expect(monitor.state == .notWorking)
        #expect(monitor.needsAttention)
        monitor.stop()
    }

    /// Through macOS 27.2 a read before the owner has asked is what raises Apple's dialog.
    @Test func nothingReadsUntilTheOwnerHasAskedOrAllowed() {
        #expect(!AccessibilityTitleReader.readStaysQuiet(trusted: false, asked: false))
        #expect(AccessibilityTitleReader.readStaysQuiet(trusted: false, asked: true))
        #expect(AccessibilityTitleReader.readStaysQuiet(trusted: true, asked: false))
    }

    @Test func disabledDoesNotScheduleOrRead() async {
        let polling = ManualAccessibilityPolling()
        let reader = AccessibilitySampleReader(false)
        let monitor = PrivateWindowAccessibilityMonitor(readWorks: { await reader.read() }, scheduler: polling.scheduler)
        monitor.setInterests(privateWindows: false, sites: false)
        #expect(polling.passes.isEmpty)
        #expect(await reader.count == 0)
        #expect(monitor.state == .off)
        #expect(!monitor.needsAttention)
    }

    @Test func activityInterestAloneReadsAndDropsTheStateWhenItGoes() async {
        let polling = ManualAccessibilityPolling()
        let reader = AccessibilitySampleReader(false)
        let monitor = PrivateWindowAccessibilityMonitor(readWorks: { await reader.read() }, scheduler: polling.scheduler)
        monitor.setInterests(privateWindows: false, sites: false, activity: true)
        await polling.passes[0]()
        #expect(monitor.activityEnabled)
        #expect(monitor.lastReadWorks == false)
        #expect(monitor.state == .off)
        monitor.setInterests(privateWindows: false, sites: false, activity: false)
        #expect(monitor.lastReadWorks == nil)
        monitor.stop()
    }

    @Test func savedOnStartsUnknownAndFailedReadRaisesAttention() async {
        let polling = ManualAccessibilityPolling()
        let reader = AccessibilitySampleReader(false)
        let monitor = PrivateWindowAccessibilityMonitor(readWorks: { await reader.read() }, scheduler: polling.scheduler)
        monitor.setInterests(privateWindows: true, sites: false)
        #expect(monitor.state == .checking)
        #expect(!monitor.needsAttention)
        #expect(!monitor.askedThisSession)
        await polling.passes[0]()
        #expect(monitor.state == .notWorking)
        #expect(monitor.needsAttention)
        await reader.set(true)
        await polling.passes[0]()
        #expect(monitor.state == .working)
        #expect(!monitor.needsAttention)
        monitor.stop()
    }

    @Test func firstAskKeepsWaitingCalmUntilGrantedThenFlagsRevocation() async {
        let polling = ManualAccessibilityPolling()
        let reader = AccessibilitySampleReader(false)
        let monitor = PrivateWindowAccessibilityMonitor(readWorks: { await reader.read() }, scheduler: polling.scheduler)
        monitor.prepareForOwnerEnable()
        monitor.setInterests(privateWindows: true, sites: false)
        #expect(monitor.state == .waiting)
        #expect(!monitor.needsAttention)
        await polling.passes[0]()
        await polling.passes[0]()
        #expect(monitor.state == .waiting)
        #expect(!monitor.needsAttention)
        #expect(!monitor.hasWorkedSinceAsking)
        await reader.set(true)
        await polling.passes[0]()
        #expect(monitor.state == .working)
        #expect(monitor.hasWorkedSinceAsking)
        #expect(!monitor.needsAttention)
        await reader.set(false)
        await polling.passes[0]()
        #expect(monitor.state == .notWorking)
        #expect(monitor.needsAttention)
        monitor.setInterests(privateWindows: false, sites: false)
        #expect(monitor.state == .off)
        #expect(!monitor.needsAttention)
        #expect(polling.cancelled == [0])
    }

    @Test func relaunchWithoutAccessibilityFlagsNotWorking() async {
        let polling = ManualAccessibilityPolling()
        let reader = AccessibilitySampleReader(false)
        let monitor = PrivateWindowAccessibilityMonitor(readWorks: { await reader.read() }, scheduler: polling.scheduler)
        // Relaunch restores interests without prepareForOwnerEnable() (askedThisSession == false).
        monitor.setInterests(privateWindows: true, sites: false)
        #expect(monitor.state == .checking)
        #expect(!monitor.needsAttention)
        await polling.passes[0]()
        #expect(monitor.state == .notWorking)
        #expect(monitor.needsAttention)
        monitor.stop()
    }

    @Test(arguments: [false, true])
    func obsoleteReadDrainsThenActiveGenerationPublishes(obsoleteWorks: Bool) async {
        let polling = ManualAccessibilityPolling()
        let reader = GatedAccessibilityReader()
        let monitor = PrivateWindowAccessibilityMonitor(readWorks: { await reader.read() }, scheduler: polling.scheduler)
        monitor.setInterests(privateWindows: true, sites: false)
        let first = Task { await polling.passes[0]() }
        await reader.waitForCount(1)
        monitor.setInterests(privateWindows: false, sites: false)
        await polling.passes[0]() // A delivery queued before cancellation cannot read while off.
        monitor.prepareForOwnerEnable()
        monitor.setInterests(privateWindows: true, sites: false)
        await polling.passes[0]() // The old arm cannot masquerade as the new arm.
        await polling.passes[1]() // The new arm cannot overlap the draining read.
        #expect(await reader.count == 1)
        await reader.finish(obsoleteWorks)
        await reader.waitForCount(2)
        #expect(monitor.state == .waiting)
        #expect(monitor.lastReadWorks == nil)
        #expect(!monitor.hasWorkedSinceAsking)
        #expect(await reader.peak == 1)
        await reader.finish(!obsoleteWorks)
        await first.value
        #expect(monitor.lastReadWorks == !obsoleteWorks)
        #expect(monitor.hasWorkedSinceAsking == !obsoleteWorks)
        // prepareForOwnerEnable() stays in .waiting (calm) on initial false read and .working on true read.
        #expect(!monitor.needsAttention)
        monitor.stop()
    }

    @Test func stopDiscardsInflightResultAndQueuedCallbacks() async {
        let polling = ManualAccessibilityPolling()
        let reader = GatedAccessibilityReader()
        let monitor = PrivateWindowAccessibilityMonitor(readWorks: { await reader.read() }, scheduler: polling.scheduler)
        monitor.prepareForOwnerEnable()
        monitor.setInterests(privateWindows: true, sites: false)
        let pass = Task { await polling.passes[0]() }
        await reader.waitForCount(1)
        monitor.stop()
        await polling.passes[0]()
        monitor.setInterests(privateWindows: true, sites: false)
        #expect(polling.passes.count == 1)
        await reader.finish(true)
        await pass.value
        #expect(monitor.lastReadWorks == nil)
        #expect(!monitor.hasWorkedSinceAsking)
        #expect(monitor.state == .off)
        #expect(await reader.count == 1)
    }

    @Test func parentOffOnRetainsAskProgressWithoutAskingAgain() async {
        let polling = ManualAccessibilityPolling()
        let reader = AccessibilitySampleReader(true)
        let monitor = PrivateWindowAccessibilityMonitor(readWorks: { await reader.read() }, scheduler: polling.scheduler)
        monitor.prepareForOwnerEnable()
        monitor.setInterests(privateWindows: true, sites: false)
        await polling.passes[0]()
        monitor.setInterests(privateWindows: false, sites: false)
        #expect(monitor.state == .off)
        #expect(!monitor.needsAttention)
        #expect(monitor.askedThisSession)
        #expect(monitor.hasWorkedSinceAsking)
        await reader.set(false)
        monitor.setInterests(privateWindows: true, sites: false)
        #expect(monitor.state == .checking)
        await polling.passes[1]()
        #expect(monitor.state == .notWorking)
        #expect(monitor.needsAttention)
        #expect(monitor.askedThisSession)
        #expect(monitor.hasWorkedSinceAsking)
        monitor.stop()
    }

    @Test func schedulerDoesNotRetainMonitorAndDeinitCancels() {
        let polling = ManualAccessibilityPolling()
        var monitor: PrivateWindowAccessibilityMonitor? = .init(readWorks: { false }, scheduler: polling.scheduler)
        weak var weakMonitor = monitor
        monitor?.setInterests(privateWindows: true, sites: false)
        monitor = nil
        #expect(weakMonitor == nil)
        #expect(polling.cancelled == [0])
    }

    @Test func snapshotNeverStartsMonitorEvenWithSavedOptionOn() {
        var config = AppConfig()
        config.excludePrivateBrowsingAccessibility = true
        let state = AppState.forSnapshot(config: config)
        #expect(!state.privateWindowAccessibilityMonitor.isEnabled)
        #expect(state.privateWindowAccessibilityMonitor.lastReadWorks == nil)
        config.excludePrivateBrowsing = false
        state.updateConfig(config)
        config.excludePrivateBrowsing = true
        state.updateConfig(config)
        #expect(!state.privateWindowAccessibilityMonitor.isEnabled)
    }

    @Test func sharedFaultSurvivesPauseAndStopsWhenEitherPreferenceIsOff() async {
        let polling = ManualAccessibilityPolling()
        let monitor = PrivateWindowAccessibilityMonitor(readWorks: { false }, scheduler: polling.scheduler)
        var config = AppConfig()
        config.excludePrivateBrowsingAccessibility = true
        let state = AppState.forSnapshot(config: config)
        state.privateWindowAccessibilityMonitor = monitor
        monitor.setInterests(privateWindows: true, sites: false)
        await polling.passes[0]()
        for paused in [false, true] {
            state.isPaused = paused
            #expect(state.menubarPresentation(durableUpdateStatus: .idle).attention == .privateWindows)
        }
        config.excludePrivateBrowsing = false
        state.updateConfig(config)
        #expect(state.menubarPresentation(durableUpdateStatus: .idle).attention != .privateWindows)
        config.excludePrivateBrowsing = true
        config.excludePrivateBrowsingAccessibility = false
        state.updateConfig(config)
        #expect(state.menubarPresentation(durableUpdateStatus: .idle).attention != .privateWindows)
        monitor.stop()
    }

    @Test func attentionPriorityIncludesMaskedReasonRecovery() {
        for permissions in [false, true] {
            for privateFault in [false, true] {
                for journal in [false, true] {
                    let presentation = classifyMenubarPresentation(
                        observation: .paused,
                        permissionsNeedAttention: permissions,
                        journalNeedsAttention: journal,
                        durableUpdateStatus: .failed,
                        privateWindowsNeedAttention: privateFault
                    )
                    let expected: AttentionReason = permissions ? .permissions
                        : privateFault ? .privateWindows : journal ? .journal : .updateCheckFailed
                    #expect(presentation.attention == expected)
                    #expect(presentation.icon == MenubarStatusRowState.paused.iconState)
                    #expect(presentation.overlayState == .attention)
                }
            }
        }
    }

    @Test func recoveryHasFreshIdentityAndDoesNotAlterHealthOrAskProgress() {
        let state = AppState.forSnapshot()
        state.requestPrivateWindowSettingsRecovery()
        let first = state.pendingPrivateWindowSettingsTarget
        #expect(state.pendingSettingsTab == "privacy")
        #expect(first != nil)
        state.requestPrivateWindowSettingsRecovery()
        #expect(state.pendingPrivateWindowSettingsTarget != first)
        #expect(!state.privateWindowAccessibilityMonitor.askedThisSession)
        #expect(!state.privateWindowAccessibilityMonitor.isEnabled)
    }

    @Test func announcementsHaveVisiblePositiveAndHiddenBaselinePaths() {
        var policy = PrivateWindowAccessibilityAnnouncementPolicy()
        #expect(policy.observe(.working, isVisible: true) == nil)
        #expect(policy.observe(.notWorking, isVisible: true) != nil)
        #expect(policy.observe(.notWorking, isVisible: true) == nil)
        #expect(policy.observe(.working, isVisible: false) == nil)
        policy.reset(to: .working) // Reopen/unhide/deminiaturize does not replay a change.
        #expect(policy.observe(.working, isVisible: true) == nil)
        #expect(policy.observe(.notWorking, isVisible: true) != nil)
        #expect(policy.observe(.working, isVisible: true) != nil)
    }

    @Test func steadyStateReadsDoNotFireRedundantObservationInvalidations() async {
        let polling = ManualAccessibilityPolling()
        let reader = AccessibilitySampleReader(true)
        let monitor = PrivateWindowAccessibilityMonitor(readWorks: { await reader.read() }, scheduler: polling.scheduler)
        monitor.setInterests(privateWindows: true, sites: false)

        // First read establishes baseline (lastReadWorks = true, hasWorkedSinceAsking = true).
        await polling.passes[0]()
        #expect(monitor.lastReadWorks == true)
        #expect(monitor.hasWorkedSinceAsking == true)

        // Steady-state identical read fires zero Observation invalidations.
        let invalidations = LockedCounter()
        withObservationTracking {
            _ = monitor.lastReadWorks
            _ = monitor.hasWorkedSinceAsking
            _ = monitor.state
        } onChange: {
            invalidations.increment()
        }
        await polling.passes[0]()
        #expect(invalidations.count == 0)

        // Real transition (true -> false) still notifies observers.
        await reader.set(false)
        await polling.passes[0]()
        #expect(invalidations.count == 1)
        #expect(monitor.lastReadWorks == false)
        monitor.stop()
    }

    @Test func parkedReconcileRunsOneSeedReadWithZeroRepeatingTimers() async {
        let polling = ManualAccessibilityPolling()
        let reader = AccessibilitySampleReader(true)
        let monitor = PrivateWindowAccessibilityMonitor(readWorks: { await reader.read() }, scheduler: polling.scheduler)

        monitor.reconcile(privateWindows: false, sites: true, activity: false, livePolling: false, allowInitialSeed: true)
        #expect(polling.passes.isEmpty)
        #expect(monitor.sitesEnabled)
        #expect(!monitor.isLivePolling)

        // Wait for the one-shot seed task to complete on MainActor.
        for _ in 0..<20 where monitor.lastReadWorks == nil {
            await Task.yield()
        }
        #expect(monitor.lastReadWorks == true)
        #expect(await reader.count == 1)
        #expect(polling.passes.isEmpty)

        // Reconciling again while parked with lastAccess already populated triggers zero extra reads.
        monitor.reconcile(privateWindows: false, sites: true, activity: false, livePolling: false, allowInitialSeed: true)
        await Task.yield()
        #expect(await reader.count == 1)
        #expect(polling.passes.isEmpty)
        monitor.stop()
    }

    @Test func parkedWithoutSeedRunsZeroReadsThenSeedsOnceWhenAllowed() async {
        let polling = ManualAccessibilityPolling()
        let reader = AccessibilitySampleReader(true)
        let monitor = PrivateWindowAccessibilityMonitor(readWorks: { await reader.read() }, scheduler: polling.scheduler)

        monitor.reconcile(privateWindows: false, sites: true, activity: false, livePolling: false, allowInitialSeed: false)
        await Task.yield()
        #expect(polling.passes.isEmpty)
        #expect(await reader.count == 0)
        #expect(monitor.lastReadWorks == nil)

        monitor.reconcile(privateWindows: false, sites: true, activity: false, livePolling: false, allowInitialSeed: true)
        for _ in 0..<20 where monitor.lastReadWorks == nil {
            await Task.yield()
        }
        #expect(polling.passes.isEmpty)
        #expect(await reader.count == 1)
        #expect(monitor.lastReadWorks == true)
        monitor.stop()
    }

    @Test func synchronousAllowSeedToggleDoesNotClobberSecondSeedTask() async {
        let polling = ManualAccessibilityPolling()
        let reader = GatedAccessibilityReader()
        let monitor = PrivateWindowAccessibilityMonitor(readWorks: { await reader.read() }, scheduler: polling.scheduler)

        // Synchronous true -> false -> true before seedTask #1 runs on MainActor.
        monitor.reconcile(privateWindows: false, sites: true, activity: false, livePolling: false, allowInitialSeed: true)
        monitor.reconcile(privateWindows: false, sites: true, activity: false, livePolling: false, allowInitialSeed: false)
        monitor.reconcile(privateWindows: false, sites: true, activity: false, livePolling: false, allowInitialSeed: true)

        // seedTask #1 exits early (cancelled/stale seedID) while seedTask #2 suspends inside reader.read().
        await reader.waitForCount(1)
        // If seedTask #1's defer had clobbered seedTask = nil, hasSeedTaskForTesting would be false here
        // and a duplicate reconcile(..., allowInitialSeed: true) or allowInitialSeed: false cancel would fail.
        #expect(monitor.hasSeedTaskForTesting)
        #expect(polling.passes.isEmpty)

        // Disabling initial seed while seedTask #2 is tracked cancels it cleanly.
        monitor.reconcile(privateWindows: false, sites: true, activity: false, livePolling: false, allowInitialSeed: false)
        #expect(!monitor.hasSeedTaskForTesting)

        await reader.finish(true)
        for _ in 0..<20 where monitor.lastReadWorks == nil {
            await Task.yield()
        }
        #expect(await reader.count == 1)
        #expect(monitor.lastReadWorks == true)
        monitor.stop()
    }

    @Test func parkedObsoleteReadDrainStillRunsDeferredSeedRead() async {
        let polling = ManualAccessibilityPolling()
        let reader = GatedAccessibilityReader()
        let monitor = PrivateWindowAccessibilityMonitor(readWorks: { await reader.read() }, scheduler: polling.scheduler)

        monitor.reconcile(privateWindows: true, sites: true, activity: false, livePolling: true, allowInitialSeed: true)
        let first = Task { await polling.passes[0]() }
        await reader.waitForCount(1)

        // Make the in-flight read obsolete (prepareForOwnerEnable bumps readGeneration & clears lastAccess)
        // and immediately park while still reading.
        monitor.prepareForOwnerEnable()
        monitor.reconcile(privateWindows: false, sites: true, activity: false, livePolling: false, allowInitialSeed: true)
        #expect(polling.cancelled == [0])

        // Finishing the obsolete read must drain into one fresh parked seed read so lastAccess is not stranded nil.
        await reader.finish(false)
        await reader.waitForCount(2)
        await reader.finish(true)
        await first.value
        #expect(monitor.lastReadWorks == true)
        #expect(await reader.count == 2)
        #expect(polling.passes.count == 1)
        monitor.stop()
    }

    @Test(arguments: [false, true])
    func liveToParkedWithInFlightReadPopulatesLastAccessWithZeroExtraReads(hadPriorAccess: Bool) async {
        let polling = ManualAccessibilityPolling()
        let reader = GatedAccessibilityReader()
        let monitor = PrivateWindowAccessibilityMonitor(readWorks: { await reader.read() }, scheduler: polling.scheduler)

        monitor.reconcile(privateWindows: true, sites: true, activity: false, livePolling: true, allowInitialSeed: true)
        if hadPriorAccess {
            let warm = Task { await polling.passes[0]() }
            await reader.waitForCount(1)
            await reader.finish(false)
            await warm.value
            #expect(monitor.lastReadWorks == false)
        }

        let targetCount = hadPriorAccess ? 2 : 1
        let inflight = Task { await polling.passes[0]() }
        await reader.waitForCount(targetCount)

        // Park while live read is suspended in flight.
        monitor.reconcile(privateWindows: true, sites: true, activity: false, livePolling: false, allowInitialSeed: true)
        #expect(polling.cancelled == [0])

        // Queued callback from cancelled arm must be a no-op.
        await polling.passes[0]()
        #expect(await reader.count == targetCount)

        // Completing the in-flight read populates lastAccess with zero extra reads.
        await reader.finish(true)
        await inflight.value
        await Task.yield()
        #expect(await reader.count == targetCount)
        #expect(monitor.lastReadWorks == true)
        #expect(monitor.hasWorkedSinceAsking == true)
        #expect(monitor.sitesEnabled == true)

        // Transitioning back to live polling arms a fresh generation.
        monitor.reconcile(privateWindows: true, sites: true, activity: false, livePolling: true, allowInitialSeed: true)
        #expect(polling.passes.count == 2)
        monitor.stop()
    }

    @Test func parkedToLiveDuringSeedReadKeepsPeakOneAndRunsFreshLiveRead() async {
        let polling = ManualAccessibilityPolling()
        let reader = GatedAccessibilityReader()
        let monitor = PrivateWindowAccessibilityMonitor(readWorks: { await reader.read() }, scheduler: polling.scheduler)

        monitor.reconcile(privateWindows: false, sites: true, activity: false, livePolling: false, allowInitialSeed: true)
        await reader.waitForCount(1)

        // Wake to live polling while seed read is in flight.
        monitor.reconcile(privateWindows: false, sites: true, activity: false, livePolling: true, allowInitialSeed: true)
        #expect(polling.passes.count == 1)
        await polling.passes[0]() // Overlapping arm callback must not start concurrent read.
        #expect(await reader.count == 1)

        // Seed finishes; pending live refresh drains into a fresh second read without overlap.
        await reader.finish(false)
        await reader.waitForCount(2)
        #expect(await reader.peak == 1)
        await reader.finish(true)
        for _ in 0..<20 where monitor.lastReadWorks != true {
            await Task.yield()
        }
        #expect(monitor.lastReadWorks == true)
        #expect(await reader.count == 2)
        monitor.stop()
    }

    @Test func stopDiscardsInFlightSeedRead() async {
        let polling = ManualAccessibilityPolling()
        let reader = GatedAccessibilityReader()
        let monitor = PrivateWindowAccessibilityMonitor(readWorks: { await reader.read() }, scheduler: polling.scheduler)

        monitor.reconcile(privateWindows: false, sites: true, activity: false, livePolling: false, allowInitialSeed: true)
        await reader.waitForCount(1)
        monitor.stop()
        await reader.finish(true)
        #expect(await reader.count == 1)
        await Task.yield()
        #expect(monitor.lastAccess == nil)
    }

    @Test func expiringProbeCacheRespectsStartStampedTTLAndBypasses() {
        let nowBox = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
        let cache = ExpiringProbeCache<BrowserAccess>(
            ttl: .seconds(1),
            clock: { nowBox.withLock { $0 } }
        )
        let calls = LockedCounter()
        let first = cache.read {
            calls.increment()
            // Simulate 400ms IPC latency advancing clock before probe returns.
            nowBox.withLock { $0 = $0.advanced(by: .milliseconds(400)) }
            return .every
        }
        #expect(first == .every)
        #expect(calls.count == 1)

        // At probeStart + 900ms (still < probeStart + 1000ms): cache hit.
        nowBox.withLock { $0 = $0.advanced(by: .milliseconds(500)) }
        let cached = cache.read {
            calls.increment()
            return .none(listed: false)
        }
        #expect(cached == .every)
        #expect(calls.count == 1)

        // At probeStart + 1050ms (past start-stamped 1000ms TTL, even though < completion + 1000ms): miss.
        nowBox.withLock { $0 = $0.advanced(by: .milliseconds(150)) }
        let refreshed = cache.read {
            calls.increment()
            return .some(missing: [.edge])
        }
        #expect(refreshed == .some(missing: [.edge]))
        #expect(calls.count == 2)

        // bypassCache: true forces a fresh probe inside TTL.
        let bypassed = cache.read(bypassCache: true) {
            calls.increment()
            return .none(listed: true)
        }
        #expect(bypassed == .none(listed: true))
        #expect(calls.count == 3)
    }

    @Test func expiringProbeCacheInvalidateIsLockFreeAndBlocksStaleWriteBack() {
        let nowBox = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
        let cache = ExpiringProbeCache<BrowserAccess>(
            ttl: .seconds(60),
            clock: { nowBox.withLock { $0 } }
        )
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let probe1Result = OSAllocatedUnfairLock<BrowserAccess?>(initialState: nil)

        DispatchQueue.global(qos: .userInitiated).async {
            let value = cache.read {
                entered.signal()
                _ = release.wait(timeout: .now() + .seconds(5))
                return .none(listed: false)
            }
            probe1Result.withLock { $0 = value }
            finished.signal()
        }

        // Wait for probe #1 to block inside IPC (outside the lock).
        #expect(entered.wait(timeout: .now() + .seconds(5)) == .success)

        // invalidate() must return immediately without blocking on probe #1.
        cache.invalidate()

        // Release probe #1; its pre-invalidation result must NOT populate the cache.
        release.signal()
        #expect(finished.wait(timeout: .now() + .seconds(5)) == .success)
        #expect(probe1Result.withLock { $0 } == .none(listed: false))

        let calls = LockedCounter()
        let fresh = cache.read {
            calls.increment()
            return .every
        }
        #expect(fresh == .every)
        #expect(calls.count == 1)
    }

    @Test func siteSamplerDefaultProbeBypassesCacheUnlikeDefaultCachedRead() {
        let nowBox = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
        let cache = ExpiringProbeCache<BrowserAccess>(
            ttl: .seconds(1),
            clock: { nowBox.withLock { $0 } }
        )
        let calls = LockedCounter()
        let reader = AccessibilityTitleReader()

        // Negative twin: bypassCache == false collapses two back-to-back calls within TTL into 1 probe.
        _ = reader.browserAccess(using: cache, bypassCache: false) { calls.increment(); return .none(listed: false) }
        _ = reader.browserAccess(using: cache, bypassCache: false) { calls.increment(); return .every }
        #expect(calls.count == 1)

        // Positive: AccessibilityProbe.defaultAccess passes bypassCache: true so two back-to-back calls invoke probe twice.
        let probeCalls = LockedCounter()
        let first = AccessibilityProbe.defaultAccess(using: cache) { probeCalls.increment(); return .none(listed: false) }
        let second = AccessibilityProbe.defaultAccess(using: cache) { probeCalls.increment(); return .every }
        #expect(first == .none(listed: false))
        #expect(second == .every)
        #expect(probeCalls.count == 2)
    }
}

@MainActor
final class ManualAccessibilityPolling {
    var passes: [PermissionPollScheduler.Pass] = []
    var cancelled: [Int] = []
    var scheduler: PermissionPollScheduler {
        PermissionPollScheduler { [self] pass in
            let index = passes.count
            passes.append(pass)
            return { [weak self] in self?.cancelled.append(index) }
        }
    }
}

actor AccessibilitySampleReader {
    var works: Bool
    var count = 0
    init(_ works: Bool) { self.works = works }
    func set(_ works: Bool) { self.works = works }
    func read() -> Bool { count += 1; return works }
}

private actor GatedAccessibilityReader {
    var count = 0
    var peak = 0
    private var active = 0
    private var replies: [CheckedContinuation<Bool, Never>] = []
    private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []

    func read() async -> Bool {
        active += 1
        peak = max(peak, active)
        count += 1
        let works = await withCheckedContinuation { continuation in
            replies.append(continuation)
            let ready = waiters.filter { $0.0 <= count }
            waiters.removeAll { $0.0 <= count }
            for waiter in ready { waiter.1.resume() }
        }
        active -= 1
        return works
    }

    func waitForCount(_ target: Int) async {
        guard count < target else { return }
        await withCheckedContinuation { waiters.append((target, $0)) }
    }

    func finish(_ works: Bool) { replies.removeFirst().resume(returning: works) }
}
