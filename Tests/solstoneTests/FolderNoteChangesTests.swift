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

    @Test func emptyConfirmationAndSettlingSurviveRestart() async throws {
        let partial = FolderInventory().recording(["held"], deferred: [], files: [String: Int](), now: 10, complete: false)
        #expect(partial.sight("unknown", modified: 1, now: 20).alreadyThere == nil)
        #expect(partial.sight("held", modified: 1, now: 20).alreadyThere == true)
        let f = try await NoteFolder("", empty: true)
        f.reopen()
        let start = f.now
        try f.write("fresh.md", "fresh", at: start)
        await f.engine.scanAll(now: start)
        f.reopen()
        f.nextWindow()
        await f.look()
        let upload = try #require(await f.next())
        let item = try #require(upload.items.first)
        #expect(item.alreadyThere == false)
        #expect(item.at == ObsidianStamp(milliseconds: Int64(start.timeIntervalSince1970 * 1000), timeZone: NoteFolder.zone).rfc3339)
    }

    @Test func wideningKeepsAnExclusionSeparateFromAnArrival() async throws {
        let f = try await NoteFolder("", empty: true)
        let old = f.now.addingTimeInterval(-864000)
        try f.write("there.md", "before", at: old)
        #expect(await f.engine.confirmFolder(id: f.id, now: f.now))
        try f.write("copy.md", "after", at: old)
        #expect(await f.engine.startWidening(id: f.id))
        #expect(await f.engine.selectSpan(id: f.id, span: .allOfIt))
        #expect(await f.engine.confirmFolder(id: f.id, now: f.now))
        let items = await f.takeUploads().flatMap(\.items)
        #expect(items.first { $0.path == "there.md" }?.alreadyThere == true)
        #expect(items.first { $0.path == "copy.md" }?.alreadyThere == false)
    }

    @Test func aReceiptOnlyAcknowledgesTheBytesThatWent() async throws {
        let f = try await NoteFolder("one")
        try f.write("wait.pdf", "%PDF-1.4", at: f.now)
        try f.write("other.md", "other", at: f.now)
        await f.look()
        f.nextWindow()
        let upload = try #require(await f.next())
        #expect(upload.items.count == 2)
        f.reopen()
        try await f.save("wait.pdf", "%PDF-1.4 changed")
        await f.engine.recordAnswer(.delivered(), for: upload, now: f.now)
        await f.engine.recordAnswer(.invalid, for: upload, now: f.now)
        #expect(await f.takeUploads().flatMap(\.items).map(\.path) == ["wait.pdf"])
    }

    @Test func arrivalFollowsAWaitingNoteAndDocument() async throws {
        let f = try await NoteFolder("one")
        let old = f.now.addingTimeInterval(-864000)
        try f.write("copy.md", "text", at: old)
        try f.write("copy.pdf", "%PDF-1.4 one", at: old)
        await f.look()
        let first = ObsidianStamp(milliseconds: Int64(f.now.timeIntervalSince1970 * 1000), timeZone: NoteFolder.zone)
        try f.rename("copy.md", "moved.md")
        try await f.save("copy.pdf", "%PDF-1.4 second", at: old.addingTimeInterval(5))
        let items = await f.takeUploads().flatMap(\.items)
        #expect(items.count == 2)
        for name in ["moved.md", "copy.pdf"] {
            let item = try #require(items.first { $0.path == name })
            #expect(item.alreadyThere == false)
            #expect(item.at == first.rfc3339)
        }
    }

    @Test func onlyFilesAbsentAtAnEarlierLookArrived() async throws {
        let f = try await NoteFolder("one")
        let old = f.now.addingTimeInterval(-864000)
        try f.write(".cloud.md.icloud", "stub", at: old)
        await f.look()
        f.reopen()
        try f.remove(".cloud.md.icloud")
        try f.write("cloud.md", "cloud", at: old)
        try f.write("copy.md", "copy", at: old)
        f.now += 10
        let fresh = f.now
        try f.write("fresh.md", "fresh", at: fresh)
        f.now += 86400
        await f.look()
        let seen = f.now
        f.nextWindow()

        var lines: [String: [String: Any]] = [:]
        while let upload = await f.next() {
            for line in try await activityLines(of: upload, from: f) {
                lines[try #require(line["path"] as? String)] = line
            }
            await f.engine.recordAnswer(.delivered(), for: upload, now: f.now)
        }
        func stamp(_ date: Date) -> String {
            ObsidianStamp(milliseconds: Int64(date.timeIntervalSince1970 * 1000), timeZone: NoteFolder.zone).rfc3339
        }
        #expect(lines["cloud.md"]?["already_there"] as? Bool == true)
        #expect(lines["cloud.md"]?["at"] as? String == stamp(old))
        #expect(lines["copy.md"]?["already_there"] as? Bool == false)
        #expect(lines["copy.md"]?["at"] as? String == stamp(seen))
        #expect(lines["copy.md"]?["modified_at"] as? String == stamp(old))
        #expect(lines["fresh.md"]?["already_there"] as? Bool == false)
        #expect(lines["fresh.md"]?["at"] as? String == stamp(fresh))

        try f.editList { $0["inventory"] = nil }
        try await f.save("unknown.md", "unknown", at: old)
        f.nextWindow()
        let upload = try #require(await f.next())
        let line = try #require(try await activityLines(of: upload, from: f).first)
        #expect(line["already_there"] == nil)
        #expect(line["at"] as? String == stamp(old))
    }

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
        let lines = try await activityLines(of: upload, from: f)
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

    @Test func aRenamedNoteThatIsOnlyInICloudHoldsNothing() async throws {
        let f = try await NoteFolder("one")
        try f.rename("a.md", "b.md")
        try await f.save("b.md", "two")
        try await f.save("a.md", "new")
        f.reader.setPlaceholders(["b.md"])
        #expect(await f.take() == ["renamed a.md -> b.md: two", "added a.md: new"])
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

    @Test func noteEditsCompareLinesAndKeepTheFullText() async throws {
        let cases = [
            ("", "\n", true),
            ("a", "", true),
            ("a", "a\n", false),
            ("a\n", "a\n\n", true),
            ("a\nb\n", "a\r\nb\r\n", false),
            ("a\n", "a\r", false),
            ("café\n", "cafe\u{301}\r\n", false),
            ("café\n", "cafe\u{301}!\r\n", true),
            (String(repeating: "x\n", count: 501), String(repeating: "y\n", count: 501), true)
        ]
        for (before, after, changed) in cases {
            let f = try await NoteFolder(before)
            try await f.save("a.md", after)
            let items = await f.takeUploads().flatMap(\.items)
            if changed {
                #expect(items.count == 1)
                #expect(items.first?.inlineNoteData == Data(after.utf8))
            } else {
                #expect(items.isEmpty)
            }
        }
    }

    @Test func onlyASameWindowUndoCanDropEquivalentLines() async throws {
        let f = try await NoteFolder("café\n")
        let restored = "cafe\u{301}\r\n"
        f.startWindow()
        try await f.save("a.md", "B")
        try await f.save("a.md", restored)
        #expect(await f.take() == [])

        try await f.save("a.md", "B")
        f.nextWindow()
        try await f.save("a.md", restored)
        f.reopen()
        let items = await f.takeUploads().flatMap(\.items)
        #expect(items.map(\.inlineNoteData) == [Data("B".utf8), Data(restored.utf8)])
    }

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
        // The new name and removal are both seen on this look.
        let received = await f.take()
        #expect(received == [
            "removed a.md",
            "added moved.md: new, edited",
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

    // MARK: - A note that is a document for a while

    @Test func aNoteThatWasADocumentForAWhileHoldsNothing() async throws {
        // Undone within the hour it waits as a document.
        let f = try await NoteFolder("one")
        try await f.save("a.md", longDocument)
        #expect(try f.savedKind("a.md") == "documents")
        #expect(await f.take() == [])
        try await f.save("a.md", "one")
        f.now += 3_700
        await f.look()
        #expect(await f.take() == [])
        #expect(try folderPending(f.saved()).isEmpty)

        // Never sent, and cut short in a later window.
        try await f.save("draft.md", longDocument)
        try await f.save("beside.md", "beside")
        f.nextWindow()
        try await f.save("draft.md", "short")
        #expect(await f.take().sorted() == ["added beside.md: beside", "added draft.md: short"])
        #expect(try folderPending(f.saved()).isEmpty)

    }

    /// Earlier versions marked it with the kind its file had by then.
    @Test(arguments: ["documents", "notes"])
    func aDocumentAnEarlierVersionLeftWaitingHoldsNothing(kind: String) async throws {
        let f = try await NoteFolder("one")
        try await f.save("beside.md", "beside")
        await f.take()
        try await f.save("c.md", longDocument)
        try await f.save("beside.md", "beside, edited")
        var left = try folderPending(f.saved())
        let index = try #require(left.firstIndex { $0["relPath"] as? String == "c.md" })
        left[index]["kind"] = kind
        #expect(left[index]["contentHash"] as? String == sha256(longDocument))
        #expect(left[index]["inlineNoteText"] == nil)
        f.nextWindow()
        try await f.save("c.md", "short")
        try f.editList { folder in
            var files = try #require(folder["files"] as? [String: [String: Any]])
            files["c.md"]?["pendingRevisionSaveMs"] = left[index]["eventMs"]
            folder["files"] = files
            folder["pending"] = left + folderPending(folder).filter { $0["relPath"] as? String == "c.md" }
        }
        #expect(await f.take().sorted() == ["added c.md: short", "edited beside.md: beside, edited"])
        f.now += 3_700
        await f.look()
        #expect(await f.take() == [])
        #expect(try folderPending(f.saved()).isEmpty)
    }

    @Test func undoingADocumentTheJournalMayHaveSendsTheNote() async throws {
        let f = try await NoteFolder("one")
        try await f.save("a.md", longDocument)
        f.now += 3_700
        await f.look()
        #expect(await f.take() == ["revised a.md: \(sha256(longDocument))"])
        try await f.save("a.md", "one")
        #expect(await f.take() == ["edited a.md: one"])

        // Sent without an answer, then undone twice in one window.
        try await f.save("a.md", longDocument)
        f.now += 3_700
        await f.look()
        await f.engine.recordAnswer(.retry, for: try #require(await f.next()), now: f.now)
        f.startWindow()
        for text in ["one", "two", "one"] { try await f.save("a.md", text) }
        #expect(await f.take() == ["edited a.md: one"])
    }

    @Test(arguments: [false, true])
    func aDocumentGoesAfterTheNoteItWas(renamed: Bool) async throws {
        let f = try await NoteFolder("one")
        try await f.save("a.md", "two")
        if !renamed { f.startWindow() }
        try await f.save("a.md", longDocument)
        if renamed {
            try f.rename("a.md", "b.md")
            await f.look()
            #expect(try folderPending(f.saved()).map { $0["kind"] as? String } == ["notes"])
        }
        // Nothing goes until the document's hour is over too.
        f.now += 3_700
        await f.look()
        #expect(await f.take() == (renamed
            ? ["renamed a.md -> b.md: two", "revised b.md: \(sha256(longDocument))"]
            : ["edited a.md: two", "revised a.md: \(sha256(longDocument))"]))
    }

    @Test func aDocumentIsNotHeldByAFailingWindowItsNoteIsIn() async throws {
        let f = try await NoteFolder("one")
        try await f.save("a.md", "two")
        try await f.save("bad.pdf", "%PDF-1.4")
        f.startWindow()
        try await f.save("a.md", longDocument)
        f.now += 3_700
        await f.look()
        for step in [30.0, 120, 600, 1_800] {
            let both = try #require(await f.next())
            #expect(both.items.map(\.path) == ["a.md", "bad.pdf"])
            await f.engine.recordAnswer(.retry, for: both, now: f.now)
            f.now += step
        }
        for line in ["edited a.md: two", "revised a.md: \(sha256(longDocument))"] {
            let alone = try #require(await f.next())
            #expect(f.lines(alone) == [line])
            await f.engine.recordAnswer(.delivered(), for: alone, now: f.now)
        }
    }

    @Test func aNewNoteGoesAfterTheRemovalOfADocumentWithItsName() async throws {
        let f = try await NoteFolder("one")
        try await f.save("a.md", longDocument)
        f.now += 3_700
        await f.look()
        await f.take()
        try f.remove("a.md")
        await f.look()
        f.nextWindow()
        try await f.save("a.md", "new")
        #expect(await f.take() == ["removed a.md", "added a.md: new"])
    }

    @Test func aNoteDeletedOnceItIsADocumentLeavesTheJournal() async throws {
        let f = try await NoteFolder("one")
        try f.rename("a.md", "b.md")
        await f.look()
        try await f.save("b.md", longDocument)
        // Something new has its old name, and is gone too before it's sent.
        try f.remove("b.md")
        try await f.save("a.md", "new")
        try f.remove("a.md")
        await f.look()
        #expect(await f.take() == ["removed a.md"])
    }

    @Test(arguments: [false, true])
    func aNewNoteGoesAfterTheRemovalOfAnyFileWithItsName(isOlderCopy: Bool) async throws {
        let f = try await NoteFolder("one")
        let saved = f.now
        try f.write("b.md", notText, at: saved)
        await f.look()
        #expect(await f.take() == ["added b.md"])
        try f.remove("b.md")
        await f.look()
        f.nextWindow()
        try await f.save("b.md", "new", at: isOlderCopy ? saved : f.now)
        #expect(await f.take() == ["removed b.md", "added b.md: new"])
    }

    @Test func aRenamedDocumentCutDownToANoteGoesAfterItsRename() async throws {
        let f = try await NoteFolder("one")
        try await f.save("draft.md", longDocument)
        await f.take()
        try f.rename("draft.md", "final.md")
        await f.look()
        f.nextWindow()
        try await f.save("final.md", "short")
        f.nextWindow()
        // Only the first upload goes before the note is deleted.
        let first = try #require(await f.next())
        #expect(f.lines(first) == ["renamed draft.md -> final.md"])
        await f.engine.recordAnswer(await f.send(first), for: first, now: f.now)
        try f.remove("final.md")
        await f.look()
        #expect(await f.take() == ["removed final.md"])
    }

    // MARK: - A file whose bytes have changed

    @Test(arguments: [false, true])
    func anEditedPictureGoesAsItIsNow(wasSent: Bool) async throws {
        let f = try await NoteFolder("one")
        if wasSent {
            try await f.save("photo.jpg", "first")
            await f.take()
        }
        try await f.save("photo.jpg", "second")
        try await f.save("beside.md", "beside")
        f.nextWindow()
        try await f.save("photo.jpg", "third, cropped")
        let verb = wasSent ? "edited" : "added"
        #expect(await f.take().sorted() == ["added beside.md: beside", "\(verb) photo.jpg: \(sha256("third, cropped"))"].sorted())
        #expect(try folderPending(f.saved()).isEmpty)

        // Undone in a later window.
        try await f.save("photo.jpg", "fourth")
        try await f.save("beside.md", "beside, edited")
        f.nextWindow()
        try await f.save("photo.jpg", "third, cropped")
        #expect(await f.take() == ["edited beside.md: beside, edited"])
        #expect(try folderPending(f.saved()).isEmpty)
    }

    @Test(arguments: [(false, true), (true, true), (false, false)])
    func aDocumentThatIsNoLongerTextHoldsNothing(wasSent: Bool, takesOtherFiles: Bool) async throws {
        let f = try await NoteFolder("one")
        var kinds = FolderKinds.allOn
        kinds.other = takesOtherFiles
        _ = await f.engine.updateKinds(id: f.id, kinds: kinds)
        try await f.save("essay.md", longDocument)
        if wasSent {
            await f.take()
            try await f.save("essay.md", longDocument + " more")
            f.now += 3_700
            await f.look()
        }
        try await f.save("beside.md", "beside")
        f.nextWindow()
        try f.write("essay.md", notText, at: f.now)
        await f.look()
        let details = takesOtherFiles ? ["edited essay.md"] : []
        #expect(await f.take() == details + ["added beside.md: beside"])
        #expect(try folderPending(f.saved()).isEmpty)

        // Text again for a while, but not until its hour is over.
        try await f.save("essay.md", longDocument)
        f.nextWindow()
        try f.write("essay.md", notText + Data([0xff]), at: f.now)
        await f.look()
        f.now += 3_700
        await f.look()
        #expect(await f.take() == details)
        #expect(try folderPending(f.saved()).isEmpty)
    }

    @Test(arguments: [false, true])
    func aLongNoteCutShortAndUndoneStillGoesWhenNotesAreOff(wasSent: Bool) async throws {
        let f = try await NoteFolder("one")
        await f.takeOnlyLongNotes()
        var essay = longDocument
        var saved = f.now
        try await f.save("essay.md", essay)
        if wasSent {
            await f.take()
            essay += "more\n"
            saved = f.now
            try await f.save("essay.md", essay)
            f.now += 3_700
            await f.look()
        }
        try await f.save("essay.md", "short")
        #expect(try folderPending(f.saved()).isEmpty)

        // The undo gives it its old time back too.
        try await f.save("essay.md", essay, at: saved)
        f.now += 3_700
        await f.look()
        #expect(await f.take() == ["\(wasSent ? "revised" : "added") essay.md: \(sha256(essay))"])
    }

    @Test func aLongNoteCutShortElsewhereIsDownloadedOnlyOnce() async throws {
        let f = try await NoteFolder("one")
        await f.takeOnlyLongNotes()
        #expect(await f.engine.setDownloadsFromCloud(id: f.id, on: true))
        try await f.save("essay.md", longDocument)
        f.reader.setPlaceholders(["essay.md"])
        try f.write("essay.md", "short", at: f.now)
        f.now += 5
        let target = try #require(await f.engine.scanAll(now: f.now).fetchTargets.first)
        #expect(target.relPath == "essay.md")
        #expect(await f.engine.recordCloudFetched(
            folderID: f.id, expectedRootPath: target.rootPath, relPath: target.relPath, absPath: target.absPath,
            bookmark: nil, sizeBytes: 5, modifiedMs: Int64(f.now.timeIntervalSince1970 * 1_000)
        ))

        f.reader.setPlaceholders([])
        await f.look()
        #expect(try folderPending(f.saved()).isEmpty)
        f.reader.setPlaceholders(["essay.md"])
        f.now += 5
        #expect(await f.engine.scanAll(now: f.now).fetchTargets.isEmpty)
    }

    @Test func aFileReplacedUnderItsNameStillGoes() async throws {
        let f = try await NoteFolder("one")
        try await f.save("a.md", "two")
        try await f.save("report.pdf", "%PDF-1.4 v1")
        f.nextWindow()
        // Saved as new files, so neither is the one its change was queued for.
        try f.remove("a.md")
        try f.remove("report.pdf")
        try f.write("a.md", "three", at: f.now)
        try await f.save("report.pdf", "%PDF-1.4 v2")
        #expect(await f.take().sorted() == [
            "added report.pdf: \(sha256("%PDF-1.4 v2"))", "edited a.md: three", "edited a.md: two",
        ])
    }

    // MARK: - A note put back

    enum Left: CaseIterable { case removed, renamedWithText, removedAsADocument }

    @Test(arguments: Left.allCases, [false, true])
    func aNotePutBackWithItsOldTimeIsANewChange(after left: Left, turnedOffAndOn: Bool) async throws {
        let f = try await NoteFolder("one")
        if left == .removedAsADocument {
            try await f.save("a.md", longDocument)
            f.now += 3_700
            await f.look()
            await f.take()
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: f.url("a.md").path)
        let saved = try #require(attributes[.modificationDate] as? Date)
        if left == .renamedWithText {
            try f.rename("a.md", "b.md")
            try await f.save("b.md", "one, edited")
        } else {
            try f.remove("a.md")
            await f.look()
        }
        #expect(await f.take().count == 1)

        if turnedOffAndOn {
            #expect(await f.engine.turnOffFolder(id: f.id))
            #expect(await f.engine.turnOnFolder(id: f.id))
        }
        f.reopen()
        let before = f.now
        try f.write("a.md", "one", at: saved)
        if turnedOffAndOn {
            _ = await f.engine.selectSpan(id: f.id, span: .allOfIt)
            #expect(await f.engine.confirmFolder(id: f.id, now: f.now))
        }
        await f.look()
        let back = try #require(folderPending(f.saved()).first { $0["relPath"] as? String == "a.md" })
        #expect(try #require(back["eventMs"] as? Int) >= Int(before.timeIntervalSince1970 * 1000))
        #expect(await f.take() == ["added a.md: one"])
        #expect((try f.saved()["leftNames"] as? [String: Int])?["a.md"] == nil)
    }

    @Test func onlyTheNewestNamesLeftAreKept() async throws {
        let f = try await NoteFolder("one")
        try f.editList { folder in
            folder["leftNames"] = Dictionary(uniqueKeysWithValues: (1...10_000).map { ("old \($0).md", $0) })
        }
        try f.remove("a.md")
        await f.look()
        await f.take()
        let names = try #require(f.saved()["leftNames"] as? [String: Int])
        #expect(names.count == 10_000)
        #expect(names["a.md"] != nil && names["old 1.md"] == nil && names["old 2.md"] != nil)
        await f.engine.restartFirstSetup()
        #expect(try f.saved()["leftNames"] == nil, "a new journal hasn't seen any of them")
    }

    @Test func onlyNamesANoteCanHaveAreRemembered() async throws {
        let f = try await NoteFolder("one")
        try await f.save("report.pdf", "%PDF-1.4")
        try await f.save("b.TXT", "two")
        await f.take()
        for name in ["a.md", "b.TXT", "report.pdf"] { try f.remove(name) }
        await f.look()
        await f.take()
        let names = try #require(f.saved()["leftNames"] as? [String: Int])
        #expect(names.keys.sorted() == ["a.md", "b.TXT"])
    }

    // MARK: - Lists saved by an earlier version

    @Test(arguments: [false, true])
    func aDocumentAnEarlierVersionRenamedAndEditedAtOnceStillGoes(cutShort: Bool) async throws {
        let text = cutShort ? "short" : longDocument + " more"
        let f = try await NoteFolder("one")
        try await f.save("draft.md", longDocument)
        try await f.save("beside.md", "beside")
        try f.rename("draft.md", "final.md")
        await f.look()
        try f.write("final.md", text, at: f.now)
        try f.editList { folder in
            // It kept the first bytes' hash with the new size and time.
            var files = try #require(folder["files"] as? [String: [String: Any]])
            files["final.md"]?["sizeBytes"] = text.utf8.count
            files["final.md"]?["modifiedMs"] = Int(f.now.timeIntervalSince1970 * 1_000)
            folder["files"] = files
            // A change to a file that has since gone was left too.
            var pending = folderPending(folder)
            var gone = try #require(pending.first { $0["relPath"] as? String == "final.md" })
            gone.merge(["id": "gone", "relPath": "gone.md"]) { $1 }
            pending.append(gone)
            folder["pending"] = pending
        }
        await f.look()
        let content = cutShort ? text : sha256(text)
        #expect(await f.take().sorted() == ["added beside.md: beside", "added final.md: \(content)"])
        #expect(try folderPending(f.saved()).isEmpty)
    }

    @Test(arguments: ["sizeBytes", "eventMs", "contentHash", "isRevision"])
    func aWaitingFileIsReadAgainOnceOnlyIfItsChangeMayBeForOtherBytes(differing field: String) async throws {
        let f = try await NoteFolder("one")
        try await f.save("report.pdf", "%PDF-1.4")
        try await f.save("photo.jpg", "picture")
        func readsAtTheNextLook() async -> Int {
            let before = f.reader.reads.count
            await f.look()
            return f.reader.reads.count - before
        }
        f.reopen()
        #expect(await readsAtTheNextLook() == 0, "this version saved the list")
        try f.editList { _ in }
        #expect(await readsAtTheNextLook() == 0, "both changes are for the files as they were last read")
        try f.editList { folder in
            var pending = folderPending(folder)
            let index = try #require(pending.firstIndex { $0["relPath"] as? String == "report.pdf" })
            let other: [String: Any] = ["sizeBytes": 1, "eventMs": 1, "contentHash": "0", "isRevision": true]
            pending[index][field] = other[field]
            folder["pending"] = pending
        }
        #expect(await readsAtTheNextLook() == 1)
        f.reopen()
        #expect(await readsAtTheNextLook() == 0)
    }

    @Test func aNewVersionAnEarlierVersionGaveTheOldHashStillGoes() async throws {
        let f = try await NoteFolder("one")
        try await f.save("report.pdf", "%PDF-1.4")
        await f.take()
        try await f.save("report.pdf", "%PDF-1.4 again")
        f.now += 3_700
        await f.look()
        try f.editList { folder in
            var files = try #require(folder["files"] as? [String: [String: Any]])
            files["report.pdf"]?["contentHash"] = sha256("%PDF-1.4")
            folder["files"] = files
            var pending = folderPending(folder)
            #expect(pending.map { $0["isRevision"] as? Bool } == [true])
            pending[0]["contentHash"] = sha256("%PDF-1.4")
            folder["pending"] = pending
        }
        await f.look()
        f.now += 3_700
        await f.look()
        #expect(await f.take() == ["revised report.pdf: \(sha256("%PDF-1.4 again"))"])
    }

    @Test(arguments: ["a.md", "new.md", "report.pdf"])
    func aFileThatCantBeReadIsLeftForTheNextLook(name: String) async throws {
        let f = try await NoteFolder("one")
        try f.write(name, "two", at: f.now)
        try f.setReadable(false, name)
        await f.look()
        #expect(await f.take() == [])
        try f.setReadable(true, name)
        await f.look()
        let verb = name == "a.md" ? "edited" : "added"
        #expect(await f.take() == ["\(verb) \(name): \(name == "report.pdf" ? sha256("two") : "two")"])
    }

    @Test func aFileThatGoesWithoutItsContentHasNoHourToWait() async throws {
        let f = try await NoteFolder("one")
        try await f.save("report.pdf", "%PDF-1.4")
        await f.take()
        try f.editList { folder in
            var files = try #require(folder["files"] as? [String: [String: Any]])
            files["report.pdf"]?["delivery"] = "metadataOnly"
            files["report.pdf"]?["pendingRevisionSaveMs"] = Int(f.now.timeIntervalSince1970 * 1_000)
            folder["files"] = files
        }
        f.now += 3_700
        await f.look()
        #expect(await f.take() == [])
    }

    @Test func readingAFileAgainDoesNotMakeADownloadTheOwnersEdit() async throws {
        let f = try await NoteFolder("one")
        try await f.save("report.pdf", "%PDF-1.4")
        try f.editList { folder in
            var files = try #require(folder["files"] as? [String: [String: Any]])
            files["report.pdf"]?["fetchedFromCloud"] = true
            folder["files"] = files
            var pending = folderPending(folder)
            pending[0]["isRevision"] = true
            folder["pending"] = pending
        }
        try await f.save("a.md", "two")
        let files = try #require(f.saved()["files"] as? [String: [String: Any]])
        #expect(files["report.pdf"]?["fetchedFromCloud"] as? Bool == true)
    }

    @Test(arguments: [false, true])
    func aNoteAnEarlierVersionPutBackGoesAfterItsRemoval(editedSince: Bool) async throws {
        let f = try await NoteFolder("one")
        let saved = f.now
        f.nextWindow()
        try f.remove("a.md")
        await f.look()
        try f.write("same time.md", "beside", at: saved)
        try await f.save("a.md", "older copy", at: saved)
        if editedSince {
            f.nextWindow()
            try await f.save("a.md", "newer")
        }
        f.nextWindow()
        try f.editList { folder in
            // It gave the note its own old time.
            var pending = folderPending(folder)
            let old = try #require(pending.first { $0["relPath"] as? String == "same time.md" })
            let index = try #require(pending.firstIndex { $0["verb"] as? String == "added" && $0["relPath"] as? String == "a.md" })
            for key in ["eventMs", "atRFC3339", "window", "windowEndMs"] { pending[index][key] = old[key] }
            folder["pending"] = pending
        }
        await f.look()
        #expect(await f.take().filter { $0.contains("a.md") }
            == ["removed a.md", "added a.md: older copy"] + (editedSince ? ["added a.md: newer"] : []))
    }

    @Test func aDocumentAnEarlierVersionSentCanBeCutBackToTheNoteItWas() async throws {
        let f = try await NoteFolder("one")
        try await f.save("a.md", longDocument)
        f.now += 3_700
        await f.look()
        #expect(await f.take() == ["revised a.md: \(sha256(longDocument))"])
        try f.editList { folder in
            var files = try #require(folder["files"] as? [String: [String: Any]])
            files["a.md"]?["lastNoteText"] = "one"
            folder["files"] = files
        }
        try await f.save("a.md", "one")
        #expect(await f.take() == ["edited a.md: one"])
    }

    @Test func textAnEarlierVersionLeftAtAnOldNameGoesWhereTheNoteIs() async throws {
        let f = try await NoteFolder("one")
        // Another note with the same text, which the journal has.
        try await f.save("b.md", "one, edited")
        await f.take()
        try await f.save("a.md", "one, edited")
        try f.rename("a.md", "c.md")
        try f.editList { folder in
            var files = try #require(folder["files"] as? [String: [String: Any]])
            files["c.md"] = files.removeValue(forKey: "a.md")
            files["c.md"]?["relPath"] = "c.md"
            folder["files"] = files
            let edit = try #require(folderPending(folder).first)
            var rename = edit.filter { !["contentHash", "inlineNoteText"].contains($0.key) }
            rename.merge([
                "id": "rename", "relPath": "c.md", "previousPath": "a.md", "verb": "renamed", "delivery": "metadataOnly",
                "eventMs": try #require(edit["eventMs"] as? Int) + 1_000,
            ]) { $1 }
            folder["pending"] = [edit, rename]
        }
        await f.look()
        f.reopen()
        await f.look()
        #expect(await f.take() == ["renamed a.md -> c.md: one, edited"])
        #expect(try folderPending(f.saved()).isEmpty)
    }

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

    // MARK: - What the journal takes

    private static let chat = "User: where is the spare key?\nAssistant: under the blue pot.\n"

    /// What a journal takes that knows a chat saved as text.
    private var withChats: FolderSupportedList {
        var list = FolderSupportedList.defaults
        list.transcriptExtensions.insert("txt")
        list.fromJournal = true
        return list
    }

    /// What a journal takes that knows slides, and a chat saved as data.
    private var withSlides: FolderSupportedList {
        var list = FolderSupportedList.defaults
        list.documentExtensions.insert("pptx")
        list.transcriptExtensions.insert("json")
        list.fromJournal = true
        return list
    }

    private func openSource(_ f: NoteFolder, _ journal: ScriptedJournal, runsLoop: Bool = false) -> FolderSource {
        FolderSource(
            engine: f.engine, reader: f.reader, transport: journal, ownerPaused: { false },
            paired: { true }, syncPaused: { false }, serverURL: { "http://localhost" },
            now: { [clock = f.clock] in clock.now }, runsLoop: runsLoop
        )
    }

    private func turnTranscripts(_ isOn: Bool, other: Bool? = nil, _ f: NoteFolder) async {
        var kinds = FolderKinds.allOn
        (kinds.transcripts, kinds.other) = (isOn, other ?? isOn)
        _ = await f.engine.updateKinds(id: f.id, kinds: kinds)
    }

    /// What goes once the current window closes, with the kind it goes as.
    private func takeKinds(_ f: NoteFolder) async -> [String] {
        await f.takeUploads().flatMap { upload in
            zip(upload.items, f.lines(upload)).map { "\($0.kindHint ?? "details"): \($1)" }
        }
    }

    @Test(arguments: [true, false])
    func aChatFoundOfflineGoesAsAChatOrNotAtAll(takesChats: Bool) async throws {
        let f = try await NoteFolder("A")
        await turnTranscripts(takesChats, f)
        let journal = ScriptedJournal()
        journal.isOffline = true
        let source = openSource(f, journal)
        try f.write("chat.txt", Self.chat, at: f.now)
        f.now += 5
        await source.tick()
        #expect(try f.savedKind("chat.txt") == "notes")

        f.nextWindow()
        (journal.isOffline, journal.supported) = (false, withChats)
        for _ in 0..<2 {
            await source.tick()
            f.nextWindow()
        }
        let sent = journal.uploads.flatMap(\.items)
        #expect(sent.map(\.kindHint) == (takesChats ? ["transcripts"] : []))
        #expect(sent.map(\.inlineNoteData) == (takesChats ? [Data(Self.chat.utf8)] : []))
        #expect(try f.savedKind("chat.txt") == "transcripts")
        guard !takesChats else { return }

        await turnTranscripts(true, f)
        await f.look()
        #expect(await takeKinds(f) == ["transcripts: added chat.txt: \(sha256(Self.chat))"])
    }

    @Test func aChatPreparedAsANoteDoesntLeave() async throws {
        let f = try await NoteFolder("A")
        try await f.save("chat.txt", Self.chat)
        f.nextWindow()
        let upload = try #require(await f.next())
        #expect(await f.engine.canSend(upload))
        await f.engine.setSupportedList(withChats)
        #expect(await !f.engine.canSend(upload))
        #expect(await f.engine.dropIfStale(upload))
        #expect(await takeKinds(f) == ["transcripts: added chat.txt: \(Self.chat)"])
    }

    @Test func aChatGoesAsDetailsWhenOnlyThoseAreWanted() async throws {
        let f = try await NoteFolder("A")
        await turnTranscripts(false, other: true, f)
        try await f.save("chat.txt", Self.chat)
        await f.engine.setSupportedList(withChats)
        #expect(await takeKinds(f) == ["details: added chat.txt"])
        await f.look()
        #expect(await takeKinds(f) == [])
    }

    @Test(arguments: [false, true])
    func bothWaitingVersionsGoInOrder(isChat: Bool) async throws {
        let f = try await NoteFolder("A")
        let texts = isChat ? [Self.chat, Self.chat + "User: thanks\n"] : ["Buy milk", "Buy milk and bread"]
        for text in texts {
            f.nextWindow()
            try await f.save("n.txt", text)
        }
        await f.engine.setSupportedList(withChats)
        let kind = isChat ? "transcripts" : "notes"
        #expect(await takeKinds(f) == texts.map { "\(kind): added n.txt: \($0)" })
        await f.look()
        #expect(await takeKinds(f) == [])
    }

    @Test(arguments: [true, false])
    func waitingTextIsJudgedAsItWasWhenItsFileHasChanged(startsAsChat: Bool) async throws {
        let f = try await NoteFolder("A")
        await turnTranscripts(false, f)
        let (first, second) = startsAsChat ? (Self.chat, "Buy milk") : ("Buy milk", Self.chat)
        try await f.save("n.txt", first)
        f.nextWindow()
        try f.write("n.txt", second, at: f.now)
        await f.engine.setSupportedList(withChats)
        #expect(await takeKinds(f) == (startsAsChat ? [] : ["notes: added n.txt: Buy milk"]))
        await f.look()
        #expect(await takeKinds(f) == (startsAsChat ? ["notes: added n.txt: Buy milk"] : []))
    }

    @Test(arguments: [true, false])
    func aRenameWithAChatKeepsItsPlace(takesChats: Bool) async throws {
        let f = try await NoteFolder("A")
        try await f.save("old.txt", "Buy milk")
        await f.take()
        await turnTranscripts(takesChats, f)
        f.startWindow()
        try f.rename("old.txt", "new.txt")
        try await f.save("new.txt", Self.chat)
        await f.engine.setSupportedList(withChats)
        #expect(await takeKinds(f) == [
            takesChats ? "transcripts: renamed old.txt -> new.txt: \(Self.chat)" : "details: renamed old.txt -> new.txt",
        ])
        await f.look()
        #expect(await takeKinds(f) == [])
    }

    @Test(arguments: [true, false])
    func aWaitingChatRenamedAfterTheListArrivesStaysAChat(staysOn: Bool) async throws {
        let f = try await NoteFolder("A")
        try await f.save("was.txt", "Buy milk")
        await f.take()
        f.startWindow()
        try await f.save("chat.txt", Self.chat)
        try f.rename("was.txt", "now.txt")
        try await f.save("now.txt", Self.chat)
        await f.engine.setSupportedList(withChats)

        // Each rename queues its text again.
        try f.rename("chat.txt", "talk.txt")
        try f.rename("now.txt", "end.txt")
        await f.look()
        await turnTranscripts(staysOn, other: true, f)
        #expect(await takeKinds(f).sorted() == (staysOn
            ? ["transcripts: added talk.txt: \(Self.chat)", "transcripts: renamed was.txt -> end.txt: \(Self.chat)"]
            : ["details: added talk.txt", "details: renamed was.txt -> end.txt"]))
        await f.look()
        #expect(await takeKinds(f) == [])
    }

    @Test func nothingGoesUntilTheJournalHasSaidWhatItTakes() async throws {
        let f = try await NoteFolder("A")
        let journal = ScriptedJournal()
        journal.failsToList = true
        let source = openSource(f, journal)
        try f.write("b.md", "B", at: f.now)
        f.now += 5
        await source.tick()
        f.nextWindow()
        await source.tick()
        #expect(journal.sentPaths == [])
        #expect(try f.savedKind("b.md") == "notes", "it is found and queued all the same")

        journal.failsToList = false
        f.now += 15
        await source.tick()
        #expect(journal.sentPaths == ["b.md"], "the next look asks again")
    }

    @Test func aLaterFailedRequestKeepsTheListAndTheSending() async throws {
        let f = try await NoteFolder("A")
        let journal = ScriptedJournal()
        journal.supported = withChats
        let source = openSource(f, journal)
        await source.tick()
        #expect(journal.listRequests == 1)

        journal.failsToList = true
        f.now += 1_000
        try f.write("chat.txt", Self.chat, at: f.now)
        f.now += 5
        await source.tick()
        f.nextWindow()
        await source.tick()
        #expect(journal.listRequests == 3)
        #expect(journal.uploads.flatMap(\.items).map(\.kindHint) == ["transcripts"])
    }

    @Test(arguments: [false, true])
    func aNewPairingNeedsItsOwnList(landsWhileTheJournalAnswers: Bool) async throws {
        let f = try await NoteFolder("A")
        let journal = ScriptedJournal()
        journal.supported = withChats
        let source = openSource(f, journal)
        try f.write("b.md", "B", at: f.now)
        if landsWhileTheJournalAnswers {
            await f.look()
            f.nextWindow()
            journal.whileListing = { await source.restartFirstSetup() }
            await source.tick()
            #expect(journal.whileListing == nil)
        } else {
            f.now += 5
            await source.tick()
            f.nextWindow()
            await source.restartFirstSetup()
        }
        journal.failsToList = true
        await source.tick()
        #expect(journal.sentPaths == [])

        journal.failsToList = false
        f.now += 5
        await source.tick()
        #expect(journal.sentPaths == ["b.md"])
    }

    @Test func aListThatKeepsFailingIsAskedForLessOften() async throws {
        let f = try await NoteFolder("A")
        let journal = ScriptedJournal()
        journal.failsToList = true
        let source = openSource(f, journal)
        var asked: [Int] = []
        for second in 0...40 {
            let before = journal.listRequests
            await source.tick()
            if journal.listRequests > before { asked.append(second) }
            f.now += 1
        }
        #expect(asked == [0, 5, 15, 35])

        // A new connection is asked at once, even when it comes while the one before still fails to
        // answer. So is a new pairing.
        source.tunnelReconnected()
        journal.whileListing = { source.tunnelReconnected() }
        for _ in 0..<3 { await source.tick() }
        #expect(journal.listRequests == asked.count + 2)
        await source.restartFirstSetup()
        for _ in 0..<2 { await source.tick() }
        #expect(journal.listRequests == asked.count + 3)
    }

    @Test func aFolderThatWaitsForTheListIsntLookedAtEveryTwoSeconds() async throws {
        let f = try await NoteFolder("A")
        let journal = ScriptedJournal()
        journal.failsToList = true
        try await f.save("b.md", "B")
        let source = openSource(f, journal, runsLoop: true)
        await source.start()
        for _ in 0..<500 where source.workerLastScheduleForTesting == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(source.workerLastScheduleForTesting == .after(.seconds(15)))
        await source.shutdown()
    }

    @Test(arguments: ["deck.pptx", "data.json"])
    func aFileFoundOfflineIsReadOnceItsTypeIsKnown(name: String) async throws {
        let f = try await NoteFolder("A")
        let journal = ScriptedJournal()
        journal.isOffline = true
        let source = openSource(f, journal)
        try f.write(name, "{}", at: f.now)
        f.now += 5
        await source.tick()
        #expect(try f.savedKind(name) == "other")

        f.nextWindow()
        (journal.isOffline, journal.supported) = (false, withSlides)
        for _ in 0..<2 {
            await source.tick()
            f.nextWindow()
        }
        // The other one turns out not to be a chat.
        let isDeck = name == "deck.pptx"
        #expect(journal.uploads.flatMap { f.lines($0) } == ["added \(name)" + (isDeck ? ": \(sha256("{}"))" : "")])
        #expect(journal.uploads.flatMap(\.items).map(\.kindHint) == [isDeck ? "documents" : nil])
    }

    @Test func anOfflineEditGoesWithItsContentAndNoDetails() async throws {
        let f = try await NoteFolder("A")
        await f.engine.setSupportedList(withSlides)
        try await f.save("deck.pptx", "v1")
        #expect(await takeKinds(f) == ["documents: added deck.pptx: \(sha256("v1"))"])
        // As after the app is opened again with no connection.
        await f.engine.setSupportedList(.defaults)
        try await f.save("deck.pptx", "v2")
        #expect(try f.savedKind("deck.pptx") == "other")

        await f.engine.setSupportedList(withSlides)
        await f.look()
        #expect(await takeKinds(f) == [])
        f.now += 3_600
        await f.look()
        #expect(await takeKinds(f) == ["documents: revised deck.pptx: \(sha256("v2"))"])
    }

    @Test func aFileWhoseDetailsHaveGoneStaysAsItIs() async throws {
        let f = try await NoteFolder("A")
        try await f.save("deck.pptx", "v1")
        #expect(await takeKinds(f) == ["details: added deck.pptx"])
        await f.engine.setSupportedList(withSlides)
        await f.look()
        #expect(await takeKinds(f) == [])
    }

    /// Long enough to be taken for a document by an app that doesn't know chats.
    private var longChat: String { Self.chat + longDocument }

    @Test(arguments: [true, false])
    func aLongChatFoundOfflineIsReadAgain(takesChats: Bool) async throws {
        let f = try await NoteFolder("A")
        await turnTranscripts(takesChats, f)
        try await f.save("chat.txt", longChat)
        #expect(try f.savedKind("chat.txt") == "documents")
        await f.engine.setSupportedList(withChats)
        #expect(await takeKinds(f) == [], "it doesn't go before it is read again")

        let sent = ["transcripts: added chat.txt: \(sha256(longChat))"]
        await f.look()
        #expect(await takeKinds(f) == (takesChats ? sent : []))
        await turnTranscripts(true, f)
        await f.look()
        #expect(await takeKinds(f) == (takesChats ? [] : sent))
    }

    @Test(arguments: [true, false], [5.0, 70.0])
    func aLongChatEditedOfflineIsReadAgain(takesChats: Bool, listAfterMinutes minutes: Double) async throws {
        let f = try await NoteFolder("A")
        await f.engine.setSupportedList(withChats)
        try await f.save("chat.txt", longChat)
        #expect(await takeKinds(f) == ["transcripts: added chat.txt: \(sha256(longChat))"])
        // As after the app is opened again with no connection.
        await f.engine.setSupportedList(.defaults)
        await turnTranscripts(takesChats, f)
        let saved = f.now
        try await f.save("chat.txt", longChat + "User: thanks\n")
        #expect(try f.savedKind("chat.txt") == "documents")

        // By the later time its hour is over, and it is queued to go.
        f.now = saved + minutes * 60
        await f.look()
        await f.engine.setSupportedList(withChats)
        await f.look()
        f.now = max(f.now, saved + 3_600)
        await f.look()
        #expect(await takeKinds(f) == (takesChats
            ? ["transcripts: revised chat.txt: \(sha256(longChat + "User: thanks\n"))"] : []))
        f.now += 7_200
        await f.look()
        #expect(await takeKinds(f) == [])
    }

    /// When the list arrives the edit is still in its hour, or already queued to go.
    @Test(arguments: [5.0, 70.0])
    func anEditUndoneBeforeTheListArrivesLeavesNothingWaiting(listAfterMinutes minutes: Double) async throws {
        let f = try await NoteFolder("A")
        try await f.save("long.txt", longDocument)
        #expect(await takeKinds(f) == ["documents: added long.txt: \(sha256(longDocument))"])
        let saved = f.now
        try await f.save("long.txt", longDocument + "The end.\n")
        f.now = saved + minutes * 60
        await f.look()

        try f.write("long.txt", longDocument, at: f.now)
        await f.engine.setSupportedList(withChats)
        await f.look()
        f.now += 3_600
        await f.look()
        #expect(try folderPending(f.saved()).isEmpty)
        #expect(await takeKinds(f) == [])
    }

    enum Trouble: CaseIterable { case unreadable, inAFolderThatCantBeListed, renamed }

    @Test(arguments: Trouble.allCases)
    func aLongChatInTroubleWhenTheListArrivesDoesntGoAsADocument(trouble: Trouble) async throws {
        let f = try await NoteFolder("A")
        let files = FileManager.default
        try files.createDirectory(at: f.url("Sub"), withIntermediateDirectories: false)
        await f.engine.setSupportedList(withChats)
        try await f.save("Sub/old.txt", longChat)
        #expect(await takeKinds(f) == ["transcripts: added Sub/old.txt: \(sha256(longChat))"])
        // As after the app is opened again with no connection.
        await f.engine.setSupportedList(.defaults)
        let saved = f.now
        let edited = longChat + "User: thanks\n"
        try f.write("Sub/old.txt", edited, at: saved)
        try await f.save("Sub/new.txt", longChat)

        switch trouble {
        case .unreadable:
            for name in ["Sub/old.txt", "Sub/new.txt"] { try f.setReadable(false, name) }
        case .inAFolderThatCantBeListed:
            try files.setAttributes([.posixPermissions: 0o300], ofItemAtPath: f.url("Sub").path)
        case .renamed:
            try f.rename("Sub/old.txt", "Sub/old 2.txt")
            try f.rename("Sub/new.txt", "Sub/new 2.txt")
        }
        await f.engine.setSupportedList(withChats)
        await f.look()
        f.now = saved + 3_600
        await f.look()
        var sent = await takeKinds(f)
        guard trouble != .renamed else {
            #expect(sent.sorted() == [
                "details: renamed Sub/old.txt -> Sub/old 2.txt",
                "transcripts: added Sub/new 2.txt: \(sha256(longChat))",
                "transcripts: revised Sub/old 2.txt: \(sha256(edited))",
            ])
            return
        }
        #expect(sent == [])

        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f.url("Sub").path)
        for name in ["Sub/old.txt", "Sub/new.txt"] { try f.setReadable(true, name) }
        await f.look()
        sent = await takeKinds(f)
        #expect(sent.sorted() == [
            "transcripts: added Sub/new.txt: \(sha256(longChat))", "transcripts: revised Sub/old.txt: \(sha256(edited))",
        ])
    }

    @Test(arguments: [true, false])
    func aLongTextThatIsntAChatStillGoesOnceAsADocument(isNew: Bool) async throws {
        let f = try await NoteFolder("A")
        await turnTranscripts(false, f)
        if !isNew {
            try await f.save("long.txt", longDocument)
            #expect(await takeKinds(f) == ["documents: added long.txt: \(sha256(longDocument))"])
        }
        let saved = f.now
        try await f.save("long.txt", longDocument + "The end.\n")
        await f.engine.setSupportedList(withChats)
        await f.look()
        if !isNew {
            f.now = saved + 3_600
            await f.look()
        }
        #expect(await takeKinds(f) == [
            "documents: \(isNew ? "added" : "revised") long.txt: \(sha256(longDocument + "The end.\n"))",
        ])
        f.now += 7_200
        await f.look()
        #expect(await takeKinds(f) == [])
    }

    @Test(arguments: [true, false])
    func whatWaitsAsADocumentIsReadAgainAfterANewPairing(listComesDuringSetup: Bool) async throws {
        let f = try await NoteFolder("A")
        await turnTranscripts(false, f)
        try await f.save("chat.txt", longChat)
        try await f.save("long.txt", longDocument)
        await f.engine.restartFirstSetup()
        if listComesDuringSetup {
            await f.engine.setSupportedList(withChats)
            #expect(await takeKinds(f) == [], "nothing is read before setup is confirmed")
        }
        f.now += 86_400
        await confirmToday(f)
        if !listComesDuringSetup { await f.engine.setSupportedList(withChats) }
        await f.look()
        let verb = listComesDuringSetup ? "revised" : "added"
        #expect(await takeKinds(f) == ["documents: \(verb) long.txt: \(sha256(longDocument))"])
        f.now += 7_200
        await f.look()
        #expect(await takeKinds(f) == [])
    }

    @Test(arguments: [true, false])
    func aChatWaitingAsDetailsIsReadOnceItsTypeIsKnown(isLong: Bool) async throws {
        let f = try await NoteFolder("A")
        var kinds = FolderKinds.allOn
        (kinds.notes, kinds.documents) = (false, false)
        #expect(await f.engine.updateKinds(id: f.id, kinds: kinds))
        let text = isLong ? longChat : Self.chat
        try await f.save("chat.txt", text)
        try await f.save("list.txt", "Buy milk")
        #expect(try f.savedKind("chat.txt") == (isLong ? "documents" : "notes"))
        await f.engine.setSupportedList(withChats)
        await f.look()
        #expect(await takeKinds(f).sorted() == ["details: added list.txt", "transcripts: added chat.txt: \(sha256(text))"])
        await f.look()
        #expect(await takeKinds(f) == [])
    }

    @Test func onlyAFileFoundSinceTheChosenStartIsReadOnceItsTypeIsKnown() async throws {
        let f = try await NoteFolder("A")
        let yesterday = f.now
        try await f.save("before.pptx", "before")
        await f.engine.restartFirstSetup()
        f.now += 86_400
        await confirmToday(f)
        try await f.save("put in later.pptx", "later", at: yesterday)
        await f.engine.setSupportedList(withSlides)
        await f.look()
        #expect(await takeKinds(f).sorted() == [
            "details: added before.pptx", "documents: added put in later.pptx: \(sha256("later"))",
        ])
    }

    // MARK: - Bringing in older files

    @Test func bringingInOlderFilesLeavesAPausedFolderPausedAndAnOffOneOff() async throws {
        let f = try await NoteFolder("A")
        await f.engine.restartFirstSetup()
        try f.write("old.md", "Old", at: f.now - 7 * 86_400)
        await confirmToday(f)
        #expect(await f.take() == ["added a.md: A"])

        #expect(await f.engine.startWidening(id: f.id))
        #expect(await f.engine.selectSpan(id: f.id, span: .allOfIt))
        #expect(await f.engine.pauseFolder(id: f.id))
        #expect(await f.engine.confirmFolder(id: f.id, now: f.now))
        for _ in 0..<2 {
            #expect(try f.saved()["mode"] as? String == "paused")
            #expect(await f.take() == [])
            f.reopen()
        }
        #expect(await f.engine.resumeFolder(id: f.id))
        #expect(await f.take() == ["added old.md: Old"])

        #expect(await f.engine.turnOffFolder(id: f.id))
        #expect(await !f.engine.confirmFolder(id: f.id, now: f.now))
        #expect(try f.saved()["mode"] as? String == "off")
        #expect(try (f.saved()["pending"] as? [Any])?.isEmpty == true)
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

    /// Bytes that no text file has.
    private let notText = Data([0xff, 0x00, 0xc3, 0x28, 0x81])

    /// Enough prose under two levels of heading to count as a document.
    private let longDocument = "# Part one\n" + (1...180).map {
        "This is an ordinary sentence of prose, number \($0), in a long note.\n"
    }.joined() + "## Part two\n"

    private func folderPending(_ folder: [String: Any]) -> [[String: Any]] {
        folder["pending"] as? [[String: Any]] ?? []
    }

    /// The activity lines an upload sends, as the journal gets them.
    private func activityLines(of upload: FolderSegmentUpload, from f: NoteFolder) async throws -> [[String: Any]] {
        #expect(await f.send(upload) == .delivered())
        let body = String(decoding: try #require(f.http.requestBodyData.last ?? nil), as: UTF8.self)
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
    let http = ObserverURLProtocolStore()
    private let journal: FolderLiveTransport
    private(set) var engine: FolderSourceEngine
    private(set) var id = ""
    let clock = TestClock(Date(timeIntervalSince1970: 1_795_689_610))
    var now: Date {
        get { clock.now }
        set { clock.now = newValue }
    }

    private var state: URL { base.appendingPathComponent("state", isDirectory: true) }

    init(_ text: String, empty: Bool = false) async throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("solstone-note-changes-\(UUID().uuidString)", isDirectory: true)
        folder = base.appendingPathComponent("Notes", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        engine = FolderSourceEngine(directory: base.appendingPathComponent("state", isDirectory: true), reader: reader, timeZone: { [zone = Self.zone] in zone })
        http.registerRoute(matching: { _ in true }, body: #"{"status":"ok"}"#)
        journal = FolderLiveTransport(journal: UploadClient(sessionConfiguration: observerURLProtocolConfiguration(store: http)))
        guard case .added(let added) = await engine.checkAndAddFolder(rawPath: folder.path, overlapContext: .init()) else {
            throw CocoaError(.fileNoSuchFile)
        }
        id = added
        _ = await engine.selectSpan(id: id, span: .fromToday)
        if empty {
            _ = await engine.computePreview(id: id, now: now)
            #expect(try saved()["inventory"] == nil)
        }
        #expect(await engine.confirmFolder(id: id, now: now))
        if empty { return }
        try await save("a.md", text)
        #expect(await take() == ["added a.md: \(text)"])
    }

    deinit { try? FileManager.default.removeItem(at: base) }

    func url(_ name: String) -> URL { folder.appendingPathComponent(name) }

    /// Written in place, as a file keeps its identity through an ordinary save.
    func write(_ name: String, _ text: String, at time: Date) throws { try write(name, Data(text.utf8), at: time) }

    func write(_ name: String, _ bytes: Data, at time: Date) throws {
        try bytes.write(to: url(name))
        try FileManager.default.setAttributes([.modificationDate: time], ofItemAtPath: url(name).path)
    }

    func setReadable(_ isReadable: Bool, _ name: String) throws {
        try FileManager.default.setAttributes([.posixPermissions: isReadable ? 0o600 : 0], ofItemAtPath: url(name).path)
    }

    /// Only a note long enough to be a document is wanted from now on.
    func takeOnlyLongNotes() async {
        var kinds = FolderKinds.allOn
        (kinds.notes, kinds.other) = (false, false)
        #expect(await engine.updateKinds(id: id, kinds: kinds))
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

    /// Moves to just after a window has begun.
    func startWindow() { now = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 300).rounded(.up) * 300 + 10) }

    func next() async -> FolderSegmentUpload? { await engine.nextDelivery(now: now, ownerPaused: false) }

    /// Prepares an upload as the app does, for a journal that takes everything. A change that no longer
    /// matches its file isn't sent.
    func send(_ upload: FolderSegmentUpload) async -> FolderDeliveryAnswer {
        await journal.sendSegment(
            upload, reader: reader, supported: .defaults, serverURL: "http://journal.test",
            isCurrent: { [engine] in await engine.canSend(upload) }
        )
    }

    /// Everything that goes once the current window closes, in order.
    @discardableResult
    func take() async -> [String] { await takeUploads().flatMap { lines($0) } }

    func takeUploads() async -> [FolderSegmentUpload] {
        nextWindow()
        var sent: [FolderSegmentUpload] = []
        while let upload = await next() {
            let answer = await send(upload)
            if answer == .delivered() { sent.append(upload) }
            await engine.recordAnswer(answer, for: upload, now: now)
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

    /// The folder as it is saved.
    func saved() throws -> [String: Any] {
        let list = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: listURL)) as? [String: Any])
        return try #require((list["folders"] as? [[String: Any]])?.first)
    }

    func savedKind(_ name: String) throws -> String? {
        (try saved()["files"] as? [String: [String: Any]])?[name]?["kind"] as? String
    }

    private var listURL: URL { state.appendingPathComponent(FolderSourceEngine.ledgerFileName) }

    /// Changes the saved list into one an earlier version could have left.
    func editList(_ change: (inout [String: Any]) throws -> Void) throws {
        let url = listURL
        var list = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var folders = try #require(list["folders"] as? [[String: Any]])
        folders[0]["waitingFilesReadAgain"] = nil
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
    var isOffline = false
    var supported = FolderSupportedList.defaults
    var failsToList = false
    /// Runs once, while the journal says what it takes.
    var whileListing: (() async -> Void)?
    private(set) var listRequests = 0

    var sentPaths: [String] { uploads.flatMap(\.items).map(\.path) }

    func capabilities(serverURL: String) async throws -> [String] {
        if isOffline { throw URLError(.notConnectedToInternet) }
        return [FolderSourceWireConstants.capability]
    }
    func fetchFacets(serverURL: String) async throws -> [FolderFacet] { [] }
    func fetchSupported(serverURL: String) async throws -> FolderSupportedList {
        listRequests += 1
        if let work = whileListing {
            whileListing = nil
            await work()
        }
        if failsToList { throw URLError(.timedOut) }
        return supported
    }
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
