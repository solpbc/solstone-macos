// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CryptoKit
import Darwin
import Foundation
import MacTestSupport
import Observation
import os
import Testing
@testable import solstone

private let denver = TimeZone(secondsFromGMT: -7 * 3600)!

private func date(_ rfc3339: String) -> Date {
    // The fixtures below are all literal, valid RFC 3339.
    try! Date(rfc3339, strategy: .iso8601)
}

private final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
    func mutate(_ body: (inout Value) -> Void) { lock.withLock { body(&stored) } }
}

/// A vault in a temp directory, with the engine's private store beside it.
private final class Fixture: @unchecked Sendable {
    let base: URL
    let root: URL
    let store: URL
    let walkHook: Locked<(@Sendable (inout ObsidianVaultWalk) -> Void)?>

    init(vaultName: String = "Notes") throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("obsidian-\(UUID().uuidString)", isDirectory: true)
        root = base.appendingPathComponent(vaultName, isDirectory: true)
        store = base.appendingPathComponent("store", isDirectory: true)
        walkHook = Locked(nil)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: base) }

    func makeEngine() async -> ObsidianEngine {
        let hook = walkHook
        let engine = ObsidianEngine(directory: store, timeZone: { denver }, walker: { url in
            let result = ObsidianVaultWalker.walk(root: url)
            guard case .scanned(var walk) = result else { return result }
            hook.value?(&walk)
            return .scanned(walk)
        })
        await engine.load()
        return engine
    }

    func setPermissions(_ path: String, _ mode: Int) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: root.appendingPathComponent(path).path)
    }

    func pendingEntryFiles() throws -> [URL] {
        let pending = store.appendingPathComponent("pending", isDirectory: true)
        return try FileManager.default.contentsOfDirectory(at: pending, includingPropertiesForKeys: nil).flatMap {
            try FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)
        }
    }

    func write(_ path: String, _ text: String, at mtime: Date = date("2026-11-08T09:42:10-07:00")) throws {
        try writeData(path, Data(text.utf8), at: mtime)
    }

    func writeData(_ path: String, _ data: Data, at mtime: Date = date("2026-11-08T09:42:10-07:00")) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        try setMtime(path, mtime)
    }

    func setMtime(_ path: String, _ mtime: Date) throws {
        var times = [timeval](repeating: timeval(tv_sec: Int(mtime.timeIntervalSince1970), tv_usec: 0), count: 2)
        guard utimes(root.appendingPathComponent(path).path, &times) == 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    func delete(_ path: String) throws {
        try FileManager.default.removeItem(at: root.appendingPathComponent(path))
    }

    func rename(_ old: String, to new: String) throws {
        let destination = root.appendingPathComponent(new)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: root.appendingPathComponent(old), to: destination)
    }

    /// Every file under the vault, with its content hash and modification time.
    func vaultState() throws -> [String: String] {
        var result: [String: String] = [:]
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey])!
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey])
            let relative = String(url.path.dropFirst(root.path.count))
            let hash = values.isRegularFile == true ? ObsidianWire.sha256Hex(try Data(contentsOf: url)) : "directory"
            result[relative] = "\(hash)@\(values.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        }
        return result
    }

    /// All lines currently in outbox files, in delivery order.
    func outboxLines(_ engine: ObsidianEngine) async throws -> [[String: Any]] {
        var lines: [[String: Any]] = []
        for file in await engine.outboxFiles() {
            let text = try String(contentsOf: file.url, encoding: .utf8)
            for line in text.split(separator: "\n") {
                lines.append(try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any])
            }
        }
        return lines
    }

    func heldBytes() throws -> [Data] {
        var result: [Data] = []
        let enumerator = FileManager.default.enumerator(at: store, includingPropertiesForKeys: [.isRegularFileKey])!
        for case let url as URL in enumerator {
            if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                result.append(try Data(contentsOf: url))
            }
        }
        return result
    }
}

private func line(_ lines: [[String: Any]], _ path: String) -> [String: Any]? {
    lines.first { ($0["path"] as? String) == path }
}

@Suite("Obsidian wire contract")
struct ObsidianWireTests {
    private func stamp(_ value: String) -> ObsidianStamp {
        ObsidianStamp(epochSeconds: Int64(date(value).timeIntervalSince1970), timeZone: denver)
    }

    private var goldenLines: [ObsidianNoteLine] {
        [
            ObsidianNoteLine(
                change: .changed, vault: "Notes", path: "daily/2026-11-08.md", previousPath: nil,
                changedAt: stamp("2026-11-08T09:42:10-07:00"), observedAt: stamp("2026-11-08T09:42:33-07:00"),
                text: "---\ntags: [walk]\n---\nMet Alex by the river.\n",
                contentHash: "f0b347123a86bae3e1d4d8c48a7f0430bed090b37d8ed1873a63a97c0b13dfa9"
            ),
            ObsidianNoteLine(
                change: .removed, vault: "Notes", path: "inbox/old idea.md", previousPath: nil,
                changedAt: stamp("2026-11-08T09:44:33-07:00"), observedAt: stamp("2026-11-08T09:44:33-07:00"),
                text: nil, contentHash: nil
            ),
            ObsidianNoteLine(
                change: .renamed, vault: "Notes", path: "people/Alex Rivera.md", previousPath: "inbox/Alex.md",
                changedAt: stamp("2026-11-08T09:43:02-07:00"), observedAt: stamp("2026-11-08T09:43:33-07:00"),
                text: "Alex likes rivers.\n",
                contentHash: "14fece546a747b07dec10e2658310b2d224447158a8c6e1b3a65d467b9de22a3"
            ),
        ]
    }

    @Test func goldenFileIsExactBytesAndName() throws {
        let expected = """
        {"change":"changed","changed_at":"2026-11-08T09:42:10-07:00","content_hash":"f0b347123a86bae3e1d4d8c48a7f0430bed090b37d8ed1873a63a97c0b13dfa9","observed_at":"2026-11-08T09:42:33-07:00","path":"daily/2026-11-08.md","previous_path":null,"text":"---\\ntags: [walk]\\n---\\nMet Alex by the river.\\n","v":1,"vault":"Notes"}
        {"change":"removed","changed_at":"2026-11-08T09:44:33-07:00","content_hash":null,"observed_at":"2026-11-08T09:44:33-07:00","path":"inbox/old idea.md","previous_path":null,"text":null,"v":1,"vault":"Notes"}
        {"change":"renamed","changed_at":"2026-11-08T09:43:02-07:00","content_hash":"14fece546a747b07dec10e2658310b2d224447158a8c6e1b3a65d467b9de22a3","observed_at":"2026-11-08T09:43:33-07:00","path":"people/Alex Rivera.md","previous_path":"inbox/Alex.md","text":"Alex likes rivers.\\n","v":1,"vault":"Notes"}

        """
        let files = ObsidianNoteLine.files(for: goldenLines.reversed())
        #expect(files.count == 1)
        #expect(files[0].name == "obsidian_3e100d06fb18b4f45302cb3cf2cad1881e7183360649f0543ce4acf565b9f81e.jsonl")
        #expect(String(decoding: files[0].bytes, as: UTF8.self) == expected)
        #expect(goldenLines[0].changedAt.window == ObsidianWindow(day: "20261108", segment: "094000_300"))
    }

    @Test func hashesMatchTheGoldenText() {
        #expect(ObsidianWire.sha256Hex(Data("---\ntags: [walk]\n---\nMet Alex by the river.\n".utf8)) == "f0b347123a86bae3e1d4d8c48a7f0430bed090b37d8ed1873a63a97c0b13dfa9")
        #expect(ObsidianWire.sha256Hex(Data("Alex likes rivers.\n".utf8)) == "14fece546a747b07dec10e2658310b2d224447158a8c6e1b3a65d467b9de22a3")
    }

    @Test func offsetsAreWrittenAndSecondsOffsetsBecomeUTC() {
        let moment = Int64(date("2026-11-08T16:42:33Z").timeIntervalSince1970)
        #expect(ObsidianStamp(epochSeconds: moment, timeZone: TimeZone(secondsFromGMT: 19_800)!).rfc3339 == "2026-11-08T22:12:33+05:30")
        #expect(ObsidianStamp(epochSeconds: moment, timeZone: TimeZone(secondsFromGMT: 0)!).rfc3339 == "2026-11-08T16:42:33Z")
        let secondsOffset = ObsidianStamp(epochSeconds: moment, timeZone: TimeZone(secondsFromGMT: 3601)!)
        #expect(secondsOffset.rfc3339 == "2026-11-08T16:42:33Z")
        #expect(secondsOffset.window == ObsidianWindow(day: "20261108", segment: "164000_300"))
    }

    @Test func windowIsTheWallClockFlooredInItsOwnOffset() {
        let stamp = ObsidianStamp(epochSeconds: Int64(date("2026-11-08T09:44:59-07:00").timeIntervalSince1970), timeZone: denver)
        #expect(stamp.window.key == "20261108-094000_300")
        let close = stamp.window.closeDate(timeZone: denver)
        #expect(close == date("2026-11-08T09:46:30-07:00"))
    }

    @Test func windowsCloseOnTimeAroundAChangeOfClocks() throws {
        let denverRules = try #require(TimeZone(identifier: "America/Denver"))
        // After the clocks go back: 03:10 MST.
        #expect(ObsidianWindow(day: "20261101", segment: "031000_300").closeDate(timeZone: denverRules) == date("2026-11-01T10:16:30Z"))
        // After the clocks go forward: 03:10 MDT.
        #expect(ObsidianWindow(day: "20260308", segment: "031000_300").closeDate(timeZone: denverRules) == date("2026-03-08T09:16:30Z"))
        // In the repeated hour, the later of the two, so it never closes early.
        #expect(ObsidianWindow(day: "20261101", segment: "013000_300").closeDate(timeZone: denverRules) == date("2026-11-01T08:36:30Z"))
    }

    @Test func splitsAtTheLineAndByteLimitsInOrder() {
        var lines: [ObsidianNoteLine] = []
        for index in 0..<5_001 {
            lines.append(ObsidianNoteLine(
                change: .changed, vault: "V", path: "n\(String(format: "%05d", index)).md", previousPath: nil,
                changedAt: stamp("2026-11-08T09:42:10-07:00"), observedAt: stamp("2026-11-08T09:42:10-07:00"),
                text: "x", contentHash: "0"))
        }
        let byLines = ObsidianNoteLine.files(for: lines)
        #expect(byLines.count == 2)
        #expect(byLines[0].bytes.split(separator: UInt8(ascii: "\n")).count == ObsidianWire.maxFileLines)
        #expect(byLines[1].bytes.split(separator: UInt8(ascii: "\n")).count == 1)

        let big = String(repeating: "a", count: 3 * 1024 * 1024)
        let bigLines = (0..<3).map { index in
            ObsidianNoteLine(change: .changed, vault: "V", path: "\(index).md", previousPath: nil,
                             changedAt: stamp("2026-11-08T09:42:10-07:00"), observedAt: stamp("2026-11-08T09:42:10-07:00"),
                             text: big, contentHash: "0")
        }
        let byBytes = ObsidianNoteLine.files(for: bigLines)
        #expect(byBytes.count == 2)
        for file in byBytes {
            #expect(file.bytes.count <= ObsidianWire.maxFileBytes)
            #expect(file.bytes.last == UInt8(ascii: "\n"))
        }
    }

    @Test func controlCharactersEscapeLikeTheJournalReadsThem() {
        let text = "tab\tnl\ncr\rbs\\qt\"nul\u{0}del\u{7f}snow☃"
        let encoded = ObsidianNoteLine(
            change: .changed, vault: "V", path: "a.md", previousPath: nil,
            changedAt: stamp("2026-11-08T09:42:10-07:00"), observedAt: stamp("2026-11-08T09:42:10-07:00"),
            text: text, contentHash: "h").encoded()
        let string = String(decoding: encoded, as: UTF8.self)
        #expect(string.contains(#""text":"tab\tnl\ncr\rbs\\qt\"nul\u0000del"#))
        #expect(string.contains("del\u{7f}snow☃"))
        let parsed = try? JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        #expect(parsed?["text"] as? String == text)
    }

    @Test func vaultAndPathNamesTheJournalRefusesAreRefusedHere() {
        #expect(ObsidianWire.isUsableVaultName("Notes"))
        #expect(!ObsidianWire.isUsableVaultName(""))
        #expect(!ObsidianWire.isUsableVaultName(String(repeating: "x", count: 129)))
        #expect(!ObsidianWire.isUsableVaultName("a\u{1}b"))
        #expect(ObsidianWire.isSendablePath("folder/note.md"))
        #expect(!ObsidianWire.isSendablePath("back\\slash.md"))
        #expect(!ObsidianWire.isSendablePath("tab\tname.md"))
    }
}

@Suite("Obsidian engine rules")
struct ObsidianEngineTests {
    private let afterClose = date("2026-11-09T00:00:00-07:00")

    @Test func firstScanReportsEveryNoteAtItsMtimeAndWindowClosesAtNinety() async throws {
        let fixture = try Fixture()
        try fixture.write("daily/2026-11-08.md", "hello\n")
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()

        let snap = await engine.scan(now: date("2026-11-08T09:44:00-07:00"))
        #expect(snap.waiting == 1)
        #expect(snap.state.firstSyncTotal == 1)
        await engine.closeDueWindows(now: date("2026-11-08T09:46:29-07:00"))
        #expect(await engine.outboxFiles().isEmpty)

        await engine.closeDueWindows(now: date("2026-11-08T09:46:30-07:00"))
        let lines = try await fixture.outboxLines(engine)
        #expect(lines.count == 1)
        #expect(lines[0]["change"] as? String == "changed")
        #expect(lines[0]["changed_at"] as? String == "2026-11-08T09:42:10-07:00")
        #expect(lines[0]["observed_at"] as? String == "2026-11-08T09:44:00-07:00")
        #expect(lines[0]["vault"] as? String == "Notes")
        #expect(await engine.snapshot().waiting == 1)
    }

    @Test func dotFoldersTemplatesNonNotesAndSymlinksAreSkipped() async throws {
        let fixture = try Fixture()
        try fixture.write("keep.md", "k")
        try fixture.write("UPPER.MD", "u")
        try fixture.write(".obsidian/app.md", "cfg")
        try fixture.write(".trash/gone.md", "t")
        try fixture.write("templates/daily.md", "t")
        try fixture.write("Deep/_Templates/x.md", "t")
        try fixture.write("sub/ok.md", "s")
        try fixture.write("image.png", "p")
        try fixture.write(".hidden.md", "h")
        try fixture.write("templates2/fine.md", "f")
        try FileManager.default.createSymbolicLink(atPath: fixture.root.appendingPathComponent("link.md").path, withDestinationPath: fixture.root.appendingPathComponent("keep.md").path)
        try FileManager.default.createSymbolicLink(atPath: fixture.root.appendingPathComponent("linkdir").path, withDestinationPath: fixture.root.appendingPathComponent("sub").path)
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()

        await engine.scan(now: afterClose)
        await engine.closeDueWindows(now: afterClose.addingTimeInterval(3600))
        let paths = try await Set(fixture.outboxLines(engine).compactMap { $0["path"] as? String })
        #expect(paths == ["keep.md", "UPPER.MD", "sub/ok.md", "templates2/fine.md"])
    }

    @Test func iCloudPlaceholderIsNotReportedAndNeverDeleted() async throws {
        let fixture = try Fixture()
        try fixture.write("away.md", "text")
        try fixture.write("present.md", "here")
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: afterClose)

