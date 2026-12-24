// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CoreGraphics
import Foundation
import Testing
@testable import solstone

/// The planner decides which applications the capture filter keeps out and which of their windows
/// it lets back in. A window of a kept-out app that is not let back in is never captured, so these
/// tests pin what an owner sees: excluded apps never appear, a private window never appears, and an
/// ordinary browser window appears once it reads ordinary.
@Suite("ExclusionPlanner")
struct ExclusionPlannerTests {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    private let firefox = ExclusionApp(pid: 100, name: "Firefox", bundleIdentifier: "org.mozilla.firefox")
    private let chrome = ExclusionApp(pid: 200, name: "Google Chrome", bundleIdentifier: "com.google.Chrome")
    private let safari = ExclusionApp(pid: 300, name: "Safari", bundleIdentifier: "com.apple.Safari")
    private let vault = ExclusionApp(pid: 400, name: "1Password", bundleIdentifier: "com.1password.1password")
    private let terminal = ExclusionApp(pid: 500, name: "Terminal", bundleIdentifier: "com.apple.Terminal")

    private func window(_ id: CGWindowID, _ app: ExclusionApp, _ title: String, layer: Int = 0) -> ExclusionWindow {
        ExclusionWindow(id: id, pid: app.pid, ownerName: app.name, title: title, layer: layer)
    }

    private func settings(
        apps: [String] = [],
        privateBrowsing: Bool = true,
        accessibility: Bool = false,
        patterns: [String] = []
    ) -> ExclusionSettings {
        ExclusionSettings(excludedAppNames: apps, excludePrivateBrowsing: privateBrowsing, accessibilityTitlesWorking: accessibility, titlePatterns: patterns)
    }

    // MARK: - Excluded apps

    @Test func excludedAppIsKeptOutWithNoWindowLetBackIn() {
        var planner = ExclusionPlanner()
        let plan = planner.plan(
            windows: [window(1, vault, "Vault"), window(2, vault, "", layer: 3)],
            apps: [vault],
            settings: settings(apps: ["1password"], privateBrowsing: false),
            accessibilityTitles: [:],
            now: t0
        )
        #expect(plan.hiddenPIDs == [vault.pid])
        #expect(plan.exceptedWindowIDs.isEmpty)
    }

    @Test func excludedAppIsKeptOutBeforeItHasAWindow() {
        var planner = ExclusionPlanner()
        let plan = planner.plan(windows: [], apps: [vault], settings: settings(apps: ["1Password"], privateBrowsing: false), accessibilityTitles: [:], now: t0)
        #expect(plan.hiddenPIDs == [vault.pid])
    }

    // A localized or renamed app still matches by its bundle identifier.
    @Test func excludedAppIsKeptOutByBundleIdentifierUnderAnotherName() {
        var planner = ExclusionPlanner()
        let passwords = ExclusionApp(pid: 600, name: "Passw\u{00F6}rter", bundleIdentifier: "com.apple.Passwords")
        let plan = planner.plan(
            windows: [window(1, passwords, "")],
            apps: [passwords, terminal],
            settings: settings(apps: ["Passwords", "com.apple.Passwords"], privateBrowsing: false),
            accessibilityTitles: [:],
            now: t0
        )
        #expect(plan.hiddenPIDs == [passwords.pid])
    }

    @Test func nothingIsKeptOutWithoutExclusions() {
        var planner = ExclusionPlanner()
        let plan = planner.plan(
            windows: [window(1, firefox, "Example Domain \u{2014} Private Browsing")],
            apps: [firefox],
            settings: settings(privateBrowsing: false),
            accessibilityTitles: [:],
            now: t0
        )
        #expect(plan == .empty)
    }

    // MARK: - Firefox (level 1)

    @Test func firefoxPrivateWindowStaysOutAndOrdinaryWindowIsLetIn() {
        var planner = ExclusionPlanner()
        let plan = planner.plan(
            windows: [
                window(1, firefox, "Example Domain \u{2014} Private Browsing"),
                window(2, firefox, "Example Domain"),
                window(3, firefox, "", layer: 101),  // a menu
            ],
            apps: [firefox],
            settings: settings(),
            accessibilityTitles: [:],
            now: t0
        )
        #expect(plan.hiddenPIDs == [firefox.pid])
        #expect(plan.exceptedWindowIDs == [2, 3])
        #expect(plan.privateWindowCount == 1)
    }

