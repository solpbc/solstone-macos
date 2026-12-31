// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CoreGraphics
import Foundation
import os
import SolstoneCore
import UpdateKit

// The window, the menu bar panel and the native menu all draw the same five sources from
// these derivations. Nothing here reads app state: callers pass plain facts in, so every
// rule below can be tested without the app running.

/// The sources this Mac has, in tile order.
enum DeckSource: String, CaseIterable, Hashable, Sendable {
    case audio, screen, terminal, browsers, obsidian, screenshots, photos, folders, claudeCode, codex

    /// Canonical wire/catalog slug (underscore-safe, distinct from AXID-safe `rawValue`).
    var wireSlug: String {
        switch self {
        case .claudeCode: return "claude_code"
        default: return rawValue
        }
    }

    /// Initializes from either `rawValue` (`claudeCode`) or `wireSlug` (`claude_code`).
    init?(slug: String) {
        if let direct = DeckSource(rawValue: slug) {
            self = direct
        } else if slug == "claude_code" {
            self = .claudeCode
        } else {
            return nil
        }
    }

    var label: String {
        switch self {
        case .audio: return MacStrings.macos_desktopshellmodel_audio()
        case .screen: return MacStrings.macos_setupscreenframe_screen()
        case .terminal: return MacStrings.macos_ui_terminal()
        case .browsers: return MacStrings.macos_ui_browsers()
        case .obsidian: return MacStrings.macos_ui_obsidian()
        case .screenshots: return ScreenshotCopy.label
        case .photos: return MacPhotosCopy.label
        case .folders: return FolderSourceCopy.label
        case .claudeCode: return AgentSessionsCopy.claudeCodeName
        case .codex: return AgentSessionsCopy.codexName
        }
    }

    var systemImage: String {
        switch self {
        case .audio: return "waveform"
        case .screen: return "display"
        case .terminal: return "apple.terminal"
        case .browsers: return "globe"
        case .obsidian: return "diamond"
        case .screenshots: return "photo"
        case .photos: return "photo.on.rectangle.angled"
        case .folders: return "folder"
        case .claudeCode, .codex: return "chevron.left.forwardslash.chevron.right"
        }
    }

    /// The legacy settings tab whose body a page now shows, for `markSettingsTabVisited`.
    var visitedTabName: String {
        switch self {
        case .audio: return "microphones"
        case .screen: return "privacy"
        case .terminal, .browsers, .obsidian, .screenshots, .photos, .folders, .claudeCode, .codex:
            return "sources"
        }
    }

    /// The sources a build can show. Browser intake exists only when it is compiled in.
    static var available: [DeckSource] {
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
        return allCases
#else
        return allCases.filter { $0 != .browsers }
#endif
    }

    /// High-touch interactive sources that stay visible on Home even when off or ready to set up.
    /// Steady background feeders live inside `+ add more` until turned on or needing attention.
    var isHighTouch: Bool {
        self == .audio || self == .screen
    }
}

/// The seven state words, shared with every other solstone app.
enum DeckStateWord: String, Equatable, Sendable, CaseIterable {
    case off, on, paused, settingUp, readyToSetUp, checking, needsAttention

    var word: String {
        switch self {
        case .off: return MacStrings.macos_desktop_shared_app_microphonemodeoff()
        case .on: return MacStrings.macos_desktop_shared_app_settingsdiagnosticson()
        case .paused: return MacStrings.macos_ui_paused()
        case .settingUp: return MacStrings.macos_desktopshellmodel_settingup()
        case .readyToSetUp: return MacStrings.macos_desktopshellmodel_readytosetup()
        case .checking: return MacStrings.macos_screenshot_checking()
        case .needsAttention: return MacStrings.macos_desktop_shared_copy_settingstabattentiona11y()
        }
    }

    var axToken: String {
        switch self {
        case .off: return "off"
        case .on: return "on"
        case .paused: return "paused"
        case .settingUp: return "setting_up"
        case .readyToSetUp: return "ready_to_set_up"
        case .checking: return "checking"
        case .needsAttention: return "needs_attention"
        }
    }
}

/// The one thing a source's reason row can do.
enum DeckSourceAction: Equatable, Sendable {
    case openMicrophoneSettings
    case askMicrophone
    case openSystemAudioSettings
    case askSystemAudio
    case openScreenRecordingSettings
    case askScreenRecording
    case openAccessibilitySettings
    case retryActivity
    case restartApp
    case tryAgain
    case chooseVault
    case openSafariSettings
    case retryBrowsers
    case moveOldTerminal
    case retryTerminal
    case allowScreenshotFolder
    case openScreenshotSettings
    case retryScreenshotCount
    case chooseScreenshotFolder
    case resumeIntake
    case turnOnPhotos
    case scanPhotosLibrary
    case choosePhotosInJournal
    case openPhotosInJournal
    case openPhotosSettings
    case checkPhotosNow
    case checkPhotosUpdates
    case resumePhotos
}

struct DeckTile: Equatable, Sendable {
    var source: DeckSource
    var state: DeckStateWord
    /// Drawn under the state word. Nil when the state word says it all.
    var subline: String?
    /// The page's reason row: plain words, and one action where an action can help.
    var reason: String?
    var action: DeckSourceAction?
    /// Nil when the source has no switch here.
    var switchOn: Bool?
    /// The page remains reachable even when activation is unavailable.
    var switchDisabled: Bool = false

    /// What VoiceOver reads after the name: the state word, then a reason the word doesn't carry.
    var accessibilityValue: String {
        if switchDisabled, let reason { return "\(state.word). \(reason)" }
        if state == .needsAttention, let subline { return "\(state.word). \(subline)" }
        if state == .paused, let subline { return "\(state.word). \(subline)" }
        return state.word
    }
}

enum DeckCopy {
    static let audioWithComputerSound = MacStrings.macos_desktopshellmodel_withcomputersound()
    static let screenWithActivity = MacStrings.macos_desktopshellmodel_withactivity()
    static let activityStillOn = MacStrings.macos_desktopshellmodel_activityisstillon()
    static let microphoneDenied = MacStrings.macos_desktopshellmodel_microphoneaccessisoffforthesolstoneapp()
    static let microphoneRestricted = MacStrings.macos_copy_settingspermissionsmicrestricted()
    static let microphoneNeeded = MacStrings.macos_desktopshellmodel_thesolstoneappneedsmicrophoneaccess()
    static let systemAudioDenied = MacStrings.macos_desktopshellmodel_computersoundisoffforthesolstoneapp()
    static let systemAudioNeeded = MacStrings.macos_desktopshellmodel_thesolstoneappneedscomputersoundaccess()
    static let screenDenied = MacStrings.macos_desktopshellmodel_screenrecordingisoffforthesolstoneapp()
    static let screenNeeded = MacStrings.macos_desktopshellmodel_thesolstoneappneedsscreenrecordingaccess()
    static let screenStopped = MacStrings.macos_desktopshellmodel_ascreenisntcomingthrough()
    static let screenCouldNotStart = MacStrings.macos_desktopshellmodel_ascreencouldntstart()
    static let tmuxMissing = MacStrings.macos_desktopshellmodel_tmuxisntinstalled()
    static let chooseVault = MacStrings.macos_desktopshellmodel_chooseavaulttostart()
    static let protectedVideo = MacStrings.macos_copy_settingsobservationprotectedvideo()
    static let onThisDevice = MacStrings.macos_desktopstatuspane_onthisdevice()
    static let notReachingJournal = MacStrings.macos_desktopshellmodel_notreachingyourjournalrightnow()

    static let audioTakesIn = MacStrings.macos_desktopshellmodel_whilethisisonthesolstoneapptakesinsoundfromyo()
    static let screenTakesIn = MacStrings.macos_desktopshellmodel_whilethisisonthesolstoneapptakesinwhatsonyour()
    static let terminalTakesIn = MacStrings.macos_desktopshellmodel_thesolstoneapptakesinyourtmuxsessionsandallof()
    static let browsersSetUp = MacStrings.macos_desktopshellmodel_addthesolstoneextensiontoabrowseronthismac()
    static let browsersNeedJournal = MacStrings.macos_desktopshellmodel_browserpagesstartonceyoupairthismacwithajourn()
    static let browsersTakesIn = MacStrings.macos_desktopshellmodel_onthesitesyouallowthesolstoneextensiontakesin()
}

// MARK: - inputs

enum DeckMicrophoneAccess: Equatable, Sendable {
    case granted, notAsked, denied, restricted, unknown
}

enum DeckSystemAudioAccess: Equatable, Sendable {
    case granted, notAsked, denied, unknown
}

enum DeckScreenAccess: Equatable, Sendable {
    case granted, notAsked, denied, needsRestart, unknown
}

/// Where the media session stands for one media source, from `permissionSourceLiveState`.
enum DeckMediaLive: Equatable, Sendable {
    case on, ownerPaused, protectedVideo, notRunning
}

enum DeckTerminalState: Equatable, Sendable {
    case unknown, off, paused, tmuxNotFound, oldAppInstalled, running, restarting, failed
}

enum DeckObsidianState: Equatable, Sendable {
    case unknown, off, on, paused, needsConfirmation, waitingForJournalUpdate, needsAttention
}

