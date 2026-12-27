// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import MacTestSupport
import Testing
@testable import solstone

/// A list of folders, or a choice about one, that can't be read or saved.
@MainActor
@Suite("Folder saving")
struct FolderSavingTests {

    // MARK: - A list that can't be read

    @Test(arguments: [false, true], [false, true])
    func aListThatCantBeReadJustNowComesBackWhole(pairs: Bool, restarts: Bool) async throws {
        let f = try await SavedFolder()
        let photos = try Data(contentsOf: f.photoState)
        try f.blockReading(true)
        f.reopen()
        #expect(await f.modes() == [])
        #expect(await f.add("Other") == .notSaved)
        if pairs { await f.engine.restartFirstSetup() }
        await f.engine.scanAll(now: f.now)
        #expect(await f.take() == [])
        await f.engine.saveWhatIsOwed()
        #expect(await !f.engine.readListAgain())
        #expect(FileManager.default.fileExists(atPath: f.list.appendingPathComponent("in-the-way").path))
        #expect(try Data(contentsOf: f.photoState) == photos)

        try f.blockReading(false)
        if restarts { f.reopen() } else { #expect(await f.engine.readListAgain()) }
        await f.engine.saveWhatIsOwed()
        #expect(await f.modes() == [pairs ? .settingUp : .on])
        #expect(await f.snapshot().folders.first?.waiting == 1)
        #expect(await f.engine.readPhotoSyncState(folderID: f.id) != nil)
        #expect(await !f.engine.isRetryOwed)
        f.reopen()
        await f.engine.saveWhatIsOwed()
        #expect(await f.modes() == [pairs ? .settingUp : .on])
        #expect(try f.stateFiles() == ["ledger.json", "photos"], "it is asked for only once")
    }

    @Test func theNextLookReadsAListAgainAndSendsWhatWaited() async throws {
        let f = try await SavedFolder()
        try f.blockReading(true)
        f.reopen(runsLoop: true)
        await f.source.start()
        try await f.until { f.source.workerLastScheduleForTesting != nil }
        #expect(f.source.workerLastScheduleForTesting == .after(.seconds(15)), "it looks again with no folder to show")
        #expect(f.source.snapshot.folders.isEmpty)
        #expect(f.journal.sent == [])

        try f.blockReading(false)
        f.now += 310
        f.source.nudge()
        try await f.until { f.journal.sent == ["a.md"] }
        #expect(f.source.snapshot.folders.map(\.mode) == [.on])
        await f.source.shutdown()
    }

    @Test func whatWaitsInAListReadLateFollowsWhatTheJournalTakes() async throws {
        let f = try await SavedFolder()
        try f.save("chat.txt", "User: hi\nAssistant: hello\n")
        f.now += 5
        await f.engine.scanAll(now: f.now)
        try f.blockReading(true)
        f.reopen()
        var supported = FolderSupportedList.defaults
        supported.transcriptExtensions.insert("txt")
        supported.fromJournal = true
        await f.engine.setSupportedList(supported)
        try f.blockReading(false)
        #expect(await f.engine.readListAgain())
        f.now += 310
        let upload = try #require(await f.engine.nextDelivery(now: f.now, ownerPaused: false))
        #expect(upload.items.map(\.path).sorted() == ["a.md", "chat.txt"])
        #expect(upload.items.first { $0.path == "chat.txt" }?.kindHint == "transcripts")
    }

    @Test func aChangeConfirmedBeforeAPairingStillGoesWhenTheListIsReadLate() async throws {
        let f = try await SavedFolder()
        try f.save("deck.pptx")
        f.now += 5
        await f.engine.scanAll(now: f.now)
        try f.blockReading(true)
        f.reopen()
        await f.engine.restartFirstSetup()
        var supported = FolderSupportedList.defaults
        supported.documentExtensions.insert("pptx")
        supported.fromJournal = true
        await f.engine.setSupportedList(supported)
        try f.blockReading(false)
        #expect(await f.engine.readListAgain())
        await f.engine.saveWhatIsOwed()
        #expect(await f.modes() == [.settingUp])

        // Setup starts from today, which is after either was saved.
        f.now += 2 * 86_400
        #expect(await f.engine.confirmFolder(id: f.id, now: f.now))
        await f.engine.scanAll(now: f.now)
        #expect(await f.take().sorted() == ["a.md", "deck.pptx"])
    }

    @Test(arguments: ["{", #"{"v":99,"folders":[]}"#])
    func aDamagedOrNewerListIsKeptUntilTheOwnerAddsAFolder(text: String) async throws {
        let f = try await SavedFolder()
        let photos = try Data(contentsOf: f.photoState)
        try Data(text.utf8).write(to: f.list)
        f.reopen()
        await f.engine.saveWhatIsOwed()
        await f.engine.scanAll(now: f.now)
        await f.engine.restartFirstSetup()
        #expect(await f.modes() == [])
        #expect(await f.take() == [])
        #expect(await !f.engine.isRetryOwed, "there is nothing to try again")
        #expect(try String(contentsOf: f.list, encoding: .utf8) == text)
        #expect(try f.listsSetAside().isEmpty)

        guard case .added(let other) = await f.add("Other") else {
            Issue.record("the owner's new folder starts a new list")
            return
        }
        #expect(try f.listsSetAside() == [text])
        f.reopen()
        await f.engine.saveWhatIsOwed()
        #expect(await f.snapshot().folders.map(\.id) == [other])
        #expect(try Data(contentsOf: f.photoState) == photos, "its folders still own what they saved")
    }

    @Test func photoChoicesNoFolderHasAreDeletedAfterAGoodLoad() async throws {
        let f = try await SavedFolder()
        let gone = f.photoState.deletingLastPathComponent().appendingPathComponent("gone.json")
        try Data("{}".utf8).write(to: gone)
        f.reopen()
        #expect(!FileManager.default.fileExists(atPath: gone.path))
        #expect(FileManager.default.fileExists(atPath: f.photoState.path), "one in use stays")
    }

    @Test func aPairingThatCantBeSavedStillStartsSetupAtTheNextLaunch() async throws {
        let f = try await SavedFolder()
        try f.lockList(true)
        await f.source.restartFirstSetup()
        #expect(!f.source.snapshot.isChoiceUnsaved, "the owner chose nothing here")
        f.reopen()
        #expect(await f.modes() == [.on], "the list still says so")
        await f.source.start()
        #expect(f.source.snapshot.folders.map(\.mode) == [.settingUp])
        try f.lockList(false)
        await f.source.tick()
        #expect(await f.saved()?.mode == .settingUp)
        #expect(try f.stateFiles() == ["ledger.json", "photos"])
    }

    // MARK: - A choice that can't be saved

    enum Narrowing: CaseIterable {
        case kindOff, photoChoicesOff, pause, off, remove
    }

    @Test(arguments: Narrowing.allCases)
    func aChoiceCountsAtOnceAndIsSavedOnceItCanBe(_ choice: Narrowing) async throws {
        let f = try await SavedFolder()
        let photos = try Data(contentsOf: f.photoState)
        try f.blockSaving(true)
        switch choice {
        case .kindOff:
            var kinds = FolderKinds.allOn
            (kinds.notes, kinds.other) = (false, false)
            await f.source.setKinds(id: f.id, kinds: kinds)
        case .photoChoicesOff: await f.source.setPhotoPath(id: f.id, enabled: false)
        case .pause: await f.source.pauseFolder(id: f.id)
        case .off: await f.source.turnOffFolder(id: f.id)
        case .remove: await f.source.removeFolder(id: f.id)
        }
        #expect(f.source.snapshot.isChoiceUnsaved)
        #expect(await f.take() == (choice == .photoChoicesOff ? ["a.md"] : []))
        await f.source.tick()
        #expect(f.source.snapshot.isChoiceUnsaved)

        // Until it is saved, a restart goes back to the choice before it, which needs all it had.
        let before = await f.saved()
        #expect(before?.mode == .on)
        #expect(before?.photoPathOptedIn == true)
        #expect(before?.kinds == .allOn)
        #expect(try Data(contentsOf: f.photoState) == photos)

        try f.blockSaving(false)
        await f.source.tick()
        #expect(!f.source.snapshot.isChoiceUnsaved)
        let after = await f.saved()
        switch choice {
        case .kindOff: #expect(after?.kinds.notes == false)
        case .photoChoicesOff: #expect(after?.photoPathOptedIn == false)
        case .pause: #expect(after?.mode == .paused)
        case .off: #expect(after?.mode == .off)
        case .remove: #expect(after == nil)
        }
        let letsGo = choice == .photoChoicesOff || choice == .remove
        #expect(FileManager.default.fileExists(atPath: f.photoState.path) == !letsGo)
    }

    @Test func aPhotoChoiceThatCantBeSavedIsSavedOnceItCanBe() async throws {
        let f = try await SavedFolder()
        let before = try Data(contentsOf: f.photoState)
        try f.blockSaving(true)
        await f.source.includePhotoHistory(id: f.id, range: .all)
        #expect(f.source.snapshot.isChoiceUnsaved)
        #expect(try Data(contentsOf: f.photoState) == before)
        try f.blockSaving(false)
        await f.source.tick()
        #expect(!f.source.snapshot.isChoiceUnsaved)
        f.reopen()
        #expect(await f.engine.readPhotoSyncState(folderID: f.id)?.historyUnlockGeneration == 1)
    }

    @Test func turningAFolderBackOnIsSavedOnceItCanBe() async throws {
        let f = try await SavedFolder()
        await f.source.setPhotoPath(id: f.id, enabled: false)
        await f.source.turnOffFolder(id: f.id)
        try f.blockSaving(true)
        await f.source.turnOnFolder(id: f.id)
        #expect(f.source.snapshot.isChoiceUnsaved)
        #expect(await f.saved()?.mode == .off)
        try f.blockSaving(false)
        await f.source.tick()
        #expect(!f.source.snapshot.isChoiceUnsaved)
        #expect(await f.saved()?.mode == .settingUp)
    }

    @Test func aDownloadedCopyStaysUntilTheChoiceThatDropsItIsSaved() async throws {
        let f = try await SavedFolder()
        try f.editList { $0["a.md"]?["fetchedFromCloud"] = true }
        try f.blockSaving(true)
        await f.source.turnOffFolder(id: f.id)
        await f.source.waitForCloudReleases()
        #expect(f.reader.released == [])
        try f.blockSaving(false)
        await f.source.tick()
        await f.source.waitForCloudReleases()
        #expect(f.reader.released == ["a.md"])
    }

    @Test func aReceiptThatCantBeSavedIsRetriedWithoutTheNotice() async throws {
        let f = try await SavedFolder()
        f.now += 310
        try f.blockSaving(true)
        await f.source.tick()
        #expect(f.journal.sent == ["a.md"])
        #expect(!f.source.snapshot.isChoiceUnsaved)
        #expect(f.source.snapshot.isRetryOwed)
        try f.blockSaving(false)
        await f.source.tick()
        #expect(!f.source.snapshot.isRetryOwed)
        #expect(await f.saved()?.waiting == 0)
    }

    @Test func theLoopSavesAnOffLaterWithNoFolderLeftOn() async throws {
        let f = try await SavedFolder()
        f.reopen(runsLoop: true)
        await f.source.start()
        try await f.until { f.source.workerLastScheduleForTesting != nil }
        try f.blockSaving(true)
        await f.source.turnOffFolder(id: f.id)
        let turns = f.source.workerTurnCountForTesting
        try await f.until { f.source.workerTurnCountForTesting > turns }
        #expect(f.source.snapshot.isChoiceUnsaved)
        #expect(f.source.workerLastScheduleForTesting == .after(.seconds(15)))

        try f.blockSaving(false)
        f.source.nudge()
        try await f.until { !f.source.snapshot.isChoiceUnsaved }
        #expect(await f.saved()?.mode == .off)
        try await f.until { f.source.workerLastScheduleForTesting == .park }
        await f.source.shutdown()
    }

    // MARK: - While files are being read

    @Test func aLookStopsForAWaitingChoiceAndTheNextOneFindsTheRest() async throws {
        let f = try await SavedFolder()
        for number in 1...120 { try f.save("\(number).md") }
        f.now += 5
        let before = f.reader.reads
        f.reader.secondsPerRead = 0.05
        let look = Task { await f.source.tick() }
        try await f.until { f.reader.reads > before }
        await f.source.pauseFolder(id: f.id)
        #expect(f.reader.reads - before < 60)
        f.reader.secondsPerRead = 0
        await look.value
        await f.source.tick()
        #expect(f.source.snapshot.folders.first?.mode == .paused)
        #expect(f.source.snapshot.folders.first?.waiting == 121)
    }

    @Test func aDownloadThatALookDidntGetToStaysForTheNextOne() async throws {
        let f = try await SavedFolder()
        try f.save("cloud.md")
        let path = try #require(await f.saved()?.path)
        #expect(await f.engine.recordCloudFetched(
            folderID: f.id, expectedRootPath: path, relPath: "cloud.md",
            absPath: f.root.appendingPathComponent("cloud.md").path, bookmark: nil,
            sizeBytes: 8, modifiedMs: Int64(f.now.timeIntervalSince1970 * 1_000)
        ))
        f.now += 5
        await f.engine.look.choose { [engine = f.engine, now = f.now] in _ = await engine.scanAll(now: now) }
        await f.engine.waitForCloudReleases()
        #expect(await f.snapshot().folders.first?.waiting == 1)
        #expect(f.reader.released == [])

        await f.engine.scanAll(now: f.now)
        #expect(await f.take().sorted() == ["a.md", "cloud.md"])
        await f.engine.waitForCloudReleases()
        #expect(f.reader.released == ["cloud.md"])
    }

    @Test(arguments: [false, true])
    func anOffChosenWhileAFolderIsListedForOlderFilesCounts(isCancel: Bool) async throws {
        let f = try await SavedFolder(olderNotes: 3)
        await f.source.startWidening(id: f.id)
        await f.source.selectSpan(id: f.id, span: .allOfIt)
        f.reader.holdsListing = true
        let older = Task { await f.source.confirmFolder(id: f.id) }
        try await f.until { f.reader.isListing }
        if isCancel {
            await f.source.cancelWidening(id: f.id)
        } else {
            await f.source.turnOffFolder(id: f.id)
        }
        f.reader.holdsListing = false
        await older.value
        #expect(f.source.snapshot.folders.first?.mode == (isCancel ? .on : .off))
        #expect(await f.saved()?.mode == (isCancel ? .on : .off))
        if isCancel { #expect(await f.saved()?.waiting == 1, "no older file came in") }
    }

    @Test(arguments: [true, false])
    func anOffChosenWhileOlderFilesAreReadIsSavedAtQuit(isConfirmed: Bool) async throws {
        let f = try await SavedFolder(olderNotes: 120)
        await f.source.startWidening(id: f.id)
        if isConfirmed { await f.source.selectSpan(id: f.id, span: .allOfIt) }
        let before = f.reader.reads
        f.reader.secondsPerRead = 0.05
        let older = Task {
            if isConfirmed {
                await f.source.confirmFolder(id: f.id)
            } else {
                await f.source.selectSpan(id: f.id, span: .allOfIt)
            }
        }
        try await f.until { f.reader.reads > before }
        let off = Task { await f.source.turnOffFolder(id: f.id) }
        await Task.yield()
        await f.source.shutdown()
        #expect(await f.saved()?.mode == .off)
        f.reader.secondsPerRead = 0
        await off.value
        await older.value
        #expect(f.reader.reads - before < 60)
    }

    enum QuickChoice: CaseIterable {
        case facet, cancel, interpretation, originals
    }

    @Test(arguments: QuickChoice.allCases)
    func anyChoiceMadeWhileOlderFilesAreReadIsSavedAtQuit(_ choice: QuickChoice) async throws {
        let f = try await SavedFolder(olderNotes: 120)
        await f.source.startWidening(id: f.id)
        await f.source.selectSpan(id: f.id, span: .allOfIt)
        let before = f.reader.reads
        f.reader.secondsPerRead = 0.05
        let older = Task { await f.source.confirmFolder(id: f.id) }
        try await f.until { f.reader.reads > before }
        let chosen = Task {
            switch choice {
            case .facet: await f.source.setFacet(id: f.id, facet: "work")
            case .cancel: await f.source.cancelWidening(id: f.id)
            case .interpretation: await f.source.setPhotoInterpretation(id: f.id, interpretation: .personalPhotoCollection)
            case .originals: await f.source.setKeepOriginals(id: f.id, enabled: true)
            }
        }
        await Task.yield()
        await f.source.shutdown()
        let saved = await f.saved()
        switch choice {
        case .facet: #expect(saved?.facet == "work")
        case .cancel: #expect(saved?.widening == false)
        case .interpretation: #expect(saved?.photoInterpretation == .personalPhotoCollection)
        case .originals: #expect(saved?.keepOriginals == true)
        }
        f.reader.secondsPerRead = 0
        await chosen.value
        await older.value
    }

    /// Every folder waits its turn at one engine.
    @Test func anOffChosenDuringAnotherFoldersFirstSetupIsSavedAtQuit() async throws {
        let f = try await SavedFolder()
        guard case .added(let other) = await f.add("Other") else {
            Issue.record("the folder wasn't added")
            return
        }
        for number in 1...120 { try f.save("\(number).md", in: "Other") }
        let before = f.reader.reads
        f.reader.secondsPerRead = 0.05
        let setup = Task { await f.source.confirmFolder(id: other) }
        try await f.until { f.reader.reads > before }
        let off = Task { await f.source.turnOffFolder(id: f.id) }
        await Task.yield()
        await f.source.shutdown()
        #expect(await f.saved()?.mode == .off)
        f.reader.secondsPerRead = 0
        await off.value
        await setup.value
        #expect(await f.modes() == [.off, .settingUp])
    }

    // MARK: - Quitting

    @Test func anOffThatCouldntBeSavedIsTriedAgainAtQuit() async throws {
        let f = try await SavedFolder()
        try f.blockSaving(true)
        await f.source.turnOffFolder(id: f.id)
        try f.blockSaving(false)
        await f.source.shutdown()
        #expect(await f.saved()?.mode == .off)
    }

    @Test func anOffChosenDuringALongLookIsSavedAtQuit() async throws {
        let f = try await SavedFolder()
        for number in 1...120 { try f.save("\(number).md") }
        f.now += 5
        let before = f.reader.reads
        f.reader.secondsPerRead = 0.05
        let look = Task { await f.source.tick() }
        try await f.until { f.reader.reads > before }
        let off = Task { await f.source.turnOffFolder(id: f.id) }
        await Task.yield()
        await f.source.shutdown()
        #expect(await f.saved()?.mode == .off)
        f.reader.secondsPerRead = 0
        await off.value
        await look.value
    }

    @Test(arguments: [false, true])
    func anOffChosenDuringACallThatNeverAnswersIsSavedAtQuit(whileSending: Bool) async throws {
        let f = try await SavedFolder()
        f.now += 310
        f.journal.neverAnswers = whileSending ? .sends : .questions
        let look = Task { await f.source.tick() }
        try await f.until { f.journal.isWaiting }
        let off = Task { await f.source.turnOffFolder(id: f.id) }
        await Task.yield()
        await f.source.shutdown()
        #expect(await f.saved()?.mode == .off)
        look.cancel()
        await off.value
        await look.value
    }
}

/// A folder that is on with photo choices, and one note waiting to go.
@MainActor
private final class SavedFolder {
    let base: URL
    let reader = SlowReader()
    let journal = OpenJournal()
    let clock = TestClock(Date(timeIntervalSince1970: 1_795_689_610))
    private(set) var engine: FolderSourceEngine
    private(set) var source: FolderSource
    private(set) var id = ""

    var now: Date {
        get { clock.now }
        set { clock.now = newValue }
    }
    var root: URL { base.appendingPathComponent("Notes", isDirectory: true) }
    var state: URL { base.appendingPathComponent("state", isDirectory: true) }
    var list: URL { state.appendingPathComponent(FolderSourceEngine.ledgerFileName) }
    var photoState: URL { (isSavingBlocked ? stateAside : state).appendingPathComponent("photos/\(id).json") }
    private var aside: URL { base.appendingPathComponent("aside") }
    /// Where the state is while nothing can be saved.
    private var stateAside: URL { base.appendingPathComponent("state-aside", isDirectory: true) }
    private var isSavingBlocked = false

    init(olderNotes: Int = 0) async throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("solstone-folder-saving-\(UUID().uuidString)", isDirectory: true)
        engine = FolderSourceEngine(directory: base.appendingPathComponent("state", isDirectory: true), reader: reader)
        source = Self.makeSource(engine, journal, clock, runsLoop: false)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        await engine.setFolderPhotosCapabilityListed(true)
        guard case .added(let added) = await engine.checkAndAddFolder(rawPath: root.path, overlapContext: .init()) else {
            throw CocoaError(.fileNoSuchFile)
        }
        id = added
        for number in 0..<olderNotes { try save("\(number).md", at: now.addingTimeInterval(-40 * 86_400)) }
        _ = await engine.selectSpan(id: id, span: .fromToday)
        #expect(await engine.confirmFolder(id: id, now: now))
        try save("a.md")
        now += 5
        await engine.scanAll(now: now)
        #expect(await snapshot().folders.first?.waiting == 1)
        #expect(FileManager.default.fileExists(atPath: photoState.path))
    }

    deinit { try? FileManager.default.removeItem(at: base) }

    private static func makeSource(
        _ engine: FolderSourceEngine, _ journal: OpenJournal, _ clock: TestClock, runsLoop: Bool
    ) -> FolderSource {
        FolderSource(
            engine: engine, transport: journal, ownerPaused: { false }, paired: { true }, syncPaused: { false },
            serverURL: { "http://journal.test" }, now: { clock.now }, runsLoop: runsLoop
        )
    }

    func reopen(runsLoop: Bool = false) {
        engine = FolderSourceEngine(directory: state, reader: reader)
        source = Self.makeSource(engine, journal, clock, runsLoop: runsLoop)
    }

    func save(_ name: String, _ text: String? = nil, in folder: String = "Notes", at time: Date? = nil) throws {
        let url = base.appendingPathComponent(folder, isDirectory: true).appendingPathComponent(name)
        try Data((text ?? name).utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: time ?? now], ofItemAtPath: url.path)
    }

