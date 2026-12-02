// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc
//
// Accessibility identifiers and tokens are sourced from AXID.swift and this file.
// ax-contract.json is generated from those Swift sources with `make ax-contract`,
// and `make ci` gates drift. Consumers must import the generated contract instead
// of hardcoding identifiers or token lists.

import SwiftUI
import SolstoneCore

public enum ObsidianSourceAXState: String, CaseIterable, Sendable {
    case off, on, paused, confirming
    case waitingForJournalUpdate = "waiting_for_journal_update"
    case needsAttention = "needs_attention"

    public var axToken: String { rawValue }
}

internal enum SetupScreenFrameAXState: String, CaseIterable {
    case live
    case off
}

internal enum AXPermissionState: CaseIterable, Equatable, Sendable {
    case granted
    case denied
    case waiting
    case unavailable
}

internal enum MenubarIconState: CaseIterable {
    case recording
    case offline
    case paused
    case error
    case connecting
    case attention

    var iconName: String {
        switch self {
        case .recording:
            return "sol-ring-template"
        case .offline:
            return "sol-ring-icon-offline-template"
        case .paused:
            return "sol-ring-icon-paused-template"
        case .error:
            return "sol-ring-icon-error-template"
        case .connecting:
            return "sol-ring-icon-connecting-template"
        case .attention:
            return "sol-ring-icon-attention-template"
        }
    }
}

internal struct MenubarHelpLegendEntry: Equatable {
    let state: MenubarIconState
    let accessibilityIdentifier: String
    let label: String
}

extension MenubarIconState {
    static let helpLegend: [MenubarHelpLegendEntry] = [
        MenubarHelpLegendEntry(
            state: .recording,
            accessibilityIdentifier: AXID.Settings.Help.iconStateRecording,
            label: UICopy.SETTINGS_HELP_ICON_RECORDING
        ),
        MenubarHelpLegendEntry(
            state: .connecting,
            accessibilityIdentifier: AXID.Settings.Help.iconStateConnecting,
            label: UICopy.SETTINGS_HELP_ICON_CONNECTING
        ),
        MenubarHelpLegendEntry(
            state: .paused,
            accessibilityIdentifier: AXID.Settings.Help.iconStatePaused,
            label: UICopy.SETTINGS_HELP_ICON_PAUSED
        ),
        MenubarHelpLegendEntry(
            state: .attention,
            accessibilityIdentifier: AXID.Settings.Help.iconStateAttention,
            label: UICopy.SETTINGS_HELP_ICON_ATTENTION
        ),
        MenubarHelpLegendEntry(
            state: .offline,
            accessibilityIdentifier: AXID.Settings.Help.iconStateOffline,
            label: UICopy.SETTINGS_HELP_ICON_OFFLINE
        ),
        MenubarHelpLegendEntry(
            state: .error,
            accessibilityIdentifier: AXID.Settings.Help.iconStateError,
            label: UICopy.SETTINGS_HELP_ICON_ERROR
        )
    ]
}

internal enum MenubarIconOverlayState: CaseIterable {
    case none
    case attention
}

internal struct MenubarBadgeTreatment: Equatable {
    enum Tint: Equatable {
        case adaptiveInk
        case solOrange
        case accentColor
    }

    enum Mark: Equatable {
        case symbol(name: String, pointSize: CGFloat, tint: Tint)
        case dot(diameter: CGFloat, tint: Tint)
    }

    let haloDiameter: CGFloat
    let haloTint: Tint
    let mark: Mark
}

internal struct MenubarIconOverlayPresentation: Equatable {
    let axToken: String
    let badgeTreatment: MenubarBadgeTreatment?
}

internal enum MenubarStatusRowState: CaseIterable {
    case stopped
    case permissions
    case error
    case starting
    case journalMigrationNeeded
    case connectionWaiting
    case localOnly
    case syncPaused
    case offline
    case paused
    case protectedVideo
    case observing
    case awaitingMarkConfirmation
}

