// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Darwin
import Foundation
import Testing
@testable import solstone

@Suite("Sources growth scaling and active-source performance")
struct SourcesGrowthScalingPerformanceTests {
    private let utc = TimeZone(secondsFromGMT: 0)!

    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - ObsidianEngine (lazy readBuffer, baselined fast-exit, memory-bounded closeDueWindows)

    @Test func obsidianFreshEngineLazilyAllocatesReadBufferOnReadEntryWithoutCorruptingPendingNotes() async throws {
        let base = try makeTempDir("obs-lazy-buf")
        defer { try? FileManager.default.removeItem(at: base) }
        let vault = base.appendingPathComponent("Vault", isDirectory: true)
        let storeDir = base.appendingPathComponent("store", isDirectory: true)
        try FileManager.default.createDirectory(at: vault.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)

        let t0 = Date(timeIntervalSince1970: 1_762_620_000)
        for i in 0..<5 {
            let file = vault.appendingPathComponent("note-\(i).md")
            try Data("# Note \(i)\nBody content \(i)\n".utf8).write(to: file)
        }

        // First engine scans notes into pending/ without closing windows yet.
        let writerEngine = ObsidianEngine(directory: storeDir, timeZone: { self.utc })
        #expect(await writerEngine.readBufferCountForTesting == 0)
        await writerEngine.load()
        await writerEngine.adoptVault(root: vault, name: "Vault")
        await writerEngine.setFirstSendCleared()
        _ = await writerEngine.scan(now: t0)
        #expect(await writerEngine.readBufferCountForTesting == (1 << 20))

        // Fresh engine with 0 prior readLocal() calls runs load() and closeDueWindows(now:) on existing pending files.
        let freshEngine = ObsidianEngine(directory: storeDir, timeZone: { self.utc })
        #expect(await freshEngine.readBufferCountForTesting == 0)
        await freshEngine.load()
        let closed = await freshEngine.closeDueWindows(now: t0.addingTimeInterval(3600))
        #expect(await freshEngine.readBufferCountForTesting == (1 << 20))
        #expect(closed.waiting == 5)
        let outboxFiles = await freshEngine.outboxFiles()
        #expect(!outboxFiles.isEmpty)
        let totalLines = try outboxFiles.reduce(0) { sum, item in
            let text = try String(contentsOf: item.url, encoding: .utf8)
            return sum + text.split(separator: "\n", omittingEmptySubsequences: true).count
        }
        #expect(totalLines == 5)
    }

