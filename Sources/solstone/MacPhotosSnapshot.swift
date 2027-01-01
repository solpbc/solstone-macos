// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import SolstonePhotosCore

/// Immutable presentation snapshot of the Mac Photo Library source.
/// Both the live shell and snapshot/design-QA harnesses render from this value.
/// Applies identically across all supported macOS versions (`15.0+`, no OS 27 gate).
struct MacPhotosSnapshot: Equatable, Sendable {
    var state: DeckStateWord
    /// Drawn under the state word on the Home tile, or nil when the state word says it all.
    var subline: String?
    /// The single reason/status line shown above the action button on the source page.
    var reason: String?
    /// The single primary action button shown under `reason`, if any.
    var action: DeckSourceAction?
    /// Optional VoiceOver accessibility hint for the primary action button (`MP22`, `MP29`).
    var actionHint: String?
    /// Tile & page verdict switch state; `nil` hides the switch.
    var switchOn: Bool?
    /// Timestamp of the last completed library scan or delta check (`last checked` fact).
    /// Nil until the first check completes.
    var lastCheckedAt: Date?
    /// True while this Mac is actively running Photos so the menu can offer whole-computer `pause`.
    var runningForMacPause: Bool
    /// True while whole-computer pause holds Photos (journal Photos source stays unpaused for peers).
    var pausedForMac: Bool
    /// True when the source should be declared to `SharedSources` (`used on {devices}`).
    var configuredForDeclaration: Bool
    /// True while scanning or transferring so `FolderSyncWorker` polls on a shorter cadence.
    var busy: Bool
    /// Sealed non-refused local photo copies genuinely queued to sync (0 when source inactive/unpaired/unsupported).
    var photosWaiting: Int = 0
    /// Copies are here that `photosWaiting` leaves out, because they can't go in yet.
    var holdsUncounted = false
    /// At least one local photo copy in the outbox was refused by the journal while Photos is active.
    var hasRefusedCopy = false
    /// True when the source page should offer confirmed turn off photos.
    var showsTurnOff: Bool = false
    /// True once Photos has ever been enabled on this Mac.
    var everEnabled: Bool = false

    static let notSetUp = MacPhotosSnapshot(
        state: .readyToSetUp,
        subline: nil,
        reason: MacPhotosCopy.unpairedReason,
        action: nil,
        actionHint: nil,
        switchOn: nil,
        lastCheckedAt: nil,
        runningForMacPause: false,
        pausedForMac: false,
        configuredForDeclaration: false,
        busy: false,
        photosWaiting: 0,
        showsTurnOff: false,
        everEnabled: false
    )