internal enum SettingsObservationAXState: CaseIterable {
    case off
    case observing
    case connecting
    case paused
    case protectedVideo
    case notReaching
    case noJournal
    case attention
    case savedLocally
    case error
    case awaitingMarkConfirmation

    init(_ rowState: MenubarStatusRowState) {
        switch rowState {
        case .stopped:
            self = .off
        case .observing:
            self = .observing
        case .starting:
            self = .connecting
        case .connectionWaiting:
            self = .connecting
        case .paused:
            self = .paused
        case .protectedVideo:
            self = .protectedVideo
        case .syncPaused:
            self = .notReaching
        case .localOnly:
            self = .noJournal
        case .journalMigrationNeeded:
            self = .attention
        case .permissions:
            self = .attention
        case .offline:
            self = .savedLocally
        case .error:
            self = .error
        case .awaitingMarkConfirmation:
            self = .awaitingMarkConfirmation
        }
    }
}

internal enum SetupCheckRowAXState: CaseIterable {
    case ready
    case needsAttention
    case notRequired
    case checking
    case unavailable
}

internal enum SetupGroupVerdictAXState: CaseIterable {
    case ready
    case needsAttention
    case someUnavailable
}

internal enum LastJournalDeliveryAXState: CaseIterable, Equatable, Sendable {
    case delivered
    case noDeliveryYet
    case notLinked
    case unavailable
}

internal enum LastJournalContactAXState: CaseIterable, Equatable, Sendable {
    case connected
    case noConnectionYet
    case notLinked
    case unavailable
}

internal enum DiagnosticCaptureAXState: CaseIterable, Equatable, Sendable {
    case on
    case paused
    case off
    case error
}

internal enum DiagnosticCopyAXState: CaseIterable, Equatable, Sendable {
    case idle
    case copied
    case failed
}

internal enum LogExportAXState: CaseIterable, Equatable, Sendable {
    case idle
    case working
    case empty
    case ready
    case partial
    case failed
    case write_failed
}

internal enum PairingConnectionAXState: CaseIterable {
    case disconnected
    case connecting
    case connected
    case notEntitled
    case revoked
    case loopbackUnavailable
    case keychainUnavailable
    case noRoute
    case unreachable
    case mismatch
    case notServing
}

internal enum JournalHandoffAXState: CaseIterable {
    case idle
    case acquiring
    case checkingRunningJournal
    case writingHandoff
    case launchingJournal
    case waitingForAdoption
    case authGate
    case flippingToExternal
    case triggeringSyncDrain
    case completed
    case failed
    case aborted
}

internal enum FreshJournalAXState: CaseIterable {
    case idle
    case acquiring
    case launching
    case waitingForJournal
    case failed
}

internal enum LocalJournalDiscoveryAXState: CaseIterable {
    case searching
    case foundRunning
    case foundOnDisk
    case notFound
}

extension UploadCoordinator.Status {
    public static let axTokens = [
        "not_synced",
        "syncing",
        "synced",
        "uploading",
        "retrying",
        "awaiting_tunnel",
        "offline",
        "blocked"
    ]

    var axToken: String {
        switch self {
        case .notSynced:
            return "not_synced"
        case .syncing:
            return "syncing"
        case .synced:
            return "synced"
        case .uploading:
            return "uploading"
        case .retrying:
            return "retrying"
        case .awaitingTunnel:
            return "awaiting_tunnel"
        case .offline:
            return "offline"
        case .blocked:
            return "blocked"
        }
    }
}

extension ConnectionTestState {
    public static let axTokens = [
        "idle",
        "testing",
        "success",
        "failure"
    ]

    var axToken: String {
        switch self {
        case .idle:
            return "idle"
        case .testing:
            return "testing"
        case .success:
            return "success"
        case .failure:
            return "failure"
        }
    }
}

extension PairingFlowState {
    static let axTokens = [
        "idle",
        "pairing",
        "switch_confirm_pending",
        "switch_mark_pending",
        "switch_declined",
        "paired",
        "already_connected",
        "switched",
        "save_failed",
        "failed"
    ]

