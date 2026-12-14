// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import ApplicationServices
import Foundation
import ObjectiveC
import SwiftUI
import Testing
import UpdateKit
import UserNotifications
@testable import solstone

private let noticeFixtureID = String(repeating: "c", count: 32)
private let noticeFixtureTitle = "Fixture Notice Title"
private let noticeSettingsURL = "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=app.solstone.observer"

private actor NoticeFaceNotifier: UserNotifying {
    let status: UNAuthorizationStatus
    private(set) var requested: [UNAuthorizationOptions] = []
    private(set) var posts: [(identifier: String, title: String, body: String, sound: Bool)] = []

    init(status: UNAuthorizationStatus) {
        self.status = status
    }

    func currentAuthorizationStatus() async -> UNAuthorizationStatus { status }

    func requestAuthorization(options: UNAuthorizationOptions) async -> Bool {
        requested.append(options)
        return false
    }

    func post(identifier: String, title: String, body: String, sound: Bool) async {
        posts.append((identifier, title, body, sound))
    }
}

@MainActor
private final class NoticeFaceOpened {
    var paths: [String] = []
    var urls: [URL] = []
}

private struct NoticeFaceNode {
    var label: String
    var title: String
    var value: String
    var identifier: String
    var enabled: Bool?
    var controlsSwitch: Bool = false
    var frame: NSRect = .zero
    var kind: String = ""
    var press: (() -> Void)?
}

@MainActor private var noticeFaceLastSample = ""
@MainActor private var noticeFaceLastProbe = false

private struct NoticeFaceSpec {
    var name: String
    var connected: Bool
    var support: NoticeSupport
    var preference: Bool
    var status: UNAuthorizationStatus
    var screenLocked = false
    var covered = false
    var body: String
    var showsSwitch: Bool
    var openEnabled: Bool
    var showsTryAgain: Bool
    var showsTest: Bool
    var showsAuthorized: Bool
    var screenshot: Bool
    var denied = false
    var extra: [String] = []
    var absent: [String] = []
}

