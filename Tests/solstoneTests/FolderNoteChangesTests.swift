// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CryptoKit
import Foundation
import MacTestSupport
import Testing
@testable import solstone

/// What a folder says about a file that changes more than once before it is sent.
@MainActor
@Suite("Folder note changes")
struct FolderNoteChangesTests {

    // MARK: - Renames

    @Test func aNoteRenamedAndEditedBeforeTheNextLookSendsItsNewText() async throws {
        let f = try await NoteFolder("one")
        try await f.save("plain.md", "same")
        await f.take()

        let reads = f.reader.reads.count
        try f.rename("a.md", "b.md")
        try f.rename("plain.md", "moved.md")
        try await f.save("b.md", "one, two")
        #expect(f.reader.reads.count - reads == 1, "only the edited note is read")
        f.reopen()
        await f.look()
        f.nextWindow()

        let upload = try #require(await f.next())
        let lines = try await activityLines(of: upload, reader: f.reader)
        #expect(lines.count == 2)
        #expect(lines[0]["event"] as? String == "renamed")
        #expect(lines[0]["previous_path"] as? String == "a.md")
        #expect(lines[0]["path"] as? String == "b.md")
        #expect(lines[0]["content_hash"] as? String == sha256("one, two"))
        #expect(lines[0]["part"] as? String == "c_01.md")
        #expect(lines[1]["previous_path"] as? String == "plain.md")
        #expect(lines[1]["part"] == nil, "a plain rename carries no text")
        await f.engine.recordAnswer(.delivered(), for: upload, now: f.now)

        f.reopen()
        await f.look()
        #expect(await f.take() == [])
        try await f.save("b.md", "three")
        #expect(await f.take() == ["edited b.md: three"])
    }

    @Test func aWaitingEditGoesWithTheNoteWhenItIsRenamed() async throws {
        let f = try await NoteFolder("one")
        try await f.save("a.md", "two")
        f.nextWindow()
        // Renamed after the look but before the send: the edit waits for the next look.
        try f.rename("a.md", "b.md")
        #expect(await f.next() == nil)
        await f.look()
        #expect(await f.take() == ["renamed a.md -> b.md: two"])

        // The same for a note that hasn't gone at all yet.
        try await f.save("n.md", "new")
        try f.rename("n.md", "m.md")
        try await f.save("m.md", "newer")
        #expect(await f.take() == ["added m.md: newer"])
    }

    @Test func aRenameAndALaterEditBothReachTheJournal() async throws {
        let f = try await NoteFolder("one")
        try f.rename("a.md", "b.md")
        await f.look()
        try await f.save("b.md", "two")
        #expect(await f.take() == ["renamed a.md -> b.md: two"])

        // An edit in a later window goes after the rename.
        try f.rename("b.md", "a.md")
        await f.look()
        f.nextWindow()
        try await f.save("a.md", "three")
        #expect(await f.take() == ["renamed b.md -> a.md", "edited a.md: three"])

        // Taking the edit back leaves the rename.
        try f.rename("a.md", "c.md")
        await f.look()
        try await f.save("c.md", "four")
        try await f.save("c.md", "three")
        #expect(await f.take() == ["renamed a.md -> c.md"])
    }

    @Test func whatHappensAtTheOldNameStaysInOrderWithARename() async throws {
        // Something new at the old name, then an edit at the new one.
        let f = try await NoteFolder("one")
        try f.rename("a.md", "b.md")
        await f.look()
        try await f.save("a.md", "new")
        f.nextWindow()
        try await f.save("b.md", "two")
        #expect(await f.take() == ["renamed a.md -> b.md", "added a.md: new", "edited b.md: two"])

        // Renamed away and back: only new text is news.
        try f.rename("b.md", "c.md")
        await f.look()
        try f.rename("c.md", "b.md")
        await f.look()
        #expect(await f.take() == [])

        // Renamed, then gone before that went: the journal knows the old name.
        try f.rename("b.md", "c.md")
        await f.look()
        try f.remove("c.md")
        await f.look()
        #expect(await f.take() == ["removed b.md"])

        // Gone, back and renamed before any of it went.
        try f.remove("a.md")
        await f.look()
        try await f.save("a.md", "back")
        try f.rename("a.md", "d.md")
        await f.look()
        #expect(await f.take() == ["removed a.md", "added d.md: back"])

    }