enum DeckBrowserState: Equatable, Sendable {
    /// Intake is on and able to run: taking pages in from any browser that sends them.
    case running(connected: [String])
    case starting
    case checking
    case paused
    case notPaired
    case fault(String, action: DeckSourceAction? = nil)
}

struct DeckInputs: Equatable, Sendable {
    var paired = true
    var markConfirmed = true
    var canChooseJournalRange: Bool { paired && markConfirmed }
    var ownerPaused = false

    var microphoneOn = true
    var microphoneAccess: DeckMicrophoneAccess = .granted
    /// Defaults to true so direct snapshot/unit tests exercising revoked `.denied`/`.restricted`
    /// states remain unchanged; live `AppState.deckInputs` populates this from persistent history.
    var microphoneEverGranted = true
    var microphoneLive: DeckMediaLive = .on

    var systemAudioOn = true
    var systemAudioAccess: DeckSystemAudioAccess = .granted
    var systemAudioEverGranted = true
    var systemAudioLive: DeckMediaLive = .on

    var screenOn = true
    var screenAccess: DeckScreenAccess = .granted
    /// Defaults to true for test compatibility; live `AppState.deckInputs` populates from history.
    var screenEverGranted = true
    var screenLive: DeckMediaLive = .on
    var screenFailure: ScreenFailureKind?
    var activityEnabled = true
    /// Activity is going into the journal right now.
    var activityGoingIn = true
    var activityFailed = false
    var activityFailedLine = MacStrings.macos_desktopshellmodel_activitycouldntbesavedcheckfreespaceonthismac()
    var privateWindowsNeedAttention = false
    var privateWindowsLine = ""

    /// Source-scoped media capture errors (preferred by live `AppState.deckInputs`).
    var audioCaptureError: String?
    var screenCaptureError: String?
    /// Legacy/shared media capture error fallback for callers that do not scope by source.
    var captureError: String?

    var terminalOn = false
    var terminalState: DeckTerminalState = .off
    var terminalProblem: String?

    var browsersOn = true
    var browserState: DeckBrowserState = .running(connected: [])
    /// Whether a browser has connected since launch, or ever sent a page. Intake listens from the
    /// start, so the switch alone can't say a browser is set up.
    var browserEverSetUp = true

    var obsidianState: DeckObsidianState = .off
    var obsidianVaultName: String?
    var obsidianAttentionLine: String?

    var screenshot = ScreenshotSnapshot.notSetUp
    var photos = MacPhotosSnapshot.notSetUp
    var folders = FoldersSnapshot.empty
    var agentSyncPaused = false
    var agentSessions = AgentSessionsStatus.empty
    var agentSessionsBusySlugs: Set<String> = []
}

extension DeckInputs {
    static let maxDeclaredSources = 64

    func declarations(vaultConfirmed: Bool, browserConfigured: Bool, permissionsChecked: Bool) -> [SourceDeclaration] {
        // Emit all non-folder sources first so folders never displace other sources.
        let nonFolder: [SourceDeclaration] = DeckSource.allCases.compactMap { source in
            switch source {
            case .obsidian: guard vaultConfirmed else { return nil }
            case .screenshots: guard screenshot.configuredForDeclaration else { return nil }
            case .photos: guard photos.configuredForDeclaration else { return nil }
            case .folders: return nil
            case .audio: guard microphoneOn && permissionsChecked else { return nil }
            case .screen: guard screenOn && permissionsChecked else { return nil }
            case .browsers: guard browsersOn && browserConfigured else { return nil }
            case .terminal: guard terminalOn else { return nil }
            case .claudeCode: guard agentSessions.claudeCode.enabled else { return nil }
            case .codex: guard agentSessions.codex.enabled else { return nil }
            }
            let state: String
            switch deriveDeckTile(source, self).state {
            case .on: state = "on"
            case .paused: state = "paused"
            case .needsAttention: state = "needs_attention"
            default: return nil
            }
            var row = SourceDeclaration(source: source.wireSlug, state: state)
            if source == .obsidian, let name = obsidianVaultName,
               name.utf8.count <= 256, name.rangeOfCharacter(from: .controlCharacters) == nil,
               !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                row.detail = name
            }
            return row
        }
        let remainingSlots = max(0, Self.maxDeclaredSources - nonFolder.count)
        guard remainingSlots > 0 else { return Array(nonFolder.prefix(Self.maxDeclaredSources)) }
        let folderRows = folders.folderDeclarations(ownerPaused: ownerPaused).prefix(remainingSlots)
        return nonFolder + folderRows
    }
}

// MARK: - tiles

func visibleDeckSources(_ i: DeckInputs, base: [DeckSource] = DeckSource.available) -> [DeckSource] {
    base.filter { source in
        switch source {
        case .terminal:
            return i.agentSessions.terminalAvailable
                || i.terminalOn
                || (i.terminalState != .off && i.terminalState != .unknown)
                || i.terminalProblem != nil
        case .claudeCode:
            return i.agentSessions.claudeCode.isVisible
        case .codex:
            return i.agentSessions.codex.isVisible
        default:
            return true
        }
    }
}

func deriveDeckTile(_ source: DeckSource, _ i: DeckInputs) -> DeckTile {
    switch source {
    case .audio: return deriveAudioTile(i)
    case .screen: return deriveScreenTile(i)
    case .terminal: return deriveTerminalTile(i)
    case .browsers: return deriveBrowsersTile(i)
    case .obsidian: return deriveObsidianTile(i)
    case .screenshots: return deriveScreenshotTile(i)
    case .photos: return derivePhotosTile(i)
    case .folders: return deriveFoldersTile(i)
    case .claudeCode: return deriveAgentSessionTile(.claudeCode, i)
    case .codex: return deriveAgentSessionTile(.codex, i)
    }
}

private func deriveAgentSessionTile(_ source: DeckSource, _ i: DeckInputs) -> DeckTile {
    let status = i.agentSessions.status(for: source)
    let busy = status.busy || i.agentSessionsBusySlugs.contains(source.wireSlug)
    let state: DeckStateWord
    if status.error {
        state = .needsAttention
    } else if status.enabled && (i.ownerPaused || i.agentSyncPaused) {
        state = .paused
    } else if status.enabled {
        state = .on
    } else if busy || status.pending > 0 {
        state = .settingUp
    } else if status.detected {
        state = .readyToSetUp
    } else {
        state = .off
    }
    let subline: String? = {
        switch state {
        case .needsAttention:
            return AgentSessionsCopy.troubleSub
        case .paused:
            return i.agentSyncPaused ? MacStrings.macos_agents_syncpausedsubline() : nil
        case .settingUp:
            if busy { return AgentSessionsCopy.importingTile }
            return status.pending > 0 ? AgentSessionsCopy.waiting(status.pending) : nil
        case .on:
            if busy { return AgentSessionsCopy.checkingTile }
            return status.pending > 0 ? AgentSessionsCopy.waiting(status.pending) : nil
        default:
            return nil
        }
    }()
    return DeckTile(
        source: source,
        state: state,
        subline: subline,
        reason: status.error ? AgentSessionsCopy.trouble(for: source) : nil,
        action: nil,
        switchOn: status.enabled ? true : nil,
        switchDisabled: busy
    )
}

private func derivePhotosTile(_ i: DeckInputs) -> DeckTile {
    let photos = i.photos
    let blocked = !i.canChooseJournalRange && photos.switchOn != true
    let needsJournal = blocked && (photos.action == .turnOnPhotos || photos.action == .scanPhotosLibrary || photos.action == nil)
    return DeckTile(
        source: .photos,
        state: photos.state,
        subline: photos.subline,
        reason: needsJournal ? MacPhotosCopy.unpairedReason : photos.reason,
        action: photos.action,
        switchOn: photos.switchOn,
        switchDisabled: blocked
    )
}

private func deriveFoldersTile(_ i: DeckInputs) -> DeckTile {
    let folders = i.folders
    return DeckTile(
        source: .folders,
        state: folders.state,
        subline: !i.canChooseJournalRange && folders.folders.isEmpty ? MacStrings.macos_local_connect() : folders.subline,
        reason: !i.canChooseJournalRange && folders.folders.isEmpty ? MacStrings.macos_local_range() : nil,
        action: nil,
        switchOn: nil
    )
}

private func deriveScreenshotTile(_ i: DeckInputs) -> DeckTile {
    let shot = i.screenshot
    let blocked = !i.canChooseJournalRange && shot.switchOn != true
    return DeckTile(
        source: .screenshots, state: shot.state, subline: blocked ? MacStrings.macos_local_connect() : shot.subline,
        reason: blocked ? MacStrings.macos_local_range() : shot.reason, action: shot.action,
        switchOn: shot.switchOn, switchDisabled: blocked
    )
}

func deriveDeck(_ i: DeckInputs, sources: [DeckSource] = DeckSource.available) -> [DeckTile] {
    sources.map { deriveDeckTile($0, i) }
}

private func offTile(_ source: DeckSource, _ i: DeckInputs, subline: String? = nil) -> DeckTile {
    DeckTile(
        source: source,
        state: .off,
        subline: subline ?? AddMoreCopy.localDescription(for: source),
        reason: nil,
        action: nil,
        switchOn: false
    )
}

