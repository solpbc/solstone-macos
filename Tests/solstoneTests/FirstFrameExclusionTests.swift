// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import os
@preconcurrency import ScreenCaptureKit
import SolstoneCore
import Testing
@testable import solstone

/// A segment's streams start with filters that keep out what the plan does, or they wait.
@Suite("First frame exclusions")
@MainActor
struct FirstFrameExclusionTests {
    // MARK: - What a listing gives

    @Test func anUnlistedAppWithAWindowIsKeptOutByNamingTheOthers() {
        var plan = ExclusionPlan()
        plan.hiddenPIDs = [10, 20]
        plan.wholeAppPIDs = [10]
        plan.exceptedWindowIDs = [200]

        let choice = plan.filterChoice(listedPIDs: [1, 2, 20], listedWindowIDs: [5, 200], onScreenPIDs: [1, 10, 20])
        #expect(choice == FilterChoice(shape: .only([1, 2]), keptOutWhole: [10], isComplete: false))
    }

    @Test func anUnlistedAppWithNoWindowChangesNothing() {
        var plan = ExclusionPlan()
        plan.hiddenPIDs = [10, 20]
        plan.wholeAppPIDs = [10, 20]

        let choice = plan.filterChoice(listedPIDs: [1, 20], listedWindowIDs: [], onScreenPIDs: [1, 20])
        #expect(choice == FilterChoice(shape: .leavingOut([20], lettingIn: []), keptOutWhole: [20], isComplete: false))
    }

    @Test func anUnlistedWindowToLetInIsLeftOutForNow() {
        var plan = ExclusionPlan()
        plan.hiddenPIDs = [20]
        plan.exceptedWindowIDs = [200, 201]

        let missing = plan.filterChoice(listedPIDs: [1, 20], listedWindowIDs: [200], onScreenPIDs: [])
        #expect(missing == FilterChoice(shape: .leavingOut([20], lettingIn: [200]), keptOutWhole: [], isComplete: false))
        let whole = plan.filterChoice(listedPIDs: [1, 20], listedWindowIDs: [200, 201, 7], onScreenPIDs: [])
        #expect(whole == FilterChoice(shape: .leavingOut([20], lettingIn: [200, 201]), keptOutWhole: [], isComplete: true))
    }

    // MARK: - The filters a segment starts with

    @Test func windowsThatCannotBeReadRuleNothingOut() {
        var plan = ExclusionPlan()
        plan.hiddenPIDs = [10]
        plan.wholeAppPIDs = [10]

        #expect(plan.filterChoice(listedPIDs: [1], listedWindowIDs: [], onScreenPIDs: []).shape == .only([1]))
        #expect(!plan.isKept(byLeavingOut: [10], lettingIn: [], onScreen: []))
    }

    @Test func aCompleteListingStartsTheStreamAtOnce() async throws {
        let root = try makeTempDirectory("first-frame-ordinary"); defer { try? FileManager.default.removeItem(at: root) }
        let rig = Rig()
        rig.openSecret(pid: 10)
        rig.listing = { .init(pids: [1, 10], windowIDs: [100]) }

        let filter = try #require(await rig.start()[1])
        #expect(filter.listingFailure == nil)
        #expect(rig.display.shape(of: filter) == .leavingOut([10], lettingIn: []))
        #expect(rig.manager.currentPlan.hiddenPIDs == [10])

        let factory = FakeCaptureStreamFactory()
        let capturer = try capturer(root, filter, factory)
        try await capturer.start()
        #expect(!capturer.isWaitingForFilter)
        #expect(factory.createdFilters.count == 1 && factory.createdFilters.first === filter)
        await capturer.stop()
    }

