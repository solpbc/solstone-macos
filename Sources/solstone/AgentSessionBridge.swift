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
    private var capabilityBackoff = FolderSyncBackoff(initial: 5, limit: 300)
    private var backoffGeneration: UInt64 = 0

    func requestStatusRefresh() {
        pendingStatusRefresh = true
    }

    func resetCapabilityBackoff() {
        backoffGeneration &+= 1
        capabilityBackoff.reset()
    }

    func tunnelReconnected() {
        resetCapabilityBackoff()
    }

    func resetForPairingChange() {
        lastSyncedPairingToken = nil
        askedFinals = nil
        resetCapabilityBackoff()
    }

    static func isActiveOrPending(_ status: AgentSessionsStatus) -> Bool {
        status.once == true || status.claudeCode.enabled || status.claudeCode.busy || status.claudeCode.pending > 0
            || status.codex.enabled || status.codex.busy || status.codex.pending > 0
    }

    func runPass(
        currentStatus: () -> AgentSessionsStatus,
        isDeliverable: () -> Bool,
        identity: () -> String?,
        resolveAddress: () async -> String?,
        updateStatus: (_ action: String, _ agent: String, _ token: String) async -> Bool,
        fetchCapabilities: (_ address: String) async -> [String]?,
        deliverPending: (_ address: String, _ identity: String, _ fetchedCapabilities: [String]??) async -> Void,
        now: () -> Date = Date.init
    ) async -> FolderSyncSchedule {
        var didRefreshStatus = false
        if !statusLoaded || pendingStatusRefresh {
            pendingStatusRefresh = false
            if await updateStatus("status", "", "") {
                statusLoaded = true
                didRefreshStatus = true
            }
        }

        guard isDeliverable(), let currentIdentity = identity() else {
            return .park
        }

        let pairingChanged = lastSyncedPairingToken != currentIdentity
        if pairingChanged { askedFinals = nil }
        let active = Self.isActiveOrPending(currentStatus())
        if !pairingChanged && !active {
            return .park
        }

        guard let address = await resolveAddress(),
              isDeliverable(),
              identity() == currentIdentity else {
            return .park
        }

        let recheck = askedFinals.map { now().timeIntervalSince($0) >= Self.finalsRecheckInterval } ?? true
        if !didRefreshStatus && !pairingChanged && active && recheck {
            if await updateStatus("status", "", "") {
                statusLoaded = true
            }
            guard isDeliverable(), identity() == currentIdentity else { return .park }
        }
        let status = currentStatus()
        if !pairingChanged && !Self.isActiveOrPending(status) { return .park }

        var fetched: [String]?? = nil
        var mode = ""
        var capabilityFailedThisPass = false
        let continuous = status.claudeCode.enabled || status.codex.enabled
        if status.once == true || (continuous && recheck && (pairingChanged || status.finals != true)) {
            if capabilityBackoff.isDue(at: now()) {
                let gen = backoffGeneration
                let listed = await fetchCapabilities(address)
                guard isDeliverable(), identity() == currentIdentity else { return .park }
                if let listed {
                    if gen == backoffGeneration { capabilityBackoff.reset() }
                    mode = listed.contains("agent_sessions_v2") ? "agent_sessions_v2" : "agent_sessions_v1"
                    askedFinals = now()
                } else {
                    if gen == backoffGeneration {
                        capabilityBackoff.deferUntilRetry(from: now())
                        capabilityFailedThisPass = true
                    }
                }
                fetched = .some(listed)
            } else {
                fetched = .some(nil)
            }
        }
        let scanned = await updateStatus("scan", mode, currentIdentity)
        guard isDeliverable(), identity() == currentIdentity else { return .park }
        if scanned {
            lastSyncedPairingToken = currentIdentity
            if currentStatus().finals == true { askedFinals = now() }
            let pendingCount = currentStatus().codex.pending + currentStatus().claudeCode.pending
            if pendingCount > 0 {
                if fetched == nil {
                    if capabilityBackoff.isDue(at: now()) {
                        let gen = backoffGeneration
                        let listed = await fetchCapabilities(address)
                        guard isDeliverable(), identity() == currentIdentity else { return .park }
                        if listed != nil {
                            if gen == backoffGeneration { capabilityBackoff.reset() }
                        } else {
                            if gen == backoffGeneration {
                                capabilityBackoff.deferUntilRetry(from: now())
                                capabilityFailedThisPass = true
                            }
                        }
                        fetched = .some(listed)
                    } else {
                        fetched = .some(nil)
                    }
                }
                let hasListedCaps: Bool
                if case .some(.some) = fetched {
                    hasListedCaps = true
                } else {
                    hasListedCaps = false
                }
                if hasListedCaps || capabilityFailedThisPass {
                    await deliverPending(address, currentIdentity, fetched)
                }
            }
        }
        let afterStatus = currentStatus()
        guard Self.isActiveOrPending(afterStatus) && isDeliverable() else { return .park }
        let scheduleNow = now()
        if !capabilityBackoff.isDue(at: scheduleNow) {
            let stillContinuous = afterStatus.claudeCode.enabled || afterStatus.codex.enabled
            if !stillContinuous {
                let wait = max(5, Int(ceil(capabilityBackoff.remaining(at: scheduleNow))))
                return .after(.seconds(wait))
            }
        }
        return .after(Self.activePollInterval)
    }
}
