// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
@testable import JournalLocalAccess
@testable import JournalMarkKit
import os
@testable import SetupChrome
import SolstoneCore
import SolstonePhotosCore
import SwiftUI
import Testing
@testable import UpdateKit
@testable import solstone

/// Dev/test-only en-XA pseudo-locale sweep.
/// Enabled only when `SOLSTONE_PSEUDO_LOCALE=1` (invoked by `scripts/pseudo_locale.py`),
/// which stages a throwaway clone of `solstoneTests.xctest` with pseudo-localized
/// `en-US.lproj` templates across all six localized targets. Normal `make ci` skips it.
@Suite("PseudoLocaleTests", .enabled(if: ProcessInfo.processInfo.environment["SOLSTONE_PSEUDO_LOCALE"] == "1"))
@MainActor
struct PseudoLocaleTests {
    private let isolatedDefaults = IsolatedUserDefaults()

    init() {
        _ = NSApplication.shared
        JournalMarkFont.register()
    }

    private struct Entry: Codable {
        let id: String
        let scope: String
        let text: String
    }

    private struct Report: Codable {
        let canaries: [String: Bool]
        let scenarios: [String]
        let renders: [String]
        let entries: [Entry]
    }

    private final class Recorder {
        var canaries: [String: Bool] = [:]
        var scenarios: Set<String> = []
        var renders: [String] = []
        var entries: [Entry] = []

        func record(_ id: String, _ text: String, scope: String = "ui") {
            entries.append(Entry(id: id, scope: scope, text: text))
        }

        func markScenario(_ id: String) {
            scenarios.insert(id)
        }

        func canary(_ target: String, _ value: String) {
            let ok = value.contains("⟦") && value.contains("⟧")
            canaries[target] = ok
            markScenario("canary.\(target)")
            record("canary.\(target)", value)
        }
    }

    private func updateController() -> UpdateController {
        UpdateController(
            feedURL: nil,
            publicKey: nil,
            log: Logger.setup,
            errorDomain: "app.solstone.observer.updates",
            defaults: isolatedDefaults.defaults
        ) { _, _ in nil }
    }

    private func snapshotState(
        paired: Bool = true,
        offline: Bool = false,
        paused: Bool = false,
        screenDenied: Bool = false
    ) -> AppState {
        let state = AppState.forSnapshot()
        state.initialPermissionCheckComplete = true
        state.capture.publishScreenRecordingPermission(screenDenied ? .notGranted : .granted)
        state.microphoneAuthorizationCause = .authorized
        state.isRecording = paired && !paused

        var deck = DeckInputs()
        deck.paired = paired
        deck.markConfirmed = paired
        deck.microphoneOn = paired
        deck.screenOn = paired
        deck.activityEnabled = paired
        deck.microphoneAccess = paired ? .granted : .notAsked
        deck.screenAccess = screenDenied ? .denied : (paired ? .granted : .notAsked)
        deck.terminalOn = paired
        deck.terminalState = paused ? .paused : (paired ? .running : .off)
        deck.browserState = !paired ? .notPaired : (paused ? .paused : .running(connected: ["Chrome", "Safari"]))
        deck.obsidianState = paused ? .paused : (paired ? .on : .off)
        deck.obsidianVaultName = "FxVault"
        deck.ownerPaused = paused
        if paused {
            deck.microphoneLive = .ownerPaused
            deck.screenLive = .ownerPaused
            deck.activityGoingIn = false
            state.pauseManager.pause(for: .minutes(14))
        }

        var pill = JournalPillInputs()
        pill.hasJournal = paired
        if offline {
            pill.connection = .offline
            pill.pending = 12
        }
        state.snapshotDeckInputs = deck
        state.snapshotJournalPillInputs = pill
        if paired {
            let now = Date()
            let iso = { (seconds: TimeInterval) in SourceTotals.iso(now.addingTimeInterval(-seconds)) }
            state.snapshotSourceTotals = SourceTotals.View(
                audioSeconds: 12 * 3600, audioRemainderMs: 0, audioLast: iso(240), audioSegments: [], audioStarted: "2026-03-03",
                screenSeconds: 9 * 3600, screenRemainderMs: 0, screenLast: iso(30), screenSegments: [], screenStarted: "2026-03-03",
                terminalSeconds: 4 * 3600, terminalLast: iso(600), terminalCarried: false, terminalStarted: "2026-03-03",
                browsersTotal: 42, browsersLast: iso(7200), browsersTabs: [:], browsersStarted: "2026-06-12",
                obsidianTotal: 19, obsidianLast: iso(3600), obsidianNotes: [], obsidianBaseline: true, obsidianStarted: "2026-03-03",
                screenshotsTotal: 7, screenshotsLast: iso(1800), screenshotsStarted: "2026-03-03",
                importsTotal: 5, importsLast: iso(900), importsIDs: [], importsStarted: "2026-03-03"
            )
            state.snapshotJournalFacts = [
                [solstone.MacStrings.macos_desktopstatuspane_connection(), statusConnectionValue(deriveJournalPill(pill), connectionLine: solstone.MacStrings.macos_connection_samemac())],
                [UICopy.SETTINGS_LAST_DELIVERY_LABEL, offline ? solstone.MacStrings.macos_app_minago_native("40") : solstone.MacStrings.macos_desktop_shared_app_justnow()],
            ]
        }
        return state
    }