extension SettingsViewTests {
    @Test @MainActor func observerNoticeFacesUseApprovedCopy() async throws {
        let retired = [
            MacStrings.macos_settings_alertsareoffhistorystayshere(),
            MacStrings.macos_settings_alertsfornewnotes(),
            MacStrings.macos_settings_macosisblockingalertshistorystayshere(),
            MacStrings.macos_settings_wantsolstonesnotestoshowup(),
            MacStrings.macos_settings_connectajournaltoopenhistory(),
            MacStrings.macos_settings_thisjournaldoesnthavehistoryyet(),
            MacStrings.macos_app_cantreachyourjournalrightnow(),
            noticeFixtureTitle,
            noticeFixtureID,
        ]
        let faces = noticeFaceSpecs()
        for face in faces {
            let notifier = NoticeFaceNotifier(status: face.status)
            let stored = face.connected ? pairing() : nil
            let app = AppState.forSnapshot(
                notificationStatus: face.status,
                notifier: notifier,
                initialTunnelPairing: stored
            )
            let opened = attachNoticeFaceLoop(app, face)
            let window = hostNoticeFace(app, opened: opened)
            defer { window.close() }
            let nodes = noticeFaceNodes(window, until: face.body.isEmpty ? NoticeCopy.historyTitle : face.body)
            let labels = noticeFaceTexts(nodes)
            #expect(!labels.isEmpty, "\(face.name) \(noticeFaceLastSample)")
            #expect(labels.contains(NoticeCopy.historyTitle), "\(face.name) \(noticeFaceLastSample)")
            #expect(labels.contains(NoticeCopy.sectionTitle), "\(face.name)")
            #expect(labels.contains(NoticeCopy.openHistory), "\(face.name)")
            #expect(labels.contains(NoticeCopy.mirroring), "\(face.name)")
            if face.body.isEmpty {
                #expect(!labels.contains(NoticeCopy.readyBody), "\(face.name)")
                #expect(!labels.contains(NoticeCopy.offline), "\(face.name)")
                #expect(!labels.contains(NoticeCopy.unlock), "\(face.name)")
                #expect(!labels.contains(NoticeCopy.unpaired), "\(face.name)")
                #expect(!labels.contains(NoticeCopy.olderJournal), "\(face.name)")
                #expect(!labels.contains(NoticeCopy.apiOnly), "\(face.name)")
                #expect(!labels.contains(NoticeCopy.notReady), "\(face.name)")
            } else {
                #expect(labels.contains(face.body), "\(face.name)")
            }
            for text in face.extra {
                #expect(labels.contains(text), "\(face.name) missing hosted label")
            }
            for text in retired + face.absent where !text.isEmpty && text != face.body {
                #expect(!labels.contains(text), "\(face.name) unexpected hosted label")
            }
            let switchVisible = labels.contains(NoticeCopy.localToggle)
            if face.showsSwitch {
                #expect(switchVisible, "\(face.name) switch")
                #expect(noticeFaceSwitchEnabled(NoticeCopy.localToggle, nodes), "\(face.name) switch")
            } else {
                #expect(!switchVisible, "\(face.name) switch hidden")
            }
            #expect(labels.contains(NoticeCopy.authorized) == face.showsAuthorized, "\(face.name)")
            #expect(labels.contains(NoticeCopy.testAction) == face.showsTest, "\(face.name)")
            #expect(labels.contains(NoticeCopy.tryAgain) == face.showsTryAgain, "\(face.name)")
            #expect(
                nodes.contains { $0.identifier == AXID.Settings.Observer.notificationDeniedState } == face.denied,
                "\(face.name)"
            )
            if face.screenshot {
                let png = noticeFacePNG(window)
                #expect(png.count > 2048, "\(face.name) bitmap bytes")
                #expect(png.varied, "\(face.name) bitmap content")
                if let dir = ProcessInfo.processInfo.environment["NOTICE_SETTINGS_FACES"], !dir.isEmpty, let data = png.data {
                    let folder = URL(fileURLWithPath: dir, isDirectory: true)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try data.write(to: folder.appendingPathComponent(face.name + ".png"))
                }
            }
            let opens = noticeFaceControls(NoticeCopy.openHistory, nodes)
            #expect(!opens.isEmpty, "\(face.name) \(noticeFaceLastSample)")
            if face.openEnabled {
                #expect(opens.contains { $0.enabled == true }, "\(face.name)")
                noticeFacePress(opens)
                #expect(opened.paths == ["/app/notifications/"], "\(face.name)")
            } else {
                #expect(opens.allSatisfy { $0.enabled == false }, "\(face.name)")
                noticeFacePress(opens)
                #expect(opened.paths.isEmpty, "\(face.name)")
            }
            if face.denied {
                let before = labels
                noticeFacePress(noticeFaceControls(NoticeCopy.deniedAction, nodes))
                #expect(opened.urls.map(\.absoluteString) == [noticeSettingsURL], "\(face.name)")
                #expect(noticeFaceTexts(noticeFaceRead(window)) == before, "\(face.name)")
            }
            if face.name == "ready-on" {
                noticeFacePress(noticeFaceControls(NoticeCopy.testAction, nodes))
                let posts = await noticeFacePosts(notifier, count: 1)
                #expect(app.noticeTestRequested)
                #expect(posts.count == 1)
                #expect(posts.first?.identifier == NoticeTestIdentifier.value)
                #expect(posts.first?.title == NoticeCopy.sectionTitle)
                #expect(posts.first?.body == "")
                #expect(posts.first?.sound == true)
                #expect(await notifier.requested.isEmpty)
                let sent = noticeFaceNodes(window, until: NoticeCopy.testSent)
                #expect(noticeFaceTexts(sent).contains(NoticeCopy.testSent), "\(noticeFaceLastSample)")
            }
        }
    }

    @Test @MainActor func noticeTestPostFollowsAuthorization() async throws {
        let posted = await noticeTestPost(status: .authorized, support: .ready, preference: true, connected: true)
        #expect(posted.requested)
        #expect(posted.posts.count == 1)
        #expect(posted.posts.first?.sound == true)
        #expect(posted.posts.first?.identifier == NoticeTestIdentifier.value)
        #expect(posted.posts.first?.body == "")
        #expect(posted.authorizationRequests.isEmpty)

        let quiet = await noticeTestPost(status: .provisional, support: .ready, preference: true, connected: true)
        #expect(quiet.requested)
        #expect(quiet.posts.first?.sound == false)

        let other = try #require(UNAuthorizationStatus(rawValue: 4))
        for status in [UNAuthorizationStatus.denied, .notDetermined, other] {
            let skipped = await noticeTestPost(status: status, support: .ready, preference: true, connected: true)
            #expect(!skipped.requested)
            #expect(skipped.posts.isEmpty)
        }
        let offline = await noticeTestPost(status: .authorized, support: .offline, preference: true, connected: true)
        #expect(!offline.requested)
        #expect(offline.posts.isEmpty)
        let off = await noticeTestPost(status: .authorized, support: .ready, preference: false, connected: true)
        #expect(!off.requested)
        let locked = await noticeTestPost(
            status: .authorized, support: .ready, preference: true, connected: true, screenLocked: true
        )
        #expect(!locked.requested)
        let unpaired = await noticeTestPost(status: .authorized, support: .ready, preference: true, connected: false)
        #expect(!unpaired.requested)
        #expect(unpaired.posts.isEmpty)
    }
}

