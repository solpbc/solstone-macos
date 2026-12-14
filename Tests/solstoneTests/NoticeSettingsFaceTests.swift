// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import Foundation
import SwiftUI
import Testing
import UpdateKit
import UserNotifications
import Vision
@testable import solstone

private let noticeFixtureID = String(repeating: "c", count: 32)
private let noticeTestID = String(repeating: "d", count: 32)
private let noticeFixtureTitle = "Fixture Notice Title"
private let noticeSettingsURL = "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=app.solstone.observer"

private actor NoticeFaceNotifier: UserNotifying {
    var status: UNAuthorizationStatus
    var allowAdd = true
    private(set) var requested: [UNAuthorizationOptions] = []
    private(set) var posts: [(identifier: String, title: String, body: String, sound: Bool)] = []

    init(status: UNAuthorizationStatus) {
        self.status = status
    }

    func setStatus(_ next: UNAuthorizationStatus) {
        status = next
    }

    func setAllowAdd(_ allow: Bool) {
        allowAdd = allow
    }

    func currentAuthorizationStatus() async -> UNAuthorizationStatus { status }

    func requestAuthorization(options: UNAuthorizationOptions) async -> Bool {
        requested.append(options)
        return false
    }

    func post(identifier: String, title: String, body: String, sound: Bool) async {
        posts.append((identifier, title, body, sound))
    }

    func addViaPresenter(identifier: String, title: String, sound: Bool) -> Bool {
        guard allowAdd else { return false }
        posts.append((identifier, title, "", sound))
        return true
    }
}

@MainActor
private final class NoticeFaceOpened {
    var paths: [String] = []
    var urls: [URL] = []
    var removedPending: [String] = []
    var removedDelivered: [String] = []
}

