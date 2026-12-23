import Foundation
import Testing
@testable import UpdateKit

@Suite("UpdatesCopy")
struct UpdatesCopyTests {
    @Test func updateAvailableTitleString() {
        #expect(UpdatesCopy(provider: .solstone).updateAvailableTitle(version: "1.1.0") == "version 1.1.0 is available")
    }

    @Test func updateAvailableSubtitleString() {
        #expect(UpdatesCopy(provider: .solstone).updateAvailableSubtitle(version: "1.1.0") == "solstone 1.1.0 is ready to download.")
    }

    @Test func updateNotificationCopyUsesProviderDisplayName() {
        #expect(UpdatesCopy(provider: .solstone).updateNotificationTitle(version: "1.1.0") == "solstone 1.1.0 is ready when you are")
        #expect(UpdatesCopy(provider: .solstone).updateNotificationBody == "it'll be applied the next time you quit and reopen solstone.")
        #expect(UpdatesCopy(provider: .journal).updateNotificationTitle(version: "1.1.0") == "journal 1.1.0 is ready when you are")
        #expect(UpdatesCopy(provider: .journal).updateNotificationBody == "it'll be applied the next time you quit and reopen journal.")
    }

    @Test func journalLinesCallTheAppByItsBundleDisplayName() throws {
        let copy = UpdatesCopy(provider: try journalProvider(info: ["CFBundleDisplayName": "fixture app"]))
        #expect(copy.appHeader(version: "1.1.0") == "fixture app 1.1.0")
        #expect(copy.actionRelaunchToInstall == MacStrings.macos_updates_restarttoinstall("fixture app"))
        #expect(copy.restartExplanation == MacStrings.macos_updatescopy_journalunavailablewhileapprestarts("fixture app"))
    }

    @Test func journalNameWithoutABundleDisplayNameIsJournal() throws {
        #expect(try journalProvider(info: ["CFBundleName": "fixture"]).appDisplayName == "journal")
    }

    private func journalProvider(info: [String: String]) throws -> UpdatesCopyProvider {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).bundle")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        try PropertyListEncoder().encode(info).write(to: url.appendingPathComponent("Info.plist"))
        return .journal(in: try #require(Bundle(url: url)))
    }

    @Test func downloadingTitleString() {
        #expect(UpdatesCopy(provider: .solstone).downloadingTitle(version: "1.1.0") == "downloading 1.1.0")
    }

    @Test func readyToInstallTitleString() {
        #expect(UpdatesCopy(provider: .solstone).readyToInstallTitle(version: "1.1.0") == "ready to install 1.1.0")
    }

    @Test func stagedReadyStrings() {
        #expect(UpdatesCopy(provider: .solstone).stagedReadyTitle(version: "1.1.0") == "ready to install v1.1.0")
        #expect(
            UpdatesCopy(provider: .solstone).lastCheckedStaged(relative: "just now", version: "1.1.0")
                == "last checked just now · version 1.1.0 ready to install"
        )
    }

    @Test func installingTitleString() {
        #expect(UpdatesCopy(provider: .solstone).installingTitle(version: "1.1.0") == "installing 1.1.0")
    }

    @Test func installingSubtitleString() {
        #expect(UpdatesCopy(provider: .solstone).installingSubtitle == "solstone is handing off to the installer.")
    }

    @Test func extractingSubtitleString() {
        #expect(UpdatesCopy(provider: .solstone).extractingSubtitle == "download complete, finalizing.")
    }

    @Test func byteProgressWithTotalString() {
        #expect(UpdatesCopy(provider: .solstone).byteProgress(receivedBytes: 1_024, totalBytes: 2_048) == "1 KB of 2 KB downloaded.")
    }

    @Test func byteProgressWithoutTotalString() {
        #expect(UpdatesCopy(provider: .solstone).byteProgress(receivedBytes: 1_024, totalBytes: nil) == "1 KB downloaded.")
    }

    @Test func errorMessageString() {
        #expect(UpdatesCopy(provider: .solstone).errorMessage() == "we couldn't check right now.")
    }

    @Test func errorWithAvailableMessageString() {
        #expect(
            UpdatesCopy(provider: .solstone).errorWithAvailableMessage(version: "1.1.0")
                == "we couldn't check right now. version 1.1.0 was found earlier."
        )
    }

    @Test func notRunningStringsAreProviderIndependent() {
        #expect(UpdatesCopy(provider: .solstone).actionRetrying == "retrying…")
        #expect(UpdatesCopy(provider: .journal).actionRetrying == "retrying…")
        #expect(UpdatesCopy(provider: .solstone).updateChecksNotRunningTitle == "update checks aren't running right now")
        #expect(UpdatesCopy(provider: .journal).updateChecksNotRunningTitle == "update checks aren't running right now")
    }

    @Test func deferredStrings() {
        #expect(UpdatesCopy(provider: .solstone).deferredTitle(version: "1.1.0") == "deferred update 1.1.0")
        #expect(UpdatesCopy(provider: .solstone).deferredSubtitle == "deferred, will continue after journal setup.")
    }

    @Test func privacyFootnoteString() {
        let footnote = UpdatesCopy(provider: .solstone).privacyFootnote
        #expect(!footnote.isEmpty)
        #expect(footnote == MacStrings.macos_updates_nousagedataiseversentupdate())
        #expect(UpdatesCopy(provider: .journal).privacyFootnote == footnote)
    }

    @Test func releaseNotesOnlineLinkLabelString() {
        #expect(UpdatesCopy(provider: .solstone).releaseNotesOnlineLinkLabel == "read the full notes online")
    }

    @Test func releaseNotesOnlineURLString() {
        #expect(UpdatesCopy(provider: .solstone).releaseNotesOnlineURL == URL(string: "https://solstone.app/releases/macos")!)
    }

    @Test func lastCheckedRelativeCachesAcrossLocalesAndConcurrentCalls() async {
        let copy = UpdatesCopy(provider: .solstone)
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // Under 60 seconds returns "just now".
        #expect(copy.lastCheckedRelative(checkedAt: now.addingTimeInterval(-30), now: now, language: "en-US") == copy.lastCheckedJustNow)

        // Switches cleanly across locales without retaining stale locale output.
        let fiveMinAgo = now.addingTimeInterval(-300)
        let en = copy.lastCheckedRelative(checkedAt: fiveMinAgo, now: now, language: "en-US")
        let fr = copy.lastCheckedRelative(checkedAt: fiveMinAgo, now: now, language: "fr-FR")
        let de = copy.lastCheckedRelative(checkedAt: fiveMinAgo, now: now, language: "de-DE")
        let enAgain = copy.lastCheckedRelative(checkedAt: fiveMinAgo, now: now, language: "en-US")
        #expect(!en.isEmpty)
        #expect(!fr.isEmpty)
        #expect(!de.isEmpty)
        #expect(fr != de)
        #expect(en == enAgain)

        // Thread-safe under concurrent mixed-locale formatting.
        await withTaskGroup(of: String.self) { group in
            for idx in 0..<24 {
                let lang = idx.isMultiple(of: 2) ? "en-US" : "fr-FR"
                group.addTask {
                    copy.lastCheckedRelative(checkedAt: fiveMinAgo, now: now, language: lang)
                }
            }
            for await formatted in group {
                #expect(!formatted.isEmpty)
            }
        }
    }
}
