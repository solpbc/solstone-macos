// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import Observation

/// Coordinator for the folders source on this Mac. Drives the periodic scan/delivery loop
/// via `FolderSyncWorker`, refreshes `/supported` and `/facets`, runs `/estimate` during
/// preview, and publishes `FoldersSnapshot` for the desktop shell and SwiftUI views.
@MainActor @Observable
final class FolderSource {
    private(set) var snapshot = FoldersSnapshot.empty

    private let engine: FolderSourceEngine
    private let reader: any FolderSystemReading
    private let transport: any FolderSourceTransport
    private let ownerPaused: @MainActor () -> Bool
    private let paired: @MainActor () -> Bool
    private let syncPaused: @MainActor () -> Bool
    private let serverURL: @Sendable () async -> String?
    private let overlapContext: @MainActor () -> FolderSourceEngine.OverlapContext
    private let cloudFetchHoldReason: @MainActor () -> FolderCloudHoldReason?
    private let cloudPolicy: MacCloudDownloadPolicy?
    private let now: @Sendable () -> Date
    private let runsLoop: Bool
    private let cloudFetchDeadline: TimeInterval

    private let worker = FolderSyncWorker()
    private var capability = FolderSyncCapability(FolderSourceWireConstants.capability, policy: .untilSupported(recheck: 60))
    private var backoff = FolderSyncBackoff(initial: 15, limit: 900)
    private var shuttingDown = false
    private var facets: [FolderFacet] = []
    private var facetsState: FolderFacetsState = .unpaired
    private var pairingGeneration: UInt64 = 0
    private var supportedRefreshDue = Date.distantPast
    private var cloudBackoffUntil = Date.distantPast
    private var cloudFileSetAside: [String: [String: Date]] = [:]

    init(
        engine: FolderSourceEngine,
        reader: any FolderSystemReading = FolderSourceMacReader(),
        transport: any FolderSourceTransport,
        ownerPaused: @escaping @MainActor () -> Bool,
        paired: @escaping @MainActor () -> Bool,
        syncPaused: @escaping @MainActor () -> Bool,
        serverURL: @escaping @Sendable () async -> String?,
        overlapContext: @escaping @MainActor () -> FolderSourceEngine.OverlapContext = { .init() },
        cloudFetchHoldReason: @escaping @MainActor () -> FolderCloudHoldReason? = { nil },
        cloudPolicy: MacCloudDownloadPolicy? = nil,
        now: @escaping @Sendable () -> Date = Date.init,
        runsLoop: Bool = true,
        cloudFetchDeadline: TimeInterval = FolderSourceWireConstants.cloudDownloadTimeoutSeconds + 10
    ) {
        self.engine = engine
        self.reader = reader
        self.transport = transport
        self.ownerPaused = ownerPaused
        self.paired = paired
        self.syncPaused = syncPaused
        self.serverURL = serverURL
        self.overlapContext = overlapContext
        self.cloudFetchHoldReason = cloudFetchHoldReason
        self.cloudPolicy = cloudPolicy
        self.now = now
        self.runsLoop = runsLoop
        self.cloudFetchDeadline = cloudFetchDeadline
    }