    @Test func obsidianBaselineSkipsHashingWhenAlreadyBaselinedOrUnreadable() async throws {
        let base = try makeTempDir("obs-baseline")
        defer { try? FileManager.default.removeItem(at: base) }
        let vault = base.appendingPathComponent("Vault", isDirectory: true)
        let storeDir = base.appendingPathComponent("store", isDirectory: true)
        let totalsDir = base.appendingPathComponent("totals", isDirectory: true)
        try FileManager.default.createDirectory(at: vault.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: totalsDir, withIntermediateDirectories: true)

        for i in 0..<25 {
            try Data("note \(i)\n".utf8).write(to: vault.appendingPathComponent("n\(i).md"))
        }

        let t0 = Date(timeIntervalSince1970: 1_762_620_000)
        let totals = SourceTotals(directory: totalsDir, clock: .init(now: t0, timeZone: utc))
        #expect(totals.needsObsidianBaseline == true)

        let engine = ObsidianEngine(directory: storeDir, timeZone: { self.utc }, sourceTotals: totals)
        await engine.load()
        await engine.adoptVault(root: vault, name: "Vault")
        await engine.setFirstSendCleared()

        // First scan seeds baseline (negative twin: computes hashes when needsObsidianBaseline == true).
        _ = await engine.scan(now: t0)
        let hashesAfterSeed = await engine.baselineHashCountForTesting
        #expect(hashesAfterSeed == 25)
        #expect(totals.needsObsidianBaseline == false)
        let bytesAfterSeed = totals.bytes()

        // Second idle scan skips Set union and computes 0 baseline hashes.
        _ = await engine.scan(now: t0.addingTimeInterval(65))
        #expect(await engine.baselineHashCountForTesting == hashesAfterSeed)
        #expect(totals.bytes() == bytesAfterSeed)

        // Unreadable/future-version source-totals.json (model == nil): needsObsidianBaseline == false, 0 hashes.
        let unreadableDir = base.appendingPathComponent("unreadable-totals", isDirectory: true)
        try FileManager.default.createDirectory(at: unreadableDir, withIntermediateDirectories: true)
        try Data(#"{"version":999}"#.utf8).write(to: unreadableDir.appendingPathComponent(SourceTotals.fileName))
        let unreadableTotals = SourceTotals(directory: unreadableDir, clock: .init(now: t0, timeZone: utc))
        #expect(unreadableTotals.needsObsidianBaseline == false)
        let engine2 = ObsidianEngine(directory: storeDir, timeZone: { self.utc }, sourceTotals: unreadableTotals)
        await engine2.load()
        _ = await engine2.scan(now: t0.addingTimeInterval(130))
        #expect(await engine2.baselineHashCountForTesting == 0)
    }

    @Test func obsidianCloseDueWindowsReadsOnceWithinBudgetAndSpillsIdenticallyAboveBudget() async throws {
        func runClose(inlineLimit: Int) async throws -> (readCount: Int, outboxBytes: [Data]) {
            let base = try makeTempDir("obs-close-\(inlineLimit)")
            defer { try? FileManager.default.removeItem(at: base) }
            let vault = base.appendingPathComponent("Vault", isDirectory: true)
            let storeDir = base.appendingPathComponent("store", isDirectory: true)
            try FileManager.default.createDirectory(at: vault.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
            let t0 = Date(timeIntervalSince1970: 1_762_620_000)
            let body = String(repeating: "alpha beta gamma delta\n", count: 20)
            for i in 0..<12 {
                let file = vault.appendingPathComponent(String(format: "note-%02d.md", i))
                try Data("# \(i)\n\(body)".utf8).write(to: file)
                try FileManager.default.setAttributes([.modificationDate: t0], ofItemAtPath: file.path)
            }
            let engine = ObsidianEngine(directory: storeDir, timeZone: { self.utc })
            await engine.load()
            await engine.adoptVault(root: vault, name: "Vault")
            await engine.setFirstSendCleared()
            _ = await engine.scan(now: t0)

            let fresh = ObsidianEngine(directory: storeDir, timeZone: { self.utc })
            await fresh.setInlineCloseBufferLimitForTesting(inlineLimit)
            await fresh.load()
            let readsBeforeClose = await fresh.readEntryCountForTesting
            _ = await fresh.closeDueWindows(now: t0.addingTimeInterval(3600))
            let readsDuringClose = await fresh.readEntryCountForTesting - readsBeforeClose
            let outbox = try await fresh.outboxFiles()
                .sorted { $0.url.lastPathComponent < $1.url.lastPathComponent }
                .map { try Data(contentsOf: $0.url) }
            return (readsDuringClose, outbox)
        }

        // Within inline budget: exact 1x readEntry per pending file (12 reads for 12 files).
        let fast = try await runClose(inlineLimit: ObsidianWire.maxFileBytes)
        #expect(fast.readCount == 12)

        // Mid-budget partial spill: buffers a subset inline and spills the rest, with byte-identical outbox.
        let partial = try await runClose(inlineLimit: 1_500)
        #expect(partial.readCount > 12)
        #expect(partial.readCount < 24)
        #expect(partial.outboxBytes == fast.outboxBytes)

        // Tight budget (0 bytes inline): spills every entry to second readEntry pass (24 reads) with byte-identical outbox.
        let spilled = try await runClose(inlineLimit: 0)
        #expect(spilled.readCount == 24)
        #expect(fast.outboxBytes == spilled.outboxBytes)
    }

    // MARK: - SourceTotals batching, segmentSet hydration, and ISO formatters

    @Test func sourceTotalsApplyFolderItemsBatches500ItemsIntoOneSaveWithExactByteParity() throws {
        let base = try makeTempDir("totals-batch")
        defer { try? FileManager.default.removeItem(at: base) }
        let seqDir = base.appendingPathComponent("seq", isDirectory: true)
        let batchDir = base.appendingPathComponent("batch", isDirectory: true)
        let fixedNow = Date(timeIntervalSince1970: 1_762_620_000)

        let seqTotals = SourceTotals(directory: seqDir, clock: .init(now: fixedNow, timeZone: utc))
        let batchTotals = SourceTotals(directory: batchDir, clock: .init(now: fixedNow, timeZone: utc))

        let ids = (0..<500).map { "f1:ev-\($0)" } + ["f1:ev-0", "f1:ev-499"]
        let seqSavesBefore = seqTotals.saveCountForTesting
        for id in ids {
            _ = seqTotals.applyFolderItem(id: id)
        }
        #expect(seqTotals.saveCountForTesting - seqSavesBefore == 500)

        let batchSavesBefore = batchTotals.saveCountForTesting
        #expect(batchTotals.applyFolderItems(ids) == .applied)
        #expect(batchTotals.saveCountForTesting - batchSavesBefore == 1)
        #expect(batchTotals.bytes() == seqTotals.bytes())

        // Edge cases: empty array and all-already-seen IDs perform 0 saves and keep `last` unchanged.
        let savesAfterBatch = batchTotals.saveCountForTesting
        let lastBefore = batchTotals.view()?.foldersLast
        batchTotals.setClock(.init(now: fixedNow.addingTimeInterval(120), timeZone: utc))
        #expect(batchTotals.applyFolderItems([]) == .unchanged)
        #expect(batchTotals.applyFolderItems(["f1:ev-0", "f1:ev-1"]) == .unchanged)
        #expect(batchTotals.saveCountForTesting == savesAfterBatch)
        #expect(batchTotals.view()?.foldersLast == lastBefore)

        // Rollback on replaceFails == true leaves in-memory model untouched.
        batchTotals.setReplaceFails(true)
        #expect(batchTotals.applyFolderItems(["f1:ev-new-fail"]) == .saveFailed)
        #expect(batchTotals.view()?.foldersTotal == 500)
        batchTotals.setReplaceFails(false)
        #expect(batchTotals.applyFolderItems(["f1:ev-new-fail"]) == .applied)
        #expect(batchTotals.view()?.foldersTotal == 501)

        // Batch applyImports produces identical state to sequential applyImport with 1 atomic save.
        let importSavesBefore = batchTotals.saveCountForTesting
        #expect(batchTotals.applyImports(["imp-1", "imp-2", "imp-3", "imp-1"]) == .applied)
        #expect(batchTotals.saveCountForTesting - importSavesBefore == 1)
        #expect(batchTotals.view()?.importsTotal == 3)
        #expect(batchTotals.applyImports(["imp-1", "imp-2"]) == .unchanged)
        #expect(batchTotals.saveCountForTesting - importSavesBefore == 1)
    }

    @Test func folderSourceEngineDeliveryUsesOneSourceTotalsSavePerMultiItemBatch() async throws {
        let base = try makeTempDir("folder-engine-totals")
        defer { try? FileManager.default.removeItem(at: base) }
        let watched = base.appendingPathComponent("Watched", isDirectory: true)
        let stateDir = base.appendingPathComponent("state", isDirectory: true)
        let totalsDir = base.appendingPathComponent("totals", isDirectory: true)
        try FileManager.default.createDirectory(at: watched, withIntermediateDirectories: true)

        let t0 = Date(timeIntervalSince1970: 1_762_620_000)
        for i in 0..<8 {
            let file = watched.appendingPathComponent("doc-\(i).md")
            try Data("hello \(i)\n".utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: t0.addingTimeInterval(-30)], ofItemAtPath: file.path)
        }

        let totals = SourceTotals(directory: totalsDir, clock: .init(now: t0, timeZone: utc))
        let engine = FolderSourceEngine(directory: stateDir, totals: totals)
        guard case .added(let id) = await engine.checkAndAddFolder(rawPath: watched.path, overlapContext: .init()) else {
            Issue.record("expected folder to be added")
            return
        }
        _ = await engine.confirmFolder(id: id, now: t0)
        _ = await engine.scanAll(now: t0)
        let upload = try #require(await engine.nextDelivery(now: t0.addingTimeInterval(360), ownerPaused: false))
        #expect(upload.items.count == 8)

        let savesBefore = totals.saveCountForTesting
        await engine.recordAnswer(
            .deliveredWithRefused(serverRefused: ["doc-0.md"], localFallback: ["doc-1.md"]),
            for: upload,
            now: t0.addingTimeInterval(361)
        )
        #expect(totals.saveCountForTesting - savesBefore == 1)
        #expect(totals.view()?.foldersTotal == 7)

        // All-refused batch performs 0 totals saves.
        let retryUpload = try #require(await engine.nextDelivery(now: t0.addingTimeInterval(362), ownerPaused: false))
        let savesBeforeRefused = totals.saveCountForTesting
        await engine.recordAnswer(.allFilesRefused(["doc-0.md"]), for: retryUpload, now: t0.addingTimeInterval(363))
        #expect(totals.saveCountForTesting == savesBeforeRefused)

        // Mixed delivery including a .removed event alongside a new file performs 1 totals save and counts both delivered events.
        try FileManager.default.removeItem(at: watched.appendingPathComponent("doc-2.md"))
        let addedFile = watched.appendingPathComponent("doc-new.md")
        try Data("fresh content\n".utf8).write(to: addedFile)
        try FileManager.default.setAttributes([.modificationDate: t0.addingTimeInterval(370)], ofItemAtPath: addedFile.path)
        _ = await engine.scanAll(now: t0.addingTimeInterval(400))
        let mixedUpload = try #require(await engine.nextDelivery(now: t0.addingTimeInterval(760), ownerPaused: false))
        #expect(mixedUpload.items.contains(where: { $0.verb == .removed }))
        #expect(mixedUpload.items.contains(where: { $0.path == "doc-new.md" }))
        let savesBeforeMixed = totals.saveCountForTesting
        await engine.recordAnswer(.delivered(), for: mixedUpload, now: t0.addingTimeInterval(761))
        #expect(totals.saveCountForTesting - savesBeforeMixed == 1)
        #expect(totals.view()?.foldersTotal == 9)
    }

    @Test func importEngineAddBatchesMultipleFilesIntoOneSourceTotalsSave() async throws {
        let base = try makeTempDir("import-engine-batch")
        defer { try? FileManager.default.removeItem(at: base) }
        let storeDir = base.appendingPathComponent("imports", isDirectory: true)
        let totalsDir = base.appendingPathComponent("totals", isDirectory: true)
        let filesDir = base.appendingPathComponent("files", isDirectory: true)
        try FileManager.default.createDirectory(at: filesDir, withIntermediateDirectories: true)

        var inputURLs: [URL] = []
        for i in 0..<5 {
            let url = filesDir.appendingPathComponent("note-\(i).txt")
            try Data("import body \(i)\n".utf8).write(to: url)
            inputURLs.append(url)
        }

        let t0 = Date(timeIntervalSince1970: 1_762_620_000)
        let totals = SourceTotals(directory: totalsDir, clock: .init(now: t0, timeZone: utc))
        let engine = ImportEngine(
            directory: storeDir,
            transport: ImportLiveTransport(),
            clock: { t0 },
            freeSpace: { 100 * 1024 * 1024 * 1024 },
            storeFsync: { _ in },
            sourceTotals: totals
        )

        let savesBefore = totals.saveCountForTesting
        let result = await engine.add(inputURLs)
        let addedCount = result.outcomes.filter {
            if case .added = $0.outcome { return true }
            return false
        }.count
        #expect(addedCount == 5)
        #expect(totals.saveCountForTesting - savesBefore == 1)
        #expect(totals.view()?.importsTotal == 5)

        // All-refused batch (directory + unsupported media) performs 0 SourceTotals saves.
        let badDir = filesDir.appendingPathComponent("subdir", isDirectory: true)
        try FileManager.default.createDirectory(at: badDir, withIntermediateDirectories: true)
        let savesBeforeRefused = totals.saveCountForTesting
        let refusedResult = await engine.add([badDir])
        #expect(refusedResult.outcomes.count == 1)
        if case .refused = refusedResult.outcomes[0].outcome {} else { Issue.record("expected directory to be refused") }
        #expect(totals.saveCountForTesting == savesBeforeRefused)
    }

    @Test func sourceTotalsDecodeHydratesAudioAndScreenSegmentSetsAndISOFormattersAreConcurrentSafe() async throws {
        let base = try makeTempDir("totals-decode")
        defer { try? FileManager.default.removeItem(at: base) }
        let t0 = Date(timeIntervalSince1970: 1_762_620_000.123)
        let first = SourceTotals(directory: base, clock: .init(now: t0, timeZone: utc))
        #expect(first.applyCapture(segmentID: "seg-1", audioMilliseconds: 5000, screenMilliseconds: 3000) == .applied)
        #expect(first.applyCapture(segmentID: "seg-2", audioMilliseconds: 2000, screenMilliseconds: 1000) == .applied)

        // Reopen from disk and verify segmentSet is hydrated for both audio and screen.
        let reopened = SourceTotals(directory: base, clock: .init(now: t0, timeZone: utc))
        let savesBefore = reopened.saveCountForTesting
        #expect(reopened.applyCapture(segmentID: "seg-1", audioMilliseconds: 5000, screenMilliseconds: 3000) == .unchanged)
        #expect(reopened.applyCapture(segmentID: "seg-2", audioMilliseconds: 2000, screenMilliseconds: 1000) == .unchanged)
        #expect(reopened.saveCountForTesting == savesBefore)
        #expect(reopened.applyCapture(segmentID: "seg-3", audioMilliseconds: 1000, screenMilliseconds: 500) == .applied)
        #expect(reopened.view()?.audioSegments == ["seg-1", "seg-2", "seg-3"])
        #expect(reopened.view()?.screenSegments == ["seg-1", "seg-2", "seg-3"])

        // ISO formatting & parsing parity across fractional, plain, timezone offset, malformed, and concurrency.
        let sampleDates = [
            Date(timeIntervalSince1970: 1_762_620_000.456),
            Date(timeIntervalSince1970: 1_700_000_000.0),
        ]
        let expectedISO = sampleDates.map { date -> String in
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            f.timeZone = TimeZone(secondsFromGMT: 0)
            return f.string(from: date)
        }
        #expect(SourceTotals.iso(sampleDates[0]) == expectedISO[0])
        #expect(SourceTotals.iso(sampleDates[1]) == expectedISO[1])
        #expect(SourceTotals.parseInstant("2026-11-08T17:00:00.123Z") != nil)
        #expect(SourceTotals.parseInstant("2026-11-08T17:00:00Z") != nil)
        #expect(SourceTotals.parseInstant("2026-11-08T10:00:00-07:00") == SourceTotals.parseInstant("2026-11-08T17:00:00Z"))
        #expect(SourceTotals.parseInstant("not-a-date") == nil)

        await withTaskGroup(of: Bool.self) { group in
            for i in 0..<16 {
                group.addTask {
                    let iso = SourceTotals.iso(sampleDates[i % 2])
                    let parsed = SourceTotals.parseInstant(iso)
                    return iso == expectedISO[i % 2] && parsed != nil
                }
            }
            for await ok in group {
                #expect(ok)
            }
        }
    }

    // MARK: - FolderSourceMac package check & ScreenshotMarkCache

    @Test func folderSourceMacDirectPackageCheckMatchesAncestorCheckAndCatchesSymlinkedPackageDirs() throws {
        let base = try makeTempDir("folder-pkg")
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("Root", isDirectory: true)
        let normalSub = root.appendingPathComponent("Sub/Deep", isDirectory: true)
        let pagesPkg = root.appendingPathComponent("Report.pages", isDirectory: true)
        let photosPkg = root.appendingPathComponent("Old.photoslibrary", isDirectory: true)
        let innerPkgDir = pagesPkg.appendingPathComponent("Data", isDirectory: true)
        try FileManager.default.createDirectory(at: normalSub, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: innerPkgDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: photosPkg, withIntermediateDirectories: true)

        try Data("ok".utf8).write(to: normalSub.appendingPathComponent("hello.md"))
        try Data("inner".utf8).write(to: innerPkgDir.appendingPathComponent("secret.txt"))
        try Data("photo".utf8).write(to: photosPkg.appendingPathComponent("img.jpg"))
        // Symlinked directory pointing INSIDE a package must still be caught by ancestor-climbing check.
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("linked-inner"),
            withDestinationURL: innerPkgDir
        )

        let reader = FolderSourceMacReader()
        let walk = reader.walk(rootPath: root.path, bookmark: nil)
        #expect(walk.status == .ok)
        #expect(walk.files.map(\.relativePath) == ["Sub/Deep/hello.md"])
        #expect(Set(walk.packagePrefixes).isSuperset(of: ["Report.pages", "Old.photoslibrary", "linked-inner"]))

        // Watched root pointing inside a package is still excluded.
        let insideWalk = reader.walk(rootPath: innerPkgDir.path, bookmark: nil)
        #expect(insideWalk.files.isEmpty)
        #expect(insideWalk.packagePrefixes == [""])
    }

