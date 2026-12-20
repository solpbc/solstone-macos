// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import os
import SolstoneCore
import Testing
import UpdateKit
@testable import solstone

@Suite("MenuContent")
struct MenuContentTests {
    @Test @MainActor func hasPauseResumeControlTruthTable() {
        let isolatedDefaults = IsolatedUserDefaults()
        defer { isolatedDefaults.clear() }
        let updateController = UpdateController(
            log: Logger.setup,
            errorDomain: "app.solstone.observer.updates",
            defaults: isolatedDefaults.defaults
        )

        let observing = AppState.forSnapshot(config: AppConfig(isBrowserIntakeEnabled: false))
        observing.isRecording = true
        #expect(MenuContent(appState: observing, updateController: updateController).hasPauseResumeControl)

        let paused = AppState.forSnapshot(config: AppConfig(isBrowserIntakeEnabled: false))
        paused.capture.handleCaptureStateChange(.paused(reasons: [.user]))
        #expect(MenuContent(appState: paused, updateController: updateController).hasPauseResumeControl)

        let environmentPaused = AppState.forSnapshot(config: AppConfig(isBrowserIntakeEnabled: false))
        environmentPaused.capture.handleCaptureStateChange(.paused(reasons: [.lock]))
        #expect(!MenuContent(appState: environmentPaused, updateController: updateController).hasPauseResumeControl)

        let starting = AppState.forSnapshot(config: AppConfig(isBrowserIntakeEnabled: false))
        #expect(!MenuContent(appState: starting, updateController: updateController).hasPauseResumeControl)

        let heldIdle = AppState.forSnapshot(config: AppConfig(isBrowserIntakeEnabled: false))
        heldIdle.pauseManager.pause(for: .indefinite)
        #expect(MenuContent(appState: heldIdle, updateController: updateController).hasPauseResumeControl)

        let error = AppState.forSnapshot(config: AppConfig(isBrowserIntakeEnabled: false))
        error.errorMessage = "offline"
        #expect(!MenuContent(appState: error, updateController: updateController).hasPauseResumeControl)

        let permissionsNeeded = AppState.forSnapshot(config: AppConfig(isBrowserIntakeEnabled: false))
        permissionsNeeded.initialPermissionCheckComplete = true
        permissionsNeeded.capture.publishScreenRecordingPermission(.notGranted)
        permissionsNeeded.microphoneAuthorizationCause = .denied
        #expect(!MenuContent(appState: permissionsNeeded, updateController: updateController).hasPauseResumeControl)

        let wedge = AppState.forSnapshot(config: AppConfig(isBrowserIntakeEnabled: false))
        wedge.initialPermissionCheckComplete = true
        #expect(!MenuContent(appState: wedge, updateController: updateController).hasPauseResumeControl)
    }

#if SOLSTONE_BROWSER_INTAKE_PREVIEW
    @Test @MainActor func browserOnlyPauseRemainsAvailableWithoutClaimingUnknownIntakeReady() {
        let isolatedDefaults = IsolatedUserDefaults()
        defer { isolatedDefaults.clear() }
        let config = AppConfig(isScreenCaptureEnabled: false, isMicrophoneCaptureEnabled: false,
                               isBrowserIntakeEnabled: true)
        let state = AppState.forSnapshot(config: config, initialTunnelPairing: pairing())
        let updateController = UpdateController(log: Logger.setup,
            errorDomain: "app.solstone.observer.updates", defaults: isolatedDefaults.defaults)
        #expect(!state.isRecording)
        #expect(state.browserPauseEnabled)
        #expect(!state.browserRowPermitted)
        #expect(MenuContent(appState: state, updateController: updateController).hasPauseResumeControl)
        state.pauseManager.pause(for: .indefinite)
        #expect(state.browserRowPaused)
        #expect(MenuContent(appState: state, updateController: updateController).hasPauseResumeControl)
        state.pauseManager.resume()
        state.browserHostSnapshot.publish(BrowserHostSnapshotValue(capture: "unknown", listener: .available))
        #expect(!state.browserRowPermitted)
        #expect(state.browserPauseEnabled)
        state.browserHostSnapshot.publish(BrowserHostSnapshotValue(capture: "permitted", listener: .available))
        #expect(state.browserRowPermitted)
        state.browserHostSnapshot.publish(BrowserHostSnapshotValue(capture: "permitted", listener: .unavailable))
        #expect(!state.browserRowPermitted)
    }

    @Test @MainActor func unpairedMacWithAllLocalSourcesOffHidesPauseEvenWhenBrowserFlagDefaultsOn() {
        let isolatedDefaults = IsolatedUserDefaults()
        defer { isolatedDefaults.clear() }
        let config = AppConfig(isScreenCaptureEnabled: false, isMicrophoneCaptureEnabled: false,
                               isBrowserIntakeEnabled: true)
        let state = AppState.forSnapshot(config: config)
        let updateController = UpdateController(log: Logger.setup,
            errorDomain: "app.solstone.observer.updates", defaults: isolatedDefaults.defaults)
        #expect(!state.deckHasJournal)
        #expect(!state.isRecording)
        #expect(!state.browserPauseEnabled)
        #expect(!state.browserRowPaused)
        #expect(!MenuContent(appState: state, updateController: updateController).hasPauseResumeControl)
        state.pauseManager.pause(for: .indefinite)
        #expect(!state.browserRowPaused)
    }
#endif

