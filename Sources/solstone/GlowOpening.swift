// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import AVFoundation

@MainActor
struct GlowActivation {
    var isActive: @MainActor @Sendable () -> Bool = { NSApp.isActive }
    var activate: @MainActor @Sendable () -> Void = { NSApp.activate(ignoringOtherApps: true) }
    var notifications: NotificationCenter = .default
    var timeout: Duration = .seconds(2)

    @MainActor
    private final class Gate {
        let center: NotificationCenter
        var resumed = false
        var observer: NSObjectProtocol?
        var timer: Task<Void, Never>?
        var continuation: CheckedContinuation<Bool, Never>?

        init(center: NotificationCenter) {
            self.center = center
        }

        func finish(_ active: Bool) {
            guard !resumed else { return }
            resumed = true
            if let observer { center.removeObserver(observer) }
            observer = nil
            timer?.cancel()
            timer = nil
            let cont = continuation
            continuation = nil
            cont?.resume(returning: active)
        }
    }

    func waitUntilActive() async -> Bool {
        if Task.isCancelled { return false }
        if isActive() { return true }
        let gate = Gate(center: notifications)
        let checkActive = isActive
        let triggerActivate = activate
        let limit = timeout
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if gate.resumed || Task.isCancelled {
                    gate.resumed = true
                    continuation.resume(returning: false)
                    return
                }
                gate.continuation = continuation
                gate.observer = gate.center.addObserver(
                    forName: NSApplication.didBecomeActiveNotification,
                    object: nil,
                    queue: .main
                ) { _ in
                    MainActor.assumeIsolated {
                        if checkActive() { gate.finish(true) }
                    }
                }
                triggerActivate()
                if gate.resumed || checkActive() {
                    gate.finish(true)
                    return
                }
                gate.timer = Task { @MainActor in
                    do { try await Task.sleep(for: limit) } catch { return }
                    gate.finish(checkActive())
                }
            }
        } onCancel: {
            Task { @MainActor in gate.finish(false) }
        }
    }
}

// One opening owns one hold, one isolated host, and (only while visible)
// one native input. No teardown waits on WebKit, packaging or the network.
@MainActor
final class GlowOpening: NSObject, NSWindowDelegate, NSTextViewDelegate {
    private weak var app: AppState?
    private let controller: GlowController
    private let privacy: GlowPrivacy
    private let window: GlowWindow
    private let stage: GlowStage
    private let editor: NSTextView
    private let microphone: String?
    private let activation: GlowActivation
    private var input: GlowInput?
    private var ended = false
    private var protected = false
    private var timer: Timer?
    private var checkpointAt: Double = 0
    private var lastPoint: CGPoint?
    private var draftAnchor: CGPoint?
    private var layingOut = false
    private var loading: Task<Void, Never>?
    private var promptTask: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    var unavailable: () -> Void = {}
    private var activating = false
    private var prompting = false
    var inputResponder: NSResponder? { typing ? editor : window.contentView }
    var typing: Bool { input?.typing == true }

    init(app: AppState, controller: GlowController, privacy: GlowPrivacy,
         window: GlowWindow, stage: GlowStage, editor: NSTextView, microphone: String?,
         activation: GlowActivation = .init()) {
        self.app = app
        self.controller = controller
        self.privacy = privacy
        self.window = window
        self.stage = stage
        self.editor = editor
        self.microphone = microphone
        self.activation = activation
        super.init()
    }

    static func canOpenCapture(
        state: CaptureManager.State,
        glowHeld: Bool,
        isAway: Bool,
        hasOpenSegment: Bool
    ) -> Bool {
        glowHeld && !isAway &&
            (state.isIdle || state.isError || state.pausedReasons.contains(.glow)) &&
            !hasOpenSegment
    }

    static func reactivateAfterPrompt(
        activation: GlowActivation,
        requestAccess: @MainActor @Sendable () async -> Bool
    ) async -> Bool {
        _ = await requestAccess()
        guard !Task.isCancelled else { return false }
        let active = await activation.waitUntilActive()
        guard !Task.isCancelled else { return false }
        return active && activation.isActive()
    }

