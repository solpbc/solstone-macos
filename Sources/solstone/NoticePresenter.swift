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
    var ownIdentifiers: () async -> [String]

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
            },
            ownIdentifiers: {
                let center = UNUserNotificationCenter.current()
                let delivered = await center.deliveredNotifications()
                let pending = await center.pendingNotificationRequests()
                return (delivered.map(\.request.identifier) + pending.map(\.identifier)).filter(NoticeIdentifier.isOwn)
            }
        )
    }

    func post(pairing: String, generation: String, id: String, title: String) async -> Bool {
        guard !generation.isEmpty else { return false }
        let identifier = NoticeIdentifier.make(pairing: pairing, generation: generation, id: id)
        guard NoticeIdentifier.isNotice(identifier) else { return false }
        return await add(identifier, title.isEmpty ? NoticeCopy.history : title)
    }

    func remove(pairing: String, generation: String, ids: [String]) {
        guard !generation.isEmpty else { return }
        let identifiers = ids
            .map { NoticeIdentifier.make(pairing: pairing, generation: generation, id: $0) }
            .filter(NoticeIdentifier.isNotice)
        removeRaw(identifiers)
    }

    func removeRaw(_ identifiers: [String]) {
        let own = Array(Set(identifiers.filter(NoticeIdentifier.isOwn)))
        guard !own.isEmpty else { return }
        removePending(own)
        removeDelivered(own)
    }
}