    @Test(arguments: [false, true])
    func aNewNoteRenamedOntoANameJustLeftEndsThere(inALaterWindow: Bool) async throws {
        let f = try await NoteFolder("one")
        try await f.save("n.md", "new")
        if inALaterWindow { f.nextWindow() }
        try f.remove("a.md")
        await f.look()
        try f.rename("n.md", "a.md")
        await f.look()
        #expect(await f.take() == ["removed a.md", "added a.md: new"])

        let g = try await NoteFolder("one")
        try await g.save("n.md", "new")
        try await g.save("a.md", "one, edited")
        try g.rename("a.md", "aside.md")
        await g.look()
        try g.rename("n.md", "a.md")
        await g.look()
        #expect(await g.take() == ["renamed a.md -> aside.md: one, edited", "added a.md: new"])
    }

    @Test func aDeletedNoteStaysDeletedWhateverHadItsNameSince() async throws {
        let f = try await NoteFolder("one")
        try f.remove("a.md")
        await f.look()
        try await f.save("a.md", "new")
        try await f.save("a.md", "new, edited")
        try f.remove("a.md")
        await f.look()
        #expect(await f.take() == ["removed a.md"])

        // Another note's edit and undo at that name.
        let g = try await NoteFolder("one")
        try await g.save("c.md", "three")
        await g.take()
        try g.remove("c.md")
        await g.look()
        try g.rename("a.md", "c.md")
        await g.look()
        try await g.save("c.md", "one, edited")
        try await g.save("c.md", "one")
        #expect(await g.take() == ["removed c.md", "renamed a.md -> c.md"])
    }

    @Test(arguments: [false, true])
    func aNoteRenamedThenDeletedIsRemovedWhenAnotherHasItsOldName(olderCopy: Bool) async throws {
        let f = try await NoteFolder("one")
        let saved = f.now
        try f.rename("a.md", "b.md")
        await f.look()
        try f.remove("b.md")
        try await f.save("a.md", "other", at: olderCopy ? saved : nil)
        if olderCopy {
            #expect(await f.take() == ["removed a.md", "added a.md: other"])
        } else {
            try f.remove("a.md")
            await f.look()
            #expect(await f.take() == ["removed a.md"])
        }

        // Other kinds have no such order, so theirs is left out while the name is in use.
        try await f.save("x.zip", "zip")
        await f.take()
        try f.rename("x.zip", "y.zip")
        await f.look()
        try f.remove("y.zip")
        try await f.save("x.zip", "another zip")
        #expect(await f.take() == ["added x.zip"])
    }