    static func resolve(
        paired: Bool,
        access: PhotosAccessState,
        capability: PhotosLibraryEngine.CapabilityState,
        availability: PhotosLibraryAvailabilityState,
        document: PhotosLibraryDocument,
        isScanning: Bool,
        isSyncingCopies: Bool,
        scanChecked: Int,
        scanTotal: Int,
        journal: PhotosJournalDashboardSummary?,
        lastPromptResult: PhotosAccessState?,
        ownerPaused: Bool,
        switchingLibraryGuard: Bool = false,
        outboxWaitingCount: Int = 0,
        outboxHasRefusedCopy: Bool = false,
        libraryHoldsMore: Bool = false,
        vocabulary: any PhotosLibraryVocabulary = MacPhotosCopy.shared,
        locale: Locale = .current,
        now: Date = Date(),
        persistentErrorThreshold: Int = 3,
        persistentErrorAgeSeconds: TimeInterval = 24 * 60 * 60
    ) -> MacPhotosSnapshot {
        let lastChecked = document.lastChangeCheckAt
        let turnedOffInJournal = journal?.state == "off" || document.pendingJournalTurnOff
        let journalTooOld = paired && capability == .notListed
        let busy = isScanning || isSyncingCopies
        let kept = document.enabled && !turnedOffInJournal && (outboxWaitingCount > 0 || libraryHoldsMore)
        let hasRefused = paired && document.enabled && !turnedOffInJournal && outboxHasRefusedCopy

        // Base resolution delegates to the shared cross-platform resolver.
        let base = PhotosLibraryViewState.resolve(
            paired: paired,
            access: access,
            capability: capability,
            document: document,
            isScanning: isScanning,
            scanChecked: scanChecked,
            scanTotal: scanTotal,
            journal: journal,
            lastPromptResult: lastPromptResult,
            vocabulary: vocabulary,
            locale: locale,
            now: now,
            persistentErrorThreshold: persistentErrorThreshold,
            persistentErrorAgeSeconds: persistentErrorAgeSeconds
        )

        // Mac-only library availability edges apply only when enabled, not turned off, access is full,
        // and the journal is paired & capable (not in one of the five hard faults or off/ready states).
        let activeLibraryContext = paired
            && !journalTooOld
            && document.enabled
            && !turnedOffInJournal
            && access == .full
            && journal?.isAlbumCheckHold != true
            && !document.paused
            && journal?.state != "paused"

        if activeLibraryContext {
            switch availability {
            case .available:
                if switchingLibraryGuard && !document.scanComplete {
                    let sub = MacPhotosCopy.tileScanning
                    let reason = MacPhotosCopy.scanningProgress(
                        checked: scanChecked,
                        total: scanTotal,
                        locale: locale
                    )
                    return applyWholeComputerPause(
                        MacPhotosSnapshot(
                            state: .settingUp,
                            subline: sub,
                            reason: reason,
                            action: nil,
                            actionHint: nil,
                            switchOn: nil,
                            lastCheckedAt: lastChecked,
                            runningForMacPause: true,
                            pausedForMac: false,
                            configuredForDeclaration: false,
                            busy: true,
                            showsTurnOff: true,
                            everEnabled: true
                        ),
                        ownerPaused: ownerPaused, kept: kept, hasRefusedCopy: hasRefused
                    )
                }
            case .switchingSystemLibrary:
                // 3143: silent rescan posture — ordinary `setting up`, never a fault or menu dot.
                return applyWholeComputerPause(
                    MacPhotosSnapshot(
                        state: .settingUp,
                        subline: MacPhotosCopy.tileScanning,
                        reason: MacPhotosCopy.scanningStarting,
                        action: nil,
                        actionHint: nil,
                        switchOn: nil,
                        lastCheckedAt: lastChecked,
                        runningForMacPause: true,
                        pausedForMac: false,
                        configuredForDeclaration: false,
                        busy: true,
                        showsTurnOff: true,
                        everEnabled: true
                    ),
                    ownerPaused: ownerPaused, kept: kept, hasRefusedCopy: hasRefused
                )
            case .volumeOffline:
                // 3114: calm `on` line, no menu dot, no journal attention.
                return applyWholeComputerPause(
                    MacPhotosSnapshot(
                        state: .on,
                        subline: MacPhotosCopy.driveOfflineTile,
                        reason: MacPhotosCopy.driveOfflineReason,
                        action: nil,
                        actionHint: nil,
                        switchOn: true,
                        lastCheckedAt: lastChecked,
                        runningForMacPause: true,
                        pausedForMac: false,
                        configuredForDeclaration: true,
                        busy: false,
                        showsTurnOff: true,
                        everEnabled: true
                    ),
                    ownerPaused: ownerPaused, kept: kept, hasRefusedCopy: hasRefused
                )
            case .relinquishingBundle, .inFileProviderSyncRoot, .unavailable:
                // 3142, 5423, or no System Photo Library: calm `on` line, no menu dot.
                return applyWholeComputerPause(
                    MacPhotosSnapshot(
                        state: .on,
                        subline: MacPhotosCopy.libraryUnavailableTile,
                        reason: MacPhotosCopy.libraryUnavailableReason,
                        action: nil,
                        actionHint: nil,
                        switchOn: true,
                        lastCheckedAt: lastChecked,
                        runningForMacPause: true,
                        pausedForMac: false,
                        configuredForDeclaration: true,
                        busy: false,
                        showsTurnOff: true,
                        everEnabled: true
                    ),
                    ownerPaused: ownerPaused, kept: kept, hasRefusedCopy: hasRefused
                )
            }
        }

        // Map shared PhotosSourceState onto the locked seven desktop words.
        var state: DeckStateWord = switch base.sourceState {
        case .off: .off
        case .readyToSetUp: .readyToSetUp
        case .enrolling: .settingUp
        case .checking: .checking
        case .active: .on
        case .paused: .paused
        case .needsAttention: .needsAttention
        }

        var subline: String? = base.showsTileSubtext ? base.tileSubtext : nil
        var reason: String? = base.pageReason ?? base.pageSubline
        var action: DeckSourceAction? = mapAction(base.primaryAction)
        var actionHint: String? = hint(for: action)
        let switchOn: Bool? = base.tileControl == .toggle ? !base.isPaused : nil

        // Mac-specific slot refinements:
        if state == .needsAttention && access == .restricted && document.everEnabled && document.enabled && !turnedOffInJournal {
            // MP47 concise tile sub-line; MP26 stays the page reason.
            subline = MacPhotosCopy.restrictedTile
            reason = MacPhotosCopy.restricted
            action = nil
            actionHint = nil
        } else if !isScanning, journal?.isAlbumCheckHold == true, document.enabled, !turnedOffInJournal, access == .full {
            // 422 album contract stop: action opens Updates and triggers a check.
            state = .needsAttention
            subline = MacPhotosCopy.albumCheckTile
            reason = MacPhotosCopy.albumCheckReason
            action = .checkPhotosUpdates
            actionHint = nil
        } else if base.showsWaitingForJournalUpdate {
            state = .readyToSetUp
            subline = nil
            reason = MacPhotosCopy.waitingForJournalUpdate
            action = nil
            actionHint = nil
        } else if state == .off {
            subline = nil
            if !paired {
                reason = MacPhotosCopy.unpairedReason
                action = nil
            } else {
                reason = MacPhotosCopy.offLine
                action = access == .full ? .scanPhotosLibrary : .turnOnPhotos
            }
            actionHint = hint(for: action)
        } else if state == .readyToSetUp && base.showsAlreadyGrantedLine {
            reason = MacPhotosCopy.alreadyGranted
        } else if state == .paused && base.isPaused {
            // Photos source itself paused (journal-wide).
            subline = MacPhotosCopy.tilePaused
            reason = MacPhotosCopy.tilePaused
            action = .resumePhotos
            actionHint = nil
        } else if state == .on && action == nil && base.showsOpenJournalDoor {
            // Distinguish retrying check failure (no action per spec § 3.2) from steady / bringing in.
            let isCheckRetrying = subline == MacPhotosCopy.checkRetryingTile
                || subline == MacPhotosCopy.scanFailedTile
                || reason == MacPhotosCopy.checkRetryingLine
                || reason == MacPhotosCopy.scanFailedReason
            if !isCheckRetrying {
                if let journal,
                   (journal.substate == "bringing_in" && journal.progress.chosenTotal > 0) || (journal.progress.pendingAnalysis ?? 0) > 0,
                   let transferred = journal.progress.transferred {
                    let total = transferred + journal.progress.waitingOnPhone
                    if total > 0 {
                        reason = MacPhotosCopy.progress(done: transferred, total: total, onPage: true, locale: locale)
                    }
                }
                action = .openPhotosInJournal
                actionHint = nil
            }
        }

        // Only `on`, `paused`, and `needsAttention` are active declarations (off/ready/settingUp are not).
        let configuredForDeclaration = document.enabled && !turnedOffInJournal
            && (state == .on || state == .paused || state == .needsAttention)
        let runningForMacPause = document.enabled && !turnedOffInJournal && (state == .on || state == .settingUp)

        let deliverable = paired
            && !journalTooOld
            && document.enabled
            && !turnedOffInJournal
            && access == .full
            && availability == .available
            && journal?.isAlbumCheckHold != true
        let resolved = MacPhotosSnapshot(
            state: state,
            subline: subline,
            reason: reason,
            action: action,
            actionHint: actionHint,
            switchOn: switchOn,
            lastCheckedAt: lastChecked,
            runningForMacPause: runningForMacPause,
            pausedForMac: false,
            configuredForDeclaration: configuredForDeclaration,
            busy: busy && state != .paused && state != .off && state != .readyToSetUp,
            photosWaiting: deliverable ? max(0, outboxWaitingCount) : 0,
            showsTurnOff: state != .readyToSetUp && base.showsTurnOff,
            everEnabled: document.everEnabled || document.enabled
        )
        return applyWholeComputerPause(resolved, ownerPaused: ownerPaused, kept: kept, hasRefusedCopy: hasRefused)
    }

