// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import SolstoneCore
import SolstonePhotosCore

/// Owner copy for the Mac Photo Library source.
/// Collapses `.limited` slots into `.denied` (AppKit has no Limited Access) and omits any cadence line.
enum MacPhotosCopy {
    static var label: String { MacStrings.macos_photos_label() }
    static var tileSteady: String { MacStrings.macos_photos_tile_steady() }
    static var tileScanning: String { MacStrings.macos_photos_tile_scanning() }
    static var tileChoose: String { MacStrings.macos_photos_tile_choose() }
    static var tilePaused: String { MacStrings.macos_photos_tile_paused() }
    static var albumCheckTile: String { MacStrings.macos_photos_tile_albumcheck() }

    static var whatItTakesIn: String { MacStrings.macos_photos_page_whatittakesin() }
    static var systemLibrary: String { MacStrings.macos_photos_page_systemlibrary() }
    static var offLine: String { MacStrings.macos_photos_page_off() }

    static var turnOn: String { MacStrings.macos_photos_action_turnon() }
    static var turnOnHint: String { MacStrings.macos_photos_hint_turnon() }
    static var alreadyGranted: String { MacStrings.macos_photos_page_alreadygranted() }
    static var scanYourLibrary: String { MacStrings.macos_photos_action_scan() }
    static var scanYourLibraryHint: String { MacStrings.macos_photos_hint_scan() }
    static var scanningStarting: String { MacStrings.macos_photos_page_scanning_starting() }
    static var scanFinished: String { MacStrings.macos_photos_page_scandone() }
    static var chooseWhatComesIn: String { MacStrings.macos_photos_action_choose() }
    static var steadyCanWiden: String { MacStrings.macos_photos_page_steady_widen() }
    static var steadyAll: String { MacStrings.macos_photos_page_steady_all() }
    static var openInJournal: String { MacStrings.macos_photos_action_openjournal() }
    static var checkNow: String { MacStrings.macos_photos_action_checknow() }
    static var turnOff: String { MacStrings.macos_photos_action_turnoff() }
    static var turnOffTitle: String { MacStrings.macos_photos_turnoff_title() }
    static var turnOffBody: String { MacStrings.macos_photos_turnoff_body() }
    static var openSystemSettings: String { MacStrings.macos_screenshot_opensystemsettings() }
    static var checkForUpdates: String { MacStrings.macos_desktopshellmodel_checkforupdates() }
    static var lastChecked: String { MacStrings.macos_screenshot_lastchecked() }
    static var resume: String { ScreenshotCopy.resume }

    static var staysIfDeletedFromPhotos: String { MacStrings.macos_photos_fact_staysifdeleted() }
    static var keepsWhatsIn: String { MacStrings.macos_photos_fact_keepswhatsin() }

    static var unpairedReason: String { MacStrings.macos_photos_reason_unpaired() }
    static var waitingForJournalUpdate: String { MacStrings.macos_photos_reason_journaltooold() }
    static var declinedAtPrompt: String { MacStrings.macos_photos_reason_declined() }
    static var restricted: String { MacStrings.macos_photos_reason_restricted() }
    static var restrictedTile: String { MacStrings.macos_photos_tile_restricted() }
    static var accessOffTile: String { MacStrings.macos_photos_tile_accessoff() }
    static var accessOffLater: String { MacStrings.macos_photos_reason_offlater() }
    static var albumCheckReason: String { MacStrings.macos_photos_reason_albumcheck() }
    static var checkRetryingTile: String { MacStrings.macos_photos_tile_checkretrying() }
    static var checkRetryingLine: String { MacStrings.macos_photos_page_checkretrying() }
    static var checkFailedTile: String { MacStrings.macos_photos_tile_checkfailed() }
    static var checkFailedReason: String { MacStrings.macos_photos_reason_checkfailed() }
    static var scanFailedTile: String { MacStrings.macos_photos_tile_scanfailed() }
    static var scanFailedReason: String { MacStrings.macos_photos_reason_scanfailed() }

