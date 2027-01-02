// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import Darwin
import Foundation
import JournalMarkKit
import Observation
import os
import SolstoneCore
import Sparkle
import UpdateKit

enum AcquirePhase: Equatable, Sendable {
    case fetchingAppcast
    case selectingLatestSparkleVersion
    case validatingLength
    case downloadingDMG
    case verifyingEdDSA
    case mountingDMG
    case verifyingJournalAppTrust
    case installingToApplications
    case clearingQuarantine
    case cleaningTemporaryFiles
}

enum JournalHandoffStep: Equatable, Sendable {
    case idle
    case acquiring(AcquirePhase)
    case checkingRunningJournal
    case writingHandoff
    case launchingJournal
    case waitingForAdoption
    case authGate
    case flippingToExternal
    case triggeringSyncDrain
    case completed
    case failed(JournalHandoffFailure)
    case aborted(JournalHandoffFailure)
}

extension JournalHandoffStep {
    var offersJournalAppDownload: Bool {
        switch self {
        case .failed(let failure), .aborted(let failure):
            return failure.offersJournalAppDownload
        default:
            return false
        }
    }

    var ownerStatusMessage: String {
        switch self {
        case .idle:
            return MacStrings.macos_migration_readytomoveyourjournalintoits()
        case .acquiring(.fetchingAppcast),
             .acquiring(.selectingLatestSparkleVersion),
             .acquiring(.validatingLength):
            return MacStrings.macos_migration_checkingforthejournalapp()
        case .acquiring(.downloadingDMG):
            return MacStrings.macos_migration_gettingthejournalapp()
        case .acquiring(.verifyingEdDSA),
             .acquiring(.mountingDMG),
             .acquiring(.verifyingJournalAppTrust):
            return MacStrings.macos_migration_checkingthejournalapp()
        case .acquiring(.installingToApplications),
             .acquiring(.clearingQuarantine),
             .acquiring(.cleaningTemporaryFiles):
            return MacStrings.macos_migration_installingthejournalapp()
        case .checkingRunningJournal:
            return MacStrings.macos_migration_gettingjournalready()
        case .writingHandoff:
            return MacStrings.macos_migration_preparingyourjournal()
        case .launchingJournal:
            return MacStrings.macos_migration_openingjournal()
        case .waitingForAdoption:
            return MacStrings.macos_migration_waitingforjournaltofinishsetup()
        case .authGate:
            return MacStrings.macos_migration_checkingthesavedjournalkey()
        case .flippingToExternal:
            return MacStrings.macos_migration_linkingsolstonetothejournalapp()
        case .triggeringSyncDrain:
            return MacStrings.macos_migration_sendingkeptsegmentstoyourjournal()
        case .completed:
            return MacStrings.macos_migration_yourjournalappisready()
        case .failed(let failure), .aborted(let failure):
            return failure.ownerMessage
        }
    }

    var axState: JournalHandoffAXState {
        switch self {
        case .idle:
            return .idle
        case .acquiring:
            return .acquiring
        case .checkingRunningJournal:
            return .checkingRunningJournal
        case .writingHandoff:
            return .writingHandoff
        case .launchingJournal:
            return .launchingJournal
        case .waitingForAdoption:
            return .waitingForAdoption
        case .authGate:
            return .authGate
        case .flippingToExternal:
            return .flippingToExternal
        case .triggeringSyncDrain:
            return .triggeringSyncDrain
        case .completed:
            return .completed
        case .failed:
            return .failed
        case .aborted:
            return .aborted
        }
    }
}

enum JournalHandoffFailure: Error, Equatable, Sendable {
    case missingJournalPath
    case journalPathMissing(String)
    case unsupportedArchitecture
    case feedLag
    case updateAuthFailed(String)
    case applicationsDirectoryUnavailable
    case applicationsDirectoryUnwritable
    case feedNotYetPublished
    case appcastUnavailable(String)
    case invalidAppcast(String)
    case missingLength
    case nonIntegerLength(String)
    case lengthExceedsCap(length: Int64, cap: Int64)
    case lengthMismatch(expected: Int64, actual: Int64)
    case invalidSignature
    case signatureVerificationFailed
    case mountFailed(String)
    case trustFailed(String)
    case installFailed(String)
    case runningJournalWouldNotQuit
    case launchFailed(String)
    case adoptionTimedOut
    case initProbeFailed(String)
    case authenticationFailed(String)
    case writeHandoffFailed(String)
    case cancelled

    var isAbort: Bool {
        switch self {
        case .missingJournalPath,
             .journalPathMissing,
             .runningJournalWouldNotQuit,
             .authenticationFailed,
             .cancelled:
            return true
        default:
            return false
        }
    }

    /// A standard account can't write /Applications, so the owner installs the
    /// journal app by hand and the retry picks it up by bundle id.
    var offersJournalAppDownload: Bool {
        self == .applicationsDirectoryUnwritable
    }

    var ownerMessage: String {
        switch self {
        case .applicationsDirectoryUnavailable:
            return MacStrings.macos_migration_couldntfindapplicationssolstonedidnot()
        case .applicationsDirectoryUnwritable:
            return UICopy.SETUP_COULDNT_INSTALL_JOURNAL_APP
        case .feedNotYetPublished:
            return MacStrings.macos_migration_thejournalappisntavailableyet()
        case .runningJournalWouldNotQuit:
            return MacStrings.macos_migration_journalisstillopenquitjournaland()
        case .missingJournalPath, .journalPathMissing:
            return MacStrings.macos_migration_solstonecouldntfindyourjournalfolder()
        case .authenticationFailed:
            return MacStrings.macos_migration_thisjournaldidntacceptsolstones()
        case .adoptionTimedOut:
            return MacStrings.macos_migration_journaldidntfinishsetupintime()
        case .cancelled:
            return MacStrings.macos_migration_journalhandoffstoppedsolstonedidnotchange()
        case .unsupportedArchitecture,
             .feedLag,
             .updateAuthFailed,
             .appcastUnavailable,
             .invalidAppcast,
             .missingLength,
             .nonIntegerLength,
             .lengthExceedsCap,
             .lengthMismatch,
             .invalidSignature,
             .signatureVerificationFailed,
             .mountFailed,
             .trustFailed,
             .installFailed,
             .launchFailed,
             .initProbeFailed,
             .writeHandoffFailed:
            return MacStrings.macos_migration_journalhandoffcouldntfinishsolstonedid()
        }
    }
}

enum ExistingHandoff: Equatable, Sendable {
    case none
    case migration
    case foreign
}

struct JournalHandoffResumeProbes: Equatable, Sendable {
    var serviceMode: ServiceMode?
    var journalPath: String?
    var installedTrusted: Bool
    var running: Bool
    var existingHandoff: ExistingHandoff
    var setupComplete: Bool

