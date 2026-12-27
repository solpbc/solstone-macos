// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import ImageIO
import MacTestSupport
import SolstonePhotosCore
import Testing
import UniformTypeIdentifiers
@testable import solstone

/// What happens to a folder's photos around the moment its owner turns photo choices on.
@MainActor
@Suite("Folder photo choices")
struct FolderPhotoChoiceTests {

    // MARK: - How a photo may go

    @Test(arguments: [true, false])
    func aPhotoWaitsUnreadUntilTheJournalSaysHowItMayGo(takesFolderPhotos: Bool) async throws {
        let f = try await PhotoFolder(optedIn: true)
        f.reopen()
        try f.save("new.jpg")
        try f.save("cloud.jpg")
        try f.save("note.md")
        f.reader.placeholders = ["cloud.jpg"]
        #expect(await f.engine.setDownloadsFromCloud(id: f.id, on: true))

        #expect(await f.scan().fetchTargets.isEmpty, "a photo isn't downloaded either")
        #expect(await f.takeFromEngine() == ["note.md whole"])
        #expect(f.reader.photosRead.isEmpty)
        #expect(await f.waiting() == 2)

        await f.engine.setFolderPhotosCapabilityListed(takesFolderPhotos)
        #expect(await f.scan().fetchTargets.map(\.relPath) == (takesFolderPhotos ? [] : ["cloud.jpg"]))
        let sent = await f.takeFromEngine()
        if takesFolderPhotos {
            #expect(sent.allSatisfy { $0.hasSuffix(" details") })
            #expect(sent.contains("new.jpg details"))
            #expect(f.reader.photosRead.isEmpty)
        } else {
            #expect(sent == ["new.jpg whole"])
        }
    }

    @Test(arguments: [nil, true, false] as [Bool?])
    func aFolderWithoutPhotoChoicesSendsPhotosAsBefore(answer: Bool?) async throws {
        let f = try await PhotoFolder()
        await f.engine.setFolderPhotosCapabilityListed(answer)
        try f.save("new.jpg")
        await f.scan()
        #expect(await f.takeFromEngine() == ["new.jpg whole"])
    }

    @Test func aPhotoFoundOfflineIsNotSentWholeAfterReconnecting() async throws {
        let f = try await PhotoFolder(optedIn: true)
        f.reopen()
        f.journal.url = nil
        try f.save("new.jpg")
        try f.save("note.md")
        await f.tick()
        f.journal.url = PhotoJournal.address
        await f.tick()
        await f.tick()

        #expect(f.journal.uploads.contains("note.md whole"))
        #expect(!f.journal.uploads.contains("new.jpg whole"))
        #expect(f.journal.photos == ["new.jpg"], "its details go for the journal to choose from")
    }

    @Test func photosWaitUntilTheJournalHasSaidWhatItTakes() async throws {
        let f = try await PhotoFolder(optedIn: true)
        f.reopen()
        f.journal.failsToList = true
        try f.save("new.jpg")
        await f.tick()
        await f.tick()
        await f.source.scanOlderPhotoHistory(id: f.id)
        #expect(f.journal.photos == [])
        #expect(f.journal.uploads == [])

        f.journal.failsToList = false
        await f.tick()
        await f.tick()
        #expect(f.journal.photos == ["new.jpg"])
    }

    @Test func turningChoicesOnWhileAnUploadIsPreparedStopsIt() async throws {
        let f = try await PhotoFolder()
        try f.save("new.jpg")
        await f.look()
        f.journal.takesFolderPhotos = true
        f.now += 400
        let bodies = f.journal.http.requestBodyData.count
        f.journal.onceRead = { [engine = f.engine, id = f.id] in
            _ = await engine.setPhotoPath(id: id, enabled: true)
        }
        await f.source.tick()

        #expect(f.journal.onceRead == nil)
        #expect(f.journal.uploads.last == "new.jpg details", "it goes again at once, without a wait")
        #expect(f.journal.http.requestBodyData.count == bodies + 1, "the first one never left")
    }

    @Test func anUploadWhoseReplyIsLostIsAFailedTryEvenIfChoicesChanged() async throws {
        let f = try await PhotoFolder()
        try f.save("new.jpg")
        try f.save("note.md")
        await f.look()
        f.journal.takesFolderPhotos = true
        f.now += 400
        f.journal.whileLosingReply = { [engine = f.engine, id = f.id] in
            _ = await engine.setPhotoPath(id: id, enabled: true)
        }
        await f.source.tick()
        #expect(f.journal.whileLosingReply == nil)
        #expect(f.journal.uploads == [], "it waits like any other failed try")
        await f.tick()
        #expect(f.journal.uploads.sorted() == ["new.jpg details", "note.md whole"])
    }

