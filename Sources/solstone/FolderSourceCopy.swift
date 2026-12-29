// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import SolstoneCore

/// Owner-visible copy for the folders source, backed by `i18n/catalog/source/en-US.ftl`.
enum FolderSourceCopy {
    static var label: String { MacStrings.macos_folders_label() }
    static var addFolder: String { MacStrings.macos_folders_addfolder() }
    static var chooseFolder: String { MacStrings.macos_folders_choosefolder() }
    static var intro: String { MacStrings.macos_folders_intro() }
    static var unpaired: String { MacStrings.macos_folders_unpaired() }
    static var journalUpdate: String { MacStrings.macos_folders_journalupdate() }
    static var pausedFolder: String { MacStrings.macos_folders_pausedfolder() }
    static var pausedMac: String { MacStrings.macos_folders_pausedmac() }
    static var offReason: String { MacStrings.macos_folders_off() }
    static var stays: String { MacStrings.macos_folders_stays() }
    static var otherOn: String { MacStrings.macos_folders_otheron() }
    static var otherOff: String { MacStrings.macos_folders_otheroff() }
    static var remove: String { MacStrings.macos_folders_remove() }
    static var overlapBody: String { MacStrings.macos_folders_overlapbody() }
    static var overlapChoose: String { MacStrings.macos_folders_overlapchoose() }
    static var overlapOverride: String { MacStrings.macos_folders_overlapoverride() }
    static var whatComesIn: String { MacStrings.macos_folders_whatcomesin() }
    static var kindNotes: String { MacStrings.macos_folders_kind_notes() }
    static var kindNotesDesc: String { MacStrings.macos_folders_kind_notes_desc() }
    static var kindDocuments: String { MacStrings.macos_folders_kind_documents() }
    static var kindDocumentsDesc: String { MacStrings.macos_folders_kind_documents_desc() }
    static var kindTranscripts: String { MacStrings.macos_folders_kind_transcripts() }
    static var kindTranscriptsDesc: String { MacStrings.macos_folders_kind_transcripts_desc() }
    static var kindScreenshots: String { MacStrings.macos_folders_kind_screenshots() }
    static var kindScreenshotsDesc: String { MacStrings.macos_folders_kind_screenshots_desc() }
    static var kindPhotos: String { MacStrings.macos_folders_kind_photos() }
    static var kindPhotosDesc: String { MacStrings.macos_folders_kind_photos_desc() }
    static var kindOther: String { MacStrings.macos_folders_kind_other() }
    static var kindOtherDesc: String { MacStrings.macos_folders_kind_other_desc() }
    static var chooseAtLeastOne: String { MacStrings.macos_folders_chooseatleastone() }
    static var kindsGoingForward: String { MacStrings.macos_folders_kindsgoingforward() }
    static var facetHeading: String { MacStrings.macos_folders_facetheading() }
    static var facetNone: String { MacStrings.macos_folders_facetnone() }
    static var facetHelpNone: String { MacStrings.macos_folders_facethelpnone() }
    static var facetUnpaired: String { MacStrings.macos_folders_facetunpaired() }
    static var facetJournalUpdate: String { MacStrings.macos_folders_facetjournalupdate() }
    static var facetOffline: String { MacStrings.macos_folders_facetoffline() }
    static var previewHeading: String { MacStrings.macos_folders_preview() }
    static var checkingFolder: String { MacStrings.macos_folders_checkingfolder() }
    static var previewZero: String { MacStrings.macos_folders_previewzero() }
    static var estHeading: String { MacStrings.macos_folders_estheading() }
    static var estGloss: String { MacStrings.macos_folders_estgloss() }
    static var estUnpaired: String { MacStrings.macos_folders_estunpaired() }
    static var estOffline: String { MacStrings.macos_folders_estoffline() }
    static var scopeNote: String { MacStrings.macos_folders_scopenote() }
    static var nothingUntilConfirm: String { MacStrings.macos_folders_nothinguntilconfirm() }
    static var noRepeat: String { MacStrings.macos_folders_norepeat() }
    static var previewFailed: String { MacStrings.macos_folders_previewfailed() }
    static var bringInOlder: String { MacStrings.macos_folders_bringinolder() }
    static var backfillStatus: String { MacStrings.macos_folders_backfillstatus() }
    static var icloudNote: String { MacStrings.macos_folders_icloudnote() }
    static var refusedLocal: String { MacStrings.macos_folders_refused() }
    static var refusedStorage: String { MacStrings.macos_folders_refusedstorage() }