    static func make(
        appSupportDirectory: URL,
        journal: UploadClient = UploadClient(),
        resolver: HomeBaseURLResolver,
        ownerPaused: @escaping @MainActor () -> Bool,
        paired: @escaping @MainActor () -> Bool,
        syncPaused: @escaping @MainActor () -> Bool,
        overlapContext: @escaping @MainActor () -> FolderSourceEngine.OverlapContext,
        sourceTotals: SourceTotals? = nil,
        reportDelivery: @escaping @Sendable () async -> Void = {}
    ) -> FolderSource {
        let reader = FolderSourceMacReader()
        let engine = FolderSourceEngine(
            directory: appSupportDirectory.appendingPathComponent("Solstone/folders", isDirectory: true),
            reader: reader,
            totals: sourceTotals,
            onDelivered: reportDelivery
        )
        let policy = MacCloudDownloadPolicy()
        let source = FolderSource(
            engine: engine,
            reader: reader,
            transport: FolderLiveTransport(journal: journal),
            ownerPaused: ownerPaused,
            paired: paired,
            syncPaused: syncPaused,
            serverURL: {
                guard case .url(let url) = await resolver.resolve() else { return nil }
                return url
            },
            overlapContext: overlapContext,
            cloudFetchHoldReason: { policy.holdReason },
            cloudPolicy: policy
        )
        policy.onHoldReasonChanged = { [weak source] reason in
            guard let source else { return }
            Task { @MainActor in
                await source.publishSnapshot()
                if reason == nil {
                    source.nudge()
                }
            }
        }
        return source
    }

    func start() async {
        shuttingDown = false
        cloudPolicy?.start()
        await publishSnapshot()
        guard runsLoop, !shuttingDown else { return }
        worker.start { [weak self] in
            guard let self else { return nil }
            await self.tick()
            if self.snapshot.busy {
                return .seconds(2)
            }
            if self.hasActiveCloudDownloadsWaiting {
                return .seconds(Int(FolderSourceWireConstants.cloudDownloadPollSeconds))
            }
            return .seconds(15)
        }
    }

    func shutdown() {
        shuttingDown = true
        cloudPolicy?.stop()
        worker.stop()
    }

    func waitForCloudReleases() async {
        await engine.waitForCloudReleases()
    }

    private var hasActiveCloudDownloadsWaiting: Bool {
        guard !shuttingDown, !ownerPaused(), !syncPaused(), cloudFetchHoldReason() == nil else {
            return false
        }
        return snapshot.folders.contains {
            $0.mode == .on && $0.attention == nil && $0.downloadsFromCloud && $0.cloudWaiting > 0
        }
    }

    func nudge() {
        worker.wake()
    }

    // MARK: - Owner actions

    func pickFolder(url: URL, allowOverlap: Bool = false) async -> FolderPickOutcome {
        let bookmark = FolderSourceMacReader.makeBookmark(for: url)
        let outcome = await engine.checkAndAddFolder(
            rawPath: url.path,
            bookmark: bookmark,
            overlapContext: overlapContext(),
            allowOverlap: allowOverlap
        )
        await publishSnapshot()
        if case .added(let id) = outcome {
            await refreshFacets()
            await refreshPreview(id: id)
        }
        return outcome
    }

    func repointFolder(id: String, url: URL) async -> Bool {
        let bookmark = FolderSourceMacReader.makeBookmark(for: url)
        let ok = await engine.repointFolder(id: id, newPath: url.path, bookmark: bookmark)
        if ok {
            cloudFileSetAside[id] = nil
            let outcome = await engine.scanAll(now: now())
            recordFailedCloudArrivals(outcome.failedCloudArrivals, at: now())
        }
        await publishSnapshot()
        nudge()
        return ok
    }

    func setKinds(id: String, kinds: FolderKinds) async {
        let changed = await engine.updateKinds(id: id, kinds: kinds)
        await publishSnapshot()
        guard changed, let summary = snapshot.folders.first(where: { $0.id == id }) else { return }
        if summary.mode == .settingUp || summary.widening {
            await refreshPreview(id: id)
        } else if summary.mode == .on || summary.mode == .paused {
            let skip = cloudFileSetAside[id].map { Set($0.keys) } ?? []
            let outcome = await engine.scanFolder(id: id, now: now(), cloudSkipPaths: skip)
            recordFailedCloudArrivals(outcome.failedCloudArrivals, at: now())
            await publishSnapshot()
            nudge()
        }
    }

