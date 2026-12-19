// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import Testing
@testable import solstone

@Suite("The linked-device name comes from this Mac's own configuration")
struct SPLPairingDeviceLabelTests {
    @Test func theComputerNameComesFirst() {
        let label = SPLPairingDefaults.deviceLabel(
            computerName: { "  Ana’s MacBook Pro \n" },
            localHostName: { "anas-mbp" }
        )
        #expect(label == "Ana’s MacBook Pro")
    }

    @Test func theLocalHostNameStandsInForAMissingComputerName() {
        for missing in [nil, "", "   "] as [String?] {
            let label = SPLPairingDefaults.deviceLabel(
                computerName: { missing },
                localHostName: { "anas-mbp" }
            )
            #expect(label == "anas-mbp.local")
        }
    }

    @Test func aMacWithNeitherNameIsStillNamed() {
        let label = SPLPairingDefaults.deviceLabel(computerName: { nil }, localHostName: { "" })
        #expect(label == "Mac")
    }

    @Test func theLiveLabelIsNeverEmpty() {
        #expect(!SPLPairingDefaults.deviceLabel.isEmpty)
    }
}