    init(
        serviceMode: ServiceMode?,
        journalPath: String?,
        installedTrusted: Bool,
        running: Bool,
        existingHandoff: ExistingHandoff,
        setupComplete: Bool
    ) {
        self.serviceMode = serviceMode
        self.journalPath = journalPath
        self.installedTrusted = installedTrusted
        self.running = running
        self.existingHandoff = existingHandoff
        self.setupComplete = setupComplete
    }
}

func deriveResumeState(probes: JournalHandoffResumeProbes) -> JournalHandoffStep {
    if probes.serviceMode == .external {
        return .completed
    }

    guard let journalPath = probes.journalPath?.trimmingCharacters(in: .whitespacesAndNewlines),
          !journalPath.isEmpty
    else {
        return .aborted(.missingJournalPath)
    }
    _ = journalPath

    guard probes.installedTrusted else {
        return .acquiring(.fetchingAppcast)
    }

    if probes.setupComplete {
        return .authGate
    }

    switch probes.existingHandoff {
    case .foreign:
        return .writingHandoff
    case .none:
        return probes.running ? .authGate : .writingHandoff
    case .migration:
        return probes.running ? .waitingForAdoption : .launchingJournal
    }
}

@MainActor
protocol AppcastClient {
    func fetchAppcast(from url: URL) async throws -> Data
}

@MainActor
protocol DMGDownloader {
    func downloadDMG(from url: URL, expectedLength: Int64, maxBytes: Int64) async throws -> URL
}

@MainActor
protocol DiskImageMounter {
    func mount(dmgURL: URL) async throws -> MountedDiskImage
    func detach(_ image: MountedDiskImage) async
}

enum JournalAppTrustVariant: Equatable, Sendable {
    case installed
    case downloaded
}

@MainActor
protocol TrustVerifier {
    func verifyJournalApp(at url: URL, variant: JournalAppTrustVariant) async throws
}

@MainActor
protocol InitProbe {
    func probeSetupComplete() async throws -> JournalInitSetupProbe
}

@MainActor
protocol ConnectionTester {
    func testPairedIngestConnection(appState: AppState) async -> String?
}

@MainActor
protocol RunningJournalController: AnyObject {
    func installedURL() -> URL?
    func runningPID() -> pid_t?
    func terminateRunningJournal() -> Bool
    func launchJournal(at url: URL) throws
    /// Returns once the journal app is open, and throws when it isn't, such as when the owner
    /// presses Cancel on macOS's "downloaded from the Internet" question.
    func launchJournalActivating(at url: URL) async throws
}

@MainActor
protocol ConfigFlipper: AnyObject {
    func flipToExternal(appState: AppState)
    func triggerSync(appState: AppState)
}

struct MountedDiskImage: Equatable, Sendable {
    let mountPoint: URL
    let journalAppURL: URL
}

struct AppcastItem: Equatable, Sendable {
    let version: Int
    let shortVersionString: String?
    let url: URL
    let length: Int64
    let mimeType: String
    let edSignature: String
}

struct JournalHandoffDependencies {
    var appcastClient: any AppcastClient
    var appcastFeedResolver: @MainActor @Sendable () -> JournalHandoffFeedSelection
    var updateAuthClient: any JournalUpdateAuthClient
    var updateAuthVerifier: any JournalUpdateAuthVerifier
    var hostArchProvider: @Sendable () -> String?
    var downloader: any DMGDownloader
    var mounter: any DiskImageMounter
    var trustVerifier: any TrustVerifier
    var initProbe: any InitProbe
    var connectionTester: any ConnectionTester
    var runningJournal: any RunningJournalController
    var configFlipper: any ConfigFlipper
    var handoffFileURL: URL
    var applicationsURL: URL
    var publicEDKeyBase64: String
    var maxDMGBytes: Int64
    var adoptionTimeout: Duration
    var adoptionPollInterval: Duration
    var runningTerminationTimeout: Duration
    var runningTerminationPollInterval: Duration
    var fileManager: FileManager
    var now: @Sendable () -> Date
    /// The fallback observer name when the config has none. Read off the main thread:
    /// see `SPLPairingDefaults.deviceLabelOffMainThread`.
    var readHostName: @Sendable () -> String = { SPLPairingDefaults.deviceLabel }

    @MainActor
    static func live(defaults: UserDefaults = .standard) -> JournalHandoffDependencies {
        JournalHandoffDependencies(
            appcastClient: LiveAppcastClient(),
            appcastFeedResolver: { JournalHandoffFeed.resolve(defaults: defaults) },
            updateAuthClient: LiveJournalUpdateAuthClient(),
            updateAuthVerifier: LiveJournalUpdateAuthVerifier(),
            hostArchProvider: { SolstoneCoreAbout.nativeMacOSArch() },
            downloader: LiveDMGDownloader(),
            mounter: LiveDiskImageMounter(),
            trustVerifier: LiveTrustVerifier(),
            initProbe: LiveInitProbe(),
            connectionTester: LiveConnectionTester(),
            runningJournal: LiveRunningJournalController(),
            configFlipper: LiveConfigFlipper(),
            handoffFileURL: JournalHandoffFile.url(),
            applicationsURL: URL(fileURLWithPath: "/Applications", isDirectory: true),
            publicEDKeyBase64: Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String
                ?? JournalHandoffConstants.productionPublicEDKeyBase64,
            maxDMGBytes: JournalHandoffConstants.maxDMGBytes,
            adoptionTimeout: .seconds(900),
            adoptionPollInterval: .seconds(1),
            runningTerminationTimeout: .seconds(15),
            runningTerminationPollInterval: .milliseconds(250),
            fileManager: .default,
            now: Date.init
        )
    }

    @MainActor
    func makeAcquirer() -> JournalAppAcquirer {
        JournalAppAcquirer(
            appcastFeedResolver: appcastFeedResolver,
            appcastClient: appcastClient,
            updateAuthClient: updateAuthClient,
            updateAuthVerifier: updateAuthVerifier,
            hostArchProvider: hostArchProvider,
            downloader: downloader,
            mounter: mounter,
            trustVerifier: trustVerifier,
            publicEDKeyBase64: publicEDKeyBase64,
            maxDMGBytes: maxDMGBytes,
            applicationsURL: applicationsURL,
            fileManager: fileManager,
            runningJournal: runningJournal,
            runningTerminationTimeout: runningTerminationTimeout,
            runningTerminationPollInterval: runningTerminationPollInterval,
            now: now
        )
    }
}

enum JournalHandoffConstants {
    static let journalBundleIdentifier = "app.solstone.journal"
    static let journalProduct = "solstone-journal-macos"
    static let teamIdentifier = "7QCG8V4M6H"
    static let appcastURL = URL(string: "https://updates.solstone.app/journal-macos/appcast.xml")!
    static let stagingAppcastURLString = "https://staging-updates.solstone.app/journal-macos/appcast.xml"
    static let stagingAppcastURL = URL(string: stagingAppcastURLString)!
    static let handoffFeedOverrideDefaultsKey = "solstone.journal.handoffFeedOverride"
    static let productionPublicEDKeyBase64 = "5EP/CLtfMrN2qC8zWsHeIWcPVPjqFH7hW4m8cGX7Qg0="
    static let provenance = JournalHandoffProvenance.bundledMigration
    static let discoveryCapableJournalBuild = 9
    static let maxDMGBytes: Int64 = 1_073_741_824
}

