// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Darwin
import Foundation

/// Swaps two items in one step, so a save that runs meanwhile never finds the place empty.
func tradePlaces(_ one: URL, _ other: URL) throws {
    guard renamex_np(one.path, other.path, UInt32(RENAME_SWAP)) == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
