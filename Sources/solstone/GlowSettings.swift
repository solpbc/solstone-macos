// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AVFoundation
import SetupChrome
import SolstoneCore
import SwiftUI

/// Off only once the owner or a policy has refused it, never before macOS has asked.
enum GlowMicrophoneAccess {
    static func isOff(_ status: AVAuthorizationStatus) -> Bool {
        status == .denied || status == .restricted
    }
}

struct GlowSettings: View {
    @Environment(\.colorScheme) private var scheme
    @State private var replay = false
    @State private var listFailed = false
    @Bindable var controller: GlowController
    let permissions: () -> Void
    var queryDevices: () -> [AudioInputDevice]? = { MicrophoneMonitor.queryInputDevices() }
    var isMicrophoneDenied: () -> Bool = { GlowMicrophoneAccess.isOff(AVCaptureDevice.authorizationStatus(for: .audio)) }
    @State private var mics = [AudioInputDevice]()
    @State private var denied = false

    private var dark: Bool { scheme == .dark }
    private var orangeInk: Color { GlowPalette.orangeInk(dark: dark) }
    private var danger: Color { GlowPalette.danger(dark: dark) }
    private var sensitivityLabel: String {
        controller.sensitivity.formatted(.number.precision(.fractionLength(0...1))).latinDigits + "×"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(MacStrings.macos_glow_settings_title()).font(.title2.bold())
            if controller.preferencesUnavailable {
                Text(MacStrings.macos_glow_state_openfailed()).foregroundStyle(danger)
            } else if controller.bundle == nil {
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
                error(.scene)
            }
            .disabled(controller.preferencesUnavailable)
            VStack(alignment: .leading, spacing: 6) {
                Text(MacStrings.macos_glow_settings_sensitivity_heading()).font(.headline)
                HStack {
                    Slider(value: Binding(get: { controller.sensitivity }, set: { value in
                        controller.change(.sensitivity) { $0.sensitivity = value }
                    }), in: 0.5...8, step: 0.5)
                        .accessibilityLabel(MacStrings.macos_glow_settings_sensitivity_heading())
                        .accessibilityValue(sensitivityLabel)
                    Text(sensitivityLabel).monospacedDigit()
                }
                Text(MacStrings.macos_glow_settings_sensitivity_help()).foregroundStyle(.secondary)
                if controller.sensitivity != 3 {
                    Button(MacStrings.macos_glow_settings_sensitivity_reset()) { controller.change(.sensitivity) { $0.sensitivity = 3 } }
                }
                error(.sensitivity)
            }
            .disabled(controller.preferencesUnavailable)
            inputs
            if let shortcut = controller.shortcut {
                shortcutControl(shortcut).disabled(controller.preferencesUnavailable)
            }
            Button(MacStrings.macos_glow_settings_guide_button()) { replay = true }
                .sheet(isPresented: $replay) {
                    GlowGuide(context: .replay, microphoneDenied: denied) { replay = false; return true }
                        .onExitCommand { replay = false }
                        .allowsAppQuitWhilePresented()
                        .presentationBackground(.clear)
                }
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasConnectedNotification)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification)) { _ in refresh() }
    }

    @ViewBuilder private func error(_ field: GlowController.Field) -> some View {
        if controller.failedField == field {
            Text(MacStrings.macos_glow_settings_savefailed()).foregroundStyle(danger)
        }
    }

    private func refresh() {
        let devices = queryDevices()
        listFailed = devices == nil
        mics = devices ?? []
        denied = isMicrophoneDenied()
    }

    private var inputs: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(MacStrings.macos_glow_settings_inputs_heading()).font(.headline)
            if listFailed {
                Text(MacStrings.macos_glow_settings_mic_listfailed()).foregroundStyle(danger)
            } else {
                Picker(MacStrings.macos_glow_settings_mic_label(), selection: Binding(get: { controller.micUID }, set: { id in
                    controller.change(.microphone) {
                        $0.micUID = id
                        $0.micName = mics.first(where: { $0.uid == id })?.name ?? ""
                    }
                })) {
                    Text(MacStrings.macos_glow_settings_mic_default()).tag("")
                    ForEach(mics, id: \.uid) { Text($0.name).tag($0.uid) }
                    if !controller.micUID.isEmpty && !mics.contains(where: { $0.uid == controller.micUID }) {
                        Text(MacStrings.macos_glow_settings_mic_selectedmissing(controller.micName)).tag(controller.micUID)
                    }
                }
                .disabled(controller.preferencesUnavailable)
            }
            error(.microphone)
            if denied {
                Text(MacStrings.macos_glow_settings_mic_denied())
                Button(MacStrings.macos_glow_settings_openossettings(), action: permissions)
            } else if !listFailed && mics.isEmpty && controller.micUID.isEmpty { Text(MacStrings.macos_glow_settings_mic_none()) }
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
            error(.shortcut)
            if let error = shortcut.captureErrorMessage { Text(error).foregroundStyle(danger) }
            else if case .conflict = shortcut.state { Text(UICopy.SHORTCUT_ERROR_CONFLICT).foregroundStyle(danger) }
            else if case .unavailable = shortcut.state { Text(UICopy.SHORTCUT_ERROR_UNAVAILABLE).foregroundStyle(danger) }
        }
    }

    private func sceneCard(_ scene: GlowScene) -> some View {
        let selected = controller.scene == scene
        return Button { controller.change(.scene) { $0.scene = scene } } label: {
            VStack(alignment: .leading, spacing: 7) {
                Image(nsImage: preview(scene)).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 8))
                HStack {
                    Text(scene == .stars ? MacStrings.macos_glow_settings_scene_stars() : MacStrings.macos_glow_settings_scene_garden())
                    Spacer()
                    if selected { Image(systemName: "checkmark").foregroundStyle(orangeInk) }
                }
            }
            .padding(8)
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(selected ? orangeInk : SetupChromeColor.hairline2(for: scheme), lineWidth: selected ? 2 : 1)
            )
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