private func deriveAudioTile(_ i: DeckInputs) -> DeckTile {
    guard i.microphoneOn else { return offTile(.audio, i) }
    switch i.microphoneAccess {
    case .denied:
        let state: DeckStateWord = i.microphoneEverGranted ? .needsAttention : .readyToSetUp
        return DeckTile(
            source: .audio,
            state: state,
            subline: i.microphoneEverGranted ? DeckCopy.microphoneDenied : nil,
            reason: DeckCopy.microphoneDenied,
            action: .openMicrophoneSettings,
            switchOn: true
        )
    case .restricted:
        let state: DeckStateWord = i.microphoneEverGranted ? .needsAttention : .readyToSetUp
        return DeckTile(
            source: .audio,
            state: state,
            subline: i.microphoneEverGranted ? DeckCopy.microphoneRestricted : nil,
            reason: DeckCopy.microphoneRestricted,
            action: nil,
            switchOn: true
        )
    case .notAsked:
        return DeckTile(source: .audio, state: .readyToSetUp, subline: nil, reason: DeckCopy.microphoneNeeded, action: .askMicrophone, switchOn: true)
    case .unknown:
        return DeckTile(source: .audio, state: .checking, subline: nil, reason: nil, action: nil, switchOn: true)
    case .granted:
        break
    }
    if i.systemAudioOn {
        switch i.systemAudioAccess {
        case .denied, .unknown:
            // Fail closed when TCC preflight is unavailable (.unknown) so the audio tile
            // offers System Settings repair rather than hanging in `.checking`.
            let state: DeckStateWord = i.systemAudioEverGranted ? .needsAttention : .readyToSetUp
            return DeckTile(
                source: .audio,
                state: state,
                subline: i.systemAudioEverGranted ? DeckCopy.systemAudioDenied : nil,
                reason: DeckCopy.systemAudioDenied,
                action: .openSystemAudioSettings,
                switchOn: true
            )
        case .notAsked:
            return DeckTile(
                source: .audio,
                state: .readyToSetUp,
                subline: nil,
                reason: DeckCopy.systemAudioNeeded,
                action: .askSystemAudio,
                switchOn: true
            )
        case .granted:
            break
        }
    }
    if let error = i.audioCaptureError ?? i.captureError {
        return DeckTile(source: .audio, state: .needsAttention, subline: error, reason: error, action: .tryAgain, switchOn: true)
    }
    let ownLine: String? = i.systemAudioOn ? DeckCopy.audioWithComputerSound : nil
    let combinedLive: DeckMediaLive = {
        guard i.systemAudioOn else { return i.microphoneLive }
        if i.microphoneLive == .protectedVideo || i.systemAudioLive == .protectedVideo {
            return .protectedVideo
        }
        if i.microphoneLive == .ownerPaused || i.systemAudioLive == .ownerPaused {
            return .ownerPaused
        }
        if i.microphoneLive == .on || i.systemAudioLive == .on {
            return .on
        }
        return .notRunning
    }()
    switch combinedLive {
    case .protectedVideo:
        return DeckTile(source: .audio, state: .paused, subline: DeckCopy.protectedVideo, reason: DeckCopy.protectedVideo, action: nil, switchOn: true)
    case .ownerPaused:
        // The window's header says how long is left and holds resume, so the tile keeps its own line.
        return DeckTile(source: .audio, state: .paused, subline: ownLine, reason: nil, action: nil, switchOn: true)
    case .on:
        return DeckTile(source: .audio, state: .on, subline: ownLine, reason: nil, action: nil, switchOn: true)
    case .notRunning:
        if i.ownerPaused {
            return DeckTile(source: .audio, state: .paused, subline: ownLine, reason: nil, action: nil, switchOn: true)
        }
        return DeckTile(source: .audio, state: .settingUp, subline: nil, reason: nil, action: nil, switchOn: true)
    }
}

private func deriveScreenTile(_ i: DeckInputs) -> DeckTile {
    let activityLine: String? = i.activityGoingIn && i.activityEnabled ? DeckCopy.activityStillOn : nil
    let ownLine: String? = i.activityEnabled ? DeckCopy.screenWithActivity : nil
    guard i.screenOn else {
        // Off never hides a fault in activity intake still running under the tile.
        if i.activityEnabled, i.activityFailed {
            return DeckTile(source: .screen, state: .needsAttention, subline: i.activityFailedLine, reason: i.activityFailedLine, action: .retryActivity, switchOn: false)
        }
        if i.activityEnabled, i.privateWindowsNeedAttention {
            return DeckTile(source: .screen, state: .needsAttention, subline: i.privateWindowsLine, reason: i.privateWindowsLine, action: .openAccessibilitySettings, switchOn: false)
        }
        return offTile(.screen, i, subline: activityLine)
    }
    switch i.screenAccess {
    case .denied:
        let state: DeckStateWord = i.screenEverGranted ? .needsAttention : .readyToSetUp
        return DeckTile(
            source: .screen,
            state: state,
            subline: i.screenEverGranted ? DeckCopy.screenDenied : nil,
            reason: DeckCopy.screenDenied,
            action: .openScreenRecordingSettings,
            switchOn: true
        )
    case .needsRestart:
        let line = MacStrings.macos_copy_sourcesrestartready()
        return DeckTile(source: .screen, state: .settingUp, subline: line, reason: line, action: .restartApp, switchOn: true)
    case .notAsked:
        return DeckTile(source: .screen, state: .readyToSetUp, subline: nil, reason: DeckCopy.screenNeeded, action: .askScreenRecording, switchOn: true)
    case .unknown:
        return DeckTile(source: .screen, state: .checking, subline: nil, reason: nil, action: nil, switchOn: true)
    case .granted:
        break
    }
    if let error = i.screenCaptureError ?? i.captureError {
        return DeckTile(source: .screen, state: .needsAttention, subline: error, reason: error, action: .tryAgain, switchOn: true)
    }
    if let failure = i.screenFailure {
        let line = failure == .couldNotStart ? DeckCopy.screenCouldNotStart : DeckCopy.screenStopped
        return DeckTile(source: .screen, state: .needsAttention, subline: line, reason: line, action: .tryAgain, switchOn: true)
    }
    if i.activityFailed {
        return DeckTile(source: .screen, state: .needsAttention, subline: i.activityFailedLine, reason: i.activityFailedLine, action: .retryActivity, switchOn: true)
    }
    if i.privateWindowsNeedAttention {
        return DeckTile(source: .screen, state: .needsAttention, subline: i.privateWindowsLine, reason: i.privateWindowsLine, action: .openAccessibilitySettings, switchOn: true)
    }
    switch i.screenLive {
    case .protectedVideo:
        return DeckTile(source: .screen, state: .paused, subline: activityLine ?? DeckCopy.protectedVideo, reason: DeckCopy.protectedVideo, action: nil, switchOn: true)
    case .ownerPaused:
        return DeckTile(source: .screen, state: .paused, subline: activityLine ?? ownLine, reason: nil, action: nil, switchOn: true)
    case .on:
        return DeckTile(source: .screen, state: .on, subline: ownLine, reason: nil, action: nil, switchOn: true)
    case .notRunning:
        if i.ownerPaused {
            return DeckTile(source: .screen, state: .paused, subline: activityLine ?? ownLine, reason: nil, action: nil, switchOn: true)
        }
        return DeckTile(source: .screen, state: .settingUp, subline: nil, reason: nil, action: nil, switchOn: true)
    }
}

private func deriveTerminalTile(_ i: DeckInputs) -> DeckTile {
    guard i.terminalOn else { return offTile(.terminal, i) }
    if let problem = i.terminalProblem {
        return DeckTile(source: .terminal, state: .needsAttention, subline: problem, reason: problem, action: .retryTerminal, switchOn: true)
    }
    switch i.terminalState {
    case .failed:
        let line = UICopy.Terminal.failed
        return DeckTile(source: .terminal, state: .needsAttention, subline: line, reason: line, action: .retryTerminal, switchOn: true)
    case .tmuxNotFound:
        return DeckTile(source: .terminal, state: .needsAttention, subline: DeckCopy.tmuxMissing, reason: DeckCopy.tmuxMissing, action: .retryTerminal, switchOn: true)
    case .oldAppInstalled:
        let line = MacStrings.macos_ui_solstonefortmuxis()
        return DeckTile(source: .terminal, state: .needsAttention, subline: line, reason: line, action: .moveOldTerminal, switchOn: true)
    case .paused:
        return DeckTile(source: .terminal, state: .paused, subline: nil, reason: nil, action: nil, switchOn: true)
    case .running:
        return DeckTile(source: .terminal, state: .on, subline: nil, reason: nil, action: nil, switchOn: true)
    case .restarting:
        return DeckTile(source: .terminal, state: .settingUp, subline: nil, reason: nil, action: nil, switchOn: true)
    case .unknown, .off:
        return DeckTile(source: .terminal, state: .checking, subline: nil, reason: nil, action: nil, switchOn: true)
    }
}

