// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import Testing
import SolstoneCore
import UpdateKit
@testable import solstone

@Suite("AppState attention")
@MainActor
struct AppStateAttentionTests {
    @Test func permissionsNeedAttentionFalseWhenBothPermissionsGranted() {
        let state = makeState()
        state.initialPermissionCheckComplete = true
        state.capture.publishScreenRecordingPermission(.granted)
        state.microphoneAuthorizationCause = .authorized

        #expect(!state.permissionsNeedAttention)
    }

    @Test func permissionsNeedAttentionFalseWhenMicrophoneUsable() {
        let state = makeState()
        state.initialPermissionCheckComplete = true
        state.capture.publishScreenRecordingPermission(.notGranted)
        state.microphoneAuthorizationCause = .authorized

        #expect(!state.permissionsNeedAttention)
    }

    @Test func permissionsNeedAttentionFalseWhenScreenUsable() {
        let state = makeState()
        state.initialPermissionCheckComplete = true
        state.capture.publishScreenRecordingPermission(.granted)
        state.microphoneAuthorizationCause = .denied

        #expect(!state.permissionsNeedAttention)
    }

    @Test func permissionsNeedAttentionFalseBeforeInitialPermissionCheck() {
        let state = makeState()
        state.initialPermissionCheckComplete = false
        state.capture.publishScreenRecordingPermission(.notGranted)
        state.microphoneAuthorizationCause = .denied

        #expect(!state.permissionsNeedAttention)
    }

