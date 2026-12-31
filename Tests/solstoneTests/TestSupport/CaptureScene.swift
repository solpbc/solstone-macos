// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CoreMedia
import Foundation
@preconcurrency import ScreenCaptureKit
import Testing
@testable import solstone

/// A real pause manager, coordinator and capture manager over fake segments, with every wait
/// (a segment's start and finish, the unlock delay, the poll, the retry) in the test's hands.
@MainActor
final class CaptureScene {
    /// The things that keep capture off while they last.
    enum Hold: String, CaseIterable, Sendable { case ownerPause, lock, sleep }

    struct Plan {
        var startGate: OneShotContinuationGate?
        var finishGate: OneShotContinuationGate?
        var startBehavior: FakeSegmentStartBehavior = .normal
        var startsSystemAudio = false
    }

    @MainActor
    final class Cast {
        var plans: [Int: Plan] = [:]
        private(set) var segments: [FakeCaptureSegment] = []
        /// Stands in for the fake at a given turn, for a test that needs the real writer.
        var writers: [Int: @MainActor (URL, String) -> any CaptureSegmentWriting] = [:]
        private(set) var made = 0

        func makeSegment(in directory: URL, timePrefix: String) -> any CaptureSegmentWriting {
            defer { made += 1 }
            if let writer = writers[made] { return writer(directory, timePrefix) }
            let plan = plans[made] ?? Plan()
            let segment = FakeCaptureSegment(
                outputDirectory: directory,
                finishBehaviors: [.normal(directory)],
                startBehavior: plan.startBehavior,
                startsPersistentSystemAudio: plan.startsSystemAudio ? .beforeGate : .no,
                startGate: plan.startGate,
                finishGate: plan.finishGate
            )
            segments.append(segment)
            return segment
        }
    }

    let root: URL
    let cast = Cast()
    let pauses = PauseManager()
    let finalizer = FakeFinalizer()
    let polls = PermissionPollTestScheduler()
    let retries = FakeRecoveryScheduler()
    let manager: CaptureManager
    let coordinator: CaptureCoordinator
    private let screenLocked = LockedValue<Bool>()
    private let unlockGate = LockedValue<OneShotContinuationGate>()

    var segments: [FakeCaptureSegment] { cast.segments }
    var lifecycle: CaptureLifecycleManager { manager.lifecycleManager }

