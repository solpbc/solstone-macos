// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import Foundation
import Testing
import WebKit
@testable import solstone

// The Mac's ways into a tile: the dashboard bridge, the link, and the lock that closes it.
// Every fixture here is made up.

private let tileA = "tl_0123456789abcdef01234567"

@MainActor
private final class MacTilePinsStub: TilePinsTransport {
    var status = JournalSystemStatus(capabilities: [], sources_rev: nil)
    var statusError: Error?
    var snapshot = TilePinsSnapshot(pins_rev: "rev-1", items: [])
    var pinsError: Error?

    func read(_ route: SharedSourceRoute) async throws -> JournalSystemStatus {
        if let statusError { throw statusError }
        return status
    }

    func tilePins(serverURL: String, ifNoneMatch revision: String?) async throws -> TilePinsFetch {
        if let pinsError { throw pinsError }
        if let revision, revision == snapshot.pins_rev { return .notModified }
        return .snapshot(snapshot)
    }

    func tileBlob(serverURL: String, cid: String, maxBytes: Int) async throws -> Data {
        throw UploadError.serverError(.init(statusCode: 404))
    }

    func setTilePinned(serverURL: String, tileID: String, pinned: Bool) async throws {}
}

@MainActor
private final class MacTileNavDelegate: NSObject, WKNavigationDelegate {
    var onStartProvisional: (() -> Void)?
    var onCommit: (() -> Void)?
    var onFinish: (() -> Void)?
    private(set) var finishCount = 0

    func waitForFinish(after previousCount: Int, timeout: Duration = .seconds(10)) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while finishCount <= previousCount {
            if clock.now >= deadline {
                Issue.record("Timed out waiting for WKWebView navigation finish")
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        onStartProvisional?()
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        onCommit?()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finishCount += 1
        onFinish?()
    }
}

@Suite("Web Tile on the Mac", .serialized)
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

