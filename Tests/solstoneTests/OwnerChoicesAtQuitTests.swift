// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import Testing
@testable import solstone

/// The app's own ways to end, and its notice, with a choice in each source that couldn't be saved.
@MainActor
@Suite("Owner choices at quit")
struct OwnerChoicesAtQuitTests {
    enum Ending: CaseIterable { case quit, update }

    @Test(arguments: Ending.allCases)
    func everySourceSavesAnOffAsTheAppEnds(_ ending: Ending) async throws {
        // Nothing but the ending may save the choices.
        let app = try await AppWithSources(runsLoop: false)
        #expect(await app.saved() == [true, true, true])
        #expect(app.state.saveErrorLine == nil)
        try app.blockSaving(true)
        await app.folders.turnOffFolder(id: app.folderID)
        await app.screenshots.turnOff()
        await app.obsidian.turnOff()
        try app.blockSaving(false)
        #expect(await app.saved() == [true, true, true])

        switch ending {
        case .quit: await app.state.performQuitPreparation()
        case .update: await app.state.performUpdatePreparation()
        }
        #expect(await app.saved() == [false, false, false])
    }

    @Test(arguments: AppWithSources.Store.allCases)
    func theNoticeShowsUntilTheOffIsSaved(in store: AppWithSources.Store) async throws {
        let app = try await AppWithSources()
        try app.blockSaving(true)
        switch store {
        case .folders: await app.folders.turnOffFolder(id: app.folderID)
        case .screenshots: await app.screenshots.turnOff()
        case .obsidian: await app.obsidian.turnOff()
        }
        let expectedSource: String = switch store {
        case .folders: FolderSourceCopy.label
        case .screenshots: ScreenshotCopy.label
        case .obsidian: MacStrings.macos_ui_obsidian()
        }
        #expect(app.state.saveErrorLine == UICopy.unsavedSourceChoice(sources: [expectedSource]))
        try app.blockSaving(false)
        switch store {
        case .folders: await app.folders.tick()
        case .screenshots: app.screenshots.nudge()
        case .obsidian: await app.obsidian.tick()
        }
        for _ in 0..<500 where app.state.saveErrorLine != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(app.state.saveErrorLine == nil)
        await app.screenshots.shutdown()
    }
}

/// An app with a folder, screenshots and a vault on, and no journal to reach.
@MainActor
final class AppWithSources {
    enum Store: String, CaseIterable { case folders, screenshots, obsidian }

    let state = AppState.forSnapshot(config: AppConfig(serviceMode: .bundled))
    let folders: FolderSource
    let screenshots: ScreenshotSource
    let obsidian: ObsidianVaultSource
    private(set) var folderID = ""
    private let base: URL

    private func directory(_ store: Store) -> URL { base.appendingPathComponent(store.rawValue, isDirectory: true) }

    /// Screenshots can have their loop running. Folders and the vault never do.
    init(runsLoop: Bool = true) async throws {
        let files = FileManager.default
        base = files.temporaryDirectory.appendingPathComponent("solstone-quit-\(UUID().uuidString)", isDirectory: true)
        let watched = base.appendingPathComponent("Watched", isDirectory: true)
        let vault = base.appendingPathComponent("Vault", isDirectory: true)
        try files.createDirectory(at: watched, withIntermediateDirectories: true)
        try files.createDirectory(at: vault.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)

        let folderEngine = FolderSourceEngine(directory: base.appendingPathComponent(Store.folders.rawValue))
        folders = FolderSource(
            engine: folderEngine, transport: FolderLiveTransport(journal: UploadClient()), ownerPaused: { false },
            paired: { true }, syncPaused: { false }, serverURL: { nil }, runsLoop: false
        )
        let shots = ScreenshotEngine(
            directory: base.appendingPathComponent(Store.screenshots.rawValue), reader: NoShots(), transport: ScreenshotLiveTransport(journal: UploadClient())
        )
        _ = await shots.allow(now: Date(), pause: .running, paired: true)
        await shots.confirm(now: Date())
        screenshots = ScreenshotSource(
            engine: shots, pauseFact: { .running }, paired: { true }, syncPaused: { false }, serverURL: { nil },
            runsLoop: runsLoop
        )
        obsidian = ObsidianVaultSource(
            engine: ObsidianEngine(directory: base.appendingPathComponent(Store.obsidian.rawValue)), transport: UploadClient(),
            resolver: HomeBaseURLResolver { .held }, isHeld: { false }, runsLoop: false
        )
        if case .added(let id) = await folders.pickFolder(url: watched) { folderID = id }
        #expect(await folderEngine.confirmFolder(id: folderID, now: Date()))
        await screenshots.start()
        await obsidian.start()
        await obsidian.turnOn(vault)
        state.folderSource = folders
        state.screenshotSource = screenshots
        state.obsidianSource = obsidian
    }

    deinit { try? FileManager.default.removeItem(at: base) }

    /// A file where each source keeps its choices stops every save, whoever asks.
    func blockSaving(_ isBlocked: Bool) throws {
        for store in Store.allCases {
            let kept = directory(store)
            let aside = kept.appendingPathExtension("aside")
            if isBlocked { try Data().write(to: aside) }
            try tradePlaces(aside, kept)
            if !isBlocked { try FileManager.default.removeItem(at: aside) }
        }
    }

    /// Whether the next launch finds the folder, screenshots and the vault on.
    func saved() async -> [Bool] {
        let folder = await FolderSourceEngine(directory: directory(.folders)).snapshot(
            paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: Date()
        ).folders.first
        let shots = await ScreenshotEngine(directory: directory(.screenshots), reader: NoShots(), transport: ScreenshotLiveTransport(journal: UploadClient()))
            .snapshot(now: Date(), pause: .running, paired: true)
        let notes = ObsidianEngine(directory: directory(.obsidian))
        await notes.load()
        return [folder?.mode == .on, shots.state == .on, await notes.currentState().enabled]
    }
}

private struct NoShots: ScreenshotReading {
    let look = FolderSyncLook()
    func systemFolder() -> ScreenshotFolder { ScreenshotFolder(path: "/Users/a/Shots", name: "Shots", isDesktop: false) }
    func homePath() -> String { "/Users/a" }
    func list(_ folder: ScreenshotFolder, now: Date) -> ScreenshotList { .files([]) }
    func startDownload(_ file: ScreenshotCandidate) throws {}
}
