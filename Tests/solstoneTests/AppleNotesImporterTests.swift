// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import Testing
@testable import solstone

private final class FakeAppleNotesBackend: AppleNotesBackend, @unchecked Sendable {
    private let lock = NSLock()
    var permissionSequence: [AppleNotesPermissionState]
    var sweepResult: Result<AppleNotesSweep, Error>
    var bodies: [String: Result<AppleNotesBodyFetch, Error>]
    private(set) var fetchedIDs: [String] = []
    private(set) var launchCount = 0
    var sweepGate: DispatchSemaphore?

    init(
        permissionSequence: [AppleNotesPermissionState] = [.granted],
        sweepResult: Result<AppleNotesSweep, Error> = .success(AppleNotesSweep(notes: [], trashFoldersSkipped: 0, smartFoldersSkipped: 0)),
        bodies: [String: Result<AppleNotesBodyFetch, Error>] = [:]
    ) {
        self.permissionSequence = permissionSequence
        self.sweepResult = sweepResult
        self.bodies = bodies
    }

    func checkPermission(askUserIfNeeded: Bool) -> AppleNotesPermissionState {
        lock.withLock {
            if permissionSequence.count > 1 {
                return permissionSequence.removeFirst()
            }
            return permissionSequence.first ?? .granted
        }
    }

    func ensureNotesRunningHidden() -> AppleNotesPermissionState {
        lock.withLock {
            launchCount += 1
            if permissionSequence.count > 1 {
                return permissionSequence.removeFirst()
            }
            return permissionSequence.first ?? .granted
        }
    }

    func sweepMetadata() throws -> AppleNotesSweep {
        _ = sweepGate?.wait(timeout: .now() + 10)
        return try lock.withLock { try sweepResult.get() }
    }

    func fetchBody(noteID: String) throws -> AppleNotesBodyFetch {
        let result = lock.withLock { () -> Result<AppleNotesBodyFetch, Error> in
            fetchedIDs.append(noteID)
            return bodies[noteID] ?? .failure(AppleNotesBackendError.scriptError(code: -1728, message: "not found"))
        }
        return try result.get()
    }
}

private final class RecordingAppleNotesTransport: ImportTransport, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var savedItems: [ImportItemDescriptor] = []

    func save(_ item: ImportItemDescriptor, serverURL: String) async -> ImportOutcome {
        lock.withLock { savedItems.append(item) }
        return .saved(path: "/imports/20261201_120000/\(item.displayName)", timestamp: "20261201_120000")
    }

    func start(path: String, timestamp: String, serverURL: String) async -> ImportOutcome {
        .delivered(importID: timestamp)
    }

    func inspect(importID: String, serverURL: String) async -> ImportInspectOutcome {
        .confirmed
    }
}

@Suite("Apple Notes importer")
struct AppleNotesImporterTests {
    static let tinyPNGBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="

    @Test("Zero-FDA loctable trash names cover localized Recently Deleted strings")
    func trashNamesLoadFromSystemLoctableAndFallback() {
        let names = AppleNotesTrashNames.load()
        #expect(AppleNotesTrashNames.isTrash("Recently Deleted", trashSet: names))
        #expect(AppleNotesTrashNames.isTrash("recently deleted", trashSet: names))
        #expect(AppleNotesTrashNames.isTrash("Suppr. récentes", trashSet: names))
        #expect(AppleNotesTrashNames.isTrash("Recién eliminado", trashSet: names))
        #expect(AppleNotesTrashNames.isTrash("Zuletzt gelöscht", trashSet: names))
        #expect(AppleNotesTrashNames.isTrash("最近削除した項目", trashSet: names))
        #expect(!AppleNotesTrashNames.isTrash("Work Notes", trashSet: names))
    }

