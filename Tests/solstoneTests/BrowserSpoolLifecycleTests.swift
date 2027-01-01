// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

#if SOLSTONE_BROWSER_INTAKE_PREVIEW

import AppKit
import CryptoKit
import Foundation
import SolstoneCore
import SolstoneSPL
import SQLite3
import Testing
@testable import solstone

private enum LifecycleInjectedFailure: Error {
    case injected
    case unexpectedRefusal(String)
}

private actor LifecycleDiscardResultBarrier {
    private var held = false
    private var continuation: CheckedContinuation<Void, Never>?
    var isHeld: Bool { held }
    func suspend() async {
        await withCheckedContinuation { continuation in
            held = true
            self.continuation = continuation
        }
    }
    func release() {
        continuation?.resume()
        continuation = nil
    }
}

private final class LifecycleFailurePublicationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var armed = true
    private var released = false
    private let entered = DispatchSemaphore(value: 0)
    private let release = DispatchSemaphore(value: 0)
    func check(_ point: BrowserIntakeIOPoint) throws {
        if point == .step, lock.withLock({ () -> Bool in
            guard armed else { return false }; armed = false; return true
        }) { throw LifecycleInjectedFailure.injected }
        if point == .ownerFailurePublication, !lock.withLock({ released }) {
            entered.signal()
            guard release.wait(timeout: .now() + 5) == .success else { throw URLError(.timedOut) }
        }
    }
    func waitUntilHeld() async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: self.entered.wait(timeout: .now() + 3) == .success)
            }
        }
    }
    func resume() { lock.withLock { released = true }; release.signal() }
    func rearmFailure() { lock.withLock { armed = true } }
}

private final class LifecycleClock: BrowserIntakeClock, @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date
    private var elapsed: Duration = .zero
    private var bootID = "fixture-boot"
    private var zone: TimeZone
    private var sleepRegistrationCount = 0
    private var sleepers: [UUID: (Date, CheckedContinuation<Void, Error>)] = [:]
    private var sleepWaiters: [CheckedContinuation<Void, Never>] = []

    init(date: Date = Date(timeIntervalSince1970: 1_700_000_100), zone: TimeZone = .current) {
        self.date = date
        self.zone = zone
    }

    func wallNow() -> Date { lock.withLock { date } }
    func timeZone() -> TimeZone { lock.withLock { zone } }
    func now() -> Duration { lock.withLock { elapsed } }
    func ageStamp() -> BrowserAgeStamp? {
        lock.withLock {
            let parts = elapsed.components
            return BrowserAgeStamp(bootID: bootID, elapsedMs: UInt64(max(0, parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000)))
        }
    }
    func reboot() { lock.withLock { bootID = "fixture-next-boot"; elapsed = .zero } }
    func sleep(for duration: Duration) async { await Task.yield() }

    func sleepUntil(_ target: Date) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let (immediate, ready) = lock.withLock { () -> (Bool, [CheckedContinuation<Void, Never>]) in
                    if Task.isCancelled { return (true, []) }
                    if target <= date { return (true, []) }
                    sleepers[id] = (target, continuation)
                    sleepRegistrationCount += 1
                    let ready = sleepWaiters
                    sleepWaiters.removeAll()
                    return (false, ready)
                }
                if immediate { continuation.resume() }
                ready.forEach { $0.resume() }
            }
        } onCancel: {
            let continuation = self.lock.withLock { self.sleepers.removeValue(forKey: id)?.1 }
            continuation?.resume(throwing: CancellationError())
        }
    }

    func waitUntilSleeping() async {
        let sleeping = lock.withLock { !sleepers.isEmpty }
        if sleeping { return }
        await withCheckedContinuation { continuation in
            let alreadySleeping = lock.withLock { () -> Bool in
                guard sleepers.isEmpty else { return true }
                sleepWaiters.append(continuation)
                return false
            }
            if alreadySleeping { continuation.resume() }
        }
    }

    func sleepCount() -> Int { lock.withLock { sleepRegistrationCount } }

    func waitForSleepCount(_ count: Int) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(2)
        while sleepCount() < count && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return sleepCount() >= count
    }

    func advance(seconds: TimeInterval) {
        let ready = lock.withLock { () -> [CheckedContinuation<Void, Error>] in
            date = date.addingTimeInterval(seconds)
            elapsed += .milliseconds(Int64(seconds * 1000))
            let ids = sleepers.filter { $0.value.0 <= date }.map(\.key)
            return ids.compactMap { sleepers.removeValue(forKey: $0)?.1 }
        }
        ready.forEach { $0.resume() }
    }

    func setWallDate(_ value: Date) { lock.withLock { date = value } }
    func setTimeZone(_ value: TimeZone) { lock.withLock { zone = value } }
}

private final class LifecycleTransport: BrowserUploadTransport, @unchecked Sendable {
    private enum Outcome: Equatable { case fail, succeed, segmentRemoved }

    private let lock = NSLock()
    private var attemptCount = 0
    private var activeUploads = 0
    private var maxConcurrentUploads = 0
    private var countedBytes = 0
    private var recordedSources: [String?] = []
    private var recordedServers: [String] = []
    var servers: [String] { lock.withLock { recordedServers } }
    var completedAttempts: Int { lock.withLock { attemptCount - activeUploads } }
    private var stagedHashes: [String] = []
    private var dayListing = IngestProtocolV3.SegmentsDay(total: 0, items: [])
    private var storedSegmentKey: String?
    private var beforeResult: (@Sendable () -> Void)?
    private var attemptStarted: (@Sendable () -> Void)?
    private var outcome: Outcome = .fail
    private var queuedOutcomes: [Outcome] = []
    private var holdFirstChunk = false
    private var suspended = false
    private var uploadContinuation: CheckedContinuation<Void, Never>?

    var attempts: Int { lock.withLock { attemptCount } }
    var maxConcurrent: Int { lock.withLock { maxConcurrentUploads } }
    var bytesSent: Int { lock.withLock { countedBytes } }
    var sources: [String?] { lock.withLock { recordedSources } }
    var hashes: [String] { lock.withLock { stagedHashes } }
    var dayReads: Int { lock.withLock { dayReadCount } }
    private var dayReadCount = 0

    func setOutcomeSuccess(_ value: Bool) {
        lock.withLock {
            outcome = value ? .succeed : .fail
            queuedOutcomes.removeAll()
        }
    }

    func setOutcomeSegmentRemoved() { lock.withLock { outcome = .segmentRemoved; queuedOutcomes.removeAll() } }

    func setFirstOutcomeSegmentRemovedThenFail() {
        lock.withLock {
            outcome = .fail
            queuedOutcomes = [.segmentRemoved, .fail]
        }
    }

    func setFirstOutcomeSuccessThenFail() {
        lock.withLock {
            outcome = .fail
            queuedOutcomes = [.succeed]
        }
    }

    func setStoredSegmentKey(_ key: String?) { lock.withLock { storedSegmentKey = key } }

    func setDayListing(_ listing: IngestProtocolV3.SegmentsDay) { lock.withLock { dayListing = listing } }

    func setBeforeResult(_ action: (@Sendable () -> Void)?) { lock.withLock { beforeResult = action } }

    func setAttemptStarted(_ action: (@Sendable () -> Void)?) { lock.withLock { attemptStarted = action } }

    func suspendAfterFirstChunk() { lock.withLock { holdFirstChunk = true } }

    func getSegmentsDay(serverURL: String, day: String, source: String?) async throws -> IngestProtocolV3.SegmentsDay {
        lock.withLock {
            dayReadCount += 1
            return dayListing
        }
    }

    func prepareUpload(
        serverURL: String,
        day: String,
        segment: String,
        mediaFiles: [URL],
        metadata: [String: IngestJSONValue]?,
        source: String?,
        boundary: String,
        bodyURL: URL,
        ioInjector: BrowserIntakeIOInjector
    ) throws -> PreparedIngestV3Upload {
        lock.withLock { recordedSources.append(source); recordedServers.append(serverURL) }
        return try IngestV3UploadRequestBuilder.build(
            baseURL: serverURL,
            day: day,
            segment: segment,
            selectedFiles: mediaFiles,
            meta: metadata,
            source: source,
            boundary: boundary,
            bodyURL: bodyURL,
            ioHooks: .browser(using: ioInjector)
        )
    }

    func uploadStaged(prepared: PreparedIngestV3Upload, lease: BrowserUploadLease) async -> UploadResult {
        let started = lock.withLock { () -> (@Sendable () -> Void)? in
            attemptCount += 1
            activeUploads += 1
            maxConcurrentUploads = max(maxConcurrentUploads, activeUploads)
            if let hash = prepared.stagedParts.first?.sha256 { stagedHashes.append(hash) }
            return attemptStarted
        }
        started?()
        defer { lock.withLock { activeUploads -= 1 } }
        guard lease.isValid(), let stream = try? FileHandle(forReadingFrom: prepared.bodyURL) else {
            return .failure(URLError(.cancelled))
        }
        defer { try? stream.close() }

        var firstChunk = true
        while true {
            guard lease.isValid() else { return .failure(URLError(.cancelled)) }
            let chunk = stream.readData(ofLength: 4096)
            if chunk.isEmpty { break }
            lock.withLock { countedBytes += chunk.count }
            if firstChunk && lock.withLock({ holdFirstChunk }) {
                await pauseAtFirstChunk()
                guard lease.isValid() else { return .failure(URLError(.cancelled)) }
            }
            firstChunk = false
        }
        guard lease.isValid() else { return .failure(URLError(.cancelled)) }
        let finalOutcome = lock.withLock { queuedOutcomes.isEmpty ? outcome : queuedOutcomes.removeFirst() }
        if finalOutcome == .segmentRemoved {
            let callback = lock.withLock { beforeResult }
            callback?()
            return .failure(UploadError.serverError(IngestServerError(statusCode: 409, reasonCode: "segment_removed")))
        }
        guard finalOutcome == .succeed else { return .failure(URLError(.networkConnectionLost)) }

        guard let part = prepared.stagedParts.first else { return .failure(UploadError.invalidRequest) }
        let descriptor = IngestProtocolV3.UploadFileDescriptor(
            submitted: part.submitted,
            written: part.submitted,
            size: part.size,
            sha256: part.sha256,
            disposition: .written
        )
        let canonicalKey = lock.withLock { storedSegmentKey }
        let response = IngestProtocolV3.UploadResponse(
            status: canonicalKey == nil ? .ok : .collision,
            storedSegmentKey: canonicalKey ?? prepared.submittedSegment,
            segmentOriginal: canonicalKey == nil ? nil : prepared.submittedSegment,
            fileDescriptors: [descriptor],
            meta: prepared.metadata ?? [:]
        )
        return .success(UploadSuccessInfo(response: response))
    }

    func waitForAttempts(_ count: Int, timeout: Duration = .seconds(2)) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while lock.withLock({ attemptCount < count }) && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return lock.withLock { attemptCount >= count }
    }

    func waitUntilSuspended(timeout: Duration = .seconds(2)) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !lock.withLock({ suspended }) && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return lock.withLock { suspended }
    }

    func resumeStream() {
        let continuation = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            holdFirstChunk = false
            let continuation = uploadContinuation
            uploadContinuation = nil
            return continuation
        }
        continuation?.resume()
    }

    private func pauseAtFirstChunk() async {
        await withCheckedContinuation { continuation in
            lock.withLock {
                suspended = true
                uploadContinuation = continuation
            }
        }
    }
}

private final class LifecyclePause: @unchecked Sendable {
    private let lock = NSLock()
    private var paused = false

    var value: Bool { lock.withLock { paused } }
    func set(_ paused: Bool) { lock.withLock { self.paused = paused } }
}

private struct LifecycleFixture {
    let root: URL
    let projection: BrowserContractProjection
    let clock: LifecycleClock
    let route: BrowserIntakeRouteState
    let injector: BrowserIntakeIOInjector
    let transport: LifecycleTransport
    let pause: LifecyclePause
    let owner: BrowserIntakeOwner
}

private extension LifecycleFixture {
    func updateRoute(_ resolved: ResolvedHomeBase) async {
        if case .url(let url) = resolved, let digest = owner.store.getActiveIdentityToken() {
            route.update(BrowserIntakeRouteCapability(serverURL: url, identityDigest: digest,
                pairingGeneration: 1, transportIncarnation: 1, credentialIsCurrent: { true }))
        } else {
            route.update(nil)
        }
    }
}

@Suite("BrowserSpoolLifecycle", .serialized)
struct BrowserSpoolLifecycleTests {
    @Test func staleAcceptErrorCannotFailAPublishedAndAcceptedSuccessor() async throws {
        let fixture = try fixture(syncPaused: { true })
        defer { fixture.owner.stop(); try? FileManager.default.removeItem(at: fixture.root) }
        await fixture.owner.start()
        let a = try #require(fixture.owner.store.getDestinationGeneration())
        _ = try reply(await fixture.owner.accept(bytes: batch(a, id: "81818181818181818181818181818181",
            queuedAtMs: 1_700_000_100_000), direction: "extension_to_host"))
        let barrier = LifecycleFailurePublicationGate()
        fixture.injector.setFailure { try barrier.check($0) }
        let stale = Task { await fixture.owner.accept(bytes: batch(a, id: "82828282828282828282828282828282",
            queuedAtMs: 1_700_000_100_000), direction: "extension_to_host") }
        defer { barrier.resume() }
        try #require(await barrier.waitUntilHeld())
        #expect(!fixture.owner.store.storeIsFailed())
        try fixture.owner.credentialWillChange()
        try fixture.owner.credentialDidChange(identityToken: "accept-error-b")
        let b = try #require(fixture.owner.store.getDestinationGeneration())
        let acceptedB = try fixture.owner.authority.accept(bytes: batch(b, id: "83838383838383838383838383838383",
            queuedAtMs: 1_700_000_100_000), direction: "extension_to_host")
        try #require(acceptedB["result"] as? String == "accepted")
        let periodB = try #require(acceptedB["period_id"] as? String)
        let bytesB = try Data(contentsOf: fixture.owner.store.periodFileURL(for: periodB))
        barrier.resume()
        let oldReply = await stale.value
        guard case .refusal(let refusal) = oldReply else { Issue.record("Expected a local I/O refusal"); return }
        #expect(refusal.code == "local_io")
        #expect(!fixture.owner.store.storeIsFailed())
        #expect(fixture.owner.authority.status()["failure"] == nil)
        #expect(fixture.owner.store.getDestinationGeneration() == b)
        #expect(try Data(contentsOf: fixture.owner.store.periodFileURL(for: periodB)) == bytesB)
        barrier.rearmFailure()
        _ = await fixture.owner.accept(bytes: batch(b, id: "84848484848484848484848484848484",
            queuedAtMs: 1_700_000_100_000), direction: "extension_to_host")
        #expect(fixture.owner.store.storeIsFailed())
        #expect(fixture.owner.authority.status()["capture"] as? String == "unavailable")
    }

    @Test func finalizedPayloadChecksumStillProtectsThePendingSpool() async throws {
        let fixture = try fixture(syncPaused: { true })
        defer { fixture.owner.stop(); try? FileManager.default.removeItem(at: fixture.root) }
        await fixture.owner.start()
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let accepted = try reply(await fixture.owner.accept(bytes: batch(generation,
            id: "89898989898989898989898989898989", queuedAtMs: 1_700_000_100_000), direction: "extension_to_host"))
        let periodID = try #require(accepted["period_id"] as? String)
        try fixture.owner.store.finalizePeriod(periodId: periodID, reason: "checksum", civilDate: fixture.clock.wallNow(),
            timeZone: fixture.clock.timeZone(), openReplacement: false)
        let period = try #require(fixture.owner.store.getPeriod(periodId: periodID))
        let payloadURL = fixture.owner.store.periodFileURL(for: periodID)
        try fixture.owner.store.validateFinalizedPayload(period)
        #expect(period.fileSha256 != nil)

        try Data("tampered pending payload".utf8).write(to: payloadURL)
        #expect(throws: BrowserIntakeStoreError.localIO) {
            try fixture.owner.store.validateFinalizedPayload(period)
        }
        #expect(fixture.owner.store.storeIsFailed())
        #expect(FileManager.default.fileExists(atPath: payloadURL.path))
    }

