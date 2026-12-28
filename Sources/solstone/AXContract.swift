// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import SolstoneCore
import UpdateKit

enum AXContract {
    static let idPattern = #"^(about|journal|menubar|settings|updates)(\.[a-z][a-zA-Z0-9-]*)+$"#
    static let tokenPattern = #"^[a-z][a-z_]*$"#

    private static let generatedMarker =
        "DO NOT EDIT. Generated from AXID.swift + AXToken.swift. Run `make ax-contract` to regenerate; `make ci` fails on drift."

    static let staticIDs: [String] = [
        AXID.Deck.pill,
        AXID.Deck.pillState,
        AXID.Deck.pause,
        AXID.Deck.resume,
        AXID.Deck.pausedLine,
        AXID.Deck.journalPill,
        AXID.Deck.addMore,
        AXID.Deck.addMorePane,
        AXID.Deck.addMoreSearch,
        AXID.Deck.addMoreSearchClear,
        AXID.Deck.addMoreImportFile,
        AXID.Deck.addMoreBrowseAll,
        AXID.Deck.addMoreOpenJournalSources,
        AXID.Deck.quietFoldToggle,
        AXID.Deck.quietFoldState,
        AXID.Deck.obsidianDiscoveryCard,
        AXID.Deck.obsidianDiscoveryTurnOn,
        AXID.Deck.obsidianDiscoveryDismiss,
        AXID.Deck.paneClose,
        AXID.Deck.paneBack,
        AXID.Deck.shelfButton,
        AXID.Deck.shelfButtonState,
        AXID.Deck.statusPane,
        AXID.Deck.statusLead,
        AXID.Deck.unwrittenList,
        AXID.Deck.importTile,
        AXID.Deck.importTileState,
        AXID.Deck.importPage,
        AXID.Deck.importChoose,
        AXID.Deck.importMore,
        AXID.Deck.importAppleNotes,
        AXID.Deck.importAppleNotesButton,
        AXID.Deck.importAppleNotesAgain,
        AXID.Deck.importAppleNotesSettings,
        AXID.Deck.importReviewSection,
        AXID.Deck.importRecent,
        AXID.Deck.importAllHistory,
        AXID.Deck.importIntake,
        AXID.Deck.importDiscovery,
        AXID.Deck.importDiscoveryCheckDefault,
        AXID.Deck.importDiscoveryChooseFolder,
        AXID.Deck.importDiscoveryConfirm,
        AXID.Deck.importDiscoveryLeave,
        AXID.Deck.importDiscoveryOpenSettings,
        AXID.Deck.importStatusRow,
        AXID.Menubar.statusIconState,
        AXID.Menubar.statusIconOverlayState,
        AXID.Menubar.statusRowState,
        AXID.Menubar.permissionsButton,
        AXID.Menubar.errorButton,
        AXID.Menubar.audioHealthNote,
        AXID.Menubar.journalState,
        AXID.Menubar.journalMigrationNeededButton,
        AXID.Menubar.localOnlyButton,
        AXID.Menubar.offlineButton,
        AXID.Menubar.journalMarkHeldButton,
        AXID.Menubar.pauseMenu,
        AXID.Menubar.pauseFifteenMinutes,
        AXID.Menubar.pauseThirtyMinutes,
        AXID.Menubar.pauseOneHour,
        AXID.Menubar.pauseIndefinite,
        AXID.Menubar.resumeButton,
        AXID.Menubar.openJournalButton,
        AXID.Menubar.settingsButton,
        AXID.Menubar.aboutButton,
        AXID.Menubar.updateNotice,
        AXID.Menubar.checkForUpdates,
        AXID.Menubar.quitButton,
        AXID.Menubar.browsers,
        AXID.Menubar.shortcutUnavailable,
        AXID.Menubar.screenIntake,
        AXID.Menubar.safariKeptOut,
        AXID.Menubar.siteScreenHeld,
        AXID.Journal.Browser.webView,
        AXID.Journal.Browser.navigationState,
        AXID.Journal.Browser.retry,
        AXID.Journal.Browser.openSettings,
        AXID.Journal.Browser.connectJournal,
        AXID.Journal.Browser.confirmMark,
        AXID.Journal.Browser.socialJoinHeld,
        AXID.Journal.Browser.socialJoinTryAgain,
        AXID.Journal.Browser.socialJoinOpenJournal,
        AXID.Journal.Browser.socialJoinDiscard,
        AXID.Journal.Browser.socialJoinStatus,
        AXID.Settings.configSaveError,
        AXID.Settings.journalAppDownload,
        AXID.Settings.Sources.sourceStatus,
        AXID.Settings.Sources.screenCaptureEnabled,
        AXID.Settings.Sources.microphoneCaptureEnabled,
        AXID.Settings.Sources.browserIntakeEnabled,
        AXID.Settings.Sources.terminalEnabled,
        AXID.Settings.Sources.terminalStatus,
        AXID.Menubar.terminal,
        AXID.Settings.Sources.activityAccessibility,
        AXID.Settings.Sources.activityAccessibilityOff,
        AXID.Settings.Sources.activityAccessibilityOpenSettings,
        AXID.Settings.Sources.browsersGroup,
        AXID.Settings.Sources.browserChrome,
        AXID.Settings.Sources.browserEdge,
        AXID.Settings.Sources.browserFirefox,
        AXID.Settings.Sources.browserSafari,
        AXID.Settings.Sources.browserSafariSettings,
        AXID.Settings.Sources.browserRepair,
        AXID.Settings.Sources.browserStoreChrome,
        AXID.Settings.Sources.browserStoreEdge,
        AXID.Settings.Sources.browserStoreFirefox,
        AXID.Settings.Sources.browserWaitingState,
        AXID.Settings.Sources.browserWaitingDiscard,
        AXID.Settings.Sources.browserWaitingConfirm,
        AXID.Settings.Sources.browserWaitingCancel,
        AXID.Settings.Sources.browserWaitingFailure,
        AXID.Settings.Sources.segments,
        AXID.Settings.Sources.obsidianState,
        AXID.Settings.Sources.obsidianStatus,
        AXID.Settings.Sources.obsidianFoundVault,
        AXID.Settings.Sources.obsidianChooseFolder,
        AXID.Settings.Sources.obsidianRefusal,
        AXID.Settings.Sources.obsidianAlreadySynced,
        AXID.Settings.Sources.obsidianContinue,
        AXID.Settings.Sources.obsidianCancel,
        AXID.Settings.Sources.obsidianTurnOff,
        AXID.Settings.Sources.obsidianAttention,
        AXID.Settings.Sources.obsidianLastChecked,
        AXID.Settings.Sources.obsidianWaiting,
        AXID.Settings.Sources.obsidianProgress,
        AXID.Settings.Sources.obsidianNotOnDevice,
        AXID.Settings.Sources.obsidianTooLarge,
        AXID.Settings.Sources.screenshotsAllow,
        AXID.Settings.Sources.screenshotsOpenSettings,
        AXID.Settings.Sources.screenshotsChooseFolder,
        AXID.Settings.Sources.screenshotsSpan,
        AXID.Settings.Sources.screenshotsConfirm,
        AXID.Settings.Sources.screenshotsRetry,
        AXID.Settings.Sources.screenshotsResume,
        AXID.Settings.Sources.screenshotsProgress,
        AXID.Settings.Sources.screenshotsRefused,
        AXID.Settings.Sources.screenshotsUnreadable,
        AXID.Settings.Sources.screenshotsDetail,
        AXID.Settings.Sources.screenshotsWaiting,
        AXID.Settings.Sources.screenshotsLastChecked,
        AXID.Settings.Sources.screenshotsFolder,
        AXID.Settings.Sources.photosReason,
        AXID.Settings.Sources.photosTurnOn,
        AXID.Settings.Sources.photosTurnOff,
        AXID.Settings.Sources.photosTurnOffConfirm,
        AXID.Settings.Sources.photosScan,
        AXID.Settings.Sources.photosChoose,
        AXID.Settings.Sources.photosOpenJournal,
        AXID.Settings.Sources.photosOpenSettings,
        AXID.Settings.Sources.photosCheckNow,
        AXID.Settings.Sources.photosCheckUpdates,
        AXID.Settings.Sources.photosResume,
        AXID.Settings.Sources.photosLastChecked,
        AXID.Settings.Sources.foldersList,
        AXID.Settings.Sources.foldersAdd,
        AXID.Settings.Sources.foldersBack,
        AXID.Settings.Sources.foldersSwitch,
        AXID.Settings.Sources.foldersPause,
        AXID.Settings.Sources.foldersResume,
        AXID.Settings.Sources.foldersOpenSettings,
        AXID.Settings.Sources.foldersKinds,
        AXID.Settings.Sources.foldersFacet,
        AXID.Settings.Sources.foldersSpan,
        AXID.Settings.Sources.foldersPreview,
        AXID.Settings.Sources.foldersPreviewCloud,
        AXID.Settings.Sources.foldersCloudToggle,
        AXID.Settings.Sources.foldersCloudStatus,
        AXID.Settings.Sources.agentSessionsKeepOn,
        AXID.Settings.Sources.agentSessionsImportOnce,
        AXID.Settings.Sources.agentSessionsTurnOff,
        AXID.Settings.Sources.agentSessionsRetry,
        AXID.Settings.Sources.agentSessionsWarning,
        AXID.Settings.Sources.agentSessionsTrouble,
        AXID.Settings.Sources.agentSessionsProgress,
        AXID.Settings.Sources.agentSessionsPaused,
        AXID.Settings.Sources.agentSessionsWaiting,
        AXID.Settings.Sources.foldersCloudConfirm,
        AXID.Settings.Sources.foldersSoftwareSection,
        AXID.Settings.Sources.foldersSoftwareToggle,
        AXID.Settings.Sources.foldersSoftwareShowAll,
        AXID.Settings.Sources.foldersSoftwareConfirm,
        AXID.Settings.Sources.foldersConfirm,
        AXID.Settings.Sources.foldersProgress,
        AXID.Settings.Sources.foldersBringInOlder,
        AXID.Settings.Sources.foldersOverlapNotice,
        AXID.Settings.Sources.foldersOverlapOverride,
        AXID.Settings.Sources.foldersDetail,
        AXID.Settings.Sources.foldersRemove,
        AXID.Settings.Sources.foldersPhotosSection,
        AXID.Settings.Sources.foldersPhotosOptIn,
        AXID.Settings.Sources.foldersPhotosInterpretation,
        AXID.Settings.Sources.foldersPhotosKeepOriginals,
        AXID.Settings.Sources.foldersPhotosScanOlder,
        AXID.Settings.Sources.foldersPhotosStatus,
        AXID.Settings.Sources.foldersPhotosExportNotice,
        AXID.Settings.Sources.foldersPhotosOpenJournal,
        AXID.Settings.Permissions.screenRecordingState,
        AXID.Settings.Permissions.screenRecordingEnable,
        AXID.Settings.Permissions.screenRecordingRestartNow,
        AXID.Settings.Permissions.screenRecordingOpenSystemSettings,
        AXID.Settings.Permissions.screenRecordingReopen,
        AXID.Settings.Permissions.screenRecordingRestartPending,
        AXID.Settings.Permissions.screenRecordingResetHint,
        AXID.Settings.Permissions.screenRecordingLiveState,
        AXID.Settings.Permissions.screenRecordingPause,
        AXID.Settings.Permissions.screenRecordingResume,
        AXID.Settings.Permissions.screenRecordingOpenSources,
        AXID.Settings.Permissions.screenRecordingCheckStatus,
        AXID.Settings.Permissions.microphoneState,
        AXID.Settings.Permissions.microphoneGrantAccess,
        AXID.Settings.Permissions.microphoneLiveState,
        AXID.Settings.Permissions.microphonePause,
        AXID.Settings.Permissions.microphoneResume,
        AXID.Settings.Permissions.microphoneOpenSources,
        AXID.Settings.Permissions.microphoneCheckStatus,
        AXID.Settings.Permissions.systemSettingsOpen,
        AXID.Settings.Permissions.nextConnectJournal,
        AXID.Settings.Observer.startAtLogin,
        AXID.Settings.Observer.startAtLoginError,
        AXID.Settings.Observer.notificationDeniedState,
        AXID.Settings.Observer.storageUsedState,
        AXID.Settings.Observer.cacheFolderOpen,
        AXID.Settings.Observer.preserveSyncedSegments,
        AXID.Settings.Observer.preservedFolderOpen,
        AXID.Settings.Observer.shortcut,
        AXID.Settings.Observer.shortcutSet,
        AXID.Settings.Observer.shortcutClear,
        AXID.Settings.Observer.shortcutCancel,
        AXID.Settings.Observer.shortcutStatus,
        AXID.Settings.Observer.shortcutPermission,
        AXID.Settings.Service.prereqPermissions,
        AXID.Settings.Service.journalNameState,
        AXID.Settings.Service.journalMarkState,
        AXID.Settings.Service.journalConnectionState,
        AXID.Settings.Service.journalMarkHeld,
        AXID.Settings.Service.journalRelink,
        AXID.Settings.Service.journalOpen,
        AXID.Settings.Service.localJournalDiscoveryState,
        AXID.Settings.Service.localJournalDiscoveryPathState,
        AXID.Settings.Service.localJournalConfirm,
        AXID.Settings.Service.createJournalThisMac,
        AXID.Settings.Service.createJournalState,
        AXID.Settings.Service.pairJournalAnotherDevice,
        AXID.Settings.Service.journalHandoffBanner,
        AXID.Settings.Service.journalHandoffStart,
        AXID.Settings.Service.journalHandoffState,
        AXID.Settings.Service.externalSetupGuide,
        AXID.Settings.Service.externalAddress,
        AXID.Settings.Service.externalKey,
        AXID.Settings.Service.externalTestConnection,
        AXID.Settings.Service.externalConnect,
        AXID.Settings.Service.externalConnectionTestState,
        AXID.Settings.Service.externalViewStatus,
        AXID.Settings.Service.pairingLink,
        AXID.Settings.Service.pairingConnect,
        AXID.Settings.Service.pairingUnpair,
        AXID.Settings.Service.pairingRetry,
        AXID.Settings.Service.pairingSwitchConfirm,
        AXID.Settings.Service.pairingSwitchCancel,
        AXID.Settings.Service.pairingSwitchNotChanged,
        AXID.Settings.Service.unknownJournalList,
        AXID.Settings.Service.pairingFlowState,
        AXID.Settings.Service.pairingFailureState,
        AXID.Settings.Service.pairingDisconnectConfirm,
        AXID.Settings.Service.pairingDisconnectCancel,
        AXID.Settings.Service.pairingMarkConfirm,
        AXID.Settings.Service.pairingMarkMismatch,
        AXID.Settings.Service.pairingMarkContinueAnyway,
        AXID.Settings.Service.pairingMarkCancelPairing,
        AXID.Settings.Service.migrationChoiceRow,
        AXID.Settings.Service.migrationChoiceDefer,
        AXID.Settings.Service.migrationDecisionCheck,
        AXID.Settings.Service.migrationReplacementOffer,
        AXID.Settings.Service.migrationKeepBoth,
        AXID.Settings.Service.migrationChooseDevice,
        AXID.Settings.Service.migrationPicker,
        AXID.Settings.Service.migrationReplacementConfirm,
        AXID.Settings.Service.pairingMismatchFreshLink,
        AXID.Settings.Service.pairingMismatchSupport,
        AXID.Settings.Service.nextCheckStatus,
        AXID.Settings.Microphones.priorityList,
        AXID.Settings.Microphones.gainPicker,
        AXID.Settings.Microphones.gainState,
        AXID.Settings.Microphones.silenceMusic,
        AXID.Settings.Microphones.empty,
        AXID.Settings.Microphones.emptyPermissions,
        AXID.Settings.Microphones.emptySound,
        AXID.Settings.Privacy.excludedAppsList,
        AXID.Settings.Privacy.excludedAppsPicker,
        AXID.Settings.Privacy.excludedAppsPickerState,
        AXID.Settings.Privacy.excludedAppField,
        AXID.Settings.Privacy.excludedAppAdd,
        AXID.Settings.Privacy.titlePatternsList,
        AXID.Settings.Privacy.titlePatternField,
        AXID.Settings.Privacy.titlePatternAdd,
        AXID.Settings.Privacy.protectedVideo,
        AXID.Settings.Privacy.protectedVideoPatternsList,
        AXID.Settings.Privacy.protectedVideoPatternField,
        AXID.Settings.Privacy.protectedVideoPatternAdd,
        AXID.Settings.Privacy.websitesList,
        AXID.Settings.Privacy.websiteField,
        AXID.Settings.Privacy.websiteAdd,
        AXID.Settings.Privacy.websiteFieldError,
        AXID.Settings.Privacy.websiteAccessibilityCaution,
        AXID.Settings.Privacy.websiteBrowserCaution,
        AXID.Settings.Privacy.websiteBrowserOpenSettings,
        AXID.Settings.Privacy.websiteLimits,
        AXID.Settings.Privacy.websiteAllowAccessibility,
        AXID.Settings.Privacy.privateBrowsing,
        AXID.Settings.Privacy.privateBrowsingAccessibility,
        AXID.Settings.Privacy.privateBrowsingAccessibilityState,
        AXID.Settings.Privacy.privateBrowsingAccessibilityOpenSettings,
        AXID.Settings.Privacy.privateBrowsingAccessibilityReopen,
        AXID.Settings.Status.healthSummary,
        AXID.Settings.Status.healthSummaryAction,
        AXID.Settings.Status.screenIntake,
        AXID.Settings.Status.observingState,
        AXID.Settings.Status.nextSegmentSeconds,
        AXID.Settings.Status.tryAgain,
        AXID.Settings.Status.setupVerdictState,
        AXID.Settings.Status.setupSolAppState,
        AXID.Settings.Status.setupSolAppAction,
        AXID.Settings.Status.setupJournalAppState,
        AXID.Settings.Status.setupJournalAppAction,
        AXID.Settings.Status.setupJournalLinkState,
        AXID.Settings.Status.setupJournalLinkAction,
        AXID.Settings.Status.setupScreenRecordingState,
        AXID.Settings.Status.setupScreenRecordingAction,
        AXID.Settings.Status.setupMicrophoneState,
        AXID.Settings.Status.setupMicrophoneAction,
        AXID.Settings.Status.setupLastDeliveryState,
        AXID.Settings.Status.setupLastDeliveryTimestamp,
        AXID.Settings.Status.setupManageJournal,
        AXID.Settings.Status.setupAboutState,
        AXID.Settings.Status.uploadJournalState,
        AXID.Settings.Status.uploadState,
        AXID.Settings.Status.uploadChecked,
        AXID.Settings.Status.uploadTotal,
        AXID.Settings.Status.uploadPending,
        AXID.Settings.Status.pauseSync,
        AXID.Settings.Status.lastDeliveryState,
        AXID.Settings.Status.lastDeliveryTimestamp,
        AXID.Settings.Status.lastErrorState,
        AXID.Settings.Status.resyncAll,
        AXID.Settings.Status.storageSettings,
        AXID.Settings.Status.debugOneMinuteSegments,
        AXID.Settings.Help.agentInstructions,
        AXID.Settings.Help.copyAgentInstructions,
        AXID.Settings.Help.diagnosticsDisclosure,
        AXID.Settings.Help.diagnosticsPreview,
        AXID.Settings.Help.diagnosticsCopy,
        AXID.Settings.Help.diagnosticsCopyResultState,
        AXID.Settings.Help.diagnosticsAppVersionRow,
        AXID.Settings.Help.diagnosticsScreenRecordingRow,
        AXID.Settings.Help.diagnosticsScreenRecordingState,
        AXID.Settings.Help.diagnosticsMicrophoneRow,
        AXID.Settings.Help.diagnosticsMicrophoneState,
        AXID.Settings.Help.diagnosticsCaptureRow,
        AXID.Settings.Help.diagnosticsCaptureState,
        AXID.Settings.Help.diagnosticsLastDeliveryRow,
        AXID.Settings.Help.diagnosticsLastDeliveryState,
        AXID.Settings.Help.diagnosticsLastDeliveryTimestamp,
        AXID.Settings.Help.diagnosticsLastJournalConnectionRow,
        AXID.Settings.Help.diagnosticsLastJournalConnectionState,
        AXID.Settings.Help.diagnosticsLastJournalConnectionTimestamp,
        AXID.Settings.Help.diagnosticsIngestReasonRow,
        AXID.Settings.Help.diagnosticsIngestRouteRow,
        AXID.Settings.Help.diagnosticsJournalLinkRow,
        AXID.Settings.Help.diagnosticsRecentStateCodesRow,
        AXID.Settings.Help.diagnosticsLocalCapturesRow,
        AXID.Settings.Help.diagnosticsJournalAddressesRow,
        AXID.Settings.Help.diagnosticsRelayRow,
        AXID.Settings.Help.diagnosticsAddressesTriedRow,
        AXID.Settings.Help.diagnosticsConnectedThroughRow,
        AXID.Settings.Help.diagnosticsBrowserPagesRow,
        AXID.Settings.Help.diagnosticsBrowsersSeenRow,
        AXID.Settings.Help.diagnosticsBrowserSetupRow,
        AXID.Settings.Help.iconStateRecording,
        AXID.Settings.Help.iconStateOffline,
        AXID.Settings.Help.iconStatePaused,
        AXID.Settings.Help.iconStateError,
        AXID.Settings.Help.iconStateConnecting,
        AXID.Settings.Help.iconStateAttention,
        AXID.Settings.Help.browserFootnote,
        AXID.Settings.Help.supportSite,
        AXID.Settings.Help.supportEmail,
        AXID.Settings.Help.aboutState,
        AXID.Settings.Help.logExport,
        AXID.Settings.Help.logExportPreview,
        AXID.Settings.Help.logExportSave,
        AXID.Settings.Help.logExportState,
        AXID.Settings.Help.logExportFailureReason,
        UpdatesAXID.pairedJournalVersion,
        UpdatesAXID.statusState,
        UpdatesAXID.unavailable,
        UpdatesAXID.notRunning,
        UpdatesAXID.notRunningRetry,
        UpdatesAXID.notRunningReason,
        UpdatesAXID.check,
        UpdatesAXID.checkState,
        UpdatesAXID.cancel,
        UpdatesAXID.download,
        UpdatesAXID.downloadState,
        UpdatesAXID.install,
        UpdatesAXID.dismiss,
        UpdatesAXID.dismissStaged,
        UpdatesAXID.retry,
        UpdatesAXID.retryState,
        UpdatesAXID.checkAgainState,
        UpdatesAXID.releaseNotes,
        UpdatesAXID.releaseNotesOnline,
        UpdatesAXID.downloadProgress,
        UpdatesAXID.extractProgress,
        UpdatesAXID.deferredInstallState,
        UpdatesAXID.automaticChecks,
        UpdatesAXID.enableAutomaticChecks,
        UpdatesAXID.frequencyPicker,
        UpdatesAXID.frequencyState,
        UpdatesAXID.automaticDownloads,
        UpdatesAXID.debugStatePicker,
        AXID.Settings.Setup.phase,
        AXID.Settings.Setup.Microphone.turnOn,
        AXID.Settings.Setup.Microphone.notNow,
        AXID.Settings.Setup.Microphone.continue,
        AXID.Settings.Setup.Screen.turnOn,
        AXID.Settings.Setup.Screen.notNow,
        AXID.Settings.Setup.Screen.continue,
        AXID.Settings.Setup.Screen.frame,
        AXID.Settings.Setup.Connection.retry,
        AXID.Settings.Setup.Connection.openJournal,
        AXID.Settings.Setup.Connection.loginItem,
        AXID.Settings.Setup.Journal.continue,
        AXID.Settings.Setup.Journal.retry,
        AXID.Settings.Setup.Journal.create,
        AXID.Settings.Setup.Journal.replay,
        AXID.About.logo,
        AXID.About.title,
        AXID.About.aboutState,
        AXID.About.aboutCopy,
        AXID.About.aboutCopyFeedback,
        AXID.About.sourceCode,
        AXID.About.website
    ]

