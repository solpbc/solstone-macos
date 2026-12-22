// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import Foundation
import Observation
import os

@MainActor @Observable
final class DesktopActivitySource {
    private(set) var enabled = false
    private(set) var paused = true
    private(set) var failed = false
    private(set) var titleUnavailable = false
    private(set) var urlUnavailable = false
    private var settings = DesktopActivitySettings(AppConfig())
    private let store: DesktopActivityStore
    private let eligibility: @MainActor () -> Bool
    private let locked: @MainActor () -> Bool
    private let captureOpen: @MainActor () -> Bool
    private let foreground: @MainActor () -> DesktopActivityApp?
    private let reader: @Sendable (DesktopActivityApp, DesktopActivitySettings, DesktopActivityReadPermit, ChromiumActivitySnapshot) -> DesktopActivityObservation
    private let now: @MainActor () -> Date
    private let onSealed: @MainActor () -> Void
    private let chromiumSnapshot: @MainActor () -> ChromiumActivitySnapshot
    /// Waits, bounded, for the website sampler's first reading after it starts, so a browser's
    /// address read right after unlock or resume has a fresh reading to stand on.
    private let siteReading: @MainActor () async -> Void
    /// Told whether activity is collecting, the one time it reads browsers for the website rule.
    private let onCollectingChanged: @MainActor (Bool) -> Void
    private var collecting = false
    private var generation: UInt64 = 0
    private var notifiedPublication = 0
    private var worker: Task<Void, Never>?
    private var started = false
    private var readPermit: DesktopActivityReadPermit?
    @ObservationIgnored private let notificationCenter: NotificationCenter
    @ObservationIgnored private let readerQueue = DispatchQueue(
        label: "app.solstone.observer.desktop-activity-reader",
        qos: .utility
    )
    @ObservationIgnored nonisolated(unsafe) private var timer: Timer?
    @ObservationIgnored nonisolated(unsafe) private var activation: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var registeredCenter: NotificationCenter?

    var statusText: String {
        if failed { return MacStrings.macos_desktopactivitysource_activitycouldntbesavedcheckfreespaceonthismac() }
        return !enabled ? MacStrings.macos_desktopactivitysource_activityisoff() : (paused ? MacStrings.macos_desktopactivitysource_activityispaused() : MacStrings.macos_desktopactivitysource_activityison())
    }

    init(storage: StorageManager,
         eligibility: @escaping @MainActor () -> Bool,
         locked: @escaping @MainActor () -> Bool,
         captureOpen: @escaping @MainActor () -> Bool = { false },
         foreground: @escaping @MainActor () -> DesktopActivityApp? = DesktopActivityApp.frontmost,
         chromiumSnapshot: @escaping @MainActor () -> ChromiumActivitySnapshot = { ChromiumActivitySnapshot() },
         reader: @escaping @Sendable (DesktopActivityApp, DesktopActivitySettings, DesktopActivityReadPermit, ChromiumActivitySnapshot) -> DesktopActivityObservation = { DesktopActivityReader(permit: $2).read(app: $0, settings: $1, snapshot: $3) },
         now: @escaping @MainActor () -> Date = Date.init,
         onSealed: @escaping @MainActor () -> Void = {},
         siteReading: @escaping @MainActor () async -> Void = {},
         onCollectingChanged: @escaping @MainActor (Bool) -> Void = { _ in },
         notificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        store = DesktopActivityStore(storage: storage)
        self.eligibility = eligibility; self.locked = locked; self.captureOpen = captureOpen; self.foreground = foreground
        self.chromiumSnapshot = chromiumSnapshot
        self.reader = reader; self.now = now; self.onSealed = onSealed
        self.siteReading = siteReading; self.onCollectingChanged = onCollectingChanged
        self.notificationCenter = notificationCenter
    }

    private func updateCollecting() {
        let next = started && enabled && !paused && !failed
        guard next != collecting else { return }
        collecting = next
        onCollectingChanged(next)
    }

    convenience init(storage: StorageManager,
         eligibility: @escaping @MainActor () -> Bool,
         locked: @escaping @MainActor () -> Bool,
         captureOpen: @escaping @MainActor () -> Bool = { false },
         foreground: @escaping @MainActor () -> DesktopActivityApp? = DesktopActivityApp.frontmost,
         chromiumSnapshot: @escaping @MainActor () -> ChromiumActivitySnapshot = { ChromiumActivitySnapshot() },
         reader: @escaping @Sendable (DesktopActivityApp, DesktopActivitySettings, DesktopActivityReadPermit) -> DesktopActivityObservation,
         now: @escaping @MainActor () -> Date = Date.init,
         onSealed: @escaping @MainActor () -> Void = {}) {
        self.init(
            storage: storage,
            eligibility: eligibility,
            locked: locked,
            captureOpen: captureOpen,
            foreground: foreground,
            chromiumSnapshot: chromiumSnapshot,
            reader: { app, settings, permit, _ in reader(app, settings, permit) },
            now: now,
            onSealed: onSealed
        )
    }

