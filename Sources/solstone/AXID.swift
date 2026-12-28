// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation

enum AXID {
    enum Deck {
        static func tile(_ source: DeckSource) -> String { "settings.deck.tile.\(source.rawValue)" }
        static func tileState(_ source: DeckSource) -> String { "settings.deck.tile.\(source.rawValue).state" }
        static func tileSwitch(_ source: DeckSource) -> String { "settings.deck.tile.\(source.rawValue).switch" }
        static func pageSwitch(_ source: DeckSource) -> String { "settings.deck.tile.\(source.rawValue).switch.page" }
        static func page(_ source: DeckSource) -> String { "settings.deck.page.\(source.rawValue)" }
        /// The status pill keeps the id the status pane's sidebar row had.
        static let pill = "settings.sidebar.tab.status"
        static let pillState = "settings.deck.pill.state"
        static let pause = "settings.deck.pause"
        static let resume = "settings.deck.resume"
        static let pausedLine = "settings.deck.paused"
        static let journalPill = "settings.deck.journal"
        static let addMore = "settings.deck.addMore"
        static let addMorePane = "settings.deck.addMore.pane"
        static let addMoreSearch = "settings.deck.addMore.search"
        static let addMoreSearchClear = "settings.deck.addMore.search.clear"
        static let addMoreImportFile = "settings.deck.addMore.importFile"
        static let addMoreBrowseAll = "settings.deck.addMore.browseAll"
        static let addMoreOpenJournalSources = "settings.deck.addMore.openJournalSources"
        static let quietFoldToggle = "settings.deck.quietFold"
        static let quietFoldState = "settings.deck.quietFold.state"
        static let obsidianDiscoveryCard = "settings.deck.discovery.obsidian"
        static let obsidianDiscoveryTurnOn = "settings.deck.discovery.obsidian.turnOn"
        static let obsidianDiscoveryDismiss = "settings.deck.discovery.obsidian.dismiss"
        static let paneClose = "settings.deck.pane.close"
        static let paneBack = "settings.deck.pane.back"
        static let shelfButton = "settings.deck.shelf"
        static let shelfButtonState = "settings.deck.shelf.state"
        static let statusPane = "settings.deck.status"
        static let statusLead = "settings.deck.status.lead"
        static let unwrittenList = "settings.deck.status.unwritten"
        static let importTile = "settings.deck.import"
        static let importTileState = "settings.deck.import.state"
        static let importPage = "settings.deck.import.page"
        static let importChoose = "settings.deck.import.choose"
        static let importMore = "settings.deck.import.more"
        static let importAppleNotes = "settings.deck.import.appleNotes"
        static let importAppleNotesButton = "settings.deck.import.appleNotes.button"
        static let importAppleNotesAgain = "settings.deck.import.appleNotes.again"
        static let importAppleNotesSettings = "settings.deck.import.appleNotes.settings"
        static let importReviewSection = "settings.deck.import.review"
        static let importRecent = "settings.deck.import.recent"
        static let importAllHistory = "settings.deck.import.allHistory"
        static let importIntake = "settings.deck.import.intake"
        static let importDiscovery = "settings.deck.import.discovery"
        static let importDiscoveryCheckDefault = "settings.deck.import.discovery.checkDefault"
        static let importDiscoveryChooseFolder = "settings.deck.import.discovery.chooseFolder"
        static let importDiscoveryConfirm = "settings.deck.import.discovery.confirm"
        static let importDiscoveryLeave = "settings.deck.import.discovery.leave"
        static let importDiscoveryOpenSettings = "settings.deck.import.discovery.openSettings"
        static let importStatusRow = "settings.deck.status.import"
        /// One held import. Its id is a lowercase UUID, so the part starts with a letter.
        static func importItem(_ id: String) -> String { "settings.deck.import.item.i\(id)" }
        static func importDiscoveryRow(_ id: String) -> String {
            "settings.deck.import.discovery.row.\(sanitizedSegment(id, prefix: "r"))"
        }
        static func importJournalReview(_ id: String) -> String {
            "settings.deck.import.journalReview.\(sanitizedSegment(id, prefix: "r"))"
        }
        static func quietRow(_ source: DeckSource) -> String { "settings.deck.quietFold.\(source.rawValue)" }
        /// A pinned tile on home. Kept apart from the sources' `settings.deck.tile.*` ids, whose
        /// `.state` companions carry a source's state word.
        static func homeTile(_ id: String) -> String { "settings.deck.pinned.\(sanitizedSegment(id, prefix: "t"))" }
        static func addMoreLocal(_ source: DeckSource) -> String { "settings.deck.addMore.local.\(source.rawValue)" }
        static func addMoreLocalSwitch(_ source: DeckSource) -> String { "settings.deck.addMore.local.\(source.rawValue).switch" }
        static func addMoreSync(_ slug: String) -> String {
            "settings.deck.addMore.sync.\(sanitizedSegment(slug, prefix: "s"))"
        }
        static func addMoreImporter(_ slug: String) -> String {
            "settings.deck.addMore.importer.\(sanitizedSegment(slug, prefix: "s"))"
        }
        static func addMoreOtherDevice(_ slug: String) -> String {
            "settings.deck.addMore.other.\(sanitizedSegment(slug, prefix: "s"))"
        }
        /// Normalizes a runtime slug/ID to match `AXContract.idPattern` (`[a-z][a-zA-Z0-9-]*`).
        private static func sanitizedSegment(_ raw: String, prefix: String) -> String {
            var scalars = String.UnicodeScalarView()
            for scalar in raw.unicodeScalars {
                let v = scalar.value
                let isAlphaNum = (v >= 0x61 && v <= 0x7A)
                    || (v >= 0x41 && v <= 0x5A)
                    || (v >= 0x30 && v <= 0x39)
                    || v == 0x2D
                if isAlphaNum {
                    scalars.append(scalar)
                } else {
                    scalars.append("-")
                }
            }
            let cleaned = String(scalars).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            return cleaned.isEmpty ? prefix : "\(prefix)\(cleaned)"
        }
        /// One declined segment's row. Each part starts with a letter and holds no `_`, per the id grammar.
        static func unwrittenRow(_ day: String, _ segment: String) -> String {
            "settings.deck.status.unwritten.d\(day).s\(segment.replacingOccurrences(of: "_", with: "-"))"
        }
        static func unwrittenRemove(_ day: String, _ segment: String) -> String { unwrittenRow(day, segment) + ".remove" }
    }

