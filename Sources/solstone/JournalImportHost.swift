// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import os
import UniformTypeIdentifiers
import WebKit

private let importHostLog = Logger(subsystem: "app.solstone.observer", category: "import")

/// The journal page's import handoff contract, version 2, read from the copy packaged with the
/// app. The page checks the version and the request type the host advertises; every name the
/// script and the reply use comes from here.
struct JournalImportContract: Equatable, Sendable {
    let version: Int
    let capability: String
    let pick: String
    let reply: String
    let status: String
    let event: String
    let drop: String
    let unsupported: String
    let contextMaxBytes: Int
    /// The packaged bytes, handed to the page script as they are.
    let json: String

    static let supportedVersion = 2

    init?(data: Data?) {
        guard let data, let json = String(data: data, encoding: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let version = object["version"] as? Int, version == Self.supportedVersion,
              let capability = object["capability"] as? String, !capability.isEmpty,
              let pick = object["pick"] as? String, !pick.isEmpty,
              let reply = object["reply"] as? String, !reply.isEmpty,
              let status = object["status"] as? String, !status.isEmpty,
              let event = object["event"] as? String, !event.isEmpty,
              let drop = object["drop"] as? String, !drop.isEmpty,
              let unsupported = object["unsupported"] as? String, !unsupported.isEmpty,
              let contextMaxBytes = object["contextMaxBytes"] as? Int, contextMaxBytes > 0
        else { return nil }
        self.version = version
        self.capability = capability
        self.pick = pick
        self.reply = reply
        self.status = status
        self.event = event
        self.drop = drop
        self.unsupported = unsupported
        self.contextMaxBytes = contextMaxBytes
        self.json = json.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func packaged(appBundle: Bundle = .main) -> JournalImportContract? {
        JournalImportContract(data: JournalWebHostContract.packagedBytes(appBundle: appBundle, resource: "import-host-contract"))
    }
}

/// The dashboard's tile `open`: its message tokens, from the journal's packaged contract.
struct JournalTileContract: Equatable, Sendable {
    let open: String
    let result: String

    init?(data: Data?) {
        guard let data,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              object["version"] as? Int == 2,
              let open = object["open"] as? String, !open.isEmpty,
              let result = object["result"] as? String, !result.isEmpty
        else { return nil }
        self.open = open
        self.result = result
    }

    static func packaged(appBundle: Bundle = .main) -> JournalTileContract? {
        JournalTileContract(data: JournalWebHostContract.packagedBytes(appBundle: appBundle, resource: "tile-host-contract"))
    }
}

/// Where the handoff puts what it holds: the app's own import store and upload queue, the one
/// the import page's own picker and drops use.
@MainActor
protocol JournalImportIntake: AnyObject {
    func addHandedOver(_ urls: [URL], handoff: ImportHandoff) async -> ImportAddResult
    func handoffStatus(_ id: String) async -> ImportHandoffStatus
}

extension ImportSource: JournalImportIntake {}

/// What the page asked the picker for.
struct JournalImportPickerRequest: Equatable, Sendable {
    var types: [UTType]
    var multiple: Bool
}

/// The journal window's import host. It advertises the capability to the top journal document
/// only, on the paired journal's live origin, takes the page's requests over a reply handler,
/// lets the owner pick or drop files, and puts them in the app's import queue before answering
/// `queued`. The page never sees a path, file bytes or the pairing credential: it gets queue item
/// ids, display names and status.
@MainActor
final class JournalImportHost: NSObject, WKScriptMessageHandlerWithReply {
    static let handlerName = "journalImport"
    static let dropLifetime: TimeInterval = 60
    private static let maxIDLength = 128
    private static let maxAcceptEntries = 64

    let contract: JournalImportContract
    let authHost: JournalAuthHost?
    let exportHost: JournalExportHost?
    private let intake: @MainActor () -> (any JournalImportIntake)?
    private let liveBaseURL: @MainActor () -> URL?
    private let presentPicker: @MainActor (JournalImportPickerRequest, NSWindow?) async -> [URL]?
    private let clock: () -> Date
    weak var webView: WKWebView? {
        didSet {
            if webView != nil {
                attachExportEmitter()
            } else {
                exportHost?.presentationWindow = nil
                exportHost?.detachEventEmitter()
            }
        }
    }
    weak var dashboardLock: DashboardDeviceLock?
    var openDashboardSettings: (() -> Void)?
    /// The dashboard's tile `open`, offered only while the paired journal says it has tiles.
    var tileContract: JournalTileContract? = .packaged()
    var tilesAvailable: @MainActor () -> Bool = { WebTileOpener.shared.tilesAvailable }
    var openTile: @MainActor (String) async -> WebTileOpenResult = { tileId in
        await WebTileOpener.shared.open(tileId: tileId, title: "", entry: .dashboard)
    }
    var tileCovered: @MainActor () -> Void = { WebTileOpener.shared.dashboardCovered() }
    private let tileAvailabilityEventName = "solstone-tile-availability-\(UUID().uuidString.lowercased())"
    private weak var installedController: WKUserContentController?
    private var installedUserScript: WKUserScript?
    private var installedBaseURL: URL?
    private var installedTileScriptState: (on: Bool, typesLiteral: String)?
    private(set) var dashboardDocument: String?
    let continuity = JournalContinuity()
    var returnCovered = false
    /// The room the window's own buttons take, and what the page says back about the window.
    var windowRoom: @MainActor () -> JournalWindowRoom = { .window() }
    var onMenu: @MainActor ([JournalMenuView]) -> Void = { _ in }
    var onEscape: @MainActor () -> Void = {}
    /// The top document has sent its menu, so it can take a view's number.
    private(set) var pageTakesViews = false
    private var commits = 0

    /// Tells the page on screen, and any document loaded later, how much room the buttons take.
    func publishRoom() {
        guard let base = liveBaseURL() else { return }
        if let controller = installedController { install(on: controller, for: base) }
        tellPage(windowRoom().message)
    }

    /// WebKit put back a document it had kept. That one doesn't send its menu again, and still has
    /// the room of the time it left.
    func documentReturned(knowsWindow: Bool) {
        pageTakesViews = knowsWindow
        publishRoom()
    }

    func openView(_ number: Int) {
        tellPage(["version": JournalWindowWords.version, "open": number])
    }

    private func tellPage(_ detail: [String: Any]) {
        guard let webView, let base = liveBaseURL(), let origin = Self.documentOrigin(of: base) else { return }
        webView.callAsyncJavaScript("""
            if (location.origin !== origin || window.top !== window) return;
            window.dispatchEvent(new CustomEvent(eventName, {detail}));
            """, arguments: ["origin": origin, "eventName": JournalWindowWords.event, "detail": detail],
            in: nil, in: .page) { _ in }
    }

    func publishContinuity() {
        guard let base = liveBaseURL(), let origin = Self.documentOrigin(of: base) else { return }
        if let controller = installedController { install(on: controller, for: base) }
        guard let document = continuity.documentID else { return }
        webView?.callAsyncJavaScript("""
            if (location.origin !== origin || window.top !== window || window.solstoneDashboardDocument !== doc) return;
            window.dispatchEvent(new CustomEvent(eventName, {detail: state}));
            """, arguments: ["origin": origin, "doc": document, "eventName": JournalContinuity.event,
                             "state": continuity.state], in: nil, in: .page) { _ in }
    }
    private var documentGeneration = 0
    private var policySequence = 0
    private var pinEnabled = false
    private var stateSerial = 0
    private var lastDashboardActivity: Date?
    private var pendingScreenLock = false
    private var picking = false
    private var drops: [String: (urls: [URL], expires: Date)] = [:]
    /// The current top document said its page takes the handoff, so drops are this host's.
    private(set) var pageAcceptsHandoff = false

    init(
        contract: JournalImportContract,
        authHost: JournalAuthHost? = JournalAuthContract.packaged().map { JournalAuthHost(contract: $0) },
        exportHost: JournalExportHost? = nil,
        intake: @escaping @MainActor () -> (any JournalImportIntake)?,
        liveBaseURL: @escaping @MainActor () -> URL?,
        presentPicker: @escaping @MainActor (JournalImportPickerRequest, NSWindow?) async -> [URL]? = JournalImportPicker.present,
        clock: @escaping () -> Date = Date.init
    ) {
        self.contract = contract
        self.authHost = authHost
        self.exportHost = exportHost
        self.intake = intake
        self.liveBaseURL = liveBaseURL
        self.presentPicker = presentPicker
        self.clock = clock
        super.init()
    }

    func ensureExportEmitterAttached() {
        guard let exportHost, !exportHost.hasEventEmitter, webView != nil else { return }
        attachExportEmitter()
    }

    private func attachExportEmitter() {
        guard let exportHost, let webView else { return }
        exportHost.presentationWindow = webView.window
        exportHost.attachEventEmitter { [weak self] detail in
            guard let self, let webView = self.webView else { return }
            self.exportHost?.presentationWindow = webView.window
            self.announceExportStatus(eventName: exportHost.contract.event, detail: detail, in: webView)
        }
    }

    private func announceExportStatus(eventName: String, detail: [String: Any], in webView: WKWebView) {
        guard let payload = try? String(
            data: JSONSerialization.data(withJSONObject: [eventName, detail], options: [.withoutEscapingSlashes]),
            encoding: .utf8
        ) else { return }
        let js = "(([name, detail]) => window.dispatchEvent(new CustomEvent(name, {detail})))(\(payload));"
        webView.evaluateJavaScript(js, in: nil, in: .page) { _ in }
    }

    // MARK: - what the page gets

    /// The page origin as a document reports it in `location.origin`.
    static func documentOrigin(of url: URL) -> String? {
        guard let origin = JournalWindowOrigin(url: url) else { return nil }
        let defaultPort = origin.scheme == "https" ? 443 : 80
        let host = origin.host.contains(":") ? "[\(origin.host)]" : origin.host
        return origin.port == defaultPort ? "\(origin.scheme)://\(host)" : "\(origin.scheme)://\(host):\(origin.port)"
    }

    private var packagedTileTypesLiteral: String {
        guard let tiles = tileContract,
              let data = try? JSONSerialization.data(withJSONObject: [tiles.open]),
              let text = String(data: data, encoding: .utf8)
        else { return "[]" }
        return text
    }

    /// The script that advertises the capability. It runs in the top document only, at document
    /// start, and does nothing unless that document is on `baseURL`'s origin.
    func userScript(for baseURL: URL) -> WKUserScript? {
        guard let origin = Self.documentOrigin(of: baseURL),
              let originLiteral = try? String(data: JSONSerialization.data(withJSONObject: [origin], options: [.withoutEscapingSlashes]), encoding: .utf8),
              let handlerLiteral = try? String(data: JSONSerialization.data(withJSONObject: [Self.handlerName]), encoding: .utf8),
              let tileEventLiteral = try? String(data: JSONSerialization.data(withJSONObject: [tileAvailabilityEventName]), encoding: .utf8)
        else { return nil }
        let authLiteral = authHost?.contract.json ?? "null"
        let exportLiteral = exportHost?.contract.json ?? "null"
        let initial = dashboardLock == nil ? "null" : Self.encode(continuity.state)
        let dashboard = dashboardLock != nil ? "true" : "false"
        let tileTypesLiteral = packagedTileTypesLiteral
        let initialTilesOn = tileContract != nil && tilesAvailable() ? "true" : "false"
        let room = Self.encode(windowRoom().message)
        // Array literals keep each value a valid JS expression; the script takes element 0.
        let source = "(\(Self.scriptBody))(\(contract.json), \(originLiteral)[0], \(handlerLiteral)[0], \(authLiteral), \(exportLiteral), \(dashboard), \(tileTypesLiteral), \(initialTilesOn), \(tileEventLiteral)[0], \(initial), \(room));"
        return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page)
    }

    /// Puts the capability script for the origin the window is about to load in place of any
    /// earlier host script, preserving sibling scripts installed on the same controller.
    func install(on controller: WKUserContentController, for baseURL: URL) {
        let preserved = controller.userScripts.filter { $0 !== installedUserScript }
        controller.removeAllUserScripts()
        for script in preserved {
            controller.addUserScript(script)
        }
        installedController = controller
        installedBaseURL = baseURL
        let currentOn = tileContract != nil && tilesAvailable()
        let currentTypesLiteral = packagedTileTypesLiteral
        if let script = userScript(for: baseURL) {
            installedUserScript = script
            installedTileScriptState = (on: currentOn, typesLiteral: currentTypesLiteral)
            controller.addUserScript(script)
        } else {
            installedUserScript = nil
            installedTileScriptState = nil
        }
    }

    /// Updates both the installed user script (for reloads) and the live top document so
    /// `window.solstoneJournalHost.types` follows current tile availability without reloading.
    func syncTilesAvailability() {
        guard let base = liveBaseURL(), let origin = Self.documentOrigin(of: base) else { return }
        let currentOn = tileContract != nil && tilesAvailable()
        let currentTypesLiteral = packagedTileTypesLiteral
        if let controller = installedController,
           installedUserScript == nil
            || installedBaseURL != base
            || installedTileScriptState?.on != currentOn
            || installedTileScriptState?.typesLiteral != currentTypesLiteral
        {
            install(on: controller, for: base)
        }
        guard let webView else { return }
        webView.callAsyncJavaScript(
            """
            if (window !== window.top || location.origin !== origin) return;
            window.dispatchEvent(new CustomEvent(eventName, {detail: {on}}));
            """,
            arguments: ["origin": origin, "eventName": tileAvailabilityEventName, "on": currentOn],
            in: nil,
            in: .page
        ) { _ in }
    }

    // A provisional navigation may be cancelled or turn into a download.
    // Invalidate outstanding probes but keep the mounted document's policy.
    func provisionalNavigationStarted() {
        documentGeneration += 1
    }

    /// A new top document: whatever the last one said about drops or auth sessions no longer holds.
    /// Export transfers live in the app-scoped transfer manager and survive page navigation.
    func dashboardNavigationStarted() {
        continuity.documentEnded()
        documentGeneration += 1
        dashboardDocument = nil
        pinEnabled = false
        dashboardLock?.resetDocument()
    }

    func mainFrameCommitted() {
        dashboardNavigationStarted()
        pageAcceptsHandoff = false
        pageTakesViews = false
        commits += 1
        authHost?.tearDown()
    }

    func handleProcessTerminated() {
        dashboardNavigationStarted()
        drops.removeAll()
        pageAcceptsHandoff = false
        pageTakesViews = false
        commits += 1
        authHost?.tearDown()
        exportHost?.detachEventEmitter()
    }

    func tearDown() {
        handleProcessTerminated()
        installedController = nil
        installedUserScript = nil
        installedBaseURL = nil
        installedTileScriptState = nil
        webView = nil
    }

    // MARK: - drops

    /// Holds dropped files under a short-lived token the page can hand back with its request.
    func holdDrop(_ urls: [URL]) -> String? {
        pruneDrops()
        guard !urls.isEmpty else { return nil }
        let token = UUID().uuidString.lowercased()
        drops[token] = (urls, clock().addingTimeInterval(Self.dropLifetime))
        return token
    }

    /// Tells the page files were dropped. The card on screen takes them with its own choices; a
    /// drop anywhere else is a quick import.
    func announceDrop(token: String, in webView: WKWebView) {
        guard let eventLiteral = try? String(data: JSONSerialization.data(withJSONObject: [contract.drop, token]), encoding: .utf8) else { return }
        let js = "(([name, token]) => window.dispatchEvent(new CustomEvent(name, {detail: {token}, cancelable: true})))(\(eventLiteral));"
        webView.evaluateJavaScript(js, in: nil, in: .page) { _ in }
    }

    private func pruneDrops() {
        let now = clock()
        drops = drops.filter { $0.value.expires > now }
    }

    private func takeDrop(_ token: String) -> [URL]? {
        pruneDrops()
        return drops.removeValue(forKey: token)?.urls
    }

    // MARK: - requests

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage,
        replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void
    ) {
        let sender = JournalImportSender(
            isMainFrame: message.frameInfo.isMainFrame,
            scheme: message.frameInfo.securityOrigin.protocol,
            host: message.frameInfo.securityOrigin.host,
            port: message.frameInfo.securityOrigin.port,
            isThisWebView: message.webView === webView
        )
        let body = message.body as? String
        Task { @MainActor in
            if let reply = await self.handle(body: body, from: sender) {
                replyHandler(reply, nil)
            } else {
                replyHandler(nil, "refused")
            }
        }
    }

