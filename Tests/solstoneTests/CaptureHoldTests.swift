// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AVFoundation
import CoreMedia
import Foundation
import os
@preconcurrency import ScreenCaptureKit
import Testing
@testable import solstone

/// The owner's Pause, a locked screen and sleep each keep capture off. Nothing that arrives after one
/// goes into a segment, and a segment one interrupted is never kept as a recording.
@MainActor
@Suite("Capture under a hold", .timeLimit(.minutes(1)))
struct CaptureHoldTests {
    typealias Hold = CaptureScene.Hold
    typealias Plan = CaptureScene.Plan

    enum Path: String, CaseIterable, Sendable { case start, resume, retry, rotation }

    // MARK: - Starting

    @Test(arguments: [Hold.lock, .sleep])
    func aStartDuringAHoldOpensNothing(hold: Hold) async throws {
        let scene = try CaptureScene("hold-start")
        defer { scene.cleanUp() }
        try await scene.begin(hold)

        await scene.coordinator.startRecording(reason: .user)
        await scene.polls.fireOutstandingPasses()
        #expect(scene.cast.made == 0)
        #expect(try scene.folderURLs().isEmpty)
        #expect(scene.manager.state.isIdle)
        #expect(scene.manager.lastVetoReasonForTesting == .screenLocked)
        #expect(scene.coordinator.captureError == nil)

        try await scene.end(hold)
        await scene.polls.fireOutstandingPasses()
        #expect(scene.manager.state == .recording)
        #expect(scene.cast.made == 1)
    }

    @Test(arguments: [Hold.lock, .sleep])
    func aStartDuringAHoldDoesNotListTheDisplays(hold: Hold) async throws {
        let listed = LockedCounter()
        let scene = try CaptureScene("hold-unlisted", displays: {
            listed.increment()
            throw CaptureManager.CaptureError.noDisplaysAvailable
        })
        defer { scene.cleanUp() }
        try await scene.begin(hold)
        let before = listed.count
        await scene.coordinator.startRecording(reason: .user)
        #expect(listed.count == before)
        #expect(scene.manager.state.isIdle)
        #expect(scene.manager.lastVetoReasonForTesting == .screenLocked)
    }

    @Test(arguments: Hold.allCases)
    func aHoldDuringAStartLeavesNoRecordingBehind(hold: Hold) async throws {
        let gate = OneShotContinuationGate()
        let scene = try CaptureScene("hold-mid-start", plans: [0: Plan(startGate: gate)])
        defer { gate.release(); scene.cleanUp() }
        let neighbour = try makeOldNeighbour(in: scene.root)
        scene.requestStart()
        try await scene.untilStarted(0)
        try Data("sound".utf8).write(to: scene.segments[0].outputDirectory.appendingPathComponent("audio.m4a"))

        try await scene.begin(hold)
        #expect(scene.segments[0].events.all == ["closed"])
        gate.release()
        try await scene.until("the start never ended") { scene.segments[0].finishCaptureCount.count == 1 && scene.isQuiet }

        #expect(scene.manager.state.isIdle)
        #expect(scene.manager.currentSegmentForTesting == nil)
        #expect(scene.segments[0].events.all == ["closed", "cut", "finish"])
        #expect(scene.coordinator.captureError == nil)
        #expect(scene.delivered.isEmpty)
        #expect(try scene.folders(".failed").count == 1)
        #expect(try await scene.recoveredAfterRestart() == [neighbour])
        #expect(try scene.folders(".failed").count == 1)
    }

    @Test(arguments: [Hold.lock, .sleep])
    func aStartThatAHoldInterruptedIsNotKeptEvenIfTheHoldIsOver(hold: Hold) async throws {
        let gate = OneShotContinuationGate()
        let scene = try CaptureScene("hold-over-mid-start", plans: [0: Plan(startGate: gate)])
        defer { gate.release(); scene.cleanUp() }
        scene.requestStart()
        try await scene.untilStarted(0)
        try await scene.begin(hold)
        try await scene.end(hold)
        gate.release()
        try await scene.until("the start never ended") { scene.segments[0].finishCaptureCount.count == 1 && scene.isQuiet }
        #expect(scene.manager.state.isIdle)
        #expect(try scene.folders(".failed").count == 1)

        await scene.polls.fireOutstandingPasses()
        #expect(scene.manager.state == .recording)
        #expect(scene.cast.made == 2)
        _ = await scene.manager.enqueueTransition(.stop(reason: .user))
        #expect(scene.delivered == [scene.segments[1].outputDirectory.lastPathComponent])
    }

