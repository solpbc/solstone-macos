// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import ObjectiveC
import SwiftUI

@MainActor
private final class SetupWindowMemory {
    let styleMask: NSWindow.StyleMask
    let contentMinSize: NSSize
    var appliedInitialSetupSize: Bool = false

    init(window: NSWindow) {
        self.styleMask = window.styleMask
        self.contentMinSize = window.contentMinSize
    }
}

@MainActor
private var setupWindowMemoryKey: UInt8 = 0

enum SetupSettingsWindowConfigurator {
    @MainActor
    static func apply(setupShowing: Bool, groundChrome: Bool = false, to window: NSWindow) {
        if setupShowing {
            let memory: SetupWindowMemory
            if let existing = objc_getAssociatedObject(window, &setupWindowMemoryKey) as? SetupWindowMemory {
                memory = existing
            } else {
                memory = SetupWindowMemory(window: window)
                objc_setAssociatedObject(window, &setupWindowMemoryKey, memory, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            }

            window.title = UICopy.SETUP_WINDOW_TITLE
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.styleMask.insert(.fullSizeContentView)
            window.contentMinSize = NSSize(width: 880, height: 580)

            if !memory.appliedInitialSetupSize {
                let currentContentRect = window.contentRect(forFrameRect: window.frame)
                if currentContentRect.width < 880 || currentContentRect.height < 580 {
                    window.setContentSize(NSSize(width: 880, height: 580))
                }
                memory.appliedInitialSetupSize = true
            }
        } else {
            window.title = MacStrings.macos_about_solstone()
            if let memory = objc_getAssociatedObject(window, &setupWindowMemoryKey) as? SetupWindowMemory {
                window.styleMask = memory.styleMask
                // Settings' own title bar: opaque, title shown. These are not read back from
                // the window when setup first shows, because SwiftUI may already have hidden the
                // title for the setup window by then, and Settings would keep it hidden.
                window.titlebarAppearsTransparent = false
                window.titleVisibility = .visible
                memory.appliedInitialSetupSize = false
            }
            window.contentMinSize = NSSize(width: 390, height: 560)
            if groundChrome {
                // The ground runs to the top edge: the title bar takes no band of its own, and
                // the title stays for the Window menu and app switchers only.
                window.styleMask.insert(.fullSizeContentView)
                window.titlebarAppearsTransparent = true
                window.titleVisibility = .hidden
            }
        }
    }
}

struct SetupSettingsWindowInstaller: NSViewRepresentable {
    let setupShowing: Bool
    var groundChrome = false

    func makeNSView(context: Context) -> SetupSettingsWindowHostView {
        let view = SetupSettingsWindowHostView()
        view.apply(setupShowing: setupShowing, groundChrome: groundChrome)
        return view
    }

    func updateNSView(_ nsView: SetupSettingsWindowHostView, context: Context) {
        nsView.apply(setupShowing: setupShowing, groundChrome: groundChrome)
    }
}

final class SetupSettingsWindowHostView: NSView {
    private(set) var groundChrome = false
    private(set) var setupShowing = false
    private weak var lastAppliedWindow: NSWindow?
    private var lastAppliedConfig: (setupShowing: Bool, groundChrome: Bool)?

    internal var applyConfigurator: @MainActor (Bool, Bool, NSWindow) -> Void = { setupShowing, groundChrome, window in
        SetupSettingsWindowConfigurator.apply(setupShowing: setupShowing, groundChrome: groundChrome, to: window)
    }

    func apply(setupShowing: Bool, groundChrome: Bool) {
        self.setupShowing = setupShowing
        self.groundChrome = groundChrome
        applyIfNeeded()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else {
            lastAppliedWindow = nil
            lastAppliedConfig = nil
            return
        }
        applyIfNeeded()
    }

    private func applyIfNeeded() {
        guard let window else { return }
        if lastAppliedWindow === window,
           let last = lastAppliedConfig,
           last.setupShowing == setupShowing,
           last.groundChrome == groundChrome {
            return
        }
        lastAppliedWindow = window
        lastAppliedConfig = (setupShowing, groundChrome)
        applyConfigurator(setupShowing, groundChrome, window)
    }
}
