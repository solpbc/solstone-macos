// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation

extension AppState {
    /// Whether this Mac has a journal on record, the same test the status classifier uses.
    var deckHasJournal: Bool {
        tunnelLifecycleOwner.pairingIdentityRead != .absent || config.isUploadConfigured
    }

    var canOfferLocalJournal: Bool {
#if DEBUG || SOLSTONE_TEST_SUPPORT
        if let inputs = snapshotJournalPillInputs {
            return !inputs.hasJournal && !inputs.bundledService && !inputs.pairingEnded && !inputs.markHeld
        }
#endif
        if tunnelLifecycleOwner.pairingEnded || canResumeKeyedComparison { return false }
        return !deckHasJournal && config.serviceMode != .bundled
    }

    /// A confirmed journal may be offline. Pending comparisons cannot anchor a range.
    var canChooseJournalRange: Bool {
#if DEBUG || SOLSTONE_TEST_SUPPORT
        if let snapshotDeckInputs { return snapshotDeckInputs.canChooseJournalRange }
#endif
        return deckHasJournal && isJournalMarkConfirmed
    }

    /// Everything the deck's tiles are derived from, read off the running app.
    var deckInputs: DeckInputs {
#if DEBUG || SOLSTONE_TEST_SUPPORT
        if let snapshotDeckInputs { return snapshotDeckInputs }
#endif
        var i = DeckInputs()
        i.paired = deckHasJournal
        i.markConfirmed = isJournalMarkConfirmed
        i.ownerPaused = pauseManager.isPaused

        i.microphoneOn = config.isMicrophoneCaptureEnabled
        i.microphoneEverGranted = capture.microphoneEverGranted
        if !initialPermissionCheckComplete {
            i.microphoneAccess = .unknown
        } else {
            switch microphoneAuthorizationCause {
            case .authorized: i.microphoneAccess = .granted
            case .notDetermined: i.microphoneAccess = .notAsked
            case .denied: i.microphoneAccess = .denied
            case .restricted: i.microphoneAccess = .restricted
            case .unknown: i.microphoneAccess = .unknown
            }
        }
        i.microphoneLive = Self.deckLive(permissionSourceLiveState(for: .microphone))

        i.systemAudioOn = config.isSystemAudioCaptureEnabled
        i.systemAudioEverGranted = capture.systemAudioEverGranted
        if !initialPermissionCheckComplete {
            i.systemAudioAccess = .unknown
        } else {
            switch systemAudioAuthorizationCause {
            case .authorized: i.systemAudioAccess = .granted
            case .notDetermined: i.systemAudioAccess = .notAsked
            case .denied: i.systemAudioAccess = .denied
            case .unknown: i.systemAudioAccess = .unknown
            }
        }
        i.systemAudioLive = Self.deckLive(permissionSourceLiveState(for: .systemAudio))

        i.screenOn = config.isScreenCaptureEnabled
        i.screenEverGranted = capture.screenRecordingEverGranted
        if !initialPermissionCheckComplete {
            i.screenAccess = .unknown
        } else if screenRecordingGranted {
            i.screenAccess = .granted
        } else if capture.screenRecordingNeedsRestart {
            i.screenAccess = .needsRestart
        } else if capture.screenRecordingHasPrompted() {
            i.screenAccess = .denied
        } else {
            i.screenAccess = .notAsked
        }
        i.screenLive = Self.deckLive(permissionSourceLiveState(for: .screen))
        i.screenFailure = capture.screenFailure
        i.activityEnabled = config.isActivityEnabled
        if let activity = activitySource {
            i.activityGoingIn = activity.enabled && !activity.paused && !activity.failed
            i.activityFailed = activity.enabled && activity.failed
        } else {
            i.activityGoingIn = false
            i.activityFailed = false
        }
        i.privateWindowsNeedAttention = effectivePrivateWindowsNeedAttention
        i.privateWindowsLine = UICopy.SETTINGS_ATTENTION_PRIVATE_WINDOWS
        if let error = errorMessage {
            let sources = errorSources.isEmpty ? CaptureSources.all : errorSources
            if sources.intersects(.audio) { i.audioCaptureError = error }
            if sources.contains(.screen) { i.screenCaptureError = error }
        }

        i.terminalOn = config.isTerminalEnabled
        if let terminalSource {
            switch terminalSource.state {
            case .off: i.terminalState = .off
            case .paused: i.terminalState = .paused
            case .tmuxNotFound: i.terminalState = .tmuxNotFound
            case .oldAppInstalled: i.terminalState = .oldAppInstalled
            case .running: i.terminalState = .running
            case .restarting: i.terminalState = .restarting
            case .failed: i.terminalState = .failed
            }
            if let refusal = terminalMoveRefusal {
                i.terminalProblem = refusal
            }
        } else {
            i.terminalState = .unknown
        }

#if SOLSTONE_BROWSER_INTAKE_PREVIEW
        i.browsersOn = config.isBrowserIntakeEnabled
        i.browserState = deckBrowserState
        i.browserEverSetUp = !browserHostSnapshot.value.profiles.all.isEmpty
            || (sourceTotalsView.map { $0.browsersTotal > 0 || $0.browsersLast != nil } ?? true)
#else
        i.browsersOn = false
#endif

        if let obsidianSource {
            switch obsidianSource.isOn ? obsidianSource.phase : .off {
            case .off: i.obsidianState = .off
            case .on: i.obsidianState = .on
            case .paused: i.obsidianState = .paused
            case .settingUp, .needsConfirmation: i.obsidianState = .needsConfirmation
            case .waitingForJournalUpdate: i.obsidianState = .waitingForJournalUpdate
            case .needsAttention: i.obsidianState = .needsAttention
            }
            i.obsidianVaultName = obsidianSource.snapshot.state.vaultName
            i.obsidianAttentionLine = UICopy.Obsidian.attentionLine(
                vaultUnreadable: obsidianSource.snapshot.vaultUnreadable,
                partUnreadable: obsidianSource.snapshot.partUnreadable
            )
        } else {
            i.obsidianState = .unknown
        }
        if let screenshotSource {
            i.screenshot = screenshotSource.snapshot
        }
        if let photosSource {
            i.photos = photosSource.snapshot
        }
        if let folderSource {
            i.folders = folderSource.snapshot
        }
        i.agentSyncPaused = config.syncPaused
        i.agentSessions = agentSessions
        i.agentSessionsBusySlugs = agentSessionsInFlight
        return i
    }