    @Test func aLockWithNoNoticeStillRejectsTheStart() async throws {
        let gate = OneShotContinuationGate()
        let scene = try CaptureScene("hold-unnoticed", plans: [0: Plan(startGate: gate)])
        defer { gate.release(); scene.cleanUp() }
        scene.requestStart()
        try await scene.untilStarted(0)
        scene.lockWithoutNotice()
        gate.release()
        try await scene.until("the start never ended") { scene.segments[0].finishCaptureCount.count == 1 && scene.isQuiet }
        #expect(scene.segments[0].events.all == ["cut", "finish"])
        #expect(scene.manager.lastVetoReasonForTesting == .screenLocked)
        #expect(try scene.folders(".incomplete").isEmpty)
    }

    @Test func aRejectedFolderIsSetAsideBeforeTheAudioTeardown() async throws {
        let start = OneShotContinuationGate(), teardown = OneShotContinuationGate()
        let tap = FakeSystemAudioTap(stopGates: [teardown])
        let scene = try CaptureScene("hold-order", plans: [0: Plan(startGate: start, startsSystemAudio: true)],
                                     taps: { _, _ in tap })
        defer { start.release(); teardown.release(); scene.cleanUp() }
        scene.requestStart()
        try await scene.untilStarted(0)
        try await scene.begin(.lock)
        start.release()
        try await scene.until("the audio teardown never began") { tap.stopCount.count == 1 }
        #expect(try scene.folders(".failed").count == 1)
        #expect(try scene.folders(".incomplete").isEmpty)
        teardown.release()
        try await scene.settle()
    }

    /// A hold that arrives while the displays are being listed, which can fail because of it.
    @Test(arguments: Hold.allCases)
    func aHoldWhileTheDisplaysAreListedIsNotAnError(hold: Hold) async throws {
        let arrive = LockedValue<@MainActor @Sendable () async throws -> Void>()
        let scene = try CaptureScene("hold-displays", displays: {
            try await arrive.current?()
            throw CaptureManager.CaptureError.noDisplaysAvailable
        })
        defer { scene.cleanUp() }
        arrive.set { [weak scene] in try await scene?.begin(hold) }
        await scene.coordinator.startRecording(reason: .user)
        #expect(scene.cast.made == 0)
        #expect(scene.manager.state.isIdle)
        #expect(scene.coordinator.captureError == nil && scene.coordinator.ownerCaptureError == nil)
        #expect(scene.coordinator.screenFailure == nil)
        #expect(scene.manager.lastVetoReasonForTesting == (hold == .ownerPause ? .ownerPause : .screenLocked))
        #expect(try scene.folders(".incomplete").isEmpty)
    }

    // MARK: - Every way in

    /// The folder is made, but the hold comes before its segment is.
    @Test(arguments: Path.allCases, Hold.allCases)
    func aHoldBeforeTheSegmentOpensKeepsItFromOpening(path: Path, hold: Hold) async throws {
        let scene = try CaptureScene("hold-folder")
        defer { scene.cleanUp() }
        switch path {
        case .start: break
        case .resume: try await recordOnce(scene)
        case .retry:
            await scene.coordinator.startRecording(reason: .user)
            try await scene.fail()
        case .rotation: await scene.coordinator.startRecording(reason: .user)
        }
        let before = scene.cast.made
        let earlierError = scene.coordinator.captureError
        let reached = LockedCounter()
        scene.manager.afterSegmentDirectoryCreatedForTesting = { [weak scene] in
            reached.increment()
            try await scene?.begin(hold)
        }
        switch path {
        case .start: scene.requestStart()
        case .resume: scene.pauses.resume()
        case .retry: scene.retry()
        case .rotation: scene.rotate()
        }
        try await scene.until("no folder was made") { reached.count == 1 }
        try await scene.settle()

        #expect(scene.cast.made == before)
        #expect(path == .start ? scene.manager.state.isIdle : scene.manager.state.isPaused)
        // A retry still shows what it is retrying after.
        #expect(scene.coordinator.captureError == earlierError)
        #expect((earlierError != nil) == (path == .retry))
        // The one recording from before is still waiting to be delivered, and nothing else is.
        #expect(try scene.folders(".incomplete") == scene.delivered)
        #expect(scene.delivered.count == before)
    }

