// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import AVFoundation
import CryptoKit
import Foundation
import Testing
import os
@testable import solstone

@MainActor
struct GlowTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let route = SharedSourceRoute(identity: "one", port: 6789, incarnation: 3)
    private func cleanup() { try? FileManager.default.removeItem(at: root) }

    private func freeze(_ duration: Int = 2, text: String = "thought", audio: Int = 0) throws -> URL {
        var draft = GlowDraft(date: Date(timeIntervalSince1970: 25_199), zone: TimeZone(secondsFromGMT: -25200)!)
        let dir = root.appendingPathComponent(draft.id + ".open")
        try GlowFiles.directory(dir)
        if audio > 0 { try Data(repeating: 255, count: audio * 2).write(to: dir.appendingPathComponent("audio-0")) }
        draft.changeMode(typing: true, at: duration)
        try draft.edit("erased", directory: dir, at: duration)
        try draft.edit(text, directory: dir, at: duration)
        try GlowDraft.recover(dir)
        return root.appendingPathComponent(draft.id + ".ready")
    }

    @Test func namedDeviceSurvivesUpgradeAndCorruptSettingsBlockOpening() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { cleanup(); defaults.removePersistentDomain(forName: suite) }
        defaults.set("named", forKey: "glow.mic")
        let controller = GlowController(root: root, defaults: defaults)
        #expect(controller.micUID == "named")
        #expect(controller.change(.scene) { $0.scene = .garden })
        defaults.removeObject(forKey: "glow.mic")
        let url = root.appendingPathComponent("preferences")
        let json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(Set(json.keys) == ["scene", "micUID"])
        #expect(GlowController(root: root, defaults: defaults).microphoneForOpening() == "named")
        var cache = GlowCache(pairing: "one", enabled: true)
        cache.guided = true
        try GlowFiles.encode(cache).write(to: root.appendingPathComponent("bundle"))
        let broken = Data("{".utf8)
        try broken.write(to: url)
        let loaded = GlowController(root: root, defaults: defaults)
        loaded.update(identity: "one", route: nil)
        #expect(!loaded.needsGuide && loaded.preferencesUnavailable)
        #expect(loaded.microphoneForOpening() == nil)
        #expect(loaded.failedOpen)
        #expect(!loaded.change(.sensitivity) { $0.sensitivity = 1 })
        #expect(try Data(contentsOf: url) == broken)
    }

    @Test func failedPreferenceWriteKeepsSelectionUntilRetry() throws {
        defer { cleanup() }
        let controller = GlowController(root: root)
        #expect(controller.change(.microphone) { $0.micUID = "named" })
        let url = root.appendingPathComponent("preferences")
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        #expect(!controller.change(.microphone) { $0.micUID = "" })
        #expect(controller.failedField == .microphone && controller.micUID == "named")
        #expect(controller.storageFailure == nil)
        try FileManager.default.removeItem(at: url)
        #expect(controller.change(.scene) { $0.scene = .garden })
        #expect(controller.failedField == nil)
        let loaded = GlowController(root: root)
        #expect(loaded.scene == .garden && loaded.micUID == "named")
    }

    @Test func thresholdAndFinalText() throws {
        defer { cleanup() }
        for (ms, audio, text, keep) in [(2999, 1, "", false), (3000, 1, "", true), (5000, 0, "", false), (0, 0, "x", true)] {
            let url = try freeze(ms, text: text, audio: audio)
            #expect(FileManager.default.fileExists(atPath: url.path) == keep)
        }
        let input = try GlowInput(root: root)
        try input.mode(typing: true)
        try input.edit("secret")
        try input.mode(typing: false)
        #expect(throws: GlowError.self) { try input.edit("forbidden") }
        try input.mode(typing: true)
        try input.edit("last")
        try input.end()
        #expect(throws: GlowError.self) { try input.edit("too late") }
        try GlowDraft.recover(input.directory)
        let ready = input.directory.deletingPathExtension().appendingPathExtension("ready")
        let part = try JSONDecoder().decode(GlowEnvelope.Part.self, from: Data(contentsOf: ready.appendingPathComponent("part-0")))
        let body = try #require(try JSONSerialization.jsonObject(with: part.items[0].data) as? [String: Any])
        #expect(body["text"] as? String == "last")
        #expect((body["typing_ms"] as? [[Int]])?.count == 2)
    }

    @Test func failedEditHoldsSupersededDraft() throws {
        defer { cleanup() }
        let input = try GlowInput(root: root)
        try input.mode(typing: true)
        try input.edit("old")
        try Data().write(to: input.directory.appendingPathComponent("editing"))
        #expect(throws: (any Error).self) { try input.edit("") }
        #expect(throws: GlowError.self) { try GlowDraft.recover(input.directory) }
    }

    @Test func wavAndWritingBoundaries() throws {
        defer { cleanup() }
        let text = String(repeating: "a", count: (2 << 20) - 10) + "🌸"
        #expect(GlowDraft.wav(Data([254, 255]), offset: 960_000).base64EncodedString() ==
            "UklGRkIAAABXQVZFZm10IBAAAAABAAEAgD4AAAB9AAACABAAZGF0YQIAAAD+/0xJU1QUAAAAZ2x3MXNhbXAIAAAAAKYOAAAAAAA=")
        let ready = try freeze(60_000, text: text, audio: 960_001)
        let finish = try JSONDecoder().decode(GlowEnvelope.Finish.self, from: Data(contentsOf: ready.appendingPathComponent("finish")))
        #expect(finish.opened_at == "1969-12-31T23:59:59.000-07:00")
        #expect(finish.parts == 4 && finish.owner && finish.source == "glow")
        var hashes = Data()
        var writing = Data()
        for i in 0..<finish.parts {
            let bytes = try Data(contentsOf: ready.appendingPathComponent("part-\(i)"))
            #expect(bytes.count <= 4 << 20)
            hashes.append(contentsOf: SHA256.hash(data: bytes))
            let item = try JSONDecoder().decode(GlowEnvelope.Part.self, from: bytes).items[0]
            if i < 2 {
                #expect(item.kind == "voice")
                #expect(item.at_ms == i * 60_000)
                #expect(item.data.count == (i == 0 ? 1_920_072 : 74))
                #expect(item.data.prefix(4) == Data("RIFF".utf8))
            } else {
                #expect(item.kind == "writing" && item.at_ms == nil)
                if i == 2 { #expect(String(data: item.data, encoding: .utf8) == nil) }
                writing.append(item.data)
            }
        }
        #expect(GlowFiles.digest(hashes) == finish.parts_sha256)
        let body = try #require(try JSONSerialization.jsonObject(with: writing) as? [String: Any])
        #expect(body["text"] as? String == text)
        #expect(body["typing_ms"] as? [[Int]] == [[60_000,60_000]])
    }

    @Test func storageNoticesOnlyDescribeInputFailures() throws {
        defer { cleanup() }
        let controller = GlowController(root: root)
        controller.storageUnavailable()
        #expect(controller.storageFailure == nil)
        controller.saveFailed(CocoaError(.fileWriteOutOfSpace))
        #expect(controller.storageFailure == MacStrings.macos_glow_state_savefailed_storagefull())
        controller.startedInput()
        #expect(controller.storageFailure == nil)
    }

    @Test func splitAtFiveMinutesThroughRestart() throws {
        defer { cleanup() }
        var draft = GlowDraft(date: Date(timeIntervalSince1970: 25_199), zone: TimeZone(secondsFromGMT: -25200)!)
        let dir = root.appendingPathComponent(draft.id + ".open")
        try GlowFiles.directory(dir)
        let pcm = Data(repeating: 1, count: 32000) + Data(repeating: 2, count: 62 * 32000)
        try pcm.write(to: dir.appendingPathComponent("pcm-14352024"))
        try GlowFiles.encode(pcm.count / 2).write(to: dir.appendingPathComponent("pcm-14352024.count"))
        draft.changeMode(typing: true, at: 400000)
        try draft.edit("final", directory: dir, at: 601000)
        try GlowDraft.recover(dir)
        let folders = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        let ready = try folders.filter { $0.pathExtension == "ready" }.map { url in
            (url, try JSONDecoder().decode(GlowEnvelope.Finish.self, from: Data(contentsOf: url.appendingPathComponent("finish"))))
        }.sorted { $0.1.opened_at < $1.1.opened_at }
        #expect(ready.map { $0.1.duration_ms } == [300000, 297000, 4000])
        #expect(ready[1].1.opened_at == "1970-01-01T00:04:59.000-07:00")
        var bytes = Data()
        var times: [Int] = []
        var texts: [String] = []
        for (url, finish) in ready {
            #expect(try String(contentsOf: url.appendingPathComponent("session"), encoding: .utf8) == draft.id)
            for i in 0..<finish.parts {
                let data = try Data(contentsOf: url.appendingPathComponent("part-\(i)"))
                let part = try JSONDecoder().decode(GlowEnvelope.Part.self, from: data)
                let item = try #require(part.items.first)
                if item.kind == "voice" {
                    if times.isEmpty { #expect(item.data.count == 72 + 15992 * 2) }
                    times.append(try #require(item.at_ms))
                    bytes.append(item.data.dropFirst(44).dropLast(28))
                } else {
                    let writing = try #require(JSONSerialization.jsonObject(with: item.data) as? [String: Any])
                    texts.append(try #require(writing["text"] as? String))
                }
            }
        }
        #expect(bytes == pcm)
        #expect(times == [299000, 0, 60000])
        #expect(texts == ["", "final"])
        try GlowFiles.directory(dir)
        try draft.checkpoint(dir, at: 601000)
        let packed = dir.appendingPathComponent("packed")
        try GlowFiles.directory(packed)
        try FileManager.default.removeItem(at: ready[0].0)
        for (url, _) in ready.dropFirst() {
            try FileManager.default.moveItem(at: url, to: packed.appendingPathComponent(url.lastPathComponent))
        }
        try GlowDraft.recover(dir)
        #expect(!FileManager.default.fileExists(atPath: ready[0].0.path))
        for (url, finish) in ready.dropFirst() {
            let data = try Data(contentsOf: url.appendingPathComponent("finish"))
            #expect(try JSONDecoder().decode(GlowEnvelope.Finish.self, from: data).id == finish.id)
        }
    }

    @Test func longWritingOnlyKeepsItsID() throws {
        defer { cleanup() }
        var draft = GlowDraft()
        let dir = root.appendingPathComponent(draft.id + ".open")
        try GlowFiles.directory(dir)
        draft.changeMode(typing: true, at: 0)
        try draft.edit("last", directory: dir, at: 325000)
        try GlowDraft.recover(dir)
        let ready = root.appendingPathComponent(draft.id + ".ready")
        #expect(FileManager.default.fileExists(atPath: ready.appendingPathComponent("finish").path))
        #expect(!FileManager.default.fileExists(atPath: ready.appendingPathComponent("session").path))
    }

    @Test func microphoneClockAndStop() async throws {
        defer { cleanup() }
        var draft = GlowDraft()
        let dir = root.appendingPathComponent(draft.id + ".open")
        try GlowFiles.directory(dir)
        let mic = ExternalMicCapture(device: AudioInputDevice(id: 0, name: "test", uid: "test",
            manufacturer: nil, sampleRate: 48_000, transportType: .virtual))
        let voice = GlowVoice(directory: dir, origin: 10, earliest: 10, failure: { _ in Issue.record("write") })
        voice.attach(mic)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800))
        buffer.frameLength = 4800
        buffer.floatChannelData?[0].initialize(repeating: 0, count: 4800)
        mic._suspendProcessingForTesting()
        for (at, sample) in [(10.0, 0), (10.101, 4800), (14.0, 192000)] {
            mic._enqueueForTesting(buffer, when: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: at),
                sampleTime: Int64(sample), atRate: 48000))
        }
        mic._resumeProcessingForTesting()
        await mic.drain()
        mic.stop()
        voice.stopAt(14.0625)
        voice.end()
        draft.changeMode(typing: true, at: 4062)
        try draft.checkpoint(dir, at: 4500)
        try GlowDraft.recover(dir)
        let ready = root.appendingPathComponent(draft.id + ".ready")
        for (i, count) in [3200, 1000].enumerated() {
            let bytes = try Data(contentsOf: ready.appendingPathComponent("part-\(i)"))
            let item = try JSONDecoder().decode(GlowEnvelope.Part.self, from: bytes).items[0]
            #expect(item.data.count == 72 + count * 2)
            #expect(item.data.suffix(8) == Data(count: 8))
        }
    }

    @Test func continuousMicrophoneRecovery() throws {
        defer { cleanup() }
        var draft = GlowDraft()
        let dir = root.appendingPathComponent(draft.id + ".open")
        try GlowFiles.directory(dir)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000))
        buffer.frameLength = 48000
        buffer.floatChannelData?[0].initialize(repeating: 0.25, count: 48000)
        let voice = GlowVoice(directory: dir, origin: 0, earliest: 0, failure: { _ in Issue.record("write") })
        for second in 0..<120 {
            voice.accept(buffer, CMTime(value: Int64(second), timescale: 1))
        }
        buffer.frameLength = 3
        voice.accept(buffer, CMTime(value: 120, timescale: 1))
        voice.accept(buffer, CMTime(value: 120 * 48000 + 3, timescale: 48000), restart: true)
        voice.end()
        try draft.checkpoint(dir, at: 120001)
        let file = dir.appendingPathComponent("pcm-0")
        let data = try Data(contentsOf: file)
        try Data(data.dropLast()).write(to: file)
        #expect(throws: (any Error).self) { try GlowDraft.recover(dir) }
        try (data + Data([1])).write(to: file)
        try GlowDraft.recover(dir)
        let ready = root.appendingPathComponent(draft.id + ".ready")
        var audio = Data()
        for i in 0..<4 {
            let bytes = try Data(contentsOf: ready.appendingPathComponent("part-\(i)"))
            let item = try JSONDecoder().decode(GlowEnvelope.Part.self, from: bytes).items[0]
            #expect(item.at_ms == [0, 60000, 120000, 120000][i])
            var offset = UInt64([0, 960000, 1920000, 0][i]).littleEndian
            let marker = withUnsafeBytes(of: &offset) { Data($0) }
            #expect(item.data.suffix(8) == marker)
            if i < 3 { audio.append(item.data.dropFirst(44).dropLast(28)) }
        }
        #expect(audio == data)
    }

    @Test func audioEpochRejectsBeforeAndAfter() throws {
        defer { cleanup() }
        try GlowFiles.directory(root)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480))
        buffer.frameLength = 480
        buffer.floatChannelData?[0].initialize(repeating: 0.25, count: 480)
        let epoch = GlowVoice.now.rounded(.down) - 3
        let writeFailed = OSAllocatedUnfairLock(initialState: false)
        let unavailable = root.appendingPathComponent("missing")
        let broken = GlowVoice(directory: unavailable, origin: epoch, earliest: epoch) { error in
            writeFailed.withLock { $0 = error != nil }
        }
        broken.accept(buffer, CMTime(seconds: epoch + 1, preferredTimescale: 48_000))
        #expect(writeFailed.withLock { $0 })
        let voice = GlowVoice(directory: root, origin: epoch, earliest: epoch + 1, failure: { _ in Issue.record("writer") })
        voice.accept(buffer, CMTime(seconds: epoch, preferredTimescale: 48_000))
        voice.stopAt(epoch + 1.005)
        voice.accept(buffer, CMTime(seconds: epoch + 1, preferredTimescale: 48_000))
        voice.end()
        voice.accept(buffer, CMTime(seconds: epoch + 2, preferredTimescale: 48_000))
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == ["pcm-48000", "pcm-48000.count"])
        let bytes = try Data(contentsOf: root.appendingPathComponent("pcm-48000"))
        #expect((158...160).contains(bytes.count) && bytes.contains(where: { $0 != 0 }))
    }

    @Test func laterAutomaticScansExcludeMarkedImagesAndDocuments() throws {
        defer { cleanup() }
        let ledger = root.appendingPathComponent("ledger")
        let files = root.appendingPathComponent("automatic")
        try GlowFiles.directory(files)
        let now = Date()
        try GlowPrivacy(file: ledger).begin(now.addingTimeInterval(-1))
        for name in ["image.png", "document.pdf", "ordinary.pdf"] {
            let path = files.appendingPathComponent(name)
            try Data("test".utf8).write(to: path)
            if name == "ordinary.pdf" { continue }
            let bytes = try PropertyListSerialization.data(fromPropertyList: true, format: .binary, options: 0)
            let result = bytes.withUnsafeBytes {
                setxattr(path.path, "com.apple.metadata:kMDItemIsScreenCapture", $0.baseAddress, bytes.count, 0, 0)
            }
            try #require(result == 0)
        }
        let end = now.addingTimeInterval(1)
        let recovered = GlowPrivacy(file: ledger, now: end)
        #expect(recovered.excludes(now))
        #expect(recovered.excludes(end))
        #expect(!recovered.excludes(now.addingTimeInterval(-3)))
        #expect(!recovered.excludes(now.addingTimeInterval(3)))
        let walk = FolderSourceMacReader(glowPrivacy: recovered).walk(rootPath: files.path, bookmark: nil)
        #expect(walk.files.map(\.relativePath) == ["ordinary.pdf"])
        #expect(walk.deferredPaths.isSuperset(of: ["image.png", "document.pdf"]))
        let folder = ScreenshotFolder(path: files.path, name: "automatic", isDesktop: false)
        #expect(ScreenshotMacReader(glowPrivacy: recovered).list(folder, now: end) == .files([]))
    }

    // Published typed case in client-ingest-contract/fixtures/glow.json, 608c8763.
    @Test func journalVectorAndExpiredStage() async throws {
        defer { cleanup() }
        let ready = root.appendingPathComponent("db54e2b0-708d-4074-bab8-fd5578e77180.ready")
        try GlowFiles.directory(ready)
        let part = Data(#"{"v":1,"source":"glow","id":"db54e2b0-708d-4074-bab8-fd5578e77180","index":0,"items":[{"kind":"writing","data":"eyJ0eXBpbmdfbXMiOltbMTAsMjBdXSwidGV4dCI6ImNhZsOpIn0="}]}"#.utf8)
        let finish = Data(#"{"v":1,"source":"glow","id":"db54e2b0-708d-4074-bab8-fd5578e77180","owner":true,"opened_at":"2026-12-12T23:59:58.000-07:00","duration_ms":20,"parts":1,"parts_sha256":"3f52141cd3c9f79460188c7f645921e11c9965fc7cfe766e9a6e9bf5978c03db"}"#.utf8)
        try part.write(to: ready.appendingPathComponent("part-0"))
        try finish.write(to: ready.appendingPathComponent("finish"))
        let partAck = Data(#"{"id":"db54e2b0-708d-4074-bab8-fd5578e77180","index":0,"sha256":"d3dfe0d0d3f060921a425dcc86fe338c8b8786d4c70f12076009d88dc314a9ab"}"#.utf8)
        let finishAck = Data(#"{"id":"db54e2b0-708d-4074-bab8-fd5578e77180","sha256":"6f88330e0e2d7cb085d615e57f77e6bea1d62b6f2b0dc502c7d25187959ded31"}"#.utf8)
        var calls = [String]()
        var client = GlowDelivery(route: route, current: { true })
        client.send = { req, _ in
            let name = try #require(req.url?.lastPathComponent)
            calls.append(name)
            #expect(req.httpBody == (name == "part" ? part : finish))
            if calls.count == 2 { throw URLError(.timedOut) }
            if calls.count == 3 {
                return .init(status: 409, body: Data(#"{"error":"conflict","reason_code":"glow_incomplete","detail":"expired"}"#.utf8))
            }
            return .init(status: 200, body: name == "part" ? partAck : finishAck)
        }
        do { try await client.deliver(ready); Issue.record("lost reply") } catch is URLError {}
        do { try await client.deliver(ready); Issue.record("expired stage") } catch GlowError.incomplete {}
        try await client.deliver(ready)
        #expect(calls == ["part", "finish", "finish", "part", "finish"])
    }

    @Test func exactReceiptsAndAmbiguousFinish() async throws {
        defer { cleanup() }
        let ready = try freeze()
        let session = UUID().uuidString.lowercased()
        try Data(session.utf8).write(to: ready.appendingPathComponent("session"))
        let id = ready.deletingPathExtension().lastPathComponent
        var path = [String]()
        var client = GlowDelivery(route: route, current: { true })
        client.send = { request, _ in
            let url = try #require(request.url)
            let data = try #require(request.httpBody)
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "X-Solstone-Protocol-Version") == "3")
            #expect(url.absoluteString == self.route.base + "/app/devices/ingest/glow/" + url.lastPathComponent)
            #expect(request.value(forHTTPHeaderField: "X-Solstone-Glow-Session") == (url.lastPathComponent == "finish" ? session : nil))
            path.append(url.lastPathComponent)
            var receipt: [String: Any] = ["id": id, "sha256": GlowFiles.digest(data)]
            if url.lastPathComponent == "part" { receipt["index"] = 0 }
            else if path.count == 2 { throw URLError(.networkConnectionLost) }
            return .init(status: 201, body: try JSONSerialization.data(withJSONObject: receipt))
        }
        do { try await client.deliver(ready); Issue.record("lost reply") } catch is URLError {}
        try await client.deliver(ready)
        #expect(path == ["part","finish","finish"])
        #expect(!FileManager.default.fileExists(atPath: ready.path))
    }

    @Test func noAckOnLateOrWrongReply() async throws {
        defer { cleanup() }
        let ready = try freeze()
        var valid = true
        var client = GlowDelivery(route: route, current: { valid })
        client.send = { _, _ in .init(status: 200, body: Data("{}".utf8)) }
        do { try await client.deliver(ready); Issue.record("wrong reply") } catch {}
        client.send = { _, _ in valid = false; return .init(status: 200, body: Data()) }
        do { try await client.deliver(ready); Issue.record("stale") } catch is CancellationError {}
        #expect(FileManager.default.fileExists(atPath: ready.path))
    }

    @Test func failedBundleCanRetryAndUnlinkInvalidatesCallbacks() async throws {
        defer { cleanup() }
        let controller = GlowController(root: root)
        controller.currentRoute = { route }
        controller.update(identity: route.identity, route: route)
        let on = JournalSystemStatus(capabilities: ["glow"], sources_rev: nil)
        var gets = 0
        controller.transmit = { request, limit in
            #expect(request.httpMethod == "GET")
            #expect(request.url?.path == "/app/devices/ingest/glow/bundle")
            #expect(limit == 524288)
            gets += 1
            return .init(status: 200, body: Data("{}".utf8))
        }
        controller.syncPaused(true)
        controller.ingest(on, route: route)
        await controller.finishPass()
        #expect(gets == 0)
        controller.syncPaused(false)
        await controller.finishPass()
        #expect(gets == 1)
        #expect(controller.cache?.refreshed == nil)
        controller.wake()
        await controller.finishPass()
        #expect(gets == 2)
        controller.transmit = { [weak controller] _, _ in
            controller?.wipe()
            return .init(status: 404, body: Data())
        }
        controller.wake()
        await controller.finishPass()
        #expect(!controller.available && controller.cache == nil)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("bundle").path))
    }

    @Test func conflictSurvivesRestartAndDoesNotBlockOtherSends() async throws {
        defer { cleanup() }
        let held = try freeze()
        let next = try freeze()
        let controller = GlowController(root: root)
        controller.currentRoute = { route }
        controller.update(identity: route.identity, route: route)
        var conflicts = 0
        controller.transmit = { request, _ in
            guard let data = request.httpBody else { throw URLError(.notConnectedToInternet) }
            let record = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            let id = try #require(record["id"] as? String)
            if held.lastPathComponent == id + ".ready" {
                conflicts += 1
                return .init(status: 409, body: Data(#"{"reason_code":"glow_conflict"}"#.utf8))
            }
            var ack: [String: Any] = ["sha256": GlowFiles.digest(data), "id": id]
            ack["index"] = record["index"]
            return .init(status: 200, body: try JSONSerialization.data(withJSONObject: ack))
        }
        controller.ingest(.init(capabilities: ["glow"], sources_rev: nil), route: route)
        await controller.finishPass()
        controller.wake()
        await controller.finishPass()
        #expect(controller.conflict && controller.pending == 0 && conflicts == 1)
        #expect(!FileManager.default.fileExists(atPath: next.path))
        let cold = GlowController(root: root)
        cold.update(identity: route.identity, route: nil)
        #expect(cold.conflict && cold.pending == 0)
        cold.update(identity: "other", route: nil)
        #expect(!cold.conflict && cold.pending == 1)
    }

    @Test func newPairingReplaysFromZero() async throws {
        defer { cleanup() }
        let ready = try freeze()
        let id = ready.deletingPathExtension().lastPathComponent
        var paths = [String]()
        let send: GlowDelivery.Send = { request, _ in
            let url = try #require(request.url)
            paths.append(url.lastPathComponent)
            if url.lastPathComponent == "finish" { return .init(status: 409, body: Data(#"{"reason_code":"glow_ahead"}"#.utf8)) }
            let digest = GlowFiles.digest(try #require(request.httpBody))
            let body = try JSONSerialization.data(withJSONObject: ["id": id, "index": 0, "sha256": digest])
            return .init(status: 200, body: body)
        }
        for target in [route, SharedSourceRoute(identity: "other", port: 9876, incarnation: 4)] {
            let client = GlowDelivery(route: target, current: { true }, send: send)
            do { try await client.deliver(ready); Issue.record("unexpected receipt") } catch GlowError.invalidReceipt {}
        }
        #expect(paths == ["part", "finish", "part", "finish"])
        #expect(FileManager.default.fileExists(atPath: ready.path))
    }

    @Test func dailyAttemptAndReopening() async throws {
        defer { cleanup() }
        let now = Date()
        var cache = GlowCache(pairing: "one", refreshed: now)
        #expect(!cache.due(now.addingTimeInterval(86_399)))
        #expect(cache.due(now.addingTimeInterval(86_400)))
        #expect(throws: (any Error).self) { try cache.install(Data(#"{"v":1,"stars":"","garden":""}"#.utf8)) }
        #expect(throws: (any Error).self) { try cache.install(Data(#"{"v":1,"stars":"","garden":"","words":[]}"#.utf8)) }
        let controller = GlowController(root: root)
        controller.currentRoute = { route }
        controller.update(identity: "one", route: route)
        controller.syncPaused(true)
        controller.ingest(.init(capabilities: ["glow"], sources_rev: nil), route: route)
        #expect(controller.available)
        controller.ingest(.init(capabilities: nil, sources_rev: nil), route: route)
        #expect(controller.available)
        let reopened = GlowController(root: root)
        reopened.update(identity: "one", route: nil)
        #expect(reopened.available)
        controller.ingest(.init(capabilities: [], sources_rev: nil), route: route)
        #expect(!controller.available)
        reopened.update(identity: "two", route: nil)
        #expect(!reopened.available)
    }

    @Test func typingLayoutSizingAnchorUnflipAndNarrowClamps() {
        let stage = CGSize(width: 1280, height: 800)
        let font = NSFont.systemFont(ofSize: 22)
        let inset = NSSize(width: 8, height: 10)
        let linePad: CGFloat = 5
        // On 1280x800: edge = min(96, max(48, 800 * 0.16)) = 96, edgeInset = 100.
        let edgeInset = GlowTypingLayout.edgeInset(for: stage)
        #expect(edgeInset == 100)
        let maxW: CGFloat = 540

        // Empty text produces a compact centered 56 x 54 band instead of spanning the viewport.
        let emptyMeasured = GlowTypingLayout.measuredSize(
            text: "", font: font, maxWidth: maxW, containerInset: inset, lineFragmentPadding: linePad
        )
        #expect(emptyMeasured == .zero)
        let emptyZone = GlowTypingLayout.stageFrame(stageSize: stage, measuredSize: emptyMeasured, anchor: nil)
        #expect(emptyZone.width == 56)
        #expect(emptyZone.height == 54)
        #expect(abs(emptyZone.midX - 640) <= 1)
        #expect(abs(emptyZone.midY - 400) <= 4)

        // A phrase wider than 56pt includes container-inset + lineFragmentPadding slack so it does not wrap prematurely.
        let phrase = "quiet morning light"
        let rawBounds = (phrase as NSString).boundingRect(
            with: NSSize(width: maxW, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        let phraseMeasured = GlowTypingLayout.measuredSize(
            text: phrase, font: font, maxWidth: maxW, containerInset: inset, lineFragmentPadding: linePad
        )
        let phraseZone = GlowTypingLayout.stageFrame(stageSize: stage, measuredSize: phraseMeasured, anchor: nil)
        #expect(phraseZone.width >= ceil(rawBounds.width) + 2 * (inset.width + linePad))
        #expect(phraseZone.width < 540)
        #expect(phraseZone.height == 54)
        #expect(abs(phraseZone.midX - 640) <= 1)

        // Trailing newline adds an extra line height; shortening back to empty returns to 56 x 54.
        let trailingNewline = GlowTypingLayout.measuredSize(
            text: phrase + "\n", font: font, maxWidth: maxW, containerInset: inset, lineFragmentPadding: linePad
        )
        #expect(trailingNewline.height > phraseMeasured.height)
        let afterClear = GlowTypingLayout.stageFrame(
            stageSize: stage,
            measuredSize: GlowTypingLayout.measuredSize(
                text: "", font: font, maxWidth: maxW, containerInset: inset, lineFragmentPadding: linePad
            ),
            anchor: nil
        )
        #expect(afterClear.size == CGSize(width: 56, height: 54))

        // Long text caps width at 540pt and height at available interior height (800 - 200 = 600).
        let longText = Array(repeating: "quiet thoughts under a wide night sky", count: 60).joined(separator: " ")
        let longMeasured = GlowTypingLayout.measuredSize(
            text: longText, font: font, maxWidth: maxW, containerInset: inset, lineFragmentPadding: linePad
        )
        let longZone = GlowTypingLayout.stageFrame(stageSize: stage, measuredSize: longMeasured, anchor: nil)
        #expect(longZone.width > 400 && longZone.width <= 540)
        #expect(longZone.height == 600)
        let cappedZone = GlowTypingLayout.stageFrame(
            stageSize: stage, measuredSize: CGSize(width: 900, height: 1200), anchor: nil
        )
        #expect(cappedZone.width == 540)
        #expect(cappedZone.height == 600)

        // Edge-adjacent anchors clamp strictly against all four edgeInset boundaries (100..1180, 100..700).
        let topLeft = GlowTypingLayout.stageFrame(stageSize: stage, measuredSize: phraseMeasured, anchor: CGPoint(x: 0.02, y: 0.02))
        #expect(topLeft.minX == 100 && topLeft.minY == 100)
        let bottomRight = GlowTypingLayout.stageFrame(stageSize: stage, measuredSize: phraseMeasured, anchor: CGPoint(x: 0.98, y: 0.98))
        #expect(bottomRight.maxX == 1180 && bottomRight.maxY == 700)

        // Asymmetric click anchor converts cleanly to AppKit unflipped contentView coordinates.
        let anchor = CGPoint(x: 180.0 / 1280.0, y: 140.0 / 800.0)
        let anchoredZone = GlowTypingLayout.stageFrame(stageSize: stage, measuredSize: phraseMeasured, anchor: anchor)
        #expect(anchoredZone.minX >= 100 && anchoredZone.minY >= 100)
        #expect(anchoredZone.midX < 640 && anchoredZone.midY < 400)
        let unflipped = GlowTypingLayout.unflippedFrame(from: anchoredZone, containerHeight: 800)
        #expect(unflipped.minX == anchoredZone.minX)
        #expect(unflipped.minY == 800 - anchoredZone.maxY)
        #expect(unflipped.size == anchoredZone.size)

        // Zero, tight (120x120 -> edgeInset 52, interior 16x16), and sub-2*inset (80x80 -> limit 0) viewports never invert clamps.
        #expect(GlowTypingLayout.stageFrame(stageSize: .zero, measuredSize: phraseMeasured, anchor: nil) == .zero)
        let tight = CGSize(width: 120, height: 120)
        let tightZone = GlowTypingLayout.stageFrame(stageSize: tight, measuredSize: longMeasured, anchor: CGPoint(x: 0.1, y: 0.1))
        #expect(tightZone == CGRect(x: 52, y: 52, width: 16, height: 16))
        let tiny = CGSize(width: 80, height: 80)
        let tinyZone = GlowTypingLayout.stageFrame(stageSize: tiny, measuredSize: longMeasured, anchor: CGPoint(x: 0.1, y: 0.1))
        #expect(tinyZone == CGRect(x: 40, y: 40, width: 0, height: 0))
    }

    @Test func typingCaretValidationPreservesZeroWidthAndFallsBack() {
        let stage = CGRect(x: 0, y: 0, width: 1280, height: 800)
        let zone = CGRect(x: 600, y: 370, width: 80, height: 54)
        let fallback = CGPoint(x: zone.midX, y: zone.midY)

        // Valid collapsed caret from AppKit has width == 0 and positive height.
        let collapsed = CGRect(x: 625, y: 382, width: 0, height: 26)
        let resolved = GlowTypingLayout.resolvedCaret(from: collapsed, stageBounds: stage, fallbackZone: zone)
        #expect(resolved == CGPoint(x: 625, y: 395))

        // Invalid rects fall back cleanly to zone midpoint.
        #expect(GlowTypingLayout.resolvedCaret(from: .zero, stageBounds: stage, fallbackZone: zone) == fallback)
        #expect(GlowTypingLayout.resolvedCaret(from: CGRect(x: 625, y: 382, width: 0, height: 0), stageBounds: stage, fallbackZone: zone) == fallback)
        #expect(GlowTypingLayout.resolvedCaret(from: CGRect(x: CGFloat.nan, y: 382, width: 0, height: 26), stageBounds: stage, fallbackZone: zone) == fallback)
        #expect(GlowTypingLayout.resolvedCaret(from: CGRect(x: 1500, y: 382, width: 2, height: 26), stageBounds: stage, fallbackZone: zone) == fallback)
    }

    @Test func activationWaitsForDeferredFocusAndHandlesTimeoutAndCancellation() async throws {
        let center = NotificationCenter()

        // Already active: returns immediately without calling activate.
        var activateCount = 0
        let alreadyActive = GlowActivation(
            isActive: { true },
            activate: { activateCount += 1 },
            notifications: center,
            timeout: .milliseconds(200)
        )
        #expect(await alreadyActive.waitUntilActive())
        #expect(activateCount == 0)

        // Deferred activation: ignores spurious notifications while inactive, resumes once active.
        var isActive = false
        let deferred = GlowActivation(
            isActive: { isActive },
            activate: {
                activateCount += 1
                Task { @MainActor in
                    center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
                    try? await Task.sleep(for: .milliseconds(25))
                    isActive = true
                    center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
                }
            },
            notifications: center,
            timeout: .seconds(5)
        )
        #expect(await deferred.waitUntilActive())
        #expect(isActive)
        #expect(activateCount == 1)

        // Bounded timeout returns false cleanly when the app never becomes active.
        let timedOut = GlowActivation(
            isActive: { false },
            activate: { activateCount += 1 },
            notifications: center,
            timeout: .milliseconds(40)
        )
        #expect(await !timedOut.waitUntilActive())
        #expect(activateCount == 2)

        // Task cancellation unwinds immediately without waiting for timeout.
        var activateStartedContinuation: CheckedContinuation<Void, Never>?
        var activateStarted = false
        let cancelled = GlowActivation(
            isActive: { false },
            activate: {
                activateCount += 1
                activateStarted = true
                activateStartedContinuation?.resume()
                activateStartedContinuation = nil
            },
            notifications: center,
            timeout: .seconds(10)
        )
        let waitTask = Task { @MainActor in
            await cancelled.waitUntilActive()
        }
        if !activateStarted {
            await withCheckedContinuation { continuation in
                if activateStarted {
                    continuation.resume()
                } else {
                    activateStartedContinuation = continuation
                }
            }
        }
        let clock = ContinuousClock()
        let cancelStart = clock.now
        waitTask.cancel()
        #expect(await !waitTask.value)
        #expect(clock.now - cancelStart < .seconds(2))
        #expect(activateCount == 3)
    }

    @Test func reactivateAfterPromptRecoversDeferredFocusAfterPermissionSheet() async {
        let center = NotificationCenter()
        var isActive = true
        var reactivateCalls = 0
        let activation = GlowActivation(
            isActive: { isActive },
            activate: {
                reactivateCalls += 1
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(25))
                    isActive = true
                    center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
                }
            },
            notifications: center,
            timeout: .seconds(5)
        )
        let recovered = await GlowOpening.reactivateAfterPrompt(activation: activation) {
            isActive = false
            return true
        }
        #expect(recovered)
        #expect(isActive)
        #expect(reactivateCalls == 1)

        let lost = GlowActivation(
            isActive: { false },
            activate: {},
            notifications: center,
            timeout: .milliseconds(40)
        )
        let failed = await GlowOpening.reactivateAfterPrompt(activation: lost) { true }
        #expect(!failed)
    }

    @Test func captureOpeningPermitsIdleErrorAndGlowPauseOnlyWithoutOpenSegment() {
        #expect(GlowOpening.canOpenCapture(state: .idle, glowHeld: true, isAway: false, hasOpenSegment: false))
        #expect(GlowOpening.canOpenCapture(state: .error("no display"), glowHeld: true, isAway: false, hasOpenSegment: false))
        #expect(GlowOpening.canOpenCapture(state: .paused(reasons: [.glow]), glowHeld: true, isAway: false, hasOpenSegment: false))
        #expect(!GlowOpening.canOpenCapture(state: .recording, glowHeld: true, isAway: false, hasOpenSegment: false))
        #expect(!GlowOpening.canOpenCapture(state: .paused(reasons: [.user]), glowHeld: true, isAway: false, hasOpenSegment: false))
        #expect(!GlowOpening.canOpenCapture(state: .error("no display"), glowHeld: true, isAway: false, hasOpenSegment: true))
        #expect(!GlowOpening.canOpenCapture(state: .error("no display"), glowHeld: true, isAway: true, hasOpenSegment: false))
        #expect(!GlowOpening.canOpenCapture(state: .error("no display"), glowHeld: false, isAway: false, hasOpenSegment: false))
    }

    @Test func macReadersDoNotImplicitlyTouchSharedGlowLedgerByDefault() throws {
        defer { cleanup() }
        #expect(GlowRelease.enabled)
        #expect(FolderSourceMacReader().glowPrivacy == nil)
        #expect(ScreenshotMacReader().glowPrivacy == nil)

        let ledger = try #require(GlowPrivacy.makeDefault(file: root.appendingPathComponent("exclusions.json")))
        let resolver = HomeBaseURLResolver { .held }
        let folders = FolderSource.make(
            appSupportDirectory: root,
            resolver: resolver,
            ownerPaused: { false },
            paired: { false },
            syncPaused: { true },
            overlapContext: { .init() },
            glowPrivacy: ledger,
            runsLoop: false
        )
        let folderReader = try #require(folders.readerForTesting as? FolderSourceMacReader)
        let engineReader = try #require(folders.engineReaderForTesting as? FolderSourceMacReader)
        #expect(folderReader.glowPrivacy === ledger)
        #expect(engineReader.glowPrivacy === ledger)

        let screenshots = ScreenshotSource.make(
            appSupportDirectory: root,
            resolver: resolver,
            pauseFact: { .running },
            paired: { false },
            syncPaused: { true },
            glowPrivacy: ledger,
            runsLoop: false
        )
        let screenshotReader = try #require(screenshots.readerForTesting as? ScreenshotMacReader)
        #expect(screenshotReader.glowPrivacy === ledger)
    }
}
