// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AVFoundation
import SetupChrome
import SwiftUI

struct GlowSettings: View {
    let app: AppState
    @Bindable var controller: GlowController
    let permissions: () -> Void
    @State private var mics = [AudioInputDevice]()
    @State private var denied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(MacStrings.macos_glow_settings_title()).font(.title2.bold())
            if controller.bundle == nil {
                Text(MacStrings.macos_glow_state_notready())
                if controller.canRetry { Button(MacStrings.macos_desktop_shared_copy_tryagain()) { controller.wake() } }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(MacStrings.macos_glow_settings_scene_heading()).font(.headline)
                HStack {
                    ForEach(GlowScene.allCases, id: \.self) { scene in
                        sceneCard(scene)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(MacStrings.macos_glow_settings_sensitivity_heading()).font(.headline)
                HStack {
                    Slider(value: $controller.sensitivity, in: 0.5...8, step: 0.5)
                        .accessibilityLabel(MacStrings.macos_glow_settings_sensitivity_heading())
                    Text(controller.sensitivity, format: .number).monospacedDigit()
                }
                Text(MacStrings.macos_glow_settings_sensitivity_help()).foregroundStyle(.secondary)
                if controller.sensitivity != 3 {
                    Button(MacStrings.macos_glow_settings_sensitivity_reset()) { controller.sensitivity = 3 }
                }
            }
            inputs
            if let shortcut = controller.shortcut { shortcutControl(shortcut) }
            Button(MacStrings.macos_glow_settings_guide_button()) { GlowWindow.show(app, guide: true) }
                .disabled(controller.bundle == nil)
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasConnectedNotification)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification)) { _ in refresh() }
    }

    private func refresh() {
        mics = MicrophoneMonitor.listInputDevices()
        denied = [.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .audio))
    }

    private var inputs: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(MacStrings.macos_glow_settings_inputs_heading()).font(.headline)
            Picker(MacStrings.macos_glow_settings_mic_label(), selection: $controller.micUID) {
                Text(MacStrings.macos_glow_settings_mic_default()).tag("")
                ForEach(mics, id: \.uid) { Text($0.name).tag($0.uid) }
                if !controller.micUID.isEmpty && !mics.contains(where: { $0.uid == controller.micUID }) {
                    Text(MacStrings.macos_glow_settings_mic_selectedmissing(controller.micName)).tag(controller.micUID)
                }
            }
            .onChange(of: controller.micUID) { _, id in
                controller.micName = mics.first(where: { $0.uid == id })?.name ?? ""
            }
            if denied {
                Text(MacStrings.macos_glow_settings_mic_denied())
                Button(MacStrings.macos_glow_settings_openossettings(), action: permissions)
            } else if mics.isEmpty { Text(MacStrings.macos_glow_settings_mic_none()) }
        }
    }

    private func shortcutControl(_ shortcut: PauseShortcutController) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(MacStrings.macos_glow_settings_shortcut_heading()).font(.headline)
            Text(MacStrings.macos_glow_settings_shortcut_help()).foregroundStyle(.secondary)
            HStack {
                if shortcut.isCapturing {
                    Text(UICopy.SHORTCUT_PRESS)
                    Button(UICopy.SHORTCUT_CANCEL) { shortcut.cancelCapture() }
                } else if let chord = shortcut.state.chord {
                    Button(chord.displayString) { shortcut.beginCapture() }
                    Button(UICopy.SHORTCUT_CLEAR) { shortcut.clear() }
                } else {
                    Button(UICopy.SHORTCUT_SET) { shortcut.beginCapture() }
                    Text(UICopy.SHORTCUT_OFF).foregroundStyle(.secondary)
                }
            }
            if let error = shortcut.captureErrorMessage { Text(error) }
            else if case .conflict = shortcut.state { Text(UICopy.SHORTCUT_ERROR_CONFLICT) }
            else if case .unavailable = shortcut.state { Text(UICopy.SHORTCUT_ERROR_UNAVAILABLE) }
        }
    }

    private func sceneCard(_ scene: GlowScene) -> some View {
        let selected = controller.scene == scene
        return Button { controller.scene = scene } label: {
            VStack(alignment: .leading, spacing: 7) {
                Image(nsImage: preview(scene)).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 8))
                HStack {
                    Text(scene == .stars ? MacStrings.macos_glow_settings_scene_stars() : MacStrings.macos_glow_settings_scene_garden())
                    Spacer()
                    if selected { Image(systemName: "checkmark").foregroundStyle(SetupChromeColor.solOrange) }
                }
            }
            .padding(8)
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(selected ? SetupChromeColor.solOrange : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func preview(_ scene: GlowScene) -> NSImage {
        guard let url = Bundle.module.url(forResource: scene.rawValue, withExtension: "png", subdirectory: "Resources/Glow"),
              let image = NSImage(contentsOf: url) else { return NSImage() }
        return image
    }
}