private func deriveBrowsersTile(_ i: DeckInputs) -> DeckTile {
    guard i.browsersOn else { return offTile(.browsers, i) }
    if !i.browserEverSetUp {
        // Waiting to be set up holds through a pause and while the app starts.
        switch i.browserState {
        case .running(let connected) where !connected.isEmpty: break
        case .fault, .notPaired: break
        case .running, .paused, .checking, .starting:
            return DeckTile(source: .browsers, state: .readyToSetUp, subline: nil, reason: nil, action: nil, switchOn: true)
        }
    }
    switch i.browserState {
    case .fault(let line, let action):
        return DeckTile(source: .browsers, state: .needsAttention, subline: line, reason: line, action: action, switchOn: true)
    case .paused:
        return DeckTile(source: .browsers, state: .paused, subline: nil, reason: nil, action: nil, switchOn: true)
    case .notPaired:
        return DeckTile(source: .browsers, state: .readyToSetUp, subline: nil, reason: DeckCopy.browsersNeedJournal, action: nil, switchOn: true)
    case .starting:
        return DeckTile(source: .browsers, state: .settingUp, subline: nil, reason: nil, action: nil, switchOn: true)
    case .running(let connected):
        let formatter = ListFormatter()
        if MacStrings.language != "en-US" { formatter.locale = Locale(identifier: MacStrings.language) }
        let line = connected.isEmpty ? nil : formatter.string(from: connected)
        return DeckTile(source: .browsers, state: .on, subline: line, reason: nil, action: nil, switchOn: true)
    case .checking:
        return DeckTile(source: .browsers, state: .checking, subline: nil, reason: nil, action: nil, switchOn: true)
    }
}

/// A pause reaches only a browser source that is running. One waiting to be set up, or one with a
/// fault, keeps its word through the pause.
func deckBrowserStatePausing(_ state: DeckBrowserState, ownerPaused: Bool) -> DeckBrowserState {
    guard ownerPaused else { return state }
    switch state {
    case .running, .starting, .checking: return .paused
    case .paused, .notPaired, .fault: return state
    }
}

private func deriveObsidianTile(_ i: DeckInputs) -> DeckTile {
    switch i.obsidianState {
    case .unknown:
        if i.obsidianVaultName != nil {
            return DeckTile(
                source: .obsidian,
                state: .checking,
                subline: nil,
                reason: nil,
                action: nil,
                switchOn: nil
            )
        }
        return DeckTile(
            source: .obsidian,
            state: .off,
            subline: AddMoreCopy.localDescription(for: .obsidian),
            reason: DeckCopy.chooseVault,
            action: .chooseVault,
            switchOn: false
        )
    case .off:
        return DeckTile(
            source: .obsidian,
            state: .off,
            subline: AddMoreCopy.localDescription(for: .obsidian),
            reason: DeckCopy.chooseVault,
            action: .chooseVault,
            switchOn: false
        )
    case .needsAttention:
        let line = i.obsidianAttentionLine ?? MacStrings.macos_ui_somenotescouldnt()
        return DeckTile(source: .obsidian, state: .needsAttention, subline: line, reason: line, action: nil, switchOn: true)
    case .needsConfirmation:
        return DeckTile(source: .obsidian, state: .settingUp, subline: i.obsidianVaultName, reason: nil, action: nil, switchOn: true)
    case .paused:
        let line = MacStrings.macos_ui_obsidianispausedyour()
        return DeckTile(source: .obsidian, state: .paused, subline: i.obsidianVaultName, reason: line, action: nil, switchOn: true)
    case .waitingForJournalUpdate:
        let line = MacStrings.macos_ui_waitingforajournal()
        return DeckTile(source: .obsidian, state: .settingUp, subline: line, reason: line, action: nil, switchOn: true)
    case .on:
        return DeckTile(source: .obsidian, state: .on, subline: i.obsidianVaultName, reason: nil, action: nil, switchOn: true)
    }
}

/// Whether any tile (including import) says `needs attention`, for the menu bar icon: the one
/// place a fault rolls up. `ready to review` is non-fault and never rolls up here.
func deckHasFault(_ tiles: [DeckTile], importHasFault: Bool = false) -> Bool {
    importHasFault || tiles.contains { $0.state == .needsAttention }
}

// MARK: - active-only home deck & quiet fold

enum QuietFoldState: String, CaseIterable, Equatable, Sendable {
    case collapsed
    case expanded

    var axToken: String { rawValue }
}

struct HomeDeckLayout: Equatable, Sendable {
    /// Tiles rendered directly in the Home grid (high-touch sources, promoted faults,
    /// plus active background feeders when the active deck is small).
    var visibleTiles: [DeckTile]
    /// Healthy active steady background feeders tucked into the collapsible `running quietly` fold.
    var quietTiles: [DeckTile]
}

/// Partitions local Mac tiles for the Home deck:
/// - High-touch sources (`audio`, `screen`) always stay on Home, even when `off` or `ready to set up`.
/// - Steady background feeders (`terminal`, `browsers`, `obsidian`, `screenshots`, `photos`, `folders`)
///   stay in `+ add more` while `off` or `ready to set up` (including unpaired `screenshots`).
/// - When active sources on this Mac are small (`<= 4` active and `<= 2` healthy background feeders),
///   all active sources render directly on the grid without folding.
/// - Once healthy background feeders exceed 2 or total active sources reach 5+, healthy steady
///   background feeders tuck into `quietTiles`, while any background feeder in `needsAttention`
///   or `settingUp` (mid-setup, contract § 4) auto-promotes onto `visibleTiles`.
func deriveHomeDeckLayout(tiles: [DeckTile]) -> HomeDeckLayout {
    func isActive(_ tile: DeckTile) -> Bool {
        tile.state != .off && tile.state != .readyToSetUp
    }
    func isPromoted(_ tile: DeckTile) -> Bool {
        tile.state == .needsAttention || tile.state == .settingUp
    }

    func staysVisible(_ tile: DeckTile) -> Bool {
        tile.source.isHighTouch
    }

    let homeEligible = tiles.filter { staysVisible($0) || isActive($0) }
    let activeCount = tiles.filter(isActive).count
    let healthyBackground = homeEligible.filter { !staysVisible($0) && !isPromoted($0) }

    if healthyBackground.count > 2 || (activeCount >= 5 && !healthyBackground.isEmpty) {
        let visible = homeEligible.filter { staysVisible($0) || isPromoted($0) }
        return HomeDeckLayout(visibleTiles: visible, quietTiles: healthyBackground)
    }

    return HomeDeckLayout(visibleTiles: homeEligible, quietTiles: [])
}

/// Eligibility for the gentle `"found on this mac: Obsidian"` local discovery card on Home.
func shouldShowObsidianLocalDiscovery(
    obsidianState: DeckObsidianState,
    hasConfiguredVault: Bool,
    foundVaultsCount: Int,
    dismissed: Bool,
    otherObsidianCount: Int,
    peerCheckSettled: Bool
) -> Bool {
    guard obsidianState == .off || obsidianState == .unknown else { return false }
    guard !hasConfiguredVault else { return false }
    guard foundVaultsCount > 0 else { return false }
    guard !dismissed else { return false }
    guard otherObsidianCount == 0 else { return false }
    return peerCheckSettled
}

// MARK: - deduplicated staged reviews

struct MergedStagedReviews: Equatable, Sendable {
    var localRows: [ImportRow]
    var journalOnly: [JournalDiscoveryCatalog.StagedReview]

    var totalCount: Int { localRows.count + journalOnly.count }
}

/// Deduplicates journal catalog `staged_reviews` against local Mac `ImportRow`s by `importID`.
/// Mac-origin rows keep their local actions (`remove`, `send again to review`); reviews staged on
/// another device or browser drop appear in `journalOnly`.
func mergeStagedReviews(
    localRows: [ImportRow],
    catalogReviews: [JournalDiscoveryCatalog.StagedReview]
) -> MergedStagedReviews {
    let localIDs = Set(localRows.compactMap(\.importID))
    var seenJournalIDs = Set<String>()
    let journalOnly = catalogReviews.filter { review in
        guard !localIDs.contains(review.id) else { return false }
        return seenJournalIDs.insert(review.id).inserted
    }
    return MergedStagedReviews(localRows: localRows, journalOnly: journalOnly)
}

// MARK: - deck keyboard focus

enum DeckTileFocus: Hashable, Sendable {
    case source(DeckSource)
    case tile(String)
    case importTile
    case addMore

    init(_ key: HomeCardKey) {
        switch key {
        case .source(let source): self = .source(source)
        case .tile(let id): self = .tile(id)
        }
    }
}

enum DeckFocusDirection: Equatable, Sendable {
    case left, right, up, down
}

func moveDeckTileFocus(
    from current: DeckTileFocus?,
    direction: DeckFocusDirection,
    order: [DeckTileFocus],
    columns: Int
) -> DeckTileFocus? {
    guard !order.isEmpty else { return nil }
    guard let current, let index = order.firstIndex(of: current) else { return order.first }
    let next: Int
    switch direction {
    case .left: next = index - 1
    case .right: next = index + 1
    case .up: next = index - columns
    case .down: next = index + columns
    }
    return order.indices.contains(next) ? order[next] : current
}

// MARK: - import tile

enum ImportTileState: String, CaseIterable, Equatable, Sendable {
    case idle
    case waiting
    case paused
    case sending
    case readyToReview
    case needsAttention