    /// With `displays`, the displays are listed through it, instead of standing in for one.
    init(
        _ name: String,
        plans: [Int: Plan] = [:],
        sources: CaptureSources? = nil,
        taps: SystemAudioCaptureManager.TapFactory? = nil,
        displays: (@MainActor () async throws -> SCShareableContent)? = nil
    ) throws {
        let root = try makeTempDirectory(name)
        self.root = root
        cast.plans = plans
        screenLocked.set(false)
        manager = CaptureManager(
            storageManager: StorageManager(baseDirectory: root),
            segmentFactory: { [cast] directory, timePrefix, _, _ in
                cast.makeSegment(in: directory, timePrefix: timePrefix)
            },
            recoveryCoordinator: IncompleteSegmentRecoveryCoordinator(recoveryFactory: { CountingRecovery() }),
            finalizer: finalizer,
            allowsEmptyDisplayConfigurationForTesting: displays == nil,
            microphoneDevices: { [] },
            shareableContentProvider: displays ?? { throw CaptureManager.CaptureError.noDisplaysAvailable },
            windowList: { [] },
            systemAudioPermissionProvider: .constant(cause: .authorized),
            systemAudioTapFactory: taps ?? { _, _ in FakeSystemAudioTap() },
            recoveryScheduler: { [retries] delay, fire in retries.schedule(delay: delay, fire: fire) },
            isScreenLocked: { [screenLocked] in screenLocked.current ?? false },
            unlockResumeDelay: { [unlockGate] in await unlockGate.current?.wait() }
        )
        let usesSystemAudio = plans.values.contains { $0.startsSystemAudio }
        let sceneSources: CaptureSources = sources ?? (usesSystemAudio ? [.screen, .systemAudio] : [.screen])
        coordinator = CaptureCoordinator(
            captureManager: manager,
            pauseManager: pauses,
            audioDeviceMonitor: AudioDeviceMonitor(startListening: false),
            isTerminating: { false },
            configProvider: { (sources: sceneSources, disabled: [], enabled: []) },
            bannerSink: { _ in },
            screenPermissionProvider: ScreenRecordingPermissionProvider(
                hasPrompted: { true },
                preflight: { true },
                checkScreenRecording: { true },
                resetPromptedFlag: {}
            ),
            systemAudioPermissionProvider: .constant(cause: .authorized),
            permissionPollScheduler: polls.scheduler
        )
        coordinator.publishScreenRecordingPermission(.granted)
        _ = coordinator.refreshSystemAudioAuthorization(notifyChange: false)
        coordinator.activate()
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - What happens to this Mac

    // Each arrives as its own event, as the notices do: the handler waits for the work it queues.

    func lock() {
        screenLocked.set(true)
        Task { await lifecycle.handleScreenLocked() }
    }

    /// The screen reads as locked before, or without, the notice.
    func lockWithoutNotice() { screenLocked.set(true) }

    func unlock() {
        screenLocked.set(false)
        Task { await lifecycle.handleScreenUnlocked() }
    }

    /// Returns once the hold is on and its notice has reached the capture code.
    func begin(_ hold: Hold) async throws {
        switch hold {
        case .ownerPause: pauses.pause(for: .indefinite)
        case .lock: lock()
        case .sleep: Task { await lifecycle.handleWillSleep() }
        }
        try await until("\(hold) never began") { self.manager.lifecycleHoldIsOn }
        // Its handler is queued already, and does what can't wait before it first waits itself.
        for _ in 0..<20 { await Task.yield() }
    }

    func end(_ hold: Hold) async throws {
        switch hold {
        case .ownerPause: pauses.resume()
        case .lock: unlock()
        case .sleep: Task { await lifecycle.handleDidWake() }
        }
        try await until("\(hold) never ended") { !self.manager.lifecycleHoldIsOn }
    }

    /// Capture fails, with a retry waiting for `retry()`.
    func fail() async throws {
        await manager.enterNoDisplayRecovery()
        try #require(manager.state.isError && retries.hasActiveToken)
    }

    func retry() {
        Task { await retries.fireNext() }
    }

    func rotate() {
        Task { await manager.enqueueTransition(.rotate(reason: .boundary)) }
    }

    /// Asks for capture as the owner does, without waiting for it.
    func requestStart() {
        Task { await coordinator.startRecording(reason: .user) }
    }

    /// Holds the wait between an unlock and the resume it brings.
    func holdUnlockResume() -> OneShotContinuationGate {
        let gate = OneShotContinuationGate()
        unlockGate.set(gate)
        return gate
    }

    // MARK: - Waiting

    func until(_ what: Comment, _ condition: @escaping @MainActor () -> Bool) async throws {
        try await waitUntil(timeout: .seconds(5), poll: .milliseconds(5)) { await MainActor.run { condition() } }
        try #require(condition(), what)
    }

    func untilStarted(_ index: Int) async throws {
        try await until("segment \(index) never began to start") {
            self.segments.count > index && self.segments[index].startCount.count == 1
        }
    }

    func untilRecording() async throws {
        try await until("capture never came back") { self.manager.state == .recording && self.isQuiet }
    }

    func untilPaused(_ reasons: Set<PauseReason>) async throws {
        try await until("capture never settled into \(reasons)") {
            self.manager.state == .paused(reasons: reasons) && self.isQuiet
        }
    }

    /// Nothing is queued or running.
    var isQuiet: Bool {
        manager.inFlightIntentForTesting == nil && manager.queuedIntentSnapshotForTesting.isEmpty
    }

    /// Lets tasks that are already due run, for a test that expects nothing to happen.
    func settle() async throws {
        for _ in 0..<20 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(50))
        try await until("work was still queued") { self.isQuiet }
    }

    // MARK: - What is on disk

    /// The folders handed on to be delivered, by name.
    var delivered: [String] { finalizer.enqueuedDirectories.all.map(\.lastPathComponent) }

    func folders(_ suffix: String) throws -> [String] {
        try folderURLs().map(\.lastPathComponent).filter { $0.hasSuffix(suffix) }
    }

    func folderURLs() throws -> [URL] {
        let files = FileManager.default
        return try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter(\.hasDirectoryPath)
            .flatMap { try files.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) }
            .sorted { $0.path < $1.path }
    }

    /// What a new recovery pass would deliver once everything here is old, as after a restart.
    func recoveredAfterRestart() async throws -> [String] {
        for folder in try folderURLs() {
            try FileManager.default.setAttributes(
                [.creationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: folder.path)
        }
        let finalizer = FakeFinalizer()
        _ = await IncompleteSegmentRecovery(capturesDirectory: root, finalizer: finalizer).recoverAll()
        return finalizer.enqueuedDirectories.all.map(\.lastPathComponent)
    }
}
