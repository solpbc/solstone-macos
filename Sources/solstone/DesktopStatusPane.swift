// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import os
import SetupChrome
import SolstoneCore
import SwiftUI

/// Structural status-lead presentation derived from `JournalPill`, separated from view rendering
/// so unit tests can assert behavioral invariants without pinning localized copy strings.
struct DesktopStatusLeadPresentation: Equatable, Sendable {
    enum ConnectedLane: Equatable, Sendable {
        case caughtUp
        case nothingWaiting
        case holdsUncounted
    }

    var showsCount: Bool = false
    var count: Int = 0
    var showsWaitingCaption: Bool = false
    var showsConnectedLine: Bool = false
    var pulses: Bool = false
    var connectedLane: ConnectedLane? = nil

    var showsCaughtUpPillDot: Bool {
        connectedLane == .caughtUp || connectedLane == .nothingWaiting
    }

    var menuCaughtUpUnknown: Bool {
        connectedLane == .holdsUncounted || connectedLane == .nothingWaiting
    }

    static func resolve(
        _ pill: JournalPill,
        holdsUncountedMemories: Bool = false,
        showsNothingWaiting: Bool = false
    ) -> DesktopStatusLeadPresentation {
        switch pill {
        case .connected:
            let lane: ConnectedLane = if holdsUncountedMemories {
                .holdsUncounted
            } else if showsNothingWaiting {
                .nothingWaiting
            } else {
                .caughtUp
            }
            return DesktopStatusLeadPresentation(connectedLane: lane)
        case .syncing(let n):
            return DesktopStatusLeadPresentation(
                showsCount: n > 0,
                count: max(0, n),
                showsWaitingCaption: false,
                showsConnectedLine: false,
                pulses: true
            )
        case .waiting(let n):
            return DesktopStatusLeadPresentation(
                showsCount: n > 0,
                count: max(0, n),
                showsWaitingCaption: true,
                showsConnectedLine: true,
                pulses: false
            )
        case .syncPaused(let n), .confirmMark(let n), .pairAgain(let n), .blocked(let n):
            return DesktopStatusLeadPresentation(
                showsCount: n > 0,
                count: max(0, n),
                showsWaitingCaption: false,
                showsConnectedLine: false,
                pulses: false
            )
        default:
            return DesktopStatusLeadPresentation()
        }
    }
}

/// Filters `what is waiting` rows and resolves single-import-row deduplication against
/// `AXID.Deck.importStatusRow` when imports need review or owner action.
struct DesktopStatusWaitingPresentation: Equatable, Sendable {
    var visibleWaitingSources: [StatusWaitingSource]
    var showsActionableImportRow: Bool

    static func resolve(
        hasJournal: Bool,
        waitingSources: [StatusWaitingSource],
        readyToReviewCount: Int,
        importHasFault: Bool
    ) -> DesktopStatusWaitingPresentation {
        let actionableImport = hasJournal && (readyToReviewCount > 0 || importHasFault)
        let filtered = waitingSources.filter { source in
            if source == .import && actionableImport { return false }
            return true
        }
        return DesktopStatusWaitingPresentation(
            visibleWaitingSources: filtered,
            showsActionableImportRow: actionableImport
        )
    }
}

/// Resolves visibility of the `"your journal"` facts section and the standalone `"kept on this mac"`
/// storage row in `DesktopStatusPane`.
struct DesktopStatusJournalSectionPresentation: Equatable, Sendable {
    var showsYourJournalSection: Bool
    var showsKeptOnThisMac: Bool

    static func resolve(
        hasJournal: Bool,
        hasSnapshotJournalFacts: Bool,
        serviceModeIsExternal: Bool,
        storageUsedMB: Int?
    ) -> DesktopStatusJournalSectionPresentation {
        DesktopStatusJournalSectionPresentation(
            showsYourJournalSection: hasJournal || hasSnapshotJournalFacts,
            showsKeptOnThisMac: serviceModeIsExternal && (storageUsedMB ?? 0) > 0
        )
    }
}

