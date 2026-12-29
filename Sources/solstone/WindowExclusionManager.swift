// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import Foundation
import os
@preconcurrency import ScreenCaptureKit

protocol DisplayIDProvider {
    var displayID: CGDirectDisplayID { get }
}

/// A display a filter can be made for.
@MainActor
protocol FilterableDisplay: DisplayIDProvider {
    func makeFilter(_ shape: FilterShape, from listing: ShareableListing) -> SCContentFilter
}

/// What ScreenCaptureKit listed. A filter names applications and windows from `content`.
struct ShareableListing {
    var pids: Set<pid_t> = []
    var windowIDs: Set<CGWindowID> = []
    var content: SCShareableContent?

    @MainActor static func current() async throws -> ShareableListing {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        return ShareableListing(
            pids: Set(content.applications.map(\.processID)),
            windowIDs: Set(content.windows.map(\.windowID)),
            content: content
        )
    }
}

extension SCDisplay: DisplayIDProvider {}

extension SCDisplay: FilterableDisplay {
    func makeFilter(_ shape: FilterShape, from listing: ShareableListing) -> SCContentFilter {
        let apps = listing.content?.applications ?? []
        switch shape {
        case .leavingOut(let pids, let lettingIn):
            return SCContentFilter(
                display: self,
                excludingApplications: apps.filter { pids.contains($0.processID) },
                exceptingWindows: (listing.content?.windows ?? []).filter { lettingIn.contains($0.windowID) }
            )
        case .only(let pids):
            return SCContentFilter(display: self, including: apps.filter { pids.contains($0.processID) }, exceptingWindows: [])
        }
    }
}

@MainActor private var contentFilterKeptOutKey: UInt8 = 0
@MainActor private var contentFilterListingFailureKey: UInt8 = 0