    // Locked shared conventions
    static var pause: String { MacStrings.macos_desktop_shared_setup_wizardpausefailure() }
    static var resume: String { MacStrings.macos_desktop_shared_setup_wizardpausefailure2() }
    static var cancel: String { MacStrings.macos_desktop_shared_setup_cancel() }
    static var tryAgain: String { MacStrings.macos_desktop_shared_copy_tryagain() }
    static var openSystemSettings: String { ScreenshotCopy.openSystemSettings }
    static var fromBeforeToday: String { ScreenshotCopy.fromBeforeToday }
    static var startFromToday: String { MacStrings.macos_screenshot_startfromtoday() }
    static var folderLabel: String { ScreenshotCopy.folderLabel }
    static var lastChecked: String { ScreenshotCopy.lastChecked }
    static var waitingLabel: String { ScreenshotCopy.waitingLabel }
    static var moreAboutThis: String { ScreenshotCopy.moreAboutThis }
    static var soFar: String { ScreenshotCopy.soFar }
    static var lastTakenIn: String { ScreenshotCopy.lastTakenIn }

    static func oneIntro(_ folder: String) -> String { MacStrings.macos_folders_oneintro(folder) }
    static func two(_ first: String, _ second: String) -> String { MacStrings.macos_folders_two(first, second) }
    static func many(_ count: Int) -> String { MacStrings.macos_folders_many(count) }
    static func split(on: Int, paused: Int) -> String {
        "\(MacStrings.macos_folders_oncount(on)) · \(MacStrings.macos_folders_pausedcount(paused))"
    }
    static func tileProgress(folder: String, done: Int, total: Int) -> String {
        MacStrings.macos_folders_tileprogresscount(done, folder, MacStrings.number(total))
    }
    static func pageProgress(done: Int, total: Int) -> String {
        MacStrings.macos_folders_pageprogresscount(total, MacStrings.number(done))
    }
    static func waiting(_ count: Int) -> String { MacStrings.macos_folders_waitingcount(count) }
    static func waitingFolder(_ folder: String, count: Int) -> String {
        MacStrings.macos_folders_waitingfoldercount(count, folder)
    }
    static func finishSetup(_ folder: String) -> String { MacStrings.macos_folders_finishsetup(folder) }
    static func needAttentionMany(_ count: Int) -> String { MacStrings.macos_folders_needattentionmany(count) }
    static func alreadyAdded(_ folder: String) -> String { MacStrings.macos_folders_alreadyadded(folder) }
    static func openFolder(_ folder: String) -> String { MacStrings.macos_folders_openfolder(folder) }
    static func removeHeading(_ folder: String) -> String { MacStrings.macos_folders_removeheading(folder) }
    static func removeBody(_ folder: String) -> String { MacStrings.macos_folders_removebody(folder) }
    static func overlapHeading(_ overlap: FolderOverlapInfo) -> String {
        switch overlap.targetKind {
        case .folder: MacStrings.macos_folders_overlapheading_folder(overlap.targetName)
        case .obsidian: MacStrings.macos_folders_overlapheading_obsidian(overlap.targetName)
        case .screenshots: MacStrings.macos_folders_overlapheading_screenshots(overlap.targetName)
        }
    }
    static func overlapFact(_ overlap: FolderOverlapInfo) -> String {
        switch overlap.targetKind {
        case .folder: MacStrings.macos_folders_overlapfact_folder(overlap.targetName)
        case .obsidian: MacStrings.macos_folders_overlapfact_obsidian(overlap.targetName)
        case .screenshots: MacStrings.macos_folders_overlapfact_screenshots(overlap.targetName)
        }
    }
    static func facetHelpSetup(_ facet: String) -> String { MacStrings.macos_folders_facethelpsetup(facet) }
    static func facetHelpActive(_ facet: String) -> String { MacStrings.macos_folders_facethelpactive(facet) }
    static func previewSpan(count: Int, start: String, end: String) -> String {
        MacStrings.macos_folders_previewspan(count, start, end)
    }
    static func previewCount(_ count: Int) -> String { MacStrings.macos_folders_previewcount(count) }
    static func previewBreakdown(contentItems: Int, contentBytes: Int64, metadataOnlyItems: Int) -> String? {
        let size = FolderSourceClassify.formatBytes(contentBytes)
        if contentItems > 0 && metadataOnlyItems > 0 {
            return MacStrings.macos_folders_previewboth(
                MacStrings.macos_folders_previewcontentonly(contentItems, size),
                MacStrings.macos_folders_previewmetaonly(metadataOnlyItems)
            )
        }
        if contentItems > 0 {
            return MacStrings.macos_folders_previewcontentonly(contentItems, size)
        }
        if metadataOnlyItems > 0 {
            return MacStrings.macos_folders_previewmetaonly(metadataOnlyItems)
        }
        return nil
    }
    static func estimateLine(segments: Int, days: Int, thoughts: Int) -> String {
        MacStrings.macos_folders_estvalues(
            MacStrings.macos_folders_estsegments(segments),
            MacStrings.macos_folders_estdays(days),
            MacStrings.macos_folders_estthoughts(thoughts)
        )
    }
    static func confirmTitle(span: FolderSpan, count: Int) -> String {
        if span == .fromToday || count <= 0 {
            return startFromToday
        }
        return MacStrings.macos_folders_bringin(count)
    }
    static func missing(_ folder: String) -> String { MacStrings.macos_folders_missing(folder) }
    static func unreadable(_ folder: String) -> String { MacStrings.macos_folders_unreadable(folder) }
    static func accessOff(_ folder: String) -> String { MacStrings.macos_folders_accessoff(folder) }
    static func cantRead(_ count: Int) -> String? {
        count > 0 ? MacStrings.macos_folders_cantread(count) : nil
    }
    static func fallback(_ count: Int) -> String? {
        count > 0 ? MacStrings.macos_folders_fallback(count) : nil
    }
    static func cloudHeading(for provider: FolderCloudProvider) -> String {
        provider == .icloud
            ? MacStrings.macos_folders_cloud_heading_icloud()
            : MacStrings.macos_folders_cloud_heading_storage()
    }
    static func cloudToggle(for provider: FolderCloudProvider) -> String {
        provider == .icloud
            ? MacStrings.macos_folders_cloud_toggle_icloud()
            : MacStrings.macos_folders_cloud_toggle_storage()
    }
    static func cloudPreviewLine(count: Int, bytes: Int64, on: Bool, provider: FolderCloudProvider) -> String {
        let size = FolderSourceClassify.formatBytes(bytes)
        switch (provider == .icloud, on) {
        case (true, true): return MacStrings.macos_folders_cloud_previewon_icloud(count, size)
        case (true, false): return MacStrings.macos_folders_cloud_previewoff_icloud(count, size)
        case (false, true): return MacStrings.macos_folders_cloud_previewon_storage(count, size)
        case (false, false): return MacStrings.macos_folders_cloud_previewoff_storage(count, size)
        }
    }
    static func cloudWaitingOff(count: Int, provider: FolderCloudProvider) -> String {
        provider == .icloud
            ? MacStrings.macos_folders_cloud_waitingoff_icloud(count)
            : MacStrings.macos_folders_cloud_waitingoff_storage(count)
    }
    static func cloudDownloading(count: Int, provider: FolderCloudProvider) -> String {
        provider == .icloud
            ? MacStrings.macos_folders_cloud_downloading_icloud(count)
            : MacStrings.macos_folders_cloud_downloading_storage(count)
    }
    static func cloudHoldStatus(count: Int, reason: FolderCloudHoldReason) -> String {
        switch reason {
        case .lowPower: return MacStrings.macos_folders_cloud_hold_lowpower(count)
        case .meteredNetwork: return MacStrings.macos_folders_cloud_hold_metered(count)
        case .offline: return MacStrings.macos_folders_cloud_hold_offline(count)
        case .sleeping: return MacStrings.macos_folders_cloud_hold_sleeping(count)
        }
    }
    static func cloudOffNote(for provider: FolderCloudProvider) -> String {
        provider == .icloud
            ? MacStrings.macos_folders_cloud_offnote_icloud()
            : MacStrings.macos_folders_cloud_offnote_storage()
    }
    static func cloudOnNote(for provider: FolderCloudProvider) -> String {
        provider == .icloud
            ? MacStrings.macos_folders_cloud_onnote_icloud()
            : MacStrings.macos_folders_cloud_onnote_storage()
    }
    static func cloudConfirmTitle(for provider: FolderCloudProvider) -> String {
        provider == .icloud
            ? MacStrings.macos_folders_cloud_confirmtitle_icloud()
            : MacStrings.macos_folders_cloud_confirmtitle_storage()
    }
    static func cloudConfirmBody(for provider: FolderCloudProvider, bytes: Int64) -> String {
        let base = provider == .icloud
            ? MacStrings.macos_folders_cloud_confirmbody_icloud()
            : MacStrings.macos_folders_cloud_confirmbody_storage()
        guard bytes > 0 else { return base }
        let sizeLine = MacStrings.macos_folders_cloud_confirmsize(FolderSourceClassify.formatBytes(bytes))
        return "\(base)\n\n\(sizeLine)"
    }
    static func itemCount(_ count: Int) -> String {
        MacStrings.macos_desktopshellmodel_items_plural(count, grouped(count))
    }

