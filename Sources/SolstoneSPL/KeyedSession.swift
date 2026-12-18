// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

#if SOLSTONE_SPL2

import Foundation
import ImportArchiveBridge
import os

private let keyedLog = SPLLogging.logger(for: .transport)

public enum KeyedEnrollment {
    public enum LocalReplyError: Error, Sendable, Equatable {
        case invalid
        case differentJournal
    }

    private struct LocalFragmentValue: Decodable {
        let fragment: String
    }

    /// Classifies an exact UTF-8 SPL/2 invitation without returning any secret material.
    public static func classify(_ bytes: Data) -> PairLinkKind? {
        guard !bytes.isEmpty, bytes.count <= 1024 else { return nil }
        let wiped = WipedBytes(copying: bytes)
        defer { wiped.wipe() }
        let raw = solstone_invitation(wiped.baseAddress, wiped.count)
        guard let kind = try? SPLFFI.decodeAndFree(raw, as: String.self) else {
            return nil
        }
        switch kind {
        case "direct": return .direct
        case "relay": return .relay
        default: return nil
        }
    }

    /// Validates a same-account `POST /app/network/spl-local` JSON reply via
    /// `spl_core::pairlink::v2::parse_local_invitation_reply` and returns the
    /// UTF-8 fragment bytes (caller wipes).
    public static func parseLocalInvitationReply(_ body: Data, expectedJID: String) throws -> Data {
        guard !body.isEmpty, body.count <= 4096, isCanonicalJID(expectedJID) else {
            throw LocalReplyError.invalid
        }
        let jidBytes = Array(expectedJID.utf8)
        let raw: SplBytes = body.withUnsafeBytes { bodyRaw in
            jidBytes.withUnsafeBufferPointer { jidBuf in
                solstone_parse_local_invitation_reply(
                    bodyRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                    bodyRaw.count,
                    jidBuf.baseAddress,
                    jidBuf.count
                )
            }
        }
        do {
            let decoded = try SPLFFI.decodeAndFree(raw, as: LocalFragmentValue.self)
            return Data(decoded.fragment.utf8)
        } catch let error as FFIAbiError where error.code == "different_journal" {
            throw LocalReplyError.differentJournal
        } catch {
            throw LocalReplyError.invalid
        }
    }
}

public final class KeyedConnectionProof: Sendable, CustomReflectable {
    public enum Route: Sendable {
        case direct([String], UInt16)
        case relay(jid: String, origin: String, bundle: WipedBytes)
    }

    public let handle: Data
    public let deviceKey: WipedBytes
    public let route: Route

    public init(handle: Data, deviceKey: WipedBytes, route: Route) {
        self.handle = handle
        self.deviceKey = deviceKey
        self.route = route
    }

    public func wipe() {
        deviceKey.wipe()
        if case .relay(_, _, let bundle) = route {
            bundle.wipe()
        }
    }

    public var customMirror: Mirror { Mirror(self, children: [:]) }

    func writePacked(into out: UnsafeMutablePointer<UInt8>, capacity: Int) -> Int {
        guard handle.count == 16, deviceKey.count == 32, let keyPtr = deviceKey.baseAddress else {
            return 0
        }
        var offset = 0
        func append(_ src: UnsafePointer<UInt8>, count: Int) -> Bool {
            guard count >= 0, offset + count <= capacity else { return false }
            if count > 0 {
                out.advanced(by: offset).update(from: src, count: count)
                offset += count
            }
            return true
        }
        let wroteHandle = handle.withUnsafeBytes { raw -> Bool in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            return append(ptr, count: 16)
        }
        guard wroteHandle, append(keyPtr, count: 32) else { return 0 }

        switch route {
        case .direct(let addresses, let port):
            guard port != 0 else { return 0 }
            var bePort = port.bigEndian
            let okPort = withUnsafeBytes(of: &bePort) { raw -> Bool in
                guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
                return append(ptr, count: 2)
            }
            let csv = Array(addresses.joined(separator: ",").utf8)
            guard okPort, csv.count <= 63 else { return 0 }
            let okCSV = csv.withUnsafeBufferPointer { buf -> Bool in
                guard let ptr = buf.baseAddress else { return false }
                return append(ptr, count: buf.count)
            }
            return okCSV ? offset : 0
        case .relay(let jid, let origin, let bundle):
            let jidBytes = Array(jid.utf8)
            let originBytes = Array(origin.utf8)
            guard jidBytes.count == 36,
                  originBytes.count <= Int(UInt16.max),
                  let bundlePtr = bundle.baseAddress,
                  bundle.count > 0 else {
                return 0
            }
            let zeroPort: [UInt8] = [0, 0]
            guard zeroPort.withUnsafeBufferPointer({ append($0.baseAddress!, count: 2) }) else { return 0 }
            guard jidBytes.withUnsafeBufferPointer({ append($0.baseAddress!, count: 36) }) else { return 0 }
            var beLen = UInt16(originBytes.count).bigEndian
            let okLen = withUnsafeBytes(of: &beLen) { raw -> Bool in
                append(raw.baseAddress!.assumingMemoryBound(to: UInt8.self), count: 2)
            }
            guard okLen else { return 0 }
            let okOrigin = originBytes.withUnsafeBufferPointer { buf -> Bool in
                guard let ptr = buf.baseAddress else { return false }
                return append(ptr, count: buf.count)
            }
            guard okOrigin, append(bundlePtr, count: bundle.count) else { return 0 }
            return offset
        }
    }
}

