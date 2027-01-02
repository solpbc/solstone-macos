// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import SetupChrome
import SwiftUI

/// Borderless, non-activating floating `NSPanel` that stays docked beside macOS System Settings
/// without stealing focus or appearing in the Dock / Cmd-Tab cycle.
@MainActor
final class PermissionCompanionPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovable = false
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Hosts `PermissionCompanionHUDView` inside a `PermissionCompanionPanel` via
/// `NSHostingController` with `sizingOptions = []` so SwiftUI never fights `setFrame(_:display:)`,
/// and measures with `sizeThatFits(in:)` without mutating the live view frame.
@MainActor
final class PermissionCompanionPanelController: PermissionCompanionPanelHosting {
    private static let fullPanelWidth: CGFloat = 440
    private static let compactPanelWidth: CGFloat = 376
    private static let minPanelHeight: CGFloat = 56
    private static let maxPanelHeight: CGFloat = 230

    private struct LayoutCacheKey: Equatable {
        let target: PermissionCompanionTarget?
        let grantState: PermissionCompanionGrantState
        let osMode: PermissionCompanionOSMode
        let pathCopiedFeedback: Bool
    }

    private struct HUDHostView: View {
        weak var coordinator: PermissionCompanionCoordinator?
        let revision: UInt64

        var body: some View {
            if let coordinator {
                PermissionCompanionHUDView(coordinator: coordinator, revision: revision)
            }
        }
    }

    private unowned let coordinator: PermissionCompanionCoordinator
    private let panel: PermissionCompanionPanel
    private var hostingController: NSHostingController<HUDHostView>?
    private var cachedSize: (key: LayoutCacheKey, size: CGSize)?
    private var renderRevision: UInt64 = 0

    init(coordinator: PermissionCompanionCoordinator) {
        self.coordinator = coordinator
        self.panel = PermissionCompanionPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.fullPanelWidth, height: 112)
        )
    }

    internal var panelFrameForTesting: CGRect { panel.frame }
    internal var hostingViewFrameForTesting: CGRect { hostingController?.view.frame ?? .zero }

    private var currentLayoutKey: LayoutCacheKey {
        LayoutCacheKey(
            target: coordinator.activeTarget,
            grantState: coordinator.grantState,
            osMode: coordinator.osMode,
            pathCopiedFeedback: coordinator.pathCopiedFeedback
        )
    }

    func preferredPanelSize() -> CGSize {
        let key = currentLayoutKey
        if let cached = cachedSize, cached.key == key {
            return cached.size
        }
        let width: CGFloat = (coordinator.activeTarget?.isCompactReminder == true && !coordinator.grantState.isGranted)
            ? Self.compactPanelWidth
            : Self.fullPanelWidth
        // Measure with a fresh offscreen NSHostingController so an ordered-out live controller
        // never returns a stale/empty height after dismiss -> re-arm or hidden-to-visible updates,
        // and the live hostingController.view.frame is never mutated during measurement.
        let measurer = NSHostingController(
            rootView: PermissionCompanionHUDView(coordinator: coordinator, revision: renderRevision)
        )
        measurer.sizingOptions = []
        let fitted = measurer.sizeThatFits(in: CGSize(width: width, height: Self.maxPanelHeight))
        let height = min(max(ceil(fitted.height), Self.minPanelHeight), Self.maxPanelHeight)
        let size = CGSize(width: width, height: height)
        cachedSize = (key, size)
        return size
    }

    func show(at frame: CGRect) {
        renderRevision &+= 1
        let rootView = HUDHostView(coordinator: coordinator, revision: renderRevision)
        let hc: NSHostingController<HUDHostView>
        if let existing = hostingController {
            existing.rootView = rootView
            hc = existing
        } else {
            let created = NSHostingController(rootView: rootView)
            created.sizingOptions = []
            panel.contentView = created.view
            hostingController = created
            hc = created
        }
        let sizeChanged = panel.frame.size != frame.size
        if panel.frame != frame {
            panel.setFrame(frame, display: true)
            if sizeChanged {
                panel.invalidateShadow()
            }
        }
        let targetBounds = NSRect(origin: .zero, size: frame.size)
        if hc.view.frame != targetBounds {
            hc.view.frame = targetBounds
        }
        if !panel.isVisible {
            panel.alphaValue = 1
            panel.ignoresMouseEvents = false
            panel.orderFrontRegardless()
        }
    }

    func hide() {
        cachedSize = nil
        renderRevision &+= 1
        panel.contentView = nil
        hostingController = nil
        guard panel.isVisible else { return }
        panel.ignoresMouseEvents = false
        panel.alphaValue = 1
        panel.orderOut(nil)
    }

    func setDragPassthrough(_ passthrough: Bool) {
        panel.ignoresMouseEvents = passthrough
        panel.alphaValue = passthrough ? 0.52 : 1.0
    }

    func refreshLayout() {
        cachedSize = nil
        renderRevision &+= 1
        if panel.isVisible, let hostingController {
            hostingController.rootView = HUDHostView(
                coordinator: coordinator,
                revision: renderRevision
            )
            hostingController.view.needsLayout = true
        }
    }
}