    var axToken: String {
        switch self {
        case .idle:
            return "idle"
        case .pairing:
            return "pairing"
        case .switchConfirmPending:
            return "switch_confirm_pending"
        case .switchMarkPending:
            return "switch_mark_pending"
        case .switchDeclined:
            return "switch_declined"
        case .paired:
            return "paired"
        case .alreadyConnected:
            return "already_connected"
        case .switched:
            return "switched"
        case .saveFailed:
            return "save_failed"
        case .failed:
            return "failed"
        }
    }
}

extension PairingFailure {
    static let axTokens = [
        "stale_link",
        "home_unreachable",
        "relay_unauthorized",
        "instance_mismatch",
        "network",
        "connection_dropped",
        "invalid_link",
        "local_setup",
        "local_network_denied"
    ]

    var axToken: String {
        switch self {
        case .staleLink:
            return "stale_link"
        case .homeUnreachable:
            return "home_unreachable"
        case .relayUnauthorized:
            return "relay_unauthorized"
        case .instanceMismatch:
            return "instance_mismatch"
        case .network:
            return "network"
        case .connectionDropped:
            return "connection_dropped"
        case .invalidLink:
            return "invalid_link"
        case .localSetup:
            return "local_setup"
        case .localNetworkDenied:
            return "local_network_denied"
        }
    }
}

extension PairingConnectionAXState {
    static let axTokens = [
        "disconnected",
        "connecting",
        "connected",
        "not_entitled",
        "revoked",
        "loopback_unavailable",
        "keychain_unavailable",
        "no_route",
        "unreachable",
        "mismatch",
        "not_serving"
    ]

    var axToken: String {
        switch self {
        case .disconnected:
            return "disconnected"
        case .connecting:
            return "connecting"
        case .connected:
            return "connected"
        case .notEntitled:
            return "not_entitled"
        case .revoked:
            return "revoked"
        case .loopbackUnavailable:
            return "loopback_unavailable"
        case .keychainUnavailable:
            return "keychain_unavailable"
        case .noRoute:
            return "no_route"
        case .unreachable:
            return "unreachable"
        case .mismatch:
            return "mismatch"
        case .notServing:
            return "not_serving"
        }
    }
}

extension JournalHandoffAXState {
    var axToken: String {
        switch self {
        case .idle:
            return "idle"
        case .acquiring:
            return "acquiring"
        case .checkingRunningJournal:
            return "checking_running_journal"
        case .writingHandoff:
            return "writing_handoff"
        case .launchingJournal:
            return "launching_journal"
        case .waitingForAdoption:
            return "waiting_for_adoption"
        case .authGate:
            return "auth_gate"
        case .flippingToExternal:
            return "flipping_to_external"
        case .triggeringSyncDrain:
            return "triggering_sync_drain"
        case .completed:
            return "completed"
        case .failed:
            return "failed"
        case .aborted:
            return "aborted"
        }
    }
}

extension FreshJournalAXState {
    var axToken: String {
        switch self {
        case .idle:
            return "idle"
        case .acquiring:
            return "acquiring"
        case .launching:
            return "launching"
        case .waitingForJournal:
            return "waiting_for_journal"
        case .failed:
            return "failed"
        }
    }
}

extension LocalJournalDiscoveryAXState {
    var axToken: String {
        switch self {
        case .searching:
            return "searching"
        case .foundRunning:
            return "found_running"
        case .foundOnDisk:
            return "found_on_disk"
        case .notFound:
            return "not_found"
        }
    }
}

extension JournalWindowAXState {
    var axToken: String {
        switch self {
        case .held:
            return "held"
        case .loading:
            return "loading"
        case .loaded:
            return "loaded"
        case .error:
            return "error"
        case .linkDown:
            return "link_down"
        case .socialJoinHeld:
            return "social_join_held"
        }
    }
}

extension AXPermissionState {
    var axToken: String {
        switch self {
        case .granted:
            return "granted"
        case .denied:
            return "denied"
        case .waiting:
            return "waiting"
        case .unavailable:
            return "unavailable"
        }
    }
}

