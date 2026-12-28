// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Darwin
import Foundation
import SolstonePhotosCore
import Testing
@testable import solstone

@Suite("Folder software packages")
struct FolderSoftwarePackagesTests {
    private static let minimalPNG: Data = Data([
        137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82,
        0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0, 31, 21, 196,
        137, 0, 0, 0, 13, 73, 68, 65, 84, 120, 156, 99, 248, 207, 192, 240,
        31, 0, 5, 0, 1, 255, 137, 153, 61, 29, 0, 0, 0, 0, 73, 69,
        78, 68, 174, 66, 96, 130,
    ])

    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("solstone-swpkg-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func writeFile(_ root: URL, _ rel: String, data: Data, modified: Date) throws {
        let url = root.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
    }

    private func writeText(_ root: URL, _ rel: String, _ text: String, modified: Date) throws {
        try writeFile(root, rel, data: Data(text.utf8), modified: modified)
    }

    private func decodeLedger(_ stateDir: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: stateDir.appendingPathComponent("ledger.json"))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func ledgerText(_ stateDir: URL) throws -> String {
        try String(contentsOf: stateDir.appendingPathComponent("ledger.json"), encoding: .utf8)
    }

    private func drainDeliveries(_ engine: FolderSourceEngine, now: Date) async -> [FolderSegmentUpload] {
        var sent: [FolderSegmentUpload] = []
        while let upload = await engine.nextDelivery(now: now, ownerPaused: false) {
            sent.append(upload)
            await engine.recordAnswer(.delivered(), for: upload, now: now)
        }
        return sent
    }

    // MARK: - FFI round-trip & error sentinels