    enum Menubar {
        static let terminal = "menubar.terminal"
        static let audioHealthNote = "menubar.audio.health"
        static let statusIconState = "menubar.status.icon.state"
        static let statusIconOverlayState = "menubar.status.icon.overlay.state"
        static let statusRowState = "menubar.status.row.state"
        static let permissionsButton = "menubar.status.permissions"
        static let errorButton = "menubar.status.error"
        static let journalState = "menubar.status.journal.state"
        static let journalMigrationNeededButton = "menubar.status.journalMigrationNeeded"
        static let localOnlyButton = "menubar.status.localOnly"
        static let offlineButton = "menubar.status.offline"
        static let journalMarkHeldButton = "menubar.status.journalMarkHeld"

        static func unknownJournal(_ site: String) -> String {
            "menubar.status.unknownJournal.\(site)"
        }

        static let pauseMenu = "menubar.pause.menu"
        static let pauseFifteenMinutes = "menubar.pause.fifteenMinutes"
        static let pauseThirtyMinutes = "menubar.pause.thirtyMinutes"
        static let pauseOneHour = "menubar.pause.oneHour"
        static let pauseIndefinite = "menubar.pause.indefinite"
        static let resumeButton = "menubar.pause.resume"
        static let openJournalButton = "menubar.navigation.openJournal"
        static let settingsButton = "menubar.navigation.settings"
        static let aboutButton = "menubar.navigation.about"
        static let updateNotice = "menubar.navigation.update"
        static let checkForUpdates = "menubar.navigation.checkForUpdates"
        static let quitButton = "menubar.app.quit"
        static let browsers = "menubar.navigation.browsers"
        static let shortcutUnavailable = "menubar.shortcut.unavailable"
        static let screenIntake = "menubar.screen.intake"
        static let safariKeptOut = "menubar.websites.safariKeptOut"
        static let siteScreenHeld = "menubar.websites.screenHeld"
    }

    enum Journal {
        enum Browser {
            static let webView = "journal.browser.webView"
            static let navigationState = "journal.browser.navigation.state"
            static let retry = "journal.browser.retry"
            static let openSettings = "journal.browser.openSettings"
            static let connectJournal = "journal.browser.connectJournal"
            static let confirmMark = "journal.browser.confirmMark"
            static let socialJoinHeld = "journal.browser.socialJoinHeld"
            static let socialJoinTryAgain = "journal.browser.socialJoin.tryAgain"
            static let socialJoinOpenJournal = "journal.browser.socialJoin.openJournal"
            static let socialJoinDiscard = "journal.browser.socialJoin.discard"
            static let socialJoinStatus = "journal.browser.socialJoin.status"
        }
    }

