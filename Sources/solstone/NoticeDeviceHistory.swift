// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Darwin
import Foundation
import Observation
import os
import SolstoneCore

enum DeviceHistoryPairingState: Equatable, Sendable {
    case verified(String)
    case unpaired
    case unverified(String)
    case unavailable
}

enum DeviceHistoryPostFollowUp: Equatable, Sendable {
    case continueQueue
    case retryReadPromotion
    case stopFlush
}

struct PendingDeviceNotice: Codable, Equatable, Sendable, Identifiable {
    static let macUpdateKind = "mac_update"
    static let maxVersionBytes = 128

    private static let utcFormat = Date.ISO8601FormatStyle(
        dateSeparator: .dash,
        dateTimeSeparator: .standard,
        timeSeparator: .colon,
        timeZoneSeparator: .omitted,
        includingFractionalSeconds: false,
        timeZone: .gmt
    )

    var id: String { eventID }
    let eventID: String
    let kind: String
    let at: String
    var read: Bool
    let version: String
    let pairingScope: String

    enum CodingKeys: String, CodingKey {
        case eventID = "event_id"
        case kind
        case at
        case read
        case version
        case pairingScope = "pairing_scope"
    }

    static func isValidVersion(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= maxVersionBytes
    }

    static func isValidPairingScope(_ value: String) -> Bool {
        value.count == 64
            && NoticeID.isItem(String(value.prefix(32)))
            && NoticeID.isItem(String(value.dropFirst(32)))
    }

    static func formatUTC(_ date: Date) -> String {
        utcFormat.format(date)
    }

    static func parseUTC(_ value: String) -> Date? {
        guard value.utf8.count == 20, value.hasSuffix("Z"),
              let date = try? utcFormat.parse(value),
              utcFormat.format(date) == value else {
            return nil
        }
        return date
    }

    static func displayTimestamp(
        for rfc3339: String,
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> String? {
        guard let date = parseUTC(rfc3339) else { return nil }
        return date.formatted(
            Date.FormatStyle(
                date: .abbreviated,
                time: .shortened,
                locale: locale,
                calendar: locale.calendar,
                timeZone: timeZone
            )
        ).latinDigits
    }

    var isValid: Bool {
        NoticeID.isItem(eventID)
            && kind == Self.macUpdateKind
            && Self.parseUTC(at) != nil
            && Self.isValidVersion(version)
            && Self.isValidPairingScope(pairingScope)
    }

    /// Serializes the exact 4-field wire object accepted by `POST /api/notifications/device`.
    /// Local fields (`version`, `pairingScope`) are excluded by construction.
    func wirePayload() -> Data? {
        guard isValid else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(WirePayload(eventID: eventID, kind: kind, at: at, read: read))
    }

    private struct WirePayload: Encodable {
        let eventID: String
        let kind: String
        let at: String
        let read: Bool

        enum CodingKeys: String, CodingKey {
            case eventID = "event_id"
            case kind
            case at
            case read
        }
    }
}

struct NoticeDeviceHistorySnapshot: Codable, Equatable, Sendable {
    static let schemaVersion = 1
    static let maxPending = 8

    var version: Int = schemaVersion
    var lastHandledAnnouncedVersion: String? = nil
    var pending: [PendingDeviceNotice] = []

    enum CodingKeys: String, CodingKey {
        case version
        case lastHandledAnnouncedVersion = "last_handled_announced_version"
        case pending
    }

