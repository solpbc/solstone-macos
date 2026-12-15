// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc


import Foundation
import ImportArchiveBridge

struct AgentSessionSourceStatus: Decodable, Equatable, Sendable {
    var detected = false
    var enabled = false
    var pending = 0
    var busy = false
    var error = false
}

struct AgentSessionsStatus: Decodable, Equatable, Sendable {
    var terminalAvailable = false
    var claudeCode = AgentSessionSourceStatus()
    var codex = AgentSessionSourceStatus()

    static let failed = AgentSessionsStatus(
        claudeCode: .init(error: true), codex: .init(error: true)
    )
}

enum AgentSessionBridge {
    struct Delivery: Decodable, Sendable {
        let day, segment, path, token, source: String
    }

    static func ack(_ item: Delivery) async -> Bool {
        await command("ack", item.source, item.token) == Data("null".utf8)
    }

    static func call<T: Decodable & Sendable>(_ op: String, _ agent: String = "", token: String = "") async -> T? {
        guard let data = await command(op, agent, token) else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(T.self, from: data)
    }

    static func trouble(_ source: String) async -> Bool {
        await command("trouble", source, "") == Data("null".utf8)
    }

    private static func command(_ op: String, _ agent: String, _ token: String) async -> Data? {
        await Task.detached(priority: .utility) { () -> Data? in
            guard let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
                  let bytes = try? JSONEncoder().encode([root.appendingPathComponent("Solstone").path, op, agent, token])
            else { return nil }
            let raw = bytes.withUnsafeBytes { buffer in
                sol_agent_sessions_dispatch(buffer.bindMemory(to: UInt8.self).baseAddress, buffer.count)
            }
            defer { sol_notice_bytes_free(raw) }
            guard let data = raw.data, raw.length > 0 else { return nil }
            return Data(bytes: data, count: raw.length)
        }.value
    }
}
