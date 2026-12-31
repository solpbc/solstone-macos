// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
@preconcurrency import AVFAudio
import CoreAudio
import CoreMedia
import Foundation
import os

/// Errors raised by the Core Audio Process Tap system audio transport.
public enum CoreAudioTapError: Error, Equatable, Sendable {
    case permissionDenied
    case createTapFailed(OSStatus)
    case readTapPropertyFailed(OSStatus)
    case processListFailed(stage: String, status: OSStatus)
    case incompleteProcessList
    case exclusionsChangedDuringSetup
    case createAggregateDeviceFailed(OSStatus)
    case createIOProcFailed(OSStatus)
    case startDeviceFailed(OSStatus)
    case unsupportedFormat(sampleRate: Double, channels: UInt32)
    case invalidTimestamp
    case mediaBudgetExhausted
}

/// Explicitly excluded apps for system audio capture. Driven ONLY by `AppConfig.excludedApps`
/// (plus solstone itself), never by transient browser private-window or website filters.
public struct SystemAudioExclusionPolicy: Equatable, Sendable {
    public let excludedBundleIDs: Set<String>
    /// Original-cased bundle identifiers preserved for case-sensitive `CATapDescription.bundleIDs`
    /// on macOS 26+ (e.g. `com.apple.Passwords`, `com.google.Chrome`).
    public let exactCaseExcludedBundleIDs: [String]
    public let excludedAppNames: Set<String>

    public init(excludedBundleIDs: Set<String> = [], excludedAppNames: Set<String> = []) {
        var seenLower: Set<String> = []
        var exactCase: [String] = []
        for raw in excludedBundleIDs.sorted() {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let lowered = trimmed.lowercased()
            if seenLower.insert(lowered).inserted {
                exactCase.append(trimmed)
            }
        }
        self.excludedBundleIDs = seenLower
        self.exactCaseExcludedBundleIDs = exactCase.sorted()
        self.excludedAppNames = Set(excludedAppNames.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
    }

    public static let empty = SystemAudioExclusionPolicy()

    /// Whether an app with this bundle identifier or name is one the owner left out.
    func leavesOut(bundleID: String?, appName: String?) -> Bool {
        if let bid = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !bid.isEmpty, excludedBundleIDs.contains(bid) {
            return true
        }
        if let name = appName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !name.isEmpty, excludedAppNames.contains(name) {
            return true
        }
        return false
    }

    /// Builds a system-audio exclusion policy from `AppConfig.excludedApps`.
    /// Omits synthetic `"user.excluded.*"` placeholder bundle IDs (kept in `excludedAppNames` only)
    /// and always includes solstone's own bundle identifier so solstone never feeds back its own audio.
    public static func from(
        excludedApps: [AppEntry],
        ownBundleID: String? = Bundle.main.bundleIdentifier,
        localCallAppNames: Set<String>? = nil
    ) -> SystemAudioExclusionPolicy {
        var bundleIDs: Set<String> = []
        var names: Set<String> = []
        if let ownBundleID {
            let trimmedOwn = ownBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedOwn.isEmpty {
                bundleIDs.insert(trimmedOwn)
            }
        }
        for app in excludedApps {
            let trimmedID = app.bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedID.isEmpty, !trimmedID.lowercased().hasPrefix("user.excluded.") {
                bundleIDs.insert(trimmedID)
            }
            let trimmedName = app.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedName.isEmpty {
                names.insert(trimmedName.lowercased())
            }
        }
        // FaceTime and Phone play call sound through a system service that no app is responsible for.
        // They share it, so leaving out either one leaves out the call sound of both.
        // An app the owner added carries only the name this Mac shows for it, which may be translated.
        let localNames = (localCallAppNames ?? installedCallAppNames()).map { $0.lowercased() }
        if bundleIDs.contains(where: { callAppBundleIDs.contains($0.lowercased()) })
            || !names.isDisjoint(with: callAppNames.union(localNames)) {
            bundleIDs.insert(callAudioServiceBundleID)
        }
        return SystemAudioExclusionPolicy(excludedBundleIDs: bundleIDs, excludedAppNames: names)
    }

    private static let callAppBundleIDs: Set<String> = ["com.apple.facetime", "com.apple.mobilephone"]
    private static let callAppNames: Set<String> = ["facetime", "phone"]
    private static let callAudioServiceBundleID = "com.apple.avconferenced"

    /// The names this Mac shows for FaceTime and Phone, in the owner's language.
    private static func installedCallAppNames() -> Set<String> {
        Set(["com.apple.FaceTime", "com.apple.mobilephone"].compactMap { bundleID in
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
            let name = FileManager.default.displayName(atPath: url.path)
            return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
        })
    }
}

/// Pure helpers for RT IOProc timestamp safety and multi-buffer `AudioBufferList` slicing
/// when an aggregate device combines a duplex clock sub-device with a trailing process tap.
internal enum CoreAudioTapInputBufferSlice {
    struct Selection: Equatable {
        let range: Range<Int>
        let frameCount: Int
    }

    static func safeSampleTime(from timestamp: AudioTimeStamp) -> Int64? {
        guard timestamp.mFlags.contains(.sampleTimeValid) else { return nil }
        let raw = timestamp.mSampleTime
        guard raw.isFinite else { return nil }
        let rounded = raw.rounded()
        guard rounded >= Double(Int64.min), rounded < Double(Int64.max) else { return nil }
        return Int64(rounded)
    }

    /// Zero-allocation RT-thread helper selecting the trailing `expectedBufferCount` buffers
    /// belonging to the process tap (Core Audio places tap input streams after any clock
    /// sub-device input streams).
    static func select(
        from buffers: UnsafeMutableAudioBufferListPointer,
        expectedBufferCount: Int,
        bytesPerFrame: Int
    ) -> Selection? {
        guard expectedBufferCount > 0, bytesPerFrame > 0, buffers.count >= expectedBufferCount else {
            return nil
        }
        let startIndex = buffers.count - expectedBufferCount
        let range = startIndex..<(startIndex + expectedBufferCount)
        let firstSize = Int(buffers[startIndex].mDataByteSize)
        guard firstSize > 0 else { return nil }
        let frameCount = firstSize / bytesPerFrame
        guard frameCount > 0 else { return nil }
        let expectedBytes = frameCount * bytesPerFrame
        for index in range {
            if buffers[index].mData == nil || Int(buffers[index].mDataByteSize) < expectedBytes {
                return nil
            }
        }
        return Selection(range: range, frameCount: frameCount)
    }

