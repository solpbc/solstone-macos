// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import Combine
import Observation
import SolstoneSPL
import WebKit

/// One live document per app. Closing the scene detaches the view, while the
/// page keeps its form controls and scroll position entirely in memory.
@MainActor @Observable
final class JournalPageKeeper {
    private(set) var waiting = false
    private(set) var unverified = false
    /// Whether the document on screen knows about its window, so it runs to the top edge. Nil until
    /// there is one.
    private(set) var fillsWindow: Bool?
    /// An older page's ground, for the strip above it.
    private(set) var ground: NSColor?
    private var menu: (revision: String?, views: [JournalMenuView]) = (nil, [])
    @ObservationIgnored private var askedView: Int?
    @ObservationIgnored private var groundWatch: Task<Void, Never>?
    @ObservationIgnored private var screenObservers = Set<AnyCancellable>()
    @ObservationIgnored private var pressure: DispatchSourceMemoryPressure?
    @ObservationIgnored private var away = false
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var lost: (revision: String, store: UUID?, destination: JournalWindowDestination)?
    @ObservationIgnored private var recoveryAttempted = false
    @ObservationIgnored private var deadline: Task<Void, Never>?
    @ObservationIgnored private var rechecked = false
    @ObservationIgnored private var revision: String?
    @ObservationIgnored private var storeID: UUID?
    @ObservationIgnored private var valid: () -> Bool = { false }
    @ObservationIgnored private var live: () -> Bool = { false }
    @ObservationIgnored private(set) var session: JournalWindowSession?
    @ObservationIgnored private(set) var view: WKWebView?
    @ObservationIgnored private(set) var coordinator: JournalWebView.Coordinator?
    private var host: JournalImportHost? { coordinator?.importHost }

    func retained(for intent: JournalOpenIntent?, store: UUID?, revision: String?) -> JournalWindowSession? {
        guard closed, intent?.destination == .root, intent?.sameMacHeldSocialJoin == nil,
              storeID == store, self.revision == revision, valid() else { return nil }
        return session
    }