public protocol KeyedCustody: AnyObject, Sendable {
    func current() -> Bool
    func read() -> KeyedConnectionProof?
    func admitted() -> Bool
    func revoked()
    func cancel()
    func wasRevoked() -> Bool
}

/// Guards a single keyed pairing generation across Rust `NativeSlot` callbacks.
/// `current()` is wait-free and performs zero Keychain I/O or `opQueue` waits.
/// `open(slot:expected:)` loads the initial proof once on `SPLFFI.queue`; the first
/// `read()` consumes that one-shot proof (1 Keychain read total for initial connect).
public final class KeyedAdmission: KeyedCustody, CustomReflectable, Sendable {
    public typealias Snapshot = KeyedPairingSlot.Snapshot

    private struct State {
        var expected: Snapshot
        let binding: KeyedBinding
        var relayBundle: WipedBytes?
        var initialProof: KeyedProof?
        var admitted = false
        var admitting = false
        var stopped = false
        var revokedFlag = false
        var removal: Snapshot?
        var notifiedRevoked = false
    }

    public let handle: Data
    private let slot: KeyedPairingSlot
    private let guardLock: OSAllocatedUnfairLock<State>
    private let opQueue = DispatchQueue(label: "app.solstone.macos.keyed-admission")
    private let onRevoked: (@Sendable () -> Void)?
    private let beforeTransitionHook: (@Sendable () -> Void)?

    public var customMirror: Mirror { Mirror(self, children: [:]) }