    static func deckLive(_ state: PermissionSourceLiveState) -> DeckMediaLive {
        switch state {
        case .on: return .on
        case .paused(.owner): return .ownerPaused
        case .paused(.protectedVideo): return .protectedVideo
        case .off, .notRunning: return .notRunning
        }
    }

#if SOLSTONE_BROWSER_INTAKE_PREVIEW
    static func browserConfiguredForDeclaration(
        snapshot: BrowserHostSnapshotValue,
        safariExtensionNeedsAttention: Bool,
        now: Date
    ) -> Bool {
        browserBrandRows(snapshot, now: now).contains { $0.connectedCount > 0 }
            || safariExtensionNeedsAttention
            || snapshot.registration.values.contains { $0.state == .refused }
    }

    private static let browserSyncHoldReasons: Set<String> = [
        "relay_unavailable",
        "journal_rejected",
        "resource_exhausted",
        "queue_full",
        "age_policy",
    ]

    static func deriveDeckBrowserState(
        snapshot: BrowserHostSnapshotValue,
        safariExtensionNeedsAttention: Bool,
        hasJournal: Bool,
        ownerPaused: Bool,
        startupState: BrowserIntakeStartupState = .started,
        now: Date
    ) -> DeckBrowserState {
        let beforePause: DeckBrowserState = {
            if safariExtensionNeedsAttention {
                return .fault(UICopy.SOURCES_BROWSER_SAFARI_UNAVAILABLE, action: .openSafariSettings)
            }
            if snapshot.registration.values.contains(where: { $0.state == .refused }) {
                return .fault(UICopy.SOURCES_BROWSER_REGISTRATION_BROKEN, action: nil)
            }
            // Without a journal, browser pages wait for one: setup, not a fault.
            if !hasJournal { return .notPaired }
            if startupState == .failed {
                return .fault(UICopy.SOURCES_BROWSER_CANNOT_START, action: .retryBrowsers)
            }
            let verdict = browserOwnerVerdict(
                mediaSourcesEmpty: true, mediaRecording: false, mediaPaused: false, snapshot: snapshot, now: now
            )
            let connected = browserBrandRows(snapshot, now: now).filter { $0.connectedCount > 0 }.map(\.brand.displayName)
            switch verdict.lead {
            case .ready, .waiting, .mediaUnchanged, .custodyFull:
                return .running(connected: connected)
            case .paused: return .paused
            case .notPaired: return .notPaired
            case .unknown, .draining, .intakeOff, .shutdown, .sessionClosed: return .checking
            case .unavailable:
                if startupState == .idle || startupState == .starting {
                    return .checking
                }
                return .fault(UICopy.SOURCES_BROWSER_CANNOT_START, action: .retryBrowsers)
            case .hold(let reason):
                if browserSyncHoldReasons.contains(reason) {
                    return .running(connected: connected)
                }
                if reason == "unaccepted_lost" {
                    return .fault(UICopy.SOURCES_BROWSER_LOST_AND_HELD, action: nil)
                }
                if reason == "local_io" {
                    return .fault(UICopy.SOURCES_BROWSER_HELD, action: nil)
                }
                return .fault(UICopy.SOURCES_BROWSER_HELD, action: .retryBrowsers)
            }
        }()
        return deckBrowserStatePausing(beforePause, ownerPaused: ownerPaused)
    }

