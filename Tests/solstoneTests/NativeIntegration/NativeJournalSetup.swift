// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import JournalMarkKit
import SolstoneSPL
import Testing
@testable import solstone

enum NativeJournalSetupError: Error, Equatable {
    case markNotLocked
    case markChanged
}

func establishNativeJournalSession(client: JournalInitClient) async throws -> JournalInitFinalizeResponse {
    let selected = try await client.getMark()
    let locked: JournalInitMarkResponse
    if let proposalID = selected.proposalID {
        locked = try await client.lockMark(proposalID: proposalID)
    } else {
        locked = try await client.lockMark()
    }
    guard locked.locked else { throw NativeJournalSetupError.markNotLocked }
    guard locked.mark == selected.mark else { throw NativeJournalSetupError.markChanged }
    return try await client.finalize()
}

extension NativeJournalFixture {
    @MainActor
    func pair() async throws -> StoredPairing {
        let base = ready.conveyBaseURL
        _ = try await establishNativeJournalSession(client: JournalInitClient(baseURL: base))
        let port = ready.directDoorPort
        let bound = await NativeJournalFixture.waitUntil(timeout: .seconds(20)) {
            NativeJournalFixture.loopbackPortAccepts(port)
        }
        #expect(bound, "door did not bind on \(port)")
        let response: SameMachinePairStartResponse
        switch await SameMachinePairStartClient().start(baseURL: base, deviceLabel: "native-integration") {
        case .success(let started): response = started
        case .failure(let failure): throw DoorTestError.pairStart("\(failure.kind): \(failure.detail)")
        }
        return try await PairClient(clientInfo: SPLRuntime.clientInfo).pair(
            pairURL: try PairURL(string: response.pairLink),
            deviceLabel: "native-integration",
            relayEndpoint: try #require(URL(string: "https://127.0.0.1:1"))
        )
    }
}
