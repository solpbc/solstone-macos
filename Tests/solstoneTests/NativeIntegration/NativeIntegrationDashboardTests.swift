// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Darwin
import Foundation
import SolstoneSPL
import SwiftUI
import Testing
import WebKit
@testable import solstone

@Suite(.enabled(if: NativeJournalFixture.isEnabled), .serialized)
@MainActor
struct NativeIntegrationDashboardTests {
    @Test func originStaysWithTheWindowThroughReplacementAndDisconnect() async throws {
        let fixture = try await NativeJournalFixture.start()
        do {
            try await exercise(try await fixture.pair())
        } catch {
            _ = try? await fixture.stop()
            throw error
        }
        let stopped = try await fixture.stop()
        #expect(stopped.allAdmittedProcessesGone)
        #expect(stopped.forbiddenHomeArtifacts.isEmpty)
        #expect(stopped.fixtureTreeRemoved)
    }

    private func exercise(_ pairing: StoredPairing) async throws {
        let owner = TunnelLifecycleOwner(
            keychainStore: InMemoryPairingStore(pairing: pairing),
            pathMonitoringSource: NoopPathMonitoringSource()
        )
        owner.start()
        do {
            try await exercise(owner, pairing)
        } catch {
            await owner.stop()
            throw error
        }
        await owner.stop()
    }