@MainActor
private final class NoticeFaceTransport: NoticeTransport {
    var result = NoticeHTTPResult(
        status: 200,
        body: Data(#"{"v":1,"id":"\#(noticeTestID)","requested":true}"#.utf8),
        failed: false
    )
    var sent: [URLRequest] = []
    var gets: [String] = []
    var onPost: (@MainActor () async -> Void)?
    var gate: CheckedContinuation<Void, Never>?
    var parkPost = false

    func get(_ request: URLRequest) async -> NoticeHTTPResult {
        gets.append(request.url?.path ?? "")
        return NoticeHTTPResult(status: 500, body: Data(), failed: false)
    }

    func post(_ request: URLRequest) async -> NoticeHTTPResult {
        sent.append(request)
        await onPost?()
        if parkPost {
            await withCheckedContinuation { continuation in
                gate = continuation
            }
        }
        return result
    }

    func releasePost() {
        let pending = gate
        gate = nil
        pending?.resume()
    }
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
    var press: (@MainActor () -> Void)?
}

@MainActor private var noticeFaceLastSample = ""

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
    var enableTestControl = true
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
            let opened = attachNoticeFaceLoop(app, face, notifier: notifier)
            let window = hostNoticeFace(app, opened: opened)
            defer {
                window.contentView = nil
                window.orderOut(nil)
                window.close()
            }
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
                #expect(!labels.contains(NoticeCopy.journalLocked), "\(face.name)")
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
                let historyLine = nodes.first {
                    $0.kind == "ocr" && noticeFaceTexts([$0]).contains(NoticeCopy.historyTitle)
                }
                let toggleLine = nodes.first {
                    $0.kind == "ocr" && noticeFaceTexts([$0]).contains(NoticeCopy.localToggle)
                }
                let historyFrame = try #require(historyLine?.frame, "\(face.name) history frame")
                let toggleFrame = try #require(toggleLine?.frame, "\(face.name) toggle frame")
                let isFlipped = window.contentView?.isFlipped ?? true
                if isFlipped {
                    #expect(historyFrame.midY < toggleFrame.midY, "\(face.name) history must render above switch")
                } else {
                    #expect(historyFrame.midY > toggleFrame.midY, "\(face.name) history must render above switch")
                }
            } else {
                #expect(!switchVisible, "\(face.name) switch hidden")
            }
            #expect(labels.contains(NoticeCopy.authorized) == face.showsAuthorized, "\(face.name)")
            #expect(labels.contains(NoticeCopy.testAction) == face.showsTest, "\(face.name)")
            #expect(labels.contains(NoticeCopy.tryAgain) == face.showsTryAgain, "\(face.name)")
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
                let transport = try #require(app.noticeLoop?.transport as? NoticeFaceTransport)
                let recorded = try #require(transport.sent.first)
                let key = try #require(app.noticePairingKey())
                let identifier = NoticeIdentifier.make(pairing: key, generation: "g1", id: noticeTestID)
                let click = try #require(NoticeIdentifier.parse(identifier))
                #expect(app.noticeTestRequested)
                #expect(posts.count == 1)
                #expect(transport.sent.count == 1)
                #expect(transport.gets.isEmpty)
                #expect(recorded.httpMethod == "POST")
                #expect(recorded.httpBody == NoticeRequestBuilder.localTestBody)
                #expect(recorded.url?.path == NoticeRequestBuilder.localTestPath)
                #expect(recorded.url?.host == "127.0.0.1")
                #expect(NoticeRequestBuilder.isPrepared(recorded))
                #expect(posts.first?.identifier == identifier)
                #expect(posts.first?.title == NoticeCopy.sectionTitle)
                #expect(posts.first?.body == "")
                #expect(posts.first?.sound == true)
                #expect(UserNotificationClick.route(identifier) == .notice(click))
                #expect(opened.paths == ["/app/notifications/"])
                app.openNotice(click)
                #expect(opened.paths == ["/app/notifications/", "/app/notifications/\(noticeTestID)"])
                #expect(await notifier.requested.isEmpty)
                let sent = noticeFaceNodes(window, until: NoticeCopy.testSent)
                #expect(noticeFaceTexts(sent).contains(NoticeCopy.testSent), "\(noticeFaceLastSample)")
            }
            if face.showsSwitch {
                let before = app.noticeAlertsOn
                noticeFaceToggle(window, nodes) { app.noticeAlertsOn != before }
                #expect(app.noticeAlertsOn != before, "\(face.name) \(noticeFaceLastSample)")
            }
        }
    }

    @Test @MainActor func noticeTestPostFollowsAuthorization() async throws {
        let posted = await noticeTestPost(status: .authorized, support: .ready, preference: true, connected: true)
        #expect(posted.requested)
        #expect(posted.posts.count == 1)
        #expect(posted.posts.first?.sound == true)
        let postedClick = try #require(NoticeIdentifier.parse(posted.posts.first?.identifier ?? ""))
        #expect(postedClick.id == noticeTestID)
        #expect(postedClick.generation == "g1")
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
        for support in [NoticeSupport.unsupported, .apiOnly, .journalDenied, .locked, .unknown] {
            let hidden = await noticeTestPost(status: .authorized, support: support, preference: true, connected: true)
            #expect(!hidden.requested)
            #expect(hidden.requests.isEmpty)
        }
        let covered = await noticeTestPost(
            status: .authorized, support: .ready, preference: true, connected: true, covered: true
        )
        #expect(!covered.requested)
        #expect(covered.requests.isEmpty)
        let missingGeneration = await noticeTestPost(
            status: .authorized, support: .ready, preference: true, connected: true, generation: nil
        )
        #expect(!missingGeneration.requested)
        #expect(missingGeneration.requests.isEmpty)
        let noPort = await noticeTestPost(
            status: .authorized, support: .ready, preference: true, connected: true, port: nil
        )
        #expect(!noPort.requested)
        #expect(noPort.posts.isEmpty)
        #expect(noPort.requests.isEmpty)
        let reserved = await noticeTestPost(
            status: .authorized, support: .ready, preference: true, connected: true, port: 5015
        )
        #expect(!reserved.requested)
        #expect(reserved.requests.isEmpty)
        let refused = await noticeTestPost(
            status: .authorized, support: .ready, preference: true, connected: true,
            result: NoticeHTTPResult(status: 403, body: Data(#"{"reason_code":"forbidden"}"#.utf8), failed: false)
        )
        #expect(!refused.requested)
        #expect(refused.posts.isEmpty)
        #expect(refused.requests.count == 1)
        #expect(refused.requests.first?.url?.path == NoticeRequestBuilder.localTestPath)
        let older = await noticeTestPost(
            status: .authorized, support: .ready, preference: true, connected: true,
            result: NoticeHTTPResult(status: 404, body: Data(), failed: false)
        )
        #expect(!older.requested)
        #expect(older.posts.isEmpty)
        #expect(older.requests.count == 1)
        let timedOut = await noticeTestPost(
            status: .authorized, support: .ready, preference: true, connected: true,
            result: NoticeHTTPResult(status: 0, body: Data(), failed: true)
        )
        #expect(!timedOut.requested)
        #expect(timedOut.posts.isEmpty)
        #expect(timedOut.requests.count == 1)
        let fractional = await noticeTestPost(
            status: .authorized, support: .ready, preference: true, connected: true,
            result: NoticeHTTPResult(
                status: 200,
                body: Data(#"{"v":1.0,"id":"\#(noticeTestID)","requested":true}"#.utf8),
                failed: false
            )
        )
        #expect(!fractional.requested)
        #expect(fractional.posts.isEmpty)
        #expect(fractional.requests.count == 1)
        let moved = await noticeTestPost(
            status: .authorized, support: .ready, preference: true, connected: true,
            onPost: { app, _ in app.noticeLoop?.engine.pairing = "other:pair" }
        )
        #expect(!moved.requested)
        #expect(moved.posts.isEmpty)
        #expect(moved.requests.count == 1)
        #expect(moved.requests.first?.httpBody == NoticeRequestBuilder.localTestBody)
        #expect(posted.requests.count == 1)
        #expect(posted.requests.first?.url?.path != "/api/push/test")
        let quietClick = try #require(NoticeIdentifier.parse(quiet.posts.first?.identifier ?? ""))
        #expect(quietClick.id == noticeTestID)
        #expect(userNotificationPresentationOptions(for: quiet.posts.first?.identifier ?? "", authorization: .provisional) == [.list])

        // Landing default keeps the local test button hidden until backed on the journal main branch.
        let defaultNotifier = NoticeFaceNotifier(status: .authorized)
        let defaultApp = AppState.forSnapshot(
            notificationStatus: .authorized,
            notifier: defaultNotifier,
            initialTunnelPairing: pairing()
        )
        let defaultFace = NoticeFaceSpec(
            name: "landing-default", connected: true, support: .ready, preference: true, status: .authorized,
            body: NoticeCopy.readyBody, showsSwitch: true, openEnabled: true, showsTryAgain: false,
            showsTest: false, showsAuthorized: true, screenshot: false, enableTestControl: false
        )
        _ = attachNoticeFaceLoop(defaultApp, defaultFace, notifier: defaultNotifier)
        #expect(!defaultApp.noticeTestControlEnabled)
        #expect(!defaultApp.noticeTestControlVisible)
        defaultApp.sendNoticeTest()
        try? await Task.sleep(for: .milliseconds(50))
        let defaultTransport = try #require(defaultApp.noticeLoop?.transport as? NoticeFaceTransport)
        #expect(defaultTransport.sent.isEmpty)
        #expect(await defaultNotifier.posts.isEmpty)
        #expect(!defaultApp.noticeTestRequested)

        // Live authorization recheck mid-POST refuses to post when permission drops to denied.
        let revokedAuth = await noticeTestPost(
            status: .authorized, support: .ready, preference: true, connected: true,
            onPost: { _, notifier in
                await notifier.setStatus(.denied)
            }
        )
        #expect(!revokedAuth.requested)
        #expect(revokedAuth.posts.isEmpty)
        #expect(revokedAuth.requests.count == 1)

        // Rejected OS add does not mark outstanding or claim test requested.
        let rejectedAdd = await noticeTestPost(
            status: .authorized, support: .ready, preference: true, connected: true,
            allowAdd: false
        )
        #expect(!rejectedAdd.requested)
        #expect(rejectedAdd.posts.isEmpty)
        #expect(rejectedAdd.requests.count == 1)

        // Double click while the local POST is in flight sends only one request and one local post,
        // records the test id as outstanding, and withdraws it when alerts are turned off.
        let doubleNotifier = NoticeFaceNotifier(status: .authorized)
        let doubleApp = AppState.forSnapshot(
            notificationStatus: .authorized,
            notifier: doubleNotifier,
            initialTunnelPairing: pairing()
        )
        let doubleFace = NoticeFaceSpec(
            name: "double", connected: true, support: .ready, preference: true, status: .authorized,
            body: NoticeCopy.readyBody, showsSwitch: true, openEnabled: true, showsTryAgain: false,
            showsTest: true, showsAuthorized: true, screenshot: false
        )
        let doubleOpened = attachNoticeFaceLoop(doubleApp, doubleFace, notifier: doubleNotifier)
        let doubleTransport = try #require(doubleApp.noticeLoop?.transport as? NoticeFaceTransport)
        doubleTransport.parkPost = true
        doubleApp.sendNoticeTest()
        doubleApp.sendNoticeTest()
        for _ in 0..<20 where doubleTransport.gate == nil {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(doubleTransport.sent.count == 1)
        doubleTransport.releasePost()
        await noticeTestSettle(doubleApp, doubleNotifier)
        #expect(doubleTransport.sent.count == 1)
        #expect(await doubleNotifier.posts.count == 1)
        #expect(doubleApp.noticeTestRequested)
        #expect(doubleApp.noticeLoop?.engine.memory[noticeTestID]?.outstanding == true)
        // A second attempt that fails clears noticeTestRequested rather than showing stale confirmation.
        doubleTransport.result = NoticeHTTPResult(status: 500, body: Data(), failed: false)
        doubleApp.sendNoticeTest()
        for _ in 0..<20 where doubleTransport.sent.count < 2 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(!doubleApp.noticeTestRequested)
        let doubleKey = try #require(doubleApp.noticePairingKey())
        let doubleID = NoticeIdentifier.make(pairing: doubleKey, generation: "g1", id: noticeTestID)
        doubleApp.setNoticeAlerts(false)
        #expect(doubleOpened.removedPending.contains(doubleID))
        #expect(doubleOpened.removedDelivered.contains(doubleID))
        #expect(doubleApp.noticeLoop?.engine.memory[noticeTestID]?.outstanding != true)
    }

    @Test @MainActor func settingsNotificationHistoryShowsPendingUpdatesReactivelyAndMarksReadOnlyOnExplicitAction() async throws {
        let stored = pairing(instanceID: "inst-ui-pending", fingerprint: "fp-ui-pending")
        let scope = PairingCredentialRevision(from: stored).revision
        let markStore = InMemoryJournalMarkConfirmationStore(
            confirmedJournal: journalMarkConfirmationIdentity(for: stored),
            settled: true
        )
        let notifier = NoticeFaceNotifier(status: .authorized)
        let app = AppState.forSnapshot(
            notificationStatus: .authorized,
            notifier: notifier,
            initialTunnelPairing: stored,
            journalMarkConfirmationStore: markStore
        )
        let face = NoticeFaceSpec(
            name: "ready-pending", connected: true, support: .ready, preference: true, status: .authorized,
            body: NoticeCopy.readyBody, showsSwitch: true, openEnabled: true, showsTryAgain: false,
            showsTest: false, showsAuthorized: true, screenshot: false, enableTestControl: false
        )
        let opened = attachNoticeFaceLoop(app, face, notifier: notifier)
        app.wireNoticeLoop(try #require(app.noticeLoop))
        app.noticeLoop?.engine.support = .ready
        app.noticeLoop?.engine.pairing = app.noticePairingKey() ?? ""
        app.noticeLoop?.engine.generation = "g1"
        app.noticeLoop?.engine.preference = true
        app.noticeLoop?.engine.permission = .authorized

        app.recordUpdateAnnouncementForDeviceHistory(
            version: "10.1.0",
            at: Date(timeIntervalSince1970: 1_765_200_000)
        )
        let entry = try #require(app.unsyncedDeviceNotices.first)

        let window = hostNoticeFace(app, opened: opened)
        defer {
            window.contentView = nil
            window.orderOut(nil)
            window.close()
        }

        // Passive Settings render exposes the recoverable updates action and MUST leave read == false.
        let nodes = noticeFaceNodes(window, until: NoticeCopy.openUpdates)
        let updateButtons = noticeFaceControls(NoticeCopy.openUpdates, nodes)
        #expect(!updateButtons.isEmpty)
        #expect(app.unsyncedDeviceNotices.first?.read == false)

        // Pressing the row's updates link marks that specific entry read and navigates away to Updates.
        noticeFacePress(updateButtons)
        #expect(app.unsyncedDeviceNotices.first(where: { $0.eventID == entry.eventID })?.read == true)
        var navigatedAway = false
        for _ in 0..<8 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            if noticeFaceControls(NoticeCopy.openHistory, noticeFaceCollect(window)).isEmpty {
                navigatedAway = true
                break
            }
        }
        #expect(navigatedAway)

        // When Settings is rendered while locked or covered, pending rows stay hidden.
        app.noticeLoop?.engine.screenLocked = true
        let lockedWindow = hostNoticeFace(app, opened: opened)
        defer {
            lockedWindow.contentView = nil
            lockedWindow.orderOut(nil)
            lockedWindow.close()
        }
        #expect(noticeFaceControls(NoticeCopy.openUpdates, noticeFaceRead(lockedWindow)).isEmpty)

        app.noticeLoop?.engine.screenLocked = false
        app.noticeLoop?.engine.covered = true
        let coveredWindow = hostNoticeFace(app, opened: opened)
        defer {
            coveredWindow.contentView = nil
            coveredWindow.orderOut(nil)
            coveredWindow.close()
        }
        #expect(noticeFaceControls(NoticeCopy.openUpdates, noticeFaceRead(coveredWindow)).isEmpty)

        // Reactivity: open Settings shows the pending updates action, shows try again while paused on .ready,
        // and drops the row automatically once settled (200).
        app.noticeLoop?.engine.covered = false
        let liveWindow = hostNoticeFace(app, opened: opened)
        defer {
            liveWindow.contentView = nil
            liveWindow.orderOut(nil)
            liveWindow.close()
        }
        #expect(!noticeFaceControls(NoticeCopy.openUpdates, noticeFaceNodes(liveWindow, until: NoticeCopy.openUpdates)).isEmpty)

        // While device-history flush is paused on a .ready journal (404), try again appears and triggers retry().
        if let transport = app.noticeLoop?.transport as? NoticeFaceTransport {
            transport.result = NoticeHTTPResult(status: 404, body: Data(), failed: false)
        }
        app.noticeLoop?.port = { 9 }
        app.noticeLoop?.deviceHistoryPort = { 44129 }
        app.noticeLoop?.engine.support = .ready
        app.noticeLoop?.engine.needsSnapshot = false
        app.noticeLoop?.engine.generation = "g1"
        app.noticeLoop?.engine.cursor = nil
        _ = await app.noticeLoop?.step(sleep: false)
        #expect(app.noticeDoor.support == .ready)
        #expect(!app.noticeDoor.showsRetry)
        #expect(app.noticeLoop?.deviceHistoryUnsupported == true)
        #expect(app.deviceHistoryNeedsRetry)
        let blockedNodes = noticeFaceNodes(liveWindow, until: NoticeCopy.tryAgain)
        #expect(!noticeFaceControls(NoticeCopy.tryAgain, blockedNodes).isEmpty)
        noticeFacePress(noticeFaceControls(NoticeCopy.tryAgain, blockedNodes))
        #expect(app.noticeLoop?.deviceHistoryUnsupported == false)

        // Complete the entry and verify the hosted Settings view reactively clears the row.
        app.noticeDeviceHistory.completePost(
            eventID: entry.eventID,
            sentRead: true,
            pairingScope: scope,
            outcome: .settled200
        )
        #expect(app.unsyncedDeviceNotices.isEmpty)
        var stillShowing = true
        for _ in 0..<8 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            if noticeFaceControls(NoticeCopy.openUpdates, noticeFaceRead(liveWindow)).isEmpty {
                stillShowing = false
                break
            }
        }
        #expect(!stillShowing)

        // Negative twin: unverified pairing (unconfirmed mark) hides pending rows.
        let unverifiedStore = InMemoryNoticeDeviceHistoryStore(
            snapshot: NoticeDeviceHistorySnapshot(
                lastHandledAnnouncedVersion: "10.2.0",
                pending: [
                    PendingDeviceNotice(
                        eventID: String(repeating: "e", count: 32),
                        kind: "mac_update",
                        at: "2025-12-06T12:00:00Z",
                        read: false,
                        version: "10.2.0",
                        pairingScope: scope
                    ),
                ]
            )
        )
        let unverifiedApp = AppState.forSnapshot(
            notificationStatus: .authorized,
            notifier: notifier,
            initialTunnelPairing: stored,
            journalMarkConfirmationStore: InMemoryJournalMarkConfirmationStore(confirmedJournal: nil, settled: true),
            noticeDeviceHistoryStore: unverifiedStore
        )
        let unverifiedOpened = attachNoticeFaceLoop(unverifiedApp, face, notifier: notifier)
        let unverifiedWindow = hostNoticeFace(unverifiedApp, opened: unverifiedOpened)
        defer {
            unverifiedWindow.contentView = nil
            unverifiedWindow.orderOut(nil)
            unverifiedWindow.close()
        }
        #expect(noticeFaceControls(NoticeCopy.openUpdates, noticeFaceRead(unverifiedWindow)).isEmpty)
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
        NoticeCopy.journalLocked,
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
            body: NoticeCopy.journalLocked, showsSwitch: true, openEnabled: false, showsTryAgain: true, showsTest: false,
            showsAuthorized: true, screenshot: true,
            extra: [NoticeCopy.journalLocked, NoticeCopy.tryAgain],
            absent: commonAbsent.filter { $0 != NoticeCopy.journalLocked } + [ready]
        ),
        NoticeFaceSpec(
            name: "covered", connected: true, support: .ready, preference: true, status: .authorized,
            covered: true,
            body: ready, showsSwitch: true, openEnabled: false, showsTryAgain: false, showsTest: false,
            showsAuthorized: true, screenshot: false,
            absent: commonAbsent
        ),
        NoticeFaceSpec(
            name: "unsupported", connected: true, support: .unsupported, preference: true, status: .authorized,
            body: NoticeCopy.olderJournal, showsSwitch: true, openEnabled: false, showsTryAgain: true, showsTest: false,
            showsAuthorized: true, screenshot: false,
            extra: [NoticeCopy.tryAgain],
            absent: commonAbsent.filter { $0 != NoticeCopy.olderJournal } + [ready]
        ),
        NoticeFaceSpec(
            name: "api-only", connected: true, support: .apiOnly, preference: true, status: .authorized,
            body: NoticeCopy.apiOnly, showsSwitch: true, openEnabled: false, showsTryAgain: true, showsTest: false,
            showsAuthorized: true, screenshot: false,
            absent: commonAbsent.filter { $0 != NoticeCopy.apiOnly } + [NoticeCopy.notReady, ready]
        ),
        NoticeFaceSpec(
            name: "journal-denied", connected: true, support: .journalDenied, preference: true, status: .authorized,
            body: NoticeCopy.notReady, showsSwitch: true, openEnabled: false, showsTryAgain: true, showsTest: false,
            showsAuthorized: true, screenshot: false,
            absent: commonAbsent.filter { $0 != NoticeCopy.notReady } + [NoticeCopy.apiOnly, ready]
        ),
    ]
}

@MainActor
private func attachNoticeFaceLoop(
    _ app: AppState,
    _ face: NoticeFaceSpec,
    notifier: NoticeFaceNotifier
) -> NoticeFaceOpened {
    let key = app.noticePairingKey() ?? ""
    let store = InMemoryNoticePreferenceStore()
    if !key.isEmpty {
        store.set(face.preference, pairing: key)
    }
    let opened = NoticeFaceOpened()
    let loop = NoticeLoop(
        preferences: store,
        presenter: NoticePresenter(
            add: { identifier, title, sound in
                await notifier.addViaPresenter(identifier: identifier, title: title, sound: sound)
            },
            removePending: { ids in opened.removedPending.append(contentsOf: ids) },
            removeDelivered: { ids in opened.removedDelivered.append(contentsOf: ids) },
            ownIdentifiers: { [] }
        ),
        transport: NoticeFaceTransport()
    )
    loop.engine.pairing = key
    loop.engine.generation = "g1"
    loop.port = { 9 }
    loop.engine.support = face.support
    loop.engine.preference = face.preference
    loop.engine.permission = NoticePermission(status: face.status)
    loop.engine.screenLocked = face.screenLocked
    loop.engine.covered = face.covered
    loop.engine.history = [noticeFixtureID]
    loop.engine.titles[noticeFixtureID] = noticeFixtureTitle
    loop.open = { opened.paths.append($0.path) }
    loop.pairing = { key.isEmpty ? nil : key }
    app.noticeTestControlEnabled = face.enableTestControl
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
        initialStorageUsedMB: 0,
        initialLocalDiscoveryCompleted: true,
        freshFlow: FreshJournalFlow(dependencies: .inert()),
        localIdentityFetch: { _ in .absent },
        onDiskJournalDiscovery: { .none },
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
    var nodes = noticeFaceCollect(window)
    var tries = 0
    while tries < 4 && !noticeFaceTexts(nodes).contains(needle) {
        tries += 1
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        nodes = noticeFaceCollect(window)
    }
    return nodes
}

@MainActor
private func noticeFaceRead(_ window: NSWindow) -> [NoticeFaceNode] {
    noticeFaceNodes(window, until: NoticeCopy.historyTitle)
}

private struct NoticeFaceLabels: Equatable {
    var lines: Set<String>
    var blob: String
    var looseLines: Set<String>
    var looseBlob: String

    var isEmpty: Bool { lines.isEmpty }

    func contains(_ needle: String) -> Bool {
        let folded = noticeFaceFold(needle)
        if folded.isEmpty { return false }
        if lines.contains(folded) { return true }
        let loose = noticeFaceLoose(folded)
        if folded.count < 24 { return looseLines.contains(loose) }
        return blob.contains(folded) || looseBlob.contains(loose)
    }
}

private struct NoticeFaceLine {
    var text: String
    var frame: NSRect
}

private struct NoticeFaceControl {
    var control: NSControl
    var frame: NSRect
    var enabled: Bool
    var switchLike: Bool
    var kind: String
}

@MainActor
private func noticeFaceCollect(_ window: NSWindow) -> [NoticeFaceNode] {
    guard let view = window.contentView else {
        noticeFaceLastSample = "ocr=no-view"
        return []
    }
    view.layoutSubtreeIfNeeded()
    let recognized = noticeFaceRecognize(view)
    var nodes = recognized.lines.map { line in
        NoticeFaceNode(
            label: line.text,
            title: "",
            value: "",
            identifier: "",
            enabled: nil,
            frame: line.frame,
            kind: "ocr",
            press: nil
        )
    }
    let buttons = noticeFaceButtons(in: view)
    var used = Set<Int>()
    for button in buttons {
        var best: (index: Int, area: CGFloat)?
        for (index, line) in recognized.lines.enumerated() where !used.contains(index) {
            let area = noticeFaceOverlap(button.frame, line.frame)
            if area > 0, best == nil || area > best!.area {
                best = (index, area)
            }
        }
        var label = ""
        if let best {
            used.insert(best.index)
            label = recognized.lines[best.index].text
        }
        let target = button.control
        nodes.append(NoticeFaceNode(
            label: label,
            title: "",
            value: "",
            identifier: "",
            enabled: button.enabled,
            controlsSwitch: button.switchLike,
            frame: button.frame,
            kind: button.kind,
            press: { target.performClick(nil) }
        ))
    }
    let preview = recognized.lines.prefix(8).map { noticeFaceClip($0.text) }.joined(separator: " | ")
    let buttonPreview = buttons.prefix(8).map { noticeFaceRect($0.frame) }.joined(separator: ";")
    let toggleHit = noticeFaceToggleHit(view, recognized.lines)
    noticeFaceLastSample = "ocr=\(recognized.lines.count) buttons=\(buttons.count) [\(buttonPreview)] hit=\(toggleHit) flipped=\(view.isFlipped) \(recognized.note) \(preview)"
    return nodes
}

@MainActor
private func noticeFaceRecognize(_ view: NSView) -> (lines: [NoticeFaceLine], note: String) {
    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
        return ([], "no-rep")
    }
    view.cacheDisplay(in: view.bounds, to: rep)
    guard let image = rep.cgImage else { return ([], "no-cg") }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    let handler = VNImageRequestHandler(cgImage: image, options: [:])
    do {
        try handler.perform([request])
    } catch {
        return ([], "err")
    }
    let width = view.bounds.width
    let height = view.bounds.height
    guard width > 1, height > 1 else { return ([], "no-bounds") }
    var lines: [NoticeFaceLine] = []
    for observation in request.results ?? [] {
        guard let candidate = observation.topCandidates(1).first else { continue }
        let raw = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty { continue }
        let box = observation.boundingBox
        let rect = NSRect(
            x: box.minX * width,
            y: view.isFlipped ? (1 - box.maxY) * height : box.minY * height,
            width: box.width * width,
            height: box.height * height
        )
        if rect.width < 2 || rect.height < 2 { continue }
        lines.append(NoticeFaceLine(text: raw, frame: rect))
    }
    lines.sort { lhs, rhs in
        if abs(lhs.frame.midY - rhs.frame.midY) > 6 {
            return view.isFlipped ? lhs.frame.midY < rhs.frame.midY : lhs.frame.midY > rhs.frame.midY
        }
        return lhs.frame.minX < rhs.frame.minX
    }
    return (lines, "ok")
}