enum JournalHandoffFeed: Equatable, Sendable {
    case production
    case staging
    case rejectedOverride

    var logDescription: String {
        switch self {
        case .production:
            "production"
        case .staging:
            "staging"
        case .rejectedOverride:
            "rejected override; production"
        }
    }

    static func resolve(defaults: UserDefaults) -> JournalHandoffFeedSelection {
        guard let rawOverride = defaults.object(forKey: JournalHandoffConstants.handoffFeedOverrideDefaultsKey) else {
            return JournalHandoffFeedSelection(url: JournalHandoffConstants.appcastURL, feed: .production)
        }

        guard let override = rawOverride as? String else {
            return JournalHandoffFeedSelection(url: JournalHandoffConstants.appcastURL, feed: .rejectedOverride)
        }

        let trimmedOverride = override.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedOverride == JournalHandoffConstants.stagingAppcastURLString {
            return JournalHandoffFeedSelection(url: JournalHandoffConstants.stagingAppcastURL, feed: .staging)
        }

        return JournalHandoffFeedSelection(url: JournalHandoffConstants.appcastURL, feed: .rejectedOverride)
    }
}

struct JournalHandoffFeedSelection: Equatable, Sendable {
    let url: URL
    let feed: JournalHandoffFeed
}

@MainActor
@Observable
final class JournalHandoffOrchestrator {
    private(set) var step: JournalHandoffStep = .idle {
        didSet {
            guard oldValue != step else { return }
            onStepTransition?(step)
        }
    }

    @ObservationIgnored
    private var task: Task<Void, Never>?
    @ObservationIgnored
    var onStepTransition: (@MainActor (JournalHandoffStep) -> Void)?
    @ObservationIgnored
    private let dependencies: JournalHandoffDependencies

    init(dependencies: JournalHandoffDependencies = .live()) {
        self.dependencies = dependencies
    }

    func start(
        appState: AppState
    ) {
        guard task == nil else { return }

        task = Task { @MainActor [weak self, weak appState] in
            guard let self, let appState else { return }
            defer {
                self.task = nil
            }
            await self.run(appState: appState)
        }
    }

    @discardableResult
    func run(
        appState: AppState
    ) async -> JournalHandoffStep {
        appState.journalHandoffActive = true
        defer { appState.journalHandoffActive = false }

        let resumeStep = await deriveResumeStep(appState: appState)
        step = resumeStep

        if isTerminal(resumeStep) {
            return resumeStep
        }

        do {
            try Task.checkCancellation()

            let trustedAppURL: URL
            switch resumeStep {
            case .acquiring:
                trustedAppURL = try await acquireJournalApp()
            default:
                trustedAppURL = try await installedTrustedJournalURL()
            }

            try await ensureJournalReadyForHandoff(startingFrom: resumeStep, trustedAppURL: trustedAppURL)
            try await writeHandoffIfNeeded(appState: appState)
            try await launchAndWaitForAdoptionIfNeeded(startingFrom: resumeStep, trustedAppURL: trustedAppURL)
            try await performAuthGate(appState: appState)

            step = .flippingToExternal
            dependencies.configFlipper.flipToExternal(appState: appState)

            step = .triggeringSyncDrain
            Logger.upload.info("journal handoff: triggering sync drain after external flip")
            dependencies.configFlipper.triggerSync(appState: appState)

            step = .completed
            Logger.setup.info("journal handoff completed")
            return .completed
        } catch is CancellationError {
            return finish(.cancelled)
        } catch let failure as JournalHandoffFailure {
            return finish(failure)
        } catch {
            return finish(.appcastUnavailable(String(describing: error)))
        }
    }

    func deriveResumeStep(appState: AppState) async -> JournalHandoffStep {
        let installedTrusted: Bool
        if let installed = dependencies.runningJournal.installedURL() {
            installedTrusted = (try? await dependencies.trustVerifier.verifyJournalApp(at: installed, variant: .installed)) != nil
        } else {
            installedTrusted = false
        }

        let setupComplete = (try? await dependencies.initProbe.probeSetupComplete()) == .complete
        let running = dependencies.runningJournal.runningPID() != nil
        let existingHandoff: ExistingHandoff
        if let data = try? Data(contentsOf: dependencies.handoffFileURL) {
            if let decoded = try? JSONDecoder().decode(JournalHandoff.self, from: data) {
                existingHandoff = decoded.provenance == JournalHandoffProvenance.bundledMigration
                    ? .migration
                    : .foreign
            } else {
                existingHandoff = .foreign
            }
        } else {
            existingHandoff = .none
        }
        return solstone.deriveResumeState(probes: JournalHandoffResumeProbes(
            serviceMode: appState.config.serviceMode,
            journalPath: appState.config.journalPath,
            installedTrusted: installedTrusted,
            running: running,
            existingHandoff: existingHandoff,
            setupComplete: setupComplete
        ))
    }

    private func acquireJournalApp() async throws -> URL {
        try await dependencies.makeAcquirer().acquire { phase in
            self.step = .acquiring(phase)
        }
    }

    private func ensureJournalReadyForHandoff(startingFrom resumeStep: JournalHandoffStep, trustedAppURL: URL) async throws {
        if case .authGate = resumeStep {
            return
        }
        if case .launchingJournal = resumeStep {
            return
        }
        if case .waitingForAdoption = resumeStep {
            return
        }

        step = .checkingRunningJournal
        guard dependencies.runningJournal.runningPID() != nil else {
            return
        }

        Logger.setup.info("journal handoff: asking running journal to quit before handoff")
        _ = dependencies.runningJournal.terminateRunningJournal()
        let deadline = ContinuousClock.now.advanced(by: dependencies.runningTerminationTimeout)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if dependencies.runningJournal.runningPID() == nil {
                return
            }
            try await Task.sleep(for: dependencies.runningTerminationPollInterval)
        }