    // Folder photo selection
    static var photosHeading: String { MacStrings.macos_folders_photos_heading() }
    static var photosSetupIntro: String { MacStrings.macos_folders_photos_setupintro() }
    static var photosUseSelection: String { MacStrings.macos_folders_photos_useselection() }
    static var photosUseSelectionOff: String { MacStrings.macos_folders_photos_useselectionoff() }
    static var photosFutureOnlyNote: String { MacStrings.macos_folders_photos_futureonlynote() }
    static var photosUseSelectionOn: String { MacStrings.macos_folders_photos_useselectionon() }
    static var photosInterpretation: String { MacStrings.macos_folders_photos_interpretation() }
    static var photosMixed: String { MacStrings.macos_folders_photos_mixed() }
    static var photosPersonal: String { MacStrings.macos_folders_photos_personal() }
    static var photosInterpretationNote: String { MacStrings.macos_folders_photos_interpretationnote() }
    static var photosKeepOriginals: String { MacStrings.macos_folders_photos_keeporiginals() }
    static var photosKeepOriginalsNote: String { MacStrings.macos_folders_photos_keeporiginalsnote() }
    static var photosScanOlder: String { MacStrings.macos_folders_photos_scanolder() }
    static var photosStatusScanning: String { MacStrings.macos_folders_photos_statusscanning() }
    static var photosStatusScanPaused: String { MacStrings.macos_folders_photos_statusscanpaused() }
    static var photosStatusChoose: String { MacStrings.macos_folders_photos_statuschoose() }
    static var photosStatusOlderScanned: String { MacStrings.macos_folders_photos_statusolderscanned() }
    static var photosStatusPaused: String { MacStrings.macos_folders_photos_statuspaused() }
    static var photosStatusWaitingNew: String { MacStrings.macos_folders_photos_statuswaitingnew() }
    static var photosStatusNone: String { MacStrings.macos_folders_photos_statusnone() }
    static var photosExportTakeout: String { MacStrings.macos_folders_photos_exporttakeout() }
    static var photosExportGeneric: String { MacStrings.macos_folders_photos_exportgeneric() }
    static var photosChooseInJournal: String { MacStrings.macos_folders_photos_chooseinjournal() }
    static var photosChooseOlderInJournal: String { MacStrings.macos_folders_photos_chooseolderinjournal() }
    static var photosOpenJournal: String { MacStrings.macos_folders_photos_openjournal() }

