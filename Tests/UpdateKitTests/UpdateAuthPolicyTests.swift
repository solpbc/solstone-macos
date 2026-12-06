// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import os
import Sparkle
import Testing
@testable import UpdateKit

@Suite("UpdateAuth policy", .serialized)
@MainActor
struct UpdateAuthPolicyTests {
    private let feedURL = "https://updates.solstone.app/solstone-macos/appcast.xml"
    private let publicKey = "5EP/CLtfMrN2qC8zWsHeIWcPVPjqFH7hW4m8cGX7Qg0="

    @Test func productionRootPinAndLoopbackDisabled() {
        #expect(SPUUpdateAuth.activeRootKeyIDHex() == "fb5e780adab5e79a9afabc56b3cb83410f97ae0f4adf431170b382e935cc22bd")
        #expect(!SPUUpdateAuth.allowsLoopbackHTTP())
        #expect(SPUUpdateAuth.maxBundleBytes() == 1_048_576)
        #expect(SPUUpdateAuth.maxOfferBytes() == 131_072)
        #expect(SPUUpdateAuth.product(forBundleIdentifier: "app.solstone.observer") == "solstone-macos")
        #expect(SPUUpdateAuth.product(forBundleIdentifier: "app.solstone.journal") == "solstone-journal-macos")
        #expect(SPUUpdateAuth.product(forBundleIdentifier: "com.example.other") == nil)
    }

    @Test func bareOriginStripsPathAndRejectsQueriesFragmentsUserinfo() throws {
        let origin = UpdateFeedProbe.approvedOrigin(feedOverride: "https://updates.solstone.app/solstone-macos/appcast.xml")
        #expect(origin.absoluteString == "https://updates.solstone.app")
        #expect(UpdateFeedProbe.isApproved(try #require(URL(string: "https://updates.solstone.app/solstone/update-auth/v1/trust.cbor")), origin: origin))

        for bad in [
            "https://updates.solstone.app/a.dmg?foo=1",
            "https://updates.solstone.app/a.dmg?",
            "https://updates.solstone.app/a.dmg#section",
            "https://user:pw@updates.solstone.app/a.dmg",
            "http://127.0.0.1:8080/a.dmg",
            "https://other.solstone.app/a.dmg",
        ] {
            #expect(!UpdateFeedProbe.isApproved(try #require(URL(string: bad)), origin: origin), "expected rejection for \(bad)")
        }

        let isolated = IsolatedUserDefaults()
        isolated.defaults.set("https://updates.solstone.app/feed.xml?q=1", forKey: "solstone.updates.feedURLOverride")
        #expect(UpdateController.feedURLOverride(from: isolated.defaults) == nil)
        isolated.defaults.set("https://updates.solstone.app/feed.xml#frag", forKey: "solstone.updates.feedURLOverride")
        #expect(UpdateController.feedURLOverride(from: isolated.defaults) == nil)
        isolated.defaults.set("https://updates.solstone.app/custom/appcast.xml", forKey: "solstone.updates.feedURLOverride")
        #expect(UpdateController.feedURLOverride(from: isolated.defaults) == "https://updates.solstone.app/custom/appcast.xml")
    }