    func add(_ name: String) async -> FolderPickOutcome {
        let url = base.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return await source.pickFolder(url: url)
    }

    /// A folder with something in it where the list should be can't be read as one, whoever asks.
    func blockReading(_ isBlocked: Bool) throws {
        let files = FileManager.default
        if isBlocked {
            try files.moveItem(at: list, to: aside)
            try files.createDirectory(at: list.appendingPathComponent("in-the-way"), withIntermediateDirectories: true)
        } else {
            try files.removeItem(at: list)
            try files.moveItem(at: aside, to: list)
        }
    }

    /// A file where the state's folder should be stops every save, whoever asks.
    func blockSaving(_ isBlocked: Bool) throws {
        let files = FileManager.default
        if isBlocked {
            try files.moveItem(at: state, to: stateAside)
            try Data().write(to: state)
        } else {
            try files.removeItem(at: state)
            try files.moveItem(at: stateAside, to: state)
        }
        isSavingBlocked = isBlocked
    }

    /// The list can be read but not replaced, and other files beside it can be saved.
    func lockList(_ isLocked: Bool) throws {
        try FileManager.default.setAttributes([.immutable: isLocked], ofItemAtPath: list.path)
    }

    /// Changes the files in the saved list, then opens it again.
    func editList(_ change: (inout [String: [String: Any]]) -> Void) throws {
        var saved = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: list)) as? [String: Any])
        var folders = try #require(saved["folders"] as? [[String: Any]])
        var files = try #require(folders[0]["files"] as? [String: [String: Any]])
        change(&files)
        folders[0]["files"] = files
        saved["folders"] = folders
        try JSONSerialization.data(withJSONObject: saved).write(to: list)
        reopen()
    }

    /// The folder as a new launch would find it.
    func saved() async -> FolderSummary? {
        await Self.snapshot(of: FolderSourceEngine(directory: isSavingBlocked ? stateAside : state), now: now).folders.first
    }

    func snapshot() async -> FoldersSnapshot { await Self.snapshot(of: engine, now: now) }

    private static func snapshot(of engine: FolderSourceEngine, now: Date) async -> FoldersSnapshot {
        await engine.snapshot(
            paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: now
        )
    }

    func modes() async -> [FolderMode] { await snapshot().folders.map(\.mode) }

    /// What the engine has ready once the current window closes, taken as delivered.
    func take() async -> [String] {
        now += 310
        var sent: [String] = []
        while let upload = await engine.nextDelivery(now: now, ownerPaused: false) {
            sent += upload.items.map(\.path)
            await engine.recordAnswer(.delivered(), for: upload, now: now)
        }
        return sent
    }

    func stateFiles() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: state.path).sorted() }

    func listsSetAside() throws -> [String] {
        try stateFiles().filter { $0.hasPrefix("ledger.unreadable-") }
            .map { try String(contentsOf: state.appendingPathComponent($0), encoding: .utf8) }
    }

    func until(_ isDone: () -> Bool) async throws {
        for _ in 0..<500 {
            if isDone() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("it never happened")
    }
}

