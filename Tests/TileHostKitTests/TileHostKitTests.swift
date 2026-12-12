// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

@testable import TileHostKit
import Foundation
import WebKit
import XCTest

/// Test-only pin store. Production hosts supply their own `TilePinStore`.
@MainActor
final class TilePinStoreStub: TilePinStore {
    private var values: [TileScope: [String: String]] = [:]

    func get(_ key: String, scope: TileScope) throws -> String? {
        values[scope]?[key]
    }

    func put(_ value: String, key: String, scope: TileScope) throws {
        var bucket = values[scope] ?? [:]
        bucket[key] = value
        values[scope] = bucket
    }
}

@MainActor
final class TileHostKitTests: XCTestCase {
    private let html = Data("<!doctype html><title>tile</title>".utf8)

    func testCIDV1AcceptsValidAssetsAndRejectsTamperedBytesAndBadManifestCID() throws {
        let raw = TilePackage.cidV1(Data("asset".utf8), codec: 0x55)
        let drisl = TilePackage.cidV1(Data("manifest".utf8), codec: 0x71)
        XCTAssertEqual(Array(raw.prefix(4)), [0x01, 0x55, 0x12, 0x20])
        XCTAssertEqual(Array(drisl.prefix(4)), [0x01, 0x71, 0x12, 0x20])
        XCTAssertEqual(raw.count, 36)
        XCTAssertEqual(drisl.count, 36)

        let htmlCID = TilePackage.cidV1(html, codec: 0x55)
        let manifest = Data("{\"v\":1}".utf8)
        let manifestCID = TilePackage.cidV1(manifest, codec: 0x71)
        let good = try TilePackage(
            manifest: manifest,
            expectedCID: manifestCID,
            decode: { _ in [TileResource(path: "/", cid: htmlCID, mime: "text/html")] },
            read: { _ in self.html }
        )
        XCTAssertEqual(good.manifestCID, manifestCID)
        XCTAssertEqual(good.assets["/"]?.data, html)

        XCTAssertThrowsError(try TilePackage(
            entries: [TileResource(path: "/", cid: htmlCID, mime: "text/html")],
            manifestCID: manifestCID,
            read: { _ in Data("tampered".utf8) }
        )) { error in
            XCTAssertEqual(error as? TileHostError, .resourceCIDMismatch("/"))
        }

        XCTAssertThrowsError(try TilePackage(
            manifest: manifest,
            expectedCID: Data(repeating: 0, count: 36),
            decode: { _ in [TileResource(path: "/", cid: htmlCID, mime: "text/html")] },
            read: { _ in self.html }
        )) { error in
            XCTAssertEqual(error as? TileHostError, .manifestCIDMismatch)
        }
    }

    func testPathTraversalMalformedAndReservedPathsAreRejected() throws {
        let rejected: [(String, TileHostError)] = [
            ("../secret", .invalidResourcePath("../secret")),
            ("/../secret", .invalidResourcePath("/../secret")),
            ("/foo/../../etc", .invalidResourcePath("/foo/../../etc")),
            ("/foo/../bar", .invalidResourcePath("/foo/../bar")),
            ("/./hidden", .invalidResourcePath("/./hidden")),
            ("/foo/./bar", .invalidResourcePath("/foo/./bar")),
            ("/foo//bar", .invalidResourcePath("/foo//bar")),
            ("relative", .invalidResourcePath("relative")),
            ("/foo bar", .invalidResourcePath("/foo bar")),
            ("/foo\\bar", .invalidResourcePath("/foo\\bar")),
            ("/%2e%2e/x", .invalidResourcePath("/%2e%2e/x")),
            ("/.well-known/web-tiles/data.js", .reservedPathCollision("/.well-known/web-tiles/data.js")),
            ("/.well-known/web-tiles/solstone.js", .reservedPathCollision("/.well-known/web-tiles/solstone.js")),
            ("/.well-known/web-tiles/pin-store.js", .reservedPathCollision("/.well-known/web-tiles/pin-store.js")),
            ("/.well-known/web-tiles/other", .reservedPathCollision("/.well-known/web-tiles/other")),
        ]
        for (path, expected) in rejected {
            assertRejected(path: path, expected: expected)
        }

        let htmlCID = TilePackage.cidV1(html, codec: 0x55)
        let script = Data("export {}".utf8)
        let scriptCID = TilePackage.cidV1(script, codec: 0x55)
        let pkg = try TilePackage(
            entries: [
                TileResource(path: "/", cid: htmlCID, mime: "text/html"),
                TileResource(path: "/assets/app.js", cid: scriptCID, mime: "text/javascript"),
            ],
            manifestCID: TilePackage.cidV1(Data("ok".utf8), codec: 0x71),
            read: { cid in
                if cid == htmlCID { return self.html }
                if cid == scriptCID { return script }
                throw TileHostError.resourceCIDMismatch("missing")
            }
        )
        XCTAssertEqual(pkg.assets["/assets/app.js"]?.mime, "text/javascript")
    }

