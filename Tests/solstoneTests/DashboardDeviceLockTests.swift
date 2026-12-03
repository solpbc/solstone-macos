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

    @Test func unavailableVerifierOnlyDefersToAnAcknowledgedPinGate() {
        let lock = DashboardDeviceLock(enabled: true, save: { _ in }, capability: { (false, false) }, verify: { _, _ in false })
        lock.setActive(true)
        lock.acknowledgedPinGate(pinEnabled: false)
        #expect(lock.covered)
        lock.acknowledgedPinGate(pinEnabled: true)
        #expect(!lock.covered && !lock.admitted)
        lock.resetDocument()
        #expect(lock.covered)
    }
}
