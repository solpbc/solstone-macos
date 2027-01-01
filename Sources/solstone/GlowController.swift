// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import Observation
import os

@Observable @MainActor
final class GlowController {
    struct Preferences: Codable {
        var scene: GlowScene?
        var sensitivity: Double?
        var micUID: String?
        var micName: String?
        var shortcut: PauseShortcutChord?
    }
    enum Field { case scene, sensitivity, microphone, shortcut }
    private(set) var preferences = Preferences()
    private(set) var preferencesUnavailable = false
    private(set) var failedField: Field?
    var scene: GlowScene { preferences.scene ?? .stars }
    var sensitivity: Double { preferences.sensitivity ?? 3.0 }
    var micUID: String { preferences.micUID ?? "" }
    var micName: String { preferences.micName ?? "" }

    @discardableResult
    func change(_ field: Field, _ update: (inout Preferences) -> Void) -> Bool {
        guard !preferencesUnavailable else { failedField = field; return false }
        var next = preferences
        update(&next)
        do {
            try GlowFiles.encode(next).write(to: root.appendingPathComponent("preferences"), options: .atomic)
            preferences = next
            failedField = nil
            return true
        } catch {
            failedField = field
            return false
        }
    }

    // Empty means the owner uses the system default. Nil blocks entry entirely.
    func microphoneForOpening() -> String? {
        guard !preferencesUnavailable else { failedOpen = true; return nil }
        failedOpen = false
        return micUID
    }

    var failedOpen = false
    var shortcut: PauseShortcutController?
    var needsGuide: Bool { cache?.guided != true }
    func acknowledge() -> Bool {
        guard var value = cache, available else { return false }
        value.guided = true
        do { try save(value); return true } catch { storageUnavailable(); return false }
    }

    private func updateShortcut() {
        guard available, bundle != nil else {
            if shortcut?.isCapturing == true { shortcut?.cancelCapture() }
            shortcut?.unregister()
            return
        }
        shortcut?.apply(chord: preferences.shortcut)
    }

    let root: URL
    private var cacheURL: URL { root.appendingPathComponent("bundle") }
    private(set) var cache: GlowCache?
    private var identity: String?
    private var route: SharedSourceRoute?
    private var online = false
    private var paused = false
    private var generation = UUID()
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var retry: Task<Void, Never>?
    private var again = false
    private var retryDelay = 60.0
    private(set) var storageFailure: String?
    var canRetry: Bool { online && !paused }
    private(set) var deliveryHeld = false
    private(set) var pending = 0
    private(set) var conflict = false
    private func recount() {
        do {
            let allReady = try entries().filter { $0.pathExtension == "ready" }
            if let identity {
                let conflicted = allReady.filter { GlowDelivery.conflicts($0, identity: identity) }
                conflict = !conflicted.isEmpty
                pending = allReady.count - conflicted.count
            } else {
                conflict = false
                pending = allReady.count
            }
        } catch { storageUnavailable() }
    }
    var currentRoute: () -> SharedSourceRoute? = { nil }
    var refresh: (SharedSourceRoute) async throws -> Void = { _ in }
    var transmit: GlowDelivery.Send?
    var transferActivity: TransferActivityTracker?
    var close: (() -> Void)?
    var available: Bool { identity != nil && identity == cache?.pairing && cache?.enabled == true }
    var bundle: GlowBundle? { available ? cache?.bundle : nil }

    init(root: URL = GlowFiles.root, defaults: UserDefaults = .standard) {
        self.root = root
        let url = root.appendingPathComponent("preferences")
        do {
            preferences = try JSONDecoder().decode(Preferences.self, from: Data(contentsOf: url))
        } catch CocoaError.fileReadNoSuchFile {
            // Carry legacy choices forward until the first successful atomic save.
            preferences.scene = defaults.string(forKey: "glow.scene").flatMap(GlowScene.init(rawValue:))
            preferences.sensitivity = defaults.object(forKey: "glow.sensitivity") as? Double
            preferences.micUID = defaults.string(forKey: "glow.mic")
            preferences.micName = defaults.string(forKey: "glow.name")
            preferences.shortcut = defaults.data(forKey: "glow.shortcut").flatMap {
                try? JSONDecoder().decode(PauseShortcutChord.self, from: $0)
            }
        } catch {
            // Never open the default microphone when the saved choice is unknown.
            preferencesUnavailable = true
        }
        if var saved = try? JSONDecoder().decode(GlowCache.self, from: Data(contentsOf: cacheURL)) {
            if let bundle = saved.bundle, (try? bundle.verified(.stars)) == nil {
                saved.bundle = nil
                saved.refreshed = nil
            }
            cache = saved
        }
        do {
            try GlowFiles.directory(root)
            recount()
            // Snapshot once, before accepting any new sessions.
            for file in try entries() {
                if file.pathExtension == "open" { freeze(file) }
                if file.pathExtension == "retired" { try? FileManager.default.removeItem(at: file) }
            }
        } catch { storageUnavailable() }
    }

    func storageUnavailable() {
        Logger.storage.error("Glow storage unavailable")
    }

