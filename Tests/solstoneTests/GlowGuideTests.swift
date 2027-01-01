// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AVFoundation
import Foundation
import Testing
@testable import solstone

@MainActor
struct GlowGuideTests {
    private let missingCatalogKeyPrefix = "m6d6163"

    private func expectResolved(_ value: String) {
        #expect(!value.isEmpty)
        #expect(!value.hasPrefix(missingCatalogKeyPrefix))
    }

    @Test func desktopTileSequenceHasFourOrderedScenes() {
        let scenes = GlowGuideScene.allCases
        #expect(scenes == [.open, .typeInstead, .returnToVoice, .finish])
        #expect(scenes.count == 4)
        for scene in scenes {
            #expect(scene.duration > 0)
            #expect(scene.viewBox.width > 0)
            #expect(scene.viewBox.height > 0)
        }
    }

    @Test func initialActiveIndexByContextMountOffsetAndClamping() {
        let firstUse = GlowGuidePlayback(context: .firstUse)
        #expect(firstUse.activeIndex == 1)
        #expect(firstUse.scenes[firstUse.activeIndex] == .typeInstead)
        #expect(!firstUse.userPaused)
        #expect(firstUse.isTicking(reduceMotion: false))
        #expect(!firstUse.isStatic(at: 1, reduceMotion: false))
        #expect(firstUse.showsActiveBorder(at: 1, reduceMotion: false))
        for index in [0, 2, 3] {
            #expect(firstUse.isStatic(at: index, reduceMotion: false))
            #expect(!firstUse.showsActiveBorder(at: index, reduceMotion: false))
        }
        let expectedFirstElapsed = GlowGuideScene.typeInstead.duration * GlowGuidePlayback.initialMountOffsetFraction
        #expect(abs(firstUse.elapsed - expectedFirstElapsed) < 1e-9)

        let replay = GlowGuidePlayback(context: .replay)
        #expect(replay.activeIndex == 0)
        #expect(replay.scenes[replay.activeIndex] == .open)
        #expect(!replay.isStatic(at: 0, reduceMotion: false))
        for index in [1, 2, 3] {
            #expect(replay.isStatic(at: index, reduceMotion: false))
        }
        let expectedReplayElapsed = GlowGuideScene.open.duration * GlowGuidePlayback.initialMountOffsetFraction
        #expect(abs(replay.elapsed - expectedReplayElapsed) < 1e-9)

        let single = GlowGuidePlayback(context: .firstUse, scenes: [.open])
        #expect(single.activeIndex == 0)

        let empty = GlowGuidePlayback(context: .firstUse, scenes: [])
        #expect(empty.activeIndex == 0)
        #expect(empty.elapsed == 0)
        #expect(!empty.isTicking(reduceMotion: false))
    }

    @Test func activateTileSwitchesResetsUnpausesAndIgnoresOutOfBounds() {
        let playback = GlowGuidePlayback(context: .firstUse)
        let t0 = Date(timeIntervalSinceReferenceDate: 1000)
        _ = playback.normalizedTime(at: t0, reduceMotion: false)
        _ = playback.normalizedTime(at: t0.addingTimeInterval(0.05), reduceMotion: false)
        #expect(playback.elapsed > 0)

        playback.togglePause(reduceMotion: false)
        #expect(playback.userPaused)
        #expect(!playback.isTicking(reduceMotion: false))

        playback.activateTile(at: 3, reduceMotion: false)
        #expect(playback.activeIndex == 3)
        #expect(playback.elapsed == 0)
        #expect(playback.lastDate == nil)
        #expect(!playback.userPaused)
        #expect(playback.isTicking(reduceMotion: false))

        let t1 = t0.addingTimeInterval(5)
        let resumed = playback.normalizedTime(at: t1, reduceMotion: false)
        #expect(resumed == 0)
        #expect(playback.lastDate == t1)

        playback.activateTile(at: -1, reduceMotion: false)
        playback.activateTile(at: 99, reduceMotion: false)
        #expect(playback.activeIndex == 3)
    }

