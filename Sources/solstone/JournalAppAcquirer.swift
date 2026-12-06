// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Darwin
import Foundation
import os
import SolstoneCore
import Sparkle

struct IsolatedVerifiedDMG: Sendable {
    let heldFD: Int32
    let targetSHA256Hex: String
    let offerSHA256Hex: String
}

@MainActor
protocol JournalUpdateAuthClient {
    func fetchTrustBundle(from url: URL, maxBytes: Int) async throws -> Data
    func fetchOffer(from url: URL, maxBytes: Int) async throws -> Data
}

@MainActor
protocol JournalUpdateAuthVerifier {
    func commitTrust(_ trustData: Data, now: Date) throws
    func evaluateOffer(
        _ offerData: Data,
        item: AppcastItem,
        relativePath: String,
        installedShortVersion: String?,
        installedBuild: UInt64,
        now: Date
    ) throws -> String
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
    ) throws -> IsolatedVerifiedDMG
    func revalidateStagedOffer(
        _ offerData: Data,
        item: AppcastItem,
        relativePath: String,
        targetSHA256Hex: String,
        now: Date
    ) throws
    func bundleTreeDigest(at bundleURL: URL) throws -> String
    func fileMatchesFD(at fileURL: URL, fd: Int32) throws
    func readRawInfoPlist(at bundleURL: URL) throws -> [String: Any]
}

@MainActor
struct JournalAppAcquirer {
    var appcastFeedResolver: @MainActor @Sendable () -> JournalHandoffFeedSelection
    var appcastClient: any AppcastClient
    var updateAuthClient: any JournalUpdateAuthClient
    var updateAuthVerifier: any JournalUpdateAuthVerifier
    var hostArchProvider: @Sendable () -> String?
    var downloader: any DMGDownloader
    var mounter: any DiskImageMounter
    var trustVerifier: any TrustVerifier
    var publicEDKeyBase64: String
    var maxDMGBytes: Int64
    var applicationsURL: URL
    var fileManager: FileManager
    var runningJournal: any RunningJournalController
    var runningTerminationTimeout: Duration
    var runningTerminationPollInterval: Duration
    var now: @Sendable () -> Date

    static func live(
        defaults: UserDefaults = .standard,
        trustVerifier: any TrustVerifier = LiveTrustVerifier(),
        runningJournal: any RunningJournalController = LiveRunningJournalController()
    ) -> JournalAppAcquirer {
        JournalAppAcquirer(
            appcastFeedResolver: { JournalHandoffFeed.resolve(defaults: defaults) },
            appcastClient: LiveAppcastClient(),
            updateAuthClient: LiveJournalUpdateAuthClient(),
            updateAuthVerifier: LiveJournalUpdateAuthVerifier(),
            hostArchProvider: { SolstoneCoreAbout.nativeMacOSArch() },
            downloader: LiveDMGDownloader(),
            mounter: LiveDiskImageMounter(),
            trustVerifier: trustVerifier,
            publicEDKeyBase64: Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String
                ?? JournalHandoffConstants.productionPublicEDKeyBase64,
            maxDMGBytes: JournalHandoffConstants.maxDMGBytes,
            applicationsURL: URL(fileURLWithPath: "/Applications", isDirectory: true),
            fileManager: .default,
            runningJournal: runningJournal,
            runningTerminationTimeout: .seconds(15),
            runningTerminationPollInterval: .milliseconds(250),
            now: Date.init
        )
    }

    static func normalizedHostArch(_ raw: String?) -> String? {
        guard let raw else { return nil }
        switch raw.lowercased() {
        case "arm64", "aarch64":
            return "aarch64"
        case "x86_64":
            return "x86_64"
        default:
            return nil
        }
    }