    func testAdditionalCSPAcceptsStrictPolicyAndRejectsReportingNonASCIIAndOversize() throws {
        XCTAssertNil(try TilePackage.validateAdditionalCSP(nil))
        XCTAssertNil(try TilePackage.validateAdditionalCSP(""))
        XCTAssertNil(try TilePackage.validateAdditionalCSP("   "))
        XCTAssertThrowsError(try TilePackage.validateAdditionalCSP("\n")) { error in
            XCTAssertEqual(error as? TileHostError, .invalidHeaderValue("content-security-policy"))
        }
        XCTAssertEqual(try TilePackage.validateAdditionalCSP("img-src 'none'"), "img-src 'none'")
        let atLimit = String(repeating: "a", count: 8192)
        XCTAssertEqual(try TilePackage.validateAdditionalCSP(atLimit), atLimit)

        XCTAssertThrowsError(try TilePackage.validateAdditionalCSP(String(repeating: "a", count: 8193))) { error in
            XCTAssertEqual(error as? TileHostError, .invalidHeaderValue("content-security-policy"))
        }
        XCTAssertThrowsError(try TilePackage.validateAdditionalCSP("img-src 'self' café")) { error in
            XCTAssertEqual(error as? TileHostError, .invalidHeaderValue("content-security-policy"))
        }
        for policy in [
            "report-uri https://example.invalid/csp",
            "script-src 'none'; report-to csp-endpoint",
            "Report-URI https://example.invalid/csp",
        ] {
            XCTAssertThrowsError(try TilePackage.validateAdditionalCSP(policy)) { error in
                XCTAssertEqual(error as? TileHostError, .reportingDirectiveRejected, policy)
            }
        }

        let htmlCID = TilePackage.cidV1(html, codec: 0x55)
        let accepted = try TilePackage(
            entries: [
                TileResource(path: "/", cid: htmlCID, mime: "text/html", contentSecurityPolicy: "img-src 'none'"),
            ],
            manifestCID: TilePackage.cidV1(Data("csp".utf8), codec: 0x71),
            read: { _ in self.html }
        )
        XCTAssertEqual(accepted.assets["/"]?.extraCSP, "img-src 'none'")
        XCTAssertThrowsError(try TilePackage(
            entries: [
                TileResource(
                    path: "/",
                    cid: htmlCID,
                    mime: "text/html",
                    contentSecurityPolicy: "report-uri https://example.invalid/csp"
                ),
            ],
            manifestCID: TilePackage.cidV1(Data("csp".utf8), codec: 0x71),
            read: { _ in self.html }
        )) { error in
            XCTAssertEqual(error as? TileHostError, .reportingDirectiveRejected)
        }
    }