    @Test func hoverTileGuardsActiveIndexAndPreservesPauseState() {
        let playback = GlowGuidePlayback(context: .replay)
        let t0 = Date(timeIntervalSinceReferenceDate: 2000)
        _ = playback.normalizedTime(at: t0, reduceMotion: false)
        _ = playback.normalizedTime(at: t0.addingTimeInterval(0.04), reduceMotion: false)
        let elapsedBefore = playback.elapsed
        let anchorBefore = playback.lastDate

        // Re-hovering the already-active tile must not reset elapsed or anchor.
        playback.hoverTile(at: 0)
        #expect(playback.activeIndex == 0)
        #expect(playback.elapsed == elapsedBefore)
        #expect(playback.lastDate == anchorBefore)

        // Hovering a different tile while playing switches and resets elapsed.
        playback.hoverTile(at: 2)
        #expect(playback.activeIndex == 2)
        #expect(playback.elapsed == 0)
        #expect(playback.lastDate == nil)
        #expect(!playback.userPaused)
        #expect(playback.isTicking(reduceMotion: false))

        // Hovering a different tile while paused switches and resets elapsed without unpausing.
        _ = playback.normalizedTime(at: t0.addingTimeInterval(1), reduceMotion: false)
        _ = playback.normalizedTime(at: t0.addingTimeInterval(1.04), reduceMotion: false)
        playback.togglePause(reduceMotion: false)
        #expect(playback.userPaused)
        playback.hoverTile(at: 1)
        #expect(playback.activeIndex == 1)
        #expect(playback.elapsed == 0)
        #expect(playback.lastDate == nil)
        #expect(playback.userPaused)
        #expect(!playback.isTicking(reduceMotion: false))

        // Out-of-bounds hover is ignored.
        playback.hoverTile(at: -2)
        playback.hoverTile(at: 4)
        #expect(playback.activeIndex == 1)
    }

    @Test func reducedMotionAppliesOnFrameZeroAndBlocksUnpause() {
        let playback = GlowGuidePlayback(context: .firstUse)
        #expect(!playback.showsPauseToggle(reduceMotion: true))
        #expect(!playback.isTicking(reduceMotion: true))
        for index in playback.scenes.indices {
            #expect(playback.isStatic(at: index, reduceMotion: true))
            #expect(!playback.showsActiveBorder(at: index, reduceMotion: true))
        }

        let startElapsed = playback.elapsed
        let t0 = Date(timeIntervalSinceReferenceDate: 3000)
        _ = playback.normalizedTime(at: t0, reduceMotion: true)
        _ = playback.normalizedTime(at: t0.addingTimeInterval(0.05), reduceMotion: true)
        #expect(playback.elapsed == startElapsed)
        #expect(playback.lastDate == nil)

        // togglePause is ignored while reduced motion is active.
        playback.togglePause(reduceMotion: true)
        #expect(!playback.userPaused)

        // Pause while motion is enabled, then confirm activateTile does not unpause under reduced motion.
        playback.togglePause(reduceMotion: false)
        #expect(playback.userPaused)
        playback.activateTile(at: 2, reduceMotion: true)
        #expect(playback.activeIndex == 2)
        #expect(playback.elapsed == 0)
        #expect(playback.userPaused)
        #expect(!playback.isTicking(reduceMotion: true))

        // Restoring reduced motion off shows the toggle and preserves userPaused.
        #expect(playback.showsPauseToggle(reduceMotion: false))
        #expect(!playback.isTicking(reduceMotion: false))
    }

    @Test func clockAnchorsClampsWrapsAndClearsOnHideAndPause() {
        let playback = GlowGuidePlayback(context: .replay)
        playback.activateTile(at: 0, reduceMotion: false)
        let duration = playback.scenes[0].duration
        let t0 = Date(timeIntervalSinceReferenceDate: 4000)

        // First tick anchors without advancing elapsed.
        #expect(playback.normalizedTime(at: t0, reduceMotion: false) == 0)
        #expect(playback.elapsed == 0)

        // Normal step advances by exact delta.
        let t1 = t0.addingTimeInterval(0.02)
        _ = playback.normalizedTime(at: t1, reduceMotion: false)
        #expect(abs(playback.elapsed - 0.02) < 1e-9)

        // Huge gap is clamped to maxFrameDelta.
        let t2 = t1.addingTimeInterval(5.0)
        _ = playback.normalizedTime(at: t2, reduceMotion: false)
        #expect(abs(playback.elapsed - (0.02 + GlowGuidePlayback.maxFrameDelta)) < 1e-9)

        // Zero and negative deltas do not move elapsed backward.
        let held = playback.elapsed
        _ = playback.normalizedTime(at: t2, reduceMotion: false)
        _ = playback.normalizedTime(at: t2.addingTimeInterval(-1.0), reduceMotion: false)
        #expect(playback.elapsed == held)

        // Hiding drops the anchor so resuming later anchors cleanly with zero jump.
        playback.setVisible(false)
        #expect(!playback.isTicking(reduceMotion: false))
        #expect(playback.lastDate == nil)
        _ = playback.normalizedTime(at: t2.addingTimeInterval(10), reduceMotion: false)
        #expect(playback.elapsed == held)
        playback.setVisible(true)
        #expect(playback.isTicking(reduceMotion: false))
        _ = playback.normalizedTime(at: t2.addingTimeInterval(20), reduceMotion: false)
        #expect(playback.elapsed == held)

        // Stepping past duration wraps cleanly into [0, 1).
        var cursor = t2.addingTimeInterval(20)
        let steps = Int(ceil(duration / 0.05)) + 5
        for _ in 0..<steps {
            cursor = cursor.addingTimeInterval(0.05)
            let normalized = playback.normalizedTime(at: cursor, reduceMotion: false)
            #expect(normalized >= 0 && normalized < 1)
        }

        // clearAnchor prevents a delta jump on the following tick.
        let beforeClear = playback.elapsed
        playback.clearAnchor()
        #expect(playback.lastDate == nil)
        _ = playback.normalizedTime(at: cursor.addingTimeInterval(0.06), reduceMotion: false)
        #expect(playback.elapsed == beforeClear)
    }