    enum Settings {
        static let configSaveError = "settings.configSave.error"
        static let journalAppDownload = "settings.journalApp.download"

        enum Setup {
            static let phase = "settings.setup.phase"

            enum Microphone {
                static let turnOn = "settings.setup.microphone.turnOn"
                static let notNow = "settings.setup.microphone.notNow"
                static let `continue` = "settings.setup.microphone.continue"
            }

            enum Screen {
                static let turnOn = "settings.setup.screen.turnOn"
                static let notNow = "settings.setup.screen.notNow"
                static let `continue` = "settings.setup.screen.continue"
                static let frame = "settings.setup.screen.frame"
            }

            enum Connection {
                static let retry = "settings.setup.connection.retry"
                static let openJournal = "settings.setup.connection.openJournal"
                static let loginItem = "settings.setup.connection.loginItem"
            }

            enum Journal {
                static let `continue` = "settings.setup.journal.continue"
                static let retry = "settings.setup.journal.retry"
                static let replay = "settings.setup.journal.replay"
                static let create = "settings.setup.journal.create"
            }
        }

        enum Sidebar {
            static func tab(_ tab: SettingsView.Tab) -> String {
                "settings.sidebar.tab.\(tab.rawValue)"
            }

            static func tabState(_ tab: SettingsView.Tab) -> String {
                "settings.sidebar.tab.\(tab.rawValue).state"
            }

            static func row(_ row: ShelfRow) -> String {
                "settings.sidebar.tab.\(row.rawValue)"
            }

            static func rowState(_ row: ShelfRow) -> String {
                "settings.sidebar.tab.\(row.rawValue).state"
            }
        }