/// The real reader, as slow as the test wants.
private final class SlowReader: FolderSystemReading, @unchecked Sendable {
    private let base = FolderSourceMacReader()
    private let lock = NSLock()
    private var _secondsPerRead = 0.0
    private var _holdsListing = false
    private var _isListing = false
    private var _reads = 0
    private var _released: [String] = []

    var secondsPerRead: Double {
        get { lock.withLock { _secondsPerRead } }
        set { lock.withLock { _secondsPerRead = newValue } }
    }
    var holdsListing: Bool {
        get { lock.withLock { _holdsListing } }
        set { lock.withLock { _holdsListing = newValue } }
    }
    var isListing: Bool { lock.withLock { _isListing } }
    var reads: Int { lock.withLock { _reads } }
    var released: [String] { lock.withLock { _released } }

    func homePath() -> String { base.homePath() }
    func checkFolderAccess(path: String) -> FolderWalkResult.RootStatus { base.checkFolderAccess(path: path) }
    func isThirdPartyStoragePath(_ path: String) -> Bool { base.isThirdPartyStoragePath(path) }
    func walk(rootPath: String, bookmark: Data?) -> FolderWalkResult {
        lock.withLock { _isListing = true }
        defer { lock.withLock { _isListing = false } }
        let longest = Date().addingTimeInterval(20)
        while holdsListing, Date() < longest { Thread.sleep(forTimeInterval: 0.01) }
        return base.walk(rootPath: rootPath, bookmark: bookmark)
    }

