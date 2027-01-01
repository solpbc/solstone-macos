// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CryptoKit
import Foundation
import os

/// The journal side of terminal delivery. A protocol so tests run without a network.
protocol TerminalUploadTransport: Sendable {
    func getSegmentsDay(serverURL: String, day: String, source: String?) async throws -> IngestProtocolV3.SegmentsDay
    func prepareTerminalUpload(
        serverURL: String,
        segment: TerminalSpoolSegment,
        bodyURL: URL
    ) throws -> PreparedIngestV3Upload
    func uploadStaged(prepared: PreparedIngestV3Upload) async -> UploadResult
}

extension UploadClient: TerminalUploadTransport {
    func prepareTerminalUpload(
        serverURL: String,
        segment: TerminalSpoolSegment,
        bodyURL: URL
    ) throws -> PreparedIngestV3Upload {
        try prepareUpload(
            serverURL: serverURL,
            day: segment.day,
            segment: segment.segment,
            mediaFiles: segment.files,
            metadata: segment.zone,
            source: TerminalUploadPlanner.source,
            bodyURL: bodyURL
        )
    }
}

/// Delivers finished terminal segments over this app's own connection. A segment
/// leaves the spool only once the journal has answered for every file in it.
actor TerminalUploadPlanner {
    static let source = "tmux"
    private static let refusedRetrySeconds: TimeInterval = 3600
    private static let drainBudgetSeconds: TimeInterval = 60

    private let root: URL
    private let transport: any TerminalUploadTransport
    private let serverURL: @Sendable () async -> String?
    private let isHeld: @Sendable () async -> Bool
    private let activity: @Sendable (Bool) async -> Void
    private let reportDelivery: @Sendable () async -> Void
    private let now: @Sendable () -> Date
    private let uploadsGated: @Sendable () async -> Bool
    private let listLegacy: (@Sendable () async -> TerminalLegacyListing)?
    private var legacySegments: [TerminalSpoolSegment] = []
    private var refusedUntil: [String: Date] = [:]
    private let reportUnsendable: @Sendable (Int) async -> Void
    private let reportWaiting: @Sendable (Int) async -> Void
    private let reportRefused: @Sendable (Bool) async -> Void
    private let sourceTotals: SourceTotals?
    private var unsendable: Set<String> = []
    private var running = false
    private var rerun = false
    private var listing = false

    init(
        root: URL,
        transport: any TerminalUploadTransport,
        serverURL: @escaping @Sendable () async -> String?,
        isHeld: @escaping @Sendable () async -> Bool,
        activity: @escaping @Sendable (Bool) async -> Void = { _ in },
        reportDelivery: @escaping @Sendable () async -> Void = {},
        now: @escaping @Sendable () -> Date = Date.init,
        uploadsGated: @escaping @Sendable () async -> Bool = { false },
        listLegacy: (@Sendable () async -> TerminalLegacyListing)? = nil,
        reportUnsendable: @escaping @Sendable (Int) async -> Void = { _ in },
        reportWaiting: @escaping @Sendable (Int) async -> Void = { _ in },
        reportRefused: @escaping @Sendable (Bool) async -> Void = { _ in },
        sourceTotals: SourceTotals? = nil
    ) {
        self.root = root
        self.transport = transport
        self.serverURL = serverURL
        self.isHeld = isHeld
        self.activity = activity
        self.reportDelivery = reportDelivery
        self.now = now
        self.uploadsGated = uploadsGated
        self.listLegacy = listLegacy
        self.reportUnsendable = reportUnsendable
        self.reportWaiting = reportWaiting
        self.reportRefused = reportRefused
        self.sourceTotals = sourceTotals
    }

    func refreshWaitingCount() async {
        let currentSegments = TerminalSpool.finished(root: root)
        let existingPaths = Set(currentSegments.map(\.directory.path))
        let liveLegacy = legacySegments.filter {
            FileManager.default.fileExists(atPath: $0.directory.path) && !existingPaths.contains($0.directory.path)
        }
        let all = currentSegments + liveLegacy
        let livePaths = Set(all.map(\.directory.path))
        refusedUntil = refusedUntil.filter { livePaths.contains($0.key) }
        let previousUnsendableCount = unsendable.count
        unsendable = unsendable.filter { livePaths.contains($0) }
        if unsendable.count != previousUnsendableCount {
            await reportUnsendable(unsendable.count)
        }
        let count = all.filter { segment in
            let path = segment.directory.path
            if unsendable.contains(path) { return false }
            if refusedUntil[path] != nil { return false }
            return true
        }.count
        await reportWaiting(count)
        await reportRefused(!refusedUntil.isEmpty || !unsendable.isEmpty)
    }

    /// A new journal pairing may accept spool segments the previous journal refused.
    func resetRefusalsForPairingChange() async {
        refusedUntil.removeAll()
        await refreshWaitingCount()
    }

    /// True if any finished spool segment (including refused or unsendable entries) or
    /// live legacy segment still needs periodic retry or drain.
    func hasAnyPendingSpoolSegments() -> Bool {
        if !TerminalSpool.finished(root: root).isEmpty { return true }
        if !refusedUntil.isEmpty || !unsendable.isEmpty { return true }
        return legacySegments.contains { FileManager.default.fileExists(atPath: $0.directory.path) }
    }

    /// Lists the old spool, waiting for any pass to end and holding new ones off, so
    /// it never overlaps the drain. Returns `nil` if cancelled before listing starts.
    func refreshLegacyListing() async -> TerminalLegacyListing? {
        guard let listLegacy else { return .listed(segments: [], held: 0, problems: []) }
        while running || listing {
            if Task.isCancelled { return nil }
            try? await Task.sleep(for: .milliseconds(100))
        }
        if Task.isCancelled { return nil }
        listing = true
        let result = await listLegacy()
        listing = false
        if case .listed(let segments, _, _) = result { legacySegments = segments }
        await refreshWaitingCount()
        if rerun { await planAndUpload() }
        return result
    }

    /// Runs one pass, or asks the running one to go again when it ends.
    func planAndUpload() async {
        guard !running, !listing else {
            rerun = true
            return
        }
        running = true
        defer { running = false }
        repeat {
            rerun = false
            await pass()
        } while rerun
    }

    private func pass() async {
        // Nothing else uses this between passes, and a crash mid-upload leaves bodies here.
        try? FileManager.default.removeItem(at: root.appendingPathComponent(".staging", isDirectory: true))
        await refreshWaitingCount()
        // Count before a held pass returns, and before a finished directory can be removed.
        if let sourceTotals, sourceTotals.absorbFinishedTerminal(root: root) == .saveFailed {
            return
        }
        guard await !isHeld(), let serverURL = await serverURL() else { return }
        guard await !uploadsGated() else { return }
        let deliveredCurrent = await deliverAll(TerminalSpool.finished(root: root), serverURL: serverURL, budget: nil)
        await refreshWaitingCount()
        guard deliveredCurrent else { return }
        // After the app's own uploads, and within a budget, so a backlog can't hold new ones back.
        guard !legacySegments.isEmpty else { return }
        let budget = now().addingTimeInterval(Self.drainBudgetSeconds)
        _ = await deliverAll(legacySegments, serverURL: serverURL, budget: budget)
        legacySegments.removeAll { !FileManager.default.fileExists(atPath: $0.directory.path) }
        await refreshWaitingCount()
    }

    /// `false` when the pass should end.
    private func deliverAll(_ segments: [TerminalSpoolSegment], serverURL: String, budget: Date?) async -> Bool {
        guard !segments.isEmpty else { return true }
        var listings: [String: IngestProtocolV3.SegmentsDay] = [:]
        for segment in segments {
            if let budget, now() >= budget { return false }
            guard !Task.isCancelled, await !isHeld() else { return false }
            if let until = refusedUntil[segment.directory.path], until > now() { continue }
            let listing: IngestProtocolV3.SegmentsDay
            if let known = listings[segment.day] {
                listing = known
            } else {
                do {
                    listing = try await transport.getSegmentsDay(
                        serverURL: serverURL,
                        day: segment.day,
                        source: Self.source
                    )
                    listings[segment.day] = listing
                } catch {
                    Logger.upload.error("Terminal day listing failed: \(error.localizedDescription, privacy: .public)")
                    return false
                }
            }
            if Self.journalHoldsAll(of: segment, in: listing) {
                await remove(segment)
                continue
            }
            guard await deliver(segment, serverURL: serverURL) else { return false }
        }
        return true
    }

    /// Only one listed row that accounts for every file here, byte for byte, may
    /// stand in for sending it.
    static func journalHoldsAll(of segment: TerminalSpoolSegment, in listing: IngestProtocolV3.SegmentsDay) -> Bool {
        let rows = listing.items.filter { $0.segment == segment.segment || $0.key == segment.segment }
        guard rows.count == 1, let row = rows.first else { return false }
        for file in segment.files {
            let matches = row.files.filter { $0.effectiveName == file.lastPathComponent }
            guard matches.count == 1, let remote = matches.first, remote.status.provesHold,
                  let size = try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber,
                  remote.size == size.uint64Value,
                  let digest = sha256(file), digest.caseInsensitiveCompare(remote.sha256) == .orderedSame
            else { return false }
        }
        return true
    }

    private static func sha256(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try? handle.read(upToCount: 1 << 16), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func remove(_ segment: TerminalSpoolSegment) async {
        do {
            try TerminalSpool.remove(segment)
        } catch {
            Logger.storage.error("Terminal segment not removed: \(error.localizedDescription, privacy: .public)")
        }
        refusedUntil[segment.directory.path] = nil
        await clearUnsendable(segment)
        await refreshWaitingCount()
    }

    private func clearUnsendable(_ segment: TerminalSpoolSegment) async {
        if unsendable.remove(segment.directory.path) != nil {
            await reportUnsendable(unsendable.count)
        }
    }

    /// `false` ends the pass.
    private func deliver(_ segment: TerminalSpoolSegment, serverURL: String) async -> Bool {
        let staging = root.appendingPathComponent(".staging", isDirectory: true)
        let bodyURL = staging.appendingPathComponent("upload-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: bodyURL) }
        let prepared: PreparedIngestV3Upload
        do {
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            prepared = try transport.prepareTerminalUpload(serverURL: serverURL, segment: segment, bodyURL: bodyURL)
        } catch {
            Logger.upload.error("Terminal upload not prepared: \(error.localizedDescription, privacy: .public)")
            refusedUntil[segment.directory.path] = now().addingTimeInterval(Self.refusedRetrySeconds)
            unsendable.insert(segment.directory.path)
            await reportUnsendable(unsendable.count)
            await refreshWaitingCount()
            return true
        }
        await activity(true)
        let result = await transport.uploadStaged(prepared: prepared)
        await activity(false)
        switch result {
        case .success:
            await remove(segment)
            await reportDelivery()
            return true
        case .failure(let error):
            switch classifyUpload(error) {
            case .segmentScoped(.segmentRemoved):
                // The owner removed this from the journal; sending it again would undo that.
                await remove(segment)
                return true
            case .segmentScoped:
                refusedUntil[segment.directory.path] = now().addingTimeInterval(Self.refusedRetrySeconds)
                await refreshWaitingCount()
                Logger.upload.error("Terminal segment refused: \(error.localizedDescription, privacy: .public)")
                return true
            case .transport, .deviceScoped:
                Logger.upload.error("Terminal upload failed: \(error.localizedDescription, privacy: .public)")
                return false
            }
        }
    }
}