        Logger.setup.error("journal handoff: running journal did not quit before timeout")
        throw JournalHandoffFailure.runningJournalWouldNotQuit
    }

    private func writeHandoffIfNeeded(appState: AppState) async throws {
        if step == .authGate || step == .waitingForAdoption || step == .launchingJournal {
            return
        }
        if dependencies.fileManager.fileExists(atPath: dependencies.handoffFileURL.path) {
            let existingData = try? Data(contentsOf: dependencies.handoffFileURL)
            let existingHandoff = existingData.flatMap {
                try? JSONDecoder().decode(JournalHandoff.self, from: $0)
            }
            if existingHandoff?.provenance == JournalHandoffProvenance.bundledMigration {
                return
            }
        }

        step = .writingHandoff
        guard let journalPath = appState.config.journalPath?.trimmingCharacters(in: .whitespacesAndNewlines),
              !journalPath.isEmpty
        else {
            throw JournalHandoffFailure.missingJournalPath
        }

        var isDirectory: ObjCBool = false
        guard dependencies.fileManager.fileExists(atPath: journalPath, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            throw JournalHandoffFailure.journalPathMissing(journalPath)
        }

        let observerName = appState.config.observerName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedObserverName: String
        if let observerName, !observerName.isEmpty {
            resolvedObserverName = observerName
        } else {
            resolvedObserverName = await SPLPairingDefaults.deviceLabelOffMainThread(dependencies.readHostName)
        }
        let handoff = JournalHandoff(
            journalRootPath: journalPath,
            observerName: resolvedObserverName,
            provenance: JournalHandoffConstants.provenance,
            timestamp: dependencies.now()
        )

        do {
            try dependencies.fileManager.createDirectory(
                at: dependencies.handoffFileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(handoff)
            try data.write(to: dependencies.handoffFileURL, options: .atomic)
            Logger.setup.info("journal handoff: wrote handoff file")
        } catch {
            throw JournalHandoffFailure.writeHandoffFailed(String(describing: error))
        }
    }

    private func launchAndWaitForAdoptionIfNeeded(startingFrom resumeStep: JournalHandoffStep, trustedAppURL: URL) async throws {
        if case .authGate = resumeStep {
            step = .authGate
            return
        }

        if dependencies.runningJournal.runningPID() == nil {
            step = .launchingJournal
            do {
                try dependencies.runningJournal.launchJournal(at: trustedAppURL)
            } catch {
                throw JournalHandoffFailure.launchFailed(String(describing: error))
            }
        }

        step = .waitingForAdoption
        Logger.setup.info("journal handoff: waiting for journal adoption")
        let deadline = ContinuousClock.now.advanced(by: dependencies.adoptionTimeout)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()

            do {
                if try await dependencies.initProbe.probeSetupComplete() == .complete {
                    step = .authGate
                    return
                }
            } catch JournalInitClientError.serverError(401) {
                throw JournalHandoffFailure.authenticationFailed("Invalid API key")
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // The journal child is not accepting yet (still materializing or
                // starting) — connection errors and odd statuses here are normal
                // transients of the adoption window, not failures. The deadline
                // bounds the wait; only a definitive 401 is terminal above.
                Logger.setup.info("journal handoff: adoption probe not ready yet: \(String(describing: error))")
            }

            if !dependencies.fileManager.fileExists(atPath: dependencies.handoffFileURL.path) {
                step = .authGate
                return
            }

            try await Task.sleep(for: dependencies.adoptionPollInterval)
        }

        Logger.setup.error("journal handoff: adoption wait timed out")
        throw JournalHandoffFailure.adoptionTimedOut
    }

    private func performAuthGate(appState: AppState) async throws {
        step = .authGate
        Logger.upload.info("journal handoff: checking paired ingest connection before external flip")
        if let failure = await dependencies.connectionTester.testPairedIngestConnection(appState: appState) {
            Logger.upload.error("journal handoff: auth gate failed: \(failure, privacy: .public)")
            throw JournalHandoffFailure.authenticationFailed(failure)
        }
    }

    private func installedTrustedJournalURL() async throws -> URL {
        guard let installed = dependencies.runningJournal.installedURL() else {
            throw JournalHandoffFailure.trustFailed("journal app is not installed")
        }
        try await dependencies.trustVerifier.verifyJournalApp(at: installed, variant: .installed)
        return installed
    }

    private func finish(_ failure: JournalHandoffFailure) -> JournalHandoffStep {
        let terminal: JournalHandoffStep = failure.isAbort ? .aborted(failure) : .failed(failure)
        step = terminal
        if failure.isAbort {
            Logger.setup.error("journal handoff aborted: \(failure.ownerMessage, privacy: .public)")
        } else {
            Logger.setup.error("journal handoff failed: \(failure.ownerMessage, privacy: .public)")
        }
        return terminal
    }

    private func isTerminal(_ step: JournalHandoffStep) -> Bool {
        switch step {
        case .completed, .failed, .aborted:
            return true
        default:
            return false
        }
    }
}

enum JournalAppcastParser {
    static func currentSystemVersion() -> String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    static func latestItem(
        from data: Data,
        origin: URL? = nil,
        systemVersion: String? = nil
    ) throws -> AppcastItem {
        let parser = XMLParser(data: data)
        let delegate = AppcastXMLDelegate()
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = true
        guard parser.parse() else {
            throw JournalHandoffFailure.invalidAppcast(parser.parserError?.localizedDescription ?? "parse failed")
        }
        if let firstError = delegate.firstError {
            throw firstError
        }

        let hostOS = systemVersion ?? currentSystemVersion()
        let osComparator = SUStandardVersionComparator.default
        var seenBuilds = Set<Int>()
        var best: AppcastItem?

        for candidate in delegate.parsedItems {
            if let channel = candidate.channel, !channel.isEmpty {
                continue
            }
            if let os = candidate.os, os != "macos" {
                continue
            }
            guard seenBuilds.insert(candidate.item.version).inserted else {
                throw JournalHandoffFailure.invalidAppcast("duplicate sparkle:version \(candidate.item.version)")
            }
            if let minOS = candidate.minimumSystemVersion, !minOS.isEmpty,
               osComparator.compareVersion(minOS, toVersion: hostOS) == .orderedDescending {
                continue
            }
            if let origin, !SPUUpdateAuth.isApprovedBare(candidate.item.url, origin: origin) {
                throw JournalHandoffFailure.invalidAppcast("enclosure url outside approved bare origin")
            }
            guard let candShort = candidate.item.shortVersionString else {
                throw JournalHandoffFailure.invalidAppcast("missing shortVersionString")
            }
            if let current = best, let curShort = current.shortVersionString {
                var valid: ObjCBool = false
                let cmp = SPUUpdateAuth.compareShortVersion(
                    curShort,
                    build: UInt64(current.version),
                    toShortVersion: candShort,
                    build: UInt64(candidate.item.version),
                    valid: &valid
                )
                guard valid.boolValue else {
                    throw JournalHandoffFailure.invalidAppcast("invalid semver coordinate")
                }
                if cmp == .orderedAscending {
                    best = candidate.item
                }
            } else {
                var valid: ObjCBool = false
                _ = SPUUpdateAuth.compareShortVersion(
                    candShort,
                    build: UInt64(candidate.item.version),
                    toShortVersion: candShort,
                    build: UInt64(candidate.item.version),
                    valid: &valid
                )
                guard valid.boolValue else {
                    throw JournalHandoffFailure.invalidAppcast("invalid semver coordinate")
                }
                best = candidate.item
            }
        }

        guard let best else {
            throw JournalHandoffFailure.invalidAppcast("missing appcast item")
        }
        return best
    }
}