    func open(_ scene: GlowScene) {
        guard let app, let bundle = controller.bundle, !ended, !window.isVisible,
              controller.close == nil, !app.isTerminating else { unavailable(); return }
        let manager = app.captureManager
        let lifecycle = manager.lifecycleManager
        guard !lifecycle.isAway, !lifecycle.glowHeld else { unavailable(); return }
        lifecycle.glowHeld = true
        activating = true
        app.activitySource?.invalidate()
        controller.close = { [self] in end() }
        window.opening = self
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.sharingType = .none
        window.acceptsMouseMovedEvents = true
        editor.isRichText = false
        editor.isAutomaticTextCompletionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.isGrammarCheckingEnabled = false
        editor.writingToolsBehavior = .none
        editor.delegate = self
        editor.isHidden = true
        editor.enclosingScrollView?.isHidden = true
        stage.theme = { [weak editor] text, caret in
            guard let editor else { return }
            editor.textColor = text
            editor.insertionPointColor = caret
            var attrs = editor.typingAttributes
            attrs[.foregroundColor] = text
            if attrs[.paragraphStyle] == nil {
                let paragraph = NSMutableParagraphStyle()
                paragraph.alignment = .center
                attrs[.paragraphStyle] = paragraph
            }
            editor.typingAttributes = attrs
        }
        stage.loaded = { [weak self] in self?.reveal() }
        stage.lost = { [weak self] in self?.fail() }
        let center = NotificationCenter.default
        for name in [NSApplication.willResignActiveNotification, NSApplication.willHideNotification,
                     NSApplication.willTerminateNotification] {
            center.addObserver(self, selector: #selector(away(_:)), name: name, object: nil)
        }
        if let clip = editor.enclosingScrollView?.contentView {
            center.addObserver(self, selector: #selector(editorScrolled(_:)), name: NSView.boundsDidChangeNotification, object: clip)
        }
        loading = Task { [weak self] in
            guard let self else { return }
            let active = await activation.waitUntilActive()
            guard !ended else { return }
            activating = false
            guard active, activation.isActive() else { fail(); return }
            _ = await lifecycle.enqueue(.pause(reason: .glow, stopAudio: true))
            guard !ended else { return }
            guard safe else { fail(); return }
            timeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                self?.fail()
            }
            do { try await stage.prepare(scene, bundle: bundle) }
            catch { if !ended { fail() } }
        }
    }

    private var safe: Bool {
        guard let app, !app.isTerminating, controller.available, activation.isActive() else { return false }
        let manager = app.captureManager
        return Self.canOpenCapture(
            state: manager.state,
            glowHeld: manager.lifecycleManager.glowHeld,
            isAway: manager.lifecycleManager.isAway,
            hasOpenSegment: manager.hasOpenSegment
        )
    }

    private func reveal() {
        guard !ended else { return }
        timeout?.cancel()
        guard safe else { fail(); return }
        do {
            try privacy.begin()
            protected = true
            window.makeKeyAndOrderFront(nil)
            guard !ended, window.isVisible, window.isKeyWindow, safe else { end(); return }
            window.makeFirstResponder(window.contentView)
            if controller.needsGuide {
                window.guide { [weak self] in self?.acknowledge() ?? false }
            } else { enter() }
        } catch { fail() }
    }

    private func acknowledge() -> Bool {
        guard !ended, safe, window.isKeyWindow, controller.acknowledge() else { return false }
        enter()
        return true
    }

    private func enter() {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            prompting = true
            promptTask = Task { @MainActor [weak self] in
                guard let self else { return }
                let active = await Self.reactivateAfterPrompt(
                    activation: activation,
                    requestAccess: { await AVCaptureDevice.requestAccess(for: .audio) }
                )
                guard !ended else { return }
                guard active else { end(); return }
                window.makeKeyAndOrderFront(nil)
                prompting = false
                begin()
            }
        } else { begin() }
    }

