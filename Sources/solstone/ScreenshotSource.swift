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
        await publish()
        guard runsLoop, !shuttingDown else { return }
        worker.start { [weak self] () -> FolderSyncSchedule in
            guard let self else { return .stop }
            if self.snapshot.isRetryOwed {
                await self.engine.saveWhatIsOwed()
                await self.publish()
            }
            await self.refresh()
            return self.nextSchedule()
        }
    }

    /// The app is quitting. A choice already made is ahead of the last save here.
    func shutdown() async {
        shuttingDown = true
        worker.stop()
        await engine.look.quit { [engine] in await engine.saveWhatIsOwed() }
    }

    func nudge() {
        worker.wake()
    }

    internal var workerLastScheduleForTesting: FolderSyncSchedule? { worker.lastScheduleForTesting }
    internal var workerTurnCountForTesting: Int { worker.turnCountForTesting }

    func allow() async {
        applySnapshot(await engine.allow(now: Date(), pause: pauseFact(), paired: paired()))
        worker.wake()
    }

    func choose(_ folder: ScreenshotFolder) async {
        applySnapshot(await engine.choose(folder, now: Date(), pause: pauseFact(), paired: paired()))
        worker.wake()
    }

    func turnOff() async {
        await engine.look.choose { await engine.turnOff() }
        await publish()
        await refresh()
        worker.wake()
    }

    func turnBackOn() async {
        await engine.turnBackOn(now: Date())
        await refresh()
        worker.wake()
    }

    /// The tile's or the page's switch turned on.
    func turnOn() async {
        applySnapshot(await engine.turnOn(now: Date(), pause: pauseFact(), paired: paired()))
        await refresh()
        worker.wake()
    }

    func select(span: ScreenshotSpan) async {
        await engine.select(span: span, now: Date())
        await refresh()
        worker.wake()
    }

    func confirm() async {
        await engine.confirm(now: Date())
        await refresh()
        worker.wake()
    }

    /// A new pairing. Saved before it returns; nothing goes until the owner confirms the count.
    func restartFirstSetup() async {
        await engine.restartFirstSetup(now: Date())
        await publish()
        worker.wake()
    }

    func retryCount() async {
        await refresh()
        worker.wake()
    }

    func retryUnreadable() async {
        await engine.retryUnreadable()
        await refresh()
        worker.wake()
    }

    /// Shows what the engine has, without a look.
    private func publish() async {
        applySnapshot(await engine.snapshot(now: Date(), pause: pauseFact(), paired: paired()))
    }

    private func applySnapshot(_ next: ScreenshotSnapshot) {
        if snapshot != next {
            snapshot = next
        }
    }

    private func nextSchedule() -> FolderSyncSchedule {
        if snapshot.busy {
            return .after(.seconds(1))
        }
        if !snapshot.switchOn
            && !snapshot.busy
            && snapshot.waiting == 0
            && !snapshot.showChooser
            && !snapshot.isRetryOwed
            && snapshot.action != .openScreenshotSettings {
            return .park
        }
        return .after(.seconds(15))
    }

    private func canDeliver() -> Bool { !shuttingDown && !syncPaused() }

    private func refresh() async {
        let needsServer: Bool
        if paired() && !syncPaused() {
            needsServer = await engine.needsServerURL()
        } else {
            needsServer = false
        }
        let url = needsServer ? await serverURL() : nil
        applySnapshot(await engine.tick(
            now: Date(), pause: pauseFact(),
            serverURL: url, paired: paired(), syncPaused: syncPaused(),
            isDeliveryAllowed: { [weak self] in await self?.canDeliver() == true }
        ))
    }
}
