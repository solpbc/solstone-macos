// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import WebKit
import LocalAuthentication
import Testing
@testable import solstone
import Foundation

@Suite("Dashboard device unlock")
@MainActor
struct DashboardDeviceLockTests {
    @Test func explicitVerificationForEachChangeAndEachAdmission() async {
        var result = false
        var contexts: [LAContext] = []
        var writes: [Bool] = []
        let lock = DashboardDeviceLock(enabled: false, save: { writes.append($0) }, capability: { (true, true) }) { context, _ in
            contexts.append(context)
            return result
        }
        lock.setActive(true)
        #expect(!lock.covered && contexts.isEmpty)
        await lock.perform(.enable)
        #expect(!lock.enabled && writes.isEmpty)
        result = true
        await lock.perform(.enable)
        #expect(lock.enabled && lock.covered && writes == [true])
        await lock.perform(.unlock)
        #expect(!lock.covered)
        lock.screenLocked()
        lock.setActive(true)
        #expect(lock.covered)
        await lock.perform(.unlock)
        result = false
        await lock.perform(.disable)
        #expect(lock.enabled && writes == [true])
        result = true
        await lock.perform(.disable)
        #expect(!lock.enabled && writes == [true, false])
        #expect(Set(contexts.map(ObjectIdentifier.init)).count == 6)
        #expect(contexts.allSatisfy { $0.touchIDAuthenticationAllowableReuseDuration == 0 })
    }

    @Test func aCoveredWindowRetainsGraceButIdleAndScreenLockRevokeIt() async {
        var clock = Date()
        let lock = DashboardDeviceLock(enabled: true, save: { _ in }, now: { clock },
                                       capability: { (true, false) }, verify: { _, _ in true })
        lock.setActive(true)
        await lock.perform(.unlock)
        clock.addTimeInterval(290)
        lock.setActive(false)
        #expect(lock.covered && lock.admitted)
        lock.setActive(true)
        #expect(!lock.covered)
        clock.addTimeInterval(10)
        lock.activity()
        #expect(lock.covered && !lock.admitted)
        lock.policy(pinEnabled: true, seconds: 60)
        await lock.perform(.unlock)
        clock.addTimeInterval(59)
        lock.activity()
        clock.addTimeInterval(59)
        lock.expire()
        #expect(!lock.covered)
        lock.policy(pinEnabled: true, seconds: 0)
        lock.setActive(false)
        lock.setActive(true)
        #expect(lock.covered && !lock.admitted)
    }

    @Test func aScreenLockInvalidatesAnOutstandingApproval() async {
        var pending: CheckedContinuation<Bool, Never>?
        let lock = DashboardDeviceLock(enabled: true, save: { _ in }, capability: { (true, false) }) { _, _ in
            await withCheckedContinuation { pending = $0 }
        }
        lock.setActive(true)
        let unlock = Task { await lock.perform(.unlock) }
        while pending == nil { await Task.yield() }
        lock.screenLocked()
        pending?.resume(returning: true)
        await unlock.value
        lock.setActive(true)
        #expect(lock.covered && !lock.admitted)
    }

