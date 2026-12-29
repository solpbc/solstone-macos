// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import SolstoneCore

/// What makes the answering journal the right one.
public enum JournalLocalAnchor: Equatable, Sendable {
    /// This account's own journal: its socket and runtime record, or with no socket, the instance id
    /// or setup root stored in a journal folder this account holds.
    case ownJournal
    /// The journal the flow already expects, by instance id.
    case instance(String)
}

/// Where a verified journal answers. Socket when there is one, otherwise TCP on `port`.
public struct JournalLocalRoute: Equatable, Sendable {
    public let socket: String?
    public let port: Int

    public init(socket: String?, port: Int) {
        self.socket = socket
        self.port = port
    }
}

/// Reaches this account's journal over its owner socket, falling back to TCP only when no socket exists.
/// A socket that exists but is refused, belongs to someone else, or answers for a different journal is
/// never a reason to use TCP. Redirects are returned to the caller and never followed.
public struct JournalLocalHTTPClient: Sendable {
    public typealias Exchange = @Sendable (URLRequest, JournalLocalRoute) async throws -> (Data, URLResponse)

    private let ownRoots: @Sendable () async -> [String]
    private let environment: [String: String]
    private let socketExists: @Sendable (String) throws -> Bool
    private let readRecord: @Sendable (String?) throws -> JournalLocalRuntime?
    private let exchange: Exchange

    public init(
        userAgent: String,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        ownRoots: @escaping @Sendable () async -> [String]
    ) {
        self.init(
            environment: environment,
            ownRoots: ownRoots,
            socketExists: JournalLocalEndpoint.socketExists,
            readRecord: JournalLocalEndpoint.runtimeRecord,
            exchange: { try await Self.liveExchange($0, route: $1, userAgent: userAgent) }
        )
    }

    init(
        environment: [String: String],
        ownRoots: @escaping @Sendable () async -> [String],
        socketExists: @escaping @Sendable (String) throws -> Bool,
        readRecord: @escaping @Sendable (String?) throws -> JournalLocalRuntime?,
        exchange: @escaping Exchange
    ) {
        self.environment = environment
        self.ownRoots = ownRoots
        self.socketExists = socketExists
        self.readRecord = readRecord
        self.exchange = exchange
    }

    /// Checks who is answering, then sends. Nothing reaches a journal that didn't pass.
    public func data(for request: URLRequest, anchor: JournalLocalAnchor) async throws -> (Data, URLResponse) {
        try await send(request, via: verify(anchor))
    }