private final class AppcastXMLDelegate: NSObject, XMLParserDelegate {
    struct ParsedEntry {
        let item: AppcastItem
        let channel: String?
        let os: String?
        let minimumSystemVersion: String?
    }

    private struct PartialItem {
        var versionRaw: String?
        var shortVersionString: String?
        var channel: String?
        var minimumSystemVersion: String?
        var enclosureOS: String?
        var enclosureURL: URL?
        var enclosureLength: Int64?
        var enclosureLengthRaw: String?
        var enclosureType: String?
        var edSignature: String?
    }

    private var currentItem: PartialItem?
    private var currentElement: String?
    private var insideDeltasDepth = 0
    private var text = ""
    private(set) var parsedItems: [ParsedEntry] = []
    private(set) var firstError: JournalHandoffFailure?

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let name = qName ?? elementName
        if name == "sparkle:deltas" || name.hasSuffix(":deltas") {
            insideDeltasDepth += 1
            return
        }
        guard insideDeltasDepth == 0 else { return }

        switch name {
        case "item":
            currentItem = PartialItem()
        case "sparkle:version", "version":
            currentElement = "version"
            text = ""
        case "sparkle:shortVersionString", "shortVersionString":
            currentElement = "shortVersionString"
            text = ""
        case "sparkle:channel":
            currentElement = "channel"
            text = ""
        case "sparkle:minimumSystemVersion":
            currentElement = "minimumSystemVersion"
            text = ""
        case "enclosure":
            guard currentItem != nil else { return }
            currentItem?.enclosureURL = attributeDict["url"].flatMap(URL.init(string:))
            currentItem?.enclosureType = attributeDict["type"]
            currentItem?.enclosureOS = attributeDict["sparkle:os"]
            if currentItem?.versionRaw == nil, let attrVer = attributeDict["sparkle:version"] {
                currentItem?.versionRaw = attrVer
            }
            if currentItem?.shortVersionString == nil, let attrShort = attributeDict["sparkle:shortVersionString"] {
                currentItem?.shortVersionString = attrShort
            }
            let length = attributeDict["length"]
            currentItem?.enclosureLengthRaw = length
            if let length {
                currentItem?.enclosureLength = Int64(length)
            }
            currentItem?.edSignature = attributeDict.first { key, _ in
                key == "sparkle:edSignature" || key.hasSuffix(":edSignature") || key == "edSignature"
            }?.value
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard insideDeltasDepth == 0, currentElement != nil else { return }
        text.append(string)
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let name = qName ?? elementName
        if name == "sparkle:deltas" || name.hasSuffix(":deltas") {
            insideDeltasDepth = max(0, insideDeltasDepth - 1)
            return
        }
        guard insideDeltasDepth == 0 else { return }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "sparkle:version", "version":
            currentItem?.versionRaw = trimmed
            currentElement = nil
        case "sparkle:shortVersionString", "shortVersionString":
            currentItem?.shortVersionString = trimmed
            currentElement = nil
        case "sparkle:channel":
            currentItem?.channel = trimmed.isEmpty ? nil : trimmed
            currentElement = nil
        case "sparkle:minimumSystemVersion":
            currentItem?.minimumSystemVersion = trimmed.isEmpty ? nil : trimmed
            currentElement = nil
        case "item":
            do {
                if let entry = try complete(currentItem) {
                    parsedItems.append(entry)
                }
            } catch let failure as JournalHandoffFailure {
                firstError = firstError ?? failure
            } catch {
                firstError = firstError ?? .invalidAppcast(String(describing: error))
            }
            currentItem = nil
            currentElement = nil
        default:
            break
        }
    }

    private func complete(_ partial: PartialItem?) throws -> ParsedEntry? {
        guard let partial else {
            throw JournalHandoffFailure.invalidAppcast("missing item")
        }
        // Ignore items targeting other channels or OSes before applying strict DMG checks.
        if let channel = partial.channel, !channel.isEmpty {
            return nil
        }
        if let os = partial.enclosureOS, os != "macos" {
            return nil
        }
        guard let versionRaw = partial.versionRaw else {
            throw JournalHandoffFailure.invalidAppcast("missing version")
        }
        var parsedBuild: UInt64 = 0
        guard SPUUpdateAuth.parseStrictBuildNumber(versionRaw, outBuild: &parsedBuild),
              parsedBuild <= UInt64(Int.max)
        else {
            throw JournalHandoffFailure.invalidAppcast("invalid build version")
        }
        let version = Int(parsedBuild)
        guard let shortVersion = partial.shortVersionString, !shortVersion.isEmpty else {
            throw JournalHandoffFailure.invalidAppcast("missing shortVersionString")
        }
        var validSemver: ObjCBool = false
        _ = SPUUpdateAuth.compareShortVersion(shortVersion, build: parsedBuild, toShortVersion: shortVersion, build: parsedBuild, valid: &validSemver)
        guard validSemver.boolValue else {
            throw JournalHandoffFailure.invalidAppcast("invalid shortVersionString")
        }
        guard let url = partial.enclosureURL else {
            throw JournalHandoffFailure.invalidAppcast("missing enclosure url")
        }
        guard url.pathExtension.lowercased() == "dmg" else {
            throw JournalHandoffFailure.invalidAppcast("enclosure must be a .dmg archive")
        }
        guard let rawLength = partial.enclosureLengthRaw else {
            throw JournalHandoffFailure.missingLength
        }
        guard let length = partial.enclosureLength else {
            throw JournalHandoffFailure.nonIntegerLength(rawLength)
        }
        guard let type = partial.enclosureType,
              type == "application/x-apple-diskimage"
        else {
            throw JournalHandoffFailure.invalidAppcast("invalid enclosure type")
        }
        guard let edSignature = partial.edSignature,
              !edSignature.isEmpty
        else {
            throw JournalHandoffFailure.invalidSignature
        }
        let item = AppcastItem(
            version: version,
            shortVersionString: shortVersion,
            url: url,
            length: length,
            mimeType: type,
            edSignature: edSignature
        )
        return ParsedEntry(
            item: item,
            channel: partial.channel,
            os: partial.enclosureOS,
            minimumSystemVersion: partial.minimumSystemVersion
        )
    }
}

private final class RejectAllJournalRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private func makeEphemeralJournalSession() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.httpCookieStorage = nil
    config.urlCache = nil
    config.httpShouldSetCookies = false
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    return URLSession(configuration: config)
}

