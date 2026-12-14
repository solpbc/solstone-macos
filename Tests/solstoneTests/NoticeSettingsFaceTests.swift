// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import Foundation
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
    var press: (() -> Void)?
}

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
            #expect(!labels.isEmpty, "\(face.name) accessibility tree")
            #expect(labels.contains(NoticeCopy.historyTitle), "\(face.name)")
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
            let toggles = nodes.filter { $0.label == NoticeCopy.localToggle || $0.title == NoticeCopy.localToggle }
            if face.showsSwitch {
                #expect(toggles.contains { $0.enabled == true }, "\(face.name) switch")
            } else {
                #expect(toggles.isEmpty, "\(face.name) switch hidden")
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
            let opens = nodes.filter { $0.label == NoticeCopy.openHistory || $0.title == NoticeCopy.openHistory }
            #expect(!opens.isEmpty, "\(face.name)")
            if face.openEnabled {
                #expect(opens.contains { $0.enabled == true }, "\(face.name)")
                noticeFacePress(opens)
                #expect(opened.paths == ["/app/notifications/"], "\(face.name)")
            } else {
                #expect(opens.allSatisfy { $0.enabled != true }, "\(face.name)")
                noticeFacePress(opens)
                #expect(opened.paths.isEmpty, "\(face.name)")
            }
            if face.denied {
                let before = labels
                noticeFacePress(nodes.filter { $0.label == NoticeCopy.deniedAction || $0.title == NoticeCopy.deniedAction })
                #expect(opened.urls.map(\.absoluteString) == [noticeSettingsURL], "\(face.name)")
                #expect(noticeFaceTexts(collectNoticeFaceNodes(window)) == before, "\(face.name)")
            }
            if face.name == "ready-on" {
                noticeFacePress(nodes.filter { $0.label == NoticeCopy.testAction || $0.title == NoticeCopy.testAction })
                let posts = await noticeFacePosts(notifier, count: 1)
                #expect(app.noticeTestRequested)
                #expect(posts.count == 1)
                #expect(posts.first?.identifier == NoticeTestIdentifier.value)
                #expect(posts.first?.title == NoticeCopy.sectionTitle)
                #expect(posts.first?.body == "")
                #expect(posts.first?.sound == true)
                #expect(await notifier.requested.isEmpty)
                let sent = noticeFaceNodes(window, until: NoticeCopy.testSent)
                #expect(noticeFaceTexts(sent).contains(NoticeCopy.testSent))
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
    window.orderFrontRegardless()
    hosting.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    return window
}

@MainActor
private func noticeFaceNodes(_ window: NSWindow, until needle: String) -> [NoticeFaceNode] {
    var nodes = collectNoticeFaceNodes(window)
    for _ in 0..<20 where !noticeFaceTexts(nodes).contains(needle) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        nodes = collectNoticeFaceNodes(window)
    }
    return nodes
}

@MainActor
private func collectNoticeFaceNodes(_ window: NSWindow) -> [NoticeFaceNode] {
    var nodes: [NoticeFaceNode] = []
    var visited = Set<ObjectIdentifier>()
    func visit(_ object: AnyObject) {
        let identity = ObjectIdentifier(object)
        if visited.contains(identity) { return }
        visited.insert(identity)
        let button = object as? NSButton
        let control = object as? NSControl
        let view = object as? NSView
        let element = object as? NSAccessibilityElement
        let label = view?.accessibilityLabel() ?? element?.accessibilityLabel() ?? ""
        let title = button?.title ?? view?.accessibilityTitle() ?? element?.accessibilityTitle() ?? ""
        let value = (view?.accessibilityValue() as? String) ?? (element?.accessibilityValue() as? String) ?? ""
        let identifier = view?.accessibilityIdentifier() ?? element?.accessibilityIdentifier() ?? ""
        let enabled = control?.isEnabled
        let press: (() -> Void)? = button.map { item in { item.performClick(nil) } }
            ?? element.map { item in { _ = item.accessibilityPerformPress() } }
        if !label.isEmpty || !title.isEmpty || !value.isEmpty || !identifier.isEmpty || press != nil {
            nodes.append(NoticeFaceNode(
                label: label, title: title, value: value, identifier: identifier, enabled: enabled, press: press
            ))
        }
        if let view {
            for subview in view.subviews { visit(subview) }
        }
        let children = view?.accessibilityChildren() ?? element?.accessibilityChildren() ?? []
        for child in children { visit(child as AnyObject) }
    }
    if let content = window.contentView { visit(content) }
    return nodes
}

private func noticeFaceTexts(_ nodes: [NoticeFaceNode]) -> Set<String> {
    var texts: Set<String> = []
    for node in nodes {
        if !node.label.isEmpty { texts.insert(node.label) }
        if !node.title.isEmpty { texts.insert(node.title) }
        if !node.value.isEmpty { texts.insert(node.value) }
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