        // The file goes dataless: the stub appears and the file vanishes.
        try fixture.delete("away.md")
        try fixture.write(".away.md.icloud", "stub")
        // And a placeholder that was never local at all.
        try fixture.write(".fresh.md.icloud", "stub")
        let t1 = afterClose.addingTimeInterval(600)
        var snap = await engine.scan(now: t1)
        snap = await engine.scan(now: t1.addingTimeInterval(120))
        #expect(snap.notOnDevice == 2)
        #expect(snap.vaultUnreadable == false)
        await engine.closeDueWindows(now: t1.addingTimeInterval(3600))
        let lines = try await fixture.outboxLines(engine)
        #expect(lines.allSatisfy { ($0["change"] as? String) != "removed" })
        #expect(!lines.contains { ($0["path"] as? String) == "fresh.md" })
    }

    @Test func datalessFilesAreNeverReadAndKeepTheirRows() async throws {
        #expect(FolderSyncFile.isDataless(flags: 0x4000_0000))
        #expect(!FolderSyncFile.isDataless(flags: 0))
        let fixture = try Fixture()
        try fixture.write("away.md", "text")
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: afterClose)
        await engine.closeDueWindows(now: afterClose.addingTimeInterval(3600))
        let before = try await fixture.outboxLines(engine).count

        // Mark it dataless and change its stored bytes, which a read would see.
        fixture.walkHook.value = { walk in walk.notes["away.md"]?.isPlaceholder = true }
        try fixture.write("away.md", "text changed", at: date("2026-11-08T23:00:00-07:00"))
        let t1 = afterClose.addingTimeInterval(4000)
        let snap = await engine.scan(now: t1)
        #expect(snap.notOnDevice == 1)
        #expect(!snap.partUnreadable)
        await engine.closeDueWindows(now: t1.addingTimeInterval(3600))
        #expect(try await fixture.outboxLines(engine).count == before)
    }

    @Test func datalessFolderKeepsItsNotesAsNotOnThisDevice() async throws {
        let fixture = try Fixture()
        try fixture.write("folder/inside.md", "text")
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: afterClose)
        fixture.walkHook.value = { walk in
            walk.notes["folder/inside.md"] = nil
            walk.unreachableDirectories.insert("folder")
        }
        let t1 = afterClose.addingTimeInterval(600)
        var snap = await engine.scan(now: t1)
        snap = await engine.scan(now: t1.addingTimeInterval(120))
        #expect(snap.notOnDevice == 1)
        #expect(!snap.partUnreadable)
        await engine.closeDueWindows(now: t1.addingTimeInterval(3600))
        #expect(try await fixture.outboxLines(engine).allSatisfy { ($0["change"] as? String) != "removed" })
    }

    @Test func mtimeInTheFutureUsesTheObservedTime() async throws {
        let fixture = try Fixture()
        let now = date("2026-11-08T10:00:00-07:00")
        try fixture.write("future.md", "x", at: date("2026-12-01T00:00:00-07:00"))
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: now)
        await engine.closeDueWindows(now: now.addingTimeInterval(3600))
        let first = try #require(try await fixture.outboxLines(engine).first)
        #expect(first["changed_at"] as? String == "2026-11-08T10:00:00-07:00")
    }

    @Test func mtimeNotLaterThanLastReportedWithChangedContentUsesTheObservedTime() async throws {
        let fixture = try Fixture()
        try fixture.write("n.md", "first", at: date("2026-11-08T08:00:00-07:00"))
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: date("2026-11-08T08:30:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T09:00:00-07:00"))
        for file in await engine.outboxFiles() { await engine.markDelivered(file) }

        // Same size, different words, an mtime that isn't later: a sync tool restored it.
        try fixture.write("n.md", "other", at: date("2026-11-08T08:00:00-07:00"))
        try fixture.setMtime("n.md", date("2026-11-08T07:59:00-07:00"))
        await engine.scan(now: date("2026-11-08T10:00:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T11:00:00-07:00"))
        let lines = try await fixture.outboxLines(engine)
        #expect(lines.count == 1)
        #expect(lines[0]["changed_at"] as? String == "2026-11-08T10:00:00-07:00")
        #expect(lines[0]["text"] as? String == "other")
    }

    @Test func unchangedMtimeAndSizeReadNothingAndAnUnchangedHashReportsNothing() async throws {
        let fixture = try Fixture()
        try fixture.write("n.md", "same", at: date("2026-11-08T08:00:00-07:00"))
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: date("2026-11-08T08:30:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T09:00:00-07:00"))
        for file in await engine.outboxFiles() { await engine.markDelivered(file) }

        await engine.scan(now: date("2026-11-08T10:00:00-07:00"))
        // Touched: mtime moved, same bytes.
        try fixture.setMtime("n.md", date("2026-11-08T09:30:00-07:00"))
        await engine.scan(now: date("2026-11-08T11:00:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T12:00:00-07:00"))
        #expect(try await fixture.outboxLines(engine).isEmpty)
    }

    @Test func renameIsPairedByFileIDWithItsObservedTime() async throws {
        let fixture = try Fixture()
        try fixture.write("inbox/Alex.md", "Alex likes rivers.\n", at: date("2026-11-08T08:00:00-07:00"))
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: date("2026-11-08T08:30:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T09:00:00-07:00"))
        for file in await engine.outboxFiles() { await engine.markDelivered(file) }

        try fixture.rename("inbox/Alex.md", to: "people/Alex Rivera.md")
        await engine.scan(now: date("2026-11-08T09:43:33-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T10:30:00-07:00"))
        let lines = try await fixture.outboxLines(engine)
        #expect(lines.count == 1)
        #expect(lines[0]["change"] as? String == "renamed")
        #expect(lines[0]["previous_path"] as? String == "inbox/Alex.md")
        #expect(lines[0]["path"] as? String == "people/Alex Rivera.md")
        #expect(lines[0]["text"] as? String == "Alex likes rivers.\n")
        #expect(lines[0]["changed_at"] as? String == "2026-11-08T09:43:33-07:00")
    }

    /// Two notes known to the journal and delivered, with the scan that saw them at 09:30.
    private func deliveredPair(_ fixture: Fixture) async throws -> ObsidianEngine {
        try fixture.write("a.md", "the note", at: date("2026-11-08T08:00:00-07:00"))
        try fixture.write("linker.md", "see [[a]]", at: date("2026-11-08T08:00:00-07:00"))
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: date("2026-11-08T09:30:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T09:31:00-07:00"))
        for file in await engine.outboxFiles() { await engine.markDelivered(file) }
        return engine
    }

    @Test func aRenameLandsInTheEarlierWindowOfAnEditInItsScan() async throws {
        let fixture = try Fixture()
        let engine = try await deliveredPair(fixture)

        try fixture.rename("a.md", to: "b.md")
        try fixture.write("linker.md", "see [[b]]", at: date("2026-11-08T09:44:50-07:00"))
        try fixture.write("later.md", "also this scan", at: date("2026-11-08T09:45:05-07:00"))
        await engine.scan(now: date("2026-11-08T09:45:20-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T10:30:00-07:00"))

        let lines = try await fixture.outboxLines(engine)
        let rename = try #require(line(lines, "b.md"))
        let edit = try #require(line(lines, "linker.md"))
        #expect(rename["change"] as? String == "renamed")
        #expect(rename["changed_at"] as? String == "2026-11-08T09:44:50-07:00")
        #expect(rename["observed_at"] as? String == "2026-11-08T09:45:20-07:00")
        #expect(edit["changed_at"] as? String == "2026-11-08T09:44:50-07:00")
        let windows = await engine.outboxFiles().map(\.window.segment)
        #expect(windows.first == "094000_300")
    }

    @Test func aRenameTakesTheEarliestEditHoweverManyThereAre() async throws {
        let fixture = try Fixture()
        let engine = try await deliveredPair(fixture)

        try fixture.rename("a.md", to: "b.md")
        try fixture.write("linker.md", "see [[b]]", at: date("2026-11-08T09:44:59-07:00"))
        try fixture.write("other.md", "first sight", at: date("2026-11-08T09:41:10-07:00"))
        await engine.scan(now: date("2026-11-08T09:45:20-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T10:30:00-07:00"))
        let rename = try #require(line(try await fixture.outboxLines(engine), "b.md"))
        #expect(rename["changed_at"] as? String == "2026-11-08T09:41:10-07:00")
    }

    @Test func aRenameWithAnEditOfItsOwnAnchorsAPlainRename() async throws {
        let fixture = try Fixture()
        let engine = try await deliveredPair(fixture)

        try fixture.rename("a.md", to: "b.md")
        try fixture.rename("linker.md", to: "moved.md")
        try fixture.write("moved.md", "see [[b]]", at: date("2026-11-08T09:44:50-07:00"))
        await engine.scan(now: date("2026-11-08T09:45:20-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T10:30:00-07:00"))
        let lines = try await fixture.outboxLines(engine)
        #expect(line(lines, "moved.md")?["changed_at"] as? String == "2026-11-08T09:44:50-07:00")
        #expect(line(lines, "b.md")?["changed_at"] as? String == "2026-11-08T09:44:50-07:00")
    }

    @Test func anEditNotNewerThanThePreviousScanDoesNotMoveARename() async throws {
        let fixture = try Fixture()
        let engine = try await deliveredPair(fixture)

        try fixture.rename("a.md", to: "b.md")
        // Restored by a sync tool with an mtime from before the 09:30 scan.
        try fixture.write("linker.md", "see [[b]] restored", at: date("2026-11-08T09:20:00-07:00"))
        await engine.scan(now: date("2026-11-08T09:45:20-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T10:30:00-07:00"))
        let rename = try #require(line(try await fixture.outboxLines(engine), "b.md"))
        #expect(rename["changed_at"] as? String == "2026-11-08T09:45:20-07:00")
    }

    @Test func aTouchOrAFutureMtimeDoesNotMoveARename() async throws {
        let fixture = try Fixture()
        let engine = try await deliveredPair(fixture)

        try fixture.rename("a.md", to: "b.md")
        try fixture.setMtime("linker.md", date("2026-11-08T09:44:50-07:00")) // same bytes
        try fixture.write("future.md", "from a fast clock", at: date("2026-11-08T09:59:00-07:00"))
        await engine.scan(now: date("2026-11-08T09:45:20-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T10:30:00-07:00"))
        let rename = try #require(line(try await fixture.outboxLines(engine), "b.md"))
        #expect(rename["changed_at"] as? String == "2026-11-08T09:45:20-07:00")
    }

    @Test func thePreviousScanTimeSurvivesTheAppBeingOff() async throws {
        let fixture = try Fixture()
        _ = try await deliveredPair(fixture)

        try fixture.rename("a.md", to: "b.md")
        try fixture.write("linker.md", "see [[b]]", at: date("2026-11-08T09:44:50-07:00"))
        let reopened = await fixture.makeEngine()
        await reopened.scan(now: date("2026-11-08T12:00:00-07:00"))
        await reopened.closeDueWindows(now: date("2026-11-08T13:00:00-07:00"))
        let rename = try #require(line(try await fixture.outboxLines(reopened), "b.md"))
        #expect(rename["changed_at"] as? String == "2026-11-08T09:44:50-07:00")
    }

    @Test func aRenameWithNothingElseInItsScanKeepsTheObservedTime() async throws {
        let fixture = try Fixture()
        let engine = try await deliveredPair(fixture)

        try fixture.rename("a.md", to: "b.md")
        await engine.scan(now: date("2026-11-08T09:45:20-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T10:30:00-07:00"))
        let rename = try #require(line(try await fixture.outboxLines(engine), "b.md"))
        #expect(rename["changed_at"] as? String == "2026-11-08T09:45:20-07:00")
    }

    @Test func renameWithAnEditTakesTheChangedRule() async throws {
        let fixture = try Fixture()
        try fixture.write("a.md", "one", at: date("2026-11-08T08:00:00-07:00"))
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: date("2026-11-08T08:30:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T09:00:00-07:00"))
        for file in await engine.outboxFiles() { await engine.markDelivered(file) }

        try fixture.rename("a.md", to: "b.md")
        try fixture.write("b.md", "two", at: date("2026-11-08T09:40:15-07:00"))
        await engine.scan(now: date("2026-11-08T09:43:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T10:30:00-07:00"))
        let lines = try await fixture.outboxLines(engine)
        #expect(lines.count == 1)
        #expect(lines[0]["change"] as? String == "renamed")
        #expect(lines[0]["text"] as? String == "two")
        #expect(lines[0]["changed_at"] as? String == "2026-11-08T09:40:15-07:00")
    }

    @Test func aDeleteThenCreateIsPairedByContent() async throws {
        let fixture = try Fixture()
        try fixture.write("old.md", "same words", at: date("2026-11-08T08:00:00-07:00"))
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: date("2026-11-08T08:30:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T09:00:00-07:00"))
        for file in await engine.outboxFiles() { await engine.markDelivered(file) }

        // The new file exists before the old goes, so it can't share the old inode.
        try fixture.write("new.md", "same words", at: date("2026-11-08T08:00:00-07:00"))
        try fixture.delete("old.md")
        await engine.scan(now: date("2026-11-08T09:30:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        let lines = try await fixture.outboxLines(engine)
        #expect(lines.count == 1)
        #expect(lines[0]["change"] as? String == "renamed")
        #expect(lines[0]["previous_path"] as? String == "old.md")
        #expect(lines[0]["path"] as? String == "new.md")
    }

    @Test func deleteIsHeldOneScanAndStampedWhenFirstMissed() async throws {
        let fixture = try Fixture()
        try fixture.write("gone.md", "bye", at: date("2026-11-08T08:00:00-07:00"))
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: date("2026-11-08T08:30:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T09:00:00-07:00"))
        for file in await engine.outboxFiles() { await engine.markDelivered(file) }

        try fixture.delete("gone.md")
        await engine.scan(now: date("2026-11-08T09:44:33-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T11:00:00-07:00"))
        #expect(try await fixture.outboxLines(engine).isEmpty)

        await engine.scan(now: date("2026-11-08T09:47:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T11:00:00-07:00"))
        let lines = try await fixture.outboxLines(engine)
        #expect(lines.count == 1)
        #expect(lines[0]["change"] as? String == "removed")
        #expect(lines[0]["path"] as? String == "gone.md")
        #expect(lines[0]["changed_at"] as? String == "2026-11-08T09:44:33-07:00")
        #expect(lines[0]["observed_at"] as? String == "2026-11-08T09:44:33-07:00")
        #expect(lines[0]["text"] is NSNull)
        #expect(lines[0]["content_hash"] is NSNull)
    }

    @Test func aDeleteThenCreateAcrossTwoScansIsARename() async throws {
        let fixture = try Fixture()
        try fixture.write("old.md", "same words", at: date("2026-11-08T08:00:00-07:00"))
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: date("2026-11-08T08:30:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T09:00:00-07:00"))
        for file in await engine.outboxFiles() { await engine.markDelivered(file) }

        try fixture.delete("old.md")
        await engine.scan(now: date("2026-11-08T09:00:00-07:00"))
        try fixture.write("elsewhere/new.md", "same words", at: date("2026-11-08T08:00:00-07:00"))
        await engine.scan(now: date("2026-11-08T09:01:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        let lines = try await fixture.outboxLines(engine)
        #expect(lines.count == 1)
        #expect(lines[0]["change"] as? String == "renamed")
        #expect(lines[0]["previous_path"] as? String == "old.md")
    }

    @Test func onlyOneLinePerNotePerWindow() async throws {
        let fixture = try Fixture()
        try fixture.write("a.md", "v1", at: date("2026-11-08T09:40:05-07:00"))
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: date("2026-11-08T09:40:30-07:00"))
        try fixture.write("a.md", "v2", at: date("2026-11-08T09:42:00-07:00"))
        await engine.scan(now: date("2026-11-08T09:43:00-07:00"))
        try fixture.write("a.md", "v3", at: date("2026-11-08T09:44:00-07:00"))
        await engine.scan(now: date("2026-11-08T09:44:30-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        let lines = try await fixture.outboxLines(engine)
        #expect(lines.count == 1)
        #expect(lines[0]["text"] as? String == "v3")
        #expect(await engine.snapshot().waiting == 1)
    }

    @Test func aRenamedNoteEditedInItsWindowStaysARenameWithLatestText() async throws {
        let fixture = try Fixture()
        try fixture.write("a.md", "one", at: date("2026-11-08T08:00:00-07:00"))
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: date("2026-11-08T08:30:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T09:00:00-07:00"))
        for file in await engine.outboxFiles() { await engine.markDelivered(file) }

        try fixture.rename("a.md", to: "b.md")
        await engine.scan(now: date("2026-11-08T09:40:30-07:00"))
        try fixture.write("b.md", "two", at: date("2026-11-08T09:41:00-07:00"))
        await engine.scan(now: date("2026-11-08T09:42:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        let lines = try await fixture.outboxLines(engine)
        #expect(lines.count == 1)
        #expect(lines[0]["change"] as? String == "renamed")
        #expect(lines[0]["text"] as? String == "two")
    }

    @Test func aNoteSeenAndRemovedBeforeSendingLeavesNothing() async throws {
        let fixture = try Fixture()
        try fixture.write("a.md", "fleeting", at: date("2026-11-08T09:40:05-07:00"))
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: date("2026-11-08T09:40:30-07:00"))
        try fixture.delete("a.md")
        await engine.scan(now: date("2026-11-08T09:41:30-07:00"))
        await engine.scan(now: date("2026-11-08T09:42:30-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        #expect(try await fixture.outboxLines(engine).isEmpty)
        #expect(await engine.snapshot().waiting == 0)
    }

    @Test func aChangeToAnAlreadySentWindowMovesLater() async throws {
        let fixture = try Fixture()
        try fixture.write("a.md", "v1", at: date("2026-11-08T09:40:05-07:00"))
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: date("2026-11-08T09:40:30-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T09:46:31-07:00"))
        for file in await engine.outboxFiles() { await engine.markDelivered(file) }

        try fixture.write("a.md", "v2", at: date("2026-11-08T09:44:00-07:00"))
        await engine.scan(now: date("2026-11-08T09:47:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        let lines = try await fixture.outboxLines(engine)
        #expect(lines.count == 1)
        #expect(lines[0]["changed_at"] as? String == "2026-11-08T09:47:00-07:00")
        #expect(lines[0]["observed_at"] as? String == "2026-11-08T09:47:00-07:00")
    }

    @Test func aDeleteFirstMissedInASentWindowUsesTheConfirmingScan() async throws {
        let fixture = try Fixture()
        try fixture.write("a.md", "v1", at: date("2026-11-08T09:40:05-07:00"))
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: date("2026-11-08T09:40:30-07:00"))

        try fixture.delete("a.md")
        // First missed inside the note's window, confirmed after that window has been sent.
        await engine.scan(now: date("2026-11-08T09:44:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T09:46:31-07:00"))
        for file in await engine.outboxFiles() { await engine.markDelivered(file) }
        await engine.scan(now: date("2026-11-08T09:50:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T11:00:00-07:00"))
        let lines = try await fixture.outboxLines(engine)
        #expect(lines.count == 1)
        #expect(lines[0]["change"] as? String == "removed")
        #expect(lines[0]["changed_at"] as? String == "2026-11-08T09:50:00-07:00")
    }

    @Test func aGoneVaultReportsNothing() async throws {
        let fixture = try Fixture()
        try fixture.write("a.md", "v1", at: date("2026-11-08T08:00:00-07:00"))
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: date("2026-11-08T08:30:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T09:00:00-07:00"))
        for file in await engine.outboxFiles() { await engine.markDelivered(file) }

        let aside = fixture.base.appendingPathComponent("moved-away")
        try FileManager.default.moveItem(at: fixture.root, to: aside)
        var snap = await engine.scan(now: date("2026-11-08T09:30:00-07:00"))
        #expect(snap.vaultUnreadable)
        snap = await engine.scan(now: date("2026-11-08T09:40:00-07:00"))
        #expect(snap.vaultUnreadable)
        await engine.closeDueWindows(now: date("2026-11-08T11:00:00-07:00"))
        #expect(try await fixture.outboxLines(engine).isEmpty)

        // A folder with no .obsidian is no better than a missing one.
        try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: true)
        snap = await engine.scan(now: date("2026-11-08T11:30:00-07:00"))
        #expect(snap.vaultUnreadable)
        await engine.closeDueWindows(now: date("2026-11-08T12:00:00-07:00"))
        #expect(try await fixture.outboxLines(engine).isEmpty)

        try FileManager.default.removeItem(at: fixture.root)
        try FileManager.default.moveItem(at: aside, to: fixture.root)
        snap = await engine.scan(now: date("2026-11-08T13:00:00-07:00"))
        #expect(snap.vaultUnreadable == false)
        await engine.closeDueWindows(now: date("2026-11-08T14:00:00-07:00"))
        #expect(try await fixture.outboxLines(engine).isEmpty)
    }

    @Test func creatingAnEngineTouchesNothingUntilItLoads() async throws {
        let fixture = try Fixture()
        let engine = ObsidianEngine(directory: fixture.store)
        #expect(!FileManager.default.fileExists(atPath: fixture.store.path))
        await engine.load()
        #expect(FileManager.default.fileExists(atPath: fixture.store.appendingPathComponent("pending").path))
    }

    @Test(arguments: [0o444, 0o000])
    func aFolderThatCantBeListedInFullIsNotADelete(mode: Int) async throws {
        let fixture = try Fixture()
        try fixture.write("folder/inside.md", "text", at: date("2026-11-08T08:00:00-07:00"))
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: date("2026-11-08T08:30:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T09:00:00-07:00"))
        for file in await engine.outboxFiles() { await engine.markDelivered(file) }

        try fixture.setPermissions("folder", mode)
        defer { try? fixture.setPermissions("folder", 0o755) }
        await engine.scan(now: date("2026-11-08T09:30:00-07:00"))
        let during = await engine.scan(now: date("2026-11-08T09:40:00-07:00"))
        #expect(during.partUnreadable)
        await engine.closeDueWindows(now: date("2026-11-08T11:00:00-07:00"))
        #expect(try await fixture.outboxLines(engine).isEmpty)

        try fixture.setPermissions("folder", 0o755)
        await engine.scan(now: date("2026-11-08T11:30:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T13:00:00-07:00"))
        #expect(try await fixture.outboxLines(engine).isEmpty)
    }

    private func deliveredNote(_ fixture: Fixture, _ path: String = "old.md", _ text: String = "same words") async throws -> ObsidianEngine {
        try fixture.write(path, text, at: date("2026-11-08T08:00:00-07:00"))
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: date("2026-11-08T08:30:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T09:00:00-07:00"))
        for file in await engine.outboxFiles() { await engine.markDelivered(file) }
        return engine
    }

    @Test func aHeldDeleteWaitsWhileAPlaceholderCouldBeItsNewName() async throws {
        let fixture = try Fixture()
        let engine = try await deliveredNote(fixture)

        try fixture.rename("old.md", to: "new.md")
        fixture.walkHook.value = { walk in walk.notes["new.md"]?.isPlaceholder = true }
        await engine.scan(now: date("2026-11-08T09:30:00-07:00"))
        await engine.scan(now: date("2026-11-08T09:40:00-07:00"))
        let held = await engine.scan(now: date("2026-11-08T09:50:00-07:00"))
        // An iCloud placeholder holding a rename/delete is not an unreadable vault fault.
        #expect(!held.partUnreadable)
        #expect(held.notOnDevice == 1)
        await engine.closeDueWindows(now: date("2026-11-08T11:00:00-07:00"))
        #expect(try await fixture.outboxLines(engine).isEmpty)

        fixture.walkHook.value = nil
        await engine.scan(now: date("2026-11-08T11:30:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T13:00:00-07:00"))
        let lines = try await fixture.outboxLines(engine)
        #expect(lines.count == 1)
        #expect(lines[0]["change"] as? String == "renamed")
        #expect(lines[0]["previous_path"] as? String == "old.md")
    }

    @Test func aHeldDeleteWaitsWhileAFolderWithNoRowsCantBeSeen() async throws {
        let fixture = try Fixture()
        let engine = try await deliveredNote(fixture)

        try fixture.delete("old.md")
        fixture.walkHook.value = { walk in walk.unreachableDirectories.insert("elsewhere") }
        await engine.scan(now: date("2026-11-08T09:30:00-07:00"))
        let held = await engine.scan(now: date("2026-11-08T09:40:00-07:00"))
        #expect(!held.partUnreadable)
        await engine.closeDueWindows(now: date("2026-11-08T11:00:00-07:00"))
        #expect(try await fixture.outboxLines(engine).isEmpty)

        // Genuine directory read failure DOES mark partUnreadable while keeping the delete held.
        fixture.walkHook.value = { walk in
            walk.unreachableDirectories.insert("elsewhere")
            walk.failedDirectories.insert("elsewhere")
        }
        let failed = await engine.scan(now: date("2026-11-08T11:10:00-07:00"))
        #expect(failed.partUnreadable)

        fixture.walkHook.value = nil
        await engine.scan(now: date("2026-11-08T11:30:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T13:00:00-07:00"))
        let lines = try await fixture.outboxLines(engine)
        #expect(lines.count == 1)
        #expect(lines[0]["change"] as? String == "removed")
        #expect(lines[0]["changed_at"] as? String == "2026-11-08T09:30:00-07:00")
    }

    @Test func aDeletedRenameDoesNotOverwriteANewNoteAtTheOldPath() async throws {
        let fixture = try Fixture()
        let engine = try await deliveredNote(fixture, "a.md", "original")

        try fixture.rename("a.md", to: "b.md")
        await engine.scan(now: date("2026-11-08T09:40:30-07:00"))
        try fixture.write("a.md", "a new note here", at: date("2026-11-08T09:40:45-07:00"))
        await engine.scan(now: date("2026-11-08T09:41:00-07:00"))
        try fixture.delete("b.md")
        await engine.scan(now: date("2026-11-08T09:42:00-07:00"))
        await engine.scan(now: date("2026-11-08T09:43:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        let lines = try await fixture.outboxLines(engine)
        #expect(lines.count == 1)
        #expect(lines[0]["path"] as? String == "a.md")
        #expect(lines[0]["change"] as? String == "changed")
        #expect(lines[0]["text"] as? String == "a new note here")
    }

    @Test func anUnreadableNewNameDoesNotBecomeADeletePairedByFileID() async throws {
        let fixture = try Fixture()
        let engine = try await deliveredNote(fixture)

        try fixture.rename("old.md", to: "new.md")
        try fixture.setPermissions("new.md", 0o000)
        defer { try? fixture.setPermissions("new.md", 0o644) }
        await engine.scan(now: date("2026-11-08T09:30:00-07:00"))
        await engine.scan(now: date("2026-11-08T09:40:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T11:00:00-07:00"))
        #expect(try await fixture.outboxLines(engine).isEmpty)

        try fixture.setPermissions("new.md", 0o644)
        await engine.scan(now: date("2026-11-08T11:30:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T13:00:00-07:00"))
        let lines = try await fixture.outboxLines(engine)
        #expect(lines.count == 1)
        #expect(lines[0]["change"] as? String == "renamed")
    }

    @Test func anUnreadableNewNameDoesNotBecomeADeletePairedByContent() async throws {
        let fixture = try Fixture()
        let engine = try await deliveredNote(fixture)

        try fixture.write("new.md", "same words", at: date("2026-11-08T08:00:00-07:00"))
        try fixture.delete("old.md")
        try fixture.setPermissions("new.md", 0o000)
        defer { try? fixture.setPermissions("new.md", 0o644) }
        await engine.scan(now: date("2026-11-08T09:30:00-07:00"))
        await engine.scan(now: date("2026-11-08T09:40:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T11:00:00-07:00"))
        #expect(try await fixture.outboxLines(engine).isEmpty)

        try fixture.setPermissions("new.md", 0o644)
        await engine.scan(now: date("2026-11-08T11:30:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T13:00:00-07:00"))
        let lines = try await fixture.outboxLines(engine)
        #expect(lines.count == 1)
        #expect(lines[0]["change"] as? String == "renamed")
    }

    @Test func aPlaceholderOfAnotherSizeDoesNotHoldADelete() async throws {
        let fixture = try Fixture()
        let engine = try await deliveredNote(fixture)

        try fixture.delete("old.md")
        try fixture.write("never-local.md", "a different length entirely", at: date("2026-11-08T08:00:00-07:00"))
        fixture.walkHook.value = { walk in walk.notes["never-local.md"]?.isPlaceholder = true }
        await engine.scan(now: date("2026-11-08T09:30:00-07:00"))
        let snap = await engine.scan(now: date("2026-11-08T09:40:00-07:00"))
        #expect(!snap.partUnreadable)
        await engine.closeDueWindows(now: date("2026-11-08T11:00:00-07:00"))
        #expect(try await fixture.outboxLines(engine).first?["change"] as? String == "removed")
    }

    @Test func anUnreadableNoteOfAnotherSizeShowsAttentionAndDoesNotHoldADelete() async throws {
        let fixture = try Fixture()
        let engine = try await deliveredNote(fixture)

        try fixture.delete("old.md")
        try fixture.write("locked.md", "a different length entirely", at: date("2026-11-08T08:00:00-07:00"))
        try fixture.setPermissions("locked.md", 0o000)
        defer { try? fixture.setPermissions("locked.md", 0o644) }
        await engine.scan(now: date("2026-11-08T09:30:00-07:00"))
        let snap = await engine.scan(now: date("2026-11-08T09:40:00-07:00"))
        #expect(snap.partUnreadable)
        await engine.closeDueWindows(now: date("2026-11-08T11:00:00-07:00"))
        let lines = try await fixture.outboxLines(engine)
        #expect(lines.count == 1)
        #expect(lines[0]["change"] as? String == "removed")
        #expect(lines[0]["path"] as? String == "old.md")
    }

    @Test func aNoteMovedAfterGrowingPastTheLimitIsNotADelete() async throws {
        let fixture = try Fixture()
        let engine = try await deliveredNote(fixture)

        try fixture.rename("old.md", to: "moved.md")
        try fixture.write("moved.md", String(repeating: "x", count: ObsidianWire.maxNoteBytes + 1))
        await engine.scan(now: date("2026-11-08T09:30:00-07:00"))
        let snap = await engine.scan(now: date("2026-11-08T09:40:00-07:00"))
        #expect(snap.tooLarge == 1)
        await engine.closeDueWindows(now: date("2026-11-08T11:00:00-07:00"))
        #expect(try await fixture.outboxLines(engine).isEmpty)
    }

    @Test func aClockMovedBackDoesNotHoldAChange() async throws {
        let fixture = try Fixture()
        try fixture.write("a.md", "v1", at: date("2026-11-08T10:01:00-07:00"))
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: date("2026-11-08T10:02:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T10:06:31-07:00"))
        for file in await engine.outboxFiles() { await engine.markDelivered(file) }

        // The window sent is 10:00; the clock now reads an hour before it.
        try fixture.write("a.md", "v2", at: date("2026-11-08T08:59:00-07:00"))
        await engine.scan(now: date("2026-11-08T09:00:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T09:30:00-07:00"))
        let lines = try await fixture.outboxLines(engine)
        #expect(lines.count == 1)
        #expect(lines[0]["text"] as? String == "v2")
        #expect(lines[0]["changed_at"] as? String == "2026-11-08T09:00:00-07:00")
    }

    @Test func aChangeSeenInsideTheSentWindowWaitsForTheNextScan() async throws {
        let fixture = try Fixture()
        try fixture.write("a.md", "v1", at: date("2026-11-08T09:40:05-07:00"))
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: date("2026-11-08T09:41:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T09:46:31-07:00"))
        for file in await engine.outboxFiles() { await engine.markDelivered(file) }

        // Clock back into the sent window: one line per note per window still holds.
        try fixture.write("a.md", "v2", at: date("2026-11-08T09:42:30-07:00"))
        await engine.scan(now: date("2026-11-08T09:43:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T09:46:31-07:00"))
        #expect(try await fixture.outboxLines(engine).isEmpty)

        await engine.scan(now: date("2026-11-08T09:47:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        let lines = try await fixture.outboxLines(engine)
        #expect(lines.count == 1)
        #expect(lines[0]["text"] as? String == "v2")
        #expect(lines[0]["changed_at"] as? String == "2026-11-08T09:47:00-07:00")
    }

    @Test func aPureRenameIsNeverStampedBeforeTheNotesLatestChange() async throws {
        let fixture = try Fixture()
        try fixture.write("a.md", "v1", at: date("2026-11-08T09:59:30-07:00"))
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: date("2026-11-08T10:00:00-07:00"))

        try fixture.rename("a.md", to: "b.md")
        await engine.scan(now: date("2026-11-08T09:50:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T11:00:00-07:00"))
        let rename = try #require(line(try await fixture.outboxLines(engine), "b.md"))
        #expect(rename["changed_at"] as? String == "2026-11-08T09:59:30-07:00")
        #expect(rename["observed_at"] as? String == "2026-11-08T09:50:00-07:00")
    }

    @Test func aVaultsTableSurvivesSwitchingAndCancelAndFindsADeleteLater() async throws {
        let fixture = try Fixture()
        let engine = try await deliveredNote(fixture, "kept.md")
        let tables = fixture.store.appendingPathComponent("tables", isDirectory: true)
        #expect(try FileManager.default.contentsOfDirectory(atPath: tables.path).count == 1)

        let other = fixture.base.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createDirectory(at: other.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        try Data("second vault".utf8).write(to: other.appendingPathComponent("second.md"))
        await engine.adoptVault(root: other, name: "Other")
        await engine.scan(now: date("2026-11-08T09:10:00-07:00"))
        await engine.discardUnsentVault()
        #expect(try FileManager.default.contentsOfDirectory(atPath: tables.path).count == 1)

        // While another vault was chosen and cancelled, a note in the first was deleted.
        try fixture.delete("kept.md")
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.scan(now: date("2026-11-08T09:30:00-07:00"))
        await engine.scan(now: date("2026-11-08T09:40:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T11:00:00-07:00"))
        let lines = try await fixture.outboxLines(engine)
        #expect(lines.count == 1)
        #expect(lines[0]["change"] as? String == "removed")
        #expect(lines[0]["path"] as? String == "kept.md")
        #expect(await engine.currentState().firstSendCleared)
    }

    @Test func aNoteMissingFromAVaultSwitchedAwayIsStillItsOwn() async throws {
        let fixture = try Fixture()
        let engine = try await deliveredNote(fixture, "kept.md")
        let other = fixture.base.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createDirectory(at: other.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        await engine.adoptVault(root: other, name: "Other")
        await engine.setFirstSendCleared()
        // The second vault has nothing in it; the first's rows must not read as missing here.
        await engine.scan(now: date("2026-11-08T09:30:00-07:00"))
        await engine.scan(now: date("2026-11-08T09:40:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T11:00:00-07:00"))
        #expect(try await fixture.outboxLines(engine).isEmpty)
    }

    @Test func theSamePathInTwoVaultsIsTwoWaitingChanges() async throws {
        let fixture = try Fixture()
        try fixture.write("same.md", "from notes", at: date("2026-11-08T09:40:05-07:00"))
        let other = fixture.base.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createDirectory(at: other.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        let note = other.appendingPathComponent("same.md")
        try Data("from other".utf8).write(to: note)
        try FileManager.default.setAttributes([.modificationDate: date("2026-11-08T09:40:05-07:00")], ofItemAtPath: note.path)
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: date("2026-11-08T09:41:00-07:00"))
        await engine.adoptVault(root: other, name: "Other")
        await engine.setFirstSendCleared()
        await engine.scan(now: date("2026-11-08T09:42:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        let lines = try await fixture.outboxLines(engine)
        #expect(Set(lines.compactMap { $0["vault"] as? String }) == ["Notes", "Other"])
    }

    @Test func aPendingEntryThatCantBeReadKeepsItsWindow() async throws {
        let fixture = try Fixture()
        try fixture.write("a.md", "keep me", at: date("2026-11-08T09:40:05-07:00"))
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: date("2026-11-08T09:41:00-07:00"))
        let entry = try #require(try fixture.pendingEntryFiles().first)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: entry.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: entry.path) }

        await engine.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        #expect(await engine.outboxFiles().isEmpty)
        #expect(await engine.snapshot().waiting == 1)

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: entry.path)
        await engine.closeDueWindows(now: date("2026-11-08T10:01:00-07:00"))
        #expect(try await fixture.outboxLines(engine).compactMap { $0["text"] as? String } == ["keep me"])
    }

    @Test func aPendingEntryThatCantBeDecodedIsDroppedAndTheRestGo() async throws {
        let fixture = try Fixture()
        try fixture.write("a.md", "one", at: date("2026-11-08T09:40:05-07:00"))
        try fixture.write("b.md", "two", at: date("2026-11-08T09:40:05-07:00"))
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: date("2026-11-08T09:41:00-07:00"))
        let entry = try #require(try fixture.pendingEntryFiles().first)
        try Data("not an entry".utf8).write(to: entry)

        await engine.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        #expect(try await fixture.outboxLines(engine).count == 1)
        #expect(await engine.snapshot().waiting == 1)
    }

    @Test func nothingLeavesPendingUntilTheFirstSendIsCleared() async throws {
        let fixture = try Fixture()
        try fixture.write("a.md", "one", at: date("2026-11-08T09:40:05-07:00"))
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.scan(now: date("2026-11-08T09:41:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T11:00:00-07:00"))
        #expect(await engine.outboxFiles().isEmpty)
        await engine.setFirstSendCleared()
        await engine.closeDueWindows(now: date("2026-11-08T11:00:00-07:00"))
        #expect(await engine.outboxFiles().count == 1)
    }

    @Test func tooLargeNotesAreCountedAndNotSent() async throws {
        let fixture = try Fixture()
        try fixture.write("big.md", String(repeating: "x", count: ObsidianWire.maxNoteBytes + 1))
        try fixture.write("ok.md", "fine")
        // Passes the size check but escapes past the file limit.
        try fixture.writeData("control.md", Data(repeating: 0x01, count: 2 * 1024 * 1024))
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        let snap = await engine.scan(now: date("2026-11-08T10:00:00-07:00"))
        #expect(snap.tooLarge == 2)
        await engine.closeDueWindows(now: date("2026-11-09T00:00:00-07:00"))
        let paths = try await fixture.outboxLines(engine).compactMap { $0["path"] as? String }
        #expect(paths == ["ok.md"])
    }

    @Test func invalidUTF8IsReadWithReplacementCharacters() async throws {
        let fixture = try Fixture()
        try fixture.writeData("latin.md", Data([0x61, 0xE9, 0x62]))
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: date("2026-11-08T10:00:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-09T00:00:00-07:00"))
        let first = try #require(try await fixture.outboxLines(engine).first)
        let text = "a\u{FFFD}b"
        #expect(first["text"] as? String == text)
        #expect(first["content_hash"] as? String == ObsidianWire.sha256Hex(Data(text.utf8)))
    }

    @Test func aNameTheJournalRefusesIsSkipped() async throws {
        let fixture = try Fixture()
        try fixture.write("good.md", "g")
        try fixture.write("bad\\name.md", "b")
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: date("2026-11-08T10:00:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-09T00:00:00-07:00"))
        #expect(try await fixture.outboxLines(engine).compactMap { $0["path"] as? String } == ["good.md"])
    }

    @Test func theTableSurvivesTurningOffAndOnAndRestarting() async throws {
        let fixture = try Fixture()
        try fixture.write("a.md", "v1", at: date("2026-11-08T08:00:00-07:00"))
        var engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: date("2026-11-08T08:30:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T09:00:00-07:00"))
        for file in await engine.outboxFiles() { await engine.markDelivered(file) }
        await engine.setEnabled(false)

        engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: date("2026-11-08T10:00:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T11:00:00-07:00"))
        #expect(try await fixture.outboxLines(engine).isEmpty)
    }

    @Test func outboxDeliversOldestWindowFirstAcrossDays() async throws {
        let fixture = try Fixture()
        try fixture.write("old.md", "o", at: date("2026-11-01T08:02:00-07:00"))
        try fixture.write("new.md", "n", at: date("2026-11-08T08:02:00-07:00"))
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: date("2026-11-08T09:00:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        let order = await engine.outboxFiles().map(\.window.day)
        #expect(order == ["20261101", "20261108"])
    }

    @Test func aRowNeverReportedLeavesNoRemovedLine() async throws {
        let fixture = try Fixture()
        try fixture.write("big.md", String(repeating: "x", count: ObsidianWire.maxNoteBytes + 1), at: date("2026-11-08T08:00:00-07:00"))
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: date("2026-11-08T08:30:00-07:00"))
        try fixture.delete("big.md")
        await engine.scan(now: date("2026-11-08T09:00:00-07:00"))
        await engine.scan(now: date("2026-11-08T09:30:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T11:00:00-07:00"))
        #expect(try await fixture.outboxLines(engine).isEmpty)
    }
}

