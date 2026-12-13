// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation

/// Local opt-in for journal alerts. Absent means off. A pairing does not write it.
protocol NoticePreferenceStoring: AnyObject, Sendable {
    func isOn(pairing: String) -> Bool
    func set(_ on: Bool, pairing: String)
    func isStored(pairing: String) -> Bool
}

final class UserDefaultsNoticePreferenceStore: NoticePreferenceStoring, @unchecked Sendable {
    static let prefix = "solstone.noticeAlerts."

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func isOn(pairing: String) -> Bool {
        defaults.object(forKey: Self.prefix + pairing) as? Bool ?? false
    }

    func set(_ on: Bool, pairing: String) {
        defaults.set(on, forKey: Self.prefix + pairing)
    }

    func isStored(pairing: String) -> Bool {
        defaults.object(forKey: Self.prefix + pairing) != nil
    }
}

final class InMemoryNoticePreferenceStore: NoticePreferenceStoring, @unchecked Sendable {
    private var values: [String: Bool] = [:]

    func isOn(pairing: String) -> Bool {
        values[pairing] ?? false
    }

    func set(_ on: Bool, pairing: String) {
        values[pairing] = on
    }

    func isStored(pairing: String) -> Bool {
        values[pairing] != nil
    }
}