    @Test func screenshotMarkCacheRespectsMultiFolderIncompleteWalkCtimeTTLAndSpotlightLag() throws {
        let base = try makeTempDir("mark-cache")
        defer { try? FileManager.default.removeItem(at: base) }
        let folderA = base.appendingPathComponent("FolderA", isDirectory: true)
        let folderB = base.appendingPathComponent("FolderB", isDirectory: true)
        let unreadableSub = folderA.appendingPathComponent("Locked", isDirectory: true)
        try FileManager.default.createDirectory(at: unreadableSub, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)

        let fileA = folderA.appendingPathComponent("noteA.txt")
        let lockedFile = unreadableSub.appendingPathComponent("inside.txt")
        let fileB = folderB.appendingPathComponent("noteB.txt")
        try Data("aaa".utf8).write(to: fileA)
        try Data("inside".utf8).write(to: lockedFile)
        try Data("bbb".utf8).write(to: fileB)

        let privacy = GlowPrivacy(file: base.appendingPathComponent("exclusions.json"))
        let tBase = Date().addingTimeInterval(60) // > stableAfter past both mtime & ctime without sleeping
        try privacy.begin(tBase.addingTimeInterval(-3600))
        try privacy.end(tBase.addingTimeInterval(3600))

        final class ProbeCounter: @unchecked Sendable {
            private let lock = NSLock()
            var counts: [String: Int] = [:]
            var result: ScreenshotMarkCache.ProbeResult = .init(marked: false, spotlightDate: nil)
            func record(_ path: String) -> ScreenshotMarkCache.ProbeResult {
                lock.withLock {
                    counts[path, default: 0] += 1
                    return result
                }
            }
            func count(for path: String) -> Int { lock.withLock { counts[path, default: 0] } }
        }

        final class LockedValue<T>: @unchecked Sendable {
            private let lock = NSLock()
            private var value: T
            init(_ value: T) { self.value = value }
            func get() -> T { lock.withLock { value } }
            func set(_ next: T) { lock.withLock { value = next } }
        }

        let probe = ProbeCounter()
        let nowBox = LockedValue(tBase)
        let markCache = ScreenshotMarkCache(negativeTTL: 300, probe: { probe.record($0) })
        let reader = FolderSourceMacReader(
            glowPrivacy: privacy,
            markCache: markCache,
            now: { nowBox.get() }
        )

        let canonicalA = FolderSourceClassify.canonicalPath(fileA.path)
        let canonicalInside = FolderSourceClassify.canonicalPath(lockedFile.path)
        let canonicalB = FolderSourceClassify.canonicalPath(fileB.path)

        // Walk 1 of Folder A probes fileA and lockedFile once; Walk 2 hits cache (0 new probes).
        _ = reader.walk(rootPath: folderA.path, bookmark: nil)
        #expect(probe.count(for: canonicalA) == 1)
        #expect(probe.count(for: canonicalInside) == 1)
        _ = reader.walk(rootPath: folderA.path, bookmark: nil)
        #expect(probe.count(for: canonicalA) == 1)
        #expect(probe.count(for: canonicalInside) == 1)

        // Walking Folder B must NOT evict Folder A's cached entries.
        _ = reader.walk(rootPath: folderB.path, bookmark: nil)
        #expect(probe.count(for: canonicalB) == 1)
        _ = reader.walk(rootPath: folderA.path, bookmark: nil)
        #expect(probe.count(for: canonicalA) == 1)
        #expect(probe.count(for: canonicalInside) == 1)

        // Incomplete walk (unreadable subdir hiding lockedFile) must NOT evict cached entries in Folder A.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadableSub.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: unreadableSub.path) }
        let incompleteWalk = reader.walk(rootPath: folderA.path, bookmark: nil)
        #expect(incompleteWalk.complete == false)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: unreadableSub.path)
        _ = reader.walk(rootPath: folderA.path, bookmark: nil)
        #expect(probe.count(for: canonicalA) == 1)
        #expect(probe.count(for: canonicalInside) == 1)

        // Mutating ctime via chmod invalidates cache immediately.
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileA.path)
        nowBox.set(nowBox.get().addingTimeInterval(10))
        _ = reader.walk(rootPath: folderA.path, bookmark: nil)
        #expect(probe.count(for: canonicalA) == 2)