    /// Convenience helper for unit testing multi-buffer selection logic without raw pointers.
    static func select(
        bufferByteSizes: [UInt32],
        expectedBufferCount: Int,
        bytesPerFrame: Int
    ) -> Selection? {
        guard expectedBufferCount > 0, bytesPerFrame > 0, bufferByteSizes.count >= expectedBufferCount else {
            return nil
        }
        let startIndex = bufferByteSizes.count - expectedBufferCount
        let range = startIndex..<(startIndex + expectedBufferCount)
        let firstSize = Int(bufferByteSizes[startIndex])
        guard firstSize > 0 else { return nil }
        let frameCount = firstSize / bytesPerFrame
        guard frameCount > 0 else { return nil }
        let expectedBytes = frameCount * bytesPerFrame
        for index in range {
            if Int(bufferByteSizes[index]) < expectedBytes {
                return nil
            }
        }
        return Selection(range: range, frameCount: frameCount)
    }
}

/// Snapshot of one Core Audio client process object (`kAudioHardwarePropertyProcessObjectList`).
public struct CoreAudioProcessSnapshot: Equatable, Sendable {
    public let objectID: AudioObjectID
    public let pid: pid_t
    public let bundleID: String?
    public let appName: String?
    /// The app macOS holds responsible for this process, when that is a different process.
    /// Browsers and many other apps play sound from a helper with its own bundle identifier.
    public let responsibleBundleID: String?
    public let responsibleAppName: String?

    public init(
        objectID: AudioObjectID,
        pid: pid_t,
        bundleID: String?,
        appName: String?,
        responsibleBundleID: String? = nil,
        responsibleAppName: String? = nil
    ) {
        self.objectID = objectID
        self.pid = pid
        self.bundleID = bundleID
        self.appName = appName
        self.responsibleBundleID = responsibleBundleID
        self.responsibleAppName = responsibleAppName
    }
}

/// The process macOS attributes another process to (the same attribution privacy permissions use).
/// Looked up at runtime so a macOS without the symbol falls back to the process's own identity.
enum ResponsibleProcess {
    private typealias LookupFn = @convention(c) (pid_t) -> pid_t

    private static let lookup: LookupFn? = {
        let symbol = dlsym(
            UnsafeMutableRawPointer(bitPattern: -2), // RTLD_DEFAULT
            "responsibility_get_pid_responsible_for_pid"
        )
        guard let symbol else {
            Logger.audio.warning("[SystemAudio] responsible-process lookup unavailable; left-out apps' helpers cannot be matched")
            return nil
        }
        return unsafeBitCast(symbol, to: LookupFn.self)
    }()

    /// The responsible process, or nil when it is the process itself or cannot be read.
    static func pid(for pid: pid_t) -> pid_t? {
        guard let lookup else { return nil }
        let responsible = lookup(pid)
        return responsible > 0 && responsible != pid ? responsible : nil
    }
}

/// Resolves excluded Core Audio process object IDs from a `SystemAudioExclusionPolicy`.
public enum CoreAudioProcessExclusionResolver {
    /// Returns sorted `AudioObjectID`s to exclude from the global mono process tap.
    /// Always excludes `ownPID` so solstone never captures its own sounds.
    public static func excludedObjectIDs(
        from processes: [CoreAudioProcessSnapshot],
        policy: SystemAudioExclusionPolicy,
        ownPID: pid_t = getpid()
    ) -> [AudioObjectID] {
        var excluded: [AudioObjectID] = []
        for process in processes {
            if process.pid == ownPID {
                excluded.append(process.objectID)
                continue
            }
            if policy.leavesOut(bundleID: process.bundleID, appName: process.appName)
                || policy.leavesOut(bundleID: process.responsibleBundleID, appName: process.responsibleAppName) {
                excluded.append(process.objectID)
            }
        }
        return excluded.sorted()
    }

    /// HAL can return success with only the IDs that fit. Leave space for arrivals and
    /// size again once if the array fills up. Even a quiet Mac should list this client.
    static func processObjectIDs(
        size: (inout UInt32) -> OSStatus,
        read: (inout UInt32, UnsafeMutableRawPointer) -> OSStatus
    ) throws -> [AudioObjectID] {
        let stride = UInt32(MemoryLayout<AudioObjectID>.stride)
        for attempt in 0...1 {
            var bytes: UInt32 = 0
            let status = size(&bytes)
            if status == kAudioHardwareBadPropertySizeError && attempt == 0 { continue }
            guard status == noErr else { throw CoreAudioTapError.processListFailed(stage: "size", status: status) }
            if bytes == 0 { continue }
            let (capacity, overflow) = bytes.addingReportingOverflow(2 * stride)
            guard !overflow, bytes.isMultiple(of: stride) else { throw CoreAudioTapError.incompleteProcessList }
            var ids = [AudioObjectID](repeating: kAudioObjectUnknown, count: Int(capacity / stride))
            var used = capacity
            let readStatus = ids.withUnsafeMutableBytes { read(&used, $0.baseAddress!) }
            if readStatus == kAudioHardwareBadPropertySizeError && attempt == 0 { continue }
            guard readStatus == noErr else { throw CoreAudioTapError.processListFailed(stage: "data", status: readStatus) }
            if used == 0 || used == capacity { continue }
            guard used < capacity, used.isMultiple(of: stride) else { throw CoreAudioTapError.incompleteProcessList }
            ids.removeLast(Int((capacity - used) / stride))
            return ids
        }
        throw CoreAudioTapError.incompleteProcessList
    }

    public static func liveProcessSnapshots() throws -> [CoreAudioProcessSnapshot] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let objectIDs = try processObjectIDs(
            size: { AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &$0) },
            read: { AudioObjectGetPropertyData(system, &addr, 0, nil, &$0, $1) }
        )

        var result: [CoreAudioProcessSnapshot] = []
        result.reserveCapacity(objectIDs.count)
        for objectID in objectIDs where objectID != kAudioObjectUnknown {
            var pidAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyPID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            guard AudioObjectGetPropertyData(objectID, &pidAddr, 0, nil, &pidSize, &pid) == noErr, pid > 0 else {
                continue
            }

            var bidAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyBundleID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var bidRef: Unmanaged<CFString>?
            var bidSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            let bundleID: String?
            if AudioObjectGetPropertyData(objectID, &bidAddr, 0, nil, &bidSize, &bidRef) == noErr,
               let cfStr = bidRef?.takeRetainedValue() {
                let s = cfStr as String
                bundleID = s.isEmpty ? nil : s
            } else {
                bundleID = nil
            }

            let runningApp = NSRunningApplication(processIdentifier: pid)
            let effectiveBundleID = bundleID ?? runningApp?.bundleIdentifier
            let appName = runningApp?.localizedName
            let responsibleApp = ResponsibleProcess.pid(for: pid)
                .flatMap { NSRunningApplication(processIdentifier: $0) }
            result.append(CoreAudioProcessSnapshot(
                objectID: objectID,
                pid: pid,
                bundleID: effectiveBundleID,
                appName: appName,
                responsibleBundleID: responsibleApp?.bundleIdentifier,
                responsibleAppName: responsibleApp?.localizedName
            ))
        }
        return result
    }
}