@MainActor
private func noticeFaceSpecs() -> [NoticeFaceSpec] {
    let ready = NoticeCopy.readyBody
    let commonAbsent = [
        NoticeCopy.provisional,
        NoticeCopy.denied,
        NoticeCopy.offline,
        NoticeCopy.unlock,
        NoticeCopy.unpaired,
        NoticeCopy.olderJournal,
        NoticeCopy.apiOnly,
        NoticeCopy.notReady,
    ]
    return [
        NoticeFaceSpec(
            name: "ready-on", connected: true, support: .ready, preference: true, status: .authorized,
            body: ready, showsSwitch: true, openEnabled: true, showsTryAgain: false, showsTest: true,
            showsAuthorized: true, screenshot: true,
            extra: [NoticeCopy.authorized, NoticeCopy.testAction],
            absent: commonAbsent
        ),
        NoticeFaceSpec(
            name: "ready-off", connected: true, support: .ready, preference: false, status: .authorized,
            body: ready, showsSwitch: true, openEnabled: true, showsTryAgain: false, showsTest: false,
            showsAuthorized: false, screenshot: true,
            absent: commonAbsent + [NoticeCopy.authorized, NoticeCopy.testAction]
        ),
        NoticeFaceSpec(
            name: "offline", connected: true, support: .offline, preference: true, status: .authorized,
            body: NoticeCopy.offline, showsSwitch: true, openEnabled: false, showsTryAgain: true, showsTest: false,
            showsAuthorized: true, screenshot: true,
            extra: [NoticeCopy.offline, NoticeCopy.tryAgain],
            absent: commonAbsent.filter { $0 != NoticeCopy.offline } + [ready, NoticeCopy.testAction]
        ),
        NoticeFaceSpec(
            name: "denied", connected: true, support: .ready, preference: false, status: .denied,
            body: ready, showsSwitch: true, openEnabled: true, showsTryAgain: false, showsTest: false,
            showsAuthorized: false, screenshot: true, denied: true,
            extra: [NoticeCopy.denied, NoticeCopy.deniedAction],
            absent: commonAbsent.filter { $0 != NoticeCopy.denied } + [NoticeCopy.authorized, NoticeCopy.testAction, NoticeCopy.provisional]
        ),
        NoticeFaceSpec(
            name: "provisional", connected: true, support: .ready, preference: true, status: .provisional,
            body: ready, showsSwitch: true, openEnabled: true, showsTryAgain: false, showsTest: true,
            showsAuthorized: false, screenshot: true,
            extra: [NoticeCopy.provisional, NoticeCopy.provisionalAction, NoticeCopy.testAction],
            absent: commonAbsent.filter { $0 != NoticeCopy.provisional } + [NoticeCopy.authorized, NoticeCopy.denied]
        ),
        NoticeFaceSpec(
            name: "unpaired", connected: false, support: .ready, preference: false, status: .authorized,
            body: NoticeCopy.unpaired, showsSwitch: false, openEnabled: false, showsTryAgain: false, showsTest: false,
            showsAuthorized: false, screenshot: true,
            extra: [NoticeCopy.unpaired],
            absent: commonAbsent.filter { $0 != NoticeCopy.unpaired } + [ready, NoticeCopy.localToggle, NoticeCopy.testAction]
        ),
        NoticeFaceSpec(
            name: "screen-lock", connected: true, support: .ready, preference: true, status: .authorized,
            screenLocked: true,
            body: NoticeCopy.unlock, showsSwitch: false, openEnabled: false, showsTryAgain: false, showsTest: false,
            showsAuthorized: true, screenshot: true,
            extra: [NoticeCopy.unlock],
            absent: commonAbsent.filter { $0 != NoticeCopy.unlock } + [NoticeCopy.offline, NoticeCopy.localToggle, NoticeCopy.testAction]
        ),
        NoticeFaceSpec(
            name: "journal-lock", connected: true, support: .locked, preference: true, status: .authorized,
            body: "", showsSwitch: true, openEnabled: false, showsTryAgain: true, showsTest: true,
            showsAuthorized: true, screenshot: true,
            extra: [NoticeCopy.tryAgain],
            absent: commonAbsent + [ready]
        ),
        NoticeFaceSpec(
            name: "covered", connected: true, support: .ready, preference: true, status: .authorized,
            covered: true,
            body: ready, showsSwitch: true, openEnabled: false, showsTryAgain: false, showsTest: true,
            showsAuthorized: true, screenshot: false,
            absent: commonAbsent
        ),
        NoticeFaceSpec(
            name: "unsupported", connected: true, support: .unsupported, preference: true, status: .authorized,
            body: NoticeCopy.olderJournal, showsSwitch: true, openEnabled: false, showsTryAgain: true, showsTest: true,
            showsAuthorized: true, screenshot: false,
            extra: [NoticeCopy.tryAgain],
            absent: commonAbsent.filter { $0 != NoticeCopy.olderJournal } + [ready]
        ),
        NoticeFaceSpec(
            name: "api-only", connected: true, support: .apiOnly, preference: true, status: .authorized,
            body: NoticeCopy.apiOnly, showsSwitch: true, openEnabled: false, showsTryAgain: true, showsTest: true,
            showsAuthorized: true, screenshot: false,
            absent: commonAbsent.filter { $0 != NoticeCopy.apiOnly } + [NoticeCopy.notReady, ready]
        ),
        NoticeFaceSpec(
            name: "journal-denied", connected: true, support: .journalDenied, preference: true, status: .authorized,
            body: NoticeCopy.notReady, showsSwitch: true, openEnabled: false, showsTryAgain: true, showsTest: true,
            showsAuthorized: true, screenshot: false,
            absent: commonAbsent.filter { $0 != NoticeCopy.notReady } + [NoticeCopy.apiOnly, ready]
        ),
    ]
}