/// Adaptive-color status line for `.syncing` and `.waiting` leads.
private struct DesktopStatusActiveLine: View {
    let syncing: Bool
    let headlineSize: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 6) {
            if syncing {
                SyncingPulseDot()
                Text(MacStrings.macos_app_syncingtoyourjournal2())
                    .font(headlineSize ? DeckStyle.name(22) : .body)
                    .foregroundStyle(SetupChromeColor.orangeText(for: scheme))
            } else {
                Circle()
                    .stroke(SetupChromeColor.softInk(for: scheme), lineWidth: 1.2)
                    .frame(width: 7, height: 7)
                Text(MacStrings.macos_desktopshellmodel_connected())
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// The status pane: the status and its line, what is waiting (when any), one row per source with
// what it has taken in, then the journal's own facts and the technical details. A source row never
// says the source's state or fault: its tile beside the pane says that.
extension SettingsView {
    var snapshotJournalFacts: [[String]]? {
#if DEBUG || SOLSTONE_TEST_SUPPORT
        return appState.snapshotJournalFacts
#else
        return nil
#endif
    }

    private var effectiveTechnicalDetailsExpanded: Binding<Bool> {
        Binding(
            get: {
#if DEBUG || SOLSTONE_TEST_SUPPORT
                if appState.snapshotTechnicalDetailsExpanded { return true }
#endif
                return technicalDetailsExpanded
            },
            set: { technicalDetailsExpanded = $0 }
        )
    }

    var statusPane: some View {
        let pillInputs = appState.journalPillInputs
        let pill = deriveJournalPill(pillInputs)
        let imports = appState.importSource?.snapshot ?? ImportSnapshot()
        let extraReviews = appState.journalOnlyStagedReviews.count
        let waitingPresentation = DesktopStatusWaitingPresentation.resolve(
            hasJournal: pillInputs.hasJournal,
            waitingSources: pillInputs.waitingSources,
            readyToReviewCount: imports.readyToReviewCount + extraReviews,
            importHasFault: appState.importHasFault
        )
        return VStack(alignment: .leading, spacing: 16) {
            paneHeader(MacStrings.macos_desktopstatuspane_status(), closable: false)
            statusLead(pill)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(AXID.Deck.statusLead)
                .accessibilityValue(pill.axToken)

            if !waitingPresentation.visibleWaitingSources.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(MacStrings.macos_desktopstatuspane_whatiswaiting())
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    ForEach(waitingPresentation.visibleWaitingSources, id: \.self) { source in
                        Button { openWaitingSource(source) } label: {
                            HStack(spacing: 8) {
                                Image(systemName: source.systemImage)
                                    .font(.system(size: 12))
                                    .frame(width: 18)
                                    .accessibilityHidden(true)
                                Text(source.label)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .font(.callout)
                    }
                }
            }

            if waitingPresentation.showsActionableImportRow {
                // Actionable awaiting-review or faulted imports get one row opening the import pane.
                Button { openPane(.importPage) } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ImportCopy.title)
                            Text(ImportCopy.statusRowSubline(
                                imports,
                                extraReviewCount: extraReviews,
                                forceFault: appState.importHasFault
                            )).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .font(.callout)
                .accessibilityIdentifier(AXID.Deck.importStatusRow)
            }

            StatusSourceRows(appState: appState) { openPane(.source($0)) }

            let journalSection = DesktopStatusJournalSectionPresentation.resolve(
                hasJournal: appState.deckHasJournal,
                hasSnapshotJournalFacts: snapshotJournalFacts != nil,
                serviceModeIsExternal: resolvedServiceMode(for: appState.config) == .external,
                storageUsedMB: storageUsedMB
            )

            if journalSection.showsYourJournalSection {
                VStack(alignment: .leading, spacing: 8) {
                    Text(MacStrings.macos_desktop_shared_copy_setupjournalcardheading())
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    if let facts = snapshotJournalFacts {
                        ForEach(facts, id: \.self) { fact in
                            StatusFactRow(label: fact[0], value: fact[1])
                        }
                    } else if appState.deckHasJournal {
                        StatusFactRow(label: MacStrings.macos_desktopstatuspane_connection(), value: statusConnectionValue(
                            pill, connectionLine: appState.tunnelLifecycleOwner.connectionVerdict.message
                        ))
                        statusLastDeliveryRow
                    }
                }
                .font(.callout)
            }

            if journalSection.showsKeptOnThisMac {
                StatusFactRow(label: MacStrings.macos_settings_keptonthismac(), value: storageGlanceText)
                    .font(.callout)
            }

            DisclosureGroup(MacStrings.macos_desktop_shared_copy_technicaldetails(), isExpanded: effectiveTechnicalDetailsExpanded) {
                VStack(alignment: .leading, spacing: 12) {
                    if !appState.uploadCoordinator.unwrittenSegments.isEmpty {
                        UnwrittenSegmentRows(appState: appState)
                    }
                    statusSetupRows
                    #if DEBUG
                    Toggle(MacStrings.macos_settings_n1minutesegments(), isOn: debugSegmentsBinding)
                        .help(MacStrings.macos_settings_use1minutesegmentsinsteadof5())
                        .accessibilityIdentifier(AXID.Settings.Status.debugOneMinuteSegments)
                    #endif
                }
                .padding(.top, 6)
            }
            .font(.callout)
        }
        // Automation reads these two off the status pane, so they render whatever it shows.
        .overlay(alignment: .topLeading) {
            ZStack {
                AXStateCompanion(id: AXID.Settings.Status.observingState, value: renderedObservationAXState.axToken)
                if AXStateCompanion.isPublished && appState.isRecording && !appState.isPaused {
                    TimelineView(.periodic(from: .now, by: 1.0)) { _ in
                        AXStateCompanion(
                            id: AXID.Settings.Status.nextSegmentSeconds,
                            value: axIntegerString(Int(appState.captureManager.segmentTimeRemaining))
                        )
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AXID.Deck.statusPane)
    }

    private func openWaitingSource(_ source: StatusWaitingSource) {
        if let deckSource = source.deckSource {
            openPane(.source(deckSource))
            return
        }
        switch source {
        case .import:
            openPane(.importPage)
        case .glow:
            shelf = .glow
        default:
            break
        }
    }

    @ViewBuilder
    private func statusLead(_ pill: JournalPill) -> some View {
        let lead = DesktopStatusLeadPresentation.resolve(
            pill,
            holdsUncountedMemories: appState.holdsUncountedMemories,
            showsNothingWaiting: appState.showsNothingWaiting
        )
        VStack(alignment: .leading, spacing: 4) {
            if lead.showsCount {
                Text(MacStrings.number(lead.count)).font(DeckStyle.name(34))
            }
            switch pill {
            case .connected:
                switch lead.connectedLane {
                case .holdsUncounted:
                    DeckStyle.title(pill.text, 26)
                case .nothingWaiting:
                    DeckStyle.title(pill.text, 26)
                    Text(MacStrings.macos_desktopstatuspane_nothingwaitingtosync()).foregroundStyle(.secondary)
                case .caughtUp, nil:
                    DeckStyle.title(MacStrings.macos_desktopstatuspane_allcaughtup(), 26)
                    Text(MacStrings.macos_desktopstatuspane_everythingisinyour()).foregroundStyle(.secondary)
                }
            case .syncing:
                DesktopStatusActiveLine(syncing: lead.pulses, headlineSize: !lead.showsCount)
            case .waiting:
                if lead.showsWaitingCaption {
                    Text(MacStrings.macos_desktopstatuspane_waitingtosync()).foregroundStyle(.secondary)
                }
                if lead.showsConnectedLine {
                    DesktopStatusActiveLine(syncing: lead.pulses, headlineSize: false)
                        .padding(.top, 4)
                }
            case .readyToReview(let n):
                DeckStyle.title(ImportCopy.statusReadyHeadline(n), 22)
                Text(ImportCopy.openImportToReview).foregroundStyle(.secondary)
            case .connectedHeld(.importsNeedYou):
                DeckStyle.title(ImportCopy.importsNeedYou, 22)
                Text(ImportCopy.openImportToSeeWhy).foregroundStyle(.secondary)
            case .connecting:
                DeckStyle.title(MacStrings.macos_desktopstatuspane_connecting(), 22)
            case .offline(let waiting):
                // The pill's own words, as every computer says them, then where the waiting items are.
                DeckStyle.title(pill.text, 22)
                if waiting > 0 {
                    Text(DeckCopy.onThisDevice).foregroundStyle(.secondary)
                }
            case .blocked(let waiting):
                DeckStyle.title(pill.text, 22)
                if waiting > 0 {
                    Text(DeckCopy.onThisDevice).foregroundStyle(.secondary)
                }
            case .cantCheckWaiting, .connectedHeld(.unfinishedRecording):
                DeckStyle.title(pill.text, 22)
            case .syncPaused:
                Text(MacStrings.macos_app_syncpaused())
                    .font(lead.showsCount ? .body : DeckStyle.name(22))
                    .foregroundStyle(lead.showsCount ? .secondary : .primary)
                if lead.showsCount {
                    Text(MacStrings.macos_desktopstatuspane_onthisdevice()).foregroundStyle(.secondary)
                }
                Button(MacStrings.macos_desktop_shared_copy_setupjournalcardheading()) { navigate(.service) }.buttonStyle(.link)
            case .notPaired, .localWaiting:
                DeckStyle.title(pill.text, 22)
                Text(MacStrings.macos_local_waiting()).foregroundStyle(.secondary)
                localJournalActions
            case .confirmMark:
                if lead.showsCount {
                    Text(MacStrings.macos_desktopstatuspane_waitingonthisdevice()).foregroundStyle(.secondary)
                }
                Text(MacStrings.macos_copy_journalmarkheld())
                Text(MacStrings.macos_copy_journalmarkheldcaption()).foregroundStyle(.secondary)
                Button(MacStrings.macos_desktopstatuspane_confirmthemark()) {
                    NotificationCenter.default.post(name: .reaskJournalMark, object: nil)
                }
            case .pairAgain:
                if lead.showsCount {
                    Text(MacStrings.macos_desktopstatuspane_waitingonthisdevice()).foregroundStyle(.secondary)
                }
                Text(appState.tunnelLifecycleOwner.connectionVerdict.message)
                configuredJournalRecoveryRow(for: appState.tunnelLifecycleOwner.connectionVerdict.failureCause)
            case .needsNewLink:
                DeckStyle.title(pill.text, 20)
                Button(MacStrings.macos_desktop_shared_copy_setupjournalcardheading()) { navigate(.service) }
            }
        }
    }

    /// The last delivery as a status fact row, keeping the companions automation reads.
    private var statusLastDeliveryRow: some View {
        let outcome = appState.uploadCoordinator.lastJournalDeliveryOutcome
        return VStack(alignment: .leading, spacing: 0) {
            StatusFactRow(label: UICopy.SETTINGS_LAST_DELIVERY_LABEL, value: diagnosticDeliveryValue(outcome, now: Date()))
            AXStateCompanion(
                id: AXID.Settings.Status.lastDeliveryState,
                value: outcome.diagnosticAXState.axToken
            )
            if case .delivered(let date) = outcome {
                AXStateCompanion(
                    id: AXID.Settings.Status.lastDeliveryTimestamp,
                    value: axIntegerString(Int(date.timeIntervalSince1970))
                )
            }
        }
    }

    /// `check my setup` without the two permission rows, which now sit on the audio and screen pages.
    private var statusSetupRows: some View {
        let rows = setupSnapshotPresentation.rows.filter { $0.id != .screenRecording && $0.id != .microphone }
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(rows) { row in
                setupCheckRow(row)
            }
            Divider()
            HStack(alignment: .top) {
                Text(aboutBlock)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .accessibilityIdentifier(AXID.Settings.Status.setupAboutState)
                    .accessibilityValue(aboutBlock)
                Spacer(minLength: 8)
            }
        }
    }
}

/// One row per source with `so far` and `last taken in`, the iPad's status rows, for every source on
/// the deck. A row carries those two facts only: the tile beside it says the source's state. A source
/// with nothing recorded, or a record that can't be read, reads `nothing yet` under `so far`. A row
/// opens its source's page, as the tile does.
struct StatusSourceRows: View {
    let appState: AppState
    let onOpen: (DeckSource) -> Void
    @State private var hovered: DeckSource?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let view = appState.sourceTotalsView
            let statusSources = statusVisibleSources(
                visibleDeckSources: visibleDeckSources(appState.deckInputs),
                totals: view,
                hasJournal: appState.journalPillInputs.hasJournal
            )
            if !statusSources.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(MacStrings.macos_desktop_shared_app_sourcestitle())
                        Spacer()
                        Text(MacStrings.macos_desktopsource_sofar()).frame(width: 92, alignment: .trailing)
                        Text(MacStrings.macos_desktopsource_lasttakenin()).frame(width: 92, alignment: .trailing)
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    ForEach(statusSources, id: \.self) { source in
                        let row = statusSourceRow(view, source: source, now: context.date)
                        Button { onOpen(source) } label: {
                            HStack {
                                Image(systemName: source.systemImage)
                                    .font(.system(size: 12))
                                    .frame(width: 18)
                                    .accessibilityHidden(true)
                                Text(source.label)
                                Spacer()
                                Text(row.soFar)
                                    .foregroundStyle(row.lastTakenIn == nil ? .secondary : .primary)
                                    .frame(width: 92, alignment: .trailing)
                                Text(row.lastTakenIn ?? "")
                                    .frame(width: 92, alignment: .trailing)
                            }
                            // Drawn past the row's edges, so the columns stay where they are.
                            .background {
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(SetupChromeColor.ink(for: scheme).opacity(hovered == source ? 0.06 : 0))
                                    .padding(.horizontal, -6)
                                    .padding(.vertical, -3)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { inside in
                            if inside { hovered = source } else if hovered == source { hovered = nil }
                        }
                        .font(.callout)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier(AXID.Deck.statusSource(source))
                    }
                }
            }
        }
    }
}

/// One of the journal's facts in the status pane: the label at the left and the value at the same
/// right edge as the source rows' last column. A value too long for the row goes under its label.
struct StatusFactRow: View {
    let label: String
    let value: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(label)
                Spacer(minLength: 12)
                Text(value)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                    .fixedSize()
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                Text(value)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Segments the journal answered it would not write, under `your journal` › `on this device`.
/// Each can be removed from this Mac. Sync still tries them again once their quiet window ends.
struct UnwrittenSegmentRows: View {
    let appState: AppState
    @State private var confirming: UnwrittenSegment?
    @State private var removeFailed = false

    var body: some View {
        let coordinator: UploadCoordinator = appState.uploadCoordinator
        let passRunning = unwrittenRemoveBlocked(status: coordinator.status, syncPaused: coordinator.syncPaused)
        VStack(alignment: .leading, spacing: 6) {
            Text(DeckCopy.onThisDevice).foregroundStyle(.secondary)
            if removeFailed {
                Text(MacStrings.macos_desktopstatuspane_unwrittenremovefailed())
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            ForEach(coordinator.unwrittenSegments, id: \.self) { segment in
                let name = unwrittenSegmentName(segment)
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name)
                        Text(UnwrittenCopy.reason).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Button(UnwrittenCopy.delete) { confirming = segment }
                        .disabled(passRunning)
                        .accessibilityLabel(UnwrittenCopy.deleteItemA11y(name))
                        .accessibilityIdentifier(AXID.Deck.unwrittenRemove(segment.day, segment.segment))
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(AXID.Deck.unwrittenRow(segment.day, segment.segment))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AXID.Deck.unwrittenList)
        .confirmationDialog(
            confirming.map { UnwrittenCopy.confirmTitle(unwrittenSegmentName($0)) } ?? "",
            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            titleVisibility: .visible,
            presenting: confirming
        ) { segment in
            Button(UnwrittenCopy.delete, role: .destructive) {
                removeFailed = false
                Task {
                    let result = await coordinator.removeUnwritten(segment)
                    if result == .busy { removeFailed = true }
                }
            }
            Button(UnwrittenCopy.cancel, role: .cancel) {}
        } message: { _ in
            Text(UnwrittenCopy.confirmMessage)
        }
    }
}

enum UnwrittenCopy {
    static let reason = MacStrings.macos_desktopstatuspane_yourjournalcouldnttakeallofthis()
    static let delete = MacStrings.macos_desktopstatuspane_delete()
    static let cancel = MacStrings.macos_desktop_shared_setup_cancel()
    static let confirmMessage = MacStrings.macos_desktopstatuspane_thisremovesthecopyonthisdevicesowhatyourjourn()
    static func confirmTitle(_ name: String) -> String { MacStrings.macos_desktopstatuspane_remove("\(name)") }
    static func deleteItemA11y(_ name: String) -> String { MacStrings.macos_accessibility_deleteitem(name) }
}

/// Whether `remove` waits: a pass is running unless sync is paused.
func unwrittenRemoveBlocked(status: UploadCoordinator.Status, syncPaused: Bool) -> Bool {
    guard !syncPaused else { return false }
    switch status {
    case .syncing, .uploading, .retrying: return true
    case .notSynced, .awaitingTunnel, .synced, .offline, .blocked: return false
    }
}

private final class UnwrittenSegmentFormatterCache: @unchecked Sendable {
    struct Key: Hashable {
        let localeIdentifier: String
        let timeZoneIdentifier: String
    }

    private var formatters: [Key: DateFormatter] = [:]

    func format(_ date: Date, locale: Locale, timeZone: TimeZone) -> String {
        let key = Key(localeIdentifier: locale.identifier, timeZoneIdentifier: timeZone.identifier)
        let formatter: DateFormatter
        if let existing = formatters[key] {
            formatter = existing
        } else {
            let created = DateFormatter()
            created.dateStyle = .medium
            created.timeStyle = .short
            created.locale = locale
            created.timeZone = timeZone
            formatters[key] = created
            formatter = created
        }
        return lowercaseVoiceDate(formatter.string(from: date).latinDigits, locale: locale)
    }
}

private let unwrittenSegmentFormatterCacheLock = OSAllocatedUnfairLock(initialState: UnwrittenSegmentFormatterCache())

/// A segment's start, from its day key (`yyyyMMdd`) and folder (`HHmmss_…`), as the owner reads it.
func unwrittenSegmentName(_ segment: UnwrittenSegment, timeZone: TimeZone = .current) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let day = segment.day
    let time = segment.segment.prefix(6)
    guard day.count == 8, time.count == 6,
          let y = Int(day.prefix(4)), let mo = Int(day.dropFirst(4).prefix(2)), let d = Int(day.suffix(2)),
          let h = Int(time.prefix(2)), let mi = Int(time.dropFirst(2).prefix(2)),
          let date = calendar.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi)) else {
        return segment.segment
    }
    return unwrittenSegmentFormatterCacheLock.withLock { cache in
        cache.format(date, locale: .current, timeZone: timeZone)
    }
}
