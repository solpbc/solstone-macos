// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import os

enum GlowRelease {
    // Enable only when the journal and app are both ready for owners.
    #if SOLSTONE_GLOW_DEV
    static let enabled = true
    #else
    static let enabled = false
    #endif
}

// A later scan can discover the screenshot even if neither automatic
// source was configured at the time. Never tie exclusions to a pairing.
final class GlowPrivacy: @unchecked Sendable {
    static let shared: GlowPrivacy? = GlowRelease.enabled
        ? GlowPrivacy(file: GlowFiles.root.appendingPathComponent("exclusions.json")) : nil
    private struct Window: Codable {
        let first: Int64
        var last: Int64?
    }
    private let lock = NSLock()
    private let file: URL
    private var windows: [Window] = []
    private var unreadable = false

    init(file: URL, now: Date = Date()) {
        self.file = file
        do {
            windows = try JSONDecoder().decode([Window].self, from: Data(contentsOf: file))
            try end(now)
        } catch CocoaError.fileReadNoSuchFile {
        } catch {
            unreadable = true
            Logger.storage.error("Screenshot exclusions unavailable")
        }
    }

    func begin(_ date: Date = Date()) throws {
        try lock.withLock {
            guard !unreadable, windows.isEmpty || windows.last?.last != nil else { throw GlowError.unavailable }
            let updated = windows + [Window(first: Self.second(date))]
            try GlowFiles.directory(file.deletingLastPathComponent())
            try GlowFiles.encode(updated).write(to: file, options: .atomic)
            windows = updated
        }
    }

    func end(_ date: Date = Date()) throws {
        try lock.withLock {
            guard let tail = windows.last, tail.last == nil else { return }
            windows[windows.count - 1].last = max(tail.first, Self.second(date))
            try GlowFiles.encode(windows).write(to: file, options: .atomic)
        }
    }

    private static func second(_ date: Date) -> Int64 { Int64(floor(date.timeIntervalSince1970)) }

    var hasExclusions: Bool { lock.withLock { unreadable || !windows.isEmpty } }

    func excludes(_ date: Date?) -> Bool {
        lock.withLock {
            guard !unreadable else { return true }
            guard let date else { return !windows.isEmpty }
            let t = Self.second(date)
            return windows.contains { $0.first <= t && t <= ($0.last ?? .max) }
        }
    }
}