    @Test func menubarStatusRowIconMappingIsExhaustive() {
        let cases: [(MenubarStatusRowState, String)] = [
            (.observing, "sol-ring-template"),
            (.starting, "sol-ring-icon-connecting-template"),
            (.connectionWaiting, "sol-ring-icon-connecting-template"),
            (.paused, "sol-ring-icon-paused-template"),
            (.stopped, "sol-ring-icon-paused-template"),
            (.syncPaused, "sol-ring-icon-paused-template"),
            (.localOnly, "sol-ring-template"),
            (.journalMigrationNeeded, "sol-ring-icon-attention-template"),
            (.permissions, "sol-ring-icon-attention-template"),
            (.offline, "sol-ring-icon-offline-template"),
            (.error, "sol-ring-icon-error-template"),
            (.awaitingMarkConfirmation, "sol-ring-template"),
            (.protectedVideo, "sol-ring-icon-paused-template"),
        ]

        #expect(cases.count == MenubarStatusRowState.allCases.count)
        for (rowState, iconName) in cases {
            #expect(rowState.iconState.iconName == iconName)
        }
    }

    @Test func menubarStatusRowIconMappingNegativeTwins() {
        #expect(MenubarStatusRowState.permissions.iconState.iconName == "sol-ring-icon-attention-template")
        #expect(MenubarStatusRowState.permissions.iconState.iconName != "sol-ring-icon-error-template")
        #expect(MenubarStatusRowState.journalMigrationNeeded.iconState.iconName != "sol-ring-icon-offline-template")
        #expect(MenubarStatusRowState.localOnly.iconState.iconName == "sol-ring-template")
        #expect(MenubarStatusRowState.localOnly.iconState.iconName != "sol-ring-icon-paused-template")
        #expect(MenubarStatusRowState.syncPaused.iconState.iconName == "sol-ring-icon-paused-template")
        #expect(MenubarStatusRowState.starting.iconState.iconName == "sol-ring-icon-connecting-template")
        #expect(MenubarStatusRowState.connectionWaiting.iconState.iconName == "sol-ring-icon-connecting-template")
    }

    @Test func settingsObservationAXStateMapsFromRowState() {
        let cases: [(MenubarStatusRowState, SettingsObservationAXState)] = [
            (.observing, .observing),
            (.starting, .connecting),
            (.connectionWaiting, .connecting),
            (.paused, .paused),
            (.stopped, .off),
            (.syncPaused, .notReaching),
            (.localOnly, .noJournal),
            (.journalMigrationNeeded, .attention),
            (.permissions, .attention),
            (.offline, .savedLocally),
            (.error, .error),
            (.awaitingMarkConfirmation, .awaitingMarkConfirmation),
            (.protectedVideo, .protectedVideo),
        ]

        #expect(cases.count == MenubarStatusRowState.allCases.count)
        for (rowState, settingsState) in cases {
            #expect(SettingsObservationAXState(rowState).axToken == settingsState.axToken)
        }
    }

    @Test func settingsObservationAXStateNegativeTwins() {
        let localOnly = SettingsObservationAXState(.localOnly).axToken
        let syncPaused = SettingsObservationAXState(.syncPaused).axToken
        #expect(localOnly != "on")
        #expect(localOnly != "paused")
        #expect(localOnly != syncPaused)
        #expect(syncPaused != "on")
        #expect(syncPaused != "paused")
        #expect(SettingsObservationAXState(.journalMigrationNeeded).axToken != "on")
        #expect(SettingsObservationAXState(.connectionWaiting).axToken != "on")
        #expect(SettingsObservationAXState(.offline).axToken != "on")
        #expect(SettingsObservationAXState(.permissions).axToken != "error")
        #expect(SettingsObservationAXState(.error).axToken == "error")
        #expect(SettingsObservationAXState(.error).axToken != "attention")
    }

    @Test func settingsObservationAXStateVocabularyDropsStarting() {
        let tokens = SettingsObservationAXState.allCases.map(\.axToken)
        #expect(tokens.count == 11)
        #expect(!tokens.contains("starting"))
        #expect(SettingsObservationAXState(.starting).axToken == "connecting")
        #expect(SettingsObservationAXState(.connectionWaiting).axToken == "connecting")
    }

    @Test func settingsObservationHeadlinesDistinguishCaptureAndJournalAxes() {
        let paused = SettingsObservationAXState(.paused).headline
        let syncPaused = SettingsObservationAXState(.syncPaused).headline
        let localOnly = SettingsObservationAXState(.localOnly).headline
        let observing = SettingsObservationAXState(.observing).headline
        #expect(paused != syncPaused)
        #expect(paused != localOnly)
        #expect(paused != observing)
        #expect(syncPaused != localOnly)
        #expect(syncPaused != observing)
        #expect(localOnly != observing)

        #expect(
            SettingsObservationAXState(.starting).headline
                == SettingsObservationAXState(.connectionWaiting).headline
        )