    /// Pausing turns only a running browser source to `paused`; one waiting for a journal stays
    /// `ready to set up` through the pause.
    var deckBrowserState: DeckBrowserState {
        Self.deriveDeckBrowserState(
            snapshot: browserHostSnapshot.value,
            safariExtensionNeedsAttention: safariExtensionNeedsAttention,
            hasJournal: deckHasJournal,
            ownerPaused: pauseManager.isPaused,
            startupState: browserIntakeStartupState,
            now: Date()
        )
    }
#endif

    var deckTiles: [DeckTile] {
        let inputs = deckInputs
        return deriveDeck(inputs, sources: visibleDeckSources(inputs))
    }

    /// Nothing is counted as waiting to sync, yet status cannot claim everything is in the journal:
    /// either nothing has been delivered yet, or an active source still holds refused or failed items
    /// on this Mac.
    var showsNothingWaiting: Bool {
        if uploadCoordinator.lastJournalDeliveryOutcome == .noDeliveryYet {
            return true
        }
        if uploadCoordinator.hasRefusedSegments {
            return true
        }
        if folderSource?.snapshot.hasRefusedItem == true {
            return true
        }
        if photosSource?.snapshot.hasRefusedCopy == true {
            return true
        }
        if screenshotSource?.snapshot.hasRefused == true {
            return true
        }
        if let obsidianSource, obsidianSource.isOn,
           obsidianSource.snapshot.setAside > 0 || obsidianSource.snapshot.tooLarge > 0 {
            return true
        }
        if terminalSource?.hasRefused == true {
            return true
        }
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
        if browserHostSnapshot.value.hasRefusedPeriods {
            return true
        }
#endif
        if glow?.conflict == true {
            return true
        }
        if agentSessions.hasUnqueuedFailure {
            return true
        }
        return false
    }

    /// What each source has taken in on this install, or nil when the record can't be read.
    var sourceTotalsView: SourceTotals.View? {
#if DEBUG || SOLSTONE_TEST_SUPPORT
        if let snapshotSourceTotals { return snapshotSourceTotals }
#endif
        return SourceTotalsInstall.currentStore()?.view()
    }

