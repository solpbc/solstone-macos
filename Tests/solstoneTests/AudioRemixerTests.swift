// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AVFoundation
import CoreMedia
import Foundation
import Testing
@testable import solstone

@Suite("AudioRemixer")
struct AudioRemixerTests {
    @Test func remixWithOnlyUnreadableInputsThrowsUnreadableSources() async throws {
        let root = try makeTempDirectory("audio-remixer-unreadable")
        defer { try? FileManager.default.removeItem(at: root) }

        let first = root.appendingPathComponent("120000_audio_first.m4a")
        let second = root.appendingPathComponent("120000_audio_second.m4a")
        let output = root.appendingPathComponent("120000_audio.m4a")
        try corruptM4A(at: first)
        try corruptM4A(at: second)

        let remixer = AudioRemixer()

        do {
            _ = try await remixer.remix(
                inputs: [
                    makeInput(url: first, sourceID: "first"),
                    makeInput(url: second, sourceID: "second"),
                ],
                to: output
            )
            Issue.record("expected unreadableSources")
        } catch AudioRemixerError.unreadableSources(let sourceIDs) {
            #expect(sourceIDs == ["first", "second"])
            #expect(!FileManager.default.fileExists(atPath: output.path))
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }

    @Test func remixWithZeroSampleM4AThrowsUnreadableSourcesWithoutCreatingOutput() async throws {
        let root = try makeTempDirectory("audio-remixer-zero-sample")
        defer { try? FileManager.default.removeItem(at: root) }

        let emptySource = root.appendingPathComponent("120000_audio_system.m4a")
        let output = root.appendingPathComponent("120000_audio.m4a")
        let writer = try AVAssetWriter(url: emptySource, fileType: .m4a)
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000,
        ])
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)

        let remixer = AudioRemixer()
        do {
            _ = try await remixer.remix(
                inputs: [makeInput(url: emptySource, sourceID: "system")],
                to: output,
                silenceMusic: false
            )
            Issue.record("expected unreadableSources for zero-sample input")
        } catch AudioRemixerError.unreadableSources(let sourceIDs) {
            #expect(sourceIDs == ["system"])
            #expect(!FileManager.default.fileExists(atPath: output.path))
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }

    @Test func remixDrainsWithoutUnconditionalSleepAndYieldsCooperatively() async throws {
        let root = try makeTempDirectory("audio-remixer-fast-drain")
        defer { try? FileManager.default.removeItem(at: root) }

        let systemURL = root.appendingPathComponent("120000_audio_system.m4a")
        let micURL = root.appendingPathComponent("120000_audio_mic.m4a")
        let outputURL = root.appendingPathComponent("120000_audio.m4a")

        // 12 seconds at 48 kHz guarantees > 64 decoded PCM buffers per track so default yield stride fires.
        try await writeToneM4A(url: systemURL, trackType: .systemAudio, seconds: 12, toneWindow: 1.0..<2.0, frequency: 440)
        try await writeToneM4A(url: micURL, trackType: .microphone(name: "mic", deviceUID: "mic"), seconds: 12, toneWindow: 4.0..<5.0, frequency: 880)

        let sleepCount = LockedCounter()
        let yieldCount = LockedCounter()
        let remixer = AudioRemixer(
            backpressureSleep: {
                sleepCount.increment()
                try await Task.sleep(nanoseconds: 1_000_000)
            },
            cooperativeYield: {
                yieldCount.increment()
                await Task.yield()
            }
        )

        let result = try await remixer.remix(
            inputs: [
                makeInput(url: systemURL, sourceID: "system", durationSeconds: 12),
                makeInput(url: micURL, sourceID: "mic", durationSeconds: 12),
            ],
            to: outputURL,
            silenceMusic: false
        )

        #expect(result.tracksWritten == 2)
        #expect(result.tracksSkipped == 0)
        #expect(result.sources.allSatisfy { $0.state == "complete" })
        // Each cooperative yield marks 64 progress passes. Unconditional per-pass sleeping would
        // record at least yieldCount * 64 sleeps; sleeping only on genuine AVAssetWriter back-pressure
        // stays far below half the progress passes even under host load.
        #expect(yieldCount.count >= 1)
        #expect(sleepCount.count < yieldCount.count * 32)

        let decoded = try await decodeTracks(outputURL)
        #expect(decoded.count == 2)
        for samples in decoded {
            #expect(abs(samples.count - 12 * 48_000) <= 2048)
        }
        // System track has tone at 1..2s and silence at 4..5s; mic track is the converse.
        #expect(rms(decoded[0], from: 1.2, to: 1.8) > 0.05)
        #expect(rms(decoded[0], from: 4.2, to: 4.8) < 0.002)
        #expect(rms(decoded[1], from: 4.2, to: 4.8) > 0.05)
        #expect(rms(decoded[1], from: 1.2, to: 1.8) < 0.002)
    }

    @Test func remixSleepsOnlyWhenBackpressuredAndPreservesOutputParity() async throws {
        let root = try makeTempDirectory("audio-remixer-backpressure")
        defer { try? FileManager.default.removeItem(at: root) }

        let systemURL = root.appendingPathComponent("120000_audio_system.m4a")
        let micURL = root.appendingPathComponent("120000_audio_mic.m4a")
        let outputURL = root.appendingPathComponent("120000_audio.m4a")

        try await writeToneM4A(url: systemURL, trackType: .systemAudio, seconds: 2, toneWindow: 0.2..<0.8, frequency: 440)
        try await writeToneM4A(url: micURL, trackType: .microphone(name: "mic", deviceUID: "mic"), seconds: 2, toneWindow: 1.2..<1.8, frequency: 660)

        let sleepCount = LockedCounter()
        let readinessChecks = LockedCounter()
        let remixer = AudioRemixer(
            backpressureSleep: {
                sleepCount.increment()
                try await Task.sleep(nanoseconds: 1_000_000)
            },
            writerReadyOverride: {
                // Force the first 2 full passes (4 checks across 2 tracks) to hit back-pressure.
                readinessChecks.increment()
                return readinessChecks.count > 4
            }
        )

        let result = try await remixer.remix(
            inputs: [
                makeInput(url: systemURL, sourceID: "system", durationSeconds: 2),
                makeInput(url: micURL, sourceID: "mic", durationSeconds: 2),
            ],
            to: outputURL,
            silenceMusic: false
        )

        #expect(result.tracksWritten == 2)
        #expect(result.sources.allSatisfy { $0.state == "complete" })
        #expect(sleepCount.count >= 2 && sleepCount.count < 40)

        let decoded = try await decodeTracks(outputURL)
        #expect(decoded.count == 2)
        for samples in decoded {
            #expect(abs(samples.count - 2 * 48_000) <= 2048)
        }
        #expect(rms(decoded[0], from: 0.3, to: 0.7) > 0.05)
        #expect(rms(decoded[0], from: 1.3, to: 1.7) < 0.002)
        #expect(rms(decoded[1], from: 1.3, to: 1.7) > 0.05)
        #expect(rms(decoded[1], from: 0.3, to: 0.7) < 0.002)
    }

    @Test func handoffWaitUntilCutoffCoveredExitsPromptlyWhenCancelled() async throws {
        let stream = AudioHandoffStream(maximumHeldSeconds: 5)
        let started = ContinuousClock.now
        let task = Task {
            await stream.waitUntilCutoffCovered(timeout: 10)
        }
        try await Task.sleep(for: .milliseconds(25))
        task.cancel()
        await task.value
        let elapsed = started.duration(to: .now)
        #expect(elapsed < .seconds(2))
    }

    private func makeInput(url: URL, sourceID: String, durationSeconds: Double = 1) -> AudioRemixerInput {
        AudioRemixerInput(
            url: url,
            timingInfo: AudioTrackTimingInfo(
                startOffset: .zero,
                endOffset: CMTime(seconds: durationSeconds, preferredTimescale: 48_000),
                trackType: sourceID == "system" ? .systemAudio : .microphone(name: sourceID, deviceUID: sourceID)
            )
        )
    }

    private func writeToneM4A(
        url: URL,
        trackType: AudioTrackType,
        seconds: Int,
        toneWindow: Range<Double>,
        frequency: Double
    ) async throws {
        let writer = try SingleTrackAudioWriter(url: url, trackType: trackType, segmentStartTime: .zero)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let chunkFrames = 4800 // 0.1s per chunk
        for index in 0..<(seconds * 10) {
            let chunkStart = Double(index) * 0.1
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunkFrames)))
            buffer.frameLength = AVAudioFrameCount(chunkFrames)
            let channel = buffer.floatChannelData![0]
            for frame in 0..<chunkFrames {
                let t = chunkStart + Double(frame) / 48_000.0
                if toneWindow.contains(t) {
                    channel[frame] = Float(0.2 * sin(2 * .pi * frequency * t))
                } else {
                    channel[frame] = 0
                }
            }
            writer.appendPCMBuffer(buffer, presentationTime: CMTime(value: Int64(index * chunkFrames), timescale: 48_000))
        }
        _ = await writer.finish()
    }

    private func decodeTracks(_ url: URL) async throws -> [[Float]] {
        let asset = AVURLAsset(url: url)
        var tracks: [[Float]] = []
        for track in try await asset.loadTracks(withMediaType: .audio) {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsNonInterleaved: false,
            ])
            reader.add(output)
            #expect(reader.startReading())
            var samples: [Float] = []
            while let buffer = output.copyNextSampleBuffer() {
                let block = try #require(CMSampleBufferGetDataBuffer(buffer))
                var decoded = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / 4)
                #expect(CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: decoded.count * 4, destination: &decoded) == noErr)
                samples += decoded
            }
            #expect(reader.status == .completed)
            tracks.append(samples)
        }
        return tracks
    }

    private func rms(_ samples: [Float], from: Double, to: Double) -> Double {
        let lower = Int(from * 48_000), upper = Int(to * 48_000)
        guard lower >= 0, upper <= samples.count, upper > lower else { return .nan }
        return sqrt(samples[lower..<upper].reduce(0.0) { $0 + Double($1 * $1) } / Double(upper - lower))
    }
}

