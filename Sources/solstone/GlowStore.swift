// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CryptoKit
import Foundation

enum GlowFiles {
    static let root = StorageManager.defaultBaseDirectory.deletingLastPathComponent().appendingPathComponent("Glow", isDirectory: true)

    static func directory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
    }

    static func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}

private struct GlowWriting: Codable {
    var typing_ms: [[Int]] = []
    var text = ""
}

struct GlowDraft: Codable {
    let id: String
    let opened_at: String
    private(set) var duration = 0
    private var typing: Int?
    private var writing = GlowWriting()

    init(date: Date = Date(), zone: TimeZone = .current) {
        id = UUID().uuidString.lowercased()
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = zone
        format.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSxxx"
        opened_at = format.string(from: date)
    }

    mutating func changeMode(typing next: Bool, at ms: Int) {
        duration = max(duration, ms)
        if let start = typing, !next {
            writing.typing_ms.append([start, duration])
            typing = nil
        } else if typing == nil, next {
            typing = duration
        }
    }

    mutating func replace(_ text: String, at ms: Int) {
        guard typing != nil else { return }
        writing.text = text
        duration = max(ms, duration)
    }

    mutating func checkpoint(_ directory: URL, at ms: Int) throws {
        duration = max(ms, duration)
        try GlowFiles.encode(self).write(to: directory.appendingPathComponent("draft"), options: .atomic)
    }

    mutating func edit(_ text: String, directory: URL, at ms: Int) throws {
        guard typing != nil else { throw GlowError.unavailable }
        let marker = directory.appendingPathComponent("editing")
        try Data().write(to: marker, options: .withoutOverwriting)
        replace(text, at: ms)
        try checkpoint(directory, at: ms)
        try FileManager.default.removeItem(at: marker)
    }

    static func recover(_ directory: URL) throws {
        guard !FileManager.default.fileExists(atPath: directory.appendingPathComponent("editing").path)
        else { throw GlowError.damaged }
        let draft = try JSONDecoder().decode(Self.self, from: Data(contentsOf: directory.appendingPathComponent("draft")))
        guard directory.lastPathComponent == draft.id + ".open" else { throw GlowError.damaged }
        try draft.freeze(directory)
    }

    func freeze(_ directory: URL) throws {
        var final = self
        final.changeMode(typing: false, at: duration)
        let packed = directory.appendingPathComponent("packed")
        if FileManager.default.fileExists(atPath: packed.path) { return try publish(packed, directory) }
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        var clips: [(frame: Int, url: URL, samples: Int)] = []
        for name in names {
            let url = directory.appendingPathComponent(name)
            if name.hasPrefix("pcm-"), url.pathExtension == "count" {
                let pcm = url.deletingPathExtension()
                guard let frame = Int(pcm.lastPathComponent.dropFirst(4)), frame >= 0 else { throw GlowError.damaged }
                let count = try JSONDecoder().decode(Int.self, from: Data(contentsOf: url))
                guard count > 0 else { throw GlowError.damaged }
                clips.append((frame, pcm, count))
            } else if name.hasPrefix("audio-") {
                guard let ms = Int(name.dropFirst(6)), ms >= 0, ms <= Int.max / 48,
                      let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                      size.isMultiple(of: 2) else { throw GlowError.damaged }
                clips.append((ms * 48, url, size / 2))
            }
        }
        clips.sort { $0.frame < $1.frame }
        for (index, clip) in clips.enumerated() {
            let start = clip.frame / 48
            let end = (clip.frame / 3 + clip.samples) / 16
            guard (index + 1 == clips.count || end <= clips[index + 1].frame / 48),
                  !final.writing.typing_ms.contains(where: { $0[0] < $0[1] && start < $0[1] && end > $0[0] })
            else { throw GlowError.damaged }
            final.duration = max(final.duration, end)
        }
        if writing.text.isEmpty && (clips.isEmpty || final.duration < 3000) {
            try GlowEnvelope(directory: directory, id: id).retire()
            return
        }
        let staging = directory.appendingPathComponent("packing")
        if FileManager.default.fileExists(atPath: staging.path) { try FileManager.default.removeItem(at: staging) }
        try GlowFiles.directory(staging)
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSxxx"
        guard let zone = TimeZone(identifier: "GMT" + opened_at.suffix(6)),
              let opened = format.date(from: opened_at) else { throw GlowError.damaged }
        format.timeZone = zone
        let window = 300_000
        var windows: [(Int, Int, GlowWriting)] = []
        var start = 0
        repeat {
            var end = min(start + window, final.duration)
            if end < final.duration && final.duration - end < 3000 { end -= 3000 }
            let last = end == final.duration
            var local = GlowWriting()
            for (i, span) in final.writing.typing_ms.enumerated() {
                let a = max(start, span[0]), b = min(end, span[1])
                guard a < b || (span[0] == span[1] && a == b && (a < end || last)) else { continue }
                local.typing_ms.append([a - start, b - start])
                if i == final.writing.typing_ms.count - 1 && b == span[1] { local.text = writing.text }
            }
            if !local.text.isEmpty || clips.contains(where: {
                $0.frame / 3 < end * 16 + (last ? 15 : 0) && $0.frame / 3 + $0.samples > start * 16
            }) { windows.append((start, end, local)) }
            start = end
        } while start < final.duration
        let split = windows.count > 1
        for (start, end, local) in windows {
            let last = end == final.duration
            let child = split ? UUID().uuidString.lowercased() : id
            let folder = staging.appendingPathComponent(child + ".ready")
            let envelope = GlowEnvelope(directory: folder, id: child)
            try GlowFiles.directory(folder)
            for clip in clips {
                let frame = clip.frame / 3
                let lo = max(frame, start * 16)
                let hi = min(frame + clip.samples, end * 16 + (last ? 15 : 0))
                guard hi > lo else { continue }
                let handle = try FileHandle(forReadingFrom: clip.url)
                defer { try? handle.close() }
                try handle.seek(toOffset: UInt64((lo - frame) * 2))
                for offset in stride(from: 0, to: hi - lo, by: 960_000) {
                    let size = min(hi - lo - offset, 960_000) * 2
                    guard let bytes = try handle.read(upToCount: size), bytes.count == size else { throw GlowError.damaged }
                    try envelope.append(kind: "voice", at: (lo + offset) / 16 - start, data: Self.wav(bytes, offset: offset))
                }
            }
            if !local.typing_ms.isEmpty {
                let record = try GlowFiles.encode(local)
                for i in stride(from: 0, to: record.count, by: 2 << 20) {
                    try envelope.append(kind: "writing", at: nil, data: record.subdata(in: i..<min(i + (2 << 20), record.count)))
                }
            }
            if split { try Data(id.utf8).write(to: folder.appendingPathComponent("session"), options: .atomic) }
            let stamp = format.string(from: opened.addingTimeInterval(Double(start) / 1000))
            try envelope.finish(opened: stamp, duration: end - start)
        }
        try FileManager.default.moveItem(at: staging, to: packed)
        try publish(packed, directory)
    }

