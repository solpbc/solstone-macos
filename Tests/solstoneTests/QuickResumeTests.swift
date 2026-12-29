// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import Testing
@testable import solstone

/// Letting go of the owner's Pause brings capture back once, unless the owner paused again or
/// something else is really still keeping it off.
@MainActor
@Suite("Quick resume", .timeLimit(.minutes(1)))
struct QuickResumeTests {
    typealias Hold = CaptureScene.Hold
    typealias Plan = CaptureScene.Plan

    @Test func aResumeBeforeThePauseHasFinishedBringsCaptureBackOnce() async throws {
        let finish = OneShotContinuationGate()
        let scene = try CaptureScene("quick-resume", plans: [0: Plan(finishGate: finish)])
        defer { finish.release(); scene.cleanUp() }
        await scene.coordinator.startRecording(reason: .user)
        try await scene.begin(.ownerPause)
        try await finishing(scene, 0)
        try await scene.end(.ownerPause)
        for _ in 0..<20 { await Task.yield() }
        finish.release()
        try await scene.untilRecording()
        #expect(scene.cast.made == 2)
        #expect(scene.delivered == [scene.segments[0].outputDirectory.lastPathComponent])
    }

    @Test func aSecondPauseOutlastsTheResumeBetweenThem() async throws {
        let finish = OneShotContinuationGate()
        let scene = try CaptureScene("quick-resume-repause", plans: [0: Plan(finishGate: finish)])
        defer { finish.release(); scene.cleanUp() }
        await scene.coordinator.startRecording(reason: .user)
        try await scene.begin(.ownerPause)
        try await finishing(scene, 0)
        try await scene.end(.ownerPause)
        scene.pauses.pause(for: .indefinite)
        for _ in 0..<20 { await Task.yield() }
        finish.release()
        try await scene.until("capture never paused") { scene.manager.state.isPaused && scene.isQuiet }
        try await scene.settle()
        #expect(scene.manager.state == .paused(reasons: [.user]))
        #expect(scene.cast.made == 1)

        scene.pauses.resume()
        try await scene.untilRecording()
        #expect(scene.cast.made == 2)
    }

    @Test func aLockThatFollowsAQuickResumeIsAllThatKeepsCaptureOff() async throws {
        let finish = OneShotContinuationGate()
        let scene = try CaptureScene("quick-resume-lock", plans: [0: Plan(finishGate: finish)])
        defer { finish.release(); scene.cleanUp() }
        await scene.coordinator.startRecording(reason: .user)
        try await scene.begin(.ownerPause)
        try await finishing(scene, 0)
        try await scene.end(.ownerPause)
        for _ in 0..<20 { await Task.yield() }
        try await scene.begin(.lock)
        finish.release()
        try await scene.untilPaused([.lock])
        try await scene.settle()
        #expect(scene.manager.state == .paused(reasons: [.lock]))
        #expect(!scene.coordinator.isUserPaused)

        try await scene.end(.lock)
        try await scene.untilRecording()
        #expect(scene.cast.made == 2)
    }

    @Test func aProtectedVideoThatFollowsAQuickResumeIsAllThatKeepsCaptureOff() async throws {
        let finish = OneShotContinuationGate()
        let scene = try CaptureScene("quick-resume-video", plans: [0: Plan(finishGate: finish)])
        defer { finish.release(); scene.cleanUp() }
        await scene.coordinator.startRecording(reason: .user)
        try await scene.begin(.ownerPause)
        try await finishing(scene, 0)
        try await scene.end(.ownerPause)
        for _ in 0..<20 { await Task.yield() }
        let video = Task { await scene.manager.enqueueTransition(.pause(reason: .protectedVideo, stopAudio: true)) }
        for _ in 0..<20 { await Task.yield() }
        finish.release()
        _ = await video.value
        try await scene.settle()
        #expect(scene.manager.state == .paused(reasons: [.protectedVideo]))

        _ = await scene.manager.enqueueTransition(.resume(reason: .protectedVideoCleared))
        #expect(scene.manager.state == .recording)
    }

    @Test func aLockThatStopsAResumeGivesWayAtUnlock() async throws {
        let start = OneShotContinuationGate()
        let scene = try CaptureScene("quick-resume-interrupted", plans: [1: Plan(startGate: start)])
        defer { start.release(); scene.cleanUp() }
        await scene.coordinator.startRecording(reason: .user)
        try await scene.begin(.ownerPause)
        try await scene.untilPaused([.user])
        try await scene.end(.ownerPause)
        try await scene.untilStarted(1)
        try await scene.begin(.lock)
        start.release()
        try await scene.untilPaused([.lock])
        try await scene.end(.lock)
        try await scene.untilRecording()
        #expect(scene.cast.made == 3)
    }

