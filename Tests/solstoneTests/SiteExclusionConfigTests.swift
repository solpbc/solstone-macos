// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import os
import Testing
import UpdateKit
@testable import solstone

@Suite("SiteExclusionConfig")
@MainActor
struct SiteExclusionConfigTests {
    private func suite() throws -> (UserDefaults, String) {
        let name = "site-exclusion-test-\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: name)), name)
    }

    @Test func excludedSitesRoundTripsThroughUserDefaults() throws {
        let (defaults, name) = try suite()
        defer { defaults.removePersistentDomain(forName: name) }

        var config = AppConfig()
        let sites200 = (1...200).map { "site\($0).com" }
        config.excludedSites = sites200
        try config.save(to: defaults)

        let loaded = AppConfig.load(from: defaults)
        #expect(loaded.excludedSites == sites200)
    }

    @Test func storedListExceedingCapIsNotTruncatedOnLoad() throws {
        let (defaults, name) = try suite()
        defer { defaults.removePersistentDomain(forName: name) }

        let sites205 = (1...205).map { "site\($0).com" }
        defaults.set(sites205, forKey: "excludedSites")

        let loaded = AppConfig.load(from: defaults)
        #expect(loaded.excludedSites.count == 205)
        #expect(loaded.excludedSites == sites205)
    }

    @Test func invalidAddressDoesNotPromptAndReturnsError() async {
        let promptCalled = OSAllocatedUnfairLock(initialState: 0)
        let probe = AccessibilityProbe(
            readWorks: { false },
            prompt: { promptCalled.withLock { $0 += 1 } }
        )
        let state = AppState.forSnapshot(config: AppConfig())
        state.accessibilityProbe = probe

        let error = await state.addExcludedSite("bank .com")
        #expect(error == UICopy.Websites.ERROR_INVALID_ADDRESS)
        #expect(promptCalled.withLock { $0 } == 0)
    }

    @Test func addEnforcesTwoHundredCap() async {
        var config = AppConfig()
        config.excludedSites = (1...200).map { "site\($0).com" }
        let state = AppState.forSnapshot(config: config)

        let error = await state.addExcludedSite("overflow.com")
        #expect(error == UICopy.Websites.ERROR_LIMIT_REACHED)
        #expect(state.config.excludedSites.count == 200)
    }

    @Test func withoutAccessibilityAddingIsRefusedWithoutAskingAndTheOwnersButtonAsks() async {
        let promptCalled = OSAllocatedUnfairLock(initialState: 0)
        let probe = AccessibilityProbe(
            readWorks: { false },
            prompt: { promptCalled.withLock { $0 += 1 } }
        )
        let state = AppState.forSnapshot(config: AppConfig(), snapshotAccessibilityCaution: true)
        state.accessibilityProbe = probe

        #expect(state.websitesNeedAccessibility)
        let error = await state.addExcludedSite("bank.com")
        #expect(error == UICopy.Websites.errorNeedsAccessibility(macOS: ProcessInfo.processInfo.operatingSystemVersion))
        #expect(state.config.excludedSites.isEmpty)
        #expect(promptCalled.withLock { $0 } == 0)

        state.askForAccessibility()
        #expect(promptCalled.withLock { $0 } == 1)
    }

    @Test func withAccessibilityAddingNeverAsks() async {
        let promptCalled = OSAllocatedUnfairLock(initialState: 0)
        let probe = AccessibilityProbe(
            readWorks: { true },
            prompt: { promptCalled.withLock { $0 += 1 } }
        )
        let state = AppState.forSnapshot(config: AppConfig(), snapshotAccessibilityCaution: false)
        state.accessibilityProbe = probe

        #expect(await state.addExcludedSite("bank.com") == nil)
        #expect(state.config.excludedSites == ["bank.com"])
        #expect(promptCalled.withLock { $0 } == 0)
    }

    @Test func forSnapshotWithSitesInitializesRuleAndUpdatesOnReconfig() {
        let config = AppConfig(
            excludedSites: ["bank.com"],
            excludePrivateBrowsing: false,
            excludePrivateBrowsingAccessibility: false
        )
        let state = AppState.forSnapshot(config: config, snapshotAccessibilityCaution: true)

        #expect(state.captureManager.siteRuleActive == true)
        #expect(state.captureManager.siteSampler != nil)
        #expect(state.siteAccessibilityCaution == true)
        #expect(state.privateWindowAccessibilityMonitor.isEnabled == false)

        // Calling updateConfig with a new site list reconfigures
        var newConfig = state.config
        newConfig.excludedSites = ["newsite.com", "other.com"]
        state.updateConfig(newConfig)

        #expect(state.captureManager.siteRuleActive == true)
        let activitySettings = DesktopActivitySettings(state.config)
        #expect(activitySettings.excludedSites == ["newsite.com", "other.com"])

        // Calling updateConfig with empty site list deactivates rule
        var emptyConfig = state.config
        emptyConfig.excludedSites = []
        state.updateConfig(emptyConfig)
        #expect(state.captureManager.siteRuleActive == false)
    }