    @Test(arguments: [Hold.lock, .sleep])
    func aRetryDuringAHoldOpensNothingUntilTheHoldIsOver(hold: Hold) async throws {
        let scene = try CaptureScene("hold-before-retry")
        defer { scene.cleanUp() }
        await scene.coordinator.startRecording(reason: .user)
        try await scene.fail()
        try await scene.begin(hold)
        scene.retry()
        try await scene.until("the retry never ended") { scene.manager.state.isPaused && scene.isQuiet }
        #expect(scene.cast.made == 1)
        #expect(try scene.folderURLs().map(\.lastPathComponent) == scene.delivered)

        try await scene.end(hold)
        try await scene.untilRecording()
        #expect(scene.cast.made == 2)
    }

    @Test(arguments: [Hold.lock, .sleep], [true, false])
    func aRetryThatAHoldInterruptedComesBackInANewSegment(hold: Hold, overBeforeItEnds: Bool) async throws {
        let gate = OneShotContinuationGate()
        let scene = try CaptureScene("hold-retry", plans: [1: Plan(startGate: gate)])
        defer { gate.release(); scene.cleanUp() }
        await scene.coordinator.startRecording(reason: .user)
        try await scene.fail()
        scene.retry()
        try await scene.untilStarted(1)
        try await scene.begin(hold)
        #expect(scene.segments[1].isIntakeClosed)
        if overBeforeItEnds { try await scene.end(hold) }
        gate.release()
        if !overBeforeItEnds {
            try await scene.until("the retry never ended") { scene.manager.state.isPaused && scene.isQuiet }
            try await scene.settle()
            #expect(scene.cast.made == 2)
            try await scene.end(hold)
        }
        try await scene.untilRecording()
        #expect(scene.cast.made == 3)
        #expect(try scene.folders(".failed") == [failedName(scene.segments[1])])
        #expect(scene.delivered == [scene.segments[0].outputDirectory.lastPathComponent])
    }

    @Test func aPauseDuringAResumeClosesTheNewSegmentAtOnce() async throws {
        let gate = OneShotContinuationGate()
        let scene = try CaptureScene("hold-mid-resume", plans: [1: Plan(startGate: gate)])
        defer { gate.release(); scene.cleanUp() }
        try await recordOnce(scene)
        scene.pauses.resume()
        try await scene.untilStarted(1)
        try await scene.begin(.ownerPause)
        #expect(scene.segments[1].events.all == ["closed"])
        gate.release()
        try await scene.untilPaused([.user])
        #expect(scene.segments[1].events.all == ["closed", "cut", "finish"])
        #expect(try scene.folders(".failed") == [failedName(scene.segments[1])])
        #expect(scene.delivered == [scene.segments[0].outputDirectory.lastPathComponent])
    }

    // MARK: - Rotating

    @Test(arguments: [false, true])
    func aPauseDuringARotationKeepsTheOldSegmentAndRejectsTheNew(newOneFails: Bool) async throws {
        let gate = OneShotContinuationGate()
        let scene = try CaptureScene("hold-rotation", plans: [
            1: Plan(startGate: gate, startBehavior: newOneFails ? .throwPartway : .normal),
        ])
        defer { gate.release(); scene.cleanUp() }
        await scene.coordinator.startRecording(reason: .user)
        scene.rotate()
        try await scene.untilStarted(1)
        try await scene.begin(.ownerPause)
        #expect(scene.segments[1].events.all == ["closed"])
        gate.release()
        try await scene.untilPaused([.user])
        #expect(scene.coordinator.captureError == nil)
        #expect(scene.manager.lastVetoReasonForTesting == .queuedTerminalIntent)
        #expect(scene.delivered == [scene.segments[0].outputDirectory.lastPathComponent])
        #expect(try scene.folders(".failed") == [failedName(scene.segments[1])])
    }

