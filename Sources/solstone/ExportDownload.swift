// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import ImportArchiveBridge

public struct ExportDownload: Sendable {
    public enum Decision: Int32, Sendable {
        case fresh = 1, resume = 2, probe = 3
        case restart = 4, append = 5, readOne = 6, verify = 7
        case badRange = 8, badValidator = 9, unsatisfied = 10, unconfirmed = 11, other = 12
    }

    let total: Int64
    let saved: Int64
    let expected: String

    public init(total: Int64, saved: Int64, expected: String) {
        self.total = total
        self.saved = saved
        self.expected = expected
    }

    public func decision(_ response: HTTPURLResponse? = nil) -> Decision? {
        guard let status = Int32(exactly: response?.statusCode ?? 0) else { return nil }
        let fields = [expected, response?.value(forHTTPHeaderField: "ETag"),
                      response?.value(forHTTPHeaderField: "Content-Range"),
                      response?.value(forHTTPHeaderField: "Content-Length")]
        var data = [UInt8]()
        for (index, field) in fields.enumerated() {
            if index > 0 { data.append(0) }
            guard let field else { data.append(45); continue }
            guard field.utf8.count <= 256, !field.utf8.contains(0) else { return nil }
            data.append(43)
            data.append(contentsOf: field.utf8)
        }
        return data.withUnsafeBufferPointer { buffer in
            guard let pointer = buffer.baseAddress else { return nil }
            return Decision(rawValue: sol_export_download(total, saved, 1, 1, status, pointer, buffer.count))
        }
    }
}
