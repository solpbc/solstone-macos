// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Crypto
import Darwin
import Foundation
import JournalMarkKit
import SolstoneCore
import Testing
@testable import solstone

@Suite("Journal direct acquisition post-quantum gates", .serialized)
@MainActor
struct JournalUpdateAuthTests {
    @Test func intelAndUnknownHostRefusedBeforeAnyNetworkAcrossAllThreeFlows() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("intel-gate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        for arch in ["x86_64", nil] as [String?] {
            let authClient = RecordingAuthClient()
            let appcastClient = RecordingAppcastClient()
            let downloader = NoCallDownloader()
            let mounter = NoCallMounter()
            let verifier = RecordingAuthVerifier()
            let runner = IdleJournalRunner()

            let acquirer = JournalAppAcquirer(
                appcastFeedResolver: { JournalHandoffFeedSelection(url: JournalHandoffConstants.appcastURL, feed: .production) },
                appcastClient: appcastClient,
                updateAuthClient: authClient,
                updateAuthVerifier: verifier,
                hostArchProvider: { arch },
                downloader: downloader,
                mounter: mounter,
                trustVerifier: InertTrustVerifier(),
                publicEDKeyBase64: JournalHandoffConstants.productionPublicEDKeyBase64,
                maxDMGBytes: JournalHandoffConstants.maxDMGBytes,
                applicationsURL: dir,
                fileManager: .default,
                runningJournal: runner,
                runningTerminationTimeout: .seconds(1),
                runningTerminationPollInterval: .milliseconds(10),
                now: Date.init
            )

            await #expect(throws: JournalHandoffFailure.unsupportedArchitecture) {
                _ = try await acquirer.acquire { _ in }
            }
            #expect(authClient.events.isEmpty)
            #expect(appcastClient.calls == 0)
            #expect(downloader.calls == 0)
            #expect(mounter.calls == 0)

            // FreshJournalFlow
            let fresh = FreshJournalFlow(dependencies: FreshJournalFlowDependencies(
                acquirer: acquirer,
                runningJournal: runner,
                trustVerifier: InertTrustVerifier()
            ))
            fresh.start()
            try await waitShort { !fresh.state.isBusy && fresh.state != .idle }
            #expect(fresh.state == .failed(.unsupportedArchitecture))
            #expect(!fresh.state.isBusy)
            #expect(!fresh.state.offersJournalAppDownload)

            // OnDiskJournalAdoptionFlow
            let adopt = OnDiskJournalAdoptionFlow(dependencies: OnDiskJournalAdoptionFlowDependencies(
                acquirer: acquirer,
                runningJournal: runner,
                trustVerifier: InertTrustVerifier(),
                handoffFileURL: dir.appendingPathComponent("handoff.json"),
                fileManager: .default,
                now: Date.init,
                discoveryCapableBuild: 9
            ))
            adopt.start(discoveredPath: dir.path, observerName: "test", action: .install)
            try await waitShort { !adopt.state.isBusy && adopt.state != .idle }
            #expect(adopt.state == .failed(.unsupportedArchitecture))
            #expect(!adopt.state.isBusy)
            #expect(!adopt.state.offersJournalAppDownload)