@MainActor
private func attachNoticeFaceLoop(_ app: AppState, _ face: NoticeFaceSpec) -> NoticeFaceOpened {
    let key = app.noticePairingKey() ?? ""
    let store = InMemoryNoticePreferenceStore()
    if !key.isEmpty {
        store.set(face.preference, pairing: key)
    }
    let loop = NoticeLoop(
        preferences: store,
        presenter: NoticePresenter(
            add: { _, _ in true },
            removePending: { _ in },
            removeDelivered: { _ in },
            ownIdentifiers: { [] }
        ),
        transport: LoopbackNoticeTransport()
    )
    loop.engine.pairing = key
    loop.engine.support = face.support
    loop.engine.preference = face.preference
    loop.engine.permission = NoticePermission(status: face.status)
    loop.engine.screenLocked = face.screenLocked
    loop.engine.covered = face.covered
    loop.engine.history = [noticeFixtureID]
    loop.engine.titles[noticeFixtureID] = noticeFixtureTitle
    let opened = NoticeFaceOpened()
    loop.open = { opened.paths.append($0.path) }
    loop.pairing = { key.isEmpty ? nil : key }
    app.noticeLoop = loop
    return opened
}

@MainActor
private func hostNoticeFace(_ app: AppState, opened: NoticeFaceOpened) -> NSWindow {
    let controller = UpdateController(
        feedURL: nil,
        publicKey: nil,
        log: .setup,
        errorDomain: "app.solstone.observer.updates",
        defaults: .standard
    ) { _, _ in nil }
    let view = SettingsView(
        appState: app,
        updateController: controller,
        selectedTab: .observer,
        openURL: { url in
            opened.urls.append(url)
            return false
        }
    )
    let hosting = NSHostingView(rootView: view)
    hosting.frame = NSRect(x: 0, y: 0, width: 800, height: 900)
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 800, height: 900),
        styleMask: [.titled, .closable, .resizable],
        backing: .buffered,
        defer: false
    )
    window.isReleasedWhenClosed = false
    window.contentView = hosting
    window.makeKeyAndOrderFront(nil)
    window.orderFrontRegardless()
    hosting.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    if let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
    }
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    return window
}

@MainActor
private func noticeFaceNodes(_ window: NSWindow, until needle: String) -> [NoticeFaceNode] {
    var found = collectNoticeFaceTree(window, probe: false)
    for _ in 0..<20 where !noticeFaceTexts(found.nodes).contains(needle) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        found = collectNoticeFaceTree(window, probe: false)
    }
    if !noticeFaceTexts(found.nodes).contains(needle) {
        found = collectNoticeFaceTree(window, probe: true)
    }
    if !noticeFaceTexts(found.nodes).contains(needle) {
        let ax = noticeFaceAXCollect()
        found = NoticeFaceCollection(
            nodes: found.nodes + ax.nodes,
            sample: found.sample + " " + ax.sample,
            probed: true
        )
    }
    noticeFaceLastSample = found.sample
    noticeFaceLastProbe = found.probed
    return found.nodes
}

@MainActor
private func noticeFaceRead(_ window: NSWindow) -> [NoticeFaceNode] {
    noticeFaceNodes(window, until: NoticeCopy.historyTitle)
}

private struct NoticeFaceCollection {
    var nodes: [NoticeFaceNode]
    var sample: String
    var probed: Bool
}