    @Test func sitesListedWithoutAccessibilityToggleShowsSiteCautionWithoutPrivateWindowAttention() async throws {
        let (defaults, name) = try suite()
        defer { defaults.removePersistentDomain(forName: name) }

        var config = AppConfig(
            excludedSites: ["bank.com"],
            excludePrivateBrowsing: true,
            excludePrivateBrowsingAccessibility: false
        )
        let loginService = FakeLoginItemService(watchdogStatus: .notRegistered, mainAppStatus: .notFound)
        let state = AppState.forLoginItemTest(config: AppConfig(), loginService: loginService)

        let polling = ManualAccessibilityPolling()
        let reader = AccessibilitySampleReader(false)
        let monitor = PrivateWindowAccessibilityMonitor(
            readWorks: { await reader.read() },
            scheduler: polling.scheduler
        )
        state.privateWindowAccessibilityMonitor = monitor
        state.openSceneIds.insert(.settings)
        state.updateConfig(config)

        #expect(polling.passes.count == 1)
        await polling.passes[0]()

        #expect(state.menubarPresentation(durableUpdateStatus: .idle).attention != .privateWindows)
        #expect(state.siteAccessibilityCaution == true)
        #expect(state.privateWindowAccessibilityEnabled == false)

        let updateController = UpdateController(
            feedURL: nil,
            publicKey: nil,
            log: Logger.setup,
            errorDomain: "app.solstone.observer.updates",
            defaults: defaults
        ) { _, _ in nil }
        let settingsView = SettingsView(appState: state, updateController: updateController, openURL: { _ in true })
        #expect(settingsView.privateWindowAccessibilityState == .off)
    }

    @Test func enablingAccessibilityBindingRequestsAccessibilityEvenWithSitesListed() async throws {
        let (defaults, name) = try suite()
        defer { defaults.removePersistentDomain(forName: name) }

        var config = AppConfig(
            excludedSites: ["bank.com"],
            excludePrivateBrowsing: true,
            excludePrivateBrowsingAccessibility: false
        )
        let loginService = FakeLoginItemService(watchdogStatus: .notRegistered, mainAppStatus: .notFound)
        let state = AppState.forLoginItemTest(config: AppConfig(), loginService: loginService)

        let polling = ManualAccessibilityPolling()
        let reader = AccessibilitySampleReader(false)
        let monitor = PrivateWindowAccessibilityMonitor(
            readWorks: { await reader.read() },
            scheduler: polling.scheduler
        )
        state.privateWindowAccessibilityMonitor = monitor
        state.updateConfig(config)

        var askCount = 0
        state.requestPrivateWindowAccessibility = { askCount += 1 }

        let updateController = UpdateController(
            feedURL: nil,
            publicKey: nil,
            log: Logger.setup,
            errorDomain: "app.solstone.observer.updates",
            defaults: defaults
        ) { _, _ in nil }
        let settingsView = SettingsView(appState: state, updateController: updateController, openURL: { _ in true })

        settingsView.excludePrivateBrowsingAccessibilityBinding.wrappedValue = true
        #expect(askCount == 1)
    }

    @Test func togglingAccessibilityOffWithSitesPreservesSiteSamplingWithoutPrivateWindowAttention() async throws {
        let config = AppConfig(
            excludedSites: ["bank.com"],
            excludePrivateBrowsing: true,
            excludePrivateBrowsingAccessibility: true
        )
        let loginService = FakeLoginItemService(watchdogStatus: .notRegistered, mainAppStatus: .notFound)
        let state = AppState.forLoginItemTest(config: AppConfig(), loginService: loginService)
        // Readings are needed: here, desktop activity is collecting.
        state.captureManager.setActivityNeedsSiteReads(true)

        let polling = ManualAccessibilityPolling()
        let reader = AccessibilitySampleReader(false)
        let monitor = PrivateWindowAccessibilityMonitor(
            readWorks: { await reader.read() },
            scheduler: polling.scheduler
        )
        state.privateWindowAccessibilityMonitor = monitor
        state.openSceneIds.insert(.settings)
        state.updateConfig(config)

        #expect(polling.passes.count == 1)
        await polling.passes[0]()

        #expect(state.menubarPresentation(durableUpdateStatus: .idle).attention == .privateWindows)

        var updatedConfig = state.config
        updatedConfig.excludePrivateBrowsingAccessibility = false
        state.updateConfig(updatedConfig)

        #expect(polling.cancelled.isEmpty)
        await polling.passes[0]()

        #expect(state.siteAccessibilityCaution == true)
        #expect(state.menubarPresentation(durableUpdateStatus: .idle).attention != .privateWindows)
        #expect(state.privateWindowAccessibilityEnabled == false)

        try await state.captureManager.waitForSiteListDrain()
        let isPolling = await state.captureManager.siteSampler?.isPollingForTesting
        #expect(isPolling == true)
    }