        let permissions = SettingsObservationAXState(.permissions).headline
        let journalMigrationNeeded = SettingsObservationAXState(.journalMigrationNeeded).headline
        let error = SettingsObservationAXState(.error).headline
        #expect(permissions == journalMigrationNeeded)
        #expect(permissions != error)
        #expect(journalMigrationNeeded != error)
    }

    @Test func observationClassifierPrecedenceTable() {
        // Never-set-up is no journal on record, not "unconfigured address + not ingest-ready".
        let cases: [(String, MenubarStatusRowState)] = [
            ("permissions", classified(permissionsNeedAttention: true, initialPermissionCheckComplete: false)),
            ("error", classified(errorMessage: "boom")),
            ("starting", classified(initialPermissionCheckComplete: false)),
            ("wedge", classified(isRecording: false)),
            ("paused", classified(isPaused: true)),
            ("journalMigrationNeeded", classified(serviceMode: .bundled, uploadStatus: .synced)),
            ("connectionWaiting", classified(presentedConnection: .connecting)),
            ("syncPaused", classified(syncPaused: true)),
            ("localOnly", classified(hasJournalOnRecord: false)),
            ("offline", classified(isPairedIngestReady: false, uploadStatus: .notSynced)),
            ("observing", classified(uploadStatus: .synced)),
        ]

        let expected: [String: MenubarStatusRowState] = [
            "permissions": .permissions,
            "error": .error,
            "starting": .starting,
            "wedge": .stopped,
            "paused": .paused,
            "journalMigrationNeeded": .journalMigrationNeeded,
            "connectionWaiting": .connectionWaiting,
            "syncPaused": .syncPaused,
            "localOnly": .localOnly,
            "offline": .offline,
            "observing": .observing,
        ]

        for (name, actual) in cases {
            #expect(actual == expected[name])
        }

        for status in representativeUploadStatuses() {
            #expect(classified(uploadStatus: status) == row(forUploadStatus: status))
        }
        #expect(classified(serviceMode: .bundled, uploadStatus: .awaitingTunnel) == .journalMigrationNeeded)
        #expect(classified(isRecording: false, serviceMode: .bundled) == .journalMigrationNeeded)
        #expect(classified(isPaused: true, serviceMode: .bundled) == .journalMigrationNeeded)
    }

    @Test func aRunningUnpairedMacDoesNotGetThePausedGlyph() {
        // Taking things in with no journal paired yet: the menu bar icon is the running glyph.
        let running = classified(hasJournalOnRecord: false)
        #expect(running == .localOnly)
        #expect(running.iconState == .recording)
        #expect(running.iconState != .paused)
        #expect(MenubarPresentation(observation: running, attention: nil).icon.iconName == "sol-ring-template")

        // Paused, the same mac dims, and only then.
        let paused = classified(isPaused: true, hasJournalOnRecord: false)
        #expect(paused == .paused)
        #expect(paused.iconState == .paused)
    }

    @Test @MainActor func pairedNotReadyObservationMatrix() {
        // Red-first: cached identity without on-record is still never-set-up (pre-fix tree).
        #expect(classified(hasJournalOnRecord: false, uploadStatus: .synced) == .localOnly)

        let connectingRow = classified(
            hasJournalOnRecord: true,
            presentedConnection: .connecting,
            isPairedIngestReady: false,
            uploadStatus: .synced
        )
        #expect(connectingRow == .connectionWaiting)
        #expect(connectingRow != .localOnly)
        #expect(connectingRow != .observing)

        // Revoked = delete-failed: pairing present + revoked error.
        // Unreadable = failed identity + keychain-unavailable.
        for cause in ownerProducedFailureCauses() {
            let verdict = journalVerdict(for: cause)
            let row = classified(
                hasJournalOnRecord: true,
                journalFailureCause: verdict.failureCause,
                isPairedIngestReady: false,
                uploadStatus: .synced
            )
            #expect(row == .offline, "\(String(describing: cause)) should be offline, not observing from last-sync")
            #expect(row != .localOnly)
            #expect(row != .observing)
        }

        // Without readiness, stale delivery success cannot make the connection green.
        for status in representativeUploadStatuses() {
            let actual = classified(hasJournalOnRecord: true, isPairedIngestReady: false, uploadStatus: status)
            #expect(actual == .offline)
            #expect(actual != .localOnly)
        }
    }

    @Test func answeringTheMarkGoesFromHeldToOnWithoutAnOfflineStep() {
        #expect(classified(isPairedIngestReady: false, uploadStatus: .notSynced, journalMarkHeld: true) == .awaitingMarkConfirmation)
        #expect(classified(isPairedIngestReady: true, uploadStatus: .notSynced) == .observing)
        #expect(classified(isPairedIngestReady: false, uploadStatus: .notSynced) == .offline)
        #expect(classified(isPairedIngestReady: true, uploadStatus: .offline("offline")) == .offline)
        // An upload that got no answer is not a drop while the journal is heard;
        // a journal that answered and refused keeps its reading.
        #expect(classified(isPairedIngestReady: true, uploadStatus: .offline("offline"), lastHealthReason: .urlErrorCode(-1001)) == .observing)
        #expect(classified(isPairedIngestReady: true, uploadStatus: .offline("offline"), lastHealthReason: .journalRefused(reasonCode: "x")) == .offline)
        #expect(classified(presentedConnection: .connecting, isPairedIngestReady: true, uploadStatus: .synced) == .connectionWaiting)
        #expect(classified(presentedConnection: .offline, isPairedIngestReady: true, uploadStatus: .synced) == .offline)
        #expect(classified(isPairedIngestReady: true, uploadStatus: .retrying(segment: "s1", attempts: 2)) == .observing)
        #expect(classified(isPairedIngestReady: false, uploadStatus: .retrying(segment: "s1", attempts: 2)) == .offline)
    }

    @Test func noJournalOnRecordIsLocalOnlyAndThirdBucketFollowsUploadStatus() {
        #expect(classified(hasJournalOnRecord: false, uploadStatus: .synced) == .localOnly)

        for status in representativeUploadStatuses() {
            let actual = classified(hasJournalOnRecord: true, uploadStatus: status)
            #expect(actual == row(forUploadStatus: status))
            #expect(actual != .localOnly)
            if status != .awaitingTunnel {
                #expect(actual != .connectionWaiting || row(forUploadStatus: status) == .connectionWaiting)
            }
        }
    }

    @Test func pairedKeylessClientIsNotPresentedAsLocalOnly() {
        #expect(classified(
            isPairedIngestReady: true,
            uploadStatus: .syncing(checked: 0, total: 1)
        ) == .observing)
    }

    @Test func pausedHeaderShowsAutoResumeCountdown() {
        #expect(pausedHeaderText(timeRemaining: 480) == "paused, 8 min left")
        #expect(pausedHeaderText(timeRemaining: 60) == "paused, 1 min left")
        #expect(pausedHeaderText(timeRemaining: 7500) == "paused, 2 hr 5 min left")
        #expect(pausedHeaderText(timeRemaining: 45) == "paused, 45 sec left")
        #expect(pausedHeaderText(timeRemaining: 3600) == "paused, 1 hr left")
        #expect(pausedHeaderText(timeRemaining: nil) == "paused")
    }

    @Test func pausedHeaderMappingIsNonMemoized() {
        #expect(pausedHeaderText(timeRemaining: 480) != pausedHeaderText(timeRemaining: 45))
        #expect(pausedHeaderText(timeRemaining: 60) != pausedHeaderText(timeRemaining: nil))
    }

    @Test func openJournalMenuItemKeepsConfigurationGateAndUsesIntentPath() throws {
        let source = try readWireUpSource("Sources/solstone/MenuContent.swift")

        #expect(wireUpContains(source, "if appState.canOpenJournal"))
        #expect(wireUpContains(source, "appState.requestOpenJournal(.root)"))
        #expect(!source.contains("journalURLToOpen"))
        #expect(!source.contains("NSWorkspace.shared.open"))
    }

    @Test func menubarPresentationAttentionTruthTable() {
        #expect(presentationAttention(
            permissionsNeedAttention: false,
            journalNeedsAttention: false,
            durableUpdateStatus: .idle
        ) == nil)

        #expect(presentationAttention(
            permissionsNeedAttention: true,
            journalNeedsAttention: false,
            durableUpdateStatus: .idle
        ) == .permissions)
        #expect(presentationAttention(
            permissionsNeedAttention: false,
            journalNeedsAttention: true,
            durableUpdateStatus: .idle
        ) == .journal)
        #expect(presentationAttention(
            permissionsNeedAttention: false,
            journalNeedsAttention: false,
            durableUpdateStatus: .available(version: "1.3.9", releaseNotes: nil)
        ) == .updateAvailable)
        #expect(presentationAttention(
            permissionsNeedAttention: false,
            journalNeedsAttention: false,
            durableUpdateStatus: .failed
        ) == .updateCheckFailed)

        #expect(presentationAttention(
            permissionsNeedAttention: true,
            journalNeedsAttention: true,
            durableUpdateStatus: .idle
        ) == .permissions)
        #expect(presentationAttention(
            permissionsNeedAttention: true,
            journalNeedsAttention: false,
            durableUpdateStatus: .available(version: "1.3.9", releaseNotes: nil)
        ) == .permissions)
        #expect(presentationAttention(
            permissionsNeedAttention: true,
            journalNeedsAttention: false,
            durableUpdateStatus: .failed
        ) == .permissions)
        #expect(presentationAttention(
            permissionsNeedAttention: false,
            journalNeedsAttention: true,
            durableUpdateStatus: .available(version: "1.3.9", releaseNotes: nil)
        ) == .journal)
        #expect(presentationAttention(
            permissionsNeedAttention: false,
            journalNeedsAttention: true,
            durableUpdateStatus: .failed
        ) == .journal)
        #expect(presentationAttention(
            permissionsNeedAttention: false,
            journalNeedsAttention: false,
            durableUpdateStatus: .failedWithAvailable(version: "1.3.9")
        ) == .updateAvailable)
    }

    @Test func updatesSidebarBadgeTruthTable() {
        #expect(updatesSidebarBadge(for: .deferred(version: "1.3.9")) == .attention)
        #expect(updatesSidebarBadge(for: .staged(version: "1.3.9", releaseNotes: nil)) == .attention)
        #expect(updatesSidebarBadge(for: .failedWithAvailable(version: "1.3.9")) == .attention)
        #expect(updatesSidebarBadge(for: .available(version: "1.3.9", releaseNotes: nil)) == .attention)
        #expect(updatesSidebarBadge(for: .failed) == .attention)
        #expect(updatesSidebarBadge(for: .upToDate) == .done)
        #expect(updatesSidebarBadge(for: .idle) == .blank)
    }

    @Test @MainActor func attentionToSurfaceDerivesSuppressionFromObservationRow() {
        // AX / shared attentionToSurface policy: Connecting has no journal suffix. Offline suppresses noRoute/unreachable and surfaces the rest.
        #expect(attentionToSurface(.journal, alreadySaidBy: .observing) == .journal)
        #expect(attentionToSurface(.journal, alreadySaidBy: .journalMigrationNeeded) == nil)
        #expect(attentionToSurface(.journal, alreadySaidBy: .localOnly) == nil)
        #expect(attentionToSurface(.journal, alreadySaidBy: .connectionWaiting) == nil)

        #expect(attentionToSurface(.permissions, alreadySaidBy: .permissions) == nil)
        #expect(attentionToSurface(.permissions, alreadySaidBy: .observing) == .permissions)

        #expect(attentionToSurface(.updateAvailable, alreadySaidBy: .permissions) == .updateAvailable)
        #expect(attentionToSurface(.updateCheckFailed, alreadySaidBy: .localOnly) == .updateCheckFailed)
        #expect(attentionToSurface(nil, alreadySaidBy: .observing) == nil)

        for cause in allJournalConnectionFailureCauses() {
            let offline = attentionToSurface(
                .journal,
                alreadySaidBy: .offline,
                journalFailureCause: cause
            )
            if offlineSuppressesJournalSuffix(cause) {
                #expect(offline == nil, "\(String(describing: cause)) should suppress on offline")
            } else {
                #expect(offline == .journal, "\(String(describing: cause)) should surface on offline")
            }
            #expect(attentionToSurface(
                .journal,
                alreadySaidBy: .connectionWaiting,
                journalFailureCause: cause
            ) == nil)
        }
    }

    @Test @MainActor func attentionSuffixUsesVerdictMessageForJournalCause() {
        for cause in allJournalConnectionFailureCauses() {
            let verdict = journalVerdict(for: cause)
            #expect(attentionSuffix(.journal, verdict: verdict) == verdict.message)

            let shown = attentionToSurface(
                .journal,
                alreadySaidBy: .offline,
                journalFailureCause: cause
            )
            if shown == .journal {
                #expect(attentionSuffix(.journal, verdict: verdict) == verdict.message)
            }
        }

        #expect(attentionSuffix(.journal) == UICopy.SETTINGS_ATTENTION_JOURNAL)
        #expect(
            attentionToSurface(.journal, alreadySaidBy: .paused) == .journal
        )
        #expect(
            attentionToSurface(.journal, alreadySaidBy: .stopped) == .journal
        )
        #expect(attentionSuffix(.journal) == UICopy.SETTINGS_ATTENTION_JOURNAL)
        #expect(attentionToSurface(.journal, alreadySaidBy: .connectionWaiting) == nil)
    }

    @Test @MainActor func statusAccessibilityLabelNamesEveryAttentionReason() {
        // Journal reason may carry verdict.message when a failure cause is present.
        var suffixes = Set<String>()
        var labels = Set<String>()
        let journalVerdict = journalVerdict(for: .revoked)

        for reason in AttentionReason.allCases {
            let suffix = attentionSuffix(reason, verdict: reason == .journal ? journalVerdict : nil)
            let label = statusAccessibilityLabel(
                presentation: MenubarPresentation(
                    observation: .observing,
                    attention: reason
                ),
                errorMessage: nil,
                journalVerdict: reason == .journal ? journalVerdict : nil
            )

            #expect(!suffix.isEmpty, "\(String(describing: reason)) should have a non-empty suffix")
            #expect(suffixes.insert(suffix).inserted, "\(String(describing: reason)) should have a distinct suffix")
            #expect(label.contains(suffix))
            #expect(labels.insert(label).inserted, "\(String(describing: reason)) should have a distinct label")
        }

        #expect(labels.count == AttentionReason.allCases.count)
    }

    @Test func statusAccessibilityLabelSuppressesAlreadySaidAttention() {
        let permissions = statusAccessibilityLabel(
            presentation: MenubarPresentation(observation: .permissions, attention: .permissions),
            errorMessage: nil
        )
        let localOnly = statusAccessibilityLabel(
            presentation: MenubarPresentation(observation: .localOnly, attention: .journal),
            errorMessage: nil
        )

        #expect(permissions == UICopy.MENUBAR_A11Y_PERMISSIONS_NEEDED)
        #expect(localOnly == UICopy.MENUBAR_A11Y_JOURNAL_SETUP_NEEDED)
    }

    @Test func journalClientRowsUseExpectedAXTokens() {
        #expect(MenubarStatusRowState.journalMigrationNeeded.axToken == "journal_migration_needed")
        #expect(MenubarStatusRowState.connectionWaiting.axToken == "connection_waiting")
        #expect(MenubarStatusRowState.awaitingMarkConfirmation.axToken == "awaiting_mark_confirmation")
        #expect(SettingsObservationAXState.awaitingMarkConfirmation.axToken == "on_awaiting_mark_confirmation")
    }

    @Test func heldPairingWinsOverDeliveryRows() {
        for status in representativeUploadStatuses() {
            #expect(classified(uploadStatus: status, journalMarkHeld: true) == .awaitingMarkConfirmation)
            #expect(classified(uploadStatus: status, journalMarkHeld: false) == row(forUploadStatus: status))
        }

        #expect(classified(
            presentedConnection: .connecting,
            journalMarkHeld: true
        ) == .awaitingMarkConfirmation)
        #expect(classified(
            journalFailureCause: .noRoute,
            journalMarkHeld: true
        ) == .awaitingMarkConfirmation)
    }

    @Test func heldPairingKeepsHigherPrecedenceRows() {
        #expect(classified(permissionsNeedAttention: true, journalMarkHeld: true) == .permissions)
        #expect(classified(errorMessage: "boom", journalMarkHeld: true) == .error)
        #expect(classified(initialPermissionCheckComplete: false, journalMarkHeld: true) == .starting)
        #expect(classified(serviceMode: .bundled, journalMarkHeld: true) == .journalMigrationNeeded)
        #expect(classified(isPaused: true, journalMarkHeld: true) == .paused)
        #expect(classified(syncPaused: true, journalMarkHeld: true) == .syncPaused)
        #expect(classified(hasJournalOnRecord: false, journalMarkHeld: true) == .localOnly)

        #expect(classified(
            isRecording: false,
            journalMarkHeld: true,
            browserIntakePermitted: true,
            browserOnlyIntake: true
        ) == classified(
            isRecording: false,
            journalMarkHeld: false,
            browserIntakePermitted: true,
            browserOnlyIntake: true
        ))
        #expect(classified(
            isRecording: false,
            journalMarkHeld: true,
            browserIntakePermitted: true,
            browserOnlyIntake: true
        ) == .observing)
        #expect(classified(
            isRecording: false,
            journalMarkHeld: true,
            browserIntakePaused: true
        ) == .paused)
        #expect(classified(isRecording: false, journalMarkHeld: true) == .stopped)
    }

    @Test func heldPairingAccessibilityLabelNamesTheMark() {
        let plainLabel = statusAccessibilityLabel(
            presentation: MenubarPresentation(observation: .awaitingMarkConfirmation, attention: nil),
            errorMessage: nil
        )
        #expect(plainLabel == UICopy.MENUBAR_A11Y_AWAITING_MARK_CONFIRMATION)
        #expect(plainLabel != UICopy.MENUBAR_A11Y_OBSERVING_SAVED_LOCALLY)

        let updateLabel = statusAccessibilityLabel(
            presentation: MenubarPresentation(
                observation: .awaitingMarkConfirmation,
                attention: .updateAvailable
            ),
            errorMessage: nil
        )
        #expect(updateLabel.hasPrefix(UICopy.MENUBAR_A11Y_AWAITING_MARK_CONFIRMATION))
        #expect(updateLabel.hasSuffix(UICopy.SETTINGS_ATTENTION_UPDATE_AVAILABLE))
    }

    @Test @MainActor func settingsRowLabelTargetCellsSurfaced() {
        let targetCauses: [JournalConnectionFailureCause] = [
            .noRoute,
            .unreachable(nil),
            .unreachable("timeout"),
        ]

        for cause in targetCauses {
            let verdict = journalVerdict(for: cause)
            let label = settingsRowLabel(
                observation: .offline,
                attention: .journal,
                verdict: verdict
            )
            #expect(label.showsAttentionIcon == true)
            #expect(label.title == "settings… · \(verdict.message)")
            #expect(label.title != "settings… · \(UICopy.SETTINGS_ATTENTION_JOURNAL)")
        }

        let nilCauseLabel = settingsRowLabel(
            observation: .offline,
            attention: .journal,
            verdict: nil
        )
        #expect(nilCauseLabel.showsAttentionIcon == true)
        #expect(nilCauseLabel.title == "settings… · \(UICopy.SETTINGS_ATTENTION_JOURNAL)")
    }

    @Test @MainActor func settingsRowLabelExhaustiveCrossProductMatchesContract() {
        let attentionOptions: [AttentionReason?] = [nil] + AttentionReason.allCases.map(Optional.some)
        let causes: [JournalConnectionFailureCause?] = [nil] + allJournalConnectionFailureCauses().map(Optional.some)
        var checked = 0

        for rowState in MenubarStatusRowState.allCases {
            for attention in attentionOptions {
                for cause in causes {
                    let verdict: JournalConnectionVerdict? = cause.map { journalVerdict(for: $0) }
                    let label = settingsRowLabel(
                        observation: rowState,
                        attention: attention,
                        verdict: verdict
                    )

                    let isTargetCell = rowState == .offline && attention == .journal && isTargetOfflineJournalCause(cause)
                    if isTargetCell {
                        let expectedVerdict = verdict!
                        #expect(label.showsAttentionIcon == true)
                        #expect(label.title == "settings… · \(expectedVerdict.message)")
                        #expect(label.title != "settings… · \(UICopy.SETTINGS_ATTENTION_JOURNAL)")
                    } else {
                        let surfaced = attentionToSurface(attention, alreadySaidBy: rowState, journalFailureCause: cause)
                        if let surfaced {
                            let expectedSuffix = attentionSuffix(surfaced, verdict: verdict)
                            #expect(label.showsAttentionIcon == true)
                            #expect(label.title == "settings… · \(expectedSuffix)")
                        } else {
                            #expect(label.showsAttentionIcon == false)
                            #expect(label.title == "settings…")
                        }
                    }
                    checked += 1
                }
            }
        }

        #expect(checked == MenubarStatusRowState.allCases.count * (AttentionReason.allCases.count + 1) * (allJournalConnectionFailureCauses().count + 1))
    }

    @Test @MainActor func statusAccessibilityLabelOfflineUnreachablePreservesA11yLabelWithoutLeakingVerdictMessage() {
        let offlineCauses: [JournalConnectionFailureCause] = [
            .noRoute,
            .unreachable(nil),
            .unreachable("timeout"),
        ]

        for cause in offlineCauses {
            let verdict = journalVerdict(for: cause)
            let label = statusAccessibilityLabel(
                presentation: MenubarPresentation(observation: .offline, attention: .journal),
                errorMessage: nil,
                journalVerdict: verdict
            )

            #expect(label == UICopy.MENUBAR_A11Y_OBSERVING_SAVED_LOCALLY)
            #expect(!label.contains(verdict.message))
        }
    }

    @Test func statusAccessibilityLabelDoesNotRepeatStateWordFromSourceStatus() {
        let mediaCombinations: [CaptureSources] = [.microphone, .screen, [.microphone, .screen]]

        for observation in [MenubarStatusRowState.paused, .protectedVideo] {
            for sources in mediaCombinations {
                let label = statusAccessibilityLabel(
                    presentation: MenubarPresentation(observation: observation, attention: nil),
                    errorMessage: nil,
                    sourceStatus: UICopy.sourceStatus(sources, isPaused: true)
                )
                #expect(label == "\(UICopy.MENUBAR_A11Y_PAUSED) · \(UICopy.sourceNames(sources))")
            }

            let activityPaused = statusAccessibilityLabel(
                presentation: MenubarPresentation(observation: observation, attention: nil),
                errorMessage: nil,
                sourceStatus: MacStrings.macos_desktopactivitysource_activityispaused()
            )
            #expect(activityPaused == "\(UICopy.MENUBAR_A11Y_PAUSED) · \(MacStrings.macos_settings_activity())")

            let terminalPaused = statusAccessibilityLabel(
                presentation: MenubarPresentation(observation: observation, attention: nil),
                errorMessage: nil,
                sourceStatus: MacStrings.macos_ui_terminalpaused()
            )
            #expect(terminalPaused == "\(UICopy.MENUBAR_A11Y_PAUSED) · \(UICopy.Terminal.sourceTitle)")
        }

        let activeObservations: [(MenubarStatusRowState, String)] = [
            (.observing, UICopy.MENUBAR_A11Y_OBSERVING_CONNECTED),
            (.offline, UICopy.MENUBAR_A11Y_OBSERVING_SAVED_LOCALLY),
            (.syncPaused, UICopy.MENUBAR_A11Y_OBSERVING_SYNC_PAUSED),
        ]
        for (observation, base) in activeObservations {
            for sources in mediaCombinations {
                let label = statusAccessibilityLabel(
                    presentation: MenubarPresentation(observation: observation, attention: nil),
                    errorMessage: nil,
                    sourceStatus: UICopy.sourceStatus(sources, isPaused: false)
                )
                #expect(label == "\(base) · \(UICopy.sourceNames(sources))")
            }

            let activityOn = statusAccessibilityLabel(
                presentation: MenubarPresentation(observation: observation, attention: nil),
                errorMessage: nil,
                sourceStatus: MacStrings.macos_desktopactivitysource_activityison()
            )
            #expect(activityOn == "\(base) · \(MacStrings.macos_settings_activity())")
        }

        let startingLabel = statusAccessibilityLabel(
            presentation: MenubarPresentation(observation: .starting, attention: nil),
            errorMessage: nil,
            sourceStatus: UICopy.SOURCES_STARTING
        )
        #expect(startingLabel == UICopy.MENUBAR_A11Y_STARTING)

        for everyOff in [UICopy.SOURCES_NONE, UICopy.SOURCES_OFF] {
            let stoppedLabel = statusAccessibilityLabel(
                presentation: MenubarPresentation(observation: .stopped, attention: nil),
                errorMessage: nil,
                sourceStatus: everyOff
            )
            #expect(stoppedLabel == UICopy.SOURCES_OFF)
        }
        let stoppedUngranted = statusAccessibilityLabel(
            presentation: MenubarPresentation(observation: .stopped, attention: nil),
            errorMessage: nil,
            sourceStatus: UICopy.SOURCES_NONE_GRANTED
        )
        #expect(stoppedUngranted == "\(UICopy.SOURCES_OFF) · \(UICopy.SOURCES_NONE_GRANTED)")
    }
}

