// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Testing
import UserNotifications
@testable import solstone

@Suite("Update notification routing")
struct UpdateNotificationRoutingTests {
    @Test func identifierDestinationRoutesUpdateNamespaceWithoutAppKit() {
        let updateIdentifier = UpdateNotificationIdentifier.make(version: "1.3.9")

        #expect(UpdateNotificationIdentifier.isUpdateNotification(updateIdentifier))
        #expect(!UpdateNotificationIdentifier.isUpdateNotification("req-1"))
    }

    @Test func willPresentOptionsRouteUpdateAndOtherIdentifiers() throws {
        let notice = NoticeIdentifier.make(pairing: "pairing", generation: "g1", id: String(repeating: "a", count: 32))
        let retired = "app.solstone.observer.settings-test"
        #expect(userNotificationPresentationOptions(
            for: UpdateNotificationIdentifier.make(version: "1.3.9")
        ) == [.list])
        #expect(userNotificationPresentationOptions(for: notice) == [.banner, .list, .sound])
        #expect(userNotificationPresentationOptions(for: notice, authorization: .provisional) == [.list])
        #expect(userNotificationPresentationOptions(for: notice, authorization: .denied) == [])
        #expect(userNotificationPresentationOptions(for: notice, authorization: .notDetermined) == [])
        #expect(userNotificationPresentationOptions(for: retired) == [])
        #expect(userNotificationPresentationOptions(for: retired, authorization: .provisional) == [])
        let other = try #require(UNAuthorizationStatus(rawValue: 4))
        #expect(userNotificationPresentationOptions(for: notice, authorization: other) == [])
        #expect(userNotificationPresentationOptions(for: retired, authorization: other) == [])
        #expect(userNotificationPresentationOptions(for: "req-1") == [])
        #expect(userNotificationPresentationOptions(for: "req-1", authorization: .provisional) == [])
        #expect(!NoticeIdentifier.isOwn(retired))
        #expect(!NoticeIdentifier.isNotice(retired))
        #expect(UserNotificationClick.route(retired) == .ignored)
    }
}