    public static func open(
        slot: KeyedPairingSlot,
        expected: Snapshot,
        onRevoked: (@Sendable () -> Void)? = nil
    ) async throws -> KeyedAdmission {
        try await withCheckedThrowingContinuation { continuation in
            SPLFFI.queue.async {
                do {
                    let admission = try KeyedAdmission(slot: slot, expected: expected, onRevoked: onRevoked)
                    continuation.resume(returning: admission)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public init(
        slot: KeyedPairingSlot,
        expected: Snapshot,
        onRevoked: (@Sendable () -> Void)? = nil,
        beforeTransitionHook: (@Sendable () -> Void)? = nil
    ) throws {
        guard expected.phase == .approved || expected.phase == .confirmed,
              let handle = expected.binding?.handle else {
            throw KeyedStorageError.unavailable
        }
        let proof = try slot.proof(expected)
        let cachedBundle: WipedBytes?
        if let src = proof.relayBundle, let base = src.baseAddress, src.count > 0 {
            cachedBundle = WipedBytes(copying: UnsafeRawBufferPointer(start: base, count: src.count))
        } else {
            cachedBundle = nil
        }
        self.slot = slot
        self.handle = handle
        self.onRevoked = onRevoked
        self.beforeTransitionHook = beforeTransitionHook
        self.guardLock = OSAllocatedUnfairLock(initialState: State(
            expected: expected,
            binding: proof.binding,
            relayBundle: cachedBundle,
            initialProof: proof
        ))
    }

    deinit {
        let (proof, bundle) = guardLock.withLock { state -> (KeyedProof?, WipedBytes?) in
            let p = state.initialProof
            let b = state.relayBundle
            state.initialProof = nil
            state.relayBundle = nil
            return (p, b)
        }
        proof?.wipe()
        bundle?.wipe()
    }

    public func cancel() {
        let (proof, bundle) = guardLock.withLock { state -> (KeyedProof?, WipedBytes?) in
            state.stopped = true
            let p = state.initialProof
            let b = state.relayBundle
            state.initialProof = nil
            state.relayBundle = nil
            return (p, b)
        }
        // Release outside guardLock; WipedBytes.deinit wipes once any in-flight reader finishes.
        proof?.wipe()
        _ = bundle
    }

    public func wasRevoked() -> Bool {
        guardLock.withLock(\.revokedFlag)
    }

    /// Wait-free, in-memory-only liveness check (zero Keychain I/O, zero `opQueue` wait).
    public func current() -> Bool {
        while true {
            let snap = guardLock.withLock { state in
                (state.stopped, state.admitting, state.expected, state.binding, state.relayBundle)
            }
            if snap.0 { return false }
            let routeOK = slot.isRouteAccepted(snap.3, bundle: snap.4)
            if snap.1 {
                if routeOK { return true }
                let latched = guardLock.withLock { state -> Bool in
                    guard state.expected == snap.2, state.admitting else { return false }
                    state.stopped = true
                    return true
                }
                if latched { return false }
                continue
            }
            if routeOK && slot.isRevisionActive(snap.2) { return true }
            let latched = guardLock.withLock { state -> Bool in
                guard state.expected == snap.2, !state.admitting else { return false }
                state.stopped = true
                return true
            }
            if latched { return false }
        }
    }

    public func read() -> KeyedConnectionProof? {
        opQueue.sync {
            let (stopped, expected, initial) = guardLock.withLock { state -> (Bool, Snapshot, KeyedProof?) in
                if state.stopped {
                    let leftover = state.initialProof
                    state.initialProof = nil
                    return (true, state.expected, leftover)
                }
                let p = state.initialProof
                state.initialProof = nil
                return (false, state.expected, p)
            }
            if stopped {
                initial?.wipe()
                return nil
            }
            let peer: KeyedProof?
            if let initial {
                peer = slot.isRouteAccepted(initial.binding, bundle: initial.relayBundle) ? initial : nil
                if peer == nil { initial.wipe() }
            } else {
                peer = try? slot.proof(expected)
            }
            return guardLock.withLock { state -> KeyedConnectionProof? in
                guard !state.stopped, let peer else {
                    state.stopped = true
                    peer?.wipe()
                    return nil
                }
                let route: KeyedConnectionProof.Route
                switch peer.binding.path {
                case .direct(let addresses, let port):
                    route = .direct(addresses, port)
                case .relay(let origin):
                    guard let bundle = peer.relayBundle, let base = bundle.baseAddress, bundle.count > 0 else {
                        state.stopped = true
                        peer.wipe()
                        return nil
                    }
                    let copy = WipedBytes(copying: UnsafeRawBufferPointer(start: base, count: bundle.count))
                    route = .relay(jid: peer.binding.jid, origin: origin, bundle: copy)
                }
                let keyCopy: WipedBytes
                if let base = peer.deviceKey.baseAddress, peer.deviceKey.count == 32 {
                    keyCopy = WipedBytes(copying: UnsafeRawBufferPointer(start: base, count: 32))
                } else {
                    state.stopped = true
                    peer.wipe()
                    return nil
                }
                peer.wipe()
                return KeyedConnectionProof(handle: peer.binding.handle, deviceKey: keyCopy, route: route)
            }
        }
    }

    public func admitted() -> Bool {
        opQueue.sync {
            let initial = guardLock.withLock { state in
                (state.stopped, state.expected, state.binding, state.relayBundle)
            }
            if initial.0 { return false }
            let (expected, binding, relayBundle) = (initial.1, initial.2, initial.3)
            if expected.phase == .approved {
                guard slot.isRouteAccepted(binding, bundle: relayBundle) else {
                    guardLock.withLock { $0.stopped = true }
                    return false
                }
                let started = guardLock.withLock { state -> Bool in
                    guard !state.stopped, state.expected == expected else { return false }
                    state.admitting = true
                    return true
                }
                guard started else { return false }
                beforeTransitionHook?()
                let next: Snapshot
                do {
                    next = try slot.change(expected, .trafficOK)
                } catch {
                    guardLock.withLock { state in
                        state.admitting = false
                        state.stopped = true
                    }
                    return false
                }
                let active = slot.isRouteAccepted(binding, bundle: relayBundle)
                    && slot.isRevisionActive(next)
                return guardLock.withLock { state in
                    state.admitting = false
                    // Always record the persisted revision so a later revoked() targets it.
                    state.expected = next
                    guard !state.stopped, next.phase == .confirmed, active else {
                        state.stopped = true
                        return false
                    }
                    state.admitted = true
                    return true
                }
            }
            guard expected.phase == .confirmed, current() else {
                guardLock.withLock { $0.stopped = true }
                return false
            }
            return guardLock.withLock { state in
                guard !state.stopped else { return false }
                state.admitted = true
                return true
            }
        }
    }

    public func revoked() {
        let (proof, bundle) = guardLock.withLock { state -> (KeyedProof?, WipedBytes?) in
            state.stopped = true
            state.revokedFlag = true
            let p = state.initialProof
            let b = state.relayBundle
            state.initialProof = nil
            state.relayBundle = nil
            return (p, b)
        }
        proof?.wipe()
        _ = bundle

        let shouldNotify: Bool = opQueue.sync {
            let target = guardLock.withLock { state -> Snapshot? in
                guard state.removal == nil else { return nil }
                return state.expected
            }
            if let target {
                let receipt = try? slot.change(target, .revoked)
                guardLock.withLock { state in
                    if state.removal == nil { state.removal = receipt }
                }
            }
            return guardLock.withLock { state in
                guard !state.notifiedRevoked else { return false }
                state.notifiedRevoked = true
                return true
            }
        }
        if shouldNotify, let onRevoked {
            SPLFFI.queue.async { onRevoked() }
        }
    }

    public func currentExpectedSnapshot() -> Snapshot {
        guardLock.withLock(\.expected)
    }
}

private final class CustodyBox {
    let custody: any KeyedCustody
    init(_ custody: any KeyedCustody) { self.custody = custody }
}

public enum KeyedConnector {
    public static func connect(custody: any KeyedCustody) async -> UInt64 {
        await withCheckedContinuation { continuation in
            SPLFFI.queue.async {
                let box = CustodyBox(custody)
                let retained = Unmanaged.passRetained(box).toOpaque()
                let slot = SolstoneSlot(
                    context: retained,
                    current: { ptr in
                        guard let ptr else { return 0 }
                        return Unmanaged<CustodyBox>.fromOpaque(ptr).takeUnretainedValue().custody.current() ? 1 : 0
                    },
                    read: { ptr, out, cap in
                        guard let ptr, let out, cap > 0 else { return 0 }
                        guard let proof = Unmanaged<CustodyBox>.fromOpaque(ptr).takeUnretainedValue().custody.read() else {
                            return 0
                        }
                        defer { proof.wipe() }
                        return proof.writePacked(into: out, capacity: cap)
                    },
                    admitted: { ptr in
                        guard let ptr else { return 0 }
                        return Unmanaged<CustodyBox>.fromOpaque(ptr).takeUnretainedValue().custody.admitted() ? 1 : 0
                    },
                    revoked: { ptr in
                        guard let ptr else { return }
                        Unmanaged<CustodyBox>.fromOpaque(ptr).takeUnretainedValue().custody.revoked()
                    },
                    release: { ptr in
                        guard let ptr else { return }
                        Unmanaged<CustodyBox>.fromOpaque(ptr).release()
                    }
                )
                let sid = solstone_keyed_connect(slot)
                continuation.resume(returning: sid)
            }
        }
    }
}

/// Persistent Rust-backed SPL/2 session actor wrapping a single fixed-route keyed
/// `spl_client` `session_id` opened via `spl_client::keyed::connect_slot`.
public actor KeyedTunnelSession: TunnelSessioning {
    public struct Driver: Sendable {
        public var openCustody: @Sendable (KeyedPairingSlot, KeyedPairingSlot.Snapshot, (@Sendable () -> Void)?) async throws -> any KeyedCustody
        public var connect: @Sendable (any KeyedCustody) async -> UInt64
        public var setKeepalive: @Sendable (UInt64, Duration, KeepalivePolicy) async throws -> Void
        public var startBridge: @Sendable (UInt64, UInt16?, LoopbackCapability) async throws -> LoopbackBinding
        public var stopBridge: @Sendable (UInt64) async -> Void
        public var inboundActivity: @Sendable (UInt64) async -> UInt64
        public var isTransferring: @Sendable (UInt64, Duration, Duration) async -> Bool
        public var waitEvents: @Sendable (UInt64, Int, UInt64) async throws -> WaitBatch
        public var requestReconnect: @Sendable (UInt64) async -> Bool
        public var shutdown: @Sendable (UInt64) async -> Void
        public var destroy: @Sendable (UInt64) async -> Void
        public var backoffSchedule: ReconnectBackoff.Schedule

        public struct WaitBatch: Sendable {
            public let events: [Event]
            public let closed: Bool

            public init(events: [Event], closed: Bool) {
                self.events = events
                self.closed = closed
            }
        }

        public enum Event: Sendable {
            case stateChanged(connected: Bool, terminalReason: String?)
            case peerStreamReset(ResetReason)
            case other
        }

        public init(
            openCustody: @escaping @Sendable (KeyedPairingSlot, KeyedPairingSlot.Snapshot, (@Sendable () -> Void)?) async throws -> any KeyedCustody = Driver.live.openCustody,
            connect: @escaping @Sendable (any KeyedCustody) async -> UInt64 = Driver.live.connect,
            setKeepalive: @escaping @Sendable (UInt64, Duration, KeepalivePolicy) async throws -> Void = Driver.live.setKeepalive,
            startBridge: @escaping @Sendable (UInt64, UInt16?, LoopbackCapability) async throws -> LoopbackBinding = Driver.live.startBridge,
            stopBridge: @escaping @Sendable (UInt64) async -> Void = Driver.live.stopBridge,
            inboundActivity: @escaping @Sendable (UInt64) async -> UInt64 = Driver.live.inboundActivity,
            isTransferring: @escaping @Sendable (UInt64, Duration, Duration) async -> Bool = Driver.live.isTransferring,
            waitEvents: @escaping @Sendable (UInt64, Int, UInt64) async throws -> WaitBatch = Driver.live.waitEvents,
            requestReconnect: @escaping @Sendable (UInt64) async -> Bool = Driver.live.requestReconnect,
            shutdown: @escaping @Sendable (UInt64) async -> Void = Driver.live.shutdown,
            destroy: @escaping @Sendable (UInt64) async -> Void = Driver.live.destroy,
            backoffSchedule: ReconnectBackoff.Schedule = .default
        ) {
            self.openCustody = openCustody
            self.connect = connect
            self.setKeepalive = setKeepalive
            self.startBridge = startBridge
            self.stopBridge = stopBridge
            self.inboundActivity = inboundActivity
            self.isTransferring = isTransferring
            self.waitEvents = waitEvents
            self.requestReconnect = requestReconnect
            self.shutdown = shutdown
            self.destroy = destroy
            self.backoffSchedule = backoffSchedule
        }

        public static let live = Driver(
            openCustody: { slot, snapshot, onRevoked in
                try await KeyedAdmission.open(slot: slot, expected: snapshot, onRevoked: onRevoked)
            },
            connect: { custody in
                await KeyedConnector.connect(custody: custody)
            },
            setKeepalive: { sid, interval, policy in
                try await SPLSessionFFI.setKeepalive(sessionID: sid, interval: interval, policy: policy)
            },
            startBridge: { sid, preferredPort, capability in
                try await SPLSessionFFI.startLoopbackBridge(sessionID: sid, preferredPort: preferredPort, capability: capability)
            },
            stopBridge: { sid in
                await SPLSessionFFI.stopLoopbackBridge(sessionID: sid)
            },
            inboundActivity: { sid in
                await withCheckedContinuation { continuation in
                    SPLFFI.queue.async {
                        let nowMs = Int64(Date().timeIntervalSince1970 * 1_000)
                        let activity = SPLSessionFFI.status(sessionID: sid, nowMs: nowMs)?.inbound_activity ?? 0
                        continuation.resume(returning: activity)
                    }
                }
            },
            isTransferring: { sid, quiet, pendingLimit in
                await withCheckedContinuation { continuation in
                    SPLFFI.queue.async {
                        continuation.resume(returning: SPLSessionFFI.isTransferring(sessionID: sid, quiet: quiet, pendingLimit: pendingLimit))
                    }
                }
            },
            waitEvents: { sid, max, timeoutMs in
                let batch = try await SPLSessionFFI.waitEvents(sessionID: sid, max: max, timeoutMs: timeoutMs)
                let mapped: [Event] = batch.events.map { event in
                    switch event.type {
                    case "state_changed":
                        return .stateChanged(connected: event.connected ?? false, terminalReason: event.terminal_reason)
                    case "peer_stream_reset":
                        return .peerStreamReset(ResetReason.from(abiReason: event.reason, code: event.code))
                    default:
                        return .other
                    }
                }
                return WaitBatch(events: mapped, closed: batch.closed)
            },
            requestReconnect: { sid in
                (try? await SPLSessionFFI.requestReconnect(sessionID: sid)) != nil
            },
            shutdown: { sid in
                await SPLSessionFFI.shutdown(sessionID: sid)
            },
            destroy: { sid in
                await SPLSessionFFI.destroy(sessionID: sid)
            },
            backoffSchedule: .default
        )
    }

    private let pairing: StoredPairing
    private let slot: KeyedPairingSlot
    private let policy: SessionPolicy
    private let capability: LoopbackCapability
    private let onRevoked: (@Sendable () -> Void)?
    private let driver: Driver

    public nonisolated let stateUpdates: AsyncStream<TunnelState>
    private let stateContinuation: AsyncStream<TunnelState>.Continuation
    public nonisolated let connectionModeUpdates: AsyncStream<ConnectionMode?>
    private let connectionModeContinuation: AsyncStream<ConnectionMode?>.Continuation
    public nonisolated var unknownJournalSightings: AsyncStream<UnknownJournalSighting> {
        AsyncStream { $0.finish() }
    }
    private var attemptContinuations: [UUID: AsyncStream<TunnelSupervisorAttemptState>.Continuation] = [:]
    private var attemptState: TunnelSupervisorAttemptState = .idle

    public private(set) var connectionMode: ConnectionMode?
    private var currentVia: ConnectedVia
    private var custody: (any KeyedCustody)?
    private var sessionID: UInt64?
    private var isConnectedCarrier = false
    private var bridgeActive = false
    private var disconnected = false
    private var connecting = false
    private var onPeerStreamReset: PeerStreamResetObserver?
    private var eventPumpTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var reconnectGeneration: UInt64 = 0
    private var reconnectBackoff: ReconnectBackoff
    private var activeTeardownTask: Task<Void, Never>?

    private var desiredKeepaliveInterval: Duration
    private var lastPushedKeepalive: Duration?
    private var keepaliveFlushInFlight = false
    private var streamsFinished = false

    public init(
        pairing: StoredPairing,
        slot: KeyedPairingSlot,
        policy: SessionPolicy = SessionPolicy(),
        capability: LoopbackCapability = .process,
        onRevoked: (@Sendable () -> Void)? = nil,
        driver: Driver = .live
    ) {
        self.pairing = pairing
        self.slot = slot
        self.policy = policy
        self.capability = capability
        self.onRevoked = onRevoked
        self.driver = driver
        self.desiredKeepaliveInterval = policy.keepalive.interval
        self.reconnectBackoff = ReconnectBackoff(schedule: driver.backoffSchedule)
        self.currentVia = Self.connectedVia(for: pairing)

        let stateStream = AsyncStream<TunnelState>.makeStream()
        self.stateUpdates = stateStream.stream
        self.stateContinuation = stateStream.continuation
        let modeStream = AsyncStream<ConnectionMode?>.makeStream()
        self.connectionModeUpdates = modeStream.stream
        self.connectionModeContinuation = modeStream.continuation
    }

    deinit {
        eventPumpTask?.cancel()
        reconnectTask?.cancel()
        custody?.cancel()
        if let sid = sessionID {
            let driver = self.driver
            Task {
                await driver.shutdown(sid)
                await driver.destroy(sid)
            }
        }
    }

    public func attemptStateUpdates() async -> AsyncStream<TunnelSupervisorAttemptState> {
        let current = attemptState
        let finished = streamsFinished
        return AsyncStream { continuation in
            if finished {
                continuation.finish()
                return
            }
            let id = UUID()
            self.attemptContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { [weak self] in
                    await self?.removeAttemptContinuation(id)
                }
            }
            continuation.yield(current)
        }
    }

    private func removeAttemptContinuation(_ id: UUID) {
        attemptContinuations.removeValue(forKey: id)
    }

    @discardableResult
    public func connect(endpoints: [TransportEndpoint]) async throws -> ConnectedVia {
        guard !disconnected, !Task.isCancelled else {
            throw CancellationError()
        }
        guard !connecting else { throw CancellationError() }
        connecting = true
        defer { connecting = false }
        // A failed local bridge is retried on this same actor. Retire the
        // previous carrier without finishing the transport's observation streams.
        if sessionID != nil || custody != nil {
            await retireCarrier()
            guard !disconnected, !Task.isCancelled else { throw CancellationError() }
        }
        guard let expectedInfo = pairing.keyed else {
            throw SessionError.tlsFailed("keyed session requires keyed pairing")
        }
        publishAttemptState(.attempting)
        stateContinuation.yield(.connecting(candidates: [currentVia]))

        let snapshot: KeyedPairingSlot.Snapshot
        if let cached = slot.cachedKeyedSnapshot(), cached.binding?.handle == expectedInfo.handle {
            snapshot = cached
        } else {
            do {
                let loaded: KeyedPairingSlot.Snapshot = try await withCheckedThrowingContinuation { continuation in
                    SPLFFI.queue.async { [slot] in
                        do {
                            continuation.resume(returning: try slot.current())
                        } catch {
                            continuation.resume(throwing: error)
                        }
                    }
                }
                guard loaded.binding?.handle == expectedInfo.handle else {
                    throw SessionError.revoked
                }
                snapshot = loaded
            } catch let error as SessionError {
                if error == .revoked {
                    publishRevoked()
                }
                throw error
            } catch {
                throw SessionError.unreachable
            }
        }

        let opened: any KeyedCustody
        do {
            opened = try await driver.openCustody(slot, snapshot, onRevoked)
        } catch {
            throw SessionError.unreachable
        }
        if disconnected || Task.isCancelled {
            opened.cancel()
            throw CancellationError()
        }
        self.custody = opened

        let sid = await driver.connect(opened)
        if sid == 0 {
            if opened.wasRevoked() {
                publishRevoked()
                throw SessionError.revoked
            }
            throw SessionError.unreachable
        }
        if disconnected || Task.isCancelled {
            opened.cancel()
            await driver.shutdown(sid)
            await driver.destroy(sid)
            throw CancellationError()
        }

        self.sessionID = sid
        self.isConnectedCarrier = true
        self.lastPushedKeepalive = nil
        let mode: ConnectionMode = expectedInfo.isRelay ? .plViaSpl : .plDirect
        self.connectionMode = mode
        connectionModeContinuation.yield(mode)

        await flushKeepaliveInterval()
        if disconnected || Task.isCancelled {
            await disconnect()
            throw CancellationError()
        }

        stateContinuation.yield(.connected(via: currentVia))
        publishAttemptState(.connected)
        startEventPump(sessionID: sid)
        return currentVia
    }

    public func startLoopbackBridge(
        preferredPort: UInt16?,
        onPeerStreamReset: PeerStreamResetObserver? = nil
    ) async throws -> LoopbackBinding {
        guard !disconnected, let sid = sessionID else {
            throw SessionError.notConnected
        }
        self.onPeerStreamReset = onPeerStreamReset
        let binding = try await driver.startBridge(sid, preferredPort, capability)
        guard !disconnected, sessionID == sid else { throw CancellationError() }
        bridgeActive = true
        return binding
    }

    public func stopLoopbackBridge() async {
        bridgeActive = false
        guard let sid = sessionID else { return }
        await driver.stopBridge(sid)
    }

    public func inboundActivitySnapshot() async -> UInt64 {
        guard let sid = sessionID else { return 0 }
        return await driver.inboundActivity(sid)
    }

    public func isTransferring(quiet: Duration, pendingLimit: Duration) async -> Bool {
        guard let sid = sessionID else { return false }
        return await driver.isTransferring(sid, quiet, pendingLimit)
    }

    public func setKeepaliveInterval(_ interval: Duration) async {
        desiredKeepaliveInterval = interval
        await flushKeepaliveInterval()
    }

    public func requestUpgrade() async {
        // Keyed sessions carry a fixed route.
    }

    public func requestReconnect() async {
        guard !disconnected, sessionID != nil else { return }
        if isConnectedCarrier { return }
        cancelReconnectLoop()
        startReconnectLoopIfNeeded(immediate: true)
    }

    public func disconnect() async {
        if !disconnected {
            disconnected = true
            connectionMode = nil
            connectionModeContinuation.yield(nil)
            stateContinuation.yield(.disconnected)
            publishAttemptState(.idle)
            finishStreams()
        }
        await retireCarrier()
    }

    private func retireCarrier() async {
        cancelReconnectLoop()
        custody?.cancel()
        custody = nil
        onPeerStreamReset = nil
        if let existing = activeTeardownTask {
            await existing.value
            return
        }
        let sid = sessionID
        sessionID = nil
        let pump = eventPumpTask
        eventPumpTask = nil
        let wasBridged = bridgeActive
        bridgeActive = false
        isConnectedCarrier = false
        if connectionMode != nil {
            connectionMode = nil
            connectionModeContinuation.yield(nil)
        }

        guard let sid else { return }
        let driver = self.driver
        let task = Task<Void, Never> {
            if wasBridged {
                await driver.stopBridge(sid)
            }
            await driver.shutdown(sid)
            await pump?.value
            await driver.destroy(sid)
        }
        activeTeardownTask = task
        await task.value
        activeTeardownTask = nil
    }

    // MARK: - Internal helpers

    private func startEventPump(sessionID sid: UInt64) {
        let driver = self.driver
        eventPumpTask = Task { [weak self] in
            while true {
                let batch: Driver.WaitBatch
                do {
                    batch = try await driver.waitEvents(sid, SPLSessionFFI.eventBatchLimit, .max)
                } catch {
                    break
                }
                guard let self else { break }
                if !batch.events.isEmpty {
                    await self.applyEvents(batch.events, sessionID: sid)
                }
                if batch.closed && batch.events.isEmpty {
                    break
                }
            }
        }
    }

    private func applyEvents(_ events: [Driver.Event], sessionID sid: UInt64) async {
        for event in events {
            guard !disconnected, self.sessionID == sid else { return }
            switch event {
            case .peerStreamReset(let reason):
                onPeerStreamReset?(reason)
            case .stateChanged(let connected, let terminalReason):
                if connected {
                    isConnectedCarrier = true
                    reconnectBackoff.reset()
                    cancelReconnectLoop()
                    await flushKeepaliveInterval()
                    if !disconnected, self.sessionID == sid {
                        stateContinuation.yield(.connected(via: currentVia))
                        publishAttemptState(.connected)
                    }
                } else {
                    isConnectedCarrier = false
                    if custody?.wasRevoked() == true {
                        await terminateRevoked(sessionID: sid)
                        return
                    }
                    if custody?.current() == false {
                        await terminateDisqualified(sessionID: sid)
                        return
                    }
                    stateContinuation.yield(.failed(.inboundClosed(fault: terminalReason)))
                    if bridgeActive {
                        startReconnectLoopIfNeeded(immediate: false)
                    }
                }
            case .other:
                break
            }
        }
    }

    private func cancelReconnectLoop() {
        reconnectGeneration &+= 1
        reconnectTask?.cancel()
        reconnectTask = nil
    }

    private func startReconnectLoopIfNeeded(immediate: Bool) {
        guard reconnectTask == nil, !disconnected, sessionID != nil else { return }
        reconnectGeneration &+= 1
        let generation = reconnectGeneration
        reconnectTask = Task { [weak self] in
            await self?.runReconnectLoop(immediateFirst: immediate, generation: generation)
        }
    }

    private func runReconnectLoop(immediateFirst: Bool, generation: UInt64) async {
        defer {
            if self.reconnectGeneration == generation {
                self.reconnectTask = nil
            }
        }
        var immediate = immediateFirst
        while !disconnected && !Task.isCancelled && reconnectGeneration == generation {
            guard let sid = sessionID else { return }
            if isConnectedCarrier {
                reconnectBackoff.reset()
                return
            }
            if custody?.wasRevoked() == true {
                await terminateRevoked(sessionID: sid)
                return
            }
            if custody?.current() == false {
                await terminateDisqualified(sessionID: sid)
                return
            }
            if !immediate {
                let step = reconnectBackoff.nextDelay()
                publishAttemptState(.unavailable(.retrying(
                    failureClass: .unreachable,
                    attempt: step.attempt,
                    retryAfter: step.delay
                )))
                do {
                    try await Task.sleep(for: step.delay)
                } catch {
                    return
                }
                if disconnected || Task.isCancelled || sessionID != sid || reconnectGeneration != generation { return }
                if isConnectedCarrier {
                    reconnectBackoff.reset()
                    return
                }
                if custody?.wasRevoked() == true {
                    await terminateRevoked(sessionID: sid)
                    return
                }
                if custody?.current() == false {
                    await terminateDisqualified(sessionID: sid)
                    return
                }
            }
            immediate = false
            publishAttemptState(.attempting)
            let ok = await driver.requestReconnect(sid)
            if disconnected || Task.isCancelled || sessionID != sid || reconnectGeneration != generation { return }
            // Check revocation and liveness after every request_reconnect return (Ok and Err).
            if custody?.wasRevoked() == true {
                await terminateRevoked(sessionID: sid)
                return
            }
            if custody?.current() == false {
                await terminateDisqualified(sessionID: sid)
                return
            }
            if ok {
                isConnectedCarrier = true
                reconnectBackoff.reset()
                await flushKeepaliveInterval()
                if !disconnected, sessionID == sid {
                    stateContinuation.yield(.connected(via: currentVia))
                    publishAttemptState(.connected)
                }
                return
            }
        }
    }

    private func terminateRevoked(sessionID sid: UInt64) async {
        keyedLog.notice("keyed session revoked; shutting down")
        publishRevoked()
        await shutdownInPlace(sessionID: sid)
    }

    private func terminateDisqualified(sessionID sid: UInt64) async {
        stateContinuation.yield(.disconnected)
        publishAttemptState(.idle)
        await shutdownInPlace(sessionID: sid)
    }

    private func shutdownInPlace(sessionID sid: UInt64) async {
        guard self.sessionID == sid else { return }
        cancelReconnectLoop()
        isConnectedCarrier = false
        await driver.shutdown(sid)
    }

    private func flushKeepaliveInterval() async {
        guard !keepaliveFlushInFlight else { return }
        keepaliveFlushInFlight = true
        defer { keepaliveFlushInFlight = false }
        while !disconnected,
              isConnectedCarrier,
              let sid = sessionID,
              lastPushedKeepalive != desiredKeepaliveInterval {
            let target = desiredKeepaliveInterval
            do {
                try await driver.setKeepalive(sid, target, policy.keepalive)
                if sessionID == sid {
                    lastPushedKeepalive = target
                }
            } catch {
                break
            }
        }
    }

    private func publishRevoked() {
        connectionMode = nil
        connectionModeContinuation.yield(nil)
        stateContinuation.yield(.failed(.revoked))
        publishAttemptState(.terminal(.revoked))
    }

    private func publishAttemptState(_ next: TunnelSupervisorAttemptState) {
        attemptState = next
        for continuation in attemptContinuations.values {
            continuation.yield(next)
        }
    }

    private func finishStreams() {
        guard !streamsFinished else { return }
        streamsFinished = true
        stateContinuation.finish()
        connectionModeContinuation.finish()
        for continuation in attemptContinuations.values {
            continuation.finish()
        }
        attemptContinuations.removeAll()
    }

    private static func connectedVia(for pairing: StoredPairing) -> ConnectedVia {
        if pairing.keyed?.isRelay == true, let url = URL(string: pairing.relayEndpoint) {
            return .relay(endpoint: url)
        }
        if let first = pairing.localEndpoints.first {
            return .lanDirect(host: first.host, port: first.port)
        }
        return .lanDirect(host: "127.0.0.1", port: 0)
    }
}

#endif