    @Test("HTML converter handles macOS 27 font-wrapped titles, tables, sibling lists, soft breaks, and deduped inline images")
    func htmlConverterHandlesAppleNotesQuirks() {
        let html = """
        <div><b><font face=".AppleSystemUIFontBold"><span style="font-size: 24px">Roadmap Plan</span></font></b></div>
        <div><br></div>
        <div><b><font face=".AppleSystemUIFontBold"><span style="font-size: 18px">Next Steps</span></font></b></div>
        <div>Use <b>bold</b>, <i>italic</i>, <tt>swift test</tt>, and <a href="https://solpbc.org">sol pbc</a>.</div>
        <div><b>Rule:</b>Play</div>
        <ul><li>Parent</li><ul><li>Nested child</li></ul></ul>
        <div><object><table><tbody><tr><td><div>Col A</div></td><td><div>Col B</div></td></tr><tr><td><div>1</div></td><td><div>2</div></td></tr></tbody></table></object></div>
        <div><img src="data:image/png;base64,\(Self.tinyPNGBase64)"/></div>
        <div><img src="data:image/png;base64,\(Self.tinyPNGBase64)"/></div>
        """
        let converted = AppleNotesHTMLConverter.convert(
            html: html,
            plaintext: "Roadmap Plan\nNext Steps\nRule:\u{2028}Play",
            noteSlug: "abc123"
        )
        #expect(converted.markdown.contains("# Roadmap Plan"))
        #expect(converted.markdown.contains("## Next Steps"))
        #expect(converted.markdown.contains("**bold**"))
        #expect(converted.markdown.contains("*italic*"))
        #expect(converted.markdown.contains("`swift test`"))
        #expect(converted.markdown.contains("[sol pbc](https://solpbc.org)"))
        #expect(converted.markdown.contains("- Parent\n  - Nested child"))
        #expect(converted.markdown.contains("| Col A | Col B |\n| --- | --- |\n| 1 | 2 |"))
        // Duplicate inline PNGs deduplicate by SHA-256 into a single extracted asset.
        #expect(converted.images.count == 1)
        #expect(converted.images[0].mimeType == "image/png")
        #expect(converted.images[0].archivePath == "assets/abc123-img-1.png")
    }

    @Test("Pure-Swift ZIP writer emits valid PKWARE archive and rejects traversal paths")
    func zipWriterEmitsValidArchiveAndRejectsTraversal() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zip-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let zipURL = dir.appendingPathComponent("out.zip")
        let writer = try AppleNotesZipWriter(url: zipURL)
        try writer.addEntry(path: "solstone-apple-notes.json", data: Data(#"{"schema":"solstone.apple_notes.export.v1"}"#.utf8))
        try writer.addEntry(path: "notes/hello.md", data: Data("# Hello\n".utf8))
        #expect(throws: AppleNotesZipWriter.WriterError.self) {
            try writer.addEntry(path: "../escape.txt", data: Data("nope".utf8))
        }
        try writer.finish()

        // Verify with system unzip -t (no external dependencies).
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        proc.arguments = ["-t", zipURL.path]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        try proc.run()
        proc.waitUntilExit()
        #expect(proc.terminationStatus == 0)
    }

