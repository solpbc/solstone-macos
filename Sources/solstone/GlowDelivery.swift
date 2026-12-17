// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation

@MainActor
struct GlowDelivery {
    typealias Send = @MainActor (URLRequest, Int) async throws -> WebTileHTTPReply
    let route: SharedSourceRoute
    let current: () -> Bool
    var transferActivity: TransferActivityTracker? = nil
    var send: Send = { request, limit in
        let (data, response) = try await BoundedLoopbackClient.execute(
            request: request, session: WebTileClient.sharedSession, deadline: .seconds(60), maxBytes: limit
        )
        return WebTileHTTPReply(status: response.statusCode, body: data)
    }

    private func request(_ path: String, body: Data? = nil, session: String? = nil) async throws -> WebTileHTTPReply {
        guard let url = URL(string: route.base + IngestProtocolV3.uploadPath + "/glow/" + path)
        else { throw GlowError.unavailable }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = body == nil ? "GET" : "POST"
        request.setValue(IngestProtocolV3.headerValue, forHTTPHeaderField: IngestProtocolV3.headerName)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            guard body.count <= 4 << 20 else { throw GlowError.oversized }
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let session { request.setValue(session, forHTTPHeaderField: "X-Solstone-Glow-Session") }
        request.attachLoopbackCapability()
        guard current(), !Task.isCancelled else { throw CancellationError() }
        let result = try await send(request, body == nil ? 512 << 10 : 64 << 10)
        guard current(), !Task.isCancelled else { throw CancellationError() }
        if result.status == 404 || result.status == 405 { throw GlowError.unavailable }
        return result
    }

    func bundle() async throws -> Data {
        let reply = try await request("bundle")
        guard reply.status == 200 else { throw GlowError.invalidBundle }
        return reply.body
    }

    private struct Receipt: Decodable {
        let id, sha256: String
        let index: Int?
    }

    private func post(_ body: Data, id: String, index: Int? = nil, session: String? = nil) async throws {
        let doPost: () async throws -> WebTileHTTPReply = {
            try await request(index == nil ? "finish" : "part", body: body, session: session)
        }
        let reply: WebTileHTTPReply
        if let tracker = transferActivity {
            reply = try await tracker.withTransfer(doPost)
        } else {
            reply = try await doPost()
        }
        if reply.status == 409,
           let json = try? JSONSerialization.jsonObject(with: reply.body) as? [String: Any] {
            switch json["reason_code"] as? String {
            case "glow_incomplete": throw GlowError.incomplete
            case "glow_conflict": throw GlowError.conflict
            default: break
            }
        }
        guard reply.status == 200 || reply.status == 201,
              let receipt = try? JSONDecoder().decode(Receipt.self, from: reply.body),
              receipt.id == id, receipt.index == index, receipt.sha256 == GlowFiles.digest(body)
        else { throw GlowError.invalidReceipt }
        transferActivity?.recordTransferredBytes(Int64(body.count))
    }

    static func conflicts(_ directory: URL, identity: String) -> Bool {
        let marker = directory.appendingPathComponent("conflict")
        return (try? Data(contentsOf: marker)) == Data(GlowFiles.digest(Data(identity.utf8)).utf8)
    }

    func deliver(_ directory: URL) async throws {
        guard !Self.conflicts(directory, identity: route.identity) else { throw GlowError.conflict }
        let finish = try Data(contentsOf: directory.appendingPathComponent("finish"))
        let manifest = try JSONDecoder().decode(GlowEnvelope.Finish.self, from: finish)
        guard manifest.id + ".ready" == directory.lastPathComponent, manifest.parts > 0 else { throw GlowError.damaged }
        let marker = directory.appendingPathComponent("finishing")
        let pairing = Data(GlowFiles.digest(Data(route.identity.utf8)).utf8)
        do {
            if (try? Data(contentsOf: marker)) != pairing {
                for i in 0..<manifest.parts {
                    let bytes = try Data(contentsOf: directory.appendingPathComponent("part-\(i)"))
                    try await post(bytes, id: manifest.id, index: i)
                }
                try pairing.write(to: marker, options: .atomic)
            }
            let file = directory.appendingPathComponent("session")
            let session = FileManager.default.fileExists(atPath: file.path) ? try String(contentsOf: file, encoding: .utf8) : nil
            try await post(finish, id: manifest.id, session: session)
        } catch GlowError.conflict {
            try pairing.write(to: directory.appendingPathComponent("conflict"), options: .atomic)
            throw GlowError.conflict
        } catch GlowError.incomplete {
            if FileManager.default.fileExists(atPath: marker.path) { try FileManager.default.removeItem(at: marker) }
            throw GlowError.incomplete
        }
        try GlowEnvelope(directory: directory, id: manifest.id).retire()
    }
}