    @Test func firefoxWindowWithoutATitleIsHeldThenLetIn() {
        var planner = ExclusionPlanner()
        let windows = [window(1, firefox, "")]
        let first = planner.plan(windows: windows, apps: [firefox], settings: settings(), accessibilityTitles: [:], now: t0)
        #expect(first.exceptedWindowIDs.isEmpty)
        #expect(first.heldWindowCount == 1)

        let later = planner.plan(windows: windows, apps: [firefox], settings: settings(), accessibilityTitles: [:], now: t0 + ExclusionPlanner.holdLimit)
        #expect(later.exceptedWindowIDs == [1])
    }

    @Test func firefoxWindowWhoseTitleTurnsPrivateIsKeptOutFromThen() {
        var planner = ExclusionPlanner()
        let before = planner.plan(windows: [window(1, firefox, "Mozilla Firefox")], apps: [firefox], settings: settings(), accessibilityTitles: [:], now: t0)
        #expect(before.exceptedWindowIDs == [1])
        let after = planner.plan(windows: [window(1, firefox, "Forged \u{2014} Private Browsing")], apps: [firefox], settings: settings(), accessibilityTitles: [:], now: t0 + 1)
        #expect(after.exceptedWindowIDs.isEmpty)
    }

    // MARK: - Safari, Chrome, Edge, Brave (level 2)

    @Test func accessibilityBrowsersAreNotHeldUnlessReadsWork() {
        var planner = ExclusionPlanner()
        let plan = planner.plan(
            windows: [window(1, chrome, "Example Domain")],
            apps: [chrome, safari],
            settings: settings(accessibility: false),
            accessibilityTitles: [:],
            now: t0
        )
        #expect(plan.hiddenPIDs.isEmpty)
        #expect(planner.windowsNeedingAccessibilityTitles(windows: [window(1, chrome, "Example Domain")], apps: [chrome], settings: settings(accessibility: false)).isEmpty)
    }

    @Test func chromePrivateWindowStaysOutAndOrdinaryAndForgedWindowsAreLetIn() {
        var planner = ExclusionPlanner()
        let windows = [
            window(1, chrome, "Example Domain"),
            window(2, chrome, "Example Domain"),
            window(3, chrome, "Forged - Google Chrome (Incognito)"),
        ]
        #expect(planner.windowsNeedingAccessibilityTitles(windows: windows, apps: [chrome], settings: settings(accessibility: true)) == [chrome.pid])
        let plan = planner.plan(
            windows: windows,
            apps: [chrome],
            settings: settings(accessibility: true),
            accessibilityTitles: [
                1: "Example Domain - Google Chrome (Incognito)",
                2: "Example Domain - Google Chrome",
                3: "Forged - Google Chrome (Incognito) - Google Chrome",
            ],
            now: t0
        )
        #expect(plan.hiddenPIDs == [chrome.pid])
        #expect(plan.exceptedWindowIDs == [2, 3])
        #expect(plan.privateWindowCount == 1)
    }

    @Test func decidedWindowsAreNotReadAgain() {
        var planner = ExclusionPlanner()
        let windows = [window(1, safari, "Example Domain")]
        _ = planner.plan(windows: windows, apps: [safari], settings: settings(accessibility: true), accessibilityTitles: [1: "Example Domain, Private Browsing"], now: t0)
        #expect(planner.windowsNeedingAccessibilityTitles(windows: windows, apps: [safari], settings: settings(accessibility: true)).isEmpty)
        // A later page title change does not let a private window in.
        let later = planner.plan(windows: [window(1, safari, "Another Page")], apps: [safari], settings: settings(accessibility: true), accessibilityTitles: [:], now: t0 + 5)
        #expect(later.exceptedWindowIDs.isEmpty)
        #expect(later.privateWindowCount == 1)
    }