    @Test func topDefaultChannelItemRejectsDuplicatesIgnoresDeltasAndOrdersBySemverBuild() throws {
        let origin = try #require(URL(string: "https://updates.solstone.app"))
        let sig = Data(repeating: 7, count: 64).base64EncodedString()
        let xml = Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
          <channel>
            <item>
              <sparkle:version>200</sparkle:version>
              <sparkle:shortVersionString>2.0.90</sparkle:shortVersionString>
              <sparkle:channel>beta</sparkle:channel>
              <enclosure url="https://updates.solstone.app/solstone-macos/releases/v2.0.90/solstone-2.0.90.dmg" length="999" type="application/x-apple-diskimage" sparkle:edSignature="\(sig)" />
            </item>
            <item>
              <sparkle:version>170</sparkle:version>
              <sparkle:shortVersionString>2.0.89</sparkle:shortVersionString>
              <sparkle:deltas>
                <enclosure url="https://updates.solstone.app/solstone-macos/deltas/bad.delta" sparkle:version="999" length="12" type="application/octet-stream" sparkle:edSignature="\(sig)" />
              </sparkle:deltas>
              <enclosure url="https://updates.solstone.app/solstone-macos/releases/v2.0.89/solstone-2.0.89.dmg" length="500" type="application/x-apple-diskimage" sparkle:edSignature="\(sig)" />
            </item>
            <item>
              <sparkle:version>10</sparkle:version>
              <sparkle:shortVersionString>2.1.0</sparkle:shortVersionString>
              <sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion>
              <enclosure url="https://updates.solstone.app/solstone-macos/releases/v2.1.0/solstone-2.1.0.dmg" length="600" type="application/x-apple-diskimage" sparkle:edSignature="\(sig)" />
            </item>
          </channel>
        </rss>
        """.utf8)
        let top = try #require(UpdateFeedProbe.topDefaultChannelItem(inAppcast: xml, origin: origin, systemVersion: "15.5.0"))
        #expect(top.shortVersion == "2.1.0")
        #expect(top.build == 10)
        #expect(top.eligibleForSystem)

        // Duplicate sparkle:version rejected.
        let dup = Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
          <channel>
            <item>
              <sparkle:version>170</sparkle:version>
              <sparkle:shortVersionString>2.0.89</sparkle:shortVersionString>
              <enclosure url="https://updates.solstone.app/solstone-macos/releases/v2.0.89/solstone-2.0.89.dmg" length="500" type="application/x-apple-diskimage" sparkle:edSignature="\(sig)" />
            </item>
            <item>
              <sparkle:version>170</sparkle:version>
              <sparkle:shortVersionString>2.0.89</sparkle:shortVersionString>
              <enclosure url="https://updates.solstone.app/solstone-macos/releases/v2.0.89/solstone-2.0.89.dmg" length="501" type="application/x-apple-diskimage" sparkle:edSignature="\(sig)" />
            </item>
          </channel>
        </rss>
        """.utf8)
        #expect(UpdateFeedProbe.topDefaultChannelItem(inAppcast: dup, origin: origin, systemVersion: "15.5.0") == nil)
    }

    @Test func backgroundFeedLagDoesNotMarkFailedWhileInteractiveAndHardMismatchDo() {
        let isolated = IsolatedUserDefaults()
        let spy = AuthPolicySpyUpdater()
        let controller = UpdateController(
            feedURL: feedURL,
            publicKey: publicKey,
            runningVersion: { "2.0.89" },
            log: Logger(subsystem: "test.updateauth", category: "feedlag"),
            errorDomain: "test.updateauth",
            defaults: isolated.defaults,
            authProduct: nil
        ) { _, _ in spy }

        let feedLag = NSError(
            domain: SUSparkleErrorDomain,
            code: Int(SUError.updateAuthFeedLagError.rawValue),
            userInfo: [NSLocalizedDescriptionKey: "feed lag"]
        )
        let hardMismatch = NSError(
            domain: SUSparkleErrorDomain,
            code: Int(SUError.updateAuthError.rawValue),
            userInfo: [NSLocalizedDescriptionKey: "offer behind appcast"]
        )

        // Start from up-to-date.
        controller.ingestCycleFinished(error: NSError(domain: SUSparkleErrorDomain, code: Int(SUError.noUpdateError.rawValue)))
        #expect(controller.durableUpdateStatus == .upToDate)
        #expect(!controller.updatesNeedAttention)

        // Background cycle -> didAbortWithError + didFinishUpdateCycleFor with feed_lag must NOT mark failed.
        _ = controller.shouldAllowSparkleUpdateCheck(.updatesInBackground)
        controller.ingestCycleFinished(error: feedLag, isBackground: nil, endOfCycle: false)
        #expect(controller.durableUpdateStatus == .upToDate)
        #expect(!controller.updatesNeedAttention)
        controller.ingestCycleFinished(error: feedLag, isBackground: true, endOfCycle: true)
        #expect(controller.durableUpdateStatus == .upToDate)
        #expect(!controller.updatesNeedAttention)

        // Interactive feed_lag DOES record retryable failure.
        _ = controller.shouldAllowSparkleUpdateCheck(.updates)
        controller.ingestCycleFinished(error: feedLag, isBackground: nil, endOfCycle: false)
        #expect(controller.durableUpdateStatus == .failed)
        #expect(controller.updatesNeedAttention)

        // Hard mismatch (e.g. offer < appcast_top) records failure EVEN in background.
        controller.ingestCycleFinished(error: NSError(domain: SUSparkleErrorDomain, code: Int(SUError.noUpdateError.rawValue)))
        _ = controller.shouldAllowSparkleUpdateCheck(.updatesInBackground)
        controller.ingestCycleFinished(error: hardMismatch, isBackground: true, endOfCycle: true)
        #expect(controller.durableUpdateStatus == .failed)
        #expect(controller.updatesNeedAttention)
    }
}

@MainActor
private final class AuthPolicySpyUpdater: SparkleUpdating {
    var automaticallyChecksForUpdates = true
    var updateCheckInterval: TimeInterval = 86_400
    var automaticallyDownloadsUpdates = false
    var sessionInProgress = false
    var userAgentString = "solstone"
    func checkForUpdates() {}
    func checkForUpdatesInBackground() {}
    func start() throws {}
}