/// A journal that answers as each test scripts it.
private final class FakeJournal: ObsidianJournalTransport, @unchecked Sendable {
    let capabilitiesAnswer = Locked<[String]>([])
    let vaultsAnswer = Locked<[ObsidianJournalVault]>([])
    let outcomes = Locked<[FolderSyncAnswer]>([])
    let sent = Locked<[String]>([])
    let serverURLs = Locked<[String]>([])
    let capabilityFails = Locked(false)
    let vaultsHook = Locked<(@Sendable () async -> Void)?>(nil)
    let sendHook = Locked<(@Sendable () async -> Void)?>(nil)

    func capabilities(serverURL: String) async throws -> [String] {
        serverURLs.mutate { $0.append(serverURL) }
        if capabilityFails.value { throw URLError(.cannotConnectToHost) }
        return capabilitiesAnswer.value
    }

    func vaults(serverURL: String) async throws -> [ObsidianJournalVault] {
        let answer = vaultsAnswer.value
        await vaultsHook.value?()
        return answer
    }

    func send(
        file: ObsidianOutboxFile,
        serverURL: String,
        stagingDirectory: URL,
        isCurrent: @Sendable () async -> Bool
    ) async -> FolderSyncAnswer {
        guard await isCurrent() else { return .retry }
        sent.mutate { $0.append(file.url.lastPathComponent) }
        await sendHook.value?()
        var outcome: FolderSyncAnswer = .delivered
        outcomes.mutate {
            if !$0.isEmpty { outcome = $0.removeFirst() }
        }
        return outcome
    }
}

@MainActor
@Suite("Obsidian source delivery")
struct ObsidianDeliveryTests {
    private let t0 = date("2026-11-08T10:00:00-07:00")

    private func outcome(_ status: Int, _ body: String) -> FolderSyncAnswer {
        ObsidianDelivery.classify(statusCode: status, body: Data(body.utf8))
    }

    @Test func theAnswersTableIsHonoured() {
        #expect(outcome(200, #"{"status":"ok"}"#) == .delivered)
        #expect(outcome(200, #"{"status":"duplicate"}"#) == .delivered)
        #expect(outcome(200, #"{"status":"collision"}"#) == .delivered)
        #expect(outcome(500, #"{"status":"failed","reason_code":"segment_removed"}"#) == .delivered)
        #expect(outcome(409, #"{"reason_code":"obsidian_note_ahead"}"#) == .ahead)
        #expect(outcome(422, #"{"reason_code":"obsidian_note_invalid"}"#) == .invalid)
        #expect(outcome(500, #"{"reason_code":"anything_else"}"#) == .retry)
        #expect(outcome(200, "not json") == .retry)
        #expect(outcome(200, #"{"status":"something_new"}"#) == .retry)
    }

    /// The journal keeps its own memory in place of a note file, so these are its real answers.
    @Test func theJournalsRealAnswersAreDeliveredOverTheRealClient() async throws {
        let bodies = [
            #"{"status":"ok","segment":"094000_300","files":["note_transcript.md"],"bytes":60,"file_descriptors":[{"submitted":"note_transcript.md","written":"note_transcript.md","size":60,"sha256":"aaaa","disposition":"written"}],"meta":{}}"#,
            #"{"status":"duplicate","existing_segment":"094000_300","message":"Nothing new in this file","file_descriptors":[],"meta":{}}"#,
        ]
        for body in bodies {
            let fixture = try Fixture()
            let staging = fixture.base.appendingPathComponent("staging", isDirectory: true)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            let note = fixture.base.appendingPathComponent("obsidian_abc.jsonl")
            try Data("{}\n".utf8).write(to: note)
            let store = ObserverURLProtocolStore()
            let client = UploadClient(sessionConfiguration: observerURLProtocolConfiguration(store: store))
            store.registerRoute(path: "/app/devices/ingest", body: body)
            let answer = await client.send(
                file: ObsidianOutboxFile(url: note, window: ObsidianWindow(day: "20261108", segment: "094000_300")),
                serverURL: "http://journal.example", stagingDirectory: staging, isCurrent: { true }
            )
            #expect(answer == .delivered)
        }
    }

    @Test func scanIntervalScalesPastSixHundredMillisecondsAndCaps() {
        #expect(ObsidianVaultSource.scanInterval(afterScanTaking: 0.2) == 60)
        #expect(ObsidianVaultSource.scanInterval(afterScanTaking: 0.6) == 60)
        #expect(ObsidianVaultSource.scanInterval(afterScanTaking: 2) == 200)
        #expect(ObsidianVaultSource.scanInterval(afterScanTaking: 100) == 900)
    }

    private struct Harness {
        let fixture: Fixture
        let engine: ObsidianEngine
        let journal: FakeJournal
        let source: ObsidianVaultSource
        let clock: Locked<Date>
        let held: Locked<Bool>

        @MainActor func advance(_ seconds: TimeInterval) { clock.mutate { $0 = $0.addingTimeInterval(seconds) } }
        var serverURL: String { "http://127.0.0.1:9999/my-journal-identity-marker" }

        /// A folder with something in it where the state should be stops every save of it, whoever asks.
        func blockSaving(_ isBlocked: Bool) throws {
            let files = FileManager.default
            let state = fixture.store.appendingPathComponent("state.json")
            let aside = fixture.base.appendingPathComponent("state-aside.json")
            if isBlocked {
                try files.createDirectory(at: aside.appendingPathComponent("in-the-way"), withIntermediateDirectories: true)
            }
            try tradePlaces(aside, state)
            if !isBlocked { try files.removeItem(at: aside) }
        }

        /// A file where changes are staged stops every commit, whoever asks.
        func blockCommits(_ isBlocked: Bool) throws {
            let staging = fixture.store.appendingPathComponent("commit-staging")
            try FileManager.default.removeItem(at: staging)
            if isBlocked { try Data().write(to: staging) }
        }

        func saved() async -> ObsidianSourceState { await fixture.makeEngine().currentState() }
    }

    private func makeHarness(
        url: String = "http://127.0.0.1:9999/my-journal-identity-marker", runsLoop: Bool = false
    ) async throws -> Harness {
        let fixture = try Fixture()
        try fixture.write("a.md", "first note", at: date("2026-11-08T09:40:05-07:00"))
        let engine = await fixture.makeEngine()
        let journal = FakeJournal()
        let clock = Locked(t0)
        let held = Locked(false)
        let source = ObsidianVaultSource(
            engine: engine,
            transport: journal,
            resolver: HomeBaseURLResolver { .url(url) },
            isHeld: { held.value },
            clock: { clock.value },
            configURL: fixture.base.appendingPathComponent("no-config.json"),
            runsLoop: runsLoop
        )
        return Harness(fixture: fixture, engine: engine, journal: journal, source: source, clock: clock, held: held)
    }

    @Test func nothingGoesToAJournalWithoutTheCapabilityThenItDelivers() async throws {
        let harness = try await makeHarness()
        harness.journal.capabilitiesAnswer.value = ["calendar_notes"]
        await harness.source.turnOn(harness.fixture.root)
        await harness.source.tick()
        #expect(harness.source.phase == .waitingForJournalUpdate)
        #expect(harness.journal.sent.value.isEmpty)

        harness.journal.capabilitiesAnswer.value = ["calendar_notes", "obsidian_notes"]
        harness.advance(600)
        await harness.source.tick()
        #expect(harness.source.phase == .on)
        #expect(harness.journal.sent.value.count == 1)
        #expect(await harness.engine.outboxFiles().isEmpty)
        #expect(harness.source.snapshot.waiting == 0)
    }

    @Test func aJournalWithTheVaultAlreadyAsksFirstAndContinueDelivers() async throws {
        let harness = try await makeHarness()
        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        harness.journal.vaultsAnswer.value = [ObsidianJournalVault(vault: "Notes", device: "studio", lastSyncedAt: "2026-11-08T09:44:33-07:00")]
        await harness.source.turnOn(harness.fixture.root)
        await harness.source.tick()
        harness.advance(600)
        await harness.source.tick()
        #expect(harness.source.alreadySynced?.device == "studio")
        #expect(harness.source.axState == .confirming)
        #expect(harness.journal.sent.value.isEmpty)

        await harness.source.continueAfterAlreadySynced()
        harness.advance(60)
        await harness.source.tick()
        #expect(harness.journal.sent.value.count == 1)
        // The warning is the first send's alone.
        harness.journal.sent.value = []
        try harness.fixture.write("b.md", "another", at: date("2026-11-08T11:00:00-07:00"))
        harness.advance(7200)
        await harness.source.tick()
        #expect(harness.source.alreadySynced == nil)
    }

    @Test func cancellingTheWarningLeavesTheSourceOffAndKeepsNothing() async throws {
        let harness = try await makeHarness()
        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        harness.journal.vaultsAnswer.value = [ObsidianJournalVault(vault: "Notes", device: nil, lastSyncedAt: nil)]
        await harness.source.turnOn(harness.fixture.root)
        await harness.source.tick()
        await harness.source.cancelAfterAlreadySynced()
        #expect(harness.source.phase == .off)
        #expect(harness.journal.sent.value.isEmpty)
        #expect(await harness.engine.outboxFiles().isEmpty)
        #expect(await harness.engine.snapshot().waiting == 0)
    }

    @Test func aVaultOnlyOtherDevicesHaveGoesAheadWithoutAsking() async throws {
        let harness = try await makeHarness()
        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        harness.journal.vaultsAnswer.value = [ObsidianJournalVault(vault: "Different", device: "studio", lastSyncedAt: nil)]
        await harness.source.turnOn(harness.fixture.root)
        harness.advance(600)
        await harness.source.tick()
        #expect(harness.source.alreadySynced == nil)
        #expect(harness.journal.sent.value.count == 1)
    }

    @Test func aNewPairingSendsTheVaultAgainOnceAfterTheSameNameCheck() async throws {
        let harness = try await makeHarness()
        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        await harness.source.turnOn(harness.fixture.root)
        harness.advance(600)
        await harness.source.tick()
        #expect(harness.journal.sent.value.count == 1)

        harness.journal.vaultsAnswer.value = [ObsidianJournalVault(vault: "Notes", device: "studio", lastSyncedAt: nil)]
        await harness.source.restartFirstSetup()
        harness.advance(600)
        await harness.source.tick()
        #expect(harness.source.alreadySynced?.vault == "Notes")
        #expect(harness.journal.sent.value.count == 1)

        await harness.source.continueAfterAlreadySynced()
        harness.advance(600)
        await harness.source.tick()
        #expect(harness.journal.sent.value.count == 2)
        harness.advance(7200)
        await harness.source.tick()
        #expect(harness.journal.sent.value.count == 2)
        #expect(harness.source.phase == .on)
        #expect(await harness.engine.currentState().vaultPath == harness.fixture.root.path)
    }