    @Test func easingHelpersClampEndpointsAndStayFinite() {
        #expect(GlowGuideEasing.inv(0.0, 0.2, 0.8) == 0)
        #expect(GlowGuideEasing.inv(0.5, 0.2, 0.8) > 0)
        #expect(GlowGuideEasing.inv(0.5, 0.2, 0.8) < 1)
        #expect(GlowGuideEasing.inv(1.0, 0.2, 0.8) == 1)

        #expect(GlowGuideEasing.easeOut(-0.5) == 0)
        #expect(GlowGuideEasing.easeOut(0) == 0)
        #expect(GlowGuideEasing.easeOut(1) == 1)
        #expect(GlowGuideEasing.easeOut(1.5) == 1)

        #expect(GlowGuideEasing.easeIn(0) == 0)
        #expect(GlowGuideEasing.easeIn(1) == 1)

        #expect(GlowGuideEasing.easeInOut(0) == 0)
        #expect(GlowGuideEasing.easeInOut(1) == 1)

        #expect(GlowGuideEasing.springOut(0) == 0)
        #expect(GlowGuideEasing.springOut(1) == 1)

        for step in 0...20 {
            let x = Double(step) / 20.0
            #expect(GlowGuideEasing.easeOut(x).isFinite)
            #expect(GlowGuideEasing.easeIn(x).isFinite)
            #expect(GlowGuideEasing.easeInOut(x).isFinite)
            #expect(GlowGuideEasing.springOut(x).isFinite)
        }
    }

