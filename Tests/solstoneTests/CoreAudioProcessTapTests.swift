// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AVFAudio
import CoreAudio
import CoreMedia
import Foundation
import os
@preconcurrency import ScreenCaptureKit
import SolstoneCore
import Testing
@testable import solstone

@Suite("Core Audio Process Tap & Audio Tile Decoupling", .serialized)
@MainActor
struct CoreAudioProcessTapTests {
    // MARK: - AC1: 3-bit CaptureSources, AppConfig, SegmentWriter, and DeckTile decoupling

    @Test func captureSourcesThreeBitAlgebraAndLabels() {
        #expect(CaptureSources.audio == [.microphone, .systemAudio])
        #expect(CaptureSources.all == [.screen, .microphone, .systemAudio])
        #expect(CaptureSources.screen.rawValue == 1 << 0)
        #expect(CaptureSources.microphone.rawValue == 1 << 1)
        #expect(CaptureSources.systemAudio.rawValue == 1 << 2)

        #expect(CaptureSources.audio.intersects(.microphone))
        #expect(CaptureSources.audio.intersects(.systemAudio))
        #expect(!CaptureSources.audio.intersects(.screen))

        #expect(CaptureSources([]).logDescription == "none")
        #expect(CaptureSources.screen.logDescription == "screen")
        #expect(CaptureSources.microphone.logDescription == "mic")
        #expect(CaptureSources.systemAudio.logDescription == "sysaudio")
        #expect(CaptureSources.audio.logDescription == "mic+sysaudio")
        #expect(CaptureSources([.screen, .systemAudio]).logDescription == "screen+sysaudio")
        #expect(CaptureSources.all.logDescription == "screen+mic+sysaudio")

        // Every 3-bit combination produces distinct, non-empty owner-facing names.
        #expect(UICopy.sourceNames(.screen) == MacStrings.macos_setupscreenframe_screen())
        #expect(UICopy.sourceNames(.microphone) == UICopy.SOURCES_MICROPHONE)
        #expect(UICopy.sourceNames(.systemAudio) == UICopy.SOURCES_SYSTEM_AUDIO)
        #expect(UICopy.sourceNames(.audio) == MacStrings.macos_uicopy_microphoneandcomputersound())
        #expect(UICopy.sourceNames([.screen, .systemAudio]) == MacStrings.macos_uicopy_screenandcomputersound())
        #expect(UICopy.sourceNames(.all) == MacStrings.macos_uicopy_microphonescreenandcomputersound())
        #expect(UICopy.sourceNames([.screen, .microphone]).contains(UICopy.SOURCES_MICROPHONE))
        #expect(UICopy.sourceNames([.screen, .microphone]).contains(UICopy.SOURCES_SCREEN))
    }

    @Test func appConfigSystemAudioDefaultsTrueWithoutMaterializingAndTracksAudioTile() throws {
        let isolated = IsolatedUserDefaults()
        let config = AppConfig(isScreenCaptureEnabled: true, isMicrophoneCaptureEnabled: true)
        #expect(config.isSystemAudioCaptureEnabled)
        #expect(config.selectedSources == [.screen, .microphone, .systemAudio])

        try config.save(to: isolated.defaults)
        // Default nil choice must NOT be written into defaults until the owner toggles it.
        #expect(isolated.defaults.object(forKey: "isSystemAudioCaptureEnabled") == nil)

        // Screen ON + Audio OFF must NOT select .systemAudio.
        let screenOnly = AppConfig(isScreenCaptureEnabled: true, isMicrophoneCaptureEnabled: false)
        #expect(screenOnly.selectedSources == [.screen])

        // Audio ON + Screen OFF selects [.microphone, .systemAudio].
        let audioOnly = AppConfig(isScreenCaptureEnabled: false, isMicrophoneCaptureEnabled: true)
        #expect(audioOnly.selectedSources == [.microphone, .systemAudio])

        // Explicit computer sound OFF persists and leaves only .microphone.
        var micOnly = AppConfig(isScreenCaptureEnabled: false, isMicrophoneCaptureEnabled: true)
        micOnly.isSystemAudioCaptureEnabled = false
        #expect(micOnly.selectedSources == [.microphone])
        try micOnly.save(to: isolated.defaults)
        #expect(isolated.defaults.object(forKey: "isSystemAudioCaptureEnabled") as? Bool == false)

        let reloaded = AppConfig.load(from: isolated.defaults)
        #expect(!reloaded.isSystemAudioCaptureEnabled)
        #expect(reloaded.selectedSources == [.microphone])
    }

    @Test func segmentWriterStartsSystemAudioWithoutScreenAndNeverStartsSystemAudioForScreenOnly() async throws {
        let root = try makeTempDirectory("seg-sysaudio-decoupled")
        defer { try? FileManager.default.removeItem(at: root) }

        // 1. System audio alone starts with ZERO displays and ZERO SCContentFilter.
        let tapFactory = FakeSystemAudioTapFactory()
        let sysAudio = SystemAudioCaptureManager(
            permissionProvider: .constant(cause: .authorized),
            tapFactory: tapFactory.factory,
            restartListenerFactory: { _ in {} }
        )
        let dir1 = root.appendingPathComponent("120000.incomplete")
        try FileManager.default.createDirectory(at: dir1, withIntermediateDirectories: true)
        let audioOnlyWriter = SegmentWriter(outputDirectory: dir1, timePrefix: "120000")
        let started1 = try await audioOnlyWriter.start(
            sources: [.systemAudio],
            displayInfos: [],
            filters: [:],
            mics: [],
            micCaptureManager: nil,
            systemAudioCaptureManager: sysAudio
        )
        #expect(started1 == [.systemAudio])
        #expect(tapFactory.createdTaps.count == 1)
        #expect(sysAudio.isRunning)
        _ = await audioOnlyWriter.finishCapture()
        await sysAudio.stop()

        // 2. Screen alone NEVER starts SystemAudioCaptureManager.
        let screenOnlyTapFactory = FakeSystemAudioTapFactory()
        let unusedSysAudio = SystemAudioCaptureManager(
            permissionProvider: .constant(cause: .authorized),
            tapFactory: screenOnlyTapFactory.factory,
            restartListenerFactory: { _ in {} }
        )
        let dir2 = root.appendingPathComponent("120100.incomplete")
        try FileManager.default.createDirectory(at: dir2, withIntermediateDirectories: true)
        let screenOnlyWriter = SegmentWriter(
            outputDirectory: dir2,
            timePrefix: "120100",
            screenshotCapturerFactory: { _, _, _, _, _, _, _, _ in FakeScreenshotCapturer() }
        )
        let display = DisplayInfo(displayID: 1, width: 64, height: 64, bounds: CGRect(x: 0, y: 0, width: 64, height: 64))
        let started2 = try await screenOnlyWriter.start(
            sources: [.screen],
            displayInfos: [display],
            filters: [:],
            mics: [],
            micCaptureManager: nil,
            systemAudioCaptureManager: unusedSysAudio
        )
        #expect(started2 == [.screen])
        #expect(screenOnlyTapFactory.createdTaps.isEmpty)
        #expect(!unusedSysAudio.isRunning)
        _ = await screenOnlyWriter.finishCapture()

        // 3. Screen + SystemAudio: if screen fails to start, system audio stays alive and screen failure reports.
        let fallbackTapFactory = FakeSystemAudioTapFactory()
        let fallbackSysAudio = SystemAudioCaptureManager(
            permissionProvider: .constant(cause: .authorized),
            tapFactory: fallbackTapFactory.factory,
            restartListenerFactory: { _ in {} }
        )
        let dir3 = root.appendingPathComponent("120200.incomplete")
        try FileManager.default.createDirectory(at: dir3, withIntermediateDirectories: true)
        var screenFailures: [ScreenFailureKind] = []
        let fallbackWriter = SegmentWriter(outputDirectory: dir3, timePrefix: "120200")
        fallbackWriter.onScreenFailure = { screenFailures.append($0) }
        let started3 = try await fallbackWriter.start(
            sources: [.screen, .systemAudio],
            displayInfos: [], // forces noDisplaysAvailable on screen
            filters: [:],
            mics: [],
            micCaptureManager: nil,
            systemAudioCaptureManager: fallbackSysAudio
        )
        #expect(started3 == [.systemAudio])
        #expect(screenFailures == [.couldNotStart])
        #expect(fallbackSysAudio.isRunning)
        _ = await fallbackWriter.finishCapture()
        await fallbackSysAudio.stop()

        // 4. Negative twin: failed [.systemAudio]-only start MUST throw (never succeed with empty startedSources).
        let deniedTap = FakeSystemAudioTap(startError: CoreAudioTapError.permissionDenied)
        let deniedSysAudio = SystemAudioCaptureManager(
            permissionProvider: .constant(cause: .denied),
            tapFactory: FakeSystemAudioTapFactory([deniedTap]).factory,
            restartListenerFactory: { _ in {} }
        )
        let dir4 = root.appendingPathComponent("120300.incomplete")
        try FileManager.default.createDirectory(at: dir4, withIntermediateDirectories: true)
        let failingWriter = SegmentWriter(outputDirectory: dir4, timePrefix: "120300")
        do {
            _ = try await failingWriter.start(
                sources: [.systemAudio],
                displayInfos: [],
                filters: [:],
                mics: [],
                micCaptureManager: nil,
                systemAudioCaptureManager: deniedSysAudio
            )
            Issue.record("Expected failed system-audio-only start to throw permissionDenied")
        } catch let error as CoreAudioTapError {
            #expect(error == .permissionDenied)
            #expect(isPermissionError(error))
        }
    }

    @Test func deckTilesMoveComputerSoundToAudioAndFailClosedOnUnknownSystemAudio() {
        var base = DeckInputs()
        base.microphoneOn = true
        base.microphoneAccess = .granted
        base.microphoneLive = .on
        base.systemAudioOn = true
        base.systemAudioAccess = .granted
        base.systemAudioLive = .on
        base.screenOn = true
        base.screenAccess = .granted
        base.screenLive = .on
        base.activityEnabled = true

        // Audio shows "with computer sound"; Screen shows "with activity" (no computer sound).
        let audioOn = deriveDeckTile(.audio, base)
        #expect(audioOn.state == .on)
        #expect(audioOn.subline == DeckCopy.audioWithComputerSound)

        let screenWithActivity = deriveDeckTile(.screen, base)
        #expect(screenWithActivity.state == .on)
        #expect(screenWithActivity.subline == DeckCopy.screenWithActivity)

        var screenNoActivity = base
        screenNoActivity.activityEnabled = false
        #expect(deriveDeckTile(.screen, screenNoActivity).subline == nil)

        // Computer sound off clears audio subline.
        var micOnly = base
        micOnly.systemAudioOn = false
        let micOnlyTile = deriveDeckTile(.audio, micOnly)
        #expect(micOnlyTile.state == .on)
        #expect(micOnlyTile.subline == nil)

        // Computer sound not asked -> readyToSetUp + askSystemAudio.
        var notAsked = base
        notAsked.systemAudioAccess = .notAsked
        notAsked.systemAudioEverGranted = false
        let notAskedTile = deriveDeckTile(.audio, notAsked)
        #expect(notAskedTile.state == .readyToSetUp)
        #expect(notAskedTile.action == .askSystemAudio)

        // Computer sound denied (never granted) -> readyToSetUp + openSystemAudioSettings.
        var deniedFirst = base
        deniedFirst.systemAudioAccess = .denied
        deniedFirst.systemAudioEverGranted = false
        let deniedFirstTile = deriveDeckTile(.audio, deniedFirst)
        #expect(deniedFirstTile.state == .readyToSetUp)
        #expect(deniedFirstTile.action == .openSystemAudioSettings)

        // Computer sound revoked (ever granted) -> needsAttention + openSystemAudioSettings.
        var revoked = base
        revoked.systemAudioAccess = .denied
        revoked.systemAudioEverGranted = true
        let revokedTile = deriveDeckTile(.audio, revoked)
        #expect(revokedTile.state == .needsAttention)
        #expect(revokedTile.action == .openSystemAudioSettings)

        // Negative twin: .unknown TCC preflight after mic is granted MUST fail closed (never .checking).
        var unknown = base
        unknown.systemAudioAccess = .unknown
        unknown.systemAudioEverGranted = false
        let unknownTile = deriveDeckTile(.audio, unknown)
        #expect(unknownTile.state == .readyToSetUp)
        #expect(unknownTile.action == .openSystemAudioSettings)
        #expect(unknownTile.state != .checking)
    }

    @Test func userStoppedStripsOnlyScreenAndContinuesAudioAndSystemAudio() async throws {
        let root = try makeTempDirectory("user-stopped-sysaudio")
        defer { try? FileManager.default.removeItem(at: root) }

        let starts = LockedArray<CaptureSources>([])
        let manager = CaptureManager(
            storageManager: StorageManager(baseDirectory: root),
            segmentFactory: { dir, _, _, _ in FakeCaptureSegment(outputDirectory: dir) },
            allowsEmptyDisplayConfigurationForTesting: true,
            systemAudioPermissionProvider: .constant(cause: .authorized),
            systemAudioTapFactory: FakeSystemAudioTapFactory().factory
        )
        let coordinator = CaptureCoordinator(
            captureManager: manager,
            pauseManager: PauseManager(),
            audioDeviceMonitor: AudioDeviceMonitor(startListening: false),
            isTerminating: { false },
            configProvider: { (sources: .all, disabled: [], enabled: []) },
            bannerSink: { _ in },
            startOperation: { _, sources, _ in
                starts.append(sources)
                return .committed
            },
            screenPermissionProvider: ScreenRecordingPermissionProvider(
                hasPrompted: { true },
                preflight: { true },
                checkScreenRecording: { true },
                resetPromptedFlag: {}
            ),
            systemAudioPermissionProvider: .constant(cause: .authorized),
            permissionPollScheduler: PermissionPollTestScheduler().scheduler,
            permissionDefaults: IsolatedUserDefaults().defaults
        )
        coordinator.microphoneAuthorizationCause = .authorized
        coordinator.publishScreenRecordingPermission(.granted)
        _ = coordinator.refreshSystemAudioAuthorization(notifyChange: false)
        manager.seedRecordingForTesting(
            currentSegment: FakeCaptureSegment(outputDirectory: root),
            sources: .all
        )

        _ = await coordinator.stopRecording(reason: .userStopped)
        #expect(coordinator.isUserStopped)
        #expect(coordinator.admittedPermittedSources == [.microphone, .systemAudio])
        #expect(starts.all == [[.microphone, .systemAudio]])
    }

    // MARK: - AC2: One-time upgrade prompt + negative twins + mid-session revocation