private func journalAcquisitionRequest(for url: URL) throws -> URLRequest {
    guard let origin = SPUUpdateAuth.canonicalOriginURL(from: url),
          SPUUpdateAuth.isApprovedBare(url, origin: origin)
    else {
        throw JournalHandoffFailure.invalidAppcast("disallowed URL: \(url.absoluteString)")
    }
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
    request.httpShouldHandleCookies = false
    request.setValue(nil, forHTTPHeaderField: "If-None-Match")
    request.setValue(nil, forHTTPHeaderField: "If-Modified-Since")
    request.setValue(nil, forHTTPHeaderField: "Cookie")
    request.setValue(nil, forHTTPHeaderField: "X-Solstone-Update-Origin")
    request.setValue(UpdateController.updateUserAgent, forHTTPHeaderField: "User-Agent")
    return request
}

struct LiveJournalUpdateAuthClient: JournalUpdateAuthClient {
    private let sessionOverride: URLSession?

    init(session: URLSession? = nil) {
        self.sessionOverride = session
    }

    func fetchTrustBundle(from url: URL, maxBytes: Int) async throws -> Data {
        try await fetchExact200(from: url, maxBytes: maxBytes, label: "trust bundle")
    }

    func fetchOffer(from url: URL, maxBytes: Int) async throws -> Data {
        try await fetchExact200(from: url, maxBytes: maxBytes, label: "update offer")
    }

    private func fetchExact200(from url: URL, maxBytes: Int, label: String) async throws -> Data {
        let request = try journalAcquisitionRequest(for: url)
        let ownsSession = sessionOverride == nil
        let session = sessionOverride ?? makeEphemeralJournalSession()
        defer { if ownsSession { session.finishTasksAndInvalidate() } }

        let (data, response) = try await session.data(for: request, delegate: RejectAllJournalRedirects())
        guard let http = response as? HTTPURLResponse else {
            throw JournalHandoffFailure.updateAuthFailed("invalid \(label) response")
        }
        guard http.statusCode == 200 else {
            throw JournalHandoffFailure.updateAuthFailed("\(label) http \(http.statusCode)")
        }
        guard !data.isEmpty, data.count <= maxBytes else {
            throw JournalHandoffFailure.updateAuthFailed("\(label) size out of bounds (\(data.count))")
        }
        return data
    }
}

struct LiveJournalUpdateAuthVerifier: JournalUpdateAuthVerifier {
    let customUserStateDirectory: String?
    let customSystemStateDirectory: String?

    init(userStateDirectory: String? = nil, systemStateDirectory: String? = SPUUpdateAuth.defaultSystemStateDirectory()) {
        self.customUserStateDirectory = userStateDirectory
        self.customSystemStateDirectory = systemStateDirectory
    }

    private func resolveStateDir() throws -> (String, UInt32, UInt32) {
        if let customUserStateDirectory {
            return (customUserStateDirectory, getuid(), getgid())
        }
        var uid: UInt32 = 0
        var gid: UInt32 = 0
        do {
            let dir = try SPUUpdateAuth.resolveUserStateDirectory(
                forUserName: nil,
                expectedUID: -1,
                outUID: &uid,
                outGID: &gid
            )
            return (dir, uid, gid)
        } catch {
            throw JournalHandoffFailure.updateAuthFailed(error.localizedDescription)
        }
    }

    private func mapAuthError(_ error: Error) -> JournalHandoffFailure {
        let ns = error as NSError
        if ns.domain == SUSparkleErrorDomain {
            if ns.code == Int(SUError.updateAuthFeedLagError.rawValue) {
                return .feedLag
            }
            if let status = ns.userInfo[SPUUpdateAuthStatusKey] as? Int {
                // ED_MISSING(24) / ED_INVALID(25)
                if status == 24 { return .invalidSignature }
                if status == 25 { return .signatureVerificationFailed }
                if status == 23 { return .unsupportedArchitecture }
            }
        }
        return .updateAuthFailed(ns.localizedDescription)
    }

    func commitTrust(_ trustData: Data, now: Date) throws {
        let (userDir, uid, gid) = try resolveStateDir()
        do {
            try SPUUpdateAuth.commitTrustBundle(
                trustData,
                userStateDirectory: userDir,
                systemStateDirectory: customSystemStateDirectory,
                targetUID: uid,
                targetGID: gid,
                nowUnix: UInt64(max(0, now.timeIntervalSince1970))
            )
        } catch {
            throw mapAuthError(error)
        }
    }

    func evaluateOffer(
        _ offerData: Data,
        item: AppcastItem,
        relativePath: String,
        installedShortVersion: String?,
        installedBuild: UInt64,
        now: Date
    ) throws -> String {
        guard let shortVer = item.shortVersionString else {
            throw JournalHandoffFailure.invalidAppcast("missing shortVersionString")
        }
        let (userDir, uid, gid) = try resolveStateDir()
        do {
            return try SPUUpdateAuth.evaluateOffer(
                offerData,
                product: JournalHandoffConstants.journalProduct,
                appcastShortVersion: shortVer,
                appcastBuild: UInt64(item.version),
                enclosureRelativePath: relativePath,
                expectedLength: UInt64(item.length),
                installedShortVersion: installedShortVersion,
                installedBuild: installedBuild,
                mode: .directAcquireGe,
                persistOnMatch: false,
                userStateDirectory: userDir,
                systemStateDirectory: customSystemStateDirectory,
                targetUID: uid,
                targetGID: gid,
                nowUnix: UInt64(max(0, now.timeIntervalSince1970))
            )
        } catch {
            throw mapAuthError(error)
        }
    }

    func isolateAndVerifyDMG(
        sourceURL: URL,
        isolatedURL: URL,
        trustData: Data,
        offerData: Data,
        item: AppcastItem,
        relativePath: String,
        publicEDKeyBase64: String,
        installedShortVersion: String?,
        installedBuild: UInt64,
        now: Date
    ) throws -> IsolatedVerifiedDMG {
        guard let shortVer = item.shortVersionString else {
            throw JournalHandoffFailure.invalidAppcast("missing shortVersionString")
        }
        let (userDir, uid, gid) = try resolveStateDir()
        var heldFD: Int32 = -1
        var targetSHA: NSString?
        var offerSHA: NSString?
        do {
            try SPUUpdateAuth.isolateAndVerifyDMG(
                atPath: sourceURL.path,
                isolatedPath: isolatedURL.path,
                product: JournalHandoffConstants.journalProduct,
                trustBundle: trustData,
                offer: offerData,
                edSignatureBase64: item.edSignature,
                edPublicKeyBase64: publicEDKeyBase64,
                expectedShortVersion: shortVer,
                expectedBuild: UInt64(item.version),
                enclosureRelativePath: relativePath,
                expectedLength: UInt64(item.length),
                installedShortVersion: installedShortVersion,
                installedBuild: installedBuild,
                mode: .directAcquireGe,
                persistLane: true,
                userStateDirectory: userDir,
                systemStateDirectory: customSystemStateDirectory,
                targetUID: uid,
                targetGID: gid,
                nowUnix: UInt64(max(0, now.timeIntervalSince1970)),
                outHeldFD: &heldFD,
                outTargetSHA256Hex: &targetSHA,
                outOfferSHA256Hex: &offerSHA
            )
            guard let t = targetSHA as String?, t.count == 64,
                  let o = offerSHA as String?, o.count == 64
            else {
                if heldFD >= 0 { close(heldFD) }
                throw JournalHandoffFailure.updateAuthFailed("missing verified target digest")
            }
            return IsolatedVerifiedDMG(heldFD: heldFD, targetSHA256Hex: t, offerSHA256Hex: o)
        } catch let failure as JournalHandoffFailure {
            if heldFD >= 0 { close(heldFD) }
            throw failure
        } catch {
            if heldFD >= 0 { close(heldFD) }
            throw mapAuthError(error)
        }
    }

