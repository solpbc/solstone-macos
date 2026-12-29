// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

#if SOLSTONE_BROWSER_INTAKE_PREVIEW
import Darwin
import Foundation
import SolstoneCore
import Synchronization
import Testing
@testable import solstone

private func physicalRoot() throws -> URL {
    let root = URL(fileURLWithPath: "/private/var/tmp/bh-" + UUID().uuidString.prefix(12), isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                          attributes: [.posixPermissions: 0o700])
    return root
}

private func physicalPair() throws -> [Int32] {
    var pair: [Int32] = [-1, -1]
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw POSIXError(.EIO) }
    for fd in pair {
        var value: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &value, socklen_t(MemoryLayout<Int32>.size))
    }
    return pair
}

private func physicalRead(_ fd: Int32, limits: BrowserHostLimits = .helperFallback,
                          timeout: UInt64 = 2_000) async throws -> Data? {
    try await BrowserHostIO.perform {
        try NativeHostFrameIO.readFrame(from: fd, direction: .hostToExtension, limits: limits,
                                       firstByteTimeoutMs: timeout)?.body
    }
}

private func physicalWrite(_ body: Data, to fd: Int32) async throws {
    try await BrowserHostIO.perform {
        try NativeHostFrameIO.writeFrame(body, to: fd, direction: .extensionToHost, timeoutMs: 2_000)
    }
}

private func physicalObject(_ data: Data) throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private func physicalEOF(_ fd: Int32, timeout: UInt64 = 2_000) async throws -> Bool {
    let vendor = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("vendor")
    let projection = try BrowserContractProjection(rootURL: vendor)
    let deadline = DispatchTime.now().uptimeNanoseconds + timeout * 1_000_000
    for _ in 0..<8 {
        let now = DispatchTime.now().uptimeNanoseconds
        guard now < deadline else {
            Issue.record("Socket EOF was not observed before the absolute deadline")
            return false
        }
        let remaining = max(1, (deadline - now) / 1_000_000)
        let limits = BrowserHostLimits(extensionToHost: 33_554_432, hostToExtension: 65_536,
                                      control: 65_536, partialFrameMs: remaining)
        do {
            let data = try await BrowserHostIO.perform {
                try NativeHostFrameIO.readFrame(from: fd, direction: .hostToExtension, limits: limits,
                    firstByteTimeoutMs: remaining,
                    shouldCancel: { DispatchTime.now().uptimeNanoseconds >= deadline })?.body
            }
            guard let data else { return true }
            let object = try physicalObject(data)
            let type = object["type"] as? String
            guard type == "state" || type == "boundary" else {
                Issue.record("Socket EOF observation received an unexpected control: \(type ?? "missing type")")
                return false
            }
            // Status publication may have queued a valid period boundary before closure.
            _ = try BrowserPayloadDecoder.validatedHostMessage(object, projection: projection)
        } catch NativeHostFrameError.timedOut {
            Issue.record("Socket EOF was not observed before the IO deadline")
            return false
        }
    }
    Issue.record("Socket EOF observation exhausted its bounded control-message count")
    return false
}

private func physicalMessage(
    _ type: String, from fd: Int32, timeout: UInt64 = 2_000,
    matching predicate: ([String: Any]) -> Bool = { _ in true }
) async throws -> [String: Any] {
    for _ in 0..<8 {
        let object = try physicalObject(try #require(await physicalRead(fd, timeout: timeout)))
        if object["type"] as? String == type, predicate(object) { return object }
    }
    throw POSIXError(.EBADMSG)
}

private func physicalBatch(generation: String, inst: String, id: String) throws -> Data {
    try JSONSerialization.data(withJSONObject: [
        "type": "batch", "destination_generation": generation, "inst": inst, "batch_id": id,
        "queued_at_ms": UInt64(Date().timeIntervalSince1970 * 1_000),
        "records": [["t": "segment_start", "ts": 1, "ctx": inst + "-context", "inst": inst,
                     "blocks": [["id": "b", "text": "synthetic authority witness"]]]]
    ], options: [.sortedKeys])
}

private func physicalHello(_ fd: Int32, inst: String, brand: String = "chrome") async throws -> [String: Any] {
    try await physicalWrite(Data("{\"type\":\"local_hello\",\"brand\":\"chromium\",\"mode\":\"production\"}".utf8), to: fd)
    try await physicalWrite(Data("{\"type\":\"hello\",\"protocol\":1,\"version\":\"1.2.0\",\"brand\":\"\(brand)\",\"inst\":\"\(inst)\"}".utf8), to: fd)
    return try await physicalMessage("hello_ack", from: fd)
}

private func physicalWasReplaced(_ fd: Int32) async throws -> Bool {
    for _ in 0..<8 {
        do {
            guard let data = try await physicalRead(fd, timeout: 2_000) else { return true }
            let object = try physicalObject(data)
            if object["type"] as? String == "bye" {
                #expect(object["reason"] as? String == "replaced")
                return true
            }
        } catch NativeHostFrameError.timedOut { return false }
    }
    throw POSIXError(.EBADMSG)
}

private func physicalHelloGeneration(_ fd: Int32, inst: String) async throws -> String {
    let hello = try await physicalHello(fd, inst: inst)
    return try #require(hello["destination_generation"] as? String)
}

@Suite("BrowserHostFramedTransport")
struct BrowserHostFramedTransportTests {
    @Test func eofObserverDrainsAValidatedBoundaryBeforeClosure() async throws {
        let pair = try physicalPair()
        defer { for fd in pair { Darwin.close(fd) } }
        let vendor = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("vendor")
        let projection = try BrowserContractProjection(rootURL: vendor)
        let message = try BrowserPayloadDecoder.validatedHostMessage([
            "type": "boundary", "destination_generation": "observer-epoch", "period_id": "observer-period"
        ], projection: projection)
        let body = BrowserPayloadDecoder.encodeHostToExtension(message)
        try await BrowserHostIO.perform {
            try NativeHostFrameIO.writeFrame(body, to: pair[0], direction: .hostToExtension, timeoutMs: 2_000)
        }
        #expect(shutdown(pair[0], SHUT_WR) == 0)
        #expect(try await physicalEOF(pair[1]))
    }

    @Test func backpressureDoesNotInterleaveFrames() async throws {
        let pair = try physicalPair()
        defer { for fd in pair { Darwin.close(fd) } }
        var sendBuffer: Int32 = 4_096
        #expect(setsockopt(pair[0], SOL_SOCKET, SO_SNDBUF, &sendBuffer,
                          socklen_t(MemoryLayout<Int32>.size)) == 0)
        let limits = BrowserHostLimits(extensionToHost: 1_048_576, hostToExtension: 1_048_576,
                                      control: 65_536, partialFrameMs: 2_000)
        let outbound = BrowserHostOutbound(sink: FDByteSink(fd: pair[0], limits: limits))
        let first = Data(repeating: 65, count: 524_288)
        let second = Data(repeating: 66, count: 16_384)
        await outbound.enqueueReply(first, budgetRelease: {})
        await outbound.enqueueReply(second, budgetRelease: {})
        // A socket with a small send buffer forces the first serialized write to stall.
        try await Task.sleep(for: .milliseconds(100))
        #expect(try await physicalRead(pair[1], limits: limits) == first)
        #expect(try await physicalRead(pair[1], limits: limits) == second)
        await outbound.finish()
    }

    @Test func cancellationUnblocksPendingWrite() async throws {
        let pair = try physicalPair()
        defer { for fd in pair { Darwin.close(fd) } }
        var sendBuffer: Int32 = 4_096
        #expect(setsockopt(pair[0], SOL_SOCKET, SO_SNDBUF, &sendBuffer,
                          socklen_t(MemoryLayout<Int32>.size)) == 0)
        let limits = BrowserHostLimits(extensionToHost: 1_048_576, hostToExtension: 1_048_576,
                                      control: 65_536, partialFrameMs: 2_000)
        let outbound = BrowserHostOutbound(sink: FDByteSink(fd: pair[0], limits: limits))
        await outbound.enqueueReply(Data(repeating: 65, count: 1_048_576), budgetRelease: {})
        // Confirm bytes reached the peer while it intentionally does not drain them.
        let ready = try await BrowserHostIO.perform { () -> Bool in
            var probe = pollfd(fd: pair[1], events: Int16(POLLIN), revents: 0)
            return poll(&probe, 1, 1_000) > 0
        }
        #expect(ready)
        let started = ProcessInfo.processInfo.systemUptime
        await outbound.close()
        await outbound.flush()
        #expect(ProcessInfo.processInfo.systemUptime - started < 1)
    }

    @Test func closedOriginalDescriptorCannotRedirectOwnedWriter() async throws {
        let pair = try physicalPair()
        let original = pair[0]
        let sink = FDByteSink(fd: original, limits: .helperFallback)
        Darwin.close(original)
        let replacement = try physicalPair()
        defer { Darwin.close(pair[1]); for fd in replacement { Darwin.close(fd) } }
        // The replacement may reuse the original integer; sink's duplicate still owns the old socket.
        let data = Data("{\"type\":\"bye\",\"reason\":\"shutdown\"}".utf8)
        try await sink.write(data)
        #expect(try await physicalRead(pair[1]) == data)
        var probe = pollfd(fd: replacement[1], events: Int16(POLLIN), revents: 0)
        #expect(poll(&probe, 1, 0) == 0)
        sink.cancel()
    }
}

