// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import os
import SolstoneSPL
import WebKit

/// Persists the active pairing's WebView data-store identifier and last bound
/// loopback port so origin-scoped journal state survives window close, tunnel
/// reconnect, and app restart, while queuing retired identifiers for safe data
/// removal across unpair, switch, credential retirement, and direct re-pair.
///
/// The private `NSLock` is a strict leaf lock: it never invokes external
/// callbacks or reads credential storage while held.
final class JournalWebOriginStore: @unchecked Sendable {
    static let shared = JournalWebOriginStore(defaults: .standard)

    static let recordKey = "journalWebOrigin.record"
    static let pendingRemovalKey = "journalWebOrigin.pendingRemoval"

    struct Record: Codable, Equatable, Sendable {
        let pairingKey: String
        let dataStoreID: UUID
        var port: UInt16?
    }

    private let defaults: UserDefaults
    private let lock = NSLock()
    private let onCorruptRecord: @Sendable () -> Void

    init(
        defaults: UserDefaults,
        onCorruptRecord: @escaping @Sendable () -> Void = {
            Logger.journal.notice("journal-web-origin: ignoring unreadable stored origin record")
        }
    ) {
        self.defaults = defaults
        self.onCorruptRecord = onCorruptRecord
    }

    static func pairingKey(for pairing: StoredPairing) -> String {
        PairingCredentialRevision(from: pairing).revision
    }

    var currentDataStoreID: UUID? {
        currentRecord()?.dataStoreID
    }

    func currentRecord() -> Record? {
        var sawCorrupt = false
        let record = lock.withLock { loadRecordLocked(sawCorrupt: &sawCorrupt) }
        if sawCorrupt { onCorruptRecord() }
        return record
    }

    func preferredPort(for pairing: StoredPairing) -> UInt16? {
        let key = Self.pairingKey(for: pairing)
        var sawCorrupt = false
        let port = lock.withLock { () -> UInt16? in
            guard let record = loadRecordLocked(sawCorrupt: &sawCorrupt),
                  record.pairingKey == key,
                  let port = record.port,
                  port != 0 else {
                return nil
            }
            return port
        }
        if sawCorrupt { onCorruptRecord() }
        return port
    }

    /// Remembers a non-zero loopback port for `pairing`, keeping its existing
    /// `dataStoreID` when the pairing key matches or retiring the prior
    /// `dataStoreID` into `pendingRemoval` when it differs.
    @discardableResult
    func recordPort(_ port: UInt16, for pairing: StoredPairing) -> UUID? {
        guard port != 0 else { return nil }
        let key = Self.pairingKey(for: pairing)
        var sawCorrupt = false
        let replaced = lock.withLock { () -> UUID? in
            if var existing = loadRecordLocked(sawCorrupt: &sawCorrupt) {
                if existing.pairingKey == key {
                    if existing.port != port {
                        existing.port = port
                        saveRecordLocked(existing)
                    }
                    return nil
                }
                appendPendingLocked(existing.dataStoreID)
                saveRecordLocked(Record(pairingKey: key, dataStoreID: UUID(), port: port))
                return existing.dataStoreID
            }
            saveRecordLocked(Record(pairingKey: key, dataStoreID: UUID(), port: port))
            return nil
        }
        if sawCorrupt { onCorruptRecord() }
        return replaced
    }

    /// Returns the persistent data-store identifier for `pairing`, allocating a
    /// fresh UUID when absent or when replacing a different pairing's record.
    func dataStoreID(for pairing: StoredPairing) -> (id: UUID, replaced: UUID?) {
        let key = Self.pairingKey(for: pairing)
        var sawCorrupt = false
        let result = lock.withLock { () -> (UUID, UUID?) in
            if let existing = loadRecordLocked(sawCorrupt: &sawCorrupt) {
                if existing.pairingKey == key {
                    return (existing.dataStoreID, nil)
                }
                appendPendingLocked(existing.dataStoreID)
                let fresh = UUID()
                saveRecordLocked(Record(pairingKey: key, dataStoreID: fresh, port: nil))
                return (fresh, existing.dataStoreID)
            }
            let fresh = UUID()
            saveRecordLocked(Record(pairingKey: key, dataStoreID: fresh, port: nil))
            return (fresh, nil)
        }
        if sawCorrupt { onCorruptRecord() }
        return result
    }

    /// Clears the active record and queues its `dataStoreID` for deferred data removal.
    @discardableResult
    func forget() -> UUID? {
        var sawCorrupt = false
        let retired = lock.withLock { () -> UUID? in
            let existing = loadRecordLocked(sawCorrupt: &sawCorrupt)
            defaults.removeObject(forKey: Self.recordKey)
            guard let existing else { return nil }
            appendPendingLocked(existing.dataStoreID)
            return existing.dataStoreID
        }
        if sawCorrupt { onCorruptRecord() }
        return retired
    }

    /// Drops and queues a stored record whose pairing key does not match
    /// `activePairingKey`. When no record is stored, does nothing.
    @discardableResult
    func reconcile(activePairingKey: String) -> UUID? {
        var sawCorrupt = false
        let retired = lock.withLock { () -> UUID? in
            guard let existing = loadRecordLocked(sawCorrupt: &sawCorrupt) else {
                return nil
            }
            guard existing.pairingKey != activePairingKey else {
                return nil
            }
            defaults.removeObject(forKey: Self.recordKey)
            appendPendingLocked(existing.dataStoreID)
            return existing.dataStoreID
        }
        if sawCorrupt { onCorruptRecord() }
        return retired
    }

    func pendingRemovals() -> [UUID] {
        lock.withLock { loadPendingLocked() }
    }