    var axToken: String {
        switch self {
        case .idle: return "idle"
        case .waiting: return "waiting"
        case .paused: return "paused"
        case .sending: return "sending"
        case .readyToReview: return "ready_to_review"
        case .needsAttention: return "needs_attention"
        }
    }

    var word: String? {
        switch self {
        case .idle: return nil
        case .waiting: return ImportCopy.waiting
        case .paused: return ImportCopy.paused
        case .sending: return ImportCopy.sending
        case .readyToReview: return ImportCopy.readyToReview
        case .needsAttention: return DeckStateWord.needsAttention.word
        }
    }
}

struct ImportTilePresentation: Equatable, Sendable {
    var state: ImportTileState
    /// Optional override for the visible status label (e.g. `checking file` during whole-file check).
    var statusLabel: String? = nil
    var subline: String

    var displayedWord: String? { statusLabel ?? state.word }

    var accessibilityValue: String {
        if let word = displayedWord {
            return MacStrings.macos_desktopimportpage_tilevalue(word, subline)
        }
        return subline
    }
}

/// Shared fault predicate across Import tiles, menu bar icon, Status pill, and Status pane.
/// Combines local import faults (`ImportSnapshot.hasFault`) with Takeout Photos faults.
func importSurfaceHasFault(snapshot: ImportSnapshot?, takeoutPhotosData: Data?) -> Bool {
    if snapshot?.hasFault == true { return true }
    guard let data = takeoutPhotosData, !data.isEmpty else { return false }
    let signal = TakeoutPhotosModel.tileSignal(
        for: TakeoutPhotosModel.decode(data),
        formatCount: TakeoutPhotosStrings.live.formatCount
    )
    return signal?.priority == .needsAttention
}

/// Worst-signal-wins derivation for the home `import` tile:
/// `needs attention` > `ready to review` > `sending` > `scanning` > `paused` > `waiting` > calm idle (`files`).
func deriveImportTile(
    _ snapshot: ImportSnapshot,
    journalOnlyReviews: [JournalDiscoveryCatalog.StagedReview] = [],
    discoveryUnseen: Int = 0,
    takeoutPhotosData: Data? = nil
) -> ImportTilePresentation {
    let tpSignal = takeoutPhotosData.flatMap { data -> TakeoutPhotosTileSignal? in
        guard !data.isEmpty else { return nil }
        return TakeoutPhotosModel.tileSignal(for: TakeoutPhotosModel.decode(data), formatCount: TakeoutPhotosStrings.live.formatCount)
    }
    if snapshot.storeUnreadable {
        return ImportTilePresentation(state: .needsAttention, subline: ImportCopy.tileSubline)
    }
    let faultRows = snapshot.rows.filter { row in
        switch row.kind {
        case .refused, .missingCopy: return true
        case .waiting, .sending, .paused, .goingAgain, .readyToReview, .reviewExpired: return false
        }
    }
    if !faultRows.isEmpty {
        let subline = faultRows.count == 1
            ? faultRows[0].name
            : MacStrings.macos_desktopimportpage_tileitems_plural(faultRows.count)
        return ImportTilePresentation(state: .needsAttention, subline: subline)
    }
    if snapshot.waiting == .journalTooOld {
        let queuedRows = snapshot.rows.filter { row in
            switch row.kind {
            case .waiting, .sending, .paused, .goingAgain: return true
            case .readyToReview, .reviewExpired, .refused, .missingCopy: return false
            }
        }
        if !queuedRows.isEmpty {
            let subline = queuedRows.count == 1
                ? queuedRows[0].name
                : MacStrings.macos_desktopimportpage_tileitems_plural(queuedRows.count)
            return ImportTilePresentation(state: .needsAttention, subline: subline)
        }
    }
    if let tp = tpSignal, tp.priority == .needsAttention {
        return ImportTilePresentation(
            state: .needsAttention,
            subline: TakeoutPhotosStrings.live.text(tp.sublineKey, tp.sublineArgs)
        )
    }
    let mergedReviews = mergeStagedReviews(localRows: snapshot.reviewRows, catalogReviews: journalOnlyReviews)
    if mergedReviews.totalCount > 0 {
        let subline: String
        if mergedReviews.totalCount == 1 {
            if let local = mergedReviews.localRows.first {
                subline = local.name
            } else if let remote = mergedReviews.journalOnly.first {
                let file = remote.fileName.trimmingCharacters(in: .whitespacesAndNewlines)
                subline = file.isEmpty ? remote.displayName : file
            } else {
                subline = MacStrings.macos_desktopimportpage_tileready_plural(1)
            }
        } else {
            subline = MacStrings.macos_desktopimportpage_tileready_plural(mergedReviews.totalCount)
        }
        return ImportTilePresentation(state: .readyToReview, subline: subline)
    }
    if let tp = tpSignal, tp.priority == .readyToReview {
        return ImportTilePresentation(
            state: .readyToReview,
            subline: TakeoutPhotosStrings.live.text(tp.sublineKey, tp.sublineArgs)
        )
    }
    let sendingRows = snapshot.rows.filter { $0.kind == .sending }
    if !sendingRows.isEmpty {
        if let activeResumable = sendingRows.first(where: { $0.progress != nil }),
           let progress = activeResumable.progress {
            if progress.phase == .checking {
                let subline = sendingRows.count == 1
                    ? activeResumable.name
                    : MacStrings.macos_desktopimportpage_tilefiles_plural(sendingRows.count)
                return ImportTilePresentation(state: .sending, statusLabel: ImportCopy.checkingFile, subline: subline)
            }
            let queuedBehind = snapshot.rows.filter {
                $0.kind == .waiting || $0.kind == .paused || $0.kind == .goingAgain
            }.count + max(0, sendingRows.count - 1)
            let sent = importFormatBytes(progress.bytesSent)
            let total = importFormatBytes(progress.bytesTotal)
            let subline = queuedBehind > 0
                ? ImportCopy.tileProgressMore(count: queuedBehind, sent: sent, total: total)
                : ImportCopy.tileProgress(sent: sent, total: total)
            return ImportTilePresentation(state: .sending, subline: subline)
        }
        let subline = sendingRows.count == 1
            ? sendingRows[0].name
            : MacStrings.macos_desktopimportpage_tilefiles_plural(sendingRows.count)
        return ImportTilePresentation(state: .sending, subline: subline)
    }
    if let tp = tpSignal, tp.priority == .sending {
        return ImportTilePresentation(
            state: .sending,
            subline: TakeoutPhotosStrings.live.text(tp.sublineKey, tp.sublineArgs)
        )
    }
    if let tp = tpSignal, tp.priority == .scanning {
        return ImportTilePresentation(
            state: .waiting,
            statusLabel: MacStrings.macos_desktopimportpage_takeoutphotos_tile_scanningword(),
            subline: TakeoutPhotosStrings.live.text(tp.sublineKey, tp.sublineArgs)
        )
    }
    let pausedRows = snapshot.rows.filter { $0.kind == .paused }
    if !pausedRows.isEmpty {
        if let first = pausedRows.first(where: { $0.progress != nil }),
           let progress = first.progress {
            let moreWaiting = max(0, pausedRows.count - 1)
                + snapshot.rows.filter { $0.kind == .waiting || $0.kind == .goingAgain }.count
            let sent = importFormatBytes(progress.bytesSent)
            let total = importFormatBytes(progress.bytesTotal)
            let subline = moreWaiting > 0
                ? ImportCopy.tileProgressMore(count: moreWaiting, sent: sent, total: total)
                : ImportCopy.tileProgress(sent: sent, total: total)
            return ImportTilePresentation(state: .paused, subline: subline)
        }
        return ImportTilePresentation(state: .paused, subline: pausedRows[0].name)
    }
    if let tp = tpSignal, tp.priority == .paused {
        return ImportTilePresentation(
            state: .paused,
            subline: TakeoutPhotosStrings.live.text(tp.sublineKey, tp.sublineArgs)
        )
    }
    let waitingRows = snapshot.rows.filter { $0.kind == .waiting || $0.kind == .goingAgain }
    if !waitingRows.isEmpty {
        let heldForJournal = snapshot.offline
            || snapshot.waiting == .unpaired
            || snapshot.waiting == .awaitingConfirmation
            || snapshot.waiting == .pairingRefused
        let subline = heldForJournal
            ? ImportCopy.tileWaitingForJournal
            : MacStrings.macos_desktopimportpage_tilewaiting_plural(waitingRows.count)
        return ImportTilePresentation(state: .waiting, subline: subline)
    }
    if discoveryUnseen > 0 {
        return ImportTilePresentation(
            state: .idle,
            subline: MacStrings.macos_desktopimportpage_tilediscovery_plural(discoveryUnseen)
        )
    }
    return ImportTilePresentation(state: .idle, subline: ImportCopy.tileSubline)
}

// MARK: - the journal pill

/// Every source that can appear in Status's `"what is waiting"` list, in canonical order.
enum StatusWaitingSource: String, CaseIterable, Hashable, Sendable {
    case screen
    case audio
    case terminal
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
    case browsers
#endif
    case obsidian
    case screenshots
    case folders
    case photos
    case claudeCode
    case codex
    case `import`
    case glow