    func setDownloadsFromCloud(id: String, on: Bool) async {
        let changed = await engine.setDownloadsFromCloud(id: id, on: on)
        if on {
            cloudBackoffUntil = .distantPast
            cloudFileSetAside[id] = nil
        }
        await publishSnapshot()
        guard changed else { return }
        if let summary = snapshot.folders.first(where: { $0.id == id }) {
            if summary.mode == .settingUp || summary.widening {
                await refreshPreview(id: id)
            } else if on && summary.mode == .on {
                nudge()
            }
        }
    }

    func setFacet(id: String, facet: String?) async {
        _ = await engine.updateFacet(id: id, facet: facet)
        await publishSnapshot()
    }

    func selectSpan(id: String, span: FolderSpan) async {
        _ = await engine.selectSpan(id: id, span: span)
        await refreshPreview(id: id)
    }

    func startWidening(id: String) async {
        if await engine.startWidening(id: id) {
            await publishSnapshot()
            await refreshPreview(id: id)
        }
    }

    func cancelWidening(id: String) async {
        await engine.cancelWidening(id: id)
        await publishSnapshot()
    }

    func confirmFolder(id: String) async {
        _ = await engine.confirmFolder(id: id, now: now())
        await publishSnapshot()
        nudge()
    }

    func pauseFolder(id: String) async {
        _ = await engine.pauseFolder(id: id)
        await publishSnapshot()
        nudge()
    }

    func resumeFolder(id: String) async {
        _ = await engine.resumeFolder(id: id)
        await publishSnapshot()
        nudge()
    }

    func turnOffFolder(id: String) async {
        cloudFileSetAside[id] = nil
        _ = await engine.turnOffFolder(id: id)
        await publishSnapshot()
    }

    func turnOnFolder(id: String) async {
        if await engine.turnOnFolder(id: id) {
            await publishSnapshot()
            await refreshFacets()
            await refreshPreview(id: id)
        }
    }

    func removeFolder(id: String) async {
        cloudFileSetAside[id] = nil
        _ = await engine.removeFolder(id: id)
        await publishSnapshot()
    }

    func retryScan() async {
        cloudBackoffUntil = .distantPast
        cloudFileSetAside.removeAll()
        _ = await engine.scanAll(now: now())
        await publishSnapshot()
        nudge()
    }

    /// Called when the Mac pairs with a new journal. Resets capability/supported caches and
    /// returns active/paused folders to setup while preserving the confirmed outbox.
    func restartFirstSetup() async {
        pairingGeneration &+= 1
        capability.reset()
        backoff.reset()
        cloudBackoffUntil = .distantPast
        cloudFileSetAside.removeAll()
        supportedRefreshDue = .distantPast
        facets = []
        facetsState = paired() ? .offline : .unpaired
        await engine.restartFirstSetup()
        await publishSnapshot()
    }

    func refreshFacets() async {
        guard paired() else {
            facets = []
            facetsState = .unpaired
            await publishSnapshot()
            return
        }
        guard let url = await serverURL() else {
            facetsState = .offline
            await publishSnapshot()
            return
        }
        let supportedOK = await ensureCapability(serverURL: url)
        guard supportedOK else {
            facetsState = capability.supported == false ? .needsJournalUpdate : .offline
            await publishSnapshot()
            return
        }
        do {
            let list = try await transport.fetchFacets(serverURL: url)
            facets = list
            facetsState = .ready
        } catch {
            facetsState = .offline
        }
        await publishSnapshot()
    }