@Suite("AudioPreservation")
struct AudioPreservationTests {
    @Test func musicSilencingPreservesOtherFramesInTheSameBuffer() throws {
        let sample = try makeNonSilentAudioSampleBuffer(seconds: 0.02)
        let music = CMTimeRange(start: CMTime(value: 240, timescale: 48_000), duration: CMTime(value: 240, timescale: 48_000))
        let silenced = try #require(AudioBufferUtils.silencedCopy(of: sample, ranges: [music]))
        let block = try #require(CMSampleBufferGetDataBuffer(silenced))
        var samples = [Float](repeating: -1, count: 960)
        #expect(CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: samples.count * 4, destination: &samples) == noErr)
        #expect(samples[0..<240].allSatisfy { $0 == 0.1 })
        #expect(samples[240..<480].allSatisfy { $0 == 0 })
        #expect(samples[480..<960].allSatisfy { $0 == 0.1 })
        let unknown = CMTimeRange(start: .invalid, duration: .positiveInfinity)
        #expect(AudioBufferUtils.silencedCopy(of: sample, ranges: [unknown]) == nil)
    }

    @Test func silencedCopyReusesNonOverlappingBufferAndValidatesAllRanges() throws {
        let sample = try makeNonSilentAudioSampleBuffer(seconds: 0.02)
        let nonOverlapping = CMTimeRange(
            start: CMTime(value: 960, timescale: 48_000),
            duration: CMTime(value: 480, timescale: 48_000)
        )
        let overlapping = CMTimeRange(
            start: CMTime(value: 240, timescale: 48_000),
            duration: CMTime(value: 240, timescale: 48_000)
        )
        let invalid = CMTimeRange(start: .invalid, duration: .positiveInfinity)

        // Non-overlapping valid range returns the original sample buffer without copying PCM.
        let reused = try #require(AudioBufferUtils.silencedCopy(of: sample, ranges: [nonOverlapping]))
        #expect(reused === sample)

        // Empty range list also returns the original sample buffer.
        let reusedEmpty = try #require(AudioBufferUtils.silencedCopy(of: sample, ranges: []))
        #expect(reusedEmpty === sample)

        // Overlapping range allocates a fresh copy and leaves the source buffer untouched.
        let copied = try #require(AudioBufferUtils.silencedCopy(of: sample, ranges: [overlapping]))
        #expect(copied !== sample)
        let originalBlock = try #require(CMSampleBufferGetDataBuffer(sample))
        var originalSamples = [Float](repeating: -1, count: 960)
        #expect(CMBlockBufferCopyDataBytes(originalBlock, atOffset: 0, dataLength: originalSamples.count * 4, destination: &originalSamples) == noErr)
        #expect(originalSamples.allSatisfy { $0 == 0.1 })

        // Any invalid range still fails deterministically, whether paired with non-overlapping or overlapping ranges.
        #expect(AudioBufferUtils.silencedCopy(of: sample, ranges: [nonOverlapping, invalid]) == nil)
        #expect(AudioBufferUtils.silencedCopy(of: sample, ranges: [overlapping, invalid]) == nil)

        // Non-data-ready buffer still returns nil even when ranges do not overlap.
        let format = try #require(CMSampleBufferGetFormatDescription(sample))
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 48_000),
            presentationTimeStamp: .zero,
            decodeTimeStamp: .invalid
        )
        var notReady: CMSampleBuffer?
        #expect(CMSampleBufferCreate(
            allocator: kCFAllocatorDefault,
            dataBuffer: CMSampleBufferGetDataBuffer(sample),
            dataReady: false,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: format,
            sampleCount: 960,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 0,
            sampleSizeArray: nil,
            sampleBufferOut: &notReady
        ) == noErr)
        let unreadyBuffer = try #require(notReady)
        #expect(AudioBufferUtils.silencedCopy(of: unreadyBuffer, ranges: [nonOverlapping]) == nil)
    }

    @Test func positiveGapsAndOverlappingSpeechRemainProtected() {
        let analyzer = SystemAudioAnalyzer.shared
        func range(_ start: Double, _ end: Double) -> CMTimeRange {
            CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 48_000), end: CMTime(seconds: end, preferredTimescale: 48_000))
        }
        let result = analyzer.computeSilenceRanges(from: [range(0, 2), range(3, 5)], padding: 0, protecting: [range(1, 4)])
        #expect(result.count == 2)
        #expect(result[0].start.seconds == 0 && CMTimeRangeGetEnd(result[0]).seconds == 1)
        #expect(result[1].start.seconds == 4 && CMTimeRangeGetEnd(result[1]).seconds == 5)
        let gap = analyzer.computeSilenceRanges(from: [range(0, 2), range(3, 5)], padding: 0)
        #expect(gap.count == 2)
    }

    @Test func finalSilenceFlushCountsOriginalFramesAndKeepsTail() async throws {
        let root = try makeTempDirectory("writer-silence-tail")
        defer { try? FileManager.default.removeItem(at: root) }
        let statistics = LockedValue<AudioWriterStatistics>()
        let writer = try SingleTrackAudioWriter(url: root.appendingPathComponent("tail.m4a"), trackType: .systemAudio,
            segmentStartTime: .zero, onStatistics: { statistics.set($0) })
        writer.appendAudio(try makeNonSilentAudioSampleBuffer(seconds: 0.02))
        let quiet = try #require(AudioBufferUtils.silencedCopy(of: makeNonSilentAudioSampleBuffer(seconds: 0.02)))
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48_000),
                                      presentationTimeStamp: CMTime(value: 960, timescale: 48_000), decodeTimeStamp: .invalid)
        var later: CMSampleBuffer?
        #expect(CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: quiet,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &later) == noErr)
        writer.appendAudio(try #require(later))
        let info = await writer.finish()
        let final = try #require(statistics.current)
        #expect(final.receivedFrames == 1920)
        #expect(final.acceptedFrames == 1920)
        #expect(final.droppedFrames == 0)
        #expect(final.writerStatus == "completed")
        #expect(abs(info.endOffset.seconds - 0.04) < 0.0001)
        let asset = AVURLAsset(url: writer.url)
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
        reader.add(output)
        #expect(reader.startReading())
        var frames = 0
        while let sample = output.copyNextSampleBuffer() { frames += CMSampleBufferGetNumSamples(sample) }
        #expect(reader.status == .completed)
        #expect(frames == 1920)
    }
}
