import Foundation
import Sparkle
import Testing
@testable import UpdateKit

@Suite("SparkleDelegateIngest", .serialized)
@MainActor
struct SparkleDelegateIngestTests {
    private let validFeedURL = "https://updates.solstone.app/solstone-macos/appcast.xml"
    private let validPublicKey = "11qYAYKxCrfVS/7TyWQHOg7hcvPa9jIlrwIaaPcHUho="
    private let statusKey = "solstone.updates.status"
    private let isolatedDefaults = IsolatedUserDefaults()

    @Test func explicitFeedPolicyChangesWithTheOperatorOverrideAndIsCleared() throws {
        clearDefaults()
        defer { clearDefaults() }
        let harness = try makeHarness()
        let policy = "X-Solstone-Update-Origin"
        harness.sparkleUpdater.httpHeaders = ["Keep-Header": "kept"]

        for (feed, expectedOrigin) in [
            ("https://staging.updates.solstone.app/feed.xml", "https://staging.updates.solstone.app"),
            ("https://updates.solstone.app/alternate.xml", "https://updates.solstone.app"),
        ] {
            isolatedDefaults.defaults.set(feed, forKey: "solstone.updates.feedURLOverride")
            #expect(harness.delegate.feedURLString?(for: harness.sparkleUpdater) == feed)
            #expect(harness.sparkleUpdater.httpHeaders?[policy] == expectedOrigin)
            #expect(harness.sparkleUpdater.httpHeaders?["Keep-Header"] == "kept")
        }
        isolatedDefaults.defaults.removeObject(forKey: "solstone.updates.feedURLOverride")
        #expect(harness.delegate.feedURLString?(for: harness.sparkleUpdater) == nil)
        #expect(harness.sparkleUpdater.httpHeaders?[policy] == nil)
        #expect(harness.sparkleUpdater.httpHeaders?["Keep-Header"] == "kept")
    }

    @Test func delegateFoundThenUserDriverFoundIsIdempotent() throws {
        clearDefaults()
        defer { clearDefaults() }
        let harness = try makeHarness()
        let item = try appcastItem(version: "1.3.9", notes: "release notes")

        harness.delegate.updater?(harness.sparkleUpdater, didFindValidUpdate: item)
        let firstBlob = try persistedBlob()

        var choices: [SPUUserUpdateChoice] = []
        harness.userDriver.showUpdateFound(
            with: item,
            state: try userUpdateState(stage: .notDownloaded)
        ) { choice in
            choices.append(choice)
        }

        #expect(choices.isEmpty)
        #expect(harness.controller.activity == .idle)
        #expect(harness.controller.hasLiveUpdateReply)
        #expect(harness.controller.availableUpdate == AvailableUpdate(version: "1.3.9", releaseNotes: "release notes"))
        #expect(harness.controller.reconciledStatus.availableVersion == "1.3.9")
        #expect(harness.controller.reconciledStatus.lastCheck?.outcome == .found)
        #expect(try persistedBlob() == firstBlob)
    }