    func refreshPreview(id: String) async {
        await engine.setPreviewScanning(id: id)
        await publishSnapshot()

        if paired(), let url = await serverURL(), await ensureCapability(serverURL: url) {
            await refreshSupported(serverURL: url)
        }

        guard let (_, estimateItems) = await engine.computePreview(id: id, now: now()) else {
            await publishSnapshot()
            return
        }

        if estimateItems.isEmpty {
            await engine.applyEstimate(id: id, estimate: nil, state: .idle)
            await publishSnapshot()
            return
        }

        guard paired() else {
            await engine.applyEstimate(id: id, estimate: nil, state: .unpaired)
            await publishSnapshot()
            return
        }

        guard let url = await serverURL() else {
            await engine.applyEstimate(id: id, estimate: nil, state: .offline)
            await publishSnapshot()
            return
        }

        guard await ensureCapability(serverURL: url) else {
            let state: FolderEstimateState = capability.supported == false ? .needsJournalUpdate : .offline
            await engine.applyEstimate(id: id, estimate: nil, state: state)
            await publishSnapshot()
            return
        }

        await engine.applyEstimate(id: id, estimate: nil, state: .loading)
        await publishSnapshot()

        let request = FolderEstimateRequest(folderID: id, items: estimateItems)
        do {
            let est = try await transport.fetchEstimate(serverURL: url, request: request)
            await engine.applyEstimate(id: id, estimate: est, state: .ready)
        } catch {
            await engine.applyEstimate(id: id, estimate: nil, state: .offline)
        }
        await publishSnapshot()
    }

    // MARK: - Periodic tick

    func tick() async {
        let currentNow = now()
        let generation = pairingGeneration
        let canConnect = paired() && !shuttingDown && !ownerPaused() && !syncPaused()
        let url = canConnect ? await serverURL() : nil
        var hasCapability = false
        if let url {
            hasCapability = await ensureCapability(serverURL: url)
            if hasCapability && currentNow >= supportedRefreshDue { await refreshSupported(serverURL: url) }
        } else {
            supportedRefreshDue = .distantPast
            if !paired() { facetsState = .unpaired }
        }

        pruneCloudSetAside(now: currentNow)
        let skipMap = currentCloudSkipMap()

        // Scanning stays local even while the connection or delivery is paused.
        let scanOutcome = await engine.scanAll(now: currentNow, cloudSkipPaths: skipMap)
        recordFailedCloudArrivals(scanOutcome.failedCloudArrivals, at: currentNow)

        if !scanOutcome.fetchTargets.isEmpty {
            await runCloudFetchBatch(targets: scanOutcome.fetchTargets, generation: generation)
        }

        guard let url, generation == pairingGeneration, hasCapability else {
            await publishSnapshot()
            return
        }

        if backoff.isDue(at: currentNow) {
            let supportedList = await engine.supportedList()
            // Drain ready chunks up to a small per-tick cap so UI stays responsive.
            for _ in 0..<8 {
                guard !shuttingDown, !ownerPaused(), !syncPaused() else { break }
                guard let upload = await engine.nextDelivery(now: now(), ownerPaused: ownerPaused()) else { break }
                let answer = await transport.sendSegment(
                    upload,
                    reader: reader,
                    supported: supportedList,
                    serverURL: url,
                    isCurrent: { [weak self] in
                        guard let self else { return false }
                        return await self.canSend(upload, generation: generation)
                    }
                )
                guard generation == pairingGeneration else { break }
                await engine.recordAnswer(answer, for: upload, now: now())
                switch answer {
                case .delivered, .deliveredWithRefused, .allFilesRefused, .invalid:
                    backoff.reset()
                    await publishSnapshot()
                case .ahead, .retry:
                    backoff.deferUntilRetry(from: now())
                    await publishSnapshot()
                    return
                }
            }
        }

        await publishSnapshot()
    }