    @Test func confirmingAFolderBeforeTheJournalAnswersLeavesItsPhotosUnread() async throws {
        let f = try await PhotoFolder(optedIn: true)
        await f.engine.restartFirstSetup()
        try f.save("new.jpg")
        try f.save("note.md")
        f.now += 5
        #expect(await f.engine.confirmFolder(id: f.id, now: f.now))
        #expect(await f.takeFromEngine() == ["note.md whole"])
        #expect(f.reader.photosRead.isEmpty)
        await f.engine.setFolderPhotosCapabilityListed(false)
        await f.scan()
        #expect(await f.takeFromEngine() == ["new.jpg whole"])
    }

    @Test(arguments: [true, false])
    func anOlderPhotoGoesOnceALongerSpanIsChosenOffline(takesFolderPhotos: Bool) async throws {
        let f = try await PhotoFolder(optedIn: true)
        await f.engine.restartFirstSetup()
        try f.save("old.jpg", at: f.now.addingTimeInterval(-40 * 86_400))
        #expect(await f.engine.confirmFolder(id: f.id, now: f.now))
        await f.engine.setFolderPhotosCapabilityListed(true)
        await f.scan()
        #expect(await f.takeFromEngine() == [], "it is from before the days chosen")

        f.reopen()
        #expect(await f.engine.startWidening(id: f.id))
        _ = await f.engine.selectSpan(id: f.id, span: .allOfIt)
        #expect(await f.engine.confirmFolder(id: f.id, now: f.now))
        #expect(await f.takeFromEngine() == [])
        await f.engine.setFolderPhotosCapabilityListed(takesFolderPhotos)
        await f.scan()
        #expect(await f.takeFromEngine() == ["old.jpg \(takesFolderPhotos ? "details" : "whole")"])
    }

    @Test(arguments: [true, false])
    func aScreenshotThatCantBeOpenedIsLeftForTheNextLook(isNew: Bool) async throws {
        let f = try await PhotoFolder(optedIn: true)
        if !isNew {
            try f.saveScreenshot("shot.jpg")
            await f.scan()
            #expect(await f.takeFromEngine() == ["shot.jpg whole"])
        }
        try f.saveScreenshot("shot.jpg", picture: "another.jpg")
        try f.setReadable(false, "shot.jpg")
        await f.scan()
        #expect(await f.takeFromEngine() == [], "it isn't known to be a photo")
        try f.setReadable(true, "shot.jpg")
        await f.scan()
        #expect(await f.takeFromEngine() == ["shot.jpg whole"])
    }

    @Test func aScreenshotThatCantBeOpenedDuringSetupIsLeftForTheNextLook() async throws {
        let f = try await PhotoFolder(optedIn: true)
        try f.saveScreenshot("shot.jpg")
        try f.setReadable(false, "shot.jpg")
        await f.source.startWidening(id: f.id)
        #expect(await f.engine.confirmFolder(id: f.id, now: f.now))
        #expect(await f.takeFromEngine() == [])
        try f.setReadable(true, "shot.jpg")
        await f.scan()
        #expect(await f.takeFromEngine() == ["shot.jpg whole"])
    }

    @Test func aRenamedPhotoGoesOnlyAsNewOnceItsFolderIsSetUpAgain() async throws {
        let f = try await PhotoFolder(["a.jpg"], optedIn: true)
        try f.rename("a.jpg", "b.jpg")
        await f.scan()
        #expect(await f.waiting() == 1)
        await f.engine.restartFirstSetup()
        #expect(await f.engine.confirmFolder(id: f.id, now: f.now))
        #expect(await f.takeFromEngine() == [])
        await f.engine.setFolderPhotosCapabilityListed(false)
        await f.scan()
        #expect(await f.takeFromEngine() == ["b.jpg whole"])
    }

    @Test(arguments: [true, false])
    func aWaitingPhotoKeepsItsBytesUntilTheJournalAnswers(takesFolderPhotos: Bool) async throws {
        let f = try await PhotoFolder()
        try f.save("new.jpg")
        await f.scan()
        #expect(await f.engine.setPhotoPath(id: f.id, enabled: true))
        let read = f.reader.photosRead
        f.reopen()
        await f.scan()
        #expect(await f.takeFromEngine() == [])
        #expect(f.reader.photosRead == read)

        await f.engine.setFolderPhotosCapabilityListed(takesFolderPhotos)
        await f.scan()
        #expect(await f.takeFromEngine() == ["new.jpg \(takesFolderPhotos ? "details" : "whole")"])
    }

