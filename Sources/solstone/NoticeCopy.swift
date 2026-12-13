// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation

/// Owner lines for the history door. The offline line is the existing catalog string.
enum NoticeCopy {
    static let history = "history"
    static let alertsForNewNotes = "alerts for new notes"
    static let alertsOff = "alerts are off. history stays here."
    static let connect = "connect a journal to open history."
    static let noHistory = "this journal doesn't have history yet."
    static let notReady = "history isn't ready in this journal yet."
    static let macosBlocking = "macos is blocking alerts. history stays here."
    static let unlock = "unlock this mac to open it."
    static let tryAgain = "try again"

    static var offline: String { MacStrings.macos_app_cantreachyourjournalrightnow() }
}
