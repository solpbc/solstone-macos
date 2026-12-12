// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import ImportArchiveBridge

enum ImportArchive {
    private final class Cancellation {
        let check: () -> Bool
        init(_ check: @escaping () -> Bool) { self.check = check }
    }

    static func inspect(_ file: FileHandle, length: UInt64, cancelled: (() -> Bool)? = nil) -> SolArchiveReport {
        guard let cancelled else {
            return withExtendedLifetime(file) { sol_inspect_archive(file.fileDescriptor, length, nil, nil) }
        }
        let token = Cancellation(cancelled)
        return withExtendedLifetime((file, token)) {
            sol_inspect_archive(file.fileDescriptor, length, { context in
                guard let context else { return true }
                return Unmanaged<Cancellation>.fromOpaque(context).takeUnretainedValue().check()
            }, Unmanaged.passUnretained(token).toOpaque())
        }
    }
}
