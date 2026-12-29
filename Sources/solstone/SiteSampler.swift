// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation

public enum SiteWindowObservation {
    public static func isProcessAliveProduction(_ pid: pid_t) -> Bool {
        if kill(pid, 0) == 0 { return true }
        return errno != ESRCH
    }

    public static func copyApplicationWindowsAX(_ pid: pid_t) -> [AXUIElement]? {
        guard AccessibilityTitleReader.mayRead(pid: pid) else { return nil }
        let appRef = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appRef, 0.05)
        var windowsValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appRef, kAXWindowsAttribute as CFString, &windowsValue) == .success,
              let winList = windowsValue as? [AXUIElement] else {
            return nil
        }
        return winList
    }

    public static func observeSiteWindow(
        wid: CGWindowID,
        pid: pid_t,
        title: String,
        isProcessAlive: @Sendable (pid_t) -> Bool = isProcessAliveProduction,
        copyWindows: @Sendable (pid_t) -> [AXUIElement]? = copyApplicationWindowsAX
    ) -> (initialAXTitle: String?, walk: WebAreaWalkResult, finalAXTitle: String?, windowMissing: Bool) {
        guard isProcessAlive(pid) else {
            return (nil, WebAreaWalkResult(urls: [], completeness: .axError), nil, true)
        }

        guard let winList = copyWindows(pid) else {
            return (title, WebAreaWalkResult(urls: [], completeness: .axError), title, false)
        }

        guard let targetWindow = winList.first(where: {
            var w: CGWindowID = 0
            return _AXUIElementGetWindow($0, &w) == .success && w == wid
        }) else {
            return (nil, WebAreaWalkResult(urls: [], completeness: .axError), nil, true)
        }

        AXUIElementSetMessagingTimeout(targetWindow, 0.025)
        func readStr(_ attr: String) -> String? {
            var val: CFTypeRef?
            guard AXUIElementCopyAttributeValue(targetWindow, attr as CFString, &val) == .success else { return nil }
            return val as? String
        }
        let initial = readStr(kAXTitleAttribute)
        let walk = WebAreaWalker.walk(targetWindow, mode: .everyTopLevel)
        let final = readStr(kAXTitleAttribute)
        return (initial, walk, final, false)
    }
}

struct SiteVisibleWindow: Sendable, Equatable {
    let windowID: CGWindowID
    let pid: pid_t
    let layer: Int
    let title: String

    init(windowID: CGWindowID, pid: pid_t, layer: Int, title: String) {
        self.windowID = windowID
        self.pid = pid
        self.layer = layer
        self.title = title
    }
}

struct SiteSamplerHooks: Sendable {
    struct RunningApp: Sendable, Equatable {
        let pid: pid_t
        let bundleIdentifier: String?
    }

    private var safariPIDsOverride: (@Sendable () -> Set<pid_t>)?
    private var pipPIDsOverride: (@Sendable () -> Set<pid_t>)?
    private var chromePIDsOverride: (@Sendable () -> Set<pid_t>)?
    private var edgePIDsOverride: (@Sendable () -> Set<pid_t>)?
    private var bravePIDsOverride: (@Sendable () -> Set<pid_t>)?
    private var firefoxPIDsOverride: (@Sendable () -> Set<pid_t>)?

    var runningApplications: @Sendable () -> [RunningApp]

    var safariPIDs: @Sendable () -> Set<pid_t> {
        get {
            if let override = safariPIDsOverride { return override }
            let fetch = runningApplications
            return { Self.pids(in: fetch(), matching: PrivateBrowser.safari.bundleIdentifier) }
        }
        set { safariPIDsOverride = newValue }
    }
    var pipPIDs: @Sendable () -> Set<pid_t> {
        get {
            if let override = pipPIDsOverride { return override }
            let fetch = runningApplications
            return { Self.pids(in: fetch(), matching: ExclusionPlanner.pictureInPictureBundleID) }
        }
        set { pipPIDsOverride = newValue }
    }
    var chromePIDs: @Sendable () -> Set<pid_t> {
        get {
            if let override = chromePIDsOverride { return override }
            let fetch = runningApplications
            return { Self.pids(in: fetch(), matching: PrivateBrowser.chrome.bundleIdentifier) }
        }
        set { chromePIDsOverride = newValue }
    }
    var edgePIDs: @Sendable () -> Set<pid_t> {
        get {
            if let override = edgePIDsOverride { return override }
            let fetch = runningApplications
            return { Self.pids(in: fetch(), matching: PrivateBrowser.edge.bundleIdentifier) }
        }
        set { edgePIDsOverride = newValue }
    }
    var bravePIDs: @Sendable () -> Set<pid_t> {
        get {
            if let override = bravePIDsOverride { return override }
            let fetch = runningApplications
            return { Self.pids(in: fetch(), matching: PrivateBrowser.brave.bundleIdentifier) }
        }
        set { bravePIDsOverride = newValue }
    }
    /// Every running `org.mozilla.firefox`, eligible or not.
    var firefoxPIDs: @Sendable () -> Set<pid_t> {
        get {
            if let override = firefoxPIDsOverride { return override }
            let fetch = runningApplications
            return { Self.pids(in: fetch(), matching: FirefoxEligibility.bundleIdentifier) }
        }
        set { firefoxPIDsOverride = newValue }
    }
    /// Whether a Firefox pid passed the version gate. Nothing of an ineligible pid is ever read.
    var firefoxEligible: @Sendable (pid_t) -> Bool
    var copyOnScreen: @Sendable () -> [SiteVisibleWindow]
    var nowTicks: @Sendable () -> UInt64
    var observe: @Sendable (CGWindowID, pid_t, String) -> (initialAXTitle: String?, walk: WebAreaWalkResult, finalAXTitle: String?, windowMissing: Bool)
    var chromiumReader: ChromiumWindowReading
    var firefoxReader: FirefoxWindowReading

    init(
        runningApplications: @escaping @Sendable () -> [RunningApp] = {
            NSWorkspace.shared.runningApplications.map {
                RunningApp(pid: $0.processIdentifier, bundleIdentifier: $0.bundleIdentifier)
            }
        },
        safariPIDs: (@Sendable () -> Set<pid_t>)? = nil,
        pipPIDs: (@Sendable () -> Set<pid_t>)? = nil,
        chromePIDs: (@Sendable () -> Set<pid_t>)? = nil,
        edgePIDs: (@Sendable () -> Set<pid_t>)? = nil,
        bravePIDs: (@Sendable () -> Set<pid_t>)? = nil,
        firefoxPIDs: (@Sendable () -> Set<pid_t>)? = nil,
        firefoxEligible: @escaping @Sendable (pid_t) -> Bool = { pid in
            FirefoxEligibility.shared.isEligible(pid: pid)
        },
        copyOnScreen: @escaping @Sendable () -> [SiteVisibleWindow] = {
            let raw = OnScreenWindowList.copyOnScreenInfo()
            return raw.compactMap { w in
                guard let wid = w[kCGWindowNumber as String] as? CGWindowID,
                      let pid = w[kCGWindowOwnerPID as String] as? Int,
                      let layer = w[kCGWindowLayer as String] as? Int else {
                    return nil
                }
                let title = w[kCGWindowName as String] as? String ?? ""
                return SiteVisibleWindow(windowID: wid, pid: pid_t(pid), layer: layer, title: title)
            }
        },
        nowTicks: @escaping @Sendable () -> UInt64 = {
            mach_absolute_time()
        },
        observe: @escaping @Sendable (CGWindowID, pid_t, String) -> (initialAXTitle: String?, walk: WebAreaWalkResult, finalAXTitle: String?, windowMissing: Bool) = { wid, pid, title in
            SiteWindowObservation.observeSiteWindow(wid: wid, pid: pid, title: title)
        },
        chromiumReader: ChromiumWindowReading = LiveChromiumWindowReader(),
        firefoxReader: FirefoxWindowReading = LiveFirefoxWindowReader()
    ) {
        self.runningApplications = runningApplications
        self.safariPIDsOverride = safariPIDs
        self.pipPIDsOverride = pipPIDs
        self.chromePIDsOverride = chromePIDs
        self.edgePIDsOverride = edgePIDs
        self.bravePIDsOverride = bravePIDs
        self.firefoxPIDsOverride = firefoxPIDs
        self.firefoxEligible = firefoxEligible
        self.copyOnScreen = copyOnScreen
        self.nowTicks = nowTicks
        self.observe = observe
        self.chromiumReader = chromiumReader
        self.firefoxReader = firefoxReader
    }

