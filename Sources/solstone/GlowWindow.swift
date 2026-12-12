// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import SwiftUI
private extension NSColor {
    convenience init(glow rgb: Int) {
        self.init(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                  blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}

@MainActor
private final class GlowClose: NSButton {
    var night = true { didSet { needsDisplay = true } }
    private var hover = false { didSet { needsDisplay = true } }
    override var acceptsFirstResponder: Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) { hover = true }
    override func mouseExited(with event: NSEvent) { hover = false }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return true }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return true }
    override func draw(_ dirtyRect: NSRect) {
        guard hover || window?.firstResponder === self else { return }
        NSColor(glow: night ? 0x181E2A : 0xFEFCF7).setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 4, dy: 4)).fill()
        NSColor(glow: night ? 0xFCF3E4 : 0x1A1A1A).setStroke()
        let cross = NSBezierPath()
        for dy in [-6.0, 6.0] {
            cross.move(to: CGPoint(x: bounds.midX - 6, y: bounds.midY - dy))
            cross.line(to: CGPoint(x: bounds.midX + 6, y: bounds.midY + dy))
        }
        cross.lineWidth = 1.8
        cross.stroke()
    }
}

@MainActor
final class GlowWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    private let dismiss = GlowClose()
    func setNight(_ value: Bool) { dismiss.night = value }
    @objc private func finishGlow() { opening?.end() }

    weak var opening: GlowOpening?
    private let label = NSTextField(labelWithString: "")
    private var card: NSView?
    private var dismissStatus: Task<Void, Never>?
    private let settings = NSButton(title: MacStrings.macos_glow_settings_openossettings(), target: nil, action: nil)
    private let banner = NSStackView()

    @discardableResult
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        var view = responder as? NSView
        while let current = view {
            if current is GlowStage { return false }
            view = current.superview
        }
        return super.makeFirstResponder(responder)
    }

    static func show(_ app: AppState) {
        guard let controller = app.glow, controller.bundle != nil, controller.close == nil,
              let privacy = GlowPrivacy.shared else { return }
        guard let microphone = controller.microphoneForOpening() else { return }
        let pointer = NSEvent.mouseLocation
        let pointed = NSScreen.screens.first { $0.frame.contains(pointer) }
        guard let screen = NSApp.keyWindow?.screen ?? pointed ?? NSScreen.main else { return }
        NSApp.activate(ignoringOtherApps: true)
        let window = GlowWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.title = MacStrings.macos_glow_name()
        window.hasShadow = false
        window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        window.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
        window.setFrame(screen.frame, display: false)
        guard let content = window.contentView else { return }
        let stage = GlowStage(frame: content.bounds)
        stage.autoresizingMask = [.width, .height]
        content.addSubview(stage)
        let scroll = NSTextView.scrollableTextView()
        let editor = scroll.documentView as! NSTextView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        editor.drawsBackground = false
        editor.font = .systemFont(ofSize: 22)
        editor.textColor = .white
        editor.insertionPointColor = .white
        editor.setAccessibilityLabel(MacStrings.macos_glow_editor_placeholder_a11y())
        content.addSubview(scroll)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(equalTo: content.widthAnchor, multiplier: 0.68),
            scroll.heightAnchor.constraint(equalTo: content.heightAnchor, multiplier: 0.68),
            scroll.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            scroll.centerYAnchor.constraint(equalTo: content.centerYAnchor)
        ])
        let label = window.label
        label.textColor = NSColor(glow: 0xFCF3E4)
        window.settings.isBordered = false
        window.settings.contentTintColor = NSColor(glow: 0xF2A451)
        window.settings.attributedTitle = NSAttributedString(string: window.settings.title,
            attributes: [.foregroundColor: NSColor(glow: 0xF2A451)])
        let banner = window.banner
        window.settings.target = window
        window.settings.action = #selector(microphoneSettings)
        banner.addArrangedSubview(label)
        banner.addArrangedSubview(window.settings)
        banner.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        banner.wantsLayer = true
        banner.layer?.backgroundColor = NSColor(glow: 0x1E1916).cgColor
        banner.layer?.borderColor = NSColor(glow: 0x484038).cgColor
        banner.layer?.borderWidth = 1
        banner.layer?.cornerRadius = 12
        banner.isHidden = true
        content.addSubview(banner)
        banner.translatesAutoresizingMaskIntoConstraints = false
        let close = window.dismiss
        close.target = window
        close.action = #selector(finishGlow)
        close.isBordered = false
        close.setAccessibilityLabel(MacStrings.macos_glow_close_a11y())
        close.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(close)
        NSLayoutConstraint.activate([
            close.widthAnchor.constraint(equalToConstant: 44),
            close.heightAnchor.constraint(equalToConstant: 44),
            close.topAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor, constant: 16),
            close.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            banner.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            banner.topAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor, constant: 24)
        ])
        let session = GlowOpening(app: app, controller: controller, privacy: privacy, window: window,
                                  stage: stage, editor: editor, microphone: microphone.isEmpty ? nil : microphone)
        session.unavailable = { [weak controller] in controller?.failedOpen = true }
        window.setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: MacStrings.macos_glow_mode_type_a11y()) { [weak session] in
                session?.changeMode(typing: true)
                return true
            },
            NSAccessibilityCustomAction(name: MacStrings.macos_glow_mode_voice_a11y()) { [weak session] in
                session?.changeMode(typing: false)
                return true
            }
        ])
        Task { @MainActor in
            guard controller.bundle != nil else { return }
            session.open(controller.scene)
        }
    }

    @objc private func microphoneSettings() {
        opening?.end()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
    }

    func status(_ message: String?) {
        dismissStatus?.cancel()
        banner.isHidden = message == nil
        settings.isHidden = message != MacStrings.macos_glow_state_micdenied_desktop()
        guard message != nil else { return }
        dismissStatus = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            self?.banner.isHidden = true
        }
        label.stringValue = message ?? ""
        label.isHidden = message == nil
    }

    func guide(_ proceed: @escaping () -> Bool) {
        guard let contentView else { return }
        let view = NSHostingView(rootView: GlowGuide { [weak self] in
            guard proceed() else { return false }
            self?.card?.removeFromSuperview()
            self?.card = nil
            return true
        })
        card = view
        view.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(view)
        NSLayoutConstraint.activate([
            view.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            view.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            view.widthAnchor.constraint(lessThanOrEqualTo: contentView.widthAnchor, constant: -32),
            view.heightAnchor.constraint(lessThanOrEqualTo: contentView.heightAnchor, constant: -16)
        ])
        makeFirstResponder(view)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            let flags = event.modifierFlags.intersection([.command, .control, .shift, .option])
            let key = event.charactersIgnoringModifiers?.lowercased()
            if event.keyCode == 53 || (flags == .command && (key == "w" || key == "m")) { opening?.end(); return }
            if firstResponder === dismiss && [36, 49].contains(event.keyCode) { finishGlow(); return }
            if event.keyCode == 48, card == nil {
                makeFirstResponder(firstResponder === dismiss ? opening?.inputResponder : dismiss)
                return
            }
            if card == nil {
                if flags == [.command,.shift] && key == "m" { opening?.changeMode(typing: false); return }
                if opening?.typing == false, (flags == .command && key == "v") ||
                    (flags.isDisjoint(with: [.command, .control]) && event.characters?.unicodeScalars.contains(where: {
                        !CharacterSet.controlCharacters.contains($0) && !(0xF700...0xF8FF).contains($0.value)
                    }) == true) {
                    opening?.changeMode(typing: true)
                }
            }
        }
        if event.type == .leftMouseDown, card == nil, !dismiss.frame.contains(event.locationInWindow),
           (banner.isHidden || !banner.frame.contains(event.locationInWindow)),
           opening?.point(event) == true { return }
        super.sendEvent(event)
    }
}

