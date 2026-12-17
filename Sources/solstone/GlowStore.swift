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
        let envelope = GlowEnvelope(directory: directory, id: id)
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
        var audio = false
        for (index, clip) in clips.enumerated() {
            let handle = try FileHandle(forReadingFrom: clip.url)
            defer { try? handle.close() }
            let offset = clip.frame / 48
            for samples in stride(from: 0, to: clip.samples, by: 960_000) {
                let size = min(clip.samples - samples, 960_000) * 2
                guard let bytes = try handle.read(upToCount: size), bytes.count == size else { throw GlowError.damaged }
                let start = offset + samples / 16
                let end = start + size / 32
                guard (index + 1 == clips.count || end <= clips[index + 1].frame / 48),
                      !final.writing.typing_ms.contains(where: { $0[0] < $0[1] && start < $0[1] && end > $0[0] })
                else { throw GlowError.damaged }
                final.duration = max(final.duration, end)
                try envelope.append(kind: "voice", at: start, data: Self.wav(bytes, offset: samples))
                audio = true
            }
        }
        if writing.text.isEmpty && (!audio || final.duration < 3000) {
            try envelope.retire()
            return
        }
        if !final.writing.typing_ms.isEmpty {
            let record = try GlowFiles.encode(final.writing)
            for i in stride(from: 0, to: record.count, by: 2 << 20) {
                try envelope.append(kind: "writing", at: nil, data: record.subdata(in: i..<min(i + (2 << 20), record.count)))
            }
        }
        try envelope.finish(opened: opened_at, duration: final.duration)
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
        let ready = directory.deletingLastPathComponent().appendingPathComponent(id + ".ready")
        try FileManager.default.moveItem(at: directory, to: ready)
        for file in try FileManager.default.contentsOfDirectory(at: ready, includingPropertiesForKeys: nil)
        where file.lastPathComponent.hasPrefix("audio-") || file.lastPathComponent.hasPrefix("pcm-") || file.lastPathComponent == "draft" {
            try FileManager.default.removeItem(at: file)
        }
    }

    func retire() throws {
        let retired = directory.deletingLastPathComponent().appendingPathComponent(id + ".retired")
        try FileManager.default.moveItem(at: directory, to: retired)
        try FileManager.default.removeItem(at: retired)
    }
}
