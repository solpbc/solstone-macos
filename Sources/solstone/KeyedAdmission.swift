// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import SolstoneSPL
import os

// The native owner and every Rust callback follow the same guarded
// generation, including the revision change on first admission.
final class KeyedAdmission: KeyedCustody {
    typealias Snapshot = KeyedPairingSlot.Snapshot

    private struct State {
        var expected: Snapshot
        var admitted = false
        var stopped = false
        var removal: Snapshot?
    }

    let handle: Data
    private let slot: KeyedPairingSlot
    private let guardLock: OSAllocatedUnfairLock<State>

    init(slot: KeyedPairingSlot, expected: Snapshot) throws {
        guard [.approved, .confirmed].contains(expected.phase),
              let handle = expected.binding?.handle,
              try slot.current() == expected else { throw KeyedStorageError.unavailable }
        self.slot = slot
        self.handle = handle
        self.guardLock = OSAllocatedUnfairLock(initialState: State(expected: expected))
    }

    func cancel() { self.guardLock.withLock { $0.stopped = true } }

    private func check(_ state: inout State) -> KeyedDevice? {
        guard !state.stopped, let peer = try? self.slot.proof(state.expected), peer.usableRoute else {
            state.stopped = true
            return nil
        }
        return peer
    }

    func current() -> Bool { self.guardLock.withLock { self.check(&$0) != nil } }

    func read() -> ConnectionProof? {
        self.guardLock.withLock { state in
            guard let peer = self.check(&state) else { return nil }
            let route: ConnectionProof.Route
            switch peer.binding.path {
            case .direct(let addresses, let port): route = .direct(addresses, port)
            case .relay(let origin):
                guard let bundle = peer.relayBundle else { return nil }
                route = .relay(peer.binding.jid, origin, bundle)
            }
            return ConnectionProof(handle: peer.binding.handle, device: peer.deviceKey, route: route)
        }
    }

    func admitted() -> Bool {
        self.guardLock.withLock { state in
            guard self.check(&state) != nil else { return false }
            if state.expected.phase == .approved {
                do {
                    state.expected = try self.slot.change(state.expected, .trafficOK)
                } catch {
                    state.stopped = true
                    return false
                }
            }
            guard state.expected.phase == .confirmed, self.check(&state) != nil else { return false }
            state.admitted = true
            return true
        }
    }

    func confirmed() -> Snapshot? {
        self.guardLock.withLock { state in
            guard state.admitted, self.check(&state) != nil else { return nil }
            return state.expected
        }
    }

    func revoked() {
        self.guardLock.withLock { state in
            // Cancellation never suppresses a verified verdict. change
            // fences this exact revision if removal cannot be persisted.
            state.stopped = true
            if state.removal == nil {
                state.removal = try? self.slot.change(state.expected, .revoked)
            }
        }
    }

    func removed() -> Bool {
        self.guardLock.withLock { state in
            guard let receipt = state.removal, receipt.phase == .vacant else { return false }
            return (try? self.slot.current()) == receipt
        }
    }
}
