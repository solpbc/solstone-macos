// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import Observation
import SwiftUI

enum GlowGuideContext: Equatable, Sendable {
    case firstUse
    case replay
}

enum GlowGuideLayout {
    static let maxCardWidth: CGFloat = 680
    static let minCardWidth: CGFloat = 320
    static let horizontalMargin: CGFloat = 48
    static let verticalMargin: CGFloat = 48
    static let cardCornerRadius: CGFloat = 18
    static let tileCornerRadius: CGFloat = 14
    static let tileGap: CGFloat = 10
    static let stageHeight: CGFloat = 118
    static let focusRingGutter: CGFloat = 4
    static let viewBoxSize = CGSize(width: 240, height: 176)
}

enum GlowGuideScene: Int, CaseIterable, Identifiable, Sendable {
    case open = 0
    case typeInstead = 1
    case returnToVoice = 2
    case finish = 3

    var id: Int { rawValue }

    var viewBox: CGSize { GlowGuideLayout.viewBoxSize }

    var duration: Double {
        switch self {
        case .open: 3.8
        case .typeInstead: 3.6
        case .returnToVoice: 3.6
        case .finish: 3.5
        }
    }

    var title: String {
        switch self {
        case .open: MacStrings.macos_glow_guide_tile_open_title()
        case .typeInstead: MacStrings.macos_glow_guide_tile_type_title()
        case .returnToVoice: MacStrings.macos_glow_guide_tile_voice_title()
        case .finish: MacStrings.macos_glow_guide_tile_finish_title()
        }
    }

    var caption: String {
        switch self {
        case .open: MacStrings.macos_glow_guide_tile_open_caption_mac()
        case .typeInstead: MacStrings.macos_glow_guide_tile_type_caption_desktop()
        case .returnToVoice: MacStrings.macos_glow_guide_tile_voice_caption_mac()
        case .finish: MacStrings.macos_glow_guide_tile_finish_caption_mac()
        }
    }

    // Static target mic state matching the resting diagram; avoids per-frame accessibility churn.
    // With microphone access off, nothing says the microphone is on.
    func micAccessibilityValue(microphoneDenied: Bool) -> String? {
        switch self {
        case .open, .finish: nil
        case .typeInstead: MacStrings.macos_glow_guide_mic_muted_a11y()
        case .returnToVoice: microphoneDenied ? nil : MacStrings.macos_glow_guide_mic_on_a11y()
        }
    }
}

// A day sky means the microphone is taking in.
enum GlowGuideSky: Equatable, Sendable {
    case day
    case night
}

extension GlowGuideScene {
    // The sky of the drawn glow screen. The renderer paints through this, so a refused
    // microphone never reaches the day sky.
    func sky(t: Double, isStatic: Bool, microphoneDenied: Bool) -> GlowGuideSky {
        if microphoneDenied { return .night }
        switch self {
        case .open, .finish:
            return .day
        case .typeInstead:
            return isStatic || isTyping(t: t) ? .night : .day
        case .returnToVoice:
            return !isStatic && hasAskedForVoice(t: t) ? .day : .night
        }
    }

    // Scene clocks: the click into typing, and the click back towards voice.
    func isTyping(t: Double) -> Bool {
        t >= 0.28 && GlowGuideEasing.easeInOut(GlowGuideEasing.inv(t, 0.80, 0.92)) < 0.5
    }

    func hasAskedForVoice(t: Double) -> Bool {
        t >= 0.34 && GlowGuideEasing.easeInOut(GlowGuideEasing.inv(t, 0.80, 0.92)) < 0.5
    }

    // With the microphone refused, asking for voice shows a notice and stays in typing.
    // It rests in the still frame, and in motion it follows the click.
    func showsAccessNotice(t: Double, isStatic: Bool, microphoneDenied: Bool) -> Bool {
        microphoneDenied && self == .returnToVoice && (isStatic || (t >= 0.38 && t < 0.80))
    }
}

enum GlowGuideCopy {
    static var title: String { MacStrings.macos_glow_guide_desktop_title() }
    static func body(microphoneDenied: Bool) -> String {
        microphoneDenied
            ? MacStrings.macos_glow_guide_desktop_body_micdenied()
            : MacStrings.macos_glow_guide_desktop_body()
    }
    static var cta: String { MacStrings.macos_glow_guide_desktop_cta() }
    static var pauseAccessibility: String { MacStrings.macos_glow_guide_motion_pause_a11y() }
    static var playAccessibility: String { MacStrings.macos_glow_guide_motion_play_a11y() }
    static var footerShortcuts: String { MacStrings.macos_glow_guide_footer_shortcuts_desktop() }
    static var footerExit: String { MacStrings.macos_glow_guide_footer_desktop() }
    static var saveFailed: String { MacStrings.macos_glow_settings_savefailed() }

    static func motionToggleAccessibility(paused: Bool) -> String {
        paused ? playAccessibility : pauseAccessibility
    }
}

// Single owner of discrete tile/pause state and the frame-clamped loop clock.
// Clock fields are observation-ignored so TimelineView samples never trigger
// SwiftUI state mutation warnings during body evaluation.
@MainActor @Observable
final class GlowGuidePlayback {
    static let initialMountOffsetFraction: Double = 0.12
    static let maxFrameDelta: Double = 0.08

    let scenes: [GlowGuideScene]
    private(set) var activeIndex: Int
    private(set) var userPaused = false
    private(set) var isVisible = true
    @ObservationIgnored private(set) var elapsed: Double
    @ObservationIgnored private(set) var lastDate: Date?

    init(context: GlowGuideContext, scenes: [GlowGuideScene] = GlowGuideScene.allCases) {
        self.scenes = scenes
        let preferred = context == .firstUse ? 1 : 0
        let clamped = scenes.indices.contains(preferred) ? preferred : 0
        self.activeIndex = clamped
        if scenes.indices.contains(clamped) {
            self.elapsed = scenes[clamped].duration * Self.initialMountOffsetFraction
        } else {
            self.elapsed = 0
        }
        self.lastDate = nil
    }

    func showsPauseToggle(reduceMotion: Bool) -> Bool {
        !reduceMotion
    }

    func isTicking(reduceMotion: Bool) -> Bool {
        scenes.indices.contains(activeIndex) && !reduceMotion && !userPaused && isVisible
    }

    func isStatic(at index: Int, reduceMotion: Bool) -> Bool {
        reduceMotion || index != activeIndex
    }

    func showsActiveBorder(at index: Int, reduceMotion: Bool) -> Bool {
        !reduceMotion && index == activeIndex
    }

    func activateTile(at index: Int, reduceMotion: Bool) {
        guard scenes.indices.contains(index) else { return }
        activeIndex = index
        elapsed = 0
        lastDate = nil
        if !reduceMotion {
            userPaused = false
        }
    }

    func hoverTile(at index: Int) {
        guard scenes.indices.contains(index), index != activeIndex else { return }
        activeIndex = index
        elapsed = 0
        lastDate = nil
    }

    func togglePause(reduceMotion: Bool) {
        guard !reduceMotion else { return }
        userPaused.toggle()
        lastDate = nil
    }

    func setVisible(_ visible: Bool) {
        isVisible = visible
        if !visible {
            lastDate = nil
        }
    }

    func clearAnchor() {
        lastDate = nil
    }

    func normalizedTime(at date: Date, reduceMotion: Bool) -> Double {
        guard scenes.indices.contains(activeIndex) else {
            lastDate = nil
            return 0
        }
        let duration = scenes[activeIndex].duration
        guard duration > 0 else {
            lastDate = nil
            return 0
        }
        guard isTicking(reduceMotion: reduceMotion) else {
            lastDate = nil
            return Self.wrap(elapsed, duration: duration) / duration
        }
        if let previous = lastDate {
            let raw = date.timeIntervalSince(previous)
            if raw > 0 {
                let dt = min(raw, Self.maxFrameDelta)
                elapsed = Self.wrap(elapsed + dt, duration: duration)
            }
        }
        lastDate = date
        return Self.wrap(elapsed, duration: duration) / duration
    }

