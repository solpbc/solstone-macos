// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import solstone

@Suite("WindowExclusionManager reconcile")
@MainActor
struct WindowExclusionReconcileTests {
    private struct TestError: Error {}

    private func manager() -> WindowExclusionManager {
        WindowExclusionManager(excludedAppNames: [], excludePrivateBrowsing: false, excludedTitlePatterns: [])
    }

    private func plan(hidden: Set<pid_t>, excepted: Set<CGWindowID> = []) -> ExclusionPlan {
        var plan = ExclusionPlan()
        plan.hiddenPIDs = hidden
        plan.exceptedWindowIDs = excepted
        return plan
    }

    @Test func failedApplyDoesNotCommitThenRetrySucceeds() async {
        let manager = manager()
        let next = plan(hidden: [10], excepted: [1, 2])
        var applyCount = 0

        let failing: () async throws -> Bool = {
            applyCount += 1
            throw TestError()
        }
        await manager.reconcile(plan: next, apply: failing)
        #expect(applyCount == 1)
        #expect(manager.currentPlan == .empty)

        await manager.reconcile(plan: next) { applyCount += 1; return true }
        #expect(applyCount == 2)
        #expect(manager.currentPlan == next)
    }

    @Test func partialApplyIsNotCommittedSoTheNextTickRetries() async {
        let manager = manager()
        let next = plan(hidden: [42])
        var applyCount = 0

        await manager.reconcile(plan: next) { applyCount += 1; return false }
        #expect(manager.currentPlan == .empty)
        await manager.reconcile(plan: next) { applyCount += 1; return true }
        #expect(applyCount == 2)
        #expect(manager.currentPlan == next)
    }

    @Test func aPlanIsResolvedOnlyWhenEveryAppAndWindowWasListed() {
        let p = plan(hidden: [1, 2], excepted: [10])
        #expect(p.isFullyResolved(listedPIDs: [1, 2, 3], listedWindowIDs: [10, 11]))
        #expect(!p.isFullyResolved(listedPIDs: [1], listedWindowIDs: [10]))
        #expect(!p.isFullyResolved(listedPIDs: [1, 2], listedWindowIDs: []))
    }

    @Test func repeatOfCommittedPlanIsSuppressed() async {
        let manager = manager()
        let next = plan(hidden: [7])
        var applyCount = 0

        await manager.reconcile(plan: next) { applyCount += 1; return true }
        await manager.reconcile(plan: next) { applyCount += 1; return true }
        #expect(applyCount == 1)
    }

    @Test func distinctTransitionsEachCommitOnce() async {
        let manager = manager()
        var applyCount = 0

        await manager.reconcile(plan: plan(hidden: [1])) { applyCount += 1; return true }
        await manager.reconcile(plan: plan(hidden: [1], excepted: [5])) { applyCount += 1; return true }
        await manager.reconcile(plan: .empty) { applyCount += 1; return true }
        #expect(applyCount == 3)
        #expect(manager.currentPlan == .empty)
    }