    var isValid: Bool {
        guard version == Self.schemaVersion else { return false }
        if let handled = lastHandledAnnouncedVersion, !PendingDeviceNotice.isValidVersion(handled) {
            return false
        }
        var seenEventIDs = Set<String>()
        return pending.allSatisfy { $0.isValid && seenEventIDs.insert($0.eventID).inserted }
    }
}

enum NoticeDeviceHistoryStoreError: Error, Equatable, Sendable {
    case symlinkRefused
    case oversized
    case ioFailed(Int32)
}

protocol NoticeDeviceHistoryStoring: Sendable {
    func load() async -> NoticeDeviceHistorySnapshot
    func save(_ snapshot: NoticeDeviceHistorySnapshot) async throws
}

actor InMemoryNoticeDeviceHistoryStore: NoticeDeviceHistoryStoring {
    private var snapshot: NoticeDeviceHistorySnapshot

    init(snapshot: NoticeDeviceHistorySnapshot = NoticeDeviceHistorySnapshot()) {
        self.snapshot = snapshot
    }

    func load() -> NoticeDeviceHistorySnapshot { snapshot }

    func save(_ snapshot: NoticeDeviceHistorySnapshot) throws {
        self.snapshot = snapshot
    }
}

actor FileNoticeDeviceHistoryStore: NoticeDeviceHistoryStoring {
    static let maxFileBytes = 64 * 1024
    static let directoryName = "notice-device-history"
    static let fileName = "pending.json"

    nonisolated let fileURL: URL

    static var defaultFileURL: URL {
        SolstoneIdentity.applicationSupportURL
            .appendingPathComponent(directoryName, isDirectory: true)
            .appendingPathComponent(fileName, isDirectory: false)
    }

    init(fileURL: URL = FileNoticeDeviceHistoryStore.defaultFileURL) {
        self.fileURL = fileURL
    }

    func load() -> NoticeDeviceHistorySnapshot {
        let dirPath = fileURL.deletingLastPathComponent().path
        var dirStat = stat()
        if lstat(dirPath, &dirStat) == 0, (dirStat.st_mode & S_IFMT) != S_IFDIR {
            Logger.general.error("Notice device history directory is not a regular directory")
            return NoticeDeviceHistorySnapshot()
        }

        let fd = open(fileURL.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if fd < 0 {
            if errno != ENOENT {
                Logger.general.error("Notice device history load refused: errno=\(errno, privacy: .public)")
            }
            return NoticeDeviceHistorySnapshot()
        }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_size >= 0,
              st.st_size <= Int64(Self.maxFileBytes)
        else {
            Logger.general.error("Notice device history file rejected by stat bounds")
            return NoticeDeviceHistorySnapshot()
        }

        var data = Data()
        data.reserveCapacity(Int(st.st_size))
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count > 0 {
                guard data.count + count <= Self.maxFileBytes else {
                    Logger.general.error("Notice device history file exceeded size cap")
                    return NoticeDeviceHistorySnapshot()
                }
                data.append(contentsOf: buffer.prefix(count))
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                Logger.general.error("Notice device history read failed: errno=\(errno, privacy: .public)")
                return NoticeDeviceHistorySnapshot()
            }
        }

        guard let decoded = try? JSONDecoder().decode(NoticeDeviceHistorySnapshot.self, from: data),
              decoded.isValid
        else {
            Logger.general.error("Notice device history JSON invalid; failing closed")
            return NoticeDeviceHistorySnapshot()
        }

        var sanitized = decoded
        if sanitized.pending.count > NoticeDeviceHistorySnapshot.maxPending {
            sanitized.pending.removeFirst(sanitized.pending.count - NoticeDeviceHistorySnapshot.maxPending)
        }
        return sanitized
    }

    func save(_ snapshot: NoticeDeviceHistorySnapshot) throws {
        let dirURL = fileURL.deletingLastPathComponent()
        let dirPath = dirURL.path

        var dirStat = stat()
        if lstat(dirPath, &dirStat) == 0 {
            guard (dirStat.st_mode & S_IFMT) == S_IFDIR else {
                throw NoticeDeviceHistoryStoreError.symlinkRefused
            }
        } else {
            try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            guard lstat(dirPath, &dirStat) == 0, (dirStat.st_mode & S_IFMT) == S_IFDIR else {
                throw NoticeDeviceHistoryStoreError.symlinkRefused
            }
        }
        guard chmod(dirPath, 0o700) == 0 else {
            throw NoticeDeviceHistoryStoreError.ioFailed(errno)
        }

        var targetStat = stat()
        if lstat(fileURL.path, &targetStat) == 0, (targetStat.st_mode & S_IFMT) != S_IFREG {
            throw NoticeDeviceHistoryStoreError.symlinkRefused
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(snapshot)
        guard data.count <= Self.maxFileBytes else {
            throw NoticeDeviceHistoryStoreError.oversized
        }

        let tmpPath = dirURL.appendingPathComponent(".pending-\(UUID().uuidString).tmp", isDirectory: false).path
        let fd = open(tmpPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw NoticeDeviceHistoryStoreError.ioFailed(errno)
        }

        var closed = false
        var renamed = false
        defer {
            if !closed { close(fd) }
            if !renamed { unlink(tmpPath) }
        }

        guard fchmod(fd, 0o600) == 0 else {
            throw NoticeDeviceHistoryStoreError.ioFailed(errno)
        }

        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var written = 0
            while written < rawBuffer.count {
                let count = write(fd, base.advanced(by: written), rawBuffer.count - written)
                if count > 0 {
                    written += count
                } else if count < 0 && errno == EINTR {
                    continue
                } else {
                    throw NoticeDeviceHistoryStoreError.ioFailed(errno)
                }
            }
        }

        if fcntl(fd, F_FULLFSYNC) != 0, fsync(fd) != 0 {
            throw NoticeDeviceHistoryStoreError.ioFailed(errno)
        }
        closed = true
        guard close(fd) == 0 else {
            throw NoticeDeviceHistoryStoreError.ioFailed(errno)
        }
        guard rename(tmpPath, fileURL.path) == 0 else {
            throw NoticeDeviceHistoryStoreError.ioFailed(errno)
        }
        renamed = true

        let dirFD = open(dirPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if dirFD >= 0 {
            _ = fsync(dirFD)
            close(dirFD)
        }
    }
}

@MainActor
@Observable
final class NoticeDeviceHistoryCoordinator {
    private(set) var revision: UInt64 = 0
    private(set) var snapshot = NoticeDeviceHistorySnapshot()

    @ObservationIgnored var onPendingAvailable: (@MainActor () -> Void)?
    @ObservationIgnored private let store: any NoticeDeviceHistoryStoring
    @ObservationIgnored private let makeEventID: () -> String
    @ObservationIgnored private var isLoaded = false
    @ObservationIgnored private var deferredAnnouncement: (version: String, at: Date)?
    @ObservationIgnored private var pendingReadIDs: Set<String> = []
    @ObservationIgnored private var opTail: Task<Void, Never>?

    init(
        store: any NoticeDeviceHistoryStoring,
        makeEventID: @escaping () -> String = NoticeID.nonce
    ) {
        self.store = store
        self.makeEventID = makeEventID
    }

    var lastHandledAnnouncedVersion: String? {
        _ = revision
        return snapshot.lastHandledAnnouncedVersion
    }

    func pendingNotices(for pairingState: DeviceHistoryPairingState) -> [PendingDeviceNotice] {
        _ = revision
        guard case .verified(let scope) = pairingState else { return [] }
        return snapshot.pending.filter { $0.pairingScope == scope }
    }

    /// Loads persisted history off `@MainActor` once and drains any queued mutations behind it.
    func ensureLoaded() async {
        await runSerialized(fallback: ()) { _ in }
    }

    /// Awaits every enqueued disk load/save to finish (used by deterministic tests).
    func flushPendingOperations() async {
        while let tail = opTail {
            await tail.value
            if opTail == tail { break }
        }
    }

    func recordAnnouncement(
        version: String,
        at: Date,
        pairingState: DeviceHistoryPairingState
    ) {
        guard PendingDeviceNotice.isValidVersion(version) else { return }
        enqueueVoid { coord in
            _ = await coord.applyRecordAnnouncementInChain(version: version, at: at, pairingState: pairingState)
        }
    }

    @discardableResult
    func recoverInterruptedAnnouncement(
        announcedVersion: String?,
        recoverableVersion: String?,
        checkedAt: Date?,
        now: Date,
        pairingState: DeviceHistoryPairingState
    ) async -> Bool {
        guard let version = recoverableVersion,
              announcedVersion == version,
              PendingDeviceNotice.isValidVersion(version)
        else {
            return false
        }
        return await runSerialized(fallback: false) { coord in
            guard coord.snapshot.lastHandledAnnouncedVersion != version else { return false }
            return await coord.applyRecordAnnouncementInChain(
                version: version,
                at: checkedAt ?? now,
                pairingState: pairingState
            )
        }
    }

    func reconcile(pairingState: DeviceHistoryPairingState) {
        enqueueVoid { coord in
            _ = await coord.applyReconcileInChain(pairingState: pairingState)
        }
    }

    @discardableResult
    func markRead(eventID: String, pairingState: DeviceHistoryPairingState) -> Bool {
        guard case .verified(let scope) = pairingState else { return false }
        if isLoaded {
            guard snapshot.pending.contains(where: {
                $0.eventID == eventID && $0.pairingScope == scope && !$0.read
            }) else {
                return false
            }
        }
        pendingReadIDs.insert(eventID)
        enqueueVoid { coord in
            _ = await coord.applyMarkReadInChain(eventID: eventID, pairingState: pairingState)
        }
        return true
    }

    @discardableResult
    func completePost(
        eventID: String,
        sentRead: Bool,
        pairingScope: String,
        outcome: NoticeDevicePostOutcome
    ) async -> DeviceHistoryPostFollowUp {
        await runSerialized(fallback: .stopFlush) { coord in
            await coord.applyCompletePostInChain(
                eventID: eventID,
                sentRead: sentRead,
                pairingScope: pairingScope,
                outcome: outcome
            )
        }
    }

    func discardAllPending() {
        pendingReadIDs.removeAll()
        enqueueVoid { coord in
            await coord.applyDiscardAllPendingInChain()
        }
    }

    // MARK: - Serialized FIFO Operation Chain

    private func enqueueVoid(_ work: @escaping @MainActor (NoticeDeviceHistoryCoordinator) async -> Void) {
        let previous = opTail
        opTail = Task { @MainActor [weak self] in
            await previous?.value
            guard let self else { return }
            await self.loadIfNeededInChain()
            await work(self)
        }
    }

    private func runSerialized<T: Sendable>(
        fallback: T,
        _ work: @escaping @MainActor (NoticeDeviceHistoryCoordinator) async -> T
    ) async -> T {
        let previous = opTail
        let next = Task<T, Never> { @MainActor [weak self] in
            await previous?.value
            guard let self else { return fallback }
            await self.loadIfNeededInChain()
            return await work(self)
        }
        opTail = Task { @MainActor in
            _ = await next.value
        }
        return await next.value
    }

    private func loadIfNeededInChain() async {
        guard !isLoaded else { return }
        let loaded = await store.load()
        snapshot = loaded
        isLoaded = true
        revision &+= 1
        if !loaded.pending.isEmpty {
            onPendingAvailable?()
        }
    }

    private func persistInChain(_ candidate: NoticeDeviceHistorySnapshot) async -> Bool {
        do {
            try await store.save(candidate)
            snapshot = candidate
            revision &+= 1
            return true
        } catch {
            Logger.general.error("Notice device history save failed: \(String(describing: type(of: error)), privacy: .public)")
            return false
        }
    }

    private func applyRecordAnnouncementInChain(
        version: String,
        at: Date,
        pairingState: DeviceHistoryPairingState
    ) async -> Bool {
        if snapshot.lastHandledAnnouncedVersion == version {
            if deferredAnnouncement?.version == version {
                deferredAnnouncement = nil
            }
            return false
        }

        switch pairingState {
        case .unavailable:
            if deferredAnnouncement?.version != version {
                deferredAnnouncement = (version: version, at: at)
            }
            return false

        case .unpaired:
            var candidate = snapshot
            candidate.pending.removeAll()
            candidate.lastHandledAnnouncedVersion = version
            if await persistInChain(candidate), deferredAnnouncement?.version == version {
                deferredAnnouncement = nil
            }
            return false

        case .unverified(let scope):
            var candidate = snapshot
            candidate.pending.removeAll { $0.pairingScope != scope }
            candidate.lastHandledAnnouncedVersion = version
            if await persistInChain(candidate), deferredAnnouncement?.version == version {
                deferredAnnouncement = nil
            }
            return false

        case .verified(let scope):
            guard PendingDeviceNotice.isValidPairingScope(scope) else { return false }
            var candidate = snapshot
            candidate.pending.removeAll { $0.pairingScope != scope }
            let alreadyQueued = candidate.pending.contains {
                $0.pairingScope == scope && $0.version == version
            }
            if !alreadyQueued {
                let entry = PendingDeviceNotice(
                    eventID: makeEventID(),
                    kind: PendingDeviceNotice.macUpdateKind,
                    at: PendingDeviceNotice.formatUTC(at),
                    read: false,
                    version: version,
                    pairingScope: scope
                )
                guard entry.isValid else { return false }
                candidate.pending.append(entry)
                if candidate.pending.count > NoticeDeviceHistorySnapshot.maxPending {
                    candidate.pending.removeFirst(candidate.pending.count - NoticeDeviceHistorySnapshot.maxPending)
                }
            }
            candidate.lastHandledAnnouncedVersion = version
            guard await persistInChain(candidate) else { return false }
            if deferredAnnouncement?.version == version {
                deferredAnnouncement = nil
            }
            if !alreadyQueued {
                onPendingAvailable?()
            }
            return !alreadyQueued
        }
    }

    private func applyReconcileInChain(pairingState: DeviceHistoryPairingState) async -> Bool {
        switch pairingState {
        case .unavailable:
            return false

        case .unpaired:
            var candidate = snapshot
            var changed = !candidate.pending.isEmpty
            candidate.pending.removeAll()
            if let deferred = deferredAnnouncement,
               candidate.lastHandledAnnouncedVersion != deferred.version {
                candidate.lastHandledAnnouncedVersion = deferred.version
                changed = true
            }
            if changed {
                if await persistInChain(candidate) { deferredAnnouncement = nil }
            } else {
                deferredAnnouncement = nil
            }
            return false

        case .unverified(let scope):
            var candidate = snapshot
            let beforeCount = candidate.pending.count
            candidate.pending.removeAll { $0.pairingScope != scope }
            var changed = candidate.pending.count != beforeCount
            if let deferred = deferredAnnouncement,
               candidate.lastHandledAnnouncedVersion != deferred.version {
                candidate.lastHandledAnnouncedVersion = deferred.version
                changed = true
            }
            if changed {
                if await persistInChain(candidate) { deferredAnnouncement = nil }
            } else {
                deferredAnnouncement = nil
            }
            return false

        case .verified(let scope):
            var candidate = snapshot
            let beforeCount = candidate.pending.count
            candidate.pending.removeAll { $0.pairingScope != scope }
            if candidate.pending.count != beforeCount {
                _ = await persistInChain(candidate)
            }
            if let deferred = deferredAnnouncement {
                return await applyRecordAnnouncementInChain(
                    version: deferred.version,
                    at: deferred.at,
                    pairingState: .verified(scope)
                )
            }
            return false
        }
    }

    private func applyMarkReadInChain(
        eventID: String,
        pairingState: DeviceHistoryPairingState
    ) async -> Bool {
        defer { pendingReadIDs.remove(eventID) }
        guard case .verified(let scope) = pairingState else { return false }
        guard let index = snapshot.pending.firstIndex(where: {
            $0.eventID == eventID && $0.pairingScope == scope
        }) else {
            return false
        }
        guard !snapshot.pending[index].read else { return false }
        var candidate = snapshot
        candidate.pending[index].read = true
        guard await persistInChain(candidate) else { return false }
        onPendingAvailable?()
        return true
    }

    private func applyCompletePostInChain(
        eventID: String,
        sentRead: Bool,
        pairingScope: String,
        outcome: NoticeDevicePostOutcome
    ) async -> DeviceHistoryPostFollowUp {
        guard let index = snapshot.pending.firstIndex(where: {
            $0.eventID == eventID && $0.pairingScope == pairingScope
        }) else {
            pendingReadIDs.remove(eventID)
            return .continueQueue
        }
        switch outcome {
        case .synced:
            if !sentRead && (snapshot.pending[index].read || pendingReadIDs.contains(eventID)) {
                if !snapshot.pending[index].read {
                    var promoted = snapshot
                    promoted.pending[index].read = true
                    guard await persistInChain(promoted) else { return .stopFlush }
                }
                pendingReadIDs.remove(eventID)
                return .retryReadPromotion
            }
            var candidate = snapshot
            candidate.pending.remove(at: index)
            do {
                try await store.save(candidate)
            } catch {
                Logger.general.error("Notice device history save failed: \(String(describing: type(of: error)), privacy: .public)")
                return .stopFlush
            }
            // If markRead(eventID:) arrived synchronously on @MainActor while the save was
            // suspended off-actor, preserve the entry as read:true and promote it instead of
            // dropping the owner's read acknowledgement.
            if !sentRead && pendingReadIDs.contains(eventID) {
                var promoted = snapshot
                promoted.pending[index].read = true
                guard await persistInChain(promoted) else { return .stopFlush }
                pendingReadIDs.remove(eventID)
                return .retryReadPromotion
            }
            snapshot = candidate
            revision &+= 1
            pendingReadIDs.remove(eventID)
            return .continueQueue

        case .deleted, .permanentDrop:
            var candidate = snapshot
            candidate.pending.remove(at: index)
            guard await persistInChain(candidate) else { return .stopFlush }
            pendingReadIDs.remove(eventID)
            return .continueQueue

        case .olderJournal, .retry:
            return .stopFlush
        }
    }

    private func applyDiscardAllPendingInChain() async {
        var candidate = snapshot
        var changed = !candidate.pending.isEmpty
        candidate.pending.removeAll()
        if let deferred = deferredAnnouncement,
           candidate.lastHandledAnnouncedVersion != deferred.version {
            candidate.lastHandledAnnouncedVersion = deferred.version
            changed = true
        }
        if changed {
            if await persistInChain(candidate) {
                deferredAnnouncement = nil
            }
        } else {
            deferredAnnouncement = nil
        }
    }
}
