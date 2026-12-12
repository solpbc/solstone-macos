// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import TileHostKit
import WebKit

// WebKit is a background, never a responder. The native view owns all
// keyboard, paste and pointer events, and sends only scene coordinates.
@MainActor
final class GlowStage: NSView {
    private var host: SolstoneTileHost?
    private var ready = false
    private var authority = true
    private var pendingPointer: CGPoint?
    var lost: () -> Void = {}
    var loaded: () -> Void = {}
    var theme: (NSColor, NSColor) -> Void = { _, _ in }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func prepare(_ scene: GlowScene, bundle: GlowBundle) async throws {
        let package = try bundle.verified(scene)
        let scope = TileScope(owner: UUID(), pin: UUID(), manifestCID: package.manifestCID, grantGeneration: 1)
        let host = try SolstoneTileHost(
            package: package, scope: scope, store: nil,
            isAuthorized: { [weak self] in self?.authority == true && $0 == scope }
        ) { [weak self] _, message in
            guard let self, authority else { throw CancellationError() }
            switch message["type"] as? String {
            case "glow.ready":
                guard !ready, message["id"] as? String == scene.rawValue,
                      message["v"] as? Int == 1, message["proto"] as? String == "solstone.glow"
                else { throw GlowError.invalidBundle }
                ready = true
                Task { @MainActor [weak self] in
                    guard let self, let host = self.host else { return }
                    do {
                        try await host.send(["type": "glow.dictionary", "words": bundle.words])
                        state(typing: true)
                        try await host.send(["type": "glow.lifecycle", "phase": "active"])
                        guard authority, let web = subviews.first as? WKWebView else { return }
                        // Keep the window hidden until WebKit commits a frame.
                        _ = try await web.takeSnapshot(configuration: nil)
                        if authority { loaded() }
                    } catch { if authority { lost() } }
                }
            case "glow.theme":
                if ready, let text = Self.color(message["textHex"]), let caret = Self.color(message["caretHex"]) {
                    theme(text, caret)
                }
            default: break
            }
            return [:]
        }
        self.host = host
        host.onClosed = { [weak self] in self?.lost() }
        let web = try await host.open(frame: bounds)
        web.autoresizingMask = [.width, .height]
        web.setAccessibilityElement(false)
        web.setAccessibilityHidden(true)
        addSubview(web)
    }

    private static func color(_ input: Any?) -> NSColor? {
        guard let hex = input as? String, hex.count == 7, hex.first == "#",
              let n = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat(n >> 16) / 255, green: CGFloat((n >> 8) & 255) / 255,
                       blue: CGFloat(n & 255) / 255, alpha: 1)
    }

    private func push(_ payload: [String: Any]) {
        guard ready, let host else { return }
        Task { @MainActor [weak self] in
            guard let self, authority else { return }
            do { try await host.send(payload) } catch { if authority { lost() } }
        }
    }

    func state(typing: Bool) {
        push(["type": "glow.state", "mode": typing ? "typing" : "voice",
              "voiceBrightness": 1, "keyboardBrightness": 0.35,
              "reducedMotion": NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              "pillRect": ["visible": false], "keyboardHeight": 0,
              "safeArea": ["left": 0, "right": 0, "top": 0, "bottom": 0]])
    }

    func hover(_ point: CGPoint) { pendingPointer = point }

    func tick(_ level: Float?) {
        if let level { push(["type": "glow.voice", "level": level.isFinite ? level : 0]) }
        if let pendingPointer { pointer(pendingPointer, active: true) }
    }

    func pointer(_ point: CGPoint, active: Bool, tap: Bool = false) {
        pendingPointer = nil
        push(["type": "glow.pointer", "x": point.x, "y": point.y, "active": active, "tap": tap, "isTouch": false])
    }

    func typing(caret: CGPoint?, zone: CGRect, hasText: Bool, key: Bool) {
        let point: [String: Any] = ["x": caret?.x ?? 0, "y": caret?.y ?? 0, "valid": caret != nil]
        let area: [String: Any] = ["left": zone.minX, "right": zone.maxX, "top": zone.minY,
                                   "bottom": zone.maxY, "hasText": hasText]
        push(["type": "glow.typing", "event": caret == nil ? "clear" : key ? "key" : "caret",
              "caret": point, "zone": area])
    }

    func retire() {
        authority = false
        ready = false
        host?.onClosed = nil
        host?.close()
        host = nil
    }
}