    @Test func aNewPairingWhileOffSendsEveryVaultAgainWhenTurnedOn() async throws {
        let harness = try await makeHarness()
        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        await harness.source.turnOn(harness.fixture.root)
        harness.advance(600)
        await harness.source.tick()
        let other = harness.fixture.base.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createDirectory(at: other.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        try Data("second vault".utf8).write(to: other.appendingPathComponent("second.md"))
        try FileManager.default.setAttributes([.modificationDate: date("2026-11-08T09:41:00-07:00")], ofItemAtPath: other.appendingPathComponent("second.md").path)
        await harness.source.turnOn(other)
        harness.advance(3600)
        await harness.source.tick()
        await harness.source.turnOff()
        #expect(harness.journal.sent.value.count == 2)

        await harness.source.restartFirstSetup()
        #expect(harness.source.phase == .off)
        harness.journal.vaultsAnswer.value = [ObsidianJournalVault(vault: "Notes", device: nil, lastSyncedAt: nil)]
        await harness.source.turnOn(harness.fixture.root)
        harness.advance(600)
        await harness.source.tick()
        #expect(harness.source.alreadySynced?.vault == "Notes")
        await harness.source.continueAfterAlreadySynced()
        harness.advance(600)
        await harness.source.tick()
        #expect(harness.journal.sent.value.count == 3)
    }

    @Test func aJournalCheckOnItsWayWhenANewPairingLandsDoesNotClearTheFirstSend() async throws {
        let harness = try await makeHarness()
        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        let source = harness.source
        let journal = harness.journal
        journal.vaultsHook.value = {
            journal.vaultsHook.value = nil
            journal.vaultsAnswer.value = [ObsidianJournalVault(vault: "Notes", device: "studio", lastSyncedAt: nil)]
            await source.restartFirstSetup()
        }
        await source.turnOn(harness.fixture.root)
        harness.advance(600)
        await source.tick()
        #expect(source.alreadySynced == nil)
        #expect(journal.sent.value.isEmpty)
        #expect(await harness.engine.currentState().firstSendCleared == false)

        harness.advance(600)
        await source.tick()
        #expect(source.alreadySynced?.vault == "Notes")
        #expect(journal.sent.value.isEmpty)
    }

    @Test func whatWaitsWhenANewPairingLandsStillGoes() async throws {
        let harness = try await makeHarness()
        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        harness.journal.outcomes.value = [.retry]
        await harness.source.turnOn(harness.fixture.root)
        harness.advance(600)
        await harness.source.tick()
        let waiting = await harness.engine.outboxFiles()
        #expect(waiting.count == 1)

        await harness.source.restartFirstSetup()
        #expect(await harness.engine.outboxFiles() == waiting)
        harness.advance(600)
        await harness.source.tick()
        #expect(await harness.engine.outboxFiles().isEmpty)
        #expect(harness.journal.sent.value.filter { $0 == waiting[0].url.lastPathComponent }.count == 2)
    }

    @Test func pauseHoldsWindowsAndKeepsScanningThenResumeDelivers() async throws {
        let harness = try await makeHarness()
        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        await harness.source.turnOn(harness.fixture.root)
        await harness.engine.setFirstSendCleared()
        harness.held.value = true
        harness.advance(600)
        await harness.source.tick()
        #expect(harness.source.phase == .paused)
        #expect(harness.journal.sent.value.isEmpty)
        #expect(await harness.engine.outboxFiles().isEmpty)
        #expect(harness.source.snapshot.waiting == 1)

        // Scanning continues while paused.
        try harness.fixture.write("b.md", "written while paused", at: date("2026-11-08T10:09:00-07:00"))
        harness.advance(600)
        await harness.source.tick()
        #expect(harness.source.snapshot.waiting == 2)

        harness.held.value = false
        harness.advance(600)
        await harness.source.tick()
        #expect(harness.source.phase == .on)
        #expect(harness.journal.sent.value.count == 2)
    }

    @Test func turningOffStopsEverythingAndWhatsWaitingStays() async throws {
        let harness = try await makeHarness()
        harness.journal.capabilitiesAnswer.value = []
        await harness.source.turnOn(harness.fixture.root)
        await harness.engine.setFirstSendCleared()
        await harness.source.tick()
        await harness.source.turnOff()
        #expect(harness.source.phase == .off)
        harness.advance(3600)
        await harness.source.tick()
        #expect(harness.journal.sent.value.isEmpty)
        #expect(await harness.engine.snapshot().waiting == 1)

        // Turned on again, what was waiting goes.
        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        await harness.source.turnOn(harness.fixture.root)
        await harness.source.tick()
        #expect(harness.journal.sent.value.count == 1)
    }

    @Test func invalidFilesGoAsideAndTheRestCarryOn() async throws {
        let harness = try await makeHarness()
        try harness.fixture.write("c.md", "later", at: date("2026-11-08T09:50:00-07:00"))
        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        harness.journal.outcomes.value = [.invalid, .delivered]
        await harness.source.turnOn(harness.fixture.root)
        harness.advance(1200)
        await harness.source.tick()
        #expect(harness.journal.sent.value.count == 2)
        // A set-aside invalid outbox file has no local remediation action, so the tile stays calm .on.
        #expect(harness.source.phase == .on)
        #expect(await harness.engine.outboxFiles().isEmpty)
        #expect(harness.source.snapshot.setAside == 1)
    }

    @Test func aheadAndUnknownAnswersHoldAndRetryLater() async throws {
        let harness = try await makeHarness()
        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        harness.journal.outcomes.value = [.ahead]
        await harness.source.turnOn(harness.fixture.root)
        harness.advance(600)
        await harness.source.tick()
        #expect(harness.journal.sent.value.count == 1)
        #expect(await harness.engine.outboxFiles().count == 1)

        // Inside the backoff nothing is resent.
        harness.advance(1)
        await harness.source.tick()
        #expect(harness.journal.sent.value.count == 1)

        harness.journal.outcomes.value = [.retry]
        harness.advance(120)
        await harness.source.tick()
        #expect(harness.journal.sent.value.count == 2)
        harness.advance(400)
        await harness.source.tick()
        #expect(harness.journal.sent.value.count == 3)
        #expect(await harness.engine.outboxFiles().isEmpty)
    }

    @Test func noJournalIdentityIsHeld() async throws {
        let harness = try await makeHarness()
        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        harness.journal.outcomes.value = [.retry]
        await harness.source.turnOn(harness.fixture.root)
        harness.advance(600)
        await harness.source.tick()
        try harness.fixture.write("b.md", "still waiting", at: date("2026-11-08T10:12:00-07:00"))
        harness.advance(60)
        await harness.source.tick()
        #expect(harness.journal.serverURLs.value.contains { $0.contains("my-journal-identity-marker") })

        let held = try harness.fixture.heldBytes()
        #expect(!held.isEmpty)
        for bytes in held {
            #expect(bytes.range(of: Data("my-journal-identity-marker".utf8)) == nil)
            #expect(bytes.range(of: Data("journal_id".utf8)) == nil)
            #expect(bytes.range(of: Data("pairing".utf8)) == nil)
        }
        let stateData = try Data(contentsOf: harness.fixture.store.appendingPathComponent("state.json"))
        let stateKeys = try #require(try JSONSerialization.jsonObject(with: stateData) as? [String: Any]).keys
        #expect(Set(stateKeys) == ["enabled", "vaultPath", "vaultName", "firstSendCleared", "firstScanDone", "firstSyncTotal", "firstSyncDelivered", "lastScanMs"])
    }

    @Test func aFullRunLeavesTheVaultByteIdentical() async throws {
        let harness = try await makeHarness()
        try harness.fixture.write("sub/b.md", "note b", at: date("2026-11-08T09:40:05-07:00"))
        try harness.fixture.write("c.md", "note c", at: date("2026-11-08T09:40:05-07:00"))
        try harness.fixture.write("sub/keep.png", "not a note")
        try harness.fixture.write(".obsidian/workspace.json", "{}")
        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        let before = try harness.fixture.vaultState()

        await harness.source.turnOn(harness.fixture.root)
        harness.advance(3600)
        await harness.source.tick()
        harness.advance(3600)
        await harness.source.tick()
        #expect(harness.journal.sent.value.count >= 1)
        #expect(try harness.fixture.vaultState() == before)
    }

    @Test func foundVaultsComeFromObsidianListOnlyWhenStillVaults() async throws {
        let fixture = try Fixture()
        let notAVault = fixture.base.appendingPathComponent("plain", isDirectory: true)
        try FileManager.default.createDirectory(at: notAVault, withIntermediateDirectories: true)
        let config = fixture.base.appendingPathComponent("obsidian.json")
        let keyed = #"{"vaults":{"a":{"path":"\#(fixture.root.path)","ts":1},"b":{"path":"\#(notAVault.path)","ts":2}}}"#
        try Data(keyed.utf8).write(to: config)
        var found = ObsidianVaultLocator.foundVaults(configURL: config)
        #expect(found.map(\.name) == ["Notes"])

        let listed = #"{"vaults":[{"path":"\#(fixture.root.path)"}]}"#
        try Data(listed.utf8).write(to: config)
        found = ObsidianVaultLocator.foundVaults(configURL: config)
        #expect(found.count == 1)
        #expect(ObsidianVaultLocator.foundVaults(configURL: fixture.base.appendingPathComponent("missing.json")).isEmpty)
    }

    @Test func aFolderWithoutAnObsidianDirectoryIsRefusedAndSendsNothing() async throws {
        let harness = try await makeHarness()
        let plain = harness.fixture.base.appendingPathComponent("plain", isDirectory: true)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        await harness.source.turnOn(plain)
        #expect(harness.source.refusal == .notAVault)
        #expect(!harness.source.isOn)
        #expect(ObsidianVaultChoice.evaluate(plain) == .refusedNotAVault)
        let file = harness.fixture.base.appendingPathComponent("not-a-folder")
        try Data().write(to: file)
        #expect(ObsidianVaultChoice.evaluate(file) == .refusedNotAVault)
        let longName = harness.fixture.base.appendingPathComponent(String(repeating: "n", count: 129), isDirectory: true)
        try FileManager.default.createDirectory(at: longName.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        #expect(ObsidianVaultChoice.evaluate(longName) == .refusedUnusableName)
        await harness.source.tick()
        #expect(harness.journal.sent.value.isEmpty)
    }

    @Test func aReadableFolderWithObsidianTurnsOnAndAxTokensAreWired() async throws {
        let harness = try await makeHarness()
        #expect(harness.source.axState == .off)
        await harness.source.turnOn(harness.fixture.root)
        #expect(harness.source.isOn)
        #expect(harness.source.axState == .on)
    }

    @Test func aRemovedSegmentAnswerOverTheRealClientIsDeliveredAndNeverResent() async throws {
        let fixture = try Fixture()
        try fixture.write("a.md", "first note", at: date("2026-11-08T09:40:05-07:00"))
        let engine = await fixture.makeEngine()
        let store = ObserverURLProtocolStore()
        let client = UploadClient(sessionConfiguration: observerURLProtocolConfiguration(store: store))
        store.registerRoute(path: "/api/system/status", body: #"{"capabilities":["obsidian_notes"]}"#)
        store.registerRoute(path: "/app/devices/ingest/obsidian/vaults", statusCode: 404, body: #"{"status":"not_found"}"#)
        store.registerRoute(path: "/app/devices/ingest", statusCode: 500, body: #"{"status":"failed","reason_code":"segment_removed"}"#)
        let clock = Locked(t0)
        let source = ObsidianVaultSource(
            engine: engine, transport: client,
            resolver: HomeBaseURLResolver { .url("http://journal.example") },
            isHeld: { false }, clock: { clock.value },
            configURL: fixture.base.appendingPathComponent("no-config.json"), runsLoop: false
        )
        await source.turnOn(fixture.root)
        clock.mutate { $0 = $0.addingTimeInterval(600) }
        await source.tick()
        let uploads = { store.snapshotRequests().filter { $0.url?.path == "/app/devices/ingest" }.count }
        #expect(uploads() == 1)
        #expect(await engine.outboxFiles().isEmpty)
        #expect(source.snapshot.waiting == 0)

        clock.mutate { $0 = $0.addingTimeInterval(3600) }
        await source.tick()
        #expect(uploads() == 1)
    }

    @Test func aWarningThatArrivesAfterTurningOffIsDropped() async throws {
        let harness = try await makeHarness()
        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        harness.journal.vaultsAnswer.value = [ObsidianJournalVault(vault: "Notes", device: "studio", lastSyncedAt: nil)]
        let source = harness.source
        harness.journal.vaultsHook.value = { await source.turnOff() }
        await source.turnOn(harness.fixture.root)
        await source.tick()
        #expect(source.alreadySynced == nil)
        #expect(source.phase == .off)
    }

    @Test func aNewVaultStaysOutOfTheOutboxAndCancelLeavesAnothersWaiting() async throws {
        let harness = try await makeHarness()
        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        harness.journal.outcomes.value = [.retry]
        await harness.source.turnOn(harness.fixture.root)
        harness.advance(600)
        await harness.source.tick()
        let waiting = await harness.engine.outboxFiles()
        #expect(waiting.count == 1)
        await harness.source.turnOff()

        let other = harness.fixture.base.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createDirectory(at: other.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        let note = other.appendingPathComponent("second.md")
        try Data("second vault".utf8).write(to: note)
        try FileManager.default.setAttributes([.modificationDate: date("2026-11-08T09:41:00-07:00")], ofItemAtPath: note.path)
        harness.journal.vaultsAnswer.value = [ObsidianJournalVault(vault: "Other", device: "studio", lastSyncedAt: nil)]
        await harness.source.turnOn(other)
        harness.advance(3600)
        await harness.source.tick()
        #expect(harness.source.alreadySynced?.vault == "Other")
        #expect(await harness.engine.outboxFiles() == waiting)
        #expect(harness.source.snapshot.waiting == 1)

        await harness.source.cancelAfterAlreadySynced()
        #expect(harness.source.phase == .off)
        #expect(await harness.engine.outboxFiles() == waiting)
        #expect(await harness.engine.snapshot().waiting == 1)
        #expect(try harness.fixture.pendingEntryFiles().isEmpty)
    }

    private func makeVault(_ fixture: Fixture, _ relative: String, note: String, text: String) throws -> URL {
        let vault = fixture.base.appendingPathComponent(relative, isDirectory: true)
        try FileManager.default.createDirectory(at: vault.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        let url = vault.appendingPathComponent(note)
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: date("2026-11-08T09:41:00-07:00")], ofItemAtPath: url.path)
        return vault
    }

    @Test func aVaultSwitchedAwayBeforeItsFirstSendIsClearedDoesNotGoWithTheNext() async throws {
        let harness = try await makeHarness()
        // The journal can't take notes yet, so the first vault isn't cleared.
        harness.journal.capabilitiesAnswer.value = []
        await harness.source.turnOn(harness.fixture.root)
        await harness.source.tick()
        #expect(harness.source.snapshot.waiting == 0)
        await harness.source.turnOff()

        let other = try makeVault(harness.fixture, "Other", note: "second.md", text: "second vault")
        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        harness.journal.outcomes.value = [.retry]
        await harness.source.turnOn(other)
        harness.advance(3600)
        await harness.source.tick()
        #expect(await harness.engine.currentState().firstSendCleared)
        #expect(try await outboxVaults(harness) == ["Other"])

        // Turned on again, the first vault goes behind its own check.
        harness.journal.outcomes.value = [.retry]
        await harness.source.turnOn(harness.fixture.root)
        harness.advance(3600)
        await harness.source.tick()
        #expect(try await outboxVaults(harness) == ["Notes", "Other"])
    }

    private func outboxVaults(_ harness: Harness) async throws -> [String] {
        try await harness.fixture.outboxLines(harness.engine).compactMap { $0["vault"] as? String }.sorted()
    }

    @Test func aDeclinedVaultDoesNotGoWithTheNextAndContinuingSendsIt() async throws {
        let harness = try await makeHarness()
        let other = try makeVault(harness.fixture, "Other", note: "second.md", text: "second vault")
        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        harness.journal.outcomes.value = [.retry]
        harness.journal.vaultsAnswer.value = ["Notes", "Other"].map { ObsidianJournalVault(vault: $0, device: "studio", lastSyncedAt: nil) }
        harness.advance(3600)
        await harness.source.turnOn(harness.fixture.root)
        await harness.source.tick()
        #expect(harness.source.alreadySynced?.vault == "Notes")
        await harness.source.cancelAfterAlreadySynced()

        await harness.source.turnOn(other)
        await harness.source.tick()
        #expect(harness.source.alreadySynced?.vault == "Other")
        #expect(await harness.engine.outboxFiles().isEmpty)
        await harness.source.continueAfterAlreadySynced()
        await harness.source.tick()
        #expect(try await outboxVaults(harness) == ["Other"])
    }

    @Test func whatAClearedVaultLeftWaitingGoesAfterASwitchAndANewPairing() async throws {
        let harness = try await makeHarness()
        let other = try makeVault(harness.fixture, "Other", note: "second.md", text: "second vault")
        await harness.source.turnOn(harness.fixture.root)
        await harness.engine.setFirstSendCleared()
        await harness.engine.scan(now: harness.clock.value)
        await harness.source.turnOn(other)
        await harness.source.restartFirstSetup()
        #expect(try harness.fixture.pendingEntryFiles().count == 1)
        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        harness.journal.outcomes.value = [.retry]
        harness.advance(3600)
        await harness.source.tick()
        #expect(try await outboxVaults(harness) == ["Notes", "Other"])
    }

    @Test func aSwitchThatCantBeSavedLeavesTheFirstVaultOnWithItsWarning() async throws {
        let harness = try await makeHarness()
        let other = try makeVault(harness.fixture, "Other", note: "second.md", text: "second vault")
        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        harness.journal.vaultsAnswer.value = [ObsidianJournalVault(vault: "Notes", device: "studio", lastSyncedAt: nil)]
        await harness.source.turnOn(harness.fixture.root)
        await harness.source.tick()
        #expect(harness.source.phase == .needsConfirmation)

        try setStoreMode(harness.fixture, 0o500)
        await harness.source.turnOn(other)
        try setStoreMode(harness.fixture, 0o700)
        #expect(harness.source.refusal == .notSaved)
        #expect(harness.source.phase == .needsConfirmation)
        #expect(harness.source.alreadySynced?.vault == "Notes")
        #expect(await harness.engine.currentState().vaultPath == harness.fixture.root.path)

        await harness.source.turnOn(other)
        #expect(harness.source.refusal == nil)
        #expect(await harness.engine.currentState().vaultPath == other.path)
    }

    @Test func turningOnOrOffWithoutASaveSaysSo() async throws {
        let harness = try await makeHarness()
        try setStoreMode(harness.fixture, 0o500)
        await harness.source.turnOn(harness.fixture.root)
        try setStoreMode(harness.fixture, 0o700)
        #expect(harness.source.phase == .off)
        #expect(harness.source.refusal == .notSaved)

        await harness.source.turnOn(harness.fixture.root)
        #expect(harness.source.phase == .settingUp)
        #expect(harness.source.refusal == nil)
        try setStoreMode(harness.fixture, 0o500)
        await harness.source.turnOff()
        try setStoreMode(harness.fixture, 0o700)
        #expect(harness.source.phase == .off)
        #expect(harness.source.offUnsaved)
        #expect(await harness.fixture.makeEngine().currentState().enabled)

        // The same button again, once saving works.
        await harness.source.turnOff()
        #expect(!harness.source.offUnsaved)
        #expect(harness.source.refusal == nil)
        #expect(await harness.fixture.makeEngine().currentState().enabled == false)
    }

    // MARK: - A choice that can't be saved

    private func until(_ isDone: () -> Bool) async throws {
        for _ in 0..<500 {
            if isDone() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("it never happened")
    }

    @Test func failedUpdateReflectsAnOffSavedDuringPreparation() async throws {
        let harness = try await makeHarness(runsLoop: false)
        let state = AppState.forSnapshot()
        state.terminationDrainer = RecoveryDrainer()
        state.obsidianSource = harness.source
        await harness.source.turnOn(harness.fixture.root)
        try harness.blockSaving(true)
        await harness.source.turnOff()
        #expect(harness.source.offUnsaved)
        try harness.blockSaving(false)
        await state.appQuitCoordinator.prepareForUpdaterInstall()
        #expect(await harness.saved().enabled == false)
        await state.recoverAfterFailedUpdaterInstall()
        #expect(!harness.source.isOn)
        #expect(!harness.source.offUnsaved)
        #expect(harness.source.refusal == nil)
    }

    @Test func failedUpdateRestartsSavingAnOffWithoutTurningTheVaultOn() async throws {
        let harness = try await makeHarness(runsLoop: true)
        let state = AppState.forSnapshot()
        state.terminationDrainer = RecoveryDrainer()
        state.obsidianSource = harness.source
        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        await harness.source.turnOn(harness.fixture.root)
        try await until { harness.source.phase == .on }
        try harness.blockSaving(true)
        await harness.source.turnOff()
        await state.appQuitCoordinator.prepareForUpdaterInstall()
        #expect(harness.source.unsavedChoice == .off)
        try harness.blockSaving(false)
        await state.recoverAfterFailedUpdaterInstall()
        try await until { harness.source.unsavedChoice == nil }
        #expect(!harness.source.isOn)
        #expect(await harness.saved().enabled == false)
        await harness.source.shutdown()
    }

    @Test func theLoopSavesAnOffLaterWithNoVaultLeftOn() async throws {
        let harness = try await makeHarness(runsLoop: true)
        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        await harness.source.turnOn(harness.fixture.root)
        try await until { harness.source.phase == .on }
        try harness.blockSaving(true)
        await harness.source.turnOff()
        #expect(harness.source.phase == .off)
        #expect(harness.source.unsavedChoice == .off)
        try harness.blockSaving(false)
        harness.source.nudge()
        try await until { harness.source.unsavedChoice == nil }
        #expect(harness.source.refusal == nil)
        #expect(await harness.saved().enabled == false)
        await harness.source.shutdown()
    }

    /// A vault with one change waiting, and the question whether to go ahead.
    private func makeHarnessAsking() async throws -> Harness {
        let harness = try await makeHarness()
        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        await harness.source.turnOn(harness.fixture.root)
        await harness.engine.setFirstSendCleared()
        await harness.engine.scan(now: harness.clock.value)
        await harness.source.restartFirstSetup()
        harness.journal.vaultsAnswer.value = [ObsidianJournalVault(vault: "Notes", device: nil, lastSyncedAt: nil)]
        await harness.source.tick()
        #expect(harness.source.alreadySynced != nil)
        #expect(try harness.fixture.pendingEntryFiles().count == 1)
        return harness
    }

    @Test func aDeclineStoppedPartWayLeavesNothingToGoLater() async throws {
        let harness = try await makeHarnessAsking()
        let change = try #require(try harness.fixture.pendingEntryFiles().first).path
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: change)
        await harness.source.cancelAfterAlreadySynced()
        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: change)
        // As the next launch finds it.
        #expect(await harness.saved().vaultPath == nil)
        #expect(try harness.fixture.pendingEntryFiles().isEmpty)
    }

    @Test func aDeclineThatCantBeSavedKeepsWhatWaitsUntilItIs() async throws {
        let harness = try await makeHarnessAsking()
        try harness.blockSaving(true)
        try harness.blockCommits(true)
        await harness.source.cancelAfterAlreadySynced()
        #expect(harness.source.phase == .off)
        #expect(harness.source.offUnsaved)
        #expect(try harness.fixture.pendingEntryFiles().count == 1)
        // The button that is left says to turn it off.
        await harness.source.turnOff()
        #expect(harness.source.offUnsaved)

        try harness.blockSaving(false)
        try harness.blockCommits(false)
        await harness.source.tick()
        #expect(!harness.source.offUnsaved)
        #expect(try harness.fixture.pendingEntryFiles().isEmpty)
        #expect(await harness.saved().vaultPath == nil)
    }

    @Test func aDeclineNotSavedYetStillCountsOnceAnotherVaultIsTurnedOn() async throws {
        let harness = try await makeHarnessAsking()
        try harness.blockSaving(true)
        try harness.blockCommits(true)
        await harness.source.cancelAfterAlreadySynced()
        #expect(harness.source.offUnsaved)
        try harness.blockSaving(false)
        try harness.blockCommits(false)
        let other = try makeVault(harness.fixture, "Other", note: "second.md", text: "second vault")
        await harness.source.turnOn(other)
        #expect(harness.source.unsavedChoice == nil)
        #expect(await harness.saved().vaultName == "Other")
        #expect(try harness.fixture.pendingEntryFiles().isEmpty)
    }

    @Test func goingAheadIsSavedOnceItCanBe() async throws {
        let harness = try await makeHarness()
        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        harness.journal.vaultsAnswer.value = [ObsidianJournalVault(vault: "Notes", device: nil, lastSyncedAt: nil)]
        await harness.source.turnOn(harness.fixture.root)
        await harness.source.tick()
        #expect(harness.source.alreadySynced != nil)
        try harness.blockSaving(true)
        await harness.source.continueAfterAlreadySynced()
        #expect(harness.source.unsavedChoice == .goAhead)
        #expect(!harness.source.offUnsaved)
        try harness.blockSaving(false)
        harness.held.value = true
        await harness.source.tick()
        #expect(harness.source.unsavedChoice == nil)
        #expect(await harness.saved().firstSendCleared)
    }

    @Test func aReceiptThatCantBeSavedIsRetriedWithoutTheNotice() async throws {
        let harness = try await makeHarness()
        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        harness.journal.sendHook.value = { try? harness.blockSaving(true) }
        await harness.source.turnOn(harness.fixture.root)
        harness.advance(600)
        await harness.source.tick()
        #expect(harness.journal.sent.value.count == 1)
        #expect(harness.source.unsavedChoice == nil)
        try harness.blockSaving(false)
        #expect(await harness.saved().firstSyncTotal == 1)
        await harness.source.tick()
        #expect(await harness.saved().firstSyncTotal == nil)
    }

    @Test func anOffThatCouldntBeSavedIsTriedAgainAtQuit() async throws {
        let harness = try await makeHarness()
        await harness.source.turnOn(harness.fixture.root)
        try harness.blockSaving(true)
        await harness.source.turnOff()
        try harness.blockSaving(false)
        await harness.source.shutdown()
        #expect(await harness.saved().enabled == false)
    }

    @Test func anOffChosenDuringALongLookIsSavedAtQuit() async throws {
        let harness = try await makeHarness()
        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        try harness.fixture.write("b.md", "second note")
        let notes = ["a.md", "b.md"].map { harness.fixture.root.appendingPathComponent($0).path }
        let isReading = Locked(false)
        // Opening a pipe waits for its other end, so the look is held up by each note in turn.
        harness.fixture.walkHook.value = { _ in
            for note in notes {
                unlink(note)
                mkfifo(note, 0o600)
            }
            isReading.value = true
        }
        @Sendable func letGo(_ note: String) {
            for _ in 0..<500 {
                let other = open(note, O_WRONLY | O_NONBLOCK)
                if other >= 0 {
                    close(other)
                    return
                }
                usleep(10_000)
            }
        }
        await harness.source.turnOn(harness.fixture.root)
        let look = Task { await harness.source.tick() }
        try await until { isReading.value }
        let off = Task { await harness.source.turnOff() }
        await Task.yield()
        Thread.detachNewThread {
            usleep(200_000)
            letGo(notes[0])
        }
        await harness.source.shutdown()
        #expect(await harness.saved().enabled == false)
        Thread.detachNewThread { letGo(notes[1]) }
        await off.value
        await look.value
        #expect(await harness.saved().firstScanDone == false, "part of a look says nothing about the rest")
    }

    @Test func anOffChosenDuringASendThatNeverAnswersIsSavedAtQuit() async throws {
        let harness = try await makeHarness()
        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        harness.journal.sendHook.value = { try? await Task.sleep(for: .seconds(600)) }
        await harness.source.turnOn(harness.fixture.root)
        harness.advance(600)
        let look = Task { await harness.source.tick() }
        try await until { !harness.journal.sent.value.isEmpty }
        let off = Task { await harness.source.turnOff() }
        await Task.yield()
        await harness.source.shutdown()
        #expect(await harness.saved().enabled == false)
        look.cancel()
        await off.value
        await look.value
    }

    @Test func anUnclearedVaultIsNotReadAndSaysItIsSettingUp() async throws {
        let harness = try await makeHarness()
        harness.journal.capabilityFails.value = true
        await harness.source.turnOn(harness.fixture.root)
        await harness.source.tick()
        #expect(harness.source.phase == .settingUp)
        #expect(await harness.engine.scanIfCleared(now: harness.clock.value) == nil)
        #expect(try harness.fixture.pendingEntryFiles().isEmpty)

        // Cleared on its own, it's read before a window closes and goes in the same pass.
        harness.journal.capabilityFails.value = false
        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        harness.advance(3600)
        await harness.source.tick()
        #expect(harness.source.phase == .on)
        #expect(harness.journal.sent.value.count == 1)
    }

    @Test func aClearThatDoesNotTakeEffectEndsThePass() async throws {
        let harness = try await makeHarness()
        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        await harness.source.turnOn(harness.fixture.root)
        let asked = Locked(0)
        let commit = harness.fixture.store.appendingPathComponent("commit.json")
        harness.journal.vaultsHook.value = {
            asked.mutate { $0 += 1 }
            try? Data("not a commit".utf8).write(to: commit)
        }
        await harness.source.tick()
        #expect(asked.value == 1)
        #expect(await harness.engine.currentState().firstSendCleared == false)
    }

    @Test func aNewPairingThatCantBeSavedSendsNothingUntilItIs() async throws {
        let harness = try await makeHarness()
        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        await harness.source.turnOn(harness.fixture.root)
        await harness.source.tick()
        #expect(await harness.engine.currentState().firstSendCleared)
        let sentBefore = harness.journal.sent.value.count
        try harness.fixture.write("b.md", "after the new pairing", at: harness.clock.value)

        harness.journal.vaultsAnswer.value = [ObsidianJournalVault(vault: "Notes", device: "studio", lastSyncedAt: nil)]
        try setStoreMode(harness.fixture, 0o500)
        await harness.source.restartFirstSetup()
        harness.advance(3600)
        await harness.source.tick()
        #expect(harness.journal.sent.value.count == sentBefore)
        #expect(harness.source.phase == .settingUp)

        try setStoreMode(harness.fixture, 0o700)
        await harness.source.tick()
        #expect(harness.source.phase == .needsConfirmation)
        #expect(harness.journal.sent.value.count == sentBefore)
    }

    @Test func aNewPairingThatCantBeSavedStopsThePassAlreadyRunning() async throws {
        let harness = try await makeHarness()
        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        harness.journal.outcomes.value = [.retry]
        await harness.source.turnOn(harness.fixture.root)
        await harness.source.tick()
        #expect(harness.journal.sent.value.count == 1)

        // The pairing lands while the scan holds the engine, so its restart waits behind it.
        let source = harness.source
        let store = harness.fixture.store.path
        let pairing = Locked<Task<Void, Never>?>(nil)
        harness.fixture.walkHook.value = { _ in
            guard pairing.value == nil else { return }
            try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: store)
            let started = DispatchSemaphore(value: 0)
            pairing.value = Task { @MainActor in
                started.signal()
                await source.restartFirstSetup()
            }
            _ = started.wait(timeout: .now() + 5)
        }
        harness.advance(3600)
        await harness.source.tick()
        await pairing.value?.value
        try setStoreMode(harness.fixture, 0o700)
        #expect(pairing.value != nil)
        #expect(harness.journal.sent.value.count == 1)
    }

    @Test func aTableLeftFromBeforeANewPairingIsNotUsed() async throws {
        let harness = try await makeHarness()
        let tables = harness.fixture.store.appendingPathComponent("tables")
        let kept = harness.fixture.base.appendingPathComponent("kept-tables")
        await harness.source.turnOn(harness.fixture.root)
        await harness.engine.setFirstSendCleared()
        await harness.engine.scan(now: harness.clock.value)
        try FileManager.default.copyItem(at: tables, to: kept)
        await harness.engine.restartFirstSetup()
        for url in try harness.fixture.pendingEntryFiles() { try FileManager.default.removeItem(at: url) }
        try FileManager.default.removeItem(at: tables)
        try FileManager.default.moveItem(at: kept, to: tables)

        let relaunched = await harness.fixture.makeEngine()
        await relaunched.setFirstSendCleared()
        await relaunched.scan(now: harness.clock.value)
        #expect(try harness.fixture.pendingEntryFiles().count == 1)
    }

    @Test func turningOffWhileATurnOnIsUnderWayLeavesItOff() async throws {
        let harness = try await makeHarness()
        let source = harness.source
        let root = harness.fixture.root
        let turningOn = Task { @MainActor in await source.turnOn(root) }
        await Task.yield()
        await source.turnOff()
        await turningOn.value
        #expect(!source.isOn)
        #expect(source.phase == .off)
        #expect(await harness.fixture.makeEngine().currentState().enabled == false)
    }

    @Test func aNewPairingWhileTheVaultCantBeReadStillAsksAboutItsName() async throws {
        let harness = try await makeHarness()
        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        await harness.source.turnOn(harness.fixture.root)
        await harness.source.tick()
        let aside = harness.fixture.base.appendingPathComponent("moved")
        try FileManager.default.moveItem(at: harness.fixture.root, to: aside)
        harness.advance(600)
        await harness.source.tick()
        #expect(harness.source.phase == .needsAttention)

        harness.journal.vaultsAnswer.value = [ObsidianJournalVault(vault: "Notes", device: "studio", lastSyncedAt: nil)]
        await harness.source.restartFirstSetup()
        try FileManager.default.moveItem(at: aside, to: harness.fixture.root)
        await harness.source.tick()
        #expect(harness.source.phase == .needsConfirmation)
    }

    @Test func decliningAVaultKeepsWhatAClearedOneOfTheSameNameHasWaiting() async throws {
        let harness = try await makeHarness()
        let twin = try makeVault(harness.fixture, "elsewhere/Notes", note: "twin.md", text: "the other one")
        await harness.source.turnOn(harness.fixture.root)
        await harness.engine.setFirstSendCleared()
        await harness.engine.scan(now: harness.clock.value)
        #expect(try harness.fixture.pendingEntryFiles().count == 1)

        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        harness.journal.vaultsAnswer.value = [ObsidianJournalVault(vault: "Notes", device: "studio", lastSyncedAt: nil)]
        await harness.source.turnOn(twin)
        await harness.source.tick()
        #expect(harness.source.phase == .needsConfirmation)
        await harness.source.cancelAfterAlreadySynced()
        #expect(try harness.fixture.pendingEntryFiles().count == 1)
    }

    @Test func aCommitThatCantBeReadRefusesTurnOn() async throws {
        let harness = try await makeHarness()
        try Data("not a commit".utf8).write(to: harness.fixture.store.appendingPathComponent("commit.json"))
        await harness.source.turnOn(harness.fixture.root)
        #expect(harness.source.phase == .off)
        #expect(harness.source.refusal == .notSaved)
    }

    private func setStoreMode(_ fixture: Fixture, _ mode: Int) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: fixture.store.path)
    }

    @Test func aFileSetAsideIsTriedAgainOnTurnOnAndAtLaunch() async throws {
        let harness = try await makeHarness()
        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        harness.journal.outcomes.value = [.invalid, .invalid]
        await harness.source.turnOn(harness.fixture.root)
        harness.advance(600)
        await harness.source.tick()
        #expect(harness.source.snapshot.setAside == 1)
        #expect(harness.source.phase == .on)

        // Turned off and on, it's tried again, and refused again it goes aside again.
        await harness.source.turnOff()
        await harness.source.turnOn(harness.fixture.root)
        #expect(harness.source.snapshot.setAside == 0)
        await harness.source.tick()
        #expect(harness.journal.sent.value.count == 2)
        #expect(harness.source.snapshot.setAside == 1)
        #expect(harness.source.phase == .on)

        // A fresh launch returns it to the outbox too, and an accepted file clears the state.
        let relaunched = await harness.fixture.makeEngine()
        #expect(await relaunched.snapshot().setAside == 0)
        #expect(await relaunched.outboxFiles().count == 1)
        for file in await relaunched.outboxFiles() { await relaunched.markDelivered(file) }
        #expect(await relaunched.snapshot().setAside == 0)
        #expect(await relaunched.snapshot().waiting == 0)
    }

    @Test func obsidianBeingOnIsNotEverySourceOff() async throws {
        let harness = try await makeHarness()
        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        var config = AppConfig(isBrowserIntakeEnabled: false)
        config.isMicrophoneCaptureEnabled = false
        config.isScreenCaptureEnabled = false
        let state = AppState.forSnapshot(config: config)
        state.obsidianSource = harness.source
        #expect(state.config.selectedSources.isEmpty)
        #expect(state.captureSourcesStatusText == UICopy.SOURCES_NONE)

        await harness.source.turnOn(harness.fixture.root)
        #expect(state.captureSourcesStatusText == UICopy.Obsidian.stateLine(.settingUp, vaultName: "Notes"))
        await harness.source.tick()
        #expect(state.captureSourcesStatusText == "Obsidian is on · Notes")
        #expect(state.obsidianOnlyStatusText == "Obsidian is on · Notes")
        #expect(state.observationRowState == .observing)

        harness.held.value = true
        await harness.source.tick()
        #expect(state.captureSourcesStatusText == UICopy.Obsidian.stateLine(.paused, vaultName: "Notes"))
        #expect(state.observationRowState == .paused)

        await harness.source.turnOff()
        #expect(state.captureSourcesStatusText == UICopy.SOURCES_NONE)
        #expect(state.obsidianOnlyStatusText == nil)
    }

    @Test func theHealthCardDoesNotCallObsidianAloneSourcesOff() async throws {
        let state = AppState.forSnapshot(config: AppConfig(isBrowserIntakeEnabled: false))
        func summary(otherSourceOn: Bool) -> StatusHealthSummary {
            StatusHealthSummary.make(
                serviceMode: state.config.serviceMode, isRecording: false, isPaused: false,
                ownerPauseHeldIdle: false, held: false, hasPersistedPairing: true,
                uploadStatus: state.uploadCoordinator.status, pendingCount: 0,
                lastDeliveryOutcome: state.uploadCoordinator.lastJournalDeliveryOutcome,
                journalSlot: "your journal", now: Date(timeIntervalSince1970: 1_800_000_000),
                selectedSources: [], otherSourceOn: otherSourceOn, permittedSources: .all
            )
        }
        #expect(summary(otherSourceOn: false).axValue == "sources_off")
        #expect(summary(otherSourceOn: true).axValue != "sources_off")
        #expect(summary(otherSourceOn: true).axValue != "sources_unavailable")
    }

    @Test func alreadySyncedSetsNeedsConfirmationAndRetryNowForcesFreshScan() async throws {
        let harness = try await makeHarness()
        harness.journal.capabilitiesAnswer.value = ["obsidian_notes"]
        harness.journal.vaultsAnswer.value = [ObsidianJournalVault(vault: "Notes", device: "studio", lastSyncedAt: nil)]
        await harness.source.turnOn(harness.fixture.root)
        await harness.source.tick()
        #expect(harness.source.alreadySynced?.vault == "Notes")
        #expect(harness.source.phase == .needsConfirmation)

        // After continuing, hold delivery and verify retryNow() forces an immediate scan
        // even without advancing the clock past the 60s scan interval.
        await harness.source.continueAfterAlreadySynced()
        #expect(harness.source.phase == .on)
        harness.held.value = true
        let beforeWaiting = harness.source.snapshot.waiting
        try harness.fixture.write("fresh.md", "new note", at: harness.clock.value)
        await harness.source.retryNow()
        #expect(harness.source.snapshot.waiting > beforeWaiting)
    }

    @Test func aMissingCapabilitiesKeyMeansNoCapability() async throws {
        let store = ObserverURLProtocolStore()
        store.registerRoute(path: "/api/system/status", body: #"{"version":{"current":"2.0.70"}}"#)
        let client = UploadClient(sessionConfiguration: observerURLProtocolConfiguration(store: store))
        let capabilities = try await client.capabilities(serverURL: "http://journal.example")
        #expect(capabilities.isEmpty)

        store.reset()
        store.registerRoute(path: "/api/system/status", body: #"{"capabilities":["obsidian_notes"]}"#)
        let listed = try await client.capabilities(serverURL: "http://journal.example")
        #expect(listed == ["obsidian_notes"])
    }

    @Test func anOlderJournalWithoutTheVaultRouteAnswers404AndTheListIsEmpty() async throws {
        let store = ObserverURLProtocolStore()
        store.registerRoute(path: "/app/devices/ingest/obsidian/vaults", statusCode: 404, body: #"{"status":"not_found"}"#)
        let client = UploadClient(sessionConfiguration: observerURLProtocolConfiguration(store: store))
        #expect(try await client.vaults(serverURL: "http://journal.example").isEmpty)

        store.reset()
        store.registerRoute(
            path: "/app/devices/ingest/obsidian/vaults",
            body: #"{"vaults":[{"vault":"Notes","device":"studio","last_synced_at":"2026-11-08T09:44:33-07:00"}]}"#
        )
        let vaults = try await client.vaults(serverURL: "http://journal.example")
        #expect(vaults == [ObsidianJournalVault(vault: "Notes", device: "studio", lastSyncedAt: "2026-11-08T09:44:33-07:00")])
    }

    @Test func theRequestIsTheObsidianEnvelopeWithTheNoteFile() throws {
        let fixture = try Fixture()
        let file = fixture.base.appendingPathComponent("obsidian_abc.jsonl")
        try Data("{}\n".utf8).write(to: file)
        let body = fixture.base.appendingPathComponent("body.tmp")
        _ = try IngestV3UploadRequestBuilder.build(
            baseURL: "http://journal.example", day: "20261108", segment: "094000_300",
            selectedFiles: [file], meta: nil, source: ObsidianWire.source, boundary: "b", bodyURL: body
        )
        let text = try String(contentsOf: body, encoding: .utf8)
        #expect(text.contains(#""source":"obsidian""#))
        #expect(text.contains(#"filename="obsidian_abc.jsonl""#))
        #expect(text.contains("Content-Type: application/jsonl"))
    }
}

@Suite("Obsidian cross-window deletion")
struct ObsidianCrossWindowDeletionTests {
    // MARK: - Pre-fix falsification (uses only pre-existing ObsidianEngine and Fixture APIs)

    @Test func firstGraceDropsNeverSealedPendingEntryAcrossWindowBoundary() async throws {
        let fixture = try Fixture()
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()

        try fixture.write("a.md", "fleeting across windows", at: date("2026-11-08T10:04:03-07:00"))
        await engine.scan(now: date("2026-11-08T10:04:06-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T10:04:06-07:00"))

        try fixture.delete("a.md")
        await engine.scan(now: date("2026-11-08T10:05:07-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T10:05:07-07:00"))

        await engine.scan(now: date("2026-11-08T10:06:08-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T10:06:08-07:00"))

        await engine.closeDueWindows(now: date("2026-11-08T10:07:09-07:00"))
        #expect(await engine.outboxFiles().isEmpty)

        await engine.closeDueWindows(now: date("2026-11-08T10:12:14-07:00"))
        #expect(await engine.outboxFiles().isEmpty)
        #expect(try fixture.pendingEntryFiles().isEmpty)
        let pendingDirs = try FileManager.default.contentsOfDirectory(atPath: fixture.store.appendingPathComponent("pending").path)
        #expect(pendingDirs.isEmpty)
        let snap = await engine.snapshot()
        #expect(snap.waiting == 0)
        #expect(snap.state.firstSyncTotal == nil)
        #expect(snap.state.firstSyncDelivered == 0)
    }

    @Test func pendingGraceDropsUnsentEditAndEmitsSingleRemovedAcrossWindowBoundary() async throws {
        let fixture = try Fixture()
        try fixture.write("a.md", "sealed original", at: date("2026-11-08T08:00:00-07:00"))
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: date("2026-11-08T08:30:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T09:00:00-07:00"))
        for file in await engine.outboxFiles() { await engine.markDelivered(file) }

        try fixture.write("a.md", "unsent edit", at: date("2026-11-08T10:04:03-07:00"))
        await engine.scan(now: date("2026-11-08T10:04:06-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T10:04:06-07:00"))

        try fixture.delete("a.md")
        await engine.scan(now: date("2026-11-08T10:05:07-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T10:05:07-07:00"))

        await engine.scan(now: date("2026-11-08T10:06:08-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T10:06:08-07:00"))

        await engine.closeDueWindows(now: date("2026-11-08T10:07:09-07:00"))
        #expect(await engine.outboxFiles().isEmpty)

        await engine.closeDueWindows(now: date("2026-11-08T10:12:14-07:00"))
        let lines = try await fixture.outboxLines(engine)
        #expect(lines.count == 1)
        #expect(lines[0]["change"] as? String == "removed")
        #expect(lines[0]["path"] as? String == "a.md")
        #expect(lines[0]["previous_path"] is NSNull)
        #expect(lines[0]["text"] is NSNull)
        #expect(lines[0]["content_hash"] is NSNull)
        #expect(lines[0]["changed_at"] as? String == "2026-11-08T10:05:07-07:00")
        #expect(try fixture.pendingEntryFiles().isEmpty)
    }

    // MARK: - Helpers

    private func delivered(_ fixture: Fixture, _ notes: [(String, String)], at mtime: String = "2026-11-08T08:00:00-07:00") async throws -> ObsidianEngine {
        for (path, text) in notes {
            try fixture.write(path, text, at: date(mtime))
        }
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: date("2026-11-08T08:30:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T09:00:00-07:00"))
        for file in await engine.outboxFiles() { await engine.markDelivered(file) }
        return engine
    }

    private func pendingURL(_ store: URL, window: String, vault: String, path: String) -> URL {
        store.appendingPathComponent("pending/\(window)/\(ObsidianWire.sha256Hex(Data("\(vault)\u{0}\(path)".utf8))).json")
    }

    private func tableURL(_ store: URL, vaultRoot: URL) -> URL {
        store.appendingPathComponent("tables/\(String(ObsidianWire.sha256Hex(Data(vaultRoot.path.utf8)).prefix(16))).json")
    }

    private func pendingDirCount(_ store: URL) throws -> Int {
        try FileManager.default.contentsOfDirectory(atPath: store.appendingPathComponent("pending").path).count
    }

    private func writeVaultFile(_ vault: URL, _ path: String, _ text: String, at mtime: Date) throws {
        let url = vault.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        var times = [timeval](repeating: timeval(tv_sec: Int(mtime.timeIntervalSince1970), tv_usec: 0), count: 2)
        guard utimes(url.path, &times) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    private func writeJSON(_ object: [String: Any], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        try data.write(to: url)
    }

    private struct StoredTableFile: Codable {
        var rows: [String: ObsidianTableRow]
    }

    private func readDecodedTable(_ store: URL, vaultRoot: URL) throws -> StoredTableFile {
        try JSONDecoder().decode(StoredTableFile.self, from: Data(contentsOf: tableURL(store, vaultRoot: vaultRoot)))
    }

    private func writeDecodedTable(_ table: StoredTableFile, to store: URL, vaultRoot: URL) throws {
        let url = tableURL(store, vaultRoot: vaultRoot)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(table).write(to: url)
    }

    private func readTableRows(_ store: URL, vaultRoot: URL) throws -> [String: [String: Any]] {
        let data = try Data(contentsOf: tableURL(store, vaultRoot: vaultRoot))
        let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try #require(root["rows"] as? [String: [String: Any]])
    }

    private func writeFile(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func epoch(_ rfc3339: String) -> Int64 {
        Int64(date(rfc3339).timeIntervalSince1970)
    }

    // MARK: - Acceptance coverage

    @Test func multiWindowNeverSealedDeleteAndFirstSyncTotalAccounting() async throws {
        // Multi-window W1 + W2 deleted in W3 while held, plus partial and negative-twin accounting.
        let fixture = try Fixture()
        try fixture.write("a.md", "initial-1", at: date("2026-11-08T10:01:00-07:00"))
        try fixture.write("b.md", "keep-initial", at: date("2026-11-08T10:01:00-07:00"))
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()

        var snap = await engine.scan(now: date("2026-11-08T10:02:00-07:00"))
        #expect(snap.state.firstSyncTotal == 2)

        // Second edit in W2 while W1 is still open, plus a post-first-scan note.
        try fixture.write("a.md", "initial-2", at: date("2026-11-08T10:06:00-07:00"))
        try fixture.write("post.md", "added later", at: date("2026-11-08T10:06:00-07:00"))
        await engine.scan(now: date("2026-11-08T10:07:00-07:00"))

        // Deleting a post-first-scan note leaves firstSyncTotal unchanged (2).
        try fixture.delete("post.md")
        await engine.scan(now: date("2026-11-08T10:08:00-07:00"))
        snap = await engine.scan(now: date("2026-11-08T10:09:00-07:00"))
        #expect(snap.state.firstSyncTotal == 2)

        // Deleting a.md in W3 drops both W1 and W2 pending entries and decrements 2 -> 1.
        try fixture.delete("a.md")
        await engine.scan(now: date("2026-11-08T10:11:00-07:00"))
        snap = await engine.scan(now: date("2026-11-08T10:12:00-07:00"))
        #expect(snap.state.firstSyncTotal == 1)
        #expect(snap.waiting == 1)

        await engine.closeDueWindows(now: date("2026-11-08T11:00:00-07:00"))
        let lines = try await fixture.outboxLines(engine)
        #expect(lines.count == 1)
        #expect(lines[0]["path"] as? String == "b.md")
        #expect(try pendingDirCount(fixture.store) == 0)

        for file in await engine.outboxFiles() { await engine.markDelivered(file) }
        snap = await engine.snapshot()
        #expect(snap.state.firstSyncTotal == nil)
        #expect(snap.state.firstSyncDelivered == 0)
        #expect(snap.waiting == 0)
    }

    @Test func previouslySealedSameAndMultiWindowDeleteEmitsSingleRemoved() async throws {
        // Multi-window W1 + W2 deleted in W3.
        let fixture = try Fixture()
        let engine = try await delivered(fixture, [("a.md", "v0")])
        try fixture.write("a.md", "v1", at: date("2026-11-08T10:01:00-07:00"))
        await engine.scan(now: date("2026-11-08T10:02:00-07:00"))
        try fixture.write("a.md", "v2", at: date("2026-11-08T10:06:00-07:00"))
        await engine.scan(now: date("2026-11-08T10:07:00-07:00"))
        try fixture.delete("a.md")
        await engine.scan(now: date("2026-11-08T10:11:00-07:00"))
        await engine.scan(now: date("2026-11-08T10:12:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T11:00:00-07:00"))

        let lines = try await fixture.outboxLines(engine)
        #expect(lines.count == 1)
        #expect(lines[0]["change"] as? String == "removed")
        #expect(lines[0]["path"] as? String == "a.md")
        #expect(lines[0]["changed_at"] as? String == "2026-11-08T10:11:00-07:00")
        #expect(try pendingDirCount(fixture.store) == 0)

        // Same-window edit and delete.
        let same = try Fixture()
        let sameEngine = try await delivered(same, [("s.md", "v0")])
        try same.write("s.md", "v1", at: date("2026-11-08T10:01:00-07:00"))
        await sameEngine.scan(now: date("2026-11-08T10:01:10-07:00"))
        try same.delete("s.md")
        await sameEngine.scan(now: date("2026-11-08T10:02:00-07:00"))
        await sameEngine.scan(now: date("2026-11-08T10:03:00-07:00"))
        await sameEngine.closeDueWindows(now: date("2026-11-08T11:00:00-07:00"))
        let sameLines = try await same.outboxLines(sameEngine)
        #expect(sameLines.count == 1)
        #expect(sameLines[0]["change"] as? String == "removed")
        #expect(sameLines[0]["path"] as? String == "s.md")
        #expect(try pendingDirCount(same.store) == 0)
    }

    @Test func renameAcrossWindowsAndSealingWhileRenamePending() async throws {
        // Never-sealed: A in W1, A -> B in W2, B deleted in W2 -> emits nothing.
        let never = try Fixture()
        let neverEngine = await never.makeEngine()
        await neverEngine.adoptVault(root: never.root, name: "Notes")
        await neverEngine.setFirstSendCleared()
        try never.write("a.md", "draft", at: date("2026-11-08T10:01:00-07:00"))
        await neverEngine.scan(now: date("2026-11-08T10:02:00-07:00"))
        try never.rename("a.md", to: "b.md")
        await neverEngine.scan(now: date("2026-11-08T10:06:00-07:00"))
        try never.delete("b.md")
        await neverEngine.scan(now: date("2026-11-08T10:07:00-07:00"))
        await neverEngine.scan(now: date("2026-11-08T10:08:00-07:00"))
        await neverEngine.closeDueWindows(now: date("2026-11-08T11:00:00-07:00"))
        #expect(try await never.outboxLines(neverEngine).isEmpty)
        #expect(try pendingDirCount(never.store) == 0)

        // Previously-sealed: A sealed W0, A -> B in W2, B deleted in W3 -> only removed A.
        let sealed = try Fixture()
        let sealedEngine = try await delivered(sealed, [("a.md", "saved")])
        try sealed.rename("a.md", to: "b.md")
        await sealedEngine.scan(now: date("2026-11-08T10:06:00-07:00"))
        try sealed.delete("b.md")
        await sealedEngine.scan(now: date("2026-11-08T10:11:00-07:00"))
        await sealedEngine.scan(now: date("2026-11-08T10:12:00-07:00"))
        await sealedEngine.closeDueWindows(now: date("2026-11-08T11:00:00-07:00"))
        let sealedLines = try await sealed.outboxLines(sealedEngine)
        #expect(sealedLines.count == 1)
        #expect(sealedLines[0]["change"] as? String == "removed")
        #expect(sealedLines[0]["path"] as? String == "a.md")

        // W1 seals A while A -> B and new A2 are pending in W2: A2 is NOT falsely stamped.
        let split = try Fixture()
        let splitEngine = await split.makeEngine()
        await splitEngine.adoptVault(root: split.root, name: "Notes")
        await splitEngine.setFirstSendCleared()
        try split.write("a.md", "first-incarnation", at: date("2026-11-08T10:01:00-07:00"))
        await splitEngine.scan(now: date("2026-11-08T10:02:00-07:00"))
        try split.rename("a.md", to: "b.md")
        await splitEngine.scan(now: date("2026-11-08T10:06:00-07:00"))
        try split.write("a.md", "second-incarnation", at: date("2026-11-08T10:06:05-07:00"))
        await splitEngine.scan(now: date("2026-11-08T10:06:10-07:00"))
        // Close only W1 (closes at 10:06:30); W2 closes at 10:11:30.
        await splitEngine.closeDueWindows(now: date("2026-11-08T10:07:00-07:00"))
        let w1Lines = try await split.outboxLines(splitEngine)
        #expect(w1Lines.count == 1)
        #expect(w1Lines[0]["path"] as? String == "a.md")
        for file in await splitEngine.outboxFiles() { await splitEngine.markDelivered(file) }

        // Delete never-sealed A2: zero lines emitted.
        try split.delete("a.md")
        await splitEngine.scan(now: date("2026-11-08T10:07:30-07:00"))
        await splitEngine.scan(now: date("2026-11-08T10:08:00-07:00"))
        let splitPendingA = pendingURL(split.store, window: "20261108-100500_300", vault: "Notes", path: "a.md")
        let splitPendingB = pendingURL(split.store, window: "20261108-100500_300", vault: "Notes", path: "b.md")
        #expect(!FileManager.default.fileExists(atPath: splitPendingA.path))
        #expect(FileManager.default.fileExists(atPath: splitPendingB.path))
        #expect(try split.pendingEntryFiles().count == 1)
        // Delete B (which was sealed at A in W1): emits removed A.
        try split.delete("b.md")
        await splitEngine.scan(now: date("2026-11-08T10:08:30-07:00"))
        await splitEngine.scan(now: date("2026-11-08T10:09:00-07:00"))
        await splitEngine.closeDueWindows(now: date("2026-11-08T11:00:00-07:00"))
        let afterLines = try await split.outboxLines(splitEngine)
        #expect(afterLines.count == 1)
        #expect(afterLines[0]["change"] as? String == "removed")
        #expect(afterLines[0]["path"] as? String == "a.md")
        #expect(afterLines[0]["changed_at"] as? String == "2026-11-08T10:08:30-07:00")
    }

    @Test func multiVaultSwitchClosesWindowForInactiveVault() async throws {
        let fixture = try Fixture()
        let other = fixture.base.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createDirectory(at: other.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)

        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        try fixture.write("a.md", "from notes", at: date("2026-11-08T10:01:00-07:00"))
        await engine.scan(now: date("2026-11-08T10:02:00-07:00"))

        await engine.adoptVault(root: other, name: "Other")
        await engine.setFirstSendCleared()
        await engine.closeDueWindows(now: date("2026-11-08T10:10:00-07:00"))
        let notesRow = try #require(try readTableRows(fixture.store, vaultRoot: fixture.root)["a.md"])
        #expect(notesRow["sentWindow"] as? String == "20261108-100000_300")
        #expect(notesRow["pendingKeys"] == nil)
        #expect(try await fixture.outboxLines(engine).count == 1)
        for file in await engine.outboxFiles() { await engine.markDelivered(file) }

        await engine.adoptVault(root: fixture.root, name: "Notes")
        try fixture.delete("a.md")
        await engine.scan(now: date("2026-11-08T10:15:00-07:00"))
        await engine.scan(now: date("2026-11-08T10:16:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T11:00:00-07:00"))
        let lines = try await fixture.outboxLines(engine)
        #expect(lines.count == 1)
        #expect(lines[0]["change"] as? String == "removed")
        #expect(lines[0]["path"] as? String == "a.md")
    }

    @Test func pathReuseSlotAdoptionLexicalOrdersAndEdgeCases() async throws {
        // Basic slot adoption: deleting B transfers slot to A2; deleting A2 before packing emits removed A.
        let basic = try Fixture()
        let basicEngine = try await delivered(basic, [("a.md", "orig")])
        try basic.rename("a.md", to: "b.md")
        await basicEngine.scan(now: date("2026-11-08T09:10:00-07:00"))
        try basic.write("a.md", "replacement", at: date("2026-11-08T09:10:10-07:00"))
        await basicEngine.scan(now: date("2026-11-08T09:10:20-07:00"))
        try basic.delete("b.md")
        await basicEngine.scan(now: date("2026-11-08T09:11:00-07:00"))
        await basicEngine.scan(now: date("2026-11-08T09:11:30-07:00"))
        #expect(try basic.pendingEntryFiles().count == 1)
        try basic.delete("a.md")
        await basicEngine.scan(now: date("2026-11-08T09:12:00-07:00"))
        await basicEngine.scan(now: date("2026-11-08T09:12:30-07:00"))
        await basicEngine.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        let basicLines = try await basic.outboxLines(basicEngine)
        #expect(basicLines.count == 1)
        #expect(basicLines[0]["change"] as? String == "removed")
        #expect(basicLines[0]["path"] as? String == "a.md")

        // Same-scan deletion emits one removal of sealed origin in both lexical orders.
        for (origin, moved) in [("a.md", "b.md"), ("z.md", "a.md")] {
            let lex = try Fixture()
            let lexEngine = try await delivered(lex, [(origin, "orig")])
            try lex.rename(origin, to: moved)
            await lexEngine.scan(now: date("2026-11-08T09:10:00-07:00"))
            try lex.write(origin, "replacement", at: date("2026-11-08T09:10:10-07:00"))
            await lexEngine.scan(now: date("2026-11-08T09:10:20-07:00"))
            try lex.delete(origin)
            try lex.delete(moved)
            await lexEngine.scan(now: date("2026-11-08T09:11:00-07:00"))
            await lexEngine.scan(now: date("2026-11-08T09:11:30-07:00"))
            await lexEngine.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
            let lines = try await lex.outboxLines(lexEngine)
            #expect(lines.count == 1)
            #expect(lines[0]["change"] as? String == "removed")
            #expect(lines[0]["path"] as? String == origin)
        }

        // (a) Slot-transferred A2 renamed A -> E in same window emits renamed A -> E.
        let ren = try Fixture()
        let renEngine = try await delivered(ren, [("a.md", "orig")])
        try ren.rename("a.md", to: "b.md")
        await renEngine.scan(now: date("2026-11-08T09:10:00-07:00"))
        try ren.write("a.md", "replacement", at: date("2026-11-08T09:10:10-07:00"))
        await renEngine.scan(now: date("2026-11-08T09:10:20-07:00"))
        try ren.delete("b.md")
        await renEngine.scan(now: date("2026-11-08T09:11:00-07:00"))
        await renEngine.scan(now: date("2026-11-08T09:11:30-07:00"))
        try ren.rename("a.md", to: "e.md")
        await renEngine.scan(now: date("2026-11-08T09:12:00-07:00"))
        await renEngine.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        let renLines = try await ren.outboxLines(renEngine)
        #expect(renLines.count == 1)
        #expect(renLines[0]["change"] as? String == "renamed")
        #expect(renLines[0]["previous_path"] as? String == "a.md")
        #expect(renLines[0]["path"] as? String == "e.md")

        // (b) Slot-transferred A2 with mtime in W_old <= W0 is re-stamped past W0 and survives reload while outbox/W0 exists.
        let restamp = try Fixture()
        try restamp.write("a.md", "orig", at: date("2026-11-08T08:00:05-07:00"))
        let restampEngine = await restamp.makeEngine()
        await restampEngine.adoptVault(root: restamp.root, name: "Notes")
        await restampEngine.setFirstSendCleared()
        await restampEngine.scan(now: date("2026-11-08T08:30:00-07:00"))
        await restampEngine.closeDueWindows(now: date("2026-11-08T09:00:00-07:00"))
        // Keep outbox/20261108-080000_300 undelivered.
        #expect(await restampEngine.outboxFiles().count == 1)
        try restamp.rename("a.md", to: "b.md")
        await restampEngine.scan(now: date("2026-11-08T09:10:00-07:00"))
        try restamp.write("a.md", "replacement", at: date("2026-11-08T08:01:00-07:00"))
        await restampEngine.scan(now: date("2026-11-08T09:10:30-07:00"))
        try restamp.delete("b.md")
        await restampEngine.scan(now: date("2026-11-08T09:11:00-07:00"))
        await restampEngine.scan(now: date("2026-11-08T09:12:00-07:00"))
        #expect(!FileManager.default.fileExists(atPath: pendingURL(restamp.store, window: "20261108-080000_300", vault: "Notes", path: "a.md").path))
        #expect(FileManager.default.fileExists(atPath: pendingURL(restamp.store, window: "20261108-091000_300", vault: "Notes", path: "a.md").path))

        let reloaded = await restamp.makeEngine()
        await reloaded.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        let restampLines = try await restamp.outboxLines(reloaded)
        #expect(restampLines.contains { ($0["text"] as? String) == "replacement" })
        #expect(restampLines.allSatisfy { ($0["change"] as? String) != "removed" })

        // (c) Unrepresented tooLarge A2 at A does not suppress removed A.
        let large = try Fixture()
        let largeEngine = try await delivered(large, [("a.md", "orig")])
        try large.rename("a.md", to: "b.md")
        await largeEngine.scan(now: date("2026-11-08T09:10:00-07:00"))
        try large.write("a.md", String(repeating: "x", count: ObsidianWire.maxNoteBytes + 1), at: date("2026-11-08T09:10:10-07:00"))
        await largeEngine.scan(now: date("2026-11-08T09:10:20-07:00"))
        try large.delete("b.md")
        await largeEngine.scan(now: date("2026-11-08T09:11:00-07:00"))
        await largeEngine.scan(now: date("2026-11-08T09:11:30-07:00"))
        await largeEngine.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        let largeLines = try await large.outboxLines(largeEngine)
        #expect(largeLines.count == 1)
        #expect(largeLines[0]["change"] as? String == "removed")
        #expect(largeLines[0]["path"] as? String == "a.md")
    }

    @Test func doubleSealedDisplacementAndSameWindowCollapse() async throws {
        func setupDisplaced() async throws -> (Fixture, ObsidianEngine) {
            let fixture = try Fixture()
            let engine = try await delivered(fixture, [("a.md", "note-a"), ("c.md", "note-c")])
            try fixture.rename("a.md", to: "b.md")
            await engine.scan(now: date("2026-11-08T09:10:00-07:00"))
            try fixture.rename("c.md", to: "a.md")
            await engine.scan(now: date("2026-11-08T09:10:30-07:00"))
            try fixture.delete("b.md")
            await engine.scan(now: date("2026-11-08T09:11:00-07:00"))
            await engine.scan(now: date("2026-11-08T09:11:30-07:00"))
            return (fixture, engine)
        }

        // If C seals at A, deleting A emits only removed A.
        let (f1, e1) = try await setupDisplaced()
        await e1.closeDueWindows(now: date("2026-11-08T09:20:00-07:00"))
        for file in await e1.outboxFiles() { await e1.markDelivered(file) }
        try f1.delete("a.md")
        await e1.scan(now: date("2026-11-08T09:25:00-07:00"))
        await e1.scan(now: date("2026-11-08T09:26:00-07:00"))
        await e1.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        let l1 = try await f1.outboxLines(e1)
        #expect(l1.count == 1)
        #expect(l1[0]["change"] as? String == "removed")
        #expect(l1[0]["path"] as? String == "a.md")

        // If C is deleted before packing, both removed A and removed C are emitted.
        let (f2, e2) = try await setupDisplaced()
        try f2.delete("a.md")
        await e2.scan(now: date("2026-11-08T09:12:00-07:00"))
        await e2.scan(now: date("2026-11-08T09:12:30-07:00"))
        await e2.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        let l2 = try await f2.outboxLines(e2)
        #expect(l2.allSatisfy { ($0["change"] as? String) == "removed" })
        #expect(Set(l2.compactMap { $0["path"] as? String }) == ["a.md", "c.md"])

        // Same-window C -> A -> E emits renamed C -> E and removed A.
        let (f3, e3) = try await setupDisplaced()
        try f3.rename("a.md", to: "e.md")
        await e3.scan(now: date("2026-11-08T09:12:00-07:00"))
        await e3.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        let l3 = try await f3.outboxLines(e3)
        #expect(l3.count == 2)
        #expect(line(l3, "e.md")?["change"] as? String == "renamed")
        #expect(line(l3, "e.md")?["previous_path"] as? String == "c.md")
        #expect(line(l3, "a.md")?["change"] as? String == "removed")

        // Same-window away-and-back C -> A -> C emits changed C and removed A.
        let (f4, e4) = try await setupDisplaced()
        try f4.rename("a.md", to: "c.md")
        await e4.scan(now: date("2026-11-08T09:12:00-07:00"))
        await e4.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        let l4 = try await f4.outboxLines(e4)
        #expect(l4.count == 2)
        #expect(line(l4, "c.md")?["change"] as? String == "changed")
        #expect(line(l4, "a.md")?["change"] as? String == "removed")
    }

    @Test func slotTransferOntoUnsealedCrossPathOccupantAndBackdatedClose() async throws {
        func setupCrossPath(cMtime: String, cScanAt: String) async throws -> (Fixture, ObsidianEngine) {
            let fixture = try Fixture()
            let engine = try await delivered(fixture, [("a.md", "note-a")])
            try fixture.write("c.md", "note-c", at: date(cMtime))
            await engine.scan(now: date(cScanAt))
            try fixture.rename("a.md", to: "b.md")
            await engine.scan(now: date("2026-11-08T09:10:00-07:00"))
            try fixture.rename("c.md", to: "a.md")
            await engine.scan(now: date("2026-11-08T09:10:10-07:00"))
            try fixture.delete("b.md")
            await engine.scan(now: date("2026-11-08T09:10:20-07:00"))
            await engine.scan(now: date("2026-11-08T09:10:30-07:00"))
            return (fixture, engine)
        }

        // Deleting a.md before W1 closes emits only removed a.md (no removed c.md).
        let (fa1, ea1) = try await setupCrossPath(cMtime: "2026-11-08T09:06:00-07:00", cScanAt: "2026-11-08T09:06:30-07:00")
        try fa1.delete("a.md")
        await ea1.scan(now: date("2026-11-08T09:10:40-07:00"))
        await ea1.scan(now: date("2026-11-08T09:10:50-07:00"))
        await ea1.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        let la1 = try await fa1.outboxLines(ea1)
        #expect(la1.count == 1)
        #expect(la1[0]["change"] as? String == "removed")
        #expect(la1[0]["path"] as? String == "a.md")
        #expect(try pendingDirCount(fa1.store) == 0)

        // Closing W1 (changed c.md) while W2 stays open, then deleting a.md emits both removed a.md and removed c.md.
        let (fa2, ea2) = try await setupCrossPath(cMtime: "2026-11-08T09:06:00-07:00", cScanAt: "2026-11-08T09:06:30-07:00")
        await ea2.closeDueWindows(now: date("2026-11-08T09:12:00-07:00"))
        let fa2W1 = try await fa2.outboxLines(ea2)
        #expect(fa2W1.count == 1)
        #expect(fa2W1[0]["change"] as? String == "changed")
        #expect(fa2W1[0]["path"] as? String == "c.md")
        for file in await ea2.outboxFiles() { await ea2.markDelivered(file) }
        try fa2.delete("a.md")
        await ea2.scan(now: date("2026-11-08T09:12:10-07:00"))
        await ea2.scan(now: date("2026-11-08T09:12:20-07:00"))
        await ea2.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        let la2 = try await fa2.outboxLines(ea2)
        #expect(la2.count == 2)
        #expect(la2.allSatisfy { ($0["change"] as? String) == "removed" })
        #expect(Set(la2.compactMap { $0["path"] as? String }) == ["a.md", "c.md"])

        // Closing W1 then W2 (renamed c -> a) clears displacedSealedPaths.
        let (fa3, ea3) = try await setupCrossPath(cMtime: "2026-11-08T09:06:00-07:00", cScanAt: "2026-11-08T09:06:30-07:00")
        await ea3.closeDueWindows(now: date("2026-11-08T09:12:00-07:00"))
        let rowAfterW1 = try #require(try readTableRows(fa3.store, vaultRoot: fa3.root)["a.md"])
        #expect(rowAfterW1["sealedPath"] as? String == "c.md")
        #expect(rowAfterW1["displacedSealedPaths"] as? [String] == ["a.md"])
        #expect(rowAfterW1["displacedSealedWindow"] as? String == "20261108-080000_300")
        await ea3.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        let rowAfterW2 = try #require(try readTableRows(fa3.store, vaultRoot: fa3.root)["a.md"])
        #expect(rowAfterW2["sealedPath"] as? String == "a.md")
        #expect(rowAfterW2["displacedSealedPaths"] == nil)
        #expect(rowAfterW2["displacedSealedWindow"] == nil)
        for file in await ea3.outboxFiles() { await ea3.markDelivered(file) }
        try fa3.delete("a.md")
        await ea3.scan(now: date("2026-11-08T10:05:00-07:00"))
        await ea3.scan(now: date("2026-11-08T10:05:10-07:00"))
        await ea3.closeDueWindows(now: date("2026-11-08T10:20:00-07:00"))
        let la3 = try await fa3.outboxLines(ea3)
        #expect(la3.count == 1)
        #expect(la3[0]["change"] as? String == "removed")
        #expect(la3[0]["path"] as? String == "a.md")

        // Backdated c.md in W_old < W0: W_old closes while W2 stays open, then deleting a.md emits both removed a.md and removed c.md.
        let (fb, eb) = try await setupCrossPath(cMtime: "2026-11-08T07:00:00-07:00", cScanAt: "2026-11-08T09:06:30-07:00")
        await eb.closeDueWindows(now: date("2026-11-08T09:11:00-07:00"))
        let fbOld = try await fb.outboxLines(eb)
        #expect(fbOld.count == 1)
        #expect(fbOld[0]["change"] as? String == "changed")
        #expect(fbOld[0]["path"] as? String == "c.md")
        for file in await eb.outboxFiles() { await eb.markDelivered(file) }
        try fb.delete("a.md")
        await eb.scan(now: date("2026-11-08T09:12:00-07:00"))
        await eb.scan(now: date("2026-11-08T09:12:10-07:00"))
        await eb.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        let lb = try await fb.outboxLines(eb)
        #expect(lb.count == 2)
        #expect(lb.allSatisfy { ($0["change"] as? String) == "removed" })
        #expect(Set(lb.compactMap { $0["path"] as? String }) == ["a.md", "c.md"])

        // Before W1 closes, renaming a -> e or a -> c in W2 emits removed a.md; deleting the destination before W1 closes emits no removed c.md.
        for dest in ["e.md", "c.md"] {
            let (fc, ec) = try await setupCrossPath(cMtime: "2026-11-08T09:06:00-07:00", cScanAt: "2026-11-08T09:06:30-07:00")
            try fc.rename("a.md", to: dest)
            await ec.scan(now: date("2026-11-08T09:10:40-07:00"))
            let removedPending = try JSONDecoder().decode(
                ObsidianPendingEntry.self,
                from: Data(contentsOf: pendingURL(fc.store, window: "20261108-091000_300", vault: "Notes", path: "a.md"))
            )
            #expect(removedPending.change == .removed)
            let destPending = try JSONDecoder().decode(
                ObsidianPendingEntry.self,
                from: Data(contentsOf: pendingURL(fc.store, window: "20261108-091000_300", vault: "Notes", path: dest))
            )
            #expect(destPending.change == (dest == "c.md" ? .changed : .renamed))
            try fc.delete(dest)
            await ec.scan(now: date("2026-11-08T09:10:50-07:00"))
            await ec.scan(now: date("2026-11-08T09:11:00-07:00"))
            await ec.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
            let lc = try await fc.outboxLines(ec)
            #expect(lc.count == 1)
            #expect(lc[0]["change"] as? String == "removed")
            #expect(lc[0]["path"] as? String == "a.md")
            #expect(try pendingDirCount(fc.store) == 0)
        }

        // Normal sealed a -> b (W1) -> a (W2) -> e (W2) emits no spurious removed a.md; deleting e before W1 closes still emits removed a.md.
        let fn = try Fixture()
        let en = try await delivered(fn, [("a.md", "note-a")])
        try fn.rename("a.md", to: "b.md")
        await en.scan(now: date("2026-11-08T09:06:00-07:00"))
        try fn.rename("b.md", to: "a.md")
        await en.scan(now: date("2026-11-08T09:10:00-07:00"))
        try fn.rename("a.md", to: "e.md")
        await en.scan(now: date("2026-11-08T09:10:10-07:00"))
        #expect(!FileManager.default.fileExists(atPath: pendingURL(fn.store, window: "20261108-091000_300", vault: "Notes", path: "a.md").path))
        let movedPending = try JSONDecoder().decode(
            ObsidianPendingEntry.self,
            from: Data(contentsOf: pendingURL(fn.store, window: "20261108-091000_300", vault: "Notes", path: "e.md"))
        )
        #expect(movedPending.change == .renamed)
        #expect(movedPending.previousPath == "b.md")
        try fn.delete("e.md")
        await en.scan(now: date("2026-11-08T09:10:20-07:00"))
        await en.scan(now: date("2026-11-08T09:10:30-07:00"))
        await en.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        let ln = try await fn.outboxLines(en)
        #expect(ln.count == 1)
        #expect(ln[0]["change"] as? String == "removed")
        #expect(ln[0]["path"] as? String == "a.md")
        #expect(try pendingDirCount(fn.store) == 0)
    }

    @Test func deleteRecreateAndRenameOverPendingRemoved() async throws {
        // Cross-window: A deleted W1, A2 created W2, A2 deleted W3 -> keeps W1 removed A, drops W2 A2.
        let cross = try Fixture()
        let crossEngine = try await delivered(cross, [("a.md", "v0")])
        try cross.delete("a.md")
        await crossEngine.scan(now: date("2026-11-08T09:10:00-07:00"))
        await crossEngine.scan(now: date("2026-11-08T09:11:00-07:00"))
        try cross.write("a.md", "a2", at: date("2026-11-08T09:16:00-07:00"))
        await crossEngine.scan(now: date("2026-11-08T09:16:10-07:00"))
        try cross.delete("a.md")
        await crossEngine.scan(now: date("2026-11-08T09:21:00-07:00"))
        await crossEngine.scan(now: date("2026-11-08T09:22:00-07:00"))
        await crossEngine.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        let crossLines = try await cross.outboxLines(crossEngine)
        #expect(crossLines.count == 1)
        #expect(crossLines[0]["change"] as? String == "removed")
        #expect(crossLines[0]["changed_at"] as? String == "2026-11-08T09:10:00-07:00")

        // Same-window: A deleted W1, A2 created W1, A2 deleted W2 -> emits removed A.
        let same = try Fixture()
        let sameEngine = try await delivered(same, [("a.md", "v0")])
        try same.delete("a.md")
        await sameEngine.scan(now: date("2026-11-08T09:10:00-07:00"))
        await sameEngine.scan(now: date("2026-11-08T09:11:00-07:00"))
        try same.write("a.md", "a2", at: date("2026-11-08T09:12:00-07:00"))
        await sameEngine.scan(now: date("2026-11-08T09:12:10-07:00"))
        try same.delete("a.md")
        await sameEngine.scan(now: date("2026-11-08T09:16:00-07:00"))
        await sameEngine.scan(now: date("2026-11-08T09:17:00-07:00"))
        await sameEngine.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        let sameLines = try await same.outboxLines(sameEngine)
        #expect(sameLines.count == 1)
        #expect(sameLines[0]["change"] as? String == "removed")
        #expect(sameLines[0]["path"] as? String == "a.md")

        // .renamed old -> A onto pending .removed A: same-window unsealed emits changed A and adopts slot.
        let r1 = try Fixture()
        let re1 = try await delivered(r1, [("a.md", "v0")])
        try r1.delete("a.md")
        await re1.scan(now: date("2026-11-08T09:10:00-07:00"))
        await re1.scan(now: date("2026-11-08T09:11:00-07:00"))
        try r1.write("old.md", "fresh", at: date("2026-11-08T09:11:30-07:00"))
        await re1.scan(now: date("2026-11-08T09:11:35-07:00"))
        try r1.rename("old.md", to: "a.md")
        await re1.scan(now: date("2026-11-08T09:12:00-07:00"))
        await re1.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        let rl1 = try await r1.outboxLines(re1)
        #expect(rl1.count == 1)
        #expect(rl1[0]["change"] as? String == "changed")
        #expect(rl1[0]["path"] as? String == "a.md")
        #expect(rl1[0]["text"] as? String == "fresh")

        // Deleting that slot-adopted A before packing emits removed A.
        let r1b = try Fixture()
        let re1b = try await delivered(r1b, [("a.md", "v0")])
        try r1b.delete("a.md")
        await re1b.scan(now: date("2026-11-08T09:10:00-07:00"))
        await re1b.scan(now: date("2026-11-08T09:11:00-07:00"))
        try r1b.write("old.md", "fresh", at: date("2026-11-08T09:11:30-07:00"))
        await re1b.scan(now: date("2026-11-08T09:11:35-07:00"))
        try r1b.rename("old.md", to: "a.md")
        await re1b.scan(now: date("2026-11-08T09:12:00-07:00"))
        try r1b.delete("a.md")
        await re1b.scan(now: date("2026-11-08T09:16:00-07:00"))
        await re1b.scan(now: date("2026-11-08T09:17:00-07:00"))
        await re1b.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        let rl1b = try await r1b.outboxLines(re1b)
        #expect(rl1b.count == 1)
        #expect(rl1b[0]["change"] as? String == "removed")
        #expect(rl1b[0]["path"] as? String == "a.md")

        // Cross-window unsealed old (09:05 + 09:10 edit) renamed -> A in W1 (09:10) over pending .removed A defers, then emits in 09:15.
        let r2 = try Fixture()
        let re2 = try await delivered(r2, [("a.md", "v0")])
        try r2.delete("a.md")
        await re2.scan(now: date("2026-11-08T09:10:00-07:00"))
        await re2.scan(now: date("2026-11-08T09:11:00-07:00"))
        try r2.write("old.md", "earlier", at: date("2026-11-08T09:06:00-07:00"))
        await re2.scan(now: date("2026-11-08T09:11:30-07:00"))
        try r2.write("old.md", "edited", at: date("2026-11-08T09:11:40-07:00"))
        await re2.scan(now: date("2026-11-08T09:11:45-07:00"))
        try r2.rename("old.md", to: "a.md")
        await re2.scan(now: date("2026-11-08T09:12:00-07:00"))
        #expect(try readTableRows(r2.store, vaultRoot: r2.root)["old.md"] != nil)
        await re2.scan(now: date("2026-11-08T09:16:00-07:00"))
        await re2.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        let rl2 = try await r2.outboxLines(re2)
        #expect(rl2.count == 4)
        #expect(rl2[0]["change"] as? String == "changed")
        #expect(rl2[0]["path"] as? String == "old.md")
        #expect(rl2[1]["change"] as? String == "removed")
        #expect(rl2[1]["path"] as? String == "a.md")
        #expect(rl2[2]["change"] as? String == "changed")
        #expect(rl2[2]["path"] as? String == "old.md")
        #expect(rl2[3]["change"] as? String == "renamed")
        #expect(rl2[3]["previous_path"] as? String == "old.md")
        #expect(rl2[3]["path"] as? String == "a.md")

        // Missing outside pending entry (09:05) fails closed and still defers the 09:10 rename over pending .removed A.
        let r2b = try Fixture()
        let re2b = try await delivered(r2b, [("a.md", "v0")])
        try r2b.delete("a.md")
        await re2b.scan(now: date("2026-11-08T09:10:00-07:00"))
        await re2b.scan(now: date("2026-11-08T09:11:00-07:00"))
        try r2b.write("old.md", "earlier", at: date("2026-11-08T09:06:00-07:00"))
        await re2b.scan(now: date("2026-11-08T09:11:30-07:00"))
        try r2b.write("old.md", "edited", at: date("2026-11-08T09:11:40-07:00"))
        await re2b.scan(now: date("2026-11-08T09:11:45-07:00"))
        try FileManager.default.removeItem(at: pendingURL(r2b.store, window: "20261108-090500_300", vault: "Notes", path: "old.md"))
        try r2b.rename("old.md", to: "a.md")
        await re2b.scan(now: date("2026-11-08T09:12:00-07:00"))
        #expect(try readTableRows(r2b.store, vaultRoot: r2b.root)["old.md"] != nil)
        await re2b.scan(now: date("2026-11-08T09:16:00-07:00"))
        await re2b.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        let rl2b = try await r2b.outboxLines(re2b)
        #expect(rl2b.count == 3)
        #expect(rl2b[0]["change"] as? String == "removed")
        #expect(rl2b[0]["path"] as? String == "a.md")
        #expect(rl2b[1]["change"] as? String == "changed")
        #expect(rl2b[1]["path"] as? String == "old.md")
        #expect(rl2b[2]["change"] as? String == "renamed")
        #expect(rl2b[2]["previous_path"] as? String == "old.md")
        #expect(rl2b[2]["path"] as? String == "a.md")

        // Sealed old != A renamed -> A in W1 over pending .removed A defers in W1, then succeeds in 09:15.
        let r3 = try Fixture()
        let re3 = try await delivered(r3, [("a.md", "va"), ("old.md", "vo")])
        try r3.delete("a.md")
        await re3.scan(now: date("2026-11-08T09:10:00-07:00"))
        await re3.scan(now: date("2026-11-08T09:11:00-07:00"))
        try r3.rename("old.md", to: "a.md")
        await re3.scan(now: date("2026-11-08T09:12:00-07:00"))
        #expect(try readTableRows(r3.store, vaultRoot: r3.root)["old.md"] != nil)
        await re3.scan(now: date("2026-11-08T09:16:00-07:00"))
        await re3.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        let rl3 = try await r3.outboxLines(re3)
        #expect(rl3.count == 2)
        #expect(rl3[0]["change"] as? String == "removed")
        #expect(rl3[1]["change"] as? String == "renamed")
        #expect(rl3[1]["previous_path"] as? String == "old.md")
    }

    @Test func collisionBumpsDefersAtomicallyAndAllowsClockRollback() async throws {
        // Legacy nil-vs-nil collision: defers when observed collides, bumps & succeeds once observed advances.
        let col = try Fixture()
        try writeJSON([
            "enabled": true,
            "vaultPath": col.root.path,
            "vaultName": "Notes",
            "firstSendCleared": true,
            "firstScanDone": true,
            "firstSyncDelivered": 0,
            "lastScanMs": epoch("2026-11-08T09:40:30-07:00") * 1000,
        ], to: col.store.appendingPathComponent("state.json"))
        try writeJSON([
            "rows": [
                "b.md": [
                    "mtimeMs": epoch("2026-11-08T09:40:00-07:00") * 1000,
                    "size": 4,
                    "fileID": 10,
                    "contentHash": ObsidianWire.sha256Hex(Data("body".utf8)),
                    "lastReportedMs": epoch("2026-11-08T09:40:00-07:00") * 1000,
                    "sentWindow": "20261108-080000_300",
                    "heldSinceMs": epoch("2026-11-08T09:40:30-07:00") * 1000,
                    "tooLarge": false,
                ] as [String: Any],
            ] as [String: Any],
        ], to: tableURL(col.store, vaultRoot: col.root))
        let renamePending = pendingURL(col.store, window: "20261108-094000_300", vault: "Notes", path: "b.md")
        try writeJSON([
            "vault": "Notes",
            "change": "renamed",
            "path": "b.md",
            "previousPath": "a.md",
            "changedAt": ["epochSeconds": epoch("2026-11-08T09:40:05-07:00"), "offsetSeconds": Int64(-25200)] as [String: Int64],
            "observedAt": ["epochSeconds": epoch("2026-11-08T09:40:10-07:00"), "offsetSeconds": Int64(-25200)] as [String: Int64],
            "text": "body",
            "contentHash": ObsidianWire.sha256Hex(Data("body".utf8)),
            "firstSeen": false,
        ], to: renamePending)
        let blocker = pendingURL(col.store, window: "20261108-094000_300", vault: "Notes", path: "a.md")
        try writeJSON([
            "vault": "Notes",
            "change": "changed",
            "path": "a.md",
            "changedAt": ["epochSeconds": epoch("2026-11-08T09:40:15-07:00"), "offsetSeconds": Int64(-25200)] as [String: Int64],
            "observedAt": ["epochSeconds": epoch("2026-11-08T09:40:15-07:00"), "offsetSeconds": Int64(-25200)] as [String: Int64],
            "text": "other",
            "contentHash": ObsidianWire.sha256Hex(Data("other".utf8)),
            "firstSeen": true,
        ], to: blocker)

        let colEngine = await col.makeEngine()
        await colEngine.scan(now: date("2026-11-08T09:41:00-07:00"))
        // Deferred atomically: b.md pending entry and table row both remain intact.
        #expect(FileManager.default.fileExists(atPath: renamePending.path))
        #expect(try readTableRows(col.store, vaultRoot: col.root)["b.md"] != nil)

        // Advance observed to 09:45 window (free): succeeds and bumps removed a.md to 09:45.
        await colEngine.scan(now: date("2026-11-08T09:46:00-07:00"))
        #expect(!FileManager.default.fileExists(atPath: renamePending.path))
        #expect(FileManager.default.fileExists(atPath: blocker.path))
        #expect(FileManager.default.fileExists(atPath: pendingURL(col.store, window: "20261108-094500_300", vault: "Notes", path: "a.md").path))

        // observed == sentWindow defers until observed advances.
        let sameWin = try Fixture()
        try sameWin.write("a.md", "v0", at: date("2026-11-08T09:40:05-07:00"))
        let sameWinEngine = await sameWin.makeEngine()
        await sameWinEngine.adoptVault(root: sameWin.root, name: "Notes")
        await sameWinEngine.setFirstSendCleared()
        await sameWinEngine.scan(now: date("2026-11-08T09:40:10-07:00"))
        await sameWinEngine.closeDueWindows(now: date("2026-11-08T09:47:00-07:00"))
        for file in await sameWinEngine.outboxFiles() { await sameWinEngine.markDelivered(file) }
        try sameWin.delete("a.md")
        await sameWinEngine.scan(now: date("2026-11-08T09:42:00-07:00"))
        await sameWinEngine.scan(now: date("2026-11-08T09:43:00-07:00"))
        #expect(try sameWin.pendingEntryFiles().isEmpty)
        #expect(try readTableRows(sameWin.store, vaultRoot: sameWin.root)["a.md"] != nil)
        await sameWinEngine.scan(now: date("2026-11-08T09:46:00-07:00"))
        await sameWinEngine.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        #expect(try await sameWin.outboxLines(sameWinEngine).first?["change"] as? String == "removed")

        // Clock rollback (observed < sentWindow) does not stall.
        let back = try Fixture()
        try back.write("a.md", "v0", at: date("2026-11-08T10:01:00-07:00"))
        let backEngine = await back.makeEngine()
        await backEngine.adoptVault(root: back.root, name: "Notes")
        await backEngine.setFirstSendCleared()
        await backEngine.scan(now: date("2026-11-08T10:02:00-07:00"))
        await backEngine.closeDueWindows(now: date("2026-11-08T10:10:00-07:00"))
        for file in await backEngine.outboxFiles() { await backEngine.markDelivered(file) }
        try back.delete("a.md")
        await backEngine.scan(now: date("2026-11-08T09:01:00-07:00"))
        await backEngine.scan(now: date("2026-11-08T09:06:00-07:00"))
        await backEngine.closeDueWindows(now: date("2026-11-08T09:20:00-07:00"))
        let backLines = try await back.outboxLines(backEngine)
        #expect(backLines.count == 1)
        #expect(backLines[0]["change"] as? String == "removed")
        #expect(backLines[0]["changed_at"] as? String == "2026-11-08T09:06:00-07:00")
    }

    @Test func unconfirmedDeletesAndUnreadablePendingFilePreservePending() async throws {
        let fixture = try Fixture()
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        try fixture.write("a.md", "keep", at: date("2026-11-08T10:01:00-07:00"))
        await engine.scan(now: date("2026-11-08T10:02:00-07:00"))

        // Single-miss hold preserves pending entry.
        try fixture.delete("a.md")
        await engine.scan(now: date("2026-11-08T10:06:00-07:00"))
        #expect(try fixture.pendingEntryFiles().count == 1)

        // Failed directory preserves pending entry.
        fixture.walkHook.value = { walk in
            walk.unreachableDirectories.insert("sub")
            walk.failedDirectories.insert("sub")
        }
        await engine.scan(now: date("2026-11-08T10:07:00-07:00"))
        #expect(try fixture.pendingEntryFiles().count == 1)

        // Placeholder newcomer of matching size preserves pending entry.
        fixture.walkHook.value = nil
        try fixture.write("p.md", "same", at: date("2026-11-08T10:01:00-07:00"))
        fixture.walkHook.value = { walk in walk.notes["p.md"]?.isPlaceholder = true }
        await engine.scan(now: date("2026-11-08T10:08:00-07:00"))
        #expect(try fixture.pendingEntryFiles().count == 1)
        fixture.walkHook.value = nil
        try fixture.delete("p.md")

        // Unreadable newcomer of matching size preserves pending entry.
        try fixture.write("u.md", "same", at: date("2026-11-08T10:01:00-07:00"))
        try fixture.setPermissions("u.md", 0o000)
        defer { try? fixture.setPermissions("u.md", 0o644) }
        await engine.scan(now: date("2026-11-08T10:08:30-07:00"))
        #expect(try fixture.pendingEntryFiles().count == 1)
        try fixture.setPermissions("u.md", 0o644)
        try fixture.delete("u.md")

        // Unreadable pending file defers confirmed delete; succeeds once readable again.
        let entry = try #require(try fixture.pendingEntryFiles().first)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: entry.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: entry.path) }
        await engine.scan(now: date("2026-11-08T10:09:00-07:00"))
        #expect(try fixture.pendingEntryFiles().count == 1)

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: entry.path)
        await engine.scan(now: date("2026-11-08T10:10:00-07:00"))
        #expect(try fixture.pendingEntryFiles().isEmpty)
        await engine.closeDueWindows(now: date("2026-11-08T11:00:00-07:00"))
        #expect(try await fixture.outboxLines(engine).isEmpty)
    }

    @Test func unrelatedSiblingsAndSecondVaultSamePathStayIntact() async throws {
        let fixture = try Fixture()
        let other = fixture.base.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createDirectory(at: other.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        try writeVaultFile(other, "a.md", "other vault text", at: date("2026-11-08T10:01:00-07:00"))
        try fixture.write("a.md", "notes vault text", at: date("2026-11-08T10:01:00-07:00"))
        try fixture.write("keep.md", "sibling intact", at: date("2026-11-08T10:01:00-07:00"))

        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: other, name: "Other")
        await engine.setFirstSendCleared()
        await engine.scan(now: date("2026-11-08T10:02:00-07:00"))

        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: date("2026-11-08T10:02:30-07:00"))

        try fixture.delete("a.md")
        await engine.scan(now: date("2026-11-08T10:06:00-07:00"))
        await engine.scan(now: date("2026-11-08T10:07:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T11:00:00-07:00"))

        let lines = try await fixture.outboxLines(engine)
        #expect(lines.count == 2)
        #expect(lines.contains { ($0["vault"] as? String) == "Notes" && ($0["path"] as? String) == "keep.md" && ($0["text"] as? String) == "sibling intact" })
        #expect(lines.contains { ($0["vault"] as? String) == "Other" && ($0["path"] as? String) == "a.md" && ($0["text"] as? String) == "other vault text" })
    }

    @Test func alreadyPackedOutboxAndAsideStayByteIdenticalOnDelete() async throws {
        let fixture = try Fixture()
        try fixture.write("a.md", "packed", at: date("2026-11-08T08:00:00-07:00"))
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        await engine.scan(now: date("2026-11-08T08:30:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T09:00:00-07:00"))
        let packedFile = try #require(await engine.outboxFiles().first)
        let packedBytes = try Data(contentsOf: packedFile.url)

        // Add an aside file and verify it also stays byte-identical on delete.
        let asideFile = fixture.store.appendingPathComponent("aside/20261108-070000_300/obsidian_aside.jsonl")
        let asideBytes = Data("{\"aside\":true}\n".utf8)
        try FileManager.default.createDirectory(at: asideFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try asideBytes.write(to: asideFile)

        // Later pending edit in W1 is dropped, while removed targets the sealed path and packed stays identical.
        try fixture.write("a.md", "later unsent edit", at: date("2026-11-08T10:01:00-07:00"))
        await engine.scan(now: date("2026-11-08T10:02:00-07:00"))
        try fixture.delete("a.md")
        await engine.scan(now: date("2026-11-08T10:06:00-07:00"))
        await engine.scan(now: date("2026-11-08T10:07:00-07:00"))
        await engine.closeDueWindows(now: date("2026-11-08T11:00:00-07:00"))

        #expect(try Data(contentsOf: packedFile.url) == packedBytes)
        #expect(try Data(contentsOf: asideFile) == asideBytes)
        let allLines = try await fixture.outboxLines(engine)
        #expect(allLines.count == 2)
        #expect(allLines[0]["text"] as? String == "packed")
        #expect(allLines[1]["change"] as? String == "removed")
        #expect(allLines[1]["path"] as? String == "a.md")
    }

    @Test func diskCommitAndSourceTotalsRecovery() async throws {
        // commit-staging/ permissions are 0o700, and crash-before-commit.json cleans commit-staging/ without touching staging/upload-*.
        let fixture = try Fixture()
        let totalsDir = fixture.base.appendingPathComponent("totals", isDirectory: true)
        let store = SourceTotals(directory: totalsDir, clock: .init(now: date("2026-11-08T08:00:00-07:00"), timeZone: denver))
        let engine = ObsidianEngine(directory: fixture.store, timeZone: { denver }, sourceTotals: store)
        await engine.load()
        let commitStaging = fixture.store.appendingPathComponent("commit-staging", isDirectory: true)
        let perms = try FileManager.default.attributesOfItem(atPath: commitStaging.path)[.posixPermissions] as? Int
        #expect(perms == 0o700)

        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()
        try fixture.write("seed.md", "seed", at: date("2026-11-08T08:00:00-07:00"))
        await engine.scan(now: date("2026-11-08T08:30:00-07:00"))
        let leftover = commitStaging.appendingPathComponent("orphan")
        try Data("junk".utf8).write(to: leftover)
        let uploadBody = await engine.stagingDirectory.appendingPathComponent("upload-active")
        try Data("in-flight".utf8).write(to: uploadBody)
        let stateBefore = try Data(contentsOf: fixture.store.appendingPathComponent("state.json"))
        let tableBefore = try Data(contentsOf: tableURL(fixture.store, vaultRoot: fixture.root))
        let totalsBefore = store.view()?.obsidianTotal

        _ = await engine.outboxFiles()
        #expect(!FileManager.default.fileExists(atPath: leftover.path))
        #expect(try Data(contentsOf: uploadBody) == Data("in-flight".utf8))
        #expect(try Data(contentsOf: fixture.store.appendingPathComponent("state.json")) == stateBefore)
        #expect(try Data(contentsOf: tableURL(fixture.store, vaultRoot: fixture.root)) == tableBefore)
        #expect(store.view()?.obsidianTotal == totalsBefore)

        // Simulated first-scan staging failure leaves firstScanDone, firstSyncTotal, lastScanMs unchanged.
        let failFix = try Fixture()
        let failTotals = SourceTotals(directory: failFix.base.appendingPathComponent("totals"), clock: .init(now: date("2026-11-08T08:00:00-07:00"), timeZone: denver))
        let failEngine = ObsidianEngine(directory: failFix.store, timeZone: { denver }, sourceTotals: failTotals)
        await failEngine.adoptVault(root: failFix.root, name: "Notes")
        await failEngine.setFirstSendCleared()
        let failStaging = failFix.store.appendingPathComponent("commit-staging")
        try FileManager.default.removeItem(at: failStaging)
        try Data("blocker".utf8).write(to: failStaging)
        defer {
            try? FileManager.default.removeItem(at: failStaging)
            try? FileManager.default.createDirectory(at: failStaging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        try failFix.write("a.md", "hello", at: date("2026-11-08T08:00:00-07:00"))
        let failedSnap = await failEngine.scan(now: date("2026-11-08T08:30:00-07:00"))
        #expect(await failEngine.lastScanSucceeded == false)
        #expect(failedSnap.state.firstScanDone == false)
        #expect(failedSnap.state.firstSyncTotal == nil)
        #expect(failedSnap.state.lastScanMs == nil)

        // Mid-apply(commit) crash rolls forward idempotently (move 1 missing, move 2 staged, delete already gone, deepest-first rmdir).
        let midFix = try Fixture()
        try FileManager.default.createDirectory(at: midFix.store.appendingPathComponent("commit-staging"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(at: midFix.store.appendingPathComponent("pending/20261108-080000_300/nested"), withIntermediateDirectories: true)
        try writeFile("moved-already\n", to: midFix.store.appendingPathComponent("outbox/20261108-080000_300/first.jsonl"))
        try Data("second-payload\n".utf8).write(to: midFix.store.appendingPathComponent("commit-staging/m2"))
        try writeJSON([
            "deletes": ["pending/20261108-080000_300/already-gone.json"] as [String],
            "moves": [
                ["from": "commit-staging/m1-gone", "to": "outbox/20261108-080000_300/first.jsonl", "skipIfExists": true] as [String: Any],
                ["from": "commit-staging/m2", "to": "outbox/20261108-080000_300/second.jsonl", "skipIfExists": true] as [String: Any],
            ] as [[String: Any]],
            "removeEmptyDirs": ["pending/20261108-080000_300", "pending/20261108-080000_300/nested"] as [String],
        ], to: midFix.store.appendingPathComponent("commit.json"))
        let midEngine = await midFix.makeEngine()
        #expect(!FileManager.default.fileExists(atPath: midFix.store.appendingPathComponent("commit.json").path))
        #expect(!FileManager.default.fileExists(atPath: midFix.store.appendingPathComponent("pending/20261108-080000_300").path))
        #expect(await midEngine.outboxFiles().count == 2)

        // In-process apply(commit) failure recovers without double-counting on [.added(hA), .renamed(hA, hB)].
        let rFix = try Fixture()
        let rTotals = SourceTotals(directory: rFix.base.appendingPathComponent("totals"), clock: .init(now: date("2026-11-08T08:00:00-07:00"), timeZone: denver))
        let rEngine = ObsidianEngine(directory: rFix.store, timeZone: { denver }, sourceTotals: rTotals)
        await rEngine.adoptVault(root: rFix.root, name: "Notes")
        await rEngine.setFirstSendCleared()
        await rEngine.scan(now: date("2026-11-08T08:00:00-07:00"))
        try rFix.write("a.md", "alpha", at: date("2026-11-08T09:01:00-07:00"))
        await rEngine.scan(now: date("2026-11-08T09:02:00-07:00"))
        try rFix.rename("a.md", to: "b.md")
        await rEngine.scan(now: date("2026-11-08T09:11:00-07:00"))
        let rOutbox = rFix.store.appendingPathComponent("outbox")
        try FileManager.default.removeItem(at: rOutbox)
        try Data("file".utf8).write(to: rOutbox)
        await rEngine.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        #expect(rTotals.view()?.obsidianTotal == 1)
        #expect(await rEngine.outboxFiles().isEmpty)
        try FileManager.default.removeItem(at: rOutbox)
        try FileManager.default.createDirectory(at: rOutbox, withIntermediateDirectories: true)
        await rEngine.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        #expect(rTotals.view()?.obsidianTotal == 1)
        #expect(try await rFix.outboxLines(rEngine).count == 2)

        // In-process apply(commit) failure recovers without double-counting on [.removed(hA), .added(hA)].
        let dFix = try Fixture()
        let dTotals = SourceTotals(directory: dFix.base.appendingPathComponent("totals"), clock: .init(now: date("2026-11-08T08:00:00-07:00"), timeZone: denver))
        let dEngine = ObsidianEngine(directory: dFix.store, timeZone: { denver }, sourceTotals: dTotals)
        await dEngine.adoptVault(root: dFix.root, name: "Notes")
        await dEngine.setFirstSendCleared()
        try dFix.write("a.md", "baseline", at: date("2026-11-08T08:00:00-07:00"))
        await dEngine.scan(now: date("2026-11-08T08:30:00-07:00"))
        await dEngine.closeDueWindows(now: date("2026-11-08T09:00:00-07:00"))
        for file in await dEngine.outboxFiles() { await dEngine.markDelivered(file) }
        try dFix.delete("a.md")
        await dEngine.scan(now: date("2026-11-08T09:01:00-07:00"))
        await dEngine.scan(now: date("2026-11-08T09:02:00-07:00"))
        try dFix.write("a.md", "recreated", at: date("2026-11-08T09:11:00-07:00"))
        await dEngine.scan(now: date("2026-11-08T09:12:00-07:00"))
        let dOutbox = dFix.store.appendingPathComponent("outbox")
        try FileManager.default.removeItem(at: dOutbox)
        try Data("file".utf8).write(to: dOutbox)
        await dEngine.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        #expect(dTotals.view()?.obsidianTotal == 1)
        #expect(await dEngine.outboxFiles().isEmpty)
        try FileManager.default.removeItem(at: dOutbox)
        try FileManager.default.createDirectory(at: dOutbox, withIntermediateDirectories: true)
        await dEngine.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        #expect(dTotals.view()?.obsidianTotal == 1)
        #expect(try await dFix.outboxLines(dEngine).count == 2)

        // discardUnsentVault(), restartFirstSetup(), and adoptVault() each recover pending commit.json.
        func seedPendingCommit() throws -> Fixture {
            let f = try Fixture()
            try FileManager.default.createDirectory(at: f.store.appendingPathComponent("commit-staging"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try Data("{\"v\":1}\n".utf8).write(to: f.store.appendingPathComponent("commit-staging/out"))
            try writeJSON([
                "deletes": [String](),
                "moves": [["from": "commit-staging/out", "to": "outbox/20261108-080000_300/obsidian_keep.jsonl", "skipIfExists": true] as [String: Any]] as [[String: Any]],
                "removeEmptyDirs": [String](),
            ], to: f.store.appendingPathComponent("commit.json"))
            return f
        }
        for mode in 0..<3 {
            let f = try seedPendingCommit()
            let e = ObsidianEngine(directory: f.store, timeZone: { denver })
            switch mode {
            case 0: await e.discardUnsentVault()
            case 1: await e.restartFirstSetup()
            default: await e.adoptVault(root: f.root, name: "Notes")
            }
            #expect(!FileManager.default.fileExists(atPath: f.store.appendingPathComponent("commit.json").path))
            #expect(await e.outboxFiles().count == 1)
        }

        // Window with both a corrupt and an unreadable entry keeps both intact; corrupt-only window cleans up and decrements waiting.
        let cFix = try Fixture()
        let corruptURL = cFix.store.appendingPathComponent("pending/20261108-080000_300/00-corrupt.json")
        let lockedURL = cFix.store.appendingPathComponent("pending/20261108-080000_300/01-locked.json")
        try writeFile("not-json", to: corruptURL)
        try writeFile("still-locked", to: lockedURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedURL.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: lockedURL.path) }
        let cEngine = await cFix.makeEngine()
        await cEngine.adoptVault(root: cFix.root, name: "Notes")
        await cEngine.setFirstSendCleared()
        await cEngine.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        #expect(FileManager.default.fileExists(atPath: corruptURL.path))
        #expect(FileManager.default.fileExists(atPath: lockedURL.path))
        #expect(await cEngine.snapshot().waiting == 2)

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: lockedURL.path)
        await cEngine.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        #expect(try cFix.pendingEntryFiles().isEmpty)
        #expect(try pendingDirCount(cFix.store) == 0)
        #expect(await cEngine.snapshot().waiting == 0)
    }

    @Test func legacyCompatibilityAndOverlapReconciliation() async throws {
        // Literal pre-change JSON bytes decode cleanly.
        let legacyRowJSON = Data(#"{"mtimeMs":1000,"size":4,"fileID":7,"contentHash":"abc","lastReportedMs":1000,"tooLarge":false}"#.utf8)
        let decodedRow = try JSONDecoder().decode(ObsidianTableRow.self, from: legacyRowJSON)
        #expect(decodedRow.incarnation == nil)
        #expect(decodedRow.sealedPath == nil)
        #expect(decodedRow.displacedSealedPaths == nil)
        #expect(decodedRow.displacedSealedWindow == nil)
        #expect(decodedRow.pendingKeys == nil)

        let legacyPendingJSON = Data(#"{"vault":"Notes","change":"changed","path":"a.md","changedAt":{"epochSeconds":1000,"offsetSeconds":0},"observedAt":{"epochSeconds":1000,"offsetSeconds":0},"text":"hi","contentHash":"abc","firstSeen":true}"#.utf8)
        let decodedPending = try JSONDecoder().decode(ObsidianPendingEntry.self, from: legacyPendingJSON)
        #expect(decodedPending.incarnation == nil)
        #expect(decodedPending.replacesSealedWindow == nil)
        #expect(decodedPending.initialSync == nil)

        // Legacy never-sealed cross-window drops, legacy tooLarge emits nothing, legacy chain stops at non-nil incarnation, legacy split-rename with W1 sealed fails closed.
        let leg = try Fixture()
        try writeJSON([
            "enabled": true,
            "vaultPath": leg.root.path,
            "vaultName": "Notes",
            "firstSendCleared": true,
            "firstScanDone": true,
            "firstSyncDelivered": 0,
        ], to: leg.store.appendingPathComponent("state.json"))
        try writeJSON([
            "rows": [
                "unsealed-b.md": ["mtimeMs": 1, "size": 2, "fileID": 1, "lastReportedMs": 1000, "heldSinceMs": epoch("2026-11-08T09:20:00-07:00") * 1000, "tooLarge": false] as [String: Any],
                "legacy-big.md": ["mtimeMs": 1, "size": 9999999, "fileID": 2, "heldSinceMs": epoch("2026-11-08T09:20:00-07:00") * 1000, "tooLarge": true] as [String: Any],
                "sealed-b.md": ["mtimeMs": 1, "size": 2, "fileID": 3, "lastReportedMs": 1000, "heldSinceMs": epoch("2026-11-08T09:20:00-07:00") * 1000, "tooLarge": false] as [String: Any],
                "stop.md": ["mtimeMs": 1, "size": 2, "fileID": 4, "lastReportedMs": 1000, "heldSinceMs": epoch("2026-11-08T09:20:00-07:00") * 1000, "tooLarge": false] as [String: Any],
            ] as [String: Any],
        ], to: tableURL(leg.store, vaultRoot: leg.root))
        try writeJSON([
            "vault": "Notes", "change": "changed", "path": "unsealed-a.md",
            "changedAt": ["epochSeconds": epoch("2026-11-08T09:01:00-07:00"), "offsetSeconds": Int64(-25200)] as [String: Int64],
            "observedAt": ["epochSeconds": epoch("2026-11-08T09:01:00-07:00"), "offsetSeconds": Int64(-25200)] as [String: Int64],
            "text": "x", "contentHash": "h", "firstSeen": true,
        ], to: pendingURL(leg.store, window: "20261108-090000_300", vault: "Notes", path: "unsealed-a.md"))
        try writeJSON([
            "vault": "Notes", "change": "renamed", "path": "unsealed-b.md", "previousPath": "unsealed-a.md",
            "changedAt": ["epochSeconds": epoch("2026-11-08T09:06:00-07:00"), "offsetSeconds": Int64(-25200)] as [String: Int64],
            "observedAt": ["epochSeconds": epoch("2026-11-08T09:06:00-07:00"), "offsetSeconds": Int64(-25200)] as [String: Int64],
            "text": "x", "contentHash": "h", "firstSeen": false,
        ], to: pendingURL(leg.store, window: "20261108-090500_300", vault: "Notes", path: "unsealed-b.md"))
        try writeJSON([
            "vault": "Notes", "change": "renamed", "path": "sealed-b.md", "previousPath": "sealed-a.md",
            "changedAt": ["epochSeconds": epoch("2026-11-08T09:06:00-07:00"), "offsetSeconds": Int64(-25200)] as [String: Int64],
            "observedAt": ["epochSeconds": epoch("2026-11-08T09:06:00-07:00"), "offsetSeconds": Int64(-25200)] as [String: Int64],
            "text": "y", "contentHash": "h2", "firstSeen": false,
        ], to: pendingURL(leg.store, window: "20261108-090500_300", vault: "Notes", path: "sealed-b.md"))
        let foreignEntry = pendingURL(leg.store, window: "20261108-090000_300", vault: "Notes", path: "stop.md")
        try writeJSON([
            "vault": "Notes", "change": "changed", "path": "stop.md",
            "changedAt": ["epochSeconds": epoch("2026-11-08T09:01:00-07:00"), "offsetSeconds": Int64(-25200)] as [String: Int64],
            "observedAt": ["epochSeconds": epoch("2026-11-08T09:01:00-07:00"), "offsetSeconds": Int64(-25200)] as [String: Int64],
            "text": "foreign", "contentHash": "hf", "firstSeen": true, "incarnation": "inc-foreign",
        ], to: foreignEntry)

        let legEngine = await leg.makeEngine()
        await legEngine.scan(now: date("2026-11-08T09:21:00-07:00"))
        #expect(FileManager.default.fileExists(atPath: foreignEntry.path))
        await legEngine.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        let legLines = try await leg.outboxLines(legEngine)
        let removedPaths = Set(legLines.filter { ($0["change"] as? String) == "removed" }.compactMap { $0["path"] as? String })
        #expect(removedPaths == ["sealed-a.md", "stop.md"])
        #expect(legLines.contains { ($0["path"] as? String) == "stop.md" && ($0["text"] as? String) == "foreign" })

        // Legacy outbox/aside + pending overlap reconciles on load(), persists across second reload, skips different incarnation.
        let ov = try Fixture()
        let stamp = ObsidianStamp(epochSeconds: epoch("2026-11-08T08:00:05-07:00"), timeZone: denver)
        let legacyLine = ObsidianNoteLine(change: .changed, vault: "Notes", path: "legacy.md", previousPath: nil, changedAt: stamp, observedAt: stamp, text: "old", contentHash: ObsidianWire.sha256Hex(Data("old".utf8)))
        let otherLine = ObsidianNoteLine(change: .changed, vault: "Notes", path: "other.md", previousPath: nil, changedAt: stamp, observedAt: stamp, text: "oth", contentHash: ObsidianWire.sha256Hex(Data("oth".utf8)))
        try writeJSON([
            "enabled": true, "vaultPath": ov.root.path, "vaultName": "Notes",
            "firstSendCleared": true, "firstScanDone": true, "firstSyncDelivered": 0,
        ], to: ov.store.appendingPathComponent("state.json"))
        try writeJSON([
            "rows": [
                "legacy.md": ["mtimeMs": stamp.epochSeconds * 1000, "size": 3, "fileID": 1, "lastReportedMs": stamp.epochSeconds * 1000, "tooLarge": false] as [String: Any],
                "other.md": ["mtimeMs": stamp.epochSeconds * 1000, "size": 3, "fileID": 2, "lastReportedMs": stamp.epochSeconds * 1000, "tooLarge": false, "incarnation": "inc-new"] as [String: Any],
            ] as [String: Any],
        ], to: tableURL(ov.store, vaultRoot: ov.root))
        try writeFile(String(decoding: legacyLine.encoded(), as: UTF8.self) + "\n", to: ov.store.appendingPathComponent("outbox/20261108-080000_300/obsidian_leg.jsonl"))
        try writeFile(String(decoding: otherLine.encoded(), as: UTF8.self) + "\n", to: ov.store.appendingPathComponent("aside/20261108-080000_300/obsidian_oth.jsonl"))
        let lockedOutbox = ov.store.appendingPathComponent("outbox/20261108-080000_300/obsidian_locked.jsonl")
        try writeFile("ignored\n", to: lockedOutbox)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedOutbox.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: lockedOutbox.path) }

        let legPending = pendingURL(ov.store, window: "20261108-080000_300", vault: "Notes", path: "legacy.md")
        let othPending = pendingURL(ov.store, window: "20261108-080000_300", vault: "Notes", path: "other.md")
        let keepPending = pendingURL(ov.store, window: "20261108-080000_300", vault: "Notes", path: "keep.md")
        try FileManager.default.createDirectory(at: legPending.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(ObsidianPendingEntry(vault: "Notes", change: .changed, path: "legacy.md", previousPath: nil, changedAt: stamp, observedAt: stamp, text: "old", contentHash: legacyLine.contentHash, firstSeen: true))
            .write(to: legPending)
        try JSONEncoder().encode(ObsidianPendingEntry(vault: "Notes", change: .changed, path: "other.md", previousPath: nil, changedAt: stamp, observedAt: stamp, text: "oth", contentHash: otherLine.contentHash, firstSeen: true))
            .write(to: othPending)
        try JSONEncoder().encode(ObsidianPendingEntry(vault: "Notes", change: .changed, path: "keep.md", previousPath: nil, changedAt: stamp, observedAt: stamp, text: "unmatched", contentHash: "hx", firstSeen: true))
            .write(to: keepPending)

        _ = await ov.makeEngine()
        #expect(!FileManager.default.fileExists(atPath: legPending.path))
        #expect(!FileManager.default.fileExists(atPath: othPending.path))
        #expect(FileManager.default.fileExists(atPath: keepPending.path))
        let rows1 = try readTableRows(ov.store, vaultRoot: ov.root)
        #expect(rows1["legacy.md"]?["sentWindow"] as? String == "20261108-080000_300")
        #expect(rows1["legacy.md"]?["sealedPath"] as? String == "legacy.md")
        #expect(rows1["other.md"]?["sentWindow"] == nil)

        // Persists across a second reload.
        let ov2 = await ov.makeEngine()
        #expect(try readTableRows(ov.store, vaultRoot: ov.root)["legacy.md"]?["sealedPath"] as? String == "legacy.md")
        _ = await ov2.snapshot()
    }

    @Test func legacySealedOccupantWithNilSealedPathPreservesOriginAndWindow() async throws {
        let wOld = "20261108-070000_300"
        let w0 = "20261108-080000_300"
        let w2 = "20261108-091000_300"

        func setupOccupant(clearIncarnation: Bool) async throws -> (Fixture, ObsidianEngine) {
            let fixture = try Fixture()
            let initial = try await delivered(fixture, [("a.md", "note-a"), ("c.md", "note-c")])
            _ = await initial.snapshot()
            var stored = try readDecodedTable(fixture.store, vaultRoot: fixture.root)
            var cRow = try #require(stored.rows["c.md"])
            cRow.sealedPath = nil
            cRow.sentWindow = wOld
            if clearIncarnation {
                cRow.incarnation = nil
            }
            stored.rows["c.md"] = cRow
            try writeDecodedTable(stored, to: fixture.store, vaultRoot: fixture.root)

            let engine = await fixture.makeEngine()
            try fixture.rename("a.md", to: "b.md")
            await engine.scan(now: date("2026-11-08T09:10:00-07:00"))
            try fixture.rename("c.md", to: "a.md")
            await engine.scan(now: date("2026-11-08T09:10:10-07:00"))
            try fixture.delete("b.md")
            await engine.scan(now: date("2026-11-08T09:10:20-07:00"))
            await engine.scan(now: date("2026-11-08T09:10:30-07:00"))

            let adopted = try #require(try readDecodedTable(fixture.store, vaultRoot: fixture.root).rows["a.md"])
            #expect(adopted.sealedPath == nil)
            #expect(adopted.sentWindow == w0)
            #expect(adopted.displacedSealedPaths == ["a.md"])
            #expect(adopted.displacedSealedWindow == nil)
            return (fixture, engine)
        }

        for clearIncarnation in [true, false] {
            // (a) Deleting a.md before W2 closes emits both removed c.md and removed a.md with W0 floor.
            let (fa, ea) = try await setupOccupant(clearIncarnation: clearIncarnation)
            try fa.delete("a.md")
            await ea.scan(now: date("2026-11-08T09:10:40-07:00"))
            await ea.scan(now: date("2026-11-08T09:10:50-07:00"))
            for removedPath in ["a.md", "c.md"] {
                let entry = try JSONDecoder().decode(
                    ObsidianPendingEntry.self,
                    from: Data(contentsOf: pendingURL(fa.store, window: w2, vault: "Notes", path: removedPath))
                )
                #expect(entry.change == .removed)
                #expect(entry.replacesSealedWindow == w0)
            }
            await ea.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
            let linesA = try await fa.outboxLines(ea)
            #expect(linesA.count == 2)
            #expect(linesA.allSatisfy { ($0["change"] as? String) == "removed" })
            #expect(Set(linesA.compactMap { $0["path"] as? String }) == ["a.md", "c.md"])
            #expect(try pendingDirCount(fa.store) == 0)

            // (b) Same-window a.md -> e.md emits removed a.md; deleting e.md before W2 closes emits removed c.md.
            let (fb, eb) = try await setupOccupant(clearIncarnation: clearIncarnation)
            try fb.rename("a.md", to: "e.md")
            await eb.scan(now: date("2026-11-08T09:10:40-07:00"))
            let removedA = try JSONDecoder().decode(
                ObsidianPendingEntry.self,
                from: Data(contentsOf: pendingURL(fb.store, window: w2, vault: "Notes", path: "a.md"))
            )
            #expect(removedA.change == .removed)
            #expect(removedA.replacesSealedWindow == w0)
            let movedE = try JSONDecoder().decode(
                ObsidianPendingEntry.self,
                from: Data(contentsOf: pendingURL(fb.store, window: w2, vault: "Notes", path: "e.md"))
            )
            #expect(movedE.change == .renamed)
            #expect(movedE.previousPath == "c.md")

            try fb.delete("e.md")
            await eb.scan(now: date("2026-11-08T09:10:50-07:00"))
            await eb.scan(now: date("2026-11-08T09:11:00-07:00"))
            await eb.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
            let linesB = try await fb.outboxLines(eb)
            #expect(linesB.count == 2)
            #expect(linesB.allSatisfy { ($0["change"] as? String) == "removed" })
            #expect(Set(linesB.compactMap { $0["path"] as? String }) == ["a.md", "c.md"])
            #expect(try pendingDirCount(fb.store) == 0)
        }
    }

    @Test func displacedSealedWindowSurvivesTransferRestampsDefersRollbackAndClears() async throws {
        let w0 = "20261108-080000_300"
        let w2 = "20261108-091000_300"
        let w3 = "20261108-091500_300"

        func setupDisplacedUnsealed() async throws -> (Fixture, ObsidianEngine) {
            let fixture = try Fixture()
            let engine = try await delivered(fixture, [("a.md", "note-a")])
            try fixture.write("c.md", "note-c", at: date("2026-11-08T09:06:00-07:00"))
            await engine.scan(now: date("2026-11-08T09:06:30-07:00"))
            try fixture.rename("a.md", to: "b.md")
            await engine.scan(now: date("2026-11-08T09:10:00-07:00"))
            try fixture.rename("c.md", to: "a.md")
            await engine.scan(now: date("2026-11-08T09:10:10-07:00"))
            try fixture.delete("b.md")
            await engine.scan(now: date("2026-11-08T09:10:20-07:00"))
            await engine.scan(now: date("2026-11-08T09:10:30-07:00"))

            let row = try #require(try readDecodedTable(fixture.store, vaultRoot: fixture.root).rows["a.md"])
            #expect(row.sentWindow == nil)
            #expect(row.sealedPath == nil)
            #expect(row.displacedSealedPaths == ["a.md"])
            #expect(row.displacedSealedWindow == w0)
            return (fixture, engine)
        }

        // 3-hop chain: C moves A -> E in W3, backdated A2 lands in W0, E deleted in W3 -> A2 restamped into W3.
        let (f1, e1) = try await setupDisplacedUnsealed()
        try f1.rename("a.md", to: "e.md")
        await e1.scan(now: date("2026-11-08T09:15:10-07:00"))
        try f1.write("a.md", "backdated-a2", at: date("2026-11-08T08:01:00-07:00"))
        await e1.scan(now: date("2026-11-08T09:15:20-07:00"))
        let a2InW0 = pendingURL(f1.store, window: w0, vault: "Notes", path: "a.md")
        let a2InW3 = pendingURL(f1.store, window: w3, vault: "Notes", path: "a.md")
        #expect(FileManager.default.fileExists(atPath: a2InW0.path))

        try f1.delete("e.md")
        await e1.scan(now: date("2026-11-08T09:15:30-07:00"))
        await e1.scan(now: date("2026-11-08T09:15:40-07:00"))
        #expect(!FileManager.default.fileExists(atPath: a2InW0.path))
        #expect(FileManager.default.fileExists(atPath: a2InW3.path))
        let a2Row = try #require(try readDecodedTable(f1.store, vaultRoot: f1.root).rows["a.md"])
        #expect(a2Row.sentWindow == w0)
        #expect(a2Row.sealedPath == "a.md")
        #expect(a2Row.displacedSealedPaths == nil)
        #expect(a2Row.displacedSealedWindow == nil)
        await e1.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        let lines1 = try await f1.outboxLines(e1)
        #expect(lines1.count == 1)
        #expect(lines1[0]["change"] as? String == "changed")
        #expect(lines1[0]["path"] as? String == "a.md")
        #expect(lines1[0]["text"] as? String == "backdated-a2")
        #expect(lines1[0]["changed_at"] as? String == "2026-11-08T09:15:40-07:00")

        // Clock rollback into W0 defers removed a.md until the clock leaves W0.
        let (f2, e2) = try await setupDisplacedUnsealed()
        try f2.delete("a.md")
        await e2.scan(now: date("2026-11-08T08:02:00-07:00"))
        await e2.scan(now: date("2026-11-08T08:03:00-07:00"))
        #expect(!FileManager.default.fileExists(atPath: pendingURL(f2.store, window: w0, vault: "Notes", path: "a.md").path))
        #expect(try readDecodedTable(f2.store, vaultRoot: f2.root).rows["a.md"] != nil)

        await e2.scan(now: date("2026-11-08T09:12:00-07:00"))
        #expect(try readDecodedTable(f2.store, vaultRoot: f2.root).rows["a.md"] == nil)
        let deferredRemoved = try JSONDecoder().decode(
            ObsidianPendingEntry.self,
            from: Data(contentsOf: pendingURL(f2.store, window: w2, vault: "Notes", path: "a.md"))
        )
        #expect(deferredRemoved.change == .removed)
        #expect(deferredRemoved.replacesSealedWindow == w0)

        // Same-window rename A -> E carries replacesSealedWindow and clears displacedSealedWindow when displacedSealedPaths empties.
        let (f3, e3) = try await setupDisplacedUnsealed()
        try f3.rename("a.md", to: "e.md")
        await e3.scan(now: date("2026-11-08T09:10:40-07:00"))
        let removedPending = try JSONDecoder().decode(
            ObsidianPendingEntry.self,
            from: Data(contentsOf: pendingURL(f3.store, window: w2, vault: "Notes", path: "a.md"))
        )
        #expect(removedPending.change == .removed)
        #expect(removedPending.replacesSealedWindow == w0)
        let eRow = try #require(try readDecodedTable(f3.store, vaultRoot: f3.root).rows["e.md"])
        #expect(eRow.displacedSealedPaths == nil)
        #expect(eRow.displacedSealedWindow == nil)
    }

    @Test func slotTransferMarksRereportWhenUnsealedOccupantLacksPendingEntry() async throws {
        let fixture = try Fixture()
        let engine = try await delivered(fixture, [("a.md", "orig")])
        try fixture.rename("a.md", to: "b.md")
        await engine.scan(now: date("2026-11-08T09:10:00-07:00"))
        try fixture.write("a.md", "replacement", at: date("2026-11-08T09:10:10-07:00"))
        await engine.scan(now: date("2026-11-08T09:10:20-07:00"))

        let aPending = pendingURL(fixture.store, window: "20261108-091000_300", vault: "Notes", path: "a.md")
        #expect(FileManager.default.fileExists(atPath: aPending.path))
        try FileManager.default.removeItem(at: aPending)
        let beforeRow = try #require(try readDecodedTable(fixture.store, vaultRoot: fixture.root).rows["a.md"])
        #expect(beforeRow.sentWindow == nil)
        #expect(beforeRow.lastReportedMs != nil)

        try fixture.delete("b.md")
        await engine.scan(now: date("2026-11-08T09:10:30-07:00"))
        await engine.scan(now: date("2026-11-08T09:10:40-07:00"))
        let markedRow = try #require(try readDecodedTable(fixture.store, vaultRoot: fixture.root).rows["a.md"])
        #expect(markedRow.mtimeMs == Int64.min)
        #expect(markedRow.contentHash == nil)
        #expect(markedRow.sentWindow == "20261108-080000_300")
        #expect(markedRow.sealedPath == "a.md")
        #expect(!FileManager.default.fileExists(atPath: aPending.path))

        // Next scan re-reports a.md without modifying the file on disk.
        await engine.scan(now: date("2026-11-08T09:10:50-07:00"))
        #expect(FileManager.default.fileExists(atPath: aPending.path))
        await engine.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        let lines = try await fixture.outboxLines(engine)
        #expect(lines.count == 1)
        #expect(lines[0]["change"] as? String == "changed")
        #expect(lines[0]["path"] as? String == "a.md")
        #expect(lines[0]["text"] as? String == "replacement")
    }

    @Test func applyClosedItemBranchesAndChronologicalOverlapReconciliation() async throws {
        let w1 = "20261108-080000_300"
        let w2 = "20261108-081000_300"
        let s1 = ObsidianStamp(epochSeconds: epoch("2026-11-08T08:00:05-07:00"), timeZone: denver)
        let s2 = ObsidianStamp(epochSeconds: epoch("2026-11-08T08:10:05-07:00"), timeZone: denver)

        let fixture = try Fixture()
        try writeJSON([
            "enabled": true,
            "vaultPath": fixture.root.path,
            "vaultName": "Notes",
            "firstSendCleared": true,
            "firstScanDone": true,
            "firstSyncDelivered": 0,
        ], to: fixture.store.appendingPathComponent("state.json"))
        try writeDecodedTable(StoredTableFile(rows: [
            "r1.md": ObsidianTableRow(
                mtimeMs: s2.epochSeconds * 1000, size: 2, fileID: 1, contentHash: "h1",
                lastReportedMs: s2.epochSeconds * 1000, sentWindow: w2, heldSinceMs: nil,
                incarnation: "inc-1", sealedPath: "r1-old.md",
                pendingKeys: [ObsidianPendingKey(windowKey: w1, path: "r1.md")]
            ),
            "r2.md": ObsidianTableRow(
                mtimeMs: s2.epochSeconds * 1000, size: 2, fileID: 2, contentHash: "h2",
                lastReportedMs: s2.epochSeconds * 1000, sentWindow: w2, heldSinceMs: nil,
                incarnation: "inc-2", sealedPath: "r2.md",
                pendingKeys: [ObsidianPendingKey(windowKey: w1, path: "r2-other.md")]
            ),
            "r3.md": ObsidianTableRow(
                mtimeMs: s2.epochSeconds * 1000, size: 2, fileID: 3, contentHash: "h3",
                lastReportedMs: s2.epochSeconds * 1000, sentWindow: w1, heldSinceMs: nil,
                incarnation: "inc-3", sealedPath: "r3-prior.md",
                pendingKeys: [ObsidianPendingKey(windowKey: w2, path: "r3.md")]
            ),
        ]), to: fixture.store, vaultRoot: fixture.root)

        let pendingEntries: [(String, ObsidianPendingEntry)] = [
            // item.windowKey < sentWindow with sealedPath == previousPath.
            (w1, ObsidianPendingEntry(
                vault: "Notes", change: .renamed, path: "r1.md", previousPath: "r1-old.md",
                changedAt: s1, observedAt: s1, text: "t1", contentHash: "h1", firstSeen: false,
                incarnation: "inc-1"
            )),
            // item.windowKey < sentWindow with sealedPath != item.path.
            (w1, ObsidianPendingEntry(
                vault: "Notes", change: .changed, path: "r2-other.md", previousPath: nil,
                changedAt: s1, observedAt: s1, text: "t2", contentHash: "h2", firstSeen: true,
                incarnation: "inc-2"
            )),
            // item.windowKey >= sentWindow with oldSealed != item.path && oldSealed != previousPath.
            (w2, ObsidianPendingEntry(
                vault: "Notes", change: .changed, path: "r3.md", previousPath: nil,
                changedAt: s2, observedAt: s2, text: "t3", contentHash: "h3", firstSeen: false,
                incarnation: "inc-3"
            )),
        ]
        for (window, entry) in pendingEntries {
            let url = pendingURL(fixture.store, window: window, vault: "Notes", path: entry.path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(entry).write(to: url)
        }

        let engine = await fixture.makeEngine()
        await engine.closeDueWindows(now: date("2026-11-08T10:00:00-07:00"))
        let rows = try readDecodedTable(fixture.store, vaultRoot: fixture.root).rows

        let r1 = try #require(rows["r1.md"])
        #expect(r1.sentWindow == w2)
        #expect(r1.sealedPath == "r1.md")
        #expect(r1.displacedSealedPaths == nil)
        #expect(r1.displacedSealedWindow == nil)
        #expect(r1.pendingKeys == nil)

        let r2 = try #require(rows["r2.md"])
        #expect(r2.sentWindow == w2)
        #expect(r2.sealedPath == "r2.md")
        #expect(r2.displacedSealedPaths == ["r2-other.md"])
        #expect(r2.displacedSealedWindow == w1)
        #expect(r2.pendingKeys == nil)

        let r3 = try #require(rows["r3.md"])
        #expect(r3.sentWindow == w2)
        #expect(r3.sealedPath == "r3.md")
        #expect(r3.displacedSealedPaths == ["r3-prior.md"])
        #expect(r3.displacedSealedWindow == w1)
        #expect(r3.pendingKeys == nil)

        // Overlap reconciliation across outbox (W1) and aside (W2) applies in chronological window order.
        let ov = try Fixture()
        try writeJSON([
            "enabled": true,
            "vaultPath": ov.root.path,
            "vaultName": "Notes",
            "firstSendCleared": true,
            "firstScanDone": true,
            "firstSyncDelivered": 0,
        ], to: ov.store.appendingPathComponent("state.json"))
        try writeDecodedTable(StoredTableFile(rows: [
            "r4.md": ObsidianTableRow(
                mtimeMs: s2.epochSeconds * 1000, size: 2, fileID: 4, contentHash: "h4",
                lastReportedMs: s2.epochSeconds * 1000, sentWindow: nil, heldSinceMs: nil,
                incarnation: "inc-4",
                pendingKeys: [
                    ObsidianPendingKey(windowKey: w1, path: "r4-old.md"),
                    ObsidianPendingKey(windowKey: w2, path: "r4.md"),
                ]
            ),
        ]), to: ov.store, vaultRoot: ov.root)

        let e1 = ObsidianPendingEntry(
            vault: "Notes", change: .changed, path: "r4-old.md", previousPath: nil,
            changedAt: s1, observedAt: s1, text: "t4", contentHash: "h4", firstSeen: true,
            incarnation: "inc-4"
        )
        let e2 = ObsidianPendingEntry(
            vault: "Notes", change: .renamed, path: "r4.md", previousPath: "r4-old.md",
            changedAt: s2, observedAt: s2, text: "t4", contentHash: "h4", firstSeen: false,
            incarnation: "inc-4"
        )
        try writeFile(String(decoding: e1.line.encoded(), as: UTF8.self) + "\n", to: ov.store.appendingPathComponent("outbox/\(w1)/obsidian_w1.jsonl"))
        try writeFile(String(decoding: e2.line.encoded(), as: UTF8.self) + "\n", to: ov.store.appendingPathComponent("aside/\(w2)/obsidian_w2.jsonl"))
        let p1 = pendingURL(ov.store, window: w1, vault: "Notes", path: "r4-old.md")
        let p2 = pendingURL(ov.store, window: w2, vault: "Notes", path: "r4.md")
        try FileManager.default.createDirectory(at: p1.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: p2.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(e1).write(to: p1)
        try JSONEncoder().encode(e2).write(to: p2)

        _ = await ov.makeEngine()
        #expect(!FileManager.default.fileExists(atPath: p1.path))
        #expect(!FileManager.default.fileExists(atPath: p2.path))
        let r4 = try #require(try readDecodedTable(ov.store, vaultRoot: ov.root).rows["r4.md"])
        #expect(r4.sentWindow == w2)
        #expect(r4.sealedPath == "r4.md")
        #expect(r4.displacedSealedPaths == nil)
        #expect(r4.displacedSealedWindow == nil)
        #expect(r4.pendingKeys == nil)
    }

    @MainActor
    @Test func tickScansBeforeClosingOnResumeNudgeAndSkipsCloseWhenVaultUnreadable() async throws {
        // Resume true -> false + nudge() while now < nextScanAt scans before closeDueWindows.
        let f1 = try Fixture()
        try f1.write("a.md", "drop me", at: date("2026-11-08T09:40:05-07:00"))
        let walks1 = Locked(0)
        f1.walkHook.value = { _ in walks1.mutate { $0 += 1 } }
        let e1 = await f1.makeEngine()
        let j1 = FakeJournal()
        j1.capabilitiesAnswer.value = ["obsidian_notes"]
        let clock1 = Locked(date("2026-11-08T09:41:00-07:00"))
        let held1 = Locked(false)
        let s1 = ObsidianVaultSource(
            engine: e1, transport: j1,
            resolver: HomeBaseURLResolver { .url("http://127.0.0.1:9999/test") },
            isHeld: { held1.value }, clock: { clock1.value },
            configURL: f1.base.appendingPathComponent("no-config.json"), runsLoop: false
        )
        await s1.turnOn(f1.root)
        await s1.tick()
        #expect(walks1.value == 1)
        #expect(j1.sent.value.isEmpty)

        held1.value = true
        try f1.delete("a.md")
        clock1.value = date("2026-11-08T09:46:10-07:00")
        await s1.tick()
        // nextScanAt is now 09:47:10; advance to 09:46:40 (< nextScanAt, >= window close 09:46:30).
        clock1.value = date("2026-11-08T09:46:40-07:00")
        held1.value = false
        s1.nudge()
        await s1.tick()
        #expect(j1.sent.value.isEmpty)
        #expect(await e1.outboxFiles().isEmpty)
        #expect(try f1.pendingEntryFiles().isEmpty)

        // continueAfterAlreadySynced() while now < nextScanAt also scans before closeDueWindows.
        let f2 = try Fixture()
        try f2.write("a.md", "drop before continue", at: date("2026-11-08T09:40:05-07:00"))
        let walks2 = Locked(0)
        f2.walkHook.value = { _ in walks2.mutate { $0 += 1 } }
        let e2 = await f2.makeEngine()
        let j2 = FakeJournal()
        j2.capabilitiesAnswer.value = ["obsidian_notes"]
        j2.vaultsAnswer.value = [ObsidianJournalVault(vault: "Notes", device: "studio", lastSyncedAt: nil)]
        let clock2 = Locked(date("2026-11-08T09:41:00-07:00"))
        let s2 = ObsidianVaultSource(
            engine: e2, transport: j2,
            resolver: HomeBaseURLResolver { .url("http://127.0.0.1:9999/test") },
            isHeld: { false }, clock: { clock2.value },
            configURL: f2.base.appendingPathComponent("no-config.json"), runsLoop: false
        )
        await s2.turnOn(f2.root)
        await s2.tick()
        #expect(s2.alreadySynced != nil)
        try f2.delete("a.md")
        clock2.value = date("2026-11-08T09:46:10-07:00")
        await s2.tick()
        clock2.value = date("2026-11-08T09:46:40-07:00")
        #expect(walks2.value == 0)
        await s2.continueAfterAlreadySynced()
        await s2.tick()
        #expect(walks2.value == 1)
        #expect(j2.sent.value.isEmpty)
        #expect(await e2.outboxFiles().isEmpty)

        // vaultUnreadable == true skips closeDueWindows while still sending already-packed outbox files.
        let f3 = try Fixture()
        try f3.write("a.md", "packed", at: date("2026-11-08T09:40:05-07:00"))
        try f3.write("b.md", "pending", at: date("2026-11-08T09:50:05-07:00"))
        let e3 = await f3.makeEngine()
        let j3 = FakeJournal()
        j3.capabilitiesAnswer.value = ["obsidian_notes"]
        j3.outcomes.value = [.retry]
        let clock3 = Locked(date("2026-11-08T09:51:00-07:00"))
        let s3 = ObsidianVaultSource(
            engine: e3, transport: j3,
            resolver: HomeBaseURLResolver { .url("http://127.0.0.1:9999/test") },
            isHeld: { false }, clock: { clock3.value },
            configURL: f3.base.appendingPathComponent("no-config.json"), runsLoop: false
        )
        await s3.turnOn(f3.root)
        await s3.tick()
        #expect(await e3.outboxFiles().count == 1)
        #expect(try f3.pendingEntryFiles().count == 1)

        let asideVault = f3.base.appendingPathComponent("moved-vault")
        try FileManager.default.moveItem(at: f3.root, to: asideVault)
        defer { try? FileManager.default.moveItem(at: asideVault, to: f3.root) }
        clock3.value = date("2026-11-08T10:00:00-07:00")
        await s3.tick()
        #expect(s3.snapshot.vaultUnreadable)
        #expect(j3.sent.value.count == 2)
        #expect(await e3.outboxFiles().isEmpty)
        #expect(try f3.pendingEntryFiles().count == 1)

        // A vault isn't read until its first send is cleared; clearing it scans before closeDueWindows.
        let f4 = try Fixture()
        try f4.write("a.md", "drop before auto clear", at: date("2026-11-08T09:40:05-07:00"))
        let walks4 = Locked(0)
        f4.walkHook.value = { _ in walks4.mutate { $0 += 1 } }
        let e4 = await f4.makeEngine()
        let j4 = FakeJournal()
        j4.capabilitiesAnswer.value = ["obsidian_notes"]
        j4.capabilityFails.value = true
        let clock4 = Locked(date("2026-11-08T09:41:00-07:00"))
        let s4 = ObsidianVaultSource(
            engine: e4, transport: j4,
            resolver: HomeBaseURLResolver { .url("http://127.0.0.1:9999/test") },
            isHeld: { false }, clock: { clock4.value },
            configURL: f4.base.appendingPathComponent("no-config.json"), runsLoop: false
        )
        await s4.turnOn(f4.root)
        await s4.tick()
        #expect(await e4.currentState().firstSendCleared == false)
        try f4.delete("a.md")
        clock4.value = date("2026-11-08T09:46:10-07:00")
        await s4.tick()
        #expect(walks4.value == 0)
        j4.capabilityFails.value = false
        clock4.value = date("2026-11-08T09:46:40-07:00")
        await s4.tick()
        #expect(await e4.currentState().firstSendCleared)
        #expect(walks4.value == 1)
        #expect(j4.sent.value.isEmpty)
        #expect(await e4.outboxFiles().isEmpty)
        #expect(try f4.pendingEntryFiles().isEmpty)
    }
}

@Suite("Obsidian vault at scale", .serialized)
struct ObsidianVaultScaleTests {
    private func footprintBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }

    private func peakRSSBytes() -> UInt64 {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return UInt64(usage.ru_maxrss)
    }

    /// Run with SOLSTONE_OBSIDIAN_MEASURE=1 and a filter for this test; prints the numbers.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SOLSTONE_OBSIDIAN_MEASURE"] == "1"))
    func measureTwentyFiveThousandNotes() async throws {
        let fixture = try Fixture()
        let body = String(repeating: "A line of note text with #tags and [[links]] in it.\n", count: 80) // about 4 KB
        let spread = 400 * 24 * 3600
        let base = Int(date("2025-10-01T00:00:00-07:00").timeIntervalSince1970)
        for index in 0..<25_000 {
            let path = "folder\(index % 100)/note \(index).md"
            let mtime = Date(timeIntervalSince1970: TimeInterval(base + index * spread / 25_000))
            try fixture.write(path, body + "\(index)\n", at: mtime)
        }

        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Scale")
        await engine.setFirstSendCleared()
        let beginFootprint = footprintBytes()
        func report(_ label: String, _ started: ContinuousClock.Instant) {
            let elapsed = ContinuousClock.now - started
            let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            print("OBSIDIAN_MEASURE \(label): \(String(format: "%.3f", seconds))s footprint=\(footprintBytes() / 1_048_576)MB peakRSS=\(peakRSSBytes() / 1_048_576)MB")
        }

        var started = ContinuousClock.now
        var snapshot = await engine.scan(now: date("2026-11-08T10:00:00-07:00"))
        report("first scan (25k new, read+hash+write pending)", started)
        #expect(snapshot.waiting == 25_000)

        started = ContinuousClock.now
        await engine.closeDueWindows(now: date("2026-11-09T10:00:00-07:00"))
        report("close windows into outbox", started)
        snapshot = await engine.snapshot()
        #expect(snapshot.waiting == 25_000)

        started = ContinuousClock.now
        snapshot = await engine.scan(now: date("2026-11-10T10:00:00-07:00"))
        report("second scan, nothing changed (metadata only)", started)
        #expect(snapshot.waiting == 25_000)

        started = ContinuousClock.now
        try fixture.write("folder1/note 1.md", body + "edited\n", at: date("2026-11-10T09:59:00-07:00"))
        snapshot = await engine.scan(now: date("2026-11-11T10:00:00-07:00"))
        report("scan with one edit", started)
        let pendingEntries = (try? FileManager.default.contentsOfDirectory(atPath: fixture.store.appendingPathComponent("pending").path))?.count ?? 0
        let outboxBytes = (await engine.outboxFiles()).reduce(0) { $0 + (((try? FileManager.default.attributesOfItem(atPath: $1.url.path)[.size]) as? NSNumber)?.intValue ?? 0) }
        let tables = fixture.store.appendingPathComponent("tables", isDirectory: true)
        let tableName = (try? FileManager.default.contentsOfDirectory(atPath: tables.path).first) ?? "none"
        let tableBytes = ((try? FileManager.default.attributesOfItem(atPath: tables.appendingPathComponent(tableName).path)[.size]) as? NSNumber)?.intValue ?? 0
        print("OBSIDIAN_MEASURE store: outbox=\(outboxBytes / 1_048_576)MB table.json=\(tableBytes / 1024)KB pendingDirs=\(pendingEntries) footprintBegin=\(beginFootprint / 1_048_576)MB")
    }

    @Test @MainActor func noopTickBeforeNextScanEmitsZeroSnapshotOrPhaseInvalidations() async throws {
        let fixture = try Fixture()
        try fixture.write("hello.md", "# Hello\n")
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()

        let journal = FakeJournal()
        journal.capabilitiesAnswer.value = ["obsidian"]
        let nowBox = Locked(date("2026-11-08T10:00:00-07:00"))
        let resolver = HomeBaseURLResolver(resolve: { .url("http://127.0.0.1:5015") })
        let source = ObsidianVaultSource(
            engine: engine,
            transport: journal,
            resolver: resolver,
            isHeld: { true },
            clock: { nowBox.value },
            runsLoop: false
        )
        await source.start()
        await source.tick()

        // Advance only 5 seconds (< scanInterval): tick does not scan, snapshot and phase are unchanged.
        nowBox.value = date("2026-11-08T10:00:05-07:00")
        let invalidations = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking {
            _ = source.snapshot
            _ = source.phase
        } onChange: {
            invalidations.withLock { $0 += 1 }
        }
        await source.tick()
        #expect(invalidations.withLock { $0 } == 0)
    }

    @Test @MainActor func idleScansCheckpointLastScanEvery300sFlushOnShutdownAndPreserveUnsavedState() async throws {
        let fixture = try Fixture()
        try fixture.write("note.md", "# Hello\n", at: date("2026-11-08T09:00:00-07:00"))
        let engine = await fixture.makeEngine()
        await engine.adoptVault(root: fixture.root, name: "Notes")
        await engine.setFirstSendCleared()

        func inode(_ url: URL) throws -> Int {
            try #require(FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int)
        }

        let stateURL = fixture.store.appendingPathComponent("state.json")
        let t0 = date("2026-11-08T10:00:00-07:00")
        let firstSnap = await engine.scan(now: t0)
        #expect(firstSnap.state.lastScanMs == Int64(t0.timeIntervalSince1970 * 1000))
        let inoAfterFirst = try inode(stateURL)

        // Idle scan 60s later (< 300s): state.json inode MUST stay unchanged, in-memory lastScanMs advances, isRetryOwed == false.
        let t1 = t0.addingTimeInterval(60)
        let idleSnap1 = await engine.scan(now: t1)
        #expect(try inode(stateURL) == inoAfterFirst)
        #expect(idleSnap1.state.lastScanMs == Int64(t1.timeIntervalSince1970 * 1000))
        #expect(await engine.isRetryOwed == false)

        // Negative twin: a real note edit < 300s writes state.json immediately (inode changes).
        try fixture.write("note.md", "# Hello edited\n", at: t1.addingTimeInterval(10))
        let tEdit = t0.addingTimeInterval(120)
        _ = await engine.scan(now: tEdit)
        let inoAfterEdit = try inode(stateURL)
        #expect(inoAfterEdit != inoAfterFirst)

        // Another idle scan 60s later leaves inode unchanged, then >= 300s checkpoints to disk!
        let tIdleAfterEdit = tEdit.addingTimeInterval(60)
        _ = await engine.scan(now: tIdleAfterEdit)
        #expect(try inode(stateURL) == inoAfterEdit)

        let tCheckpoint = tEdit.addingTimeInterval(300)
        _ = await engine.scan(now: tCheckpoint)
        let inoAfterCheckpoint = try inode(stateURL)
        #expect(inoAfterCheckpoint != inoAfterEdit)

        // Shutdown flushes an in-memory-only lastScanMs advance to state.json.
        let journal = FakeJournal()
        journal.capabilitiesAnswer.value = ["obsidian_notes"]
        let nowBox = Locked(tCheckpoint.addingTimeInterval(60))
        let source = ObsidianVaultSource(
            engine: engine,
            transport: journal,
            resolver: HomeBaseURLResolver(resolve: { .url("http://127.0.0.1:5015") }),
            isHeld: { false },
            clock: { nowBox.value },
            runsLoop: false
        )
        await source.start()
        _ = await engine.scan(now: nowBox.value)
        #expect(try inode(stateURL) == inoAfterCheckpoint)
        await source.shutdown()
        let inoAfterShutdown = try inode(stateURL)
        #expect(inoAfterShutdown != inoAfterCheckpoint)

        // Unsaved-state preservation: run a writable scan FIRST so table is populated, firstScanDone == true,
        // and savedState.lastScanMs == t0 (subsequent < 300s scans are genuinely idle: dirty == false,
        // hasPendingChanges == false, lastScanCheckpointDue == false).
        let fixture2 = try Fixture()
        try fixture2.write("a.md", "body\n", at: date("2026-11-08T09:00:00-07:00"))
        let engine2 = await fixture2.makeEngine()
        await engine2.adoptVault(root: fixture2.root, name: "Notes2")
        _ = await engine2.scan(now: t0)
        let stateURL2 = fixture2.store.appendingPathComponent("state.json")
        let ino2Baseline = try inode(stateURL2)
        // Confirm < 300s idle scan skips write.
        _ = await engine2.scan(now: t0.addingTimeInterval(15))
        #expect(try inode(stateURL2) == ino2Baseline)

        let storePath2 = fixture2.store.path
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: storePath2) }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: storePath2)
        await engine2.setFirstSendCleared(byOwner: true)
        #expect(await engine2.isRetryOwed == true)
        // Genuinely idle < 300s scan while unwritable MUST NOT clear unsavedChoice/isRetryOwed.
        _ = await engine2.scan(now: t0.addingTimeInterval(30))
        #expect(await engine2.isRetryOwed == true)
        // Once writable again, a genuinely idle < 300s scan persists immediately and clears isRetryOwed.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: storePath2)
        _ = await engine2.scan(now: t0.addingTimeInterval(45))
        #expect(await engine2.isRetryOwed == false)
        #expect(try inode(stateURL2) != ino2Baseline)

        // Clearing baselinePendingDirs inside applySourceTotalsBaseline on an otherwise-idle (< 300s) scan
        // persists immediately so baselinePendingDirs is cleared on disk.
        let fixture3 = try Fixture()
        try fixture3.write("b.md", "hello\n", at: date("2026-11-08T09:00:00-07:00"))
        let lockedDir = fixture3.root.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: lockedDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedDir.path) }
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedDir.path)
        let totals3 = SourceTotals(directory: fixture3.base, clock: .init(now: t0, timeZone: denver))
        let engine3 = ObsidianEngine(directory: fixture3.store, timeZone: { denver }, sourceTotals: totals3)
        await engine3.load()
        await engine3.adoptVault(root: fixture3.root, name: "Notes3")
        _ = await engine3.scan(now: t0)
        let stateURL3 = fixture3.store.appendingPathComponent("state.json")
        let decoded3Before = try JSONDecoder().decode(ObsidianSourceState.self, from: Data(contentsOf: stateURL3))
        #expect(decoded3Before.baselinePendingDirs == ["locked"])
        let ino3Before = try inode(stateURL3)

        // Make locked dir readable (empty, so walk.notes unchanged -> dirty == false) and scan < 300s later.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedDir.path)
        _ = await engine3.scan(now: t0.addingTimeInterval(30))
        #expect(try inode(stateURL3) != ino3Before)
        let decoded3After = try JSONDecoder().decode(ObsidianSourceState.self, from: Data(contentsOf: stateURL3))
        #expect(decoded3After.baselinePendingDirs == nil)

        // Capability policy .untilSupported(recheck: 60): once ["obsidian_notes"] is returned, capabilities()
        // is NOT called again on subsequent ticks until turnOn/restartFirstSetup; while unsupported, respects 60s recheck.
        let capFixture = try Fixture()
        try capFixture.write("cap.md", "cap body\n", at: date("2026-11-08T09:00:00-07:00"))
        let capEngine = await capFixture.makeEngine()
        let capJournal = FakeJournal()
        capJournal.capabilitiesAnswer.value = []
        let capClock = Locked(date("2026-11-08T10:00:00-07:00"))
        let capSource = ObsidianVaultSource(
            engine: capEngine,
            transport: capJournal,
            resolver: HomeBaseURLResolver(resolve: { .url("http://127.0.0.1:5015") }),
            isHeld: { false },
            clock: { capClock.value },
            configURL: capFixture.base.appendingPathComponent("no-config.json"),
            runsLoop: false
        )
        await capSource.turnOn(capFixture.root)
        await capSource.tick()
        let callsUnsupported1 = capJournal.serverURLs.value.count
        #expect(callsUnsupported1 >= 1)
        capClock.value = capClock.value.addingTimeInterval(30) // < 60s recheck
        await capSource.tick()
        #expect(capJournal.serverURLs.value.count == callsUnsupported1)

        capJournal.capabilitiesAnswer.value = ["obsidian_notes"]
        capClock.value = capClock.value.addingTimeInterval(65) // >= 60s recheck -> becomes supported!
        await capSource.tick()
        let callsSupported = capJournal.serverURLs.value.count
        #expect(callsSupported == callsUnsupported1 + 1)
        capClock.value = capClock.value.addingTimeInterval(120)
        await capSource.tick()
        capClock.value = capClock.value.addingTimeInterval(120)
        await capSource.tick()
        #expect(capJournal.serverURLs.value.count == callsSupported)
    }
}