    @Test func anAnswerFromBeforeANewPairingIsNotUsed() async throws {
        let f = try await PhotoFolder(optedIn: true)
        f.reopen()
        f.journal.failsToAnswer = true
        await f.tick()
        #expect(f.source.snapshot.folderPhotosCapabilityListed == nil)

        f.journal.failsToAnswer = false
        f.journal.takesFolderPhotos = false
        f.journal.whileAnswering = { [source = f.source] in await source.restartFirstSetup() }
        await f.source.tick()
        #expect(f.source.snapshot.folderPhotosCapabilityListed == nil)
        f.journal.takesFolderPhotos = true
        await f.source.tick()
        #expect(f.source.snapshot.folderPhotosCapabilityListed == true)
    }

    // MARK: - Which photos were there first

    @Test(arguments: [true, false])
    func onlyPhotosThatArriveAfterOneWholeLookAreNew(isOnline: Bool) async throws {
        let f = try await PhotoFolder(["old.jpg"])
        try f.save("evicted.jpg")
        try f.save("missed.jpg", at: Date(timeIntervalSince1970: 4_000_000_000))
        f.reader.placeholders = ["evicted.jpg"]
        f.journal.takesFolderPhotos = true
        if isOnline {
            await f.source.setPhotoPath(id: f.id, enabled: true)
        } else {
            f.journal.url = nil
            await f.source.setPhotoPath(id: f.id, enabled: true)
        }
        await f.tick()
        #expect(try !f.owesInventory())
        try f.save("later.jpg")
        await f.tick()
        f.journal.url = PhotoJournal.address
        await f.tick()
        #expect(f.journal.photos == ["later.jpg"])

        // A renamed one is still the old one, and so it is after a restart and a new pairing.
        try f.rename("old.jpg", "renamed.jpg")
        f.reopen()
        await f.tick()
        await f.source.restartFirstSetup()
        #expect(await f.engine.confirmFolder(id: f.id, now: f.now))
        await f.tick()
        #expect(f.journal.photos == ["later.jpg"])
    }

    @Test func aPartialLookLeavesTheInventoryOwed() async throws {
        let f = try await PhotoFolder(["old.jpg"])
        try f.save("sub/missed.jpg")
        f.reader.change = { $0.miss("sub", isDenied: false) }
        await f.optIn()
        try f.save("during.jpg")
        await f.tick()
        #expect(try f.owesInventory())

        f.reopen()
        f.reader.change = nil
        await f.tick()
        #expect(try !f.owesInventory())
        try f.save("later.jpg")
        await f.tick()
        #expect(f.journal.photos == ["later.jpg"])
    }

    @Test func anEmptyMountPointIsNotAWholeLook() async throws {
        let f = try await PhotoFolder()
        try f.save("drive/old.jpg")
        f.reader.change = { $0.move("drive", toVolume: 99) }
        await f.look()
        try f.save("drive/missed.jpg")
        // Unplugged: its folder lists as empty, without an error.
        f.reader.change = { $0.files.removeAll { $0.relativePath.hasPrefix("drive/") } }
        await f.optIn()
        #expect(try f.owesInventory())

        f.reader.change = { $0.move("drive", toVolume: 99) }
        await f.tick()
        #expect(try !f.owesInventory())
        #expect(f.journal.photos == [])
    }

    @Test func olderPhotosCanBeChosenWhileTheInventoryIsOwed() async throws {
        let f = try await PhotoFolder()
        f.reader.change = { $0.miss("private", isDenied: true) }
        try f.save("private/one.jpg")
        await f.optIn()
        #expect(try f.owesInventory())
        #expect(f.summary?.hasHeldOutPhotoHistory == true)
        try f.save("two.jpg")
        await f.tick()
        #expect(f.journal.photos == [])

        await f.source.scanOlderPhotoHistory(id: f.id)
        #expect(f.journal.photos == ["two.jpg"])
        #expect(try !f.owesInventory())
        #expect(f.summary?.hasHeldOutPhotoHistory == false)
        try f.save("three.jpg")
        await f.tick()
        #expect(f.journal.photos == ["three.jpg", "two.jpg"])
    }

    @Test func aFolderFoundAgainKeepsWhatWasHeldOut() async throws {
        let f = try await PhotoFolder(["old.jpg"])
        await f.optIn()
        try f.save("later.jpg")
        await f.tick()
        try f.moveFolder(to: "Moved")
        #expect(await f.engine.repointFolder(id: f.id, newPath: f.folder.path))
        await f.tick()
        await f.tick()
        #expect(f.journal.photos == ["later.jpg"])
        #expect(f.journal.photoIDs["later.jpg"]?.count == 1)
    }