    @Test func aFirstSegmentThatCannotListWaitsForOneThatCan() async throws {
        let root = try makeTempDirectory("first-frame-cold"); defer { try? FileManager.default.removeItem(at: root) }
        let rig = Rig()
        rig.openSecret(pid: 10)

        let filter = try #require(await rig.start()[1])
        #expect(filter.listingFailure != nil)
        #expect(filter !== rig.base[1])
        #expect(rig.base[1]?.listingFailure == nil)

        let factory = FakeCaptureStreamFactory()
        let capturer = try capturer(root, filter, factory)
        rig.apply = { filters in
            let filter = try #require(filters[1])
            try await capturer.updateContentFilter(filter)
        }
        try await capturer.start()
        #expect(factory.createdStreams.isEmpty)
        await rig.tick()
        #expect(factory.createdStreams.isEmpty, "still nothing listed")

        rig.listing = { .init(pids: [1, 10]) }
        await rig.tick()
        try await eventually("the stream never started") { !capturer.isWaitingForFilter }
        #expect(factory.createdStreams.count == 1)
        #expect(rig.display.shape(of: factory.createdFilters.first) == .leavingOut([10], lettingIn: []))
        capturer.handleFrameFromOutput(
            generation: capturer._streamGenerationForTesting, pixelBuffer: makeTestPixelBuffer(), isIdle: false, epoch: 0)
        #expect(capturer._submittedVideoFrameCountForTesting == 1)

        // The plan is committed once the running stream has taken it.
        await rig.tick()
        #expect(factory.createdStreams.first?.updateCount.count == 1)
        #expect(rig.manager.currentPlan.hiddenPIDs == [10])
        await capturer.stop()
    }

    @Test func anAppThatWasOpenedAgainIsNotLeftToTheLastFilters() async throws {
        let rig = Rig()
        rig.openSecret(pid: 10)
        rig.listing = { .init(pids: [1, 10]) }
        let first = try #require(await rig.start()[1])

        rig.listing = Rig.nothingListed
        #expect(await rig.start()[1] === first, "the same app is still kept out by them")

        rig.openSecret(pid: 20)
        let next = try #require(await rig.start()[1])
        #expect(next !== first)
        #expect(next.listingFailure != nil)
    }

    @Test func anAppWithNoWindowDoesNotStopTheLastFiltersBeingUsed() async throws {
        let rig = Rig()
        rig.openSecret(pid: 10)
        rig.apps.append(ExclusionApp(pid: 30, name: "Secret", bundleIdentifier: "com.example.secret"))
        rig.listing = { .init(pids: [1, 10]) }
        let first = try #require(await rig.start()[1])
        #expect(first.listingFailure == nil)

        rig.listing = Rig.nothingListed
        #expect(await rig.start()[1] === first)
    }

    @Test func aWindowNoLongerLetInIsNotLeftToTheLastFilters() async throws {
        let rig = Rig(patterns: ["diary"])
        rig.apps = [ExclusionApp(pid: 20, name: "Notes", bundleIdentifier: "com.example.notes")]
        let plain = ExclusionWindow(id: 200, pid: 20, ownerName: "Notes", title: "groceries", layer: 0)
        let diary = ExclusionWindow(id: 201, pid: 20, ownerName: "Notes", title: "diary", layer: 0)
        rig.windows = [plain, diary]
        rig.listing = { .init(pids: [1, 20], windowIDs: [200, 201]) }
        let first = try #require(await rig.start()[1])
        #expect(rig.display.shape(of: first) == .leavingOut([20], lettingIn: [200]))

        rig.listing = Rig.nothingListed
        #expect(await rig.start()[1] === first)
        rig.windows = [diary]
        #expect(await rig.start()[1] === first, "the window it lets in is gone")

        rig.windows = [ExclusionWindow(id: 200, pid: 20, ownerName: "Notes", title: "diary", layer: 0), diary]
        #expect(try #require(await rig.start()[1]).listingFailure != nil)
    }