    @Test func aMountedJournalReceivesCurrentAdmissionAndCanLockOrOpenSettings() async throws {
        let server = try LocalDownloadServer(requireCapabilityCookie: false)
        defer { server.stop() }
        let lock = DashboardDeviceLock(enabled: true, save: { _ in }, capability: { (true, false) }, verify: { _, _ in true })
        lock.setActive(true)
        await lock.perform(.unlock)
        let host = JournalImportHost(contract: try #require(JournalImportContract.packaged()),
                                     intake: { nil }, liveBaseURL: { server.baseURL })
        host.dashboardLock = lock
        var openedSettings = false
        host.openDashboardSettings = { openedSettings = true }
        let config = JournalWebView.makeConfiguration(dataStore: .nonPersistent(), importHost: host)
        host.install(on: config.userContentController, for: server.baseURL)
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 640, height: 480), configuration: config)
        host.webView = web
        lock.publish = { [weak host] in host?.publishDashboardState() }
        lock.notifyScreenLock = { [weak host] in host?.screenLocked() }
        let window = NSWindow(contentRect: web.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = web
        defer {
            web.configuration.userContentController.removeAllScriptMessageHandlers()
            window.close()
        }
        web.load(URLRequest(url: server.baseURL))
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while try await web.evaluateJavaScript("!!window.solstoneJournalHost") as? Bool != true {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(25))
        }
        let result = try await web.callAsyncJavaScript("""
            const send = (type, body = {}) => window.solstoneJournalHost.send({type, version: 1, id: 'test', ...body});
            const stateAfter = async action => {
              const reply = new Promise((resolve, reject) => {
                const timer = setTimeout(() => reject(new Error('device state timed out')), 5000);
                window.solDashboardLock.deviceState = state => { clearTimeout(timer); resolve(state); };
              });
              await action();
              return await reply;
            };
            window.solDashboardLock = { deviceScreenLocked() {} };
            const first = await stateAfter(() => send('dashboardLock.policy', {pinEnabled: true, timeoutSeconds: 60}));
            await send('dashboardLock.openSettings');
            const locked = await stateAfter(() => send('dashboardLock.lock'));
            return first.supported && first.enabled && first.unlocked && !locked.unlocked;
            """, arguments: [:], in: nil, contentWorld: .page)
        #expect(result as? Bool == true)
        #expect(lock.interval == 60 && lock.covered && openedSettings)
    }

    @Test func lostPasswordPausesNoPinJournalAndHandsOffPinJournalOnce() async throws {
        var available = true
        var writes: [Bool] = []
        var verifyCalls = 0
        var screenLocks = 0
        let lock = DashboardDeviceLock(enabled: true, save: { writes.append($0) },
                                       capability: { (available, false) },
                                       verify: { _, _ in verifyCalls += 1; return true })
        lock.notifyScreenLock = { screenLocks += 1 }
        lock.setActive(true)
        await lock.perform(.unlock)
        #expect(!lock.covered && lock.admitted)

        // No-PIN journal: losing Mac password drops cover immediately without screenLock spam.
        lock.policy(pinEnabled: false, seconds: 300)
        available = false
        lock.refresh()
        #expect(!lock.covered && !lock.admitted && screenLocks == 0)

        // Turning off while unavailable succeeds without verify; refuses if password returned.
        let callsBeforeRefusal = verifyCalls
        available = true
        lock.disableWhenUnavailable()
        #expect(lock.enabled && lock.supported && verifyCalls == callsBeforeRefusal && writes.isEmpty)
        lock.policy(pinEnabled: true, seconds: 60)
        await lock.perform(.unlock)
        #expect(!lock.covered)

        // PIN journal: losing Mac password keeps cover ONLY until one-shot PIN handoff ack.
        available = false
        lock.refresh()
        #expect(lock.covered && !lock.admitted && screenLocks == 1)
        lock.acknowledgedPinGate(pinEnabled: true)
        #expect(!lock.covered && !lock.admitted)

        // Same-journal navigation while paused must not flash cover or re-fire screenLock.
        lock.resetDocument()
        lock.policy(pinEnabled: true, seconds: 60)
        #expect(!lock.covered && screenLocks == 1)

        // Disabling while password is still absent clears enabled without calling verify.
        let callsBeforeDisable = verifyCalls
        lock.disableWhenUnavailable()
        #expect(!lock.enabled && verifyCalls == callsBeforeDisable && writes == [false])
    }

    @Test func enablingFromJournalSettingsAdmitsOnceWithBoundedHandoff() async {
        var clock = Date()
        var pending: CheckedContinuation<Bool, Never>?
        let lock = DashboardDeviceLock(enabled: false, save: { _ in }, now: { clock },
                                       capability: { (true, true) }) { _, _ in
            await withCheckedContinuation { pending = $0 }
        }
        func run(_ action: DashboardDeviceLock.Action, during: (() -> Void)? = nil) async {
            let task = Task { await lock.perform(action) }
            while pending == nil { await Task.yield() }
            during?()
            let cont = pending
            pending = nil
            cont?.resume(returning: true)
            await task.value
        }
        lock.policy(pinEnabled: true, seconds: 0)

        // Return to journal without enabling clears the sticky flag.
        lock.noteSettingsOpenedFromJournal()
        lock.setActive(true)
        lock.setActive(false)
        await run(.enable)
        #expect(lock.enabled && !lock.admitted && lock.covered)
        await run(.disable)

        // Enable after clicking Settings from journal window: Touch ID's willResignActive
        // while checking must not clear the handoff, and returning within grace admits.
        lock.noteSettingsOpenedFromJournal()
        await run(.enable) { lock.appResignedActive() }
        #expect(lock.enabled && lock.admitted && lock.covered)
        // Policy arriving before window activation must not revoke handoff.
        lock.policy(pinEnabled: true, seconds: 0)
        #expect(lock.admitted)
        clock.addTimeInterval(5)
        lock.setActive(true)
        #expect(!lock.covered && lock.admitted)

        // Leaving app after enabling (while not checking) revokes pre-admission.
        await run(.disable)
        lock.setActive(false)
        lock.noteSettingsOpenedFromJournal()
        await run(.enable)
        #expect(lock.admitted)
        lock.appResignedActive()
        #expect(!lock.admitted && lock.covered)

        // Handoff expires after focusReturnGrace even at interval == 0.
        await run(.disable)
        lock.noteSettingsOpenedFromJournal()
        await run(.enable)
        #expect(lock.admitted)
        clock.addTimeInterval(DashboardDeviceLock.focusReturnGrace + 1)
        lock.expire()
        #expect(!lock.admitted && lock.covered)
    }

    @Test func attachedSheetPreservesImmediateLockAdmissionWhileOtherFocusLossLocks() async {
        let lock = DashboardDeviceLock(enabled: true, save: { _ in },
                                       capability: { (true, false) }, verify: { _, _ in true })
        lock.setActive(true)
        await lock.perform(.unlock)
        lock.policy(pinEnabled: true, seconds: 0)
        #expect(!lock.covered && lock.admitted)

        let coordinator = DashboardWindowFocusCoordinator()
        var deferred: [@MainActor () -> Void] = []
        let schedule: (@MainActor @escaping () -> Void) -> Void = { deferred.append($0) }

        // Sheet begins and takes key status: journal resigns key, deferred check sees sheet key.
        coordinator.willBeginSheet(schedule: schedule) { lock.setActive(true) }
        coordinator.didResignKey(hasAttachedSheet: true,
                                 immediateDeactivate: { lock.setActive(false) },
                                 schedule: schedule,
                                 onDefer: { lock.setActive(true) })
        #expect(lock.admitted && !lock.covered)
        for step in deferred { step() }
        deferred.removeAll()
        #expect(lock.admitted && !lock.covered)

        // Sheet ends and journal regains key on the next turn.
        coordinator.didEndSheet(schedule: schedule) { lock.setActive(true) }
        for step in deferred { step() }
        deferred.removeAll()
        #expect(lock.admitted && !lock.covered)

        // Deferred check where focus actually moved elsewhere (no sheet key) locks immediately.
        coordinator.willBeginSheet(schedule: schedule) { lock.setActive(false) }
        coordinator.didResignKey(hasAttachedSheet: true,
                                 immediateDeactivate: { lock.setActive(false) },
                                 schedule: schedule,
                                 onDefer: { lock.setActive(false) })
        for step in deferred { step() }
        deferred.removeAll()
        #expect(!lock.admitted && lock.covered)

        // Ordinary resign key without a sheet locks immediately.
        lock.setActive(true)
        await lock.perform(.unlock)
        coordinator.didResignKey(hasAttachedSheet: false,
                                 immediateDeactivate: { lock.setActive(false) },
                                 schedule: schedule,
                                 onDefer: { lock.setActive(true) })
        #expect(!lock.admitted && lock.covered)
    }

    @Test func coveredWebViewHidesClearsResponderAndPublishesPausedSupportedState() async throws {
        let server = try LocalDownloadServer(requireCapabilityCookie: false)
        defer { server.stop() }
        var available = true
        let lock = DashboardDeviceLock(enabled: true, save: { _ in },
                                       capability: { (available, false) }, verify: { _, _ in true })
        let host = JournalImportHost(contract: try #require(JournalImportContract.packaged()),
                                     intake: { nil }, liveBaseURL: { server.baseURL })
        host.dashboardLock = lock
        let config = JournalWebView.makeConfiguration(dataStore: .nonPersistent(), importHost: host)
        host.install(on: config.userContentController, for: server.baseURL)
        let web = JournalDropWebView(frame: NSRect(x: 0, y: 0, width: 320, height: 240),
                                     configuration: config)
        web.importHost = host
        host.webView = web
        lock.publish = { [weak host] in host?.publishDashboardState() }
        lock.notifyScreenLock = { [weak host] in host?.screenLocked() }
        let window = NSWindow(contentRect: web.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = web
        defer {
            web.configuration.userContentController.removeAllScriptMessageHandlers()
            window.close()
        }

        // Start hidden while covered; verify hidden WebView cannot stay firstResponder or key-view,
        // yet still loads and receives policy + paused state cleanly.
        window.makeFirstResponder(web)
        _ = JournalWebView.applyCoverState(true, to: web)
        #expect(web.isHidden)
        #expect(!web.canBecomeKeyView)
        #expect(!(window.firstResponder as? NSView === web || (window.firstResponder as? NSView)?.isDescendant(of: web) == true))

        web.load(URLRequest(url: server.baseURL))
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while try await web.evaluateJavaScript("!!window.solstoneJournalHost") as? Bool != true {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(25))
        }

        let initialState = try await web.callAsyncJavaScript("""
            return await new Promise((resolve, reject) => {
              const timer = setTimeout(() => reject(new Error('state timed out')), 5000);
              window.solDashboardLock = {
                deviceScreenLocked() {},
                deviceState(state) { clearTimeout(timer); resolve(state); }
              };
              window.solstoneJournalHost.send({type:'dashboardLock.policy', version:1, id:'p1', pinEnabled:false, timeoutSeconds:300});
            });
            """, arguments: [:], in: nil, contentWorld: .page) as? [String: Any]
        #expect(initialState?["supported"] as? Bool == true)
        #expect(initialState?["enabled"] as? Bool == true)
        #expect(initialState?["unlocked"] as? Bool == false)

        // Losing password publishes supported: true, enabled: false, unlocked: false.
        let pausedTask = Task<String?, Error> {
            try await web.callAsyncJavaScript("""
                return await new Promise((resolve, reject) => {
                  const timer = setTimeout(() => reject(new Error('paused state timed out')), 5000);
                  window.solDashboardLock.deviceState = state => { clearTimeout(timer); resolve(JSON.stringify(state)); };
                });
                """, arguments: [:], in: nil, contentWorld: .page) as? String
        }
        try await Task.sleep(for: .milliseconds(50))
        available = false
        lock.refresh()
        let pausedJSON = try #require(try await pausedTask.value)
        let pausedState = try #require(try JSONSerialization.jsonObject(with: Data(pausedJSON.utf8)) as? [String: Any])
        #expect(pausedState["supported"] as? Bool == true)
        #expect(pausedState["enabled"] as? Bool == false)
        #expect(pausedState["unlocked"] as? Bool == false)

        // Uncovering restores visibility cleanly.
        let revealed = JournalWebView.applyCoverState(false, to: web)
        #expect(revealed && !web.isHidden)
    }

    // MARK: - reveal hold

    @Test func uncoveringAPolicyDocumentHoldsTheOverlayUntilThePageRevealsOrSomethingCovers() async {
        let timers = ManualTimers()
        let lock = DashboardDeviceLock(enabled: true, save: { _ in }, capability: { (true, false) },
                                       verify: { _, _ in true }, schedule: timers.schedule)
        // An older journal never sends policy, so it never gets the hold.
        lock.setActive(true)
        await lock.perform(.unlock)
        #expect(!lock.covered && !lock.revealPending && !lock.overlayShown && timers.pending.isEmpty)
        lock.setActive(false)

        // A v1 document: the uncover and the hold are one mutation.
        lock.policy(pinEnabled: false, seconds: 300)
        lock.setActive(true)
        #expect(!lock.covered && lock.revealPending && lock.overlayShown)
        #expect(!lock.canRequestUnlock)
        #expect(!JournalWebView.webViewHidden(isCovered: lock.covered, lock: lock))
        #expect(timers.pending.map { $0.delay } == [DashboardDeviceLock.revealFallback])
        lock.pageRevealed()
        #expect(!lock.revealPending && !lock.overlayShown && lock.canRequestUnlock)

        // A revoke ends the hold.
        lock.setActive(false)
        lock.setActive(true)
        #expect(lock.revealPending)
        lock.lock()
        #expect(lock.covered && !lock.revealPending)

        // A Touch ID admission holds too, and a re-cover ends it.
        await lock.perform(.unlock)
        #expect(!lock.covered && lock.revealPending)
        lock.setActive(false)
        #expect(lock.covered && !lock.revealPending)

        // A new document ends the hold, and holds nothing until it sends policy.
        lock.setActive(true)
        #expect(lock.revealPending)
        lock.resetDocument()
        #expect(!lock.revealPending && !lock.overlayShown)
        lock.setActive(false)
        lock.setActive(true)
        #expect(!lock.covered && !lock.revealPending)
    }

    @Test func anEarlierFallbackTimerNeverEndsALaterHold() async {
        let timers = ManualTimers()
        let lock = DashboardDeviceLock(enabled: true, save: { _ in }, capability: { (true, false) },
                                       verify: { _, _ in true }, schedule: timers.schedule)
        lock.policy(pinEnabled: false, seconds: 300)
        lock.setActive(true)
        await lock.perform(.unlock)
        #expect(lock.revealPending && timers.pending.count == 1)
        lock.setActive(false)
        lock.setActive(true)
        #expect(lock.revealPending && timers.pending.count == 2)
        timers.fire(0)
        #expect(lock.revealPending)
        timers.fire(1)
        #expect(!lock.revealPending && !lock.overlayShown)
    }

    @Test func theRevealHoldEndsOnlyOnAnAcceptedUncoveredReplyForTheLatestDelivery() async throws {
        let timers = ManualTimers()
        let lock = DashboardDeviceLock(enabled: true, save: { _ in }, capability: { (true, false) },
                                       verify: { _, _ in true }, schedule: timers.schedule)
        let page = try await MountedFakePage.open(lock: lock)
        defer { page.close() }
        try await page.sendPolicy(pinEnabled: false)
        lock.setActive(true)
        await lock.perform(.unlock)
        #expect(lock.revealPending)

        // accepted, still covered: the hold stays.
        try await page.settle(expectingStates: 2)
        #expect(lock.revealPending)

        // An early return (here a newer serial already seen) is not accepted: the hold stays.
        _ = try await page.web.evaluateJavaScript("window.fakeCovered = false; window.solstoneDashboardSerial = 1e9; 0")
        try await page.publishAndSettle(expectingStates: 2)
        #expect(lock.revealPending)

        // accepted and uncovered: the hold ends.
        _ = try await page.web.evaluateJavaScript("window.solstoneDashboardSerial = 0; 0")
        try await page.publishAndSettle(expectingStates: 3)
        #expect(!lock.revealPending)

        // A stale reply that says uncovered never ends a newer hold.
        _ = try await page.web.evaluateJavaScript("window.fakeCovered = true; window.uncoveredReplies = 1; 0")
        lock.setActive(false)
        lock.setActive(true)
        page.host.publishDashboardState()
        lock.setActive(false)
        lock.setActive(true)
        page.host.publishDashboardState()
        #expect(lock.revealPending)
        try await page.settle(expectingStates: 5)
        #expect(lock.revealPending)
    }

    @Test func aScreenLockThatLeavesTheJournalOpenIsAcknowledgedOnce() async throws {
        let lock = DashboardDeviceLock(enabled: false, save: { _ in }, capability: { (true, false) },
                                       verify: { _, _ in true }, schedule: ManualTimers().schedule)
        let page = try await MountedFakePage.open(lock: lock, covered: false)
        defer { page.close() }
        try await page.sendPolicy(pinEnabled: false)
        lock.screenLocked()
        try await page.settle(expectingStates: 2)
        page.host.publishDashboardState()
        try await page.settle(expectingStates: 3)
        #expect(try await page.web.evaluateJavaScript("window.screenLocks") as? Int == 1)
    }

    /// The real page script on an on-screen web view: hidden while covered, admitted, then shown.
    /// The policy the page re-sends on return gets a reply that reports it uncovered.
    /// Needs a window WebKit treats as visible. A test runner launched on a build host does not
    /// get one, so it runs on demand from a logged-in desktop: SOLSTONE_ONSCREEN_WEBKIT=1.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SOLSTONE_ONSCREEN_WEBKIT"] == "1"))
    func theRealPageScriptReportsItsRevealToEndTheHold() async throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/dashboard-lock.js")
        let html = """
            <!doctype html><html><head><title>journal</title></head><body>
            <dialog id="dashboard-lock-screen"><h1 id="dashboard-lock-heading" tabindex="-1">locked</h1>
            <div id="dashboard-lock-words"></div><div id="dashboard-lock-mark"></div>
            <form id="dashboard-lock-form"><input id="dashboard-lock-pin"><button type="button" id="dashboard-lock-delete">x</button></form>
            <p id="dashboard-lock-error" data-wrong="wrong" data-wait="wait"></p><span id="dashboard-lock-seconds"></span>
            <div id="dashboard-lock-offline" hidden><button type="button" id="dashboard-lock-retry">retry</button></div>
            <div id="dashboard-lock-import" hidden></div><details id="dashboard-lock-forgot"></details>
            </dialog><p>open</p>
            <script src="/dashboard-lock.js"></script></body></html>
            """
        let server = try LocalDownloadServer(requireCapabilityCookie: false, routes: [
            "/dashboard": ("text/html; charset=utf-8", Data(html.utf8)),
            "/dashboard-lock.js": ("text/javascript", try Data(contentsOf: fixture)),
            "/api/dashboard-lock": ("application/json",
                                    Data(#"{"enabled":false,"revision":"r1","journal_id":"j1","timeout_seconds":300}"#.utf8)),
        ])
        defer { server.stop() }
        let timers = ManualTimers()
        let lock = DashboardDeviceLock(enabled: true, save: { _ in }, capability: { (true, false) },
                                       verify: { _, _ in true }, schedule: timers.schedule)
        let host = JournalImportHost(contract: try #require(JournalImportContract.packaged()),
                                     intake: { nil }, liveBaseURL: { server.baseURL })
        host.dashboardLock = lock
        let config = JournalWebView.makeConfiguration(dataStore: .nonPersistent(), importHost: host)
        host.install(on: config.userContentController, for: server.baseURL)
        let web = JournalDropWebView(frame: NSRect(x: 0, y: 0, width: 480, height: 360), configuration: config)
        web.importHost = host
        host.webView = web
        lock.publish = { [weak host] in host?.publishDashboardState() }
        lock.notifyScreenLock = { [weak host] in host?.screenLocked() }
        let window = NSWindow(contentRect: web.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = web
        // A test process runs no AppKit event loop; pump events below, so
        // the window server's visibility reaches the window and WebKit.
        _ = NSApplication.shared.setActivationPolicy(.accessory)
        window.orderFrontRegardless()
        defer {
            web.configuration.userContentController.removeAllScriptMessageHandlers()
            window.close()
        }
        try await waitUntil("the window on screen") { pumpEvents(); return window.occlusionState.contains(.visible) }
        // What the journal window does on each render.
        func render() {
            if JournalWebView.applyCoverState(JournalWebView.webViewHidden(isCovered: false, lock: lock), to: web) {
                lock.publish?()
            }
        }

        lock.setActive(true)
        render()
        #expect(web.isHidden)
        web.load(URLRequest(url: server.baseURL.appendingPathComponent("dashboard")))
        // Hidden, the page discovers its policy and draws its own device card.
        try await waitUntil("policy behind the cover") { lock.documentSentPolicy }
        try await waitUntil("the page's own card") {
            try await web.evaluateJavaScript("document.documentElement.hasAttribute('data-dashboard-covered')") as? Bool == true
        }

        await lock.perform(.unlock)
        #expect(lock.revealPending && lock.overlayShown)
        let shown = ContinuousClock.now
        render()
        #expect(!web.isHidden)
        let probe = "JSON.stringify({v: document.visibilityState, c: document.documentElement.hasAttribute('data-dashboard-covered'), d: !!document.documentElement.hasAttribute('data-dashboard-device'), s: window.solstoneDashboardSerial || 0})"
        let revealDeadline = ContinuousClock.now.advanced(by: .seconds(4))
        while lock.revealPending && ContinuousClock.now < revealDeadline {
            pumpEvents()
            try await Task.sleep(for: .milliseconds(20))
        }
        if lock.revealPending {
            let state = try await web.evaluateJavaScript(probe) as? String
            Issue.record("hold still up: page \(state ?? "?"), window visible \(window.isVisible), occlusion \(window.occlusionState.contains(.visible)), requests \(server.requestCount())")
            return
        }
        let elapsed = ContinuousClock.now - shown
        #expect(timers.pending.count == 1)  // the fallback never ran
        #expect(elapsed < .seconds(DashboardDeviceLock.revealFallback))
        #expect(try await web.evaluateJavaScript("document.documentElement.hasAttribute('data-dashboard-covered')") as? Bool == false)
        print("real page reveal ended the hold \(elapsed) after the web view was shown")
    }
}

@MainActor
private func pumpEvents() {
    RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
}

/// Fallback timers the test fires by hand.
@MainActor
final class ManualTimers {
    private(set) var pending: [(delay: TimeInterval, action: @MainActor () -> Void)] = []

    var schedule: @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> Void {
        { [self] delay, action in pending.append((delay, action)) }
    }

    func fire(_ index: Int) { pending[index].action() }
}

@MainActor
private func waitUntil(_ label: String, seconds: Int = 8, _ condition: () async throws -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
    while try await !condition() {
        guard ContinuousClock.now < deadline else {
            Issue.record("timed out waiting for \(label)")
            throw CancellationError()
        }
        try await Task.sleep(for: .milliseconds(20))
    }
}

/// A journal document on the live origin whose lock script is a fake the test controls:
/// it counts deliveries and screen locks and reports `fakeCovered`, or uncovered for the
/// first `uncoveredReplies` deliveries after that is set.
@MainActor
private struct MountedFakePage {
    let server: LocalDownloadServer
    let host: JournalImportHost
    let web: WKWebView
    let window: NSWindow

    static func open(lock: DashboardDeviceLock, covered: Bool = true) async throws -> MountedFakePage {
        let server = try LocalDownloadServer(requireCapabilityCookie: false)
        let host = JournalImportHost(contract: try #require(JournalImportContract.packaged()),
                                     intake: { nil }, liveBaseURL: { server.baseURL })
        host.dashboardLock = lock
        let config = JournalWebView.makeConfiguration(dataStore: .nonPersistent(), importHost: host)
        host.install(on: config.userContentController, for: server.baseURL)
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 320, height: 240), configuration: config)
        host.webView = web
        lock.publish = { [weak host] in host?.publishDashboardState() }
        lock.notifyScreenLock = { [weak host] in host?.screenLocked() }
        let window = NSWindow(contentRect: web.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = web
        let page = MountedFakePage(server: server, host: host, web: web, window: window)
        web.load(URLRequest(url: server.baseURL))
        try await waitUntil("the host adapter") { try await web.evaluateJavaScript("!!window.solstoneJournalHost") as? Bool == true }
        _ = try await web.evaluateJavaScript("""
            window.states = 0; window.screenLocks = 0; window.fakeCovered = \(covered); window.uncoveredReplies = 0;
            window.solDashboardLock = {
              deviceScreenLocked() { window.screenLocks += 1; },
              deviceState(state) { window.states += 1; },
              get covered() {
                if (window.uncoveredReplies > 0) { window.uncoveredReplies -= 1; return false; }
                return window.fakeCovered;
              }
            };
            0
            """)
        return page
    }

    func sendPolicy(pinEnabled: Bool) async throws {
        _ = try await web.callAsyncJavaScript(
            "await window.solstoneJournalHost.send({type: 'dashboardLock.policy', version: 1, id: 'p', pinEnabled, timeoutSeconds: 300}); return 0",
            arguments: ["pinEnabled": pinEnabled], in: nil, contentWorld: .page)
        try await settle(expectingStates: 1)
    }

    /// Waits for the page to have taken `count` deliveries, then for one more round trip so
    /// every earlier reply has reached the host.
    func settle(expectingStates count: Int) async throws {
        try await waitUntil("\(count) deliveries") { try await web.evaluateJavaScript("window.states") as? Int == count }
        _ = try await web.evaluateJavaScript("0")
        await Task.yield()
    }

    func publishAndSettle(expectingStates count: Int) async throws {
        host.publishDashboardState()
        try await settle(expectingStates: count)
    }

    func close() {
        web.configuration.userContentController.removeAllScriptMessageHandlers()
        window.close()
        server.stop()
    }
}