    /// Answers one request from the page, or nil when it didn't come from the top journal
    /// document on the live origin.
    func handle(body: String?, from sender: JournalImportSender) async -> String? {
        guard sender.isMainFrame, sender.isThisWebView,
              let base = liveBaseURL(), let live = JournalWindowOrigin(url: base),
              sender.matches(live)
        else {
            importHostLog.notice("import-host: refused a message from outside the top journal document")
            return nil
        }
        guard let body, let data = body.data(using: .utf8),
              let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = message["type"] as? String
        else { return nil }
        if JournalContinuity.types.contains(type) {
            guard dashboardLock != nil, let webView, let origin = Self.documentOrigin(of: base),
                  let document = message["document"] as? String, document.utf8.count == 32 else { return nil }
            let generation = documentGeneration
            let matches = try? await webView.callAsyncJavaScript(
                "return window.top === window && window.solstoneDashboardDocument === doc && location.origin === origin",
                arguments: ["doc": document, "origin": origin], in: nil, contentWorld: .page
            )
            guard matches as? Bool == true, generation == documentGeneration, self.webView === webView,
                  liveBaseURL() == base, let reply = await continuity.receive(message, from: document),
                  generation == documentGeneration, self.webView === webView, liveBaseURL() == base
            else { return nil }
            return Self.encode(reply)
        }
        if JournalWindowWords.types.contains(type) {
            return await hear(message, type: type, base: base).map(Self.encode)
        }
        guard continuity.visibility != .retired,
              continuity.visibility != .hidden || type == "dashboardLock.policy" || type == "dashboardLock.lock"
        else { return nil }
        switch type {
        case "dashboardLock.policy", "dashboardLock.lock", "dashboardLock.openSettings":
            guard let lock = dashboardLock,
                  message["version"] as? Int == 1,
                  let id = message["id"] as? String, !id.isEmpty,
                  let document = message["document"] as? String, document.utf8.count == 32
            else { return nil }
            if type == "dashboardLock.policy" {
                guard let pin = message["pinEnabled"] as? Bool, let seconds = message["timeoutSeconds"] as? Int,
                      [0, 60, 300, 900].contains(seconds), pin || seconds == 300 else { return nil }
                // A same-origin page can navigate while its message is queued. Check the
                // document identity inside WebKit before changing native policy.
                guard let webView else { return nil }
                let generation = documentGeneration
                policySequence += 1
                let sequence = policySequence
                let matches = try? await webView.callAsyncJavaScript(
                    "return window.solstoneDashboardDocument === doc && location.origin === origin",
                    arguments: ["doc": document, "origin": Self.documentOrigin(of: base) ?? ""], in: nil, contentWorld: .page
                )
                guard matches as? Bool == true, generation == documentGeneration, sequence == policySequence else { return nil }
                dashboardDocument = document
                pinEnabled = pin
                lock.policy(pinEnabled: pin, seconds: seconds)
                publishDashboardState()
            } else {
                guard document == dashboardDocument else { return nil }
                if type == "dashboardLock.lock" { lock.lock() }
                else { openDashboardSettings?() }
            }
            return Self.encode([:])
        case "tile.covered":
            // The dashboard covered itself (its PIN lock, on its own timer): an open tile goes too.
            // Anything that sends it can only close a tile, so it carries nothing to check.
            if tileContract != nil { tileCovered() }
            return Self.encode([:])
        case "host.ready":
            pageAcceptsHandoff = true
            return Self.encode([:])
        case "host.status":
            guard let item = message["item"] as? String, item.count <= Self.maxIDLength, let intake = intake() else {
                return Self.encode(["state": "gone"])
            }
            return Self.encode(Self.statusFields(await intake.handoffStatus(item)))
        case contract.pick:
            return Self.encode(await pick(message))
        default:
            if let tiles = tileContract, type == tiles.open {
                return Self.encode(await openTile(message))
            }
            if let authHost, authHost.handles(type: type) {
                return Self.encode(await authHost.handle(message, type: type))
            }
            if let exportHost, exportHost.handles(type: type) {
                return Self.encode(await exportHost.handle(message, type: type))
            }
            let id = message["id"] as? String ?? ""
            return Self.encode(["type": contract.unsupported, "id": id])
        }
    }