/// Writes `solstone.app`'s file URL in both modern `.fileURL` and legacy `NSFilenamesPboardType`
/// formats so macOS 15–27.2 Privacy & Security lists accept drops cleanly just like Finder.
private final class AppBundlePasteboardWriter: NSObject, NSPasteboardWriting {
    private static let legacyFilenamesType = NSPasteboard.PasteboardType("NSFilenamesPboardType")
    private let bundleURL: URL

    init(bundleURL: URL) {
        self.bundleURL = bundleURL
    }

    func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        [.fileURL, Self.legacyFilenamesType]
    }

    func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        if type == .fileURL {
            return (bundleURL as NSURL).pasteboardPropertyList(forType: .fileURL)
        }
        if type == Self.legacyFilenamesType {
            return [bundleURL.path]
        }
        return nil
    }
}

/// Transparent AppKit drag overlay mounted over the SwiftUI app chip so dragging initiates a
/// genuine Finder-style `NSDraggingSession` while preserving warm SwiftUI rendering and VoiceOver.
@MainActor
private final class PermissionAppDragOverlayNSView: NSView, NSDraggingSource {
    var bundleURL: URL
    var onDragStateChanged: (@MainActor (Bool) -> Void)?

    private var mouseDownPoint: NSPoint?
    private var mouseDownEvent: NSEvent?
    private var draggingActive = false

    init(bundleURL: URL, onDragStateChanged: (@MainActor (Bool) -> Void)?) {
        self.bundleURL = bundleURL
        self.onDragStateChanged = onDragStateChanged
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(MacStrings.macos_companion_dragchip_a11y())
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: draggingActive ? .closedHand : .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        mouseDownEvent = event
    }

    override func mouseDragged(with event: NSEvent) {
        guard !draggingActive, let start = mouseDownPoint, let startEvent = mouseDownEvent else { return }
        let current = convert(event.locationInWindow, from: nil)
        guard hypot(current.x - start.x, current.y - start.y) >= 3 else { return }

        let writer = AppBundlePasteboardWriter(bundleURL: bundleURL)
        let draggingItem = NSDraggingItem(pasteboardWriter: writer)
        let icon = NSWorkspace.shared.icon(forFile: bundleURL.path)
        let iconSize: CGFloat = 48
        icon.size = NSSize(width: iconSize, height: iconSize)
        let iconFrame = NSRect(
            x: current.x - iconSize / 2,
            y: current.y - iconSize / 2,
            width: iconSize,
            height: iconSize
        )
        draggingItem.setDraggingFrame(iconFrame, contents: icon)

        draggingActive = true
        window?.invalidateCursorRects(for: self)
        beginDraggingSession(with: [draggingItem], event: startEvent, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownPoint = nil
        mouseDownEvent = nil
    }

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        onDragStateChanged?(true)
    }

    func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        draggingActive = false
        mouseDownPoint = nil
        mouseDownEvent = nil
        window?.invalidateCursorRects(for: self)
        onDragStateChanged?(false)
    }
}

private struct PermissionAppDragOverlay: NSViewRepresentable {
    let bundleURL: URL
    let onDragStateChanged: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> PermissionAppDragOverlayNSView {
        PermissionAppDragOverlayNSView(
            bundleURL: bundleURL,
            onDragStateChanged: onDragStateChanged
        )
    }

    func updateNSView(_ nsView: PermissionAppDragOverlayNSView, context: Context) {
        nsView.bundleURL = bundleURL
        nsView.onDragStateChanged = onDragStateChanged
    }
}

/// Warm-branded floating companion content docked beside System Settings.
struct PermissionCompanionHUDView: View {
    @Environment(\.colorScheme) private var colorScheme
    let coordinator: PermissionCompanionCoordinator
    var revision: UInt64 = 0

