// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import SwiftUI
enum GlowPalette {
    static func nsColor(_ rgb: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
    static func color(_ rgb: Int) -> Color { Color(nsColor: nsColor(rgb)) }
    static func orangeInk(dark: Bool) -> Color { color(dark ? 0xF2A451 : 0xB06A1A) }
    static func danger(dark: Bool) -> Color { color(dark ? 0xD7998C : 0x9F2D2D) }
}

enum GlowTypingLayout {
    static let maxWidth: CGFloat = 540
    static let minWidth: CGFloat = 56
    static let minHeight: CGFloat = 54

    static func edgeInset(for stageSize: CGSize) -> CGFloat {
        guard stageSize.width > 0, stageSize.height > 0 else { return 0 }
        let edge = min(96, max(48, min(stageSize.width, stageSize.height) * 0.16)).rounded()
        return edge + 4
    }

    static func stageFrame(stageSize: CGSize, measuredSize: CGSize, anchor: CGPoint?) -> CGRect {
        guard stageSize.width > 0, stageSize.height > 0 else { return .zero }
        let rawInset = edgeInset(for: stageSize)
        let insetX = min(rawInset, stageSize.width / 2)
        let insetY = min(rawInset, stageSize.height / 2)
        let limit = min(maxWidth, max(0, stageSize.width - 2 * insetX))
        let available = max(0, stageSize.height - 2 * insetY)
        guard limit > 0, available > 0 else {
            return CGRect(x: stageSize.width / 2, y: stageSize.height / 2, width: 0, height: 0)
        }
        let floorW = min(minWidth, limit)
        let floorH = min(minHeight, available)
        let rawW = measuredSize.width.isFinite ? max(0, measuredSize.width) : 0
        let rawH = measuredSize.height.isFinite ? max(0, measuredSize.height) : 0
        let width = min(limit, max(floorW, ceil(rawW)))
        let height = min(available, max(floorH, ceil(rawH)))
        let targetX = anchor.map { $0.x * stageSize.width } ?? stageSize.width / 2
        let targetY = anchor.map { $0.y * stageSize.height } ?? (insetY + available / 2)
        let maxX = stageSize.width - insetX - width
        let maxY = stageSize.height - insetY - height
        let x = min(maxX, max(insetX, targetX - width / 2))
        let y = min(maxY, max(insetY, targetY - min(height / 2, 24)))
        return CGRect(x: x, y: y, width: width, height: height)
    }

    static func unflippedFrame(from stageRect: CGRect, containerHeight: CGFloat) -> CGRect {
        CGRect(x: stageRect.minX, y: containerHeight - stageRect.maxY,
               width: stageRect.width, height: stageRect.height)
    }

    static func measuredSize(
        text: String,
        font: NSFont,
        maxWidth: CGFloat,
        containerInset: NSSize,
        lineFragmentPadding: CGFloat
    ) -> CGSize {
        guard !text.isEmpty, maxWidth > 0 else { return .zero }
        let extraX = 2 * (containerInset.width + lineFragmentPadding) + 12
        let extraY = 2 * containerInset.height + 8
        let textLimit = max(1, maxWidth - extraX)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: paragraph]
        let bounds = (text as NSString).boundingRect(
            with: NSSize(width: textLimit, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attrs
        )
        let lineHeight = ceil(font.ascender - font.descender + font.leading)
        let trailingLine: CGFloat = text.hasSuffix("\n") ? lineHeight : 0
        return CGSize(
            width: ceil(bounds.width) + extraX,
            height: ceil(bounds.height + trailingLine) + extraY
        )
    }

    static func resolvedCaret(from localRect: CGRect, stageBounds: CGRect, fallbackZone: CGRect) -> CGPoint {
        let validNumbers = localRect.origin.x.isFinite && localRect.origin.y.isFinite &&
            localRect.size.width.isFinite && localRect.size.height.isFinite
        if validNumbers, localRect.size.width >= 0, localRect.size.height > 0 {
            let point = CGPoint(x: localRect.midX, y: localRect.midY)
            if stageBounds.contains(point) { return point }
        }
        return CGPoint(x: fallbackZone.midX, y: fallbackZone.midY)
    }
}

@MainActor
private final class GlowClose: NSButton {
    var night = true { didSet { needsDisplay = true } }
    private var hover = false { didSet { needsDisplay = true } }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        focusRingType = .none
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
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
        let focused = window?.firstResponder === self
        guard hover || focused else { return }
        GlowPalette.nsColor(night ? 0x181E2A : 0xFEFCF7).setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 4, dy: 4)).fill()
        if focused {
            GlowPalette.nsColor(night ? 0xF2A451 : 0xB06A1A).setStroke()
            let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 2, dy: 2))
            ring.lineWidth = 2
            ring.stroke()
        }
        GlowPalette.nsColor(night ? 0xFCF3E4 : 0x1A1A1A).setStroke()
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
        let editorFont = NSFont.systemFont(ofSize: 22)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.translatesAutoresizingMaskIntoConstraints = true
        scroll.contentView.postsBoundsChangedNotifications = true
        editor.drawsBackground = false
        editor.font = editorFont
        editor.textColor = .white
        editor.insertionPointColor = .white
        editor.alignment = .center
        editor.defaultParagraphStyle = paragraph
        editor.typingAttributes = [.font: editorFont, .foregroundColor: NSColor.white, .paragraphStyle: paragraph]
        editor.textContainerInset = NSSize(width: 8, height: 10)
        editor.isHorizontallyResizable = false
        editor.isVerticallyResizable = true
        editor.textContainer?.widthTracksTextView = true
        editor.setAccessibilityLabel(MacStrings.macos_glow_editor_placeholder_a11y())
        content.addSubview(scroll)
        let label = window.label
        label.textColor = GlowPalette.nsColor(0xFCF3E4)
        window.settings.isBordered = false
        window.settings.contentTintColor = GlowPalette.nsColor(0xF2A451)
        window.settings.attributedTitle = NSAttributedString(string: window.settings.title,
            attributes: [.foregroundColor: GlowPalette.nsColor(0xF2A451)])
        let banner = window.banner
        window.settings.target = window
        window.settings.action = #selector(microphoneSettings)
        banner.addArrangedSubview(label)
        banner.addArrangedSubview(window.settings)
        banner.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        banner.wantsLayer = true
        banner.layer?.backgroundColor = GlowPalette.nsColor(0x1E1916).cgColor
        banner.layer?.borderColor = GlowPalette.nsColor(0x484038).cgColor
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
    private func ink(_ rgb: Int) -> Color { GlowPalette.color(rgb) }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(MacStrings.macos_glow_guide_desktop_title()).font(.title2.weight(.semibold))
            Text(MacStrings.macos_glow_guide_desktop_body())
            Text(MacStrings.macos_glow_guide_desktop_gestures1())
            Text(MacStrings.macos_glow_guide_desktop_gestures2_focusends())
            if failed {
                Text(MacStrings.macos_glow_settings_savefailed())
                    .foregroundStyle(GlowPalette.danger(dark: dark))
            }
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