    private static func wrap(_ value: Double, duration: Double) -> Double {
        let remainder = value.truncatingRemainder(dividingBy: duration)
        return remainder < 0 ? remainder + duration : remainder
    }
}

enum GlowGuideEasing {
    static func clamp(_ value: Double, _ low: Double, _ high: Double) -> Double {
        value < low ? low : (value > high ? high : value)
    }

    static func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double {
        a + (b - a) * t
    }

    static func inv(_ t: Double, _ a: Double, _ b: Double) -> Double {
        guard b != a else { return t >= b ? 1 : 0 }
        return clamp((t - a) / (b - a), 0, 1)
    }

    static func easeOut(_ x: Double) -> Double {
        let c = clamp(x, 0, 1)
        return 1 - pow(1 - c, 3)
    }

    static func easeIn(_ x: Double) -> Double {
        pow(clamp(x, 0, 1), 2.4)
    }

    static func easeInOut(_ x: Double) -> Double {
        let t = clamp(x, 0, 1)
        return t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
    }

    static func springOut(_ x: Double) -> Double {
        let t = clamp(x, 0, 1)
        if t == 0 || t == 1 { return t }
        let c4 = (2 * Double.pi) / 3.1
        return 1 - pow(2, -9.5 * t) * cos(t * c4 * 1.15)
    }
}

private struct GlowGuideTheme: Sendable {
    let bg: Color
    let stage: Color
    let ink: Color
    let soft: Color
    let faint: Color
    let line: Color
    let line2: Color
    let accent: Color
    let accentHover: Color
    let accentLine: Color
    let accentInk: Color

    init(dark: Bool) {
        let c = GlowPalette.color
        bg = c(dark ? 0x2B231C : 0xFEFCF8)
        stage = c(dark ? 0x221C19 : 0xF4EBD9)
        ink = c(dark ? 0xFCF3E4 : 0x1A1A1A)
        soft = c(dark ? 0xD0C6B8 : 0x5B5246)
        faint = c(dark ? 0xB0A699 : 0x6E6453)
        line = c(dark ? 0x403830 : 0xECE3D0)
        line2 = c(dark ? 0x514840 : 0xDFD2B8)
        accent = c(0xE8913A)
        accentHover = c(0xDB8330)
        accentLine = GlowPalette.orangeInk(dark: dark)
        accentInk = c(0x1A1A1A)
    }
}

private struct GlowGuideSchematicPalette: Sendable {
    let bezel: Color
    let bezelStroke: Color
    let homeTile: Color
    let homeTile2: Color
    let barBg: Color
    let barStroke: Color
    let dayBg: Color
    let dayWashA: Color
    let dayWashB: Color
    let dayStar: Color
    let dayRipple: Color
    let nightBg: Color
    let nightStar: Color
    let nightText: Color
    let nightRipple: Color
    let edgeGlow: Color
    let touchStrokeDay: Color
    let touchStrokeNight: Color
    let cursorFill: Color
    let cursorStroke: Color
    let keyBg: Color
    let keyBevel: Color
    let keyStroke: Color
    let keyInk: Color
    let keyHitBg: Color
    let keyHitStroke: Color
    let keyHitInk: Color
    let pipBg: Color
    let pipStroke: Color
    let pipOnBg: Color
    let pipOnStroke: Color
    let pipOnInk: Color
    let pipOffInk: Color
    let deskBg: Color
    let deskWin: Color
    let deskWinStroke: Color
    let menuBg: Color
    let menuStroke: Color
    let menuHit: Color
    let menuHitBar: Color
    let menuBar: Color
    let ink: Color

    init(dark: Bool) {
        let c = GlowPalette.color
        // Locked glow day/night grounds stay light/dark regardless of OS appearance.
        dayBg = c(0xFEFCF7)
        dayWashA = c(0xFFCC33).opacity(0.34)
        dayWashB = c(0xE8913A).opacity(0.14)
        dayStar = c(0xD47616)
        dayRipple = c(0xE8913A)
        nightBg = c(0x02060E)
        nightStar = c(0xFCF3E4)
        nightText = c(0xFCF3E4)
        nightRipple = c(0xFCF3E4).opacity(0.32)
        edgeGlow = c(0xE8913A).opacity(0.36)
        touchStrokeDay = c(0xA15F17)
        touchStrokeNight = c(0xFCF3E4)
        cursorFill = c(0x1A1A1A)
        cursorStroke = c(0xFEFCF8)

        if dark {
            bezel = c(0x17120F)
            bezelStroke = c(0x6E6453)
            homeTile = c(0x3D3229)
            homeTile2 = c(0x352B23)
            barBg = c(0x221C19)
            barStroke = c(0x484038)
            keyBg = c(0x332820)
            keyBevel = c(0x15100C)
            keyStroke = c(0x5C5147)
            keyInk = c(0xFCF3E4)
            keyHitBg = c(0x493524)
            keyHitStroke = c(0xF2A451)
            keyHitInk = c(0xFCF3E4)
            pipBg = c(0x2B231C)
            pipStroke = c(0x514840)
            pipOnBg = c(0x493524)
            pipOnStroke = c(0xF2A451)
            pipOnInk = c(0xF2A451)
            pipOffInk = c(0xB0A699)
            deskBg = c(0x1D1713)
            deskWin = c(0x2E251E)
            deskWinStroke = c(0x514840)
            menuBg = c(0x2B231C)
            menuStroke = c(0x5C5147)
            menuHit = c(0x493524)
            menuHitBar = c(0xF2A451)
            menuBar = c(0x7A6F62)
            ink = c(0xFCF3E4)
        } else {
            bezel = c(0xFEFCF8)
            bezelStroke = c(0x4A4239)
            homeTile = c(0xE5D8BF)
            homeTile2 = c(0xECDFC8)
            barBg = c(0xEFE4CF)
            barStroke = c(0xD5C6AA)
            keyBg = c(0xFEFCF8)
            keyBevel = c(0xD5C7AC)
            keyStroke = c(0xCFC0A4)
            keyInk = c(0x1A1A1A)
            keyHitBg = c(0xFBEFDD)
            keyHitStroke = c(0xB06A1A)
            keyHitInk = c(0x1A1A1A)
            pipBg = c(0xFEFCF8)
            pipStroke = c(0xDFD2B8)
            pipOnBg = c(0xFBEFDD)
            pipOnStroke = c(0xB06A1A)
            pipOnInk = c(0xA15F17)
            pipOffInk = c(0x6E6453)
            deskBg = c(0xE6DAC2)
            deskWin = c(0xFEFCF8)
            deskWinStroke = c(0xC9B99B)
            menuBg = c(0xFEFCF8)
            menuStroke = c(0xC9B99B)
            menuHit = c(0xFBEFDD)
            menuHitBar = c(0xB06A1A)
            menuBar = c(0x9B8F7E)
            ink = c(0x1A1A1A)
        }
    }
}

private enum GlowGuideRenderer {
    private static let viewBoxWidth = GlowGuideLayout.viewBoxSize.width
    private static let viewBoxHeight = GlowGuideLayout.viewBoxSize.height
    private static let shellCenterX: CGFloat = 120
    private static let shellCenterY: CGFloat = 74
    private static let shellWidth: CGFloat = 174
    private static let shellHeight: CGFloat = 108

    private static let sunBeamsPath: Path = {
        var petal = Path()
        petal.move(to: CGPoint(x: 16, y: 2.5))
        petal.addQuadCurve(to: CGPoint(x: 18.59, y: 7.257), control: CGPoint(x: 17.058, y: 5.008))
        petal.addArc(
            center: CGPoint(x: 16, y: 16),
            radius: 9.118,
            startAngle: .radians(atan2(7.257 - 16, 18.59 - 16)),
            endAngle: .radians(atan2(7.257 - 16, 13.41 - 16)),
            clockwise: true
        )
        petal.addQuadCurve(to: CGPoint(x: 16, y: 2.5), control: CGPoint(x: 14.942, y: 5.008))
        petal.closeSubpath()

        var combined = Path()
        for index in 0..<10 {
            let angle = CGFloat(index) * (.pi / 5)
            let transform = CGAffineTransform(translationX: 16, y: 16)
                .rotated(by: angle)
                .translatedBy(x: -16, y: -16)
            combined.addPath(petal, transform: transform)
        }
        return combined
    }()

