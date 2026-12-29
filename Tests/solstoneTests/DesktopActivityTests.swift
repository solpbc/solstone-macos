// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import Foundation
import CoreGraphics
import Observation
import os
import SolstoneCore
import Testing
@testable import solstone

@Suite("DesktopActivityTests")
struct DesktopActivityTests {
    private func root() throws -> URL {
        let root = URL(fileURLWithPath: "/var/tmp").appendingPathComponent("activity-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func artifacts(_ root: URL) -> [URL] {
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
        return files.compactMap { $0 as? URL }.filter { $0.lastPathComponent.hasSuffix("_desktop_activity.jsonl") }
    }

    private func rows(_ root: URL) throws -> [DesktopActivityRow] {
        try artifacts(root).flatMap { file in
            try Data(contentsOf: file).split(separator: 0x0A).map { try JSONDecoder().decode(DesktopActivityRow.self, from: Data($0)) }
        }.sorted { $0.ts < $1.ts }
    }

    private func suite() throws -> (UserDefaults, String) {
        let name = "desktop-activity-\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: name)), name)
    }

    private static let activityKeys = ["isActivityEnabled", "activityTitlesEnabled", "activityURLsEnabled", "activityContinuesThroughPause"]

    @Test func activityTitlesAndAddressesDefaultOnAndOnlyOwnerChoicesAreSaved() throws {
        let (defaults, name) = try suite()
        defer { defaults.removePersistentDomain(forName: name) }
        let original = AppConfig.load(from: defaults)
        #expect(original.isActivityEnabled && original.activityTitlesEnabled && original.activityURLsEnabled)
        #expect(!original.activityContinuesThroughPause && original.activityAccessibilityEnabled)
        let settings = DesktopActivitySettings(original)
        #expect(settings.enabled && settings.titles && settings.urls && settings.accessibility)

        // Saving a config nobody changed writes none of these, so a missing key keeps the code default.
        try original.save(to: defaults)
        #expect(Self.activityKeys.allSatisfy { defaults.object(forKey: $0) == nil })

        var config = AppConfig.load(from: defaults)
        config.activityTitlesEnabled = false
        config.activityContinuesThroughPause = true
        try config.save(to: defaults)
        #expect(defaults.object(forKey: "activityTitlesEnabled") as? Bool == false)
        #expect(defaults.object(forKey: "activityContinuesThroughPause") as? Bool == true)
        #expect(defaults.object(forKey: "isActivityEnabled") == nil && defaults.object(forKey: "activityURLsEnabled") == nil)
        let restored = AppConfig.load(from: defaults)
        #expect(!restored.activityTitlesEnabled && restored.activityURLsEnabled)
        #expect(restored.isActivityEnabled && restored.activityContinuesThroughPause)
    }

    @Test func savedActivityValuesFromEarlierBuildsAreDiscardedOnce() throws {
        let (defaults, name) = try suite()
        defer { defaults.removePersistentDomain(forName: name) }
        // What an earlier build saved on first run, plus owner settings that must survive.
        for key in ["isActivityEnabled", "activityTitlesEnabled", "activityURLsEnabled"] { defaults.set(false, forKey: key) }
        defaults.set(true, forKey: "activityAccessibilityEnabled")
        defaults.set(false, forKey: "isMicrophoneCaptureEnabled")
        defaults.set(["fixture"], forKey: "excludedTitlePatterns")

        AppConfig.adoptActivityFollowsScreenIfNeeded(defaults)
        var migrated = AppConfig.load(from: defaults)
        #expect(migrated.isActivityEnabled && migrated.activityTitlesEnabled && migrated.activityURLsEnabled)
        #expect(migrated.activityAccessibilityEnabled)
        #expect(!migrated.isMicrophoneCaptureEnabled && migrated.excludedTitlePatterns == ["fixture"])

        // An owner's off after the migration stays off, however often the app starts again.
        migrated.isActivityEnabled = false
        migrated.activityURLsEnabled = false
        try migrated.save(to: defaults)
        AppConfig.adoptActivityFollowsScreenIfNeeded(defaults)
        AppConfig.adoptActivityFollowsScreenIfNeeded(defaults)
        let later = AppConfig.load(from: defaults)
        #expect(!later.isActivityEnabled && !later.activityURLsEnabled && later.activityTitlesEnabled)
    }

    @Test func activityFollowsScreenAndPauseUnlessTurnedOffOrKeptOn() {
        func runs(_ config: AppConfig, paused: Bool = false, stopped: Bool = false) -> Bool {
            config.isActivitySourceOn && !config.activityHeld(paused: paused, stopped: stopped)
        }
        let following = AppConfig()
        #expect(runs(following))
        #expect(!runs(following, paused: true) && !runs(following, stopped: true))
        #expect(!runs(AppConfig(isScreenCaptureEnabled: false)))

        var off = AppConfig(); off.isActivityEnabled = false
        var offKeptOn = off; offKeptOn.activityContinuesThroughPause = true
        for config in [off, offKeptOn] {
            #expect(!runs(config) && !runs(config, paused: true) && !runs(config, stopped: true))
        }

        var keptOn = AppConfig(isScreenCaptureEnabled: false, isMicrophoneCaptureEnabled: false)
        keptOn.activityContinuesThroughPause = true
        #expect(runs(keptOn) && runs(keptOn, paused: true) && runs(keptOn, stopped: true))
    }

    @Test @MainActor func pauseClosesActivityUnlessItIsKeptOnThroughPause() async throws {
        for keptOn in [false, true] {
            let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
            let state = State()
            var config = AppConfig()
            if keptOn { config.activityContinuesThroughPause = true }
            let selected = config
            let app = DesktopActivityApp(pid: 42, name: "Fixture", bundleID: "example.fixture")
            let source = DesktopActivitySource(storage: StorageManager(baseDirectory: root.appendingPathComponent("captures")),
                eligibility: { !selected.activityHeld(paused: state.paused, stopped: false) }, locked: { false }, foreground: { app },
                reader: { _, _, _ in DesktopActivityObservation(rows: [DesktopActivityRow(kind: "foreground", method: "nsworkspace", app: "Fixture")]) },
                now: { state.now })
            source.configure(config)
            await source.sample()?.value
            state.now.addTimeInterval(7); state.paused = true
            // What the pause hook does.
            source.invalidate(); await source.sample()?.value
            state.now.addTimeInterval(7)
            await source.sample()?.value
            source.invalidate()
            let result = try rows(root)
            #expect(source.paused != keptOn)
            #expect(result.count == (keptOn ? 2 : 1))
            #expect(result.allSatisfy { $0.end_ts - $0.ts == 7_000 })
        }
    }

    @Test @MainActor func screenOffTurnsActivityOffUnlessKeptOnThroughPause() async throws {
        for keptOn in [false, true] {
            let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
            let app = DesktopActivityApp(pid: 42, name: "Fixture", bundleID: "example.fixture")
            let source = DesktopActivitySource(storage: StorageManager(baseDirectory: root.appendingPathComponent("captures")),
                eligibility: { true }, locked: { false }, foreground: { app },
                reader: { _, _, _ in DesktopActivityObservation(rows: [DesktopActivityRow(kind: "foreground", method: "nsworkspace", app: "Fixture")]) })
            var config = AppConfig(isScreenCaptureEnabled: false)
            if keptOn { config.activityContinuesThroughPause = true }
            source.configure(config)
            await source.sample()?.value
            source.invalidate()
            #expect(source.enabled == keptOn)
            #expect(artifacts(root).isEmpty != keptOn)
        }
    }

    @Test func addressesRetainOnlyWebOriginAndPath() {
        #expect(desktopActivityURL("https://name:password@example.com:8443/a%20b?q=secret#token") == "https://example.com:8443/a%20b")
        #expect(desktopActivityURL("https://example.com/second") == "https://example.com/second")
        #expect(desktopActivityURL("file:///secret") == nil)
        #expect(desktopActivityURL("unfinished address") == nil)
    }

    private struct NoAccessibility: AccessibilityTitleReading {
        func titles(pid: pid_t) -> [CGWindowID: String] { [:] }
    }

    @Test func noteKeepsUnknownAndWithholdsOnlyConfirmedPrivate() {
        var cache: [ProtectedVideoCacheKey: TitleVerdict] = [:]
        func included(_ app: String, _ title: String) -> Bool {
            protectedVideoObservationIncluded(
                match: ProtectedVideoMatch(windowID: 1, pid: 42, ownerName: app, title: title, service: "Fixture"),
                excludedAppNames: [], excludedTitlePatterns: [], excludePrivateBrowsing: true,
                excludePrivateBrowsingAccessibility: true, accessibilityReader: NoAccessibility(), verdictCache: &cache)
        }
        #expect(included("Google Chrome", "Fixture"))
        #expect(included("Firefox", ""))
        #expect(!included("Firefox", "Fixture — Private Browsing"))
    }

    @Test @MainActor func activityOnlyMenubarReflectsCollectionAndPause() throws {
        var config = AppConfig(isScreenCaptureEnabled: false, isMicrophoneCaptureEnabled: false)
        config.activityContinuesThroughPause = true
        let state = AppState.forSnapshot(config: config)
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let eligibility = State()
        let source = DesktopActivitySource(storage: StorageManager(baseDirectory: root.appendingPathComponent("captures")),
            eligibility: { eligibility.eligible }, locked: { false }, foreground: { nil })
        state.activitySource = source
        source.configure(config)
        #expect(state.observationRowState == .observing)
        eligibility.eligible = false
        source.invalidate()
        #expect(state.observationRowState == .paused)
    }

    @Test @MainActor func turningOffLastMediaSourceLeavesKeptOnActivityEligible() async throws {
        var config = AppConfig(isScreenCaptureEnabled: false, isMicrophoneCaptureEnabled: false)
        config.activityContinuesThroughPause = true
        let state = AppState.forSnapshot(config: config)
        state.configSaver = { _ in }
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        state.captureManager.seedRecordingForTesting(currentSegment: FakeCaptureSegment(outputDirectory: root), sources: .screen)
        state.isRecording = true
        await state.applySelectedSourcesToRunningSession()
        #expect(!state.capture.isExplicitlyStopped && !state.capture.isUserStopped)
    }

    @Test func checkpointSurvivesRestartAndDoesNotExtendAcrossDowntime() throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let storage = StorageManager(baseDirectory: root.appendingPathComponent("captures"))
        nonisolated(unsafe) var writes = 0
        let store = DesktopActivityStore(storage: storage, write: { data, url in
            writes += 1; try DesktopActivityStore.durableWrite(data, url)
        })
        let row = DesktopActivityRow(kind: "foreground", method: "nsworkspace", app: "Fixture")
        let start: Int64 = 1_800_000_001_000
        try store.observe([row], at: start)
        let afterFirst = writes
        // A minute and a bit of the same observation, sampled every 5 s: saved once, at the minute.
        for tick in 1...13 { try store.observe([row], at: start + Int64(tick) * 5_000) }
        #expect(writes - afterFirst == 1)
        // A crash now: the restart seals what was saved, at most a minute behind, never the gap.
        let recovered = DesktopActivityStore(storage: storage)
        try recovered.recover()
        let result = try rows(root)
        #expect(result.count == 1)
        #expect(result.first?.ts == start && result.first?.end_ts == start + 60_000)
        try DesktopActivityStore(storage: storage).recover()
        #expect(artifacts(root).count == 1)
    }

