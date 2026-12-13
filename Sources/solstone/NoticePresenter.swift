// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import UserNotifications

/// Posts and removes only this presenter's own identifiers.
/// A rejected add is reported. Removal covers both pending and delivered.
@MainActor
struct NoticePresenter {
    var add: (String, String) async -> Bool
    var removePending: ([String]) -> Void
    var removeDelivered: ([String]) -> Void

    static func live() -> NoticePresenter {
        NoticePresenter(
            add: { identifier, title in
                let content = UNMutableNotificationContent()
                content.title = title
                content.body = ""
                let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
                do {
                    try await UNUserNotificationCenter.current().add(request)
                    return true
                } catch {
                    return false
                }
            },
            removePending: { identifiers in
                UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
            },
            removeDelivered: { identifiers in
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: identifiers)
            }
        )
    }

    func post(pairing: String, id: String, title: String) async -> Bool {
        let identifier = NoticeIdentifier.make(pairing: pairing, id: id)
        guard NoticeIdentifier.isNotice(identifier) else { return false }
        return await add(identifier, title.isEmpty ? NoticeCopy.history : title)
    }

    func remove(pairing: String, ids: [String]) {
        let identifiers = ids
            .map { NoticeIdentifier.make(pairing: pairing, id: $0) }
            .filter(NoticeIdentifier.isNotice)
        guard !identifiers.isEmpty else { return }
        removePending(identifiers)
        removeDelivered(identifiers)
    }
}
