// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import SetupChrome

@Suite("NightSky — GPU aurora compositing and cache invariants")
@MainActor
struct NightSkyTests {
    private static let riseMinutes: Double = 7 * 60
    private static let setMinutes: Double = 17 * 60
    private static let midnightMinute: Double = 0
    private static let nonAuroraNightMinute: Double = 20 * 60
    private static let nightFrame = NightFrame(t: -0.5, night: 1.0, weight: 0.0, glows: [])

    private static let denver = TimeZone(identifier: "America/Denver")!
    private static let noon = Date(timeIntervalSince1970: 1_790_190_000) // 2026-09-23 13:00 MDT
    private static let oneAM = Date(timeIntervalSince1970: 1_790_146_800) // 2026-09-23 01:00 MDT

    init() {
        _ = NSApplication.shared
    }

    @Test func layersSeparateAuroraFromStarsAndInvalidateOnInputChanges() throws {
        let size = CGSize(width: 121, height: 163)
        let cache = NightSkyCache()

        let first = cache.layers(
            size: size, scale: 2, frame: Self.nightFrame,
            rise: Self.riseMinutes, set: Self.setMinutes, minute: Self.midnightMinute,
            dark: true, still: false, watch: false
        )
        let second = cache.layers(
            size: size, scale: 2, frame: Self.nightFrame,
            rise: Self.riseMinutes, set: Self.setMinutes, minute: Self.midnightMinute,
            dark: true, still: false, watch: false
        )

        let aurora = try #require(first.aurora, "expected aurora layer during solar midnight window")
        #expect(aurora.width == Int(ceil(size.width / 4)))
        #expect(aurora.height == Int(ceil(size.height / 4)))
        #expect(aurora.colorSpace?.name == CGColorSpace.sRGB)
        #expect(first.stars.width == Int(ceil(size.width * 2)))
        #expect(first.stars.height == Int(ceil(size.height * 2)))
        #expect(first.stars === second.stars, "cache hit must reuse stars CGImage")
        #expect(first.aurora === second.aurora, "cache hit must reuse aurora CGImage")

        // Negative twin: stars layer itself must not carry aurora pixels while paintStatic does.
        let starsPixels = Self.rgbaBytes(of: first.stars)
        let combinedCtx = NightSky.context(first.stars.width, first.stars.height)
        combinedCtx.scaleBy(x: 2, y: 2)
        cache.engine(size).paintStatic(
            combinedCtx, frame: Self.nightFrame,
            rise: Self.riseMinutes, set: Self.setMinutes, minute: Self.midnightMinute,
            dark: true, still: false, watch: false
        )
        let combinedImage = try #require(combinedCtx.makeImage())
        let combinedPixels = Self.rgbaBytes(of: combinedImage)
        #expect(Self.auroraGreenDominantCount(starsPixels) == 0, "stars layer must not carry aurora pixels")
        #expect(Self.auroraGreenDominantCount(combinedPixels) > 500, "reference paintStatic must carry aurora pixels")

        // Minute change invalidates both layers and steps aurora pixels when animated.
        let nextMinute = cache.layers(
            size: size, scale: 2, frame: Self.nightFrame,
            rise: Self.riseMinutes, set: Self.setMinutes, minute: Self.midnightMinute + 1,
            dark: true, still: false, watch: false
        )
        let nextAurora = try #require(nextMinute.aurora)
        #expect(first.stars !== nextMinute.stars)
        #expect(aurora !== nextAurora)
        #expect(Self.rgbaBytes(of: aurora) != Self.rgbaBytes(of: nextAurora))

        // Scale change (1x -> 2x and 2x -> 1x) invalidates both layers and updates stars pixel size.
        let scale1 = cache.layers(
            size: size, scale: 1, frame: Self.nightFrame,
            rise: Self.riseMinutes, set: Self.setMinutes, minute: Self.midnightMinute + 1,
            dark: true, still: false, watch: false
        )
        let scale1Aurora = try #require(scale1.aurora)
        #expect(scale1.stars !== nextMinute.stars)
        #expect(scale1Aurora !== nextAurora)
        #expect(scale1.stars.width == Int(ceil(size.width)))
        #expect(scale1.stars.height == Int(ceil(size.height)))
        let scale2Again = cache.layers(
            size: size, scale: 2, frame: Self.nightFrame,
            rise: Self.riseMinutes, set: Self.setMinutes, minute: Self.midnightMinute + 1,
            dark: true, still: false, watch: false
        )
        #expect(scale2Again.stars !== scale1.stars)
        #expect(scale2Again.aurora !== scale1.aurora)
        #expect(scale2Again.stars.width == scale1.stars.width * 2)
        #expect(scale2Again.stars.height == scale1.stars.height * 2)

        // Size change invalidates both layers and updates both pixel dimensions.
        let biggerSize = CGSize(width: 129, height: 171)
        let resized = cache.layers(
            size: biggerSize, scale: 2, frame: Self.nightFrame,
            rise: Self.riseMinutes, set: Self.setMinutes, minute: Self.midnightMinute + 1,
            dark: true, still: false, watch: false
        )
        let resizedAurora = try #require(resized.aurora)
        #expect(resized.stars !== scale2Again.stars)
        #expect(resizedAurora !== scale2Again.aurora)
        #expect(resized.stars.width == Int(ceil(biggerSize.width * 2)))
        #expect(resized.stars.height == Int(ceil(biggerSize.height * 2)))
        #expect(resizedAurora.width == Int(ceil(biggerSize.width / 4)))
        #expect(resizedAurora.height == Int(ceil(biggerSize.height / 4)))

        // Outside the aurora window, aurora layer is nil.
        let quiet = cache.layers(
            size: size, scale: 2, frame: Self.nightFrame,
            rise: Self.riseMinutes, set: Self.setMinutes, minute: Self.nonAuroraNightMinute,
            dark: true, still: false, watch: false
        )
        #expect(quiet.aurora == nil)
    }

