// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import MacTestSupport
import Testing
import SolstoneCore
@testable import solstone

@Suite("UploadCoordinator", .serialized)
@MainActor
struct UploadCoordinatorTests {
    private let store = ObserverURLProtocolStore()

    @Test func localBlockerRecordsEvidenceWithoutMarkingOwnerBlockedOrInflatingWaiting() async throws {
        let harness = DiagnosticEvidenceHarness()
        let coordinator = try makeCoordinator(now: Date(timeIntervalSince1970: 1_700_000_000), recorder: harness.recorder)
        coordinator.handleProgressEvent(.journalContactSucceeded(context: nil))
        coordinator.handleProgressEvent(.syncBlocked(pendingCount: 1, reason: .invalidRequest))
        coordinator.handleProgressEvent(.syncComplete(context: nil, remaining: 0))
        #expect(coordinator.status == .synced)
        #expect(coordinator.pendingCount == 0)
        #expect(coordinator.lastErrorReason == nil)
        #expect(coordinator.lastSyncedAt != nil)
        let entries = await harness.entries()
        #expect(evidenceCodes(entries).contains(.syncUploadExceedsLimits))
    }

    @Test func syncCompleteDoesNotUpdateLastSyncedAt() throws {
        let fixed = Date(timeIntervalSince1970: 1_700_000_000)
        let coordinator = try makeCoordinator(now: fixed)

        coordinator.handleProgressEvent(.syncComplete(context: nil, remaining: 0))

        #expect(coordinator.lastSyncedAt == nil)
    }

    @Test func syncCompleteKeepsTheSegmentsStillOnThisMacCounted() throws {
        let coordinator = try makeCoordinator(now: Date(timeIntervalSince1970: 1_700_000_000))

        coordinator.handleProgressEvent(.syncComplete(context: nil, remaining: 2))

        #expect(coordinator.status == .synced)
        #expect(coordinator.pendingCount == 2)
        var pill = JournalPillInputs()
        pill.upload = deckUploadPhase(coordinator.status)
        pill.pending = coordinator.pendingCount
        #expect(!deriveJournalPill(pill).isCaughtUp)
    }

    @Test func segmentUnprovableRecordsEvidenceOnceThenCoalescesOnRepeat() async throws {
        let fixed = Date(timeIntervalSince1970: 1_700_000_000)
        let harness = DiagnosticEvidenceHarness()
        let coordinator = try makeCoordinator(now: fixed, recorder: harness.recorder)

        coordinator.handleProgressEvent(.segmentUnprovable(segment: "130000_300"))
        coordinator.handleProgressEvent(.segmentUnprovable(segment: "130000_300"))

        let entries = await harness.entries()
        #expect(evidenceCodes(entries) == [.syncSegmentUnprovable])
        #expect(entries.first?.repeatCount == 2)
    }