    var body: some View {
        if let target = coordinator.activeTarget {
            VStack(alignment: .leading, spacing: 10) {
                headerRow(for: target)
                bodyContent(for: target)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(SetupChromeColor.sheet(for: colorScheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(SetupChromeColor.hairline2(for: colorScheme), lineWidth: 1.5)
            )
        }
    }

    private func headerRow(for target: PermissionCompanionTarget) -> some View {
        let detail = detailText(for: target)
        return HStack(alignment: detail == nil ? .center : .top, spacing: 10) {
            Button {
                coordinator.returnToSolstone()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(SetupChromeColor.ink(for: colorScheme))
                    .frame(width: 30, height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(SetupChromeColor.card(for: colorScheme))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(SetupChromeColor.hairline2(for: colorScheme), lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .help(MacStrings.macos_companion_back())
            .accessibilityLabel(MacStrings.macos_companion_back())

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if coordinator.grantState.isGranted {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(SetupChromeColor.successDot(for: colorScheme))
                            .accessibilityHidden(true)
                    } else if shouldShowDragChip(for: target) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(SetupChromeColor.solOrange)
                            .accessibilityHidden(true)
                    }
                    Text(titleText(for: target))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(SetupChromeColor.ink(for: colorScheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let detail = detailText(for: target) {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(SetupChromeColor.softInk(for: colorScheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                coordinator.closeFromPanel()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(SetupChromeColor.faintInk(for: colorScheme))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(MacStrings.macos_desktopshellviews_close())
        }
    }

    @ViewBuilder
    private func bodyContent(for target: PermissionCompanionTarget) -> some View {
        switch coordinator.grantState {
        case .granted(let requiresRestart):
            HStack(spacing: 8) {
                if requiresRestart {
                    Button(MacStrings.macos_companion_reopensolstone()) {
                        coordinator.triggerReopenSolstone()
                    }
                    .buttonStyle(SetupPrimaryButtonStyle())
                } else {
                    Button(MacStrings.macos_companion_returntosolstone()) {
                        coordinator.returnToSolstone()
                    }
                    .buttonStyle(SetupPrimaryButtonStyle())
                }
            }

        case .accessibilityProgress(_, let browsers):
            if !browsers.isEmpty {
                browserChecklist(browsers)
            }

        case .pending:
            if shouldShowDragChip(for: target) {
                draggableAppChip
            } else if !coordinator.osMode.supportsPrivacyListDrag && target.supportsCopyAppPathOn273 {
                copyPathRow
            }
        }
    }

    private func shouldShowDragChip(for target: PermissionCompanionTarget) -> Bool {
        coordinator.osMode.supportsPrivacyListDrag && target.supportsLegacyDrag
    }

    private var draggableAppChip: some View {
        let icon = NSWorkspace.shared.icon(forFile: coordinator.appBundleURL.path)
        return HStack(spacing: 10) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
            Text(MacStrings.macos_about_solstone())
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(SetupChromeColor.ink(for: colorScheme))
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                Text(MacStrings.macos_companion_dragchip_hint())
                Image(systemName: "arrow.up")
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(SetupChromeColor.orangeText(for: colorScheme))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(SetupChromeColor.card(for: colorScheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(SetupChromeColor.solOrange, lineWidth: 1.5)
        )
        .overlay {
            PermissionAppDragOverlay(
                bundleURL: coordinator.appBundleURL,
                onDragStateChanged: { dragging in
                    coordinator.setDraggingChip(dragging)
                }
            )
        }
    }

    private var copyPathRow: some View {
        HStack(spacing: 10) {
            Button {
                coordinator.copyAppPath()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: coordinator.pathCopiedFeedback ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11.5, weight: .semibold))
                    Text(coordinator.pathCopiedFeedback
                         ? MacStrings.macos_about_copied()
                         : MacStrings.macos_companion_copyapppath())
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .foregroundStyle(SetupChromeColor.ink(for: colorScheme))
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(SetupChromeColor.card(for: colorScheme))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(SetupChromeColor.hairline2(for: colorScheme), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)

            Text(MacStrings.macos_companion_copyapppath_hint())
                .font(.system(size: 11.5))
                .foregroundStyle(SetupChromeColor.faintInk(for: colorScheme))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func browserChecklist(_ browsers: [PermissionCompanionBrowserPill]) -> some View {
        DiscoveryFlowLayout(spacing: 7, lineSpacing: 7) {
            ForEach(browsers) { pill in
                let browserName = UICopy.formattedBrowserList([pill.browser])
                HStack(spacing: 5) {
                    Image(systemName: pill.allowed ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(
                            pill.allowed
                                ? SetupChromeColor.successDot(for: colorScheme)
                                : SetupChromeColor.faintInk(for: colorScheme)
                        )
                        .accessibilityHidden(true)
                    Text(browserName)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .foregroundStyle(
                            pill.allowed
                                ? SetupChromeColor.successInk(for: colorScheme)
                                : SetupChromeColor.ink(for: colorScheme)
                        )
                }
                .fixedSize()
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(
                            pill.allowed
                                ? SetupChromeColor.successDot(for: colorScheme).opacity(colorScheme == .dark ? 0.2 : 0.14)
                                : SetupChromeColor.card(for: colorScheme)
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(
                            pill.allowed
                                ? SetupChromeColor.successDot(for: colorScheme)
                                : SetupChromeColor.hairline2(for: colorScheme),
                            lineWidth: 1
                        )
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(
                    pill.allowed
                        ? MacStrings.macos_companion_browser_allowed_a11y(browserName)
                        : MacStrings.macos_companion_browser_pending_a11y(browserName)
                )
            }
        }
    }

    private func titleText(for target: PermissionCompanionTarget) -> String {
        switch coordinator.grantState {
        case .granted:
            switch target {
            case .screenRecording: return MacStrings.macos_companion_screen_allowed_title()
            case .systemAudio: return MacStrings.macos_companion_systemaudio_allowed_title()
            case .accessibility:
                if coordinator.osMode.usesPerAppAccessibilityOverride {
                    return MacStrings.macos_companion_accessibility_allowed_title()
                }
                let listName = UICopy.Websites.accessibilityName(
                    macOS: coordinator.osMode.operatingSystemVersion
                )
                return MacStrings.macos_companion_accessibility_legacy_allowed_title(listName)
            case .microphone: return MacStrings.macos_companion_mic_allowed_title()
            case .photos: return MacStrings.macos_companion_photos_allowed_title()
            case .filesAndFolders, .automation:
                return MacStrings.macos_companion_returntosolstone()
            }
        case .accessibilityProgress(let listed, let browsers):
            if listed {
                let missing = browsers.filter { !$0.allowed }.map(\.browser)
                if !missing.isEmpty {
                    return MacStrings.macos_companion_accessibility_browsers_title(
                        UICopy.formattedBrowserList(missing)
                    )
                }
            }
            return MacStrings.macos_companion_accessibility_add_title()
        case .pending:
            switch target {
            case .screenRecording:
                return coordinator.osMode.supportsPrivacyListDrag
                    ? MacStrings.macos_companion_screen_drag_title()
                    : MacStrings.macos_companion_screen_picker_title()
            case .systemAudio:
                return coordinator.osMode.supportsPrivacyListDrag
                    ? MacStrings.macos_companion_systemaudio_drag_title()
                    : MacStrings.macos_companion_systemaudio_picker_title()
            case .accessibility:
                return coordinator.osMode.supportsPrivacyListDrag
                    ? MacStrings.macos_companion_accessibility_drag_title()
                    : MacStrings.macos_companion_accessibility_add_title()
            case .microphone:
                return MacStrings.macos_companion_mic_title()
            case .filesAndFolders:
                return MacStrings.macos_companion_files_title()
            case .photos:
                return MacStrings.macos_companion_photos_title()
            case .automation:
                return MacStrings.macos_companion_automation_title()
            }
        }
    }

    private func detailText(for target: PermissionCompanionTarget) -> String? {
        switch coordinator.grantState {
        case .granted(let requiresRestart):
            switch target {
            case .screenRecording:
                guard requiresRestart else { return MacStrings.macos_companion_continue_detail() }
                return coordinator.screenSourceIsOff
                    ? MacStrings.macos_companion_screen_allowed_detail_screenoff()
                    : MacStrings.macos_companion_screen_allowed_detail()
            case .systemAudio, .accessibility:
                return MacStrings.macos_companion_continue_detail()
            case .microphone, .photos, .filesAndFolders, .automation:
                return nil
            }
        case .accessibilityProgress(let listed, _):
            return listed
                ? MacStrings.macos_companion_accessibility_browsers_detail()
                : MacStrings.macos_companion_accessibility_add_detail()
        case .pending:
            switch target {
            case .screenRecording:
                return coordinator.osMode.supportsPrivacyListDrag
                    ? MacStrings.macos_companion_screen_drag_detail()
                    : MacStrings.macos_companion_screen_picker_detail()
            case .systemAudio:
                return coordinator.osMode.supportsPrivacyListDrag
                    ? MacStrings.macos_companion_systemaudio_drag_detail()
                    : MacStrings.macos_companion_systemaudio_picker_detail()
            case .accessibility:
                if coordinator.osMode.supportsPrivacyListDrag {
                    let listName = UICopy.Websites.accessibilityName(
                        macOS: coordinator.osMode.operatingSystemVersion
                    )
                    return MacStrings.macos_companion_accessibility_drag_detail(listName)
                }
                return MacStrings.macos_companion_accessibility_add_detail()
            case .microphone, .filesAndFolders, .photos, .automation:
                return nil
            }
        }
    }
}
