// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import Observation

/// The screenshots source on this Mac. The engine decides; this runs the loop and
/// publishes the snapshot the shell draws.
@MainActor @Observable
final class ScreenshotSource {
    private(set) var snapshot = ScreenshotSnapshot.notSetUp

    private let engine: ScreenshotEngine
    internal var readerForTesting: any ScreenshotReading { engine.readerForTesting }
    private let pauseFact: @MainActor () -> ScreenshotPauseFact
    private let paired: @MainActor () -> Bool
    private let syncPaused: @MainActor () -> Bool
    private let serverURL: @Sendable () async -> String?
    private let runsLoop: Bool

    private let worker = FolderSyncWorker()
    private var shuttingDown = false

    init(
        engine: ScreenshotEngine,
        pauseFact: @escaping @MainActor () -> ScreenshotPauseFact,
        paired: @escaping @MainActor () -> Bool,
        syncPaused: @escaping @MainActor () -> Bool,
        serverURL: @escaping @Sendable () async -> String?,
        runsLoop: Bool = true
    ) {
        self.engine = engine
        self.pauseFact = pauseFact
        self.paired = paired
        self.syncPaused = syncPaused
        self.serverURL = serverURL
        self.runsLoop = runsLoop
    }

    static func make(
        appSupportDirectory: URL,
        journal: UploadClient = UploadClient(),
        resolver: HomeBaseURLResolver,
        pauseFact: @escaping @MainActor () -> ScreenshotPauseFact,
        paired: @escaping @MainActor () -> Bool,
        syncPaused: @escaping @MainActor () -> Bool,
        sourceTotals: SourceTotals? = nil,
        reportDelivery: @escaping @Sendable () async -> Void = {},
        glowPrivacy: GlowPrivacy?,
        runsLoop: Bool = true
    ) -> ScreenshotSource {
        ScreenshotSource(
            engine: ScreenshotEngine(
                directory: appSupportDirectory.appendingPathComponent("Solstone/screenshots", isDirectory: true),
                reader: ScreenshotMacReader(glowPrivacy: glowPrivacy),
                transport: ScreenshotLiveTransport(journal: journal),
                totals: sourceTotals,
                onDelivered: reportDelivery
            ),
            pauseFact: pauseFact,
            paired: paired,
            syncPaused: syncPaused,
            serverURL: {
                guard case .url(let url) = await resolver.resolve() else { return nil }
                return url
            },
            runsLoop: runsLoop
        )
    }

    func start() async {
        shuttingDown = false
        snapshot = await engine.snapshot(now: Date(), pause: pauseFact(), paired: paired())
        guard runsLoop, !shuttingDown else { return }
        worker.start { [weak self] in
            guard let self else { return nil }
            await self.refresh()
            return self.snapshot.busy ? .seconds(1) : .seconds(15)
        }
    }

    func shutdown() {
        shuttingDown = true
        worker.stop()
    }

    func nudge() {
        worker.wake()
    }

    func allow() async {
        snapshot = await engine.allow(now: Date(), pause: pauseFact(), paired: paired())
    }

    func choose(_ folder: ScreenshotFolder) async {
        snapshot = await engine.choose(folder, now: Date(), pause: pauseFact(), paired: paired())
    }

    func turnOff() async {
        await engine.turnOff()
        await refresh()
    }

    func turnBackOn() async {
        await engine.turnBackOn(now: Date())
        await refresh()
    }

    /// The tile's or the page's switch turned on.
    func turnOn() async {
        snapshot = await engine.turnOn(now: Date(), pause: pauseFact(), paired: paired())
        await refresh()
    }

    func select(span: ScreenshotSpan) async {
        await engine.select(span: span, now: Date())
        await refresh()
    }

    func confirm() async {
        await engine.confirm(now: Date())
        await refresh()
    }

    /// A new pairing. Saved before it returns; nothing goes until the owner confirms the count.
    func restartFirstSetup() async {
        await engine.restartFirstSetup(now: Date())
        snapshot = await engine.snapshot(now: Date(), pause: pauseFact(), paired: paired())
    }

    func retryCount() async {
        await refresh()
    }

    func retryUnreadable() async {
        await engine.retryUnreadable()
        await refresh()
    }

    private func canDeliver() -> Bool { !shuttingDown && !syncPaused() }

    private func refresh() async {
        let url = await serverURL()
        snapshot = await engine.tick(
            now: Date(), pause: pauseFact(),
            serverURL: url, paired: paired(), syncPaused: syncPaused(),
            isDeliveryAllowed: { [weak self] in await self?.canDeliver() == true }
        )
    }
}