    private func runCloudFetchBatch(
        targets: [FolderSourceEngine.CloudFetchTarget],
        generation: UInt64
    ) async {
        guard !shuttingDown, !ownerPaused(), !syncPaused(), generation == pairingGeneration else { return }
        guard cloudFetchHoldReason() == nil else { return }
        guard now() >= cloudBackoffUntil else { return }

        var folderOrder: [String] = []
        var byFolder: [String: [FolderSourceEngine.CloudFetchTarget]] = [:]
        for target in targets {
            if byFolder[target.folderID] == nil {
                folderOrder.append(target.folderID)
            }
            byFolder[target.folderID, default: []].append(target)
        }

        let budget = FolderSourceWireConstants.cloudDownloadBudgetSeconds
        let maxFiles = FolderSourceWireConstants.maxCloudDownloadsPerCheck
        let timeout = FolderSourceWireConstants.cloudDownloadTimeoutSeconds

        for folderID in folderOrder {
            guard let folderTargets = byFolder[folderID], !folderTargets.isEmpty else { continue }
            let folderStart = now()
            let monotonicStart = ContinuousClock.now
            var attempted = 0
            var fetchedAny = false
            var hitBackoff = false
            var folderAborted = false

            for target in folderTargets {
                guard attempted < maxFiles else { break }
                let elapsedClock = now().timeIntervalSince(folderStart)
                let elapsedWall = ContinuousClock.now - monotonicStart
                guard elapsedClock < budget && elapsedWall < .seconds(budget) else { break }
                guard !shuttingDown, !ownerPaused(), !syncPaused(), generation == pairingGeneration else {
                    hitBackoff = true
                    break
                }
                guard cloudFetchHoldReason() == nil, now() >= cloudBackoffUntil else {
                    hitBackoff = true
                    break
                }
                guard await engine.isCloudDownloadActive(folderID: folderID) else { break }

                attempted += 1
                let result = await Self.boundedCloudFetch(
                    reader: reader,
                    target: target,
                    timeout: timeout,
                    deadline: cloudFetchDeadline
                )

                switch result {
                case .downloaded(let sizeBytes, let modifiedMs):
                    let accepted = await engine.recordCloudFetched(
                        folderID: folderID,
                        expectedRootPath: target.rootPath,
                        relPath: target.relPath,
                        absPath: target.absPath,
                        bookmark: target.bookmark,
                        sizeBytes: sizeBytes,
                        modifiedMs: modifiedMs
                    )
                    if accepted {
                        fetchedAny = true
                    } else {
                        folderAborted = true
                    }
                case .alreadyLocal:
                    fetchedAny = true
                case .failed:
                    let failedAt = now()
                    cloudFileSetAside[folderID, default: [:]][target.relPath] =
                        failedAt.addingTimeInterval(FolderSourceWireConstants.cloudFileRetrySeconds)
                    cloudBackoffUntil = failedAt.addingTimeInterval(FolderSourceWireConstants.cloudDownloadBackoffSeconds)
                    hitBackoff = true
                }
                if hitBackoff || folderAborted { break }
            }

            if fetchedAny {
                let skip = cloudFileSetAside[folderID].map { Set($0.keys) } ?? []
                let rescan = await engine.scanFolder(id: folderID, now: now(), cloudSkipPaths: skip)
                recordFailedCloudArrivals(rescan.failedCloudArrivals, at: now())
            }
            if hitBackoff { return }
        }
    }

    /// Run one provider download off the main actor, but never wait past `deadline`.
    /// The coordinator watchdog only covers waiting to start; a provider that downloads inside the
    /// read itself (File Provider apps under `~/Library/CloudStorage`) can block that thread for as
    /// long as it likes. Past the deadline the file counts as failed (set aside, backoff) so the
    /// folder loop keeps scanning and delivering. A download that lands after giving up is released
    /// again where the provider allows it, so nothing stays local that the ledger doesn't know about.
    nonisolated static func boundedCloudFetch(
        reader: any FolderSystemReading,
        target: FolderSourceEngine.CloudFetchTarget,
        timeout: TimeInterval,
        deadline: TimeInterval
    ) async -> FolderCloudFetchResult {
        let gate = FolderCloudFetchGate()
        return await withCheckedContinuation { continuation in
            gate.install(continuation)
            DispatchQueue.global(qos: .utility).async {
                let result = reader.fetchFromCloud(
                    path: target.absPath,
                    rootPath: target.rootPath,
                    bookmark: target.bookmark,
                    timeout: timeout
                )
                if !gate.resume(result), case .downloaded(let sizeBytes, let modifiedMs) = result {
                    reader.releaseCloudDownload(
                        path: target.absPath,
                        rootPath: target.rootPath,
                        bookmark: target.bookmark,
                        sizeBytes: sizeBytes,
                        modifiedMs: modifiedMs
                    )
                }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + max(0, deadline)) {
                _ = gate.resume(.failed)
            }
        }
    }