    func saveFailed(_ error: Error) {
        let failure = error as NSError
        storageFailure = (failure.domain == NSCocoaErrorDomain && failure.code == NSFileWriteOutOfSpaceError) ||
            (failure.domain == NSPOSIXErrorDomain && failure.code == ENOSPC)
            ? MacStrings.macos_glow_state_savefailed_storagefull() : MacStrings.macos_glow_state_savefailed_generic()
        Logger.storage.error("Glow storage unavailable")
    }

    func startedInput() {
        failedOpen = false
        storageFailure = nil
    }

    private func entries() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
    }

    func freeze(_ file: URL) {
        Task { [weak self] in
            do {
                try await Task.detached(priority: .utility) { try GlowDraft.recover(file) }.value
                self?.recount()
                self?.wake()
            } catch {
                // After the atomic rename, only cleanup can have failed.
                if FileManager.default.fileExists(atPath: file.path) { self?.saveFailed(error) }
                else { self?.recount(); self?.wake() }
            }
        }
    }

    private func invalidate() {
        generation = UUID()
        online = false
        worker?.cancel()
        worker = nil
        retry?.cancel()
        retry = nil
        again = false
    }

    func wipe() {
        invalidate()
        close?()
        if shortcut?.isCapturing == true { shortcut?.cancelCapture() }
        shortcut?.unregister()
        identity = nil
        route = nil
        cache = nil
        recount()
        do { try FileManager.default.removeItem(at: cacheURL) }
        catch CocoaError.fileNoSuchFile {}
        catch { storageUnavailable() }
    }

    func update(identity next: String?, route newRoute: SharedSourceRoute?) {
        guard identity != next || route != newRoute else { return }
        invalidate()
        if next != identity { close?(); retryDelay = 60 }
        if let next, cache?.pairing != next {
            wipe()
            cache = GlowCache(pairing: next)
        }
        identity = next
        recount()
        route = newRoute
        updateShortcut()
    }

    private func save(_ value: GlowCache) throws {
        try GlowFiles.encode(value).write(to: cacheURL, options: .atomic)
        cache = value
        updateShortcut()
    }

    func ingest(_ status: JournalSystemStatus, route source: SharedSourceRoute) {
        guard route == source, currentRoute() == source, var value = cache, identity == source.identity else { return }
        guard let capabilities = status.capabilities else { invalidate(); return }
        let enabled = capabilities.contains("glow")
        if !enabled {
            invalidate()
            close?()
            // Keep successful refresh timestamps across temporary feature
            // changes. Unlink and pairing changes remove the cache entirely.
        }
        if enabled != value.enabled {
            value.enabled = enabled
            do { try save(value) }
            catch {
                if !enabled { cache = value; try? FileManager.default.removeItem(at: cacheURL) }
                storageUnavailable()
                return
            }
        }
        if !online && enabled { online = true; wake() }
    }

    func syncPaused(_ value: Bool) {
        paused = value
        if paused {
            let confirmed = online
            invalidate()
            online = confirmed
        } else { wake() }
    }

    func wake() {
        guard online, !paused, let route, currentRoute() == route else { return }
        guard worker == nil else { again = true; return }
        retry?.cancel()
        let token = generation
        worker = Task { [weak self] in
            guard let self, token == generation else { return }
            await drain(route, token)
            guard token == generation else { return }
            worker = nil
            if again { again = false; wake(); return }
            let delay = deliveryHeld ? retryDelay : max(1, (cache?.refreshed?.timeIntervalSinceNow ?? 0) + 86_400)
            retryDelay = deliveryHeld ? min(retryDelay * 2, 3600) : 60
            retry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard let self, token == self.generation else { return }
                if self.online { self.wake() }
                else { try? await self.refresh(route) }
            }
        }
    }

    #if DEBUG || SOLSTONE_TEST_SUPPORT
    func finishPass() async { await worker?.value }
    #endif

    private func drain(_ route: SharedSourceRoute, _ token: UUID) async {
        var client = GlowDelivery(route: route, current: { [weak self] in
            guard let self else { return false }
            return token == self.generation && self.currentRoute() == route && self.online && !self.paused
        }, transferActivity: transferActivity)
        if let transmit { client.send = transmit }
        deliveryHeld = false
        do {
            if var value = cache, value.due(Date()) {
                do {
                    let bytes = try await client.bundle()
                    try value.install(bytes)
                    value.guided = cache?.guided == true
                    value.refreshed = Date()
                    try save(value)
                } catch GlowError.unavailable { throw GlowError.unavailable }
                catch { if !client.current() { return }; deliveryHeld = true }
            }
            for file in try entries() where file.pathExtension == "ready" {
                do { try await client.deliver(file); recount() }
                catch GlowError.conflict { conflict = true; recount() }
                catch GlowError.unavailable { throw GlowError.unavailable }
                catch {
                    guard client.current() else { return }
                    deliveryHeld = true
                }
            }
        } catch GlowError.unavailable {
            guard client.current() else { return }
            online = false
            deliveryHeld = true
            // A positive status may wake us again. Back off first.
        } catch { storageUnavailable(); deliveryHeld = true }
    }
}
