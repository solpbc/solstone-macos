// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

#if SOLSTONE_BROWSER_INTAKE_PREVIEW

import AppKit
import Foundation
import SolstoneCore
import os

public protocol BrowserIntakeClock: MonotonicClock {
    func wallNow() -> Date
    func timeZone() -> TimeZone
    func sleepUntil(_ date: Date) async throws
    func ageStamp() -> BrowserAgeStamp?
}

public extension BrowserIntakeClock {
    func ageStamp() -> BrowserAgeStamp? { BrowserAgeStamp.current() }
}

public struct SystemBrowserIntakeClock: BrowserIntakeClock {
    private let monotonic = SystemMonotonicClock()

    public init() {}

    public func wallNow() -> Date { Date() }
    public func timeZone() -> TimeZone { .current }
    public func now() -> Duration { monotonic.now() }
    public func sleep(for duration: Duration) async { await monotonic.sleep(for: duration) }

    public func sleepUntil(_ date: Date) async throws {
        let delay = date.timeIntervalSince(wallNow())
        if delay > 0 {
            try await Task.sleep(for: .milliseconds(Int64(delay * 1000)))
        }
    }
}

public struct BrowserCredentialSnapshot: Sendable, Equatable {
    public let identityToken: String?

    public init(identityToken: String?) {
        self.identityToken = identityToken
    }
}

public enum BrowserIntakeAcceptResult: Sendable, Equatable {
    case message(Data)
    case refusal(BrowserIntakeLocalRefusal)
}

private final class BrowserIntakeStopController: @unchecked Sendable {
    // Credential before/write/after and updater stop share this lock. A stop
    // cannot split credential publication from the matching route update.
    let credentialMutationLock = NSLock()
    private let lock = NSLock()
    private let store: BrowserIntakeStore
    private let authority: BrowserIntakeAuthority
    private let gate: BrowserUploadGate
    private var stopped = false
    private var epoch: UInt64 = 0
    private var deliveryTask: Task<Void, Never>?
    private var boundaryTask: Task<Void, Never>?
    private var boundaryTaskID: UInt64 = 0
    private var observerTokens: [(NotificationCenter, NSObjectProtocol)] = []

    init(store: BrowserIntakeStore, authority: BrowserIntakeAuthority, gate: BrowserUploadGate) {
        self.store = store
        self.authority = authority
        self.gate = gate
    }

    func isStopped() -> Bool { lock.withLock { stopped } }
    func currentEpoch() -> UInt64 { lock.withLock { epoch } }
    func isActive(epoch expected: UInt64) -> Bool { lock.withLock { !stopped && epoch == expected } }

    func setDeliveryTask(_ task: Task<Void, Never>?) {
        let cancel = lock.withLock { () -> Bool in
            guard !stopped else { return true }
            deliveryTask = task
            return false
        }
        if cancel { task?.cancel() }
    }

    func clearDeliveryTask(epoch expected: UInt64) {
        lock.withLock {
            if epoch == expected { deliveryTask = nil }
        }
    }

    func hasBoundaryTask() -> Bool {
        lock.withLock { boundaryTask != nil }
    }

    func nextBoundaryTaskID() -> UInt64 {
        lock.withLock {
            boundaryTaskID &+= 1
            return boundaryTaskID
        }
    }

    func currentBoundaryTaskID() -> UInt64 {
        lock.withLock { boundaryTaskID }
    }

    func isBoundaryTaskCurrent(epoch expectedEpoch: UInt64, id expectedID: UInt64) -> Bool {
        lock.withLock { !stopped && epoch == expectedEpoch && boundaryTaskID == expectedID }
    }

    func setBoundaryTask(_ task: Task<Void, Never>?, id: UInt64) {
        let previous = lock.withLock { () -> Task<Void, Never>? in
            guard !stopped, boundaryTaskID == id else { return task }
            let previous = boundaryTask
            boundaryTask = task
            return previous
        }
        previous?.cancel()
        if isStopped() { task?.cancel() }
    }

    func clearBoundaryTask(id expectedID: UInt64) {
        lock.withLock {
            if boundaryTaskID == expectedID {
                boundaryTask = nil
            }
        }
    }

    func cancelBoundaryTask() {
        let previous = lock.withLock { () -> Task<Void, Never>? in
            boundaryTaskID &+= 1
            let previous = boundaryTask
            boundaryTask = nil
            return previous
        }
        previous?.cancel()
    }