    /// What the page says about its window. It says what is in its menu once, so that is heard also
    /// while the window is put away.
    private func hear(_ message: [String: Any], type: String, base: URL) async -> [String: Any]? {
        guard continuity.visibility != .retired, continuity.visibility != .hidden || type == JournalWindowWords.menu,
              let webView, let document = message["document"] as? String else { return nil }
        let commit = commits
        let matches = try? await webView.callAsyncJavaScript(
            "return window.solstoneDashboardDocument === doc && location.origin === origin",
            arguments: ["doc": document, "origin": Self.documentOrigin(of: base) ?? ""], in: nil, contentWorld: .page
        )
        guard matches as? Bool == true, commit == commits, self.webView === webView else { return nil }
        if type == JournalWindowWords.menu {
            guard let views = JournalMenuView.views(in: message) else { return nil }
            pageTakesViews = true
            onMenu(views)
        } else if continuity.visibility != .hidden {
            onEscape()
        }
        return [:]
    }

    /// `{type: "tile.open", id, tileId}` → `{type: "tile.result", id, status, reason?}`.
    private func openTile(_ message: [String: Any]) async -> [String: Any] {
        let id = message["id"] as? String ?? ""
        // Only while the page was told `tile.open` exists; the open flow checks again regardless.
        guard let tiles = tileContract, tilesAvailable(), !id.isEmpty, id.utf8.count <= Self.maxIDLength,
              let tileId = message["tileId"] as? String, WebTileID.isValid(tileId)
        else { return ["type": contract.unsupported, "id": id] }
        let result = await openTile(tileId)
        var reply: [String: Any] = ["type": tiles.result, "id": id, "status": result.status]
        if let reason = result.reason { reply["reason"] = reason }
        return reply
    }

