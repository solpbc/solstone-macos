// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Darwin
import Foundation
import os
import SolstoneCore

/// Primary owner-recognized origin source for a multi-source capture segment.
/// Precedence: screen video (`*_screen.mp4`) > audio (`*_audio.m4a`) > standalone
/// desktop activity / protected video metadata (attributed under `screen`).
public enum SegmentPrimarySource: String, CaseIterable, Hashable, Sendable {
    case screen
    case audio

    public static func primary(forMediaURLs media: [URL]) -> SegmentPrimarySource? {
        guard !media.isEmpty else { return nil }
        let names = media.map(\.lastPathComponent)
        if names.contains(where: { $0.hasSuffix("_screen.mp4") }) {
            return .screen
        }
        if names.contains(where: { $0.hasSuffix("_audio.m4a") }) {
            return .audio
        }
        if names.contains(where: { $0.hasSuffix("_desktop_activity.jsonl") || $0.hasSuffix("_protected_video.jsonl") }) {
            return .screen
        }
        return nil
    }
}

/// Sealed queued segment count and per-primary-source counts for owner status surfaces.
/// Invariant: `primaryCounts.values.reduce(0, +) == total`.
public struct SegmentWaitingSnapshot: Equatable, Sendable {
    public var total: Int
    public var primaryCounts: [SegmentPrimarySource: Int]

    public var unavailable: Bool
    /// Unfinished material is never part of the sealed queue or its source totals.
    public var hasInterruptedRecording = false
    /// At least one discovered sealed segment on this Mac was refused or blocked for the active journal.
    public var hasRefusedSegments = false

    public init(
        total: Int = 0,
        primaryCounts: [SegmentPrimarySource: Int] = [:],
        unavailable: Bool = false,
        hasRefusedSegments: Bool = false
    ) {
        self.unavailable = unavailable
        self.total = total
        self.primaryCounts = primaryCounts
        self.hasRefusedSegments = hasRefusedSegments
    }
}

/// A segment the journal received and answered it would not write. It stays on this mac
/// until the owner removes it or the journal answers it differently.
public struct UnwrittenSegment: Equatable, Hashable, Sendable {
    public let day: String
    public let segment: String

    public init(day: String, segment: String) {
        self.day = day
        self.segment = segment
    }
}

