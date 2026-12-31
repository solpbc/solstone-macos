// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Darwin
import Foundation
import Observation
import os
import Synchronization
import Testing
@testable import solstone

@Suite("Screenshots")
struct ScreenshotLogicTests {
    private let denver = TimeZone(secondsFromGMT: -7 * 3600)!

    private func moment(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int) -> Date {
        let calendar = ScreenshotCalendar.gregorian(in: denver)
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
    }

    @Test func stampMatchesTheGoldenMoment() {
        let stamp = ScreenshotStamp(date: moment(2026, 11, 3, 14, 32, 7), timeZone: denver)
        #expect(stamp.rfc3339 == "2026-11-03T14:32:07-07:00")
        #expect(stamp.day == "20261103")
        #expect(stamp.segment == "143207_1")
        let utc = ScreenshotStamp(date: Date(timeIntervalSince1970: 1793836800), timeZone: TimeZone(secondsFromGMT: 0)!)
        #expect(utc.rfc3339 == "2026-11-05T00:00:00Z")
        #expect(utc.day == "20261105")
        #expect(utc.segment == "000000_1")
    }

    @Test func spanStartsMatchTheCalendar() {
        let now = moment(2026, 11, 10, 15, 0, 0)
        let calendar = ScreenshotCalendar.gregorian(in: denver)
        let today = calendar.startOfDay(for: now)
        #expect(ScreenshotSpan.last30Days.start(now: now, timeZone: denver) == calendar.date(byAdding: .day, value: -30, to: today))
        #expect(ScreenshotSpan.last6Months.start(now: now, timeZone: denver) == calendar.date(byAdding: .month, value: -6, to: today))
        #expect(ScreenshotSpan.lastYear.start(now: now, timeZone: denver) == calendar.date(byAdding: .year, value: -1, to: today))
        #expect(ScreenshotSpan.fromToday.start(now: now, timeZone: denver) == today)
        let everything = ScreenshotSpan.everything.start(now: now, timeZone: denver)
        #expect(calendar.component(.year, from: everything) == 1900)
        #expect(ScreenshotSpan.allCases.map(\.label) == [
            "the last 30 days", "the last 6 months", "the last year", "all of it", "nothing from before today",
        ])
    }

    @Test func acceptedBytesArePngJpegAndWebpOnly() {
        #expect(ScreenshotBytes.kind(header: ScreenshotBytes.pngHeader(width: 2, height: 3)) == .png)
        #expect(ScreenshotBytes.pixelCount(data: ScreenshotBytes.pngHeader(width: 2, height: 3)) == 6)
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xC0, 0x00, 0x0B, 0x08, 0x00, 0x02, 0x00, 0x03, 0x01, 0x01, 0x11, 0x00])
        #expect(ScreenshotBytes.kind(header: jpeg) == .jpeg)
        #expect(ScreenshotBytes.pixelCount(data: jpeg) == 6)
        var webp = Data(count: 30)
        webp.replaceSubrange(0..<4, with: Array("RIFF".utf8))
        webp.replaceSubrange(8..<12, with: Array("WEBP".utf8))
        webp.replaceSubrange(12..<16, with: Array("VP8X".utf8))
        webp[24] = 1
        webp[27] = 3
        #expect(ScreenshotBytes.kind(header: webp) == .webp)
        #expect(ScreenshotBytes.pixelCount(data: webp) == 8)
        #expect(ScreenshotBytes.kind(header: Data([0, 0, 0, 0x18, 0x66, 0x74, 0x79, 0x70, 0x68, 0x65, 0x69, 0x63])) == .heic)
        #expect(ScreenshotBytes.kind(header: Data("GIF89a".utf8)) == .gif)
        #expect(ScreenshotBytes.kind(header: Data("%PDF".utf8)) == .pdf)
        #expect(ScreenshotBytes.kind(header: Data([0x49, 0x49, 0x2A, 0x00])) == .tiff)
        #expect(ScreenshotBytes.uploadName(kind: .jpeg, fileExtension: "jpeg") == "screenshot_screen.jpeg")
        #expect(ScreenshotBytes.uploadName(kind: .jpeg, fileExtension: "jpg") == "screenshot_screen.jpg")
        #expect(ScreenshotBytes.uploadName(kind: .heic, fileExtension: "heic") == "screenshot_screen.png")
        #expect(ScreenshotBytes.uploadName(kind: .pdf, fileExtension: "pdf") == "screenshot_screen.png")
        #expect(ScreenshotBytes.refused(byteCount: ScreenshotBytes.maxBytes + 1, pixelCount: 1, kind: .png))
        #expect(ScreenshotBytes.refused(byteCount: 10, pixelCount: ScreenshotBytes.maxPixels + 1, kind: .png))
        #expect(!ScreenshotBytes.refused(byteCount: 10, pixelCount: nil, kind: .png))
        #expect(!ScreenshotBytes.refused(byteCount: ScreenshotBytes.maxBytes + 1, pixelCount: nil, kind: .heic))
    }

    @Test func folderLineKeepsTheLastThreeParts() {
        #expect(ScreenshotPaths.folderLine(path: "/Users/a/Desktop", home: "/Users/a") == "Desktop")
        #expect(ScreenshotPaths.folderLine(path: "/Users/a/Pictures/Screenshots", home: "/Users/a") == "Pictures › Screenshots")
        #expect(ScreenshotPaths.folderLine(path: "/Users/a/Library/Cloud/OneDrive/Pictures/Screenshots", home: "/Users/a") == "OneDrive › Pictures › Screenshots")
    }

    @Test func pauseIncludesTheStartAndNotTheResume() {
        let start = moment(2026, 11, 10, 12, 0, 0)
        let end = moment(2026, 11, 10, 13, 0, 0)
        let window = [ScreenshotPauseWindow(start: start, end: end, expiration: end)]
        #expect(ScreenshotPause.excludes(start, windows: window))
        #expect(!ScreenshotPause.excludes(end, windows: window))
        #expect(ScreenshotPause.excludes(start.addingTimeInterval(60), windows: window))
    }

    @Test func aScreenCapturePlistBoolReadsTrue() throws {
        let data = try PropertyListSerialization.data(fromPropertyList: true, format: .binary, options: 0)
        #expect(ScreenshotMac.plistBool(data))
        #expect(!ScreenshotMac.plistBool(Data("no".utf8)))
    }

    @Test func theTileBeforeAllowAsksAndDoesNotPretendToBeOn() {
        var facts = ScreenshotFacts()
        facts.folderName = "Desktop"
        let tile = presentScreenshots(facts)
        #expect(tile.state == .readyToSetUp)
        #expect(tile.subline == nil)
        #expect(tile.action == .allowScreenshotFolder)
        #expect(tile.switchOn == false)
        #expect(tile.pageNotice == ScreenshotCopy.needsFolder("Desktop"))
    }

    @Test func beforeAllowTheFolderSentenceStandsBesideTheAsk() {
        var facts = ScreenshotFacts()
        #expect(presentScreenshots(facts).leavesAlone == ScreenshotCopy.desktopStays("Desktop"))
        #expect(ScreenshotSnapshot.notSetUp.leavesAlone == ScreenshotCopy.desktopStays("Desktop"))
        facts.folderIsDesktop = false
        facts.folderName = "Screenshots"
        #expect(presentScreenshots(facts).leavesAlone == ScreenshotCopy.folderStays("Screenshots"))
    }

    @Test func noAtThePromptIsNotAFaultAndAccessTakenAwayIs() {
        var facts = ScreenshotFacts()
        facts.consented = true
        facts.enabled = true
        facts.access = .denied
        facts.accessHeld = false
        let declined = presentScreenshots(facts)
        #expect(declined.state == .readyToSetUp)
        #expect(declined.subline == nil)
        #expect(declined.switchOn == false)
        #expect(declined.pageNotice == ScreenshotCopy.accessOff("Desktop"))
        #expect(declined.action == .openScreenshotSettings)
        facts.accessHeld = true
        let revoked = presentScreenshots(facts)
        #expect(revoked.state == .needsAttention)
        #expect(revoked.subline == ScreenshotCopy.accessOff("Desktop"))
        #expect(revoked.action == .openScreenshotSettings)
    }

    @Test func aCountThatFailedWaitsToBeSetUp() {
        var facts = ScreenshotFacts()
        facts.consented = true
        facts.enabled = true
        facts.count = .failed
        let failed = presentScreenshots(facts)
        #expect(failed.state == .readyToSetUp)
        #expect(failed.subline == ScreenshotCopy.chooseHowFar)
        #expect(failed.pageNotice == ScreenshotCopy.couldntCount)
        #expect(failed.action == .retryScreenshotCount)
        #expect(failed.showChooser)
    }

    @Test func bringingInCountingAndAMissingCapability() {
        var facts = ScreenshotFacts()
        facts.consented = true
        facts.enabled = true
        facts.confirmed = true
        facts.backlogOpen = true
        facts.done = 2
        facts.total = 9
        facts.paired = true
        let bringing = presentScreenshots(facts)
        #expect(bringing.subline == ScreenshotCopy.tileProgress(done: 2, total: 9))
        #expect(bringing.pageNotice == ScreenshotCopy.pageProgress(done: 2, total: 9))
        #expect(bringing.state == .on)

        facts.done = 0
        facts.total = 1
        let single = presentScreenshots(facts)
        #expect(single.subline == ScreenshotCopy.tileProgress(done: 0, total: 1))
        #expect(single.pageNotice == ScreenshotCopy.pageProgress(done: 0, total: 1))
        #expect(single.state == .on)

        facts.done = 2
        facts.total = 9

        facts.paired = false
        let unpaired = presentScreenshots(facts)
        #expect(unpaired.subline == "from Desktop")
        #expect(unpaired.pageNotice == nil)

        facts.paired = true
        facts.waiting = 7
        #expect(!presentScreenshots(facts).holdsUncounted)
        facts.waitingForJournal = true
        let waiting = presentScreenshots(facts)
        #expect(waiting.waiting == 0)
        #expect(waiting.holdsUncounted)
        // After a new pairing they wait for the owner to confirm again.
        facts.confirmed = false
        #expect(presentScreenshots(facts).holdsUncounted)
        facts.confirmed = true
        #expect(waiting.state == .on)
        #expect(waiting.subline == "from Desktop")
        #expect(waiting.pageNotice == ScreenshotCopy.waitingForJournal)
        #expect(waiting.action == nil)

        facts.waitingForJournal = false
        facts.ownerPaused = true
        let paused = presentScreenshots(facts)
        #expect(paused.state == .paused)
        #expect(paused.subline == ScreenshotCopy.pausedSkips)
        #expect(paused.action == .resumeIntake)
    }

    @Test func theDesktopKeepsItsSentenceAndAChosenFolderDoesNot() {
        var facts = ScreenshotFacts()
        facts.consented = true
        facts.folderIsDesktop = true
        facts.folderFromOwner = false
        facts.folderName = "Desktop"
        #expect(presentScreenshots(facts).leavesAlone == "other files on your Desktop stay where they are.")
        facts.folderFromOwner = true
        #expect(presentScreenshots(facts).leavesAlone == "other files in Desktop stay where they are.")
        facts.folderFromOwner = false
        facts.folderIsDesktop = false
        facts.folderName = "Screenshots"
        #expect(presentScreenshots(facts).leavesAlone == "other files in Screenshots stay where they are.")
    }

    @Test func aRunningScreenshotsSourceCanBePausedAndResumed() {
        let idle = withScreenshotsPause((false, false), screenshotsRunning: false, screenshotsPaused: false, computerPaused: false)
        #expect(idle.pause == false && idle.resume == false)
        let running = withScreenshotsPause((false, false), screenshotsRunning: true, screenshotsPaused: false, computerPaused: false)
        #expect(running.pause && !running.resume)
        let paused = withScreenshotsPause((false, false), screenshotsRunning: false, screenshotsPaused: true, computerPaused: true)
        #expect(!paused.pause && paused.resume)
        let recording = withScreenshotsPause((true, false), screenshotsRunning: false, screenshotsPaused: false, computerPaused: false)
        #expect(recording.pause && !recording.resume)
    }

    @Test func theScreenshotToolsOwnLocationWins() {
        #expect(ScreenshotMac.locationSetting(screenshot: "~/Documents/", general: "~/Pictures") == "~/Documents/")
        #expect(ScreenshotMac.locationSetting(screenshot: nil, general: "~/Pictures") == "~/Pictures")
        #expect(ScreenshotMac.locationSetting(screenshot: "", general: nil) == nil)
    }

    @Test func eachStateOffersOneActionAndTheFolderIsAlwaysAFact() {
        var facts = ScreenshotFacts()
        facts.folderPath = "/Users/a/Desktop"
        func check(_ expected: DeckSourceAction?) {
            let page = presentScreenshots(facts)
            #expect(page.pageActions == (expected.map { [$0] } ?? []))
            #expect(page.folderPath != nil)
        }
        check(.allowScreenshotFolder)
        facts.consented = true
        facts.enabled = true
        facts.access = .denied
        facts.accessHeld = false
        check(.openScreenshotSettings)
        facts.accessHeld = true
        check(.openScreenshotSettings)
        facts.access = .moved
        check(.allowScreenshotFolder)
        facts.access = .ok
        facts.count = .failed
        check(.retryScreenshotCount)
        facts.count = .ready(3)
        check(nil)
        facts.confirmed = true
        check(nil)
        facts.ownerPaused = true
        check(.resumeIntake)
    }

    @Test func confirmWords() {
        #expect(ScreenshotCopy.confirmTitle(spanFromToday: true, count: 4) == "start from today")
        #expect(ScreenshotCopy.confirmTitle(spanFromToday: false, count: 0) == "start from today")
        #expect(ScreenshotCopy.confirmTitle(spanFromToday: false, count: 1) == "bring in 1 screenshot")
        #expect(ScreenshotCopy.confirmTitle(spanFromToday: false, count: 3) == "bring in 3 screenshots")
        #expect(ScreenshotCopy.refusedLine(1) == "1 screenshot can't come in, so it stays in the folder.")
        #expect(ScreenshotCopy.unreadableLine(2) == "couldn't read 2 screenshots.")
        #expect(totalWords(1, unit: .screenshots) == "1 screenshot")
        #expect(totalWords(1412, unit: .screenshots).contains("1"))
    }

    @Test func answersFollowTheContract() throws {
        let ok = try JSONEncoder().encode(["status": "ok"])
        let duplicate = try JSONEncoder().encode(["status": "duplicate"])
        let collision = try JSONEncoder().encode(["status": "collision"])
        #expect(classifyScreenshot(statusCode: 200, body: ok) == .delivered)
        #expect(classifyScreenshot(statusCode: 200, body: duplicate) == .delivered)
        #expect(classifyScreenshot(statusCode: 200, body: collision) == .delivered)
        #expect(classifyScreenshot(statusCode: 400, body: Data(#"{"reason_code":"screenshot_invalid"}"#.utf8)) == .invalid)
        #expect(classifyScreenshot(statusCode: 409, body: Data(#"{"reason_code":"screenshot_ahead"}"#.utf8)) == .ahead)
        #expect(classifyScreenshot(statusCode: 413, body: Data(#"{"reason_code":"multipart_part_too_large"}"#.utf8)) == .invalid)
        #expect(classifyScreenshot(statusCode: 503, body: Data()) == .retry)
        #expect(classifyScreenshot(statusCode: 200, body: Data("no".utf8)) == .retry)
    }
}