    private static let cursorPath: Path = {
        var path = Path()
        path.move(to: CGPoint(x: 0, y: 0))
        path.addLine(to: CGPoint(x: 0, y: 12.2))
        path.addLine(to: CGPoint(x: 3.1, y: 9.5))
        path.addLine(to: CGPoint(x: 5.3, y: 14.1))
        path.addLine(to: CGPoint(x: 7.1, y: 13.2))
        path.addLine(to: CGPoint(x: 4.9, y: 8.7))
        path.addLine(to: CGPoint(x: 8.8, y: 8.6))
        path.closeSubpath()
        return path
    }()

    static func draw(
        _ scene: GlowGuideScene,
        in context: inout GraphicsContext,
        size: CGSize,
        t: Double,
        isStatic: Bool,
        microphoneDenied: Bool,
        dark: Bool
    ) {
        guard size.width > 0, size.height > 0 else { return }
        let scale = min(size.width / viewBoxWidth, size.height / viewBoxHeight)
        let offsetX = (size.width - viewBoxWidth * scale) / 2
        let offsetY = (size.height - viewBoxHeight * scale) / 2

        var ctx = context
        ctx.translateBy(x: offsetX, y: offsetY)
        ctx.scaleBy(x: scale, y: scale)

        let p = GlowGuideSchematicPalette(dark: dark)
        let clampedT = GlowGuideEasing.clamp(t, 0, 1)

        switch scene {
        case .open:
            drawOpenMac(in: &ctx, p: p, t: clampedT, isStatic: isStatic, microphoneDenied: microphoneDenied)
        case .typeInstead:
            drawModeTypeDesktop(in: &ctx, p: p, t: clampedT, isStatic: isStatic, microphoneDenied: microphoneDenied)
        case .returnToVoice:
            drawModeVoiceDesktop(in: &ctx, p: p, t: clampedT, isStatic: isStatic, microphoneDenied: microphoneDenied)
        case .finish:
            drawCloseDesktop(in: &ctx, p: p, t: clampedT, isStatic: isStatic, microphoneDenied: microphoneDenied)
        }
    }

    private static func shellRect() -> CGRect {
        CGRect(
            x: shellCenterX - shellWidth / 2,
            y: shellCenterY - shellHeight / 2,
            width: shellWidth,
            height: shellHeight
        )
    }

    private static func drawDesktopShell(
        in ctx: inout GraphicsContext,
        p: GlowGuideSchematicPalette,
        screen: (inout GraphicsContext, CGRect) -> Void
    ) {
        let rect = shellRect()
        let cornerRadius: CGFloat = 8

        let neck = CGRect(x: shellCenterX - 12, y: rect.maxY + 2.5, width: 24, height: 6)
        ctx.fill(Path(roundedRect: neck, cornerRadius: 1), with: .color(p.bezelStroke.opacity(0.35)))
        let foot = CGRect(x: shellCenterX - 26, y: rect.maxY + 8, width: 52, height: 2.6)
        ctx.fill(Path(roundedRect: foot, cornerRadius: 1.3), with: .color(p.bezelStroke.opacity(0.5)))

        let bezel = CGRect(x: rect.minX - 2.5, y: rect.minY - 2.5, width: rect.width + 5, height: rect.height + 5)
        let bezelPath = Path(roundedRect: bezel, cornerRadius: cornerRadius + 2)
        ctx.fill(bezelPath, with: .color(p.bezel))
        ctx.stroke(bezelPath, with: .color(p.bezelStroke), lineWidth: 2)

        var clipped = ctx
        clipped.clip(to: Path(roundedRect: rect, cornerRadius: cornerRadius))
        screen(&clipped, rect)
    }

    private static func drawSunMark(in ctx: inout GraphicsContext, cx: CGFloat, cy: CGFloat, size: CGFloat, fill: Color) {
        var g = ctx
        g.translateBy(x: cx - size / 2, y: cy - size / 2)
        g.scaleBy(x: size / 27, y: size / 27)
        g.translateBy(x: -2.5, y: -2.5)
        g.fill(sunBeamsPath, with: .color(fill))
        let ring = Path(ellipseIn: CGRect(x: 16 - 6.5, y: 16 - 6.5, width: 13, height: 13))
        g.stroke(ring, with: .color(fill), lineWidth: 2.0)
    }

    private static func drawGlowSky(
        in ctx: inout GraphicsContext,
        _ sky: GlowGuideSky,
        rect: CGRect,
        p: GlowGuideSchematicPalette,
        ripplePhase: Double,
        maxRadius: Double
    ) {
        switch sky {
        case .day: drawGlowDaySky(in: &ctx, rect: rect, p: p, ripplePhase: ripplePhase, maxRadius: maxRadius)
        case .night: drawGlowNightSky(in: &ctx, rect: rect, p: p)
        }
    }

    // A text-free notice: a long bar for the message and a short one for the way out.
    private static func drawAccessNotice(in ctx: inout GraphicsContext, rect: CGRect, opacity: Double) {
        drawLayer(in: &ctx, opacity: opacity) { notice in
            let c = GlowPalette.color
            let pill = Path(roundedRect: rect, cornerRadius: 4)
            notice.fill(pill, with: .color(c(0x1E1916).opacity(0.92)))
            notice.stroke(pill, with: .color(c(0x514840)), lineWidth: 0.9)
            let inner = rect.width - 10
            let actionWidth = max(inner * 0.30, 8)
            let textWidth = max(inner - actionWidth - 4.5, 8)
            let barY = rect.midY - 1.2
            notice.fill(
                Path(roundedRect: CGRect(x: rect.minX + 5, y: barY, width: textWidth, height: 2.4), cornerRadius: 1.2),
                with: .color(c(0xFCF3E4).opacity(0.85))
            )
            notice.fill(
                Path(roundedRect: CGRect(x: rect.minX + 5 + textWidth + 4.5, y: barY, width: actionWidth, height: 2.4), cornerRadius: 1.2),
                with: .color(c(0xF2A451).opacity(0.95))
            )
        }
    }

    private static func drawGlowDaySky(
        in ctx: inout GraphicsContext,
        rect: CGRect,
        p: GlowGuideSchematicPalette,
        ripplePhase: Double,
        maxRadius: Double
    ) {
        ctx.fill(Path(rect), with: .color(p.dayBg))

        // Elliptical wash matching SVG objectBoundingBox radialGradient.
        var wash = ctx
        let centerX = rect.minX + rect.width * 0.5
        let centerY = rect.minY + rect.height * 0.46
        wash.translateBy(x: centerX, y: centerY)
        wash.scaleBy(x: 1, y: rect.height / rect.width)
        let radius = rect.width * 0.62
        let gradient = Gradient(stops: [
            .init(color: p.dayWashA, location: 0),
            .init(color: p.dayWashB, location: 0.56),
            .init(color: p.dayBg.opacity(0), location: 1),
        ])
        let washRect = CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2)
        wash.fill(Path(ellipseIn: washRect), with: .radialGradient(gradient, center: .zero, startRadius: 0, endRadius: radius))

        let stars: [(CGFloat, CGFloat, CGFloat)] = [
            (0.22, 0.28, 1.6),
            (0.74, 0.24, 1.3),
            (0.32, 0.68, 1.4),
            (0.78, 0.72, 1.7),
            (0.18, 0.56, 1.1),
            (0.62, 0.34, 1.1),
            (0.54, 0.78, 1.2),
        ]
        for (fx, fy, r) in stars {
            let dot = CGRect(x: rect.minX + rect.width * fx - r, y: rect.minY + rect.height * fy - r, width: r * 2, height: r * 2)
            ctx.fill(Path(ellipseIn: dot), with: .color(p.dayStar.opacity(0.42)))
        }