    @Test func neverPairedLocalOnlySuppressesServiceAttentionWhileNotDone() {
        for mode in [ServiceMode?.none, .some(.external)] {
            let state = makeState(config: AppConfig(serviceMode: mode))

            #expect(state.isNeverPairedLocalOnly)
            #expect(!state.serviceNeedsAttention)
            #expect(!state.serviceIsDone)
            #expect(!SettingsView.showsServiceHealthSummary(
                hasPersistedPairing: state.tunnelLifecycleOwner.hasPersistedPairing,
                isNeverPairedLocalOnly: state.isNeverPairedLocalOnly
            ))
            #expect(!SettingsView.showsDashboardLockSettings(
                isNeverPairedLocalOnly: state.isNeverPairedLocalOnly,
                deckHasJournal: state.deckHasJournal,
                lockEnabled: false
            ))
            let presentation = state.menubarPresentation(durableUpdateStatus: .idle)
            #expect(presentation.attention == nil)
            #expect(!presentation.showsAttentionBadge)
        }
    }

    @Test func realJournalFaultsKeepAttentionAndSettingsControlsIntact() {
        // Bundled migration
        let bundled = makeState(config: AppConfig(serviceMode: .bundled))
        #expect(!bundled.isNeverPairedLocalOnly)
        #expect(bundled.serviceNeedsAttention)
        #expect(!bundled.serviceIsDone)
        #expect(SettingsView.showsServiceHealthSummary(
            hasPersistedPairing: bundled.tunnelLifecycleOwner.hasPersistedPairing,
            isNeverPairedLocalOnly: bundled.isNeverPairedLocalOnly
        ))

        // Failed / unreadable pairing load
        struct LoadErr: Error {}
        let failedLoad = AppState.forSnapshot(pairingLoad: { throw LoadErr() })
        #expect(!failedLoad.isNeverPairedLocalOnly)
        #expect(failedLoad.serviceNeedsAttention)

        // Snapshot pill override for ended pairing, refused pairing, and held mark confirmation
        let ended = makeState(config: AppConfig(serviceMode: nil))
        ended.snapshotJournalPillInputs = JournalPillInputs(hasJournal: false, pairingEnded: true)
        #expect(!ended.isNeverPairedLocalOnly)
        #expect(ended.serviceNeedsAttention)
        #expect(SettingsView.showsServiceHealthSummary(
            hasPersistedPairing: false,
            isNeverPairedLocalOnly: ended.isNeverPairedLocalOnly
        ))

        let markHeld = makeState(config: AppConfig(serviceMode: nil))
        markHeld.snapshotJournalPillInputs = JournalPillInputs(hasJournal: false, markHeld: true)
        #expect(!markHeld.isNeverPairedLocalOnly)
        #expect(markHeld.serviceNeedsAttention)

        let refused = makeState(config: AppConfig(serviceMode: nil))
        refused.snapshotJournalPillInputs = JournalPillInputs(hasJournal: false, pairingRefused: true)
        #expect(!refused.isNeverPairedLocalOnly)
        #expect(refused.serviceNeedsAttention)

        // Real AppState with persisted pairing (no snapshotJournalPillInputs override) hits production branch
        let pairedDisconnected = AppState.forSnapshot(initialTunnelPairing: pairing())
        #expect(!pairedDisconnected.isNeverPairedLocalOnly)
        #expect(pairedDisconnected.serviceNeedsAttention)

        // Paired install shows DashboardLockSettings; revoked with pre-enabled lock also lets owner turn it off
        #expect(SettingsView.showsDashboardLockSettings(
            isNeverPairedLocalOnly: false,
            deckHasJournal: true,
            lockEnabled: false
        ))
        #expect(SettingsView.showsDashboardLockSettings(
            isNeverPairedLocalOnly: false,
            deckHasJournal: false,
            lockEnabled: true
        ))
        #expect(!SettingsView.showsDashboardLockSettings(
            isNeverPairedLocalOnly: false,
            deckHasJournal: false,
            lockEnabled: false
        ))
    }

    @Test func evaluateNeverPairedLocalOnlyFalsifiesEveryProductionClause() {
        func eval(
            deckHasJournal: Bool = false,
            serviceMode: ServiceMode? = nil,
            pairingEnded: Bool = false,
            failureCause: JournalConnectionFailureCause? = nil,
            pairingIdentityRead: PairingIdentityRead = .absent,
            needsJournalMarkConfirmation: Bool = false,
            canResumeKeyedComparison: Bool = false
        ) -> Bool {
            AppState.evaluateNeverPairedLocalOnly(
                deckHasJournal: deckHasJournal,
                serviceMode: serviceMode,
                pairingEnded: pairingEnded,
                failureCause: failureCause,
                pairingIdentityRead: pairingIdentityRead,
                needsJournalMarkConfirmation: needsJournalMarkConfirmation,
                canResumeKeyedComparison: canResumeKeyedComparison
            )
        }

        // Baseline: fresh never-paired Mac (nil or .external mode)
        #expect(eval())
        #expect(eval(serviceMode: .external))

        // Every single clause independently falsifies never-paired local-only
        #expect(!eval(deckHasJournal: true))
        #expect(!eval(serviceMode: .bundled))
        #expect(!eval(pairingEnded: true))
        for cause: JournalConnectionFailureCause in [
            .revoked, .keychainUnavailable, .notEntitled, .loopbackUnavailable, .mismatch,
            .noRoute, .unreachable(nil), .unreachable("timeout"), .notServing,
        ] {
            #expect(!eval(failureCause: cause), "failureCause \(cause) must falsify never-paired")
        }
        #expect(!eval(pairingIdentityRead: .found(TunnelPairingIdentity(instanceID: "inst-1", fingerprint: "fp-1"))))
        #expect(!eval(pairingIdentityRead: .failed))
        #expect(!eval(needsJournalMarkConfirmation: true))
        #expect(!eval(canResumeKeyedComparison: true))

        #if SOLSTONE_SPL2
        // Under SOLSTONE_SPL2=1, live AppState.isNeverPairedLocalOnly honors canResumeKeyedComparison too.
        let freshSPL2 = makeState(config: AppConfig(serviceMode: nil))
        #expect(!freshSPL2.canResumeKeyedComparison)
        #expect(freshSPL2.isNeverPairedLocalOnly)
        #expect(!eval(canResumeKeyedComparison: true))
        #endif
    }

    @Test func serviceNeedsAttentionFalseWhenExternalUploadConfigPresent() {
        let state = makeState(config: configuredExternal())

        #expect(!state.serviceNeedsAttention)
        #expect(state.serviceIsDone)
    }

    @Test func savedPairingKeepsSetupCompleteAndNavigationVisibleWhileDisconnected() {
        // Pairing-while-disconnected is on record, not never-set-up. Navigation stays available.
        let state = AppState.forSnapshot(initialTunnelPairing: pairing())

        #expect(!state.config.isUploadConfigured)
        #expect(state.serviceIsDone)
        #expect(state.showsConfiguredJournal)
        #expect(state.canOpenJournal)
        #expect(state.serviceNeedsAttention)
        #expect(state.tunnelLifecycleOwner.pairingIdentityRead != .absent)

        makeCaptureReady(state)
        #expect(state.observationRowState != .localOnly)
    }

    @Test func launchWindowSavedPairingIsOnRecordWithoutStart() {
        // Raw snapshot row is .starting until capture gates; the never-set-up predicate is false.
        let state = AppState.forSnapshot(initialTunnelPairing: pairing())

        #expect(state.tunnelLifecycleOwner.pairingIdentityRead != .absent)
        #expect(state.observationRowState == .starting)
    }

    @Test func captureReadySavedPairingIsNotLocalOnlyForBothUploadConfiguredValues() {
        let unconfigured = AppState.forSnapshot(initialTunnelPairing: pairing())
        makeCaptureReady(unconfigured)
        #expect(!unconfigured.config.isUploadConfigured)
        #expect(unconfigured.observationRowState != .localOnly)

        let configured = AppState.forSnapshot(
            config: configuredExternal(),
            initialTunnelPairing: pairing()
        )
        makeCaptureReady(configured)
        #expect(configured.config.isUploadConfigured)
        #expect(configured.observationRowState != .localOnly)
    }

    @Test func throwingPairingLoadIsFailedIdentityOnRecord() {
        // Unstarted throw is noRoute from the owner, not keychainUnavailable.
        // Named unreadable fixture (failed identity + keychain-unavailable) lives at classifier.
        struct PairingLoadFailed: Error {}
        let state = AppState.forSnapshot(pairingLoad: { throw PairingLoadFailed() })

        #expect(state.tunnelLifecycleOwner.pairingIdentityRead == .failed)
        makeCaptureReady(state)
        #expect(state.observationRowState != .localOnly)
    }

    @Test func configuredNilModeUsesExternalFallbackForServiceDone() {
        let state = makeState(config: AppConfig(
            serverURL: "https://example.com",
            serverKey: "key",
            serviceMode: nil
        ))

        #expect(!state.serviceNeedsAttention)
        #expect(state.serviceIsDone)
    }

    @Test func loopbackExternalUploadConfigIsDone() {
        let state = makeState(config: AppConfig(
            serverURL: ServiceMode.bundledServiceURL,
            serverKey: "key",
            serviceMode: .external
        ))

        #expect(!state.serviceNeedsAttention)
        #expect(state.serviceIsDone)
    }

    @Test func bundledModeAlwaysNeedsMigrationAttentionAndIsNotDone() {
        let state = makeState(config: AppConfig(
            serverURL: ServiceMode.bundledServiceURL,
            serverKey: "key",
            serviceMode: .bundled
        ))

        #expect(state.serviceNeedsAttention)
        #expect(!state.serviceIsDone)
    }

    @Test func externalConnectionTestStateNoLongerDrivesServiceAttention() {
        for connectionTestState in [ConnectionTestState.idle, .testing, .failure("offline"), .success] {
            let state = makeState(config: configuredExternal())
            state.connectionTestState = connectionTestState

            #expect(!state.serviceNeedsAttention)
            #expect(state.serviceIsDone)
        }
    }

    @Test func connectButtonDisabledUntilConnectionTestSucceeds() {
        #expect(isConnectButtonDisabled(observerURL: "", observerKey: "key", connectionTestState: .success))
        #expect(isConnectButtonDisabled(observerURL: "http://localhost:5015", observerKey: "", connectionTestState: .success))
        #expect(isConnectButtonDisabled(observerURL: "http://localhost:5015", observerKey: "key", connectionTestState: .idle))
        #expect(!isConnectButtonDisabled(observerURL: "http://localhost:5015", observerKey: "key", connectionTestState: .success))
    }

    @Test func inFlightConnectionTestResultIgnoredAfterFieldEdit() {
        let generation = UUID()
        var inFlightTestID: UUID? = generation
        var state = ConnectionTestState.testing

        inFlightTestID = nil
        state = .idle
        if shouldApplyConnectionTestCompletion(inFlightTestID: inFlightTestID, testGeneration: generation) {
            state = .success
        }

        #expect(state == .idle)
    }

    @Test func resolvedServiceModeDefaultsToExternalWhenConfigModeUnset() {
        #expect(resolvedServiceMode(for: AppConfig(serviceMode: nil)) == .external)
    }

    @Test func resolvedServiceModeUsesBundledConfigMode() {
        #expect(resolvedServiceMode(for: AppConfig(serviceMode: .bundled)) == .bundled)
    }

    @Test func resolvedServiceModeUsesExternalConfigMode() {
        #expect(resolvedServiceMode(for: AppConfig(serviceMode: .external)) == .external)
    }

    @Test func permissionsAreDoneRequiresInitialCheckAndEitherPermission() {
        let missingInitialCheck = makeState()
        missingInitialCheck.initialPermissionCheckComplete = false
        missingInitialCheck.capture.publishScreenRecordingPermission(.granted)
        missingInitialCheck.microphoneAuthorizationCause = .authorized
        #expect(!missingInitialCheck.permissionsAreDone)

        let missingScreen = makeState()
        missingScreen.initialPermissionCheckComplete = true
        missingScreen.capture.publishScreenRecordingPermission(.notGranted)
        missingScreen.microphoneAuthorizationCause = .authorized
        #expect(missingScreen.permissionsAreDone)

        let missingMicrophone = makeState()
        missingMicrophone.initialPermissionCheckComplete = true
        missingMicrophone.capture.publishScreenRecordingPermission(.granted)
        missingMicrophone.microphoneAuthorizationCause = .denied
        #expect(missingMicrophone.permissionsAreDone)

        let done = makeState()
        done.initialPermissionCheckComplete = true
        done.capture.publishScreenRecordingPermission(.granted)
        done.microphoneAuthorizationCause = .authorized
        #expect(done.permissionsAreDone)
    }

    @Test func menubarPresentationComposesSnapshotAppStateInputs() {
        let state = makeState(config: configuredExternal())
        state.initialPermissionCheckComplete = true
        state.capture.publishScreenRecordingPermission(.granted)
        state.microphoneAuthorizationCause = .authorized
        state.isRecording = true
        state.uploadCoordinator.status = .synced

        let presentation = state.menubarPresentation(
            durableUpdateStatus: .available(version: "1.3.9", releaseNotes: nil)
        )

        // A dormant snapshot owner has no live route; stale sync cannot make it green.
        #expect(presentation.observation == .offline)
        #expect(presentation.attention == .updateAvailable)
        #expect(presentation.icon == .offline)
        #expect(presentation.overlayState == .attention)
    }

    @Test func updateAttentionStatusesPreserveDisconnectedOwnerIcon() {
        let statuses: [(String, DurableUpdateStatus)] = [
            ("available", .available(version: "1.3.9", releaseNotes: nil)),
            ("staged", .staged(version: "1.3.9", releaseNotes: nil)),
            ("deferred", .deferred(version: "1.3.9")),
            ("failedWithAvailable", .failedWithAvailable(version: "1.3.9")),
            ("failed", .failed),
        ]

        for (name, status) in statuses {
            let state = makeState(config: configuredExternal())
            state.initialPermissionCheckComplete = true
            state.capture.publishScreenRecordingPermission(.granted)
            state.microphoneAuthorizationCause = .authorized
            state.isRecording = true
            state.uploadCoordinator.status = .synced

            let presentation = state.menubarPresentation(durableUpdateStatus: status)

            #expect(presentation.icon == .offline, "\(name) should preserve the disconnected owner's icon")
            #expect(presentation.showsAttentionBadge, "\(name) should show the attention badge")
        }
    }

    @Test func runningScreenSessionDoesNotRequireMicrophoneAuthorization() {
        let cases: [(MicrophoneAuthorizationCause, Bool)] = [
            (.authorized, false),
            (.notDetermined, false),
            (.denied, false),
            (.restricted, false),
            (.unknown, false),
        ]

        for (cause, expectsPermissionsAttention) in cases {
            let state = makeState(config: configuredExternal())
            state.initialPermissionCheckComplete = true
            state.capture.publishScreenRecordingPermission(.granted)
            state.microphoneAuthorizationCause = cause
            state.isRecording = true
            state.uploadCoordinator.status = .synced

            let presentation = state.menubarPresentation(durableUpdateStatus: .idle)

            #expect((presentation.attention == .permissions) == expectsPermissionsAttention)
        }
    }

    @Test func aMissingPermissionReachesTheIconOnlyThroughItsTile() {
        let state = makeState(config: configuredExternal())
        state.initialPermissionCheckComplete = true
        state.capture.publishScreenRecordingPermission(.notGranted)
        state.microphoneAuthorizationCause = .notDetermined
        state.isRecording = false
        #expect(state.permissionsNeedAttention)

        let presentation = state.menubarPresentation(durableUpdateStatus: .upToDate)
        #expect(presentation.attention != .permissions)
    }

    @Test func visitedSettingsTabsPersistAndRestore() {
        let key = "SolstoneVisitedSettingsTabs"
        UserDefaults.standard.removeObject(forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }

        let state = makeState()
        state.markSettingsTabVisited(.service)
        state.markSettingsTabVisited(.service)

        #expect(state.visitedSettingsTabs == ["service"])
        #expect(UserDefaults.standard.stringArray(forKey: key) == ["service"])

        let restored = makeState()
        #expect(restored.visitedSettingsTabs == ["service"])
    }

    private func makeState(config: AppConfig = AppConfig(isScreenCaptureEnabled: true, isMicrophoneCaptureEnabled: true)) -> AppState {
        AppState.forSnapshot(config: config)
    }

    private func makeCaptureReady(_ state: AppState) {
        state.initialPermissionCheckComplete = true
        state.isRecording = true
    }

    private func configuredExternal() -> AppConfig {
        AppConfig(isScreenCaptureEnabled: true, isMicrophoneCaptureEnabled: true, serverURL: "https://example.com", serverKey: "key", serviceMode: .external)
    }
}