/// What a crash or force-quit leaves: the published socket and the fence naming it.
private func physicalLeftEndpoint(in root: URL, listening: Bool) throws -> Int32 {
    let endpoint = root.appendingPathComponent("host.sock")
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    var address = try #require(NativeHostEndpoint.address(endpoint.path))
    let bound = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    try #require(bound == 0 && chmod(endpoint.path, 0o600) == 0)
    if listening { try #require(listen(fd, 1) == 0) }
    var info = stat()
    try #require(lstat(endpoint.path, &info) == 0)
    let fence = root.appendingPathComponent("host.fence")
    try Data("\(UInt64(info.st_dev)):\(UInt64(info.st_ino))\n".utf8).write(to: fence)
    try #require(chmod(fence.path, 0o600) == 0)
    return fd
}

private func physicalInode(_ url: URL) -> ino_t? {
    var info = stat()
    return lstat(url.path, &info) == 0 ? info.st_ino : nil
}

@Suite("BrowserHostFenceFiles")
struct BrowserHostFenceFilesTests {
    @Test func listenerReclaimsTheSocketACrashLeft() throws {
        let root = try physicalRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        Darwin.close(try physicalLeftEndpoint(in: root, listening: false))
        let fence = BrowserHostEndpointFence(rootURL: root)
        defer { fence.release() }
        _ = try fence.bindListener()
        #expect(fence.inspectEndpoint() == .live)
    }

    @Test func listenerLeavesASocketThatAnswersInPlace() throws {
        let root = try physicalRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let live = try physicalLeftEndpoint(in: root, listening: true)
        defer { Darwin.close(live) }
        let endpoint = root.appendingPathComponent("host.sock")
        let before = physicalInode(endpoint)
        let fence = BrowserHostEndpointFence(rootURL: root)
        defer { fence.release() }
        #expect(throws: BrowserHostListenerError.endpointCollision) { _ = try fence.bindListener() }
        #expect(before != nil && physicalInode(endpoint) == before)
    }

    @Test func normalDarwinBindAndConnectUseFilesystemIdentity() throws {
        let root = try physicalRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let fence = BrowserHostEndpointFence(rootURL: root)
        defer { fence.release() }
        #expect(fence.inspectEndpoint() == .absent)
        _ = try fence.bindListener()
        #expect(fence.inspectEndpoint() == .live)
        let connection = NativeHostEndpoint.connect(path: root.appendingPathComponent("host.sock").path)
        let peer = try #require(connection.descriptor)
        Darwin.close(peer)
        fence.closeListener()
        #expect(fence.inspectEndpoint() == .stale)
        fence.release()
        #expect(fence.inspectEndpoint() == .absent)
    }

    @Test func unknownOrReplacedFenceRefusesUnlink() throws {
        let root = try physicalRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = BrowserHostEndpointFence(rootURL: root)
        defer { owner.release() }
        _ = try owner.bindListener()
        owner.closeListener()
        let socket = root.appendingPathComponent("host.sock")
        let provenance = root.appendingPathComponent("host.fence")
        try FileManager.default.removeItem(at: provenance)
        try Data("unknown\n".utf8).write(to: provenance)
        #expect(chmod(provenance.path, 0o600) == 0)
        let repair = BrowserHostEndpointFence(rootURL: root)
        #expect(try repair.repairStaleEndpoint() == .refused)
        #expect(FileManager.default.fileExists(atPath: socket.path))
        #expect(repair.inspectEndpoint() == .refused)
        owner.release()
        #expect(FileManager.default.fileExists(atPath: socket.path))
    }

    @Test func staleSocketLeftBeforeARestartIsReclaimedWhenOnlyTheDeviceNumberMoved() throws {
        let root = try physicalRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = BrowserHostEndpointFence(rootURL: root)
        defer { owner.release() }
        _ = try owner.bindListener()
        owner.closeListener()
        let socket = root.appendingPathComponent("host.sock")
        let inode = try #require(physicalInode(socket))
        let provenance = root.appendingPathComponent("host.fence")
        try FileManager.default.removeItem(at: provenance)
        try Data("999999:\(inode)\n".utf8).write(to: provenance)
        #expect(chmod(provenance.path, 0o600) == 0)
        let next = BrowserHostEndpointFence(rootURL: root)
        defer { next.release() }
        #expect(next.inspectEndpoint() == .stale)
        _ = try next.bindListener()
        #expect(next.inspectEndpoint() == .live)
        #expect(physicalInode(socket) != inode)
    }

    @Test func cleanupDoesNotDeleteReplacementSocket() throws {
        let root = try physicalRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = BrowserHostEndpointFence(rootURL: root)
        _ = try owner.bindListener()
        let endpoint = root.appendingPathComponent("host.sock")
        try FileManager.default.removeItem(at: endpoint)
        let replacement = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { Darwin.close(replacement) }
        var address = try #require(NativeHostEndpoint.address(endpoint.path))
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(replacement, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        #expect(result == 0)
        #expect(chmod(endpoint.path, 0o600) == 0)
        owner.release()
        #expect(FileManager.default.fileExists(atPath: endpoint.path))
    }

    @Test func helperConnectRejectsSymlinkAndUnsafeOwnerMode() throws {
        let root = try physicalRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let fence = BrowserHostEndpointFence(rootURL: root)
        defer { fence.release() }
        _ = try fence.bindListener()
        let socket = root.appendingPathComponent("host.sock")
        let link = root.appendingPathComponent("link.sock")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: socket)
        #expect(NativeHostEndpoint.connect(path: link.path).descriptor == nil)
        #expect(chmod(socket.path, 0o666) == 0)
        #expect(NativeHostEndpoint.connect(path: socket.path).descriptor == nil)
        #expect(chmod(socket.path, 0o600) == 0)
        let good = NativeHostEndpoint.connect(path: socket.path)
        Darwin.close(try #require(good.descriptor))
    }

    @Test func readOnlyCheckCreatesNoFiles() throws {
        let root = URL(fileURLWithPath: "/private/var/tmp/bh-" + UUID().uuidString.prefix(12), isDirectory: true)
        #expect(BrowserHostEndpointFence(rootURL: root).inspectEndpoint() == .absent)
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test func overlongPathRefusesBeforeMutation() throws {
        let root = try physicalRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent(String(repeating: "x", count: 110), isDirectory: true)
        #expect(NativeHostEndpoint.connect(path: path.appendingPathComponent("host.sock").path).descriptor == nil)
        #expect(!FileManager.default.fileExists(atPath: path.path))
    }
}

private final class PhysicalUptime: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval = 100
    func now() -> TimeInterval { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value += seconds } }
}

private struct PhysicalTransport: BrowserUploadTransport {
    func getSegmentsDay(serverURL: String, day: String, source: String?) async throws -> IngestProtocolV3.SegmentsDay { throw POSIXError(.ENETDOWN) }
    func prepareUpload(serverURL: String, day: String, segment: String, mediaFiles: [URL], metadata: [String: IngestJSONValue]?, source: String?, boundary: String, bodyURL: URL, ioInjector: BrowserIntakeIOInjector) throws -> PreparedIngestV3Upload { throw POSIXError(.ENETDOWN) }
    func uploadStaged(prepared: PreparedIngestV3Upload, lease: BrowserUploadLease) async -> UploadResult { .failure(POSIXError(.ENETDOWN)) }
}

private final class PhysicalListenerFixture {
    let root: URL
    let owner: BrowserIntakeOwner
    let routeState: BrowserIntakeRouteState
    let projection: BrowserContractProjection
    let snapshot: BrowserHostSnapshot
    let listener: BrowserHostListener
    var generation = 0

    init(sleeper: @escaping BrowserHostListener.Sleeper = { try? await Task.sleep(for: $0) },
         uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         publicationWillEnqueue: @escaping @Sendable () async -> Void = {},
         beforeBatchAdmission: @escaping @Sendable () async -> Void = {},
         routeState: BrowserIntakeRouteState = BrowserIntakeRouteState()) async throws {
        root = try physicalRoot()
        let vendor = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("vendor")
        projection = try BrowserContractProjection(rootURL: vendor)
        self.routeState = routeState
        owner = try BrowserIntakeOwner.start(spoolRoot: root.appendingPathComponent("spool"), projection: projection,
            credentialSnapshot: BrowserCredentialSnapshot(identityToken: "physical-test-identity"),
            transport: PhysicalTransport(), routeResolver: HomeBaseURLResolver { .url("http://127.0.0.1:1") }, syncPaused: { true },
            routeState: routeState, journalFingerprint: { nil }, reportProvenDelivery: { _ in })
        snapshot = await MainActor.run { BrowserHostSnapshot() }
        listener = BrowserHostListener(limits: BrowserHostLimits(projection: projection), snapshot: snapshot,
            updateGate: BrowserHostUpdateGate(checkForUpdates: {}), sleeper: sleeper, uptime: uptime,
            publicationWillEnqueue: publicationWillEnqueue, beforeBatchAdmission: beforeBatchAdmission)
        await owner.start()
    }

    func start() async {
        await listener.start(rootURL: root.appendingPathComponent("endpoint"), owner: owner, projection: projection,
                             registration: BrowserHostRegistrationReport(outcomes: [:], changedAny: false), generation: generation)
    }

    func openConnection() throws -> Int32 {
        let connection = NativeHostEndpoint.connect(path: root.appendingPathComponent("endpoint/host.sock").path)
        return try #require(connection.descriptor)
    }

    func connect(inst: String = "physical-instance", brand: String = "chrome") async throws -> Int32 {
        let fd = try openConnection()
        do {
            let hello = try await physicalHello(fd, inst: inst, brand: brand)
            #expect(hello["capture"] as? String == "permitted")
            _ = try await physicalMessage("state", from: fd)
            return fd
        } catch { Darwin.close(fd); throw error }
    }

    func cleanup() async {
        await listener.close(reason: .ordinaryQuit, generation: generation + 1)
        await owner.stopAndDrain()
        try? FileManager.default.removeItem(at: root)
    }
}

private func withPhysicalListener(
    sleeper: @escaping BrowserHostListener.Sleeper = { try? await Task.sleep(for: $0) },
    uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
    publicationWillEnqueue: @escaping @Sendable () async -> Void = {},
    beforeBatchAdmission: @escaping @Sendable () async -> Void = {},
    routeState: BrowserIntakeRouteState = BrowserIntakeRouteState(),
    _ operation: (PhysicalListenerFixture) async throws -> Void
) async throws {
    let fixture = try await PhysicalListenerFixture(sleeper: sleeper, uptime: uptime,
                                                   publicationWillEnqueue: publicationWillEnqueue,
                                                   beforeBatchAdmission: beforeBatchAdmission,
                                                   routeState: routeState)
    do { try await operation(fixture); await fixture.cleanup() }
    catch { await fixture.cleanup(); throw error }
}

@Suite("AboutSnapshot")
struct AboutSnapshotTests {
    private var bundleURL: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("vendor/contracts/solstone-core-about/bundle")
    }

    @Test func nativeFixturesValidateNestedSnapshotSeparatelyFromCoreEnvelope() throws {
        let fixtures = try JSONSerialization.jsonObject(
            with: Data(contentsOf: bundleURL.appendingPathComponent("native-about.json"))
        ) as! [String: Any]
        let projection = try BrowserContractProjection(rootURL: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("vendor"))

        for raw in fixtures["valid"] as! [[String: Any]] {
            let data = try JSONSerialization.data(withJSONObject: raw)
            #expect(SolstoneCoreAbout.decodeNativeSnapshot(data) != nil)
        }
        for raw in fixtures["invalid"] as! [[String: Any]] {
            let data = try JSONSerialization.data(withJSONObject: raw)
            #expect(SolstoneCoreAbout.decodeNativeSnapshot(data) == nil)
        }

        let envelopes = fixtures["envelopes"] as! [[String: Any]]
        for (index, envelope) in envelopes.enumerated() {
            let message: BrowserHostToExtensionMessage
            do {
                message = try BrowserPayloadDecoder.validatedHostMessage(envelope, projection: projection)
            } catch {
                let reason = (error as? BrowserIntakeLocalRefusal)?.code ?? error.localizedDescription
                throw NSError(domain: "AboutSnapshot.envelopes[\(index)]", code: 1, userInfo: [NSLocalizedDescriptionKey: reason])
            }
            let data = BrowserPayloadDecoder.encodeHostToExtension(message)
            let encoded = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            #expect(encoded["type"] as? String == envelope["type"] as? String)
            if envelope["future_root"] != nil {
                #expect(encoded["future_root"] as? Bool == true)
            }
            if let about = envelope["about"] {
                let aboutData = try JSONSerialization.data(withJSONObject: about)
                let containsUnknownNestedKey = (about as? [String: Any])?.keys.contains("hostname") ?? false
                #expect((SolstoneCoreAbout.decodeNativeSnapshot(aboutData) != nil) != containsUnknownNestedKey)
            }
        }

        let extraNested = envelopes[4]
        let extraNestedMessage = try BrowserPayloadDecoder.validatedHostMessage(extraNested, projection: projection)
        let extraNestedBytes = BrowserPayloadDecoder.encodeHostToExtension(extraNestedMessage)
        let extraNestedObject = try JSONSerialization.jsonObject(with: extraNestedBytes) as! [String: Any]
        #expect(SolstoneCoreAbout.decodeNativeSnapshot(try JSONSerialization.data(withJSONObject: extraNestedObject["about"]!)) == nil)

        for envelope in fixtures["invalid_core_envelopes"] as! [[String: Any]] {
            #expect(throws: BrowserIntakeLocalRefusal.self) {
                try BrowserPayloadDecoder.validatedHostMessage(envelope, projection: projection)
            }
            #expect(SolstoneCoreAbout.decodeNativeSnapshot(try JSONSerialization.data(withJSONObject: envelope["about"]!)) != nil)
        }
    }

    @Test func metadataOnlyUpdatePublishesAndEmissionDoesNotRenewObservation() async throws {
        @MainActor final class Probe {
            let journal: JournalVersionMetadata
            let identity: String
            private let suiteName: String
            private let defaults: UserDefaults

            init(owner: BrowserIntakeOwner, now: @escaping @Sendable () -> Date, continuation: AsyncStream<Void>.Continuation) {
                identity = "about-snapshot-test-\(UUID().uuidString)"
                suiteName = "AboutSnapshot.\(UUID().uuidString)"
                defaults = UserDefaults(suiteName: suiteName)!
                journal = JournalVersionMetadata(defaults: defaults, now: now)
                journal.setIdentity(identity)
                journal.onAboutChanged = { [weak journal] factsAccepted in
                    Task {
                        let routeEpoch = await owner.aboutRouteEpoch()
                        guard let journal else { return }
                        let snapshot = journal.nativeAboutSnapshot(os: "macos", osVersion: "15.6", arch: "arm64")
                        await owner.updateAboutSnapshot(snapshot, factsAccepted: factsAccepted, routeEpoch: routeEpoch)
                        _ = continuation.yield(())
                    }
                }
            }

            func clear() {
                defaults.removePersistentDomain(forName: suiteName)
            }
        }

        try await withPhysicalListener { fixture in
            await fixture.start()
            let fd = try await fixture.connect()
            defer { Darwin.close(fd) }

            let observation = Date(timeIntervalSince1970: 1_700_000_000)
            let factsObservation = Date(timeIntervalSince1970: 1_700_000_030)
            let refreshedObservation = Date(timeIntervalSince1970: 1_700_000_100)
            let clock = Mutex([observation, factsObservation, refreshedObservation])
            let owner = fixture.owner
            let (publicationStream, continuation) = AsyncStream<Void>.makeStream()
            defer { continuation.finish() }
            let probe = await MainActor.run {
                Probe(owner: owner, now: { clock.withLock { $0.removeFirst() } }, continuation: continuation)
            }
            defer { Task { @MainActor in probe.clear() } }
            var publicationIterator = publicationStream.makeAsyncIterator()

            await MainActor.run {
                _ = probe.journal.applyDirectly(identity: probe.identity, version: "2.0.0", name: "Journal")
            }
            _ = await publicationIterator.next()
            let state = try await physicalMessage("state", from: fd)
            let about = try #require(state["about"] as? [String: Any])
            #expect(about["journal_line"] as? String == "journal 2.0.0")
            #expect(about["journal_seen_at_epoch_secs"] as? Int == 1_700_000_000)
            #expect(!(about["journal_line"] as! String).contains("last seen"))

            let resource = try #require(SolstoneCoreAbout.decodeResource(Data(
                #"{"protocol_version":1,"version":"2.0.0","build":"12","os":"ubuntu","os_version":"24.04","arch":"amd64","about":"journal 2.0.0 · ubuntu 24.04 · x86_64"}"#.utf8
            )))
            let factResult = await MainActor.run {
                probe.journal.receiveAbout(resource, identity: probe.identity, generation: probe.journal.currentGeneration())
            }
            #expect(factResult == .accepted)
            _ = await publicationIterator.next()
            #expect(await MainActor.run { probe.journal.versionObservedAt == observation })
            #expect(await MainActor.run { probe.journal.hostFactsAcceptedAt == factsObservation })
            await fixture.listener.refreshSnapshot()
            // The facts publication runs on its own task, so an earlier state frame can still be
            // queued ahead of this one when the writer drained between them. Read past it.
            let emitted = try await physicalMessage("state", from: fd) {
                ($0["about"] as? [String: Any])?["journal_line"] as? String == "journal 2.0.0 · ubuntu 24.04 · x86_64"
            }
            let emittedAbout = try #require(emitted["about"] as? [String: Any])
            #expect(emittedAbout["journal_line"] as? String == "journal 2.0.0 · ubuntu 24.04 · x86_64")
            #expect(emittedAbout["journal_seen_at_epoch_secs"] as? Int == 1_700_000_000)
            #expect(await MainActor.run { probe.journal.versionObservedAt == observation })

            await MainActor.run {
                _ = probe.journal.applyDirectly(
                    identity: probe.identity, version: "2.0.0", name: nil, preserveName: true
                )
            }
            _ = await publicationIterator.next()
            #expect(await MainActor.run { probe.journal.versionObservedAt == refreshedObservation })
            #expect(await MainActor.run { probe.journal.hostFactsAcceptedAt == factsObservation })
            // Same here: the facts round's own publication and the refresh above can both reach the
            // socket with the old observation. The refreshed one must still arrive.
            let updatedState = try await physicalMessage("state", from: fd) {
                ($0["about"] as? [String: Any])?["journal_seen_at_epoch_secs"] as? Int == 1_700_000_100
            }
            let updatedAbout = try #require(updatedState["about"] as? [String: Any])
            #expect(updatedAbout["journal_seen_at_epoch_secs"] as? Int == 1_700_000_100)
        }
    }

    @Test func destinationTransitionPublishesUnknownUntilNewFactsArrive() async throws {
        let routeState = BrowserIntakeRouteState()
        try await withPhysicalListener(routeState: routeState) { fixture in
            await fixture.start()
            let fd = try await fixture.connect()
            defer { Darwin.close(fd) }

            let routeA = BrowserIntakeRouteCapability(
                serverURL: "http://127.0.0.1:5015", identityDigest: "destination-a",
                pairingGeneration: 1, transportIncarnation: 1, credentialIsCurrent: { true }
            )
            _ = routeState.update(routeA)
            await fixture.listener.refreshSnapshot()
            _ = try await physicalMessage("state", from: fd)

            let known = SolstoneCoreAbout.nativeSnapshot(
                os: "macos", osVersion: "15.6", arch: "arm64", journalVersion: "2.0.0",
                journalCurrent: true, versionObservedAt: Date(timeIntervalSince1970: 1_700_000_000)
            )
            let firstEpoch = await fixture.owner.aboutRouteEpoch()
            await fixture.owner.updateAboutSnapshot(known, factsAccepted: true, routeEpoch: firstEpoch)
            _ = try await physicalMessage("state", from: fd)

            let sameDestination = BrowserIntakeRouteCapability(
                serverURL: "http://127.0.0.1:5015", identityDigest: "destination-a",
                pairingGeneration: 1, transportIncarnation: 2, credentialIsCurrent: { true }
            )
            _ = routeState.update(sameDestination)
            await fixture.listener.refreshSnapshot()
            let retained = try await physicalMessage("state", from: fd)
            #expect((retained["about"] as? [String: Any])?["journal_line"] as? String == "journal 2.0.0")

            let routeB = BrowserIntakeRouteCapability(
                serverURL: "http://127.0.0.1:5016", identityDigest: "destination-b",
                pairingGeneration: 2, transportIncarnation: 2, credentialIsCurrent: { true }
            )
            _ = routeState.update(routeB)
            await fixture.listener.refreshSnapshot()
            let pending = try await physicalMessage("state", from: fd)
            let pendingAbout = try #require(pending["about"] as? [String: Any])
            #expect(pendingAbout["journal_line"] as? String == "journal unknown")
            #expect(pendingAbout["journal_current"] as? Bool == false)
            #expect(pendingAbout["journal_seen_at_epoch_secs"] is NSNull)

            let currentEpoch = await fixture.owner.aboutRouteEpoch()
            let versionOnly = SolstoneCoreAbout.nativeSnapshot(
                os: "macos", osVersion: "15.6", arch: "arm64", journalVersion: "3.0.0",
                journalCurrent: true, versionObservedAt: Date(timeIntervalSince1970: 1_700_000_100)
            )
            await fixture.owner.updateAboutSnapshot(versionOnly, factsAccepted: false, routeEpoch: currentEpoch)
            let accepted = try await physicalMessage("state", from: fd)
            #expect((accepted["about"] as? [String: Any])?["journal_line"] as? String == "journal 3.0.0")
        }
    }

    @Test func routeChangeSkipsSuspendedPublicationFromPreviousRoute() async throws {
        let routeState = BrowserIntakeRouteState()
        let suspension = PhysicalPublicationSuspension()
        try await withPhysicalListener(
            publicationWillEnqueue: { await suspension.suspendOnce() },
            routeState: routeState
        ) { fixture in
            await fixture.start()
            let fd = try await fixture.connect()
            defer { Darwin.close(fd) }

            let routeA = BrowserIntakeRouteCapability(
                serverURL: "http://127.0.0.1:5015", identityDigest: "destination-a",
                pairingGeneration: 1, transportIncarnation: 1, credentialIsCurrent: { true }
            )
            _ = routeState.update(routeA)
            await fixture.listener.refreshSnapshot()
            _ = try await physicalMessage("state", from: fd)

            let known = SolstoneCoreAbout.nativeSnapshot(
                os: "macos", osVersion: "15.6", arch: "arm64", journalVersion: "2.0.0",
                journalCurrent: true, versionObservedAt: Date(timeIntervalSince1970: 1_700_000_000)
            )
            let routeAEpoch = await fixture.owner.aboutRouteEpoch()
            await fixture.owner.updateAboutSnapshot(known, factsAccepted: true, routeEpoch: routeAEpoch)
            // Startup/route status can still be queued. Establish the known-state
            // precondition before arming the suspended-publication race below.
            let installed = try await physicalMessage("state", from: fd) { message in
                (message["about"] as? [String: Any])?["journal_line"] as? String == "journal 2.0.0"
            }
            #expect((installed["about"] as? [String: Any])?["journal_line"] as? String == "journal 2.0.0")

            await suspension.arm()
            let owner = fixture.owner
            let oldPass = Task {
                await owner.updateAboutSnapshot(known, factsAccepted: true, routeEpoch: routeAEpoch)
            }
            await suspension.waitUntilSuspended()

            let routeB = BrowserIntakeRouteCapability(
                serverURL: "http://127.0.0.1:5016", identityDigest: "destination-b",
                pairingGeneration: 2, transportIncarnation: 2, credentialIsCurrent: { true }
            )
            _ = routeState.update(routeB)
            let routeBEpoch = await fixture.owner.aboutRouteEpoch()
            await fixture.owner.updateAboutSnapshot(known.clearingJournal(), factsAccepted: false, routeEpoch: routeBEpoch)

            await suspension.resume()
            await oldPass.value

            let next = try await physicalMessage("state", from: fd)
            let about = try #require(next["about"] as? [String: Any])
            #expect(about["journal_line"] as? String == "journal unknown")
            #expect(about["journal_current"] as? Bool == false)
            #expect(about["journal_seen_at_epoch_secs"] is NSNull)
        }
    }
}