            // JournalHandoffOrchestrator
            let deps = JournalHandoffDependencies(
                appcastClient: appcastClient,
                appcastFeedResolver: { JournalHandoffFeedSelection(url: JournalHandoffConstants.appcastURL, feed: .production) },
                updateAuthClient: authClient,
                updateAuthVerifier: verifier,
                hostArchProvider: { arch },
                downloader: downloader,
                mounter: mounter,
                trustVerifier: InertTrustVerifier(),
                initProbe: InertInitProbe(),
                connectionTester: InertConnTester(),
                runningJournal: runner,
                configFlipper: InertFlipper(),
                handoffFileURL: dir.appendingPathComponent("handoff-orch.json"),
                applicationsURL: dir,
                publicEDKeyBase64: JournalHandoffConstants.productionPublicEDKeyBase64,
                maxDMGBytes: JournalHandoffConstants.maxDMGBytes,
                adoptionTimeout: .milliseconds(50),
                adoptionPollInterval: .milliseconds(5),
                runningTerminationTimeout: .milliseconds(50),
                runningTerminationPollInterval: .milliseconds(5),
                fileManager: .default,
                now: Date.init
            )
            let orch = JournalHandoffOrchestrator(dependencies: deps)
            let appState = AppState.forSnapshot(config: AppConfig(
                serverURL: ServiceMode.bundledServiceURL,
                serverKey: "k",
                serviceMode: .bundled,
                journalPath: dir.path,
                observerName: "obs"
            ))
            let result = await orch.run(appState: appState)
            #expect(result == .failed(.unsupportedArchitecture))
            #expect(orch.step == .failed(.unsupportedArchitecture))
            #expect(!orch.step.offersJournalAppDownload)
            #expect(authClient.events.isEmpty)
            #expect(mounter.calls == 0)
        }
    }

    @Test func rosetta2ResolvesToAarch64() {
        let resolved = SolstoneCoreAbout.nativeMacOSArch(procTranslated: .success(1), hwMachine: "x86_64")
        #expect(JournalAppAcquirer.normalizedHostArch(resolved) == "aarch64")
        let intel = SolstoneCoreAbout.nativeMacOSArch(procTranslated: .success(0), hwMachine: "x86_64")
        #expect(JournalAppAcquirer.normalizedHostArch(intel) == "x86_64")
    }

    @Test func trustBundleCommitsBeforeOfferFetchEvenWhenOfferFails() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tbo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let log = SharedEvents()
        let authClient = RecordingAuthClient(events: log, failOfferWith: JournalHandoffFailure.updateAuthFailed("offer http 404"))
        let verifier = RecordingAuthVerifier(events: log)
        let appcastClient = RecordingAppcastClient()

        let acquirer = JournalAppAcquirer(
            appcastFeedResolver: { JournalHandoffFeedSelection(url: JournalHandoffConstants.appcastURL, feed: .production) },
            appcastClient: appcastClient,
            updateAuthClient: authClient,
            updateAuthVerifier: verifier,
            hostArchProvider: { "arm64" },
            downloader: NoCallDownloader(),
            mounter: NoCallMounter(),
            trustVerifier: InertTrustVerifier(),
            publicEDKeyBase64: JournalHandoffConstants.productionPublicEDKeyBase64,
            maxDMGBytes: JournalHandoffConstants.maxDMGBytes,
            applicationsURL: dir,
            fileManager: .default,
            runningJournal: IdleJournalRunner(),
            runningTerminationTimeout: .seconds(1),
            runningTerminationPollInterval: .milliseconds(10),
            now: Date.init
        )

        await #expect(throws: JournalHandoffFailure.updateAuthFailed("offer http 404")) {
            _ = try await acquirer.acquire { _ in }
        }
        // Proof: trust fetch -> commitTrust -> offer fetch occurred strictly before failure,
        // and appcast was never even fetched.
        #expect(log.items == ["fetch-trust", "commit-trust", "fetch-offer"])
        #expect(appcastClient.calls == 0)
    }

    @Test func stagedTreeDigestMismatchAbortsBeforeQuiescingRunningJournal() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reval-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let sig = Data(repeating: 9, count: 64).base64EncodedString()
        let xml = Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
          <channel>
            <item>
              <sparkle:version>154</sparkle:version>
              <sparkle:shortVersionString>2.0.102</sparkle:shortVersionString>
              <enclosure url="https://updates.solstone.app/journal-macos/releases/v2.0.102/build-154/journal-2.0.102-build-154.dmg" length="5" type="application/x-apple-diskimage" sparkle:edSignature="\(sig)" />
            </item>
          </channel>
        </rss>
        """.utf8)
        let verifier = RecordingAuthVerifier(failDigestOnSecondCall: true)
        let runner = RunningJournalSpy()
        let mounter = FakeMountedBundleMounter(root: dir)

        let acquirer = JournalAppAcquirer(
            appcastFeedResolver: { JournalHandoffFeedSelection(url: JournalHandoffConstants.appcastURL, feed: .production) },
            appcastClient: FixedAppcastClient(data: xml),
            updateAuthClient: RecordingAuthClient(),
            updateAuthVerifier: verifier,
            hostArchProvider: { "arm64" },
            downloader: FixedDMGDownloader(root: dir, bytes: Data("12345".utf8)),
            mounter: mounter,
            trustVerifier: InertTrustVerifier(),
            publicEDKeyBase64: JournalHandoffConstants.productionPublicEDKeyBase64,
            maxDMGBytes: JournalHandoffConstants.maxDMGBytes,
            applicationsURL: dir,
            fileManager: .default,
            runningJournal: runner,
            runningTerminationTimeout: .seconds(1),
            runningTerminationPollInterval: .milliseconds(10),
            now: Date.init
        )

        do {
            _ = try await acquirer.acquire { _ in }
            Issue.record("expected staged digest mismatch refusal")
        } catch let failure as JournalHandoffFailure {
            guard case .trustFailed = failure else {
                Issue.record("unexpected failure \(failure)")
                return
            }
        }
        // Running journal MUST NOT have been terminated when staged revalidation failed!
        #expect(runner.terminateCalls == 0)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("journal.app").path))
    }

    @Test func emptyPassphraseEncryptedDMGRefusedByLiveMounter() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("encdmg-\(UUID().uuidString)", isDirectory: true)
        let src = dir.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        try Data("hi".utf8).write(to: src.appendingPathComponent("x"))
        defer { try? FileManager.default.removeItem(at: dir) }

        let encDMG = dir.appendingPathComponent("empty-pass.dmg")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        proc.arguments = ["create", "-srcfolder", src.path, "-format", "UDZO", "-encryption", "AES-128", "-stdinpass", "-ov", encDMG.path]
        let pipe = Pipe()
        proc.standardInput = pipe
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        try pipe.fileHandleForWriting.write(contentsOf: Data([0]))
        try pipe.fileHandleForWriting.close()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { return }

        do {
            try await LiveDiskImageMounter.verifyUnencrypted(dmgURL: encDMG)
            Issue.record("expected empty-passphrase encrypted DMG refusal")
        } catch let failure as JournalHandoffFailure {
            guard case .mountFailed = failure else {
                Issue.record("unexpected failure \(failure)")
                return
            }
        }
    }

    private func waitShort(_ predicate: @MainActor () -> Bool) async throws {
        for _ in 0..<200 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

@MainActor
private final class SharedEvents {
    var items: [String] = []
}

@MainActor
private final class RecordingAuthClient: JournalUpdateAuthClient {
    let shared: SharedEvents
    var failOfferWith: Error?
    var events: [String] { shared.items }
    init(events: SharedEvents = SharedEvents(), failOfferWith: Error? = nil) {
        self.shared = events
        self.failOfferWith = failOfferWith
    }
    func fetchTrustBundle(from url: URL, maxBytes: Int) async throws -> Data {
        shared.items.append("fetch-trust")
        return Data("trust".utf8)
    }
    func fetchOffer(from url: URL, maxBytes: Int) async throws -> Data {
        shared.items.append("fetch-offer")
        if let failOfferWith { throw failOfferWith }
        return Data("offer".utf8)
    }
}

@MainActor
private final class RecordingAuthVerifier: JournalUpdateAuthVerifier {
    let shared: SharedEvents
    let failDigestOnSecondCall: Bool
    var digestCalls = 0
    init(events: SharedEvents = SharedEvents(), failDigestOnSecondCall: Bool = false) {
        self.shared = events
        self.failDigestOnSecondCall = failDigestOnSecondCall
    }
    func commitTrust(_ trustData: Data, now: Date) throws { shared.items.append("commit-trust") }
    func evaluateOffer(_ offerData: Data, item: AppcastItem, relativePath: String, installedShortVersion: String?, installedBuild: UInt64, now: Date) throws -> String {
        shared.items.append("eval-offer")
        return String(repeating: "a", count: 64)
    }
    func isolateAndVerifyDMG(sourceURL: URL, isolatedURL: URL, trustData: Data, offerData: Data, item: AppcastItem, relativePath: String, publicEDKeyBase64: String, installedShortVersion: String?, installedBuild: UInt64, now: Date) throws -> IsolatedVerifiedDMG {
        try FileManager.default.copyItem(at: sourceURL, to: isolatedURL)
        return IsolatedVerifiedDMG(heldFD: -1, targetSHA256Hex: String(repeating: "b", count: 64), offerSHA256Hex: String(repeating: "a", count: 64))
    }
    func revalidateStagedOffer(_ offerData: Data, item: AppcastItem, relativePath: String, targetSHA256Hex: String, now: Date) throws {}
    func bundleTreeDigest(at bundleURL: URL) throws -> String {
        digestCalls += 1
        if failDigestOnSecondCall && digestCalls >= 2 {
            return String(repeating: "f", count: 64)
        }
        return String(repeating: "d", count: 64)
    }
    func fileMatchesFD(at fileURL: URL, fd: Int32) throws {}
    func readRawInfoPlist(at bundleURL: URL) throws -> [String: Any] {
        [
            "CFBundleIdentifier": JournalHandoffConstants.journalBundleIdentifier,
            "CFBundleShortVersionString": "2.0.102",
            "CFBundleVersion": "154",
        ]
    }
}

@MainActor
private final class RecordingAppcastClient: AppcastClient {
    var calls = 0
    func fetchAppcast(from url: URL) async throws -> Data { calls += 1; return Data() }
}

@MainActor
private final class FixedAppcastClient: AppcastClient {
    let data: Data
    init(data: Data) { self.data = data }
    func fetchAppcast(from url: URL) async throws -> Data { data }
}

@MainActor
private final class NoCallDownloader: DMGDownloader {
    var calls = 0
    func downloadDMG(from url: URL, expectedLength: Int64, maxBytes: Int64) async throws -> URL {
        calls += 1
        throw JournalHandoffFailure.cancelled
    }
}

@MainActor
private final class FixedDMGDownloader: DMGDownloader {
    let root: URL
    let bytes: Data
    init(root: URL, bytes: Data) { self.root = root; self.bytes = bytes }
    func downloadDMG(from url: URL, expectedLength: Int64, maxBytes: Int64) async throws -> URL {
        let u = root.appendingPathComponent("dl-\(UUID().uuidString).dmg")
        try bytes.write(to: u)
        return u
    }
}

@MainActor
private final class NoCallMounter: DiskImageMounter {
    var calls = 0
    func mount(dmgURL: URL) async throws -> MountedDiskImage { calls += 1; throw JournalHandoffFailure.cancelled }
    func detach(_ image: MountedDiskImage) async {}
}

@MainActor
private final class FakeMountedBundleMounter: DiskImageMounter {
    let root: URL
    init(root: URL) { self.root = root }
    func mount(dmgURL: URL) async throws -> MountedDiskImage {
        let mp = root.appendingPathComponent("mp-\(UUID().uuidString)", isDirectory: true)
        let app = mp.appendingPathComponent("journal.app/Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: app.appendingPathComponent("marker"))
        return MountedDiskImage(mountPoint: mp, journalAppURL: mp.appendingPathComponent("journal.app", isDirectory: true))
    }
    func detach(_ image: MountedDiskImage) async { try? FileManager.default.removeItem(at: image.mountPoint) }
}

@MainActor
private final class IdleJournalRunner: RunningJournalController {
    func installedURL() -> URL? { nil }
    func runningPID() -> pid_t? { nil }
    func terminateRunningJournal() -> Bool { true }
    func launchJournal(at url: URL) throws {}
    func launchJournalActivating(at url: URL) throws {}
}

@MainActor
private final class RunningJournalSpy: RunningJournalController {
    var terminateCalls = 0
    func installedURL() -> URL? { nil }
    func runningPID() -> pid_t? { 42424 }
    func terminateRunningJournal() -> Bool { terminateCalls += 1; return true }
    func launchJournal(at url: URL) throws {}
    func launchJournalActivating(at url: URL) throws {}
}

@MainActor
private final class InertInitProbe: InitProbe {
    func probeSetupComplete() async throws -> JournalInitSetupProbe { .incomplete }
}

@MainActor
private final class InertConnTester: ConnectionTester {
    func testPairedIngestConnection(appState: AppState) async -> String? { nil }
}

@MainActor
private final class InertFlipper: ConfigFlipper {
    func flipToExternal(appState: AppState) {}
    func triggerSync(appState: AppState) {}
}
