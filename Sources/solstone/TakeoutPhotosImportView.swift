// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import SetupChrome
import SwiftUI

/// Isolated accessibility identifiers for the Takeout Photos views.
public enum TakeoutPhotosAXID {
    public static let activeCard = "settings.deck.import.takeoutPhotos.active"
    public static let idleCard = "settings.deck.import.takeoutPhotos.idle"
    public static let chooseExport = "settings.deck.import.takeoutPhotos.chooseExport"
    public static let startScan = "settings.deck.import.takeoutPhotos.startScan"
    public static let openReview = "settings.deck.import.takeoutPhotos.openReview"
    public static let cancelRun = "settings.deck.import.takeoutPhotos.cancelRun"
    public static let openUpdates = "settings.deck.import.takeoutPhotos.openUpdates"
    public static let viewImport = "settings.deck.import.takeoutPhotos.viewImport"
    public static let dismissRun = "settings.deck.import.takeoutPhotos.dismissRun"
}

/// Wrapping button layout matching macOS Import cards without depending on sibling view files.
struct TakeoutPhotosFlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                y += rowHeight + spacing
                x = 0
                rowHeight = 0
            }
            usedWidth = max(usedWidth, x + size.width)
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
        return CGSize(width: min(maxWidth, usedWidth), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                y += rowHeight + spacing
                x = bounds.minX
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
    }
}

/// Calm idle card (`Google Takeout photos`) mounted below discovery and above Apple Notes on macOS.
/// Hides itself automatically whenever an active run occupies `TakeoutPhotosActiveRunView`.
public struct TakeoutPhotosIdleCardView: View {
    public let document: TakeoutPhotosDocument
    public let strings: TakeoutPhotosStrings
    public let busy: Bool
    public let onAction: @MainActor (String, String?) async -> Void
    public let onOpenUpdates: @MainActor () -> Void

    @State private var showHowScanningWorks = false
    @Environment(\.colorScheme) private var scheme

    public init(
        data: Data?,
        strings: TakeoutPhotosStrings,
        busy: Bool = false,
        onAction: @escaping @MainActor (String, String?) async -> Void,
        onOpenUpdates: @escaping @MainActor () -> Void = {}
    ) {
        self.document = TakeoutPhotosModel.decode(data)
        self.strings = strings
        self.busy = busy
        self.onAction = onAction
        self.onOpenUpdates = onOpenUpdates
    }

    public init(
        document: TakeoutPhotosDocument,
        strings: TakeoutPhotosStrings,
        busy: Bool = false,
        onAction: @escaping @MainActor (String, String?) async -> Void,
        onOpenUpdates: @escaping @MainActor () -> Void = {}
    ) {
        self.document = document
        self.strings = strings
        self.busy = busy
        self.onAction = onAction
        self.onOpenUpdates = onOpenUpdates
    }