    @Test func offlineRenamesKeepOnlyTheOlderPhotosOut() async throws {
        let f = try await PhotoFolder(["a.jpg", "b.jpg", "edited.jpg", "gone.jpg"])
        await f.optIn()
        f.journal.url = nil
        try f.rename("b.jpg", "c.jpg")
        try f.rename("a.jpg", "b.jpg")
        try f.save("a.jpg")
        try f.rename("edited.jpg", "edited.jpg_original")
        try f.save("edited.jpg")
        try FileManager.default.removeItem(at: f.folder.appendingPathComponent("gone.jpg"))
        await f.tick()
        f.reopen()
        try f.rename("edited.jpg", "moved.jpg")
        try f.save("gone.jpg")
        f.journal.url = PhotoJournal.address
        await f.tick()
        await f.tick()
        #expect(f.journal.photos == ["a.jpg", "gone.jpg"])
    }

    @Test func aHeldOutNameStaysHeldOut() async throws {
        let f = try await PhotoFolder(["a.jpg", "b.jpg", "edited.jpg"])
        await f.optIn()
        // Two that trade names, and an editor that keeps the original beside its edit.
        try f.rename("a.jpg", "c.tmp")
        try f.rename("b.jpg", "a.jpg")
        try f.rename("c.tmp", "b.jpg")
        try f.rename("edited.jpg", "edited.jpg_original")
        try f.save("edited.jpg")
        try f.save("later.jpg")
        await f.tick()
        await f.tick()
        #expect(f.journal.photos == ["later.jpg"])
    }

    // MARK: - The saved photo state

    @Test func turningChoicesOffAndOnUsesNewPhotoIDs() async throws {
        let f = try await PhotoFolder(["old.jpg"])
        await f.optIn()
        try f.save("known.jpg")
        await f.tick()
        let earlier = try #require(f.journal.photoIDs["known.jpg"])
        await f.source.setPhotoPath(id: f.id, enabled: false)
        await f.tick()
        await f.optIn()
        try f.save("later.jpg")
        await f.tick()
        let later = try #require(f.journal.photoIDs["later.jpg"])
        #expect(later.isDisjoint(with: earlier))
    }

    @Test func optingInReportsAFailedSave() async throws {
        let f = try await PhotoFolder(["old.jpg"])
        // A file where the folder for photo state should be.
        try Data().write(to: f.photoState.deletingLastPathComponent())
        #expect(await !f.engine.setPhotoPath(id: f.id, enabled: true))
    }

    /// It can say so while its photos are looked at, or while it is told that choices are off.
    @Test(arguments: [false, true])
    func aJournalPairedBeforeCannotLetPhotosGoWhole(whileTurningOff: Bool) async throws {
        let f = try await PhotoFolder(optedIn: true)
        f.journal.whileRefusingPhotos = { [engine = f.engine, source = f.source, id = f.id] in
            await source.restartFirstSetup()
            if whileTurningOff { _ = await engine.setPhotoPath(id: id, enabled: true) }
        }
        if whileTurningOff {
            await f.source.setPhotoPath(id: f.id, enabled: false)
        } else {
            await f.tick()
        }
        #expect(f.journal.whileRefusingPhotos == nil)

        try f.save("new.jpg")
        try f.save("note.md")
        f.now += 5
        #expect(await f.engine.confirmFolder(id: f.id, now: f.now))
        #expect(await f.takeFromEngine() == ["note.md whole"])
        #expect(f.reader.photosRead.isEmpty)
    }

    enum LettingGo: CaseIterable { case photoChoicesOff, folderOff, remove }

    @Test(arguments: LettingGo.allCases)
    func aChoiceForTheJournalPairedBeforeIsNotSentAfterANewPairing(_ choice: LettingGo) async throws {
        let f = try await PhotoFolder(optedIn: true)
        f.journal.whileLookedUp = { [source = f.source] in await source.restartFirstSetup() }
        switch choice {
        case .photoChoicesOff: await f.source.setPhotoPath(id: f.id, enabled: false)
        case .folderOff: await f.source.turnOffFolder(id: f.id)
        case .remove: await f.source.removeFolder(id: f.id)
        }
        #expect(f.journal.whileLookedUp == nil)
        #expect(f.journal.turnOffs == 0)
    }