    private func collectAccessibilityText(from root: Any, into recorder: Recorder, prefix: String) {
        var visited = Set<ObjectIdentifier>()
        var stack: [Any] = [root]
        var index = 0
        while let current = stack.popLast() {
            let obj = current as AnyObject
            let oid = ObjectIdentifier(obj)
            if visited.contains(oid) { continue }
            visited.insert(oid)

            if let element = current as? NSAccessibilityProtocol {
                let role = element.accessibilityRole()
                let isTextLike = role == .staticText || role == .button || role == .checkBox || role == .radioButton || role == .popUpButton || role == .link || role == .disclosureTriangle
                if let label = element.accessibilityLabel(), !label.isEmpty, label != element.accessibilityIdentifier() {
                    recorder.record("\(prefix).ax[\(index)].label", label)
                }
                if isTextLike, let title = element.accessibilityTitle(), !title.isEmpty, title != element.accessibilityIdentifier() {
                    recorder.record("\(prefix).ax[\(index)].title", title)
                }
                if role == .staticText, let value = element.accessibilityValue() as? String, !value.isEmpty {
                    recorder.record("\(prefix).ax[\(index)].value", value)
                }
                if let help = element.accessibilityHelp(), !help.isEmpty {
                    recorder.record("\(prefix).ax[\(index)].help", help)
                }
                index += 1
                if let children = element.accessibilityChildren() {
                    for child in children { stack.append(child) }
                }
            }
        }
    }

    private func renderAndWalk<V: View>(
        _ view: V,
        size: CGSize,
        name: String,
        pngDir: URL,
        recorder: Recorder,
        dark: Bool = false
    ) throws {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        let file = pngDir.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png")
        try png.write(to: file)
        recorder.renders.append(file.lastPathComponent)
        collectAccessibilityText(from: host, into: recorder, prefix: "view.\(name)")
    }

