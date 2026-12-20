// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import SetupChrome
import SwiftUI

/// A small, noninteractive dashboard, accompanied by the full written route.
/// Never request a real invitation from the example.
struct PairingDashboard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    var animate = true
    @State private var stage = 3

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(0..<4) { index in
                    Capsule()
                        .fill(SetupChromeColor.faintInk(for: colorScheme).opacity(colorScheme == .dark ? 0.34 : 0.25))
                        .frame(width: index % 2 == 0 ? 58 : 48, height: 6)
                }
                Text(MacStrings.macos_local_demonetwork())
                    .padding(7)
                    .background(
                        SetupChromeColor.solOrange.opacity(colorScheme == .dark ? 0.34 : 0.28),
                        in: RoundedRectangle(cornerRadius: 7)
                    )
                    .overlay(alignment: .bottomTrailing) { self.tap(self.stage == 0) }
            }
            .padding(10)
            .frame(maxHeight: .infinity)
            .background(SetupChromeColor.sheet(for: colorScheme))

            VStack(alignment: .leading, spacing: 10) {
                self.placeholder
                self.placeholder
                self.placeholder
                Text(MacStrings.macos_local_demodevices())
                Text(MacStrings.macos_local_demopair())
                    .foregroundStyle(SetupChromeColor.primaryLabel)
                    .padding(8)
                    .background(SetupChromeColor.solOrange, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(alignment: .bottomTrailing) { self.tap(self.stage == 2) }
            }
            .padding(12)
            .fixedSize(horizontal: false, vertical: true)
            .offset(y: self.stage == 0 ? 0 : -52)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipped()
        }
        .frame(maxWidth: 352, minHeight: 156, maxHeight: 156)
        .font(.system(size: 14, weight: .semibold))
        .foregroundStyle(SetupChromeColor.ink(for: colorScheme))
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .background(SetupChromeColor.footer(for: colorScheme))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(SetupChromeColor.hairline2(for: colorScheme), lineWidth: 1))
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        .task(id: self.reduceMotion) {
            guard self.animate, !self.reduceMotion else { self.stage = 3; return }
            self.stage = 0
            do {
                try await Task.sleep(for: .milliseconds(1_250))
                withAnimation(.easeInOut(duration: 0.75)) { self.stage = 1 }
                try await Task.sleep(for: .milliseconds(1_100))
                withAnimation { self.stage = 2 }
                try await Task.sleep(for: .milliseconds(1_150))
                withAnimation { self.stage = 3 }
            } catch { return }
        }
    }

    private var placeholder: some View {
        VStack(alignment: .leading, spacing: 8) {
            Capsule()
                .fill(SetupChromeColor.faintInk(for: colorScheme).opacity(colorScheme == .dark ? 0.42 : 0.32))
                .frame(width: 64, height: 6)
            Capsule()
                .fill(SetupChromeColor.faintInk(for: colorScheme).opacity(colorScheme == .dark ? 0.24 : 0.18))
                .frame(height: 5)
        }
        .padding(10)
        .frame(height: 42)
        .background(SetupChromeColor.card(for: colorScheme), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(SetupChromeColor.hairline(for: colorScheme), lineWidth: 0.5))
    }

    private func tap(_ visible: Bool) -> some View {
        Circle()
            .fill(SetupChromeColor.softInk(for: colorScheme))
            .frame(width: 18, height: 18)
            .overlay(Circle().stroke(SetupChromeColor.card(for: colorScheme), lineWidth: 2))
            .offset(x: 5, y: 5)
            .opacity(visible && !self.reduceMotion ? 1 : 0)
    }
}
