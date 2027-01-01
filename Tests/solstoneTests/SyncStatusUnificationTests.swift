// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CoreMedia
import CryptoKit
import Foundation
import MacTestSupport
import os
import SolstoneCore
import SolstonePhotosCore
import Testing
@testable import solstone

@Suite("Sync status unification", .serialized)
struct SyncStatusUnificationTests {
    private let store = ObserverURLProtocolStore()

    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("solstone-sync-unify-\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeSegmentDir(
        root: URL,
        day: String = "20261213",
        segment: String,
        files: [String: Data]
    ) throws -> URL {
        let dir = root
            .appendingPathComponent(day, isDirectory: true)
            .appendingPathComponent(segment, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, data) in files {
            try data.write(to: dir.appendingPathComponent(name))
        }
        return dir
    }

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - TransferActivityTracker & DesktopSyncLingerPresenter

    @Test func transferActivityTrackerRollingWindowAndDecayDates() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let tracker = TransferActivityTracker(windowSeconds: 15.0, now: { t0 })
        #expect(!tracker.isActivelyTransferring(at: t0))
        #expect(tracker.nextDecayDate(at: t0) == nil)

        // Zero and negative bytes are ignored.
        tracker.recordTransferredBytes(0, at: t0)
        tracker.recordTransferredBytes(-50, at: t0)
        #expect(!tracker.isActivelyTransferring(at: t0))

        // Staggered samples at t=0 and t=10 stay active until newest + 15s (t=25).
        tracker.recordTransferredBytes(1_500, at: t0)
        tracker.recordTransferredBytes(3_000, at: t0.addingTimeInterval(10))
        #expect(tracker.isActivelyTransferring(at: t0.addingTimeInterval(16)))
        #expect(tracker.nextDecayDate(at: t0.addingTimeInterval(16)) == t0.addingTimeInterval(25))
        #expect(tracker.recentBytesPerSecond(at: t0.addingTimeInterval(16)) == 3_000.0 / 15.0)

