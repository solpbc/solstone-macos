// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import UpdateKit

/// Owner lines for notification settings. An empty notice title still uses `history`.
enum NoticeCopy {
    static var history: String { MacStrings.macos_settings_history() }
    static var sectionTitle: String { MacStrings.macos_settings_notifications() }
    static var historyTitle: String { MacStrings.macos_settings_notificationhistory() }
    static var readyBody: String { MacStrings.macos_settings_openyourjournaltoreadpastandunreadnotifications() }
    static var openHistory: String { MacStrings.macos_settings_opennotificationhistory() }
    static var offline: String { MacStrings.macos_settings_yourjournalisntreachablerightnowyourlocalalertpreferencebelowisstillsaved() }
    static var localToggle: String { MacStrings.macos_settings_notificationsonthismac() }
    static var provisional: String { MacStrings.macos_settings_deliveredquietlytonotificationcenterturnonbannersandsoundifyouwantthemonscreen() }
    static var provisionalAction: String { MacStrings.macos_settings_turnonbannersandsound() }
    static var authorized: String { MacStrings.macos_settings_notificationsareonforthismac() }
    static var denied: String { MacStrings.macos_settings_notificationsareoffinmacossystemsettingsopensystemsettingsnotificationssolstonetoallowthem() }
    static var deniedAction: String { MacStrings.macos_settings_openmacossystemsettings() }
    static var mirroring: String { MacStrings.macos_settings_ifiphonemirroringisonmacosmayalsomirroralertsfromyouriphone() }
    static var testAction: String { MacStrings.macos_settings_sendtestnotification() }
    static var testSent: String { MacStrings.macos_settings_testrequestedforthismac() }
    static var unpaired: String { MacStrings.macos_settings_pairajournalfirsttoreadnotificationhistory() }
    static var olderJournal: String { MacStrings.macos_settings_updateyourjournaltoreadnotificationhistory() }
    static var apiOnly: String { MacStrings.macos_settings_notificationhistoryisntreadyinyourjournalyetupdateyourjournaltoopenithere() }
    static var journalLocked: String { MacStrings.macos_dashboardlock_locked() }
    static var notReady: String { MacStrings.macos_settings_historyisntreadyinthisjournalyet() }
    static var unlock: String { MacStrings.macos_settings_unlockthismactoopenit() }
    static var tryAgain: String { MacStrings.macos_settings_tryagain() }
    static var pendingUpdateAvailable: String { MacStrings.macos_copy_settingsattentionupdateavailable() }
    static var pendingSync: String { MacStrings.macos_desktopstatuspane_waitingtosync() }
    static var openUpdates: String { UpdatesCopy(provider: .solstone).tabTitle }

    static func pendingDeviceNoticeSubtitle(at rfc3339: String) -> String {
        if let formatted = PendingDeviceNotice.displayTimestamp(for: rfc3339) {
            return "\(pendingSync) · \(formatted)"
        }
        return pendingSync
    }
}