    func readMetadata(path: String, canonicalRoot: String, isImage: Bool) -> (isScreenshot: Bool, platform: FolderPlatformMetadata?) {
        base.readMetadata(path: path, canonicalRoot: canonicalRoot, isImage: isImage)
    }

    func readAndHash(path: String, canonicalRoot: String, expectedDevice: UInt64?, expectedInode: UInt64?, maxInlineBytes: Int?) -> FolderFileReadResult? {
        lock.withLock { _reads += 1 }
        Thread.sleep(forTimeInterval: secondsPerRead)
        return base.readAndHash(path: path, canonicalRoot: canonicalRoot, expectedDevice: expectedDevice, expectedInode: expectedInode, maxInlineBytes: maxInlineBytes)
    }

    func stageFile(sourcePath: String, canonicalRoot: String, destinationURL: URL, expectedSHA256: String?, imageConversion: FolderImageConversion, maxImagePixels: Int64, maxBytes: Int64) -> FolderStagedFileResult {
        base.stageFile(sourcePath: sourcePath, canonicalRoot: canonicalRoot, destinationURL: destinationURL, expectedSHA256: expectedSHA256, imageConversion: imageConversion, maxImagePixels: maxImagePixels, maxBytes: maxBytes)
    }

    func releaseCloudDownload(path: String, rootPath: String, bookmark: Data?, sizeBytes: Int64, modifiedMs: Int64) {
        lock.withLock { _released.append((path as NSString).lastPathComponent) }
    }
}