@MainActor
private func noticeFaceButtons(in root: NSView) -> [NoticeFaceControl] {
    var found: [NoticeFaceControl] = []
    func walk(_ view: NSView) {
        if let button = view as? NSButton {
            let frame = button.convert(button.bounds, to: root)
            if noticeFaceControlFrame(frame) {
                found.append(NoticeFaceControl(
                    control: button,
                    frame: frame,
                    enabled: button.isEnabled,
                    switchLike: false,
                    kind: String(describing: type(of: button))
                ))
            }
        } else if let toggle = view as? NSSwitch {
            let frame = toggle.convert(toggle.bounds, to: root)
            if noticeFaceControlFrame(frame) {
                found.append(NoticeFaceControl(
                    control: toggle,
                    frame: frame,
                    enabled: toggle.isEnabled,
                    switchLike: true,
                    kind: "NSSwitch"
                ))
            }
        }
        for subview in view.subviews { walk(subview) }
    }
    walk(root)
    return found
}

@MainActor
private func noticeFaceToggleHit(_ view: NSView, _ lines: [NoticeFaceLine]) -> String {
    guard let line = lines.first(where: { noticeFaceTexts([NoticeFaceNode(label: $0.text, title: "", value: "", identifier: "", enabled: nil, press: nil)]).contains(NoticeCopy.localToggle) }) else {
        return "none"
    }
    let points = [
        NSPoint(x: line.frame.midX, y: line.frame.midY),
        NSPoint(x: max(line.frame.minX - 24, 1), y: line.frame.midY),
    ]
    return points.map { noticeFaceHitChain(view, $0) }.joined(separator: " || ")
}