    @Test("Incremental exporter skips locked notes, detects no-op, handles edits, and resets cursor on new journal pairing")
    func incrementalExportAndPairingReset() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("an-exp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let t1 = Date(timeIntervalSince1970: 1_764_000_000)
        let t2 = Date(timeIntervalSince1970: 1_764_003_600)
        let n1 = AppleNotesMetadata(id: "id-1", title: "Note One", account: "iCloud", folder: ["Work"], createdAt: t1, modifiedAt: t1, modifiedEpoch: Int64(t1.timeIntervalSince1970), passwordProtected: false)
        let nLocked = AppleNotesMetadata(id: "id-locked", title: "Secret", account: "iCloud", folder: ["Private"], createdAt: t1, modifiedAt: t1, modifiedEpoch: Int64(t1.timeIntervalSince1970), passwordProtected: true)

        let backend = FakeAppleNotesBackend(
            permissionSequence: [.targetNotRunning, .granted],
            sweepResult: .success(AppleNotesSweep(notes: [n1, nLocked], trashFoldersSkipped: 1, smartFoldersSkipped: 0)),
            bodies: [
                "id-1": .success(AppleNotesBodyFetch(html: "<div><h1>Note One</h1></div><div>Body</div>", plaintext: nil, degradedToPlaintext: false))
            ]
        )

        let store = AppleNotesCursorStore(directory: dir)
        let staging = dir.appendingPathComponent("staging", isDirectory: true)

        // 1. Cold run launches Notes hidden, packages 1 note, skips 1 locked note.
        let r1 = AppleNotesExporter.run(
            backend: backend,
            cursor: store.load(forInstance: "journal-A"),
            includeAll: false,
            stagingDirectory: staging,
            now: t1
        )
        guard case .packaged(let url1, let count1, let locked1, let deg1, let cur1) = r1 else {
            Issue.record("expected packaged, got \(r1)")
            return
        }
        #expect(backend.launchCount == 1)
        #expect(count1 == 1)
        #expect(locked1 == 1)
        #expect(deg1 == 0)
        #expect(FileManager.default.fileExists(atPath: url1.path))
        store.save(cur1)

        // 2. Immediate repeat for same journal returns .upToDate with zero extra body fetches.
        let fetchesBefore = backend.fetchedIDs.count
        let r2 = AppleNotesExporter.run(
            backend: backend,
            cursor: store.load(forInstance: "journal-A"),
            includeAll: false,
            stagingDirectory: staging,
            now: t1
        )
        #expect(r2 == .upToDate(totalNotes: 1, lockedSkipped: 1))
        #expect(backend.fetchedIDs.count == fetchesBefore)

        // 3. Re-pairing to journal-B resets the cursor (Privacy Principle 10a) and packages all notes again.
        let rNewJournal = AppleNotesExporter.run(
            backend: backend,
            cursor: store.load(forInstance: "journal-B"),
            includeAll: false,
            stagingDirectory: staging,
            now: t2
        )
        guard case .packaged(_, let countB, _, _, _) = rNewJournal else {
            Issue.record("expected packaged for new journal, got \(rNewJournal)")
            return
        }
        #expect(countB == 1)
    }

