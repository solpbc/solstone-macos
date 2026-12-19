// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import SolstoneCore
import SystemConfiguration

public enum SPLPairingDefaults {
    // Production operated relay. A 0x06 pair link with selector 0x00 carries no
    // relay origin, so this default is the relay the client dials in that case.
    public static let relayEndpoint = "https://link.solstone.app"

    public static var relayEndpointURL: URL {
        URL(string: relayEndpoint)!
    }

    /// The name this Mac goes by in the journal's list of linked devices: the computer name
    /// the owner set in System Settings, else its local host name.
    ///
    /// Both come from the system's own configuration store, with no lookup on the network.
    /// `ProcessInfo.hostName` used to supply this; it reverse-resolves the Mac's addresses
    /// over mDNS, which macOS holds behind its local network prompt, so every link waited
    /// until the owner answered that prompt, or about 35 seconds if nobody did, and a link
    /// to the journal on this same Mac asked for local network access it never uses.
    public static var deviceLabel: String {
        deviceLabel(
            computerName: { SCDynamicStoreCopyComputerName(nil, nil) as String? },
            localHostName: { SCDynamicStoreCopyLocalHostName(nil) as String? }
        )
    }

    static func deviceLabel(
        computerName: () -> String?,
        localHostName: () -> String?
    ) -> String {
        if let name = computerName()?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        if let name = localHostName()?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name + ".local"
        }
        return "Mac"
    }

    /// `deviceLabel`, read on a background queue. The read is local and quick now, but the
    /// callers keep it off the main thread so a slow configuration store can never freeze
    /// the app (the earlier host name read froze it while the local network prompt was up).
    public static func deviceLabelOffMainThread(
        _ read: @escaping @Sendable () -> String = { deviceLabel }
    ) async -> String {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: read())
            }
        }
    }
}