    private func makeWebView(
        host: JournalImportHost,
        baseURL: URL? = nil,
        extraScripts: [WKUserScript] = [],
        delegate: MacTileNavDelegate? = nil
    ) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.userContentController = WKUserContentController()
        config.userContentController.addScriptMessageHandler(host, contentWorld: .page, name: JournalImportHost.handlerName)
        for script in extraScripts {
            config.userContentController.addUserScript(script)
        }
        host.install(on: config.userContentController, for: baseURL ?? self.base)
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 320, height: 240), configuration: config)
        webView.navigationDelegate = delegate
        host.webView = webView
        return webView
    }

    private func loadHTML(_ html: String, baseURL: URL, in webView: WKWebView, delegate: MacTileNavDelegate) async throws {
        let before = delegate.finishCount
        webView.loadHTMLString(html, baseURL: baseURL)
        try await delegate.waitForFinish(after: before)
    }

    @Test func theDashboardHearsOfTileOpenOnlyWhileTheJournalHasTiles() async throws {
        let host = try host()
        var available = false
        host.tilesAvailable = { available }
        var opened: [String] = []
        host.openTile = { tileId in
            opened.append(tileId)
            return .opened
        }
        // Only the journal's real-lock event closes a tile; its every-cover event doesn't.
        let scriptSource = try #require(host.userScript(for: base)).source
        #expect(scriptSource.contains("'sol-dashboard-lock-engaged'"))
        #expect(!scriptSource.contains("sol-dashboard-locked"))

        let delegate = MacTileNavDelegate()
        let webView = makeWebView(host: host, delegate: delegate)
        defer {
            webView.configuration.userContentController.removeAllScriptMessageHandlers()
            host.tearDown()
        }
        try await loadHTML("<!doctype html><title>tiles</title>", baseURL: base, in: webView, delegate: delegate)

        let offTypes = try await webView.evaluateJavaScript("window.solstoneJournalHost.types") as? [String] ?? []
        #expect(!offTypes.contains("tile.open"))
        let darkReply = try await webView.callAsyncJavaScript(
            "return JSON.stringify(await window.solstoneJournalHost.send({type:'tile.open', id:'m-0', tileId:'\(tileA)'}))",
            contentWorld: .page
        ) as? String
        #expect(darkReply == #"{"type":"unsupported","id":"m-0"}"#)
        #expect(opened.isEmpty)

        // Flip ON without reload: live types exposes tile.open and routes send().
        available = true
        host.syncTilesAvailability()
        let onTypes = try await webView.evaluateJavaScript("window.solstoneJournalHost.types") as? [String] ?? []
        #expect(onTypes.contains("tile.open"))
        let openReply = try await webView.callAsyncJavaScript(
            "return JSON.stringify(await window.solstoneJournalHost.send({type:'tile.open', id:'m-1', tileId:'\(tileA)'}))",
            contentWorld: .page
        ) as? String
        #expect(openReply == #"{"id":"m-1","status":"opened","type":"tile.result"}"#)
        #expect(opened == [tileA])

        // Flip OFF without reload: tile.open disappears and send() returns unsupported.
        available = false
        host.syncTilesAvailability()
        let backOffTypes = try await webView.evaluateJavaScript("window.solstoneJournalHost.types") as? [String] ?? []
        #expect(!backOffTypes.contains("tile.open"))
        let backOffReply = try await webView.callAsyncJavaScript(
            "return JSON.stringify(await window.solstoneJournalHost.send({type:'tile.open', id:'m-2', tileId:'\(tileA)'}))",
            contentWorld: .page
        ) as? String
        #expect(backOffReply == #"{"type":"unsupported","id":"m-2"}"#)
        #expect(opened == [tileA])
    }

    @Test func liveTilesStateTransitionsThroughRealTilePinsAndOpener() async throws {
        let stub = MacTilePinsStub()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mac-live-tiles-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let pins = TilePins(transport: stub, statusRead: { try await stub.read($0) }, directory: dir)
        let route = SharedSourceRoute(identity: "pair-live", port: 52123, incarnation: 1)

        let appState = AppState.forSnapshot()
        appState.tilePins = pins
        let opener = WebTileOpener.shared
        let previousAppState = opener.appState
        opener.appState = appState
        defer { opener.appState = previousAppState }

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let contractData = try Data(contentsOf: root.appendingPathComponent("Sources/solstone/Resources/import-host-contract.json"))
        let tilesData = try Data(contentsOf: root.appendingPathComponent("Sources/solstone/Resources/tile-host-contract.json"))
        var currentBase: URL? = base
        let host = JournalImportHost(
            contract: try #require(JournalImportContract(data: contractData)),
            intake: { nil },
            liveBaseURL: { currentBase },
            presentPicker: { _, _ in nil }
        )
        host.tileContract = try #require(JournalTileContract(data: tilesData))
        host.tilesAvailable = { opener.tilesAvailable }
        host.openTile = { tileId in
            let state = await opener.tilesState(entry: .dashboard)
            switch state {
            case .on: return .opened
            case .offline: return .unavailable(reason: "journal_offline")
            case .refused: return .unavailable(reason: "not_available")
            case .off: return .unsupported(reason: "not_available")
            }
        }

        // Start OFF.
        pins.update(identity: route.identity, route: route)
        await pins.waitForPendingWork()
        #expect(pins.availability == .off)
        #expect(!opener.tilesAvailable)

        let sibling = WKUserScript(
            source: "window.__macSiblingRan = (window.__macSiblingRan || 0) + 1;",
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true,
            in: .page
        )
        let delegate = MacTileNavDelegate()
        delegate.onCommit = { host.syncTilesAvailability() }
        delegate.onFinish = { host.syncTilesAvailability() }
        let webView = makeWebView(host: host, extraScripts: [sibling], delegate: delegate)
        let controller = webView.configuration.userContentController
        defer {
            controller.removeAllScriptMessageHandlers()
            host.tearDown()
        }
        let expectedScriptCount = controller.userScripts.count
        #expect(expectedScriptCount == 2)
        try await loadHTML(#"<!doctype html><iframe srcdoc="<p>child</p>"></iframe>"#, baseURL: base, in: webView, delegate: delegate)

        let initialTypes = try await webView.evaluateJavaScript("window.solstoneJournalHost.types") as? [String] ?? []
        #expect(!initialTypes.contains("tile.open"))

        // .off -> .on via real TilePins.refresh().
        stub.status = JournalSystemStatus(capabilities: ["tiles"], sources_rev: nil, tilesPinsRev: .value("rev-1"))
        pins.refresh()
        await pins.waitForPendingWork()
        #expect(opener.tilesAvailable)
        host.syncTilesAvailability()
        #expect(controller.userScripts.count == expectedScriptCount)
        let onTypes = try await webView.evaluateJavaScript("window.solstoneJournalHost.types") as? [String] ?? []
        #expect(onTypes.contains("tile.open"))
        // Same-origin iframe must never receive window.solstoneJournalHost even while tiles are ON.
        let iframeHostType = try await webView.evaluateJavaScript(
            "typeof document.querySelector('iframe').contentWindow.solstoneJournalHost"
        ) as? String
        #expect(iframeHostType == "undefined")

        // .on -> .unknown (offline): keeps tile.open and reaches journal_offline via real WebTileOpener.tilesState.
        stub.statusError = URLError(.cannotConnectToHost)
        pins.refresh()
        await pins.waitForPendingWork()
        #expect(pins.availability == .unknown)
        #expect(opener.tilesAvailable)
        let offlineReply = try await webView.callAsyncJavaScript(
            "return JSON.stringify(await window.solstoneJournalHost.send({type:'tile.open', id:'r-off', tileId:'\(tileA)'}))",
            contentWorld: .page
        ) as? String
        #expect(offlineReply == #"{"id":"r-off","reason":"journal_offline","status":"unavailable","type":"tile.result"}"#)

        // Immediate recovery from .unknown -> .on through tilesState().
        stub.statusError = nil
        let recoveredReply = try await webView.callAsyncJavaScript(
            "return JSON.stringify(await window.solstoneJournalHost.send({type:'tile.open', id:'r-on', tileId:'\(tileA)'}))",
            contentWorld: .page
        ) as? String
        #expect(recoveredReply == #"{"id":"r-on","status":"opened","type":"tile.result"}"#)

        // HTTP 403 on /pins -> .unavailable: still routes to refused/not_available (not unsupported).
        stub.status = JournalSystemStatus(capabilities: ["tiles"], sources_rev: nil, tilesPinsRev: .value("rev-2"))
        stub.pinsError = UploadError.serverError(.init(statusCode: 403))
        pins.refresh()
        await pins.waitForPendingWork()
        #expect(pins.availability == .unavailable)
        #expect(opener.tilesAvailable)
        let refusedReply = try await webView.callAsyncJavaScript(
            "return JSON.stringify(await window.solstoneJournalHost.send({type:'tile.open', id:'r-403', tileId:'\(tileA)'}))",
            contentWorld: .page
        ) as? String
        #expect(refusedReply == #"{"id":"r-403","reason":"not_available","status":"unavailable","type":"tile.result"}"#)

        // Reload preserves sibling script with constant userScripts.count.
        try await loadHTML("<!doctype html><title>reloaded</title>", baseURL: base, in: webView, delegate: delegate)
        #expect(controller.userScripts.count == expectedScriptCount)
        let siblingRan = try await webView.evaluateJavaScript("window.__macSiblingRan") as? Int
        #expect(siblingRan == 1)

        // Flip back to .off: drops tile.open without reload.
        stub.pinsError = nil
        stub.status = JournalSystemStatus(capabilities: [], sources_rev: nil)
        pins.refresh()
        await pins.waitForPendingWork()
        #expect(!opener.tilesAvailable)
        host.syncTilesAvailability()
        let droppedTypes = try await webView.evaluateJavaScript("window.solstoneJournalHost.types") as? [String] ?? []
        #expect(!droppedTypes.contains("tile.open"))

        // Provisional-load race: flip ON synchronously inside didStartProvisionalNavigation so
        // didCommit/didFinish deterministically delivers tile.open even though the document started OFF.
        var provisionalFired = false
        delegate.onStartProvisional = {
            provisionalFired = true
            pins.ingest(
                JournalSystemStatus(capabilities: ["tiles"], sources_rev: nil, tilesPinsRev: .value("rev-3")),
                route: route
            )
        }
        try await loadHTML("<!doctype html><title>provisional</title>", baseURL: base, in: webView, delegate: delegate)
        delegate.onStartProvisional = nil
        #expect(provisionalFired)
        let provisionalTypes = try await webView.evaluateJavaScript("window.solstoneJournalHost.types") as? [String] ?? []
        #expect(provisionalTypes.contains("tile.open"))

        // Nil liveBaseURL makes syncTilesAvailability() a safe no-op.
        currentBase = nil
        stub.status = JournalSystemStatus(capabilities: [], sources_rev: nil)
        await pins.checkNow()
        host.syncTilesAvailability()
        let unchangedOnNil = try await webView.evaluateJavaScript("window.solstoneJournalHost.types") as? [String] ?? []
        #expect(unchangedOnNil.contains("tile.open"))

        // Mismatched non-nil liveBaseURL must also not mutate webView (location.origin !== origin guard).
        let foreignOrigin = URL(string: "http://127.0.0.1:59999/")!
        currentBase = foreignOrigin
        host.syncTilesAvailability()
        let unchangedOnMismatch = try await webView.evaluateJavaScript("window.solstoneJournalHost.types") as? [String] ?? []
        #expect(unchangedOnMismatch.contains("tile.open"))

        // Foreign origin (top frame and iframe) never receive window.solstoneJournalHost even after sync.
        currentBase = base
        let foreignDelegate = MacTileNavDelegate()
        let foreignView = makeWebView(host: host, baseURL: base, delegate: foreignDelegate)
        try await loadHTML(
            #"<!doctype html><iframe srcdoc="<p>child</p>"></iframe>"#,
            baseURL: foreignOrigin,
            in: foreignView,
            delegate: foreignDelegate
        )
        host.syncTilesAvailability()
        let foreignHost = try await foreignView.evaluateJavaScript("typeof window.solstoneJournalHost") as? String
        #expect(foreignHost == "undefined")
        let foreignIframeHost = try await foreignView.evaluateJavaScript(
            "typeof document.querySelector('iframe').contentWindow.solstoneJournalHost"
        ) as? String
        #expect(foreignIframeHost == "undefined")
        foreignView.configuration.userContentController.removeAllScriptMessageHandlers()
    }

    @Test func spaTilesRouteVisitTriggersRecheckOnlyWhenNeeded() async throws {
        let session = JournalWindowSession(resolveHomeBase: { .url("http://127.0.0.1:52123") })
        let coordinator = JournalWebView.Coordinator(session: session, openExternalURL: { _ in true })
        var visits = 0
        coordinator.needsTilesRecheck = true
        coordinator.onTilesRouteVisit = { visits += 1 }

        let delegate = MacTileNavDelegate()
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
        webView.navigationDelegate = delegate
        coordinator.observeURL(of: webView)
        defer { coordinator.tearDown() }

        try await loadHTML("<!doctype html><title>spa</title>", baseURL: base, in: webView, delegate: delegate)
        #expect(visits == 0)

        // Visiting /app/more/ does not trigger.
        _ = try await webView.evaluateJavaScript("history.pushState(null, '', '/app/more/'); true;")
        try await Task.sleep(for: .milliseconds(100))
        #expect(visits == 0)

        // Visiting /app/tiles/ while needsTilesRecheck == true triggers immediately via KVO.
        _ = try await webView.evaluateJavaScript("history.pushState(null, '', '/app/tiles/'); true;")
        try await waitUntil(timeout: .seconds(2)) { await MainActor.run { visits == 1 } }
        #expect(visits == 1)

        // Once tiles are already on (needsTilesRecheck == false), visiting /app/tiles/ does not re-trigger.
        coordinator.needsTilesRecheck = false
        _ = try await webView.evaluateJavaScript("history.pushState(null, '', '/app/more/'); true;")
        try await Task.sleep(for: .milliseconds(50))
        _ = try await webView.evaluateJavaScript("history.pushState(null, '', '/app/tiles/'); true;")
        try await Task.sleep(for: .milliseconds(100))
        #expect(visits == 1)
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