        enum Sources {
            static let sourceStatus = "settings.sources.status"
            static let screenCaptureEnabled = "settings.sources.screenCapture.enabled"
            static let microphoneCaptureEnabled = "settings.sources.microphoneCapture.enabled"
            static let browserIntakeEnabled = "settings.sources.browserIntake.enabled"
            static let terminalEnabled = "settings.sources.terminal.enabled"
            static let terminalStatus = "settings.sources.terminal.status"
            static let activityAccessibility = "settings.sources.activity.accessibility"
            static let activityAccessibilityOff = "settings.sources.activity.accessibility.off"
            static let activityAccessibilityOpenSettings = "settings.sources.activity.accessibility.openSettings"
            static let browsersGroup = "settings.sources.browsers.group"
            static let browserChrome = "settings.sources.browsers.chrome"
            static let browserEdge = "settings.sources.browsers.edge"
            static let browserFirefox = "settings.sources.browsers.firefox"
            static let browserSafari = "settings.sources.browsers.safari"
            static let browserSafariSettings = "settings.sources.browsers.safari.settings"
            static let browserRepair = "settings.sources.browsers.repair"
            static let browserStoreChrome = "settings.sources.browsers.store.chrome"
            static let browserStoreEdge = "settings.sources.browsers.store.edge"
            static let browserStoreFirefox = "settings.sources.browsers.store.firefox"
            static let browserWaitingState = "settings.sources.browsers.waiting"
            static let browserWaitingDiscard = "settings.sources.browsers.waiting.discard"
            static let browserWaitingConfirm = "settings.sources.browsers.waiting.confirm"
            static let browserWaitingCancel = "settings.sources.browsers.waiting.cancel"
            static let browserWaitingFailure = "settings.sources.browsers.waiting.failure"
            static let segments = "settings.sources.segments"
            static let obsidianState = "settings.sources.obsidian.state"
            static let obsidianStatus = "settings.sources.obsidian.status"
            static let obsidianFoundVault = "settings.sources.obsidian.foundVault"
            static let obsidianChooseFolder = "settings.sources.obsidian.chooseFolder"
            static let obsidianRefusal = "settings.sources.obsidian.refusal"
            static let obsidianAlreadySynced = "settings.sources.obsidian.alreadySynced"
            static let obsidianContinue = "settings.sources.obsidian.continue"
            static let obsidianCancel = "settings.sources.obsidian.cancel"
            static let obsidianTurnOff = "settings.sources.obsidian.turnOff"
            static let obsidianAttention = "settings.sources.obsidian.attention"
            static let obsidianLastChecked = "settings.sources.obsidian.lastChecked"
            static let obsidianWaiting = "settings.sources.obsidian.waiting"
            static let obsidianProgress = "settings.sources.obsidian.progress"
            static let obsidianNotOnDevice = "settings.sources.obsidian.notOnDevice"
            static let obsidianTooLarge = "settings.sources.obsidian.tooLarge"
            static let screenshotsAllow = "settings.sources.screenshots.allow"
            static let screenshotsOpenSettings = "settings.sources.screenshots.openSettings"
            static let screenshotsChooseFolder = "settings.sources.screenshots.chooseFolder"
            static let screenshotsSpan = "settings.sources.screenshots.span"
            static let screenshotsConfirm = "settings.sources.screenshots.confirm"
            static let screenshotsRetry = "settings.sources.screenshots.retry"
            static let screenshotsResume = "settings.sources.screenshots.resume"
            static let screenshotsProgress = "settings.sources.screenshots.progress"
            static let screenshotsRefused = "settings.sources.screenshots.refused"
            static let screenshotsUnreadable = "settings.sources.screenshots.unreadable"
            static let screenshotsDetail = "settings.sources.screenshots.detail"
            static let screenshotsWaiting = "settings.sources.screenshots.waiting"
            static let screenshotsLastChecked = "settings.sources.screenshots.lastChecked"
            static let screenshotsFolder = "settings.sources.screenshots.folder"
            static let photosReason = "settings.sources.photos.reason"
            static let photosTurnOn = "settings.sources.photos.turnOn"
            static let photosTurnOff = "settings.sources.photos.turnOff"
            static let photosTurnOffConfirm = "settings.sources.photos.turnOff.confirm"
            static let photosScan = "settings.sources.photos.scan"
            static let photosChoose = "settings.sources.photos.choose"
            static let photosOpenJournal = "settings.sources.photos.openJournal"
            static let photosOpenSettings = "settings.sources.photos.openSettings"
            static let photosCheckNow = "settings.sources.photos.checkNow"
            static let photosCheckUpdates = "settings.sources.photos.checkUpdates"
            static let photosResume = "settings.sources.photos.resume"
            static let photosLastChecked = "settings.sources.photos.lastChecked"
            static let foldersList = "settings.sources.folders.list"
            static let foldersAdd = "settings.sources.folders.add"
            static let foldersBack = "settings.sources.folders.back"
            static let foldersSwitch = "settings.sources.folders.switch"
            static let foldersPause = "settings.sources.folders.pause"
            static let foldersResume = "settings.sources.folders.resume"
            static let foldersOpenSettings = "settings.sources.folders.openSettings"
            static let foldersKinds = "settings.sources.folders.kinds"
            static let foldersFacet = "settings.sources.folders.facet"
            static let foldersSpan = "settings.sources.folders.span"
            static let foldersPreview = "settings.sources.folders.preview"
            static let foldersPreviewCloud = "settings.sources.folders.preview.cloud"
            static let foldersCloudToggle = "settings.sources.folders.cloud.toggle"
            static let foldersCloudStatus = "settings.sources.folders.cloud.status"
            static let foldersCloudConfirm = "settings.sources.folders.cloud.confirm"
            static let foldersSoftwareSection = "settings.sources.folders.software.section"
            static let foldersSoftwareToggle = "settings.sources.folders.software.toggle"
            static let foldersSoftwareShowAll = "settings.sources.folders.software.showAll"
            static let foldersSoftwareConfirm = "settings.sources.folders.software.confirm"
            static let foldersConfirm = "settings.sources.folders.confirm"
            static let foldersProgress = "settings.sources.folders.progress"
            static let foldersBringInOlder = "settings.sources.folders.bringInOlder"
            static let foldersOverlapNotice = "settings.sources.folders.overlapNotice"
            static let agentSessionsKeepOn = "settings.sources.agentSessions.keepOn"
            static let agentSessionsImportOnce = "settings.sources.agentSessions.importOnce"
            static let agentSessionsTurnOff = "settings.sources.agentSessions.turnOff"
            static let agentSessionsRetry = "settings.sources.agentSessions.retry"
            static let agentSessionsWarning = "settings.sources.agentSessions.warning"
            static let agentSessionsTrouble = "settings.sources.agentSessions.trouble"
            static let agentSessionsProgress = "settings.sources.agentSessions.progress"
            static let agentSessionsPaused = "settings.sources.agentSessions.paused"
            static let agentSessionsWaiting = "settings.sources.agentSessions.waiting"
            static let foldersOverlapOverride = "settings.sources.folders.overlapOverride"
            static let foldersDetail = "settings.sources.folders.detail"
            static let foldersRemove = "settings.sources.folders.remove"
            static let foldersPhotosSection = "settings.sources.folders.photos.section"
            static let foldersPhotosOptIn = "settings.sources.folders.photos.optIn"
            static let foldersPhotosInterpretation = "settings.sources.folders.photos.interpretation"
            static let foldersPhotosKeepOriginals = "settings.sources.folders.photos.keepOriginals"
            static let foldersPhotosScanOlder = "settings.sources.folders.photos.scanOlder"
            static let foldersPhotosStatus = "settings.sources.folders.photos.status"
            static let foldersPhotosExportNotice = "settings.sources.folders.photos.exportNotice"
            static let foldersPhotosOpenJournal = "settings.sources.folders.photos.openJournal"
        }

