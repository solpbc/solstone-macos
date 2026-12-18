// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import SolstoneCore

public struct SetupContinuationStore: Sendable {
    public let directory: URL
    public let fileURL: URL
    private let replace: @Sendable (Data, URL) throws -> Void

    public static let defaultDirectory: URL = {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return appSupport.appendingPathComponent("sol", isDirectory: true)
    }()

    public init(directory: URL = SetupContinuationStore.defaultDirectory) {
        self.directory = directory
        self.fileURL = directory.appendingPathComponent("solstone-setup-continuation.json")
        self.replace = { try setupAtomicReplace(data: $0, to: $1) }
    }

    public init(
        directory: URL,
        replace: @escaping @Sendable (Data, URL) throws -> Void
    ) {
        self.directory = directory
        self.fileURL = directory.appendingPathComponent("solstone-setup-continuation.json")
        self.replace = replace
    }

    public func load() -> SetupContinuation? {
        try? loadChecked()
    }

    public func loadChecked() throws -> SetupContinuation? {
        do {
            let data = try Data(contentsOf: fileURL)
            return try JSONDecoder().decode(SetupContinuation.self, from: data)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    public func save(_ record: SetupContinuation) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(record)
        try replace(data, fileURL)
    }

    public func clear() throws {
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
    }
}
