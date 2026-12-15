// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import Darwin
import Foundation
import os
import SolstoneCore

@MainActor
enum WatchdogStartResult: Equatable {
    case polling
    case terminated
}

@MainActor
final class WatchdogCoordinator {
    @MainActor
    struct Dependencies {
        var writerExecutableURL: () -> URL
        var cachesURL: () -> URL
        var temporaryDirectoryURL: () -> URL
        var volumeIsLocal: (URL) -> Bool?
        /// Running copies of the app with this bundle identifier, without reading bundle plists.
        var runningCandidates: (_ bundleIdentifier: String) -> [WatchdogRunningCandidate]
        /// Reads bundle version metadata on demand when a conflicting copy is observed.
        var readBundleInfo: (URL) -> WatchdogBundleInfo?
        var openApplication: (URL, @escaping @Sendable (NSRunningApplication?, Error?) -> Void) -> Void
        var writeStateRecord: (WatchdogStateRecord) throws -> Void
        var logBootstrapFault: (String) -> Void
        var terminator: (Int32) -> Void
        var now: () -> Date
        var markerURL: (String) -> URL
        var clock: any MonotonicClock
        var recordSupervisionTransition: @MainActor (WatchdogSupervisionTransition) -> Void
        var schedulePollTimer: (@escaping @MainActor @Sendable () -> Void) -> Timer