    func testSynthesizedHeadersCarryIsolationAndOmitReporting() {
        let expectedCSP =
            "default-src 'none'; " +
            "script-src 'self' 'unsafe-inline'; " +
            "style-src 'self' 'unsafe-inline'; " +
            "img-src 'self' data: blob:; " +
            "font-src 'self' data:; " +
            "media-src 'self' data: blob:; " +
            "connect-src 'self'; " +
            "frame-src 'none'; " +
            "worker-src 'none'; " +
            "form-action 'none'; " +
            "object-src 'none'; " +
            "base-uri 'none'; " +
            "manifest-src 'none'; " +
            "sandbox allow-scripts allow-same-origin; " +
            "webrtc 'block'"
        let expectedPolicy =
            "geolocation=(), camera=(), microphone=(), display-capture=(), " +
            "clipboard-read=(), clipboard-write=(), web-share=(), payment=(), " +
            "publickey-credentials-get=(), publickey-credentials-create=(), " +
            "fullscreen=(), usb=(), serial=(), bluetooth=()"
        XCTAssertEqual(SolstoneTileHost.hostCSP, expectedCSP)
        XCTAssertEqual(SolstoneTileHost.permissionsPolicy, expectedPolicy)

        let headers = SolstoneTileHost.synthesizedHeaders(mime: "text/html", extraCSP: "img-src 'none'")
        XCTAssertEqual(headers["Content-Type"], "text/html")
        XCTAssertEqual(headers["Content-Security-Policy"], expectedCSP + ", img-src 'none'")
        XCTAssertEqual(headers["Connection-Allowlist"], "(response-origin)")
        XCTAssertEqual(headers["Permissions-Policy"], expectedPolicy)
        XCTAssertEqual(headers["X-DNS-Prefetch-Control"], "off")
        XCTAssertEqual(headers["Referrer-Policy"], "no-referrer")
        XCTAssertEqual(headers["X-Content-Type-Options"], "nosniff")
        XCTAssertEqual(headers["Cache-Control"], "no-store")
        for name in ["Report-To", "Reporting-Endpoints", "NEL"] {
            XCTAssertNil(headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame })
        }
        let plain = SolstoneTileHost.synthesizedHeaders(mime: "text/plain", extraCSP: nil)
        XCTAssertEqual(plain["Content-Security-Policy"], expectedCSP)
    }

    func testSolstoneMarkerDispatchAndClosedRejection() throws {
        let htmlCID = TilePackage.cidV1(html, codec: 0x55)
        let pkg = try TilePackage(
            entries: [TileResource(path: "/", cid: htmlCID, mime: "text/html")],
            manifestCID: TilePackage.cidV1(Data("marker".utf8), codec: 0x71),
            read: { _ in self.html }
        )
        let oid = "11111111-2222-4333-8444-555555555555"
        let expectedBody = "export const proto = 'solstone.journal.tile'\nexport const v = 1\n"
        XCTAssertEqual(SolstoneTileHost.solstoneModulePath, "/.well-known/web-tiles/solstone.js")
        XCTAssertEqual(SolstoneTileHost.solstoneModuleSource, expectedBody)

        func resolve(
            _ urlString: String,
            closed: Bool = false,
            isAuthorized: Bool = true,
            method: String? = "GET",
            pinStoreModule: (() -> String)? = nil
        ) -> SolstoneTileHost.SchemeDecision {
            SolstoneTileHost.resolveSchemeRequest(
                closed: closed,
                isAuthorized: isAuthorized,
                method: method,
                url: URL(string: urlString),
                openingID: oid,
                package: pkg,
                dataModule: { "export function listen() {}" },
                pinStoreModule: pinStoreModule
            )
        }

        let markerURL = "tile://\(oid)/.well-known/web-tiles/solstone.js"
        let expectedAsset = TilePackage.Asset(
            data: Data(expectedBody.utf8),
            mime: "text/javascript; charset=utf-8",
            extraCSP: nil
        )
        XCTAssertEqual(resolve(markerURL), .asset(expectedAsset))
        XCTAssertEqual(resolve(markerURL + "#frag"), .asset(expectedAsset))
        XCTAssertEqual(
            resolve("tile://\(oid)/.well-known/web-tiles/data.js"),
            .asset(.init(data: Data("export function listen() {}".utf8), mime: "text/javascript; charset=utf-8", extraCSP: nil))
        )
        XCTAssertEqual(resolve("tile://\(oid)/.well-known/web-tiles/pin-store.js", pinStoreModule: nil), .notFound)
        XCTAssertEqual(
            resolve("tile://\(oid)/.well-known/web-tiles/pin-store.js", pinStoreModule: { "export const get = () => {};" }),
            .asset(.init(data: Data("export const get = () => {};".utf8), mime: "text/javascript; charset=utf-8", extraCSP: nil))
        )
        XCTAssertEqual(resolve("tile://\(oid)/"), .asset(.init(data: html, mime: "text/html", extraCSP: nil)))
        XCTAssertEqual(resolve("tile://\(oid)/.well-known/web-tiles/unknown.js"), .notFound)

        // Closed, deauthorized, non-GET, wrong origin, or query-string requests never degrade to 404.
        XCTAssertEqual(resolve(markerURL, closed: true), .unavailable)
        XCTAssertEqual(resolve(markerURL, isAuthorized: false), .unavailable)
        XCTAssertEqual(resolve(markerURL, method: "POST"), .unavailable)
        XCTAssertEqual(resolve(markerURL + "?x=1"), .unavailable)
        XCTAssertEqual(resolve("tile://other-origin/.well-known/web-tiles/solstone.js"), .unavailable)
    }

    func testContentRuleListJSONIsExactOriginAndCompiles() async throws {
        let uuid = "11111111-2222-4333-8444-555555555555"
        let json = try SolstoneTileHost.buildContentRuleListJSON(originUUID: uuid)
        let rules = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]])
        XCTAssertEqual(rules.count, 4)

        let block = try rule(rules[0])
        XCTAssertEqual(block.filter, ".*")
        XCTAssertNil(block.resourceTypes)
        XCTAssertEqual(block.action, "block")

        let origin = try rule(rules[1])
        XCTAssertEqual(origin.filter, "^tile://\(uuid)/")
        XCTAssertNil(origin.resourceTypes)
        XCTAssertEqual(origin.action, "ignore-previous-rules")

        let blob = try rule(rules[2])
        XCTAssertEqual(blob.filter, "^blob:tile://\(uuid)/")
        XCTAssertEqual(blob.resourceTypes, ["image", "media"])
        XCTAssertEqual(blob.action, "ignore-previous-rules")

        let data = try rule(rules[3])
        XCTAssertEqual(data.filter, "^data:")
        XCTAssertEqual(data.resourceTypes, ["image", "media"])
        XCTAssertEqual(data.action, "ignore-previous-rules")

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tile-rule-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try XCTUnwrap(WKContentRuleListStore(url: dir))
        let compiledList = try await store.compileContentRuleList(
            forIdentifier: "tile-\(uuid)",
            encodedContentRuleList: json
        )
        let compiled = try XCTUnwrap(compiledList)
        XCTAssertEqual(compiled.identifier, "tile-\(uuid)")
    }

    func testFitsJSONPreferenceBoundsAndPinStoreStub() throws {
        XCTAssertTrue(SolstoneTileHost.fitsJSON(["k": "v", "n": 1, "ok": true]))
        XCTAssertTrue(SolstoneTileHost.fitsJSON([:]))
        let dated: [String: Any] = ["when": Date()]
        XCTAssertFalse(SolstoneTileHost.fitsJSON(dated))
        let over = String(repeating: "x", count: SolstoneTileHost.maxMessageBytes)
        XCTAssertFalse(SolstoneTileHost.fitsJSON(["blob": over]))

        XCTAssertTrue(SolstoneTileHost.fitsPreference(key: "a", value: ""))
        XCTAssertFalse(SolstoneTileHost.fitsPreference(key: "", value: "a"))
        XCTAssertTrue(SolstoneTileHost.fitsPreference(
            key: String(repeating: "k", count: SolstoneTileHost.maxPrefKeyBytes),
            value: String(repeating: "v", count: SolstoneTileHost.maxPrefValueBytes)
        ))
        XCTAssertFalse(SolstoneTileHost.fitsPreference(
            key: String(repeating: "k", count: SolstoneTileHost.maxPrefKeyBytes + 1),
            value: "v"
        ))
        XCTAssertFalse(SolstoneTileHost.fitsPreference(
            key: "k",
            value: String(repeating: "v", count: SolstoneTileHost.maxPrefValueBytes + 1)
        ))
        let accent = String(repeating: "é", count: 64)
        XCTAssertEqual(accent.utf8.count, SolstoneTileHost.maxPrefKeyBytes)
        XCTAssertTrue(SolstoneTileHost.fitsPreference(key: accent, value: "1"))
        XCTAssertFalse(SolstoneTileHost.fitsPreference(key: accent + "é", value: "1"))

        let store = TilePinStoreStub()
        let scope = TileScope(
            owner: UUID(),
            pin: UUID(),
            manifestCID: TilePackage.cidV1(Data("m".utf8), codec: 0x71),
            grantGeneration: 3
        )
        XCTAssertTrue(SolstoneTileHost.fitsPreference(key: "theme", value: "dark"))
        try store.put("dark", key: "theme", scope: scope)
        XCTAssertEqual(try store.get("theme", scope: scope), "dark")
        XCTAssertNil(try store.get("absent", scope: scope))
        let other = TileScope(
            owner: scope.owner,
            pin: UUID(),
            manifestCID: scope.manifestCID,
            grantGeneration: scope.grantGeneration
        )
        XCTAssertNil(try store.get("theme", scope: other))
    }

    private func assertRejected(path: String, expected: TileHostError, file: StaticString = #filePath, line: UInt = #line) {
        let htmlCID = TilePackage.cidV1(html, codec: 0x55)
        XCTAssertThrowsError(try TilePackage(
            entries: [TileResource(path: path, cid: htmlCID, mime: "text/html")],
            manifestCID: TilePackage.cidV1(Data("bad-path".utf8), codec: 0x71),
            read: { _ in self.html }
        ), file: file, line: line) { error in
            XCTAssertEqual(error as? TileHostError, expected, file: file, line: line)
        }
    }

    private struct ParsedRule {
        var filter: String?
        var resourceTypes: [String]?
        var action: String?
    }

    private func rule(_ raw: [String: Any]) throws -> ParsedRule {
        let trigger = try XCTUnwrap(raw["trigger"] as? [String: Any])
        let action = try XCTUnwrap(raw["action"] as? [String: Any])
        return ParsedRule(
            filter: trigger["url-filter"] as? String,
            resourceTypes: trigger["resource-type"] as? [String],
            action: action["type"] as? String
        )
    }
}