        drawDayRipple(in: &ctx, center: CGPoint(x: rect.midX, y: rect.midY), phase: ripplePhase, maxRadius: maxRadius, lineWidth: 1.5, color: p.dayRipple)
        drawDayRipple(in: &ctx, center: CGPoint(x: rect.midX, y: rect.midY), phase: ripplePhase - 0.34, maxRadius: maxRadius, lineWidth: 1.2, color: p.dayRipple)
    }

    private static func drawDayRipple(
        in ctx: inout GraphicsContext,
        center: CGPoint,
        phase: Double,
        maxRadius: Double,
        lineWidth: CGFloat,
        color: Color
    ) {
        guard phase > 0, phase < 1 else { return }
        let radius = CGFloat(6 + GlowGuideEasing.easeOut(phase) * (maxRadius - 6))
        let alpha = sin(phase * Double.pi) * 0.62
        let ellipse = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        ctx.stroke(Path(ellipseIn: ellipse), with: .color(color.opacity(alpha)), lineWidth: lineWidth)
    }

    private static func drawGlowNightSky(in ctx: inout GraphicsContext, rect: CGRect, p: GlowGuideSchematicPalette) {
        ctx.fill(Path(rect), with: .color(p.nightBg))
        let stars: [(CGFloat, CGFloat, CGFloat, Double)] = [
            (0.16, 0.20, 1.10, 0.55),
            (0.34, 0.14, 0.90, 0.40),
            (0.68, 0.18, 1.20, 0.60),
            (0.84, 0.28, 0.95, 0.45),
            (0.20, 0.44, 1.00, 0.38),
            (0.82, 0.52, 1.10, 0.50),
            (0.28, 0.72, 0.90, 0.40),
            (0.72, 0.76, 1.00, 0.45),
        ]
        for (fx, fy, r, opacity) in stars {
            let dot = CGRect(x: rect.minX + rect.width * fx - r, y: rect.minY + rect.height * fy - r, width: r * 2, height: r * 2)
            ctx.fill(Path(ellipseIn: dot), with: .color(p.nightStar.opacity(opacity)))
        }
    }

    private static func drawLayer(in ctx: inout GraphicsContext, opacity: Double, _ draw: (inout GraphicsContext) -> Void) {
        let alpha = GlowGuideEasing.clamp(opacity, 0, 1)
        guard alpha > 0.001 else { return }
        var group = ctx
        if alpha >= 0.999 {
            draw(&group)
            return
        }
        group.opacity = alpha
        group.drawLayer { layer in
            draw(&layer)
        }
    }

    private static func drawCursor(
        in ctx: inout GraphicsContext,
        x: Double,
        y: Double,
        opacity: Double,
        scale: Double,
        ripplePhase: Double,
        onNight: Bool,
        p: GlowGuideSchematicPalette
    ) {
        drawLayer(in: &ctx, opacity: opacity) { layer in
            layer.translateBy(x: x, y: y)
            if ripplePhase > 0, ripplePhase < 1 {
                let r = CGFloat(2 + GlowGuideEasing.easeOut(ripplePhase) * 12)
                let a = (1 - ripplePhase) * 0.72
                let strokeColor = onNight ? p.touchStrokeNight : p.touchStrokeDay
                layer.stroke(
                    Path(ellipseIn: CGRect(x: -r, y: -r, width: r * 2, height: r * 2)),
                    with: .color(strokeColor.opacity(a)),
                    lineWidth: 1.5
                )
            }
            var ptr = layer
            ptr.scaleBy(x: scale, y: scale)
            ptr.fill(cursorPath, with: .color(p.cursorFill))
            ptr.stroke(
                cursorPath,
                with: .color(p.cursorStroke),
                style: StrokeStyle(lineWidth: 1.25, lineJoin: .round)
            )
        }
    }

    private static func drawKeycap(
        in ctx: inout GraphicsContext,
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        height: CGFloat,
        label: String,
        pressed: Double,
        p: GlowGuideSchematicPalette
    ) {
        let clamped = GlowGuideEasing.clamp(pressed, 0, 1)
        let dy = CGFloat(clamped * 2.0)
        let hit = clamped > 0.35

        let bevelRect = CGRect(x: x, y: y + 2.5, width: width, height: height)
        ctx.fill(Path(roundedRect: bevelRect, cornerRadius: 4.5), with: .color(p.keyBevel.opacity(1 - clamped * 0.55)))

        let capRect = CGRect(x: x, y: y + dy, width: width, height: height)
        let capPath = Path(roundedRect: capRect, cornerRadius: 4.5)
        ctx.fill(capPath, with: .color(hit ? p.keyHitBg : p.keyBg))
        ctx.stroke(capPath, with: .color(hit ? p.keyHitStroke : p.keyStroke), lineWidth: 1.1)

        if !label.isEmpty {
            let fontSize: CGFloat = label.count > 2 ? 8.5 : 10.5
            let text = Text(verbatim: label)
                .font(.system(size: fontSize, weight: .semibold))
                .foregroundStyle(hit ? p.keyHitInk : p.keyInk)
            let resolved = ctx.resolve(text)
            ctx.draw(resolved, at: CGPoint(x: x + width / 2, y: y + height / 2 + 0.5 + dy), anchor: .center)
        }
    }

    private static func drawKeycapRow(
        in ctx: inout GraphicsContext,
        centerX: CGFloat,
        y: CGFloat,
        labels: [String],
        pressed: Double,
        p: GlowGuideSchematicPalette
    ) {
        let height: CGFloat = 20
        let gap: CGFloat = 5
        let widths: [CGFloat] = labels.map { label in
            if label.count >= 6 { return 46 }
            if label.count >= 4 { return 34 }
            if label.count == 3 { return 28 }
            return 22
        }
        let total = widths.reduce(0, +) + gap * CGFloat(max(0, labels.count - 1))
        var cursorX = centerX - total / 2
        for (index, label) in labels.enumerated() {
            drawKeycap(in: &ctx, x: cursorX, y: y, width: widths[index], height: height, label: label, pressed: pressed, p: p)
            cursorX += widths[index] + gap
        }
    }

    // Drawn strictly outside the desktop shell so active-glow purity stays intact.
    private static func drawMicPip(in ctx: inout GraphicsContext, cx: CGFloat, cy: CGFloat, muted: Bool, p: GlowGuideSchematicPalette) {
        let pill = Path(roundedRect: CGRect(x: cx - 14, y: cy - 10, width: 28, height: 20), cornerRadius: 10)
        ctx.fill(pill, with: .color(muted ? p.pipBg : p.pipOnBg))
        ctx.stroke(pill, with: .color(muted ? p.pipStroke : p.pipOnStroke), lineWidth: 1.2)

        let ink = muted ? p.pipOffInk : p.pipOnInk
        let body = Path(roundedRect: CGRect(x: cx - 2.3, y: cy - 5.2, width: 4.6, height: 7.4), cornerRadius: 2.3)
        ctx.fill(body, with: .color(ink))

        var arc = Path()
        arc.addArc(center: CGPoint(x: cx, y: cy - 0.5), radius: 4.4, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: true)
        ctx.stroke(arc, with: .color(ink), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))

        var stem = Path()
        stem.move(to: CGPoint(x: cx, y: cy + 3.9))
        stem.addLine(to: CGPoint(x: cx, y: cy + 6.0))
        ctx.stroke(stem, with: .color(ink), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))

        if muted {
            var slash = Path()
            slash.move(to: CGPoint(x: cx - 5.8, y: cy + 5.6))
            slash.addLine(to: CGPoint(x: cx + 5.8, y: cy - 5.6))
            ctx.stroke(slash, with: .color(p.pipOffInk), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
        }
    }

    // Scene 1: macOS menu-bar sun icon -> dropdown -> full-screen day glow.
    private static func drawOpenMac(in ctx: inout GraphicsContext, p: GlowGuideSchematicPalette, t: Double, isStatic: Bool, microphoneDenied: Bool) {
        let rect = shellRect()
        let barHeight: CGFloat = 14
        let sunX = Double(rect.maxX - 18)
        let sunY = Double(rect.minY + barHeight / 2)
        let menuWidth: CGFloat = 54
        let menuHeight: CGFloat = 34
        let menuX = rect.maxX - menuWidth - 6
        let menuY = rect.minY + barHeight + 3
        let rowCenterX = Double(menuX + menuWidth * 0.52)
        let rowCenterY = Double(menuY + 8)

        let menuOpacity: Double
        let rowHitOpacity: Double
        let sunHaloOpacity: Double
        let glowOpacity: Double
        let ripplePhase: Double
        let cursorX: Double
        let cursorY: Double
        let cursorOpacity: Double
        let cursorScale: Double
        let cursorRipple: Double

        if isStatic {
            menuOpacity = 1
            rowHitOpacity = 1
            sunHaloOpacity = 1
            glowOpacity = 0
            ripplePhase = 0
            cursorX = rowCenterX
            cursorY = rowCenterY
            cursorOpacity = 1
            cursorScale = 0.96
            cursorRipple = 0.35
        } else {
            let move1 = GlowGuideEasing.easeInOut(GlowGuideEasing.inv(t, 0.08, 0.22))
            let click1 = GlowGuideEasing.inv(t, 0.22, 0.30)
            let menuIn = GlowGuideEasing.easeOut(GlowGuideEasing.inv(t, 0.24, 0.30))
            let move2 = GlowGuideEasing.easeInOut(GlowGuideEasing.inv(t, 0.30, 0.39))
            let click2 = GlowGuideEasing.inv(t, 0.39, 0.46)
            let openGlow = GlowGuideEasing.easeOut(GlowGuideEasing.inv(t, 0.43, 0.52))
            let reset = GlowGuideEasing.easeInOut(GlowGuideEasing.inv(t, 0.82, 0.90))

            let startX = Double(rect.minX + rect.width * 0.55)
            let startY = Double(rect.minY + rect.height * 0.52)
            cursorX = GlowGuideEasing.lerp(GlowGuideEasing.lerp(startX, sunX, move1), rowCenterX, move2)
            cursorY = GlowGuideEasing.lerp(GlowGuideEasing.lerp(startY, sunY, move1), rowCenterY, move2)
            cursorScale = ((click1 > 0 && click1 < 0.5) || (click2 > 0 && click2 < 0.5)) ? 0.88 : 1
            cursorOpacity = GlowGuideEasing.easeOut(GlowGuideEasing.inv(t, 0.05, 0.12)) * (1 - openGlow * 0.85) * (1 - reset)
            cursorRipple = click2 > 0 ? click2 : click1

            sunHaloOpacity = menuIn * (1 - openGlow)
            menuOpacity = menuIn * (1 - openGlow)
            rowHitOpacity = GlowGuideEasing.easeOut(GlowGuideEasing.inv(t, 0.34, 0.40))
            glowOpacity = openGlow * (1 - reset)
            ripplePhase = GlowGuideEasing.inv(t, 0.48, 0.82)
        }

        drawDesktopShell(in: &ctx, p: p) { screen, sh in
            screen.fill(Path(sh), with: .color(p.deskBg))
            let win = Path(roundedRect: CGRect(x: sh.minX + 28, y: sh.minY + 22, width: 102, height: 64), cornerRadius: 5)
            screen.fill(win, with: .color(p.deskWin))
            screen.stroke(win, with: .color(p.deskWinStroke), lineWidth: 1)
            screen.fill(Path(roundedRect: CGRect(x: sh.minX + 36, y: sh.minY + 32, width: 32, height: 4), cornerRadius: 2), with: .color(p.homeTile))
            screen.fill(Path(roundedRect: CGRect(x: sh.minX + 36, y: sh.minY + 42, width: 84, height: 22), cornerRadius: 3), with: .color(p.homeTile2))

            let bar = CGRect(x: sh.minX, y: sh.minY, width: sh.width, height: barHeight)
            screen.fill(Path(bar), with: .color(p.barBg))
            var divider = Path()
            divider.move(to: CGPoint(x: sh.minX, y: sh.minY + barHeight))
            divider.addLine(to: CGPoint(x: sh.maxX, y: sh.minY + barHeight))
            screen.stroke(divider, with: .color(p.barStroke), lineWidth: 0.9)

            if sunHaloOpacity > 0.001 {
                let halo = CGRect(x: sunX - 6.5, y: sunY - 6.5, width: 13, height: 13)
                screen.fill(Path(ellipseIn: halo), with: .color(p.menuHit.opacity(sunHaloOpacity)))
            }
            drawSunMark(in: &screen, cx: sunX, cy: sunY, size: 9.5, fill: p.ink)

            drawLayer(in: &screen, opacity: menuOpacity) { menu in
                let box = Path(roundedRect: CGRect(x: menuX, y: menuY, width: menuWidth, height: menuHeight), cornerRadius: 4.5)
                menu.fill(box, with: .color(p.menuBg))
                menu.stroke(box, with: .color(p.menuStroke), lineWidth: 1)
                if rowHitOpacity > 0.001 {
                    let hit = Path(roundedRect: CGRect(x: menuX + 3, y: menuY + 3, width: menuWidth - 6, height: 10), cornerRadius: 2.5)
                    menu.fill(hit, with: .color(p.menuHit.opacity(rowHitOpacity)))
                }
                menu.fill(Path(roundedRect: CGRect(x: menuX + 7, y: menuY + 6.5, width: 30, height: 3), cornerRadius: 1.5), with: .color(p.menuHitBar))
                var sep = Path()
                sep.move(to: CGPoint(x: menuX + 5, y: menuY + 16))
                sep.addLine(to: CGPoint(x: menuX + menuWidth - 5, y: menuY + 16))
                menu.stroke(sep, with: .color(p.barStroke), lineWidth: 0.7)
                menu.fill(Path(roundedRect: CGRect(x: menuX + 7, y: menuY + 20, width: 22, height: 2.8), cornerRadius: 1.4), with: .color(p.menuBar.opacity(0.7)))
                menu.fill(Path(roundedRect: CGRect(x: menuX + 7, y: menuY + 26, width: 32, height: 2.8), cornerRadius: 1.4), with: .color(p.menuBar.opacity(0.55)))
            }

            drawLayer(in: &screen, opacity: glowOpacity) { glow in
                let sky = GlowGuideScene.open.sky(t: t, isStatic: isStatic, microphoneDenied: microphoneDenied)
                drawGlowSky(in: &glow, sky, rect: sh, p: p, ripplePhase: ripplePhase, maxRadius: 54)
            }
        }

        drawCursor(in: &ctx, x: cursorX, y: cursorY, opacity: cursorOpacity, scale: cursorScale, ripplePhase: cursorRipple, onNight: false, p: p)
        drawKeycapRow(in: &ctx, centerX: 120, y: 148, labels: ["⌘", "G"], pressed: 0, p: p)
    }

    // Scene 2: voice (day) -> click middle or type -> typing (night) with muted external mic pip.
    private static func drawModeTypeDesktop(in ctx: inout GraphicsContext, p: GlowGuideSchematicPalette, t: Double, isStatic: Bool, microphoneDenied: Bool) {
        let nightOpacity: Double
        let isMuted: Bool
        let dayRipplePhase: Double
        let line1X: CGFloat
        let line1W: CGFloat
        let line2X: CGFloat
        let line2W: CGFloat
        let caretX: CGFloat
        let caretY: CGFloat
        let caretOpacity: Double
        let nightRippleCenter: CGPoint
        let nightRippleRadius: CGFloat
        let nightRippleOpacity: Double
        let k1Pressed: Double
        let k2Pressed: Double
        let k3Pressed: Double
        let cursorX: Double
        let cursorY: Double
        let cursorOpacity: Double
        let cursorScale: Double
        let cursorRipple: Double
        let cursorOnNight: Bool

        if isStatic {
            nightOpacity = 1
            isMuted = true
            dayRipplePhase = 0
            line1X = 92
            line1W = 56
            line2X = 104
            line2W = 32
            caretX = 139
            caretY = 74
            caretOpacity = 1
            nightRippleCenter = CGPoint(x: 120, y: 72)
            nightRippleRadius = 4
            nightRippleOpacity = 0
            k1Pressed = 0
            k2Pressed = 0.95
            k3Pressed = 0
            cursorX = 120
            cursorY = 74
            cursorOpacity = 0
            cursorScale = 1
            cursorRipple = 0
            cursorOnNight = true
        } else {
            let isNight = GlowGuideScene.typeInstead.isTyping(t: t)
            nightOpacity = isNight ? (1 - GlowGuideEasing.inv(t, 0.80, 0.86)) : 0
            isMuted = isNight || microphoneDenied
            if !isNight {
                dayRipplePhase = GlowGuideEasing.inv(t, 0.0, 0.28)
                line1X = 120
                line1W = 0
                line2X = 120
                line2W = 0
                caretX = 120
                caretY = 64
                caretOpacity = 0
                nightRippleCenter = CGPoint(x: 120, y: 72)
                nightRippleRadius = 4
                nightRippleOpacity = 0
                k1Pressed = 0
                k2Pressed = 0
                k3Pressed = 0
            } else {
                dayRipplePhase = 0
                let w1 = GlowGuideEasing.easeOut(GlowGuideEasing.inv(t, 0.30, 0.48)) * 68
                let w2 = GlowGuideEasing.easeOut(GlowGuideEasing.inv(t, 0.50, 0.64)) * 44
                line1W = CGFloat(w1)
                line1X = CGFloat(120 - w1 / 2)
                line2W = CGFloat(w2)
                line2X = CGFloat(120 - w2 / 2)
                let onLine2 = w2 > 0.5
                let cx = onLine2 ? 120 + w2 / 2 + 2 : 120 + w1 / 2 + 2
                let cy = onLine2 ? 74.0 : 64.0
                caretX = CGFloat(cx)
                caretY = CGFloat(cy)
                caretOpacity = sin(t * 40) > -0.25 ? 0.95 : 0.2
                let rph = GlowGuideEasing.inv(t, 0.34, 0.58)
                nightRippleCenter = CGPoint(x: cx, y: cy + 4)
                nightRippleRadius = CGFloat(4 + GlowGuideEasing.easeOut(rph) * 34)
                nightRippleOpacity = sin(rph * Double.pi) * 0.42
                k1Pressed = sin(GlowGuideEasing.inv(t, 0.30, 0.40) * Double.pi)
                k2Pressed = sin(GlowGuideEasing.inv(t, 0.40, 0.50) * Double.pi)
                k3Pressed = sin(GlowGuideEasing.inv(t, 0.50, 0.60) * Double.pi)
            }
            let move = GlowGuideEasing.easeInOut(GlowGuideEasing.inv(t, 0.14, 0.25))
            let click = GlowGuideEasing.inv(t, 0.25, 0.33)
            cursorX = GlowGuideEasing.lerp(154, 120, move)
            cursorY = GlowGuideEasing.lerp(96, 72, move)
            cursorOpacity = GlowGuideEasing.easeOut(GlowGuideEasing.inv(t, 0.10, 0.16))
                * (1 - GlowGuideEasing.easeOut(GlowGuideEasing.inv(t, 0.32, 0.40)))
            cursorScale = (click > 0 && click < 0.45) ? 0.88 : 1
            cursorRipple = click
            cursorOnNight = isNight || microphoneDenied
        }

        drawDesktopShell(in: &ctx, p: p) { screen, sh in
            // Voice, or a night already there when the microphone is refused.
            let base: GlowGuideSky = microphoneDenied ? .night : .day
            drawGlowSky(in: &screen, base, rect: sh, p: p, ripplePhase: dayRipplePhase, maxRadius: 52)
            drawLayer(in: &screen, opacity: nightOpacity) { night in
                drawGlowNightSky(in: &night, rect: sh, p: p)
                if nightRippleOpacity > 0.001 {
                    let r = nightRippleRadius
                    let ring = CGRect(x: nightRippleCenter.x - r, y: nightRippleCenter.y - r, width: r * 2, height: r * 2)
                    night.stroke(Path(ellipseIn: ring), with: .color(p.nightRipple.opacity(nightRippleOpacity)), lineWidth: 1.2)
                }
                if line1W > 0 {
                    night.fill(Path(roundedRect: CGRect(x: line1X, y: 66, width: line1W, height: 4), cornerRadius: 2), with: .color(p.nightText.opacity(0.9)))
                }
                if line2W > 0 {
                    night.fill(Path(roundedRect: CGRect(x: line2X, y: 76, width: line2W, height: 4), cornerRadius: 2), with: .color(p.nightText.opacity(0.72)))
                }
                if caretOpacity > 0.001 {
                    night.fill(Path(roundedRect: CGRect(x: caretX, y: caretY, width: 1.5, height: 9), cornerRadius: 0.75), with: .color(p.nightText.opacity(caretOpacity)))
                }
            }
        }

        drawKeycap(in: &ctx, x: 86, y: 148, width: 20, height: 18, label: "", pressed: k1Pressed, p: p)
        drawKeycap(in: &ctx, x: 110, y: 148, width: 20, height: 18, label: "", pressed: k2Pressed, p: p)
        drawKeycap(in: &ctx, x: 134, y: 148, width: 20, height: 18, label: "", pressed: k3Pressed, p: p)
        drawMicPip(in: &ctx, cx: 194, cy: 157, muted: isMuted, p: p)
        drawCursor(in: &ctx, x: cursorX, y: cursorY, opacity: cursorOpacity, scale: cursorScale, ripplePhase: cursorRipple, onNight: cursorOnNight, p: p)
    }

    // Scene 3: typing (night) -> click edge or ⌘⇧M -> voice (day) with active external mic pip.
    private static func drawModeVoiceDesktop(in ctx: inout GraphicsContext, p: GlowGuideSchematicPalette, t: Double, isStatic: Bool, microphoneDenied: Bool) {
        let rect = shellRect()
        let nightOpacity: Double
        let edgeOpacity: Double
        let isMuted: Bool
        let dayRipplePhase: Double
        let cursorX: Double
        let cursorY: Double
        let cursorOpacity: Double
        let cursorScale: Double
        let cursorRipple: Double
        let cursorOnNight: Bool

        if isStatic {
            nightOpacity = 1
            edgeOpacity = 0.78
            isMuted = microphoneDenied
            dayRipplePhase = 0
            cursorX = Double(rect.minX + 11)
            cursorY = Double(rect.minY + rect.height * 0.48)
            cursorOpacity = 1
            cursorScale = 0.94
            cursorRipple = 0.35
            cursorOnNight = true
        } else {
            let sky = GlowGuideScene.returnToVoice.sky(t: t, isStatic: false, microphoneDenied: microphoneDenied)
            let isDay = sky == .day
            nightOpacity = isDay ? 0 : 1
            isMuted = !isDay
            // Refused, the edge cue answers the click and gives way to the notice.
            let edgeFade = microphoneDenied ? 1 - GlowGuideEasing.easeOut(GlowGuideEasing.inv(t, 0.38, 0.46)) : (isDay ? 0 : 1)
            let edgeGlow = GlowGuideEasing.easeOut(GlowGuideEasing.inv(t, 0.14, 0.24)) * edgeFade
            edgeOpacity = edgeGlow * 0.82
            dayRipplePhase = isDay ? GlowGuideEasing.inv(t, 0.35, 0.78) : 0

            let move = GlowGuideEasing.easeInOut(GlowGuideEasing.inv(t, 0.16, 0.30))
            let click = GlowGuideEasing.inv(t, 0.30, 0.38)
            cursorX = GlowGuideEasing.lerp(Double(rect.minX + 56), Double(rect.minX + 10), move)
            cursorY = GlowGuideEasing.lerp(Double(rect.minY + 66), Double(rect.minY + 54), move)
            cursorOpacity = GlowGuideEasing.easeOut(GlowGuideEasing.inv(t, 0.10, 0.18))
                * (1 - GlowGuideEasing.easeOut(GlowGuideEasing.inv(t, 0.42, 0.52)))
            cursorScale = (click > 0 && click < 0.45) ? 0.88 : 1
            cursorRipple = click
            cursorOnNight = !isDay
        }

        drawDesktopShell(in: &ctx, p: p) { screen, sh in
            let base: GlowGuideSky = microphoneDenied ? .night : .day
            drawGlowSky(in: &screen, base, rect: sh, p: p, ripplePhase: dayRipplePhase, maxRadius: 54)
            drawLayer(in: &screen, opacity: nightOpacity) { night in
                drawGlowNightSky(in: &night, rect: sh, p: p)
                night.fill(Path(roundedRect: CGRect(x: 90, y: 66, width: 60, height: 4), cornerRadius: 2), with: .color(p.nightText.opacity(0.85)))
                night.fill(Path(roundedRect: CGRect(x: 102, y: 76, width: 36, height: 4), cornerRadius: 2), with: .color(p.nightText.opacity(0.68)))
                if edgeOpacity > 0.001 {
                    let edgeRect = CGRect(x: sh.minX + 8, y: sh.minY + 8, width: sh.width - 16, height: sh.height - 16)
                    night.stroke(Path(roundedRect: edgeRect, cornerRadius: 4), with: .color(p.edgeGlow.opacity(edgeOpacity)), lineWidth: 16)
                }
            }
            if GlowGuideScene.returnToVoice.showsAccessNotice(t: t, isStatic: isStatic, microphoneDenied: microphoneDenied) {
                let opacity = isStatic ? 1 : GlowGuideEasing.easeOut(GlowGuideEasing.inv(t, 0.38, 0.46))
                    * (1 - GlowGuideEasing.easeOut(GlowGuideEasing.inv(t, 0.72, 0.80)))
                drawAccessNotice(in: &screen, rect: CGRect(x: sh.midX - 36, y: sh.minY + 8, width: 72, height: 14), opacity: opacity)
            }
        }

        drawKeycapRow(in: &ctx, centerX: 108, y: 148, labels: ["⌘", "⇧", "M"], pressed: 0, p: p)
        drawMicPip(in: &ctx, cx: 194, cy: 157, muted: isMuted, p: p)
        drawCursor(in: &ctx, x: cursorX, y: cursorY, opacity: cursorOpacity, scale: cursorScale, ripplePhase: cursorRipple, onNight: cursorOnNight, p: p)
    }

    // Scene 4: hover top-right close control (or esc / ⌘W) -> dismiss back to desktop.
    private static func drawCloseDesktop(in ctx: inout GraphicsContext, p: GlowGuideSchematicPalette, t: Double, isStatic: Bool, microphoneDenied: Bool) {
        let rect = shellRect()
        let buttonX = Double(rect.maxX - 13)
        let buttonY = Double(rect.minY + 13)

        let glowOpacity: Double
        let closeOpacity: Double
        let dayRipplePhase: Double
        let cursorX: Double
        let cursorY: Double
        let cursorOpacity: Double
        let cursorScale: Double
        let cursorRipple: Double

        if isStatic {
            glowOpacity = 1
            closeOpacity = 1
            dayRipplePhase = 0
            cursorX = buttonX
            cursorY = buttonY
            cursorOpacity = 1
            cursorScale = 0.94
            cursorRipple = 0.3
        } else {
            let move = GlowGuideEasing.easeInOut(GlowGuideEasing.inv(t, 0.14, 0.32))
            let reveal = GlowGuideEasing.easeOut(GlowGuideEasing.inv(t, 0.24, 0.34))
            let click = GlowGuideEasing.inv(t, 0.36, 0.44)
            let dismiss = GlowGuideEasing.easeOut(GlowGuideEasing.inv(t, 0.40, 0.50))
            let reset = GlowGuideEasing.easeInOut(GlowGuideEasing.inv(t, 0.80, 0.92))

            glowOpacity = GlowGuideEasing.clamp((1 - dismiss) + reset * dismiss, 0, 1)
            closeOpacity = reveal * (1 - dismiss)
            dayRipplePhase = GlowGuideEasing.inv(t, 0.0, 0.30)
            cursorX = GlowGuideEasing.lerp(Double(rect.minX + 116), buttonX, move)
            cursorY = GlowGuideEasing.lerp(Double(rect.minY + 62), buttonY, move)
            cursorOpacity = GlowGuideEasing.easeOut(GlowGuideEasing.inv(t, 0.10, 0.16))
                * (1 - GlowGuideEasing.easeOut(GlowGuideEasing.inv(t, 0.46, 0.56)))
            cursorScale = (click > 0 && click < 0.45) ? 0.86 : 1
            cursorRipple = click
        }

        drawDesktopShell(in: &ctx, p: p) { screen, sh in
            screen.fill(Path(sh), with: .color(p.deskBg))
            let win = Path(roundedRect: CGRect(x: sh.minX + 28, y: sh.minY + 22, width: 102, height: 64), cornerRadius: 5)
            screen.fill(win, with: .color(p.deskWin))
            screen.stroke(win, with: .color(p.deskWinStroke), lineWidth: 1)
            screen.fill(Path(roundedRect: CGRect(x: sh.minX + 36, y: sh.minY + 34, width: 34, height: 4), cornerRadius: 2), with: .color(p.homeTile))

            drawLayer(in: &screen, opacity: glowOpacity) { glow in
                let sky = GlowGuideScene.finish.sky(t: t, isStatic: isStatic, microphoneDenied: microphoneDenied)
                drawGlowSky(in: &glow, sky, rect: sh, p: p, ripplePhase: dayRipplePhase, maxRadius: 48)
                drawLayer(in: &glow, opacity: closeOpacity) { btn in
                    let circle = Path(ellipseIn: CGRect(x: buttonX - 7.5, y: buttonY - 7.5, width: 15, height: 15))
                    btn.fill(circle, with: .color(GlowPalette.color(0xFEFCF7)))
                    btn.stroke(circle, with: .color(GlowPalette.color(0xD5C6AA)), lineWidth: 1)
                    var cross = Path()
                    cross.move(to: CGPoint(x: buttonX - 2.8, y: buttonY - 2.8))
                    cross.addLine(to: CGPoint(x: buttonX + 2.8, y: buttonY + 2.8))
                    cross.move(to: CGPoint(x: buttonX + 2.8, y: buttonY - 2.8))
                    cross.addLine(to: CGPoint(x: buttonX - 2.8, y: buttonY + 2.8))
                    btn.stroke(cross, with: .color(GlowPalette.color(0x1A1A1A)), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                }
            }
        }

        let onNight = microphoneDenied && glowOpacity > 0.5
        drawCursor(in: &ctx, x: cursorX, y: cursorY, opacity: cursorOpacity, scale: cursorScale, ripplePhase: cursorRipple, onNight: onNight, p: p)
        drawKeycapRow(in: &ctx, centerX: 120, y: 148, labels: ["esc", "⌘W"], pressed: 0, p: p)
    }
}

