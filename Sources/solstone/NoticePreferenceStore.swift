// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation

/// Local opt-in for journal alerts. Absent means off. A pairing does not write it.
protocol NoticePreferenceStoring: AnyObject, Sendable {
    func isOn(pairing: String) -> Bool
    func set(_ on: Bool, pairing: String)
    func remove(pairing: String)
    func migrate(from legacyKey: String, to pairing: String)
    func removeAll()
}

final class UserDefaultsNoticePreferenceStore: NoticePreferenceStoring, @unchecked Sendable {
    static let prefix = "solstone.noticeAlerts."

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func isOn(pairing: String) -> Bool {
        guard !pairing.isEmpty else { return false }
        return defaults.object(forKey: Self.prefix + pairing) as? Bool ?? false
    }

    func set(_ on: Bool, pairing: String) {
        guard !pairing.isEmpty else { return }
        defaults.set(on, forKey: Self.prefix + pairing)
    }

    func remove(pairing: String) {
        guard !pairing.isEmpty else { return }
        defaults.removeObject(forKey: Self.prefix + pairing)
    }

    func migrate(from legacyKey: String, to pairing: String) {
        guard !legacyKey.isEmpty, !pairing.isEmpty, legacyKey != pairing else { return }
        let legacyFullKey = Self.prefix + legacyKey
        guard let legacyValue = defaults.object(forKey: legacyFullKey) as? Bool else { return }
        let targetFullKey = Self.prefix + pairing
        if defaults.object(forKey: targetFullKey) == nil {
            defaults.set(legacyValue, forKey: targetFullKey)
        }
        defaults.removeObject(forKey: legacyFullKey)
    }

    func removeAll() {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(Self.prefix) {
            defaults.removeObject(forKey: key)
        }
    }
}

final class InMemoryNoticePreferenceStore: NoticePreferenceStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Bool] = [:]

    func isOn(pairing: String) -> Bool {
        guard !pairing.isEmpty else { return false }
        return lock.withLock { values[pairing] ?? false }
    }

    func set(_ on: Bool, pairing: String) {
        guard !pairing.isEmpty else { return }
        lock.withLock { values[pairing] = on }
    }

    func remove(pairing: String) {
        guard !pairing.isEmpty else { return }
        lock.withLock { _ = values.removeValue(forKey: pairing) }
    }

    func migrate(from legacyKey: String, to pairing: String) {
        guard !legacyKey.isEmpty, !pairing.isEmpty, legacyKey != pairing else { return }
        lock.withLock {
            guard let legacyValue = values.removeValue(forKey: legacyKey) else { return }
            if values[pairing] == nil {
                values[pairing] = legacyValue
            }
        }
    }

    func removeAll() {
        lock.withLock { values.removeAll() }
    }
}