    static func photosStatusCounts(inJournal: Int, selected: Int) -> String {
        MacStrings.macos_folders_photos_statuscounts(selected, grouped(inJournal), grouped(selected))
    }

    static func photosStatusInJournal(_ count: Int) -> String {
        MacStrings.macos_folders_photos_statusinjournal(count, grouped(count))
    }

    static func photosStatusWaiting(_ count: Int) -> String {
        MacStrings.macos_folders_photos_statuswaiting(count, grouped(count))
    }

    static func photosStatusUnavailable(_ count: Int) -> String {
        MacStrings.macos_folders_photos_statusunavailable(count, grouped(count))
    }

    static func photosStatusOriginals(_ count: Int) -> String {
        MacStrings.macos_folders_photos_statusoriginals(count, grouped(count))
    }

    static func photosStatusUndated(_ count: Int) -> String {
        MacStrings.macos_folders_photos_statusundated(count, grouped(count))
    }

    // Software packages
    static var softwareLeftOut: String { MacStrings.macos_folders_software_leftout() }
    static var softwareHeading: String { MacStrings.macos_folders_software_heading() }
    static var softwareToggle: String { MacStrings.macos_folders_software_toggle() }
    static func softwareShowAll(_ count: Int) -> String {
        MacStrings.macos_folders_software_showall(grouped(count))
    }
    static var softwareOffNote: String { MacStrings.macos_folders_software_offnote() }
    static var softwareOnNote: String { MacStrings.macos_folders_software_onnote() }
    static var softwareStaysNote: String { MacStrings.macos_folders_software_staysnote() }
    static var softwareConfirmTitle: String { MacStrings.macos_folders_software_confirmtitle() }
    static var softwareConfirmBody: String { MacStrings.macos_folders_software_confirmbody() }
    static var softwareConfirmAction: String { MacStrings.macos_folders_software_confirmaction() }

    private static func grouped(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        return formatter.string(from: NSNumber(value: value))?.latinDigits ?? String(value)
    }
}