#if DEBUG || SOLSTONE_TEST_SUPPORT
    @Test func discardingARefusedBatchLeavesTheOpenOneAndItsAge() async throws {
        let fixture = try fixture(syncPaused: { true })
        defer { fixture.owner.stop(); try? FileManager.default.removeItem(at: fixture.root) }
        let store = fixture.owner.store
        await fixture.owner.start()
        let generation = try #require(store.getDestinationGeneration())
        let first = try reply(await fixture.owner.accept(bytes: batch(generation, id: "85858585858585858585858585858585", queuedAtMs: 1_700_000_100_000), direction: "extension_to_host"))
        let refusedID = try #require(first["period_id"] as? String)
        try store.finalizePeriod(periodId: refusedID, reason: "test", civilDate: fixture.clock.wallNow(), timeZone: fixture.clock.timeZone())
        fixture.clock.advance(seconds: 2)
        let second = try reply(await fixture.owner.accept(bytes: batch(generation, id: "86868686868686868686868686868686", queuedAtMs: 1_700_000_100_001), direction: "extension_to_host"))
        let openID = try #require(second["period_id"] as? String)
        try #require(openID != refusedID)
        let openBytes = try Data(contentsOf: store.periodFileURL(for: openID))
        let refusedAge = store.getEarliestHeldMs()
        #expect(refusedAge > 0)

        store.markRefused([refusedID, openID])
        #expect(store.offeredForDiscard() == [refusedID])
        fixture.injector.setFailure { point in
            if point == .sync { throw BrowserIntakeStoreError.localIO }
        }
        #expect(store.discardOffered() == .notFinished)
        fixture.injector.setFailure(nil)
        #expect(store.getEarliestHeldMs() == refusedAge)
        #expect(store.discardOffered() == .removed)
        #expect(!FileManager.default.fileExists(atPath: store.periodFileURL(for: refusedID).path))
        #expect(store.getPeriod(periodId: openID)?.state == "open")
        #expect(try Data(contentsOf: store.periodFileURL(for: openID)) == openBytes)
        #expect(store.getEarliestHeldMs() > refusedAge)
        let repeated = try reply(await fixture.owner.accept(bytes: batch(generation, id: "85858585858585858585858585858585", queuedAtMs: 1_700_000_100_000), direction: "extension_to_host"))
        #expect(repeated["result"] as? String == "duplicate")
    }

    @Test func losingTheJournalStopsOfferingRefusedPagesAtOnce() async throws {
        // Sync is paused, so no delivery pass runs to notice.
        let fixture = try fixture(syncPaused: { true })
        defer { fixture.owner.stop(); try? FileManager.default.removeItem(at: fixture.root) }
        await fixture.owner.start()
        await fixture.updateRoute(.url("http://127.0.0.1"))
        let store = fixture.owner.store
        let generation = try #require(store.getDestinationGeneration())
        let accepted = try reply(await fixture.owner.accept(bytes: batch(generation, id: "87878787878787878787878787878787", queuedAtMs: 1_700_000_100_000), direction: "extension_to_host"))
        let id = try #require(accepted["period_id"] as? String)
        try store.finalizePeriod(periodId: id, reason: "test", civilDate: fixture.clock.wallNow(), timeZone: fixture.clock.timeZone())
        store.markRefused([id])
        #expect(store.offeredForDiscard() == [id])
        await fixture.updateRoute(.held)
        try await waitUntil { store.offeredForDiscard() == [] }
        #expect(store.getPeriod(periodId: id)?.state == "finalized")
    }

    @Test @MainActor func aConfirmedDiscardReachesSettingsAndTheStatusSnapshot() async throws {
        let paired = pairing(instanceID: "browser-discard-test")
        let credentials = PairingCredentialStore(store: PairingStore(pairing: paired))
        _ = try credentials.load()
        let fixture = try fixture(token: PairingCredentialStore.identityToken(for: paired),
            pairingGeneration: credentials.pairingGeneration, syncPaused: { true })
        defer { fixture.owner.stop(); try? FileManager.default.removeItem(at: fixture.root) }
        let state = AppState.forSnapshot()
        await state.configureBrowserIntake(owner: fixture.owner, credentialStore: credentials)
        await fixture.owner.start()
        let listener = BrowserHostListener(limits: BrowserHostLimits(projection: fixture.projection),
            snapshot: state.browserHostSnapshot, updateGate: BrowserHostUpdateGate(checkForUpdates: {}))
        let socketRoot = URL(fileURLWithPath: "/private/var/tmp/sbd-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: socketRoot) }
        await listener.start(rootURL: socketRoot, owner: fixture.owner, projection: fixture.projection,
            registration: BrowserHostRegistrationReport(outcomes: [:], changedAny: false), generation: 1)
        state.browserHostListener = listener

        let store = fixture.owner.store
        let generation = try #require(store.getDestinationGeneration())
        let accepted = try reply(await fixture.owner.accept(bytes: batch(generation, id: "88888888888888888888888888888888", queuedAtMs: 1_700_000_100_000), direction: "extension_to_host"))
        let id = try #require(accepted["period_id"] as? String)
        try store.finalizePeriod(periodId: id, reason: "test", civilDate: fixture.clock.wallNow(), timeZone: fixture.clock.timeZone())
        store.markRefused([id])
        await listener.refreshSnapshot()
        #expect(state.browserHostSnapshot.value.hasRefusedPeriods)

        state.browserPendingDiscard.openSettings()
        state.refreshBrowserPendingDiscard()
        try await waitUntil { state.browserPendingDiscard.canRequestDiscard }
        state.browserPendingDiscard.requestDiscard()
        state.confirmBrowserPendingDiscard()
        try await waitUntil { state.browserPendingDiscard.showsDiscarded }
        #expect(store.getPeriod(periodId: id)?.state == "discarded")
        try await waitUntil { !state.browserHostSnapshot.value.hasRefusedPeriods }
        await listener.close(reason: .ordinaryQuit, generation: 2)
    }
#endif

    private func projection() throws -> BrowserContractProjection {
        let testFile = URL(fileURLWithPath: #filePath)
        let repository = testFile.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try BrowserContractProjection(rootURL: repository.appendingPathComponent("vendor"))
    }

    private func fixture(
        date: Date = Date(timeIntervalSince1970: 1_700_000_100),
        token: String? = "lifecycle-pairing",
        pairingGeneration: UInt64 = 1,
        transport: LifecycleTransport = LifecycleTransport(),
        syncPaused: @escaping @Sendable () async -> Bool = { false },
        intakeEnabled: Bool = true,
        existingRoot: URL? = nil
    ) throws -> LifecycleFixture {
        let root = existingRoot ?? URL(fileURLWithPath: "/private/var/tmp", isDirectory: true)
            .appendingPathComponent("browser-spool-lifecycle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let projection = try projection()
        let clock = LifecycleClock(date: date, zone: TimeZone(secondsFromGMT: 0)!)
        let route = BrowserIntakeRouteState()
        if let token {
            _ = route.update(BrowserIntakeRouteCapability(serverURL: "http://127.0.0.1:49321",
                identityDigest: BrowserIntakeStore.identityDigest(of: token), pairingGeneration: pairingGeneration,
                transportIncarnation: 1, credentialIsCurrent: { true }))
        }
        let injector = BrowserIntakeIOInjector()
        let pause = LifecyclePause()
        let isPaused = syncPaused
        let owner = try BrowserIntakeOwner.start(
            spoolRoot: root,
            projection: projection,
            credentialSnapshot: BrowserCredentialSnapshot(identityToken: token),
            clock: clock,
            transport: transport,
            routeResolver: HomeBaseURLResolver { .url("http://127.0.0.1:49321") },
            syncPaused: { await isPaused() || pause.value },
            ioInjector: injector,
            routeState: route,
            journalFingerprint: { nil },
            reportProvenDelivery: { _ in },
            intakeEnabled: intakeEnabled
        )
        return LifecycleFixture(root: root, projection: projection, clock: clock, route: route, injector: injector, transport: transport, pause: pause, owner: owner)
    }

    /// Reads the 4-byte big-endian SQLite file change counter at offset 24 of `intake.sqlite`.
    private func sqliteChangeCounter(at root: URL) throws -> UInt32 {
        let data = try Data(contentsOf: root.appendingPathComponent("intake.sqlite"))
        #expect(data.count >= 28)
        return (UInt32(data[24]) << 24) | (UInt32(data[25]) << 16) | (UInt32(data[26]) << 8) | UInt32(data[27])
    }

    private func batch(_ generation: String, id: String, queuedAtMs: UInt64, text: String = "page") -> Data {
        let escaped = text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return Data("""
        {"type":"batch","destination_generation":"\(generation)","inst":"instance-one","batch_id":"\(id)","queued_at_ms":\(queuedAtMs),"records":[{"t":"segment_start","ts":\(queuedAtMs),"ctx":"context-one","blocks":[{"id":"block-one","text":"\(escaped)"}]}]}
        """.utf8)
    }

    private func multiBlockBatch(_ generation: String, id: String, queuedAtMs: UInt64) -> Data {
        let text = String(repeating: "x", count: 2_000)
        return Data("""
        {"type":"batch","destination_generation":"\(generation)","inst":"instance-one","batch_id":"\(id)","queued_at_ms":\(queuedAtMs),"records":[{"t":"segment_start","ts":\(queuedAtMs),"ctx":"context-one","blocks":[{"id":"block-one","text":"\(text)"},{"id":"block-two","text":"\(text)"},{"id":"block-three","text":"\(text)"}]}]}
        """.utf8)
    }

    private func reply(_ result: BrowserIntakeAcceptResult) throws -> [String: Any] {
        guard case .message(let bytes) = result else {
            if case .refusal(let refusal) = result { throw LifecycleInjectedFailure.unexpectedRefusal(refusal.code) }
            throw LifecycleInjectedFailure.injected
        }
        return try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    }

    private func waitForPeriodState(_ fixture: LifecycleFixture, periodId: String, state: String) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            if fixture.owner.store.getPeriod(periodId: periodId)?.state == state { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return fixture.owner.store.getPeriod(periodId: periodId)?.state == state
    }

    private func waitForDurableAck(_ fixture: LifecycleFixture, periodId: String) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            if fixture.owner.store.getPeriod(periodId: periodId)?.ackDurable == true { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return fixture.owner.store.getPeriod(periodId: periodId)?.ackDurable == true
    }

    private func matchingListing(
        _ binding: BrowserIngestAck,
        key: String? = nil,
        segment: String? = nil
    ) -> IngestProtocolV3.SegmentsDay {
        let file = IngestProtocolV3.ReadFile(
            name: binding.filename,
            size: binding.size,
            sha256: binding.sha256,
            status: .present
        )
        let item = IngestProtocolV3.SegmentsItem(
            key: key ?? binding.canonicalKey ?? "",
            files: [file],
            originalKey: binding.requestedSegment,
            segment: segment ?? binding.requestedSegment,
            stream: "browser-stream"
        )
        return IngestProtocolV3.SegmentsDay(total: 1, items: [item])
    }

    private func decodedState(_ status: [String: Any], projection: BrowserContractProjection) throws -> BrowserDecodedState {
        let message = try BrowserPayloadDecoder.validatedHostMessage(status, projection: projection)
        let bytes = BrowserPayloadDecoder.encodeHostToExtension(message)
        guard case .accept(.state(let state)) = BrowserPayloadDecoder.decode(
            bytes: bytes,
            direction: "host_to_extension",
            projection: projection
        ) else {
            throw LifecycleInjectedFailure.injected
        }
        return state
    }

    private func waitForDeliveryState(_ fixture: LifecycleFixture, state: String) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            if fixture.owner.authority.status()["delivery"] as? String == state { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return fixture.owner.authority.status()["delivery"] as? String == state
    }

    private func verifyFailedSecondBatch(_ point: BrowserIntakeIOPoint, index: Int) async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        fixture.pause.set(true)
        await fixture.owner.start()
        await fixture.clock.waitUntilSleeping()
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let firstId = String(format: "%032x", index * 2 + 1)
        let secondId = String(format: "%032x", index * 2 + 2)
        let first = try reply(await fixture.owner.accept(
            bytes: batch(generation, id: firstId, queuedAtMs: 1_700_000_100_000, text: "A"),
            direction: "extension_to_host"
        ))
        #expect(first["result"] as? String == "accepted")
        let periodId = try #require(first["period_id"] as? String)
        let fileURL = fixture.owner.store.periodFileURL(for: periodId)
        let firstBytes = try Data(contentsOf: fileURL)
        let calls = Counter()
        fixture.injector.setFailure { candidate in
            if candidate == point && calls.increment() == 1 { throw LifecycleInjectedFailure.injected }
        }
        let second = await fixture.owner.accept(
            bytes: batch(generation, id: secondId, queuedAtMs: 1_700_000_100_001, text: "B"),
            direction: "extension_to_host"
        )
        fixture.injector.setFailure(nil)
        #expect(calls.current >= 1)
        if case .message(let bytes) = second {
            let response = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            #expect(response["result"] as? String != "accepted")
        } else if case .refusal(let refusal) = second {
            #expect(refusal.code == "local_io")
        }
        #expect(try Data(contentsOf: fileURL) == firstBytes)

        fixture.clock.advance(seconds: 301)
        #expect(await waitForPeriodState(fixture, periodId: periodId, state: "finalized"))
        #expect(try Data(contentsOf: fileURL) == firstBytes)
        #expect(fixture.owner.store.getPeriod(periodId: periodId)?.committedLength == firstBytes.count)
        #expect(fixture.owner.store.getAllFinalizedPeriods().map(\.periodId) == [periodId])
        fixture.owner.stop()
    }

    private func verifyInvalidLegacyBinding(_ variant: Int) async throws {
        let transport = LifecycleTransport()
        let fixture = try fixture(transport: transport)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        fixture.pause.set(true)
        await fixture.owner.start()
        await fixture.clock.waitUntilSleeping()
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let accepted = try reply(await fixture.owner.accept(
            bytes: batch(generation, id: String(format: "%032x", 0x300 + variant), queuedAtMs: 1_700_000_100_000),
            direction: "extension_to_host"
        ))
        let periodId = try #require(accepted["period_id"] as? String)
        fixture.clock.advance(seconds: 301)
        #expect(await waitForPeriodState(fixture, periodId: periodId, state: "finalized"))
        let period = try #require(fixture.owner.store.getPeriod(periodId: periodId))
        var ack = BrowserIngestAck(
            generation: try #require(fixture.owner.store.getDestinationGeneration()),
            source: "browser",
            periodId: period.periodId,
            filename: "browser_pages.jsonl",
            sha256: try #require(period.fileSha256),
            size: UInt64(period.committedLength),
            metadata: nil,
            requestedDay: try #require(period.requestedDay),
            requestedSegment: try #require(period.requestedSegment),
            canonicalKey: period.requestedSegment ?? "",
            status: .ok
        )
        switch variant {
        case 0:
            ack = BrowserIngestAck(generation: "wrong-generation", source: ack.source, periodId: ack.periodId, filename: ack.filename, sha256: ack.sha256, size: ack.size, metadata: ack.metadata, requestedDay: ack.requestedDay, requestedSegment: ack.requestedSegment, canonicalKey: ack.canonicalKey, status: ack.status)
        case 1:
            ack = BrowserIngestAck(generation: ack.generation, source: "media", periodId: ack.periodId, filename: ack.filename, sha256: ack.sha256, size: ack.size, metadata: ack.metadata, requestedDay: ack.requestedDay, requestedSegment: ack.requestedSegment, canonicalKey: ack.canonicalKey, status: ack.status)
        case 2:
            ack = BrowserIngestAck(generation: ack.generation, source: ack.source, periodId: "missing-period", filename: ack.filename, sha256: ack.sha256, size: ack.size, metadata: ack.metadata, requestedDay: ack.requestedDay, requestedSegment: ack.requestedSegment, canonicalKey: ack.canonicalKey, status: ack.status)
        case 3:
            ack = BrowserIngestAck(generation: ack.generation, source: ack.source, periodId: ack.periodId, filename: ack.filename, sha256: ack.sha256, size: ack.size, metadata: ack.metadata, requestedDay: "2000-01-01", requestedSegment: ack.requestedSegment, canonicalKey: ack.canonicalKey, status: ack.status)
        case 4:
            ack = BrowserIngestAck(generation: ack.generation, source: ack.source, periodId: ack.periodId, filename: "other.jsonl", sha256: ack.sha256, size: ack.size, metadata: ack.metadata, requestedDay: ack.requestedDay, requestedSegment: ack.requestedSegment, canonicalKey: ack.canonicalKey, status: ack.status)
        case 5:
            ack = BrowserIngestAck(generation: ack.generation, source: ack.source, periodId: ack.periodId, filename: ack.filename, sha256: ack.sha256, size: ack.size + 1, metadata: ack.metadata, requestedDay: ack.requestedDay, requestedSegment: ack.requestedSegment, canonicalKey: ack.canonicalKey, status: ack.status)
        default:
            ack = BrowserIngestAck(generation: ack.generation, source: ack.source, periodId: ack.periodId, filename: ack.filename, sha256: String(repeating: "0", count: 64), size: ack.size, metadata: ack.metadata, requestedDay: ack.requestedDay, requestedSegment: ack.requestedSegment, canonicalKey: ack.canonicalKey, status: ack.status)
        }
        let fileURL = fixture.owner.store.periodFileURL(for: periodId)
        let ackURL = BrowserIngestAckStore.ackURL(periodDirectory: fileURL.deletingLastPathComponent())
        try BrowserIngestAckStore.write(ack, to: ackURL, ioInjector: fixture.injector)
        // The upload fails, so a second pass (one the owner queued while paused can start
        // after the unpause) would upload again. Pause from inside the first delivery.
        let pause = fixture.pause
        fixture.injector.setFailure { point in
            if point == .size { pause.set(true) }
        }
        await fixture.updateRoute(.held)
        fixture.pause.set(false)
        await fixture.updateRoute(.url("http://127.0.0.1:49321"))
        #expect(await fixture.transport.waitForAttempts(1))
        #expect(fixture.transport.attempts == 1)
        #expect(FileManager.default.fileExists(atPath: fileURL.path))
        fixture.owner.stop()
    }

    @Test func ownerOwnsBoundaryWakePauseAndStop() async throws {
        let transport = LifecycleTransport()
        let fixture = try fixture(transport: transport)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        await fixture.owner.start()
        await fixture.clock.waitUntilSleeping()
        let sleepCount = fixture.clock.sleepCount()
        await fixture.owner.start()
        try await Task.sleep(for: .milliseconds(20))
        #expect(fixture.clock.sleepCount() == sleepCount)

        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        fixture.owner.authority.setPaused(true)
        let accepted = try await reply(fixture.owner.accept(
            bytes: batch(generation, id: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", queuedAtMs: 1_700_000_100_000),
            direction: "extension_to_host"
        ))
        #expect(accepted["result"] as? String == "accepted")
        fixture.owner.authority.setPaused(false)

        // This transport fails every upload. A delivery pass the owner started earlier
        // can still be running when the boundary finalizes the period, so it uploads the
        // period and the pass queued behind it retries the failed upload. Pause sync from
        // inside the first upload so nothing after it can upload until the unpause below.
        let pause = fixture.pause
        transport.setAttemptStarted { pause.set(true) }
        fixture.clock.advance(seconds: 301)
        #expect(await transport.waitForAttempts(1))
        transport.setAttemptStarted(nil)
        #expect(transport.sources.first == "browser")
        #expect(fixture.owner.store.getAllFinalizedPeriods().count == 1)
        #expect(fixture.owner.store.storeIsFailed() == false)

        await fixture.owner.scheduleDelivery()
        try await Task.sleep(for: .milliseconds(100))
        #expect(transport.attempts == 1)
        await MainActor.run {
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(transport.attempts == 1)
        await fixture.updateRoute(.held)
        let generationAfterDisconnect = fixture.owner.store.getDestinationGeneration()
        await fixture.updateRoute(.url("http://127.0.0.1:49321"))
        try await Task.sleep(for: .milliseconds(100))
        #expect(transport.attempts == 1)
        fixture.pause.set(false)
        await MainActor.run {
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        }
        #expect(await transport.waitForAttempts(2))
        #expect(generationAfterDisconnect == generation)
        #expect(transport.maxConcurrent == 1)

        fixture.owner.stop()
        let stopped = await fixture.owner.accept(
            bytes: batch(generation, id: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", queuedAtMs: 1_700_000_401_000),
            direction: "extension_to_host"
        )
        guard case .refusal(let refusal) = stopped else { Issue.record("stopped owner accepted a batch"); return }
        #expect(refusal.code == "intake_off")
        await fixture.owner.start()
        #expect(fixture.owner.store.storeIsFailed() == false)
    }

    @Test @MainActor func leasedUploadFinishesWithCapturedRouteAfterReplacement() async throws {
        let transport = LifecycleTransport()
        transport.setFirstOutcomeSuccessThenFail()
        transport.suspendAfterFirstChunk()
        let fixture = try fixture(transport: transport)
        defer { fixture.owner.stop(); try? FileManager.default.removeItem(at: fixture.root) }
        await fixture.owner.start()
        await fixture.clock.waitUntilSleeping()

        let oldGeneration = try #require(fixture.owner.store.getDestinationGeneration())
        let accepted = try await reply(fixture.owner.accept(bytes: multiBlockBatch(oldGeneration,
            id: "cccccccccccccccccccccccccccccccc", queuedAtMs: 1_700_000_100_000), direction: "extension_to_host"))
        let periodID = try #require(accepted["period_id"] as? String)
        let payload = fixture.owner.store.periodFileURL(for: periodID)
        let original = try Data(contentsOf: payload)
        fixture.clock.advance(seconds: 301)
        #expect(await transport.waitUntilSuspended())

        try fixture.owner.credentialWillChange()
        try fixture.owner.credentialDidChange(identityToken: "replacement-pairing")
        await fixture.updateRoute(.url("http://127.0.0.1:49321"))
        #expect(fixture.owner.store.getDestinationGeneration() != oldGeneration)
        transport.resumeStream()
        // The journal accepted the bytes on the captured route, but that route was
        // replaced while they were in flight: its answer binds no receipt and
        // releases nothing. The next attempt goes out on the new route.
        await fixture.updateRoute(.held)
        await fixture.updateRoute(.url("http://127.0.0.1:49321"))
        #expect(await transport.waitForAttempts(2))
        try await Task.sleep(for: .milliseconds(80))
        #expect(try fixture.owner.store.storedDeliveryBinding(periodId: periodID) == nil)
        #expect(try Data(contentsOf: payload) == original)
        #expect(fixture.owner.store.getPeriod(periodId: periodID)?.state == "finalized")

        transport.setOutcomeSuccess(true)
        await fixture.updateRoute(.held)
        await fixture.updateRoute(.url("http://127.0.0.1:49321"))
        #expect(await waitForPeriodState(fixture, periodId: periodID, state: "delivered"))
        let binding = try #require(try fixture.owner.store.storedDeliveryBinding(periodId: periodID))
        #expect(binding.identityDigest == BrowserIntakeStore.identityDigest(of: "replacement-pairing"))
        #expect(Set(transport.hashes).count == 1)
        #expect(FileManager.default.fileExists(atPath: payload.path) == false)
        fixture.owner.stop()
    }
    @Test func timezoneNotificationFinalizesWithChangedCivilDay() async throws {
        let transport = LifecycleTransport()
        let fixture = try fixture(transport: transport)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        await fixture.owner.start()
        #expect(await fixture.clock.waitForSleepCount(1))
        fixture.clock.setTimeZone(TimeZone(secondsFromGMT: 14 * 60 * 60)!)
        NotificationCenter.default.post(name: .NSSystemTimeZoneDidChange, object: nil)
        #expect(await fixture.clock.waitForSleepCount(2))

        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let accepted = try await reply(fixture.owner.accept(
            bytes: batch(generation, id: "cdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd", queuedAtMs: 1_700_000_100_000),
            direction: "extension_to_host"
        ))
        #expect(accepted["result"] as? String == "accepted")
        fixture.clock.advance(seconds: 301)
        #expect(await transport.waitForAttempts(1))
        #expect(fixture.owner.store.getAllFinalizedPeriods().first?.requestedDay == "20231115")
        fixture.owner.stop()
    }

    @Test func civilMidnightBoundaryKeysThePeriodByTheDayItStarted() async throws {
        let transport = LifecycleTransport()
        let fixture = try fixture(date: Date(timeIntervalSince1970: 1_700_006_200), transport: transport)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        await fixture.owner.start()
        #expect(await fixture.clock.waitForSleepCount(1))
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let accepted = try reply(await fixture.owner.accept(
            bytes: batch(generation, id: "abababababababababababababababab", queuedAtMs: 1_700_006_200_000),
            direction: "extension_to_host"
        ))
        #expect(accepted["result"] as? String == "accepted")
        fixture.clock.advance(seconds: 201)
        #expect(await transport.waitForAttempts(1))
        // Opened at 23:56:40 and rotated at midnight: the key is the period's
        // own start on the old day, and it ends at the window's close.
        let sealed = fixture.owner.store.getAllFinalizedPeriods().first
        #expect(sealed?.requestedDay == "20231114")
        let parts = try #require(sealed?.requestedSegment).split(separator: "_")
        #expect(parts.first == "235640")
        #expect((parts.last.flatMap { Int($0) } ?? .max) <= 200)
        #expect(fixture.owner.store.storeIsFailed() == false)
        fixture.owner.stop()
    }

    @Test func staleResolvedRouteSendsNoBytes() async throws {
        let transport = LifecycleTransport()
        transport.setOutcomeSuccess(true)
        let fixture = try fixture(transport: transport)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        await fixture.owner.start()
        #expect(await fixture.clock.waitForSleepCount(1))
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let accepted = try reply(await fixture.owner.accept(
            bytes: batch(generation, id: "abababababababababababababababac", queuedAtMs: 1_700_000_100_000),
            direction: "extension_to_host"
        ))
        await fixture.updateRoute(.url("http://127.0.0.1:49999"))
        fixture.clock.advance(seconds: 301)
        try await Task.sleep(for: .milliseconds(100))
        #expect(transport.attempts == 0)
        #expect(transport.bytesSent == 0)
        #expect(transport.sources.isEmpty)

        await fixture.updateRoute(.url("http://127.0.0.1:49321"))
        #expect(await transport.waitForAttempts(1))
        #expect(fixture.owner.store.getDestinationGeneration() == generation)
        #expect(accepted["result"] as? String == "accepted")
        fixture.owner.stop()
    }

    @Test @MainActor func stoppedOwnerRejectsLateUploadCompletion() async throws {
        let transport = LifecycleTransport()
        transport.setOutcomeSuccess(true)
        transport.suspendAfterFirstChunk()
        let fixture = try fixture(transport: transport)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        await fixture.owner.start()
        await fixture.clock.waitUntilSleeping()
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let accepted = try await reply(fixture.owner.accept(
            bytes: batch(generation, id: "dededededededededededededededede", queuedAtMs: 1_700_000_100_000),
            direction: "extension_to_host"
        ))
        let periodId = try #require(accepted["period_id"] as? String)
        fixture.clock.advance(seconds: 301)
        #expect(await transport.waitUntilSuspended())
        let bytesBeforeStop = transport.bytesSent
        #expect(fixture.owner.store.getOpenPeriodId() != nil)
        let stopStartedAt = ContinuousClock.now
        fixture.owner.stop()
        #expect(ContinuousClock.now - stopStartedAt < .seconds(1))
        #expect(fixture.owner.store.getOpenPeriodId() == nil)
        transport.resumeStream()
        try await Task.sleep(for: .milliseconds(80))
        #expect(transport.bytesSent == bytesBeforeStop)
        let ackURL = BrowserIngestAckStore.ackURL(
            periodDirectory: fixture.owner.store.periodFileURL(for: periodId).deletingLastPathComponent()
        )
        #expect(FileManager.default.fileExists(atPath: ackURL.path) == false)
        #expect(FileManager.default.fileExists(atPath: fixture.owner.store.periodFileURL(for: periodId).path))
    }

    @Test @MainActor func synchronousStopFinalizesTheOpenPeriodBeforeReturning() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        await fixture.owner.start()
        await fixture.clock.waitUntilSleeping()
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let accepted = try reply(await fixture.owner.accept(
            bytes: batch(generation, id: "26262626262626262626262626262626", queuedAtMs: 1_700_000_100_000),
            direction: "extension_to_host"
        ))
        let periodId = try #require(accepted["period_id"] as? String)
        let payload = fixture.owner.store.periodFileURL(for: periodId)
        #expect(fixture.owner.store.getOpenPeriodId() == periodId)

        fixture.owner.stop()
        let stored = try #require(fixture.owner.store.getPeriod(periodId: periodId))
        #expect(stored.state == "finalized")
        #expect(fixture.owner.store.getOpenPeriodId() == nil)
        #expect(stored.requestedDay != nil)
        #expect(stored.requestedSegment != nil)
        #expect(FileManager.default.fileExists(atPath: payload.path))
    }

    @Test @MainActor func failedUpdateRecoversCaptureIndependentlyOfBrowserCredentials() async throws {
        for fails in [true, false] {
            let paired = pairing(instanceID: "resume")
            let store = PairingStore(pairing: paired, loadError: fails ? LifecycleInjectedFailure.injected : nil)
            let credentials = PairingCredentialStore(store: store)
            let fixture = try fixture(token: PairingCredentialStore.identityToken(for: paired))
            defer { fixture.owner.stop(); try? FileManager.default.removeItem(at: fixture.root) }
            var loads = 0
            try await SyncStatusUnificationTests().checkUpdateDelivery(paused: false) { state in
                await state.configureBrowserIntake(owner: fixture.owner, credentialStore: credentials)
                await fixture.owner.start()
            } prepared: {
                #expect(!fixture.owner.authority.isAdmissionOpen())
                loads = store.loadCount
            } recovered: {
                #expect(store.loadCount > loads)
                #expect(fixture.owner.authority.isAdmissionOpen() == !fails)
            }
        }
    }

    @Test @MainActor func failedUpdateKeepsTheLatestBrowserPause() async throws {
        let fixture = try fixture()
        defer { fixture.owner.stop(); try? FileManager.default.removeItem(at: fixture.root) }
        let owner = fixture.owner
        let snapshot = BrowserCredentialSnapshot(identityToken: "lifecycle-pairing")
        await owner.start()
        for paused in [true, false] {
            await owner.stopAndDrain()
            await owner.resumeAfterFailedUpdate(credentialSnapshot: snapshot, isCurrent: { false })
            #expect(!owner.authority.isAdmissionOpen())
            await owner.resumeAfterFailedUpdate(credentialSnapshot: snapshot) {
                owner.authority.setPaused(paused)
                return true
            }
            #expect(owner.authority.isAdmissionOpen())
            #expect(owner.authority.isPaused == paused)
            #expect(owner.store.isPaused == paused)
        }
    }

    @Test @MainActor func failedUpdateDrainsLateReaderBeforeResumingTheSameOwner() async throws {
        let paired = pairing(instanceID: "browser-update-test")
        let credentials = PairingCredentialStore(store: PairingStore(pairing: paired))
        _ = try credentials.load()
        let transport = LifecycleTransport()
        transport.setOutcomeSuccess(true)
        transport.suspendAfterFirstChunk()
        let fixture = try fixture(token: PairingCredentialStore.identityToken(for: paired),
            pairingGeneration: credentials.pairingGeneration, transport: transport)
        defer { fixture.owner.stop(); try? FileManager.default.removeItem(at: fixture.root) }
        let state = AppState.forSnapshot()
        await state.configureBrowserIntake(owner: fixture.owner, credentialStore: credentials)
        await fixture.owner.start()
        await fixture.clock.waitUntilSleeping()
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let accepted = try reply(await fixture.owner.accept(bytes: batch(generation,
            id: "41414141414141414141414141414141", queuedAtMs: 1_700_000_100_000), direction: "extension_to_host"))
        let periodId = try #require(accepted["period_id"] as? String)
        fixture.clock.advance(seconds: 301)
        #expect(await transport.waitUntilSuspended())
        fixture.owner.stop()
        let stoppedBytes = transport.bytesSent
        let resumedZone = TimeZone(secondsFromGMT: -6 * 3600)!
        fixture.clock.setTimeZone(resumedZone)
        let recovery = Task {
            await fixture.owner.resumeAfterFailedUpdate(
                credentialSnapshot: BrowserCredentialSnapshot(identityToken: PairingCredentialStore.identityToken(for: paired)),
                isCurrent: { true }
            )
        }
        await Task.yield()
        #expect(!fixture.owner.authority.isAdmissionOpen())
        #expect(fixture.owner.store.getPeriod(periodId: periodId)?.state == "finalized")
        transport.resumeStream()
        await recovery.value
        #expect(state.browserIntakeStore === fixture.owner.store)
        #expect(fixture.owner.store.getDestinationGeneration() == generation)
        #expect(fixture.owner.authority.isAdmissionOpen())
        #expect(await waitForDurableAck(fixture, periodId: periodId))
        #expect(transport.maxConcurrent == 1)
        #expect(transport.bytesSent > stoppedBytes)
        let next = try reply(await fixture.owner.accept(bytes: batch(generation,
            id: "44444444444444444444444444444444", queuedAtMs: 1_700_000_401_000), direction: "extension_to_host"))
        let nextPeriod = try #require(next["period_id"] as? String)
        fixture.owner.stop()
        #expect(fixture.owner.store.getPeriod(periodId: nextPeriod)?.finalizeTimeZone == resumedZone.identifier)
    }

    @Test @MainActor func settingsSyncResumeDeliversHeldBrowserDataWithoutANewBatch() async throws {
        let state = AppState.forSnapshot(config: AppConfig(syncPaused: true))
        state.configSaver = { _ in }
        let paired = pairing(instanceID: "browser-settings-test")
        let credentials = PairingCredentialStore(store: PairingStore(pairing: paired))
        _ = try credentials.load()
        let transport = LifecycleTransport()
        transport.setOutcomeSuccess(true)
        let fixture = try fixture(token: PairingCredentialStore.identityToken(for: paired),
            pairingGeneration: credentials.pairingGeneration, transport: transport,
            syncPaused: { await MainActor.run { state.config.syncPaused } })
        defer { fixture.owner.stop(); try? FileManager.default.removeItem(at: fixture.root) }
        await state.configureBrowserIntake(owner: fixture.owner, credentialStore: credentials)
        await fixture.owner.start()
        await fixture.clock.waitUntilSleeping()
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let accepted = try reply(await fixture.owner.accept(bytes: batch(generation,
            id: "42424242424242424242424242424242", queuedAtMs: 1_700_000_100_000), direction: "extension_to_host"))
        let periodId = try #require(accepted["period_id"] as? String)
        fixture.clock.advance(seconds: 301)
        #expect(await waitForPeriodState(fixture, periodId: periodId, state: "finalized"))
        #expect(transport.attempts == 0)
        var config = state.config
        config.syncPaused = false
        state.updateConfig(config)
        #expect(await waitForDurableAck(fixture, periodId: periodId))
        #expect(transport.attempts == 1)
    }

    @Test func stopUsesTrackedZoneEvenBeforeItsNotificationArrives() async throws {
        let fixture = try fixture(date: Date(timeIntervalSince1970: 1_700_006_500))
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        await fixture.owner.start()
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let accepted = try reply(await fixture.owner.accept(bytes: batch(generation,
            id: "43434343434343434343434343434343", queuedAtMs: 1_700_006_500_000), direction: "extension_to_host"))
        let periodId = try #require(accepted["period_id"] as? String)
        fixture.clock.setTimeZone(TimeZone(secondsFromGMT: -12 * 3600)!)
        fixture.clock.setWallDate(Date(timeIntervalSince1970: -1))
        fixture.owner.stop()
        let period = try #require(fixture.owner.store.getPeriod(periodId: periodId))
        #expect(period.state == "finalized")
        #expect(period.finalizeTimeZone == "GMT")
        // Keyed by the period's start in the tracked zone; the rolled-back
        // wall clock at stop does not relabel it.
        #expect(period.requestedDay == "20231115")
    }

    @Test func failedCommittedLengthReadNeverTruncatesToZero() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        await fixture.owner.start()
        await fixture.clock.waitUntilSleeping()
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let original = try reply(await fixture.owner.accept(
            bytes: batch(generation, id: "dddddddddddddddddddddddddddddddd", queuedAtMs: 1_700_000_100_000),
            direction: "extension_to_host"
        ))
        #expect(original["result"] as? String == "accepted")
        let periodId = try #require(original["period_id"] as? String)
        let fileURL = fixture.owner.store.periodFileURL(for: periodId)
        let originalBytes = try Data(contentsOf: fileURL)

        let reads = Counter()
        fixture.injector.setFailure { point in
            guard point == .read else { return }
            let count = reads.increment()
            if count == 4 { throw LifecycleInjectedFailure.injected }
        }
        let result = try reply(await fixture.owner.accept(
            bytes: batch(generation, id: "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee", queuedAtMs: 1_700_000_100_000, text: "second"),
            direction: "extension_to_host"
        ))
        fixture.injector.setFailure(nil)
        #expect(result["result"] as? String == "rejected")
        #expect(try Data(contentsOf: fileURL) == originalBytes)
        fixture.owner.stop()
    }

    @Test func injectedMutationFailuresKeepOnlyThePreviouslyAcceptedPrefix() async throws {
        for (index, point) in [BrowserIntakeIOPoint.bind, .step, .begin, .write, .sync, .commit].enumerated() {
            try await verifyFailedSecondBatch(point, index: index + 1)
        }
    }

    @Test func callerIdleRestartMustAnswerValidHello() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        await fixture.owner.start()
        #expect(await fixture.clock.waitForSleepCount(1))
        let hello = Data(#"{"type":"hello","protocol":1,"version":"1.0.0","brand":"chrome","inst":"desktop_inst_1"}"#.utf8)
        let initialHello = try reply(await fixture.owner.accept(bytes: hello, direction: "extension_to_host"))
        #expect(initialHello["type"] as? String == "hello_ack")
        let emptyPeriod = try #require(fixture.owner.store.getOpenPeriodId())
        let emptyFile = fixture.owner.store.periodFileURL(for: emptyPeriod)
        #expect(try Data(contentsOf: emptyFile).isEmpty)

        fixture.clock.advance(seconds: 301)
        #expect(await fixture.clock.waitForSleepCount(2))
        #expect(fixture.owner.store.getPeriod(periodId: emptyPeriod) == nil)
        #expect(FileManager.default.fileExists(atPath: emptyFile.path) == false)
        #expect(fixture.owner.store.getAllFinalizedPeriods().isEmpty)
        #expect(fixture.owner.store.storeIsFailed() == false)
        fixture.owner.stop()

        let restarted = try BrowserIntakeOwner.start(
            spoolRoot: fixture.root,
            projection: fixture.projection,
            credentialSnapshot: BrowserCredentialSnapshot(identityToken: "lifecycle-pairing"),
            clock: fixture.clock,
            transport: fixture.transport,
            routeResolver: HomeBaseURLResolver { .held },
            ioInjector: fixture.injector,
            journalFingerprint: { nil },
            reportProvenDelivery: { _ in }
        )
        await restarted.start()
        #expect(restarted.store.storeIsFailed() == false)
        #expect(restarted.store.getAllFinalizedPeriods().allSatisfy {
            FileManager.default.fileExists(atPath: restarted.store.periodFileURL(for: $0.periodId).path)
        })
        let result = await restarted.accept(bytes: hello, direction: "extension_to_host")
        var returnedHello = false
        switch result {
        case .message(let bytes):
            let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any]
            returnedHello = object?["type"] as? String == "hello_ack"
            print("CALLER_IDLE_PROBE hello=message validHello=\(returnedHello)")
        case .refusal(let refusal):
            print("CALLER_IDLE_PROBE hello=refusal code=\(refusal.code)")
        }
        #expect(returnedHello)
        restarted.stop()
    }

    @Test(arguments: [false, true]) func finalizingIntentRecoversWithItsStoredCivilContext(afterSync: Bool) async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        await fixture.owner.start()
        await fixture.clock.waitUntilSleeping()
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let accepted = try reply(await fixture.owner.accept(
            bytes: batch(generation, id: "21212121212121212121212121212121", queuedAtMs: 1_700_000_100_000),
            direction: "extension_to_host"
        ))
        let periodId = try #require(accepted["period_id"] as? String)
        if afterSync {
            fixture.owner.store.crashPoint = .afterFinalizeSync
        } else {
            fixture.injector.setFailure { point in
                if point == .finalizePublication { throw LifecycleInjectedFailure.injected }
            }
        }
        fixture.clock.advance(seconds: 301)
        let deadline = ContinuousClock.now + .seconds(3)
        while fixture.owner.store.getPeriod(periodId: periodId)?.state != "finalizing", ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let intent = try #require(fixture.owner.store.getPeriod(periodId: periodId))
        #expect(intent.state == "finalizing")
        let storedDay = try #require(intent.requestedDay)
        let storedSegment = try #require(intent.requestedSegment)
        let storedZone = try #require(intent.finalizeTimeZone)
        #expect(storedZone == "GMT")
        fixture.owner.stop()
        fixture.owner.store.crashPoint = .none
        fixture.injector.setFailure(nil)
        fixture.clock.setTimeZone(TimeZone(secondsFromGMT: -7 * 60 * 60)!)
        fixture.clock.setWallDate(fixture.clock.wallNow().addingTimeInterval(86_400))

        let recovered = try BrowserIntakeOwner.start(
            spoolRoot: fixture.root,
            projection: fixture.projection,
            credentialSnapshot: BrowserCredentialSnapshot(identityToken: "lifecycle-pairing"),
            clock: fixture.clock,
            transport: fixture.transport,
            routeResolver: HomeBaseURLResolver { .held },
            ioInjector: fixture.injector,
            journalFingerprint: { nil },
            reportProvenDelivery: { _ in }
        )
        await recovered.start()
        let published = try #require(recovered.store.getPeriod(periodId: periodId))
        #expect(published.state == "finalized")
        #expect(published.requestedDay == storedDay)
        #expect(published.requestedSegment == storedSegment)
        #expect(published.finalizeTimeZone == storedZone)
        #expect(recovered.store.storeIsFailed() == false)
        recovered.stop()
    }

    @Test func uniqueFreshPostCustodyReleasesPayloadAndRetryConverges() async throws {
        let transport = LifecycleTransport()
        transport.setOutcomeSuccess(true)
        let fixture = try fixture(transport: transport)
        defer { fixture.owner.stop(); try? FileManager.default.removeItem(at: fixture.root) }
        fixture.pause.set(true)
        await fixture.owner.start()
        await fixture.clock.waitUntilSleeping()
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let accepted = try reply(await fixture.owner.accept(
            bytes: batch(generation, id: "20202020202020202020202020202020", queuedAtMs: 1_700_000_100_000),
            direction: "extension_to_host"
        ))
        let periodID = try #require(accepted["period_id"] as? String)
        let payloadURL = fixture.owner.store.periodFileURL(for: periodID)
        fixture.clock.advance(seconds: 301)
        #expect(await waitForPeriodState(fixture, periodId: periodID, state: "finalized"))

        fixture.pause.set(false)
        await fixture.owner.planner.planAndUpload()

        #expect(await waitForPeriodState(fixture, periodId: periodID, state: "delivered"))
        #expect(fixture.owner.store.getPeriod(periodId: periodID)?.ackDurable == true)
        #expect(!FileManager.default.fileExists(atPath: payloadURL.path))
        #expect(transport.attempts == 1)
        await fixture.owner.planner.planAndUpload()
        #expect(transport.attempts == 1)
    }

    @Test func uniqueCoordinateFreeListingReconcilesCustodyAfterLocalReleaseFailure() async throws {
        let transport = LifecycleTransport()
        transport.setOutcomeSuccess(true)
        let fixture = try fixture(transport: transport)
        defer { fixture.owner.stop(); try? FileManager.default.removeItem(at: fixture.root) }
        fixture.pause.set(true)
        await fixture.owner.start()
        await fixture.clock.waitUntilSleeping()
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let accepted = try reply(await fixture.owner.accept(
            bytes: batch(generation, id: "21212121212121212121212121212121", queuedAtMs: 1_700_000_100_000),
            direction: "extension_to_host"
        ))
        let periodID = try #require(accepted["period_id"] as? String)
        let payloadURL = fixture.owner.store.periodFileURL(for: periodID)
        fixture.clock.advance(seconds: 301)
        #expect(await waitForPeriodState(fixture, periodId: periodID, state: "finalized"))

        let proofCalls = Counter()
        fixture.injector.setFailure { point in
            if point == .proof && proofCalls.increment() == 2 { throw LifecycleInjectedFailure.injected }
        }
        fixture.pause.set(false)
        await fixture.owner.planner.planAndUpload()
        #expect(await waitForDurableAck(fixture, periodId: periodID))
        #expect(fixture.owner.store.getPeriod(periodId: periodID)?.state == "finalized")
        #expect(FileManager.default.fileExists(atPath: payloadURL.path))
        let ack = try #require(fixture.owner.store.storedDeliveryBinding(periodId: periodID)?.ack)
        let ordinaryEntry = IngestProtocolV3.SegmentsItem(
            key: try #require(ack.canonicalKey),
            files: [IngestProtocolV3.ReadFile(
                name: ack.filename,
                size: ack.size,
                sha256: ack.sha256,
                status: .present
            )]
        )
        transport.setDayListing(IngestProtocolV3.SegmentsDay(total: 1, items: [ordinaryEntry]))
        fixture.injector.setFailure(nil)

        await fixture.owner.planner.planAndUpload()

        #expect(fixture.owner.store.getPeriod(periodId: periodID)?.state == "delivered")
        #expect(!FileManager.default.fileExists(atPath: payloadURL.path))
        #expect(transport.attempts == 1)
        await fixture.owner.planner.planAndUpload()
        #expect(transport.attempts == 1)
    }

    @Test func ackReconciliationRequiresCanonicalKeyAndEveryBindingField() async throws {
        let transport = LifecycleTransport()
        transport.setOutcomeSuccess(true)
        transport.setStoredSegmentKey("canonical-browser-segment")
        let fixture = try fixture(transport: transport)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        fixture.pause.set(true)
        await fixture.owner.start()
        await fixture.clock.waitUntilSleeping()
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let accepted = try reply(await fixture.owner.accept(
            bytes: batch(generation, id: "22222222222222222222222222222222", queuedAtMs: 1_700_000_100_000),
            direction: "extension_to_host"
        ))
        let periodId = try #require(accepted["period_id"] as? String)
        fixture.clock.advance(seconds: 301)
        #expect(await waitForPeriodState(fixture, periodId: periodId, state: "finalized"))
        // The collision answer holds the bytes, so any later pass uploads again. A pass the
        // owner queued while paused can start after the unpause; pause again from inside each
        // pass that publishes an ack so every step below runs exactly one delivery.
        let pause = fixture.pause
        let proofs = Counter()
        fixture.injector.setFailure { point in
            guard point == .proof else { return }
            pause.set(true)
            _ = proofs.increment()
        }
        await fixture.updateRoute(.held)
        fixture.pause.set(false)
        await fixture.updateRoute(.url("http://127.0.0.1:49321"))
        #expect(await transport.waitForAttempts(1))
        let durableDeadline = ContinuousClock.now + .seconds(2)
        while fixture.owner.store.getPeriod(periodId: periodId)?.ackDurable != true && ContinuousClock.now < durableDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let storedBinding = try fixture.owner.store.storedDeliveryBinding(periodId: periodId)
        let binding = try #require(storedBinding)
        #expect(binding.ack.generation == generation)
        #expect(binding.ack.source == "browser")
        #expect(binding.ack.periodId == periodId)
        #expect(binding.ack.filename == "browser_pages.jsonl")
        let storedPeriod = try #require(fixture.owner.store.getPeriod(periodId: periodId))
        #expect(binding.ack.requestedDay == storedPeriod.requestedDay)
        #expect(binding.ack.requestedSegment == storedPeriod.requestedSegment)
        #expect(binding.ack.size == UInt64(storedPeriod.committedLength))
        #expect(binding.ack.sha256 == storedPeriod.fileSha256)
        #expect(binding.ack.canonicalKey == "canonical-browser-segment")
        #expect(binding.ack.metadata == nil)
        let ackURL = BrowserIngestAckStore.ackURL(
            periodDirectory: fixture.owner.store.periodFileURL(for: periodId).deletingLastPathComponent()
        )
        #expect(try BrowserIngestAckStore.read(from: ackURL, ioInjector: fixture.injector) == binding.ack)
        #expect(storedPeriod.ackDurable)

        transport.setDayListing(matchingListing(
            binding.ack,
            key: "different-canonical-key",
            segment: "different-physical-segment"
        ))
        let readsBeforeMismatch = transport.dayReads
        await fixture.updateRoute(.held)
        fixture.pause.set(false)
        await fixture.updateRoute(.url("http://127.0.0.1:49321"))
        let mismatchDeadline = ContinuousClock.now + .seconds(2)
        while proofs.current < 2 && ContinuousClock.now < mismatchDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(transport.dayReads > readsBeforeMismatch)
        #expect(FileManager.default.fileExists(atPath: fixture.owner.store.periodFileURL(for: periodId).path))
        #expect(fixture.owner.store.getPeriod(periodId: periodId)?.state == "finalized")

        fixture.injector.setFailure(nil)
        transport.setDayListing(matchingListing(binding.ack))
        await fixture.updateRoute(.held)
        fixture.pause.set(false)
        await fixture.updateRoute(.url("http://127.0.0.1:49321"))
        #expect(await waitForPeriodState(fixture, periodId: periodId, state: "delivered"))
        #expect(transport.attempts == 2)
        #expect(FileManager.default.fileExists(atPath: fixture.owner.store.periodFileURL(for: periodId).path) == false)
        fixture.owner.stop()

        for variant in 0..<7 { try await verifyInvalidLegacyBinding(variant) }
    }

    @Test func ackParentSyncFailureRetriesDurabilityWithoutReupload() async throws {
        let transport = LifecycleTransport()
        transport.setOutcomeSuccess(true)
        let fixture = try fixture(transport: transport)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        fixture.pause.set(true)
        await fixture.owner.start()
        await fixture.clock.waitUntilSleeping()
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let accepted = try reply(await fixture.owner.accept(
            bytes: batch(generation, id: "23232323232323232323232323232323", queuedAtMs: 1_700_000_100_000),
            direction: "extension_to_host"
        ))
        let periodId = try #require(accepted["period_id"] as? String)
        fixture.clock.advance(seconds: 301)
        #expect(await waitForPeriodState(fixture, periodId: periodId, state: "finalized"))

        let syncCalls = Counter()
        let parentSyncFailures = Counter()
        let proofCalls = Counter()
        let injector = fixture.injector
        let pause = fixture.pause
        fixture.injector.setFailure { point in
            guard point == .proof, proofCalls.increment() == 1 else { return }
            injector.setFailure { point in
                guard point == .sync else { return }
                if syncCalls.increment() == 2 {
                    // A delivery pass the owner queued while paused can still start after the
                    // unpause; a second pass would re-upload (the listing cannot yet prove the
                    // bytes) and make the ack durable. Pause again inside the failing pass so
                    // no later pass can move the state checked below.
                    pause.set(true)
                    parentSyncFailures.increment()
                    throw LifecycleInjectedFailure.injected
                }
            }
        }
        // Hold the route across the unpause: a queued pass that runs now finds no route,
        // and the fresh route starts the one pass that delivers.
        await fixture.updateRoute(.held)
        fixture.pause.set(false)
        await fixture.updateRoute(.url("http://127.0.0.1:49321"))
        #expect(await transport.waitForAttempts(1))
        let fileURL = fixture.owner.store.periodFileURL(for: periodId)
        let ackURL = BrowserIngestAckStore.ackURL(periodDirectory: fileURL.deletingLastPathComponent())
        let failureDeadline = ContinuousClock.now + .seconds(3)
        while parentSyncFailures.current == 0, ContinuousClock.now < failureDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(FileManager.default.fileExists(atPath: ackURL.path))
        #expect(fixture.owner.store.getPeriod(periodId: periodId)?.ackDurable == false)
        #expect(proofCalls.current == 1)
        #expect(parentSyncFailures.current == 1)
        #expect(FileManager.default.fileExists(atPath: fileURL.path))
        let storedBinding = try fixture.owner.store.storedDeliveryBinding(periodId: periodId)
        let binding = try #require(storedBinding)
        fixture.injector.setFailure(nil)
        transport.setDayListing(matchingListing(binding.ack))

        await fixture.updateRoute(.held)
        fixture.pause.set(false)
        await fixture.updateRoute(.url("http://127.0.0.1:49321"))
        #expect(await waitForPeriodState(fixture, periodId: periodId, state: "delivered"))
        #expect(fixture.owner.store.getPeriod(periodId: periodId)?.ackDurable == true)
        #expect(transport.attempts == 1)
        #expect(FileManager.default.fileExists(atPath: fileURL.path) == false)
        fixture.owner.stop()
    }

    @Test func capturedAckSurvivesCredentialReplacementButStopCancelsUpload() async throws {
        let replacementTransport = LifecycleTransport()
        replacementTransport.setOutcomeSuccess(true)
        replacementTransport.setStoredSegmentKey("captured-browser-collision-alias")
        let replacement = try fixture(transport: replacementTransport)
        defer { replacement.owner.stop(); try? FileManager.default.removeItem(at: replacement.root) }
        replacement.pause.set(true)
        await replacement.owner.start()
        await replacement.clock.waitUntilSleeping()
        let oldGeneration = try #require(replacement.owner.store.getDestinationGeneration())
        let accepted = try reply(await replacement.owner.accept(
            bytes: batch(oldGeneration, id: "45454545454545454545454545454545", queuedAtMs: 1_700_000_100_000), direction: "extension_to_host"))
        let periodID = try #require(accepted["period_id"] as? String)
        let payload = replacement.owner.store.periodFileURL(for: periodID)
        let original = try Data(contentsOf: payload)
        replacement.clock.advance(seconds: 301)
        #expect(await waitForPeriodState(replacement, periodId: periodID, state: "finalized"))

        let proofCalls = Counter()
        let injector = replacement.injector
        let owner = replacement.owner
        replacement.injector.setFailure { point in
            guard point == .proof, proofCalls.increment() == 1 else { return }
            injector.setFailure(nil)
            try owner.credentialWillChange()
            try owner.credentialDidChange(identityToken: "replacement-pairing")
        }
        replacement.pause.set(false)
        await replacement.updateRoute(.held)
        await replacement.updateRoute(.url("http://127.0.0.1:49321"))
        #expect(await replacementTransport.waitForAttempts(1))
        let ackURL = BrowserIngestAckStore.ackURL(periodDirectory: payload.deletingLastPathComponent())
        let ackDeadline = ContinuousClock.now + .seconds(2)
        while !FileManager.default.fileExists(atPath: ackURL.path) && ContinuousClock.now < ackDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(FileManager.default.fileExists(atPath: ackURL.path))
        let binding = try #require(try replacement.owner.store.storedDeliveryBinding(periodId: periodID))
        #expect(binding.identityDigest == BrowserIntakeStore.identityDigest(of: "lifecycle-pairing"))
        #expect(replacement.owner.store.getDestinationGeneration() != oldGeneration)
        #expect(try Data(contentsOf: payload) == original)
        #expect(replacement.owner.store.getPeriod(periodId: periodID)?.state == "finalized")
        #expect(!replacement.owner.store.storeIsFailed())
        replacement.injector.setFailure(nil)
        replacement.owner.stop()
        await replacement.owner.stopAndDrain()
        #expect(try FileManager.default.contentsOfDirectory(atPath: replacement.owner.store.stagingRootURL().path).isEmpty)

        let stopTransport = LifecycleTransport()
        stopTransport.setOutcomeSuccess(true)
        stopTransport.suspendAfterFirstChunk()
        let stopped = try fixture(transport: stopTransport)
        defer { stopped.owner.stop(); try? FileManager.default.removeItem(at: stopped.root) }
        stopped.pause.set(true)
        await stopped.owner.start()
        await stopped.clock.waitUntilSleeping()
        let generation = try #require(stopped.owner.store.getDestinationGeneration())
        let stoppedAccepted = try reply(await stopped.owner.accept(bytes: batch(generation,
            id: "46464646464646464646464646464646", queuedAtMs: 1_700_000_100_000), direction: "extension_to_host"))
        let stoppedID = try #require(stoppedAccepted["period_id"] as? String)
        let stoppedPayload = stopped.owner.store.periodFileURL(for: stoppedID)
        stopped.clock.advance(seconds: 301)
        #expect(await waitForPeriodState(stopped, periodId: stoppedID, state: "finalized"))
        stopped.pause.set(false)
        await stopped.updateRoute(.held)
        await stopped.updateRoute(.url("http://127.0.0.1:49321"))
        #expect(await stopTransport.waitUntilSuspended())
        try stopped.owner.credentialWillChange()
        try stopped.owner.credentialDidChange(identityToken: "changed-before-cancel")
        stopped.owner.stop()
        stopTransport.resumeStream()
        await stopped.owner.stopAndDrain()
        let stoppedAckURL = BrowserIngestAckStore.ackURL(periodDirectory: stoppedPayload.deletingLastPathComponent())
        #expect(!FileManager.default.fileExists(atPath: stoppedAckURL.path))
        #expect(FileManager.default.fileExists(atPath: stoppedPayload.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: stopped.owner.store.stagingRootURL().path).isEmpty)
    }
    @Test func segmentRemovedProofCleansOnlyItsPeriodAndRecoveryFinishesUnlink() async throws {
        let removedTransport = LifecycleTransport()
        removedTransport.setFirstOutcomeSegmentRemovedThenFail()
        let fixture = try fixture(transport: removedTransport)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        fixture.pause.set(true)
        await fixture.owner.start()
        await fixture.clock.waitUntilSleeping()
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let accepted = try reply(await fixture.owner.accept(
            bytes: batch(generation, id: "24242424242424242424242424242424", queuedAtMs: 1_700_000_100_000),
            direction: "extension_to_host"
        ))
        let periodId = try #require(accepted["period_id"] as? String)
        let payload = fixture.owner.store.periodFileURL(for: periodId)
        fixture.clock.advance(seconds: 1)
        fixture.injector.setSizeOverride { url, actual in
            url == payload ? fixture.projection.policy.file : actual
        }
        let second = try reply(await fixture.owner.accept(
            bytes: batch(generation, id: "27272727272727272727272727272727", queuedAtMs: 1_700_000_101_000),
            direction: "extension_to_host"
        ))
        fixture.injector.setSizeOverride(nil)
        let secondPeriodId = try #require(second["period_id"] as? String)
        let secondPayload = fixture.owner.store.periodFileURL(for: secondPeriodId)
        #expect(secondPeriodId != periodId)
        let firstHash = try #require(fixture.owner.store.getPeriod(periodId: periodId)?.fileSha256)
        fixture.clock.advance(seconds: 301)
        #expect(await waitForPeriodState(fixture, periodId: secondPeriodId, state: "finalized"))
        fixture.pause.set(false)
        await fixture.updateRoute(.held)
        await fixture.updateRoute(.url("http://127.0.0.1:49321"))
        #expect(await removedTransport.waitForAttempts(2))
        #expect(await waitForPeriodState(fixture, periodId: periodId, state: "removed"))
        #expect(FileManager.default.fileExists(atPath: payload.path) == false)
        #expect(fixture.owner.store.getPeriod(periodId: secondPeriodId)?.state == "finalized")
        #expect(FileManager.default.fileExists(atPath: secondPayload.path))
        await fixture.updateRoute(.held)
        await fixture.updateRoute(.url("http://127.0.0.1:49321"))
        #expect(await removedTransport.waitForAttempts(3))
        try await Task.sleep(for: .milliseconds(80))
        #expect(removedTransport.attempts >= 3)
        #expect(fixture.owner.store.getPeriod(periodId: periodId)?.state == "removed")
        #expect(removedTransport.hashes.filter { $0 == firstHash }.count == 1)
        #expect(FileManager.default.fileExists(atPath: secondPayload.path))
        fixture.owner.stop()

        let recoveryTransport = LifecycleTransport()
        recoveryTransport.setOutcomeSegmentRemoved()
        let interrupted = try self.fixture(transport: recoveryTransport)
        defer { try? FileManager.default.removeItem(at: interrupted.root) }
        interrupted.pause.set(true)
        await interrupted.owner.start()
        await interrupted.clock.waitUntilSleeping()
        let interruptedGeneration = try #require(interrupted.owner.store.getDestinationGeneration())
        let interruptedReply = try reply(await interrupted.owner.accept(
            bytes: batch(interruptedGeneration, id: "25252525252525252525252525252525", queuedAtMs: 1_700_000_100_000),
            direction: "extension_to_host"
        ))
        let interruptedPeriod = try #require(interruptedReply["period_id"] as? String)
        let interruptedPayload = interrupted.owner.store.periodFileURL(for: interruptedPeriod)
        interrupted.clock.advance(seconds: 301)
        #expect(await waitForPeriodState(interrupted, periodId: interruptedPeriod, state: "finalized"))
        let writes = Counter()
        let unlinkInjector = interrupted.injector
        recoveryTransport.setBeforeResult {
            unlinkInjector.setFailure { point in
                if point == .write && writes.increment() == 1 { throw LifecycleInjectedFailure.injected }
            }
        }
        interrupted.pause.set(false)
        await interrupted.updateRoute(.held)
        await interrupted.updateRoute(.url("http://127.0.0.1:49321"))
        #expect(await recoveryTransport.waitForAttempts(1))
        #expect(interrupted.owner.store.getPeriod(periodId: interruptedPeriod)?.state == "removed")
        #expect(interrupted.owner.store.getPeriod(periodId: interruptedPeriod)?.cleanupDurable == false)
        #expect(FileManager.default.fileExists(atPath: interruptedPayload.path))
        interrupted.owner.stop()
        interrupted.injector.setFailure(nil)

        let recovered = try BrowserIntakeOwner.start(
            spoolRoot: interrupted.root,
            projection: interrupted.projection,
            credentialSnapshot: BrowserCredentialSnapshot(identityToken: "lifecycle-pairing"),
            clock: interrupted.clock,
            transport: recoveryTransport,
            routeResolver: HomeBaseURLResolver { .held },
            ioInjector: interrupted.injector,
            journalFingerprint: { nil },
            reportProvenDelivery: { _ in }
        )
        await recovered.start()
        #expect(recovered.store.getPeriod(periodId: interruptedPeriod) == nil || recovered.store.getPeriod(periodId: interruptedPeriod)?.cleanupDurable == true)
        #expect(FileManager.default.fileExists(atPath: interruptedPayload.path) == false)
        let replay = try reply(await recovered.accept(
            bytes: batch(interruptedGeneration, id: "25252525252525252525252525252525", queuedAtMs: 1_700_000_100_000),
            direction: "extension_to_host"
        ))
        #expect(replay["result"] as? String == "duplicate")
        #expect(recoveryTransport.attempts == 1)
        #expect(recovered.store.storeIsFailed() == false)
        recovered.stop()
    }

    // Caller-only synthetic regression. No socket, owner service, or real credentials.
    @Test(arguments: ["lifecycle-pairing", "foreign-pairing"])
    func callerRecoveredCustodyFollowsLoadedPairing(token: String) async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        await fixture.owner.start()
        let oldGeneration = try #require(fixture.owner.store.getDestinationGeneration())
        let accepted = try reply(await fixture.owner.accept(
            bytes: batch(oldGeneration, id: "fafafafafafafafafafafafafafafafa", queuedAtMs: 1_700_000_100_000),
            direction: "extension_to_host"
        ))
        let periodId = try #require(accepted["period_id"] as? String)
        fixture.owner.stop()
        #expect(fixture.owner.store.getPeriod(periodId: periodId)?.state == "finalized")
        let destination = "http://127.0.0.1:49322"
        let route = BrowserIntakeRouteState()
        _ = route.update(BrowserIntakeRouteCapability(serverURL: destination,
            identityDigest: BrowserIntakeStore.identityDigest(of: token), pairingGeneration: 1,
            transportIncarnation: 1, credentialIsCurrent: { true }))
        let transport = LifecycleTransport()
        let replacement = try BrowserIntakeOwner.start(
            spoolRoot: fixture.root,
            projection: fixture.projection,
            credentialSnapshot: BrowserCredentialSnapshot(identityToken: token),
            clock: fixture.clock,
            transport: transport,
            routeResolver: HomeBaseURLResolver { .url(destination) },
            ioInjector: fixture.injector,
            routeState: route,
            journalFingerprint: { nil },
            reportProvenDelivery: { _ in }
        )
        defer { replacement.stop() }
        let admissionBeforeStart = replacement.authority.isAdmissionOpen()
        await replacement.start()
        let deadline = ContinuousClock.now + .seconds(3)
        while transport.completedAttempts == 0 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let attempts = transport.attempts
        let bytes = transport.bytesSent
        let servers = transport.servers
        print("CALLER_STARTUP_PROBE token=\(token) admission=\(admissionBeforeStart) attempts=\(attempts) bodyBytesRead=\(bytes) servers=\(servers)")
        #expect(admissionBeforeStart)
        #expect(attempts > 0)
        #expect(bytes > 0)
        #expect(servers == [destination])
    }

    @Test func realCredentialSaveMintsConnectionGenerationAndKeepsPendingBytes() async throws {
        let paired = pairing(instanceID: "browser-credential-test")
        let credentials = PairingCredentialStore(store: PairingStore(pairing: paired))
        _ = try credentials.load()
        let fixture = try fixture(token: PairingCredentialStore.identityToken(for: paired))
        defer { fixture.owner.stop(); try? FileManager.default.removeItem(at: fixture.root) }
        fixture.owner.bindCredentials(credentials)
        await fixture.owner.start()
        let originalGeneration = try #require(fixture.owner.store.getDestinationGeneration())
        let accepted = try reply(await fixture.owner.accept(bytes: batch(originalGeneration,
            id: "31313131313131313131313131313131", queuedAtMs: 1_700_000_100_000), direction: "extension_to_host"))
        let periodID = try #require(accepted["period_id"] as? String)
        let payloadURL = fixture.owner.store.periodFileURL(for: periodID)
        let originalPayload = try Data(contentsOf: payloadURL)
        let revisions = credentials.currentGenerations()
        _ = try credentials.updateRelayAccess(expectedPairingGen: revisions.pairingGeneration,
            expectedAccessGen: revisions.accessMutationGeneration, relayOrigin: "https://relay.example",
            deviceToken: "refreshed-token", expiresAtString: nil)
        #expect(fixture.owner.store.getDestinationGeneration() == originalGeneration)
        try credentials.save(pairing(instanceID: "browser-credential-test-replacement"))
        let replacementGeneration = try #require(fixture.owner.store.getDestinationGeneration())
        #expect(replacementGeneration != originalGeneration)
        #expect(fixture.owner.store.getPeriod(periodId: periodID)?.periodId == periodID)
        #expect(try Data(contentsOf: payloadURL) == originalPayload)
        #expect(!fixture.owner.store.storeIsFailed())
    }
    @Test func reloadMismatchKeepsPendingBytesAndHeldRouteBlocksUpload() async throws {
        let transport = LifecycleTransport()
        transport.setOutcomeSuccess(true)
        let fixture = try fixture(transport: transport)
        defer { fixture.owner.stop(); try? FileManager.default.removeItem(at: fixture.root) }
        fixture.pause.set(true)
        await fixture.owner.start()
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let accepted = try reply(await fixture.owner.accept(
            bytes: batch(generation, id: "ffffffffffffffffffffffffffffffff", queuedAtMs: 1_700_000_100_000), direction: "extension_to_host"))
        let periodID = try #require(accepted["period_id"] as? String)
        let payloadURL = fixture.owner.store.periodFileURL(for: periodID)
        let original = try Data(contentsOf: payloadURL)
        fixture.clock.advance(seconds: 301)
        #expect(await waitForPeriodState(fixture, periodId: periodID, state: "finalized"))
        fixture.pause.set(false)
        await fixture.updateRoute(.held)
        try await Task.sleep(for: .milliseconds(80))
        #expect(transport.attempts == 0)
        #expect(try Data(contentsOf: payloadURL) == original)
        #expect(fixture.owner.store.getPeriod(periodId: periodID)?.state == "finalized")
        fixture.owner.stop()
    }
    @Test func callerQuotaRefusalMustNotPoisonDelivery() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        await fixture.owner.start()
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let accepted = try reply(await fixture.owner.accept(
            bytes: batch(generation, id: "13131313131313131313131313131313", queuedAtMs: 1_700_000_100_000),
            direction: "extension_to_host"
        ))
        let periodId = try #require(accepted["period_id"] as? String)
        let fileURL = fixture.owner.store.periodFileURL(for: periodId)
        let before = try Data(contentsOf: fileURL)
        let database = fixture.root.appendingPathComponent("intake.sqlite")
        fixture.injector.setSizeOverride { url, actual in
            url == database ? fixture.projection.policy.spoolBytes : actual
        }
        let reply = try reply(await fixture.owner.accept(
            bytes: batch(generation, id: "12121212121212121212121212121212", queuedAtMs: 1_700_000_100_000),
            direction: "extension_to_host"
        ))
        #expect(reply["result"] as? String == "rejected")
        #expect(reply["reason"] as? String == "resource_exhausted")
        #expect(try Data(contentsOf: fileURL) == before)
        let duplicate = try self.reply(await fixture.owner.accept(
            bytes: batch(generation, id: "13131313131313131313131313131313", queuedAtMs: 1_700_000_100_000),
            direction: "extension_to_host"
        ))
        #expect(duplicate["result"] as? String == "duplicate")
        #expect(try Data(contentsOf: fileURL) == before)
        let failedUnderPressure = fixture.owner.store.storeIsFailed()
        fixture.injector.setSizeOverride(nil)
        let failedAfterPressure = fixture.owner.store.storeIsFailed()
        let permitAfterPressure = fixture.owner.gate.currentPermit() != nil
        print("CALLER_QUOTA_PROBE failedUnderPressure=\(failedUnderPressure) failedAfterPressure=\(failedAfterPressure) permitAfterPressure=\(permitAfterPressure)")
        #expect(failedUnderPressure == false)
        #expect(failedAfterPressure == false)
        #expect(permitAfterPressure)
        fixture.owner.stop()
    }

    @Test func injectedSizePressureRotatesWithoutALargeFile() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        await fixture.owner.start()
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let first = try reply(await fixture.owner.accept(
            bytes: batch(generation, id: "14141414141414141414141414141414", queuedAtMs: 1_700_000_100_000),
            direction: "extension_to_host"
        ))
        let firstPeriod = try #require(first["period_id"] as? String)
        let firstFile = fixture.owner.store.periodFileURL(for: firstPeriod)
        fixture.injector.setSizeOverride { url, actual in
            url == firstFile ? fixture.projection.policy.file : actual
        }
        let second = try reply(await fixture.owner.accept(
            bytes: batch(generation, id: "15151515151515151515151515151515", queuedAtMs: 1_700_000_100_001),
            direction: "extension_to_host"
        ))
        #expect(second["result"] as? String == "accepted")
        #expect(second["period_id"] as? String != firstPeriod)
        #expect(fixture.owner.store.getPeriod(periodId: firstPeriod)?.state == "finalized")
        #expect(fixture.owner.store.storeIsFailed() == false)
        fixture.owner.stop()
    }

    @Test func stagingWriteFailureSetsDeliveryFailedAndKeepsCustody() async throws {
        let transport = LifecycleTransport()
        transport.setOutcomeSuccess(true)
        let fixture = try fixture(transport: transport)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        await fixture.owner.start()
        await fixture.clock.waitUntilSleeping()
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let accepted = try reply(await fixture.owner.accept(
            bytes: batch(generation, id: "13131313131313131313131313131313", queuedAtMs: 1_700_000_100_000),
            direction: "extension_to_host"
        ))
        let periodId = try #require(accepted["period_id"] as? String)
        let acceptedPeriod = try #require(fixture.owner.store.getPeriod(periodId: periodId))
        let acceptedFileSize = try #require(FileManager.default.attributesOfItem(atPath: fixture.owner.store.periodFileURL(for: periodId).path)[.size] as? Int)
        #expect(acceptedFileSize == acceptedPeriod.committedLength)
        let writes = Counter()
        fixture.injector.setFailure { point in
            if point == .write, writes.increment() == 2 { throw LifecycleInjectedFailure.injected }
        }
        fixture.clock.advance(seconds: 301)
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline {
            let status = fixture.owner.store.currentStatus(nowMs: 1_700_000_401_000, monotonicFreshnessMs: 0)
            if status["delivery"] as? String == "failed" { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let status = fixture.owner.store.currentStatus(nowMs: 1_700_000_401_000, monotonicFreshnessMs: 0)
        #expect(status["delivery"] as? String == "failed")
        #expect(status["failure"] as? String == "local_io")
        #expect(fixture.owner.store.getPeriod(periodId: periodId)?.state == "finalized")
        #expect(transport.sources.first == "browser")
        #expect(transport.attempts == 0)
        #expect(FileManager.default.fileExists(atPath: fixture.owner.store.periodFileURL(for: periodId).path))
        #expect(fixture.owner.store.storeIsFailed() == false)
        fixture.owner.stop()
        await fixture.owner.stopAndDrain()
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.owner.store.stagingRootURL().path).isEmpty)
    }


    @Test func wallClockBeforeEpochKeepsEstablishedFloor() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        await fixture.owner.start()
        defer { fixture.owner.stop() }
        let floor = fixture.owner.store.getFloorMs()
        fixture.clock.setWallDate(Date(timeIntervalSince1970: -1))
        _ = fixture.owner.authority.status()
        #expect(fixture.owner.store.getFloorMs() >= floor)
        #expect(!fixture.owner.store.storeIsFailed())
        #expect(BrowserAgeStamp.wallMilliseconds(Date(timeIntervalSince1970: .infinity)) == UInt64(Int64.max))
    }

    @Test func carriedPairingAdmissionBlocksQueuedBrowserPostAndRetainsBytes() async throws {
        let transport = LifecycleTransport()
        transport.setOutcomeSuccess(true)
        let fixture = try fixture(transport: transport)
        defer { fixture.owner.stop(); try? FileManager.default.removeItem(at: fixture.root) }
        fixture.pause.set(true)
        await fixture.owner.start()
        await fixture.clock.waitUntilSleeping()
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let accepted = try reply(await fixture.owner.accept(
            bytes: batch(generation, id: "4a4a4a4a4a4a4a4a4a4a4a4a4a4a4a4a", queuedAtMs: 1_700_000_100_000),
            direction: "extension_to_host"
        ))
        let periodId = try #require(accepted["period_id"] as? String)
        let payload = fixture.owner.store.periodFileURL(for: periodId)
        await fixture.owner.setCarriedPairingAdmissionOpen { false }
        let held = try reply(await fixture.owner.accept(
            bytes: batch(generation, id: "5b5b5b5b5b5b5b5b5b5b5b5b5b5b5b5b", queuedAtMs: 1_700_000_100_001),
            direction: "extension_to_host"
        ))
        let heldPeriodID = try #require(held["period_id"] as? String)
        let heldPayload = fixture.owner.store.periodFileURL(for: heldPeriodID)
        fixture.clock.advance(seconds: 301)
        #expect(await waitForPeriodState(fixture, periodId: periodId, state: "finalized"))
        #expect(await waitForPeriodState(fixture, periodId: heldPeriodID, state: "finalized"))
        fixture.pause.set(false)
        await fixture.owner.planner.planAndUpload()

        #expect(transport.attempts == 0)
        #expect(fixture.owner.store.getPeriod(periodId: periodId)?.state == "finalized")
        #expect(FileManager.default.fileExists(atPath: payload.path))
        #expect(fixture.owner.store.getPeriod(periodId: heldPeriodID)?.state == "finalized")
        #expect(FileManager.default.fileExists(atPath: heldPayload.path))
    }

    @Test func durableInvalidationBetweenBrowserListingAndCustodyCommitRetainsPendingBytes() async throws {
        let paired = pairing(instanceID: "browser-custody-invalidation")
        let credentials = PairingCredentialStore(store: PairingStore(pairing: paired))
        _ = try credentials.load()
        let transport = LifecycleTransport()
        transport.setOutcomeSuccess(true)
        transport.setStoredSegmentKey("browser-collision-alias")
        let fixture = try fixture(token: PairingCredentialStore.identityToken(for: paired), transport: transport)
        defer { fixture.owner.stop(); try? FileManager.default.removeItem(at: fixture.root) }
        fixture.owner.bindCredentials(credentials)
        let pairingGeneration = credentials.pairingGeneration
        let identityDigest = BrowserIntakeStore.identityDigest(of: PairingCredentialStore.identityToken(for: paired))
        fixture.route.update(BrowserIntakeRouteCapability(
            serverURL: "http://127.0.0.1:49321",
            identityDigest: identityDigest,
            pairingGeneration: pairingGeneration,
            transportIncarnation: 1,
            credentialIsCurrent: { credentials.matchesBrowserPairing(generation: pairingGeneration, identityDigest: identityDigest) }
        ))
        await fixture.owner.setCarriedPairingAdmissionOpen {
            credentials.admission(for: credentials.currentPairing()) == .ready
        }
        await fixture.owner.setCarriedPairingAdmissionCommit { route, operation in
            try credentials.withOrdinaryBrowserAdmission(
                generation: route.pairingGeneration,
                identityDigest: route.identityDigest,
                operation: operation
            ) ?? false
        }
        fixture.pause.set(true)
        await fixture.owner.start()

        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let accepted = try reply(await fixture.owner.accept(
            bytes: batch(generation, id: "5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c", queuedAtMs: 1_700_000_100_000),
            direction: "extension_to_host"
        ))
        let periodID = try #require(accepted["period_id"] as? String)
        fixture.clock.advance(seconds: 301)
        #expect(await waitForPeriodState(fixture, periodId: periodID, state: "finalized"))

        fixture.pause.set(false)
        await fixture.owner.planner.planAndUpload()
        #expect(await waitForDurableAck(fixture, periodId: periodID))
        let binding = try #require(try fixture.owner.store.storedDeliveryBinding(periodId: periodID))
        let payloadURL = fixture.owner.store.periodFileURL(for: periodID)
        let payload = try Data(contentsOf: payloadURL)
        transport.setDayListing(matchingListing(binding.ack))

        let barrier = LifecycleDiscardResultBarrier()
        fixture.owner.planner.setBeforeCustodyCommit { await barrier.suspend() }
        let delivery = Task { await fixture.owner.planner.planAndUpload() }
        try #require(await waitUntil { await barrier.isHeld })

        _ = try credentials.beginInvalidation(for: paired, operationID: "browser-custody-invalidated")
        await barrier.release()
        await delivery.value

        let period = try #require(fixture.owner.store.getPeriod(periodId: periodID))
        #expect(period.state == "finalized")
        #expect(period.ackDurable)
        #expect(try Data(contentsOf: payloadURL) == payload)
        #expect(fixture.owner.store.offeredForDiscard() == [])
    }

    @Test func equalByteCollisionTwinsRemainAmbiguousAndUnmatchedListingPosts() async throws {
        let transport = LifecycleTransport()
        transport.setOutcomeSuccess(true)
        transport.setStoredSegmentKey("opaque-collision-alias")
        let fixture = try fixture(transport: transport)
        defer { fixture.owner.stop(); try? FileManager.default.removeItem(at: fixture.root) }
        fixture.pause.set(true)
        await fixture.owner.start()
        await fixture.clock.waitUntilSleeping()
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let accepted = try reply(await fixture.owner.accept(
            bytes: batch(generation, id: "4b4b4b4b4b4b4b4b4b4b4b4b4b4b4b4b", queuedAtMs: 1_700_000_100_000),
            direction: "extension_to_host"
        ))
        let periodId = try #require(accepted["period_id"] as? String)
        let payload = fixture.owner.store.periodFileURL(for: periodId)
        fixture.clock.advance(seconds: 301)
        #expect(await waitForPeriodState(fixture, periodId: periodId, state: "finalized"))
        fixture.pause.set(false)
        await fixture.updateRoute(.held)
        await fixture.updateRoute(.url("http://127.0.0.1:49321"))
        #expect(await transport.waitForAttempts(1))
        #expect(await waitForDurableAck(fixture, periodId: periodId))
        let ack = try #require(fixture.owner.store.storedDeliveryBinding(periodId: periodId)?.ack)

        let aliasOnly = IngestProtocolV3.SegmentsDay(total: 1, items: [IngestProtocolV3.SegmentsItem(
            key: ack.canonicalKey ?? "alias-only",
            files: [IngestProtocolV3.ReadFile(
                name: ack.filename,
                size: ack.size,
                sha256: ack.sha256,
                status: .processed
            )],
            originalKey: ack.requestedSegment
        )])
        transport.setDayListing(aliasOnly)
        transport.setOutcomeSuccess(false)
        await fixture.owner.planner.planAndUpload()
        #expect(await transport.waitForAttempts(2))

        let streams: [String] = ["stream-a", "stream-b"]
        let twins = streams.map { stream in
            IngestProtocolV3.SegmentsItem(
                key: "opaque-alias-\(stream)",
                files: [IngestProtocolV3.ReadFile(
                    name: ack.filename,
                    size: ack.size,
                    sha256: ack.sha256,
                    status: .present
                )],
                originalKey: ack.requestedSegment,
                segment: ack.requestedSegment,
                stream: stream
            )
        }
        transport.setDayListing(IngestProtocolV3.SegmentsDay(protocolVersion: 3, total: 2, items: twins))
        let readsBefore = transport.dayReads
        await fixture.owner.planner.planAndUpload()
        #expect(transport.dayReads > readsBefore)

        #expect(await transport.waitForAttempts(3))
        #expect(fixture.owner.store.getPeriod(periodId: periodId)?.state == "finalized")
        #expect(FileManager.default.fileExists(atPath: payload.path))
    }

    @Test func physicalAliasReassignmentPersistsAcrossRestart() async throws {
        let transport = LifecycleTransport()
        transport.setOutcomeSuccess(true)
        transport.setStoredSegmentKey("initial-browser-alias")
        let fixture = try fixture(transport: transport)
        defer { fixture.owner.stop(); try? FileManager.default.removeItem(at: fixture.root) }
        fixture.pause.set(true)
        await fixture.owner.start()
        await fixture.clock.waitUntilSleeping()
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let accepted = try reply(await fixture.owner.accept(
            bytes: batch(generation, id: "4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c", queuedAtMs: 1_700_000_100_000),
            direction: "extension_to_host"
        ))
        let periodId = try #require(accepted["period_id"] as? String)
        let payload = fixture.owner.store.periodFileURL(for: periodId)
        fixture.clock.advance(seconds: 301)
        #expect(await waitForPeriodState(fixture, periodId: periodId, state: "finalized"))
        // The collision answer holds the bytes, so a second pass would upload again and use
        // up the proof step counted below. A pass the owner queued while paused can start
        // after the unpause; pause again from inside the first pass that publishes an ack.
        let pause = fixture.pause
        fixture.injector.setFailure { point in
            if point == .proof { pause.set(true) }
        }
        await fixture.updateRoute(.held)
        fixture.pause.set(false)
        await fixture.updateRoute(.url("http://127.0.0.1:49321"))
        #expect(await transport.waitForAttempts(1))
        #expect(await waitForDurableAck(fixture, periodId: periodId))
        let originalAck = try #require(fixture.owner.store.storedDeliveryBinding(periodId: periodId)?.ack)

        func listing(_ ack: BrowserIngestAck, key: String) -> IngestProtocolV3.SegmentsDay {
            IngestProtocolV3.SegmentsDay(
                protocolVersion: 3,
                total: 1,
                items: [IngestProtocolV3.SegmentsItem(
                    key: key,
                    files: [IngestProtocolV3.ReadFile(
                        name: ack.filename,
                        size: ack.size,
                        sha256: ack.sha256,
                        status: .processed
                    )],
                    originalKey: ack.requestedSegment,
                    segment: ack.requestedSegment,
                    stream: "browser-stream"
                )]
            )
        }

        transport.setDayListing(listing(originalAck, key: "reassigned-alias-before-restart"))
        let proofCalls = Counter()
        fixture.injector.setFailure { point in
            if point == .proof, proofCalls.increment() >= 2 {
                pause.set(true)
                throw LifecycleInjectedFailure.injected
            }
        }
        await fixture.updateRoute(.held)
        fixture.pause.set(false)
        await fixture.updateRoute(.url("http://127.0.0.1:49321"))
        let releaseFailureDeadline = ContinuousClock.now + .seconds(3)
        while proofCalls.current < 2 && ContinuousClock.now < releaseFailureDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(transport.attempts == 1)
        let persisted = try #require(fixture.owner.store.storedDeliveryBinding(periodId: periodId)?.ack)
        #expect(persisted.canonicalKey == "reassigned-alias-before-restart")
        #expect(persisted.physicalSegment == originalAck.requestedSegment)
        #expect(persisted.physicalStream == "browser-stream")
        #expect(FileManager.default.fileExists(atPath: payload.path))

        fixture.owner.stop()
        await fixture.owner.stopAndDrain()
        fixture.injector.setFailure(nil)
        transport.setDayListing(listing(persisted, key: "reassigned-alias-after-restart"))
        let recoveredRoute = BrowserIntakeRouteState()
        _ = recoveredRoute.update(BrowserIntakeRouteCapability(
            serverURL: "http://127.0.0.1:49321",
            identityDigest: BrowserIntakeStore.identityDigest(of: "lifecycle-pairing"),
            pairingGeneration: 1,
            transportIncarnation: 1,
            credentialIsCurrent: { true }
        ))
        let recoveredOwner = try BrowserIntakeOwner.start(
            spoolRoot: fixture.root,
            projection: fixture.projection,
            credentialSnapshot: BrowserCredentialSnapshot(identityToken: "lifecycle-pairing"),
            clock: fixture.clock,
            transport: transport,
            routeResolver: HomeBaseURLResolver { .url("http://127.0.0.1:49321") },
            syncPaused: { false },
            ioInjector: fixture.injector,
            routeState: recoveredRoute,
            journalFingerprint: { nil },
            reportProvenDelivery: { _ in }
        )
        let reopenedAck = try #require(recoveredOwner.store.storedDeliveryBinding(periodId: periodId)?.ack)
        #expect(reopenedAck.canonicalKey == "reassigned-alias-before-restart")
        #expect(reopenedAck.physicalSegment == originalAck.requestedSegment)
        #expect(reopenedAck.physicalStream == "browser-stream")
        await recoveredOwner.start()
        let releaseDeadline = ContinuousClock.now + .seconds(3)
        while FileManager.default.fileExists(atPath: payload.path), ContinuousClock.now < releaseDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!FileManager.default.fileExists(atPath: payload.path))
        recoveredOwner.stop()
        await recoveredOwner.stopAndDrain()
    }

    @Test(arguments: [false, true])
    func recreatedStoreChargesDowntimeAndRejectsUnknownBoot(reboot: Bool) async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        fixture.pause.set(true)
        await fixture.owner.start()
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let acceptedBytes = batch(generation, id: "aeaeaeaeaeaeaeaeaeaeaeaeaeaeaeae", queuedAtMs: 1_700_000_100_000)
        let accepted = try reply(await fixture.owner.accept(bytes: acceptedBytes, direction: "extension_to_host"))
        let period = try #require(accepted["period_id"] as? String)
        let payload = fixture.owner.store.periodFileURL(for: period)
        let original = try Data(contentsOf: payload)
        let queued = UInt64(fixture.clock.wallNow().timeIntervalSince1970 * 1000) - 9 * 60 * 1000
        let delta = Data("""
        {"type":"batch","destination_generation":"\(generation)","inst":"instance-one","batch_id":"afafafafafafafafafafafafafafafaf","queued_at_ms":\(queued),"records":[{"t":"delta","ts":\(queued),"ctx":"unseen","op":"add","block":{"id":"b","text":"delta"}}]}
        """.utf8)
        #expect(try reply(await fixture.owner.accept(bytes: delta, direction: "extension_to_host"))["reason"] as? String == "snapshot_required")
        fixture.clock.advance(seconds: 30)
        #expect(try reply(await fixture.owner.accept(bytes: delta, direction: "extension_to_host"))["reason"] as? String == "snapshot_required")
        fixture.owner.stop()
        fixture.clock.advance(seconds: reboot ? 1 : 40)
        fixture.clock.setWallDate(Date(timeIntervalSince1970: 1_600_000_000))
        if reboot { fixture.clock.reboot() }
        let store = try BrowserIntakeStore(rootURL: fixture.root, projection: fixture.projection,
            ioInjector: BrowserIntakeIOInjector(), ageClock: { fixture.clock.ageStamp() })
        let authority = BrowserIntakeAuthority(store: store, projection: fixture.projection,
            monotonicClock: fixture.clock, wallClock: { fixture.clock.wallNow() }, timeZone: fixture.clock.timeZone())
        try authority.reconcileIdentity("lifecycle-pairing", mode: .reload)
        #expect(try authority.accept(bytes: delta, direction: "extension_to_host")["reason"] as? String == "snapshot_required")
        #expect(try authority.accept(bytes: acceptedBytes, direction: "extension_to_host")["result"] as? String == "duplicate")
        #expect(try Data(contentsOf: payload) == original)
        #expect(!store.storeIsFailed())
    }

    @Test func retryAgeSurvivesAuthorityRecreationAndRollback() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        await fixture.owner.start()
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let queued = UInt64(fixture.clock.wallNow().timeIntervalSince1970 * 1000) - 9 * 60 * 1000
        let delta = Data("""
        {"type":"batch","destination_generation":"\(generation)","inst":"instance-one","batch_id":"acacacacacacacacacacacacacacacac","queued_at_ms":\(queued),"records":[{"t":"delta","ts":\(queued),"ctx":"missing-context","op":"add","block":{"id":"b","text":"delta"}}]}
        """.utf8)
        #expect(try reply(await fixture.owner.accept(bytes: delta, direction: "extension_to_host"))["reason"] as? String == "snapshot_required")
        fixture.clock.advance(seconds: 30)
        #expect(try reply(await fixture.owner.accept(bytes: delta, direction: "extension_to_host"))["reason"] as? String == "snapshot_required")
        fixture.clock.setWallDate(Date(timeIntervalSince1970: 1_600_000_000))
        let authority = BrowserIntakeAuthority(store: fixture.owner.store, projection: fixture.projection,
            monotonicClock: fixture.clock, wallClock: { fixture.clock.wallNow() }, timeZone: fixture.clock.timeZone())
        // The remaining thirty seconds must not reset on the new authority.
        _ = try authority.accept(bytes: delta, direction: "extension_to_host")
        fixture.clock.advance(seconds: 40)
        #expect(try authority.accept(bytes: delta, direction: "extension_to_host")["reason"] as? String == "snapshot_required")
        fixture.owner.stop()
    }

    @Test func quietCustodyCrossesWeekDuringClockRollback() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        fixture.pause.set(true)
        await fixture.owner.start()
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let accepted = try reply(await fixture.owner.accept(bytes: batch(generation,
            id: "adadadadadadadadadadadadadadadad", queuedAtMs: 1_700_000_100_000), direction: "extension_to_host"))
        let id = try #require(accepted["period_id"] as? String)
        fixture.clock.setWallDate(Date(timeIntervalSince1970: 1_600_000_000))
        fixture.clock.advance(seconds: 7 * 24 * 60 * 60 + 1)
        let state = try decodedState(fixture.owner.authority.status(), projection: fixture.projection)
        #expect(state.custodyStale)
        #expect(state.capture == "permitted")
        #expect(FileManager.default.fileExists(atPath: fixture.owner.store.periodFileURL(for: id).path))
        fixture.owner.stop()
    }

    @Test func initialAgeAndMonotonicRetryAgeSurviveWallRollback() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        await fixture.owner.start()
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let queued = UInt64(fixture.clock.wallNow().timeIntervalSince1970 * 1000) - 9 * 60 * 1000
        let delta = Data("""
        {"type":"batch","destination_generation":"\(generation)","inst":"instance-one","batch_id":"abababababababababababababababab","queued_at_ms":\(queued),"records":[{"t":"delta","ts":\(queued),"ctx":"missing-context","op":"add","block":{"id":"block-one","text":"delta"}}]}
        """.utf8)
        let first = try reply(await fixture.owner.accept(bytes: delta, direction: "extension_to_host"))
        #expect(first["reason"] as? String == "snapshot_required")
        fixture.clock.advance(seconds: 61)
        fixture.clock.setWallDate(Date(timeIntervalSince1970: 1_600_000_000))
        let second = try reply(await fixture.owner.accept(bytes: delta, direction: "extension_to_host"))
        #expect(second["reason"] as? String == "snapshot_required")
        fixture.owner.stop()
    }

    @Test func pausedStateKeepsDuplicatesAndAcceptsValidBatches() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        await fixture.owner.start()
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        fixture.owner.authority.setPaused(true)
        let queuedAt = UInt64(fixture.clock.wallNow().timeIntervalSince1970 * 1000)
        let acceptedBytes = batch(generation, id: "31313131313131313131313131313131", queuedAtMs: queuedAt)
        let accepted = try reply(await fixture.owner.accept(bytes: acceptedBytes, direction: "extension_to_host"))
        #expect(accepted["result"] as? String == "accepted")
        let duplicate = try reply(await fixture.owner.accept(bytes: acceptedBytes, direction: "extension_to_host"))
        #expect(duplicate["result"] as? String == "duplicate")
        let status = try decodedState(fixture.owner.authority.status(), projection: fixture.projection)
        #expect(status.capture == "paused")
        #expect(status.capture != "permitted")

        let newBatch = try reply(await fixture.owner.accept(
            bytes: batch(generation, id: "32323232323232323232323232323232", queuedAtMs: queuedAt + 1),
            direction: "extension_to_host"
        ))
        #expect(newBatch["result"] as? String == "accepted")
        let malformed = await fixture.owner.accept(bytes: Data("{".utf8), direction: "extension_to_host")
        guard case .refusal(let refusal) = malformed else {
            Issue.record("malformed input was emitted as a wire message")
            return
        }
        #expect(refusal.code == "bad_json")
        fixture.owner.stop()
    }

    @Test func failedStoreStatusIsAValidHostState() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        await fixture.owner.start()
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let accepted = try reply(await fixture.owner.accept(
            bytes: batch(generation, id: "33333333333333333333333333333333", queuedAtMs: 1_700_000_100_000),
            direction: "extension_to_host"
        ))
        let periodId = try #require(accepted["period_id"] as? String)
        let fileURL = fixture.owner.store.periodFileURL(for: periodId)
        let acceptedBytes = try Data(contentsOf: fileURL)

        fixture.injector.setFailure { point in
            if point == .read { throw LifecycleInjectedFailure.injected }
        }
        let failed = await fixture.owner.accept(
            bytes: batch(generation, id: "34343434343434343434343434343434", queuedAtMs: 1_700_000_100_000),
            direction: "extension_to_host"
        )
        fixture.injector.setFailure(nil)
        // A read failure during this request is a local refusal. If an owner
        // status read detects it first, the identified batch gets a retryable
        // rejection instead. Neither path may earn an accepted receipt.
        switch failed {
        case .refusal(let refusal):
            #expect(refusal.code == "local_io")
        case .message:
            let rejection = try reply(failed)
            #expect(rejection["result"] as? String == "rejected")
            #expect(rejection["reason"] as? String == "resource_exhausted")
            #expect(rejection["class"] as? String == "retryable")
        }
        let state = try decodedState(fixture.owner.authority.status(), projection: fixture.projection)
        #expect(state.capture == "unavailable")
        #expect(state.destinationGeneration == nil)
        #expect(state.periodId == nil)
        #expect(state.delivery == "failed")
        #expect(state.failure != nil)
        #expect(try Data(contentsOf: fileURL) == acceptedBytes)
        fixture.owner.stop()
    }

    @Test func fullStaleAndTransportFailureRoundTripTogether() async throws {
        let transport = LifecycleTransport()
        let fixture = try fixture(transport: transport)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        fixture.pause.set(true)
        await fixture.owner.start()
        await fixture.clock.waitUntilSleeping()
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let accepted = try reply(await fixture.owner.accept(
            bytes: batch(generation, id: "35353535353535353535353535353535", queuedAtMs: 1_700_000_100_000),
            direction: "extension_to_host"
        ))
        let periodId = try #require(accepted["period_id"] as? String)
        let payload = fixture.owner.store.periodFileURL(for: periodId)
        fixture.clock.advance(seconds: 7 * 24 * 60 * 60 + 301)
        #expect(await waitForPeriodState(fixture, periodId: periodId, state: "finalized"))
        _ = fixture.owner.authority.status()
        fixture.pause.set(false)
        await fixture.updateRoute(.held)
        await fixture.updateRoute(.url("http://127.0.0.1:49321"))
        #expect(await transport.waitForAttempts(1))
        fixture.injector.setSizeOverride { url, actual in
            url.lastPathComponent == "intake.sqlite" ? fixture.projection.policy.spoolBytes : actual
        }
        let state = try decodedState(fixture.owner.authority.status(), projection: fixture.projection)
        #expect(state.capture == "intake_off")
        #expect(state.delivery == "failed")
        #expect(state.failure != nil)
        #expect(state.custodyFull)
        #expect(state.custodyStale)
        #expect(FileManager.default.fileExists(atPath: payload.path))
        fixture.owner.stop()
    }

    @Test func staleCustodyStillAcceptsAndUploadsAcrossWallRollback() async throws {
        let transport = LifecycleTransport()
        transport.setOutcomeSuccess(true)
        let fixture = try fixture(transport: transport)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        fixture.pause.set(true)
        await fixture.owner.start()
        await fixture.clock.waitUntilSleeping()
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let first = try reply(await fixture.owner.accept(
            bytes: batch(generation, id: "36363636363636363636363636363636", queuedAtMs: 1_700_000_100_000),
            direction: "extension_to_host"
        ))
        let firstPeriodId = try #require(first["period_id"] as? String)
        fixture.clock.advance(seconds: 7 * 24 * 60 * 60 + 301)
        #expect(await waitForPeriodState(fixture, periodId: firstPeriodId, state: "finalized"))
        let staleStatus = fixture.owner.authority.status()
        let custody = try #require(staleStatus["custody"] as? [String: Bool])
        #expect(custody["stale"] == true)
        let freshQueuedAt = UInt64(fixture.clock.wallNow().timeIntervalSince1970 * 1000)
        let second = try reply(await fixture.owner.accept(
            bytes: batch(generation, id: "37373737373737373737373737373737", queuedAtMs: freshQueuedAt),
            direction: "extension_to_host"
        ))
        #expect(second["result"] as? String == "accepted")
        let secondPeriodId = try #require(second["period_id"] as? String)
        let firstPayload = fixture.owner.store.periodFileURL(for: firstPeriodId)
        let secondPayload = fixture.owner.store.periodFileURL(for: secondPeriodId)
        #expect(FileManager.default.fileExists(atPath: firstPayload.path))
        // An ordinary `.ok` POST on the admitted route is an authoritative receipt
        // and releases each period it proves, the stale one included.
        fixture.pause.set(false)
        fixture.clock.advance(seconds: 301)
        #expect(await transport.waitForAttempts(2))
        #expect(await waitForPeriodState(fixture, periodId: firstPeriodId, state: "delivered"))
        #expect(await waitForPeriodState(fixture, periodId: secondPeriodId, state: "delivered"))
        #expect(FileManager.default.fileExists(atPath: firstPayload.path) == false)
        #expect(FileManager.default.fileExists(atPath: secondPayload.path) == false)
        // With nothing held, a wall-clock rollback cannot bring stale custody back.
        fixture.clock.setWallDate(Date(timeIntervalSince1970: 1_600_000_000))
        let rolledBack = try decodedState(fixture.owner.authority.status(), projection: fixture.projection)
        #expect(!rolledBack.custodyStale)
        fixture.owner.stop()
    }

    @Test func failedFloorAndAgePersistenceCloseAdmissionWithoutLosingCustody() async throws {
        for failAt in [2, 5] {
            let fixture = try fixture()
            defer { try? FileManager.default.removeItem(at: fixture.root) }
            fixture.pause.set(true)
            await fixture.owner.start()
            await fixture.clock.waitUntilSleeping()
            let generation = try #require(fixture.owner.store.getDestinationGeneration())
            let first = try reply(await fixture.owner.accept(
                bytes: batch(generation, id: String(format: "%032x", 0x380 + failAt), queuedAtMs: 1_700_000_100_000),
                direction: "extension_to_host"
            ))
            let periodId = try #require(first["period_id"] as? String)
            let fileURL = fixture.owner.store.periodFileURL(for: periodId)
            let originalBytes = try Data(contentsOf: fileURL)
            fixture.clock.advance(seconds: 1)
            let steps = Counter()
            fixture.injector.setFailure { point in
                if point == .step && steps.increment() == failAt { throw LifecycleInjectedFailure.injected }
            }
            let failed = try reply(await fixture.owner.accept(
                bytes: batch(generation, id: String(format: "%032x", 0x390 + failAt), queuedAtMs: 1_700_000_101_000),
                direction: "extension_to_host"
            ))
            fixture.injector.setFailure(nil)
            #expect(failed["result"] as? String == "rejected")
            #expect(fixture.owner.store.storeIsFailed())
            #expect(try Data(contentsOf: fileURL) == originalBytes)
            #expect(fixture.owner.authority.isAdmissionOpen() == false)
            fixture.owner.stop()
        }
    }

    @Test func retryableTransportFailureGetsOneOwnerScheduledRetry() async throws {
        let transport = LifecycleTransport()
        let fixture = try fixture(transport: transport)
        defer { fixture.owner.stop(); try? FileManager.default.removeItem(at: fixture.root) }
        await fixture.owner.start()
        await fixture.clock.waitUntilSleeping()
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let accepted = try reply(await fixture.owner.accept(
            bytes: batch(generation, id: "38383838383838383838383838383838", queuedAtMs: 1_700_000_100_000),
            direction: "extension_to_host"
        ))
        let periodId = try #require(accepted["period_id"] as? String)
        fixture.clock.advance(seconds: 301)
        #expect(await transport.waitForAttempts(1))
        #expect(await waitForPeriodState(fixture, periodId: periodId, state: "finalized"))
        #expect(await waitForDeliveryState(fixture, state: "failed"))
        let failed = try decodedState(fixture.owner.authority.status(), projection: fixture.projection)
        #expect(failed.delivery == "failed")
        #expect(failed.failure != nil)

        transport.setOutcomeSuccess(true)
        await fixture.updateRoute(.held)
        await fixture.updateRoute(.url("http://127.0.0.1:49321"))
        #expect(await transport.waitForAttempts(2))
        try await Task.sleep(for: .milliseconds(100))
        #expect(transport.attempts == 2)
        #expect(transport.maxConcurrent == 1)
        fixture.owner.stop()
    }

    @Test(arguments: [false, true])
    func deliveredCleanupKeepsDuplicateBeyondTheOldRetentionHorizon(removed: Bool) async throws {
        let transport = LifecycleTransport()
        if removed { transport.setOutcomeSegmentRemoved() } else { transport.setOutcomeSuccess(true) }
        let fixture = try fixture(transport: transport)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        fixture.pause.set(true)
        await fixture.owner.start()
        await fixture.clock.waitUntilSleeping()
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let firstBytes = batch(generation, id: "39393939393939393939393939393939", queuedAtMs: 1_700_000_100_000)
        let accepted = try reply(await fixture.owner.accept(bytes: firstBytes, direction: "extension_to_host"))
        let deliveredPeriodId = try #require(accepted["period_id"] as? String)
        fixture.clock.advance(seconds: 301)
        #expect(await waitForPeriodState(fixture, periodId: deliveredPeriodId, state: "finalized"))
        fixture.pause.set(false)
        await fixture.updateRoute(.held)
        await fixture.updateRoute(.url("http://127.0.0.1:49321"))
        #expect(await transport.waitForAttempts(1))
        if !removed {
            let storedBinding = try fixture.owner.store.storedDeliveryBinding(periodId: deliveredPeriodId)
            let binding = try #require(storedBinding)
            transport.setDayListing(matchingListing(binding.ack))
            await fixture.updateRoute(.held)
            await fixture.updateRoute(.url("http://127.0.0.1:49321"))
        }
        #expect(await waitForPeriodState(fixture, periodId: deliveredPeriodId, state: removed ? "removed" : "delivered"))
        let deliveredAt = try #require(fixture.owner.store.getPeriod(periodId: deliveredPeriodId)?.deliveredAtMs)
        #expect(try reply(await fixture.owner.accept(bytes: firstBytes, direction: "extension_to_host"))["result"] as? String == "duplicate")

        transport.setOutcomeSuccess(false)
        let heldGeneration = try #require(fixture.owner.store.getDestinationGeneration())
        let heldReply = try reply(await fixture.owner.accept(
            bytes: batch(heldGeneration, id: "3a3a3a3a3a3a3a3a3a3a3a3a3a3a3a3a", queuedAtMs: UInt64(fixture.clock.wallNow().timeIntervalSince1970 * 1000)),
            direction: "extension_to_host"
        ))
        let heldPeriodId = try #require(heldReply["period_id"] as? String)
        let heldPayload = fixture.owner.store.periodFileURL(for: heldPeriodId)
        fixture.clock.advance(seconds: 301)
        #expect(await waitForPeriodState(fixture, periodId: heldPeriodId, state: "finalized"))
        #expect(await transport.waitForAttempts(2))

        let horizon600 = deliveredAt + 600_000
        let nowAfterSecondBoundary = UInt64(fixture.clock.wallNow().timeIntervalSince1970 * 1000)
        if horizon600 > nowAfterSecondBoundary {
            fixture.clock.advance(seconds: Double(horizon600 - nowAfterSecondBoundary) / 1000)
        }
        #expect(try reply(await fixture.owner.accept(bytes: firstBytes, direction: "extension_to_host"))["result"] as? String == "duplicate")

        let horizonBeforeExpiry = deliveredAt + 1_199_000
        let nowBeforeExpiry = UInt64(fixture.clock.wallNow().timeIntervalSince1970 * 1000)
        if horizonBeforeExpiry > nowBeforeExpiry {
            fixture.clock.advance(seconds: Double(horizonBeforeExpiry - nowBeforeExpiry) / 1000)
        }
        #expect(try reply(await fixture.owner.accept(bytes: firstBytes, direction: "extension_to_host"))["result"] as? String == "duplicate")

        let exactHorizon = deliveredAt + 1_200_000
        let nowAtHorizon = UInt64(fixture.clock.wallNow().timeIntervalSince1970 * 1000)
        if exactHorizon > nowAtHorizon {
            fixture.clock.advance(seconds: Double(exactHorizon - nowAtHorizon) / 1000)
        }
        #expect(try reply(await fixture.owner.accept(bytes: firstBytes, direction: "extension_to_host"))["result"] as? String == "duplicate")

        let sleepCount = fixture.clock.sleepCount()
        fixture.clock.advance(seconds: 301)
        #expect(await fixture.clock.waitForSleepCount(sleepCount + 1))
        #expect(fixture.owner.store.getPeriod(periodId: deliveredPeriodId) == nil)
        #expect(!FileManager.default.fileExists(atPath: fixture.owner.store.periodFileURL(for: deliveredPeriodId).deletingLastPathComponent().path))
        #expect(fixture.owner.store.getPeriod(periodId: heldPeriodId)?.state == "finalized")
        #expect(FileManager.default.fileExists(atPath: heldPayload.path))

        let newGeneration = try #require(fixture.owner.store.getDestinationGeneration())
        #expect(newGeneration == generation)
        let expiredReplay = try reply(await fixture.owner.accept(
            bytes: batch(newGeneration, id: "39393939393939393939393939393939", queuedAtMs: 1_700_000_100_000),
            direction: "extension_to_host"
        ))
        #expect(expiredReplay["result"] as? String == "duplicate")
        fixture.owner.stop()
    }

    @Test func duplicateRootKeysUseLastMemberWins() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        await fixture.owner.start()
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let bytes = Data("""
        {"type":"batch","destination_generation":"\(generation)","inst":"instance-one","batch_id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","batch_id":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","queued_at_ms":1700000100000,"records":[{"t":"segment_start","ts":1700000100000,"ctx":"context-one","blocks":[{"id":"block-one","text":"page"}]}]}
        """.utf8)
        guard case .accept(.batch(let decoded)) = BrowserPayloadDecoder.decode(
            bytes: bytes,
            direction: "extension_to_host",
            projection: fixture.projection
        ) else {
            Issue.record("duplicate root key payload did not decode")
            return
        }
        #expect(Data(decoded.batchId.utf8) == Data("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb".utf8))

        let duplicateRecordField = Data("""
        {"type":"batch","destination_generation":"\(generation)","inst":"instance-one","batch_id":"12121212121212121212121212121212","queued_at_ms":1700000100000,"records":[{"t":"segment_start","ts":1700000100000,"ctx":"context-one","ctx":"","blocks":[{"id":"block-one","text":"page"}]}]}
        """.utf8)
        guard case .refuse(let recordRefusal) = BrowserPayloadDecoder.decode(
            bytes: duplicateRecordField,
            direction: "extension_to_host",
            projection: fixture.projection
        ) else {
            Issue.record("duplicate record key did not use the last member")
            return
        }
        #expect(recordRefusal.field == "ctx")
        fixture.owner.stop()
    }

    @Test func opaqueIdentifiersCompareExactUTF8() async throws {
        let fixture = try fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        await fixture.owner.start()
        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let composed = String(UnicodeScalar(0x00E9)!)
        let decomposed = String(UnicodeScalar(0x0065)!) + String(UnicodeScalar(0x0301)!)
        let instanceBytes = Data("""
        {"type":"batch","destination_generation":"\(generation)","inst":"\(composed)","batch_id":"eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee","queued_at_ms":1700000100000,"records":[{"t":"segment_start","ts":1700000100000,"ctx":"context-one","inst":"\(decomposed)","blocks":[{"id":"block-one","text":"page"}]}]}
        """.utf8)
        guard case .refuse(let instanceRefusal) = BrowserPayloadDecoder.decode(
            bytes: instanceBytes,
            direction: "extension_to_host",
            projection: fixture.projection
        ) else {
            Issue.record("canonically equivalent instance ids were treated as identical")
            return
        }
        #expect(instanceRefusal.field == "inst")

        let contextBytes = Data("""
        {"type":"batch","destination_generation":"\(generation)","inst":"instance-one","batch_id":"ffffffffffffffffffffffffffffffff","queued_at_ms":1700000100000,"records":[{"t":"delta","ts":1700000100000,"ctx":"\(composed)","op":"add","block":{"id":"block-one","text":"first"}},{"t":"delta","ts":1700000100001,"ctx":"\(decomposed)","op":"add","block":{"id":"block-two","text":"second"}}]}
        """.utf8)
        guard case .refuse(let contextRefusal) = BrowserPayloadDecoder.decode(
            bytes: contextBytes,
            direction: "extension_to_host",
            projection: fixture.projection
        ) else {
            Issue.record("canonically equivalent context ids were treated as identical")
            return
        }
        #expect(contextRefusal.code == "mixed_context")
        fixture.owner.stop()
    }

    @Test func intakeOffAtStartupCreatesZeroPeriodsZeroSleepsAndValidatesDirectAuthorityStatus() async throws {
        let offFixture = try fixture(intakeEnabled: false)
        defer { offFixture.owner.stop(); try? FileManager.default.removeItem(at: offFixture.root) }
        await offFixture.owner.start()

        #expect(offFixture.owner.store.getOpenPeriodId() == nil)
        let periodEntries = try FileManager.default.contentsOfDirectory(
            at: offFixture.root.appendingPathComponent("periods", isDirectory: true),
            includingPropertiesForKeys: nil
        )
        #expect(periodEntries.isEmpty)
        #expect(offFixture.clock.sleepCount() == 0)

        // Direct authority.status() AND owner.projectedStatus() must both pass strict schema validation.
        let directStatus = offFixture.owner.authority.status()
        _ = try BrowserPayloadDecoder.validatedHostMessage(directStatus, projection: offFixture.projection)
        #expect(directStatus["capture"] as? String == "intake_off")
        #expect(directStatus["period_id"] is NSNull)

        let projectedData = try #require(await offFixture.owner.projectedStateData())
        let projectedStatus = try #require(try JSONSerialization.jsonObject(with: projectedData) as? [String: Any])
        #expect(projectedStatus["capture"] as? String == "intake_off")
        #expect(projectedStatus["period_id"] is NSNull)

        // Steady-state GC and status reads within ageFloorDeferMs (< 60 s) must produce 0 SQLite writes/transactions.
        let counterBefore = try sqliteChangeCounter(at: offFixture.root)
        let writePoints = Counter()
        offFixture.injector.setFailure { point in
            if point == .begin || point == .commit || point == .write || point == .sync {
                _ = writePoints.increment()
            }
        }
        offFixture.clock.advance(seconds: 30)
        offFixture.owner.store.garbageCollectSettledPeriods()
        _ = offFixture.owner.authority.status()
        offFixture.injector.setFailure(nil)
        #expect(writePoints.current == 0)
        #expect(try sqliteChangeCounter(at: offFixture.root) == counterBefore)
        #expect(offFixture.clock.sleepCount() == 0)

        // Negative control: intakeEnabled == true opens a period, arms the boundary waiter, and advances SQLite writes on boundary.
        let onFixture = try fixture(intakeEnabled: true)
        defer { onFixture.owner.stop(); try? FileManager.default.removeItem(at: onFixture.root) }
        await onFixture.owner.start()
        #expect(await onFixture.clock.waitForSleepCount(1))
        #expect(onFixture.owner.store.getOpenPeriodId() != nil)
        let onCounterBefore = try sqliteChangeCounter(at: onFixture.root)
        onFixture.clock.advance(seconds: 301)
        #expect(await onFixture.clock.waitForSleepCount(2))
        #expect(try sqliteChangeCounter(at: onFixture.root) > onCounterBefore)
    }

    @Test func nearQuotaOffToOnRemainsSchemaValidWithoutNullPermittedPeriod() async throws {
        // Hold 1 small finalized period (heldPayloadBytes > 0) so isQuotaFullLocked() only adds
        // +2 bytes while opening a new period in ensureOpenPeriodLocked() adds full per-period overhead.
        let fixture = try fixture(syncPaused: { true }, intakeEnabled: true)
        defer { fixture.owner.stop(); try? FileManager.default.removeItem(at: fixture.root) }
        await fixture.owner.start()
        #expect(await fixture.clock.waitForSleepCount(1))
        let gen = try #require(fixture.owner.store.getDestinationGeneration())
        let heldReply = try reply(await fixture.owner.accept(
            bytes: batch(gen, id: "a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9", queuedAtMs: 1_700_000_100_000),
            direction: "extension_to_host"
        ))
        let heldPeriodID = try #require(heldReply["period_id"] as? String)
        await fixture.owner.setIntakeEnabled(false)
        fixture.clock.advance(seconds: 301)
        #expect(await waitForPeriodState(fixture, periodId: heldPeriodID, state: "finalized"))
        #expect(fixture.owner.store.getOpenPeriodId() == nil)

        // Calibrate exact non-intake.sqlite footprint using a probe above metadataReservationBytes,
        // then place footprint 4 KiB below spoolBytes: isQuotaFull() is false, while
        // ensureOpenPeriodLocked() exceeds spoolBytes and throws .resourceExhausted.
        let dbURL = fixture.root.appendingPathComponent("intake.sqlite")
        let probeSize = max(16 * 1024 * 1024, fixture.projection.policy.spoolBytes / 2)
        fixture.injector.setSizeOverride { url, actual in
            url.standardizedFileURL == dbURL.standardizedFileURL ? probeSize : actual
        }
        let nonDBFootprint = fixture.owner.store.projectedSpoolBytes() - probeSize
        let nearLimitDBSize = max(0, fixture.projection.policy.spoolBytes - nonDBFootprint - 4_096)
        fixture.injector.setSizeOverride { url, actual in
            url.standardizedFileURL == dbURL.standardizedFileURL ? nearLimitDBSize : actual
        }
        #expect(fixture.owner.store.isQuotaFull() == false)

        await fixture.owner.setIntakeEnabled(true)
        #expect(fixture.owner.store.getOpenPeriodId() == nil)
        let directStatus = fixture.owner.authority.status()
        _ = try BrowserPayloadDecoder.validatedHostMessage(directStatus, projection: fixture.projection)
        #expect(directStatus["capture"] as? String == "intake_off")
        #expect(directStatus["failure"] as? String == "resource_exhausted")
        #expect(directStatus["period_id"] is NSNull)

        let projectedData = try #require(await fixture.owner.projectedStateData())
        let projected = try #require(try JSONSerialization.jsonObject(with: projectedData) as? [String: Any])
        #expect(projected["capture"] as? String == "intake_off")
        #expect(projected["failure"] as? String == "resource_exhausted")
    }

    @Test func toggleOffWithNonEmptyOpenPeriodFinalizesDeliversGCsOnSecondBoundaryThenParks() async throws {
        let transport = LifecycleTransport()
        transport.setOutcomeSuccess(true)
        let fixture = try fixture(transport: transport, intakeEnabled: true)
        defer { fixture.owner.stop(); try? FileManager.default.removeItem(at: fixture.root) }
        await fixture.owner.start()
        #expect(await fixture.clock.waitForSleepCount(1))

        let generation = try #require(fixture.owner.store.getDestinationGeneration())
        let accepted = try reply(await fixture.owner.accept(
            bytes: batch(generation, id: "a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1", queuedAtMs: 1_700_000_100_000),
            direction: "extension_to_host"
        ))
        let periodID = try #require(accepted["period_id"] as? String)
        let expectedBytes = try Data(contentsOf: fixture.owner.store.periodFileURL(for: periodID))
        let expectedHash = SHA256.hash(data: expectedBytes).map { String(format: "%02x", $0) }.joined()

        await fixture.owner.setIntakeEnabled(false)
        #expect(fixture.clock.sleepCount() == 1)

        // Boundary #1: finalizes P1 with exact bytes + SHA-256, opens NO replacement, delivers P1, arms 1 GC sleep.
        fixture.clock.advance(seconds: 301)
        #expect(await transport.waitForAttempts(1))
        // The attempt counts when the upload starts, and its receipt is stored once it ends.
        #expect(await waitForDurableAck(fixture, periodId: periodID))
        let binding = try #require(try fixture.owner.store.storedDeliveryBinding(periodId: periodID))
        transport.setDayListing(matchingListing(binding.ack))
        await fixture.updateRoute(.held)
        await fixture.updateRoute(.url("http://127.0.0.1:49321"))
        #expect(await waitForPeriodState(fixture, periodId: periodID, state: "delivered"))
        #expect(fixture.owner.store.getOpenPeriodId() == nil)
        #expect(transport.hashes.first == expectedHash)
        #expect(await fixture.clock.waitForSleepCount(2))

        // Boundary #2: GC removes P1's row, ack, and directory, then boundary waiter parks cleanly.
        fixture.clock.advance(seconds: 301)
        let deadline = ContinuousClock.now + .seconds(2)
        while fixture.owner.store.getPeriod(periodId: periodID) != nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(fixture.owner.store.getPeriod(periodId: periodID) == nil)
        let periodsLeft = try FileManager.default.contentsOfDirectory(
            at: fixture.root.appendingPathComponent("periods", isDirectory: true),
            includingPropertiesForKeys: nil
        )
        #expect(periodsLeft.isEmpty)
        let sleepsAfterGC = fixture.clock.sleepCount()
        fixture.clock.advance(seconds: 600)
        try await Task.sleep(for: .milliseconds(40))
        #expect(fixture.clock.sleepCount() == sleepsAfterGC)
    }

    @Test func toggleOffEmptyPeriodParksAndReenablingAfterIdleReusesAdvertisedPeriod() async throws {
        let transport = LifecycleTransport()
        transport.setOutcomeSuccess(true)
        let fixture = try fixture(transport: transport, intakeEnabled: true)
        defer { fixture.owner.stop(); try? FileManager.default.removeItem(at: fixture.root) }
        await fixture.owner.start()
        #expect(await fixture.clock.waitForSleepCount(1))
        let initialPeriod = try #require(fixture.owner.store.getOpenPeriodId())

        // Turning OFF with an empty open period discards+GCs at boundary #1 with no replacement and parks.
        await fixture.owner.setIntakeEnabled(false)
        fixture.clock.advance(seconds: 301)
        let deadline = ContinuousClock.now + .seconds(2)
        while fixture.owner.store.getPeriod(periodId: initialPeriod) != nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(fixture.owner.store.getOpenPeriodId() == nil)
        #expect(fixture.owner.store.getPeriod(periodId: initialPeriod) == nil)
        let periodsAfterOff = try FileManager.default.contentsOfDirectory(
            at: fixture.root.appendingPathComponent("periods", isDirectory: true),
            includingPropertiesForKeys: nil
        )
        #expect(periodsAfterOff.isEmpty)
        try await Task.sleep(for: .milliseconds(40))
        #expect(fixture.clock.sleepCount() == 1)

        // Advance >5 min while parked, then re-enable ON: waiter must re-arm and first batch must commit into advertised P2.
        fixture.clock.advance(seconds: 600)
        await fixture.owner.setIntakeEnabled(true)
        #expect(await fixture.clock.waitForSleepCount(2))

        let hello = Data(#"{"type":"hello","protocol":1,"version":"1.0.0","brand":"chrome","inst":"desktop_inst_1"}"#.utf8)
        let helloAck = try reply(await fixture.owner.accept(bytes: hello, direction: "extension_to_host"))
        #expect(helloAck["capture"] as? String == "permitted")
        let advertisedPeriod = try #require(helloAck["period_id"] as? String)
        let generation = try #require(helloAck["destination_generation"] as? String)

        let nowMs = UInt64(fixture.clock.wallNow().timeIntervalSince1970 * 1000)
        let accepted = try reply(await fixture.owner.accept(
            bytes: batch(generation, id: "b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2", queuedAtMs: nowMs),
            direction: "extension_to_host"
        ))
        #expect(accepted["result"] as? String == "accepted")
        #expect(accepted["period_id"] as? String == advertisedPeriod)
        let dirs = try FileManager.default.contentsOfDirectory(
            at: fixture.root.appendingPathComponent("periods", isDirectory: true),
            includingPropertiesForKeys: nil
        )
        #expect(dirs.map(\.lastPathComponent) == [advertisedPeriod])

        fixture.clock.advance(seconds: 301)
        #expect(await transport.waitForAttempts(1))
    }

    @Test func unpairedReloadWritesZeroUnpairedToPairedKeepsPeriodAndUnpairPreservesCustody() async throws {
        // 1. Reopening an already-unpaired spool executes 0 SQLite writes/steps in reconcileIdentity(nil, .reload).
        let firstUnpaired = try fixture(token: nil, intakeEnabled: true)
        defer { firstUnpaired.owner.stop(); try? FileManager.default.removeItem(at: firstUnpaired.root) }
        await firstUnpaired.owner.start()
        #expect(firstUnpaired.clock.sleepCount() == 0)
        #expect(firstUnpaired.owner.store.getOpenPeriodId() == nil)
        await firstUnpaired.owner.stopAndDrain()

        let stepCounter = Counter()
        let reopenedStore = try BrowserIntakeStore(
            rootURL: firstUnpaired.root,
            projection: firstUnpaired.projection,
            ioInjector: {
                let injector = BrowserIntakeIOInjector()
                injector.setFailure { point in
                    if point == .step { _ = stepCounter.increment() }
                }
                return injector
            }(),
            ageClock: { firstUnpaired.clock.ageStamp() }
        )
        let stepsBefore = stepCounter.current
        let dbCounterBefore = try sqliteChangeCounter(at: firstUnpaired.root)
        _ = try reopenedStore.reconcileIdentity(nil, mode: .reload, nowMs: 1_700_000_200_000)
        #expect(stepCounter.current == stepsBefore)
        #expect(try sqliteChangeCounter(at: firstUnpaired.root) == dbCounterBefore)

        // Negative control: unpairing a paired spool increments both SQLite change counter and .step hooks.
        _ = try reopenedStore.reconcileIdentity("pair-temp", mode: .replace, nowMs: 1_700_000_200_000)
        let stepsBeforeUnpair = stepCounter.current
        let dbCounterBeforeUnpair = try sqliteChangeCounter(at: firstUnpaired.root)
        _ = try reopenedStore.reconcileIdentity(nil, mode: .replace, nowMs: 1_700_000_201_000)
        #expect(stepCounter.current > stepsBeforeUnpair)
        #expect(try sqliteChangeCounter(at: firstUnpaired.root) > dbCounterBeforeUnpair)

        // 2. Unpaired -> Paired after >5 min idle arms waiter and keeps advertised period.
        let pairFixture = try fixture(token: nil, intakeEnabled: true)
        defer { pairFixture.owner.stop(); try? FileManager.default.removeItem(at: pairFixture.root) }
        await pairFixture.owner.start()
        #expect(pairFixture.clock.sleepCount() == 0)
        pairFixture.clock.advance(seconds: 600)
        try pairFixture.owner.credentialWillChange()
        try pairFixture.owner.credentialDidChange(identityToken: "new-pair-after-idle")
        #expect(await pairFixture.clock.waitForSleepCount(1))

        let hello = Data(#"{"type":"hello","protocol":1,"version":"1.0.0","brand":"chrome","inst":"desktop_inst_1"}"#.utf8)
        let ack = try reply(await pairFixture.owner.accept(bytes: hello, direction: "extension_to_host"))
        let advertisedPeriod = try #require(ack["period_id"] as? String)
        let generation = try #require(ack["destination_generation"] as? String)
        let nowMs = UInt64(pairFixture.clock.wallNow().timeIntervalSince1970 * 1000)
        let accepted = try reply(await pairFixture.owner.accept(
            bytes: batch(generation, id: "c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3", queuedAtMs: nowMs),
            direction: "extension_to_host"
        ))
        #expect(accepted["period_id"] as? String == advertisedPeriod)

        // 3. Unpairing while holding data keeps boundary waiter armed to finalize locally without replacement,
        // and parks cleanly once the held pages are gone and the next boundary pass is crossed.
        try pairFixture.owner.credentialWillChange()
        try pairFixture.owner.credentialDidChange(identityToken: nil)
        pairFixture.clock.advance(seconds: 301)
        #expect(await waitForPeriodState(pairFixture, periodId: advertisedPeriod, state: "finalized"))
        #expect(pairFixture.owner.store.getOpenPeriodId() == nil)
        #expect(await pairFixture.clock.waitForSleepCount(2))

        let pairStore = pairFixture.owner.store
        #expect(pairStore.offeredForDiscard() == [])
        let held = try #require(pairStore.getPeriod(periodId: advertisedPeriod))
        let proof = BrowserIngestAck(generation: generation, periodId: advertisedPeriod,
            sha256: try #require(held.fileSha256), size: UInt64(held.committedLength), metadata: nil,
            requestedDay: try #require(held.requestedDay), requestedSegment: try #require(held.requestedSegment),
            canonicalKey: held.requestedSegment, status: .ok)
        try pairStore.publishDeliveryAck(proof)
        try pairStore.releaseProven(periodId: advertisedPeriod, binding: proof, nowMs: pairStore.getFloorMs())
        let sleepsBeforeFinalBoundary = pairFixture.clock.sleepCount()
        pairFixture.clock.advance(seconds: 301)
        try await Task.sleep(for: .milliseconds(50))
        // After the boundary pass GCs the delivered work, no further sleeps register.
        let sleepsAfterPark = pairFixture.clock.sleepCount()
        #expect(sleepsAfterPark <= sleepsBeforeFinalBoundary + 1)
        pairFixture.clock.advance(seconds: 600)
        try await Task.sleep(for: .milliseconds(40))
        #expect(pairFixture.clock.sleepCount() == sleepsAfterPark)
    }

    @Test func ownerDiscardFailedStoreAndCrashRestartOffBehaveDurably() async throws {
        // 1. Owner-discarded period while OFF does not spin forever and keeps duplicate receipt.
        let discardFixture = try fixture(syncPaused: { true }, intakeEnabled: true)
        defer { discardFixture.owner.stop(); try? FileManager.default.removeItem(at: discardFixture.root) }
        await discardFixture.owner.start()
        #expect(await discardFixture.clock.waitForSleepCount(1))
        let gen = try #require(discardFixture.owner.store.getDestinationGeneration())
        let firstBytes = batch(gen, id: "d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4", queuedAtMs: 1_700_000_100_000)
        let firstReply = try reply(await discardFixture.owner.accept(bytes: firstBytes, direction: "extension_to_host"))
        let discardedID = try #require(firstReply["period_id"] as? String)
        await discardFixture.owner.setIntakeEnabled(false)
        discardFixture.clock.advance(seconds: 301)
        #expect(await waitForPeriodState(discardFixture, periodId: discardedID, state: "finalized"))
        #expect(await discardFixture.clock.waitForSleepCount(2))
        discardFixture.owner.store.markRefused([discardedID])
        #expect(discardFixture.owner.store.discardOffered() == .removed)
        discardFixture.clock.advance(seconds: 301)
        try await Task.sleep(for: .milliseconds(40))
        #expect(discardFixture.clock.sleepCount() == 2)
        let replay = try reply(await discardFixture.owner.accept(bytes: firstBytes, direction: "extension_to_host"))
        #expect(replay["result"] as? String == "duplicate")
        discardFixture.clock.advance(seconds: 600)
        try await Task.sleep(for: .milliseconds(40))
        #expect(discardFixture.clock.sleepCount() == 2)

        // 2. Failed store parks boundary waiter AND runDelivery propagates getAllFinalizedPeriods() failure via statusChangeHandler.
        let failedFixture = try fixture(intakeEnabled: false)
        defer { failedFixture.owner.stop(); try? FileManager.default.removeItem(at: failedFixture.root) }
        let notifications = Counter()
        await failedFixture.owner.setStatusChangeHandler { _ = notifications.increment() }
        await failedFixture.owner.start()
        try await Task.sleep(for: .milliseconds(30))
        let beforeFailNotify = notifications.current
        failedFixture.injector.setFailure { point in
            if point == .step { throw BrowserIntakeStoreError.localIO }
        }
        await failedFixture.owner.scheduleDelivery()
        let failDeadline = ContinuousClock.now + .seconds(2)
        while notifications.current == beforeFailNotify && ContinuousClock.now < failDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(notifications.current > beforeFailNotify)
        #expect(failedFixture.owner.store.storeIsFailed() == true)
        #expect(failedFixture.owner.store.hasPendingBoundaryWork() == false)
        failedFixture.injector.setFailure(nil)
        await failedFixture.owner.setIntakeEnabled(true)
        try await Task.sleep(for: .milliseconds(40))
        #expect(failedFixture.clock.sleepCount() == 0)
        let failedStatus = failedFixture.owner.authority.status()
        #expect(failedStatus["capture"] as? String == "unavailable")
        #expect(failedStatus["failure"] as? String == "local_io")

        // 2b. Superseded boundary waiter (via systemTimeZoneChanged() and setIntakeEnabled(false))
        // must reject stale taskID wakeups with 0 authority.poll() / SQLite mutations while keeping replacement armed.
        let cancelFixture = try fixture(intakeEnabled: true)
        defer { cancelFixture.owner.stop(); try? FileManager.default.removeItem(at: cancelFixture.root) }
        await cancelFixture.owner.start()
        #expect(await cancelFixture.clock.waitForSleepCount(1))
        let firstWaiter = await cancelFixture.owner.boundaryTaskIdentityForTesting()

        // Timezone transition supersedes firstWaiter and arms a replacement waiter.
        let currentZone = cancelFixture.clock.timeZone()
        let nextZone = currentZone.secondsFromGMT() == 0
            ? TimeZone(identifier: "Asia/Tokyo")!
            : TimeZone(secondsFromGMT: 0)!
        cancelFixture.clock.setTimeZone(nextZone)
        await cancelFixture.owner.triggerSystemTimeZoneChangedForTesting()
        #expect(await cancelFixture.clock.waitForSleepCount(2))
        let secondWaiter = await cancelFixture.owner.boundaryTaskIdentityForTesting()
        #expect(secondWaiter.taskID != firstWaiter.taskID)

        // Advance wall clock without firing sleepers? Exercise stale firstWaiter directly against boundaryDidPass:
        // must return false and leave the open period and SQLite change counter untouched.
        let openBeforeStale = cancelFixture.owner.store.getOpenPeriodId()
        let counterBeforeStale = try sqliteChangeCounter(at: cancelFixture.root)
        let staleKeptRunning = await cancelFixture.owner.invokeBoundaryDidPassForTesting(
            epoch: firstWaiter.epoch,
            taskID: firstWaiter.taskID
        )
        #expect(staleKeptRunning == false)
        #expect(cancelFixture.owner.store.getOpenPeriodId() == openBeforeStale)
        #expect(try sqliteChangeCounter(at: cancelFixture.root) == counterBeforeStale)

        // Now clear open period and disable intake: supersedes secondWaiter and parks.
        try cancelFixture.owner.store.finalizePeriod(
            periodId: try #require(cancelFixture.owner.store.getOpenPeriodId()),
            reason: "test_clear",
            civilDate: cancelFixture.clock.wallNow(),
            timeZone: cancelFixture.clock.timeZone(),
            openReplacement: false
        )
        cancelFixture.owner.store.garbageCollectSettledPeriods()
        let counterBeforeCancel = try sqliteChangeCounter(at: cancelFixture.root)
        await cancelFixture.owner.setIntakeEnabled(false)
        let offStaleKeptRunning = await cancelFixture.owner.invokeBoundaryDidPassForTesting(
            epoch: secondWaiter.epoch,
            taskID: secondWaiter.taskID
        )
        #expect(offStaleKeptRunning == false)
        cancelFixture.clock.advance(seconds: 600)
        try await Task.sleep(for: .milliseconds(40))
        #expect(cancelFixture.clock.sleepCount() == 2)
        #expect(try sqliteChangeCounter(at: cancelFixture.root) == counterBeforeCancel)

        // 3a. Crash/restart with intakeEnabled == false over a stale empty open period discards+GCs at start() and parks (0 sleeps).
        let crashEmptyFixture = try fixture(intakeEnabled: true)
        defer { try? FileManager.default.removeItem(at: crashEmptyFixture.root) }
        let staleEmptyID = try #require(crashEmptyFixture.owner.store.getOpenPeriodId())
        // Simulate crash without stopAndFinalize (leave empty open period from an earlier 5-min window on disk).
        let restartedEmpty = try fixture(
            date: Date(timeIntervalSince1970: 1_700_000_700),
            intakeEnabled: false,
            existingRoot: crashEmptyFixture.root
        )
        defer { restartedEmpty.owner.stop() }
        await restartedEmpty.owner.start()
        #expect(restartedEmpty.owner.store.getPeriod(periodId: staleEmptyID) == nil)
        #expect(restartedEmpty.owner.store.getOpenPeriodId() == nil)
        #expect(restartedEmpty.clock.sleepCount() == 0)
        let emptyDirs = try FileManager.default.contentsOfDirectory(
            at: crashEmptyFixture.root.appendingPathComponent("periods", isDirectory: true),
            includingPropertiesForKeys: nil
        )
        #expect(emptyDirs.isEmpty)

        // 3b. Crash/restart with intakeEnabled == false over a pre-existing finalized non-empty period delivers, GCs, then parks.
        let crashHeldTransport = LifecycleTransport()
        crashHeldTransport.setOutcomeSuccess(true)
        let crashHeldFixture = try fixture(syncPaused: { true }, intakeEnabled: true)
        defer { try? FileManager.default.removeItem(at: crashHeldFixture.root) }
        await crashHeldFixture.owner.start()
        let heldGen = try #require(crashHeldFixture.owner.store.getDestinationGeneration())
        let heldAccepted = try reply(await crashHeldFixture.owner.accept(
            bytes: batch(heldGen, id: "e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5", queuedAtMs: 1_700_000_100_000),
            direction: "extension_to_host"
        ))
        let heldPeriodID = try #require(heldAccepted["period_id"] as? String)
        await crashHeldFixture.owner.stopAndDrain()

        let restartedHeld = try fixture(
            date: Date(timeIntervalSince1970: 1_700_000_700),
            transport: crashHeldTransport,
            intakeEnabled: false,
            existingRoot: crashHeldFixture.root
        )
        defer { restartedHeld.owner.stop() }
        await restartedHeld.owner.start()
        #expect(await crashHeldTransport.waitForAttempts(1))
        let heldBinding = try #require(try restartedHeld.owner.store.storedDeliveryBinding(periodId: heldPeriodID))
        crashHeldTransport.setDayListing(matchingListing(heldBinding.ack))
        await restartedHeld.updateRoute(.held)
        await restartedHeld.updateRoute(.url("http://127.0.0.1:49321"))
        #expect(await waitForPeriodState(restartedHeld, periodId: heldPeriodID, state: "delivered"))
        #expect(restartedHeld.owner.store.getOpenPeriodId() == nil)
        restartedHeld.clock.advance(seconds: 301)
        let gcDeadline = ContinuousClock.now + .seconds(2)
        while restartedHeld.owner.store.getPeriod(periodId: heldPeriodID) != nil && ContinuousClock.now < gcDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(restartedHeld.owner.store.getPeriod(periodId: heldPeriodID) == nil)
        let sleepsAfterRestartGC = restartedHeld.clock.sleepCount()
        restartedHeld.clock.advance(seconds: 600)
        try await Task.sleep(for: .milliseconds(40))
        #expect(restartedHeld.clock.sleepCount() == sleepsAfterRestartGC)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var current: Int { lock.withLock { value } }
    func increment() -> Int { lock.withLock { value += 1; return value } }
}

#endif