/// A journal that takes everything it answers.
@MainActor
private final class OpenJournal: FolderSourceTransport {
    enum Call { case questions, sends }
    var neverAnswers: Call?
    private(set) var isWaiting = false
    private(set) var sent: [String] = []

    /// Until the test ends it.
    private func waitForever() async {
        isWaiting = true
        try? await Task.sleep(for: .seconds(600))
    }

    func capabilities(serverURL: String) async throws -> [String] {
        if neverAnswers == .questions { await waitForever() }
        return [FolderSourceWireConstants.capability]
    }
    func fetchSupported(serverURL: String) async throws -> FolderSupportedList { .defaults }
    func fetchFacets(serverURL: String) async throws -> [FolderFacet] { [] }
    func fetchEstimate(serverURL: String, request: FolderEstimateRequest) async throws -> FolderBackfillEstimate {
        FolderBackfillEstimate(items: 0, contentItems: 0)
    }

    func sendSegment(
        _ upload: FolderSegmentUpload, reader: any FolderSystemReading, supported: FolderSupportedList,
        serverURL: String, isCurrent: @Sendable () async -> Bool
    ) async -> FolderDeliveryAnswer {
        guard await isCurrent() else { return .retry }
        if neverAnswers == .sends { await waitForever() }
        sent += upload.items.map(\.path)
        return .delivered()
    }
}