    @Test func twoNotesThatSwapNamesBothKeepTheirText() async throws {
        let f = try await NoteFolder("one")
        try await f.save("c.md", "three")
        await f.take()
        for (from, to) in [("a.md", "tmp.md"), ("c.md", "a.md"), ("tmp.md", "c.md")] {
            try f.rename(from, to)
            await f.look()
        }
        try await f.save("c.md", "one, edited")
        try await f.save("a.md", "three, edited")
        #expect(await f.take() == [
            "renamed a.md -> c.md",
            "renamed c.md -> a.md: three, edited",
            "edited c.md: one, edited",
        ])
    }

    @Test(arguments: [true, false])
    func aNoteRenamedOntoADeletedOneGoesAfterThatRemoval(editedFirst: Bool) async throws {
        let f = try await NoteFolder("one")
        try await f.save("c.md", "three")
        await f.take()
        try f.rename("a.md", "b.md")
        await f.look()
        if editedFirst { try await f.save("b.md", "one, edited") }
        try await f.save("n.md", "new")
        try f.remove("c.md")
        await f.look()
        f.nextWindow()
        try f.rename("b.md", "c.md")
        await f.look()
        if !editedFirst { try await f.save("c.md", "one, edited") }
        #expect(await f.take() == [
            "renamed a.md -> c.md",
            "added n.md: new",
            "removed c.md",
            "edited c.md: one, edited",
        ])

        // The same for a note the journal hasn't had.
        try await f.save("m.md", "never sent")
        try f.remove("n.md")
        await f.look()
        try f.rename("m.md", "n.md")
        await f.look()
        #expect(await f.take() == ["removed n.md", "added n.md: never sent"])
    }

    @Test func aNewNoteAtTheOldNameWaitsForARenameThatIsLeftOut() async throws {
        let f = try await NoteFolder("one")
        try f.rename("a.md", "b.md")
        try await f.save("b.md", "two")
        try await f.save("a.md", "new")
        try await f.save("other.md", "other")
        f.nextWindow()
        let aside = f.base.appendingPathComponent("aside.md")
        try FileManager.default.moveItem(at: f.url("b.md"), to: aside)
        let upload = try #require(await f.next())
        #expect(f.lines(upload) == ["added other.md: other"])
        await f.engine.recordAnswer(.delivered(), for: upload, now: f.now)
        try FileManager.default.moveItem(at: aside, to: f.url("b.md"))
        #expect(await f.take() == ["renamed a.md -> b.md: two", "added a.md: new"])

        // An older removal that has to try again holds the two after it.
        try f.remove("b.md")
        await f.look()
        f.nextWindow()
        let removal = try #require(await f.next())
        await f.engine.recordAnswer(.retry, for: removal, now: f.now)
        try f.rename("a.md", "b.md")
        await f.look()
        try await f.save("a.md", "newer")
        #expect(await f.next() == nil)
        #expect(await f.take() == ["removed b.md", "renamed a.md -> b.md", "added a.md: newer"])
    }

    @Test func aRenamedNoteStillBeingWrittenIsNotARemoval() async throws {
        let f = try await NoteFolder("one")
        try f.rename("a.md", "b.md")
        try f.write("b.md", "two", at: f.now)
        await f.engine.scanAll(now: f.now)
        await f.look()
        #expect(await f.take() == ["renamed a.md -> b.md: two"])
    }

    @Test func aDetailsOnlyFileRenamedAndEditedKeepsItsRename() async throws {
        let f = try await NoteFolder("one")
        try await f.save("a.zip", "zip")
        await f.take()
        try f.rename("a.zip", "b.zip")
        try await f.save("b.zip", "zip, longer")
        #expect(await f.take() == ["edited b.zip", "renamed a.zip -> b.zip"])
    }

    @Test func aCloudOnlyNoteRenamedAndEditedElsewhereIsRenamedWithoutBeingRead() async throws {
        let f = try await NoteFolder("one")
        let reads = f.reader.reads.count
        try f.rename("a.md", "b.md")
        f.reader.setPlaceholders(["b.md"])
        try await f.save("b.md", "one, two")
        #expect(await f.take() == ["renamed a.md -> b.md"])
        #expect(f.reader.reads.count == reads)

        f.reader.setPlaceholders([])
        await f.look()
        #expect(await f.take() == ["edited b.md: one, two"])
    }

    // MARK: - Documents

    @Test func aDeliveredDocumentRenamedAndEditedKeepsItsOneHourWait() async throws {
        let f = try await NoteFolder("one")
        try await f.save("draft.pdf", "%PDF-1.4 v1")
        await f.take()
        try f.rename("draft.pdf", "final.pdf")
        try await f.save("final.pdf", "%PDF-1.4 v2")
        #expect(await f.take() == ["renamed draft.pdf -> final.pdf"])
        f.now += 3_600
        await f.look()
        #expect(await f.take() == ["revised final.pdf: \(sha256("%PDF-1.4 v2"))"])

        // A revision already waiting follows its document.
        try await f.save("final.pdf", "%PDF-1.4 v3")
        f.now += 3_900
        await f.look()
        try f.rename("final.pdf", "sent.pdf")
        await f.look()
        #expect(await f.take() == [
            "renamed final.pdf -> sent.pdf",
            "revised sent.pdf: \(sha256("%PDF-1.4 v3"))",
        ])

        // An edit taken back before it went is not a revision.
        try await f.save("sent.pdf", "%PDF-1.4 v4")
        try await f.save("sent.pdf", "%PDF-1.4 v3")
        f.now += 3_900
        await f.look()
        #expect(await f.take() == [])
    }

    // MARK: - Order and time

    @Test func anEditUndoneInALaterWindowEndsOnTheRestoredText() async throws {
        let f = try await NoteFolder("A")
        // Undone in the same window: nothing to say.
        try await f.save("a.md", "B")
        try await f.save("a.md", "A")
        #expect(await f.take() == [])

        try await f.save("a.md", "B")
        f.nextWindow()
        try await f.save("a.md", "A")
        try await f.save("other.md", "newest")
        f.reopen()
        f.nextWindow()

        // The edit has to try again: its undo waits with it, others go on.
        let newest = try #require(await f.next())
        #expect(f.lines(newest) == ["added other.md: newest"])
        await f.engine.recordAnswer(.delivered(), for: newest, now: f.now)
        let edit = try #require(await f.next())
        #expect(f.lines(edit) == ["edited a.md: B"])
        await f.engine.recordAnswer(.retry, for: edit, now: f.now)
        #expect(await f.next() == nil)

        #expect(await f.take() == ["edited a.md: B", "edited a.md: A"])
        f.reopen()
        await f.look()
        #expect(await f.take() == [])
    }

    @Test func aNoteInAWindowThatKeepsFailingGoesOnItsOwnInOrder() async throws {
        let f = try await NoteFolder("A")
        try await f.save("a.md", "B")
        try await f.save("bad.pdf", "%PDF-1.4")
        f.nextWindow()
        try await f.save("a.md", "A")
        f.nextWindow()
        for step in [30.0, 120, 600, 1_800] {
            let both = try #require(await f.next())
            #expect(both.items.count == 2)
            await f.engine.recordAnswer(.retry, for: both, now: f.now)
            #expect(await f.next() == nil, "the undo waits")
            f.now += step
        }
        for text in ["B", "A"] {
            let alone = try #require(await f.next())
            #expect(f.lines(alone) == ["edited a.md: \(text)"])
            await f.engine.recordAnswer(.delivered(), for: alone, now: f.now)
        }

        // Never ahead of an older change that shares a name with it.
        try f.rename("a.md", "b.md")
        await f.look()
        try await f.save("a.md", "new")
        try await f.save("worse.pdf", "%PDF-1.4")
        f.nextWindow()
        for step in [30.0, 120, 600, 1_800] {
            let all = try #require(await f.next())
            #expect(all.items.count == 3)
            await f.engine.recordAnswer(.retry, for: all, now: f.now)
            f.now += step
        }
        try f.rename("b.md", "c.md")
        try await f.save("a.md", "newer")
        for line in ["renamed a.md -> c.md", "added a.md: new"] {
            let alone = try #require(await f.next())
            #expect(f.lines(alone) == [line])
            await f.engine.recordAnswer(.delivered(), for: alone, now: f.now)
        }
    }

    @Test func aNewNoteIsntHeldByAFailingWindowTwoChangesBack() async throws {
        let f = try await NoteFolder("one")
        try await f.save("c.md", "three")
        await f.take()
        try await f.save("bad.pdf", "%PDF-1.4")
        try f.remove("c.md")
        await f.look()
        try f.rename("a.md", "c.md")
        await f.look()
        f.nextWindow()
        try await f.save("a.md", "new")
        f.nextWindow()
        for step in [30.0, 120, 600, 1_800] {
            let all = try #require(await f.next())
            #expect(all.items.count == 3)
            await f.engine.recordAnswer(.retry, for: all, now: f.now)
            f.now += step
        }
        var names: [String] = []
        while let upload = await f.next() {
            names += upload.items.map(\.path)
            let isBad = upload.items.contains { $0.path == "bad.pdf" }
            await f.engine.recordAnswer(isBad ? .retry : .delivered(), for: upload, now: f.now)
        }
        #expect(names == ["c.md", "c.md", "a.md", "bad.pdf"])
    }

    @Test func aWaitingNoteThatMovesJustBeforeASendLeavesEachNameItsOwnText() async throws {
        let f = try await NoteFolder("one")
        try await f.save("n.md", "new")
        f.nextWindow()
        try await f.save("n.md", "new, edited")
        try f.rename("n.md", "moved.md")
        #expect(await f.next() == nil)
        try f.rename("a.md", "n.md")
        await f.look()
        #expect(await f.take() == [
            "added moved.md: new, edited",
            "removed a.md",
            "added n.md: new",
            "added n.md: one",
        ])
    }

    @Test func anOlderCopyPutBackIsNewerThanWhatTheJournalHas() async throws {
        let f = try await NoteFolder("A")
        let first = f.now - 60
        try await f.save("a.md", "B")
        await f.take()
        let second = f.now - 300
        for (text, time) in [("A", first), ("B", second)] {
            // A list saved by an earlier version has no time for the last change.
            if text == "A" {
                try f.editList { folder in
                    var files = try #require(folder["files"] as? [String: [String: Any]])
                    files["a.md"]?["lastNoteMs"] = nil
                    folder["files"] = files
                }
            }
            let before = f.now
            try await f.save("a.md", text, at: time)
            f.nextWindow()
            let upload = try #require(await f.next())
            #expect(f.lines(upload) == ["edited a.md: \(text)"])
            let stamp = ObsidianStamp(milliseconds: Int64((before + 5).timeIntervalSince1970 * 1000), timeZone: NoteFolder.zone)
            #expect(upload.items.first?.at == stamp.rfc3339)
            #expect(upload.segment == stamp.window.segment)
            await f.engine.recordAnswer(.delivered(), for: upload, now: f.now)
        }

        // Moved out and back with its own time, before its removal has gone.
        let aside = f.base.appendingPathComponent("aside.md")
        try FileManager.default.moveItem(at: f.url("a.md"), to: aside)
        await f.look()
        try FileManager.default.moveItem(at: aside, to: f.url("a.md"))
        await f.look()
        #expect(await f.take() == ["removed a.md", "added a.md: B"])
    }

    @Test func aRestoredCopyWithAnOlderFileTimeGoesAfterTheEditItUndoes() async throws {
        let f = try await NoteFolder("A")
        let saved = f.now
        f.nextWindow()
        try await f.save("a.md", "B")
        f.nextWindow()
        try await f.save("a.md", "A", at: saved)
        #expect(await f.take() == ["edited a.md: B", "edited a.md: A"])
    }

    @Test func aNoteDeletedAndPutBackEndsInTheJournal() async throws {
        let f = try await NoteFolder("A")
        try f.remove("a.md")
        await f.look()
        f.nextWindow()
        try await f.save("a.md", "A")
        #expect(await f.take() == ["removed a.md", "added a.md: A"])
    }

    @Test func aChangeSentWithoutAnAnswerIsFollowedNotRewritten() async throws {
        // The journal may have an edit undone since, so its text goes again.
        let f = try await NoteFolder("A")
        try await f.save("a.md", "B")
        var later = f.now + 1
        f.nextWindow()
        await f.engine.recordAnswer(.retry, for: try #require(await f.next()), now: f.now)
        try await f.save("a.md", "A", at: later)
        #expect(await f.take() == ["edited a.md: A"])

        // The same when the note is renamed before either has gone again.
        try await f.save("a.md", "B")
        f.nextWindow()
        await f.engine.recordAnswer(.retry, for: try #require(await f.next()), now: f.now)
        try await f.save("a.md", "A")
        try f.rename("a.md", "b.md")
        await f.look()
        #expect(await f.take() == ["renamed a.md -> b.md: A"])

        // A later edit doesn't go into a rename that was sent.
        try f.rename("b.md", "c.md")
        try await f.save("c.md", "B")
        later = f.now + 1
        f.nextWindow()
        await f.engine.recordAnswer(.retry, for: try #require(await f.next()), now: f.now)
        try await f.save("c.md", "C", at: later)
        #expect(await f.take() == ["renamed b.md -> c.md: B", "edited c.md: C"])
    }

    // MARK: - Lists saved by an earlier version

    @Test(arguments: ["a.md", "c.md"])
    func aRenameAnEarlierVersionLeftBehindHoldsNothing(renamedAgainTo last: String) async throws {
        let f = try await NoteFolder("one")
        try f.rename("a.md", "b.md")
        await f.look()
        var left: [String: Any] = [:]
        try f.editList { left = try #require((folderPending($0)).first) }
        try f.rename("b.md", last)
        await f.look()
        // It wrote each rename as its own line, the first at a name no file has any more.
        try f.editList { folder in
            var again = left
            again["id"] = "again"
            again["relPath"] = last
            again["previousPath"] = "b.md"
            again["eventMs"] = try #require(left["eventMs"] as? Int) + 5_000
            folder["pending"] = [left, again]
        }

        f.nextWindow()
        try await f.save(last, "two")
        #expect(await f.take() == ["renamed b.md -> \(last)", "edited \(last): two"])
        try f.remove(last)
        await f.look()
        #expect(await f.take() == ["removed \(last)"])
        try f.editList { #expect(folderPending($0).isEmpty) }
    }

    @Test func aNewerNoteAnEarlierVersionSentFirstSurvivesTheOldOnesRemoval() async throws {
        let f = try await NoteFolder("one")
        try f.rename("a.md", "b.md")
        await f.look()
        f.nextWindow()
        try await f.save("a.md", "new")
        try f.editList { folder in
            var files = try #require(folder["files"] as? [String: [String: Any]])
            files["a.md"]?["deliveredToJournal"] = true
            folder["files"] = files
            folder["pending"] = folderPending(folder).filter { $0["verb"] as? String == "renamed" }
        }
        try f.remove("b.md")
        await f.look()
        #expect(await f.take() == [])
    }

    // MARK: - A look during an upload

    enum DuringUpload: CaseIterable { case undone, renamed, removed, edited }

    @Test(arguments: DuringUpload.allCases)
    func aChangeSeenDuringAnUploadStillGoesAfterItsAnswer(_ change: DuringUpload) async throws {
        let f = try await NoteFolder("A")
        let journal = ScriptedJournal()
        let source = FolderSource(
            engine: f.engine, reader: f.reader, transport: journal, ownerPaused: { false },
            paired: { true }, syncPaused: { false }, serverURL: { "http://localhost" },
            now: { [clock = f.clock] in clock.now }, runsLoop: false
        )
        let saved = f.now
        let name = change == .undone ? "a.md" : "n.md"
        try await f.save(name, "B")
        f.nextWindow()
        journal.whileSending = {
            switch change {
            case .undone: try f.write("a.md", "A", at: saved + 2)
            case .renamed: try f.rename("n.md", "m.md")
            case .removed: try f.remove("n.md")
            case .edited: try f.write("n.md", "C", at: saved + 2)
            }
            await source.retryScan()
        }
        await source.tick()
        for _ in 0..<2 {
            f.nextWindow()
            await source.tick()
        }
        let sent = journal.uploads.flatMap { f.lines($0) }
        switch change {
        case .undone: #expect(sent == ["edited a.md: B", "edited a.md: A"])
        case .renamed: #expect(sent == ["added n.md: B", "renamed n.md -> m.md"])
        case .removed: #expect(sent == ["added n.md: B", "removed n.md"])
        case .edited: #expect(sent == ["added n.md: B", "edited n.md: C"])
        }
    }

    // MARK: - A new pairing

    @Test(arguments: [false, true])
    func aNewlyPairedJournalGetsANoteWhoseRenameWasWaiting(sentBeforeSetup: Bool) async throws {
        let f = try await NoteFolder("one")
        try f.rename("a.md", "b.md")
        await f.look()
        await f.engine.restartFirstSetup()
        if sentBeforeSetup { #expect(await f.take() == ["renamed a.md -> b.md"]) }
        await confirmToday(f)
        #expect(await f.take() == ["added b.md: one"])
    }

    @Test func importProgressFinishesWhenAWaitingNoteIsRenamed() async throws {
        let f = try await NoteFolder("one")
        try f.write("old.md", "old", at: f.now - 86_400)
        await f.engine.restartFirstSetup()
        #expect(await f.engine.selectSpan(id: f.id, span: .allOfIt))
        #expect(await f.engine.confirmFolder(id: f.id, now: f.now))
        #expect(await f.importTotal() == 2)
        try f.rename("old.md", "new.md")
        await f.look()
        #expect(await f.importTotal() == 2)
        #expect(await f.take() == ["added a.md: one", "added new.md: old"])
        #expect(await f.importTotal() == nil)
    }

    /// A document edited at 23:50 and still in its one-hour wait when a new pairing starts setup again.
    private func pairedAgain(paused: Bool = false) async throws -> (f: NoteFolder, midnight: Date) {
        let f = try await NoteFolder("one")
        try await f.save("report.pdf", "%PDF-1.4 v1")
        await f.take()
        let midnight = Date(timeIntervalSince1970: 1_795_737_600)
        f.now = midnight - 600
        try await f.save("report.pdf", "%PDF-1.4 v2")
        if paused { #expect(await f.engine.pauseFolder(id: f.id)) }
        await f.engine.restartFirstSetup()
        return (f, midnight)
    }

    private func confirmToday(_ f: NoteFolder) async {
        #expect(await f.engine.selectSpan(id: f.id, span: .fromToday))
        #expect(await f.engine.confirmFolder(id: f.id, now: f.now))
        await f.look()
    }

    @Test(arguments: [20.0, 70.0])
    func aDocumentEditInItsWaitSurvivesANewPairing(confirmedAfterMinutes minutes: Double) async throws {
        let (f, midnight) = try await pairedAgain()
        let revision = "revised report.pdf: \(sha256("%PDF-1.4 v2"))"
        try f.write("yesterday.pdf", "%PDF-1.4 new", at: midnight - 60)
        try f.write("today.md", "today", at: midnight + 60)
        f.reopen()

        f.now = midnight + minutes * 60
        await f.engine.scanAll(now: f.now)
        var sent = await f.take()
        #expect(sent == (minutes > 50 ? [revision] : []), "nothing newly found goes before setup is confirmed")
        _ = await f.engine.selectSpan(id: f.id, span: .fromToday)
        let preview = try #require(await f.engine.computePreview(id: f.id, now: f.now))
        #expect(preview.estimateItems.map(\.path) == ["today.md"])

        await confirmToday(f)
        sent += await f.take()
        f.now = midnight + 7_200
        await f.look()
        sent += await f.take()
        #expect(sent.sorted() == ["added today.md: today", revision])
    }

    @Test(arguments: [10.0, 55.0])
    func anEditDuringSetupReplacesTheWaitItStartedFrom(confirmedAfterMinutes minutes: Double) async throws {
        let (f, midnight) = try await pairedAgain()
        try f.write("report.pdf", "%PDF-1.4 v3", at: midnight - 120)
        f.now = midnight + minutes * 60
        await f.engine.scanAll(now: f.now)
        #expect(await f.next() == nil)
        await confirmToday(f)
        #expect(await f.next() == nil)
        f.now = midnight + 3_600
        await f.look()
        #expect(await f.take() == ["revised report.pdf: \(sha256("%PDF-1.4 v3"))"])
        f.now += 7_200
        await f.look()
        #expect(await f.take() == [])
    }

    @Test func aPausedFolderHoldsADocumentEditThroughANewPairing() async throws {
        let (f, midnight) = try await pairedAgain(paused: true)
        f.now = midnight + 4_200
        await f.engine.scanAll(now: f.now)
        #expect(await f.take() == [])
        await confirmToday(f)
        #expect(await f.take() == [])
        #expect(await f.engine.resumeFolder(id: f.id))
        #expect(await f.take() == ["revised report.pdf: \(sha256("%PDF-1.4 v2"))"])
    }

    @Test func aDocumentEditTheOwnerDroppedDoesNotFollowANewPairing() async throws {
        // Turned off during setup, then on again from today.
        let (off, midnight) = try await pairedAgain()
        #expect(await off.engine.turnOffFolder(id: off.id))
        #expect(await off.engine.turnOnFolder(id: off.id))
        off.now = midnight + 4_200
        await off.engine.scanAll(now: off.now)
        await confirmToday(off)
        #expect(await off.take() == [])

        // Documents no longer wanted.
        let (unwanted, _) = try await pairedAgain()
        #expect(await unwanted.engine.updateKinds(id: unwanted.id, kinds: FolderKinds(documents: false, other: false)))
        unwanted.now = midnight + 4_200
        await unwanted.engine.scanAll(now: unwanted.now)
        #expect(await unwanted.take() == [])
        await confirmToday(unwanted)
        #expect(await unwanted.take() == [])
    }

    // MARK: - Helpers

    private func sha256(_ text: String) -> String { NoteFolder.sha256(text) }

    private func folderPending(_ folder: [String: Any]) -> [[String: Any]] {
        folder["pending"] as? [[String: Any]] ?? []
    }

    /// The activity lines an upload sends, as the journal gets them.
    private func activityLines(of upload: FolderSegmentUpload, reader: CountingReader) async throws -> [[String: Any]] {
        let store = ObserverURLProtocolStore()
        store.enqueue(statusCode: 200, body: #"{"status":"ok"}"#)
        let client = UploadClient(sessionConfiguration: observerURLProtocolConfiguration(store: store))
        let answer = await FolderLiveTransport(journal: client).sendSegment(
            upload, reader: reader, supported: .defaults, serverURL: "http://journal.test", isCurrent: { true }
        )
        #expect(answer == .delivered())
        let body = String(decoding: try #require(store.requestBodyData.first ?? nil), as: UTF8.self)
        return try body.split(whereSeparator: \.isNewline)
            .filter { $0.hasPrefix("{") && $0.contains("\"event\"") }
            .map { try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]) }
    }
}

/// A folder that is on, with `text` in `a.md` already in the journal, and a clock the test moves.
@MainActor
private final class NoteFolder {
    let base: URL
    let folder: URL
    static let zone = TimeZone(secondsFromGMT: 0)!
    let reader = CountingReader()
    private(set) var engine: FolderSourceEngine
    private(set) var id = ""
    let clock = TestClock(Date(timeIntervalSince1970: 1_795_689_610))
    var now: Date {
        get { clock.now }
        set { clock.now = newValue }
    }

    private var state: URL { base.appendingPathComponent("state", isDirectory: true) }

    init(_ text: String) async throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("solstone-note-changes-\(UUID().uuidString)", isDirectory: true)
        folder = base.appendingPathComponent("Notes", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        engine = FolderSourceEngine(directory: base.appendingPathComponent("state", isDirectory: true), reader: reader, timeZone: { [zone = Self.zone] in zone })
        guard case .added(let added) = await engine.checkAndAddFolder(rawPath: folder.path, overlapContext: .init()) else {
            throw CocoaError(.fileNoSuchFile)
        }
        id = added
        _ = await engine.selectSpan(id: id, span: .fromToday)
        #expect(await engine.confirmFolder(id: id, now: now))
        try await save("a.md", text)
        #expect(await take() == ["added a.md: \(text)"])
    }

    deinit { try? FileManager.default.removeItem(at: base) }

    func url(_ name: String) -> URL { folder.appendingPathComponent(name) }

    /// Written in place, as a file keeps its identity through an ordinary save.
    func write(_ name: String, _ text: String, at time: Date) throws {
        try Data(text.utf8).write(to: url(name))
        try FileManager.default.setAttributes([.modificationDate: time], ofItemAtPath: url(name).path)
    }

    /// Save a file now, then look once it has settled.
    func save(_ name: String, _ text: String, at time: Date? = nil) async throws {
        try write(name, text, at: time ?? now)
        await look()
    }

    func rename(_ from: String, _ to: String) throws {
        try FileManager.default.moveItem(at: url(from), to: url(to))
    }

    func remove(_ name: String) throws { try FileManager.default.removeItem(at: url(name)) }

    func look() async {
        now += 5
        await engine.scanAll(now: now)
    }

    func nextWindow() { now += 310 }

    func next() async -> FolderSegmentUpload? { await engine.nextDelivery(now: now, ownerPaused: false) }

    /// Everything that goes once the current window closes, in order.
    @discardableResult
    func take() async -> [String] {
        nextWindow()
        var sent: [String] = []
        while let upload = await next() {
            sent += lines(upload)
            await engine.recordAnswer(.delivered(), for: upload, now: now)
        }
        return sent
    }

    func lines(_ upload: FolderSegmentUpload) -> [String] {
        upload.items.map { item in
            let name = item.previousPath.map { "\($0) -> \(item.path)" } ?? item.path
            let content = item.inlineNoteData.map { String(decoding: $0, as: UTF8.self) } ?? item.expectedSHA256
            return "\(item.verb.rawValue) \(name)" + (content.map { ": \($0)" } ?? "")
        }
    }

    /// How many files the folder's import line counts, while it shows one.
    func importTotal() async -> Int? {
        await engine.snapshot(
            paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: now
        ).folders.first?.backfillTotal
    }

    func reopen() {
        engine = FolderSourceEngine(directory: state, reader: reader, timeZone: { [zone = Self.zone] in zone })
    }

    /// Changes the saved list into one an earlier version could have left.
    func editList(_ change: (inout [String: Any]) throws -> Void) throws {
        let url = state.appendingPathComponent(FolderSourceEngine.ledgerFileName)
        var list = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var folders = try #require(list["folders"] as? [[String: Any]])
        try change(&folders[0])
        list["folders"] = folders
        try JSONSerialization.data(withJSONObject: list).write(to: url)
        reopen()
    }

    static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// The real reader, with the reads it did and any file the test calls cloud-only.
private final class CountingReader: FolderSystemReading, @unchecked Sendable {
    private let base = FolderSourceMacReader()
    private let lock = NSLock()
    private var placeholders: Set<String> = []
    private var readPaths: [String] = []

    var reads: [String] { lock.withLock { readPaths } }
    func setPlaceholders(_ names: Set<String>) { lock.withLock { placeholders = names } }
    private func isPlaceholder(_ path: String) -> Bool {
        lock.withLock { placeholders.contains((path as NSString).lastPathComponent) }
    }

    func homePath() -> String { base.homePath() }
    func checkFolderAccess(path: String) -> FolderWalkResult.RootStatus { base.checkFolderAccess(path: path) }
    func isThirdPartyStoragePath(_ path: String) -> Bool { base.isThirdPartyStoragePath(path) }

    func walk(rootPath: String, bookmark: Data?) -> FolderWalkResult {
        var result = base.walk(rootPath: rootPath, bookmark: bookmark)
        for index in result.files.indices where isPlaceholder(result.files[index].absolutePath) {
            result.files[index].isPlaceholder = true
        }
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

    func readAndHash(path: String, canonicalRoot: String, expectedDevice: UInt64?, expectedInode: UInt64?, maxInlineBytes: Int?) -> FolderFileReadResult? {
        lock.withLock { readPaths.append(path) }
        return base.readAndHash(path: path, canonicalRoot: canonicalRoot, expectedDevice: expectedDevice, expectedInode: expectedInode, maxInlineBytes: maxInlineBytes)
    }

    func stageFile(sourcePath: String, canonicalRoot: String, destinationURL: URL, expectedSHA256: String?, imageConversion: FolderImageConversion, maxImagePixels: Int64, maxBytes: Int64) -> FolderStagedFileResult {
        base.stageFile(sourcePath: sourcePath, canonicalRoot: canonicalRoot, destinationURL: destinationURL, expectedSHA256: expectedSHA256, imageConversion: imageConversion, maxImagePixels: maxImagePixels, maxBytes: maxBytes)
    }
}

/// A journal that takes everything, with one thing to do while its first upload is on the way.
@MainActor
private final class ScriptedJournal: FolderSourceTransport {
    var uploads: [FolderSegmentUpload] = []
    var whileSending: (() async throws -> Void)?

    func capabilities(serverURL: String) async throws -> [String] { [FolderSourceWireConstants.capability] }
    func fetchFacets(serverURL: String) async throws -> [FolderFacet] { [] }
    func fetchSupported(serverURL: String) async throws -> FolderSupportedList { .defaults }
    func fetchEstimate(serverURL: String, request: FolderEstimateRequest) async throws -> FolderBackfillEstimate {
        throw URLError(.unsupportedURL)
    }

    func sendSegment(
        _ upload: FolderSegmentUpload, reader: any FolderSystemReading, supported: FolderSupportedList,
        serverURL: String, isCurrent: @Sendable () async -> Bool
    ) async -> FolderDeliveryAnswer {
        guard await isCurrent() else { return .retry }
        uploads.append(upload)
        if let work = whileSending {
            whileSending = nil
            do { try await work() } catch { Issue.record(error) }
        }
        return .delivered()
    }
}
