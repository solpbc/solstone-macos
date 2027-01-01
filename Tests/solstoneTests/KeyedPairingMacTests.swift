// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import CryptoKit
import Darwin
import Foundation
import ImportArchiveBridge
@testable import JournalLocalAccess
import JournalMarkKit
import MacTestSupport
import Observation
import os
import Security
import SolstoneCore
@testable import SolstoneSPL
import SwiftUI
import Testing
@testable import solstone

internal enum KeyedTestFixtures {
    static let caDER = Data(base64Encoded: "MIIBaDCCAQ6gAwIBAgIUOt1FRpJGyrkbU7PT6mEqQK1S5UswCgYIKoZIzj0EAwIwEjEQMA4GA1UEAwwHdGVzdC1jYTAeFw0yNjEyMTcxNjQ3MzJaFw0zNjEyMTQxNjQ3MzJaMBIxEDAOBgNVBAMMB3Rlc3QtY2EwWTATBgcqhkjOPQIBBggqhkjOPQMBBwNCAAQXuQoK82241qego7P8paZhEreTieQXehGCk7BQZje8c0bVuVrYTkbi36Xk4g/jvLdlPNIKF83ZETfQcO1hH3qRo0IwQDAPBgNVHRMBAf8EBTADAQH/MA4GA1UdDwEB/wQEAwIBBjAdBgNVHQ4EFgQUcRC7h0N1fgZagQbVY6z9Nizf3P4wCgYIKoZIzj0EAwIDSAAwRQIhAJNFK632LH4/ud1Uw0K8bGHmPtngWN+LWzOoj4AuA6PkAiBeMZDHqLWIRfkW6eQPFOQ45InGiosJZC98VOvtUnpscg==")!
    static let leafDER = Data(base64Encoded: "MIIBnjCCAUOgAwIBAgIUDQgwJAg/vR2DguyJ2W+jg92VtjMwCgYIKoZIzj0EAwIwEjEQMA4GA1UEAwwHdGVzdC1jYTAeFw0yNjEyMTcxNjQ3MzJaFw0zNjEyMTQxNjQ3MzJaMBQxEjAQBgNVBAMMCXRlc3QtbGVhZjBZMBMGByqGSM49AgEGCCqGSM49AwEHA0IABKKG6zE+LZBzH3UslTWTlYPdQrvCa3N+XDOfD+RnhnB6LYTHiY/rL9H7h5sViBpoeEuZYS5MdJBCTm1uwMBxHNijdTBzMAwGA1UdEwEB/wQCMAAwDgYDVR0PAQH/BAQDAgeAMBMGA1UdJQQMMAoGCCsGAQUFBwMCMB0GA1UdDgQWBBT4HLB6lqvr/vR9FnCP3bwMqCXdijAfBgNVHSMEGDAWgBRxELuHQ3V+BlqBBtVjrP02LN/c/jAKBggqhkjOPQQDAgNJADBGAiEA+gsjRhZZiDVm3h8HEykw3DX0EiKyaH83fZ/w33fhJwUCIQChwn16CnOKWMfATkKaUXYrEUstDJNCrLMCsoZdqfaBqA==")!
    static let spkiDER = Data(base64Encoded: "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEoobrMT4tkHMfdSyVNZOVg91Cu8Jrc35cM58P5GeGcHothMeJj+sv0fuHmxWIGmh4S5lhLkx0kEJObW7AwHEc2A==")!
    static let caPEM = CertChain.encodePEM(label: "CERTIFICATE", der: caDER)
    static let leafPEM = CertChain.encodePEM(label: "CERTIFICATE", der: leafDER)
    static let cid = Data(SHA256.hash(data: leafDER))
    static let cidHex = cid.map { String(format: "%02x", $0) }.joined()
    static let otherJID = "01984d90-3210-7143-b97e-201a446a1661"
    static let loopback07 = "0W0G27F9FW0000830C1G60R30C1G60R30C1G60R30G2081040G2081040G2081040G2081040G2081040G2081040G20"
    static let lan07 = "0W0G27F9180000G30C1G60R30C1G60R30C1G60R30G2081040G2081040G2081040G2081040G2081040G2081040G20"
    static let relay08 = "101G60R30C1G60R30C1G60R30C1G81040G2081040G2081040G2081040G2081040G2081040G20810ND1T78W3K78QJYWK5DHGQJBK5F1GPTW3CCM"

    static func derivedJID() throws -> String {
        try CertChain.journalID(ofCAChainPEM: caPEM)
    }

    static func directDevice(handleByte: UInt8 = 0x11, addresses: [String] = ["10.0.0.2"], port: UInt16 = 7657) throws -> KeyedDevice {
        KeyedDevice(
            jid: try derivedJID(),
            handle: Data(repeating: handleByte, count: 16),
            cid: cid,
            ca: caDER,
            leaf: leafDER,
            spki: spkiDER,
            privateKey: Data("-----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----\n".utf8),
            deviceKey: Data(repeating: 0x5A, count: 32),
            addresses: addresses,
            port: port
        )
    }

    static func relayDevice(handleByte: UInt8 = 0x22, origin: String = "https://relay.example", bundle: Data = Data([0xAA, 0xBB, 0xCC])) throws -> KeyedDevice {
        KeyedDevice(
            jid: try derivedJID(),
            handle: Data(repeating: handleByte, count: 16),
            cid: cid,
            ca: caDER,
            leaf: leafDER,
            spki: spkiDER,
            privateKey: Data("-----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----\n".utf8),
            deviceKey: Data(repeating: 0x7B, count: 32),
            origin: origin,
            relayBundle: bundle
        )
    }

    /// Stands in for the library meeting `device`'s journal. Everything after it is the app's own:
    /// the checks on the journal it met, the stored record, and the approval.
    static func enroll(_ device: KeyedDevice, then: @escaping @Sendable () -> Void = {}) -> KeyedPairingSlot.Enroll {
        let values = [
            Data(device.jid.utf8), device.handle, device.cid, device.ca, device.leaf, device.spki,
            device.privateKey, device.deviceKey, Data((device.addresses ?? []).joined(separator: ",").utf8),
        ]
        let port = device.port ?? 0
        return { _, _, _, _, context, save in
            let fields = values.map { $0 as NSData }
            let spans = fields.map { SolstoneSpan(ptr: $0.bytes.assumingMemoryBound(to: UInt8.self), len: $0.length) }
            let none = SolstoneSpan(ptr: nil, len: 0)
            var stage = SolstoneStage(
                jid: spans[0], handle: spans[1], cid: spans[2], ca: spans[3], leaf: spans[4], spki: spans[5],
                private_key: spans[6], device_key: spans[7], move_key: none,
                addresses: spans[8], origin: none, bundle: none, port: port
            )
            let code = withExtendedLifetime(fields) { save?(context, &stage) ?? 0 }
            then()
            return code
        }
    }

    static func socketAnswer(jid: String) -> SameMachineKeyedPairStartResponse {
        SameMachineKeyedPairStartResponse(expectedJID: jid, fragment: WipedBytes(copying: Data(loopback07.utf8)))
    }

    /// Frozen literal legacy StoredPairing JSON fixture predating SPL/2 support.
    static let frozenLegacyJSON = Data("""
    {"caChainPEM":"ca","clientCertPEM":"cert","clientKeyPEM":"key","fingerprint":"fp-legacy","homeLabel":"Home","instanceID":"instance-legacy","localEndpoints":[{"ip":"127.0.0.1","port":7657,"scope":"local"}],"pairedAt":"2026-01-01T00:00:00Z","relayEndpoint":"https://relay.example","relayEnrollment":{"unavailable":{}}}
    """.utf8)

    static let sampleSPL1Link: String = {
        var bytes = [UInt8](repeating: 0, count: 40)
        bytes[0] = 0x04
        bytes[1] = 0x01
        bytes.replaceSubrange(2..<6, with: [127, 0, 0, 1])
        bytes[6] = 0x13
        bytes[7] = 0x97
        for i in 8..<40 { bytes[i] = UInt8(i) }
        let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
        var acc: UInt64 = 0
        var bits = 0
        var out = ""
        for b in bytes {
            acc = (acc << 8) | UInt64(b)
            bits += 8
            while bits >= 5 {
                bits -= 5
                out.append(alphabet[Int((acc >> bits) & 31)])
            }
        }
        if bits > 0 { out.append(alphabet[Int((acc << (5 - bits)) & 31)]) }
        return "https://go.solstone.app/p#\(out)"
    }()
}

/// Minimal one-shot loopback HTTP server returning 200 OK and capturing the request line.
private final class LoopbackDeleteServer: @unchecked Sendable {
    private let listenFD: Int32
    let port: Int
    private let captured = OSAllocatedUnfairLock<[String]>(initialState: [])

    init() throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bindRC = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRC == 0, Darwin.listen(fd, 4) == 0 else {
            Darwin.close(fd)
            throw POSIXError(.EIO)
        }
        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &len)
            }
        }
        self.listenFD = fd
        self.port = Int(UInt16(bigEndian: bound.sin_port))
        DispatchQueue.global().async { [weak self] in
            self?.acceptLoop()
        }
    }

    private func acceptLoop() {
        while true {
            var peer = sockaddr_in()
            var peerLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let client = withUnsafeMutablePointer(to: &peer) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.accept(listenFD, $0, &peerLen)
                }
            }
            if client < 0 { break }
            var buf = [UInt8](repeating: 0, count: 4096)
            let n = Darwin.read(client, &buf, buf.count)
            if n > 0, let text = String(bytes: buf.prefix(n), encoding: .utf8),
               let firstLine = text.split(separator: "\r\n", maxSplits: 1).first {
                captured.withLock { $0.append(String(firstLine)) }
            }
            let reply = Array("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}".utf8)
            _ = reply.withUnsafeBytes { Darwin.write(client, $0.baseAddress, $0.count) }
            Darwin.close(client)
        }
    }

    var requestLines: [String] { captured.withLock { $0 } }

    func stop() {
        Darwin.close(listenFD)
    }
}

