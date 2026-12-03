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
}
