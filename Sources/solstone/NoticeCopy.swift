// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation

/// Owner lines for the history door. The offline line is the existing catalog string.
enum NoticeCopy {
    static var history: String { MacStrings.macos_settings_history() }
    static var alertsForNewNotes: String { MacStrings.macos_settings_alertsfornewnotes() }
    static var alertsOff: String { MacStrings.macos_settings_alertsareoffhistorystayshere() }
    static var connect: String { MacStrings.macos_settings_connectajournaltoopenhistory() }
    static var noHistory: String { MacStrings.macos_settings_thisjournaldoesnthavehistoryyet() }
    static var notReady: String { MacStrings.macos_settings_historyisntreadyinthisjournalyet() }
    static var macosBlocking: String { MacStrings.macos_settings_macosisblockingalertshistorystayshere() }
    static var unlock: String { MacStrings.macos_settings_unlockthismactoopenit() }
    static var tryAgain: String { MacStrings.macos_settings_tryagain() }

    static var offline: String { MacStrings.macos_app_cantreachyourjournalrightnow() }
}