@MainActor
private func collectNoticeFaceTree(_ window: NSWindow, probe: Bool) -> NoticeFaceCollection {
    var nodes: [NoticeFaceNode] = []
    var kinds: [String] = []
    var ivarNote = ""
    var visited = Set<ObjectIdentifier>()

    func children(of object: AnyObject) -> [Any] {
        var kids: [Any] = []
        if let view = object as? NSView {
            kids.append(contentsOf: view.subviews)
        }
        for name in ["accessibilityChildren", "accessibilityChildrenInNavigationOrder", "accessibilityVisibleChildren"] {
            guard let array = noticeFaceInvoke(object, name) as? NSArray else { continue }
            for index in 0..<array.count {
                kids.append(array.object(at: index))
            }
        }
        return kids
    }

    func visit(_ object: AnyObject) {
        let identity = ObjectIdentifier(object)
        if visited.contains(identity) { return }
        visited.insert(identity)
        if kinds.count < 48 {
            let name = String(describing: type(of: object))
            if !kinds.contains(name) { kinds.append(name) }
        }

        var label = ""
        var title = ""
        var value = ""
        var identifier = ""
        var enabled: Bool?
        var controlsSwitch = false
        var press: (() -> Void)?

        if let field = object as? NSTextField {
            title = field.stringValue
        }
        if let box = object as? NSBox, title.isEmpty {
            title = box.title
        }
        if let toggle = object as? NSSwitch {
            controlsSwitch = true
            enabled = toggle.isEnabled
            press = { toggle.performClick(nil) }
        } else if let button = object as? NSButton {
            if !button.title.isEmpty {
                title = button.title
            } else if button.attributedTitle.length > 0 {
                title = button.attributedTitle.string
            }
            enabled = button.isEnabled
            press = { button.performClick(nil) }
        }
        if let element = object as? NSAccessibilityElement {
            if label.isEmpty { label = element.accessibilityLabel() ?? "" }
            if title.isEmpty { title = element.accessibilityTitle() ?? "" }
            if value.isEmpty { value = noticeFaceString(element.accessibilityValue()) }
            if identifier.isEmpty { identifier = element.accessibilityIdentifier() ?? "" }
        } else if let view = object as? NSView {
            if label.isEmpty { label = view.accessibilityLabel() ?? "" }
            if title.isEmpty { title = view.accessibilityTitle() ?? "" }
            if value.isEmpty { value = noticeFaceString(view.accessibilityValue()) }
            if identifier.isEmpty { identifier = view.accessibilityIdentifier() }
        }
        if label.isEmpty { label = noticeFaceString(noticeFaceInvoke(object, "accessibilityLabel")) }
        if title.isEmpty { title = noticeFaceString(noticeFaceInvoke(object, "accessibilityTitle")) }
        if value.isEmpty { value = noticeFaceString(noticeFaceInvoke(object, "accessibilityValue")) }
        if label.isEmpty { label = noticeFaceString(noticeFaceInvoke(object, "accessibilityAttributedLabel")) }
        if identifier.isEmpty { identifier = noticeFaceInvoke(object, "accessibilityIdentifier") as? String ?? "" }
        let role = noticeFaceInvoke(object, "accessibilityRole") as? String ?? ""
        if value.isEmpty, role == "AXStaticText" || role == "AXTextArea" {
            value = noticeFaceInvoke(object, "accessibilityValueDescription") as? String ?? ""
        }
        if role == "AXCheckBox" || role == "AXSwitch" || role == "AXToggle" {
            controlsSwitch = true
        }
        let actionable = role == "AXButton" || role == "AXLink" || controlsSwitch
        if press == nil, actionable {
            let target = object
            press = { _ = noticeFaceInvokeBool(target, "accessibilityPerformPress") }
        }
        if enabled == nil, (press != nil || controlsSwitch) {
            enabled = noticeFaceInvokeBool(object, "isAccessibilityEnabled")
        }
        let kindName = String(describing: type(of: object))
        if label.isEmpty, kindName.contains("SwiftUIAppKitButton") || kindName.contains("ContentViewHost") {
            let harvested = noticeFaceIvarText(object)
            if ivarNote.isEmpty { ivarNote = harvested.note }
            if !harvested.text.isEmpty { label = harvested.text }
        }

        let frame = noticeFaceFrame(object)
        if !label.isEmpty || !title.isEmpty || !value.isEmpty || !identifier.isEmpty || press != nil || controlsSwitch {
            nodes.append(NoticeFaceNode(
                label: label,
                title: title,
                value: value,
                identifier: identifier,
                enabled: enabled,
                controlsSwitch: controlsSwitch,
                frame: frame,
                kind: String(describing: type(of: object)),
                press: press
            ))
        }
        for child in children(of: object) {
            visit(child as AnyObject)
        }
    }

    if let content = window.contentView { visit(content) }
    if let children = window.accessibilityChildren() {
        for child in children { visit(child as AnyObject) }
    }
    visit(window)
    if probe, let view = window.contentView {
        let bounds = view.bounds
        let stepX = max(bounds.width / 16, 20)
        let stepY = max(bounds.height / 20, 20)
        if stepX > 0, stepY > 0 {
            for y in stride(from: bounds.minY + 4, to: bounds.maxY, by: stepY) {
                for x in stride(from: bounds.minX + 4, to: bounds.maxX, by: stepX) {
                    let point = NSPoint(x: x, y: y)
                    if let hit = view.accessibilityHitTest(point) { visit(hit as AnyObject) }
                    if let hit = view.hitTest(point) { visit(hit) }
                }
            }
        }
    }

    func clip(_ text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        if flat.count <= 60 { return flat }
        return String(flat.prefix(60))
    }
    let interesting = nodes.filter { node in
        let text = node.label + node.title + node.value
        return !text.isEmpty && text != "0"
    }
    let shown = interesting.isEmpty ? Array(nodes.prefix(8)) : Array(interesting.prefix(8))
    let preview = shown.map { node in
        "\(node.kind)[\(clip(node.label))|\(clip(node.title))|\(clip(node.value))]"
    }.joined(separator: " · ")
    let sample = "n=\(nodes.count) text=\(interesting.count) \(preview) \(ivarNote) kinds=\(kinds.prefix(20).joined(separator: ","))"
    return NoticeFaceCollection(nodes: nodes, sample: sample, probed: probe)
}