private actor PhysicalPublicationSuspension {
    private var armed = false
    private var continuation: CheckedContinuation<Void, Never>?
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func arm() { armed = true }
    func suspendOnce() async {
        guard armed else { return }
        armed = false
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            for waiter in waiters { waiter.resume() }
            waiters.removeAll()
        }
    }
    func waitUntilSuspended() async {
        if continuation != nil || !armed { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func resume() {
        armed = false
        continuation?.resume(); continuation = nil
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}

private actor PhysicalAdmissionBarrier {
    private var holders: [CheckedContinuation<Void, Never>] = []
    private var observers: [CheckedContinuation<Void, Never>] = []
    private var released = false
    func hold() async {
        if released { return }
        await withCheckedContinuation { continuation in
            holders.append(continuation)
            if holders.count == 2 {
                for observer in observers { observer.resume() }
                observers.removeAll()
            }
        }
    }
    func waitForBoth() async {
        if released || holders.count >= 2 { return }
        await withCheckedContinuation { observers.append($0) }
    }
    func release() {
        released = true
        for holder in holders { holder.resume() }
        holders.removeAll()
        for observer in observers { observer.resume() }
        observers.removeAll()
    }
}

@Suite("BrowserHostListenerRestart")
struct BrowserHostListenerRestartTests {
    @Test func firstQuitClosesStartupGenerationListener() async throws {
        try await withPhysicalListener { fixture in
            await fixture.start()
            #expect(await fixture.listener.holdsEndpointFence)
            let fd = try await fixture.connect()
            defer { Darwin.close(fd) }
            // Leave native input fragmented while real shutdown runs.
            var partial: [UInt8] = [32, 0]
            #expect(Darwin.write(fd, &partial, partial.count) == partial.count)
            let listener = fixture.listener
            let coordinator = await MainActor.run {
                AppQuitCoordinator(dependencies: .init(writeMarker: { _ in true },
                    closeBrowserHost: { reason, generation in listener.commitClose(reason: reason, generation: generation) },
                    prepareForQuit: { await listener.finishCommittedClose(generation: 1) }))
            }
            await coordinator.requestAppOwnedQuit()
            let bye = try await physicalMessage("bye", from: fd)
            #expect(bye["reason"] as? String == "shutdown")
            await fixture.listener.finishCommittedClose(generation: 1)
            #expect(await !fixture.listener.holdsEndpointFence)
            #expect(!FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("endpoint/host.sock").path))
        }
    }

    @Test func quitBeforeStartupCannotReopenAdmission() async throws {
        try await withPhysicalListener { fixture in
            fixture.listener.commitClose(reason: .ordinaryQuit, generation: 1)
            await fixture.start()
            await fixture.listener.finishCommittedClose(generation: 1)
            #expect(await !fixture.listener.holdsEndpointFence)
            #expect(!FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("endpoint/host.sock").path))
        }
    }

    @Test func failedUpdateRecoveryStartsSingleListener() async throws {
        try await withPhysicalListener { fixture in
            await fixture.start()
            let original = try await fixture.connect()
            defer { Darwin.close(original) }
            let epoch = fixture.owner.store.getDestinationGeneration()
            let listener = fixture.listener, owner = fixture.owner
            let coordinator = await MainActor.run {
                AppQuitCoordinator(dependencies: .init(writeMarker: { _ in true },
                    closeBrowserHost: { reason, generation in listener.commitClose(reason: reason, generation: generation) },
                    invalidateMarker: {}, prepareForUpdate: {
                        await listener.finishCommittedClose(generation: 1)
                        await owner.stopAndDrain()
                    }))
            }
            await coordinator.prepareForUpdaterInstall()
            #expect(try await physicalMessage("bye", from: original)["reason"] as? String == "update")
            await coordinator.resetAfterFailedUpdaterInstall()
            await owner.resumeAfterFailedUpdate(
                credentialSnapshot: BrowserCredentialSnapshot(identityToken: "physical-test-identity"), isCurrent: { true })
            fixture.generation = 2
            await fixture.listener.resumeAfterFailedUpdaterInstall(generation: 2)
            await fixture.listener.resumeAfterFailedUpdaterInstall(generation: 2)
            #expect(await fixture.listener.holdsEndpointFence)
            let replacement = try await fixture.connect(inst: "recovered-instance")
            defer { Darwin.close(replacement) }
            #expect(fixture.owner.store.getDestinationGeneration() == epoch)
            let colliding = BrowserHostEndpointFence(rootURL: fixture.root.appendingPathComponent("endpoint"))
            #expect(throws: BrowserHostListenerError.endpointCollision) { _ = try colliding.bindListener() }
        }
    }

    @Test func staleCallbackDoesNotAffectActiveListener() async throws {
        try await withPhysicalListener { fixture in
            await fixture.start()
            await fixture.listener.close(reason: .updaterInstall, generation: 1)
            fixture.generation = 2
            await fixture.listener.resumeAfterFailedUpdaterInstall(generation: 2)
            fixture.listener.commitClose(reason: .ordinaryQuit, generation: 1)
            await fixture.listener.finishCommittedClose(generation: 1)
            #expect(await fixture.listener.holdsEndpointFence)
            let active = try await fixture.connect()
            defer { Darwin.close(active) }
        }
    }

    @Test func reconnectSupersedesOldSessionWithoutDoubleCounting() async throws {
        try await withPhysicalListener { fixture in
            await fixture.start()
            let old = try await fixture.connect()
            defer { Darwin.close(old) }
            let replacement = try await fixture.connect()
            defer { Darwin.close(replacement) }
            #expect(try await physicalMessage("bye", from: old)["reason"] as? String == "replaced")
            await fixture.listener.refreshSnapshot()
            let snapshot = fixture.snapshot
            let counts = await MainActor.run { snapshot.value.profiles.chrome.filter { $0.leaseExpiry != nil }.count }
            #expect(counts == 1)
        }
    }

    @Test func concurrentReplacementRejectsAlreadyDecodedOldBatch() async throws {
        let suspension = PhysicalPublicationSuspension()
        try await withPhysicalListener(beforeBatchAdmission: { await suspension.suspendOnce() }) { fixture in
            await fixture.start()
            let old = try await fixture.connect()
            defer { Darwin.close(old) }
            let generation = try #require(fixture.owner.store.getDestinationGeneration())
            let oldID = "cccccccccccccccccccccccccccccccc"
            let oldBatch = try physicalBatch(generation: generation, inst: "physical-instance", id: oldID)
            await suspension.arm()
            do {
                try await physicalWrite(oldBatch, to: old)
                try await withTimeout(seconds: 10) { await suspension.waitUntilSuspended() }
                let first = try fixture.openConnection()
                defer { Darwin.close(first) }
                let second = try fixture.openConnection()
                defer { Darwin.close(second) }
                async let firstHello = physicalHelloGeneration(first, inst: "physical-instance")
                async let secondHello = physicalHelloGeneration(second, inst: "physical-instance")
                let hellos = try await (firstHello, secondHello)
                #expect(hellos.0 == generation)
                #expect(hellos.1 == generation)
                async let firstLost = physicalWasReplaced(first)
                async let secondLost = physicalWasReplaced(second)
                let lost = try await (firstLost, secondLost)
                try #require(lost.0 != lost.1)
                #expect(try await physicalMessage("bye", from: old)["reason"] as? String == "replaced")
                await suspension.resume()
                await fixture.listener.flushOutput()
                #expect(try fixture.owner.store.lookupReceipt(generation: generation, inst: "physical-instance", batchId: oldID) == nil)
                let surviving = lost.0 ? second : first
                let newID = "dddddddddddddddddddddddddddddddd"
                try await physicalWrite(physicalBatch(generation: generation, inst: "physical-instance", id: newID), to: surviving)
                #expect(try await physicalMessage("accepted", from: surviving)["result"] as? String == "accepted")
                #expect(try fixture.owner.store.lookupReceipt(generation: generation, inst: "physical-instance", batchId: newID)?.result == "accepted")
                await fixture.listener.refreshSnapshot()
                let snapshot = fixture.snapshot
                #expect(await MainActor.run { snapshot.value.profiles.chrome.filter { $0.leaseExpiry != nil }.count } == 1)
                await fixture.listener.close(reason: .ordinaryQuit, generation: fixture.generation + 1)
                #expect(try fixture.owner.store.lookupReceipt(generation: generation, inst: "physical-instance", batchId: oldID) == nil)
            } catch { await suspension.resume(); throw error }
        }
    }

    @Test(arguments: [false, true])
    func sessionInstanceMismatchClosesBeforeAdmissionWithMatchedTwin(unicode: Bool) async throws {
        let bound = unicode ? "\u{00E9}" : "bound-instance"
        let other = unicode ? "e\u{0301}" : "other-instance"
        #expect(!BrowserOpaqueString.equals(bound, other))
        try await withPhysicalListener { fixture in
            await fixture.start()
            let fd = try await fixture.connect(inst: bound)
            defer { Darwin.close(fd) }
            let generation = try #require(fixture.owner.store.getDestinationGeneration())
            let id = "cccccccccccccccccccccccccccccccc"
            let batch = try physicalBatch(generation: generation, inst: other, id: id)
            guard case .accept(.batch) = BrowserPayloadDecoder.decode(bytes: batch, direction: "extension_to_host", projection: fixture.projection) else {
                Issue.record("Mismatch witness must first pass batch decoding")
                return
            }
            let period = fixture.owner.store.getOpenPeriodId()
            try await physicalWrite(batch, to: fd)
            #expect(try await physicalEOF(fd))
            #expect(try fixture.owner.store.lookupReceipt(generation: generation, inst: other, batchId: id) == nil)
            #expect(fixture.owner.store.getOpenPeriodId() == period)
            let matched = try await fixture.connect(inst: bound)
            defer { Darwin.close(matched) }
            try await physicalWrite(physicalBatch(generation: generation, inst: bound, id: id), to: matched)
            #expect(try await physicalMessage("accepted", from: matched)["result"] as? String == "accepted")
            #expect(try fixture.owner.store.lookupReceipt(generation: generation, inst: bound, batchId: id)?.result == "accepted")
        }
    }

    @Test func canonicallyEquivalentInstancesStayDistinctAndExactReconnectReplacesOnlyOne() async throws {
        let composed = "\u{00E9}"
        let decomposed = "e\u{0301}"
        #expect(composed == decomposed)
        #expect(!BrowserOpaqueString.equals(composed, decomposed))
        try await withPhysicalListener { fixture in
            await fixture.start()
            let first = try await fixture.connect(inst: composed)
            defer { Darwin.close(first) }
            let second = try await fixture.connect(inst: decomposed)
            defer { Darwin.close(second) }
            let generation = try #require(fixture.owner.store.getDestinationGeneration())
            for (fd, inst, id) in [(first, composed, "cccccccccccccccccccccccccccccccc"),
                                   (second, decomposed, "dddddddddddddddddddddddddddddddd")] {
                try await physicalWrite(physicalBatch(generation: generation, inst: inst, id: id), to: fd)
                #expect(try await physicalMessage("accepted", from: fd)["result"] as? String == "accepted")
                let receipt = try #require(try fixture.owner.store.lookupReceipt(generation: generation, inst: inst, batchId: id))
                #expect(BrowserOpaqueString.equals(receipt.inst, inst))
            }
            let replacement = try await fixture.connect(inst: composed)
            defer { Darwin.close(replacement) }
            #expect(try await physicalMessage("bye", from: first)["reason"] as? String == "replaced")
            for (fd, inst, id) in [(replacement, composed, "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"),
                                   (second, decomposed, "ffffffffffffffffffffffffffffffff")] {
                try await physicalWrite(physicalBatch(generation: generation, inst: inst, id: id), to: fd)
                #expect(try await physicalMessage("accepted", from: fd)["result"] as? String == "accepted")
                #expect(try fixture.owner.store.lookupReceipt(generation: generation, inst: inst, batchId: id)?.result == "accepted")
            }
            await fixture.listener.refreshSnapshot()
            let snapshot = fixture.snapshot
            #expect(await MainActor.run { snapshot.value.profiles.chrome.filter { $0.leaseExpiry != nil }.count } == 2)
        }
    }

    @Test func newSessionAnswersAcceptedReplayAndAdmitsOtherConnectionGeneration() async throws {
        try await withPhysicalListener { fixture in
            await fixture.start()
            let old = try await fixture.connect()
            defer { Darwin.close(old) }
            let generationA = try #require(fixture.owner.store.getDestinationGeneration())
            let acceptedID = "cccccccccccccccccccccccccccccccc"
            let laterID = "dddddddddddddddddddddddddddddddd"
            let acceptedBytes = try physicalBatch(generation: generationA, inst: "physical-instance", id: acceptedID)
            try await physicalWrite(acceptedBytes, to: old)
            let accepted = try await physicalMessage("accepted", from: old)
            #expect(accepted["result"] as? String == "accepted")
            let periodID = try #require(accepted["period_id"] as? String)
            let payloadURL = fixture.owner.store.periodFileURL(for: periodID)
            let payload = try Data(contentsOf: payloadURL)

            try fixture.owner.credentialWillChange()
            try fixture.owner.credentialDidChange(identityToken: "replacement-physical-identity")
            let generationB = try #require(fixture.owner.store.getDestinationGeneration())
            #expect(generationA != generationB)
            #expect(fixture.owner.store.getPeriod(periodId: periodID)?.periodId == periodID)
            #expect(try Data(contentsOf: payloadURL) == payload)
            await fixture.listener.refreshSnapshot()

            let new = try fixture.openConnection()
            defer { Darwin.close(new) }
            let hello = try await physicalHello(new, inst: "physical-instance")
            #expect(hello["destination_generation"] as? String == generationB)
            _ = try await physicalMessage("state", from: new)
            try await physicalWrite(acceptedBytes, to: new)
            let replay = try await physicalMessage("accepted", from: new)
            #expect(replay["result"] as? String == "duplicate")
            #expect(replay["period_id"] as? String == periodID)

            try await physicalWrite(physicalBatch(generation: generationA, inst: "physical-instance", id: laterID), to: new)
            let oldGenerationBatch = try await physicalMessage("accepted", from: new)
            #expect(oldGenerationBatch["result"] as? String == "accepted")
            #expect(try fixture.owner.store.lookupReceipt(generation: generationA, inst: "physical-instance", batchId: laterID)?.result == "accepted")
            // Periods rotate on a five-minute clock, so this batch can land in the next one's file.
            let laterPeriodID = try #require(oldGenerationBatch["period_id"] as? String)
            let laterPayload = try Data(contentsOf: fixture.owner.store.periodFileURL(for: laterPeriodID))
            if laterPeriodID == periodID {
                #expect(laterPayload.starts(with: payload))
                #expect(laterPayload.count > payload.count)
            } else {
                #expect(!laterPayload.isEmpty)
            }
        }
    }
    @Test func realScheduledRenewalKeepsIdleSessionLive() async throws {
        try await withPhysicalListener { fixture in
            await fixture.start()
            let fd = try await fixture.connect()
            defer { Darwin.close(fd) }
            // Status notifications may also emit states. Measure actual monotonic time,
            // rather than inferring timer firings from the number of frames.
            let connectedAt = ContinuousClock.now
            while connectedAt.duration(to: .now) < .seconds(16) {
                let renewal = try await physicalMessage("state", from: fd, timeout: 7_000)
                #expect(renewal["capture"] as? String == "permitted")
            }
            #expect(connectedAt.duration(to: .now) > .seconds(15))
            let generation = try #require(fixture.owner.store.getDestinationGeneration())
            let batchID = "dddddddddddddddddddddddddddddddd"
            let batch = Data("{\"type\":\"batch\",\"destination_generation\":\"\(generation)\",\"inst\":\"physical-instance\",\"batch_id\":\"\(batchID)\",\"queued_at_ms\":\(UInt64(Date().timeIntervalSince1970 * 1_000)),\"records\":[{\"t\":\"segment_start\",\"ts\":1,\"ctx\":\"renewal-context\",\"inst\":\"physical-instance\",\"blocks\":[{\"id\":\"block\",\"text\":\"synthetic renewal witness\"}]}]}".utf8)
            try await physicalWrite(batch, to: fd)
            let receipt = try await physicalMessage("accepted", from: fd)
            #expect(receipt["batch_id"] as? String == batchID)
            #expect(try fixture.owner.store.lookupReceipt(generation: generation, inst: "physical-instance", batchId: batchID)?.result == "accepted")
            #expect(await fixture.listener.holdsEndpointFence)
        }
    }

    @Test func supersededPublicationCannotRestorePermittedAfterIntakeOff() async throws {
        let suspension = PhysicalPublicationSuspension()
        try await withPhysicalListener(publicationWillEnqueue: { await suspension.suspendOnce() }) { fixture in
            await fixture.start()
            let fd = try await fixture.connect()
            defer { Darwin.close(fd) }
            await suspension.arm()
            let listener = fixture.listener
            let oldPass = Task { await listener.refreshSnapshot() }
            await suspension.waitUntilSuspended()
            await fixture.owner.setIntakeEnabled(false)
            await fixture.listener.refreshSnapshot()
            await suspension.resume()
            await oldPass.value
            await fixture.listener.flushOutput()
            var states: [String] = []
            for _ in 0..<8 {
                do {
                    guard let data = try await physicalRead(fd, timeout: 150) else {
                        Issue.record("Intake-off publication unexpectedly closed the peer")
                        break
                    }
                    let message = try physicalObject(data)
                    if message["type"] as? String == "state", let capture = message["capture"] as? String {
                        states.append(capture)
                    }
                } catch NativeHostFrameError.timedOut { break }
            }
            #expect(!states.isEmpty)
            #expect(states.allSatisfy { $0 == "intake_off" })
            let snapshot = fixture.snapshot
            let value = await MainActor.run { snapshot.value }
            #expect(!value.intakeEnabled)
        }
    }

    @Test func decodedSessionsShareTheActualAggregateInputBudget() async throws {
        let barrier = PhysicalAdmissionBarrier()
        try await withPhysicalListener(beforeBatchAdmission: { await barrier.hold() }) { fixture in
            await fixture.start()
            let firstFD = try await fixture.connect(inst: "large-first")
            defer { Darwin.close(firstFD) }
            let secondFD = try await fixture.connect(inst: "large-second")
            defer { Darwin.close(secondFD) }
            let thirdFD = try await fixture.connect(inst: "large-third")
            defer { Darwin.close(thirdFD) }
            let generation = try #require(fixture.owner.store.getDestinationGeneration())
            func body(inst: String, id: String) -> Data {
                var data = Data("{\"type\":\"batch\",\"destination_generation\":\"\(generation)\",\"inst\":\"\(inst)\",\"batch_id\":\"\(id)\",\"queued_at_ms\":\(UInt64(Date().timeIntervalSince1970 * 1_000)),\"records\":[{\"t\":\"segment_start\",\"ts\":1,\"ctx\":\"\(inst)-context\",\"inst\":\"\(inst)\",\"blocks\":[{\"id\":\"b\",\"text\":\"synthetic aggregate input\"}],\"padding\":\"".utf8)
                let suffix = Data("\"}]}".utf8)
                data.append(Data(repeating: 120, count: 20 * 1_024 * 1_024 - data.count - suffix.count))
                data.append(suffix)
                return data
            }
            let firstID = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
            let secondID = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
            let first = body(inst: "large-first", id: firstID)
            let second = body(inst: "large-second", id: secondID)
            do {
                async let firstWrite: Void = physicalWrite(first, to: firstFD)
                async let secondWrite: Void = physicalWrite(second, to: secondFD)
                try await (firstWrite, secondWrite)
                try await withTimeout(seconds: 30) { await barrier.waitForBoth() }
                // Each decoded batch holds 20 MiB raw plus at least 40 MiB working.
                // A third legitimate 20 MiB length exceeds the production 128 MiB budget.
                // The guard must close before waiting for that body's bytes.
                var size = UInt32(first.count).littleEndian
                #expect(Darwin.write(thirdFD, &size, MemoryLayout<UInt32>.size) == MemoryLayout<UInt32>.size)
                #expect(try await physicalEOF(thirdFD, timeout: 2_000))
                await barrier.release()
                #expect(try await physicalMessage("accepted", from: firstFD, timeout: 10_000)["batch_id"] as? String == firstID)
                #expect(try await physicalMessage("accepted", from: secondFD, timeout: 10_000)["batch_id"] as? String == secondID)
                #expect(try fixture.owner.store.lookupReceipt(generation: generation, inst: "large-first", batchId: firstID)?.result == "accepted")
                #expect(try fixture.owner.store.lookupReceipt(generation: generation, inst: "large-second", batchId: secondID)?.result == "accepted")
            } catch {
                await barrier.release()
                throw error
            }
        }
    }

    @Test func expiredLeaseCannotAdmitNewBatch() async throws {
        let uptime = PhysicalUptime()
        try await withPhysicalListener(sleeper: { _ in try? await Task.sleep(for: .seconds(3_600)) }, uptime: { uptime.now() }) { fixture in
            await fixture.start()
            let fd = try await fixture.connect()
            defer { Darwin.close(fd) }
            uptime.advance(16)
            let generation = try #require(fixture.owner.store.getDestinationGeneration())
            let batch = Data("{\"type\":\"batch\",\"destination_generation\":\"\(generation)\",\"inst\":\"physical-instance\",\"batch_id\":\"eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee\",\"queued_at_ms\":\(UInt64(Date().timeIntervalSince1970 * 1_000)),\"records\":[{\"t\":\"segment_start\",\"ts\":1,\"ctx\":\"physical-context\",\"inst\":\"physical-instance\",\"blocks\":[{\"id\":\"block\",\"text\":\"synthetic expiry witness\"}]}]}".utf8)
            try? await physicalWrite(batch, to: fd)
            #expect(try await physicalRead(fd) == nil)
            #expect(try fixture.owner.store.lookupReceipt(generation: generation, inst: "physical-instance",
                batchId: "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee") == nil)
            await fixture.listener.refreshSnapshot()
            let snapshot = fixture.snapshot
            let profiles = await MainActor.run { snapshot.value.profiles.chrome }
            #expect(profiles.allSatisfy { $0.leaseExpiry == nil })
        }
    }
}
@Suite("BrowserHostSiteList")
struct BrowserHostSiteListTests {
    @Test func listRidesOnEveryStateAndARuleIsAnsweredWithoutClosingTheSession() async throws {
        try await withPhysicalListener { fixture in
            let applied = PhysicalRuleLog()
            let source = fixture.listener.siteListSource
            source.update(BrowserSiteListSnapshot(sites: ["bank.com"], epoch: "e1", rev: 3, screen: true, activity: true, accessibilityWorks: true))
            await fixture.listener.setSiteRuleHandler { host, out in
                await applied.append(host, out)
                var next = source.current ?? BrowserSiteListSnapshot()
                if out { next.sites.append(host) } else { next.sites.removeAll { $0 == host } }
                next.rev += 1
                source.update(next)
            }
            await fixture.start()
            let fd = try fixture.openConnection()
            defer { Darwin.close(fd) }
            let ack = try await physicalHello(fd, inst: "physical-instance")
            #expect(ack["left_out"] as? [String] == ["bank.com"])
            #expect(ack["left_out_epoch"] as? String == "e1")
            #expect(ack["left_out_rev"] as? Int == 3)
            #expect((ack["desktop"] as? [String: Any])?["sites"] as? String == "not_checked")
            _ = try await physicalMessage("state", from: fd)

            try await physicalWrite(Data(#"{"type":"site_rule","id":7,"host":"news.com","out":true}"#.utf8), to: fd)
            let answered = try await physicalMessage("state", from: fd) { $0["site_rule_ack"] as? Int == 7 }
            #expect(answered["left_out"] as? [String] == ["bank.com", "news.com"])
            #expect(answered["left_out_rev"] as? Int == 4)
            #expect(await applied.entries == ["news.com:true"])

            try await physicalWrite(Data(#"{"type":"site_rule","id":8,"host":"not a host","out":true}"#.utf8), to: fd)
            let refused = try await physicalMessage("state", from: fd) { $0["site_rule_ack"] as? Int == 8 }
            #expect(refused["left_out_rev"] as? Int == 4)
            #expect(await applied.entries == ["news.com:true"])

            try await physicalWrite(Data(#"{"type":"site_rule","id":9,"host":"news.com","out":false}"#.utf8), to: fd)
            let removed = try await physicalMessage("state", from: fd) { $0["site_rule_ack"] as? Int == 9 }
            #expect(removed["left_out"] as? [String] == ["bank.com"])
            #expect(await applied.entries == ["news.com:true", "news.com:false"])

            // A rule with no id is ignored, and the session keeps taking batches.
            try await physicalWrite(Data(#"{"type":"site_rule","host":"mail.com","out":true}"#.utf8), to: fd)
            try await physicalWrite(Data(#"{"type":"site_rule","id":10,"host":"Login.Bank.com","out":true}"#.utf8), to: fd)
            _ = try await physicalMessage("state", from: fd) { $0["site_rule_ack"] as? Int == 10 }
            #expect(await applied.entries == ["news.com:true", "news.com:false"])
            let generation = try #require(fixture.owner.store.getDestinationGeneration())
            try await physicalWrite(physicalBatch(generation: generation, inst: "physical-instance",
                                                  id: "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"), to: fd)
            let accepted = try await physicalMessage("accepted", from: fd)
            #expect(accepted["result"] as? String == "accepted")
        }
    }

    @Test func anAcceptedBatchRecordsWhenItsNewestPageWasFrom() async throws {
        try await withPhysicalListener { fixture in
            await fixture.start()
            let fd = try await fixture.connect()
            defer { Darwin.close(fd) }
            let generation = try #require(fixture.owner.store.getDestinationGeneration())
            try await physicalWrite(physicalBatch(generation: generation, inst: "physical-instance",
                                                  id: "dddddddddddddddddddddddddddddddd"), to: fd)
            let reply = try await physicalMessage("accepted", from: fd)
            #expect(reply["result"] as? String == "accepted")
            #expect(await fixture.listener.lastPageTimes()[.chrome] == 1)
        }
    }

    @Test func idleListenerBlocksInPollWithoutPeriodicWakeupsAndClosesCleanly() async throws {
        try await withPhysicalListener { fixture in
            await fixture.start()
            // Wait long enough that the old 250 ms poll timeout would have woken at least twice.
            try await Task.sleep(for: .milliseconds(450))
            #expect(fixture.listener.acceptPollCountForTesting == 1)

            // Real connections still wake acceptLoop immediately.
            let fd = try await fixture.connect()
            defer { Darwin.close(fd) }
            let generation = try #require(fixture.owner.store.getDestinationGeneration())
            try await physicalWrite(
                physicalBatch(generation: generation, inst: "physical-instance", id: "cccccccccccccccccccccccccccccccc"),
                to: fd
            )
            let reply = try await physicalMessage("accepted", from: fd)
            #expect(reply["result"] as? String == "accepted")

            // Closing wakes poll immediately without waiting on any timeout and resumes across generations cleanly.
            let closeStarted = ContinuousClock.now
            let gen1 = fixture.generation + 1
            await fixture.listener.close(reason: .updaterInstall, generation: gen1)
            #expect(closeStarted.duration(to: .now) < .seconds(2))

            let pollsBeforeRestart = fixture.listener.acceptPollCountForTesting
            let gen2 = gen1 + 1
            await fixture.listener.resumeAfterFailedUpdaterInstall(generation: gen2)
            fixture.generation = gen2
            try await Task.sleep(for: .milliseconds(350))
            let pollsAfterRestart = fixture.listener.acceptPollCountForTesting
            #expect(pollsAfterRestart > pollsBeforeRestart)
            try await Task.sleep(for: .milliseconds(350))
            #expect(fixture.listener.acceptPollCountForTesting == pollsAfterRestart)
            await fixture.listener.close(reason: .ordinaryQuit, generation: gen2 + 1)
        }

        // Gate deinit deterministically closes its wake pipe descriptor (no FD leak).
        var gate: BrowserHostAdmissionGate? = BrowserHostAdmissionGate()
        let wakeFD = try #require(gate?.wakeDescriptor)
        #expect(wakeFD >= 0)
        #expect(fcntl(wakeFD, F_GETFD) != -1)
        gate = nil
        #expect(fcntl(wakeFD, F_GETFD) == -1 && errno == EBADF)
    }
}

private actor PhysicalRuleLog {
    private(set) var entries: [String] = []
    func append(_ host: String, _ out: Bool) { entries.append("\(host):\(out)") }
}

#endif