    @Test func upgradePromptFiresOnceForEligibleUpgradingOwnerAndSkipsIneligibleStates() async {
        // 1. Eligible upgrading owner: Setup done (phase == nil), audio ON, computer sound ON,
        //    prior media grant exists, TCC is .notDetermined, not prompted yet.
        let requestCalls = LockedCounter()
        let promptMarks = LockedCounter()
        let currentCause = OSAllocatedUnfairLock(initialState: SystemAudioAuthorizationCause.notDetermined)
        let prompted = OSAllocatedUnfairLock(initialState: false)
        let provider = SystemAudioPermissionProvider(
            readAuthorization: { currentCause.withLock { $0 } },
            requestAuthorization: {
                requestCalls.increment()
                currentCause.withLock { $0 = .authorized }
                return true
            },
            hasPrompted: { prompted.withLock { $0 } },
            markPrompted: {
                promptMarks.increment()
                prompted.withLock { $0 = true }
            }
        )

        let appliedStarts = LockedArray<CaptureSources>([])
        let liveUpgraded = AppState.forLoginItemTest(
            config: AppConfig(isScreenCaptureEnabled: true, isMicrophoneCaptureEnabled: true),
            loginService: FakeLoginItemService(watchdogStatus: .notRegistered, mainAppStatus: .notRegistered),
            screenPermissionProvider: ScreenRecordingPermissionProvider(
                hasPrompted: { true },
                preflight: { true },
                checkScreenRecording: { true },
                resetPromptedFlag: {}
            ),
            systemAudioPermissionProvider: provider,
            captureStartOperation: { _, sources, _ in
                appliedStarts.append(sources)
                return .committed
            }
        )
        liveUpgraded.capture.publishScreenRecordingPermission(.granted)
        #expect(liveUpgraded.setupModel.phase == nil)

        await liveUpgraded.promptSystemAudioOnUpgradeIfNeeded()
        #expect(requestCalls.count == 1)
        #expect(promptMarks.count >= 1)
        #expect(liveUpgraded.systemAudioGranted)
        #expect(appliedStarts.all.last?.contains(.systemAudio) == true)

        // Second call is strictly a no-op (never re-prompts).
        await liveUpgraded.promptSystemAudioOnUpgradeIfNeeded()
        #expect(requestCalls.count == 1)

        // 2. Negative twin: upgrading owner with screen=ON, audio=OFF must NOT be prompted and audio stays OFF.
        let audioOffCalls = LockedCounter()
        let audioOffProvider = SystemAudioPermissionProvider(
            readAuthorization: { .notDetermined },
            requestAuthorization: { audioOffCalls.increment(); return true },
            hasPrompted: { false },
            markPrompted: {}
        )
        let audioOffState = AppState.forLoginItemTest(
            config: AppConfig(isScreenCaptureEnabled: true, isMicrophoneCaptureEnabled: false),
            loginService: FakeLoginItemService(watchdogStatus: .notRegistered, mainAppStatus: .notRegistered),
            systemAudioPermissionProvider: audioOffProvider,
            captureStartOperation: { _, _, _ in .committed }
        )
        audioOffState.capture.publishScreenRecordingPermission(.granted)
        await audioOffState.promptSystemAudioOnUpgradeIfNeeded()
        #expect(audioOffCalls.count == 0)
        #expect(!audioOffState.config.isMicrophoneCaptureEnabled)

        // 3. Negative twin: upgrading owner who explicitly turned computer sound OFF must NOT be prompted.
        let sysOffCalls = LockedCounter()
        let sysOffProvider = SystemAudioPermissionProvider(
            readAuthorization: { .notDetermined },
            requestAuthorization: { sysOffCalls.increment(); return true },
            hasPrompted: { false },
            markPrompted: {}
        )
        let sysOffState = AppState.forLoginItemTest(
            config: AppConfig(isScreenCaptureEnabled: true, isMicrophoneCaptureEnabled: true, isSystemAudioCaptureEnabled: false),
            loginService: FakeLoginItemService(watchdogStatus: .notRegistered, mainAppStatus: .notRegistered),
            systemAudioPermissionProvider: sysOffProvider,
            captureStartOperation: { _, _, _ in .committed }
        )
        sysOffState.capture.publishScreenRecordingPermission(.granted)
        await sysOffState.promptSystemAudioOnUpgradeIfNeeded()
        #expect(sysOffCalls.count == 0)

        // 4. Negative twin: fresh install mid-Setup (setupModel.phase != nil) must NOT trigger upgrade prompt.
        let setupDir = try! makeTempDirectory("upgrade-prompt-setup")
        defer { try? FileManager.default.removeItem(at: setupDir) }
        let midSetupStore = SetupContinuationStore(directory: setupDir)
        try? midSetupStore.save(SetupContinuation(phase: .microphone, completed: false))
        let midSetupModel = SetupModel(
            enabled: true,
            continuationStore: midSetupStore,
            mailboxStore: SetupMailboxStore(directory: setupDir),
            freshFlow: FreshJournalFlow(dependencies: .inert())
        )
        #expect(midSetupModel.phase == .microphone)
        let setupCalls = LockedCounter()
        let midSetupState = AppState.forLoginItemTest(
            config: AppConfig(isScreenCaptureEnabled: true, isMicrophoneCaptureEnabled: true),
            loginService: FakeLoginItemService(watchdogStatus: .notRegistered, mainAppStatus: .notRegistered),
            systemAudioPermissionProvider: SystemAudioPermissionProvider(
                readAuthorization: { .notDetermined },
                requestAuthorization: { setupCalls.increment(); return true },
                hasPrompted: { false },
                markPrompted: {}
            ),
            captureStartOperation: { _, _, _ in .committed },
            setupModel: midSetupModel
        )
        midSetupState.capture.publishScreenRecordingPermission(.granted)
        await midSetupState.promptSystemAudioOnUpgradeIfNeeded()
        #expect(setupCalls.count == 0)

        // 5. Negative twin: explicit owner stop suppresses applySelectedSourcesToRunningSession()
        // even after the one-time upgrade prompt grants kTCCServiceAudioCapture.
        let stoppedCause = OSAllocatedUnfairLock(initialState: SystemAudioAuthorizationCause.notDetermined)
        let stoppedPrompted = OSAllocatedUnfairLock(initialState: false)
        let stoppedStarts = LockedArray<CaptureSources>([])
        let stoppedState = AppState.forLoginItemTest(
            config: AppConfig(isScreenCaptureEnabled: true, isMicrophoneCaptureEnabled: true),
            loginService: FakeLoginItemService(watchdogStatus: .notRegistered, mainAppStatus: .notRegistered),
            screenPermissionProvider: ScreenRecordingPermissionProvider(
                hasPrompted: { true },
                preflight: { true },
                checkScreenRecording: { true },
                resetPromptedFlag: {}
            ),
            systemAudioPermissionProvider: SystemAudioPermissionProvider(
                readAuthorization: { stoppedCause.withLock { $0 } },
                requestAuthorization: {
                    stoppedCause.withLock { $0 = .authorized }
                    return true
                },
                hasPrompted: { stoppedPrompted.withLock { $0 } },
                markPrompted: { stoppedPrompted.withLock { $0 = true } }
            ),
            captureStartOperation: { _, sources, _ in
                stoppedStarts.append(sources)
                return .committed
            }
        )
        stoppedState.capture.publishScreenRecordingPermission(.granted)
        _ = await stoppedState.capture.stopRecording(reason: .user)
        #expect(stoppedState.capture.isExplicitlyStopped)

        await stoppedState.promptSystemAudioOnUpgradeIfNeeded()
        #expect(stoppedState.systemAudioGranted)
        #expect(stoppedStarts.all.isEmpty)
    }

    @Test func midSessionRevocationStopsTapImmediatelyOnHealthCheckWithoutRestartLoop() async throws {
        let authCause = OSAllocatedUnfairLock(initialState: SystemAudioAuthorizationCause.authorized)
        let provider = SystemAudioPermissionProvider(
            readAuthorization: { authCause.withLock { $0 } },
            requestAuthorization: { false },
            hasPrompted: { true },
            markPrompted: {}
        )
        let tapFactory = FakeSystemAudioTapFactory()
        let manager = SystemAudioCaptureManager(
            permissionProvider: provider,
            tapFactory: tapFactory.factory,
            restartListenerFactory: { _ in {} }
        )
        let revocations = LockedCounter()
        manager.onPermissionRevoked = { revocations.increment() }

        try await manager.start()
        #expect(manager.isRunning)
        #expect(tapFactory.createdTaps.count == 1)

        // Revoke mid-session: health check stops tap immediately and notifies coordinator without rebuilding.
        authCause.withLock { $0 = .denied }
        await manager._performHealthCheckForTesting()
        #expect(!manager.isRunning)
        #expect(revocations.count == 1)
        #expect(tapFactory.createdTaps.count == 1)
        #expect(tapFactory.createdTaps[0].stopCount.count == 1)
    }

    // MARK: - AC3: CoreAudioTapSampleConverter (44.1 / 48 / 96 kHz mono/stereo) -> SingleTrackAudioWriter.enqueueAudio -> non-silent .m4a

    @Test func sampleConverterProducesMonotonic48kMonoBuffersAndWritesNonSilentM4A() async throws {
        let root = try makeTempDirectory("coreaudio-converter-m4a")
        defer { try? FileManager.default.removeItem(at: root) }

        struct FormatCase {
            let label: String
            let asbd: AudioStreamBasicDescription
            let nonInterleaved: Bool
            let framesPerBuffer: Int
        }
        let cases: [FormatCase] = [
            FormatCase(
                label: "48k-mono-packed",
                asbd: AudioStreamBasicDescription(
                    mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
                    mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                    mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
                    mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0
                ),
                nonInterleaved: false,
                framesPerBuffer: 480
            ),
            FormatCase(
                label: "48k-stereo-interleaved",
                asbd: AudioStreamBasicDescription(
                    mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
                    mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                    mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8,
                    mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0
                ),
                nonInterleaved: false,
                framesPerBuffer: 480
            ),
            FormatCase(
                label: "44.1k-stereo-interleaved",
                asbd: AudioStreamBasicDescription(
                    mSampleRate: 44_100, mFormatID: kAudioFormatLinearPCM,
                    mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                    mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8,
                    mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0
                ),
                nonInterleaved: false,
                framesPerBuffer: 441
            ),
            FormatCase(
                label: "96k-stereo-noninterleaved",
                asbd: AudioStreamBasicDescription(
                    mSampleRate: 96_000, mFormatID: kAudioFormatLinearPCM,
                    mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
                    mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
                    mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0
                ),
                nonInterleaved: true,
                framesPerBuffer: 960
            ),
        ]

        // Negative twin: missing/zero hostTime throws .invalidTimestamp cleanly.
        let negativeConverter = CoreAudioTapSampleConverter()
        do {
            _ = try negativeConverter.convert(
                channelBuffers: [Data(count: 8 * 16)],
                frameCount: 16,
                sourceASBD: cases[0].asbd,
                hostTime: nil,
                sampleTime: 0
            )
            Issue.record("Expected invalidTimestamp when hostTime is nil")
        } catch let error as CoreAudioTapError {
            #expect(error == .invalidTimestamp)
        }

        // Verify AudioPCMExtent normalizes 96 kHz equivalentFrames to 48 kHz elapsed time (not 2x).
        let extent96k = try #require(AudioPCMExtent(frames: 960, asbd: cases[3].asbd))
        #expect(extent96k.equivalentFrames == 480)

        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)

