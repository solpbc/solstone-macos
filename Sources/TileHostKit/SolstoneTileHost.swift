// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc
//
// QUALIFIED_BASELINE
// Live paired runs: macOS 27.2.1 WebKit 22625.2.8.11.9, iOS 27.2.1
// WebKit 8625.2.8.10.7, iPadOS 26.7.2 WebKit 8624.5.3.10.4.
// Reference SHA-256 d838f3cfe27cb18867384ea0d3310100131f4cac261b57c23fe196d5056040df.
// Invariants: exact-origin content rules, no report-uri/report-to, pending-pull
// bridge in an isolated content world, Lockdown Mode, dead loopback CONNECT
// proxy with failover off, no synthetic user gesture on host push.
// Keep this file byte-identical in solstone-macos and solstone-swift.
//
// Reusable locked-down DASL Web Tile host for macOS (AppKit/SwiftUI),
// iOS and iPadOS (UIKit/SwiftUI) built on public WKWebView APIs.

import CryptoKit
import Darwin
import Foundation
import Network
import WebKit

/// Keeps an ephemeral IPv4 loopback TCP port bound without calling `listen()`,
/// so the kernel rejects every CONNECT attempt with RST and no other local
/// process can occupy the port while the tile's WKWebView exists.
private nonisolated final class RefusalProxyPort: Sendable {
    let port: NWEndpoint.Port
    private let fd: Int32

    init() throws {
        let sock = Darwin.socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard sock >= 0 else { throw TileHostError.proxyReservationFailed }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(sock, sa, len) == 0 && Darwin.getsockname(sock, sa, &len) == 0
            }
        }
        guard ok,
              addr.sin_port != 0,
              let resolved = NWEndpoint.Port(rawValue: UInt16(bigEndian: addr.sin_port))
        else {
            Darwin.close(sock)
            throw TileHostError.proxyReservationFailed
        }
        self.fd = sock
        self.port = resolved
    }

    deinit {
        Darwin.close(fd)
    }
}

public nonisolated enum TileHostError: Error, Sendable, Equatable {
    case manifestTooLarge
    case manifestCIDMismatch
    case tooManyResources
    case invalidResourcePath(String)
    case reservedPathCollision(String)
    case duplicateResourcePath(String)
    case invalidHeaderValue(String)
    case reportingDirectiveRejected
    case resourceTooLarge(String)
    case packageTooLarge
    case resourceCIDMismatch(String)
    case missingHTMLRoot
    case unsupportedOS
    case unauthorized
    case alreadyStarted
    case proxyReservationFailed
    case contentRuleCompileFailed
    case payloadInvalidOrTooLarge
    case notReady
    /// Thrown by a `ReadHandler` when the journal no longer knows the tile's session; the
    /// tile's call rejects with `"session_not_found"` rather than `"denied"`.
    case sessionNotFound
}

/// One decoded MASL Bundle Mode resource entry supplied by the trusted importer.
public nonisolated struct TileResource: Sendable {
    public let path: String
    /// Binary CIDv1 (raw codec 0x55, sha2-256 0x12, length 0x20, 32-byte digest).
    public let cid: Data
    public let mime: String
    /// Optional manifest/resource CSP; may only tighten the host CSP and must
    /// never carry `report-uri` or `report-to`.
    public let contentSecurityPolicy: String?

    public init(path: String, cid: Data, mime: String, contentSecurityPolicy: String? = nil) {
        self.path = path
        self.cid = cid
        self.mime = mime
        self.contentSecurityPolicy = contentSecurityPolicy
    }
}

/// Native authority binding owned by the app — never supplied by tile script.
public nonisolated struct TileScope: Hashable, Sendable {
    public let owner: UUID
    public let pin: UUID
    /// Binary CIDv1 (DAG-CBOR/DRISL codec 0x71, sha2-256).
    public let manifestCID: Data
    public let grantGeneration: UInt64

    public init(owner: UUID, pin: UUID, manifestCID: Data, grantGeneration: UInt64) {
        self.owner = owner
        self.pin = pin
        self.manifestCID = manifestCID
        self.grantGeneration = grantGeneration
    }
}

