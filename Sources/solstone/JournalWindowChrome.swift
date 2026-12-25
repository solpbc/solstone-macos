// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import SetupChrome
import SwiftUI

/// What the journal page and its window say to each other about the window itself. The names are
/// the journal's own (`contracts/journal-web-host/window-host-contract.json`).
enum JournalWindowWords {
    static let property = "window"
    static let event = "solstone-journal-window"
    static let menu = "window.menu"
    static let escape = "window.escape"
    static let types = [menu, escape]
    static let version = 1
    static let menuMax = 9
    static let labelMax = 64

    /// A page that knows about its window says so in its document's `Content-Type`.
    static func areSpoken(inContentType value: String?) -> Bool {
        (value ?? "").split(separator: ";").dropFirst().contains {
            let part = $0.filter { !$0.isWhitespace && $0 != "\"" }.lowercased()
            return part == "solstone-window=1"
        }
    }
}

/// The room the buttons at the top of the journal window take, in points. The page keeps a
/// `strip` free across its whole width, and starts a side menu below `start` or `end`.
struct JournalWindowRoom: Equatable, Sendable {
    var strip: Int
    var start: Int
    var end = 0

    /// The title area of a window that hasn't been measured yet.
    static let titleArea: CGFloat = 28

    /// The window's own three buttons, in the title area the page runs under.
    static func window(titleArea: CGFloat = titleArea) -> Self {
        let strip = Int(titleArea.rounded(.up))
        return Self(strip: strip, start: max(34, strip + 2))
    }

    /// The app's X and arrows.
    static let fullScreen = Self(strip: 28, start: 46)

    var message: [String: Any] {
        ["version": JournalWindowWords.version, "strip": strip, "start": start, "end": end]
    }
}

/// One view of the page's side menu.
struct JournalMenuView: Equatable, Sendable {
    let id: String
    let label: String

    /// The views in a `window.menu` message, or nil when it isn't one.
    static func views(in message: [String: Any]) -> [Self]? {
        guard message["version"] as? Int == JournalWindowWords.version,
              let items = message["items"] as? [[String: Any]], items.count <= JournalWindowWords.menuMax
        else { return nil }
        let views = items.compactMap { item -> Self? in
            guard let id = item["id"] as? String, !id.isEmpty, id.utf8.count <= 128,
                  let text = item["label"] as? String, text.utf8.count <= 512 else { return nil }
            let label = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !label.isEmpty, label.count <= JournalWindowWords.labelMax else { return nil }
            return Self(id: id, label: label)
        }
        return views.count == items.count ? views : nil
    }
}

/// The journal window without a bar: the page runs under the clear title area, a strip of the
/// app's own there moves the window, and in full screen the app draws the way out.
@MainActor @Observable
final class JournalWindowChrome {
    private(set) var isFullScreen = false
    private(set) var titleArea = JournalWindowRoom.titleArea
    @ObservationIgnored var onChange: @MainActor () -> Void = {}
    @ObservationIgnored private weak var window: NSWindow?
    @ObservationIgnored private var tokens: [any NSObjectProtocol] = []
    @ObservationIgnored private var bar: [NSKeyValueObservation] = []

    var room: JournalWindowRoom { isFullScreen ? .fullScreen : .window(titleArea: titleArea) }

    func adopt(_ window: NSWindow) {
        Self.clearBar(of: window)
        // One that opens while the app is still only in the menu bar couldn't fill the screen.
        window.collectionBehavior.subtract([.fullScreenNone, .fullScreenAuxiliary])
        window.collectionBehavior.insert(.fullScreenPrimary)
        guard self.window !== window else { return }
        // SwiftUI puts its bar back when the window gets the focus again.
        bar = [
            window.observe(\.titlebarAppearsTransparent) { window, _ in MainActor.assumeIsolated { Self.clearBar(of: window) } },
            window.observe(\.titleVisibility) { window, _ in MainActor.assumeIsolated { Self.clearBar(of: window) } },
            // The system can refuse full screen after saying it will start. Only the style tells.
            window.observe(\.styleMask) { [weak self] window, _ in
                MainActor.assumeIsolated { self?.note(fullScreen: window.styleMask.contains(.fullScreen)) }
            },
        ]
        tokens.forEach(NotificationCenter.default.removeObserver)
        self.window = window
        tokens = [
            observe(NSWindow.didEnterFullScreenNotification, window) { $0.settle() },
            observe(NSWindow.didExitFullScreenNotification, window) { $0.settle() },
            observe(NSWindow.willCloseNotification, window) { $0.note(fullScreen: false) },
        ]
        settle()
    }

    /// Reads the title area too, which only holds still outside the full-screen animation.
    private func settle() {
        guard let window else { return }
        let fullScreen = window.styleMask.contains(.fullScreen)
        let height = window.frame.height - window.contentLayoutRect.height
        note(fullScreen: fullScreen, titleArea: !fullScreen && height > 0 ? height : nil)
    }

    private static func clearBar(of window: NSWindow) {
        if !window.styleMask.contains(.fullSizeContentView) { window.styleMask.insert(.fullSizeContentView) }
        if !window.titlebarAppearsTransparent { window.titlebarAppearsTransparent = true }
        if window.titleVisibility != .hidden { window.titleVisibility = .hidden }
    }

