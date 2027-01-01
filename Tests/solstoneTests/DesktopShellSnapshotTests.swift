// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import JournalMarkKit
import os
import SwiftUI
import Testing
@testable import UpdateKit
@testable import solstone

/// Renders the desktop shell in every state, light and dark, for review by eye. The images are
/// review artifacts: these tests check that each one rendered, not how it looks.
@Suite("Desktop shell snapshots")
@MainActor
struct DesktopShellSnapshotTests {
    private let isolatedDefaults = IsolatedUserDefaults()
    private static nonisolated(unsafe) var outputDirectory: URL?

    init() {
        _ = NSApplication.shared
        // The app registers the names' face at launch; the renders need it before their first frame.
        JournalMarkFont.register()
    }

    enum Scene: String, CaseIterable {
        case good, attn, offline, paused, fresh, many
    }

    private func outputDir() throws -> URL {
        if let dir = Self.outputDirectory { return dir }
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HHmmss"
        let dir = root.appendingPathComponent("snapshots/shell-\(formatter.string(from: Date()))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Self.outputDirectory = dir
        return dir
    }

    private func render<V: View>(
        _ view: V,
        size: CGSize,
        to name: String,
        dark: Bool,
        minBytes: Int = 10_000
    ) throws {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: try outputDir().appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
        #expect(png.count > minBytes, "\(name) rendered almost nothing (\(png.count) bytes)")
    }

    private func updateController() -> UpdateController {
        UpdateController(
            feedURL: nil, publicKey: nil, log: Logger.setup,
            errorDomain: "app.solstone.observer.updates", defaults: isolatedDefaults.defaults
        ) { _, _ in nil }
    }

    static func inputs(_ scene: Scene) -> (DeckInputs, JournalPillInputs) {
        var deck = DeckInputs()
        deck.terminalOn = true
        deck.terminalState = .running
        deck.browserState = .running(connected: ["Chrome", "Safari"])
        deck.obsidianState = .on
        deck.obsidianVaultName = "field notes"
        var pill = JournalPillInputs()
        switch scene {
        case .good:
            break
        case .attn:
            deck.screenAccess = .denied
        case .offline:
            pill.connection = .offline
            pill.pending = 12
        case .paused:
            deck.ownerPaused = true
            deck.microphoneLive = .ownerPaused
            deck.screenLive = .ownerPaused
            deck.activityGoingIn = false
            deck.terminalState = .paused
            deck.browserState = .paused
            deck.obsidianState = .paused
        case .fresh:
            deck.paired = false
            deck.markConfirmed = false
            deck.microphoneOn = false
            deck.systemAudioOn = false
            deck.screenOn = false
            deck.activityEnabled = false
            deck.microphoneAccess = .notAsked
            deck.systemAudioAccess = .notAsked
            deck.screenAccess = .notAsked
            deck.terminalOn = false
            deck.browserState = .notPaired
            deck.obsidianState = .off
            pill.hasJournal = false
        case .many:
            deck.browserState = .running(connected: ["Chrome", "Edge", "Firefox", "Safari"])
            deck.obsidianVaultName = "the long field notes vault, 2019 onward"
            pill.pending = 3
        }
        return (deck, pill)
    }

    /// Sample totals, the mock's own values, with times relative to now.
    static func sampleTotals() -> SourceTotals.View {
        let now = Date()
        let iso = { (seconds: TimeInterval) in SourceTotals.iso(now.addingTimeInterval(-seconds)) }
        return SourceTotals.View(
            audioSeconds: 265 * 3600, audioRemainderMs: 0, audioLast: iso(4 * 60), audioSegments: [], audioStarted: "2026-03-03",
            screenSeconds: 212 * 3600, screenRemainderMs: 0, screenLast: iso(10), screenSegments: [], screenStarted: "2026-03-03",
            terminalSeconds: 38 * 3600, terminalLast: iso(12 * 60), terminalCarried: false, terminalStarted: "2026-03-03",
            browsersTotal: 1351, browsersLast: iso(26 * 3600), browsersTabs: [:], browsersStarted: "2026-06-12",
            obsidianTotal: 412, obsidianLast: iso(2 * 3600), obsidianNotes: [], obsidianBaseline: true, obsidianStarted: "2026-03-03"
        )
    }

    private func state(_ scene: Scene) -> AppState {
        let state = AppState.forSnapshot(
            systemAudioPermissionProvider: .constant(cause: scene == .fresh ? .notDetermined : .authorized)
        )
        state.initialPermissionCheckComplete = true
        state.capture.publishScreenRecordingPermission(scene == .attn ? .notGranted : .granted)
        state.microphoneAuthorizationCause = .authorized
        state.isRecording = scene != .fresh
        let (deck, pill) = Self.inputs(scene)
        state.snapshotDeckInputs = deck
        state.snapshotJournalPillInputs = pill
        state.snapshotSourceTotals = scene == .fresh ? nil : Self.sampleTotals()
        if scene != .fresh {
            // The connection fact goes through the pane's own rule, so offline reads its shared words.
            let connected = "connected to your journal on this mac"
            state.snapshotJournalFacts = [
                ["connection", statusConnectionValue(deriveJournalPill(pill), connectionLine: connected)],
                [UICopy.SETTINGS_LAST_DELIVERY_LABEL, scene == .offline ? "40 minutes ago" : "just now"],
            ]
        }
        if scene == .paused { state.pauseManager.pause(for: .minutes(14)) }
        return state
    }

    private let windowSize = CGSize(width: 1040, height: 700)

    @Test(arguments: [false, true])
    func sharedObsidianPage(configured: Bool) throws {
        let app = state(.good)
        app.snapshotDeckInputs?.obsidianState = configured ? .on : .off
        app.snapshotObsidianPeers = [
            .init(id: "desk", name: "work laptop", type: "laptop", rows: [
                .init(detail: "field notes", state: "paused", time: .now.addingTimeInterval(-240)),
                .init(detail: "archive", state: "on", time: nil),
            ])
        ]
        for dark in [false, true] {
            let view = SettingsView(appState: app, updateController: updateController(), selectedTab: .home,
                                    initialHomePane: .source(.obsidian), initialStorageUsedMB: 42)
            try render(view, size: CGSize(width: 1160, height: 800),
                       to: configured ? "obsidian-also-on" : "obsidian-other", dark: dark)
        }
    }

    @Test(arguments: [CGFloat(390), CGFloat(900), CGFloat(1160)])
    func localHome(_ width: CGFloat) throws {
        for dark in [false, true] {
            let app = state(.fresh)
            app.snapshotJournalPillInputs = JournalPillInputs(
                hasJournal: false, pending: 3, waitingSources: [.audio, .import]
            )
            let view = SettingsView(appState: app, updateController: updateController(), selectedTab: .home,
                                    initialHomePane: .status, initialStorageUsedMB: 42)
            try render(view, size: CGSize(width: width, height: 660), to: "local-home-\(Int(width))", dark: dark)
        }
    }

    @Test(arguments: [CGFloat(420), CGFloat(900), CGFloat(1160)])
    func homeWhileMemoriesWait(_ width: CGFloat) throws {
        for dark in [false, true] {
            let app = state(.fresh)
            app.snapshotDeckInputs?.microphoneOn = true
            app.snapshotDeckInputs?.screenOn = true
            app.snapshotDeckInputs?.microphoneAccess = .granted
            app.snapshotDeckInputs?.systemAudioAccess = .granted
            app.snapshotDeckInputs?.screenAccess = .granted
            app.snapshotJournalPillInputs = JournalPillInputs(
                hasJournal: false, pending: 12, waitingSources: [.screen, .audio, .import],
                waitingCounts: [.audio: 7, .screen: 3, .import: 2]
            )
            try render(
                SettingsView(appState: app, updateController: updateController(), selectedTab: .home, initialStorageUsedMB: 42),
                size: CGSize(width: width, height: 700), to: "home-journal-waiting-\(Int(width))", dark: dark
            )
        }
    }

    @Test func homeWhileTheFirstMemoriesGoIn() throws {
        for (name, stage) in [("connecting", HomeJournalStage.connecting), ("connected", .connected(left: 12)), ("filling", .filling(left: 8)), ("ready", .connected(left: 0))] {
            for dark in [false, true] {
                let pane = HomeJournalPane(
                    stage: stage, mark: .uiTestSample, isCompared: true, waiting: [:], most: 12, onCreate: {}, onConnect: {}, onOpen: {}
                )
                try render(pane.padding(20).frame(width: 400, height: 420, alignment: .topLeading).background(DeckPaneGround()),
                           size: CGSize(width: 400, height: 420), to: "home-journal-\(name)", dark: dark)
            }
        }
    }

    @Test func unpairedNormalizationSurfaces() throws {
        for dark in [false, true] {
            // Wide Home at 0 waiting defaults to two-door your journal; compact 420x640 uses clean footer
            let freshApp = state(.fresh)
            try render(
                SettingsView(appState: freshApp, updateController: updateController(), selectedTab: .home, initialStorageUsedMB: 0),
                size: CGSize(width: 1160, height: 700),
                to: "unpaired-home-wide-zero",
                dark: dark
            )
            try render(
                SettingsView(appState: freshApp, updateController: updateController(), selectedTab: .home, initialStorageUsedMB: 0),
                size: CGSize(width: 420, height: 640),
                to: "unpaired-home-phone-zero",
                dark: dark
            )
            // Explicit Status at 0 waiting hides empty source table and hides 0 MB / your journal section
            try render(
                SettingsView(appState: freshApp, updateController: updateController(), selectedTab: .home, initialHomePane: .status, initialStorageUsedMB: 0),
                size: CGSize(width: 1160, height: 700),
                to: "unpaired-status-zero",
                dark: dark
            )
            // Unpaired your journal settings (.none discovery) shows warm two-door setup, no re-link card or dashboard lock
            try render(
                SettingsView(
                    appState: freshApp,
                    updateController: updateController(),
                    selectedTab: .service,
                    initialStorageUsedMB: 0,
                    initialLocalDiscoveryCompleted: true
                ),
                size: CGSize(width: 1040, height: 760),
                to: "unpaired-service-none",
                dark: dark
            )
            // PairingDashboard dark-mode adaptation
            try render(
                PairingDashboard(animate: false).padding(20),
                size: CGSize(width: 400, height: 200),
                to: "pairing-dashboard",
                dark: dark
            )
        }
    }

    @Test(arguments: Scene.allCases)
    func deck(_ scene: Scene) throws {
        for dark in [false, true] {
            let view = SettingsView(appState: state(scene), updateController: updateController(), selectedTab: .home, initialStorageUsedMB: 42)
            try render(view, size: windowSize, to: "deck-\(scene.rawValue)", dark: dark)
        }
    }

    @Test(arguments: [
        (Scene.attn, HomePane.source(.screen), "pane-screen"),
        (Scene.good, HomePane.source(.audio), "pane-audio"),
        (Scene.good, HomePane.source(.terminal), "pane-terminal"),
        (Scene.many, HomePane.source(.browsers), "pane-browsers"),
        (Scene.good, HomePane.source(.obsidian), "pane-obsidian"),
        (Scene.offline, HomePane.status, "pane-status-offline"),
        (Scene.good, HomePane.status, "pane-status-good"),
        (Scene.fresh, HomePane.status, "pane-status-fresh"),
        (Scene.good, HomePane.addMore, "pane-add-more"),
        (Scene.fresh, HomePane.source(.screenshots), "pane-local-screenshots"),
        (Scene.fresh, HomePane.source(.folders), "pane-local-folders"),
        (Scene.fresh, HomePane.addMore, "pane-local-add-more"),
    ])
    func pane(_ scene: Scene, _ pane: HomePane, _ name: String) throws {
        for dark in [false, true] {
            let view = SettingsView(appState: state(scene), updateController: updateController(), selectedTab: .home, initialHomePane: pane, initialStorageUsedMB: 42)
            try render(view, size: CGSize(width: 1160, height: 900), to: name, dark: dark)
        }
    }

    @Test(arguments: [
        ("full", CGFloat(1240), false, HomePane?.none),
        ("narrow", CGFloat(900), false, HomePane?.none),
        ("phone-deck", CGFloat(420), false, HomePane?.none),
        ("phone-page", CGFloat(420), true, HomePane?.some(.source(.screen))),
        ("phone-status", CGFloat(420), true, HomePane?.none),
    ])
    func width(_ name: String, _ width: CGFloat, _ pushed: Bool, _ pane: HomePane?) throws {
        for dark in [false, true] {
            let view = SettingsView(
                appState: state(.good), updateController: updateController(), selectedTab: .home,
                initialHomePane: pane, initialPhonePushed: pushed, initialStorageUsedMB: 42
            )
            try render(view, size: CGSize(width: width, height: 760), to: "width-\(name)", dark: dark)
        }
    }

    /// A staged update below full width: the deck with the shelf tucked away (its button carries the
    /// dot), and the updates page the menu's `update ready` line and `check for updates…` open on.
    @Test(arguments: [
        ("880-deck", CGFloat(880), SettingsView.Tab.home),
        ("880-updates", CGFloat(880), SettingsView.Tab.updates),
        ("phone-deck", CGFloat(420), SettingsView.Tab.home),
        ("phone-updates", CGFloat(420), SettingsView.Tab.updates),
    ])
    func stagedUpdate(_ name: String, _ width: CGFloat, _ tab: SettingsView.Tab) throws {
        for dark in [false, true] {
            let updates = updateController()
            updates.applyDebugFixture(
                activity: .idle,
                availableUpdate: AvailableUpdate(version: "2.0.70", releaseNotes: nil),
                lastCheck: ReconciledUpdateStatus.LastCheck(checkedAt: Date(), outcome: .staged)
            )
            #expect(updates.durableUpdateStatus == .staged(version: "2.0.70", releaseNotes: nil))
            // The shelf button sits on the window buttons' line, above the content; the room on top
            // brings it, and its dot, into the render.
            let view = SettingsView(appState: state(.good), updateController: updates, selectedTab: tab, initialStorageUsedMB: 42)
                .padding(.top, 30)
            try render(view, size: CGSize(width: width, height: 790), to: "update-staged-\(name)", dark: dark)
        }
    }

    @Test(arguments: [SettingsView.Tab.service, .observer, .updates, .help])
    func shelfRow(_ tab: SettingsView.Tab) throws {
        for dark in [false, true] {
            let view = SettingsView(appState: state(.good), updateController: updateController(), selectedTab: tab, initialStorageUsedMB: 42)
            try render(view, size: windowSize, to: "shelf-\(tab.rawValue)", dark: dark)
        }
    }

    /// The screenshots page in each condition the shell can show. Light is enough to compare with the mock.
    @Test(arguments: ["not-set-up", "access-off", "moved", "chooser", "bringing-in", "waiting", "paused", "off", "refused"])
    func screenshotPage(_ name: String) throws {
        let facts = Self.screenshotFacts(name)
        let app = state(.good)
        var deck = Self.inputs(.good).0
        deck.screenshot = presentScreenshots(facts)
        app.snapshotDeckInputs = deck
        if name == "bringing-in" || name == "paused" || name == "refused" {
            var totals = Self.sampleTotals()
            totals.screenshotsTotal = 40
            totals.screenshotsLast = SourceTotals.iso(Date().addingTimeInterval(-120))
            totals.screenshotsStarted = "2026-03-03"
            app.snapshotSourceTotals = totals
        }
        let wide = CGSize(width: 1160, height: 1100)
        let view = SettingsView(
            appState: app, updateController: updateController(), selectedTab: .home,
            initialHomePane: .source(.screenshots), initialStorageUsedMB: 42
        )
        try render(view, size: wide, to: "screenshots-\(name)", dark: false)
        if name == "chooser" || name == "bringing-in" {
            let phone = SettingsView(
                appState: app, updateController: updateController(), selectedTab: .home,
                initialHomePane: .source(.screenshots), initialPhonePushed: true, initialStorageUsedMB: 42
            )
            try render(phone, size: CGSize(width: 420, height: 900), to: "screenshots-\(name)-phone", dark: false)
        }
    }

    private static func screenshotFacts(_ name: String) -> ScreenshotFacts {
        var facts = ScreenshotFacts()
        facts.folderName = "Documents"
        facts.folderLine = "Documents"
        facts.folderIsDesktop = false
        switch name {
        case "not-set-up":
            facts.folderName = "Desktop"
            facts.folderIsDesktop = true
        case "access-off":
            facts.consented = true
            facts.enabled = true
            facts.access = .denied
        case "moved":
            facts.consented = true
            facts.enabled = true
            facts.access = .moved
            facts.movedName = "Desktop"
        case "chooser":
            facts.consented = true
            facts.enabled = true
            facts.count = .ready(128)
            facts.folderPath = "/Users/owner/Documents"
            facts.showReturnNote = true
        case "bringing-in":
            facts.consented = true
            facts.enabled = true
            facts.confirmed = true
            facts.backlogOpen = true
            facts.done = 12
            facts.total = 128
            facts.lastChecked = Date().addingTimeInterval(-20)
        case "waiting":
            facts.consented = true
            facts.enabled = true
            facts.confirmed = true
            facts.waitingForJournal = true
            facts.lastChecked = Date().addingTimeInterval(-40)
        case "paused":
            facts.consented = true
            facts.enabled = true
            facts.confirmed = true
            facts.ownerPaused = true
            facts.backlogOpen = true
            facts.done = 12
            facts.total = 128
        case "off":
            facts.consented = true
            facts.enabled = false
        case "refused":
            facts.consented = true
            facts.enabled = true
            facts.confirmed = true
            facts.refused = 1
            facts.unreadable = 2
            facts.lastChecked = Date().addingTimeInterval(-90)
            facts.waiting = 3
        default:
            break
        }
        return facts
    }

    // MARK: Active-only home, quiet fold, local Obsidian discovery & universal + add more

    private static func fixtureCatalog() throws -> JournalDiscoveryCatalog {
        try sampleDiscoveryCatalog()
    }

    // MARK: pinned tiles

    /// A made-up icon, drawn here: an orange square with a pale ring.
    private static func sampleTileIcon() -> Data {
        let side = 96
        let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(srgbRed: 0.91, green: 0.57, blue: 0.23, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        context.setStrokeColor(CGColor(srgbRed: 1, green: 0.95, blue: 0.85, alpha: 1))
        context.setLineWidth(8)
        context.strokeEllipse(in: CGRect(x: 22, y: 22, width: 52, height: 52))
        let rep = NSBitmapImageRep(cgImage: context.makeImage()!)
        return rep.representation(using: .png, properties: [:])!
    }

    /// Three invented pins, one of each origin: an icon, a letter on its own colours, a neutral letter.
    static let samplePins: [TilePinItem] = [
        TilePinItem(tile_id: "tl_0123456789abcdef01234567", manifest_cid: "bafyreiaaaa", name: "who i talked with this month",
                    icons: [TileIconRef(cid: "bafkreiicon", content_type: "image/png", sizes: "96x96", purpose: nil)],
                    origin: .agent(label: "Claude"), pinned_at_ms: 1),
        TilePinItem(tile_id: "tl_89abcdef0123456789abcdef", manifest_cid: "bafyreibbbb", name: "sleep and walking rhythm",
                    theme_color: "#F2C14E", background_color: "#1F3A5F", origin: .ownerFile, pinned_at_ms: 2),
        TilePinItem(tile_id: "tl_fedcba9876543210fedcba98", manifest_cid: "bafyreicccc", name: "minesweeper",
                    origin: .record(handle: "alice.example.com"), pinned_at_ms: 3),
    ]

    private func tilesState(offline: Bool = false, order: [HomeCardKey]? = nil) -> AppState {
        let app = state(offline ? .offline : .good)
        app.snapshotTilePins = Self.samplePins
        app.snapshotTileIcons = [Self.samplePins[0].tile_id: Self.sampleTileIcon()]
        app.snapshotTilesOffline = offline
        app.bindDiscoveryDefaultsForTesting(isolatedDefaults.defaults)
        if let order { app.saveHomeCardOrder(order) }
        return app
    }

    @Test(arguments: [
        ("full", CGFloat(1240), false),
        ("full-1160", CGFloat(1160), false),
        ("narrow", CGFloat(900), false),
        ("phone", CGFloat(420), false),
        ("offline-full", CGFloat(1240), true),
        ("offline-narrow", CGFloat(900), true),
    ])
    func homePinnedTiles(_ name: String, _ width: CGFloat, _ offline: Bool) throws {
        let app = tilesState(offline: offline)
        for dark in [false, true] {
            let view = SettingsView(appState: app, updateController: updateController(), selectedTab: .home, initialStorageUsedMB: 42)
            try render(view, size: CGSize(width: width, height: 760), to: "tiles-\(name)", dark: dark)
        }
    }

    /// The owner moved a tile to the front and a source after it: this Mac's order, not the default.
    @Test func homePinnedTilesArranged() throws {
        let pins = Self.samplePins.map { HomeCardKey.tile($0.tile_id) }
        let app = tilesState(order: [pins[1], .source(.screen), pins[0]])
        for dark in [false, true] {
            let view = SettingsView(appState: app, updateController: updateController(), selectedTab: .home, initialStorageUsedMB: 42)
            try render(view, size: CGSize(width: 1240, height: 760), to: "tiles-arranged", dark: dark)
        }
    }

    /// A journal without tiles: the same home as before this change.
    @Test func homeWithTilesDark() throws {
        let app = state(.good)
        app.bindDiscoveryDefaultsForTesting(isolatedDefaults.defaults)
        app.saveHomeCardOrder([.tile(Self.samplePins[0].tile_id), .source(.screen)])
        #expect(!app.homeTilesLit)
        #expect(app.homeTileCards.isEmpty)
        for dark in [false, true] {
            let view = SettingsView(appState: app, updateController: updateController(), selectedTab: .home, initialStorageUsedMB: 42)
            try render(view, size: CGSize(width: 1240, height: 760), to: "tiles-dark-journal", dark: dark)
        }
    }

    @Test func homeQuietFoldAndFaultPromotion() throws {
        // 5+ active sources on BOTH default builds and browser-preview builds (screenshots as 5th non-browser source)
        let app = state(.good)
        var deck = Self.inputs(.good).0
        deck.screenshot = .running(folderLine: "Desktop")
        app.snapshotDeckInputs = deck

        for dark in [false, true] {
            let collapsed = SettingsView(
                appState: app, updateController: updateController(), selectedTab: .home,
                initialQuietFoldExpanded: false, initialStorageUsedMB: 42
            )
            try render(collapsed, size: windowSize, to: "home-quiet-collapsed", dark: dark)

            let expanded = SettingsView(
                appState: app, updateController: updateController(), selectedTab: .home,
                initialQuietFoldExpanded: true, initialStorageUsedMB: 42
            )
            try render(expanded, size: windowSize, to: "home-quiet-expanded", dark: dark)
        }

        // Fault on Obsidian auto-promotes out of running quietly onto visible grid
        let faultApp = state(.good)
        var faultDeck = deck
        faultDeck.obsidianState = .needsAttention
        faultApp.snapshotDeckInputs = faultDeck
        for dark in [false, true] {
            let view = SettingsView(
                appState: faultApp, updateController: updateController(), selectedTab: .home,
                initialQuietFoldExpanded: false, initialStorageUsedMB: 42
            )
            try render(view, size: windowSize, to: "home-quiet-fault-promoted", dark: dark)
        }
    }

    @Test func homeLocalObsidianDiscoveryCard() throws {
        let app = state(.good)
        var deck = Self.inputs(.good).0
        deck.obsidianState = .off
        deck.terminalOn = false
        deck.browsersOn = false
        app.snapshotDeckInputs = deck
        app.snapshotObsidianFoundVaults = [
            ObsidianFoundVault(name: "field notes", url: URL(fileURLWithPath: "/Users/owner/Documents/field-notes")),
        ]
        for dark in [false, true] {
            let view = SettingsView(
                appState: app, updateController: updateController(), selectedTab: .home,
                initialStorageUsedMB: 42
            )
            try render(view, size: windowSize, to: "home-obsidian-discovery", dark: dark)
        }
    }

    @Test func universalAddMoreWidthsSearchAndOfflineFallback() throws {
        let catalog = try Self.fixtureCatalog()
        let app = state(.good)
        var deck = Self.inputs(.good).0
        deck.terminalOn = false
        deck.obsidianState = .off
        app.snapshotDeckInputs = deck
        app.snapshotObsidianPeers = [
            .init(id: "desk", name: "work laptop", type: "laptop", rows: [
                .init(detail: "field notes", state: "on", time: .now.addingTimeInterval(-180)),
            ]),
        ]
        app.snapshotDiscoveryCatalogState = .loaded(catalog)
        app.snapshotSelfClientID = "sha256:self-mac"

        // Full (1160), Narrow (900), and Phone (420) populated 4-section + add more
        let widths: [(String, CGSize, Bool)] = [
            ("add-more-full", CGSize(width: 1160, height: 1560), false),
            ("add-more-narrow", CGSize(width: 900, height: 1080), false),
            ("add-more-phone", CGSize(width: 420, height: 1080), true),
        ]
        for (name, size, pushed) in widths {
            for dark in [false, true] {
                let view = SettingsView(
                    appState: app, updateController: updateController(), selectedTab: .home,
                    initialHomePane: .addMore, initialPhonePushed: pushed, initialStorageUsedMB: 42
                )
                try render(view, size: size, to: name, dark: dark)
            }
        }

        // Search matching family[] ("wordpress" -> old blogs)
        for dark in [false, true] {
            let view = SettingsView(
                appState: app, updateController: updateController(), selectedTab: .home,
                initialHomePane: .addMore, initialAddMoreSearchQuery: "wordpress", initialStorageUsedMB: 42
            )
            try render(view, size: CGSize(width: 1160, height: 820), to: "add-more-search-wordpress", dark: dark)
        }

        // Offline / 404 fallback (paired journal without catalog route)
        let fallbackApp = state(.good)
        fallbackApp.snapshotDeckInputs = deck
        fallbackApp.snapshotDiscoveryCatalogState = .unsupported
        for dark in [false, true] {
            let view = SettingsView(
                appState: fallbackApp, updateController: updateController(), selectedTab: .home,
                initialHomePane: .addMore, initialStorageUsedMB: 42
            )
            try render(view, size: CGSize(width: 1160, height: 900), to: "add-more-offline-fallback", dark: dark)
        }
    }

    @Test func syncStatusUnificationStates() throws {
        // Active syncing (pulsing orange pill + status lead without "waiting to sync" + "what is waiting")
        let syncingApp = state(.good)
        var syncingPill = Self.inputs(.good).1
        syncingPill.pending = 3
        syncingPill.activelyTransferring = true
        syncingPill.waitingSources = [.screen, .audio, .obsidian]
        syncingApp.snapshotJournalPillInputs = syncingPill

        // Calm waiting (neutral non-pulsing pill + status lead with "waiting to sync" + calm "connected" + "what is waiting")
        let waitingApp = state(.good)
        var waitingPill = Self.inputs(.good).1
        waitingPill.pending = 3
        waitingPill.activelyTransferring = false
        waitingPill.waitingSources = [.screen, .audio, .obsidian]
        waitingApp.snapshotJournalPillInputs = waitingPill

        // Unwritten segments kept quiet on owner surfaces, inspectable/removable inside expanded technical details
        let unwrittenApp = state(.good)
        unwrittenApp.uploadCoordinator.handleProgressEvent(.syncComplete(
            context: nil,
            remaining: 0,
            unwritten: [UnwrittenSegment(day: "20261213", segment: "143000_300")]
        ))

        for dark in [false, true] {
            let deckSyncing = SettingsView(
                appState: syncingApp, updateController: updateController(), selectedTab: .home, initialStorageUsedMB: 42
            )
            try render(deckSyncing, size: windowSize, to: "deck-syncing", dark: dark)

            let deckWaiting = SettingsView(
                appState: waitingApp, updateController: updateController(), selectedTab: .home, initialStorageUsedMB: 42
            )
            try render(deckWaiting, size: windowSize, to: "deck-waiting", dark: dark)

            let paneSyncing = SettingsView(
                appState: syncingApp, updateController: updateController(), selectedTab: .home,
                initialHomePane: .status, initialStorageUsedMB: 42
            )
            try render(paneSyncing, size: CGSize(width: 1160, height: 900), to: "pane-status-syncing", dark: dark)

            let paneWaiting = SettingsView(
                appState: waitingApp, updateController: updateController(), selectedTab: .home,
                initialHomePane: .status, initialStorageUsedMB: 42
            )
            try render(paneWaiting, size: CGSize(width: 1160, height: 900), to: "pane-status-waiting", dark: dark)

            unwrittenApp.snapshotTechnicalDetailsExpanded = false
            let paneUnwrittenCollapsed = SettingsView(
                appState: unwrittenApp, updateController: updateController(), selectedTab: .home,
                initialHomePane: .status, initialStorageUsedMB: 42
            )
            try render(paneUnwrittenCollapsed, size: CGSize(width: 1160, height: 900), to: "pane-status-unwritten-collapsed", dark: dark)

            unwrittenApp.snapshotTechnicalDetailsExpanded = true
            let paneUnwrittenExpanded = SettingsView(
                appState: unwrittenApp, updateController: updateController(), selectedTab: .home,
                initialHomePane: .status, initialStorageUsedMB: 42
            )
            try render(paneUnwrittenExpanded, size: CGSize(width: 1160, height: 900), to: "pane-status-unwritten-expanded", dark: dark)
        }
    }

    @Test func codingAgentSourcesStates() throws {
        // 1. + add more with terminal hidden (no tmux socket) and Claude Code + Codex detected
        let addMoreApp = state(.good)
        var addMoreDeck = Self.inputs(.good).0
        addMoreDeck.terminalOn = false
        addMoreDeck.terminalState = .off
        addMoreDeck.agentSessions = AgentSessionsStatus(
            terminalAvailable: false,
            claudeCode: AgentSessionSourceStatus(detected: true),
            codex: AgentSessionSourceStatus(detected: true)
        )
        addMoreApp.snapshotDeckInputs = addMoreDeck

        // 2. Claude Code setup page (warning + keep on / import once, no bare top switch)
        let setupApp = state(.good)
        setupApp.snapshotDeckInputs = addMoreDeck

        // 3. Claude Code enabled + trouble + pending waiting
        let troubleApp = state(.good)
        var troubleDeck = addMoreDeck
        troubleDeck.agentSessions.claudeCode = AgentSessionSourceStatus(
            detected: true, enabled: true, pending: 4, busy: false, error: true
        )
        troubleApp.snapshotDeckInputs = troubleDeck

        // 4. Claude Code importing once (busy, controls disabled)
        let busyApp = state(.good)
        var busyDeck = addMoreDeck
        busyDeck.agentSessions.claudeCode = AgentSessionSourceStatus(
            detected: true, enabled: false, pending: 2, busy: true, error: false
        )
        busyApp.snapshotDeckInputs = busyDeck

        for dark in [false, true] {
            try render(
                SettingsView(
                    appState: addMoreApp, updateController: updateController(), selectedTab: .home,
                    initialHomePane: .addMore, initialStorageUsedMB: 42
                ),
                size: CGSize(width: 1160, height: 900),
                to: "agent-add-more-detected",
                dark: dark
            )
            try render(
                SettingsView(
                    appState: setupApp, updateController: updateController(), selectedTab: .home,
                    initialHomePane: .source(.claudeCode), initialStorageUsedMB: 42
                ),
                size: CGSize(width: 1160, height: 900),
                to: "agent-claude-setup",
                dark: dark
            )
            try render(
                SettingsView(
                    appState: troubleApp, updateController: updateController(), selectedTab: .home,
                    initialHomePane: .source(.claudeCode), initialStorageUsedMB: 42
                ),
                size: CGSize(width: 1160, height: 900),
                to: "agent-claude-trouble",
                dark: dark
            )
            try render(
                SettingsView(
                    appState: busyApp, updateController: updateController(), selectedTab: .home,
                    initialHomePane: .source(.claudeCode), initialStorageUsedMB: 42
                ),
                size: CGSize(width: 1160, height: 900),
                to: "agent-claude-busy",
                dark: dark
            )
        }
    }

    @Test func permissionCompanionAndPaneStates() async throws {
        // 1. Upgraded Home -> audio pane (unpermitted mic, top-of-pane flat Sol Orange CTA)
        let micApp = state(.good)
        micApp.microphoneAuthorizationCause = .notDetermined
        var micDeck = Self.inputs(.good).0
        micDeck.microphoneOn = true
        micDeck.microphoneAccess = .notAsked
        micApp.snapshotDeckInputs = micDeck

        // 2. Upgraded Home -> screen pane (idleRetry: no eternal spinner, top-of-pane orange CTA)
        let screenRetryApp = AppState.forSnapshot(
            config: AppConfig(isScreenCaptureEnabled: true, isMicrophoneCaptureEnabled: true),
            screenPermissionProvider: ScreenRecordingPermissionProvider(
                hasPrompted: { true },
                preflight: { false },
                checkScreenRecording: { false },
                resetPromptedFlag: {}
            )
        )
        screenRetryApp.initialPermissionCheckComplete = true
        var screenRetryDeck = Self.inputs(.attn).0
        screenRetryDeck.screenOn = true
        screenRetryDeck.screenAccess = .denied
        screenRetryApp.snapshotDeckInputs = screenRetryDeck
        screenRetryApp.snapshotJournalPillInputs = Self.inputs(.attn).1

        // 3. Upgraded Home -> screen pane (needsRestart: flat Sol Orange restart CTA)
        let screenRestartApp = AppState.forSnapshot(
            config: AppConfig(isScreenCaptureEnabled: true, isMicrophoneCaptureEnabled: true),
            screenPermissionProvider: ScreenRecordingPermissionProvider(
                hasPrompted: { true },
                preflight: { false },
                checkScreenRecording: { false },
                resetPromptedFlag: {}
            )
        )
        screenRestartApp.initialPermissionCheckComplete = true
        screenRestartApp.capture.screenRecordingNeedsRestart = true
        var screenRestartDeck = Self.inputs(.attn).0
        screenRestartDeck.screenOn = true
        screenRestartDeck.screenAccess = .needsRestart
        screenRestartApp.snapshotDeckInputs = screenRestartDeck
        screenRestartApp.snapshotJournalPillInputs = Self.inputs(.attn).1

        // 4. Floating Companion HUD across macOS 15-27.2, 27.3+, live browser checklist, granted, and compact
        func makeHUDCoordinator(
            major: Int,
            minor: Int,
            probeAccess: BrowserAccess = .none(listed: false)
        ) -> PermissionCompanionCoordinator {
            let deps = PermissionCompanionCoordinator.Dependencies(
                now: { Date(timeIntervalSince1970: 50_000) },
                osMode: { PermissionCompanionOSMode.resolve(version: OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0)) },
                openURL: { _ in true },
                findSettingsPID: { 1000 },
                frontmostBundleID: { SystemSettingsWindowLocator.systemSettingsBundleID },
                solstoneBundleID: "app.solstone.observer",
                settingsWindowBounds: { _ in CGRect(x: 200, y: 100, width: 720, height: 500) },
                visibleScreenFrames: { [CGRect(x: 0, y: 70, width: 1440, height: 805)] },
                primaryScreenHeight: { 900 },
                copyToPasteboard: { _ in true },
                bringSolstoneFront: {},
                appBundleURL: { URL(fileURLWithPath: "/Applications/solstone.app") },
                installedBrowsers: { PrivateBrowser.allCases },
                probeAccessibility: { (probeAccess, PrivateBrowser.allCases) },
                microphoneAuthorized: { false },
                photosAuthorized: { false }
            )
            return PermissionCompanionCoordinator(dependencies: deps, startBackgroundLoops: false)
        }

        let dragCoord = makeHUDCoordinator(major: 26, minor: 2)
        dragCoord.arm(for: .screenRecording, appState: nil)

        let picker273Coord = makeHUDCoordinator(major: 27, minor: 3)
        picker273Coord.arm(for: .screenRecording, appState: nil)

        let ax273Coord = makeHUDCoordinator(major: 27, minor: 3, probeAccess: .some(missing: [.chrome, .brave, .firefox]))
        ax273Coord.arm(for: .accessibility, appState: nil, requiredBrowsers: PrivateBrowser.allCases)
        await ax273Coord.performProbeTick()

        let allowedLiveCoord = makeHUDCoordinator(major: 27, minor: 3)
        allowedLiveCoord.arm(for: .screenRecording, appState: nil)
        allowedLiveCoord.updateGrantState(.granted(requiresRestart: true))

        let micCompactCoord = makeHUDCoordinator(major: 27, minor: 3)
        micCompactCoord.arm(for: .microphone, appState: nil)

        // 5. Healthy Audio + Screen panes, Audio pane with computer sound denied, plus .systemAudio lower-list HUDs
        let goodPaneApp = state(.good)
        let sysAudioDeniedApp = AppState.forSnapshot(
            config: AppConfig(isScreenCaptureEnabled: true, isMicrophoneCaptureEnabled: true, isSystemAudioCaptureEnabled: true),
            systemAudioPermissionProvider: .constant(cause: .denied, prompted: true)
        )
        sysAudioDeniedApp.initialPermissionCheckComplete = true
        sysAudioDeniedApp.microphoneAuthorizationCause = .authorized
        var sysAudioDeniedDeck = Self.inputs(.good).0
        sysAudioDeniedDeck.microphoneOn = true
        sysAudioDeniedDeck.microphoneAccess = .granted
        sysAudioDeniedDeck.systemAudioOn = true
        sysAudioDeniedDeck.systemAudioAccess = .denied
        sysAudioDeniedDeck.systemAudioEverGranted = false
        sysAudioDeniedApp.snapshotDeckInputs = sysAudioDeniedDeck
        sysAudioDeniedApp.snapshotJournalPillInputs = Self.inputs(.good).1

        let sysAudioDrag26Coord = makeHUDCoordinator(major: 26, minor: 2)
        sysAudioDrag26Coord.arm(for: .systemAudio, appState: nil)

        let sysAudioPicker273Coord = makeHUDCoordinator(major: 27, minor: 3)
        sysAudioPicker273Coord.arm(for: .systemAudio, appState: nil)

        let sysAudioAllowedCoord = makeHUDCoordinator(major: 27, minor: 3)
        sysAudioAllowedCoord.arm(for: .systemAudio, appState: nil)
        sysAudioAllowedCoord.updateGrantState(.granted(requiresRestart: false))

        for dark in [false, true] {
            try render(
                SettingsView(
                    appState: micApp, updateController: updateController(), selectedTab: .home,
                    initialHomePane: .source(.audio), initialStorageUsedMB: 42
                ),
                size: CGSize(width: 1160, height: 900),
                to: "perm-pane-audio-not-asked",
                dark: dark
            )
            try render(
                SettingsView(
                    appState: screenRetryApp, updateController: updateController(), selectedTab: .home,
                    initialHomePane: .source(.screen), initialStorageUsedMB: 42
                ),
                size: CGSize(width: 1160, height: 900),
                to: "perm-pane-screen-idle-retry",
                dark: dark
            )
            try render(
                SettingsView(
                    appState: screenRestartApp, updateController: updateController(), selectedTab: .home,
                    initialHomePane: .source(.screen), initialStorageUsedMB: 42
                ),
                size: CGSize(width: 1160, height: 900),
                to: "perm-pane-screen-needs-restart",
                dark: dark
            )
            try render(
                PermissionCompanionHUDView(coordinator: dragCoord).padding(12),
                size: CGSize(width: 464, height: 164),
                to: "perm-hud-screen-drag-26",
                dark: dark
            )
            try render(
                PermissionCompanionHUDView(coordinator: picker273Coord).padding(12),
                size: CGSize(width: 464, height: 152),
                to: "perm-hud-screen-picker-273",
                dark: dark
            )
            try render(
                PermissionCompanionHUDView(coordinator: ax273Coord).padding(12),
                size: CGSize(width: 464, height: 196),
                to: "perm-hud-ax-273-browsers",
                dark: dark
            )
            try render(
                PermissionCompanionHUDView(coordinator: allowedLiveCoord).padding(12),
                size: CGSize(width: 464, height: 132),
                to: "perm-hud-screen-allowed",
                dark: dark,
                minBytes: 6_000
            )
            try render(
                PermissionCompanionHUDView(coordinator: micCompactCoord).padding(12),
                size: CGSize(width: 400, height: 96),
                to: "perm-hud-mic-compact",
                dark: dark,
                minBytes: 4_000
            )
            try render(
                SettingsView(
                    appState: goodPaneApp, updateController: updateController(), selectedTab: .home,
                    initialHomePane: .source(.audio), initialStorageUsedMB: 42
                ),
                size: CGSize(width: 1160, height: 900),
                to: "perm-pane-audio-good",
                dark: dark
            )
            try render(
                SettingsView(
                    appState: goodPaneApp, updateController: updateController(), selectedTab: .home,
                    initialHomePane: .source(.screen), initialStorageUsedMB: 42
                ),
                size: CGSize(width: 1160, height: 900),
                to: "perm-pane-screen-good",
                dark: dark
            )
            try render(
                SettingsView(
                    appState: sysAudioDeniedApp, updateController: updateController(), selectedTab: .home,
                    initialHomePane: .source(.audio), initialStorageUsedMB: 42
                ),
                size: CGSize(width: 1160, height: 900),
                to: "perm-pane-audio-sysaudio-denied",
                dark: dark
            )
            try render(
                PermissionCompanionHUDView(coordinator: sysAudioDrag26Coord).padding(12),
                size: CGSize(width: 464, height: 170),
                to: "perm-hud-sysaudio-drag-26",
                dark: dark
            )
            try render(
                PermissionCompanionHUDView(coordinator: sysAudioPicker273Coord).padding(12),
                size: CGSize(width: 464, height: 162),
                to: "perm-hud-sysaudio-picker-273",
                dark: dark
            )
            try render(
                PermissionCompanionHUDView(coordinator: sysAudioAllowedCoord).padding(12),
                size: CGSize(width: 464, height: 132),
                to: "perm-hud-sysaudio-allowed",
                dark: dark,
                minBytes: 6_000
            )
        }
    }
}