private func presentationAttention(
    permissionsNeedAttention: Bool,
    journalNeedsAttention: Bool,
    durableUpdateStatus: DurableUpdateStatus
) -> AttentionReason? {
    classifyMenubarPresentation(
        observation: .observing,
        permissionsNeedAttention: permissionsNeedAttention,
        journalNeedsAttention: journalNeedsAttention,
        durableUpdateStatus: durableUpdateStatus
    ).attention
}

private func classified(
    permissionsNeedAttention: Bool = false,
    errorMessage: String? = nil,
    initialPermissionCheckComplete: Bool = true,
    isRecording: Bool = true,
    isPaused: Bool = false,
    serviceMode: ServiceMode? = .external,
    syncPaused: Bool = false,
    hasJournalOnRecord: Bool = true,
    presentedConnection: PresentedJournalConnection = .connected,
    journalFailureCause: JournalConnectionFailureCause? = nil,
    isPairedIngestReady: Bool = true,
    uploadStatus: UploadCoordinator.Status = .synced,
    lastHealthReason: ObserverHealthFailureReason? = nil,
    journalMarkHeld: Bool = false,
    browserIntakePermitted: Bool = false,
    browserIntakePaused: Bool = false,
    browserOnlyIntake: Bool = false
) -> MenubarStatusRowState {
    classifyObservationRowState(
        permissionsNeedAttention: permissionsNeedAttention,
        errorMessage: errorMessage,
        initialPermissionCheckComplete: initialPermissionCheckComplete,
        isRecording: isRecording,
        isPaused: isPaused,
        serviceMode: serviceMode,
        syncPaused: syncPaused,
        isPairedIngestReady: isPairedIngestReady,
        uploadStatus: uploadStatus,
        hasJournalOnRecord: hasJournalOnRecord,
        presentedConnection: presentedConnection,
        lastHealthReason: lastHealthReason,
        journalFailureCause: journalFailureCause,
        browserIntakePermitted: browserIntakePermitted,
        browserIntakePaused: browserIntakePaused,
        browserOnlyIntake: browserOnlyIntake,
        journalMarkHeld: journalMarkHeld
    )
}