    func mount(_ web: WKWebView, coordinator: JournalWebView.Coordinator,
               session: JournalWindowSession, store: UUID?, revision: String?,
               valid: @escaping () -> Bool, live: @escaping () -> Bool) {
        retire()
        self.coordinator = coordinator
        self.view = web
        self.session = session
        self.storeID = store
        self.revision = revision
        self.valid = valid
        self.live = live
        coordinator.keeper = self
        guard let host else { return }
        host.continuity.onChange = { [weak host] in host?.publishContinuity() }
        host.continuity.onSettled = { [weak self] state, sequence in self?.settled(state, sequence) }
        host.continuity.onWake = { [weak self] reason in
            await self?.wake(reason) ?? .init(accepted: false, restored: false)
        }
        if pressure == nil {
            // The scene's lock lifecycle is detached while the window is closed.
            let workspace = NSWorkspace.shared.notificationCenter
            for publisher in [
                workspace.publisher(for: NSWorkspace.willSleepNotification),
                workspace.publisher(for: NSWorkspace.sessionDidResignActiveNotification),
                DistributedNotificationCenter.default().publisher(for: .init("com.apple.screenIsLocked"))
            ] {
                publisher.receive(on: DispatchQueue.main).sink { [weak self] _ in
                    if self?.closed == true { self?.host?.screenLocked() }
                }.store(in: &screenObservers)
            }
            let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.discardIfClosed() }
            }
            source.activate()
            pressure = source
        }
    }

    func recoveredIntent(_ intent: JournalOpenIntent, store: UUID?, revision: String?) -> JournalOpenIntent {
        defer { lost = nil }
        guard let lost, lost.revision == revision, lost.store == store,
              intent.destination == .root, intent.sameMacHeldSocialJoin == nil else { return intent }
        return JournalOpenIntent(id: intent.id, destination: lost.destination)
    }

    // MARK: - the window around the page

    /// `fillsWindow` is what the document's response said, or nil for one WebKit had kept.
    func committed(fillsWindow: Bool?) {
        guard let fillsWindow else {
            host?.documentReturned(knowsWindow: self.fillsWindow == true)
            return
        }
        self.fillsWindow = fillsWindow
        ground = nil
        groundWatch?.cancel()
        guard !fillsWindow else { return }
        askedView = nil
        menu = (nil, [])
    }

    func views(revision: String?) -> [JournalMenuView] {
        menu.revision == revision ? menu.views : []
    }

    func took(menu views: [JournalMenuView]) {
        menu = (revision, views)
        openAskedView()
    }

    /// Only the last number counts. It waits for a page that can take it, and that page waits
    /// for its own lock. An older page never can.
    func ask(for number: Int) {
        guard fillsWindow != false else { return }
        askedView = number
        openAskedView()
    }

    private func openAskedView() {
        guard let number = askedView, !closed, !away, let host, host.pageTakesViews else { return }
        askedView = nil
        host.openView(number)
    }

    func publishRoom() { host?.publishRoom() }

    /// An older page paints its ground just after it loads, and changes it by the hour. The strip
    /// above it follows while that page is on screen.
    func followGround() { readGround(soon: 5) }

    private func readGround(soon: Int) {
        guard fillsWindow == false, !closed, !away, let view else { return }
        view.callAsyncJavaScript(
            "return getComputedStyle(document.getElementById('sunarc') || document.body).backgroundColor",
            arguments: [:], in: nil, in: .page
        ) { [weak self, weak view] result in
            guard let self, let view, self.view === view, self.fillsWindow == false else { return }
            if case .success(let value) = result, let color = value as? String, color.hasPrefix("rgb(") {
                let parts = color.dropFirst(4).split { !"0123456789.".contains($0) }.compactMap { Double($0) }
                if parts.count == 3 {
                    self.ground = NSColor(srgbRed: parts[0] / 255, green: parts[1] / 255, blue: parts[2] / 255, alpha: 1)
                }
            }
            // One read waits at a time, also when two were asked for.
            self.groundWatch?.cancel()
            self.groundWatch = Task { [weak self] in
                try? await Task.sleep(for: .seconds(soon > 0 ? 1 : 60))
                if !Task.isCancelled { self?.readGround(soon: max(0, soon - 1)) }
            }
        }
    }

    /// Covering took the keys away from the page. Without them Escape would skip it.
    func takeKeysBack() {
        guard !waiting, !closed, host?.dashboardLock?.overlayShown != true, let view, !view.isHidden,
              let window = view.window, window.firstResponder === window else { return }
        window.makeFirstResponder(view)
    }

    /// The owner put the window away, which also ends a number still waiting.
    func putAway() {
        askedView = nil
        hide()
    }

    func discardIfClosed() {
        if closed { retire() }
    }

    func retire() {
        lost = nil
        recoveryAttempted = false
        closed = false
        away = false
        deadline?.cancel()
        waiting = false
        unverified = false
        fillsWindow = nil
        groundWatch?.cancel()
        if let view, let coordinator {
            view.isHidden = true
            host?.continuity.show(as: .retired)
            coordinator.keeper = nil
            JournalWebView.destroy(view, coordinator: coordinator)
        }
        coordinator = nil
        session = nil
        view = nil
        valid = { false }
        live = { false }
    }

    func close() {
        askedView = nil
        guard let view, let session, host?.continuity.isTakingPart == true,
              session.state == .loaded || session.state == .linkDown,
              !view.isLoading, revision != nil, valid(), session.mayUsePage else {
            retire()
            return
        }
        closed = true
        hide()
        AppState.shared?.notices.detachWebView(view)
    }

    func hide() {
        guard let view, let host, host.continuity.isTakingPart else { return }
        deadline?.cancel()
        groundWatch?.cancel()
        away = true
        rechecked = false
        waiting = true
        unverified = false
        host.returnCovered = true
        view.alphaValue = 0
        _ = JournalWebView.applyCoverState(true, to: view)
        view.setAllMediaPlaybackSuspended(true, completionHandler: nil)
        host.continuity.show(as: .hidden)
    }

    // A hidden window can be opened by a click. Once it is returning,
    // defer further routing until the current page has checked its lock.
    var checkingReturn: Bool { waiting && !away && !closed }

    func remount() {
        closed = false
        if let view { AppState.shared?.notices.attachWebView(view) }
    }

    func resume() {
        guard !closed, away, let view, let host, valid(), host.dashboardLock?.covered == false else { return }
        away = false
        _ = JournalWebView.applyCoverState(false, to: view)
        // The opaque native cover stays above the view. A transparent
        // WKWebView is treated as backgrounded and cannot paint its PIN.
        view.alphaValue = 1
        host.continuity.show(as: .visible)
        host.publishDashboardState()
        armRetry()
        followGround()
        openAskedView()
    }

    // The deadline belongs to the showing. A connection change or a second
    // policy check can advance the sequence without answering this showing.
    private func armRetry() {
        deadline?.cancel()
        deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.offerRetry()
        }
    }

    private func offerRetry() {
        guard waiting, !closed, !away else { return }
        unverified = true
    }

    func retry() {
        guard waiting, !closed, !away, valid() else { return }
        unverified = false
        rechecked = false
        armRetry()
        host?.continuity.show(as: .visible)
        Task { [weak self] in await self?.session?.wake() }
    }

    func update() {
        guard let session, let host else { return }
        host.continuity.note(availability: session.state == .linkDown ? .unavailable : live() ? .available : .unknown)
    }

    private func settled(_ state: JournalContinuity.Settled, _ sequence: Int) {
        guard waiting, !away, !closed, let view, let host, let doc = host.continuity.documentID else { return }
        guard state != .unverified else { unverified = true; return }
        // Require a painted frame for this document and this showing. Neither
        // the device overlay's timeout nor a stale PIN acknowledgement suffices.
        Task { @MainActor [weak self, weak view, weak host] in
            guard let view, let host else { return }
            // A snapshot taken as soon as the page changes its DOM can still
            // precede the compositor's lock frame. First cross a browser paint,
            // then wait for WebKit to draw through the native view.
            let painted = try? await view.callAsyncJavaScript("""
                const frame = () => new Promise(resolve => requestAnimationFrame(resolve));
                await frame();
                await frame();
                return window.solstoneDashboardDocument === doc;
                """, arguments: ["doc": doc], in: nil, contentWorld: .page)
            guard painted as? Bool == true, let self, self.view === view, self.waiting,
                  host.continuity.sequence == sequence else { return }
            let corner = WKSnapshotConfiguration()
            corner.rect = CGRect(x: 0, y: 0, width: 1, height: 1)
            corner.afterScreenUpdates = true
            let drawn = (try? await view.takeSnapshot(configuration: corner)) != nil
            let ready = try? await view.callAsyncJavaScript("""
                return window.solstoneDashboardDocument === doc &&
                       window.solDashboardLock?.covered === locked;
                """, arguments: ["doc": doc, "locked": state == .locked], in: nil, contentWorld: .page)
            guard self.view === view, self.waiting, !self.away, !self.closed,
                  host.continuity.sequence == sequence, host.continuity.documentID == doc,
                  host.continuity.visibility == .visible, host.dashboardLock?.covered == false,
                  self.valid(), self.session?.mayUsePage == true else { return }
            guard drawn, ready as? Bool == true, host.dashboardDocument == doc else {
                // Device admission and the policy response can pass each other.
                // Ask the current document once more for a matching frame.
                if !self.rechecked {
                    self.rechecked = true
                    host.continuity.show(as: .visible)
                    return
                }
                self.unverified = true
                return
            }
            if state != .locked { host.dashboardLock?.pageRevealed() }
            self.deadline?.cancel()
            self.waiting = false
            self.unverified = false
            host.returnCovered = false
            view.alphaValue = 1
            view.setAllMediaPlaybackSuspended(false, completionHandler: nil)
            self.takeKeysBack()
            AppState.shared?.notices.refreshWindowVisibility()
        }
    }

    private func wake(_ reason: JournalContinuity.WakeReason) async -> JournalContinuity.WakeAnswer {
        let declined = JournalContinuity.WakeAnswer(accepted: false, restored: false)
        guard let view, let session, let host, let doc = host.continuity.documentID,
              !closed, !away, valid(), session.mayUsePage else { return declined }
        if reason == .blocked {
            guard !waiting, host.dashboardLock?.overlayShown == false else { return declined }
            await session.wake()
            return .init(accepted: true, restored: false)
        }
        guard live(), let cookie = LoopbackCapability.process.httpCookie() else { return declined }
        let store = view.configuration.websiteDataStore.httpCookieStore
        await store.setCookie(cookie)
        let cookies = await store.allCookies()
        guard self.view === view, !closed, !away, valid(), live(), session.mayUsePage,
              host.continuity.documentID == doc, cookies.contains(where: {
                  $0.name == cookie.name && $0.domain == cookie.domain && $0.path == cookie.path && $0.value == cookie.value
              }) else { return declined }
        return .init(accepted: true, restored: true)
    }

    func finished() { recoveryAttempted = false }

    func processEnded() {
        guard let session, valid(), session.mayUsePage else { return }
        if closed {
            let destination = session.destination
            let identity = revision
            retire()
            if let identity, destination.path.hasPrefix("/app/"), SocialJoinLink.spaceRef(from: destination) == nil {
                lost = (identity, storeID, destination)
            }
            return
        }
        guard session.state == .error, !recoveryAttempted else { return }
        recoveryAttempted = true
        let generation = session.generation
        Task { [weak self, weak session] in
            guard let self, let session, self.session === session, !self.closed,
                  session.generation == generation, session.state == .error else { return }
            await session.retry()
        }
    }

    func keeps(_ web: WKWebView) -> Bool { closed && view === web }
}
