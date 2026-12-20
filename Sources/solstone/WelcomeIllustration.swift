// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import SetupChrome
import SwiftUI

/// The vector layers share a 325 × 187 artboard. Only the dots move between
/// the device and book. The last frame is also the reduced-motion still.
struct WelcomeIllustration: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var frameTime: TimeInterval?
    @State private var start: Date?
    @State private var replay = 0

    var body: some View {
        VStack(spacing: 0) {
            TimelineView(.animation(minimumInterval: 1 / 60, paused: self.start == nil || self.reduceMotion)) { tick in
                let time = self.start.map { tick.date.timeIntervalSince($0) } ?? 5
                self.scene(self.reduceMotion ? 5 : self.frameTime ?? time)
            }
            .aspectRatio(325 / 187, contentMode: .fit)
            .accessibilityHidden(true)
            .overlay(alignment: .topTrailing) {
                if !self.reduceMotion {
                    Button {
                        self.replay += 1
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 19, weight: .semibold))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                    .accessibilityLabel(MacStrings.macos_local_replay())
                    .accessibilityIdentifier(AXID.Settings.Setup.Journal.replay)
                }
            }
            HStack(alignment: .top, spacing: 8) {
                Text(MacStrings.macos_desktopstatuspane_onthisdevice()).frame(maxWidth: .infinity)
                Text(MacStrings.macos_local_injournal()).frame(maxWidth: .infinity)
            }
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(SetupChromeColor.softInk(for: scheme))
            .multilineTextAlignment(.center)
        }
        .frame(maxWidth: 410)
        .task(id: self.replay) {
            guard self.frameTime == nil, !self.reduceMotion else { return }
            self.start = Date()
            try? await Task.sleep(for: .milliseconds(4_200))
            if !Task.isCancelled { self.start = nil }
        }
    }

    static let layers: [String: NSImage] = {
        var images: [String: NSImage] = [:]
        for name in ["Desktop", "Sun", "First", "Second", "Third", "Book", "Ink"] {
            if let url = Bundle.module.url(forResource: name, withExtension: "svg", subdirectory: "Resources/Welcome") {
                images[name] = NSImage(contentsOf: url)
            }
        }
        return images
    }()

    @ViewBuilder
    private func layer(_ name: String) -> some View {
        if let image = Self.layers[name] {
            Image(nsImage: image).resizable().scaledToFit()
        }
    }

    private func scene(_ time: Double) -> some View {
        GeometryReader { bounds in
            let unit = bounds.size.width / 325
            let rise = Self.fraction(time, 1.64, 2.74)
            let ink = Self.fraction(time, 2.37, 2.85)
            ZStack {
                self.layer("Desktop")
                self.layer("Sun").opacity(rise).offset(y: (1 - rise) * unit * 24)
                self.layer("Book").opacity(0.34 + 0.66 * Self.fraction(time, 1.64, 3.1))
                self.layer("Ink").opacity(ink).offset(y: (1 - ink) * unit * 4)
                ForEach(0..<3) { index in
                    let local = time - 0.26 * Double(index)
                    let wait = Self.fraction(local, 0.33, 0.84)
                    let flight = Self.fraction(local, 1.57, 2.77)
                    self.layer(["First", "Second", "Third"][index])
                        .opacity(wait)
                        .offset(y: (wait - 1) * 8 * unit)
                    Circle()
                        .fill(index == 2 ? Color(red: 0.306, green: 0.525, blue: 0.42) : SetupChromeColor.solOrange)
                        .frame(width: unit * 10, height: unit * 10)
                        .position(x: unit * (78 + flight * 132), y: unit * (111 - 34 * sin(.pi * flight)))
                        .opacity(Self.fraction(local, 1.57, 1.72) - Self.fraction(local, 2.77, 2.92))
                }
            }
        }
    }

    private static func fraction(_ time: Double, _ from: Double, _ to: Double) -> Double {
        let t = max(0, min(1, (time - from) / (to - from)))
        return t * t * (3 - 2 * t)
    }
}

struct WelcomeActionStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    let primary: Bool
    let welcome: Bool
    var quiet = false

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        if quiet {
            configuration.label
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(SetupChromeColor.orangeText(for: scheme))
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
                .opacity(configuration.isPressed ? 0.7 : 1)
        } else if welcome {
            let shape = RoundedRectangle(cornerRadius: 15)
            configuration.label
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(primary ? SetupChromeColor.primaryLabel : SetupChromeColor.ink(for: scheme))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(primary ? SetupChromeColor.solOrange : SetupChromeColor.sheet(for: scheme), in: shape)
                .overlay(shape.stroke(primary ? .clear : SetupChromeColor.hairline2(for: scheme)))
                .contentShape(shape)
                .opacity(configuration.isPressed ? 0.7 : 1)
        } else if primary {
            SetupPrimaryButtonStyle().makeBody(configuration: configuration)
        } else {
            SetupSecondaryButtonStyle().makeBody(configuration: configuration)
        }
    }
}