    var deckSource: DeckSource? {
        switch self {
        case .screen: return .screen
        case .audio: return .audio
        case .terminal: return .terminal
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
        case .browsers: return .browsers
#endif
        case .obsidian: return .obsidian
        case .screenshots: return .screenshots
        case .folders: return .folders
        case .photos: return .photos
        case .claudeCode: return .claudeCode
        case .codex: return .codex
        case .import, .glow: return nil
        }
    }

    var label: String {
        switch self {
        case .import: return ImportCopy.title
        case .glow: return MacStrings.macos_glow_name()
        case .audio: return DeckSource.audio.label
        case .screen: return DeckSource.screen.label
        case .terminal: return DeckSource.terminal.label
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
        case .browsers: return DeckSource.browsers.label
#endif
        case .obsidian: return DeckSource.obsidian.label
        case .screenshots: return DeckSource.screenshots.label
        case .photos: return DeckSource.photos.label
        case .folders: return DeckSource.folders.label
        case .claudeCode: return DeckSource.claudeCode.label
        case .codex: return DeckSource.codex.label
        }
    }

    var systemImage: String {
        switch self {
        case .import: return "square.and.arrow.down"
        case .glow: return "sparkles"
        case .audio: return DeckSource.audio.systemImage
        case .screen: return DeckSource.screen.systemImage
        case .terminal: return DeckSource.terminal.systemImage
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
        case .browsers: return DeckSource.browsers.systemImage
#endif
        case .obsidian: return DeckSource.obsidian.systemImage
        case .screenshots: return DeckSource.screenshots.systemImage
        case .photos: return DeckSource.photos.systemImage
        case .folders: return DeckSource.folders.systemImage
        case .claudeCode: return DeckSource.claudeCode.systemImage
        case .codex: return DeckSource.codex.systemImage
        }
    }
}

/// Reasons to show the connection without claiming everything arrived.
enum JournalHeld: Equatable, Sendable {
    /// Imports here that won't go on their own: each one needs the owner, or the journal needs an update.
    case importsNeedYou
    case unfinishedRecording
}

enum JournalPill: Equatable, Sendable {
    case needsNewLink
    case notPaired
    case localWaiting(Int?)
    case cantCheckWaiting
    case confirmMark(waiting: Int)
    case syncPaused(waiting: Int)
    case pairAgain(waiting: Int)
    case offline(waiting: Int)
    case blocked(waiting: Int)
    case connecting
    /// Actively transferring items (`n > 0`) or lingering briefly after an active transfer drained (`n == 0`).
    case syncing(Int)
    /// Connected with sealed items queued between transfers (calm, non-pulsing).
    case waiting(Int)
    /// Connected, with nothing waiting to sync and 0 faults, while 1+ imports await owner review.
    case readyToReview(Int)
    case connected
    /// Connected, with nothing queued, but delivery is still unconfirmed.
    case connectedHeld(JournalHeld)

    var text: String {
        switch self {
        case .needsNewLink: return MacStrings.macos_app_yourjournalneedsanewlink()
        case .notPaired: return MacStrings.macos_desktopstatuspane_onthisdevice()
        case .localWaiting(let n): return n.map(MacStrings.macos_local_count) ?? MacStrings.macos_local_unknown()
        case .cantCheckWaiting: return MacStrings.macos_desktopstatuspane_cantcheckwaiting()
        case .confirmMark(let n): return n > 0 ? MacStrings.macos_desktopshellmodel_confirmmarkcount(n) : MacStrings.macos_desktopstatuspane_confirmthemark()
        case .syncPaused(let n): return n > 0 ? MacStrings.macos_desktopshellmodel_syncpausedcount(n) : MacStrings.macos_app_syncpaused()
        case .pairAgain(let n): return n > 0 ? MacStrings.macos_desktopshellmodel_pairagaincount(n) : MacStrings.macos_desktopshellmodel_pairagain()
        case .offline(let n): return MacStrings.macos_desktopshellmodel_offlinecount(n)
        case .blocked: return MacStrings.macos_desktopshellmodel_syncblocked()
        case .connecting: return MacStrings.macos_desktopstatuspane_connecting()
        case .syncing(let n): return n > 0 ? MacStrings.macos_desktopshellmodel_syncingcount(n) : MacStrings.macos_desktopshellmodel_syncinglinger()
        case .waiting(let n): return MacStrings.macos_desktopshellmodel_waitingcount(n)
        case .readyToReview(let n): return MacStrings.macos_desktopimportpage_pillready_plural(n)
        case .connected, .connectedHeld: return MacStrings.macos_desktopshellmodel_connected()
        }
    }

    /// Nothing the count covers is left to send. `JournalPillButton` keeps the dot from going green
    /// while something the count leaves out is still here.
    var isCaughtUp: Bool { self == .connected }

    /// Pulsing orange indicator applies only while actively syncing or lingering after active transfer.
    var shouldPulse: Bool {
        if case .syncing = self { return true }
        return false
    }

    var waiting: Int {
        switch self {
        case .confirmMark(let n), .syncPaused(let n), .pairAgain(let n), .offline(let n), .blocked(let n), .syncing(let n), .waiting(let n): return max(0, n)
        case .localWaiting(let n): return n ?? 0
        case .needsNewLink, .notPaired, .cantCheckWaiting, .connecting, .readyToReview, .connected, .connectedHeld: return 0
        }
    }

    var axToken: String {
        switch self {
        case .needsNewLink: return "needs_new_link"
        case .notPaired, .localWaiting: return "not_paired"
        case .cantCheckWaiting: return "waiting_unavailable"
        case .confirmMark: return "confirm_mark"
        case .syncPaused: return "sync_paused"
        case .pairAgain: return "pair_again"
        case .offline: return "offline"
        case .blocked: return "blocked"
        case .connecting: return "connecting"
        case .syncing: return "syncing"
        case .waiting: return "waiting"
        case .readyToReview: return "ready_to_review"
        case .connected: return "connected"
        case .connectedHeld: return "connected_held"
        }
    }
}

/// The journal's reachability as `classifyJournalConnection` reads it, the same reading the icon uses.
enum DeckConnection: Equatable, Sendable {
    case reachable, waiting, offline, blocked
}

/// Where the last sync pass stands.
enum DeckUploadPhase: Equatable, Sendable {
    case starting, sending, synced
}

struct JournalPillInputs: Equatable, Sendable {
    var bundledService = false
    var hasJournal = true
    var pairingEnded = false
    var markHeld = false
    var syncPaused = false
    /// The journal refuses this pairing (revoked, mismatch, not entitled): a retry won't help.
    var pairingRefused = false
    var connection: DeckConnection = .reachable
    var upload: DeckUploadPhase = .synced
    var pending = 0
    var waitingUnavailable = false
    var hasInterruptedRecording = false

    var confirmationWaiting: String? {
        if waitingUnavailable { return MacStrings.macos_local_unknown() }
        return pending > 0 ? MacStrings.macos_local_count(pending) : nil
    }

    /// True only while an upload is actively in flight or within the 15 s rolling byte window.
    var activelyTransferring = false
    /// True for 1.5 s immediately after an active transfer drains to zero.
    var syncingLingers = false
    /// Canonical ordered sources with sealed queued items waiting to sync.
    var waitingSources: [StatusWaitingSource] = []
    /// How many each of them has. They add up to `pending`.
    var waitingCounts: [StatusWaitingSource: Int] = [:]
    /// Import holds take priority over review and unfinished recordings.
    var held: JournalHeld?
    /// Imports awaiting owner preview & confirmation in the journal (non-fault).
    var readyToReview = 0
}

func deriveJournalPill(_ i: JournalPillInputs) -> JournalPill {
    if i.pairingEnded { return .pairAgain(waiting: i.pending) }
    if i.bundledService { return .needsNewLink }
    if !i.hasJournal {
        if i.waitingUnavailable { return .localWaiting(nil) }
        return i.pending > 0 ? .localWaiting(i.pending) : .notPaired
    }
    if i.markHeld { return .confirmMark(waiting: i.pending) }
    if i.syncPaused { return .syncPaused(waiting: i.pending) }
    if i.pairingRefused { return .pairAgain(waiting: i.pending) }
    switch i.connection {
    case .waiting: return .connecting
    case .offline: return .offline(waiting: i.pending)
    case .blocked: return .blocked(waiting: i.pending)
    case .reachable: break
    }
    if i.waitingUnavailable && i.pending == 0 {
        return .cantCheckWaiting
    }
    if i.pending > 0 {
        return i.activelyTransferring ? .syncing(i.pending) : .waiting(i.pending)
    }
    if i.syncingLingers {
        return .syncing(0)
    }
    if i.upload == .starting {
        return .connecting
    }
    if let held = i.held { return .connectedHeld(held) }
    if i.readyToReview > 0 { return .readyToReview(i.readyToReview) }
    if i.hasInterruptedRecording { return .connectedHeld(.unfinishedRecording) }
    return .connected
}

/// The status pane's `connection` fact. Offline says it in the words every computer uses; any other
/// state keeps the connection's own line.
func statusConnectionValue(_ pill: JournalPill, connectionLine: String) -> String {
    if case .offline = pill { return DeckCopy.notReachingJournal }
    if case .blocked = pill { return MacStrings.macos_desktopshellmodel_syncblocked() }
    return connectionLine
}