@MainActor
private func noticeFaceHitChain(_ view: NSView, _ point: NSPoint) -> String {
    let local = view.superview?.convert(point, from: view) ?? point
    var hit = view.hitTest(local)
    var names: [String] = []
    var hops = 0
    while let current = hit, hops < 5 {
        names.append(String(describing: type(of: current)))
        hit = current.superview
        hops += 1
    }
    if names.isEmpty { return "miss" }
    return names.joined(separator: ">")
}

private func noticeFaceTexts(_ nodes: [NoticeFaceNode]) -> NoticeFaceLabels {
    var lines = Set<String>()
    var looseLines = Set<String>()
    var ordered: [String] = []
    for node in nodes {
        let folded = noticeFaceFold(node.label)
        guard !folded.isEmpty else { continue }
        if lines.insert(folded).inserted {
            ordered.append(folded)
            looseLines.insert(noticeFaceLoose(folded))
        }
    }
    return NoticeFaceLabels(
        lines: lines,
        blob: ordered.joined(separator: " "),
        looseLines: looseLines,
        looseBlob: ordered.map(noticeFaceLoose).joined(separator: " ")
    )
}

private func noticeFaceFold(_ raw: String) -> String {
    var scalars: [Character] = []
    var space = false
    for character in raw.lowercased() {
        let mapped: Character
        switch character {
        case "’", "‘", "`":
            mapped = "'"
        case "›", "»":
            mapped = ">"
        default:
            mapped = character
        }
        if mapped == " " || mapped == "\n" || mapped == "\t" {
            space = true
            continue
        }
        let kept = mapped.isLetter || mapped.isNumber || mapped == "'" || mapped == ">"
        if !kept { continue }
        if space, !scalars.isEmpty { scalars.append(" ") }
        space = false
        scalars.append(mapped)
    }
    return String(scalars)
}