@Suite("Screenshots engine")
struct ScreenshotEngineTests {
    private let denver = TimeZone(secondsFromGMT: -7 * 3600)!

    private func now() -> Date {
        ScreenshotCalendar.gregorian(in: denver).date(from: DateComponents(
            year: 2026, month: 11, day: 10, hour: 15, minute: 0, second: 0
        ))!
    }

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("shots-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func shot(
        path: String = "/Users/a/Desktop/one.png",
        hash: String = "abc",
        when: Date,
        marked: Bool = true,
        stable: Bool = true,
        header: Data? = nil,
        ext: String = "png",
        bytes: Int = 32,
        pixels: Int64? = 6
    ) -> ScreenshotCandidate {
        ScreenshotCandidate(
            path: path, marked: marked, platformDate: when, fileDate: when,
            byteCount: bytes, stable: stable, header: header ?? ScreenshotBytes.pngHeader(width: 2, height: 3),
            sha256: hash, pixelCount: pixels, unreadable: false, fileExtension: ext
        )
    }

    private func fileNumber(_ url: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int
    }

    @Test func unchangedTicksLeaveTheLedgerFileAlone() async throws {
        let reader = FakeShots()
        let dir = try directory()
        reader.files = [shot(hash: "aa", when: now())]
        let engine = ScreenshotEngine(directory: dir, reader: reader, transport: FakeShotTransport(), timeZone: { self.denver })
        _ = await engine.allow(now: now(), pause: .running, paired: true)
        await engine.confirm(now: now())
        _ = await engine.tick(now: now(), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        let file = dir.appendingPathComponent("ledger.json")
        let before = try fileNumber(file)
        for tick in 1...100 {
            _ = await engine.tick(now: now().addingTimeInterval(Double(tick) * 15), pause: .running,
                                     serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        }
        #expect(try fileNumber(file) == before)
        // A real change is still saved.
        reader.files.append(shot(path: "/Users/a/Desktop/two.png", hash: "bb", when: now()))
        _ = await engine.tick(now: now().addingTimeInterval(1_600), pause: .running, serverURL: nil, paired: true, syncPaused: true)
        #expect(try fileNumber(file) != before)
        let saved = try JSONDecoder().decode(ScreenshotLedger.self, from: Data(contentsOf: file))
        #expect(saved.items.map(\.id).sorted() == ["aa", "bb"])
    }

    @Test func ticksBeforeAllowWriteNoLedger() async throws {
        let dir = try directory()
        let engine = ScreenshotEngine(directory: dir, reader: FakeShots(), transport: FakeShotTransport(), timeZone: { self.denver })
        for tick in 0..<20 {
            _ = await engine.tick(now: now().addingTimeInterval(Double(tick) * 15), pause: .running, serverURL: nil, paired: false, syncPaused: true)
        }
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("ledger.json").path))
    }

    @Test func nothingIsListedUntilAllow() async throws {
        let reader = FakeShots()
        let engine = ScreenshotEngine(directory: try directory(), reader: reader, transport: FakeShotTransport(), timeZone: { self.denver })
        let snap = await engine.tick(now: now(), pause: .running, serverURL: nil, paired: true, syncPaused: false)
        #expect(reader.listCount == 0)
        #expect(snap.action == .allowScreenshotFolder)
        #expect(snap.switchOn == false)
    }

