// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import MacTestSupport
@testable import SolstoneSPL
import Testing
@testable import solstone

@Suite("macOS Relay Token 410 Home-Renewal Recovery Tests")
struct MacRelayToken410RecoveryTests {
    private static let baseUnix: Int64 = 1_800_000_000
    private static let sixtyDays: Int64 = 60 * 86_400

    private static func makeV2Token(
        instanceID: String = "instance-1",
        iat: Int64 = baseUnix,
        exp: Int64 = baseUnix + sixtyDays,
        ver: Int? = 2,
        extraClaims: [String: Any] = [:]
    ) -> String {
        var claims: [String: Any] = [
            "iss": "sol-relay",
            "sub": "instance:\(instanceID)",
            "aud": "spl-relay",
            "scope": "session.dial",
            "instance_id": instanceID,
            "iat": iat,
            "exp": exp,
            "jti": "jti-\(iat)-\(exp)"
        ]
        if let ver {
            claims["ver"] = ver
        }
        for (k, v) in extraClaims {
            claims[k] = v
        }
        return JournalRelayAccessTests.makeJWT(claims: claims)
    }

    private static func makeLegacyV1Token(
        instanceID: String = "instance-1",
        iat: Int64 = baseUnix,
        exp: Int64 = baseUnix + sixtyDays
    ) -> String {
        let claims: [String: Any] = [
            "iss": "sol-relay",
            "sub": "device:dev-1",
            "aud": "spl-relay",
            "scope": "session.dial",
            "instance_id": instanceID,
            "device_fp": "sha256:" + String(repeating: "a", count: 64),
            "iat": iat,
            "exp": exp,
            "jti": "legacy-jti-\(iat)"
        ]
        return JournalRelayAccessTests.makeJWT(claims: claims)
    }