    @Test(arguments: [false, true])
    func anUnlistedAppOnScreenIsKeptOutOfTheFirstFrame(_ opensWhileListing: Bool) async throws {
        let rig = Rig()
        rig.openSecret(pid: 10)
        let window = rig.windows
        if opensWhileListing {
            rig.windows = [ExclusionWindow(id: 20, pid: 2, ownerName: "Notes", title: "", layer: 0)]
        }
        rig.listing = { rig.windows = window; return .init(pids: [1, 2]) }

        let filter = try #require(await rig.start()[1])
        #expect(filter.listingFailure == nil)
        #expect(rig.display.shape(of: filter) == .only([1, 2]))
        #expect(filter.keptOutPIDs == [10])

        rig.listing = { .init(pids: [1, 2, 10]) }
        await rig.tick()
        #expect(rig.applied.count == 1)
        #expect(rig.display.shape(of: rig.applied.last?[1]) == .leavingOut([10], lettingIn: []))
        #expect(rig.manager.currentPlan.hiddenPIDs == [10])
    }

    @Test func filtersThatNameWhatMayBeCapturedAreNotUsedAgain() async throws {
        let rig = Rig()
        rig.openSecret(pid: 10)
        rig.listing = { .init(pids: [1, 2]) }
        let naming = try #require(await rig.start()[1])
        #expect(rig.display.shape(of: naming) == .only([1, 2]))

        rig.listing = Rig.nothingListed
        let next = try #require(await rig.start()[1])
        #expect(next !== naming)
        #expect(next.listingFailure != nil)
    }

    @Test func aRunningStreamKeepsAnAppOutWhenALaterListingMissesIt() async throws {
        let rig = Rig(patterns: ["diary"])
        rig.openSecret(pid: 10)
        rig.listing = { .init(pids: [1, 10, 20]) }
        _ = await rig.start()

        // Something else changes the plan, and this listing doesn't have the app.
        rig.apps.append(ExclusionApp(pid: 20, name: "Notes", bundleIdentifier: "com.example.notes"))
        rig.windows.append(ExclusionWindow(id: 200, pid: 20, ownerName: "Notes", title: "diary", layer: 0))
        rig.listing = { .init(pids: [1, 20]) }
        await rig.tick()
        #expect(rig.applied.count == 1)
        #expect(rig.display.shape(of: rig.applied.last?[1]) == .only([1]))
    }

    @Test func aTickFromTheSegmentBeforeDoesNotReachTheNewOne() async throws {
        let rig = Rig()
        rig.openSecret(pid: 10)
        rig.listing = { .init(pids: [1, 10]) }
        let gate = OneShotContinuationGate()
        rig.listingGate = gate
        let stale = Task { await rig.tick() }
        try await eventually("the tick never listed") { rig.listings.count == 1 }

        rig.listing = Rig.nothingListed
        #expect(try #require(await rig.start()[1]).listingFailure != nil)
        rig.listing = { .init(pids: [1, 10]) }
        gate.release()
        await stale.value
        #expect(rig.applied.isEmpty)

        await rig.tick()
        #expect(rig.applied.count == 1)
    }

    @Test func aSegmentThatWasGivenUpOnDoesNotSpeakForTheNextOne() async throws {
        let rig = Rig()
        rig.openSecret(pid: 10)
        let gate = OneShotContinuationGate()
        defer { gate.release() }
        rig.listingGate = gate
        let givenUp = Task { _ = await rig.start() }
        try await eventually("the first segment never listed") { rig.listings.count == 1 }
        #expect(try #require(await rig.start()[1]).listingFailure != nil)

        rig.listing = { .init(pids: [1, 10]) }
        gate.release()
        await givenUp.value
        await rig.tick()
        #expect(rig.applied.count == 1, "the waiting stream still gets its filter")
    }

    @Test func nothingToKeepOutNeedsNoListing() async throws {
        let rig = Rig()
        #expect(await rig.start()[1] === rig.base[1])
        #expect(rig.listings.count == 0)
        #expect(rig.base[1]?.listingFailure == nil)
    }

    // MARK: - A stream that waits