    func revalidateStagedOffer(
        _ offerData: Data,
        item: AppcastItem,
        relativePath: String,
        targetSHA256Hex: String,
        now: Date
    ) throws {
        guard let shortVer = item.shortVersionString else {
            throw JournalHandoffFailure.invalidAppcast("missing shortVersionString")
        }
        let (userDir, _, _) = try resolveStateDir()
        do {
            try SPUUpdateAuth.revalidateStagedOffer(
                offerData,
                product: JournalHandoffConstants.journalProduct,
                expectedShortVersion: shortVer,
                expectedBuild: UInt64(item.version),
                enclosureRelativePath: relativePath,
                expectedTargetSHA256Hex: targetSHA256Hex,
                expectedLength: UInt64(item.length),
                userStateDirectory: userDir,
                systemStateDirectory: customSystemStateDirectory,
                nowUnix: UInt64(max(0, now.timeIntervalSince1970))
            )
        } catch {
            throw mapAuthError(error)
        }
    }

    func bundleTreeDigest(at bundleURL: URL) throws -> String {
        do {
            return try SPUUpdateAuth.bundleTreeDigest(atPath: bundleURL.path)
        } catch {
            throw JournalHandoffFailure.trustFailed(error.localizedDescription)
        }
    }

    func fileMatchesFD(at fileURL: URL, fd: Int32) throws {
        do {
            try SPUUpdateAuth.file(atPath: fileURL.path, matchesFD: fd)
        } catch {
            throw JournalHandoffFailure.trustFailed(error.localizedDescription)
        }
    }

    func readRawInfoPlist(at bundleURL: URL) throws -> [String: Any] {
        do {
            return try SPUUpdateAuth.readRawInfoPlistForBundle(atPath: bundleURL.path)
        } catch {
            throw JournalHandoffFailure.trustFailed(error.localizedDescription)
        }
    }
}

struct LiveAppcastClient: AppcastClient {
    private let sessionOverride: URLSession?

    init(session: URLSession? = nil) {
        self.sessionOverride = session
    }

    func fetchAppcast(from url: URL) async throws -> Data {
        let request = try journalAcquisitionRequest(for: url)
        let ownsSession = sessionOverride == nil
        let session = sessionOverride ?? makeEphemeralJournalSession()
        defer { if ownsSession { session.finishTasksAndInvalidate() } }

        let (data, response) = try await session.data(for: request, delegate: RejectAllJournalRedirects())
        guard let http = response as? HTTPURLResponse else {
            throw JournalHandoffFailure.appcastUnavailable("invalid response")
        }
        if http.statusCode == 404 {
            throw JournalHandoffFailure.feedNotYetPublished
        }
        guard http.statusCode == 200 else {
            throw JournalHandoffFailure.appcastUnavailable("http \(http.statusCode)")
        }
        return data
    }
}

struct LiveDMGDownloader: DMGDownloader {
    private let sessionOverride: URLSession?
    private let fileManager: FileManager

    init(session: URLSession? = nil, fileManager: FileManager = .default) {
        self.sessionOverride = session
        self.fileManager = fileManager
    }

    func downloadDMG(from url: URL, expectedLength: Int64, maxBytes: Int64) async throws -> URL {
        guard expectedLength > 0, expectedLength <= maxBytes else {
            throw JournalHandoffFailure.lengthExceedsCap(length: expectedLength, cap: maxBytes)
        }
        let request = try journalAcquisitionRequest(for: url)
        let ownsSession = sessionOverride == nil
        let session = sessionOverride ?? makeEphemeralJournalSession()
        defer { if ownsSession { session.finishTasksAndInvalidate() } }

        let (temporaryURL, response) = try await session.download(for: request, delegate: RejectAllJournalRedirects())
        var temporaryURLIsOwned = true
        defer {
            if temporaryURLIsOwned {
                try? fileManager.removeItem(at: temporaryURL)
            }
        }
        guard let http = response as? HTTPURLResponse else {
            throw JournalHandoffFailure.appcastUnavailable("invalid download response")
        }
        guard http.statusCode == 200 else {
            throw JournalHandoffFailure.appcastUnavailable("download http \(http.statusCode)")
        }

        let destination = fileManager.temporaryDirectory
            .appendingPathComponent("journal-handoff-\(UUID().uuidString)", isDirectory: false)
            .appendingPathExtension("dmg")
        try fileManager.moveItem(at: temporaryURL, to: destination)
        temporaryURLIsOwned = false
        return destination
    }
}

struct LiveDiskImageMounter: DiskImageMounter {
    private let fileManager: FileManager

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    static func verifyUnencrypted(dmgURL: URL) async throws {
        let probe = try await JournalHandoffProcessRunner.run(
            executable: "/usr/bin/hdiutil",
            arguments: ["isencrypted", dmgURL.path, "-plist"]
        )
        guard probe.terminationStatus == 0,
              let data = probe.stdout.data(using: .utf8),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let encryptedObj = plist["encrypted"] as? NSNumber,
              CFGetTypeID(encryptedObj as CFTypeRef) == CFBooleanGetTypeID()
        else {
            throw JournalHandoffFailure.mountFailed("could not determine disk image encryption state")
        }
        if encryptedObj.boolValue {
            throw JournalHandoffFailure.mountFailed("encrypted disk images are not permitted")
        }
    }

