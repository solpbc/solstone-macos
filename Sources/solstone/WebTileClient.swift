// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation

/// The tile routes on the paired journal, over the loopback tunnel. Its own pool of two
/// connections, so the control (4), ingest (2) and tile (2) pools together stay inside the
/// tunnel's deployed eight-stream floor. No URL cache and no stored cookies: session traffic is
/// never kept on this Mac.
@MainActor
final class WebTileClient: WebTileTransport {
    static let connectionsPerHost = 2
    static let maxDescriptorBytes = 512 * 1024
    static let maxBlobBytes = 8 * 1024 * 1024
    /// A `tile_reply` is at most 64 KiB; the relay wrapper adds a little.
    static let maxDataReplyBytes = 80 * 1024
    static let maxControlBytes = 64 * 1024

    static let sharedSession: URLSession = {
        let config = BoundedLoopbackClient.makeSessionConfiguration()
        config.httpMaximumConnectionsPerHost = connectionsPerHost
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60
        return BoundedLoopbackClient.makeSession(configuration: config)
    }()

    let base: String
    private let session: URLSession

    init(base: String, session: URLSession = WebTileClient.sharedSession) {
        self.base = base
        self.session = session
    }

    private func request(_ path: String, method: String, body: Data? = nil) throws -> URLRequest {
        guard let url = URL(string: base + path), url.host == "127.0.0.1" else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        request.attachLoopbackCapability()
        return request
    }

    private func run(_ request: URLRequest, maxBytes: Int, deadline: Duration = .seconds(30)) async throws -> WebTileHTTPReply {
        do {
            let (data, response) = try await BoundedLoopbackClient.execute(
                request: request, session: session, deadline: deadline, maxBytes: maxBytes
            )
            return WebTileHTTPReply(status: response.statusCode, body: data)
        } catch BoundedLoopbackClientError.timedOut {
            throw WebTileTimeout()
        }
    }

    func freshState() async -> WebTilesState {
        guard let reply = try? await run(request("/api/system/status", method: "GET"), maxBytes: Self.maxDescriptorBytes, deadline: .seconds(5)),
              reply.status == 200, let status = try? JSONDecoder().decode(JournalSystemStatus.self, from: reply.body) else { return .offline }
        switch decodeTilesAvailability(status) {
        case .on, .unreadable: return .on(lockRevision: status.dashboardLockRevision)
        default: return .off
        }
    }

    func package(tileId: String) async throws -> WebTileHTTPReply {
        guard WebTileID.isValid(tileId) else { throw URLError(.badURL) }
        return try await run(request("/app/tiles/api/tiles/\(tileId)/package", method: "GET"), maxBytes: Self.maxDescriptorBytes)
    }

    func blob(cid: String) async throws -> Data {
        guard cidIsSafe(cid) else { throw URLError(.badURL) }
        let reply = try await run(request("/app/tiles/api/blobs/\(cid)", method: "GET"), maxBytes: Self.maxBlobBytes, deadline: .seconds(60))
        guard reply.status == 200 else { throw WebTileFailure.from(status: reply.status, body: reply.body) }
        return reply.body
    }

    func openSession(tileId: String) async throws -> WebTileHTTPReply {
        let body = try JSONSerialization.data(withJSONObject: ["tile_id": tileId])
        return try await run(request("/app/tiles/api/sessions/open", method: "POST", body: body), maxBytes: Self.maxControlBytes)
    }

    func data(sessionId: String, body: Data) async throws -> WebTileHTTPReply {
        try await run(request("/app/tiles/api/sessions/\(sessionId)/data", method: "POST", body: body), maxBytes: Self.maxDataReplyBytes)
    }

    func closeSession(sessionId: String) async {
        guard let request = try? request("/app/tiles/api/sessions/\(sessionId)/close", method: "POST", body: Data("{}".utf8)) else { return }
        _ = try? await run(request, maxBytes: Self.maxControlBytes, deadline: .seconds(5))
    }
}
