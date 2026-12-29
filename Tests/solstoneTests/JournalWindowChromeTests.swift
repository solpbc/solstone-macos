// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import Testing
import WebKit
@testable import solstone

/// What the journal window and its page say to each other. The page here is made up.
@Suite("Journal window without a bar", .serialized)
@MainActor
struct JournalWindowChromeTests {
    private let base = URL(string: "http://127.0.0.1:52124/")!
    private let top = JournalImportSender(isMainFrame: true, scheme: "http", host: "127.0.0.1", port: 52124, isThisWebView: true)

    @MainActor private final class Finish: NSObject, WKNavigationDelegate {
        var done = 0
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done += 1 }
    }

    private struct Page {
        let keeper: JournalPageKeeper
        let host: JournalImportHost
        let web: WKWebView
        let finish: Finish
        let lock: DashboardDeviceLock
    }

    private func page() async throws -> Page {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let contract = try #require(JournalImportContract(
            data: Data(contentsOf: root.appendingPathComponent("Sources/solstone/Resources/import-host-contract.json"))))
        let base = self.base
        let session = JournalWindowSession(resolveHomeBase: { .url(base.absoluteString) })
        await session.open(destination: .root)
        let coordinator = JournalWebView.Coordinator(session: session, openExternalURL: { _ in true }, importContract: contract)
        let host = try #require(coordinator.importHost)
        let lock = DashboardDeviceLock(enabled: false, save: { _ in }, capability: { (true, false) }, verify: { _, _ in true })
        host.dashboardLock = lock
        host.windowRoom = { JournalWindowRoom(strip: 1, start: 2, end: 3) }
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.addScriptMessageHandler(host, contentWorld: .page, name: JournalImportHost.handlerName)
        host.install(on: configuration.userContentController, for: base)
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 320, height: 240), configuration: configuration)
        let finish = Finish()
        web.navigationDelegate = finish
        host.webView = web
        let keeper = JournalPageKeeper()
        keeper.mount(web, coordinator: coordinator, session: session, store: nil, revision: "r", valid: { true }, live: { true })
        host.onMenu = { keeper.took(menu: $0) }
        host.continuity.show(as: .visible)
        let page = Page(keeper: keeper, host: host, web: web, finish: finish, lock: lock)
        try await load(page)
        return page
    }

    private func load(_ page: Page) async throws {
        let before = page.finish.done
        page.web.loadHTMLString("""
            <!doctype html><script>
            window.first = window.solstoneJournalHost.window; window.heard = [];
            addEventListener('solstone-journal-window', e => heard.push([e.detail, window.solstoneJournalHost.window.strip]));
            </script><p tabindex=0>text</p><input>
            """, baseURL: base)
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while page.finish.done == before, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(page.finish.done > before)
    }

    private func read(_ page: Page, _ script: String) async throws -> String? {
        try await page.web.callAsyncJavaScript("return JSON.stringify(\(script))", contentWorld: .page) as? String
    }

    private func opened(_ page: Page) async throws -> String? {
        try await read(page, "heard.map(([d]) => d.open).filter(Boolean)")
    }

    /// The page's own way to say something. Nil when the app didn't take it.
    private func say(_ page: Page, _ message: [String: Any]) async -> [String: Any]? {
        try? await page.web.callAsyncJavaScript("return await window.solstoneJournalHost.send(message)",
                                                arguments: ["message": message], in: nil, contentWorld: .page) as? [String: Any]
    }

    private func menu(_ labels: [String], version: Int = 1) -> [String: Any] {
        ["type": "window.menu", "id": "window:1", "version": version,
         "items": labels.enumerated().map { ["id": "view\($0.offset)", "label": $0.element] }]
    }

    @Test func thePageHasTheRoomAtItsStartAndBeforeItHearsOfAChange() async throws {
        let page = try await page()
        defer { page.keeper.retire() }
        #expect(try await read(page, "first") == #"{"end":3,"start":2,"strip":1,"version":1}"#)
        #expect(try await read(page, "window.solstoneJournalHost.version") == "2")
        #expect(try await read(page, "['window.menu', 'window.escape'].every(t => window.solstoneJournalHost.types.includes(t))") == "true")

        page.host.windowRoom = { JournalWindowRoom(strip: 4, start: 5, end: 6) }
        page.host.publishRoom()
        // The last number is what the property says while the page hears of the change.
        #expect(try await read(page, "heard.map(([d, now]) => [d.version, d.strip, d.start, d.end, now])") == "[[1,4,5,6,4]]")
        try await load(page)
        #expect(try await read(page, "first.start") == "5")
    }

    @Test func aMenuIsTakenFromAHiddenPageAndOnlyFromTheOneOnScreen() async throws {
        let page = try await page()
        let keeper = page.keeper
        page.host.continuity.show(as: .hidden)
        let reply = await say(page, menu(["today", " your\npeople "]))
        #expect(reply != nil && reply?["type"] as? String != "unsupported")
        #expect(keeper.views(revision: "r").map(\.label) == ["today", "your people"])
        #expect(keeper.views(revision: "another pairing").isEmpty)

        let document = try #require(try await page.web.callAsyncJavaScript(
            "return window.solstoneDashboardDocument", contentWorld: .page) as? String)
        func body(_ document: String) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: menu(["other"]).merging(["document": document]) { $1 }), as: UTF8.self)
        }
        var frame = top
        frame.isMainFrame = false
        var elsewhere = top
        elsewhere.port = 52125
        for sender in [frame, elsewhere] {
            #expect(await page.host.handle(body: try body(document), from: sender) == nil)
        }
        #expect(await page.host.handle(body: try body("one that is gone"), from: top) == nil)
        for bad in [menu((1...10).map(String.init)), menu(["other"], version: 2), menu([" "]), menu([String(repeating: "a", count: 65)]),
                    menu(["a" + String(repeating: "\u{301}", count: 600)]),
                    ["type": "window.menu", "id": "1", "version": 1, "items": [["id": "", "label": "other"]]],
                    ["type": "window.menu", "id": "1", "version": 1, "items": [["id": "a", "label": 4]]]] as [[String: Any]] {
            #expect(await say(page, bad) == nil)
        }
        #expect(keeper.views(revision: "r").count == 2)

        page.host.continuity.show(as: .retired)
        #expect(await say(page, menu(["other"])) == nil)
        keeper.retire()
    }

    @Test func escapeCountsOnlyFromAPageOnScreen() async throws {
        let page = try await page()
        defer { page.keeper.retire() }
        var escapes = 0
        page.host.onEscape = { escapes += 1 }
        let escape: [String: Any] = ["type": "window.escape", "id": "window:1", "version": 1]
        page.host.continuity.show(as: .hidden)
        #expect(await say(page, escape) == nil)
        #expect(escapes == 0)
        page.host.continuity.show(as: .visible)
        let reply = await say(page, escape)
        #expect(reply != nil && reply?["type"] as? String != "unsupported")
        #expect(escapes == 1)
    }

    @Test func theLastNumberWaitsForAPageThatCanTakeIt() async throws {
        let page = try await page()
        let keeper = page.keeper
        defer { keeper.retire() }
        let views = menu(["a", "b", "c"])
        keeper.ask(for: 2)
        keeper.ask(for: 3)
        #expect(try await opened(page) == "[]")
        _ = await say(page, views)
        #expect(try await opened(page) == "[3]")
        keeper.ask(for: 1)
        #expect(try await opened(page) == "[3,1]")
        #expect(try await read(page, "window.solstoneJournalHost.window.start") == "2")

        // Put away, a waiting number is gone, also when the page was still loading.
        page.host.mainFrameCommitted()
        keeper.ask(for: 2)
        keeper.putAway()
        _ = await say(page, views)
        #expect(try await opened(page) == "[3,1]")

        // WebKit put back a page it had kept, which has nothing new to say.
        page.host.mainFrameCommitted()
        keeper.committed(fillsWindow: true)
        page.host.mainFrameCommitted()
        keeper.ask(for: 2)
        #expect(try await opened(page) == "[3,1]")
        keeper.committed(fillsWindow: nil)
        keeper.ask(for: 2)
        #expect(try await opened(page) == "[3,1,2]")

        // An older page takes no number, now or later, and has no menu.
        page.host.mainFrameCommitted()
        keeper.ask(for: 1)
        keeper.committed(fillsWindow: false)
        #expect(keeper.views(revision: "r").isEmpty)
        keeper.ask(for: 1)
        _ = await say(page, views)
        #expect(try await opened(page) == "[3,1,2]")
    }

    @Test func aNumberOutlivesTheMountOfItsPage() async throws {
        let page = try await page()
        let next = JournalPageKeeper()
        next.ask(for: 3)
        let coordinator = try #require(page.keeper.coordinator)
        let session = try #require(page.keeper.session)
        next.mount(page.web, coordinator: coordinator, session: session, store: nil, revision: "r", valid: { true }, live: { true })
        page.host.onMenu = { next.took(menu: $0) }
        _ = await say(page, menu(["a", "b", "c"]))
        #expect(try await opened(page) == "[3]")
        next.retire()
    }

    @Test func noKeyGoesBackWhereNothingIsEdited() async throws {
        let page = try await page()
        defer { page.keeper.retire() }
        let stopped = try await page.web.callAsyncJavaScript("""
            const press = (target, more) => !target.dispatchEvent(new KeyboardEvent('keydown',
                {key: 'ArrowLeft', metaKey: true, bubbles: true, cancelable: true, composed: true, ...more}));
            const add = html => { const box = document.createElement('div'); box.innerHTML = html; document.body.append(box); return box.firstChild; };
            return [
                press(document.body), press(document.body, {key: 'ArrowRight'}), press(document.body, {metaKey: false, ctrlKey: true}),
                press(add('<input type="checkbox">')), press(add('<select></select>')), press(add('<button>b</button>')),
                press(add('<input type="date">')), press(add('<input readonly>')), press(add('<textarea readonly></textarea>')),
                press(add('<input>')), press(add('<input type="search">')), press(add('<textarea></textarea>')),
                press(add('<p contenteditable>t</p>')), press(document.body, {metaKey: false}), press(document.body, {altKey: true}),
            ];
            """, contentWorld: .page) as? [Bool]
        #expect(stopped == Array(repeating: true, count: 9) + Array(repeating: false, count: 6))
    }

    @Test func onlyThePagesOwnWordSaysItKnowsTheWindow() {
        for value in ["text/html; charset=utf-8; solstone-continuity=1; solstone-window=1", "text/html;Solstone-Window=\"1\";solstone-continuity=1"] {
            #expect(JournalWindowWords.areSpoken(inContentType: value))
        }
        for value in [nil, "text/html", "solstone-window=1", "text/html; solstone-window=10", "text/html; x-solstone-window=1"] {
            #expect(!JournalWindowWords.areSpoken(inContentType: value))
        }
    }

    @Test func theKeysHomeAndTheJournalShare() {
        func key(_ characters: String?, _ code: UInt16, _ held: NSEvent.ModifierFlags, _ scene: SolstoneSceneID = .journal) -> JournalWindowKey? {
            .of(characters: characters, keyCode: code, modifiers: held, in: scene)
        }
        #expect(key("3", 20, .command) == .view(3))
        #expect(key("3", 20, .command, .settings) == .view(3))
        #expect(key("3", 85, [.command, .numericPad]) == .view(3))
        // A French digit row.
        #expect(key("&", 18, .command) == .view(1))
        #expect(key("à", 29, .command) == .home)
        // A Russian F.
        #expect(key("а", 3, [.command, .control]) == .fullScreen)
        #expect(key("w", 13, .command) == .menu)
        #expect(key("f", 3, [.command, .control]) == .fullScreen)
        for none in [key("1", 18, []), key("!", 18, [.command, .shift]), key("1", 18, [.command, .option]),
                     key("c", 8, .command), key("w", 13, .command, .settings), key("f", 3, [.command, .control], .settings)] {
            #expect(none == nil)
        }
    }

    @Test func theRightClickMenuHasNoWayBack() {
        let menu = NSMenu()
        for id in ["WKMenuItemIdentifierGoBack", "WKMenuItemIdentifierReload", nil, "WKMenuItemIdentifierCopy", nil, "WKMenuItemIdentifierGoForward"] {
            let item = id == nil ? NSMenuItem.separator() : NSMenuItem(title: "item", action: nil, keyEquivalent: "")
            item.identifier = id.map { NSUserInterfaceItemIdentifier($0) }
            menu.addItem(item)
        }
        JournalWindowChrome.removeNavigation(from: menu)
        #expect(menu.items.map { $0.identifier?.rawValue } == ["WKMenuItemIdentifierCopy"])
    }
}