    private func pick(_ message: [String: Any]) async -> [String: Any] {
        let id = message["id"] as? String ?? ""
        func reply(_ outcome: String, _ extra: [String: Any] = [:]) -> [String: Any] {
            ["type": contract.reply, "id": id, "outcome": outcome].merging(extra) { a, _ in a }
        }
        guard let request = parsePick(message) else { return reply("refused") }
        guard !picking else { return reply("busy") }
        guard let intake = intake() else { return reply("refused") }
        picking = true
        defer { picking = false }
        let urls: [URL]
        if let token = request.dropToken {
            guard let dropped = takeDrop(token) else { return reply("refused") }
            urls = request.multiple ? dropped : Array(dropped.prefix(1))
        } else {
            let picker = JournalImportPickerRequest(types: Self.pickerTypes(request.accept), multiple: request.multiple)
            guard let chosen = await presentPicker(picker, webView?.window), !chosen.isEmpty else { return reply("cancelled") }
            urls = chosen
        }
        let result = await intake.addHandedOver(urls, handoff: request.handoff)
        var items: [[String: Any]] = []
        var refused: [[String: Any]] = []
        for entry in result.outcomes {
            switch entry.outcome {
            case .added(let item):
                items.append(["item": item, "name": entry.name])
            case .refused(let reason):
                refused.append(["name": entry.name, "reason": ImportCopy.refusal(reason)])
            }
        }
        importHostLog.notice("import-host: pick queued=\(items.count, privacy: .public) refused=\(refused.count, privacy: .public)")
        return reply(items.isEmpty ? "refused" : "queued", ["items": items, "refused": refused])
    }