    @Test(arguments: [nil, "{not a state"])
    func lostPhotoStateBringsNothingInAsNew(contents: String?) async throws {
        let f = try await PhotoFolder(["old.jpg"])
        await f.optIn()
        try f.save("known.jpg")
        await f.tick()
        let earlier = try #require(f.journal.photoIDs["known.jpg"])

        try FileManager.default.removeItem(at: f.photoState)
        if let contents { try Data(contents.utf8).write(to: f.photoState) }
        f.reopen()
        f.journal.forget()
        try f.save("missed.jpg")
        await f.tick()
        await f.tick()
        #expect(f.journal.photos == [])
        #expect(f.summary?.hasHeldOutPhotoHistory == true)
        #expect(!f.journal.startsActivated, "the journal keeps its own choices")
        if let contents {
            #expect(try String(contentsOf: f.photoState.appendingPathExtension("unread"), encoding: .utf8) == contents)
        }

        try f.save("later.jpg")
        await f.tick()
        #expect(f.journal.photos == ["later.jpg"])
        #expect(f.journal.photoIDs["later.jpg"]?.isDisjoint(with: earlier) == true)
    }

    @Test func photoStateThatCannotBeReadForAMomentIsReadAgain() async throws {
        let f = try await PhotoFolder(["old.jpg"])
        await f.optIn()
        try f.save("known.jpg")
        await f.tick()
        let saved = try Data(contentsOf: f.photoState)

        try f.setPhotoState(readable: false)
        f.reopen()
        try f.save("later.jpg")
        await f.tick()
        #expect(f.journal.photos == ["known.jpg"])
        #expect(f.journal.uploads.last == "later.jpg details")
        #expect(!f.journal.uploads.contains("later.jpg whole"))
        try f.setPhotoState(readable: true)
        #expect(try Data(contentsOf: f.photoState) == saved)

        await f.tick()
        #expect(f.journal.photos == ["known.jpg", "later.jpg"])
        #expect(f.journal.photoIDs["known.jpg"]?.count == 1)
    }
}

/// A folder that is on, with its first files already in the journal, and a clock the test moves.
@MainActor
private final class PhotoFolder {
    let base: URL
    private(set) var folder: URL
    let reader = WatchedReader()
    let journal = PhotoJournal()
    private let clock = TestClock(Date(timeIntervalSince1970: 1_795_689_610))
    private(set) var engine: FolderSourceEngine
    private(set) var source: FolderSource
    private(set) var id = ""
    var now: Date {
        get { clock.now }
        set { clock.now = newValue }
    }

    private var state: URL { base.appendingPathComponent("state", isDirectory: true) }
    var photoState: URL { state.appendingPathComponent("photos/\(id).json") }

    /// `optedIn` starts the folder with photo choices on, for a journal that takes folder photos.
    init(_ names: [String] = [], optedIn: Bool = false) async throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("solstone-photo-choice-\(UUID().uuidString)", isDirectory: true)
        folder = base.appendingPathComponent("Pictures", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        (engine, source) = Self.open(base.appendingPathComponent("state", isDirectory: true), reader, journal, clock)
        journal.takesFolderPhotos = optedIn
        for name in names { try save(name) }
        await engine.setFolderPhotosCapabilityListed(optedIn)
        guard case .added(let added) = await engine.checkAndAddFolder(rawPath: folder.path, overlapContext: .init()) else {
            throw CocoaError(.fileNoSuchFile)
        }
        id = added
        _ = await engine.selectSpan(id: id, span: .fromToday)
        #expect(await engine.confirmFolder(id: id, now: now))
        await tick()
    }

    deinit { try? FileManager.default.removeItem(at: base) }

    private static func open(
        _ state: URL, _ reader: WatchedReader, _ journal: PhotoJournal, _ clock: TestClock
    ) -> (FolderSourceEngine, FolderSource) {
        let engine = FolderSourceEngine(directory: state, reader: reader, timeZone: { TimeZone(secondsFromGMT: 0)! })
        let source = FolderSource(
            engine: engine, reader: reader, transport: journal,
            ownerPaused: { false }, paired: { true }, syncPaused: { false },
            serverURL: { await journal.lookUp() }, now: { clock.now }, runsLoop: false
        )
        return (engine, source)
    }

    /// As after quitting and opening the app again.
    func reopen() { (engine, source) = Self.open(state, reader, journal, clock) }

    var summary: FolderSummary? { source.snapshot.folders.first }