        // Advancing past negativeTTL expires the negative cache entry.
        nowBox.set(nowBox.get().addingTimeInterval(301))
        _ = reader.walk(rootPath: folderA.path, bookmark: nil)
        #expect(probe.count(for: canonicalA) == 3)

        // Negative controls directly on ScreenshotMarkCache:
        // (1) isDataless == true is NEVER negative-cached;
        // (2) unsettled mtime or unsettled ctime (< ScreenshotMac.stableAfter) is NEVER negative-cached;
        // (3) marked == true with spotlightDate == nil is NEVER permanently cached.
        var info = stat()
        #expect(stat(fileB.path, &info) == 0)
        let directProbe = ProbeCounter()
        let directCache = ScreenshotMarkCache(negativeTTL: 300, probe: { directProbe.record($0) })
        _ = directCache.lookup(path: fileB.path, info: info, isDataless: true, now: tBase)
        _ = directCache.lookup(path: fileB.path, info: info, isDataless: true, now: tBase)
        #expect(directProbe.count(for: fileB.path) == 2)

        // Unsettled mtime (< ScreenshotMac.stableAfter before now) must NOT negative-cache.
        var freshMtimeInfo = info
        freshMtimeInfo.st_mtimespec = timespec(tv_sec: Int(tBase.timeIntervalSince1970) - 1, tv_nsec: 0)
        freshMtimeInfo.st_ctimespec = timespec(tv_sec: Int(tBase.timeIntervalSince1970) - 60, tv_nsec: 0)
        _ = directCache.lookup(path: fileB.path, info: freshMtimeInfo, isDataless: false, now: tBase)
        _ = directCache.lookup(path: fileB.path, info: freshMtimeInfo, isDataless: false, now: tBase)
        #expect(directProbe.count(for: fileB.path) == 4)