    private static func rfc3339(_ unix: Int64) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: Date(timeIntervalSince1970: Double(unix)))
    }

    private static func makeReadyBody(
        relayOrigin: String = "https://relay.example",
        instanceID: String = "instance-1",
        token: String,
        expiresAt: String
    ) -> String {
        let dict: [String: Any] = [
            "protocol_version": 2,
            "status": "ready",
            "relay_origin": relayOrigin,
            "instance_id": instanceID,
            "device_token": token,
            "expires_at": expiresAt
        ]
        let data = try! JSONSerialization.data(withJSONObject: dict)
        return String(decoding: data, as: UTF8.self)
    }

    private static func makeTestSession(store: ObserverURLProtocolStore) -> URLSession {
        URLSession(configuration: observerURLProtocolConfiguration(store: store))
    }

    private actor RecordedRequests {
        private(set) var requests: [URLRequest] = []
        func record(_ request: URLRequest) {
            requests.append(request)
        }
    }

    private final class AtomicCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func next() -> Int {
            lock.withLock {
                value += 1
                return value
            }
        }
        var current: Int { lock.withLock { value } }
    }

    // MARK: - AC-M1: Single-request 410, 200, legacy v1, wss://, and negative guards

    @Test("410 returns renewFromHome in one request for both v2 and legacy v1 tokens")
    func test410RenewFromHomeForV2AndLegacyV1() async {
        let now = Date(timeIntervalSince1970: Double(Self.baseUnix + 65 * 86_400))
        let v2Pairing = pairing(
            instanceID: "inst-410",
            deviceToken: Self.makeV2Token(instanceID: "inst-410"),
            relayEndpoint: "https://relay.example/base"
        )
        let v1Pairing = pairing(
            instanceID: "inst-410",
            deviceToken: Self.makeLegacyV1Token(instanceID: "inst-410"),
            relayEndpoint: "wss://relay.example:443/base/"
        )

        for candidatePairing in [v2Pairing, v1Pairing] {
            let recorded = RecordedRequests()
            let refresher = MacRelayTokenRefresher(send: { request in
                await recorded.record(request)
                return (410, Data(#"{"error":"renew from home"}"#.utf8))
            })

            let outcome = await refresher.refreshNow(pairing: candidatePairing, now: now)
            #expect(outcome == .renewFromHome(candidatePairing))
            let requests = await recorded.requests
            #expect(requests.count == 1)
            #expect(requests[0].url?.absoluteString == "https://relay.example/base/token/refresh")
            #expect(requests[0].httpMethod == "POST")
            #expect(requests[0].value(forHTTPHeaderField: "User-Agent") == "spl")
        }
    }

    @Test("200 v2 refresh succeeds in one request and preserves relayEndpoint base path")
    func test200V2PreservesEndpointAndRejectsInvalidResponses() async {
        let nowUnix = Self.baseUnix + 50 * 86_400
        let now = Date(timeIntervalSince1970: Double(nowUnix))
        let newExp = nowUnix + Self.sixtyDays
        let freshToken = Self.makeV2Token(instanceID: "inst-200", iat: nowUnix, exp: newExp)
        let freshExp = Self.rfc3339(newExp)
        let currentPairing = pairing(
            instanceID: "inst-200",
            deviceToken: Self.makeV2Token(instanceID: "inst-200"),
            relayEndpoint: "wss://relay.example/custom/prefix/"
        )

        let recorded = RecordedRequests()
        let refresher = MacRelayTokenRefresher(send: { request in
            await recorded.record(request)
            let body = #"{"protocol_version":2,"device_token":"\#(freshToken)","expires_at":"\#(freshExp)"}"#
            return (200, Data(body.utf8))
        })

        let outcome = await refresher.refreshNow(pairing: currentPairing, now: now)
        guard case .refreshed(let updated) = outcome else {
            Issue.record("Expected .refreshed, got \(outcome)")
            return
        }
        #expect(updated.relayEndpoint == "wss://relay.example/custom/prefix/")
        #expect(updated.relayEnrollment == .enrolled(deviceToken: freshToken, expiresAt: freshExp))
        let requests = await recorded.requests
        #expect(requests.count == 1)
        #expect(requests[0].url?.absoluteString == "https://relay.example/custom/prefix/token/refresh")

        // Negative guards on 200 responses
        let legacyBody = #"{"device_token":"\#(Self.makeLegacyV1Token(instanceID: "inst-200", iat: nowUnix, exp: newExp))","expires_at":"\#(freshExp)"}"#
        let wrongInstanceToken = Self.makeV2Token(instanceID: "other-inst", iat: nowUnix, exp: newExp)
        let expiredToken = Self.makeV2Token(instanceID: "inst-200", iat: nowUnix - 100, exp: nowUnix - 1)
        let extraClaimToken = Self.makeV2Token(instanceID: "inst-200", iat: nowUnix, exp: newExp, extraClaims: ["extra": 1])
        let wrongExpString = Self.rfc3339(newExp + 60)

        let badResponses: [(Int, Data)] = [
            // v2 -> v1 downgrade
            (200, Data(legacyBody.utf8)),
            // wrong instance_id
            (200, Data(#"{"protocol_version":2,"device_token":"\#(wrongInstanceToken)","expires_at":"\#(freshExp)"}"#.utf8)),
            // already expired at injected now
            (200, Data(#"{"protocol_version":2,"device_token":"\#(expiredToken)","expires_at":"\#(Self.rfc3339(nowUnix - 1))"}"#.utf8)),
            // mismatched expires_at
            (200, Data(#"{"protocol_version":2,"device_token":"\#(freshToken)","expires_at":"\#(wrongExpString)"}"#.utf8)),
            // extra JWT claim
            (200, Data(#"{"protocol_version":2,"device_token":"\#(extraClaimToken)","expires_at":"\#(freshExp)"}"#.utf8)),
            // redirect status
            (302, Data()),
            // oversized body (> 64 KiB)
            (200, Data(repeating: 0x41, count: 65_537)),
        ]

        for (status, body) in badResponses {
            let badRefresher = MacRelayTokenRefresher(send: { _ in (status, body) })
            let badOutcome = await badRefresher.refreshNow(pairing: currentPairing, now: now)
            #expect(badOutcome == .transientFailure(currentPairing))
        }
    }

    @Test("Invalid endpoints and malformed tokens return transientFailure with zero HTTP calls")
    func testPreflightRejectsInvalidEndpointsAndTokensWithZeroCalls() async {
        let now = Date(timeIntervalSince1970: Double(Self.baseUnix + 100))
        let validToken = Self.makeV2Token(instanceID: "inst-preflight")
        let badEndpoints = [
            "http://relay.example",
            "ws://relay.example",
            "https://user:pass@relay.example",
            "https://relay.example?x=1",
            "https://relay.example#frag",
            "not a url"
        ]
        for endpoint in badEndpoints {
            let calls = AtomicCounter()
            let refresher = MacRelayTokenRefresher(send: { _ in
                _ = calls.next()
                return (410, Data())
            })
            let p = pairing(instanceID: "inst-preflight", deviceToken: validToken, relayEndpoint: endpoint)
            let outcome = await refresher.refreshNow(pairing: p, now: now)
            #expect(outcome == .transientFailure(p))
            #expect(calls.current == 0)
        }

        let badTokens = [
            "not-a-jwt",
            "a.b",
            Self.makeV2Token(instanceID: "inst-preflight", ver: 3),
            Self.makeV2Token(instanceID: "wrong-inst")
        ]
        for badToken in badTokens {
            let calls = AtomicCounter()
            let refresher = MacRelayTokenRefresher(send: { _ in
                _ = calls.next()
                return (410, Data())
            })
            let p = pairing(instanceID: "inst-preflight", deviceToken: badToken, relayEndpoint: "https://relay.example")
            let outcome = await refresher.refreshNow(pairing: p, now: now)
            #expect(outcome == .transientFailure(p))
            #expect(calls.current == 0)
        }
    }

    @Test("Refused vs transient HTTP status classification matches relay contract")
    func testAuthStatusClassification() async {
        let now = Date(timeIntervalSince1970: Double(Self.baseUnix + 100))
        let p = pairing(
            instanceID: "inst-auth",
            deviceToken: Self.makeV2Token(instanceID: "inst-auth"),
            relayEndpoint: "https://relay.example"
        )

        let refusedCases: [(Int, String)] = [
            (401, #"{"error":"unauthorized","reason":"expired"}"#),
            (403, #"{"error":"instance revoked"}"#)
        ]
        for (status, body) in refusedCases {
            let refresher = MacRelayTokenRefresher(send: { _ in (status, Data(body.utf8)) })
            #expect(await refresher.refreshNow(pairing: p, now: now) == .renewFromHome(p))
        }

        let transientCases: [(Int, String)] = [
            (401, #"{"error":"unauthorized","reason":"unknown_kid"}"#),
            (403, "<html>WAF forbidden</html>"),
            (503, #"{"error":"unavailable"}"#)
        ]
        for (status, body) in transientCases {
            let refresher = MacRelayTokenRefresher(send: { _ in (status, Data(body.utf8)) })
            #expect(await refresher.refreshNow(pairing: p, now: now) == .transientFailure(p))
        }

        let timeoutRefresher = MacRelayTokenRefresher(send: { _ in throw URLError(.timedOut) })
        #expect(await timeoutRefresher.refreshNow(pairing: p, now: now) == .transientFailure(p))
    }

    // MARK: - AC-M2: Day 59, Day 61-90, and Day 91+ cold-launch & proactive continuity

    @Test("Day 59 proactive 410 preserves relay continuity and refreshes via /api/relay/access")
    @MainActor
    func testDay59Proactive410KeepsRelayContinuity() async throws {
        let day59 = Self.baseUnix + 59 * 86_400
        let day59Date = Date(timeIntervalSince1970: Double(day59))
        let oldToken = Self.makeV2Token(instanceID: "inst-59", iat: Self.baseUnix, exp: Self.baseUnix + Self.sixtyDays)
        let newExp = day59 + Self.sixtyDays
        let freshToken = Self.makeV2Token(instanceID: "inst-59", iat: day59, exp: newExp)
        let freshExp = Self.rfc3339(newExp)

        let http = ObserverURLProtocolStore()
        http.registerRoute(
            path: "/app/network/api/relay/access",
            body: Self.makeReadyBody(instanceID: "inst-59", token: freshToken, expiresAt: freshExp)
        )
        http.registerRoute(path: "/app/network/api/clients/self", body: #"{"version":"0.9.0"}"#)
        http.registerRoute(path: "/app/network/local-endpoints", statusCode: 404, body: "{}")

        let stored = pairing(
            instanceID: "inst-59",
            deviceToken: oldToken,
            relayEndpoint: "https://relay.example"
        )
        let disk = PairingStore(pairing: stored)
        let refreshCalls = AtomicCounter()
        let macRefresher = MacRelayTokenRefresher(send: { _ in
            _ = refreshCalls.next()
            return (410, Data(#"{"error":"renew from home"}"#.utf8))
        })
        let refresher = TunnelDeviceTokenRefreshing.withOutcomes(
            refreshIfNeeded: { p, d in await macRefresher.refreshIfNeeded(pairing: p, now: d) },
            refreshNow: { p, d in await macRefresher.refreshNow(pairing: p, now: d) }
        )

        let relayTransport = FakeTunnelTransport(connection: .init(localPort: 28801, via: .relay))
        let upgradedTransport = FakeTunnelTransport(connection: .init(localPort: 28802, via: .relay))
        let owner = TunnelLifecycleOwner(
            credentialStore: PairingCredentialStore(store: disk),
            tokenRefresher: refresher,
            makeTransport: FakeTransportFactory([relayTransport, upgradedTransport]).make,
            pathMonitoringSource: NoopPathMonitoringSource(),
            probe: { _, _ in true },
            now: { day59Date },
            loopbackSession: Self.makeTestSession(store: http)
        )

        owner.start()
        try await waitUntil {
            disk.currentPairing?.relayEnrollment == .enrolled(deviceToken: freshToken, expiresAt: freshExp)
        }
        #expect(refreshCalls.current == 1)
        #expect(owner.relayAwaitingHomeRenewal == false)
        #expect(owner.dialableRelayHost == "relay.example")
        #expect(disk.deleteCount == 0)
        await owner.stop()
    }

    @Test("Day 61-90 and Day 91+ cold launches park after 2 and 1 refresh calls while preserving pairing")
    @MainActor
    func testDay61AndDay91ColdLaunchRefreshBudgets() async throws {
        let scenarios: [(daysElapsed: Int64, expectedRefreshCalls: Int)] = [
            (61, 2),
            (91, 1)
        ]

        for (daysElapsed, expectedRefreshCalls) in scenarios {
            let nowDate = Date(timeIntervalSince1970: Double(Self.baseUnix + daysElapsed * 86_400))
            let token = Self.makeV2Token(instanceID: "inst-\(daysElapsed)", iat: Self.baseUnix, exp: Self.baseUnix + Self.sixtyDays)
            let stored = pairing(
                instanceID: "inst-\(daysElapsed)",
                deviceToken: token,
                relayEndpoint: "https://relay.example",
                localEndpoints: [LocalEndpoint(host: "192.168.1.40", port: 9443, scope: "lan")]
            )
            let disk = PairingStore(pairing: stored)
            let refreshCalls = AtomicCounter()
            let macRefresher = MacRelayTokenRefresher(send: { _ in
                _ = refreshCalls.next()
                return (410, Data(#"{"error":"renew from home"}"#.utf8))
            })
            let refresher = TunnelDeviceTokenRefreshing.withOutcomes(
                refreshIfNeeded: { p, d in await macRefresher.refreshIfNeeded(pairing: p, now: d) },
                refreshNow: { p, d in await macRefresher.refreshNow(pairing: p, now: d) }
            )

            let initialRelayFail = FakeTunnelTransport(results: [.failure(SessionError.authRefreshRequired)])
            let singleShotLANFail = FakeTunnelTransport(results: [.failure(SessionError.unreachable)])
            let owner = TunnelLifecycleOwner(
                credentialStore: PairingCredentialStore(store: disk),
                tokenRefresher: refresher,
                makeTransport: FakeTransportFactory([initialRelayFail, singleShotLANFail]).make,
                pathMonitoringSource: NoopPathMonitoringSource(),
                probe: { _, _ in true },
                now: { nowDate }
            )

            owner.start()
            try await waitUntil {
                owner.relayAwaitingHomeRenewal && singleShotLANFail.disconnectCount == 1
            }
            #expect(refreshCalls.current == expectedRefreshCalls)
            #expect(disk.deleteCount == 0)
            #expect(owner.state == .connecting)
            #expect(owner.dialableRelayHost == "relay.example")
            await owner.stop()
        }
    }

    // MARK: - AC-M3: Real TunnelSupervisor single-shot parking & edge twins

    @Test("Real TunnelSupervisor single-shot parking stops after 1 LAN attempt (with negative control)")
    @MainActor
    func testRealTunnelSupervisorSingleShotParkingWithNegativeControl() async throws {
        let fastSleeper: @Sendable (Duration) async throws -> Void = { _ in
            try await Task.sleep(for: .milliseconds(15))
        }
        let stored = pairing(
            instanceID: "inst-sup",
            deviceToken: Self.makeV2Token(instanceID: "inst-sup"),
            relayEndpoint: "https://relay.example",
            localEndpoints: [LocalEndpoint(host: "192.168.1.50", port: 9443, scope: "lan")]
        )

        // Negative control: undisconnected real TunnelSupervisor launches child #2 promptly.
        let controlRecorder = ActualSupervisorRecorder(
            sessionErrors: [SessionError.unreachable, SessionError.unreachable, SessionError.unreachable],
            useActualSupervisor: true,
            sleeper: fastSleeper
        )
        let controlSupervisor = controlRecorder.make(
            pairing: stored,
            info: SPLRuntime.clientInfo,
            policy: SPLTunnelTransport.sessionPolicy
        )
        let lanOnlyCandidates = TransportEndpoint.candidates(for: stored).filter {
            if case .lan = $0 { return true }
            return false
        }
        let controlTask = Task {
            _ = try? await controlSupervisor.connect(endpoints: lanOnlyCandidates)
        }
        try await waitUntil { controlRecorder.children.count >= 2 }
        await controlSupervisor.disconnect()
        controlTask.cancel()

        // Actual owner behavior: reactive 410 -> single-shot LAN probe disconnects on .unavailable(.retrying) -> 1 child only.
        let disk = PairingStore(pairing: stored)
        let refresher = FakeTokenRefresher.withOutcomes(
            ifNeeded: [.notNeeded(stored)],
            now: [.renewFromHome(stored)]
        )
        let supervisors = ActualSupervisorRecorder(
            sessionErrors: [SessionError.authRefreshRequired, SessionError.unreachable, SessionError.unreachable],
            useActualSupervisor: true,
            sleeper: fastSleeper
        )
        let pathSource = FakePathMonitoringSource()
        let owner = TunnelLifecycleOwner(
            credentialStore: PairingCredentialStore(store: disk),
            tokenRefresher: refresher.seam,
            makeTransport: {
                SPLTunnelTransport(makeSession: { supervisors.make(pairing: $0, info: $1, policy: $2) })
            },
            pathMonitoringSource: pathSource,
            probe: { _, _ in true }
        )

        owner.start()
        // Initial PathMonitor reading (previous == nil) must NOT trigger a 2nd direct attempt.
        pathSource.emit(NetworkPathStatus(bucket: .wifi, isSatisfied: true, isExpensive: false, isConstrained: false))

        // Child #0: initial connect throws .authRefreshRequired -> reactive 410 -> Child #1: direct-only single-shot probe
        try await waitUntil {
            owner.relayAwaitingHomeRenewal && supervisors.children.count == 2
        }
        let directChild = supervisors.children[1]
        try await waitUntil {
            await directChild.disconnectCallCount >= 1
        }
        // Hold past multiple fast-sleeper retry intervals to prove supervisor was stopped.
        try await Task.sleep(for: .milliseconds(120))

        #expect(supervisors.children.count == 2)
        let directEndpoints = await directChild.recordedEndpoints.first ?? []
        #expect(!directEndpoints.isEmpty)
        #expect(directEndpoints.allSatisfy { if case .lan = $0 { return true }; return false })
        #expect(await refresher.nowCount == 1)
        #expect(disk.deleteCount == 0)
        #expect(owner.state == .connecting)
        #expect(owner.isTunnelManaged == true)
        #expect(owner.dialableRelayHost == "relay.example")
        await owner.stop()
    }

    @Test("Already-connected authRefreshRequired and zero-localEndpoints pairings park cleanly")
    @MainActor
    func testAlreadyConnectedAndZeroLocalEndpointsEdgeTwins() async throws {
        // (a) .failed(.authRefreshRequired) from an already-connected transport parks cleanly.
        let withLAN = pairing(
            instanceID: "inst-live-410",
            deviceToken: Self.makeV2Token(instanceID: "inst-live-410"),
            relayEndpoint: "https://relay.example",
            localEndpoints: [LocalEndpoint(host: "192.168.1.60", port: 9443, scope: "lan")]
        )
        let diskA = PairingStore(pairing: withLAN)
        let refresherA = FakeTokenRefresher.withOutcomes(now: [.renewFromHome(withLAN)])
        let connectedRelay = FakeTunnelTransport(connection: .init(localPort: 28810, via: .relay))
        let directProbe = FakeTunnelTransport(results: [.failure(SessionError.unreachable)])
        let ownerA = TunnelLifecycleOwner(
            credentialStore: PairingCredentialStore(store: diskA),
            tokenRefresher: refresherA.seam,
            makeTransport: FakeTransportFactory([connectedRelay, directProbe]).make,
            pathMonitoringSource: NoopPathMonitoringSource(),
            probe: { _, _ in true }
        )
        ownerA.start()
        try await waitUntil { ownerA.localPort == 28810 }
        connectedRelay.emit(.failed(.authRefreshRequired))
        try await waitUntil {
            ownerA.relayAwaitingHomeRenewal && connectedRelay.disconnectCount == 1 && directProbe.disconnectCount == 1
        }
        #expect(ownerA.state == .connecting)
        #expect(diskA.deleteCount == 0)
        await ownerA.stop()

        // (b) 0-localEndpoints pairing disconnects cleanly and stays connecting + tunnel-managed across triggers.
        let noLAN = pairing(
            instanceID: "inst-no-lan",
            deviceToken: Self.makeV2Token(instanceID: "inst-no-lan"),
            relayEndpoint: "https://relay.example",
            localEndpoints: []
        )
        let diskB = PairingStore(pairing: noLAN)
        let refresherB = FakeTokenRefresher.withOutcomes(now: [.renewFromHome(noLAN)])
        let failRelay = FakeTunnelTransport(results: [.failure(SessionError.authRefreshRequired)])
        let factoryB = FakeTransportFactory([failRelay])
        let pathSourceB = FakePathMonitoringSource()
        let ownerB = TunnelLifecycleOwner(
            credentialStore: PairingCredentialStore(store: diskB),
            tokenRefresher: refresherB.seam,
            makeTransport: factoryB.make,
            pathMonitoringSource: pathSourceB,
            probe: { _, _ in true }
        )
        ownerB.start()
        try await waitUntil { ownerB.relayAwaitingHomeRenewal && failRelay.disconnectCount == 1 }
        #expect(ownerB.state == .connecting)
        #expect(ownerB.isTunnelManaged == true)

        pathSourceB.emit(NetworkPathStatus(bucket: .wifi, isSatisfied: true, isExpensive: false, isConstrained: false))
        try await Task.sleep(for: .milliseconds(250))
        pathSourceB.emit(NetworkPathStatus(
            bucket: .wifi, isSatisfied: true, isExpensive: false, isConstrained: false,
            usesOtherInterface: true, routedInterfaces: ["en0", "utun4"], gatewayCount: 1
        ))
        try await Task.sleep(for: .milliseconds(250))
        await ownerB.handleWakeOrUnlock()
        await ownerB.requestCoalescedReconnect()
        try await Task.sleep(for: .milliseconds(50))

        #expect(factoryB.makeCount == 1)
        #expect(ownerB.state == .connecting)
        #expect(ownerB.isTunnelManaged == true)
        #expect(diskB.deleteCount == 0)
        await ownerB.stop()
    }

    // MARK: - AC-M4: Path/VPN/wake/Retry triggers, LAN upgrade, and partial-failure races

    @Test("VPN path change, wake, and repeated Settings Retry redial direct and upgrade to relay without restart")
    @MainActor
    func testVPNWakeRetryTriggersAndFullHomeRecoveryWithoutRestart() async throws {
        let nowUnix = Self.baseUnix + 65 * 86_400
        let nowDate = Date(timeIntervalSince1970: Double(nowUnix))
        let oldToken = Self.makeV2Token(instanceID: "inst-rec", iat: Self.baseUnix, exp: Self.baseUnix + Self.sixtyDays)
        let newExp = nowUnix + Self.sixtyDays
        let freshToken = Self.makeV2Token(instanceID: "inst-rec", iat: nowUnix, exp: newExp)
        let freshExp = Self.rfc3339(newExp)

        let stored = pairing(
            instanceID: "inst-rec",
            deviceToken: oldToken,
            relayEndpoint: "https://relay.example",
            localEndpoints: [LocalEndpoint(host: "192.168.1.70", port: 9443, scope: "lan")]
        )
        let disk = PairingStore(pairing: stored)
        let http = ObserverURLProtocolStore()
        http.registerRoute(
            path: "/app/network/api/relay/access",
            body: Self.makeReadyBody(instanceID: "inst-rec", token: freshToken, expiresAt: freshExp)
        )
        http.registerRoute(path: "/app/network/api/clients/self", body: #"{"version":"0.9.0"}"#)
        http.registerRoute(path: "/app/network/local-endpoints", statusCode: 404, body: "{}")

        let refresher = FakeTokenRefresher.withOutcomes(now: [.renewFromHome(stored)])
        let pathSource = FakePathMonitoringSource()

        let t0RelayFail = FakeTunnelTransport(results: [.failure(SessionError.authRefreshRequired)])
        let t1InitialLANFail = FakeTunnelTransport(results: [.failure(SessionError.unreachable)])
        let t2VPNFail = FakeTunnelTransport(results: [.failure(SessionError.unreachable)])
        let t3WakeFail = FakeTunnelTransport(results: [.failure(SessionError.unreachable)])
        let t4Retry1Fail = FakeTunnelTransport(results: [.failure(SessionError.unreachable)])
        let t5Retry2LANSuccess = FakeTunnelTransport(connectionMode: .plDirect, connection: .init(localPort: 28821, via: .lan))
        let t6UpgradedRelay = FakeTunnelTransport(connection: .init(localPort: 28822, via: .relay))
        let factory = FakeTransportFactory([
            t0RelayFail, t1InitialLANFail, t2VPNFail, t3WakeFail, t4Retry1Fail, t5Retry2LANSuccess, t6UpgradedRelay
        ])

        let owner = TunnelLifecycleOwner(
            credentialStore: PairingCredentialStore(store: disk),
            tokenRefresher: refresher.seam,
            makeTransport: factory.make,
            pathMonitoringSource: pathSource,
            probe: { _, _ in true },
            now: { nowDate },
            loopbackSession: Self.makeTestSession(store: http)
        )

        owner.start()
        // Initial path baseline (wifi without VPN)
        let wifiOnly = NetworkPathStatus(
            bucket: .wifi, isSatisfied: true, isExpensive: false, isConstrained: false,
            usesOtherInterface: false, routedInterfaces: ["en0"], gatewayCount: 1
        )
        pathSource.emit(wifiOnly)
        try await waitUntil { owner.relayAwaitingHomeRenewal && t1InitialLANFail.disconnectCount == 1 && currentPathSignature(of: owner) == wifiOnly.signature }

        // Duplicate signature must be suppressed by PathMonitor.
        pathSource.emit(wifiOnly)
        try await Task.sleep(for: .milliseconds(250))
        #expect(factory.makeCount == 2)

        // VPN activation on same Wi-Fi bucket changes signature -> triggers t2VPNFail.
        let wifiWithVPN = NetworkPathStatus(
            bucket: .wifi, isSatisfied: true, isExpensive: false, isConstrained: false,
            usesOtherInterface: true, routedInterfaces: ["en0", "utun4"], gatewayCount: 1
        )
        pathSource.emit(wifiWithVPN)
        try await waitUntil { t2VPNFail.disconnectCount == 1 }

        // Wake triggers t3WakeFail.
        await owner.handleWakeOrUnlock()
        try await waitUntil { t3WakeFail.disconnectCount == 1 }

        // First Settings Retry triggers t4Retry1Fail and resets coalescedReconnectInFlight.
        await owner.requestCoalescedReconnect()
        try await waitUntil { t4Retry1Fail.disconnectCount == 1 }

        // Second Settings Retry connects over direct LAN -> /api/relay/access -> swaps to relay-capable t6!
        await owner.requestCoalescedReconnect()
        try await waitUntil {
            !owner.relayAwaitingHomeRenewal &&
                disk.currentPairing?.relayEnrollment == .enrolled(deviceToken: freshToken, expiresAt: freshExp) &&
                owner.localPort == 28822
        }

        #expect(await refresher.nowCount == 1)
        #expect(disk.deleteCount == 0)
        #expect(owner.state == .connected(localPort: 28822, via: .relay))
        await owner.stop()
    }

    @Test("Wake/path while connected on LAN preserves in-flight 200, recovers after two 503s, and keeps parking cleared after replace failure")
    @MainActor
    func testConnectedLANAccessRacesAndReplaceFailureRecovery() async throws {
        let nowUnix = Self.baseUnix + 65 * 86_400
        let nowDate = Date(timeIntervalSince1970: Double(nowUnix))
        let oldToken = Self.makeV2Token(instanceID: "inst-race", iat: Self.baseUnix, exp: Self.baseUnix + Self.sixtyDays)
        let newExp = nowUnix + Self.sixtyDays
        let freshToken = Self.makeV2Token(instanceID: "inst-race", iat: nowUnix, exp: newExp)
        let freshExp = Self.rfc3339(newExp)
        let readyBody = Self.makeReadyBody(instanceID: "inst-race", token: freshToken, expiresAt: freshExp)

        // Sub-case (a) + (c): in-flight 200 survives wake/path without LAN teardown; replace failure leaves parking cleared!
        do {
            let stored = pairing(
                instanceID: "inst-race",
                deviceToken: oldToken,
                relayEndpoint: "https://relay.example",
                localEndpoints: [LocalEndpoint(host: "192.168.1.80", port: 9443, scope: "lan")]
            )
            let disk = PairingStore(pairing: stored)
            let http = ObserverURLProtocolStore()
            let barrier = AccessHTTPReplyBarrier()
            defer { barrier.release() }
            let accessCalls = AtomicCounter()
            http.registerRoute(
                matching: { $0.url?.path == "/app/network/api/relay/access" },
                statusCode: 200,
                body: readyBody,
                beforeReply: {
                    if accessCalls.next() == 1 {
                        barrier.wait()
                    }
                }
            )
            http.registerRoute(path: "/app/network/api/clients/self", body: #"{"version":"0.9.0"}"#)
            http.registerRoute(path: "/app/network/local-endpoints", statusCode: 404, body: "{}")

            let refresher = FakeTokenRefresher.withOutcomes(now: [.renewFromHome(stored)])
            let t0Fail = FakeTunnelTransport(results: [.failure(SessionError.authRefreshRequired)])
            let t1LAN = FakeTunnelTransport(connectionMode: .plDirect, connection: .init(localPort: 28831, via: .lan))
            let t2ReplaceFails = FakeTunnelTransport(results: [.failure(SessionError.unreachable)])
            let t3ReplaceSucceeds = FakeTunnelTransport(connection: .init(localPort: 28832, via: .relay))
            let owner = TunnelLifecycleOwner(
                credentialStore: PairingCredentialStore(store: disk),
                tokenRefresher: refresher.seam,
                makeTransport: FakeTransportFactory([t0Fail, t1LAN, t2ReplaceFails, t3ReplaceSucceeds]).make,
                pathMonitoringSource: NoopPathMonitoringSource(),
                probe: { _, _ in true },
                now: { nowDate },
                loopbackSession: Self.makeTestSession(store: http)
            )

            owner.start()
            try await waitUntil { barrier.entered }
            #expect(owner.relayAwaitingHomeRenewal == true)
            #expect(owner.state == .connected(localPort: 28831, via: .lan))

            // Wake while /api/relay/access is in flight: must NOT disconnect LAN or clobber the 200.
            await owner.handleWakeOrUnlock()
            #expect(t1LAN.disconnectCount == 0)

            barrier.release()
            try await waitUntil {
                let busy = await owner.relayAccessSequencer.isBusy
                return !owner.relayAwaitingHomeRenewal &&
                    disk.currentPairing?.relayEnrollment == .enrolled(deviceToken: freshToken, expiresAt: freshExp) &&
                    t2ReplaceFails.connectAttempts == 1 &&
                    !busy
            }
            // Transient replaceLiveTransport failure must NOT restore parking, and LAN stays up!
            #expect(owner.relayAwaitingHomeRenewal == false)
            #expect(owner.state == .connected(localPort: 28831, via: .lan))

            // Subsequent wake while still connected on LAN retries upgrade and installs relay-capable t3!
            await owner.handleWakeOrUnlock()
            try await waitUntil { owner.localPort == 28832 }
            #expect(owner.relayAwaitingHomeRenewal == false)
            await owner.stop()
        }

        // Sub-case (b): two consecutive 503s followed by 200 across wake/path succeed without hitting passes < 2.
        do {
            let stored = pairing(
                instanceID: "inst-race",
                deviceToken: oldToken,
                relayEndpoint: "https://relay.example",
                localEndpoints: [LocalEndpoint(host: "192.168.1.81", port: 9443, scope: "lan")]
            )
            let disk = PairingStore(pairing: stored)
            let http = ObserverURLProtocolStore()
            let accessCount = AtomicCounter()
            http.registerRoute(matching: { $0.url?.path == "/app/network/api/relay/access" && accessCount.current == 0 }, statusCode: 503, body: "{}")
            // Use explicit sequence via matching closure
            http.reset()
            let seq = AtomicCounter()
            http.registerRoute(path: "/app/network/api/clients/self", body: #"{"version":"0.9.0"}"#)
            http.registerRoute(path: "/app/network/local-endpoints", statusCode: 404, body: "{}")
            http.registerRoute(
                matching: { req in
                    guard req.url?.path == "/app/network/api/relay/access" else { return false }
                    return seq.current < 2
                },
                statusCode: 503,
                body: "{}",
                beforeReply: { _ = seq.next() }
            )
            http.registerRoute(
                matching: { req in
                    guard req.url?.path == "/app/network/api/relay/access" else { return false }
                    return seq.current >= 2
                },
                statusCode: 200,
                body: readyBody,
                beforeReply: { _ = seq.next() }
            )

            let refresher = FakeTokenRefresher.withOutcomes(now: [.renewFromHome(stored)])
            let t0Fail = FakeTunnelTransport(results: [.failure(SessionError.authRefreshRequired)])
            let t1LAN = FakeTunnelTransport(connectionMode: .plDirect, connection: .init(localPort: 28841, via: .lan))
            let t2Upgraded = FakeTunnelTransport(connection: .init(localPort: 28842, via: .relay))
            let owner = TunnelLifecycleOwner(
                credentialStore: PairingCredentialStore(store: disk),
                tokenRefresher: refresher.seam,
                makeTransport: FakeTransportFactory([t0Fail, t1LAN, t2Upgraded]).make,
                pathMonitoringSource: NoopPathMonitoringSource(),
                probe: { _, _ in true },
                now: { nowDate },
                loopbackSession: Self.makeTestSession(store: http)
            )

            owner.start()
            // Wait for 1st 503 to complete
            try await waitUntil {
                let busy = await owner.relayAccessSequencer.isBusy
                return seq.current == 1 && !busy
            }
            #expect(owner.relayAwaitingHomeRenewal == true)
            #expect(t1LAN.disconnectCount == 0)

            // Wake #1 -> 2nd 503
            await owner.handleWakeOrUnlock()
            try await waitUntil {
                let busy = await owner.relayAccessSequencer.isBusy
                return seq.current == 2 && !busy
            }
            #expect(owner.relayAwaitingHomeRenewal == true)
            #expect(t1LAN.disconnectCount == 0)

            // Wake #2 -> 3rd attempt returns 200 -> upgrades cleanly!
            await owner.handleWakeOrUnlock()
            try await waitUntil {
                !owner.relayAwaitingHomeRenewal && owner.localPort == 28842
            }
            #expect(seq.current >= 3)
            #expect(disk.currentPairing?.relayEnrollment == .enrolled(deviceToken: freshToken, expiresAt: freshExp))
            await owner.stop()
        }
    }

    // MARK: - AC-M5: Revocation, not_configured, reevaluatePairing, and lifecycle fences

    @Test("The journal's refusal during a direct redial deletes the pairing and clears parking")
    @MainActor
    func testRevocationDuringDirectRedial() async throws {
        let stored = pairing(
            instanceID: "inst-rev1",
            deviceToken: Self.makeV2Token(instanceID: "inst-rev1"),
            relayEndpoint: "https://relay.example",
            localEndpoints: [LocalEndpoint(host: "192.168.1.90", port: 9443, scope: "lan")]
        )
        let disk = PairingStore(pairing: stored)
        let refresher = FakeTokenRefresher.withOutcomes(now: [.renewFromHome(stored)])
        let t0Auth = FakeTunnelTransport(results: [.failure(SessionError.authRefreshRequired)])
        let t1Revoked = FakeTunnelTransport(results: [.failure(SessionError.revoked)])
        let owner = TunnelLifecycleOwner(
            credentialStore: PairingCredentialStore(store: disk),
            tokenRefresher: refresher.seam,
            makeTransport: FakeTransportFactory([t0Auth, t1Revoked]).make,
            pathMonitoringSource: NoopPathMonitoringSource(),
            probe: { _, _ in true }
        )
        owner.start()
        try await waitUntil { owner.state == .error(.revoked) }
        #expect(disk.deleteCount == 1)
        #expect(owner.relayAwaitingHomeRenewal == false)
        await owner.stop()
    }

    static let relayRefusals: [(status: Int, body: String)] = [
        (401, #"{"error":"invalid device_token","reason":"expired"}"#),
        (403, #"{"error":"instance revoked"}"#)
    ]

    // Falsified by retiring the pairing on the relay's word: the Mac would lose it before dialing a
    // saved address that still answers.
    @Test("A relay that won't renew before a dial leaves the pairing to connect at home", arguments: relayRefusals)
    @MainActor
    func testRelayRefusalBeforeADialKeepsThePairing(status: Int, body: String) async throws {
        let stored = pairing(
            instanceID: "inst-refused",
            deviceToken: Self.makeV2Token(instanceID: "inst-refused", iat: Self.baseUnix, exp: Self.baseUnix + Self.sixtyDays),
            relayEndpoint: "https://relay.example",
            localEndpoints: [LocalEndpoint(host: "192.168.1.91", port: 9443, scope: "lan")]
        )
        let disk = PairingStore(pairing: stored)
        let refreshCalls = AtomicCounter()
        let macRefresher = MacRelayTokenRefresher(send: { _ in
            _ = refreshCalls.next()
            return (status, Data(body.utf8))
        })
        let home = FakeTunnelTransport(connectionMode: .plDirect, connection: .init(localPort: 28891, via: .lan))
        let owner = TunnelLifecycleOwner(
            credentialStore: PairingCredentialStore(store: disk),
            tokenRefresher: .withOutcomes(
                refreshIfNeeded: { p, d in await macRefresher.refreshIfNeeded(pairing: p, now: d) },
                refreshNow: { p, d in await macRefresher.refreshNow(pairing: p, now: d) }
            ),
            makeTransport: FakeTransportFactory([home]).make,
            pathMonitoringSource: NoopPathMonitoringSource(),
            probe: { _, _ in true },
            now: { Date(timeIntervalSince1970: Double(Self.baseUnix + 50 * 86_400)) }
        )
        owner.start()
        try await waitUntil { owner.state == .connected(localPort: 28891, via: .lan) || owner.state == .error(.revoked) }
        #expect(owner.state == .connected(localPort: 28891, via: .lan))
        #expect(refreshCalls.current == 1)
        #expect(disk.deleteCount == 0)
        #expect(disk.currentPairing == stored)
        await owner.stop()
    }

    // Falsified by retiring the pairing on the relay's word after it turned a dial away.
    @Test("A relay that won't renew after a dial leaves the pairing to connect at home", arguments: relayRefusals)
    @MainActor
    func testRelayRefusalAfterADialKeepsThePairing(status: Int, body: String) async throws {
        let stored = pairing(
            instanceID: "inst-refused",
            deviceToken: Self.makeV2Token(instanceID: "inst-refused"),
            relayEndpoint: "https://relay.example",
            localEndpoints: [LocalEndpoint(host: "192.168.1.92", port: 9443, scope: "lan")]
        )
        let disk = PairingStore(pairing: stored)
        let macRefresher = MacRelayTokenRefresher(send: { _ in (status, Data(body.utf8)) })
        let turnedAway = FakeTunnelTransport(results: [.failure(SessionError.authRefreshRequired)])
        let home = FakeTunnelTransport(connectionMode: .plDirect, connection: .init(localPort: 28892, via: .lan))
        let owner = TunnelLifecycleOwner(
            credentialStore: PairingCredentialStore(store: disk),
            tokenRefresher: .withOutcomes(
                refreshIfNeeded: { p, _ in .notNeeded(p) },
                refreshNow: { p, d in await macRefresher.refreshNow(pairing: p, now: d) }
            ),
            makeTransport: FakeTransportFactory([turnedAway, home]).make,
            pathMonitoringSource: NoopPathMonitoringSource(),
            probe: { _, _ in true },
            now: { Date(timeIntervalSince1970: Double(Self.baseUnix + 100)) }
        )
        owner.start()
        try await waitUntil { owner.state == .connected(localPort: 28892, via: .lan) || owner.state == .error(.revoked) }
        #expect(owner.state == .connected(localPort: 28892, via: .lan))
        #expect(disk.deleteCount == 0)
        #expect(disk.currentPairing == stored)
        await owner.stop()
    }

    @Test("reevaluatePairing, not_configured over LAN, and ordinary-traffic fence clear parking cleanly")
    @MainActor
    func testReevaluateNotConfiguredAndOrdinaryTrafficFence() async throws {
        // (1) reevaluatePairing clears parking so a replacement pairing dials relay immediately.
        do {
            let oldPairing = pairing(
                instanceID: "inst-old",
                deviceToken: Self.makeV2Token(instanceID: "inst-old"),
                relayEndpoint: "https://relay.example",
                localEndpoints: [LocalEndpoint(host: "192.168.1.91", port: 9443, scope: "lan")]
            )
            let newPairing = pairing(
                instanceID: "inst-new",
                deviceToken: Self.makeV2Token(instanceID: "inst-new"),
                relayEndpoint: "https://relay.example",
                localEndpoints: [LocalEndpoint(host: "192.168.1.92", port: 9443, scope: "lan")]
            )
            let disk = PairingStore(pairing: oldPairing)
            let credentials = PairingCredentialStore(store: disk)
            let refresher = FakeTokenRefresher.withOutcomes(now: [.renewFromHome(oldPairing)])
            let supervisors = ActualSupervisorRecorder(
                sessionErrors: [SessionError.authRefreshRequired, SessionError.unreachable, nil],
                useActualSupervisor: false
            )
            let owner = TunnelLifecycleOwner(
                credentialStore: credentials,
                tokenRefresher: refresher.seam,
                makeTransport: {
                    SPLTunnelTransport(makeSession: { supervisors.make(pairing: $0, info: $1, policy: $2) })
                },
                pathMonitoringSource: NoopPathMonitoringSource(),
                probe: { _, _ in true }
            )
            owner.start()
            try await waitUntil { owner.relayAwaitingHomeRenewal && supervisors.children.count == 2 }

            try credentials.save(newPairing)
            await owner.reevaluatePairing()
            try await waitUntil { !owner.relayAwaitingHomeRenewal && supervisors.children.count == 3 }

            let newEndpoints = await supervisors.children[2].recordedEndpoints.first ?? []
            #expect(newEndpoints.contains(where: { if case .relay = $0 { return true }; return false }))
            await owner.stop()
        }

        // (2) Receiving not_configured over LAN while parked clears parking via performLiveDisable().
        do {
            let stored = pairing(
                instanceID: "inst-disable",
                deviceToken: Self.makeV2Token(instanceID: "inst-disable"),
                relayEndpoint: "https://relay.example",
                localEndpoints: [LocalEndpoint(host: "192.168.1.93", port: 9443, scope: "lan")]
            )
            let disk = PairingStore(pairing: stored)
            let http = ObserverURLProtocolStore()
            http.registerRoute(path: "/app/network/api/relay/access", body: #"{"protocol_version":2,"status":"not_configured"}"#)
            http.registerRoute(path: "/app/network/api/clients/self", body: #"{"version":"0.9.0"}"#)
            http.registerRoute(path: "/app/network/local-endpoints", statusCode: 404, body: "{}")

            let refresher = FakeTokenRefresher.withOutcomes(now: [.renewFromHome(stored)])
            let t0Auth = FakeTunnelTransport(results: [.failure(SessionError.authRefreshRequired)])
            let t1LAN = FakeTunnelTransport(connectionMode: .plDirect, connection: .init(localPort: 28851, via: .lan))
            let t2LANOnly = FakeTunnelTransport(connectionMode: .plDirect, connection: .init(localPort: 28852, via: .lan))
            let owner = TunnelLifecycleOwner(
                credentialStore: PairingCredentialStore(store: disk),
                tokenRefresher: refresher.seam,
                makeTransport: FakeTransportFactory([t0Auth, t1LAN, t2LANOnly]).make,
                pathMonitoringSource: NoopPathMonitoringSource(),
                probe: { _, _ in true },
                loopbackSession: Self.makeTestSession(store: http)
            )
            owner.start()
            try await waitUntil {
                disk.currentPairing?.relayEnrollment == .unavailable && owner.localPort == 28852
            }
            #expect(owner.relayAwaitingHomeRenewal == false)
            #expect(owner.liveRelayEligible == false)
            await owner.stop()
        }

        // (3) beginOrdinaryTrafficFence during an in-flight direct redial cancels it cleanly.
        do {
            let stored = pairing(
                instanceID: "inst-fence",
                deviceToken: Self.makeV2Token(instanceID: "inst-fence"),
                relayEndpoint: "https://relay.example",
                localEndpoints: [LocalEndpoint(host: "192.168.1.94", port: 9443, scope: "lan")]
            )
            let disk = PairingStore(pairing: stored)
            let refresher = FakeTokenRefresher.withOutcomes(now: [.renewFromHome(stored)])
            let t0Auth = FakeTunnelTransport(results: [.failure(SessionError.authRefreshRequired)])
            let t1BlockedLAN = FakeTunnelTransport(connectionMode: .plDirect, connection: .init(localPort: 28861, via: .lan))
            t1BlockedLAN.armConnectGate()
            let owner = TunnelLifecycleOwner(
                credentialStore: PairingCredentialStore(store: disk),
                tokenRefresher: refresher.seam,
                makeTransport: FakeTransportFactory([t0Auth, t1BlockedLAN]).make,
                pathMonitoringSource: NoopPathMonitoringSource(),
                probe: { _, _ in true }
            )
            owner.start()
            try await waitUntil { owner.relayAwaitingHomeRenewal && t1BlockedLAN.pendingConnectCount == 1 }

            await owner.fenceOrdinaryTraffic(for: stored)
            #expect(owner.relayAwaitingHomeRenewal == false)
            #expect(t1BlockedLAN.disconnectCount >= 1)
            #expect(owner.state == .disconnected)
            await owner.stop()
        }
    }
}