    func save(_ name: String, at time: Date? = nil) throws {
        let url = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (name.hasSuffix(".jpg") ? Self.jpeg(name) : Data(name.utf8)).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: time ?? now], ofItemAtPath: url.path)
    }

    /// `picture` gives it the picture another name would have.
    func saveScreenshot(_ name: String, picture: String? = nil) throws {
        let url = folder.appendingPathComponent(name)
        try Self.jpeg(picture ?? name).write(to: url)
        let mark = try PropertyListSerialization.data(fromPropertyList: true, format: .binary, options: 0)
        let isMarked = mark.withUnsafeBytes {
            setxattr(url.path, ScreenshotMac.screenCaptureAttribute, $0.baseAddress, mark.count, 0, 0) == 0
        }
        #expect(isMarked)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: url.path)
    }

    func setReadable(_ isReadable: Bool, _ name: String) throws {
        let path = folder.appendingPathComponent(name).path
        try FileManager.default.setAttributes([.posixPermissions: isReadable ? 0o600 : 0], ofItemAtPath: path)
    }

    func rename(_ from: String, _ to: String) throws {
        try FileManager.default.moveItem(at: folder.appendingPathComponent(from), to: folder.appendingPathComponent(to))
    }

    func moveFolder(to name: String) throws {
        let new = base.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.moveItem(at: folder, to: new)
        folder = new
    }

    func setPhotoState(readable: Bool) throws {
        try FileManager.default.setAttributes([.posixPermissions: readable ? 0o600 : 0], ofItemAtPath: photoState.path)
    }

    /// Photo choices turned on in a folder that was already on.
    func optIn() async {
        journal.takesFolderPhotos = true
        now += 65
        await source.setPhotoPath(id: id, enabled: true)
        await tick()
    }

    func look() async {
        now += 5
        await source.tick()
    }

    /// One turn of the source's loop, with the current window closed.
    func tick() async {
        now += 310
        await source.tick()
    }

    @discardableResult
    func scan() async -> FolderSourceEngine.ScanOutcome {
        now += 5
        return await engine.scanAll(now: now)
    }

    /// What the engine has ready once the current window closes, taken as delivered.
    func takeFromEngine() async -> [String] {
        now += 310
        var sent: [String] = []
        while let upload = await engine.nextDelivery(now: now, ownerPaused: false) {
            sent += PhotoJournal.describe(upload)
            await engine.recordAnswer(.delivered(), for: upload, now: now)
        }
        return sent
    }

    func waiting() async -> Int? {
        await engine.snapshot(
            paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: now
        ).folders.first?.waiting
    }

    func owesInventory() throws -> Bool {
        let data = try Data(contentsOf: state.appendingPathComponent(FolderSourceEngine.ledgerFileName))
        let list = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let saved = try #require((list["folders"] as? [[String: Any]])?.first)
        #expect(saved["photoInventoryOwed"] as? Bool != false, "left out when it isn't owed")
        return saved["photoInventoryOwed"] != nil
    }

    /// A small picture, different for each name.
    private static func jpeg(_ name: String) throws -> Data {
        let shade = CGFloat(name.utf8.reduce(0) { $0 &* 31 &+ Int($1) } & 0xff) / 255
        let context = try #require(CGContext(
            data: nil, width: 40 + name.utf8.count, height: 30, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(red: shade, green: 0.5, blue: 0.2, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 30))
        let data = NSMutableData()
        let image = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(image, try #require(context.makeImage()), [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:07:14 10:00:00"],
        ] as CFDictionary)
        try #require(CGImageDestinationFinalize(image))
        return data as Data
    }
}

private extension FolderWalkResult {
    /// As when `folder` couldn't be listed.
    mutating func miss(_ folder: String, isDenied: Bool) {
        files.removeAll { $0.relativePath.hasPrefix(folder + "/") }
        unreachablePrefixes.append(folder)
        if isDenied {
            unreadableDirs += 1
            deniedDirs += 1
        }
        complete = false
    }

    mutating func move(_ folder: String, toVolume device: UInt64) {
        for index in files.indices where files[index].relativePath.hasPrefix(folder + "/") {
            files[index].device = device
        }
        volumes.insert(device)
    }
}

/// The real reader, with the photos it read and what a test changes about a listing.
private final class WatchedReader: FolderSystemReading, @unchecked Sendable {
    private let base = FolderSourceMacReader()
    private let lock = NSLock()
    private var _placeholders: Set<String> = []
    private var _change: (@Sendable (inout FolderWalkResult) -> Void)?
    private var _read: [String] = []

    var placeholders: Set<String> {
        get { lock.withLock { _placeholders } }
        set { lock.withLock { _placeholders = newValue } }
    }
    var change: (@Sendable (inout FolderWalkResult) -> Void)? {
        get { lock.withLock { _change } }
        set { lock.withLock { _change = newValue } }
    }
    /// Photos whose bytes were read or staged for the ordinary route.
    var photosRead: [String] { lock.withLock { _read } }

