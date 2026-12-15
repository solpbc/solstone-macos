// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import MacTestSupport
import SolstoneSPL
import Testing
@testable import solstone

/// Verbatim fixture mirroring `GET /app/sources/api/catalog` as emitted by `solstone-journal`.
let sampleDiscoveryCatalogJSON = #"""
{
  "version": 1,
  "waiting": {
    "repairs_count": 1,
    "staged_reviews": [
      {
        "id": "20261204_120000",
        "source": "dayone",
        "display_name": "Day One",
        "file_name": "DayOne-Export.zip",
        "days": 14,
        "thoughts": 82,
        "href": "/app/import/20261204_120000"
      },
      {
        "id": "20261204_121500",
        "source": "apple_health",
        "display_name": "Apple Health",
        "file_name": "export.zip",
        "days": null,
        "thoughts": null,
        "href": "/app/import/20261204_121500"
      }
    ],
    "active_uploads_count": 0
  },
  "syncs": [
    {
      "slug": "email",
      "name": "email",
      "description": "Gmail or IMAP accounts synced straight into your journal",
      "icon": "mail",
      "status": "attention",
      "status_label": "reconnect",
      "href": "/app/sources/email",
      "synonyms": ["gmail", "imap", "mail", "inbox", "messages"]
    },
    {
      "slug": "photos",
      "name": "photos",
      "description": "Apple Photos library on your journal host",
      "icon": "image",
      "status": "connected",
      "status_label": "connected",
      "href": "/app/sources/photos",
      "synonyms": ["apple photos", "camera roll", "pictures", "icloud", "library"]
    },
    {
      "slug": "granola",
      "name": "Granola",
      "description": "meeting notes and transcripts",
      "icon": "file-text",
      "status": "available",
      "status_label": "available",
      "href": "/app/sources/granola",
      "synonyms": ["meetings", "notes", "transcripts"]
    },
    {
      "slug": "plaud",
      "name": "Plaud",
      "description": "voice recorder transcripts and audio",
      "icon": "mic",
      "status": "available",
      "status_label": "available",
      "href": "/app/sources/plaud",
      "synonyms": ["recorder", "voice", "audio", "transcripts"]
    }
  ],
  "categories": [
    { "slug": "journals", "label": "journals & notes" },
    { "slug": "blogs", "label": "blogs & writing" }
  ],
  "importers": [
    {
      "slug": "day_one",
      "name": "Day One",
      "description": "entries and photos from a Day One JSON export",
      "icon": "book-open",
      "scope_label": "zip or json export",
      "categories": ["journals"],
      "synonyms": ["diary", "journal", "entries"],
      "family": ["Day One"],
      "popular": true,
      "heavy_desktop": false,
      "has_guide": true,
      "accept": ".zip,.json",
      "href": "/app/import/#guide/day_one"
    },
    {
      "slug": "chatgpt",
      "name": "ChatGPT",
      "description": "conversations from your OpenAI data export",
      "icon": "message-square",
      "scope_label": "export zip",
      "categories": ["ai"],
      "synonyms": ["openai", "gpt", "ai chat"],
      "family": ["ChatGPT"],
      "popular": true,
      "heavy_desktop": false,
      "has_guide": true,
      "accept": ".zip",
      "href": "/app/import/#guide/chatgpt"
    },
    {
      "slug": "old_blogs",
      "name": "old blogs",
      "description": "posts and drafts from blog exports",
      "icon": "rss",
      "scope_label": "xml, atom, or zip",
      "categories": ["blogs"],
      "synonyms": ["blog", "posts", "rss", "atom"],
      "family": ["WordPress", "Blogger", "Substack", "Medium"],
      "popular": false,
      "heavy_desktop": false,
      "has_guide": true,
      "accept": ".xml,.atom,.csv,.zip",
      "href": "/app/import/#guide/old_blogs"
    }
  ],
  "devices": [
    {
      "client_id": "sha256:self-mac",
      "label": "studio mac",
      "platform": "macos",
      "kind": "mac",
      "last_seen_at": "2026-12-04T18:00:00Z",
      "active_sources": ["audio", "screen", "obsidian"]
    },
    {
      "client_id": "sha256:other-iphone",
      "label": "pocket iphone",
      "platform": "ios",
      "kind": "iphone",
      "last_seen_at": null,
      "active_sources": ["location", "calendar", "audio"]
    }
  ],
  "devices_unavailable": false,
  "device_sources": [
    {
      "slug": "audio",
      "name": "audio",
      "description": "microphone recordings",
      "icon": "mic",
      "platforms": ["ios", "ipados", "android", "macos", "windows", "linux"],
      "scope_label": "all apps",
      "synonyms": ["microphone", "voice"],
      "active_on": ["sha256:self-mac", "sha256:other-iphone"]
    },
    {
      "slug": "location",
      "name": "location",
      "description": "places and visits from your phone",
      "icon": "map-pin",
      "platforms": ["ios", "ipados", "android"],
      "scope_label": "the solstone app on iphone, ipad, and android",
      "synonyms": ["places", "gps", "visits"],
      "active_on": ["sha256:self-mac", "sha256:other-iphone"]
    },
    {
      "slug": "calendar",
      "name": "calendar",
      "description": "events and meetings from your phone",
      "icon": "calendar",
      "platforms": ["ios", "ipados", "android"],
      "scope_label": "the solstone app on iphone, ipad, and android",
      "synonyms": ["events", "schedule", "meetings"],
      "active_on": ["sha256:other-iphone"]
    },
    {
      "slug": "watch",
      "name": "watch",
      "description": "quick voice notes from your wrist",
      "icon": "watch",
      "platforms": ["ios", "android"],
      "scope_label": "the solstone app on iphone and android",
      "synonyms": ["apple watch", "wrist"],
      "active_on": []
    },
    {
      "slug": "obsidian",
      "name": "Obsidian",
      "description": "markdown notes from a vault",
      "icon": "book-open",
      "platforms": ["ios", "ipados", "android", "macos", "windows", "linux"],
      "scope_label": "all apps",
      "synonyms": ["vault", "markdown", "notes"],
      "active_on": ["sha256:self-mac"]
    }
  ]
}
"""#

func sampleDiscoveryCatalog() throws -> JournalDiscoveryCatalog {
    try JSONDecoder().decode(JournalDiscoveryCatalog.self, from: Data(sampleDiscoveryCatalogJSON.utf8))
}

@MainActor
private final class CatalogTransportFixture: JournalDiscoveryCatalogTransport {
    var calls: [(serverURL: String, locale: String)] = []
    var statusCode = 200
    var payload: JournalDiscoveryCatalog?
    var duringFetch: (() async throws -> Void)?

    func sourcesCatalog(serverURL: String, locale: String) async throws -> JournalDiscoveryCatalog {
        calls.append((serverURL, locale))
        let code = statusCode
        let body = payload
        try await duringFetch?()
        guard code == 200 else {
            throw UploadError.serverError(IngestServerError(statusCode: code))
        }
        if let body { return body }
        return try sampleDiscoveryCatalog()
    }
}

private final class CapturedCatalogHeaders: @unchecked Sendable {
    private let lock = NSLock()
    var locales: [String?] = []
    var paths: [String?] = []

    func record(_ request: URLRequest) {
        lock.withLock {
            locales.append(request.value(forHTTPHeaderField: "X-Solstone-Locale"))
            paths.append(request.url?.path)
        }
    }
}

@Suite("Journal discovery catalog")
struct JournalDiscoveryCatalogTests {
    @Test func verbatimJournalCatalogFixtureDecodesIncludingNullableFieldsAndStringAccept() throws {
        let catalog = try sampleDiscoveryCatalog()
        #expect(catalog.version == 1)
        #expect(catalog.waiting.repairsCount == 1)
        #expect(catalog.waiting.stagedReviews.count == 2)
        #expect(catalog.waiting.stagedReviews[0].days == 14)
        #expect(catalog.waiting.stagedReviews[0].thoughts == 82)
        #expect(catalog.waiting.stagedReviews[1].days == nil)
        #expect(catalog.waiting.stagedReviews[1].thoughts == nil)
        #expect(catalog.importers.first { $0.slug == "old_blogs" }?.accept == ".xml,.atom,.csv,.zip")
        #expect(catalog.devices.first { $0.clientId == "sha256:other-iphone" }?.lastSeenAt == nil)
        #expect(!catalog.devicesUnavailable)
    }

    @Test func malformedCatalogPayloadsFailDecodeInsteadOfFabricatingEmptyState() {
        let missingImporters = #"{"version":1,"waiting":{"repairs_count":0,"staged_reviews":[],"active_uploads_count":0},"syncs":[],"categories":[],"devices":[],"devices_unavailable":false,"device_sources":[]}"#
        #expect(throws: Error.self) {
            _ = try JSONDecoder().decode(JournalDiscoveryCatalog.self, from: Data(missingImporters.utf8))
        }

        let wrongAcceptType = sampleDiscoveryCatalogJSON.replacingOccurrences(of: #""accept": ".zip""#, with: #""accept": [".zip"]"#)
        #expect(throws: Error.self) {
            _ = try JSONDecoder().decode(JournalDiscoveryCatalog.self, from: Data(wrongAcceptType.utf8))
        }
    }

    @Test func uploadClientSendsCatalogRequestWithSingleLocaleHeader() async throws {
        let store = ObserverURLProtocolStore()
        let captured = CapturedCatalogHeaders()
        store.registerRoute(
            matching: { req in
                guard req.httpMethod == "GET", req.url?.path == "/app/sources/api/catalog" else { return false }
                captured.record(req)
                return true
            },
            statusCode: 200,
            body: sampleDiscoveryCatalogJSON
        )
        let client = UploadClient(sessionConfiguration: observerURLProtocolConfiguration(store: store))
        let catalog = try await client.sourcesCatalog(serverURL: "http://127.0.0.1:7654", locale: "es-419")

        #expect(catalog.version == 1)
        #expect(store.requestBodies.count == 1)
        #expect(!captured.paths.isEmpty)
        #expect(Set(captured.paths) == ["/app/sources/api/catalog"])
        #expect(Set(captured.locales) == ["es-419"])
    }

    @Test @MainActor func storeHandlesPairingLifecycle404OfflineRevocationAndReviewCooldownBypass() async throws {
        let fixture = CatalogTransportFixture()
        var currentTime = Date(timeIntervalSince1970: 1_800_000_000)
        let store = JournalDiscoveryCatalogStore(
            transport: fixture,
            localeProvider: { "en-US" },
            now: { currentTime }
        )
        let routeA = SharedSourceRoute(identity: "pair-a", port: 7001, incarnation: 1)

        // Truly unpaired vs paired-but-not-admitted vs missing route
        store.refresh(hasJournal: false, identity: nil, route: nil, force: false)
        #expect(store.state == .unpaired)

        store.refresh(hasJournal: true, identity: nil, route: nil, force: false)
        #expect(store.state == .pairedPending)

        store.refresh(hasJournal: true, identity: "pair-a", route: nil, force: false)
        #expect(store.state == .unavailable(cached: nil))
        #expect(fixture.calls.isEmpty)

        // Loaded with staged reviews: focus refresh within 60s MUST bypass cooldown
        store.refresh(hasJournal: true, identity: "pair-a", route: routeA, force: false)
        await store.waitForPendingWork()
        #expect(fixture.calls.count == 1)
        #expect(fixture.calls[0].locale == "en-US")
        #expect(store.state.catalog?.waiting.stagedReviews.count == 2)

        currentTime.addTimeInterval(10)
        store.refresh(hasJournal: true, identity: "pair-a", route: routeA, force: false)
        await store.waitForPendingWork()
        #expect(fixture.calls.count == 2)

        // Empty staged reviews: automatic refresh within 60s obeys cooldown unless review link opened
        var quietCatalog = try sampleDiscoveryCatalog()
        quietCatalog = JournalDiscoveryCatalog(
            version: quietCatalog.version,
            waiting: .init(repairsCount: 0, stagedReviews: [], activeUploadsCount: 0),
            syncs: quietCatalog.syncs,
            categories: quietCatalog.categories,
            importers: quietCatalog.importers,
            devices: quietCatalog.devices,
            devicesUnavailable: quietCatalog.devicesUnavailable,
            deviceSources: quietCatalog.deviceSources
        )
        fixture.payload = quietCatalog
        store.refresh(hasJournal: true, identity: "pair-a", route: routeA, force: true)
        await store.waitForPendingWork()
        #expect(fixture.calls.count == 3)

        currentTime.addTimeInterval(15)
        store.refresh(hasJournal: true, identity: "pair-a", route: routeA, force: false)
        await store.waitForPendingWork()
        #expect(fixture.calls.count == 3)

        store.noteReviewLinkOpened()
        store.refresh(hasJournal: true, identity: "pair-a", route: routeA, force: false)
        await store.waitForPendingWork()
        #expect(fixture.calls.count == 4)

        // Transient 503 preserves same-pairing cache under `.unavailable(cached:)`
        fixture.statusCode = 503
        store.refresh(hasJournal: true, identity: "pair-a", route: routeA, force: true)
        await store.waitForPendingWork()
        #expect(store.state == .unavailable(cached: quietCatalog))

        // 404 transitions to `.unsupported` and clears cache
        fixture.statusCode = 404
        store.refresh(hasJournal: true, identity: "pair-a", route: routeA, force: true)
        await store.waitForPendingWork()
        #expect(store.state == .unsupported)

        // Switching to new pairing drops old state and discards stale in-flight response
        fixture.statusCode = 200
        let routeB = SharedSourceRoute(identity: "pair-b", port: 7002, incarnation: 2)
        fixture.duringFetch = {
            fixture.duringFetch = nil
            store.syncPairing(hasJournal: true, identity: "pair-b", route: routeB)
        }
        store.refresh(hasJournal: true, identity: "pair-a", route: routeA, force: true)
        await store.waitForPendingWork()
        #expect(store.state.catalog == nil)

        // 403 revokes and wipes cached state
        fixture.statusCode = 403
        store.refresh(hasJournal: true, identity: "pair-b", route: routeB, force: true)
        await store.waitForPendingWork()
        #expect(store.state == .pairedPending)
        #expect(store.state.catalog == nil)
    }

    @Test @MainActor func selfClientIDMatchesClientCertSHA256Fingerprint() throws {
        let base = pairing()
        let withRealCert = StoredPairing(
            instanceID: base.instanceID,
            homeLabel: base.homeLabel,
            relayEndpoint: base.relayEndpoint,
            fingerprint: base.fingerprint,
            clientCertPEM: base.caChainPEM,
            clientKeyPEM: base.clientKeyPEM,
            caChainPEM: base.caChainPEM,
            relayEnrollment: base.relayEnrollment,
            localEndpoints: base.localEndpoints,
            pairedAt: base.pairedAt
        )
        let cert = try #require(try CertChain.certificates(fromPEM: withRealCert.clientCertPEM).first)
        let expected = "sha256:" + CertChain.sha256Fingerprint(of: cert)
        #expect(AppState.selfClientID(from: withRealCert) == expected)
        #expect(AppState.selfClientID(from: base) == nil)
        #expect(AppState.selfClientID(from: nil) == nil)
    }

    @Test func lucideCatalogIconSlugsAndUnknownFallbackMapToNonEmptySFSymbols() {
        let shippedSlugs = [
            "mail", "file-text", "book-open", "book", "map-pin", "heart-pulse",
            "message-square", "message-circle", "monitor", "watch", "activity",
            "rss", "zap", "file", "image", "archive", "mic", "camera",
            "globe", "terminal", "calendar", "folder", "sparkles",
        ]
        for slug in shippedSlugs {
            let symbol = catalogIconSystemName(slug)
            #expect(!symbol.isEmpty, "empty SF Symbol for \(slug)")
            #expect(symbol != "square.grid.2x2", "unmapped shipped Lucide icon \(slug)")
        }
        #expect(catalogIconSystemName("future-unknown-icon") == "square.grid.2x2")
    }

    @Test func dynamicCatalogAndReviewAXIDsMatchContractGrammar() throws {
        let regex = try NSRegularExpression(pattern: AXContract.idPattern)
        let generated = [
            AXID.Deck.addMoreSync("email"),
            AXID.Deck.addMoreSync("apple_photos"),
            AXID.Deck.addMoreImporter("day_one"),
            AXID.Deck.addMoreImporter("google_takeout"),
            AXID.Deck.addMoreImporter("old_blogs"),
            AXID.Deck.addMoreImporter("apple_health"),
            AXID.Deck.addMoreOtherDevice("location"),
            AXID.Deck.importJournalReview("20261204_120000"),
            AXID.Deck.quietRow(.obsidian),
            AXID.Deck.addMoreLocal(.terminal),
            AXID.Deck.addMoreLocalSwitch(.terminal),
        ]
        for id in generated {
            let range = NSRange(id.startIndex..<id.endIndex, in: id)
            #expect(regex.firstMatch(in: id, range: range) != nil, "invalid AXID grammar: \(id)")
        }
    }

    @Test func filterAddMoreCatalogHandlesDuplicateDeviceSourceSlugsSafely() throws {
        let base = try sampleDiscoveryCatalog()
        let duplicate = JournalDiscoveryCatalog(
            version: base.version,
            waiting: base.waiting,
            syncs: base.syncs,
            categories: base.categories,
            importers: base.importers,
            devices: base.devices,
            devicesUnavailable: base.devicesUnavailable,
            deviceSources: base.deviceSources + [
                JournalDiscoveryCatalog.DeviceSourceItem(
                    slug: "audio",
                    name: "audio",
                    description: "extra audio entry",
                    icon: "mic",
                    platforms: ["macos"],
                    scopeLabel: "all apps",
                    synonyms: ["podcastmic"],
                    activeOn: []
                ),
            ]
        )
        let tiles = deriveDeck(DeckInputs())
        let filtered = filterAddMoreCatalog(
            query: "podcastmic",
            tiles: tiles,
            obsidianPeers: [],
            catalog: duplicate,
            selfClientID: "sha256:self-mac"
        )
        #expect(filtered.local.map(\.tile.source) == [.audio])
    }
}