private func representativeUploadStatuses() -> [UploadCoordinator.Status] {
    let probe: UploadCoordinator.Status = .notSynced
    switch probe {
    case .notSynced, .syncing, .synced, .uploading, .retrying, .offline, .awaitingTunnel, .blocked:
        return [
            .notSynced,
            .syncing(checked: 1, total: 2),
            .synced,
            .uploading(segment: "s1"),
            .retrying(segment: "s1", attempts: 2),
            .offline("offline"),
            .awaitingTunnel,
            .blocked("upload exceeds journal limits"),
        ]
    }
}

private func row(forUploadStatus status: UploadCoordinator.Status) -> MenubarStatusRowState {
    switch status {
    case .blocked:
        return .error
    case .synced, .syncing, .uploading, .notSynced, .retrying, .awaitingTunnel:
        return .observing
    case .offline:
        return .offline
    }
}

private func ownerProducedFailureCauses() -> [JournalConnectionFailureCause] {
    [
        .noRoute,
        .revoked,
        .notEntitled,
        .keychainUnavailable,
        .loopbackUnavailable,
        .unreachable(nil),
    ]
}

private func allJournalConnectionFailureCauses() -> [JournalConnectionFailureCause] {
    let probe: JournalConnectionFailureCause = .noRoute
    switch probe {
    case .noRoute, .revoked, .notEntitled, .keychainUnavailable, .loopbackUnavailable,
         .unreachable, .mismatch, .notServing:
        return [
            .noRoute,
            .revoked,
            .notEntitled,
            .keychainUnavailable,
            .loopbackUnavailable,
            .unreachable(nil),
            .unreachable("timeout"),
            .mismatch,
            .notServing,
        ]
    }
}

