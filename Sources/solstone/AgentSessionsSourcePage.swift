// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import SetupChrome
import SwiftUI

extension SettingsView {
    @ViewBuilder
    func agentSessionPage(for source: DeckSource) -> some View {
        let inputs = appState.deckInputs
        let tile = deriveDeckTile(source, inputs)
        let status = inputs.agentSessions.status(for: source)
        let busy = status.busy || appState.agentSessionsInFlight.contains(source.wireSlug)

        VStack(alignment: .leading, spacing: 16) {
            paneHeader(source.label, systemImage: source.systemImage)
            agentSessionVerdict(tile, busy: busy)

            if status.error {
                VStack(alignment: .leading, spacing: 10) {
                    Text(AgentSessionsCopy.trouble(for: source))
                        .font(.callout)
                        .foregroundStyle(DeckStyle.attentionInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier(AXID.Settings.Sources.agentSessionsTrouble)

                    if status.pending > 0 {
                        Text(AgentSessionsCopy.waiting(status.pending))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier(AXID.Settings.Sources.agentSessionsWaiting)
                    }

                    if status.enabled {
                        HStack(spacing: 8) {
                            Button(AgentSessionsCopy.tryAgain) {
                                Task { await appState.setAgentSessions(source.wireSlug, action: "on") }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(busy)
                            .accessibilityIdentifier(AXID.Settings.Sources.agentSessionsRetry)

                            Button(AgentSessionsCopy.turnOff) {
                                Task { await appState.setAgentSessions(source.wireSlug, action: "off") }
                            }
                            .buttonStyle(.bordered)
                            .disabled(busy)
                            .accessibilityIdentifier(AXID.Settings.Sources.agentSessionsTurnOff)
                        }
                    }
                }
            } else {
                if busy && !inputs.ownerPaused && !inputs.agentSyncPaused {
                    Text(
                        status.enabled
                            ? AgentSessionsCopy.checkingDetail(for: source)
                            : AgentSessionsCopy.importingDetail(for: source)
                    )
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(AXID.Settings.Sources.agentSessionsProgress)
                }

                if (status.enabled || status.busy || status.pending > 0) && (inputs.ownerPaused || inputs.agentSyncPaused) {
                    Text(AgentSessionsCopy.paused)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier(AXID.Settings.Sources.agentSessionsPaused)
                }

                if status.pending > 0 {
                    Text(AgentSessionsCopy.waiting(status.pending))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier(AXID.Settings.Sources.agentSessionsWaiting)
                }
            }

            Text(AgentSessionsCopy.takesIn(for: source))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text(AgentSessionsCopy.automationWarning(for: source))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.04))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                )
                .accessibilityIdentifier(AXID.Settings.Sources.agentSessionsWarning)

            if !status.enabled {
                VStack(alignment: .leading, spacing: 10) {
                    Text(AgentSessionsCopy.choiceHelper)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 8) {
                        Button(AgentSessionsCopy.keepOn) {
                            Task { await appState.setAgentSessions(source.wireSlug, action: "on") }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(busy)
                        .accessibilityIdentifier(AXID.Settings.Sources.agentSessionsKeepOn)

                        Button(AgentSessionsCopy.importOnce) {
                            Task { await appState.setAgentSessions(source.wireSlug, action: "once") }
                        }
                        .buttonStyle(.bordered)
                        .disabled(busy)
                        .accessibilityIdentifier(AXID.Settings.Sources.agentSessionsImportOnce)

                        if status.busy || status.pending > 0 {
                            Button(AgentSessionsCopy.turnOff) {
                                Task { await appState.setAgentSessions(source.wireSlug, action: "off") }
                            }
                            .disabled(appState.agentSessionsInFlight.contains(source.wireSlug))
                        }
                    }
                }
            }

            Divider()
            Text(AgentSessionsCopy.staysInJournal)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .tint(SetupChromeColor.solOrange)
        .groupBoxStyle(PageGroupBoxStyle())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AXID.Deck.page(source))
        .onAppear { appState.markSettingsTabVisited(.sources) }
    }

    private func agentSessionVerdict(_ tile: DeckTile, busy: Bool) -> some View {
        HStack(spacing: 8) {
            DeckStateLine(state: tile.state)
            Spacer()
            if let on = tile.switchOn {
                Toggle(tile.source.label, isOn: Binding(get: { on }, set: { switchSource(tile.source, on: $0) }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .tint(SetupChromeColor.solOrange)
                    .disabled(busy || tile.switchDisabled)
                    .accessibilityLabel(tile.source.label)
                    .accessibilityValue(tile.state.word)
                    .accessibilityIdentifier(AXID.Deck.pageSwitch(tile.source))
            }
        }
    }
}
