// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import Observation
import SolstoneCore

enum FreshJournalState: Equatable, Sendable {
    case idle
    case acquiring(AcquirePhase)
    case launching
    case waitingForJournal
    case failed(JournalHandoffFailure)
}

extension FreshJournalState {
    var ownerStatusMessage: String {
        switch self {
        case .idle:
            return ""
        case .acquiring(let phase):
            return JournalHandoffStep.acquiring(phase).ownerStatusMessage
        case .launching:
            return JournalHandoffStep.launchingJournal.ownerStatusMessage
        case .waitingForJournal:
            return MacStrings.macos_app_finishsettingupinthejournalapp()
        case .failed(let failure):
            return failure.ownerMessage
        }
    }

    var offersJournalAppDownload: Bool {
        if case .failed(let failure) = self {
            return failure.offersJournalAppDownload
        }
        return false
    }

    var isBusy: Bool {
        switch self {
        case .acquiring, .launching, .waitingForJournal:
            return true
        case .idle, .failed:
            return false
        }
    }

    var axState: FreshJournalAXState {
        switch self {
        case .idle:
            return .idle
        case .acquiring:
            return .acquiring
        case .launching:
            return .launching
        case .waitingForJournal:
            return .waitingForJournal
        case .failed:
            return .failed
        }
    }
}

@MainActor
final class InertRunningJournalController: RunningJournalController {
    var installed: URL? = nil
    init(installed: URL? = nil) {
        self.installed = installed
    }
    func installedURL() -> URL? { installed }
    func runningPID() -> pid_t? { nil }
    func terminateRunningJournal() -> Bool { false }
    func launchJournal(at url: URL) throws {}
    func launchJournalActivating(at url: URL) throws {}
}

@MainActor
final class InertTrustVerifier: TrustVerifier {
    func verifyJournalApp(at url: URL, variant _: JournalAppTrustVariant) async throws {}
}

@MainActor
struct FreshJournalFlowDependencies {
    var acquirer: JournalAppAcquirer?
    var runningJournal: any RunningJournalController
    var trustVerifier: any TrustVerifier

    @MainActor
    static func live(defaults: UserDefaults = .standard) -> FreshJournalFlowDependencies {
        let trustVerifier = LiveTrustVerifier()
        let runningJournal = LiveRunningJournalController()
        return FreshJournalFlowDependencies(
            acquirer: .live(defaults: defaults, trustVerifier: trustVerifier, runningJournal: runningJournal),
            runningJournal: runningJournal,
            trustVerifier: trustVerifier
        )
    }

    @MainActor
    static func inert(
        installedURL: URL? = nil,
        runningJournal: any RunningJournalController = InertRunningJournalController(),
        trustVerifier: any TrustVerifier = InertTrustVerifier()
    ) -> FreshJournalFlowDependencies {
        let runner = (installedURL != nil && runningJournal is InertRunningJournalController)
            ? InertRunningJournalController(installed: installedURL)
            : runningJournal
        return FreshJournalFlowDependencies(
            acquirer: nil,
            runningJournal: runner,
            trustVerifier: trustVerifier
        )
    }

    @MainActor
    init(
        acquirer: JournalAppAcquirer? = nil,
        runningJournal: any RunningJournalController,
        trustVerifier: any TrustVerifier
    ) {
        self.acquirer = acquirer
        self.runningJournal = runningJournal
        self.trustVerifier = trustVerifier
    }
}

@MainActor
@Observable
final class FreshJournalFlow {
    private(set) var state: FreshJournalState = .idle

    @ObservationIgnored
    private let dependencies: FreshJournalFlowDependencies
    @ObservationIgnored
    private let resolveTrustedJournalOverride: (@MainActor () async throws -> URL)?

    init(
        dependencies: FreshJournalFlowDependencies,
        resolveTrustedJournalOverride: (@MainActor () async throws -> URL)? = nil
    ) {
        self.dependencies = dependencies
        self.resolveTrustedJournalOverride = resolveTrustedJournalOverride
    }

    func trustedInstalledJournalURL() async -> URL? {
        if let installed = dependencies.runningJournal.installedURL(),
           (try? await dependencies.trustVerifier.verifyJournalApp(at: installed, variant: .installed)) != nil {
            return installed
        }
        return nil
    }

    func resolveTrustedJournal() async throws -> URL {
        if let resolveTrustedJournalOverride {
            return try await resolveTrustedJournalOverride()
        }
        if let installed = await trustedInstalledJournalURL() {
            return installed
        } else {
            guard let acquirer = dependencies.acquirer else {
                throw JournalHandoffFailure.trustFailed(MacStrings.macos_app_noacquireravailable())
            }
            return try await acquirer.acquire { phase in
                self.state = .acquiring(phase)
            }
        }
    }

    func launchTrustedJournal(at trustedURL: URL) async throws {
        state = .launching
        do {
            try await dependencies.runningJournal.launchJournalActivating(at: trustedURL)
        } catch {
            state = .idle
            throw error
        }
        state = .waitingForJournal
    }
}
