// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CoreAudio
import Foundation
import os
import Testing
@testable import solstone

@MainActor
struct ProcessListTests {
    private typealias Resolver = CoreAudioProcessExclusionResolver
    private static let failure = CoreAudioTapError.processListFailed(stage: "data", status: -42)
    private static let rule = SystemAudioExclusionPolicy(excludedAppNames: ["Player"])

    @Test func growthAndShrinkUseTheReturnedIDs() throws {
        let ids = try Resolver.processObjectIDs(size: { $0 = 4; return noErr }) { bytes, data in
            guard bytes >= 8 else { return kAudioHardwareBadPropertySizeError }
            data.storeBytes(of: UInt32(7), as: UInt32.self)
            data.storeBytes(of: UInt32(8), toByteOffset: 4, as: UInt32.self)
            bytes = 8
            return noErr
        }
        let clients = ids.map { CoreAudioProcessSnapshot(objectID: $0, pid: 22, bundleID: nil, appName: $0 == 8 ? "Player" : nil) }
        #expect(Resolver.excludedObjectIDs(from: clients, policy: Self.rule, ownPID: 1) == [8])
        let shorter = try Resolver.processObjectIDs(size: { $0 = 12; return noErr }) { bytes, data in
            data.storeBytes(of: UInt32(9), as: UInt32.self)
            bytes = 4
            return noErr
        }
        #expect(shorter == [9])
    }

    @Test func ambiguousReadsHaveOnlyOneRetry() throws {
        for first in ["full", "empty", "badSize", "zeroSize"] {
            var sizes = 0
            let ids = try Resolver.processObjectIDs(size: { bytes in
                sizes += 1
                bytes = sizes == 1 && first == "zeroSize" ? 0 : 4
                return noErr
            }) { bytes, data in
                if sizes == 1 {
                    if first == "empty" { bytes = 0 }
                    return first == "badSize" ? kAudioHardwareBadPropertySizeError : noErr
                }
                bytes = 4
                data.storeBytes(of: UInt32(3), as: UInt32.self)
                return noErr
            }
            #expect(ids == [3])
            #expect(sizes == 2)
        }
        var sizes = 0
        #expect(throws: CoreAudioTapError.incompleteProcessList) {
            try Resolver.processObjectIDs(size: { sizes += 1; $0 = 4; return noErr }, read: { _, _ in noErr })
        }
        #expect(sizes == 2)
        #expect(throws: Self.failure) {
            try Resolver.processObjectIDs(size: { $0 = 4; return noErr }, read: { _, _ in -42 })
        }
        #expect(throws: CoreAudioTapError.incompleteProcessList) {
            try Resolver.processObjectIDs(size: { $0 = 4; return noErr }, read: { bytes, _ in bytes = 3; return noErr })
        }
    }

    @Test(arguments: ["registration", "startup", "settings", "event", "arrival", "changed", "confirmation", "stable"])
    func onlyConfirmedTapsStart(_ scenario: String) async throws {
        let trace = LockedArray<String>([])
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let failure = Self.failure
        let player = CoreAudioProcessSnapshot(objectID: 4, pid: 2, bundleID: nil, appName: "Player")
        let tap = CoreAudioProcessTapTransport(
            sampleQueue: DispatchQueue(label: "test.audio"),
            permissionProvider: .constant(cause: .authorized),
            processSnapshotsProvider: {
                trace.append("snapshot")
                let index = reads.withLock { $0 += 1; return $0 }
                if scenario == "startup" || (index == 3 && ["settings", "event"].contains(scenario))
                    || (index == 5 && scenario == "confirmation") { throw failure }
                if index == 1 && scenario == "arrival" { return [] }
                if index == 5 && scenario == "changed" { return [] }
                return [player]
            },
            ownPID: 1
        )
        var notify: (@MainActor () -> Void)?
        tap._listenForTesting = {
            trace.append("listen")
            notify = $0
            return scenario == "registration" ? -43 : noErr
        }
        var starts: [[AudioObjectID]] = []
        tap._startDeviceForTesting = { starts.append($0) }
        let events = LockedArray<CoreAudioTapError>([])
        var thrown: CoreAudioTapError?
        do {
            let initial = scenario == "arrival" ? Self.rule : .empty
            try await tap.startCapture(exclusions: initial, mediaBudget: AudioMediaBudget(), onSampleBuffer: { _ in }, onError: {
                if let error = $0 as? CoreAudioTapError { events.append(error) }
            })
            if scenario == "event" { notify?() }
            else { try await tap.updateExclusions(Self.rule) }
        } catch let error as CoreAudioTapError {
            thrown = error
        }
        #expect(trace.all.first == "listen")
        #expect(tap._isStartedForTesting == (scenario == "stable"))
        switch scenario {
        case "registration":
            #expect(trace.all == ["listen"])
            #expect(thrown == .processListFailed(stage: "listener", status: -43))
            #expect(starts.isEmpty)
        case "startup":
            #expect(thrown == failure)
            #expect(starts.isEmpty)
        case "arrival":
            #expect(thrown == .exclusionsChangedDuringSetup)
            #expect(starts.isEmpty)
        case "stable":
            #expect(starts == [[], [4]])
            #expect(thrown == nil)
        case "event":
            #expect(events.all == [failure])
            #expect(starts == [[]])
        default:
            #expect(thrown == (scenario == "changed" ? .exclusionsChangedDuringSetup : failure))
            #expect(starts == [[]])
        }
        try await tap.stopCapture()
    }
}