    @Test func aRefusedPermissionIsReportedAtOnce() async throws {
        let root = try makeTempDirectory("first-frame-refused"); defer { try? FileManager.default.removeItem(at: root) }
        let rig = Rig()
        rig.openSecret(pid: 10)
        rig.listing = { throw Self.refused }
        let factory = FakeCaptureStreamFactory()
        let capturer = try capturer(root, #require(await rig.start()[1]), factory)

        await #expect { try await capturer.start() } throws: { isPermissionError($0) }
        #expect(!capturer.isWaitingForFilter)
        #expect(factory.createdStreams.isEmpty)
    }

    @Test func aWaitingStreamThatFailsIsTriedThreeTimes() async throws {
        let root = try makeTempDirectory("first-frame-failing"); defer { try? FileManager.default.removeItem(at: root) }
        let factory = FakeCaptureStreamFactory((0..<4).map { _ in FakeCaptureStream(startError: FakeCaptureError.startFailed) })
        let capturer = try capturer(root, Self.unlisted, factory)
        let reports = Reports(capturer)
        try await capturer.start()

        for attempt in 1...3 {
            #expect(capturer.isWaitingForFilter)
            #expect(reports.stopped == 0)
            try await eventually("attempt \(attempt) never came") {
                if factory.createdStreams.count < attempt { try? await capturer.updateContentFilter(SCContentFilter()) }
                return factory.createdStreams.count == attempt
            }
        }
        try await eventually("it never gave up") { !capturer.isWaitingForFilter }
        #expect(reports.stopped == 1)
        #expect(reports.failed == 1)
        try await capturer.updateContentFilter(SCContentFilter())
        #expect(factory.createdStreams.count == 3)
        await capturer.stop()
    }

    @Test func aWaitingStreamThatIsRefusedStopsAtOnce() async throws {
        let root = try makeTempDirectory("first-frame-refused-later"); defer { try? FileManager.default.removeItem(at: root) }
        let factory = FakeCaptureStreamFactory([FakeCaptureStream(startError: Self.refused)])
        let capturer = try capturer(root, Self.unlisted, factory)
        let reports = Reports(capturer)
        try await capturer.start()

        try? await capturer.updateContentFilter(SCContentFilter())
        try await eventually("it kept waiting") { !capturer.isWaitingForFilter }
        #expect(reports.stopped == 1)
        #expect(reports.failed == 0)
        #expect(factory.createdStreams.count == 1)
        await capturer.stop()
    }

    @Test func aLongWaitIsReportedOnceEvenWhileAStartHangs() async throws {
        let root = try makeTempDirectory("first-frame-long-wait"); defer { try? FileManager.default.removeItem(at: root) }
        let hung = OneShotContinuationGate()
        defer { hung.release() }
        let factory = FakeCaptureStreamFactory([FakeCaptureStream(startGates: [hung])])
        let capturer = try capturer(root, Self.unlisted, factory, waitReportSeconds: 0.1)
        let reports = Reports(capturer)
        try await start(capturer)

        // The caller isn't held up, and asking again doesn't start a second stream.
        try await offerFilter(to: capturer)
        try await offerFilter(to: capturer)
        try await eventually("the wait was never reported") { reports.stopped == 1 }
        #expect(factory.createdStreams.count == 1)
        try await Task.sleep(for: .milliseconds(200))
        #expect(reports.stopped == 1)

        hung.release()
        try await eventually("the stream never ran") { capturer.hasStream }
        #expect(!capturer.isWaitingForFilter)
        await capturer.stop()
    }

    enum Ending: CaseIterable { case stopped, closed, stoppedBeforeAStart, stoppedDuringAStart }

    @Test(arguments: Ending.allCases)
    func aWaitThatIsOverStartsAndReportsNothing(_ ending: Ending) async throws {
        let root = try makeTempDirectory("first-frame-over"); defer { try? FileManager.default.removeItem(at: root) }
        let starting = OneShotContinuationGate()
        defer { starting.release() }
        let factory = FakeCaptureStreamFactory([FakeCaptureStream(startGates: [starting])])
        let closed = OSAllocatedUnfairLock(initialState: false)
        let capturer = try capturer(root, Self.unlisted, factory, waitReportSeconds: 0.5, closed: closed)
        let reports = Reports(capturer)
        var ended = 0
        capturer.onWaitEnded = { ended += 1 }
        try await start(capturer)

        switch ending {
        case .stopped:
            await capturer.stop()
        case .closed:
            closed.withLock { $0 = true }
        case .stoppedBeforeAStart:
            // Nothing should start here. If something does, it finishes rather than hang the test.
            starting.release()
            try? await capturer.updateContentFilter(SCContentFilter())
            await capturer.stop()
        case .stoppedDuringAStart:
            try await offerFilter(to: capturer)
            try await eventually("the start never began") { factory.createdStreams.first?.startCount.count == 1 }
            await capturer.stop()
            starting.release()
            try await eventually("the late stream was left running") { factory.createdStreams.first?.stopCount.count == 1 }
        }
        try await Task.sleep(for: .milliseconds(700))
        try await offerFilter(to: capturer)
        try await eventually("it still waits") { !capturer.isWaitingForFilter }
        try await Task.sleep(for: .milliseconds(50))
        #expect(factory.createdStreams.count == (ending == .stoppedDuringAStart ? 1 : 0))
        #expect(!capturer.hasStream)
        #expect(reports.stopped == 0)
        #expect(ended == 0)
        await capturer.stop()
    }

    @Test(arguments: [false, true])
    func theFirstFrameKeepsItsPlaceInTheFile(_ waits: Bool) async throws {
        let root = try makeTempDirectory("first-frame-place"); defer { try? FileManager.default.removeItem(at: root) }
        let factory = FakeCaptureStreamFactory()
        let capturer = try ScreenshotCapturer(
            displayID: 1, videoURL: root.appendingPathComponent("screen.mp4"),
            width: 320, height: 240, frameRate: 1, duration: 300,
            contentFilter: waits ? Self.unlisted : SCContentFilter(), verbose: false,
            streamFactory: factory.factory,
            captureStartTime: Date(timeIntervalSinceNow: -5),
            siteRuleLock: OSAllocatedUnfairLock(initialState: false),
            appendsClosedLock: OSAllocatedUnfairLock(initialState: false))
        try await capturer.start()
        if waits {
            try? await capturer.updateContentFilter(SCContentFilter())
            try await eventually("the stream never started") { capturer.hasStream }
        }
        for shade in 0..<4 {
            capturer.handleFrameFromOutput(
                generation: capturer._streamGenerationForTesting, pixelBuffer: try frame(shade), isIdle: false, epoch: 0)
            try await Task.sleep(for: .milliseconds(100))
        }
        let (url, written) = try #require(await capturer.finishWithTimeout(seconds: 10)).get()

        #expect(written == 4)
        let (first, pictures) = try await pictures(url)
        #expect(pictures == written)
        if waits { #expect(first >= 5 && first < 8) } else { #expect(first == 0) }
    }

    @Test func soundAndMicrophonesDoNotWaitForTheScreen() async throws {
        let root = try makeTempDirectory("first-frame-sound"); defer { try? FileManager.default.removeItem(at: root) }
        let factory = FakeCaptureStreamFactory()
        let audio = FakeAudioManager()
        let made = Made()
        let writer = SegmentWriter(
            outputDirectory: root, timePrefix: "120000",
            screenshotCapturerFactory: { info, url, rate, duration, filter, verbose, rule, closed in
                let capturer = try ScreenshotCapturer(
                    displayID: info.displayID, videoURL: url, width: 16, height: 16, frameRate: rate, duration: duration,
                    contentFilter: filter ?? SCContentFilter(), verbose: verbose, streamFactory: factory.factory,
                    waitReportSeconds: 0.1, siteRuleLock: rule, appendsClosedLock: closed)
                made.capturers.append(capturer)
                return capturer
            },
            audioManagerFactory: { _, _, _, _ in audio })
        let gate = SiteFrameGate()
        writer.siteFrameGate = gate
        var failures: [ScreenFailureKind] = []
        writer.onScreenFailure = { failures.append($0) }

        let started = try await writer.start(
            sources: [.screen, .microphone],
            displayInfos: [DisplayInfo(displayID: 1, width: 16, height: 16, bounds: CGRect(x: 0, y: 0, width: 16, height: 16))],
            filters: [1: Self.unlisted],
            mics: [AudioInputDevice(id: 1, name: "Test Microphone", uid: "test-mic-uid", manufacturer: nil, sampleRate: 48000, transportType: .builtin)])
        #expect(started == [.screen, .microphone])
        #expect(audio.startSystemAudioCount.count == 1)
        #expect(audio.addMicrophoneCount.count == 1)
        #expect(factory.createdStreams.isEmpty)
        try await eventually("the wait was never reported") { failures == [.stopped] }

        // The screen's own time starts with its stream.
        let log = try #require(gate.intakeLog)
        log.endDisplay("1", at: HostClock.seconds(ticks: mach_absolute_time()))
        #expect(log.screenRanges().isEmpty)
        try? await writer.updateContentFilter([1: SCContentFilter()])
        try await eventually("the stream never started") { made.capturers.first?.isWaitingForFilter == false }
        try await Task.sleep(for: .milliseconds(20))
        log.endDisplay("1", at: HostClock.seconds(ticks: mach_absolute_time()))
        #expect(log.screenRanges()["1"]?.count == 1)
        await made.capturers.first?.stop()
    }

    // MARK: - Helpers

    private struct NotListed: Error {}

    private static let refused = NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.userDeclined.rawValue)

    private static var unlisted: SCContentFilter {
        let filter = SCContentFilter()
        filter.listingFailure = NotListed() as NSError
        return filter
    }

    @MainActor
    private final class Made {
        var capturers: [ScreenshotCapturer] = []
    }

    @MainActor
    private final class Reports {
        private(set) var stopped = 0
        private(set) var failed = 0

        init(_ capturer: ScreenshotCapturer) {
            capturer.onScreenStopped = { self.stopped += 1 }
            capturer.onHealthFailure = { self.failed += 1 }
        }
    }

    @MainActor
    private final class Display: FilterableDisplay {
        nonisolated let displayID: CGDirectDisplayID = 1
        private var made: [(filter: SCContentFilter, shape: FilterShape)] = []

        func makeFilter(_ shape: FilterShape, from listing: ShareableListing) -> SCContentFilter {
            let filter = SCContentFilter()
            made.append((filter, shape))
            return filter
        }

        func shape(of filter: SCContentFilter?) -> FilterShape? {
            made.first { $0.filter === filter }?.shape
        }
    }

    /// The real manager over one display, with this Mac's apps, windows and listings made up.
    @MainActor
    private final class Rig {
        static let nothingListed: @MainActor () throws -> ShareableListing = { throw NotListed() }

        let display = Display()
        let base: [CGDirectDisplayID: SCContentFilter] = [1: SCContentFilter()]
        let listings = LockedCounter()
        var apps: [ExclusionApp] = []
        var windows: [ExclusionWindow] = []
        var listing: @MainActor () throws -> ShareableListing = Rig.nothingListed
        /// Holds the next listing.
        var listingGate: OneShotContinuationGate?
        var apply: @MainActor ([CGDirectDisplayID: SCContentFilter]) async throws -> Void = { _ in }
        private(set) var applied: [[CGDirectDisplayID: SCContentFilter]] = []
        private(set) var manager: WindowExclusionManager!

        init(patterns: [String] = []) {
            manager = WindowExclusionManager(
                excludedAppNames: ["Secret"],
                excludePrivateBrowsing: false,
                excludedTitlePatterns: patterns,
                onScreenWindowsProvider: { self.windows },
                runningAppsProvider: { self.apps },
                lookupRunningApp: { pid in self.apps.first { $0.pid == pid } },
                listContent: {
                    self.listings.increment()
                    if let gate = self.listingGate {
                        self.listingGate = nil
                        await gate.wait()
                    }
                    return try self.listing()
                },
                workspaceNotificationCenter: NotificationCenter()
            )
            manager.configure(
                onFiltersChanged: { filters in
                    self.applied.append(filters)
                    try await self.apply(filters)
                },
                allDisplays: { [self.display] },
                isRecording: { true }
            )
        }

        func openSecret(pid: pid_t) {
            apps = [ExclusionApp(pid: pid, name: "Secret", bundleIdentifier: "com.example.secret")]
            windows = [ExclusionWindow(id: CGWindowID(pid) * 10, pid: pid, ownerName: "Secret", title: "", layer: 0)]
        }

        func start() async -> [CGDirectDisplayID: SCContentFilter] {
            await manager.filtersForNewSegment(displays: [display], base: base)
        }

        func tick() async {
            await manager.streamBecameReady()
            manager.stop()
        }
    }

    private func capturer(
        _ root: URL,
        _ filter: SCContentFilter,
        _ factory: FakeCaptureStreamFactory,
        waitReportSeconds: TimeInterval = 10,
        closed: OSAllocatedUnfairLock<Bool> = OSAllocatedUnfairLock(initialState: false)
    ) throws -> ScreenshotCapturer {
        try ScreenshotCapturer(
            displayID: 1, videoURL: root.appendingPathComponent("1.mp4"),
            width: 16, height: 16, frameRate: 1, duration: nil,
            contentFilter: filter, verbose: false, streamFactory: factory.factory,
            waitReportSeconds: waitReportSeconds,
            siteRuleLock: OSAllocatedUnfairLock(initialState: false), appendsClosedLock: closed)
    }

    /// Starts it, without letting a stream that hangs hold up the test.
    private func start(_ capturer: ScreenshotCapturer) async throws {
        let done = LockedCounter()
        Task { try? await capturer.start(); done.increment() }
        try await eventually("start() was held up") { done.count == 1 }
    }

    /// Hands it a filter it can start on, as a tick does.
    private func offerFilter(to capturer: ScreenshotCapturer) async throws {
        let done = LockedCounter()
        Task { try? await capturer.updateContentFilter(SCContentFilter()); done.increment() }
        try await eventually("the caller was held up") { done.count == 1 }
    }

    private func eventually(_ what: Comment, _ condition: @MainActor () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(await condition(), what)
    }

    private func frame(_ shade: Int) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, 320, 240, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()] as CFDictionary, &made)
        let buffer = try #require(made)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        for (plane, value) in [(0, Int32(40 + shade * 50)), (1, 128)] {
            memset(CVPixelBufferGetBaseAddressOfPlane(buffer, plane), value,
                   CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * CVPixelBufferGetHeightOfPlane(buffer, plane))
        }
        return buffer
    }

    /// When the first picture shows, and how many there are from then on. A reader can also give one
    /// for the empty time before it.
    private func pictures(_ url: URL) async throws -> (first: Double, count: Int) {
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let filled = try #require(try await track.load(.segments).first { !$0.isEmpty })
        let first = filled.timeMapping.target.start.seconds
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ])
        reader.add(output)
        try #require(reader.startReading())
        var count = 0
        while let sample = output.copyNextSampleBuffer() {
            if CMSampleBufferGetImageBuffer(sample) != nil,
               CMSampleBufferGetPresentationTimeStamp(sample).seconds > first - 0.01 { count += 1 }
        }
        #expect(reader.status == .completed)
        return (first, count)
    }
}