    struct PickRequest: Equatable {
        var accept: [String]
        var multiple: Bool
        var handoff: ImportHandoff
        var dropToken: String?
    }

    /// A pick needs a string id, an area word, a list of filters and a context object that fits
    /// the contract's limit. Fields the contract doesn't name are ignored.
    func parsePick(_ message: [String: Any]) -> PickRequest? {
        guard let id = message["id"] as? String, !id.isEmpty, id.count <= Self.maxIDLength,
              let area = message["area"] as? String, Self.isAreaWord(area)
        else { return nil }
        let accept: [String]
        switch message["accept"] {
        case nil: accept = []
        case let list as [Any]:
            let strings = list.compactMap { $0 as? String }
            guard strings.count == list.count, strings.count <= Self.maxAcceptEntries,
                  strings.allSatisfy({ $0.count <= 128 }) else { return nil }
            accept = strings
        default: return nil
        }
        let multiple: Bool
        switch message["multiple"] {
        case nil: multiple = false
        case let flag as Bool: multiple = flag
        default: return nil
        }
        let contextObject: [String: Any]
        switch message["context"] {
        case nil: contextObject = [:]
        case let object as [String: Any]: contextObject = object
        default: return nil
        }
        guard let contextData = try? JSONSerialization.data(withJSONObject: contextObject, options: [.sortedKeys, .withoutEscapingSlashes]),
              contextData.count <= contract.contextMaxBytes,
              let context = String(data: contextData, encoding: .utf8)
        else { return nil }
        let dropToken: String?
        switch message["drop"] {
        case nil: dropToken = nil
        case let token as String where !token.isEmpty && token.count <= Self.maxIDLength: dropToken = token
        default: return nil
        }
        return PickRequest(accept: accept, multiple: multiple, handoff: ImportHandoff(area: area, context: context), dropToken: dropToken)
    }