        enum Permissions {
            static let screenRecordingState = "settings.permissions.screenRecording.state"
            static let screenRecordingEnable = "settings.permissions.screenRecording.enable"
            static let screenRecordingRestartNow = "settings.permissions.screenRecording.restartNow"
            static let screenRecordingOpenSystemSettings = "settings.permissions.screenRecording.openSystemSettings"
            static let screenRecordingReopen = "settings.permissions.screenRecording.reopen"
            static let screenRecordingRestartPending = "settings.permissions.screenRecording.restartPending.state"
            static let screenRecordingResetHint = "settings.permissions.screenRecording.resetHint"
            static let screenRecordingLiveState = "settings.permissions.screenRecording.live.state"
            static let screenRecordingPause = "settings.permissions.screenRecording.pause"
            static let screenRecordingResume = "settings.permissions.screenRecording.resume"
            static let screenRecordingOpenSources = "settings.permissions.screenRecording.openSources"
            static let screenRecordingCheckStatus = "settings.permissions.screenRecording.checkStatus"
            static let microphoneState = "settings.permissions.microphone.state"
            static let microphoneGrantAccess = "settings.permissions.microphone.grantAccess"
            static let microphoneLiveState = "settings.permissions.microphone.live.state"
            static let microphonePause = "settings.permissions.microphone.pause"
            static let microphoneResume = "settings.permissions.microphone.resume"
            static let microphoneOpenSources = "settings.permissions.microphone.openSources"
            static let microphoneCheckStatus = "settings.permissions.microphone.checkStatus"
            static let systemSettingsOpen = "settings.permissions.systemSettings.open"
            static let nextConnectJournal = "settings.permissions.next.connectJournal"
        }

        enum Observer {
            static let startAtLogin = "settings.observer.general.startAtLogin"
            static let startAtLoginError = "settings.observer.general.startAtLogin.error"
            static let notificationDeniedState = "settings.observer.notifications.denied.state"
            static let storageUsedState = "settings.observer.storage.used.state"
            static let cacheFolderOpen = "settings.observer.storage.cacheFolder.open"
            static let preserveSyncedSegments = "settings.observer.storage.preserveSynced"
            static let preservedFolderOpen = "settings.observer.storage.preservedFolder.open"
            static let shortcut = "settings.observer.general.shortcut"
            static let shortcutSet = "settings.observer.general.shortcut.set"
            static let shortcutClear = "settings.observer.general.shortcut.clear"
            static let shortcutCancel = "settings.observer.general.shortcut.cancel"
            static let shortcutStatus = "settings.observer.general.shortcut.status"
            static let shortcutPermission = "settings.observer.general.shortcut.permission"
        }

        enum Service {
            static let prereqPermissions = "settings.service.prereq.permissions"
            static let journalNameState = "settings.service.journal.name.state"
            static let journalMarkState = "settings.service.journal.mark.state"
            static let journalConnectionState = "settings.service.journal.connection.state"
            static let journalMarkHeld = "settings.service.journal.markHeld"
            static let journalRelink = "settings.service.journal.relink"
            static let journalOpen = "settings.service.journal.open"
            static let localJournalDiscoveryState = "settings.service.localJournal.discovery.state"
            static let localJournalDiscoveryPathState = "settings.service.localJournal.discovery.path.state"
            static let localJournalConfirm = "settings.service.localJournal.confirm"
            static let createJournalThisMac = "settings.service.journal.createThisMac"
            static let createJournalState = "settings.service.journal.create.state"
            static let pairJournalAnotherDevice = "settings.service.journal.pairAnotherDevice"
            static let journalHandoffBanner = "settings.service.journal.handoff.banner"
            static let journalHandoffStart = "settings.service.journal.handoff.start"
            static let journalHandoffState = "settings.service.journal.handoff.state"
            static let externalSetupGuide = "settings.service.external.setupGuide"
            static let externalAddress = "settings.service.external.address"
            static let externalKey = "settings.service.external.key"
            static let externalTestConnection = "settings.service.external.testConnection"
            static let externalConnect = "settings.service.external.connect"
            static let externalConnectionTestState = "settings.service.external.connectionTest.state"
            static let externalViewStatus = "settings.service.external.viewStatus"
            static let pairingLink = "settings.service.pairing.link"
            static let pairingConnect = "settings.service.pairing.connect"
            static let pairingUnpair = "settings.service.pairing.unpair"
            static let pairingRetry = "settings.service.pairing.retry"
            static let pairingSwitchConfirm = "settings.service.pairing.switchConfirm"
            static let pairingSwitchCancel = "settings.service.pairing.switchCancel"
            static let pairingSwitchNotChanged = "settings.service.pairing.switchNotChanged"
            static let unknownJournalList = "settings.service.unknownJournal.list"