    func acquire(progress: @MainActor (AcquirePhase) -> Void) async throws -> URL {
        // 1. Host architecture gate before any network, state, or mount call.
        //    Rosetta 2 on Apple Silicon resolves to "arm64" -> "aarch64" via sysctl.proc_translated.
        guard Self.normalizedHostArch(hostArchProvider()) == "aarch64" else {
            throw JournalHandoffFailure.unsupportedArchitecture
        }

        // 2. /Applications exists, is not a symlink, and is writable.
        try requireWritableApplicationsDirectory()

        // 3. Resolve feed URL and strip path to canonical scheme://host[:port] origin.
        progress(.fetchingAppcast)
        let selection = appcastFeedResolver()
        guard let origin = SPUUpdateAuth.canonicalOriginURL(from: selection.url),
              SPUUpdateAuth.isApprovedBare(selection.url, origin: origin),
              let trustURL = URL(string: "/solstone/update-auth/v1/trust.cbor", relativeTo: origin)?.absoluteURL,
              let offerURL = URL(string: "/solstone/update-auth/v1/\(JournalHandoffConstants.journalProduct)/release/offer.cose", relativeTo: origin)?.absoluteURL
        else {
            throw JournalHandoffFailure.invalidAppcast("feed URL is not an allowed bare same-origin address")
        }
        Logger.setup.notice("journal handoff feed: \(selection.feed.logDescription, privacy: .public)")

        // 4. Trust-before-offer: fetch and immediately commit trust.cbor before requesting offer.cose.
        let trustData: Data
        do {
            trustData = try await updateAuthClient.fetchTrustBundle(
                from: trustURL,
                maxBytes: Int(SPUUpdateAuth.maxBundleBytes())
            )
        } catch let failure as JournalHandoffFailure {
            throw failure
        } catch {
            throw JournalHandoffFailure.updateAuthFailed("trust bundle unavailable: \(error)")
        }
        try updateAuthVerifier.commitTrust(trustData, now: now())

        // 5. Fetch offer.cose (<= 128 KiB).
        let offerData: Data
        do {
            offerData = try await updateAuthClient.fetchOffer(
                from: offerURL,
                maxBytes: Int(SPUUpdateAuth.maxOfferBytes())
            )
        } catch let failure as JournalHandoffFailure {
            throw failure
        } catch {
            throw JournalHandoffFailure.updateAuthFailed("update offer unavailable: \(error)")
        }

        // 6. Fetch and strictly parse appcast.xml.
        Logger.setup.info("journal handoff: fetching journal appcast")
        let appcastData: Data
        do {
            appcastData = try await appcastClient.fetchAppcast(from: selection.url)
        } catch let failure as JournalHandoffFailure {
            throw failure
        } catch {
            throw JournalHandoffFailure.appcastUnavailable(String(describing: error))
        }

        progress(.selectingLatestSparkleVersion)
        let item = try JournalAppcastParser.latestItem(from: appcastData, origin: origin)
        guard let relativePath = SPUUpdateAuth.relativePath(for: item.url, origin: origin) else {
            throw JournalHandoffFailure.invalidAppcast("enclosure URL is outside the approved bare origin")
        }

        progress(.validatingLength)
        try validateLength(item.length, maxBytes: maxDMGBytes)

        // Read existing installed trusted journal.app raw Info.plist (never Bundle(url:) cache).
        let (installedShortVersion, installedBuild) = await readInstalledTrustedCoordinates()

        // 7. Authenticate and match offer.cose BEFORE downloading the DMG.
        //    Do NOT advance accepted_release / sequence until isolated DMG dual verification succeeds.
        _ = try updateAuthVerifier.evaluateOffer(
            offerData,
            item: item,
            relativePath: relativePath,
            installedShortVersion: installedShortVersion,
            installedBuild: installedBuild,
            now: now()
        )

        // 8. Download DMG into a private 0700 temp dir, stream-copy to a fresh 0600 file,
        //    and verify length + SHA-256 + Ed25519 + ML-DSA-65 before committing lane watermark.
        progress(.downloadingDMG)
        let dmgURL = try await downloader.downloadDMG(
            from: item.url,
            expectedLength: item.length,
            maxBytes: maxDMGBytes
        )
        let isolatedDir = fileManager.temporaryDirectory
            .appendingPathComponent("journal-auth-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(
            at: isolatedDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        _ = chmod(isolatedDir.path, 0o700)
        var heldFD: Int32 = -1
        defer {
            if heldFD >= 0 {
                close(heldFD)
                heldFD = -1
            }
            try? fileManager.removeItem(at: dmgURL)
            try? fileManager.removeItem(at: isolatedDir)
        }

        do {
            try validateDownloadedLength(fileURL: dmgURL, expectedLength: item.length)

            progress(.verifyingEdDSA)
            let isolatedDMGURL = isolatedDir.appendingPathComponent("verified-\(UUID().uuidString).dmg", isDirectory: false)
            let verified = try updateAuthVerifier.isolateAndVerifyDMG(
                sourceURL: dmgURL,
                isolatedURL: isolatedDMGURL,
                trustData: trustData,
                offerData: offerData,
                item: item,
                relativePath: relativePath,
                publicEDKeyBase64: publicEDKeyBase64,
                installedShortVersion: installedShortVersion,
                installedBuild: installedBuild,
                now: now()
            )
            heldFD = verified.heldFD
            try? fileManager.removeItem(at: dmgURL)

            // 9. Verify held FD identity pre- and post-attach while keeping FD open until detach completes.
            if heldFD >= 0 {
                try updateAuthVerifier.fileMatchesFD(at: isolatedDMGURL, fd: heldFD)
            }
            progress(.mountingDMG)
            let mounted = try await mounter.mount(dmgURL: isolatedDMGURL)
            do {
                if heldFD >= 0 {
                    try updateAuthVerifier.fileMatchesFD(at: isolatedDMGURL, fd: heldFD)
                }

                // 10. Verify mounted journal.app: non-symlink, codesign + Team ID, raw Info.plist identity,
                //     and capture deterministic tree digest.
                progress(.verifyingJournalAppTrust)
                try requireNonSymlinkDirectory(at: mounted.journalAppURL)
                try await trustVerifier.verifyJournalApp(at: mounted.journalAppURL, variant: .downloaded)
                try verifyRawBundleIdentity(at: mounted.journalAppURL, expectedItem: item)
                let mountedTreeDigest = try updateAuthVerifier.bundleTreeDigest(at: mounted.journalAppURL)

                // 11-12. Stage with ditto, revalidate offer/revocation/expiry + codesign + raw Info.plist
                //        + treeDigest BEFORE quiescing running journal.app or swapping into /Applications.
                progress(.installingToApplications)
                let installedURL = try await installJournalApp(
                    from: mounted.journalAppURL,
                    expectedItem: item,
                    relativePath: relativePath,
                    offerData: offerData,
                    targetSHA256Hex: verified.targetSHA256Hex,
                    expectedTreeDigest: mountedTreeDigest
                )

                progress(.clearingQuarantine)
                try? await clearQuarantine(at: installedURL)

                progress(.cleaningTemporaryFiles)
                await mounter.detach(mounted)
                if heldFD >= 0 {
                    close(heldFD)
                    heldFD = -1
                }
                return installedURL
            } catch {
                await mounter.detach(mounted)
                if heldFD >= 0 {
                    close(heldFD)
                    heldFD = -1
                }
                throw error
            }
        } catch {
            progress(.cleaningTemporaryFiles)
            throw error
        }
    }

    private func readInstalledTrustedCoordinates() async -> (String?, UInt64) {
        let installedURL = applicationsURL.appendingPathComponent("journal.app", isDirectory: true)
        var st = stat()
        guard lstat(installedURL.path, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFDIR,
              (try? await trustVerifier.verifyJournalApp(at: installedURL, variant: .installed)) != nil,
              let info = try? updateAuthVerifier.readRawInfoPlist(at: installedURL),
              let shortVer = info["CFBundleShortVersionString"] as? String,
              let buildStr = info["CFBundleVersion"] as? String
        else {
            return (nil, 0)
        }
        var buildNum: UInt64 = 0
        guard SPUUpdateAuth.parseStrictBuildNumber(buildStr, outBuild: &buildNum) else {
            return (nil, 0)
        }
        return (shortVer, buildNum)
    }

    private func verifyRawBundleIdentity(at bundleURL: URL, expectedItem: AppcastItem) throws {
        let rawInfo = try updateAuthVerifier.readRawInfoPlist(at: bundleURL)
        guard let bundleID = rawInfo["CFBundleIdentifier"] as? String,
              bundleID == JournalHandoffConstants.journalBundleIdentifier
        else {
            throw JournalHandoffFailure.trustFailed("bundle identifier mismatch in raw Info.plist")
        }
        guard let expectedShort = expectedItem.shortVersionString,
              let actualShort = rawInfo["CFBundleShortVersionString"] as? String,
              actualShort == expectedShort
        else {
            throw JournalHandoffFailure.trustFailed("short version mismatch in raw Info.plist")
        }
        guard let rawBuild = rawInfo["CFBundleVersion"] as? String else {
            throw JournalHandoffFailure.trustFailed("missing build version in raw Info.plist")
        }
        var parsedBuild: UInt64 = 0
        guard SPUUpdateAuth.parseStrictBuildNumber(rawBuild, outBuild: &parsedBuild),
              parsedBuild == UInt64(expectedItem.version)
        else {
            throw JournalHandoffFailure.trustFailed("build number mismatch in raw Info.plist")
        }
    }

    private func requireNonSymlinkDirectory(at url: URL) throws {
        var st = stat()
        guard lstat(url.path, &st) == 0 else {
            throw JournalHandoffFailure.trustFailed("application bundle missing")
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR else {
            throw JournalHandoffFailure.trustFailed("application bundle must be a real directory")
        }
    }

    private func validateLength(_ length: Int64, maxBytes: Int64) throws {
        guard length > 0, length <= maxBytes else {
            throw JournalHandoffFailure.lengthExceedsCap(length: length, cap: maxBytes)
        }
    }

    private func validateDownloadedLength(fileURL: URL, expectedLength: Int64) throws {
        var st = stat()
        guard lstat(fileURL.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw JournalHandoffFailure.trustFailed("downloaded disk image is not a regular file")
        }
        let actualLength = Int64(st.st_size)
        guard actualLength == expectedLength else {
            throw JournalHandoffFailure.lengthMismatch(expected: expectedLength, actual: actualLength)
        }
    }

    private func requireWritableApplicationsDirectory() throws {
        var st = stat()
        guard lstat(applicationsURL.path, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFDIR
        else {
            throw JournalHandoffFailure.applicationsDirectoryUnavailable
        }

        guard fileManager.isWritableFile(atPath: applicationsURL.path) else {
            throw JournalHandoffFailure.applicationsDirectoryUnwritable
        }
    }

    private func installJournalApp(
        from sourceURL: URL,
        expectedItem: AppcastItem,
        relativePath: String,
        offerData: Data,
        targetSHA256Hex: String,
        expectedTreeDigest: String
    ) async throws -> URL {
        try requireWritableApplicationsDirectory()

        let destinationURL = applicationsURL.appendingPathComponent("journal.app", isDirectory: true)
        let stageURL = applicationsURL.appendingPathComponent(
            ".journal.app.staging-\(UUID().uuidString)", isDirectory: true
        )

        do {
            try await JournalHandoffProcessRunner.run(
                executable: "/usr/bin/ditto",
                arguments: [sourceURL.path, stageURL.path]
            ).throwIfFailed("ditto")

            // Revalidate staged bundle BEFORE quiescing running journal.app or swapping into /Applications.
            try updateAuthVerifier.revalidateStagedOffer(
                offerData,
                item: expectedItem,
                relativePath: relativePath,
                targetSHA256Hex: targetSHA256Hex,
                now: now()
            )
            try requireNonSymlinkDirectory(at: stageURL)
            try await trustVerifier.verifyJournalApp(at: stageURL, variant: .downloaded)
            try verifyRawBundleIdentity(at: stageURL, expectedItem: expectedItem)
            let stagedTreeDigest = try updateAuthVerifier.bundleTreeDigest(at: stageURL)
            guard stagedTreeDigest == expectedTreeDigest else {
                throw JournalHandoffFailure.trustFailed("staged journal.app changed after extraction")
            }

            try await quiesceRunningJournalBeforeInstall()

            if fileManager.fileExists(atPath: destinationURL.path) {
                _ = try fileManager.replaceItemAt(destinationURL, withItemAt: stageURL, backupItemName: nil, options: [])
            } else {
                try fileManager.moveItem(at: stageURL, to: destinationURL)
            }
            return destinationURL
        } catch let failure as JournalHandoffFailure {
            try? fileManager.removeItem(at: stageURL)
            throw failure
        } catch {
            try? fileManager.removeItem(at: stageURL)
            throw JournalHandoffFailure.installFailed(String(describing: error))
        }
    }

    private func quiesceRunningJournalBeforeInstall() async throws {
        guard runningJournal.runningPID() != nil else {
            return
        }

        Logger.setup.info("journal install: asking running journal to quit before install")
        _ = runningJournal.terminateRunningJournal()
        let deadline = ContinuousClock.now.advanced(by: runningTerminationTimeout)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if runningJournal.runningPID() == nil {
                return
            }
            try await Task.sleep(for: runningTerminationPollInterval)
        }

        Logger.setup.error("journal install: running journal did not quit before timeout")
        throw JournalHandoffFailure.runningJournalWouldNotQuit
    }

    private func clearQuarantine(at url: URL) async throws {
        _ = try? await JournalHandoffProcessRunner.run(
            executable: "/usr/bin/xattr",
            arguments: ["-dr", "com.apple.quarantine", url.path]
        )
    }
}
