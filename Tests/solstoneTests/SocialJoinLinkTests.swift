// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Darwin
import Foundation
import JournalLocalAccess
import MacTestSupport
import os
import SolstoneCore
import SolstoneSPL
import Testing
@testable import solstone

@Suite("Social join links")
@MainActor
struct SocialJoinLinkTests {
    private static let plcDID = "did:plc:ewvi7nxzyoun6zhxrhs64oiz"
    private static let plcRef = "at:space/did:plc:ewvi7nxzyoun6zhxrhs64oiz/app.solstone.memory.shared/3lbkxqpbsmt2c"
    private static let plcEncoded =
        "at%3Aspace%2Fdid%3Aplc%3Aewvi7nxzyoun6zhxrhs64oiz%2Fapp.solstone.memory.shared%2F3lbkxqpbsmt2c"
    private static let webRef = "at:space/did:web:spaces.example.com%3A8443/app.solstone.memory.shared/3lbkxqpbsmt2c"
    private static let webEncoded =
        "at%3Aspace%2Fdid%3Aweb%3Aspaces.example.com%253A8443%2Fapp.solstone.memory.shared%2F3lbkxqpbsmt2c"

    private static func link(_ value: String) -> String { "solstone://social/join?space=" + value }

    private static func expected(_ encodedRef: String) -> JournalLink {
        .destination(JournalWindowDestination(path: "/app/experiences/", query: "join=" + encodedRef)!)
    }

    @Test func acceptsAValidRefInAnyPercentEncodingAndForwardsItEncoded() {
        let link = Self.link
        let plcEncoded = Self.plcEncoded, plcRef = Self.plcRef, webEncoded = Self.webEncoded
        let longKey = String(repeating: "k", count: 512)
        let cases: [(String, String)] = [
            (link(plcEncoded), plcEncoded),
            (link(plcRef), plcEncoded),
            (link(plcEncoded.lowercased()), plcEncoded),
            (link("at:space%2fdid:plc:ewvi7nxzyoun6zhxrhs64oiz/app.solstone.memory.shared%2F3lbkxqpbsmt2c"), plcEncoded),
            (link("%61%74:space/did:plc:ewvi7nxzyoun6zhxrhs64oiz/app.solstone.memory.shared/3lbkxqpbsmt2c"), plcEncoded),
            (link(webEncoded), webEncoded),
            (link("at:space/did:web:spaces.example.com%253A8443/app.solstone.memory.shared/3lbkxqpbsmt2c"), webEncoded),
            (link("at:space/did:web:pds.example/app.solstone.memory.shared/3lbkxqpbsmt2c"),
             "at%3Aspace%2Fdid%3Aweb%3Apds.example%2Fapp.solstone.memory.shared%2F3lbkxqpbsmt2c"),
            ("SOLSTONE://Social/join?space=" + plcEncoded, plcEncoded),
            (link("at:space/did:plc:ewvi7nxzyoun6zhxrhs64oiz/app.solstone.memory.shared/a.b_c~d:e-f"),
             "at%3Aspace%2Fdid%3Aplc%3Aewvi7nxzyoun6zhxrhs64oiz%2Fapp.solstone.memory.shared%2Fa.b_c~d%3Ae-f"),
            (link("at:space/did:plc:ewvi7nxzyoun6zhxrhs64oiz/app.solstone.memory.shared/" + longKey),
             "at%3Aspace%2Fdid%3Aplc%3Aewvi7nxzyoun6zhxrhs64oiz%2Fapp.solstone.memory.shared%2F" + longKey),
        ]
        for (raw, encodedRef) in cases {
            #expect(JournalLink(raw) == Self.expected(encodedRef), "case \(cases.firstIndex { $0.0 == raw }!)")
        }
    }

    @Test func acceptsARefOfExactly2048BytesAndRejectsOneByteMore() {
        func ref(hostLength: Int) -> String {
            "at:space/did:web:" + String(repeating: "a", count: hostLength) + "/app.solstone.memory.shared/k"
        }
        #expect(ref(hostLength: 2002).utf8.count == 2048)
        #expect(JournalLink(Self.link(ref(hostLength: 2002))) == Self.expected(SocialJoinLink.encodeURIComponent(ref(hostLength: 2002))))
        #expect(JournalLink(Self.link(ref(hostLength: 2003))) == .invalid)
    }

    @Test func rejectsEverythingElseUnderSocial() {
        let did = Self.plcDID
        func ref(did: String = Self.plcDID, collection: String = "app.solstone.memory.shared", key: String = "3lbkxqpbsmt2c") -> String {
            "at:space/" + did + "/" + collection + "/" + key
        }
        let rejected: [String] = [
            // authority with userinfo or port
            "solstone://user@social/join?space=" + Self.plcEncoded,
            "solstone://social:80/join?space=" + Self.plcEncoded,
            // wrong path
            "solstone://social",
            "solstone://social/",
            "solstone://social?space=" + Self.plcEncoded,
            "solstone://social/?space=" + Self.plcEncoded,
            "solstone://social/join/?space=" + Self.plcEncoded,
            "solstone://social/joins?space=" + Self.plcEncoded,
            "solstone://social/Join?space=" + Self.plcEncoded,
            "solstone://social/%6Aoin?space=" + Self.plcEncoded,
            "solstone://social//join?space=" + Self.plcEncoded,
            "solstone://social/join/extra?space=" + Self.plcEncoded,
            "solstone://social/leave?space=" + Self.plcEncoded,
            // missing, extra or duplicate parameter
            "solstone://social/join",
            "solstone://social/join?",
            "solstone://social/join?space",
            "solstone://social/join?space=",
            "solstone://social/join?Space=" + Self.plcEncoded,
            "solstone://social/join?spaces=" + Self.plcEncoded,
            "solstone://social/join?space=" + Self.plcEncoded + "&x=1",
            "solstone://social/join?x=1&space=" + Self.plcEncoded,
            "solstone://social/join?space=" + Self.plcEncoded + "&",
            "solstone://social/join?space=" + Self.plcEncoded + "&space=" + Self.plcEncoded,
            // fragment
            "solstone://social/join?space=" + Self.plcEncoded + "#",
            "solstone://social/join?space=" + Self.plcEncoded + "#x",
            "solstone://social/join#space=" + Self.plcEncoded,
            // bad DID
            Self.link(ref(did: "did:plc:ewvi7nxzyoun6zhxrhs64oi")),
            Self.link(ref(did: "did:plc:ewvi7nxzyoun6zhxrhs64oizz")),
            Self.link(ref(did: "did:plc:EWVI7NXZYOUN6ZHXRHS64OIZ")),
            Self.link(ref(did: "did:plc:ewvi1nxzyoun6zhxrhs64oiz")),
            Self.link(ref(did: "did:plc:ewvi8nxzyoun6zhxrhs64oiz")),
            Self.link(ref(did: "did:key:ewvi7nxzyoun6zhxrhs64oiz")),
            Self.link(ref(did: "did:web:")),
            Self.link(ref(did: "did:web:%253A8443")),
            Self.link(ref(did: "did:web:spaces.example.com%253a8443")),
            Self.link(ref(did: "did:web:spaces_example.com")),
            Self.link(ref(did: "did:web:spaces.example.com:8443")),
            Self.link(ref(did: "did:web:spaces.example.com%3B8443")),
            Self.link(ref(did: "did:web:spaces.example.com%3")),
            Self.link(ref(did: "DID:plc:ewvi7nxzyoun6zhxrhs64oiz")),
            // wrong shape around the DID
            Self.link(ref(collection: "app.solstone.memory.experience")),
            Self.link(ref(key: "")),
            Self.link(ref(key: ".")),
            Self.link(ref(key: "..")),
            Self.link(ref(key: "a/b")),
            Self.link(ref(key: "a%2Fb")),
            Self.link(ref(key: "a+b")),
            Self.link(ref(key: "a=b")),
            Self.link(ref(key: String(repeating: "k", count: 513))),
            Self.link("at:space/" + did + "/app.solstone.memory.shared"),
            Self.link("at:space/" + did),
            // control bytes, whitespace, non-ASCII and broken escapes
            Self.link(ref(key: "a%00b")),
            Self.link(ref(key: "a%09b")),
            Self.link(ref(key: "a%0Ab")),
            Self.link(ref(key: "a%0Db")),
            Self.link(ref(key: "a%20b")),
            Self.link(ref(key: "a%7Fb")),
            Self.link(ref(key: "%C3%A9")),
            Self.link(ref(key: "a%E9b")),
            Self.link(ref(key: "a%zzb")),
            Self.link(ref(key: "a%")),
            Self.link(ref() + "%20"),
            Self.link("%20" + ref()),
            // at:// is not a space ref
            Self.link("at://" + did + "/app.solstone.memory.shared/3lbkxqpbsmt2c"),
            Self.link("at%3A%2F%2F" + did + "%2Fapp.solstone.memory.shared%2F3lbkxqpbsmt2c"),
            Self.link("at:space//" + did + "/app.solstone.memory.shared/3lbkxqpbsmt2c"),
        ]
        for raw in rejected {
            #expect(JournalLink(raw) == .invalid, "case \(rejected.firstIndex(of: raw)!)")
        }
    }