            static func unknownJournalRow(_ site: String) -> String {
                "settings.service.unknownJournal.row.\(site)"
            }

            static func unknownJournalExpand(_ site: String) -> String {
                "settings.service.unknownJournal.expand.\(site)"
            }

            static func unknownJournalDetail(_ site: String) -> String {
                "settings.service.unknownJournal.detail.\(site)"
            }

            static func unknownJournalWhatAnswered(_ site: String) -> String {
                "settings.service.unknownJournal.whatAnswered.\(site)"
            }

            static func unknownJournalYourJournal(_ site: String) -> String {
                "settings.service.unknownJournal.yourJournal.\(site)"
            }

            static func unknownJournalPairAgain(_ site: String) -> String {
                "settings.service.unknownJournal.pairAgain.\(site)"
            }

            static let pairingFlowState = "settings.service.pairing.flow.state"
            static let pairingFailureState = "settings.service.pairing.failure.state"
            static let pairingDisconnectConfirm = "settings.service.pairing.disconnectConfirm"
            static let pairingDisconnectCancel = "settings.service.pairing.disconnectCancel"
            static let pairingMarkConfirm = "settings.service.pairing.markConfirm"
            static let pairingMarkMismatch = "settings.service.pairing.markMismatch"
            static let pairingMarkContinueAnyway = "settings.service.pairing.markContinueAnyway"
            static let pairingMarkCancelPairing = "settings.service.pairing.markCancelPairing"
            static let migrationChoiceRow = "settings.service.migration.choice.row"
            static let migrationChoiceDefer = "settings.service.migration.choice.defer"
            static let migrationDecisionCheck = "settings.service.migration.decision.check"
            static let migrationReplacementOffer = "settings.service.migration.replacement.offer"
            static let migrationKeepBoth = "settings.service.migration.replacement.keepBoth"
            static let migrationChooseDevice = "settings.service.migration.replacement.chooseDevice"
            static let migrationPicker = "settings.service.migration.replacement.picker"
            static let migrationReplacementConfirm = "settings.service.migration.replacement.confirm"
            static let pairingMismatchFreshLink = "settings.service.pairing.mismatchFreshLink"
            static let pairingMismatchSupport = "settings.service.pairing.mismatchSupport"
            static let nextCheckStatus = "settings.service.next.checkStatus"
        }

        enum Microphones {
            static let priorityList = "settings.microphones.priority.list"
            static let gainPicker = "settings.microphones.gain.picker"
            static let gainState = "settings.microphones.gain.state"
            static let silenceMusic = "settings.microphones.audioProcessing.silenceMusic"
            static let empty = "settings.microphones.empty"
            static let emptyPermissions = "settings.microphones.empty.permissions"
            static let emptySound = "settings.microphones.empty.sound"

            static func device(_ uid: String) -> String {
                "settings.microphones.priority.device.\(uid)"
            }

            static func deviceToggle(_ uid: String) -> String {
                "settings.microphones.priority.toggle.\(uid)"
            }

            static func deviceRemove(_ uid: String) -> String {
                "settings.microphones.priority.remove.\(uid)"
            }

            static func inputChoice(_ uid: String) -> String {
                "settings.microphones.priority.input.\(uid)"
            }

            static func inputRetry(_ uid: String) -> String {
                "settings.microphones.priority.inputRetry.\(uid)"
            }
        }

        enum Privacy {
            static let excludedAppsList = "settings.privacy.excludedApps.list"
            static let excludedAppsPicker = "settings.privacy.excludedApps.picker"
            static let excludedAppsPickerState = "settings.privacy.excludedApps.picker.state"
            static let excludedAppField = "settings.privacy.excludedApps.field"
            static let excludedAppAdd = "settings.privacy.excludedApps.add"
            static let titlePatternsList = "settings.privacy.titlePatterns.list"
            static let titlePatternField = "settings.privacy.titlePatterns.field"
            static let titlePatternAdd = "settings.privacy.titlePatterns.add"
            static let privateBrowsing = "settings.privacy.privateBrowsing.exclude"
            static let privateBrowsingAccessibility = "settings.privacy.privateBrowsing.accessibility"
            static let privateBrowsingAccessibilityState = "settings.privacy.privateBrowsing.accessibility.state"
            static let privateBrowsingAccessibilityOpenSettings = "settings.privacy.privateBrowsing.accessibility.openSettings"
            static let privateBrowsingAccessibilityReopen = "settings.privacy.privateBrowsing.accessibility.reopen"