    static var enumerableIDs: [String] {
        var ids = staticIDs

        for row in ShelfRow.allCases.filter({ $0 != .glow || GlowRelease.enabled }) {
            ids.append(AXID.Settings.Sidebar.row(row))
            ids.append(AXID.Settings.Sidebar.rowState(row))
        }
        for source in DeckSource.allCases {
            ids.append(AXID.Deck.tile(source))
            ids.append(AXID.Deck.tileState(source))
            ids.append(AXID.Deck.tileSwitch(source))
            ids.append(AXID.Deck.page(source))
        }

        return ids
    }

    static var parameterizedTemplates: [ParameterizedIdentifier] {
        [
            ParameterizedIdentifier(
                template: "settings.sidebar.tab.{tab}",
                key: "ShelfRow.rawValue + status",
                expansions: ShelfRow.allCases.filter({ $0 != .glow || GlowRelease.enabled }).map(\.rawValue) + ["status"]
            ),
            ParameterizedIdentifier(
                template: "settings.sidebar.tab.{tab}.state",
                key: "ShelfRow.rawValue",
                expansions: ShelfRow.allCases.filter({ $0 != .glow || GlowRelease.enabled }).map(\.rawValue)
            ),
            ParameterizedIdentifier(
                template: "settings.microphones.priority.device.{uid}",
                key: "CoreAudio device UID",
                runtime: true
            ),
            ParameterizedIdentifier(
                template: "settings.microphones.priority.toggle.{uid}",
                key: "CoreAudio device UID",
                runtime: true
            ),
            ParameterizedIdentifier(
                template: "settings.microphones.priority.remove.{uid}",
                key: "CoreAudio device UID",
                runtime: true
            ),
            ParameterizedIdentifier(
                template: "settings.privacy.excludedApps.app.{value}",
                key: "AppEntry.name",
                runtime: true
            ),
            ParameterizedIdentifier(
                template: "settings.privacy.excludedApps.remove.{value}",
                key: "AppEntry.name",
                runtime: true
            ),
            ParameterizedIdentifier(
                template: "settings.privacy.titlePatterns.pattern.{value}",
                key: "title pattern",
                runtime: true
            ),
            ParameterizedIdentifier(
                template: "settings.privacy.titlePatterns.remove.{value}",
                key: "title pattern",
                runtime: true
            ),
            ParameterizedIdentifier(
                template: "settings.privacy.protectedVideo.patterns.pattern.{value}",
                key: "title pattern",
                runtime: true
            ),
            ParameterizedIdentifier(
                template: "settings.privacy.protectedVideo.patterns.remove.{value}",
                key: "title pattern",
                runtime: true
            ),
            ParameterizedIdentifier(
                template: "settings.privacy.websites.remove.{value}",
                key: "website host",
                runtime: true
            ),
            ParameterizedIdentifier(
                template: "settings.privacy.websites.site.{value}",
                key: "website host",
                runtime: true
            )
        ].sorted { $0.template < $1.template }
    }