    @Test func otherAuthoritiesAreNotSocialLinks() {
        for raw in [
            "solstone://socials/join?space=" + Self.plcEncoded,
            "solstone://social.example/join?space=" + Self.plcEncoded,
            "https://social/join?space=" + Self.plcEncoded,
            "solstone:social/join?space=" + Self.plcEncoded,
            "solstone://social@example/join?space=" + Self.plcEncoded,
        ] {
            #expect(JournalLink(raw) == .unrelated)
        }
    }

    @Test func forwardedJournalPathIsTheExperiencesPageWithTheEncodedRef() throws {
        guard case .destination(let destination) = JournalLink(Self.link(Self.plcRef)) else {
            Issue.record("expected a destination")
            return
        }
        let path = "/app/experiences/?join=" + Self.plcEncoded
        #expect(AppState.browserLinkTarget(for: destination) == path)
        let command = try #require(JournalWindowComposition.composeLoadCommand(
            base: "http://localhost:45678",
            destination: destination,
            generation: 0
        ))
        #expect(command.url.absoluteString == "http://localhost:45678" + path)
    }

    @Test func anAlreadyOpenJournalWindowLoadsTheJoinWithItsQuery() async throws {
        let store = InMemoryHeldSocialJoinStore()
        let session = JournalWindowSession(
            resolveHomeBase: { .url("http://localhost:45678") },
            heldSocialJoinStore: store,
            probeSocialStatus: { _ in .supported }
        )
        let page = await session.open(destination: JournalWindowDestination(path: "/app/experiences/")!)!
        session.handle(.finished(generation: page.generation))
        for encodedRef in [Self.plcEncoded, Self.webEncoded] {
            guard case .destination(let destination) = JournalLink(Self.link(encodedRef)) else {
                Issue.record("expected a destination")
                return
            }
            let join = try #require(await session.open(destination: destination))
            #expect(join.url.absoluteString == "http://localhost:45678/app/experiences/?join=" + encodedRef)
            #expect(join.generation > page.generation)
            #expect(store.load() == nil)
            session.handle(.finished(generation: join.generation))
        }
    }

    @Test func pairedJoinUsesTheJournalWindowAndMalformedJoinIsTheSharedNotice() {
        let state = AppState.forSnapshot(initialTunnelPairing: pairing())
        var notices = 0
        state.showInvalidJournalLinkNotice = { notices += 1 }
        state.handleIngressURLString(Self.link(Self.plcRef))
        #expect(state.journalOpenIntent?.destination == JournalWindowDestination(
            path: "/app/experiences/", query: "join=" + Self.plcEncoded
        ))
        #expect(state.heldSocialJoinStore.load() == Self.plcRef)
        #expect(notices == 0)

        let opened = state.journalOpenIntent
        state.pendingPairingLink = "existing pairing draft"
        state.handleIngressURLString("solstone://social/join?space=" + Self.plcEncoded + "&space=" + Self.plcEncoded)
        state.handleIngressURLString("solstone://social/leave")
        #expect(notices == 2)
        #expect(state.journalOpenIntent == opened)
        #expect(state.heldSocialJoinStore.load() == Self.plcRef)
        #expect(state.pendingPairingLink == "existing pairing draft")
        #expect(state.pendingPairingLinkError == nil)
    }

    @Test func savedSameMacAddressWithoutPairingUsesTheOneTimeBrowserLinkAtTheJoinPath() async {
        let probe = JoinBrowserProbe()
        let state = AppState.forSnapshot(
            config: AppConfig(serverURL: "http://localhost:5015", serverKey: ""),
            journalURLOpener: { url in probe.url = url; return true }
        )
        let oneTime = URL(string: "http://localhost:15915/?auth=one-time")!
        state.showInvalidJournalLinkNotice = { Issue.record("unexpected invalid link notice") }
        state.sameMacJournalOpenRefused = { message in Issue.record("unexpected refusal: \(message)") }
        state.sameMacSocialStatusProbe = { _ in .supported }
        state.sameMacBrowserLink = { path, _ in probe.target = path; return oneTime }
        state.handleIngressURLString(Self.link(Self.plcRef))
        for _ in 0..<200 where probe.url == nil { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(probe.target == "/app/experiences/?join=" + Self.plcEncoded)
        #expect(probe.url == oneTime)
        #expect(state.journalOpenIntent == nil)
        #expect(state.heldSocialJoinStore.load() == nil)
    }

    // MARK: - Probe Classification & HTTP Wiring

    @Test func probeStatusClassificationHandlesAllExpectedResponses() {
        let validJSON = Data(#"{"enabled":true}"#.utf8)
        let invalidJSON = Data("not-json".utf8)
        let arrayJSON = Data("[]".utf8)
        let htmlBody = Data("<!doctype html><html></html>".utf8)

        #expect(SocialStatusProbe.classify(statusCode: 200, contentType: "application/json", body: validJSON) == .supported)
        #expect(SocialStatusProbe.classify(statusCode: 200, contentType: "application/json; charset=utf-8", body: validJSON) == .supported)
        #expect(SocialStatusProbe.classify(statusCode: 200, contentType: "APPLICATION/JSON;charset=UTF-8", body: validJSON) == .supported)
        #expect(SocialStatusProbe.classify(statusCode: 200, contentType: "text/html; charset=utf-8", body: htmlBody) == .unreachable)
        #expect(SocialStatusProbe.classify(statusCode: 200, contentType: nil, body: validJSON) == .unreachable)
        #expect(SocialStatusProbe.classify(statusCode: 200, contentType: "application/json", body: invalidJSON) == .unreachable)
        #expect(SocialStatusProbe.classify(statusCode: 200, contentType: "application/json", body: arrayJSON) == .unreachable)
        #expect(SocialStatusProbe.classify(statusCode: 200, contentType: "application/json", body: Data()) == .unreachable)

        #expect(SocialStatusProbe.classify(statusCode: 404, contentType: "application/json", body: Data()) == .needsUpdate)
        #expect(SocialStatusProbe.classify(statusCode: 501, contentType: "text/plain", body: Data()) == .needsUpdate)
        #expect(SocialStatusProbe.classify(statusCode: 302, contentType: nil, body: Data()) == .notReady)

        for status in [301, 307, 400, 401, 403, 500, 502, 503] {
            #expect(SocialStatusProbe.classify(statusCode: status, contentType: "application/json", body: validJSON) == .unreachable)
        }
    }

    @Test func loopbackProbeSendsExpectedHeadersCapabilityAndClassifiesStatuses() async throws {
        let cases: [(status: Int, body: String, error: URLError?, expected: SocialStatusProbeResult)] = [
            (200, #"{"ok":true}"#, nil, .supported),
            (404, #"{}"#, nil, .needsUpdate),
            (501, #"{}"#, nil, .needsUpdate),
            (302, "", nil, .notReady),
            (500, #"{}"#, nil, .unreachable),
            (502, "", nil, .unreachable),
            (200, "", URLError(.cannotConnectToHost), .unreachable),
            (200, String(repeating: "a", count: BoundedLoopbackClient.maxResponseBodyBytes + 32), nil, .unreachable),
        ]

        for entry in cases {
            let store = ObserverURLProtocolStore()
            store.registerRoute(
                matching: { _ in true },
                statusCode: entry.status,
                body: entry.body,
                error: entry.error
            )
            let session = BoundedLoopbackClient.makeSession(configuration: observerURLProtocolConfiguration(store: store))
            defer { session.invalidateAndCancel() }

            let result = await SocialStatusProbe.probeLoopback(baseURL: "http://127.0.0.1:41234", session: session)
            #expect(result == entry.expected)

            let request = try #require(store.snapshotRequests().first)
            #expect(request.httpMethod == "GET")
            #expect(request.url?.absoluteString == "http://127.0.0.1:41234/app/experiences/api/social/status")
            #expect(request.value(forHTTPHeaderField: "Cache-Control") == "no-cache")
            #expect(request.value(forHTTPHeaderField: "Cookie") != nil)
            #expect(!request.httpShouldHandleCookies)
        }
    }

    @Test func loopbackProbeRefusesRedirectsOnLiveLoopback302() async throws {
        let server = try OneShotLoopbackHTTPServer(
            rawResponse: "HTTP/1.1 302 Found\r\nLocation: /init\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        )
        defer { server.stop() }

        let session = BoundedLoopbackClient.makeSession()
        defer { session.invalidateAndCancel() }

        let result = await SocialStatusProbe.probeLoopback(
            baseURL: "http://127.0.0.1:\(server.port)",
            session: session,
            deadline: .seconds(5)
        )
        #expect(result == .notReady)
        #expect(server.acceptedPaths == ["/app/experiences/api/social/status"])
    }

    // MARK: - Durable Held Invite Store

    @Test func fileStorePersistsValidRefsWith0600PermissionsAndRevalidatesStrictly() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("held-social-join-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let fileURL = root.appendingPathComponent("held-social-join.json")
        let store = FileHeldSocialJoinStore(fileURL: fileURL)

        #expect(store.load() == nil)
        #expect(!store.save("at://not-a-space-ref"))
        #expect(store.load() == nil)
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))

        #expect(store.save(Self.plcRef))
        #expect(store.load() == Self.plcRef)

        var st = stat()
        #expect(Darwin.lstat(fileURL.path, &st) == 0)
        #expect((st.st_mode & 0o777) == 0o600)

        // Invalid save must not overwrite a valid held invite.
        #expect(!store.save("at:space/did:plc:bad/app.solstone.memory.shared/key"))
        #expect(store.load() == Self.plcRef)

        // Valid overwrite replaces atomically and preserves 0600.
        #expect(store.save(Self.webRef))
        #expect(store.load() == Self.webRef)
        #expect(Darwin.lstat(fileURL.path, &st) == 0)
        #expect((st.st_mode & 0o777) == 0o600)

        // clearIfMatching only clears the matching ref.
        store.clearIfMatching(Self.plcRef)
        #expect(store.load() == Self.webRef)
        store.clearIfMatching(Self.webRef)
        #expect(store.load() == nil)
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))

        // Corrupted / tampered on-disk files are rejected on read.
        for badPayload in [
            #"{"version":1,"space_ref":"at:space/did:plc:bad/app.solstone.memory.shared/k"}"#,
            #"{"version":99,"space_ref":"at:space/did:plc:ewvi7nxzyoun6zhxrhs64oiz/app.solstone.memory.shared/3lbkxqpbsmt2c"}"#,
            "not json at all",
            "",
        ] {
            try Data(badPayload.utf8).write(to: fileURL, options: .atomic)
            #expect(store.load() == nil)
        }

        // Symlink at target path is refused by O_NOFOLLOW.
        try? FileManager.default.removeItem(at: fileURL)
        let target = root.appendingPathComponent("real.json")
        try Data(#"{"version":1,"space_ref":"at:space/did:plc:ewvi7nxzyoun6zhxrhs64oiz/app.solstone.memory.shared/3lbkxqpbsmt2c"}"#.utf8)
            .write(to: target)
        try FileManager.default.createSymbolicLink(at: fileURL, withDestinationURL: target)
        #expect(store.load() == nil)
    }

    // MARK: - JournalWindowSession Held-Invite State Machine

    @Test func socialJoin404And501ShowNeedsUpdateCardAndKeepRefOnDisk() async throws {
        let destination = try #require(SocialJoinLink.destination(forSpaceRef: Self.plcRef))
        for status in [SocialStatusProbeResult.needsUpdate] {
            let store = InMemoryHeldSocialJoinStore()
            let session = JournalWindowSession(
                resolveHomeBase: { .url("http://127.0.0.1:45678") },
                heldSocialJoinStore: store,
                probeSocialStatus: { _ in status }
            )

            let command = await session.open(destination: destination)
            #expect(command == nil)
            #expect(session.state == .socialJoinHeld)
            #expect(!session.showsWebView)
            #expect(store.load() == Self.plcRef)

            let card = try #require(session.socialJoinHeldCard)
            #expect(card.reason == .needsUpdate)
            #expect(card.feedback == .none)
            #expect(!card.isProbing)
            #expect(card.title == MacStrings.macos_social_join_needsupdate_title())
            #expect(card.body == MacStrings.macos_social_join_needsupdate_body())
            #expect(card.tryAgainTitle == MacStrings.macos_desktop_shared_copy_tryagain())
            #expect(card.openJournalTitle == MacStrings.macos_desktop_shared_copy_setupopenyourjournal())
            #expect(card.discardTitle == MacStrings.macos_social_join_discard())
            #expect(card.feedbackText == nil)
        }
    }

    @Test func socialJoin302ShowsNotReadyCardAndKeepsRefOnDisk() async throws {
        let destination = try #require(SocialJoinLink.destination(forSpaceRef: Self.plcRef))
        let store = InMemoryHeldSocialJoinStore()
        let session = JournalWindowSession(
            resolveHomeBase: { .url("http://127.0.0.1:45678") },
            heldSocialJoinStore: store,
            probeSocialStatus: { _ in .notReady }
        )

        let command = await session.open(destination: destination)
        #expect(command == nil)
        #expect(session.state == .socialJoinHeld)
        #expect(!session.showsWebView)
        #expect(store.load() == Self.plcRef)

        let card = try #require(session.socialJoinHeldCard)
        #expect(card.reason == .notReady)
        #expect(card.feedback == .none)
        #expect(card.title == MacStrings.macos_social_join_notready_title())
        #expect(card.body == MacStrings.macos_social_join_notready_body())
    }

    @Test func tryAgainTransitionsThroughProbingFeedbackAndEventualSuccess() async throws {
        let destination = try #require(SocialJoinLink.destination(forSpaceRef: Self.plcRef))
        let store = InMemoryHeldSocialJoinStore()
        let probeGate = SocialProbeScript()
        var announcements: [String] = []
        let session = JournalWindowSession(
            resolveHomeBase: { .url("http://127.0.0.1:45678") },
            heldSocialJoinStore: store,
            probeSocialStatus: { _ in await probeGate.next() },
            announceSocialJoinFeedback: { announcements.append($0) }
        )

        // Initial 302 -> State B
        await probeGate.enqueue(.notReady)
        _ = await session.open(destination: destination)
        #expect(session.socialJoinHeldCard?.reason == .notReady)
        #expect(announcements.isEmpty)

        // Retry still 302 -> probing state, then stillNotReady feedback + polite announcement
        let hold302 = await probeGate.enqueueHeld(.notReady)
        let retryTask1 = Task { @MainActor in await session.retrySocialJoin() }
        await hold302.waitUntilStarted()
        #expect(session.socialJoinHeldCard?.isProbing == true)
        #expect(session.socialJoinHeldCard?.feedback == .checking)
        #expect(session.socialJoinHeldCard?.tryAgainTitle == MacStrings.macos_screenshot_checking())
        #expect(session.socialJoinHeldCard?.feedbackText == MacStrings.macos_screenshot_checking())
        // Re-entrant tap while probing is ignored.
        #expect(await session.retrySocialJoin() == nil)
        hold302.release()
        #expect(await retryTask1.value == nil)
        #expect(session.state == .socialJoinHeld)
        #expect(session.socialJoinHeldCard?.reason == .notReady)
        #expect(session.socialJoinHeldCard?.feedback == .stillNotReady)
        #expect(session.socialJoinHeldCard?.feedbackText == MacStrings.macos_social_join_feedback_notready())
        #expect(announcements.last == MacStrings.macos_social_join_feedback_notready())
        #expect(store.load() == Self.plcRef)

        // Retry now returns 404 (setup finished, older journal) -> State A + stillNeedsUpdate
        await probeGate.enqueue(.needsUpdate)
        #expect(await session.retrySocialJoin() == nil)
        #expect(session.state == .socialJoinHeld)
        #expect(session.socialJoinHeldCard?.reason == .needsUpdate)
        #expect(session.socialJoinHeldCard?.feedback == .stillNeedsUpdate)
        #expect(announcements.last == MacStrings.macos_social_join_feedback_needsupdate())
        #expect(store.load() == Self.plcRef)

        // Retry encounters transport/5xx error -> stays on card with unreachable feedback
        await probeGate.enqueue(.unreachable)
        #expect(await session.retrySocialJoin() == nil)
        #expect(session.state == .socialJoinHeld)
        #expect(session.socialJoinHeldCard?.reason == .needsUpdate)
        #expect(session.socialJoinHeldCard?.feedback == .unreachable)
        #expect(announcements.last == MacStrings.macos_social_join_feedback_unreachable())
        #expect(store.load() == Self.plcRef)

        // Background homeBaseChangeToken reload does NOT dismiss card or bypass probe.
        #expect(await session.reloadRetainedDestination() == nil)
        #expect(session.state == .socialJoinHeld)
        #expect(store.load() == Self.plcRef)

        // Retry finally gets 200 -> navigates to join URL and clears held invite!
        await probeGate.enqueue(.supported)
        let command = try #require(await session.retrySocialJoin())
        #expect(command.url.absoluteString == "http://127.0.0.1:45678/app/experiences/?join=" + Self.plcEncoded)
        #expect(session.state == .loading)
        #expect(session.socialJoinHeldCard == nil)
        #expect(store.load() == nil)
    }

    @Test func openYourJournalFromCardOpensRootAndPreservesHeldInviteForLaterReplay() async throws {
        let destination = try #require(SocialJoinLink.destination(forSpaceRef: Self.plcRef))
        for initialResult in [SocialStatusProbeResult.needsUpdate, .notReady] {
            let store = InMemoryHeldSocialJoinStore()
            let probeGate = SocialProbeScript()
            let session = JournalWindowSession(
                resolveHomeBase: { .url("http://127.0.0.1:45678") },
                heldSocialJoinStore: store,
                probeSocialStatus: { _ in await probeGate.next() }
            )

            await probeGate.enqueue(initialResult)
            _ = await session.open(destination: destination)
            #expect(session.state == .socialJoinHeld)
            #expect(store.load() == Self.plcRef)

            // Clicking `open your journal` loads `/` while keeping held invite on disk.
            let rootCommand = try #require(await session.openJournalKeepingHeldInvite())
            #expect(rootCommand.url.absoluteString == "http://127.0.0.1:45678/")
            #expect(session.state == .loading)
            #expect(session.socialJoinHeldCard == nil)
            #expect(store.load() == Self.plcRef)

            // Later normal `open journal` when journal still returns 404/302 keeps invite and opens `/`.
            await probeGate.enqueue(initialResult)
            let stillOld = try #require(await session.open(destination: .root))
            #expect(stillOld.url.absoluteString == "http://127.0.0.1:45678/")
            #expect(session.state == .loading)
            #expect(store.load() == Self.plcRef)

            // Later normal `open journal` once journal supports sharing (200) replays invite and clears it!
            await probeGate.enqueue(.supported)
            let replayed = try #require(await session.open(destination: .root))
            #expect(replayed.url.absoluteString == "http://127.0.0.1:45678/app/experiences/?join=" + Self.plcEncoded)
            #expect(session.state == .loading)
            #expect(store.load() == nil)
        }
    }

    @Test func discardInviteClearsHeldInviteAndNavigatesToRoot() async throws {
        let destination = try #require(SocialJoinLink.destination(forSpaceRef: Self.plcRef))
        let store = InMemoryHeldSocialJoinStore()
        let session = JournalWindowSession(
            resolveHomeBase: { .url("http://127.0.0.1:45678") },
            heldSocialJoinStore: store,
            probeSocialStatus: { _ in .needsUpdate }
        )

        _ = await session.open(destination: destination)
        #expect(session.state == .socialJoinHeld)
        #expect(store.load() == Self.plcRef)

        let root = try #require(await session.discardHeldSocialJoin())
        #expect(root.url.absoluteString == "http://127.0.0.1:45678/")
        #expect(session.state == .loading)
        #expect(session.socialJoinHeldCard == nil)
        #expect(store.load() == nil)
    }

    @Test func initialUnreachableProbeKeepsInviteAndFollowsOfflineOrErrorBehavior() async throws {
        let destination = try #require(SocialJoinLink.destination(forSpaceRef: Self.plcRef))
        let store = InMemoryHeldSocialJoinStore()
        let probeGate = SocialProbeScript()

        // 1. Fresh open with tunnel up + server 500 -> .error, keeps invite, retry re-probes.
        let session = JournalWindowSession(
            resolveHomeBase: { .url("http://127.0.0.1:45678") },
            heldSocialJoinStore: store,
            probeSocialStatus: { _ in await probeGate.next() }
        )
        await probeGate.enqueue(.unreachable)
        #expect(await session.open(destination: destination) == nil)
        #expect(session.state == .error)
        #expect(store.load() == Self.plcRef)

        await probeGate.enqueue(.supported)
        let recovered = try #require(await session.retry())
        #expect(recovered.url.absoluteString == "http://127.0.0.1:45678/app/experiences/?join=" + Self.plcEncoded)
        #expect(store.load() == nil)

        // 2. Existing displayed page + transient failure verdict -> .linkDown, keeps invite.
        let transientVerdict = TunnelLifecycleOwner.reduceConnectionVerdict(
            state: .disconnected,
            presented: .offline,
            hasPersistedPairing: true,
            isTunnelManaged: true
        )
        let linkDownStore = InMemoryHeldSocialJoinStore()
        let verdictBox = OSAllocatedUnfairLock(initialState: TunnelLifecycleOwner.reduceConnectionVerdict(
            state: .connected(localPort: 45678, via: .relay),
            presented: .connected,
            hasPersistedPairing: true,
            isTunnelManaged: true
        ))
        let linkDownSession = JournalWindowSession(
            resolveHomeBase: { .url("http://127.0.0.1:45678") },
            connectionVerdict: { verdictBox.withLock { $0 } },
            heldSocialJoinStore: linkDownStore,
            probeSocialStatus: { _ in
                verdictBox.withLock { $0 = transientVerdict }
                return .unreachable
            }
        )
        let initialPage = try #require(await linkDownSession.open(destination: .root))
        linkDownSession.noteMainFrameCommit(committedURL: initialPage.url)
        linkDownSession.handle(.finished(generation: initialPage.generation))

        #expect(await linkDownSession.open(destination: destination) == nil)
        #expect(linkDownSession.state == .linkDown)
        #expect(linkDownStore.load() == Self.plcRef)

        // 3. Normal open(.root) with held invite + unreachable probe keeps invite and does not open `/`.
        let rootUnreachableSession = JournalWindowSession(
            resolveHomeBase: { .url("http://127.0.0.1:45678") },
            heldSocialJoinStore: linkDownStore,
            probeSocialStatus: { _ in .unreachable }
        )
        #expect(await rootUnreachableSession.open(destination: .root) == nil)
        #expect(rootUnreachableSession.state == .error)
        #expect(linkDownStore.load() == Self.plcRef)
    }

    @Test func normalOpenLinkNeverOverwritesOrClearsHeldSocialInvite() async throws {
        let store = InMemoryHeldSocialJoinStore(initialSpaceRef: Self.plcRef)
        let probeCount = OSAllocatedUnfairLock(initialState: 0)
        let session = JournalWindowSession(
            resolveHomeBase: { .url("http://127.0.0.1:45678") },
            heldSocialJoinStore: store,
            probeSocialStatus: { _ in
                probeCount.withLock { $0 += 1 }
                return .supported
            }
        )

        let openToken = "AZ_DXxmbV9s6MBxO_kTc9Fj2UaJ4a9IqvsmpKuk6fZ6r5i9R7sSEJdl4qzuMUg~090020"
        let openDest = JournalWindowDestination(path: "/app/open/" + openToken)!
        let command = try #require(await session.open(destination: openDest))
        #expect(command.url.absoluteString == "http://127.0.0.1:45678/app/open/" + openToken)
        #expect(probeCount.withLock { $0 } == 0)
        #expect(store.load() == Self.plcRef)

        // Also verify through AppState ingress.
        let state = AppState.forSnapshot(initialTunnelPairing: pairing(), heldSocialJoinStore: store)
        state.showInvalidJournalLinkNotice = { Issue.record("unexpected invalid link notice") }
        state.handleIngressURLString("solstone://open#" + openToken)
        #expect(state.journalOpenIntent?.destination == openDest)
        #expect(store.load() == Self.plcRef)
    }

    @Test func unpairedOrMarkUnconfirmedArrivalPersistsInviteUntilJournalOpens() async throws {
        let store = InMemoryHeldSocialJoinStore()
        let authorized = OSAllocatedUnfairLock(initialState: false)
        let session = JournalWindowSession(
            resolveHomeBase: { .url("http://127.0.0.1:45678") },
            routeAuthority: { authorized.withLock { $0 } },
            heldSocialJoinStore: store,
            probeSocialStatus: { _ in .supported }
        )

        let destination = try #require(SocialJoinLink.destination(forSpaceRef: Self.plcRef))
        #expect(await session.open(destination: destination) == nil)
        #expect(session.state == .held)
        #expect(store.load() == Self.plcRef)

        // Pairing completes later; opening the journal probes and replays the held invite.
        authorized.withLock { $0 = true }
        let replayed = try #require(await session.open(destination: .root))
        #expect(replayed.url.absoluteString == "http://127.0.0.1:45678/app/experiences/?join=" + Self.plcEncoded)
        #expect(store.load() == nil)

        // Mark unconfirmed while window stays open: reloadRetainedDestination probes instead of bypassing.
        let markStore = InMemoryHeldSocialJoinStore()
        let baseBox = OSAllocatedUnfairLock<ResolvedHomeBase>(initialState: .held)
        let markSession = JournalWindowSession(
            resolveHomeBase: { baseBox.withLock { $0 } },
            markHeld: { baseBox.withLock { $0 } == .held },
            heldSocialJoinStore: markStore,
            probeSocialStatus: { _ in .needsUpdate }
        )
        #expect(await markSession.open(destination: destination) == nil)
        #expect(markSession.state == .held)
        #expect(markStore.load() == Self.plcRef)

        baseBox.withLock { $0 = .url("http://127.0.0.1:45678") }
        #expect(await markSession.reloadRetainedDestination() == nil)
        #expect(markSession.state == .socialJoinHeld)
        #expect(markSession.socialJoinHeldCard?.reason == .needsUpdate)
        #expect(markStore.load() == Self.plcRef)
    }

    @Test func legacySameMacJoinShowsHeldCardOn404And302AndReplaysOnOpenJournal() async throws {
        // 1. 404 opens held card intent and preserves ref on disk.
        let store = InMemoryHeldSocialJoinStore()
        let probe = JoinBrowserProbe()
        let state = AppState.forSnapshot(
            config: AppConfig(serverURL: "http://localhost:5015", serverKey: ""),
            journalURLOpener: { url in probe.url = url; return true },
            heldSocialJoinStore: store
        )
        state.showInvalidJournalLinkNotice = { Issue.record("unexpected invalid link notice") }
        state.sameMacJournalOpenRefused = { message in Issue.record("unexpected refusal: \(message)") }
        state.sameMacSocialStatusProbe = { _ in .needsUpdate }
        state.handleIngressURLString(Self.link(Self.plcRef))
        for _ in 0..<200 where state.journalOpenIntent == nil { try? await Task.sleep(for: .milliseconds(5)) }

        let heldIntent = try #require(state.journalOpenIntent)
        #expect(heldIntent.sameMacHeldSocialJoin == SameMacHeldSocialJoinIntent(spaceRef: Self.plcRef, reason: .needsUpdate))
        #expect(store.load() == Self.plcRef)

        // Card session handles retry -> 302 -> 200 browser open + clear + dismiss.
        let sameMacProbeOutcome = OSAllocatedUnfairLock<SameMacSocialStatusProbeOutcome>(initialState: .notReady)
        let openedBrowserTargets = OSAllocatedUnfairLock<[String]>(initialState: [])
        var dismissed = false
        var announcements: [String] = []
        let cardSession = JournalWindowSession(
            resolveHomeBase: { .held },
            routeAuthority: { false },
            heldSocialJoinStore: store,
            probeSameMacSocialStatus: { sameMacProbeOutcome.withLock { $0 } },
            openSameMacBrowserTarget: { target in
                openedBrowserTargets.withLock { $0.append(target) }
                return true
            },
            announceSocialJoinFeedback: { announcements.append($0) },
            dismissWindow: { dismissed = true }
        )
        _ = await cardSession.open(intent: heldIntent)
        #expect(cardSession.state == .socialJoinHeld)
        #expect(cardSession.socialJoinHeldCard?.opensInSameMacBrowser == true)
        #expect(cardSession.socialJoinHeldCard?.reason == .needsUpdate)

        // Open your journal from legacy same-Mac card opens `/` and keeps held invite on disk.
        _ = await cardSession.openJournalKeepingHeldInvite()
        #expect(openedBrowserTargets.withLock { $0 } == ["/"])
        #expect(store.load() == Self.plcRef)

        // Retry gets 302 -> updates card to State B.
        _ = await cardSession.retrySocialJoin()
        #expect(cardSession.socialJoinHeldCard?.reason == .notReady)
        #expect(cardSession.socialJoinHeldCard?.feedback == .stillNotReady)
        #expect(announcements.last == MacStrings.macos_social_join_feedback_notready())
        #expect(store.load() == Self.plcRef)

        // Retry gets 200 -> opens join target in browser, clears invite, dismisses window.
        sameMacProbeOutcome.withLock { $0 = .supported }
        _ = await cardSession.retrySocialJoin()
        #expect(openedBrowserTargets.withLock { $0 } == ["/", "/app/experiences/?join=" + Self.plcEncoded])
        #expect(store.load() == nil)
        #expect(dismissed)

        // 302 arrival shows State B, and discard clears invite + opens `/` + dismisses window.
        state.sameMacSocialStatusProbe = { _ in .notReady }
        let priorID = state.journalOpenIntent?.id
        state.handleIngressURLString(Self.link(Self.webEncoded))
        for _ in 0..<200 where state.journalOpenIntent?.id == priorID { try? await Task.sleep(for: .milliseconds(5)) }
        let stateBIntent = try #require(state.journalOpenIntent)
        #expect(stateBIntent.sameMacHeldSocialJoin == SameMacHeldSocialJoinIntent(spaceRef: Self.webRef, reason: .notReady))
        #expect(store.load() == Self.webRef)

        dismissed = false
        openedBrowserTargets.withLock { $0.removeAll() }
        _ = await cardSession.open(intent: stateBIntent)
        _ = await cardSession.discardHeldSocialJoin()
        #expect(store.load() == nil)
        #expect(openedBrowserTargets.withLock { $0 } == ["/"])
        #expect(dismissed)

        // Unreachable arrival keeps held invite on disk and notifies refusal.
        let refusals = OSAllocatedUnfairLock<[String]>(initialState: [])
        state.showInvalidJournalLinkNotice = { Issue.record("unexpected invalid link notice") }
        state.sameMacJournalOpenRefused = { message in refusals.withLock { $0.append(message) } }
        state.sameMacSocialStatusProbe = { _ in .unreachable }
        state.handleIngressURLString(Self.link(Self.plcRef))
        for _ in 0..<200 where refusals.withLock({ $0.isEmpty }) { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(refusals.withLock { $0 } == [UICopy.SAME_MACHINE_LINK_UNREACHABLE])
        #expect(store.load() == Self.plcRef)
    }

    @Test func pairedSameMacNormalOpenJournalRoutesThroughWindowForHeldInviteReplay() async throws {
        let configs = [
            AppConfig(),
            AppConfig(serverURL: ServiceMode.bundledServiceURL, serverKey: ""),
        ]
        for config in configs {
            let store = InMemoryHeldSocialJoinStore(initialSpaceRef: Self.plcRef)
            let probe = JoinBrowserProbe()
            let posted = OSAllocatedUnfairLock(initialState: false)
            let observer = NotificationCenter.default.addObserver(
                forName: .openJournalWindow,
                object: nil,
                queue: nil
            ) { _ in
                posted.withLock { $0 = true }
            }
            defer { NotificationCenter.default.removeObserver(observer) }

            let state = AppState.forSnapshot(
                config: config,
                initialTunnelPairing: pairing(),
                journalURLOpener: { url in
                    probe.url = url
                    Issue.record("unexpected browser open for paired same-Mac journal")
                    return true
                },
                heldSocialJoinStore: store
            )
            state.sameMacSocialStatusProbe = { _ in
                Issue.record("unexpected same-Mac local HTTP social probe for paired journal")
                return .supported
            }
            state.sameMacBrowserLink = { target, _ in
                probe.target = target
                Issue.record("unexpected same-Mac browser link for paired journal")
                return URL(string: "http://localhost:15915/?auth=one-time")!
            }
            state.showInvalidJournalLinkNotice = { Issue.record("unexpected invalid link notice") }
            state.sameMacJournalOpenRefused = { message in Issue.record("unexpected refusal: \(message)") }

            state.requestOpenJournal(.root)
            let intent = try #require(state.journalOpenIntent)
            #expect(intent.destination == .root)
            #expect(intent.sameMacHeldSocialJoin == nil)
            #expect(posted.withLock { $0 })

            await Task.yield()
            #expect(probe.url == nil)
            #expect(probe.target == nil)
            #expect(store.load() == Self.plcRef)

            let probeGate = SocialProbeScript()
            let session = JournalWindowSession(
                resolveHomeBase: { .url("http://127.0.0.1:45678") },
                heldSocialJoinStore: store,
                probeSocialStatus: { _ in await probeGate.next() }
            )

            // 404: loads `/` and keeps held invite on disk.
            await probeGate.enqueue(.needsUpdate)
            let needsUpdateCommand = try #require(await session.open(intent: intent))
            #expect(needsUpdateCommand.url.absoluteString == "http://127.0.0.1:45678/")
            #expect(session.state == .loading)
            #expect(store.load() == Self.plcRef)

            // 302: loads `/` and keeps held invite on disk.
            await probeGate.enqueue(.notReady)
            let notReadyCommand = try #require(await session.open(intent: intent))
            #expect(notReadyCommand.url.absoluteString == "http://127.0.0.1:45678/")
            #expect(session.state == .loading)
            #expect(store.load() == Self.plcRef)

            // Unreachable (default liveVerdict.failureCause == nil): enters `.error` and keeps invite.
            await probeGate.enqueue(.unreachable)
            #expect(await session.open(intent: intent) == nil)
            #expect(session.state == .error)
            #expect(store.load() == Self.plcRef)

            // 200: loads `/app/experiences/?join=...` and clears held invite on disk.
            await probeGate.enqueue(.supported)
            let supportedCommand = try #require(await session.open(intent: intent))
            #expect(supportedCommand.url.absoluteString == "http://127.0.0.1:45678/app/experiences/?join=" + Self.plcEncoded)
            #expect(session.state == .loading)
            #expect(store.load() == nil)
        }
    }

    @Test func reloadRetainedRootDestinationReplaysHeldInviteOnlyFromHeldOrErrorBeforeContent() async throws {
        // 1. `.held` -> `.unreachable` enters `.error` keeping invite -> `.error` -> `.supported` replays and clears.
        let store1 = InMemoryHeldSocialJoinStore(initialSpaceRef: Self.plcRef)
        let base1 = OSAllocatedUnfairLock<ResolvedHomeBase>(initialState: .held)
        let probeGate1 = SocialProbeScript()
        let session1 = JournalWindowSession(
            resolveHomeBase: { base1.withLock { $0 } },
            heldSocialJoinStore: store1,
            probeSocialStatus: { _ in await probeGate1.next() }
        )

        #expect(await session1.open(destination: .root) == nil)
        #expect(session1.state == .held)
        #expect(store1.load() == Self.plcRef)

        base1.withLock { $0 = .url("http://127.0.0.1:45678") }
        await probeGate1.enqueue(.unreachable)
        #expect(await session1.reloadRetainedDestination() == nil)
        #expect(session1.state == .error)
        #expect(store1.load() == Self.plcRef)

        await probeGate1.enqueue(.supported)
        let replayed = try #require(await session1.reloadRetainedDestination())
        #expect(replayed.url.absoluteString == "http://127.0.0.1:45678/app/experiences/?join=" + Self.plcEncoded)
        #expect(store1.load() == nil)

        // 2. `.held` -> `.needsUpdate` / `.notReady` loads `/` keeping invite;
        //    subsequent same-base reload while `.loading` does NOT interrupt or re-probe;
        //    after content loads (`hasDisplayedContent == true`), base change reloads `/` without probing.
        for nonReadyOutcome in [SocialStatusProbeResult.needsUpdate, .notReady] {
            let store = InMemoryHeldSocialJoinStore(initialSpaceRef: Self.plcRef)
            let base = OSAllocatedUnfairLock<ResolvedHomeBase>(initialState: .held)
            let probeCount = OSAllocatedUnfairLock(initialState: 0)
            let session = JournalWindowSession(
                resolveHomeBase: { base.withLock { $0 } },
                heldSocialJoinStore: store,
                probeSocialStatus: { _ in
                    probeCount.withLock { $0 += 1 }
                    return nonReadyOutcome
                }
            )

            #expect(await session.open(destination: .root) == nil)
            #expect(session.state == .held)

            base.withLock { $0 = .url("http://127.0.0.1:45678") }
            let rootLoad = try #require(await session.reloadRetainedDestination())
            #expect(rootLoad.url.absoluteString == "http://127.0.0.1:45678/")
            #expect(session.state == .loading)
            #expect(store.load() == Self.plcRef)
            #expect(probeCount.withLock { $0 } == 1)

            // Negative twin 1: `.loading` on the same base ignores reload and does not re-probe.
            let priorCommand = session.loadCommand
            let priorGeneration = session.generation
            #expect(await session.reloadRetainedDestination() == nil)
            #expect(session.loadCommand == priorCommand)
            #expect(session.generation == priorGeneration)
            #expect(probeCount.withLock { $0 } == 1)

            // Negative twin 2: once content is displayed on `/`, base rotation reloads `/` without probing.
            session.noteMainFrameCommit(committedURL: rootLoad.url)
            session.handle(.committed(generation: rootLoad.generation))
            session.handle(.finished(generation: rootLoad.generation))
            #expect(session.state == .loaded)

            base.withLock { $0 = .url("http://127.0.0.1:56789") }
            let rotated = try #require(await session.reloadRetainedDestination())
            #expect(rotated.url.absoluteString == "http://127.0.0.1:56789/")
            #expect(probeCount.withLock { $0 } == 1)
            #expect(store.load() == Self.plcRef)
        }
    }

    @Test func legacyUnpairedSameMacNormalOpenJournalProbesOwnJournalAndHandlesOutcomes() async throws {
        let store = InMemoryHeldSocialJoinStore(initialSpaceRef: Self.plcRef)
        let probe = JoinBrowserProbe()
        let state = AppState.forSnapshot(
            config: AppConfig(serverURL: ServiceMode.bundledServiceURL, serverKey: ""),
            journalURLOpener: { url in probe.url = url; return true },
            heldSocialJoinStore: store
        )
        let oneTime = URL(string: "http://localhost:15915/?auth=one-time")!
        let probedAnchors = OSAllocatedUnfairLock<[JournalLocalAnchor]>(initialState: [])
        let linkAnchors = OSAllocatedUnfairLock<[JournalLocalAnchor]>(initialState: [])
        let outcome = OSAllocatedUnfairLock<SameMacSocialStatusProbeOutcome>(initialState: .needsUpdate)
        let refusals = OSAllocatedUnfairLock<[String]>(initialState: [])
        state.sameMacSocialStatusProbe = { anchor in
            probedAnchors.withLock { $0.append(anchor) }
            return outcome.withLock { $0 }
        }
        state.sameMacBrowserLink = { target, anchor in
            probe.target = target
            linkAnchors.withLock { $0.append(anchor) }
            return oneTime
        }
        state.showInvalidJournalLinkNotice = { Issue.record("unexpected invalid link notice") }
        state.sameMacJournalOpenRefused = { message in refusals.withLock { $0.append(message) } }

        // 404: opens `/` normally and keeps held invite on disk.
        state.requestOpenJournal(.root)
        for _ in 0..<200 where probe.url == nil { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(probedAnchors.withLock { $0 } == [.ownJournal])
        #expect(linkAnchors.withLock { $0 } == [.ownJournal])
        #expect(probe.target == "/")
        #expect(store.load() == Self.plcRef)

        // 302: opens `/` normally and keeps held invite on disk.
        probe.url = nil
        probe.target = nil
        outcome.withLock { $0 = .notReady }
        state.requestOpenJournal(.root)
        for _ in 0..<200 where probe.url == nil { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(probe.target == "/")
        #expect(store.load() == Self.plcRef)

        // Not own journal: keeps held invite on disk, does not fetch link or open browser, reports refusal.
        probe.url = nil
        probe.target = nil
        let linksBeforeNotOwn = linkAnchors.withLock { $0.count }
        outcome.withLock { $0 = .notOwnJournal }
        state.requestOpenJournal(.root)
        for _ in 0..<200 where refusals.withLock({ $0.isEmpty }) { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(refusals.withLock { $0 } == [UICopy.LOCAL_JOURNAL_NOT_YOURS])
        #expect(probe.url == nil)
        #expect(probe.target == nil)
        #expect(linkAnchors.withLock { $0.count } == linksBeforeNotOwn)
        #expect(store.load() == Self.plcRef)

        // Unreachable: keeps held invite on disk, does not fetch link or open browser, reports offline refusal.
        probe.url = nil
        probe.target = nil
        refusals.withLock { $0.removeAll() }
        outcome.withLock { $0 = .unreachable }
        state.requestOpenJournal(.root)
        for _ in 0..<200 where refusals.withLock({ $0.isEmpty }) { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(refusals.withLock { $0 } == [UICopy.SAME_MACHINE_LINK_UNREACHABLE])
        #expect(probe.url == nil)
        #expect(probe.target == nil)
        #expect(linkAnchors.withLock { $0.count } == linksBeforeNotOwn)
        #expect(store.load() == Self.plcRef)

        // 200: opens `/app/experiences/?join=...` with `.ownJournal` anchor and clears held invite on disk.
        probe.url = nil
        probe.target = nil
        outcome.withLock { $0 = .supported }
        state.requestOpenJournal(.root)
        for _ in 0..<200 where probe.url == nil { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(probe.target == "/app/experiences/?join=" + Self.plcEncoded)
        #expect(linkAnchors.withLock { $0.last } == .ownJournal)
        #expect(store.load() == nil)
    }

    @Test func backgroundReloadDoesNotInterruptInFlightProbeAndSameMacOpenFailureShowsFeedback() async throws {
        let store = InMemoryHeldSocialJoinStore(initialSpaceRef: Self.plcRef)
        let probeGate = SocialProbeScript()
        let session = JournalWindowSession(
            resolveHomeBase: { .url("http://127.0.0.1:45678") },
            heldSocialJoinStore: store,
            probeSocialStatus: { _ in await probeGate.next() }
        )

        let hold = await probeGate.enqueueHeld(.supported)
        let openTask = Task { @MainActor in await session.open(destination: .root) }
        await hold.waitUntilStarted()
        // Background homeBaseChangeToken reload while probe is in flight must be ignored.
        #expect(await session.reloadRetainedDestination() == nil)
        hold.release()

        let command = try #require(await openTask.value)
        #expect(command.url.absoluteString == "http://127.0.0.1:45678/app/experiences/?join=" + Self.plcEncoded)
        #expect(store.load() == nil)

        // Legacy same-Mac card: clicking `open your journal` while probing unstucks `isProbing`
        // and surfaces unreachable feedback if the browser door cannot open.
        let sameMacStore = InMemoryHeldSocialJoinStore(initialSpaceRef: Self.plcRef)
        let retryHold = ProbeHold()
        var announcements: [String] = []
        let cardSession = JournalWindowSession(
            resolveHomeBase: { .held },
            routeAuthority: { false },
            heldSocialJoinStore: sameMacStore,
            probeSameMacSocialStatus: {
                retryHold.markStarted()
                await retryHold.waitForRelease()
                return .needsUpdate
            },
            openSameMacBrowserTarget: { _ in false },
            announceSocialJoinFeedback: { announcements.append($0) }
        )
        let heldIntent = JournalOpenIntent(
            id: 1,
            destination: try #require(SocialJoinLink.destination(forSpaceRef: Self.plcRef)),
            sameMacHeldSocialJoin: SameMacHeldSocialJoinIntent(spaceRef: Self.plcRef, reason: .needsUpdate)
        )
        _ = await cardSession.open(intent: heldIntent)
        let retryTask = Task { @MainActor in await cardSession.retrySocialJoin() }
        await retryHold.waitUntilStarted()
        #expect(cardSession.socialJoinHeldCard?.isProbing == true)

        _ = await cardSession.openJournalKeepingHeldInvite()
        retryHold.release()
        _ = await retryTask.value

        #expect(cardSession.state == .socialJoinHeld)
        #expect(cardSession.socialJoinHeldCard?.isProbing == false)
        #expect(cardSession.socialJoinHeldCard?.feedback == .unreachable)
        #expect(announcements.last == MacStrings.macos_social_join_feedback_unreachable())
        #expect(sameMacStore.load() == Self.plcRef)
    }

    @Test func heldCardNeverExposesRawRefDIDOrHTTPStatusCodes() throws {
        for reason in [SocialJoinHeldReason.needsUpdate, .notReady] {
            for feedback in [SocialJoinHeldFeedback.none, .checking, .stillNeedsUpdate, .stillNotReady, .unreachable] {
                let card = SocialJoinHeldCardState(spaceRef: Self.plcRef, reason: reason, feedback: feedback)
                let visible = [
                    card.title,
                    card.body,
                    card.tryAgainTitle,
                    card.openJournalTitle,
                    card.discardTitle,
                    card.feedbackText ?? "",
                    card.description,
                    card.debugDescription
                ].joined(separator: "\n")

                for forbidden in [Self.plcRef, Self.plcDID, "at:space", "did:plc", "did:web", "404", "501", "302", "500", "200"] {
                    #expect(!visible.contains(forbidden))
                }
            }
        }
    }

    @Test func journalWindowWiresSocialJoinAXIDsAndNeverLogsSpaceRef() throws {
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while dir.path != "/", !FileManager.default.fileExists(atPath: dir.appendingPathComponent("Package.swift").path) {
            dir.deleteLastPathComponent()
        }
        let windowSource = try String(contentsOf: dir.appendingPathComponent("Sources/solstone/JournalWindow.swift"), encoding: .utf8)
        for id in [
            "AXID.Journal.Browser.socialJoinHeld",
            "AXID.Journal.Browser.socialJoinTryAgain",
            "AXID.Journal.Browser.socialJoinOpenJournal",
            "AXID.Journal.Browser.socialJoinDiscard",
            "AXID.Journal.Browser.socialJoinStatus"
        ] {
            #expect(windowSource.contains(id))
        }
        #expect(JournalWindowAXState.socialJoinHeld.axToken == "social_join_held")
        #expect(AXContract.vocabularies["JournalWindowAXState"]?.contains("social_join_held") == true)

        let supportSource = try String(contentsOf: dir.appendingPathComponent("Sources/solstone/SocialJoinSupport.swift"), encoding: .utf8)
        #expect(!supportSource.contains("Logger."))
    }
}

@MainActor
private final class JoinBrowserProbe: @unchecked Sendable {
    var target: String?
    var url: URL?
}

private final class ProbeHold: @unchecked Sendable {
    private let startedStream: AsyncStream<Void>
    private let startedContinuation: AsyncStream<Void>.Continuation
    private let releaseStream: AsyncStream<Void>
    private let releaseContinuation: AsyncStream<Void>.Continuation

    init() {
        (startedStream, startedContinuation) = AsyncStream<Void>.makeStream()
        (releaseStream, releaseContinuation) = AsyncStream<Void>.makeStream()
    }

    func markStarted() {
        startedContinuation.yield(())
        startedContinuation.finish()
    }

    func waitUntilStarted() async {
        for await _ in startedStream { return }
    }

    func waitForRelease() async {
        for await _ in releaseStream { return }
    }

    func release() {
        releaseContinuation.yield(())
        releaseContinuation.finish()
    }
}

private actor SocialProbeScript {
    private struct Step {
        let result: SocialStatusProbeResult
        let hold: ProbeHold?
    }

    private var steps: [Step] = []

    func enqueue(_ result: SocialStatusProbeResult) {
        steps.append(Step(result: result, hold: nil))
    }

    func enqueueHeld(_ result: SocialStatusProbeResult) -> ProbeHold {
        let hold = ProbeHold()
        steps.append(Step(result: result, hold: hold))
        return hold
    }

    func next() async -> SocialStatusProbeResult {
        guard !steps.isEmpty else { return .unreachable }
        let step = steps.removeFirst()
        if let hold = step.hold {
            hold.markStarted()
            await hold.waitForRelease()
        }
        return step.result
    }
}

private final class OneShotLoopbackHTTPServer: @unchecked Sendable {
    let port: UInt16
    private let listenFD: Int32
    private let lock = OSAllocatedUnfairLock<[String]>(initialState: [])

    var acceptedPaths: [String] {
        lock.withLock { $0 }
    }

    init(rawResponse: String) throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var reuse: Int32 = 1
        Darwin.setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, Darwin.listen(fd, 4) == 0 else {
            Darwin.close(fd)
            throw POSIXError(.EADDRINUSE)
        }

        var boundAddr = sockaddr_in()
        var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let gotName = withUnsafeMutablePointer(to: &boundAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &addrLen)
            }
        }
        guard gotName == 0 else {
            Darwin.close(fd)
            throw POSIXError(.EIO)
        }
        self.port = UInt16(bigEndian: boundAddr.sin_port)
        self.listenFD = fd

        let responseBytes = Array(rawResponse.utf8)
        let lock = self.lock
        Thread.detachNewThread {
            let clientFD = Darwin.accept(fd, nil, nil)
            guard clientFD >= 0 else { return }
            defer { Darwin.close(clientFD) }
            var buffer = [UInt8](repeating: 0, count: 4096)
            let readCount = Darwin.read(clientFD, &buffer, buffer.count)
            if readCount > 0,
               let text = String(bytes: buffer[..<readCount], encoding: .utf8),
               let firstLine = text.components(separatedBy: "\r\n").first {
                let parts = firstLine.split(separator: " ")
                if parts.count >= 2 {
                    let path = String(parts[1])
                    lock.withLock { $0.append(path) }
                }
            }
            responseBytes.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var written = 0
                while written < raw.count {
                    let n = Darwin.write(clientFD, base.advanced(by: written), raw.count - written)
                    if n <= 0 { break }
                    written += n
                }
            }
        }
    }

    func stop() {
        Darwin.shutdown(listenFD, SHUT_RDWR)
        Darwin.close(listenFD)
    }
}