    @Test func ffiRoundTripUnicodeAndFailClosedSentinels() throws {
        let cls = try FolderSoftwarePackages.classifyImmediateDir(
            dirName: "node_modules",
            childDirs: ["pkg"],
            childFiles: ["file\nwith\tπ.js"],
            siblingDirs: ["src"],
            siblingFiles: ["package.json"]
        )
        #expect(cls == .excludePackage)

        let emptyCls = try FolderSoftwarePackages.classifyImmediateDir(
            dirName: "node_modules",
            childDirs: [],
            childFiles: [],
            siblingDirs: [],
            siblingFiles: []
        )
        #expect(emptyCls == .excludeEmptyPackage)

        var paths: [String] = []
        for i in 0..<12 {
            paths.append(String(format: "sdk/bin/tool%02d", i))
            paths.append(String(format: "sdk/lib/lib%02d.a", i))
            paths.append(String(format: "sdk/include/h%02d\tπ.h", i))
        }
        let hits = try FolderSoftwarePackages.detectTreePackages(filePaths: paths, emptyDirs: [])
        #expect(hits == [FolderPackageHit(relPath: "sdk", silent: false, empty: false)])

        // Truncated / malformed buffers fail closed with 255 / false.
        #expect(FolderSoftwarePackages.classifyRaw(Data([1, 2, 3])) == 255)
        #expect(!FolderSoftwarePackages.detectRaw(Data([1, 2])))
        #expect(FolderSoftwarePackages.pathInPrefixCI("Node_Modules/a.js", prefix: "node_modules"))
        #expect(!FolderSoftwarePackages.pathInPrefixCI("node_modules_notes/a.md", prefix: "node_modules"))
        // Empty prefix never matches (matches software_packages.rs::path_in_prefix_ci).
        #expect(!FolderSoftwarePackages.pathInPrefixCI("a/b.txt", prefix: ""))
        #expect(!FolderSoftwarePackages.pathInPrefixCI("", prefix: ""))
        // NFC vs NFD paths must never crash on UTF-8 byte-offset indexing.
        let nfdPrefix = "cafe\u{0301}"
        let nfcRel = "caf\u{00E9}/"
        let nfcSameLen = "caf\u{00E9}x"
        #expect(!FolderSoftwarePackages.pathInPrefixCI(nfcRel, prefix: nfdPrefix))
        #expect(!FolderSoftwarePackages.pathInPrefixCI(nfcSameLen, prefix: nfdPrefix))
        #expect(!FolderSoftwarePackages.pathInPrefixCI("cafe\u{0301}/a.txt", prefix: "caf\u{00E9}"))
        #expect(FolderSoftwarePackages.pathInPrefixCI("cafe\u{0301}/a.txt", prefix: nfdPrefix))
        // Sibling-sort descendant drop ('-' sorts before '/'): sdk/node_modules must drop under sdk.
        #expect(
            FolderSoftwarePackages.mergePackagePrefixesCI(["sdk", "sdk-tools", "sdk/node_modules", "SDK/sub"])
                == ["sdk", "sdk-tools"]
        )
    }

    // MARK: - Setup preview, toggle, serialization defaults, legacy load, recheck failure clearing

    @Test func setupPreviewToggleLegacyDefaultsAndRecheckFailureClearing() async throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("MyWork", isDirectory: true)
        let state = base.appendingPathComponent("state", isDirectory: true)
        let now = Date(timeIntervalSince1970: 1_795_689_610)
        let recent = now.addingTimeInterval(-60)

        try writeText(root, "notes/todo.md", "# todo\n", modified: recent)
        try writeText(root, "app/node_modules/pkg/index.js", "module.exports=1;", modified: recent)
        try writeText(root, "app/__pycache__/m.cpython-312.pyc", "pyc", modified: recent)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("empty_app/node_modules", isDirectory: true),
            withIntermediateDirectories: true
        )

        let engine = FolderSourceEngine(directory: state, reader: FolderSourceMacReader(now: { now }))
        let outcome = await engine.checkAndAddFolder(rawPath: root.path, overlapContext: .init())
        guard case .added(let id) = outcome else {
            Issue.record("expected folder to be added")
            return
        }

        let (prev, _) = try #require(await engine.computePreview(id: id, now: now))
        #expect(prev.totalItems == 1)
        #expect(prev.excludedPackages == ["app/node_modules"])

        var snap = await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: now)
        #expect(snap.folders[0].excludedPackages == ["app/node_modules"])
        #expect(!snap.folders[0].includeSoftwarePackages)
        #expect(!snap.folders[0].softwarePackagesRechecking)

        let rawLedger = try ledgerText(state)
        #expect(!rawLedger.contains("\"includeSoftwarePackages\""))
        #expect(!rawLedger.contains("\"softwareSpanPrefixes\""))
        #expect(!rawLedger.contains("\"excludedSoftwarePackage\""))

        // Toggle ON -> package files enter estimate, excludedPackages clears.
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: true))
        let (prevOn, _) = try #require(await engine.computePreview(id: id, now: now))
        #expect(prevOn.totalItems == 3)
        #expect(prevOn.excludedPackages.isEmpty)

        // Toggle OFF -> rechecking stays true until preview completes.
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: false))
        snap = await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: now)
        #expect(snap.folders[0].softwarePackagesRechecking)
        let (prevOff, _) = try #require(await engine.computePreview(id: id, now: now))
        #expect(prevOff.excludedPackages == ["app/node_modules"])
        snap = await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: now)
        #expect(!snap.folders[0].softwarePackagesRechecking)

        // Failed preview clears softwarePackagesRechecking so it never strands true.
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: true))
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: false))
        try FileManager.default.removeItem(at: root)
        let (prevFail, _) = try #require(await engine.computePreview(id: id, now: now))
        #expect(prevFail.scanFailed)
        snap = await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: now)
        #expect(!snap.folders[0].softwarePackagesRechecking)

        // Pre-change ledger.json without new fields decodes cleanly with default false.
        let legacyState = base.appendingPathComponent("legacy-state", isDirectory: true)
        let legacyRoot = base.appendingPathComponent("LegacyFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyState, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: legacyRoot, withIntermediateDirectories: true)
        let legacyJSON = """
        {
          "v": 1,
          "folders": [{
            "id": "legacy-12345678",
            "path": "\(FolderSourceClassify.canonicalPath(legacyRoot.path))",
            "name": "LegacyFolder",
            "mode": "on",
            "returning": true,
            "kinds": { "notes": true, "documents": true, "transcripts": true, "screenshots": true, "photos": true, "other": true },
            "files": {
              "notes/a.md": {
                "relPath": "notes/a.md",
                "device": 1,
                "inode": 1,
                "sizeBytes": 5,
                "modifiedMs": 1000,
                "fileExtension": "md",
                "kind": "notes",
                "delivery": "content",
                "deliveredToJournal": true,
                "excludedBeforeSpan": false
              }
            },
            "pending": []
          }]
        }
        """
        try Data(legacyJSON.utf8).write(to: legacyState.appendingPathComponent("ledger.json"))
        let legacyEngine = FolderSourceEngine(directory: legacyState, reader: FolderSourceMacReader(now: { now }))
        let legacySnap = await legacyEngine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: now)
        #expect(legacySnap.folders.count == 1)
        #expect(!legacySnap.folders[0].includeSoftwarePackages)
        #expect(legacySnap.folders[0].excludedPackages.isEmpty)
    }

    // MARK: - Upgrade zero-"removed" for both phases + GC twins

    @Test func upgradeZeroRemovedBothPhasesAndGCTwins() async throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("UpgradeProj", isDirectory: true)
        let state = base.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        let now = Date(timeIntervalSince1970: 1_795_689_610)
        let t = now.addingTimeInterval(-600)
        let tMs = Int64(t.timeIntervalSince1970 * 1000)

        // Phase-A board core (boards.txt + platform.txt markers)
        try writeText(root, "hardware/vendor/board-a/boards.txt", "b", modified: t)
        try writeText(root, "hardware/vendor/board-a/platform.txt", "p", modified: t)
        try writeText(root, "hardware/vendor/board-a/cores/a.c", "c", modified: t)
        try writeText(root, "hardware/vendor/board-a/variants/b.h", "h", modified: t)

        // Phase-B-only board core (cores/ + variants/, >= 30 files, no markers)
        for i in 0..<16 {
            try writeText(root, String(format: "hardware/vendor/board-b/cores/c%02d.c", i), "int x;", modified: t)
            try writeText(root, String(format: "hardware/vendor/board-b/variants/v%02d.h", i), "int y;", modified: t)
        }

        try writeText(root, "sketch/my-note.md", "# my note\n", modified: t)

        let canonicalRoot = FolderSourceClassify.canonicalPath(root.path)
        let seedJSON = """
        {
          "v": 1,
          "folders": [{
            "id": "upgrade-12345678",
            "path": "\(canonicalRoot)",
            "name": "UpgradeProj",
            "mode": "on",
            "returning": true,
            "kinds": { "notes": true, "documents": true, "transcripts": true, "screenshots": true, "photos": true, "other": true },
            "files": {
              "hardware/vendor/board-a/cores/a.c": {
                "relPath": "hardware/vendor/board-a/cores/a.c",
                "device": 1, "inode": 10, "sizeBytes": 1, "modifiedMs": \(tMs),
                "fileExtension": "c", "kind": "other", "delivery": "metadataOnly",
                "deliveredToJournal": true, "excludedBeforeSpan": false
              },
              "hardware/vendor/board-b/cores/c00.c": {
                "relPath": "hardware/vendor/board-b/cores/c00.c",
                "device": 1, "inode": 11, "sizeBytes": 6, "modifiedMs": \(tMs),
                "fileExtension": "c", "kind": "other", "delivery": "metadataOnly",
                "deliveredToJournal": true, "excludedBeforeSpan": false
              },
              "sketch/my-note.md": {
                "relPath": "sketch/my-note.md",
                "device": 1, "inode": 12, "sizeBytes": 10, "modifiedMs": \(tMs),
                "fileExtension": "md", "kind": "notes", "delivery": "content",
                "deliveredToJournal": true, "excludedBeforeSpan": false
              },
              "sketch/deleted.md": {
                "relPath": "sketch/deleted.md",
                "device": 1, "inode": 13, "sizeBytes": 10, "modifiedMs": \(tMs),
                "fileExtension": "md", "kind": "notes", "delivery": "content",
                "deliveredToJournal": true, "excludedBeforeSpan": false
              }
            },
            "pending": [
              {
                "id": "ev-a", "relPath": "hardware/vendor/board-a/cores/a.c", "verb": "edited",
                "kind": "other", "delivery": "metadataOnly", "eventMs": \(tMs), "observedMs": \(tMs),
                "atRFC3339": "2026-11-26T00:00:00Z", "observedRFC3339": "2026-11-26T00:00:00Z",
                "window": { "day": "2026-11-26", "segment": "0000" }, "windowEndMs": \(tMs + 300_000),
                "isRevision": false, "backfill": false, "isFallbackDetailsOnly": false, "tries": 0
              },
              {
                "id": "ev-b", "relPath": "hardware/vendor/board-b/cores/c00.c", "verb": "edited",
                "kind": "other", "delivery": "metadataOnly", "eventMs": \(tMs), "observedMs": \(tMs),
                "atRFC3339": "2026-11-26T00:00:00Z", "observedRFC3339": "2026-11-26T00:00:00Z",
                "window": { "day": "2026-11-26", "segment": "0000" }, "windowEndMs": \(tMs + 300_000),
                "isRevision": false, "backfill": false, "isFallbackDetailsOnly": false, "tries": 0
              }
            ]
          }]
        }
        """
        try Data(seedJSON.utf8).write(to: state.appendingPathComponent("ledger.json"))

        let engine = FolderSourceEngine(directory: state, reader: FolderSourceMacReader(now: { now }))
        _ = await engine.scanAll(now: now)

        let uploads = await drainDeliveries(engine, now: now.addingTimeInterval(600))
        let removedPaths = uploads.flatMap(\.items).filter { $0.verb == .removed }.map(\.path)
        #expect(removedPaths == ["sketch/deleted.md"])
        #expect(!uploads.flatMap(\.items).contains { $0.path.hasPrefix("hardware/vendor/") })

        let snap = await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: now)
        #expect(snap.folders[0].excludedPackages == ["hardware/vendor/board-a", "hardware/vendor/board-b"])

        // GC negative twin: unreadable parent dir (`chmod 000`) preserves retired records.
        let hardwareDir = root.appendingPathComponent("hardware", isDirectory: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: hardwareDir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hardwareDir.path) }
        _ = await engine.scanAll(now: now.addingTimeInterval(610))
        let midLedger = try ledgerText(state).replacingOccurrences(of: "\\/", with: "/")
        #expect(midLedger.contains("hardware/vendor/board-a/cores/a.c"))
        #expect(midLedger.contains("hardware/vendor/board-b/cores/c00.c"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hardwareDir.path)

        // GC positive twin: delete both packages on disk while OFF -> zero removed, records reclaimed.
        try FileManager.default.removeItem(at: root.appendingPathComponent("hardware/vendor/board-a"))
        try FileManager.default.removeItem(at: root.appendingPathComponent("hardware/vendor/board-b"))
        _ = await engine.scanAll(now: now.addingTimeInterval(620))
        let afterGC = await drainDeliveries(engine, now: now.addingTimeInterval(1_220))
        #expect(afterGC.isEmpty)
        let afterLedger = try ledgerText(state).replacingOccurrences(of: "\\/", with: "/")
        #expect(!afterLedger.contains("hardware/vendor/board-a/cores/a.c"))
        #expect(!afterLedger.contains("hardware/vendor/board-b/cores/c00.c"))
    }

    // MARK: - ON -> OFF -> ON zero duplicates, note diff, revision cancel, returning confirm

    private final class TestClock: @unchecked Sendable {
        private let lock = NSLock()
        private var current: Date
        init(_ initial: Date) { self.current = initial }
        var now: Date { lock.withLock { current } }
        func advance(by seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
    }

    private final class SignalBox: @unchecked Sendable {
        private let sem = DispatchSemaphore(value: 0)
        func signal() { sem.signal() }
        func waitBlocking() { sem.wait() }
        func waitAsync() async {
            await withCheckedContinuation { cont in
                DispatchQueue.global().async {
                    self.sem.wait()
                    cont.resume()
                }
            }
        }
    }

    @Test func onOffOnZeroDuplicatesNoteDiffRevisionCancelAndReturningConfirm() async throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("RoundTrip", isDirectory: true)
        let state = base.appendingPathComponent("state", isDirectory: true)
        let clock = TestClock(Date(timeIntervalSince1970: 1_795_689_610))
        let t0 = clock.now.addingTimeInterval(-600)

        try writeText(root, "pkg/boards.txt", "b", modified: t0)
        try writeText(root, "pkg/platform.txt", "p", modified: t0)
        try writeText(root, "pkg/cores/a.c", "v1", modified: t0)
        try writeText(root, "pkg/variants/b.h", "h", modified: t0)
        try writeText(root, "pkg/readme.md", "line1\n", modified: t0)
        try writeText(root, "pkg/guide.pdf", "%PDF-1.4 v1", modified: t0)

        let engine = FolderSourceEngine(directory: state, reader: FolderSourceMacReader(now: { clock.now }))
        guard case .added(let id) = await engine.checkAndAddFolder(rawPath: root.path, overlapContext: .init()) else {
            Issue.record("add failed")
            return
        }
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: true))
        #expect(await engine.selectSpan(id: id, span: .allOfIt))
        #expect(await engine.confirmFolder(id: id, now: clock.now))

        clock.advance(by: 600)
        _ = await drainDeliveries(engine, now: clock.now)

        // Edit details-only file + arm 1-hour revision on guide.pdf.
        let t2 = clock.now.addingTimeInterval(-10)
        try writeText(root, "pkg/cores/a.c", "v2-edited", modified: t2)
        try writeText(root, "pkg/guide.pdf", "%PDF-1.4 v2-rev", modified: t2)
        _ = await engine.scanAll(now: clock.now)
        clock.advance(by: 600)
        _ = await drainDeliveries(engine, now: clock.now)

        // Turn OFF -> scan -> zero removed, revision cancelled even after > 1 hour.
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: false))
        _ = await engine.scanAll(now: clock.now)
        #expect(await drainDeliveries(engine, now: clock.now.addingTimeInterval(600)).isEmpty)

        clock.advance(by: 5_400)
        _ = await engine.scanAll(now: clock.now)
        #expect(await drainDeliveries(engine, now: clock.now.addingTimeInterval(600)).isEmpty)

        // Edit pkg/readme.md while OFF, leave pkg/cores/a.c unchanged.
        try writeText(root, "pkg/readme.md", "line1\nline2\n", modified: clock.now.addingTimeInterval(-10))
        _ = await engine.scanAll(now: clock.now)
        #expect(await drainDeliveries(engine, now: clock.now.addingTimeInterval(600)).isEmpty)

        // Turn ON -> scan -> zero duplicate for pkg/cores/a.c, net edit for pkg/readme.md.
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: true))
        _ = await engine.scanAll(now: clock.now)
        clock.advance(by: 600)
        let afterOn = await drainDeliveries(engine, now: clock.now)
        let items = afterOn.flatMap(\.items)
        #expect(!items.contains { $0.path == "pkg/cores/a.c" })
        let readmeEv = try #require(items.first { $0.path == "pkg/readme.md" })
        #expect(readmeEv.verb == .edited)

        // Returning setup with switch ON skips already-delivered files and clears retired flag.
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: false))
        _ = await engine.scanAll(now: clock.now)
        #expect(await engine.turnOffFolder(id: id))
        #expect(await engine.turnOnFolder(id: id))
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: true))
        #expect(await engine.selectSpan(id: id, span: .allOfIt))
        let (retPrev, _) = try #require(await engine.computePreview(id: id, now: clock.now))
        #expect(retPrev.totalItems == 0)
        #expect(await engine.confirmFolder(id: id, now: clock.now))
        #expect(await drainDeliveries(engine, now: clock.now.addingTimeInterval(600)).isEmpty)

        clock.advance(by: 20)
        try writeText(root, "pkg/cores/a.c", "v3-after-return", modified: clock.now.addingTimeInterval(-5))
        _ = await engine.scanAll(now: clock.now)
        let afterReturnEdit = await drainDeliveries(engine, now: clock.now.addingTimeInterval(600))
        #expect(afterReturnEdit.flatMap(\.items).contains { $0.path == "pkg/cores/a.c" })
    }

    // MARK: - OFF -> ON span, kinds, arrival dating, unsettled retention, paused parity, late package

    @Test func offToOnSpanKindsArrivalUnsettledPausedAndLatePackage() async throws {
        let day: TimeInterval = 86_400
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("SpanProj", isDirectory: true)
        let state = base.appendingPathComponent("state", isDirectory: true)
        let now = Date(timeIntervalSince1970: 1_795_689_610)
        let oldDate = now.addingTimeInterval(-60 * day)
        let recentDate = now.addingTimeInterval(-5 * day)

        try writeText(root, "owner.md", "# owner\n", modified: recentDate)
        try writeText(root, "pkg/boards.txt", "b", modified: recentDate)
        try writeText(root, "pkg/platform.txt", "p", modified: recentDate)
        try writeText(root, "pkg/cores/a.c", "c", modified: recentDate)
        try writeText(root, "pkg/variants/b.h", "h", modified: recentDate)
        try writeText(root, "pkg/old.md", "# old\n", modified: oldDate)
        try writeText(root, "pkg/recent.md", "# recent\n", modified: recentDate)
        try writeText(root, "pkg/doc.pdf", "%PDF-1.4", modified: recentDate)
        try writeText(root, "pkg/fresh.md", "# unsettled\n", modified: now.addingTimeInterval(-0.5))
        try writeText(root, "sibling/s.md", "# sib\n", modified: recentDate)

        let engine = FolderSourceEngine(directory: state, reader: FolderSourceMacReader(now: { now }))
        guard case .added(let id) = await engine.checkAndAddFolder(rawPath: root.path, overlapContext: .init()) else {
            Issue.record("add failed")
            return
        }
        _ = await engine.updateKinds(id: id, kinds: FolderKinds(
            notes: true, documents: false, transcripts: false, screenshots: false, photos: false, other: true
        ))
        #expect(await engine.selectSpan(id: id, span: .last30Days))
        #expect(await engine.confirmFolder(id: id, now: now))
        _ = await drainDeliveries(engine, now: now.addingTimeInterval(600))

        // Unrelated sibling unreadable + old file copied outside + flip ON.
        let siblingDir = root.appendingPathComponent("sibling", isDirectory: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: siblingDir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: siblingDir.path) }
        try writeText(root, "copied_in.md", "# copied\n", modified: oldDate)

        #expect(await engine.setIncludeSoftwarePackages(id: id, on: true))
        _ = await engine.scanAll(now: now)

        // While pkg/fresh.md is still unsettled (and sibling is unreadable -> walk.complete == false),
        // "pkg" MUST remain in both softwareSpanPrefixes and inventory.skipped in ledger.json.
        let ledgerUnsettledIncomplete = try decodeLedger(state)
        let folderUnsettled1 = try #require((ledgerUnsettledIncomplete["folders"] as? [[String: Any]])?.first)
        let spanUnsettled1 = (folderUnsettled1["softwareSpanPrefixes"] as? [String]) ?? []
        let invUnsettled1 = folderUnsettled1["inventory"] as? [String: Any]
        let skippedUnsettled1 = Set((invUnsettled1?["skipped"] as? [String]) ?? [])
        #expect(spanUnsettled1.contains("pkg"))
        #expect(skippedUnsettled1.contains("pkg"))

        let firstBatch = (await drainDeliveries(engine, now: now.addingTimeInterval(600))).flatMap(\.items)
        #expect(!firstBatch.contains { $0.path == "pkg/old.md" })
        let docEv = try #require(firstBatch.first { $0.path == "pkg/doc.pdf" })
        #expect(!docEv.carriesContent)
        let recentEv = try #require(firstBatch.first { $0.path == "pkg/recent.md" })
        #expect(recentEv.alreadyThere == true)
        #expect(recentEv.at == recentEv.modifiedAt)
        let outsideEv = try #require(firstBatch.first { $0.path == "copied_in.md" })
        #expect(outsideEv.alreadyThere == false)
        #expect(outsideEv.at == outsideEv.observedAt)
        #expect(outsideEv.at != outsideEv.modifiedAt)

        // Advance past settle delay -> pkg/fresh.md settles with alreadyThere == true, and pkg clears
        // despite unrelated unreadable sibling.
        let settledNow = now.addingTimeInterval(5)
        _ = await engine.scanAll(now: settledNow)
        let secondBatch = (await drainDeliveries(engine, now: settledNow.addingTimeInterval(600))).flatMap(\.items)
        let freshEv = try #require(secondBatch.first { $0.path == "pkg/fresh.md" })
        #expect(freshEv.alreadyThere == true)
        let ledgerAfterSettle = try ledgerText(state)
        #expect(!ledgerAfterSettle.contains("\"softwareSpanPrefixes\""))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: siblingDir.path)

        // Paused parity: flipping OFF runs local scan/retirement with 0 uploads;
        // flipping ON while paused also honors spanFromMs + alreadyThere == true + unsettled
        // retention under walk.complete == true, with 0 deliveries until resumed!
        #expect(await engine.pauseFolder(id: id))
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: false))
        _ = await engine.scanAll(now: settledNow.addingTimeInterval(10))
        let pausedSnap = await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: settledNow)
        #expect(pausedSnap.folders[0].excludedPackages.contains("pkg"))
        #expect(await engine.nextDelivery(now: settledNow.addingTimeInterval(600), ownerPaused: false) == nil)

        let pausedOnNow = settledNow.addingTimeInterval(12)
        try writeText(root, "pkg/paused_old.md", "# paused old\n", modified: oldDate)
        try writeText(root, "pkg/paused_recent.md", "# paused recent\n", modified: recentDate)
        try writeText(root, "pkg/paused_fresh.md", "# paused fresh\n", modified: pausedOnNow)
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: true))
        _ = await engine.scanAll(now: pausedOnNow)

        // Under walk.complete == true, unsettled pkg/paused_fresh.md MUST still retain "pkg" in
        // both softwareSpanPrefixes and inventory.skipped, with zero deliveries while paused.
        let ledgerUnsettledComplete = try decodeLedger(state)
        let folderUnsettled2 = try #require((ledgerUnsettledComplete["folders"] as? [[String: Any]])?.first)
        let spanUnsettled2 = (folderUnsettled2["softwareSpanPrefixes"] as? [String]) ?? []
        let invUnsettled2 = folderUnsettled2["inventory"] as? [String: Any]
        let skippedUnsettled2 = Set((invUnsettled2?["skipped"] as? [String]) ?? [])
        #expect(spanUnsettled2.contains("pkg"))
        #expect(skippedUnsettled2.contains("pkg"))
        #expect(await engine.nextDelivery(now: pausedOnNow.addingTimeInterval(600), ownerPaused: false) == nil)

        // Settle while paused, then flip OFF again before resuming? No: resume to verify queued events.
        let pausedSettledNow = pausedOnNow.addingTimeInterval(5)
        _ = await engine.scanAll(now: pausedSettledNow)
        #expect(await engine.nextDelivery(now: pausedSettledNow.addingTimeInterval(600), ownerPaused: false) == nil)
        let ledgerAfterPausedSettle = try ledgerText(state)
        #expect(!ledgerAfterPausedSettle.contains("\"softwareSpanPrefixes\""))

        #expect(await engine.resumeFolder(id: id))
        let resumedUploads = (await drainDeliveries(engine, now: pausedSettledNow.addingTimeInterval(600))).flatMap(\.items)
        #expect(!resumedUploads.contains { $0.path == "pkg/paused_old.md" })
        let pausedRecentEv = try #require(resumedUploads.first { $0.path == "pkg/paused_recent.md" })
        #expect(pausedRecentEv.alreadyThere == true)
        let pausedFreshEv = try #require(resumedUploads.first { $0.path == "pkg/paused_fresh.md" })
        #expect(pausedFreshEv.alreadyThere == true)

        // Late package landing while active & OFF is excluded silently with no attention badge.
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: false))
        _ = await engine.scanAll(now: pausedSettledNow.addingTimeInterval(10))
        try writeText(root, "late/node_modules/a.js", "export {};", modified: pausedSettledNow.addingTimeInterval(-5))
        _ = await engine.scanAll(now: pausedSettledNow.addingTimeInterval(15))
        let lateSnap = await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: pausedSettledNow)
        #expect(lateSnap.folders[0].excludedPackages.contains("late/node_modules"))
        #expect(lateSnap.folders[0].attention == nil)
        let lateUploads = (await drainDeliveries(engine, now: pausedSettledNow.addingTimeInterval(620))).flatMap(\.items)
        #expect(!lateUploads.contains { $0.path.hasPrefix("late/node_modules/") })
    }

    // MARK: - Stage 1-3 zero Glow markCache probes on Tier-2 SDK + negative twin

    private final class ProbeRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var paths: [String] = []
        func record(_ path: String) { lock.withLock { paths.append(path) } }
        func takeAll() -> [String] { lock.withLock { defer { paths.removeAll() }; return paths } }
    }

    @Test func stage1To3ZeroMarkCacheProbesOnTier2SDKWithNegativeTwin() throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("SdkProj", isDirectory: true)
        let now = Date(timeIntervalSince1970: 1_795_689_610)
        let t = now.addingTimeInterval(-60)

        for i in 0..<12 {
            try writeText(root, String(format: "sdk/bin/tool%02d", i), "bin", modified: t)
            try writeText(root, String(format: "sdk/lib/lib%02d.a", i), "lib", modified: t)
            try writeText(root, String(format: "sdk/include/h%02d.h", i), "#pragma once", modified: t)
        }
        try writeFile(root, "sdk/include/diagram.png", data: Self.minimalPNG, modified: t)

        let privacy = GlowPrivacy(file: base.appendingPathComponent("exclusions.json"), now: now)
        try privacy.begin(now.addingTimeInterval(-3_600))
        try privacy.end(now.addingTimeInterval(3_600))
        let recorder = ProbeRecorder()
        let markCache = ScreenshotMarkCache(probe: { path in
            recorder.record(path)
            return ScreenshotMarkCache.ProbeResult(marked: false, spotlightDate: nil)
        })
        let reader = FolderSourceMacReader(glowPrivacy: privacy, markCache: markCache, now: { now })

        // OFF: zero files inside sdk reach Stage 3 markCache.
        let walkOff: FolderWalkResult = reader.walk(rootPath: root.path, bookmark: nil, includeSoftwarePackages: false)
        #expect(walkOff.status == .ok)
        #expect(walkOff.excludedPackages == ["sdk"])
        #expect(walkOff.files.isEmpty)
        let probesOff = recorder.takeAll()
        #expect(probesOff.isEmpty, "OFF walk must run zero markCache probes on Tier-2 sdk")

        // Negative twin 1: outside PNG IS probed while sdk PNG stays at 0 probes.
        try writeFile(root, "owner.png", data: Self.minimalPNG, modified: t)
        let walkTwin: FolderWalkResult = reader.walk(rootPath: root.path, bookmark: nil, includeSoftwarePackages: false)
        #expect(walkTwin.files.map(\.relativePath) == ["owner.png"])
        let probesTwin = recorder.takeAll()
        #expect(probesTwin.contains { $0.hasSuffix("/owner.png") })
        #expect(!probesTwin.contains { $0.contains("/sdk/") })

        // Negative twin 2: toggle ON probes sdk/include/diagram.png.
        let walkOn: FolderWalkResult = reader.walk(rootPath: root.path, bookmark: nil, includeSoftwarePackages: true)
        #expect(walkOn.files.contains { $0.relativePath == "sdk/include/diagram.png" })
        let probesOn = recorder.takeAll()
        #expect(probesOn.contains { $0.hasSuffix("/sdk/include/diagram.png") })

        // Real walker per-entry lstat EACCES inside a non-searchable readable candidate dir (`chmod 0400`):
        // readdir succeeds, lstat fails -> dir is NOT classified/excluded, complete == false,
        // dir recorded in unreachablePrefixes, and zero removals on tracked files.
        let nmDir = root.appendingPathComponent("node_modules", isDirectory: true)
        try writeText(root, "node_modules/a.js", "export {};", modified: t)
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: nmDir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: nmDir.path) }
        if geteuid() != 0 {
            let walkEacces = reader.walk(rootPath: root.path, bookmark: nil, includeSoftwarePackages: false)
            #expect(walkEacces.status == .ok)
            #expect(!walkEacces.complete)
            #expect(walkEacces.unreachablePrefixes.contains("node_modules"))
            #expect(!walkEacces.excludedPackages.contains("node_modules"))
        }
    }

    // MARK: - Off-actor walk race, fail-closed unreadable, and photo sync toggle races

    private final class ControlledReader: FolderSystemReading, @unchecked Sendable {
        private let lock = NSLock()
        private let inner: FolderSourceMacReader
        var failWalkUnreadable = false
        var onWalkStart: (@Sendable (Bool) -> Void)?
        var gateOnIncludeTrue: SignalBox?
        var gateEntered: SignalBox?
        var inspectHeaderCount = 0
        var failHeaderPaths: Set<String> = []
        var placeholderRelPaths: Set<String> = []
        var extraDeferredPaths: Set<String> = []
        var extraUnreachablePrefixes: [String] = []
        private var releasedPathsStorage: [String] = []
        var releasedCloudPaths: [String] { lock.withLock { releasedPathsStorage } }

        init(now: @escaping @Sendable () -> Date) {
            self.inner = FolderSourceMacReader(now: now)
        }

        func homePath() -> String { inner.homePath() }
        func checkFolderAccess(path: String) -> FolderWalkResult.RootStatus { inner.checkFolderAccess(path: path) }
        func isThirdPartyStoragePath(_ path: String) -> Bool { false }
        func walk(rootPath: String, bookmark: Data?) -> FolderWalkResult {
            walk(rootPath: rootPath, bookmark: bookmark, includeSoftwarePackages: false)
        }
        func walk(rootPath: String, bookmark: Data?, includeSoftwarePackages: Bool) -> FolderWalkResult {
            let (shouldFail, hook, gate, entered, placeholders, extraDeferred, extraUnreachable) = lock.withLock {
                (
                    failWalkUnreadable,
                    onWalkStart,
                    gateOnIncludeTrue,
                    gateEntered,
                    placeholderRelPaths,
                    extraDeferredPaths,
                    extraUnreachablePrefixes
                )
            }
            hook?(includeSoftwarePackages)
            if includeSoftwarePackages, let gate {
                entered?.signal()
                gate.waitBlocking()
            }
            if shouldFail {
                return FolderWalkResult(status: .unreadable, complete: false)
            }
            var res = inner.walk(rootPath: rootPath, bookmark: bookmark, includeSoftwarePackages: includeSoftwarePackages)
            if !extraUnreachable.isEmpty {
                res.files.removeAll { FolderSoftwarePackages.pathUnderPrefixesCI($0.relativePath, prefixes: extraUnreachable) }
                res.excludedPackages.removeAll { prefix in
                    extraUnreachable.contains { FolderSoftwarePackages.prefixesOverlapCI(prefix, $0) }
                }
                res.silentExcludedPackages.removeAll { prefix in
                    extraUnreachable.contains { FolderSoftwarePackages.prefixesOverlapCI(prefix, $0) }
                }
                res.unreachablePrefixes.append(contentsOf: extraUnreachable)
                res.complete = false
            }
            if !placeholders.isEmpty {
                for i in res.files.indices where placeholders.contains(res.files[i].relativePath) {
                    res.files[i].isPlaceholder = true
                }
            }
            if !extraDeferred.isEmpty {
                res.deferredPaths.formUnion(extraDeferred)
            }
            return res
        }
        func releaseCloudDownload(path: String, rootPath: String, bookmark: Data?, sizeBytes: Int64, modifiedMs: Int64) {
            lock.withLock { releasedPathsStorage.append(path) }
        }
        func readMetadata(path: String, canonicalRoot: String, isImage: Bool) -> (isScreenshot: Bool, platform: FolderPlatformMetadata?) {
            inner.readMetadata(path: path, canonicalRoot: canonicalRoot, isImage: isImage)
        }
        func readAndHash(path: String, canonicalRoot: String, expectedDevice: UInt64?, expectedInode: UInt64?, maxInlineBytes: Int?) -> FolderFileReadResult? {
            inner.readAndHash(path: path, canonicalRoot: canonicalRoot, expectedDevice: expectedDevice, expectedInode: expectedInode, maxInlineBytes: maxInlineBytes)
        }
        func stageFile(sourcePath: String, canonicalRoot: String, destinationURL: URL, expectedSHA256: String?, imageConversion: FolderImageConversion, maxImagePixels: Int64, maxBytes: Int64) -> FolderStagedFileResult {
            inner.stageFile(sourcePath: sourcePath, canonicalRoot: canonicalRoot, destinationURL: destinationURL, expectedSHA256: expectedSHA256, imageConversion: imageConversion, maxImagePixels: maxImagePixels, maxBytes: maxBytes)
        }
        func inspectPhotoHeader(
            path: String,
            sidecarPath: String?,
            sidecarState: PhotoSidecarPairingState,
            rootPath: String,
            bookmark: Data?
        ) -> (outcome: FolderPhotoEdgeMetadataResult, bytesRead: UInt64) {
            let fail = lock.withLock { () -> Bool in
                inspectHeaderCount += 1
                return failHeaderPaths.contains { path.hasSuffix("/" + $0) }
            }
            if fail { return (.unavailable, 0) }
            return inner.inspectPhotoHeader(
                path: path,
                sidecarPath: sidecarPath,
                sidecarState: sidecarState,
                rootPath: rootPath,
                bookmark: bookmark
            )
        }
    }

    @Test func offActorFolderWalkToggleRaceAndFailClosedUnreadable() async throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("RaceProj", isDirectory: true)
        let state = base.appendingPathComponent("state", isDirectory: true)
        let now = Date(timeIntervalSince1970: 1_795_689_610)
        let t = now.addingTimeInterval(-60)

        try writeText(root, "owner.md", "# owner\n", modified: t)
        try writeText(root, "pkg/boards.txt", "b", modified: t)
        try writeText(root, "pkg/platform.txt", "p", modified: t)
        try writeText(root, "pkg/cores/a.c", "c", modified: t)
        try writeText(root, "pkg/variants/b.h", "h", modified: t)

        let reader = ControlledReader(now: { now })
        let engine = FolderSourceEngine(directory: state, reader: reader)
        guard case .added(let id) = await engine.checkAndAddFolder(rawPath: root.path, overlapContext: .init()) else {
            Issue.record("add failed")
            return
        }
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: true))
        #expect(await engine.confirmFolder(id: id, now: now))
        _ = await drainDeliveries(engine, now: now.addingTimeInterval(600))

        // Add new file inside pkg/, start off-actor scan while ON, flip OFF mid-walk ->
        // stale ON walk is discarded (0 new pkg files ingested, softwarePackagesRechecking stays true).
        try writeText(root, "pkg/cores/new.c", "new", modified: t)
        let entered = SignalBox()
        let gate = SignalBox()
        reader.gateEntered = entered
        reader.gateOnIncludeTrue = gate

        let staleScan = Task { await engine.scanFolder(id: id, now: now.addingTimeInterval(10)) }
        await entered.waitAsync()
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: false))
        reader.gateOnIncludeTrue = nil
        gate.signal()
        _ = await staleScan.value

        var snap = await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: now)
        #expect(snap.folders[0].softwarePackagesRechecking)
        let staleUploads = (await drainDeliveries(engine, now: now.addingTimeInterval(620))).flatMap(\.items)
        #expect(!staleUploads.contains { $0.path == "pkg/cores/new.c" })

        // Fresh OFF walk completes and clears rechecking.
        _ = await engine.scanFolder(id: id, now: now.addingTimeInterval(20))
        snap = await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: now)
        #expect(!snap.folders[0].softwarePackagesRechecking)
        #expect(snap.folders[0].excludedPackages == ["pkg"])

        // Fail-closed unreadable walk sets attention = .unreadable and emits zero removals.
        reader.failWalkUnreadable = true
        _ = await engine.scanFolder(id: id, now: now.addingTimeInterval(30))
        snap = await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: now)
        #expect(snap.folders[0].attention == .unreadable)
        #expect(await drainDeliveries(engine, now: now.addingTimeInterval(660)).isEmpty)
    }

    private final class PhotoStubTransport: FolderSourceTransport, @unchecked Sendable {
        private let lock = NSLock()
        var historyOptedIn = false
        var statusSubstate = "steady"
        var scanStarts: [FolderPhotoScanStartRequest] = []
        var scanBatches: [FolderPhotoScanBatchRequest] = []
        var scanChanges: [FolderPhotoScanChangesRequest] = []
        var deliveredSegments: [FolderSegmentUpload] = []
        var onSendSegment: (@Sendable (FolderSegmentUpload) async -> Void)?

        private func makeStatus(folderID: String) -> PhotoCollectionStatus {
            let est = PhotoCollectionHistoryEstimate(
                covered: historyOptedIn,
                days: 1,
                deltaDays: 1,
                deltaPhotos: 1,
                deltaSegments: 1,
                deltaThoughts: 1,
                photos: 1,
                segments: 1,
                thoughts: 1
            )
            return PhotoCollectionStatus(
                collection: .folder(deviceCID: "dev-mac", folderID: folderID),
                state: "on",
                substate: statusSubstate,
                upgradeState: .sharedPhotoPathActive,
                counts: PhotoCollectionCounts(scannedTotal: 1, available: 1),
                historyEstimates: ["30d": est]
            )
        }

        func capabilities(serverURL: String) async throws -> [String] { ["folder", "folder_photos_v2"] }
        func fetchFacets(serverURL: String) async throws -> [FolderFacet] { [] }
        func fetchSupported(serverURL: String) async throws -> FolderSupportedList { .defaults }
        func fetchEstimate(serverURL: String, request: FolderEstimateRequest) async throws -> FolderBackfillEstimate { FolderBackfillEstimate() }
        func sendSegment(_ upload: FolderSegmentUpload, reader: any FolderSystemReading, supported: FolderSupportedList, serverURL: String, isCurrent: @Sendable () async -> Bool) async -> FolderDeliveryAnswer {
            let hook = lock.withLock { () -> (@Sendable (FolderSegmentUpload) async -> Void)? in
                let h = onSendSegment
                onSendSegment = nil
                return h
            }
            if let hook { await hook(upload) }
            guard await isCurrent() else { return .retry }
            lock.withLock { deliveredSegments.append(upload) }
            return .delivered()
        }
        func postFolderPhotoScanStart(_ request: FolderPhotoScanStartRequest, serverURL: String) async -> FolderPhotoHTTPResult<FolderPhotoScanStartResponse> {
            lock.withLock { scanStarts.append(request) }
            return .ok(FolderPhotoScanStartResponse(ok: true, collection: .folder(deviceCID: "dev-mac", folderID: request.folderID)))
        }
        func postFolderPhotoScanBatch(_ request: FolderPhotoScanBatchRequest, serverURL: String) async -> FolderPhotoHTTPResult<FolderPhotoScanBatchResponse> {
            lock.withLock { scanBatches.append(request) }
            return .ok(FolderPhotoScanBatchResponse(ok: true, accepted: request.candidates.count))
        }
        func postFolderPhotoScanFinish(_ request: FolderPhotoScanFinishRequest, serverURL: String) async -> FolderPhotoHTTPResult<FolderPhotoScanFinishResponse> {
            let st = lock.withLock { makeStatus(folderID: request.folderID) }
            return .ok(FolderPhotoScanFinishResponse(ok: true, selectionRevision: "rev-1", status: st))
        }
        func postFolderPhotoScanChanges(_ request: FolderPhotoScanChangesRequest, serverURL: String) async -> FolderPhotoHTTPResult<FolderPhotoScanChangesResponse> {
            let st = lock.withLock { () -> PhotoCollectionStatus in
                scanChanges.append(request)
                return makeStatus(folderID: request.folderID)
            }
            return .ok(FolderPhotoScanChangesResponse(ok: true, selectionRevision: "rev-2", status: st))
        }
        func postFolderPhotoConfigure(_ request: FolderPhotoConfigureRequest, serverURL: String) async -> FolderPhotoHTTPResult<PhotoCollectionStatus> {
            let st = lock.withLock { makeStatus(folderID: request.folderID) }
            return .ok(st)
        }
        func fetchFolderPhotoStatus(folderID: String, serverURL: String) async -> FolderPhotoHTTPResult<FolderPhotoStatusResponse> {
            let st = lock.withLock { makeStatus(folderID: folderID) }
            return .ok(FolderPhotoStatusResponse(ok: true, status: st))
        }
        func fetchFolderPhotoWanted(folderID: String, limit: Int, serverURL: String) async -> FolderPhotoHTTPResult<FolderPhotoWantedResponse> {
            .ok(FolderPhotoWantedResponse(collection: .folder(deviceCID: "dev-mac", folderID: folderID), wanted: []))
        }
        func postFolderPhotoNonCopy(_ request: PhotoNonCopyReport, serverURL: String) async -> FolderPhotoHTTPResult<FolderPhotoNonCopyResponse> {
            .ok(FolderPhotoNonCopyResponse(ok: true, status: request.status.rawValue, candidateID: request.candidateID, wantedRevision: request.wantedRevision))
        }
        func uploadFolderPhotoPixels(filename: String, bytes: Data, metaPhoto: MetaPhotoUpload, capturedAt: String?, serverURL: String, isCurrent: @Sendable () async -> Bool) async -> FolderPhotoPixelUploadResult {
            .ack(PhotoPixelReceiptAck(
                collection: metaPhoto.collection,
                candidateID: metaPhoto.assetID,
                wantedRevision: metaPhoto.wantedRevision,
                clientClass: .delivered,
                receiptID: "rcpt-mac-1"
            ))
        }
    }

    @Test @MainActor func photoPathOffToOnNoneAnd30dAndConcurrentToggleRace() async throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("PhotoProj", isDirectory: true)
        let state = base.appendingPathComponent("state", isDirectory: true)
        let now = Date(timeIntervalSince1970: 1_795_689_610)
        let oldDate = now.addingTimeInterval(-10 * 86_400)

        try writeText(root, "pkg/boards.txt", "b", modified: oldDate)
        try writeText(root, "pkg/platform.txt", "p", modified: oldDate)
        try writeText(root, "pkg/cores/a.c", "c", modified: oldDate)
        try writeText(root, "pkg/variants/b.h", "h", modified: oldDate)
        try writeFile(root, "pkg/icon.png", data: Self.minimalPNG, modified: oldDate)
        try writeFile(root, "outside.png", data: Self.minimalPNG, modified: oldDate)

        let reader = ControlledReader(now: { now })
        let transport = PhotoStubTransport()
        let engine = FolderSourceEngine(directory: state, reader: reader)
        await engine.setFolderPhotosCapabilityListed(true)
        let source = FolderSource(
            engine: engine,
            reader: reader,
            transport: transport,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            serverURL: { "http://127.0.0.1:1" },
            now: { now },
            runsLoop: false
        )

        guard case .added(let id) = await engine.checkAndAddFolder(rawPath: root.path, overlapContext: .init()) else {
            Issue.record("add failed")
            return
        }
        #expect(await engine.confirmFolder(id: id, now: now))
        await source.tick()

        // Case 1: range == "none" in production order (scanAll clears softwareSpanPrefixes BEFORE
        // syncFolderPhotos runs) -> holds pkg/icon.png in preOptInExcluded with 0 probes & 0 scan/changes,
        // clears needsWalkBeforeFullScan, and lets a newly dropped outside PNG arrive on scan/changes.
        let probesBefore = reader.inspectHeaderCount
        let changesBefore = transport.scanChanges.count
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: true))
        _ = await engine.scanAll(now: now.addingTimeInterval(5))
        let rawAfterScanNone = try ledgerText(state)
        #expect(!rawAfterScanNone.contains("\"softwareSpanPrefixes\""), "scanAll must clear softwareSpanPrefixes before photo sync")
        await source.syncFolderPhotos(folderID: id, serverURL: "http://127.0.0.1:1", generation: 0)
        #expect(reader.inspectHeaderCount == probesBefore)
        #expect(transport.scanChanges.count == changesBefore)
        let pStateNone = try #require(await engine.readPhotoSyncState(folderID: id))
        #expect(pStateNone.isPreOptInExcluded("pkg/icon.png"))
        #expect(!pStateNone.needsWalkBeforeFullScan)

        // New outside arrival after range=="none" uncovered drain emits via scan/changes while pkg stays excluded.
        try writeFile(root, "outside_new.png", data: Self.minimalPNG, modified: now.addingTimeInterval(-10))
        await source.syncFolderPhotos(folderID: id, serverURL: "http://127.0.0.1:1", generation: 0)
        let changesAfterOutside = transport.scanChanges.dropFirst(changesBefore)
        #expect(changesAfterOutside.flatMap(\.addedOrUpdated).contains { $0.relativePath == "outside_new.png" })
        #expect(!changesAfterOutside.flatMap(\.addedOrUpdated).contains { $0.relativePath == "pkg/icon.png" })

        // Case 2: range == "30d" (persisted across restart with lastStatus == nil), also in production
        // order (scanAll clears softwareSpanPrefixes first, then syncFolderPhotos runs).
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: false))
        await source.tick()
        transport.historyOptedIn = true
        await source.syncFolderPhotos(folderID: id, serverURL: "http://127.0.0.1:1", generation: 0)

        // Restart engine from disk (lastStatus is nil, photoHistoryOptedIn persisted on FolderRecord).
        let engine2 = FolderSourceEngine(directory: state, reader: reader)
        await engine2.setFolderPhotosCapabilityListed(true)
        let source2 = FolderSource(
            engine: engine2,
            reader: reader,
            transport: transport,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            serverURL: { "http://127.0.0.1:1" },
            now: { now },
            runsLoop: false
        )
        let startsBefore30d = transport.scanStarts.count
        let changesBefore30d = transport.scanChanges.count

        // Simulate probe failure/timeout on pkg/icon.png AFTER scanAll clears softwareSpanPrefixes ->
        // neither full scan nor scan/changes fires because photoUncoveredSoftwarePrefixes is independent.
        reader.failHeaderPaths = ["pkg/icon.png"]
        #expect(await engine2.setIncludeSoftwarePackages(id: id, on: true))
        _ = await engine2.scanAll(now: now.addingTimeInterval(15))
        #expect(!(try ledgerText(state)).contains("\"softwareSpanPrefixes\""))
        await source2.syncFolderPhotos(folderID: id, serverURL: "http://127.0.0.1:1", generation: 0)
        #expect(transport.scanStarts.count == startsBefore30d)
        #expect(transport.scanChanges.count == changesBefore30d)

        // Probe succeeds -> full scan fires with pkg/icon.png in batches (not scan/changes).
        reader.failHeaderPaths = []
        await source2.syncFolderPhotos(folderID: id, serverURL: "http://127.0.0.1:1", generation: 0)
        #expect(transport.scanStarts.count == startsBefore30d + 1)
        #expect(transport.scanBatches.flatMap(\.candidates).contains { $0.relativePath == "pkg/icon.png" })
        #expect(transport.scanChanges.count == changesBefore30d)

        // Case 2b: olderPhotoHistoryScanRequested == true + transient `.unavailable` probe on pkg/icon.png ->
        // pkg/icon.png must NOT be moved to preOptInExcluded; next pass recovers and includes it in full scan.
        #expect(await engine2.setIncludeSoftwarePackages(id: id, on: false))
        await source2.tick()
        _ = await engine2.scanOlderPhotoHistory(id: id)
        let startsBeforeOlder = transport.scanStarts.count
        reader.failHeaderPaths = ["pkg/icon.png"]
        #expect(await engine2.setIncludeSoftwarePackages(id: id, on: true))
        await source2.syncFolderPhotos(folderID: id, serverURL: "http://127.0.0.1:1", generation: 0)
        let pStateTransient = try #require(await engine2.readPhotoSyncState(folderID: id))
        #expect(!pStateTransient.isPreOptInExcluded("pkg/icon.png"), "transient .unavailable must not strand uncovered photo in preOptInExcluded")
        #expect(transport.scanStarts.count == startsBeforeOlder)

        reader.failHeaderPaths = []
        await source2.syncFolderPhotos(folderID: id, serverURL: "http://127.0.0.1:1", generation: 0)
        #expect(transport.scanStarts.count == startsBeforeOlder + 1)
        #expect(transport.scanBatches.flatMap(\.candidates).contains { $0.relativePath == "pkg/icon.png" })

        // Concurrent ON -> OFF photo race: write a brand-new pkg/race.png before starting performWalkAndProbes,
        // block mid-walk, flip OFF, unblock -> stale commit is rejected (zero pkg/race.png in items, zero scan/changes).
        try writeFile(root, "pkg/race.png", data: Self.minimalPNG, modified: now.addingTimeInterval(-10))
        let changesBeforeRace = transport.scanChanges.count
        let entered = SignalBox()
        let gate = SignalBox()
        reader.gateEntered = entered
        reader.gateOnIncludeTrue = gate
        let photoTask = Task {
            await source2.syncFolderPhotos(folderID: id, serverURL: "http://127.0.0.1:1", generation: 0)
        }
        await entered.waitAsync()
        #expect(await engine2.setIncludeSoftwarePackages(id: id, on: false))
        reader.gateOnIncludeTrue = nil
        gate.signal()
        await photoTask.value
        let specAfterOff = await engine2.activePhotoFolders().first { $0.id == id }
        #expect(specAfterOff?.includeSoftwarePackages == false)
        let pStateAfterRace = try #require(await engine2.readPhotoSyncState(folderID: id))
        #expect(!pStateAfterRace.items.values.contains { $0.relPath == "pkg/race.png" })
        #expect(transport.scanChanges.count == changesBeforeRace)
    }

    @Test func offToOnPreSpanCloudPlaceholderRecordsExcludedBeforeSpanAndNeverIngestsAfterHydration() async throws {
        let day: TimeInterval = 86_400
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("CloudSpan", isDirectory: true)
        let state = base.appendingPathComponent("state", isDirectory: true)
        let now = Date(timeIntervalSince1970: 1_795_689_610)
        let oldDate = now.addingTimeInterval(-60 * day)
        let recentDate = now.addingTimeInterval(-5 * day)

        try writeText(root, "owner.md", "# owner\n", modified: recentDate)
        try writeText(root, "pkg/boards.txt", "b", modified: recentDate)
        try writeText(root, "pkg/platform.txt", "p", modified: recentDate)
        try writeText(root, "pkg/cores/a.c", "c", modified: recentDate)
        try writeText(root, "pkg/variants/b.h", "h", modified: recentDate)
        try writeText(root, "pkg/old_cloud.md", "# old cloud\n", modified: oldDate)

        let reader = ControlledReader(now: { now })
        reader.placeholderRelPaths = ["pkg/old_cloud.md"]
        let engine = FolderSourceEngine(directory: state, reader: reader)
        guard case .added(let id) = await engine.checkAndAddFolder(rawPath: root.path, overlapContext: .init()) else {
            Issue.record("add failed")
            return
        }
        #expect(await engine.selectSpan(id: id, span: .last30Days))
        #expect(await engine.confirmFolder(id: id, now: now))
        _ = await drainDeliveries(engine, now: now.addingTimeInterval(600))

        // Flip ON while pkg/old_cloud.md is a cloud placeholder -> must be recorded excludedBeforeSpan
        // without opening it, and prefix clears cleanly.
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: true))
        _ = await engine.scanAll(now: now.addingTimeInterval(10))
        let batch1 = (await drainDeliveries(engine, now: now.addingTimeInterval(610))).flatMap(\.items)
        #expect(!batch1.contains { $0.path == "pkg/old_cloud.md" })

        // Later hydration (Finder downloads pkg/old_cloud.md) must NOT ingest the pre-span file!
        reader.placeholderRelPaths = []
        _ = await engine.scanAll(now: now.addingTimeInterval(620))
        let batch2 = (await drainDeliveries(engine, now: now.addingTimeInterval(1_220))).flatMap(\.items)
        #expect(!batch2.contains { $0.path == "pkg/old_cloud.md" })
    }

    @Test @MainActor func preservedTier2PackageWithBlockedSubdirNeverLeaksFilesOrPhotos() async throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("BlockedSdk", isDirectory: true)
        let state = base.appendingPathComponent("state", isDirectory: true)
        let clock = TestClock(Date(timeIntervalSince1970: 1_795_689_610))
        let t = clock.now.addingTimeInterval(-600)

        for i in 0..<12 {
            try writeText(root, String(format: "sdk/bin/tool%02d", i), "bin", modified: t)
            try writeText(root, String(format: "sdk/lib/lib%02d.a", i), "lib", modified: t)
            try writeText(root, String(format: "sdk/include/h%02d.h", i), "#pragma once", modified: t)
        }
        try writeFile(root, "sdk/include/diagram.png", data: Self.minimalPNG, modified: t)
        try writeText(root, "owner.md", "# owner\n", modified: t)

        let reader = ControlledReader(now: { clock.now })
        let transport = PhotoStubTransport()
        let engine = FolderSourceEngine(directory: state, reader: reader)
        await engine.setFolderPhotosCapabilityListed(true)
        let source = FolderSource(
            engine: engine,
            reader: reader,
            transport: transport,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            serverURL: { "http://127.0.0.1:1" },
            now: { clock.now },
            runsLoop: false
        )

        guard case .added(let id) = await engine.checkAndAddFolder(rawPath: root.path, overlapContext: .init()) else {
            Issue.record("add failed")
            return
        }
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: true))
        #expect(await engine.selectSpan(id: id, span: .allOfIt))
        #expect(await engine.confirmFolder(id: id, now: clock.now))
        clock.advance(by: 600)
        _ = await drainDeliveries(engine, now: clock.now)

        #expect(await engine.setIncludeSoftwarePackages(id: id, on: false))
        _ = await engine.scanAll(now: clock.now)
        await source.syncFolderPhotos(folderID: id, serverURL: "http://127.0.0.1:1", generation: 0)
        let snapBefore = await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: clock.now)
        #expect(snapBefore.folders[0].excludedPackages == ["sdk"])

        // Add a readable file inside sdk/include/ and chmod 000 sdk/lib so sdk/lib enters
        // unreachablePrefixes and Stage 2 drops "sdk" while scanOne preserves it.
        try writeText(root, "sdk/include/new_header.h", "// new\n", modified: t.addingTimeInterval(10))
        let sdkLib = root.appendingPathComponent("sdk/lib", isDirectory: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: sdkLib.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sdkLib.path) }

        _ = await engine.scanAll(now: clock.now.addingTimeInterval(20))
        await source.syncFolderPhotos(folderID: id, serverURL: "http://127.0.0.1:1", generation: 0)

        let snapAfter = await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: clock.now.addingTimeInterval(20))
        #expect(snapAfter.folders[0].excludedPackages == ["sdk"])
        let leaked = (await drainDeliveries(engine, now: clock.now.addingTimeInterval(620))).flatMap(\.items)
        #expect(!leaked.contains { $0.path.hasPrefix("sdk/") })
        if let pState = await engine.readPhotoSyncState(folderID: id) {
            #expect(!pState.items.values.contains { $0.relPath.hasPrefix("sdk/") })
        }
    }

    @Test func glowWithheldDeferredFileDoesNotPinSoftwareSpanPrefix() async throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("GlowDeferred", isDirectory: true)
        let state = base.appendingPathComponent("state", isDirectory: true)
        let now = Date(timeIntervalSince1970: 1_795_689_610)
        let oldDate = now.addingTimeInterval(-60 * 86_400)
        let recentDate = now.addingTimeInterval(-60)

        try writeText(root, "owner.md", "# owner\n", modified: recentDate)
        try writeText(root, "pkg/boards.txt", "b", modified: recentDate)
        try writeText(root, "pkg/platform.txt", "p", modified: recentDate)
        try writeText(root, "pkg/cores/a.c", "c", modified: recentDate)
        try writeText(root, "pkg/variants/b.h", "h", modified: recentDate)

        let reader = ControlledReader(now: { now })
        let engine = FolderSourceEngine(directory: state, reader: reader)
        guard case .added(let id) = await engine.checkAndAddFolder(rawPath: root.path, overlapContext: .init()) else {
            Issue.record("add failed")
            return
        }
        #expect(await engine.selectSpan(id: id, span: .last30Days))
        #expect(await engine.confirmFolder(id: id, now: now))
        _ = await drainDeliveries(engine, now: now.addingTimeInterval(600))

        // Simulate a Glow-withheld screenshot or legacy .icloud stub inside pkg/ appearing in walk.deferredPaths.
        reader.extraDeferredPaths = ["pkg/withheld-shot.png"]
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: true))
        _ = await engine.scanAll(now: now.addingTimeInterval(10))

        let decoded = try decodeLedger(state)
        let folder = try #require((decoded["folders"] as? [[String: Any]])?.first)
        #expect(folder["softwareSpanPrefixes"] == nil)
        let skipped = Set(((folder["inventory"] as? [String: Any])?["skipped"] as? [String]) ?? [])
        #expect(!skipped.contains("pkg"), "individual deferred file must not pin pkg in inventory.skipped")
        #expect(skipped.contains("pkg/withheld-shot.png"), "the deferred file itself stays in inventory.skipped")

        // A subsequent file copied into pkg/ with an old mtime must now arrive with alreadyThere == false.
        let laterNow = now.addingTimeInterval(620)
        try writeText(root, "pkg/later_copied.md", "# later\n", modified: oldDate)
        _ = await engine.scanAll(now: laterNow)
        let laterBatch = (await drainDeliveries(engine, now: laterNow.addingTimeInterval(600))).flatMap(\.items)
        let laterEv = try #require(laterBatch.first { $0.path == "pkg/later_copied.md" })
        #expect(laterEv.alreadyThere == false)
    }

    @Test @MainActor func photoLifecycleResetsClearStaleUncoveredSoftwarePrefixes() async throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("PhotoReset", isDirectory: true)
        let state = base.appendingPathComponent("state", isDirectory: true)
        let clock = TestClock(Date(timeIntervalSince1970: 1_795_689_610))
        let oldDate = clock.now.addingTimeInterval(-60 * 86_400)

        try writeText(root, "owner.md", "# owner\n", modified: oldDate)
        try writeText(root, "pkg/boards.txt", "b", modified: oldDate)
        try writeText(root, "pkg/platform.txt", "p", modified: oldDate)
        try writeText(root, "pkg/cores/a.c", "c", modified: oldDate)
        try writeText(root, "pkg/variants/b.h", "h", modified: oldDate)
        try writeFile(root, "pkg/icon1.png", data: Self.minimalPNG, modified: oldDate)
        try writeFile(root, "owner.png", data: Self.minimalPNG, modified: oldDate)

        let reader = ControlledReader(now: { clock.now })
        let transport = PhotoStubTransport()
        let engine = FolderSourceEngine(directory: state, reader: reader)
        await engine.setFolderPhotosCapabilityListed(true)
        let source = FolderSource(
            engine: engine,
            reader: reader,
            transport: transport,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            serverURL: { "http://127.0.0.1:1" },
            now: { clock.now },
            runsLoop: false
        )

        guard case .added(let id) = await engine.checkAndAddFolder(rawPath: root.path, overlapContext: .init()) else {
            Issue.record("add failed")
            return
        }
        #expect(await engine.selectSpan(id: id, span: .last30Days))
        #expect(await engine.confirmFolder(id: id, now: clock.now))
        await source.syncFolderPhotos(folderID: id, serverURL: "http://127.0.0.1:1", generation: 0)

        // Bug 1 regression: flip software ON (populating photoUncoveredSoftwarePrefixes), then disable
        // and re-enable photo path with includeHistory: true BEFORE any photo sync drains it.
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: true))
        #expect(await engine.setPhotoPath(id: id, enabled: false))
        #expect(await engine.setPhotoPath(id: id, enabled: true, includeHistory: true))
        await source.syncFolderPhotos(folderID: id, serverURL: "http://127.0.0.1:1", generation: 0)

        let pState1 = try #require(await engine.readPhotoSyncState(folderID: id))
        #expect(!pState1.preOptInExcluded.contains { $0.relPath == "pkg/icon1.png" })
        #expect(pState1.items.values.contains { $0.relPath == "pkg/icon1.png" })

        // Bug 2 regression: flip OFF -> scan -> flip ON (populating photoUncoveredSoftwarePrefixes),
        // then call includePhotoHistory(id:range:) BEFORE any photo sync runs.
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: false))
        _ = await engine.scanAll(now: clock.now.addingTimeInterval(10))
        await source.syncFolderPhotos(folderID: id, serverURL: "http://127.0.0.1:1", generation: 0)
        try writeFile(root, "pkg/icon2.png", data: Self.minimalPNG, modified: oldDate)
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: true))
        #expect(await engine.includePhotoHistory(id: id, range: .all))
        await source.syncFolderPhotos(folderID: id, serverURL: "http://127.0.0.1:1", generation: 0)

        let pState2 = try #require(await engine.readPhotoSyncState(folderID: id))
        #expect(!pState2.preOptInExcluded.contains { $0.relPath == "pkg/icon2.png" })
        #expect(pState2.items.values.contains { $0.relPath == "pkg/icon2.png" })
    }

    @Test func retiringSoftwarePackageEvictsFetchedCloudDownloads() async throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("CloudRetire", isDirectory: true)
        let state = base.appendingPathComponent("state", isDirectory: true)
        let now = Date(timeIntervalSince1970: 1_795_689_610)
        let t = now.addingTimeInterval(-60)

        try writeText(root, "owner.md", "# owner\n", modified: t)
        try writeText(root, "pkg/boards.txt", "b", modified: t)
        try writeText(root, "pkg/platform.txt", "p", modified: t)
        try writeText(root, "pkg/cores/a.c", "c", modified: t)
        try writeText(root, "pkg/variants/b.h", "h", modified: t)
        try writeText(root, "pkg/cloud_note.md", "# cloud note\n", modified: t)

        let reader = ControlledReader(now: { now })
        let engine = FolderSourceEngine(directory: state, reader: reader)
        guard case .added(let id) = await engine.checkAndAddFolder(rawPath: root.path, overlapContext: .init()) else {
            Issue.record("add failed")
            return
        }
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: true))
        #expect(await engine.selectSpan(id: id, span: .allOfIt))
        #expect(await engine.confirmFolder(id: id, now: now))

        // Mark pkg/cloud_note.md as fetchedFromCloud = true in ledger.json before reloading,
        // simulating an app-downloaded iCloud copy still waiting for delivery/cooldown.
        let ledgerURL = state.appendingPathComponent("ledger.json")
        var raw = try decodeLedger(state)
        var folders = try #require(raw["folders"] as? [[String: Any]])
        var files = try #require(folders[0]["files"] as? [String: [String: Any]])
        var entry = try #require(files["pkg/cloud_note.md"])
        entry["fetchedFromCloud"] = true
        files["pkg/cloud_note.md"] = entry
        folders[0]["files"] = files
        raw["folders"] = folders
        try JSONSerialization.data(withJSONObject: raw, options: [.sortedKeys]).write(to: ledgerURL)

        let reloaded = FolderSourceEngine(directory: state, reader: reader)
        #expect(await reloaded.setIncludeSoftwarePackages(id: id, on: false))
        _ = await reloaded.scanAll(now: now.addingTimeInterval(10))
        // Allow detached cloud-release task to execute.
        for _ in 0..<40 where !reader.releasedCloudPaths.contains(where: { $0.hasSuffix("/pkg/cloud_note.md") }) {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(reader.releasedCloudPaths.contains { $0.hasSuffix("/pkg/cloud_note.md") })
    }

    @Test @MainActor func rapidToggleOffOnOffOnAndUnreachableOffScanPreserveSpanAndPhotoProtection() async throws {
        let day: TimeInterval = 86_400
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("RapidToggle", isDirectory: true)
        let state = base.appendingPathComponent("state", isDirectory: true)
        let now = Date(timeIntervalSince1970: 1_795_689_610)
        let oldDate = now.addingTimeInterval(-60 * day)
        let recentDate = now.addingTimeInterval(-5 * day)

        try writeText(root, "owner.md", "# owner\n", modified: recentDate)
        try writeText(root, "pkg/boards.txt", "b", modified: recentDate)
        try writeText(root, "pkg/platform.txt", "p", modified: recentDate)
        try writeText(root, "pkg/cores/a.c", "c", modified: recentDate)
        try writeText(root, "pkg/variants/b.h", "h", modified: recentDate)
        try writeText(root, "pkg/old.md", "# pre-span\n", modified: oldDate)
        try writeFile(root, "pkg/icon.png", data: Self.minimalPNG, modified: oldDate)
        try writeFile(root, "outside.png", data: Self.minimalPNG, modified: oldDate)

        let reader = ControlledReader(now: { now })
        let transport = PhotoStubTransport()
        let engine = FolderSourceEngine(directory: state, reader: reader)
        await engine.setFolderPhotosCapabilityListed(true)
        let source = FolderSource(
            engine: engine,
            reader: reader,
            transport: transport,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            serverURL: { "http://127.0.0.1:1" },
            now: { now },
            runsLoop: false
        )

        guard case .added(let id) = await engine.checkAndAddFolder(rawPath: root.path, overlapContext: .init()) else {
            Issue.record("add failed")
            return
        }
        #expect(await engine.selectSpan(id: id, span: .last30Days))
        #expect(await engine.confirmFolder(id: id, now: now))
        await source.tick()
        _ = await drainDeliveries(engine, now: now.addingTimeInterval(600))

        // Case A: OFF -> ON -> OFF -> ON before any OFF scan finishes.
        let probesBefore = reader.inspectHeaderCount
        let changesBefore = transport.scanChanges.count
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: true))
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: false))
        // UI must stay clean (excludedPackages empty) while rechecking.
        let midSnap = await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: now)
        #expect(midSnap.folders[0].softwarePackagesRechecking)
        #expect(midSnap.folders[0].excludedPackages.isEmpty)

        #expect(await engine.setIncludeSoftwarePackages(id: id, on: true))
        _ = await engine.scanAll(now: now.addingTimeInterval(610))
        let deliveriesA = (await drainDeliveries(engine, now: now.addingTimeInterval(1210))).flatMap(\.items)
        #expect(!deliveriesA.contains { $0.path == "pkg/old.md" }, "rapid OFF->ON->OFF->ON must preserve softwareSpanPrefixes")
        await source.syncFolderPhotos(folderID: id, serverURL: "http://127.0.0.1:1", generation: 0)
        #expect(reader.inspectHeaderCount == probesBefore, "rapid OFF->ON->OFF->ON must preserve photoUncoveredSoftwarePrefixes")
        #expect(transport.scanChanges.count == changesBefore)
        let pStateA = try #require(await engine.readPhotoSyncState(folderID: id))
        #expect(pStateA.isPreOptInExcluded("pkg/icon.png"))

        // Case B: OFF scan runs while pkg is in unreachablePrefixes -> preserved in silentExcludedPackages ->
        // subsequent ON restores softwareSpanPrefixes and photoUncoveredSoftwarePrefixes.
        try writeText(root, "pkg/old2.md", "# pre-span 2\n", modified: oldDate)
        try writeFile(root, "pkg/icon2.png", data: Self.minimalPNG, modified: oldDate)
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: false))
        _ = await engine.scanAll(now: now.addingTimeInterval(1220))
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: true))
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: false))
        reader.extraUnreachablePrefixes = ["pkg"]
        _ = await engine.scanAll(now: now.addingTimeInterval(1230))
        reader.extraUnreachablePrefixes = []

        let probesBeforeB = reader.inspectHeaderCount
        let changesBeforeB = transport.scanChanges.count
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: true))
        _ = await engine.scanAll(now: now.addingTimeInterval(1240))
        let deliveriesB = (await drainDeliveries(engine, now: now.addingTimeInterval(1840))).flatMap(\.items)
        #expect(!deliveriesB.contains { $0.path == "pkg/old2.md" }, "unreachable OFF scan must preserve pending prefix")
        await source.syncFolderPhotos(folderID: id, serverURL: "http://127.0.0.1:1", generation: 0)
        #expect(reader.inspectHeaderCount == probesBeforeB)
        #expect(transport.scanChanges.count == changesBeforeB)
        let pStateB = try #require(await engine.readPhotoSyncState(folderID: id))
        #expect(pStateB.isPreOptInExcluded("pkg/icon2.png"))
    }

    @Test @MainActor func offlineInitialSetupAndPendingHistoryRangeNeverStrandPackagePhotos() async throws {
        let day: TimeInterval = 86_400
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("OfflinePhotos", isDirectory: true)
        let state = base.appendingPathComponent("state", isDirectory: true)
        let now = Date(timeIntervalSince1970: 1_795_689_610)
        let oldDate = now.addingTimeInterval(-10 * day)

        try writeText(root, "pkg/boards.txt", "b", modified: oldDate)
        try writeText(root, "pkg/platform.txt", "p", modified: oldDate)
        try writeText(root, "pkg/cores/a.c", "c", modified: oldDate)
        try writeText(root, "pkg/variants/b.h", "h", modified: oldDate)
        try writeFile(root, "pkg/icon1.png", data: Self.minimalPNG, modified: oldDate)
        try writeFile(root, "outside.png", data: Self.minimalPNG, modified: oldDate)

        let reader = ControlledReader(now: { now })
        let transport = PhotoStubTransport()
        let engine = FolderSourceEngine(directory: state, reader: reader)
        await engine.setFolderPhotosCapabilityListed(true)
        let source = FolderSource(
            engine: engine,
            reader: reader,
            transport: transport,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            serverURL: { "http://127.0.0.1:1" },
            now: { now },
            runsLoop: false
        )

        // Case 1: Freshly confirmed folder (offline before initial scan reaches journal), then owner flips ON.
        guard case .added(let id) = await engine.checkAndAddFolder(rawPath: root.path, overlapContext: .init()) else {
            Issue.record("add failed")
            return
        }
        #expect(await engine.confirmFolder(id: id, now: now))
        // Note: NO syncFolderPhotos yet (simulating offline/unpaired).
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: true))
        await source.syncFolderPhotos(folderID: id, serverURL: "http://127.0.0.1:1", generation: 0)
        let pState1 = try #require(await engine.readPhotoSyncState(folderID: id))
        #expect(!pState1.isPreOptInExcluded("pkg/icon1.png"), "offline initial setup must not trap package photo in preOptInExcluded")
        #expect(pState1.items.values.contains { $0.relPath == "pkg/icon1.png" })

        // Case 2: Existing folder flips OFF, scans, requests includePhotoHistory(30d) while offline
        // (pendingRange/pendingWidenRange set before journal reply), then flips ON.
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: false))
        _ = await engine.scanAll(now: now.addingTimeInterval(10))
        await source.syncFolderPhotos(folderID: id, serverURL: "http://127.0.0.1:1", generation: 0)
        try writeFile(root, "pkg/icon2.png", data: Self.minimalPNG, modified: oldDate)
        #expect(await engine.includePhotoHistory(id: id, range: .days30))
        // Flip software ON while still offline (before configure reply sets lastStatus.isPhotoHistoryOptedIn).
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: true))
        await source.syncFolderPhotos(folderID: id, serverURL: "http://127.0.0.1:1", generation: 0)
        let pState2 = try #require(await engine.readPhotoSyncState(folderID: id))
        #expect(!pState2.isPreOptInExcluded("pkg/icon2.png"), "offline pending historical range must not trap package photo in preOptInExcluded")
        #expect(pState2.items.values.contains { $0.relPath == "pkg/icon2.png" })
    }

    @Test func icloudEvictedRetiredFileClearsFlagOnReincludeAndEmitsRemovedOnDelete() async throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("PlaceholderRetire", isDirectory: true)
        let state = base.appendingPathComponent("state", isDirectory: true)
        let now = Date(timeIntervalSince1970: 1_795_689_610)
        let t = now.addingTimeInterval(-600)

        try writeText(root, "owner.md", "# owner\n", modified: t)
        try writeText(root, "pkg/boards.txt", "b", modified: t)
        try writeText(root, "pkg/platform.txt", "p", modified: t)
        try writeText(root, "pkg/cores/a.c", "c", modified: t)
        try writeText(root, "pkg/variants/b.h", "h", modified: t)
        try writeText(root, "pkg/readme.md", "# pkg readme\n", modified: t)

        let reader = ControlledReader(now: { now })
        let engine = FolderSourceEngine(directory: state, reader: reader)
        guard case .added(let id) = await engine.checkAndAddFolder(rawPath: root.path, overlapContext: .init()) else {
            Issue.record("add failed")
            return
        }
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: true))
        #expect(await engine.selectSpan(id: id, span: .allOfIt))
        #expect(await engine.confirmFolder(id: id, now: now))
        let initSent = (await drainDeliveries(engine, now: now.addingTimeInterval(600))).flatMap(\.items)
        #expect(initSent.contains { $0.path == "pkg/readme.md" })

        // Flip OFF -> retires pkg/readme.md (sets excludedSoftwarePackage = true).
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: false))
        _ = await engine.scanAll(now: now.addingTimeInterval(610))
        #expect(try ledgerText(state).contains("\"excludedSoftwarePackage\""))

        // Evict pkg/readme.md to iCloud placeholder and flip ON -> scanOne must clear excludedSoftwarePackage.
        reader.placeholderRelPaths = ["pkg/readme.md"]
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: true))
        _ = await engine.scanAll(now: now.addingTimeInterval(620))
        let rawAfterOn = try decodeLedger(state)
        let foldersAfterOn = try #require(rawAfterOn["folders"] as? [[String: Any]])
        let filesAfterOn = try #require(foldersAfterOn[0]["files"] as? [String: [String: Any]])
        let readmeEntry = try #require(filesAfterOn["pkg/readme.md"])
        #expect(readmeEntry["excludedSoftwarePackage"] == nil, "re-including evicted placeholder must clear excludedSoftwarePackage")

        // Now delete pkg/readme.md from disk -> must emit 1 removed event and clean up tracked record.
        reader.placeholderRelPaths = []
        try FileManager.default.removeItem(at: root.appendingPathComponent("pkg/readme.md"))
        _ = await engine.scanAll(now: now.addingTimeInterval(630))
        let afterDelete = (await drainDeliveries(engine, now: now.addingTimeInterval(1230))).flatMap(\.items)
        let removedEvs = afterDelete.filter { $0.path == "pkg/readme.md" && $0.verb == .removed }
        #expect(removedEvs.count == 1)
    }

    @Test @MainActor func turningOffMidUploadHaltsInFlightAndQueuedPackageChunks() async throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("MidUploadOff", isDirectory: true)
        let state = base.appendingPathComponent("state", isDirectory: true)
        let now = Date(timeIntervalSince1970: 1_795_689_610)
        let t1 = now.addingTimeInterval(-1_200)
        let t2 = now.addingTimeInterval(-600)

        try writeText(root, "pkg/boards.txt", "b", modified: t1)
        try writeText(root, "pkg/platform.txt", "p", modified: t1)
        try writeText(root, "pkg/cores/a.c", "c", modified: t1)
        try writeText(root, "pkg/variants/b.h", "h", modified: t1)
        // Two separate 5-minute windows so tick()'s 8-chunk drain loop would pull 2 chunks.
        try writeText(root, "pkg/chunk1.md", "# chunk 1\n", modified: t1)
        try writeText(root, "pkg/chunk2.md", "# chunk 2\n", modified: t2)

        let clock = TestClock(now)
        let reader = ControlledReader(now: { clock.now })
        let transport = PhotoStubTransport()
        let engine = FolderSourceEngine(directory: state, reader: reader)
        let source = FolderSource(
            engine: engine,
            reader: reader,
            transport: transport,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            serverURL: { "http://127.0.0.1:1" },
            now: { clock.now },
            runsLoop: false
        )

        guard case .added(let id) = await engine.checkAndAddFolder(rawPath: root.path, overlapContext: .init()) else {
            Issue.record("add failed")
            return
        }
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: true))
        #expect(await engine.selectSpan(id: id, span: .allOfIt))
        #expect(await engine.confirmFolder(id: id, now: clock.now))
        clock.advance(by: 600)

        // While chunk 1 is inside sendSegment (uploadingFolderID == id), flip software packages OFF.
        transport.onSendSegment = { _ in
            await source.setIncludeSoftwarePackages(id: id, on: false)
        }
        await source.tick()
        // Neither chunk 1 nor chunk 2 may upload after OFF was toggled mid-upload.
        #expect(transport.deliveredSegments.isEmpty, "turning OFF mid-upload must abort in-flight chunk and skip remaining chunks")

        // Next tick runs scanAll now that uploadingFolderID is cleared, retiring all pending package events.
        clock.advance(by: 30)
        await source.tick()
        #expect(transport.deliveredSegments.isEmpty)
        let snap = await engine.snapshot(paired: true, ownerPaused: false, journalNeedsUpdate: false, facets: [], facetsState: .ready, now: clock.now)
        #expect(!snap.folders[0].softwarePackagesRechecking)
        #expect(snap.folders[0].excludedPackages == ["pkg"])
    }

    @Test @MainActor func awaitingInitialRangeChoiceAndMultiPrefixWithUnreadableSibling() async throws {
        let day: TimeInterval = 86_400
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("ChooseAndMulti", isDirectory: true)
        let state = base.appendingPathComponent("state", isDirectory: true)
        let now = Date(timeIntervalSince1970: 1_795_689_610)
        let oldDate = now.addingTimeInterval(-10 * day)

        try writeText(root, "pkgA/boards.txt", "b", modified: oldDate)
        try writeText(root, "pkgA/platform.txt", "p", modified: oldDate)
        try writeText(root, "pkgA/cores/a.c", "c", modified: oldDate)
        try writeText(root, "pkgA/variants/b.h", "h", modified: oldDate)
        try writeFile(root, "pkgA/iconA.png", data: Self.minimalPNG, modified: oldDate)
        try writeText(root, "pkgB/boards.txt", "b", modified: oldDate)
        try writeText(root, "pkgB/platform.txt", "p", modified: oldDate)
        try writeText(root, "pkgB/cores/a.c", "c", modified: oldDate)
        try writeText(root, "pkgB/variants/b.h", "h", modified: oldDate)
        try writeFile(root, "pkgB/iconB.png", data: Self.minimalPNG, modified: oldDate)
        try writeFile(root, "outside.png", data: Self.minimalPNG, modified: oldDate)

        let reader = ControlledReader(now: { now })
        let transport = PhotoStubTransport()
        transport.statusSubstate = "choose"
        let engine = FolderSourceEngine(directory: state, reader: reader)
        await engine.setFolderPhotosCapabilityListed(true)
        let source = FolderSource(
            engine: engine,
            reader: reader,
            transport: transport,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            serverURL: { "http://127.0.0.1:1" },
            now: { now },
            runsLoop: false
        )

        guard case .added(let id) = await engine.checkAndAddFolder(rawPath: root.path, overlapContext: .init()) else {
            Issue.record("add failed")
            return
        }
        #expect(await engine.confirmFolder(id: id, now: now))
        await source.syncFolderPhotos(folderID: id, serverURL: "http://127.0.0.1:1", generation: 0)

        // Part A: Restart engine while journal substate == "choose" (lastStatus is nil, photoAwaitingInitialRange persisted) ->
        // flipping software ON must probe pkgA/iconA.png & pkgB/iconB.png instead of trapping them in preOptInExcluded.
        let engine2 = FolderSourceEngine(directory: state, reader: reader)
        await engine2.setFolderPhotosCapabilityListed(true)
        let source2 = FolderSource(
            engine: engine2,
            reader: reader,
            transport: transport,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            serverURL: { "http://127.0.0.1:1" },
            now: { now },
            runsLoop: false
        )
        #expect(await engine2.setIncludeSoftwarePackages(id: id, on: true))
        await source2.syncFolderPhotos(folderID: id, serverURL: "http://127.0.0.1:1", generation: 0)
        let pStateChoose = try #require(await engine2.readPhotoSyncState(folderID: id))
        #expect(!pStateChoose.isPreOptInExcluded("pkgA/iconA.png"))
        #expect(pStateChoose.items.values.contains { $0.relPath == "pkgA/iconA.png" })

        // Part B: Two uncovered prefixes (pkgA, pkgB) + unrelated unreadable sibling ("denied", isWhole == false) ->
        // pass 1 fails pkgB/iconB.png while pkgA succeeds; pass 2 succeeds pkgB/iconB.png ->
        // needsWalkBeforeFullScan MUST clear and full scan MUST fire (not wedge on denied/).
        transport.statusSubstate = "steady"
        transport.historyOptedIn = true
        #expect(await engine2.setIncludeSoftwarePackages(id: id, on: false))
        _ = await engine2.scanAll(now: now.addingTimeInterval(10))
        await source2.syncFolderPhotos(folderID: id, serverURL: "http://127.0.0.1:1", generation: 0)

        let startsBeforeMulti = transport.scanStarts.count
        reader.extraUnreachablePrefixes = ["denied"]
        reader.failHeaderPaths = ["pkgB/iconB.png"]
        #expect(await engine2.setIncludeSoftwarePackages(id: id, on: true))
        await source2.syncFolderPhotos(folderID: id, serverURL: "http://127.0.0.1:1", generation: 0)
        #expect(transport.scanStarts.count == startsBeforeMulti)

        // Atomic flip-OFF between Pass 1 (pkgA succeeded, pkgB failed) and Pass 2 while denied/ keeps
        // isWhole == false: pkgA/iconA.png MUST be retired immediately, needsWalkBeforeFullScan MUST
        // clear without wedging on a partially-set needsFullScan, and a newly dropped outside photo
        // MUST sync cleanly via scan/changes with zero pkgA leak!
        let changesBeforeMultiOff = transport.scanChanges.count
        #expect(await engine2.setIncludeSoftwarePackages(id: id, on: false))
        let pAfterMultiOff = try #require(await engine2.readPhotoSyncState(folderID: id))
        #expect(!pAfterMultiOff.items.values.contains { $0.relPath == "pkgA/iconA.png" }, "atomic uncovered carry must retire pkgA immediately on flip-OFF")
        #expect(!pAfterMultiOff.needsWalkBeforeFullScan, "flip-OFF after partial multi-prefix pass must not leave needsWalkBeforeFullScan wedged")
        #expect(!pAfterMultiOff.needsFullScan, "partial multi-prefix pass must not arm needsFullScan before all prefixes finish")
        try writeFile(root, "outside_after_flip.png", data: Self.minimalPNG, modified: now.addingTimeInterval(-5))
        reader.failHeaderPaths = []
        await source2.syncFolderPhotos(folderID: id, serverURL: "http://127.0.0.1:1", generation: 0)
        let changesAfterMultiOff = transport.scanChanges.dropFirst(changesBeforeMultiOff).flatMap(\.addedOrUpdated)
        #expect(changesAfterMultiOff.contains { $0.relativePath == "outside_after_flip.png" })
        #expect(!changesAfterMultiOff.contains { $0.relativePath.hasPrefix("pkgA/") || $0.relativePath.hasPrefix("pkgB/") })

        // Now repeat Pass 1 partial failure -> Pass 2 full completion with unrelated denied/ still present:
        // needsWalkBeforeFullScan MUST clear and full scan MUST fire with BOTH pkgA/iconA.png and pkgB/iconB.png.
        let startsBeforeMultiComplete = transport.scanStarts.count
        reader.failHeaderPaths = ["pkgB/iconB.png"]
        #expect(await engine2.setIncludeSoftwarePackages(id: id, on: true))
        await source2.syncFolderPhotos(folderID: id, serverURL: "http://127.0.0.1:1", generation: 0)
        #expect(transport.scanStarts.count == startsBeforeMultiComplete)

        reader.failHeaderPaths = []
        await source2.syncFolderPhotos(folderID: id, serverURL: "http://127.0.0.1:1", generation: 0)
        let pStateAfterMulti = try #require(await engine2.readPhotoSyncState(folderID: id))
        #expect(!pStateAfterMulti.needsWalkBeforeFullScan, "unrelated unreadable sibling must not wedge needsWalkBeforeFullScan")
        #expect(transport.scanStarts.count == startsBeforeMultiComplete + 1)
        #expect(transport.scanBatches.flatMap(\.candidates).contains { $0.relativePath == "pkgA/iconA.png" })
        #expect(transport.scanBatches.flatMap(\.candidates).contains { $0.relativePath == "pkgB/iconB.png" })
    }

    @Test func macReaderWalkDetectorErrorsFailClosedWithZeroRemovals() async throws {
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("ReaderFFI", isDirectory: true)
        let state = base.appendingPathComponent("state", isDirectory: true)
        let now = Date(timeIntervalSince1970: 1_795_689_610)
        let oldDate = now.addingTimeInterval(-600)

        try writeText(root, "owner.md", "# owner\n", modified: oldDate)
        try writeText(root, "alpha/nested/deep.md", "# deep\n", modified: oldDate)
        try writeText(root, "zeta/other.md", "# other\n", modified: oldDate)

        // Seed delivered ledger using real FolderSourceMacReader first.
        let okReader = FolderSourceMacReader(now: { now })
        let engine = FolderSourceEngine(directory: state, reader: okReader)
        guard case .added(let id) = await engine.checkAndAddFolder(rawPath: root.path, overlapContext: .init()) else {
            Issue.record("add failed")
            return
        }
        #expect(await engine.selectSpan(id: id, span: .allOfIt))
        #expect(await engine.confirmFolder(id: id, now: now))
        let seeded = (await drainDeliveries(engine, now: now.addingTimeInterval(600))).flatMap(\.items)
        #expect(seeded.contains { $0.path == "owner.md" })
        #expect(seeded.contains { $0.path == "alpha/nested/deep.md" })

        // Stage-1 classifyDir FFI error: halts recursion immediately (never classifies nested or zeta),
        // returns .unreadable + complete == false + empty files, and produces zero "removed" events.
        final class CallCounter: @unchecked Sendable {
            private let lock = NSLock()
            var seenDirs: [String] = []
            var treeCalled = false
            func recordDir(_ d: String) { lock.withLock { seenDirs.append(d) } }
            func recordTree() { lock.withLock { treeCalled = true } }
        }
        let stage1Box = CallCounter()
        let stage1Reader = FolderSourceMacReader(
            now: { now },
            classifyDir: { dirName, _, _, _, _ in
                stage1Box.recordDir(dirName)
                throw FolderSoftwarePackageError.detectorFailed
            },
            detectTree: { _, _ in
                stage1Box.recordTree()
                return []
            }
        )
        let walk1 = stage1Reader.walk(rootPath: root.path, bookmark: nil, includeSoftwarePackages: false)
        #expect(walk1.status == .unreadable)
        #expect(!walk1.complete)
        #expect(walk1.files.isEmpty)
        #expect(stage1Box.seenDirs == ["alpha"], "Stage-1 FFI failure must halt recursion before nested/ or zeta/")
        #expect(!stage1Box.treeCalled, "Stage-1 FFI failure must skip Stage 2 and Stage 3")

        let engineStage1 = FolderSourceEngine(directory: state, reader: stage1Reader)
        _ = await engineStage1.scanAll(now: now.addingTimeInterval(610))
        let afterStage1 = (await drainDeliveries(engineStage1, now: now.addingTimeInterval(1_210))).flatMap(\.items)
        #expect(!afterStage1.contains { $0.verb == .removed }, "Stage-1 detector failure must never emit removed")

        // Stage-2 detectTree FFI error: returns .unreadable + complete == false + empty files,
        // and produces zero "removed" events.
        let stage2Reader = FolderSourceMacReader(
            now: { now },
            detectTree: { _, _ in
                throw FolderSoftwarePackageError.detectorFailed
            }
        )
        let walk2 = stage2Reader.walk(rootPath: root.path, bookmark: nil, includeSoftwarePackages: false)
        #expect(walk2.status == .unreadable)
        #expect(!walk2.complete)
        #expect(walk2.files.isEmpty)

        let engineStage2 = FolderSourceEngine(directory: state, reader: stage2Reader)
        _ = await engineStage2.scanAll(now: now.addingTimeInterval(620))
        let afterStage2 = (await drainDeliveries(engineStage2, now: now.addingTimeInterval(1_220))).flatMap(\.items)
        #expect(!afterStage2.contains { $0.verb == .removed }, "Stage-2 detector failure must never emit removed")
    }

    @Test @MainActor func partialWalkOffRetirementDeferredFilePreservationAndBootstrapNoWedge() async throws {
        let day: TimeInterval = 86_400
        let base = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("PartialOffPhoto", isDirectory: true)
        let state = base.appendingPathComponent("state", isDirectory: true)
        let now = Date(timeIntervalSince1970: 1_795_689_610)
        let oldDate = now.addingTimeInterval(-10 * day)

        try writeText(root, "owner.md", "# owner\n", modified: oldDate)
        try writeText(root, "pkg/boards.txt", "b", modified: oldDate)
        try writeText(root, "pkg/platform.txt", "p", modified: oldDate)
        try writeText(root, "pkg/cores/a.c", "c", modified: oldDate)
        try writeText(root, "pkg/variants/b.h", "h", modified: oldDate)
        try writeText(root, "pkg/readme.md", "# pkg readme\n", modified: oldDate)
        try writeFile(root, "pkg/old1.png", data: Self.minimalPNG, modified: oldDate)
        try writeFile(root, "pkg/old2.png", data: Self.minimalPNG, modified: oldDate)
        try writeFile(root, "outside.png", data: Self.minimalPNG, modified: oldDate)

        let reader = ControlledReader(now: { now })
        let transport = PhotoStubTransport()
        transport.historyOptedIn = true
        let engine = FolderSourceEngine(directory: state, reader: reader)
        await engine.setFolderPhotosCapabilityListed(true)
        let source = FolderSource(
            engine: engine,
            reader: reader,
            transport: transport,
            ownerPaused: { false },
            paired: { true },
            syncPaused: { false },
            serverURL: { "http://127.0.0.1:1" },
            now: { now },
            runsLoop: false
        )

        guard case .added(let id) = await engine.checkAndAddFolder(rawPath: root.path, overlapContext: .init()) else {
            Issue.record("add failed")
            return
        }
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: true))
        #expect(await engine.selectSpan(id: id, span: .allOfIt))
        #expect(await engine.confirmFolder(id: id, now: now))
        _ = await drainDeliveries(engine, now: now.addingTimeInterval(600))
        await source.syncFolderPhotos(folderID: id, serverURL: "http://127.0.0.1:1", generation: 0)

        // 1. Unconditional photo retirement when !includeSoftware under isWhole == false:
        // flip OFF with an unrelated unreachable sibling ("denied"), run photo sync ->
        // pkg/* MUST be removed from working.items even though isWhole == false.
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: false))
        reader.extraUnreachablePrefixes = ["denied"]
        await source.syncFolderPhotos(folderID: id, serverURL: "http://127.0.0.1:1", generation: 0)
        let pAfterPartialOff = try #require(await engine.readPhotoSyncState(folderID: id))
        #expect(!pAfterPartialOff.items.values.contains { $0.relPath.hasPrefix("pkg/") })

        // 2. Partial Pass 1 probes pkg/old1.png while pkg/old2.png fails, then owner flips OFF ->
        // setIncludeSoftwarePackages(on: false) prunes unsynced pkg/old1.png so scan/changes NEVER leaks it.
        reader.extraUnreachablePrefixes = []
        _ = await engine.scanAll(now: now.addingTimeInterval(610))
        reader.failHeaderPaths = ["pkg/old2.png"]
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: true))
        await source.syncFolderPhotos(folderID: id, serverURL: "http://127.0.0.1:1", generation: 0)
        reader.failHeaderPaths = []
        let changesBeforeOff = transport.scanChanges.count
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: false))
        let pPrunedImmediate = try #require(await engine.readPhotoSyncState(folderID: id))
        #expect(!pPrunedImmediate.items.values.contains { $0.relPath == "pkg/old1.png" })
        reader.extraUnreachablePrefixes = ["denied"]
        await source.syncFolderPhotos(folderID: id, serverURL: "http://127.0.0.1:1", generation: 0)
        let leakedAfterOff = transport.scanChanges.dropFirst(changesBeforeOff).flatMap(\.addedOrUpdated)
        #expect(!leakedAfterOff.contains { $0.relativePath == "pkg/old1.png" })
        reader.extraUnreachablePrefixes = []

        // 3. Deferred retired delivered file present in walk.deferredPaths during OFF -> ON must NOT be
        // deleted from ledger.files, and must clear excludedSoftwarePackage = nil.
        _ = await engine.scanAll(now: now.addingTimeInterval(620))
        reader.extraDeferredPaths = ["pkg/readme.md"]
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: true))
        _ = await engine.scanAll(now: now.addingTimeInterval(630))
        reader.extraDeferredPaths = []
        let rawLedger = try decodeLedger(state)
        let folders = try #require(rawLedger["folders"] as? [[String: Any]])
        let files = try #require(folders[0]["files"] as? [String: [String: Any]])
        let readmeEntry = try #require(files["pkg/readme.md"], "deferred delivered file must not be deleted on OFF->ON")
        #expect(readmeEntry["excludedSoftwarePackage"] == nil)

        // 4. Existing folder opts into photos prospectively (bootstrapZeroScanPending = true), then flips
        // software ON before bootstrap finishes while an unrelated subdir is unreachable (isWhole == false) ->
        // needsWalkBeforeFullScan MUST clear both when staying ON and when flipping ON -> OFF before bootstrap!
        transport.historyOptedIn = false
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: false))
        _ = await engine.scanAll(now: now.addingTimeInterval(640))
        #expect(await engine.setPhotoPath(id: id, enabled: false))
        #expect(await engine.setPhotoPath(id: id, enabled: true, includeHistory: false))
        // 4a. Flip ON then immediately OFF before bootstrap scan completes -> needsWalkBeforeFullScan MUST clear.
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: true))
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: false))
        let pBootstrapOff = try #require(await engine.readPhotoSyncState(folderID: id))
        #expect(pBootstrapOff.bootstrapZeroScanPending)
        #expect(!pBootstrapOff.needsWalkBeforeFullScan, "ON->OFF during bootstrapZeroScanPending must clear needsWalkBeforeFullScan")
        // 4b. Flip ON and run photo sync with unrelated unreachable subdir -> needsWalkBeforeFullScan MUST clear.
        _ = await engine.scanAll(now: now.addingTimeInterval(645))
        #expect(await engine.setIncludeSoftwarePackages(id: id, on: true))
        reader.extraUnreachablePrefixes = ["denied"]
        await source.syncFolderPhotos(folderID: id, serverURL: "http://127.0.0.1:1", generation: 0)
        reader.extraUnreachablePrefixes = []
        let pBootstrap = try #require(await engine.readPhotoSyncState(folderID: id))
        #expect(!pBootstrap.needsWalkBeforeFullScan, "bootstrapZeroScanPending must not wedge on unrelated unreachable dir")
    }
}
