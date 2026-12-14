// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CryptoKit
import Foundation
import Testing
@testable import solstone

private let day = "20260101"
private let name = "101500_300"

private func tempRoot() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("terminal-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@discardableResult
private func writeSegment(root: URL, body: Data = Data("terminal".utf8), zone: Bool = true) throws -> URL {
    let directory = root.appendingPathComponent(day).appendingPathComponent(name)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try body.write(to: directory.appendingPathComponent("tmux_main_screen.jsonl"))
    if zone {
        try Data(#"{"tz":"Asia/Kolkata","utc_offset_seconds":19800}"#.utf8)
            .write(to: TerminalSpool.zoneURL(segmentDirectory: directory))
    }
    return directory
}

private func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

private func listing(_ files: [(String, UInt64, String, String)]) throws -> IngestProtocolV3.SegmentsDay {
    let rows = files.map { #"{"name":"\#($0.0)","submitted_name":"\#($0.0)","size":\#($0.1),"sha256":"\#($0.2)","status":"\#($0.3)"}"# }
    let body = #"{"protocol_version":3,"total":1,"items":[{"key":"\#(name)","segment":"\#(name)","stream":"s","files":[\#(rows.joined(separator: ","))]}]}"#
    return try JSONDecoder().decode(IngestProtocolV3.SegmentsDay.self, from: Data(body.utf8))
}

private final class FakeTransport: TerminalUploadTransport, @unchecked Sendable {
    let lock = NSLock()
    var listings: [Result<IngestProtocolV3.SegmentsDay, Error>] = []
    var results: [UploadResult] = []
    var sources: [String?] = []
    var uploads = 0

    func getSegmentsDay(serverURL: String, day: String, source: String?) async throws -> IngestProtocolV3.SegmentsDay {
        try lock.withLock {
            sources.append(source)
            if listings.isEmpty { return IngestProtocolV3.SegmentsDay(total: 0, items: []) }
            return try listings.removeFirst().get()
        }
    }

    func prepareTerminalUpload(serverURL: String, segment: TerminalSpoolSegment, bodyURL: URL) throws -> PreparedIngestV3Upload {
        PreparedIngestV3Upload(
            request: URLRequest(url: URL(string: "http://127.0.0.1")!),
            bodyURL: bodyURL,
            stagedParts: [],
            submittedSegment: segment.segment,
            metadata: segment.zone
        )
    }

    func uploadStaged(prepared: PreparedIngestV3Upload) async -> UploadResult {
        lock.withLock {
            uploads += 1
            return results.isEmpty ? .failure(URLError(.notConnectedToInternet)) : results.removeFirst()
        }
    }
}

private func planner(root: URL, transport: FakeTransport, held: Bool = false, url: String? = "http://127.0.0.1") -> TerminalUploadPlanner {
    TerminalUploadPlanner(root: root, transport: transport, serverURL: { url }, isHeld: { held })
}

@Suite("Terminal source")
struct TerminalSourceTests {
    @Test func terminalIsOffUntilTheOwnerTurnsItOn() {
        var config = AppConfig()
        #expect(config.isTerminalEnabled == false)
        config.isTerminalEnabled = true
        #expect(config.isTerminalEnabled)
    }

    @Test func aFinishedSegmentCarriesItsFilesAndCaptureTime() throws {
        let root = try tempRoot()
        try writeSegment(root: root)
        let found = TerminalSpool.finished(root: root)
        #expect(found.count == 1)
        #expect(found[0].day == day)
        #expect(found[0].files.map(\.lastPathComponent) == ["tmux_main_screen.jsonl"])
        #expect(found[0].zone?["utc_offset_seconds"] == .integer(19800))
        #expect(found[0].zone?["tz"] == .string("Asia/Kolkata"))
    }

    @Test func aSegmentFromManyTmuxSessionsIsOneUpload() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = try writeSegment(root: root)
        try Data("{}\n".utf8).write(to: directory.appendingPathComponent("101500_desktop_activity.jsonl"))
        for index in 0..<12 {
            try Data("{}\n".utf8).write(to: directory.appendingPathComponent("tmux_session\(index)_screen.jsonl"))
        }
        let found = TerminalSpool.finished(root: root)
        #expect(found.count == 1)
        #expect(found[0].files.count == 14)
        let bodyURL = root.appendingPathComponent("body.tmp")
        _ = try IngestV3UploadRequestBuilder.build(
            baseURL: "http://journal.example",
            day: day,
            segment: name,
            selectedFiles: found[0].files,
            meta: found[0].zone,
            source: TerminalUploadPlanner.source,
            boundary: "terminal-boundary",
            bodyURL: bodyURL
        )
        let body = try String(contentsOf: bodyURL, encoding: .utf8)
        for file in found[0].files {
            #expect(body.contains("filename=\"\(file.lastPathComponent)\""))
        }
    }

    @Test func aSegmentWhoseFinishHasNotCompletedIsNotDeliverable() throws {
        let root = try tempRoot()
        let directory = try writeSegment(root: root, zone: false)
        let meta = directory.deletingLastPathComponent().appendingPathComponent("101500.incomplete.meta")
        try Data("{}".utf8).write(to: meta)
        #expect(TerminalSpool.finished(root: root).isEmpty)
        try FileManager.default.removeItem(at: meta)
        #expect(TerminalSpool.finished(root: root).count == 1)
    }

    @Test func unfinishedAndForeignEntriesAreIgnored() throws {
        let root = try tempRoot()
        let dayURL = root.appendingPathComponent(day)
        for other in ["101500.incomplete", "101500_300.failed", "notes"] {
            try FileManager.default.createDirectory(at: dayURL.appendingPathComponent(other), withIntermediateDirectories: true)
        }
        #expect(TerminalSpool.finished(root: root).isEmpty)
    }

    @Test func tmuxLookupPrefersKnownPathsThenTheLoginShell() {
        #expect(TerminalTmuxLocator.locate(isExecutable: { $0 == "/usr/local/bin/tmux" }, loginShellLookup: { nil }) == "/usr/local/bin/tmux")
        #expect(TerminalTmuxLocator.locate(isExecutable: { $0 == "/nix/bin/tmux" }, loginShellLookup: { "/nix/bin/tmux\n" }) == "/nix/bin/tmux")
        #expect(TerminalTmuxLocator.locate(isExecutable: { _ in false }, loginShellLookup: { "/nix/bin/tmux" }) == nil)
        #expect(TerminalTmuxLocator.locate(isExecutable: { _ in true }, loginShellLookup: { nil }) != nil)
    }

    @Test func aCellarTmuxIsStartedThroughHomebrewsLinkToIt() {
        let cellar = "/opt/homebrew/Cellar/tmux/3.8/bin/tmux"
        let links = ["/opt/homebrew/bin/tmux": cellar]
        let resolve: (String) -> String = { links[$0] ?? $0 }
        #expect(TerminalTmuxLocator.stableLink(to: cellar, isExecutable: { _ in true }, resolve: resolve) == "/opt/homebrew/bin/tmux")
        // A tmux no well-known link points at stays as it was found.
        #expect(TerminalTmuxLocator.stableLink(to: "/nix/bin/tmux", isExecutable: { _ in true }, resolve: resolve) == "/nix/bin/tmux")
        #expect(TerminalTmuxLocator.stableLink(to: cellar, isExecutable: { _ in false }, resolve: resolve) == cellar)
    }

    @Test func theOwnersSettingsFileReachesTheHelperWithoutAMoveAndABadKeyKeepsItsDefault() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let owner = directory.appendingPathComponent("terminal-settings.json")
        let copy = directory.appendingPathComponent("helper-settings.json")
        #expect(TerminalSettingsFile.forHelper(owner: owner, copy: copy) == nil)
        try Data(#"{"output_sessions":["agent-*"],"segment_interval":0,"future":1}"#.utf8).write(to: owner)
        let handed = try #require(TerminalSettingsFile.forHelper(owner: owner, copy: copy))
        let settings = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: handed)) as? [String: Any])
        #expect(settings["output_sessions"] as? [String] == ["agent-*"])
        #expect(settings.count == 1)
        try Data("not json".utf8).write(to: owner)
        #expect(TerminalSettingsFile.forHelper(owner: owner, copy: copy) == nil)
    }

    @Test func helperEventsAreParsedWhateverTheKeyOrder() {
        #expect(TerminalHelperEvent.parse(Data(#"{"version":"1","event":"ready"}"#.utf8)) == .ready)
        #expect(TerminalHelperEvent.parse(Data(#"{"tmux":"missing","event":"health"}"#.utf8)) == .tmuxHealth(found: false))
        #expect(TerminalHelperEvent.parse(Data(#"{"day":"1","dir":"/x","event":"segment","segment":"s"}"#.utf8)) == .segment)
        #expect(TerminalHelperEvent.parse(Data("garbage".utf8)) == nil)
    }

    @Test func linesSplitAcrossReadsAreJoined() {
        var buffer = TerminalLineBuffer()
        #expect(buffer.append(Data("ab".utf8)).isEmpty)
        #expect(buffer.append(Data("c\nd\ne".utf8)) == [Data("abc".utf8), Data("d".utf8)])
    }

    @Test func aHeldPassSendsNothing() async throws {
        let root = try tempRoot()
        let directory = try writeSegment(root: root)
        let transport = FakeTransport()
        await planner(root: root, transport: transport, held: true).planAndUpload()
        #expect(transport.uploads == 0)
        #expect(FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func withNoRouteToTheJournalNothingMoves() async throws {
        let root = try tempRoot()
        try writeSegment(root: root)
        let transport = FakeTransport()
        await planner(root: root, transport: transport, url: nil).planAndUpload()
        #expect(transport.uploads == 0)
        #expect(transport.sources.isEmpty)
    }

    @Test func aFailedUploadKeepsTheSegment() async throws {
        let root = try tempRoot()
        let directory = try writeSegment(root: root)
        let transport = FakeTransport()
        await planner(root: root, transport: transport).planAndUpload()
        #expect(transport.uploads == 1)
        #expect(transport.sources == [TerminalUploadPlanner.source])
        #expect(FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func aRowProvingEveryFileRemovesTheSegmentUnsent() async throws {
        let root = try tempRoot()
        let body = Data("terminal".utf8)
        let directory = try writeSegment(root: root, body: body)
        let transport = FakeTransport()
        transport.listings = [.success(try listing([("tmux_main_screen.jsonl", UInt64(body.count), digest(body), "present")]))]
        await planner(root: root, transport: transport).planAndUpload()
        #expect(transport.uploads == 0)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        #expect(!FileManager.default.fileExists(atPath: TerminalSpool.zoneURL(segmentDirectory: directory).path))
    }

    @Test func aRowThatDoesNotProveEveryFileIsSentAnyway() async throws {
        let root = try tempRoot()
        let body = Data("terminal".utf8)
        let directory = try writeSegment(root: root, body: body)
        for row in [
            ("tmux_main_screen.jsonl", UInt64(body.count), digest(body), "missing"),
            ("tmux_main_screen.jsonl", UInt64(body.count), digest(Data("other".utf8)), "present"),
            ("other.jsonl", UInt64(body.count), digest(body), "present"),
        ] {
            let transport = FakeTransport()
            transport.listings = [.success(try listing([row]))]
            await planner(root: root, transport: transport).planAndUpload()
            #expect(transport.uploads == 1, "\(row)")
            #expect(FileManager.default.fileExists(atPath: directory.path))
        }
    }

    @Test func removeClearsUnsendableCountForJournalHoldsAllAndSegmentRemoved() async throws {
        final class LockedClock: @unchecked Sendable {
            private let lock = NSLock()
            private var value: Date
            init(_ initial: Date) { self.value = initial }
            func get() -> Date { lock.withLock { value } }
            func advance(_ seconds: TimeInterval) { lock.withLock { value.addTimeInterval(seconds) } }
        }
        final class TogglePrepareTransport: TerminalUploadTransport, @unchecked Sendable {
            let lock = NSLock()
            var failPrepare = true
            var listingAnswer = IngestProtocolV3.SegmentsDay(total: 0, items: [])
            var uploadOutcome: UploadResult = .failure(
                UploadError.serverError(IngestServerError(statusCode: 409, reasonCode: "segment_removed", bodyStatus: nil))
            )

            func getSegmentsDay(serverURL: String, day: String, source: String?) async throws -> IngestProtocolV3.SegmentsDay {
                lock.withLock { listingAnswer }
            }
            func prepareTerminalUpload(serverURL: String, segment: TerminalSpoolSegment, bodyURL: URL) throws -> PreparedIngestV3Upload {
                let shouldFail = lock.withLock { failPrepare }
                if shouldFail { throw CocoaError(.fileReadUnknown) }
                return PreparedIngestV3Upload(
                    request: URLRequest(url: URL(string: "http://127.0.0.1")!),
                    bodyURL: bodyURL, stagedParts: [], submittedSegment: segment.segment, metadata: segment.zone
                )
            }
            func uploadStaged(prepared: PreparedIngestV3Upload) async -> UploadResult {
                lock.withLock { uploadOutcome }
            }
        }

        // Case 1: unsendable cleared when journalHoldsAll removes segment on a later pass.
        let root1 = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root1) }
        let body = Data("terminal".utf8)
        _ = try writeSegment(root: root1, body: body)
        let t1 = TogglePrepareTransport()
        let counts1 = LockedCounts()
        let clock1 = LockedClock(Date(timeIntervalSince1970: 1_800_000_000))
        let p1 = TerminalUploadPlanner(
            root: root1, transport: t1, serverURL: { "http://127.0.0.1" }, isHeld: { false },
            now: { clock1.get() }, reportUnsendable: { counts1.append($0) }
        )
        await p1.planAndUpload()
        #expect(counts1.values == [1])
        clock1.advance(4000)
        t1.lock.withLock {
            t1.listingAnswer = try! listing([("tmux_main_screen.jsonl", UInt64(body.count), digest(body), "present")])
        }
        await p1.planAndUpload()
        #expect(counts1.values == [1, 0])

        // Case 2: unsendable cleared when segmentRemoved removes segment.
        let root2 = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root2) }
        let body2 = Data("terminal".utf8)
        _ = try writeSegment(root: root2, body: body2)
        let t2 = TogglePrepareTransport()
        let counts2 = LockedCounts()
        let clock2 = LockedClock(Date(timeIntervalSince1970: 1_800_000_000))
        let p2 = TerminalUploadPlanner(
            root: root2, transport: t2, serverURL: { "http://127.0.0.1" }, isHeld: { false },
            now: { clock2.get() }, reportUnsendable: { counts2.append($0) }
        )
        await p2.planAndUpload()
        #expect(counts2.values == [1])
        clock2.advance(4000)
        t2.lock.withLock { t2.failPrepare = false }
        await p2.planAndUpload()
        #expect(counts2.values == [1, 0])
    }

    @Test @MainActor func repeatedStartFailuresEscalateToFailedSurviveReconcileAndRecoverOnRetryNow() async throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let missingHelper = root.appendingPathComponent("does-not-exist-helper")
        let transport = FakeTransport()
        let uploadPlanner = planner(root: root, transport: transport, url: nil)
        var enabled = true
        let source = TerminalSource(
            helperURL: missingHelper,
            spool: root,
            planner: uploadPlanner,
            isEnabled: { enabled },
            isPaused: { false },
            oldAppInstalled: { false },
            locateTmux: { "/bin/true" }
        )
        for attempt in 1...TerminalSource.maxAutomaticRestarts {
            source.reconcile()
            for _ in 0..<80 {
                if !source.isProbingForTesting && source.failureCountForTesting >= attempt { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            #expect(source.failureCountForTesting == attempt)
        }
        #expect(source.state == .failed)
        // Subsequent cadence reconcile() must NOT flap .failed back to .restarting/.running.
        source.reconcile()
        try await Task.sleep(for: .milliseconds(50))
        #expect(source.state == .failed)

        // Direct owner retryNow() resets failures and re-attempts start cleanly.
        source.retryNow()
        for _ in 0..<80 {
            if !source.isProbingForTesting && source.failureCountForTesting >= 1 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(source.failureCountForTesting == 1)
        #expect(source.state == .restarting)

        // Turning off also resets failures cleanly.
        enabled = false
        source.reconcile()
        #expect(source.state == .off)
        #expect(source.failureCountForTesting == 0)
        await source.shutdown()
    }

    @Test @MainActor func repeatedHelperExitsEscalateToFailedAndRecoverOnRetryNow() async throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let exitingHelper = URL(fileURLWithPath: "/usr/bin/false")
        let transport = FakeTransport()
        let uploadPlanner = planner(root: root, transport: transport, url: nil)
        let source = TerminalSource(
            helperURL: exitingHelper,
            spool: root,
            planner: uploadPlanner,
            isEnabled: { true },
            isPaused: { false },
            oldAppInstalled: { false },
            locateTmux: { "/bin/true" }
        )
        for attempt in 1...TerminalSource.maxAutomaticRestarts {
            source.reconcile()
            for _ in 0..<120 {
                if !source.isProbingForTesting && source.failureCountForTesting >= attempt { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            #expect(source.failureCountForTesting == attempt)
        }
        #expect(source.state == .failed)
        source.retryNow()
        for _ in 0..<120 {
            if !source.isProbingForTesting && source.failureCountForTesting >= 1 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(source.failureCountForTesting == 1)
        #expect(source.state == .restarting)
        await source.shutdown()
    }
}

private final class LockedCounts: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Int] = []
    func append(_ value: Int) { lock.withLock { items.append(value) } }
    var values: [Int] { lock.withLock { items } }
}