private struct NoticeFaceIvarText {
    var text: String
    var note: String
}

private func noticeFaceIvarText(_ object: AnyObject) -> NoticeFaceIvarText {
    var strings: [String] = []
    let reflected = String(String(reflecting: object).prefix(2500))
    strings.append(contentsOf: noticeFaceQuoted(reflected))
    var configType = "missing"
    if let item = object as? NSObject, let cls = object_getClass(item) {
        var count: UInt32 = 0
        if let list = class_copyIvarList(cls, &count) {
            defer { free(UnsafeMutableRawPointer(list)) }
            for index in 0..<Int(count) {
                let ivar = list[index]
                guard let rawName = ivar_getName(ivar), String(cString: rawName) == "configuration" else { continue }
                if let value = object_getIvar(item, ivar) {
                    configType = String(describing: type(of: value))
                    var seen = 0
                    noticeFaceDeepStrings(value, depth: 0, seen: &seen, into: &strings)
                } else {
                    configType = "nil"
                }
            }
        }
    }
    let kids = Mirror(reflecting: object).children.prefix(8).map { $0.label ?? "_" }.joined(separator: ",")
    let preview = strings.prefix(3).map { $0.replacingOccurrences(of: "\n", with: " ") }.joined(separator: "|")
    let reflectPrefix = reflected.replacingOccurrences(of: "\n", with: " ")
    let head = reflectPrefix.count > 80 ? String(reflectPrefix.prefix(80)) : reflectPrefix
    return NoticeFaceIvarText(text: strings.joined(separator: "\n"), note: "config=\(configType) kids=\(kids) str=\(preview) reflect=\(head)")
}

private func noticeFaceQuoted(_ text: String) -> [String] {
    var found: [String] = []
    var current = ""
    var open = false
    for character in text {
        if character == "\"" {
            if open {
                let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.count > 1, trimmed.count < 180, trimmed != noticeFixtureTitle, trimmed != noticeFixtureID, !found.contains(trimmed) {
                    found.append(trimmed)
                }
            }
            current = ""
            open.toggle()
            if found.count >= 12 { break }
        } else if open {
            current.append(character)
        }
    }
    return found
}

private func noticeFaceDeepStrings(_ value: Any, depth: Int, seen: inout Int, into found: inout [String]) {
    seen += 1
    if seen > 500 || depth > 8 || found.count > 24 { return }
    let typeName = String(describing: type(of: value))
    if typeName.contains("AppState") || typeName.contains("NoticeEngine") || typeName.contains("NoticeLoop") { return }
    if let text = value as? String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count > 1, trimmed.count < 180, trimmed != noticeFixtureTitle, trimmed != noticeFixtureID, !found.contains(trimmed) {
            found.append(trimmed)
        }
        return
    }
    if let text = value as? NSAttributedString {
        noticeFaceDeepStrings(text.string, depth: depth + 1, seen: &seen, into: &found)
        return
    }
    let mirror = Mirror(reflecting: value)
    for child in mirror.children.prefix(24) {
        if child.label == "host" || child.label == "responder" || child.label == "window" { continue }
        noticeFaceDeepStrings(child.value, depth: depth + 1, seen: &seen, into: &found)
    }
}

@MainActor
private func noticeFaceAXCollect() -> NoticeFaceCollection {
    let trusted = AXIsProcessTrusted()
    let app = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
    var nodes: [NoticeFaceNode] = []
    var errors: [String] = []
    func walk(_ element: AXUIElement, _ depth: Int) {
        if nodes.count >= 400 || depth > 12 { return }
        let role = noticeFaceAXString(element, kAXRoleAttribute as String)
        let title = noticeFaceAXString(element, kAXTitleAttribute as String)
        let desc = noticeFaceAXString(element, kAXDescriptionAttribute as String)
        let value = noticeFaceAXString(element, kAXValueAttribute as String)
        let identifier = noticeFaceAXString(element, kAXIdentifierAttribute as String)
        let controlsSwitch = role == "AXCheckBox" || role == "AXSwitch" || role == "AXToggle"
        var press: (() -> Void)?
        if role == "AXButton" || role == "AXLink" || controlsSwitch {
            let target = element
            press = { AXUIElementPerformAction(target, kAXPressAction as CFString) }
        }
        if !title.isEmpty || !desc.isEmpty || !value.isEmpty || !identifier.isEmpty || press != nil {
            nodes.append(NoticeFaceNode(
                label: desc.isEmpty ? title : desc,
                title: title,
                value: value,
                identifier: identifier,
                enabled: noticeFaceAXEnabled(element),
                controlsSwitch: controlsSwitch,
                frame: .zero,
                kind: "AX",
                press: press
            ))
        }
        for child in noticeFaceAXList(element, kAXChildrenAttribute as String) {
            walk(child, depth + 1)
        }
    }
    func take(_ attribute: String, _ many: Bool) {
        var ref: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(app, attribute as CFString, &ref)
        errors.append("\(attribute)=\(status.rawValue)")
        guard status == .success else { return }
        if many {
            for element in noticeFaceAXListValue(ref) { walk(element, 0) }
        } else if let element = noticeFaceAXElement(ref) {
            walk(element, 0)
        }
    }
    take(kAXWindowsAttribute as String, true)
    if nodes.isEmpty { take(kAXChildrenAttribute as String, true) }
    if nodes.isEmpty { take(kAXMainWindowAttribute as String, false) }
    if nodes.isEmpty { take(kAXFocusedUIElementAttribute as String, false) }
    let interesting = nodes.prefix(6).map { node in
        let text = node.label.isEmpty ? node.title : node.label
        return text.replacingOccurrences(of: "\n", with: " ")
    }.joined(separator: " · ")
    let sample = "axTrust=\(trusted) \(errors.joined(separator: ",")) axN=\(nodes.count) \(interesting)"
    return NoticeFaceCollection(nodes: nodes, sample: sample, probed: true)
}