        // Past t=25.001 the rolling window is completely idle.
        #expect(!tracker.isActivelyTransferring(at: t0.addingTimeInterval(25.001)))
        #expect(tracker.nextDecayDate(at: t0.addingTimeInterval(25.001)) == nil)
        #expect(tracker.recentBytesPerSecond(at: t0.addingTimeInterval(25.001)) == 0)
    }

    @Test func transferActivityTrackerWithTransferUnwindsOnThrowAndCancel() async {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let tracker = TransferActivityTracker(windowSeconds: 15.0, now: { t0 })
        let changes = OSAllocatedUnfairLock(initialState: 0)
        tracker.setOnChange {
            changes.withLock { $0 += 1 }
        }

        // Normal completion
        let ok: Int = await tracker.withTransfer {
            #expect(tracker.inFlightCount == 1)
            #expect(tracker.isActivelyTransferring(at: t0))
            return 7
        }
        #expect(ok == 7)
        #expect(tracker.inFlightCount == 0)
        #expect(!tracker.isActivelyTransferring(at: t0))

        // Thrown error unwinds cleanly
        struct Boom: Error {}
        do {
            try await tracker.withTransfer {
                #expect(tracker.inFlightCount == 1)
                throw Boom()
            }
            Issue.record("expected throw")
        } catch is Boom {
        } catch {
            Issue.record("unexpected error: \(error)")
        }
        #expect(tracker.inFlightCount == 0)

        // Cancelled task unwinds cleanly
        let task = Task {
            try await tracker.withTransfer {
                try await Task.sleep(for: .seconds(5))
            }
        }
        try? await Task.sleep(for: .milliseconds(25))
        task.cancel()
        _ = await task.result
        #expect(tracker.inFlightCount == 0)
        #expect(changes.withLock { $0 } >= 4)
    }

    @Test func desktopSyncLingerArmsOnlyOnActiveDrainAndClearsOnOfflineOrCalmDrop() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        var linger = DesktopSyncLingerPresenter()

        // Calm waiting dropping to 0 never arms linger.
        let r1 = linger.update(connected: true, pending: 2, activelyTransferring: false, at: t0)
        #expect(!r1)
        let r2 = linger.update(connected: true, pending: 0, activelyTransferring: false, at: t0.addingTimeInterval(1))
        #expect(!r2)
        #expect(linger.nextChange(after: t0.addingTimeInterval(1)) == nil)

        // Active transfer draining 1 -> 0 arms 1.5s linger, expires cleanly at t+1.5s.
        let r3 = linger.update(connected: true, pending: 1, activelyTransferring: true, at: t0.addingTimeInterval(5))
        #expect(!r3)
        let r4 = linger.update(connected: true, pending: 0, activelyTransferring: true, at: t0.addingTimeInterval(6))
        #expect(r4)
        #expect(linger.nextChange(after: t0.addingTimeInterval(6)) == t0.addingTimeInterval(7.5))
        let r5 = linger.update(connected: true, pending: 0, activelyTransferring: true, at: t0.addingTimeInterval(7.4))
        #expect(r5)
        let r6 = linger.update(connected: true, pending: 0, activelyTransferring: true, at: t0.addingTimeInterval(7.5))
        #expect(!r6)
        #expect(linger.nextChange(after: t0.addingTimeInterval(7.5)) == nil)

        // Dropping offline during linger cancels immediately.
        let r7 = linger.update(connected: true, pending: 1, activelyTransferring: true, at: t0.addingTimeInterval(10))
        #expect(!r7)
        let r8 = linger.update(connected: true, pending: 0, activelyTransferring: true, at: t0.addingTimeInterval(11))
        #expect(r8)
        let r9 = linger.update(connected: false, pending: 0, activelyTransferring: true, at: t0.addingTimeInterval(11.2))
        #expect(!r9)
    }

    @Test func syncingPresenterLingersOnlyAfterUploadingNotSyncingOrRetrying() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var scanOnly = SyncingPresenter()
        scanOnly.update(.syncing(checked: 0, total: 2), at: start)
        scanOnly.update(.synced, at: start.addingTimeInterval(0.5))
        #expect(scanOnly.shown == .synced)
        #expect(scanOnly.nextChange(after: start.addingTimeInterval(0.5)) == nil)

        var retryOnly = SyncingPresenter()
        retryOnly.update(.retrying(segment: "s1", attempts: 2), at: start)
        retryOnly.update(.synced, at: start.addingTimeInterval(0.5))
        #expect(retryOnly.shown == .synced)

        var uploading = SyncingPresenter()
        uploading.update(.uploading(segment: "s1"), at: start)
        uploading.update(.synced, at: start.addingTimeInterval(0.5))
        #expect(uploading.shown == .uploading(segment: "s1"))
        uploading.update(.synced, at: start.addingTimeInterval(2.0))
        #expect(uploading.shown == .synced)
    }

    @Test func uploadClientTracksBytesOnlyOnSuccessAndNotOnReadOnlyRequests() async throws {
        store.reset()
        let root = try makeTempDir("upload-client-tracker")
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let tracker = TransferActivityTracker(windowSeconds: 15.0, now: { now })
        let client = UploadClient(
            sessionConfiguration: observerURLProtocolConfiguration(store: store),
            transferActivity: tracker
        )
        let baseURL = "http://127.0.0.1:24681"

        // Read-only GET must not touch transfer tracker.
        store.registerRoute(
            path: IngestProtocolV3.segmentsDayPath("20261213"),
            statusCode: 200,
            body: #"{"protocol_version":3,"total":0,"items":[]}"#
        )
        _ = try await client.getSegmentsDay(serverURL: baseURL, day: "20261213")
        #expect(!tracker.isActivelyTransferring(at: now))
        #expect(tracker.recentBytesPerSecond(at: now) == 0)

        // Prepare a real segment payload.
        let payload = Data("hello-audio-bytes".utf8)
        let segDir = try makeSegmentDir(root: root, segment: "120000_300", files: ["120000_300_audio.m4a": payload])
        let audioURL = segDir.appendingPathComponent("120000_300_audio.m4a")
        let bodyURL = root.appendingPathComponent("staged-body.bin")
        let prepared = try client.prepareUpload(
            serverURL: baseURL,
            day: "20261213",
            segment: "120000_300",
            mediaFiles: [audioURL],
            metadata: nil,
            bodyURL: bodyURL
        )

        // Failed 500 upload must leave recorded bytes at 0 and unwind inFlightCount.
        store.registerRoute(path: IngestProtocolV3.uploadPath, statusCode: 500, body: #"{"error":"busy"}"#)
        let failedResult = await client.uploadStaged(prepared: prepared)
        if case .success = failedResult {
            Issue.record("expected 500 failure")
        }
        #expect(tracker.inFlightCount == 0)
        #expect(!tracker.isActivelyTransferring(at: now))

        // Successful 200 upload records bytes into the rolling window.
        store.reset()
        store.registerRoute(
            path: IngestProtocolV3.uploadPath,
            statusCode: 200,
            body: completeUploadResponseJSON(
                status: "ok",
                segment: "120000_300",
                descriptors: [("120000_300_audio.m4a", "120000_300_audio.m4a", UInt64(payload.count), sha256Hex(payload), "written")]
            )
        )
        let okResult = await client.uploadStaged(prepared: prepared)
        guard case .success = okResult else {
            Issue.record("expected 200 success")
            return
        }
        #expect(tracker.inFlightCount == 0)
        #expect(tracker.isActivelyTransferring(at: now))
        #expect(tracker.recentBytesPerSecond(at: now) > 0)
    }

    @Test func takeoutPhotosUploadFilterMatchesOnlyCopyOp() {
        let copy = Data(#"{"action":{"op":"copy","id":"1"}}"#.utf8)
        let list = Data(#"{"action":{"op":"list"}}"#.utf8)
        let probe = Data(#"{"action":{"op":"status"}}"#.utf8)
        let malformed = Data("not json".utf8)
        #expect(UploadClient.isTakeoutUploadBody(copy))
        #expect(!UploadClient.isTakeoutUploadBody(list))
        #expect(!UploadClient.isTakeoutUploadBody(probe))
        #expect(!UploadClient.isTakeoutUploadBody(malformed))
    }

    @Test @MainActor func glowDeliveryTracksPostOnlyAndNotBundleOrConflict() async throws {
        let root = try makeTempDir("glow-tracker")
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let tracker = TransferActivityTracker(windowSeconds: 15.0, now: { now })
        let route = SharedSourceRoute(identity: "sha256:journal-a", port: 9876, incarnation: 1)

        // bundle() is read-only and must not touch tracker.
        var client = GlowDelivery(route: route, current: { true }, transferActivity: tracker)
        client.send = { _, _ in .init(status: 200, body: Data("{}".utf8)) }
        _ = try await client.bundle()
        #expect(!tracker.isActivelyTransferring(at: now))

        // Create a real frozen ready glow directory.
        var draft = GlowDraft(date: Date(timeIntervalSince1970: 25_199), zone: TimeZone(secondsFromGMT: -25200)!)
        let openDir = root.appendingPathComponent(draft.id + ".open")
        try GlowFiles.directory(openDir)
        draft.changeMode(typing: true, at: 2)
        try draft.edit("hello", directory: openDir, at: 2)
        try GlowDraft.recover(openDir)
        let ready = root.appendingPathComponent(draft.id + ".ready")

        // HTTP 409 conflict must record 0 bytes.
        client.send = { _, _ in .init(status: 409, body: Data(#"{"reason_code":"glow_conflict"}"#.utf8)) }
        do {
            try await client.deliver(ready)
            Issue.record("expected conflict")
        } catch GlowError.conflict {}
        #expect(tracker.inFlightCount == 0)
        #expect(!tracker.isActivelyTransferring(at: now))

        // Successful 200/201 delivery records transferred bytes (use a fresh ready glow since conflict marked the first).
        var draft2 = GlowDraft(date: Date(timeIntervalSince1970: 25_250), zone: TimeZone(secondsFromGMT: -25200)!)
        let openDir2 = root.appendingPathComponent(draft2.id + ".open")
        try GlowFiles.directory(openDir2)
        draft2.changeMode(typing: true, at: 2)
        try draft2.edit("world", directory: openDir2, at: 2)
        try GlowDraft.recover(openDir2)
        let ready2 = root.appendingPathComponent(draft2.id + ".ready")
        client.send = { request, _ in
            let body = try #require(request.httpBody)
            let obj = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
            let id = try #require(obj["id"] as? String)
            var ack: [String: Any] = ["id": id, "sha256": GlowFiles.digest(body)]
            if let idx = obj["index"] { ack["index"] = idx }
            return .init(status: 200, body: try JSONSerialization.data(withJSONObject: ack))
        }
        try await client.deliver(ready2)
        #expect(tracker.inFlightCount == 0)
        #expect(tracker.isActivelyTransferring(at: now))
        #expect(tracker.recentBytesPerSecond(at: now) > 0)
    }

    // MARK: - Primary Origin & Segment Waiting Counts

    @Test @MainActor func liveRotationAndFinishDoNotMaskInterruptedNeighbors() async throws {
        let root = try makeTempDir("live")
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = StorageManager(baseDirectory: root)
        let service = SyncService(storageManager: storage, resolver: HomeBaseURLResolver { .held })
        let day = "2026-12-29"
        let first = try await makeIncompleteSegment(root: root, date: day, audio: .none)
        var writer: SegmentWriter? = SegmentWriter(outputDirectory: first.dir, timePrefix: "120000")
        #expect(await service.scanWaitingSnapshot() == SegmentWaitingSnapshot())
        let next = try await makeIncompleteSegment(root: root, date: day, time: "120500", audio: .none)
        let rotating = SegmentWriter(outputDirectory: next.dir, timePrefix: "120500")
        defer { withExtendedLifetime(rotating) {} }
        var finishing = await writer?.finishCapture()
        writer = nil
        try #require(finishing != nil)
        #expect(await service.scanWaitingSnapshot() == SegmentWaitingSnapshot())

        // Lose ownership as on quit. The next live writer is still present.
        finishing = nil
        let restarted = SyncService(storageManager: storage, resolver: HomeBaseURLResolver { .held })
        let waiting = await restarted.scanWaitingSnapshot()
        #expect(waiting.hasInterruptedRecording)
        #expect(waiting.total == 0 && waiting.primaryCounts.isEmpty)
        #expect(IncompleteSegmentRecovery.shouldSkipAsTooRecent(creationDate: nil, now: Date(), minimumAge: 360))
    }

    @Test func rawFailureAndUnreadableRecordingButNotBookkeepingOrSealedFailure() async throws {
        let root = try makeTempDir("failed")
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let service = SyncService(storageManager: StorageManager(baseDirectory: root), resolver: HomeBaseURLResolver { .held })
        let empty = try makeSegmentDir(root: root, segment: "120000.incomplete", files: [:])
        _ = try makeSegmentDir(root: root, segment: "120500.failed", files: [
            StorageManager.captureZoneFileName: Data(), IntakeIntervalLog.fileName: Data(),
            "120500_meta.json": Data(), ".DS_Store": Data(), "120500_ingest_ack.json": Data(),
        ])
        _ = try makeSegmentDir(root: root, segment: "120000_300.2.failed", files: ["leftover.mp4": Data()])
        #expect(await service.scanWaitingSnapshot() == SegmentWaitingSnapshot())
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: empty.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: empty.path) }
        #expect(throws: (any Error).self) { try fm.contentsOfDirectory(atPath: empty.path) }
        #expect(await service.scanWaitingSnapshot().hasInterruptedRecording)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: empty.path)
        let raw = try makeSegmentDir(root: root, segment: "120500.incomplete", files: ["120500_screen.mp4": Data([1])])
        try fm.setAttributes([.creationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: raw.path)
        let queue = RemixQueue(durationLoader: { _ in throw CocoaError(.fileReadCorruptFile) })
        let recovery = IncompleteSegmentRecovery(capturesDirectory: root, finalizer: queue)
        #expect(await recovery.recoverAll() == 1)
        await queue.waitForCompletion()
        let failed = raw.deletingLastPathComponent().appendingPathComponent("120500.2.failed")
        try #require(fm.fileExists(atPath: failed.path))
        let waiting = await service.scanWaitingSnapshot()
        #expect(waiting.hasInterruptedRecording && waiting.total == 0)
        try fm.removeItem(at: failed)
        #expect(await service.scanWaitingSnapshot() == SegmentWaitingSnapshot())
    }

    @Test(.timeLimit(.minutes(1))) func restartThroughRecoveryAndDelivery() async throws {
        let root = try makeTempDir("restart")
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let raw = try await makeIncompleteSegment(root: root, date: "2026-12-29", audio: .none)
        let gate = OneShotContinuationGate()
        defer { gate.release() }
        let queue = RemixQueue(durationProbeTimeoutSeconds: 30, durationLoader: { _ in
            await gate.wait()
            return CMTime(seconds: 1, preferredTimescale: 600)
        })
        let recovery = IncompleteSegmentRecovery(capturesDirectory: root, finalizer: queue)
        let service = SyncService(storageManager: StorageManager(baseDirectory: root),
                                  client: UploadClient(sessionConfiguration: observerURLProtocolConfiguration(store: store)),
                                  resolver: HomeBaseURLResolver { .url("http://127.0.0.1:24682") })
        let pairing = TunnelPairingIdentity(instanceID: "instance", fingerprint: "fingerprint")
        await service.configure(pairingIdentity: pairing, journalFingerprint: tunnelJournalConnectionFingerprint(for: pairing),
                                syncPaused: false, preserveSyncedSegments: false)
        for day in ["20261229", IngestDayKey.string(from: Date())] {
            store.registerRoute(path: IngestProtocolV3.segmentsDayPath(day), statusCode: 200,
                                body: #"{"protocol_version":3,"total":0,"items":[]}"#)
        }
        #expect(await recovery.recoverAll() == 0)
        #expect(await service.scanWaitingSnapshot().hasInterruptedRecording)
        try fm.setAttributes([.creationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: raw.dir.path)
        try #require(await recovery.recoverAll() == 1)
        #expect(await queue.inFlightPaths().contains(raw.dir.standardizedFileURL.path))
        #expect(await service.scanWaitingSnapshot().hasInterruptedRecording)
        await service.sync()

        // An unrelated upload drains while recovery is still in the same queue.
        func accept(_ media: URL) throws {
            let bytes = try Data(contentsOf: media)
            let segment = media.deletingLastPathComponent().lastPathComponent
            let name = media.lastPathComponent
            store.registerBodyRoute(path: IngestProtocolV3.uploadPath, bodyContains: segment, statusCode: 200,
                                    body: completeUploadResponseJSON(status: "ok", segment: segment, descriptors: [
                                        (name, name, UInt64(bytes.count), sha256Hex(bytes), "written")
                                    ]))
        }
        let other = try makeSegmentDir(root: root, day: "2026-12-29", segment: "110000_300", files: ["110000_300_audio.m4a": Data([1])])
        try accept(other.appendingPathComponent("110000_300_audio.m4a"))
        await service.sync()
        #expect(!fm.fileExists(atPath: other.path))
        gate.release()
        await queue.waitForCompletion()
        let sealed = await service.scanWaitingSnapshot()
        #expect(sealed == SegmentWaitingSnapshot(total: 1, primaryCounts: [.screen: 1]))
        let folder = raw.dir.deletingLastPathComponent().appendingPathComponent("120000_1")
        let files = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        try accept(#require(files.first { $0.pathExtension == "mp4" }))
        await service.sync()
        #expect(!fm.fileExists(atPath: folder.path))
        #expect(await service.scanWaitingSnapshot() == SegmentWaitingSnapshot())

        // Partial discovery can still drain a readable day before reporting offline.
        let unreadable = root.appendingPathComponent("2026-12-28")
        try fm.createDirectory(at: unreadable, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: unreadable.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: unreadable.path) }
        _ = try makeSegmentDir(root: root, day: "2026-12-29", segment: "110000_300", files: ["110000_300_audio.m4a": Data([1])])
        await service.sync()
        #expect(!fm.fileExists(atPath: other.path))
        #expect(await service.scanWaitingSnapshot().unavailable)

        var completed = 0
        var updates: [SegmentWaitingSnapshot] = []
        for await envelope in await service.progressEnvelopeStream {
            switch envelope.event {
            case .waitingSnapshot(let snapshot):
                #expect(snapshot.hasInterruptedRecording == (completed != 2))
                updates.append(snapshot)
            case .syncComplete:
                #expect(updates.first?.total == (completed == 0 ? 0 : 1))
                #expect(updates.last?.total == 0)
                updates.removeAll()
                completed += 1
            case .offline:
                #expect(completed == 3)
                #expect(updates.first?.total == 1)
                #expect(updates.last?.total == 0)
                return
            case .awaitingTunnel:
                Issue.record("Unexpected failure during fixture delivery")
                return
            default: break
            }
            if completed > 3 { break }
        }
        Issue.record("Missing partial discovery failure")
    }

    @Test func segmentPrimarySourcePrecedence() {
        let urls: ([String]) -> [URL] = { $0.map { URL(fileURLWithPath: "/tmp/\($0)") } }
        #expect(SegmentPrimarySource.primary(forMediaURLs: urls(["120000_300_screen.mp4", "120000_300_audio.m4a", "120000_300_desktop_activity.jsonl"])) == .screen)
        #expect(SegmentPrimarySource.primary(forMediaURLs: urls(["120000_300_audio.m4a", "120000_300_desktop_activity.jsonl"])) == .audio)
        #expect(SegmentPrimarySource.primary(forMediaURLs: urls(["120000_300_desktop_activity.jsonl"])) == .screen)
        #expect(SegmentPrimarySource.primary(forMediaURLs: urls(["120000_300_protected_video.jsonl"])) == .screen)
        #expect(SegmentPrimarySource.primary(forMediaURLs: urls(["120000_300_meta.json"])) == nil)
        #expect(SegmentPrimarySource.primary(forMediaURLs: []) == nil)
    }

    @Test func syncServiceColdStartScanAndRefusalRetryableBlockedFiltering() async throws {
        store.reset()
        let root = try makeTempDir("sync-service-waiting")
        defer { try? FileManager.default.removeItem(at: root) }

        let day = "20261213"
        let dayFolder = "2026-12-13"
        let pairing = TunnelPairingIdentity(instanceID: "instance", fingerprint: "fingerprint")
        let fp = tunnelJournalConnectionFingerprint(for: pairing)
        let screenAudioData = Data("screen-bytes".utf8)
        let audioData = Data("audio-bytes".utf8)
        let activityData = Data("{}\n".utf8)
        let retryData = Data("retry-bytes".utf8)
        let refusedData = Data("refused-bytes".utf8)
        let ackData = Data("already-acked".utf8)

        _ = try makeSegmentDir(root: root, day: dayFolder, segment: "100000_300", files: [
            "100000_300_screen.mp4": screenAudioData,
            "100000_300_audio.m4a": audioData,
            "100000_300_desktop_activity.jsonl": activityData,
        ])
        _ = try makeSegmentDir(root: root, day: dayFolder, segment: "100500_300", files: [
            "100500_300_audio.m4a": audioData,
            "100500_300_desktop_activity.jsonl": activityData,
        ])
        _ = try makeSegmentDir(root: root, day: dayFolder, segment: "101000_300", files: [
            "101000_300_protected_video.jsonl": activityData,
        ])
        // Preserved .failed directory must be excluded from cold-start scan.
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(dayFolder).appendingPathComponent("095500_300.failed"),
            withIntermediateDirectories: true
        )

        let client = UploadClient(sessionConfiguration: observerURLProtocolConfiguration(store: store))
        let storage = StorageManager(baseDirectory: root)
        let service = SyncService(
            storageManager: storage,
            client: client,
            resolver: HomeBaseURLResolver { .url("http://127.0.0.1:24682") },
            retryDelays: Array(repeating: 0, count: 10)
        )

        // Cold-start scan counts 3 sealed segments: 2 screen (screen+audio, protected_video) + 1 audio.
        let initial = await service.scanWaitingSnapshot()
        #expect(initial.total == 3)
        #expect(initial.primaryCounts == [.screen: 2, .audio: 1])
        #expect(initial.primaryCounts.values.reduce(0, +) == initial.total)

        // Add already-acknowledged, locally blocked (oversized), deterministically refused, and retryable segments.
        let ackDir = try makeSegmentDir(root: root, day: dayFolder, segment: "101500_300", files: [
            "101500_300_audio.m4a": ackData,
        ])
        let ackRecord = IngestAcknowledgment(
            journalFingerprint: fp.value,
            day: day,
            submittedSegment: "101500_300",
            storedSegmentKey: "101500_300",
            status: .ok,
            payload: IngestAcknowledgmentPayload(
                files: [
                    IngestAcknowledgedFileProof(submitted: "101500_300_audio.m4a", sha256: sha256Hex(ackData), size: UInt64(ackData.count)),
                ],
                meta: [:]
            ),
            removedMedia: []
        )
        try IngestAcknowledgmentStore.write(
            ackRecord,
            to: IngestAcknowledgmentStore.acknowledgmentURL(segmentDirectory: ackDir, segment: "101500_300")
        )

        let blockedDir = try makeSegmentDir(root: root, day: dayFolder, segment: "102000_300", files: [
            "102000_300_audio.m4a": Data("x".utf8),
        ])
        let handle = try FileHandle(forWritingTo: blockedDir.appendingPathComponent("102000_300_audio.m4a"))
        try handle.truncate(atOffset: UInt64(IngestProtocolV3.maxPartBytes) + 1)
        try handle.close()

        _ = try makeSegmentDir(root: root, day: dayFolder, segment: "102500_300", files: [
            "102500_300_audio.m4a": refusedData,
        ])
        _ = try makeSegmentDir(root: root, day: dayFolder, segment: "103000_300", files: [
            "103000_300_audio.m4a": retryData,
        ])

        store.registerRoute(
            path: IngestProtocolV3.segmentsDayPath(day),
            statusCode: 200,
            body: #"{"protocol_version":3,"total":0,"items":[]}"#
        )
        store.registerRoute(
            path: IngestProtocolV3.segmentsDayPath(IngestDayKey.string(from: Date())),
            statusCode: 200,
            body: #"{"protocol_version":3,"total":0,"items":[]}"#
        )

        // Route upload responses by segment content:
        store.registerBodyRoute(
            path: IngestProtocolV3.uploadPath,
            bodyContains: "102500_300",
            statusCode: 400,
            body: #"{"status":"refused","reason_code":"invalid_payload"}"#
        )
        store.registerBodyRoute(
            path: IngestProtocolV3.uploadPath,
            bodyContains: "103000_300",
            statusCode: 409,
            body: #"{"status":"retryable","reason_code":"busy"}"#
        )
        store.registerBodyRoute(
            path: IngestProtocolV3.uploadPath,
            bodyContains: "100000_300",
            statusCode: 200,
            body: completeUploadResponseJSON(
                status: "ok",
                segment: "100000_300",
                descriptors: [
                    ("100000_300_screen.mp4", "100000_300_screen.mp4", UInt64(screenAudioData.count), sha256Hex(screenAudioData), "written"),
                    ("100000_300_audio.m4a", "100000_300_audio.m4a", UInt64(audioData.count), sha256Hex(audioData), "written"),
                    ("100000_300_desktop_activity.jsonl", "100000_300_desktop_activity.jsonl", UInt64(activityData.count), sha256Hex(activityData), "written"),
                ]
            )
        )
        store.registerBodyRoute(
            path: IngestProtocolV3.uploadPath,
            bodyContains: "100500_300",
            statusCode: 200,
            body: completeUploadResponseJSON(
                status: "ok",
                segment: "100500_300",
                descriptors: [
                    ("100500_300_audio.m4a", "100500_300_audio.m4a", UInt64(audioData.count), sha256Hex(audioData), "written"),
                    ("100500_300_desktop_activity.jsonl", "100500_300_desktop_activity.jsonl", UInt64(activityData.count), sha256Hex(activityData), "written"),
                ]
            )
        )
        store.registerBodyRoute(
            path: IngestProtocolV3.uploadPath,
            bodyContains: "101000_300",
            statusCode: 200,
            body: completeUploadResponseJSON(
                status: "ok",
                segment: "101000_300",
                descriptors: [
                    ("101000_300_protected_video.jsonl", "101000_300_protected_video.jsonl", UInt64(activityData.count), sha256Hex(activityData), "written"),
                ]
            )
        )

        await service.configure(pairingIdentity: pairing, journalFingerprint: fp, syncPaused: false, preserveSyncedSegments: false)

        let events = OSAllocatedUnfairLock(initialState: [SyncService.ProgressEvent]())
        let listen = Task {
            for await envelope in await service.progressEnvelopeStream {
                events.withLock { $0.append(envelope.event) }
            }
        }
        defer { listen.cancel() }

        await service.sync()
        for _ in 0..<200 {
            if events.withLock({ $0.contains { if case .syncComplete = $0 { return true }; return false } }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        let captured = events.withLock { $0 }
        // Only the single retryable segment (103000_300, audio) remains counted!
        // Acknowledged (101500_300), blocked (102000_300), and deterministically refused (102500_300) are excluded.
        let lastSnapshot = captured.compactMap { event -> SegmentWaitingSnapshot? in
            if case .waitingSnapshot(let snap) = event { return snap }
            return nil
        }.last
        #expect(lastSnapshot?.total == 1)
        #expect(lastSnapshot?.primaryCounts == [.audio: 1])

        let lastComplete = captured.compactMap { event -> Int? in
            if case .syncComplete(_, let remaining, _) = event { return remaining }
            return nil
        }.last
        #expect(lastComplete == 1)
    }

    // MARK: - Source-Specific Sealed Waiting Gates

    @Test func screenshotWaitingGatedOnActiveAccessAndJournal() {
        var facts = ScreenshotFacts()
        facts.consented = true
        facts.enabled = true
        facts.confirmed = true
        facts.access = .ok
        facts.waiting = 4
        #expect(presentScreenshots(facts).waiting == 4)

        var off = facts
        off.enabled = false
        #expect(presentScreenshots(off).waiting == 0)

        var unconfirmed = facts
        unconfirmed.confirmed = false
        #expect(presentScreenshots(unconfirmed).waiting == 0)

        var denied = facts
        denied.access = .denied
        #expect(presentScreenshots(denied).waiting == 0)

        var needsJournal = facts
        needsJournal.waitingForJournal = true
        #expect(presentScreenshots(needsJournal).waiting == 0)

        var unreadable = facts
        unreadable.folderUnreadable = true
        #expect(presentScreenshots(unreadable).waiting == 0)
    }

    @Test func obsidianEngineCountsOnlySealedOutboxFiles() async throws {
        let dir = try makeTempDir("obsidian-outbox")
        defer { try? FileManager.default.removeItem(at: dir) }

        let engine = ObsidianEngine(directory: dir)
        await engine.load()
        #expect(await engine.snapshot().sealedOutboxFiles == 0)

        // Write 2 sealed files and 1 hidden temp file inside outbox/20261213-120000_300/
        let winDir = dir
            .appendingPathComponent("outbox", isDirectory: true)
            .appendingPathComponent("20261213-120000_300", isDirectory: true)
        try FileManager.default.createDirectory(at: winDir, withIntermediateDirectories: true)
        try Data("{\"a\":1}\n".utf8).write(to: winDir.appendingPathComponent("batch1.jsonl"))
        try Data("{\"a\":2}\n".utf8).write(to: winDir.appendingPathComponent("batch2.jsonl"))
        try Data("tmp".utf8).write(to: winDir.appendingPathComponent(".staging.tmp"))

        #expect(await engine.snapshot().sealedOutboxFiles == 2)
    }

    @Test func macPhotosWaitingGatedOnActiveStateAndCapability() {
        var enabledDoc = PhotosLibraryDocument()
        enabledDoc.enabled = true

        let active = MacPhotosSnapshot.resolve(
            paired: true,
            access: .full,
            capability: .listed,
            availability: .available,
            document: enabledDoc,
            isScanning: false,
            isSyncingCopies: false,
            scanChecked: 0,
            scanTotal: 0,
            journal: nil,
            lastPromptResult: nil,
            ownerPaused: false,
            outboxWaitingCount: 5
        )
        #expect(active.photosWaiting == 5)
        #expect(!active.holdsUncounted)

        var paused = enabledDoc
        paused.paused = true
        let unstaged = MacPhotosSnapshot.resolve(
            paired: true, access: .full, capability: .listed, availability: .available,
            document: paused, isScanning: false, isSyncingCopies: false, scanChecked: 0,
            scanTotal: 0, journal: nil, lastPromptResult: nil, ownerPaused: false,
            outboxWaitingCount: 0, libraryHoldsMore: true
        )
        #expect(unstaged.photosWaiting == 0)
        #expect(unstaged.holdsUncounted)

        // Global owner pause still preserves sealed queued waiting items.
        let globalPaused = MacPhotosSnapshot.resolve(
            paired: true,
            access: .full,
            capability: .listed,
            availability: .available,
            document: enabledDoc,
            isScanning: false,
            isSyncingCopies: false,
            scanChecked: 0,
            scanTotal: 0,
            journal: nil,
            lastPromptResult: nil,
            ownerPaused: true,
            outboxWaitingCount: 5
        )
        #expect(globalPaused.photosWaiting == 5)

        // Inactive / old journal / turned off / revoked access / unavailable drive all yield 0.
        var disabledDoc = enabledDoc
        disabledDoc.enabled = false
        let disabled = MacPhotosSnapshot.resolve(
            paired: true, access: .full, capability: .listed, availability: .available,
            document: disabledDoc, isScanning: false, isSyncingCopies: false,
            scanChecked: 0, scanTotal: 0, journal: nil, lastPromptResult: nil,
            ownerPaused: false, outboxWaitingCount: 5
        )
        #expect(disabled.photosWaiting == 0)
        #expect(!disabled.holdsUncounted)

        let oldJournal = MacPhotosSnapshot.resolve(
            paired: true, access: .full, capability: .notListed, availability: .available,
            document: enabledDoc, isScanning: false, isSyncingCopies: false,
            scanChecked: 0, scanTotal: 0, journal: nil, lastPromptResult: nil,
            ownerPaused: false, outboxWaitingCount: 5
        )
        #expect(oldJournal.photosWaiting == 0)
        #expect(oldJournal.holdsUncounted)

        let noAccess = MacPhotosSnapshot.resolve(
            paired: true, access: .denied, capability: .listed, availability: .available,
            document: enabledDoc, isScanning: false, isSyncingCopies: false,
            scanChecked: 0, scanTotal: 0, journal: nil, lastPromptResult: nil,
            ownerPaused: false, outboxWaitingCount: 5
        )
        #expect(noAccess.photosWaiting == 0)
        #expect(noAccess.holdsUncounted)

        let unplugged = MacPhotosSnapshot.resolve(
            paired: true, access: .full, capability: .listed, availability: .unavailable(code: 1),
            document: enabledDoc, isScanning: false, isSyncingCopies: false,
            scanChecked: 0, scanTotal: 0, journal: nil, lastPromptResult: nil,
            ownerPaused: false, outboxWaitingCount: 5
        )
        #expect(unplugged.photosWaiting == 0)
        #expect(unplugged.holdsUncounted)
    }

    @Test func takeoutPhotosWaitingGating() {
        let transferring = TakeoutPhotosModel.decode(Data("""
        {
          "service_available": true,
          "availability": "ready",
          "phase": {
            "kind": "transferring",
            "run_id": "r1",
            "import_id": "imp1",
            "has_tgz": false,
            "chosen_total": 10,
            "receipts": {"written": 3, "already_held": 1, "refused": 0, "failed": 0},
            "pending_to_deliver": 6,
            "skipped_unsupported_format": 0,
            "skipped_unreadable": 0,
            "can_cancel": true
          }
        }
        """.utf8))
        #expect(transferring.waitingCount == 6)

        let unavailable = TakeoutPhotosModel.decode(Data("""
        {
          "service_available": false,
          "availability": "ready",
          "phase": {
            "kind": "transferring",
            "run_id": "r1",
            "import_id": "imp1",
            "has_tgz": false,
            "chosen_total": 10,
            "receipts": {"written": 3, "already_held": 1, "refused": 0, "failed": 0},
            "pending_to_deliver": 6,
            "skipped_unsupported_format": 0,
            "skipped_unreadable": 0,
            "can_cancel": true
          }
        }
        """.utf8))
        #expect(unavailable.waitingCount == 0)

        let scanning = TakeoutPhotosModel.decode(Data("""
        {
          "service_available": true,
          "availability": "ready",
          "phase": {
            "kind": "scanning",
            "stage": "reading",
            "input_kind": "zip",
            "has_tgz": false,
            "parts_done": 1,
            "parts_total": 3,
            "items_checked": 10,
            "photos_found": 5,
            "unsupported_format_skipped": 0,
            "unreadable_skipped": 0,
            "can_cancel": true
          }
        }
        """.utf8))
        #expect(scanning.waitingCount == 0)

        let autoResumingTransfer = TakeoutPhotosModel.decode(Data("""
        {
          "service_available": true,
          "availability": "ready",
          "phase": {
            "kind": "interrupted",
            "run_id": "r1",
            "import_id": "imp1",
            "input_kind": "zip",
            "stage_before_interrupt": "transferring",
            "reason": "journal_offline",
            "chosen_total": 10,
            "receipts": {"written": 4, "already_held": 0, "refused": 0, "failed": 0},
            "remaining_count": 6,
            "auto_resumes_when_online": true,
            "can_resume_in_place": true,
            "can_relocate": false
          }
        }
        """.utf8))
        #expect(autoResumingTransfer.waitingCount == 6)

        let interruptedScanning = TakeoutPhotosModel.decode(Data("""
        {
          "service_available": true,
          "availability": "ready",
          "phase": {
            "kind": "interrupted",
            "run_id": "r1",
            "import_id": "imp1",
            "input_kind": "zip",
            "stage_before_interrupt": "scanning",
            "reason": "journal_offline",
            "receipts": {"written": 0, "already_held": 0, "refused": 0, "failed": 0},
            "remaining_count": 6,
            "auto_resumes_when_online": true,
            "can_resume_in_place": true,
            "can_relocate": false
          }
        }
        """.utf8))
        #expect(interruptedScanning.waitingCount == 0)

        let manualResumeTransfer = TakeoutPhotosModel.decode(Data("""
        {
          "service_available": true,
          "availability": "ready",
          "phase": {
            "kind": "interrupted",
            "run_id": "r1",
            "import_id": "imp1",
            "input_kind": "zip",
            "stage_before_interrupt": "transferring",
            "reason": "journal_offline",
            "chosen_total": 10,
            "receipts": {"written": 4, "already_held": 0, "refused": 0, "failed": 0},
            "remaining_count": 6,
            "auto_resumes_when_online": false,
            "can_resume_in_place": true,
            "can_relocate": false
          }
        }
        """.utf8))
        #expect(manualResumeTransfer.waitingCount == 0)
    }

    // MARK: - Status Pane Presentation & Fault Silencing

    @Test func statusLeadPresentationInvariants() {
        let syncing = DesktopStatusLeadPresentation.resolve(.syncing(3))
        #expect(syncing.showsCount)
        #expect(syncing.count == 3)
        #expect(!syncing.showsWaitingCaption)
        #expect(!syncing.showsConnectedLine)
        #expect(syncing.pulses)

        let linger = DesktopStatusLeadPresentation.resolve(.syncing(0))
        #expect(!linger.showsCount)
        #expect(!linger.showsWaitingCaption)
        #expect(linger.pulses)

        let waiting = DesktopStatusLeadPresentation.resolve(.waiting(4))
        #expect(waiting.showsCount)
        #expect(waiting.count == 4)
        #expect(waiting.showsWaitingCaption)
        #expect(waiting.showsConnectedLine)
        #expect(!waiting.pulses)

        let connected = DesktopStatusLeadPresentation.resolve(.connected)
        #expect(!connected.showsCount)
        #expect(!connected.showsWaitingCaption)
        #expect(!connected.pulses)
    }

    @Test func statusWaitingPresentationDeduplicatesImportAndKeepsLocalSources() {
        // Waiting-only import renders once inside "what is waiting" and not as an actionable import row.
        let waitingOnly = DesktopStatusWaitingPresentation.resolve(
            hasJournal: true,
            waitingSources: [.screen, .import, .glow],
            readyToReviewCount: 0,
            importHasFault: false
        )
        #expect(waitingOnly.visibleWaitingSources == [.screen, .import, .glow])
        #expect(!waitingOnly.showsActionableImportRow)

        // Ready-to-review or fault promotes import to AXID.Deck.importStatusRow without duplicating in "what is waiting".
        let withReview = DesktopStatusWaitingPresentation.resolve(
            hasJournal: true,
            waitingSources: [.screen, .import, .glow],
            readyToReviewCount: 2,
            importHasFault: false
        )
        #expect(withReview.visibleWaitingSources == [.screen, .glow])
        #expect(withReview.showsActionableImportRow)

        let withFault = DesktopStatusWaitingPresentation.resolve(
            hasJournal: true,
            waitingSources: [.import],
            readyToReviewCount: 0,
            importHasFault: true
        )
        #expect(withFault.visibleWaitingSources.isEmpty)
        #expect(withFault.showsActionableImportRow)

        // Unpaired hides both.
        let unpaired = DesktopStatusWaitingPresentation.resolve(
            hasJournal: false,
            waitingSources: [.screen, .import],
            readyToReviewCount: 1,
            importHasFault: true
        )
        #expect(unpaired.visibleWaitingSources == [.screen, .import])
        #expect(!unpaired.showsActionableImportRow)
    }

    @Test @MainActor func unwrittenSegmentsStayQuietOnJournalPill() throws {
        let root = try makeTempDir("unwritten-quiet")
        defer { try? FileManager.default.removeItem(at: root) }
        let coordinator = UploadCoordinator(
            forSnapshot: StorageManager(baseDirectory: root),
            config: AppConfig()
        )
        let seg = UnwrittenSegment(day: "20261213", segment: "143000_300")
        coordinator.handleProgressEvent(.syncComplete(context: nil, remaining: 0, unwritten: [seg]))
        #expect(coordinator.unwrittenSegments == [seg])
        #expect(coordinator.pendingCount == 0)
        #expect(coordinator.status == .synced)

        var pill = JournalPillInputs()
        pill.upload = deckUploadPhase(coordinator.status)
        pill.pending = coordinator.pendingCount
        #expect(deriveJournalPill(pill) == .connected)
    }

#if SOLSTONE_BROWSER_INTAKE_PREVIEW
    @Test func browserDeliveryLineSilencesRefusedAndAgePolicyButKeepsLocalIO() {
        #expect(!browserShowsDeliveryLine("failed", failureCode: "journal_rejected"))
        #expect(!browserShowsDeliveryLine("failed", failureCode: "age_policy"))
        #expect(browserShowsDeliveryLine("failed", failureCode: "local_io"))
        #expect(browserShowsDeliveryLine("failed", failureCode: nil))
        #expect(!browserShowsDeliveryLine("kept_locally", failureCode: "local_io"))
    }

    @Test func browserIntakeStoreFinalizedWaitingCountTracksOpenFinalizedDelivered() throws {
        let root = URL(fileURLWithPath: "/private/var/tmp", isDirectory: true)
            .appendingPathComponent("solstone-sync-unify-browser-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let vendorURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("vendor")
        let projection = try BrowserContractProjection(rootURL: vendorURL)
        let store = try BrowserIntakeStore(rootURL: root, projection: projection)
        let authority = BrowserIntakeAuthority(
            store: store,
            projection: projection,
            wallClock: { Date(timeIntervalSince1970: 1_765_630_000) },
            timeZone: TimeZone(identifier: "UTC")!
        )
        let gen = try authority.testConnectionGeneration(identityToken: "browser-wait-token")
        #expect(store.finalizedWaitingCount() == 0)

        let batch = """
        {"type":"batch","destination_generation":"\(gen)","inst":"inst-1","batch_id":"11111111111111111111111111111111","queued_at_ms":1765630000000,"records":[{"t":"segment_start","ts":1000.0,"rel":1.0,"site":"example.com","url":"https://example.com","title":"Example","adapter":"web","ctx":"ctx-1","blocks":[{"id":"b1","text":"hello"}],"snapshot_reason":"delivery_recovery"}]}
        """
        let reply = try authority.accept(bytes: Data(batch.utf8), direction: "extension_to_host")
        #expect(reply["result"] as? String == "accepted")
        // Open period is unsealed -> must not count as waiting yet.
        #expect(store.finalizedWaitingCount() == 0)

        let openPid = try #require(store.getOpenPeriodId())
        try store.finalizePeriod(
            periodId: openPid,
            reason: "test",
            civilDate: Date(timeIntervalSince1970: 1_765_630_400),
            timeZone: TimeZone(identifier: "UTC")!
        )
        #expect(store.finalizedWaitingCount() == 1)

        if case .present(let token) = store.pendingDiscardInventory() {
            _ = store.discardPendingPages(token)
        } else {
            Issue.record("expected pending discard inventory")
        }
        #expect(store.finalizedWaitingCount() == 0)
    }
#endif

    // MARK: - UploadCoordinator Startup, Journal Switch & SyncService Multi-Pass Invariants

    @Test @MainActor func failedUpdateRestoresCompletionBeforeAutomaticCapture() async throws {
        try await checkUpdateDelivery(paused: false)
        try await checkUpdateDelivery(paused: true)
    }

    enum LastSegment: CaseIterable, Sendable { case ready, paused, local, timeout, failureOnly, quit }

    @Test(arguments: LastSegment.allCases)
    @MainActor func failedUpdateIncludesTheLastSegment(_ timing: LastSegment) async throws {
        let paused = timing == .paused
        try await checkUpdateDelivery(paused: paused, timing: timing)
    }

    @MainActor func checkUpdateDelivery(
        paused: Bool,
        timing: LastSegment? = nil,
        configure: (AppState) async -> Void = { _ in },
        prepared: () -> Void = {},
        recovered: () -> Void = {}
    ) async throws {
        let temp = try makeTempDir("resume")
        defer { try? FileManager.default.removeItem(at: temp) }
        let root = temp.appendingPathComponent("segments", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let storage = StorageManager(baseDirectory: root)
        let pairing = TunnelPairingIdentity(instanceID: "test", fingerprint: String(repeating: "a", count: 64))
        let fingerprint = tunnelJournalConnectionFingerprint(for: pairing)
        let routes = ObserverURLProtocolStore()
        var admissions = 0
        let upload = UploadCoordinator(
            storageManager: storage,
            config: AppConfig(syncPaused: paused, preserveSyncedSegments: true),
            client: UploadClient(sessionConfiguration: observerURLProtocolConfiguration(store: routes)),
            resolver: HomeBaseURLResolver { .url("http://127.0.0.1:24682") },
            pairedIngestIdentity: timing == .local ? nil : pairing,
            lastContactStore: InMemoryLastSuccessfulJournalContactStore(),
            lastDeliveryStore: InMemoryLastJournalDeliveryStore(),
            journalIdentityProvider: { timing == .local ? .absent : .identified(fingerprint) },
            ordinaryAdmission: { admissions += 1; return true }
        )
        await upload.waitForPendingConfiguration()
        let capture = RecoveryCapture()
        let state = capture.makeState(upload: upload, syncPaused: paused)
        let coordinator = state.appQuitCoordinator!
        let drainer = capture.drainer
        let bytes = Data("audio".utf8)
        let name = "120000_300_audio.m4a"
        func recording() throws -> URL {
            try makeSegmentDir(root: root, day: "2026-12-13", segment: "120000_300", files: [name: bytes])
        }
        routes.registerRoute(matching: { $0.httpMethod == "GET" }, statusCode: 200,
                             body: #"{"protocol_version":3,"total":0,"items":[]}"#)
        routes.registerRoute(path: IngestProtocolV3.uploadPath, statusCode: 200,
            body: completeUploadResponseJSON(descriptors: [(name, name, UInt64(bytes.count), sha256Hex(bytes), "written")]))

        if let timing {
            // Snapshots skip startup. A first recovery installs the same handler as startup.
            await coordinator.prepareForUpdaterInstall()
            await state.recoverAfterFailedUpdaterInstall()
            try #require(drainer.callback != nil)
            let directory = try recording()
            admissions = 0
            if timing == .timeout {
                state.terminationDrainRunner = { _ in throw TimeoutError(seconds: 0) }
            } else {
                drainer.duringWait = {
                    if timing != .failureOnly { await drainer.callback?(directory, .normal) }
                    await drainer.callback?(root, .failed("remix"))
                }
            }
            await coordinator.prepareForUpdaterInstall()
            if timing == .timeout {
                await drainer.callback?(directory, .recovered(2))
                await drainer.callback?(root, .failed("remix"))
            }
            await upload.waitForPendingConfiguration()
            #expect(state.isTerminating)
            #expect(admissions == 0)
            #expect(upload.pendingCount == 0)
            #expect(routes.snapshotRequests().isEmpty)
            #expect(state.segmentSetAside.count == 0)
            #expect(state.audioReconciledCount == 0)
            drainer.beforeInstall = {
                await drainer.callback?(root, .failed("listing"))
                #expect(state.segmentSetAside.count == 0)
                if timing == .quit { coordinator.requestAppOwnedQuit() }
            }
            await state.recoverAfterFailedUpdaterInstall()
            await state.recoverAfterFailedUpdaterInstall()
            if timing == .quit {
                #expect(state.isTerminating)
                #expect(drainer.callback == nil)
                #expect(state.segmentSetAside.count == 0)
                #expect(admissions == 0)
                #expect(routes.snapshotRequests().isEmpty)
                return
            }
            #expect(state.segmentSetAside.count == 2)
            #expect(state.segmentSetAside.lastStage == "listing")
            #expect(state.errorMessage == nil)
            #expect(state.audioReconciledCount == (timing == .timeout ? 2 : 0))
            if timing == .failureOnly {
                #expect(admissions == 0)
                #expect(routes.snapshotRequests().isEmpty)
                return
            }
        } else {
            await configure(state)
            await coordinator.prepareForUpdaterInstall()
            prepared()
            #expect(state.isTerminating)
            #expect(drainer.clears == 0)
            await capture.poll?()
            #expect(capture.starts == 0)
            drainer.beforeInstall = {
                await state.recoverAfterFailedUpdaterInstall()
                await capture.poll?()
                #expect(capture.starts == 0)
            }
            await state.recoverAfterFailedUpdaterInstall()
            await state.recoverAfterFailedUpdaterInstall()
            recovered()
            #expect(!state.isTerminating)
            #expect(drainer.installs == 1)
            await capture.poll?()
            #expect(capture.starts == 1)
            let complete = try #require(drainer.callback)
            await complete(try recording(), .recovered(1))
            #expect(state.audioReconciledCount == 1)
        }
        if paused || timing == .local {
            await upload.waitForPendingConfiguration()
            #expect(upload.pendingCount == 1)
            #expect(!upload.waitingUnavailable)
            #expect(routes.snapshotRequests().isEmpty)
        } else {
            try #require(admissions > 0)
            let preserved = SyncService.preservedSegmentsDirectory(for: storage)
                .appendingPathComponent("2026-12-13/120000_300", isDirectory: true)
            let ack = IngestAcknowledgmentStore.acknowledgmentURL(segmentDirectory: preserved, segment: "120000_300")
            try await waitUntil { FileManager.default.fileExists(atPath: ack.path) }
            #expect(IngestAcknowledgmentStore.read(from: ack)?.journalFingerprint == fingerprint.value)
            #expect(routes.snapshotRequests().filter { $0.httpMethod == "POST" }.count == 1)
        }
        coordinator.requestAppOwnedQuit()
        try await waitUntil { coordinator.isPrepared }
        await state.recoverAfterFailedUpdaterInstall()
        #expect(state.isTerminating)
        #expect(drainer.callback == nil)
    }

    @Test @MainActor func localSegmentCompletionPublishesWithoutAnUpload() async throws {
        let root = try makeTempDir("coordinator-local")
        defer { try? FileManager.default.removeItem(at: root) }
        let coordinator = UploadCoordinator(
            storageManager: StorageManager(baseDirectory: root),
            config: AppConfig(),
            resolver: HomeBaseURLResolver { .held },
            pairedIngestIdentity: nil,
            automaticSyncEnabled: false,
            lastContactStore: InMemoryLastSuccessfulJournalContactStore(),
            lastDeliveryStore: InMemoryLastJournalDeliveryStore(),
            journalIdentityProvider: { .absent }
        )
        await coordinator.refreshWaitingSnapshotFromDisk()
        #expect(coordinator.pendingCount == 0)
        let audio = try makeSegmentDir(root: root, day: "2026-12-13", segment: "100500_300",
                                       files: ["100500_300_audio.m4a": Data("audio".utf8)])
        let screen = try makeSegmentDir(root: root, day: "2026-12-13", segment: "101000_300",
                                        files: ["101000_300_screen.mp4": Data("screen".utf8)])
        // A disk walk would incorrectly include this unrelated directory.
        _ = try makeSegmentDir(root: root, day: "2026-12-13", segment: "101500_300",
                               files: ["101500_300_audio.m4a": Data("other".utf8)])
        coordinator.segmentCompleted(at: audio)
        coordinator.segmentCompleted(at: audio)
        var updated = AppConfig()
        updated.isMicrophoneCaptureEnabled.toggle()
        coordinator.updateConfig(updated)
        coordinator.segmentCompleted(at: screen)
        for _ in 0..<100 where coordinator.pendingCount < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!coordinator.waitingUnavailable)
        #expect(coordinator.pendingCount == 2)
        #expect(coordinator.waitingPrimaryCounts[.screen] == 1)
        #expect(coordinator.waitingPrimaryCounts[.audio] == 1)
    }

    @Test @MainActor func uploadCoordinatorColdStartExcludesAcknowledgedAndRefreshesOnJournalSwitch() async throws {
        let root = try makeTempDir("coordinator-cold-switch")
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = StorageManager(baseDirectory: root)
        let day = "2026-12-13"

        let ackedData = Data("screen-bytes".utf8)
        let ackedDir = try makeSegmentDir(
            root: root,
            day: day,
            segment: "100000_300",
            files: ["100000_300_screen.mp4": ackedData]
        )
        _ = try makeSegmentDir(
            root: root,
            day: day,
            segment: "100500_300",
            files: ["100500_300_audio.m4a": Data("audio-bytes".utf8)]
        )

        let idA = TunnelPairingIdentity(
            instanceID: "inst-a",
            fingerprint: String(repeating: "a", count: 64)
        )
        let fpA = tunnelJournalConnectionFingerprint(for: idA)
        let idB = TunnelPairingIdentity(
            instanceID: "inst-b",
            fingerprint: String(repeating: "b", count: 64)
        )
        let fpB = tunnelJournalConnectionFingerprint(for: idB)

        // Write a valid acknowledgment for journal A on the screen segment.
        let ack = IngestAcknowledgment(
            journalFingerprint: fpA.value,
            day: "20261213",
            submittedSegment: "100000_300",
            storedSegmentKey: "100000_300",
            status: .ok,
            payload: IngestAcknowledgmentPayload(
                files: [
                    IngestAcknowledgedFileProof(
                        submitted: "100000_300_screen.mp4",
                        sha256: sha256Hex(ackedData),
                        size: UInt64(ackedData.count),
                        localVersion: IngestLocalFileVersion.read(ackedDir.appendingPathComponent("100000_300_screen.mp4"))
                    )
                ],
                meta: [:]
            )
        )
        try IngestAcknowledgmentStore.write(
            ack,
            to: IngestAcknowledgmentStore.acknowledgmentURL(segmentDirectory: ackedDir, segment: "100000_300")
        )

        let currentRead = OSAllocatedUnfairLock(initialState: JournalIdentityRead.absent)
        var config = AppConfig()
        config.syncPaused = true
        config.preserveSyncedSegments = true

        // Mirror AppState.init: starts with nil pairing + .absent identity, then wires journal A.
        let coordinator = UploadCoordinator(
            storageManager: storage,
            config: config,
            resolver: HomeBaseURLResolver { .held },
            pairedIngestIdentity: nil,
            automaticSyncEnabled: false,
            lastContactStore: InMemoryLastSuccessfulJournalContactStore(),
            lastDeliveryStore: InMemoryLastJournalDeliveryStore(),
            journalIdentityProvider: { currentRead.withLock { $0 } }
        )

        var initial = JournalPillInputs()
        initial.waitingUnavailable = coordinator.waitingUnavailable
        initial.pending = coordinator.pendingCount
        #expect(initial.confirmationWaiting == MacStrings.macos_local_unknown())
        currentRead.withLock { $0 = .identified(fpA) }
        coordinator.updatePairedIngestIdentity(idA)
        await coordinator.refreshWaitingSnapshotFromDisk()
        #expect(!coordinator.waitingUnavailable)

        // Already-acknowledged screen segment must be excluded even while syncPaused/offline.
        #expect(coordinator.pendingCount == 1)
        #expect(coordinator.waitingPrimaryCounts == [.audio: 1])

        // Switch to journal B while unwritten holds exist for journal A: configure runs before scan.
        let seg = UnwrittenSegment(day: day, segment: "100500_300")
        coordinator.handleProgressEvent(.syncComplete(context: nil, remaining: 1, unwritten: [seg]))
        #expect(coordinator.unwrittenSegments == [seg])

        currentRead.withLock { $0 = .identified(fpB) }
        coordinator.updatePairedIngestIdentity(idB)
        await coordinator.refreshWaitingSnapshotFromDisk()

        #expect(coordinator.unwrittenSegments.isEmpty)
        #expect(coordinator.pendingCount == 2)
        #expect(coordinator.waitingPrimaryCounts == [.screen: 1, .audio: 1])
    }

    @Test func syncServicePostQuietRefusalTwoPassBlockedAndDeviceQuietSnapshots() async throws {
        store.reset()
        let root = try makeTempDir("syncservice-multipass")
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = StorageManager(baseDirectory: root)
        let day = "2026-12-13"

        _ = try makeSegmentDir(
            root: root,
            day: day,
            segment: "110000_300",
            files: ["110000_300_screen.mp4": Data("refused-video".utf8)]
        )
        _ = try makeSegmentDir(
            root: root,
            day: day,
            segment: "110500_300",
            files: ["110500_300_audio.m4a": Data("retryable-audio".utf8)]
        )

        let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_765_630_000))
        let serverURL = "http://127.0.0.1:24682"
        let identity = TunnelPairingIdentity(
            instanceID: "inst-multi",
            fingerprint: String(repeating: "c", count: 64)
        )
        let fp = tunnelJournalConnectionFingerprint(for: identity)
        let client = UploadClient(sessionConfiguration: observerURLProtocolConfiguration(store: store))

        let service = SyncService(
            storageManager: storage,
            client: client,
            resolver: HomeBaseURLResolver { .url(serverURL) },
            now: { clock.withLock { $0 } }
        )
        await service.configure(
            pairingIdentity: identity,
            journalFingerprint: fp,
            syncPaused: false,
            preserveSyncedSegments: false
        )

        // Pass 1: 110000_300 gets non-retryable 422, 110500_300 gets retryable 409.
        store.registerRoute(
            matching: { $0.httpMethod == "GET" },
            statusCode: 200,
            body: #"{"protocol_version":3,"total":0,"items":[]}"#
        )
        store.registerBodyRoute(
            path: IngestProtocolV3.uploadPath,
            bodyContains: "110000_300",
            statusCode: 422,
            body: #"{"status":"error","reason_code":"unsupported_media"}"#
        )
        store.registerBodyRoute(
            path: IngestProtocolV3.uploadPath,
            bodyContains: "110500_300",
            statusCode: 409,
            body: #"{"status":"retryable","reason_code":"busy"}"#
        )
        await service.sync()
        let snap1 = await service.scanWaitingSnapshot()
        #expect(snap1.total == 1)
        #expect(snap1.primaryCounts == [SegmentPrimarySource.audio: 1])

        // Advance past the 1-hour quiet window: non-retryable refusal must STAY excluded!
        clock.withLock { $0 = $0.addingTimeInterval(3605) }
        let snapAfterQuiet = await service.scanWaitingSnapshot()
        #expect(snapAfterQuiet.total == 1)
        #expect(snapAfterQuiet.primaryCounts == [SegmentPrimarySource.audio: 1])

        // Pass 2: 110000_300 receives a retryable 409 answer -> refusal stays latched and excluded.
        store.reset()
        store.registerRoute(
            matching: { $0.httpMethod == "GET" },
            statusCode: 200,
            body: #"{"protocol_version":3,"total":0,"items":[]}"#
        )
        store.registerRoute(
            path: IngestProtocolV3.uploadPath,
            statusCode: 409,
            body: #"{"status":"retryable","reason_code":"busy"}"#
        )
        await service.sync()
        let snap2 = await service.scanWaitingSnapshot()
        #expect(snap2.total == 1)
        #expect(snap2.primaryCounts == [SegmentPrimarySource.audio: 1])

        // Pass 3: trigger device-scoped refusal (sets deviceQuietUntil), then probe while device quiet.
        clock.withLock { $0 = $0.addingTimeInterval(3605) }
        store.reset()
        store.registerRoute(
            matching: { $0.httpMethod == "GET" },
            statusCode: 200,
            body: #"{"protocol_version":3,"total":0,"items":[]}"#
        )
        store.registerRoute(
            path: IngestProtocolV3.uploadPath,
            statusCode: 403,
            body: #"{"status":"error","reason_code":"pairing_identity_unavailable"}"#
        )
        await service.sync()
        // Pass 4 inside deviceQuietUntil: today probe returns 200 -> waiting stays accurate.
        await service.sync()
        let snapDeviceQuiet = await service.scanWaitingSnapshot()
        #expect(snapDeviceQuiet.total == 1)
        #expect(snapDeviceQuiet.primaryCounts == [SegmentPrimarySource.audio: 1])
    }

    // MARK: - Terminal, Folder, MacPhotosOutbox & Transport Wiring

    private struct FakeTerminalTransport: TerminalUploadTransport {
        let onUpload: @Sendable (String) async -> UploadResult

        func getSegmentsDay(serverURL: String, day: String, source: String?) async throws -> IngestProtocolV3.SegmentsDay {
            IngestProtocolV3.SegmentsDay(total: 0, items: [])
        }

        func prepareTerminalUpload(serverURL: String, segment: TerminalSpoolSegment, bodyURL: URL) throws -> PreparedIngestV3Upload {
            try Data("terminal".utf8).write(to: bodyURL)
            var request = URLRequest(url: URL(string: "\(serverURL)/app/devices/ingest")!)
            request.httpMethod = "POST"
            return PreparedIngestV3Upload(
                request: request,
                bodyURL: bodyURL,
                stagedParts: [],
                submittedSegment: segment.segment,
                metadata: nil
            )
        }

        func uploadStaged(prepared: PreparedIngestV3Upload) async -> UploadResult {
            await onUpload(prepared.bodyURL.path)
        }
    }

    @Test func terminalUploadPlannerRefreshWaitingExcludesRefusedPastQuietWindow() async throws {
        let root = try makeTempDir("terminal-waiting")
        defer { try? FileManager.default.removeItem(at: root) }
        let seg1 = root.appendingPathComponent("20261213/100000_300", isDirectory: true)
        let seg2 = root.appendingPathComponent("20261213/100500_300", isDirectory: true)
        try FileManager.default.createDirectory(at: seg1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: seg2, withIntermediateDirectories: true)
        try Data("pane1".utf8).write(to: seg1.appendingPathComponent("pane.log"))
        try Data("pane2".utf8).write(to: seg2.appendingPathComponent("pane.log"))

        let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_765_630_000))
        let lastWaiting = OSAllocatedUnfairLock(initialState: -1)
        let attempt = OSAllocatedUnfairLock(initialState: 0)

        let transport = FakeTerminalTransport { _ in
            let n = attempt.withLock { $0 += 1; return $0 }
            if n == 1 {
                return .failure(UploadError.serverError(IngestServerError(
                    statusCode: 422,
                    reasonCode: "invalid_terminal",
                    bodyStatus: "error"
                )))
            }
            return .failure(URLError(.cannotConnectToHost))
        }
        let planner = TerminalUploadPlanner(
            root: root,
            transport: transport,
            serverURL: { "http://127.0.0.1:9" },
            isHeld: { false },
            now: { clock.withLock { $0 } },
            reportWaiting: { count in lastWaiting.withLock { $0 = count } }
        )

        await planner.refreshWaitingCount()
        #expect(lastWaiting.withLock { $0 } == 2)

        await planner.planAndUpload()
        #expect(lastWaiting.withLock { $0 } == 1)

        // Advance past the 1-hour refused retry interval: refused segment remains excluded.
        clock.withLock { $0 = $0.addingTimeInterval(3605) }
        await planner.refreshWaitingCount()
        #expect(lastWaiting.withLock { $0 } == 1)
    }

    @Test func folderSourceEngineSealedWaitingRespectsWindowsPauseAndCapabilities() async throws {
        let base = try makeTempDir("folder-sealed-waiting")
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appendingPathComponent("Docs", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let noteURL = folder.appendingPathComponent("note.md")
        try Data("hello world".utf8).write(to: noteURL)
        let t0 = Date(timeIntervalSince1970: 1_765_630_000)
        try FileManager.default.setAttributes([.modificationDate: t0], ofItemAtPath: noteURL.path)

        let engine = FolderSourceEngine(
            directory: base.appendingPathComponent("state", isDirectory: true),
            timeZone: { TimeZone(secondsFromGMT: 0)! }
        )
        guard case .added(let id) = await engine.checkAndAddFolder(rawPath: folder.path, overlapContext: .init()) else {
            Issue.record("expected folder added")
            return
        }
        _ = await engine.selectSpan(id: id, span: .allOfIt)
        #expect(await engine.confirmFolder(id: id, now: t0))
        _ = await engine.scanAll(now: t0)

        // Immediately at t0, the 5-minute window is still open -> sealedWaiting == 0.
        let openSnap = await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: t0)
        #expect(openSnap.sealedWaiting == 0)
        #expect(!openSnap.holdsUncounted)

        // Files the count leaves out are still here, so nothing may say everything is in.
        // Once the window closes, sealedWaiting == 1 (even when ownerPaused == true).
        let closedTime = Date(timeIntervalSince1970: (floor(t0.timeIntervalSince1970 / 300) + 1) * 300)
        let closedSnap = await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: closedTime)
        #expect(closedSnap.sealedWaiting == 1)
        #expect(!closedSnap.holdsUncounted)
        let ownerPausedSnap = await engine.snapshot(paired: true, ownerPaused: true, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: closedTime)
        #expect(ownerPausedSnap.sealedWaiting == 1)

        // Journal needs update (unsupported capability) -> 0.
        let unsupportedSnap = await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: true, facets: [], facetsState: .ready, now: closedTime)
        #expect(unsupportedSnap.sealedWaiting == 0)
        #expect(unsupportedSnap.holdsUncounted)

        // Read the same confirmed change during setup, with and without access.
        let state = base.appendingPathComponent("state")
        let ledger = state.appendingPathComponent("ledger.json")
        var raw = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: ledger)) as? [String: Any])
        var records = try #require(raw["folders"] as? [[String: Any]])
        records[0]["mode"] = FolderMode.settingUp.rawValue
        for fault in [FolderAttention.accessOff, nil] {
            records[0]["attention"] = fault?.rawValue
            raw["folders"] = records
            try JSONSerialization.data(withJSONObject: raw).write(to: ledger, options: .atomic)
            let returning = FolderSourceEngine(directory: state)
            let snap = await returning.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: closedTime)
            #expect(snap.folders.first?.waiting == 1)
            #expect(snap.sealedWaiting == (fault == nil ? 1 : 0))
            #expect(snap.holdsUncounted == (fault != nil))
        }

        // Individually paused folder -> 0.
        #expect(await engine.pauseFolder(id: id))
        let individuallyPausedSnap = await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: closedTime)
        #expect(individuallyPausedSnap.sealedWaiting == 0)
        #expect(individuallyPausedSnap.holdsUncounted)
        await engine.restartFirstSetup()
        let returning = await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: closedTime)
        #expect(returning.sealedWaiting == 0)
        #expect(returning.holdsUncounted)
    }

    @Test func macPhotosOutboxColdStartLoadsWithoutZeroFlicker() async throws {
        let dir = try makeTempDir("photos-outbox-cold")
        defer { try? FileManager.default.removeItem(at: dir) }
        let id = UUID()
        let entry = MacPhotosOutbox.QueuedEntry(
            itemID: id,
            assetID: "asset-1",
            cloudID: nil,
            capturedAt: nil,
            senderOriginalSHA256: nil,
            queuedAt: Date(timeIntervalSince1970: 1_765_630_000),
            attempts: 0,
            nextAttemptAt: Date(timeIntervalSince1970: 1_765_630_000),
            refusalPaced: false
        )
        let folder = MacPhotosOutbox.folder(for: "journal-a", in: dir)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(entry).write(to: folder.appendingPathComponent("\(id.uuidString).json"))
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: folder.appendingPathComponent("\(id.uuidString).jpg"))

        let outbox = MacPhotosOutbox(
            directory: dir,
            journal: UploadClient(),
            serverURL: { nil },
            admitSend: { false },
            capabilityCheck: { nil },
            pairedJournal: { "journal-a" },
            onOutcome: { _, _ in },
            onAttention: { _ in }
        )
        let seen = OSAllocatedUnfairLock(initialState: [Int]())
        // Register before load: must not emit spurious 0 while !loaded.
        await outbox.setOnWaitingChanged { count, _ in
            seen.withLock { $0.append(count) }
        }
        _ = await outbox.awaitSpoolLoaded()
        try? await Task.sleep(for: .milliseconds(30))
        let depth = await outbox.depth()
        #expect(depth == 1)
        let emitted = seen.withLock { $0 }
        #expect(!emitted.contains(0))
        #expect(emitted.last == 1)
    }

    @Test func transportWiringActivatesTrackerOnlyOnSuccessfulUploads() async throws {
        store.reset()
        let t0 = Date(timeIntervalSince1970: 1_765_630_000)
        let tracker = TransferActivityTracker(windowSeconds: 15.0, now: { t0 })
        let serverURL = "http://127.0.0.1:24683"
        let client = UploadClient(
            sessionConfiguration: observerURLProtocolConfiguration(store: store),
            transferActivity: tracker
        )

        // Read-only GET must not activate tracker.
        store.registerRoute(path: "/api/system/status", method: "GET", statusCode: 200, body: #"{"status":"ready"}"#)
        _ = try await client.folderRawGet(serverURL: serverURL, path: "/api/system/status")
        #expect(!tracker.isActivelyTransferring(at: t0))

        // Failed folder upload must not record bytes.
        let dir = try makeTempDir("transport-wiring")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("note.md")
        try Data("hello folder upload".utf8).write(to: file)
        let bodyURL = dir.appendingPathComponent("body.bin")
        store.registerRoute(path: IngestProtocolV3.uploadPath, statusCode: 500, body: #"{"status":"error"}"#)
        _ = await client.uploadFolderFilesRaw(
            [file],
            serverURL: serverURL,
            day: "20261213",
            segment: "120000_300",
            metadata: nil,
            source: "folders",
            bodyURL: bodyURL,
            isCurrent: { true }
        )
        #expect(!tracker.isActivelyTransferring(at: t0))

        // Successful folder upload records bytes and activates tracker.
        store.reset()
        store.registerRoute(path: IngestProtocolV3.uploadPath, statusCode: 200, body: #"{"status":"ok"}"#)
        _ = await client.uploadFolderFilesRaw(
            [file],
            serverURL: serverURL,
            day: "20261213",
            segment: "120000_300",
            metadata: nil,
            source: "folders",
            bodyURL: bodyURL,
            isCurrent: { true }
        )
        #expect(tracker.isActivelyTransferring(at: t0))

        // ImportLiveTransport: inspect does not activate; putUploadChunk activates only on 2xx.
        let importTracker = TransferActivityTracker(windowSeconds: 15.0, now: { t0 })
        let importTransport = ImportLiveTransport(
            sessionConfiguration: observerURLProtocolConfiguration(store: store),
            transferActivity: importTracker
        )
        store.reset()
        store.registerRoute(path: "/app/import/api/imp1", method: "GET", statusCode: 200, body: #"{"status":"ready"}"#)
        _ = await importTransport.inspect(importID: "imp1", serverURL: serverURL)
        #expect(!importTracker.isActivelyTransferring(at: t0))

        let chunk = Data("chunk-payload-bytes".utf8)
        store.reset()
        store.registerRoute(path: "/app/import/api/uploads/up1", statusCode: 500, body: #"{"status":"error"}"#)
        _ = await importTransport.putUploadChunk(
            uploadID: "up1",
            offset: 0,
            data: chunk,
            chunkSHA256: sha256Hex(chunk),
            serverURL: serverURL
        )
        #expect(!importTracker.isActivelyTransferring(at: t0))

        store.reset()
        store.registerRoute(
            path: "/app/import/api/uploads/up1",
            statusCode: 200,
            body: #"{"upload_id":"up1","next_offset":19,"total_bytes":19,"complete":true}"#
        )
        _ = await importTransport.putUploadChunk(
            uploadID: "up1",
            offset: 0,
            data: chunk,
            chunkSHA256: sha256Hex(chunk),
            serverURL: serverURL
        )
        #expect(importTracker.isActivelyTransferring(at: t0))

        // MacPhotosLibraryTransport: postStatus does not activate; postCopy with JPEG activates.
        let photosTracker = TransferActivityTracker(windowSeconds: 15.0, now: { t0 })
        let photosClient = UploadClient(
            sessionConfiguration: observerURLProtocolConfiguration(store: store),
            transferActivity: photosTracker
        )
        let photosTransport = MacPhotosLibraryTransport(
            journal: photosClient,
            serverURL: { serverURL },
            admitSend: { true },
            pauseHold: nil
        )
        store.reset()
        store.registerRoute(path: "/app/devices/photos-library/status", statusCode: 200, body: #"{"ok":true}"#)
        try await photosTransport.postStatus(PhotosDeviceStatusPayload(
            deviceName: "Mac",
            deviceKind: "mac",
            accessState: "full",
            icloudWaitingCount: 0,
            scanPaused: false
        ))
        #expect(!photosTracker.isActivelyTransferring(at: t0))

        store.registerRoute(path: "/app/devices/photos-library/copy", statusCode: 200, body: #"{"status":"landed"}"#)
        _ = try await photosTransport.postCopy(PhotosCopyUploadPayload(
            assetID: "asset-1",
            cloudID: nil,
            status: "ok",
            jpegBase64: Data([0xFF, 0xD8, 0xFF, 0xD9]).base64EncodedString(),
            receiptMode: nil
        ))
        #expect(photosTracker.isActivelyTransferring(at: t0))
    }

    @Test @MainActor func appStateSyncPresentationTransitionsWaitingSyncingLingerConnected() async throws {
        let t0 = Date(timeIntervalSince1970: 1_765_630_000)
        let clock = OSAllocatedUnfairLock(initialState: t0)
        var config = AppConfig()
        config.serviceMode = .external
        let stored = pairing()
        let pairingStore = PairingStore(pairing: stored)
        let credStore = PairingCredentialStore(store: pairingStore)
        let transport = FakeTunnelTransport(connection: .init(localPort: 34567, via: .relay))
        let tunnelOwner = TunnelLifecycleOwner(
            credentialStore: credStore,
            tokenRefresher: FakeTokenRefresher(ifNeededResults: [.notNeeded(stored)]).seam,
            makeTransport: { transport },
            pathMonitoringSource: NoopPathMonitoringSource(),
            probe: { _, _ in true },
            sleep: { _ in try await Task.sleep(for: .seconds(10)) },
            now: { clock.withLock { $0 } }
        )
        tunnelOwner.start()
        try await waitUntil { tunnelOwner.presentedConnection == .connected }

        let markStore = InMemoryJournalMarkConfirmationStore(
            confirmedJournal: tunnelOwner.cachedJournalMarkIdentity ?? stored.instanceID
        )
        let appState = AppState.forSnapshot(
            config: config,
            initialTunnelPairing: stored,
            tunnelLifecycleOwner: tunnelOwner,
            journalMarkConfirmationStore: markStore
        )
        appState.syncPresentationNowProvider = { clock.withLock { $0 } }
        appState.uploadCoordinator.pendingCount = 2
        appState.uploadCoordinator.waitingPrimaryCounts = [.screen: 1, .audio: 1]
        #expect(appState.waitingCountsBySource == [.screen: 1, .audio: 1])

        // Connected + waiting with no active transfer -> calm .waiting(2), no linger.
        appState.refreshSyncPresentation()
        #expect(!appState.syncPresentationLingers)
        #expect(deriveJournalPill(appState.journalPillInputs) == .waiting(2))
        #expect(appState.journalPillInputs.waitingSources == [.screen, .audio])

        // Active transfer -> pulsing .syncing(2).
        appState.transferActivity.recordTransferredBytes(2_048, at: t0)
        appState.refreshSyncPresentation()
        #expect(deriveJournalPill(appState.journalPillInputs) == .syncing(2))

        // Active drain to 0 -> 1.5s linger .syncing(0).
        appState.uploadCoordinator.handleProgressEvent(.syncComplete(context: nil, remaining: 0, unwritten: []))
        appState.uploadCoordinator.waitingPrimaryCounts = [:]
        clock.withLock { $0 = t0.addingTimeInterval(1.0) }
        appState.refreshSyncPresentation()
        #expect(appState.syncPresentationLingers)
        #expect(deriveJournalPill(appState.journalPillInputs) == .syncing(0))

        // Past 1.5s linger -> calm .connected.
        clock.withLock { $0 = t0.addingTimeInterval(2.6) }
        appState.refreshSyncPresentation()
        #expect(!appState.syncPresentationLingers)
        #expect(deriveJournalPill(appState.journalPillInputs) == .connected)

        let root = try makeTempDir("interruption")
        defer { try? FileManager.default.removeItem(at: root) }
        let raw = try makeSegmentDir(root: root, segment: "120000.incomplete", files: ["120000_audio.m4a": Data([1])])
        let disk = SyncService(storageManager: StorageManager(baseDirectory: root), resolver: HomeBaseURLResolver { .held })
        let interrupted = await disk.scanWaitingSnapshot()
        appState.uploadCoordinator.handleProgressEvent(.waitingSnapshot(interrupted))
        appState.uploadCoordinator.handleProgressEvent(.syncComplete(context: nil, remaining: 0, unwritten: []))
        let pill = appState.journalPill
        #expect(pill == .connectedHeld(.unfinishedRecording))
        #expect(!pill.isCaughtUp)
        #expect(menuStatusLine(pill) == pill.text)
        #expect(appState.waitingCountsBySource.isEmpty)
        for var inputs in [
            JournalPillInputs(hasJournal: false), JournalPillInputs(markHeld: true), JournalPillInputs(syncPaused: true),
            JournalPillInputs(connection: .offline), JournalPillInputs(waitingUnavailable: true),
            JournalPillInputs(held: .importsNeedYou), JournalPillInputs(readyToReview: 1),
            JournalPillInputs(pending: 1), JournalPillInputs(pending: 1, activelyTransferring: true)
        ] {
            let stronger = deriveJournalPill(inputs)
            inputs.hasInterruptedRecording = true
            #expect(deriveJournalPill(inputs) == stronger)
        }
        let failed = raw.deletingLastPathComponent().appendingPathComponent("120000.2.failed")
        try FileManager.default.moveItem(at: raw, to: failed)
        appState.uploadCoordinator.handleProgressEvent(.waitingSnapshot(await disk.scanWaitingSnapshot()))
        #expect(appState.journalPill == pill)
        try FileManager.default.removeItem(at: failed)
        appState.uploadCoordinator.handleProgressEvent(.waitingSnapshot(await disk.scanWaitingSnapshot()))
        #expect(appState.journalPill.isCaughtUp)

        await tunnelOwner.stop()
    }
}