private func offlineSuppressesJournalSuffix(_ cause: JournalConnectionFailureCause) -> Bool {
    switch cause {
    case .noRoute, .unreachable:
        return true
    case .revoked, .keychainUnavailable, .notEntitled, .loopbackUnavailable, .mismatch, .notServing:
        return false
    }
}

private func isTargetOfflineJournalCause(_ cause: JournalConnectionFailureCause?) -> Bool {
    guard let cause else { return false }
    switch cause {
    case .noRoute, .unreachable:
        return true
    case .revoked, .keychainUnavailable, .notEntitled, .loopbackUnavailable, .mismatch, .notServing:
        return false
    }
}

@MainActor
private func journalVerdict(for cause: JournalConnectionFailureCause) -> JournalConnectionVerdict {
    switch cause {
    case .noRoute:
        return TunnelLifecycleOwner.reduceConnectionVerdict(
            state: .disconnected,
            presented: .offline,
            hasPersistedPairing: true,
            isTunnelManaged: false
        )
    case .revoked:
        return TunnelLifecycleOwner.reduceConnectionVerdict(
            state: .error(.revoked),
            presented: .offline,
            hasPersistedPairing: true,
            isTunnelManaged: true
        )
    case .notEntitled:
        return TunnelLifecycleOwner.reduceConnectionVerdict(
            state: .error(.notEntitled),
            presented: .offline,
            hasPersistedPairing: true,
            isTunnelManaged: true
        )
    case .keychainUnavailable:
        return TunnelLifecycleOwner.reduceConnectionVerdict(
            state: .error(.keychainUnavailable),
            presented: .offline,
            hasPersistedPairing: true,
            isTunnelManaged: true
        )
    case .loopbackUnavailable:
        return TunnelLifecycleOwner.reduceConnectionVerdict(
            state: .error(.loopbackUnavailable),
            presented: .offline,
            hasPersistedPairing: true,
            isTunnelManaged: true
        )
    case .unreachable:
        return TunnelLifecycleOwner.reduceConnectionVerdict(
            state: .disconnected,
            presented: .offline,
            hasPersistedPairing: true,
            isTunnelManaged: true
        )
    case .mismatch:
        return journalConnectionVerdictPresentation(tunnel: .neutral, pairingMismatch: true)
    case .notServing:
        return JournalConnectionVerdict(
            severity: .attention,
            message: "journal is not serving",
            caption: nil,
            axToken: PairingConnectionAXState.notServing.axToken,
            failureCause: .notServing
        )
    }
}
