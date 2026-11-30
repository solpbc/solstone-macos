// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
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
        let session = JournalWindowSession(resolveHomeBase: { .url("http://localhost:45678") })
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
        #expect(notices == 0)

        let opened = state.journalOpenIntent
        state.pendingPairingLink = "existing pairing draft"
        state.handleIngressURLString("solstone://social/join?space=" + Self.plcEncoded + "&space=" + Self.plcEncoded)
        state.handleIngressURLString("solstone://social/leave")
        #expect(notices == 2)
        #expect(state.journalOpenIntent == opened)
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
        state.sameMacBrowserLink = { path, _ in probe.target = path; return oneTime }
        state.handleIngressURLString(Self.link(Self.plcRef))
        for _ in 0..<100 where probe.url == nil { await Task.yield() }
        #expect(probe.target == "/app/experiences/?join=" + Self.plcEncoded)
        #expect(probe.url == oneTime)
        #expect(state.journalOpenIntent == nil)
    }
}

@MainActor
private final class JoinBrowserProbe: @unchecked Sendable {
    var target: String?
    var url: URL?
}