    func markRemoved(_ id: UUID) {
        lock.withLock {
            let remaining = loadPendingLocked().filter { $0 != id }
            savePendingLocked(remaining)
        }
    }

    private func loadRecordLocked(sawCorrupt: inout Bool) -> Record? {
        guard let data = defaults.data(forKey: Self.recordKey) else {
            return nil
        }
        guard let decoded = try? JSONDecoder().decode(Record.self, from: data),
              !decoded.pairingKey.isEmpty else {
            sawCorrupt = true
            return nil
        }
        let normalizedPort = decoded.port.flatMap { $0 == 0 ? nil : $0 }
        return Record(
            pairingKey: decoded.pairingKey,
            dataStoreID: decoded.dataStoreID,
            port: normalizedPort
        )
    }

    private func saveRecordLocked(_ record: Record) {
        guard let data = try? JSONEncoder().encode(record) else { return }
        defaults.set(data, forKey: Self.recordKey)
    }

    private func loadPendingLocked() -> [UUID] {
        guard let raw = defaults.stringArray(forKey: Self.pendingRemovalKey) else {
            return []
        }
        var seen: Set<UUID> = []
        var result: [UUID] = []
        result.reserveCapacity(raw.count)
        for entry in raw {
            guard let id = UUID(uuidString: entry), seen.insert(id).inserted else {
                continue
            }
            result.append(id)
        }
        return result
    }

    private func appendPendingLocked(_ id: UUID) {
        var pending = loadPendingLocked()
        guard !pending.contains(id) else { return }
        pending.append(id)
        savePendingLocked(pending)
    }

    private func savePendingLocked(_ ids: [UUID]) {
        if ids.isEmpty {
            defaults.removeObject(forKey: Self.pendingRemovalKey)
        } else {
            defaults.set(ids.map(\.uuidString), forKey: Self.pendingRemovalKey)
        }
    }
}

/// Manages pairing-scoped persistent `WKWebsiteDataStore` instances and
/// serializes deferred wipe retries behind active mounted `WKWebView` teardowns.
@MainActor
final class JournalWebDataStoreController {
    typealias StoreFactory = @MainActor @Sendable (UUID) -> WKWebsiteDataStore
    typealias StoreCleaner = @MainActor @Sendable (UUID) async -> Bool

    let origins: JournalWebOriginStore
    private let makeStore: StoreFactory
    private let cleanStore: StoreCleaner
    private var activeViewCounts: [UUID: Int] = [:]
    private var inFlightRemovals: Set<UUID> = []

    init(
        origins: JournalWebOriginStore,
        makeStore: @escaping StoreFactory = JournalWebDataStoreController.liveMakeStore,
        cleanStore: @escaping StoreCleaner = JournalWebDataStoreController.liveCleanStore
    ) {
        self.origins = origins
        self.makeStore = makeStore
        self.cleanStore = cleanStore
    }

    static func liveMakeStore(id: UUID) -> WKWebsiteDataStore {
        WKWebsiteDataStore(forIdentifier: id)
    }

    static func liveCleanStore(id: UUID) async -> Bool {
        // Avoid WebKit's identifier-removal API, which can crash when no
        // WKWebView has been shown yet. Emptying all stored data and retiring
        // the UUID isolates prior pairings safely.
        let store = WKWebsiteDataStore(forIdentifier: id)
        await store.removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
            modifiedSince: .distantPast
        )
        return true
    }

    func cachedStoreID(for pairing: StoredPairing, admittedBy credentialStore: PairingCredentialStore) -> UUID? {
        credentialStore.cachedWebOriginDataStoreID(for: pairing)
    }

    func dataStore(for id: UUID) -> WKWebsiteDataStore {
        makeStore(id)
    }

    func activeViewCount(for id: UUID) -> Int {
        activeViewCounts[id, default: 0]
    }

    func didMountWebView(storeID: UUID) {
        activeViewCounts[storeID, default: 0] += 1
    }

    func didDismantleWebView(storeID: UUID) {
        let current = activeViewCounts[storeID, default: 0]
        let next = max(0, current - 1)
        if next == 0 {
            activeViewCounts.removeValue(forKey: storeID)
            if origins.pendingRemovals().contains(storeID) {
                scheduleDrainPending()
            }
        } else {
            activeViewCounts[storeID] = next
        }
    }

    func forgetPairing() {
        if origins.forget() != nil {
            scheduleDrainPending()
        }
    }

    func scheduleDrainPending() {
        guard !origins.pendingRemovals().isEmpty else { return }
        Task { @MainActor [weak self] in
            await self?.drainPending()
        }
    }

    func drainPending() async {
        var attempted: Set<UUID> = []
        while !Task.isCancelled {
            let candidates = origins.pendingRemovals().filter { id in
                !attempted.contains(id)
                    && activeViewCounts[id, default: 0] == 0
                    && origins.currentDataStoreID != id
                    && !inFlightRemovals.contains(id)
            }
            guard !candidates.isEmpty else { break }
            for id in candidates {
                guard !Task.isCancelled else { return }
                attempted.insert(id)
                guard activeViewCounts[id, default: 0] == 0,
                      origins.currentDataStoreID != id,
                      !inFlightRemovals.contains(id) else {
                    continue
                }
                let succeeded = await runCleaner(for: id)
                if succeeded,
                   activeViewCounts[id, default: 0] == 0,
                   origins.currentDataStoreID != id {
                    origins.markRemoved(id)
                } else if !succeeded {
                    Logger.journal.notice("journal-web-origin: retaining retired data store for retry")
                }
            }
        }
    }

    private func runCleaner(for id: UUID) async -> Bool {
        inFlightRemovals.insert(id)
        defer { inFlightRemovals.remove(id) }
        return await cleanStore(id)
    }
}