    @Test func privateWindowAccessibilityEnabledTruthTable() {
        let loginService = FakeLoginItemService(watchdogStatus: .notRegistered, mainAppStatus: .notFound)
        let state = AppState.forLoginItemTest(config: AppConfig(), loginService: loginService)

        let polling = ManualAccessibilityPolling()
        let monitor = PrivateWindowAccessibilityMonitor(
            readWorks: { false },
            scheduler: polling.scheduler
        )
        state.privateWindowAccessibilityMonitor = monitor

        let bools = [false, true]
        let siteOptions: [[String]] = [[], ["bank.com"]]

        for excludePrivate in bools {
            for accessibility in bools {
                for sites in siteOptions {
                    var config = state.config
                    config.excludePrivateBrowsing = excludePrivate
                    config.excludePrivateBrowsingAccessibility = accessibility
                    config.excludedSites = sites
                    state.updateConfig(config)

                    let expectedConjunction = excludePrivate && accessibility
                    #expect(state.privateWindowAccessibilityEnabled == expectedConjunction,
                            "Mismatch for excludePrivate: \(excludePrivate), accessibility: \(accessibility), sites: \(sites)")
                    #expect(state.privateWindowAccessibilityMonitor.isEnabled == expectedConjunction)
                    // Always on: leave-out is offered only once Accessibility is known to work.
                    #expect(state.privateWindowAccessibilityMonitor.sitesEnabled)
                }
            }
        }
    }

    @Test func siteSafariCautionObservationFiresWhenGateCautionFlips() {
        var config = AppConfig()
        config.excludedSites = ["bank.com"]
        let loginService = FakeLoginItemService(watchdogStatus: .notRegistered, mainAppStatus: .notFound)
        let state = AppState.forLoginItemTest(config: config, loginService: loginService)

        let trackingFired = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = state.siteSafariCaution
        } onChange: {
            trackingFired.withLock { $0 = true }
        }

        var decision = SiteDecision()
        let key = SiteDecisionKey(windowID: 10, title: "T")
        let axErrorWalk = WebAreaWalkResult(urls: ["https://example.com"], completeness: .axError)
        for i in 1...10 {
            decision.evaluate(
                key: key,
                initialAXTitle: "T",
                finalAXTitle: "T",
                walk: axErrorWalk,
                sites: ["bank.com"],
                now: Double(i),
                isSweep: false
            )
        }
        #expect(decision.hasSafariCaution == true)

        state.captureManager.receiveSiteDecision(decision, axAvailable: true, generation: state.captureManager.siteListGeneration)

        #expect(trackingFired.withLock { $0 } == true)
        #expect(state.siteSafariCaution == true)
    }

    @Test func defaultConfigParksMonitorWithZeroRepeatingTimersAndPreservesSitesEnabled() async {
        let loginService = FakeLoginItemService(watchdogStatus: .notRegistered, mainAppStatus: .notFound)
        let state = AppState.forLoginItemTest(config: AppConfig(), loginService: loginService)

        let polling = ManualAccessibilityPolling()
        let reader = AccessibilitySampleReader(true)
        let monitor = PrivateWindowAccessibilityMonitor(
            readWorks: { await reader.read() },
            scheduler: polling.scheduler
        )
        state.privateWindowAccessibilityMonitor = monitor
        state.reconcilePrivateWindowAccessibility()

        #expect(state.config.isActivityEnabled == true)
        #expect(state.config.activityAccessibilityEnabled == true)
        #expect(!state.privateWindowAccessibilityEnabled)
        #expect(!state.needsLiveAccessibilityPolling)
        #expect(monitor.sitesEnabled)
        #expect(polling.passes.isEmpty)

        // Turning Screen Capture off (leaving default isActivityEnabled == true) stays parked.
        var allOff = state.config
        allOff.isScreenCaptureEnabled = false
        allOff.isMicrophoneCaptureEnabled = false
        state.updateConfig(allOff)
        #expect(state.config.isActivityEnabled == true)
        #expect(!state.config.isActivitySourceOn)
        #expect(!state.needsLiveAccessibilityPolling)
        #expect(polling.passes.isEmpty)

        for _ in 0..<20 where monitor.lastReadWorks == nil {
            await Task.yield()
        }
        #expect(await reader.count == 1)
        #expect(monitor.lastReadWorks == true)
        monitor.stop()
    }

    @Test func settingsOpenInvalidatesCachesAndTogglesLivePollingUnlikeJournalWindow() {
        let loginService = FakeLoginItemService(watchdogStatus: .notRegistered, mainAppStatus: .notFound)
        let state = AppState.forLoginItemTest(config: AppConfig(), loginService: loginService)

        let polling = ManualAccessibilityPolling()
        let monitor = PrivateWindowAccessibilityMonitor(readWorks: { true }, scheduler: polling.scheduler)
        state.privateWindowAccessibilityMonitor = monitor

        var invalidations = 0
        var invalidationBeforeArm = false
        state.invalidateAccessibilityCaches = {
            invalidations += 1
            invalidationBeforeArm = polling.passes.isEmpty
        }

        // Negative twin: opening Journal window neither invalidates caches nor arms polling.
        state.openSceneIds.insert(.journal)
        #expect(invalidations == 0)
        #expect(polling.passes.isEmpty)
        state.openSceneIds.remove(.journal)

        // Opening Settings invalidates caches before arming polling.
        state.openSceneIds.insert(.settings)
        #expect(invalidations == 1)
        #expect(invalidationBeforeArm)
        #expect(state.needsLiveAccessibilityPolling)
        #expect(polling.passes.count == 1)

        // Closing Settings cancels polling.
        state.openSceneIds.remove(.settings)
        #expect(!state.needsLiveAccessibilityPolling)
        #expect(polling.cancelled == [0])
        monitor.stop()
    }

    @Test func privateWindowAttentionConditionAndTerminationAndAwayControlLivePolling() async {
        let loginService = FakeLoginItemService(watchdogStatus: .notRegistered, mainAppStatus: .notFound)
        let state = AppState.forLoginItemTest(config: AppConfig(), loginService: loginService)

        let polling = ManualAccessibilityPolling()
        let reader = AccessibilitySampleReader(false)
        let monitor = PrivateWindowAccessibilityMonitor(readWorks: { await reader.read() }, scheduler: polling.scheduler)
        state.privateWindowAccessibilityMonitor = monitor

        // Enabling privateWindowAccessibilityEnabled under effectivePrivateWindowsNeedAttention arms polling.
        var config = state.config
        config.excludePrivateBrowsing = true
        config.excludePrivateBrowsingAccessibility = true
        state.updateConfig(config)
        #expect(state.needsLiveAccessibilityPolling)
        #expect(polling.passes.count == 1)

        // Screen lock (away) parks active polling AND launches zero seed reads even with Settings open.
        state.openSceneIds.insert(.settings)
        await state.capture.captureManager.lifecycleManager.handleScreenLocked()
        #expect(!state.needsLiveAccessibilityPolling)
        #expect(polling.cancelled == [0])
        #expect(!monitor.hasSeedTaskForTesting)
        await Task.yield()
        #expect(await reader.count == 0)

        // Unlock restores polling when a consumer is present.
        await state.capture.captureManager.lifecycleManager.handleScreenUnlocked()
        #expect(state.needsLiveAccessibilityPolling)
        #expect(polling.passes.count == 2)

        // Termination parks active polling immediately AND launches zero shutdown seed reads.
        state.isTerminating = true
        await Task.yield()
        #expect(!state.needsLiveAccessibilityPolling)
        #expect(polling.cancelled == [0, 1])
        #expect(await reader.count == 0)

        // Turning excludePrivateBrowsingAccessibility off cancels polling when Settings is closed.
        state.isTerminating = false
        state.openSceneIds.remove(.settings)
        #expect(polling.passes.count == 3)
        config.excludePrivateBrowsingAccessibility = false
        state.updateConfig(config)
        #expect(!state.needsLiveAccessibilityPolling)
        #expect(polling.cancelled == [0, 1, 2])

        // Turning excludePrivateBrowsing (outer switch) off also cancels polling.
        config.excludePrivateBrowsingAccessibility = true
        state.updateConfig(config)
        #expect(polling.passes.count == 4)
        config.excludePrivateBrowsing = false
        state.updateConfig(config)
        #expect(!state.needsLiveAccessibilityPolling)
        #expect(polling.cancelled == [0, 1, 2, 3])

        // Turning both screen capture and desktop activity off cancels polling even while privateWindowAccessibilityEnabled == true.
        config.excludePrivateBrowsing = true
        state.updateConfig(config)
        #expect(polling.passes.count == 5)
        config.isScreenCaptureEnabled = false
        config.isActivityEnabled = false
        state.updateConfig(config)
        #expect(!state.needsLiveAccessibilityPolling)
        #expect(polling.cancelled == [0, 1, 2, 3, 4])
        monitor.stop()
    }