    @Test func silentFoundDownloadExtractThenWillInstallStagesDurablyAndSurfacesAttention() throws {
        clearDefaults()
        defer { clearDefaults() }
        let harness = try makeHarness()
        let item = try appcastItem(version: "1.3.9", notes: "release notes")

        harness.delegate.updater?(harness.sparkleUpdater, didFindValidUpdate: item)
        let foundBlob = try persistedBlob()
        #expect(harness.controller.reconciledStatus.lastCheck?.outcome == .found)
        #expect(harness.controller.activity == .idle)

        harness.delegate.updater?(harness.sparkleUpdater, didDownloadUpdate: item)
        harness.delegate.updater?(harness.sparkleUpdater, didExtractUpdate: item)
        #expect(harness.controller.activity == .idle)
        #expect(try persistedBlob() == foundBlob)

        let handled = try #require(harness.delegate.updater?(
            harness.sparkleUpdater,
            willInstallUpdateOnQuit: item,
            immediateInstallationBlock: {}
        ) as Bool?)

        // Sparkle's scheduler keeps running while the update waits for quit.
        #expect(!handled)
        #expect(harness.controller.activity == .idle)
        #expect(harness.controller.updateIsStaged)
        #expect(harness.controller.stagedVersion == "1.3.9")
        #expect(harness.controller.availableUpdate == AvailableUpdate(version: "1.3.9", releaseNotes: "release notes"))
        #expect(harness.controller.reconciledStatus.lastCheck?.outcome == .staged)
        #expect(harness.controller.statusAXToken == "staged_ready")

        assertUpdatesPaneStagedOutput(for: harness.controller)
    }

    @Test func silentBackgroundDownloadLifecycleTracksPhaseUntilStagedOrFailure() throws {
        clearDefaults()
        defer { clearDefaults() }
        let harness = try makeHarness()
        let item = try appcastItem(version: "1.3.9", notes: "release notes")
        let request = NSMutableURLRequest(url: URL(string: "https://updates.solstone.app/solstone_1.3.9.zip")!)

        harness.delegate.updater?(harness.sparkleUpdater, didFindValidUpdate: item)
        harness.delegate.updater?(harness.sparkleUpdater, willDownloadUpdate: item, with: request)

        #expect(harness.controller.backgroundDownload == .downloading(version: "1.3.9"))
        #expect(harness.controller.statusAXToken == "downloading_background")
        #expect(
            updatesPaneBlock(
                status: harness.controller.durableUpdateStatus,
                activity: harness.controller.activity,
                backgroundDownload: harness.controller.backgroundDownload,
                stagedBlockSuppressed: harness.controller.stagedBlockSuppressed
            ) == .backgroundDownloading
        )

        harness.delegate.updater?(harness.sparkleUpdater, didDownloadUpdate: item)
        #expect(harness.controller.backgroundDownload == .finishingUp(version: "1.3.9"))
        #expect(harness.controller.statusAXToken == "downloading_background")
        #expect(
            updatesPaneBlock(
                status: harness.controller.durableUpdateStatus,
                activity: harness.controller.activity,
                backgroundDownload: harness.controller.backgroundDownload,
                stagedBlockSuppressed: harness.controller.stagedBlockSuppressed
            ) == .backgroundDownloading
        )

        harness.delegate.updater?(harness.sparkleUpdater, didExtractUpdate: item)
        #expect(harness.controller.backgroundDownload == .finishingUp(version: "1.3.9"))

        _ = harness.delegate.updater?(
            harness.sparkleUpdater,
            willInstallUpdateOnQuit: item,
            immediateInstallationBlock: {}
        )
        #expect(harness.controller.backgroundDownload == nil)
        #expect(harness.controller.updateIsStaged)
        #expect(
            updatesPaneBlock(
                status: harness.controller.durableUpdateStatus,
                activity: harness.controller.activity,
                backgroundDownload: harness.controller.backgroundDownload,
                stagedBlockSuppressed: harness.controller.stagedBlockSuppressed
            ) == .stagedReady
        )

        clearDefaults()
        let failedHarness = try makeHarness()
        failedHarness.delegate.updater?(failedHarness.sparkleUpdater, didFindValidUpdate: item)
        failedHarness.delegate.updater?(failedHarness.sparkleUpdater, willDownloadUpdate: item, with: request)
        failedHarness.delegate.updater?(
            failedHarness.sparkleUpdater,
            failedToDownloadUpdate: item,
            error: sparkleError(.downloadError)
        )
        #expect(failedHarness.controller.backgroundDownload == nil)
        #expect(
            updatesPaneBlock(
                status: failedHarness.controller.durableUpdateStatus,
                activity: failedHarness.controller.activity,
                backgroundDownload: failedHarness.controller.backgroundDownload,
                stagedBlockSuppressed: failedHarness.controller.stagedBlockSuppressed
            ) == .failed
        )
    }

    @Test func stagedInstallNowResumesSparklesSessionAndInstallsWithoutTheQuitHandler() async throws {
        clearDefaults()
        defer { clearDefaults() }
        let harness = try makeHarness()
        let item = try appcastItem(version: "1.3.9", buildVersion: "139", notes: "release notes")
        let handlerInvoked = LockedValue<Bool>()
        handlerInvoked.set(false)

        let handled = try #require(harness.delegate.updater?(
            harness.sparkleUpdater,
            willInstallUpdateOnQuit: item,
            immediateInstallationBlock: {
                handlerInvoked.set(true)
            }
        ) as Bool?)

        #expect(!handled)
        #expect(harness.controller.updateIsStaged)

        harness.controller.installStagedUpdate()
        #expect(harness.spy.checkForUpdatesCallCount == 1)

        // Sparkle resumes the waiting install in the owner's session; install now answers it.
        let chosen = LockedValue<Int>()
        harness.userDriver.showUpdateFound(
            with: item,
            state: try userUpdateState(stage: .installing)
        ) { choice in
            chosen.set(choice.rawValue)
        }
        try await waitUntil(timeout: .seconds(5)) {
            chosen.current == SPUUserUpdateChoice.install.rawValue
        }

        #expect(chosen.current == SPUUserUpdateChoice.install.rawValue)
        #expect(handlerInvoked.current != true)
    }

    @Test func stagedFactRestoresAcrossLaunchWhenVersionDiffersFromRunningVersion() throws {
        clearDefaults()
        defer { clearDefaults() }
        var harness: DelegateHarness? = try makeHarness(runningVersion: { "1.3.8" })
        let item = try appcastItem(version: "1.3.9", notes: "release notes")
        let seeded = try #require(harness)

        seeded.delegate.updater?(seeded.sparkleUpdater, didFindValidUpdate: item)
        _ = seeded.delegate.updater?(
            seeded.sparkleUpdater,
            willInstallUpdateOnQuit: item,
            immediateInstallationBlock: {}
        )
        #expect(seeded.controller.updateIsStaged)
        harness = nil

        let restored = try makeHarness(runningVersion: { "1.3.8" })
        #expect(restored.controller.activity == .idle)
        #expect(restored.controller.updateIsStaged)
        #expect(restored.controller.stagedVersion == "1.3.9")
        #expect(restored.controller.availableUpdate == AvailableUpdate(version: "1.3.9", releaseNotes: nil))
        #expect(restored.controller.reconciledStatus.availableVersion == "1.3.9")
        #expect(restored.controller.reconciledStatus.lastCheck?.outcome == .staged)
        #expect(restored.controller.statusAXToken == "staged_ready")
    }

    @Test func stagedFactClearsAcrossLaunchWhenVersionMatchesRunningVersion() throws {
        clearDefaults()
        defer { clearDefaults() }
        var harness: DelegateHarness? = try makeHarness(runningVersion: { "1.3.8" })
        let item = try appcastItem(version: "1.3.9", notes: "release notes")
        let seeded = try #require(harness)

        seeded.delegate.updater?(seeded.sparkleUpdater, didFindValidUpdate: item)
        _ = seeded.delegate.updater?(
            seeded.sparkleUpdater,
            willInstallUpdateOnQuit: item,
            immediateInstallationBlock: {}
        )
        #expect(seeded.controller.updateIsStaged)
        harness = nil

        let restored = try makeHarness(runningVersion: { "1.3.9" })
        #expect(restored.controller.activity == .idle)
        #expect(!restored.controller.updateIsStaged)
        #expect(restored.controller.availableUpdate == nil)
        #expect(restored.controller.reconciledStatus.availableVersion == nil)
        #expect(restored.controller.reconciledStatus.lastCheck?.outcome == .upToDate)
        #expect(restored.controller.statusAXToken == "up_to_date")
    }

    @Test func cycleFinishClassifierMapsNilNoUpdateBenignAndFailedErrors() throws {
        clearDefaults()
        defer { clearDefaults() }

        let nilHarness = try makeHarness()
        let item = try appcastItem(version: "1.3.9", notes: "release notes")
        nilHarness.delegate.updater?(nilHarness.sparkleUpdater, didFindValidUpdate: item)
        let foundBlob = try persistedBlob()
        nilHarness.delegate.updater?(nilHarness.sparkleUpdater, didFinishUpdateCycleFor: .updates, error: nil)
        #expect(try persistedBlob() == foundBlob)
        #expect(nilHarness.controller.reconciledStatus.lastCheck?.outcome == .found)

        clearDefaults()
        let noUpdateHarness = try makeHarness()
        noUpdateHarness.delegate.updater?(
            noUpdateHarness.sparkleUpdater,
            didFinishUpdateCycleFor: .updates,
            error: sparkleError(.noUpdateError)
        )
        #expect(noUpdateHarness.controller.availableUpdate == nil)
        #expect(noUpdateHarness.controller.reconciledStatus.availableVersion == nil)
        #expect(noUpdateHarness.controller.reconciledStatus.lastCheck?.outcome == .upToDate)
        #expect(noUpdateHarness.controller.statusAXToken == "up_to_date")

        clearDefaults()
        let canceledHarness = try makeHarness()
        canceledHarness.delegate.updater?(canceledHarness.sparkleUpdater, didFindValidUpdate: item)
        _ = canceledHarness.delegate.updater?(
            canceledHarness.sparkleUpdater,
            willInstallUpdateOnQuit: item,
            immediateInstallationBlock: {}
        )
        let stagedBlob = try persistedBlob()
        canceledHarness.delegate.updater?(
            canceledHarness.sparkleUpdater,
            didFinishUpdateCycleFor: .updates,
            error: sparkleError(.installationCanceledError)
        )
        canceledHarness.delegate.updater?(
            canceledHarness.sparkleUpdater,
            didFinishUpdateCycleFor: .updates,
            error: sparkleError(.installationAuthorizeLaterError)
        )
        #expect(try persistedBlob() == stagedBlob)
        #expect(canceledHarness.controller.reconciledStatus.lastCheck?.outcome == .staged)
        #expect(canceledHarness.controller.statusAXToken == "staged_ready")

        clearDefaults()
        let failedHarness = try makeHarness()
        failedHarness.delegate.updater?(failedHarness.sparkleUpdater, didFindValidUpdate: item)
        failedHarness.delegate.updater?(
            failedHarness.sparkleUpdater,
            failedToDownloadUpdate: item,
            error: sparkleError(.downloadError)
        )
        #expect(failedHarness.controller.reconciledStatus.availableVersion == "1.3.9")
        #expect(failedHarness.controller.reconciledStatus.lastCheck?.outcome == .failed)
        #expect(failedHarness.controller.updateCheckFailed)
        #expect(failedHarness.controller.updateIsAvailable)
        #expect(failedHarness.controller.statusAXToken == "error")

        clearDefaults()
        let abortedHarness = try makeHarness()
        abortedHarness.delegate.updater?(abortedHarness.sparkleUpdater, didAbortWithError: NSError(domain: "test", code: 1))
        #expect(abortedHarness.controller.reconciledStatus.lastCheck?.outcome == .failed)
        #expect(abortedHarness.controller.statusAXToken == "error")
    }

    @Test(arguments: [
        "nil-success",
        "non-sparkle-error",
        "no-update",
        "canceled",
        "authorize-later",
        "default-sparkle-error",
    ])
    func cycleFinishedClearsBackgroundDownloadForTerminalOutcomes(outcome: String) throws {
        clearDefaults()
        defer { clearDefaults() }
        let harness = try makeHarness()
        harness.controller.ingestBackgroundDownloadStarted(version: "1.3.9")

        switch outcome {
        case "nil-success":
            harness.controller.ingestCycleFinished(error: nil)
        case "non-sparkle-error":
            harness.controller.ingestCycleFinished(error: NSError(domain: "test", code: 1))
        case "no-update":
            harness.controller.ingestCycleFinished(error: sparkleError(.noUpdateError))
        case "canceled":
            harness.controller.ingestCycleFinished(error: sparkleError(.installationCanceledError))
        case "authorize-later":
            harness.controller.ingestCycleFinished(error: sparkleError(.installationAuthorizeLaterError))
        case "default-sparkle-error":
            harness.controller.ingestCycleFinished(error: sparkleError(.downloadError))
        default:
            #expect(Bool(false), "unhandled terminal outcome \(outcome)")
        }

        #expect(harness.controller.backgroundDownload == nil)
    }

    @Test func userDriverFoundThenLateDelegateFoundKeepsLiveReadyToInstallState() throws {
        clearDefaults()
        defer { clearDefaults() }
        let harness = try makeHarness()
        let item = try appcastItem(version: "1.3.9", notes: "release notes")

        var choices: [SPUUserUpdateChoice] = []
        harness.userDriver.showUpdateFound(
            with: item,
            state: try userUpdateState(stage: .downloaded)
        ) { choice in
            choices.append(choice)
        }
        #expect(isolatedDefaults.defaults.data(forKey: statusKey) == nil)

        harness.delegate.updater?(harness.sparkleUpdater, didFindValidUpdate: item)
        let firstBlob = try persistedBlob()

        #expect(choices.isEmpty)
        #expect(harness.controller.activity == .readyToInstall(version: "1.3.9", releaseNotes: "release notes"))
        #expect(harness.controller.hasLiveUpdateReply)
        #expect(harness.controller.reconciledStatus.lastCheck?.outcome == .found)
        #expect(harness.controller.statusAXToken == "ready_to_install")
        #expect(try persistedBlob() == firstBlob)
    }

    @Test func userDriverResultsDoNotPersistButMatchingDelegateCallbacksDo() throws {
        clearDefaults()
        let foundHarness = try makeHarness()
        let item = try appcastItem(version: "1.3.9", notes: "release notes")
        foundHarness.userDriver.showUpdateFound(
            with: item,
            state: try userUpdateState(stage: .notDownloaded)
        ) { _ in }
        #expect(isolatedDefaults.defaults.data(forKey: statusKey) == nil)
        #expect(foundHarness.controller.reconciledStatus.lastCheck == nil)

        foundHarness.delegate.updater?(foundHarness.sparkleUpdater, didFindValidUpdate: item)
        #expect(foundHarness.controller.reconciledStatus.availableVersion == "1.3.9")
        #expect(foundHarness.controller.reconciledStatus.lastCheck?.outcome == .found)
        #expect(try persistedBlob().isEmpty == false)

        clearDefaults()
        let noUpdateHarness = try makeHarness()
        noUpdateHarness.delegate.updater?(noUpdateHarness.sparkleUpdater, didFindValidUpdate: item)
        let foundBlob = try persistedBlob()
        var noUpdateAcknowledged = false
        noUpdateHarness.userDriver.showUpdateNotFoundWithError(sparkleError(.noUpdateError)) {
            noUpdateAcknowledged = true
        }
        #expect(noUpdateAcknowledged)
        #expect(try persistedBlob() == foundBlob)
        #expect(noUpdateHarness.controller.reconciledStatus.lastCheck?.outcome == .found)

        noUpdateHarness.delegate.updater?(
            noUpdateHarness.sparkleUpdater,
            didFinishUpdateCycleFor: .updates,
            error: sparkleError(.noUpdateError)
        )
        #expect(noUpdateHarness.controller.availableUpdate == nil)
        #expect(noUpdateHarness.controller.reconciledStatus.availableVersion == nil)
        #expect(noUpdateHarness.controller.reconciledStatus.lastCheck?.outcome == .upToDate)
        #expect(try persistedBlob() != foundBlob)

        clearDefaults()
        let errorHarness = try makeHarness()
        errorHarness.delegate.updater?(errorHarness.sparkleUpdater, didFindValidUpdate: item)
        let errorSeedBlob = try persistedBlob()
        var errorAcknowledged = false
        errorHarness.userDriver.showUpdaterError(NSError(domain: "test", code: 1)) {
            errorAcknowledged = true
        }
        #expect(errorAcknowledged)
        #expect(try persistedBlob() == errorSeedBlob)
        #expect(errorHarness.controller.reconciledStatus.lastCheck?.outcome == .found)

        errorHarness.delegate.updater?(errorHarness.sparkleUpdater, didAbortWithError: NSError(domain: "test", code: 1))
        #expect(errorHarness.controller.reconciledStatus.availableVersion == "1.3.9")
        #expect(errorHarness.controller.reconciledStatus.lastCheck?.outcome == .failed)
        #expect(try persistedBlob() != errorSeedBlob)
    }

    @Test func installationCancelAndAuthorizeLaterPreserveStagedOutcome() throws {
        clearDefaults()
        defer { clearDefaults() }
        let harness = try makeHarness()
        let item = try appcastItem(version: "1.3.9", notes: "release notes")

        harness.delegate.updater?(harness.sparkleUpdater, didFindValidUpdate: item)
        _ = harness.delegate.updater?(
            harness.sparkleUpdater,
            willInstallUpdateOnQuit: item,
            immediateInstallationBlock: {}
        )
        let stagedBlob = try persistedBlob()

        harness.delegate.updater?(
            harness.sparkleUpdater,
            didFinishUpdateCycleFor: .updates,
            error: sparkleError(.installationCanceledError)
        )
        harness.delegate.updater?(
            harness.sparkleUpdater,
            didFinishUpdateCycleFor: .updates,
            error: sparkleError(.installationAuthorizeLaterError)
        )

        #expect(try persistedBlob() == stagedBlob)
        #expect(harness.controller.reconciledStatus.availableVersion == "1.3.9")
        #expect(harness.controller.reconciledStatus.lastCheck?.outcome == .staged)
        #expect(harness.controller.durableUpdateStatus == .staged(version: "1.3.9", releaseNotes: "release notes"))
    }

    @Test func durableStatusResolutionMatrix() throws {
        clearDefaults()
        defer { clearDefaults() }
        let harness = try makeHarness()
        let controller = harness.controller

        for status in durableStatusCases {
            applyDurableStatus(status, to: controller)
            #expect(controller.durableUpdateStatus == status)
        }
    }

    @Test func durableStatusSurfaceMatrix() throws {
        clearDefaults()
        defer { clearDefaults() }
        let harness = try makeHarness()
        let controller = harness.controller

        let cases: [(DurableUpdateStatus, String, UpdatesPaneBlock)] = [
            (.deferred(version: "1.3.9"), "deferred_install", .deferred),
            (.staged(version: "1.3.9", releaseNotes: "release notes"), "staged_ready", .stagedReady),
            (.failedWithAvailable(version: "1.3.9"), "error", .failed),
            (.available(version: "1.3.9", releaseNotes: "release notes"), "update_available", .available),
            (.failed, "error", .failed),
            (.upToDate, "up_to_date", .empty),
            (.idle, "idle", .empty)
        ]

        for (status, axToken, paneBlock) in cases {
            applyDurableStatus(status, to: controller)
            #expect(controller.statusAXToken == axToken)
            #expect(updatesPaneBlock(
                status: controller.durableUpdateStatus,
                activity: controller.activity,
                backgroundDownload: controller.backgroundDownload,
                stagedBlockSuppressed: controller.stagedBlockSuppressed
            ) == paneBlock)
        }
    }

    @Test func liveActivityKeepsMenuAndSidebarOnDurableFacts() throws {
        clearDefaults()
        defer { clearDefaults() }
        let harness = try makeHarness()
        let controller = harness.controller

        controller.applyDebugFixture(
            activity: .downloading(version: "1.3.9", receivedBytes: 1, totalBytes: 2),
            availableUpdate: AvailableUpdate(version: "1.3.9", releaseNotes: nil),
            lastCheck: ReconciledUpdateStatus.LastCheck(checkedAt: Date(), outcome: .found)
        )
        #expect(controller.statusAXToken == "downloading")
        #expect(controller.durableUpdateStatus == .available(version: "1.3.9", releaseNotes: nil))

        controller.applyDebugFixture(
            activity: .checking,
            lastCheck: ReconciledUpdateStatus.LastCheck(checkedAt: Date(), outcome: .upToDate)
        )
        #expect(controller.statusAXToken == "checking")
        #expect(controller.durableUpdateStatus == .upToDate)
    }

    @Test func failedCheckAfterStagedUpdateKeepsCompositeAvailableFailure() throws {
        clearDefaults()
        defer { clearDefaults() }
        let harness = try makeHarness()
        let item = try appcastItem(version: "1.3.9", notes: "release notes")

        harness.delegate.updater?(harness.sparkleUpdater, didFindValidUpdate: item)
        _ = harness.delegate.updater?(
            harness.sparkleUpdater,
            willInstallUpdateOnQuit: item,
            immediateInstallationBlock: {}
        )
        harness.delegate.updater?(
            harness.sparkleUpdater,
            didFinishUpdateCycleFor: .updatesInBackground,
            error: NSError(domain: "test", code: 1)
        )

        #expect(harness.controller.reconciledStatus.availableVersion == "1.3.9")
        #expect(harness.controller.reconciledStatus.lastCheck?.outcome == .failed)
        #expect(!harness.controller.updateIsStaged)
        #expect(harness.controller.updateIsAvailable)
        #expect(harness.controller.updateCheckFailed)
        #expect(harness.controller.durableUpdateStatus == .failedWithAvailable(version: "1.3.9"))
        #expect(harness.controller.statusAXToken == "error")
        #expect(updatesPaneBlock(
            status: harness.controller.durableUpdateStatus,
            activity: harness.controller.activity,
            backgroundDownload: harness.controller.backgroundDownload,
            stagedBlockSuppressed: harness.controller.stagedBlockSuppressed
        ) == .failed)
    }

    private func makeHarness(
        runningVersion: @escaping UpdateController.RunningVersionProvider = { "1.3.8" }
    ) throws -> DelegateHarness {
        try DelegateHarness(
            feedURL: validFeedURL,
            publicKey: validPublicKey,
            defaults: isolatedDefaults.defaults,
            runningVersion: runningVersion
        )
    }

    private func appcastItem(
        version: String,
        buildVersion: String? = nil,
        notes: String? = nil
    ) throws -> SUAppcastItem {
        let buildVersion = buildVersion ?? version
        var dictionary: [String: Any] = [
            "title": "solstone \(version)",
            "sparkle:version": buildVersion,
            "sparkle:shortVersionString": version,
            "enclosure": [
                "url": "https://updates.solstone.app/solstone_\(buildVersion).zip",
                "length": "42",
                "sparkle:version": buildVersion,
                "sparkle:shortVersionString": version
            ]
        ]
        if let notes {
            dictionary["description"] = notes
        }

        return try #require(SUAppcastItem(dictionary: dictionary))
    }

    private func userUpdateState(stage: SPUUserUpdateStage) throws -> SPUUserUpdateState {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        archiver.encode(stage.rawValue, forKey: "SPUUserUpdateStateStage")
        archiver.encode(true, forKey: "SPUUserUpdateStateUserInitiated")
        archiver.finishEncoding()

        let unarchiver = try NSKeyedUnarchiver(forReadingFrom: archiver.encodedData)
        unarchiver.requiresSecureCoding = true
        defer { unarchiver.finishDecoding() }

        return try #require(SPUUserUpdateState(coder: unarchiver) as SPUUserUpdateState?)
    }

    private func persistedBlob() throws -> Data {
        try #require(isolatedDefaults.defaults.data(forKey: statusKey))
    }

    private func sparkleError(_ code: SUError) -> NSError {
        NSError(domain: SUSparkleErrorDomain, code: Int(code.rawValue))
    }

    private func assertUpdatesPaneStagedOutput(for controller: UpdateController) {
        #expect(controller.updateIsStaged)
        #expect(controller.stagedVersion == "1.3.9")
        #expect(UpdatesCopy(provider: .solstone).stagedReadyTitle(version: "1.3.9") == "ready to install v1.3.9")
    }

    private func clearDefaults() {
        isolatedDefaults.clear()
    }

    private var durableStatusCases: [DurableUpdateStatus] {
        [
            .deferred(version: "1.3.9"),
            .staged(version: "1.3.9", releaseNotes: "release notes"),
            .failedWithAvailable(version: "1.3.9"),
            .available(version: "1.3.9", releaseNotes: "release notes"),
            .failed,
            .upToDate,
            .idle
        ]
    }

    private func applyDurableStatus(_ status: DurableUpdateStatus, to controller: UpdateController) {
        let now = Date()

        switch status {
        case .deferred(let version):
            controller.applyDebugFixture(
                activity: .idle,
                deferredInstallIntent: DeferredInstallIntent(version: version, requestedAt: now)
            )
        case .staged(let version, let releaseNotes):
            controller.applyDebugFixture(
                activity: .idle,
                availableUpdate: AvailableUpdate(version: version, releaseNotes: releaseNotes),
                lastCheck: ReconciledUpdateStatus.LastCheck(checkedAt: now, outcome: .staged)
            )
        case .failedWithAvailable(let version):
            controller.applyDebugFixture(
                activity: .idle,
                availableUpdate: AvailableUpdate(version: version, releaseNotes: nil),
                lastCheck: ReconciledUpdateStatus.LastCheck(checkedAt: now, outcome: .failed)
            )
        case .available(let version, let releaseNotes):
            controller.applyDebugFixture(
                activity: .idle,
                availableUpdate: AvailableUpdate(version: version, releaseNotes: releaseNotes),
                lastCheck: ReconciledUpdateStatus.LastCheck(checkedAt: now, outcome: .found)
            )
        case .failed:
            controller.applyDebugFixture(
                activity: .idle,
                lastCheck: ReconciledUpdateStatus.LastCheck(checkedAt: now, outcome: .failed)
            )
        case .upToDate:
            controller.applyDebugFixture(
                activity: .idle,
                lastCheck: ReconciledUpdateStatus.LastCheck(checkedAt: now, outcome: .upToDate)
            )
        case .idle:
            controller.applyDebugFixture(activity: .idle)
        }
    }
}

@MainActor
private final class DelegateHarness {
    let spy: SpyUpdater
    let controller: UpdateController
    let userDriver: SparkleUserDriver
    let delegate: any SPUUpdaterDelegate
    let sparkleUpdater: SPUUpdater

    init(
        feedURL: String,
        publicKey: String,
        defaults: UserDefaults,
        runningVersion: @escaping UpdateController.RunningVersionProvider
    ) throws {
        let spy = SpyUpdater()
        var capturedUserDriver: SparkleUserDriver?
        var capturedDelegate: (any SPUUpdaterDelegate)?

        self.spy = spy
        self.controller = UpdateController(
            feedURL: feedURL,
            publicKey: publicKey,
            runningVersion: runningVersion,
            log: updateKitTestLog,
            errorDomain: updateKitTestErrorDomain,
            defaults: defaults
        ) { userDriver, delegate in
            capturedUserDriver = userDriver
            capturedDelegate = delegate
            return spy
        }
        self.userDriver = try #require(capturedUserDriver)
        self.delegate = try #require(capturedDelegate)
        self.sparkleUpdater = SPUUpdater(
            hostBundle: .main,
            applicationBundle: .main,
            userDriver: self.userDriver,
            delegate: self.delegate
        )
    }
}
