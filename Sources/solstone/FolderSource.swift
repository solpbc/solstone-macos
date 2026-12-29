// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import Observation
import SolstonePhotosCore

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
    private var photoCapability = FolderSyncCapability(FolderPhotoWire.capabilityV2, policy: .untilSupported(recheck: 60))
    private var backoff = FolderSyncBackoff(initial: 15, limit: 900)
    private var shuttingDown = false
    private var facets: [FolderFacet] = []
    private var facetsState: FolderFacetsState = .unpaired
    private var pairingGeneration: UInt64 = 0
    private var supportedRefreshDue = Date.distantPast
    /// The last pairing whose journal has said what it takes.
    private var listedPairing: UInt64?
    /// No folder content goes out before that: the app's own list, or the one from the journal paired
    /// before, could send it as something the owner doesn't want.
    private var hasJournalList: Bool { listedPairing == pairingGeneration }
    /// Spaces out requests for the list while the journal answers but can't give it.
    private var listBackoff = FolderSyncBackoff(initial: 5, limit: 60)
    /// Spaces out failing `/api/system/status` capability checks so the worker doesn't spin at 2 s.
    private var capabilityBackoff = FolderSyncBackoff(initial: 5, limit: 300)
    private var lastTickHadServerURL = false
    private var lastTickDeliveryStalled = false
    private var reconnections = 0
    private var cloudBackoffUntil = Date.distantPast
    private var cloudFileSetAside: [String: [String: Date]] = [:]
    private var photoRetryAfter: [String: Date] = [:]
    private var activePhotoSyncTokens: [String: UUID] = [:]
    let photoIOCounters = FolderPhotoIOCounters()
    internal var readerForTesting: any FolderSystemReading { reader }
    internal var engineReaderForTesting: any FolderSystemReading { engine.readerForTesting }

    /// Whether the last check of an upload, the final one being just before it leaves, stopped it.
    private var isUploadStopped = false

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
        reportDelivery: @escaping @Sendable () async -> Void = {},
        glowPrivacy: GlowPrivacy?,
        runsLoop: Bool = true
    ) -> FolderSource {
        let reader = FolderSourceMacReader(glowPrivacy: glowPrivacy)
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
            cloudPolicy: policy,
            runsLoop: runsLoop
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

    @ObservationIgnored private var hasConnectablePendingPhotoTurnOffs = false

    func start() async {
        shuttingDown = false
        cloudPolicy?.start()
        await engine.saveWhatIsOwed()
        await publishSnapshot()
        guard runsLoop, !shuttingDown else { return }
        worker.start { [weak self] () -> FolderSyncSchedule in
            guard let self else { return .stop }
            await self.tick()
            return self.nextSchedule()
        }
    }

    private func nextSchedule() -> FolderSyncSchedule {
        let scheduleNow = now()
        // Only pace at 2 s when there is ready work we can actively deliver on this connection.
        if snapshot.busy,
           lastTickHadServerURL,
           !lastTickDeliveryStalled,
           !syncPaused(),
           capability.supported != false,
           capabilityBackoff.isDue(at: scheduleNow),
           backoff.isDue(at: scheduleNow),
           hasJournalList || listBackoff.isDue(at: scheduleNow) {
            return .after(.seconds(2))
        }
        if hasActiveCloudDownloadsWaiting {
            return .after(.seconds(Int(FolderSourceWireConstants.cloudDownloadPollSeconds)))
        }
        let allInactive = snapshot.folders.isEmpty
            || (!snapshot.hasRunningOrPaused && snapshot.waiting == 0 && snapshot.folders.allSatisfy { $0.mode == .off })
        if allInactive && !hasConnectablePendingPhotoTurnOffs && !snapshot.isRetryOwed {
            return .park
        }
        return .after(.seconds(15))
    }

    internal func runPassForTesting() async -> FolderSyncSchedule {
        await tick()
        return nextSchedule()
    }

    /// The app is quitting. Choices already made are ahead of the last save here.
    func shutdown() async {
        shuttingDown = true
        cloudPolicy?.stop()
        worker.stop()
        await engine.look.quit { [engine] in await engine.saveWhatIsOwed(flushInventoryThrough: true) }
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

    /// The connection to the journal is back, so nothing it couldn't answer before has to wait.
    func tunnelReconnected() {
        reconnections += 1
        listBackoff.reset()
        capabilityBackoff.reset()
        nudge()
    }

    internal var workerLastScheduleForTesting: FolderSyncSchedule? { worker.lastScheduleForTesting }
    internal var workerTurnCountForTesting: Int { worker.turnCountForTesting }

    // MARK: - Owner actions

    // Each choice goes through `look.choose`, so it isn't lost behind a long read when the app quits.

    func pickFolder(url: URL, allowOverlap: Bool = false) async -> FolderPickOutcome {
        if paired(), photoCapability.supported == nil, let server = await serverURL() {
            _ = await ensureCapability(serverURL: server, isInteractive: true)
        }
        let bookmark = FolderSourceMacReader.makeBookmark(for: url)
        let overlap = overlapContext()
        let outcome = await engine.look.choose {
            await engine.checkAndAddFolder(
                rawPath: url.path,
                bookmark: bookmark,
                overlapContext: overlap,
                allowOverlap: allowOverlap
            )
        }
        await publishSnapshot()
        if case .added(let id) = outcome {
            await refreshFacets()
            await refreshPreview(id: id)
            nudge()
        }
        return outcome
    }

    func repointFolder(id: String, url: URL) async -> Bool {
        let bookmark = FolderSourceMacReader.makeBookmark(for: url)
        let ok = await engine.look.choose { await engine.repointFolder(id: id, newPath: url.path, bookmark: bookmark) }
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
        let changed = await engine.look.choose { await engine.updateKinds(id: id, kinds: kinds) }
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
        let changed = await engine.look.choose { await engine.setDownloadsFromCloud(id: id, on: on) }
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

    func setIncludeSoftwarePackages(id: String, on: Bool) async {
        let changed = await engine.look.choose { await engine.setIncludeSoftwarePackages(id: id, on: on) }
        await publishSnapshot()
        guard changed, let summary = snapshot.folders.first(where: { $0.id == id }) else { return }
        if summary.mode == .settingUp {
            await refreshPreview(id: id)
        } else if summary.mode == .on || summary.mode == .paused {
            let skip = cloudFileSetAside[id].map { Set($0.keys) } ?? []
            let outcome = await engine.scanFolder(id: id, now: now(), cloudSkipPaths: skip)
            recordFailedCloudArrivals(outcome.failedCloudArrivals, at: now())
            await publishSnapshot()
            if snapshot.folders.first(where: { $0.id == id })?.widening == true {
                await refreshPreview(id: id)
            }
            nudge()
        }
    }

    func setFacet(id: String, facet: String?) async {
        let changed = await engine.look.choose { await engine.updateFacet(id: id, facet: facet) }
        await publishSnapshot()
        if changed {
            nudge()
        }
    }

    func selectSpan(id: String, span: FolderSpan) async {
        _ = await engine.look.choose { await engine.selectSpan(id: id, span: span) }
        await refreshPreview(id: id)
    }

    func startWidening(id: String) async {
        if await engine.look.choose({ await engine.startWidening(id: id) }) {
            await publishSnapshot()
            await refreshPreview(id: id)
        }
    }

    func cancelWidening(id: String) async {
        await engine.look.choose { await engine.cancelWidening(id: id) }
        await publishSnapshot()
    }

    func confirmFolder(id: String) async {
        // This reads files itself, so counting it as a waiting choice would undo it at every quit.
        _ = await engine.confirmFolder(id: id, now: now())
        await publishSnapshot()
        nudge()
    }

    func pauseFolder(id: String) async {
        _ = await engine.look.choose { await engine.pauseFolder(id: id) }
        await publishSnapshot()
        nudge()
    }

    func resumeFolder(id: String) async {
        _ = await engine.look.choose { await engine.resumeFolder(id: id) }
        await publishSnapshot()
        nudge()
    }

    func turnOffFolder(id: String) async {
        cloudFileSetAside[id] = nil
        photoRetryAfter[id] = nil
        _ = await engine.look.choose { await engine.turnOffFolder(id: id) }
        await publishSnapshot()
        let generation = pairingGeneration
        if paired(), let url = await serverURL() {
            await flushPendingPhotoTurnOffs(serverURL: url, generation: generation)
        }
        nudge()
    }

    func turnOnFolder(id: String) async {
        if await engine.look.choose({ await engine.turnOnFolder(id: id) }) {
            await publishSnapshot()
            await refreshFacets()
            await refreshPreview(id: id)
            nudge()
        }
    }

    func removeFolder(id: String) async {
        cloudFileSetAside[id] = nil
        photoRetryAfter[id] = nil
        _ = await engine.look.choose { await engine.removeFolder(id: id) }
        await publishSnapshot()
        let generation = pairingGeneration
        if paired(), let url = await serverURL() {
            await flushPendingPhotoTurnOffs(serverURL: url, generation: generation)
        }
        nudge()
    }

    // MARK: - Shared Folder-Photo Owner Actions

    func suggestedPhotoInterpretation(name: String) -> FolderPhotoInterpretation {
        FolderPhotoWire.suggestedInterpretation(forFolderName: name)
    }

    func setPhotoPath(id: String, enabled: Bool, includeHistory: Bool = false) async {
        let isSaved = await engine.look.choose {
            await engine.setPhotoPath(id: id, enabled: enabled, includeHistory: includeHistory)
        }
        photoRetryAfter[id] = nil
        await publishSnapshot()
        guard isSaved else { return }
        let generation = pairingGeneration
        if paired(), let url = await serverURL() {
            if !enabled {
                await flushPendingPhotoTurnOffs(serverURL: url, generation: generation)
            } else if await ensureCapability(serverURL: url, isInteractive: true), photoCapability.supported == true {
                await syncFolderPhotos(folderID: id, serverURL: url, generation: generation)
                await publishSnapshot()
            }
        }
        nudge()
    }

    func setPhotoInterpretation(id: String, interpretation: FolderPhotoInterpretation) async {
        guard await engine.look.choose({
            await engine.setPhotoInterpretation(id: id, interpretation: interpretation)
        }) else { return }
        await publishSnapshot()
        nudge()
    }

    func setKeepOriginals(id: String, enabled: Bool) async {
        guard await engine.look.choose({ await engine.setKeepOriginals(id: id, enabled: enabled) }) else { return }
        await publishSnapshot()
        nudge()
    }

    /// Re-scans held-out pre-opt-in photo metadata ONLY while keeping `chosen_range = "none"`.
    /// Never commits a history range or uploads historical photo pixels.
    func scanOlderPhotoHistory(id: String) async {
        guard await engine.look.choose({ await engine.scanOlderPhotoHistory(id: id) }) else { return }
        photoRetryAfter[id] = nil
        await publishSnapshot()
        let generation = pairingGeneration
        if paired(), let url = await serverURL(),
           await ensureCapability(serverURL: url, isInteractive: true),
           photoCapability.supported == true
        {
            await syncFolderPhotos(folderID: id, serverURL: url, generation: generation)
            await publishSnapshot()
        }
        nudge()
    }

    /// Unlocks held-out photo history and queues an explicit `configure(range:)` after owner confirmation.
    func includePhotoHistory(id: String, range: PhotoRangeSpec) async {
        guard await engine.look.choose({ await engine.includePhotoHistory(id: id, range: range) }) else { return }
        photoRetryAfter[id] = nil
        await publishSnapshot()
        nudge()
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
        photoCapability.reset()
        backoff.reset()
        listBackoff.reset()
        capabilityBackoff.reset()
        lastTickHadServerURL = false
        lastTickDeliveryStalled = false
        cloudBackoffUntil = .distantPast
        cloudFileSetAside.removeAll()
        photoRetryAfter.removeAll()
        activePhotoSyncTokens.removeAll()
        supportedRefreshDue = .distantPast
        facets = []
        facetsState = paired() ? .offline : .unpaired
        await engine.look.choose { await engine.restartFirstSetup() }
        await publishSnapshot()
        nudge()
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
        let supportedOK = await ensureCapability(serverURL: url, isInteractive: true)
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

        let generation = pairingGeneration
        if paired(), let url = await serverURL(), await ensureCapability(serverURL: url, isInteractive: true) {
            await refreshSupported(serverURL: url, generation: generation)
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

        guard await ensureCapability(serverURL: url, isInteractive: true) else {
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
        if await engine.isRetryOwed {
            if await engine.readListAgain() {
                capability.reset()
                photoCapability.reset()
                supportedRefreshDue = .distantPast
            }
            await engine.saveWhatIsOwed()
            await publishSnapshot()
        }
        let currentNow = now()
        let generation = pairingGeneration
        let canConnect = paired() && !shuttingDown && !ownerPaused() && !syncPaused()
        let needsServer = canConnect ? await engine.hasWorkNeedingServer() : false
        let url = needsServer ? await serverURL() : nil
        lastTickHadServerURL = (url != nil)
        lastTickDeliveryStalled = false
        var hasCapability = false
        if let url {
            hasCapability = await ensureCapability(serverURL: url)
            if hasCapability, currentNow >= supportedRefreshDue, listBackoff.isDue(at: currentNow) {
                await refreshSupported(serverURL: url, generation: generation)
            }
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
            if url != nil, generation == pairingGeneration, capability.supported != false, photoCapability.supported != false {
                let remaining = await engine.pendingPhotoTurnOffIDs()
                hasConnectablePendingPhotoTurnOffs = !remaining.isEmpty
            } else {
                hasConnectablePendingPhotoTurnOffs = false
            }
            await publishSnapshot()
            return
        }

        if hasJournalList, backoff.isDue(at: currentNow) {
            let supportedList = await engine.supportedList()
            // Drain ready chunks up to a small per-tick cap so UI stays responsive.
            for _ in 0..<8 {
                guard !shuttingDown, !ownerPaused(), !syncPaused() else { break }
                guard let upload = await engine.nextDelivery(now: now(), ownerPaused: ownerPaused()) else {
                    lastTickDeliveryStalled = true
                    break
                }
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
                // Changed while it was prepared, so nothing went. That isn't a failed try: prepare it again.
                if answer == .retry, isUploadStopped, await engine.dropIfStale(upload) { continue }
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

        if generation == pairingGeneration, photoCapability.supported != false {
            await flushPendingPhotoTurnOffs(serverURL: url, generation: generation)
            let remaining = await engine.pendingPhotoTurnOffIDs()
            hasConnectablePendingPhotoTurnOffs = !remaining.isEmpty && photoCapability.supported != false
        } else {
            hasConnectablePendingPhotoTurnOffs = false
        }
        if generation == pairingGeneration, photoCapability.supported == true, hasJournalList {
            await syncAllFolderPhotos(serverURL: url, generation: generation)
        }

        await publishSnapshot()
    }

    // MARK: - Shared Folder-Photo Sync Loop (delegates to SolstonePhotosCore.FolderPhotoSyncRunner)

    func flushPendingPhotoTurnOffs(serverURL: String, generation: UInt64) async {
        let pendingIDs = await engine.pendingPhotoTurnOffIDs()
        guard !pendingIDs.isEmpty else { return }
        let adapter = MacFolderPhotoTransportAdapter(transport: transport, serverURL: serverURL)
        await FolderPhotoSyncRunner.flushPendingTurnOffs(
            folderIDs: pendingIDs,
            transport: adapter,
            isCurrent: { [weak self] in
                await MainActor.run { [weak self] in
                    guard let self else { return false }
                    return !self.shuttingDown && self.paired() && self.pairingGeneration == generation
                }
            },
            onCleared: { [engine] folderID in
                await engine.clearPendingPhotoTurnOff(id: folderID)
            },
            onDisabled: { [weak self] in
                await self?.markFolderPhotosDisabled(generation: generation)
            }
        )
    }

    func syncAllFolderPhotos(serverURL: String, generation: UInt64) async {
        let specs = await engine.activePhotoFolders()
        for spec in specs {
            guard !shuttingDown, paired(), generation == pairingGeneration else { return }
            await syncFolderPhotos(spec: spec, serverURL: serverURL, generation: generation)
        }
    }

    func syncFolderPhotos(folderID: String, serverURL: String, generation: UInt64) async {
        let specs = await engine.activePhotoFolders()
        guard let spec = specs.first(where: { $0.id == folderID }) else { return }
        await syncFolderPhotos(spec: spec, serverURL: serverURL, generation: generation)
    }

    private func syncFolderPhotos(
        spec: FolderSourceEngine.ActivePhotoFolderSpec,
        serverURL: String,
        generation: UInt64
    ) async {
        let folderID = spec.id
        if !hasJournalList { await refreshSupported(serverURL: serverURL, generation: generation) }
        guard hasJournalList, activePhotoSyncTokens[folderID] == nil else { return }
        let currentNow = now()
        if let due = photoRetryAfter[folderID], currentNow < due { return }

        let passToken = UUID()
        activePhotoSyncTokens[folderID] = passToken
        defer {
            if activePhotoSyncTokens[folderID] == passToken {
                activePhotoSyncTokens.removeValue(forKey: folderID)
            }
        }

        let supported = await engine.supportedList()
        let host = MacFolderPhotoSyncHost(
            source: self,
            engine: engine,
            reader: reader,
            supported: supported,
            spec: spec,
            generation: generation,
            counters: photoIOCounters
        )
        let adapter = MacFolderPhotoTransportAdapter(transport: transport, serverURL: serverURL)
        let deviceName = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        await FolderPhotoSyncRunner.runPass(
            deviceName: deviceName,
            deviceKind: "mac",
            host: host,
            transport: adapter
        )
    }

    fileprivate func livePhotoPolicy(folderID: String, expectedEpoch: UInt64, generation: UInt64) async -> FolderPhotoLivePolicy? {
        guard generation == pairingGeneration else { return nil }
        return await engine.livePhotoPolicy(
            folderID: folderID,
            expectedEpoch: expectedEpoch,
            paired: paired(),
            ownerPaused: ownerPaused(),
            syncPaused: syncPaused(),
            shuttingDown: shuttingDown,
            cloudHoldReason: cloudFetchHoldReason()
        )
    }

    fileprivate func markFolderPhotosDisabled(generation: UInt64) async {
        // What the journal before this pairing takes says nothing about the new one.
        guard generation == pairingGeneration else { return }
        photoCapability.record(false, at: now())
        await engine.setFolderPhotosCapabilityListed(false)
    }

    fileprivate func schedulePhotoRetryFromRunner(folderID: String, milliseconds: Int64) {
        photoRetryAfter[folderID] = now().addingTimeInterval(Double(milliseconds) / 1000.0)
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

    /// `generation` is the pairing the address was looked up in.
    private func refreshSupported(serverURL: String, generation: UInt64) async {
        guard generation == pairingGeneration else { return }
        let connection = reconnections
        let answer = try? await transport.fetchSupported(serverURL: serverURL)
        guard generation == pairingGeneration else { return }
        guard let list = answer else {
            // A request that failed on the connection before says nothing about this one.
            if connection == reconnections { listBackoff.deferUntilRetry(from: now()) }
            return
        }
        await engine.setSupportedList(list)
        guard generation == pairingGeneration else { return }
        listedPairing = generation
        listBackoff.reset()
        supportedRefreshDue = now().addingTimeInterval(900)
    }

    private func canSend(_ upload: FolderSegmentUpload, generation: UInt64) async -> Bool {
        let isUnchanged = await engine.canSend(upload)
        let canSend = isUnchanged && generation == pairingGeneration && paired() && !shuttingDown && !syncPaused() && !ownerPaused()
        isUploadStopped = !canSend
        return canSend
    }

    private func ensureCapability(serverURL: String, isInteractive: Bool = false) async -> Bool {
        let currentNow = now()
        let generation = pairingGeneration
        if capability.needsCheck(at: currentNow) || photoCapability.needsCheck(at: currentNow) {
            if !isInteractive && !capabilityBackoff.isDue(at: currentNow) {
                return capability.supported == true
            }
            let connection = reconnections
            do {
                let caps = try await transport.capabilities(serverURL: serverURL)
                // What the journal before this pairing takes says nothing about the new one.
                guard generation == pairingGeneration else { return false }
                let checkedAt = now()
                capability.record(caps.contains(capability.name), at: checkedAt)
                photoCapability.record(FolderPhotoWire.supportsCapability(caps), at: checkedAt)
                capabilityBackoff.reset()
                await engine.setFolderPhotosCapabilityListed(photoCapability.supported)
            } catch {
                guard generation == pairingGeneration else { return false }
                if connection == reconnections {
                    capabilityBackoff.deferUntilRetry(from: now())
                }
                return capability.supported == true
            }
        }
        return capability.supported == true
    }

    private func publishSnapshot() async {
        let journalNeedsUpdate = paired() && capability.supported == false
        let holdReason: FolderCloudHoldReason? = (!ownerPaused() && !syncPaused()) ? cloudFetchHoldReason() : nil
        let next = await engine.snapshot(
            paired: paired(),
            ownerPaused: ownerPaused(),
            journalNeedsUpdate: journalNeedsUpdate,
            facets: facets,
            facetsState: facetsState,
            cloudHoldReason: holdReason,
            now: now()
        )
        let isNewlyOwed = next.isRetryOwed && !snapshot.isRetryOwed
        if snapshot != next {
            snapshot = next
        }
        // With no folder on, nothing else would wake the loop to try again.
        if isNewlyOwed { nudge() }
    }
}

/// Thin macOS transport binding bridging `FolderSourceTransport` to `FolderPhotoSyncTransport`.
private struct MacFolderPhotoTransportAdapter: FolderPhotoSyncTransport {
    let transport: any FolderSourceTransport
    let serverURL: String

    private static func mapResult<T>(_ result: FolderPhotoHTTPResult<T>) -> FolderPhotoRouteOutcome<T> {
        switch result {
        case .ok(let value): return .ok(value)
        case .folderPhotosDisabled: return .disabled
        case .scanRestartRequired: return .scanRestart
        case .scanBusy(let ms): return .busy(retryAfterSeconds: Double(ms) / 1000.0)
        case .retryable(_, let ms):
            if let ms { return .busy(retryAfterSeconds: Double(ms) / 1000.0) }
            return .transient
        case .permanentFailure(let code, let reason): return .rejected(statusCode: code, reasonCode: reason)
        }
    }

    func postScanStart(_ request: FolderPhotoScanStartRequest) async -> FolderPhotoRouteOutcome<FolderPhotoScanStartResponse> {
        Self.mapResult(await transport.postFolderPhotoScanStart(request, serverURL: serverURL))
    }

    func postScanBatch(_ request: FolderPhotoScanBatchRequest) async -> FolderPhotoRouteOutcome<FolderPhotoScanBatchResponse> {
        Self.mapResult(await transport.postFolderPhotoScanBatch(request, serverURL: serverURL))
    }

    func postScanFinish(_ request: FolderPhotoScanFinishRequest) async -> FolderPhotoRouteOutcome<FolderPhotoScanFinishResponse> {
        Self.mapResult(await transport.postFolderPhotoScanFinish(request, serverURL: serverURL))
    }

    func postScanChanges(_ request: FolderPhotoScanChangesRequest) async -> FolderPhotoRouteOutcome<FolderPhotoScanChangesResponse> {
        Self.mapResult(await transport.postFolderPhotoScanChanges(request, serverURL: serverURL))
    }

    func postConfigure(_ request: FolderPhotoConfigureRequest) async -> FolderPhotoRouteOutcome<PhotoCollectionStatus> {
        Self.mapResult(await transport.postFolderPhotoConfigure(request, serverURL: serverURL))
    }

    func fetchStatus(folderID: String) async -> FolderPhotoRouteOutcome<FolderPhotoStatusResponse> {
        Self.mapResult(await transport.fetchFolderPhotoStatus(folderID: folderID, serverURL: serverURL))
    }

    func fetchWanted(folderID: String, limit: Int) async -> FolderPhotoRouteOutcome<FolderPhotoWantedResponse> {
        Self.mapResult(await transport.fetchFolderPhotoWanted(folderID: folderID, limit: limit, serverURL: serverURL))
    }

    func postNonCopy(_ request: PhotoNonCopyReport) async -> FolderPhotoRouteOutcome<FolderPhotoNonCopyResponse> {
        Self.mapResult(await transport.postFolderPhotoNonCopy(request, serverURL: serverURL))
    }

    func uploadPixels(
        filename: String,
        bytes: Data,
        metaPhoto: MetaPhotoUpload,
        capturedAt: String?,
        isCurrent: @escaping @Sendable () async -> Bool
    ) async -> FolderPhotoPixelUploadOutcome {
        switch await transport.uploadFolderPhotoPixels(
            filename: filename,
            bytes: bytes,
            metaPhoto: metaPhoto,
            capturedAt: capturedAt,
            serverURL: serverURL,
            isCurrent: isCurrent
        ) {
        case .ack(let ack): return .ack(ack)
        case .folderPhotosDisabled: return .disabled
        case .scanRestartRequired: return .scanRestart
        case .retryable(_, let ms):
            if let ms { return .busy(retryAfterSeconds: Double(ms) / 1000.0) }
            return .transient
        case .permanentFailure(let code, let reason): return .rejected(statusCode: code, reasonCode: reason)
        }
    }
}

private final class PhotoUncoveredPrefixBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: [String]?

    func set(_ prefixes: [String]) {
        lock.withLock { value = prefixes }
    }

    func take() -> [String]? {
        lock.withLock {
            let out = value
            value = nil
            return out
        }
    }
}

/// Thin macOS host binding bridging `FolderSource` + `FolderSourceEngine` + `FolderSystemReading`
/// to `FolderPhotoSyncHost` with live epoch/folder checks at every effect and commit.
private struct MacFolderPhotoSyncHost: FolderPhotoSyncHost, @unchecked Sendable {
    weak var source: FolderSource?
    let engine: FolderSourceEngine
    let reader: any FolderSystemReading
    let supported: FolderSupportedList
    let spec: FolderSourceEngine.ActivePhotoFolderSpec
    let generation: UInt64
    let counters: FolderPhotoIOCounters
    let uncoveredBox = PhotoUncoveredPrefixBox()

    func livePolicy() async -> FolderPhotoLivePolicy? {
        guard let source else { return nil }
        return await source.livePhotoPolicy(
            folderID: spec.id,
            expectedEpoch: spec.stateEpoch,
            generation: generation
        )
    }

    func loadState() async -> FolderPhotoSyncState? {
        await engine.readPhotoSyncState(folderID: spec.id, expectedEpoch: spec.stateEpoch)
    }

    func latestStateForMerge() async -> FolderPhotoSyncState? {
        await engine.readPhotoSyncState(folderID: spec.id, expectedEpoch: spec.stateEpoch)
    }

    func commitState(_ state: FolderPhotoSyncState, status: PhotoCollectionStatus?) async -> Bool {
        await engine.commitPhotoSyncState(
            state,
            folderID: spec.id,
            expectedEpoch: spec.stateEpoch,
            status: status,
            uncoveredSoftwarePrefixes: uncoveredBox.take()
        )
    }

    func performWalkAndProbes(state: FolderPhotoSyncState) async -> FolderPhotoWalkProbeOutcome? {
        let reader = self.reader
        let supported = self.supported
        let spec = self.spec
        let uncoveredBox = self.uncoveredBox
        let edge = FolderPhotoEdgeMac(
            reader: reader,
            rootPath: spec.path,
            bookmark: spec.bookmark,
            counters: counters
        )
        return await Task.detached(priority: .utility) { () -> FolderPhotoWalkProbeOutcome? in
            var walk = reader.walk(
                rootPath: spec.path,
                bookmark: spec.bookmark,
                includeSoftwarePackages: spec.includeSoftwarePackages
            )
            guard walk.status == .ok, !walk.packagePrefixes.contains("") else { return nil }
            var keptPreserved: [String] = []
            if !spec.includeSoftwarePackages && !spec.preservedExcludedPackages.isEmpty && !walk.unreachablePrefixes.isEmpty {
                keptPreserved = spec.preservedExcludedPackages.filter { prefix in
                    walk.unreachablePrefixes.contains { FolderSoftwarePackages.prefixesOverlapCI(prefix, $0) }
                }
                if !keptPreserved.isEmpty {
                    walk.files.removeAll { FolderSoftwarePackages.pathUnderPrefixesCI($0.relativePath, prefixes: keptPreserved) }
                }
            }
            let allWalked = walk.files.map(\.photoListing)
            let photoFiles: [FolderPhotoWalkedFile] = walk.files.compactMap { file -> FolderPhotoWalkedFile? in
                let ext = file.fileExtension.lowercased()
                guard FolderPhotoMetadataConstants.supportedStillExtensions.contains(ext)
                        || supported.isImageExtension(ext)
                else { return nil }
                if reader.isCloudScreenshotPlaceholder(path: file.absolutePath, rootPath: spec.path, bookmark: spec.bookmark) {
                    return nil
                }
                return file.photoListing
            }
            var working = state
            var retiredPhotoStateChanged = false
            if !spec.includeSoftwarePackages {
                let photoRetire = FolderSoftwarePackages.mergePackagePrefixesCI(walk.retirePackages + keptPreserved)
                if FolderSourceEngine.retireSoftwarePhotos(in: &working, prefixes: photoRetire) {
                    retiredPhotoStateChanged = true
                }
            }
            if spec.photoInventoryOwed { working.reconcileHeldOut(walk, inventory: true) }

            let uncovered = spec.photoUncoveredSoftwarePrefixes
            let pendingHistoricalRange =
                (working.pendingRange != nil && working.pendingRange != .newOnly)
                || (working.pendingWidenRange != nil && working.pendingWidenRange != .newOnly)
            let awaitingInitialSetupScan =
                !working.scanCompleted && !working.bootstrapZeroScanPending && working.pendingInitialRange == nil
            let awaitingJournalRangeChoice =
                spec.photoAwaitingInitialRange
                || working.lastStatus?.substate == "choose"
                || working.lastStatus?.substate == "awaiting_range"
            let hasHistory = working.olderPhotoHistoryScanRequested
                || spec.photoHistoryOptedIn
                || (working.lastStatus?.isPhotoHistoryOptedIn ?? false)
                || pendingHistoricalRange
                || awaitingInitialSetupScan
                || awaitingJournalRangeChoice
            let existingCandidateIDs = Set(working.items.keys)
            var uncoveredStateChanged = false

            if !uncovered.isEmpty && !hasHistory {
                let existingItemPaths = Set(working.items.values.map(\.relPath))
                var existingExcluded = Set(working.preOptInExcluded.map(\.relPath))
                for file in photoFiles where FolderSoftwarePackages.pathUnderPrefixesCI(file.relativePath, prefixes: uncovered) {
                    if !existingItemPaths.contains(file.relativePath) && existingExcluded.insert(file.relativePath).inserted {
                        working.preOptInExcluded.append(FolderPhotoPreOptInEntry(file))
                        uncoveredStateChanged = true
                    }
                }
                for deferredPath in walk.deferredPaths.sorted()
                where FolderSoftwarePackages.pathUnderPrefixesCI(deferredPath, prefixes: uncovered) {
                    if !existingItemPaths.contains(deferredPath) && existingExcluded.insert(deferredPath).inserted {
                        working.preOptInExcluded.append(FolderPhotoPreOptInEntry(relPath: deferredPath))
                        uncoveredStateChanged = true
                    }
                }
            }

            let probes = working.planMetadataProbes(
                allWalkedFiles: allWalked,
                photoFiles: photoFiles,
                allowRemote: false
            )
            var results: [FolderPhotoMetadataProbeResult] = []
            results.reserveCapacity(probes.count)
            for probe in probes {
                if Task.isCancelled { break }
                let outcome = edge.inspectMetadata(
                    relativePath: probe.relativePath,
                    sidecarPath: probe.sidecarPath,
                    sidecarState: probe.sidecarState,
                    allowRemote: false
                )
                results.append(FolderPhotoMetadataProbeResult(relativePath: probe.relativePath, outcome: outcome))
            }
            let downed = walk.unreachablePrefixes + Array(walk.deferredPaths)
            // A folder this app isn't allowed into can't hold up a scan of older photos the owner asked for.
            let isWhole = walk.complete || ((state.olderPhotoHistoryScanRequested || !state.scanCompleted) && walk.isWholeButForDeniedDirs)
            let preExistingExcludedPaths = Set(working.preOptInExcluded.map(\.relPath))
            var changed = working.applyWalkAndProbes(
                allWalkedFiles: allWalked,
                photoFiles: photoFiles,
                probeResults: results,
                completeListing: isWhole,
                downedSubmounts: downed,
                mountedDirectories: walk.complete ? walk.mountedDirectories : nil
            ) || working.preOptInExcluded != state.preOptInExcluded || uncoveredStateChanged || retiredPhotoStateChanged

            if !uncovered.isEmpty {
                let remaining: [String]
                if !hasHistory {
                    remaining = uncovered.filter { prefix in
                        walk.unreachablePrefixes.contains { FolderSoftwarePackages.prefixesOverlapCI(prefix, $0) }
                    }
                    if remaining.isEmpty
                        && (!working.needsFullScan || working.bootstrapZeroScanPending)
                        && working.needsWalkBeforeFullScan
                    {
                        working.needsWalkBeforeFullScan = false
                        changed = true
                    }
                } else {
                    // When history is opted in (including `olderPhotoHistoryScanRequested`), a transient
                    // `.unavailable` probe inside an uncovered package must stay retryable instead of being
                    // moved into `preOptInExcluded` by `applyWalkAndProbes`.
                    let beforeRestore = working.preOptInExcluded.count
                    working.preOptInExcluded.removeAll { entry in
                        !preExistingExcludedPaths.contains(entry.relPath)
                            && FolderSoftwarePackages.pathUnderPrefixesCI(entry.relPath, prefixes: uncovered)
                    }
                    if working.preOptInExcluded.count != beforeRestore {
                        changed = true
                    }
                    let completedProbePaths = Set(results.compactMap { res -> String? in
                        if case .unavailable = res.outcome { return nil }
                        return res.relativePath
                    })
                    let pendingProbePaths = Set(probes.map(\.relativePath)).subtracting(completedProbePaths)
                    let anyBlockedOrPending = uncovered.contains { prefix in
                        walk.unreachablePrefixes.contains { FolderSoftwarePackages.prefixesOverlapCI(prefix, $0) }
                            || pendingProbePaths.contains { FolderSoftwarePackages.pathInPrefixCI($0, prefix: prefix) }
                    }
                    if anyBlockedOrPending {
                        // Keep the entire uncovered set atomic and defer `needsFullScan = true` until
                        // every uncovered prefix finishes probing with zero blocked directories. That
                        // way flipping OFF between passes retires every already-probed prefix cleanly
                        // and never leaves `needsWalkBeforeFullScan` wedged by a partial `needsFullScan`.
                        remaining = uncovered
                        if !working.needsWalkBeforeFullScan {
                            working.needsWalkBeforeFullScan = true
                            changed = true
                        }
                    } else {
                        remaining = []
                        let uncoveredAnyPhoto = working.items.values.contains { item in
                            FolderSoftwarePackages.pathUnderPrefixesCI(item.relPath, prefixes: uncovered)
                                && (!existingCandidateIDs.contains(item.candidateID) || item.syncedRevision == nil)
                        }
                        if uncoveredAnyPhoto && !working.needsFullScan {
                            working.needsFullScan = true
                            changed = true
                        }
                        if working.needsWalkBeforeFullScan
                            && (isWhole
                                || !state.needsFullScan
                                || (working.scanCompleted
                                    && !working.olderPhotoHistoryScanRequested
                                    && working.pendingRange == nil
                                    && working.pendingWidenRange == nil
                                    && !working.pendingActivate))
                        {
                            working.needsWalkBeforeFullScan = false
                            changed = true
                        }
                    }
                }
                if remaining != uncovered {
                    uncoveredBox.set(remaining)
                    changed = true
                }
            }

            return FolderPhotoWalkProbeOutcome(state: working, completeListing: walk.complete, changed: changed)
        }.value
    }

    func prepareWanted(
        candidateID: String,
        state: FolderPhotoSyncState,
        allowRemote: Bool
    ) async -> (state: FolderPhotoSyncState, outcome: FolderPhotoWantedPreparationOutcome) {
        let edge = FolderPhotoEdgeMac(
            reader: reader,
            rootPath: spec.path,
            bookmark: spec.bookmark,
            counters: counters
        )
        return await Task.detached(priority: .utility) {
            var mutable = state
            let res = mutable.prepareWantedUpload(candidateID: candidateID, edge: edge, allowRemote: allowRemote)
            return (mutable, res)
        }.value
    }

    func releaseCloudDownload(relativePath: String, sizeBytes: UInt64, mtimeMs: Int64) async {
        let absPath = (spec.path as NSString).appendingPathComponent(relativePath)
        let reader = self.reader
        let spec = self.spec
        Task.detached(priority: .utility) {
            reader.releaseCloudDownload(
                path: absPath,
                rootPath: spec.path,
                bookmark: spec.bookmark,
                sizeBytes: Int64(min(sizeBytes, UInt64(Int64.max))),
                modifiedMs: mtimeMs
            )
        }
    }

    func markFolderPhotosDisabled() async {
        await source?.markFolderPhotosDisabled(generation: generation)
    }

    func scheduleRetryAfter(milliseconds: Int64) async {
        await source?.schedulePhotoRetryFromRunner(folderID: spec.id, milliseconds: milliseconds)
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