    /// A rotation that can't make its folder ends in an error. The retry it brings then meets a hold.
    @Test(arguments: [Hold.lock, .sleep])
    func aRecordingWhoseRotationFailedIsStillKept(hold: Hold) async throws {
        let scene = try CaptureScene("hold-rotation-folder")
        defer { scene.cleanUp() }
        await scene.coordinator.startRecording(reason: .user)
        let recording = scene.segments[0].outputDirectory
        let day = recording.deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: day)
        scene.rotate()
        try await scene.until("the rotation never failed") { scene.manager.state.isError && scene.isQuiet }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: day)
        #expect(scene.delivered == [recording.lastPathComponent])

        try await scene.begin(hold)
        scene.retry()
        try await scene.until("the retry never ended") { scene.manager.state.isPaused && scene.isQuiet }
        #expect(try scene.folderURLs().map(\.lastPathComponent) == [recording.lastPathComponent])
        #expect(scene.delivered == [recording.lastPathComponent])
    }

    @Test func anUnlockEndsASleepWhoseWakeWasNotNoticed() async throws {
        let scene = try CaptureScene("hold-missed-wake")
        defer { scene.cleanUp() }
        await scene.coordinator.startRecording(reason: .user)
        try await scene.begin(.sleep)
        try await scene.begin(.lock)
        try await scene.untilPaused([.sleep, .lock])
        scene.unlock()
        try await scene.untilRecording()
        #expect(scene.cast.made == 2)
    }

    // MARK: - With the real writer

    @Test(arguments: [true, false])
    func aSegmentClosedWhileADisplayStartsTakesNothingMore(closes: Bool) async throws {
        let root = try makeTempDirectory("hold-writer")
        defer { try? FileManager.default.removeItem(at: root) }
        let gate = OneShotContinuationGate()
        let rig = WriterRig(root: root, timePrefix: "120000", streams: [FakeCaptureStream(startGates: [gate])])
        defer { gate.release() }
        let starting = Task { try await rig.writer.start(sources: .all, displayInfos: rig.displays, mics: [microphone]) }
        await rig.streams[0].startCount.waitUntilCount(1)
        if closes { rig.writer.closeIntake() }
        gate.release()
        let active = try await starting.value

        rig.audio.appendSystemAudio(try await systemSound())
        rig.showFrame(on: 0)
        #expect(active == (closes ? .screen : [.screen, .microphone]))
        #expect(rig.audio.activeMicrophoneUIDs() == (closes ? [] : [microphone.uid]))
        #expect(rig.capturers[0]._submittedVideoFrameCountForTesting == (closes ? 0 : 1))
        #expect(rig.streams[0].stopCount.count == (closes ? 1 : 0))
        if closes {
            #expect(throws: SegmentWriter.SegmentError.self) { try rig.writer.addMicrophone(microphone) }
            #expect(rig.audio.activeMicrophoneUIDs().isEmpty)
        }
        _ = await rig.writer.finishCapture()
        #expect(rig.hasSystemSound(seconds: closes ? 0 : 0.1))
    }

    /// With no display, a segment goes on with a new audio manager for the microphone alone.
    @Test(arguments: [true, false])
    func aSegmentClosedBeforeEveryDisplayFailsTurnsOnNoMicrophone(closes: Bool) async throws {
        let root = try makeTempDirectory("hold-fallback")
        defer { try? FileManager.default.removeItem(at: root) }
        let gate = OneShotContinuationGate()
        let rig = WriterRig(root: root, timePrefix: "120000",
                            streams: [FakeCaptureStream(startGates: [gate], startError: FakeCaptureError.startFailed)])
        defer { gate.release() }
        let reported = LockedCounter()
        rig.writer.onScreenFailure = { _ in reported.increment() }
        let starting = Task { try await rig.writer.start(sources: .all, displayInfos: rig.displays, mics: [microphone]) }
        await rig.streams[0].startCount.waitUntilCount(1)
        if closes { rig.writer.closeIntake() }
        gate.release()
        let active = try await starting.value
        #expect(active == (closes ? [] : .microphone))
        #expect(reported.count == (closes ? 0 : 1))
        #expect(rig.microphoneStarts.count == (closes ? 0 : 1))
        if closes {
            #expect(throws: SegmentWriter.SegmentError.self) { try rig.writer.addMicrophone(microphone) }
            #expect(rig.microphoneStarts.count == 0)
        }
        _ = await rig.writer.finishCapture()
    }

    enum Close: String, CaseIterable, Sendable { case never, beforeTheHandoff, whileTheDisplayStops }

    /// At a rotation the old segment's displays stop first, and its sound goes on until they have.
    @Test(arguments: Close.allCases)
    func soundAfterAPauseReachesNeitherSideOfARotation(close: Close) async throws {
        let root = try makeTempDirectory("hold-handoff")
        defer { try? FileManager.default.removeItem(at: root) }
        let gate = OneShotContinuationGate()
        let rig = WriterRig(root: root, timePrefix: "120000", streams: [FakeCaptureStream(stopGates: [gate])])
        defer { gate.release() }
        let system = SystemAudioCaptureManager(
            permissionProvider: .constant(cause: .authorized),
            tapFactory: { _, _ in FakeSystemAudioTap() },
            restartListenerFactory: { _ in {} }
        )
        _ = try await rig.writer.start(sources: [.screen, .systemAudio], displayInfos: rig.displays,
                                       systemAudioCaptureManager: system)
        rig.audio.appendSystemAudio(try await systemSound())
        let handoff = AudioRotationHandoff()
        if close == .beforeTheHandoff { rig.writer.closeIntake() }
        rig.writer.handOffAudio(to: handoff)
        let finishing = Task { await rig.writer.finishCapture() }
        await rig.streams[0].stopCount.waitUntilCount(1)
        if close == .whileTheDisplayStops { rig.writer.closeIntake() }
        rig.audio.appendSystemAudio(try await systemSound())
        gate.release()
        #expect(await finishing.value != nil)
        #expect(rig.hasSystemSound(seconds: close == .never ? 0.2 : 0.1))
        #expect((handoff.claim(AudioTrackType.systemSourceID) != nil) == (close == .never))
        await system.stop()
    }

    /// Every display fails after the hold closed the segment. That is the hold, not a fault.
    @Test(arguments: ["start", "resume", "rotation"])
    func everyDisplayFailingUnderAHoldIsNotAnError(path: String) async throws {
        let gate = OneShotContinuationGate()
        let stream = FakeCaptureStream(startGates: [gate], startError: FakeCaptureError.startFailed)
        let scene = try CaptureScene("hold-failing-displays")
        defer { gate.release(); scene.cleanUp() }
        let turn = path == "start" ? 0 : 1
        scene.cast.writers[turn] = { directory, timePrefix in
            WriterRig(root: directory, timePrefix: timePrefix, streams: [stream]).writer
        }
        scene.manager.displayInfosForTesting = WriterRig.displays(1)
        switch path {
        case "start":
            scene.requestStart()
        case "resume":
            try await recordOnce(scene)
            scene.pauses.resume()
        default:
            await scene.coordinator.startRecording(reason: .user)
            scene.rotate()
        }
        await stream.startCount.waitUntilCount(1)
        try await scene.begin(.lock)
        gate.release()
        try await scene.until("the \(path) never ended") {
            scene.isQuiet && scene.manager.currentSegmentForTesting == nil
        }
        #expect(path == "start" ? scene.manager.state.isIdle : scene.manager.state.isPaused)
        #expect(scene.coordinator.captureError == nil && scene.coordinator.ownerCaptureError == nil)
        #expect(scene.coordinator.screenFailure == nil)
        #expect(try scene.folders(".failed").count == 1)
        #expect(scene.delivered.count == turn)
    }

    @Test func realSoundAndScreenFromARejectedStartAreNeverRecovered() async throws {
        let gate = OneShotContinuationGate()
        let scene = try CaptureScene("hold-real-media", sources: [.screen, .systemAudio])
        defer { gate.release(); scene.cleanUp() }
        let made = LockedValue<WriterRig>()
        scene.cast.writers[0] = { directory, timePrefix in
            let rig = WriterRig(root: directory, timePrefix: timePrefix,
                                streams: [FakeCaptureStream(), FakeCaptureStream(startGates: [gate])])
            made.set(rig)
            return rig.writer
        }
        scene.manager.displayInfosForTesting = WriterRig.displays(2)
        scene.requestStart()
        try await scene.until("the second display never began to start") {
            made.current?.streams[1].startCount.count == 1
        }
        let rig = try #require(made.current)
        for _ in 0..<3 { rig.showFrame(on: 0) }
        rig.audio.appendSystemAudio(try await systemSound())
        try await scene.begin(.ownerPause)
        gate.release()
        try await scene.until("the start never ended") { scene.isQuiet && scene.manager.currentSegmentForTesting == nil }

        let folder = try #require(try scene.folderURLs().first)
        #expect(folder.pathExtension == "failed")
        #expect(!setAsideFolderHoldsNoRecording(folder))
        #expect(rig.hasSystemSound(seconds: 0.1))
        #expect(try await scene.recoveredAfterRestart().isEmpty)
        #expect(try scene.folders(".failed").count == 1)
    }

    // MARK: - Helpers

    /// One accepted recording, ended by the owner's Pause.
    private func recordOnce(_ scene: CaptureScene) async throws {
        await scene.coordinator.startRecording(reason: .user)
        try #require(scene.manager.state == .recording)
        scene.pauses.pause(for: .indefinite)
        try await scene.untilPaused([.user])
    }

    private func failedName(_ segment: FakeCaptureSegment) -> String {
        segment.outputDirectory.lastPathComponent.replacingOccurrences(of: ".incomplete", with: ".failed")
    }

    /// An ordinary segment that a crash left behind on an earlier day.
    private func makeOldNeighbour(in root: URL) throws -> String {
        let folder = root.appendingPathComponent("2026-01-01/090000.incomplete", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("sound".utf8).write(to: folder.appendingPathComponent("090000_audio_system.m4a"))
        return folder.lastPathComponent
    }

    private var microphone: AudioInputDevice {
        AudioInputDevice(id: AudioDeviceID(42), name: "Fixture Mic", uid: "fixture-mic", manufacturer: nil,
                         sampleRate: 48_000, transportType: .usb)
    }

    /// System audio of the last tenth of a second, which is later than anything before the call.
    private func systemSound() async throws -> CMSampleBuffer {
        try await Task.sleep(for: .milliseconds(120))
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 48_000),
            presentationTimeStamp: CMTimeSubtract(CMClockGetTime(CMClockGetHostTimeClock()), CMTime(value: 1, timescale: 10)),
            decodeTimeStamp: .invalid
        )
        var copy: CMSampleBuffer?
        let status = CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault, sampleBuffer: try makeNonSilentAudioSampleBuffer(seconds: 0.1),
            sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &copy
        )
        try #require(status == noErr)
        return try #require(copy)
    }

    /// The real segment writer, audio manager and screen capturers over fake screen streams.
    @MainActor
    private final class WriterRig {
        let writer: SegmentWriter
        /// The first audio manager. A segment that loses every display makes another.
        let audio: PerSourceAudioManager
        let microphoneStarts: LockedCounter
        let streams: [FakeCaptureStream]
        let displays: [DisplayInfo]
        private let made: Made
        var capturers: [ScreenshotCapturer] { made.capturers }

        @MainActor private final class Made { var capturers: [ScreenshotCapturer] = [] }

        static func displays(_ count: Int) -> [DisplayInfo] {
            (0..<count).map {
                DisplayInfo(displayID: CGDirectDisplayID(42 + $0), width: 16, height: 16,
                            bounds: CGRect(x: 16 * $0, y: 0, width: 16, height: 16))
            }
        }

        init(root: URL, timePrefix: String, streams: [FakeCaptureStream]) {
            let made = Made()
            let starts = LockedCounter()
            microphoneStarts = starts
            let audioManagers = LockedCounter()
            let makeAudio: @Sendable () -> PerSourceAudioManager = {
                PerSourceAudioManager(outputDirectory: root, timePrefix: timePrefix, captureManager: MicrophoneCaptureManager(),
                                      startMicrophoneCapture: { _ in starts.increment() })
            }
            let audio = makeAudio()
            self.made = made
            self.audio = audio
            self.streams = streams
            displays = Self.displays(streams.count)
            writer = SegmentWriter(
                outputDirectory: root,
                timePrefix: timePrefix,
                screenshotCapturerFactory: { info, url, frameRate, duration, _, verbose, siteRuleLock, appendsClosedLock in
                    let stream = streams[made.capturers.count]
                    let capturer = try ScreenshotCapturer(
                        displayID: info.displayID, videoURL: url, width: info.width, height: info.height,
                        frameRate: frameRate, duration: duration, contentFilter: SCContentFilter(), verbose: verbose,
                        streamFactory: { _, _, _ in stream }, siteRuleLock: siteRuleLock, appendsClosedLock: appendsClosedLock
                    )
                    made.capturers.append(capturer)
                    return capturer
                },
                audioManagerFactory: { _, _, _, _ in
                    audioManagers.increment()
                    return audioManagers.count == 1 ? audio : makeAudio()
                }
            )
        }

        /// How much system audio the segment took, also after it finished.
        func hasSystemSound(seconds: Double) -> Bool {
            let spans = audio.acceptedAudioSpans()[AudioTrackType.systemSourceID] ?? []
            return abs(spans.reduce(0) { $0 + $1.1 - $1.0 } - seconds) < 0.01
        }

        func showFrame(on display: Int) {
            let capturer = capturers[display]
            capturer.handleFrameFromOutput(generation: capturer._streamGenerationForTesting,
                                           pixelBuffer: makeTestPixelBuffer(width: 16, height: 16), isIdle: false, epoch: 0)
        }
    }
}