    /// Per-source sealed waiting counts across every waiting-capable source on this Mac.
    var waitingCountsBySource: [StatusWaitingSource: Int] {
        var counts: [StatusWaitingSource: Int] = [:]

        // 1-2. Media segments (primary-origin attributed; sum == uploadCoordinator.pendingCount)
        let primary = uploadCoordinator.waitingPrimaryCounts
        if !primary.isEmpty {
            let screenCount = primary[.screen] ?? 0
            let audioCount = primary[.audio] ?? 0
            if screenCount > 0 { counts[.screen] = screenCount }
            if audioCount > 0 { counts[.audio] = audioCount }
            let residual = uploadCoordinator.pendingCount - (screenCount + audioCount)
            if residual > 0 {
                counts[.screen, default: 0] += residual
            }
        } else if uploadCoordinator.pendingCount > 0 {
            counts[.screen] = uploadCoordinator.pendingCount
        }

        // 3. Terminal (sealed finished spool + legacy minus refused/unsendable)
        if let terminalWaiting = terminalSource?.waitingCount, terminalWaiting > 0 {
            counts[.terminal] = terminalWaiting
        }

        // 4. Browsers (finalized non-empty periods, excluding open & refused/failed states)
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
        let browserWaiting = browserHostSnapshot.value.finalizedWaitingCount
        if browserWaiting > 0 {
            counts[.browsers] = browserWaiting
        }
#endif

        // 5. Obsidian (sealed outbox files only; 0 when off / confirming / waiting for journal update)
        if let obsidianSource,
           obsidianSource.isOn,
           obsidianSource.phase != .needsConfirmation,
           obsidianSource.phase != .waitingForJournalUpdate,
           obsidianSource.snapshot.sealedOutboxFiles > 0 {
            counts[.obsidian] = obsidianSource.snapshot.sealedOutboxFiles
        }

        // 6. Screenshots (already gated inside `presentScreenshots` on enabled/confirmed/access/capability)
        if let screenshotWaiting = screenshotSource?.snapshot.waiting, screenshotWaiting > 0 {
            counts[.screenshots] = screenshotWaiting
        }

        // 7. Folders + folder photos (closed windows + pendingWanted, gated on active folders & capability)
        if let folderWaiting = folderSource?.snapshot.sealedWaiting, folderWaiting > 0 {
            counts[.folders] = folderWaiting
        }

        // 8. Mac Photos (outbox non-refused copies, gated inside `MacPhotosSnapshot.resolve`)
        if let photosWaiting = photosSource?.snapshot.photosWaiting, photosWaiting > 0 {
            counts[.photos] = photosWaiting
        }

        // 8b. Coding agent sources (Claude Code and Codex pending queues)
        if agentSessions.claudeCode.pending > 0 {
            counts[.claudeCode] = agentSessions.claudeCode.pending
        }
        if agentSessions.codex.pending > 0 {
            counts[.codex] = agentSessions.codex.pending
        }

        // 9. Imports + Google Takeout Photos
        let imports = importSource?.snapshot
        let ordinaryImportWaiting = imports?.countsAsWaiting ?? 0
        let takeoutWaiting: Int = {
            guard let data = importSource?.takeoutPhotosData, !data.isEmpty else { return 0 }
            return TakeoutPhotosModel.decode(data).waitingCount
        }()
        let totalImportWaiting = ordinaryImportWaiting + takeoutWaiting
        if totalImportWaiting > 0 {
            counts[.import] = totalImportWaiting
        }

        // 10. Glow (non-conflicted ready glows, only when glow is available for this pairing)
        if let glow, glow.available, glow.pending > 0 {
            counts[.glow] = glow.pending
        }

        return counts
    }