private struct GlowGuidePrimaryButtonStyle: ButtonStyle {
    let theme: GlowGuideTheme
    let isHovered: Bool
    let isFocused: Bool

    func makeBody(configuration: Configuration) -> some View {
        let fill = (configuration.isPressed || isHovered) ? theme.accentHover : theme.accent
        configuration.label
            .font(.system(size: 15.5, weight: .semibold))
            .foregroundStyle(theme.accentInk)
            .padding(.horizontal, 24)
            .frame(minWidth: 120, minHeight: 46)
            .background(fill, in: Capsule())
            .overlay {
                if isFocused {
                    Capsule()
                        .inset(by: -2)
                        .stroke(theme.accentLine, lineWidth: 2)
                }
            }
            .contentShape(Capsule())
    }
}

// Mirrors NightWindowVisibility so hidden, minimized, or occluded windows stop ticking.
private struct GlowGuideVisibilityObserver: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: Probe, context: Context) {
        view.onChange = onChange
    }

    static func dismantleNSView(_ view: Probe, coordinator: ()) {
        view.stop()
    }

    final class Probe: NSView {
        var onChange: ((Bool) -> Void)?
        private var tokens: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            tokens.forEach(NotificationCenter.default.removeObserver)
            tokens = []
            if let window {
                let names: [Notification.Name] = [
                    NSWindow.didChangeOcclusionStateNotification,
                    NSWindow.didMiniaturizeNotification,
                    NSWindow.didDeminiaturizeNotification,
                    NSWindow.willCloseNotification,
                ]
                for name in names {
                    tokens.append(
                        NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                            MainActor.assumeIsolated { self?.refresh() }
                        }
                    )
                }
            }
            refresh()
        }

        func refresh() {
            let shown = window.map { $0.isVisible && !$0.isMiniaturized && $0.occlusionState.contains(.visible) } ?? false
            Task { @MainActor [weak self] in
                self?.onChange?(shown)
            }
        }

        func stop() {
            tokens.forEach(NotificationCenter.default.removeObserver)
            tokens = []
            onChange = nil
        }
    }
}