    private static func pids(in apps: [RunningApp], matching bundleID: String) -> Set<pid_t> {
        var result: Set<pid_t> = []
        for app in apps where app.bundleIdentifier == bundleID {
            result.insert(app.pid)
        }
        return result
    }

    /// Resolves all six browser PID sets with at most one `runningApplications()` scan per poll.
    func resolveBrowserPIDs() -> (
        safari: Set<pid_t>,
        pip: Set<pid_t>,
        chrome: Set<pid_t>,
        edge: Set<pid_t>,
        brave: Set<pid_t>,
        firefox: Set<pid_t>
    ) {
        let needsWorkspaceScan =
            safariPIDsOverride == nil ||
            pipPIDsOverride == nil ||
            chromePIDsOverride == nil ||
            edgePIDsOverride == nil ||
            bravePIDsOverride == nil ||
            firefoxPIDsOverride == nil

        var scannedSafari: Set<pid_t> = []
        var scannedPip: Set<pid_t> = []
        var scannedChrome: Set<pid_t> = []
        var scannedEdge: Set<pid_t> = []
        var scannedBrave: Set<pid_t> = []
        var scannedFirefox: Set<pid_t> = []

        if needsWorkspaceScan {
            let safariID = PrivateBrowser.safari.bundleIdentifier
            let pipID = ExclusionPlanner.pictureInPictureBundleID
            let chromeID = PrivateBrowser.chrome.bundleIdentifier
            let edgeID = PrivateBrowser.edge.bundleIdentifier
            let braveID = PrivateBrowser.brave.bundleIdentifier
            let firefoxID = FirefoxEligibility.bundleIdentifier
            for app in runningApplications() {
                guard let bundleID = app.bundleIdentifier else { continue }
                switch bundleID {
                case safariID: scannedSafari.insert(app.pid)
                case pipID: scannedPip.insert(app.pid)
                case chromeID: scannedChrome.insert(app.pid)
                case edgeID: scannedEdge.insert(app.pid)
                case braveID: scannedBrave.insert(app.pid)
                case firefoxID: scannedFirefox.insert(app.pid)
                default: break
                }
            }
        }

        return (
            safari: safariPIDsOverride?() ?? scannedSafari,
            pip: pipPIDsOverride?() ?? scannedPip,
            chrome: chromePIDsOverride?() ?? scannedChrome,
            edge: edgePIDsOverride?() ?? scannedEdge,
            brave: bravePIDsOverride?() ?? scannedBrave,
            firefox: firefoxPIDsOverride?() ?? scannedFirefox
        )
    }
}

/// One Firefox process's accessibility engine, as the website rule has seen it.
struct FirefoxEngineState: Sendable, Equatable {
    var firstTrigger: TimeInterval?
    var lastTrigger: TimeInterval?
    /// A window of this pid has shown a tab area: the engine is on, and stays on until Firefox quits.
    var foundTabArea = false

    func triggerDue(at now: TimeInterval) -> Bool {
        guard !foundTabArea else { return false }
        guard let lastTrigger else { return true }
        return now - lastTrigger >= FirefoxSiteRead.engineGrace
    }

    /// No window of the pid has shown a tab area in the grace after its first trigger.
    func isFailing(at now: TimeInterval) -> Bool {
        guard !foundTabArea, let firstTrigger else { return false }
        return now - firstTrigger >= FirefoxSiteRead.engineGrace
    }
}

struct AccessibilityProbe: Sendable {
    let access: @Sendable () -> BrowserAccess
    let prompt: @MainActor @Sendable () -> Void

    static func defaultAccess(
        using cache: ExpiringProbeCache<BrowserAccess> = AccessibilityTitleReader.browserAccessCache,
        probe: @escaping @Sendable () -> BrowserAccess = { AccessibilityTitleReader().rawBrowserAccess() }
    ) -> BrowserAccess {
        // Two consecutive probes confirm suspension/unallowed browsers, so SiteSampler always reads fresh.
        AccessibilityTitleReader().browserAccess(using: cache, bypassCache: true, probe: probe)
    }

    init(
        access: @escaping @Sendable () -> BrowserAccess = {
            Self.defaultAccess()
        },
        prompt: @escaping @MainActor @Sendable () -> Void = {
            // macOS lists an app in that pane only after it has asked.
            AccessibilityTitleReader.askInSystemSettings()
        }
    ) {
        self.access = access
        self.prompt = prompt
    }

    /// All or nothing, as access is before macOS 27.3.
    init(readWorks: @escaping @Sendable () -> Bool, prompt: @escaping @MainActor @Sendable () -> Void = {}) {
        self.init(access: { readWorks() ? .every : .none(listed: false) }, prompt: prompt)
    }
}