/// Reads the connection the way the icon does.
func deckConnection(_ row: MenubarStatusRowState) -> DeckConnection {
    switch row {
    case .connectionWaiting: return .waiting
    case .offline: return .offline
    case .error: return .blocked
    default: return .reachable
    }
}

func deckUploadPhase(_ status: UploadCoordinator.Status) -> DeckUploadPhase {
    switch status {
    case .notSynced, .awaitingTunnel: return .starting
    case .uploading: return .sending
    case .syncing, .retrying, .offline, .blocked, .synced: return .synced
    }
}

// MARK: - small pieces

enum DeckGreetingBand: Equatable {
    case morning
    case afternoon
    case lateAfternoon
    case evening
}

private func primaryCatalogLanguage(_ language: String) -> String? {
    language
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
        .replacingOccurrences(of: "_", with: "-")
        .split(separator: "-")
        .first
        .map(String.init)
}

func isIndonesianCatalogLanguage(_ language: String) -> Bool {
    let primary = primaryCatalogLanguage(language)
    return primary == "id" || primary == "in"
}

func deckGreetingBand(forHour hour: Int, language: String = MacStrings.language) -> DeckGreetingBand {
    if (5...11).contains(hour) { return .morning }
    if isIndonesianCatalogLanguage(language) {
        switch hour {
        case 12...14: return .afternoon
        case 15...17: return .lateAfternoon
        default: return .evening
        }
    }
    // A Vietnamese afternoon runs until 18:00.
    let eveningStart = primaryCatalogLanguage(language) == "vi" ? 18 : 17
    if (12..<eveningStart).contains(hour) { return .afternoon }
    return .evening
}

/// The greeting bands every solstone app shares (with Indonesian's four dayparts, and a later
/// evening in Vietnamese).
func deckGreeting(forHour hour: Int, language: String = MacStrings.language) -> String {
    switch deckGreetingBand(forHour: hour, language: language) {
    case .morning: return MacStrings.macos_desktopshellmodel_goodmorning()
    case .afternoon: return MacStrings.macos_desktopshellmodel_goodafternoon()
    case .lateAfternoon: return MacStrings.macos_desktopshellmodel_goodlateafternoon()
    case .evening: return MacStrings.macos_desktopshellmodel_goodevening()
    }
}


/// The header line while paused. Nil when nothing is paused.
func pausedTimeLeftLine(isPaused: Bool, remaining: TimeInterval?) -> String? {
    guard isPaused else { return nil }
    guard let remaining else { return MacStrings.macos_desktopshellmodel_pauseduntilyouresume() }
    if remaining < 60 { return MacStrings.macos_desktopshellmodel_pausedlessthanaminuteleft() }
    let minutes = Int((remaining / 60).rounded(.up))
    if minutes < 60 { return MacStrings.macos_pause_minutesleft(minutes) }
    let hours = minutes / 60
    let rest = minutes % 60
    return rest == 0 ? MacStrings.macos_pause_deckhours(hours) : MacStrings.macos_pause_deckhoursminutes(hours, String(rest))
}

// MARK: - what a source has taken in

struct SourceTotalFacts: Equatable, Sendable {
    /// `so far`'s value.
    var soFar: String
    var totalOnly: String? = nil
    /// `last taken in`'s value; nil while nothing has been taken in.
    var lastTakenIn: String?
}

enum SourceTotalUnit: Sendable {
    case seconds, pages, notes, screenshots, photos, items
}

/// The words for one source's total, or nil when the record can't be read (the rows are then absent).
func sourceTotalFacts(
    _ view: SourceTotals.View?,
    source: DeckSource,
    now: Date,
    calendar: Calendar = .current
) -> SourceTotalFacts? {
    guard let view else { return nil }
    let amount: Int, started: String, last: String?, unit: SourceTotalUnit
    switch source {
    case .audio: (amount, started, last, unit) = (view.audioSeconds, view.audioStarted, view.audioLast, .seconds)
    case .screen: (amount, started, last, unit) = (view.screenSeconds, view.screenStarted, view.screenLast, .seconds)
    case .terminal: (amount, started, last, unit) = (view.terminalSeconds, view.terminalStarted, view.terminalLast, .seconds)
    case .browsers: (amount, started, last, unit) = (view.browsersTotal, view.browsersStarted, view.browsersLast, .pages)
    case .obsidian: (amount, started, last, unit) = (view.obsidianTotal, view.obsidianStarted, view.obsidianLast, .notes)
    case .screenshots: (amount, started, last, unit) = (view.screenshotsTotal, view.screenshotsStarted, view.screenshotsLast, .screenshots)
    case .photos: (amount, started, last, unit) = (view.photosTotal, view.photosStarted, view.photosLast, .photos)
    case .folders: (amount, started, last, unit) = (view.foldersTotal, view.foldersStarted, view.foldersLast, .items)
    case .claudeCode, .codex: return nil
    }
    let lastDate = last.flatMap(SourceTotals.parseInstant)
    guard amount > 0 || lastDate != nil else {
        return SourceTotalFacts(soFar: MacStrings.macos_desktopshellmodel_nothingyet(), lastTakenIn: nil)
    }
    let startedText = startedWords(started, now: now, calendar: calendar)
    let total = totalWords(amount, unit: unit)
    return SourceTotalFacts(
        soFar: startedText.map { MacStrings.macos_desktopshellmodel_since(total, "\($0)") } ?? total,
        totalOnly: total,
        lastTakenIn: lastDate.map { relativeWords($0, now: now, calendar: calendar) }
    )
}

private final class DecimalGroupingFormatterCache: @unchecked Sendable {
    private var formatters: [String: NumberFormatter] = [:]

    func format(_ value: Int, locale: Locale) -> String {
        let key = locale.identifier
        let formatter: NumberFormatter
        if let existing = formatters[key] {
            formatter = existing
        } else {
            let created = NumberFormatter()
            created.numberStyle = .decimal
            created.usesGroupingSeparator = true
            created.locale = locale
            formatters[key] = created
            formatter = created
        }
        return formatter.string(from: NSNumber(value: value))?.latinDigits ?? String(value)
    }
}

private let decimalGroupingFormatterCacheLock = OSAllocatedUnfairLock(initialState: DecimalGroupingFormatterCache())

func groupedDecimalNumber(_ value: Int, locale: Locale = .current) -> String {
    decimalGroupingFormatterCacheLock.withLock { cache in
        cache.format(value, locale: locale)
    }
}

/// A formatted date in the app's lowercase voice. Only English is lowered: every other language's
/// formatter already gives the right case, and German and Indonesian keep a capital on month names.
func lowercaseVoiceDate(_ text: String, locale: Locale) -> String {
    locale.language.languageCode == .english ? text.lowercased(with: locale) : text
}

private final class MonthDayFormatterCache: @unchecked Sendable {
    struct Key: Hashable {
        let localeIdentifier: String
        let calendarIdentifier: Calendar.Identifier
        let timeZoneIdentifier: String
        let template: String
    }

    private var formatters: [Key: DateFormatter] = [:]

    func format(_ date: Date, locale: Locale, calendar: Calendar, template: String) -> String {
        let key = Key(
            localeIdentifier: locale.identifier,
            calendarIdentifier: calendar.identifier,
            timeZoneIdentifier: calendar.timeZone.identifier,
            template: template
        )
        let formatter: DateFormatter
        if let existing = formatters[key] {
            formatter = existing
        } else {
            let created = DateFormatter()
            created.calendar = calendar
            created.timeZone = calendar.timeZone
            created.locale = locale
            created.setLocalizedDateFormatFromTemplate(template)
            formatters[key] = created
            formatter = created
        }
        return lowercaseVoiceDate(formatter.string(from: date).latinDigits, locale: locale)
    }
}

private let monthDayFormatterCacheLock = OSAllocatedUnfairLock(initialState: MonthDayFormatterCache())

func totalWords(_ amount: Int, unit: SourceTotalUnit) -> String {
    let grouped = { (n: Int) -> String in
        groupedDecimalNumber(n)
    }
    switch unit {
    case .seconds:
        if amount < 60 { return MacStrings.macos_desktopshellmodel_lessthanaminute() }
        if amount < 3600 {
            let minutes = amount / 60
            return MacStrings.macos_desktopshellmodel_minutes_plural(minutes, "\(grouped(minutes))")
        }
        let hours = amount / 3600
        return MacStrings.macos_source_hours(hours, grouped(hours))
    case .pages:
        return MacStrings.macos_desktopshellmodel_pages_plural(amount, "\(grouped(amount))")
    case .notes:
        return MacStrings.macos_desktopshellmodel_notes_plural(amount, "\(grouped(amount))")
    case .screenshots:
        return ScreenshotCopy.total(amount)
    case .photos:
        return MacStrings.macos_desktopshellmodel_photos_plural(amount, "\(grouped(amount))")
    case .items:
        return MacStrings.macos_desktopshellmodel_items_plural(amount, "\(grouped(amount))")
    }
}