private func noticeFaceAXString(_ element: AXUIElement, _ attribute: String) -> String {
    var ref: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &ref) == .success else { return "" }
    guard let ref, CFGetTypeID(ref) == CFStringGetTypeID() else { return "" }
    return ref as! String
}

private func noticeFaceAXEnabled(_ element: AXUIElement) -> Bool? {
    var ref: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXEnabledAttribute as CFString, &ref) == .success else { return nil }
    guard let ref, CFGetTypeID(ref) == CFBooleanGetTypeID() else { return nil }
    return CFBooleanGetValue(ref as! CFBoolean)
}

private func noticeFaceAXList(_ element: AXUIElement, _ attribute: String) -> [AXUIElement] {
    var ref: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &ref) == .success else { return [] }
    return noticeFaceAXListValue(ref)
}

private func noticeFaceAXElement(_ ref: CFTypeRef?) -> AXUIElement? {
    guard let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
    return Unmanaged<AXUIElement>.fromOpaque(UnsafeRawPointer(Unmanaged.passUnretained(ref as AnyObject).toOpaque())).takeUnretainedValue()
}

private func noticeFaceAXListValue(_ ref: CFTypeRef?) -> [AXUIElement] {
    guard let ref, CFGetTypeID(ref) == CFArrayGetTypeID() else { return [] }
    let array = ref as! CFArray
    var result: [AXUIElement] = []
    for index in 0..<CFArrayGetCount(array) {
        guard let pointer = CFArrayGetValueAtIndex(array, index) else { continue }
        result.append(Unmanaged<AXUIElement>.fromOpaque(pointer).takeUnretainedValue())
    }
    return result
}

private func noticeFaceString(_ value: Any?) -> String {
    switch value {
    case let text as String:
        return text
    case let text as NSAttributedString:
        return text.string
    default:
        return ""
    }
}

private func noticeFaceTexts(_ nodes: [NoticeFaceNode]) -> Set<String> {
    var texts: Set<String> = []
    func add(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return }
        texts.insert(trimmed)
        guard trimmed.contains(where: \.isNewline) else { return }
        for line in trimmed.split(whereSeparator: \.isNewline) {
            let piece = line.trimmingCharacters(in: .whitespaces)
            if !piece.isEmpty && piece != trimmed { texts.insert(piece) }
        }
    }
    for node in nodes {
        add(node.label)
        add(node.title)
        add(node.value)
    }
    return texts
}

@MainActor
private func noticeFacePress(_ nodes: [NoticeFaceNode]) {
    let candidates = nodes.filter { $0.press != nil }
    let chosen = candidates.first { $0.enabled == true } ?? candidates.first
    chosen?.press?()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
}

private func noticeFaceControls(_ label: String, _ nodes: [NoticeFaceNode]) -> [NoticeFaceNode] {
    let direct = nodes.filter { noticeFaceTexts([$0]).contains(label) && $0.press != nil }
    if !direct.isEmpty { return direct }
    let texts = nodes.filter { noticeFaceTexts([$0]).contains(label) && noticeFaceControlFrame($0.frame) }
    let pressable = nodes.filter { $0.press != nil && noticeFaceControlFrame($0.frame) }
    var found: [NoticeFaceNode] = []
    for text in texts {
        guard let match = pressable.min(by: { noticeFaceDistance($0.frame, text.frame) < noticeFaceDistance($1.frame, text.frame) }) else {
            continue
        }
        if noticeFaceNear(text.frame, match.frame) { found.append(match) }
    }
    return found
}

private func noticeFaceSwitchEnabled(_ label: String, _ nodes: [NoticeFaceNode]) -> Bool {
    let labeled = nodes.filter { noticeFaceTexts([$0]).contains(label) }
    if labeled.contains(where: { ($0.controlsSwitch || $0.press != nil) && $0.enabled == true }) { return true }
    let controls = nodes.filter { $0.controlsSwitch && noticeFaceControlFrame($0.frame) }
    for text in labeled where noticeFaceControlFrame(text.frame) {
        if controls.contains(where: { $0.enabled == true && noticeFaceNear(text.frame, $0.frame) }) { return true }
    }
    return false
}

