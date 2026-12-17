// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AVFoundation
import Accelerate
import Foundation

// One instance per unbroken voice mode. ExternalMicCapture delivers mono
// 48 kHz floats on its serial writer queue. stop() drains that queue.
final class GlowVoice: @unchecked Sendable {
    private let directory: URL
    private let origin: Double
    private let earliest: Double
    private var handle: FileHandle?
    private var checkpoint: URL?
    private var committed = 0
    private var firstFrame = 0
    private var carry = [Float]()
    private var closed = false
    private var cutoff = Double.infinity
    private let lock = NSLock()
    private let failure: @Sendable (Error?) -> Void

    init(directory: URL, origin: Double, earliest: Double, failure: @escaping @Sendable (Error?) -> Void) {
        self.directory = directory
        self.origin = origin
        self.earliest = earliest
        self.failure = failure
    }

    static var now: Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

    // Low-pass before decimating by three. Keep the filter history and
    // partial group across tap boundaries, never across voice epochs.
    private static let taps: [Float] = {
        let values = (-24...24).map { i -> Double in
            let x = Double(i) * Double.pi
            return (i == 0 ? 0.30 : sin(0.30 * x) / x) * (0.54 + 0.46 * cos(x / 24))
        }
        let sum = values.reduce(0, +)
        return values.map { Float($0 / sum) }
    }()

    func accept(_ buffer: AVAudioPCMBuffer, _ stamp: CMTime, restart: Bool = false) {
        guard let samples = buffer.floatChannelData?[0], buffer.format.sampleRate == 48_000,
              stamp.seconds.isFinite else { return }
        lock.withLock {
            guard !closed else { return }
            let time = stamp.seconds
            let count = Int(buffer.frameLength)
            let skip = Int(min(Double(count), max(0, ceil((earliest - time) * 48_000))))
            let limit = Int(min(Double(count), max(0, floor((cutoff - time) * 48_000))))
            guard skip < limit else { return }
            let start = time + Double(skip) / 48_000
            do {
                if handle == nil || restart {
                    try trim(at: start)
                    try handle?.close()
                    let offset = Int(((start - origin) * 48_000).rounded())
                    firstFrame = offset
                    let file = directory.appendingPathComponent("pcm-\(offset)")
                    checkpoint = file.appendingPathExtension("count")
                    committed = 0
                    try Data().write(to: file, options: .withoutOverwriting)
                    handle = try FileHandle(forWritingTo: file)
                    carry = .init(repeating: 0, count: Self.taps.count - 1)
                }
                carry.append(contentsOf: UnsafeBufferPointer(start: samples + skip, count: limit - skip))
                let frames = (carry.count - Self.taps.count + 1) / 3
                guard frames > 0 else { return }
                var mono = [Float](repeating: 0, count: frames)
                vDSP_desamp(carry, 3, Self.taps, &mono, vDSP_Length(frames), vDSP_Length(Self.taps.count))
                carry.removeFirst(frames * 3)
                let pcm = mono.map { Int16(($0.isFinite ? min(1, max(-1, $0)) : 0) * 32767).littleEndian }
                guard let handle, let checkpoint else { throw GlowError.damaged }
                try pcm.withUnsafeBytes { try handle.write(contentsOf: Data($0)) }
                try handle.synchronize()
                committed += frames
                try GlowFiles.encode(committed).write(to: checkpoint, options: .atomic)
            } catch {
                closed = true
                failure(error)
            }
        }
    }

    func attach(_ mic: ExternalMicCapture) {
        mic.setStreamCallbacks(audio: { [weak self] in self?.accept($0, $1, restart: $2) }, error: { [weak self] _ in self?.failure(nil) })
        mic.onRecoveryNeeded = { [weak self] in self?.failure(nil) }
    }