extension SetupCheckRowAXState {
    var axToken: String {
        switch self {
        case .ready:
            return "ready"
        case .needsAttention:
            return "needs_attention"
        case .notRequired:
            return "not_required"
        case .checking:
            return "checking"
        case .unavailable:
            return "unavailable"
        }
    }
}

extension SetupGroupVerdictAXState {
    var axToken: String {
        switch self {
        case .ready:
            return "ready"
        case .needsAttention:
            return "needs_attention"
        case .someUnavailable:
            return "some_unavailable"
        }
    }
}

extension LastJournalDeliveryAXState {
    var axToken: String {
        switch self {
        case .delivered:
            return "delivered"
        case .noDeliveryYet:
            return "no_delivery_yet"
        case .notLinked:
            return "not_linked"
        case .unavailable:
            return "unavailable"
        }
    }
}

extension LastJournalContactAXState {
    var axToken: String {
        switch self {
        case .connected:
            return "connected"
        case .noConnectionYet:
            return "no_connection_yet"
        case .notLinked:
            return "not_linked"
        case .unavailable:
            return "unavailable"
        }
    }
}

extension DiagnosticCaptureAXState {
    var axToken: String {
        switch self {
        case .on:
            return "on"
        case .paused:
            return "paused"
        case .off:
            return "off"
        case .error:
            return "error"
        }
    }
}

extension DiagnosticCopyAXState {
    var axToken: String {
        switch self {
        case .idle:
            return "idle"
        case .copied:
            return "copied"
        case .failed:
            return "failed"
        }
    }
}

extension LogExportAXState {
    var axToken: String {
        switch self {
        case .idle:
            return "idle"
        case .working:
            return "working"
        case .empty:
            return "empty"
        case .ready:
            return "ready"
        case .partial:
            return "partial"
        case .failed:
            return "failed"
        case .write_failed:
            return "write_failed"
        }
    }
}

extension MenubarIconState {
    var axToken: String {
        switch self {
        case .recording:
            return "on"
        case .offline:
            return "offline"
        case .paused:
            return "paused"
        case .error:
            return "error"
        case .connecting:
            return "connecting"
        case .attention:
            return "attention"
        }
    }
}

extension MenubarIconOverlayState {
    var presentation: MenubarIconOverlayPresentation {
        switch self {
        case .none:
            return MenubarIconOverlayPresentation(
                axToken: "none",
                badgeTreatment: nil
            )
        case .attention:
            return MenubarIconOverlayPresentation(
                axToken: "attention",
                badgeTreatment: MenubarBadgeTreatment(
                    haloDiameter: 9.6,
                    haloTint: .adaptiveInk,
                    mark: .symbol(name: "exclamationmark.circle.fill", pointSize: 8, tint: .solOrange)
                )
            )
        }
    }

    var badgeTreatment: MenubarBadgeTreatment? {
        presentation.badgeTreatment
    }

    var axToken: String {
        presentation.axToken
    }
}

extension MenubarStatusRowState {
    var iconState: MenubarIconState {
        switch self {
        case .stopped:
            return .paused
        // A mac taking things in with no journal paired yet is running: the paused glyph is for
        // a pause or every source off, never for a missing journal.
        case .observing, .awaitingMarkConfirmation, .localOnly:
            return .recording
        case .starting, .connectionWaiting:
            return .connecting
        case .paused, .protectedVideo, .syncPaused:
            return .paused
        case .journalMigrationNeeded, .permissions:
            return .attention
        case .offline:
            return .offline
        case .error:
            return .error
        }
    }
}

extension MenubarStatusRowState {
    var axToken: String {
        switch self {
        case .stopped:
            return "off"
        case .permissions:
            return "permissions"
        case .error:
            return "error"
        case .starting:
            return "starting"
        case .journalMigrationNeeded:
            return "journal_migration_needed"
        case .connectionWaiting:
            return "connection_waiting"
        case .localOnly:
            return "local_only"
        case .syncPaused:
            return "sync_paused"
        case .offline:
            return "offline"
        case .paused:
            return "paused"
        case .protectedVideo:
            return "protected_video"
        case .observing:
            return "on"
        case .awaitingMarkConfirmation:
            return "awaiting_mark_confirmation"
        }
    }
}