private func noticeFaceControlFrame(_ frame: NSRect) -> Bool {
    frame.width > 1 && frame.height > 1 && frame.width < 760 && frame.height < 120
}

private func noticeFaceDistance(_ a: NSRect, _ b: NSRect) -> CGFloat {
    let dx = a.midX - b.midX
    let dy = a.midY - b.midY
    return (dx * dx + dy * dy).squareRoot()
}

private func noticeFaceNear(_ a: NSRect, _ b: NSRect) -> Bool {
    abs(a.midY - b.midY) < 28 && abs(a.midX - b.midX) < 420
}

private func noticeFaceFrame(_ object: AnyObject) -> NSRect {
    if let element = object as? NSAccessibilityElement {
        let frame = element.accessibilityFrame()
        if frame.width > 1 || frame.height > 1 { return frame }
    }
    if let view = object as? NSView {
        let frame = view.accessibilityFrame()
        if frame.width > 1 || frame.height > 1 { return frame }
    }
    if let ax = object as? (any NSAccessibilityElementProtocol) {
        let frame = ax.accessibilityFrame()
        if frame.width > 1 || frame.height > 1 { return frame }
    }
    return .zero
}

private func noticeFaceInvoke(_ object: AnyObject, _ name: String) -> Any? {
    guard let item = object as? NSObject else { return nil }
    let sel = NSSelectorFromString(name)
    guard item.responds(to: sel) else { return nil }
    return item.perform(sel)?.takeUnretainedValue()
}

private func noticeFaceInvokeBool(_ object: AnyObject, _ name: String) -> Bool? {
    guard let item = object as? NSObject else { return nil }
    let sel = NSSelectorFromString(name)
    guard item.responds(to: sel) else { return nil }
    typealias Fn = @convention(c) (AnyObject, Selector) -> Bool
    let fn = unsafeBitCast(item.method(for: sel), to: Fn.self)
    return fn(item, sel)
}

private struct NoticeFaceBitmap {
    var data: Data?
    var count: Int
    var varied: Bool
}

@MainActor
private func noticeFacePNG(_ window: NSWindow) -> NoticeFaceBitmap {
    guard let view = window.contentView else { return NoticeFaceBitmap(data: nil, count: 0, varied: false) }
    view.layoutSubtreeIfNeeded()
    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
        return NoticeFaceBitmap(data: nil, count: 0, varied: false)
    }
    view.cacheDisplay(in: view.bounds, to: rep)
    let data = rep.representation(using: .png, properties: [:])
    var colors = Set<String>()
    let stepX = max(rep.pixelsWide / 12, 1)
    let stepY = max(rep.pixelsHigh / 12, 1)
    if rep.pixelsWide > 0, rep.pixelsHigh > 0 {
        for y in stride(from: 0, to: rep.pixelsHigh, by: stepY) {
            for x in stride(from: 0, to: rep.pixelsWide, by: stepX) {
                if let color = rep.colorAt(x: x, y: y) {
                    colors.insert("\(color.alphaComponent)-\(color.redComponent)-\(color.greenComponent)-\(color.blueComponent)")
                }
            }
        }
    }
    return NoticeFaceBitmap(data: data, count: data?.count ?? 0, varied: colors.count > 1)
}

private struct NoticeTestPostResult: Sendable {
    var requested: Bool
    var posts: [(identifier: String, title: String, body: String, sound: Bool)]
    var authorizationRequests: [UNAuthorizationOptions]
}

@MainActor
private func noticeTestPost(
    status: UNAuthorizationStatus,
    support: NoticeSupport,
    preference: Bool,
    connected: Bool,
    screenLocked: Bool = false
) async -> NoticeTestPostResult {
    let notifier = NoticeFaceNotifier(status: status)
    let app = AppState.forSnapshot(
        notificationStatus: status,
        notifier: notifier,
        initialTunnelPairing: connected ? pairing() : nil
    )
    let face = NoticeFaceSpec(
        name: "post", connected: connected, support: support, preference: preference, status: status,
        screenLocked: screenLocked, body: "", showsSwitch: false, openEnabled: false, showsTryAgain: false,
        showsTest: false, showsAuthorized: false, screenshot: false
    )
    _ = attachNoticeFaceLoop(app, face)
    app.sendNoticeTest()
    let posts = await noticeFacePosts(notifier, count: app.noticeTestRequested ? 1 : 0)
    return NoticeTestPostResult(
        requested: app.noticeTestRequested,
        posts: posts,
        authorizationRequests: await notifier.requested
    )
}

private func noticeFacePosts(
    _ notifier: NoticeFaceNotifier,
    count: Int
) async -> [(identifier: String, title: String, body: String, sound: Bool)] {
    if count == 0 { return await notifier.posts }
    for _ in 0..<40 {
        let posts = await notifier.posts
        if posts.count >= count { return posts }
        try? await Task.sleep(nanoseconds: 25_000_000)
    }
    return await notifier.posts
}