    private static func applyWholeComputerPause(
        _ snapshot: MacPhotosSnapshot,
        ownerPaused: Bool,
        kept: Bool,
        hasRefusedCopy: Bool
    ) -> MacPhotosSnapshot {
        var copy = snapshot
        copy.holdsUncounted = kept && snapshot.photosWaiting == 0
        copy.hasRefusedCopy = hasRefusedCopy
        guard ownerPaused, snapshot.state == .on || snapshot.state == .settingUp else {
            return copy
        }
        // Whole-computer pause keeps the sub-line it had; header carries `resume`.
        copy.state = .paused
        copy.reason = nil
        copy.action = nil
        copy.actionHint = nil
        copy.runningForMacPause = false
        copy.pausedForMac = true
        copy.busy = false
        return copy
    }

    private static func mapAction(_ action: PhotosLibraryViewState.PrimaryAction) -> DeckSourceAction? {
        switch action {
        case .none: nil
        case .turnOn: .turnOnPhotos
        case .scanLibrary: .scanPhotosLibrary
        case .chooseInJournal: .choosePhotosInJournal
        case .openSettings: .openPhotosSettings
        case .checkNow: .checkPhotosNow
        }
    }

    private static func hint(for action: DeckSourceAction?) -> String? {
        switch action {
        case .turnOnPhotos: MacPhotosCopy.turnOnHint
        case .scanPhotosLibrary: MacPhotosCopy.scanYourLibraryHint
        default: nil
        }
    }
}