extension SCContentFilter {
    /// The applications this exact filter keeps out whole. The claim travels with the object a
    /// stream runs, so it can't drift from what that stream holds. A filter never tagged keeps
    /// out nothing.
    @MainActor var keptOutPIDs: Set<pid_t> {
        get { objc_getAssociatedObject(self, &contentFilterKeptOutKey) as? Set<pid_t> ?? [] }
        set { objc_setAssociatedObject(self, &contentFilterKeptOutKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    /// Set when nothing could be listed and no earlier filter would do. It holds the reason, and a
    /// stream must not start on this filter. `WindowExclusionManager` sends one it can start on.
    @MainActor var listingFailure: NSError? {
        get { objc_getAssociatedObject(self, &contentFilterListingFailureKey) as? NSError }
        set { objc_setAssociatedObject(self, &contentFilterListingFailureKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }
}

/// Keeps excluded apps, private browser windows and title-pattern windows out of screen capture.
///
/// The capture filter keeps whole applications out and lets chosen windows of theirs back in
/// (`SCContentFilter(display:excludingApplications:exceptingWindows:)`). A window of a kept-out
/// application that has not been let back in is never captured, including one opened after the
/// filter was made. So a new private window, or a new window of an excluded app, cannot reach a
/// frame before it is checked, and no segment's stream starts before it has a filter that keeps the
/// current plan.
@MainActor
final class WindowExclusionManager {
    private var settings: ExclusionSettings
    private var readsAccessibilityTitles: Bool
    /// The website rule's additions to what capture keeps out. Picture in Picture is drawn by a
    /// system agent, not the browser, so no page check can vouch for it, and while the rule can't
    /// read Safari's addresses, Safari sits out whole.
    private var siteRuleNames: Set<String> = []
    /// An apply reached a stream, or may have, without committing. The stream's filter is unknown,
    /// so an equal plan can't be skipped.
    private var needsReapply = false
    /// Rises when a new segment takes its filter, so a tick that straddled it can't commit.
    private var filterEpoch: UInt64 = 0
    private var planner = ExclusionPlanner()
    private(set) var currentPlan: ExclusionPlan = .empty
    /// The last filters applied that leave applications out by name, and what they say. Reused if
    /// content cannot be listed when a segment starts and they still keep the plan.
    private var lastFilters: AppliedFilters?
    /// The filters in use name what may be captured, because an application to keep out isn't listed.
    private var isNamingWhatMayBeCaptured = false
    private var tickTimer: Timer?
    private var isStreamReady = false
    private var isTicking = false
    private var runningAppsByPID: [pid_t: ExclusionApp] = [:]
    private var nonAppPIDs: Set<pid_t> = []
    private var hasSeededRunningApps = false
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
    private let workspaceNotificationCenter: NotificationCenter
    private let onScreenWindowsProvider: @MainActor () -> [ExclusionWindow]
    private let runningAppsProvider: @MainActor () -> [ExclusionApp]
    private let lookupRunningApp: @MainActor (pid_t) -> ExclusionApp?
    private let listContent: @MainActor () async throws -> ShareableListing
    private let notificationAppExtractor: @Sendable (Notification) -> ExclusionApp?
    private var onFiltersChanged: (@MainActor ([CGDirectDisplayID: SCContentFilter]) async throws -> Void)?
    private var allDisplays: (@MainActor () -> [any FilterableDisplay]?)?
    private var isRecording: (@MainActor () -> Bool)?
    private let reader = AccessibilityTitleReader()
    private let verbose: Bool
    private var lastLogTime: Date = .distantPast

    /// How often windows are re-checked. Capture runs at 1 frame per second, so a new ordinary
    /// window of a held browser is let back in by the next frame or the one after.
    static let tickInterval: TimeInterval = 1.0

    init(
        excludedAppNames: [String],
        excludePrivateBrowsing: Bool,
        excludedTitlePatterns: [String],
        readsAccessibilityTitles: Bool = false,
        verbose: Bool = false,
        onScreenWindowsProvider: @MainActor @escaping () -> [ExclusionWindow] = { WindowExclusionManager.onScreenWindows() },
        runningAppsProvider: @MainActor @escaping () -> [ExclusionApp] = {
            NSWorkspace.shared.runningApplications.map {
                ExclusionApp(pid: $0.processIdentifier, name: $0.localizedName ?? "", bundleIdentifier: $0.bundleIdentifier)
            }
        },
        lookupRunningApp: @MainActor @escaping (pid_t) -> ExclusionApp? = { pid in
            NSRunningApplication(processIdentifier: pid).map {
                ExclusionApp(pid: $0.processIdentifier, name: $0.localizedName ?? "", bundleIdentifier: $0.bundleIdentifier)
            }
        },
        listContent: @MainActor @escaping () async throws -> ShareableListing = { try await ShareableListing.current() },
        workspaceNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        notificationAppExtractor: @Sendable @escaping (Notification) -> ExclusionApp? = { notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return nil }
            return ExclusionApp(pid: app.processIdentifier, name: app.localizedName ?? "", bundleIdentifier: app.bundleIdentifier)
        }
    ) {
        self.verbose = verbose
        self.readsAccessibilityTitles = readsAccessibilityTitles
        self.onScreenWindowsProvider = onScreenWindowsProvider
        self.runningAppsProvider = runningAppsProvider
        self.lookupRunningApp = lookupRunningApp
        self.listContent = listContent
        self.workspaceNotificationCenter = workspaceNotificationCenter
        self.notificationAppExtractor = notificationAppExtractor
        self.settings = ExclusionSettings(
            excludedAppNames: excludedAppNames,
            excludePrivateBrowsing: excludePrivateBrowsing,
            accessibilityTitlesWorking: false,
            titlePatterns: excludedTitlePatterns
        )
    }

    func configure(
        onFiltersChanged: @MainActor @escaping ([CGDirectDisplayID: SCContentFilter]) async throws -> Void,
        allDisplays: @MainActor @escaping () -> [any FilterableDisplay]?,
        isRecording: @MainActor @escaping () -> Bool
    ) {
        self.onFiltersChanged = onFiltersChanged
        self.allDisplays = allDisplays
        self.isRecording = isRecording

        guard observers.isEmpty else { return }
        let center = workspaceNotificationCenter
        let extractApp = notificationAppExtractor
        observers.append(center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] notification in
            let app = extractApp(notification)
            MainActor.assumeIsolated {
                guard let self else { return }
                if let app, app.pid > 0 {
                    if self.hasSeededRunningApps {
                        self.runningAppsByPID[app.pid] = app
                        self.nonAppPIDs.remove(app.pid)
                    }
                }
                Task { @MainActor [weak self] in await self?.tick() }
            }
        })
        observers.append(center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] notification in
            let app = extractApp(notification)
            MainActor.assumeIsolated {
                guard let self else { return }
                if let app, app.pid > 0 {
                    self.runningAppsByPID.removeValue(forKey: app.pid)
                    self.nonAppPIDs.remove(app.pid)
                }
                Task { @MainActor [weak self] in await self?.tick() }
            }
        })
        for name in [
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didDeactivateApplicationNotification,
        ] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in await self?.tick() }
            })
        }
    }

    deinit {
        for observer in observers {
            workspaceNotificationCenter.removeObserver(observer)
        }
        MainActor.assumeIsolated {
            tickTimer?.invalidate()
        }
    }

    var hasExclusions: Bool {
        !settings.excludedAppNames.isEmpty || !siteRuleNames.isEmpty || settings.excludePrivateBrowsing || !settings.titlePatterns.isEmpty
    }

    var excludedAppNames: Set<String> { settings.excludedAppNames.union(siteRuleNames) }
    var excludePrivateBrowsing: Bool { settings.excludePrivateBrowsing }
    var excludedTitlePatterns: [String] { settings.titlePatterns }
    var isReadingAccessibilityTitles: Bool { readsAccessibilityTitles }

    /// Bundle identifiers and owner names, lowercased as `ExclusionSettings` holds them.
    private static let pictureInPictureNames: Set<String> = ["com.apple.pipagent", "picture in picture"]
    private static let safariNames: Set<String> = ["com.apple.safari", "safari"]

    func setSiteRule(active: Bool, keptOutBrowsers: Set<PrivateBrowser>) {
        var names: Set<String> = active ? Self.pictureInPictureNames : []
        if active {
            if keptOutBrowsers.contains(.safari) {
                names.formUnion(Self.safariNames)
            }
            for browser in keptOutBrowsers where PrivateBrowser.perPollReadBrowsers.contains(browser) {
                names.insert(browser.bundleIdentifier.lowercased())
            }
        }
        guard names != siteRuleNames else { return }
        siteRuleNames = names
        Logger.capture.info("Website rule: active=\(active, privacy: .public) keptOutBrowsers=\(keptOutBrowsers.count, privacy: .public)")
        Task { await tick() }
    }

    func updateExclusions(
        excludedAppNames: [String],
        excludePrivateBrowsing: Bool,
        excludedTitlePatterns: [String],
        readsAccessibilityTitles: Bool
    ) {
        self.readsAccessibilityTitles = readsAccessibilityTitles
        settings = ExclusionSettings(
            excludedAppNames: excludedAppNames,
            excludePrivateBrowsing: excludePrivateBrowsing,
            accessibilityTitlesWorking: settings.accessibilityTitlesWorking && readsAccessibilityTitles,
            titlePatterns: excludedTitlePatterns
        )
        Logger.capture.info("Updated window exclusions: \(excludedAppNames.count, privacy: .public) apps, \(excludedTitlePatterns.count, privacy: .public) title patterns, privateBrowsing=\(excludePrivateBrowsing, privacy: .public), accessibilityTitles=\(readsAccessibilityTitles, privacy: .public)")
        Task { await tick() }
    }

    /// The filters a new segment's streams start with: the current plan, freshly computed. If
    /// ScreenCaptureKit cannot list content, the last applied filters are reused while they still
    /// keep the plan. Otherwise the filters carry a `listingFailure`, and the streams wait for the
    /// first tick that can list it. `base`, which keeps nothing out, is used only when there is
    /// nothing to keep out.
    func filtersForNewSegment(
        displays: [any FilterableDisplay],
        base: [CGDirectDisplayID: SCContentFilter]
    ) async -> [CGDirectDisplayID: SCContentFilter] {
        isStreamReady = false
        filterEpoch &+= 1
        let epoch = filterEpoch
        let plan = await computePlan(forceRefreshApps: true)
        guard plan.hiddenPIDs.isEmpty == false else {
            guard epoch == filterEpoch else { return base }
            currentPlan = plan
            noteApplied(base, shape: .leavingOut([], lettingIn: []))
            needsReapply = false
            return base
        }
        do {
            let (filters, choice) = try await self.filters(for: plan, displays: displays)
            // This segment was given up on, and a newer one has taken its own filters.
            guard epoch == filterEpoch else { return filters }
            // An app or window ScreenCaptureKit did not list yet is retried on the first tick.
            currentPlan = choice.isComplete ? plan : .empty
            needsReapply = !choice.isComplete
            noteApplied(filters, shape: choice.shape)
            return filters
        } catch {
            currentPlan = .empty  // re-applied on the first tick
            needsReapply = true
            let keys = Self.filterMapKeys(from: displays)
            if let lastFilters, keys.isSubset(of: Set(lastFilters.filters.keys)),
               plan.isKept(byLeavingOut: lastFilters.leftOut, lettingIn: lastFilters.letIn, onScreen: onScreenWindowsProvider()) {
                Logger.capture.error("Window exclusion: could not list shareable content for a new segment, reusing the last filters: \(error, privacy: .public)")
                return lastFilters.filters
            }
            Logger.capture.error("Window exclusion: could not list shareable content for a new segment, \(displays.count, privacy: .public) display(s) wait for it: \(error, privacy: .public)")
            return Dictionary(uniqueKeysWithValues: displays.map { display in
                let filter = display.makeFilter(.only([]), from: ShareableListing())
                filter.listingFailure = error as NSError
                return (display.displayID, filter)
            })
        }
    }

    private struct AppliedFilters {
        var filters: [CGDirectDisplayID: SCContentFilter]
        var leftOut: Set<pid_t>
        var letIn: Set<CGWindowID>
    }

    /// Records the filters now in use. Ones that name what may be captured are never reused: an
    /// application opened since would be missing from them.
    private func noteApplied(_ filters: [CGDirectDisplayID: SCContentFilter], shape: FilterShape) {
        switch shape {
        case .leavingOut(let leftOut, let letIn):
            lastFilters = AppliedFilters(filters: filters, leftOut: leftOut, letIn: letIn)
            if isNamingWhatMayBeCaptured {
                isNamingWhatMayBeCaptured = false
                Logger.capture.info("Window exclusion: leaving apps out by name again, apps=\(leftOut.count, privacy: .public)")
            }
        case .only(let pids):
            if !isNamingWhatMayBeCaptured {
                isNamingWhatMayBeCaptured = true
                Logger.capture.info("Window exclusion: an app to keep out is not listed, capturing only \(pids.count, privacy: .public) listed apps for now")
            }
        }
    }

    func streamBecameReady() async {
        guard isRecording?() == true else { return }
        isStreamReady = true
        await tick()
        guard isStreamReady, isRecording?() == true else { return }
        startTimer()
    }

    func resetForNewSegment() {
        isStreamReady = false
    }

    func stop() {
        isStreamReady = false
        tickTimer?.invalidate()
        tickTimer = nil
    }

    internal var isTickTimerActiveForTesting: Bool { tickTimer != nil }

    internal func computePlanForTesting(forceRefreshApps: Bool = false) async -> ExclusionPlan {
        await computePlan(forceRefreshApps: forceRefreshApps)
    }

    nonisolated static func filterMapKeys(from displays: [any DisplayIDProvider]) -> Set<CGDirectDisplayID> {
        Set(displays.map(\.displayID))
    }

    /// Commits `plan` only if applying it succeeds and the filter could say all of it, so a failed
    /// or partial update is retried on the next tick and the manager never reports windows kept out
    /// that the stream is still capturing. (A just-launched app can be missing from shareable content
    /// for a moment; committing that plan would leave the app captured until the plan next changed.)
    func reconcile(plan: ExclusionPlan, apply: () async throws -> Bool) async {
        guard plan != currentPlan || needsReapply else { return }
        do {
            if try await apply() {
                currentPlan = plan
                needsReapply = false
            } else {
                needsReapply = true
                // A kept-out app absent from shareable content may have terminated without
                // delivering a workspace notification; re-seed on the next tick so a dead PID
                // cannot pin needsReapply for the rest of the segment.
                hasSeededRunningApps = false
            }
        } catch {
            needsReapply = true
            Logger.capture.warning("Failed to update content filter: \(error, privacy: .public)")
        }
    }

    private func startTimer() {
        tickTimer?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: Self.tickInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.tick() }
        }
        timer.tolerance = 0.25
        tickTimer = timer
    }

    private func tick() async {
        guard !isTicking,
              isRecording?() == true,
              isStreamReady,
              let displays = allDisplays?(),
              !displays.isEmpty else { return }
        isTicking = true
        defer { isTicking = false }

        let epoch = filterEpoch
        let plan = await computePlan(forceRefreshApps: false)
        await reconcile(plan: plan) { [self] in
            let (filters, choice) = try await self.filters(for: plan, displays: displays)
            // A new segment took its own filters while this listed. Its streams may be waiting, and
            // this plan was made for the one before.
            guard epoch == filterEpoch else { return false }
            try await onFiltersChanged?(filters)
            guard epoch == filterEpoch else { return false }
            noteApplied(filters, shape: choice.shape)
            return choice.isComplete
        }
        logPlan(plan)
    }

    internal var plannedSettings: ExclusionSettings {
        var planned = settings
        planned.excludedAppNames.formUnion(siteRuleNames)
        return planned
    }

    private func currentRunningApps(for windows: [ExclusionWindow], forceRefresh: Bool) -> [ExclusionApp] {
        if !hasSeededRunningApps || forceRefresh {
            runningAppsByPID = Dictionary(
                runningAppsProvider()
                    .filter { $0.pid > 0 }
                    .map { ($0.pid, $0) },
                uniquingKeysWith: { _, latest in latest }
            )
            nonAppPIDs.removeAll()
            hasSeededRunningApps = true
        } else {
            let liveWindowPIDs = Set(windows.map(\.pid))
            nonAppPIDs.formIntersection(liveWindowPIDs)
            for pid in liveWindowPIDs where pid > 0 && runningAppsByPID[pid] == nil && !nonAppPIDs.contains(pid) {
                if let app = lookupRunningApp(pid), app.pid > 0 {
                    runningAppsByPID[app.pid] = app
                } else {
                    nonAppPIDs.insert(pid)
                }
            }
        }
        return Array(runningAppsByPID.values)
    }

    private func computePlan(forceRefreshApps: Bool) async -> ExclusionPlan {
        guard hasExclusions else {
            if forceRefreshApps {
                hasSeededRunningApps = false
                runningAppsByPID.removeAll()
                nonAppPIDs.removeAll()
            }
            return .empty
        }
        let reader = self.reader
        if readsAccessibilityTitles && settings.excludePrivateBrowsing {
            let access = await Task.detached { reader.browserAccess() }.value
            settings.accessibilityTitlesWorking = access.readsAny
            settings.unreadableBrowsers = Set(access.missing)
        } else {
            settings.accessibilityTitlesWorking = false
        }

        let windows = onScreenWindowsProvider()
        let apps = currentRunningApps(for: windows, forceRefresh: forceRefreshApps)
        let pids = planner.windowsNeedingAccessibilityTitles(windows: windows, apps: apps, settings: settings)
        var titles: [CGWindowID: String] = [:]
        if !pids.isEmpty {
            titles = await Task.detached {
                var all: [CGWindowID: String] = [:]
                for pid in pids { all.merge(reader.titles(pid: pid)) { first, _ in first } }
                return all
            }.value
        }
        return planner.plan(windows: windows, apps: apps, settings: plannedSettings, accessibilityTitles: titles, now: Date())
    }

    private static func onScreenWindows() -> [ExclusionWindow] {
        OnScreenWindowList.copyOnScreenInfo().compactMap { window in
            guard let id = window[kCGWindowNumber as String] as? CGWindowID,
                  let pid = window[kCGWindowOwnerPID as String] as? Int,
                  let layer = window[kCGWindowLayer as String] as? Int else { return nil }
            return ExclusionWindow(
                id: id,
                pid: pid_t(pid),
                ownerName: window[kCGWindowOwnerName as String] as? String ?? "",
                title: window[kCGWindowName as String] as? String ?? "",
                layer: layer
            )
        }
    }

    /// The filters for `plan`, and what they say.
    private func filters(
        for plan: ExclusionPlan,
        displays: [any FilterableDisplay]
    ) async throws -> ([CGDirectDisplayID: SCContentFilter], FilterChoice) {
        let listing = try await listContent()
        // Read after the listing, so a window opened while it ran counts.
        let onScreenPIDs = plan.hiddenPIDs.isSubset(of: listing.pids) ? [] : Set(onScreenWindowsProvider().map(\.pid))
        let choice = plan.filterChoice(listedPIDs: listing.pids, listedWindowIDs: listing.windowIDs, onScreenPIDs: onScreenPIDs)
        let filters = Dictionary(uniqueKeysWithValues: displays.map { display in
            let filter = display.makeFilter(choice.shape, from: listing)
            filter.keptOutPIDs = choice.keptOutWhole
            return (display.displayID, filter)
        })
        return (filters, choice)
    }

    private func logPlan(_ plan: ExclusionPlan) {
        guard plan != .empty, Date().timeIntervalSince(lastLogTime) >= 10 else { return }
        lastLogTime = Date()
        Logger.capture.info("Window exclusion: apps-kept-out=\(plan.hiddenPIDs.count, privacy: .public) excluded-app=\(plan.excludedAppCount, privacy: .public) private=\(plan.privateWindowCount, privacy: .public) held=\(plan.heldWindowCount, privacy: .public) title-pattern=\(plan.titlePatternCount, privacy: .public) accessibility=\(self.settings.accessibilityTitlesWorking, privacy: .public)")
    }
}