    public var body: some View {
        if !document.isActiveRun && document.availability != .featureDisabled {
            let blocked = !document.serviceAvailable || document.availability != .ready
            let disabled = blocked || busy

            VStack(alignment: .leading, spacing: 10) {
                Text(strings.text("macos.desktopimportpage.takeoutphotos.heading"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(SetupChromeColor.ink(for: scheme))
                    .accessibilityAddTraits(.isHeader)

                Text(strings.text("macos.desktopimportpage.takeoutphotos.prescan.disclosure"))
                    .font(.callout)
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                    .fixedSize(horizontal: false, vertical: true)

                DisclosureGroup(
                    isExpanded: $showHowScanningWorks,
                    content: {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(Self.howBulletKeys, id: \.self) { key in
                                Text(strings.text(key))
                                    .font(.caption)
                                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(.top, 6)
                    },
                    label: {
                        Text(strings.text("macos.desktopimportpage.takeoutphotos.how.trigger"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(SetupChromeColor.orangeText(for: scheme))
                    }
                )

                if blocked {
                    TakeoutPhotosAvailabilityBox(
                        availability: document.effectiveAvailability,
                        strings: strings,
                        busy: busy,
                        showClose: false,
                        onAction: onAction,
                        onOpenUpdates: onOpenUpdates
                    )
                }

                TakeoutPhotosFlowLayout(spacing: 8) {
                    TakeoutPhotosButton(
                        title: strings.text("macos.desktopimportpage.takeoutphotos.action.chooseexport"),
                        variant: .secondary,
                        disabled: disabled
                    ) {
                        Task { await onAction("pick_export", nil) }
                    }
                    .accessibilityIdentifier(TakeoutPhotosAXID.chooseExport)
                }

                Text(strings.text("macos.desktopimportpage.takeoutphotos.picker.helper"))
                    .font(.caption)
                    .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(SetupChromeColor.card(for: scheme)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(SetupChromeColor.hairline(for: scheme), lineWidth: 1))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(TakeoutPhotosAXID.idleCard)
        }
    }

    private static let howBulletKeys: [String] = [
        "macos.desktopimportpage.takeoutphotos.how.b1",
        "macos.desktopimportpage.takeoutphotos.how.b2",
        "macos.desktopimportpage.takeoutphotos.how.b3",
        "macos.desktopimportpage.takeoutphotos.how.b4",
        "macos.desktopimportpage.takeoutphotos.how.b5",
        "macos.desktopimportpage.takeoutphotos.how.b6",
        "macos.desktopimportpage.takeoutphotos.how.b7",
    ]
}

/// Active-run card mounted in `TakeoutPhotosActiveRunSlot` right above `ImportDiscoveryCard`.
/// Renders `EmptyView()` when `document.phase == .idle`.
public struct TakeoutPhotosActiveRunView: View {
    public let document: TakeoutPhotosDocument
    public let strings: TakeoutPhotosStrings
    public let busy: Bool
    public let onAction: @MainActor (String, String?) async -> Void
    public let onOpenImport: @MainActor (String) -> Void
    public let onOpenUpdates: @MainActor () -> Void
    public let announce: @MainActor (String) -> Void

    @State private var confirmingCancel = false
    @Environment(\.colorScheme) private var scheme

    public init(
        data: Data?,
        strings: TakeoutPhotosStrings,
        busy: Bool = false,
        onAction: @escaping @MainActor (String, String?) async -> Void,
        onOpenImport: @escaping @MainActor (String) -> Void = { _ in },
        onOpenUpdates: @escaping @MainActor () -> Void = {},
        announce: @escaping @MainActor (String) -> Void = { _ in }
    ) {
        self.document = TakeoutPhotosModel.decode(data)
        self.strings = strings
        self.busy = busy
        self.onAction = onAction
        self.onOpenImport = onOpenImport
        self.onOpenUpdates = onOpenUpdates
        self.announce = announce
    }

    public init(
        document: TakeoutPhotosDocument,
        strings: TakeoutPhotosStrings,
        busy: Bool = false,
        onAction: @escaping @MainActor (String, String?) async -> Void,
        onOpenImport: @escaping @MainActor (String) -> Void = { _ in },
        onOpenUpdates: @escaping @MainActor () -> Void = {},
        announce: @escaping @MainActor (String) -> Void = { _ in }
    ) {
        self.document = document
        self.strings = strings
        self.busy = busy
        self.onAction = onAction
        self.onOpenImport = onOpenImport
        self.onOpenUpdates = onOpenUpdates
        self.announce = announce
    }

    public var body: some View {
        if document.isActiveRun {
            VStack(alignment: .leading, spacing: 10) {
                phaseBody
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(cardFill))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(cardStroke, lineWidth: 1))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(TakeoutPhotosAXID.activeCard)
            .onAppear {
                if let message = Self.initialMountAnnouncement(for: document.phase, strings: strings) {
                    announce(message)
                }
            }
            .onChange(of: document.phase) { _, next in
                if case .transferring = next {
                    // keep cancel confirmation only while transferring
                } else {
                    confirmingCancel = false
                }
                if let message = Self.phaseAnnouncement(for: next, strings: strings) {
                    announce(message)
                }
            }
        }
    }

    nonisolated static func initialMountAnnouncement(for phase: TakeoutPhotosPhase, strings: TakeoutPhotosStrings) -> String? {
        if case let .preparing(_, _, _, _, _, _, blockingIssue, _) = phase, blockingIssue == .pickerLimit {
            return strings.text("macos.desktopimportpage.takeoutphotos.issue.pickerlimit.heading")
        }
        return nil
    }

    nonisolated static func phaseAnnouncement(for phase: TakeoutPhotosPhase, strings: TakeoutPhotosStrings) -> String? {
        switch phase {
        case let .preparing(_, _, _, _, _, _, blockingIssue, _) where blockingIssue == .pickerLimit:
            return strings.text("macos.desktopimportpage.takeoutphotos.issue.pickerlimit.heading")
        case .readyToReview:
            return strings.text("macos.desktopimportpage.takeoutphotos.review.heading")
        case .completed:
            return strings.text("macos.desktopimportpage.takeoutphotos.completed.received.heading")
        case .failed:
            return strings.text("macos.desktopimportpage.takeoutphotos.failed.generic.heading")
        default:
            return nil
        }
    }

    nonisolated static func preparingSummaryPresentation(
        inputKind: TakeoutInputKind,
        items: [TakeoutInputItem],
        totalBytes: Int64?,
        hasTgz: Bool,
        strings: TakeoutPhotosStrings
    ) -> TakeoutPreparingSummaryPresentation {
        let summaryLine: String?
        if inputKind == .folder {
            let folderName = items.first?.displayName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            summaryLine = folderName.isEmpty
                ? nil
                : strings.text("macos.desktopimportpage.takeoutphotos.preparing.folder", ["folder": folderName])
        } else if !items.isEmpty, let bytes = totalBytes {
            summaryLine = strings.plural(
                "macos.desktopimportpage.takeoutphotos.preparing.archives",
                count: items.count,
                extra: ["size": TakeoutPhotosModel.formatByteSize(bytes)]
            )
        } else {
            summaryLine = nil
        }
        return TakeoutPreparingSummaryPresentation(
            summaryLine: summaryLine,
            showTgzNote: hasTgz && !items.isEmpty
        )
    }

    nonisolated static func blockingIssuePresentation(
        for issue: TakeoutPreparingIssue,
        strings: TakeoutPhotosStrings
    ) -> TakeoutBlockingIssuePresentation {
        switch issue {
        case let .missingParts(numbers):
            let list = numbers.map(String.init).joined(separator: ", ")
            let singular = numbers.count == 1
            return TakeoutBlockingIssuePresentation(
                heading: strings.text(singular ? "macos.desktopimportpage.takeoutphotos.issue.gap.headingsingular" : "macos.desktopimportpage.takeoutphotos.issue.gap.headingplural", ["missing": list]),
                body: strings.text(singular ? "macos.desktopimportpage.takeoutphotos.issue.gap.bodysingular" : "macos.desktopimportpage.takeoutphotos.issue.gap.bodyplural", ["missing": list]),
                buttons: [
                    TakeoutActionPresentation(
                        titleKey: "macos.desktopimportpage.takeoutphotos.action.addmissingparts",
                        title: strings.text("macos.desktopimportpage.takeoutphotos.action.addmissingparts"),
                        variant: .secondary,
                        action: "add_more_parts"
                    ),
                    TakeoutActionPresentation(
                        titleKey: "macos.desktopimportpage.takeoutphotos.action.cancel",
                        title: strings.text("macos.desktopimportpage.takeoutphotos.action.cancel"),
                        variant: .quiet,
                        action: "dismiss_run"
                    ),
                ]
            )
        case .mixedSeries:
            return TakeoutBlockingIssuePresentation(
                heading: strings.text("macos.desktopimportpage.takeoutphotos.issue.mixed.heading"),
                body: strings.text("macos.desktopimportpage.takeoutphotos.issue.mixed.body"),
                buttons: [
                    TakeoutActionPresentation(
                        titleKey: "macos.desktopimportpage.takeoutphotos.action.chooseexport",
                        title: strings.text("macos.desktopimportpage.takeoutphotos.action.chooseexport"),
                        variant: .secondary,
                        action: "pick_export"
                    ),
                    TakeoutActionPresentation(
                        titleKey: "macos.desktopimportpage.takeoutphotos.action.cancel",
                        title: strings.text("macos.desktopimportpage.takeoutphotos.action.cancel"),
                        variant: .quiet,
                        action: "dismiss_run"
                    ),
                ]
            )
        case let .cloudPlaceholder(count):
            return TakeoutBlockingIssuePresentation(
                heading: strings.plural("macos.desktopimportpage.takeoutphotos.issue.cloud.heading", count: count),
                body: strings.text("macos.desktopimportpage.takeoutphotos.issue.cloud.body"),
                buttons: [
                    TakeoutActionPresentation(
                        titleKey: "macos.desktopimportpage.takeoutphotos.action.chooseanotherexport",
                        title: strings.text("macos.desktopimportpage.takeoutphotos.action.chooseanotherexport"),
                        variant: .secondary,
                        action: "pick_export"
                    ),
                    TakeoutActionPresentation(
                        titleKey: "macos.desktopimportpage.takeoutphotos.action.cancel",
                        title: strings.text("macos.desktopimportpage.takeoutphotos.action.cancel"),
                        variant: .quiet,
                        action: "dismiss_run"
                    ),
                ]
            )
        case let .notPhotosExport(suggested):
            return TakeoutBlockingIssuePresentation(
                heading: strings.text("macos.desktopimportpage.takeoutphotos.issue.notphotos.heading"),
                body: suggested.map { strings.text("macos.desktopimportpage.takeoutphotos.issue.notphotos.bodysuggested", ["kind": $0]) }
                    ?? strings.text("macos.desktopimportpage.takeoutphotos.issue.notphotos.body"),
                buttons: [
                    TakeoutActionPresentation(
                        titleKey: "macos.desktopimportpage.takeoutphotos.action.chooseanotherexport",
                        title: strings.text("macos.desktopimportpage.takeoutphotos.action.chooseanotherexport"),
                        variant: .secondary,
                        action: "pick_export"
                    ),
                    TakeoutActionPresentation(
                        titleKey: "macos.desktopimportpage.takeoutphotos.action.close",
                        title: strings.text("macos.desktopimportpage.takeoutphotos.action.close"),
                        variant: .quiet,
                        action: "dismiss_run"
                    ),
                ]
            )
        case .unsupportedLocation:
            return TakeoutBlockingIssuePresentation(
                heading: strings.text("macos.desktopimportpage.takeoutphotos.issue.location.heading"),
                body: strings.text("macos.desktopimportpage.takeoutphotos.issue.location.body"),
                buttons: [
                    TakeoutActionPresentation(
                        titleKey: "macos.desktopimportpage.takeoutphotos.action.chooseanotherexport",
                        title: strings.text("macos.desktopimportpage.takeoutphotos.action.chooseanotherexport"),
                        variant: .secondary,
                        action: "pick_export"
                    ),
                    TakeoutActionPresentation(
                        titleKey: "macos.desktopimportpage.takeoutphotos.action.close",
                        title: strings.text("macos.desktopimportpage.takeoutphotos.action.close"),
                        variant: .quiet,
                        action: "dismiss_run"
                    ),
                ]
            )
        case .unreadableInput:
            return TakeoutBlockingIssuePresentation(
                heading: strings.text("macos.desktopimportpage.takeoutphotos.issue.unreadable.heading"),
                body: strings.text("macos.desktopimportpage.takeoutphotos.issue.unreadable.body"),
                buttons: [
                    TakeoutActionPresentation(
                        titleKey: "macos.desktopimportpage.takeoutphotos.action.chooseanotherexport",
                        title: strings.text("macos.desktopimportpage.takeoutphotos.action.chooseanotherexport"),
                        variant: .secondary,
                        action: "pick_export"
                    ),
                    TakeoutActionPresentation(
                        titleKey: "macos.desktopimportpage.takeoutphotos.action.close",
                        title: strings.text("macos.desktopimportpage.takeoutphotos.action.close"),
                        variant: .quiet,
                        action: "dismiss_run"
                    ),
                ]
            )
        case .pickerLimit:
            return TakeoutBlockingIssuePresentation(
                heading: strings.text("macos.desktopimportpage.takeoutphotos.issue.pickerlimit.heading"),
                body: strings.text("macos.desktopimportpage.takeoutphotos.issue.pickerlimit.body"),
                buttons: [
                    TakeoutActionPresentation(
                        titleKey: "macos.desktopimportpage.takeoutphotos.action.choosearchives",
                        title: strings.text("macos.desktopimportpage.takeoutphotos.action.choosearchives"),
                        variant: .secondary,
                        action: "pick_archives"
                    ),
                    TakeoutActionPresentation(
                        titleKey: "macos.desktopimportpage.takeoutphotos.action.close",
                        title: strings.text("macos.desktopimportpage.takeoutphotos.action.close"),
                        variant: .quiet,
                        action: "dismiss_run"
                    ),
                ]
            )
        }
    }

    private var cardFill: Color {
        if case .readyToReview = document.phase {
            return SetupChromeColor.orangeWash(for: scheme)
        }
        return SetupChromeColor.card(for: scheme)
    }

    private var cardStroke: Color {
        switch document.phase {
        case .readyToReview:
            return SetupChromeColor.orangeText(for: scheme).opacity(0.45)
        case .failed:
            return DeckStyle.attentionInk
        default:
            return SetupChromeColor.hairline(for: scheme)
        }
    }

    @ViewBuilder
    private var phaseBody: some View {
        switch document.phase {
        case .idle:
            EmptyView()
        case let .preparing(_, inputKind, items, totalBytes, hasTgz, unknownTotalParts, blockingIssue, _):
            preparingView(
                inputKind: inputKind,
                items: items,
                totalBytes: totalBytes,
                hasTgz: hasTgz,
                unknownTotalParts: unknownTotalParts,
                blockingIssue: blockingIssue
            )
        case let .scanning(stage, inputKind, _, partsDone, partsTotal, itemsChecked, photosFound, unsupportedSkipped, unreadableSkipped, fraction, canCancel):
            scanningView(
                stage: stage,
                inputKind: inputKind,
                partsDone: partsDone,
                partsTotal: partsTotal,
                itemsChecked: itemsChecked,
                photosFound: photosFound,
                unsupportedSkipped: unsupportedSkipped,
                unreadableSkipped: unreadableSkipped,
                fraction: fraction,
                canCancel: canCancel
            )
        case let .readyToReview(reviewID, _, _, canCancel, resuming):
            readyToReviewView(reviewID: reviewID, canCancel: canCancel, resuming: resuming)
        case let .transferring(_, _, hasTgz, chosenTotal, receipts, pendingToDeliver, skippedUnsupported, skippedUnreadable, canCancel):
            transferringView(
                hasTgz: hasTgz,
                chosenTotal: chosenTotal,
                receipts: receipts,
                pendingToDeliver: pendingToDeliver,
                skippedUnsupported: skippedUnsupported,
                skippedUnreadable: skippedUnreadable,
                canCancel: canCancel
            )
        case let .interrupted(_, _, _, stage, reason, errorMessage, chosenTotal, receipts, remainingCount, autoResumes, canResumeInPlace, _):
            interruptedView(
                stage: stage,
                reason: reason,
                errorMessage: errorMessage,
                chosenTotal: chosenTotal,
                receipts: receipts,
                remainingCount: remainingCount,
                autoResumes: autoResumes,
                canResumeInPlace: canResumeInPlace
            )
        case let .cancelled(_, receipts, importID):
            cancelledView(receipts: receipts, importID: importID)
        case let .completed(importID, scannedTotal, receipts, localDups, skippedUnsupported, skippedUnreadable, leftOutTotal, earliest, latest):
            completedView(
                importID: importID,
                scannedTotal: scannedTotal,
                receipts: receipts,
                localDups: localDups,
                skippedUnsupported: skippedUnsupported,
                skippedUnreadable: skippedUnreadable,
                leftOutTotal: leftOutTotal,
                earliest: earliest,
                latest: latest
            )
        case let .failed(inputKind, hasTgz, reason, errorMessage, receipts, importID, canRetry):
            failedView(
                inputKind: inputKind,
                hasTgz: hasTgz,
                reason: reason,
                errorMessage: errorMessage,
                receipts: receipts,
                importID: importID,
                canRetry: canRetry
            )
        }
    }

    // MARK: - Preparing

    @ViewBuilder
    private func preparingView(
        inputKind: TakeoutInputKind,
        items: [TakeoutInputItem],
        totalBytes: Int64?,
        hasTgz: Bool,
        unknownTotalParts: Bool,
        blockingIssue: TakeoutPreparingIssue?
    ) -> some View {
        Text(strings.text("macos.desktopimportpage.takeoutphotos.heading"))
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(SetupChromeColor.ink(for: scheme))
            .accessibilityAddTraits(.isHeader)

        if let mark = document.destinationMark {
            HStack {
                Text(strings.text("macos.desktopimportpage.takeoutphotos.destination"))
                    .font(.caption)
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                Spacer(minLength: 8)
                Text(mark.words)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(SetupChromeColor.ink(for: scheme))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(SetupChromeColor.sheet(for: scheme)))
        }

        Text(strings.text("macos.desktopimportpage.takeoutphotos.prescan.disclosure"))
            .font(.callout)
            .foregroundStyle(SetupChromeColor.softInk(for: scheme))
            .fixedSize(horizontal: false, vertical: true)

        let summary = Self.preparingSummaryPresentation(
            inputKind: inputKind,
            items: items,
            totalBytes: totalBytes,
            hasTgz: hasTgz,
            strings: strings
        )
        if let summaryLine = summary.summaryLine {
            Text(summaryLine)
                .font(.callout.weight(.medium))
                .foregroundStyle(SetupChromeColor.ink(for: scheme))
                .fixedSize(horizontal: false, vertical: true)
        }

        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(items) { item in
                    HStack(spacing: 8) {
                        Text(item.displayName)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(SetupChromeColor.ink(for: scheme))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 6)
                        if let bytes = item.sizeBytes {
                            Text(TakeoutPhotosModel.formatByteSize(bytes))
                                .font(.caption)
                                .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                        }
                        if inputKind == .archives {
                            TakeoutPhotosButton(
                                title: strings.text("macos.desktopimportpage.takeoutphotos.action.remove"),
                                variant: .quiet,
                                disabled: busy
                            ) {
                                Task { await onAction("remove_input_item", item.id) }
                            }
                            .accessibilityLabel(strings.text("macos.desktopimportpage.takeoutphotos.action.removea11y", ["name": item.displayName]))
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(SetupChromeColor.sheet(for: scheme)))
                }
            }
        }

        if summary.showTgzNote {
            Text(strings.text("macos.desktopimportpage.takeoutphotos.preparing.tgznote"))
                .font(.caption)
                .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                .fixedSize(horizontal: false, vertical: true)
        }

        if inputKind == .archives && unknownTotalParts && blockingIssue == nil {
            let partNums = items.compactMap(\.partNumber).sorted()
            if !partNums.isEmpty {
                let list = partNums.map(String.init).joined(separator: ", ")
                Text(strings.plural("macos.desktopimportpage.takeoutphotos.preparing.unknowntotal", count: partNums.count, extra: ["parts": list]))
                    .font(.caption)
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        if let issue = blockingIssue {
            blockingIssueView(issue)
        } else {
            if !document.serviceAvailable || document.availability != .ready {
                TakeoutPhotosAvailabilityBox(
                    availability: document.effectiveAvailability,
                    strings: strings,
                    busy: busy,
                    showClose: false,
                    onAction: onAction,
                    onOpenUpdates: onOpenUpdates
                )
            }
            let scanAllowed = document.canStartScan && !busy
            TakeoutPhotosFlowLayout(spacing: 8) {
                TakeoutPhotosButton(
                    title: strings.text("macos.desktopimportpage.takeoutphotos.action.scanexport"),
                    variant: .primary,
                    disabled: !scanAllowed
                ) {
                    if document.canStartScan {
                        Task { await onAction("start_scan", nil) }
                    }
                }
                .accessibilityIdentifier(TakeoutPhotosAXID.startScan)

                if inputKind == .archives {
                    TakeoutPhotosButton(
                        title: strings.text("macos.desktopimportpage.takeoutphotos.action.addmoreparts"),
                        variant: .secondary,
                        disabled: busy
                    ) {
                        Task { await onAction("add_more_parts", nil) }
                    }
                } else {
                    TakeoutPhotosButton(
                        title: strings.text("macos.desktopimportpage.takeoutphotos.action.chooseanotherfolder"),
                        variant: .secondary,
                        disabled: busy
                    ) {
                        Task { await onAction("pick_export", nil) }
                    }
                }

                TakeoutPhotosButton(
                    title: strings.text("macos.desktopimportpage.takeoutphotos.action.cancel"),
                    variant: .quiet,
                    disabled: busy
                ) {
                    Task { await onAction("dismiss_run", nil) }
                }
            }
        }
    }

    @ViewBuilder
    private func blockingIssueView(_ issue: TakeoutPreparingIssue) -> some View {
        let presentation = Self.blockingIssuePresentation(for: issue, strings: strings)
        VStack(alignment: .leading, spacing: 8) {
            Text(presentation.heading)
                .font(.callout.weight(.semibold))
                .foregroundStyle(DeckStyle.attentionInk)
            Text(presentation.body)
                .font(.caption)
                .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                .fixedSize(horizontal: false, vertical: true)
            TakeoutPhotosFlowLayout(spacing: 8) {
                ForEach(presentation.buttons) { button in
                    TakeoutPhotosButton(title: button.title, variant: button.variant, disabled: busy) {
                        Task { await onAction(button.action, nil) }
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(SetupChromeColor.sheet(for: scheme)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(DeckStyle.attentionInk.opacity(0.6), lineWidth: 1))
    }

    // MARK: - Scanning

    @ViewBuilder
    private func scanningView(
        stage: TakeoutScanningStage,
        inputKind: TakeoutInputKind,
        partsDone: Int,
        partsTotal: Int,
        itemsChecked: Int,
        photosFound: Int,
        unsupportedSkipped: Int,
        unreadableSkipped: Int,
        fraction: Double?,
        canCancel: Bool
    ) -> some View {
        let selecting = stage == .selectingInJournal
        Text(strings.text(selecting ? "macos.desktopimportpage.takeoutphotos.scan.selectingheading" : "macos.desktopimportpage.takeoutphotos.scan.localheading"))
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(SetupChromeColor.ink(for: scheme))
            .accessibilityAddTraits(.isHeader)

        Text(strings.text(selecting ? "macos.desktopimportpage.takeoutphotos.scan.selectingdetail" : "macos.desktopimportpage.takeoutphotos.scan.localdetail"))
            .font(.callout)
            .foregroundStyle(SetupChromeColor.softInk(for: scheme))
            .fixedSize(horizontal: false, vertical: true)

        if let fraction {
            ProgressView(value: fraction)
                .tint(SetupChromeColor.solOrange)
        } else {
            ProgressView()
                .controlSize(.small)
        }

        let counters = scanCounters(
            selecting: selecting,
            inputKind: inputKind,
            partsDone: partsDone,
            partsTotal: partsTotal,
            itemsChecked: itemsChecked,
            photosFound: photosFound
        )
        Text(counters.joined(separator: " · "))
            .font(.caption)
            .foregroundStyle(SetupChromeColor.softInk(for: scheme))
            .fixedSize(horizontal: false, vertical: true)

        if unsupportedSkipped > 0 {
            Text(strings.plural("macos.desktopimportpage.takeoutphotos.scan.unsupportedskipped", count: unsupportedSkipped))
                .font(.caption)
                .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                .fixedSize(horizontal: false, vertical: true)
        }
        if unreadableSkipped > 0 {
            Text(strings.plural("macos.desktopimportpage.takeoutphotos.scan.unreadableskipped", count: unreadableSkipped))
                .font(.caption)
                .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                .fixedSize(horizontal: false, vertical: true)
        }

        if canCancel {
            TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.cancelscan"), variant: .quiet, disabled: busy) {
                Task { await onAction("cancel_run", nil) }
            }
            .accessibilityIdentifier(TakeoutPhotosAXID.cancelRun)
        }
    }

    private func scanCounters(
        selecting: Bool,
        inputKind: TakeoutInputKind,
        partsDone: Int,
        partsTotal: Int,
        itemsChecked: Int,
        photosFound: Int
    ) -> [String] {
        var out: [String] = []
        if !selecting && inputKind == .archives && partsTotal > 1 {
            out.append(strings.text("macos.desktopimportpage.takeoutphotos.scan.partcounter", [
                "done": strings.formatCount(partsDone),
                "total": strings.formatCount(partsTotal),
            ]))
        }
        out.append(strings.plural("macos.desktopimportpage.takeoutphotos.scan.photosfound", count: photosFound))
        if itemsChecked > photosFound {
            out.append(strings.plural("macos.desktopimportpage.takeoutphotos.scan.photoschecked", count: itemsChecked))
        }
        return out
    }

    // MARK: - Ready to Review (dashboard handoff)

    @ViewBuilder
    private func readyToReviewView(reviewID: String?, canCancel: Bool, resuming: Bool) -> some View {
        Text(strings.text(resuming ? "macos.desktopimportpage.takeoutphotos.review.headingresuming" : "macos.desktopimportpage.takeoutphotos.review.heading"))
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(SetupChromeColor.ink(for: scheme))
            .accessibilityAddTraits(.isHeader)

        Text(strings.text(resuming ? "macos.desktopimportpage.takeoutphotos.review.bodyresuming" : "macos.desktopimportpage.takeoutphotos.review.body"))
            .font(.callout)
            .foregroundStyle(SetupChromeColor.softInk(for: scheme))
            .fixedSize(horizontal: false, vertical: true)

        let openAllowed = document.canOpenReview && !busy
        TakeoutPhotosFlowLayout(spacing: 8) {
            TakeoutPhotosButton(
                title: strings.text("macos.desktopimportpage.takeoutphotos.action.openreview"),
                variant: .primary,
                disabled: !openAllowed
            ) {
                if let reviewID, TakeoutPhotosModel.isValidReviewID(reviewID), document.canOpenReview {
                    Task { await onAction("open_review", reviewID) }
                }
            }
            .accessibilityIdentifier(TakeoutPhotosAXID.openReview)

            if canCancel {
                TakeoutPhotosButton(
                    title: strings.text("macos.desktopimportpage.takeoutphotos.action.cancelimport"),
                    variant: .quiet,
                    disabled: busy
                ) {
                    Task { await onAction("cancel_run", nil) }
                }
                .accessibilityIdentifier(TakeoutPhotosAXID.cancelRun)
            }
        }
    }

    // MARK: - Transferring

    @ViewBuilder
    private func transferringView(
        hasTgz: Bool,
        chosenTotal: Int,
        receipts: TakeoutReceiptCounts,
        pendingToDeliver: Int?,
        skippedUnsupported: Int,
        skippedUnreadable: Int,
        canCancel: Bool
    ) -> some View {
        let received = receipts.received ?? 0
        let matched = receipts.matchedOnReceipt ?? 0
        let suppressed = receipts.suppressedAtReceipt ?? 0
        let leftOut = receipts.leftOutAtReceipt ?? 0
        let done = receipts.doneTotal
        let mixed = matched > 0 || suppressed > 0 || leftOut > 0
        let progress = chosenTotal > 0 ? min(1.0, Double(done) / Double(chosenTotal)) : 0.0

        Text(strings.text("macos.desktopimportpage.takeoutphotos.transfer.heading"))
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(SetupChromeColor.ink(for: scheme))
            .accessibilityAddTraits(.isHeader)

        ProgressView(value: progress)
            .tint(SetupChromeColor.solOrange)

        Text(
            strings.plural(
                mixed ? "macos.desktopimportpage.takeoutphotos.transfer.progressfinished" : "macos.desktopimportpage.takeoutphotos.transfer.progressarrived",
                count: chosenTotal,
                extra: [
                    "doneDisplay": strings.formatCount(mixed ? done : received),
                    "totalDisplay": strings.formatCount(chosenTotal),
                ]
            )
        )
            .font(.callout.weight(.medium))
            .foregroundStyle(SetupChromeColor.ink(for: scheme))
            .fixedSize(horizontal: false, vertical: true)

        if mixed && received > 0 {
            Text(strings.plural("macos.desktopimportpage.takeoutphotos.transfer.arrived", count: received))
                .font(.caption)
                .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                .fixedSize(horizontal: false, vertical: true)
        }
        if matched > 0 {
            Text(strings.plural("macos.desktopimportpage.takeoutphotos.transfer.linked", count: matched))
                .font(.caption)
                .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                .fixedSize(horizontal: false, vertical: true)
        }
        if suppressed > 0 {
            Text(strings.plural("macos.desktopimportpage.takeoutphotos.recap.suppressed", count: suppressed))
                .font(.caption)
                .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                .fixedSize(horizontal: false, vertical: true)
        }
        if leftOut > 0 {
            Text(strings.plural("macos.desktopimportpage.takeoutphotos.recap.leftout", count: leftOut))
                .font(.caption)
                .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                .fixedSize(horizontal: false, vertical: true)
        }

        Text(strings.text("macos.desktopimportpage.takeoutphotos.transfer.availability"))
            .font(.caption)
            .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
            .fixedSize(horizontal: false, vertical: true)

        if hasTgz {
            Text(strings.text("macos.desktopimportpage.takeoutphotos.transfer.tgznote"))
                .font(.caption)
                .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                .fixedSize(horizontal: false, vertical: true)
        }
        if skippedUnsupported > 0 {
            Text(strings.plural("macos.desktopimportpage.takeoutphotos.transfer.unsupportedskipped", count: skippedUnsupported))
                .font(.caption)
                .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                .fixedSize(horizontal: false, vertical: true)
        }
        if skippedUnreadable > 0 {
            Text(strings.plural("macos.desktopimportpage.takeoutphotos.transfer.unreadableskipped", count: skippedUnreadable))
                .font(.caption)
                .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                .fixedSize(horizontal: false, vertical: true)
        }

        if confirmingCancel && receipts.anyPositive {
            VStack(alignment: .leading, spacing: 6) {
                Text(strings.text("macos.desktopimportpage.takeoutphotos.cancelconfirm.heading"))
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(DeckStyle.attentionInk)
                Text(strings.text("macos.desktopimportpage.takeoutphotos.cancelconfirm.untouched"))
                    .font(.caption)
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                if received > 0 {
                    Text(strings.plural("macos.desktopimportpage.takeoutphotos.cancelconfirm.received", count: received))
                        .font(.caption)
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if matched > 0 {
                    Text(strings.plural("macos.desktopimportpage.takeoutphotos.cancelconfirm.matched", count: matched))
                        .font(.caption)
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
                let remaining = pendingToDeliver ?? max(0, chosenTotal - done)
                if remaining > 0 {
                    Text(strings.plural("macos.desktopimportpage.takeoutphotos.cancelconfirm.remaining", count: remaining))
                        .font(.caption)
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
                TakeoutPhotosFlowLayout(spacing: 8) {
                    TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.cancelconfirm.stop"), variant: .danger, disabled: busy) {
                        confirmingCancel = false
                        Task { await onAction("cancel_run", nil) }
                    }
                    TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.cancelconfirm.keepgoing"), variant: .secondary, disabled: false) {
                        confirmingCancel = false
                    }
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(SetupChromeColor.sheet(for: scheme)))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(DeckStyle.attentionInk.opacity(0.6), lineWidth: 1))
        } else if canCancel {
            TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.cancelimport"), variant: .quiet, disabled: busy) {
                if receipts.anyPositive {
                    confirmingCancel = true
                } else {
                    Task { await onAction("cancel_run", nil) }
                }
            }
            .accessibilityIdentifier(TakeoutPhotosAXID.cancelRun)
        }
    }

    // MARK: - Interrupted

    @ViewBuilder
    private func interruptedView(
        stage: TakeoutInterruptStage,
        reason: TakeoutInterruptReason,
        errorMessage: String?,
        chosenTotal: Int?,
        receipts: TakeoutReceiptCounts,
        remainingCount: Int?,
        autoResumes: Bool,
        canResumeInPlace: Bool
    ) -> some View {
        if stage == .scanning && reason != .sourceChanged {
            Text(strings.text("macos.desktopimportpage.takeoutphotos.interrupted.scanheading"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(SetupChromeColor.ink(for: scheme))
                .accessibilityAddTraits(.isHeader)
            Text(strings.text("macos.desktopimportpage.takeoutphotos.interrupted.scanbody"))
                .font(.callout)
                .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                .fixedSize(horizontal: false, vertical: true)
            TakeoutPhotosFlowLayout(spacing: 8) {
                if canResumeInPlace {
                    TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.scanagain"), variant: .secondary, disabled: busy) {
                        Task { await onAction("rescan_to_resume", nil) }
                    }
                }
                TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.dismiss"), variant: .quiet, disabled: busy) {
                    Task { await onAction("dismiss_run", nil) }
                }
                .accessibilityIdentifier(TakeoutPhotosAXID.dismissRun)
            }
        } else {
            switch reason {
            case .journalOffline:
                Text(strings.text(autoResumes ? "macos.desktopimportpage.takeoutphotos.interrupted.offlineautoheading" : "macos.desktopimportpage.takeoutphotos.interrupted.offlinemanualheading"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(SetupChromeColor.ink(for: scheme))
                    .accessibilityAddTraits(.isHeader)
                recapLinesView(receipts, includeZeroLine: true)
                Text(strings.text(autoResumes ? "macos.desktopimportpage.takeoutphotos.interrupted.offlineautobody" : (canResumeInPlace ? "macos.desktopimportpage.takeoutphotos.interrupted.offlinemanualinplacebody" : "macos.desktopimportpage.takeoutphotos.interrupted.offlinemanualrechoosebody")))
                    .font(.callout)
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                TakeoutPhotosFlowLayout(spacing: 8) {
                    if !autoResumes {
                        if canResumeInPlace {
                            TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.rescantoresume"), variant: .secondary, disabled: busy) {
                                Task { await onAction("rescan_to_resume", nil) }
                            }
                        } else {
                            TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.chooseexporttoresume"), variant: .secondary, disabled: busy) {
                                Task { await onAction("pick_export", nil) }
                            }
                        }
                    }
                    TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.stophere"), variant: .quiet, disabled: busy) {
                        Task { await onAction("dismiss_run", nil) }
                    }
                    .accessibilityIdentifier(TakeoutPhotosAXID.dismissRun)
                }
            case .appRestarted:
                if let total = chosenTotal, receipts.anyKnown {
                    Text(strings.plural("macos.desktopimportpage.takeoutphotos.interrupted.restartheadingcounts", count: total, extra: [
                        "doneDisplay": strings.formatCount(receipts.doneTotal),
                        "totalDisplay": strings.formatCount(total),
                    ]))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(SetupChromeColor.ink(for: scheme))
                        .accessibilityAddTraits(.isHeader)
                    recapLinesView(receipts, includeZeroLine: true)
                    let rem = remainingCount ?? max(0, total - receipts.doneTotal)
                    Text(strings.plural(canResumeInPlace ? "macos.desktopimportpage.takeoutphotos.interrupted.restartbodyinplace" : "macos.desktopimportpage.takeoutphotos.interrupted.restartbodyrechoose", count: rem))
                        .font(.callout)
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(strings.text("macos.desktopimportpage.takeoutphotos.interrupted.restartheadingplain"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(SetupChromeColor.ink(for: scheme))
                        .accessibilityAddTraits(.isHeader)
                    Text(strings.text("macos.desktopimportpage.takeoutphotos.interrupted.restartbodyunknown"))
                        .font(.callout)
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
                TakeoutPhotosFlowLayout(spacing: 8) {
                    if canResumeInPlace {
                        TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.rescantoresume"), variant: .secondary, disabled: busy) {
                            Task { await onAction("rescan_to_resume", nil) }
                        }
                    } else {
                        TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.chooseexporttoresume"), variant: .secondary, disabled: busy) {
                            Task { await onAction("pick_export", nil) }
                        }
                    }
                    TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.stophere"), variant: .quiet, disabled: busy) {
                        Task { await onAction("dismiss_run", nil) }
                    }
                }
            case .sourceMissing:
                Text(strings.text("macos.desktopimportpage.takeoutphotos.interrupted.missingheading"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DeckStyle.attentionInk)
                    .accessibilityAddTraits(.isHeader)
                recapLinesView(receipts, includeZeroLine: true)
                Text(strings.text("macos.desktopimportpage.takeoutphotos.interrupted.missingbody"))
                    .font(.callout)
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                TakeoutPhotosFlowLayout(spacing: 8) {
                    TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.locateexport"), variant: .secondary, disabled: busy) {
                        Task { await onAction("pick_export", nil) }
                    }
                    TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.stophere"), variant: .quiet, disabled: busy) {
                        Task { await onAction("dismiss_run", nil) }
                    }
                }
            case .sourceChanged:
                Text(strings.text("macos.desktopimportpage.takeoutphotos.interrupted.changedheading"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DeckStyle.attentionInk)
                    .accessibilityAddTraits(.isHeader)
                if stage == .transferring {
                    recapLinesView(receipts, includeZeroLine: true)
                    Text(strings.text("macos.desktopimportpage.takeoutphotos.interrupted.changedtransferbody"))
                        .font(.callout)
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(strings.text("macos.desktopimportpage.takeoutphotos.interrupted.changedscanbody"))
                        .font(.callout)
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
                TakeoutPhotosFlowLayout(spacing: 8) {
                    TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.startfreshscan"), variant: .secondary, disabled: busy) {
                        Task { await onAction("pick_export", nil) }
                    }
                    TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.stophere"), variant: .quiet, disabled: busy) {
                        Task { await onAction("dismiss_run", nil) }
                    }
                }
            case .journalError:
                Text(strings.text("macos.desktopimportpage.takeoutphotos.interrupted.restartheadingplain"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DeckStyle.attentionInk)
                    .accessibilityAddTraits(.isHeader)
                recapLinesView(receipts, includeZeroLine: true)
                if let msg = errorMessage {
                    Text(strings.text(canResumeInPlace ? "macos.desktopimportpage.takeoutphotos.interrupted.errorbodyinplacemsg" : "macos.desktopimportpage.takeoutphotos.interrupted.errorbodyrechoosemsg", ["errorMessage": msg]))
                        .font(.callout)
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(strings.text(canResumeInPlace ? "macos.desktopimportpage.takeoutphotos.interrupted.errorbodyinplace" : "macos.desktopimportpage.takeoutphotos.interrupted.errorbodyrechoose"))
                        .font(.callout)
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
                TakeoutPhotosFlowLayout(spacing: 8) {
                    if canResumeInPlace {
                        TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.rescantoresume"), variant: .secondary, disabled: busy) {
                            Task { await onAction("rescan_to_resume", nil) }
                        }
                    } else {
                        TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.chooseexporttoresume"), variant: .secondary, disabled: busy) {
                            Task { await onAction("pick_export", nil) }
                        }
                    }
                    TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.stophere"), variant: .quiet, disabled: busy) {
                        Task { await onAction("dismiss_run", nil) }
                    }
                }
            }
        }
    }

    // MARK: - Cancelled

    @ViewBuilder
    private func cancelledView(receipts: TakeoutReceiptCounts, importID: String?) -> some View {
        let partial = receipts.anyPositive
        Text(strings.text(partial ? "macos.desktopimportpage.takeoutphotos.cancelled.stoppedheading" : "macos.desktopimportpage.takeoutphotos.cancelled.heading"))
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(SetupChromeColor.ink(for: scheme))
            .accessibilityAddTraits(.isHeader)

        if partial {
            if let r = receipts.received, r > 0 {
                Text(strings.plural("macos.desktopimportpage.takeoutphotos.cancelled.received", count: r))
                    .font(.callout)
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let m = receipts.matchedOnReceipt, m > 0 {
                Text(strings.plural("macos.desktopimportpage.takeoutphotos.recap.matched", count: m))
                    .font(.callout)
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let s = receipts.suppressedAtReceipt, s > 0 {
                Text(strings.plural("macos.desktopimportpage.takeoutphotos.recap.suppressed", count: s))
                    .font(.callout)
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let l = receipts.leftOutAtReceipt, l > 0 {
                Text(strings.plural("macos.desktopimportpage.takeoutphotos.recap.leftout", count: l))
                    .font(.callout)
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(strings.text("macos.desktopimportpage.takeoutphotos.cancelled.nomore"))
                .font(.callout)
                .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text(strings.text("macos.desktopimportpage.takeoutphotos.cancelled.bodynone"))
                .font(.callout)
                .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                .fixedSize(horizontal: false, vertical: true)
        }

        TakeoutPhotosFlowLayout(spacing: 8) {
            if let importID {
                TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.viewinjournal"), variant: .secondary, disabled: false) {
                    onOpenImport(importID)
                }
                .accessibilityIdentifier(TakeoutPhotosAXID.viewImport)
            }
            TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.done"), variant: .quiet, disabled: busy) {
                Task { await onAction("dismiss_run", nil) }
            }
            .accessibilityIdentifier(TakeoutPhotosAXID.dismissRun)
        }
    }

    // MARK: - Completed

    @ViewBuilder
    private func completedView(
        importID: String?,
        scannedTotal: Int?,
        receipts: TakeoutReceiptCounts,
        localDups: Int,
        skippedUnsupported: Int,
        skippedUnreadable: Int,
        leftOutTotal: Int,
        earliest: String?,
        latest: String?
    ) -> some View {
        let received = receipts.received ?? 0
        let matched = receipts.matchedOnReceipt ?? 0
        let suppressed = receipts.suppressedAtReceipt ?? 0
        let leftOut = receipts.leftOutAtReceipt ?? 0

        if !receipts.anyPositive {
            let emptyKind = TakeoutPhotosModel.classifyEmptySelection(
                scannedTotal: scannedTotal,
                skippedUnsupportedFormat: skippedUnsupported,
                skippedUnreadable: skippedUnreadable
            )
            switch emptyKind {
            case .noPhotosFound:
                Text(strings.text("macos.desktopimportpage.takeoutphotos.empty.nophotos.heading"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(SetupChromeColor.ink(for: scheme))
                Text(strings.text("macos.desktopimportpage.takeoutphotos.empty.nophotos.body"))
                    .font(.callout)
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                    .fixedSize(horizontal: false, vertical: true)
            case .noEligiblePhotos:
                Text(strings.text("macos.desktopimportpage.takeoutphotos.empty.noeligible.heading"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(SetupChromeColor.ink(for: scheme))
                Text(strings.text("macos.desktopimportpage.takeoutphotos.empty.noeligible.body"))
                    .font(.callout)
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                if skippedUnsupported > 0 {
                    Text(strings.plural("macos.desktopimportpage.takeoutphotos.transfer.unsupportedskipped", count: skippedUnsupported))
                        .font(.caption)
                        .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                }
                if skippedUnreadable > 0 {
                    Text(strings.plural("macos.desktopimportpage.takeoutphotos.transfer.unreadableskipped", count: skippedUnreadable))
                        .font(.caption)
                        .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                }
            case .noMemorablePhotos:
                Text(strings.text("macos.desktopimportpage.takeoutphotos.empty.nomemorable.heading"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(SetupChromeColor.ink(for: scheme))
                Text(strings.plural("macos.desktopimportpage.takeoutphotos.empty.nomemorable.body", count: scannedTotal ?? 0))
                    .font(.callout)
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                if skippedUnsupported > 0 {
                    Text(strings.plural("macos.desktopimportpage.takeoutphotos.transfer.unsupportedskipped", count: skippedUnsupported))
                        .font(.caption)
                        .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                }
                if skippedUnreadable > 0 {
                    Text(strings.plural("macos.desktopimportpage.takeoutphotos.transfer.unreadableskipped", count: skippedUnreadable))
                        .font(.caption)
                        .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                }
                if localDups > 0 {
                    Text(strings.plural("macos.desktopimportpage.takeoutphotos.completed.localdups", count: localDups))
                        .font(.caption)
                        .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                }
            }
            TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.done"), variant: .secondary, disabled: busy) {
                Task { await onAction("dismiss_run", nil) }
            }
            .accessibilityIdentifier(TakeoutPhotosAXID.dismissRun)
        } else {
            if received == 0 && matched == 0 {
                Text(strings.text("macos.desktopimportpage.takeoutphotos.completed.stayedout.heading"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(SetupChromeColor.ink(for: scheme))
                if suppressed > 0 && leftOut == 0 {
                    Text(strings.plural("macos.desktopimportpage.takeoutphotos.completed.stayedout.allsuppressed", count: suppressed))
                        .font(.callout)
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                } else if leftOut > 0 && suppressed == 0 {
                    Text(strings.plural("macos.desktopimportpage.takeoutphotos.completed.stayedout.allleftout", count: leftOut))
                        .font(.callout)
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(strings.plural("macos.desktopimportpage.takeoutphotos.recap.suppressed", count: suppressed))
                        .font(.callout)
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                    Text(strings.plural("macos.desktopimportpage.takeoutphotos.recap.leftout", count: leftOut))
                        .font(.callout)
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                }
            } else if received == 0 && matched > 0 {
                Text(strings.text("macos.desktopimportpage.takeoutphotos.completed.matched.heading"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(SetupChromeColor.ink(for: scheme))
                if suppressed == 0 && leftOut == 0 {
                    Text(strings.plural("macos.desktopimportpage.takeoutphotos.completed.matched.allbody", count: matched))
                        .font(.callout)
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(strings.plural("macos.desktopimportpage.takeoutphotos.completed.matched.partialbody", count: matched))
                        .font(.callout)
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                    if suppressed > 0 {
                        Text(strings.plural("macos.desktopimportpage.takeoutphotos.completed.othersuppressed", count: suppressed))
                            .font(.callout)
                            .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                    }
                    if leftOut > 0 {
                        Text(strings.plural("macos.desktopimportpage.takeoutphotos.completed.otherleftout", count: leftOut))
                            .font(.callout)
                            .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                    }
                }
            } else {
                Text(strings.text("macos.desktopimportpage.takeoutphotos.completed.received.heading"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(SetupChromeColor.ink(for: scheme))
                if received > 1, let earliest, let latest, earliest != latest {
                    Text(strings.text("macos.desktopimportpage.takeoutphotos.completed.received.span", [
                        "display": strings.formatCount(received),
                        "earliest": earliest,
                        "latest": latest,
                    ]))
                        .font(.callout)
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                } else if let date = earliest ?? latest {
                    Text(strings.plural("macos.desktopimportpage.takeoutphotos.completed.received.single", count: received, extra: ["date": date]))
                        .font(.callout)
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(strings.plural("macos.desktopimportpage.takeoutphotos.completed.received.plain", count: received))
                        .font(.callout)
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if matched > 0 {
                    Text(strings.plural("macos.desktopimportpage.takeoutphotos.completed.othermatched", count: matched))
                        .font(.callout)
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                }
                if suppressed > 0 {
                    Text(strings.plural("macos.desktopimportpage.takeoutphotos.completed.othersuppressed", count: suppressed))
                        .font(.callout)
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                }
                if leftOut > 0 {
                    Text(strings.plural("macos.desktopimportpage.takeoutphotos.completed.otherleftout", count: leftOut))
                        .font(.callout)
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                }
                Text(strings.plural("macos.desktopimportpage.takeoutphotos.completed.availability", count: received))
                    .font(.caption)
                    .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text(strings.text(received > 0 ? "macos.desktopimportpage.takeoutphotos.completed.maincopyreceived" : "macos.desktopimportpage.takeoutphotos.completed.maincopyplain"))
                .font(.caption)
                .foregroundStyle(SetupChromeColor.faintInk(for: scheme))
                .fixedSize(horizontal: false, vertical: true)

            let details = completedDetailRows(
                matched: matched,
                suppressed: suppressed,
                leftOut: leftOut,
                localDups: localDups,
                skippedUnsupported: skippedUnsupported,
                leftOutTotal: leftOutTotal,
                skippedUnreadable: skippedUnreadable
            )
            if !details.isEmpty {
                DisclosureGroup(strings.text("macos.desktopimportpage.takeoutphotos.details.summary")) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(details, id: \.self) { row in
                            Text(row)
                                .font(.caption)
                                .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                        }
                    }
                    .padding(.top, 4)
                }
                .font(.caption.weight(.semibold))
            }

            TakeoutPhotosFlowLayout(spacing: 8) {
                if let importID {
                    TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.viewinjournal"), variant: .primary, disabled: false) {
                        onOpenImport(importID)
                    }
                    .accessibilityIdentifier(TakeoutPhotosAXID.viewImport)
                }
                TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.done"), variant: .secondary, disabled: busy) {
                    Task { await onAction("dismiss_run", nil) }
                }
                .accessibilityIdentifier(TakeoutPhotosAXID.dismissRun)
            }
        }
    }

    private func completedDetailRows(
        matched: Int,
        suppressed: Int,
        leftOut: Int,
        localDups: Int,
        skippedUnsupported: Int,
        leftOutTotal: Int,
        skippedUnreadable: Int
    ) -> [String] {
        var rows: [String] = []
        if matched > 0 { rows.append(strings.plural("macos.desktopimportpage.takeoutphotos.details.linked", count: matched)) }
        if suppressed > 0 { rows.append(strings.plural("macos.desktopimportpage.takeoutphotos.details.suppressed", count: suppressed)) }
        if leftOut > 0 { rows.append(strings.plural("macos.desktopimportpage.takeoutphotos.details.leftoutreceipt", count: leftOut)) }
        if localDups > 0 { rows.append(strings.plural("macos.desktopimportpage.takeoutphotos.details.localdups", count: localDups)) }
        if skippedUnsupported > 0 { rows.append(strings.plural("macos.desktopimportpage.takeoutphotos.details.unsupported", count: skippedUnsupported)) }
        if leftOutTotal > 0 { rows.append(strings.plural("macos.desktopimportpage.takeoutphotos.details.otherleftout", count: leftOutTotal)) }
        if skippedUnreadable > 0 { rows.append(strings.plural("macos.desktopimportpage.takeoutphotos.details.unreadable", count: skippedUnreadable)) }
        return rows
    }

    // MARK: - Failed

    @ViewBuilder
    private func failedView(
        inputKind: TakeoutInputKind?,
        hasTgz: Bool,
        reason: TakeoutFailureReason,
        errorMessage: String?,
        receipts: TakeoutReceiptCounts,
        importID: String?,
        canRetry: Bool
    ) -> some View {
        let partial = receipts.anyPositive

        switch reason {
        case .journalUnsupported:
            Text(strings.text("macos.desktopimportpage.takeoutphotos.unsupported.heading"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(DeckStyle.attentionInk)
                .accessibilityAddTraits(.isHeader)
            Text(strings.text("macos.desktopimportpage.takeoutphotos.unsupported.body"))
                .font(.callout)
                .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                .fixedSize(horizontal: false, vertical: true)
            TakeoutPhotosFlowLayout(spacing: 8) {
                TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.openupdates"), variant: .secondary, disabled: false) {
                    onOpenUpdates()
                }
                .accessibilityIdentifier(TakeoutPhotosAXID.openUpdates)
                TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.close"), variant: .quiet, disabled: busy) {
                    Task { await onAction("dismiss_run", nil) }
                }
                .accessibilityIdentifier(TakeoutPhotosAXID.dismissRun)
            }
        case .encryptedArchive:
            Text(strings.text("macos.desktopimportpage.takeoutphotos.failed.encrypted.heading"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(DeckStyle.attentionInk)
            Text(strings.text("macos.desktopimportpage.takeoutphotos.failed.encrypted.body"))
                .font(.callout)
                .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                .fixedSize(horizontal: false, vertical: true)
            TakeoutPhotosFlowLayout(spacing: 8) {
                TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.choosefolder"), variant: .secondary, disabled: busy) {
                    Task { await onAction("pick_export", nil) }
                }
                TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.close"), variant: .quiet, disabled: busy) {
                    Task { await onAction("dismiss_run", nil) }
                }
            }
        case .corruptArchive, .unreadableArchive:
            let isFolder = inputKind == .folder
            Text(strings.text(isFolder ? "macos.desktopimportpage.takeoutphotos.failed.folder.heading" : "macos.desktopimportpage.takeoutphotos.failed.archive.heading"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(DeckStyle.attentionInk)
            if partial { recapLinesView(receipts, includeZeroLine: false) }
            Text(strings.text(isFolder
                ? (partial ? "macos.desktopimportpage.takeoutphotos.failed.folder.bodypartial" : "macos.desktopimportpage.takeoutphotos.failed.folder.body")
                : (partial ? "macos.desktopimportpage.takeoutphotos.failed.archive.bodypartial" : "macos.desktopimportpage.takeoutphotos.failed.archive.body")))
                .font(.callout)
                .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                .fixedSize(horizontal: false, vertical: true)
            TakeoutPhotosFlowLayout(spacing: 8) {
                TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.chooseanotherexport"), variant: .secondary, disabled: busy) {
                    Task { await onAction("pick_export", nil) }
                }
                if let importID {
                    TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.viewinjournal"), variant: .secondary, disabled: false) {
                        onOpenImport(importID)
                    }
                }
                TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.close"), variant: .quiet, disabled: busy) {
                    Task { await onAction("dismiss_run", nil) }
                }
            }
        case .insufficientSpace:
            Text(strings.text("macos.desktopimportpage.takeoutphotos.failed.space.heading"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(DeckStyle.attentionInk)
            if partial { recapLinesView(receipts, includeZeroLine: false) }
            Text(strings.text(partial ? "macos.desktopimportpage.takeoutphotos.failed.space.bodypartial" : "macos.desktopimportpage.takeoutphotos.failed.space.body"))
                .font(.callout)
                .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                .fixedSize(horizontal: false, vertical: true)
            TakeoutPhotosFlowLayout(spacing: 8) {
                if canRetry {
                    TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.tryagain"), variant: .secondary, disabled: busy) {
                        Task { await onAction("retry_run", nil) }
                    }
                }
                if let importID {
                    TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.viewinjournal"), variant: .secondary, disabled: false) {
                        onOpenImport(importID)
                    }
                }
                TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.close"), variant: .quiet, disabled: busy) {
                    Task { await onAction("dismiss_run", nil) }
                }
            }
        case .limit:
            Text(strings.text(hasTgz ? "macos.desktopimportpage.takeoutphotos.failed.limittgz.heading" : "macos.desktopimportpage.takeoutphotos.failed.limit.heading"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(DeckStyle.attentionInk)
            if partial { recapLinesView(receipts, includeZeroLine: false) }
            Text(strings.text(hasTgz
                ? (partial ? "macos.desktopimportpage.takeoutphotos.failed.limittgz.bodypartial" : "macos.desktopimportpage.takeoutphotos.failed.limittgz.body")
                : (partial ? "macos.desktopimportpage.takeoutphotos.failed.limit.bodypartial" : "macos.desktopimportpage.takeoutphotos.failed.limit.body")))
                .font(.callout)
                .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                .fixedSize(horizontal: false, vertical: true)
            // Non-retryable capacity limit: never renders retry_run.
            TakeoutPhotosFlowLayout(spacing: 8) {
                TakeoutPhotosButton(
                    title: strings.text(hasTgz ? "macos.desktopimportpage.takeoutphotos.action.choosefolder" : "macos.desktopimportpage.takeoutphotos.action.chooseanotherexport"),
                    variant: .secondary,
                    disabled: busy
                ) {
                    Task { await onAction("pick_export", nil) }
                }
                if let importID {
                    TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.viewinjournal"), variant: .secondary, disabled: false) {
                        onOpenImport(importID)
                    }
                }
                TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.close"), variant: .quiet, disabled: busy) {
                    Task { await onAction("dismiss_run", nil) }
                }
            }
        case .noPhotos:
            Text(strings.text("macos.desktopimportpage.takeoutphotos.issue.notphotos.heading"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(DeckStyle.attentionInk)
            Text(strings.text("macos.desktopimportpage.takeoutphotos.issue.notphotos.body"))
                .font(.callout)
                .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                .fixedSize(horizontal: false, vertical: true)
            TakeoutPhotosFlowLayout(spacing: 8) {
                TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.chooseanotherexport"), variant: .secondary, disabled: busy) {
                    Task { await onAction("pick_export", nil) }
                }
                TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.close"), variant: .quiet, disabled: busy) {
                    Task { await onAction("dismiss_run", nil) }
                }
            }
        case .selectionFailed, .sourceChanged, .other:
            Text(strings.text("macos.desktopimportpage.takeoutphotos.failed.generic.heading"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(DeckStyle.attentionInk)
            if partial { recapLinesView(receipts, includeZeroLine: false) }
            if let msg = errorMessage {
                Text(strings.text(partial ? "macos.desktopimportpage.takeoutphotos.failed.generic.bodypartialmsg" : "macos.desktopimportpage.takeoutphotos.failed.generic.bodymsg", ["errorMessage": msg]))
                    .font(.callout)
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(strings.text(partial ? "macos.desktopimportpage.takeoutphotos.failed.generic.bodypartial" : "macos.desktopimportpage.takeoutphotos.failed.generic.body"))
                    .font(.callout)
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
            TakeoutPhotosFlowLayout(spacing: 8) {
                if canRetry {
                    TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.tryagain"), variant: .secondary, disabled: busy) {
                        Task { await onAction("retry_run", nil) }
                    }
                }
                if let importID {
                    TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.viewinjournal"), variant: .secondary, disabled: false) {
                        onOpenImport(importID)
                    }
                }
                TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.close"), variant: .quiet, disabled: busy) {
                    Task { await onAction("dismiss_run", nil) }
                }
            }
        }
    }

    @ViewBuilder
    private func recapLinesView(_ receipts: TakeoutReceiptCounts, includeZeroLine: Bool) -> some View {
        if receipts.anyKnown {
            if !receipts.anyPositive {
                if includeZeroLine {
                    Text(strings.text("macos.desktopimportpage.takeoutphotos.recap.none"))
                        .font(.callout)
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                }
            } else {
                if let r = receipts.received, r > 0 {
                    Text(strings.plural("macos.desktopimportpage.takeoutphotos.recap.received", count: r))
                        .font(.callout)
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                }
                if let m = receipts.matchedOnReceipt, m > 0 {
                    Text(strings.plural("macos.desktopimportpage.takeoutphotos.recap.matched", count: m))
                        .font(.callout)
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                }
                if let s = receipts.suppressedAtReceipt, s > 0 {
                    Text(strings.plural("macos.desktopimportpage.takeoutphotos.recap.suppressed", count: s))
                        .font(.callout)
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                }
                if let l = receipts.leftOutAtReceipt, l > 0 {
                    Text(strings.plural("macos.desktopimportpage.takeoutphotos.recap.leftout", count: l))
                        .font(.callout)
                        .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                }
            }
        }
    }
}

private struct TakeoutPhotosAvailabilityBox: View {
    let availability: TakeoutPhotosAvailability
    let strings: TakeoutPhotosStrings
    let busy: Bool
    let showClose: Bool
    let onAction: @MainActor (String, String?) async -> Void
    let onOpenUpdates: @MainActor () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if availability == .journalUnsupported {
                Text(strings.text("macos.desktopimportpage.takeoutphotos.unsupported.heading"))
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(DeckStyle.attentionInk)
                Text(strings.text("macos.desktopimportpage.takeoutphotos.unsupported.body"))
                    .font(.caption)
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                TakeoutPhotosFlowLayout(spacing: 8) {
                    TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.openupdates"), variant: .secondary, disabled: false) {
                        onOpenUpdates()
                    }
                    .accessibilityIdentifier(TakeoutPhotosAXID.openUpdates)
                    if showClose {
                        TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.close"), variant: .quiet, disabled: busy) {
                            Task { await onAction("dismiss_run", nil) }
                        }
                    }
                }
            } else {
                Text(strings.text(availabilityKey))
                    .font(.caption)
                    .foregroundStyle(SetupChromeColor.softInk(for: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                if availability == .journalOffline || availability == .serviceUnavailable {
                    TakeoutPhotosButton(title: strings.text("macos.desktopimportpage.takeoutphotos.action.tryagain"), variant: .secondary, disabled: busy) {
                        Task { await onAction("retry_run", nil) }
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(SetupChromeColor.sheet(for: scheme)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(SetupChromeColor.hairline(for: scheme), lineWidth: 1))
    }

    private var availabilityKey: String {
        switch availability {
        case .unpaired: return "macos.desktopimportpage.takeoutphotos.availability.unpaired"
        case .markUnconfirmed: return "macos.desktopimportpage.takeoutphotos.availability.markunconfirmed"
        case .journalOffline: return "macos.desktopimportpage.takeoutphotos.availability.offline"
        case .featureDisabled: return "macos.desktopimportpage.takeoutphotos.availability.featuredisabled"
        case .serviceUnavailable, .storeUnreadable, .ready, .journalUnsupported:
            return "macos.desktopimportpage.takeoutphotos.availability.serviceunavailable"
        }
    }
}

enum TakeoutPhotosButtonVariant: Sendable, Equatable {
    case primary
    case secondary
    case quiet
    case danger
}

struct TakeoutActionPresentation: Identifiable, Sendable, Equatable {
    let titleKey: String
    let title: String
    let variant: TakeoutPhotosButtonVariant
    let action: String

    var id: String { "\(action):\(titleKey)" }
}

struct TakeoutBlockingIssuePresentation: Sendable, Equatable {
    let heading: String
    let body: String
    let buttons: [TakeoutActionPresentation]
}

struct TakeoutPreparingSummaryPresentation: Sendable, Equatable {
    let summaryLine: String?
    let showTgzNote: Bool
}

private struct TakeoutPhotosButton: View {
    let title: String
    let variant: TakeoutPhotosButtonVariant
    let disabled: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: variant == .quiet ? .medium : .semibold))
                .foregroundStyle(foregroundColor.opacity(disabled ? 0.5 : 1.0))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(backgroundColor))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(borderColor, lineWidth: borderWidth))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private var foregroundColor: Color {
        switch variant {
        case .primary: return SetupChromeColor.primaryLabel
        case .secondary: return SetupChromeColor.ink(for: scheme)
        case .quiet: return SetupChromeColor.softInk(for: scheme)
        case .danger: return Color.white
        }
    }

    private var backgroundColor: Color {
        switch variant {
        case .primary: return SetupChromeColor.solOrange.opacity(disabled ? 0.45 : 1.0)
        case .secondary: return SetupChromeColor.card(for: scheme)
        case .quiet: return Color.clear
        case .danger: return DeckStyle.attentionInk.opacity(disabled ? 0.45 : 1.0)
        }
    }

    private var borderColor: Color {
        switch variant {
        case .primary, .danger: return Color.clear
        case .secondary, .quiet: return SetupChromeColor.hairline2(for: scheme)
        }
    }

    private var borderWidth: CGFloat {
        switch variant {
        case .primary, .danger: return 0
        case .secondary, .quiet: return 1
        }
    }
}