actor SiteSampler {
    private let walkQueue = DispatchQueue(label: "app.solstone.observer.site-walk")
    private let chromeQueue = DispatchQueue(label: "app.solstone.observer.site-chromium.chrome")
    private let edgeQueue = DispatchQueue(label: "app.solstone.observer.site-chromium.edge")
    private let braveQueue = DispatchQueue(label: "app.solstone.observer.site-chromium.brave")
    private let firefoxQueue = DispatchQueue(label: "app.solstone.observer.site-firefox")

    private var sites: [String] = []
    private var probe: AccessibilityProbe
    private let isSnapshot: Bool
    private let hooks: SiteSamplerHooks
    private var pollTimer: Task<Void, Never>?
    private var walkTimer: Task<Void, Never>?
    private var probeTimer: Task<Void, Never>?

    private var decisions = SiteDecision()
    private var schedulerCursor: Int = 0
    private var recentPendingKeys: [SiteDecisionKey] = []
    private var latestSafariWindows: [SitePollWindow] = []
    private var pidsByWindowID: [CGWindowID: pid_t] = [:]
    private var isWalking = false
    private var isAXWorking: Bool = false
    /// Browsers macOS doesn't let solstone read while it lets it read others. The website list does
    /// nothing in them, so they're left out of every poll. Two probes in a row have to agree, as for
    /// turning the rule off, and one that says otherwise brings a browser back under it.
    private var unallowed: Set<PrivateBrowser> = []
    private var lastMissing: Set<PrivateBrowser> = []
    private var appliedGeneration: UInt64 = 0
    /// Whether anything needs readings now. With websites listed, the loops run only while this
    /// holds. On its own a sampler runs whenever websites are listed; the capture manager says
    /// when screen capture and desktop activity need none.
    private var demanded = true

    private var inFlight: [PrivateBrowser: Bool] = [:]
    private var failureCounts: [PrivateBrowser: Int] = [:]
    private var rule6Records: [CGWindowID: ChromiumRule6Record] = [:]
    private var previousTitles: [CGWindowID: (cg: String, ax: String)] = [:]
    /// Each page window's AXDocument from its last read, kept only while that read was ordinary.
    private var previousOrdinaryDocs: [CGWindowID: String] = [:]
    private var passResults: [CGWindowID: ChromiumPassResult] = [:]
    private var rememberedHosts: [CGWindowID: [(host: String, time: TimeInterval)]] = [:]
    private var passAttemptTimes: [CGWindowID: TimeInterval] = [:]
    private var budgetCutPasses: [PrivateBrowser: Set<CGWindowID>] = [:]
    private var lastKnownKeys: [CGWindowID: (axTitle: String, docHash: Int)] = [:]
    /// Each eligible Firefox pid's accessibility engine: when it was triggered, and whether any of
    /// its windows has shown a tab area since.
    private var firefoxEngines: [pid_t: FirefoxEngineState] = [:]
    private var eligibleFirefoxPIDs: Set<pid_t> = []

    private let onPoll: @MainActor @Sendable (SitePollSnapshot) -> Void
    private let onDecisionUpdate: @MainActor @Sendable (SiteDecision, Bool, UInt64) -> Void
    private let onChromiumReadComplete: (@MainActor @Sendable (PrivateBrowser, [CGWindowID: (read: ChromiumPollRead, cgTitle: String, axTitle: String?)], TimeInterval, UInt64) -> Void)?
    private let onChromiumCautionUpdate: (@MainActor @Sendable (PrivateBrowser, Bool) -> Void)?
    private let onChromiumMiss: (@MainActor @Sendable (PrivateBrowser, CGWindowID, String, TimeInterval, UInt64) -> Void)?
    private let onUnallowedBrowsers: (@MainActor @Sendable (Set<PrivateBrowser>) -> Void)?

    init(
        probe: AccessibilityProbe = AccessibilityProbe(),
        isSnapshot: Bool = false,
        hooks: SiteSamplerHooks = SiteSamplerHooks(),
        onPoll: @escaping @MainActor @Sendable (SitePollSnapshot) -> Void,
        onDecisionUpdate: @escaping @MainActor @Sendable (SiteDecision, Bool, UInt64) -> Void,
        onChromiumReadComplete: (@MainActor @Sendable (PrivateBrowser, [CGWindowID: (read: ChromiumPollRead, cgTitle: String, axTitle: String?)], TimeInterval, UInt64) -> Void)? = nil,
        onChromiumCautionUpdate: (@MainActor @Sendable (PrivateBrowser, Bool) -> Void)? = nil,
        onChromiumMiss: (@MainActor @Sendable (PrivateBrowser, CGWindowID, String, TimeInterval, UInt64) -> Void)? = nil,
        onUnallowedBrowsers: (@MainActor @Sendable (Set<PrivateBrowser>) -> Void)? = nil
    ) {
        self.probe = probe
        self.isSnapshot = isSnapshot
        self.hooks = hooks
        self.onPoll = onPoll
        self.onDecisionUpdate = onDecisionUpdate
        self.onChromiumReadComplete = onChromiumReadComplete
        self.onChromiumCautionUpdate = onChromiumCautionUpdate
        self.onChromiumMiss = onChromiumMiss
        self.onUnallowedBrowsers = onUnallowedBrowsers
        self.isAXWorking = false
        Task { [weak self] in
            await self?.checkProbe()
        }
    }

    deinit {
        pollTimer?.cancel()
        walkTimer?.cancel()
        probeTimer?.cancel()
    }

    func performPollForTesting() async {
        await performPoll()
    }

    func performProbeForTesting() async {
        await checkProbe()
    }

    func performWalkPassForTesting() async {
        await performWalkPass()
    }

    var isPollingForTesting: Bool {
        pollTimer != nil
    }

#if DEBUG || SOLSTONE_TEST_SUPPORT
    var activeLoopTasksForTesting: [Task<Void, Never>] {
        [pollTimer, walkTimer, probeTimer].compactMap { $0 }
    }
#endif

    var decisionsForTesting: SiteDecision {
        decisions
    }

    var appliedGenerationForTesting: UInt64 {
        appliedGeneration
    }

    internal private(set) var appliedSitesForTesting: [[String]] = []

    func setSitesForTesting(_ newSites: [String]) {
        self.sites = newSites
    }

    func failureCountForTesting(_ browser: PrivateBrowser) -> Int {
        failureCounts[browser, default: 0]
    }

    func rule6RecordForTesting(_ wid: CGWindowID) -> ChromiumRule6Record? {
        rule6Records[wid]
    }

    func passResultForTesting(_ wid: CGWindowID) -> ChromiumPassResult? {
        passResults[wid]
    }

    func firefoxEngineForTesting(_ pid: pid_t) -> FirefoxEngineState? {
        firefoxEngines[pid]
    }

    func setAXWorkingForTesting(_ working: Bool) {
        isAXWorking = working
    }

    func applySites(_ newSites: [String], generation: UInt64) async {
        guard generation >= appliedGeneration else { return }
        appliedGeneration = generation
        appliedSitesForTesting.append(newSites)
        self.sites = newSites
        self.decisions = SiteDecision()
        self.recentPendingKeys.removeAll()

        let nowSec = HostClock.seconds(ticks: hooks.nowTicks())
        for (wid, entries) in rememberedHosts {
            let fresh = entries.filter { nowSec - $0.time <= 5.0 }
            for entry in fresh {
                if SiteRule.covers(sites: newSites, host: entry.host) {
                    rule6Records[wid] = ChromiumRule6Record(waitStart: nowSec, host: entry.host)
                    break
                }
            }
        }

        if newSites.isEmpty {
            stop()
        } else if pollTimer == nil, demanded {
            await start()
        }
    }

    func setDemand(_ needed: Bool) async {
        demanded = needed
        if !needed {
            stop()
        } else if pollTimer == nil, !sites.isEmpty {
            await start()
        }
    }

    func updateSites(_ newSites: [String]) async {
        await applySites(newSites, generation: appliedGeneration + 1)
    }

    func setProbe(_ newProbe: AccessibilityProbe) {
        self.probe = newProbe
    }

    func start() async {
        stop()
        guard !sites.isEmpty else { return }

        if isSnapshot {
            let currentProbe = probe
            let works = await Task.detached { currentProbe.access().readsAny }.value
            self.isAXWorking = works
            let currentDecisions = self.decisions
            let gen = appliedGeneration
            Task { @MainActor in
                self.onDecisionUpdate(currentDecisions, works, gen)
            }
            return
        }

        // A run starts with every browser under the rule, whatever the last run found.
        lastMissing = []
        await setUnallowed([])

        // Initial probe check
        Task { [weak self] in
            await self?.checkProbe()
        }

        // 4 Hz poll loop (every 250 ms)
        pollTimer = Task { [weak self] in
            var scheduledStart = ContinuousClock.now
            while !Task.isCancelled {
                let actualStart = ContinuousClock.now
                await self?.performPoll()
                let elapsed = ContinuousClock.now - actualStart
                let targetInterval = Duration.milliseconds(250)
                if elapsed >= targetInterval {
                    scheduledStart = ContinuousClock.now
                } else {
                    let nextScheduled = scheduledStart + targetInterval
                    let remaining = nextScheduled - ContinuousClock.now
                    if remaining > .zero {
                        try? await Task.sleep(for: remaining)
                        scheduledStart = nextScheduled
                    } else {
                        scheduledStart = ContinuousClock.now
                    }
                }
            }
        }

        // 1 Hz walk loop (every 1000 ms)
        walkTimer = Task { [weak self] in
            var scheduledStart = ContinuousClock.now
            while !Task.isCancelled {
                let actualStart = ContinuousClock.now
                await self?.performWalkPass()
                let elapsed = ContinuousClock.now - actualStart
                let targetInterval = Duration.seconds(1)
                if elapsed >= targetInterval {
                    scheduledStart = ContinuousClock.now
                } else {
                    let nextScheduled = scheduledStart + targetInterval
                    let remaining = nextScheduled - ContinuousClock.now
                    if remaining > .zero {
                        try? await Task.sleep(for: remaining)
                        scheduledStart = nextScheduled
                    } else {
                        scheduledStart = ContinuousClock.now
                    }
                }
            }
        }

        // 2 s probe loop
        probeTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                await self?.checkProbe()
            }
        }
    }

    func stop() {
        pollTimer?.cancel()
        pollTimer = nil
        walkTimer?.cancel()
        walkTimer = nil
        probeTimer?.cancel()
        probeTimer = nil
    }

    private func checkProbe() async {
        let currentProbe = probe
        let access = await Task.detached { currentProbe.access() }.value
        let working = access.readsAny
        isAXWorking = working
        // With no access at all the whole rule turns off, so what was known about each browser waits.
        if working {
            let missing = Set(access.missing)
            let confirmed = missing.intersection(lastMissing)
            lastMissing = missing
            await setUnallowed(confirmed)
        }
        let currentDecisions = decisions
        let gen = appliedGeneration
        await onDecisionUpdate(currentDecisions, working, gen)
    }

    private func setUnallowed(_ browsers: Set<PrivateBrowser>) async {
        guard browsers != unallowed else { return }
        let added = browsers.subtracting(unallowed)
        unallowed = browsers
        for browser in added { failureCounts[browser] = 0 }
        await onUnallowedBrowsers?(browsers)
        for browser in added { await onChromiumCautionUpdate?(browser, false) }
    }

    private func queue(for browser: PrivateBrowser) -> DispatchQueue {
        switch browser {
        case .chrome: return chromeQueue
        case .edge: return edgeQueue
        case .brave: return braveQueue
        case .firefox: return firefoxQueue
        case .safari: return walkQueue
        }
    }

    private func performPoll() async {
        let browserPIDs = hooks.resolveBrowserPIDs()
        let safariPids = unallowed.contains(.safari) ? [] : browserPIDs.safari
        let pipPids = browserPIDs.pip
        let chromePids = unallowed.contains(.chrome) ? [] : browserPIDs.chrome
        let edgePids = unallowed.contains(.edge) ? [] : browserPIDs.edge
        let bravePids = unallowed.contains(.brave) ? [] : browserPIDs.brave
        // A Firefox below 162, or one whose version can't be shown, is never read: its windows
        // aren't in any round, it never sits out, and no attribute of it is read.
        let firefoxPids = unallowed.contains(.firefox) ? [] : Set(browserPIDs.firefox.filter { hooks.firefoxEligible($0) })
        eligibleFirefoxPIDs = firefoxPids
        firefoxEngines = firefoxEngines.filter { firefoxPids.contains($0.key) }

        let startTicks = hooks.nowTicks()
        let rawWindows = hooks.copyOnScreen()
        let endTicks = hooks.nowTicks()

        let startSec = HostClock.seconds(ticks: startTicks)
        let endSec = HostClock.seconds(ticks: endTicks)

        var safariWindows: [SitePollWindow] = []
        var pollPids: [CGWindowID: pid_t] = [:]

        // Picture in Picture holds a frame until its stream has it out, but it has no page to read,
        // so it never joins the windows that get walked.
        var pipWindows: [SitePollWindow] = []

        var chromeWindows: [(wid: CGWindowID, pid: pid_t, layer: Int, title: String)] = []
        var edgeWindows: [(wid: CGWindowID, pid: pid_t, layer: Int, title: String)] = []
        var braveWindows: [(wid: CGWindowID, pid: pid_t, layer: Int, title: String)] = []
        var firefoxWindows: [(wid: CGWindowID, pid: pid_t, layer: Int, title: String)] = []

        for w in rawWindows {
            if pipPids.contains(w.pid) {
                pipWindows.append(SitePollWindow(windowID: w.windowID, title: w.title, pid: w.pid, hasPage: false))
                continue
            }
            if w.layer == 0 && safariPids.contains(w.pid) {
                safariWindows.append(SitePollWindow(windowID: w.windowID, title: w.title, pid: w.pid))
                pollPids[w.windowID] = w.pid
                continue
            }
            if w.layer == 0 || w.layer == 3 {
                if chromePids.contains(w.pid) {
                    chromeWindows.append((wid: w.windowID, pid: w.pid, layer: w.layer, title: w.title))
                    pollPids[w.windowID] = w.pid
                } else if edgePids.contains(w.pid) {
                    edgeWindows.append((wid: w.windowID, pid: w.pid, layer: w.layer, title: w.title))
                    pollPids[w.windowID] = w.pid
                } else if bravePids.contains(w.pid) {
                    braveWindows.append((wid: w.windowID, pid: w.pid, layer: w.layer, title: w.title))
                    pollPids[w.windowID] = w.pid
                } else if firefoxPids.contains(w.pid) {
                    firefoxWindows.append((wid: w.windowID, pid: w.pid, layer: w.layer, title: w.title))
                    pollPids[w.windowID] = w.pid
                }
            }
        }

        latestSafariWindows = safariWindows
        pidsByWindowID = pollPids
        decisions.forgetCautions(notIn: Set(safariWindows.map { SiteDecisionKey(windowID: $0.windowID, title: $0.title) }))

        var chromiumPollWindows: [SitePollWindow] = []
        let browserGroups: [(browser: PrivateBrowser, windows: [(wid: CGWindowID, pid: pid_t, layer: Int, title: String)])] = [
            (.chrome, chromeWindows),
            (.edge, edgeWindows),
            (.brave, braveWindows),
            (.firefox, firefoxWindows)
        ]

        for (browser, wins) in browserGroups {
            guard !wins.isEmpty else { continue }
            let sortedWins = wins.sorted { $0.wid < $1.wid }
            if inFlight[browser] == true {
                for w in sortedWins {
                    if var r6 = rule6Records[w.wid] {
                        r6.waitStart = startSec
                        r6.firstOrdinaryAt = nil
                        rule6Records[w.wid] = r6
                    }
                    failureCounts[browser, default: 0] += 1
                    let read = ChromiumPollRead(
                        verdict: .cantTell,
                        cause: .unread,
                        host: nil,
                        readStart: startSec,
                        listGeneration: appliedGeneration,
                        browser: browser,
                        isPending: false
                    )
                    chromiumPollWindows.append(SitePollWindow(windowID: w.wid, title: w.title, pid: w.pid, hasPage: true, chromium: read))
                    let onMiss = self.onChromiumMiss
                    let gen = self.appliedGeneration
                    Task { @MainActor in
                        onMiss?(browser, w.wid, w.title, startSec, gen)
                    }
                }
                let caution = failureCounts[browser, default: 0] >= 10
                let onCaution = self.onChromiumCautionUpdate
                Task { @MainActor in
                    onCaution?(browser, caution)
                }
            } else {
                inFlight[browser] = true
                for w in sortedWins {
                    let pendingRead = ChromiumPollRead(
                        verdict: .cantTell,
                        cause: nil,
                        host: nil,
                        readStart: startSec,
                        listGeneration: appliedGeneration,
                        browser: browser,
                        isPending: true
                    )
                    chromiumPollWindows.append(SitePollWindow(windowID: w.wid, title: w.title, pid: w.pid, hasPage: true, chromium: pendingRead))
                }
                if browser == .firefox {
                    dispatchFirefoxRound(windows: sortedWins, startSec: startSec)
                } else {
                    dispatchChromiumRound(browser: browser, windows: sortedWins, startSec: startSec)
                }
            }
        }

        let snapshot = SitePollSnapshot(start: startSec, end: endSec, windows: safariWindows + pipWindows + chromiumPollWindows)
        await onPoll(snapshot)

        // Track pending keys for scheduler (newest first). fresh pending only, cap 64.
        var freshPending: [SiteDecisionKey] = []
        for win in safariWindows {
            let key = SiteDecisionKey(windowID: win.windowID, title: win.title)
            let v = decisions.verdict(for: key, at: endSec)
            if v == .pending {
                freshPending.append(key)
            }
        }
        recentPendingKeys = freshPending.count > 64 ? Array(freshPending.prefix(64)) : freshPending
    }

    private func dispatchChromiumRound(
        browser: PrivateBrowser,
        windows: [(wid: CGWindowID, pid: pid_t, layer: Int, title: String)],
        startSec: TimeInterval
    ) {
        let queue = queue(for: browser)
        let reader = hooks.chromiumReader
        let nowTicks = hooks.nowTicks
        let currentSites = sites
        let currentGeneration = appliedGeneration
        let localRule6 = rule6Records
        let localPrevTitles = previousTitles
        let localPrevOrdinaryDocs = previousOrdinaryDocs
        let localPassResults = passResults
        let localRemembered = rememberedHosts
        let localAttemptTimes = passAttemptTimes
        let localBudgetCut = budgetCutPasses[browser] ?? []
        let localLastKnownKeys = lastKnownKeys

        queue.async { [weak self] in
            guard let self else { return }
            var results: [CGWindowID: (read: ChromiumPollRead, completed: Bool, cgTitle: String, axTitle: String?)] = [:]
            var updatedRule6 = localRule6
            var updatedPassResults = localPassResults
            var updatedPrevTitles = localPrevTitles
            var updatedPrevOrdinaryDocs = localPrevOrdinaryDocs
            var updatedRemembered = localRemembered
            var updatedAttemptTimes = localAttemptTimes
            var newBudgetCut: Set<CGWindowID> = []
            var updatedLastKnownKeys = localLastKnownKeys
            var readStarts: [CGWindowID: TimeInterval] = [:]

            // Group PIDs and copy AX windows
            let pids = Set(windows.map(\.pid))
            var axElementsByWindowID: [CGWindowID: AXUIElement] = [:]
            for pid in pids {
                if let axWins = reader.copyWindows(for: pid) {
                    for axWin in axWins {
                        if let wid = reader.windowID(for: axWin) {
                            axElementsByWindowID[wid] = axWin
                        }
                    }
                }
            }

            let sideWindows = windows.filter { $0.layer == 3 }
            let pageWindows = windows.filter { $0.layer == 0 }

            // 1. Opening title and AXDocument for every page window, back to back.
            // Stamp readStart from hooks.nowTicks immediately before opening title read.
            var openingTitles: [CGWindowID: String?] = [:]
            var docs: [CGWindowID: String?] = [:]
            var docFailed: [CGWindowID: Bool] = [:]

            for w in pageWindows {
                guard let elem = axElementsByWindowID[w.wid] else {
                    readStarts[w.wid] = startSec
                    openingTitles[w.wid] = nil
                    docs[w.wid] = nil
                    docFailed[w.wid] = true
                    continue
                }
                let winStartSec = HostClock.seconds(ticks: nowTicks())
                readStarts[w.wid] = winStartSec
                let title = reader.readTitle(for: elem)
                let (d, failed) = reader.readDocument(for: elem)
                openingTitles[w.wid] = title
                docs[w.wid] = d
                docFailed[w.wid] = failed
                if let d, let host = SiteRule.normalizeReadHost(d) {
                    let nowSec = HostClock.seconds(ticks: nowTicks())
                    var entries = updatedRemembered[w.wid, default: []].filter { nowSec - $0.time <= 5.0 }
                    entries.append((host: host, time: nowSec))
                    updatedRemembered[w.wid] = entries
                }
            }

            // 2. Closing titles for page windows with no pass due.
            var closingTitles: [CGWindowID: String?] = [:]
            // The window server's title read straight after each closing AX title (see currentCGTitle).
            var closingCGTitles: [CGWindowID: String] = [:]
            func readClosing(_ wid: CGWindowID, _ elem: AXUIElement) -> String? {
                let title = reader.readTitle(for: elem)
                if let cg = reader.currentCGTitle(windowID: wid) { closingCGTitles[wid] = cg }
                return title
            }
            var windowsNeedingPass: [CGWindowID] = []

            for w in pageWindows {
                guard let elem = axElementsByWindowID[w.wid], !(docFailed[w.wid] ?? true) else {
                    closingTitles[w.wid] = nil
                    continue
                }
                let docStr = docs[w.wid] ?? nil
                let openTitle = openingTitles[w.wid] ?? nil

                // Covered window does not need a tab-strip pass
                if let d = docStr, let h = SiteRule.normalizeReadHost(d), !currentSites.isEmpty, currentSites.contains(where: { SiteRule.covers(siteHost: $0, host: h) }) {
                    closingTitles[w.wid] = readClosing(w.wid, elem)
                    continue
                }

                let docHash = ChromiumSiteRead.documentIdentityHash(doc: docStr ?? "", axTitle: openTitle ?? "")
                if let carried = updatedPassResults[w.wid], carried.axTitle == (openTitle ?? "") && carried.docHash == docHash {
                    let age = HostClock.seconds(ticks: nowTicks()) - carried.time
                    if age < 1.0 {
                        closingTitles[w.wid] = readClosing(w.wid, elem)
                        continue
                    }
                }
                windowsNeedingPass.append(w.wid)
            }

            // 3. Side-window walks. Stamp readStart immediately before that walk.
            for w in sideWindows {
                guard let elem = axElementsByWindowID[w.wid] else {
                    readStarts[w.wid] = startSec
                    if var r6 = updatedRule6[w.wid] {
                        r6.waitStart = startSec
                        r6.firstOrdinaryAt = nil
                        updatedRule6[w.wid] = r6
                    }
                    results[w.wid] = (
                        read: ChromiumPollRead(verdict: .cantTell, cause: .unread, host: nil, readStart: startSec, listGeneration: currentGeneration, browser: browser, isPending: false),
                        completed: false,
                        cgTitle: w.title,
                        axTitle: nil
                    )
                    continue
                }
                let sideStartSec = HostClock.seconds(ticks: nowTicks())
                readStarts[w.wid] = sideStartSec
                let (texts, outcome) = reader.walkSideWindow(for: elem, maxNodes: 300, timeoutSeconds: 0.150, nowTicks: nowTicks)
                let eval = ChromiumSiteRead.evaluateSideWindow(
                    windowID: w.wid,
                    staticTexts: texts,
                    walkOutcome: outcome,
                    rule6Record: &updatedRule6[w.wid],
                    sites: currentSites,
                    now: HostClock.seconds(ticks: nowTicks())
                )
                let isCompleted = (outcome != .failed && outcome != .timedOut)
                results[w.wid] = (
                    read: ChromiumPollRead(verdict: eval.verdict, cause: eval.cause, host: eval.host, readStart: sideStartSec, listGeneration: currentGeneration, browser: browser, isPending: false),
                    completed: isCompleted,
                    cgTitle: w.title,
                    axTitle: nil
                )
            }

            // 4. Passes.
            // Changed windows go first. Among refresh-due windows, promote one previous-round .budgetCut window.
            func isChanged(_ wid: CGWindowID) -> Bool {
                let openTitle = (openingTitles[wid] ?? nil) ?? ""
                let docStr = (docs[wid] ?? nil) ?? ""
                let docHash = ChromiumSiteRead.documentIdentityHash(doc: docStr, axTitle: openTitle)
                guard let prevKey = localLastKnownKeys[wid] else { return true }
                return prevKey.axTitle != openTitle || prevKey.docHash != docHash
            }

            let changedPassWindows = windowsNeedingPass.filter { isChanged($0) }.sorted(by: <)
            let refreshDuePassWindows = windowsNeedingPass.filter { !isChanged($0) }

            let budgetCutCandidates = refreshDuePassWindows.filter { localBudgetCut.contains($0) }
            let promoted = budgetCutCandidates.min { a, b in
                let aTime = updatedAttemptTimes[a] ?? 0
                let bTime = updatedAttemptTimes[b] ?? 0
                if aTime != bTime { return aTime < bTime }
                return a < b
            }

            let remainingRefreshDue = refreshDuePassWindows.filter { $0 != promoted }
            let sortedRemaining = remainingRefreshDue.sorted { a, b in
                let aTime = updatedAttemptTimes[a] ?? 0
                let bTime = updatedAttemptTimes[b] ?? 0
                if aTime != bTime { return aTime < bTime }
                return a < b
            }

            var sortedPassWindows: [CGWindowID] = changedPassWindows
            if let promoted {
                sortedPassWindows.append(promoted)
            }
            sortedPassWindows.append(contentsOf: sortedRemaining)

            var tabStripOutcomes: [CGWindowID: ChromiumTabStripOutcome] = [:]
            let passStartTicks = nowTicks()

            for wid in sortedPassWindows {
                guard let elem = axElementsByWindowID[wid] else { continue }
                let passElapsed = HostClock.seconds(ticks: nowTicks()) - HostClock.seconds(ticks: passStartTicks)
                if passElapsed >= 0.100 {
                    tabStripOutcomes[wid] = .notRun
                    closingTitles[wid] = readClosing(wid, elem)
                    continue
                }
                let budget = min(0.050, 0.100 - passElapsed)
                updatedAttemptTimes[wid] = HostClock.seconds(ticks: nowTicks())
                let outcome = reader.walkTabStrip(for: elem, maxNodes: 3000, timeoutSeconds: budget, nowTicks: nowTicks)
                let closeTitle = readClosing(wid, elem)
                closingTitles[wid] = closeTitle
                tabStripOutcomes[wid] = outcome

                let openTitle = openingTitles[wid] ?? nil
                let docStr = docs[wid] ?? nil

                switch outcome {
                case .overBudget, .timedOut:
                    updatedPassResults.removeValue(forKey: wid)
                case .budgetCut:
                    newBudgetCut.insert(wid)
                case .notRun:
                    break
                case .counts(let sel, let tot):
                    if openTitle == closeTitle {
                        let openingHash = ChromiumSiteRead.documentIdentityHash(doc: docStr ?? "", axTitle: openTitle ?? "")
                        updatedPassResults[wid] = ChromiumPassResult(
                            axTitle: openTitle ?? "",
                            docHash: openingHash,
                            host: (docStr != nil) ? SiteRule.normalizeReadHost(docStr!) : nil,
                            time: HostClock.seconds(ticks: nowTicks()),
                            selectedTabCount: sel,
                            totalTabCount: tot
                        )
                    } else {
                        updatedPassResults.removeValue(forKey: wid)
                    }
                case .failed:
                    updatedPassResults.removeValue(forKey: wid)
                }
            }

            // 5. Evaluate page windows
            for w in pageWindows {
                let docStr = docs[w.wid] ?? nil
                let dFailed = docFailed[w.wid] ?? true
                let winReadStart = readStarts[w.wid] ?? startSec
                guard let elem = axElementsByWindowID[w.wid], !dFailed, let docStr else {
                    if var r6 = updatedRule6[w.wid] {
                        r6.waitStart = HostClock.seconds(ticks: nowTicks())
                        r6.firstOrdinaryAt = nil
                        updatedRule6[w.wid] = r6
                    }
                    results[w.wid] = (
                        read: ChromiumPollRead(verdict: .cantTell, cause: .unread, host: nil, readStart: winReadStart, listGeneration: currentGeneration, browser: browser, isPending: false),
                        completed: false,
                        cgTitle: w.title,
                        axTitle: nil
                    )
                    continue
                }

                let openTitle = openingTitles[w.wid] ?? nil
                guard let openTitle = openTitle else {
                    if var r6 = updatedRule6[w.wid] {
                        r6.waitStart = HostClock.seconds(ticks: nowTicks())
                        r6.firstOrdinaryAt = nil
                        updatedRule6[w.wid] = r6
                    }
                    results[w.wid] = (
                        read: ChromiumPollRead(verdict: .cantTell, cause: .unread, host: nil, readStart: winReadStart, listGeneration: currentGeneration, browser: browser, isPending: false),
                        completed: false,
                        cgTitle: w.title,
                        axTitle: nil
                    )
                    continue
                }

                let openingHash = ChromiumSiteRead.documentIdentityHash(doc: docStr, axTitle: openTitle)
                updatedLastKnownKeys[w.wid] = (axTitle: openTitle, docHash: openingHash)

                let closeTitle = closingTitles[w.wid] ?? nil
                guard let closeTitle = closeTitle else {
                    // Nil closing title is can't tell, cause .unread, completed: false
                    if var r6 = updatedRule6[w.wid] {
                        r6.waitStart = HostClock.seconds(ticks: nowTicks())
                        r6.firstOrdinaryAt = nil
                        updatedRule6[w.wid] = r6
                    }
                    results[w.wid] = (
                        read: ChromiumPollRead(verdict: .cantTell, cause: .unread, host: nil, readStart: winReadStart, listGeneration: currentGeneration, browser: browser, isPending: false),
                        completed: false,
                        cgTitle: w.title,
                        axTitle: nil
                    )
                    continue
                }

                let prev = localPrevTitles[w.wid]

                let effOutcome: ChromiumTabStripOutcome
                let rawOutcome = tabStripOutcomes[w.wid]
                if rawOutcome == .budgetCut || rawOutcome == .notRun || rawOutcome == nil {
                    if let carried = updatedPassResults[w.wid],
                       carried.axTitle == openTitle && carried.docHash == openingHash {
                        effOutcome = .counts(selected: carried.selectedTabCount, total: carried.totalTabCount)
                    } else if let raw = rawOutcome {
                        effOutcome = raw
                    } else {
                        effOutcome = .notRun
                    }
                } else if let raw = rawOutcome {
                    effOutcome = raw
                } else if let carried = updatedPassResults[w.wid],
                          carried.axTitle == openTitle && carried.docHash == openingHash {
                    effOutcome = .counts(selected: carried.selectedTabCount, total: carried.totalTabCount)
                } else {
                    effOutcome = .notRun
                }

                let cgNow = closingCGTitles[w.wid] ?? w.title
                let eval = ChromiumSiteRead.evaluatePageWindow(
                    windowID: w.wid,
                    browser: browser,
                    cgTitle: cgNow,
                    initialAXTitle: openTitle,
                    finalAXTitle: closeTitle,
                    doc: docStr,
                    docReadFailed: false,
                    previousCGTitle: prev?.cg,
                    previousAXTitle: prev?.ax,
                    tabStripOutcome: effOutcome,
                    rule6Record: &updatedRule6[w.wid],
                    sites: currentSites,
                    now: HostClock.seconds(ticks: nowTicks()),
                    previousOrdinaryDoc: localPrevOrdinaryDocs[w.wid]
                )
                updatedPrevTitles[w.wid] = (cg: cgNow, ax: closeTitle)
                updatedPrevOrdinaryDocs[w.wid] = eval.verdict == .ordinary ? docStr : nil
                results[w.wid] = (
                    read: ChromiumPollRead(verdict: eval.verdict, cause: eval.cause, host: eval.host, readStart: winReadStart, listGeneration: currentGeneration, browser: browser, isPending: false),
                    completed: true,
                    cgTitle: cgNow,
                    axTitle: closeTitle
                )
            }

            Task {
                await self.roundFinished(
                    browser: browser,
                    startSec: startSec,
                    generation: currentGeneration,
                    results: results,
                    rule6: updatedRule6,
                    passResults: updatedPassResults,
                    prevTitles: updatedPrevTitles,
                    prevOrdinaryDocs: updatedPrevOrdinaryDocs,
                    rememberedHosts: updatedRemembered,
                    attemptTimes: updatedAttemptTimes,
                    budgetCut: newBudgetCut,
                    lastKnownKeys: updatedLastKnownKeys,
                    dispatchedRule6: localRule6
                )
            }
        }
    }

    /// One Firefox round: every on-screen window of every eligible Firefox pid that the poll saw,
    /// read in a fixed order. First each pid's `AXWindows`, which pairs page windows and finds panels,
    /// and the engine trigger where it is due. Then every page window's opening AX title back to back,
    /// every page window's walk and frame, every closing AX title (each with the window server's
    /// title read straight after it), and last the side windows. Nothing read here outlives the round.
    private func dispatchFirefoxRound(
        windows: [(wid: CGWindowID, pid: pid_t, layer: Int, title: String)],
        startSec: TimeInterval
    ) {
        let reader = hooks.firefoxReader
        let nowTicks = hooks.nowTicks
        let currentSites = sites
        let currentGeneration = appliedGeneration
        let localRule6 = rule6Records
        let localPrevTitles = previousTitles
        let localPrevOrdinary = previousOrdinaryDocs
        let localRemembered = rememberedHosts
        let localEngines = firefoxEngines
        // The trigger needs the rule to be wanted: the sampler only polls with websites listed and
        // while something needs readings, and Accessibility has to be working.
        let triggerWanted = isAXWorking && !currentSites.isEmpty

        firefoxQueue.async { [weak self] in
            guard let self else { return }
            func now() -> TimeInterval { HostClock.seconds(ticks: nowTicks()) }
            typealias Window = (wid: CGWindowID, pid: pid_t, layer: Int, title: String)
            var results: [CGWindowID: (read: ChromiumPollRead, completed: Bool, cgTitle: String, axTitle: String?)] = [:]
            var updatedRule6 = localRule6
            var updatedPrevTitles = localPrevTitles
            var updatedPrevOrdinary = localPrevOrdinary
            var updatedRemembered = localRemembered
            var engines = localEngines
            var panels: Set<CGWindowID> = []

            func restartWait(_ wid: CGWindowID) {
                if var r6 = updatedRule6[wid] {
                    r6.waitStart = now()
                    r6.firstOrdinaryAt = nil
                    updatedRule6[wid] = r6
                }
            }
            func failedRead(_ w: Window) {
                restartWait(w.wid)
                results[w.wid] = (
                    read: ChromiumPollRead(verdict: .cantTell, cause: .unread, host: nil, readStart: startSec, listGeneration: currentGeneration, browser: .firefox, isPending: false),
                    completed: false,
                    cgTitle: w.title,
                    axTitle: nil
                )
            }

            // 1. Pair windows. A pid whose AXWindows read failed, or whose listed windows didn't all
            // pair, has every window read as failed: a hung Firefox is never taken for a panel.
            let pids = Set(windows.map(\.pid)).sorted()
            var elements: [CGWindowID: AXUIElement] = [:]
            var listedPIDs: Set<pid_t> = []
            var failedPIDs: Set<pid_t> = []
            for pid in pids {
                guard let axWindows = reader.copyWindows(for: pid) else {
                    failedPIDs.insert(pid)
                    continue
                }
                listedPIDs.insert(pid)
                for axWindow in axWindows {
                    if let wid = reader.windowID(for: axWindow) {
                        elements[wid] = axWindow
                    } else {
                        failedPIDs.insert(pid)
                    }
                }
            }

            // 2. The engine trigger: at a pid's first round with a paired page window on screen, then
            // at most every 5 s while none of its windows has shown a tab area.
            for pid in pids where listedPIDs.contains(pid) {
                var engine = engines[pid] ?? FirefoxEngineState()
                let hasPageWindow = windows.contains { $0.pid == pid && $0.layer == 0 && elements[$0.wid] != nil }
                let t = now()
                if triggerWanted, hasPageWindow, engine.triggerDue(at: t) {
                    reader.triggerEngine(pid: pid)
                    engine.firstTrigger = engine.firstTrigger ?? t
                    engine.lastTrigger = t
                }
                engines[pid] = engine
            }

            var pageWindows: [Window] = []
            var sideWindows: [Window] = []
            for w in windows {
                if failedPIDs.contains(w.pid) {
                    failedRead(w)
                } else if w.layer == 3 {
                    sideWindows.append(w)
                } else if elements[w.wid] != nil {
                    pageWindows.append(w)
                } else if !w.title.isEmpty {
                    // Not listed, yet titled like a page window: a read that failed, never a panel.
                    failedRead(w)
                } else {
                    // A panel or hover preview: on screen, untitled, not listed by Accessibility. It
                    // names no page, so it is neither a failed read nor a host, and holds the browser out.
                    restartWait(w.wid)
                    panels.insert(w.wid)
                    results[w.wid] = (
                        read: ChromiumPollRead(verdict: .cantTell, cause: .panel, host: nil, readStart: startSec, listGeneration: currentGeneration, browser: .firefox, isPending: false),
                        completed: true,
                        cgTitle: w.title,
                        axTitle: nil
                    )
                }
            }

            // 3. Opening titles, back to back. A read starts at its opening title.
            var readStarts: [CGWindowID: TimeInterval] = [:]
            var openingTitles: [CGWindowID: String?] = [:]
            for w in pageWindows {
                readStarts[w.wid] = now()
                openingTitles[w.wid] = reader.readTitle(for: elements[w.wid]!)
            }
            // 4. Each window's walk, then its frame.
            var walks: [CGWindowID: FirefoxWalkResult] = [:]
            var frames: [CGWindowID: CGRect?] = [:]
            for w in pageWindows {
                let element = elements[w.wid]!
                walks[w.wid] = reader.walkWindow(element, maxElements: FirefoxSiteRead.walkMaxElements, timeoutSeconds: FirefoxSiteRead.walkTimeout, nowTicks: nowTicks)
                frames[w.wid] = reader.readFrame(for: element)
            }
            // 5. Closing titles, each paired with the window server's title of the same moment.
            var closingTitles: [CGWindowID: String?] = [:]
            var cgTitles: [CGWindowID: String] = [:]
            for w in pageWindows {
                closingTitles[w.wid] = reader.readTitle(for: elements[w.wid]!)
                cgTitles[w.wid] = reader.currentCGTitle(windowID: w.wid) ?? w.title
            }

            // 6. Side windows: can't tell, with no read. Firefox's Picture in Picture shows no
            // origin, so any host-like text in it is the page's own (a caption, say), never which
            // website it comes from.
            for w in sideWindows {
                if updatedRule6[w.wid] != nil {
                    updatedRule6[w.wid]?.waitStart = now()
                    updatedRule6[w.wid]?.firstOrdinaryAt = nil
                }
                results[w.wid] = (
                    read: ChromiumPollRead(verdict: .cantTell, cause: .unclear, host: nil, readStart: now(), listGeneration: currentGeneration, browser: .firefox, isPending: false),
                    completed: true,
                    cgTitle: w.title,
                    axTitle: nil
                )
            }

            // The engine is up once any window of its pid shows a tab area. It stays on until that
            // Firefox quits.
            for w in pageWindows where walks[w.wid]?.areas.contains(where: { $0.isTabArea }) == true {
                engines[w.pid]?.foundTabArea = true
            }

            // 7. Verdicts.
            for w in pageWindows {
                let read = FirefoxSiteRead.PageRead(
                    cgTitle: cgTitles[w.wid] ?? w.title,
                    openingTitle: openingTitles[w.wid] ?? nil,
                    closingTitle: closingTitles[w.wid] ?? nil,
                    walk: walks[w.wid] ?? FirefoxWalkResult(areas: [], outcome: .failed),
                    windowFrame: frames[w.wid] ?? nil
                )
                let readTime = now()
                let hosts = FirefoxSiteRead.collectedHosts(read.walk)
                if !hosts.isEmpty {
                    var entries = updatedRemembered[w.wid, default: []].filter { readTime - $0.time <= 5.0 }
                    for host in hosts { entries.append((host: host, time: readTime)) }
                    updatedRemembered[w.wid] = entries
                }
                let prev = localPrevTitles[w.wid]
                var (eval, ordinaryURL) = FirefoxSiteRead.evaluatePageWindow(
                    read,
                    previousCGTitle: prev?.cg,
                    previousAXTitle: prev?.ax,
                    previousOrdinaryURL: localPrevOrdinary[w.wid],
                    rule6Record: &updatedRule6[w.wid],
                    sites: currentSites,
                    now: readTime
                )
                // An engine that never came up: past its grace, each round of that pid is a failed read.
                if eval.verdict != .covered, engines[w.pid]?.isFailing(at: readTime) == true {
                    eval = ChromiumPageEvaluation(verdict: .cantTell, cause: .unread, host: eval.host)
                    ordinaryURL = nil
                }
                if read.openingTitle != nil, let closing = read.closingTitle {
                    updatedPrevTitles[w.wid] = (cg: read.cgTitle, ax: closing)
                }
                updatedPrevOrdinary[w.wid] = ordinaryURL
                results[w.wid] = (
                    read: ChromiumPollRead(verdict: eval.verdict, cause: eval.cause, host: eval.host, readStart: readStarts[w.wid] ?? startSec, listGeneration: currentGeneration, browser: .firefox, isPending: false),
                    completed: eval.cause != .unread,
                    cgTitle: read.cgTitle,
                    axTitle: read.closingTitle
                )
            }

            Task {
                await self.roundFinished(
                    browser: .firefox,
                    startSec: startSec,
                    generation: currentGeneration,
                    results: results,
                    rule6: updatedRule6,
                    passResults: [:],
                    prevTitles: updatedPrevTitles,
                    prevOrdinaryDocs: updatedPrevOrdinary,
                    rememberedHosts: updatedRemembered,
                    attemptTimes: [:],
                    budgetCut: [],
                    lastKnownKeys: [:],
                    dispatchedRule6: localRule6,
                    neutralWindows: panels,
                    firefoxEngines: engines
                )
            }
        }
    }

    func roundFinished(
        browser: PrivateBrowser,
        startSec: TimeInterval,
        generation: UInt64,
        results: [CGWindowID: (read: ChromiumPollRead, completed: Bool, cgTitle: String, axTitle: String?)],
        rule6: [CGWindowID: ChromiumRule6Record],
        passResults: [CGWindowID: ChromiumPassResult],
        prevTitles: [CGWindowID: (cg: String, ax: String)],
        prevOrdinaryDocs: [CGWindowID: String] = [:],
        rememberedHosts: [CGWindowID: [(host: String, time: TimeInterval)]],
        attemptTimes: [CGWindowID: TimeInterval],
        budgetCut: Set<CGWindowID>,
        lastKnownKeys: [CGWindowID: (axTitle: String, docHash: Int)],
        dispatchedRule6: [CGWindowID: ChromiumRule6Record],
        neutralWindows: Set<CGWindowID> = [],
        firefoxEngines updatedEngines: [pid_t: FirefoxEngineState] = [:]
    ) {
        inFlight[browser] = false
        for (pid, engine) in updatedEngines where eligibleFirefoxPIDs.contains(pid) {
            firefoxEngines[pid] = engine
        }
        let nowSec = HostClock.seconds(ticks: hooks.nowTicks())
        let deadlineMissed = nowSec >= startSec + 0.5

        let currentGeneration = self.appliedGeneration
        let currentSites = self.sites

        // Pre-merge: if the round's list generation is older than the current one and a host it read is covered under the current list, start a rule-6 record
        if generation < currentGeneration {
            for wid in results.keys {
                var candidateHosts: [String] = []
                if let h = results[wid]?.read.host {
                    candidateHosts.append(h)
                }
                if let rem = rememberedHosts[wid] {
                    candidateHosts.append(contentsOf: rem.filter { nowSec - $0.time <= 5.0 }.map(\.host))
                }
                for h in candidateHosts {
                    if currentSites.contains(where: { SiteRule.covers(siteHost: $0, host: h) }) {
                        self.rule6Records[wid] = ChromiumRule6Record(waitStart: nowSec, host: h, firstOrdinaryAt: nil)
                        break
                    }
                }
            }
        }

        // Writes rule-6, pass results, previous titles, and remembered hosts only for window ids in this round's results
        for wid in results.keys {
            if let v = passResults[wid] {
                self.passResults[wid] = v
            } else {
                self.passResults.removeValue(forKey: wid)
            }

            if let pt = prevTitles[wid] {
                self.previousTitles[wid] = pt
            }
            if let d = prevOrdinaryDocs[wid] {
                self.previousOrdinaryDocs[wid] = d
            } else {
                self.previousOrdinaryDocs.removeValue(forKey: wid)
            }

            if let list = rememberedHosts[wid] {
                var existing = self.rememberedHosts[wid, default: []].filter { nowSec - $0.time <= 5.0 }
                for entry in list {
                    if !existing.contains(where: { $0.host == entry.host && abs($0.time - entry.time) < 1e-4 }) {
                        existing.append(entry)
                    }
                }
                self.rememberedHosts[wid] = existing
            }

            if let at = attemptTimes[wid] {
                self.passAttemptTimes[wid] = at
            }
            if let lk = lastKnownKeys[wid] {
                self.lastKnownKeys[wid] = lk
            }
        }
        self.budgetCutPasses[browser] = budgetCut

        // Rule-6 merge:
        if deadlineMissed {
            for wid in results.keys {
                if let res = results[wid], res.read.verdict == .covered, let host = res.read.host {
                    let r6 = rule6[wid] ?? ChromiumRule6Record(waitStart: nowSec, host: host, firstOrdinaryAt: nil)
                    self.rule6Records[wid] = r6
                } else if let existing = self.rule6Records[wid] {
                    self.rule6Records[wid] = ChromiumRule6Record(
                        waitStart: max(existing.waitStart, nowSec),
                        host: existing.host,
                        firstOrdinaryAt: nil
                    )
                }
            }
        } else {
            for wid in results.keys {
                if let roundR6 = rule6[wid] {
                    if let existing = self.rule6Records[wid] {
                        if roundR6.waitStart >= existing.waitStart {
                            self.rule6Records[wid] = roundR6
                        }
                    } else {
                        self.rule6Records[wid] = roundR6
                    }
                } else {
                    if let dispatched = dispatchedRule6[wid],
                       let existing = self.rule6Records[wid],
                       existing.waitStart == dispatched.waitStart {
                        self.rule6Records.removeValue(forKey: wid)
                    }
                }
            }
        }

        // Caution. A Firefox panel isn't a read: it neither counts nor resets the count.
        let judged = results.keys.filter { !neutralWindows.contains($0) }
        if deadlineMissed {
            failureCounts[browser, default: 0] += judged.count
        } else {
            var roundHasFault = false
            for wid in judged {
                guard let res = results[wid] else { continue }
                if !res.completed {
                    roundHasFault = true
                    failureCounts[browser, default: 0] += 1
                }
            }
            if !roundHasFault && (!judged.isEmpty || neutralWindows.isEmpty) {
                failureCounts[browser] = 0
            }
        }

        let caution = failureCounts[browser, default: 0] >= 10
        let gen = appliedGeneration
        let onComplete = self.onChromiumReadComplete
        let onCaution = self.onChromiumCautionUpdate

        Task { @MainActor in
            onCaution?(browser, caution)
            let mapped = results.mapValues { (read: $0.read, cgTitle: $0.cgTitle, axTitle: $0.axTitle) }
            onComplete?(browser, mapped, startSec, gen)
        }
    }

    private func performWalkPass() async {
        guard !isWalking else { return }
        isWalking = true
        defer { isWalking = false }

        let nowSec = HostClock.seconds(ticks: hooks.nowTicks())

        // Collect decided windows (distinct window IDs currently on screen whose current title has a fresh verdict and age >= 3.0s)
        let decidedWindowIDs = Array(Set(latestSafariWindows.compactMap { win -> CGWindowID? in
            let key = SiteDecisionKey(windowID: win.windowID, title: win.title)
            let v = decisions.verdict(for: key, at: nowSec)
            guard v == .ordinary || v == .covered else { return nil }
            if let entry = decisions.entries[key] {
                let age = nowSec - entry.decisionTime
                guard age >= 3.0 else { return nil }
            }
            return win.windowID
        })).sorted()

        let scheduled = SiteWalkScheduler.schedule(
            pending: recentPendingKeys,
            decided: decidedWindowIDs,
            cursor: &schedulerCursor
        )

        guard !scheduled.isEmpty else { return }

        let passGen = appliedGeneration
        for item in scheduled {
            guard passGen == appliedGeneration else { return }
            switch item {
            case .pending(let key):
                await walkWindow(key: key, isSweep: false)
            case .sweep(let wid):
                if let win = latestSafariWindows.first(where: { $0.windowID == wid }) {
                    let key = SiteDecisionKey(windowID: wid, title: win.title)
                    await walkWindow(key: key, isSweep: true)
                }
            }
        }

        guard passGen == appliedGeneration else { return }
        let currentDecisions = decisions
        let axWorking = isAXWorking
        let gen = appliedGeneration
        await onDecisionUpdate(currentDecisions, axWorking, gen)
    }

    private func observeWindow(windowID: CGWindowID, pid: pid_t, title: String) async -> (initialAXTitle: String?, walk: WebAreaWalkResult, finalAXTitle: String?, windowMissing: Bool) {
        let observeFn = hooks.observe
        return await withCheckedContinuation { continuation in
            walkQueue.async {
                let result = observeFn(windowID, pid, title)
                continuation.resume(returning: result)
            }
        }
    }

    private func walkWindow(key: SiteDecisionKey, isSweep: Bool) async {
        guard let currentWin = latestSafariWindows.first(where: { $0.windowID == key.windowID }),
              currentWin.title == key.title,
              let pid = pidsByWindowID[key.windowID],
              pid > 0 else {
            return
        }

        let walkGen = appliedGeneration
        let observation = await observeWindow(windowID: key.windowID, pid: pid, title: key.title)
        guard walkGen == appliedGeneration else { return }
        if observation.windowMissing { return }

        let nowSec = HostClock.seconds(ticks: hooks.nowTicks())
        decisions.evaluate(
            key: key,
            initialAXTitle: observation.initialAXTitle,
            finalAXTitle: observation.finalAXTitle,
            walk: observation.walk,
            sites: sites,
            now: nowSec,
            isSweep: isSweep
        )
    }
}