    func setObserverTokens(_ tokens: [(NotificationCenter, NSObjectProtocol)]) {
        let removeImmediately = lock.withLock { () -> Bool in
            guard !stopped else { return true }
            observerTokens.append(contentsOf: tokens)
            return false
        }
        if removeImmediately {
            for (center, token) in tokens { center.removeObserver(token) }
        }
    }

    func stop() {
        credentialMutationLock.lock()
        defer { credentialMutationLock.unlock() }
        let resources = lock.withLock { () -> (Task<Void, Never>?, Task<Void, Never>?, [(NotificationCenter, NSObjectProtocol)])? in
            guard !stopped else { return nil }
            stopped = true
            epoch &+= 1
            defer {
                observerTokens.removeAll()
            }
            return (deliveryTask, boundaryTask, observerTokens)
        }
        guard let (deliveryTask, boundaryTask, tokens) = resources else { return }

        authority.closeAdmission()
        gate.cancelCurrentLease()
        store.stopDeliveryProofs()
        deliveryTask?.cancel()
        boundaryTask?.cancel()
        for (center, token) in tokens { center.removeObserver(token) }

        do {
            try authority.stopAndFinalize()
        } catch {
            store.setStoreFailed(true)
            Logger.storage.error("Browser intake stop finalization failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func drain() async {
        let tasks = lock.withLock { (deliveryTask, boundaryTask) }
        await tasks.0?.value
        await tasks.1?.value
    }

    func resumeAfterDrain() -> Bool {
        lock.withLock {
            guard stopped else { return false }
            deliveryTask = nil
            boundaryTask = nil
            boundaryTaskID &+= 1
            epoch &+= 1
            stopped = false
            return true
        }
    }
}

public actor BrowserIntakeOwner {
    public nonisolated let store: BrowserIntakeStore
    public nonisolated let authority: BrowserIntakeAuthority
    public nonisolated let gate: BrowserUploadGate
    public nonisolated let planner: BrowserUploadPlanner
    private nonisolated let stopController: BrowserIntakeStopController

    private let clock: any BrowserIntakeClock
    private let routeState: BrowserIntakeRouteState
    private struct AboutRouteKey: Equatable {
        let serverURL: String
        let identityDigest: String
    }

    private var aboutSnapshot = SolstoneCoreAbout.nativeSnapshot(
        os: "macos",
        osVersion: SolstoneCoreAbout.numericOSVersion(ProcessInfo.processInfo.operatingSystemVersion),
        arch: SolstoneCoreAbout.nativeMacOSArch(),
        journalVersion: nil, journalCurrent: false, versionObservedAt: nil
    )
    private var aboutRouteKey: AboutRouteKey?
    private var timeZone: TimeZone
    private var started = false
    private var deliveryRunning = false
    private var deliveryPending = false
    private var intakeEnabled = true
    private var statusChangeRunning = false
    private var statusChangePending = false
    private var statusChangeHandler: (@Sendable () async -> Void)?

    private init(
        store: BrowserIntakeStore,
        authority: BrowserIntakeAuthority,
        gate: BrowserUploadGate,
        planner: BrowserUploadPlanner,
        clock: any BrowserIntakeClock,
        routeState: BrowserIntakeRouteState,
        intakeEnabled: Bool
    ) {
        self.store = store
        self.authority = authority
        self.gate = gate
        self.planner = planner
        self.clock = clock
        self.routeState = routeState
        self.timeZone = clock.timeZone()
        self.intakeEnabled = intakeEnabled
        self.stopController = BrowserIntakeStopController(store: store, authority: authority, gate: gate)
    }

    static func start(
        spoolRoot: URL,
        projection: BrowserContractProjection,
        credentialSnapshot: BrowserCredentialSnapshot,
        clock: any BrowserIntakeClock = SystemBrowserIntakeClock(),
        transport: any BrowserUploadTransport = UploadClient(),
        routeResolver: HomeBaseURLResolver,
        syncPaused: @escaping @Sendable () async -> Bool = { false },
        ioInjector: BrowserIntakeIOInjector = BrowserIntakeIOInjector(),
        routeState: BrowserIntakeRouteState = BrowserIntakeRouteState(),
        journalFingerprint: @escaping @Sendable () async -> JournalConnectionFingerprint?,
        reportProvenDelivery: @escaping @Sendable (JournalConnectionFingerprint?) async -> Void,
        sourceTotals: SourceTotals? = nil,
        intakeEnabled: Bool = true
    ) throws -> BrowserIntakeOwner {
        let store = try BrowserIntakeStore(
            rootURL: spoolRoot,
            projection: projection,
            ioInjector: ioInjector,
            ageClock: { clock.ageStamp() },
            intakeEnabled: intakeEnabled
        )
        let authority = BrowserIntakeAuthority(
            store: store,
            projection: projection,
            monotonicClock: clock,
            wallClock: { clock.wallNow() },
            timeZone: clock.timeZone()
        )
        authority.setSourceTotals(sourceTotals)
        let gate = BrowserUploadGate(store: store)
        let planner = BrowserUploadPlanner(
            store: store,
            gate: gate,
            client: transport,
            journalFingerprint: journalFingerprint,
            reportProvenDelivery: reportProvenDelivery,
            serverURLProvider: {
                guard case .url(let url) = await routeResolver.resolve() else { return nil }
                return url
            },
            syncPausedProvider: syncPaused,
            nowMs: { BrowserAgeStamp.wallMilliseconds(clock.wallNow()) },
            routeState: routeState
        )
        let owner = BrowserIntakeOwner(
            store: store,
            authority: authority,
            gate: gate,
            planner: planner,
            clock: clock,
            routeState: routeState,
            intakeEnabled: intakeEnabled
        )
        routeState.setOnChange { [weak gate, weak owner, weak routeState] oldRoute, newRoute in
            guard let gate else { return }
            gate.invalidateCurrentLease()
            gate.resumeReaders()
            Task { await owner?.routeChanged(from: oldRoute, to: newRoute) }
            guard let permit = gate.currentPermit(), routeState?.snapshot(for: permit) != nil else { return }
            Task { await owner?.scheduleDelivery() }
        }
        do {
            try authority.reconcileIdentity(credentialSnapshot.identityToken, mode: .reload)
        } catch {
            authority.closeAdmission()
            Logger.storage.error("Browser intake credential reload failed: \(error.localizedDescription, privacy: .public)")
        }
        return owner
    }

    public func start() async {
        guard !started, !stopController.isStopped() else { return }
        let runEpoch = stopController.currentEpoch()
        started = true
        let workspaceCenter = await MainActor.run { NSWorkspace.shared.notificationCenter }
        guard stopController.isActive(epoch: runEpoch) else { return }
        observeLifecycle(workspaceCenter: workspaceCenter)
        guard !stopController.isStopped() else { return }
        if needsBoundaryWaiter() {
            authority.poll(now: clock.wallNow())
        }
        reconcileBoundaryWaiter()
        scheduleDelivery()
    }

    private var admissionOpen: @Sendable () -> Bool = { true }
    private var carriedPairingAdmissionOpen: @Sendable () -> Bool = { true }

    public func setAdmissionOpen(_ predicate: @escaping @Sendable () -> Bool) {
        admissionOpen = predicate
    }

    public func setCarriedPairingAdmissionOpen(_ predicate: @escaping @Sendable () -> Bool) {
        carriedPairingAdmissionOpen = predicate
        planner.setCarriedPairingAdmissionOpen(predicate)
    }

    func setCarriedPairingAdmissionCommit(_ commit: @escaping BrowserAdmissionCommit) {
        planner.setCarriedPairingAdmissionCommit(commit)
    }

    public nonisolated func pendingDiscardInventory() -> BrowserPendingDiscardInventory {
        store.pendingDiscardInventory()
    }

    public func accept(bytes: Data, direction: String) -> BrowserIntakeAcceptResult {
        accept(decoded: BrowserPayloadDecoder.decode(bytes: bytes, direction: direction, projection: authority.projection))
    }

    public func accept(decoded: BrowserDecodeResult, sessionIsCurrent: @Sendable () -> Bool = { true }) -> BrowserIntakeAcceptResult {
        guard admissionOpen() else {
            return .refusal(BrowserIntakeLocalRefusal(code: "shutdown"))
        }
        guard sessionIsCurrent() else { return .refusal(BrowserIntakeLocalRefusal(code: "shutdown")) }
        guard started, !stopController.isStopped() else { return .refusal(BrowserIntakeLocalRefusal(code: "intake_off")) }
        do {
            let reply = try authority.accept(decoded: decoded, admitNewBatches: intakeEnabled, sessionIsCurrent: sessionIsCurrent,
                attachFailureGeneration: true)
            if reply["type"] as? String == "refused" {
                return .refusal(BrowserIntakeLocalRefusal(
                    code: reply["code"] as? String ?? "malformed",
                    field: reply["field"] as? String
                ))
            }
            let projected = projectIntakePreference(in: reply)
            let withAbout = reply["type"] as? String == "hello_ack" ? attachingAbout(to: projected) : projected
            let message = try BrowserPayloadDecoder.validatedHostMessage(withAbout, projection: authority.projection)
            reconcileBoundaryWaiter()
            scheduleDelivery()
            return .message(BrowserPayloadDecoder.encodeHostToExtension(message))
        } catch let refusal as BrowserIntakeLocalRefusal {
            return .refusal(refusal)
        } catch {
            try? store.ioInjector.check(.ownerFailurePublication)
            if let failure = error as? BrowserIntakeOperationError {
                _ = store.setStoreFailed(true, forDestinationGeneration: failure.destinationGeneration)
            }
            Logger.storage.error("Browser intake accept failed: \(error.localizedDescription, privacy: .public)")
            return .refusal(BrowserIntakeLocalRefusal(code: "local_io"))
        }
    }

    public func setIntakeEnabled(_ enabled: Bool) {
        intakeEnabled = enabled
        authority.setIntakeEnabled(enabled)
        reconcileBoundaryWaiter()
        notifyStatusChanged()
    }

    public func isIntakeEnabled() -> Bool {
        intakeEnabled
    }

    public func setStatusChangeHandler(_ handler: (@Sendable () async -> Void)?) {
        statusChangeHandler = handler
    }

    public func projectedStatus() -> [String: Any] {
        attachingAbout(to: projectIntakePreference(in: authority.status()))
    }

    public func aboutRouteEpoch() -> UInt64 {
        routeState.aboutEpoch()
    }

    public func updateAboutSnapshot(
        _ snapshot: SolstoneCoreAbout.NativeSnapshot,
        factsAccepted _: Bool,
        routeEpoch: UInt64
    ) {
        reconcileAboutRoute()
        guard routeEpoch == routeState.aboutEpoch() else { return }
        aboutSnapshot = snapshot
        notifyStatusChanged()
    }

    public func projectedStateData() -> Data? {
        let status = projectedStatus()
        guard let message = try? BrowserPayloadDecoder.validatedHostMessage(status, projection: authority.projection) else {
            return nil
        }
        return BrowserPayloadDecoder.encodeHostToExtension(message)
    }

    public func currentHostProjection() -> (facts: BrowserHostOwnerFacts, state: Data?) {
        let status = projectedStatus()
        let waiting = store.finalizedWaitingCount()
        let hasRefused = store.hasRefusedPeriods()
        let facts = BrowserHostOwnerFacts(
            status: status,
            intakeEnabled: intakeEnabled,
            finalizedWaitingCount: waiting,
            hasRefusedPeriods: hasRefused
        )
        let state = (try? BrowserPayloadDecoder.validatedHostMessage(status, projection: authority.projection))
            .map { BrowserPayloadDecoder.encodeHostToExtension($0) }
        return (facts, state)
    }

    public func currentFacts() -> BrowserHostOwnerFacts {
        BrowserHostOwnerFacts(
            status: projectedStatus(),
            intakeEnabled: intakeEnabled,
            finalizedWaitingCount: store.finalizedWaitingCount(),
            hasRefusedPeriods: store.hasRefusedPeriods()
        )
    }

    private func routeChanged(from _: BrowserIntakeRouteCapability?, to _: BrowserIntakeRouteCapability?) {
        reconcileAboutRoute()
        if routeState.currentRoute() == nil { store.forgetRefusedPeriods() }
        notifyStatusChanged()
    }

    private func reconcileAboutRoute() {
        guard let route = routeState.currentRoute() else {
            if aboutRouteKey != nil { aboutSnapshot = aboutSnapshot.markedNotCurrent() }
            return
        }
        let currentKey = AboutRouteKey(serverURL: route.serverURL, identityDigest: route.identityDigest)
        guard aboutRouteKey != currentKey else { return }
        aboutRouteKey = currentKey
        aboutSnapshot = aboutSnapshot.clearingJournal()
    }

    private func attachingAbout(to status: [String: Any]) -> [String: Any] {
        guard let type = status["type"] as? String, type == "state" || type == "hello_ack" else { return status }
        reconcileAboutRoute()
        var projected = status
        if let about = try? aboutSnapshot.object() {
            projected["about"] = about
        }
        return projected
    }

    static func projectingIntake(_ enabled: Bool, status: [String: Any]) -> [String: Any] {
        guard !enabled,
              let capture = status["capture"] as? String,
              capture == "permitted" || capture == "paused" else { return status }
        var projected = status
        projected["capture"] = "intake_off"
        return projected
    }

    private func projectIntakePreference(in status: [String: Any]) -> [String: Any] {
        Self.projectingIntake(intakeEnabled, status: status)
    }

    public func scheduleDelivery() {
        guard started, !stopController.isStopped(), carriedPairingAdmissionOpen() else { return }
        if deliveryRunning {
            deliveryPending = true
            return
        }
        deliveryRunning = true
        let runEpoch = stopController.currentEpoch()
        let task = Task { [weak self] in
            guard let self else { return }
            await self.runDelivery(epoch: runEpoch)
        }
        stopController.setDeliveryTask(task)
    }

    nonisolated func bindCredentials(_ credentialStore: PairingCredentialStore) {
        credentialStore.installBrowserHooks(mutationLock: stopController.credentialMutationLock, beforeMutation: { [weak self] _ in
            guard let self else { throw BrowserIntakeStoreError.localIO }
            try self.credentialWillChange()
        }, afterMutation: { [weak self] token in
            guard let self else { return }
            do {
                try self.credentialDidChange(identityToken: token)
            } catch {
                Logger.storage.error("Browser intake credential publication failed")
            }
        }, afterLoad: { [weak self] token in
            guard let self else { return }
            do {
                try self.credentialReloaded(identityToken: token)
            } catch {
                Logger.storage.error("Browser intake credential reload rejected: \(error.localizedDescription, privacy: .public)")
            }
        })

    }

    public nonisolated func credentialWillChange() throws {
        guard !stopController.isStopped() else { throw BrowserIntakeStoreError.localIO }
        authority.closeAdmission()
        gate.invalidateCurrentLease()
        store.closeDeliveryProofs()
    }

    public nonisolated func credentialDidChange(identityToken: String?) throws {
        guard !stopController.isStopped() else { throw BrowserIntakeStoreError.localIO }
        do {
            try authority.reconcileIdentity(identityToken, mode: .replace)
            authority.reopenAdmission()
            gate.resumeReaders()
            Task { [weak self] in await self?.reconcileBoundaryWaiter() }
        } catch {
            authority.closeAdmission()
            gate.invalidateCurrentLease()
            Logger.storage.error("Browser intake credential replacement failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    public nonisolated func credentialReloaded(identityToken: String?) throws {
        guard !stopController.isStopped() else { return }
        // Credentials are reloaded from many places. A reload that finds the identity
        // already in force changes nothing, and fencing admission for it would briefly
        // read as no destination, which withdraws every live browser session.
        if authority.admissionIsOpen(), store.identityIsInForce(identityToken) { return }
        authority.closeAdmission()
        gate.invalidateCurrentLease()
        store.closeDeliveryProofs()
        try authority.reconcileIdentity(identityToken, mode: .reload)
        gate.resumeReaders()
        Task { [weak self] in await self?.reconcileBoundaryWaiter() }
    }

    public nonisolated func stop() { stopController.stop() }

    public func stopAndDrain() async {
        stop()
        await stopController.drain()
    }

    public func resumeAfterFailedUpdate(
        credentialSnapshot: BrowserCredentialSnapshot,
        isCurrent: @Sendable () -> Bool
    ) async {
        guard stopController.isStopped() else { return }
        await stopController.drain()
        let resumed = stopController.credentialMutationLock.withLock {
            guard isCurrent(), stopController.isStopped(), !store.storeIsFailed() else { return false }
            store.resumeDeliveryAfterDrain()
            authority.resumeAfterDrain()
            do {
                let currentZone = clock.timeZone()
                try authority.setTimeZone(currentZone)
                timeZone = currentZone
                try authority.reconcileIdentity(credentialSnapshot.identityToken, mode: .reload)
                guard stopController.resumeAfterDrain() else { return false }
                gate.resumeReaders()
                return true
            } catch {
                store.stopDeliveryProofs()
                authority.closeAdmission()
                Logger.storage.error("Browser intake update recovery failed: \(error.localizedDescription, privacy: .public)")
                return false
            }
        }
        guard resumed else { return }
        deliveryRunning = false
        deliveryPending = false
        started = false
        await start()
    }

    private func runDelivery(epoch runEpoch: UInt64) async {
        var passes = 0
        var didWork = false
        repeat {
            guard stopController.isActive(epoch: runEpoch), !Task.isCancelled else { break }
            deliveryPending = false
            didWork = await planner.planAndUploadDidWork() || didWork
            passes += 1
        } while deliveryPending && passes < 2 && stopController.isActive(epoch: runEpoch)

        deliveryRunning = false
        stopController.clearDeliveryTask(epoch: runEpoch)
        if didWork {
            notifyStatusChanged()
        }
        if deliveryPending && !stopController.isStopped() {
            deliveryPending = false
            scheduleDelivery()
        }
    }

    private func notifyStatusChanged() {
        guard let handler = statusChangeHandler else { return }
        if statusChangeRunning {
            statusChangePending = true
            return
        }
        statusChangeRunning = true
        Task { [weak self] in
            guard let self else { return }
            await self.runStatusChangeLoop(handler)
        }
    }

    private func runStatusChangeLoop(_ handler: @escaping @Sendable () async -> Void) async {
        while true {
            statusChangePending = false
            await handler()
            if !statusChangePending {
                statusChangeRunning = false
                return
            }
        }
    }

    private func observeLifecycle(workspaceCenter: NotificationCenter) {
        let wake = workspaceCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { await self?.scheduleDelivery() }
        }
        let timeZoneChange = NotificationCenter.default.addObserver(
            forName: .NSSystemTimeZoneDidChange,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { await self?.systemTimeZoneChanged() }
        }
        stopController.setObserverTokens([(workspaceCenter, wake), (NotificationCenter.default, timeZoneChange)])
    }

    private func systemTimeZoneChanged() {
        guard !stopController.isStopped() else { return }
        let newZone = clock.timeZone()
        guard newZone != timeZone else { return }
        do {
            try authority.setTimeZone(newZone, attachFailureGeneration: true)
            timeZone = newZone
            reconcileBoundaryWaiter(restartIfRunning: true)
            scheduleDelivery()
        } catch {
            if let failure = error as? BrowserIntakeOperationError {
                _ = store.setStoreFailed(true, forDestinationGeneration: failure.destinationGeneration)
            }
            Logger.storage.error("Browser intake timezone transition failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func needsBoundaryWaiter() -> Bool {
        guard started, !stopController.isStopped() else { return false }
        return (intakeEnabled && store.hasActiveDestination()) || store.hasPendingBoundaryWork()
    }

    private func reconcileBoundaryWaiter(restartIfRunning: Bool = false) {
        guard needsBoundaryWaiter() else {
            stopController.cancelBoundaryTask()
            return
        }
        if !restartIfRunning && stopController.hasBoundaryTask() {
            return
        }
        let runEpoch = stopController.currentEpoch()
        let taskID = stopController.nextBoundaryTaskID()
        let task = Task { [weak self, clock] in
            defer { self?.stopController.clearBoundaryTask(id: taskID) }
            while !Task.isCancelled {
                guard let self else { return }
                guard self.stopController.isBoundaryTaskCurrent(epoch: runEpoch, id: taskID) else { return }
                let next = await self.nextBoundary(after: clock.wallNow())
                do {
                    try await clock.sleepUntil(next)
                } catch {
                    if Task.isCancelled { return }
                }
                guard !Task.isCancelled else { return }
                let keepRunning = await self.boundaryDidPass(epoch: runEpoch, taskID: taskID)
                if !keepRunning { return }
            }
        }
        stopController.setBoundaryTask(task, id: taskID)
    }

    private func nextBoundary(after date: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var next = calendar.dateInterval(of: .minute, for: date)?.end ?? date.addingTimeInterval(60)
        while calendar.component(.minute, from: next) % 5 != 0 {
            next = calendar.dateInterval(of: .minute, for: next)?.end ?? next.addingTimeInterval(60)
        }
        return next
    }

    private func boundaryDidPass(epoch: UInt64, taskID: UInt64) -> Bool {
        guard started, !Task.isCancelled, stopController.isBoundaryTaskCurrent(epoch: epoch, id: taskID) else {
            return false
        }
        authority.poll(now: clock.wallNow())
        notifyStatusChanged()
        scheduleDelivery()
        if needsBoundaryWaiter() {
            return true
        }
        stopController.clearBoundaryTask(id: taskID)
        return false
    }

    internal func boundaryTaskIdentityForTesting() -> (epoch: UInt64, taskID: UInt64) {
        (stopController.currentEpoch(), stopController.currentBoundaryTaskID())
    }

    internal func invokeBoundaryDidPassForTesting(epoch: UInt64, taskID: UInt64) -> Bool {
        boundaryDidPass(epoch: epoch, taskID: taskID)
    }

    internal func triggerSystemTimeZoneChangedForTesting() {
        systemTimeZoneChanged()
    }
}

#endif