    static var vocabularies: [String: [String]] {
        var result: [String: [String]] = [
            "AXPermissionState": AXPermissionState.allCases.map(\.axToken),
            "MenubarIconState": MenubarIconState.allCases.map(\.axToken),
            "MenubarIconOverlayState": MenubarIconOverlayState.allCases.map(\.axToken),
            "MenubarStatusRowState": MenubarStatusRowState.allCases.map(\.axToken),
            "SettingsObservationAXState": SettingsObservationAXState.allCases.map(\.axToken),
            "SetupCheckRowAXState": SetupCheckRowAXState.allCases.map(\.axToken),
            "SetupGroupVerdictAXState": SetupGroupVerdictAXState.allCases.map(\.axToken),
            "LastJournalDeliveryAXState": LastJournalDeliveryAXState.allCases.map(\.axToken),
            "LastJournalContactAXState": LastJournalContactAXState.allCases.map(\.axToken),
            "DiagnosticCaptureAXState": DiagnosticCaptureAXState.allCases.map(\.axToken),
            "DiagnosticCopyAXState": DiagnosticCopyAXState.allCases.map(\.axToken),
            "LogExportAXState": LogExportAXState.allCases.map(\.axToken),
            "SidebarBadgeState": SettingsView.SidebarBadgeState.allCases.map(\.axToken),
            "DeckStateWord": DeckStateWord.allCases.map(\.axToken),
            "QuietFoldState": QuietFoldState.allCases.map(\.axToken),
            "ImportTileState": ImportTileState.allCases.map(\.axToken),
            "JournalPill": [
                "needs_new_link", "not_paired", "confirm_mark", "sync_paused", "pair_again",
                "offline", "blocked", "waiting_unavailable",
                "connecting", "syncing", "waiting", "ready_to_review",
                "connected", "connected_held",
            ],
            "UploadCoordinator.Status": UploadCoordinator.Status.axTokens,
            "ConnectionTestState": ConnectionTestState.axTokens,
            "PairingFlowState": PairingFlowState.axTokens,
            "PairingFailure": PairingFailure.axTokens,
            "PairingConnectionAXState": PairingConnectionAXState.axTokens,
            "JournalHandoffAXState": JournalHandoffAXState.allCases.map(\.axToken),
            "FreshJournalAXState": FreshJournalAXState.allCases.map(\.axToken),
            "LocalJournalDiscoveryAXState": LocalJournalDiscoveryAXState.allCases.map(\.axToken),
            "JournalWindowAXState": JournalWindowAXState.allCases.map(\.axToken),
            "UpdateActivity": UpdateActivity.axTokens,
            "FrequencyOption": FrequencyOption.allCases.map(\.rawValue),
            "UpdateStatus": UpdateStatus.axTokens,
            "ExcludedAppPickerAvailability": ExcludedAppPickerAvailability.allCases.map(\.axToken),
            "PrivateWindowAccessibilityState": PrivateWindowAccessibilityState.allCases.map(\.axToken),
            "SetupPhase": SetupPhase.allCases.map(\.rawValue),
            "SetupScreenFrameAXState": SetupScreenFrameAXState.allCases.map(\.rawValue),
            "PermissionSourceLiveAXState": PermissionSourceLiveAXState.allCases.map(\.axToken),
            "ObsidianSourceAXState": ObsidianSourceAXState.allCases.map(\.axToken)
        ]
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
        result["BrowserProfileAXState"] = BrowserProfileAXState.allCases.map(\.axToken)
        result["BrowserRepairAXState"] = BrowserRepairAXState.axTokens
        result["BrowserRetiredAXState"] = BrowserRetiredAXState.allCases.map(\.axToken)
        result["BrowserStoreLaunchAXState"] = BrowserStoreLaunchAXState.axTokens
        result["SafariExtensionAXState"] = SafariExtensionAXState.axTokens
        result["BrowserHostRegistrationState"] = BrowserHostRegistrationState.axTokens
#endif
        return result
    }