    private func recordFailedCloudArrivals(_ failed: [String: [String]], at moment: Date) {
        guard !failed.isEmpty else { return }
        var sawAny = false
        for (folderID, paths) in failed where !paths.isEmpty {
            sawAny = true
            for relPath in paths {
                cloudFileSetAside[folderID, default: [:]][relPath] =
                    moment.addingTimeInterval(FolderSourceWireConstants.cloudFileRetrySeconds)
            }
        }
        if sawAny {
            cloudBackoffUntil = max(
                cloudBackoffUntil,
                moment.addingTimeInterval(FolderSourceWireConstants.cloudDownloadBackoffSeconds)
            )
        }
    }

    private func pruneCloudSetAside(now: Date) {
        for folderID in Array(cloudFileSetAside.keys) {
            cloudFileSetAside[folderID] = cloudFileSetAside[folderID]?.filter { $0.value > now }
            if cloudFileSetAside[folderID]?.isEmpty == true {
                cloudFileSetAside.removeValue(forKey: folderID)
            }
        }
    }

    private func currentCloudSkipMap() -> [String: Set<String>] {
        var result: [String: Set<String>] = [:]
        for (folderID, entries) in cloudFileSetAside where !entries.isEmpty {
            result[folderID] = Set(entries.keys)
        }
        return result
    }

    private func refreshSupported(serverURL: String) async {
        let generation = pairingGeneration
        guard let list = try? await transport.fetchSupported(serverURL: serverURL),
              generation == pairingGeneration else { return }
        await engine.setSupportedList(list)
        supportedRefreshDue = now().addingTimeInterval(900)
    }

    private func canSend(_ upload: FolderSegmentUpload, generation: UInt64) async -> Bool {
        guard await engine.canSend(upload) else { return false }
        return generation == pairingGeneration && paired() && !shuttingDown && !syncPaused() && !ownerPaused()
    }

    private func ensureCapability(serverURL: String) async -> Bool {
        let currentNow = now()
        if capability.needsCheck(at: currentNow) {
            do {
                let listed = try await capability.check(using: transport, serverURL: serverURL)
                capability.record(listed, at: currentNow)
            } catch {
                return false
            }
        }
        return capability.supported == true
    }

    private func publishSnapshot() async {
        let journalNeedsUpdate = paired() && capability.supported == false
        let holdReason: FolderCloudHoldReason? = (!ownerPaused() && !syncPaused()) ? cloudFetchHoldReason() : nil
        snapshot = await engine.snapshot(
            paired: paired(),
            ownerPaused: ownerPaused(),
            journalNeedsUpdate: journalNeedsUpdate,
            facets: facets,
            facetsState: facetsState,
            cloudHoldReason: holdReason
        )
    }
}

/// Resumes a cloud-fetch continuation exactly once: with the provider's answer, or `.failed` at the deadline.
private final class FolderCloudFetchGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<FolderCloudFetchResult, Never>?
    private var resumed = false

    func install(_ continuation: CheckedContinuation<FolderCloudFetchResult, Never>) {
        lock.withLock { self.continuation = continuation }
    }

    /// Returns true when this call delivered the result, false when the other side already had.
    func resume(_ result: FolderCloudFetchResult) -> Bool {
        let pending: CheckedContinuation<FolderCloudFetchResult, Never>? = lock.withLock {
            guard !resumed else { return nil }
            resumed = true
            defer { continuation = nil }
            return continuation
        }
        pending?.resume(returning: result)
        return pending != nil
    }
}
