// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import Observation
import os
import Testing
@testable import solstone

@Suite("Idle source loop scheduling")
struct IdleSourceLoopPerformanceTests {

    @Test @MainActor func folderSyncWorkerParksWakesReentrantlyAndStops() async throws {
        let parked = FolderSyncWorker()
        let active = FolderSyncWorker()
        var parkedTurns = 0
        var activeTurns = 0

        parked.start {
            parkedTurns += 1
            return .park
        }
        active.start {
            activeTurns += 1
            return .after(.milliseconds(20))
        }

        for _ in 0..<40 {
            if parkedTurns >= 1 && activeTurns >= 3 { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(parkedTurns == 1)
        #expect(parked.lastScheduleForTesting == .park)
        #expect(activeTurns >= 3)
        active.stop()

        // Explicit wake runs one additional pass and parks again.
        parked.wake()
        for _ in 0..<40 {
            if parkedTurns >= 2 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(parkedTurns == 2)
        try await Task.sleep(for: .milliseconds(60))
        #expect(parkedTurns == 2)

        // Calling wake() while a pass is in flight queues exactly one follow-up pass even when returning .park.
        let reentrant = FolderSyncWorker()
        var reentrantTurns = 0
        reentrant.start {
            reentrantTurns += 1
            if reentrantTurns == 1 {
                reentrant.wake()
            }
            return .park
        }
        for _ in 0..<40 {
            if reentrantTurns >= 2 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(reentrantTurns == 2)
        try await Task.sleep(for: .milliseconds(60))
        #expect(reentrantTurns == 2)

        // Calling wake() after .stop runs zero additional turns.
        let stopped = FolderSyncWorker()
        var stoppedTurns = 0
        stopped.start {
            stoppedTurns += 1
            return .stop
        }
        for _ in 0..<40 {
            if stoppedTurns >= 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(stoppedTurns == 1)
        stopped.wake()
        try await Task.sleep(for: .milliseconds(60))
        #expect(stoppedTurns == 1)
    }

    @Test @MainActor func pendingOnceRetriesAfterAnUnansweredLookupEvenWhenBusyIsFalse() async {
        let controller = AgentSessionWorkerController()
        var status = AgentSessionsStatus.empty
        status.codex.error = true
        status.finals = true
        status.once = true
        var scans: [String] = []
        var pairing = "new"
        var clock = Date(timeIntervalSince1970: 1_700_000_000)
        for (idx, answer) in ([nil, ["agent_sessions_v1"], ["agent_sessions_v1", "agent_sessions_v2"]] as [[String]?]).enumerated() {
            if idx > 0 { clock = clock.addingTimeInterval(6) }
            let schedule = await controller.runPass(
                currentStatus: { status }, isDeliverable: { true }, identity: { pairing },
                resolveAddress: { "local" },
                updateStatus: { action, mode, token in
                    if action == "scan" {
                        #expect(token == "new")
                        scans.append(mode)
                    }
                    return true
                },
                fetchCapabilities: { _ in answer },
                deliverPending: { _, _, _ in },
                now: { clock }
            )
            #expect(schedule == .after(.seconds(5)))
        }
        #expect(scans == ["", "agent_sessions_v1", "agent_sessions_v2"])
        clock = clock.addingTimeInterval(6)
        _ = await controller.runPass(
            currentStatus: { status }, isDeliverable: { true }, identity: { pairing },
            resolveAddress: { "local" },
            updateStatus: { action, _, _ in
                #expect(action != "scan")
                return true
            },
            fetchCapabilities: { _ in
                pairing = "replacement"
                return ["agent_sessions_v1", "agent_sessions_v2"]
            },
            deliverPending: { _, _, _ in Issue.record("stale delivery") },
            now: { clock }
        )
    }

    @Test @MainActor func agentSessionControllerParksWhenIdleRefreshesOnFocusAndResetsFinalsOnPairingSwitch() async {
        let controller = AgentSessionWorkerController()
        var status = AgentSessionsStatus.empty
        var deliverable = false
        var currentIdentity: String? = nil
        var address: String? = nil
        var now = Date(timeIntervalSince1970: 1_700_000_000)

        var actions: [(String, String, String)] = []
        var capabilityCalls = 0
        var deliverCalls = 0
        var nextDetectedOnStatus = false
        var failNextAction: String? = nil

        func step() async -> FolderSyncSchedule {
            await controller.runPass(
                currentStatus: { status },
                isDeliverable: { deliverable },
                identity: { currentIdentity },
                resolveAddress: { address },
                updateStatus: { action, agent, token in
                    actions.append((action, agent, token))
                    if failNextAction == action {
                        failNextAction = nil
                        return false
                    }
                    if action == "status" && nextDetectedOnStatus {
                        status.terminalAvailable = true
                        status.codex.detected = true
                    }
                    if action == "scan" && !agent.isEmpty {
                        status.finals = agent == "agent_sessions_v2"
                    }
                    return true
                },
                fetchCapabilities: { _ in
                    capabilityCalls += 1
                    return ["agent_sessions_v1", "agent_sessions_v2"]
                },
                deliverPending: { _, _, _ in
                    deliverCalls += 1
                },
                now: { now }
            )
        }

        // 1. Cold start unpaired: runs 1 "status" and parks.
        #expect(await step() == .park)
        #expect(actions.map(\.0) == ["status"])

        // Second unpaired pass without explicit refresh runs 0 FFI calls and stays parked.
        actions.removeAll()
        #expect(await step() == .park)
        #expect(actions.isEmpty)

        // 2. Paired with both OFF: runs 1 pairing sync "scan" with token A, then parks.
        deliverable = true
        currentIdentity = "pair-A"
        address = "http://127.0.0.1:5015"
        actions.removeAll()
        #expect(await step() == .park)
        #expect(actions.count == 1)
        #expect(actions[0].0 == "scan")
        #expect(actions[0].2 == "pair-A")

        // Repeated steady-state pass while paired and OFF does 0 FFI calls.
        actions.removeAll()
        #expect(await step() == .park)
        #expect(actions.isEmpty)

        // 3. UI focus refresh while paired + OFF runs 1 "status" (picking up newly detected tools) without "scan".
        nextDetectedOnStatus = true
        controller.requestStatusRefresh()
        #expect(await step() == .park)
        #expect(actions.map(\.0) == ["status"])
        #expect(status.terminalAvailable == true)
        #expect(status.codex.detected == true)

        // 4. Enable Codex on pair-A: negotiates finals, scans, returns 5 s active poll.
        actions.removeAll()
        status.codex.enabled = true
        #expect(await step() == .after(.seconds(5)))
        #expect(capabilityCalls == 1)
        #expect(actions.last?.1 == "agent_sessions_v2")
        #expect(actions.last?.2 == "pair-A")
        #expect(actions.map(\.0) == ["status", "scan"])
        #expect(status.finals == true)

        // 5. Switch to pair-B within 600 s with a one-time import (busy == true) while
        // status.finals is STILL true from pair-A (matching Rust's state.pairing == named seam):
        // pairing switch MUST negotiate capabilities and pass the new answer to the first scan.
        now = now.addingTimeInterval(30)
        currentIdentity = "pair-B"
        status.codex.enabled = false
        status.once = true
        status.codex.busy = true
        #expect(status.finals == true)
        actions.removeAll()
        #expect(await step() == .after(.seconds(5)))
        #expect(capabilityCalls == 2)
        #expect(actions.last?.1 == "agent_sessions_v2")
        #expect(actions.map(\.0) == ["scan"])
        #expect(actions[0].2 == "pair-B")

        // Once busy completes and pending == 0, controller parks again.
        status.once = false
        status.codex.busy = false
        actions.removeAll()
        #expect(await step() == .park)
        #expect(actions.isEmpty)
        #expect(deliverCalls == 0)

        // 6. Failed pairing-switch "scan" MUST NOT record lastSyncedPairingToken as synced,
        // so the next wake retries "scan" for pair-C.
        currentIdentity = "pair-C"
        failNextAction = "scan"
        actions.removeAll()
        #expect(await step() == .park)
        #expect(actions.map(\.0) == ["scan"])
        actions.removeAll()
        #expect(await step() == .park)
        #expect(actions.map(\.0) == ["scan"])
        #expect(actions[0].2 == "pair-C")

        // 7. A mid-flight requestStatusRefresh() during an active "status" call is preserved for the next pass.
        actions.removeAll()
        controller.requestStatusRefresh()
        let midFlightSchedule = await controller.runPass(
            currentStatus: { status },
            isDeliverable: { deliverable },
            identity: { currentIdentity },
            resolveAddress: { address },
            updateStatus: { action, agent, token in
                actions.append((action, agent, token))
                if action == "status" {
                    controller.requestStatusRefresh()
                }
                return true
            },
            fetchCapabilities: { _ in nil },
            deliverPending: { _, _, _ in },
            now: { now }
        )
        #expect(midFlightSchedule == .park)
        #expect(actions.map(\.0) == ["status"])
        actions.removeAll()
        #expect(await step() == .park)
        #expect(actions.map(\.0) == ["status"])
    }

    @Test @MainActor func unchangedAgentSessionsStatusDoesNotTriggerObservation() {
        let appState = AppState.forSnapshot()
        appState.applyAgentSessionsStatus(.empty)

        let invalidations = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking {
            _ = appState.agentSessions
        } onChange: {
            invalidations.withLock { $0 += 1 }
        }
        appState.applyAgentSessionsStatus(.empty)
        #expect(invalidations.withLock { $0 } == 0)

        var changed = AgentSessionsStatus.empty
        changed.codex.detected = true
        appState.applyAgentSessionsStatus(changed)
        #expect(invalidations.withLock { $0 } == 1)
    }

    @Test @MainActor func agentSessionControllerSkipsResolveAddressWhenOffEvenOnSettingsFocusAndHandlesIdentityDrift() async {
        let controller = AgentSessionWorkerController()
        var status = AgentSessionsStatus.empty
        var currentIdentity: String? = "pair-A"
        var clock = Date(timeIntervalSince1970: 1_750_000_000)
        var resolveCalls = 0
        var actions: [String] = []

        func step(onStatus: (() -> Void)? = nil) async -> FolderSyncSchedule {
            await controller.runPass(
                currentStatus: { status },
                isDeliverable: { true },
                identity: { currentIdentity },
                resolveAddress: {
                    resolveCalls += 1
                    return "http://127.0.0.1:5015"
                },
                updateStatus: { action, _, _ in
                    actions.append(action)
                    if action == "status" {
                        onStatus?()
                    }
                    return true
                },
                fetchCapabilities: { _ in ["agent_sessions_v1", "agent_sessions_v2"] },
                deliverPending: { _, _, _ in },
                now: { clock }
            )
        }

        // Initial pairing sync resolves address once to sync token pair-A.
        #expect(await step() == .park)
        #expect(resolveCalls == 1)
        #expect(actions == ["status", "scan"])

        // Settings open (pendingStatusRefresh == true) while OFF and same pairing: runs "status" once, 0 resolveAddress calls.
        actions.removeAll()
        resolveCalls = 0
        controller.requestStatusRefresh()
        #expect(await step() == .park)
        #expect(actions == ["status"])
        #expect(resolveCalls == 0)

        // Active agent whose identity clears to nil during "status" await returns .park with 0 resolveAddress calls.
        actions.removeAll()
        resolveCalls = 0
        status.codex.enabled = true
        controller.requestStatusRefresh()
        #expect(await step(onStatus: { currentIdentity = nil }) == .park)
        #expect(currentIdentity == nil)
        #expect(actions == ["status"])
        #expect(resolveCalls == 0)

        // Restore identity: enabling an agent with statusLoaded == true and askedFinals == nil runs "status" once
        // before "scan" and resolves address.
        currentIdentity = "pair-A"
        actions.removeAll()
        resolveCalls = 0
        #expect(controller.askedFinals == nil)
        #expect(await step() == .after(.seconds(5)))
        #expect(actions == ["status", "scan"])
        #expect(resolveCalls == 1)

        // Advance clock >= 600s so `recheck == true` AND set `pendingStatusRefresh == true`:
        // `!didRefreshStatus` MUST prevent a second redundant `"status"` call on the same pass!
        clock = clock.addingTimeInterval(AgentSessionWorkerController.finalsRecheckInterval + 10)
        actions.removeAll()
        resolveCalls = 0
        controller.requestStatusRefresh()
        #expect(await step() == .after(.seconds(5)))
        #expect(actions.filter { $0 == "status" }.count == 1)
        #expect(actions == ["status", "scan"])
        #expect(resolveCalls == 1)
    }

    @Test @MainActor func agentSessionControllerBacksOffAcrossAllFourFailureShapesAndResetsOnlyOnRealRecovery() async {
        var clock = Date(timeIntervalSince1970: 1_750_000_000)

        // Shape (a): once == true + nil capabilities -> backs off 5s, 10s, skips fetch/deliver while backed off,
        // requestStatusRefresh does NOT reset backoff, tunnelReconnected/resetForPairingChange/resetCapabilityBackoff DO.
        do {
            let controller = AgentSessionWorkerController()
            var status = AgentSessionsStatus.empty
            status.once = true
            status.codex.pending = 1
            var capCalls = 0
            var deliverCalls = 0
            var capAnswer: [String]? = nil
            var reconnectDuringFetch = false

            func step() async -> FolderSyncSchedule {
                await controller.runPass(
                    currentStatus: { status },
                    isDeliverable: { true },
                    identity: { "pair-1" },
                    resolveAddress: { "http://127.0.0.1:5015" },
                    updateStatus: { _, _, _ in true },
                    fetchCapabilities: { _ in
                        capCalls += 1
                        clock = clock.addingTimeInterval(2) // simulate 2s timeout before nil
                        if reconnectDuringFetch {
                            reconnectDuringFetch = false
                            controller.tunnelReconnected()
                        }
                        return capAnswer
                    },
                    deliverPending: { _, _, _ in deliverCalls += 1 },
                    now: { clock }
                )
            }

            // Pass 1: fails -> arms 5s backoff from post-await now(); delivers once so trouble is recorded.
            #expect(await step() == .after(.seconds(5)))
            #expect(capCalls == 1)
            #expect(deliverCalls == 1)

            // 2s later (still backed off) + requestStatusRefresh (Settings focus): 0 fetchCapabilities, 0 deliverPending.
            clock = clock.addingTimeInterval(2)
            controller.requestStatusRefresh()
            let sched2 = await step()
            #expect(sched2 == .after(.seconds(5)))
            #expect(capCalls == 1)
            #expect(deliverCalls == 1)

            // Advance past 5s backoff -> Pass 2 fails -> arms 10s backoff, delivers once.
            clock = clock.addingTimeInterval(4)
            #expect(await step() == .after(.seconds(10)))
            #expect(capCalls == 2)
            #expect(deliverCalls == 2)

            // tunnelReconnected() clears backoff immediately!
            controller.tunnelReconnected()
            capAnswer = ["agent_sessions_v1", "agent_sessions_v2"]
            #expect(await step() == .after(.seconds(5)))
            #expect(capCalls == 3)
            #expect(deliverCalls == 3)

            // In-flight tunnelReconnected() during a failing fetchCapabilities must NOT arm backoff
            // and must NOT invoke deliverPending(.some(nil)) (which would write a stale trouble marker)!
            capAnswer = nil
            reconnectDuringFetch = true
            _ = await step()
            #expect(capCalls == 4)
            #expect(deliverCalls == 3)
            capAnswer = ["agent_sessions_v1"]
            _ = await step()
            #expect(capCalls == 5)
            #expect(deliverCalls == 4)
        }

        // Shape (b): continuous finals == true && !recheck && pending == 1 (post-scan capability lookup) backs off.
        do {
            let controller = AgentSessionWorkerController()
            var status = AgentSessionsStatus.empty
            status.codex.enabled = true
            status.finals = true
            status.codex.pending = 0
            var capCalls = 0
            var deliverCalls = 0
            var capAnswer: [String]? = ["agent_sessions_v1", "agent_sessions_v2"]

            func step() async -> FolderSyncSchedule {
                await controller.runPass(
                    currentStatus: { status },
                    isDeliverable: { true },
                    identity: { "pair-b" },
                    resolveAddress: { "http://127.0.0.1:5015" },
                    updateStatus: { _, _, _ in true },
                    fetchCapabilities: { _ in capCalls += 1; return capAnswer },
                    deliverPending: { _, _, _ in deliverCalls += 1 },
                    now: { clock }
                )
            }

            // First pass warms pairing token & askedFinals.
            _ = await step()
            #expect(capCalls == 1)

            // Pending appears while finals == true & !recheck; capability lookup fails -> backs off post-scan!
            status.codex.pending = 1
            capAnswer = nil
            _ = await step()
            #expect(capCalls == 2)
            #expect(deliverCalls == 1)

            // Next pass 1s later -> backed off -> 0 fetchCapabilities, 0 deliverPending.
            clock = clock.addingTimeInterval(1)
            _ = await step()
            #expect(capCalls == 2)
            #expect(deliverCalls == 1)

            // resetForPairingChange clears backoff.
            controller.resetForPairingChange()
            capAnswer = ["agent_sessions_v1", "agent_sessions_v2"]
            _ = await step()
            #expect(capCalls == 3)
            #expect(deliverCalls == 2)
        }

        // Shape (c): pending flips 0 -> 1 during scan while already backed off -> 0 fetchCapabilities, 0 deliverPending.
        do {
            let controller = AgentSessionWorkerController()
            var status = AgentSessionsStatus.empty
            status.codex.enabled = true
            status.finals = false
            var capCalls = 0
            var deliverCalls = 0

            _ = await controller.runPass(
                currentStatus: { status }, isDeliverable: { true }, identity: { "pair-c" },
                resolveAddress: { "http://127.0.0.1:5015" },
                updateStatus: { _, _, _ in true },
                fetchCapabilities: { _ in capCalls += 1; return nil },
                deliverPending: { _, _, _ in deliverCalls += 1 },
                now: { clock }
            )
            #expect(capCalls == 1)
            #expect(deliverCalls == 0)

            clock = clock.addingTimeInterval(1)
            _ = await controller.runPass(
                currentStatus: { status }, isDeliverable: { true }, identity: { "pair-c" },
                resolveAddress: { "http://127.0.0.1:5015" },
                updateStatus: { action, _, _ in
                    if action == "scan" { status.codex.pending = 1 }
                    return true
                },
                fetchCapabilities: { _ in capCalls += 1; return nil },
                deliverPending: { _, _, _ in deliverCalls += 1 },
                now: { clock }
            )
            #expect(capCalls == 1)
            #expect(deliverCalls == 0)
        }

        // Shape (d): !once && !continuous && pending == 1 backs off and paces >= 5s/10s.
        do {
            let controller = AgentSessionWorkerController()
            var status = AgentSessionsStatus.empty
            status.codex.pending = 1
            var capCalls = 0
            var deliverCalls = 0

            func step() async -> FolderSyncSchedule {
                await controller.runPass(
                    currentStatus: { status }, isDeliverable: { true }, identity: { "pair-d" },
                    resolveAddress: { "http://127.0.0.1:5015" },
                    updateStatus: { _, _, _ in true },
                    fetchCapabilities: { _ in capCalls += 1; return nil },
                    deliverPending: { _, _, _ in deliverCalls += 1 },
                    now: { clock }
                )
            }

            #expect(await step() == .after(.seconds(5)))
            #expect(capCalls == 1)
            #expect(deliverCalls == 1)

            clock = clock.addingTimeInterval(1)
            _ = await step()
            #expect(capCalls == 1)
            #expect(deliverCalls == 1)

            clock = clock.addingTimeInterval(5)
            #expect(await step() == .after(.seconds(10)))
            #expect(capCalls == 2)
            #expect(deliverCalls == 2)
        }
    }
}