    static var states: [String: StateBinding] {
        var result: [String: StateBinding] = [
            AXID.Settings.Setup.phase: .enum("SetupPhase"),
            AXID.Settings.Setup.Screen.frame: .enum("SetupScreenFrameAXState"),
            AXID.Menubar.statusIconState: .enum("MenubarIconState"),
            AXID.Menubar.statusIconOverlayState: .enum("MenubarIconOverlayState"),
            AXID.Menubar.statusRowState: .enum("MenubarStatusRowState"),
            AXID.Menubar.journalState: .enum("MenubarStatusRowState"),
            AXID.Journal.Browser.navigationState: .enum("JournalWindowAXState"),
            "settings.sidebar.tab.{tab}.state": .enum("SidebarBadgeState"),
            "settings.deck.tile.{source}.state": .enum("DeckStateWord"),
            AXID.Deck.importTileState: .enum("ImportTileState"),
            AXID.Deck.quietFoldState: .enum("QuietFoldState"),
            AXID.Deck.pillState: .enum("JournalPill"),
            AXID.Deck.shelfButtonState: .enum("SidebarBadgeState"),
            AXID.Settings.Sources.obsidianState: .enum("ObsidianSourceAXState"),
            AXID.Settings.Permissions.screenRecordingState: .enum("AXPermissionState"),
            AXID.Settings.Permissions.screenRecordingRestartPending: .freeform,
            AXID.Settings.Permissions.screenRecordingLiveState: .enum("PermissionSourceLiveAXState"),
            AXID.Settings.Permissions.microphoneState: .enum("AXPermissionState"),
            AXID.Settings.Permissions.microphoneLiveState: .enum("PermissionSourceLiveAXState"),
            AXID.Settings.Observer.notificationDeniedState: .freeform,
            AXID.Settings.Observer.storageUsedState: .numeric,
            AXID.Settings.Privacy.excludedAppsPickerState: .enum("ExcludedAppPickerAvailability"),
            AXID.Settings.Privacy.privateBrowsingAccessibilityState: .enum("PrivateWindowAccessibilityState"),
            AXID.Settings.Service.journalNameState: .freeform,
            AXID.Settings.Service.journalMarkState: .freeform,
            AXID.Settings.Service.journalConnectionState: .enum("PairingConnectionAXState"),
            AXID.Settings.Service.journalHandoffState: .enum("JournalHandoffAXState"),
            AXID.Settings.Service.localJournalDiscoveryState: .enum("LocalJournalDiscoveryAXState"),
            AXID.Settings.Service.localJournalDiscoveryPathState: .freeform,
            AXID.Settings.Service.createJournalState: .enum("FreshJournalAXState"),
            AXID.Settings.Service.externalConnectionTestState: .enum("ConnectionTestState"),
            AXID.Settings.Service.pairingFlowState: .enum("PairingFlowState"),
            AXID.Settings.Service.pairingFailureState: .enum("PairingFailure"),
            AXID.Settings.Microphones.gainState: .numeric,
            AXID.Settings.Status.healthSummary: .freeform,
            AXID.Settings.Status.observingState: .enum("SettingsObservationAXState"),
            AXID.Settings.Status.nextSegmentSeconds: .numeric,
            AXID.Settings.Status.setupVerdictState: .enum("SetupGroupVerdictAXState"),
            AXID.Settings.Status.setupSolAppState: .enum("SetupCheckRowAXState"),
            AXID.Settings.Status.setupJournalAppState: .enum("SetupCheckRowAXState"),
            AXID.Settings.Status.setupJournalLinkState: .enum("SetupCheckRowAXState"),
            AXID.Settings.Status.setupScreenRecordingState: .enum("SetupCheckRowAXState"),
            AXID.Settings.Status.setupMicrophoneState: .enum("SetupCheckRowAXState"),
            AXID.Settings.Status.setupLastDeliveryState: .enum("LastJournalDeliveryAXState"),
            AXID.Settings.Status.setupLastDeliveryTimestamp: .numeric,
            AXID.Settings.Status.setupAboutState: .freeform,
            AXID.Settings.Status.uploadJournalState: .freeform,
            AXID.Settings.Status.uploadState: .enum("UploadCoordinator.Status"),
            AXID.Settings.Status.uploadChecked: .numeric,
            AXID.Settings.Status.uploadTotal: .numeric,
            AXID.Settings.Status.uploadPending: .numeric,
            AXID.Settings.Status.lastDeliveryState: .enum("LastJournalDeliveryAXState"),
            AXID.Settings.Status.lastDeliveryTimestamp: .numeric,
            AXID.Settings.Status.lastErrorState: .freeform,
            AXID.Settings.Help.diagnosticsCopyResultState: .enum("DiagnosticCopyAXState"),
            AXID.Settings.Help.diagnosticsScreenRecordingState: .enum("AXPermissionState"),
            AXID.Settings.Help.diagnosticsMicrophoneState: .enum("AXPermissionState"),
            AXID.Settings.Help.diagnosticsCaptureState: .enum("DiagnosticCaptureAXState"),
            AXID.Settings.Help.diagnosticsLastDeliveryState: .enum("LastJournalDeliveryAXState"),
            AXID.Settings.Help.diagnosticsLastDeliveryTimestamp: .numeric,
            AXID.Settings.Help.diagnosticsLastJournalConnectionState: .enum("LastJournalContactAXState"),
            AXID.Settings.Help.diagnosticsLastJournalConnectionTimestamp: .numeric,
            AXID.Settings.Help.aboutState: .freeform,
            AXID.Settings.Help.logExportState: .enum("LogExportAXState"),
            AXID.Settings.Help.logExportFailureReason: .freeform,
            UpdatesAXID.statusState: .enum("UpdateStatus"),
            UpdatesAXID.checkState: .freeform,
            UpdatesAXID.downloadState: .freeform,
            UpdatesAXID.retryState: .freeform,
            UpdatesAXID.checkAgainState: .freeform,
            UpdatesAXID.downloadProgress: .numeric,
            UpdatesAXID.extractProgress: .numeric,
            UpdatesAXID.deferredInstallState: .freeform,
            UpdatesAXID.frequencyState: .enum("FrequencyOption"),
            // updates.debug.state is a DEBUG picker control, not a product state-value companion.
            UpdatesAXID.debugStatePicker: .freeform,
            AXID.About.aboutState: .freeform,
            AXID.About.aboutCopyFeedback: .freeform
        ]
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
        for id in [AXID.Settings.Sources.browserChrome, AXID.Settings.Sources.browserEdge, AXID.Settings.Sources.browserFirefox,
                   AXID.Settings.Sources.browserSafari] {
            result[id] = .enum("BrowserProfileAXState")
        }
        result[AXID.Settings.Sources.browserSafariSettings] = .enum("SafariExtensionAXState")
        result[AXID.Settings.Sources.browserRepair] = .enum("BrowserRepairAXState")
        result[AXID.Settings.Sources.browserWaitingState] = .enum("BrowserRetiredAXState")
        for id in [AXID.Settings.Sources.browserStoreChrome, AXID.Settings.Sources.browserStoreEdge, AXID.Settings.Sources.browserStoreFirefox] {
            result[id] = .enum("BrowserStoreLaunchAXState")
        }
#endif
        return result
    }

