// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import SolstoneCore

public struct CaptureSources: OptionSet, Sendable, Codable, Hashable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let screen = CaptureSources(rawValue: 1 << 0)
    public static let microphone = CaptureSources(rawValue: 1 << 1)
    public static let systemAudio = CaptureSources(rawValue: 1 << 2)
    public static let audio: CaptureSources = [.microphone, .systemAudio]
    public static let all: CaptureSources = [.screen, .microphone, .systemAudio]

    public var includesScreen: Bool {
        contains(.screen)
    }

    public var includesMicrophone: Bool {
        contains(.microphone)
    }

    public var includesSystemAudio: Bool {
        contains(.systemAudio)
    }

    public func intersects(_ other: CaptureSources) -> Bool {
        !isDisjoint(with: other)
    }

    public var logDescription: String {
        var parts: [String] = []
        if contains(.screen) { parts.append("screen") }
        if contains(.microphone) { parts.append("mic") }
        if contains(.systemAudio) { parts.append("sysaudio") }
        return parts.isEmpty ? "none" : parts.joined(separator: "+")
    }
}
