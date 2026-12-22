// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import ImportArchiveBridge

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

/// Coordinates periodic polling vs. parking for Claude Code and Codex session sync.
/// Parks when both agent sources are off and nothing is pending, while preserving
/// one-shot pairing token synchronization, UI availability refreshes, and `finals`
/// capability negotiation across pairing changes.
@MainActor
final class AgentSessionWorkerController {
    static let activePollInterval: Duration = .seconds(5)
    static let finalsRecheckInterval: TimeInterval = 600

    private(set) var statusLoaded = false
    private(set) var lastSyncedPairingToken: String?
    private(set) var askedFinals: Date?
    private var pendingStatusRefresh = false

    func requestStatusRefresh() {
        pendingStatusRefresh = true
    }

    func resetForPairingChange() {
        lastSyncedPairingToken = nil
        askedFinals = nil
    }

    static func isActiveOrPending(_ status: AgentSessionsStatus) -> Bool {
        status.claudeCode.enabled || status.claudeCode.busy || status.claudeCode.pending > 0
            || status.codex.enabled || status.codex.busy || status.codex.pending > 0
    }

    static func anyEnabledOrBusy(_ status: AgentSessionsStatus) -> Bool {
        status.claudeCode.enabled || status.claudeCode.busy
            || status.codex.enabled || status.codex.busy
    }

    func runPass(
        currentStatus: () -> AgentSessionsStatus,
        isDeliverable: () -> Bool,
        identity: () -> String?,
        resolveAddress: () async -> String?,
        updateStatus: (_ action: String, _ agent: String, _ token: String) async -> Bool,
        fetchCapabilities: (_ address: String) async -> [String]?,
        settleFinals: (_ listed: [String]?, _ identity: String, _ force: Bool) async -> Void,
        deliverPending: (_ address: String, _ identity: String, _ fetchedCapabilities: [String]??) async -> Void,
        now: () -> Date = Date.init
    ) async -> FolderSyncSchedule {
        let currentIdentity = isDeliverable() ? identity() : nil
        let address: String?
        if currentIdentity != nil {
            address = await resolveAddress()
        } else {
            address = nil
        }

        guard isDeliverable(), let currentIdentity, let address else {
            if !statusLoaded || pendingStatusRefresh {
                pendingStatusRefresh = false
                if await updateStatus("status", "", "") {
                    statusLoaded = true
                }
            }
            return .park
        }

        let pairingChanged = lastSyncedPairingToken != currentIdentity
        if pairingChanged {
            askedFinals = nil
            if !statusLoaded || pendingStatusRefresh {
                pendingStatusRefresh = false
                if await updateStatus("status", "", "") {
                    statusLoaded = true
                }
                guard isDeliverable() else { return .park }
            }
            var fetched: [String]?? = nil
            let status = currentStatus()
            if Self.anyEnabledOrBusy(status) {
                let listed = await fetchCapabilities(address)
                guard isDeliverable() else { return .park }
                await settleFinals(listed, currentIdentity, true)
                if listed != nil { askedFinals = now() }
                fetched = .some(listed)
            }
            let scanSucceeded = await updateStatus("scan", "", currentIdentity)
            guard isDeliverable() else { return .park }
            if scanSucceeded {
                lastSyncedPairingToken = currentIdentity
            }
            if currentStatus().finals == true { askedFinals = now() }
            if currentStatus().codex.pending + currentStatus().claudeCode.pending > 0 {
                await deliverPending(address, currentIdentity, fetched)
            }
            return (Self.isActiveOrPending(currentStatus()) && isDeliverable())
                ? .after(Self.activePollInterval)
                : .park
        }

        if !Self.isActiveOrPending(currentStatus()) {
            if !statusLoaded || pendingStatusRefresh {
                pendingStatusRefresh = false
                if await updateStatus("status", "", "") {
                    statusLoaded = true
                }
                guard isDeliverable() else { return .park }
            }
            if !Self.isActiveOrPending(currentStatus()) {
                return .park
            }
        }

        pendingStatusRefresh = false
        var fetched: [String]?? = nil
        if askedFinals.map({ now().timeIntervalSince($0) >= Self.finalsRecheckInterval }) ?? true {
            if await updateStatus("status", "", "") {
                statusLoaded = true
            }
            guard isDeliverable() else { return .park }
            let status = currentStatus()
            if Self.anyEnabledOrBusy(status) && status.finals != true {
                let listed = await fetchCapabilities(address)
                guard isDeliverable() else { return .park }
                await settleFinals(listed, currentIdentity, false)
                if listed != nil { askedFinals = now() }
                fetched = .some(listed)
            }
        }
        _ = await updateStatus("scan", "", currentIdentity)
        guard isDeliverable() else { return .park }
        if currentStatus().finals == true { askedFinals = now() }
        if currentStatus().codex.pending + currentStatus().claudeCode.pending > 0 {
            await deliverPending(address, currentIdentity, fetched)
        }
        return (Self.isActiveOrPending(currentStatus()) && isDeliverable())
            ? .after(Self.activePollInterval)
            : .park
    }
}
