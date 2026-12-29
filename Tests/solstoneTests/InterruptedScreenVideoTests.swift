// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import solstone

/// What is readable in a screen file when nothing got to finish it.
struct InterruptedScreenVideoTests {
    private static let width = 320
    private static let height = 240

    @Test(arguments: [(frames: 3, atLeast: 1), (frames: 12, atLeast: 6)])
    func aFileStillBeingWrittenReadsBackMostOfItsFrames(_ shape: (frames: Int, atLeast: Int)) async throws {
        let root = try makeTempDirectory("video-interrupted-\(shape.frames)")
        defer { try? FileManager.default.removeItem(at: root) }
        let writer = try makeWriter(root.appendingPathComponent("screen.mp4"))
        try await append(shape.frames, to: writer)

        let copy = try await interruptedCopy(of: root.appendingPathComponent("screen.mp4"), in: root, atLeast: shape.atLeast)
        #expect(copy.decoded >= shape.atLeast)
        #expect(copy.decoded <= shape.frames)
        #expect(copy.seconds > 0)
        _ = await finish(writer)
    }

    @Test(arguments: [1, 12])
    func aFinishedFileReadsBackEveryFrame(_ frames: Int) async throws {
        let root = try makeTempDirectory("video-finished-\(frames)")
        defer { try? FileManager.default.removeItem(at: root) }
        let writer = try makeWriter(root.appendingPathComponent("screen.mp4"))
        try await append(frames, to: writer)
        let (url, written) = try await finish(writer).get()

        let read = try await read(url)
        #expect(written > 0)
        #expect(read.decoded == written)
        #expect(read.seconds > 0)
    }

    @Test func aLeftoverFolderKeepsItsReadableScreenBesideLongerAudio() async throws {
        let root = try makeTempDirectory("video-leftover")
        defer { try? FileManager.default.removeItem(at: root) }
        let writer = try makeWriter(root.appendingPathComponent("open.mp4"))
        try await append(3, to: writer)
        let interrupted = try await interruptedCopy(of: root.appendingPathComponent("open.mp4"), in: root, atLeast: 1)

        let (final, key) = try await finishLeftover(root: root) {
            try FileManager.default.copyItem(at: interrupted.url, to: $0)
        }
        #expect(key == "120000_6")
        let screen = final.appendingPathComponent("\(key)_display_42_screen.mp4")
        #expect(try await read(screen).decoded == interrupted.decoded)
        #expect(IngestAcknowledgment.isUploadMediaName(screen.lastPathComponent, segment: key))
        _ = await finish(writer)
    }

    // MARK: - Helpers

    private struct Readback { let url: URL; let decoded: Int; let seconds: Double }
    /// Thrown rather than recorded, because a copy taken mid-write may be read again.
    private struct Unreadable: Error {}

    private func makeWriter(_ url: URL) throws -> VideoWriter {
        try VideoWriter.create(url: url, width: Self.width, height: Self.height, frameRate: 1, duration: nil)
    }

    private func finish(_ writer: VideoWriter) async -> Result<(URL, Int), Error> {
        await withCheckedContinuation { continuation in
            writer.finish { continuation.resume(returning: $0) }
        }
    }

    /// Changing frames, one media second apart.
    private func append(_ frames: Int, to writer: VideoWriter) async throws {
        for index in 0..<frames {
            writer.appendFrame(try makeFrame(index), presentationTime: CMTime(value: Int64(index * 600), timescale: 600))
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    /// Copies the open file until a copy reads back `atLeast` frames, since the writer works in the background.
    private func interruptedCopy(of url: URL, in root: URL, atLeast: Int) async throws -> Readback {
        let deadline = ContinuousClock.now + .seconds(10)
        var best: Readback?
        var attempt = 0
        repeat {
            attempt += 1
            let copy = root.appendingPathComponent("copy-\(attempt).mp4")
            try FileManager.default.copyItem(at: url, to: copy)
            if let found = try? await read(copy), found.decoded > best?.decoded ?? 0 { best = found }
            if let best, best.decoded >= atLeast { return best }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        return try #require(best, "Nothing in the unfinished file could be read")
    }

    private func read(_ url: URL) async throws -> Readback {
        let asset = AVURLAsset(url: url)
        let seconds = try await asset.load(.duration).seconds
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Unreadable() }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ])
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? Unreadable() }
        var decoded = 0
        while let sample = output.copyNextSampleBuffer() {
            if CMSampleBufferGetImageBuffer(sample) != nil { decoded += 1 }
        }
        guard reader.status == .completed else { throw reader.error ?? Unreadable() }
        return Readback(url: url, decoded: decoded, seconds: seconds)
    }

    /// Finishes a leftover folder holding six seconds of audio and whatever `makeScreen` writes.
    private func finishLeftover(root: URL, makeScreen: (URL) throws -> Void) async throws -> (URL, String) {
        let dir = root.appendingPathComponent("120000.incomplete")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let audio = try SingleTrackAudioWriter(url: dir.appendingPathComponent("120000_audio_system.m4a"),
            trackType: .systemAudio, segmentStartTime: .zero)
        for second in 0..<6 {
            audio.appendPCMBuffer(try makeTone(), presentationTime: CMTime(seconds: Double(second), preferredTimescale: 48_000))
        }
        _ = await audio.finish()
        try makeScreen(dir.appendingPathComponent("120000_display_42_screen.mp4"))
        let queue = RemixQueue()
        await queue.enqueue(.init(segmentDirectory: dir, timePrefix: "120000", capturedDurationSeconds: nil,
            audioInputs: [], silenceMusic: false, micMetadataJSON: nil))
        await queue.waitForCompletion()
        let folders = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        let final = try #require(folders.first { $0.lastPathComponent.hasPrefix("120000_") })
        return (final, final.lastPathComponent)
    }

    private func makeTone() throws -> AVAudioPCMBuffer {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000))
        buffer.frameLength = 48_000
        for frame in 0..<48_000 { buffer.floatChannelData![0][frame] = Float(0.2 * sin(2 * .pi * 440 * Double(frame) / 48_000)) }
        return buffer
    }

    private func makeFrame(_ index: Int) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, Self.width, Self.height,
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, nil, &made)
        let buffer = try #require(made)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        for plane in 0..<CVPixelBufferGetPlaneCount(buffer) {
            let base = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, plane))
            let count = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * CVPixelBufferGetHeightOfPlane(buffer, plane)
            memset(base, plane == 0 ? Int32(40 + index * 12) : 128, count)
        }
        return buffer
    }
}