    @Test func unreadableNewWindowIsHeldThenLetInAndStillReadLater() {
        var planner = ExclusionPlanner()
        let windows = [window(1, chrome, "Example Domain")]
        let s = settings(accessibility: true)
        let held = planner.plan(windows: windows, apps: [chrome], settings: s, accessibilityTitles: [:], now: t0)
        #expect(held.exceptedWindowIDs.isEmpty)
        #expect(held.heldWindowCount == 1)

        let letIn = planner.plan(windows: windows, apps: [chrome], settings: s, accessibilityTitles: [:], now: t0 + ExclusionPlanner.holdLimit)
        #expect(letIn.exceptedWindowIDs == [1])
        #expect(planner.windowsNeedingAccessibilityTitles(windows: windows, apps: [chrome], settings: s) == [chrome.pid])

        let read = planner.plan(windows: windows, apps: [chrome], settings: s, accessibilityTitles: [1: "Example Domain - Google Chrome (Incognito)"], now: t0 + 3)
        #expect(read.exceptedWindowIDs.isEmpty)
        #expect(read.privateWindowCount == 1)
    }

    // MARK: - Title patterns

    @Test func titlePatternWindowStaysOutAndItsAppsOtherWindowsAreLetIn() {
        var planner = ExclusionPlanner()
        let plan = planner.plan(
            windows: [window(1, terminal, "ssh bank-prod"), window(2, terminal, "notes")],
            apps: [terminal],
            settings: settings(privateBrowsing: false, patterns: ["BANK"]),
            accessibilityTitles: [:],
            now: t0
        )
        #expect(plan.hiddenPIDs == [terminal.pid])
        #expect(plan.exceptedWindowIDs == [2])
        #expect(plan.titlePatternCount == 1)
    }
}

/// With only some browsers allowed, the others are neither read, which would raise a macOS prompt,
/// nor held, which would protect nothing.
@Suite("Planner with some browsers allowed")
struct PartialBrowserAccessPlannerTests {
    @Test func readsAndHoldsOnlyTheAllowedBrowser() {
        let safari = ExclusionApp(pid: 10, name: "Safari", bundleIdentifier: PrivateBrowser.safari.bundleIdentifier)
        let edge = ExclusionApp(pid: 20, name: "Microsoft Edge", bundleIdentifier: PrivateBrowser.edge.bundleIdentifier)
        let windows = [
            ExclusionWindow(id: 1, pid: 10, ownerName: "Safari", title: "page", layer: 0),
            ExclusionWindow(id: 2, pid: 20, ownerName: "Microsoft Edge", title: "page", layer: 0),
        ]
        var settings = ExclusionSettings(excludedAppNames: [], excludePrivateBrowsing: true, accessibilityTitlesWorking: true, titlePatterns: [])
        var planner = ExclusionPlanner()
        #expect(planner.windowsNeedingAccessibilityTitles(windows: windows, apps: [safari, edge], settings: settings) == [10, 20])
        settings.unreadableBrowsers = [.edge]
        #expect(planner.windowsNeedingAccessibilityTitles(windows: windows, apps: [safari, edge], settings: settings) == [10])
        let plan = planner.plan(windows: windows, apps: [safari, edge], settings: settings, accessibilityTitles: [:], now: Date(timeIntervalSince1970: 0))
        #expect(plan.hiddenPIDs == [10])
        #expect(plan.exceptedWindowIDs.isEmpty)
    }
}

/// From macOS 27.3 the owner can allow chosen apps, so access is no longer all or nothing.
@Suite("BrowserAccess")
struct BrowserAccessTests {
    @Test func noReadableBrowserIsNone() {
        #expect(BrowserAccess.of(installed: [.safari, .edge], listed: false, canRead: { _ in false }) == .none(listed: false))
        #expect(BrowserAccess.of(installed: [], listed: false, canRead: { _ in true }) == .none(listed: false))
        #expect(!BrowserAccess.none(listed: true).readsAny)
        #expect(!BrowserAccess.none(listed: true).coversPrivateWindows)
    }