/// Converts raw Core Audio Process Tap PCM buffers (any valid PCM Float32 rate/channel layout) into
/// frame-contiguous 48 kHz mono Float32 `CMSampleBuffer`s stamped on `CMClockGetHostTimeClock()`.
/// Reuses `MicrophoneBufferClock` + monotonic `conversionOrigin + emittedFrames` stamping so
/// resampled 44.1 / 96 kHz streams never trigger synthetic silence gaps in `SingleTrackAudioWriter`.
/// Strictly confined to the serial `sampleQueue` (or a single-threaded test caller).
internal final class CoreAudioTapSampleConverter: @unchecked Sendable {
    static let targetSampleRate: Double = SingleTrackAudioWriter.targetSampleRate
    /// Maximum tolerated lag behind `CMClockGetHostTimeClock()` before re-anchoring forward.
    /// Keeps multi-hour crystal skew bounded far inside `SingleTrackAudioWriter`'s `-1.0 s` guard
    /// without ever moving `pts` backward within an open segment.
    static let maxBackwardDriftSeconds: Double = 0.05
    static let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: targetSampleRate,
        channels: 1,
        interleaved: false
    )!

    private var clock = MicrophoneBufferClock()
    private var cachedSourceASBD: AudioStreamBasicDescription?
    private var cachedSourceFormat: AVAudioFormat?
    private var cachedConverter: AVAudioConverter?
    private var conversionOrigin: CMTime?
    private var emittedFrames: Int64 = 0
    private var pendingBoundary: (cutoff: CMTime, skipIf: @Sendable () -> Bool)?

    func reset() {
        clock.reset()
        cachedSourceASBD = nil
        cachedSourceFormat = nil
        cachedConverter = nil
        conversionOrigin = nil
        emittedFrames = 0
        pendingBoundary = nil
    }

    /// Schedules a boundary re-anchor to take effect only once `candidatePTS >= cutoff` (after
    /// `oldWriter` has received every pre-cutoff sample) and only if `skipIf()` is still false
    /// (nothing has reached `newWriter` yet). Preserves `cachedConverter` FIR state across
    /// same-format 5-minute rotations.
    func reanchor(after cutoff: CMTime, unless skipIf: @escaping @Sendable () -> Bool) {
        guard cutoff.isNumeric else { return }
        pendingBoundary = (cutoff: cutoff, skipIf: skipIf)
    }

    /// Validates an `AudioStreamBasicDescription` from `kAudioTapPropertyFormat` or a packet.
    static func makeSourceFormat(from asbd: AudioStreamBasicDescription) throws -> AVAudioFormat {
        guard asbd.mFormatID == kAudioFormatLinearPCM,
              asbd.mSampleRate.isFinite, asbd.mSampleRate >= 8_000, asbd.mSampleRate <= 192_000,
              asbd.mChannelsPerFrame >= 1, asbd.mChannelsPerFrame <= 8,
              (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0,
              asbd.mBitsPerChannel == 32 else {
            throw CoreAudioTapError.unsupportedFormat(sampleRate: asbd.mSampleRate, channels: asbd.mChannelsPerFrame)
        }
        var mutable = asbd
        guard let format = AVAudioFormat(streamDescription: &mutable) else {
            throw CoreAudioTapError.unsupportedFormat(sampleRate: asbd.mSampleRate, channels: asbd.mChannelsPerFrame)
        }
        return format
    }

    static func asbdsEqual(_ a: AudioStreamBasicDescription, _ b: AudioStreamBasicDescription) -> Bool {
        a.mSampleRate == b.mSampleRate
            && a.mFormatID == b.mFormatID
            && a.mFormatFlags == b.mFormatFlags
            && a.mBytesPerPacket == b.mBytesPerPacket
            && a.mFramesPerPacket == b.mFramesPerPacket
            && a.mBytesPerFrame == b.mBytesPerFrame
            && a.mChannelsPerFrame == b.mChannelsPerFrame
            && a.mBitsPerChannel == b.mBitsPerChannel
    }

    /// Converts copied channel buffers (`channelBuffers` has 1 entry for interleaved or `channels` entries for non-interleaved)
    /// into a 48 kHz mono Float32 `CMSampleBuffer`.
    func convert(
        channelBuffers: [Data],
        frameCount: Int,
        sourceASBD: AudioStreamBasicDescription,
        hostTime: UInt64?,
        sampleTime: Int64?
    ) throws -> CMSampleBuffer? {
        guard frameCount > 0 else { return nil }
        guard let hostTime, hostTime > 0 else {
            throw CoreAudioTapError.invalidTimestamp
        }

        let sourceFormat: AVAudioFormat
        let formatChanged: Bool
        if let cached = cachedSourceASBD, let fmt = cachedSourceFormat, Self.asbdsEqual(cached, sourceASBD) {
            sourceFormat = fmt
            formatChanged = false
        } else {
            sourceFormat = try Self.makeSourceFormat(from: sourceASBD)
            cachedSourceASBD = sourceASBD
            cachedSourceFormat = sourceFormat
            cachedConverter = nil
            formatChanged = true
        }

        let isNonInterleaved = (sourceASBD.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        let expectedBufferCount = isNonInterleaved ? Int(sourceASBD.mChannelsPerFrame) : 1
        guard channelBuffers.count == expectedBufferCount else {
            throw CoreAudioTapError.unsupportedFormat(sampleRate: sourceASBD.mSampleRate, channels: sourceASBD.mChannelsPerFrame)
        }

        guard let inputPCM = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: AVAudioFrameCount(frameCount)) else {
            return nil
        }
        inputPCM.frameLength = AVAudioFrameCount(frameCount)
        let bytesPerChannelBuffer = frameCount * Int(sourceASBD.mBytesPerFrame)
        let mutableList = UnsafeMutableAudioBufferListPointer(inputPCM.mutableAudioBufferList)
        guard mutableList.count == expectedBufferCount else {
            throw CoreAudioTapError.unsupportedFormat(sampleRate: sourceASBD.mSampleRate, channels: sourceASBD.mChannelsPerFrame)
        }
        for i in 0..<expectedBufferCount {
            guard channelBuffers[i].count >= bytesPerChannelBuffer, let dst = mutableList[i].mData else {
                throw CoreAudioTapError.unsupportedFormat(sampleRate: sourceASBD.mSampleRate, channels: sourceASBD.mChannelsPerFrame)
            }
            channelBuffers[i].withUnsafeBytes { raw in
                if let src = raw.baseAddress {
                    memcpy(dst, src, bytesPerChannelBuffer)
                }
            }
            mutableList[i].mDataByteSize = UInt32(bytesPerChannelBuffer)
        }

        let bufferTime = MicrophoneBufferTime(host: hostTime, sample: sampleTime, rate: sourceASBD.mSampleRate)
        guard let admitted = clock.admit(bufferTime, frames: frameCount, sampleRate: sourceASBD.mSampleRate) else {
            throw CoreAudioTapError.invalidTimestamp
        }

        if formatChanged || !admitted.continuous || conversionOrigin == nil {
            cachedConverter?.reset()
            conversionOrigin = admitted.time
            emittedFrames = 0
            pendingBoundary = nil
        } else if let origin = conversionOrigin {
            let candidatePTS = CMTimeAdd(
                origin,
                CMTime(value: emittedFrames, timescale: CMTimeScale(Self.targetSampleRate))
            )
            if let boundary = pendingBoundary, candidatePTS >= boundary.cutoff {
                pendingBoundary = nil
                if !boundary.skipIf() {
                    // Boundary crossed with nothing yet emitted to the successor segment:
                    // anchor strictly at max(cutoff, admitted.time) so oldWriter never sees a
                    // backward jump and fast-crystal skew snaps back cleanly without resetting
                    // cachedConverter FIR state.
                    conversionOrigin = CMTimeCompare(admitted.time, boundary.cutoff) >= 0 ? admitted.time : boundary.cutoff
                    emittedFrames = 0
                }
            } else if CMTimeSubtract(admitted.time, candidatePTS).seconds > Self.maxBackwardDriftSeconds {
                // Slow hardware crystal lagging > 50 ms behind host clock: re-anchor strictly
                // forward without resetting cachedConverter so relative never hits -1.0 s.
                conversionOrigin = admitted.time
                emittedFrames = 0
            }
        }

        let origin = conversionOrigin ?? admitted.time
        let outputPCM: AVAudioPCMBuffer
        // For 1-channel Float32 48 kHz, packed/interleaved (flags 0x9, as returned by
        // CATapDescription(monoGlobalTapButExcludeProcesses:)) and non-interleaved have
        // identical contiguous Float32 sample layouts, so both take the zero-converter fast path.
        if sourceFormat.sampleRate == Self.targetSampleRate,
           sourceFormat.channelCount == 1,
           sourceFormat.commonFormat == .pcmFormatFloat32 {
            outputPCM = inputPCM
        } else {
            let converter: AVAudioConverter
            if let existing = cachedConverter {
                converter = existing
            } else {
                guard let created = AVAudioConverter(from: sourceFormat, to: Self.targetFormat) else {
                    throw CoreAudioTapError.unsupportedFormat(sampleRate: sourceASBD.mSampleRate, channels: sourceASBD.mChannelsPerFrame)
                }
                created.sampleRateConverterQuality = AVAudioQuality.high.rawValue
                cachedConverter = created
                converter = created
            }

            let ratio = Self.targetSampleRate / sourceFormat.sampleRate
            let estimatedFrames = max(1, Int(ceil(Double(frameCount) * ratio)) + 64)
            guard let converted = AVAudioPCMBuffer(
                pcmFormat: Self.targetFormat,
                frameCapacity: AVAudioFrameCount(estimatedFrames)
            ) else { return nil }

            var consumed = false
            var convertError: NSError?
            let status = converter.convert(to: converted, error: &convertError) { _, outStatus in
                if consumed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                consumed = true
                outStatus.pointee = .haveData
                return inputPCM
            }
            if status == .error || convertError != nil {
                cachedConverter?.reset()
                throw CoreAudioTapError.unsupportedFormat(sampleRate: sourceASBD.mSampleRate, channels: sourceASBD.mChannelsPerFrame)
            }
            guard converted.frameLength > 0 else { return nil }
            outputPCM = converted
        }

        let pts = CMTimeAdd(
            origin,
            CMTime(value: emittedFrames, timescale: CMTimeScale(Self.targetSampleRate))
        )
        emittedFrames += Int64(outputPCM.frameLength)
        return Self.makeSampleBuffer(from: outputPCM, presentationTime: pts)
    }

    /// Packs a 48 kHz mono Float32 `AVAudioPCMBuffer` (interleaved or non-interleaved)
    /// into a standalone `CMSampleBuffer` carrying the canonical `targetFormat` ASBD.
    static func makeSampleBuffer(from buffer: AVAudioPCMBuffer, presentationTime: CMTime) -> CMSampleBuffer? {
        let frames = Int(buffer.frameLength)
        let byteCount = frames * MemoryLayout<Float>.size
        let firstBuffer = buffer.audioBufferList.pointee.mBuffers
        guard frames > 0,
              let channelData = firstBuffer.mData,
              Int(firstBuffer.mDataByteSize) >= byteCount else { return nil }

        var formatDescription: CMAudioFormatDescription?
        let asbd = Self.targetFormat.streamDescription
        guard CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &formatDescription
        ) == noErr, let formatDescription else {
            return nil
        }

        var blockBuffer: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: 0,
            blockBufferOut: &blockBuffer
        ) == noErr, let blockBuffer else {
            return nil
        }
        guard CMBlockBufferReplaceDataBytes(
            with: channelData,
            blockBuffer: blockBuffer,
            offsetIntoDestination: 0,
            dataLength: byteCount
        ) == noErr else {
            return nil
        }

        var sampleBuffer: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDescription,
            sampleCount: frames,
            presentationTimeStamp: presentationTime,
            packetDescriptions: nil,
            sampleBufferOut: &sampleBuffer
        ) == noErr else {
            return nil
        }
        return sampleBuffer
    }
}