    private func isPlaceholder(_ path: String) -> Bool { placeholders.contains((path as NSString).lastPathComponent) }
    private func noteRead(_ path: String) {
        if path.hasSuffix(".jpg") { lock.withLock { _read.append((path as NSString).lastPathComponent) } }
    }

    func homePath() -> String { base.homePath() }
    func checkFolderAccess(path: String) -> FolderWalkResult.RootStatus { base.checkFolderAccess(path: path) }
    func isThirdPartyStoragePath(_ path: String) -> Bool { base.isThirdPartyStoragePath(path) }
    func cloudProvider(for path: String) -> FolderCloudProvider { .icloud }

    func walk(rootPath: String, bookmark: Data?) -> FolderWalkResult {
        var result = base.walk(rootPath: rootPath, bookmark: bookmark)
        for index in result.files.indices where isPlaceholder(result.files[index].absolutePath) {
            result.files[index].isPlaceholder = true
        }
        change?(&result)
        return result
    }

    func probeFile(path: String, rootPath: String, bookmark: Data?) -> FolderFileProbe? {
        var probe = base.probeFile(path: path, rootPath: rootPath, bookmark: bookmark)
        if isPlaceholder(path) { probe?.isDataless = true }
        return probe
    }

    func readMetadata(path: String, canonicalRoot: String, isImage: Bool) -> (isScreenshot: Bool, platform: FolderPlatformMetadata?) {
        base.readMetadata(path: path, canonicalRoot: canonicalRoot, isImage: isImage)
    }

    func canOpen(path: String, canonicalRoot: String) -> Bool { base.canOpen(path: path, canonicalRoot: canonicalRoot) }

    func readAndHash(path: String, canonicalRoot: String, expectedDevice: UInt64?, expectedInode: UInt64?, maxInlineBytes: Int?) -> FolderFileReadResult? {
        noteRead(path)
        return base.readAndHash(path: path, canonicalRoot: canonicalRoot, expectedDevice: nil, expectedInode: expectedInode, maxInlineBytes: maxInlineBytes)
    }

    func stageFile(sourcePath: String, canonicalRoot: String, destinationURL: URL, expectedSHA256: String?, imageConversion: FolderImageConversion, maxImagePixels: Int64, maxBytes: Int64) -> FolderStagedFileResult {
        noteRead(sourcePath)
        return base.stageFile(sourcePath: sourcePath, canonicalRoot: canonicalRoot, destinationURL: destinationURL, expectedSHA256: expectedSHA256, imageConversion: imageConversion, maxImagePixels: maxImagePixels, maxBytes: maxBytes)
    }

    func inspectPhotoHeader(path: String, sidecarPath: String?, sidecarState: PhotoSidecarPairingState, rootPath: String, bookmark: Data?) -> (outcome: FolderPhotoEdgeMetadataResult, bytesRead: UInt64) {
        base.inspectPhotoHeader(path: path, sidecarPath: sidecarPath, sidecarState: sidecarState, rootPath: rootPath, bookmark: bookmark)
    }
}

/// A journal that takes everything, and keeps what it was sent by each route.
@MainActor
private final class PhotoJournal: FolderSourceTransport {
    static let address = "http://journal.test"
    var url: String? = PhotoJournal.address
    var takesFolderPhotos = false
    var failsToAnswer = false
    var failsToList = false
    var whileAnswering: (() async -> Void)?
    /// Runs once a file for an upload has been read.
    var onceRead: (() async -> Void)?
    /// Runs once an upload has arrived whose reply is then lost.
    var whileLosingReply: (() async -> Void)?
    /// Runs while the journal answers a call about photos by saying it doesn't take them.
    var whileRefusingPhotos: (() async -> Void)?
    private(set) var uploads: [String] = []
    private(set) var photoIDs: [String: Set<String>] = [:]
    private(set) var startsActivated = false
    private(set) var turnOffs = 0
    /// Runs while its address is looked up.
    var whileLookedUp: (() async -> Void)?
    let http = ObserverURLProtocolStore()
    private let live: FolderLiveTransport