private func noticeFaceLoose(_ folded: String) -> String {
    var scalars: [Character] = []
    var space = false
    for character in folded {
        if character == " " {
            space = true
            continue
        }
        guard character.isLetter || character.isNumber else { continue }
        if space, !scalars.isEmpty { scalars.append(" ") }
        space = false
        scalars.append(character)
    }
    return String(scalars)
}

@MainActor
private func noticeFacePress(_ nodes: [NoticeFaceNode]) {
    let candidates = nodes.filter { $0.press != nil }
    let chosen = candidates.first { $0.enabled == true } ?? candidates.first
    chosen?.press?()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
}

private func noticeFaceControls(_ label: String, _ nodes: [NoticeFaceNode]) -> [NoticeFaceNode] {
    let direct = nodes.filter { $0.press != nil && noticeFaceTexts([$0]).contains(label) }
    if !direct.isEmpty { return direct }
    let texts = nodes.filter { $0.press == nil && $0.kind == "ocr" && noticeFaceTexts([$0]).contains(label) && noticeFaceControlFrame($0.frame) }
    let pressable = nodes.filter { $0.press != nil && noticeFaceControlFrame($0.frame) }
    var found: [NoticeFaceNode] = []
    for text in texts {
        let expanded = text.frame.insetBy(dx: -12, dy: -8)
        let hits = pressable.filter { noticeFaceOverlap($0.frame, expanded) > 0 }
        if let match = hits.min(by: { lhs, rhs in
            let left = noticeFaceOverlap(lhs.frame, text.frame)
            let right = noticeFaceOverlap(rhs.frame, text.frame)
            if left != right { return left > right }
            return noticeFaceDistance(lhs.frame, text.frame) < noticeFaceDistance(rhs.frame, text.frame)
        }) {
            found.append(match)
        }
    }
    return found
}