/// Narrow transport abstraction over Core Audio Process Taps so `SystemAudioCaptureManager`
/// can be unit-tested deterministically without touching Core Audio HAL.
@MainActor
public protocol SystemAudioTapControlling: AnyObject, Sendable {
    var isDeviceRunning: Bool { get }
    func startCapture(
        exclusions: SystemAudioExclusionPolicy,
        mediaBudget: AudioMediaBudget,
        onSampleBuffer: @escaping @Sendable (CMSampleBuffer) -> Void,
        onError: @escaping @Sendable (Error) -> Void
    ) async throws
    func updateExclusions(_ exclusions: SystemAudioExclusionPolicy) async throws
    func stopCapture() async throws
    /// Re-anchors the sample converter's timeline origin cleanly when no segment writer is open.
    func reanchorTimeline()
    /// Schedules a post-cutoff boundary re-anchor that runs only after `candidatePTS >= cutoff`
    /// and `skipIf()` is false, preventing any backward PTS jump into either adjacent writer.
    func reanchorTimeline(after cutoff: CMTime, unless skipIf: @escaping @Sendable () -> Bool)
}

public extension SystemAudioTapControlling {
    func reanchorTimeline() {}
    func reanchorTimeline(after cutoff: CMTime, unless skipIf: @escaping @Sendable () -> Bool) {}
}

/// Production Core Audio Process Tap transport (macOS 15.0+).
/// Uses `AudioHardwareCreateProcessTap` + private aggregate device + `AudioDeviceCreateIOProcIDWithBlock`.
/// Never requires Screen Recording permission or an app restart.
@MainActor
public final class CoreAudioProcessTapTransport: SystemAudioTapControlling {
    /// Shared UID prefix for private aggregate devices created by this transport so
    /// `MicrophoneMonitor` never surfaces our own tap as a microphone in Settings or defaults.
    public nonisolated static let aggregateDeviceUIDPrefix = "app.solstone.system-audio-tap."