    static var requiredStateKeys: Set<String> {
        var keys = Set(
            enumerableIDs
                .filter { $0.hasSuffix(".state") }
                .map(stateKey(for:))
        )
        keys.insert(AXID.Settings.Help.logExportFailureReason)
        keys.formUnion([AXID.Settings.Setup.phase, AXID.Settings.Setup.Screen.frame])
#if SOLSTONE_BROWSER_INTAKE_PREVIEW
        keys.formUnion([
            AXID.Settings.Sources.browserChrome, AXID.Settings.Sources.browserEdge,
            AXID.Settings.Sources.browserFirefox, AXID.Settings.Sources.browserRepair,
            AXID.Settings.Sources.browserWaitingState,
            AXID.Settings.Sources.browserStoreChrome, AXID.Settings.Sources.browserStoreEdge,
            AXID.Settings.Sources.browserStoreFirefox,
            AXID.Settings.Sources.browserSafari, AXID.Settings.Sources.browserSafariSettings
        ])
#endif
        return keys
    }

    static func stateKey(for id: String) -> String {
        if id.hasPrefix("settings.sidebar.tab."), id.hasSuffix(".state") {
            return "settings.sidebar.tab.{tab}.state"
        }
        if id.hasPrefix("settings.deck.tile."), id.hasSuffix(".state") {
            return "settings.deck.tile.{source}.state"
        }
        return id
    }