    @Test func runPseudoLocaleSweep() throws {
        let env = ProcessInfo.processInfo.environment
        let reportPath = try #require(env["SOLSTONE_PSEUDO_LOCALE_REPORT"]).nilIfEmpty.map(URL.init(fileURLWithPath:))
        let pngDirPath = try #require(env["SOLSTONE_PSEUDO_LOCALE_PNG_DIR"]).nilIfEmpty.map(URL.init(fileURLWithPath:))
        let reportURL = try #require(reportPath)
        let pngDir = try #require(pngDirPath)
        try FileManager.default.createDirectory(at: pngDir, withIntermediateDirectories: true)

        let r = Recorder()

        // 1. All 6 localized targets must prove Bundle.module loaded en-XA.
        r.canary("solstone", solstone.MacStrings.macos_desktopshellmodel_connected())
        r.canary("SolstoneCore", SolstoneLogSubsystem.displayName(for: SolstoneLogSubsystem.observer))
        r.canary("JournalLocalAccess", JournalLocalHTTPClient.linkAnswer(status: 200, body: Data("{}".utf8), port: 5015).descriptionForPseudoLocale)
        r.canary("JournalMarkKit", JournalMarkKit.UICopy.JOURNAL_MARK_CONFIRMED_LINE)
        r.canary("SetupChrome", SetupChrome.MacStrings.macos_setupscreenframe_screen())
        r.canary("UpdateKit", UpdatesCopy(provider: .solstone).tabTitle)
        for (target, ok) in r.canaries.sorted(by: { $0.key < $1.key }) {
            #expect(ok, "en-XA canary failed for \(target)")
        }

        // 2. JournalLocalAccess
        if case .failed(let msg) = JournalLocalHTTPClient.linkAnswer(status: 500, body: Data("{}".utf8), port: 5015) {
            r.record("jla.linkAnswer.500.empty", msg)
        }
        if case .failed(let msg) = JournalLocalHTTPClient.linkAnswer(status: 500, body: Data("{\"error\":\"fx-reason-token\"}".utf8), port: 5015) {
            r.record("jla.linkAnswer.500.reason", msg)
        }

        // 3. JournalMarkKit
        r.record("jmk.generic.spoken", JournalMarkGeneric.spokenValue)
        r.record("jmk.generic.pending", JournalMarkGeneric.readPendingSpokenValue)
        r.record("jmk.unavailable.a11y", JournalMarkUnavailable.accessibleName)
        r.record("jmk.notPresented.a11y", JournalMarkNotPresented.accessibleName)
        r.record("jmk.confirmed", JournalMarkKit.UICopy.JOURNAL_MARK_CONFIRMED_LINE)

        // 4. SolstoneCore
        r.record("core.about", SolstoneCoreAbout.displayCaptureBlock(
            appVersion: "2.0.103", appBuild: "186", osVersion: "15.6", arch: "arm64",
            journalVersion: nil, unknownJournal: nil
        ), scope: "about_tech")
        r.record("core.subsystem.spl", SolstoneLogSubsystem.displayName(for: SolstoneLogSubsystem.observerSPL))
        r.record("core.subsystem.watchdog", SolstoneLogSubsystem.displayName(for: SolstoneLogSubsystem.watchdog))
        r.record("core.subsystem.other", SolstoneLogSubsystem.displayName(for: "app.solstone.fx"))

        // 5. UpdateKit (both .solstone and .journal branches)
        for (tag, provider) in [("solstone", UpdatesCopyProvider.solstone), ("journal", UpdatesCopyProvider.journal)] {
            r.markScenario("branch.updates.\(tag)")
            let copy = UpdatesCopy(provider: provider)
            let scope = tag == "journal" ? "journal_app_name" : "ui"
            r.record("update.\(tag).checking", copy.checkingTitle)
            r.record("update.\(tag).error", copy.errorMessage())
            r.record("update.\(tag).errorAvail", copy.errorWithAvailableMessage(version: "2.0.99"))
            r.record("update.\(tag).unavailable", copy.unavailableSubtitle)
            r.record("update.\(tag).available", copy.updateAvailableSubtitle(version: "2.0.99"), scope: scope)
            r.record("update.\(tag).ready", copy.readyToInstallSubtitle, scope: scope)
            r.record("update.\(tag).staged", copy.stagedReadySubtitle, scope: scope)
            r.record("update.\(tag).restart", copy.restartPromptBody, scope: scope)
            r.record("update.\(tag).installAction", copy.actionInstall, scope: scope)
            r.record("update.\(tag).byteProgress", copy.byteProgress(receivedBytes: 1_000_000, totalBytes: 2_000_000))
            r.record("update.\(tag).reasonUnavail", copy.actionReasonUpdatesUnavailable)
        }

        // 6. Plural and selector branches
        r.record("plural.waiting.1", solstone.MacStrings.macos_agents_waiting(1, solstone.MacStrings.number(1)))
        r.markScenario("plural.waiting.one")
        r.record("plural.waiting.3", solstone.MacStrings.macos_agents_waiting(3, solstone.MacStrings.number(3)))
        r.markScenario("plural.waiting.other")

        r.record("plural.segmentKept.1", solstone.MacStrings.macos_app_segmentkeptonthismac_native_plural(1))
        r.markScenario("plural.segmentKept.one")
        r.record("plural.segmentKept.3", solstone.MacStrings.macos_app_segmentkeptonthismac_native_plural(3))
        r.markScenario("plural.segmentKept.other")

        if let one = UICopy.audioIssue(recovering: [UICopy.AUDIO_SOURCE_MICROPHONE], recovered: []) {
            r.record("plural.audioRecovering.1", one)
            r.markScenario("plural.audioRecovering.one")
        }
        if let two = UICopy.audioIssue(recovering: [UICopy.AUDIO_SOURCE_MICROPHONE, UICopy.AUDIO_SOURCE_SYSTEM], recovered: []) {
            r.record("plural.audioRecovering.2", two)
            r.markScenario("plural.audioRecovering.other")
        }

        r.record("plural.setupVerdict.1", UICopy.settingsSetupVerdictNeedsAttention(1))
        r.markScenario("plural.setupVerdict.one")
        r.record("plural.setupVerdict.3", UICopy.settingsSetupVerdictNeedsAttention(3))
        r.markScenario("plural.setupVerdict.other")

        r.record("plural.sharedObsidian.1", solstone.MacStrings.macos_shared_sa12(1))
        r.markScenario("plural.sharedObsidian.one")
        r.record("plural.sharedObsidian.2", solstone.MacStrings.macos_shared_sa12(2))
        r.markScenario("plural.sharedObsidian.other")

        let tpStrings = TakeoutPhotosStrings.live
        r.record("plural.takeoutMatched.1", tpStrings.text("macos.desktopimportpage.takeoutphotos.completed.matched.allbody", ["count": "1", "display": "1"]))
        r.markScenario("plural.takeoutMatched.one")
        r.record("plural.takeoutMatched.3", tpStrings.text("macos.desktopimportpage.takeoutphotos.completed.matched.allbody", ["count": "3", "display": "3"]))
        r.markScenario("plural.takeoutMatched.other")

        r.record("plural.folderCounts.1", FolderSourceCopy.previewCount(1))
        r.markScenario("plural.folderCounts.one")
        r.record("plural.folderCounts.4", FolderSourceCopy.previewCount(4))
        r.markScenario("plural.folderCounts.other")

        let chromeList = UICopy.formattedBrowserList([.chrome])
        r.record("branch.browser.chrome", chromeList)
        r.markScenario("branch.browser.chrome")
        let safariList = UICopy.formattedBrowserList([.safari])
        r.record("branch.browser.safari", safariList)
        r.markScenario("branch.browser.safari")
        r.record("branch.browser.multi", UICopy.browserKeptOutAccessibilityLabel(browsers: [.chrome, .firefox]))

        let macOS15 = OperatingSystemVersion(majorVersion: 15, minorVersion: 0, patchVersion: 0)
        let macOS27 = OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0)
        let macOS273 = OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)
        r.record("branch.websites.macos15", UICopy.Websites.accessibilityCaution(macOS: macOS15))
        r.markScenario("branch.websites.macos15")
        r.record("branch.websites.macos27", UICopy.Websites.accessibilityCaution(macOS: macOS27))
        r.markScenario("branch.websites.macos27")
        r.record("branch.websites.macos273", UICopy.Websites.accessibilityCaution(macOS: macOS273))
        r.record("branch.websites.macos273.help", UICopy.Websites.allowBrowsersHelp(macOS: macOS273, browsers: [.safari, .edge], alreadyListed: false) ?? "")
        r.record("branch.websites.macos273.helpMore", UICopy.Websites.allowBrowsersHelp(macOS: macOS273, browsers: [.edge], alreadyListed: true) ?? "")
        r.record("branch.websites.macos273.unchecked", solstone.MacStrings.macos_uicopy_privatewindowsunchecked(UICopy.formattedBrowserList([.edge])))
        r.record("branch.websites.macos273.sitesUnchecked", solstone.MacStrings.macos_uicopy_websitesunchecked(UICopy.formattedBrowserList([.edge])))
        r.record("branch.websites.macos273.hint", SettingsView.privateWindowAccessibilityHint(macOS: macOS273))
        r.record("branch.websites.macos273.explanation", SettingsView.privateWindowAccessibilityExplanation(macOS: macOS273))
        r.record("branch.websites.macos273.waiting", SettingsView.privateWindowAccessibilityWaitingText(macOS: macOS273))
        r.record("branch.websites.macos273.notWorking", SettingsView.privateWindowAccessibilityNotWorkingHelp(macOS: macOS273))
        r.record("saveError.retrying", UICopy.unsavedSourceChoice(sources: [FolderSourceCopy.label, MacStrings.macos_ui_obsidian()]))
        r.markScenario("branch.websites.macos273")

        // 7. DesktopShellModel pills, menu lines, pause countdowns, waiting
        let pillStates: [(String, JournalPillInputs)] = [
            ("connected", JournalPillInputs(hasJournal: true)),
            ("waiting", JournalPillInputs(hasJournal: true, pending: 3, activelyTransferring: false)),
            ("syncing", JournalPillInputs(hasJournal: true, pending: 3, activelyTransferring: true)),
            ("offline", JournalPillInputs(hasJournal: true, connection: .offline, pending: 2)),
            ("syncPaused", JournalPillInputs(hasJournal: true, syncPaused: true, pending: 2)),
            ("confirmMark", JournalPillInputs(hasJournal: true, markHeld: true, pending: 2)),
            ("pairAgain", JournalPillInputs(hasJournal: true, pairingRefused: true, pending: 2)),
            ("needsNewLink", JournalPillInputs(bundledService: true, hasJournal: true)),
            ("unpaired0", JournalPillInputs(hasJournal: false, pending: 0)),
            ("unpairedUnknown", JournalPillInputs(hasJournal: false, waitingUnavailable: true)),
            ("heldImports", JournalPillInputs(hasJournal: true, held: .importsNeedYou)),
            ("readyToReview", JournalPillInputs(hasJournal: true, readyToReview: 2)),
        ]
        for (label, inputs) in pillStates {
            let pill = deriveJournalPill(inputs)
            r.record("pill.\(label)", pill.text)
            r.record("menu.\(label)", menuStatusLine(pill))
        }
        r.record("pause.0", pausedTimeLeftLine(isPaused: true, remaining: 0) ?? "")
        r.record("pause.30", pausedTimeLeftLine(isPaused: true, remaining: 30) ?? "")
        r.record("pause.120", pausedTimeLeftLine(isPaused: true, remaining: 120) ?? "")
        r.record("pause.indef", pausedTimeLeftLine(isPaused: true, remaining: nil) ?? "")
        r.record("pauseHeader.125", pausedHeaderText(timeRemaining: 125))
        r.record("pauseHeader.35", pausedHeaderText(timeRemaining: 35))
        r.record("pauseHeader.indef", pausedHeaderText(timeRemaining: nil))

        // 8. Import, Takeout Photos, Obsidian, Terminal, Notices, Unknown Journal, Placement, About
        let sizedRow = ImportRow(id: "fx-import-01", name: "fx-archive.zip", kind: .refused("FxStatusText"), retryable: true, savedAtJournal: false, reasonCode: "insufficient_journal_space", byteSize: 1_048_576)
        let checksumRow = ImportRow(id: "fx-import-02", name: "fx-archive.zip", kind: .refused("FxStatusText"), retryable: true, savedAtJournal: false, reasonCode: "whole_file_checksum_mismatch", byteSize: 1_048_576)
        let missingRow = ImportRow(id: "fx-import-03", name: "fx-archive.zip", kind: .refused("FxStatusText"), retryable: true, savedAtJournal: false, reasonCode: "upload_not_found")
        r.record("import.fault.space", ImportCopy.faultDetail(for: sizedRow, serverSentence: "FxStatusText"))
        r.record("import.fault.checksum", ImportCopy.faultDetail(for: checksumRow, serverSentence: "FxStatusText"))
        r.record("import.fault.missing", ImportCopy.faultDetail(for: missingRow, serverSentence: "FxStatusText"))
        r.record("import.refusal.unsupported", ImportCopy.refusal(.unsupportedType))
        r.record("import.refusal.tooLarge", ImportCopy.refusal(.tooLarge))
        r.record("obsidian.alreadySynced", UICopy.Obsidian.alreadySynced(vault: "FxVault", device: "FxDevice", date: "2026-12-01"))
        r.record("obsidian.attn.vault", UICopy.Obsidian.attentionLine(vaultUnreadable: true, partUnreadable: false))
        r.record("obsidian.attn.part", UICopy.Obsidian.attentionLine(vaultUnreadable: false, partUnreadable: true))
        r.record("terminal.status.failed", UICopy.Terminal.statusLine(.failed) ?? "")
        r.record("terminal.status.tmux", UICopy.Terminal.statusLine(.tmuxNotFound) ?? "")
        r.record("terminal.status.old", UICopy.Terminal.statusLine(.oldAppInstalled) ?? "")
        r.record("notice.offline", NoticeCopy.offline)
        r.record("notice.denied", NoticeCopy.denied)
        r.record("notice.mirror", NoticeCopy.mirroring)
        r.record("placement.title", AppPlacementAlertCopy.repairTitle)
        r.record("placement.body", AppPlacementAlertCopy.repairBody)
        r.record("unknown.row.addr", UnknownJournalNoticeCopy(site: .address("fx-host.example")).row)
        r.record("unknown.body.relay", UnknownJournalNoticeCopy(site: .relay).body)
        r.record("migration.confirm", UICopy.Migration.replaceConfirmTitle("FxDevice"))
        r.record("migration.body", UICopy.Migration.replaceConfirmBody)
        let aboutBlock = SolstoneCoreAbout.displayCaptureBlock(
            appVersion: "2.0.99",
            appBuild: "42",
            osVersion: "15.6",
            arch: "arm64",
            journalVersion: nil,
            unknownJournal: solstone.MacStrings.macos_aboutpresentation_journalversionunknown()
        )
        r.record("about.window", aboutBlock, scope: "about_tech")
        r.record("diagnostics.backlog", solstone.MacStrings.macos_diagnostics_backlog("3", "120", "1"), scope: "diagnostic_raw")
        r.record("agents.importing.claude", solstone.MacStrings.macos_agents_importingdetail(AgentSessionsCopy.claudeCodeName))
        r.record("agents.checking.codex", solstone.MacStrings.macos_agents_checkingdetail(AgentSessionsCopy.codexName))
        r.record("screenshot.s4", ScreenshotCopy.fromFolder("FxFolder"))
        r.record("screenshot.d6", ScreenshotCopy.locationMoved("FxFolder"))
        r.record("folder.waiting", FolderSourceCopy.waiting(2))

        // 9. Browser owner surface (when compiled in)
        #if SOLSTONE_BROWSER_INTAKE_PREVIEW
        let liveSnap = BrowserHostSnapshotValue(
            intakeEnabled: true,
            capture: "ready",
            delivery: "idle",
            profiles: BrowserHostProfileGroup(chrome: [
                BrowserHostProfile(lastSeen: Date(), handshake: .compatible, byeReason: nil, leaseExpiry: nil),
            ]),
            listener: .available
        )
        r.record("browser.menu.live", menubarBrowserRowTitle(snapshot: liveSnap, now: Date()))
        let offSnap = BrowserHostSnapshotValue(intakeEnabled: false, capture: "off", delivery: "idle", listener: .available)
        r.record("browser.menu.off", menubarBrowserRowTitle(snapshot: offSnap, now: Date()))
        let diagRows = buildBrowserDiagnosticRows(snapshot: liveSnap, repair: BrowserRepairController(), now: Date())
        for (i, row) in diagRows.enumerated() {
            r.record("browser.diag.\(i)", row.humanValue)
        }
        #endif

        // 10. Live SwiftUI/AppKit renders + accessibility tree walk across primary screens & states
        let fresh = snapshotState(paired: false)
        let good = snapshotState(paired: true)
        let attn = snapshotState(paired: true, screenDenied: true)
        let offline = snapshotState(paired: true, offline: true)
        let paused = snapshotState(paired: true, paused: true)
        let syncing = snapshotState(paired: true)
        syncing.snapshotJournalPillInputs = JournalPillInputs(hasJournal: true, pending: 3, activelyTransferring: true, waitingSources: [.screen, .audio])
        let waiting = snapshotState(paired: true)
        waiting.snapshotJournalPillInputs = JournalPillInputs(hasJournal: true, pending: 3, activelyTransferring: false, waitingSources: [.screen, .audio])

        let windowSize = CGSize(width: 1120, height: 740)
        try renderAndWalk(SettingsView(appState: fresh, updateController: updateController(), selectedTab: .home, initialStorageUsedMB: 0), size: windowSize, name: "unpaired-home-wide", pngDir: pngDir, recorder: r)
        try renderAndWalk(SettingsView(appState: fresh, updateController: updateController(), selectedTab: .home, initialStorageUsedMB: 0), size: CGSize(width: 420, height: 680), name: "unpaired-home-phone", pngDir: pngDir, recorder: r)
        try renderAndWalk(SettingsView(appState: fresh, updateController: updateController(), selectedTab: .home, initialHomePane: .status, initialStorageUsedMB: 0), size: windowSize, name: "unpaired-status-zero", pngDir: pngDir, recorder: r)
        try renderAndWalk(SettingsView(appState: fresh, updateController: updateController(), selectedTab: .service, initialStorageUsedMB: 0, initialLocalDiscoveryCompleted: true), size: windowSize, name: "unpaired-service", pngDir: pngDir, recorder: r)
        try renderAndWalk(SettingsView(appState: good, updateController: updateController(), selectedTab: .home, initialStorageUsedMB: 42), size: windowSize, name: "deck-good", pngDir: pngDir, recorder: r)
        try renderAndWalk(SettingsView(appState: attn, updateController: updateController(), selectedTab: .home, initialHomePane: .source(.screen), initialStorageUsedMB: 42), size: windowSize, name: "pane-screen-attn", pngDir: pngDir, recorder: r)
        try renderAndWalk(SettingsView(appState: offline, updateController: updateController(), selectedTab: .home, initialHomePane: .status, initialStorageUsedMB: 42), size: windowSize, name: "pane-status-offline", pngDir: pngDir, recorder: r)
        try renderAndWalk(SettingsView(appState: paused, updateController: updateController(), selectedTab: .home, initialStorageUsedMB: 42), size: windowSize, name: "deck-paused", pngDir: pngDir, recorder: r)
        try renderAndWalk(SettingsView(appState: syncing, updateController: updateController(), selectedTab: .home, initialHomePane: .status, initialStorageUsedMB: 42), size: windowSize, name: "pane-status-syncing", pngDir: pngDir, recorder: r)
        try renderAndWalk(SettingsView(appState: waiting, updateController: updateController(), selectedTab: .home, initialHomePane: .status, initialStorageUsedMB: 42), size: windowSize, name: "pane-status-waiting", pngDir: pngDir, recorder: r)
        try renderAndWalk(SettingsView(appState: good, updateController: updateController(), selectedTab: .home, initialHomePane: .source(.audio), initialStorageUsedMB: 42), size: windowSize, name: "pane-audio", pngDir: pngDir, recorder: r)
        try renderAndWalk(SettingsView(appState: good, updateController: updateController(), selectedTab: .home, initialHomePane: .source(.terminal), initialStorageUsedMB: 42), size: windowSize, name: "pane-terminal", pngDir: pngDir, recorder: r)
        try renderAndWalk(SettingsView(appState: good, updateController: updateController(), selectedTab: .home, initialHomePane: .source(.browsers), initialStorageUsedMB: 42), size: windowSize, name: "pane-browsers", pngDir: pngDir, recorder: r)
        try renderAndWalk(SettingsView(appState: good, updateController: updateController(), selectedTab: .home, initialHomePane: .source(.obsidian), initialStorageUsedMB: 42), size: windowSize, name: "pane-obsidian", pngDir: pngDir, recorder: r)
        try renderAndWalk(SettingsView(appState: good, updateController: updateController(), selectedTab: .home, initialHomePane: .addMore, initialStorageUsedMB: 42), size: CGSize(width: 1120, height: 1000), name: "pane-add-more", pngDir: pngDir, recorder: r)
        try renderAndWalk(SettingsView(appState: good, updateController: updateController(), selectedTab: .observer, initialStorageUsedMB: 42), size: windowSize, name: "shelf-observer", pngDir: pngDir, recorder: r)
        try renderAndWalk(SettingsView(appState: good, updateController: updateController(), selectedTab: .updates, initialStorageUsedMB: 42), size: windowSize, name: "shelf-updates", pngDir: pngDir, recorder: r)
        try renderAndWalk(SettingsView(appState: good, updateController: updateController(), selectedTab: .help, initialStorageUsedMB: 42), size: windowSize, name: "shelf-help", pngDir: pngDir, recorder: r)
        try renderAndWalk(SettingsView(appState: good, updateController: updateController(), selectedTab: .home, initialStorageUsedMB: 42), size: CGSize(width: 900, height: 740), name: "width-narrow-900", pngDir: pngDir, recorder: r)
        try renderAndWalk(AboutView(aboutBlock: { aboutBlock }, clipboardWrite: { _ in false }), size: CGSize(width: 360, height: 480), name: "about", pngDir: pngDir, recorder: r)
        try renderAndWalk(JournalMarkSheetContent(phase: .valid(.uiTestSample), waiting: JournalPillInputs(markHeld: true, pending: 3).confirmationWaiting, onMismatch: {}, onConfirm: {}, onCancelPairing: {}, onContinueAnyway: {}, allowContinueAnyway: false).background(Color(nsColor: .windowBackgroundColor)), size: CGSize(width: 400, height: 540), name: "mark-sheet-local", pngDir: pngDir, recorder: r)
        try renderAndWalk(JournalMarkSheetContent(phase: .unverified, onMismatch: {}, onConfirm: {}, onCancelPairing: {}, onContinueAnyway: {}).background(Color(nsColor: .windowBackgroundColor)), size: CGSize(width: 400, height: 480), name: "mark-sheet-unavailable", pngDir: pngDir, recorder: r)

        // Also cover the new owner-facing keys added for status, lock, logs, and terminal takeover.
        r.record("ok.button", UICopy.JOURNAL_PANEL_OK)
        r.record("status.header", solstone.MacStrings.macos_desktopstatuspane_status())
        r.record("status.cantcheck", deriveJournalPill(JournalPillInputs(hasJournal: true, waitingUnavailable: true)).text)
        r.record("status.blocked", deriveJournalPill(JournalPillInputs(hasJournal: true, connection: .blocked)).text)
        r.record("lock.notouchid", solstone.MacStrings.macos_dashboardlock_note_notouchid())
        r.record("lock.togglefailed", solstone.MacStrings.macos_dashboardlock_togglefailed())
        r.record("logs.exportfailed", solstone.MacStrings.macos_logs_exportfailed())
        r.record("terminal.unreadable", UICopy.Terminal.unreadableRecord("/Users/FxOwner/private/record.json"))
        r.record("terminal.reason", UICopy.Terminal.continuityReason("paired_device_not_found"))
        r.record("terminal.retry", UICopy.Terminal.retryAnswer(solstone.MacStrings.macos_terminalcontinuityplan_status("503")))
        #expect(UICopy.Terminal.retryAnswer(solstone.MacStrings.macos_terminalcontinuityplan_status("503")) == solstone.MacStrings.macos_terminal_reason_httpstatus())
        #expect(UICopy.Terminal.retryAnswer(UICopy.Terminal.waitingForPairing) == UICopy.Terminal.waitingForPairing)
        #expect(UICopy.Terminal.retryAnswer(UICopy.Terminal.waitingForMark) == UICopy.Terminal.waitingForMark)
        #expect(UICopy.Terminal.retryAnswer(UICopy.Terminal.plistNotOurs) == UICopy.Terminal.plistNotOurs)
        #expect(UICopy.Terminal.retryAnswer(solstone.MacStrings.macos_terminaltakeover_journalunreachable()) == solstone.MacStrings.macos_terminaltakeover_journalunreachable())
        r.record("repoint.failed", solstone.MacStrings.macos_folders_repointfailed())
        r.record("discovery.never", solstone.MacStrings.macos_desktopimportpage_discovery_neverchecked())
        r.record("pairing.mismatch", solstone.MacStrings.macos_app_pairingmismatch())
        r.record("unpin.failed", solstone.MacStrings.macos_deck_unpinfailed())
        r.record("auth.callback.received", JournalAuthValidation.successBody)
        r.record("auth.callback.rejected", JournalAuthValidation.unusableCallbackBody)
        r.record("unwritten.failed", solstone.MacStrings.macos_desktopstatuspane_unwrittenremovefailed())
        r.record("unknown.relink", solstone.MacStrings.macos_unknownjournalnotice_relink())

        let report = Report(
            canaries: r.canaries,
            scenarios: r.scenarios.sorted(),
            renders: r.renders,
            entries: r.entries
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: reportURL)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

private extension JournalLocalHTTPClient.LinkAnswer {
    var descriptionForPseudoLocale: String {
        switch self {
        case .link(let url): return url.absoluteString
        case .noLinks: return "no_links"
        case .failed(let msg): return msg
        }
    }
}