    @Test func runningAppCacheAvoidsPerTickScansAndTracksNotificationsAndLookups() async {
        let center = NotificationCenter()
        let key = "testApp"
        final class Box<T> { var value: T; init(_ value: T) { self.value = value } }
        let fullScanCount = Box(0)
        let lookupPIDs = Box<[pid_t]>([])
        let liveApps = Box<[ExclusionApp]>([
            ExclusionApp(pid: 100, name: "SecretApp", bundleIdentifier: "com.example.secret")
        ])
        let liveWindows = Box<[ExclusionWindow]>([
            ExclusionWindow(id: 1, pid: 100, ownerName: "SecretApp", title: "Vault", layer: 0)
        ])
        let lookupTable: [pid_t: ExclusionApp] = [
            200: ExclusionApp(pid: 200, name: "SecretApp", bundleIdentifier: "com.example.secret")
        ]

        let manager = WindowExclusionManager(
            excludedAppNames: ["SecretApp"],
            excludePrivateBrowsing: false,
            excludedTitlePatterns: [],
            onScreenWindowsProvider: { liveWindows.value },
            runningAppsProvider: { fullScanCount.value += 1; return liveApps.value },
            lookupRunningApp: { pid in lookupPIDs.value.append(pid); return lookupTable[pid] },
            workspaceNotificationCenter: center,
            notificationAppExtractor: { $0.userInfo?[key] as? ExclusionApp }
        )
        manager.configure(onFiltersChanged: { _ in }, allDisplays: { nil }, isRecording: { false })

        // 10 steady-state ticks trigger only 1 initial full scan.
        for _ in 0..<10 {
            let computed = await manager.computePlanForTesting()
            #expect(computed.hiddenPIDs == [100])
        }
        #expect(fullScanCount.value == 1)
        #expect(lookupPIDs.value.isEmpty)

        // Unseen window PID triggers one targeted lookup and excludes on the same tick.
        liveWindows.value.append(ExclusionWindow(id: 2, pid: 200, ownerName: "OtherName", title: "Doc", layer: 0))
        let withNewPID = await manager.computePlanForTesting()
        #expect(withNewPID.hiddenPIDs == [100, 200])
        #expect(lookupPIDs.value == [200])
        #expect(fullScanCount.value == 1)

        // Non-app PID returning nil is cached while on screen, then re-queried after leaving and returning.
        liveWindows.value.append(ExclusionWindow(id: 3, pid: 300, ownerName: "WindowServer", title: "", layer: 0))
        _ = await manager.computePlanForTesting()
        _ = await manager.computePlanForTesting()
        #expect(lookupPIDs.value == [200, 300])

        liveWindows.value.removeAll { $0.pid == 300 }
        _ = await manager.computePlanForTesting()
        liveWindows.value.append(ExclusionWindow(id: 4, pid: 300, ownerName: "WindowServer", title: "", layer: 0))
        _ = await manager.computePlanForTesting()
        #expect(lookupPIDs.value == [200, 300, 300])

        // Launch and terminate notifications update cache without a full scan.
        let launched = ExclusionApp(pid: 400, name: "SecretApp", bundleIdentifier: "com.example.secret")
        center.post(name: NSWorkspace.didLaunchApplicationNotification, object: nil, userInfo: [key: launched])
        let afterLaunch = await manager.computePlanForTesting()
        #expect(afterLaunch.hiddenPIDs == [100, 200, 400])
        #expect(fullScanCount.value == 1)

        center.post(name: NSWorkspace.didTerminateApplicationNotification, object: nil, userInfo: [key: launched])
        let afterTerminate = await manager.computePlanForTesting()
        #expect(afterTerminate.hiddenPIDs == [100, 200])
        #expect(fullScanCount.value == 1)

        // Segment-boundary force refresh re-scans; disabling exclusions across a boundary clears cache.
        liveApps.value = [ExclusionApp(pid: 100, name: "SecretApp", bundleIdentifier: "com.example.secret")]
        let refreshed = await manager.computePlanForTesting(forceRefreshApps: true)
        #expect(refreshed.hiddenPIDs == [100])
        #expect(fullScanCount.value == 2)

        manager.updateExclusions(excludedAppNames: [], excludePrivateBrowsing: false, excludedTitlePatterns: [], readsAccessibilityTitles: false)
        _ = await manager.computePlanForTesting(forceRefreshApps: true)
        manager.updateExclusions(excludedAppNames: ["SecretApp"], excludePrivateBrowsing: false, excludedTitlePatterns: [], readsAccessibilityTitles: false)
        _ = await manager.computePlanForTesting()
        #expect(fullScanCount.value == 3)
    }

    @Test func incompleteApplyReSeedsCacheToEvictStaleTerminatedPID() async {
        final class Box<T> { var value: T; init(_ value: T) { self.value = value } }
        let fullScanCount = Box(0)
        let liveApps = Box<[ExclusionApp]>([
            ExclusionApp(pid: 100, name: "SecretApp", bundleIdentifier: "com.example.secret"),
            ExclusionApp(pid: 200, name: "SecretApp", bundleIdentifier: "com.example.secret")
        ])
        let manager = WindowExclusionManager(
            excludedAppNames: ["SecretApp"],
            excludePrivateBrowsing: false,
            excludedTitlePatterns: [],
            onScreenWindowsProvider: { [] },
            runningAppsProvider: { fullScanCount.value += 1; return liveApps.value },
            lookupRunningApp: { _ in nil }
        )

        let stalePlan = await manager.computePlanForTesting()
        #expect(stalePlan.hiddenPIDs == [100, 200])
        #expect(fullScanCount.value == 1)

        // PID 200 exited without delivering a termination notification; SCShareableContent lists only 100.
        liveApps.value = [ExclusionApp(pid: 100, name: "SecretApp", bundleIdentifier: "com.example.secret")]
        await manager.reconcile(plan: stalePlan) { false }

        // Next tick re-seeds from runningAppsProvider(), evicting 200 so apply can succeed.
        let converged = await manager.computePlanForTesting()
        #expect(converged.hiddenPIDs == [100])
        #expect(fullScanCount.value == 2)
        await manager.reconcile(plan: converged) { true }
        #expect(manager.currentPlan == converged)
    }

    @Test func streamBecameReadyRespectsIsRecordingGate() async {
        final class Box<T> { var value: T; init(_ value: T) { self.value = value } }
        let recording = Box(false)
        let manager = manager()
        manager.configure(onFiltersChanged: { _ in }, allDisplays: { nil }, isRecording: { recording.value })

        await manager.streamBecameReady()
        #expect(!manager.isTickTimerActiveForTesting)

        recording.value = true
        await manager.streamBecameReady()
        #expect(manager.isTickTimerActiveForTesting)

        manager.stop()
        #expect(!manager.isTickTimerActiveForTesting)
    }
}
