// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import ImportArchiveBridge

public enum KeyedRelayRoute {
    public static func accepts(ca: Data, jid: String, origin: String, bundle: Data, now: UInt64) -> Bool {
        ca.withUnsafeBytes { caBytes in
            Array(jid.utf8).withUnsafeBufferPointer { home in
                Array(origin.utf8).withUnsafeBufferPointer { target in
                    bundle.withUnsafeBytes { wire in
                        solstone_check_relay_route(
                            caBytes.bindMemory(to: UInt8.self).baseAddress, caBytes.count,
                            home.baseAddress, home.count, target.baseAddress, target.count,
                            wire.bindMemory(to: UInt8.self).baseAddress, wire.count, now
                        ) == 1
                    }
                }
            }
        }
    }
}