@MainActor
private func noticeFaceToggle(_ window: NSWindow, _ nodes: [NoticeFaceNode], changed: () -> Bool) {
    guard let text = nodes.first(where: { $0.kind == "ocr" && noticeFaceTexts([$0]).contains(NoticeCopy.localToggle) && $0.frame.width > 1 }) else {
        return
    }
    noticeFaceClick(window, NSPoint(x: max(text.frame.minX - 18, 2), y: text.frame.midY))
    if changed() { return }
    noticeFaceClick(window, NSPoint(x: text.frame.midX, y: text.frame.midY))
}

@MainActor
private func noticeFaceClick(_ window: NSWindow, _ point: NSPoint) {
    guard let content = window.contentView else { return }
    let location = content.convert(point, to: nil)
    func event(_ type: NSEvent.EventType) -> NSEvent? {
        NSEvent.mouseEvent(
            with: type,
            location: location,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        )
    }
    window.orderBack(nil)
    if let down = event(.leftMouseDown) { window.sendEvent(down) }
    if let up = event(.leftMouseUp) { window.sendEvent(up) }
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    window.orderOut(nil)
}

private func noticeFaceControlFrame(_ frame: NSRect) -> Bool {
    frame.width > 1 && frame.height > 1 && frame.width < 790 && frame.height < 120
}