    private func begin() {
        guard !ended, safe, window.isVisible, window.isKeyWindow else { end(); return }
        do {
            let live = try GlowInput(root: controller.root)
            input = live
            controller.startedInput()
            live.onSaveFailure = { [weak controller] error in controller?.saveFailed(error) }
            live.onLoss = { [weak self] disconnected in
                self?.fallback(disconnected ? MacStrings.macos_glow_state_miclost() : MacStrings.macos_glow_state_micunavailable())
            }
            listen()
            let pulse = Timer(timeInterval: 1.0 / 25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            timer = pulse
            RunLoop.main.add(pulse, forMode: .common)
        } catch {
            fail()
        }
    }

    private func listen() {
        guard let app, let input else { return }
        do {
            try input.startMic(uid: microphone, config: app.config)
            window.status(nil)
            window.setNight(false)
            stage.state(typing: false)
        } catch {
            if AVCaptureDevice.authorizationStatus(for: .audio) != .authorized {
                fallback(MacStrings.macos_glow_state_micdenied_desktop())
            } else if let devices = MicrophoneMonitor.queryInputDevices() {
                if let microphone, !devices.contains(where: { $0.uid == microphone }) {
                    fallback(MacStrings.macos_glow_state_micselectedmissing())
                } else if devices.isEmpty {
                    fallback(MacStrings.macos_glow_state_micmissing())
                } else { fallback(MacStrings.macos_glow_state_micunavailable()) }
            } else { fallback(MacStrings.macos_glow_state_micunavailable()) }
        }
    }

    private func fallback(_ message: String) {
        changeMode(typing: true)
        window.status(message)
    }

    func point(_ event: NSEvent) -> Bool {
        guard input != nil else { return false }
        let point = stage.convert(event.locationInWindow, from: nil)
        stage.pointer(point, active: true, tap: true)
        let edge = min(96, max(48, min(stage.bounds.width, stage.bounds.height) * 0.16)).rounded()
        if stage.bounds.insetBy(dx: edge, dy: edge).contains(point) {
            if editor.string.isEmpty, stage.bounds.width > 0, stage.bounds.height > 0 {
                draftAnchor = CGPoint(x: point.x / stage.bounds.width, y: point.y / stage.bounds.height)
            }
            if !typing {
                changeMode(typing: true)
            } else {
                window.makeFirstResponder(editor)
                caret(key: false)
            }
            return false
        }
        if typing { changeMode(typing: false) }
        return true
    }

    private func tick() {
        guard let input, window.isVisible, window.isKeyWindow, safe else { end(); return }
        let point = stage.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if stage.bounds.contains(point) {
            if lastPoint != point { stage.hover(point) }
            lastPoint = point
        } else if let old = lastPoint {
            stage.pointer(old, active: false)
            lastPoint = nil
        }
        stage.tick(input.typing ? nil : input.level(controller.sensitivity))
        if GlowVoice.now >= checkpointAt {
            checkpointAt = GlowVoice.now + 1
            do { try input.checkpoint() } catch { controller.saveFailed(error); end() }
        }
    }

    func changeMode(typing next: Bool) {
        guard !ended, let input, input.typing != next else { return }
        do { try input.mode(typing: next) }
        catch { controller.saveFailed(error); end(); return }
        if next { window.setNight(true); stage.state(typing: true) }
        editor.enclosingScrollView?.isHidden = !next
        editor.isHidden = !next
        window.makeFirstResponder(next ? editor : window.contentView)
        if next {
            caret(key: false)
        } else {
            stage.typing(caret: nil, zone: .zero, hasText: false, key: false)
            listen()
        }
    }

    func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
        guard !ended, let input, input.typing, let replacementString,
              NSMaxRange(range) <= (editor.string as NSString).length else { return false }
        do {
            try input.edit((editor.string as NSString).replacingCharacters(in: range, with: replacementString))
            return true
        } catch { controller.saveFailed(error); end(); return false }
    }

    func textDidChange(_ notification: Notification) { window.status(nil); caret(key: true) }
    func textViewDidChangeSelection(_ notification: Notification) { caret(key: false) }