    private static func isAreaWord(_ area: String) -> Bool {
        (1...64).contains(area.count) && area.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "_" || $0 == "-"
        }
    }

    /// The page's filters as types the picker can show first. Extensions and MIME types map to
    /// their types, `image/*` and its kin to their families; anything else is left out.
    static func pickerTypes(_ accept: [String]) -> [UTType] {
        var types: [UTType] = []
        for raw in accept {
            let entry = raw.trimmingCharacters(in: .whitespaces).lowercased()
            let type: UTType?
            if entry.hasPrefix(".") {
                type = UTType(filenameExtension: String(entry.dropFirst()))
            } else if entry.hasSuffix("/*") {
                switch entry.dropLast(2) {
                case "image": type = .image
                case "audio": type = .audio
                case "video": type = .movie
                case "text": type = .text
                default: type = nil
                }
            } else if entry.contains("/") {
                type = UTType(mimeType: entry)
            } else {
                type = nil
            }
            if let type, !types.contains(type) { types.append(type) }
        }
        return types
    }

    static func statusFields(_ status: ImportHandoffStatus) -> [String: Any] {
        switch status {
        case .waiting(let sizeBytes, let progress):
            var fields: [String: Any] = ["state": "waiting", "device_noun": "mac", "size_bytes": sizeBytes]
            if let progress {
                fields["bytes_sent"] = progress.bytesSent
                fields["bytes_total"] = progress.bytesTotal
                fields["resumable"] = progress.resumable
                fields["phase"] = progress.phase.rawValue
            }
            return fields
        case .uploading(let sizeBytes, let progress):
            var fields: [String: Any] = ["state": "uploading", "device_noun": "mac", "size_bytes": sizeBytes]
            if let progress {
                fields["bytes_sent"] = progress.bytesSent
                fields["bytes_total"] = progress.bytesTotal
                fields["resumable"] = progress.resumable
                fields["phase"] = progress.phase.rawValue
            }
            return fields
        case .attention(let reason, let importID, let reviewRequired, let reviewExpired, let reasonCode, let kind, let retryable):
            var fields: [String: Any] = [
                "state": "attention",
                "reason": reason,
                "review_required": reviewRequired,
                "review_expired": reviewExpired,
                "retryable": retryable,
            ]
            if let importID { fields["import_id"] = importID }
            if let reasonCode, !reasonCode.isEmpty { fields["reason_code"] = reasonCode }
            if let kind, !kind.isEmpty { fields["kind"] = kind }
            return fields
        case .delivered(let importID):
            var fields: [String: Any] = ["state": "delivered"]
            if let importID { fields["import_id"] = importID }
            return fields
        case .gone: return ["state": "gone"]
        }
    }

    private static func encode(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }

    func screenLocked() {
        pendingScreenLock = true
        publishDashboardState()
    }

    /// Owner input in a tile window counts as input on the dashboard, so the page's device
    /// deadline doesn't lock the journal, and close the tile, while the owner uses the tile.
    /// A journal without `deviceActivity` ignores it.
    func publishDashboardActivity() {
        guard let webView, let document = dashboardDocument, let base = liveBaseURL(),
              let origin = Self.documentOrigin(of: base) else { return }
        let time = Date()
        if let last = lastDashboardActivity, time.timeIntervalSince(last) < 0.5 { return }
        lastDashboardActivity = time
        webView.callAsyncJavaScript("""
            if (location.origin !== origin || window.top !== window || window.solstoneDashboardDocument !== doc ||
                !window.solDashboardLock || typeof window.solDashboardLock.deviceActivity !== 'function') return;
            window.solDashboardLock.deviceActivity();
            """, arguments: ["origin": origin, "doc": document], in: nil, in: .page) { _ in }
    }

    /// Each update belongs to a single top document. Also order replies to asynchronous
    /// WebKit calls so a PIN fallback acknowledgement cannot outlive its policy or lock.
    func publishDashboardState() {
        guard let lock = dashboardLock, let webView, let document = dashboardDocument,
              let base = liveBaseURL(), let origin = Self.documentOrigin(of: base) else { return }
        stateSerial += 1
        let serial = stateSerial
        let activeEnabled = lock.enabled && lock.supported
        let args: [String: Any] = ["origin": origin, "doc": document, "serial": serial,
            "state": ["version": 1, "supported": true, "enabled": activeEnabled, "unlocked": activeEnabled && lock.admitted],
            "screen": pendingScreenLock]
        webView.callAsyncJavaScript("""
            if (location.origin !== origin || window.top !== window || window.solstoneDashboardDocument !== doc ||
                !window.solDashboardLock || (window.solstoneDashboardSerial || 0) >= serial) return {accepted: false};
            window.solstoneDashboardSerial = serial;
            if (screen) window.solDashboardLock.deviceScreenLocked();
            window.solDashboardLock.deviceState(state);
            return {accepted: true, covered: window.solDashboardLock.covered};
            """, arguments: args, in: nil, in: .page) { [weak self] result in
            guard let self, self.dashboardDocument == document, self.stateSerial == serial,
                  case .success(let value) = result else { return }
            let reply = value as? [String: Any]
            // `accepted` alone acknowledges a screen lock or PIN handoff. Only a page that
            // says it is uncovered ends the reveal hold.
            guard reply?["accepted"] as? Bool == true else { return }
            self.pendingScreenLock = false
            lock.acknowledgedPinGate(pinEnabled: self.pinEnabled)
            if reply?["covered"] as? Bool == false { lock.pageRevealed() }
        }
    }

    /// The page half. Mirrors the reference host: one capability object on the top document,
    /// replies parsed from the native handler, item status read until it settles (continuing calm
    /// ~2s polling on `attention` while `review_required === true` until `delivered` or `gone`),
    /// and a drop no card claimed sent as a quick import.
    static let scriptBody = #"""
    (contract, origin, handler, auth, exportContract, dashboard, tileTypes, initialTilesOn, tileEventName, continuity, room) => {
      if (window !== window.top || location.origin !== origin) return;
      const native = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers[handler];
      if (!native) return;
      const post = async message => JSON.parse(await native.postMessage(JSON.stringify(message)));
      const authTypes = auth ? [auth.prepare, auth.authorize, auth.cancel] : [];
      const exportTypes = exportContract
        ? [exportContract.start, exportContract.status, exportContract.pause, exportContract.resume,
           exportContract.cancel, exportContract.reveal, exportContract.deviceSpace].filter(Boolean)
        : [];
      const dashboardTypes = dashboard ? ['dashboardLock.policy', 'dashboardLock.lock', 'dashboardLock.openSettings',
        'continuity.ready', 'continuity.settled', 'continuity.wake',
        '\#(JournalWindowWords.menu)', '\#(JournalWindowWords.escape)'] : [];
      const documentID = dashboard ? Array.from(crypto.getRandomValues(new Uint8Array(16)),
        b => b.toString(16).padStart(2, '0')).join('') : null;
      if (dashboard) Object.defineProperty(window, 'solstoneDashboardDocument', {value: documentID});
      const baseTypes = Object.freeze([contract.pick, ...authTypes, ...exportTypes, ...dashboardTypes]);
      const withTileTypes = Object.freeze([...baseTypes, ...tileTypes]);
      let tilesOn = initialTilesOn === true && tileTypes.length > 0;
      // Heard here before the page hears it, so the page reads the new numbers.
      Object.freeze(room);
      window.addEventListener('\#(JournalWindowWords.event)', ({detail}) => {
        if (detail?.version === room.version && Number.isInteger(detail.strip)) room = Object.freeze({...detail});
      });
      // WebKit goes back and forward on these when nothing is being edited.
      window.addEventListener('keydown', event => {
        if (!['ArrowLeft', 'ArrowRight'].includes(event.key) || event.metaKey === event.ctrlKey
            || event.altKey || event.shiftKey) return;
        const target = event.composedPath()[0];
        const typed = ['email', 'number', 'password', 'search', 'tel', 'text', 'url'];
        if (target.isContentEditable || !target.readOnly && (target instanceof HTMLTextAreaElement
            || target instanceof HTMLInputElement && typed.includes(target.type))) return;
        event.preventDefault();
      }, true);
      const items = new Map();
      let timer;
      let paused = continuity && continuity.visibility !== 'visible';
      let sequence = continuity?.sequence;
      let updating = false;
      if (continuity) window.addEventListener('\#(JournalContinuity.event)', ({detail}) => {
        if (detail?.session !== continuity.session || !(detail.sequence > sequence)) return;
        sequence = detail.sequence;
        paused = detail.visibility !== 'visible';
        if (detail.visibility === 'retired') items.clear();
        if (paused) {
          clearTimeout(timer);
          timer = undefined;
        } else if (!updating && items.size && !timer) {
          timer = setTimeout(update, 0);
        }
      });
      async function update() {
        updating = true;
        for (const [item, record] of items) {
          if (paused) break;
          try {
            const status = await post({type: 'host.status', item});
            const serial = JSON.stringify(status);
            if (record.last !== serial) {
              record.last = serial;
              window.dispatchEvent(new CustomEvent(contract.event, {detail: {
                ...status, type: contract.status, item, name: record.name, id: record.id,
              }}));
            }
            if (status.state === 'delivered' || status.state === 'gone') {
              items.delete(item);
            } else if (status.state === 'attention') {
              if (status.review_required === true) {
                record.review = true;
              } else {
                items.delete(item);
              }
            } else {
              record.review = false;
            }
          } catch (_) { /* Read it again while the document is open. */ }
        }
        updating = false;
        if (items.size && !paused) {
          const allReview = Array.from(items.values()).every(r => r.review === true);
          timer = setTimeout(update, allReview ? 2000 : 400);
        } else {
          timer = undefined;
        }
      }
      Object.defineProperty(window, contract.capability, {value: Object.freeze({
        version: contract.version,
        ...(continuity ? {continuity: Object.freeze(continuity)} : {}),
        get types() { return tilesOn ? withTileTypes : baseTypes; },
        get \#(JournalWindowWords.property)() { return room; },
        async send(message) {
          if (!message || typeof message.id !== 'string' || typeof message.type !== 'string') throw new TypeError();
          if (dashboardTypes.includes(message.type)) return await post({...message, document: documentID});
          if (authTypes.includes(message.type)) return await post(message);
          if (exportTypes.includes(message.type)) return await post(message);
          if (tileTypes.includes(message.type)) {
            if (!tilesOn) return {type: contract.unsupported, id: message.id};
            return await post(message);
          }
          if (message.type !== contract.pick) return {type: contract.unsupported, id: message.id};
          const reply = await post(message);
          for (const entry of reply.items || []) items.set(entry.item, {id: message.id, name: entry.name});
          if (!paused && !updating && items.size && !timer) timer = setTimeout(update, 0);
          return reply;
        }
      })});
      window.addEventListener(tileEventName, event => {
        tilesOn = Boolean(event && event.detail && event.detail.on === true) && tileTypes.length > 0;
      });
      // Only a real lock closes a tile: lock now, the device deadline, or another tab's lock.
      // The page covering itself when it's hidden, left or offline isn't one, and doesn't fire this.
      window.addEventListener('sol-dashboard-lock-engaged', () => {
        post({type: 'tile.covered'}).catch(() => {});
      });
      window.addEventListener(contract.drop, event => {
        queueMicrotask(() => {
          if (!event.defaultPrevented && event.detail && event.detail.token)
            window[contract.capability].send({type: contract.pick, id: crypto.randomUUID(), area: 'quick',
              accept: [], multiple: true, context: {}, drop: event.detail.token}).catch(() => {});
        });
      });
      document.addEventListener('DOMContentLoaded', () => {
        if (window.solstoneImportContract && window.solstoneImportContract.version === contract.version)
          post({type: 'host.ready'}).catch(() => {});
      }, {once: true});
    }
    """#
}

/// Who sent a message, as WebKit reports it.
struct JournalImportSender: Equatable, Sendable {
    var isMainFrame: Bool
    var scheme: String
    var host: String
    /// Zero when the origin uses its scheme's default port.
    var port: Int
    var isThisWebView: Bool

    func matches(_ origin: JournalWindowOrigin) -> Bool {
        let scheme = scheme.lowercased()
        let port = port == 0 ? (scheme == "https" ? 443 : 80) : port
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return scheme == origin.scheme && host == origin.host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")) && port == origin.port
    }
}

/// The open panel for a handoff. The page's filters narrow what it shows first; the owner can
/// switch to every file and pick anything.
@MainActor
enum JournalImportPicker {
    static func present(_ request: JournalImportPickerRequest, over window: NSWindow?) async -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = request.multiple
        panel.canChooseDirectories = request.types.isEmpty || request.types.contains(.zip)
        panel.canChooseFiles = true
        panel.resolvesAliases = true
        let chooser = JournalImportFilterChooser(panel: panel, types: request.types)
        if let accessory = chooser.accessoryView {
            panel.accessoryView = accessory
            panel.isAccessoryViewDisclosed = true
        }
        let response: NSApplication.ModalResponse = await withCheckedContinuation { continuation in
            if let window {
                panel.beginSheetModal(for: window) { continuation.resume(returning: $0) }
            } else {
                panel.begin { continuation.resume(returning: $0) }
            }
        }
        withExtendedLifetime(chooser) {}
        guard response == .OK else { return nil }
        return panel.urls
    }
}

/// The panel's show menu: the page's types, or every file.
@MainActor
internal final class JournalImportFilterChooser: NSObject {
    private weak var panel: NSOpenPanel?
    private let types: [UTType]
    private(set) var accessoryView: NSView?
    private(set) var filterPopup: NSPopUpButton?

    init(panel: NSOpenPanel, types: [UTType]) {
        self.panel = panel
        self.types = types
        super.init()
        guard !types.isEmpty else { return }
        panel.allowedContentTypes = types
        var names: [String] = []
        for type in types {
            let name = type.localizedDescription ?? type.preferredFilenameExtension ?? type.identifier
            if !names.contains(name) { names.append(name) }
        }
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        popup.setAccessibilityLabel(MacStrings.macos_journalimporthost_filetypefilter())
        popup.addItems(withTitles: [names.joined(separator: ", "), MacStrings.macos_journalimporthost_allfiles()])
        popup.target = self
        popup.action = #selector(choose(_:))
        popup.sizeToFit()
        filterPopup = popup
        let stack = NSStackView(views: [popup])
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 16, bottom: 8, right: 16)
        accessoryView = stack
    }

    @objc private func choose(_ sender: NSPopUpButton) {
        panel?.allowedContentTypes = sender.indexOfSelectedItem == 0 ? types : []
    }
}

/// The journal window's web view. Files dropped on it go to the app's import queue when the page
/// takes the handoff; otherwise the page handles the drop as it always has.
final class JournalDropWebView: WKWebView {
    weak var importHost: JournalImportHost?

    private var isCovered: Bool {
        importHost?.dashboardLock?.overlayShown == true || importHost?.returnCovered == true
    }

    override func accessibilityChildren() -> [Any]? {
        isCovered ? [] : super.accessibilityChildren()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        isCovered ? nil : super.hitTest(point)
    }

    /// The Escape key when the page didn't stop it. macOS would leave full screen now, also when
    /// that press closed something in the page, so the page says it with `window.escape` instead.
    override func cancelOperation(_ sender: Any?) {}

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        JournalWindowChrome.removeNavigation(from: menu)
    }

    private func droppedFileURLs(_ info: any NSDraggingInfo) -> [URL] {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        return urls ?? []
    }

    private func handlesDrop(_ info: any NSDraggingInfo) -> Bool {
        !isCovered && (importHost?.pageAcceptsHandoff ?? false) && !droppedFileURLs(info).isEmpty
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if isCovered { return [] }
        return handlesDrop(sender) ? .copy : super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if isCovered { return [] }
        return handlesDrop(sender) ? .copy : super.draggingUpdated(sender)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if isCovered { return false }
        return handlesDrop(sender) ? true : super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if isCovered { return false }
        guard handlesDrop(sender) else { return super.performDragOperation(sender) }
        guard let host = importHost, let token = host.holdDrop(droppedFileURLs(sender)) else { return false }
        host.announceDrop(token: token, in: self)
        return true
    }
}