    static func generate() -> String {
        let contract = Contract(
            generated: generatedMarker,
            version: 1,
            grammar: Grammar(identifier: idPattern, token: tokenPattern),
            surfaces: ["about", "journal", "menubar", "settings", "updates"],
            vocabularies: vocabularies,
            identifiers: IdentifierSet(
                staticIDs: staticIDs.sorted(),
                parameterized: parameterizedTemplates
            ),
            states: states
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try! encoder.encode(contract)
        return String(data: data, encoding: .utf8)! + "\n"
    }
}

struct ParameterizedIdentifier: Codable, Equatable {
    let template: String
    let key: String
    let expansions: [String]?
    let runtime: Bool?

    init(template: String, key: String, expansions: [String]) {
        self.template = template
        self.key = key
        self.expansions = expansions
        self.runtime = nil
    }

    init(template: String, key: String, runtime: Bool) {
        self.template = template
        self.key = key
        self.expansions = nil
        self.runtime = runtime
    }
}

struct StateBinding: Codable, Equatable {
    enum Kind: String, Codable {
        case `enum`
        case numeric
        case freeform
    }

    let kind: Kind
    let vocabulary: String?

    static func `enum`(_ vocabulary: String) -> StateBinding {
        StateBinding(kind: .enum, vocabulary: vocabulary)
    }

    static let numeric = StateBinding(kind: .numeric, vocabulary: nil)
    static let freeform = StateBinding(kind: .freeform, vocabulary: nil)
}

private struct Contract: Codable {
    let generated: String
    let version: Int
    let grammar: Grammar
    let surfaces: [String]
    let vocabularies: [String: [String]]
    let identifiers: IdentifierSet
    let states: [String: StateBinding]

    enum CodingKeys: String, CodingKey {
        case generated = "_generated"
        case version
        case grammar
        case surfaces
        case vocabularies
        case identifiers
        case states
    }
}

private struct Grammar: Codable {
    let identifier: String
    let token: String
}

private struct IdentifierSet: Codable {
    let staticIDs: [String]
    let parameterized: [ParameterizedIdentifier]

    enum CodingKeys: String, CodingKey {
        case staticIDs = "static"
        case parameterized
    }
}