    // A restart drains only children still in the committed set.
    private func publish(_ packed: URL, _ directory: URL) throws {
        for child in try FileManager.default.contentsOfDirectory(at: packed, includingPropertiesForKeys: nil) {
            try FileManager.default.moveItem(at: child, to: directory.deletingLastPathComponent().appendingPathComponent(child.lastPathComponent))
        }
        try GlowEnvelope(directory: directory, id: id).retire()
    }

    static func wav(_ pcm: Data, offset: Int) -> Data {
        var bytes = Data()
        func ascii(_ s: String) { bytes.append(contentsOf: s.utf8) }
        func le(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) } }
        ascii("RIFF")
        le(UInt32(pcm.count + 64))
        ascii("WAVEfmt ")
        le(16)
        le(0x00010001) // PCM, mono
        le(16_000)
        le(32_000)
        le(0x00100002) // two-byte frames, 16-bit samples
        ascii("data")
        le(UInt32(pcm.count))
        bytes.append(pcm)
        ascii("LIST")
        le(20)
        ascii("glw1samp")
        le(8)
        withUnsafeBytes(of: UInt64(offset).littleEndian) { bytes.append(contentsOf: $0) }
        return bytes
    }
}

// Directory names are the publication boundary. Only .ready is deliverable.
// A retry reads exact bytes, never a regenerated encoding of the same object.
final class GlowEnvelope {
    let directory: URL
    let id: String
    private var chain = SHA256()
    private var count = 0

    init(directory: URL, id: String) {
        self.directory = directory
        self.id = id
    }

    struct Item: Codable {
        let kind: String
        let at_ms: Int?
        let data: Data
    }
    struct Part: Codable {
        var v = 1
        var source = "glow"
        let id: String
        let index: Int
        let items: [Item]
    }
    struct Finish: Codable {
        var v = 1
        var source = "glow"
        var owner = true
        let id: String
        let opened_at: String
        let duration_ms: Int
        let parts: Int
        let parts_sha256: String
    }

    func append(kind: String, at: Int?, data: Data) throws {
        let item = Item(kind: kind, at_ms: at, data: data)
        let bytes = try GlowFiles.encode(Part(id: id, index: count, items: [item]))
        guard bytes.count <= 4 << 20 else { throw GlowError.oversized }
        try bytes.write(to: directory.appendingPathComponent("part-\(count)"), options: .atomic)
        chain.update(data: Data(SHA256.hash(data: bytes)))
        count += 1
    }

    func finish(opened: String, duration: Int) throws {
        guard count > 0 else { throw GlowError.damaged }
        let hash = chain.finalize().map { String(format: "%02x", $0) }.joined()
        let finish = Finish(id: id, opened_at: opened, duration_ms: duration, parts: count, parts_sha256: hash)
        try GlowFiles.encode(finish).write(to: directory.appendingPathComponent("finish"), options: .atomic)
    }

    func retire() throws {
        let retired = directory.deletingLastPathComponent().appendingPathComponent(id + ".retired")
        try FileManager.default.moveItem(at: directory, to: retired)
        try FileManager.default.removeItem(at: retired)
    }
}