    /// The screen reads as locked before its notice comes, so the resume ends with no pause for the lock.
    @Test func aResumeStoppedBeforeTheLockNoticeComesBackAtUnlock() async throws {
        let start = OneShotContinuationGate()
        let scene = try CaptureScene("quick-resume-unnoticed", plans: [1: Plan(startGate: start)])
        defer { start.release(); scene.cleanUp() }
        await scene.coordinator.startRecording(reason: .user)
        try await scene.begin(.ownerPause)
        try await scene.untilPaused([.user])
        try await scene.end(.ownerPause)
        try await scene.untilStarted(1)
        scene.lockWithoutNotice()
        start.release()
        try await scene.until("the resume never ended") { scene.manager.state.isPaused && scene.isQuiet }
        try await scene.end(.lock)
        try await scene.untilRecording()
        #expect(scene.cast.made == 3)
    }

    /// The owner pauses just after an unlock or a wake, before the resume it brings has finished.
    @Test(arguments: ["unlock delay", "unlock", "wake", "retry"], [true, false])
    func aPauseThatCrossesAnotherResumeIsUndoneByItsOwn(crossing: String, holdReturns: Bool) async throws {
        let start = OneShotContinuationGate()
        let hold: Hold = crossing == "wake" ? .sleep : .lock
        let gated = crossing != "unlock delay"
        let scene = try CaptureScene("quick-resume-crossing", plans: gated ? [1: Plan(startGate: start)] : [:])
        var delay: OneShotContinuationGate?
        defer { start.release(); delay?.release(); scene.cleanUp() }
        await scene.coordinator.startRecording(reason: .user)
        if crossing == "retry" {
            try await scene.fail()
            scene.retry()
            try await scene.untilStarted(1)
        } else {
            try await scene.begin(hold)
            try await scene.untilPaused([hold == .lock ? .lock : .sleep])
            if crossing == "unlock delay" { delay = scene.holdUnlockResume() }
            try await scene.end(hold)
            if gated { try await scene.untilStarted(1) }
        }
        try await scene.begin(.ownerPause)
        start.release()
        try await scene.until("the owner's pause never settled") {
            scene.manager.state.pausedReasons.contains(.user) && scene.isQuiet
        }
        delay?.release()
        let before = scene.cast.made

        if holdReturns {
            try await scene.begin(hold)
            try await scene.settle()
        }
        scene.pauses.resume()
        if holdReturns {
            try await scene.settle()
            #expect(scene.manager.state == .paused(reasons: [hold == .lock ? .lock : .sleep]))
            #expect(scene.cast.made == before)
            try await scene.end(hold)
        }
        try await scene.untilRecording()
        #expect(scene.cast.made == before + 1)
    }

    @Test func aPauseAndResumeDuringAStartEndsInOneRecording() async throws {
        let start = OneShotContinuationGate()
        let scene = try CaptureScene("quick-resume-start", plans: [0: Plan(startGate: start)])
        defer { start.release(); scene.cleanUp() }
        scene.requestStart()
        try await scene.untilStarted(0)
        try await scene.begin(.ownerPause)
        try await scene.end(.ownerPause)
        for _ in 0..<20 { await Task.yield() }
        start.release()
        try await scene.untilRecording()
        try await scene.settle()
        #expect(scene.manager.state == .recording)
        #expect(scene.cast.made == 2)
        #expect(try scene.folders(".failed").count == 1)
        #expect(try scene.folders(".incomplete") == [scene.segments[1].outputDirectory.lastPathComponent])
    }

    @Test func aResumeWithNothingToResumeChangesNothingWhileRecording() async throws {
        let scene = try CaptureScene("quick-resume-recording")
        defer { scene.cleanUp() }
        await scene.coordinator.startRecording(reason: .user)
        scene.pauses.resume()
        try await scene.settle()
        #expect(scene.manager.state == .recording)
        #expect(scene.cast.made == 1)
        #expect(scene.delivered.isEmpty)
    }

    @Test func aResumeFromIdleStartsOnce() async throws {
        let scene = try CaptureScene("quick-resume-idle")
        defer { scene.cleanUp() }
        scene.pauses.pause(for: .indefinite)
        try await scene.settle()
        #expect(scene.manager.state.isIdle)
        scene.pauses.resume()
        try await scene.untilRecording()
        try await scene.settle()
        #expect(scene.cast.made == 1)
    }

    /// The pause is ending this segment, and won't be done until the test lets it.
    private func finishing(_ scene: CaptureScene, _ index: Int) async throws {
        try await scene.until("segment \(index) never began to finish") {
            scene.segments[index].finishCaptureCount.count == 1
        }
    }
}