            static let protectedVideo = "settings.privacy.protectedVideo.pause"
            static let protectedVideoPatternsList = "settings.privacy.protectedVideo.patterns.list"
            static let protectedVideoPatternField = "settings.privacy.protectedVideo.patterns.field"
            static let protectedVideoPatternAdd = "settings.privacy.protectedVideo.patterns.add"

            static let websitesList = "settings.privacy.websites.list"
            static let websiteField = "settings.privacy.websites.field"
            static let websiteAdd = "settings.privacy.websites.add"
            static let websiteFieldError = "settings.privacy.websites.field.error"
            static let websiteAccessibilityCaution = "settings.privacy.websites.accessibilityCaution"
            static let websiteAllowAccessibility = "settings.privacy.websites.allowAccessibility"
            static let websiteBrowserCaution = "settings.privacy.websites.browserCaution"
            static let websiteBrowserOpenSettings = "settings.privacy.websites.browserOpenSettings"
            static let websiteLimits = "settings.privacy.websites.limits"

            static func excludedApp(_ value: String) -> String {
                "settings.privacy.excludedApps.app.\(value)"
            }

            static func excludedAppRemove(_ value: String) -> String {
                "settings.privacy.excludedApps.remove.\(value)"
            }

            static func titlePattern(_ value: String) -> String {
                "settings.privacy.titlePatterns.pattern.\(value)"
            }

            static func titlePatternRemove(_ value: String) -> String {
                "settings.privacy.titlePatterns.remove.\(value)"
            }

            static func websiteSite(_ value: String) -> String {
                "settings.privacy.websites.site.\(value)"
            }

            static func websiteRemove(_ value: String) -> String {
                "settings.privacy.websites.remove.\(value)"
            }

            static func protectedVideoPattern(_ value: String) -> String {
                "settings.privacy.protectedVideo.patterns.pattern.\(value)"
            }

            static func protectedVideoPatternRemove(_ value: String) -> String {
                "settings.privacy.protectedVideo.patterns.remove.\(value)"
            }
        }

        enum Status {
            static let healthSummary = "settings.status.health.summary.state"
            static let healthSummaryAction = "settings.status.health.summary.action"
            static let screenIntake = "settings.status.screen.intake"
            static let observingState = "settings.status.observing.state"
            static let nextSegmentSeconds = "settings.status.observing.nextSegment.state"
            static let tryAgain = "settings.status.tryAgain"
            static let setupVerdictState = "settings.status.setup.verdict.state"
            static let setupSolAppState = "settings.status.setup.solApp.state"
            static let setupSolAppAction = "settings.status.setup.solApp.action"
            static let setupJournalAppState = "settings.status.setup.journalApp.state"
            static let setupJournalAppAction = "settings.status.setup.journalApp.action"
            static let setupJournalLinkState = "settings.status.setup.journalLink.state"
            static let setupJournalLinkAction = "settings.status.setup.journalLink.action"
            static let setupScreenRecordingState = "settings.status.setup.screenRecording.state"
            static let setupScreenRecordingAction = "settings.status.setup.screenRecording.action"
            static let setupMicrophoneState = "settings.status.setup.microphone.state"
            static let setupMicrophoneAction = "settings.status.setup.microphone.action"
            static let setupLastDeliveryState = "settings.status.setup.lastDelivery.state"
            static let setupLastDeliveryTimestamp = "settings.status.setup.lastDelivery.timestamp.state"
            static let setupManageJournal = "settings.status.setup.manageJournal"
            static let setupAboutState = "settings.status.setup.about.state"
            static let uploadJournalState = "settings.status.upload.journal.state"
            static let uploadState = "settings.status.upload.state"
            static let uploadChecked = "settings.status.upload.checked.state"
            static let uploadTotal = "settings.status.upload.total.state"
            static let uploadPending = "settings.status.upload.pending.state"
            static let pauseSync = "settings.status.upload.pauseSync"
            static let lastDeliveryState = "settings.status.upload.lastDelivery.state"
            static let lastDeliveryTimestamp = "settings.status.upload.lastDelivery.timestamp.state"
            static let lastErrorState = "settings.status.upload.lastError.state"
            static let resyncAll = "settings.status.upload.resyncAll"
            static let storageSettings = "settings.status.storage.settings"
            static let debugOneMinuteSegments = "settings.status.debug.oneMinuteSegments"
        }