    private func observe(
        _ name: Notification.Name, _ window: NSWindow, _ change: @escaping @MainActor (JournalWindowChrome) -> Void
    ) -> any NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { change(self) } }
        }
    }

    private func note(fullScreen: Bool, titleArea height: CGFloat? = nil) {
        let before = room
        isFullScreen = fullScreen
        if let height { titleArea = height }
        if room != before { onChange() }
    }

    func close() { window?.performClose(nil) }

    func leaveFullScreen() {
        guard let window, window.styleMask.contains(.fullScreen) else { return }
        window.toggleFullScreen(nil)
    }

    /// The page has no way back: a stray one would lose what the owner is typing.
    static func removeNavigation(from menu: NSMenu) {
        let navigation = ["WKMenuItemIdentifierGoBack", "WKMenuItemIdentifierGoForward", "WKMenuItemIdentifierReload"]
        for item in menu.items where navigation.contains(item.identifier?.rawValue ?? "") { menu.removeItem(item) }
        var afterSeparator = true
        for item in menu.items {
            if item.isSeparatorItem && afterSeparator { menu.removeItem(item) }
            else { afterSeparator = item.isSeparatorItem }
        }
        if let last = menu.items.last, last.isSeparatorItem { menu.removeItem(last) }
    }
}

/// The clear strip above the page. The system's title area lets a press through to the page
/// once that runs under it, so this takes the press. It works while the page hangs.
struct JournalWindowStrip: NSViewRepresentable {
    final class Strip: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard event.clickCount == 2 else {
                window?.performDrag(with: event)
                return
            }
            // What the owner chose for a double-click on a title bar.
            switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
            case "None": break
            case "Minimize": window?.performMiniaturize(nil)
            default: window?.performZoom(nil)
            }
        }

        // Nothing in the page is under here to open a menu for.
        override func rightMouseDown(with event: NSEvent) {}
    }

    func makeNSView(context: Context) -> Strip { Strip() }
    func updateNSView(_ view: Strip, context: Context) {}
}

/// In full screen the window's own buttons hide, so these two stay in view.
struct JournalFullScreenButtons: View {
    let chrome: JournalWindowChrome
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 6) {
            button("xmark", MacStrings.macos_desktopshellviews_close()) { chrome.close() }
            button("arrow.down.right.and.arrow.up.left", MacStrings.macos_journalwindow_exitfullscreen()) {
                chrome.leaveFullScreen()
            }
        }
        .padding(.leading, 10)
        .padding(.top, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea()
    }

    private func button(_ symbol: String, _ name: String, action: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9)
        return Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(SetupChromeColor.ink(for: scheme))
                .frame(width: 32, height: 32)
                .background(SetupChromeColor.sheet(for: scheme), in: shape)
                .overlay { shape.strokeBorder(SetupChromeColor.hairline(for: scheme)) }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel(name)
    }
}

/// The keys Home and the journal window share. The page would otherwise get them first, and one
/// that hangs would never hand them on.
enum JournalWindowKey: Equatable {
    case view(Int)
    case home
    /// The system's own menu item only answers to the globe key.
    case fullScreen
    /// The main menu has this one.
    case menu

    static func of(
        characters: String?, keyCode: UInt16, modifiers: NSEvent.ModifierFlags, in scene: SolstoneSceneID
    ) -> Self? {
        let held = modifiers.intersection([.command, .control, .option, .shift])
        var key = characters?.lowercased()
        // By its place on a keyboard that types other letters.
        if key?.allSatisfy(\.isASCII) != true { key = [3: "f", 13: "w", 46: "m"][keyCode] }
        if held == [.command, .control] { return scene == .journal && key == "f" ? .fullScreen : nil }
        guard held == .command else { return nil }
        // By the key's place too: a French digit row types digits only with shift.
        let row: [UInt16] = [29, 18, 19, 20, 21, 23, 22, 26, 28, 25]
        let digit = key.flatMap { "0123456789".contains($0) && $0.count == 1 ? Int($0) : nil } ?? row.firstIndex(of: keyCode)
        if let digit { return digit == 0 ? .home : .view(digit) }
        return scene == .journal && (key == "w" || key == "m") ? .menu : nil
    }

    @MainActor private static var monitor: Any?

    @MainActor static func watch(_ appState: AppState) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak appState] event in
            // Setup runs in Home's window, and the shortcut recorder there takes every key.
            guard let appState, let window = event.window, window.attachedSheet == nil, window.sheetParent == nil,
                  !appState.shortcutController.isCapturing,
                  let scene = SolstoneSceneID.matching(windowIdentifier: window.identifier?.rawValue),
                  scene == .journal || scene == .settings && appState.setupModel.phase == nil,
                  let key = of(characters: event.charactersIgnoringModifiers, keyCode: event.keyCode,
                               modifiers: event.modifierFlags, in: scene)
            else { return event }
            // The page doesn't see these keys, and it counts use for its own lock.
            if scene == .journal { appState.dashboardLock.tileActivity() }
            switch key {
            case .view(let number):
                if !event.isARepeat { appState.openJournalView(number) }
            case .home:
                NotificationCenter.default.post(name: .openSettingsWindow, object: nil)
                orderSolstoneSettingsWindowFront()
            case .fullScreen:
                if !event.isARepeat { window.toggleFullScreen(nil) }
            case .menu:
                return NSApp.mainMenu?.performKeyEquivalent(with: event) == true ? nil : event
            }
            return nil
        }
    }
}

/// The page's side menu in the View menu, by number.
struct JournalViewMenu: View {
    let appState: AppState

    var body: some View {
        let views = appState.journalMenuViews
        ForEach(Array(views.enumerated()), id: \.offset) { index, view in
            Button(view.label) {
                // The keys only count in Home and the journal, where they never get this far. In a
                // web tile, under a sheet or in setup they still reach the menu.
                if let event = NSApp.currentEvent, event.type == .keyDown, event.modifierFlags.contains(.command) { return }
                appState.openJournalView(index + 1)
            }
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
        }
        if !views.isEmpty { Divider() }
    }
}