    var journalPillInputs: JournalPillInputs {
#if DEBUG || SOLSTONE_TEST_SUPPORT
        if let snapshotJournalPillInputs { return snapshotJournalPillInputs }
#endif
        var i = JournalPillInputs()
        i.bundledService = config.serviceMode == .bundled
        i.hasJournal = deckHasJournal
        i.markHeld = needsJournalMarkConfirmation
        i.pairingEnded = tunnelLifecycleOwner.pairingEnded
        if canResumeKeyedComparison {
            i.markHeld = true
            i.bundledService = false
            i.hasJournal = true
        }
        i.syncPaused = config.syncPaused
        switch tunnelLifecycleOwner.connectionVerdict.failureCause {
        case .revoked, .mismatch, .notEntitled: i.pairingRefused = true
        default: i.pairingRefused = false
        }
        i.connection = deckConnection(classifyJournalConnection(
            isPairedIngestReady: isPairedIngestReady,
            presentedConnection: tunnelLifecycleOwner.presentedConnection,
            uploadStatus: uploadCoordinator.status,
            lastHealthReason: uploadCoordinator.lastHealthReason
        ))
        i.upload = deckUploadPhase(uploadCoordinator.status)
        let bySource = waitingCountsBySource
        i.waitingSources = StatusWaitingSource.allCases.filter { (bySource[$0] ?? 0) > 0 }
        i.waitingCounts = bySource
        i.pending = bySource.values.reduce(0, +)
        i.hasInterruptedRecording = uploadCoordinator.hasInterruptedRecording
        i.waitingUnavailable = uploadCoordinator.waitingUnavailable || importSource?.snapshot.storeUnreadable == true
        i.activelyTransferring = syncPresentationActivelyTransferring
        i.syncingLingers = syncPresentationLingers
        let imports = importSource?.snapshot
        i.readyToReview = deckHasJournal ? ((imports?.readyToReviewCount ?? 0) + journalOnlyStagedReviews.count) : 0
        if deckHasJournal, importHasFault {
            i.held = .importsNeedYou
        }
        return i
    }

    /// The line above every page while a change the owner made isn't saved.
    var saveErrorLine: String? {
        if let configSaveError { return configSaveError }
        var sources: [String] = []
        if folderSource?.snapshot.isChoiceUnsaved == true { sources.append(FolderSourceCopy.label) }
        if obsidianSource?.unsavedChoice != nil { sources.append(MacStrings.macos_ui_obsidian()) }
        if screenshotSource?.snapshot.isChoiceUnsaved == true { sources.append(ScreenshotCopy.label) }
        guard !sources.isEmpty else { return nil }
        return UICopy.unsavedSourceChoice(sources: sources)
    }

    var journalPill: JournalPill { deriveJournalPill(journalPillInputs) }

    var homeJournalStage: HomeJournalStage? {
        deriveHomeJournalStage(
            isNeverPairedLocalOnly: isNeverPairedLocalOnly, pill: journalPill, firstFill: currentFirstFill != nil
        )
    }

    /// Nil when another journal has been connected since.
    var currentFirstFill: FirstJournalFill? {
        firstFill.flatMap { $0.journal == tunnelLifecycleOwner.pairingIdentityRead ? $0 : nil }
    }

    /// Runs with every change to the count or the connection, whether or not Home is showing.
    func advanceFirstFill() {
        guard let fill = currentFirstFill else { return }
        let next = fill.advanced(pill: journalPill, pending: journalPillInputs.pending)
        if next != firstFill { firstFill = next }
    }

    /// Memories this Mac still has that the waiting counts leave out, such as notes the journal is
    /// too old to take, returning setup, opted-in cloud downloads, held Glows, or a manual-resume
    /// Takeout Photos run. While there are any, nothing may say everything is in.
    var holdsUncountedMemories: Bool {
        if let obsidianSource, obsidianSource.isOn {
            let obsidianHoldsPending = obsidianSource.snapshot.sealedOutboxFiles > 0 || obsidianSource.snapshot.waiting > 0
            switch obsidianSource.phase {
            case .needsConfirmation, .settingUp:
                if obsidianHoldsPending || obsidianSource.isReturningSetup {
                    return true
                }
            case .waitingForJournalUpdate:
                if obsidianHoldsPending {
                    return true
                }
            case .off, .on, .paused, .needsAttention:
                break
            }
        }
        if folderSource?.snapshot.holdsUncounted == true {
            return true
        }
        if screenshotSource?.snapshot.holdsUncounted == true {
            return true
        }
        if photosSource?.snapshot.holdsUncounted == true {
            return true
        }
        if let glow, !glow.available, glow.pending > 0 {
            return true
        }
        if let data = importSource?.takeoutPhotosData, !data.isEmpty,
           TakeoutPhotosModel.decode(data).holdsBack {
            return true
        }
        return false
    }