        enum Help {
            static let browserFootnote = "settings.help.browserFootnote"
            static let agentInstructions = "settings.help.agentInstructions"
            static let copyAgentInstructions = "settings.help.agentInstructions.copy"
            static let diagnosticsDisclosure = "settings.help.diagnostics.disclosure"
            static let diagnosticsPreview = "settings.help.diagnostics.preview"
            static let diagnosticsCopy = "settings.help.diagnostics.copy"
            static let diagnosticsCopyResultState = "settings.help.diagnostics.copyResult.state"
            static let diagnosticsAppVersionRow = "settings.help.diagnostics.appVersion.row"
            static let diagnosticsScreenRecordingRow = "settings.help.diagnostics.screenRecording.row"
            static let diagnosticsScreenRecordingState = "settings.help.diagnostics.screenRecording.state"
            static let diagnosticsMicrophoneRow = "settings.help.diagnostics.microphone.row"
            static let diagnosticsMicrophoneState = "settings.help.diagnostics.microphone.state"
            static let diagnosticsCaptureRow = "settings.help.diagnostics.screenAndAudio.row"
            static let diagnosticsCaptureState = "settings.help.diagnostics.screenAndAudio.state"
            static let diagnosticsLastDeliveryRow = "settings.help.diagnostics.lastDelivery.row"
            static let diagnosticsLastDeliveryState = "settings.help.diagnostics.lastDelivery.state"
            static let diagnosticsLastDeliveryTimestamp = "settings.help.diagnostics.lastDelivery.timestamp.state"
            static let diagnosticsLastJournalConnectionRow = "settings.help.diagnostics.lastJournalConnection.row"
            static let diagnosticsLastJournalConnectionState = "settings.help.diagnostics.lastJournalConnection.state"
            static let diagnosticsLastJournalConnectionTimestamp = "settings.help.diagnostics.lastJournalConnection.timestamp.state"
            static let diagnosticsIngestReasonRow = "settings.help.diagnostics.ingestReason.row"
            static let diagnosticsIngestRouteRow = "settings.help.diagnostics.ingestRoute.row"
            static let diagnosticsJournalLinkRow = "settings.help.diagnostics.journalLink.row"
            static let diagnosticsRecentStateCodesRow = "settings.help.diagnostics.recentStateCodes.row"
            static let diagnosticsLocalCapturesRow = "settings.help.diagnostics.localCaptures.row"
            static let diagnosticsJournalAddressesRow = "settings.help.diagnostics.journalAddresses.row"
            static let diagnosticsRelayRow = "settings.help.diagnostics.relay.row"
            static let diagnosticsAddressesTriedRow = "settings.help.diagnostics.addressesTried.row"
            static let diagnosticsConnectedThroughRow = "settings.help.diagnostics.connectedThrough.row"
            static let diagnosticsBrowserPagesRow = "settings.help.diagnostics.browserPages.row"
            static let diagnosticsBrowsersSeenRow = "settings.help.diagnostics.browsersSeen.row"
            static let diagnosticsBrowserSetupRow = "settings.help.diagnostics.browserSetup.row"
            static let iconStateRecording = "settings.help.iconState.recording"
            static let iconStateOffline = "settings.help.iconState.offline"
            static let iconStatePaused = "settings.help.iconState.paused"
            static let iconStateError = "settings.help.iconState.error"
            static let iconStateConnecting = "settings.help.iconState.connecting"
            static let iconStateAttention = "settings.help.iconState.attention"
            static let supportSite = "settings.help.support.site"
            static let supportEmail = "settings.help.support.email"
            static let aboutState = "settings.help.about.state"
            static let logExport = "settings.help.log.export"
            static let logExportPreview = "settings.help.log.export.preview"
            static let logExportSave = "settings.help.log.export.save"
            static let logExportState = "settings.help.log.export.state"
            static let logExportFailureReason = "settings.help.log.export.failure-reason"
        }
    }

    enum About {
        static let logo = "about.identity.logo"
        static let title = "about.identity.title"
        static let aboutState = "about.identity.block.state"
        static let aboutCopy = "about.identity.copy"
        static let aboutCopyFeedback = "about.identity.copy.feedback.state"
        static let sourceCode = "about.link.sourceCode"
        static let website = "about.link.website"
    }
}
