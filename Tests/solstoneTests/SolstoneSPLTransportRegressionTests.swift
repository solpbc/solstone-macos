// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import os
@testable import SolstoneSPL
import Testing
@testable import solstone

/// Exercises Mac-side R1-R4 loopback bridge regressions (`TunnelSupervisor` + `RustTunnelSession`
/// + `spl_session_start_bridge`) against an isolated local TLS 1.3 + SPL/1 mux peer that
/// withholds `WINDOW_UPDATE`, forcing real per-stream zero-credit upload window exhaustion
/// (`POST` > 1 MiB initial SPL/1 `INITIAL_WINDOW`).
@Suite("SolstoneSPL Transport R1-R4 Regressions", .serialized)
struct SolstoneSPLTransportRegressionTests {
    /// Initial SPL/1 per-stream send window (`spl_core::mux::INITIAL_WINDOW`) is 1 MiB (1,048,576 B);
    /// a 2 MiB POST body against a peer sending no `WINDOW_UPDATE` deterministically stalls at 0 credit.
    private static let initialStreamWindowBytes = 1024 * 1024
    private static let zeroCreditUploadBodyBytes = 2 * 1024 * 1024

    @Test func r1ResetAtZeroUploadCreditWithConcurrentSibling200OnR4SurvivingCarrier() async throws {
        let bundle = try TestLocalSPLPeer.makeCertBundle()
        let peer = TestLocalSPLPeer(bundle: bundle) { _, path, _, _ in
            switch path {
            case "/ok":
                return .raw(Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok".utf8))
            default:
                return .raw(Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n".utf8))
            }
        }
        let exhaustedStreamID = OSAllocatedUnfairLock<UInt32?>(initialState: nil)
        let exhaustedBytes = OSAllocatedUnfairLock<Int>(initialState: 0)
        let allowReset = OSAllocatedUnfairLock(initialState: false)
        peer.setStreamDataObserver { sid, total in
            guard total >= Self.initialStreamWindowBytes else { return nil }
            exhaustedBytes.withLock { $0 = max($0, total) }
            let alreadySet = exhaustedStreamID.withLock { current -> Bool in
                if current != nil { return true }
                current = sid
                return false
            }
            if !alreadySet && allowReset.withLock({ $0 }) {
                return .streamLimitExceeded
            }
            return nil
        }
        let peerPort = try await peer.start()
        defer { peer.stop() }

        let resets = OSAllocatedUnfairLock(initialState: [ResetReason]())
        let pairing = TestLocalSPLPeer.makeStoredPairing(bundle: bundle, directPort: Int(peerPort))
        let sessionPolicy = await SPLTunnelTransport.sessionPolicy
        let supervisor = TunnelSupervisor(
            pairing: pairing,
            clientInfo: SPLClientInfo(userAgent: "solstone-macos/test", platform: .macos),
            policy: sessionPolicy,
            refusalStore: EphemeralRefusalStore()
        )
        defer { Task { await supervisor.disconnect() } }

        _ = try await supervisor.connect(endpoints: [.lan(host: "127.0.0.1", port: Int(peerPort), scope: "loopback")])
        let binding = try await supervisor.startLoopbackBridge(preferredPort: nil) { reason in
            resets.withLock { $0.append(reason) }
        }
        let cookie = LoopbackCapability.process.cookieHeaderValue

        // Arm immediate peer RESET(streamLimitExceeded) the moment upload credit hits zero (>= 256 KiB).
        allowReset.withLock { $0 = true }
        var uploadReq = Data("POST /stall-upload HTTP/1.1\r\nHost: 127.0.0.1:\(binding.port)\r\nCookie: \(cookie)\r\nContent-Length: \(Self.zeroCreditUploadBodyBytes)\r\nConnection: close\r\n\r\n".utf8)
        uploadReq.append(Data(repeating: 0x41, count: Self.zeroCreditUploadBodyBytes))

        let uploadTask = Task.detached { [uploadReq] in
            try? TestLocalSPLPeer.rawLoopbackHTTPBytes(port: binding.port, rawRequest: uploadReq, timeoutSec: 5)
        }
        async let siblingCall: Data = Task.detached {
            try TestLocalSPLPeer.rawLoopbackHTTP(
                port: binding.port,
                rawRequest: "GET /ok HTTP/1.1\r\nHost: 127.0.0.1:\(binding.port)\r\nCookie: \(cookie)\r\nConnection: close\r\n\r\n"
            )
        }.value

        let uploadResp = await uploadTask.value
        let siblingResp = try await siblingCall

        #expect(exhaustedBytes.withLock { $0 } == Self.initialStreamWindowBytes, "upload must exhaust the exact 1 MiB initial mux credit window to zero")
        #expect(!(uploadResp.map { String(decoding: $0, as: UTF8.self) } ?? "").hasPrefix("HTTP/1.1 200"))
        let siblingText = String(decoding: siblingResp, as: UTF8.self)
        #expect(siblingText.hasPrefix("HTTP/1.1 200"))
        #expect(siblingText.hasSuffix("ok"))

        // Poll pump delivers .streamLimitExceeded within 2 s.
        var sawLimitReset = false
        for _ in 0..<25 {
            if resets.withLock({ $0.contains(.streamLimitExceeded) }) {
                sawLimitReset = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(sawLimitReset, "expected ResetReason.streamLimitExceeded via poll pump on zero-credit reset")

        // R4: Follow-on GET 200 succeeds on the exact same surviving carrier (accepted_carriers == 1).
        let followOn = String(decoding: try TestLocalSPLPeer.rawLoopbackHTTP(
            port: binding.port,
            rawRequest: "GET /ok HTTP/1.1\r\nHost: 127.0.0.1:\(binding.port)\r\nCookie: \(cookie)\r\nConnection: close\r\n\r\n"
        ), as: UTF8.self)
        #expect(followOn.hasPrefix("HTTP/1.1 200"))
        #expect(followOn.hasSuffix("ok"))
        #expect(peer.acceptedCarriers == 1)

        await supervisor.disconnect()
    }

    @Test func r2ShutdownUnderZeroUploadCreditStallReturnsPromptlyWithoutHang() async throws {
        let bundle = try TestLocalSPLPeer.makeCertBundle()
        let peer = TestLocalSPLPeer(bundle: bundle) { _, _, _, _ in
            .raw(Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok".utf8))
        }
        let creditExhausted = OSAllocatedUnfairLock(initialState: false)
        // Withhold WINDOW_UPDATE and do NOT reset -> client upload parks permanently at zero credit.
        peer.setStreamDataObserver { _, total in
            if total >= Self.initialStreamWindowBytes {
                creditExhausted.withLock { $0 = true }
            }
            return nil
        }
        let peerPort = try await peer.start()
        defer { peer.stop() }

        let pairing = TestLocalSPLPeer.makeStoredPairing(bundle: bundle, directPort: Int(peerPort))
        let sessionPolicy = await SPLTunnelTransport.sessionPolicy
        let supervisor = TunnelSupervisor(
            pairing: pairing,
            clientInfo: SPLClientInfo(userAgent: "solstone-macos/test", platform: .macos),
            policy: sessionPolicy,
            refusalStore: EphemeralRefusalStore()
        )
        _ = try await supervisor.connect(endpoints: [.lan(host: "127.0.0.1", port: Int(peerPort), scope: "loopback")])
        let binding = try await supervisor.startLoopbackBridge(preferredPort: nil, onPeerStreamReset: nil)
        let cookie = LoopbackCapability.process.cookieHeaderValue

        var uploadReq = Data("POST /stall-upload HTTP/1.1\r\nHost: 127.0.0.1:\(binding.port)\r\nCookie: \(cookie)\r\nContent-Length: \(Self.zeroCreditUploadBodyBytes)\r\nConnection: close\r\n\r\n".utf8)
        uploadReq.append(Data(repeating: 0x42, count: Self.zeroCreditUploadBodyBytes))

        let stalledTask = Task.detached { [uploadReq] in
            _ = try? TestLocalSPLPeer.rawLoopbackHTTPBytes(port: binding.port, rawRequest: uploadReq, timeoutSec: 5)
        }
        for _ in 0..<80 where !creditExhausted.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(creditExhausted.withLock { $0 }, "POST upload must exhaust the 1 MiB mux credit window before testing R2 disconnect")

        let started = ContinuousClock.now
        await supervisor.disconnect()
        let elapsed = started.duration(to: .now)
        #expect(elapsed < .seconds(5), "R2: shutdown while stalled at zero upload credit must not hang (elapsed=\(elapsed))")
        stalledTask.cancel()
    }

    @Test func r3HttpSemanticsHead103To200204304DateAgeAndFailClosedStrayBody() async throws {
        let bundle = try TestLocalSPLPeer.makeCertBundle()
        let peer = TestLocalSPLPeer(bundle: bundle) { method, path, _, _ in
            if method == "HEAD" && path == "/head-200" {
                return .raw(Data("HTTP/1.1 200 OK\r\nContent-Length: 1234\r\nDate: Mon, 14 Dec 2026 00:00:00 GMT\r\nAge: 42\r\n\r\n".utf8))
            }
            switch path {
            case "/early-hints":
                let interim = Data("HTTP/1.1 103 Early Hints\r\nLink: </app.css>; rel=preload\r\n\r\n".utf8)
                let finalResp = Data("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello".utf8)
                return .raw(interim + finalResp)
            case "/no-content":
                return .raw(Data("HTTP/1.1 204 No Content\r\nDate: Mon, 14 Dec 2026 00:00:00 GMT\r\n\r\n".utf8))
            case "/not-modified":
                return .raw(Data("HTTP/1.1 304 Not Modified\r\nAge: 7\r\n\r\n".utf8))
            case "/stray-204":
                return .raw(Data("HTTP/1.1 204 No Content\r\n\r\nillegal-stray-body".utf8))
            case "/after":
                return .raw(Data("HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nalive".utf8))
            default:
                return .raw(Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n".utf8))
            }
        }
        let peerPort = try await peer.start()
        defer { peer.stop() }

        let pairing = TestLocalSPLPeer.makeStoredPairing(bundle: bundle, directPort: Int(peerPort))
        let sessionPolicy = await SPLTunnelTransport.sessionPolicy
        let supervisor = TunnelSupervisor(
            pairing: pairing,
            clientInfo: SPLClientInfo(userAgent: "solstone-macos/test", platform: .macos),
            policy: sessionPolicy,
            refusalStore: EphemeralRefusalStore()
        )
        defer { Task { await supervisor.disconnect() } }

        _ = try await supervisor.connect(endpoints: [.lan(host: "127.0.0.1", port: Int(peerPort), scope: "loopback")])
        let binding = try await supervisor.startLoopbackBridge(preferredPort: nil, onPeerStreamReset: nil)
        let cookie = LoopbackCapability.process.cookieHeaderValue

        func req(_ method: String, _ path: String) throws -> String {
            let data = try TestLocalSPLPeer.rawLoopbackHTTP(
                port: binding.port,
                rawRequest: "\(method) \(path) HTTP/1.1\r\nHost: 127.0.0.1:\(binding.port)\r\nCookie: \(cookie)\r\nConnection: close\r\n\r\n"
            )
            return String(decoding: data, as: UTF8.self)
        }

        // HEAD 200 preserves Date, Age, and Content-Length with zero body bytes.
        let head = try req("HEAD", "/head-200")
        #expect(head.hasPrefix("HTTP/1.1 200"))
        #expect(head.lowercased().contains("date: mon, 14 dec 2026 00:00:00 gmt"))
        #expect(head.lowercased().contains("age: 42"))
        #expect(head.hasSuffix("\r\n\r\n"))

        // 103 Early Hints -> 200 OK forwards final 200 + body cleanly under stream_all_responses=true!
        let hints = try req("GET", "/early-hints")
        #expect(hints.hasPrefix("HTTP/1.1 200"))
        #expect(hints.hasSuffix("hello"))

        // 204 No Content preserves Date and emits no body.
        let r204 = try req("GET", "/no-content")
        #expect(r204.hasPrefix("HTTP/1.1 204"))
        #expect(r204.lowercased().contains("date: mon, 14 dec 2026 00:00:00 gmt"))
        #expect(r204.hasSuffix("\r\n\r\n"))

        // 304 Not Modified preserves Age and emits no body.
        let r304 = try req("GET", "/not-modified")
        #expect(r304.hasPrefix("HTTP/1.1 304"))
        #expect(r304.lowercased().contains("age: 7"))
        #expect(r304.hasSuffix("\r\n\r\n"))

        // Stray body bytes on 204 fail closed (502, never leaking stray bytes).
        let stray = try req("GET", "/stray-204")
        #expect(stray.hasPrefix("HTTP/1.1 502"))
        #expect(!stray.contains("illegal-stray-body"))

        // R4: Carrier survives the malformed peer response and serves follow-on GET 200 cleanly.
        let after = try req("GET", "/after")
        #expect(after.hasPrefix("HTTP/1.1 200"))
        #expect(after.hasSuffix("alive"))
        #expect(peer.acceptedCarriers == 1)

        await supervisor.disconnect()
    }

    /// A pairing saved in the older format loads from the keychain through the store the app
    /// uses, and connects through the app's own session routing.
    @Test func anOlderStoredPairingLoadsAndConnectsThroughTheAppTransport() async throws {
        let bundle = try TestLocalSPLPeer.makeCertBundle()
        let peer = TestLocalSPLPeer(bundle: bundle) { _, _, _, _ in
            .raw(Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok".utf8))
        }
        let peerPort = try await peer.start()
        defer { peer.stop() }

        // The older bytes, written out by hand so a change to the encoder cannot hide one here.
        let stored = try JSONSerialization.data(withJSONObject: [
            "instanceID": bundle.instanceID,
            "homeLabel": "Home",
            "relayEndpoint": "https://127.0.0.1:1",
            "fingerprint": bundle.clientFingerprint,
            "clientCertPEM": bundle.clientCertPEM,
            "clientKeyPEM": bundle.clientKeyPEM,
            "caChainPEM": bundle.caCertPEM,
            "relayEnrollment": ["unavailable": [String: String]()],
            "localEndpoints": [["ip": "127.0.0.1", "port": Int(peerPort), "scope": "local"]],
            "pairedAt": "2026-01-01T00:00:00Z"
        ] as [String: Any])
        let keychain = SPLKeychainStore(policy: KeychainPolicy(
            service: "app.solstone.test.spl.\(UUID().uuidString)",
            account: "spl-pairing-bundle",
            accessGroup: nil,
            useDataProtectionKeychain: false,
            accessibility: .afterFirstUnlockThisDeviceOnly
        ))
        defer { try? keychain.delete() }
        try keychain.saveRaw(stored)
        let store = SPLPairingStore(credential: keychain)
        let loaded = try #require(try store.load())
        #expect(!loaded.isKeyed)
        #expect(loaded.instanceID == bundle.instanceID)

        let transport = await SPLTunnelTransport(keyedSlot: store.keyedSlot)
        let connection = try await transport.connect(
            pairing: loaded,
            candidates: TransportEndpoint.candidates(for: loaded)
        )
        #expect(connection.via == .lan)
        #expect(peer.acceptedCarriers == 1)

        let port = try #require(UInt16(exactly: connection.localPort))
        let cookie = LoopbackCapability.process.cookieHeaderValue
        let answer = String(decoding: try await Task.detached {
            try TestLocalSPLPeer.rawLoopbackHTTP(
                port: port,
                rawRequest: "GET /older HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nCookie: \(cookie)\r\nConnection: close\r\n\r\n"
            )
        }.value, as: UTF8.self)
        #expect(answer.hasPrefix("HTTP/1.1 200"))
        #expect(answer.hasSuffix("ok"))
        await transport.disconnect()

        #expect(try keychain.loadRaw() == stored)
    }
}