        // Unsettled ctime (< ScreenshotMac.stableAfter before now) must NOT negative-cache.
        var freshCtimeInfo = info
        freshCtimeInfo.st_mtimespec = timespec(tv_sec: Int(tBase.timeIntervalSince1970) - 60, tv_nsec: 0)
        freshCtimeInfo.st_ctimespec = timespec(tv_sec: Int(tBase.timeIntervalSince1970) - 1, tv_nsec: 0)
        _ = directCache.lookup(path: fileB.path, info: freshCtimeInfo, isDataless: false, now: tBase)
        _ = directCache.lookup(path: fileB.path, info: freshCtimeInfo, isDataless: false, now: tBase)
        #expect(directProbe.count(for: fileB.path) == 6)

        directProbe.result = .init(marked: true, spotlightDate: nil)
        _ = directCache.lookup(path: fileB.path, info: info, isDataless: false, now: tBase)
        _ = directCache.lookup(path: fileB.path, info: info, isDataless: false, now: tBase)
        #expect(directProbe.count(for: fileB.path) == 8)

        // Once spotlightDate is non-nil, positive mark caches across repeated lookups.
        directProbe.result = .init(marked: true, spotlightDate: tBase.addingTimeInterval(-100))
        _ = directCache.lookup(path: fileB.path, info: info, isDataless: false, now: tBase)
        _ = directCache.lookup(path: fileB.path, info: info, isDataless: false, now: tBase)
        #expect(directProbe.count(for: fileB.path) == 9)
    }

    @Test func screenshotMarkCacheCapacityPolicyIsScanResistantAndBatchEvictsForMarked() {
        let now = Date(timeIntervalSince1970: 1_762_620_000)
        var settledInfo = stat()
        settledInfo.st_ino = 1
        settledInfo.st_size = 128
        settledInfo.st_mtimespec = timespec(tv_sec: Int(now.timeIntervalSince1970) - 60, tv_nsec: 0)
        settledInfo.st_ctimespec = timespec(tv_sec: Int(now.timeIntervalSince1970) - 60, tv_nsec: 0)

        final class MapProbe: @unchecked Sendable {
            private let lock = NSLock()
            var counts: [String: Int] = [:]
            var markedPaths: Set<String> = []
            let shotDate: Date
            init(shotDate: Date) { self.shotDate = shotDate }
            func run(_ path: String) -> ScreenshotMarkCache.ProbeResult {
                lock.withLock {
                    counts[path, default: 0] += 1
                    if markedPaths.contains(path) {
                        return .init(marked: true, spotlightDate: shotDate)
                    }
                    return .init(marked: false, spotlightDate: nil)
                }
            }
            func count(_ path: String) -> Int { lock.withLock { counts[path, default: 0] } }
            func mark(_ path: String) { lock.withLock { _ = markedPaths.insert(path) } }
        }

        let probe = MapProbe(shotDate: now.addingTimeInterval(-120))
        let cache = ScreenshotMarkCache(maxEntries: 4, negativeTTL: 300, probe: { probe.run($0) })

        // Sequential scan of 8 .notMarked files (> maxEntries=4): count stays capped at 4,
        // and the warm working set (f0..f3) stays cached across walk 2 instead of thrashing to 0%.
        let paths = (0..<8).map { "/tmp/scan/f\($0).txt" }
        for (i, p) in paths.enumerated() {
            var st = settledInfo
            st.st_ino = UInt64(100 + i)
            _ = cache.lookup(path: p, info: st, isDataless: false, now: now)
        }
        #expect(cache.count == 4)
        for (i, p) in paths.prefix(4).enumerated() {
            var st = settledInfo
            st.st_ino = UInt64(100 + i)
            _ = cache.lookup(path: p, info: st, isDataless: false, now: now.addingTimeInterval(10))
            #expect(probe.count(p) == 1)
        }

        // A confirmed .marked screenshot arriving while full evicts oldest .notMarked and stays cached.
        let markedPath = "/tmp/scan/shot-0.png"
        probe.mark(markedPath)
        var shotSt = settledInfo
        shotSt.st_ino = 500
        _ = cache.lookup(path: markedPath, info: shotSt, isDataless: false, now: now.addingTimeInterval(20))
        _ = cache.lookup(path: markedPath, info: shotSt, isDataless: false, now: now.addingTimeInterval(25))
        #expect(cache.count <= 4)
        #expect(probe.count(markedPath) == 1)

        // Advancing past negativeTTL sweeps expired .notMarked entries so new .notMarked files enter cleanly.
        let afterTTL = now.addingTimeInterval(350)
        var f7St = settledInfo
        f7St.st_ino = 107
        _ = cache.lookup(path: paths[7], info: f7St, isDataless: false, now: afterTTL)
        let countBeforeHit = probe.count(paths[7])
        _ = cache.lookup(path: paths[7], info: f7St, isDataless: false, now: afterTTL.addingTimeInterval(5))
        #expect(probe.count(paths[7]) == countBeforeHit)
        #expect(cache.count <= 4)

        // Inserting 6 distinct .marked screenshots enforces maxEntries via batch eviction.
        for i in 1...6 {
            let p = "/tmp/scan/shot-\(i).png"
            probe.mark(p)
            var st = settledInfo
            st.st_ino = UInt64(500 + i)
            _ = cache.lookup(path: p, info: st, isDataless: false, now: afterTTL.addingTimeInterval(Double(10 + i)))
            #expect(cache.count <= 4)
        }
    }

    @Test func screenshotMacReaderListProbesOncePerSettledScreenshotWithAndWithoutGlowPrivacy() throws {
        let base = try makeTempDir("shot-reader-cache")
        defer { try? FileManager.default.removeItem(at: base) }
        let shotsDir = base.appendingPathComponent("Shots", isDirectory: true)
        try FileManager.default.createDirectory(at: shotsDir, withIntermediateDirectories: true)
        let shot = shotsDir.appendingPathComponent("shot.png")
        try ScreenshotBytes.pngHeader(width: 4, height: 4).write(to: shot)

        let settledNow = Date().addingTimeInterval(60)
        let shotDate = settledNow.addingTimeInterval(-120)
        let folder = ScreenshotFolder(path: shotsDir.path, name: "Shots", isDesktop: false)

        final class AtomicCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var count = 0
            func increment() { lock.withLock { count += 1 } }
            var value: Int { lock.withLock { count } }
        }

        // 1. glowPrivacy == nil: scan 1 probes once, scan 2 probes 0 times.
        let probes1 = AtomicCounter()
        let readerNilPrivacy = ScreenshotMacReader(
            glowPrivacy: nil,
            markCache: ScreenshotMarkCache { _ in
                probes1.increment()
                return .init(marked: true, spotlightDate: shotDate)
            }
        )
        guard case .files(let firstList) = readerNilPrivacy.list(folder, now: settledNow) else {
            Issue.record("expected .files")
            return
        }
        #expect(firstList.count == 1)
        #expect(firstList[0].platformDate == shotDate)
        #expect(probes1.value == 1)

        guard case .files(let secondList) = readerNilPrivacy.list(folder, now: settledNow.addingTimeInterval(15)) else {
            Issue.record("expected .files")
            return
        }
        #expect(secondList.count == 1)
        #expect(secondList[0].platformDate == shotDate)
        #expect(probes1.value == 1)

        // 2. glowPrivacy != nil: scan 1 probes once (NOT twice), scan 2 probes 0 times.
        let privacy = GlowPrivacy(file: base.appendingPathComponent("exclusions.json"))
        try privacy.begin(settledNow.addingTimeInterval(-10))
        try privacy.end(settledNow.addingTimeInterval(-5))
        let probes2 = AtomicCounter()
        let readerWithPrivacy = ScreenshotMacReader(
            glowPrivacy: privacy,
            markCache: ScreenshotMarkCache { _ in
                probes2.increment()
                return .init(marked: true, spotlightDate: shotDate)
            }
        )
        _ = readerWithPrivacy.list(folder, now: settledNow)
        _ = readerWithPrivacy.list(folder, now: settledNow.addingTimeInterval(15))
        #expect(probes2.value == 1)
    }
}