extension SettingsObservationAXState {
    var axToken: String {
        switch self {
        case .off:
            return "off"
        case .observing:
            return "on"
        case .connecting:
            return "connecting"
        case .paused:
            return "paused"
        case .protectedVideo:
            return "protected_video"
        case .notReaching:
            return "on_not_reaching"
        case .noJournal:
            return "on_no_journal"
        case .attention:
            return "attention"
        case .savedLocally:
            return "on_saved_locally"
        case .error:
            return "error"
        case .awaitingMarkConfirmation:
            return "on_awaiting_mark_confirmation"
        }
    }

    var headline: String {
        switch self {
        case .off:
            return MacStrings.macos_desktop_shared_app_microphonemodeoff()
        case .observing:
            return UICopy.SETTINGS_OBSERVATION_OBSERVING
        case .connecting:
            return UICopy.SETTINGS_OBSERVATION_CONNECTING
        case .paused:
            return UICopy.SETTINGS_OBSERVATION_PAUSED
        case .protectedVideo:
            return UICopy.SETTINGS_OBSERVATION_PROTECTED_VIDEO
        case .notReaching:
            return UICopy.SETTINGS_OBSERVATION_NOT_REACHING
        case .noJournal:
            return UICopy.SETTINGS_OBSERVATION_NO_JOURNAL
        case .attention:
            return UICopy.SETTINGS_OBSERVATION_ATTENTION
        case .savedLocally:
            return UICopy.SETTINGS_OBSERVATION_SAVED_LOCALLY
        case .error:
            return UICopy.SETTINGS_OBSERVATION_ERROR
        case .awaitingMarkConfirmation:
            return UICopy.JOURNAL_MARK_HELD
        }
    }
}

extension SettingsView.SidebarBadgeState {
    var axToken: String {
        switch self {
        case .attention:
            return "attention"
        case .done:
            return "done"
        case .blank:
            return "none"
        }
    }
}

func axIntegerString(_ value: Int) -> String {
    String(value)
}

#if SOLSTONE_BROWSER_INTAKE_PREVIEW
public enum BrowserProfileAXState: String, CaseIterable, Sendable {
    case connected
    case lastSeen = "last_seen"
    case needsAppUpdate = "needs_app_update"
    case needsExtensionUpdate = "needs_extension_update"
    case none
    public var axToken: String { rawValue }
}

extension BrowserHostRegistrationState {
    public static let axTokens = [
        "ready",
        "changed",
        "refused",
        "unknown"
    ]

    public var axToken: String {
        switch self {
        case .ready: return "ready"
        case .changed: return "changed"
        case .refused: return "refused"
        case .unknown: return "unknown"
        }
    }
}

public enum BrowserRetiredAXState: String, CaseIterable, Sendable {
    case unknown, empty, held, confirming, discarding, discarded, failed
    public var axToken: String { rawValue }
}

public enum BrowserRepairAXState: String, CaseIterable, Sendable {
    case idle
    case inFlight = "in_flight"
    case repaired
    case failed

    public static let axTokens = [
        "idle",
        "in_flight",
        "repaired",
        "failed"
    ]

    public var axToken: String { rawValue }
}

/// Whether the owner has turned the solstone extension on in Safari.
public enum SafariExtensionAXState: String, CaseIterable, Sendable {
    case on
    case off
    case unknown

    public static let axTokens = [
        "on",
        "off",
        "unknown"
    ]

    public var axToken: String { rawValue }
}

public enum BrowserStoreLaunchAXState: String, CaseIterable, Sendable {
    case disabled
    case opened
    case failed

    public static let axTokens = [
        "disabled",
        "opened",
        "failed"
    ]

    public var axToken: String { rawValue }
}
#endif