    func start(config: AppConfig) {
        do { try store.recover(); notifyPublication() } catch { fail() }
        started = true
        configure(config)
        updateCollecting()
        updateTimer()
    }

    /// The sampling timer and app-activation observer run only while activity is on;
    /// with activity off every tick or app switch would do nothing.
    private func updateTimer() {
        guard started, enabled else {
            timer?.invalidate()
            timer = nil
            if let activation {
                (registeredCenter ?? notificationCenter).removeObserver(activation)
                self.activation = nil
                self.registeredCenter = nil
            }
            return
        }
        if activation == nil {
            registeredCenter = notificationCenter
            activation = notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.invalidate(); self?.sample() }
            }
        }
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sample() }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    var isSampling: Bool { timer != nil }

    deinit {
        timer?.invalidate()
        if let activation { (registeredCenter ?? NSWorkspace.shared.notificationCenter).removeObserver(activation) }
    }

    func configure(_ config: AppConfig) {
        let next = DesktopActivitySettings(config)
        guard next != settings || enabled != next.enabled else { return }
        invalidate()
        settings = next; enabled = next.enabled
        updateTimer()
        // A new explicit setting action can retry failed storage, preserving its old checkpoint.
        if failed {
            do { try store.recover(); failed = false; notifyPublication() } catch { fail(); return }
        }
        updateCollecting()
        sample()
    }

    /// Explicit owner retry when activity storage failed.
    func retryFromFailure() {
        guard enabled, failed else { return }
        do {
            try store.recover()
            failed = false
            notifyPublication()
        } catch {
            fail()
            return
        }
        updateTimer()
        updateCollecting()
        sample()
    }

    /// Called synchronously at owner and lifecycle boundaries, before asynchronous media teardown.
    func invalidate() {
        generation &+= 1
        readPermit?.revoke()
        worker?.cancel()
        // A cancelled detached read is still bounded; do not start a second one until it returns.
        do {
            if failed { try store.seal() } else { try store.end(at: milliseconds, captureOpen: captureOpen()) }
            notifyPublication()
        } catch { fail() }
        let nextPaused = !eligibility()
        if paused != nextPaused { paused = nextPaused }
        updateCollecting()
    }

    /// Called as a capture segment's capture ends, before it is finished: its activity goes in it.
    func placeInCaptureSegment(_ directory: URL) {
        guard !failed else { return }
        do { try store.place(into: directory, at: milliseconds) } catch { fail() }
    }

    func stop() {
        invalidate()
        started = false
        updateCollecting()
        timer?.invalidate(); timer = nil
        if let activation {
            (registeredCenter ?? notificationCenter).removeObserver(activation)
            self.activation = nil
            self.registeredCenter = nil
        }
    }

    private var milliseconds: Int64 { Int64((now().timeIntervalSince1970 * 1000).rounded()) }

    @discardableResult func sample() -> Task<Void, Never>? {
        let nextPaused = !eligibility()
        if paused != nextPaused { paused = nextPaused }
        updateCollecting()
        guard enabled, !failed else { return nil }
        if paused {
            // Lock is a lifecycle observation, with no foreground facts. Owner pause wins.
            if locked() {
                do { try store.observe([DesktopActivityRow(kind: "activity", method: "nsworkspace", state: "locked")], at: milliseconds, captureOpen: captureOpen()) }
                catch { fail() }
            }
            return nil
        }
        guard worker == nil else { return worker }
        guard let app = foreground(), !settings.excludes(app) else {
            do { try store.end(at: milliseconds, captureOpen: captureOpen()); notifyPublication() } catch { fail() }
            return nil
        }
        let revision = generation, selected = settings, read = reader
        let permit = DesktopActivityReadPermit()
        readPermit = permit
        let wait = siteReading, takeSnapshot = chromiumSnapshot
        let queue = readerQueue
        worker = Task { [weak self] in
            await wait()
            let snapshot = takeSnapshot()
            let result: DesktopActivityObservation = await withCheckedContinuation { continuation in
                queue.async {
                    continuation.resume(returning: read(app, selected, permit, snapshot))
                }
            }
            guard let self else { return }
            self.worker = nil
            guard revision == self.generation, self.enabled, !self.failed,
                  self.eligibility(), self.foreground() == app, self.settings == selected else { return }
            if let windowID = result.windowID,
               DesktopActivityReader.frontWindowID(pid: app.pid) != windowID { return }
            do {
                try self.store.observe(result.rows, at: self.milliseconds, captureOpen: self.captureOpen())
                if self.titleUnavailable != result.titleUnavailable {
                    self.titleUnavailable = result.titleUnavailable
                }
                if self.urlUnavailable != result.urlUnavailable {
                    self.urlUnavailable = result.urlUnavailable
                }
                self.notifyPublication()
            } catch { self.fail() }
        }
        return worker
    }

    private func notifyPublication() {
        if store.publicationCount != notifiedPublication {
            notifiedPublication = store.publicationCount
            onSealed()
        }
    }

    private func fail() {
        failed = true
        updateCollecting()
        readPermit?.revoke()
        generation &+= 1
        Logger.storage.error("Desktop activity storage is unavailable")
    }
}