    /// Safari added and left on Ask First, which is where macOS starts it.
    @Test func listedButNotReadableYetIsRemembered() {
        #expect(BrowserAccess.of(installed: [.safari], listed: true, canRead: { _ in false }) == .none(listed: true))
    }

    @Test func oneOfTwoIsSome() {
        let access = BrowserAccess.of(installed: [.safari, .edge], listed: true, canRead: { $0 == .safari })
        #expect(access == .some(missing: [.edge]))
        #expect(!access.coversPrivateWindows)
    }

    @Test func everyInstalledOneIsEveryWithoutTheOnesNotInstalled() {
        #expect(BrowserAccess.of(installed: [.safari, .edge], listed: true, canRead: { $0 == .safari || $0 == .edge }) == .every)
    }

    /// Firefox's private windows are told apart without this access, but its websites are not.
    @Test func firefoxCountsForWebsitesAndNotForPrivateWindows() {
        let safariOnly = BrowserAccess.of(installed: [.firefox, .safari], listed: true, canRead: { $0 == .safari })
        #expect(safariOnly == .some(missing: [.firefox]))
        #expect(safariOnly.coversPrivateWindows)
        #expect(!BrowserAccess.of(installed: [.firefox, .safari], listed: true, canRead: { $0 == .firefox }).coversPrivateWindows)
    }
}

@Suite("Accessibility list name")
struct AccessibilityListNameTests {
    private func name(_ major: Int, _ minor: Int) -> String {
        UICopy.Websites.accessibilityName(macOS: OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0))
    }

    private func help(_ major: Int, _ minor: Int, _ browsers: [PrivateBrowser] = [.safari, .edge], listed: Bool = false) -> String? {
        UICopy.Websites.allowBrowsersHelp(
            macOS: OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0),
            browsers: browsers, alreadyListed: listed)
    }

    @Test func followsAppleThroughBothRenames() {
        #expect(name(15, 6) == MacStrings.macos_ui_accessibility())
        #expect(name(26, 5) == MacStrings.macos_ui_accessibility())
        #expect(name(27, 0) == MacStrings.macos_ui_devicecontrolanddata())
        #expect(name(27, 2) == MacStrings.macos_ui_devicecontrolanddata())
        #expect(name(27, 3) == MacStrings.macos_ui_systemappprotectionoverride())
        #expect(name(28, 0) == MacStrings.macos_ui_systemappprotectionoverride())
    }

    @Test func saysWhatToClickOnlyWhereNothingPrompts() {
        #expect(help(26, 5) == nil)
        #expect(help(27, 2) == nil)
        #expect(help(27, 3, []) == nil)
        #expect(help(27, 3) == MacStrings.macos_uicopy_allowbrowsershelp(UICopy.formattedBrowserList([.safari, .edge])))
        #expect(help(27, 3, [.edge], listed: true) == MacStrings.macos_uicopy_allowmorebrowsershelp(UICopy.formattedBrowserList([.edge])))
        #expect(help(28, 0) != nil)
    }
}

/// The second level's status never reads "on" unless a real read works, and an owner who has just
/// turned it on sees "waiting" while macOS asks, not a fault.
@Suite("PrivateWindowAccessibilityState")
struct PrivateWindowAccessibilityStateTests {
    @Test func aWorkingReadIsWorking() {
        #expect(PrivateWindowAccessibilityState.after(readWorks: true, askedThisSession: false, hasWorkedSinceAsking: false) == .working)
    }

    @Test func justTurnedOnAndNotYetWorkingIsWaiting() {
        #expect(PrivateWindowAccessibilityState.after(readWorks: false, askedThisSession: true, hasWorkedSinceAsking: false) == .waiting)
    }

    @Test func stoppedAfterWorkingIsNotWorking() {
        #expect(PrivateWindowAccessibilityState.after(readWorks: false, askedThisSession: true, hasWorkedSinceAsking: true) == .notWorking)
    }

    @Test func onFromAnEarlierSessionAndFailingIsNotWorking() {
        #expect(PrivateWindowAccessibilityState.after(readWorks: false, askedThisSession: false, hasWorkedSinceAsking: false) == .notWorking)
    }
}