    /// A one-time link that opens `target` (path, query and fragment) in a browser, made by the checked
    /// journal over its owner socket. Each call makes a live link: call it only to open one, and open the
    /// result unchanged. A journal with no socket, or whose socket answers 404 for links, predates the gate
    /// and gets its plain address. Any other failure throws `linkFailed`, never a plain address, because a
    /// gated journal answers a plain address with a page that only says how to open it.
    public func browserLink(path target: String, anchor: JournalLocalAnchor) async throws -> URL {
        let route = try await verify(anchor)
        let plain = URL(string: "http://127.0.0.1:\(route.port)\(target)")
        guard route.socket != nil else {
            guard let plain else { throw JournalLocalHTTPError.unavailable }
            return plain
        }
        var request = Self.request(Self.linkRoute)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["path": target])
        let answer: (Data, URLResponse)
        do {
            answer = try await send(request, via: route)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw JournalLocalHTTPError.linkFailed(MacStrings.macos_journallocalhttpclient_noanswer("\(error)"))
        }
        let status = (answer.1 as? HTTPURLResponse)?.statusCode ?? 0
        switch Self.linkAnswer(status: status, body: answer.0, port: route.port) {
        case .link(let link):
            return link
        case .noLinks:
            guard let plain else { throw JournalLocalHTTPError.unavailable }
            return plain
        case .failed(let cause):
            throw JournalLocalHTTPError.linkFailed(cause)
        }
    }

    static let linkRoute = "/_solstone/browser-link"

    enum LinkAnswer: Equatable {
        /// A one-time link to open unchanged.
        case link(URL)
        /// The journal predates links and its port has no gate.
        case noLinks
        /// Anything else. Never a reason to open a plain address.
        case failed(String)
    }

    /// What the journal's answer to a link request means.
    static func linkAnswer(status: Int, body: Data, port: Int) -> LinkAnswer {
        switch status {
        case 200:
            return oneTimeLink(in: body, port: port).map(LinkAnswer.link) ?? .failed(MacStrings.macos_journallocalhttpclient_theanswerheldno())
        case 404:
            return .noLinks
        default:
            let reason = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["error"] as? String
            return .failed(MacStrings.macos_journallocalhttpclient_status("\(status)", "\(reason ?? MacStrings.macos_localaccess_noreason())"))
        }
    }

    /// Only a one-time link to the checked journal's own port is opened.
    static func oneTimeLink(in body: Data, port: Int) -> URL? {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let text = object["url"] as? String,
              let components = URLComponents(string: text),
              components.scheme == "http",
              components.host == "localhost" || components.host == "127.0.0.1",
              components.port == port,
              components.path == "/",
              components.fragment == nil,
              let items = components.queryItems, items.count == 1, items[0].name == "auth",
              let token = items[0].value, !token.isEmpty
        else { return nil }
        return URL(string: text)
    }

    public func send(_ request: URLRequest, via route: JournalLocalRoute) async throws -> (Data, URLResponse) {
        try await exchange(request, route)
    }

    /// Verifies this account's own journal strictly over its owner Unix socket.
    /// Never falls back to TCP; throws `.unavailable` when no socket exists.
    public func verifySocketOnly() async throws -> JournalLocalRoute {
        try Task.checkCancellation()
        guard let socket = try JournalLocalEndpoint.socketPath(environment: environment),
              let record = try readRecord(socket),
              (1...65535).contains(record.tcpPort),
              record.socketPath == socket,
              !record.generation.isEmpty,
              try socketExists(socket) else {
            throw JournalLocalHTTPError.unavailable
        }
        let route = JournalLocalRoute(socket: socket, port: record.tcpPort)
        try await requireLiveRuntime(matching: record, route: route)
        return route
    }

    public func verify(_ anchor: JournalLocalAnchor) async throws -> JournalLocalRoute {
        try Task.checkCancellation()
        let socket = try JournalLocalEndpoint.socketPath(environment: environment)
        let record = try readRecord(socket)
        if let record {
            guard (1...65535).contains(record.tcpPort), record.socketPath == socket, !record.generation.isEmpty else {
                throw JournalLocalHTTPError.unavailable
            }
        }
        let exists = try socket.map(socketExists) ?? false
        let route = JournalLocalRoute(
            socket: exists ? socket : nil,
            port: record?.tcpPort ?? JournalLocalEndpoint.defaultTCPPort
        )
        if exists {
            guard let record else { throw JournalLocalHTTPError.unavailable }
            try await requireLiveRuntime(matching: record, route: route)
            if case .instance(let expected) = anchor {
                try await requireInstance(expected, route: route)
            }
            return route
        }
        switch anchor {
        case .instance(let expected):
            try await requireInstance(expected, route: route)
        case .ownJournal:
            try await requireOwnJournalOverTCP(record: record, route: route)
        }
        return route
    }

    private func requireLiveRuntime(matching record: JournalLocalRuntime, route: JournalLocalRoute) async throws {
        let (bytes, response) = try await send(Self.request("/_solstone/local-runtime"), via: route)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw JournalLocalHTTPError.unavailable }
        guard let live = try? JSONDecoder().decode(JournalLocalRuntime.self, from: bytes) else {
            throw JournalLocalHTTPError.invalidResponse
        }
        guard Self.sameRoot(live.journalRoot, record.journalRoot), live.generation == record.generation,
              live.socketPath == record.socketPath, live.tcpPort == record.tcpPort else {
            throw JournalLocalHTTPError.notOwnJournal
        }
    }

    private func requireInstance(_ expected: String, route: JournalLocalRoute) async throws {
        let (bytes, response) = try await send(Self.request("/app/link/api/identity"), via: route)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw JournalLocalHTTPError.unavailable }
        guard let answered = Self.instanceID(inJSON: bytes),
              answered.caseInsensitiveCompare(expected) == .orderedSame else {
            throw JournalLocalHTTPError.notOwnJournal
        }
    }

    /// Another account's journal answers with a different instance id, so it never matches. With no
    /// journal folder of this account's own, nothing that answers counts as its own. Connection failures
    /// are thrown as they are: nothing answering is a different state from the wrong thing answering.
    private func requireOwnJournalOverTCP(record: JournalLocalRuntime?, route: JournalLocalRoute) async throws {
        let (bytes, response) = try await send(Self.request("/app/link/api/identity"), via: route)
        var candidates = await ownRoots()
        if let record { candidates.insert(record.journalRoot, at: 0) }
        let roots = candidates.filter(Self.isDirectory)
        let stored = roots.map { (root: $0, ids: Self.storedInstanceIDs(root: $0)) }
        if (response as? HTTPURLResponse)?.statusCode == 200, let answered = Self.instanceID(inJSON: bytes),
           stored.contains(where: { $0.ids.contains { $0.caseInsensitiveCompare(answered) == .orderedSame } }) {
            return
        }
        // A journal still in its first run may have no stored id yet. Its setup state names its folder.
        let unidentified = stored.filter(\.ids.isEmpty).map(\.root)
        if !unidentified.isEmpty,
           let (stateBytes, stateResponse) = try? await send(Self.request("/init/api/state"), via: route),
           (stateResponse as? HTTPURLResponse)?.statusCode == 200,
           let state = try? JSONSerialization.jsonObject(with: stateBytes) as? [String: Any],
           let path = state["journal_path"] as? String,
           unidentified.contains(where: { Self.sameRoot($0, path) }) {
            return
        }
        throw JournalLocalHTTPError.notOwnJournal
    }

    private static func request(_ path: String) -> URLRequest {
        URLRequest(url: URL(string: "http://localhost\(path)")!, timeoutInterval: 5)
    }

    private static func instanceID(inJSON bytes: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              let id = object["instance_id"] as? String, !id.isEmpty else { return nil }
        return id
    }

    private static func storedInstanceIDs(root: String) -> [String] {
        ["link/state.json", "link/ca/state.json"].compactMap { relative in
            let url = URL(fileURLWithPath: root).appendingPathComponent(relative)
            return (try? Data(contentsOf: url)).flatMap(instanceID(inJSON:))
        }
    }

    private static func isDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    static func sameRoot(_ left: String, _ right: String) -> Bool {
        URL(fileURLWithPath: left).resolvingSymlinksInPath().standardizedFileURL ==
            URL(fileURLWithPath: right).resolvingSymlinksInPath().standardizedFileURL
    }

    private static func liveExchange(
        _ request: URLRequest,
        route: JournalLocalRoute,
        userAgent: String
    ) async throws -> (Data, URLResponse) {
        guard let originalURL = request.url, originalURL.scheme == "http",
              ["localhost", "127.0.0.1"].contains(originalURL.host) else { throw JournalLocalHTTPError.unavailable }
        if let socket = route.socket {
            guard try JournalLocalEndpoint.socketExists(socket) else { throw JournalLocalHTTPError.refused }
            do {
                return try await exchangeJournalHTTP(request, socket: socket, userAgent: userAgent, waiting: .fail)
            } catch let error as JournalSocketError {
                switch error {
                case .unavailable: throw JournalLocalHTTPError.unavailable
                case .invalidResponse: throw JournalLocalHTTPError.invalidResponse
                case .timedOut: throw JournalLocalHTTPError.timedOut
                }
            }
        }
        var forwarded = request
        var url = URLComponents(url: originalURL, resolvingAgainstBaseURL: false)!
        url.host = "127.0.0.1"
        url.port = route.port
        forwarded.url = url.url
        forwarded.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        forwarded.httpShouldHandleCookies = false
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        let session = URLSession(configuration: config, delegate: LocalNoRedirectDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: forwarded)
        guard let http = response as? HTTPURLResponse, http.url == forwarded.url,
              let normalized = HTTPURLResponse(
                url: originalURL, statusCode: http.statusCode, httpVersion: "HTTP/1.1",
                headerFields: http.allHeaderFields.reduce(into: [String: String]()) {
                    $0[String(describing: $1.key)] = String(describing: $1.value)
                })
        else { throw JournalLocalHTTPError.unavailable }
        return (data, normalized)
    }
}

private final class LocalNoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}