    @Test func intervalsSplitWithoutOverlapAtSegmentBoundary() throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let store = DesktopActivityStore(storage: StorageManager(baseDirectory: root.appendingPathComponent("captures")))
        let row = DesktopActivityRow(kind: "activity", method: "quartz", state: "idle")
        let boundary: Int64 = 1_800_000_300_000
        try store.observe([row], at: boundary - 1_000)
        try store.observe([row], at: boundary + 2_000)
        try store.end(at: boundary + 3_000)
        let result = try rows(root)
        #expect(result.count == 2)
        #expect(result[0].ts == boundary - 1_000 && result[0].end_ts == boundary)
        #expect(result[1].ts == boundary && result[1].end_ts == boundary + 3_000)
        #expect(result.allSatisfy { $0.app == nil && $0.title == nil && $0.url == nil })
    }

    @Test func captureSegmentTakesItsRowsAtTheCutAndLaterRowsContinue() throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let storage = StorageManager(baseDirectory: root.appendingPathComponent("captures"))
        var publications: [URL] = []
        let store = DesktopActivityStore(storage: storage, onSealed: { publications.append($0) })
        let start: Int64 = 1_800_000_001_000, cut = start + 301_000
        let (capture, prefix) = try storage.createSegmentDirectory(
            segmentStartTime: Date(timeIntervalSince1970: Double(start) / 1000), timeZone: .current)
        let a = DesktopActivityRow(kind: "foreground", method: "nsworkspace", app: "A")
        let b = DesktopActivityRow(kind: "foreground", method: "nsworkspace", app: "B")
        try store.observe([a], at: start, captureOpen: true)
        try store.observe([b], at: start + 7_000, captureOpen: true)
        // Neither an app switch nor the five-minute boundary seals rows of their own while capture runs.
        try store.end(at: start + 8_000, captureOpen: true)
        try store.observe([b], at: start + 300_000, captureOpen: true)
        #expect(artifacts(root).isEmpty)

        try store.place(into: capture, at: cut)
        #expect(publications.isEmpty)
        let inside = artifacts(root).filter { $0.deletingLastPathComponent().lastPathComponent == capture.lastPathComponent }
        #expect(artifacts(root).count == 1 && inside.count == 1)
        #expect(inside.first?.lastPathComponent.hasPrefix("\(prefix)_") == true)
        var result = try rows(root)
        #expect(result.map(\.app) == ["A", "B", "B"])
        #expect(result[0].ts == start && result[0].end_ts == start + 7_000)
        #expect(result[1].ts == start + 7_000 && result[1].end_ts == start + 8_000)
        #expect(result[2].ts == start + 300_000 && result[2].end_ts == cut)

        // Without capture, the row still in front goes on from the cut into a segment of its own.
        try store.end(at: cut + 5_000)
        #expect(publications.count == 1)
        result = try rows(root)
        #expect(artifacts(root).count == 2 && result.count == 4)
        #expect(result[3].app == "B" && result[3].ts == cut && result[3].end_ts == cut + 5_000)
    }

    @Test func placementInterruptedBeforeItsWriteFinishesInTheSameSegment() throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let storage = StorageManager(baseDirectory: root.appendingPathComponent("captures"))
        let start: Int64 = 1_800_000_001_000
        let (capture, _) = try storage.createSegmentDirectory(
            segmentStartTime: Date(timeIntervalSince1970: Double(start) / 1000), timeZone: .current)
        let interrupted = DesktopActivityStore(storage: storage, write: { data, url in
            if url.lastPathComponent.hasSuffix("_desktop_activity.jsonl") { throw CocoaError(.fileWriteOutOfSpace) }
            try DesktopActivityStore.durableWrite(data, url)
        })
        try interrupted.observe([DesktopActivityRow(kind: "foreground", method: "nsworkspace", app: "A")], at: start, captureOpen: true)
        #expect(throws: (any Error).self) { try interrupted.place(into: capture, at: start + 5_000) }
        #expect(artifacts(root).isEmpty)

        try DesktopActivityStore(storage: storage).recover()
        let count = artifacts(root).count
        try DesktopActivityStore(storage: storage).recover()
        #expect(artifacts(root).count == count)
        let inside = artifacts(root).filter { $0.deletingLastPathComponent().lastPathComponent == capture.lastPathComponent }
        #expect(inside.count == 1)
        let placed = try Data(contentsOf: try #require(inside.first)).split(separator: 0x0A)
            .map { try JSONDecoder().decode(DesktopActivityRow.self, from: Data($0)) }
        #expect(placed.count == 1 && placed[0].app == "A" && placed[0].ts == start && placed[0].end_ts == start + 5_000)
    }

    @Test func rowsFromASegmentThatFinishedWithoutThemAreSealedOnTheirOwn() throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let storage = StorageManager(baseDirectory: root.appendingPathComponent("captures"))
        let start: Int64 = 1_800_000_001_000
        let (capture, prefix) = try storage.createSegmentDirectory(
            segmentStartTime: Date(timeIntervalSince1970: Double(start) / 1000), timeZone: .current)
        let interrupted = DesktopActivityStore(storage: storage, write: { data, url in
            if url.lastPathComponent.hasSuffix("_desktop_activity.jsonl") { throw CocoaError(.fileWriteOutOfSpace) }
            try DesktopActivityStore.durableWrite(data, url)
        })
        try interrupted.observe([DesktopActivityRow(kind: "foreground", method: "nsworkspace", app: "A")], at: start, captureOpen: true)
        #expect(throws: (any Error).self) { try interrupted.place(into: capture, at: start + 5_000) }
        let finished = capture.deletingLastPathComponent().appendingPathComponent("\(prefix)_5")
        try FileManager.default.moveItem(at: capture, to: finished)

        try DesktopActivityStore(storage: storage).recover()
        #expect(artifacts(root).allSatisfy { $0.deletingLastPathComponent().lastPathComponent != finished.lastPathComponent })
        let result = try rows(root)
        #expect(result.first?.app == "A" && result.first?.ts == start && result.first?.end_ts == start + 5_000)
    }

    @Test func withheldWindowDoesNotStrandEarlierRowsPastCadence() throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let store = DesktopActivityStore(storage: StorageManager(baseDirectory: root.appendingPathComponent("captures")))
        let start: Int64 = 1_800_000_001_000
        try store.observe([DesktopActivityRow(kind: "foreground", method: "nsworkspace", app: "Earlier")], at: start)
        try store.observe([], at: start + 4_000)
        #expect(artifacts(root).isEmpty)
        try store.observe([], at: 1_800_000_300_000)
        let result = try rows(root)
        #expect(result.count == 1)
        #expect(result[0].end_ts == start + 4_000)
    }

    @Test func endingAnUnchangedObservationSavesItsLatestEnd() throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let store = DesktopActivityStore(storage: StorageManager(baseDirectory: root.appendingPathComponent("captures")))
        let row = DesktopActivityRow(kind: "foreground", method: "nsworkspace", app: "Fixture")
        let start: Int64 = 1_800_000_001_000
        try store.observe([row], at: start)
        try store.observe([row], at: start + 20_000)
        // Quit, lock and sleep end the observation; the end is saved at once, not a minute later.
        try store.end(at: start + 25_000)
        let result = try rows(root)
        #expect(result.count == 1 && result[0].end_ts == start + 25_000)
    }

    @Test func unchangedTicksDuringCaptureWriteNothing() throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        nonisolated(unsafe) var writes = 0
        let store = DesktopActivityStore(storage: StorageManager(baseDirectory: root.appendingPathComponent("captures")),
                                         write: { data, url in writes += 1; try DesktopActivityStore.durableWrite(data, url) })
        let start: Int64 = 1_800_000_001_000
        try store.observe([DesktopActivityRow(kind: "foreground", method: "nsworkspace", app: "Fixture")], at: start, captureOpen: true)
        // A withheld window stays in front while the capture segment is open: each tick ends nothing new.
        try store.end(at: start + 5_000, captureOpen: true)
        let afterClose = writes
        for tick in 2...13 { try store.end(at: start + Int64(tick) * 5_000, captureOpen: true) }
        #expect(writes == afterClose)
        #expect(store.checkpoint.closed.count == 1 && store.checkpoint.closed[0].end_ts == start + 5_000)
    }

    @Test @MainActor func samplingTimerRunsOnlyWhileActivityIsOn() throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let source = DesktopActivitySource(storage: StorageManager(baseDirectory: root.appendingPathComponent("captures")),
            eligibility: { false }, locked: { false }, foreground: { nil })
        defer { source.stop() }
        var config = AppConfig(); config.isActivityEnabled = false
        source.start(config: config)
        #expect(!source.isSampling)
        config.isActivityEnabled = true
        source.configure(config)
        #expect(source.isSampling)
        config.isActivityEnabled = false
        source.configure(config)
        #expect(!source.isSampling)
    }

    @Test func failedCheckpointWriteKeepsLastCommittedObservation() throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let storage = StorageManager(baseDirectory: root.appendingPathComponent("captures"))
        let store = DesktopActivityStore(storage: storage)
        let row = DesktopActivityRow(kind: "foreground", method: "nsworkspace", app: "Earlier")
        try store.observe([row], at: 1_800_000_001_000)
        let failing = DesktopActivityStore(storage: storage, write: { _, _ in throw CocoaError(.fileWriteOutOfSpace) })
        #expect(throws: (any Error).self) { try failing.recover() }
        try DesktopActivityStore(storage: storage).recover()
        let result = try rows(root)
        #expect(result.count == 1 && result[0].app == "Earlier")
    }

    @Test func uploadProofRequiresCurrentMatchingActivityBytes() throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("120000_batch_desktop_activity.jsonl")
        try Data("old".utf8).write(to: file)
        let proof = IngestAcknowledgedFileProof(submitted: file.lastPathComponent, sha256: "old-hash", size: 3)
        #expect(proof.matchesLocalFileForRemoval(file, sha256Calculator: { _ in "old-hash" }))
        try Data("new".utf8).write(to: file)
        #expect(!proof.matchesLocalFileForRemoval(file, sha256Calculator: { _ in "new-hash" }))
        #expect(IngestAcknowledgment.isUploadMediaName(file.lastPathComponent, segment: "120000_1"))
    }

    @MainActor private final class State {
        var eligible = true
        var paused = false
        var locked = false
        var now = Date(timeIntervalSince1970: 1_800_000_001)
    }

    @MainActor private func localCoordinator(_ storage: StorageManager) -> UploadCoordinator {
        UploadCoordinator(
            storageManager: storage, config: AppConfig(), resolver: HomeBaseURLResolver { .held },
            lastContactStore: InMemoryLastSuccessfulJournalContactStore(),
            lastDeliveryStore: InMemoryLastJournalDeliveryStore()
        )
    }

    @Test @MainActor func lockedTickCountsEachFolderLocallyAndWhilePaused() async throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let storage = StorageManager(baseDirectory: root.appendingPathComponent("captures"))
        let state = State()
        var config = AppConfig()
        config.activityContinuesThroughPause = true
        let pairing = TunnelPairingIdentity(instanceID: "fixture", fingerprint: "fixture")
        let fingerprint = tunnelJournalConnectionFingerprint(for: pairing)
        let identity = OSAllocatedUnfairLock(initialState: JournalIdentityRead.absent)
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let coordinator = UploadCoordinator(
            storageManager: storage, config: config,
            resolver: HomeBaseURLResolver { attempts.withLock { $0 += 1 }; return .held },
            lastContactStore: InMemoryLastSuccessfulJournalContactStore(),
            lastDeliveryStore: InMemoryLastJournalDeliveryStore(),
            journalIdentityProvider: { identity.withLock { $0 } }
        )
        let disk = SyncService(storageManager: storage, client: UploadClient(), resolver: HomeBaseURLResolver { .held })
        let source = DesktopActivitySource(
            storage: storage, eligibility: { false }, locked: { true }, now: { state.now },
            onSealed: { coordinator.segmentCompleted(at: $0) }, notificationCenter: NotificationCenter()
        )
        await coordinator.waitForPendingConfiguration()
        source.configure(config)
        state.now.addTimeInterval(600)
        source.sample()
        await coordinator.waitForPendingConfiguration()
        #expect(coordinator.pendingCount == 2)
        #expect(coordinator.waitingPrimaryCounts == [.screen: 2])
        #expect(!coordinator.waitingUnavailable)
        #expect(await disk.scanWaitingSnapshot() == SegmentWaitingSnapshot(total: 2, primaryCounts: [.screen: 2]))
        var pill = JournalPillInputs()
        pill.hasJournal = false
        pill.pending = coordinator.pendingCount
        #expect(deriveJournalPill(pill) == .localWaiting(2))

        identity.withLock { $0 = .identified(fingerprint) }
        coordinator.updatePairedIngestIdentity(pairing)
        await coordinator.waitForPendingConfiguration()
        coordinator.handleProgressEvent(.syncStarted)
        // The app closes the open interval before it applies the pause.
        source.invalidate()
        config.syncPaused = true
        coordinator.updateConfig(config)
        await coordinator.waitForPendingConfiguration()
        #expect(coordinator.pendingCount == 3)
        let context = try #require(JournalUploadContext(pairing: pairing, suppliedFingerprint: fingerprint))
        for _ in 0..<3 {
            coordinator.handleProgressEvent(.offline(error: "offline", healthReason: .urlErrorCode(-1009), requestedPath: ""))
        }
        #expect(coordinator.offlineRetriesForTesting == 3)
        source.sample()
        state.now.addTimeInterval(300)
        source.sample()
        #expect(coordinator.offlineRetriesForTesting == 0)
        coordinator.handleProgressEnvelope(.init(event: .waitingSnapshot(.init()), context: context, epoch: 0))
        await coordinator.waitForPendingConfiguration()
        coordinator.handleProgressEnvelope(.init(event: .syncComplete(context: context, remaining: 0), context: context, epoch: 0))
        await disk.configure(pairingIdentity: pairing, journalFingerprint: fingerprint, syncPaused: true)
        #expect(await disk.scanWaitingSnapshot() == SegmentWaitingSnapshot(total: 4, primaryCounts: [.screen: 4]))
        #expect(coordinator.pendingCount == 4)
        #expect(coordinator.waitingPrimaryCounts == [.screen: 4])
        #expect(!coordinator.waitingUnavailable)
        pill.hasJournal = true
        pill.syncPaused = true
        pill.pending = coordinator.pendingCount
        #expect(deriveJournalPill(pill) == .syncPaused(waiting: 4))
        #expect(attempts.withLock { $0 } == 0)

        config.syncPaused = false
        coordinator.updateConfig(config)
        await coordinator.waitForPendingConfiguration()
        for _ in 0..<500 where coordinator.status != .awaitingTunnel {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(coordinator.status == .awaitingTunnel)
        #expect(attempts.withLock { $0 } == 1)
        coordinator.handleProgressEvent(.offline(error: "offline", healthReason: .urlErrorCode(-1009), requestedPath: ""))
        #expect(coordinator.offlineRetriesForTesting == 1)
        source.invalidate()
        #expect(coordinator.offlineRetriesForTesting == 0)
        for _ in 0..<500 where coordinator.status != .awaitingTunnel {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(attempts.withLock { $0 } == 2)
        #expect(coordinator.status == .awaitingTunnel)
        #expect(coordinator.pendingCount == 5)

        source.sample()
        state.now.addTimeInterval(5)
        coordinator.handleProgressEvent(.syncStarted)
        source.invalidate()
        identity.withLock { $0 = .absent }
        coordinator.updatePairedIngestIdentity(nil)
        let last = try #require(artifacts(root).last)
        coordinator.segmentCompleted(at: last.deletingLastPathComponent())
        await coordinator.waitForPendingConfiguration()
        #expect(!coordinator.waitingUnavailable)
        #expect(coordinator.pendingCount == 6)
        #expect(coordinator.waitingPrimaryCounts == [.screen: 6])
        let day = last.deletingLastPathComponent().deletingLastPathComponent()
        coordinator.segmentCompleted(at: day.appendingPathComponent("235959_300"))
        await coordinator.waitForPendingConfiguration()
        #expect(coordinator.waitingUnavailable)
        #expect(coordinator.pendingCount == 6)
    }

    @Test @MainActor func delayedTickPublishesBeforeSecondWriteFailsAndRecoversOnce() async throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let storage = StorageManager(baseDirectory: root.appendingPathComponent("captures"))
        let coordinator = localCoordinator(storage)
        await coordinator.waitForPendingConfiguration()
        var reports: [URL] = []
        var writes = 0
        let store = DesktopActivityStore(storage: storage, write: { data, url in
            if url.pathExtension == "jsonl" {
                writes += 1
                if writes == 2 {
                    #expect(reports.count == 1)
                    throw CocoaError(.fileWriteOutOfSpace)
                }
            }
            try DesktopActivityStore.durableWrite(data, url)
        }, onSealed: { directory in
            let checkpoint = root.appendingPathComponent("activity-pending/checkpoint.json")
            let saved = try? JSONDecoder().decode(DesktopActivityStore.Checkpoint.self, from: Data(contentsOf: checkpoint))
            #expect(saved?.open.isEmpty == true && saved?.closed.isEmpty == true)
            #expect((try? self.rows(directory).count) == 1)
            reports.append(directory)
            coordinator.segmentCompleted(at: directory)
        })
        let row = DesktopActivityRow(kind: "activity", method: "quartz", state: "idle")
        try store.observe([row], at: 1_800_000_001_000)
        #expect(throws: CocoaError.self) { try store.observe([row], at: 1_800_000_601_000) }
        await coordinator.waitForPendingConfiguration()
        #expect(coordinator.pendingCount == 1)
        try store.recover()
        try store.recover()
        await coordinator.waitForPendingConfiguration()
        #expect(reports.count == 2 && Set(reports).count == 2)
        #expect(coordinator.pendingCount == 2)
        #expect(coordinator.waitingPrimaryCounts == [.screen: 2])
    }

    @Test @MainActor func recoveryAfterClearFailureSharesStartupCount() async throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let storage = StorageManager(baseDirectory: root.appendingPathComponent("captures"))
        var reports = 0
        let interrupted = DesktopActivityStore(storage: storage, write: { data, url in
            if url.pathExtension == "json",
               try JSONDecoder().decode(DesktopActivityStore.Checkpoint.self, from: data).open.isEmpty {
                throw CocoaError(.fileWriteOutOfSpace)
            }
            try DesktopActivityStore.durableWrite(data, url)
        }, onSealed: { _ in reports += 1 })
        try interrupted.observe([DesktopActivityRow(kind: "activity", method: "quartz", state: "idle")], at: 1_800_000_001_000)
        #expect(throws: CocoaError.self) { try interrupted.seal() }
        #expect(reports == 0 && artifacts(root).count == 1)
        let coordinator = localCoordinator(storage)
        let source = DesktopActivitySource(
            storage: storage, eligibility: { false }, locked: { false },
            onSealed: { reports += 1; coordinator.segmentCompleted(at: $0) },
            notificationCenter: NotificationCenter()
        )
        var config = AppConfig()
        config.isActivityEnabled = false
        source.start(config: config)
        source.stop()
        try DesktopActivityStore(storage: storage, onSealed: { _ in reports += 1 }).recover()
        await coordinator.waitForPendingConfiguration()
        #expect(reports == 1)
        #expect(coordinator.pendingCount == 1)
        #expect(coordinator.waitingPrimaryCounts == [.screen: 1])
    }

    @Test @MainActor func sourceOnlyPauseClosesAtBoundaryAndResumeStartsFresh() async throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let state = State()
        let app = DesktopActivityApp(pid: 42, name: "Fixture", bundleID: "example.fixture")
        let source = DesktopActivitySource(storage: StorageManager(baseDirectory: root.appendingPathComponent("captures")),
            eligibility: { state.eligible }, locked: { state.locked }, foreground: { app },
            reader: { _, _, _ in DesktopActivityObservation(rows: [DesktopActivityRow(kind: "foreground", method: "nsworkspace", app: "Fixture")]) },
            now: { state.now })
        var config = AppConfig(); config.isActivityEnabled = true
        source.configure(config)
        await source.sample()?.value
        state.now.addTimeInterval(7); state.eligible = false
        source.invalidate()
        state.now.addTimeInterval(100)
        await source.sample()?.value
        var result = try rows(root)
        #expect(result.count == 1 && result[0].end_ts - result[0].ts == 7_000)
        state.eligible = true
        await source.sample()?.value
        state.now.addTimeInterval(4)
        source.invalidate()
        result = try rows(root)
        #expect(result.count == 2)
        #expect(result[1].ts - result[0].end_ts == 100_000)
        #expect(result[1].end_ts - result[1].ts == 4_000)
    }

    @Test @MainActor func pauseRejectsLateBackgroundResult() async throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let state = State()
        let (started, signal) = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        let app = DesktopActivityApp(pid: 42, name: "Fixture", bundleID: "example.fixture")
        let source = DesktopActivitySource(storage: StorageManager(baseDirectory: root.appendingPathComponent("captures")),
            eligibility: { state.eligible }, locked: { false }, foreground: { app },
            reader: { _, _, _ in
                signal.yield(); release.wait()
                return DesktopActivityObservation(rows: [DesktopActivityRow(kind: "foreground", method: "ax", app: "Fixture", title: "late")])
            })
        var config = AppConfig(); config.isActivityEnabled = true
        source.configure(config)
        let task = source.sample()
        for await _ in started { break }
        state.eligible = false; source.invalidate()
        release.signal()
        await task?.value
        #expect(artifacts(root).isEmpty)
    }

    @Test @MainActor func retryFromFailureRecoversAndNotifiesPublication() async throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let captures = root.appendingPathComponent("captures")
        // Block activity-pending with a regular file so initial checkpoint write fails cleanly.
        let pendingBlocker = root.appendingPathComponent("activity-pending")
        try Data("blocker".utf8).write(to: pendingBlocker)
        let app = DesktopActivityApp(pid: 42, name: "Fixture", bundleID: "example.fixture")
        var sealedCount = 0
        let source = DesktopActivitySource(
            storage: StorageManager(baseDirectory: captures),
            eligibility: { true },
            locked: { false },
            foreground: { app },
            reader: { _, _, _ in DesktopActivityObservation(rows: [DesktopActivityRow(kind: "foreground", method: "nsworkspace", app: "Fixture")]) },
            onSealed: { _ in sealedCount += 1 }
        )
        var config = AppConfig(); config.isActivityEnabled = true
        source.start(config: config)
        await source.sample()?.value
        #expect(source.failed)

        // Remove blocker and trigger explicit retryFromFailure().
        try FileManager.default.removeItem(at: pendingBlocker)
        source.retryFromFailure()
        #expect(!source.failed)
        await source.sample()?.value
        source.invalidate()
        #expect(sealedCount >= 1)
        source.stop()
    }

    @Test @MainActor func activationObserverOnlyRunsWhileEnabledUnchangedTicksSkipObservationAndReaderRunsOffMain() async throws {
        let root = try root(); defer { try? FileManager.default.removeItem(at: root) }
        let center = NotificationCenter()
        let eligibilityState = OSAllocatedUnfairLock(initialState: (calls: 0, eligible: true))
        let readerQueueLabel = OSAllocatedUnfairLock<String?>(initialState: nil)
        let readerCalls = OSAllocatedUnfairLock(initialState: 0)
        let blockEntered = OSAllocatedUnfairLock(initialState: false)
        let blockRelease = DispatchSemaphore(value: 0)
        let shouldBlockNextRead = OSAllocatedUnfairLock(initialState: false)
        let app = DesktopActivityApp(pid: 42, name: "Fixture", bundleID: "example.fixture")

        let source = DesktopActivitySource(
            storage: StorageManager(baseDirectory: root.appendingPathComponent("captures")),
            eligibility: {
                eligibilityState.withLock { state in
                    state.calls += 1
                    return state.eligible
                }
            },
            locked: { false },
            foreground: { app },
            reader: { _, _, _, _ in
                let label = String(cString: __dispatch_queue_get_label(nil))
                readerQueueLabel.withLock { $0 = label }
                readerCalls.withLock { $0 += 1 }
                if shouldBlockNextRead.withLock({ val -> Bool in
                    defer { val = false }
                    return val
                }) {
                    blockEntered.withLock { $0 = true }
                    _ = blockRelease.wait(timeout: .now() + 5)
                }
                return DesktopActivityObservation(
                    rows: [DesktopActivityRow(kind: "foreground", method: "nsworkspace", app: "Fixture")],
                    titleUnavailable: false,
                    urlUnavailable: false
                )
            },
            notificationCenter: center
        )
        defer { source.stop() }

        // 1. Disabled: posting activation notification performs 0 eligibility calls.
        var config = AppConfig(); config.isActivityEnabled = false
        source.start(config: config)
        let callsAfterStart = eligibilityState.withLock { $0.calls }
        center.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        await Task.yield()
        try await Task.sleep(for: .milliseconds(25))
        #expect(eligibilityState.withLock { $0.calls } == callsAfterStart)

        // 2. Enabled: posting activation notification triggers invalidate + sample and runs reader on readerQueue.
        config.isActivityEnabled = true
        source.configure(config)
        await source.sample()?.value
        #expect(readerQueueLabel.withLock { $0 } == "app.solstone.observer.desktop-activity-reader")

        let callsBeforePost = eligibilityState.withLock { $0.calls }
        center.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        for _ in 0..<40 {
            if eligibilityState.withLock({ $0.calls }) > callsBeforePost { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(eligibilityState.withLock { $0.calls } > callsBeforePost)

        // 2b. Mid-flight blocking reader cancelled by invalidate() releases worker cleanly so the next sample() runs.
        shouldBlockNextRead.withLock { $0 = true }
        let blockedTask = source.sample()
        for _ in 0..<200 {
            if blockEntered.withLock({ $0 }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(blockEntered.withLock { $0 } == true)
        source.invalidate()
        blockRelease.signal()
        await blockedTask?.value
        let callsAfterCancel = readerCalls.withLock { $0 }
        await source.sample()?.value
        #expect(readerCalls.withLock { $0 } == callsAfterCancel + 1)

        // 3. Repeated unchanged sample() and invalidate() emit 0 @Observable invalidations on paused/titleUnavailable/urlUnavailable.
        await source.sample()?.value
        let invalidations = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking {
            _ = source.paused
            _ = source.titleUnavailable
            _ = source.urlUnavailable
        } onChange: {
            invalidations.withLock { $0 += 1 }
        }
        await source.sample()?.value
        source.invalidate()
        #expect(invalidations.withLock { $0 } == 0)

        // Positive twin: real eligibility transition invalidates paused.
        eligibilityState.withLock { $0.eligible = false }
        source.invalidate()
        #expect(invalidations.withLock { $0 } == 1)

        // 4. Disabling again unregisters observer so subsequent posts perform 0 work.
        config.isActivityEnabled = false
        source.configure(config)
        let callsAfterDisable = eligibilityState.withLock { $0.calls }
        center.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        await Task.yield()
        try await Task.sleep(for: .milliseconds(25))
        #expect(eligibilityState.withLock { $0.calls } == callsAfterDisable)
    }
}
