// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Darwin
import Foundation
import ImportArchiveBridge
import os
@testable import SolstoneSPL
import Testing
@testable import solstone

@Suite("SolstoneSPL Bridge, Continuity, Auto-Refresh & Secret Hygiene", .serialized)
struct SolstoneSPLBridgeTests {
    private static func makePast80PercentV2Token(instanceID: String, now: Date = Date()) throws -> String {
        let nowSec = Int64(now.timeIntervalSince1970)
        let header = Data(#"{"alg":"EdDSA","typ":"JWT"}"#.utf8)
            .base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let claims: [String: Any] = [
            "iss": "https://127.0.0.1",
            "sub": "instance:\(instanceID)",
            "aud": "spl-relay",
            "scope": "session.dial",
            "ver": 2,
            "instance_id": instanceID,
            "iat": nowSec - 900,
            "exp": nowSec + 100, // 90% elapsed (> 80% refresh threshold)
            "jti": "jti-past80",
        ]
        let body = try JSONSerialization.data(withJSONObject: claims, options: [.sortedKeys])
            .base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return "\(header).\(body).sig"
    }

    @MainActor
    @Test func sessionCreateSerializationPinsAutoRefreshFalseNoRedialMacKeepaliveAndCandidateScoping() throws {
        let bundle = try TestLocalSPLPeer.makeCertBundle()
        let pairing = TestLocalSPLPeer.makeStoredPairing(
            bundle: bundle,
            directPort: 7657,
            relayEndpoint: "https://link.solstone.app",
            relayEnrollment: .enrolled(deviceToken: "secret-relay-token", expiresAt: nil)
        )

        // Direct-only candidates (simulating relayAwaitingHomeRenewal == true / liveRelayEligible == false):
        // relay_origin & device_token MUST be omitted (null) while mode stays "auto" with
        // max_direct_attempts=1 / max_relay_attempts=1 so a bridged session never dials relay
        // while live_relay is nil yet can still adopt a renewed relay token in place.
        let directOnly = try RustTunnelSession.buildSessionCreateRequest(
            pairing: pairing,
            candidates: [.lan(host: "127.0.0.1", port: 7657, scope: "loopback")],
            preferredEndpoint: nil,
            policy: SPLTunnelTransport.sessionPolicy,
            keepaliveInterval: SPLTunnelTransport.sessionPolicy.keepalive.interval,
            initialRefusals: nil,
            nowUnixMs: nil
        )
        let directJSON = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(directOnly)) as! [String: Any]
        #expect(directJSON["auto_refresh"] as? Bool == false)
        #expect(directJSON["no_redial_on_drop"] as? Bool == true)
        #expect(directJSON["strict_https_relay"] as? Bool == true)
        #expect(directJSON["mode"] as? String == "auto")
        #expect(directJSON["max_direct_attempts"] as? Int == 1)
        #expect(directJSON["max_relay_attempts"] as? Int == 1)
        let directCred = directJSON["credential"] as! [String: Any]
        #expect(directCred["relay_origin"] == nil)
        #expect(directCred["device_token"] == nil)

        // Relay-only candidates (e.g. DialPlanner relayOnlyNextCycle): endpoints MUST be empty
        // while mode stays "auto" / max_direct_attempts=1 so upgradeInPlace can promote to LAN.
        let relayOnly = try RustTunnelSession.buildSessionCreateRequest(
            pairing: pairing,
            candidates: [
                .relay(endpoint: URL(string: "https://link.solstone.app")!, instanceID: bundle.instanceID, deviceToken: "secret-relay-token"),
            ],
            preferredEndpoint: nil,
            policy: SPLTunnelTransport.sessionPolicy,
            keepaliveInterval: SPLTunnelTransport.sessionPolicy.keepalive.interval,
            initialRefusals: nil,
            nowUnixMs: nil
        )
        let relayOnlyJSON = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(relayOnly)) as! [String: Any]
        #expect(relayOnlyJSON["mode"] as? String == "auto")
        #expect(relayOnlyJSON["max_direct_attempts"] as? Int == 1)
        #expect(relayOnlyJSON["max_relay_attempts"] as? Int == 1)
        let relayOnlyCred = relayOnlyJSON["credential"] as! [String: Any]
        #expect((relayOnlyCred["endpoints"] as? [[String: Any]])?.isEmpty == true)
        #expect(relayOnlyCred["relay_origin"] as? String == "https://link.solstone.app")
        #expect(relayOnlyCred["device_token"] as? String == "secret-relay-token")

        let activeKA = directJSON["keepalive"] as! [String: Any]
        #expect(activeKA["interval_ms"] as? UInt64 == 2_000)
        #expect(activeKA["deadline_ms"] as? UInt64 == 2_000)
        #expect(activeKA["missed_limit"] as? UInt32 == 5)
        #expect(activeKA["run_on_relay"] as? Bool == true)