    private func layoutEditor() -> CGRect {
        guard let content = window.contentView, let scroll = editor.enclosingScrollView else { return .zero }
        layingOut = true
        defer { layingOut = false }
        let stageSize = stage.bounds.size
        let inset = GlowTypingLayout.edgeInset(for: stageSize)
        let maxW = min(GlowTypingLayout.maxWidth, max(0, stageSize.width - 2 * inset))
        let font = editor.font ?? NSFont.systemFont(ofSize: 22)
        let pad = editor.textContainer?.lineFragmentPadding ?? 5
        let measured = GlowTypingLayout.measuredSize(
            text: editor.string,
            font: font,
            maxWidth: maxW,
            containerInset: editor.textContainerInset,
            lineFragmentPadding: pad
        )
        let zone = GlowTypingLayout.stageFrame(stageSize: stageSize, measuredSize: measured, anchor: draftAnchor)
        scroll.frame = GlowTypingLayout.unflippedFrame(from: zone, containerHeight: content.bounds.height)
        scroll.layoutSubtreeIfNeeded()
        let contentSize = scroll.contentSize
        editor.minSize = NSSize(width: contentSize.width, height: contentSize.height)
        editor.maxSize = NSSize(width: contentSize.width, height: .greatestFiniteMagnitude)
        editor.textContainer?.containerSize = NSSize(
            width: max(1, contentSize.width - 2 * editor.textContainerInset.width),
            height: .greatestFiniteMagnitude
        )
        let docHeight = max(contentSize.height, measured.height)
        editor.frame = NSRect(x: 0, y: 0, width: contentSize.width, height: docHeight)
        let maxScrollY = max(0, docHeight - contentSize.height)
        let origin = scroll.contentView.bounds.origin
        let clampedOrigin = NSPoint(x: 0, y: min(max(0, origin.y), maxScrollY))
        if origin != clampedOrigin {
            scroll.contentView.scroll(to: clampedOrigin)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        scroll.layoutSubtreeIfNeeded()
        return zone
    }

    private func emitCaret(zone: CGRect, key: Bool) {
        let rect = editor.firstRect(forCharacterRange: editor.selectedRange(), actualRange: nil)
        let local = rect == .zero ? .zero : stage.convert(window.convertFromScreen(rect), from: nil)
        let point = GlowTypingLayout.resolvedCaret(from: local, stageBounds: stage.bounds, fallbackZone: zone)
        stage.typing(caret: point, zone: zone, hasText: !editor.string.isEmpty, key: key)
    }

    private func caret(key: Bool) {
        guard typing, !ended else { return }
        let zone = layoutEditor()
        emitCaret(zone: zone, key: key)
    }

    @objc private func editorScrolled(_ notification: Notification) {
        guard typing, !ended, !layingOut, let content = window.contentView, let scroll = editor.enclosingScrollView else { return }
        let zone = stage.convert(scroll.frame, from: content)
        emitCaret(zone: zone, key: false)
    }

    func windowDidResize(_ notification: Notification) { if typing { caret(key: false) } }
    func windowWillClose(_ notification: Notification) { end() }
    func windowWillMiniaturize(_ notification: Notification) { end() }
    func windowDidResignKey(_ notification: Notification) { if !(prompting || activating) { end() } }
    @objc private func away(_ notification: Notification) {
        if !(prompting || activating) || notification.name != NSApplication.willResignActiveNotification { end() }
    }

    private func fail() {
        guard !ended else { return }
        end()
        unavailable()
    }

    func end() {
        guard !ended else { return }
        ended = true
        activating = false
        prompting = false
        draftAnchor = nil
        NotificationCenter.default.removeObserver(self)
        loading?.cancel()
        loading = nil
        promptTask?.cancel()
        promptTask = nil
        timeout?.cancel()
        timeout = nil
        timer?.invalidate()
        if let input {
            do { try input.end(); controller.freeze(input.directory) }
            catch { controller.saveFailed(error) }
        }
        input = nil
        window.delegate = nil
        window.orderOut(nil)
        window.contentView = nil
        editor.delegate = nil
        editor.string = ""
        stage.retire()
        if protected {
            do { try privacy.end() } catch { controller.storageUnavailable() }
        }
        controller.close = nil
        guard let app else { return }
        let manager = app.captureManager
        manager.lifecycleManager.glowHeld = false
        guard !app.isTerminating else { return }
        app.activitySource?.sample()
        Task { @MainActor in
            _ = await manager.lifecycleManager.enqueue(.resume(reason: .glowClosed))
        }
    }
}