    init() {
        http.registerRoute(matching: { _ in true }, body: #"{"status":"ok"}"#)
        live = FolderLiveTransport(journal: UploadClient(sessionConfiguration: observerURLProtocolConfiguration(store: http)))
    }

    var photos: [String] { photoIDs.keys.sorted() }

    func lookUp() async -> String? {
        let found = url
        if let work = whileLookedUp {
            whileLookedUp = nil
            await work()
        }
        return found
    }

    func forget() {
        photoIDs = [:]
        startsActivated = false
    }

    static func describe(_ upload: FolderSegmentUpload) -> [String] {
        upload.items.map { "\($0.path) \($0.sourcePath != nil ? "whole" : "details")" }
    }

    func capabilities(serverURL: String) async throws -> [String] {
        if failsToAnswer { throw URLError(.timedOut) }
        let answer = [FolderSourceWireConstants.capability] + (takesFolderPhotos ? ["folder_photos"] : [])
        if let work = whileAnswering {
            whileAnswering = nil
            await work()
        }
        return answer
    }

    func fetchFacets(serverURL: String) async throws -> [FolderFacet] { [] }
    func fetchSupported(serverURL: String) async throws -> FolderSupportedList {
        if failsToList { throw URLError(.timedOut) }
        return .defaults
    }
    func fetchEstimate(serverURL: String, request: FolderEstimateRequest) async throws -> FolderBackfillEstimate {
        throw URLError(.unsupportedURL)
    }

    func sendSegment(
        _ upload: FolderSegmentUpload, reader: any FolderSystemReading, supported: FolderSupportedList,
        serverURL: String, isCurrent: @Sendable () async -> Bool
    ) async -> FolderDeliveryAnswer {
        let watched = reader as? WatchedReader
        let read = watched?.photosRead.count
        let answer = await live.sendSegment(upload, reader: reader, supported: supported, serverURL: serverURL) {
            if watched?.photosRead.count != read { await self.runOnceRead() }
            return await isCurrent()
        }
        if let work = whileLosingReply {
            whileLosingReply = nil
            await work()
            return .retry
        }
        if answer == .delivered() { uploads += Self.describe(upload) }
        return answer
    }

    private func runOnceRead() async {
        guard let work = onceRead else { return }
        onceRead = nil
        await work()
    }

    private func refusesPhotos() async -> Bool {
        guard let work = whileRefusingPhotos else { return false }
        whileRefusingPhotos = nil
        await work()
        return true
    }

    private func keep(_ candidates: [FolderPhotoCandidate]) {
        for photo in candidates { photoIDs[photo.relativePath, default: []].insert(photo.candidateID) }
    }

    private func status(_ folderID: String) -> PhotoCollectionStatus {
        PhotoCollectionStatus(
            collection: .folder(deviceCID: "made-up-device", folderID: folderID),
            state: "on", substate: "steady", upgradeState: .sharedPhotoPathActive, counts: PhotoCollectionCounts()
        )
    }

    func postFolderPhotoScanStart(_ request: FolderPhotoScanStartRequest, serverURL: String) async -> FolderPhotoHTTPResult<FolderPhotoScanStartResponse> {
        startsActivated = startsActivated || request.activate
        return .ok(FolderPhotoScanStartResponse(ok: true, collection: status(request.folderID).collection))
    }

    func postFolderPhotoScanBatch(_ request: FolderPhotoScanBatchRequest, serverURL: String) async -> FolderPhotoHTTPResult<FolderPhotoScanBatchResponse> {
        keep(request.candidates)
        return .ok(FolderPhotoScanBatchResponse(ok: true, accepted: request.candidates.count))
    }

    func postFolderPhotoScanFinish(_ request: FolderPhotoScanFinishRequest, serverURL: String) async -> FolderPhotoHTTPResult<FolderPhotoScanFinishResponse> {
        .ok(FolderPhotoScanFinishResponse(ok: true, selectionRevision: "1", status: status(request.folderID)))
    }

    func postFolderPhotoScanChanges(_ request: FolderPhotoScanChangesRequest, serverURL: String) async -> FolderPhotoHTTPResult<FolderPhotoScanChangesResponse> {
        keep(request.addedOrUpdated)
        return .ok(FolderPhotoScanChangesResponse(ok: true, selectionRevision: "2", status: status(request.folderID)))
    }

    func postFolderPhotoConfigure(_ request: FolderPhotoConfigureRequest, serverURL: String) async -> FolderPhotoHTTPResult<PhotoCollectionStatus> {
        if request.turnOff { turnOffs += 1 }
        return await refusesPhotos() ? .folderPhotosDisabled : .ok(status(request.folderID))
    }

    func fetchFolderPhotoWanted(folderID: String, limit: Int, serverURL: String) async -> FolderPhotoHTTPResult<FolderPhotoWantedResponse> {
        .ok(FolderPhotoWantedResponse(collection: status(folderID).collection, wanted: []))
    }

    func fetchFolderPhotoStatus(folderID: String, serverURL: String) async -> FolderPhotoHTTPResult<FolderPhotoStatusResponse> {
        await refusesPhotos() ? .folderPhotosDisabled : .ok(FolderPhotoStatusResponse(ok: true, status: status(folderID)))
    }
}
