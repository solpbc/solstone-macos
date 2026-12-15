// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import Foundation
import Testing
@testable import solstone

// The Mac's ways into a tile: the dashboard bridge, the link, and the lock that closes it.
// Every fixture here is made up.

private let tileA = "tl_0123456789abcdef01234567"

@Suite("Web Tile on the Mac")
@MainActor
struct WebTileMacTests {
    private let base = URL(string: "http://127.0.0.1:52123/")!
    private let top = JournalImportSender(isMainFrame: true, scheme: "http", host: "127.0.0.1", port: 52123, isThisWebView: true)

    private func host() throws -> JournalImportHost {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Sources/solstone/Resources/import-host-contract.json"))
        let contract = try #require(JournalImportContract(data: data))
        let tiles = try Data(contentsOf: root.appendingPathComponent("Sources/solstone/Resources/tile-host-contract.json"))
        let base = self.base
        let host = JournalImportHost(
            contract: contract,
            intake: { nil },
            liveBaseURL: { base },
            presentPicker: { _, _ in nil }
        )
        host.tileContract = try #require(JournalTileContract(data: tiles))
        return host
    }

    private func json(_ object: [String: Any]) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)!
    }

    private func decode(_ reply: String?) throws -> [String: Any] {
        let text = try #require(reply)
        return try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    @Test func theDashboardHearsOfTileOpenOnlyWhileTheJournalHasTiles() throws {
        let host = try host()
        host.tilesAvailable = { false }
        let dark = try #require(host.userScript(for: base)).source
        #expect(dark.contains(", [])"))
        #expect(!dark.contains(#"["tile.open"]"#))
        host.tilesAvailable = { true }
        let lit = try #require(host.userScript(for: base)).source
        #expect(lit.contains(#"["tile.open"])"#))
        // Only the journal's real-lock event closes a tile; its every-cover event doesn't.
        #expect(lit.contains("'sol-dashboard-lock-engaged'"))
        #expect(!lit.contains("sol-dashboard-locked"))
    }

    @Test func tileOpenAnswersWithItsResult() async throws {
        let host = try host()
        host.tilesAvailable = { true }
        var asked: [String] = []
        host.openTile = { tileId in
            asked.append(tileId)
            return .unavailable(reason: "busy")
        }
        let reply = try decode(await host.handle(body: json(["type": "tile.open", "id": "o-1", "tileId": tileA]), from: top))
        #expect(reply["type"] as? String == "tile.result")
        #expect(reply["id"] as? String == "o-1")
        #expect(reply["status"] as? String == "unavailable")
        #expect(reply["reason"] as? String == "busy")
        #expect(asked == [tileA])

        let malformed = try decode(await host.handle(body: json(["type": "tile.open", "id": "o-2", "tileId": "tl_../x"]), from: top))
        #expect(malformed["type"] as? String == "unsupported")
        #expect(asked == [tileA])

        // A page that wasn't told `tile.open` exists can't use it.
        host.tilesAvailable = { false }
        let dark = try decode(await host.handle(body: json(["type": "tile.open", "id": "o-3", "tileId": tileA]), from: top))
        #expect(dark["type"] as? String == "unsupported")
        #expect(asked == [tileA])
    }

    @Test func theDashboardCoveringItselfClosesTheTile() async throws {
        let host = try host()
        var covered = 0
        host.tileCovered = { covered += 1 }
        _ = await host.handle(body: json(["type": "tile.covered"]), from: top)
        #expect(covered == 1)
    }

    @Test func coldOpenerHearsTheWorkspaceBeforeThereIsAWindow() {
        let opener = WebTileOpener.shared
        #expect(!opener.hasTileWindow)
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            let before = opener.flow.ticket
            NSWorkspace.shared.notificationCenter.post(name: name, object: nil)
            #expect(opener.flow.ticket != before)
        }
    }

    @Test func tileAuthenticationIsProvisionalUntilPresentation() async {
        let lock = DashboardDeviceLock(enabled: true, save: { _ in }, capability: { (true, false) }, verify: { _, _ in true })
        lock.refresh()
        guard case .confirm(let first) = await lock.verifyTile() else { Issue.record("authentication refused"); return }
        #expect(!lock.admitted)
        lock.screenLocked()
        #expect(!first())
        guard case .confirm(let second) = await lock.verifyTile() else { Issue.record("authentication refused"); return }
        #expect(second())
        #expect(!first())
        #expect(lock.admitted)
    }

    @Test func aSlowFirstPackageCannotRestartTheDeviceDeadline() async {
        enum Event { case grace, idle, focusLoss, appSwitch, withinGrace, withinIdle, independentJournal }
        for event in [Event.grace, .idle, .focusLoss, .appSwitch, .withinGrace, .withinIdle, .independentJournal] {
            var now = Date(timeIntervalSince1970: 1000)
            let lock = DashboardDeviceLock(enabled: true, save: { _ in }, now: { now },
                capability: { (true, false) }, verify: { _, _ in true })
            lock.policy(pinEnabled: true, seconds: event == .focusLoss ? 0 : 60)
            lock.setActive(event == .idle || event == .focusLoss || event == .withinIdle || event == .independentJournal)
            let proof = await lock.verifyTile()
            let shouldOpen = event == .withinGrace || event == .withinIdle
            if event == .independentJournal {
                now.addTimeInterval(40)
                await lock.perform(.unlock)
            }
            await exerciseDelayedTile(proof, shouldOpen: shouldOpen) {
                switch event {
                case .grace:
                    now.addTimeInterval(DashboardDeviceLock.focusReturnGrace)
                    lock.expire()
                case .idle: now.addTimeInterval(60)
                case .focusLoss: lock.setActive(false)
                case .appSwitch: lock.appResignedActive()
                case .withinGrace: now.addTimeInterval(DashboardDeviceLock.focusReturnGrace - 1)
                case .withinIdle: now.addTimeInterval(59)
                case .independentJournal: now.addTimeInterval(20)
                }
            }
            #expect(lock.admitted == (shouldOpen || event == .independentJournal))
            if shouldOpen {
                now.addTimeInterval(1)
                lock.expire()
                #expect(!lock.admitted)
            }
        }
    }

    @Test func tileOnlyAdmissionEndsRegardlessOfScreenLockObserverOrder() async {
        for screenFirst in [false, true] {
            var challenges = 0
            let lock = DashboardDeviceLock(enabled: true, save: { _ in }, capability: { (true, false) }, verify: { _, _ in challenges += 1; return true })
            await lock.perform(.unlock)
            #expect(lock.admitted)
            lock.closeTiles = { [weak lock] in lock?.tileDismissed() }
            if screenFirst { lock.screenLocked() }
            lock.tileDismissed()
            #expect(!lock.admitted)
            guard case .confirm(let next) = await lock.verifyTile() else { Issue.record("refused"); return }
            #expect(next())
            #expect(challenges == 2)
            lock.journalWindowOpened()
            lock.tileDismissed()
            #expect(lock.admitted)
        }
    }

    @Test func tileLinksParse() {
        #expect(JournalLink("solstone://tile/\(tileA)") == .tile(tileA))
        #expect(JournalLink("solstone://tile/\(tileA)?x=1") == .invalid)
        #expect(JournalLink("solstone://tile/TL_0123") == .invalid)
    }

    @Test func everyLossOfAdmissionClosesTheTileButClosingTheJournalWindowDoesNot() async {
        var supported = true
        let lock = DashboardDeviceLock(enabled: true, save: { _ in }, capability: { (supported, false) }, verify: { _, _ in true })
        var closes = 0
        var journalClosed = 0
        lock.closeTiles = { closes += 1 }
        lock.journalClosed = { journalClosed += 1 }

        lock.journalWindowOpened()
        lock.setActive(true)
        await lock.perform(.unlock)
        lock.journalWindowClosed()
        #expect(closes == 0)
        #expect(journalClosed == 1)
        #expect(!lock.journalWindowOpen)

        lock.lock()
        #expect(closes == 1)
        lock.screenLocked()
        #expect(closes == 2)
        lock.changeJournal()
        #expect(closes == 3)
        supported = false
        lock.refresh()
        #expect(closes == 4)
        supported = true
        lock.refresh()
        lock.setActive(true)
        await lock.perform(.unlock)
        lock.policy(pinEnabled: true, seconds: 0)
        let before = closes
        lock.setActive(false)
        #expect(closes == before + 1, "leaving with an immediate timeout locks, and the tile goes")
    }

    @Test func usingTheTileWindowIsUsingTheJournalSoNeitherUnlockTimesOutUnderIt() async {
        var clock = Date(timeIntervalSince1970: 1_000_000)
        let lock = DashboardDeviceLock(enabled: true, save: { _ in }, now: { clock },
                                       capability: { (true, false) }, verify: { _, _ in true })
        var closes = 0
        var pageTold = 0
        lock.closeTiles = { closes += 1 }
        lock.pageActivity = { pageTold += 1 }
        lock.journalWindowOpened()
        lock.setActive(true)
        await lock.perform(.unlock)
        #expect(lock.admitted)
        #expect(lock.interval == 300, "no PIN: this Mac's own unlock lasts 300 s")
        // The owner works only in the tile window, past both unlocks' timeouts.
        for _ in 0..<12 {
            clock += 60
            lock.tileActivity()
        }
        #expect(closes == 0)
        #expect(lock.admitted)
        #expect(pageTold == 12, "each input is passed to the open journal page")
        // Input stops: the Mac's unlock still times out, and the tile goes.
        clock += 301
        lock.expire()
        #expect(!lock.admitted)
        #expect(closes == 1)
        lock.tileActivity()
        #expect(pageTold == 12, "a locked journal isn't kept open by tile input")
    }

    @Test func theTileWindowTimesOutUnderTheJournalPinWhenItIsTheOnlyLock() {
        let off = DashboardDeviceLock(enabled: false, save: { _ in }, capability: { (true, false) }, verify: { _, _ in true })
        #expect(!WebTileWindowController.timed(off))
        #expect(off.journalTimeoutSeconds == nil)
        off.policy(pinEnabled: true, seconds: 120)
        #expect(WebTileWindowController.timed(off))
        #expect(off.interval == 120)
        #expect(off.journalTimeoutSeconds == 120, "the tile's idle timeout is the last policy seen")
        off.resetDocument()
        #expect(off.journalTimeoutSeconds == 120, "kept across page loads")
        off.changeJournal()
        #expect(off.journalTimeoutSeconds == nil, "dropped with the journal")
        let device = DashboardDeviceLock(enabled: true, save: { _ in }, capability: { (true, false) }, verify: { _, _ in true })
        device.refresh()
        #expect(WebTileWindowController.timed(device))
    }

    @Test func tileWindowIdleTimerArmsOnlyWhenDeviceOrJournalLockIsOn() async throws {
        let lock = DashboardDeviceLock(
            enabled: false,
            save: { _ in },
            capability: { (true, false) },
            verify: { _, _ in true }
        )
        let controller = WebTileWindowController(lock: lock)
        defer { controller.dismiss() }

        // Neither device lock nor journal lock active: no 1 Hz idle timer.
        controller.show(notice: "waiting", tileId: "tile-1", title: "Tile")
        #expect(!controller.needsIdleTimer)
        #expect(!controller.isIdleTimerActiveForTesting)

        // Enabling device lock while window is open arms the timer via observation.
        await lock.perform(.enable)
        try await waitUntil(timeout: .seconds(2)) { await MainActor.run { controller.isIdleTimerActiveForTesting } }
        #expect(controller.needsIdleTimer)

        // Disabling device lock stops the timer immediately.
        await lock.perform(.disable)
        try await waitUntil(timeout: .seconds(2)) { await MainActor.run { !controller.isIdleTimerActiveForTesting } }
        #expect(!controller.needsIdleTimer)

        // Journal lock revision arms the idle timer when a session is open (fail-closed on nil revision).
        #expect(!WebTileWindowController.needsIdleTimer(lock: lock, hasSession: false, lockRevision: nil))
        #expect(!WebTileWindowController.needsIdleTimer(lock: lock, hasSession: true, lockRevision: "off"))
        #expect(WebTileWindowController.needsIdleTimer(lock: lock, hasSession: true, lockRevision: nil))
        #expect(WebTileWindowController.needsIdleTimer(lock: lock, hasSession: true, lockRevision: "rev-1"))

        // Unsupported device lock (even when enabled == true) does not arm the idle timer.
        let unsupported = DashboardDeviceLock(
            enabled: true,
            save: { _ in },
            capability: { (false, false) },
            verify: { _, _ in true }
        )
        unsupported.refresh()
        let unsupportedController = WebTileWindowController(lock: unsupported)
        defer { unsupportedController.dismiss() }
        unsupportedController.show(notice: "waiting", tileId: "tile-2", title: "Tile")
        #expect(!unsupportedController.needsIdleTimer)
        #expect(!unsupportedController.isIdleTimerActiveForTesting)
    }
}
