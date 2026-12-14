// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CryptoKit
import Foundation
import ImportArchiveBridge

enum NoticeRevision: UInt8 {
    case absent = 0
    case older = 1
    case same = 2
    case newer = 3
}

enum NoticeArrival: UInt8 {
    case live = 0
    case catchUp = 1
    case repeated = 2
    case sealed = 3
}

enum NoticeDisposition: UInt8 {
    case event = 1
    case active = 2
    case resolved = 3
    case withdrawn = 4
}

enum NoticeEffect: UInt8, Equatable {
    case ignore = 0
    case reset = 1
    case clear = 2
    case inline = 3
    case local = 4
    case sealed = 5
}

struct NoticeFact: Equatable {
    var scopeChanged = false
    var sameScope = true
    var revision: NoticeRevision = .newer
    var arrival: NoticeArrival = .live
    var disposition: NoticeDisposition? = .event
    var alert = false
    var read = false
    var explicitUnread = false
    var settled = false
    var outstanding = false
    var permission = false
    var preference = false
    var foreground = false
}

struct NoticeDecisionResult: Equatable {
    var effect: NoticeEffect
    var accept: Bool
    var remember: Bool

    static let closed = NoticeDecisionResult(effect: .ignore, accept: false, remember: false)
}

enum NoticeDecision {
    static func decide(_ fact: NoticeFact) -> NoticeDecisionResult {
        decode(packed(fact))
    }

    /// The shared decision, packed as the C binding returns it.
    static func packed(_ fact: NoticeFact) -> UInt32 {
        func bit(_ value: Bool) -> UInt8 { value ? 1 : 0 }
        return sol_notice_decide(
            bit(fact.scopeChanged),
            bit(fact.sameScope),
            fact.revision.rawValue,
            fact.arrival.rawValue,
            fact.disposition?.rawValue ?? 0,
            bit(fact.alert),
            bit(fact.read),
            bit(fact.explicitUnread),
            bit(fact.settled),
            bit(fact.outstanding),
            bit(fact.permission),
            bit(fact.preference),
            bit(fact.foreground)
        )
    }

    /// A code the table does not define. The binding fails closed.
    static func decideUnknownCode() -> NoticeDecisionResult {
        decode(sol_notice_decide(0, 1, 9, 0, 1, 1, 0, 0, 0, 0, 1, 1, 0))
    }

    static func compare(stored: UInt64?, incoming: UInt64) -> NoticeRevision {
        guard let stored else { return .newer }
        if incoming > stored { return .newer }
        if incoming == stored { return .same }
        return .older
    }

    static func disposition(_ state: String) -> NoticeDisposition? {
        switch state.lowercased() {
        case "event": return .event
        case "active": return .active
        case "resolved": return .resolved
        case "withdrawn": return .withdrawn
        default: return nil
        }
    }

    private static func decode(_ raw: UInt32) -> NoticeDecisionResult {
        guard let effect = NoticeEffect(rawValue: UInt8(raw & 0xff)) else { return .closed }
        let accept = (raw >> 8) & 0xff == 1
        let remember = (raw >> 16) & 0xff == 1
        if effect == .ignore && !accept && !remember && (raw >> 8) & 0xff > 1 {
            return .closed
        }
        return NoticeDecisionResult(effect: effect, accept: accept, remember: remember)
    }
}

enum NoticeID {
    static func isItem(_ id: String) -> Bool {
        id.count == 32 && id.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x61 && byte <= 0x66)
        }
    }

    static func nonce() -> String {
        (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }
}

enum NoticeTestIdentifier {
    static let value = "app.solstone.observer.settings-test"
}

enum NoticeIdentifier {
    static let prefix = "app.solstone.observer.notice."

    struct Click: Equatable {
        var scope: String
        var generation: String
        var id: String
    }

    /// SHA-256 of the pairing. The notification id does not carry the pairing itself.
    static func scope(for pairing: String) -> String {
        SHA256.hash(data: Data(pairing.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func make(pairing: String, generation: String, id: String) -> String {
        prefix + scope(for: pairing) + "." + hex(generation) + "." + id
    }

    static func parse(_ identifier: String) -> Click? {
        guard identifier.hasPrefix(prefix) else { return nil }
        let rest = identifier.dropFirst(prefix.count)
        let parts = rest.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts[0].count == 64, isHex(parts[0]), NoticeID.isItem(parts[2]) else { return nil }
        guard let generation = unhex(parts[1]), !generation.isEmpty else { return nil }
        return Click(scope: parts[0], generation: generation, id: parts[2])
    }

    static func matches(_ click: Click, pairing: String, generation: String?) -> Bool {
        guard let generation, !pairing.isEmpty else { return false }
        return click.scope == scope(for: pairing) && click.generation == generation && NoticeID.isItem(click.id)
    }

    static func isOwn(_ identifier: String) -> Bool {
        identifier.hasPrefix(prefix)
    }

    static func isNotice(_ identifier: String) -> Bool {
        parse(identifier) != nil
    }

    private static func isHex(_ text: String) -> Bool {
        text.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x61 && byte <= 0x66)
        }
    }

    private static func hex(_ text: String) -> String {
        text.utf8.map { String(format: "%02x", $0) }.joined()
    }

    private static func unhex(_ text: String) -> String? {
        guard !text.isEmpty, text.count.isMultiple(of: 2), isHex(text) else { return nil }
        var bytes: [UInt8] = []
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            guard let byte = UInt8(text[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return String(bytes: bytes, encoding: .utf8)
    }
}

enum UserNotificationClickRoute: Equatable {
    case updates
    case notice(NoticeIdentifier.Click)
    case ignored
}

enum UserNotificationClick {
    static func route(_ identifier: String) -> UserNotificationClickRoute {
        if UpdateNotificationIdentifier.isUpdateNotification(identifier) { return .updates }
        if let click = NoticeIdentifier.parse(identifier) { return .notice(click) }
        return .ignored
    }
}