/// Lifetime `so far` and `last taken in` facts for the import pane, or nil when unreadable.
func importTotalFacts(
    _ view: SourceTotals.View?,
    now: Date,
    calendar: Calendar = .current
) -> SourceTotalFacts? {
    guard let view else { return nil }
    let lastDate = view.importsLast.flatMap(SourceTotals.parseInstant)
    guard view.importsTotal > 0 || lastDate != nil else {
        return SourceTotalFacts(soFar: MacStrings.macos_desktopshellmodel_nothingyet(), lastTakenIn: nil)
    }
    let startedText = startedWords(view.importsStarted, now: now, calendar: calendar)
    let total = totalWords(view.importsTotal, unit: .items)
    return SourceTotalFacts(
        soFar: startedText.map { MacStrings.macos_desktopshellmodel_since(total, "\($0)") } ?? total,
        totalOnly: total,
        lastTakenIn: lastDate.map { relativeWords($0, now: now, calendar: calendar) }
    )
}

private func startedWords(_ day: String, now: Date, calendar: Calendar) -> String? {
    let parts = day.split(separator: "-").compactMap { Int($0) }
    guard parts.count == 3, let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else {
        return nil
    }
    return monthDayWords(date, now: now, calendar: calendar)
}

internal func monthDayWords(_ date: Date, now: Date, calendar: Calendar, language: String = MacStrings.language) -> String {
    let locale = Locale(identifier: language)
    let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
    let template = sameYear ? "MMMMd" : "yMMMMd"
    return monthDayFormatterCacheLock.withLock { cache in
        cache.format(date, locale: locale, calendar: calendar, template: template)
    }
}

func relativeWords(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
    let seconds = max(0, now.timeIntervalSince(date))
    if seconds < 60 { return MacStrings.macos_desktop_shared_app_justnow() }
    if seconds < 3600 { return MacStrings.macos_app_minago_native(MacStrings.number(Int(seconds / 60))) }
    if calendar.isDate(date, inSameDayAs: now) {
        let hours = Int(seconds / 3600)
        return MacStrings.macos_desktopshellmodel_hoursago_plural(hours)
    }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
        return MacStrings.macos_desktopshellmodel_yesterday()
    }
    return monthDayWords(date, now: now, calendar: calendar)
}

// MARK: - widths

/// The window at three widths, like the devices: the iPad split with its shelf, the split with
/// the shelf tucked behind a button, and one column that pushes like the iPhone.
enum ShellLayout: Equatable, Sendable {
    case full, narrow, phone

    static let fullMinimum: CGFloat = 1120
    static let narrowMinimum: CGFloat = 720

    init(width: CGFloat) {
        if width >= Self.fullMinimum { self = .full }
        else if width >= Self.narrowMinimum { self = .narrow }
        else { self = .phone }
    }

    /// The deck's columns depend on the width alone, never on what the pane shows.
    var deckColumns: Int { self == .full ? 3 : 2 }
    var paneWidth: CGFloat { self == .full ? 400 : 340 }
}

/// The status pane's per-source row: `so far` and `last taken in`, or `nothing yet` across both.
struct SourceTotalColumns: Equatable, Sendable {
    var soFar: String
    var lastTakenIn: String?
}

func sourceTotalColumns(_ view: SourceTotals.View?, source: DeckSource, now: Date, calendar: Calendar = .current) -> SourceTotalColumns? {
    guard let facts = sourceTotalFacts(view, source: source, now: now, calendar: calendar) else { return nil }
    return SourceTotalColumns(soFar: facts.totalOnly ?? facts.soFar, lastTakenIn: facts.lastTakenIn)
}

// MARK: - the menu bar menu

/// The menu's words for the update the icon's dot is about: one that is downloaded and installs
/// at quit, one that is found but not downloaded yet, or a check that failed.
enum ShellMenuUpdateNotice: Equatable, Sendable {
    case ready
    case available
    case checkFailed

    init?(_ status: DurableUpdateStatus) {
        switch status {
        case .staged: self = .ready
        case .available, .deferred, .failedWithAvailable: self = .available
        case .failed: self = .checkFailed
        case .upToDate, .idle: return nil
        }
    }
}

/// One row of the menu bar menu, top to bottom.
enum ShellMenuRow: Equatable, Sendable {
    case attention(DeckSource)
    case importAttention
    case update(ShellMenuUpdateNotice)
    case checkForUpdates
    case status(String)
    case pause
    case resume
    case divider
    case openSettings
    case openJournal(enabled: Bool)
    case createJournal
    case about
    case quit

    var title: String {
        switch self {
        case .attention(let source): return MacStrings.macos_desktopshellmodel_needsattention("\(source.label)")
        case .importAttention: return MacStrings.macos_desktopshellmodel_needsattention("\(ImportCopy.title)")
        case .update(.ready): return MacStrings.macos_desktopshellmodel_updateready()
        case .update(.available): return MacStrings.macos_copy_settingsattentionupdateavailable()
        case .update(.checkFailed): return MacStrings.macos_copy_settingsattentionupdatecheckfailed()
        case .checkForUpdates: return MacStrings.macos_desktopshellmodel_checkforupdates()
        case .status(let line): return line
        case .pause: return MacStrings.macos_desktop_shared_setup_wizardpausefailure()
        case .resume: return MacStrings.macos_desktop_shared_setup_wizardpausefailure2()
        case .divider: return ""
        case .openSettings: return MacStrings.macos_desktopshellmodel_opensettings()
        case .openJournal: return MacStrings.macos_desktop_shared_copy_settingsjournalopen()
        case .createJournal: return MacStrings.macos_local_createmenu()
        case .about: return MacStrings.macos_desktop_shared_app_aboutsolstone()
        case .quit: return MacStrings.macos_menu_quitsolstone()
        }
    }
}

/// The menu's rows from the deck, the pill, the pause state and the update. No source rows
/// except a fault, and no switches: the window is where sources are turned on and off. An update
/// the icon's dot is about is named under the faults, because the shelf row that carries its
/// badge is hidden below full width; with none waiting, `check for updates…` sits by `about`.
func shellMenuRows(
    tiles: [DeckTile],
    pill: JournalPill,
    pausedLine: String?,
    canPause: Bool,
    canResume: Bool,
    hasJournal: Bool,
    canOpenJournal: Bool,
    offersJournal: Bool = false,
    update: DurableUpdateStatus = .idle,
    importHasFault: Bool = false,
    caughtUpUnknown: Bool = false
) -> [ShellMenuRow] {
    var rows: [ShellMenuRow] = tiles.filter { $0.state == .needsAttention }.map { .attention($0.source) }
    if importHasFault { rows.append(.importAttention) }
    let notice = ShellMenuUpdateNotice(update)
    if let notice { rows.append(.update(notice)) }
    rows.append(.status(pausedLine ?? menuStatusLine(pill, caughtUpUnknown: caughtUpUnknown)))
    if offersJournal { rows.append(.createJournal) }
    if canPause { rows.append(.pause) } else if canResume { rows.append(.resume) }
    rows.append(.divider)
    rows.append(.openSettings)
    if hasJournal { rows.append(.openJournal(enabled: canOpenJournal)) }
    rows.append(contentsOf: [.divider, .about])
    if notice == nil { rows.append(.checkForUpdates) }
    rows.append(contentsOf: [.divider, .quit])
    return rows
}

// MARK: - status rows

/// Structured non-empty check on a source's totals record (`amount > 0 || lastDate != nil`).
/// Never inspects localized display strings.
func sourceTotalHasActivity(_ view: SourceTotals.View?, source: DeckSource) -> Bool {
    guard let view else { return false }
    let amount: Int
    let last: String?
    switch source {
    case .audio: (amount, last) = (view.audioSeconds, view.audioLast)
    case .screen: (amount, last) = (view.screenSeconds, view.screenLast)
    case .terminal: (amount, last) = (view.terminalSeconds, view.terminalLast)
    case .browsers: (amount, last) = (view.browsersTotal, view.browsersLast)
    case .obsidian: (amount, last) = (view.obsidianTotal, view.obsidianLast)
    case .screenshots: (amount, last) = (view.screenshotsTotal, view.screenshotsLast)
    case .photos: (amount, last) = (view.photosTotal, view.photosLast)
    case .folders: (amount, last) = (view.foldersTotal, view.foldersLast)
    case .claudeCode, .codex: return false
    }
    return amount > 0 || last.flatMap(SourceTotals.parseInstant) != nil
}

/// Sources shown in `StatusSourceRows`. Paired journals show all visible non-agent sources;
/// unpaired Macs omit empty sources (and hide the header when empty, including when `totals == nil`).
func statusVisibleSources(
    visibleDeckSources: [DeckSource],
    totals: SourceTotals.View?,
    hasJournal: Bool
) -> [DeckSource] {
    let base = visibleDeckSources.filter { $0 != .claudeCode && $0 != .codex }
    if hasJournal { return base }
    return base.filter { sourceTotalHasActivity(totals, source: $0) }
}

/// The status pane's row for one source, always present: the total and the time, or `nothing yet`
/// under `so far` with `last taken in` empty, whether or not the record could be read.
func statusSourceRow(_ view: SourceTotals.View?, source: DeckSource, now: Date, calendar: Calendar = .current) -> SourceTotalColumns {
    sourceTotalColumns(view, source: source, now: now, calendar: calendar) ?? SourceTotalColumns(soFar: MacStrings.macos_desktopshellmodel_nothingyet(), lastTakenIn: nil)
}