/// Immutable, integrity-verified Web Tile package ready for local serving.
public nonisolated struct TilePackage: Sendable {
    public nonisolated struct Asset: Sendable, Equatable {
        public let data: Data
        public let mime: String
        public let extraCSP: String?
    }

    public static let maxManifestBytes = 1 * 1024 * 1024
    public static let maxResources = 1024
    public static let maxAssetBytes = 8 * 1024 * 1024
    public static let maxTotalBytes = 32 * 1024 * 1024

    public let manifestCID: Data
    let assets: [String: Asset]

    public static func cidV1(_ bytes: Data, codec: UInt8) -> Data {
        Data([0x01, codec, 0x12, 0x20]) + Data(SHA256.hash(data: bytes))
    }

    public static func validateAdditionalCSP(_ policy: String?) throws -> String? {
        guard let policy else { return nil }
        guard policy.utf8.count <= 8192,
              policy.utf8.allSatisfy({ (0x20..<0x7F).contains($0) })
        else { throw TileHostError.invalidHeaderValue("content-security-policy") }
        let tokens = policy.lowercased().split { ch in
            !(ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-"))
        }
        if tokens.contains("report-uri") || tokens.contains("report-to") {
            throw TileHostError.reportingDirectiveRejected
        }
        let trimmed = policy.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    public init(
        manifest: Data,
        expectedCID: Data,
        decode: (Data) throws -> [TileResource],
        read: (Data) throws -> Data
    ) throws {
        guard manifest.count <= Self.maxManifestBytes else {
            throw TileHostError.manifestTooLarge
        }
        guard Self.cidV1(manifest, codec: 0x71) == expectedCID else {
            throw TileHostError.manifestCIDMismatch
        }
        let entries = try decode(manifest)
        try self.init(entries: entries, manifestCID: expectedCID, read: read)
    }

    /// Construct from pre-authenticated resource entries (verifying every blob CID eagerly).
    public init(
        entries: [TileResource],
        manifestCID: Data,
        read: (Data) throws -> Data
    ) throws {
        guard entries.count <= Self.maxResources else {
            throw TileHostError.tooManyResources
        }
        let allowedChars = CharacterSet(
            charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/._-~"
        )
        var indexed: [String: Asset] = [:]
        var total = 0
        for entry in entries {
            let path = entry.path
            let segments = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
            guard path.hasPrefix("/"),
                  path.unicodeScalars.allSatisfy(allowedChars.contains),
                  path == "/" || segments.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
            else { throw TileHostError.invalidResourcePath(path) }
            guard !path.hasPrefix("/.well-known/web-tiles/") else {
                throw TileHostError.reservedPathCollision(path)
            }
            guard indexed[path] == nil else {
                throw TileHostError.duplicateResourcePath(path)
            }
            guard !entry.mime.isEmpty,
                  entry.mime.utf8.count <= 256,
                  entry.mime.utf8.allSatisfy({ (0x20..<0x7F).contains($0) })
            else { throw TileHostError.invalidHeaderValue("content-type") }
            let cleanCSP = try Self.validateAdditionalCSP(entry.contentSecurityPolicy)
            let bytes = try read(entry.cid)
            guard bytes.count <= Self.maxAssetBytes else {
                throw TileHostError.resourceTooLarge(path)
            }
            guard total <= Self.maxTotalBytes - bytes.count else {
                throw TileHostError.packageTooLarge
            }
            guard Self.cidV1(bytes, codec: 0x55) == entry.cid else {
                throw TileHostError.resourceCIDMismatch(path)
            }
            total += bytes.count
            indexed[path] = Asset(data: bytes, mime: entry.mime, extraCSP: cleanCSP)
        }
        let rootBaseMime = indexed["/"]?.mime.split(separator: ";", maxSplits: 1).first?
            .trimmingCharacters(in: .whitespaces).lowercased()
        guard rootBaseMime == "text/html" else {
            throw TileHostError.missingHTMLRoot
        }
        self.manifestCID = manifestCID
        self.assets = indexed
    }
}

/// Owner-local per-pin preference store scoped strictly to `TileScope`.
/// Implementations must re-check authority and enforce per-pin byte quotas.
@MainActor
public protocol TilePinStore: AnyObject {
    func get(_ key: String, scope: TileScope) throws -> String?
    func put(_ value: String, key: String, scope: TileScope) throws
}

/// Single-opening locked-down WKWebView host for a verified DASL Web Tile.
/// Create a fresh instance per opening and call `close()` synchronously on
/// dismissal, journal lock, owner switch, or grant change.
@MainActor
public final class SolstoneTileHost: NSObject,
    WKNavigationDelegate,
    WKUIDelegate,
    WKURLSchemeHandler,
    WKScriptMessageHandlerWithReply
{
    public typealias ReadHandler = @MainActor (TileScope, [String: Any]) async throws -> [String: Any]

    public static let maxMessageBytes = 64 * 1024
    public static let maxInFlightReads = 16
    public static let maxPrefKeyBytes = 128
    public static let maxPrefValueBytes = 8 * 1024

    public static let solstoneModulePath = "/.well-known/web-tiles/solstone.js"
    public static let solstoneModuleSource =
        "export const proto = 'solstone.journal.tile'\nexport const v = 1\n"

    /// Host-enforced CSP. Allows verified packaged subresources and local data:/blob:
    /// images/media (for journal media handles delivered over tp-data), same-origin
    /// fetch() against verified package files, and inline scripts/styles needed by
    /// standard packaged tiles. Denies all frames, workers, forms, objects, base-uri,
    /// manifests, WebRTC, eval, and every external origin.
    public static let hostCSP =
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

    public static let permissionsPolicy =
        "geolocation=(), camera=(), microphone=(), display-capture=(), " +
        "clipboard-read=(), clipboard-write=(), web-share=(), payment=(), " +
        "publickey-credentials-get=(), publickey-credentials-create=(), " +
        "fullscreen=(), usb=(), serial=(), bluetooth=()"

    public let openingID: String
    public let rootURL: URL
    public private(set) var webView: WKWebView?
    public private(set) var canceledNavigations: [String] = []
    public private(set) var canceledDownloads: [String] = []
    public private(set) var deniedPopups: [String] = []
    /// Called once when the opening retires, whoever retired it (the app, or the tile's
    /// content process ending).
    public var onClosed: (@MainActor () -> Void)?

    private let scope: TileScope
    private let isAuthorized: @MainActor (TileScope) -> Bool
    private var package: TilePackage?
    private var store: TilePinStore?
    private var readHandler: ReadHandler?
    private var onReady: (@MainActor () -> Void)?
    private let proxyPort: RefusalProxyPort
    private let bridgeName: String
    private let bridgeToken: String
    private let contentWorld: WKContentWorld
    private var ruleStoreDir: URL?
    private var started = false
    private var closed = false
    private var allowInitialNav = true
    private var isReady = false
    private var inFlight: [UUID: Task<Void, Never>] = [:]
    private var pendingPull: (@MainActor @Sendable (Any?, String?) -> Void)?
    private var queuedPushes: [[String: Any]] = []
    private static let maxQueuedPushes = 64

    /// Optional override of the `tile://<id>/` host solely for fixed-origin
    /// storage-isolation qualification tests. Production callers leave this nil.
    public init(
        package: TilePackage,
        scope: TileScope,
        store: TilePinStore?,
        isAuthorized: @escaping @MainActor (TileScope) -> Bool,
        read: ReadHandler?,
        onReady: (@MainActor () -> Void)? = nil,
        fixedOpeningIDForTesting: String? = nil
    ) throws {
        #if os(iOS)
        guard #available(iOS 18.4, *) else { throw TileHostError.unsupportedOS }
        #endif
        guard package.manifestCID == scope.manifestCID, isAuthorized(scope) else {
            throw TileHostError.unauthorized
        }
        let oid = (fixedOpeningIDForTesting ?? UUID().uuidString).lowercased()
        guard let url = URL(string: "tile://\(oid)/"), url.scheme == "tile", url.host == oid else {
            throw TileHostError.invalidResourcePath(oid)
        }
        self.openingID = oid
        self.rootURL = url
        self.scope = scope
        self.package = package
        self.store = store
        self.readHandler = read
        self.onReady = onReady
        self.isAuthorized = isAuthorized
        self.proxyPort = try RefusalProxyPort()
        self.bridgeName = "solTile_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        self.bridgeToken = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        self.contentWorld = WKContentWorld.world(name: "solstone-tile-\(oid)")
        super.init()
    }

    public static func synthesizedHeaders(mime: String, extraCSP: String?) -> [String: String] {
        let csp = extraCSP.map { hostCSP + ", " + $0 } ?? hostCSP
        return [
            "Content-Type": mime,
            "Content-Security-Policy": csp,
            "Connection-Allowlist": "(response-origin)",
            "Permissions-Policy": permissionsPolicy,
            "X-DNS-Prefetch-Control": "off",
            "Referrer-Policy": "no-referrer",
            "X-Content-Type-Options": "nosniff",
            "Cache-Control": "no-store",
        ]
    }

    public func open(frame: CGRect = CGRect(x: 0, y: 0, width: 640, height: 480)) async throws -> WKWebView {
        guard !started, !closed, package != nil, isAuthorized(scope) else {
            throw TileHostError.alreadyStarted
        }
        started = true

        // Exact-origin catch-all content rule list: blocks every URL (including DNS-prefetch
        // and preconnect hints in WebKit's Ping category, plus any OTHER tile://<uuid>/ host),
        // then exempts ONLY this opening's exact origin.
        let rulesJSON = try Self.buildContentRuleListJSON(originUUID: openingID)
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("solstone-tile-rules-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        self.ruleStoreDir = tmpDir
        guard let ruleStore = WKContentRuleListStore(url: tmpDir),
              let ruleList = try await ruleStore.compileContentRuleList(
                  forIdentifier: "tile-\(openingID)",
                  encodedContentRuleList: rulesJSON
              )
        else {
            close()
            throw TileHostError.contentRuleCompileFailed
        }
        guard !closed, package != nil, isAuthorized(scope) else {
            close()
            throw TileHostError.unauthorized
        }

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        var proxy = ProxyConfiguration(
            httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: proxyPort.port)
        )
        proxy.allowFailover = false
        proxy.excludedDomains = []
        config.websiteDataStore.proxyConfigurations = [proxy]

        config.setURLSchemeHandler(self, forURLScheme: "tile")
        config.defaultWebpagePreferences.isLockdownModeEnabled = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.preferences.isFraudulentWebsiteWarningEnabled = false
        if #available(macOS 15.0, iOS 18.0, *) {
            config.writingToolsBehavior = .none
        }
        config.allowsAirPlayForMediaPlayback = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        #if os(iOS)
        config.allowsPictureInPictureMediaPlayback = false
        config.dataDetectorTypes = []
        #endif

        config.userContentController.add(ruleList)
        // Defense-in-depth page-world hardening across all frames (incl. about:blank / srcdoc).
        let docStart = """
        (() => {
          for (const k of ['RTCPeerConnection', 'webkitRTCPeerConnection', 'RTCDataChannel']) {
            try { Object.defineProperty(globalThis, k, { value: undefined, writable: false, configurable: false }); } catch (_) {}
          }
          try {
            Object.defineProperty(Navigator.prototype, 'geolocation', { value: undefined, writable: false, configurable: false });
          } catch (_) {}
        })();
        """
        config.userContentController.addUserScript(
            WKUserScript(source: docStart, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
        )
        // Register raw WKScriptMessageHandlerWithReply ONLY in a private isolated WKContentWorld
        // so `window.webkit` is never exposed into the untrusted tile's page world.
        let relayJS = """
        (() => {
          const tok = \(Self.jsLiteral(bridgeToken));
          const expectedOrigin = \(Self.jsLiteral("tile://\(openingID)"));
          const port = window.webkit.messageHandlers[\(Self.jsLiteral(bridgeName))];
          let pullStarted = false;
          async function pullLoop() {
            while (true) {
              let msg;
              try {
                msg = await port.postMessage({ action: 'solstone-internal-pull', payload: null });
              } catch (_) {
                return;
              }
              if (msg !== null && msg !== undefined) {
                window.postMessage({ __sol: tok, dir: 'push', payload: msg }, expectedOrigin);
              }
            }
          }
          window.addEventListener('message', async ev => {
            if (ev.source !== window || ev.origin !== expectedOrigin) return;
            const d = ev.data;
            if (!d || typeof d !== 'object' || d.__sol !== tok || d.dir !== 'up') return;
            const id = d.id;
            try {
              const val = await port.postMessage({ action: d.action, payload: d.payload });
              if (d.action === 'tiles-protocol-up-data-ready' && !pullStarted) {
                pullStarted = true;
                pullLoop();
              }
              window.postMessage({ __sol: tok, dir: 'reply', id, ok: true, value: val }, expectedOrigin);
            } catch (e) {
              const msg = (e && e.message) ? String(e.message) : String(e);
              window.postMessage({ __sol: tok, dir: 'reply', id, ok: false, error: msg }, expectedOrigin);
            }
          });
        })();
        """
        config.userContentController.addUserScript(
            WKUserScript(source: relayJS, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: contentWorld)
        )
        config.userContentController.addScriptMessageHandler(self, contentWorld: contentWorld, name: bridgeName)

        let view = WKWebView(frame: frame, configuration: config)
        view.isInspectable = false
        view.allowsLinkPreview = false
        view.navigationDelegate = self
        view.uiDelegate = self
        self.webView = view
        view.load(URLRequest(url: rootURL))
        return view
    }

    /// Push an unsolicited JSON payload to a ready tile over DASL `tp-data`.
    /// Delivered by resolving a pending `WKScriptMessageHandlerWithReply` pull
    /// rather than `callAsyncJavaScript` so WebKit NEVER grants a synthetic
    /// `UserGestureIndicator` to the tile on an unsolicited host push.
    public func send(_ payload: [String: Any]) async throws {
        guard !closed, webView != nil, isReady, isAuthorized(scope) else {
            throw TileHostError.notReady
        }
        guard Self.fitsJSON(payload) else {
            throw TileHostError.payloadInvalidOrTooLarge
        }
        if let waiter = pendingPull {
            pendingPull = nil
            waiter(payload, nil)
        } else {
            guard queuedPushes.count < Self.maxQueuedPushes else {
                throw TileHostError.payloadInvalidOrTooLarge
            }
            queuedPushes.append(payload)
        }
    }

    /// Immediately retire the opening: cancel pending reads, detach handlers,
    /// remove the view, and clean up the temporary compiled content-rule store.
    public func close() {
        let wasClosed = closed
        closed = true
        isReady = false
        package = nil
        store = nil
        readHandler = nil
        onReady = nil
        for (_, task) in inFlight {
            task.cancel()
        }
        inFlight.removeAll()
        if let waiter = pendingPull {
            pendingPull = nil
            waiter(nil, "closed")
        }
        queuedPushes.removeAll()
        if let view = webView {
            view.isHidden = true
            view.stopLoading()
            view.navigationDelegate = nil
            view.uiDelegate = nil
            view.configuration.userContentController.removeAllContentRuleLists()
            view.configuration.userContentController.removeAllUserScripts()
            view.configuration.userContentController.removeScriptMessageHandler(
                forName: bridgeName,
                contentWorld: contentWorld
            )
            view.removeFromSuperview()
        }
        webView = nil
        if let dir = ruleStoreDir {
            try? FileManager.default.removeItem(at: dir)
            ruleStoreDir = nil
        }
        if !wasClosed, let closedCallback = onClosed {
            onClosed = nil
            closedCallback()
        }
    }

    private func dataModuleSource() -> String {
        let tok = Self.jsLiteral(bridgeToken)
        let orig = Self.jsLiteral("tile://\(openingID)")
        return """
        const tok = \(tok);
        const expectedOrigin = \(orig);
        const listeners = new Set();
        const pending = new Map();
        let seq = 0;
        window.addEventListener('message', ev => {
          if (ev.source !== window || ev.origin !== expectedOrigin) return;
          const d = ev.data;
          if (!d || typeof d !== 'object' || d.__sol !== tok) return;
          if (d.dir === 'reply' && pending.has(d.id)) {
            const p = pending.get(d.id);
            pending.delete(d.id);
            if (d.ok) p.resolve(d.value);
            else p.reject(new Error(d.error || 'denied'));
          } else if (d.dir === 'push') {
            for (const fn of Array.from(listeners)) {
              try { fn(d.payload); } catch (_) {}
            }
          }
        });
        const call = (action, payload) => new Promise((resolve, reject) => {
          const id = 'd' + (++seq);
          pending.set(id, { resolve, reject });
          window.postMessage({ __sol: tok, dir: 'up', id, action, payload }, expectedOrigin);
        });
        export function addDataHandler(handler) {
          if (typeof handler === 'function') listeners.add(handler);
        }
        export function removeDataHandler(handler) {
          listeners.delete(handler);
        }
        export function listen() {
          return call('tiles-protocol-up-data-ready', null);
        }
        export async function sendData(payload) {
          const reply = await call('tiles-protocol-up-data-payload', payload);
          if (reply !== null && reply !== undefined) {
            for (const fn of Array.from(listeners)) {
              try { fn(reply); } catch (_) {}
            }
          }
          return reply;
        }
        """
    }

    private func pinStoreModuleSource() -> String {
        let tok = Self.jsLiteral(bridgeToken)
        let orig = Self.jsLiteral("tile://\(openingID)")
        return """
        const tok = \(tok);
        const expectedOrigin = \(orig);
        const pending = new Map();
        let seq = 0;
        window.addEventListener('message', ev => {
          if (ev.source !== window || ev.origin !== expectedOrigin) return;
          const d = ev.data;
          if (!d || typeof d !== 'object' || d.__sol !== tok || d.dir !== 'reply') return;
          if (!pending.has(d.id)) return;
          const p = pending.get(d.id);
          pending.delete(d.id);
          if (d.ok) p.resolve(d.value);
          else p.reject(new Error(d.error || 'denied'));
        });
        const call = (action, payload) => new Promise((resolve, reject) => {
          const id = 'p' + (++seq);
          pending.set(id, { resolve, reject });
          window.postMessage({ __sol: tok, dir: 'up', id, action, payload }, expectedOrigin);
        });
        export const get = key => call('solstone-pin-get', { key });
        export const put = (key, value) => call('solstone-pin-put', { key, value });
        """
    }

    private static func jsLiteral(_ s: String) -> String {
        let data = try! JSONSerialization.data(withJSONObject: [s])
        let str = String(decoding: data, as: UTF8.self)
        return String(str.dropFirst().dropLast())
    }

    /// Exact-origin content rules compiled for one opening. The JSON object is the
    /// one `open()` passes to `WKContentRuleListStore`.
    internal static func buildContentRuleListJSON(originUUID: String) throws -> String {
        let rulesObj: [[String: Any]] = [
            ["trigger": ["url-filter": ".*"], "action": ["type": "block"]],
            ["trigger": ["url-filter": "^tile://\(originUUID)/"], "action": ["type": "ignore-previous-rules"]],
            [
                "trigger": ["url-filter": "^blob:tile://\(originUUID)/", "resource-type": ["image", "media"]],
                "action": ["type": "ignore-previous-rules"],
            ],
            [
                "trigger": ["url-filter": "^data:", "resource-type": ["image", "media"]],
                "action": ["type": "ignore-previous-rules"],
            ],
        ]
        let rulesData = try JSONSerialization.data(withJSONObject: rulesObj)
        return String(decoding: rulesData, as: UTF8.self)
    }

    /// Key length is 1...maxPrefKeyBytes UTF-8 bytes and value length is at most
    /// maxPrefValueBytes. An empty value always fits, so a get (no value yet)
    /// passes "" and still enforces the key bound.
    internal static func fitsPreference(key: String, value: String) -> Bool {
        (1...maxPrefKeyBytes).contains(key.utf8.count)
            && value.utf8.count <= maxPrefValueBytes
    }

    internal static func fitsJSON(_ obj: [String: Any]) -> Bool {
        guard JSONSerialization.isValidJSONObject(obj),
              let data = try? JSONSerialization.data(withJSONObject: obj)
        else { return false }
        return data.count <= maxMessageBytes
    }

    private func matchesRootWithoutFragment(_ url: URL?) -> Bool {
        guard let url else { return false }
        var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        comps?.fragment = nil
        return comps?.url == rootURL
    }

    // MARK: - WKScriptMessageHandlerWithReply

    public func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage,
        replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void
    ) {
        guard !closed,
              let view = webView,
              message.webView === view,
              message.frameInfo.isMainFrame,
              matchesRootWithoutFragment(message.frameInfo.request.url),
              isAuthorized(scope),
              let body = message.body as? [String: Any],
              let action = body["action"] as? String
        else {
            replyHandler(nil, "closed")
            return
        }

        if action == "tiles-protocol-up-data-ready" {
            isReady = true
            replyHandler(true, nil)
            let cb = onReady
            Task { @MainActor in cb?() }
            return
        }

        if action == "solstone-internal-pull" {
            guard isReady else {
                replyHandler(nil, "invalid")
                return
            }
            if !queuedPushes.isEmpty {
                replyHandler(queuedPushes.removeFirst(), nil)
            } else if pendingPull != nil {
                replyHandler(nil, "busy")
            } else {
                pendingPull = replyHandler
            }
            return
        }

        guard isReady,
              let payload = body["payload"] as? [String: Any],
              Self.fitsJSON(payload)
        else {
            replyHandler(nil, "invalid")
            return
        }

        if action == "tiles-protocol-up-data-payload" {
            guard let reader = readHandler, inFlight.count < Self.maxInFlightReads else {
                replyHandler(nil, "unavailable")
                return
            }
            let reqID = UUID()
            let boundScope = scope
            inFlight[reqID] = Task { [weak self, weak view] in
                defer { self?.inFlight.removeValue(forKey: reqID) }
                do {
                    guard !Task.isCancelled,
                          let self, !self.closed,
                          let view, self.webView === view,
                          self.isAuthorized(boundScope)
                    else { throw TileHostError.unauthorized }
                    let reply = try await reader(boundScope, payload)
                    guard !Task.isCancelled,
                          !self.closed,
                          self.webView === view,
                          self.isAuthorized(boundScope),
                          Self.fitsJSON(reply)
                    else { throw TileHostError.unauthorized }
                    replyHandler(reply, nil)
                } catch TileHostError.sessionNotFound {
                    replyHandler(nil, "session_not_found")
                } catch {
                    replyHandler(nil, "denied")
                }
            }
            return
        }

        guard let store else {
            replyHandler(nil, "unavailable")
            return
        }
        guard let key = payload["key"] as? String,
              Self.fitsPreference(key: key, value: "")
        else {
            replyHandler(nil, "invalid_key")
            return
        }
        do {
            switch action {
            case "solstone-pin-get":
                replyHandler(try store.get(key, scope: scope) as Any? ?? NSNull(), nil)
            case "solstone-pin-put":
                guard let value = payload["value"] as? String,
                      Self.fitsPreference(key: key, value: value)
                else {
                    replyHandler(nil, "invalid_value")
                    return
                }
                try store.put(value, key: key, scope: scope)
                replyHandler(true, nil)
            default:
                replyHandler(nil, "unsupported")
            }
        } catch {
            replyHandler(nil, "denied")
        }
    }

    // MARK: - WKURLSchemeHandler

    internal enum SchemeDecision: Equatable {
        case unavailable
        case notFound
        case asset(TilePackage.Asset)
    }

    internal static func resolveSchemeRequest(
        closed: Bool,
        isAuthorized: Bool,
        method: String?,
        url: URL?,
        openingID: String,
        package: TilePackage?,
        dataModule: () -> String,
        pinStoreModule: (() -> String)?
    ) -> SchemeDecision {
        guard !closed,
              let package,
              isAuthorized,
              method == "GET",
              let url,
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              comps.query == nil,
              comps.scheme == "tile",
              comps.host == openingID
        else {
            return .unavailable
        }
        let path = comps.percentEncodedPath
        let expectedPrefix = "tile://\(openingID)"
        var noFrag = comps
        noFrag.fragment = nil
        guard noFrag.string == expectedPrefix + path else {
            return .unavailable
        }

        switch path {
        case "/.well-known/web-tiles/data.js":
            return .asset(.init(data: Data(dataModule().utf8), mime: "text/javascript; charset=utf-8", extraCSP: nil))
        case Self.solstoneModulePath:
            return .asset(.init(data: Data(Self.solstoneModuleSource.utf8), mime: "text/javascript; charset=utf-8", extraCSP: nil))
        case "/.well-known/web-tiles/pin-store.js":
            if let pinStoreModule {
                return .asset(.init(data: Data(pinStoreModule().utf8), mime: "text/javascript; charset=utf-8", extraCSP: nil))
            }
            return .notFound
        default:
            if let asset = package.assets[path] {
                return .asset(asset)
            }
            return .notFound
        }
    }

    public func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard webView === self.webView,
              let url = urlSchemeTask.request.url
        else {
            urlSchemeTask.didFailWithError(URLError(.resourceUnavailable))
            return
        }

        let decision = Self.resolveSchemeRequest(
            closed: closed,
            isAuthorized: isAuthorized(scope),
            method: urlSchemeTask.request.httpMethod,
            url: url,
            openingID: openingID,
            package: package,
            dataModule: { self.dataModuleSource() },
            pinStoreModule: store != nil ? { self.pinStoreModuleSource() } : nil
        )

        let asset: TilePackage.Asset
        switch decision {
        case .unavailable:
            urlSchemeTask.didFailWithError(URLError(.resourceUnavailable))
            return
        case .notFound:
            let notFound = HTTPURLResponse(
                url: url,
                statusCode: 404,
                httpVersion: "HTTP/1.1",
                headerFields: Self.synthesizedHeaders(mime: "text/plain; charset=utf-8", extraCSP: nil)
            )!
            urlSchemeTask.didReceive(notFound)
            urlSchemeTask.didReceive(Data())
            urlSchemeTask.didFinish()
            return
        case .asset(let resolved):
            asset = resolved
        }
        let headers = Self.synthesizedHeaders(mime: asset.mime, extraCSP: asset.extraCSP)
        guard let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        ) else {
            urlSchemeTask.didFailWithError(URLError(.badServerResponse))
            return
        }
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(asset.data)
        urlSchemeTask.didFinish()
    }

    public func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}

    // MARK: - WKNavigationDelegate

    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        let reqURL = navigationAction.request.url
        let isAllowedInitial =
            !closed &&
            webView === self.webView &&
            package != nil &&
            isAuthorized(scope) &&
            allowInitialNav &&
            navigationAction.targetFrame?.isMainFrame == true &&
            reqURL == rootURL &&
            !navigationAction.shouldPerformDownload
        if isAllowedInitial {
            allowInitialNav = false
            decisionHandler(.allow)
        } else {
            let desc = reqURL?.absoluteString ?? "<nil>"
            if navigationAction.shouldPerformDownload {
                canceledDownloads.append(desc)
            } else {
                canceledNavigations.append(desc)
            }
            decisionHandler(.cancel)
        }
    }

    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void
    ) {
        let allow =
            !closed &&
            webView === self.webView &&
            isAuthorized(scope) &&
            navigationResponse.isForMainFrame &&
            navigationResponse.response.url == rootURL &&
            navigationResponse.canShowMIMEType
        decisionHandler(allow ? .allow : .cancel)
    }

    public func webView(
        _ webView: WKWebView,
        navigationAction: WKNavigationAction,
        didBecome download: WKDownload
    ) {
        canceledDownloads.append(navigationAction.request.url?.absoluteString ?? "<download>")
        download.cancel { _ in }
    }

    public func webView(
        _ webView: WKWebView,
        navigationResponse: WKNavigationResponse,
        didBecome download: WKDownload
    ) {
        canceledDownloads.append(navigationResponse.response.url?.absoluteString ?? "<download>")
        download.cancel { _ in }
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        close()
    }

    // MARK: - WKUIDelegate

    public func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        deniedPopups.append(navigationAction.request.url?.absoluteString ?? "<nil>")
        return nil
    }

    public func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void
    ) {
        decisionHandler(.deny)
    }

    @available(iOS 18.4, *)
    public func webView(
        _ webView: WKWebView,
        runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void
    ) {
        completionHandler(nil)
    }

    @available(iOS 27.0, macOS 27.0, *)
    public func webView(
        _ webView: WKWebView,
        requestGeolocationPermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void
    ) {
        decisionHandler(.deny)
    }

    public func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable () -> Void
    ) {
        completionHandler()
    }

    public func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        completionHandler(false)
    }

    public func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable (String?) -> Void
    ) {
        completionHandler(nil)
    }
}