        static let live = Dependencies(
            writerExecutableURL: { Bundle.main.executableURL ?? Bundle.main.bundleURL },
            cachesURL: { FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0] },
            temporaryDirectoryURL: { FileManager.default.temporaryDirectory },
            volumeIsLocal: { url in
                try? url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal
            },
            runningCandidates: { bundleIdentifier in
                NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).map { application in
                    WatchdogRunningCandidate(
                        bundleIdentifier: application.bundleIdentifier,
                        processIdentifier: application.processIdentifier,
                        bundleURL: application.bundleURL
                    )
                }
            },
            readBundleInfo: { url in
                try? WatchdogBundleInfoReader.read(fromEnclosingBundleAt: url)
            },
            openApplication: { url, completion in
                // LaunchServices fires this handler on its own background queue, and the
                // coordinator handles completions on the main actor. Hop before calling
                // back so every openApplication provider honors the same contract.
                NSWorkspace.shared.openApplication(at: url, configuration: .init()) { app, error in
                    DispatchQueue.main.async { completion(app, error) }
                }
            },
            writeStateRecord: { try WatchdogStateRecordStore.write($0) },
            logBootstrapFault: { message in
                Logger.watchdogBootstrap.fault("\(message, privacy: .public)")
            },
            terminator: { status in exit(status) },
            now: Date.init,
            markerURL: { ExpectedExitMarker.markerURL(for: $0) },
            clock: SystemMonotonicClock(),
            recordSupervisionTransition: { _ in },
            schedulePollTimer: { callback in
                let timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { _ in
                    Task { @MainActor in callback() }
                }
                timer.tolerance = 0.5
                return timer
            }
        )
    }

    private struct ActiveAttempt {
        let sequence: UInt64
        let startedAt: Duration
    }

    private struct ResolvedOwner {
        let identity: WatchdogIdentity
        let normalizedBundleURL: URL
    }

    private struct CachedForeignBundleInfo {
        let pid: Int32
        let normalizedURL: URL
        let shortVersion: String?
        let buildVersion: String?
    }

    private let dependencies: Dependencies
    private var pollTimer: Timer?
    private var resolvedOwner: ResolvedOwner?
    private var productLogger: Logger?
    private var supervisionState: WatchdogSupervisionState = .retrying(failureCount: 0, nextAttemptAt: .zero)
    private var activeAttempt: ActiveAttempt?
    private var nextAttemptSequence: UInt64 = 0
    private var lastConflictFingerprint: String?
    private var cachedForeignBundleInfo: CachedForeignBundleInfo?

    init(dependencies: Dependencies = .live) {
        self.dependencies = dependencies
    }

    func start() -> WatchdogStartResult {
        let resolution = WatchdogIdentityResolver.resolve(
            writerExecutableURL: dependencies.writerExecutableURL(),
            cachesURL: dependencies.cachesURL(),
            temporaryDirectoryURL: dependencies.temporaryDirectoryURL(),
            volumeIsLocal: dependencies.volumeIsLocal
        )

        switch resolution {
        case .resolved(let identity):
            self.resolvedOwner = ResolvedOwner(
                identity: identity,
                normalizedBundleURL: WatchdogAppLocationEligibility.normalized(identity.enclosingBundleURL)
            )
            productLogger = Logger.watchdog(for: identity.product)
        case .permanentRefusal(let refusal):
            refuse(refusal, status: 0)
            return .terminated
        case .transientRefusal(let refusal):
            refuse(refusal, status: 1)
            return .terminated
        }

        let now = dependencies.clock.now()
        transition(to: .retrying(failureCount: 0, nextAttemptAt: now), cause: .startup)
        reconcileRunningCandidates()
        pollTimer = dependencies.schedulePollTimer { [weak self] in
            self?.pollObserverPresence()
        }
        return .polling
    }

    private var activeLogger: Logger {
        productLogger ?? .watchdogBootstrap
    }

    private func refuse(_ refusal: WatchdogRefusal, status: Int32) {
        let record = WatchdogStateRecord(refusal: refusal)
        do {
            try dependencies.writeStateRecord(record)
        } catch {
            dependencies.logBootstrapFault(
                "watchdog refusal record write failed cause=\(refusal.cause.rawValue) writer=\(refusal.writerExecutableURL.lastPathComponent) app=\(refusal.enclosingBundleURL?.lastPathComponent ?? "none") error=\(String(describing: type(of: error)))"
            )
        }
        Logger.watchdogBootstrap.error(
            "watchdog refusal cause=\(refusal.cause.rawValue, privacy: .public) writer=\(refusal.writerExecutableURL.lastPathComponent, privacy: .public) app=\(refusal.enclosingBundleURL?.lastPathComponent ?? "none", privacy: .public)"
        )
        dependencies.terminator(status)
    }

    private func pollObserverPresence() {
        reconcileRunningCandidates()
    }

    private func reconcileRunningCandidates() {
        guard let resolvedOwner else { return }
        reconcileCandidates(dependencies.runningCandidates(resolvedOwner.identity.product.targetBundleID))
    }

    private func handleLaunchCompletion(sequence: UInt64, app: NSRunningApplication?, error: Error?) {
        guard activeAttempt?.sequence == sequence else { return }
        if let error {
            activeLogger.error("supervised app launch failed: \(error.localizedDescription, privacy: .public)")
            recordAttemptFailure(cause: .attemptFailed, now: dependencies.clock.now())
            return
        }
        guard app != nil else {
            activeLogger.error("supervised app launch completed without an app")
            recordAttemptFailure(cause: .attemptFailed, now: dependencies.clock.now())
            return
        }
    }

    private func reconcileCandidates(_ candidates: [WatchdogRunningCandidate]) {
        guard let resolvedOwner else { return }
        let identity = resolvedOwner.identity
        let normalizedOwner = resolvedOwner.normalizedBundleURL
        let monotonicNow = dependencies.clock.now()
        var owner: WatchdogRunningCandidate?
        var foreign: (candidate: WatchdogRunningCandidate, normalizedURL: URL?)?
        for candidate in candidates where candidate.bundleIdentifier == identity.product.targetBundleID {
            if let bundleURL = candidate.bundleURL {
                let normalizedURL = WatchdogAppLocationEligibility.normalized(bundleURL)
                if normalizedURL == normalizedOwner {
                    if owner == nil { owner = candidate }
                } else if foreign == nil {
                    foreign = (candidate, normalizedURL)
                }
            } else if foreign == nil {
                foreign = (candidate, nil)
            }
            if owner != nil && foreign != nil { break }
        }

        if let owner {
            adoptOwner(pid: owner.processIdentifier, now: monotonicNow)
        }

        if let foreign {
            let (shortVersion, buildVersion) = resolveForeignVersions(
                for: foreign.candidate,
                normalizedURL: foreign.normalizedURL
            )
            noteConflict(
                bundleURL: foreign.candidate.bundleURL,
                shortVersion: shortVersion,
                buildVersion: buildVersion,
                identity: identity
            )
        } else {
            cachedForeignBundleInfo = nil
            lastConflictFingerprint = nil
        }

        guard owner == nil else { return }

        switch supervisionState {
        case .supervising(let pid, let stableSince, let misses, let failureCount):
            let updatedMisses = misses + 1
            if updatedMisses < WatchdogSupervisionPolicy.confirmingReads {
                supervisionState = .supervising(
                    pid: pid,
                    stableSince: stableSince,
                    consecutiveMisses: updatedMisses,
                    failureCount: failureCount
                )
                return
            }
            handleOwnerExit(
                pid: pid,
                stableSince: stableSince,
                failureCount: failureCount,
                now: monotonicNow,
                allowAttempt: foreign == nil
            )
        case .suppressed(let deadline):
            guard foreign == nil else { return }
            guard let deadline, monotonicNow >= deadline else { return }
            transition(
                to: .retrying(failureCount: 0, nextAttemptAt: monotonicNow),
                cause: .suppressionExpired
            )
            issueAttemptIfDue(now: monotonicNow)
        case .retrying:
            guard foreign == nil else { return }
            settleTimedOutAttemptIfNeeded(now: monotonicNow)
            issueAttemptIfDue(now: monotonicNow)
        }
    }

    private func resolveForeignVersions(
        for candidate: WatchdogRunningCandidate,
        normalizedURL: URL?
    ) -> (shortVersion: String?, buildVersion: String?) {
        if candidate.shortVersion != nil || candidate.buildVersion != nil {
            cachedForeignBundleInfo = nil
            return (candidate.shortVersion, candidate.buildVersion)
        }
        guard let bundleURL = candidate.bundleURL, let normalizedURL else {
            cachedForeignBundleInfo = nil
            return (nil, nil)
        }
        if let cached = cachedForeignBundleInfo,
           cached.pid == candidate.processIdentifier,
           cached.normalizedURL == normalizedURL {
            return (cached.shortVersion, cached.buildVersion)
        }
        let info = dependencies.readBundleInfo(bundleURL)
        let entry = CachedForeignBundleInfo(
            pid: candidate.processIdentifier,
            normalizedURL: normalizedURL,
            shortVersion: info?.shortVersion,
            buildVersion: info?.buildVersion
        )
        cachedForeignBundleInfo = entry
        return (entry.shortVersion, entry.buildVersion)
    }

    private func adoptOwner(pid: Int32, now: Duration) {
        let nextState: WatchdogSupervisionState
        let cause: WatchdogSupervisionTransitionCause
        switch supervisionState {
        case .supervising(let currentPID, let stableSince, _, let failureCount) where currentPID == pid:
            let stableFailureCount = now - stableSince >= WatchdogSupervisionPolicy.stabilityWindow ? 0 : failureCount
            supervisionState = .supervising(
                pid: pid,
                stableSince: stableSince,
                consecutiveMisses: 0,
                failureCount: stableFailureCount
            )
            return
        case .supervising(_, _, _, let failureCount):
            nextState = .supervising(pid: pid, stableSince: now, consecutiveMisses: 0, failureCount: failureCount)
            cause = .ownerPIDChanged
        case .retrying(let failureCount, _):
            nextState = .supervising(pid: pid, stableSince: now, consecutiveMisses: 0, failureCount: failureCount)
            cause = .ownerObserved
        case .suppressed:
            nextState = .supervising(pid: pid, stableSince: now, consecutiveMisses: 0, failureCount: 0)
            cause = .ownerObserved
        }
        activeAttempt = nil
        transition(to: nextState, cause: cause)
    }

    private func handleOwnerExit(
        pid: Int32,
        stableSince: Duration,
        failureCount: Int,
        now: Duration,
        allowAttempt: Bool
    ) {
        guard let identity = resolvedOwner?.identity else { return }
        activeLogger.info("supervised owner exited (pid \(pid, privacy: .public))")
        let markerURL = dependencies.markerURL(identity.product.markerDiscriminator)
        let marker = ExpectedExitMarker.read(at: markerURL)
        guard ExpectedExitMarker.isExpectedExit(
            marker: marker,
            terminatedPID: pid,
            now: dependencies.now()
        ) else {
            if marker != nil {
                ExpectedExitMarker.invalidate(at: markerURL)
            }
            if now - stableSince >= WatchdogSupervisionPolicy.stabilityWindow {
                transition(to: .retrying(failureCount: 0, nextAttemptAt: now), cause: .ownerExit)
                if allowAttempt {
                    issueAttemptIfDue(now: now)
                }
            } else {
                recordAttemptFailure(cause: .unstableOwnerExit, now: now, currentFailureCount: failureCount)
            }
            return
        }

        let exitClass = ExitReason(markerString: marker!.reason)?.watchdogExitClass
        switch exitClass {
        case .ownerIntent:
            transition(to: .suppressed(until: nil), cause: .ownerExit)
        case .selfRelaunch(let bound):
            transition(to: .suppressed(until: now + bound), cause: .ownerExit)
        case nil:
            transition(
                to: .suppressed(until: now + WatchdogSupervisionPolicy.updaterOrUnrecognizedBound),
                cause: .ownerExit
            )
        }
        ExpectedExitMarker.invalidate(at: markerURL)
    }

    private func settleTimedOutAttemptIfNeeded(now: Duration) {
        guard let activeAttempt,
              now - activeAttempt.startedAt >= WatchdogSupervisionPolicy.inFlightTimeout else {
            return
        }
        recordAttemptFailure(cause: .attemptTimedOut, now: now)
    }

    private func issueAttemptIfDue(now: Duration) {
        guard activeAttempt == nil,
              case .retrying(_, let nextAttemptAt) = supervisionState,
              now >= nextAttemptAt,
              let identity = resolvedOwner?.identity else {
            return
        }
        nextAttemptSequence &+= 1
        let sequence = nextAttemptSequence
        activeAttempt = ActiveAttempt(sequence: sequence, startedAt: now)
        activeLogger.info("supervised app not running; launching")
        dependencies.openApplication(identity.enclosingBundleURL) { [weak self] app, error in
            MainActor.assumeIsolated {
                self?.handleLaunchCompletion(sequence: sequence, app: app, error: error)
            }
        }
    }

    private func recordAttemptFailure(
        cause: WatchdogSupervisionTransitionCause,
        now: Duration,
        currentFailureCount: Int? = nil
    ) {
        let failureCount: Int
        if let currentFailureCount {
            failureCount = currentFailureCount
        } else if case .retrying(let current, _) = supervisionState {
            failureCount = current
        } else {
            failureCount = 0
        }
        let nextFailureCount = failureCount + 1
        activeAttempt = nil
        transition(
            to: .retrying(
                failureCount: nextFailureCount,
                nextAttemptAt: now + backoffDelay(for: nextFailureCount)
            ),
            cause: cause
        )
    }

    private func backoffDelay(for failureCount: Int) -> Duration {
        var delay = WatchdogSupervisionPolicy.firstBackoff
        for _ in 1..<failureCount {
            delay = min(delay * WatchdogSupervisionPolicy.backoffMultiplier, WatchdogSupervisionPolicy.backoffCeiling)
        }
        return delay
    }

    private func transition(to destination: WatchdogSupervisionState, cause: WatchdogSupervisionTransitionCause) {
        supervisionState = destination
        let event = WatchdogSupervisionTransition(destination: destination, cause: cause)
        activeLogger.info("watchdog supervision transition \(String(describing: event), privacy: .public)")
        dependencies.recordSupervisionTransition(event)
    }

    private func noteConflict(
        bundleURL: URL?,
        shortVersion: String?,
        buildVersion: String?,
        identity: WatchdogIdentity
    ) {
        let fingerprint = "\(bundleURL?.absoluteString ?? "none")|\(shortVersion ?? "none")|\(buildVersion ?? "none")"
        guard fingerprint != lastConflictFingerprint else { return }
        lastConflictFingerprint = fingerprint
        let record = WatchdogStateRecord(
            cause: .conflictingCopy,
            enclosingBundleURL: identity.enclosingBundleURL,
            enclosingBundleIdentifier: identity.enclosingBundleIdentifier,
            writerExecutableURL: identity.writerExecutableURL,
            conflictingBundleURL: bundleURL,
            conflictingBundleShortVersion: shortVersion,
            conflictingBundleBuild: buildVersion
        )
        do {
            try dependencies.writeStateRecord(record)
        } catch {
            dependencies.logBootstrapFault(
                "watchdog conflict record write failed cause=\(WatchdogStateCause.conflictingCopy.rawValue) writer=\(identity.writerExecutableURL.lastPathComponent) conflict=\(bundleURL?.lastPathComponent ?? "none") error=\(String(describing: type(of: error)))"
            )
        }
        activeLogger.fault(
            "conflicting watchdog copy observed bundle=\(bundleURL?.lastPathComponent ?? "none", privacy: .public) short_version=\(shortVersion ?? "none", privacy: .public) build=\(buildVersion ?? "none", privacy: .public)"
        )
    }

}

/// The one watchdog both apps ship. Each app's `solstone-watchdog` executable is a
/// one-line bootstrap that calls `run()`; the product it supervises comes from the
/// bundle the executable sits in.
public enum SolstoneWatchdog {
    @MainActor
    public static func run() {
        let coordinator = WatchdogCoordinator()
        guard coordinator.start() == .polling else { return }
        withExtendedLifetime(coordinator) {
            RunLoop.main.run()
        }
    }
}