    @Test func copyKeyWiringMatchesGeneratedCatalogAndResolves() {
        #expect(GlowGuideCopy.title == MacStrings.macos_glow_guide_desktop_title())
        #expect(GlowGuideCopy.body(microphoneDenied: false) == MacStrings.macos_glow_guide_desktop_body())
        #expect(GlowGuideCopy.body(microphoneDenied: true) == MacStrings.macos_glow_guide_desktop_body_micdenied())
        #expect(GlowGuideCopy.cta == MacStrings.macos_glow_guide_desktop_cta())
        #expect(GlowGuideCopy.pauseAccessibility == MacStrings.macos_glow_guide_motion_pause_a11y())
        #expect(GlowGuideCopy.playAccessibility == MacStrings.macos_glow_guide_motion_play_a11y())
        #expect(GlowGuideCopy.motionToggleAccessibility(paused: false) == MacStrings.macos_glow_guide_motion_pause_a11y())
        #expect(GlowGuideCopy.motionToggleAccessibility(paused: true) == MacStrings.macos_glow_guide_motion_play_a11y())
        #expect(GlowGuideCopy.footerShortcuts == MacStrings.macos_glow_guide_footer_shortcuts_desktop())
        #expect(GlowGuideCopy.footerExit == MacStrings.macos_glow_guide_footer_desktop())
        #expect(GlowGuideCopy.saveFailed == MacStrings.macos_glow_settings_savefailed())

        let chrome = [
            GlowGuideCopy.title,
            GlowGuideCopy.body(microphoneDenied: false),
            GlowGuideCopy.body(microphoneDenied: true),
            GlowGuideCopy.cta,
            GlowGuideCopy.pauseAccessibility,
            GlowGuideCopy.playAccessibility,
            GlowGuideCopy.footerShortcuts,
            GlowGuideCopy.footerExit,
            GlowGuideCopy.saveFailed,
        ]
        for value in chrome {
            expectResolved(value)
        }
        #expect(GlowGuideCopy.pauseAccessibility != GlowGuideCopy.playAccessibility)
        #expect(GlowGuideCopy.footerShortcuts != GlowGuideCopy.footerExit)

        #expect(GlowGuideScene.open.title == MacStrings.macos_glow_guide_tile_open_title())
        #expect(GlowGuideScene.typeInstead.title == MacStrings.macos_glow_guide_tile_type_title())
        #expect(GlowGuideScene.returnToVoice.title == MacStrings.macos_glow_guide_tile_voice_title())
        #expect(GlowGuideScene.finish.title == MacStrings.macos_glow_guide_tile_finish_title())

        #expect(GlowGuideScene.open.caption == MacStrings.macos_glow_guide_tile_open_caption_mac())
        #expect(GlowGuideScene.typeInstead.caption == MacStrings.macos_glow_guide_tile_type_caption_desktop())
        #expect(GlowGuideScene.returnToVoice.caption == MacStrings.macos_glow_guide_tile_voice_caption_mac())
        #expect(GlowGuideScene.finish.caption == MacStrings.macos_glow_guide_tile_finish_caption_mac())

        let titles = GlowGuideScene.allCases.map(\.title)
        let captions = GlowGuideScene.allCases.map(\.caption)
        for value in titles + captions {
            expectResolved(value)
        }
        #expect(Set(titles).count == 4)
        #expect(Set(captions).count == 4)

        for denied in [false, true] {
            #expect(GlowGuideScene.open.micAccessibilityValue(microphoneDenied: denied) == nil)
            #expect(GlowGuideScene.finish.micAccessibilityValue(microphoneDenied: denied) == nil)
        }
        #expect(GlowGuideScene.returnToVoice.micAccessibilityValue(microphoneDenied: true) == nil)
        #expect(GlowGuideScene.typeInstead.micAccessibilityValue(microphoneDenied: true) == MacStrings.macos_glow_guide_mic_muted_a11y())
        let muted = GlowGuideScene.typeInstead.micAccessibilityValue(microphoneDenied: false)
        let on = GlowGuideScene.returnToVoice.micAccessibilityValue(microphoneDenied: false)
        #expect(muted == MacStrings.macos_glow_guide_mic_muted_a11y())
        #expect(on == MacStrings.macos_glow_guide_mic_on_a11y())
        if let muted, let on {
            expectResolved(muted)
            expectResolved(on)
            #expect(muted != on)
        }
    }

    @Test func aRefusedMicrophoneNeverPaintsADaySky() {
        let times = stride(from: 0.0, through: 1.0, by: 0.01).map { $0 } + [0.28, 0.34, 0.83]
        for scene in GlowGuideScene.allCases {
            for isStatic in [true, false] {
                for t in times {
                    #expect(scene.sky(t: t, isStatic: isStatic, microphoneDenied: true) == .night)
                }
            }
        }
        #expect(GlowGuideScene.open.sky(t: 0.5, isStatic: false, microphoneDenied: false) == .day)
        #expect(GlowGuideScene.finish.sky(t: 0, isStatic: true, microphoneDenied: false) == .day)
        #expect(GlowGuideScene.typeInstead.sky(t: 0.1, isStatic: false, microphoneDenied: false) == .day)
        #expect(GlowGuideScene.typeInstead.sky(t: 0.5, isStatic: false, microphoneDenied: false) == .night)
        #expect(GlowGuideScene.returnToVoice.sky(t: 0.1, isStatic: false, microphoneDenied: false) == .night)
        #expect(GlowGuideScene.returnToVoice.sky(t: 0.5, isStatic: false, microphoneDenied: false) == .day)
    }

    @Test func aRefusedVoiceClickShowsTheNoticeAfterItAndInTheStillFrame() {
        let voice = GlowGuideScene.returnToVoice
        #expect(voice.showsAccessNotice(t: 0, isStatic: true, microphoneDenied: true))
        #expect(!voice.showsAccessNotice(t: 0.20, isStatic: false, microphoneDenied: true))
        #expect(voice.showsAccessNotice(t: 0.50, isStatic: false, microphoneDenied: true))
        for scene in GlowGuideScene.allCases {
            #expect(!scene.showsAccessNotice(t: 0.5, isStatic: false, microphoneDenied: false))
            #expect(!scene.showsAccessNotice(t: 0, isStatic: true, microphoneDenied: false))
        }
    }

    @Test func microphoneCountsAsOffOnlyOnceRefused() {
        #expect(GlowMicrophoneAccess.isOff(.denied))
        #expect(GlowMicrophoneAccess.isOff(.restricted))
        #expect(!GlowMicrophoneAccess.isOff(.notDetermined))
        #expect(!GlowMicrophoneAccess.isOff(.authorized))
    }
}