struct GlowGuide: View {
    private enum FocusField: Hashable {
        case pause
        case tile(Int)
        case cta
    }

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var playback: GlowGuidePlayback
    @State private var hoveredTile: Int?
    @State private var pauseHovered = false
    @State private var ctaHovered = false
    @State private var failed = false
    @FocusState private var focused: FocusField?

    let microphoneDenied: Bool
    let proceed: () -> Bool

    init(context: GlowGuideContext, microphoneDenied: Bool, proceed: @escaping () -> Bool) {
        self._playback = State(initialValue: GlowGuidePlayback(context: context))
        self.microphoneDenied = microphoneDenied
        self.proceed = proceed
    }

    private var dark: Bool { scheme == .dark }
    private var theme: GlowGuideTheme { GlowGuideTheme(dark: dark) }

    var body: some View {
        let gutter = GlowGuideLayout.focusRingGutter
        VStack(alignment: .leading, spacing: 0) {
            headerRow
                .padding(.bottom, 6)

            ViewThatFits(in: .vertical) {
                bodyContent
                    .padding(.horizontal, gutter)
                    .padding(.vertical, gutter)
                    .fixedSize(horizontal: false, vertical: true)
                ScrollView(.vertical) {
                    bodyContent
                        .padding(.horizontal, gutter)
                        .padding(.vertical, gutter)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .padding(.horizontal, -gutter)
            .padding(.vertical, -gutter)

            if failed {
                Text(GlowGuideCopy.saveFailed)
                    .font(.system(size: 12.5))
                    .foregroundStyle(GlowPalette.danger(dark: dark))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 10)
            }

            HStack {
                Spacer(minLength: 0)
                Button {
                    failed = !proceed()
                } label: {
                    Text(GlowGuideCopy.cta)
                }
                .buttonStyle(GlowGuidePrimaryButtonStyle(theme: theme, isHovered: ctaHovered, isFocused: focused == .cta))
                .focusEffectDisabled()
                .focused($focused, equals: .cta)
                .onHover { ctaHovered = $0 }
                .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 16)
        }
        .padding(.top, 22)
        .padding(.horizontal, 24)
        .padding(.bottom, 20)
        .frame(
            minWidth: GlowGuideLayout.minCardWidth,
            idealWidth: GlowGuideLayout.maxCardWidth,
            maxWidth: GlowGuideLayout.maxCardWidth,
            alignment: .leading
        )
        .foregroundStyle(theme.ink)
        .background(theme.bg, in: RoundedRectangle(cornerRadius: GlowGuideLayout.cardCornerRadius))
        .overlay(
            RoundedRectangle(cornerRadius: GlowGuideLayout.cardCornerRadius)
                .stroke(theme.line2, lineWidth: 1)
        )
        .background(GlowGuideVisibilityObserver { playback.setVisible($0) })
        .onChange(of: reduceMotion) { _, enabled in
            if enabled {
                playback.clearAnchor()
            }
        }
        .onDisappear {
            playback.setVisible(false)
        }
    }

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(GlowGuideCopy.title)
                .font(.system(size: 20, weight: .bold))
                .tracking(-0.2)
                .foregroundStyle(theme.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if playback.showsPauseToggle(reduceMotion: reduceMotion) {
                Button {
                    playback.togglePause(reduceMotion: reduceMotion)
                } label: {
                    ZStack {
                        Circle()
                            .fill(theme.stage)
                            .frame(width: 28, height: 28)
                            .overlay(
                                Circle().stroke(pauseHovered ? theme.accentLine : theme.line2, lineWidth: 1)
                            )
                            .overlay {
                                if focused == .pause {
                                    Circle()
                                        .inset(by: -2)
                                        .stroke(theme.accentLine, lineWidth: 2)
                                }
                            }
                        Image(systemName: playback.userPaused ? "play.fill" : "pause.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(pauseHovered ? theme.ink : theme.soft)
                    }
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .focused($focused, equals: .pause)
                .onHover { pauseHovered = $0 }
                .padding(.vertical, -10)
                .padding(.trailing, -10)
                .accessibilityLabel(GlowGuideCopy.motionToggleAccessibility(paused: playback.userPaused))
            }
        }
    }

    private var bodyContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(GlowGuideCopy.body(microphoneDenied: microphoneDenied))
                .font(.system(size: 13.5))
                .lineSpacing(3)
                .foregroundStyle(theme.soft)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 11)

            Grid(horizontalSpacing: GlowGuideLayout.tileGap, verticalSpacing: GlowGuideLayout.tileGap) {
                GridRow {
                    tileButton(at: 0)
                    tileButton(at: 1)
                }
                GridRow {
                    tileButton(at: 2)
                    tileButton(at: 3)
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text(GlowGuideCopy.footerShortcuts)
                    .fixedSize(horizontal: false, vertical: true)
                Text(GlowGuideCopy.footerExit)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: 12))
            .lineSpacing(2)
            .foregroundStyle(theme.faint)
            .padding(.top, 10)
        }
    }

    @ViewBuilder
    private func tileButton(at index: Int) -> some View {
        if playback.scenes.indices.contains(index) {
            let scene = playback.scenes[index]
            let isActive = playback.showsActiveBorder(at: index, reduceMotion: reduceMotion)
            let isHighlighted = isActive || hoveredTile == index
            let isFocused = focused == .tile(index)

            Button {
                playback.activateTile(at: index, reduceMotion: reduceMotion)
            } label: {
                VStack(spacing: 4) {
                    tileStage(scene, at: index)
                    Text(scene.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.ink)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(scene.caption)
                        .font(.system(size: 12))
                        .lineSpacing(1.5)
                        .foregroundStyle(theme.soft)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 6)
                .padding(.horizontal, 8)
                .padding(.bottom, 9)
                .frame(maxWidth: .infinity, minHeight: 44, maxHeight: .infinity, alignment: .top)
                .background(theme.stage, in: RoundedRectangle(cornerRadius: GlowGuideLayout.tileCornerRadius))
                .overlay(
                    RoundedRectangle(cornerRadius: GlowGuideLayout.tileCornerRadius)
                        .stroke(isHighlighted ? theme.accentLine : theme.line, lineWidth: 1.5)
                )
                .overlay {
                    if isFocused {
                        RoundedRectangle(cornerRadius: GlowGuideLayout.tileCornerRadius + 2)
                            .inset(by: -2)
                            .stroke(theme.accentLine, lineWidth: 2)
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: GlowGuideLayout.tileCornerRadius))
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .focused($focused, equals: .tile(index))
            .onHover { entering in
                if entering {
                    hoveredTile = index
                    playback.hoverTile(at: index)
                } else if hoveredTile == index {
                    hoveredTile = nil
                }
            }
            .accessibilityAddTraits(isActive ? .isSelected : [])
            .accessibilityValue(scene.micAccessibilityValue(microphoneDenied: microphoneDenied) ?? "")
        }
    }

    @ViewBuilder
    private func tileStage(_ scene: GlowGuideScene, at index: Int) -> some View {
        let isStatic = playback.isStatic(at: index, reduceMotion: reduceMotion)
        let ticking = playback.isTicking(reduceMotion: reduceMotion)
        if isStatic {
            Canvas { context, size in
                GlowGuideRenderer.draw(scene, in: &context, size: size, t: 0, isStatic: true, microphoneDenied: microphoneDenied, dark: dark)
            }
            .frame(maxWidth: .infinity)
            .frame(height: GlowGuideLayout.stageHeight)
            .accessibilityHidden(true)
        } else {
            TimelineView(.animation(paused: !ticking)) { timeline in
                let t = playback.normalizedTime(at: timeline.date, reduceMotion: reduceMotion)
                Canvas { context, size in
                    GlowGuideRenderer.draw(scene, in: &context, size: size, t: t, isStatic: false, microphoneDenied: microphoneDenied, dark: dark)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: GlowGuideLayout.stageHeight)
            .accessibilityHidden(true)
        }
    }
}