    @Test func stillAndWatchPhaseContract() throws {
        let size = CGSize(width: 121, height: 163)
        let cacheStill = NightSkyCache()
        let stillA = try #require(cacheStill.layers(
            size: size, scale: 2, frame: Self.nightFrame,
            rise: Self.riseMinutes, set: Self.setMinutes, minute: Self.midnightMinute,
            dark: true, still: true, watch: false
        ).aurora)
        let stillB = try #require(cacheStill.layers(
            size: size, scale: 2, frame: Self.nightFrame,
            rise: Self.riseMinutes, set: Self.setMinutes, minute: Self.midnightMinute + 2,
            dark: true, still: true, watch: false
        ).aurora)
        #expect(
            Self.rgbaBytes(of: stillA) == Self.rgbaBytes(of: stillB),
            "still: true, watch: false must hold aurora phase fixed across minutes"
        )

        let cacheWatch = NightSkyCache()
        let watchA = try #require(cacheWatch.layers(
            size: size, scale: 2, frame: Self.nightFrame,
            rise: Self.riseMinutes, set: Self.setMinutes, minute: Self.midnightMinute,
            dark: true, still: true, watch: true
        ).aurora)
        let watchB = try #require(cacheWatch.layers(
            size: size, scale: 2, frame: Self.nightFrame,
            rise: Self.riseMinutes, set: Self.setMinutes, minute: Self.midnightMinute + 2,
            dark: true, still: true, watch: true
        ).aurora)
        #expect(
            Self.rgbaBytes(of: watchA) != Self.rgbaBytes(of: watchB),
            "still: true, watch: true must step aurora phase across minutes matching paintStatic"
        )
    }

    @Test func nightSkyViewRendersWithCacheWiringAndPixelParityAcrossDarkAndScale() throws {
        let size = CGSize(width: 121, height: 163)
        let expectedStill = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            || ProcessInfo.processInfo.isLowPowerModeEnabled

        for scale in [1.0, 2.0] {
            for dark in [true, false] {
                let cache = NightSkyCache()
                // 1. Prime cache with a different minute at the same size; rendering NightSkyView
                // at midnightMinute must evict that entry via cache.layers(...) (falsifies bypass).
                let stale = cache.layers(
                    size: size, scale: scale, frame: Self.nightFrame,
                    rise: Self.riseMinutes, set: Self.setMinutes, minute: Self.midnightMinute + 1,
                    dark: dark, still: expectedStill, watch: false
                )
                let staleAurora = try #require(stale.aurora)

                let view = NightSkyView(
                    cache: cache,
                    size: size,
                    frame: Self.nightFrame,
                    rise: Self.riseMinutes,
                    set: Self.setMinutes,
                    minute: Self.midnightMinute,
                    dark: dark,
                    watch: false,
                    visible: true,
                    ownsClock: false
                )
                .environment(\.displayScale, scale)

                let renderer = ImageRenderer(content: view)
                renderer.scale = scale
                let rendered = try #require(renderer.cgImage)
                #expect(rendered.width == Int(ceil(size.width * scale)))
                #expect(rendered.height == Int(ceil(size.height * scale)))

                let requeryStale = cache.layers(
                    size: size, scale: scale, frame: Self.nightFrame,
                    rise: Self.riseMinutes, set: Self.setMinutes, minute: Self.midnightMinute + 1,
                    dark: dark, still: expectedStill, watch: false
                )
                #expect(requeryStale.stars !== stale.stars)
                #expect(requeryStale.aurora !== staleAurora)

                // 2. Pre-populate the exact midnightMinute entry; rendering NightSkyView again
                // must hit that cached key verbatim (falsifies any scale/still/key mismatch).
                let preloaded = cache.layers(
                    size: size, scale: scale, frame: Self.nightFrame,
                    rise: Self.riseMinutes, set: Self.setMinutes, minute: Self.midnightMinute,
                    dark: dark, still: expectedStill, watch: false
                )
                let preloadedAurora = try #require(preloaded.aurora)
                #expect(preloadedAurora.width == Int(ceil(size.width / 4)))
                #expect(preloadedAurora.height == Int(ceil(size.height / 4)))

                let secondRenderer = ImageRenderer(content: view)
                secondRenderer.scale = scale
                _ = try #require(secondRenderer.cgImage)

                let afterRender = cache.layers(
                    size: size, scale: scale, frame: Self.nightFrame,
                    rise: Self.riseMinutes, set: Self.setMinutes, minute: Self.midnightMinute,
                    dark: dark, still: expectedStill, watch: false
                )
                #expect(afterRender.stars === preloaded.stars)
                #expect(afterRender.aurora === preloadedAurora)

                let refCtx = NightSky.context(rendered.width, rendered.height)
                refCtx.scaleBy(x: scale, y: scale)
                cache.engine(size).paintStatic(
                    refCtx, frame: Self.nightFrame,
                    rise: Self.riseMinutes, set: Self.setMinutes, minute: Self.midnightMinute,
                    dark: dark, still: expectedStill, watch: false
                )
                let reference = try #require(refCtx.makeImage())

                let actualBytes = Self.rgbaBytes(of: rendered)
                let refBytes = Self.rgbaBytes(of: reference)
                #expect(actualBytes.count == refBytes.count)

                let actualCentroidY = try #require(
                    Self.auroraCentroidY(actualBytes, width: rendered.width, height: rendered.height),
                    "rendered NightSkyView must contain aurora pixels (dark=\(dark), scale=\(scale))"
                )
                let refCentroidY = try #require(
                    Self.auroraCentroidY(refBytes, width: rendered.width, height: rendered.height)
                )
                #expect(
                    abs(actualCentroidY - refCentroidY) <= 2.0,
                    "aurora vertical centroid drift \(actualCentroidY) vs \(refCentroidY) (dark=\(dark), scale=\(scale))"
                )

                let (meanDiff, maxDiff) = Self.channelDelta(actualBytes, refBytes)
                #expect(meanDiff < 1.5, "mean channel delta \(meanDiff) (dark=\(dark), scale=\(scale))")
                #expect(maxDiff <= 24, "max channel delta \(maxDiff) (dark=\(dark), scale=\(scale))")
            }
        }

        // Negative twin: outside the aurora window, view draws stars matching paintStatic with zero aurora pixels.
        let quietScale = 2.0
        let quietCache = NightSkyCache()
        let quietView = NightSkyView(
            cache: quietCache,
            size: size,
            frame: Self.nightFrame,
            rise: Self.riseMinutes,
            set: Self.setMinutes,
            minute: Self.nonAuroraNightMinute,
            dark: true,
            watch: false,
            visible: true,
            ownsClock: false
        )
        .environment(\.displayScale, quietScale)

        let quietRenderer = ImageRenderer(content: quietView)
        quietRenderer.scale = quietScale
        let quietRendered = try #require(quietRenderer.cgImage)
        let quietActual = Self.rgbaBytes(of: quietRendered)

        let quietRefCtx = NightSky.context(quietRendered.width, quietRendered.height)
        quietRefCtx.scaleBy(x: quietScale, y: quietScale)
        quietCache.engine(size).paintStatic(
            quietRefCtx, frame: Self.nightFrame,
            rise: Self.riseMinutes, set: Self.setMinutes, minute: Self.nonAuroraNightMinute,
            dark: true, still: expectedStill, watch: false
        )
        let quietRef = Self.rgbaBytes(of: try #require(quietRefCtx.makeImage()))

        #expect(Self.auroraGreenDominantCount(quietActual) == 0)
        #expect(Self.warmStarPixelCount(quietActual) > 0, "stars must still render when aurora is nil")
        let (quietMean, quietMax) = Self.channelDelta(quietActual, quietRef)
        #expect(quietMean < 1.5, "non-aurora mean delta \(quietMean)")
        #expect(quietMax <= 24, "non-aurora max delta \(quietMax)")
    }

    @Test func sunArcBackgroundViewRendersAuroraInAppKitHostingView() throws {
        let size = CGSize(width: 720, height: 500)

        func greenCount(date: Date, appearance: NSAppearance.Name) throws -> Int {
            let view = SunArcBackgroundView(fixedDate: date, timeZone: Self.denver)
                .frame(width: size.width, height: size.height)
            let host = NSHostingView(rootView: view)
            host.appearance = NSAppearance(named: appearance)
            host.frame = NSRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let cgImage = try #require(rep.cgImage)
            return Self.auroraGreenDominantCount(Self.rgbaBytes(of: cgImage))
        }

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let nightGreen = try greenCount(date: Self.oneAM, appearance: appearance)
            #expect(nightGreen > 500, "expected aurora pixels at 1 AM for \(appearance.rawValue), got \(nightGreen)")
            let noonGreen = try greenCount(date: Self.noon, appearance: appearance)
            #expect(noonGreen == 0, "expected 0 aurora pixels at noon for \(appearance.rawValue), got \(noonGreen)")
        }
    }

    private static func rgbaBytes(of image: CGImage) -> [UInt8] {
        let width = image.width
        let height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { ptr in
            let ctx = CGContext(
                data: ptr.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: NightSky.sRGB,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return bytes
    }

    private static func channelDelta(_ a: [UInt8], _ b: [UInt8]) -> (mean: Double, max: Int) {
        var total = 0
        var maxDiff = 0
        for i in 0..<a.count {
            let d = abs(Int(a[i]) - Int(b[i]))
            total += d
            if d > maxDiff { maxDiff = d }
        }
        return (Double(total) / Double(a.count), maxDiff)
    }

    /// Counts pixels where green exceeds red (aurora tint 0x6CF0A8 vs warm yellow stars 0xFFCC33 and warm ground).
    private static func auroraGreenDominantCount(_ rgba: [UInt8]) -> Int {
        var count = 0
        for i in stride(from: 0, to: rgba.count, by: 4) {
            let r = Int(rgba[i]), g = Int(rgba[i + 1]), a = Int(rgba[i + 3])
            if a > 4 && g > r + 4 { count += 1 }
        }
        return count
    }

    /// Counts warm star pixels (0xFFCC33 -> red substantially above blue).
    private static func warmStarPixelCount(_ rgba: [UInt8]) -> Int {
        var count = 0
        for i in stride(from: 0, to: rgba.count, by: 4) {
            let r = Int(rgba[i]), b = Int(rgba[i + 2]), a = Int(rgba[i + 3])
            if a > 20 && r > b + 20 { count += 1 }
        }
        return count
    }

    private static func auroraCentroidY(_ rgba: [UInt8], width: Int, height: Int) -> Double? {
        var weightedY = 0.0
        var totalWeight = 0.0
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                let r = Int(rgba[i]), g = Int(rgba[i + 1]), a = Int(rgba[i + 3])
                if a > 4 && g > r + 4 {
                    let w = Double(g - r)
                    weightedY += Double(y) * w
                    totalWeight += w
                }
            }
        }
        guard totalWeight > 0 else { return nil }
        return weightedY / totalWeight
    }
}
