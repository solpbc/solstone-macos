// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import ImportArchiveBridge

/// Locally recognize conversation exports before offering their bytes to a journal.
enum FolderTranscriptLayout {
    static let structured: Set<String> = ["json", "csv", "tsv", "html"]
    static let maxBytes = sol_structured_export_max_bytes()

    static func detectedKind(_ ext: String, data: Data?) -> FolderFileKind? {
        if ext == "vtt" || ext == "srt" { return .transcripts }
        guard let data, data.count <= maxBytes else { return nil }
        if structured.contains(ext) {
            guard !data.isEmpty else { return nil }
            let layout = ext.withCString { name in
                data.withUnsafeBytes { buffer in
                    sol_structured_export_layout(name, ext.utf8.count, buffer.baseAddress, buffer.count)
                }
            }
            switch layout {
            case 0: return nil
            case 1: return .transcripts
            default: return .other  // A known but unreadable transcript cannot become a document.
            }
        }
        return recognizesText(ext, data: data) ? .transcripts : nil
    }

    private static func recognizesText(_ ext: String, data: Data) -> Bool {
        guard var text = String(data: data, encoding: .utf8), !text.contains("\0") else { return false }
        if text.first == "\u{feff}" { text.removeFirst() }
        switch ext {
        case "txt", "md", "markdown", "log":
            if namedTextExport(text) { return true }
            let roles = Set(["user", "assistant", "human", "system", "chatgpt", "claude", "gemini"])
            var speakers = Set<String>()
            for line in text.split(whereSeparator: \.isNewline).prefix(256) {
                let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                guard parts.count == 2 else { continue }
                let markers = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "*"))
                let name = parts[0].trimmingCharacters(in: markers).lowercased()
                if roles.contains(name) && !parts[1].trimmingCharacters(in: markers).isEmpty {
                    speakers.insert(name)
                    if speakers.count >= 2 { return true }
                }
            }
            // Distinguish timestamped chat exports from ordinary notes with section labels.
            let pattern = #"(?m)^[\u200e\u200f]?(?:\d\d:\d\d:\d\d From [^\r\n:]{1,100} *:|\[\d{1,4}[-/\.]\d{1,2}[-/\.]\d{1,4},?\s+\d{1,2}:\d\d(?::\d\d)?(?:\s*[AP]M)?\]\s+[^:\r\n]{1,60}:|\d{1,2}[/\.]\d{1,2}[/\.]\d{2,4},?\s+\d{1,2}:\d\d(?:\s*[AP]M)? - [^:\r\n]{1,60}:|\d{4}-\d\d-\d\d \d\d:\d\d [^:\r\n]{1,60}:|\[\d\d:\d\d:\d\d\.\d{3} --> \d\d:\d\d:\d\d\.\d{3}\])"#
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
            return regex.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text)) >= 2
        default:
            return false
        }
    }

    private static func namedTextExport(_ text: String) -> Bool {
        let border = String(repeating: "=", count: 62)
        let footer = "Transcribed by https://otter.ai"
        guard text.contains(" <") || text.contains(footer) || text.contains(border) else { return false }
        let lines = text.split(maxSplits: 200_000, whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard lines.count >= 3, lines.count <= 200_000 else { return false }

        if lines.first == border, lines.count >= 9, lines[1].hasPrefix("Guild: "),
           lines[2].hasPrefix("Channel: "), lines.last == border, lines[lines.count - 3] == border,
           lines[lines.count - 2].hasPrefix("Exported "), lines[lines.count - 2].hasSuffix(" message(s)") {
            return lines[3..<(lines.count - 3)].contains { $0.hasPrefix("[") && $0.contains("] ") }
        }
        if lines.last == footer {
            let clock = #"^(?:[^:]{1,60}?\s{2,})?[0-9]{1,3}:[0-5][0-9](?::[0-5][0-9])?$"#
            var turns = 0
            var hasBody = false
            for line in lines.dropLast() {
                if line.range(of: clock, options: .regularExpression) != nil {
                    guard turns == 0 || hasBody else { return false }
                    turns += 1
                    hasBody = false
                } else {
                    guard turns > 0 else { return false }
                    hasBody = true
                }
            }
            return turns >= 2 && hasBody
        }
        let pattern = #"^[0-9]{2}:[0-9]{2}(?::[0-9]{2})?\s+<[ @+%~&]?([^>]{1,40})>\s+\S"#
        guard let irc = try? NSRegularExpression(pattern: pattern) else { return false }
        var speakers = Set<String>()
        var turns = 0
        for line in lines {
            if let match = irc.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
               let speaker = Range(match.range(at: 1), in: line) {
                speakers.insert(line[speaker].lowercased())
                turns += 1
            } else if !line.hasPrefix("--- ") && line.range(of: #"^[0-9]{2}:[0-9]{2} -!-"#, options: .regularExpression) == nil {
                return false
            }
        }
        return turns >= 3 && speakers.count >= 2
    }
}