/// Background sync service that walks days and uploads missing segments
/// All operations run off the main actor
public actor SyncService {
    /// What removing an unwritten segment did.
    public enum RemoveHeldResult: Equatable, Sendable {
        case removed
        /// A pass is running, or the folder couldn't be set aside. Nothing changed.
        case busy
        /// The segment isn't one the journal declined, as far as this service knows now.
        case notHeld
    }

    /// Progress event for UI updates
    public enum ProgressEvent: Sendable {
        case syncStarted
        case syncProgress(checked: Int, total: Int)
        case uploadStarted(segment: String)
        case uploadRetrying(segment: String, attempt: Int)
        case uploadSucceeded(segment: String, journalFingerprint: String, context: JournalUploadContext?)
        case uploadFailed(
            segment: String,
            error: String,
            healthReason: ObserverHealthFailureReason,
            requestedPath: String,
            context: JournalUploadContext? = nil
        )
        case journalContactSucceeded(context: JournalUploadContext?)
        /// The pass finished. `remaining` counts the segments it found that are still
        /// only on this mac and can still go on their own (not attempted, bounded,
        /// refused or unproven), so a finished pass never reads as caught up while any
        /// are left. `unwritten` lists the segments the journal answered it would not
        /// write: they wait on the owner, not on a retry, so they are not in `remaining`.
        case syncComplete(context: JournalUploadContext?, remaining: Int, unwritten: [UnwrittenSegment] = [])
        case syncBlocked(pendingCount: Int, reason: UploadError)
        case offline(error: String, healthReason: ObserverHealthFailureReason, requestedPath: String)
        case awaitingTunnel
        /// Local content cannot establish a complete transfer: no selectable media,
        /// changed metadata after media offload, or unreadable metadata. Independent
        /// segments can still sync.
        case segmentUnprovable(segment: String)
        /// Authoritative sealed queued segment count and primary-source breakdown.
        case waitingSnapshot(SegmentWaitingSnapshot)
    }

    struct ProgressEnvelope: Sendable {
        let event: ProgressEvent
        let context: JournalUploadContext?
        let epoch: UInt64
    }

    internal enum DiscoveredEntryKind: Sendable, Equatable {
        case directory
        case regularFile
        case unsupported
    }

    private enum ConfirmedSegmentRemoval: Sendable, Equatable {
        case finished
        case failed
        case stopped
    }

    internal struct DiscoveredCandidate: Sendable {
        let day: String
        let segmentURL: URL
        let media: [URL]
    }

    internal struct DiscoverySnapshot: Sendable {
        var candidatesByDay: [String: [DiscoveredCandidate]]
        var failure: Error?
        var preservedFailureFolders: Int = 0
        var hasInterruptedRecording = false

        // Keep the discovery result through every update, including the last upload.
        func waitingSnapshot(
            from queued: [UnwrittenSegment: SegmentPrimarySource],
            hasRefusedSegments: Bool = false
        ) -> SegmentWaitingSnapshot {
            var primaryCounts: [SegmentPrimarySource: Int] = [:]
            for primary in queued.values {
                primaryCounts[primary, default: 0] += 1
            }
            var result = SegmentWaitingSnapshot(
                total: queued.count,
                primaryCounts: primaryCounts,
                hasRefusedSegments: hasRefusedSegments
            )
            result.hasInterruptedRecording = hasInterruptedRecording || failure != nil
            return result
        }
    }

    public struct DiagnosticBacklog: Equatable, Sendable {
        let pendingCaptures: Int?
        let oldestPendingFolder: Date?
        let preservedFailureFolders: Int?
    }

    /// Read-only inventory. Pending means local captures without a current
    /// matching custody proof. Renamed failure folders have unknown delivery
    /// status and are reported separately, never submitted by this reader.
    public func readDiagnosticBacklog() -> DiagnosticBacklog {
        let snapshot = discover()
        guard snapshot.failure == nil else {
            return .init(pendingCaptures: nil, oldestPendingFolder: nil, preservedFailureFolders: nil)
        }
        var pending = 0
        var oldest: Date?
        var datesComplete = true
        for candidate in snapshot.candidatesByDay.values.flatMap({ $0 }) {
            let segment = candidate.segmentURL.lastPathComponent
            let metadata = readSegmentMetadata(segmentURL: candidate.segmentURL, segment: segment)
            guard !candidate.media.isEmpty || metadata != .missing else { continue }
            if let context = journalContext, metadata != .unreadable,
               !segmentNeedsUpload(segmentURL: candidate.segmentURL, day: candidate.day, segment: segment,
                                   filesToUpload: candidate.media, metadataState: metadata, context: context) {
                continue
            }
            pending += 1
            if let created = try? candidate.segmentURL.resourceValues(forKeys: [.creationDateKey]).creationDate {
                oldest = oldest.map { min($0, created) } ?? created
            } else {
                datesComplete = false
            }
        }
        return .init(pendingCaptures: pending, oldestPendingFolder: datesComplete ? oldest : nil,
                     preservedFailureFolders: snapshot.preservedFailureFolders)
    }

    internal enum SegmentMetadataState: Sendable, Equatable {
        case missing
        case present([String: IngestJSONValue])
        case unreadable
    }

    private enum UploadRetryOutcome: Sendable {
        case succeeded
        case blocked(Error)
        case transport(Error)
        case deviceScoped(DeviceScope, Error)
        case segmentScoped(SegmentScope, Error)
        case held
        case stopped
    }

    private struct SegmentAddress: Hashable, Sendable {
        let fingerprint: String
        let day: String
        let segment: String
        var source: String = ""
    }

    private struct DayReadAddress: Hashable, Sendable {
        let day: String
        var source: String = ""
    }

    private enum SegmentBoundKind: Sendable, Equatable {
        /// Non-retryable refusal from the journal (excluded from waiting counts across pacing cycles).
        case deterministic(status: Int, reasonCode: String?)
        /// Transient retryable answer from the journal (`bodyStatus == "retryable"` — stays in waiting counts).
        case retryable(status: Int, reasonCode: String?)
        case receivedNotWritten
    }

    private struct SegmentBound: Sendable {
        let kind: SegmentBoundKind
        var consecutive: Int
        var quietUntil: Date
    }

    // MARK: - Dependencies

    private let client: UploadClient
    private let resolver: HomeBaseURLResolver
    private let storageManager: StorageManager
    private let now: @Sendable () -> Date
    private let beforeRemovalStep: @Sendable () async -> Void
    private let persistAcknowledgment: @Sendable (IngestAcknowledgment, URL) throws -> Void
    private let removeItem: @Sendable (URL) throws -> Void
    private let renameItem: @Sendable (URL, URL) throws -> Void
    private let removeTree: @Sendable (URL) throws -> Void
    /// Segments whose last answer from the journal under `heldFingerprint` was that it
    /// would not write them, keyed by day and segment, with the folder discovery found.
    private var held: [UnwrittenSegment: URL] = [:]
    private var heldFingerprint: String?
    private let listDirectory: @Sendable (URL) throws -> [URL]
    private let classifyEntry: @Sendable (URL) throws -> DiscoveredEntryKind
    private let pairingCredentialStore: PairingCredentialStore?

    // MARK: - Configuration

    private var journalContext: JournalUploadContext?
    private var syncPaused: Bool = false
    private var preserveSyncedSegments: Bool = false

    // MARK: - Actor Memory (keyed by context)

    private var deviceQuietUntil: Date?
    private var segmentBounds: [SegmentAddress: SegmentBound] = [:]
    /// Segments that failed local upload preparation or exceeded protocol limits under the current context.
    private var blockedSegments: Set<SegmentAddress> = []

    // MARK: - State

    private var isSyncing = false
    private var followUpSyncRequested = false
    private var syncTask: Task<Void, Never>?
    private var ordinaryTrafficEpoch: UInt64 = 0
    private var activeSyncEpoch: UInt64?
    private var activeProgressContext: JournalUploadContext?
    private var activeProgressEpoch: UInt64?

    // MARK: - Event Stream

    private let progressEnvelopeContinuation: AsyncStream<ProgressEnvelope>.Continuation
    let progressEnvelopeStream: AsyncStream<ProgressEnvelope>

    // MARK: - Retry Configuration

    private let retryDelays: [TimeInterval]
    private let maxAttemptsPerPass: Int

    // MARK: - Initialization

    init(
        storageManager: StorageManager,
        client: UploadClient = UploadClient(),
        resolver: HomeBaseURLResolver,
        now: @escaping @Sendable () -> Date = Date.init,
        retryDelays: [TimeInterval] = [5, 30, 120, 300],
        maxAttemptsPerPass: Int = 3,
        beforeRemovalStep: @escaping @Sendable () async -> Void = {},
        persistAcknowledgment: @escaping @Sendable (IngestAcknowledgment, URL) throws -> Void = IngestAcknowledgmentStore.write,
        removeItem: @escaping @Sendable (URL) throws -> Void = { url in
            guard Darwin.unlink(url.path) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        },
        renameItem: @escaping @Sendable (URL, URL) throws -> Void = { source, destination in
            // RENAME_EXCL: an existing destination is never replaced.
            guard Darwin.renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        },
        listDirectory: @escaping @Sendable (URL) throws -> [URL] = { url in
            try FileManager.default.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )
        },
        classifyEntry: @escaping @Sendable (URL) throws -> DiscoveredEntryKind = { url in
            var info = stat()
            guard lstat(url.path, &info) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            let fileType = info.st_mode & mode_t(S_IFMT)
            if fileType == mode_t(S_IFDIR) {
                return .directory
            } else if fileType == mode_t(S_IFREG) {
                return .regularFile
            } else {
                return .unsupported
            }
        },
        removeTree: @escaping @Sendable (URL) throws -> Void = { url in
            try FileManager.default.removeItem(at: url)
        },
        pairingCredentialStore: PairingCredentialStore? = nil
    ) {
        self.removeTree = removeTree
        self.storageManager = storageManager
        self.client = client
        self.resolver = resolver
        self.now = now
        self.retryDelays = retryDelays
        self.maxAttemptsPerPass = max(maxAttemptsPerPass, 1)
        self.beforeRemovalStep = beforeRemovalStep
        self.persistAcknowledgment = persistAcknowledgment
        self.removeItem = removeItem
        self.renameItem = renameItem
        self.listDirectory = listDirectory
        self.classifyEntry = classifyEntry
        self.pairingCredentialStore = pairingCredentialStore

        (progressEnvelopeStream, progressEnvelopeContinuation) = AsyncStream<ProgressEnvelope>.makeStream()
    }

    // MARK: - Configuration

    /// Update paired-ingest configuration. The coherent journal upload context
    /// is the sync identity: changing it stops in-flight retries and clears the quiet-until maps.
    func configure(
        pairingIdentity: TunnelPairingIdentity?,
        journalFingerprint: JournalConnectionFingerprint?,
        syncPaused: Bool,
        preserveSyncedSegments: Bool = false
    ) {
        let newContext = JournalUploadContext(
            pairing: pairingIdentity,
            suppliedFingerprint: journalFingerprint,
            credentialRevision: pairingCredentialStore?.ordinarySyncRevision(for: pairingIdentity)
        )
        if newContext != self.journalContext {
            self.deviceQuietUntil = nil
            self.segmentBounds.removeAll()
            self.blockedSegments.removeAll()
        }
        // A declined segment belongs to the journal that declined it. Only another journal
        // clears the list: a context that goes away and comes back to the same journal, or a
        // credential rotation, keeps it.
        if let fingerprint = newContext?.fingerprint.value {
            if let heldFingerprint, heldFingerprint != fingerprint { held.removeAll() }
            heldFingerprint = fingerprint
        }
        self.journalContext = newContext
        self.syncPaused = syncPaused
        self.preserveSyncedSegments = preserveSyncedSegments
    }

    @discardableResult
    func revokeOrdinaryTraffic() -> UInt64 {
        ordinaryTrafficEpoch &+= 1
        followUpSyncRequested = false
        syncTask?.cancel()
        syncTask = nil
        return ordinaryTrafficEpoch
    }

    private func emitProgress(_ event: ProgressEvent) {
        progressEnvelopeContinuation.yield(ProgressEnvelope(
            event: event,
            context: activeProgressContext ?? journalContext,
            epoch: activeProgressEpoch ?? ordinaryTrafficEpoch
        ))
    }

    private func ordinarySyncIsCurrent(_ context: JournalUploadContext) -> Bool {
        journalContext == context && !syncPaused &&
            (pairingCredentialStore?.ordinarySyncIsCurrent(context) ?? true)
    }

    private func syncContextIsCurrent(_ context: JournalUploadContext, epoch: UInt64) -> Bool {
        ordinaryTrafficEpoch == epoch && activeSyncEpoch == epoch && ordinarySyncIsCurrent(context)
    }

    private func activeSyncContextIsCurrent(_ context: JournalUploadContext) -> Bool {
        guard let epoch = activeSyncEpoch else { return false }
        return syncContextIsCurrent(context, epoch: epoch)
    }

    private func withOrdinarySyncAdmission<T>(
        _ context: JournalUploadContext,
        operation: () throws -> T
    ) throws -> T? {
        guard let pairingCredentialStore else { return try operation() }
        return try pairingCredentialStore.withOrdinarySyncAdmission(context, operation: operation)
    }

    /// Read-only waiting snapshot of sealed segments genuinely queued to sync.
    private var countedSegments = Set<UnwrittenSegment>()

    public func scanWaitingSnapshot() -> SegmentWaitingSnapshot {
        countedSegments.removeAll(keepingCapacity: true)
        let snapshot = discover()
        guard snapshot.failure == nil else {
            return SegmentWaitingSnapshot(unavailable: true)
        }
        var waiting = computeWaitingSnapshot(
            candidatesByDay: snapshot.candidatesByDay,
            settledKeys: [],
            unprovableKeys: [],
            context: journalContext
        )
        waiting.hasInterruptedRecording = snapshot.hasInterruptedRecording
        return waiting
    }

    /// RemixQueue can seal a segment while startup discovery is reading it.
    /// Apply the same eligibility checks to that directory alone, at most once.
    func sealedWaitingDelta(at url: URL) -> SegmentWaitingSnapshot {
        let (day, segment) = convertSegmentPath(url)
        let key = UnwrittenSegment(day: day, segment: segment)
        guard !countedSegments.contains(key) else { return SegmentWaitingSnapshot() }
        let parent = url.deletingLastPathComponent()
        var failed = false
        guard parent.deletingLastPathComponent().standardizedFileURL.path == storageManager.baseDirectory.standardizedFileURL.path,
              !segment.hasSuffix(".failed"), !segment.hasSuffix(".incomplete"),
              (try? classifyEntry(parent)) == .directory,
              (try? classifyEntry(url)) == .directory,
              let media = uploadMedia(in: url, onFailure: { _ in failed = true }), !failed else {
            return SegmentWaitingSnapshot(unavailable: true)
        }
        let candidate = DiscoveredCandidate(day: day, segmentURL: url, media: media)
        return computeWaitingSnapshot(candidatesByDay: [day: [candidate]], settledKeys: [],
                                      unprovableKeys: [], context: journalContext)
    }

    private func isNonRetryableRefusalBound(for address: SegmentAddress) -> Bool {
        guard let bound = segmentBounds[address] else { return false }
        switch bound.kind {
        case .deterministic, .receivedNotWritten:
            return true
        case .retryable:
            return false
        }
    }

    private func hasRefusedDiscoveredSegments(
        in candidatesByDay: [String: [DiscoveredCandidate]],
        settledKeys: Set<UnwrittenSegment>,
        context: JournalUploadContext
    ) -> Bool {
        for (day, candidates) in candidatesByDay {
            for candidate in candidates {
                let segment = convertSegmentPath(candidate.segmentURL).segment
                let key = UnwrittenSegment(day: day, segment: segment)
                guard !settledKeys.contains(key) else { continue }
                if held[key] != nil {
                    return true
                }
                let address = SegmentAddress(fingerprint: context.fingerprint.value, day: day, segment: segment)
                if blockedSegments.contains(address) || isNonRetryableRefusalBound(for: address) {
                    return true
                }
            }
        }
        return false
    }

    private func computeWaitingSnapshot(
        candidatesByDay: [String: [DiscoveredCandidate]],
        settledKeys: Set<UnwrittenSegment>,
        unprovableKeys: Set<UnwrittenSegment>,
        context: JournalUploadContext?
    ) -> SegmentWaitingSnapshot {
        var total = 0
        var unavailable = false
        var hasRefusedSegments = false
        var primaryCounts: [SegmentPrimarySource: Int] = [:]
        for (day, candidates) in candidatesByDay {
            for candidate in candidates {
                let segment = convertSegmentPath(candidate.segmentURL).segment
                let key = UnwrittenSegment(day: day, segment: segment)
                guard !settledKeys.contains(key),
                      !unprovableKeys.contains(key) else {
                    continue
                }
                if held[key] != nil {
                    if let context, heldFingerprint == nil || heldFingerprint == context.fingerprint.value {
                        hasRefusedSegments = true
                    }
                    continue
                }
                guard let primary = SegmentPrimarySource.primary(forMediaURLs: candidate.media) else {
                    continue
                }
                let metadata = readSegmentMetadata(segmentURL: candidate.segmentURL, segment: segment)
                guard metadata != .unreadable else {
                    unavailable = true
                    continue
                }
                if let context {
                    let address = SegmentAddress(fingerprint: context.fingerprint.value, day: day, segment: segment)
                    if blockedSegments.contains(address) || isNonRetryableRefusalBound(for: address) {
                        hasRefusedSegments = true
                        continue
                    }
                    if !segmentNeedsUpload(
                        segmentURL: candidate.segmentURL,
                        day: day,
                        segment: segment,
                        filesToUpload: candidate.media,
                        metadataState: metadata,
                        context: context
                    ) {
                        continue
                    }
                }
                guard countedSegments.insert(key).inserted else { continue }
                total += 1
                primaryCounts[primary, default: 0] += 1
            }
        }
        return SegmentWaitingSnapshot(
            total: total,
            primaryCounts: primaryCounts,
            unavailable: unavailable,
            hasRefusedSegments: hasRefusedSegments
        )
    }

    /// Check if sync has a coherent journal upload context
    public var isConfigured: Bool {
        journalContext != nil
    }

    // MARK: - Sync Trigger

    /// Trigger a sync (debounced - coalesces rapid calls)
    public func triggerSync() {
        guard let context = journalContext, ordinarySyncIsCurrent(context) else { return }
        guard !isSyncing else {
            guard activeSyncEpoch == ordinaryTrafficEpoch else { return }
            followUpSyncRequested = true
            Logger.upload.info("Sync already in progress; a follow-up pass will run when it finishes")
            return
        }

        syncTask?.cancel()
        syncTask = Task {
            try? await Task.sleep(nanoseconds: 500_000_000)  // 0.5s
            guard !Task.isCancelled else { return }
            await sync()
        }
    }

    // MARK: - Declined segments

    private func unwrittenList() -> [UnwrittenSegment] {
        held.keys.sorted { ($0.day, $0.segment) > ($1.day, $1.segment) }
    }

    /// Removes a segment the journal declined, at the owner's request. It runs only between
    /// passes, with no suspension between its checks and setting the folder aside, so a pass
    /// can never find it half removed.
    public func removeHeld(day: String, segment: String) -> RemoveHeldResult {
        guard !isSyncing else { return .busy }
        let key = UnwrittenSegment(day: day, segment: segment)
        guard let folder = held[key] else { return .notHeld }
        let setAside = folder.deletingLastPathComponent()
            .appendingPathComponent(".\(folder.lastPathComponent).removing", isDirectory: true)
        do {
            try renameItem(folder, setAside)
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            forgetHeld(key)
            return .removed
        } catch {
            Logger.upload.error("Couldn't set aside declined segment \(segment, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return .busy
        }
        forgetHeld(key)
        do {
            try removeTree(setAside)
        } catch {
            Logger.upload.error("Couldn't delete removed segment \(setAside.lastPathComponent, privacy: .public) in \(day, privacy: .public); the next pass tries again")
        }
        return .removed
    }

    private func forgetHeld(_ key: UnwrittenSegment) {
        held.removeValue(forKey: key)
        if let fingerprint = journalContext?.fingerprint.value ?? heldFingerprint {
            segmentBounds.removeValue(forKey: SegmentAddress(fingerprint: fingerprint, day: key.day, segment: key.segment))
        }
    }

    /// Finishes removals whose delete didn't complete. The set-aside folders are hidden, so
    /// neither discovery nor recovery ever enters them.
    private func sweepRemovedSegments() {
        let fm = FileManager.default
        guard let days = try? fm.contentsOfDirectory(
            at: storageManager.baseDirectory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) else { return }
        for day in days {
            guard let entries = try? fm.contentsOfDirectory(at: day, includingPropertiesForKeys: nil, options: []) else { continue }
            for entry in entries {
                let name = entry.lastPathComponent
                guard name.hasPrefix("."), name.hasSuffix(".removing") else { continue }
                do {
                    try removeTree(entry)
                } catch {
                    Logger.upload.error("Couldn't delete removed segment \(name, privacy: .public) in \(day.lastPathComponent, privacy: .public)")
                }
            }
        }
    }

    // MARK: - Full Sync

    /// Perform full sync: local discovery, unacknowledged segment upload, idle probe, cleanup
    public func sync() async {
        guard !syncPaused else {
            Logger.upload.info("Sync paused, skipping")
            return
        }

        guard let context = journalContext else {
            Logger.upload.info("Sync not configured, skipping")
            return
        }
        guard !isSyncing else {
            Logger.upload.info("Sync already in progress")
            return
        }

        let epoch = ordinaryTrafficEpoch
        activeSyncEpoch = epoch
        activeProgressContext = context
        activeProgressEpoch = epoch
        defer {
            activeSyncEpoch = nil
            activeProgressContext = nil
            activeProgressEpoch = nil
        }
        guard syncContextIsCurrent(context, epoch: epoch) else { return }

        isSyncing = true
        emitProgress(.syncStarted)
        sweepRemovedSegments()

        defer {
            isSyncing = false
            if followUpSyncRequested {
                followUpSyncRequested = false
                if syncContextIsCurrent(context, epoch: epoch) { triggerSync() }
            }
        }

        let snapshot = discover()
        var blockedUploads = 0
        var uploadBlockReason: UploadError?

        // Local Finish: process already-confirmed segments before tunnel/probe checks
        var candidatesByDay = snapshot.candidatesByDay
        for (day, candidates) in candidatesByDay {
            var remainingCandidates: [DiscoveredCandidate] = []
            for candidate in candidates {
                guard activeSyncContextIsCurrent(context) else { return }
                let segmentURL = candidate.segmentURL
                let (_, segment) = convertSegmentPath(segmentURL)
                let ackURL = IngestAcknowledgmentStore.acknowledgmentURL(segmentDirectory: segmentURL, segment: segment)
                let ackFileExists = FileManager.default.fileExists(atPath: ackURL.path)
                let maybeAck = ackFileExists ? IngestAcknowledgmentStore.read(from: ackURL) : nil

                if candidate.media.isEmpty {
                    if !ackFileExists {
                        let entries = (try? FileManager.default.contentsOfDirectory(
                            at: segmentURL,
                            includingPropertiesForKeys: nil,
                            options: []
                        )) ?? []
                        let isSidecarOnly = entries.allSatisfy { url in
                            Self.isSegmentBookkeeping(name: url.lastPathComponent, segment: segment)
                        }
                        if isSidecarOnly {
                            Logger.upload.info("Segment \(segment, privacy: .public) had no upload media and only sidecars")
                            let removal = await removeConfirmedSegment(
                                segmentURL: segmentURL,
                                day: day,
                                segment: segment,
                                context: context,
                                mode: .remnant(unreadableSourceIDs: [])
                            )
                            switch removal {
                            case .finished, .failed:
                                continue
                            case .stopped:
                                return
                            }
                        } else {
                            remainingCandidates.append(candidate)
                        }
                    } else {
                        let unreadableIDs: [String] = {
                            if let ack = maybeAck,
                               case .object(let dict) = ack.payload.meta["unreadable_audio_sources"],
                               case .array(let sourceArray) = dict["source_ids"] {
                                return sourceArray.compactMap { item in
                                    if case .string(let s) = item { return s }
                                    return nil
                                }
                            }
                            return []
                        }()
                        let removal = await removeConfirmedSegment(
                            segmentURL: segmentURL,
                            day: day,
                            segment: segment,
                            context: context,
                            mode: .remnant(unreadableSourceIDs: unreadableIDs)
                        )
                        switch removal {
                        case .finished, .failed:
                            continue
                        case .stopped:
                            return
                        }
                    }
                } else {
                    if let ack = maybeAck,
                       ack.journalFingerprint == context.fingerprint.value,
                       ack.day == day,
                       ack.submittedSegment == segment {
                        var allMatched = true
                        for uploadURL in candidate.media {
                            let fileName = uploadURL.lastPathComponent
                            guard let proof = ack.payload.files.first(where: { $0.submitted == fileName }) else {
                                allMatched = false
                                break
                            }
                            guard let values = try? uploadURL.resourceValues(forKeys: [URLResourceKey.fileSizeKey]),
                                  let size = values.fileSize,
                                  UInt64(size) == proof.size else {
                                allMatched = false
                                break
                            }
                            guard let localSHA = client.sha256(of: uploadURL),
                                  localSHA == proof.sha256 else {
                                allMatched = false
                                break
                            }
                        }

                        if allMatched {
                            let removal = await removeConfirmedSegment(
                                segmentURL: segmentURL,
                                day: day,
                                segment: segment,
                                context: context,
                                mode: .acknowledged(ack)
                            )
                            switch removal {
                            case .finished, .failed:
                                continue
                            case .stopped:
                                return
                            }
                        } else {
                            await beforeRemovalStep()
                            guard activeSyncContextIsCurrent(context) else { return }
                            do {
                                guard try withOrdinarySyncAdmission(context, operation: {
                                    try removeItem(ackURL)
                                    return true
                                }) == true else { return }
                            } catch {
                                Logger.upload.error("Failed to remove mismatched ack for segment \(segment, privacy: .public): \(error.localizedDescription, privacy: .public)")
                            }
                            remainingCandidates.append(candidate)
                        }
                    } else {
                        remainingCandidates.append(candidate)
                    }
                }
            }
            if remainingCandidates.isEmpty {
                candidatesByDay.removeValue(forKey: day)
            } else {
                candidatesByDay[day] = remainingCandidates
            }
        }

        // Declined and blocked segments that discovery no longer finds have left this mac.
        if snapshot.failure == nil {
            var present = Set<UnwrittenSegment>()
            var presentAddresses = Set<SegmentAddress>()
            for (day, candidates) in candidatesByDay {
                for candidate in candidates {
                    let segment = convertSegmentPath(candidate.segmentURL).segment
                    present.insert(UnwrittenSegment(day: day, segment: segment))
                    presentAddresses.insert(SegmentAddress(fingerprint: context.fingerprint.value, day: day, segment: segment))
                }
            }
            held = held.filter { present.contains($0.key) }
            blockedSegments = blockedSegments.filter { presentAddresses.contains($0) }
        }
        // Decided once, at one instant: declined segments still inside their bound are not
        // walked, so they never count as syncing.
        let passStart = self.now()
        var skipHeld = Set<UnwrittenSegment>()
        for (day, candidates) in candidatesByDay {
            for candidate in candidates {
                let segment = convertSegmentPath(candidate.segmentURL).segment
                let key = UnwrittenSegment(day: day, segment: segment)
                guard held[key] != nil else { continue }
                let address = SegmentAddress(fingerprint: context.fingerprint.value, day: day, segment: segment)
                if let bound = segmentBounds[address], bound.quietUntil > passStart {
                    skipHeld.insert(key)
                }
            }
        }
        struct PassCandidatePrep {
            let metadata: SegmentMetadataState
            let needsUpload: Bool
        }
        var passPrep: [UnwrittenSegment: PassCandidatePrep] = [:]
        var queuedPrimaryByKey: [UnwrittenSegment: SegmentPrimarySource] = [:]
        for (day, candidates) in candidatesByDay {
            for candidate in candidates {
                let segment = convertSegmentPath(candidate.segmentURL).segment
                let key = UnwrittenSegment(day: day, segment: segment)
                let metadata = readSegmentMetadata(segmentURL: candidate.segmentURL, segment: segment)
                let needsUpload: Bool
                if candidate.media.isEmpty || metadata == .unreadable {
                    needsUpload = false
                } else {
                    needsUpload = segmentNeedsUpload(
                        segmentURL: candidate.segmentURL,
                        day: day,
                        segment: segment,
                        filesToUpload: candidate.media,
                        metadataState: metadata,
                        context: context
                    )
                }
                passPrep[key] = PassCandidatePrep(metadata: metadata, needsUpload: needsUpload)
                let address = SegmentAddress(fingerprint: context.fingerprint.value, day: day, segment: segment)
                if needsUpload,
                   held[key] == nil,
                   !blockedSegments.contains(address),
                   !isNonRetryableRefusalBound(for: address),
                   let primary = SegmentPrimarySource.primary(forMediaURLs: candidate.media) {
                    queuedPrimaryByKey[key] = primary
                }
            }
        }
        var settledKeys = Set<UnwrittenSegment>()
        func currentWaitingSnapshot() -> SegmentWaitingSnapshot {
            snapshot.waitingSnapshot(
                from: queuedPrimaryByKey,
                hasRefusedSegments: hasRefusedDiscoveredSegments(
                    in: candidatesByDay,
                    settledKeys: settledKeys,
                    context: context
                )
            )
        }
        emitProgress(.waitingSnapshot(currentWaitingSnapshot()))
        let totalSegments = candidatesByDay.values.reduce(0) { $0 + $1.count } - skipHeld.count

        if let failure = snapshot.failure, totalSegments == 0 {
            Logger.upload.info("Discovery incomplete: \(failure.localizedDescription, privacy: .public)")
            emitProgress(.offline(
                error: failure.localizedDescription,
                healthReason: .uploadFailed,
                requestedPath: ""
            ))
            return
        }

        let serverURL: String
        switch await resolver.resolve() {
        case .url(let resolved):
            serverURL = resolved
        case .held:
            emitProgress(.awaitingTunnel)
            return
        }
        guard syncContextIsCurrent(context, epoch: epoch) else {
            if let candidate = candidatesByDay.values.flatMap({ $0 }).first {
                _ = failClosedForConfigChange(segment: convertSegmentPath(candidate.segmentURL).segment, context: context)
            }
            return
        }

        let currentTime = self.now()
        let today = IngestDayKey.string(from: currentTime)

        // Pass-local day reads cache: never store a listing on the actor.
        // A prior pass's response is not custody after the journal may have changed.
        var passDayReads: [DayReadAddress: Result<IngestProtocolV3.SegmentsDay, DayReadClass>] = [:]

        // Device-quiet window active: skip upload walk, probe today only
        if let quietUntil = self.deviceQuietUntil, currentTime < quietUntil {
            Logger.upload.info("Device quiet until \(quietUntil, privacy: .public), probing today only")
            let probeResult = await self.readDayCached(day: today, serverURL: serverURL, client: client, cache: &passDayReads)
            guard syncContextIsCurrent(context, epoch: epoch) else { return }
            switch probeResult {
            case .success:
                emitProgress(.journalContactSucceeded(context: context))
                let waiting = currentWaitingSnapshot()
                emitProgress(.waitingSnapshot(waiting))
                emitProgress(.syncComplete(context: context, remaining: waiting.total, unwritten: unwrittenList()))
            case .failure(let classification):
                handleProbeFailure(classification: classification, day: today)
            }
            return
        }

        var checked = 0
        // Segments this pass settled: delivered, already acknowledged, or removed by the
        // journal. Every other outcome leaves the segment waiting on this mac.
        var settled = 0
        var didPOST = false
        var hasYieldedContact = false

        // Walk candidates newest day to oldest day, newest segment to oldest segment
        for (day, localCandidates) in candidatesByDay.sorted(by: { $0.key > $1.key }) {
            emitProgress(.syncProgress(checked: checked, total: totalSegments))

            for candidate in localCandidates {
                let segmentURL = candidate.segmentURL
                let (_, segment) = convertSegmentPath(segmentURL)
                let heldKey = UnwrittenSegment(day: day, segment: segment)
                if skipHeld.contains(heldKey) { continue }
                let address = SegmentAddress(fingerprint: context.fingerprint.value, day: day, segment: segment)
                let prep = passPrep[heldKey]
                let metaState = prep?.metadata ?? readSegmentMetadata(segmentURL: segmentURL, segment: segment)
                let filesToUpload = candidate.media

                if filesToUpload.isEmpty {
                    Logger.upload.info("Segment \(segment, privacy: .public): no files available to establish a hold")
                    queuedPrimaryByKey.removeValue(forKey: heldKey)
                    emitProgress(.segmentUnprovable(segment: segment))
                    checked += 1
                    emitProgress(.waitingSnapshot(currentWaitingSnapshot()))
                    emitProgress(.syncProgress(checked: checked, total: totalSegments))
                    continue
                }

                if metaState == .unreadable {
                    Logger.upload.info("Segment \(segment, privacy: .public): unreadable metadata, marking unprovable")
                    queuedPrimaryByKey.removeValue(forKey: heldKey)
                    emitProgress(.segmentUnprovable(segment: segment))
                    checked += 1
                    emitProgress(.waitingSnapshot(currentWaitingSnapshot()))
                    emitProgress(.syncProgress(checked: checked, total: totalSegments))
                    continue
                }

                let needsUpload = prep?.needsUpload ?? segmentNeedsUpload(
                    segmentURL: segmentURL,
                    day: day,
                    segment: segment,
                    filesToUpload: filesToUpload,
                    metadataState: metaState,
                    context: context
                )

                if !needsUpload {
                    settled += 1
                    settledKeys.insert(heldKey)
                    queuedPrimaryByKey.removeValue(forKey: heldKey)
                    held.removeValue(forKey: heldKey)
                    blockedSegments.remove(address)
                    self.segmentBounds.removeValue(forKey: address)
                }

                if needsUpload {
                    if let bound = self.segmentBounds[address], bound.quietUntil > self.now() {
                        Logger.upload.info("Segment \(segment, privacy: .public): skipped (bound active)")
                        checked += 1
                        emitProgress(.waitingSnapshot(currentWaitingSnapshot()))
                        emitProgress(.syncProgress(checked: checked, total: totalSegments))
                        continue
                    }

                    Logger.upload.info("Segment \(segment, privacy: .public) needs upload...")
                    didPOST = true
                    let outcome = await uploadSegmentWithRetry(
                        segmentURL: segmentURL,
                        day: day,
                        segment: segment,
                        filesToUpload: filesToUpload,
                        metadataState: metaState,
                        context: context
                    )
                    guard syncContextIsCurrent(context, epoch: epoch) else { return }

                    switch outcome {
                    case .blocked(let error):
                        blockedUploads += 1
                        blockedSegments.insert(address)
                        queuedPrimaryByKey.removeValue(forKey: heldKey)
                        if error as? UploadError == .invalidRequest {
                            uploadBlockReason = .invalidRequest
                        } else if uploadBlockReason == nil {
                            uploadBlockReason = .preparationFailed
                        }
                    case .succeeded:
                        settled += 1
                        settledKeys.insert(heldKey)
                        queuedPrimaryByKey.removeValue(forKey: heldKey)
                        held.removeValue(forKey: heldKey)
                        blockedSegments.remove(address)
                        self.segmentBounds.removeValue(forKey: address)
                        emitProgress(.journalContactSucceeded(context: context))
                        hasYieldedContact = true
                        let ackURL = IngestAcknowledgmentStore.acknowledgmentURL(segmentDirectory: segmentURL, segment: segment)
                        if let ack = IngestAcknowledgmentStore.read(from: ackURL) {
                            let removal = await removeConfirmedSegment(
                                segmentURL: segmentURL,
                                day: day,
                                segment: segment,
                                context: context,
                                mode: .acknowledged(ack)
                            )
                            if removal == .stopped {
                                return
                            }
                        }

                    case .held:
                        emitProgress(.waitingSnapshot(currentWaitingSnapshot()))
                        emitProgress(.awaitingTunnel)
                        return

                    case .stopped:
                        return

                    case .deviceScoped(let scope, let error):
                        let healthReason: ObserverHealthFailureReason
                        switch scope {
                        case .revoked:
                            healthReason = .pairingRevoked
                        case .notServing:
                            healthReason = .journalNotServing
                        case .journalRefused(let reasonCode):
                            healthReason = .journalRefused(reasonCode: reasonCode)
                        }
                        if case .journalRefused = scope {
                            if let uploadErr = error as? UploadError, case .serverError(let s) = uploadErr, s.statusCode == 503 {
                                // 503 does not set deviceQuietUntil
                            } else {
                                self.deviceQuietUntil = self.now().addingTimeInterval(3600)
                            }
                        } else {
                            self.deviceQuietUntil = self.now().addingTimeInterval(3600)
                        }
                        emitProgress(.waitingSnapshot(currentWaitingSnapshot()))
                        emitProgress(.offline(
                            error: error.localizedDescription,
                            healthReason: healthReason,
                            requestedPath: IngestProtocolV3.uploadPath
                        ))
                        return

                    case .segmentScoped(let scope, let error):
                        emitProgress(.journalContactSucceeded(context: context))
                        hasYieldedContact = true
                        let nowTime = self.now()
                        switch scope {
                        case .segmentRemoved:
                            settled += 1
                            settledKeys.insert(heldKey)
                            queuedPrimaryByKey.removeValue(forKey: heldKey)
                            held.removeValue(forKey: heldKey)
                            blockedSegments.remove(address)
                            self.segmentBounds.removeValue(forKey: address)
                            Logger.upload.notice("Segment \(segment, privacy: .public) day=\(day, privacy: .public): segment_removed")
                            let unreadableIDs: [String] = {
                                if case .present(let m) = metaState,
                                   case .object(let dict) = m["unreadable_audio_sources"],
                                   case .array(let sourceArray) = dict["source_ids"] {
                                    return sourceArray.compactMap { item in
                                        if case .string(let s) = item { return s }
                                        return nil
                                    }
                                }
                                return []
                            }()
                            let removal = await removeConfirmedSegment(
                                segmentURL: segmentURL,
                                day: day,
                                segment: segment,
                                context: context,
                                mode: .segmentRemoved(unreadableSourceIDs: unreadableIDs)
                            )
                            if removal == .stopped {
                                return
                            }

                        case .receivedNotWritten:
                            held[heldKey] = segmentURL
                            queuedPrimaryByKey.removeValue(forKey: heldKey)
                            self.segmentBounds[address] = SegmentBound(
                                kind: .receivedNotWritten,
                                consecutive: 1,
                                quietUntil: nowTime.addingTimeInterval(86400)
                            )
                            Logger.upload.info("Segment \(segment, privacy: .public) day=\(day, privacy: .public): disposition_received_not_written")

                        case .deterministic(let status, let reasonCode):
                            held.removeValue(forKey: heldKey)
                            if let uploadErr = error as? UploadError, case .serverError(let s) = uploadErr, s.bodyStatus == "retryable" {
                                let existing = self.segmentBounds[address]
                                // If previously non-retryable refused, keep refusal latched across retryable answers.
                                let kind: SegmentBoundKind
                                if let existing, case .deterministic = existing.kind {
                                    kind = existing.kind
                                } else {
                                    kind = .retryable(status: status, reasonCode: reasonCode)
                                }
                                self.segmentBounds[address] = SegmentBound(
                                    kind: kind,
                                    consecutive: existing?.consecutive ?? 0,
                                    quietUntil: nowTime.addingTimeInterval(3600)
                                )
                            } else {
                                var consecutive = 1
                                if let existing = self.segmentBounds[address], existing.kind == .deterministic(status: status, reasonCode: reasonCode) {
                                    consecutive = existing.consecutive + 1
                                }
                                let windowSecs: TimeInterval = consecutive >= 3 ? 86400 : 3600
                                self.segmentBounds[address] = SegmentBound(
                                    kind: .deterministic(status: status, reasonCode: reasonCode),
                                    consecutive: consecutive,
                                    quietUntil: nowTime.addingTimeInterval(windowSecs)
                                )
                            }
                            if isNonRetryableRefusalBound(for: address) {
                                queuedPrimaryByKey.removeValue(forKey: heldKey)
                            } else if let primary = SegmentPrimarySource.primary(forMediaURLs: filesToUpload) {
                                queuedPrimaryByKey[heldKey] = primary
                            }
                            let token = reasonCode.map { "http_\(status)_\($0)" } ?? "http_\(status)"
                            Logger.upload.info("Segment \(segment, privacy: .public) day=\(day, privacy: .public): \(token, privacy: .public)")
                        }

                    case .transport(let error):
                        let liveness = await self.readDayCached(day: today, serverURL: serverURL, client: client, cache: &passDayReads)
                        guard syncContextIsCurrent(context, epoch: epoch) else { return }
                        switch liveness {
                        case .success:
                            if !hasYieldedContact {
                                emitProgress(.journalContactSucceeded(context: context))
                                hasYieldedContact = true
                            }
                        case .failure(let classification):
                            emitProgress(.waitingSnapshot(currentWaitingSnapshot()))
                            handleProbeFailure(classification: classification, day: today, fallbackError: error)
                            return
                        }
                    }
                }

                checked += 1
                emitProgress(.waitingSnapshot(currentWaitingSnapshot()))
                emitProgress(.syncProgress(checked: checked, total: totalSegments))
            }
        }

        // Idle probe: if no POST was made and today was not read and discovery succeeded
        if !didPOST && passDayReads[DayReadAddress(day: today, source: "")] == nil && snapshot.failure == nil {
            let probeResult = await self.readDayCached(day: today, serverURL: serverURL, client: client, cache: &passDayReads)
            guard syncContextIsCurrent(context, epoch: epoch) else { return }
            switch probeResult {
            case .success:
                emitProgress(.journalContactSucceeded(context: context))
            case .failure(let classification):
                emitProgress(.waitingSnapshot(currentWaitingSnapshot()))
                handleProbeFailure(classification: classification, day: today)
                return
            }
        }

        countedSegments = Set(queuedPrimaryByKey.keys)
        let finalWaiting = currentWaitingSnapshot()
        emitProgress(.waitingSnapshot(finalWaiting))

        // Discovery failure after walk
        if let failure = snapshot.failure {
            Logger.upload.info("Sync finished with discovery failure: \(failure.localizedDescription, privacy: .public)")
            emitProgress(.offline(
                error: failure.localizedDescription,
                healthReason: .uploadFailed,
                requestedPath: ""
            ))
            return
        }

        if blockedUploads > 0 {
            emitProgress(.syncBlocked(pendingCount: blockedUploads, reason: uploadBlockReason ?? .preparationFailed))
        }
        guard syncContextIsCurrent(context, epoch: epoch) else { return }
        emitProgress(.syncComplete(context: context, remaining: finalWaiting.total, unwritten: unwrittenList()))
        Logger.upload.info("Sync complete, \(finalWaiting.total, privacy: .public) still on this mac")
    }

    private func handleProbeFailure(
        classification: DayReadClass,
        day: String,
        fallbackError: Error? = nil
    ) {
        switch classification {
        case .journalRejectedDay(let d, let reason):
            emitProgress(.offline(
                error: "journal rejected day \(d)",
                healthReason: .journalRejectedDay(day: d, reasonCode: reason),
                requestedPath: IngestProtocolV3.segmentsDayPath(d)
            ))
        case .notServing:
            self.deviceQuietUntil = self.now().addingTimeInterval(3600)
            emitProgress(.offline(
                error: "not serving",
                healthReason: .journalNotServing,
                requestedPath: IngestProtocolV3.segmentsDayPath(day)
            ))
        case .journalRefused(let reason):
            if reason == "pairing_identity_unavailable" || reason == "foreign_stream_binding" {
                self.deviceQuietUntil = self.now().addingTimeInterval(3600)
            }
            emitProgress(.offline(
                error: "journal refused",
                healthReason: .journalRefused(reasonCode: reason),
                requestedPath: IngestProtocolV3.segmentsDayPath(day)
            ))
        case .revoked:
            self.deviceQuietUntil = self.now().addingTimeInterval(3600)
            emitProgress(.offline(
                error: "revoked",
                healthReason: .pairingRevoked,
                requestedPath: IngestProtocolV3.segmentsDayPath(day)
            ))
        case .undecoded:
            emitProgress(.offline(
                error: "undecoded response",
                healthReason: .uploadInvalidResponse,
                requestedPath: IngestProtocolV3.segmentsDayPath(day)
            ))
        case .listingFailed:
            emitProgress(.offline(
                error: fallbackError?.localizedDescription ?? "listing failed",
                healthReason: .httpStatus(500),
                requestedPath: IngestProtocolV3.segmentsDayPath(day)
            ))
        case .transport:
            let healthReason = fallbackError.map { observerHealthFailureReason(from: $0) } ?? .uploadFailed
            emitProgress(.offline(
                error: fallbackError?.localizedDescription ?? "transport failure",
                healthReason: healthReason,
                requestedPath: IngestProtocolV3.segmentsDayPath(day)
            ))
        }
    }

    private func resolvedServerURL() async throws -> String {
        switch await resolver.resolve() {
        case .url(let resolved):
            return resolved
        case .held:
            throw UploadError.invalidResponse
        }
    }

    // MARK: - File Comparison

    /// Check if a segment needs upload by checking durable acknowledgment sidecar.
    /// Without a usable acknowledgment covering local files and metadata for the
    /// current journal, upload is needed.
    private func segmentNeedsUpload(
        segmentURL: URL,
        day: String,
        segment: String,
        filesToUpload: [URL],
        metadataState: SegmentMetadataState,
        context: JournalUploadContext
    ) -> Bool {
        let effectiveMetadataState = Self.applyingCaptureTimeZone(segmentURL: segmentURL, sidecar: metadataState)
        guard effectiveMetadataState != .unreadable else {
            return false
        }
        let ackURL = IngestAcknowledgmentStore.acknowledgmentURL(segmentDirectory: segmentURL, segment: segment)
        guard let ack = IngestAcknowledgmentStore.read(from: ackURL) else {
            return true
        }
        guard ack.journalFingerprint == context.fingerprint.value,
              ack.day == day,
              ack.submittedSegment == segment else {
            return true
        }

        let expectedMeta: [String: IngestJSONValue]
        if case .present(let m) = effectiveMetadataState {
            expectedMeta = m
        } else {
            expectedMeta = [:]
        }
        guard ack.payload.meta == expectedMeta else {
            return true
        }

        let ackFilesByName = Dictionary(uniqueKeysWithValues: ack.payload.files.map { ($0.submitted, $0) })
        for fileURL in filesToUpload {
            let name = fileURL.lastPathComponent
            guard let proof = ackFilesByName[name] else {
                return true
            }
            guard proof.matchesLocalFileForUpload(fileURL, sha256Calculator: client.sha256) else {
                return true
            }
        }

        return false
    }

    // MARK: - Upload with Retry

    private func uploadSegmentWithRetry(
        segmentURL: URL,
        day: String,
        segment: String,
        filesToUpload: [URL],
        metadataState: SegmentMetadataState,
        context: JournalUploadContext
    ) async -> UploadRetryOutcome {
        let effectiveMetadataState = Self.applyingCaptureTimeZone(segmentURL: segmentURL, sidecar: metadataState)
        guard effectiveMetadataState != .unreadable else {
            return .segmentScoped(
                .deterministic(status: 400, reasonCode: "unreadable_metadata"),
                UploadError.invalidResponse
            )
        }

        let meta: [String: IngestJSONValue]? = {
            switch effectiveMetadataState {
            case .present(let m): return m
            case .missing: return nil
            case .unreadable: return nil
            }
        }()

        let fm = FileManager.default
        let tempBodyURL = fm.temporaryDirectory.appendingPathComponent("upload-\(UUID().uuidString).tmp")
        defer { try? fm.removeItem(at: tempBodyURL) }

        var prepared: PreparedIngestV3Upload
        do {
            prepared = try client.prepareUpload(
                day: day,
                segment: segment,
                mediaFiles: filesToUpload,
                metadata: meta,
                bodyURL: tempBodyURL
            )
        } catch {
            // Segment-local preparation/size failures stay silent on owner surfaces:
            // preserve the file on disk and report diagnostic evidence without colliding
            // with device-level upload errors.
            Logger.upload.info("Segment \(segment, privacy: .public) locally blocked during preparation: \(error.localizedDescription, privacy: .public)")
            return .blocked(error)
        }

        var attempts = 0

        while attempts < maxAttemptsPerPass {
            guard activeSyncContextIsCurrent(context), let attemptContext = journalContext, attemptContext == context else {
                return failClosedForConfigChange(segment: segment, context: context)
            }

            let serverURL: String
            switch await resolver.resolve() {
            case .url(let resolved):
                serverURL = resolved
            case .held:
                return .held
            }

            guard activeSyncContextIsCurrent(attemptContext) else {
                return failClosedForConfigChange(segment: segment, context: attemptContext)
            }

            guard let uploadURL = URL(string: "\(serverURL)\(IngestProtocolV3.uploadPath)") else {
                return .transport(UploadError.invalidURL)
            }
            prepared.request.url = uploadURL

            attempts += 1

            if attempts == 1 {
                emitProgress(.uploadStarted(segment: segment))
            } else {
                emitProgress(.uploadRetrying(segment: segment, attempt: attempts))
            }

            let result = await client.uploadStaged(prepared: prepared)

            guard activeSyncContextIsCurrent(attemptContext) else {
                return failClosedForConfigChange(segment: segment, context: attemptContext)
            }

            switch result {
            case .success(let info):
                let ackURL = IngestAcknowledgmentStore.acknowledgmentURL(segmentDirectory: segmentURL, segment: segment)
                let previousAck = IngestAcknowledgmentStore.read(from: ackURL)
                let stagedByName = Dictionary(uniqueKeysWithValues: prepared.stagedParts.map { ($0.submitted, $0) })
                let acknowledgedFiles = info.response.fileDescriptors.map { descriptor in
                    IngestAcknowledgedFileProof(
                        submitted: descriptor.submitted,
                        sha256: descriptor.sha256,
                        size: descriptor.size,
                        written: descriptor.written,
                        localVersion: stagedByName[descriptor.submitted]?.localVersion,
                        disposition: descriptor.disposition
                    )
                }
                let newPayload = IngestAcknowledgmentPayload(files: acknowledgedFiles, meta: info.response.meta)
                let newAck = IngestAcknowledgment.successor(
                    previous: previousAck,
                    journalFingerprint: attemptContext.fingerprint.value,
                    day: day,
                    submittedSegment: segment,
                    storedSegmentKey: info.storedSegmentKey,
                    status: info.status,
                    newPayload: newPayload,
                    segmentDirectory: segmentURL,
                    sha256Calculator: client.sha256
                )

                do {
                    guard try withOrdinarySyncAdmission(attemptContext, operation: {
                        try persistAcknowledgment(newAck, ackURL)
                        return true
                    }) == true else { return .stopped }
                } catch {
                    Logger.upload.error("Failed to persist ingest acknowledgment for \(segment, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    emitProgress(.uploadFailed(
                        segment: segment,
                        error: "Ingest acknowledgment persistence failed: \(error.localizedDescription)",
                        healthReason: .uploadFailed,
                        requestedPath: IngestProtocolV3.uploadPath,
                        context: attemptContext
                    ))
                    return .transport(error)
                }

                emitProgress(.uploadSucceeded(
                    segment: segment,
                    journalFingerprint: attemptContext.fingerprint.value,
                    context: attemptContext
                ))
                return .succeeded

            case .failure(let error):
                let classification = classifyUpload(error)
                switch classification {
                case .deviceScoped(let scope):
                    Logger.upload.info("Upload attempt failed (device-scoped): \(sanitizedObserverHealthErrorReason(observerHealthFailureReason(from: error)), privacy: .public)")
                    return .deviceScoped(scope, error)

                case .segmentScoped(let scope):
                    Logger.upload.info("Upload attempt failed (segment-scoped): \(sanitizedObserverHealthErrorReason(observerHealthFailureReason(from: error)), privacy: .public)")
                    return .segmentScoped(scope, error)

                case .transport:
                    let healthReason = observerHealthFailureReason(from: error)
                    Logger.upload.info("Attempt \(attempts, privacy: .public) failed: \(sanitizedObserverHealthErrorReason(healthReason), privacy: .public)")

                    if attempts >= maxAttemptsPerPass {
                        emitProgress(.uploadFailed(
                            segment: segment,
                            error: error.localizedDescription,
                            healthReason: healthReason,
                            requestedPath: IngestProtocolV3.uploadPath,
                            context: attemptContext
                        ))
                        return .transport(error)
                    }

                    let delay: TimeInterval
                    if attempts <= retryDelays.count {
                        delay = retryDelays[attempts - 1]
                    } else {
                        delay = 300
                    }

                    Logger.upload.info("Retrying in \(Int(delay), privacy: .public)s...")
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                }
            }
        }

        return .transport(UploadError.invalidResponse)
    }

    private func failClosedForConfigChange(segment: String, context: JournalUploadContext) -> UploadRetryOutcome {
        Logger.upload.info("Config changed during retry, aborting: \(sanitizedObserverHealthErrorReason(.configChanged), privacy: .public)")
        emitProgress(.uploadFailed(
            segment: segment,
            error: "Config changed",
            healthReason: .configChanged,
            requestedPath: IngestProtocolV3.uploadPath,
            context: context
        ))
        return .stopped
    }

    // MARK: - Discovery

    /// Perform a single non-following discovery walk of the capture hierarchy.
    internal func discover() -> DiscoverySnapshot {
        var candidatesByDay: [String: [DiscoveredCandidate]] = [:]
        var firstFailure: Error?
        var preservedFailureFolders = 0
        var hasInterruptedRecording = false

        func recordFailure(_ error: Error) {
            if firstFailure == nil {
                firstFailure = error
                Logger.upload.info("Discovery incomplete: \(error.localizedDescription, privacy: .public)")
            } else {
                Logger.upload.info("Discovery encountered additional error: \(error.localizedDescription, privacy: .public)")
            }
        }

        let dateURLs: [URL]
        do {
            dateURLs = try listDirectory(storageManager.baseDirectory)
        } catch {
            let nsError = error as NSError
            if nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileReadNoSuchFileError {
                return DiscoverySnapshot(candidatesByDay: [:], failure: nil)
            }
            recordFailure(error)
            return DiscoverySnapshot(candidatesByDay: [:], failure: firstFailure)
        }

        for dateURL in dateURLs {
            let dateKind: DiscoveredEntryKind
            do {
                dateKind = try classifyEntry(dateURL)
            } catch {
                recordFailure(error)
                continue
            }

            guard dateKind == .directory else { continue }

            let dayFolder = dateURL.lastPathComponent
            let day = dayFolder.replacingOccurrences(of: "-", with: "")

            let segmentURLs: [URL]
            do {
                segmentURLs = try listDirectory(dateURL)
            } catch {
                recordFailure(error)
                continue
            }

            var candidatesForDay: [DiscoveredCandidate] = []
            for segmentURL in segmentURLs {
                let segmentKind: DiscoveredEntryKind
                do {
                    segmentKind = try classifyEntry(segmentURL)
                } catch {
                    recordFailure(error)
                    continue
                }

                guard segmentKind == .directory else { continue }

                let dirName = segmentURL.lastPathComponent
                // Only raw set-asides lack a duration. Sealed failures can be
                // leftovers from delivery and must not affect the owner's status.
                let failed = dirName.hasSuffix(".failed")
                if failed { preservedFailureFolders += 1 }
                if failed || dirName.hasSuffix(".incomplete") {
                    if !hasInterruptedRecording,
                       !failed || dirName.range(of: #"^[0-9]{6}(\.[0-9]+)?\.failed$"#, options: .regularExpression) != nil,
                       !LiveRecording.contains(segmentURL),
                       !setAsideFolderHoldsNoRecording(segmentURL) {
                        hasInterruptedRecording = true
                    }
                    continue
                }

                guard let mediaFiles = uploadMedia(in: segmentURL, onFailure: recordFailure) else {
                    continue
                }

                candidatesForDay.append(DiscoveredCandidate(
                    day: day,
                    segmentURL: segmentURL,
                    media: mediaFiles
                ))
            }

            if !candidatesForDay.isEmpty {
                candidatesByDay[day] = candidatesForDay.sorted { $0.segmentURL.path > $1.segmentURL.path }
            }
        }

        return DiscoverySnapshot(candidatesByDay: candidatesByDay, failure: firstFailure,
                                 preservedFailureFolders: preservedFailureFolders,
                                 hasInterruptedRecording: hasInterruptedRecording)
    }

    /// Media this directory would upload. Nil when the directory itself cannot be listed.
    /// The intervals sidecar is not media.
    internal func uploadMedia(in directory: URL, onFailure: (Error) -> Void) -> [URL]? {
        let fileURLs: [URL]
        do {
            fileURLs = try listDirectory(directory)
        } catch {
            onFailure(error)
            return nil
        }
        let segment = directory.lastPathComponent
        var mediaFiles: [URL] = []
        for fileURL in fileURLs {
            let name = fileURL.lastPathComponent
            guard IngestAcknowledgment.isUploadMediaName(name, segment: segment) else { continue }
            let fileKind: DiscoveredEntryKind
            do {
                fileKind = try classifyEntry(fileURL)
            } catch {
                onFailure(error)
                continue
            }
            if fileKind == .regularFile {
                mediaFiles.append(fileURL)
            }
        }
        return mediaFiles
    }

    /// Convert local segment path to server format
    private func convertSegmentPath(_ segmentURL: URL) -> (day: String, segment: String) {
        let segmentFolder = segmentURL.lastPathComponent
        let dayFolder = segmentURL.deletingLastPathComponent().lastPathComponent
        let day = dayFolder.replacingOccurrences(of: "-", with: "")
        return (day, segmentFolder)
    }

    /// Read metadata from disk as 3-state enum.
    private func readSegmentMetadata(segmentURL: URL, segment: String) -> SegmentMetadataState {
        let metaURL = segmentURL.appendingPathComponent("\(segment)_meta.json")

        guard FileManager.default.fileExists(atPath: metaURL.path) else {
            return .missing
        }

        do {
            let data = try Data(contentsOf: metaURL)
            let decoded = try JSONDecoder().decode([String: IngestJSONValue].self, from: data)
            return .present(decoded)
        } catch {
            Logger.upload.info("Failed to read metadata file: \(error, privacy: .public)")
            return .unreadable
        }
    }

    // This OS's known list spells that zone Asia/Calcutta, but Foundation still resolves Asia/Kolkata.
    // Etc/ and SystemV/ stay omitted because they are fixed-offset names.
    private static func shouldSendCaptureTimeZoneIdentifier(_ identifier: String) -> Bool {
        if TimeZone.knownTimeZoneIdentifiers.contains(identifier) {
            return true
        }
        return identifier.contains("/")
            && !identifier.hasPrefix("Etc/")
            && !identifier.hasPrefix("SystemV/")
            && !identifier.contains(where: \.isWhitespace)
            && TimeZone(identifier: identifier)?.identifier == identifier
    }

    static func applyingCaptureTimeZone(
        segmentURL: URL,
        sidecar: SegmentMetadataState
    ) -> SegmentMetadataState {
        guard sidecar != .unreadable else {
            return .unreadable
        }

        let zoneURL = segmentURL.appendingPathComponent(StorageManager.captureZoneFileName)
        guard FileManager.default.fileExists(atPath: zoneURL.path) else {
            return sidecar
        }

        guard let data = try? Data(contentsOf: zoneURL),
              let jsonObject = try? JSONSerialization.jsonObject(with: data, options: []),
              let dict = jsonObject as? [String: Any],
              let offsetNum = dict["utc_offset_seconds"] as? NSNumber,
              !CFNumberIsFloatType(offsetNum as CFNumber),
              let tz = dict["tz"] as? String else {
            Logger.upload.warning("Failed to decode capture_zone.json or invalid field types at \(zoneURL.lastPathComponent, privacy: .public)")
            return sidecar
        }

        let offset = offsetNum.intValue

        var meta: [String: IngestJSONValue]
        switch sidecar {
        case .present(let existing):
            meta = existing
        case .missing:
            meta = [:]
        case .unreadable:
            return .unreadable
        }

        meta["utc_offset_seconds"] = .integer(offset)
        if shouldSendCaptureTimeZoneIdentifier(tz) {
            meta["tz"] = .string(tz)
        } else {
            meta.removeValue(forKey: "tz")
        }

        return .present(meta)
    }

    // MARK: - Confirmed Segment Removal

    private enum ConfirmedSegmentRemovalMode: Sendable {
        case acknowledged(IngestAcknowledgment)
        case remnant(unreadableSourceIDs: [String])
        case segmentRemoved(unreadableSourceIDs: [String])
    }

    /// The app's own files beside a segment's media: never sent, and never a reason to keep the
    /// folder once the journal has what it holds. A new file of this kind is added here.
    private static func isSegmentBookkeeping(name: String, segment: String) -> Bool {
        name == ".DS_Store" ||
            name == "\(segment)_meta.json" ||
            name == StorageManager.captureZoneFileName ||
            name == IntakeIntervalLog.fileName ||
            isStagingAckTmp(name: name, segment: segment) ||
            isRemixerTemp(name: name)
    }

    private static func isStagingAckTmp(name: String, segment: String) -> Bool {
        let prefix = ".\(segment)_ingest_ack.json."
        let suffix = ".tmp"
        guard name.hasPrefix(prefix), name.hasSuffix(suffix), name.count > prefix.count + suffix.count else { return false }
        let captured = String(name.dropFirst(prefix.count).dropLast(suffix.count))
        guard let uuid = UUID(uuidString: captured), uuid.uuidString == captured else { return false }
        return true
    }

    private static func isRemixerTemp(name: String) -> Bool {
        guard name.hasSuffix(".m4a"), name.count > 4 else { return false }
        let captured = String(name.dropLast(4))
        guard let uuid = UUID(uuidString: captured), uuid.uuidString == captured else { return false }
        return true
    }

    /// Rename a confirmed segment folder that still holds files the journal never received to
    /// `{segment}.failed`, or to `{segment}.{n}.failed` (n from 2) when that name is taken, so a repeated
    /// clock hour never collides. Discovery skips every `.failed` suffix. An existing quarantine folder
    /// is never replaced.
    private func quarantineSegmentDirectory(_ segmentURL: URL, segment: String) -> Bool {
        let failedURL = freeFailedSegmentURL(parent: segmentURL.deletingLastPathComponent(), stem: segment)
        do {
            try renameItem(segmentURL, failedURL)
        } catch {
            Logger.upload.error("Failed to rename segment directory \(segment, privacy: .public) to \(failedURL.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return false
        }
        return true
    }

    /// The folder confirmed segments move to when the owner keeps them for debugging. It sits beside the
    /// captures folder, never inside it, so discovery never walks it and the owner can delete it whole.
    static func preservedSegmentsDirectory(for storageManager: StorageManager) -> URL {
        storageManager.baseDirectory
            .deletingLastPathComponent()
            .appendingPathComponent("preserved-segments", isDirectory: true)
    }

    /// Move a confirmed segment folder, whole, to `preserved-segments/{day folder}/{segment}` (or
    /// `{segment}.{n}` when that name is taken). An existing folder is never replaced. False leaves the
    /// segment where it is, so a later pass tries again and nothing is removed unpreserved.
    private func preserveSegmentDirectory(_ segmentURL: URL, segment: String) -> Bool {
        let dayURL = Self.preservedSegmentsDirectory(for: storageManager)
            .appendingPathComponent(segmentURL.deletingLastPathComponent().lastPathComponent, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dayURL, withIntermediateDirectories: true)
        } catch {
            Logger.upload.error("Failed to create preserved folder for segment \(segment, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return false
        }
        var destination = dayURL.appendingPathComponent(segment, isDirectory: true)
        var suffix = 1
        var info = stat()
        while lstat(destination.path, &info) == 0 {
            suffix += 1
            destination = dayURL.appendingPathComponent("\(segment).\(suffix)", isDirectory: true)
        }
        do {
            try renameItem(segmentURL, destination)
        } catch {
            Logger.upload.error("Failed to preserve segment \(segment, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return false
        }
        return true
    }

    private func removeConfirmedSegment(
        segmentURL: URL,
        day: String,
        segment: String,
        context: JournalUploadContext,
        mode: ConfirmedSegmentRemovalMode
    ) async -> ConfirmedSegmentRemoval {
        let allEntries: [URL]
        do {
            allEntries = try FileManager.default.contentsOfDirectory(
                at: segmentURL,
                includingPropertiesForKeys: nil,
                options: []
            )
        } catch {
            Logger.upload.error("Failed to list entries in segment directory \(segment, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return .failed
        }

        let address = SegmentAddress(fingerprint: context.fingerprint.value, day: day, segment: segment)
        let ackFileName = "\(segment)_ingest_ack.json"

        // Upload media the journal has not confirmed is never removed or renamed: the folder stays
        // untouched so a later pass uploads it. An acknowledgment confirms an upload-media file only
        // when it names that file and still matches it. A remnant has no media the journal confirmed.
        // segment_removed confirms all of the segment's upload media.
        let coveringProofs: [IngestAcknowledgedFileProof]?
        switch mode {
        case .acknowledged(let ack):
            coveringProofs = ack.payload.files
        case .remnant:
            coveringProofs = []
        case .segmentRemoved:
            coveringProofs = nil
        }
        if let coveringProofs {
            for entry in allEntries {
                let name = entry.lastPathComponent
                guard IngestAcknowledgment.isUploadMediaName(name, segment: segment) else { continue }
                if case .remnant = mode, name.hasSuffix("_protected_video.jsonl") { continue }
                let fileType: DiscoveredEntryKind
                do {
                    fileType = try classifyEntry(entry)
                } catch {
                    Logger.upload.error("Failed to classify entry \(name, privacy: .public) for segment \(segment, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    return .failed
                }
                guard fileType == .regularFile else { continue }
                let covered = coveringProofs.first(where: { $0.submitted == name })?
                    .matchesLocalFileForRemoval(entry, sha256Calculator: client.sha256) ?? false
                guard covered else {
                    Logger.upload.info("Segment \(segment, privacy: .public): \(name, privacy: .public) is not confirmed by the journal; the segment stays for a later upload")
                    return .failed
                }
            }
        }

        switch mode {
        case .acknowledged(let ack):
            guard ack.journalFingerprint == context.fingerprint.value,
                  ack.day == day,
                  ack.submittedSegment == segment else {
                Logger.upload.error("Acknowledgment validation failed for segment \(segment, privacy: .public)")
                return .failed
            }

            let unreadableIDs: [String] = {
                if case .object(let dict) = ack.payload.meta["unreadable_audio_sources"],
                   case .array(let sourceArray) = dict["source_ids"] {
                    return sourceArray.compactMap { item in
                        if case .string(let s) = item { return s }
                        return nil
                    }
                }
                return []
            }()
            // Sanitization: : -> _, / -> _ (same replacement as PerSourceAudioManager.makeURL)
            let safeUnreadableAudioNames = Set(unreadableIDs.map { id in
                let safeID = id.replacingOccurrences(of: ":", with: "_").replacingOccurrences(of: "/", with: "_")
                return "\(segment)_audio_\(safeID).m4a"
            })

            var nonAckConfirmedURLs: [URL] = []
            var keepers: [URL] = []

            for entry in allEntries {
                let fileType: DiscoveredEntryKind
                do {
                    fileType = try classifyEntry(entry)
                } catch {
                    Logger.upload.error("Failed to classify entry \(entry.lastPathComponent, privacy: .public) for segment \(segment, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    return .failed
                }

                guard fileType == .regularFile else {
                    keepers.append(entry)
                    continue
                }

                let name = entry.lastPathComponent
                if name == ackFileName {
                    continue
                }
                if IngestAcknowledgment.isUploadMediaName(name, segment: segment) ||
                   safeUnreadableAudioNames.contains(name) ||
                   Self.isSegmentBookkeeping(name: name, segment: segment) {
                    nonAckConfirmedURLs.append(entry)
                } else {
                    keepers.append(entry)
                }
            }

            await beforeRemovalStep()
            guard activeSyncContextIsCurrent(context) else { return .stopped }
            self.segmentBounds.removeValue(forKey: address)

            if preserveSyncedSegments {
                // Recheck after the suspension before moving the folder out of the upload queue.
                guard let currentEntries = try? FileManager.default.contentsOfDirectory(
                    at: segmentURL, includingPropertiesForKeys: nil, options: []
                ), currentEntries.allSatisfy({ entry in
                    !IngestAcknowledgment.isUploadMediaName(entry.lastPathComponent, segment: segment) ||
                    (ack.payload.files.first(where: { $0.submitted == entry.lastPathComponent })?
                        .matchesLocalFileForRemoval(entry, sha256Calculator: client.sha256) ?? false)
                }) else { return .failed }
                let preserved = try? withOrdinarySyncAdmission(context) {
                    preserveSegmentDirectory(segmentURL, segment: segment)
                }
                guard let preserved else { return .stopped }
                return preserved ? .finished : .failed
            }

            for url in nonAckConfirmedURLs {
                await beforeRemovalStep()
                guard activeSyncContextIsCurrent(context) else { return .stopped }
                // The receipt covers the uploaded bytes, not a replacement made while suspended.
                if IngestAcknowledgment.isUploadMediaName(url.lastPathComponent, segment: segment) {
                    guard ack.payload.files.first(where: { $0.submitted == url.lastPathComponent })?
                        .matchesLocalFileForRemoval(url, sha256Calculator: client.sha256) == true else {
                        Logger.upload.info("Segment \(segment, privacy: .public): \(url.lastPathComponent, privacy: .public) changed before removal; it stays for a later upload")
                        return .failed
                    }
                }
                do {
                    guard try withOrdinarySyncAdmission(context, operation: {
                        try removeItem(url)
                        return true
                    }) == true else { return .stopped }
                } catch {
                    Logger.upload.error("Failed to remove \(url.lastPathComponent, privacy: .public) for segment \(segment, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    return .failed
                }
            }

            if keepers.isEmpty {
                // Nothing the journal did not receive remains: remove the ack, then the folder.
                let ackURL = IngestAcknowledgmentStore.acknowledgmentURL(segmentDirectory: segmentURL, segment: segment)
                if FileManager.default.fileExists(atPath: ackURL.path) {
                    await beforeRemovalStep()
                    guard activeSyncContextIsCurrent(context) else { return .stopped }
                    do {
                        guard try withOrdinarySyncAdmission(context, operation: {
                            try removeItem(ackURL)
                            return true
                        }) == true else { return .stopped }
                    } catch {
                        Logger.upload.error("Failed to remove ack for segment \(segment, privacy: .public): \(error.localizedDescription, privacy: .public)")
                        return .failed
                    }
                }
                await beforeRemovalStep()
                guard activeSyncContextIsCurrent(context) else { return .stopped }
                let removedDirectory = try? withOrdinarySyncAdmission(context) {
                    Darwin.rmdir(segmentURL.path) == 0
                }
                guard let removedDirectory else { return .stopped }
                guard removedDirectory else {
                    Logger.upload.error("Failed to rmdir segment directory \(segment, privacy: .public): \(errno)")
                    return .failed
                }
                return .finished
            } else {
                // Files the journal never received remain: quarantine the folder, ack included.
                await beforeRemovalStep()
                guard activeSyncContextIsCurrent(context) else { return .stopped }
                let quarantined = try? withOrdinarySyncAdmission(context) {
                    quarantineSegmentDirectory(segmentURL, segment: segment)
                }
                guard let quarantined else { return .stopped }
                guard quarantined else {
                    return .failed
                }
                return .finished
            }

        case .remnant(let unreadableSourceIDs):
            // Sanitization: : -> _, / -> _ (same replacement as PerSourceAudioManager.makeURL)
            let safeUnreadableAudioNames = Set(unreadableSourceIDs.map { id in
                let safeID = id.replacingOccurrences(of: ":", with: "_").replacingOccurrences(of: "/", with: "_")
                return "\(segment)_audio_\(safeID).m4a"
            })

            var nonAckConfirmedURLs: [URL] = []
            var keepers: [URL] = []

            for entry in allEntries {
                let fileType: DiscoveredEntryKind
                do {
                    fileType = try classifyEntry(entry)
                } catch {
                    Logger.upload.error("Failed to classify entry \(entry.lastPathComponent, privacy: .public) for segment \(segment, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    return .failed
                }

                guard fileType == .regularFile else {
                    keepers.append(entry)
                    continue
                }

                let name = entry.lastPathComponent
                if name == ackFileName {
                    continue
                }
                if name.hasSuffix("_protected_video.jsonl") ||
                   safeUnreadableAudioNames.contains(name) ||
                   Self.isSegmentBookkeeping(name: name, segment: segment) {
                    nonAckConfirmedURLs.append(entry)
                } else {
                    keepers.append(entry)
                }
            }

            await beforeRemovalStep()
            guard activeSyncContextIsCurrent(context) else { return .stopped }
            self.segmentBounds.removeValue(forKey: address)

            if preserveSyncedSegments {
                let preserved = try? withOrdinarySyncAdmission(context) {
                    preserveSegmentDirectory(segmentURL, segment: segment)
                }
                guard let preserved else { return .stopped }
                return preserved ? .finished : .failed
            }

            for url in nonAckConfirmedURLs {
                await beforeRemovalStep()
                guard activeSyncContextIsCurrent(context) else { return .stopped }
                do {
                    guard try withOrdinarySyncAdmission(context, operation: {
                        try removeItem(url)
                        return true
                    }) == true else { return .stopped }
                } catch {
                    Logger.upload.error("Failed to remove \(url.lastPathComponent, privacy: .public) for segment \(segment, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    return .failed
                }
            }

            if keepers.isEmpty {
                // Nothing the journal did not receive remains: remove the ack, then the folder.
                let ackURL = IngestAcknowledgmentStore.acknowledgmentURL(segmentDirectory: segmentURL, segment: segment)
                if FileManager.default.fileExists(atPath: ackURL.path) {
                    await beforeRemovalStep()
                    guard activeSyncContextIsCurrent(context) else { return .stopped }
                    do {
                        guard try withOrdinarySyncAdmission(context, operation: {
                            try removeItem(ackURL)
                            return true
                        }) == true else { return .stopped }
                    } catch {
                        Logger.upload.error("Failed to remove ack for segment \(segment, privacy: .public): \(error.localizedDescription, privacy: .public)")
                        return .failed
                    }
                }
                await beforeRemovalStep()
                guard activeSyncContextIsCurrent(context) else { return .stopped }
                let removedDirectory = try? withOrdinarySyncAdmission(context) {
                    Darwin.rmdir(segmentURL.path) == 0
                }
                guard let removedDirectory else { return .stopped }
                guard removedDirectory else {
                    Logger.upload.error("Failed to rmdir segment directory \(segment, privacy: .public): \(errno)")
                    return .failed
                }
                return .finished
            } else {
                // Files the journal never received remain: quarantine the folder, ack included.
                await beforeRemovalStep()
                guard activeSyncContextIsCurrent(context) else { return .stopped }
                let quarantined = try? withOrdinarySyncAdmission(context) {
                    quarantineSegmentDirectory(segmentURL, segment: segment)
                }
                guard let quarantined else { return .stopped }
                guard quarantined else {
                    return .failed
                }
                return .finished
            }

        case .segmentRemoved(let unreadableSourceIDs):
            // Sanitization: : -> _, / -> _ (same replacement as PerSourceAudioManager.makeURL)
            let safeUnreadableAudioNames = Set(unreadableSourceIDs.map { id in
                let safeID = id.replacingOccurrences(of: ":", with: "_").replacingOccurrences(of: "/", with: "_")
                return "\(segment)_audio_\(safeID).m4a"
            })

            var nonUploadConfirmedURLs: [URL] = []
            var uploadMediaURLs: [URL] = []
            var keepers: [URL] = []
            var ackURL: URL?

            for entry in allEntries {
                let fileType: DiscoveredEntryKind
                do {
                    fileType = try classifyEntry(entry)
                } catch {
                    Logger.upload.error("Failed to classify entry \(entry.lastPathComponent, privacy: .public) for segment \(segment, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    return .failed
                }

                guard fileType == .regularFile else {
                    keepers.append(entry)
                    continue
                }

                let name = entry.lastPathComponent
                if name == ackFileName {
                    // Bookkeeping: removed after the upload media, immediately before the folder itself.
                    ackURL = entry
                } else if IngestAcknowledgment.isUploadMediaName(name, segment: segment) {
                    uploadMediaURLs.append(entry)
                } else if safeUnreadableAudioNames.contains(name) ||
                            Self.isSegmentBookkeeping(name: name, segment: segment) {
                    nonUploadConfirmedURLs.append(entry)
                } else {
                    keepers.append(entry)
                }
            }

            await beforeRemovalStep()
            guard activeSyncContextIsCurrent(context) else { return .stopped }
            self.segmentBounds.removeValue(forKey: address)

            if preserveSyncedSegments {
                let preserved = try? withOrdinarySyncAdmission(context) {
                    preserveSegmentDirectory(segmentURL, segment: segment)
                }
                guard let preserved else { return .stopped }
                return preserved ? .finished : .failed
            }

            // Every confirmed file goes before any rename, so a failed removal leaves the folder under
            // its own name for a later pass instead of stranding confirmed media in a quarantine folder.
            for url in nonUploadConfirmedURLs {
                await beforeRemovalStep()
                guard activeSyncContextIsCurrent(context) else { return .stopped }
                do {
                    guard try withOrdinarySyncAdmission(context, operation: {
                        try removeItem(url)
                        return true
                    }) == true else { return .stopped }
                } catch {
                    Logger.upload.error("Failed to remove \(url.lastPathComponent, privacy: .public) for segment \(segment, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    return .failed
                }
            }

            for url in uploadMediaURLs {
                await beforeRemovalStep()
                guard activeSyncContextIsCurrent(context) else { return .stopped }
                do {
                    guard try withOrdinarySyncAdmission(context, operation: {
                        try removeItem(url)
                        return true
                    }) == true else { return .stopped }
                } catch {
                    Logger.upload.error("Failed to remove upload media \(url.lastPathComponent, privacy: .public) for segment \(segment, privacy: .public): \(error.localizedDescription, privacy: .public)")
                    return .failed
                }
            }

            if keepers.isEmpty {
                if let ackURL {
                    await beforeRemovalStep()
                    guard activeSyncContextIsCurrent(context) else { return .stopped }
                    do {
                        guard try withOrdinarySyncAdmission(context, operation: {
                            try removeItem(ackURL)
                            return true
                        }) == true else { return .stopped }
                    } catch {
                        Logger.upload.error("Failed to remove ack for segment \(segment, privacy: .public): \(error.localizedDescription, privacy: .public)")
                        return .failed
                    }
                }
                await beforeRemovalStep()
                guard activeSyncContextIsCurrent(context) else { return .stopped }
                let removedDirectory = try? withOrdinarySyncAdmission(context) {
                    Darwin.rmdir(segmentURL.path) == 0
                }
                guard let removedDirectory else { return .stopped }
                guard removedDirectory else {
                    Logger.upload.error("Failed to rmdir segment directory \(segment, privacy: .public): \(errno)")
                    return .failed
                }
                return .finished
            } else {
                // Files the journal never received remain: quarantine the folder, ack included.
                await beforeRemovalStep()
                guard activeSyncContextIsCurrent(context) else { return .stopped }
                let quarantined = try? withOrdinarySyncAdmission(context) {
                    quarantineSegmentDirectory(segmentURL, segment: segment)
                }
                guard let quarantined else { return .stopped }
                guard quarantined else {
                    return .failed
                }
                return .finished
            }
        }
    }

#if DEBUG || SOLSTONE_TEST_SUPPORT
    /// Explicit-fixture entry point for debug and validation builds.
    func runLiveProbe(segmentURL: URL, day: String, segment: String) async throws -> ServerFileInfo {
        guard let context = journalContext else {
            throw UploadError.invalidResponse
        }
        let epoch = ordinaryTrafficEpoch
        activeSyncEpoch = epoch
        activeProgressContext = context
        activeProgressEpoch = epoch
        defer {
            activeSyncEpoch = nil
            activeProgressContext = nil
            activeProgressEpoch = nil
        }
        guard syncContextIsCurrent(context, epoch: epoch) else { throw UploadError.invalidResponse }
        let filesToUpload = selectFilesForUploadLive(segmentDirectory: segmentURL)
        guard !filesToUpload.isEmpty else {
            throw UploadError.noFiles
        }
        let metaState = readSegmentMetadata(segmentURL: segmentURL, segment: segment)

        let outcome = await uploadSegmentWithRetry(
            segmentURL: segmentURL,
            day: day,
            segment: segment,
            filesToUpload: filesToUpload,
            metadataState: metaState,
            context: context
        )
        guard case .succeeded = outcome else {
            throw UploadError.invalidResponse
        }

        let serverURL = try await resolvedServerURL()
        guard syncContextIsCurrent(context, epoch: epoch) else { throw UploadError.invalidResponse }
        let segmentsDay = try await client.getSegmentsDay(serverURL: serverURL, day: day)
        guard syncContextIsCurrent(context, epoch: epoch) else { throw UploadError.invalidResponse }
        let ackURL = IngestAcknowledgmentStore.acknowledgmentURL(segmentDirectory: segmentURL, segment: segment)
        guard syncContextIsCurrent(context, epoch: epoch),
              let ack = IngestAcknowledgmentStore.read(from: ackURL),
              ack.journalFingerprint == context.fingerprint.value,
              ack.day == day, ack.submittedSegment == segment,
              let serverSegment = segmentsDay.items.first(where: { $0.key == ack.storedSegmentKey }) else {
            throw UploadError.invalidResponse
        }
        for proof in ack.payload.files {
            guard let remote = serverSegment.files.first(where: { $0.name == proof.written }),
                  remote.sha256 == proof.sha256, remote.size == proof.size, remote.status.provesHold,
                  client.sha256(of: segmentURL.appendingPathComponent(proof.submitted)) == proof.sha256 else {
                throw UploadError.invalidResponse
            }
        }
        guard let proof = ack.payload.files.first,
              let readFile = serverSegment.files.first(where: { $0.name == proof.written }) else {
            throw UploadError.invalidResponse
        }
        return ServerFileInfo(
            name: readFile.name,
            submittedName: readFile.submittedName ?? readFile.name,
            sha256: readFile.sha256,
            size: readFile.size,
            status: readFile.status
        )
    }

    private func selectFilesForUploadLive(segmentDirectory: URL) -> [URL] {
        uploadMedia(in: segmentDirectory, onFailure: { _ in }) ?? []
    }
#endif

    private func readDayCached(
        day: String,
        source: String = "",
        serverURL: String,
        client: UploadClient,
        cache: inout [DayReadAddress: Result<IngestProtocolV3.SegmentsDay, DayReadClass>]
    ) async -> Result<IngestProtocolV3.SegmentsDay, DayReadClass> {
        let key = DayReadAddress(day: day, source: source)
        if let cached = cache[key] {
            return cached
        }
        do {
            let segments = try await client.getSegmentsDay(serverURL: serverURL, day: day, source: source.isEmpty ? nil : source)
            let res = Result<IngestProtocolV3.SegmentsDay, DayReadClass>.success(segments)
            cache[key] = res
            return res
        } catch {
            let classification = classifyDayRead(error, day: day)
            let res = Result<IngestProtocolV3.SegmentsDay, DayReadClass>.failure(classification)
            cache[key] = res
            return res
        }
    }
}