    /// Setup has its own create step while it's open, so the menu leaves it to that.
    var menuOffersJournal: Bool { canOfferLocalJournal && setupModel.phase == nil }

    /// The one switch action every surface shares. Obsidian's on needs a folder, so its caller
    /// opens its page instead; this only turns it off.
    func setDeckSource(_ source: DeckSource, on: Bool) {
        switch source {
        case .audio, .screen:
            if !on {
                if source == .audio {
                    PermissionCompanionCoordinator.shared.dismissIfActive(for: .microphone, reason: .sourceTurnedOff)
                    PermissionCompanionCoordinator.shared.dismissIfActive(for: .systemAudio, reason: .sourceTurnedOff)
                } else {
                    PermissionCompanionCoordinator.shared.dismissIfActive(for: .screenRecording, reason: .sourceTurnedOff)
                }
            }
            var next = config
            if source == .audio { next.isMicrophoneCaptureEnabled = on } else { next.isScreenCaptureEnabled = on }
            updateConfig(next)
            Task { await applySelectedSourcesToRunningSession() }
        case .terminal:
            setTerminalEnabled(on)
        case .browsers:
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
            setBrowserIntakeEnabled(on)
#endif
        case .obsidian:
            guard !on, let obsidianSource else { return }
            Task { await obsidianSource.turnOff() }
        case .screenshots:
            guard !on, let screenshotSource else { return }
            Task { await screenshotSource.turnOff() }
        case .photos:
            guard let photosSource else { return }
            Task { await photosSource.setTile(on: on) }
        case .folders:
            break
        case .claudeCode, .codex:
            guard !on else { return }
            Task { await setAgentSessions(source.wireSlug, action: "off") }
        }
    }

    /// Whether `pause ▾` or `resume` shows: the 2.0.64 menu's own rule, unchanged.
    var deckPauseControls: (pause: Bool, resume: Bool) {
        let activity = activitySource
        let activityPausable = activity.map { $0.enabled && !$0.paused && !$0.failed } ?? false
            && !config.activityContinuesThroughPause
        let activityResumable = (activity?.enabled ?? false) && pauseManager.isPaused
            && !config.activityContinuesThroughPause
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
        let controls = menuPauseControls(
            mediaRecording: isRecording,
            mediaPaused: isPaused,
            mediaUserPaused: capture.isUserPaused,
            pauseManagerPaused: pauseManager.isPaused,
            browserCapturePermitted: browserPauseEnabled
        )
        let pause = activityPausable || controls.pause
        let resume = activityResumable || controls.resume
#else
        let pause = activityPausable || (isRecording && !isPaused)
        let resume = activityResumable || capture.isUserPaused || ownerPauseHeldIdle
#endif
        let shots = screenshotSource?.snapshot
        let photos = photosSource?.snapshot
        let folders = folderSource?.snapshot
        let agentsEnabled = agentSessions.claudeCode.enabled || agentSessions.codex.enabled
        return withScreenshotsPause(
            (pause, resume),
            screenshotsRunning: shots?.state == .on || photos?.runningForMacPause == true || folders?.hasRunning == true || (agentsEnabled && !pauseManager.isPaused),
            screenshotsPaused: shots?.state == .paused || photos?.pausedForMac == true || folders?.hasPausedForMac == true || (agentsEnabled && pauseManager.isPaused),
            computerPaused: pauseManager.isPaused
        )
    }
}

/// The computer's pause covers every running source (desktop-shell § 2.9), so a running
/// screenshots source offers `pause`, and a paused one offers `resume`, even when nothing
/// else is recording.
func withScreenshotsPause(
    _ controls: (pause: Bool, resume: Bool),
    screenshotsRunning: Bool,
    screenshotsPaused: Bool,
    computerPaused: Bool
) -> (pause: Bool, resume: Bool) {
    let pause = controls.pause || (screenshotsRunning && !computerPaused)
    let resume = controls.resume || (screenshotsPaused && computerPaused)
    return (pause, !pause && resume)
}