struct GlowGuide: View {
    @Environment(\.colorScheme) private var scheme
    @State private var failed = false
    var proceed: () -> Bool
    private var dark: Bool { scheme == .dark }
    private func ink(_ rgb: Int) -> Color { Color(nsColor: NSColor(glow: rgb)) }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(MacStrings.macos_glow_guide_desktop_title()).font(.title2.weight(.semibold))
            Text(MacStrings.macos_glow_guide_desktop_body())
            Text(MacStrings.macos_glow_guide_desktop_gestures1())
            Text(MacStrings.macos_glow_guide_desktop_gestures2_focusends())
            if failed { Text(MacStrings.macos_glow_settings_savefailed()) }
            Button { failed = !proceed() } label: {
                Text(MacStrings.macos_glow_guide_desktop_cta()).fontWeight(.semibold)
                    .foregroundStyle(ink(0x1A1A1A))
                    .padding(.horizontal, 20).padding(.vertical, 10)
                    .background(ink(0xE8913A), in: Capsule())
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.plain)
        }
        .lineSpacing(2)
        .fixedSize(horizontal: false, vertical: true)
        .padding(22)
        .frame(maxWidth: 420, alignment: .leading)
        .foregroundStyle(ink(dark ? 0xFCF3E4 : 0x1A1A1A))
        .background(ink(dark ? 0x2B231C : 0xFEFCF8), in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(ink(dark ? 0x514840 : 0xE2D7BF)))
    }
}