    // A fast input clock can have advanced past the host's mode event
    // before the stop reaches the writer. Only the committed prefix counts.
    private func trim(at time: Double) throws {
        guard time.isFinite, let checkpoint, committed > 0 else { return }
        let frames = Int(((time - origin) * 48_000).rounded(.down))
        let keep = max(0, frames - firstFrame) / 3
        guard keep < committed else { return }
        if keep == 0 {
            try FileManager.default.removeItem(at: checkpoint)
        } else {
            try GlowFiles.encode(keep).write(to: checkpoint, options: .atomic)
        }
        committed = keep
    }

    func stopAt(_ time: Double) {
        lock.withLock {
            cutoff = time
            do { try trim(at: time) } catch { closed = true; failure(error) }
        }
    }

    func end() {
        lock.withLock {
            closed = true
            do { try trim(at: cutoff); try handle?.close() } catch { failure(error) }
            handle = nil
        }
    }
}

@MainActor
final class GlowInput {
    private var draft = GlowDraft()
    private let origin = GlowVoice.now
    let directory: URL
    private var ended = false
    private var voice: GlowVoice?
    private var mic: ExternalMicCapture?
    private var voiceID = UUID()
    private(set) var typing = false
    var onLoss: (Bool) -> Void = { _ in }
    var onSaveFailure: @MainActor @Sendable (Error) -> Void = { _ in }
    func level(_ sensitivity: Double) -> Float { min(1, (mic?.recentPeak() ?? 0) * Float(sensitivity)) }
    private var elapsed: Int { Int((GlowVoice.now - origin) * 1000) }

    init(root: URL) throws {
        directory = root.appendingPathComponent(draft.id + ".open")
        try GlowFiles.directory(directory)
        try checkpoint()
    }

    func checkpoint() throws {
        guard !ended else { return }
        try draft.checkpoint(directory, at: elapsed)
    }

    func startMic(uid: String?, config: AppConfig) throws {
        guard !ended, !typing, mic == nil, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
              let device = MicrophoneMonitor.listInputDevices().first(where: {
                  if let uid { return $0.uid == uid }
                  return !$0.isOptInOnlyMicrophone && $0.id == MicrophoneMonitor.getDefaultInputDeviceID()
              }) else { throw GlowError.unavailable }
        let capture = ExternalMicCapture(device: device, gain: 1)
        if let choice = config.microphonePriority.first(where: { $0.uid == device.uid })?.choice {
            _ = capture.authorizeChoice(choice)
        }
        let token = voiceID
        let report = onSaveFailure
        let writer = GlowVoice(directory: directory, origin: origin, earliest: GlowVoice.now) { [weak self] writeError in
            Task { @MainActor in
                if let writeError { report(writeError) }
                guard let self, self.voiceID == token else { return }
                self.stopMic()
                let disconnected = writeError == nil && !MicrophoneMonitor.listInputDevices().contains { $0.uid == device.uid }
                self.onLoss(disconnected)
            }
        }
        writer.attach(capture)
        voice = writer
        mic = capture
        do { try capture.start() }
        catch { stopMic(); throw error }
    }

    private func stopMic(at time: Double = GlowVoice.now) {
        voiceID = UUID()
        // Flush already captured buffers, cutting any crossing buffer at
        // the same instant used for the typing interval or closing time.
        voice?.stopAt(time)
        mic?.stop()
        voice?.end()
        mic = nil
        voice = nil
    }

    func mode(typing next: Bool) throws {
        guard !ended, typing != next else { return }
        let time = GlowVoice.now
        let at = Int((time - origin) * 1000)
        stopMic(at: time)
        typing = next
        draft.changeMode(typing: next, at: at)
        try draft.checkpoint(directory, at: at)
    }

    func edit(_ text: String) throws {
        guard !ended, typing else { throw GlowError.unavailable }
        try draft.edit(text, directory: directory, at: elapsed)
    }

    func end() throws {
        guard !ended else { return }
        ended = true
        let time = GlowVoice.now
        let at = Int((time - origin) * 1000)
        stopMic(at: time)
        draft.changeMode(typing: false, at: at)
        try draft.checkpoint(directory, at: at)
    }
}