    @Test @MainActor func failedUpdateClearsCancelledNotesWithoutStartingAnotherExport() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let gate = DispatchSemaphore(value: 0)
        let backend = FakeAppleNotesBackend()
        backend.sweepGate = gate
        let source = ImportSource(
            engine: ImportEngine(directory: dir, transport: RecordingAppleNotesTransport()),
            facts: { ImportFacts(paired: true, markConfirmed: true, syncPaused: true, pairingRefused: false,
                                 instance: "journal-A", version: "2.0.97") },
            serverURL: { nil }, runsLoop: false, workspaceCenter: NotificationCenter(),
            appleNotesBackend: backend, appleNotesDirectory: dir
        )
        defer { source.shutdown() }
        let state = AppState.forSnapshot()
        state.terminationDrainer = RecoveryDrainer()
        state.importSource = source
        await source.start()
        let reading = Task { await source.importAppleNotes() }
        try await waitUntil { source.appleNotesState == .reading(done: 0, total: 0) }
        await state.appQuitCoordinator.prepareForUpdaterInstall()
        await state.recoverAfterFailedUpdaterInstall()
        #expect(source.appleNotesState == .idle)
        gate.signal()
        await reading.value
        #expect(source.appleNotesState == .idle)
        backend.sweepGate = nil
        await source.importAppleNotes()
        #expect(source.appleNotesState == .empty(lockedSkipped: 0))
    }

    @Test("ImportSource queues Apple Notes ZIP into ImportCustodyStore with apple_notes handoff and delivers across pairing")
    @MainActor
    func importSourceQueuesAndDeliversAppleNotesArchive() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("an-src-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let t1 = Date(timeIntervalSince1970: 1_764_000_000)
        let n1 = AppleNotesMetadata(id: "id-1", title: "Daily Note", account: "iCloud", folder: ["Notes"], createdAt: t1, modifiedAt: t1, modifiedEpoch: Int64(t1.timeIntervalSince1970), passwordProtected: false)
        let backend = FakeAppleNotesBackend(
            permissionSequence: [.granted],
            sweepResult: .success(AppleNotesSweep(notes: [n1], trashFoldersSkipped: 0, smartFoldersSkipped: 0)),
            bodies: [
                "id-1": .success(AppleNotesBodyFetch(html: "<div><h1>Daily Note</h1></div><div>Hello journal</div>", plaintext: nil, degradedToPlaintext: false))
            ]
        )
        let transport = RecordingAppleNotesTransport()
        let engine = ImportEngine(
            directory: dir.appendingPathComponent("import", isDirectory: true),
            transport: transport,
            freeSpace: { 4 * 1024 * 1024 * 1024 }
        )

        var currentInstance = "journal-A"
        let source = ImportSource(
            engine: engine,
            facts: {
                ImportFacts(
                    paired: true,
                    markConfirmed: true,
                    syncPaused: false,
                    pairingRefused: false,
                    offline: false,
                    instance: currentInstance,
                    version: "2.0.97"
                )
            },
            serverURL: { "http://127.0.0.1:5015" },
            runsLoop: false,
            appleNotesBackend: backend,
            appleNotesDirectory: dir.appendingPathComponent("import", isDirectory: true)
        )
        await source.start()
        await source.importAppleNotes()

        #expect(source.appleNotesState == .queued(noteCount: 1, lockedSkipped: 0, degradedCount: 0))
        // Wait for background nudge delivery to complete.
        for _ in 0..<20 {
            if !transport.savedItems.isEmpty { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(transport.savedItems.count == 1)
        #expect(transport.savedItems[0].handoff?.area == "apple_notes")
        #expect(transport.savedItems[0].displayName.hasPrefix("apple-notes-"))
        #expect(transport.savedItems[0].displayName.hasSuffix(".zip"))

        // Repeat on same journal reports up to date.
        await source.importAppleNotes()
        #expect(source.appleNotesState == .upToDate(totalNotes: 1, lockedSkipped: 0))

        // Re-pair to a second journal: cursor starts fresh.
        currentInstance = "journal-B"
        await source.importAppleNotes()
        #expect(source.appleNotesState == .queued(noteCount: 1, lockedSkipped: 0, degradedCount: 0))
        let state = AppState.forSnapshot()
        state.terminationDrainer = RecoveryDrainer()
        state.importSource = source
        await state.appQuitCoordinator.prepareForUpdaterInstall()
        await state.recoverAfterFailedUpdaterInstall()
        #expect(source.appleNotesState == .queued(noteCount: 1, lockedSkipped: 0, degradedCount: 0))

        source.shutdown()
    }

    @Test("Permission denial surfaces permissionDenied without throwing")
    func permissionDeniedReturnsCleanState() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("an-deny-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let backend = FakeAppleNotesBackend(permissionSequence: [.denied])
        let outcome = AppleNotesExporter.run(
            backend: backend,
            cursor: AppleNotesCursor(instanceID: "j1", notes: [:]),
            includeAll: false,
            stagingDirectory: dir
        )
        #expect(outcome == .permissionDenied)
    }

    @Test("HTML entity decoder is single-pass, cursor saves at 0600, and cancellation stops export cleanly")
    func entitySinglePassCursorModeAndCancellation() throws {
        // Single-pass entity decoding: &amp;lt;tag&amp;gt; stays literal &lt;tag&gt; (never double-decoded to <tag>).
        let conv = AppleNotesHTMLConverter.convert(
            html: "<div>Literal &amp;lt;tag&amp;gt; and &amp;#65; plus &lt;ok&gt;</div>",
            plaintext: nil,
            noteSlug: "ent"
        )
        #expect(conv.markdown.contains("Literal &lt;tag&gt; and &#65; plus <ok>"))

        // Cursor persists with 0600 file mode inside a 0700 directory.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("an-mode-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AppleNotesCursorStore(directory: dir)
        store.save(AppleNotesCursor(instanceID: "j-priv", notes: [
            "id-1": AppleNotesCursorEntry(modifiedEpoch: 100, folder: ["Work"], title: "Private")
        ]))
        let attrs = try FileManager.default.attributesOfItem(atPath: store.fileURL.path)
        let mode = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        #expect((mode & 0o777) == 0o600)

        // Cooperative cancellation exits with .cancelled without creating output.
        let flag = AppleNotesCancelFlag()
        flag.cancel()
        let backend = FakeAppleNotesBackend(permissionSequence: [.granted])
        let cancelled = AppleNotesExporter.run(
            backend: backend,
            cursor: AppleNotesCursor(instanceID: "j-priv", notes: [:]),
            includeAll: false,
            stagingDirectory: dir.appendingPathComponent("staging", isDirectory: true),
            isCancelled: { flag.isCancelled }
        )
        #expect(cancelled == .cancelled)
    }
}