    @Test func confirmFreezesTheCountAndSendsEachHashOnce() async throws {
        let reader = FakeShots()
        let transport = FakeShotTransport()
        let taken = ScreenshotCalendar.gregorian(in: denver).date(from: DateComponents(
            year: 2026, month: 11, day: 3, hour: 14, minute: 32, second: 7
        ))!
        reader.files = [
            shot(hash: "aa", when: taken),
            shot(path: "/Users/a/Desktop/photo.jpg", hash: "bb", when: taken, marked: false, ext: "jpg"),
            shot(path: "/Users/a/Desktop/same.png", hash: "aa", when: taken),
        ]
        let engine = ScreenshotEngine(directory: try directory(), reader: reader, transport: transport, timeZone: { self.denver })
        let choosing = await engine.allow(now: now(), pause: .running, paired: true)
        #expect(choosing.confirmTitle == "bring in 1 screenshot")
        #expect(choosing.showChooser)
        await engine.confirm(now: now())
        let sent = await engine.tick(now: now(), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        #expect(transport.sent.count == 1)
        #expect(transport.sent[0].fileName == "screenshot_screen.png")
        #expect(transport.sent[0].day == "20261103")
        #expect(transport.sent[0].segment == "143207_1")
        #expect(transport.sent[0].capturedAt == "2026-11-03T14:32:07-07:00")
        #expect(transport.sent[0].takenFrom == "platform")
        #expect(sent.subline == "from Desktop")
        _ = await engine.tick(now: now(), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        #expect(transport.sent.count == 1)
    }

    @Test func aConvertibleTypeIsSentAsPngOnce() async throws {
        let reader = FakeShots()
        let transport = FakeShotTransport()
        let heic = Data([0, 0, 0, 0x18, 0x66, 0x74, 0x79, 0x70, 0x68, 0x65, 0x69, 0x63])
        reader.files = [shot(when: now(), header: heic, ext: "heic", bytes: ScreenshotBytes.maxBytes + 1, pixels: nil)]
        let engine = ScreenshotEngine(directory: try directory(), reader: reader, transport: transport, timeZone: { self.denver })
        _ = await engine.allow(now: now(), pause: .running, paired: true)
        await engine.confirm(now: now())
        let snap = await engine.tick(now: now(), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        #expect(transport.sent.count == 1)
        #expect(transport.sent[0].fileName == "screenshot_screen.png")
        #expect(transport.sent[0].hash == "abc")
        #expect(snap.refusedLine == nil)
        _ = await engine.tick(now: now(), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        #expect(transport.sent.count == 1)
    }

    @Test func aSizeTheJournalWillNotKeepStaysUnsent() async throws {
        let reader = FakeShots()
        let transport = FakeShotTransport()
        reader.files = [shot(when: now(), bytes: ScreenshotBytes.maxBytes + 1)]
        let engine = ScreenshotEngine(directory: try directory(), reader: reader, transport: transport, timeZone: { self.denver })
        _ = await engine.allow(now: now(), pause: .running, paired: true)
        await engine.confirm(now: now())
        let snap = await engine.tick(now: now(), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        #expect(transport.sent.isEmpty)
        #expect(snap.refusedLine == ScreenshotCopy.refusedLine(1))
        #expect(snap.state == .on)
        #expect(snap.subline == "from Desktop")
    }

    @Test func aFileDeletedBeforeSendCountsAndNeverGoes() async throws {
        let reader = FakeShots()
        let transport = FakeShotTransport()
        reader.files = [shot(when: now())]
        let engine = ScreenshotEngine(directory: try directory(), reader: reader, transport: transport, timeZone: { self.denver })
        _ = await engine.allow(now: now(), pause: .running, paired: true)
        await engine.confirm(now: now())
        reader.files = []
        let snap = await engine.tick(now: now(), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        #expect(transport.sent.isEmpty)
        #expect(snap.progress == nil)
        #expect(snap.state == .on)
    }

    @Test func aTransientReadFailureKeepsAWaitingScreenshotInsteadOfMarkingItDeleted() async throws {
        let reader = FakeShots()
        let transport = FakeShotTransport()
        let start = now()
        let original = shot(hash: "keep-me", when: start)
        reader.files = [original]
        let engine = ScreenshotEngine(directory: try directory(), reader: reader, transport: transport, timeZone: { self.denver })
        _ = await engine.allow(now: start, pause: .running, paired: true)
        await engine.confirm(now: start)
        let queued = await engine.tick(now: start, pause: .running, serverURL: nil, paired: true, syncPaused: true)
        #expect(queued.waiting == 1)

        reader.files = [ScreenshotCandidate(
            path: original.path, marked: true, platformDate: start, fileDate: start,
            byteCount: original.byteCount, stable: true, header: Data(), sha256: nil,
            pixelCount: nil, unreadable: true, fileExtension: "png"
        )]
        let transient = await engine.tick(now: start.addingTimeInterval(5), pause: .running, serverURL: nil, paired: true, syncPaused: true)
        #expect(transient.waiting == 1)
        #expect(transient.unreadableLine == nil)
        #expect(transport.sent.isEmpty)

        reader.files = [original]
        let recovered = await engine.tick(
            now: start.addingTimeInterval(10), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false
        )
        #expect(recovered.waiting == 0)
        #expect(transport.sent.map(\.hash) == ["keep-me"])
    }

    @Test func pauseSkipsTheWindowAndResumeDoesNotCatchIt() async throws {
        let reader = FakeShots()
        let transport = FakeShotTransport()
        let engine = ScreenshotEngine(directory: try directory(), reader: reader, transport: transport, timeZone: { self.denver })
        let start = now()
        _ = await engine.allow(now: start, pause: .running, paired: true)
        await engine.confirm(now: start)
        let pausedAt = start.addingTimeInterval(60)
        _ = await engine.tick(now: pausedAt, pause: ScreenshotPauseFact(paused: true, expiration: nil), serverURL: nil, paired: true, syncPaused: true)
        reader.files = [shot(hash: "during", when: pausedAt.addingTimeInterval(10))]
        _ = await engine.tick(now: pausedAt.addingTimeInterval(30), pause: ScreenshotPauseFact(paused: true, expiration: nil), serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        #expect(transport.sent.isEmpty)
        let resume = pausedAt.addingTimeInterval(120)
        reader.files.append(shot(path: "/Users/a/Desktop/after.png", hash: "after", when: resume))
        _ = await engine.tick(now: resume, pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        #expect(transport.sent.map(\.hash) == ["after"])
    }

    @Test func turningOffClearsThePauseSoANewSpanCanBringIt() async throws {
        let reader = FakeShots()
        let transport = FakeShotTransport()
        let engine = ScreenshotEngine(directory: try directory(), reader: reader, transport: transport, timeZone: { self.denver })
        let start = now()
        _ = await engine.allow(now: start, pause: .running, paired: true)
        await engine.confirm(now: start)
        let pausedAt = start.addingTimeInterval(60)
        _ = await engine.tick(now: pausedAt, pause: ScreenshotPauseFact(paused: true, expiration: nil), serverURL: nil, paired: true, syncPaused: true)
        reader.files = [shot(hash: "during", when: pausedAt.addingTimeInterval(5))]
        await engine.turnOff()
        _ = await engine.tick(now: pausedAt.addingTimeInterval(10), pause: .running, serverURL: nil, paired: true, syncPaused: true)
        await engine.turnBackOn(now: pausedAt.addingTimeInterval(20))
        let choosing = await engine.snapshot(now: pausedAt.addingTimeInterval(20), pause: .running, paired: true)
        #expect(choosing.showChooser)
        #expect(choosing.showReturnNote)
        await engine.confirm(now: pausedAt.addingTimeInterval(20))
        let sent = await engine.tick(now: pausedAt.addingTimeInterval(30), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        #expect(transport.sent.map(\.hash) == ["during"])
        #expect(sent.state == .on)
    }

    @Test func aMovedFolderIsNotReadUntilAllow() async throws {
        let reader = FakeShots()
        let engine = ScreenshotEngine(directory: try directory(), reader: reader, transport: FakeShotTransport(), timeZone: { self.denver })
        _ = await engine.allow(now: now(), pause: .running, paired: true)
        let listed = reader.listCount
        reader.folder = ScreenshotFolder(path: "/Users/a/Documents", name: "Documents", isDesktop: false)
        let snap = await engine.tick(now: now(), pause: .running, serverURL: nil, paired: true, syncPaused: false)
        #expect(reader.listCount == listed)
        #expect(snap.state == .needsAttention)
        #expect(snap.pageNotice == ScreenshotCopy.locationMoved("Documents"))
        #expect(snap.action == .allowScreenshotFolder)
    }

    @Test func aSecondBackfillCountsOnlyItsOwnScreenshots() async throws {
        let reader = FakeShots()
        let transport = FakeShotTransport()
        reader.files = [shot(path: "/Users/a/Desktop/one.png", hash: "one", when: now().addingTimeInterval(-60))]
        let engine = ScreenshotEngine(directory: try directory(), reader: reader, transport: transport, timeZone: { self.denver })
        _ = await engine.allow(now: now(), pause: .running, paired: true)
        await engine.confirm(now: now())
        _ = await engine.tick(now: now(), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        await engine.turnOff()
        reader.files += [
            shot(path: "/Users/a/Desktop/two.png", hash: "two", when: now().addingTimeInterval(-50)),
            shot(path: "/Users/a/Desktop/three.png", hash: "three", when: now().addingTimeInterval(-40)),
        ]
        transport.answers = [.ahead]
        await engine.turnBackOn(now: now())
        let choosing = await engine.snapshot(now: now(), pause: .running, paired: true)
        #expect(choosing.confirmTitle == ScreenshotCopy.confirmTitle(spanFromToday: false, count: 2))
        await engine.confirm(now: now())
        let bringing = await engine.tick(now: now(), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        #expect(bringing.progress == ScreenshotCopy.pageProgress(done: 0, total: 2))
    }

    @Test func aNewPairingAsksAgainAndSendsNothingUntilTheCount() async throws {
        let reader = FakeShots()
        let transport = FakeShotTransport()
        reader.files = [shot(path: "/Users/a/Desktop/one.png", hash: "one", when: now().addingTimeInterval(-60))]
        let engine = ScreenshotEngine(directory: try directory(), reader: reader, transport: transport, timeZone: { self.denver })
        _ = await engine.allow(now: now(), pause: .running, paired: true)
        await engine.confirm(now: now())
        _ = await engine.tick(now: now(), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        #expect(transport.sent.map(\.hash) == ["one"])

        await engine.restartFirstSetup(now: now())
        let asking = await engine.tick(now: now(), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        #expect(asking.showChooser)
        #expect(asking.switchOn)
        #expect(!asking.showReturnNote)
        #expect(asking.confirmTitle == ScreenshotCopy.confirmTitle(spanFromToday: false, count: 1))
        #expect(transport.sent.map(\.hash) == ["one"])

        await engine.confirm(now: now())
        _ = await engine.tick(now: now(), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        #expect(transport.sent.map(\.hash) == ["one", "one"])
    }

    @Test func aNewPairingWhileOffAsksAgainWhenTurnedOn() async throws {
        let reader = FakeShots()
        let transport = FakeShotTransport()
        reader.files = [shot(path: "/Users/a/Desktop/one.png", hash: "one", when: now().addingTimeInterval(-60))]
        let engine = ScreenshotEngine(directory: try directory(), reader: reader, transport: transport, timeZone: { self.denver })
        _ = await engine.allow(now: now(), pause: .running, paired: true)
        await engine.confirm(now: now())
        _ = await engine.tick(now: now(), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        await engine.turnOff()

        await engine.restartFirstSetup(now: now())
        let off = await engine.tick(now: now(), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        #expect(!off.switchOn)
        let asking = await engine.turnOn(now: now(), pause: .running, paired: true)
        #expect(asking.showChooser)
        #expect(asking.confirmTitle == ScreenshotCopy.confirmTitle(spanFromToday: false, count: 1))
        await engine.confirm(now: now())
        _ = await engine.tick(now: now(), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        #expect(transport.sent.map(\.hash) == ["one", "one"])
    }

    @Test func aNewPairingWhileOffReadsNothingAndKeepsWhatIsWaiting() async throws {
        let reader = FakeShots()
        let transport = FakeShotTransport()
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dayOne = ScreenshotCalendar.gregorian(in: denver).date(byAdding: .day, value: -1, to: now())!
        let engine = ScreenshotEngine(directory: dir, reader: reader, transport: transport, timeZone: { self.denver })
        _ = await engine.allow(now: dayOne, pause: .running, paired: true)
        await engine.confirm(now: dayOne)
        reader.files = [shot(hash: "waiting", when: dayOne.addingTimeInterval(30))]
        let held = await engine.tick(now: dayOne.addingTimeInterval(60), pause: .running, serverURL: nil, paired: true, syncPaused: false)
        #expect(held.waiting == 1)
        await engine.turnOff()
        reader.files.append(shot(path: "/Users/a/Desktop/later.png", hash: "later", when: dayOne.addingTimeInterval(120)))
        let looks = reader.listCount

        await engine.restartFirstSetup(now: now())
        let off = await engine.tick(now: now(), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        #expect(reader.listCount == looks)
        #expect(off.state == .off)
        let saved = try JSONDecoder().decode(ScreenshotLedger.self, from: Data(contentsOf: dir.appendingPathComponent("ledger.json")))
        #expect(saved.seenCandidates.isEmpty)
        #expect(saved.items.map(\.id) == ["waiting"])
        #expect(saved.items.map(\.outcome) == [.pending])

        _ = await engine.turnOn(now: now(), pause: .running, paired: true)
        await engine.select(span: .fromToday, now: now())
        await engine.confirm(now: now())
        _ = await engine.tick(now: now(), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        #expect(transport.sent.map(\.hash) == ["waiting"])
    }

    @Test func aScreenshotWaitingWhenANewPairingLandsStillGoes() async throws {
        let reader = FakeShots()
        let transport = FakeShotTransport()
        let calendar = ScreenshotCalendar.gregorian(in: denver)
        let dayOne = calendar.date(byAdding: .day, value: -1, to: now())!
        let engine = ScreenshotEngine(directory: try directory(), reader: reader, transport: transport, timeZone: { self.denver })
        _ = await engine.allow(now: dayOne, pause: .running, paired: true)
        await engine.select(span: .fromToday, now: dayOne)
        await engine.confirm(now: dayOne)
        reader.files = [shot(hash: "waiting", when: dayOne.addingTimeInterval(30))]
        let held = await engine.tick(now: dayOne.addingTimeInterval(60), pause: .running, serverURL: nil, paired: true, syncPaused: false)
        #expect(held.waiting == 1)

        await engine.restartFirstSetup(now: now())
        await engine.select(span: .fromToday, now: now())
        let asking = await engine.snapshot(now: now(), pause: .running, paired: true)
        #expect(asking.showChooser)
        #expect(transport.sent.isEmpty)
        await engine.confirm(now: now())
        _ = await engine.tick(now: now(), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        #expect(transport.sent.map(\.hash) == ["waiting"])
    }

    @Test func aNewPairingDuringASendLeavesNoOutcomeAndDoesNotTrap() async throws {
        let reader = FakeShots()
        let transport = FakeShotTransport()
        reader.files = [
            shot(path: "/Users/a/Desktop/one.png", hash: "one", when: now().addingTimeInterval(-60)),
            shot(path: "/Users/a/Desktop/two.png", hash: "two", when: now().addingTimeInterval(-30)),
        ]
        let engine = ScreenshotEngine(directory: try directory(), reader: reader, transport: transport, timeZone: { self.denver })
        _ = await engine.allow(now: now(), pause: .running, paired: true)
        await engine.confirm(now: now())
        let at = now()
        transport.onSend = {
            transport.onSend = nil
            await engine.restartFirstSetup(now: at)
        }
        let asking = await engine.tick(now: now(), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        #expect(transport.sent.count == 1)
        #expect(asking.showChooser)
        #expect(asking.confirmTitle == ScreenshotCopy.confirmTitle(spanFromToday: false, count: 2))
    }

    @Test func aRelaunchStartsNothingAgain() async throws {
        let reader = FakeShots()
        let transport = FakeShotTransport()
        reader.files = [shot(when: now().addingTimeInterval(-60))]
        let dir = try directory()
        let engine = ScreenshotEngine(directory: dir, reader: reader, transport: transport, timeZone: { self.denver })
        _ = await engine.allow(now: now(), pause: .running, paired: true)
        await engine.confirm(now: now())
        _ = await engine.tick(now: now(), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        let relaunched = ScreenshotEngine(directory: dir, reader: reader, transport: transport, timeZone: { self.denver })
        let snap = await relaunched.tick(now: now(), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        #expect(!snap.showChooser)
        #expect(snap.state == .on)
        #expect(transport.sent.count == 1)
    }

    @Test func aDeliveryIsReported() async throws {
        let reader = FakeShots()
        reader.files = [shot(when: now())]
        let reports = DeliveryReports()
        let engine = ScreenshotEngine(
            directory: try directory(), reader: reader, transport: FakeShotTransport(), timeZone: { self.denver },
            onDelivered: { await reports.add() }
        )
        _ = await engine.allow(now: now(), pause: .running, paired: true)
        await engine.confirm(now: now())
        _ = await engine.tick(now: now(), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        for _ in 0..<50 where await reports.count == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await reports.count == 1)
        _ = await engine.tick(now: now(), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        try await Task.sleep(for: .milliseconds(50))
        #expect(await reports.count == 1)
    }

    @Test func aFolderMovedAwayAndBackNeedsNothing() async throws {
        let reader = FakeShots()
        let engine = ScreenshotEngine(directory: try directory(), reader: reader, transport: FakeShotTransport(), timeZone: { self.denver })
        _ = await engine.allow(now: now(), pause: .running, paired: true)
        let desktop = reader.folder
        reader.folder = ScreenshotFolder(path: "/Users/a/Documents", name: "Documents", isDesktop: false)
        let moved = await engine.tick(now: now(), pause: .running, serverURL: nil, paired: true, syncPaused: true)
        #expect(moved.state == .needsAttention)
        reader.folder = desktop
        let back = await engine.tick(now: now(), pause: .running, serverURL: nil, paired: true, syncPaused: true)
        #expect(back.state != .needsAttention)
        #expect(back.showChooser)
    }

    @Test func anOlderJournalHoldsTheShots() async throws {
        let reader = FakeShots()
        let transport = FakeShotTransport()
        transport.capability = []
        reader.files = [shot(when: now())]
        let engine = ScreenshotEngine(directory: try directory(), reader: reader, transport: transport, timeZone: { self.denver })
        _ = await engine.allow(now: now(), pause: .running, paired: true)
        await engine.confirm(now: now())
        let snap = await engine.tick(now: now(), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        #expect(transport.sent.isEmpty)
        #expect(snap.state == .on)
        #expect(snap.pageNotice == ScreenshotCopy.waitingForJournal)
        #expect(snap.subline == "from Desktop")
    }

    @Test func aheadWaitsAndInvalidIsFinal() async throws {
        let reader = FakeShots()
        let transport = FakeShotTransport()
        transport.answers = [.ahead]
        reader.files = [
            shot(hash: "aa", when: now()),
            shot(path: "/Users/a/Desktop/two.png", hash: "bb", when: now().addingTimeInterval(1)),
        ]
        let engine = ScreenshotEngine(directory: try directory(), reader: reader, transport: transport, timeZone: { self.denver })
        _ = await engine.allow(now: now(), pause: .running, paired: true)
        await engine.confirm(now: now())
        _ = await engine.tick(now: now(), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        #expect(transport.sent.map(\.hash) == ["aa"])
        transport.answers = [.invalid, .delivered]
        let done = await engine.tick(now: now(), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        #expect(transport.sent.map(\.hash) == ["aa", "aa", "bb"])
        #expect(done.refusedLine == ScreenshotCopy.refusedLine(1))
        #expect(done.state == .on)
        _ = await engine.tick(now: now(), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        #expect(transport.sent.count == 3)
    }

    @Test func aNewScreenshotThatWaitsAcrossTicksDoesNotTrap() async throws {
        let reader = FakeShots()
        let engine = ScreenshotEngine(directory: try directory(), reader: reader, transport: FakeShotTransport(), timeZone: { self.denver })
        let start = now()
        _ = await engine.allow(now: start, pause: .running, paired: false)
        await engine.confirm(now: start)
        reader.files = [shot(hash: "new", when: start.addingTimeInterval(30))]
        _ = await engine.tick(now: start.addingTimeInterval(40), pause: .running, serverURL: nil, paired: false, syncPaused: false)
        let held = await engine.tick(now: start.addingTimeInterval(55), pause: .running, serverURL: nil, paired: false, syncPaused: false)
        #expect(held.waiting == 1)
    }

    @Test func screenshotsFromBeforeTheChosenSpanStayOutAfterTheCount() async throws {
        let reader = FakeShots()
        let transport = FakeShotTransport()
        let calendar = ScreenshotCalendar.gregorian(in: denver)
        let old = calendar.date(byAdding: .day, value: -60, to: now())!
        reader.files = [
            shot(path: "/Users/a/Desktop/recent.png", hash: "recent", when: now().addingTimeInterval(-3600)),
            shot(path: "/Users/a/Desktop/old.png", hash: "old", when: old),
        ]
        let engine = ScreenshotEngine(directory: try directory(), reader: reader, transport: transport, timeZone: { self.denver })
        _ = await engine.allow(now: now(), pause: .running, paired: true)
        await engine.select(span: .last30Days, now: now())
        await engine.confirm(now: now())
        _ = await engine.tick(now: now(), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        reader.files.append(shot(path: "/Users/a/Desktop/later.png", hash: "later", when: now().addingTimeInterval(60)))
        let after = await engine.tick(now: now().addingTimeInterval(70), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        #expect(transport.sent.map(\.hash) == ["recent", "later"])
        #expect(after.waiting == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func cloudScreenshotWaitsForSelectionAndResolvesAFrozenDuplicate() async throws {
        let start = now()
        let server = "http://127.0.0.1:9"
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let reader = FakeShots()
        let transport = FakeShotTransport()
        transport.capability = []
        var selected = shot(path: "/Users/a/Desktop/cloud.png", when: start)
        let hydrated = selected
        selected.cloudOnly = true
        selected.sha256 = nil
        selected.header = Data()
        let local = shot(when: start)
        var excluded = selected
        excluded.path = "/Users/a/Desktop/excluded.png"
        excluded.platformDate = start.addingTimeInterval(-100 * 24 * 3600)
        var unmarked = selected
        unmarked.path = "/Users/a/Desktop/unmarked.png"
        unmarked.marked = false
        reader.files = [selected, local, excluded, unmarked]
        let downloads = Mutex<[String]>([])
        let (events, continuation) = AsyncStream.makeStream(of: String.self)
        defer { continuation.finish() }
        reader.download = { file in
            downloads.withLock { $0.append(file.path) }
            continuation.yield(file.path)
        }
        let totals = SourceTotals(directory: dir, clock: SourceTotals.Clock(now: start, timeZone: denver))
        let engine = ScreenshotEngine(directory: dir, reader: reader, transport: transport, totals: totals)
        let preview = await engine.allow(now: start, pause: .running, paired: true)
        #expect(preview.confirmTitle == ScreenshotCopy.confirmTitle(spanFromToday: false, count: 2))
        _ = await engine.tick(now: start, pause: .running, serverURL: server, paired: true, syncPaused: false)
        await engine.confirm(now: start)
        _ = await engine.tick(now: start, pause: .running, serverURL: server, paired: true, syncPaused: true)
        _ = await engine.tick(now: start, pause: .running, serverURL: server, paired: true, syncPaused: false)
        #expect(downloads.withLock { $0.isEmpty })
        #expect(transport.sent.isEmpty)
        transport.capability = ["screenshots"]
        let ready = start.addingTimeInterval(ScreenshotEngine.capabilityRecheck + 1)
        let waiting = await engine.tick(now: ready, pause: .running, serverURL: server, paired: true, syncPaused: false)
        var requests = events.makeAsyncIterator()
        #expect(await requests.next() == selected.path)
        #expect(waiting.waiting == 1)
        #expect(waiting.unreadableLine == nil)
        let restarted = ScreenshotEngine(directory: dir, reader: reader, transport: transport, totals: totals)
        let stillWaiting = await restarted.tick(
            now: ready.addingTimeInterval(1), pause: .running, serverURL: server, paired: true, syncPaused: false
        )
        #expect(stillWaiting.waiting == 1)
        reader.files[0] = hydrated
        let done = await restarted.tick(
            now: ready.addingTimeInterval(2), pause: .running, serverURL: server, paired: true, syncPaused: false
        )
        let ledger = try JSONDecoder().decode(ScreenshotLedger.self, from: Data(contentsOf: dir.appendingPathComponent("ledger.json")))
        #expect(ledger.items.filter(\.inFrozen).map(\.outcome) == [.delivered, .delivered])
        #expect(done.waiting == 0)
        #expect(done.unreadableLine == nil)
        #expect(downloads.withLock { $0 } == [selected.path])
        #expect(transport.sent.map(\.hash) == [local.sha256])
        #expect(totals.view()?.screenshotsTotal == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func cloudDownloadTimesOutAcrossRelaunchAndCanBeRetried() async throws {
        let start = now()
        let server = "http://127.0.0.1:9"
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let reader = FakeShots()
        let transport = FakeShotTransport()
        let hydrated = shot(when: start)
        var cloud = hydrated
        cloud.cloudOnly = true
        cloud.sha256 = nil
        reader.files = [cloud]
        let (events, continuation) = AsyncStream.makeStream(of: String.self)
        defer { continuation.finish() }
        reader.download = { continuation.yield($0.path) }
        let engine = ScreenshotEngine(directory: dir, reader: reader, transport: transport, downloadTimeout: 10)
        _ = await engine.allow(now: start, pause: .running, paired: true)
        await engine.confirm(now: start)
        _ = await engine.tick(now: start, pause: .running, serverURL: server, paired: true, syncPaused: false)
        var requests = events.makeAsyncIterator()
        #expect(await requests.next() == cloud.path)
        let restarted = ScreenshotEngine(directory: dir, reader: reader, transport: transport, downloadTimeout: 10)
        let expired = await restarted.tick(
            now: start.addingTimeInterval(11), pause: .running, serverURL: server, paired: true, syncPaused: false
        )
        #expect(expired.unreadableLine == ScreenshotCopy.unreadableLine(1))
        #expect(expired.waiting == 0)
        #expect(transport.sent.isEmpty)
        await restarted.retryUnreadable()
        _ = await restarted.tick(
            now: start.addingTimeInterval(12), pause: .running, serverURL: server, paired: true, syncPaused: false
        )
        #expect(await requests.next() == cloud.path)
        reader.files = [hydrated]
        let done = await restarted.tick(
            now: start.addingTimeInterval(13), pause: .running, serverURL: server, paired: true, syncPaused: false
        )
        #expect(done.unreadableLine == nil)
        #expect(done.waiting == 0)
        #expect(transport.sent.map(\.hash) == [hydrated.sha256])
    }

    /// A marked screenshot on disk, so the reader supplies everything the engine compares.
    private func writeShot(_ url: URL, width: UInt32, taken: Date) throws {
        try ScreenshotBytes.pngHeader(width: width, height: 3).write(to: url)
        let mark = try PropertyListSerialization.data(fromPropertyList: true, format: .binary, options: 0)
        try #require(mark.withUnsafeBytes {
            setxattr(url.path, ScreenshotMac.screenCaptureAttribute, $0.baseAddress, $0.count, 0, 0)
        } == 0)
        try FileManager.default.setAttributes([.creationDate: taken, .modificationDate: taken], ofItemAtPath: url.path)
    }

    /// Denies the bytes alone. The mark and the dates stay readable.
    private func setReadable(_ readable: Bool, _ url: URL) throws {
        let chmod = Process()
        chmod.executableURL = URL(fileURLWithPath: "/bin/chmod")
        chmod.arguments = readable ? ["-N", url.path] : ["+a", "everyone deny read", url.path]
        try chmod.run()
        chmod.waitUntilExit()
        try #require(chmod.terminationStatus == 0)
    }

    @Test func aReplacementAtAnUnreadableScreenshotsPathDoesNotGoInItsPlace() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let folder = dir.appendingPathComponent("shots", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appendingPathComponent("one.png")
        let start = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 900).rounded(.down))
        try writeShot(path, width: 2, taken: start.addingTimeInterval(-60))
        try setReadable(false, path)
        let transport = FakeShotTransport()
        let engine = ScreenshotEngine(directory: dir, reader: ScreenshotMacReader(), transport: transport)
        let choice = ScreenshotFolder(path: folder.path, name: "shots", isDesktop: false)
        _ = await engine.choose(choice, now: start, pause: .running, paired: true)
        await engine.confirm(now: start)
        let frozen = await engine.tick(now: start, pause: .running, serverURL: nil, paired: true, syncPaused: true)
        #expect(frozen.unreadableLine == ScreenshotCopy.unreadableLine(1))

        let paused = ScreenshotPauseFact(paused: true, expiration: nil)
        _ = await engine.tick(now: start.addingTimeInterval(60), pause: paused, serverURL: nil, paired: true, syncPaused: true)
        let other = dir.appendingPathComponent("other.png")
        try writeShot(other, width: 7, taken: start.addingTimeInterval(120))
        try setReadable(false, other)
        try FileManager.default.removeItem(at: path)
        try FileManager.default.moveItem(at: other, to: path)
        _ = await engine.tick(now: start.addingTimeInterval(180), pause: .running, serverURL: nil, paired: true, syncPaused: true)

        let restarted = ScreenshotEngine(directory: dir, reader: ScreenshotMacReader(), transport: transport)
        await restarted.retryUnreadable()
        let unread = await restarted.tick(
            now: start.addingTimeInterval(200), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false
        )
        #expect(unread.unreadableLine == ScreenshotCopy.unreadableLine(1))
        #expect(unread.waiting == 0)

        try setReadable(true, path)
        await restarted.retryUnreadable()
        let done = await restarted.tick(
            now: start.addingTimeInterval(220), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false
        )
        #expect(transport.sent.isEmpty)
        #expect(done.unreadableLine == nil)
        #expect(done.waiting == 0)
    }

    @Test func anUnreadableScreenshotThatBecomesReadableStillGoes() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let folder = dir.appendingPathComponent("shots", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appendingPathComponent("one.png")
        let start = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 900).rounded(.down))
        try writeShot(path, width: 2, taken: start.addingTimeInterval(-60))
        try setReadable(false, path)
        let transport = FakeShotTransport()
        let engine = ScreenshotEngine(directory: dir, reader: ScreenshotMacReader(), transport: transport)
        let choice = ScreenshotFolder(path: folder.path, name: "shots", isDesktop: false)
        _ = await engine.choose(choice, now: start, pause: .running, paired: true)
        await engine.confirm(now: start)

        // The same file, finished since: its size and change time are new.
        let file = try FileHandle(forWritingTo: path)
        try file.seekToEnd()
        try file.write(contentsOf: Data(repeating: 1, count: 40))
        try file.close()
        try FileManager.default.setAttributes([.modificationDate: start.addingTimeInterval(30)], ofItemAtPath: path.path)
        try setReadable(true, path)
        let restarted = ScreenshotEngine(directory: dir, reader: ScreenshotMacReader(), transport: transport)
        await restarted.retryUnreadable()
        let done = await restarted.tick(
            now: start.addingTimeInterval(60), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false
        )
        #expect(transport.sent.map(\.sourcePath) == [path.path])
        #expect(done.unreadableLine == nil)
        #expect(done.waiting == 0)
        let saved = try JSONDecoder().decode(ScreenshotLedger.self, from: Data(contentsOf: dir.appendingPathComponent("ledger.json")))
        #expect(saved.items.filter(\.inFrozen).map(\.outcome) == [.deleted, .delivered])
    }

    @Test func anOlderUnreadableRowGoesOnlyWhenSizeAndTimeStillMatch() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let start = now()
        let taken = start.addingTimeInterval(-60)
        // Both were chosen from inside a pause, so only the choice lets either go.
        let old = """
        {"version":1,"consented":true,"enabled":true,"confirmed":true,"wasOn":true,"path":"/Users/a/Desktop",
        "folderName":"Desktop","isDesktop":true,"ownerChose":false,"systemPathAtConsent":"/Users/a/Desktop",
        "access":"ok","accessHeld":true,"movedName":"Desktop","span":"last30Days","items":[
        {"id":"path:/Users/a/Desktop/same.png","path":"/Users/a/Desktop/same.png","outcome":"unreadable",
        "capturedAt":\(taken.timeIntervalSinceReferenceDate),"byteCount":32,"inFrozen":true,"fileExtension":"png"},
        {"id":"path:/Users/a/Desktop/other.png","path":"/Users/a/Desktop/other.png","outcome":"unreadable",
        "capturedAt":\(taken.timeIntervalSinceReferenceDate),"byteCount":32,"inFrozen":true,"fileExtension":"png"}],
        "pauseWindows":[{"start":\(taken.addingTimeInterval(-10).timeIntervalSinceReferenceDate),
        "end":\(start.addingTimeInterval(60).timeIntervalSinceReferenceDate)}],"seenCandidates":[]}
        """
        try old.write(to: dir.appendingPathComponent("ledger.json"), atomically: true, encoding: .utf8)
        let reader = FakeShots()
        reader.files = [
            shot(path: "/Users/a/Desktop/same.png", hash: "same", when: taken),
            shot(path: "/Users/a/Desktop/other.png", hash: "other", when: start.addingTimeInterval(10)),
        ]
        let transport = FakeShotTransport()
        let engine = ScreenshotEngine(directory: dir, reader: reader, transport: transport)
        await engine.retryUnreadable()
        let done = await engine.tick(
            now: start.addingTimeInterval(90), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false
        )
        #expect(transport.sent.map(\.hash) == ["same"])
        #expect(done.unreadableLine == ScreenshotCopy.unreadableLine(1))
        #expect(done.waiting == 0)
    }

    @Test func anotherUnreadableFileCountedAtTheSamePathGoesOnceItCanBeRead() async throws {
        let reader = FakeShots()
        let transport = FakeShotTransport()
        let start = now()
        func unreadable(when: Date, bytes: Int) -> ScreenshotCandidate {
            var file = shot(when: when, bytes: bytes)
            file.sha256 = nil
            file.unreadable = true
            return file
        }
        reader.files = [unreadable(when: start.addingTimeInterval(-60), bytes: 32)]
        let engine = ScreenshotEngine(directory: try directory(), reader: reader, transport: transport, timeZone: { self.denver })
        _ = await engine.allow(now: start, pause: .running, paired: true)
        await engine.confirm(now: start)
        _ = await engine.tick(now: start.addingTimeInterval(60), pause: ScreenshotPauseFact(paused: true, expiration: nil), serverURL: nil, paired: true, syncPaused: true)
        let during = start.addingTimeInterval(70)
        reader.files = [unreadable(when: during, bytes: 48)]
        _ = await engine.tick(now: start.addingTimeInterval(120), pause: .running, serverURL: nil, paired: true, syncPaused: true)

        // The owner's new count includes the file that is there now.
        await engine.restartFirstSetup(now: start.addingTimeInterval(130))
        await engine.confirm(now: start.addingTimeInterval(130))
        reader.files = [shot(hash: "counted", when: during, bytes: 48)]
        await engine.retryUnreadable()
        let done = await engine.tick(
            now: start.addingTimeInterval(140), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false
        )
        #expect(transport.sent.map(\.hash) == ["counted"])
        #expect(done.unreadableLine == nil)
    }

    @Test func incompleteListingCannotConfirmAnEmptyCount() async throws {
        let reader = FakeShots()
        reader.incomplete = true
        let engine = ScreenshotEngine(directory: try directory(), reader: reader, transport: FakeShotTransport())
        let failed = await engine.allow(now: now(), pause: .running, paired: true)
        #expect(failed.showChooser)
        #expect(!failed.confirmEnabled)
        await engine.confirm(now: now())
        reader.incomplete = false
        let complete = await engine.tick(now: now(), pause: .running, serverURL: nil, paired: true, syncPaused: true)
        #expect(complete.showChooser)
        #expect(complete.confirmEnabled)
        #expect(complete.confirmTitle == ScreenshotCopy.confirmTitle(spanFromToday: false, count: 0))
    }

    @Test func aJournalThatUpdatesIsAskedAgain() async throws {
        let reader = FakeShots()
        let transport = FakeShotTransport()
        transport.capability = []
        reader.files = [shot(when: now())]
        let engine = ScreenshotEngine(directory: try directory(), reader: reader, transport: transport, timeZone: { self.denver })
        _ = await engine.allow(now: now(), pause: .running, paired: true)
        await engine.confirm(now: now())
        _ = await engine.tick(now: now(), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        transport.capability = ["screenshots"]
        let soon = await engine.tick(now: now().addingTimeInterval(10), pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false)
        #expect(transport.sent.isEmpty)
        #expect(soon.pageNotice == ScreenshotCopy.waitingForJournal)
        let later = await engine.tick(
            now: now().addingTimeInterval(ScreenshotEngine.capabilityRecheck + 10),
            pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false
        )
        #expect(transport.sent.count == 1)
        #expect(later.pageNotice == nil)
    }

    @Test func noAtThePromptThenAccessLaterBringsTheChooser() async throws {
        let reader = FakeShots()
        reader.denied = true
        let engine = ScreenshotEngine(directory: try directory(), reader: reader, transport: FakeShotTransport(), timeZone: { self.denver })
        let declined = await engine.turnOn(now: now(), pause: .running, paired: true)
        #expect(reader.listCount > 0)
        #expect(declined.state == .readyToSetUp)
        #expect(declined.action == .openScreenshotSettings)
        #expect(declined.switchOn == false)
        reader.denied = false
        let granted = await engine.tick(now: now(), pause: .running, serverURL: nil, paired: true, syncPaused: true)
        #expect(granted.showChooser)
        reader.denied = true
        let revoked = await engine.tick(now: now(), pause: .running, serverURL: nil, paired: true, syncPaused: true)
        #expect(revoked.state == .needsAttention)
        #expect(revoked.action == .openScreenshotSettings)
    }

    @Test func aLedgerSavedBeforeTheNewFieldsStillLoads() async throws {
        let dir = try directory()
        let old = #"{"version":1,"consented":true,"enabled":true,"confirmed":true,"wasOn":true,"path":"/Users/a/Desktop","folderName":"Desktop","isDesktop":true,"ownerChose":false,"systemPathAtConsent":"/Users/a/Desktop","access":"ok","movedName":"Desktop","span":"last30Days","deliveredByJournal":{},"items":[],"pauseWindows":[],"seenCandidates":[]}"#
        try old.write(to: dir.appendingPathComponent("ledger.json"), atomically: true, encoding: .utf8)
        let engine = ScreenshotEngine(directory: dir, reader: FakeShots(), transport: FakeShotTransport(), timeZone: { self.denver })
        let snap = await engine.snapshot(now: now(), pause: .running, paired: true)
        #expect(snap.state == .on)
        #expect(snap.subline == ScreenshotCopy.fromFolder("Desktop"))
    }

    @Test func aPopulatedPredecessorLedgerDrainsItsHeldItem() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let start = now()
        let old = """
        {"version":1,"consented":true,"enabled":true,"confirmed":true,"wasOn":true,"path":"/Users/a/Desktop",
        "folderName":"Desktop","isDesktop":true,"ownerChose":false,"systemPathAtConsent":"/Users/a/Desktop",
        "access":"ok","accessHeld":true,"movedName":"Desktop","span":"last30Days","items":[
        {"id":"held","path":"/Users/a/Desktop/one.png","outcome":"held","capturedAt":\(start.timeIntervalSinceReferenceDate),
        "takenFrom":"platform","byteCount":32,"fileName":"screenshot_screen.png","inFrozen":true,"fileExtension":"png"},
        {"id":"done","path":"/Users/a/Desktop/two.png","outcome":"delivered","capturedAt":\(start.timeIntervalSinceReferenceDate),
        "takenFrom":"platform","byteCount":32,"fileName":"screenshot_screen.png","inFrozen":true,"fileExtension":"png"}],
        "pauseWindows":[],"seenCandidates":[]}
        """
        let file = dir.appendingPathComponent("ledger.json")
        try old.write(to: file, atomically: true, encoding: .utf8)
        let reader = FakeShots()
        reader.files = [shot(hash: "held", when: start), shot(path: "/Users/a/Desktop/two.png", hash: "done", when: start)]
        let transport = FakeShotTransport()
        let engine = ScreenshotEngine(directory: dir, reader: reader, transport: transport)
        let snapshot = await engine.tick(
            now: start, pause: .running, serverURL: "http://127.0.0.1:9", paired: true, syncPaused: false
        )
        let result = try JSONDecoder().decode(ScreenshotLedger.self, from: Data(contentsOf: file))
        #expect(snapshot.waiting == 0)
        #expect(transport.sent.map(\.hash) == ["held"])
        #expect(result.items.filter(\.inFrozen).map(\.outcome) == [.delivered, .delivered])
    }

    @Test func anOldTotalsFileStillDecodesAndAHashCountsOnce() throws {
        let dir = try directory()
        let json = """
        {"version":1,"audio":{"total_seconds":1,"started":"2026-03-03","last":null,"segments":[],"remainder_ms":0},"screen":{"total_seconds":0,"started":"2026-03-03","last":null,"segments":[],"remainder_ms":0},"terminal":{"total_seconds":0,"started":"2026-03-03","last":null,"coverage":[],"carried":false},"browsers":{"total":0,"started":"2026-03-03","last":null,"tabs":{}},"obsidian":{"total":0,"started":"2026-03-03","last":null,"notes":[],"baseline":true}}
        """
        try json.write(to: dir.appendingPathComponent("source-totals.json"), atomically: true, encoding: .utf8)
        let totals = SourceTotals(directory: dir, clock: SourceTotals.Clock(now: now(), timeZone: denver))
        let view = try #require(totals.view())
        #expect(view.screenshotsTotal == 0)
        #expect(view.screenshotsStarted == "2026-03-03")
        #expect(view.audioSeconds == 1)
        #expect(totals.applyScreenshot(hash: "aa") == .applied)
        #expect(totals.applyScreenshot(hash: "aa") == .unchanged)
        #expect(totals.view()?.screenshotsTotal == 1)
    }

    @Test func postConfirmMissingFolderSurfacesAttentionWithChooserAndRecoversWhenBack() async throws {
        let reader = FakeShots()
        let engine = ScreenshotEngine(directory: try directory(), reader: reader, transport: FakeShotTransport(), timeZone: { self.denver })
        _ = await engine.allow(now: now(), pause: .running, paired: true)
        await engine.confirm(now: now())
        let healthy = await engine.tick(now: now(), pause: .running, serverURL: nil, paired: true, syncPaused: true)
        #expect(healthy.state == .on)

        reader.incomplete = true
        let unreadable = await engine.tick(now: now().addingTimeInterval(15), pause: .running, serverURL: nil, paired: true, syncPaused: true)
        #expect(unreadable.state == .needsAttention)
        #expect(unreadable.action == .chooseScreenshotFolder)
        #expect(unreadable.subline == ScreenshotCopy.folderUnreadable("Desktop"))

        reader.incomplete = false
        let recovered = await engine.tick(now: now().addingTimeInterval(30), pause: .running, serverURL: nil, paired: true, syncPaused: true)
        #expect(recovered.state == .on)
        #expect(recovered.action == nil)
    }

    @Test func turnedOffScreenshotsStayOffEvenWhenDeniedOrMoved() async throws {
        let reader = FakeShots()
        let engine = ScreenshotEngine(directory: try directory(), reader: reader, transport: FakeShotTransport(), timeZone: { self.denver })
        _ = await engine.allow(now: now(), pause: .running, paired: true)
        await engine.confirm(now: now())
        reader.denied = true
        let deniedWhileOn = await engine.tick(now: now(), pause: .running, serverURL: nil, paired: true, syncPaused: true)
        #expect(deniedWhileOn.state == .needsAttention)

        await engine.turnOff()
        let offWhileDenied = await engine.tick(now: now().addingTimeInterval(15), pause: .running, serverURL: nil, paired: true, syncPaused: true)
        #expect(offWhileDenied.state == .off)
        #expect(offWhileDenied.switchOn == false)

        // Even if system folder moves while OFF, source stays calm .off.
        reader.denied = false
        reader.folder = ScreenshotFolder(path: "/Users/a/Pictures", name: "Pictures", isDesktop: false)
        let offWhileMoved = await engine.tick(now: now().addingTimeInterval(30), pause: .running, serverURL: nil, paired: true, syncPaused: true)
        #expect(offWhileMoved.state == .off)
        #expect(offWhileMoved.switchOn == false)
    }

    @Test func customFolderIgnoresSystemMoveAndClearsLegacyMovedState() async throws {
        let dir = try directory()
        let reader = FakeShots()
        let engine = ScreenshotEngine(directory: dir, reader: reader, transport: FakeShotTransport(), timeZone: { self.denver })
        let custom = ScreenshotFolder(path: "/Users/a/Shots", name: "Shots", isDesktop: false)
        _ = await engine.choose(custom, now: now(), pause: .running, paired: true)
        await engine.confirm(now: now())
        reader.folder = ScreenshotFolder(path: "/Users/a/Documents", name: "Documents", isDesktop: false)
        let customStillOn = await engine.tick(now: now(), pause: .running, serverURL: nil, paired: true, syncPaused: true)
        #expect(customStillOn.state == .on)

        // Legacy persisted ledger with ownerChose == true and stale access == .moved self-heals on tick().
        let file = dir.appendingPathComponent("ledger.json")
        var legacy = try JSONDecoder().decode(ScreenshotLedger.self, from: Data(contentsOf: file))
        legacy.access = .moved
        legacy.movedName = "Documents"
        try JSONEncoder().encode(legacy).write(to: file, options: .atomic)
        let reloaded = ScreenshotEngine(directory: dir, reader: reader, transport: FakeShotTransport(), timeZone: { self.denver })
        let healed = await reloaded.tick(now: now().addingTimeInterval(15), pause: .running, serverURL: nil, paired: true, syncPaused: true)
        #expect(healed.state == .on)
    }

    @Test @MainActor func screenshotSourceParksWhenOffRecoversFromInitialTCCDenialAndSkipsRedundantSnapshotWrites() async throws {
        // 1. Fresh OFF state parks and emits 0 unchanged snapshot invalidations.
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let reader = FakeShots()
        let engine = ScreenshotEngine(directory: dir, reader: reader, transport: FakeShotTransport(), timeZone: { self.denver })
        let source = ScreenshotSource(
            engine: engine,
            pauseFact: { .running },
            paired: { true },
            syncPaused: { false },
            serverURL: { nil }
        )
        await source.start()
        for _ in 0..<40 {
            if source.workerLastScheduleForTesting != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(source.workerLastScheduleForTesting == .park)

        let beforeUpdate = source.workerTurnCountForTesting
        let app = AppState.forSnapshot()
        app.terminationDrainer = RecoveryDrainer()
        app.screenshotSource = source
        await app.appQuitCoordinator.prepareForUpdaterInstall()
        await app.recoverAfterFailedUpdaterInstall()
        try await waitUntil { source.workerTurnCountForTesting > beforeUpdate }
        #expect(source.workerLastScheduleForTesting == .park)

        let invalidations = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking {
            _ = source.snapshot
        } onChange: {
            invalidations.withLock { $0 += 1 }
        }
        let turnsBeforeNudge = source.workerTurnCountForTesting
        source.nudge()
        for _ in 0..<40 {
            if source.workerTurnCountForTesting > turnsBeforeNudge { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(source.workerLastScheduleForTesting == .park)
        #expect(invalidations.withLock { $0 } == 0)

        // Turning ON wakes a parked worker into active cadence.
        await source.turnOn()
        for _ in 0..<40 {
            if source.workerLastScheduleForTesting != .park { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(source.workerLastScheduleForTesting != .park)
        await source.shutdown()

        // 2. Initial TCC denial (consented + enabled + denied + !accessHeld -> action == .openScreenshotSettings)
        // must NOT park permanently so granting permission recovers without relaunch.
        let deniedDir = try directory()
        defer { try? FileManager.default.removeItem(at: deniedDir) }
        let deniedReader = FakeShots()
        deniedReader.denied = true
        let deniedEngine = ScreenshotEngine(directory: deniedDir, reader: deniedReader, transport: FakeShotTransport(), timeZone: { self.denver })
        _ = await deniedEngine.allow(now: now(), pause: .running, paired: true)
        let deniedSource = ScreenshotSource(
            engine: deniedEngine,
            pauseFact: { .running },
            paired: { true },
            syncPaused: { false },
            serverURL: { nil }
        )
        await deniedSource.start()
        for _ in 0..<40 {
            if deniedSource.workerLastScheduleForTesting != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(deniedSource.snapshot.action == .openScreenshotSettings)
        #expect(deniedSource.workerLastScheduleForTesting == .after(.seconds(15)))

        deniedReader.denied = false
        let turnsBeforeGrant = deniedSource.workerTurnCountForTesting
        deniedSource.nudge()
        for _ in 0..<40 {
            if deniedSource.workerTurnCountForTesting > turnsBeforeGrant { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(deniedSource.snapshot.action != .openScreenshotSettings)
        await deniedSource.shutdown()
    }

    // MARK: - A choice that can't be saved

    /// Screenshots that are on, with one waiting to go, and the app's own loop running.
    @MainActor private func runningSource(
        in dir: URL, reader: FakeShots, transport: FakeShotTransport = FakeShotTransport(), serverURL: String? = nil
    ) async throws -> ScreenshotSource {
        reader.files = [shot(when: Date().addingTimeInterval(-60))]
        let engine = ScreenshotEngine(directory: dir, reader: reader, transport: transport, timeZone: { self.denver })
        _ = await engine.allow(now: Date(), pause: .running, paired: true)
        await engine.confirm(now: Date())
        let source = ScreenshotSource(
            engine: engine, pauseFact: { .running }, paired: { true }, syncPaused: { false }, serverURL: { serverURL }
        )
        await source.start()
        return source
    }

    private func saved(in dir: URL) async -> ScreenshotSnapshot {
        await ScreenshotEngine(directory: dir, reader: FakeShots(), transport: FakeShotTransport())
            .snapshot(now: Date(), pause: .running, paired: true)
    }

    /// A file where the folder should be stops every save, whoever asks.
    private func blockSaving(_ isBlocked: Bool, in dir: URL) throws {
        let aside = dir.appendingPathExtension("aside")
        if isBlocked {
            try FileManager.default.moveItem(at: dir, to: aside)
            try Data().write(to: dir)
        } else {
            try FileManager.default.removeItem(at: dir)
            try FileManager.default.moveItem(at: aside, to: dir)
        }
    }

    @MainActor private func until(_ isDone: () -> Bool) async throws {
        for _ in 0..<500 {
            if isDone() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("it never happened")
    }

    @Test @MainActor func theLoopSavesAnOffLaterWithNothingLeftOn() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = try await runningSource(in: dir, reader: FakeShots())
        try await until { source.workerLastScheduleForTesting != nil }
        try blockSaving(true, in: dir)
        await source.turnOff()
        #expect(source.snapshot.state == .off)
        #expect(source.snapshot.isChoiceUnsaved)
        let turns = source.workerTurnCountForTesting
        try await until { source.workerTurnCountForTesting > turns }
        #expect(source.workerLastScheduleForTesting == .after(.seconds(15)))

        try blockSaving(false, in: dir)
        #expect(await saved(in: dir).state == .on)
        source.nudge()
        try await until { !source.snapshot.isChoiceUnsaved }
        #expect(await saved(in: dir).state == .off)
        try await until { source.workerLastScheduleForTesting == .park }
        await source.shutdown()
    }

    @Test @MainActor func aReceiptThatCantBeSavedIsRetriedWithoutTheNotice() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let transport = FakeShotTransport()
        transport.onSend = { try? self.blockSaving(true, in: dir) }
        let source = try await runningSource(in: dir, reader: FakeShots(), transport: transport, serverURL: "http://127.0.0.1:9")
        try await until { source.snapshot.isRetryOwed }
        #expect(transport.sent.count == 1)
        #expect(!source.snapshot.isChoiceUnsaved)
        try blockSaving(false, in: dir)
        source.nudge()
        try await until { !source.snapshot.isRetryOwed }
        #expect(await saved(in: dir).waiting == 0)
        await source.shutdown()
    }

    @Test @MainActor func anOffThatCouldntBeSavedIsTriedAgainAtQuit() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = try await runningSource(in: dir, reader: FakeShots())
        try await until { source.workerLastScheduleForTesting != nil }
        try blockSaving(true, in: dir)
        await source.turnOff()
        let turns = source.workerTurnCountForTesting
        try await until { source.workerTurnCountForTesting > turns }
        try blockSaving(false, in: dir)
        await source.shutdown()
        #expect(await saved(in: dir).state == .off)
    }

    @Test @MainActor func anOffChosenDuringALongLookIsSavedAtQuit() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let reader = FakeShots()
        let source = try await runningSource(in: dir, reader: reader)
        try await until { source.workerLastScheduleForTesting != nil }
        reader.isSlow = true
        source.nudge()
        try await until { reader.isListing }
        let off = Task { await source.turnOff() }
        await Task.yield()
        await source.shutdown()
        #expect(await saved(in: dir).state == .off)
        reader.isSlow = false
        await off.value
    }

    @Test @MainActor func anOffChosenDuringASendThatNeverAnswersIsSavedAtQuit() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let transport = FakeShotTransport()
        // Quitting ends the task it waits in.
        transport.onSend = { while !Task.isCancelled { try? await Task.sleep(for: .seconds(600)) } }
        let source = try await runningSource(in: dir, reader: FakeShots(), transport: transport, serverURL: "http://127.0.0.1:9")
        try await until { !transport.sent.isEmpty }
        let off = Task { await source.turnOff() }
        await Task.yield()
        await source.shutdown()
        #expect(await saved(in: dir).state == .off)
        await off.value
    }

    @Test @MainActor func screenshotSourceDefersServerURLWhenOffOrUnconfirmed() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let reader = FakeShots()
        let transport = FakeShotTransport()
        let recent = Date().addingTimeInterval(-60)
        reader.files = [shot(path: "/Users/a/Desktop/one.png", hash: "one", when: recent)]
        let engine = ScreenshotEngine(directory: dir, reader: reader, transport: transport, timeZone: { self.denver })

        let urlCalls = OSAllocatedUnfairLock(initialState: 0)
        let source = ScreenshotSource(
            engine: engine,
            pauseFact: { .running },
            paired: { true },
            syncPaused: { false },
            serverURL: {
                urlCalls.withLock { $0 += 1 }
                return "http://127.0.0.1:5015"
            },
            runsLoop: false
        )

        // OFF (never allowed): needsServerURL is false -> 0 serverURL calls.
        #expect(await engine.needsServerURL() == false)
        await source.retryCount()
        #expect(urlCalls.withLock { $0 } == 0)

        // Allowed but unconfirmed: still 0 serverURL calls.
        _ = await engine.allow(now: Date(), pause: .running, paired: true)
        #expect(await engine.needsServerURL() == false)
        await source.retryCount()
        #expect(urlCalls.withLock { $0 } == 0)

        // Positive twin: confirmed + enabled -> serverURL IS called and screenshot delivers.
        await source.confirm()
        #expect(await engine.needsServerURL() == true)
        #expect(urlCalls.withLock { $0 } >= 1)
        #expect(transport.sent.map(\.hash) == ["one"])

        // Turned off again -> needsServerURL false -> 0 additional serverURL calls.
        let callsAfterDeliver = urlCalls.withLock { $0 }
        await source.turnOff()
        #expect(await engine.needsServerURL() == false)
        await source.retryCount()
        #expect(urlCalls.withLock { $0 } == callsAfterDeliver)
    }

    @Test func confirmAndFactsDeliveredLookupAndIndexByIDParity() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let t0 = now()
        let taken = t0.addingTimeInterval(-600)

        func cloudShot(path: String, bytes: Int, when: Date) -> ScreenshotCandidate {
            ScreenshotCandidate(
                path: path,
                marked: true,
                platformDate: when,
                fileDate: when,
                byteCount: bytes,
                stable: true,
                header: Data(),
                sha256: nil,
                pixelCount: nil,
                unreadable: false,
                fileExtension: "png",
                cloudOnly: true
            )
        }

        let matchedCloud = cloudShot(path: "/Users/a/Desktop/shared-cloud.png", bytes: 200, when: taken)
        let negativeTwinCloud = cloudShot(
            path: "/Users/a/Desktop/shared-cloud.png",
            bytes: 999,
            when: taken.addingTimeInterval(10)
        )
        let unreadableCandidate = ScreenshotCandidate(
            path: "/Users/a/Desktop/bad.png",
            marked: true,
            platformDate: taken,
            fileDate: taken,
            byteCount: 77,
            stable: true,
            header: Data(),
            sha256: nil,
            pixelCount: nil,
            unreadable: true,
            fileExtension: "png"
        )

        var seed = ScreenshotLedger()
        seed.consented = true
        seed.enabled = true
        seed.confirmed = false
        seed.path = "/Users/a/Desktop"
        seed.folderName = "Desktop"
        seed.isDesktop = true
        seed.systemPathAtConsent = "/Users/a/Desktop"
        seed.access = .ok
        seed.accessHeld = true
        seed.movedName = "Desktop"
        seed.span = .last30Days
        seed.items = [
            ScreenshotStoredItem(
                id: "delivered-local", path: "/Users/a/Desktop/delivered-local.png", outcome: .delivered,
                capturedAt: taken, takenFrom: "platform", byteCount: 32, fileName: "a.png",
                inFrozen: true, fileExtension: "png"
            ),
            // Two delivered rows sharing the same path; matchedCloud matches the SECOND row.
            ScreenshotStoredItem(
                id: "other-cloud-hash-1", path: "/Users/a/Desktop/shared-cloud.png", outcome: .delivered,
                capturedAt: taken, takenFrom: "platform", byteCount: 100, fileName: "c1.png",
                inFrozen: true, fileExtension: "png"
            ),
            ScreenshotStoredItem(
                id: "other-cloud-hash-2", path: "/Users/a/Desktop/shared-cloud.png", outcome: .delivered,
                capturedAt: taken, takenFrom: "platform", byteCount: 200, fileName: "c2.png",
                inFrozen: true, fileExtension: "png"
            ),
            ScreenshotStoredItem(
                id: "refused-hash", path: "/Users/a/Desktop/refused.png", outcome: .refused,
                capturedAt: taken, takenFrom: "platform", byteCount: 32, fileName: "r.png",
                inFrozen: false, fileExtension: "png"
            ),
            ScreenshotStoredItem(
                id: "deleted-hash", path: "/Users/a/Desktop/old-path.png", outcome: .deleted,
                capturedAt: taken, takenFrom: "platform", byteCount: 32, fileName: "d.png",
                inFrozen: false, fileExtension: "png"
            ),
            ScreenshotStoredItem(
                id: "path:/Users/a/Desktop/bad.png", path: "/Users/a/Desktop/bad.png", outcome: .unreadable,
                capturedAt: taken.addingTimeInterval(-5), takenFrom: nil, byteCount: 10, fileName: nil,
                inFrozen: false, fileExtension: "png"
            ),
            // Duplicate-id rows: confirm(now:) must update ONLY the first occurrence.
            ScreenshotStoredItem(
                id: "dup-id", path: "/Users/a/Desktop/dup.png", outcome: .refused,
                capturedAt: taken, takenFrom: "platform", byteCount: 32, fileName: "dup1.png",
                inFrozen: false, fileExtension: "png"
            ),
            ScreenshotStoredItem(
                id: "dup-id", path: "/Users/a/Desktop/dup.png", outcome: .refused,
                capturedAt: taken, takenFrom: "platform", byteCount: 32, fileName: "dup2.png",
                inFrozen: false, fileExtension: "png"
            ),
        ]

        var files: [ScreenshotCandidate] = [
            shot(path: "/Users/a/Desktop/delivered-local.png", hash: "delivered-local", when: taken),
            matchedCloud,
            negativeTwinCloud,
            shot(path: "/Users/a/Desktop/refused.png", hash: "refused-hash", when: taken),
            shot(path: "/Users/a/Desktop/back-path.png", hash: "deleted-hash", when: taken),
            unreadableCandidate,
            shot(path: "/Users/a/Desktop/dup.png", hash: "dup-id", when: taken),
        ]
        let freshCount = 1_000
        for i in 0..<freshCount {
            files.append(shot(
                path: "/Users/a/Desktop/fresh-\(String(format: "%04d", i)).png",
                hash: "fresh-hash-\(i)",
                when: taken.addingTimeInterval(Double(i % 60))
            ))
        }
        seed.seenCandidates = files.map(ScreenshotCandidateRecord.init)
        try JSONEncoder().encode(seed).write(to: dir.appendingPathComponent("ledger.json"))

        let reader = FakeShots()
        reader.files = files
        let engine = ScreenshotEngine(directory: dir, reader: reader, transport: FakeShotTransport(), timeZone: { self.denver })

        // Before confirm(now:): snapshot() exercises facts(now:pause:paired:) -> DeliveredLookup skips
        // delivered-local and matchedCloud (second multi-row entry), while counting negativeTwinCloud +
        // refused + deleted + unreadable + dup + 1000 fresh = 1005.
        let preConfirm = await engine.snapshot(now: t0, pause: .running, paired: true)
        #expect(preConfirm.confirmTitle == ScreenshotCopy.confirmTitle(spanFromToday: false, count: freshCount + 5))

        await engine.confirm(now: t0)
        let saved = try JSONDecoder().decode(
            ScreenshotLedger.self,
            from: Data(contentsOf: dir.appendingPathComponent("ledger.json"))
        )

        // Delivered rows stayed inFrozen == false.
        let deliveredRows = saved.items.filter { $0.outcome == .delivered }
        #expect(deliveredRows.count == 3)
        #expect(deliveredRows.allSatisfy { !$0.inFrozen })

        // Negative-twin cloud candidate queued as .pending (inFrozen == true).
        let negRow = try #require(saved.items.first { $0.id == negativeTwinCloud.cloudIdentity })
        #expect(negRow.outcome == .pending)
        #expect(negRow.inFrozen)

        // Refused row joined frozen while staying .refused.
        let refusedRow = try #require(saved.items.first { $0.id == "refused-hash" })
        #expect(refusedRow.outcome == .refused)
        #expect(refusedRow.inFrozen)

        // Deleted row became .pending with updated path.
        let deletedRow = try #require(saved.items.first { $0.id == "deleted-hash" })
        #expect(deletedRow.outcome == .pending)
        #expect(deletedRow.inFrozen)
        #expect(deletedRow.path == "/Users/a/Desktop/back-path.png")

        // Unreadable row replaced in place with updated byteCount.
        let badRow = try #require(saved.items.first { $0.id == "path:/Users/a/Desktop/bad.png" })
        #expect(badRow.outcome == .unreadable)
        #expect(badRow.byteCount == 77)
        #expect(badRow.inFrozen)

        // Duplicate-id rows updated ONLY the first occurrence.
        let dupRows = saved.items.filter { $0.id == "dup-id" }
        #expect(dupRows.count == 2)
        #expect(dupRows[0].inFrozen == true)
        #expect(dupRows[1].inFrozen == false)

        // All 1,000 fresh items appended in exact order.
        let freshIDs = saved.items.filter { $0.id.hasPrefix("fresh-hash-") }.map(\.id)
        #expect(freshIDs == (0..<freshCount).map { "fresh-hash-\($0)" })
    }

    @Test @MainActor func screenshotSourceBacksOffRetriesWhileCappingWorkerScheduleAndResetsOnReconnect() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let start = now()
        let clock = OSAllocatedUnfairLock(initialState: start)
        let reader = FakeShots()
        reader.files = [
            shot(path: "/Users/a/Desktop/one.png", hash: "one", when: start.addingTimeInterval(-60)),
        ]

        final class ControllableShotTransport: ScreenshotTransport, @unchecked Sendable {
            private let lock = NSLock()
            var capThrows = false
            var capCalls = 0
            var sendCalls = 0
            var nextAnswer: FolderSyncAnswer = .retry
            var onCap: (@Sendable () async -> Void)?
            var onSend: (@Sendable () async -> Void)?

            func capabilities(serverURL: String) async throws -> [String] {
                let shouldThrow = lock.withLock {
                    capCalls += 1
                    return capThrows
                }
                await onCap?()
                if shouldThrow { throw URLError(.cannotConnectToHost) }
                return ["screenshots"]
            }

            func send(
                _ upload: ScreenshotUpload, serverURL: String, isCurrent: @Sendable () async -> Bool
            ) async -> FolderSyncAnswer {
                guard await isCurrent() else { return .retry }
                lock.withLock { sendCalls += 1 }
                await onSend?()
                return lock.withLock { nextAnswer }
            }
        }

        let transport = ControllableShotTransport()
        let engine = ScreenshotEngine(directory: dir, reader: reader, transport: transport, timeZone: { self.denver })
        let reachable = OSAllocatedUnfairLock(initialState: false)
        var syncPaused = false

        let source = ScreenshotSource(
            engine: engine,
            pauseFact: { .running },
            paired: { true },
            syncPaused: { syncPaused },
            serverURL: { reachable.withLock { $0 } ? "http://127.0.0.1:5015" : nil },
            now: { clock.withLock { $0 } },
            runsLoop: false
        )

        _ = await engine.allow(now: start, pause: .running, paired: true)
        await engine.confirm(now: start)

        // 1. Offline (serverURL == nil) during open backfill -> 15s (NOT 1s).
        #expect(await source.runPassForTesting() == .after(.seconds(15)))
        #expect(transport.capCalls == 0)

        // 2. syncPaused == true during open backfill -> 15s (NOT 1s).
        reachable.withLock { $0 = true }
        syncPaused = true
        #expect(await source.runPassForTesting() == .after(.seconds(15)))
        #expect(transport.capCalls == 0)

        // 3. Thrown capabilities advancing clock during await uses post-await now() for 5s backoff
        //    (NOT pre-await now(), which would yield 2s after a 3s slow failure), then 10s, then 20s capped at 15s.
        syncPaused = false
        transport.capThrows = true
        transport.onCap = {
            clock.withLock { $0 = $0.addingTimeInterval(3) }
        }
        #expect(await source.runPassForTesting() == .after(.seconds(5)))
        #expect(transport.capCalls == 1)
        transport.onCap = nil

        // Plain nudge() 2s later does NOT reset backoff -> 0 extra capCalls.
        clock.withLock { $0 = $0.addingTimeInterval(2) }
        source.nudge()
        #expect(await source.runPassForTesting() == .after(.seconds(3)))
        #expect(transport.capCalls == 1)

        // Advance past 5s -> fails again -> 10s backoff.
        clock.withLock { $0 = $0.addingTimeInterval(4) }
        #expect(await source.runPassForTesting() == .after(.seconds(10)))
        #expect(transport.capCalls == 2)

        // Advance past 10s -> fails again -> 20s backoff, schedule capped at 15s!
        clock.withLock { $0 = $0.addingTimeInterval(11) }
        #expect(await source.runPassForTesting() == .after(.seconds(15)))
        #expect(transport.capCalls == 3)

        // 4. syncPausedChanged(false) resets backoff immediately; a slow failing .retry advancing clock
        //    during await arms 5s from post-await now() (NOT pre-await).
        transport.capThrows = false
        transport.nextAnswer = .retry
        transport.onSend = {
            clock.withLock { $0 = $0.addingTimeInterval(3) }
        }
        source.syncPausedChanged(false)
        #expect(await source.runPassForTesting() == .after(.seconds(5)))
        #expect(transport.sendCalls == 1)
        transport.onSend = nil

        // While backed off, 0 transport.send calls happen.
        clock.withLock { $0 = $0.addingTimeInterval(2) }
        #expect(await source.runPassForTesting() == .after(.seconds(3)))
        #expect(transport.sendCalls == 1)

        // 5. Mid-flight tunnelReconnected() during a failing .retry must NOT leave backoff armed!
        source.tunnelReconnected()
        transport.onSend = {
            await MainActor.run { source.tunnelReconnected() }
        }
        #expect(await source.runPassForTesting() == .after(.seconds(1)))
        #expect(transport.sendCalls == 2)

        // 6. Mid-send pause returning .retry when !isDeliveryAllowed() must NOT arm backoff:
        //    flipping syncPaused back to false WITHOUT calling syncPausedChanged(false) sends immediately!
        transport.onSend = {
            await MainActor.run { syncPaused = true }
        }
        #expect(await source.runPassForTesting() == .after(.seconds(15)))
        #expect(transport.sendCalls == 3)
        transport.onSend = nil
        syncPaused = false
        transport.nextAnswer = .ahead
        #expect(await source.runPassForTesting() == .after(.seconds(5))) // fresh 5s -> proves #6 did NOT arm backoff!
        #expect(transport.sendCalls == 4)

        // 7. Grow backoff to 10s, let it expire WITHOUT calling tunnelReconnected(), deliver shot 1
        //    (case .succeeded: backoff.reset()), then add shot 2 and fail with .retry -> restarts at 5s (NOT 20s)!
        clock.withLock { $0 = $0.addingTimeInterval(6) }
        #expect(await source.runPassForTesting() == .after(.seconds(10)))
        #expect(transport.sendCalls == 5)

        clock.withLock { $0 = $0.addingTimeInterval(11) }
        transport.nextAnswer = .delivered
        #expect(await source.runPassForTesting() == .after(.seconds(15))) // shot 1 delivered, backfill complete!
        #expect(transport.sendCalls == 6)

        // Add a new screenshot after .succeeded reset backoff: failing with .retry starts fresh at 5s (NOT 20s)!
        // (Post-backfill `snapshot.busy == false` keeps the 15s worker cadence, so prove the 5s backoff window
        // directly: blocked at +4s, then retries at +6s < 20s!)
        reader.files.append(
            shot(path: "/Users/a/Desktop/two.png", hash: "two", when: clock.withLock { $0 }.addingTimeInterval(-5))
        )
        transport.nextAnswer = .retry
        #expect(await source.runPassForTesting() == .after(.seconds(15)))
        #expect(transport.sendCalls == 7)

        clock.withLock { $0 = $0.addingTimeInterval(4) } // < 5s -> still backed off
        #expect(await source.runPassForTesting() == .after(.seconds(15)))
        #expect(transport.sendCalls == 7)

        clock.withLock { $0 = $0.addingTimeInterval(2) } // 6s (>= 5s, < 20s) -> delivers immediately!
        transport.nextAnswer = .delivered
        let afterDeliver = await source.runPassForTesting()
        #expect(transport.sendCalls == 8)
        #expect(afterDeliver == .after(.seconds(15)))
    }
}

private actor DeliveryReports {
    var count = 0
    func add() { count += 1 }
}

private final class FakeShots: ScreenshotReading, @unchecked Sendable {
    var folder = ScreenshotFolder(path: "/Users/a/Desktop", name: "Desktop", isDesktop: true)
    var files: [ScreenshotCandidate] = []
    var listCount = 0
    var denied = false
    var incomplete = false
    /// A listing goes on until it is ended.
    var isSlow = false
    private(set) var isListing = false
    let look = FolderSyncLook()
    var download: @Sendable (ScreenshotCandidate) throws -> Void = { _ in }

    func startDownload(_ file: ScreenshotCandidate) throws { try download(file) }

    func systemFolder() -> ScreenshotFolder { folder }
    func homePath() -> String { "/Users/a" }
    func list(_ folder: ScreenshotFolder, now: Date) -> ScreenshotList {
        listCount += 1
        isListing = true
        defer { isListing = false }
        let longest = Date().addingTimeInterval(20)
        while isSlow, Date() < longest {
            if look.isEnded { return .failed }
            Thread.sleep(forTimeInterval: 0.01)
        }
        if denied { return .denied }
        if incomplete { return .failed }
        return .files(files)
    }
}

private final class FakeShotTransport: ScreenshotTransport, @unchecked Sendable {
    var capability = ["screenshots"]
    var answers: [FolderSyncAnswer] = [.delivered]
    var sent: [ScreenshotUpload] = []
    var onSend: (@Sendable () async -> Void)?

    func capabilities(serverURL: String) async throws -> [String] { capability }

    func send(
        _ upload: ScreenshotUpload, serverURL: String, isCurrent: @Sendable () async -> Bool
    ) async -> FolderSyncAnswer {
        guard await isCurrent() else { return .retry }
        sent.append(upload)
        await onSend?()
        if answers.isEmpty { return .delivered }
        return answers.removeFirst()
    }
}

@Suite("Screenshots reading")
struct ScreenshotReadCacheTests {
    @Test func aFileIsHashedOnceUntilItChanges() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("shots-read-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("shot.png")
        let then = Date().addingTimeInterval(-60).rounded()
        func write(_ byte: UInt8, modified: Date) throws -> FolderSyncFile {
            var bytes = ScreenshotBytes.pngHeader(width: 2, height: 3)
            bytes.append(contentsOf: [UInt8](repeating: byte, count: 64))
            try bytes.write(to: url)
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
            return try #require(FolderSyncFile.probe(path: url.path))
        }
        let cache = ScreenshotReadCache()
        let first = ScreenshotMacReader.read(url, entry: try write(1, modified: then), created: nil, now: Date(), cache: cache)
        let sameKey = ScreenshotMacReader.read(url, entry: try write(2, modified: then), created: nil, now: Date(), cache: cache)
        #expect(first.sha256 != nil)
        #expect(sameKey.sha256 == first.sha256)
        #expect(cache.count == 1)
        let changed = ScreenshotMacReader.read(url, entry: try write(2, modified: then.addingTimeInterval(5)), created: nil, now: Date(), cache: cache)
        #expect(changed.sha256 != first.sha256)
        cache.keep(paths: [])
        #expect(cache.count == 0)
    }

    @Test func aListingCutShortReadsNothingMoreAndIsNotWhole() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("shots-end-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try ScreenshotBytes.pngHeader(width: 2, height: 3).write(to: dir.appendingPathComponent("shot.png"))
        let folder = ScreenshotFolder(path: dir.path, name: "Shots", isDesktop: false)
        let reader = ScreenshotMacReader()
        #expect(reader.list(folder, now: Date()) == .files([]))
        await reader.look.quit { #expect(reader.list(folder, now: Date()) == .failed) }
        #expect(reader.list(folder, now: Date()) == .files([]))
    }

    @Test func stagingUsesTheSelectedMarkedBytesAndRejectsAReplacement() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("shots-stage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("shot.png")
        let selected = ScreenshotBytes.pngHeader(width: 2, height: 3)
        try selected.write(to: source)
        let mark = try PropertyListSerialization.data(fromPropertyList: true, format: .binary, options: 0)
        try #require(mark.withUnsafeBytes {
            setxattr(source.path, ScreenshotMac.screenCaptureAttribute, $0.baseAddress, $0.count, 0, 0)
        } == 0)
        let entry = try #require(FolderSyncFile.probe(path: source.path))
        let candidate = ScreenshotMacReader.read(
            source, entry: entry, created: nil, now: Date().addingTimeInterval(5)
        )
        let upload = ScreenshotUpload(
            sourcePath: source.path, fileName: "screenshot_screen.png", day: "20261117",
            segment: "133000_1", capturedAt: "2026-11-17T13:30:00Z", takenFrom: "platform",
            hash: try #require(candidate.sha256)
        )
        let staged = dir.appendingPathComponent("correct")
        #expect(ScreenshotMacReader.stage(upload, at: staged))
        #expect(try Data(contentsOf: staged) == selected)
        try ScreenshotBytes.pngHeader(width: 7, height: 8).write(to: source)
        #expect(!ScreenshotMacReader.stage(upload, at: dir.appendingPathComponent("changed")))
        try FileManager.default.removeItem(at: source)
        try FileManager.default.createSymbolicLink(at: source, withDestinationURL: staged)
        let symlinkStage = dir.appendingPathComponent("symlink")
        #expect(!ScreenshotMacReader.stage(upload, at: symlinkStage))
        #expect(!FileManager.default.fileExists(atPath: symlinkStage.path))
    }
}

private extension Date {
    func rounded() -> Date { Date(timeIntervalSince1970: timeIntervalSince1970.rounded(.down)) }
}