#if SOLSTONE_BROWSER_INTAKE_PREVIEW
    @Test func authorizedBrowserExtensionSessionControlsLivePollingWithoutStartBrowserIntake() async {
        let loginService = FakeLoginItemService(watchdogStatus: .notRegistered, mainAppStatus: .notFound)
        let state = AppState.forLoginItemTest(config: AppConfig(), loginService: loginService)
        let fixedNow = Date(timeIntervalSince1970: 1_750_000_000)
        state.browserSessionNowProvider = { fixedNow }

        let polling = ManualAccessibilityPolling()
        let monitor = PrivateWindowAccessibilityMonitor(readWorks: { true }, scheduler: polling.scheduler)
        state.privateWindowAccessibilityMonitor = monitor
        state.reconcilePrivateWindowAccessibility()
        #expect(polling.passes.isEmpty)

        // Expired lease does NOT arm polling.
        let expiredProfile = BrowserHostProfile(
            lastSeen: fixedNow.addingTimeInterval(-120),
            handshake: .compatible,
            byeReason: nil,
            leaseExpiry: fixedNow.addingTimeInterval(-1)
        )
        state.browserHostSnapshot.publish(BrowserHostSnapshotValue(
            profiles: BrowserHostProfileGroup(safari: [expiredProfile])
        ))
        for _ in 0..<5 { await Task.yield() }
        #expect(!state.needsLiveAccessibilityPolling)
        #expect(polling.passes.isEmpty)

        // Profile with byeReason != nil does NOT arm polling.
        let byeProfile = BrowserHostProfile(
            lastSeen: fixedNow.addingTimeInterval(-10),
            handshake: .compatible,
            byeReason: "replaced",
            leaseExpiry: fixedNow.addingTimeInterval(60)
        )
        state.browserHostSnapshot.publish(BrowserHostSnapshotValue(
            profiles: BrowserHostProfileGroup(safari: [byeProfile])
        ))
        for _ in 0..<5 { await Task.yield() }
        #expect(!state.needsLiveAccessibilityPolling)
        #expect(polling.passes.isEmpty)

        // Live compatible authorized profile arms polling.
        let liveProfile = BrowserHostProfile(
            lastSeen: fixedNow.addingTimeInterval(-5),
            handshake: .compatible,
            byeReason: nil,
            leaseExpiry: fixedNow.addingTimeInterval(60)
        )
        state.browserHostSnapshot.publish(BrowserHostSnapshotValue(
            profiles: BrowserHostProfileGroup(safari: [liveProfile])
        ))
        for _ in 0..<10 where polling.passes.isEmpty { await Task.yield() }
        #expect(state.needsLiveAccessibilityPolling)
        #expect(polling.passes.count == 1)

        // Disconnecting cancels polling.
        state.browserHostSnapshot.publish(BrowserHostSnapshotValue(profiles: BrowserHostProfileGroup()))
        for _ in 0..<10 where polling.cancelled.isEmpty { await Task.yield() }
        #expect(!state.needsLiveAccessibilityPolling)
        #expect(polling.cancelled == [0])

        // Failed updater recovery: publishing while isTerminating == true must NOT permanently kill observation.
        state.isTerminating = true
        state.browserHostSnapshot.publish(BrowserHostSnapshotValue(
            profiles: BrowserHostProfileGroup(safari: [liveProfile])
        ))
        for _ in 0..<5 { await Task.yield() }
        #expect(polling.passes.count == 1) // still parked while terminating

        state.browserHostSnapshot.publish(BrowserHostSnapshotValue(profiles: BrowserHostProfileGroup()))
        for _ in 0..<5 { await Task.yield() }
        state.isTerminating = false
        state.browserHostSnapshot.publish(BrowserHostSnapshotValue(
            profiles: BrowserHostProfileGroup(safari: [liveProfile])
        ))
        for _ in 0..<10 where polling.passes.count < 2 { await Task.yield() }
        #expect(state.needsLiveAccessibilityPolling)
        #expect(polling.passes.count == 2)
        monitor.stop()
    }
#endif
}