    private func exercise(_ owner: TunnelLifecycleOwner, _ pairing: StoredPairing) async throws {
        let connected = await NativeJournalFixture.waitUntil(timeout: .seconds(20)) { owner.sourcePort != nil }
        try #require(connected)
        let port = try #require(owner.sourcePort)
        let app = AppState.forSnapshot(initialTunnelPairing: pairing, tunnelLifecycleOwner: owner)
        owner.retireJournalPage = { app.journalPage.retire() }
        let store = WKWebsiteDataStore.nonPersistent()
        let window = NSWindow(contentRect: NSRect(x: 30, y: 40, width: 900, height: 700),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier(SolstoneSceneID.journal.rawValue)
        defer {
            app.journalPage.retire()
            window.close()
        }
        func open(_ destination: JournalWindowDestination = .root, offline: Bool = false) {
            app.openSceneIds.insert(.journal)
            app.requestOpenJournal(destination)
            window.contentView = NSHostingView(rootView: JournalWindowSceneRoot(
                appState: app, resolveHomeBase: {
                    guard !offline, let live = owner.sourcePort else { return .held }
                    return .url("http://127.0.0.1:\(live)")
                },
                websiteDataStore: { store }
            ))
            window.makeKeyAndOrderFront(nil)
        }
        func closeWindow() {
            window.orderOut(nil)
            app.openSceneIds.remove(.journal)
            window.contentView = nil
        }
        // Current fixtures must negotiate. Set only for a pre-continuity journal.
        let participates = ProcessInfo.processInfo.environment["SOLSTONE_EXPECT_LEGACY_DASHBOARD"] != "1"
        open()
        let loaded = await NativeJournalFixture.waitUntil(timeout: .seconds(20)) {
            app.journalPage.session?.state == .loaded && app.dashboardLock.documentSentPolicy
                && (app.journalPage.coordinator?.importHost?.continuity.isTakingPart == participates)
        }
        try #require(loaded)
        let page = try #require(app.journalPage.view)
        if participates {
            let host = try #require(app.journalPage.coordinator?.importHost)
            let doc = try #require(host.dashboardDocument)
            host.provisionalNavigationStarted()
            #expect(host.dashboardDocument == doc)
            #expect(host.continuity.isTakingPart)
        }
        _ = try await page.evaluateJavaScript("window.draft = 'fictional'")
        #expect(!canBind(port))
        let generation = owner.transportIncarnation
        await owner.replaceLiveTransport(with: pairing)
        #expect(owner.transportIncarnation > generation)
        #expect(owner.sourcePort == port)
        #expect(!canBind(port))
        let serving = await TunnelLifecycleOwner.httpStatusProbe(localPort: port, timeout: .seconds(5))
        #expect(serving)
        // These events precede AppKit actually hiding the window. They must
        // allow activation by click without reporting visible content.
        NotificationCenter.default.post(name: NSWindow.willMiniaturizeNotification, object: window)
        _ = try await clickWhileHidden(app)
        NotificationCenter.default.post(name: NSApplication.willHideNotification, object: NSApp)
        _ = try await clickWhileHidden(app)
        closeWindow()
        #expect(app.journalPage.waiting == participates)
        #expect(!app.notices.isCovered())
        #expect(!app.notices.isOverlayShown())
        await owner.handleUnexpectedStateStreamCompletion(forIncarnation: owner.transportIncarnation)
        #expect(owner.sourcePort == nil)
        #expect(!canBind(port))
        await owner.reevaluatePairing()
        let resumed = await NativeJournalFixture.waitUntil(timeout: .seconds(20)) { owner.sourcePort == port }
        try #require(resumed)
        open()
        let returned = await NativeJournalFixture.waitUntil(timeout: .seconds(20)) {
            app.journalPage.view?.window === window && app.journalPage.session?.state == .loaded
        }
        try #require(returned)
        let current = try #require(app.journalPage.view)
        // A headless runner has no animation frames. It must stay covered.
        if participates {
            let hidden = try await current.evaluateJavaScript("document.hidden") as? Bool
            if hidden == true {
                #expect(app.journalPage.waiting)
                #expect(app.notices.isCovered())
                let timedOut = await NativeJournalFixture.waitUntil(timeout: .seconds(8)) {
                    app.journalPage.unverified
                }
                try #require(timedOut)
                app.journalPage.retry()
                #expect(!app.journalPage.unverified)
                app.journalPage.coordinator?.importHost?.continuity.note(availability: .unknown)
                let offeredAgain = await NativeJournalFixture.waitUntil(timeout: .seconds(8)) {
                    app.journalPage.unverified && app.journalPage.waiting
                }
                #expect(offeredAgain)
            } else {
                let revealed = await NativeJournalFixture.waitUntil(timeout: .seconds(10)) { !app.journalPage.waiting }
                #expect(revealed)
            }
        }
        let draft = try await current.evaluateJavaScript("window.draft === 'fictional'")
        #expect((current === page) == participates)
        #expect(draft as? Bool == participates)
        closeWindow()
        if participates {
            // Even though the detached page is shielded, a click must still
            // open its own destination, and never bypass a screen lock.
            let destination = try await clickWhileHidden(app)
            open(destination, offline: true)
            let replaced = await NativeJournalFixture.waitUntil(timeout: .seconds(5)) {
                !app.journalPage.waiting && app.journalPage.view == nil
            }
            try #require(replaced)
            #expect(current.navigationDelegate == nil)
            closeWindow()
            open()
            let again = await NativeJournalFixture.waitUntil(timeout: .seconds(20)) {
                app.journalPage.session?.state == .loaded &&
                    app.journalPage.coordinator?.importHost?.continuity.isTakingPart == true
            }
            try #require(again)
            closeWindow()
            #expect(app.journalPage.waiting)
        }
        await owner.fenceOrdinaryTraffic(for: pairing) {}
        #expect(app.journalPage.view == nil)
        #expect(current.navigationDelegate == nil)
        #expect(canBind(port))
    }

    private func clickWhileHidden(_ app: AppState) async throws -> JournalWindowDestination {
        let notices = app.notices
        #expect(!notices.isCovered())
        #expect(!notices.loop.covered)
        #expect(!notices.loop.host.visible)
        let pairing = String(repeating: "1", count: 64)
        let id = String(repeating: "a", count: 32)
        let feed = ScriptedNoticeTransport()
        feed.routes["/api/notifications"] = NoticeHTTPResult(status: 200,
            body: Data(#"{"protocol_version":1,"generation":"g1","revision":1,"items":[]}"#.utf8), failed: false)
        feed.routes["/app/notifications/ready.json"] = NoticeHTTPResult(status: 200,
            body: Data(#"{"protocol_version":1}"#.utf8), failed: false)
        notices.loop.transport = feed
        notices.pairingState = { .verified(pairing) }
        var routed: JournalWindowDestination?
        notices.openJournal = { routed = $0 }
        if notices.loop.book.generation.isEmpty { _ = await notices.loop.step(sleep: false) }
        try #require(notices.loop.support == .ready)
        try #require(notices.loop.book.generation == "g1")
        let click = NoticeIdentifier.Click(scope: NoticeIdentifier.scope(for: pairing), generation: "g1", id: id)
        notices.loop.setScreenLocked(true)
        notices.openNotice(click)
        #expect(routed == nil)
        notices.loop.setScreenLocked(false)
        notices.openNotice(click)
        let destination = try #require(routed)
        #expect(destination.path == "/app/notifications/\(id)")
        return destination
    }

    private func canBind(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { Issue.record("socket failed"); return false }
        defer { close(fd) }
        var flag: Int32 = 1
        #expect(setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &flag, 4) == 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(port).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                let bound = Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
                if !bound { #expect(errno == EADDRINUSE) }
                return bound
            }
        }
    }
}