        // Resting keepalive (18 s): deadline_ms == interval_ms == 18000, run_on_relay == true, missed_limit == 5.
        let restingReq = try RustTunnelSession.buildSessionCreateRequest(
            pairing: pairing,
            candidates: [
                .lan(host: "127.0.0.1", port: 7657, scope: "loopback"),
                .relay(endpoint: URL(string: "https://link.solstone.app")!, instanceID: bundle.instanceID, deviceToken: "secret-relay-token"),
            ],
            preferredEndpoint: nil,
            policy: SPLTunnelTransport.sessionPolicy,
            keepaliveInterval: SPLTunnelTransport.restingKeepaliveInterval,
            initialRefusals: nil,
            nowUnixMs: nil
        )
        let restingJSON = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(restingReq)) as! [String: Any]
        #expect(restingJSON["mode"] as? String == "auto")
        let restingCred = restingJSON["credential"] as! [String: Any]
        #expect(restingCred["relay_origin"] as? String == "https://link.solstone.app")
        #expect(restingCred["device_token"] as? String == "secret-relay-token")
        let restingKA = restingJSON["keepalive"] as! [String: Any]
        #expect(restingKA["interval_ms"] as? UInt64 == 18_000)
        #expect(restingKA["deadline_ms"] as? UInt64 == 18_000)
        #expect(restingKA["missed_limit"] as? UInt32 == 5)
        #expect(restingKA["run_on_relay"] as? Bool == true)
    }

    @Test func autoRefreshFalseVsTrueTcpAcceptNegativeTwinAndWebpkiRootsRefusalIsolation() async throws {
        // Bind a local TCP listener that counts accepted connections and immediately closes each
        // (causing outer TLS failure before any inner handshake).
        func runProbe(autoRefresh: Bool, bundle: TestLocalSPLPeer.CertBundle, token: String) async throws -> Int {
            let listenFD = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            #expect(listenFD >= 0)
            defer { Darwin.close(listenFD) }
            var one: Int32 = 1
            _ = setsockopt(listenFD, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = 0
            addr.sin_addr.s_addr = inet_addr("127.0.0.1")
            let bindRC = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            #expect(bindRC == 0)
            #expect(Darwin.listen(listenFD, 8) == 0)
            var bound = sockaddr_in()
            var blen = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &bound) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.getsockname(listenFD, $0, &blen)
                }
            }
            let port = UInt16(bigEndian: bound.sin_port)

            let acceptCount = OSAllocatedUnfairLock(initialState: 0)
            let stopFlag = OSAllocatedUnfairLock(initialState: false)
            let acceptThread = Task.detached {
                var fds = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
                while !stopFlag.withLock({ $0 }) {
                    let ready = Darwin.poll(&fds, 1, 50)
                    if ready > 0 && (fds.revents & Int16(POLLIN)) != 0 {
                        let client = Darwin.accept(listenFD, nil, nil)
                        if client >= 0 {
                            acceptCount.withLock { $0 += 1 }
                            Darwin.close(client)
                        }
                    }
                }
            }

            let caCert = try CertChain.certificates(fromPEM: bundle.caCertPEM)[0]
            let caFP = Array(CertChain.decodeHex(CertChain.sha256Fingerprint(of: caCert))!)
            let req: [String: Any] = [
                "credential": [
                    "client_key_pem": bundle.clientKeyPEM,
                    "client_cert_pem": bundle.clientCertPEM,
                    "ca_chain_pem": [bundle.caCertPEM],
                    "ca_fp_prefix": caFP,
                    "instance_id": bundle.instanceID,
                    "home_label": "test",
                    "endpoints": [],
                    "relay_origin": "https://127.0.0.1:\(port)",
                    "device_token": token,
                ],
                "mode": "relay_only",
                "max_direct_attempts": 0,
                "max_relay_attempts": 1,
                "auto_refresh": autoRefresh,
                "strict_https_relay": true,
                "no_redial_on_drop": true,
            ]
            let reqData = try JSONSerialization.data(withJSONObject: req)
            let createRaw = reqData.withUnsafeBytes { raw in
                spl_session_create(raw.baseAddress?.assumingMemoryBound(to: UInt8.self), raw.count)
            }
            struct Created: Decodable { let session_id: UInt64 }
            let created = try SPLFFI.decodeAndFree(createRaw, as: Created.self)
            defer { spl_bytes_free(spl_session_destroy(created.session_id)) }

            let connectRaw = spl_session_connect(created.session_id, nil, 0)
            spl_bytes_free(connectRaw)

            stopFlag.withLock { $0 = true }
            await acceptThread.value
            return acceptCount.withLock { $0 }
        }

        let bundle = try TestLocalSPLPeer.makeCertBundle()
        let past80Token = try Self.makePast80PercentV2Token(instanceID: bundle.instanceID)

        let acceptsNoAutoRefresh = try await runProbe(autoRefresh: false, bundle: bundle, token: past80Token)
        let acceptsWithAutoRefresh = try await runProbe(autoRefresh: true, bundle: bundle, token: past80Token)
        #expect(acceptsNoAutoRefresh == 1, "auto_refresh:false must dial WSS only (1 TCP accept), got \(acceptsNoAutoRefresh)")
        #expect(acceptsWithAutoRefresh == 2, "auto_refresh:true must dial /token/refresh + WSS (2 TCP accepts), got \(acceptsWithAutoRefresh)")

        // Outer TLS webpki-roots negative isolation: self-signed local TLS peer fails outer TLS,
        // runs zero inner handshakes, and leaves refusal store untouched (0 refusals, stop == nil).
        let selfSignedPeer = TestLocalSPLPeer(bundle: bundle) { _, _, _, _ in
            .raw(Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok".utf8))
        }
        let tlsPort = try await selfSignedPeer.start(rejectClientCertWithAlert: false)
        defer { selfSignedPeer.stop() }

        let refusalStore = EphemeralRefusalStore()
        let ledger = HandshakeRefusalLedger(credential: bundle.clientFingerprint, store: refusalStore)
        let relayURL = URL(string: "https://127.0.0.1:\(tlsPort)")!
        let pairing = TestLocalSPLPeer.makeStoredPairing(
            bundle: bundle,
            directPort: 0,
            relayEndpoint: relayURL.absoluteString,
            relayEnrollment: .enrolled(deviceToken: past80Token, expiresAt: nil)
        )
        let sessionPolicy = await SPLTunnelTransport.sessionPolicy
        let session = RustTunnelSession(
            pairing: pairing,
            policy: sessionPolicy,
            refusalLedger: ledger,
            unknownJournalObserver: { _ in }
        )
        do {
            _ = try await session.connect(endpoints: [
                .relay(endpoint: relayURL, instanceID: bundle.instanceID, deviceToken: past80Token),
            ])
            Issue.record("expected outer webpki-roots verification to reject self-signed relay cert")
        } catch {
            // Expected failure
        }
        await session.disconnect()
        #expect(selfSignedPeer.acceptedCarriers == 1, "outer webpki-roots check must dial self-signed peer once and reject it")
        let record = try refusalStore.loadRefusalRecord(credential: bundle.clientFingerprint)
        #expect((record?.refusals ?? 0) == 0)
        #expect(record?.stop == nil)
    }

    @Test func singleSessionContinuityStopBridgeHeadersRefusalsAndPreferredPortFallback() async throws {
        let bundle = try TestLocalSPLPeer.makeCertBundle()
        let seenProtoHeaders = OSAllocatedUnfairLock(initialState: [String]())

        let peer = TestLocalSPLPeer(bundle: bundle) { method, path, headers, _ in
            if let proto = headers.first(where: { $0.0.lowercased() == "x-solstone-protocol-version" })?.1 {
                seenProtoHeaders.withLock { $0.append(proto) }
            }
            if method == "GET" && path == "/ping" {
                return .raw(Data("HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\npong".utf8))
            }
            return .raw(Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n".utf8))
        }
        let peerPort = try await peer.start()
        defer { peer.stop() }

        let pairing = TestLocalSPLPeer.makeStoredPairing(bundle: bundle, directPort: Int(peerPort))
        let refusalStore = EphemeralRefusalStore()
        let sessionPolicy = await SPLTunnelTransport.sessionPolicy
        let supervisor = TunnelSupervisor(
            pairing: pairing,
            clientInfo: SPLClientInfo(userAgent: "solstone-macos/test", platform: .macos),
            policy: sessionPolicy,
            refusalStore: refusalStore
        )
        let candidates = [TransportEndpoint.lan(host: "127.0.0.1", port: Int(peerPort), scope: "loopback")]

        // 1. connect() -> startLoopbackBridge() reuses connected carrier (accepted_carriers == 1).
        let via = try await supervisor.connect(endpoints: candidates)
        #expect(via == .lanDirect(host: "127.0.0.1", port: Int(peerPort)))
        let binding = try await supervisor.startLoopbackBridge(preferredPort: nil, onPeerStreamReset: nil)
        #expect(binding.port != 0)
        #expect(binding.fallback == nil)
        #expect(peer.acceptedCarriers == 1)

        // 2. X-Solstone-Protocol-Version: 3 forwarded intact on admitted request.
        let cookie = LoopbackCapability.process.cookieHeaderValue
        let okResp = try TestLocalSPLPeer.rawLoopbackHTTP(
            port: binding.port,
            rawRequest: "GET /ping HTTP/1.1\r\nHost: 127.0.0.1:\(binding.port)\r\nCookie: \(cookie)\r\nX-Solstone-Protocol-Version: 3\r\nConnection: close\r\n\r\n"
        )
        let okText = String(decoding: okResp, as: UTF8.self)
        #expect(okText.hasPrefix("HTTP/1.1 200"))
        #expect(okText.hasSuffix("pong"))
        #expect(seenProtoHeaders.withLock { $0.contains("3") })

        // 3. Loopback refusals: bad_host, bad_capability, /_bridge/bootstrap, oversize, and
        //    refused POST upload with body -> 403 + exact X-SPL-Loopback-Refused: <reason>
        let badHost = String(decoding: try TestLocalSPLPeer.rawLoopbackHTTP(
            port: binding.port,
            rawRequest: "GET /ping HTTP/1.1\r\nHost: evil.example\r\nCookie: \(cookie)\r\nConnection: close\r\n\r\n"
        ), as: UTF8.self)
        #expect(badHost.hasPrefix("HTTP/1.1 403"))
        #expect(badHost.lowercased().contains("x-spl-loopback-refused: bad_host"))

        let badCap = String(decoding: try TestLocalSPLPeer.rawLoopbackHTTP(
            port: binding.port,
            rawRequest: "GET /ping HTTP/1.1\r\nHost: 127.0.0.1:\(binding.port)\r\nConnection: close\r\n\r\n"
        ), as: UTF8.self)
        #expect(badCap.hasPrefix("HTTP/1.1 403"))
        #expect(badCap.lowercased().contains("x-spl-loopback-refused: bad_capability"))

        let bootstrap = String(decoding: try TestLocalSPLPeer.rawLoopbackHTTP(
            port: binding.port,
            rawRequest: "GET /_bridge/bootstrap HTTP/1.1\r\nHost: 127.0.0.1:\(binding.port)\r\nConnection: close\r\n\r\n"
        ), as: UTF8.self)
        #expect(bootstrap.hasPrefix("HTTP/1.1 403"))
        #expect(bootstrap.lowercased().contains("x-spl-loopback-refused: bad_capability"))

        let oversizeHeader = String(repeating: "x", count: 70 * 1024)
        let oversize = String(decoding: try TestLocalSPLPeer.rawLoopbackHTTP(
            port: binding.port,
            rawRequest: "GET /ping HTTP/1.1\r\nHost: 127.0.0.1:\(binding.port)\r\nCookie: \(cookie)\r\nX-Pad: \(oversizeHeader)\r\nConnection: close\r\n\r\n"
        ), as: UTF8.self)
        #expect(oversize.hasPrefix("HTTP/1.1 403"))
        #expect(oversize.lowercased().contains("x-spl-loopback-refused: oversize"))

        // Refused POST upload carrying a 64 KiB body must still let the client read HTTP 403
        // + X-SPL-Loopback-Refused: bad_capability cleanly without an abrupt RST.
        var refusedPost = Data("POST /upload HTTP/1.1\r\nHost: 127.0.0.1:\(binding.port)\r\nContent-Length: 65536\r\nConnection: close\r\n\r\n".utf8)
        refusedPost.append(Data(repeating: 0x55, count: 65_536))
        let refusedPostResp = String(decoding: try TestLocalSPLPeer.rawLoopbackHTTPBytes(
            port: binding.port,
            rawRequest: refusedPost,
            timeoutSec: 2
        ), as: UTF8.self)
        #expect(refusedPostResp.hasPrefix("HTTP/1.1 403"))
        #expect(refusedPostResp.lowercased().contains("x-spl-loopback-refused: bad_capability"))

        // 4. Carrier-preserving stopLoopbackBridge() closes TCP synchronously without replacing MuxCarrier,
        // and re-binding against an actively held port falls back with `.preferredPortInUse`
        // while keeping accepted_carriers == 1!
        await supervisor.stopLoopbackBridge()
        let squatter = try await TestLoopbackPortReservation.bind(preferredPort: nil)
        let occupiedPort = squatter.binding.port
        #expect(occupiedPort != 0)
        let rebindWithFallback = try await supervisor.startLoopbackBridge(preferredPort: occupiedPort, onPeerStreamReset: nil)
        Darwin.close(squatter.fd)
        #expect(rebindWithFallback.port != occupiedPort)
        #expect(rebindWithFallback.fallback == .preferredPortInUse)
        #expect(peer.acceptedCarriers == 1, "stopLoopbackBridge must preserve MuxCarrier (accepted_carriers == 1)")

        let afterRebind = String(decoding: try TestLocalSPLPeer.rawLoopbackHTTP(
            port: rebindWithFallback.port,
            rawRequest: "GET /ping HTTP/1.1\r\nHost: 127.0.0.1:\(rebindWithFallback.port)\r\nCookie: \(cookie)\r\nConnection: close\r\n\r\n"
        ), as: UTF8.self)
        #expect(afterRebind.hasPrefix("HTTP/1.1 200"))

        // 5. Carrier drop while bridged: bridge stays bound on rebindWithFallback.port,
        // supervisor reconnects in place restoring 200 OK on the EXACT same local port!
        peer.dropAllCarriers()
        try await Task.sleep(for: .milliseconds(300))
        // Supervisor's 100ms poll pump detects drop and redrives in-place; wait up to 5s for 200 on same port.
        var recovered = false
        for _ in 0..<40 {
            if let resp = try? TestLocalSPLPeer.rawLoopbackHTTP(
                port: rebindWithFallback.port,
                rawRequest: "GET /ping HTTP/1.1\r\nHost: 127.0.0.1:\(rebindWithFallback.port)\r\nCookie: \(cookie)\r\nConnection: close\r\n\r\n"
            ), String(decoding: resp, as: UTF8.self).hasPrefix("HTTP/1.1 200") {
                recovered = true
                break
            }
            try await Task.sleep(for: .milliseconds(150))
        }
        #expect(recovered, "bridged session must recover 200 OK on the exact same local port after carrier drop")
        #expect(peer.acceptedCarriers >= 2)

        await supervisor.disconnect()
    }

    @Test func disconnectDrainsPollEventsPreservingUnknownJournalSighting() async throws {
        // First fail connect() against a closed port so `sid` is created with NO background
        // event pump running (`eventPumpTask == nil`), then inject a stranger dial against peerB
        // directly at FFI so NOTHING drains it until `disconnect()` runs.
        let bundleA = try TestLocalSPLPeer.makeCertBundle()
        let bundleB = try TestLocalSPLPeer.makeCertBundle()
        #expect(bundleA.instanceID != bundleB.instanceID)

        let closed = try await TestLoopbackPortReservation.bind(preferredPort: nil)
        let closedPort = closed.binding.port
        Darwin.close(closed.fd)

        let peerB = TestLocalSPLPeer(bundle: bundleB) { _, _, _, _ in
            .raw(Data("HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n".utf8))
        }
        let portB = try await peerB.start()
        defer { peerB.stop() }

        let sightings = OSAllocatedUnfairLock(initialState: [UnknownJournalSighting]())
        let pairingA = TestLocalSPLPeer.makeStoredPairing(bundle: bundleA, directPort: Int(closedPort))
        let sessionPolicy = await SPLTunnelTransport.sessionPolicy
        let session = RustTunnelSession(
            pairing: pairingA,
            policy: sessionPolicy,
            refusalLedger: HandshakeRefusalLedger(credential: bundleA.clientFingerprint, store: EphemeralRefusalStore()),
            unknownJournalObserver: { sighting in
                sightings.withLock { $0.append(sighting) }
            }
        )
        _ = try? await session.connect(endpoints: [.lan(host: "127.0.0.1", port: Int(closedPort), scope: "loopback")])
        let sid = try #require(await session.activeSessionIDForTesting)
        #expect(sightings.withLock { $0.isEmpty })

        // Point live Rust session at stranger peerB and dial directly at FFI (no event pump running).
        let updateJSON = Data(#"{"endpoints":[{"host":"127.0.0.1","port":\#(portB)}]}"#.utf8)
        updateJSON.withUnsafeBytes { raw in
            spl_bytes_free(spl_session_update_endpoints(sid, raw.baseAddress?.assumingMemoryBound(to: UInt8.self), raw.count))
        }
        spl_bytes_free(spl_session_connect(sid, nil, 0))
        // Still undrained BEFORE disconnect() — proves `disconnect()` itself performs the drain!
        #expect(sightings.withLock { $0.isEmpty })
        await session.disconnect()

        let collected = sightings.withLock { $0 }
        #expect(collected.contains { $0.claimedJournalID == bundleB.instanceID }, "disconnect() itself must drain queued/status UnknownJournalSighting before session_destroy")
    }

    @Test func unknownJournalSightingDeliveredWhenFallbackRelayAlsoFails() async throws {
        // Direct candidate hits stranger peerB and fallback relay dials a guaranteed closed port.
        // `spl-rust` treats UnknownJournal as lan_unreachable, falls back to relay, fails with
        // unreachable, and keeps the sighting in `spl_session_status.unknown_journals`.
        let bundleA = try TestLocalSPLPeer.makeCertBundle()
        let bundleB = try TestLocalSPLPeer.makeCertBundle()
        #expect(bundleA.instanceID != bundleB.instanceID)

        let peerB = TestLocalSPLPeer(bundle: bundleB) { _, _, _, _ in
            .raw(Data("HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n".utf8))
        }
        let portB = try await peerB.start()
        defer { peerB.stop() }

        let closed = try await TestLoopbackPortReservation.bind(preferredPort: nil)
        let closedPort = closed.binding.port
        Darwin.close(closed.fd)

        let token = try Self.makePast80PercentV2Token(instanceID: bundleA.instanceID)
        let sightings = OSAllocatedUnfairLock(initialState: [UnknownJournalSighting]())
        let sessionPolicy = await SPLTunnelTransport.sessionPolicy
        let session = RustTunnelSession(
            pairing: TestLocalSPLPeer.makeStoredPairing(
                bundle: bundleA,
                directPort: Int(portB),
                relayEndpoint: "https://127.0.0.1:\(closedPort)",
                relayEnrollment: .enrolled(deviceToken: token, expiresAt: nil)
            ),
            policy: sessionPolicy,
            refusalLedger: HandshakeRefusalLedger(credential: bundleA.clientFingerprint, store: EphemeralRefusalStore()),
            unknownJournalObserver: { sighting in
                sightings.withLock { $0.append(sighting) }
            }
        )
        do {
            _ = try await session.connect(endpoints: [
                .lan(host: "127.0.0.1", port: Int(portB), scope: "lan"),
                .relay(endpoint: URL(string: "https://127.0.0.1:\(closedPort)")!, instanceID: bundleA.instanceID, deviceToken: token),
            ])
            Issue.record("expected connect to fail when direct hits stranger and fallback relay is closed")
        } catch {
            // Expected failure
        }
        #expect(
            sightings.withLock { $0.contains { $0.claimedJournalID == bundleB.instanceID } },
            "UnknownJournalSighting must be drained from status even when fallback relay fails"
        )
        await session.disconnect()
    }

    @Test func pairDirectAndPairViaRelayPreCancelledTaskNeverDials() async throws {
        // Bind a counting TCP listener; pre-cancelled pairDirect and pairViaRelay tasks MUST
        // throw CancellationError with 0 TCP accepts.
        let listenFD = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        #expect(listenFD >= 0)
        defer { Darwin.close(listenFD) }
        var one: Int32 = 1
        _ = setsockopt(listenFD, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bindRC = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        #expect(bindRC == 0)
        #expect(Darwin.listen(listenFD, 8) == 0)
        var bound = sockaddr_in()
        var blen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(listenFD, $0, &blen)
            }
        }
        let port = UInt16(bigEndian: bound.sin_port)
        let accepts = OSAllocatedUnfairLock(initialState: 0)
        let stop = OSAllocatedUnfairLock(initialState: false)
        let acceptTask = Task.detached {
            var fds = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
            while !stop.withLock({ $0 }) {
                if Darwin.poll(&fds, 1, 25) > 0 && (fds.revents & Int16(POLLIN)) != 0 {
                    let c = Darwin.accept(listenFD, nil, nil)
                    if c >= 0 {
                        accepts.withLock { $0 += 1 }
                        Darwin.close(c)
                    }
                }
            }
        }
        defer {
            stop.withLock { $0 = true }
            acceptTask.cancel()
        }

        let client = PairClient(
            clientInfo: SPLClientInfo(userAgent: "solstone-macos/test", platform: .macos)
        )
        let relayEndpointURL = URL(string: "https://127.0.0.1:\(port)")!
        func crockfordEncode(_ bytes: [UInt8]) -> String {
            let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
            var out = ""
            var acc: UInt32 = 0
            var bits = 0
            for b in bytes {
                acc = (acc << 8) | UInt32(b)
                bits += 8
                while bits >= 5 {
                    bits -= 5
                    out.append(alphabet[Int((acc >> bits) & 0x1f)])
                }
            }
            if bits > 0 {
                out.append(alphabet[Int((acc << (5 - bits)) & 0x1f)])
            }
            return out
        }
        var v04: [UInt8] = [0x04, 0x01, 127, 0, 0, 1, UInt8(port >> 8), UInt8(port & 0xff)]
        v04.append(contentsOf: [UInt8](repeating: 0x11, count: 16))
        v04.append(contentsOf: [UInt8](repeating: 0x22, count: 16))
        let directURL = try PairURL(string: "https://go.solstone.app/p#\(crockfordEncode(v04))")

        var v06: [UInt8] = [0x06]
        v06.append(contentsOf: [UInt8](repeating: 0x55, count: 8))
        v06.append(0x01)
        v06.append(contentsOf: [UInt8](repeating: 0x66, count: 16))
        let originBytes = Array(relayEndpointURL.absoluteString.utf8)
        v06.append(UInt8(originBytes.count))
        v06.append(contentsOf: originBytes)
        let relayURL = try PairURL(string: "https://go.solstone.app/p#\(crockfordEncode(v06))")

        let directTask = Task<Void, Error> {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try await client.pair(pairURL: directURL, deviceLabel: "test-mac", relayEndpoint: relayEndpointURL)
        }
        do {
            try await directTask.value
            Issue.record("expected pre-cancelled pairDirect to throw CancellationError")
        } catch is CancellationError {
            // Expected
        }

        let relayTask = Task<Void, Error> {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try await client.pair(pairURL: relayURL, deviceLabel: "test-mac", relayEndpoint: relayEndpointURL)
        }
        do {
            try await relayTask.value
            Issue.record("expected pre-cancelled pairViaRelay to throw CancellationError")
        } catch is CancellationError {
            // Expected
        }

        try await Task.sleep(for: .milliseconds(100))
        #expect(accepts.withLock { $0 } == 0, "pre-cancelled pairing tasks must never dial the network")
        stop.withLock { $0 = true }
        await acceptTask.value
    }

    @Test func deriveMarkParityWipedBytesEmptySplBytesSafetyAndSecretCanaryNonLeakage() async throws {
        // 1. deriveMark parity (sync and async match)
        let jid = "01234567-89ab-cdef-0123-456789abcdef"
        let syncMark = try markFromJournalID(jid)
        let asyncMark = try await deriveMark(fromJournalID: jid)
        #expect(syncMark == asyncMark)
        #expect(syncMark.words.count == 2)
        #expect(!syncMark.icon1.name.isEmpty && !syncMark.icon2.name.isEmpty)
        #expect(throws: MarkError.invalidJournalID) {
            _ = try markFromJournalID("not-a-uuid")
        }

        // 2. Uniform RAII WipedBytes + in-place Data zeroing
        let canary = "CANARY_SECRET_PRIVATE_KEY_9f8e7d6c5b4a"
        var rawData = Data(canary.utf8)
        let wiped = WipedBytes(copying: rawData)
        #expect(wiped.snapshotBytesForTesting() == Array(canary.utf8))
        wiped.wipe()
        #expect(wiped.snapshotBytesForTesting().allSatisfy { $0 == 0 })

        wipeDataInPlace(&rawData)
        #expect(rawData.allSatisfy { $0 == 0 })

        // 3. Guarded empty SplBytes { ptr: nil, len: 0 } never dereferences NULL
        #expect(throws: FFIAbiError.self) {
            _ = try SPLFFI.decodeAndFree(SplBytes(ptr: nil, len: 0), as: [String: String].self)
        }
        spl_bytes_free(SplBytes(ptr: nil, len: 0))

        // 4. Secret non-leakage with negative-control canary
        let canaryToken = "CANARY_DEVICE_TOKEN_a1b2c3d4e5f6"
        let canaryKey = "CANARY_CLIENT_KEY_PEM_77889900"
        let pairing = StoredPairing(
            instanceID: "inst-canary",
            homeLabel: "oak",
            relayEndpoint: "https://link.solstone.app",
            fingerprint: "sha256:00",
            clientCertPEM: "CERT",
            clientKeyPEM: canaryKey,
            caChainPEM: "CA",
            relayEnrollment: .enrolled(deviceToken: canaryToken, expiresAt: nil),
            localEndpoints: [],
            pairedAt: Date(timeIntervalSince1970: 0)
        )
        let ready = ReadyRelayAccess(
            relayOrigin: URL(string: "https://link.solstone.app")!,
            instanceID: "inst-canary",
            deviceToken: canaryToken,
            expiresAt: "2027-01-01T00:00:00Z"
        )
        let cap = LoopbackCapability.process

        let surfaces = [
            String(describing: pairing),
            String(reflecting: pairing),
            String(describing: pairing.relayEnrollment),
            String(describing: ready),
            String(reflecting: ready),
            String(describing: cap),
            String(reflecting: cap),
        ]
        func containsCanary(_ texts: [String], canaries: [String]) -> Bool {
            texts.contains { text in canaries.contains { text.contains($0) } }
        }
        // Negative-control self-check: scanner MUST detect an injected canary.
        #expect(containsCanary(["leaked \(canaryToken)"], canaries: [canaryToken, canaryKey]) == true)
        // Actual redacted surfaces MUST contain zero canaries.
        #expect(containsCanary(surfaces, canaries: [canaryToken, canaryKey, cap.token]) == false)

        // Verify FFI error strings on malformed secret-bearing inputs never echo secret canaries.
        do {
            _ = try CertChain.verifyKeyBinding(certPEM: "not-a-cert", keyPEM: canaryKey)
            Issue.record("expected verifyKeyBinding failure")
        } catch {
            #expect(!String(describing: error).contains(canaryKey))
        }
        #expect(DeviceTokenClaims.parse("bad.\(canaryToken).sig") == nil)
    }

    @Test func bridgedDropEmitsRetrying502AndZeroRustRedialsBeforeReconnectRestores200OnSamePort() async throws {
        let bundle = try TestLocalSPLPeer.makeCertBundle()
        let peer = TestLocalSPLPeer(bundle: bundle) { _, path, _, _ in
            if path == "/ping" {
                return .raw(Data("HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\npong".utf8))
            }
            return .raw(Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n".utf8))
        }
        let peerPort = try await peer.start()
        defer { peer.stop() }

        let sleeperGate = AsyncGate()
        let pairing = TestLocalSPLPeer.makeStoredPairing(bundle: bundle, directPort: Int(peerPort))
        let sessionPolicy = await SPLTunnelTransport.sessionPolicy
        let supervisor = TunnelSupervisor(
            pairing: pairing,
            clientInfo: SPLClientInfo(userAgent: "solstone-macos/test", platform: .macos),
            policy: sessionPolicy,
            sleeper: { delay in
                // Stability timer uses exact 60 s; only gate reconnect backoff delays.
                if delay >= .seconds(55) {
                    try await Task.sleep(for: delay)
                    return
                }
                await sleeperGate.enterAndWait()
            },
            refusalLedger: HandshakeRefusalLedger(credential: bundle.clientFingerprint, store: EphemeralRefusalStore())
        )
        defer { Task { await supervisor.disconnect() } }

        let seenRetrying = OSAllocatedUnfairLock(initialState: false)
        let attemptTask = Task {
            for await state in await supervisor.attemptStateUpdates() {
                if case .unavailable(.retrying) = state {
                    seenRetrying.withLock { $0 = true }
                }
            }
        }
        defer { attemptTask.cancel() }

        let candidates = [TransportEndpoint.lan(host: "127.0.0.1", port: Int(peerPort), scope: "loopback")]
        _ = try await supervisor.connect(endpoints: candidates)
        let binding = try await supervisor.startLoopbackBridge(preferredPort: nil, onPeerStreamReset: nil)
        let cookie = LoopbackCapability.process.cookieHeaderValue

        let initial = String(decoding: try TestLocalSPLPeer.rawLoopbackHTTP(
            port: binding.port,
            rawRequest: "GET /ping HTTP/1.1\r\nHost: 127.0.0.1:\(binding.port)\r\nCookie: \(cookie)\r\nConnection: close\r\n\r\n"
        ), as: UTF8.self)
        #expect(initial.hasPrefix("HTTP/1.1 200"))
        #expect(peer.acceptedCarriers == 1)

        // Drop carrier while bridged; supervisor enters sleeperGate BEFORE calling reconnectInPlace.
        peer.dropAllCarriers()
        try await sleeperGate.waitUntilEntered(timeout: .seconds(5))

        // Wait briefly for attemptStateUpdates task to observe `.unavailable(.retrying)`.
        for _ in 0..<25 where !seenRetrying.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(seenRetrying.withLock { $0 }, "100 ms poll pump must surface .unavailable(.retrying) on bridged drop")

        // Bridge stays bound on the exact same port returning 502 with ZERO Rust-initiated re-dials.
        let whileDown = String(decoding: try TestLocalSPLPeer.rawLoopbackHTTP(
            port: binding.port,
            rawRequest: "GET /ping HTTP/1.1\r\nHost: 127.0.0.1:\(binding.port)\r\nCookie: \(cookie)\r\nConnection: close\r\n\r\n"
        ), as: UTF8.self)
        #expect(whileDown.hasPrefix("HTTP/1.1 502"), "expected 502 on poisoned bridged carrier, got: \(whileDown.prefix(80))")
        #expect(peer.acceptedCarriers == 1, "no_redial_on_drop must perform 0 Rust re-dials before reconnectInPlace")

        // Release supervisor backoff gate -> reconnectInPlace restores 200 OK on the EXACT same port.
        await sleeperGate.release()
        var restored = false
        for _ in 0..<40 {
            if let resp = try? TestLocalSPLPeer.rawLoopbackHTTP(
                port: binding.port,
                rawRequest: "GET /ping HTTP/1.1\r\nHost: 127.0.0.1:\(binding.port)\r\nCookie: \(cookie)\r\nConnection: close\r\n\r\n"
            ), String(decoding: resp, as: UTF8.self).hasPrefix("HTTP/1.1 200") {
                restored = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(restored, "expected 200 OK restored on exact same local port after reconnectInPlace")
        #expect(peer.acceptedCarriers == 2)
        await supervisor.disconnect()
    }

    @Test func unknownJournalSightingDeliveredWhenFallbackEndpointConnects() async throws {
        let bundleA = try TestLocalSPLPeer.makeCertBundle()
        let bundleB = try TestLocalSPLPeer.makeCertBundle()
        #expect(bundleA.instanceID != bundleB.instanceID)

        let peerB = TestLocalSPLPeer(bundle: bundleB) { _, _, _, _ in
            .raw(Data("HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n".utf8))
        }
        let portB = try await peerB.start()
        defer { peerB.stop() }

        let peerA = TestLocalSPLPeer(bundle: bundleA) { _, _, _, _ in
            .raw(Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok".utf8))
        }
        let portA = try await peerA.start()
        defer { peerA.stop() }

        let sightings = OSAllocatedUnfairLock(initialState: [UnknownJournalSighting]())
        let pairingA = TestLocalSPLPeer.makeStoredPairing(bundle: bundleA, directPort: Int(portB))
        let sessionPolicy = await SPLTunnelTransport.sessionPolicy
        let session = RustTunnelSession(
            pairing: pairingA,
            policy: sessionPolicy,
            refusalLedger: HandshakeRefusalLedger(credential: bundleA.clientFingerprint, store: EphemeralRefusalStore()),
            unknownJournalObserver: { sighting in
                sightings.withLock { $0.append(sighting) }
            }
        )
        defer { Task { await session.disconnect() } }

        // First candidate hits stranger peerB; second candidate succeeds on paired peerA.
        // UnknownJournalSighting for peerB MUST still be delivered!
        let via = try await session.connect(endpoints: [
            .lan(host: "127.0.0.1", port: Int(portB), scope: "lan"),
            .lan(host: "127.0.0.1", port: Int(portA), scope: "lan"),
        ])
        #expect(via == .lanDirect(host: "127.0.0.1", port: Int(portA)))
        let collected = sightings.withLock { $0 }
        #expect(collected.contains { $0.claimedJournalID == bundleB.instanceID }, "expected UnknownJournalSighting even when fallback endpoint connects")
        await session.disconnect()
    }

    @Test func relayOnlySessionCanUpgradeDirectDirectOnlyReconnectClearsRelayAndClosedRelayMapsIoToUnreachable() async throws {
        let bundle = try TestLocalSPLPeer.makeCertBundle()
        let peer = TestLocalSPLPeer(bundle: bundle) { _, _, _, _ in
            .raw(Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok".utf8))
        }
        let peerPort = try await peer.start()
        defer { peer.stop() }

        // Bind a counting TCP listener to act as a relay address (and find one guaranteed closed port).
        let closedReservation = try await TestLoopbackPortReservation.bind(preferredPort: nil)
        let closedPort = closedReservation.binding.port
        Darwin.close(closedReservation.fd)

        let relayListenFD = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        #expect(relayListenFD >= 0)
        defer { Darwin.close(relayListenFD) }
        var one: Int32 = 1
        _ = setsockopt(relayListenFD, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bindRC = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(relayListenFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        #expect(bindRC == 0)
        #expect(Darwin.listen(relayListenFD, 8) == 0)
        var bound = sockaddr_in()
        var blen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(relayListenFD, $0, &blen)
            }
        }
        let relayPort = UInt16(bigEndian: bound.sin_port)
        let relayAccepts = OSAllocatedUnfairLock(initialState: 0)
        let stopRelay = OSAllocatedUnfairLock(initialState: false)
        let relayTask = Task.detached {
            var fds = pollfd(fd: relayListenFD, events: Int16(POLLIN), revents: 0)
            while !stopRelay.withLock({ $0 }) {
                if Darwin.poll(&fds, 1, 50) > 0 && (fds.revents & Int16(POLLIN)) != 0 {
                    let c = Darwin.accept(relayListenFD, nil, nil)
                    if c >= 0 {
                        relayAccepts.withLock { $0 += 1 }
                        Darwin.close(c)
                    }
                }
            }
        }
        defer {
            stopRelay.withLock { $0 = true }
            relayTask.cancel()
        }

        let token = try Self.makePast80PercentV2Token(instanceID: bundle.instanceID)
        let sessionPolicy = await SPLTunnelTransport.sessionPolicy

        // 1. Session created relay-only (endpoints: []) against closed TCP listener:
        //    v0.21.0 maps closed relay TCP (code="io", failure="unreachable") -> .unreachable with 0 refusals,
        //    AND session still allows direct LAN promotion via reconnectInPlace!
        let closedRefusalStore = EphemeralRefusalStore()
        let relayOnlySession = RustTunnelSession(
            pairing: TestLocalSPLPeer.makeStoredPairing(
                bundle: bundle,
                directPort: Int(peerPort),
                relayEndpoint: "https://127.0.0.1:\(closedPort)",
                relayEnrollment: .enrolled(deviceToken: token, expiresAt: nil)
            ),
            policy: sessionPolicy,
            refusalLedger: HandshakeRefusalLedger(credential: bundle.clientFingerprint, store: closedRefusalStore),
            unknownJournalObserver: { _ in }
        )
        do {
            _ = try await relayOnlySession.connect(endpoints: [
                .relay(endpoint: URL(string: "https://127.0.0.1:\(closedPort)")!, instanceID: bundle.instanceID, deviceToken: token),
            ])
            Issue.record("expected closed relay TCP port to fail")
        } catch let err as SessionError {
            #expect(err == .unreachable)
        }
        #expect((try closedRefusalStore.loadRefusalRecord(credential: bundle.clientFingerprint)?.refusals ?? 0) == 0)

        let promoted = try await relayOnlySession.reconnectInPlace(
            endpoints: [.lan(host: "127.0.0.1", port: Int(peerPort), scope: "loopback")],
            preferredEndpoint: nil
        )
        #expect(promoted.via == .lanDirect(host: "127.0.0.1", port: Int(peerPort)))
        #expect(promoted.endpoint == .lan(host: "127.0.0.1", port: Int(peerPort), scope: "loopback"))
        await relayOnlySession.disconnect()

        // 2. Session created with [direct, relay] then reconnected direct-only (no relay):
        //    unconditional spl_session_update_relay(nil, nil) clears live_relay so Rust makes 0 relay dials!
        let dualSession = RustTunnelSession(
            pairing: TestLocalSPLPeer.makeStoredPairing(
                bundle: bundle,
                directPort: Int(peerPort),
                relayEndpoint: "https://127.0.0.1:\(relayPort)",
                relayEnrollment: .enrolled(deviceToken: token, expiresAt: nil)
            ),
            policy: sessionPolicy,
            refusalLedger: HandshakeRefusalLedger(credential: bundle.clientFingerprint, store: EphemeralRefusalStore()),
            unknownJournalObserver: { _ in }
        )
        _ = try await dualSession.connect(endpoints: [
            .lan(host: "127.0.0.1", port: Int(peerPort), scope: "loopback"),
            .relay(endpoint: URL(string: "https://127.0.0.1:\(relayPort)")!, instanceID: bundle.instanceID, deviceToken: token),
        ])
        do {
            _ = try await dualSession.reconnectInPlace(
                endpoints: [.lan(host: "127.0.0.1", port: Int(closedPort), scope: "loopback")],
                preferredEndpoint: nil
            )
            Issue.record("expected direct-only reconnect to closed port to fail without dialing cleared relay")
        } catch let err as SessionError {
            #expect(err == .unreachable)
        }
        #expect(relayAccepts.withLock { $0 } == 0, "direct-only reconnectInPlace must clear live_relay (0 relay accepts)")
        await dualSession.disconnect()
        stopRelay.withLock { $0 = true }
        await relayTask.value
    }

    @Test func seventhSpacedRefusalImmediatelyStopsConnectAndRequestUpgradeWithShutdown() async throws {
        let bundle = try TestLocalSPLPeer.makeCertBundle()
        let rejectPeer = TestLocalSPLPeer(bundle: bundle) { _, _, _, _ in
            .raw(Data("HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n".utf8))
        }
        let rejectPort = try await rejectPeer.start(rejectClientCertWithAlert: true)
        defer { rejectPeer.stop() }

        let sessionPolicy = await SPLTunnelTransport.sessionPolicy

        // Part 1: Seeded Keychain store with 6 prior spaced refusals hitting a 7th refusal on connect():
        // MUST immediately latch .refusalsExhausted with zero 8th dial (acceptedCarriers == 1).
        let connectStore = EphemeralRefusalStore()
        try connectStore.saveRefusalRecord(
            HandshakeRefusalRecord(refusals: 6, lastCountedAt: Date().addingTimeInterval(-600), stop: nil),
            credential: bundle.clientFingerprint
        )
        let connectLedger = HandshakeRefusalLedger(credential: bundle.clientFingerprint, store: connectStore)
        let connectSupervisor = TunnelSupervisor(
            pairing: TestLocalSPLPeer.makeStoredPairing(bundle: bundle, directPort: Int(rejectPort)),
            clientInfo: SPLClientInfo(userAgent: "solstone-macos/test", platform: .macos),
            policy: sessionPolicy,
            refusalLedger: connectLedger
        )
        do {
            _ = try await connectSupervisor.connect(endpoints: [
                .lan(host: "127.0.0.1", port: Int(rejectPort), scope: "loopback"),
            ])
            Issue.record("expected 7th spaced refusal to stop connect with .refusalsExhausted")
        } catch let error as SessionError {
            #expect(error == .refusalsExhausted)
        }
        #expect(try connectStore.loadRefusalRecord(credential: bundle.clientFingerprint)?.stop == .refusalsExhausted)
        #expect(rejectPeer.acceptedCarriers == 1, "must stop immediately on 7th refusal without an 8th dial")
        await connectSupervisor.disconnect()

        // Part 2: Live connected session where Rust's internal tracker is at 0, while Swift's
        // authoritative HandshakeRefusalLedger holds 6 prior spaced refusals and a follow-up dial
        // hits a 7th refusal: MUST latch .refusalsExhausted and immediately call spl_session_shutdown.
        let goodPeer = TestLocalSPLPeer(bundle: bundle) { _, _, _, _ in
            .raw(Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok".utf8))
        }
        let goodPort = try await goodPeer.start(rejectClientCertWithAlert: false)
        defer { goodPeer.stop() }

        let upgradeRejectPeer = TestLocalSPLPeer(bundle: bundle) { _, _, _, _ in
            .raw(Data("HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n".utf8))
        }
        let upgradeRejectPort = try await upgradeRejectPeer.start(rejectClientCertWithAlert: true)
        defer { upgradeRejectPeer.stop() }

        let clockState = OSAllocatedUnfairLock(initialState: (wall: Date().addingTimeInterval(-4_000), mono: ContinuousClock.now))
        let upgradeStore = EphemeralRefusalStore()
        let upgradeLedger = HandshakeRefusalLedger(
            credential: bundle.clientFingerprint,
            store: upgradeStore,
            clock: HandshakeRefusalLedger.Clock(
                wall: { clockState.withLock { $0.wall } },
                monotonic: { clockState.withLock { $0.mono } }
            )
        )
        let upgradeSession = RustTunnelSession(
            pairing: TestLocalSPLPeer.makeStoredPairing(bundle: bundle, directPort: Int(goodPort)),
            policy: sessionPolicy,
            refusalLedger: upgradeLedger,
            unknownJournalObserver: { _ in }
        )
        _ = try await upgradeSession.connect(endpoints: [
            .lan(host: "127.0.0.1", port: Int(goodPort), scope: "loopback"),
        ])
        let bridge = try await upgradeSession.startLoopbackBridge(preferredPort: nil, onPeerStreamReset: nil)

        // Seed 6 spaced refusals in Swift's authoritative ledger while Rust's unseeded tracker stays at 0.
        let baseWall = Date().addingTimeInterval(-4_000)
        let baseMono = ContinuousClock.now
        for i in 0..<6 {
            clockState.withLock {
                $0.wall = baseWall.addingTimeInterval(Double(i) * 400)
                $0.mono = baseMono + .seconds(i * 400)
            }
            let stop = await upgradeLedger.record(.refused)
            #expect(stop == nil)
        }
        clockState.withLock {
            $0.wall = baseWall.addingTimeInterval(Double(7) * 400)
            $0.mono = baseMono + .seconds(7 * 400)
        }
        #expect(try upgradeStore.loadRefusalRecord(credential: bundle.clientFingerprint)?.refusals == 6)

        // Note: upgradeSession is connected directly; spl_session_request_upgrade returns `already_direct`
        // unless connected via relay, so exercise the real Rust refusal verdict + immediate shutdown path
        // through reconnectInPlace against upgradeRejectPeer (where Rust's tracker is at 0, Swift is at 6).
        do {
            _ = try await upgradeSession.reconnectInPlace(
                endpoints: [.lan(host: "127.0.0.1", port: Int(upgradeRejectPort), scope: "loopback")],
                preferredEndpoint: nil
            )
            Issue.record("expected 7th spaced refusal to stop with .refusalsExhausted")
        } catch let error as SessionError {
            #expect(error == .refusalsExhausted)
        }
        #expect(try upgradeStore.loadRefusalRecord(credential: bundle.clientFingerprint)?.stop == .refusalsExhausted)
        #expect(upgradeRejectPeer.acceptedCarriers == 1, "must shut down on 7th refusal with zero 8th dial")
        // Verify immediateShutdownForStop shut down the Rust session (bridge no longer returns 200).
        let postStopResp = try? TestLocalSPLPeer.rawLoopbackHTTP(
            port: bridge.port,
            rawRequest: "GET /ping HTTP/1.1\r\nHost: 127.0.0.1:\(bridge.port)\r\nCookie: \(LoopbackCapability.process.cookieHeaderValue)\r\nConnection: close\r\n\r\n",
            timeoutSec: 2
        )
        let postStopText = postStopResp.map { String(decoding: $0, as: UTF8.self) } ?? ""
        #expect(!postStopText.hasPrefix("HTTP/1.1 200"), "immediateShutdownForStop must shut down the session on 7th refusal")
        await upgradeSession.disconnect()
    }

    @Test func automaticUpgradeKeepsTheActiveTransferAndBridge() async throws {
        let lan = TransportEndpoint.lan(host: "10.0.0.5", port: 7657, scope: "lan")
        let relay = TransportEndpoint.relay(endpoint: URL(string: "https://relay.example")!, instanceID: "instance-1", deviceToken: "tok")
        let child = FakeTunnelReconnectingSession(connectedVia: relay.connectedVia) { _ in
            .upgraded(via: lan.connectedVia, endpoint: lan)
        }
        let sessions = SessionRecorder()
        let routes = OSAllocatedUnfairLock(initialState: [ConnectedVia]())
        let timer = AsyncGate()
        let supervisor = TunnelSupervisor(
            pairing: pairing(),
            clientInfo: SPLClientInfo(userAgent: "solstone-macos/test", platform: .macos),
            policy: SessionPolicy(returnsToBetterPath: true),
            upgradeSleeper: { delay in
                try #require(delay == .seconds(30))
                await timer.enterAndWait()
            },
            makeSession: { _, _, _, _ in
                sessions.append(child)
                return child
            },
            stateEmissionTestObserver: { state in
                if case .connected(let via) = state { routes.withLock { $0.append(via) } }
            }
        )
        defer { Task { await timer.release(); await supervisor.disconnect() } }

        #expect(try await supervisor.connect(endpoints: [lan, relay]) == relay.connectedVia)
        let binding = try await supervisor.startLoopbackBridge(preferredPort: nil)
        await child.setTransferring(true)
        try await waitUntil { routes.withLock { $0 == [relay.connectedVia] } }
        #expect(await supervisor.connectionMode == .plViaSpl)
        #expect(await supervisor.isTransferring(quiet: .seconds(5), pendingLimit: .seconds(30)))
        try await timer.waitUntilEntered(timeout: .seconds(5))
        await timer.release()
        try await waitUntil { routes.withLock { $0.contains(lan.connectedVia) } }
        #expect(try await supervisor.connect(endpoints: [lan, relay]) == lan.connectedVia)
        #expect(await supervisor.connectionMode == .plDirect)
        #expect(await child.upgradeCandidates == [[lan]])
        #expect(await supervisor.isTransferring(quiet: .seconds(5), pendingLimit: .seconds(30)))
        await child.setTransferring(false)
        #expect(await supervisor.isTransferring(quiet: .seconds(5), pendingLimit: .seconds(30)) == false)
        #expect(await child.testLoopbackBinding?.port == binding.port)
        #expect(await child.disconnectCallCount == 0)
        #expect(await child.connectCallCount == 1)
        #expect(sessions.count == 1)
    }

    @Test func refusedUpgradeStopsTheBridgeAndLatchesTheRefusal() async throws {
        let lan = TransportEndpoint.lan(host: "10.0.0.5", port: 7657, scope: "lan")
        let relay = TransportEndpoint.relay(endpoint: URL(string: "https://relay.example")!, instanceID: "instance-1", deviceToken: "tok")
        let child = FakeTunnelReconnectingSession(connectedVia: relay.connectedVia) { _ in
            .stopped(.refusalsExhausted)
        }
        let supervisor = TunnelSupervisor(
            pairing: pairing(),
            clientInfo: SPLClientInfo(userAgent: "solstone-macos/test", platform: .macos),
            policy: SessionPolicy(returnsToBetterPath: true),
            makeSession: { _, _, _, _ in child }
        )
        defer { Task { await supervisor.disconnect() } }
        _ = try await supervisor.connect(endpoints: [lan, relay])
        _ = try await supervisor.startLoopbackBridge(preferredPort: nil)
        await supervisor.requestUpgrade()
        try await waitUntil { await supervisor.reconnectStatus?.terminalPause == true }
        #expect(await supervisor.attemptState == .terminal(.refusalsExhausted))
        #expect(await child.testLoopbackBinding == nil)
        #expect(await child.upgradeCandidates == [[lan]])
        await #expect(throws: SessionError.refusalsExhausted) {
            try await supervisor.connect(endpoints: [lan, relay])
        }
        #expect(await child.connectCallCount == 1)
    }

    @Test(arguments: [false, true])
    func lateUpgradeCannotPromoteAfterLossOrDisconnect(disconnect: Bool) async throws {
        let lan = TransportEndpoint.lan(host: "10.0.0.5", port: 7657, scope: "lan")
        let relay = TransportEndpoint.relay(endpoint: URL(string: "https://relay.example")!, instanceID: "instance-1", deviceToken: "tok")
        let gate = AsyncGate()
        let sessions = SessionRecorder()
        let probes = OSAllocatedUnfairLock(initialState: 0)
        let direct = OSAllocatedUnfairLock(initialState: false)
        let retryScheduled = OSAllocatedUnfairLock(initialState: false)
        let supervisor = TunnelSupervisor(
            pairing: pairing(),
            clientInfo: SPLClientInfo(userAgent: "solstone-macos/test", platform: .macos),
            policy: SessionPolicy(returnsToBetterPath: true),
            reconnectBackoff: ReconnectBackoff(schedule: .table([.milliseconds(10)]), jitterRange: 1...1),
            upgradeSleeper: { delay in
                if probes.withLock({ $0 >= 2 }), delay == .seconds(120) {
                    retryScheduled.withLock { $0 = true }
                }
                try await Task.sleep(for: delay)
            },
            makeSession: { _, _, _, _ in
                let child = FakeTunnelReconnectingSession(connectedVia: relay.connectedVia) { _ in
                    let first = probes.withLock { count in count += 1; return count == 1 }
                    guard first else { return .unreachable }
                    await gate.enterAndWait()
                    return .upgraded(via: lan.connectedVia, endpoint: lan)
                }
                sessions.append(child)
                return child
            },
            stateEmissionTestObserver: { state in
                if state == .connected(via: lan.connectedVia) { direct.withLock { $0 = true } }
            }
        )
        defer { Task { await gate.release(); await supervisor.disconnect() } }
        _ = try await supervisor.connect(endpoints: [lan, relay])
        let binding = try await supervisor.startLoopbackBridge(preferredPort: nil)
        let child = sessions[0]
        await supervisor.requestUpgrade()
        try await gate.waitUntilEntered(timeout: .seconds(5))
        if disconnect {
            await supervisor.disconnect()
            #expect(await supervisor.attemptState == .idle)
            #expect(await child.testLoopbackBinding == nil)
            _ = try await supervisor.connect(endpoints: [lan, relay])
            _ = try await supervisor.startLoopbackBridge(preferredPort: nil)
        } else {
            child.emitState(.failed(.inboundClosed(fault: nil)))
            try await waitUntil { await child.connectCallCount == 2 }
            try await waitUntil { await supervisor.attemptState == .connected }
            #expect(sessions.count == 1)
            #expect(await child.testLoopbackBinding?.port == binding.port)
        }
        let live = try #require(sessions.sessions.last)
        let liveBinding = try #require(await live.testLoopbackBinding)
        let connectCount = await live.connectCallCount
        let sessionCount = sessions.count
        await gate.release()

        // Only a still-live relay can take a new probe after the old upgrade finishes.
        try await waitUntil {
            if probes.withLock({ $0 >= 2 }) { return true }
            await supervisor.requestUpgrade()
            return false
        }
        try await waitUntil { retryScheduled.withLock { $0 } }
        #expect(!direct.withLock { $0 })
        #expect(await supervisor.connectionMode == .plViaSpl)
        #expect(try await supervisor.connect(endpoints: [lan, relay]) == relay.connectedVia)
        #expect(await live.connectCallCount == connectCount)
        #expect(await live.testLoopbackBinding == liveBinding)
        #expect(sessions.count == sessionCount)
    }

    @Test func lateStopFromPreBridgeRetryPausesTheSuccessor() async throws {
        let original = FakeTunnelReconnectingSession(shouldThrowOnConnect: SessionError.unreachable)
        let retry = FakeTunnelReconnectingSession(armConnectGate: true)
        let sessions = SessionRecorder()
        let supervisor = TunnelSupervisor(
            pairing: pairing(),
            clientInfo: SPLClientInfo(userAgent: "solstone-macos/test", platform: .macos),
            reconnectBackoff: ReconnectBackoff(schedule: .table([.milliseconds(10)]), jitterRange: 1...1),
            makeSession: { _, _, _, _ in
                let child = sessions.count == 0 ? original : retry
                sessions.append(child)
                return child
            }
        )
        let connect = Task { try await supervisor.connect(endpoints: TransportEndpoint.candidates(for: pairing())) }
        defer { Task { await supervisor.disconnect() } }
        try await waitUntil { await retry.pendingConnectCount == 1 }
        #expect(await original.isDisconnected == false)
        original.emitState(.failed(.revoked))
        try await waitUntil { await supervisor.reconnectStatus?.terminalPause == true }
        #expect(await supervisor.reconnectStatus?.reason == .revoked)
        #expect(await original.isDisconnected)
        #expect(await retry.isDisconnected)
        #expect(sessions.count == 2)
        _ = await connect.result
    }

    @Test func relayOriginCanonicalizationNormalizesWssAndTrailingSlashAndUpdateRelayPropagatesFailure() async throws {
        // 1. Canonicalization normalizes https/wss, host case, default :443, and trailing slash,
        //    and rejects non-TLS schemes, userinfo, non-root paths, queries, and fragments.
        #expect(try RelayEndpoint.canonicalHTTPSOriginString(from: URL(string: "https://link.solstone.app")!) == "https://link.solstone.app")
        #expect(try RelayEndpoint.canonicalHTTPSOriginString(from: URL(string: "https://Link.Solstone.App:443/")!) == "https://link.solstone.app")
        #expect(try RelayEndpoint.canonicalHTTPSOriginString(from: URL(string: "wss://Link.Solstone.App:443/")!) == "https://link.solstone.app")
        #expect(try RelayEndpoint.canonicalHTTPSOriginString(from: URL(string: "wss://relay.example:8443/")!) == "https://relay.example:8443")
        #expect(try RelayEndpoint.canonicalHTTPSOriginString(from: URL(string: "https://[2001:db8::1]:8443/")!) == "https://[2001:db8::1]:8443")

        for invalid in [
            "http://link.solstone.app",
            "ws://link.solstone.app",
            "https://link.solstone.app/v1",
            "https://link.solstone.app?a=1",
            "https://link.solstone.app#frag",
            "https://user@link.solstone.app",
        ] {
            let url = try #require(URL(string: invalid))
            #expect(throws: (any Error).self, "expected rejection for \(invalid)") {
                _ = try RelayEndpoint.canonicalHTTPSOriginString(from: url)
            }
        }

        // 2. buildSessionCreateRequest normalizes legacy wss:// with :443 and trailing slash to bare https:// origin.
        let bundle = try TestLocalSPLPeer.makeCertBundle()
        let pairing = TestLocalSPLPeer.makeStoredPairing(
            bundle: bundle,
            directPort: 7657,
            relayEndpoint: "wss://Link.Solstone.App:443/",
            relayEnrollment: .enrolled(deviceToken: "tok", expiresAt: nil)
        )
        let sessionPolicy = await SPLTunnelTransport.sessionPolicy
        let req = try RustTunnelSession.buildSessionCreateRequest(
            pairing: pairing,
            candidates: [
                .relay(endpoint: URL(string: "wss://Link.Solstone.App:443/")!, instanceID: bundle.instanceID, deviceToken: "tok"),
            ],
            preferredEndpoint: nil,
            policy: sessionPolicy,
            keepaliveInterval: sessionPolicy.keepalive.interval,
            initialRefusals: nil,
            nowUnixMs: nil
        )
        let reqJSON = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(req)) as! [String: Any]
        let credJSON = reqJSON["credential"] as! [String: Any]
        #expect(credJSON["relay_origin"] as? String == "https://link.solstone.app")

        // 3. reconnectInPlace rejects invalid relay origin (non-HTTPS) instead of ignoring update_relay
        //    failure and dialing the previously configured live_relay.
        let peer = TestLocalSPLPeer(bundle: bundle) { _, _, _, _ in
            .raw(Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok".utf8))
        }
        let peerPort = try await peer.start()
        defer { peer.stop() }

        let relayListenFD = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        #expect(relayListenFD >= 0)
        defer { Darwin.close(relayListenFD) }
        var one: Int32 = 1
        _ = setsockopt(relayListenFD, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bindRC = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(relayListenFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        #expect(bindRC == 0)
        #expect(Darwin.listen(relayListenFD, 8) == 0)
        var bound = sockaddr_in()
        var blen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(relayListenFD, $0, &blen)
            }
        }
        let relayPort = UInt16(bigEndian: bound.sin_port)
        let relayAccepts = OSAllocatedUnfairLock(initialState: 0)
        let stopRelay = OSAllocatedUnfairLock(initialState: false)
        let relayTask = Task.detached {
            var fds = pollfd(fd: relayListenFD, events: Int16(POLLIN), revents: 0)
            while !stopRelay.withLock({ $0 }) {
                if Darwin.poll(&fds, 1, 50) > 0 && (fds.revents & Int16(POLLIN)) != 0 {
                    let c = Darwin.accept(relayListenFD, nil, nil)
                    if c >= 0 {
                        relayAccepts.withLock { $0 += 1 }
                        Darwin.close(c)
                    }
                }
            }
        }
        defer {
            stopRelay.withLock { $0 = true }
            relayTask.cancel()
        }

        let token = try Self.makePast80PercentV2Token(instanceID: bundle.instanceID)
        let session = RustTunnelSession(
            pairing: TestLocalSPLPeer.makeStoredPairing(
                bundle: bundle,
                directPort: Int(peerPort),
                relayEndpoint: "https://127.0.0.1:\(relayPort)",
                relayEnrollment: .enrolled(deviceToken: token, expiresAt: nil)
            ),
            policy: sessionPolicy,
            refusalLedger: HandshakeRefusalLedger(credential: bundle.clientFingerprint, store: EphemeralRefusalStore()),
            unknownJournalObserver: { _ in }
        )
        _ = try await session.connect(endpoints: [
            .lan(host: "127.0.0.1", port: Int(peerPort), scope: "loopback"),
            .relay(endpoint: URL(string: "https://127.0.0.1:\(relayPort)")!, instanceID: bundle.instanceID, deviceToken: token),
        ])
        do {
            _ = try await session.reconnectInPlace(
                endpoints: [
                    .relay(endpoint: URL(string: "http://127.0.0.1:\(relayPort)")!, instanceID: bundle.instanceID, deviceToken: token),
                ],
                preferredEndpoint: nil
            )
            Issue.record("expected invalid http:// relay origin to fail fast in reconnectInPlace")
        } catch let error as SessionError {
            #expect(error == .unreachable)
        }
        #expect(relayAccepts.withLock { $0 } == 0, "failed relay origin update must not fall back to stale live_relay")
        await session.disconnect()
        stopRelay.withLock { $0 = true }
        await relayTask.value
    }

    @Test func bridgedFailedManualReconnectClearsCurrentViaAndImmediatePostReconnectDropTriggersRedrive() async throws {
        let bundle = try TestLocalSPLPeer.makeCertBundle()
        let relayURL = URL(string: "https://link.solstone.app")!
        let lanEndpoint = TransportEndpoint.lan(host: "10.0.0.5", port: 7657, scope: "lan")
        let relayEndpoint = TransportEndpoint.relay(endpoint: relayURL, instanceID: bundle.instanceID, deviceToken: "tok")

        let retryBackoffGate = AsyncGate()
        let fakeSession = FakeBridgedReconnectGeneration(
            initialVia: .relay(endpoint: relayURL),
            initialEndpoint: relayEndpoint
        )
        await fakeSession.enqueueReconnectOutcomes([
            .fail(.unreachable),
            .succeed(via: .lanDirect(host: "10.0.0.5", port: 7657), endpoint: lanEndpoint, dropImmediatelyAfterReturn: false),
            .succeed(via: .lanDirect(host: "10.0.0.5", port: 7657), endpoint: lanEndpoint, dropImmediatelyAfterReturn: true),
            .succeed(via: .lanDirect(host: "10.0.0.5", port: 7657), endpoint: lanEndpoint, dropImmediatelyAfterReturn: false),
        ])

        let supervisor = TunnelSupervisor(
            pairing: TestLocalSPLPeer.makeStoredPairing(bundle: bundle, directPort: 7657),
            clientInfo: SPLClientInfo(userAgent: "solstone-macos/test", platform: .macos),
            policy: SessionPolicy(returnsToBetterPath: true),
            reconnectBackoff: ReconnectBackoff(schedule: .table([.milliseconds(10)]), jitterRange: 1.0...1.0),
            sleeper: { delay in
                if delay >= .seconds(55) {
                    try await Task.sleep(for: delay)
                    return
                }
                await retryBackoffGate.enterAndWait()
            },
            upgradeSleeper: { _ in
                try await Task.sleep(for: .seconds(300))
            },
            makeSession: { _, _, _, _ in fakeSession },
            refusalLedger: HandshakeRefusalLedger(credential: bundle.clientFingerprint, store: EphemeralRefusalStore())
        )
        defer { Task { await supervisor.disconnect() } }

        let initialVia = try await supervisor.connect(endpoints: [lanEndpoint, relayEndpoint])
        #expect(initialVia == .relay(endpoint: relayURL))
        _ = try await supervisor.startLoopbackBridge(preferredPort: nil, onPeerStreamReset: nil)

        // Part 1: Failed manual requestReconnect() clears currentVia/currentEndpoint so
        // requestUpgrade() does not dial while disconnected and retry enters .unavailable(.retrying).
        await supervisor.requestReconnect()
        try await retryBackoffGate.waitUntilEntered(timeout: .seconds(5))
        // Release the backoff gate so reconnect #1 runs (fails) and retry #2 establishes LAN direct.
        await retryBackoffGate.release()
        for _ in 0..<40 where await fakeSession.reconnectCalls < 2 {
            try await Task.sleep(for: .milliseconds(25))
        }
        // Wait for reconnect #2 to establish LAN direct cleanly.
        for _ in 0..<40 where await supervisor.attemptState != .connected {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(await supervisor.attemptState == .connected)
        #expect(await supervisor.connectionMode == .plDirect, "bridged reconnect switching relay -> LAN must sync connectionMode immediately")
        #expect(await fakeSession.reconnectCalls == 2)

        // Verify explicitly with a second single-step gate that while reconnect is failing
        // (between failure and retry), requestUpgrade() does NOT invoke upgradeInPlace.
        let blockedGate = AsyncGate()
        let failSession = FakeBridgedReconnectGeneration(
            initialVia: .relay(endpoint: relayURL),
            initialEndpoint: relayEndpoint
        )
        await failSession.enqueueReconnectOutcomes([
            .fail(.unreachable),
            .succeed(via: .lanDirect(host: "10.0.0.5", port: 7657), endpoint: lanEndpoint, dropImmediatelyAfterReturn: false),
        ])
        let sleepCount = OSAllocatedUnfairLock(initialState: 0)
        let failSupervisor = TunnelSupervisor(
            pairing: TestLocalSPLPeer.makeStoredPairing(bundle: bundle, directPort: 7657),
            clientInfo: SPLClientInfo(userAgent: "solstone-macos/test", platform: .macos),
            policy: SessionPolicy(returnsToBetterPath: true),
            reconnectBackoff: ReconnectBackoff(schedule: .table([.milliseconds(10)]), jitterRange: 1.0...1.0),
            sleeper: { delay in
                if delay >= .seconds(55) {
                    try await Task.sleep(for: delay)
                    return
                }
                let n = sleepCount.withLock { c -> Int in
                    c += 1
                    return c
                }
                if n == 2 {
                    await blockedGate.enterAndWait()
                }
            },
            upgradeSleeper: { _ in
                try await Task.sleep(for: .seconds(300))
            },
            makeSession: { _, _, _, _ in failSession },
            refusalLedger: HandshakeRefusalLedger(credential: bundle.clientFingerprint, store: EphemeralRefusalStore())
        )
        defer { Task { await failSupervisor.disconnect() } }

        _ = try await failSupervisor.connect(endpoints: [lanEndpoint, relayEndpoint])
        _ = try await failSupervisor.startLoopbackBridge(preferredPort: nil, onPeerStreamReset: nil)
        await failSupervisor.requestReconnect()
        try await blockedGate.waitUntilEntered(timeout: .seconds(5))
        #expect(await failSession.reconnectCalls == 1)
        let failState = await failSupervisor.attemptState
        if case .unavailable(.retrying) = failState {
            // Expected retrying state after failed manual reconnect
        } else {
            Issue.record("expected .unavailable(.retrying), got \(failState)")
        }
        // Because currentVia/currentEndpoint were cleared up front, requestUpgrade() is a no-op
        // and connect() does NOT return stale initial relay via while redriving.
        await failSupervisor.requestUpgrade()
        try await Task.sleep(for: .milliseconds(100))
        #expect(await failSession.upgradeCalls == 0, "requestUpgrade must not run when bridged manual reconnect cleared currentVia")
        let reconnectJoin = Task { try await failSupervisor.connect(endpoints: [lanEndpoint, relayEndpoint]) }
        try await Task.sleep(for: .milliseconds(50))
        await blockedGate.release()
        let recoveredVia = try await reconnectJoin.value
        #expect(recoveredVia == .lanDirect(host: "10.0.0.5", port: 7657), "connect() must join live redrive rather than returning stale relay via")

        // Part 2: Immediate post-reconnect drop MUST trigger another redrive (not be swallowed
        // or deduplicated against redriveSourceToken).
        await fakeSession.emitDrop(.unreachable)
        // Outcome #3 succeeds and immediately drops -> outcome #4 must also run and recover!
        for _ in 0..<60 {
            let calls = await fakeSession.reconnectCalls
            let state = await supervisor.attemptState
            if calls >= 4 && state == .connected {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(await fakeSession.reconnectCalls == 4, "immediate post-reconnect drop must trigger follow-up in-place redrive")
        #expect(await supervisor.attemptState == .connected)
    }

    @Test func upgradeInPlaceResponseDecodeAndSeventhRefusalShutdownHandler() async throws {
        let bundle = try TestLocalSPLPeer.makeCertBundle()
        let peer = TestLocalSPLPeer(bundle: bundle) { _, path, _, _ in
            if path == "/ping" {
                return .raw(Data("HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\npong".utf8))
            }
            return .raw(Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n".utf8))
        }
        let peerPort = try await peer.start()
        defer { peer.stop() }

        let directEP = TransportEndpoint.lan(host: "127.0.0.1", port: Int(peerPort), scope: "loopback")
        let sightings = OSAllocatedUnfairLock(initialState: [UnknownJournalSighting]())
        let clockState = OSAllocatedUnfairLock(initialState: (wall: Date().addingTimeInterval(-4_000), mono: ContinuousClock.now))
        let refusalStore = EphemeralRefusalStore()
        let ledger = HandshakeRefusalLedger(
            credential: bundle.clientFingerprint,
            store: refusalStore,
            clock: HandshakeRefusalLedger.Clock(
                wall: { clockState.withLock { $0.wall } },
                monotonic: { clockState.withLock { $0.mono } }
            )
        )
        let sessionPolicy = await SPLTunnelTransport.sessionPolicy
        let session = RustTunnelSession(
            pairing: TestLocalSPLPeer.makeStoredPairing(bundle: bundle, directPort: Int(peerPort)),
            policy: sessionPolicy,
            refusalLedger: ledger,
            unknownJournalObserver: { sighting in
                sightings.withLock { $0.append(sighting) }
            }
        )
        _ = try await session.connect(endpoints: [directEP])
        let sid = try #require(await session.activeSessionIDForTesting)
        let bridge = try await session.startLoopbackBridge(preferredPort: nil, onPeerStreamReset: nil)

        func decode(_ json: String) throws -> FFIUpgradeResponse {
            try JSONDecoder().decode(FFIUpgradeResponse.self, from: Data(json.utf8))
        }

        // 1. already_direct
        let rAlready = await session.applyUpgradeResponse(
            try decode(#"{"outcome":"already_direct"}"#),
            sessionID: sid,
            directEndpoints: [directEP]
        )
        #expect(rAlready == .alreadyDirect)

        // 2. upgraded
        let rUpgraded = await session.applyUpgradeResponse(
            try decode(#"{"outcome":"upgraded","endpoint":"127.0.0.1:\#(peerPort)"}"#),
            sessionID: sid,
            directEndpoints: [directEP]
        )
        #expect(rUpgraded == .upgraded(via: .lanDirect(host: "127.0.0.1", port: Int(peerPort)), endpoint: directEP))
        #expect(await session.connectionMode == .plDirect)

        // 3. unknown_journal emits UnknownJournalSighting and returns .unreachable
        let strangerID = "00000000-0000-4000-8000-000000000009"
        let rUnknown = await session.applyUpgradeResponse(
            try decode(#"{"outcome":"unknown_journal","unknown_journal":{"address":"10.0.0.9:7657","jid":"\#(strangerID)"}}"#),
            sessionID: sid,
            directEndpoints: [directEP]
        )
        #expect(rUnknown == .unreachable)
        #expect(sightings.withLock { $0.contains { $0.claimedJournalID == strangerID } })

        // 4. certificate_unknown and unreachable leave refusal store untouched
        #expect(await session.applyUpgradeResponse(try decode(#"{"outcome":"certificate_unknown"}"#), sessionID: sid, directEndpoints: [directEP]) == .unreachable)
        #expect(await session.applyUpgradeResponse(try decode(#"{"outcome":"unreachable"}"#), sessionID: sid, directEndpoints: [directEP]) == .unreachable)
        #expect((try refusalStore.loadRefusalRecord(credential: bundle.clientFingerprint)?.refusals ?? 0) == 0)

        // 5. 7th spaced refusal via upgrade outcome `refused` latches `.refusalsExhausted`
        //    and immediately invokes spl_session_shutdown on the live session.
        let baseWall = Date().addingTimeInterval(-4_000)
        let baseMono = ContinuousClock.now
        for i in 0..<6 {
            clockState.withLock {
                $0.wall = baseWall.addingTimeInterval(Double(i) * 400)
                $0.mono = baseMono + .seconds(i * 400)
            }
            #expect(await ledger.record(.refused) == nil)
        }
        clockState.withLock {
            $0.wall = baseWall.addingTimeInterval(Double(7) * 400)
            $0.mono = baseMono + .seconds(7 * 400)
        }
        // 5a. If AttemptEvent already recorded the refusal (`drain.recordedRefused == true`),
        //     `applyUpgradeResponse` must NOT double-record a 7th refusal.
        let rAlreadyRecorded = await session.applyUpgradeResponse(
            try decode(#"{"outcome":"refused"}"#),
            sessionID: sid,
            directEndpoints: [directEP],
            drain: RustTunnelSession.DrainResult(stop: nil, recordedRefused: true, recordedAccessDenied: false)
        )
        #expect(rAlreadyRecorded == .unreachable)
        #expect(try refusalStore.loadRefusalRecord(credential: bundle.clientFingerprint)?.stop == nil)

        // 5b. 7th spaced refusal via upgrade outcome `refused` when not already recorded latches
        //     `.refusalsExhausted` and immediately invokes spl_session_shutdown on the live session.
        let rRefused7 = await session.applyUpgradeResponse(
            try decode(#"{"outcome":"refused"}"#),
            sessionID: sid,
            directEndpoints: [directEP]
        )
        #expect(rRefused7 == .stopped(.refusalsExhausted))
        #expect(try refusalStore.loadRefusalRecord(credential: bundle.clientFingerprint)?.stop == .refusalsExhausted)
        let postStopResp = try? TestLocalSPLPeer.rawLoopbackHTTP(
            port: bridge.port,
            rawRequest: "GET /ping HTTP/1.1\r\nHost: 127.0.0.1:\(bridge.port)\r\nCookie: \(LoopbackCapability.process.cookieHeaderValue)\r\nConnection: close\r\n\r\n",
            timeoutSec: 2
        )
        #expect(!(postStopResp.map { String(decoding: $0, as: UTF8.self) } ?? "").hasPrefix("HTTP/1.1 200"))
        await session.disconnect()

        // 6. access_denied latches `.accessDenied` and shuts down immediately.
        let deniedStore = EphemeralRefusalStore()
        let deniedSession = RustTunnelSession(
            pairing: TestLocalSPLPeer.makeStoredPairing(bundle: bundle, directPort: Int(peerPort)),
            policy: sessionPolicy,
            refusalLedger: HandshakeRefusalLedger(credential: bundle.clientFingerprint, store: deniedStore),
            unknownJournalObserver: { _ in }
        )
        _ = try await deniedSession.connect(endpoints: [directEP])
        let deniedSid = try #require(await deniedSession.activeSessionIDForTesting)
        let rDenied = await deniedSession.applyUpgradeResponse(
            try decode(#"{"outcome":"access_denied"}"#),
            sessionID: deniedSid,
            directEndpoints: [directEP]
        )
        #expect(rDenied == .stopped(.revoked))
        #expect(try deniedStore.loadRefusalRecord(credential: bundle.clientFingerprint)?.stop == .accessDenied)
        await deniedSession.disconnect()
    }

    @Test func dualLanAndRelayBridgedDropStaysOnLanWithZeroRelayDials() async throws {
        let bundle = try TestLocalSPLPeer.makeCertBundle()
        let peer = TestLocalSPLPeer(bundle: bundle) { _, path, _, _ in
            if path == "/ping" {
                return .raw(Data("HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\npong".utf8))
            }
            return .raw(Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n".utf8))
        }
        let peerPort = try await peer.start()
        defer { peer.stop() }

        let relayListenFD = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        #expect(relayListenFD >= 0)
        defer { Darwin.close(relayListenFD) }
        var one: Int32 = 1
        _ = setsockopt(relayListenFD, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bindRC = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(relayListenFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        #expect(bindRC == 0)
        #expect(Darwin.listen(relayListenFD, 8) == 0)
        var bound = sockaddr_in()
        var blen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(relayListenFD, $0, &blen)
            }
        }
        let relayPort = UInt16(bigEndian: bound.sin_port)
        let relayAccepts = OSAllocatedUnfairLock(initialState: 0)
        let stopRelay = OSAllocatedUnfairLock(initialState: false)
        let relayTask = Task.detached {
            var fds = pollfd(fd: relayListenFD, events: Int16(POLLIN), revents: 0)
            while !stopRelay.withLock({ $0 }) {
                if Darwin.poll(&fds, 1, 25) > 0 && (fds.revents & Int16(POLLIN)) != 0 {
                    let c = Darwin.accept(relayListenFD, nil, nil)
                    if c >= 0 {
                        relayAccepts.withLock { $0 += 1 }
                        Darwin.close(c)
                    }
                }
            }
        }
        defer {
            stopRelay.withLock { $0 = true }
            relayTask.cancel()
        }

        let token = try Self.makePast80PercentV2Token(instanceID: bundle.instanceID)
        let relayURL = URL(string: "https://127.0.0.1:\(relayPort)")!
        let sessionPolicy = await SPLTunnelTransport.sessionPolicy
        let supervisor = TunnelSupervisor(
            pairing: TestLocalSPLPeer.makeStoredPairing(
                bundle: bundle,
                directPort: Int(peerPort),
                relayEndpoint: relayURL.absoluteString,
                relayEnrollment: .enrolled(deviceToken: token, expiresAt: nil)
            ),
            clientInfo: SPLClientInfo(userAgent: "solstone-macos/test", platform: .macos),
            policy: sessionPolicy,
            reconnectBackoff: ReconnectBackoff(schedule: .table([.milliseconds(50)]), jitterRange: 1.0...1.0),
            refusalLedger: HandshakeRefusalLedger(credential: bundle.clientFingerprint, store: EphemeralRefusalStore())
        )
        defer { Task { await supervisor.disconnect() } }

        let via = try await supervisor.connect(endpoints: [
            .lan(host: "127.0.0.1", port: Int(peerPort), scope: "loopback"),
            .relay(endpoint: relayURL, instanceID: bundle.instanceID, deviceToken: token),
        ])
        #expect(via == .lanDirect(host: "127.0.0.1", port: Int(peerPort)))
        let binding = try await supervisor.startLoopbackBridge(preferredPort: nil, onPeerStreamReset: nil)
        let cookie = LoopbackCapability.process.cookieHeaderValue

        // Unexpected carrier drop while paired to both LAN + relay must reconnect directly on LAN
        // without arming `DialPlanner.relayOnlyNextCycle` (0 relay accepts).
        peer.dropAllCarriers()
        try await Task.sleep(for: .milliseconds(250))
        var recovered = false
        for _ in 0..<50 {
            if let resp = try? TestLocalSPLPeer.rawLoopbackHTTP(
                port: binding.port,
                rawRequest: "GET /ping HTTP/1.1\r\nHost: 127.0.0.1:\(binding.port)\r\nCookie: \(cookie)\r\nConnection: close\r\n\r\n"
            ), String(decoding: resp, as: UTF8.self).hasPrefix("HTTP/1.1 200"),
               peer.acceptedCarriers >= 2 {
                recovered = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(recovered, "dual LAN+relay bridged drop must recover 200 OK on LAN")
        #expect(relayAccepts.withLock { $0 } == 0, "brief LAN drop must NOT arm relayOnlyNextCycle or dial relay")
        #expect(await supervisor.connectionMode == .plDirect)
        await supervisor.disconnect()
        stopRelay.withLock { $0 = true }
        await relayTask.value
    }

    @Test func staleMidReconnectDropIgnoredAndDisconnectDuringInFlightReconnectKeepsIdle() async throws {
        let bundle = try TestLocalSPLPeer.makeCertBundle()
        let relayURL = URL(string: "https://link.solstone.app")!
        let lanEndpoint = TransportEndpoint.lan(host: "10.0.0.5", port: 7657, scope: "lan")
        let relayEndpoint = TransportEndpoint.relay(endpoint: relayURL, instanceID: bundle.instanceID, deviceToken: "tok")

        // Part 1: Stale non-terminal `.failed` delivered on `stateStream` while `reconnectInPlace`
        // is active on the reused generation token must NOT fail or tear down the newly connected carrier.
        let staleSession = FakeBridgedReconnectGeneration(
            initialVia: .relay(endpoint: relayURL),
            initialEndpoint: relayEndpoint
        )
        await staleSession.enqueueReconnectOutcomes([
            .succeedWithMidReconnectStaleDrop(
                via: .lanDirect(host: "10.0.0.5", port: 7657),
                endpoint: lanEndpoint
            ),
        ])
        let staleSupervisor = TunnelSupervisor(
            pairing: TestLocalSPLPeer.makeStoredPairing(bundle: bundle, directPort: 7657),
            clientInfo: SPLClientInfo(userAgent: "solstone-macos/test", platform: .macos),
            policy: SessionPolicy(returnsToBetterPath: false),
            reconnectBackoff: ReconnectBackoff(schedule: .table([.milliseconds(10)]), jitterRange: 1.0...1.0),
            makeSession: { _, _, _, _ in staleSession },
            refusalLedger: HandshakeRefusalLedger(credential: bundle.clientFingerprint, store: EphemeralRefusalStore())
        )
        defer { Task { await staleSupervisor.disconnect() } }

        _ = try await staleSupervisor.connect(endpoints: [lanEndpoint, relayEndpoint])
        _ = try await staleSupervisor.startLoopbackBridge(preferredPort: nil, onPeerStreamReset: nil)
        await staleSupervisor.requestReconnect()
        for _ in 0..<60 {
            let calls = await staleSession.reconnectCalls
            let state = await staleSupervisor.attemptState
            if calls >= 1 && state == .connected { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(await staleSession.reconnectCalls == 1, "stale pre-reconnect drop must not trigger retry teardown")
        #expect(await staleSupervisor.attemptState == .connected)
        #expect(await staleSupervisor.connectionMode == .plDirect)

        // Part 2: `disconnect()` aborting an in-flight bridged reconnect that throws `.unreachable`
        // must keep `attemptState == .idle` (never overwriting it to `.unavailable(.retrying)`).
        let inFlightGate = AsyncGate()
        let abortSession = FakeBridgedReconnectGeneration(
            initialVia: .relay(endpoint: relayURL),
            initialEndpoint: relayEndpoint
        )
        await abortSession.enqueueReconnectOutcomes([
            .blockThenFail(gate: inFlightGate, error: .unreachable),
        ])
        let abortSupervisor = TunnelSupervisor(
            pairing: TestLocalSPLPeer.makeStoredPairing(bundle: bundle, directPort: 7657),
            clientInfo: SPLClientInfo(userAgent: "solstone-macos/test", platform: .macos),
            policy: SessionPolicy(returnsToBetterPath: false),
            reconnectBackoff: ReconnectBackoff(schedule: .table([.milliseconds(10)]), jitterRange: 1.0...1.0),
            makeSession: { _, _, _, _ in abortSession },
            refusalLedger: HandshakeRefusalLedger(credential: bundle.clientFingerprint, store: EphemeralRefusalStore())
        )
        _ = try await abortSupervisor.connect(endpoints: [lanEndpoint, relayEndpoint])
        _ = try await abortSupervisor.startLoopbackBridge(preferredPort: nil, onPeerStreamReset: nil)
        await abortSupervisor.requestReconnect()
        try await inFlightGate.waitUntilEntered(timeout: .seconds(5))
        let disconnectTask = Task { await abortSupervisor.disconnect() }
        try await Task.sleep(for: .milliseconds(30))
        await inFlightGate.release()
        await disconnectTask.value
        try await Task.sleep(for: .milliseconds(50))
        #expect(await abortSupervisor.attemptState == .idle, "disconnect() aborting in-flight reconnect must leave attemptState == .idle")
    }

    @Test func carrierDropDuringUpgradeInPlacePublishesFailureInsteadOfSwallowingDrop() async throws {
        let bundle = try TestLocalSPLPeer.makeCertBundle()
        let peer = TestLocalSPLPeer(bundle: bundle) { _, _, _, _ in
            .raw(Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok".utf8))
        }
        let peerPort = try await peer.start()
        defer { peer.stop() }

        let closed = try await TestLoopbackPortReservation.bind(preferredPort: nil)
        let closedPort = closed.binding.port
        Darwin.close(closed.fd)

        let sessionPolicy = await SPLTunnelTransport.sessionPolicy
        let session = RustTunnelSession(
            pairing: TestLocalSPLPeer.makeStoredPairing(bundle: bundle, directPort: Int(peerPort)),
            policy: sessionPolicy,
            refusalLedger: HandshakeRefusalLedger(credential: bundle.clientFingerprint, store: EphemeralRefusalStore()),
            unknownJournalObserver: { _ in },
            autoStartEventPump: false
        )
        defer { Task { await session.disconnect() } }

        let sawDrop = OSAllocatedUnfairLock(initialState: false)
        let stateTask = Task {
            for await state in session.stateUpdates {
                if case .failed(.inboundClosed) = state {
                    sawDrop.withLock { $0 = true }
                }
            }
        }
        defer { stateTask.cancel() }

        _ = try await session.connect(endpoints: [.lan(host: "127.0.0.1", port: Int(peerPort), scope: "loopback")])
        // Mark the session endpoint as relay and pause the 100 ms background pump so
        // `upgradeInPlace` bypasses the `alreadyDirect` short-circuit, calls `spl_session_request_upgrade`,
        // and MUST itself drain and surface the dropped carrier via `allowDropSignal: true`.
        let fakeRelay = TransportEndpoint.relay(
            endpoint: URL(string: "https://link.solstone.app")!,
            instanceID: bundle.instanceID,
            deviceToken: "tok"
        )
        await session.prepareNonDirectUpgradeDrainForTesting(relayEndpoint: fakeRelay)
        peer.dropAllCarriers()
        try await Task.sleep(for: .milliseconds(30))
        _ = try await session.upgradeInPlace(directEndpoints: [
            .lan(host: "127.0.0.1", port: Int(closedPort), scope: "loopback"),
        ])

        for _ in 0..<20 where !sawDrop.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(sawDrop.withLock { $0 }, "upgradeInPlace itself (with pump stopped) must surface carrier drop as .failed(.inboundClosed)")
    }

    @Test func relayUnknownJournalAddressNilMapsToRelayNotLanOnDualSession() async throws {
        let bundle = try TestLocalSPLPeer.makeCertBundle()
        let peer = TestLocalSPLPeer(bundle: bundle) { _, _, _, _ in
            .raw(Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok".utf8))
        }
        let peerPort = try await peer.start()
        defer { peer.stop() }

        let relayURL = URL(string: "https://link.solstone.app")!
        let sightings = OSAllocatedUnfairLock(initialState: [UnknownJournalSighting]())
        let sessionPolicy = await SPLTunnelTransport.sessionPolicy
        let session = RustTunnelSession(
            pairing: TestLocalSPLPeer.makeStoredPairing(
                bundle: bundle,
                directPort: Int(peerPort),
                relayEndpoint: relayURL.absoluteString,
                relayEnrollment: .enrolled(deviceToken: "tok", expiresAt: nil)
            ),
            policy: sessionPolicy,
            refusalLedger: HandshakeRefusalLedger(credential: bundle.clientFingerprint, store: EphemeralRefusalStore()),
            unknownJournalObserver: { s in sightings.withLock { $0.append(s) } }
        )
        defer { Task { await session.disconnect() } }

        // Dual [LAN, relay] session: an `unknown_journal` event with `address: nil` MUST be
        // attributed to `.relay(endpoint: relayURL)`, NEVER to `currentCandidates.first` (LAN).
        _ = try await session.connect(endpoints: [
            .lan(host: "127.0.0.1", port: Int(peerPort), scope: "lan"),
            .relay(endpoint: relayURL, instanceID: bundle.instanceID, deviceToken: "tok"),
        ])
        let strangerID = "00000000-0000-4000-8000-000000000099"
        let relaySightingEvent = try JSONDecoder().decode(
            FFISessionEvent.self,
            from: Data(#"{"type":"unknown_journal","jid":"\#(strangerID)"}"#.utf8)
        )
        var drain = RustTunnelSession.DrainResult()
        await session.applyPolledEvent(relaySightingEvent, allowDropSignal: true, reconcilePromotion: false, result: &drain)

        let delivered = try #require(sightings.withLock { $0.first { $0.claimedJournalID == strangerID } })
        #expect(delivered.dialled == .relay(endpoint: relayURL), "address:nil UnknownJournal must map to relay, not first LAN candidate")
    }

    @Test func failedDirectDialEmitsTlsHandshakingAndNonUpgradingUpgradeNeverEmitsTlsHandshaking() async throws {
        let bundle = try TestLocalSPLPeer.makeCertBundle()
        let closed = try await TestLoopbackPortReservation.bind(preferredPort: nil)
        let closedPort = closed.binding.port
        Darwin.close(closed.fd)

        let sessionPolicy = await SPLTunnelTransport.sessionPolicy

        // Part 1: Failed direct dial MUST emit `.tlsHandshaking` so `TunnelLifecycleOwner`
        // records tried addresses for offline diagnostics.
        let failStates = OSAllocatedUnfairLock(initialState: [TunnelState]())
        let failSession = RustTunnelSession(
            pairing: TestLocalSPLPeer.makeStoredPairing(bundle: bundle, directPort: Int(closedPort)),
            policy: sessionPolicy,
            refusalLedger: HandshakeRefusalLedger(credential: bundle.clientFingerprint, store: EphemeralRefusalStore()),
            unknownJournalObserver: { _ in }
        )
        let failWatch = Task {
            for await st in failSession.stateUpdates {
                failStates.withLock { $0.append(st) }
            }
        }
        defer { failWatch.cancel() }

        do {
            _ = try await failSession.connect(endpoints: [
                .lan(host: "127.0.0.1", port: Int(closedPort), scope: "loopback"),
            ])
            Issue.record("expected closed port connect to fail")
        } catch {
            // Expected failure
        }
        await failSession.disconnect()
        await failWatch.value
        let sawFailedDialProgress = failStates.withLock { list in
            list.contains {
                if case .tlsHandshaking(via: .lanDirect(host: "127.0.0.1", port: Int(closedPort))) = $0 {
                    return true
                }
                return false
            }
        }
        #expect(sawFailedDialProgress, "failed direct dial must still emit .tlsHandshaking for triedAddresses")

        // Part 2: While connected (`isConnectedCarrier == true`), a non-upgrading `upgradeInPlace`
        // MUST emit zero `.tlsHandshaking` events so `TunnelLifecycleOwner` is never wedged in `.connecting`.
        let peer = TestLocalSPLPeer(bundle: bundle) { _, _, _, _ in
            .raw(Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok".utf8))
        }
        let peerPort = try await peer.start()
        defer { peer.stop() }

        let liveSession = RustTunnelSession(
            pairing: TestLocalSPLPeer.makeStoredPairing(bundle: bundle, directPort: Int(peerPort)),
            policy: sessionPolicy,
            refusalLedger: HandshakeRefusalLedger(credential: bundle.clientFingerprint, store: EphemeralRefusalStore()),
            unknownJournalObserver: { _ in }
        )
        let postConnectHandshaking = OSAllocatedUnfairLock(initialState: 0)
        let connectedYet = OSAllocatedUnfairLock(initialState: false)
        let liveWatch = Task {
            for await st in liveSession.stateUpdates {
                switch st {
                case .connected:
                    connectedYet.withLock { $0 = true }
                case .tlsHandshaking:
                    if connectedYet.withLock({ $0 }) {
                        postConnectHandshaking.withLock { $0 += 1 }
                    }
                default:
                    break
                }
            }
        }
        defer { liveWatch.cancel() }

        _ = try await liveSession.connect(endpoints: [.lan(host: "127.0.0.1", port: Int(peerPort), scope: "loopback")])
        for _ in 0..<25 where !connectedYet.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        // Directly inject a decoded `attempt_event(phase: "dial")` (exactly what a relay-connected
        // `upgradeInPlace` emits while probing direct LAN) while `isConnectedCarrier == true`:
        // MUST emit zero `.tlsHandshaking` events (deleting `!isConnectedCarrier` fails this test).
        let dialEvent = try JSONDecoder().decode(
            FFISessionEvent.self,
            from: Data(#"{"type":"attempt_event","ordinal":0,"phase":"dial","route":"direct","endpoint":"127.0.0.1:\#(closedPort)"}"#.utf8)
        )
        var drain = RustTunnelSession.DrainResult()
        await liveSession.applyPolledEvent(dialEvent, allowDropSignal: true, reconcilePromotion: false, result: &drain)

        // Exercise back-to-back resting -> active keepalive cadence flips and assert final cadence landed.
        await liveSession.setKeepaliveInterval(.seconds(18))
        await liveSession.setKeepaliveInterval(.seconds(2))
        #expect(await liveSession.lastPushedKeepaliveForTesting == .seconds(2))

        try await Task.sleep(for: .milliseconds(100))
        await liveSession.disconnect()
        await liveWatch.value
        #expect(postConnectHandshaking.withLock { $0 } == 0, "dial events while isConnectedCarrier == true must emit zero .tlsHandshaking events")

        // Part 3: Re-sighting after recovery on the SAME address on one long-lived bridged
        // RustTunnelSession: stranger B on sharedPort -> paired A recovers on sharedPort
        // (clearing spl-transport's unknown_journals entry and pruning reportedUnknownJournals)
        // -> stranger B answers again on sharedPort -> MUST deliver TWO sightings of bundleB.
        let bundleB = try TestLocalSPLPeer.makeCertBundle()
        let peerB1 = TestLocalSPLPeer(bundle: bundleB) { _, _, _, _ in
            .raw(Data("HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n".utf8))
        }
        let sharedPort = try await peerB1.start()
        defer { peerB1.stop() }

        let reSightings = OSAllocatedUnfairLock(initialState: [UnknownJournalSighting]())
        let bridged = RustTunnelSession(
            pairing: TestLocalSPLPeer.makeStoredPairing(bundle: bundle, directPort: Int(peerPort)),
            policy: sessionPolicy,
            refusalLedger: HandshakeRefusalLedger(credential: bundle.clientFingerprint, store: EphemeralRefusalStore()),
            unknownJournalObserver: { s in reSightings.withLock { $0.append(s) } }
        )
        _ = try await bridged.connect(endpoints: [.lan(host: "127.0.0.1", port: Int(peerPort), scope: "loopback")])
        // 1st stranger sighting on sharedPort
        _ = try? await bridged.reconnectInPlace(endpoints: [.lan(host: "127.0.0.1", port: Int(sharedPort), scope: "lan")], preferredEndpoint: nil)
        #expect(reSightings.withLock { $0.filter { $0.claimedJournalID == bundleB.instanceID }.count } == 1)

        // Paired journal A takes over sharedPort -> recovery clears spl-transport unknown_journals
        // and prunes reportedUnknownJournals for sharedPort.
        peerB1.stop()
        try await Task.sleep(for: .milliseconds(100))
        let peerAOnShared = TestLocalSPLPeer(bundle: bundle) { _, _, _, _ in
            .raw(Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok".utf8))
        }
        _ = try await peerAOnShared.start(port: sharedPort)
        defer { peerAOnShared.stop() }
        _ = try await bridged.reconnectInPlace(endpoints: [.lan(host: "127.0.0.1", port: Int(sharedPort), scope: "lan")], preferredEndpoint: nil)

        // Stranger B answers again on sharedPort -> 2nd sighting MUST be surfaced!
        peerAOnShared.stop()
        try await Task.sleep(for: .milliseconds(100))
        let peerB2 = TestLocalSPLPeer(bundle: bundleB) { _, _, _, _ in
            .raw(Data("HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n".utf8))
        }
        _ = try await peerB2.start(port: sharedPort)
        defer { peerB2.stop() }
        _ = try? await bridged.reconnectInPlace(endpoints: [.lan(host: "127.0.0.1", port: Int(sharedPort), scope: "lan")], preferredEndpoint: nil)
        #expect(reSightings.withLock { $0.filter { $0.claimedJournalID == bundleB.instanceID }.count } == 2)
        await bridged.disconnect()
    }

    @Test func decodeBufferSkippingExactBypassesDecoderOnExactMatchAndFreesOnce() throws {
        struct NeverDecodable: Decodable {
            init(from decoder: any Decoder) throws {
                Issue.record("JSONDecoder must not run on exact empty-payload match")
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "unexpected decode"))
            }
        }
        struct EmptyEvents: Decodable, Equatable {
            let events: [String]
        }

        let empty: StaticString = #"{"ok":true,"value":{"events":[]}}"#

        func run<T: Decodable>(
            _ text: String?,
            lengthOverride: Int? = nil,
            as type: T.Type
        ) -> (Result<T?, Error>, Int) {
            var frees = 0
            let result: Result<T?, Error>
            if let text {
                let bytes = Array(text.utf8)
                let allocated = UnsafeMutablePointer<UInt8>.allocate(capacity: max(1, bytes.count))
                if !bytes.isEmpty {
                    allocated.initialize(from: bytes, count: bytes.count)
                }
                defer { allocated.deallocate() }
                result = Result {
                    try SPLFFI.decodeBufferSkippingExact(
                        pointer: allocated,
                        length: lengthOverride ?? bytes.count,
                        emptyPayload: empty,
                        as: type,
                        free: { frees += 1 }
                    )
                }
            } else {
                result = Result {
                    try SPLFFI.decodeBufferSkippingExact(
                        pointer: nil,
                        length: lengthOverride ?? 0,
                        emptyPayload: empty,
                        as: type,
                        free: { frees += 1 }
                    )
                }
            }
            return (result, frees)
        }

        // Exact match skips JSONDecoder and frees once.
        let (exactRes, exactFrees) = run(#"{"ok":true,"value":{"events":[]}}"#, as: NeverDecodable.self)
        #expect(exactFrees == 1)
        #expect(try exactRes.get() == nil)

        // Spaced valid empty JSON does NOT skip; it decodes normally and frees once.
        let (spacedRes, spacedFrees) = run(#"{"ok": true, "value": {"events": []}}"#, as: EmptyEvents.self)
        #expect(spacedFrees == 1)
        #expect(try spacedRes.get() == EmptyEvents(events: []))

        // Non-matching valid JSON decodes and frees once.
        let (valueRes, valueFrees) = run(#"{"ok":true,"value":42}"#, as: Int.self)
        #expect(valueFrees == 1)
        #expect(try valueRes.get() == 42)

        // Same-length differing payload does NOT skip and throws decode error.
        let sameLen = #"{"ok":true,"value":{"eventx":[]}}"#
        #expect(sameLen.utf8.count == #"{"ok":true,"value":{"events":[]}}"#.utf8.count)
        let (diffRes, diffFrees) = run(sameLen, as: EmptyEvents.self)
        #expect(diffFrees == 1)
        if case .failure(let err as FFIAbiError) = diffRes {
            #expect(err.code == "decode")
        } else {
            Issue.record("expected decode error for same-length differing payload")
        }

        // Error envelope surfaces its ABI error code and frees once.
        let (errRes, errFrees) = run(#"{"ok":false,"error":{"code":"not_found","message":"missing"}}"#, as: Int.self)
        #expect(errFrees == 1)
        if case .failure(let err as FFIAbiError) = errRes {
            #expect(err.code == "not_found")
        } else {
            Issue.record("expected not_found FFIAbiError")
        }

        // Incomplete envelope throws decode and frees once.
        let (incRes, incFrees) = run(#"{"ok":true}"#, as: Int.self)
        #expect(incFrees == 1)
        if case .failure(let err as FFIAbiError) = incRes {
            #expect(err.code == "decode")
        } else {
            Issue.record("expected decode error for incomplete envelope")
        }

        // Nil pointer, zero length, and negative length all throw empty_response and free once.
        for (payload, len): (String?, Int?) in [(nil, 0), ("", 0), ("abc", 0), ("abc", -1)] {
            let (emptyRes, emptyFrees) = run(payload, lengthOverride: len, as: Int.self)
            #expect(emptyFrees == 1)
            if case .failure(let err as FFIAbiError) = emptyRes {
                #expect(err.code == "empty_response")
            } else {
                Issue.record("expected empty_response for payload=\(String(describing: payload)) len=\(String(describing: len))")
            }
        }
    }

    @Test func liveIdleSessionPollEventsMatchesEmptyPayloadContract() async throws {
        struct NeverDecodable: Decodable {
            init(from decoder: any Decoder) throws {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "unexpected decode"))
            }
        }
        struct Created: Decodable { let session_id: UInt64 }

        let bundle = try TestLocalSPLPeer.makeCertBundle()
        let pairing = TestLocalSPLPeer.makeStoredPairing(bundle: bundle, directPort: 7657)
        let policy = await SPLTunnelTransport.sessionPolicy
        let req = try RustTunnelSession.buildSessionCreateRequest(
            pairing: pairing,
            candidates: [.lan(host: "127.0.0.1", port: 7657, scope: "loopback")],
            preferredEndpoint: nil,
            policy: policy,
            keepaliveInterval: policy.keepalive.interval,
            initialRefusals: nil,
            nowUnixMs: nil
        )
        let created = try SPLFFI.callSync(req, as: Created.self) { ptr, len in
            spl_session_create(ptr, len)
        }
        defer { spl_bytes_free(spl_session_destroy(created.session_id)) }

        let polled: NeverDecodable? = try SPLFFI.callSyncScalarSkippingExact(
            emptyPayload: RustTunnelSession.emptyPollEventsPayload,
            as: NeverDecodable.self
        ) {
            spl_session_poll_events(created.session_id, 64)
        }
        #expect(polled == nil)
    }

    @Test func liveSessionWaitEventsHandlesTimeoutShutdownAndClosed() async throws {
        struct Created: Decodable { let session_id: UInt64 }
        struct WaitBatch: Decodable, Sendable {
            let events: [FFISessionEvent]
            let closed: Bool
        }
        let bundle = try TestLocalSPLPeer.makeCertBundle()
        let pairing = TestLocalSPLPeer.makeStoredPairing(bundle: bundle, directPort: 7657)
        let policy = await SPLTunnelTransport.sessionPolicy
        let req = try RustTunnelSession.buildSessionCreateRequest(
            pairing: pairing,
            candidates: [.lan(host: "127.0.0.1", port: 7657, scope: "loopback")],
            preferredEndpoint: nil,
            policy: policy,
            keepaliveInterval: policy.keepalive.interval,
            initialRefusals: nil,
            nowUnixMs: nil
        )
        let created = try SPLFFI.callSync(req, as: Created.self) { ptr, len in
            spl_session_create(ptr, len)
        }
        let sid = created.session_id
        defer { spl_bytes_free(spl_session_destroy(sid)) }

        let timedOut = try await SPLFFI.callAsyncScalar(as: WaitBatch.self) {
            spl_session_wait_events(sid, 64, 50)
        }
        #expect(timedOut.events.isEmpty)
        #expect(!timedOut.closed)

        let waiter = Task {
            try await SPLFFI.callAsyncScalar(as: WaitBatch.self) {
                spl_session_wait_events(sid, 64, .max)
            }
        }
        try await Task.sleep(for: .milliseconds(30))
        spl_bytes_free(spl_session_shutdown(sid))
        let woke = try await waiter.value
        #expect(woke.closed)

        let afterShutdown = try await SPLFFI.callAsyncScalar(as: WaitBatch.self) {
            spl_session_wait_events(sid, 64, 5_000)
        }
        #expect(afterShutdown.closed)
        #expect(afterShutdown.events.isEmpty)

        do {
            _ = try await SPLFFI.callAsyncScalar(as: WaitBatch.self) {
                spl_session_wait_events(999_999_993, 4, 10)
            }
            Issue.record("expected not_found for unknown session id")
        } catch let error as FFIAbiError {
            #expect(error.code == "not_found")
        }
    }

    @Test func blockingEventPumpSurfacesDropAndConcurrentDisconnectCompletesCleanly() async throws {
        let bundle = try TestLocalSPLPeer.makeCertBundle()
        let peer = TestLocalSPLPeer(bundle: bundle) { _, _, _, _ in
            .raw(Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok".utf8))
        }
        let peerPort = try await peer.start()
        defer { peer.stop() }

        let sessionPolicy = await SPLTunnelTransport.sessionPolicy
        let session = RustTunnelSession(
            pairing: TestLocalSPLPeer.makeStoredPairing(bundle: bundle, directPort: Int(peerPort)),
            policy: sessionPolicy,
            refusalLedger: HandshakeRefusalLedger(credential: bundle.clientFingerprint, store: EphemeralRefusalStore()),
            unknownJournalObserver: { _ in }
        )

        let sawDrop = OSAllocatedUnfairLock(initialState: false)
        let stateTask = Task {
            for await state in session.stateUpdates {
                if case .failed(.inboundClosed) = state {
                    sawDrop.withLock { $0 = true }
                }
            }
        }
        defer { stateTask.cancel() }

        _ = try await session.connect(endpoints: [.lan(host: "127.0.0.1", port: Int(peerPort), scope: "loopback")])
        let sid = try #require(await session.activeSessionIDForTesting)
        peer.dropAllCarriers()
        for _ in 0..<40 where !sawDrop.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(sawDrop.withLock { $0 })

        // Reconnect and race two concurrent disconnect() calls while wait_events is blocked on UInt64.max.
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await session.disconnect() }
            group.addTask { await session.disconnect() }
        }
        #expect(await session.activeSessionIDForTesting == nil)
        do {
            _ = try await SPLFFI.callAsyncScalar(as: FFIWaitEventsResponse.self) {
                spl_session_wait_events(sid, 4, 10)
            }
            Issue.record("expected destroyed session id after concurrent disconnect")
        } catch let error as FFIAbiError {
            #expect(error.code == "not_found")
        }
    }

    @Test func applyWaitBatchDrainsClosedNonEmptyAndReconnectFencesSuspendedRefusal() async throws {
        final class GatedRefusalStore: HandshakeRefusalStore, @unchecked Sendable {
            let enteredSave = DispatchSemaphore(value: 0)
            let releaseSave = DispatchSemaphore(value: 0)
            private let lock = NSLock()
            private var saved: HandshakeRefusalRecord?
            private var armed = false

            func arm() { lock.withLock { armed = true } }
            func loadRefusalRecord(credential: String) throws -> HandshakeRefusalRecord? {
                lock.withLock { saved }
            }
            func saveRefusalRecord(_ record: HandshakeRefusalRecord, credential: String) throws {
                let shouldBlock = lock.withLock {
                    saved = record
                    return armed
                }
                if shouldBlock {
                    enteredSave.signal()
                    _ = releaseSave.wait(timeout: .now() + .seconds(5))
                }
            }
        }

        let bundle = try TestLocalSPLPeer.makeCertBundle()
        let peer = TestLocalSPLPeer(bundle: bundle) { _, _, _, _ in
            .raw(Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok".utf8))
        }
        let peerPort = try await peer.start()
        defer { peer.stop() }

        let store = GatedRefusalStore()
        let sightings = OSAllocatedUnfairLock(initialState: [UnknownJournalSighting]())
        let policy = await SPLTunnelTransport.sessionPolicy
        let session = RustTunnelSession(
            pairing: TestLocalSPLPeer.makeStoredPairing(bundle: bundle, directPort: Int(peerPort)),
            policy: policy,
            refusalLedger: HandshakeRefusalLedger(credential: bundle.clientFingerprint, store: store),
            unknownJournalObserver: { s in sightings.withLock { $0.append(s) } },
            autoStartEventPump: false
        )
        defer { Task { await session.disconnect() } }

        let endpoint = TransportEndpoint.lan(host: "127.0.0.1", port: Int(peerPort), scope: "loopback")
        _ = try await session.connect(endpoints: [endpoint])
        let sid = try #require(await session.activeSessionIDForTesting)

        let closedNonEmpty = try JSONDecoder().decode(
            FFIWaitEventsResponse.self,
            from: Data(#"{"events":[{"type":"unknown_journal","address":"127.0.0.1:9","jid":"01984d90-3210-7143-b97e-201a446a1661"}],"closed":true}"#.utf8)
        )
        #expect(await session.applyWaitBatch(closedNonEmpty, sessionID: sid) == true)
        #expect(sightings.withLock { $0.count } == 1)

        let closedEmpty = try JSONDecoder().decode(
            FFIWaitEventsResponse.self,
            from: Data(#"{"events":[],"closed":true}"#.utf8)
        )
        #expect(await session.applyWaitBatch(closedEmpty, sessionID: sid) == false)

        // Start reconnectInPlace so it clears the pre-reconnect refusals.stop() check,
        // then block applyWaitBatch inside refusals.record(.accessDenied) before
        // spl_session_request_reconnect so reconnectInPlace actually hits
        // waitForInFlightPumpBatches() and surfaces pendingPumpStop.
        let denialBatch = try JSONDecoder().decode(
            FFIWaitEventsResponse.self,
            from: Data(#"{"events":[{"type":"state_changed","connected":false,"terminal_reason":"tls_access_denied"}],"closed":false}"#.utf8)
        )
        let enteredFence = DispatchSemaphore(value: 0)
        let batchTaskBox = OSAllocatedUnfairLock<Task<Bool, Never>?>(initialState: nil)
        let enteredSaveBox = OSAllocatedUnfairLock(initialState: false)
        defer { store.releaseSave.signal() }
        await session.setReconnectHooksForTesting(
            beforeReconnectRequest: {
                store.arm()
                let task = Task {
                    await session.applyWaitBatch(denialBatch, sessionID: sid)
                }
                batchTaskBox.withLock { $0 = task }
                let entered = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                    DispatchQueue.global().async {
                        continuation.resume(returning: store.enteredSave.wait(timeout: .now() + .seconds(2)) == .success)
                    }
                }
                enteredSaveBox.withLock { $0 = entered }
            },
            onWaitForInFlightPumpBatches: {
                enteredFence.signal()
            }
        )

        let reconnectTask = Task<Void, any Error> {
            _ = try await session.reconnectInPlace(endpoints: [endpoint], preferredEndpoint: endpoint)
        }
        let fenced = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            DispatchQueue.global().async {
                continuation.resume(returning: enteredFence.wait(timeout: .now() + .seconds(5)) == .success)
            }
        }
        store.releaseSave.signal()
        try #require(enteredSaveBox.withLock { $0 })
        try #require(fenced)
        if let batchTask = batchTaskBox.withLock({ $0 }) {
            _ = await batchTask.value
        }

        do {
            try await reconnectTask.value
            Issue.record("expected reconnectInPlace to surface SessionError.revoked")
        } catch let error as SessionError {
            #expect(error == .revoked)
        }
    }

    @Test func initialRefusalsEncodeAndSeedRustSessionOnConnect() async throws {
        struct StatusRefusals: Decodable {
            struct Refusals: Decodable {
                let refusals: UInt32
                let last_counted_unix_ms: Int64?
                let stop: String?
            }
            let refusals: Refusals
        }
        func unusedLoopbackPort() throws -> Int {
            let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            try #require(fd >= 0)
            defer { Darwin.close(fd) }
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = 0
            addr.sin_addr.s_addr = inet_addr("127.0.0.1")
            let rc = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            try #require(rc == 0)
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.getsockname(fd, $0, &len)
                }
            }
            return Int(UInt16(bigEndian: addr.sin_port))
        }

        let bundle = try TestLocalSPLPeer.makeCertBundle()
        let closedPort = try unusedLoopbackPort()
        let pairing = TestLocalSPLPeer.makeStoredPairing(bundle: bundle, directPort: closedPort)
        let policy = await SPLTunnelTransport.sessionPolicy
        let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
        let nowMs = Int64(fixedNow.timeIntervalSince1970 * 1000.0)

        // 1. Serialization: nil omitted; populated encodes stop variants and millisecond timestamps.
        let omitted = try RustTunnelSession.buildSessionCreateRequest(
            pairing: pairing,
            candidates: [.lan(host: "127.0.0.1", port: closedPort, scope: "loopback")],
            preferredEndpoint: nil,
            policy: policy,
            keepaliveInterval: policy.keepalive.interval,
            initialRefusals: nil,
            nowUnixMs: nil
        )
        let omittedJSON = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(omitted)) as! [String: Any]
        #expect(omittedJSON["initial_refusals"] == nil)
        #expect(omittedJSON["now_unix_ms"] == nil)

        for (stop, expectedWire): (HandshakeStop?, String?) in [
            (nil, nil),
            (.accessDenied, "tls_access_denied"),
            (.refusalsExhausted, "refusals_exhausted"),
        ] {
            let record = HandshakeRefusalRecord(refusals: 4, lastCountedAt: fixedNow.addingTimeInterval(-60), stop: stop)
            let seededReq = try RustTunnelSession.buildSessionCreateRequest(
                pairing: pairing,
                candidates: [.lan(host: "127.0.0.1", port: closedPort, scope: "loopback")],
                preferredEndpoint: nil,
                policy: policy,
                keepaliveInterval: policy.keepalive.interval,
                initialRefusals: record,
                nowUnixMs: nowMs
            )
            let json = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(seededReq)) as! [String: Any]
            #expect(json["now_unix_ms"] as? Int64 == nowMs)
            let initRef = try #require(json["initial_refusals"] as? [String: Any])
            #expect(initRef["refusals"] as? Int == 4)
            #expect(initRef["last_counted_unix_ms"] as? Int64 == nowMs - 60_000)
            #expect(initRef["stop"] as? String == expectedWire)
        }

        // 2. Real RustTunnelSession.connect seeds Rust RefusalTracker from the ledger's wall clock.
        let seededStore = EphemeralRefusalStore()
        try seededStore.saveRefusalRecord(
            HandshakeRefusalRecord(refusals: 4, lastCountedAt: fixedNow.addingTimeInterval(-60), stop: nil),
            credential: bundle.clientFingerprint
        )
        let seededLedger = HandshakeRefusalLedger(
            credential: bundle.clientFingerprint,
            store: seededStore,
            clock: .init(wall: { fixedNow }, monotonic: { .now })
        )
        let seededSession = RustTunnelSession(
            pairing: pairing,
            policy: policy,
            refusalLedger: seededLedger,
            unknownJournalObserver: { _ in }
        )
        _ = try? await seededSession.connect(endpoints: [.lan(host: "127.0.0.1", port: closedPort, scope: "loopback")])
        let seededSid = try #require(await seededSession.activeSessionIDForTesting)
        let seededStatus = try SPLFFI.callSyncScalar(as: StatusRefusals.self) {
            spl_session_status(seededSid, nowMs)
        }
        #expect(seededStatus.refusals.refusals == 4)
        #expect(seededStatus.refusals.stop == nil)
        let reportedLast = try #require(seededStatus.refusals.last_counted_unix_ms)
        #expect(abs(reportedLast - (nowMs - 60_000)) <= 1_000)
        await seededSession.disconnect()

        // 3. Fresh ledger seeds 0 refusals and nil last_counted_unix_ms.
        let freshSession = RustTunnelSession(
            pairing: pairing,
            policy: policy,
            refusalLedger: HandshakeRefusalLedger(credential: bundle.clientFingerprint, store: EphemeralRefusalStore()),
            unknownJournalObserver: { _ in }
        )
        _ = try? await freshSession.connect(endpoints: [.lan(host: "127.0.0.1", port: closedPort, scope: "loopback")])
        let freshSid = try #require(await freshSession.activeSessionIDForTesting)
        let freshStatus = try SPLFFI.callSyncScalar(as: StatusRefusals.self) {
            spl_session_status(freshSid, nowMs)
        }
        #expect(freshStatus.refusals.refusals == 0)
        #expect(freshStatus.refusals.stop == nil)
        #expect(freshStatus.refusals.last_counted_unix_ms == nil)
        await freshSession.disconnect()
    }

    @Test func connectSnapshotsRefusalsAfterPriorSessionTeardown() async throws {
        struct AnyStatus: Decodable {}
        final class PostTeardownStopStore: HandshakeRefusalStore, @unchecked Sendable {
            private let watchedSid = OSAllocatedUnfairLock<UInt64?>(initialState: nil)
            func watch(_ sid: UInt64) { watchedSid.withLock { $0 = sid } }
            func loadRefusalRecord(credential: String) throws -> HandshakeRefusalRecord? {
                guard let sid = watchedSid.withLock({ $0 }) else { return nil }
                do {
                    _ = try SPLFFI.callSyncScalar(as: AnyStatus.self) { spl_session_status(sid, 0) }
                    return nil
                } catch let err as FFIAbiError where err.code == "not_found" {
                    return HandshakeRefusalRecord(refusals: 0, lastCountedAt: nil, stop: .accessDenied)
                }
            }
            func saveRefusalRecord(_ record: HandshakeRefusalRecord, credential: String) throws {}
        }

        let bundle = try TestLocalSPLPeer.makeCertBundle()
        let firstPeer = TestLocalSPLPeer(bundle: bundle) { _, _, _, _ in
            .raw(Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok".utf8))
        }
        let firstPort = try await firstPeer.start()
        defer { firstPeer.stop() }

        let secondPeer = TestLocalSPLPeer(bundle: bundle) { _, _, _, _ in
            .raw(Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok".utf8))
        }
        let secondPort = try await secondPeer.start()
        defer { secondPeer.stop() }

        let store = PostTeardownStopStore()
        let session = RustTunnelSession(
            pairing: TestLocalSPLPeer.makeStoredPairing(bundle: bundle, directPort: Int(firstPort)),
            policy: await SPLTunnelTransport.sessionPolicy,
            refusalLedger: HandshakeRefusalLedger(credential: bundle.clientFingerprint, store: store),
            unknownJournalObserver: { _ in }
        )
        _ = try await session.connect(endpoints: [.lan(host: "127.0.0.1", port: Int(firstPort), scope: "loopback")])
        let priorSid = try #require(await session.activeSessionIDForTesting)
        store.watch(priorSid)

        do {
            _ = try await session.connect(endpoints: [.lan(host: "127.0.0.1", port: Int(secondPort), scope: "loopback")])
            Issue.record("expected connect() to stop after prior session teardown revealed .accessDenied")
        } catch let error as SessionError {
            #expect(error == .revoked)
        }
        #expect(await session.activeSessionIDForTesting == nil)
        #expect(secondPeer.acceptedCarriers == 0)
        await session.disconnect()
    }

    @Test func refusalsExhaustedWireSurfacesPersistStopAndPreserveAccessDenied() async throws {
        let bundle = try TestLocalSPLPeer.makeCertBundle()
        let peer = TestLocalSPLPeer(bundle: bundle) { _, _, _, _ in
            .raw(Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok".utf8))
        }
        let peerPort = try await peer.start()
        defer { peer.stop() }
        let directEP = TransportEndpoint.lan(host: "127.0.0.1", port: Int(peerPort), scope: "loopback")
        let policy = await SPLTunnelTransport.sessionPolicy
        let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)

        // 1. applyPolledEvent persists .refusalsExhausted even with only 1 refusal inside spacing window.
        let pollStore = EphemeralRefusalStore()
        try pollStore.saveRefusalRecord(
            HandshakeRefusalRecord(refusals: 1, lastCountedAt: fixedNow.addingTimeInterval(-10), stop: nil),
            credential: bundle.clientFingerprint
        )
        let pollLedger = HandshakeRefusalLedger(
            credential: bundle.clientFingerprint,
            store: pollStore,
            clock: .init(wall: { fixedNow }, monotonic: { .now })
        )
        let pollSession = RustTunnelSession(
            pairing: TestLocalSPLPeer.makeStoredPairing(bundle: bundle, directPort: Int(peerPort)),
            policy: policy,
            refusalLedger: pollLedger,
            unknownJournalObserver: { _ in }
        )
        let terminalEvent = try JSONDecoder().decode(
            FFISessionEvent.self,
            from: Data(#"{"type":"state_changed","connected":false,"terminal_reason":"refusals_exhausted"}"#.utf8)
        )
        var drain = RustTunnelSession.DrainResult()
        await pollSession.applyPolledEvent(terminalEvent, allowDropSignal: true, reconcilePromotion: false, result: &drain)
        #expect(drain.stop == .refusalsExhausted)
        #expect(await pollLedger.stop() == .refusalsExhausted)
        let pollSaved = try #require(try pollStore.loadRefusalRecord(credential: bundle.clientFingerprint))
        #expect(pollSaved.stop == .refusalsExhausted)
        #expect(pollSaved.refusals >= HandshakeRefusalPolicy.refusalLimit)

        // 2. applyUpgradeResponse with stopped="refusals_exhausted" persists and shuts down
        //    even when drain.recordedRefused == true and ledger is below 7 inside spacing window.
        let upgStore = EphemeralRefusalStore()
        let upgLedger = HandshakeRefusalLedger(
            credential: bundle.clientFingerprint,
            store: upgStore,
            clock: .init(wall: { fixedNow }, monotonic: { .now })
        )
        let upgSession = RustTunnelSession(
            pairing: TestLocalSPLPeer.makeStoredPairing(bundle: bundle, directPort: Int(peerPort)),
            policy: policy,
            refusalLedger: upgLedger,
            unknownJournalObserver: { _ in }
        )
        _ = try await upgSession.connect(endpoints: [directEP])
        let sid = try #require(await upgSession.activeSessionIDForTesting)
        let bridge = try await upgSession.startLoopbackBridge(preferredPort: nil, onPeerStreamReset: nil)
        #expect(await upgLedger.record(.refused) == nil)
        let upgResp = try JSONDecoder().decode(
            FFIUpgradeResponse.self,
            from: Data(#"{"outcome":"refused","stopped":"refusals_exhausted"}"#.utf8)
        )
        let outcome = await upgSession.applyUpgradeResponse(
            upgResp,
            sessionID: sid,
            directEndpoints: [directEP],
            drain: RustTunnelSession.DrainResult(stop: nil, recordedRefused: true, recordedAccessDenied: false)
        )
        #expect(outcome == .stopped(.refusalsExhausted))
        #expect(await upgLedger.stop() == .refusalsExhausted)
        let upgSaved = try #require(try upgStore.loadRefusalRecord(credential: bundle.clientFingerprint))
        #expect(upgSaved.stop == .refusalsExhausted)
        #expect(upgSaved.refusals >= HandshakeRefusalPolicy.refusalLimit)
        let postStopResp = try? TestLocalSPLPeer.rawLoopbackHTTP(
            port: bridge.port,
            rawRequest: "GET /ping HTTP/1.1\r\nHost: 127.0.0.1:\(bridge.port)\r\nCookie: \(LoopbackCapability.process.cookieHeaderValue)\r\nConnection: close\r\n\r\n",
            timeoutSec: 2
        )
        #expect(!(postStopResp.map { String(decoding: $0, as: UTF8.self) } ?? "").hasPrefix("HTTP/1.1 200"))
        await upgSession.disconnect()

        // 3. Existing on-disk .accessDenied is preserved (never downgraded) by recordRefusalsExhausted().
        let deniedStore = EphemeralRefusalStore()
        try deniedStore.saveRefusalRecord(
            HandshakeRefusalRecord(refusals: 0, lastCountedAt: nil, stop: .accessDenied),
            credential: bundle.clientFingerprint
        )
        let deniedLedger = HandshakeRefusalLedger(credential: bundle.clientFingerprint, store: deniedStore)
        #expect(await deniedLedger.recordRefusalsExhausted() == .accessDenied)
        #expect(await deniedLedger.stop() == .accessDenied)
        #expect(try deniedStore.loadRefusalRecord(credential: bundle.clientFingerprint)?.stop == .accessDenied)
    }
}

private actor FakeBridgedReconnectGeneration: TunnelGeneration {
    enum ReconnectOutcome: Sendable {
        case fail(SessionError)
        case blockThenFail(gate: AsyncGate, error: SessionError)
        case succeed(via: ConnectedVia, endpoint: TransportEndpoint, dropImmediatelyAfterReturn: Bool)
        case succeedWithMidReconnectStaleDrop(via: ConnectedVia, endpoint: TransportEndpoint)
    }

    nonisolated var stateUpdates: AsyncStream<TunnelState> { stateStream }
    nonisolated var connectionModeUpdates: AsyncStream<ConnectionMode?> { modeStream }

    private(set) var connectionMode: ConnectionMode?
    private(set) var reconnectCalls = 0
    private(set) var upgradeCalls = 0

    private let initialVia: ConnectedVia
    private var currentEndpoint: TransportEndpoint
    private var outcomes: [ReconnectOutcome] = []
    private let stateStream: AsyncStream<TunnelState>
    private let stateCont: AsyncStream<TunnelState>.Continuation
    private let modeStream: AsyncStream<ConnectionMode?>
    private let modeCont: AsyncStream<ConnectionMode?>.Continuation

    init(initialVia: ConnectedVia, initialEndpoint: TransportEndpoint) {
        self.initialVia = initialVia
        self.currentEndpoint = initialEndpoint
        let s = AsyncStream<TunnelState>.makeStream()
        self.stateStream = s.stream
        self.stateCont = s.continuation
        let m = AsyncStream<ConnectionMode?>.makeStream()
        self.modeStream = m.stream
        self.modeCont = m.continuation
    }

    func enqueueReconnectOutcomes(_ items: [ReconnectOutcome]) {
        outcomes.append(contentsOf: items)
    }

    func emitDrop(_ error: SessionError) {
        stateCont.yield(.failed(error))
    }

    func connect(endpoints: [TransportEndpoint]) async throws -> ConnectedVia {
        try await connect(endpoints: endpoints, preferredEndpoint: nil)
    }

    func connect(endpoints: [TransportEndpoint], preferredEndpoint: TransportEndpoint?) async throws -> ConnectedVia {
        let mode: ConnectionMode = currentEndpoint.isDirect ? .plDirect : .plViaSpl
        connectionMode = mode
        modeCont.yield(mode)
        stateCont.yield(.connected(via: initialVia))
        return initialVia
    }

    func reconnectInPlace(
        endpoints: [TransportEndpoint],
        preferredEndpoint: TransportEndpoint?
    ) async throws -> (via: ConnectedVia, endpoint: TransportEndpoint?) {
        reconnectCalls += 1
        guard !outcomes.isEmpty else {
            throw SessionError.unreachable
        }
        let next = outcomes.removeFirst()
        switch next {
        case .fail(let error):
            throw error
        case .blockThenFail(let gate, let error):
            await gate.enterAndWait()
            throw error
        case .succeed(let via, let endpoint, let dropImmediatelyAfterReturn):
            currentEndpoint = endpoint
            let mode: ConnectionMode = endpoint.isDirect ? .plDirect : .plViaSpl
            connectionMode = mode
            modeCont.yield(mode)
            stateCont.yield(.connected(via: via))
            if dropImmediatelyAfterReturn {
                // Schedule drop immediately after `.connected` to race `runRedrive` unwinding.
                stateCont.yield(.failed(.unreachable))
            }
            return (via: via, endpoint: endpoint)
        case .succeedWithMidReconnectStaleDrop(let via, let endpoint):
            // Yield stale pre-reconnect `.failed` then `.connected` with ZERO sleep so this
            // exercises the fast-completion race where `reconnectInPlace` returns before
            // `TunnelSupervisor.stateTask` drains the FIFO `stateUpdates` stream.
            stateCont.yield(.failed(.unreachable))
            currentEndpoint = endpoint
            let mode: ConnectionMode = endpoint.isDirect ? .plDirect : .plViaSpl
            connectionMode = mode
            modeCont.yield(mode)
            stateCont.yield(.connected(via: via))
            return (via: via, endpoint: endpoint)
        }
    }

    func connectedEndpoint() async -> TransportEndpoint? { currentEndpoint }
    func inboundActivitySnapshot() async -> UInt64 { 0 }
    func isTransferring(quiet: Duration, pendingLimit: Duration) async -> Bool { false }
    func setKeepaliveInterval(_ interval: Duration) async {}
    func startLoopbackBridge(preferredPort: UInt16?, onPeerStreamReset: PeerStreamResetObserver?) async throws -> LoopbackBinding {
        LoopbackBinding(port: 1, fallback: nil)
    }
    func stopLoopbackBridge() async {}
    func upgradeInPlace(directEndpoints: [TransportEndpoint]) async throws -> InPlaceUpgradeOutcome {
        upgradeCalls += 1
        return .unreachable
    }
    func disconnect() async {
        stateCont.finish()
        modeCont.finish()
    }
}

private actor AsyncGate {
    private var entered = false
    private var released = false
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func enterAndWait() async {
        entered = true
        if released { return }
        await withCheckedContinuation { cont in
            if released {
                cont.resume()
            } else {
                releaseWaiters.append(cont)
            }
        }
    }

    func waitUntilEntered(timeout: Duration) async throws {
        let deadline = ContinuousClock.now + timeout
        while !entered {
            guard ContinuousClock.now < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func release() {
        released = true
        let rw = releaseWaiters
        releaseWaiters.removeAll()
        for w in rw { w.resume() }
    }
}