private func noticeFaceOverlap(_ a: NSRect, _ b: NSRect) -> CGFloat {
    let hit = a.intersection(b)
    if hit.isNull || hit.isEmpty { return 0 }
    return hit.width * hit.height
}

private func noticeFaceDistance(_ a: NSRect, _ b: NSRect) -> CGFloat {
    let dx = a.midX - b.midX
    let dy = a.midY - b.midY
    return (dx * dx + dy * dy).squareRoot()
}

private func noticeFaceClip(_ text: String) -> String {
    let flat = text.replacingOccurrences(of: "\n", with: " ")
    if flat.count <= 70 { return flat }
    return String(flat.prefix(70))
}

private func noticeFaceRect(_ frame: NSRect) -> String {
    "\(Int(frame.minX)),\(Int(frame.minY)),\(Int(frame.width)),\(Int(frame.height))"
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
    var requests: [URLRequest]
}

@MainActor
private func noticeTestPost(
    status: UNAuthorizationStatus,
    support: NoticeSupport,
    preference: Bool,
    connected: Bool,
    screenLocked: Bool = false,
    covered: Bool = false,
    generation: String? = "g1",
    port: Int? = 9,
    result: NoticeHTTPResult? = nil,
    allowAdd: Bool = true,
    onPost: (@MainActor (AppState, NoticeFaceNotifier) async -> Void)? = nil
) async -> NoticeTestPostResult {
    let notifier = NoticeFaceNotifier(status: status)
    await notifier.setAllowAdd(allowAdd)
    let app = AppState.forSnapshot(
        notificationStatus: status,
        notifier: notifier,
        initialTunnelPairing: connected ? pairing() : nil
    )
    let face = NoticeFaceSpec(
        name: "post", connected: connected, support: support, preference: preference, status: status,
        screenLocked: screenLocked, covered: covered, body: "", showsSwitch: false, openEnabled: false,
        showsTryAgain: false, showsTest: false, showsAuthorized: false, screenshot: false
    )
    _ = attachNoticeFaceLoop(app, face, notifier: notifier)
    app.noticeLoop?.engine.generation = generation
    app.noticeLoop?.port = { port }
    if let transport = app.noticeLoop?.transport as? NoticeFaceTransport {
        if let result { transport.result = result }
        transport.onPost = { await onPost?(app, notifier) }
    }
    let visible = app.noticeTestControlVisible
    app.sendNoticeTest()
    if visible {
        await noticeTestSettle(app, notifier)
    }
    let transport = app.noticeLoop?.transport as? NoticeFaceTransport
    return NoticeTestPostResult(
        requested: app.noticeTestRequested,
        posts: await notifier.posts,
        authorizationRequests: await notifier.requested,
        requests: transport?.sent ?? []
    )
}

@MainActor
private func noticeTestSettle(_ app: AppState, _ notifier: NoticeFaceNotifier) async {
    let transport = app.noticeLoop?.transport as? NoticeFaceTransport
    for _ in 0..<40 {
        if await notifier.posts.count >= 1 { return }
        if let transport, !transport.sent.isEmpty, !app.noticeTestRequested {
            try? await Task.sleep(nanoseconds: 20_000_000)
            if await notifier.posts.isEmpty, !app.noticeTestRequested { return }
        }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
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
