// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import AVFoundation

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
    private var input: GlowInput?
    private var ended = false
    private var protected = false
    private var timer: Timer?
    private var checkpointAt: Double = 0
    private var lastPoint: CGPoint?
    private var loading: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    var unavailable: () -> Void = {}
    private var prompting = false
    var inputResponder: NSResponder? { typing ? editor : window.contentView }
    var typing: Bool { input?.typing == true }

    init(app: AppState, controller: GlowController, privacy: GlowPrivacy,
         window: GlowWindow, stage: GlowStage, editor: NSTextView, microphone: String?) {
        self.app = app
        self.controller = controller
        self.privacy = privacy
        self.window = window
        self.stage = stage
        self.editor = editor
        self.microphone = microphone
        super.init()
    }

    func open(_ scene: GlowScene) {
        guard let app, let bundle = controller.bundle, !ended, !window.isVisible,
              controller.close == nil, !app.isTerminating, NSApp.isActive else { unavailable(); return }
        let manager = app.captureManager
        let lifecycle = manager.lifecycleManager
        guard !lifecycle.isAway, !lifecycle.glowHeld else { unavailable(); return }
        lifecycle.glowHeld = true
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
            editor?.textColor = text
            editor?.insertionPointColor = caret
        }
        stage.loaded = { [weak self] in self?.reveal() }
        stage.lost = { [weak self] in self?.fail() }
        let center = NotificationCenter.default
        for name in [NSApplication.willResignActiveNotification, NSApplication.willHideNotification,
                     NSApplication.willTerminateNotification] {
            center.addObserver(self, selector: #selector(away(_:)), name: name, object: nil)
        }
        loading = Task { [weak self] in
            _ = await lifecycle.enqueue(.pause(reason: .glow, stopAudio: true))
            guard let self, !ended else { return }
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
        guard let app, !app.isTerminating, controller.available, NSApp.isActive else { return false }
        let manager = app.captureManager
        return manager.lifecycleManager.glowHeld && !manager.lifecycleManager.isAway &&
            (manager.state.isIdle || manager.state.pausedReasons.contains(.glow)) && !manager.hasOpenSegment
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
            Task { @MainActor [weak self] in
                _ = await AVCaptureDevice.requestAccess(for: .audio)
                guard let self, !ended else { return }
                NSApp.activate(ignoringOtherApps: true)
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
            changeMode(typing: true)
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

    private func caret(key: Bool) {
        guard typing, !ended else { return }
        let rect = editor.firstRect(forCharacterRange: editor.selectedRange(), actualRange: nil)
        let local = stage.convert(window.convertFromScreen(rect), from: nil)
        let zone = stage.convert(editor.visibleRect, from: editor)
        stage.typing(caret: CGPoint(x: local.midX, y: local.midY), zone: zone, hasText: !editor.string.isEmpty, key: key)
    }

    func windowWillClose(_ notification: Notification) { end() }
    func windowWillMiniaturize(_ notification: Notification) { end() }
    func windowDidResignKey(_ notification: Notification) { if !prompting { end() } }
    @objc private func away(_ notification: Notification) {
        if !prompting || notification.name != NSApplication.willResignActiveNotification { end() }
    }

    private func fail() {
        guard !ended else { return }
        end()
        unavailable()
    }

    func end() {
        guard !ended else { return }
        ended = true
        NotificationCenter.default.removeObserver(self)
        loading?.cancel()
        timeout?.cancel()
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