    @Test func legacySyncKeptEvidenceCodesDecodeAndCoalesce() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("solstone-diag-legacy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = FileDiagnosticEvidenceBytesStore.fileURL(applicationSupportBaseURL: tempDir)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let json = """
        {
            "schemaVersion": 1,
            "entries": [
                {"code":"sync.kept_unproven","firstAt":1700000000,"lastAt":1700000000,"repeatCount":2},
                {"code":"sync.kept_listing_failed","firstAt":1700000000,"lastAt":1700000000,"repeatCount":1},
                {"code":"sync.kept_segment_removed","firstAt":1700000000,"lastAt":1700000000,"repeatCount":1}
            ]
        }
        """
        try Data(json.utf8).write(to: fileURL)

        let store = DiagnosticEvidenceStore(
            applicationSupportBaseURL: tempDir,
            now: { Date(timeIntervalSince1970: 1_700_000_050) }
        )
        let recordResult = await store.record(.captureOn, at: Date(timeIntervalSince1970: 1_700_000_050))
        #expect(recordResult == .recorded)

        let readResult = await store.read()
        guard case .available(let envelope) = readResult else {
            Issue.record("Expected available envelope")
            return
        }
        let entries = envelope.entries
        #expect(entries.map(\.code) == [.syncKeptUnproven, .syncKeptListingFailed, .syncKeptSegmentRemoved, .captureOn])
        #expect(entries[0].repeatCount == 2)
        #expect(entries[1].repeatCount == 1)
        #expect(entries[2].repeatCount == 1)
        #expect(entries[3].repeatCount == 1)
    }

    @Test func journalContactSucceededUpdatesLastSyncedAtAndResetsHealthErrors() throws {
        let fixed = Date(timeIntervalSince1970: 1_700_000_000)
        let coordinator = try makeCoordinator(now: fixed)

        coordinator.handleProgressEvent(.uploadFailed(
            segment: "x",
            error: "raw failure",
            healthReason: .uploadFailed,
            requestedPath: IngestProtocolV3.uploadPath
        ))
        coordinator.handleProgressEvent(.journalContactSucceeded(context: nil))

        #expect(coordinator.lastSyncedAt == fixed)
        #expect(coordinator.recentErrorCount == 0)
        #expect(coordinator.lastError == nil)
        #expect(coordinator.lastErrorReason == nil)
        #expect(coordinator.lastHealthReason == nil)
        #expect(coordinator.lastRequestedIngestPath == nil)
    }

    @Test func declinedSegmentsWaitAgainWhenAnotherJournalIsPaired() throws {
        let root = try makeTempDirectory("upload-coordinator-declined")
        let current = FingerprintBox(JournalConnectionFingerprint(value: "sha256:a"))
        let coordinator = UploadCoordinator(
            forSnapshot: StorageManager(baseDirectory: root),
            config: AppConfig(),
            journalIdentityProvider: { .identified(current.value) }
        )
        coordinator.updateConfig(AppConfig())
        let declined = UnwrittenSegment(day: "20261111", segment: "120000_300")
        coordinator.handleProgressEvent(.syncComplete(context: nil, remaining: 0, unwritten: [declined]))
        #expect(coordinator.unwrittenSegments == [declined])

        // The same journal pushed again keeps the list.
        coordinator.updateConfig(AppConfig())
        #expect(coordinator.unwrittenSegments == [declined])
        #expect(coordinator.pendingCount == 0)

        // Another journal, in the order AppState pushes it: the segment waits for it.
        current.value = JournalConnectionFingerprint(value: "sha256:b")
        coordinator.updateConfig(AppConfig())
        coordinator.updatePairedIngestIdentity(nil)
        #expect(coordinator.unwrittenSegments.isEmpty)
        #expect(coordinator.pendingCount == 1)
        var pill = JournalPillInputs()
        pill.upload = deckUploadPhase(coordinator.status)
        pill.pending = coordinator.pendingCount
        pill.upload = .synced
        #expect(deriveJournalPill(pill) == .waiting(1))
    }

    @Test func journalContactSucceededWritesDurableLastContactPayload() throws {
        let fixed = Date(timeIntervalSince1970: 1_700_000_001)
        let root = try makeTempDirectory("upload-coordinator-last-contact")
        let store = InMemoryLastSuccessfulJournalContactStore()
        let fingerprint = JournalConnectionFingerprint(value: "sha256:current")
        let coordinator = UploadCoordinator(
            forSnapshot: StorageManager(baseDirectory: root),
            config: AppConfig(serverURL: "https://journal.example", serverKey: "secret", serviceMode: .external),
            lastContactStore: store,
            journalIdentityProvider: { .identified(fingerprint) }
        )
        coordinator.nowProvider = { fixed }

        coordinator.handleProgressEvent(.journalContactSucceeded(context: nil))

        #expect(store.read() == .found(LastSuccessfulJournalContactPayload(
            date: fixed,
            fingerprint: fingerprint.value
        )))
        #expect(coordinator.lastSuccessfulJournalContactOutcome == .synced(fixed))
    }

    @Test func recentErrorCountIncrementsClampsAndResetsOnJournalContact() throws {
        let fixed = Date(timeIntervalSince1970: 1_700_000_000)
        let coordinator = try makeCoordinator(now: fixed)

        coordinator.handleProgressEvent(.uploadFailed(
            segment: "x",
            error: "upload failed",
            healthReason: .uploadFailed,
            requestedPath: IngestProtocolV3.uploadPath
        ))
        coordinator.handleProgressEvent(.offline(
            error: "offline",
            healthReason: .urlErrorCode(URLError.notConnectedToInternet.rawValue),
            requestedPath: IngestProtocolV3.segmentsDayPath("20260703")
        ))

        #expect(coordinator.recentErrorCount == 2)
        #expect(coordinator.lastErrorReason == "url_error_-1009")

        for _ in 0..<120 {
            coordinator.handleProgressEvent(.uploadFailed(
                segment: "x",
                error: "upload failed",
                healthReason: .uploadFailed,
                requestedPath: IngestProtocolV3.uploadPath
            ))
        }

        #expect(coordinator.recentErrorCount == 99)

        coordinator.handleProgressEvent(.journalContactSucceeded(context: nil))
        #expect(coordinator.recentErrorCount == 0)
        #expect(coordinator.lastErrorReason == nil)
    }

    @Test func offlineRetriesBackOffAndStartOverWhenSomethingChanges() throws {
        let minutes = (0..<7).map { UploadCoordinator.offlineRetryDelay(afterRetries: $0) }
        #expect(minutes == [60, 120, 240, 480, 900, 900, 900].map { Duration.seconds($0) })

        let coordinator = try makeCoordinator(now: Date(timeIntervalSince1970: 1_700_000_000))
        func offline() {
            coordinator.handleProgressEvent(.offline(
                error: "timed out",
                healthReason: observerHealthFailureReason(from: URLError(.timedOut)),
                requestedPath: IngestProtocolV3.segmentsDayPath("20260703")
            ))
        }
        for _ in 0..<5 { offline() }
        #expect(coordinator.offlineRetriesForTesting == 5)
        // A new network: the waiting retry comes back to a minute.
        coordinator.noteNetworkChanged()
        #expect(coordinator.offlineRetriesForTesting == 1)
        offline(); offline()
        #expect(coordinator.offlineRetriesForTesting == 3)
        // A sealed segment or a connected tunnel asks for a sync: the backoff starts over.
        coordinator.triggerSync()
        #expect(coordinator.offlineRetriesForTesting == 0)
        offline()
        #expect(coordinator.offlineRetriesForTesting == 1)
        coordinator.handleProgressEvent(.journalContactSucceeded(context: nil))
        #expect(coordinator.offlineRetriesForTesting == 0)
    }

    @Test func lastErrorReasonUsesTypedSanitizedTokens() throws {
        let coordinator = try makeCoordinator(
            now: Date(timeIntervalSince1970: 1_700_000_000)
        )

        coordinator.handleProgressEvent(.offline(
            error: "timed out",
            healthReason: observerHealthFailureReason(from: URLError(.timedOut)),
            requestedPath: IngestProtocolV3.segmentsDayPath("20260703")
        ))
        #expect(coordinator.lastErrorReason == "url_error_-1001")

        coordinator.handleProgressEvent(.uploadFailed(
            segment: "x",
            error: "server failed",
            healthReason: observerHealthFailureReason(from: UploadError.serverError(IngestServerError(statusCode: 503, reasonCode: nil, bodyStatus: nil, failedDisposition: nil))),
            requestedPath: IngestProtocolV3.uploadPath
        ))
        #expect(coordinator.lastErrorReason == "http_503")

        let rawPath = "/tmp/private/143022_300/file.mp4?token=secret"
        coordinator.handleProgressEvent(.uploadFailed(
            segment: "143022_300",
            error: rawPath,
            healthReason: .uploadFailed,
            requestedPath: IngestProtocolV3.uploadPath
        ))
        #expect(coordinator.lastError != rawPath)
        #expect(coordinator.lastError?.contains("143022_300") == false)
        #expect(coordinator.lastError?.contains("/tmp/private") == false)
        #expect(coordinator.lastError?.contains("token") == false)
        #expect(coordinator.lastError?.contains("secret") == false)
        #expect(coordinator.lastErrorReason == "upload_failed")
        #expect(coordinator.lastErrorReason?.contains("143022_300") == false)
        #expect(coordinator.lastErrorReason?.contains("/tmp/private") == false)
        #expect(coordinator.lastErrorReason?.contains("token") == false)
        #expect(coordinator.lastErrorReason?.contains("secret") == false)
    }

    @Test func lastErrorUsesClassifiedCopyNotEventBody() throws {
        let coordinator = try makeCoordinator(
            now: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let unit = "ZZSENTINELZZ"
        let longBody = String(repeating: unit, count: 200_000 / unit.count)
        let shortBody = "abcdefghijkl"
        #expect(longBody.count >= 190_000)

        coordinator.handleProgressEvent(.offline(
            error: longBody,
            healthReason: .httpStatus(404),
            requestedPath: IngestProtocolV3.segmentsDayPath("20260703")
        ))
        let longError = try #require(coordinator.lastError)
        let longReason = try #require(coordinator.lastErrorReason)
        let longOffline: String
        if case .offline(let copy) = coordinator.status {
            longOffline = copy
        } else {
            Issue.record("expected offline status")
            return
        }

        coordinator.handleProgressEvent(.journalContactSucceeded(context: nil))
        coordinator.handleProgressEvent(.offline(
            error: shortBody,
            healthReason: .httpStatus(404),
            requestedPath: IngestProtocolV3.segmentsDayPath("20260703")
        ))
        let shortError = try #require(coordinator.lastError)
        let shortReason = try #require(coordinator.lastErrorReason)
        let shortOffline: String
        if case .offline(let copy) = coordinator.status {
            shortOffline = copy
        } else {
            Issue.record("expected offline status")
            return
        }

        #expect(longError == shortError)
        #expect(longReason == shortReason)
        #expect(longOffline == shortOffline)
        #expect(!longError.contains(unit))
        #expect(!longError.contains(shortBody))
        #expect(!longOffline.contains(unit))
        #expect(!longOffline.contains(shortBody))
        #expect(!longReason.contains(unit))
        #expect(!longReason.contains(shortBody))
        #expect(longReason == "http_404")
        #expect(shortReason == "http_404")
    }

    @Test func lastErrorAccessibilityValueIsSanitizerTokenNotBody() throws {
        let coordinator = try makeCoordinator(
            now: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let body = "ZZSENTINELZZ<html>not found</html>"
        coordinator.handleProgressEvent(.uploadFailed(
            segment: "x",
            error: body,
            healthReason: .httpStatus(404),
            requestedPath: IngestProtocolV3.uploadPath
        ))
        #expect(coordinator.lastErrorReason == "http_404")
        #expect(coordinator.lastError != body)
        #expect(coordinator.lastError?.contains("ZZSENTINELZZ") == false)
        #expect(coordinator.lastHealthReason == .httpStatus(404))
        #expect(coordinator.lastRequestedIngestPath == IngestProtocolV3.uploadPath)
    }

    @Test func ingestHttp404OnEachRoutePresentsNotServing() async throws {
        let routes: [(path: String, drive: (UploadClient) async -> Error?)] = [
            (IngestProtocolV3.segmentsDayPath("20260101"), { client in
                do {
                    _ = try await client.getSegmentsDay(serverURL: "http://journal.example", day: "20260101")
                    return nil
                } catch {
                    return error
                }
            }),
        ]

        for route in routes {
            store.reset()
            store.enqueue(statusCode: 404, body: "<html>ZZSENTINELZZ</html>")
            let client = UploadClient(sessionConfiguration: observerURLProtocolConfiguration(store: store))
            let error = try #require(await route.drive(client))
            let healthReason = observerHealthFailureReason(from: error)
            #expect(healthReason == .httpStatus(404))
            let coordinator = try makeCoordinator(now: Date(timeIntervalSince1970: 1_700_000_000))
            coordinator.handleProgressEvent(.offline(
                error: error.localizedDescription,
                healthReason: healthReason,
                requestedPath: route.path
            ))
            #expect(coordinator.lastHealthReason == .httpStatus(404))
            #expect(coordinator.lastRequestedIngestPath == route.path)
            #expect(coordinator.lastRequestedIngestPath?.contains("://") == false)
            #expect(try #require(store.snapshotRequests().first?.url?.path) == route.path)
        }

        store.reset()
        let root = try makeTempDirectory("ingest-404-upload")
        let segment = try makeSegment(root: root)
        store.enqueue(statusCode: 404, body: "<html>ZZSENTINELZZ</html>")
        let client = UploadClient(sessionConfiguration: observerURLProtocolConfiguration(store: store))
        let result = await client.uploadSegment(
            serverURL: "http://journal.example",
            day: dayString(for: segment.date),
            segment: segment.url.lastPathComponent,
            mediaFiles: [segment.url.appendingPathComponent("\(segment.url.lastPathComponent)_audio.m4a")],
            metadata: nil
        )
        guard case .failure(let error) = result else {
            Issue.record("expected upload 404")
            return
        }
        let healthReason = observerHealthFailureReason(from: error)
        #expect(healthReason == .httpStatus(404))
        let coordinator = try makeCoordinator(now: Date(timeIntervalSince1970: 1_700_000_000))
        coordinator.handleProgressEvent(.uploadFailed(
            segment: segment.url.lastPathComponent,
            error: error.localizedDescription,
            healthReason: healthReason,
            requestedPath: IngestProtocolV3.uploadPath
        ))
        #expect(coordinator.lastHealthReason == .httpStatus(404))
        #expect(coordinator.lastRequestedIngestPath == IngestProtocolV3.uploadPath)
        #expect(coordinator.lastRequestedIngestPath?.contains("://") == false)
        #expect(try #require(store.snapshotRequests().first?.url?.path) == IngestProtocolV3.uploadPath)
    }

    @Test func awaitingTunnelDoesNotChangeErrorStateOrRetryBudget() throws {
        let coordinator = try makeCoordinator(
            now: Date(timeIntervalSince1970: 1_700_000_000)
        )
        coordinator.recentErrorCount = 7
        coordinator.lastError = "existing error"
        coordinator.lastErrorReason = "existing_reason"

        coordinator.handleProgressEvent(.awaitingTunnel)

        #expect(coordinator.status == .awaitingTunnel)
        #expect(coordinator.recentErrorCount == 7)
        #expect(coordinator.lastError == "existing error")
        #expect(coordinator.lastErrorReason == "existing_reason")
    }

    @Test func syncOnStartupWaitsForInitialConfigurationBeforeSyncing() async throws {
        resetSyncedDaysCache()
        store.reset()
        let root = try makeTempDirectory("upload-coordinator-startup")
        let segment = try makeSegment(root: root)
        let sha = try #require(UploadClient().sha256(
            of: segment.url.appendingPathComponent("\(segment.url.lastPathComponent)_audio.m4a")
        ))
        let filename = "\(segment.url.lastPathComponent)_audio.m4a"
        store.enqueue(statusCode: 200, body: completeUploadResponseJSON(
            status: "ok",
            segment: segment.url.lastPathComponent,
            descriptors: [(filename, filename, 5, sha, "written")]
        ))
        let pairing = TunnelPairingIdentity(instanceID: "instance", fingerprint: "fingerprint")
        let coordinator = UploadCoordinator(
            storageManager: StorageManager(baseDirectory: root),
            config: AppConfig(serverURL: "https://configured.example", serverKey: "secret"),
            client: UploadClient(sessionConfiguration: observerURLProtocolConfiguration(store: store)),
            resolver: HomeBaseURLResolver { .url("http://127.0.0.1:24692") },
            pairedIngestIdentity: pairing,
            journalIdentityProvider: { .identified(tunnelJournalConnectionFingerprint(for: pairing)) }
        )

        let syncTask = Task {
            await coordinator.syncOnStartup()
        }
        await store.waitForRequestCount(1)
        await syncTask.value

        let uploadReq = try #require(store.snapshotRequests().first)
        #expect(uploadReq.httpMethod == "POST")
        #expect(uploadReq.url?.path == IngestProtocolV3.uploadPath)
    }

    @Test func carriedPairingAdmissionBlocksUploadStartupAndConnectionProbe() async throws {
        resetSyncedDaysCache()
        store.reset()
        let root = try makeTempDirectory("upload-coordinator-carried-admission")
        let segment = try makeSegment(root: root)
        let sha = try #require(UploadClient().sha256(
            of: segment.url.appendingPathComponent("\(segment.url.lastPathComponent)_audio.m4a")
        ))
        let filename = "\(segment.url.lastPathComponent)_audio.m4a"
        store.enqueue(statusCode: 200, body: completeUploadResponseJSON(
            status: "ok",
            segment: segment.url.lastPathComponent,
            descriptors: [(filename, filename, 5, sha, "written")]
        ))
        let pairing = TunnelPairingIdentity(instanceID: "instance", fingerprint: "fingerprint")
        let coordinator = UploadCoordinator(
            storageManager: StorageManager(baseDirectory: root),
            config: AppConfig(serverURL: "https://configured.example", serverKey: "secret"),
            client: UploadClient(sessionConfiguration: observerURLProtocolConfiguration(store: store)),
            resolver: HomeBaseURLResolver { .url("http://127.0.0.1:24692") },
            pairedIngestIdentity: pairing,
            journalIdentityProvider: { .identified(tunnelJournalConnectionFingerprint(for: pairing)) },
            ordinaryAdmission: { false }
        )

        await coordinator.syncOnStartup()

        #expect(!coordinator.isPairedIngestReady)
        #expect(await coordinator.testPairedIngestConnection() == "Not configured")
        #expect(store.snapshotRequests().isEmpty)
    }

    @Test func nonDeliveryEventsNeverCreateDeliveryFact() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let fingerprint = canonicalDeliveryFingerprint()
        let delivery = InMemoryLastJournalDeliveryStore()
        let contact = InMemoryLastSuccessfulJournalContactStore()
        let coordinator = try makeDeliveryCoordinator(
            now: now,
            delivery: delivery,
            identity: .identified(fingerprint),
            contact: contact
        )

        #expect(delivery.read() == .absent)
        #expect(coordinator.lastJournalDeliveryOutcome == .noDeliveryYet)

        for event in Self.nonDeliveryProgressEvents {
            coordinator.handleProgressEvent(event)
            #expect(delivery.read() == .absent)
            #expect(coordinator.lastJournalDeliveryOutcome == .noDeliveryYet)
            if case .journalContactSucceeded = event {
                #expect(contact.read() == .found(LastSuccessfulJournalContactPayload(
                    date: now,
                    fingerprint: fingerprint.value
                )))
                #expect(coordinator.lastSuccessfulJournalContactOutcome == .synced(now))
            }
        }
    }

    @Test func nonDeliveryEventsPreserveEstablishedDelivery() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let fingerprint = canonicalDeliveryFingerprint()
        let delivery = InMemoryLastJournalDeliveryStore()
        let coordinator = try makeDeliveryCoordinator(
            now: now,
            delivery: delivery,
            identity: .identified(fingerprint)
        )
        coordinator.handleProgressEvent(.uploadSucceeded(segment: "x", journalFingerprint: fingerprint.value, context: nil))
        let established = LastJournalDeliveryPayload(date: now, fingerprint: fingerprint.value)
        #expect(delivery.read() == .found(established))
        #expect(coordinator.lastJournalDeliveryOutcome == .delivered(now))

        for event in Self.nonDeliveryProgressEvents {
            coordinator.handleProgressEvent(event)
            #expect(delivery.read() == .found(established))
            #expect(coordinator.lastJournalDeliveryOutcome == .delivered(now))
        }
    }

    @Test func nonSuccessEventsDoNotClearWriteFailureFlag() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let fingerprint = canonicalDeliveryFingerprint()
        let delivery = InMemoryLastJournalDeliveryStore(writeResult: .failed)
        let coordinator = try makeDeliveryCoordinator(
            now: now,
            delivery: delivery,
            identity: .identified(fingerprint)
        )

        coordinator.handleProgressEvent(.uploadSucceeded(segment: "x", journalFingerprint: fingerprint.value, context: nil))
        #expect(coordinator.lastJournalDeliveryWriteFailed == true)
        #expect(coordinator.lastJournalDeliveryOutcome == .unavailable)
        #expect(delivery.read() == .absent)

        coordinator.handleProgressEvent(.journalContactSucceeded(context: nil))
        #expect(coordinator.lastJournalDeliveryWriteFailed == true)
        #expect(coordinator.lastJournalDeliveryOutcome == .unavailable)
        #expect(delivery.read() == .absent)

        coordinator.handleProgressEvent(.syncComplete(context: nil, remaining: 0))
        #expect(coordinator.lastJournalDeliveryWriteFailed == true)
        #expect(coordinator.lastJournalDeliveryOutcome == .unavailable)
        #expect(delivery.read() == .absent)

        delivery.writeResult = .confirmed
        coordinator.handleProgressEvent(.uploadSucceeded(segment: "x", journalFingerprint: fingerprint.value, context: nil))
        #expect(coordinator.lastJournalDeliveryWriteFailed == false)
        #expect(coordinator.lastJournalDeliveryOutcome == .delivered(now))
    }

    @Test func failedDeliveryAlwaysRecordsAndNoticeRearmsAfterConfirmedWrite() async throws {
        let harness = DiagnosticEvidenceHarness()
        let events = UploadDiagnosticEvents()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let fingerprint = canonicalDeliveryFingerprint()
        let delivery = InMemoryLastJournalDeliveryStore(writeResult: .failed)
        let coordinator = try makeDeliveryCoordinator(
            now: now,
            delivery: delivery,
            identity: .identified(fingerprint),
            recorder: harness.recorder,
            logAdapter: DiagnosticEvidenceLoggingAdapter { events.events.append($0) }
        )

        coordinator.handleProgressEvent(.uploadSucceeded(segment: "x", journalFingerprint: fingerprint.value, context: nil))
        coordinator.handleProgressEvent(.uploadSucceeded(segment: "x", journalFingerprint: fingerprint.value, context: nil))

        var entries = await harness.entries()
        #expect(evidenceCodes(entries) == [.deliveryWriteFailed])
        #expect(entries[0].repeatCount == 2)
        #expect(events.events == [.deliveryWriteFailed])

        delivery.writeResult = .confirmed
        coordinator.handleProgressEvent(.uploadSucceeded(segment: "x", journalFingerprint: fingerprint.value, context: nil))
        delivery.writeResult = .failed
        coordinator.handleProgressEvent(.uploadSucceeded(segment: "x", journalFingerprint: fingerprint.value, context: nil))

        entries = await harness.entries()
        #expect(evidenceCodes(entries) == [.deliveryWriteFailed])
        #expect(entries[0].repeatCount == 3)
        #expect(events.events == [.deliveryWriteFailed, .deliveryWriteFailed])
    }

    @Test func absentAndMismatchedProofDoNotConsumeDeliveryFailureEdge() async throws {
        let harness = DiagnosticEvidenceHarness()
        let events = UploadDiagnosticEvents()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let matching = canonicalDeliveryFingerprint()
        let mismatched = canonicalDeliveryFingerprint("mismatched")
        let identity = MutableJournalIdentityRead(.absent)
        let delivery = InMemoryLastJournalDeliveryStore(writeResult: .failed)

        let coordinator = try makeDeliveryCoordinator(
            now: now,
            delivery: delivery,
            identity: .absent,
            identityProvider: { identity.value },
            recorder: harness.recorder,
            logAdapter: DiagnosticEvidenceLoggingAdapter { events.events.append($0) }
        )
        coordinator.handleProgressEvent(.uploadSucceeded(segment: "segment", journalFingerprint: matching.value, context: nil))
        #expect(!coordinator.lastJournalDeliveryWriteFailed)
        #expect(evidenceCodes(await harness.entries()).isEmpty)
        #expect(events.events.isEmpty)

        identity.value = .identified(matching)
        coordinator.handleProgressEvent(.uploadSucceeded(segment: "segment", journalFingerprint: mismatched.value, context: nil))
        #expect(!coordinator.lastJournalDeliveryWriteFailed)
        #expect(evidenceCodes(await harness.entries()).isEmpty)
        #expect(events.events.isEmpty)

        coordinator.handleProgressEvent(.uploadSucceeded(segment: "segment", journalFingerprint: matching.value, context: nil))
        #expect(coordinator.lastJournalDeliveryWriteFailed)
        #expect(evidenceCodes(await harness.entries()) == [.deliveryWriteFailed])
        #expect(events.events == [.deliveryWriteFailed])
    }

    @Test func nonDeliveryAndConfirmedDeliveryEventsStaySilentInAdapter() throws {
        let events = UploadDiagnosticEvents()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let fingerprint = canonicalDeliveryFingerprint()
        let delivery = InMemoryLastJournalDeliveryStore()
        let coordinator = try makeDeliveryCoordinator(
            now: now,
            delivery: delivery,
            identity: .identified(fingerprint),
            logAdapter: DiagnosticEvidenceLoggingAdapter { events.events.append($0) }
        )

        coordinator.handleProgressEvent(.journalContactSucceeded(context: nil))
        coordinator.handleProgressEvent(.syncComplete(context: nil, remaining: 0))
        coordinator.handleProgressEvent(.uploadRetrying(segment: "x", attempt: 1))
        coordinator.handleProgressEvent(.offline(
            error: "offline",
            healthReason: .urlErrorCode(-1009),
            requestedPath: IngestProtocolV3.segmentsDayPath("20260703")
        ))
        coordinator.handleProgressEvent(.uploadFailed(
            segment: "x",
            error: "failed",
            healthReason: .uploadFailed,
            requestedPath: IngestProtocolV3.uploadPath
        ))
        coordinator.handleProgressEvent(.uploadSucceeded(segment: "x", journalFingerprint: fingerprint.value, context: nil))

        #expect(events.events.isEmpty)
    }

    @Test func ingestFailureEmitsUploadFailingClassification() throws {
        let log = RecordingClassifiedLogSink()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let coordinator = try makeDeliveryCoordinator(
            now: now,
            delivery: InMemoryLastJournalDeliveryStore(),
            identity: .identified(canonicalDeliveryFingerprint()),
            classifiedLog: log
        )

        coordinator.handleProgressEvent(.uploadFailed(
            segment: "x",
            error: "peer body must not appear",
            healthReason: .httpStatus(503),
            requestedPath: IngestProtocolV3.uploadPath
        ))

        let emission = try #require(log.emissions.first)
        #expect(emission.level == .notice)
        #expect(emission.classification == "upload-failing")
        #expect(emission.publicFields["reason"] == "http_503")
        let concatenated = emission.classification + emission.publicFields.values.joined()
        #expect(!concatenated.contains("peer body"))
    }

    @Test func matchingProofWritesDeliveryPayload() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let fingerprint = canonicalDeliveryFingerprint()
        let delivery = InMemoryLastJournalDeliveryStore()
        let coordinator = try makeDeliveryCoordinator(
            now: now,
            delivery: delivery,
            identity: .identified(fingerprint)
        )

        coordinator.handleProgressEvent(.uploadSucceeded(segment: "x", journalFingerprint: fingerprint.value, context: nil))

        #expect(delivery.read() == .found(LastJournalDeliveryPayload(
            date: now,
            fingerprint: fingerprint.value
        )))
        #expect(coordinator.lastJournalDeliveryOutcome == .delivered(now))
        #expect(coordinator.lastJournalDeliveryWriteFailed == false)
    }

    @Test func mismatchedOrFailedIdentityDoesNotWrite() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let stored = canonicalDeliveryFingerprint("stored")
        let current = canonicalDeliveryFingerprint("current")
        let prior = LastJournalDeliveryPayload(date: Date(timeIntervalSince1970: 50), fingerprint: stored.value)
        let delivery = InMemoryLastJournalDeliveryStore(readResult: .found(prior))
        let coordinator = try makeDeliveryCoordinator(
            now: now,
            delivery: delivery,
            identity: .identified(current)
        )

        coordinator.handleProgressEvent(.uploadSucceeded(segment: "x", journalFingerprint: stored.value, context: nil))
        #expect(delivery.read() == .found(prior))
        #expect(coordinator.lastJournalDeliveryOutcome == .noDeliveryYet)

        let failedDelivery = InMemoryLastJournalDeliveryStore(readResult: .found(prior))
        let failedCoordinator = try makeDeliveryCoordinator(
            now: now,
            delivery: failedDelivery,
            identity: .failed
        )
        failedCoordinator.handleProgressEvent(.uploadSucceeded(segment: "x", journalFingerprint: stored.value, context: nil))
        #expect(failedDelivery.read() == .found(prior))
        #expect(failedCoordinator.lastJournalDeliveryOutcome == .unavailable)

        coordinator.handleProgressEvent(.uploadSucceeded(segment: "x", journalFingerprint: current.value, context: nil))
        #expect(delivery.read() == .found(LastJournalDeliveryPayload(date: now, fingerprint: current.value)))
    }

    @Test func rejectedWriteSetsFailureFlagUntilConfirmedWrite() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let fingerprint = canonicalDeliveryFingerprint()
        let delivery = InMemoryLastJournalDeliveryStore(writeResult: .failed)
        let coordinator = try makeDeliveryCoordinator(
            now: now,
            delivery: delivery,
            identity: .identified(fingerprint)
        )

        coordinator.handleProgressEvent(.uploadSucceeded(segment: "x", journalFingerprint: fingerprint.value, context: nil))

        #expect(delivery.read() == .absent)
        #expect(coordinator.lastJournalDeliveryWriteFailed == true)
        #expect(coordinator.lastJournalDeliveryOutcome == .unavailable)

        delivery.writeResult = .confirmed
        coordinator.handleProgressEvent(.uploadSucceeded(segment: "x", journalFingerprint: fingerprint.value, context: nil))

        #expect(coordinator.lastJournalDeliveryWriteFailed == false)
        #expect(coordinator.lastJournalDeliveryOutcome == .delivered(now))
    }

    @Test func confirmedUserDefaultsDeliverySurvivesRestartWithFixedClock() throws {
        let isolated = IsolatedUserDefaults()
        defer { isolated.clear() }
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let fingerprint = canonicalDeliveryFingerprint()
        let store = UserDefaultsLastJournalDeliveryStore(defaults: isolated.defaults)
        let root = try makeTempDirectory("upload-coordinator-delivery-restart")
        let coordinator = UploadCoordinator(
            forSnapshot: StorageManager(baseDirectory: root),
            config: AppConfig(),
            lastDeliveryStore: store,
            journalIdentityProvider: { .identified(fingerprint) }
        )
        coordinator.nowProvider = { now }
        coordinator.refreshLastJournalDelivery()

        #expect(coordinator.lastJournalDeliveryOutcome == .noDeliveryYet)

        coordinator.handleProgressEvent(.uploadSucceeded(segment: "x", journalFingerprint: fingerprint.value, context: nil))
        #expect(coordinator.lastJournalDeliveryOutcome == .delivered(now))
        #expect(store.read() == .found(LastJournalDeliveryPayload(date: now, fingerprint: fingerprint.value)))

        let restarted = UploadCoordinator(
            forSnapshot: StorageManager(baseDirectory: root),
            config: AppConfig(),
            lastDeliveryStore: UserDefaultsLastJournalDeliveryStore(defaults: isolated.defaults),
            journalIdentityProvider: { .identified(fingerprint) }
        )
        restarted.nowProvider = { now }
        restarted.refreshLastJournalDelivery()
        #expect(restarted.lastJournalDeliveryOutcome == .delivered(now))
    }

    @Test func revokedOrdinaryTrafficRejectsLateDeliveryEvent() async throws {
        let fingerprint = canonicalDeliveryFingerprint()
        let delivery = InMemoryLastJournalDeliveryStore()
        let coordinator = UploadCoordinator(
            forSnapshot: StorageManager(baseDirectory: try makeTempDirectory("upload-revoked-event")),
            config: AppConfig(),
            lastDeliveryStore: delivery,
            journalIdentityProvider: { .identified(fingerprint) },
            ordinaryAdmission: { true }
        )
        coordinator.nowProvider = { Date(timeIntervalSince1970: 1_700_000_000) }

        await coordinator.revokeOrdinaryTraffic()
        coordinator.handleProgressEvent(.uploadSucceeded(
            segment: "120000_300",
            journalFingerprint: fingerprint.value,
            context: nil
        ))
        coordinator.handleProgressEvent(.uploadFailed(
            segment: "120000_300",
            error: "Config changed",
            healthReason: .configChanged,
            requestedPath: IngestProtocolV3.uploadPath,
            context: nil
        ))

        #expect(delivery.read() == .absent)
        #expect(coordinator.lastError == nil)
    }

    @Test func queuedUntaggedProgressFromRevokedRunIsDiscardedAfterSamePairingResumes() async throws {
        let identity = TunnelPairingIdentity(instanceID: "same-journal", fingerprint: "sha256:paired")
        let fingerprint = tunnelJournalConnectionFingerprint(for: identity)
        let context = try #require(JournalUploadContext(
            pairing: identity,
            suppliedFingerprint: fingerprint
        ))
        let coordinator = UploadCoordinator(
            forSnapshot: StorageManager(baseDirectory: try makeTempDirectory("upload-stale-progress")),
            config: AppConfig(),
            journalIdentityProvider: { .identified(fingerprint) },
            ordinaryAdmission: { true }
        )
        coordinator.updatePairedIngestIdentity(identity)
        await coordinator.revokeOrdinaryTraffic()
        coordinator.updatePairedIngestIdentity(identity)
        let statusBeforeStaleEvent = coordinator.status

        coordinator.handleProgressEnvelope(SyncService.ProgressEnvelope(
            event: .offline(
                error: "stale offline result",
                healthReason: .urlErrorCode(-1009),
                requestedPath: IngestProtocolV3.segmentsDayPath("20261006")
            ),
            context: context,
            epoch: 0
        ))

        #expect(coordinator.status == statusBeforeStaleEvent)
        #expect(coordinator.lastError == nil)
        #expect(coordinator.lastHealthReason == nil)
    }

    @Test func invalidStorageStaysUnavailableUntilProvenDelivery() throws {
        let now = Date(timeIntervalSince1970: 100)
        let later = Date(timeIntervalSince1970: 200)
        let fingerprint = canonicalDeliveryFingerprint()
        let stale = LastJournalDeliveryPayload(date: later, fingerprint: fingerprint.value)
        let delivery = InMemoryLastJournalDeliveryStore(readResult: .found(stale))
        let coordinator = try makeDeliveryCoordinator(
            now: now,
            delivery: delivery,
            identity: .identified(fingerprint)
        )

        #expect(coordinator.lastJournalDeliveryOutcome == .unavailable)
        coordinator.refreshLastJournalDelivery()
        #expect(coordinator.lastJournalDeliveryOutcome == .unavailable)
        #expect(delivery.read() == .found(stale))

        coordinator.nowProvider = { later }
        coordinator.handleProgressEvent(.uploadSucceeded(segment: "x", journalFingerprint: fingerprint.value, context: nil))
        #expect(delivery.read() == .found(LastJournalDeliveryPayload(date: later, fingerprint: fingerprint.value)))
        #expect(coordinator.lastJournalDeliveryOutcome == .delivered(later))
    }

    private static let nonDeliveryProgressEvents: [SyncService.ProgressEvent] = [
        .syncStarted,
        .syncProgress(checked: 1, total: 2),
        .uploadStarted(segment: "x"),
        .uploadRetrying(segment: "x", attempt: 2),
        .uploadFailed(
            segment: "x",
            error: "failed",
            healthReason: .uploadFailed,
            requestedPath: IngestProtocolV3.uploadPath
        ),
        .journalContactSucceeded(context: nil),
        .syncComplete(context: nil, remaining: 0),
        .offline(
            error: "offline",
            healthReason: .urlErrorCode(-1009),
            requestedPath: IngestProtocolV3.segmentsDayPath("20260703")
        ),
        .awaitingTunnel
    ]

    private func makeDeliveryCoordinator(
        now: Date,
        delivery: InMemoryLastJournalDeliveryStore,
        identity: JournalIdentityRead,
        identityProvider: (@MainActor @Sendable () -> JournalIdentityRead)? = nil,
        contact: InMemoryLastSuccessfulJournalContactStore = InMemoryLastSuccessfulJournalContactStore(),
        recorder: DiagnosticEvidenceRecorder = .dormant,
        logAdapter: DiagnosticEvidenceLoggingAdapter = .live,
        classifiedLog: any ClassifiedLogSinking = LoggerClassifiedLogSink.upload
    ) throws -> UploadCoordinator {
        let root = try makeTempDirectory("upload-coordinator-delivery")
        let coordinator = UploadCoordinator(
            forSnapshot: StorageManager(baseDirectory: root),
            config: AppConfig(),
            lastContactStore: contact,
            lastDeliveryStore: delivery,
            journalIdentityProvider: identityProvider ?? { identity },
            recorder: recorder,
            logAdapter: logAdapter,
            classifiedLog: classifiedLog
        )
        coordinator.nowProvider = { now }
        coordinator.refreshLastJournalDelivery()
        return coordinator
    }

    private func makeSegment(
        root: URL,
        date: Date = Date(),
        segmentName: String = "120000_300"
    ) throws -> (url: URL, date: Date) {
        let dayDir = root.appendingPathComponent(dateFolderString(for: date), isDirectory: true)
        let segmentURL = dayDir.appendingPathComponent(segmentName, isDirectory: true)
        try FileManager.default.createDirectory(at: segmentURL, withIntermediateDirectories: true)
        let audioURL = segmentURL.appendingPathComponent("\(segmentName)_audio.m4a")
        try Data("audio".utf8).write(to: audioURL)
        return (segmentURL, date)
    }

    private func dateFolderString(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private func dayString(for date: Date) -> String {
        dateFolderString(for: date).replacingOccurrences(of: "-", with: "")
    }

    private func resetSyncedDaysCache() {
        UserDefaults.standard.removeObject(forKey: "syncedDays")
    }

    private func makeCoordinator(
        now: Date,
        recorder: DiagnosticEvidenceRecorder = .dormant
    ) throws -> UploadCoordinator {
        let root = try makeTempDirectory("upload-coordinator")
        let coordinator = UploadCoordinator(
            forSnapshot: StorageManager(baseDirectory: root),
            config: AppConfig(),
            recorder: recorder
        )
        coordinator.nowProvider = { now }
        return coordinator
    }

    private func canonicalDeliveryFingerprint(_ distinct: String = "a") -> JournalConnectionFingerprint {
        journalConnectionFingerprint(
            config: AppConfig(
                serverURL: "https://\(distinct).example.test",
                serverKey: "key-\(distinct)",
                serviceMode: .external
            ),
            topology: .remote,
            isTunnelManaged: false,
            tunnelPairing: nil
        )!
    }
}

@MainActor
private final class UploadDiagnosticEvents {
    var events: [DiagnosticEvidenceLogEvent] = []
}

@MainActor
private final class MutableJournalIdentityRead {
    var value: JournalIdentityRead

    init(_ value: JournalIdentityRead) {
        self.value = value
    }
}

@MainActor
private final class FingerprintBox {
    var value: JournalConnectionFingerprint
    init(_ value: JournalConnectionFingerprint) { self.value = value }
}