private final class StubCustody: KeyedCustody, @unchecked Sendable {
    struct State {
        var current = true
        var revoked = false
        var cancelled = false
    }
    let state = OSAllocatedUnfairLock(initialState: State())
    func current() -> Bool { state.withLock { $0.current } }
    func read() -> KeyedConnectionProof? { nil }
    func admitted() -> Bool { true }
    func revoked() { state.withLock { $0.revoked = true; $0.current = false } }
    func cancel() { state.withLock { $0.cancelled = true } }
    func wasRevoked() -> Bool { state.withLock { $0.revoked } }
}

@Suite("KeyedPairingMacTests", .serialized)
struct KeyedPairingMacTests {
    @Test func storageRoundTripMutualExclusionAndFrozenLegacyFixture() async throws {
        let backing = InMemoryKeyedBacking()
        let direct = try KeyedTestFixtures.directDevice()
        let rawDirect = try KeyedPairingSlot.encodeEnvelopeForTesting(device: direct, phase: .unconfirmed)

        // Legacy StoredPairing JSONDecoder rejects {"spl2":...}.
        #expect(throws: Error.self) {
            _ = try JSONDecoder().decode(StoredPairing.self, from: rawDirect)
        }

        // Mixed top-level keys, duplicate "spl2" keys (plain and escaped), emptyRevision, and > 1 MiB fail closed.
        let rawDirectStr = try #require(String(data: rawDirect, encoding: .utf8)).trimmingCharacters(in: .whitespacesAndNewlines)
        let colonIdx = try #require(rawDirectStr.firstIndex(of: ":"))
        let inner = String(rawDirectStr[rawDirectStr.index(after: colonIdx)..<rawDirectStr.index(before: rawDirectStr.endIndex)])
        try #require(inner.hasPrefix("{") && inner.hasSuffix("}"))
        let mixed = Data("{\"spl2\":\(inner),\"instanceID\":\"x\"}".utf8)
        let dup = Data("{\"spl2\":\(inner),\"spl2\":\(inner)}".utf8)
        let escapedDup = Data("{\"spl2\":\(inner),\"\\u0073pl2\":\(inner)}".utf8)
        let zeroRev = try KeyedPairingSlot.encodeEnvelopeForTesting(device: direct, revision: KeyedPairingSlot.emptyRevision)
        let oversized = Data(repeating: UInt8(ascii: " "), count: 1_048_577)
        for bad in [mixed, dup, escapedDup, zeroRev, oversized] {
            let b = InMemoryKeyedBacking(initialData: bad)
            let s = InMemoryPairingStore(keyedBacking: b)
            #expect(throws: SPLKeychainError.decodingFailed) {
                _ = try s.load()
            }
        }

        // Direct round-trip + exactly 1 backing read on cold load.
        backing.seedRaw(rawDirect)
        let store = InMemoryPairingStore(keyedBacking: backing)
        let loaded = try #require(try store.load())
        #expect(loaded.isKeyed)
        #expect(loaded.keyed?.phase == .unconfirmed)
        #expect(loaded.keyed?.isRelay == false)
        #expect(loaded.clientKeyPEM.isEmpty)
        #expect(loaded.fingerprint == KeyedTestFixtures.cidHex)
        #expect(backing.counts.reads == 1)
        #expect(backing.counts.writes == 0)

        // Legacy SPLPairingStore.save refuses overwriting .spl2.
        #expect(throws: SPLKeychainError.saveFailed(status: errSecDuplicateItem)) {
            try store.save(pairing())
        }

        // SPLKeychainStore.save refuses isKeyed projection without touching keychain.
        let kc = SPLKeychainStore(policy: SPLPairingKeychain.productionPolicy)
        #expect(throws: SPLKeychainError.encodingFailed) {
            try kc.save(loaded)
        }

        // RustTunnelSession.buildSessionCreateRequest refuses isKeyed.
        #expect(throws: SessionError.tlsFailed("keyed pairing requires keyed session")) {
            _ = try RustTunnelSession.buildSessionCreateRequest(
                pairing: loaded,
                candidates: [.lan(host: "10.0.0.2", port: 7657, scope: "")],
                preferredEndpoint: nil,
                policy: SessionPolicy(),
                keepaliveInterval: .seconds(2),
                initialRefusals: nil,
                nowUnixMs: nil
            )
        }

        // Relay round-trip.
        let relay = try KeyedTestFixtures.relayDevice()
        let rawRelay = try KeyedPairingSlot.encodeEnvelopeForTesting(device: relay, phase: .approved)
        let relayBacking = InMemoryKeyedBacking(initialData: rawRelay)
        let relaySlot = KeyedPairingSlot(backing: relayBacking, routeChecker: { _, _, _ in true })
        let relayStore = InMemoryPairingStore(keyedBacking: relayBacking, keyedSlot: relaySlot)
        let loadedRelay = try #require(try relayStore.load())
        #expect(loadedRelay.isKeyed && loadedRelay.keyed?.isRelay == true)
        #expect(loadedRelay.localEndpoints.isEmpty)
        #expect(loadedRelay.relayEndpoint == "https://relay.example")
        #expect(loadedRelay.relayEnrollment == .unavailable)

        // Frozen pre-change literal legacy StoredPairing JSON stays readable with 0 writes;
        // issue() refuses without modifying it.
        let legacyBacking = InMemoryKeyedBacking(initialData: KeyedTestFixtures.frozenLegacyJSON)
        let legacyStore = InMemoryPairingStore(keyedBacking: legacyBacking)
        let decodedLegacy = try #require(try legacyStore.load())
        #expect(!decodedLegacy.isKeyed)
        #expect(decodedLegacy.instanceID == "instance-legacy")
        #expect(legacyBacking.counts.writes == 0)
        #expect(throws: KeyedStorageError.legacyPresent) {
            _ = try #require(legacyStore.keyedSlot).issue(
                replacing: .vacant,
                link: Data(KeyedTestFixtures.loopback07.utf8),
                label: "Mac"
            )
        }
        #expect(legacyBacking.rawSnapshot() == KeyedTestFixtures.frozenLegacyJSON)
    }

    @Test func zeroWriteOnReadNoReadAfterWriteAndStateMachine() throws {
        let backing = InMemoryKeyedBacking()
        let slot = KeyedPairingSlot(backing: backing)
        let empty = try slot.current()
        #expect(empty == .vacant)
        #expect(backing.counts.writes == 0)
        #expect(backing.counts.reads == 1)

        // Warm current() performs 0 reads.
        #expect(try slot.current() == .vacant)
        #expect(backing.counts.reads == 1)

        // Seed unconfirmed, load once, verify transitions & zero read-after-write.
        let direct = try KeyedTestFixtures.directDevice()
        let backing2 = InMemoryKeyedBacking(initialData: try KeyedPairingSlot.encodeEnvelopeForTesting(device: direct, phase: .unconfirmed))
        let slot2 = KeyedPairingSlot(backing: backing2)
        let unconfirmed = try slot2.current()
        #expect(unconfirmed.phase == .unconfirmed)
        #expect(backing2.counts == (1, 0, 0))

        // Invalid transition: unconfirmed -> trafficOK rejected without I/O.
        #expect(throws: KeyedStorageError.invalidTransition) {
            _ = try slot2.change(unconfirmed, .trafficOK)
        }
        #expect(backing2.counts == (1, 0, 0))

        // approve: 1 read (to preserve secrets) + 1 write, then loadUnified does 0 reads.
        let approved = try slot2.change(unconfirmed, .approve)
        #expect(approved.phase == .approved && approved.revision != unconfirmed.revision)
        #expect(backing2.counts == (2, 1, 0))
        _ = try slot2.loadUnified()
        #expect(backing2.counts.reads == 2)

        // trafficOK: 1 read + 1 write, then loadUnified does 0 reads.
        let confirmed = try slot2.change(approved, .trafficOK)
        #expect(confirmed.phase == .confirmed && confirmed.revision != approved.revision)
        #expect(backing2.counts == (3, 2, 0))
        _ = try slot2.loadUnified()
        #expect(backing2.counts.reads == 3)

        // Stale revision rejected.
        #expect(throws: KeyedStorageError.staleRevision) {
            _ = try slot2.change(approved, .remove)
        }

        // isRevisionActive is strictly in-memory (0 reads).
        #expect(slot2.isRevisionActive(confirmed))
        #expect(backing2.counts.reads == 3)

        // remove -> vacant.
        let removed = try slot2.change(confirmed, .remove)
        #expect(removed == .vacant)
        #expect(backing2.counts.deletes == 1)

        // Label sanitization matches Rust enrollment rules.
        #expect(KeyedPairingSlot.sanitizeLabel(" \n\t\u{0000} ") == "Mac")
        #expect(KeyedPairingSlot.sanitizeLabel(String(repeating: "a", count: 300)).utf8.count == 256)
    }

    @Test func fencingWarmCacheAdmissionAndKeyedAdmissionRaces() throws {
        let nowBox = OSAllocatedUnfairLock<UInt64>(initialState: 100)
        let expiry: UInt64 = 200
        let relay = try KeyedTestFixtures.relayDevice()
        let backing = InMemoryKeyedBacking(initialData: try KeyedPairingSlot.encodeEnvelopeForTesting(device: relay, phase: .approved))
        let slot = KeyedPairingSlot(
            backing: backing,
            now: { nowBox.withLock { $0 } },
            routeChecker: { _, _, now in now < expiry }
        )
        let store = InMemoryPairingStore(keyedBacking: backing, keyedSlot: slot)
        let cred = PairingCredentialStore(store: store)
        let loaded = try #require(try cred.load())
        let identity = TunnelPairingIdentity(instanceID: loaded.instanceID, fingerprint: loaded.fingerprint)
        #expect(cred.cachedAdmissionIsReady(matching: identity))
        #expect(cred.admission(for: loaded) == .ready)

        let approved = try slot.current()

        // KeyedAdmission: open loads proof once; first read() consumes initialProof (0 extra reads); current() does 0 reads.
        let readsBeforeOpen = backing.counts.reads
        let admission = try KeyedAdmission(slot: slot, expected: approved)
        #expect(backing.counts.reads == readsBeforeOpen + 1)
        let proof = admission.read()
        #expect(proof != nil)
        proof?.wipe()
        #expect(backing.counts.reads == readsBeforeOpen + 1)
        #expect(admission.current())
        #expect(backing.counts.reads == readsBeforeOpen + 1)

        // Expired relay bundle refused by admitted() before setting admitting.
        nowBox.withLock { $0 = 250 }
        #expect(!admission.admitted())
        #expect(!admission.current())
        nowBox.withLock { $0 = 100 }

        // cancel() racing admitted() still updates state.expected = next, and revoked() still deletes next.
        let admissionBox = OSAllocatedUnfairLock<KeyedAdmission?>(initialState: nil)
        let racing = try KeyedAdmission(slot: slot, expected: approved, beforeTransitionHook: {
            admissionBox.withLock { $0 }?.cancel()
        })
        admissionBox.withLock { $0 = racing }
        #expect(!racing.admitted())
        let expectedAfterRace = racing.currentExpectedSnapshot()
        #expect(expectedAfterRace.phase == .confirmed)

        // Failed revoked() fences expectedAfterRace so isRevisionActive, admission, and warm-cache fail closed with 0 reloads.
        let confirmedLoaded = try #require(try cred.load())
        #expect(cred.cachedAdmissionIsReady(matching: identity))
        backing.setFaults(failDeletes: true)
        let readsBeforeRevoke = backing.counts.reads
        racing.revoked()
        #expect(racing.wasRevoked())
        #expect(!slot.isRevisionActive(expectedAfterRace))
        #expect(slot.isFenced(expectedAfterRace.revision))
        #expect(cred.admission(for: confirmedLoaded) == .blocked)
        #expect(!cred.cachedAdmissionIsReady(matching: identity))
        #expect(backing.counts.reads == readsBeforeRevoke)
        backing.setFaults(failDeletes: false)
        try slot.removeIfPresent(expectedHandle: confirmedLoaded.keyed?.handle)

        // Stale cached projection (R1 approved) must still fail closed with 0 reads after R1 -> R2 confirmed
        // and a failed revoked() on R2 without calling cred.load() in between.
        let dStale = try KeyedTestFixtures.directDevice(handleByte: 0x22)
        let bStale = InMemoryKeyedBacking(initialData: try KeyedPairingSlot.encodeEnvelopeForTesting(device: dStale, phase: .approved))
        let slotStale = KeyedPairingSlot(backing: bStale)
        let storeStale = InMemoryPairingStore(keyedBacking: bStale, keyedSlot: slotStale)
        let credStale = PairingCredentialStore(store: storeStale)
        let pStale = try #require(try credStale.load())
        let idStale = TunnelPairingIdentity(instanceID: pStale.instanceID, fingerprint: pStale.fingerprint)
        #expect(credStale.cachedAdmissionIsReady(matching: idStale))
        let r1 = try slotStale.current()
        let r2 = try slotStale.change(r1, .trafficOK)
        bStale.setFaults(failDeletes: true)
        #expect(throws: KeyedStorageError.backingFailed) {
            _ = try slotStale.change(r2, .revoked)
        }
        let readsBeforeStaleCheck = bStale.counts.reads
        #expect(slotStale.isHandleFenced(dStale.handle))
        #expect(!credStale.cachedAdmissionIsReady(matching: idStale))
        #expect(bStale.counts.reads == readsBeforeStaleCheck)

        // noteExternalDelete() preserves fence state; removeIfPresent(expectedHandle:) on cold cache skips wrong handle and deletes matching.
        slotStale.noteExternalDelete()
        #expect(slotStale.isFenced(r2.revision))
        #expect(slotStale.isHandleFenced(dStale.handle))
        bStale.setFaults(failDeletes: false)
        try slotStale.removeIfPresent(expectedHandle: Data(repeating: 0x99, count: 32))
        #expect(bStale.counts.deletes == 1) // still only the single failed delete above
        try slotStale.removeIfPresent(expectedHandle: dStale.handle)
        #expect(try slotStale.current() == .vacant)
        #expect(!slotStale.isHandleFenced(dStale.handle))
    }

    @Test func credentialStoreIdentityTokenGenerationsAndMutatorGuards() throws {
        let d1 = try KeyedTestFixtures.directDevice(handleByte: 0x10)
        let b = InMemoryKeyedBacking(initialData: try KeyedPairingSlot.encodeEnvelopeForTesting(device: d1, phase: .unconfirmed))
        let slot = KeyedPairingSlot(backing: b)
        let store = InMemoryPairingStore(keyedBacking: b, keyedSlot: slot)
        let cred = PairingCredentialStore(store: store)

        let pUnconf = try #require(try cred.load())
        let t1 = PairingCredentialStore.identityToken(for: pUnconf)
        #expect(cred.admission(for: pUnconf) == .blocked)
        let id = TunnelPairingIdentity(instanceID: pUnconf.instanceID, fingerprint: pUnconf.fingerprint)
        #expect(!cred.cachedAdmissionIsReady(matching: id))

        let snapUnconf = try slot.current()
        let snapApproved = try slot.change(snapUnconf, .approve)
        let pApproved = try #require(try cred.load())
        let t2 = PairingCredentialStore.identityToken(for: pApproved)
        #expect(t1 == t2)

        let gensBeforeConfirm = cred.currentGenerations()
        _ = try slot.change(snapApproved, .trafficOK)
        let pConfirmed = try #require(try cred.load())
        let t3 = PairingCredentialStore.identityToken(for: pConfirmed)
        #expect(t2 == t3)
        // approved -> confirmed must NOT bump storedAccessGeneration.
        #expect(cred.currentGenerations().accessMutationGeneration == gensBeforeConfirm.accessMutationGeneration)
        #expect(cred.currentGenerations().pairingGeneration == gensBeforeConfirm.pairingGeneration)

        // Legacy mutators refuse keyed pairings.
        #expect(throws: PairingCredentialStoreError.staleGeneration) {
            _ = try cred.updateRelayAccess(
                expectedPairingGen: gensBeforeConfirm.pairingGeneration,
                expectedAccessGen: gensBeforeConfirm.accessMutationGeneration,
                relayOrigin: "https://relay.example",
                deviceToken: "tok",
                expiresAtString: nil
            )
        }
        #expect(throws: PairingCredentialStoreError.staleGeneration) {
            _ = try cred.replaceLocalEndpoints(expectedPairingGen: gensBeforeConfirm.pairingGeneration, endpoints: [])
        }
        #expect(throws: PairingCredentialStoreError.staleGeneration) {
            _ = try cred.clearRelayAccess(
                expectedPairingGen: gensBeforeConfirm.pairingGeneration,
                expectedAccessGen: gensBeforeConfirm.accessMutationGeneration
            )
        }

        // delete() clears slot cache; re-pair with new handle gets a distinct token.
        try cred.delete()
        #expect(try slot.current() == .vacant)

        let d2 = try KeyedTestFixtures.directDevice(handleByte: 0x20)
        b.seedRaw(try KeyedPairingSlot.encodeEnvelopeForTesting(device: d2, phase: .approved))
        slot.invalidateCache()
        let pRepaired = try #require(try cred.load())
        #expect(PairingCredentialStore.identityToken(for: pRepaired) != t1)
    }

    @MainActor
    @Test func verifiedRemovalWithUnreadableSlotStopsRouteAndRetriesWithoutDeletingAgain() async throws {
        let device = try KeyedTestFixtures.directDevice(addresses: ["127.0.0.1"], port: 7657)
        let backing = InMemoryKeyedBacking(
            initialData: try KeyedPairingSlot.encodeEnvelopeForTesting(device: device, phase: .confirmed)
        )
        let slot = KeyedPairingSlot(backing: backing)
        let credentials = PairingCredentialStore(store: InMemoryPairingStore(keyedBacking: backing, keyedSlot: slot))
        let transport = FakeTunnelTransport(connectionMode: .plDirect, connection: .init(localPort: 19448, via: .lan))
        let factory = FakeTransportFactory([transport])
        let owner = TunnelLifecycleOwner(
            credentialStore: credentials,
            tokenRefresher: FakeTokenRefresher().seam,
            makeTransport: { factory.make() },
            pathMonitoringSource: NoopPathMonitoringSource(),
            probe: { _, _ in true },
            unlockNotificationCenter: NotificationCenter()
        )
        owner.start()
        try await waitUntil { if case .connected = owner.state { return true }; return false }
        _ = try slot.change(slot.current(), .revoked)
        #expect(try credentials.load() == nil)
        backing.setFaults(failReads: true)
        try await waitUntil { owner.state == .error(.keychainUnavailable) && transport.disconnectCount > 0 }
        #expect(owner.localPort == nil)
        #expect(owner.connectionVerdict.failureCause == .keychainUnavailable)
        #expect(!owner.pairingEnded)
        backing.setFaults(failReads: false)
        await owner.reevaluatePairing()
        try await waitUntil { owner.pairingEnded && !owner.hasPersistedPairing }
        #expect(owner.connectionVerdict.failureCause == .revoked)
        #expect(backing.counts.deletes == 1)
        await owner.stop()
    }

    @MainActor
    @Test func lifecycleUnconfirmedConfirmObservationRelayDeleteAndRevokeRaces() async throws {
        // 1. .unconfirmed stays dormant (0 dials), confirmKeyedPairing fires Observation and connects.
        let direct = try KeyedTestFixtures.directDevice(addresses: ["127.0.0.1"], port: 7657)
        let backing = InMemoryKeyedBacking(initialData: try KeyedPairingSlot.encodeEnvelopeForTesting(device: direct, phase: .unconfirmed))
        let notice = OSAllocatedUnfairLock(initialState: false)
        let slot = KeyedPairingSlot(backing: backing, persistRevocationNotice: { value in
            notice.withLock { $0 = value }
        })
        let store = InMemoryPairingStore(keyedBacking: backing, keyedSlot: slot)
        let credentials = PairingCredentialStore(store: store)
        let transport = FakeTunnelTransport(connectionMode: .plDirect, connection: .init(localPort: 19444, via: .lan))
        let factory = FakeTransportFactory([transport])
        let owner = TunnelLifecycleOwner(
            credentialStore: credentials,
            tokenRefresher: FakeTokenRefresher().seam,
            makeTransport: { factory.make() },
            pathMonitoringSource: NoopPathMonitoringSource(),
            probe: { _, _ in true },
            unlockNotificationCenter: NotificationCenter()
        )
        let appState = AppState.forSnapshot(
            config: AppConfig(isScreenCaptureEnabled: false, isMicrophoneCaptureEnabled: false, serverURL: ServiceMode.bundledServiceURL),
            tunnelLifecycleOwner: owner,
            triggerTunnelConnectedSync: { _ in },
            journalMarkConfirmationStore: InMemoryJournalMarkConfirmationStore(settled: true),
            pairingStoring: store,
            pairingLoad: { try store.load() },
            pairingSave: { try store.save($0) }
        )
        appState.startTunnelLifecycleOwner()
        try await waitUntil { owner.hasPersistedPairing && owner.isTunnelManaged }
        #expect(transport.connectAttempts == 0)
        #expect(owner.state == .disconnected)
        #expect(appState.needsJournalMarkConfirmation)
        #expect(!appState.isJournalMarkConfirmed)
        #expect(!appState.isPairedIngestReady)
        let sheet = JournalMarkSheetContent(
            phase: .unverified,
            onMismatch: {},
            onConfirm: {},
            onCancelPairing: {},
            onContinueAnyway: {},
            allowContinueAnyway: !appState.isCurrentPairingKeyed
        )
        #expect(!sheet.allowContinueAnyway)
        #expect(!appState.recordJournalMarkConfirmed(compared: false))
        #expect(!appState.recordJournalMarkConfirmed(compared: true))

        // Direct SPL/1 submitPairingLink refused while keyed pairing is stored.
        await appState.pairingCoordinator.submitPairingLink(KeyedTestFixtures.sampleSPL1Link)
        #expect(appState.pairingCoordinator.state == .failed(.localSetup))

        // URL ingress accepts solstone://pair# and https://go.solstone.app/p# for valid 07/08 without error.
        for raw in [
            "solstone://pair#\(KeyedTestFixtures.loopback07)",
            "https://go.solstone.app/p#\(KeyedTestFixtures.relay08)",
        ] {
            appState.handleIngressURLString(raw)
            #expect(appState.pendingPairingLinkError == nil)
        }

        // Derive mark for questionKey, confirm via confirmKeyedPairing, verify Observation fires and tunnel connects.
        let mark = try #require(await appState.markForAnswer(questionKey: "q1"))
        let observed = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = appState.isJournalMarkConfirmed
            _ = appState.needsJournalMarkConfirmation
        } onChange: {
            observed.withLock { $0 = true }
        }
        let tokenBefore = appState.journalHomeBaseChangeToken
        let confirmed = await appState.confirmKeyedPairing(questionKey: "q1", mark: mark)
        #expect(confirmed)
        #expect(observed.withLock { $0 })
        #expect(appState.isJournalMarkConfirmed)
        #expect(!appState.needsJournalMarkConfirmation)
        #expect(appState.confirmedMark == mark)
        #expect(appState.journalHomeBaseChangeToken == tokenBefore + 1)
        try await waitUntil { transport.connectAttempts >= 1 }
        if case .connected = owner.state {} else { Issue.record("expected connected state, got \(owner.state)") }

        // Neither ingress nor a paste can replace the connection or clear its answer.
        let saved = try slot.current()
        appState.handleIngressURLString("solstone://pair#\(KeyedTestFixtures.relay08)")
        #expect(appState.showingDisconnectFirst)
        #expect(appState.pendingPairingLink == nil)
        for link in [relayPairWindowLink, "https://go.solstone.app/p#\(KeyedTestFixtures.lan07)"] {
            appState.showingDisconnectFirst = false
            _ = await appState.submitPairingInput(link)
            #expect(appState.showingDisconnectFirst)
            #expect(appState.isJournalMarkConfirmed)
            #expect(try slot.current() == saved)
        }

        // 2. retirePairingAndFailRevoked when slot.revoked() already deleted the Keychain item before beginInvalidation.
        let curSnap = try slot.current()
        _ = try slot.change(curSnap, .revoked)
        // A second reader wins the race with transport delivery. Its load bumps generation.
        #expect(try credentials.load() == nil)
        #expect(notice.withLock { $0 })
        transport.emit(.failed(.revoked))
        try await waitUntil { owner.state == .error(.revoked) }
        #expect(!owner.hasPersistedPairing)
        #expect(owner.cachedKeyedPhase == nil)
        #expect(owner.connectionVerdict.failureCause == .revoked)
        #expect(!appState.canResumeKeyedComparison)
        #expect(!appState.isNeverPairedLocalOnly)
        #expect(appState.serviceNeedsAttention)
        if case .pairAgain = appState.journalPill {} else { Issue.record("revocation lost after slot removal") }
        #expect(transport.disconnectCount >= 1)
        await owner.stop()

        let coldSlot = KeyedPairingSlot(
            backing: backing, initialRevocationNotice: notice.withLock { $0 },
            persistRevocationNotice: { value in notice.withLock { $0 = value } }
        )
        let cold = TunnelLifecycleOwner(
            keychainStore: InMemoryPairingStore(keyedBacking: backing, keyedSlot: coldSlot),
            pathMonitoringSource: NoopPathMonitoringSource()
        )
        #expect(cold.pairingEnded)
        #expect(cold.connectionVerdict.failureCause == .revoked)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        try coldSlot.saveLegacy(decoder.decode(StoredPairing.self, from: KeyedTestFixtures.frozenLegacyJSON))
        #expect(!notice.withLock { $0 })
        try coldSlot.deleteSerialized()
        let empty = TunnelLifecycleOwner(
            keychainStore: InMemoryPairingStore(keyedBacking: backing, keyedSlot: coldSlot),
            pathMonitoringSource: NoopPathMonitoringSource()
        )
        #expect(!empty.pairingEnded)
        #expect(empty.connectionVerdict.failureCause == nil)

        // 3. unpair() on .unconfirmed deletes without dialing.
        let b3 = InMemoryKeyedBacking(initialData: try KeyedPairingSlot.encodeEnvelopeForTesting(device: direct, phase: .unconfirmed))
        let s3 = InMemoryPairingStore(keyedBacking: b3)
        let t3 = FakeTunnelTransport()
        let o3 = TunnelLifecycleOwner(
            keychainStore: s3,
            loadPairing: { try s3.load() },
            tokenRefresher: FakeTokenRefresher().seam,
            makeTransport: { t3 },
            pathMonitoringSource: NoopPathMonitoringSource(),
            probe: { _, _ in true },
            unlockNotificationCenter: NotificationCenter()
        )
        let a3 = AppState.forSnapshot(
            tunnelLifecycleOwner: o3,
            pairingStoring: s3,
            pairingLoad: { try s3.load() },
            pairingSave: { try s3.save($0) }
        )
        a3.startTunnelLifecycleOwner()
        try await waitUntil { o3.hasPersistedPairing }
        let unpairedUnconf = await a3.pairingCoordinator.unpair()
        #expect(unpairedUnconf)
        #expect(t3.connectAttempts == 0)
        #expect(try s3.load() == nil)
        await o3.stop()

        // 4. Relay-only SPL/2 connects and issues DELETE /app/network/api/clients/sha256%3A<cid> on online unpair().
        let server = try LoopbackDeleteServer()
        defer { server.stop() }
        let relay = try KeyedTestFixtures.relayDevice()
        let b4 = InMemoryKeyedBacking(initialData: try KeyedPairingSlot.encodeEnvelopeForTesting(device: relay, phase: .confirmed))
        let slot4 = KeyedPairingSlot(backing: b4, routeChecker: { _, _, _ in true })
        let s4 = InMemoryPairingStore(keyedBacking: b4, keyedSlot: slot4)
        let cred4 = PairingCredentialStore(store: s4)
        let mainTransport = FakeTunnelTransport(connectionMode: .plViaSpl, connection: .init(localPort: server.port, via: .relay))
        let controlTransport = FakeTunnelTransport(connectionMode: .plViaSpl, connection: .init(localPort: server.port, via: .relay))
        let f4 = FakeTransportFactory([mainTransport, controlTransport])
        let o4 = TunnelLifecycleOwner(
            credentialStore: cred4,
            loadPairing: { try cred4.load() },
            tokenRefresher: FakeTokenRefresher().seam,
            makeTransport: { f4.make() },
            pathMonitoringSource: NoopPathMonitoringSource(),
            probe: { _, _ in true },
            unlockNotificationCenter: NotificationCenter()
        )
        o4.start()
        try await waitUntil { o4.state == .connected(localPort: server.port, via: .relay) }
        #expect(o4.isTunnelManaged)
        #expect(o4.dialableRelayHost == "relay.example")
        let coord4 = PairingCoordinator(
            credentialStore: cred4,
            loadPairing: { try cred4.load() },
            reactivate: { await o4.reevaluatePairing() },
            retireOwnCredential: { pairing, opID in await o4.retireInvalidatedPairing(pairing, operationID: opID) },
            fenceOrdinaryTraffic: { _ in await o4.completeOrdinaryTrafficFence() }
        )
        let okRelayUnpair = await coord4.unpair()
        #expect(okRelayUnpair)
        #expect(server.requestLines.contains("DELETE /app/network/api/clients/sha256%3A\(KeyedTestFixtures.cidHex) HTTP/1.1"))
        #expect(try cred4.load() == nil)
        #expect(try cred4.carriedPairingRecord().invalidation == nil)
        await o4.stop()

        // 5. revoked() deletes Keychain item DURING retireOwnCredential in unpair() AND in recoverDurableInvalidation().
        for useRecovery in [false, true] {
            let b5 = InMemoryKeyedBacking(initialData: try KeyedPairingSlot.encodeEnvelopeForTesting(device: direct, phase: .confirmed))
            let slot5 = KeyedPairingSlot(backing: b5)
            let s5 = InMemoryPairingStore(keyedBacking: b5, keyedSlot: slot5)
            let cred5 = PairingCredentialStore(store: s5)
            let p5 = try #require(try cred5.load())
            if useRecovery {
                _ = try cred5.beginInvalidation(for: p5)
            }
            let coord5 = PairingCoordinator(
                credentialStore: cred5,
                loadPairing: { try cred5.load() },
                retireOwnCredential: { _, _ in
                    let snap = try! slot5.current()
                    _ = try! slot5.change(snap, .revoked)
                    return false
                }
            )
            if useRecovery {
                await coord5.recoverDurableInvalidation()
                #expect(coord5.state == .idle)
            } else {
                #expect(await coord5.unpair())
            }
            #expect(try cred5.load() == nil)
            #expect(try cred5.carriedPairingRecord().invalidation == nil)
        }

        // 5b. If revoked() fails to delete (leaving item fenced) during retireOwnCredential, invalidation stays set.
        for useRecovery in [false, true] {
            let b5f = InMemoryKeyedBacking(initialData: try KeyedPairingSlot.encodeEnvelopeForTesting(device: direct, phase: .confirmed))
            let slot5f = KeyedPairingSlot(backing: b5f)
            let s5f = InMemoryPairingStore(keyedBacking: b5f, keyedSlot: slot5f)
            let cred5f = PairingCredentialStore(store: s5f)
            let p5f = try #require(try cred5f.load())
            if useRecovery {
                _ = try cred5f.beginInvalidation(for: p5f)
            }
            let coord5f = PairingCoordinator(
                credentialStore: cred5f,
                loadPairing: { try cred5f.load() },
                retireOwnCredential: { _, _ in
                    b5f.setFaults(failDeletes: true)
                    let snap = try! slot5f.current()
                    _ = try? slot5f.change(snap, .revoked)
                    return false
                }
            )
            if useRecovery {
                await coord5f.recoverDurableInvalidation()
                #expect(coord5f.state == .failed(.localSetup))
            } else {
                #expect(!(await coord5f.unpair()))
                #expect(coord5f.state == .failed(.localSetup))
            }
            #expect((try s5f.loadCarriedPairingRecord()).invalidation != nil)
            // Finish the failed deletion before the in-memory backing's object
            // identifier can be reused by an unrelated fixture.
            b5f.setFaults(failDeletes: false)
            try slot5f.removeIfPresent(expectedHandle: direct.handle)
            #expect(!slot5f.isHandleFenced(direct.handle))
        }

        // 5c. retirePairingAndFailRevoked ignores stale generations and preserves keyed or legacy replacements without mutating admission or state.
        let dReplace = try KeyedTestFixtures.directDevice(handleByte: 0x33)
        let b7 = InMemoryKeyedBacking(initialData: try KeyedPairingSlot.encodeEnvelopeForTesting(device: direct, phase: .confirmed))
        let slot7 = KeyedPairingSlot(backing: b7)
        let s7 = InMemoryPairingStore(keyedBacking: b7, keyedSlot: slot7)
        let cred7 = PairingCredentialStore(store: s7)
        let t7 = FakeTunnelTransport(connectionMode: .plDirect, connection: .init(localPort: 19445, via: .lan))
        let f7 = FakeTransportFactory([t7])
        let o7 = TunnelLifecycleOwner(
            credentialStore: cred7,
            loadPairing: { try cred7.load() },
            tokenRefresher: FakeTokenRefresher().seam,
            makeTransport: { f7.make() },
            pathMonitoringSource: NoopPathMonitoringSource(),
            probe: { _, _ in true },
            unlockNotificationCenter: NotificationCenter()
        )
        o7.start()
        try await waitUntil { if case .connected = o7.state { return true }; return false }
        let g7 = cred7.currentGenerations()
        let state7 = o7.state
        await o7.retirePairingAndFailRevoked(expectedPairing: g7.pairingGeneration &+ 1, expectedAccess: g7.accessMutationGeneration)
        #expect(try cred7.load()?.keyed?.handle == direct.handle)
        #expect(o7.carriedPairingAdmission == .ready)
        #expect(o7.state == state7)
        #expect(t7.disconnectCount == 0)

        b7.seedRaw(try KeyedPairingSlot.encodeEnvelopeForTesting(device: dReplace, phase: .confirmed))
        slot7.invalidateCache()
        await o7.retirePairingAndFailRevoked(expectedPairing: g7.pairingGeneration, expectedAccess: g7.accessMutationGeneration)
        #expect(try cred7.load()?.keyed?.handle == dReplace.handle)
        #expect(o7.carriedPairingAdmission == .ready)
        #expect(o7.state == state7)
        #expect(t7.disconnectCount == 0)
        await o7.stop()

        let b8 = InMemoryKeyedBacking(initialData: try KeyedPairingSlot.encodeEnvelopeForTesting(device: direct, phase: .confirmed))
        let slot8 = KeyedPairingSlot(backing: b8)
        let s8 = InMemoryPairingStore(keyedBacking: b8, keyedSlot: slot8)
        let cred8 = PairingCredentialStore(store: s8)
        let t8 = FakeTunnelTransport(connectionMode: .plDirect, connection: .init(localPort: 19446, via: .lan))
        let f8 = FakeTransportFactory([t8])
        let o8 = TunnelLifecycleOwner(
            credentialStore: cred8,
            loadPairing: { try cred8.load() },
            tokenRefresher: FakeTokenRefresher().seam,
            makeTransport: { f8.make() },
            pathMonitoringSource: NoopPathMonitoringSource(),
            probe: { _, _ in true },
            unlockNotificationCenter: NotificationCenter()
        )
        o8.start()
        try await waitUntil { if case .connected = o8.state { return true }; return false }
        let g8 = cred8.currentGenerations()
        let state8 = o8.state
        b8.seedRaw(KeyedTestFixtures.frozenLegacyJSON)
        slot8.invalidateCache()
        await o8.retirePairingAndFailRevoked(expectedPairing: g8.pairingGeneration, expectedAccess: g8.accessMutationGeneration)
        #expect(try cred8.load()?.instanceID == "instance-legacy")
        #expect(o8.carriedPairingAdmission == .ready)
        #expect(o8.state == state8)
        #expect(t8.disconnectCount == 0)
        await o8.stop()

        // 5d. retryRevokedPairingRetirement deletes a fenced keyed item once transient Keychain delete failure clears.
        let b9 = InMemoryKeyedBacking(initialData: try KeyedPairingSlot.encodeEnvelopeForTesting(device: direct, phase: .confirmed))
        let slot9 = KeyedPairingSlot(backing: b9)
        let s9 = InMemoryPairingStore(keyedBacking: b9, keyedSlot: slot9)
        let cred9 = PairingCredentialStore(store: s9)
        let t9 = FakeTunnelTransport(connectionMode: .plDirect, connection: .init(localPort: 19447, via: .lan))
        let f9 = FakeTransportFactory([t9])
        let o9 = TunnelLifecycleOwner(
            credentialStore: cred9,
            loadPairing: { try cred9.load() },
            tokenRefresher: FakeTokenRefresher().seam,
            makeTransport: { f9.make() },
            pathMonitoringSource: NoopPathMonitoringSource(),
            probe: { _, _ in true },
            unlockNotificationCenter: NotificationCenter()
        )
        o9.start()
        try await waitUntil { if case .connected = o9.state { return true }; return false }
        b9.setFaults(failDeletes: true)
        let snap9 = try slot9.current()
        _ = try? slot9.change(snap9, .revoked)
        let g9 = cred9.currentGenerations()
        await o9.retirePairingAndFailRevoked(expectedPairing: g9.pairingGeneration, expectedAccess: g9.accessMutationGeneration)
        #expect(o9.state == .error(.revoked))
        #expect(slot9.isHandleFenced(direct.handle))
        b9.setFaults(failDeletes: false)
        await o9.retryRevokedPairingRetirement()
        #expect(!slot9.isHandleFenced(direct.handle))
        #expect(try cred9.load() == nil)
        #expect(!o9.hasPersistedPairing)
        await o9.stop()

        // 6. SPL/2 link rejected when legacy SPL/1 pairing is stored.
        let b6 = InMemoryKeyedBacking(initialData: KeyedTestFixtures.frozenLegacyJSON)
        let s6 = InMemoryPairingStore(keyedBacking: b6)
        let cred6 = PairingCredentialStore(store: s6)
        let coord6 = PairingCoordinator(credentialStore: cred6, loadPairing: { try cred6.load() })
        await coord6.submitKeyedPairingLink(Data(KeyedTestFixtures.loopback07.utf8))
        #expect(coord6.state == .failed(.localSetup))
        #expect(try cred6.load()?.instanceID == "instance-legacy")
    }

    @MainActor
    @Test func sameMachineKeyedPairClientAndSettingsShortCircuit() async throws {
        let jid = try KeyedTestFixtures.derivedJID()
        let requests = OSAllocatedUnfairLock<[(String, String?)]>(initialState: [])

        func makeClient(
            socket: String?,
            exists: Bool,
            handler: @escaping @Sendable (URLRequest, JournalLocalRoute) -> (Int, Data)
        ) -> JournalLocalHTTPClient {
            let env: [String: String] = ["SOLSTONE_JOURNAL_SOCKET": socket ?? ""]
            let record = socket.map {
                JournalLocalRuntime(generation: "g1", journalRoot: "/var/tmp/j", tcpPort: 5015, socketPath: $0)
            }
            return JournalLocalHTTPClient(
                environment: env,
                ownRoots: { ["/var/tmp/j"] },
                socketExists: { _ in exists },
                readRecord: { _ in record },
                exchange: { req, route in
                    requests.withLock { $0.append((req.url?.path ?? "", route.socket)) }
                    let (code, body) = handler(req, route)
                    let resp = HTTPURLResponse(url: req.url!, statusCode: code, httpVersion: "HTTP/1.1", headerFields: nil)!
                    return (body, resp)
                }
            )
        }

        // 0 TCP requests when no Unix owner socket exists.
        let noSock = makeClient(socket: nil, exists: false) { _, _ in (200, Data()) }
        let resNoSock = await SameMachineKeyedPairClient(client: noSock).start()
        if case .failure(let f) = resNoSock { #expect(f.kind == .transport) } else { Issue.record("expected transport failure") }
        #expect(requests.withLock { $0.isEmpty })

        let missingSock = makeClient(socket: "/var/tmp/missing.sock", exists: false) { _, _ in (200, Data()) }
        let resMissing = await SameMachineKeyedPairClient(client: missingSock).start()
        if case .failure(let f) = resMissing { #expect(f.kind == .transport) } else { Issue.record("expected transport failure") }
        #expect(requests.withLock { $0.isEmpty })

        func runWithPostReply(status: Int, body: Data) async -> Result<SameMachineKeyedPairStartResponse, SameMachinePairStartFailure> {
            let sock = "/var/tmp/test-journal.sock"
            let client = makeClient(socket: sock, exists: true) { req, _ in
                switch req.url?.path {
                case "/_solstone/local-runtime":
                    return (200, Data("{\"generation\":\"g1\",\"journal_root\":\"/var/tmp/j\",\"tcp_port\":5015,\"socket_path\":\"\(sock)\"}".utf8))
                case "/app/link/api/identity":
                    return (200, Data("{\"instance_id\":\"\(jid)\"}".utf8))
                case "/app/network/spl-local":
                    return (status, body)
                default:
                    return (404, Data())
                }
            }
            return await SameMachineKeyedPairClient(client: client).start()
        }

        // Refuses 409, 404, 503.
        if case .failure(let f) = await runWithPostReply(status: 409, body: Data()) { #expect(f.kind == .notOwnJournal) } else { Issue.record("expected 409") }
        if case .failure(let f) = await runWithPostReply(status: 404, body: Data()) { #expect(f.kind == .httpStatus(404)) } else { Issue.record("expected 404") }
        if case .failure(let f) = await runWithPostReply(status: 503, body: Data()) { #expect(f.kind == .httpStatus(503)) } else { Issue.record("expected 503") }

        // Refuses wrong jid, non-loopback 07, relay 08.
        if case .failure(let f) = await runWithPostReply(status: 200, body: Data("{\"jid\":\"\(KeyedTestFixtures.otherJID)\",\"fragment\":\"\(KeyedTestFixtures.loopback07)\"}".utf8)) {
            #expect(f.kind == .notOwnJournal)
        } else { Issue.record("expected wrong jid") }
        if case .failure(let f) = await runWithPostReply(status: 200, body: Data("{\"jid\":\"\(jid)\",\"fragment\":\"\(KeyedTestFixtures.lan07)\"}".utf8)) {
            #expect(f.kind == .decode)
        } else { Issue.record("expected lan 07 reject") }
        if case .failure(let f) = await runWithPostReply(status: 200, body: Data("{\"jid\":\"\(jid)\",\"fragment\":\"\(KeyedTestFixtures.relay08)\"}".utf8)) {
            #expect(f.kind == .decode)
        } else { Issue.record("expected relay 08 reject") }

        // Accepts valid loopback 07 over Unix socket.
        switch await runWithPostReply(status: 200, body: Data("{\"jid\":\"\(jid)\",\"fragment\":\"\(KeyedTestFixtures.loopback07)\"}".utf8)) {
        case .success(let resp):
            #expect(resp.expectedJID == jid)
            #expect(resp.fragment.count == KeyedTestFixtures.loopback07.utf8.count)
            resp.fragment.wipe()
        case .failure(let f):
            Issue.record("expected valid loopback 07, got \(f)")
        }
        // Every request sent used a non-nil Unix socket (0 TCP).
        #expect(requests.withLock { $0.allSatisfy { $0.1 != nil } })

        // runSettingsSameComputerLink short-circuits legacy polling, and JournalMarkConfirmationDriver opens sheet even if lastSubmissionWasSameComputer is true for keyed.
        let direct = try KeyedTestFixtures.directDevice(addresses: ["127.0.0.1"], port: 7657)
        let b = InMemoryKeyedBacking(initialData: try KeyedPairingSlot.encodeEnvelopeForTesting(device: direct, phase: .unconfirmed))
        let s = InMemoryPairingStore(keyedBacking: b)
        let owner = TunnelLifecycleOwner(
            keychainStore: s,
            loadPairing: { try s.load() },
            tokenRefresher: FakeTokenRefresher().seam,
            makeTransport: { FakeTunnelTransport() },
            pathMonitoringSource: NoopPathMonitoringSource(),
            probe: { _, _ in true },
            unlockNotificationCenter: NotificationCenter()
        )
        let state = AppState.forSnapshot(tunnelLifecycleOwner: owner, pairingStoring: s, pairingLoad: { try s.load() }, pairingSave: { try s.save($0) })
        owner.start()
        try await waitUntil { state.isCurrentPairingKeyed }
        // runSettingsSameComputerLink(startKeyedPairing:) short-circuits legacy polling and leaves lastSubmissionWasSameComputer = false.
        let bEmpty = InMemoryKeyedBacking()
        let sEmpty = InMemoryPairingStore(keyedBacking: bEmpty)
        let oEmpty = TunnelLifecycleOwner(
            keychainStore: sEmpty,
            loadPairing: { try sEmpty.load() },
            tokenRefresher: FakeTokenRefresher().seam,
            makeTransport: { FakeTunnelTransport() },
            pathMonitoringSource: NoopPathMonitoringSource(),
            probe: { _, _ in true },
            unlockNotificationCenter: NotificationCenter()
        )
        let stateEmpty = AppState.forSnapshot(tunnelLifecycleOwner: oEmpty, pairingStoring: sEmpty, pairingLoad: { try sEmpty.load() }, pairingSave: { try sEmpty.save($0) })
        let driverEmpty = JournalMarkConfirmationDriver()
        let keyedCalls = OSAllocatedUnfairLock(initialState: 0)
        _ = await runSettingsSameComputerLink(
            appState: stateEmpty,
            journalMarkDriver: driverEmpty,
            startKeyedPairing: {
                keyedCalls.withLock { $0 += 1 }
                return .failure(SameMachinePairStartFailure(kind: .notOwnJournal))
            }
        )
        #expect(keyedCalls.withLock { $0 == 1 })
        stateEmpty.startLocalKeyedPairing = {
            keyedCalls.withLock { $0 += 1 }
            return .failure(SameMachinePairStartFailure(kind: .httpStatus(404)))
        }
        let refused = await runOwnerSameMachineLink(appState: stateEmpty, journalMarkDriver: driverEmpty)
        #expect(keyedCalls.withLock { $0 == 2 })
        #expect(refused.tone == .error && refused.offersPairingLink)
        #expect(stateEmpty.pendingSameComputerLink == nil)
        #expect(!stateEmpty.pairingCoordinator.lastSubmissionWasSameComputer)
        await oEmpty.stop()

        // Trigger sameComputer = true via submitPairingLink (which refuses stored.isKeyed after recording the flag),
        // then confirm JournalMarkConfirmationDriver still opens the mark sheet for a keyed pairing.
        await state.pairingCoordinator.submitPairingLink(KeyedTestFixtures.sampleSPL1Link, sameComputer: true)
        #expect(state.pairingCoordinator.lastSubmissionWasSameComputer)
        let driver = JournalMarkConfirmationDriver()
        driver.startIfNeeded(for: .paired, appState: state)
        #expect(driver.isPresented)
        try await waitUntil {
            if case .valid = driver.phase { return true }
            return false
        }
        // Confirm failure leaves sheet open in .unverified (not silently dismissed).
        b.setFaults(failWrites: true)
        let task = driver.confirm(appState: state)
        await task?.value
        #expect(driver.isPresented)
        #expect(driver.phase == .unverified)
        await owner.stop()
    }

    @MainActor
    @Test(arguments: [true, false])
    func handoffChecksTheAcceptedJournalBeforeApprovingTheMark(matches: Bool) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let direct = try KeyedTestFixtures.directDevice(addresses: ["127.0.0.1"])
        let fingerprint = CertChain.sha256Fingerprint(of: try #require(CertChain.certificates(fromPEM: KeyedTestFixtures.caPEM).first))
        let accepted = SetupAcceptedStep5Snapshot(
            handoffID: UUID(), journalRootPath: dir.path,
            expectedInstanceID: try KeyedTestFixtures.derivedJID(),
            expectedCAFingerprint: matches ? fingerprint : String(repeating: "0", count: 64)
        )
        try SetupContinuationStore(directory: dir).save(
            SetupContinuation(phase: .connection, accepted: accepted, mode: .supporting)
        )
        let model = SetupModel(enabled: true, mailboxDirectory: dir)
        defer { model.stopSupportingTasks() }
        let backing = InMemoryKeyedBacking(initialData: try KeyedPairingSlot.encodeEnvelopeForTesting(device: direct, phase: .unconfirmed))
        let store = InMemoryPairingStore(keyedBacking: backing)
        let transport = FakeTunnelTransport(connectionMode: .plDirect, connection: .init(localPort: 19444, via: .lan))
        let owner = TunnelLifecycleOwner(
            keychainStore: store, loadPairing: { try store.load() },
            tokenRefresher: FakeTokenRefresher().seam, makeTransport: { transport },
            pathMonitoringSource: NoopPathMonitoringSource(), probe: { _, _ in true },
            unlockNotificationCenter: NotificationCenter()
        )
        let state = AppState.forSnapshot(
            setupModel: model, tunnelLifecycleOwner: owner, triggerTunnelConnectedSync: { _ in },
            pairingStoring: store, pairingLoad: { try store.load() }, pairingSave: { try store.save($0) }
        )
        // Another journal answers on the socket now. Only the saved handoff vouches for this pairing.
        state.startLocalKeyedPairing = { .success(KeyedTestFixtures.socketAnswer(jid: KeyedTestFixtures.otherJID)) }
        state.startTunnelLifecycleOwner()
        try await waitUntil { state.isCurrentPairingKeyed }
        model.startConnectionPhase()
        try await waitUntil {
            if case .failed = model.connectionStepState { return true }
            return model.keyedComparisonRequest != nil
        }
        #expect(!state.isPairedIngestReady)
        #expect(!state.isJournalMarkConfirmed)
        #expect(transport.connectAttempts == 0)
        if matches {
            let key = try #require(model.keyedComparisonRequest).uuidString
            let mark = try #require(await state.markForAnswer(questionKey: key))
            let fullMark = JournalMarkSheetContent.fullMark(mark)
            #expect(fullMark.contains(mark.icon1.name))
            #expect(fullMark.contains("\(mark.icon2.rot)°"))
            #expect(fullMark.hasSuffix(mark.words.joined(separator: " · ")))
            state.clearPendingKeyedComparison()
            model.keyedComparisonClosed()
            #expect(model.connectionStepState == .idle)
            #expect(state.canResumeKeyedComparison)
            #expect(!state.isNeverPairedLocalOnly)
            #expect(state.journalPill == .confirmMark(waiting: 0))
            let driver = JournalMarkConfirmationDriver()
            driver.reaskUnconfirmed(appState: state)
            try await waitUntil { driver.phase == .valid(mark) }
            let firstKey = try #require(driver.activeQuestionKey)
            driver.markUnverified(forQuestionKey: firstKey)
            driver.resumeKeyedComparison(appState: state)
            try await waitUntil { driver.phase == .valid(mark) }
            #expect(driver.activeQuestionKey != firstKey)
            #expect(!(await state.confirmKeyedPairing(questionKey: firstKey, mark: mark)))
            #expect(transport.connectAttempts == 0)
            await driver.confirm(appState: state)?.value
            #expect(!state.canResumeKeyedComparison)
            try await waitUntil { transport.connectAttempts == 1 }
        } else {
            #expect(model.keyedComparisonRequest == nil)
            #expect(await state.markForAnswer(questionKey: "stale") == nil)
        }
        await owner.stop()
    }

    @MainActor
    private struct OwnJournalRig {
        let backing = InMemoryKeyedBacking()
        let store: InMemoryPairingStore
        let transport = FakeTunnelTransport(connectionMode: .plDirect, connection: .init(localPort: 19445, via: .lan))
        let owner: TunnelLifecycleOwner
        let state: AppState
        let driver = JournalMarkConfirmationDriver()

        init(setupModel: SetupModel? = nil, approvalFailsToSave: Bool = false) throws {
            let backing = backing
            let store = InMemoryPairingStore(keyedBacking: backing, keyedSlot: KeyedPairingSlot(
                backing: backing,
                enroll: KeyedTestFixtures.enroll(try KeyedTestFixtures.directDevice(addresses: ["127.0.0.1"])) {
                    if approvalFailsToSave { backing.setFaults(failWrites: true) }
                }
            ))
            let transport = transport
            self.store = store
            owner = TunnelLifecycleOwner(
                keychainStore: store, loadPairing: { try store.load() },
                tokenRefresher: FakeTokenRefresher().seam, makeTransport: { transport },
                pathMonitoringSource: NoopPathMonitoringSource(), probe: { _, _ in true },
                unlockNotificationCenter: NotificationCenter()
            )
            if let setupModel {
                state = AppState.forSnapshot(
                    setupModel: setupModel, tunnelLifecycleOwner: owner, triggerTunnelConnectedSync: { _ in },
                    pairingStoring: store, pairingLoad: { try store.load() }, pairingSave: { try store.save($0) }
                )
            } else {
                state = AppState.forSnapshot(
                    tunnelLifecycleOwner: owner, triggerTunnelConnectedSync: { _ in },
                    pairingStoring: store, pairingLoad: { try store.load() }, pairingSave: { try store.save($0) }
                )
            }
            state.startTunnelLifecycleOwner()
        }

        func answers(_ jid: String) {
            state.startLocalKeyedPairing = { .success(KeyedTestFixtures.socketAnswer(jid: jid)) }
        }

        func expectVerifiedWithoutAsking() async throws {
            #expect(state.isJournalMarkConfirmed)
            #expect(state.isJournalMarkCompared)
            #expect(state.confirmedMark != nil)
            #expect(!state.needsJournalMarkConfirmation)
            driver.startIfNeeded(for: .paired, appState: state)
            driver.startIfUnconfirmed(appState: state)
            #expect(!driver.isPresented)
            try await waitUntil { transport.connectAttempts == 1 }
        }

        func expectNothingKept() throws {
            #expect(try store.load() == nil)
            #expect(!state.isJournalMarkConfirmed)
            #expect(state.confirmedMark == nil)
            #expect(!state.canResumeKeyedComparison)
            driver.startIfUnconfirmed(appState: state)
            driver.reaskUnconfirmed(appState: state)
            #expect(!driver.isPresented)
            #expect(transport.connectAttempts == 0)
        }
    }

    @MainActor
    @Test(arguments: [true, false])
    func settingsApprovesThisMacsJournalOnlyWhenItsSocketNamedIt(matches: Bool) async throws {
        let rig = try OwnJournalRig()
        rig.answers(matches ? try KeyedTestFixtures.derivedJID() : KeyedTestFixtures.otherJID)
        let outcome = await runOwnerSameMachineLink(appState: rig.state, journalMarkDriver: rig.driver)
        if matches {
            #expect(outcome.evidence == .pairingSameMachinePaired)
            try await rig.expectVerifiedWithoutAsking()
        } else {
            #expect(outcome.tone == .error)
            #expect(rig.state.pairingCoordinator.state == .failed(.instanceMismatch))
            try rig.expectNothingKept()
        }
        await rig.owner.stop()
    }

    @MainActor
    @Test(arguments: [true, false])
    func setupApprovesTheJournalItFindsOnlyWhenItsSocketNamedIt(matches: Bool) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = SetupModel(enabled: true, mailboxDirectory: dir)
        let rig = try OwnJournalRig(setupModel: model)
        try #require(model.setPhase(.journal))
        rig.answers(matches ? try KeyedTestFixtures.derivedJID() : KeyedTestFixtures.otherJID)
        let outcome = try #require(await model.connectDiscoveredJournal(driver: rig.driver))
        if matches {
            #expect(outcome.evidence == .pairingSameMachinePaired)
            try await rig.expectVerifiedWithoutAsking()
        } else {
            #expect(outcome.tone == .error)
            try rig.expectNothingKept()
        }
        await rig.owner.stop()
    }

    @MainActor
    @Test(arguments: [true, false])
    func setupAfterCreatingAJournalApprovesItOnlyWhenItsSocketNamedIt(matches: Bool) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try SetupContinuationStore(directory: dir).save(SetupContinuation(
            phase: .connection,
            accepted: SetupAcceptedStep5Snapshot(
                handoffID: UUID(), journalRootPath: dir.path,
                expectedInstanceID: try KeyedTestFixtures.derivedJID(),
                expectedCAFingerprint: CertChain.sha256Fingerprint(
                    of: try #require(CertChain.certificates(fromPEM: KeyedTestFixtures.caPEM).first)
                )
            ),
            mode: .supporting
        ))
        let model = SetupModel(enabled: true, mailboxDirectory: dir)
        defer { model.stopSupportingTasks() }
        let rig = try OwnJournalRig(setupModel: model)
        rig.answers(matches ? try KeyedTestFixtures.derivedJID() : KeyedTestFixtures.otherJID)
        model.startConnectionPhase()
        try await waitUntil {
            switch model.connectionStepState {
            case .connected, .failed: return true
            case .idle, .connecting: return model.keyedComparisonRequest != nil
            }
        }
        #expect(model.keyedComparisonRequest == nil)
        if matches {
            let approvedMark = try #require(rig.state.confirmedMark)
            #expect(model.connectionStepState == .connected(approvedMark))
            try await rig.expectVerifiedWithoutAsking()
            _ = NSApplication.shared
            let setup = SetupView(model: model, appState: rig.state, journalMarkDriver: rig.driver)
            let slotHeight = NSHostingView(rootView: setup.connectionMarkSlot.frame(width: 400)).fittingSize.height
            let confirmedHeight = NSHostingView(
                rootView: JournalMarkView(mark: approvedMark, isConfirmed: true).frame(width: 400)
            ).fittingSize.height
            let unconfirmedHeight = NSHostingView(
                rootView: JournalMarkView(mark: approvedMark, isConfirmed: false).frame(width: 400)
            ).fittingSize.height
            #expect(confirmedHeight > unconfirmedHeight)
            #expect(slotHeight == confirmedHeight)
        } else {
            guard case .failed = model.connectionStepState else {
                Issue.record("expected the step to fail, got \(model.connectionStepState)")
                return
            }
            try rig.expectNothingKept()
        }
        await rig.owner.stop()
    }

    @MainActor
    @Test func theFirstJournalRemembersHowMuchWasWaitingForIt() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = SetupModel(enabled: true, mailboxDirectory: dir)
        #expect(model.setPhase(.journal))
        #expect(model.finishLocally())
        let rig = try OwnJournalRig(setupModel: model)
        rig.state.snapshotJournalPillInputs = JournalPillInputs(hasJournal: false, pending: 12)
        #expect(rig.state.homeJournalStage == .waiting(12))
        #expect(rig.state.menuOffersJournal)
        rig.answers(try KeyedTestFixtures.derivedJID())
        _ = await runOwnerSameMachineLink(appState: rig.state, journalMarkDriver: rig.driver)

        #expect(rig.state.firstFill?.most == 12)
        rig.state.snapshotJournalPillInputs = JournalPillInputs(pending: 8)
        rig.state.refreshSyncPresentation()
        #expect(rig.state.homeJournalStage == .connected(left: 8))
        rig.state.snapshotJournalPillInputs?.activelyTransferring = true
        #expect(rig.state.homeJournalStage == .filling(left: 8))
        #expect(!rig.state.menuOffersJournal)
        rig.state.snapshotJournalPillInputs = JournalPillInputs()
        rig.state.refreshSyncPresentation()
        #expect(rig.state.homeJournalStage == .connected(left: 0))

        // It's about that journal only, and it ends with the next new memory even with Home closed.
        let kept = rig.state.firstFill
        rig.state.firstFill = FirstJournalFill(journal: .absent, most: 12)
        #expect(rig.state.homeJournalStage == nil)
        rig.state.firstFill = kept
        rig.state.openJournalImportPage()
        #expect(rig.state.firstFill == nil)
        rig.state.firstFill = kept
        rig.state.snapshotJournalPillInputs = JournalPillInputs(pending: 1)
        rig.state.refreshSyncPresentation()
        #expect(rig.state.firstFill == nil)
        #expect(rig.state.homeJournalStage == nil)

        // A create pressed as the link landed doesn't open setup over the journal it brought.
        #expect(!model.createJournalFromApp())
        #expect(model.phase == nil)
        await rig.owner.stop()
    }

    @MainActor
    @Test func aPastedLinkStillAsksEvenForThisMacsJournal() async throws {
        let rig = try OwnJournalRig()
        await rig.state.pairingCoordinator.submitKeyedPairingLink(Data(KeyedTestFixtures.loopback07.utf8))
        #expect(rig.state.pairingCoordinator.state == .paired)
        #expect(!rig.state.isJournalMarkConfirmed)
        rig.driver.startIfNeeded(for: .paired, appState: rig.state)
        #expect(rig.driver.isPresented)
        #expect(rig.transport.connectAttempts == 0)
        await rig.owner.stop()
    }

    @MainActor
    @Test func anApprovalThatCannotBeSavedAsksInstead() async throws {
        let rig = try OwnJournalRig(approvalFailsToSave: true)
        rig.answers(try KeyedTestFixtures.derivedJID())
        _ = await runOwnerSameMachineLink(appState: rig.state, journalMarkDriver: rig.driver)
        #expect(!rig.state.isJournalMarkConfirmed)
        #expect(!rig.state.isApprovingOwnJournal)
        rig.driver.startIfNeeded(for: .paired, appState: rig.state)
        #expect(rig.driver.isPresented)
        #expect(rig.transport.connectAttempts == 0)
        await rig.owner.stop()
    }

    @MainActor
    @Test func pairingActivityStagesExistingAndKeyedFormatsWithoutStartingPairing() throws {
        let delegate = AppDelegate()
        let state = AppState.forSnapshot()
        let links = [
            multiLoopbackDirectPairLink, relayPairWindowLink,
            "https://go.solstone.app/p#\(KeyedTestFixtures.lan07)",
            "https://go.solstone.app/p#\(KeyedTestFixtures.relay08)",
        ]
        for link in links {
            let fragment = try #require(URL(string: link)?.fragment)
            let activity = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
            activity.webpageURL = URL(string: link)
            #expect(delegate.handleIncomingUserActivity(activity, state: nil))
            delegate.drainPendingExternalIngress(into: state)
            #expect(state.takePendingPairingLink(forSetup: false) == link)
            #expect(delegate.handleIncomingUserActivity(activity, state: state))
            #expect(state.takePendingPairingLink(forSetup: false) == link)
            state.handleIngressURLString("solstone://pair#\(fragment)")
            #expect(state.takePendingPairingLink(forSetup: false) == link)
            #expect(state.pairingCoordinator.state == .idle)
        }
    }

    @MainActor
    @Test func bridgeFailureRetriesOnSameTransportAndRetiresBothCarriers() async throws {
        let direct = try KeyedTestFixtures.directDevice()
        let backing = InMemoryKeyedBacking(initialData: try KeyedPairingSlot.encodeEnvelopeForTesting(device: direct, phase: .confirmed))
        let slot = KeyedPairingSlot(backing: backing)
        let pairing = try #require(KeyedPairingSlot.storedPairingProjection(from: slot.current()))
        let first = StubCustody()
        let second = StubCustody()
        let trace = OSAllocatedUnfairLock<[String]>(initialState: [])
        let waiter = AsyncStream<Void>.makeStream()
        let driver = KeyedTunnelSession.Driver(
            openCustody: { _, _, _ in first.state.withLock { $0.cancelled } ? second : first },
            connect: { _ in
                let id: UInt64 = first.state.withLock { $0.cancelled } ? 2 : 1
                trace.withLock { $0.append("connect\(id)") }
                return id
            },
            setKeepalive: { _, _, _ in },
            startBridge: { id, _, _ in
                if id == 1 { throw LoopbackProxyError.listenerMissingPort }
                return LoopbackBinding(port: 12345, fallback: nil)
            },
            stopBridge: { id in trace.withLock { $0.append("stop\(id)") } },
            inboundActivity: { $0 },
            isTransferring: { _, _, _ in false },
            waitEvents: { id, _, _ in
                if id == 1 {
                    for await _ in waiter.stream {}
                    trace.withLock { $0.append("drain") }
                }
                return .init(events: [], closed: true)
            },
            requestReconnect: { _ in false },
            shutdown: { id in
                trace.withLock { $0.append("shutdown\(id)") }
                waiter.continuation.finish()
            },
            destroy: { id in trace.withLock { $0.append("destroy\(id)") } }
        )
        let session = KeyedTunnelSession(pairing: pairing, slot: slot, driver: driver)
        let transport = SPLTunnelTransport(makeSession: { _, _, _ in session })
        do {
            _ = try await transport.connect(pairing: pairing, candidates: [])
            Issue.record("expected first bind to fail")
        } catch LoopbackProxyError.listenerMissingPort {}
        let replacement = try await transport.connect(pairing: pairing, candidates: [])
        #expect(replacement.localPort == 12345)
        #expect(await transport.inboundActivitySnapshot() == 2)
        #expect(trace.withLock { $0 } == ["connect1", "stop1", "shutdown1", "drain", "destroy1", "connect2"])
        await transport.disconnect()
        #expect(second.state.withLock { $0.cancelled })
        #expect(Array(trace.withLock { $0 }.suffix(3)) == ["stop2", "shutdown2", "destroy2"])
    }

    @Test func keyedTunnelSessionMidConnectCancelRevokeDuringReconnectAndRelease() async throws {
        // Real FFI: current() == false returns 0 and calls release cleanly (deallocating custody).
        struct WeakCustodyBox: @unchecked Sendable { weak var value: StubCustody? }
        let weakBox = OSAllocatedUnfairLock(initialState: WeakCustodyBox())
        let sid0: UInt64 = await {
            let deadCustody = StubCustody()
            deadCustody.state.withLock { $0.current = false }
            weakBox.withLock { $0.value = deadCustody }
            return await KeyedConnector.connect(custody: deadCustody)
        }()
        #expect(sid0 == 0)
        try await waitUntil { weakBox.withLock { $0.value == nil } }

        let direct = try KeyedTestFixtures.directDevice()
        let backing = InMemoryKeyedBacking(initialData: try KeyedPairingSlot.encodeEnvelopeForTesting(device: direct, phase: .confirmed))
        let slot = KeyedPairingSlot(backing: backing)
        let snap = try slot.current()
        let proj = try #require(KeyedPairingSlot.storedPairingProjection(from: snap))

        // Mid-connect disconnect() immediately shuts down and destroys late non-zero sid.
        let connectEntered = AsyncStream<Void>.makeStream()
        let releaseConnect = AsyncStream<UInt64>.makeStream()
        let shutdowns = OSAllocatedUnfairLock<[UInt64]>(initialState: [])
        let destroys = OSAllocatedUnfairLock<[UInt64]>(initialState: [])
        let driver1 = KeyedTunnelSession.Driver(
            openCustody: { _, _, _ in StubCustody() },
            connect: { _ in
                connectEntered.continuation.yield(())
                for await sid in releaseConnect.stream { return sid }
                return 0
            },
            setKeepalive: { _, _, _ in },
            startBridge: { _, _, _ in LoopbackBinding(port: 12345, fallback: nil) },
            stopBridge: { _ in },
            inboundActivity: { _ in 0 },
            isTransferring: { _, _, _ in false },
            waitEvents: { _, _, _ in .init(events: [], closed: true) },
            requestReconnect: { _ in false },
            shutdown: { sid in shutdowns.withLock { $0.append(sid) } },
            destroy: { sid in destroys.withLock { $0.append(sid) } }
        )
        let session1 = KeyedTunnelSession(pairing: proj, slot: slot, driver: driver1)
        let connectTask = Task { try await session1.connect(endpoints: []) }
        for await _ in connectEntered.stream { break }
        await session1.disconnect()
        releaseConnect.continuation.yield(42)
        do {
            _ = try await connectTask.value
            Issue.record("expected cancellation")
        } catch is CancellationError {}
        #expect(shutdowns.withLock { $0 == [42] })
        #expect(destroys.withLock { $0 == [42] })

        // requestUpgrade() is a no-op; requestReconnect failure after revoked() stops reconnect loop and publishes .failed(.revoked).
        let custody2 = StubCustody()
        let reconnectCalls = OSAllocatedUnfairLock(initialState: 0)
        let waitGate = AsyncStream<KeyedTunnelSession.Driver.WaitBatch>.makeStream()
        let driver2 = KeyedTunnelSession.Driver(
            openCustody: { _, _, _ in custody2 },
            connect: { _ in 77 },
            setKeepalive: { _, _, _ in },
            startBridge: { _, _, _ in LoopbackBinding(port: 12346, fallback: nil) },
            stopBridge: { _ in },
            inboundActivity: { _ in 9 },
            isTransferring: { _, _, _ in false },
            waitEvents: { _, _, _ in
                for await batch in waitGate.stream { return batch }
                return .init(events: [], closed: true)
            },
            requestReconnect: { _ in
                reconnectCalls.withLock { $0 += 1 }
                custody2.revoked()
                return false
            },
            shutdown: { _ in waitGate.continuation.yield(.init(events: [], closed: true)) },
            destroy: { sid in destroys.withLock { $0.append(sid) } },
            backoffSchedule: .table([.milliseconds(10)])
        )
        let session2 = KeyedTunnelSession(pairing: proj, slot: slot, driver: driver2)
        let seenRevoked = OSAllocatedUnfairLock(initialState: false)
        let watcher = Task {
            for await st in session2.stateUpdates {
                if st == .failed(.revoked) {
                    seenRevoked.withLock { $0 = true }
                    break
                }
            }
        }
        _ = try await session2.connect(endpoints: [])
        _ = try await session2.startLoopbackBridge(preferredPort: nil)
        await session2.requestUpgrade()
        #expect(await session2.inboundActivitySnapshot() == 9)

        waitGate.continuation.yield(.init(events: [.stateChanged(connected: false, terminalReason: "drop")], closed: false))
        try await waitUntil { seenRevoked.withLock { $0 } }
        try await Task.sleep(for: .milliseconds(60))
        #expect(reconnectCalls.withLock { $0 == 1 })
        await session2.disconnect()
        watcher.cancel()
        #expect(destroys.withLock { $0.filter { $0 == 77 }.count == 1 })
    }
}
