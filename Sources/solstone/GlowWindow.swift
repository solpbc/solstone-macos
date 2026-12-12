// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import SwiftUI
import SetupChrome

@MainActor
final class GlowWindow: NSWindow {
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

    static func show(_ app: AppState, guide: Bool = false) {
        guard let controller = app.glow, controller.bundle != nil, controller.close == nil,
              let privacy = GlowPrivacy.shared else { return }
        controller.failedOpen = false
        controller.showGuide = guide
        NSApp.activate(ignoringOtherApps: true)
        let window = GlowWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 540),
                                styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                                backing: .buffered, defer: false)
        window.title = MacStrings.macos_glow_name()
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.minSize = NSSize(width: 420, height: 340)
        window.collectionBehavior = [.fullScreenPrimary]
        window.standardWindowButton(.closeButton)?.setAccessibilityLabel(MacStrings.macos_glow_close_a11y())
        window.center()
        window.setFrameAutosaveName("Glow")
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
        label.textColor = .white
        let banner = window.banner
        window.settings.target = window
        window.settings.action = #selector(microphoneSettings)
        banner.addArrangedSubview(label)
        banner.addArrangedSubview(window.settings)
        banner.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        banner.wantsLayer = true
        banner.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.7).cgColor
        banner.layer?.cornerRadius = 12
        banner.isHidden = true
        content.addSubview(banner)
        banner.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            banner.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            banner.topAnchor.constraint(equalTo: content.topAnchor, constant: 32)
        ])
        let session = GlowOpening(app: app, controller: controller, privacy: privacy, window: window,
                                  stage: stage, editor: editor, microphone: controller.micUID.isEmpty ? nil : controller.micUID)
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

    func guide(_ proceed: @escaping () -> Void) {
        guard let contentView else { return }
        let view = NSHostingView(rootView: GlowGuide { [weak self] in
            self?.card?.removeFromSuperview()
            self?.card = nil
            proceed()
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
            if event.keyCode == 53 || (flags == .command && key == "w") { opening?.end(); return }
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
        if event.type == .leftMouseDown, card == nil, event.locationInWindow.y < frame.height - 28,
           (banner.isHidden || !banner.frame.contains(event.locationInWindow)),
           opening?.point(event) == true { return }
        super.sendEvent(event)
    }
}

private struct GlowGuide: View {
    let proceed: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(MacStrings.macos_glow_guide_desktop_title()).font(.title2.weight(.semibold))
            Text(MacStrings.macos_glow_guide_desktop_body())
            Text(MacStrings.macos_glow_guide_desktop_gestures1())
            Text(MacStrings.macos_glow_guide_desktop_gestures2_focusends())
            Button(MacStrings.macos_glow_guide_desktop_cta(), action: proceed)
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .tint(SetupChromeColor.solOrange)
        }
        .lineSpacing(2)
        .fixedSize(horizontal: false, vertical: true)
        .padding(22)
        .frame(maxWidth: 420, alignment: .leading)
        .foregroundStyle(Color.black.opacity(0.85))
        .background(Color(red: 1, green: 0.985, blue: 0.95), in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(.black.opacity(0.12)))
    }
}