    func mount(dmgURL: URL) async throws -> MountedDiskImage {
        try await Self.verifyUnencrypted(dmgURL: dmgURL)

        let mountPoint = fileManager.temporaryDirectory
            .appendingPathComponent("journal-handoff-mount-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: mountPoint, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do {
            // Attach read-only with closed /dev/null stdin on -stdinpass so empty-passphrase DMGs never decrypt.
            try await JournalHandoffProcessRunner.run(
                executable: "/usr/bin/hdiutil",
                arguments: [
                    "attach", dmgURL.path,
                    "-mountpoint", mountPoint.path,
                    "-readonly", "-noverify", "-nobrowse", "-noautoopen", "-stdinpass", "-quiet"
                ]
            ).throwIfFailed("hdiutil attach")

            let entries = try fileManager.contentsOfDirectory(atPath: mountPoint.path)
            var appNames: [String] = []
            for entry in entries {
                let ext = (entry as NSString).pathExtension.lowercased()
                if ext == "pkg" || ext == "mpkg" {
                    throw JournalHandoffFailure.trustFailed("installer packages inside disk images are not permitted")
                }
                if entry.hasPrefix(".") { continue }
                let full = mountPoint.appendingPathComponent(entry)
                var st = stat()
                guard lstat(full.path, &st) == 0 else { continue }
                let mode = st.st_mode & S_IFMT
                if mode == S_IFLNK {
                    if ext == "app" {
                        throw JournalHandoffFailure.trustFailed("symbolic link application bundle inside disk image")
                    }
                    continue
                }
                if mode == S_IFDIR && ext == "app" {
                    appNames.append(entry)
                }
            }
            guard appNames.count == 1, appNames[0] == "journal.app" else {
                throw JournalHandoffFailure.trustFailed("disk image must contain exactly one top-level journal.app bundle")
            }
            return MountedDiskImage(
                mountPoint: mountPoint,
                journalAppURL: mountPoint.appendingPathComponent("journal.app", isDirectory: true)
            )
        } catch let failure as JournalHandoffFailure {
            _ = try? await JournalHandoffProcessRunner.run(
                executable: "/usr/bin/hdiutil",
                arguments: ["detach", mountPoint.path, "-quiet", "-force"]
            )
            try? fileManager.removeItem(at: mountPoint)
            throw failure
        } catch {
            _ = try? await JournalHandoffProcessRunner.run(
                executable: "/usr/bin/hdiutil",
                arguments: ["detach", mountPoint.path, "-quiet", "-force"]
            )
            try? fileManager.removeItem(at: mountPoint)
            throw JournalHandoffFailure.mountFailed(String(describing: error))
        }
    }

    func detach(_ image: MountedDiskImage) async {
        _ = try? await JournalHandoffProcessRunner.run(
            executable: "/usr/bin/hdiutil",
            arguments: ["detach", image.mountPoint.path, "-quiet", "-force"]
        )
        try? fileManager.removeItem(at: image.mountPoint)
    }
}

struct LiveTrustVerifier: TrustVerifier {
    var runProcess: @Sendable (String, [String]) async throws -> JournalHandoffProcessResult

    init(runProcess: @escaping @Sendable (String, [String]) async throws -> JournalHandoffProcessResult = JournalHandoffProcessRunner.run) {
        self.runProcess = runProcess
    }

    func verifyJournalApp(at url: URL, variant: JournalAppTrustVariant) async throws {
        let verifyArguments: [String]
        switch variant {
        case .installed:
            verifyArguments = ["--verify", "--deep", "--verbose=2", url.path]
        case .downloaded:
            verifyArguments = ["--verify", "--strict", "--deep", "--verbose=2", url.path]
        }
        do {
            try await runProcess(
                "/usr/bin/codesign",
                verifyArguments
            ).throwIfFailed("codesign verify")
            let details = try await runProcess(
                "/usr/bin/codesign",
                ["-dvvv", url.path]
            )
            guard details.terminationStatus == 0 else {
                throw JournalHandoffFailure.trustFailed(details.combinedOutput)
            }
            guard details.combinedOutput.contains("Identifier=\(JournalHandoffConstants.journalBundleIdentifier)") else {
                throw JournalHandoffFailure.trustFailed("bundle identifier mismatch")
            }
            guard details.combinedOutput.contains("TeamIdentifier=\(JournalHandoffConstants.teamIdentifier)") else {
                throw JournalHandoffFailure.trustFailed("team identifier mismatch")
            }
        } catch let failure as JournalHandoffFailure {
            throw failure
        } catch {
            throw JournalHandoffFailure.trustFailed(String(describing: error))
        }
    }
}

struct LiveInitProbe: InitProbe {
    private let client: JournalInitClient

    init(client: JournalInitClient = JournalInitClient()) {
        self.client = client
    }

    func probeSetupComplete() async throws -> JournalInitSetupProbe {
        try await client.probeSetupComplete()
    }
}

struct LiveConnectionTester: ConnectionTester {
    func testPairedIngestConnection(appState: AppState) async -> String? {
        await appState.uploadCoordinator.testPairedIngestConnection()
    }
}

@MainActor
final class LiveRunningJournalController: RunningJournalController {
    private let workspace: NSWorkspace

    init(workspace: NSWorkspace = .shared) {
        self.workspace = workspace
    }

    func installedURL() -> URL? {
        workspace.urlForApplication(withBundleIdentifier: JournalHandoffConstants.journalBundleIdentifier)
    }

    func runningPID() -> pid_t? {
        workspace.runningApplications.first {
            $0.bundleIdentifier == JournalHandoffConstants.journalBundleIdentifier && !$0.isTerminated
        }?.processIdentifier
    }

    func terminateRunningJournal() -> Bool {
        guard let app = workspace.runningApplications.first(where: {
            $0.bundleIdentifier == JournalHandoffConstants.journalBundleIdentifier && !$0.isTerminated
        }) else {
            return true
        }
        return app.terminate()
    }

    func launchJournal(at url: URL) throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        workspace.openApplication(at: url, configuration: configuration)
    }

    func launchJournalActivating(at url: URL) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        _ = try await workspace.openApplication(at: url, configuration: configuration)
    }
}

@MainActor
final class LiveConfigFlipper: ConfigFlipper {
    func flipToExternal(appState: AppState) {
        var config = appState.config
        config.serviceMode = .external
        appState.clearLastSuccessfulJournalContact()
        appState.updateConfig(config)
    }

    func triggerSync(appState: AppState) {
        appState.uploadCoordinator.triggerSync()
    }
}

struct JournalHandoffProcessResult: Sendable {
    let terminationStatus: Int32
    let stdout: String
    let stderr: String

    var combinedOutput: String {
        [stdout, stderr].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    func throwIfFailed(_ command: String) throws {
        guard terminationStatus == 0 else {
            throw JournalHandoffProcessError(command: command, result: self)
        }
    }
}

struct JournalHandoffProcessError: Error, Sendable, CustomStringConvertible {
    let command: String
    let result: JournalHandoffProcessResult

    var description: String {
        "\(command) exited \(result.terminationStatus): \(result.combinedOutput)"
    }
}

enum JournalHandoffProcessRunner {
    static func run(executable: String, arguments: [String]) async throws -> JournalHandoffProcessResult {
        try await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments

            let stdout = Pipe()
            let stderr = Pipe()
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = stdout
            process.standardError = stderr

            try process.run()
            process.waitUntilExit()

            let stdoutData = stdout.fileHandleForReading.readDataToEndOfFile()
            let stderrData = stderr.fileHandleForReading.readDataToEndOfFile()
            return JournalHandoffProcessResult(
                terminationStatus: process.terminationStatus,
                stdout: String(data: stdoutData, encoding: .utf8) ?? "",
                stderr: String(data: stderrData, encoding: .utf8) ?? ""
            )
        }.value
    }
}