        for testCase in cases {
            let converter = CoreAudioTapSampleConverter()
            let hostStart = mach_absolute_time()
            let origin = CMClockMakeHostTimeFromSystemUnits(hostStart)
            let m4aURL = root.appendingPathComponent("120000_\(testCase.label)_audio_system.m4a")
            let writer = try SingleTrackAudioWriter(url: m4aURL, trackType: .systemAudio, segmentStartTime: origin)

            var lastPTS: CMTime?
            var emittedCount = 0
            let blockDurationSeconds = Double(testCase.framesPerBuffer) / testCase.asbd.mSampleRate
            for block in 0..<25 {
                let blockHostNanos = Double(block) * blockDurationSeconds * 1_000_000_000.0
                let blockHostTicks = UInt64((blockHostNanos * Double(timebase.denom) / Double(timebase.numer)).rounded())
                let channels: [Data]
                if testCase.nonInterleaved {
                    var left = [Float](repeating: 0, count: testCase.framesPerBuffer)
                    var right = [Float](repeating: 0, count: testCase.framesPerBuffer)
                    for f in 0..<testCase.framesPerBuffer {
                        let t = Double(block * testCase.framesPerBuffer + f) / testCase.asbd.mSampleRate
                        let sample = Float(sin(2.0 * Double.pi * 440.0 * t)) * 0.4
                        left[f] = sample
                        right[f] = sample
                    }
                    channels = [left.withUnsafeBytes { Data($0) }, right.withUnsafeBytes { Data($0) }]
                } else {
                    let channelCount = Int(testCase.asbd.mChannelsPerFrame)
                    var interleaved = [Float](repeating: 0, count: testCase.framesPerBuffer * channelCount)
                    for f in 0..<testCase.framesPerBuffer {
                        let t = Double(block * testCase.framesPerBuffer + f) / testCase.asbd.mSampleRate
                        let sample = Float(sin(2.0 * Double.pi * 440.0 * t)) * 0.4
                        for c in 0..<channelCount {
                            interleaved[f * channelCount + c] = sample
                        }
                    }
                    channels = [interleaved.withUnsafeBytes { Data($0) }]
                }
                let sb = try #require(try converter.convert(
                    channelBuffers: channels,
                    frameCount: testCase.framesPerBuffer,
                    sourceASBD: testCase.asbd,
                    hostTime: hostStart + blockHostTicks,
                    sampleTime: Int64(block * testCase.framesPerBuffer)
                ))
                let pts = CMSampleBufferGetPresentationTimeStamp(sb)
                if let prev = lastPTS {
                    #expect(CMTimeCompare(pts, prev) > 0)
                }
                lastPTS = pts
                emittedCount += 1
                let receipt = writer.enqueueAudio(sb)
                #expect(receipt != nil, "enqueueAudio failed for \(testCase.label)")
            }
            #expect(emittedCount == 25)
            let resolved = await writer.finish()
            let stats = writer.statisticsSnapshot
            #expect(resolved.hasAudio, "expected audio for \(testCase.label)")
            #expect((stats.gapCount ?? 0) == 0, "expected zero gaps for \(testCase.label), got \(String(describing: stats.gapCount))")
            #expect(stats.droppedFrames == 0, "expected zero dropped frames for \(testCase.label), got \(stats.droppedFrames)")
            #expect(FileManager.default.fileExists(atPath: m4aURL.path))
            let fileSize = (try FileManager.default.attributesOfItem(atPath: m4aURL.path)[.size] as? Int) ?? 0
            #expect(fileSize > 1000)

            let remixedURL = root.appendingPathComponent("120000_\(testCase.label)_audio.m4a")
            let input = AudioRemixerInput(url: m4aURL, timingInfo: resolved)
            let remixed = try await AudioRemixer().remix(inputs: [input], to: remixedURL, silenceMusic: false)
            #expect(remixed.tracksWritten >= 1)
            #expect(FileManager.default.fileExists(atPath: remixedURL.path))
        }
    }

    // MARK: - AC4: Protected-video pause parity for computer-sound-only + negative twin for mic-only

    @Test func protectedVideoPausesComputerSoundOnlyAndDoesNotPauseMicrophoneOnly() async throws {
        let root = try makeTempDirectory("protected-video-sysaudio")
        defer { try? FileManager.default.removeItem(at: root) }

        let tvWindow = OnScreenWindowRecord(
            windowID: 101,
            pid: 500,
            ownerName: "TV",
            title: "Movie"
        )
        let windows = LockedValue<[OnScreenWindowRecord]>()
        windows.set([tvWindow])

        let manager = CaptureManager(
            storageManager: StorageManager(baseDirectory: root),
            segmentFactory: { dir, _, _, _ in FakeCaptureSegment(outputDirectory: dir) },
            allowsEmptyDisplayConfigurationForTesting: true,
            pauseForProtectedVideo: true,
            protectedVideoTitlePatterns: [],
            protectedVideoTimerEnabled: true,
            windowList: { windows.current ?? [] },
            ownPid: { 999 },
            systemAudioPermissionProvider: .constant(cause: .authorized),
            systemAudioTapFactory: FakeSystemAudioTapFactory().factory
        )

        // 1. Computer sound ON, screen OFF -> protected video pauses recording!
        manager.configuredSources = { CaptureSources([.microphone, .systemAudio]) }
        let segment = FakeCaptureSegment(outputDirectory: root.appendingPathComponent("120000.incomplete"))
        manager.seedRecordingForTesting(currentSegment: segment, sources: CaptureSources([.microphone, .systemAudio]))
        #expect(manager.lifecycleProtectedVideoOnScreen())
        await manager.checkProtectedVideo()
        #expect(manager.state.pausedReasons.contains(.protectedVideo))

        // 2. Negative twin: Microphone ONLY (screen OFF, computer sound OFF) -> MUST NOT pause!
        let micOnlyManager = CaptureManager(
            storageManager: StorageManager(baseDirectory: root),
            segmentFactory: { dir, _, _, _ in FakeCaptureSegment(outputDirectory: dir) },
            allowsEmptyDisplayConfigurationForTesting: true,
            pauseForProtectedVideo: true,
            protectedVideoTitlePatterns: [],
            protectedVideoTimerEnabled: true,
            windowList: { windows.current ?? [] },
            ownPid: { 999 },
            systemAudioPermissionProvider: .constant(cause: .authorized),
            systemAudioTapFactory: FakeSystemAudioTapFactory().factory
        )
        micOnlyManager.configuredSources = { CaptureSources([.microphone]) }
        let micSegment = FakeCaptureSegment(outputDirectory: root.appendingPathComponent("120100.incomplete"))
        micOnlyManager.seedRecordingForTesting(currentSegment: micSegment, sources: CaptureSources([.microphone]))
        #expect(!micOnlyManager.lifecycleProtectedVideoOnScreen())
        await micOnlyManager.checkProtectedVideo()
        #expect(micOnlyManager.state.isRecording)
        #expect(!micOnlyManager.state.pausedReasons.contains(.protectedVideo))

        // 3. Startup deferral via CaptureCoordinator for computer-sound-only (screen OFF).
        let coordinator = CaptureCoordinator(
            captureManager: manager,
            pauseManager: PauseManager(),
            audioDeviceMonitor: AudioDeviceMonitor(startListening: false),
            isTerminating: { false },
            configProvider: { (sources: [.microphone, .systemAudio], disabled: [], enabled: []) },
            bannerSink: { _ in },
            startOperation: { _, _, _ in .committed },
            screenPermissionProvider: ScreenRecordingPermissionProvider(
                hasPrompted: { false },
                preflight: { false },
                checkScreenRecording: { false },
                resetPromptedFlag: {}
            ),
            systemAudioPermissionProvider: .constant(cause: .authorized),
            permissionPollScheduler: PermissionPollTestScheduler().scheduler,
            permissionDefaults: IsolatedUserDefaults().defaults
        )
        coordinator.microphoneAuthorizationCause = .authorized
        _ = coordinator.refreshSystemAudioAuthorization(notifyChange: false)
        await coordinator.startRecording(reason: .user)
        #expect(coordinator.isStartDeferredForProtectedVideo)

        // Closing TV clears startup deferral on next poll.
        windows.set([])
        await coordinator.checkPermissionsAndAutoStart()
        #expect(!coordinator.isStartDeferredForProtectedVideo)
    }

    // MARK: - AC5: Per-app exclusion parity (fail-closed) without private-window bleed

    @Test func exclusionPolicyResolvesRealBundleIDsSkipsSyntheticIDsAndExcludesOwnPID() {
        let excludedApps = [
            AppEntry(bundleID: "com.1password.1password", name: "1Password"),
            AppEntry(bundleID: "user.excluded.mysecretapp", name: "MySecretApp"),
        ]
        let policy = SystemAudioExclusionPolicy.from(
            excludedApps: excludedApps,
            ownBundleID: "app.solstone.observer"
        )
        #expect(policy.excludedBundleIDs.contains("app.solstone.observer"))
        #expect(policy.excludedBundleIDs.contains("com.1password.1password"))
        // Synthetic placeholder IDs MUST NOT pollute Core Audio bundleIDs; they match by appName only.
        #expect(!policy.excludedBundleIDs.contains("user.excluded.mysecretapp"))
        #expect(policy.excludedAppNames.contains("1password"))
        #expect(policy.excludedAppNames.contains("mysecretapp"))

        let snapshots = [
            CoreAudioProcessSnapshot(objectID: 10, pid: 100, bundleID: "app.solstone.observer", appName: "solstone"),
            CoreAudioProcessSnapshot(objectID: 20, pid: 200, bundleID: "com.1password.1password", appName: "1Password"),
            CoreAudioProcessSnapshot(objectID: 30, pid: 300, bundleID: "com.custom.binary", appName: "MySecretApp"),
            CoreAudioProcessSnapshot(objectID: 40, pid: 400, bundleID: "com.apple.Music", appName: "Music"),
            CoreAudioProcessSnapshot(objectID: 50, pid: 500, bundleID: "com.apple.Safari", appName: "Safari"),
        ]
        let excluded = CoreAudioProcessExclusionResolver.excludedObjectIDs(
            from: snapshots,
            policy: policy,
            ownPID: 100
        )
        #expect(excluded == [10, 20, 30])
        #expect(!excluded.contains(40))
        #expect(!excluded.contains(50))
    }

    @Test func leftOutAppsAlsoLeaveOutTheHelperProcessesThatPlayTheirSound() {
        let policy = SystemAudioExclusionPolicy.from(
            excludedApps: [
                AppEntry(bundleID: "com.google.Chrome", name: "Google Chrome"),
                AppEntry(bundleID: "com.apple.Safari", name: "Safari"),
                AppEntry(bundleID: "user.excluded.mysecretapp", name: "MySecretApp"),
            ],
            ownBundleID: "app.solstone.observer"
        )
        let snapshots = [
            CoreAudioProcessSnapshot(objectID: 1, pid: 11, bundleID: "com.google.Chrome.helper", appName: nil,
                                     responsibleBundleID: "com.google.Chrome", responsibleAppName: "Google Chrome"),
            CoreAudioProcessSnapshot(objectID: 2, pid: 12, bundleID: "com.apple.WebKit.GPU", appName: "Safari Graphics and Media",
                                     responsibleBundleID: "com.apple.Safari", responsibleAppName: "Safari"),
            CoreAudioProcessSnapshot(objectID: 3, pid: 13, bundleID: nil, appName: nil,
                                     responsibleBundleID: "com.custom.binary", responsibleAppName: "MySecretApp"),
            // The same kind of helper stays in when the app responsible for it was not left out.
            CoreAudioProcessSnapshot(objectID: 4, pid: 14, bundleID: "com.apple.WebKit.GPU", appName: "Mail Graphics and Media",
                                     responsibleBundleID: "com.apple.mail", responsibleAppName: "Mail"),
            CoreAudioProcessSnapshot(objectID: 5, pid: 15, bundleID: "com.apple.Music", appName: "Music"),
        ]
        #expect(CoreAudioProcessExclusionResolver.excludedObjectIDs(from: snapshots, policy: policy, ownPID: 99) == [1, 2, 3])
    }

    @Test func leavingOutFaceTimeOrPhoneAlsoLeavesOutTheirCallSound() {
        let daemon = CoreAudioProcessSnapshot(objectID: 7, pid: 70, bundleID: "com.apple.avconferenced", appName: nil)
        func excluded(_ app: AppEntry) -> [AudioObjectID] {
            CoreAudioProcessExclusionResolver.excludedObjectIDs(
                from: [daemon],
                policy: SystemAudioExclusionPolicy.from(excludedApps: [app], ownBundleID: "app.solstone.observer"),
                ownPID: 99
            )
        }
        #expect(excluded(AppEntry(bundleID: "com.apple.FaceTime", name: "FaceTime")) == [7])
        #expect(excluded(AppEntry(bundleID: "com.apple.mobilephone", name: "Phone")) == [7])
        #expect(excluded(AppEntry(bundleID: "user.excluded.facetime", name: "FaceTime")) == [7])
        #expect(excluded(AppEntry(bundleID: "com.apple.Music", name: "Music")).isEmpty)

        // On a German Mac an added Phone app is recorded only as "Telefon".
        let telefon = [AppEntry(bundleID: "user.excluded.telefon", name: "Telefon")]
        let german = SystemAudioExclusionPolicy.from(
            excludedApps: telefon, ownBundleID: "app.solstone.observer", localCallAppNames: ["FaceTime", "Telefon"])
        #expect(CoreAudioProcessExclusionResolver.excludedObjectIDs(from: [daemon], policy: german, ownPID: 99) == [7])
        let english = SystemAudioExclusionPolicy.from(
            excludedApps: telefon, ownBundleID: "app.solstone.observer", localCallAppNames: ["FaceTime", "Phone"])
        #expect(CoreAudioProcessExclusionResolver.excludedObjectIDs(from: [daemon], policy: english, ownPID: 99).isEmpty)
    }

    @Test func systemAudioExclusionUpdateFailsClosedWhenTransportUpdateThrows() async throws {
        let failingTap = FakeSystemAudioTap(updateError: CoreAudioTapError.createTapFailed(-1))
        let replacementTap = FakeSystemAudioTap()
        let factory = FakeSystemAudioTapFactory([failingTap, replacementTap])
        let manager = SystemAudioCaptureManager(
            permissionProvider: .constant(cause: .authorized),
            tapFactory: factory.factory,
            restartListenerFactory: { _ in {} }
        )
        manager._restartParkHookForTesting = {}

        try await manager.start()
        let newPolicy = SystemAudioExclusionPolicy(excludedBundleIDs: ["com.example.private"], excludedAppNames: ["Private"])
        do {
            try await manager.updateExclusions(newPolicy)
            Issue.record("Expected updateExclusions to propagate failure")
        } catch {}

        // Fail-closed: old tap was stopped immediately, and recovery started replacement with new policy.
        #expect(failingTap.stopCount.count >= 1)
        #expect(manager._currentExclusionsForTesting == newPolicy)
        #expect(replacementTap.startedExclusions.last == newPolicy)
        await manager.stop()
    }

    @Test func exclusionPolicyPreservesExactCaseBundleIDsForNativeMacOS26Exclusion() {
        let excludedApps = [
            AppEntry(bundleID: "com.apple.Passwords", name: "Passwords"),
            AppEntry(bundleID: "com.google.Chrome", name: "Google Chrome"),
            AppEntry(bundleID: "user.excluded.custom", name: "CustomSecret"),
        ]
        let policy = SystemAudioExclusionPolicy.from(
            excludedApps: excludedApps,
            ownBundleID: "app.solstone.observer"
        )
        #expect(policy.exactCaseExcludedBundleIDs == [
            "app.solstone.observer",
            "com.apple.Passwords",
            "com.google.Chrome",
        ])
        // Lowercased set still matches case-insensitively in resolver.
        let snapshots = [
            CoreAudioProcessSnapshot(objectID: 1, pid: 10, bundleID: "COM.APPLE.PASSWORDS", appName: "Passwords"),
        ]
        #expect(CoreAudioProcessExclusionResolver.excludedObjectIDs(from: snapshots, policy: policy, ownPID: 99) == [1])
    }

    @Test func startWithNewExclusionsUpdatesAlreadyRunningTapLive() async throws {
        let tap = FakeSystemAudioTap()
        let factory = FakeSystemAudioTapFactory([tap])
        let manager = SystemAudioCaptureManager(
            permissionProvider: .constant(cause: .authorized),
            tapFactory: factory.factory,
            restartListenerFactory: { _ in {} }
        )
        try await manager.start(exclusions: .empty)
        #expect(tap.updateCount.count == 0)

        let updated = SystemAudioExclusionPolicy(excludedBundleIDs: ["com.apple.Passwords"], excludedAppNames: ["Passwords"])
        try await manager.start(exclusions: updated)
        #expect(tap.updateCount.count == 1)
        #expect(tap.updatedExclusions.last == updated)
        await manager.stop()
    }

    @Test func mediaBudgetExhaustedReportsCaptureDiagnosticWithoutTearingDownTap() async throws {
        let tap = FakeSystemAudioTap()
        let factory = FakeSystemAudioTapFactory([tap])
        let manager = SystemAudioCaptureManager(
            permissionProvider: .constant(cause: .authorized),
            tapFactory: factory.factory,
            restartListenerFactory: { _ in {} }
        )
        let reported = LockedArray<CoreAudioTapError>([])
        manager.setCallback(onError: { err in
            if let tapErr = err as? CoreAudioTapError { reported.append(tapErr) }
        }) { _ in }
        try await manager.start()
        tap.onError?(CoreAudioTapError.mediaBudgetExhausted)
        try await Task.sleep(for: .milliseconds(30))

        #expect(reported.all == [.mediaBudgetExhausted])
        #expect(manager.isRunning)
        #expect(factory.createdTaps.count == 1)
        #expect(tap.stopCount.count == 0)
        #expect(!manager.hasUnresolvedInterruption)
        await manager.stop()
    }

    @Test func healthCheckRebuildsImmediatelyWhenTransportDeviceIsNotRunning() async throws {
        let stalledTap = FakeSystemAudioTap()
        let replacementTap = FakeSystemAudioTap()
        let factory = FakeSystemAudioTapFactory([stalledTap, replacementTap])
        let manager = SystemAudioCaptureManager(
            permissionProvider: .constant(cause: .authorized),
            tapFactory: factory.factory,
            restartListenerFactory: { _ in {} }
        )
        manager._restartParkHookForTesting = {}
        try await manager.start()
        #expect(factory.createdTaps.count == 1)

        // Simulate macOS HAL returning noErr from AudioDeviceStart while keeping DeviceIsRunning == 0.
        stalledTap.isDeviceRunning = false
        await manager._performHealthCheckForTesting()
        #expect(factory.createdTaps.count == 2)
        #expect(stalledTap.stopCount.count >= 1)
        #expect(manager.isRunning)
        await manager.stop()
    }

    @Test func inputBufferSliceHandlesDuplexSubDeviceLeadingBuffersAndSafeSampleTime() {
        // Output-only aggregate: 1 mono tap buffer (480 frames * 4 bytes = 1920 bytes).
        let monoOnly = CoreAudioTapInputBufferSlice.select(bufferByteSizes: [1920], expectedBufferCount: 1, bytesPerFrame: 4)
        #expect(monoOnly == .init(range: 0..<1, frameCount: 480))

        // Duplex USB interface/headset/Bluetooth HFP aggregate: 2 leading disabled/hardware mic buffers
        // followed by 1 trailing mono tap buffer (bytesPerFrame = 4, 480 frames = 1920 bytes).
        let duplexMono = CoreAudioTapInputBufferSlice.select(bufferByteSizes: [0, 0, 1920], expectedBufferCount: 1, bytesPerFrame: 4)
        #expect(duplexMono == .init(range: 2..<3, frameCount: 480))

        // Duplex sub-device with non-zero hardware input buffers ahead of non-interleaved stereo tap.
        let duplexStereoNI = CoreAudioTapInputBufferSlice.select(bufferByteSizes: [4096, 1920, 1920], expectedBufferCount: 2, bytesPerFrame: 4)
        #expect(duplexStereoNI == .init(range: 1..<3, frameCount: 480))

        // Negative twin: insufficient buffers or zero-byte tap buffer returns nil.
        #expect(CoreAudioTapInputBufferSlice.select(bufferByteSizes: [1920], expectedBufferCount: 2, bytesPerFrame: 4) == nil)
        #expect(CoreAudioTapInputBufferSlice.select(bufferByteSizes: [4096, 0], expectedBufferCount: 1, bytesPerFrame: 4) == nil)

        // Safe mSampleTime conversion never traps on NaN, infinity, or out-of-range Float64.
        func makeTimestamp(_ sampleTime: Float64, valid: Bool = true) -> AudioTimeStamp {
            var ts = AudioTimeStamp()
            ts.mSampleTime = sampleTime
            ts.mFlags = valid ? .sampleTimeValid : []
            return ts
        }
        #expect(CoreAudioTapInputBufferSlice.safeSampleTime(from: makeTimestamp(48_000.4)) == 48_000)
        #expect(CoreAudioTapInputBufferSlice.safeSampleTime(from: makeTimestamp(48_000.0, valid: false)) == nil)
        #expect(CoreAudioTapInputBufferSlice.safeSampleTime(from: makeTimestamp(.nan)) == nil)
        #expect(CoreAudioTapInputBufferSlice.safeSampleTime(from: makeTimestamp(.infinity)) == nil)
        #expect(CoreAudioTapInputBufferSlice.safeSampleTime(from: makeTimestamp(-.infinity)) == nil)
        #expect(CoreAudioTapInputBufferSlice.safeSampleTime(from: makeTimestamp(1e30)) == nil)
    }

    @Test func microphoneMonitorIgnoresPrivateSystemAudioTapAggregateDevices() {
        let tapUID = "\(CoreAudioProcessTapTransport.aggregateDeviceUIDPrefix)\(UUID().uuidString)"
        #expect(MicrophoneMonitor.shouldIgnoreInputDevice(name: "solstone-system-audio", uid: tapUID))
        #expect(MicrophoneMonitor.shouldIgnoreInputDevice(name: "CADefaultDeviceAggregate-123", uid: "agg-123"))
        #expect(!MicrophoneMonitor.shouldIgnoreInputDevice(name: "MacBook Pro Microphone", uid: "BuiltInMicrophoneDevice"))
        #expect(!MicrophoneMonitor.shouldIgnoreInputDevice(name: "Shure MV7", uid: "AppleUSBAudioEngine:Shure:MV7:1"))
    }

    @Test func displayUnplugWithAudioSelectedContinuesAudioInsteadOfEnteringError() async throws {
        let root = try makeTempDirectory("display-unplug-audio-fallback")
        defer { try? FileManager.default.removeItem(at: root) }

        let segments = LockedArray<FakeCaptureSegment>([])
        let manager = CaptureManager(
            storageManager: StorageManager(baseDirectory: root),
            segmentFactory: { dir, _, _, _ in
                let seg = FakeCaptureSegment(outputDirectory: dir, successfulSources: [.systemAudio])
                segments.append(seg)
                return seg
            },
            finalizer: FakeFinalizer(),
            allowsEmptyDisplayConfigurationForTesting: false,
            microphoneDevices: { [] },
            shareableContentProvider: { throw CaptureManager.CaptureError.noDisplaysAvailable },
            systemAudioPermissionProvider: .constant(cause: .authorized),
            systemAudioTapFactory: FakeSystemAudioTapFactory().factory
        )
        var reportedFailures: [ScreenFailureKind?] = []
        manager.onScreenFailureChanged = { reportedFailures.append($0) }
        manager.seedRecordingForTesting(
            currentSegment: FakeCaptureSegment(outputDirectory: root.appendingPathComponent("120000.incomplete")),
            sources: [.screen, .systemAudio]
        )

        await manager.handleDisplayChange()
        #expect(manager.state.isRecording)
        #expect(!manager.state.isError)
        #expect(manager.activeSources == [.systemAudio])
        #expect(reportedFailures.contains(.couldNotStart))
        #expect(segments.all.count == 1)
    }

    @Test func toggleOffAndRevocationReconcileLingeringSessionSourcesWhenSystemAudioFailedAtStart() async throws {
        // End-to-end reconciliation check: .systemAudio failed at segment start while .microphone
        // started, leaving activeSources == [.microphone] and sessionSources == [.microphone, .systemAudio].
        let root = try makeTempDirectory("reconcile-lingering-session-sources")
        defer { try? FileManager.default.removeItem(at: root) }

        @MainActor final class AppStateBox { var value: AppState? }

        // 1. Owner toggles computer sound OFF: must NOT short-circuit on desired == activeSources,
        //    and must clear .systemAudio from sessionSources so future rotations never capture it.
        let toggleStarts = LockedArray<CaptureSources>([])
        let toggleBox = AppStateBox()
        let toggleState = AppState.forLoginItemTest(
            config: AppConfig(isScreenCaptureEnabled: false, isMicrophoneCaptureEnabled: true, isSystemAudioCaptureEnabled: true),
            loginService: FakeLoginItemService(watchdogStatus: .notRegistered, mainAppStatus: .notRegistered),
            systemAudioPermissionProvider: .constant(cause: .authorized),
            captureStartOperation: { _, sources, _ in
                toggleStarts.append(sources)
                guard let state = toggleBox.value else { return .committed }
                state.captureManager.seedRecordingForTesting(
                    currentSegment: FakeCaptureSegment(outputDirectory: root.appendingPathComponent(UUID().uuidString)),
                    sources: sources
                )
                state.capture.handleCaptureStateChange(.recording)
                return .committed
            }
        )
        toggleBox.value = toggleState
        toggleState.configSaver = { _ in }
        toggleState.microphoneAuthorizationCause = .authorized
        toggleState.captureManager.seedRecordingForTesting(
            currentSegment: FakeCaptureSegment(outputDirectory: root.appendingPathComponent("120000.incomplete")),
            sources: [.microphone]
        )
        toggleState.captureManager.setSessionSourcesForTesting([.microphone, .systemAudio])
        toggleState.capture.handleCaptureStateChange(.recording)
        #expect(toggleState.captureManager.activeSources == [.microphone])
        #expect(toggleState.captureManager.sessionSources == [.microphone, .systemAudio])

        var updatedConfig = toggleState.config
        updatedConfig.isSystemAudioCaptureEnabled = false
        toggleState.updateConfig(updatedConfig)
        await toggleState.applySelectedSourcesToRunningSession()
        #expect(toggleStarts.all == [[.microphone]])
        #expect(toggleState.captureManager.sessionSources == [.microphone])

        // 2. Mid-session revocation while .systemAudio lingers in sessionSources:
        //    refreshSystemAudioAuthorization() drops .systemAudio via onSystemAudioAuthorizationChanged.
        let revokeStarts = LockedArray<CaptureSources>([])
        let cause = OSAllocatedUnfairLock(initialState: SystemAudioAuthorizationCause.authorized)
        let revokeBox = AppStateBox()
        let revokeState = AppState.forLoginItemTest(
            config: AppConfig(isScreenCaptureEnabled: false, isMicrophoneCaptureEnabled: true, isSystemAudioCaptureEnabled: true),
            loginService: FakeLoginItemService(watchdogStatus: .notRegistered, mainAppStatus: .notRegistered),
            systemAudioPermissionProvider: SystemAudioPermissionProvider(
                readAuthorization: { cause.withLock { $0 } },
                requestAuthorization: { false },
                hasPrompted: { true },
                markPrompted: {}
            ),
            captureStartOperation: { _, sources, _ in
                revokeStarts.append(sources)
                guard let state = revokeBox.value else { return .committed }
                state.captureManager.seedRecordingForTesting(
                    currentSegment: FakeCaptureSegment(outputDirectory: root.appendingPathComponent(UUID().uuidString)),
                    sources: sources
                )
                state.capture.handleCaptureStateChange(.recording)
                return .committed
            }
        )
        revokeBox.value = revokeState
        revokeState.configSaver = { _ in }
        revokeState.initialPermissionCheckComplete = true
        revokeState.microphoneAuthorizationCause = .authorized
        revokeState.captureManager.seedRecordingForTesting(
            currentSegment: FakeCaptureSegment(outputDirectory: root.appendingPathComponent("120100.incomplete")),
            sources: [.microphone]
        )
        revokeState.captureManager.setSessionSourcesForTesting([.microphone, .systemAudio])
        revokeState.capture.handleCaptureStateChange(.recording)

        cause.withLock { $0 = .denied }
        _ = revokeState.refreshSystemAudioAuthorization()
        try await withTimeout(seconds: 2) {
            while revokeStarts.all.isEmpty {
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        #expect(!revokeState.systemAudioGranted)
        #expect(revokeStarts.all == [[.microphone]])
        #expect(revokeState.captureManager.sessionSources == [.microphone])
    }

    @Test func transientSystemAudioStartFailureKeepsCallbackWiredForHealthCheckRecovery() async throws {
        let root = try makeTempDirectory("transient-sysaudio-recovery")
        defer { try? FileManager.default.removeItem(at: root) }

        let failingTap = FakeSystemAudioTap(startError: CoreAudioTapError.createTapFailed(-1))
        let recoveredTap = FakeSystemAudioTap()
        let factory = FakeSystemAudioTapFactory([failingTap, recoveredTap])
        let sysAudio = SystemAudioCaptureManager(
            permissionProvider: .constant(cause: .authorized),
            tapFactory: factory.factory,
            restartListenerFactory: { _ in {} }
        )
        sysAudio._restartParkHookForTesting = {}

        let audio = FakeAudioManager()
        let writer = SegmentWriter(
            outputDirectory: root,
            timePrefix: "120000",
            audioManagerFactory: { _, _, _, _ in audio }
        )
        let mic = AudioInputDevice(id: 1, name: "Built-in Mic", uid: "builtin-mic", manufacturer: nil, sampleRate: 48_000, transportType: .builtin)

        // Initial start fails transiently on .systemAudio while .microphone succeeds.
        let started = try await writer.start(
            sources: [.microphone, .systemAudio],
            displayInfos: [],
            mics: [mic],
            systemAudioCaptureManager: sysAudio
        )
        #expect(started == [.microphone])
        #expect(!sysAudio.isRunning)
        #expect(sysAudio.onAudioBuffer != nil)

        // Health check recovers the tap; buffers delivered by the recovered tap MUST reach the segment's audio manager.
        await sysAudio._performHealthCheckForTesting()
        #expect(sysAudio.isRunning)
        #expect(factory.createdTaps.count == 2)

        let sample = try makeNonSilentAudioSampleBuffer(seconds: 0.02)
        recoveredTap.onSampleBuffer?(sample)
        #expect(audio.appendSystemAudioCount.count == 1)

        _ = await writer.finishCapture()
        await sysAudio.stop()
    }

    @Test func microphoneOnlyStartThroughCoordinatorIsNotBlockedByProtectedVideoWhenSystemAudioUnpermitted() async throws {
        let root = try makeTempDirectory("mic-only-protected-video-unpermitted-sysaudio")
        defer { try? FileManager.default.removeItem(at: root) }

        let tvWindow = OnScreenWindowRecord(windowID: 201, pid: 600, ownerName: "TV", title: "Movie")
        let startedSegments = LockedCounter()
        let manager = CaptureManager(
            storageManager: StorageManager(baseDirectory: root),
            segmentFactory: { dir, _, _, _ in
                startedSegments.increment()
                return FakeCaptureSegment(outputDirectory: dir)
            },
            allowsEmptyDisplayConfigurationForTesting: true,
            pauseForProtectedVideo: true,
            protectedVideoTitlePatterns: [],
            protectedVideoTimerEnabled: false,
            windowList: { [tvWindow] },
            ownPid: { 999 },
            systemAudioPermissionProvider: .constant(cause: .denied),
            systemAudioTapFactory: FakeSystemAudioTapFactory().factory
        )
        // Default config has isSystemAudioCaptureEnabled == true, so raw configuredSources includes .systemAudio,
        // even though computer sound is unpermitted and only .microphone is admitted.
        manager.configuredSources = { [.microphone, .systemAudio] }

        let coordinator = CaptureCoordinator(
            captureManager: manager,
            pauseManager: PauseManager(),
            audioDeviceMonitor: AudioDeviceMonitor(startListening: false),
            isTerminating: { false },
            configProvider: { (sources: [.microphone, .systemAudio], disabled: [], enabled: []) },
            bannerSink: { _ in },
            screenPermissionProvider: ScreenRecordingPermissionProvider(
                hasPrompted: { false }, preflight: { false }, checkScreenRecording: { false }, resetPromptedFlag: {}
            ),
            systemAudioPermissionProvider: .constant(cause: .denied),
            permissionPollScheduler: PermissionPollTestScheduler().scheduler,
            permissionDefaults: IsolatedUserDefaults().defaults
        )
        coordinator.microphoneAuthorizationCause = .authorized
        _ = coordinator.refreshSystemAudioAuthorization(notifyChange: false)

        await coordinator.startRecording(reason: .autoStart)
        #expect(!coordinator.isStartDeferredForProtectedVideo)
        #expect(manager.state.isRecording)
        #expect(manager.activeSources == [.microphone])
        #expect(startedSegments.count == 1)

        // Repeated permission polls must NOT oscillate deferral while mic-only is recording.
        await coordinator.checkPermissionsAndAutoStart()
        #expect(!coordinator.isStartDeferredForProtectedVideo)
        #expect(manager.state.isRecording)
    }

    @Test func synchronousExclusionUpdatesTakeEffectBeforeStartAndCoalesceRapidEdits() async throws {
        let gate = OneShotContinuationGate()
        let tap = FakeSystemAudioTap(updateGates: [gate])
        let factory = FakeSystemAudioTapFactory([tap])
        let manager = SystemAudioCaptureManager(
            permissionProvider: .constant(cause: .authorized),
            tapFactory: factory.factory,
            restartListenerFactory: { _ in {} }
        )

        // 1. Synchronous update while idle is seen immediately by the very next start() with zero race.
        let p1 = SystemAudioExclusionPolicy(excludedBundleIDs: ["com.1password.1password"], excludedAppNames: ["1Password"])
        manager.setDesiredExclusions(p1)
        try await manager.start()
        #expect(tap.startedExclusions.last == p1)

        // 2. Rapid back-to-back updates while running coalesce so the newest policy ALWAYS wins last.
        let p2 = SystemAudioExclusionPolicy(excludedBundleIDs: ["com.apple.Passwords"], excludedAppNames: ["Passwords"])
        let p3 = SystemAudioExclusionPolicy(excludedBundleIDs: ["com.apple.Passwords", "com.bitwarden.desktop"], excludedAppNames: ["Passwords", "Bitwarden"])
        manager.setDesiredExclusions(p2)
        await tap.updateCount.waitUntilCount(1)
        manager.setDesiredExclusions(p3)
        gate.release()
        try await withTimeout(seconds: 2) {
            while await MainActor.run(body: { tap.updatedExclusions.last != p3 }) {
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        #expect(tap.updatedExclusions == [p2, p3])
        #expect(manager._currentExclusionsForTesting == p3)
        await manager.stop()
    }

    @Test func systemAudioPermissionDeniedDuringMultiSourceStartDoesNotStrandInSessionSources() async throws {
        final class GatedScreenshotCapturer: SegmentScreenshotCapturing, @unchecked Sendable {
            let gate: OneShotContinuationGate
            let startedWait = LockedCounter()
            var hasStream: Bool { true }
            init(gate: OneShotContinuationGate) { self.gate = gate }
            func reevaluateHeldFrames() {}
            func discardPendingSiteFrames() {}
            func start() async throws {
                startedWait.increment()
                await gate.wait()
            }
            func stop() async {}
            func updateContentFilter(_ filter: SCContentFilter) async throws {}
            func finishWithTimeout(seconds: Double) async -> Result<(URL, Int), Error>? {
                .success((URL(fileURLWithPath: "/tmp/fake.mp4"), 1))
            }
        }

        let root = try makeTempDirectory("sysaudio-denied-mid-start")
        defer { try? FileManager.default.removeItem(at: root) }

        let cause = OSAllocatedUnfairLock(initialState: SystemAudioAuthorizationCause.authorized)
        let provider = SystemAudioPermissionProvider(
            readAuthorization: { cause.withLock { $0 } },
            requestAuthorization: { false },
            hasPrompted: { true },
            markPrompted: {}
        )
        let deniedTap = FakeSystemAudioTap(startError: CoreAudioTapError.permissionDenied)
        let tapFactory = FakeSystemAudioTapFactory([deniedTap])
        let sysAudio = SystemAudioCaptureManager(
            permissionProvider: provider,
            tapFactory: tapFactory.factory,
            restartListenerFactory: { _ in {} }
        )

        let screenGate = OneShotContinuationGate()
        let firstCapturer = GatedScreenshotCapturer(gate: screenGate)
        let segmentCount = LockedCounter()
        let mic = AudioInputDevice(id: 0, name: "Built-in Mic", uid: "builtin-mic", manufacturer: nil, sampleRate: 48_000, transportType: .builtin)

        let manager = CaptureManager(
            storageManager: StorageManager(baseDirectory: root),
            segmentFactory: { dir, prefix, _, _ in
                let index = segmentCount.count
                segmentCount.increment()
                let capturer: any SegmentScreenshotCapturing = index == 0 ? firstCapturer : FakeScreenshotCapturer()
                return SegmentWriter(
                    outputDirectory: dir,
                    timePrefix: prefix,
                    screenshotCapturerFactory: { _, _, _, _, _, _, _, _ in capturer },
                    audioManagerFactory: { _, _, _, _ in FakeAudioManager() }
                )
            },
            allowsEmptyDisplayConfigurationForTesting: true,
            microphoneDevices: { [mic] },
            systemAudioPermissionProvider: provider,
            recoveryScheduler: CaptureLifecycleManager.liveRecoveryScheduler,
            systemAudioCaptureManager: sysAudio,
            pauseForProtectedVideo: false
        )
        manager.displayInfosForTesting = [DisplayInfo(displayID: 1, width: 64, height: 64, bounds: CGRect(x: 0, y: 0, width: 64, height: 64))]

        let coordinator = CaptureCoordinator(
            captureManager: manager,
            pauseManager: PauseManager(),
            audioDeviceMonitor: AudioDeviceMonitor(startListening: false),
            isTerminating: { false },
            configProvider: { (sources: .all, disabled: [], enabled: []) },
            bannerSink: { _ in },
            screenPermissionProvider: ScreenRecordingPermissionProvider(
                hasPrompted: { true }, preflight: { true }, checkScreenRecording: { true }, resetPromptedFlag: {}
            ),
            systemAudioPermissionProvider: provider,
            permissionPollScheduler: PermissionPollTestScheduler().scheduler,
            permissionDefaults: IsolatedUserDefaults().defaults
        )
        coordinator.microphoneAuthorizationCause = .authorized
        coordinator.publishScreenRecordingPermission(.granted)
        _ = coordinator.refreshSystemAudioAuthorization(notifyChange: false)
        #expect(coordinator.systemAudioGranted)

        // Simulate AppState's revocation handler firing while .start(.all) is still awaiting screen start in .idle.
        var queuedReconcileTask: Task<Void, Never>?
        coordinator.onSystemAudioAuthorizationChanged = { _, _ in
            queuedReconcileTask = Task { @MainActor in
                // Mirrors AppState.applySelectedSourcesToRunningSession() seeing isRecording == false
                // and enqueuing a second .start([.screen, .microphone]) behind the in-flight .start(.all).
                await coordinator.startRecording(reason: .user)
            }
        }

        // Flip TCC to denied right before starting so SegmentWriter.start hits permissionDenied synchronously
        // while screen capturer suspends at screenGate.
        cause.withLock { $0 = .denied }
        let startTask = Task { @MainActor in
            await coordinator.startRecording(reason: .user)
        }
        await firstCapturer.startedWait.waitUntilCount(1)
        // Give the revocation callback task a beat to enqueue behind the in-flight start.
        try await Task.sleep(for: .milliseconds(25))
        #expect(!coordinator.systemAudioGranted)
        #expect(!manager.state.isRecording)

        screenGate.release()
        await startTask.value
        await queuedReconcileTask?.value

        #expect(manager.state.isRecording)
        #expect(manager.activeSources == [.screen, .microphone])
        #expect(manager.sessionSources == [.screen, .microphone])
        #expect(tapFactory.createdTaps.count == 1)

        // Subsequent rotation must NOT re-attempt system audio or strand it in audio_capture diagnostics.
        let rotateOutcome = await manager.enqueueTransition(.rotate(reason: .boundary))
        guard case .committed = rotateOutcome else {
            Issue.record("Expected committed rotation, got \(rotateOutcome)")
            return
        }
        #expect(manager.activeSources == [.screen, .microphone])
        #expect(manager.sessionSources == [.screen, .microphone])
        #expect(tapFactory.createdTaps.count == 1)

        _ = await manager.enqueueTransition(.stop(reason: .user))
    }

    @Test func transientSystemAudioStartFailureKeepsProtectedVideoMonitoringArmedAndPausesOnRecovery() async throws {
        let root = try makeTempDirectory("transient-sysaudio-protected-video")
        defer { try? FileManager.default.removeItem(at: root) }

        let failingTap = FakeSystemAudioTap(startError: CoreAudioTapError.createTapFailed(-1))
        let recoveredTap = FakeSystemAudioTap()
        let tapFactory = FakeSystemAudioTapFactory([failingTap, recoveredTap])
        let sysAudio = SystemAudioCaptureManager(
            permissionProvider: .constant(cause: .authorized),
            tapFactory: tapFactory.factory,
            restartListenerFactory: { _ in {} }
        )
        sysAudio._restartParkHookForTesting = {}

        let windows = LockedValue<[OnScreenWindowRecord]>()
        windows.set([])
        let mic = AudioInputDevice(id: 0, name: "Built-in Mic", uid: "builtin-mic", manufacturer: nil, sampleRate: 48_000, transportType: .builtin)

        let manager = CaptureManager(
            storageManager: StorageManager(baseDirectory: root),
            segmentFactory: { dir, prefix, _, _ in
                SegmentWriter(
                    outputDirectory: dir,
                    timePrefix: prefix,
                    audioManagerFactory: { _, _, _, _ in FakeAudioManager() }
                )
            },
            allowsEmptyDisplayConfigurationForTesting: true,
            microphoneDevices: { [mic] },
            systemAudioPermissionProvider: .constant(cause: .authorized),
            recoveryScheduler: CaptureLifecycleManager.liveRecoveryScheduler,
            systemAudioCaptureManager: sysAudio,
            pauseForProtectedVideo: true,
            protectedVideoTitlePatterns: [],
            protectedVideoTimerEnabled: true,
            windowList: { windows.current ?? [] },
            ownPid: { 999 }
        )

        // Start [.microphone, .systemAudio] with screen OFF while .systemAudio fails transiently.
        let outcome = await manager.enqueueTransition(.start(
            reason: .user,
            sources: CaptureSources([.microphone, .systemAudio]),
            disabledMicUIDs: [],
            enabledMicUIDs: []
        ))
        guard case .committed = outcome else {
            Issue.record("Expected committed start, got \(outcome)")
            return
        }
        #expect(manager.state.isRecording)
        #expect(manager.activeSources == CaptureSources([.microphone]))
        #expect(manager.sessionSources == CaptureSources([.microphone, .systemAudio]))
        // Protected-video monitoring stays armed while the recovery callback is attached.
        #expect(manager.isProtectedVideoMonitoringArmedForTesting)

        // Now recover system audio via health check: before any audio buffer acknowledges the
        // recovery tap, hasUnresolvedInterruption is still true so reconcileAudioSources MUST NOT
        // falsely promote .systemAudio into activeSources.
        await sysAudio._performHealthCheckForTesting()
        #expect(sysAudio.isRunning)
        #expect(sysAudio.hasUnresolvedInterruption)
        manager.reconcileAudioSources()
        #expect(!manager.activeSources.contains(.systemAudio))

        // Deliver a valid audio buffer so recovery is acknowledged, then bring a protected video
        // window on screen and verify reconcileAudioSources promotes .systemAudio and pauses.
        let sample = try makeNonSilentAudioSampleBuffer(seconds: 0.02)
        recoveredTap.onSampleBuffer?(sample)
        try await withTimeout(seconds: 2) {
            while await MainActor.run(body: { sysAudio.hasUnresolvedInterruption }) {
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        windows.set([OnScreenWindowRecord(windowID: 301, pid: 700, ownerName: "TV", title: "Show")])

        manager.reconcileAudioSources()
        try await withTimeout(seconds: 2) {
            while await MainActor.run(body: { !manager.state.pausedReasons.contains(.protectedVideo) }) {
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        #expect(manager.activeSources.contains(.systemAudio))
        #expect(manager.state.pausedReasons == [.protectedVideo])

        _ = await manager.enqueueTransition(.stop(reason: .user))
    }

    @Test func exclusionSyncRevisionPreventsStaleDeferClearAndSerializesDirectUpdateExclusions() async throws {
        // 1. A failing setDesiredExclusions update fails closed, recovers onto tap2 without
        // self-cancelling restartStream(), and its unwinding defer never clobbers a newer sync task.
        let tap1 = FakeSystemAudioTap(updateError: CoreAudioTapError.createTapFailed(-1))
        let tap2Gate1 = OneShotContinuationGate()
        let tap2Gate2 = OneShotContinuationGate()
        let tap2 = FakeSystemAudioTap(updateGates: [tap2Gate1, tap2Gate2])
        let factory = FakeSystemAudioTapFactory([tap1, tap2])
        let manager = SystemAudioCaptureManager(
            permissionProvider: .constant(cause: .authorized),
            tapFactory: factory.factory,
            restartListenerFactory: { _ in {} }
        )
        manager._restartParkHookForTesting = {}

        let p1 = SystemAudioExclusionPolicy(excludedBundleIDs: ["com.example.one"], excludedAppNames: ["One"])
        let p2 = SystemAudioExclusionPolicy(excludedBundleIDs: ["com.example.two"], excludedAppNames: ["Two"])
        let p3 = SystemAudioExclusionPolicy(excludedBundleIDs: ["com.example.three"], excludedAppNames: ["Three"])
        let p4 = SystemAudioExclusionPolicy(excludedBundleIDs: ["com.example.four"], excludedAppNames: ["Four"])
        let p5 = SystemAudioExclusionPolicy(excludedBundleIDs: ["com.example.five"], excludedAppNames: ["Five"])

        try await manager.start()
        manager.setDesiredExclusions(p1)
        try await withTimeout(seconds: 2) {
            while await MainActor.run(body: { factory.createdTaps.count < 2 || !manager.isRunning }) {
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        #expect(tap2.startedExclusions.last == p1)

        // Start exclusion sync task #2 on tap2 (parked at tap2Gate1), queue p3, verify zero overlap.
        manager.setDesiredExclusions(p2)
        await tap2.updateCount.waitUntilCount(1)
        manager.setDesiredExclusions(p3)
        try await Task.sleep(for: .milliseconds(20))
        #expect(tap2.inFlightUpdates == 1)
        #expect(tap2.maxConcurrentUpdates == 1)

        tap2Gate1.release()
        await tap2.updateCount.waitUntilCount(2)
        #expect(tap2.maxConcurrentUpdates == 1)
        tap2Gate2.release()
        try await withTimeout(seconds: 2) {
            while await MainActor.run(body: { tap2.updatedExclusions != [p2, p3] }) {
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        #expect(tap2.updatedExclusions == [p2, p3])

        // 2. Direct updateExclusions(_:) while setDesiredExclusions is in flight serializes behind it.
        let tap3Gate = OneShotContinuationGate()
        let tap3 = FakeSystemAudioTap(updateGates: [tap3Gate])
        factory.enqueue(tap3)
        await manager.stop()
        try await manager.start(exclusions: .empty)

        manager.setDesiredExclusions(p4)
        await tap3.updateCount.waitUntilCount(1)

        let directTask = Task { @MainActor in
            try await manager.updateExclusions(p5)
        }
        try await Task.sleep(for: .milliseconds(20))
        #expect(tap3.inFlightUpdates == 1)
        #expect(tap3.maxConcurrentUpdates == 1)

        tap3Gate.release()
        try await directTask.value
        #expect(tap3.maxConcurrentUpdates == 1)
        #expect(tap3.updatedExclusions == [p4, p5])
        await manager.stop()
    }

    @Test func reconcileAudioSourcesRequiresAttachedSegmentCallbackBeforeMarkingSystemAudioActive() async throws {
        let root = try makeTempDirectory("reconcile-requires-callback")
        defer { try? FileManager.default.removeItem(at: root) }

        let tap = FakeSystemAudioTap()
        let factory = FakeSystemAudioTapFactory([tap])
        let sysAudio = SystemAudioCaptureManager(
            permissionProvider: .constant(cause: .authorized),
            tapFactory: factory.factory,
            restartListenerFactory: { _ in {} }
        )
        try await sysAudio.start()
        #expect(sysAudio.isRunning)

        let manager = CaptureManager(
            storageManager: StorageManager(baseDirectory: root),
            segmentFactory: { dir, _, _, _ in FakeCaptureSegment(outputDirectory: dir) },
            allowsEmptyDisplayConfigurationForTesting: true,
            systemAudioPermissionProvider: .constant(cause: .authorized),
            recoveryScheduler: CaptureLifecycleManager.liveRecoveryScheduler,
            systemAudioCaptureManager: sysAudio,
            pauseForProtectedVideo: false
        )
        // FakeCaptureSegment defaults hasSystemAudioCallbackAttached == false, simulating a
        // rotation where SegmentWriter failed inside startSystemAudio() while sysAudio stayed running.
        manager.seedRecordingForTesting(
            currentSegment: FakeCaptureSegment(outputDirectory: root.appendingPathComponent("120000.incomplete")),
            sources: CaptureSources([.microphone])
        )
        manager.setSessionSourcesForTesting(CaptureSources([.microphone, .systemAudio]))

        manager.reconcileAudioSources()
        #expect(!manager.activeSources.contains(.systemAudio))

        await sysAudio.stop()
    }

    @Test func setupTurnOnMicrophoneSkipsSystemAudioPromptWhenAudioDisabledDuringMicPrompt() async throws {
        let root = try makeTempDirectory("setup-skip-sysaudio-if-disabled")
        defer { try? FileManager.default.removeItem(at: root) }

        let micGate = OneShotContinuationGate()
        let micStarted = LockedCounter()
        let sysAudioCalls = LockedCounter()
        let setupModel = SetupModel(
            enabled: true,
            mailboxDirectory: root,
            requestMicrophone: {
                micStarted.increment()
                await micGate.wait()
            },
            requestSystemAudio: {
                sysAudioCalls.increment()
            }
        )
        let state = AppState.forLoginItemTest(
            config: AppConfig(isScreenCaptureEnabled: false, isMicrophoneCaptureEnabled: false),
            loginService: FakeLoginItemService(watchdogStatus: .notRegistered, mainAppStatus: .notRegistered),
            captureStartOperation: { _, _, _ in .committed },
            setupModel: setupModel
        )
        state.configSaver = { _ in }
        setupModel.attach(state)

        let task = setupModel.turnOnMicrophone()
        await micStarted.waitUntilCount(1)

        // Owner turns Audio OFF (e.g. taps "not now") while the macOS Microphone dialog is open.
        var updated = state.config
        updated.isMicrophoneCaptureEnabled = false
        state.updateConfig(updated)
        #expect(!state.config.selectedSources.contains(.systemAudio))

        micGate.release()
        await task.value
        #expect(sysAudioCalls.count == 0)
    }

    @Test func livenessTickRearmsRunningWedgedSystemAudioTapWithoutPromotingActiveSources() async throws {
        let root = try makeTempDirectory("liveness-rearm-wedged-running-tap")
        defer { try? FileManager.default.removeItem(at: root) }

        let initialFailTap = FakeSystemAudioTap(startError: CoreAudioTapError.createTapFailed(-1))
        let retryFailTap1 = FakeSystemAudioTap(startError: CoreAudioTapError.createTapFailed(-2))
        let retryFailTap2 = FakeSystemAudioTap(startError: CoreAudioTapError.createTapFailed(-3))
        let wedgedRunningTap = FakeSystemAudioTap()
        let healthyRearmedTap = FakeSystemAudioTap()
        let factory = FakeSystemAudioTapFactory([
            initialFailTap,
            retryFailTap1,
            retryFailTap2,
            wedgedRunningTap,
            healthyRearmedTap,
        ])
        let sysAudio = SystemAudioCaptureManager(
            permissionProvider: .constant(cause: .authorized),
            tapFactory: factory.factory,
            restartListenerFactory: { _ in {} }
        )
        sysAudio._restartParkHookForTesting = {}

        let mic = AudioInputDevice(id: 0, name: "Built-in Mic", uid: "builtin-mic", manufacturer: nil, sampleRate: 48_000, transportType: .builtin)
        let manager = CaptureManager(
            storageManager: StorageManager(baseDirectory: root),
            segmentFactory: { dir, prefix, _, _ in
                SegmentWriter(
                    outputDirectory: dir,
                    timePrefix: prefix,
                    audioManagerFactory: { _, _, _, _ in FakeAudioManager() }
                )
            },
            allowsEmptyDisplayConfigurationForTesting: true,
            microphoneDevices: { [mic] },
            systemAudioPermissionProvider: .constant(cause: .authorized),
            recoveryScheduler: CaptureLifecycleManager.liveRecoveryScheduler,
            systemAudioCaptureManager: sysAudio,
            pauseForProtectedVideo: false
        )

        let outcome = await manager.enqueueTransition(.start(
            reason: .user,
            sources: CaptureSources([.microphone, .systemAudio]),
            disabledMicUIDs: [],
            enabledMicUIDs: []
        ))
        guard case .committed = outcome else {
            Issue.record("Expected committed start, got \(outcome)")
            return
        }
        #expect(manager.activeSources == CaptureSources([.microphone]))

        // Exhaust the 3 health-check rebuild attempts, ending on wedgedRunningTap (isRunning == true,
        // no audio delivered so unresolvedInterruption != nil -> needsRearm == true).
        await sysAudio._performHealthCheckForTesting()
        #expect(factory.createdTaps.count == 4)
        #expect(sysAudio.isRunning)
        #expect(sysAudio.needsRearm)

        // Liveness tick MUST rearm the running-but-wedged tap instead of masking needsRearm behind isRunning,
        // and MUST NOT promote .systemAudio into activeSources while needsRearm is true.
        manager.handleLivenessTick()
        #expect(!manager.activeSources.contains(.systemAudio))
        try await withTimeout(seconds: 2) {
            while await MainActor.run(body: { factory.createdTaps.count < 5 || !sysAudio.isRunning }) {
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        #expect(factory.createdTaps.count == 5)

        // Once the rearmed tap actually delivers audio, unresolvedInterruption clears and the next
        // liveness tick promotes .systemAudio into activeSources.
        let sample = try makeNonSilentAudioSampleBuffer(seconds: 0.02)
        healthyRearmedTap.onSampleBuffer?(sample)
        try await withTimeout(seconds: 2) {
            while await MainActor.run(body: { sysAudio.needsRearm || sysAudio.hasUnresolvedInterruption }) {
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        manager.handleLivenessTick()
        #expect(manager.activeSources.contains(.systemAudio))

        _ = await manager.enqueueTransition(.stop(reason: .user))
    }

    @Test func rotationWhileSystemAudioNeedsRearmDoesNotPromoteActiveSourcesAndPreservesCallback() async throws {
        let root = try makeTempDirectory("rotate-while-needs-rearm")
        defer { try? FileManager.default.removeItem(at: root) }

        // 1. Multi-source [.microphone, .systemAudio]: rotating while tap is running-but-wedged
        // (needsRearm == true) must NOT claim .systemAudio in activeSources.
        let wedgedTap = FakeSystemAudioTap()
        let factory = FakeSystemAudioTapFactory([
            FakeSystemAudioTap(startError: CoreAudioTapError.createTapFailed(-1)),
            FakeSystemAudioTap(startError: CoreAudioTapError.createTapFailed(-2)),
            FakeSystemAudioTap(startError: CoreAudioTapError.createTapFailed(-3)),
            wedgedTap,
        ])
        let sysAudio = SystemAudioCaptureManager(
            permissionProvider: .constant(cause: .authorized),
            tapFactory: factory.factory,
            restartListenerFactory: { _ in {} }
        )
        sysAudio._restartParkHookForTesting = {}

        let mic = AudioInputDevice(id: 0, name: "Built-in Mic", uid: "builtin-mic", manufacturer: nil, sampleRate: 48_000, transportType: .builtin)
        let manager = CaptureManager(
            storageManager: StorageManager(baseDirectory: root),
            segmentFactory: { dir, prefix, _, _ in
                SegmentWriter(
                    outputDirectory: dir,
                    timePrefix: prefix,
                    audioManagerFactory: { _, _, _, _ in FakeAudioManager() }
                )
            },
            allowsEmptyDisplayConfigurationForTesting: true,
            microphoneDevices: { [mic] },
            systemAudioPermissionProvider: .constant(cause: .authorized),
            recoveryScheduler: CaptureLifecycleManager.liveRecoveryScheduler,
            systemAudioCaptureManager: sysAudio,
            pauseForProtectedVideo: false
        )

        let startOutcome = await manager.enqueueTransition(.start(
            reason: .user,
            sources: CaptureSources([.microphone, .systemAudio]),
            disabledMicUIDs: [],
            enabledMicUIDs: []
        ))
        guard case .committed = startOutcome else {
            Issue.record("Expected committed start, got \(startOutcome)")
            return
        }
        await sysAudio._performHealthCheckForTesting()
        #expect(sysAudio.isRunning)
        #expect(sysAudio.needsRearm)

        let rotateOutcome = await manager.enqueueTransition(.rotate(reason: .boundary))
        guard case .committed = rotateOutcome else {
            Issue.record("Expected committed rotation, got \(rotateOutcome)")
            return
        }
        #expect(manager.activeSources == CaptureSources([.microphone]))
        #expect(manager.sessionSources == CaptureSources([.microphone, .systemAudio]))
        #expect(sysAudio.onAudioBuffer != nil)
        _ = await manager.enqueueTransition(.stop(reason: .user))

        // 2. System-audio-only [.systemAudio] session rotating while needsRearm == true stays
        // admitted without falsely reporting .systemAudio in activeSources.
        let soloInitialTap = FakeSystemAudioTap()
        let soloWedgedTap = FakeSystemAudioTap()
        let soloFactory = FakeSystemAudioTapFactory([
            soloInitialTap,
            FakeSystemAudioTap(startError: CoreAudioTapError.createTapFailed(-1)),
            FakeSystemAudioTap(startError: CoreAudioTapError.createTapFailed(-2)),
            soloWedgedTap,
        ])
        let soloSysAudio = SystemAudioCaptureManager(
            permissionProvider: .constant(cause: .authorized),
            tapFactory: soloFactory.factory,
            restartListenerFactory: { _ in {} }
        )
        soloSysAudio._restartParkHookForTesting = {}

        let soloManager = CaptureManager(
            storageManager: StorageManager(baseDirectory: root.appendingPathComponent("solo")),
            segmentFactory: { dir, prefix, _, _ in
                SegmentWriter(
                    outputDirectory: dir,
                    timePrefix: prefix,
                    audioManagerFactory: { _, _, _, _ in FakeAudioManager() }
                )
            },
            allowsEmptyDisplayConfigurationForTesting: true,
            systemAudioPermissionProvider: .constant(cause: .authorized),
            recoveryScheduler: CaptureLifecycleManager.liveRecoveryScheduler,
            systemAudioCaptureManager: soloSysAudio,
            pauseForProtectedVideo: false
        )
        let soloStart = await soloManager.enqueueTransition(.start(
            reason: .user,
            sources: CaptureSources([.systemAudio]),
            disabledMicUIDs: [],
            enabledMicUIDs: []
        ))
        guard case .committed = soloStart else {
            Issue.record("Expected committed solo start, got \(soloStart)")
            return
        }
        #expect(soloManager.activeSources == CaptureSources([.systemAudio]))

        // Trigger a mid-session stream error that spends 3 attempts ending in a wedged running tap.
        soloInitialTap.onError?(CoreAudioTapError.startDeviceFailed(-1))
        try await withTimeout(seconds: 2) {
            while await MainActor.run(body: { !soloSysAudio.needsRearm }) {
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        #expect(soloSysAudio.isRunning)
        #expect(soloSysAudio.needsRearm)

        let soloRotate = await soloManager.enqueueTransition(.rotate(reason: .boundary))
        guard case .committed = soloRotate else {
            Issue.record("Expected committed solo rotation during recovery, got \(soloRotate)")
            return
        }
        #expect(soloManager.state.isRecording)
        #expect(soloManager.activeSources.isEmpty)
        #expect(soloManager.sessionSources == CaptureSources([.systemAudio]))
        #expect(soloSysAudio.onAudioBuffer != nil)
        _ = await soloManager.enqueueTransition(.stop(reason: .user))
    }

    @Test func ioProcBlockAndTCCRequestBlockExecuteOffMainThreadUnderSwift6WithoutTrapping() async throws {
        // 1. Swift 6 SE-0423 runtime test for SystemAudioTCCBridge.invokeRequest:
        // invoke the @convention(block) callback from a background DispatchQueue.global() thread.
        let granted = await SystemAudioTCCBridge.invokeRequest(using: .init { _, _, completion in
            DispatchQueue.global(qos: .userInitiated).async {
                completion(1)
            }
        })
        #expect(granted)

        let denied = await SystemAudioTCCBridge.invokeRequest(using: .init { _, _, completion in
            DispatchQueue.global(qos: .userInitiated).async {
                completion(0)
            }
        })
        #expect(!denied)

        // 2. Swift 6 SE-0423 runtime test for CoreAudioProcessTapTransport.makeIOProcBlock:
        // construct the IOProc block from @MainActor, then invoke it on a background thread
        // (simulating Core Audio's RT HAL IO thread) with a 48 kHz mono packed (flags 0x9) buffer.
        let asbd = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
            mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0
        )
        let sampleQueue = DispatchQueue(label: "test.coreaudio.offmain.samples")
        let converter = CoreAudioTapSampleConverter()
        let tapStopped = OSAllocatedUnfairLock(initialState: false)
        let budget = AudioMediaBudget()
        let received = LockedCounter()
        let errors = LockedCounter()

        let ioBlock = CoreAudioProcessTapTransport.makeIOProcBlock(
            capturedASBD: asbd,
            expectedTapBufferCount: 1,
            sampleQueue: sampleQueue,
            sampleConverter: converter,
            tapStopped: tapStopped,
            mediaBudget: budget,
            onSampleBuffer: { _ in received.increment() },
            onError: { _ in errors.increment() }
        )

        struct SendableIOBlock: @unchecked Sendable {
            let block: AudioDeviceIOBlock
        }
        let sendableBlock = SendableIOBlock(block: ioBlock)

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInteractive).async {
                var samples = [Float](repeating: 0.25, count: 480)
                let byteCount = UInt32(samples.count * MemoryLayout<Float>.size)
                var now = AudioTimeStamp()
                now.mHostTime = mach_absolute_time()
                now.mFlags = .hostTimeValid
                var inputTime = AudioTimeStamp()
                inputTime.mHostTime = now.mHostTime
                inputTime.mSampleTime = 0
                inputTime.mFlags = [.hostTimeValid, .sampleTimeValid]
                var outputTime = AudioTimeStamp()
                var outputList = AudioBufferList(mNumberBuffers: 0, mBuffers: AudioBuffer())

                samples.withUnsafeMutableBytes { raw in
                    var inputList = AudioBufferList(
                        mNumberBuffers: 1,
                        mBuffers: AudioBuffer(
                            mNumberChannels: 1,
                            mDataByteSize: byteCount,
                            mData: raw.baseAddress
                        )
                    )
                    let block = sendableBlock.block
                    withUnsafePointer(to: &now) { nowPtr in
                        withUnsafePointer(to: &inputList) { inDataPtr in
                            withUnsafePointer(to: &inputTime) { inTimePtr in
                                withUnsafeMutablePointer(to: &outputList) { outDataPtr in
                                    withUnsafePointer(to: &outputTime) { outTimePtr in
                                        block(nowPtr, inDataPtr, inTimePtr, outDataPtr, outTimePtr)
                                    }
                                }
                            }
                        }
                    }
                }
                sampleQueue.async {
                    continuation.resume()
                }
            }
        }
        #expect(received.count == 1)
        #expect(errors.count == 0)
    }

    @Test func rotationPermissionRevocationPropagatesCleanlyAndNeverMarksScreenDenied() async throws {
        let root = try makeTempDirectory("rotation-permission-revocation")
        defer { try? FileManager.default.removeItem(at: root) }

        // 1. Multi-source [.microphone, .systemAudio] where prior transient failure left
        // sessionRequested == true && transport == nil, and next segment rotation hits
        // permissionDenied inside restartStream(): must clear callback, set systemAudioPermissionDenied,
        // remove .systemAudio from sessionSources, and keep .microphone recording.
        let multiFactory = FakeSystemAudioTapFactory([
            FakeSystemAudioTap(startError: CoreAudioTapError.createTapFailed(-1)),
            FakeSystemAudioTap(startError: CoreAudioTapError.permissionDenied),
        ])
        let multiSysAudio = SystemAudioCaptureManager(
            permissionProvider: .constant(cause: .authorized),
            tapFactory: multiFactory.factory,
            restartListenerFactory: { _ in {} }
        )
        multiSysAudio._restartParkHookForTesting = {}

        let mic = AudioInputDevice(id: 0, name: "Built-in Mic", uid: "builtin-mic", manufacturer: nil, sampleRate: 48_000, transportType: .builtin)
        let multiManager = CaptureManager(
            storageManager: StorageManager(baseDirectory: root.appendingPathComponent("multi")),
            segmentFactory: { dir, prefix, _, _ in
                SegmentWriter(
                    outputDirectory: dir,
                    timePrefix: prefix,
                    audioManagerFactory: { _, _, _, _ in FakeAudioManager() }
                )
            },
            allowsEmptyDisplayConfigurationForTesting: true,
            microphoneDevices: { [mic] },
            systemAudioPermissionProvider: .constant(cause: .authorized),
            recoveryScheduler: CaptureLifecycleManager.liveRecoveryScheduler,
            systemAudioCaptureManager: multiSysAudio,
            pauseForProtectedVideo: false
        )
        let multiStart = await multiManager.enqueueTransition(.start(
            reason: .user,
            sources: CaptureSources([.microphone, .systemAudio]),
            disabledMicUIDs: [],
            enabledMicUIDs: []
        ))
        guard case .committed = multiStart else {
            Issue.record("Expected committed multi start, got \(multiStart)")
            return
        }
        #expect(multiManager.activeSources == CaptureSources([.microphone]))
        #expect(multiManager.sessionSources == CaptureSources([.microphone, .systemAudio]))

        let multiRotate = await multiManager.enqueueTransition(.rotate(reason: .boundary))
        guard case .committed = multiRotate else {
            Issue.record("Expected committed multi rotation, got \(multiRotate)")
            return
        }
        #expect(multiSysAudio.hasPermissionDenial)
        #expect(multiSysAudio.onAudioBuffer == nil)
        #expect(multiManager.activeSources == CaptureSources([.microphone]))
        #expect(multiManager.sessionSources == CaptureSources([.microphone]))
        _ = await multiManager.enqueueTransition(.stop(reason: .user))

        // 2. [.systemAudio]-only SegmentWriter rotation hitting permissionDenied inside restartStream()
        // must throw CoreAudioTapError.permissionDenied (isPermissionError == true), NOT failedToCreateAudioOutput.
        let soloFactory = FakeSystemAudioTapFactory([
            FakeSystemAudioTap(startError: CoreAudioTapError.createTapFailed(-1)),
            FakeSystemAudioTap(startError: CoreAudioTapError.permissionDenied),
        ])
        let soloSysAudio = SystemAudioCaptureManager(
            permissionProvider: .constant(cause: .authorized),
            tapFactory: soloFactory.factory,
            restartListenerFactory: { _ in {} }
        )
        soloSysAudio._restartParkHookForTesting = {}
        // Seed sessionRequested == true && transport == nil via a first failing start.
        do {
            try await soloSysAudio.start()
            Issue.record("Expected first start to fail transiently")
        } catch {}
        #expect(!soloSysAudio.isRunning)
        #expect(soloSysAudio.hasUnresolvedInterruption)

        let soloDir = root.appendingPathComponent("solo-rotate")
        try FileManager.default.createDirectory(at: soloDir, withIntermediateDirectories: true)
        let soloWriter = SegmentWriter(
            outputDirectory: soloDir,
            timePrefix: "120500",
            audioManagerFactory: { _, _, _, _ in FakeAudioManager() }
        )
        do {
            _ = try await soloWriter.start(
                sources: [.systemAudio],
                displayInfos: [],
                mics: [],
                systemAudioCaptureManager: soloSysAudio
            )
            Issue.record("Expected CoreAudioTapError.permissionDenied on solo rotation")
        } catch {
            #expect(isPermissionError(error))
            #expect(permissionDeniedSources(for: error) == .systemAudio)
        }
        #expect(soloWriter.systemAudioPermissionDenied)
        #expect(!soloWriter.hasSystemAudioCallbackAttached)
        #expect(soloSysAudio.onAudioBuffer == nil)

        // 3. Mixed [.screen, .systemAudio] start failure carrying permissionDeniedSources == .systemAudio
        // must refresh system audio authorization WITHOUT falsely flipping screenRecordingGranted to false.
        let cause = OSAllocatedUnfairLock(initialState: SystemAudioAuthorizationCause.authorized)
        let sysProvider = SystemAudioPermissionProvider(
            readAuthorization: { cause.withLock { $0 } },
            requestAuthorization: { false },
            hasPrompted: { true },
            markPrompted: {}
        )
        let mixedManager = CaptureManager(
            storageManager: StorageManager(baseDirectory: root.appendingPathComponent("mixed")),
            allowsEmptyDisplayConfigurationForTesting: true,
            systemAudioPermissionProvider: sysProvider,
            systemAudioTapFactory: FakeSystemAudioTapFactory().factory
        )
        let coordinator = CaptureCoordinator(
            captureManager: mixedManager,
            pauseManager: PauseManager(),
            audioDeviceMonitor: AudioDeviceMonitor(startListening: false),
            isTerminating: { false },
            configProvider: { (sources: [.screen, .systemAudio], disabled: [], enabled: []) },
            bannerSink: { _ in },
            startOperation: { _, _, _ in
                cause.withLock { $0 = .denied }
                return .threw(TransitionFailure(
                    message: "System audio permission denied",
                    isPermissionError: true,
                    permissionDeniedSources: .systemAudio
                ))
            },
            screenPermissionProvider: ScreenRecordingPermissionProvider(
                hasPrompted: { true }, preflight: { true }, checkScreenRecording: { true }, resetPromptedFlag: {}
            ),
            systemAudioPermissionProvider: sysProvider,
            permissionPollScheduler: PermissionPollTestScheduler().scheduler,
            permissionDefaults: IsolatedUserDefaults().defaults
        )
        coordinator.publishScreenRecordingPermission(.granted)
        _ = coordinator.refreshSystemAudioAuthorization(notifyChange: false)
        #expect(coordinator.screenRecordingGranted)
        #expect(coordinator.systemAudioGranted)

        await coordinator.startRecording(reason: .user)
        #expect(coordinator.screenRecordingGranted)
        #expect(!coordinator.systemAudioGranted)
    }

    @Test func sampleConverterReanchorsAcrossClockDriftAndSegmentBoundariesWithoutAdmissionTerminal() async throws {
        let root = try makeTempDirectory("converter-drift-reanchor")
        defer { try? FileManager.default.removeItem(at: root) }

        let asbd = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
            mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0
        )
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        func ticks(forSeconds seconds: Double) -> UInt64 {
            UInt64((seconds * 1_000_000_000.0 * Double(timebase.denom) / Double(timebase.numer)).rounded())
        }

        let framesPerBlock = 480 // 10 ms at 48 kHz
        let toneSamples = (0..<framesPerBlock).map { f -> Float in
            Float(sin(2.0 * Double.pi * 440.0 * Double(f) / 48_000.0)) * 0.4
        }
        let toneData = toneSamples.withUnsafeBytes { Data($0) }

        // 1. Slow audio crystal: hostTime advances 20 ms per 10 ms audio block across 150 blocks
        // (3.0 s host time vs 1.5 s audio sample time = 1.5 s cumulative lag, which would trip
        // SingleTrackAudioWriter's `-1.0 s` admissionTerminal guard without re-anchoring).
        let slowConverter = CoreAudioTapSampleConverter()
        let hostStart = mach_absolute_time()
        let seg1Origin = CMClockMakeHostTimeFromSystemUnits(hostStart)
        let seg1URL = root.appendingPathComponent("120000_seg1_audio_system.m4a")
        let writer1 = try SingleTrackAudioWriter(url: seg1URL, trackType: .systemAudio, segmentStartTime: seg1Origin)

        var lastPTS: CMTime?
        for block in 0..<120 {
            let blockHost = hostStart + ticks(forSeconds: Double(block) * 0.020)
            let sb = try #require(try slowConverter.convert(
                channelBuffers: [toneData],
                frameCount: framesPerBlock,
                sourceASBD: asbd,
                hostTime: blockHost,
                sampleTime: Int64(block * framesPerBlock)
            ))
            let pts = CMSampleBufferGetPresentationTimeStamp(sb)
            if let prev = lastPTS {
                #expect(CMTimeCompare(pts, prev) > 0)
            }
            lastPTS = pts
            let hostCM = CMClockMakeHostTimeFromSystemUnits(blockHost)
            #expect(abs(CMTimeSubtract(pts, hostCM).seconds) <= CoreAudioTapSampleConverter.maxBackwardDriftSeconds + 0.015)
            let receipt = try #require(writer1.enqueueAudio(sb))
            if block % 32 == 31 {
                await receipt.signal.wait()
            }
        }
        let seg1Resolved = await writer1.finish()
        #expect(seg1Resolved.hasAudio)
        #expect(writer1.statisticsSnapshot.droppedFrames == 0)

        // Segment 2 starts at the current host clock (after 1.2 s cumulative slow skew):
        // even without calling reset(), pts stays bounded within 50 ms so admissionTerminal never fires.
        let seg2StartHost = hostStart + ticks(forSeconds: 120.0 * 0.020)
        let seg2Origin = CMClockMakeHostTimeFromSystemUnits(seg2StartHost)
        let seg2URL = root.appendingPathComponent("120500_seg2_audio_system.m4a")
        let writer2 = try SingleTrackAudioWriter(url: seg2URL, trackType: .systemAudio, segmentStartTime: seg2Origin)
        var seg2Enqueued = 0
        for block in 120..<150 {
            let blockHost = hostStart + ticks(forSeconds: Double(block) * 0.020)
            let sb = try #require(try slowConverter.convert(
                channelBuffers: [toneData],
                frameCount: framesPerBlock,
                sourceASBD: asbd,
                hostTime: blockHost,
                sampleTime: Int64(block * framesPerBlock)
            ))
            let pts = CMSampleBufferGetPresentationTimeStamp(sb)
            #expect(CMTimeSubtract(pts, seg2Origin).seconds >= -0.1)
            if writer2.enqueueAudio(sb) != nil {
                seg2Enqueued += 1
            }
        }
        let seg2Resolved = await writer2.finish()
        #expect(seg2Enqueued >= 20)
        #expect(seg2Resolved.hasAudio)
        #expect(writer2.statisticsSnapshot.droppedFrames == 0)
        #expect(writer2.statisticsSnapshot.failures.isEmpty)

        // 2. Fast audio crystal + boundary reset(): segment 2 re-anchors cleanly onto host clock
        // with zero growing leading offset.
        let fastConverter = CoreAudioTapSampleConverter()
        let fastStart = mach_absolute_time()
        for block in 0..<200 {
            let blockHost = fastStart + ticks(forSeconds: Double(block) * 0.009)
            _ = try fastConverter.convert(
                channelBuffers: [toneData],
                frameCount: framesPerBlock,
                sourceASBD: asbd,
                hostTime: blockHost,
                sampleTime: Int64(block * framesPerBlock)
            )
        }
        fastConverter.reset()
        let postBoundaryHost = fastStart + ticks(forSeconds: 200.0 * 0.009)
        let postBoundarySB = try #require(try fastConverter.convert(
            channelBuffers: [toneData],
            frameCount: framesPerBlock,
            sourceASBD: asbd,
            hostTime: postBoundaryHost,
            sampleTime: Int64(200 * framesPerBlock)
        ))
        let postBoundaryPTS = CMSampleBufferGetPresentationTimeStamp(postBoundarySB)
        let postBoundaryCM = CMClockMakeHostTimeFromSystemUnits(postBoundaryHost)
        #expect(abs(CMTimeSubtract(postBoundaryPTS, postBoundaryCM).seconds) < 0.001)
    }

    @Test func systemAudioOnlyRotationDuringCallbackAbsenceRebuildStaysRecording() async throws {
        let root = try makeTempDirectory("sysaudio-only-rotate-during-empty-rebuild")
        defer { try? FileManager.default.removeItem(at: root) }

        let initialTap = FakeSystemAudioTap()
        let rebuiltTap = FakeSystemAudioTap()
        let factory = FakeSystemAudioTapFactory([initialTap, rebuiltTap])
        let sysAudio = SystemAudioCaptureManager(
            permissionProvider: .constant(cause: .authorized),
            tapFactory: factory.factory,
            restartListenerFactory: { _ in {} }
        )
        let rebuildParked = LockedCounter()
        let rebuildGate = OneShotContinuationGate()
        defer { rebuildGate.release() }
        sysAudio._restartParkHookForTesting = {
            rebuildParked.increment()
            await rebuildGate.wait()
        }

        let manager = CaptureManager(
            storageManager: StorageManager(baseDirectory: root),
            segmentFactory: { dir, prefix, _, _ in
                SegmentWriter(
                    outputDirectory: dir,
                    timePrefix: prefix,
                    audioManagerFactory: { _, _, _, _ in FakeAudioManager() }
                )
            },
            allowsEmptyDisplayConfigurationForTesting: true,
            systemAudioPermissionProvider: .constant(cause: .authorized),
            recoveryScheduler: CaptureLifecycleManager.liveRecoveryScheduler,
            systemAudioCaptureManager: sysAudio,
            pauseForProtectedVideo: false
        )

        let startOutcome = await manager.enqueueTransition(.start(
            reason: .user,
            sources: CaptureSources([.systemAudio]),
            disabledMicUIDs: [],
            enabledMicUIDs: []
        ))
        guard case .committed = startOutcome else {
            Issue.record("Expected committed solo start, got \(startOutcome)")
            return
        }
        #expect(manager.activeSources == CaptureSources([.systemAudio]))

        // Trigger callback-absence rebuild (2 empty health checks): isRecoveringTransport == true
        // while hasUnresolvedInterruption == false and transport == nil.
        await sysAudio._performHealthCheckForTesting()
        let secondCheck = Task { @MainActor in
            await sysAudio._performHealthCheckForTesting()
        }
        await rebuildParked.waitUntilCount(1)
        #expect(sysAudio.isRecoveringTransport)
        #expect(!sysAudio.hasUnresolvedInterruption)
        #expect(!sysAudio.isRunning)

        // Segment rotation during the in-flight callback-absence rebuild MUST stay .recording
        // (not throw failedToCreateAudioOutput / noSourcesAvailable into .error) without falsely
        // claiming .systemAudio is active yet.
        let rotateOutcome = await manager.enqueueTransition(.rotate(reason: .boundary))
        guard case .committed = rotateOutcome else {
            Issue.record("Expected committed solo rotation during callback-absence rebuild, got \(rotateOutcome)")
            return
        }
        #expect(manager.state.isRecording)
        #expect(manager.activeSources.isEmpty)
        #expect(manager.sessionSources == CaptureSources([.systemAudio]))

        // Release the rebuild and confirm liveness promotes .systemAudio back into activeSources.
        rebuildGate.release()
        await secondCheck.value
        #expect(sysAudio.isRunning)
        #expect(!sysAudio.isRecoveringTransport)
        manager.handleLivenessTick()
        #expect(manager.activeSources == CaptureSources([.systemAudio]))

        _ = await manager.enqueueTransition(.stop(reason: .user))
    }

    @Test func systemAudioAuthorizationChangedReconcilesGrantWhileIdleAndIgnoresRevocationWhileIdle() async throws {
        // 1. Live grant while idle (false -> true) starts capture via AppState.refreshSystemAudioAuthorization().
        let grantCause = OSAllocatedUnfairLock(initialState: SystemAudioAuthorizationCause.denied)
        let grantStarts = LockedArray<CaptureSources>([])
        let grantState = AppState.forLoginItemTest(
            config: AppConfig(isScreenCaptureEnabled: false, isMicrophoneCaptureEnabled: true, isSystemAudioCaptureEnabled: true),
            loginService: FakeLoginItemService(watchdogStatus: .notRegistered, mainAppStatus: .notRegistered),
            systemAudioPermissionProvider: SystemAudioPermissionProvider(
                readAuthorization: { grantCause.withLock { $0 } },
                requestAuthorization: { false },
                hasPrompted: { true },
                markPrompted: {}
            ),
            captureStartOperation: { _, sources, _ in
                grantStarts.append(sources)
                return .committed
            }
        )
        grantState.configSaver = { _ in }
        grantState.initialPermissionCheckComplete = true
        grantState.microphoneAuthorizationCause = .authorized
        #expect(!grantState.isRecording)
        #expect(!grantState.systemAudioGranted)

        grantCause.withLock { $0 = .authorized }
        _ = grantState.refreshSystemAudioAuthorization()
        try await withTimeout(seconds: 2) {
            while grantStarts.all.isEmpty {
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        #expect(grantState.systemAudioGranted)
        #expect(grantStarts.all == [[.microphone, .systemAudio]])

        // 2. Revocation while idle (true -> false) MUST be a no-op (never starts recording).
        let revokeCause = OSAllocatedUnfairLock(initialState: SystemAudioAuthorizationCause.authorized)
        let revokeStarts = LockedArray<CaptureSources>([])
        let revokeState = AppState.forLoginItemTest(
            config: AppConfig(isScreenCaptureEnabled: false, isMicrophoneCaptureEnabled: true, isSystemAudioCaptureEnabled: true),
            loginService: FakeLoginItemService(watchdogStatus: .notRegistered, mainAppStatus: .notRegistered),
            systemAudioPermissionProvider: SystemAudioPermissionProvider(
                readAuthorization: { revokeCause.withLock { $0 } },
                requestAuthorization: { false },
                hasPrompted: { true },
                markPrompted: {}
            ),
            captureStartOperation: { _, sources, _ in
                revokeStarts.append(sources)
                return .committed
            }
        )
        revokeState.configSaver = { _ in }
        revokeState.initialPermissionCheckComplete = true
        revokeState.microphoneAuthorizationCause = .authorized
        #expect(!revokeState.isRecording)
        #expect(revokeState.systemAudioGranted)

        revokeCause.withLock { $0 = .denied }
        _ = revokeState.refreshSystemAudioAuthorization()
        try await Task.sleep(for: .milliseconds(40))
        #expect(!revokeState.systemAudioGranted)
        #expect(revokeStarts.all.isEmpty)
    }

    @Test func rotationHandoffReanchorsFastAndSlowCrystalSkewAcrossWritersWithZeroTimelineFailures() async throws {
        let root = try makeTempDirectory("rotation-handoff-skew-seam")
        defer { try? FileManager.default.removeItem(at: root) }

        let asbd = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
            mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0
        )
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        func ticks(forSeconds seconds: Double) -> UInt64 {
            UInt64((seconds * 1_000_000_000.0 * Double(timebase.denom) / Double(timebase.numer)).rounded())
        }

        let framesPerBlock = 480 // 10 ms at 48 kHz
        let toneSamples = (0..<framesPerBlock).map { f -> Float in
            Float(sin(2.0 * Double.pi * 440.0 * Double(f) / 48_000.0)) * 0.4
        }
        let toneData = toneSamples.withUnsafeBytes { Data($0) }

        // 1. Fast crystal seam: 40 blocks at 9.25 ms hostTime per 10 ms audio (+30 ms lead by cutoff),
        // with inInputTime.mHostTime lagging cutoff by 12 ms at rotation.
        // Re-anchoring must NOT jump backward into writer1 (zero "timeline" failures) and MUST snap
        // writer2's first buffer back to cutoff instead of carrying the +30 ms lead forward.
        let fastConverter = CoreAudioTapSampleConverter()
        let fastHostStart = mach_absolute_time()
        let fastSeg1Origin = CMClockMakeHostTimeFromSystemUnits(fastHostStart)
        let fastWriter1 = try SingleTrackAudioWriter(
            url: root.appendingPathComponent("fast_seg1_audio_system.m4a"),
            trackType: .systemAudio,
            segmentStartTime: fastSeg1Origin
        )
        for block in 0..<40 {
            let blockHost = fastHostStart + ticks(forSeconds: Double(block) * 0.00925)
            let sb = try #require(try fastConverter.convert(
                channelBuffers: [toneData],
                frameCount: framesPerBlock,
                sourceASBD: asbd,
                hostTime: blockHost,
                sampleTime: Int64(block * framesPerBlock)
            ))
            let receipt = try #require(fastWriter1.enqueueAudio(sb))
            if block == 39 { await receipt.signal.wait() }
        }

        // Wall-clock cutoff is ~12 ms ahead of the next HAL buffer's mHostTime (block 40 host = 0.370 s;
        // cutoff = 0.382 s; fastConverter's candidatePTS = 0.400 s > cutoff).
        let fastCutoff = CMClockMakeHostTimeFromSystemUnits(fastHostStart + ticks(forSeconds: 0.382))
        let fastHandoff = AudioRotationHandoff()
        fastHandoff.setCutoff(fastCutoff)
        let fastStream = try #require(fastHandoff.stream(for: AudioTrackType.systemSourceID))
        fastStream.setPredecessor(cutoff: fastCutoff, sample: { _ = fastWriter1.enqueueAudio($0) })
        fastConverter.reanchor(after: fastCutoff, unless: { fastStream.hasPostCutoffAudio })

        var fastPostCutoffFirstPTS: CMTime?
        for block in 40..<50 {
            let blockHost = fastHostStart + ticks(forSeconds: Double(block) * 0.00925)
            let sb = try #require(try fastConverter.convert(
                channelBuffers: [toneData],
                frameCount: framesPerBlock,
                sourceASBD: asbd,
                hostTime: blockHost,
                sampleTime: Int64(block * framesPerBlock)
            ))
            if fastPostCutoffFirstPTS == nil {
                fastPostCutoffFirstPTS = CMSampleBufferGetPresentationTimeStamp(sb)
            }
            fastStream.receive(sample: sb)
        }
        let fastSeg1Resolved = await fastWriter1.finish(captureCutoff: fastCutoff)
        #expect(fastSeg1Resolved.hasAudio)
        #expect(fastWriter1.statisticsSnapshot.droppedFrames == 0)
        #expect(fastWriter1.statisticsSnapshot.failures.isEmpty)

        // Post-cutoff buffer snapped cleanly to fastCutoff (zero +18 ms fast-crystal carry-over).
        let firstFastPTS = try #require(fastPostCutoffFirstPTS)
        #expect(abs(CMTimeSubtract(firstFastPTS, fastCutoff).seconds) < 0.002)

        let fastWriter2 = try SingleTrackAudioWriter(
            url: root.appendingPathComponent("fast_seg2_audio_system.m4a"),
            trackType: .systemAudio,
            segmentStartTime: fastCutoff
        )
        let droppedFastHandoff = fastStream.attach(sample: { _ = fastWriter2.enqueueAudio($0) })
        #expect(droppedFastHandoff == 0)
        for block in 50..<65 {
            let blockHost = fastHostStart + ticks(forSeconds: Double(block) * 0.00925)
            let sb = try #require(try fastConverter.convert(
                channelBuffers: [toneData],
                frameCount: framesPerBlock,
                sourceASBD: asbd,
                hostTime: blockHost,
                sampleTime: Int64(block * framesPerBlock)
            ))
            fastStream.receive(sample: sb)
        }
        let fastSeg2Resolved = await fastWriter2.finish()
        #expect(fastSeg2Resolved.hasAudio)
        #expect(fastWriter2.statisticsSnapshot.droppedFrames == 0)
        #expect(fastWriter2.statisticsSnapshot.failures.isEmpty)

        // 2. Slow crystal seam: 40 blocks at 10.75 ms hostTime per 10 ms audio (-30 ms lag by cutoff,
        // below the 50 ms forward clamp). Buffers straddling cutoff must route continuously into writer1
        // and writer2 with zero dropped frames and zero failures.
        let slowConverter = CoreAudioTapSampleConverter()
        let slowHostStart = mach_absolute_time()
        let slowSeg1Origin = CMClockMakeHostTimeFromSystemUnits(slowHostStart)
        let slowWriter1 = try SingleTrackAudioWriter(
            url: root.appendingPathComponent("slow_seg1_audio_system.m4a"),
            trackType: .systemAudio,
            segmentStartTime: slowSeg1Origin
        )
        for block in 0..<40 {
            let blockHost = slowHostStart + ticks(forSeconds: Double(block) * 0.01075)
            let sb = try #require(try slowConverter.convert(
                channelBuffers: [toneData],
                frameCount: framesPerBlock,
                sourceASBD: asbd,
                hostTime: blockHost,
                sampleTime: Int64(block * framesPerBlock)
            ))
            let receipt = try #require(slowWriter1.enqueueAudio(sb))
            if block == 39 { await receipt.signal.wait() }
        }

        let slowCutoff = CMClockMakeHostTimeFromSystemUnits(slowHostStart + ticks(forSeconds: 0.435))
        let slowHandoff = AudioRotationHandoff()
        slowHandoff.setCutoff(slowCutoff)
        let slowStream = try #require(slowHandoff.stream(for: AudioTrackType.systemSourceID))
        slowStream.setPredecessor(cutoff: slowCutoff, sample: { _ = slowWriter1.enqueueAudio($0) })
        slowConverter.reanchor(after: slowCutoff, unless: { slowStream.hasPostCutoffAudio })

        for block in 40..<55 {
            let blockHost = slowHostStart + ticks(forSeconds: Double(block) * 0.01075)
            let sb = try #require(try slowConverter.convert(
                channelBuffers: [toneData],
                frameCount: framesPerBlock,
                sourceASBD: asbd,
                hostTime: blockHost,
                sampleTime: Int64(block * framesPerBlock)
            ))
            slowStream.receive(sample: sb)
        }
        let slowSeg1Resolved = await slowWriter1.finish(captureCutoff: slowCutoff)
        #expect(slowSeg1Resolved.hasAudio)
        #expect(slowWriter1.statisticsSnapshot.droppedFrames == 0)
        #expect(slowWriter1.statisticsSnapshot.failures.isEmpty)

        let slowWriter2 = try SingleTrackAudioWriter(
            url: root.appendingPathComponent("slow_seg2_audio_system.m4a"),
            trackType: .systemAudio,
            segmentStartTime: slowCutoff
        )
        let droppedSlowHandoff = slowStream.attach(sample: { _ = slowWriter2.enqueueAudio($0) })
        #expect(droppedSlowHandoff == 0)
        for block in 55..<70 {
            let blockHost = slowHostStart + ticks(forSeconds: Double(block) * 0.01075)
            let sb = try #require(try slowConverter.convert(
                channelBuffers: [toneData],
                frameCount: framesPerBlock,
                sourceASBD: asbd,
                hostTime: blockHost,
                sampleTime: Int64(block * framesPerBlock)
            ))
            slowStream.receive(sample: sb)
        }
        let slowSeg2Resolved = await slowWriter2.finish()
        #expect(slowSeg2Resolved.hasAudio)
        #expect(slowWriter2.statisticsSnapshot.droppedFrames == 0)
        #expect(slowWriter2.statisticsSnapshot.failures.isEmpty)
    }
}