    private let sampleQueue: DispatchQueue
    private let permissionProvider: SystemAudioPermissionProvider
    private let processSnapshotsProvider: @Sendable () throws -> [CoreAudioProcessSnapshot]
    private let ownPID: pid_t
#if DEBUG || SOLSTONE_TEST_SUPPORT
    var _listenForTesting: ((@escaping @MainActor () -> Void) -> OSStatus)?
    var _startDeviceForTesting: (([AudioObjectID]) -> Void)?
    var _isStartedForTesting: Bool { isStarted }
#endif

    private var tapID: AudioObjectID = kAudioObjectUnknown
    private var aggregateDeviceID: AudioObjectID = kAudioObjectUnknown
    private var ioProcID: AudioDeviceIOProcID?
    private var processListListener: HALPropertyListener?
    private var defaultOutputListener: HALPropertyListener?
    private var tapFormatListener: HALPropertyListener?
    private var aggregateRateListener: HALPropertyListener?

    private var activePolicy: SystemAudioExclusionPolicy = .empty
    private var appliedExcludedObjectIDs: [AudioObjectID] = []
    private var appliedOutputDeviceUID: String?
    private var appliedAggregateSampleRate: Double?
    private var appliedTapASBD: AudioStreamBasicDescription?
    private var activeMediaBudget: AudioMediaBudget?
    private var activeOnSampleBuffer: (@Sendable (CMSampleBuffer) -> Void)?
    private var activeOnError: (@Sendable (Error) -> Void)?
    private var isStarted = false
    private var rebuildGeneration: UInt64 = 0
    private let converter = CoreAudioTapSampleConverter()
    /// Per-tap stop flag replaced on each build so callbacks queued by a torn-down tap can
    /// never execute after `teardownHardwareTap()`, even across a synchronous rebuild.
    private var activeTapStopped: OSAllocatedUnfairLock<Bool>?

    public init(
        sampleQueue: DispatchQueue,
        permissionProvider: SystemAudioPermissionProvider = .live,
        processSnapshotsProvider: @escaping @Sendable () throws -> [CoreAudioProcessSnapshot] = { try CoreAudioProcessExclusionResolver.liveProcessSnapshots() },
        ownPID: pid_t = getpid()
    ) {
        self.sampleQueue = sampleQueue
        self.permissionProvider = permissionProvider
        self.processSnapshotsProvider = processSnapshotsProvider
        self.ownPID = ownPID
    }

    public var isDeviceRunning: Bool {
        guard aggregateDeviceID != kAudioObjectUnknown else { return false }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunning,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(aggregateDeviceID, &addr, 0, nil, &size, &running) == noErr else {
            return false
        }
        return running != 0
    }

    public func startCapture(
        exclusions: SystemAudioExclusionPolicy,
        mediaBudget: AudioMediaBudget,
        onSampleBuffer: @escaping @Sendable (CMSampleBuffer) -> Void,
        onError: @escaping @Sendable (Error) -> Void
    ) async throws {
        guard permissionProvider.readAuthorization() == .authorized else {
            throw CoreAudioTapError.permissionDenied
        }
        activePolicy = exclusions
        activeMediaBudget = mediaBudget
        activeOnSampleBuffer = onSampleBuffer
        activeOnError = onError
        isStarted = true
        rebuildGeneration &+= 1
        do {
            try installHALListeners()
            try buildAndStartHardwareTap()
        } catch {
            stopFailedTap(error)
            throw error
        }
    }

    public func updateExclusions(_ exclusions: SystemAudioExclusionPolicy) async throws {
        let previous = activePolicy
        activePolicy = exclusions
        guard isStarted else { return }
        try refreshExclusions(bundleIDsChanged: previous.exactCaseExcludedBundleIDs != exclusions.exactCaseExcludedBundleIDs)
    }

    private func resolvedExclusions() throws -> [AudioObjectID] {
        CoreAudioProcessExclusionResolver.excludedObjectIDs(
            from: try processSnapshotsProvider(), policy: activePolicy, ownPID: ownPID
        )
    }

    private func refreshExclusions(bundleIDsChanged: Bool) throws {
        do {
            if !bundleIDsChanged, try resolvedExclusions() == appliedExcludedObjectIDs { return }
        } catch {
            stopFailedTap(error)
            throw error
        }
        try failClosedRebuild(reason: "audio exclusions changed")
    }

    public func reanchorTimeline() {
        let converter = self.converter
        sampleQueue.async {
            converter.reset()
        }
    }

    public func reanchorTimeline(after cutoff: CMTime, unless skipIf: @escaping @Sendable () -> Bool) {
        let converter = self.converter
        sampleQueue.async {
            converter.reanchor(after: cutoff, unless: skipIf)
        }
    }