    static var driveOfflineTile: String { MacStrings.macos_photos_tile_drive() }
    static var driveOfflineReason: String { MacStrings.macos_photos_reason_drive() }
    static var libraryUnavailableTile: String { MacStrings.macos_photos_tile_unavailable() }
    static var libraryUnavailableReason: String { MacStrings.macos_photos_reason_unavailable() }

    static func grouped(_ value: Int, locale: Locale = .current) -> String {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        return formatter.string(from: NSNumber(value: value))?.latinDigits ?? String(value)
    }

    static func scanningProgress(checked: Int, total: Int, locale: Locale = .current) -> String {
        guard total > 0 else { return scanningStarting }
        return MacStrings.macos_photos_page_scanning_progresscount(
            total,
            grouped(checked, locale: locale),
            grouped(total, locale: locale)
        )
    }

    static func progress(done: Int, total: Int, onPage: Bool, locale: Locale = .current) -> String {
        let d = grouped(done, locale: locale)
        let n = grouped(total, locale: locale)
        return onPage
            ? MacStrings.macos_photos_page_progresscount(total, d, n)
            : MacStrings.macos_photos_tile_progresscount(total, d, n)
    }

    static func steadyLine(canWiden: Bool) -> String {
        canWiden ? steadyCanWiden : steadyAll
    }

    static let shared: any PhotosLibraryVocabulary = MacPhotosLibraryVocabulary()
}

private struct MacPhotosLibraryVocabulary: PhotosLibraryVocabulary {
    var tileSteady: String { MacPhotosCopy.tileSteady }
    var tileScanning: String { MacPhotosCopy.tileScanning }
    var tileChoose: String { MacPhotosCopy.tileChoose }
    var tilePaused: String { MacPhotosCopy.tilePaused }
    var scanFinished: String { MacPhotosCopy.scanFinished }
    var unpairedReason: String { MacPhotosCopy.unpairedReason }
    var limitedAtPrompt: String { MacPhotosCopy.declinedAtPrompt }
    var declinedAtPrompt: String { MacPhotosCopy.declinedAtPrompt }
    var restricted: String { MacPhotosCopy.restricted }
    var limitedTile: String { MacPhotosCopy.accessOffTile }
    var limitedLater: String { MacPhotosCopy.accessOffLater }
    var accessOffTile: String { MacPhotosCopy.accessOffTile }
    var accessOffLater: String { MacPhotosCopy.accessOffLater }
    var albumCheckTile: String { MacPhotosCopy.albumCheckTile }
    var albumCheckReason: String { MacPhotosCopy.albumCheckReason }
    var checkRetryingTile: String { MacPhotosCopy.checkRetryingTile }
    var checkRetryingLine: String { MacPhotosCopy.checkRetryingLine }
    var checkFailedTile: String { MacPhotosCopy.checkFailedTile }
    var checkFailedReason: String { MacPhotosCopy.checkFailedReason }
    var scanFailedTile: String { MacPhotosCopy.scanFailedTile }
    var scanFailedReason: String { MacPhotosCopy.scanFailedReason }

    func scanningProgress(checked: Int, total: Int, locale: Locale) -> String {
        MacPhotosCopy.scanningProgress(checked: checked, total: total, locale: locale)
    }

    func progress(done: Int, total: Int, onPage: Bool, locale: Locale) -> String {
        MacPhotosCopy.progress(done: done, total: total, onPage: onPage, locale: locale)
    }

    func transferProgress(transferred: Int, total: Int, locale: Locale) -> String {
        MacPhotosCopy.progress(done: transferred, total: total, onPage: false, locale: locale)
    }

    func steadyLine(canWiden: Bool) -> String {
        MacPhotosCopy.steadyLine(canWiden: canWiden)
    }
}