    public func stopCapture() async throws {
        isStarted = false
        rebuildGeneration &+= 1
        removeHALListeners()
        teardownHardwareTap()
        activeOnSampleBuffer = nil
        activeOnError = nil
        activeMediaBudget = nil
        // Drain any already-dispatched sampleQueue work so callers see quiescence on return.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            sampleQueue.async {
                continuation.resume()
            }
        }
    }

    // MARK: - Hardware Lifecycle

    private func buildAndStartHardwareTap() throws {
        let excludedIDs = try resolvedExclusions()
#if DEBUG || SOLSTONE_TEST_SUPPORT
        if let start = _startDeviceForTesting {
            try startIfCurrent(excludedIDs) { start(excludedIDs) }
            return
        }
#endif
        let description = CATapDescription(monoGlobalTapButExcludeProcesses: excludedIDs)
        description.name = "solstone system audio"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        if #available(macOS 26.0, *) {
            description.bundleIDs = activePolicy.exactCaseExcludedBundleIDs
            description.isProcessRestoreEnabled = true
        }

        var createdTapID: AudioObjectID = kAudioObjectUnknown
        let tapStatus = AudioHardwareCreateProcessTap(description, &createdTapID)
        guard tapStatus == noErr, createdTapID != kAudioObjectUnknown else {
            throw CoreAudioTapError.createTapFailed(tapStatus)
        }
        tapID = createdTapID

        let tapUID = try Self.readTapUID(tapID: createdTapID)
        let tapASBD = try Self.readTapFormat(tapID: createdTapID)
        _ = try CoreAudioTapSampleConverter.makeSourceFormat(from: tapASBD)

        let outputUID = Self.defaultOutputDeviceUID()
        let aggUID = "\(Self.aggregateDeviceUIDPrefix)\(UUID().uuidString)"
        let tapOnlyAggDict: [String: Any] = [
            kAudioAggregateDeviceNameKey: "solstone-system-audio",
            kAudioAggregateDeviceUIDKey: aggUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: tapUID,
                    kAudioSubTapDriftCompensationKey: true,
                ],
            ],
        ]
        var aggDict = tapOnlyAggDict
        let attemptedOutputBinding = outputUID.map { !$0.isEmpty } ?? false
        if let outputUID, !outputUID.isEmpty {
            aggDict[kAudioAggregateDeviceMainSubDeviceKey] = outputUID
            aggDict[kAudioAggregateDeviceSubDeviceListKey] = [
                [kAudioSubDeviceUIDKey: outputUID],
            ]
        }

        var createdAggID: AudioObjectID = kAudioObjectUnknown
        var aggStatus = AudioHardwareCreateAggregateDevice(aggDict as CFDictionary, &createdAggID)
        if (aggStatus != noErr || createdAggID == kAudioObjectUnknown), attemptedOutputBinding {
            Logger.audio.warning("[SystemAudio] Aggregate device creation with default output sub-device failed (OSStatus \(aggStatus, privacy: .public)); retrying tap-only aggregate")
            createdAggID = kAudioObjectUnknown
            var retryDict = tapOnlyAggDict
            retryDict[kAudioAggregateDeviceUIDKey] = "\(Self.aggregateDeviceUIDPrefix)\(UUID().uuidString)"
            aggStatus = AudioHardwareCreateAggregateDevice(retryDict as CFDictionary, &createdAggID)
        }
        guard aggStatus == noErr, createdAggID != kAudioObjectUnknown else {
            throw CoreAudioTapError.createAggregateDeviceFailed(aggStatus)
        }
        aggregateDeviceID = createdAggID

        // Query the aggregate device's actual trailing tap input stream format (and nominal sample
        // rate) after binding to the clock sub-device, because 44.1/96 kHz DACs or Bluetooth HFP
        // headsets can clock the aggregate at a rate different from the pre-aggregate tap format.
        let effectiveASBD = Self.resolveAggregateTapFormat(aggregateDeviceID: createdAggID, fallback: tapASBD)

        sampleQueue.sync {
            converter.reset()
        }
        activeTapStopped?.withLock { $0 = true }
        let tapStopped = OSAllocatedUnfairLock(initialState: false)
        activeTapStopped = tapStopped

        guard let mediaBudget = activeMediaBudget,
              let onSampleBuffer = activeOnSampleBuffer,
              let onError = activeOnError else {
            throw CoreAudioTapError.createIOProcFailed(kAudioHardwareUnspecifiedError)
        }

        let capturedASBD = effectiveASBD
        let isTapNonInterleaved = (capturedASBD.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        let expectedTapBufferCount = isTapNonInterleaved ? max(1, Int(capturedASBD.mChannelsPerFrame)) : 1

        let validProcID = try Self.registerIOProc(
            aggregateDeviceID: createdAggID,
            capturedASBD: capturedASBD,
            expectedTapBufferCount: expectedTapBufferCount,
            sampleQueue: sampleQueue,
            sampleConverter: converter,
            tapStopped: tapStopped,
            mediaBudget: mediaBudget,
            onSampleBuffer: onSampleBuffer,
            onError: onError
        )
        ioProcID = validProcID

        // Disable any leading hardware sub-device input streams for this IOProc so duplex
        // default output devices (USB headsets/interfaces, Thunderbolt docks, Bluetooth HFP)
        // never open their physical mic input or force Bluetooth HFP downgrade.
        Self.disableNonTapInputStreams(aggregateDeviceID: createdAggID, ioProcID: validProcID, tapStreamCount: 1)

        try startIfCurrent(excludedIDs) {
            let startStatus = AudioDeviceStart(createdAggID, validProcID)
            guard startStatus == noErr else { throw CoreAudioTapError.startDeviceFailed(startStatus) }
        }

        appliedOutputDeviceUID = outputUID
        appliedAggregateSampleRate = Self.readNominalSampleRate(deviceID: createdAggID) ?? effectiveASBD.mSampleRate
        appliedTapASBD = tapASBD
        installTapFormatListener(tapID: createdTapID)
        installAggregateRateListener(aggregateDeviceID: createdAggID)
        Logger.audio.info("[SystemAudio] Core Audio process tap started (rate=\(Int(effectiveASBD.mSampleRate), privacy: .public)Hz, ch=\(effectiveASBD.mChannelsPerFrame, privacy: .public), excludedPIDs=\(excludedIDs.count, privacy: .public))")
    }

    /// Builds the real-time HAL IOProc block in a `nonisolated` static context so Swift 6 SE-0423
    /// never injects `@MainActor` dynamic actor-isolation assertions (`_dispatch_assert_queue_fail`)
    /// into the `@convention(block)` thunk invoked on Core Audio's RT IO thread.
    internal nonisolated static func makeIOProcBlock(
        capturedASBD: AudioStreamBasicDescription,
        expectedTapBufferCount: Int,
        sampleQueue: DispatchQueue,
        sampleConverter: CoreAudioTapSampleConverter,
        tapStopped: OSAllocatedUnfairLock<Bool>,
        mediaBudget: AudioMediaBudget,
        onSampleBuffer: @escaping @Sendable (CMSampleBuffer) -> Void,
        onError: @escaping @Sendable (Error) -> Void
    ) -> AudioDeviceIOBlock {
        let droppedInBurst = OSAllocatedUnfairLock(initialState: false)
        return { @Sendable inNow, inInputData, inInputTime, _, _ in
            guard !tapStopped.withLock({ $0 }) else { return }

            let inputFlags = inInputTime.pointee.mFlags
            let nowFlags = inNow.pointee.mFlags
            let hostTime: UInt64?
            if inputFlags.contains(.hostTimeValid), inInputTime.pointee.mHostTime > 0 {
                hostTime = inInputTime.pointee.mHostTime
            } else if nowFlags.contains(.hostTimeValid), inNow.pointee.mHostTime > 0 {
                hostTime = inNow.pointee.mHostTime
            } else {
                hostTime = nil
            }
            guard let validHostTime = hostTime else {
                sampleQueue.async {
                    guard !tapStopped.withLock({ $0 }) else { return }
                    onError(CoreAudioTapError.invalidTimestamp)
                }
                return
            }

            let sampleTime = CoreAudioTapInputBufferSlice.safeSampleTime(from: inInputTime.pointee)

            let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInputData))
            let bytesPerFrame = max(1, Int(capturedASBD.mBytesPerFrame))
            guard let selection = CoreAudioTapInputBufferSlice.select(
                from: abl,
                expectedBufferCount: expectedTapBufferCount,
                bytesPerFrame: bytesPerFrame
            ), let extent = AudioPCMExtent(frames: selection.frameCount, asbd: capturedASBD) else {
                return
            }

            let frameCount = selection.frameCount
            let bytesPerTapBuffer = frameCount * bytesPerFrame
            guard let lease = mediaBudget.reserve(.raw, bytes: extent.bytes, equivalentFrames: extent.equivalentFrames) else {
                let shouldReport = droppedInBurst.withLock { dropped -> Bool in
                    if dropped { return false }
                    dropped = true
                    return true
                }
                if shouldReport {
                    sampleQueue.async {
                        guard !tapStopped.withLock({ $0 }) else { return }
                        onError(CoreAudioTapError.mediaBudgetExhausted)
                    }
                }
                return
            }
            droppedInBurst.withLock { $0 = false }

            var copiedChannels: [Data] = []
            copiedChannels.reserveCapacity(expectedTapBufferCount)
            for idx in selection.range {
                guard let ptr = abl[idx].mData else {
                    lease.release()
                    return
                }
                copiedChannels.append(Data(bytes: ptr, count: bytesPerTapBuffer))
            }

            let channelsSnapshot = copiedChannels
            sampleQueue.async {
                defer { lease.release() }
                guard !tapStopped.withLock({ $0 }) else { return }
                do {
                    if let sampleBuffer = try sampleConverter.convert(
                        channelBuffers: channelsSnapshot,
                        frameCount: frameCount,
                        sourceASBD: capturedASBD,
                        hostTime: validHostTime,
                        sampleTime: sampleTime
                    ) {
                        onSampleBuffer(sampleBuffer)
                    }
                } catch {
                    onError(error)
                }
            }
        }
    }

    private nonisolated static func registerIOProc(
        aggregateDeviceID: AudioObjectID,
        capturedASBD: AudioStreamBasicDescription,
        expectedTapBufferCount: Int,
        sampleQueue: DispatchQueue,
        sampleConverter: CoreAudioTapSampleConverter,
        tapStopped: OSAllocatedUnfairLock<Bool>,
        mediaBudget: AudioMediaBudget,
        onSampleBuffer: @escaping @Sendable (CMSampleBuffer) -> Void,
        onError: @escaping @Sendable (Error) -> Void
    ) throws -> AudioDeviceIOProcID {
        let block = makeIOProcBlock(
            capturedASBD: capturedASBD,
            expectedTapBufferCount: expectedTapBufferCount,
            sampleQueue: sampleQueue,
            sampleConverter: sampleConverter,
            tapStopped: tapStopped,
            mediaBudget: mediaBudget,
            onSampleBuffer: onSampleBuffer,
            onError: onError
        )
        var createdProcID: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcIDWithBlock(&createdProcID, aggregateDeviceID, nil, block)
        guard procStatus == noErr, let validProcID = createdProcID else {
            throw CoreAudioTapError.createIOProcFailed(procStatus)
        }
        return validProcID
    }

    private func teardownHardwareTap() {
        activeTapStopped?.withLock { $0 = true }
        activeTapStopped = nil
        tapFormatListener?.invalidate()
        tapFormatListener = nil
        aggregateRateListener?.invalidate()
        aggregateRateListener = nil
        if aggregateDeviceID != kAudioObjectUnknown {
            if let ioProcID {
                _ = AudioDeviceStop(aggregateDeviceID, ioProcID)
                _ = AudioDeviceDestroyIOProcID(aggregateDeviceID, ioProcID)
                self.ioProcID = nil
            }
            _ = AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            aggregateDeviceID = kAudioObjectUnknown
        }
        if tapID != kAudioObjectUnknown {
            _ = AudioHardwareDestroyProcessTap(tapID)
            tapID = kAudioObjectUnknown
        }
        appliedExcludedObjectIDs = []
        appliedOutputDeviceUID = nil
        appliedAggregateSampleRate = nil
        appliedTapASBD = nil
    }

    // A replacement tap already has a writer. Verify before the first possible callback.
    private func startIfCurrent(_ ids: [AudioObjectID], start: () throws -> Void) throws {
        guard try resolvedExclusions() == ids else { throw CoreAudioTapError.exclusionsChangedDuringSetup }
        try start()
        appliedExcludedObjectIDs = ids
    }

    private func stopFailedTap(_ error: Error) {
        isStarted = false
        teardownHardwareTap()
        removeHALListeners()
        Logger.audio.error("[SystemAudio] Tap stopped: \(String(describing: error), privacy: .public)")
    }

    private func failClosedRebuild(reason: String) throws {
        guard isStarted else { return }
        Logger.audio.info("[SystemAudio] Fail-closed Core Audio tap rebuild: \(reason, privacy: .public)")
        teardownHardwareTap()
        do {
            guard permissionProvider.readAuthorization() == .authorized else {
                throw CoreAudioTapError.permissionDenied
            }
            try buildAndStartHardwareTap()
        } catch {
            stopFailedTap(error)
            throw error
        }
    }

    // MARK: - HAL Listeners

    private func installHALListeners() throws {
        removeHALListeners()
        let gen = rebuildGeneration
        let changed: @MainActor () -> Void = { [weak self] in
            guard let self, self.isStarted, self.rebuildGeneration == gen else { return }
            do {
                try self.refreshExclusions(bundleIDsChanged: false)
            } catch {
                self.activeOnError?(error)
            }
        }
        let status = registerListeners(generation: gen, changed: changed)
        guard status == noErr else { throw CoreAudioTapError.processListFailed(stage: "listener", status: status) }
    }

    private func registerListeners(generation gen: UInt64, changed: @escaping @MainActor () -> Void) -> OSStatus {
#if DEBUG || SOLSTONE_TEST_SUPPORT
        if let listen = _listenForTesting { return listen(changed) }
#endif
        let listener = HALPropertyListener(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyProcessObjectList,
            onChange: changed
        )
        processListListener = listener
        defaultOutputListener = HALPropertyListener(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyDefaultOutputDevice
        ) { [weak self] in
            guard let self, self.isStarted, self.rebuildGeneration == gen else { return }
            self.handleDefaultOutputChanged()
        }
        return listener.registrationStatus
    }

    private func installTapFormatListener(tapID: AudioObjectID) {
        tapFormatListener?.invalidate()
        let gen = rebuildGeneration
        tapFormatListener = HALPropertyListener(
            objectID: tapID,
            selector: kAudioTapPropertyFormat
        ) { [weak self] in
            guard let self, self.isStarted, self.rebuildGeneration == gen,
                  self.tapID == tapID else { return }
            guard let nextASBD = try? Self.readTapFormat(tapID: tapID) else { return }
            if let applied = self.appliedTapASBD,
               CoreAudioTapSampleConverter.asbdsEqual(applied, nextASBD) {
                return
            }
            do {
                try self.failClosedRebuild(reason: "tap format changed")
            } catch {
                self.activeOnError?(error)
            }
        }
    }

    private func installAggregateRateListener(aggregateDeviceID: AudioObjectID) {
        aggregateRateListener?.invalidate()
        let gen = rebuildGeneration
        aggregateRateListener = HALPropertyListener(
            objectID: aggregateDeviceID,
            selector: kAudioDevicePropertyNominalSampleRate
        ) { [weak self] in
            guard let self, self.isStarted, self.rebuildGeneration == gen,
                  self.aggregateDeviceID == aggregateDeviceID else { return }
            let nextRate = Self.readNominalSampleRate(deviceID: aggregateDeviceID)
            guard let nextRate, nextRate != self.appliedAggregateSampleRate else { return }
            do {
                try self.failClosedRebuild(reason: "aggregate sample rate changed")
            } catch {
                self.activeOnError?(error)
            }
        }
    }

    private func removeHALListeners() {
        processListListener?.invalidate()
        processListListener = nil
        defaultOutputListener?.invalidate()
        defaultOutputListener = nil
        tapFormatListener?.invalidate()
        tapFormatListener = nil
        aggregateRateListener?.invalidate()
        aggregateRateListener = nil
    }

    private func handleDefaultOutputChanged() {
        let nextUID = Self.defaultOutputDeviceUID()
        guard nextUID != appliedOutputDeviceUID else { return }
        do {
            try failClosedRebuild(reason: "default output device changed")
        } catch {
            activeOnError?(error)
        }
    }

    // MARK: - Core Audio Property Readers

    private static func readTapUID(tapID: AudioObjectID) throws -> String {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var uidRef: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(tapID, &addr, 0, nil, &size, &uidRef)
        guard status == noErr, let cfStr = uidRef?.takeRetainedValue() else {
            throw CoreAudioTapError.readTapPropertyFailed(status)
        }
        return cfStr as String
    }

    private static func readTapFormat(tapID: AudioObjectID) throws -> AudioStreamBasicDescription {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let status = AudioObjectGetPropertyData(tapID, &addr, 0, nil, &size, &asbd)
        guard status == noErr else {
            throw CoreAudioTapError.readTapPropertyFailed(status)
        }
        return asbd
    }

    private static func readNominalSampleRate(deviceID: AudioObjectID) -> Double? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &rate) == noErr,
              rate.isFinite, rate > 0 else {
            return nil
        }
        return rate
    }

    /// Reads the trailing (tap) input stream's active virtual format on `aggregateDeviceID`,
    /// falling back to `fallback` (with `kAudioDevicePropertyNominalSampleRate` applied if available).
    private static func resolveAggregateTapFormat(
        aggregateDeviceID: AudioObjectID,
        fallback: AudioStreamBasicDescription
    ) -> AudioStreamBasicDescription {
        var streamsAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var streamsSize: UInt32 = 0
        if AudioObjectGetPropertyDataSize(aggregateDeviceID, &streamsAddr, 0, nil, &streamsSize) == noErr {
            let count = Int(streamsSize) / MemoryLayout<AudioStreamID>.size
            if count > 0 {
                var streamIDs = [AudioStreamID](repeating: kAudioObjectUnknown, count: count)
                var readSize = streamsSize
                if AudioObjectGetPropertyData(aggregateDeviceID, &streamsAddr, 0, nil, &readSize, &streamIDs) == noErr,
                   let tapStreamID = streamIDs.last, tapStreamID != kAudioObjectUnknown {
                    var fmtAddr = AudioObjectPropertyAddress(
                        mSelector: kAudioStreamPropertyVirtualFormat,
                        mScope: kAudioObjectPropertyScopeGlobal,
                        mElement: kAudioObjectPropertyElementMain
                    )
                    var streamASBD = AudioStreamBasicDescription()
                    var fmtSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
                    if AudioObjectGetPropertyData(tapStreamID, &fmtAddr, 0, nil, &fmtSize, &streamASBD) == noErr,
                       (try? CoreAudioTapSampleConverter.makeSourceFormat(from: streamASBD)) != nil {
                        return streamASBD
                    }
                }
            }
        }
        var adjusted = fallback
        if let nominalRate = readNominalSampleRate(deviceID: aggregateDeviceID) {
            adjusted.mSampleRate = nominalRate
            if (try? CoreAudioTapSampleConverter.makeSourceFormat(from: adjusted)) != nil {
                return adjusted
            }
        }
        return fallback
    }

    private static func defaultOutputDeviceUID() -> String? {
        var outAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID: AudioDeviceID = kAudioObjectUnknown
        var outSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &outAddr, 0, nil, &outSize, &deviceID) == noErr,
              deviceID != kAudioObjectUnknown else {
            return nil
        }
        // Core Audio HAL rejects nesting an aggregate or multi-output device (Audio MIDI Setup,
        // Loopback, BlackHole multi-output) inside another aggregate's sub-device list.
        var transportAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var transportType: UInt32 = 0
        var transportSize = UInt32(MemoryLayout<UInt32>.size)
        if AudioObjectGetPropertyData(deviceID, &transportAddr, 0, nil, &transportSize, &transportType) == noErr,
           transportType == kAudioDeviceTransportTypeAggregate {
            Logger.audio.info("[SystemAudio] Default output device is an aggregate/multi-output device; using tap-only aggregate")
            return nil
        }
        var uidAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var uidRef: Unmanaged<CFString>?
        var uidSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &uidAddr, 0, nil, &uidSize, &uidRef) == noErr,
              let cfStr = uidRef?.takeRetainedValue() else {
            return nil
        }
        let s = cfStr as String
        return s.isEmpty ? nil : s
    }

    /// Disables all leading non-tap input streams on `aggregateDeviceID` for `ioProcID` via
    /// `kAudioDevicePropertyIOProcStreamUsage`. When the clock sub-device is duplex (USB
    /// interface/headset, Thunderbolt dock, Bluetooth headset, virtual driver), turning off
    /// its input streams prevents HAL from opening physical microphones or forcing Bluetooth
    /// HFP profile downgrade.
    private static func disableNonTapInputStreams(
        aggregateDeviceID: AudioObjectID,
        ioProcID: AudioDeviceIOProcID,
        tapStreamCount: Int
    ) {
        var streamsAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var streamsSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(aggregateDeviceID, &streamsAddr, 0, nil, &streamsSize) == noErr else {
            return
        }
        let totalStreams = Int(streamsSize) / MemoryLayout<AudioStreamID>.size
        guard totalStreams > tapStreamCount else { return }

        guard let ioProcOffset = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mIOProc),
              let numberStreamsOffset = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mNumberStreams),
              let streamArrayOffset = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn) else {
            return
        }
        let byteCount = streamArrayOffset + totalStreams * MemoryLayout<UInt32>.stride
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: byteCount,
            alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment
        )
        defer { raw.deallocate() }
        memset(raw, 0, byteCount)

        raw.storeBytes(
            of: unsafeBitCast(ioProcID, to: UnsafeMutableRawPointer.self),
            toByteOffset: ioProcOffset,
            as: UnsafeMutableRawPointer.self
        )
        raw.storeBytes(of: UInt32(totalStreams), toByteOffset: numberStreamsOffset, as: UInt32.self)
        let firstTapIndex = totalStreams - tapStreamCount
        for index in 0..<totalStreams {
            let flag: UInt32 = index >= firstTapIndex ? 1 : 0
            raw.storeBytes(
                of: flag,
                toByteOffset: streamArrayOffset + index * MemoryLayout<UInt32>.stride,
                as: UInt32.self
            )
        }

        var usageAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyIOProcStreamUsage,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectSetPropertyData(
            aggregateDeviceID,
            &usageAddr,
            0,
            nil,
            UInt32(byteCount),
            raw
        )
        if status != noErr {
            Logger.audio.warning("[SystemAudio] Failed to disable \(firstTapIndex, privacy: .public) non-tap input stream(s) on aggregate device (OSStatus \(status, privacy: .public))")
        }
    }
}
